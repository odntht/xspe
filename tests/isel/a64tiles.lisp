;;;; A64 host tiles derived directly from src/isa/a64 DEFINSNs (src/isel/a64.lisp, src/isel/a64vec.lisp):
;;;; checks semantic soundness (:body == :raw on concrete samples), cost-model pricing, and encoding round-trip
;;;; (every field assigned, encoded word decodes back to its exact DEFINSN as most-specific match) across all
;;;; derived scalar integer, scalar FP, and 128-bit NEON tiles.
(in-package :isel)

(defun a64-tile-sample-word (tl)
  (let* ((insn (find-insn 'isa.a64::a64 (getf tl :insn)))
         (w (insn-match insn))
         (fields (getf tl :fields))
         (fixed (getf tl :fixed))
         (same (getf tl :same))
         (exprs (getf tl :exprs))
         (bits (getf tl :bits))
         (vals (loop for k in (getf tl :okinds) for idx from 1
                     collect (if (consp k) 1 (+ 2 idx))))
         (by-field (loop for f in fields for v in vals collect (cons f v)))
         (set-fields nil))
    (flet ((put-field (f v)
             (let ((fi (find (symbol-name f) (insn-fields insn)
                             :key (lambda (x) (symbol-name (first x))) :test #'string=)))
               (unless fi (error "tile ~A: ~S has no field ~S" (getf tl :op) (getf tl :insn) f))
               (setq w (logior w (ash (logand v (1- (ash 1 (third fi)))) (second fi))))
               (push (symbol-name f) set-fields))))
      (when (find "RD" (insn-fields insn) :key (lambda (x) (symbol-name (first x))) :test #'string=)
        (put-field 'isa.a64::rd 1))
      (loop for (f . v) in by-field
            unless (string= (symbol-name f) "RD")
              do (unless (find (symbol-name f) exprs :key (lambda (e) (symbol-name (car e))) :test #'string=)
                   (when (find (symbol-name f) (insn-fields insn)
                               :key (lambda (x) (symbol-name (first x))) :test #'string=)
                     (put-field f v))))
      (dolist (f (rest same))
        (put-field f (cdr (assoc (first same) by-field))))
      (dolist (e exprs)
        (put-field (car e) (eval (sublis by-field (cdr e)))))
      (loop for (f . v) in fixed do (put-field f v))
      (loop for (b . v) in bits
            do (setq w (logior (logandc2 w (ash 1 b)) (ash v b))))
      (dolist (fi (insn-fields insn))
        (unless (member (symbol-name (first fi)) set-fields :test #'string=)
          (error "tile ~A: unset field ~S on ~S" (getf tl :op) (first fi) (getf tl :insn))))
      w)))

(defun a64-verify-derived-tiles (tiles all-insns trials)
  (let ((i64-vals '(0 1 2 7 15 31 32 63 #x7FFFFFFF #x80000000 #xFFFFFFFF
                    #x123456789ABCDEF0 #x7FFFFFFFFFFFFFFF #x8000000000000000 #xFFFFFFFFFFFFFFFF))
        (f32-fin '(#x00000000 #x80000000 #x3F800000 #xBF800000 #x40400000 #xC1200000))
        (f32-all '(#x00000000 #x80000000 #x3F800000 #xBF800000 #x40400000 #xC1200000
                   #x7F800000 #xFF800000 #x7FC00001 #x7F800001 #x00000001))
        (f64-fin '(#x0000000000000000 #x8000000000000000 #x3FF0000000000000 #xBFF0000000000000
                   #x4008000000000000 #xC024000000000000))
        (f64-all '(#x0000000000000000 #x8000000000000000 #x3FF0000000000000 #xBFF0000000000000
                   #x4008000000000000 #xC024000000000000 #x7FF0000000000000 #xFFF0000000000000
                   #x7FF8000000000001 #x7FF0000000000001 #x0000000000000001))
        (v128-fin (list 0
                        (logior (ash #x3F800000 96) (ash #x40000000 64) (ash #xBF800000 32) #x40400000)
                        (logior (ash #x3FF0000000000000 64) #x4008000000000000)
                        (logior (ash #x41200000 96) (ash #xC0A00000 64) (ash #x3E800000 32) #x3F000000)))
        (v128-int (list 0
                        (logior (ash #x3F800000 96) (ash #x40000000 64) (ash #xBF800000 32) #x40400000)
                        (logior (ash #x3FF0000000000000 64) #x4008000000000000)
                        (1- (ash 1 128))
                        #x800000007FFFFFFF80007FFF807F00FF))
        (sem-bad 0)
        (enc-bad 0))
    (loop for tl in tiles for idx from 1
          do (a64-form-units (getf tl :insn))
             (when (getf tl :consumer) (a64-form-units (getf tl :consumer)))
             (let* ((params (getf tl :params))
                    (okinds (getf tl :okinds))
                    (rk (getf tl :rkind))
                    (rw (case rk (:v128 128) (:f32 32) (:f64 64) (t 64)))
                    (fin (getf tl :finite))
                    (raw-fn (eval `(lambda ,params (declare (ignorable ,@params)) (wrap ,rw ,(getf tl :raw)))))
                    (body-fn (eval `(lambda ,params (declare (ignorable ,@params)) (wrap ,rw ,(getf tl :body))))))
               (dotimes (trial trials)
                 (let* ((vals (loop for k in okinds for j from 0
                                    for kidx = (+ trial (* 3 j) idx)
                                    collect (cond
                                              ((consp k)
                                               (logand (nth (mod kidx (length i64-vals)) i64-vals)
                                                       (1- (ash 1 (second k)))))
                                              ((eq k :f32)
                                               (let ((pool (if fin f32-fin f32-all)))
                                                 (nth (mod kidx (length pool)) pool)))
                                              ((eq k :f64)
                                               (let ((pool (if fin f64-fin f64-all)))
                                                 (nth (mod kidx (length pool)) pool)))
                                              ((eq k :v128)
                                               (let ((pool (if fin v128-fin v128-int)))
                                                 (nth (mod kidx (length pool)) pool)))
                                              (t (nth (mod kidx (length i64-vals)) i64-vals)))))
                        (r1 (apply raw-fn vals))
                        (r2 (apply body-fn vals)))
                   (unless (= r1 r2)
                     (incf sem-bad)
                     (format t "SEM MISMATCH ~S vals=~S raw=~X body=~X~%" (getf tl :op) vals r1 r2)))))
             (when (stringp (getf tl :op))
               (let* ((word (a64-tile-sample-word tl))
                      (want (getf tl :insn))
                      (matches (loop for i in all-insns
                                     when (= (logand word (insn-mask i)) (insn-match i))
                                       collect i))
                      (best-pop (loop for i in matches maximize (logcount (insn-mask i))))
                      (winners (loop for i in matches
                                     when (= (logcount (insn-mask i)) best-pop)
                                       collect (insn-name i))))
                 (unless (and (= (length winners) 1) (eq (first winners) want))
                   (incf enc-bad)
                   (format t "ENC MISMATCH ~A word=~8,'0X want=~S winners=~S~%"
                           (getf tl :op) word want winners)))))
    (values sem-bad enc-bad)))

(let* ((*print-pretty* nil)
       (ts (a64-tiles))
       (ints (a64-insn-tiles))
       (fps (a64-fp-tiles))
       (neons (a64-neon-tiles))
       (lanes (a64-vec-tiles))
       (all (isa-insn-list 'isa.a64::a64)))
  (multiple-value-bind (int-sem int-enc) (a64-verify-derived-tiles ints all 8)
    (multiple-value-bind (fp-sem fp-enc) (a64-verify-derived-tiles fps all 4)
      (multiple-value-bind (neon-sem neon-enc) (a64-verify-derived-tiles neons all 4)
        (format t "A64 tiles: ~D total (~D int, ~D fp, ~D neon derived; ~D lane views), gpr-width ~D~%"
                (length ts) (length ints) (length fps) (length neons) (length lanes)
                (host-gpr-width 'isa.a64::a64))
        (format t "soundness (int):  ~D semantic mismatches, ~D encode/decode mismatches~%" int-sem int-enc)
        (format t "soundness (fp):   ~D semantic mismatches, ~D encode/decode mismatches~%" fp-sem fp-enc)
        (format t "soundness (neon): ~D semantic mismatches, ~D encode/decode mismatches~%" neon-sem neon-enc))))
  (dolist (op '("add-addsub-shift-64" "sub-addsub-shift-64/rn31" "orn-log-shift-64/rn31"
                "add-addsub-ext-64/opt6" "madd-64/ra31" "smaddl/ra31" "umaddl/ra31"
                "movk-64/hw0" "rev-32" "rev-64" "rbit-int-64" "cls-int-64"
                "ubfm-64/ext32" "sbfm-64/ext32" "extr-64/ror" "extr-64/rol"
                "fadd-float/ft0" "fadd-float/ft1" "fmadd-float/ft1" "fsqrt-float/ft1"
                "fcvt-float/ft0-opc1" "scvtf-float-int-64/ft1" "fcvtzs-float-int-64/ft1"
                "fmov-float-gen-x2d/v128"
                "add-advsimd-single-simd/q1-s2" "mla-advsimd-vec/q1-s2" "uabd-advsimd/q1-s0"
                "fadd-advsimd/q1-f32" "fmla-advsimd-vec/q1-f64"
                "ext-advsimd/q1-ror" "tbl-advsimd/q1-len0" "umov-advsimd/q0-i28" "ins-advsimd-gen/i28"))
    (let ((tl (a64-tile-of op)))
      (format t "  ~A insn=~(~A~) rkind=~S tied=~S bits=~S body=~S~%"
              op (getf tl :insn) (getf tl :rkind) (getf tl :tied) (getf tl :bits) (getf tl :body)))))

;; an exact float lane writes out what its invalid operation gives (FPCR.DN = 0: the default NaN), since the prover
;; takes a host primitive's NaN as any value: where no operand is a NaN, the lane is proved core's primitive
(dolist (x '(("fadd-advsimd/q1-f32" (fadd :f32 :rne s0 s1)) ("fsub-advsimd/q1-f32" (fsub :f32 :rne s0 s1))
             ("fmul-advsimd-vec/q1-f32" (fmul :f32 :rne s0 s1)) ("fdiv-advsimd/q1-f32" (fdiv :f32 :rne s0 s1))
             ("fmla-advsimd-vec/q1-f32" (ffma :f32 :rne s1 s2 s0))))
  (destructuring-bind (w params body okinds) (first (getf (a64-tile-of (first x)) :exact-lanes))
    (declare (ignore okinds))
    (let ((args (loop for p in params for k from 0 collect (cons p `(wrap ,w (:reg ,k))))))
      (format t "~A, an exact lane, no operand a NaN, against ~(~A~): ~(~A~)~%" (first x) (first (second x))
              (first (prove-same (sublis args (second x)) (sublis args body)
                                 :assume (sublis args `(and ,@(mapcar (lambda (p) `(not (fnan-p :f32 ,p))) params)))))))))
