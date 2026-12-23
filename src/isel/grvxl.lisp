;;;; grvxl.lisp - unified host-neutral GPU shader translator front end: gpuxl/gpuxlf -> core:grv RVSDG graphs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Replaces bespoke per-IR run-time translators (rdnaxl.lisp, dxilxl.lisp/dxilxlf.lisp, spvxl.lisp/spvxlf.lisp)
;;;; with one host-neutral front end over gpuxl.lisp and gpuxlf.lisp:
;;;;   1. Build time: DEFINE-GRV-TRANSLATOR searches the guest ISA's DEFINSN semantics against core:grv's own
;;;;      declared node kinds (:grv-gpu-int, :grv-gpu-mem, :grv-gpu-spv, :grv-gpu-float*, built from core:grv's
;;;;      kinds and host-gpu.lisp's scalar guest view) and compiles each instruction into gpuxl step-table rows.
;;;;   2. Run time (static Lisp, C99-lowerable):
;;;;      - Pass 1 (dry = 1): walks control flow across all shader parts (gpuxlf.lisp), discovers blocks and
;;;;        dynamic control stacks, validates plans/banks/textures/stage I/O, and records touched/written state.
;;;;      - Pass 2 (dry = 0): builds a pure SSA core:grv RVSDG graph (straight-line SSA for single-block parts,
;;;;        or a single theta loop with a balanced binary gamma block dispatcher carrying only the written guest
;;;;        state + dynamic CRS stack for arbitrary multi-block CFGs, loops, switches, and multi-part shaders).
;;;;      - Hands the finished core:grv graph to the selected grv back end (:rdna -> grvrdna-compile;
;;;;        :dxil -> grvdxil-compile-iface; :spv -> grvspv-compile-spvxl).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grv-gpu-int-tiles grv-gpu-window-tiles grv-gpu-mem-tiles grv-gpu-float-tiles grv-gpu-f64-tiles
            grv-gpu-tex-tiles grv-gpu-int-host grv-gpu-float-host
            define-grv-translator define-rdna-translator define-dxil-translator define-spv-translator))

  ;; ---- build time: host-neutral core:grv GPU host views -------------------------------------------

  (defvar *grv-gpu-int-tiles* nil)
  (defvar *grv-gpu-window-tiles* nil)
  (defvar *grv-gpu-window64-tiles* nil)
  (defvar *grv-gpu-mem-tiles* nil)
  (defvar *grv-gpu-mem64-tiles* nil)
  (defvar *grv-gpu-tex-tiles* nil)
  (defvar *grv-gpu-f64-tiles* nil)
  (defvar *grv-gpu-float-tiles* nil)

  (defun grv-gpu-int-tiles ()
    "32-bit integer and boolean core:grv kinds (from GRV-OP-TILES) plus bounded bitfield and mulhi tiles."
    (or *grv-gpu-int-tiles*
        (setq *grv-gpu-int-tiles*
              (append
               (loop for tl in (grv-op-tiles)
                     when (and (not (grv-kind-prop (getf tl :op) :float))
                               (member (getf tl :rkind) '(:u32 :bool))
                               (every (lambda (k) (member k '(:u32 :bool))) (getf tl :okinds))
                               (not (member (getf tl :op) '("udiv" "urem" "sdiv" "srem") :test #'string=)))
                       collect (append tl (list :lanes 1)))
               (list
                (list :op "ubfe" :rkind :u32 :params '(a o w) :okinds '(:u32 :u32 :u32) :lanes 1
                      :body '(if (or (= w 0) (> o 31) (> w 31) (> (+ o w) 32)) (undefined 32)
                                 (bit-field a o w)))
                (list :op "ibfe" :rkind :u32 :params '(a o w) :okinds '(:u32 :u32 :u32) :lanes 1
                      :body '(if (or (= w 0) (> o 31) (> w 31) (> (+ o w) 32)) (undefined 32)
                                 (wrap 32 (sext w (bit-field a o w)))))
                (list :op :ubfe32 :rkind :u32 :params '(a o w) :okinds '(:u32 :u32 :u32) :lanes 1
                      :body '(if (> (+ o w) 32) (undefined 32) (bit-field a o w)))
                (list :op :ibfe32 :rkind :u32 :params '(a o w) :okinds '(:u32 :u32 :u32) :lanes 1
                      :body '(if (> (+ o w) 32) (undefined 32)
                                 (if (= w 0) 0 (wrap 32 (sext w (bit-field a o w))))))
                (list :op :umin :rkind :u32 :params '(a b) :okinds '(:u32 :u32) :lanes 1 :body '(min a b))
                (list :op :umax :rkind :u32 :params '(a b) :okinds '(:u32 :u32) :lanes 1 :body '(max a b))
                (list :op :smin :rkind :u32 :params '(a b) :okinds '(:u32 :u32) :lanes 1
                      :body '(wrap 32 (min (sext 32 a) (sext 32 b))))
                (list :op :smax :rkind :u32 :params '(a b) :okinds '(:u32 :u32) :lanes 1
                      :body '(wrap 32 (max (sext 32 a) (sext 32 b))))
                (list :op :bfi :rkind :u32 :params '(base ins off cnt) :okinds '(:u32 :u32 :u32 :u32) :lanes 1
                      :body '(if (> (+ off cnt) 32) (undefined 32) (dpb ins (byte cnt off) base)))
                (list :op :umulhi :rkind :u32 :params '(a b) :okinds '(:u32 :u32) :lanes 1
                      :body '(bit-field (* a b) 32 32))
                (list :op :smulhi :rkind :u32 :params '(a b) :okinds '(:u32 :u32) :lanes 1
                      :body '(bit-field (* (sext 32 a) (sext 32 b)) 32 32)))
               (loop for dir below 3
                     collect (list :op (list :quad :swap dir) :rkind :u32 :params '(x) :okinds '(:u32) :lanes 1
                                   :body `(shade-quad-swap x ,dir)))
               (loop for idx below 4
                     collect (list :op (list :quad :bcast idx) :rkind :u32 :params '(x) :okinds '(:u32) :lanes 1
                                   :body `(shade-quad-bcast x ,idx)))))))

  (defun grv-gpu-window-tiles ()
    "Host-neutral 32-bit word-aligned global and per-invocation local loads/stores and atomic sub-word (8/16-bit) global stores."
    (or *grv-gpu-window-tiles*
        (setq *grv-gpu-window-tiles*
              (list (list :op '(:window :load) :rkind :u32 :params '(addr) :okinds '(:u32) :lanes 1 :body '(le-mem 32 (logand (wrap 32 addr) #xFFFFFFFC)))
                    (list :op '(:window :store) :rkind :effect :params '(addr value) :okinds '(:u32 :u32) :lanes 1 :body '(le-store 32 (logand (wrap 32 addr) #xFFFFFFFC) (wrap 32 value)))
                    (list :op '(:window :store8) :rkind :effect :params '(addr value) :okinds '(:u32 :u32) :lanes 1 :body '(le-store 8 (wrap 32 addr) (wrap 8 value)))
                    (list :op '(:window :store16) :rkind :effect :params '(addr value) :okinds '(:u32 :u32) :lanes 1 :body '(le-store 16 (wrap 32 addr) (wrap 16 value)))
                    (list :op '(:window :local-load) :rkind :u32 :params '(addr) :okinds '(:u32) :lanes 1 :body '(smem-read 32 (logand (wrap 32 addr) #xFFFFFFFC) 14))
                    (list :op '(:window :local-store) :rkind :effect :params '(addr value) :okinds '(:u32 :u32) :lanes 1 :body '(smem-write 32 (logand (wrap 32 addr) #xFFFFFFFC) (wrap 32 value) 14))))))

  (defun grv-gpu-window64-tiles ()
    "Host-neutral 64-bit global loads/stores (split 32-bit lo/hi + signed offset; 8/16-bit stores atomic)."
    (or *grv-gpu-window64-tiles*
        (setq *grv-gpu-window64-tiles*
              (list (list :op '(:window :load64) :rkind :u32 :params '(lo hi off) :okinds '(:u32 :u32 :u32) :lanes 1 :body '(le-mem 32 (logand (wrap 64 (+ (logior (wrap 32 lo) (ash (wrap 32 hi) 32)) (sext 32 off))) #xFFFFFFFFFFFFFFFC)))
                    (list :op '(:window :store64) :rkind :effect :params '(lo hi off value) :okinds '(:u32 :u32 :u32 :u32) :lanes 1 :body '(le-store 32 (logand (wrap 64 (+ (logior (wrap 32 lo) (ash (wrap 32 hi) 32)) (sext 32 off))) #xFFFFFFFFFFFFFFFC) (wrap 32 value)))
                    (list :op '(:window :store64-8) :rkind :effect :params '(lo hi off value) :okinds '(:u32 :u32 :u32 :u32) :lanes 1 :body '(le-store 8 (wrap 64 (+ (logior (wrap 32 lo) (ash (wrap 32 hi) 32)) (sext 32 off))) (wrap 8 value)))
                    (list :op '(:window :store64-16) :rkind :effect :params '(lo hi off value) :okinds '(:u32 :u32 :u32 :u32) :lanes 1 :body '(le-store 16 (wrap 64 (+ (logior (wrap 32 lo) (ash (wrap 32 hi) 32)) (sext 32 off))) (wrap 16 value)))))))

  (defun grv-gpu-mem-tiles ()
    "32-bit integer core:grv tiles plus global window load/store tiles."
    (or *grv-gpu-mem-tiles*
        (setq *grv-gpu-mem-tiles* (append (grv-gpu-int-tiles) (grv-gpu-window-tiles)))))

  (defun grv-gpu-mem64-tiles ()
    "32-bit integer core:grv tiles plus 32-bit and 64-bit global window load/store tiles."
    (or *grv-gpu-mem64-tiles*
        (setq *grv-gpu-mem64-tiles* (append (grv-gpu-mem-tiles) (grv-gpu-window64-tiles)))))

  (defun grv-gpu-tex-tiles ()
    "Host-neutral texture tiles: GPU-TEX-TILES plus explicit-gradient, LOD-query, and multisampled fetch."
    (or *grv-gpu-tex-tiles*
        (setq *grv-gpu-tex-tiles*
              (let ((extra nil))
                (dotimes (dim 4)
                  (dolist (flags '(0 4))
                    (dotimes (k 4)
                      (push (list :op (list :tex :grad dim 0 flags k) :rkind :u32 :lanes 1
                                  :params '(h x y z dx0 dx1 dx2 dy0 dy1 dy2)
                                  :okinds '(:handle :f32 :f32 :f32 :f32 :f32 :f32 :f32 :f32 :f32)
                                  :body `(shade-tex-grad ,k h ,dim ,flags x y z dx0 dx1 dx2 dy0 dy1 dy2))
                            extra)
                      (push (list :op (list :tex :lod dim 0 flags k) :rkind :u32 :lanes 1
                                  :params '(h x y z) :okinds '(:handle :f32 :f32 :f32)
                                  :body `(shade-tex-lod ,k h ,dim ,flags x y z))
                            extra))))
                (dolist (dim '(0 1 2))
                  (dolist (flags '(8 12))
                    (dotimes (k 4)
                      (push (list :op (list :tex :fetch dim 0 flags k) :rkind :u32 :lanes 1
                                  :params '(h x y z lod) :okinds '(:handle :u32 :u32 :u32 :u32)
                                  :body `(shade-tex-fetch ,k h ,dim ,flags x y z lod))
                            extra))))
                (append (gpu-tex-tiles) (nreverse extra))))))

  (defun grv-gpu-f64-tiles (fenv)
    "Host-neutral binary64 core:grv tiles under FENV (used by double-precision guest ops)."
    (or (cdr (assoc fenv *grv-gpu-f64-tiles* :test #'equal))
        (let ((flush (eq (getf fenv :denorm) :flush))
              (fma (not (eq (getf fenv :fma :unset) nil)))
              (out nil))
          (flet ((add (op rk params oks body)
                   (push (list :op op :rkind rk :params params :okinds oks :lanes 1
                               :body (canon (apply-gpu-float-rules (float-literals body))))
                         out)))
            (dolist (spec '(("fadd64" (fadd :f64 :rne a b)) ("fsub64" (fsub :f64 :rne a b))
                            ("fmul64" (fmul :f64 :rne a b)) ("fdiv64" (fdiv :f64 :rne a b))
                            ("fmin64" (fminnum :f64 a b)) ("fmax64" (fmaxnum :f64 a b))))
              (add (first spec) :f64 '(a b) '(:f64 :f64) (second spec)))
            (dolist (spec '(("ffloor64" (fround-int :f64 :rdn a)) ("ftrunc64" (fround-int :f64 :rtz a))
                            ("fround64" (fround-int :f64 :rne a)) ("fsqrt64" (fsqrt :f64 :rne a))
                            (:fceil64 (fround-int :f64 :rup a)) (:fneg64 (fneg :f64 a)) (:fabs64 (fabs :f64 a))
                            (:frsq64 (fdiv :f64 :rne #x3FF0000000000000 (fsqrt :f64 :rne a)))))
              (add (first spec) :f64 '(a) '(:f64) (second spec)))
            (when fma (add "ffma64" :f64 '(a b c) '(:f64 :f64 :f64) '(ffma :f64 :rne a b c)))
            (dolist (spec '(("feq64" (feq :f64 a b)) ("flt64" (flt :f64 a b)) ("fle64" (fle :f64 a b))
                            ("fne64" (if (or (= (funord :f64 a b) 1) (= (feq :f64 a b) 1)) 0 1))))
              (add (first spec) :bool '(a b) '(:f64 :f64) (second spec)))
            (add "f2d" :f64 '(a) '(:f32) (if flush '(fcvt :f64 :f32 :rne (fdaz :f32 a)) '(fcvt :f64 :f32 :rne a)))
            (add "d2f" :f32 '(a) '(:f64) (if flush '(fftz :f32 (fcvt :f32 :f64 :rne a)) '(fcvt :f32 :f64 :rne a)))
            (add "i2d" :f64 '(a) '(:u32) '(int-to-f :f64 :rne (sext 32 a)))
            (add "u2d" :f64 '(a) '(:u32) '(int-to-f :f64 :rne a))
            (add "d2i" :u32 '(a) '(:f64) '(wrap 32 (fcvt-to-int :f64 :rtz a -2147483648 2147483647)))
            (add "d2u" :u32 '(a) '(:f64) '(fcvt-to-int :f64 :rtz a 0 4294967295))
            (add "select64" :f64 '(c a b) '(:bool :f64 :f64) '(if (= c 1) a b))
            (add "pack64" :f64 '(lo hi) '(:u32 :u32) '(logior lo (ash hi 32)))
            (add "trunc64" :u32 '(d) '(:f64) '(wrap 32 d))
            (add "hi64" :u32 '(d) '(:f64) '(ash d -32)))
          (let ((res (nreverse out)))
            (push (cons fenv res) *grv-gpu-f64-tiles*)
            res))))

  (defun grv-gpu-float-body (body params okinds rkind fenv)
    "Normalize float kind BODY under FENV (:denorm :preserve or :flush) for host-neutral tile matching."
    (let ((b body))
      (when (eq (getf fenv :denorm) :flush)
        (let ((subs (loop for p in params for k in okinds when (eq k :f32) collect (cons p `(fdaz :f32 ,p)))))
          (when subs (setq b (sublis subs b))))
        (when (eq rkind :f32) (setq b `(fftz :f32 ,b))))
      (canon (apply-gpu-float-rules (float-literals b)))))

  (defun grv-gpu-float-kind-sig (name type params)
    "Result and operand tile kinds (:f32/:u32/:bool) for float core:grv kind NAME."
    (cond ((member name '("i2f" "u2f" "h2f") :test #'string=) (values :f32 '(:u32)))
          ((member name '("f2i" "f2u" "f2h") :test #'string=) (values :u32 '(:f32)))
          ((eq type :bool) (values :bool (mapcar (constantly :f32) params)))
          (t (values :f32 (mapcar (constantly :f32) params)))))

  (defun grv-gpu-float-tiles (fenv &optional exact-p)
    "Host-neutral f32/f64 core:grv kinds under FENV plus fabs/fneg, f32 select, bitcast, and texture tiles."
    (let ((ck (cons exact-p fenv)))
      (or (cdr (assoc ck *grv-gpu-float-tiles* :test #'equal))
          (let ((tiles nil)
                (no-fma (eq (getf fenv :fma :unset) nil)))
            (dolist (entry (grv-kind-list))
              (let* ((op (first entry)) (p (rest entry))
                     (tp (getf p :type)) (params (getf p :params)) (okinds (getf p :okinds)))
                (when (and (getf p :float) (getf p :fold) params
                           (member (getf p :set) '(:base :lift))
                           (member tp '(:u32 :bool))
                           (every (lambda (k) (eq k :u32)) okinds)
                           (not (and no-fma (string= op "ffma")))
                           (not (member op '("fpack-unorm8" "funpack-unorm8" "fpow") :test #'string=)))
                  (multiple-value-bind (rk oks) (grv-gpu-float-kind-sig op tp params)
                    (let* ((raw (getf p :body))
                           (daz-any (and (eq (getf fenv :denorm) :flush)
                                         (member op '("ftrunc" "ffloor" "fceil" "fround") :test #'string=)))
                           (body (grv-gpu-float-body raw params (if daz-any '(:u32) oks) rk fenv)))
                      (push (append (list :op op :rkind rk :params params :okinds oks :lanes 1 :body body)
                                    (and daz-any (list :daz-inputs params)))
                            tiles)
                      ;; Exact int/half -> f32 conversions (and exact grvexp transcendentals) match unflushed under :flush
                      (when (and (eq (getf fenv :denorm) :flush)
                                 (member op (if exact-p
                                                '("i2f" "u2f" "h2f" "frcp" "fsqrt" "frsq" "fex2" "flg2" "fsin" "fcos")
                                                '("i2f" "u2f" "h2f"))
                                         :test #'string=))
                        (let ((raw-norm (canon (apply-gpu-float-rules (float-literals raw)))))
                          (unless (equal raw-norm body)
                            (push (list :op op :rkind rk :params params :okinds oks :lanes 1 :body raw-norm) tiles))))
                      (when (string= op "h2f")
                        (let ((bf '(fcvt :f32 :f16 :rne (bit-field a 0 16))))
                          (push (list :op op :rkind :f32 :params '(a) :okinds '(:u32) :lanes 1 :body bf) tiles)
                          (when (eq (getf fenv :denorm) :flush)
                            (push (list :op op :rkind :f32 :params '(a) :okinds '(:u32) :lanes 1
                                        :body (grv-gpu-float-body bf '(a) '(:u32) :f32 fenv))
                                  tiles))))
                      (when (member op '("fmin" "fmax") :test #'string=)
                        (let* ((cmp (if (string= op "fmin") '(flt :f32 b a) '(flt :f32 a b)))
                               (alt `(if (fnan-p :f32 a) b (if (fnan-p :f32 b) a (if (= ,cmp 1) b a)))))
                          (push (list :op op :rkind rk :params '(a b) :okinds '(:f32 :f32) :lanes 1
                                      :body (grv-gpu-float-body alt '(a b) '(:f32 :f32) rk fenv))
                                tiles))))))))
            (let ((out (append
                        (nreverse tiles)
                        (list
                         (list :op :fabs :rkind :f32 :params '(a) :okinds '(:f32) :lanes 1
                               :body (grv-gpu-float-body '(fabs :f32 a) '(a) '(:f32) :f32 fenv))
                         (list :op :fneg :rkind :f32 :params '(a) :okinds '(:f32) :lanes 1
                               :body (grv-gpu-float-body '(fneg :f32 a) '(a) '(:f32) :f32 fenv))
                         (list :op "select" :rkind :f32 :params '(c a b) :okinds '(:bool :f32 :f32) :lanes 1
                               :body '(if (= c 1) a b))
                         (list :op :bitcast :rkind :u32 :params '(a) :okinds '(:f32) :lanes 1
                               :body 'a))
                        (and (eq (getf fenv :denorm) :flush)
                             (list (list :op :fdaz :rkind :f32 :params '(a) :okinds '(:f32) :lanes 1
                                         :body '(fdaz :f32 a))))
                        (grv-gpu-f64-tiles fenv)
                        (grv-gpu-tex-tiles))))
              (push (cons ck out) *grv-gpu-float-tiles*)
              out)))))

  (defun grv-gpu-leaf-p (expr kind leaves)
    "GPU-SCALAR-LEAF-P plus 64-bit integer constants for :f64 leaves."
    (or (gpu-scalar-leaf-p expr kind leaves)
        (and (eq kind :f64) (integerp expr) (<= 0 expr #xFFFFFFFFFFFFFFFF))))

  (defun grv-daz-flushed-p (expr)
    "Is binary32 float EXPR provably invariant under FDAZ (zero, normal, Inf, NaN)?"
    (cond ((integerp expr)
           (or (= (ldb (byte 31 0) expr) 0) (>= (ldb (byte 8 23) expr) 1)))
          ((not (consp expr)) nil)
          ((and (member (car expr) '(fdaz fftz fround-int int-to-f)) (eq (second expr) :f32)) t)
          ((and (member (car expr) '(fneg fabs)) (eq (second expr) :f32) (= (length expr) 3))
           (grv-daz-flushed-p (third expr)))
          ((and (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) 31))
           (grv-daz-flushed-p (third expr)))
          ((and (eq (car expr) 'logxor) (= (length expr) 3) (eql (third expr) #x80000000))
           (grv-daz-flushed-p (second expr)))
          ((and (eq (car expr) 'if) (= (length expr) 4))
           (and (grv-daz-flushed-p (third expr)) (grv-daz-flushed-p (fourth expr))))
          (t nil)))

  (defun grv-gpu-bind-target (tile p k target)
    "Host-neutral bind-target guards for DAZ inputs, width-checked conversions, 64-bit pack/unpack, and unsigned operands."
    (let ((base (gpu-scalar-bind-target tile p k target)))
      (when (eq base :reject) (return-from grv-gpu-bind-target :reject))
      (let ((op (getf tile :op)))
        (cond ((and (member p (getf tile :daz-inputs)) (not (grv-daz-flushed-p base)))
               :reject)
              ((or (equal op "trunc64") (equal op "hi64"))
               (if (or (mentions-p base '(:f64))
                       (let ((w (uwidth base)))
                         (and w (> w 32) (not (and (consp base) (member (car base) '(+ - *)))))))
                   base :reject))
              ;; a uint operand that the kind reads whole is within 32 bits, in each arm of a choice made at translation
              ((and (eq k :u32) (not (low-bits-only-p (getf tile :body) p 32 (eq (getf tile :rkind) :u32)))) (or (gpu-word-arms base) :reject))
              (t base)))))

  (defun grv-gpu-cost (op kind)
    "Uniform tile cost for host-neutral core:grv selection (zero cost for bitcast identity)."
    (declare (ignore kind))
    (if (eq op :bitcast) 0 1))

  (defun grv-gpu-f64-alternatives (expr kind)
    "Host-neutral :f64 scalar identities: zero-low-word shift packing, abs/neg, widening fcvt, unordered/min/max."
    (when (consp expr)
      (let ((out nil))
        (when (and (eq kind :f64) (mentions-p expr '(fconst)))
          (let ((fl (float-literals expr)))
            (unless (equal fl expr) (push fl out))))
        (cond ((and (eq kind :f64) (eq (car expr) 'ash) (= (length expr) 3) (eql (third expr) 32))
               (push `(logior 0 (ash ,(second expr) 32)) out))
              ((and (eq kind :f64) (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) 63))
               (push `(fabs :f64 ,(third expr)) out))
              ((and (eq kind :f64) (eq (car expr) 'logxor) (= (length expr) 3)
                    (or (eql (third expr) #x8000000000000000) (eql (second expr) #x8000000000000000)))
               (let ((x (if (eql (third expr) #x8000000000000000) (second expr) (third expr))))
                 (push `(fneg :f64 ,x) out)))
              ((and (eq kind :f64) (eq (car expr) 'fftz) (eq (second expr) :f64) (= (length expr) 3)
                    (consp (third expr)) (eq (car (third expr)) 'fcvt)
                    (eq (second (third expr)) :f64) (member (third (third expr)) '(:f16 :f32)))
               (push (third expr) out))
              ((and (eq kind :f64) (eq (car expr) 'fcvt) (= (length expr) 5) (eq (second expr) :f64))
               (cond ((eq (third expr) :f16)
                      (push `(fcvt :f64 :f32 :rne (fcvt :f32 :f16 :rne ,(fifth expr))) out))
                     ((and (eq (third expr) :f32) (not (member (fourth expr) '(0 :rne))))
                      (push `(fcvt :f64 :f32 :rne ,(fifth expr)) out))))
              ((and (eq (car expr) 'funord) (eq (second expr) :f64) (= (length expr) 4))
               (let ((a (third expr)) (b (fourth expr)))
                 (push `(logior (logxor (feq :f64 ,a ,a) 1) (logxor (feq :f64 ,b ,b) 1)) out)))
              ((and (eq kind :f64) (member (car expr) '(fmin fmax)) (eq (second expr) :f64) (= (length expr) 4))
               (destructuring-bind (a b) (cddr expr)
                 (let ((lo (if (eq (car expr) 'fmin) a b)) (hi (if (eq (car expr) 'fmin) b a)))
                   (push `(if (fnan-p :f64 ,a) #x7FF8000000000000
                              (if (fnan-p :f64 ,b) #x7FF8000000000000
                                  (if (= (flt :f64 ,a ,b) 1) ,lo
                                      (if (= (flt :f64 ,b ,a) 1) ,hi
                                          (if (= (bit-field (ash ,a -32) 31 1) 1) ,lo ,hi)))))
                         out)))))
        out)))

  (defun grv-gpu-i2f-alternatives (expr kind)
    "Widen sub-32-bit signed integers in int-to-f to 32-bit sext so i2f/i2d match."
    (declare (ignore kind))
    (when (and (consp expr) (eq (car expr) 'int-to-f) (= (length expr) 4)
               (member (second expr) '(:f32 :f64))
               (consp (fourth expr)) (eq (car (fourth expr)) 'sext)
               (integerp (second (fourth expr))) (< (second (fourth expr)) 32))
      (list `(int-to-f ,(second expr) ,(third expr) (sext 32 (wrap 32 ,(fourth expr)))))))

  (defun grv-gpu-flush-fapprox-alternatives (expr)
    "Under :any-nan + :denorm :flush, rewrite fapprox over flushed f32 ops to their core:grv forms."
    (when (mentions-p expr '(fapprox))
      (let* ((rw (grv-flush-fapprox-form expr))
             (r (and rw (float-literals (float-relax rw)))))
        (when (and r (not (equal r expr))) (list r)))))

  (defun grv-gpu-any-nan-rnd-relax (expr kind)
    "Under :any-nan, allow directed rounding modes on float arithmetic and conversions to relax to :rne."
    (declare (ignore kind))
    (cond ((and (consp expr)
                (member (car expr) '(fadd fsub fmul ffma int-to-f))
                (member (second expr) '(:f16 :f32 :f64))
                (member (third expr) '(2 3 4 :rtz :rup :rdn)))
           (list `(,(car expr) ,(second expr) :rne ,@(cdddr expr))))
          ((and (consp expr)
                (eq (car expr) 'fcvt)
                (member (second expr) '(:f16 :f32 :f64))
                (member (third expr) '(:f16 :f32 :f64))
                (member (fourth expr) '(2 3 4 :rtz :rup :rdn)))
           (list `(fcvt ,(second expr) ,(third expr) :rne ,@(cddddr expr))))))

  (defun grv-gpu-alternatives (expr kind)
    "Host-neutral core:grv scalar alternatives over GPU-DXIL-BIT-ALTERNATIVES, :f64, exact fapprox, and sub-32 i2f."
    (let ((base (append (grv-gpu-i2f-alternatives expr kind)
                        (grv-gpu-f64-alternatives expr kind)
                        (let ((fa (and (mentions-p expr '(fapprox)) (grv-fapprox-exact-form expr))))
                          (and fa (list (float-literals fa))))
                        (gpu-dxil-bit-alternatives expr kind))))
      (when (consp expr)
        (cond
          ;; Integer/bool comparisons: flip > and >= to < and <=, bool = and /= to bxor/bnot
          ((and (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr)))
           (let ((c (second expr)))
             (case (first c)
               (>  (when (= (length c) 3) (push `(b2i (< ,(third c) ,(second c))) base)))
               (>= (when (= (length c) 3) (push `(b2i (<= ,(third c) ,(second c))) base)))
               (=  (when (and (= (length c) 3) (eql (uwidth (second c)) 1) (eql (uwidth (third c)) 1))
                     (push `(logxor (logxor ,(second c) ,(third c)) 1) base)))
               (/= (when (and (= (length c) 3) (eql (uwidth (second c)) 1) (eql (uwidth (third c)) 1))
                     (push `(logxor ,(second c) ,(third c)) base)))
               (fnan-p (when (and (= (length c) 3) (member (second c) '(:f32 :f64)))
                         (push `(logxor (feq ,(second c) ,(third c) ,(third c)) 1) base)))
               (finf-p (when (and (= (length c) 3) (eq (second c) :f32))
                         (push `(b2i (= (logand ,(third c) #x7FFFFFFF) #x7F800000)) base))))))
          ;; popcnt / clz / ctz -> core:grv popcnt / clz / popcnt
          ((and (eq (car expr) 'popcnt) (eql (second expr) 32) (= (length expr) 3))
           (push `(logcount ,(third expr)) base))
          ((and (eq (car expr) 'clz) (eql (second expr) 32) (= (length expr) 3))
           (push `(- 32 (integer-length ,(third expr))) base))
          ((and (eq (car expr) 'ctz) (eql (second expr) 32) (= (length expr) 3))
           (let ((v (third expr)))
             (push `(logcount (logand (wrap 32 (lognot ,v)) (wrap 32 (- ,v 1)))) base)))
          ;; Unordered float test -> NaN(a) | NaN(b)
          ((and (eq (car expr) 'funord) (eq (second expr) :f32) (= (length expr) 4))
           (let ((a (third expr)) (b (fourth expr)))
             (push `(logior (logxor (feq :f32 ,a ,a) 1) (logxor (feq :f32 ,b ,b) 1)) base)))
          ;; Flushed NaN/Inf predicates strip redundant fdaz
          ((and (eq (car expr) 'fnan-p) (eq (second expr) :f32) (= (length expr) 3)
                (consp (third expr)) (eq (car (third expr)) 'fdaz) (= (length (third expr)) 3))
           (push `(fnan-p :f32 ,(third (third expr))) base))
          ;; 64-bit word-aligned and sub-word (8/16-bit) global and 32-bit local memory accesses -> window/local tile forms
          ((and (eq (car expr) 'le-mem) (eql (second expr) 32) (= (length expr) 3))
           (let ((a64 (grvxl-aligned-word64 (third expr)))) (when a64 (push `(le-mem 32 ,a64) base))))
          ((and (eq (car expr) 'le-store) (eql (second expr) 32) (= (length expr) 4))
           (let ((a64 (grvxl-aligned-word64 (third expr)))) (when a64 (push `(le-store 32 ,a64 (wrap 32 ,(fourth expr))) base))))
          ((and (eq (car expr) 'le-store) (member (second expr) '(8 16)) (= (length expr) 4))
           (let* ((b (second expr)) (a (third expr)) (v (fourth expr)) (a64 (grvxl-byte-addr64 a))
                  (vw (if (and (consp v) (eq (car v) 'wrap) (eql (second v) b)) v `(wrap ,b ,v))))
             (cond ((and a64 (or (not (equal a64 a)) (not (equal vw v)))) (push `(le-store ,b ,a64 ,vw) base))
                   ((and (not a64) (not (and (consp a) (eq (car a) 'wrap) (eql (second a) 32))))
                    (push `(le-store ,b (wrap 32 ,a) ,vw) base)))))
          ((and (eq (car expr) 'smem-read) (eql (second expr) 32) (= (length expr) 4))
           (let ((a32 (gpu-scalar-aligned-word (if (and (consp (third expr)) (eq (car (third expr)) 'wrap)) (third expr) (list 'wrap 32 (third expr)))))) (when (and a32 (not (equal a32 (third expr)))) (push `(smem-read 32 ,a32 ,(fourth expr)) base))))
          ((and (eq (car expr) 'smem-write) (eql (second expr) 32) (= (length expr) 5))
           (let ((a32 (or (gpu-scalar-aligned-word (if (and (consp (third expr)) (eq (car (third expr)) 'wrap)) (third expr) (list 'wrap 32 (third expr)))) (third expr)))
                 (v32 (if (and (consp (fourth expr)) (eq (car (fourth expr)) 'wrap) (eql (second (fourth expr)) 32)) (fourth expr) `(wrap 32 ,(fourth expr)))))
             (when (or (not (equal a32 (third expr))) (not (equal v32 (fourth expr)))) (push `(smem-write 32 ,a32 ,v32 ,(fifth expr)) base))))
          ;; UB-guarded fcvt-to-int -> core:grv's saturating f2u / f2i (never strip real clamp branches!)
          ((and (eq kind :u32) (eq (car expr) 'if) (= (length expr) 4)
                (or (equal (third expr) '(undefined-behavior))
                    (equal (fourth expr) '(undefined-behavior))))
           (let ((f (if (equal (third expr) '(undefined-behavior)) (fourth expr) (third expr))))
             (when (and (consp f) (eq (car f) 'fcvt-to-int) (eq (second f) :f32) (eq (third f) :rtz))
               (cond ((and (eql (fifth f) 0) (eql (sixth f) 4294967295))
                      (push `(fcvt-to-int :f32 :rtz ,(fourth f) 0 4294967295) base))
                     ((and (eql (fifth f) -2147483648) (eql (sixth f) 2147483647))
                      (push `(wrap 32 (fcvt-to-int :f32 :rtz ,(fourth f) -2147483648 2147483647)) base))))))))
      base))

  (defun grv-gpu-any-nan-alternatives (expr kind &key flush relax-ffma)
    "GRV-GPU-ALTERNATIVES plus :any-nan FLOAT-RELAXATIONS, directed-rounding relaxation, and fsub(-0.0, a)."
    (let* ((*float-relax-ffma* relax-ffma)
           (out (append (and flush (grv-gpu-flush-fapprox-alternatives expr))
                        (float-relaxations expr)
                        (grv-gpu-any-nan-rnd-relax expr kind)
                        (grv-gpu-alternatives expr kind))))
      (when (and (eq kind :f32) (consp expr) (eq (car expr) 'logxor)
                 (= (length expr) 3) (eql (third expr) #x80000000))
        (push `(fsub :f32 :rne #x80000000 ,(second expr)) out))
      out))

  (defun grv-gpu-int-host ()
    "Host table of the host-neutral 32-bit integer core:grv lane view (:grv-gpu-int)."
    (list :tiles #'grv-gpu-int-tiles :leaf-p #'grv-gpu-leaf-p :cost #'grv-gpu-cost
          :operand #'gpu-operand-value :bind-target #'grv-gpu-bind-target :write-kind #'gpu-scalar-write-kind
          :unify-hook #'grv-op-unify-hook :alternatives #'grv-gpu-alternatives))

  (define-isel-host :grv-gpu-int
    :tiles grv-gpu-int-tiles :leaf-p grv-gpu-leaf-p :cost grv-gpu-cost
    :operand gpu-operand-value :bind-target grv-gpu-bind-target :write-kind gpu-scalar-write-kind
    :unify-hook grv-op-unify-hook :alternatives grv-gpu-alternatives)

  (define-isel-host :grv-gpu-mem
    :tiles grv-gpu-mem-tiles :leaf-p grv-gpu-leaf-p :cost grv-gpu-cost
    :operand gpu-operand-value :bind-target grv-gpu-bind-target :write-kind gpu-scalar-write-kind
    :unify-hook grv-op-unify-hook :alternatives grv-gpu-alternatives
    :memory (:order :le :read le-mem :write le-store :address-width 32))

  (defun grv-gpu-spv-tiles ()
    "Integer + 32/64-bit window + texture tiles (no float tiles): fallback host when float modes are unavailable."
    (append (grv-gpu-mem64-tiles) (grv-gpu-tex-tiles)))

  (define-isel-host :grv-gpu-spv
    :tiles grv-gpu-spv-tiles :leaf-p grv-gpu-leaf-p :cost grv-gpu-cost
    :operand gpu-operand-value :bind-target grv-gpu-bind-target :write-kind gpu-scalar-write-kind
    :unify-hook grv-op-unify-hook :alternatives grv-gpu-alternatives
    :memory (:order :le :read le-mem :write le-store :address-width 64))

  (defun grv-gpu-float-host (fenv &optional (policy :exact))
    "Host table of host-neutral core:grv integer + window + float + texture tiles under FENV and POLICY."
    (check-type policy (member :exact :any-nan))
    (let ((flush (eq (getf fenv :denorm) :flush))
          (exact-p (eq policy :exact))
          (relax-ffma (eq (getf fenv :fma :unset) nil))
          (addr64 (not (eq (getf fenv :fma :unset) :unset))))
      (list :fenv fenv :policy policy
            :tiles (if addr64
                       (lambda () (append (grv-gpu-mem64-tiles) (grv-gpu-float-tiles fenv exact-p)))
                       (lambda () (append (grv-gpu-mem-tiles) (grv-gpu-float-tiles fenv exact-p))))
            :leaf-p #'grv-gpu-leaf-p :cost #'grv-gpu-cost :operand #'gpu-operand-value
            :bind-target #'grv-gpu-bind-target :write-kind #'gpu-scalar-write-kind
            :unify-hook #'grv-op-unify-hook
            :memory (if addr64
                        '(:order :le :read le-mem :write le-store :address-width 64)
                        '(:order :le :read le-mem :write le-store :address-width 32))
            :alternatives (ecase policy
                            (:exact #'grv-gpu-alternatives)
                            (:any-nan (lambda (expr kind)
                                        (grv-gpu-any-nan-alternatives expr kind :flush flush :relax-ffma relax-ffma)))))))

  (dolist (spec '((:grv-gpu-float :preserve :exact :unset)
                  (:grv-gpu-float-flush :flush :exact :unset)
                  (:grv-gpu-float-any :preserve :any-nan :unset)
                  (:grv-gpu-float-flush-any :flush :any-nan :unset)
                  (:grv-gpu-float-nofma :preserve :exact nil)
                  (:grv-gpu-float-flush-nofma :flush :exact nil)
                  (:grv-gpu-float-any-nofma :preserve :any-nan nil)
                  (:grv-gpu-float-flush-any-nofma :flush :any-nan nil)
                  (:grv-gpu-float-fma :preserve :exact t)
                  (:grv-gpu-float-flush-fma :flush :exact t)
                  (:grv-gpu-float-any-fma :preserve :any-nan t)
                  (:grv-gpu-float-flush-any-fma :flush :any-nan t)))
    (let* ((fenv (append (list :denorm (second spec) :nan :preserve)
                         (unless (eq (fourth spec) :unset) (list :fma (fourth spec)))))
           (h (cons (first spec) (grv-gpu-float-host fenv (third spec)))))
      (setq *isel-hosts* (cons h (remove (car h) *isel-hosts* :key #'car)))))

  (defun grvxl-resolve-host (h)
    "Map legacy per-IR GPU host keywords (:dxil-*, :spv-*) to host-neutral :grv-gpu-* hosts."
    (case h
      (:dxil-gpu :grv-gpu-mem)
      (:dxil-float :grv-gpu-float)
      (:dxil-float-flush :grv-gpu-float-flush)
      (:dxil-float-any :grv-gpu-float-any-nofma)
      (:dxil-float-flush-any :grv-gpu-float-flush-any-nofma)
      (:spv-scalar :grv-gpu-spv)
      (:spv-float :grv-gpu-float-nofma)
      (:spv-float-flush :grv-gpu-float-flush-nofma)
      (:spv-float-any :grv-gpu-float-any-nofma)
      (:spv-float-flush-any :grv-gpu-float-flush-any-nofma)
      (:spv-float-fma :grv-gpu-float-fma)
      (:spv-float-flush-fma :grv-gpu-float-flush-fma)
      (:spv-float-any-fma :grv-gpu-float-any-fma)
      (:spv-float-flush-any-fma :grv-gpu-float-flush-any-fma)
      (otherwise h)))

  (defun grvxl-modes (fenv)
    "Float modes a module under FENV declares."
    (append (and (eq (getf fenv :nan) :preserve) '(:nan-preserve))
            (case (getf fenv :denorm) (:preserve '(:denorm-preserve)) (:flush '(:denorm-flush)))))

  (defun grvxl-entries (hosts &optional device-modes spv-p)
    "Resolve HOSTS into (name table fenv policy missing) tuples, filtering by DEVICE-MODES on :spv."
    (if (not spv-p)
        (loop for raw in hosts
              for h = (grvxl-resolve-host raw)
              for table = (if (keywordp h) (isel-host h) h)
              collect (list h table (getf table :fenv) (or (getf table :policy) :exact) 0))
        (or (loop for raw in hosts
                  for h = (grvxl-resolve-host raw)
                  for table = (if (keywordp h) (isel-host h) h)
                  for fenv = (getf table :fenv)
                  for policy = (or (getf table :policy) :exact)
                  for missing = (set-difference (grvxl-modes fenv) device-modes)
                  unless (or (and missing (eq policy :exact))
                             (and (getf fenv :fma) (not (member :fma device-modes))))
                    collect (list h table fenv policy (if missing 1 0)))
            (list (list :grv-gpu-spv (isel-host :grv-gpu-spv) nil :exact 0)))))

  (defun grvxl-combine-for (isa e combine)
    "Under :any-nan, also combine RND with float modifiers so directed rounding lowers cleanly."
    (if (and (eq (fourth e) :any-nan) (listp combine))
        (let* ((pkg (symbol-package isa))
               (extra (loop for names in '(("RND" "FMZ") ("RND" "NEG-B") ("RND" "SAT") ("RND" "NEG-C")
                                           ("RND" "FTZ") ("RND" "NEG-A") ("RND" "ABS-A") ("RND" "ABS-B")
                                           ("RND" "SIGNED") ("RND" "INT-RND")
                                           ("RND" "FMZ" "NEG-B") ("RND" "FMZ" "SAT")
                                           ("RND" "NEG-B" "SAT") ("RND" "NEG-B" "NEG-C")
                                           ("RND" "FTZ" "SAT"))
                            for syms = (mapcar (lambda (s) (find-symbol s pkg)) names)
                            when (every #'identity syms) collect syms)))
          (append combine extra))
        combine))

  (defun grvxl-array-banks (decl max-banks &optional spv-p)
    (let ((n (or (getf (cdr decl) :banks) (if spv-p 64 max-banks))))
      (and (integerp n) (<= 1 n (if spv-p 64 18)) n)))

  (defun grvxl-array-cost (decl &optional spv-p)
    (cond (spv-p (if (getf (cdr decl) :storage) 30 1000000))
          ((grvxl-array-banks decl 4) 4)
          (t 1000000)))

  ;; ---- build time: gpuxl emitter hooks onto core:grv ----------------------------------------------

  (defun grvxl-float-op-p (key)
    "True when operation KEY computes with or produces a float."
    (destructuring-bind (op kind nargs) key
      (declare (ignore nargs))
      (or (member kind '(:f32 :f64))
          (member op '(:fabs :fneg :fabs64 :fneg64 :fceil64 :frsq64))
          (member op '("pack64" "trunc64" "hi64" "select64") :test #'equal)
          (and (consp op) (eq (car op) :tex) (not (eq (second op) :query)))
          (and (stringp op) (grv-kind-prop op :float) t))))

  (defun grvxl-f32-exact-op-p (op)
    "True when f32 operation OP preserves non-subnormal invariants without explicit FTZ."
    (or (member op '(:fabs :fneg))
        (member op '("select" "i2f" "u2f" "h2f" "ftrunc" "ffloor" "fceil" "fround") :test #'equal)))

  (defun grvxl-leaf-form (name x kind arrays)
    "Form emitting an encoded core:grv node (+ id 1, 0 = none) for gpuxl leaf X of KIND."
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      (cond ((eq kind :handle) (gpuxl-common-leaf-form name x kind arrays :allow-array-handle t))
            ((and *gpuxl-lane* (consp x) (eq (car x) :slot) (eq (second x) *gpuxl-lane*))
             `(,(s "LANE-LOAD") x))
            ((and (eq kind :f32) (integerp x))
             (let ((bits (ldb (byte 32 0) x)))
               (if (and (/= (ldb (byte 31 0) bits) 0) (= (ldb (byte 8 23) bits) 0))
                   `(progn (setf (,(s "FLOATS") x) 1)
                           (,(s "CONST-U32") x (if (= (,(s "FLUSH-MISSING") x) 1) ,(logand bits #x80000000) ,bits)))
                   `(progn (setf (,(s "FLOATS") x) 1) (,(s "CONST-U32") x ,bits)))))
            ((and (eq kind :f64) (integerp x))
             `(progn (setf (,(s "FLOATS") x) 1) (,(s "CONST-U64") x ,(ldb (byte 64 0) x))))
            ((eq kind :f32)
             `(let ((u ,(grvxl-leaf-form name x :u32 arrays)))
                (declare (type u32 u))
                (setf (,(s "FLOATS") x) 1)
                (if (= (,(s "FLUSH-MISSING") x) 1) (,(s "FLUSH-F32") x u) u)))
            ((integerp x)
             (if (eq kind :bool)
                 `(,(s "CONST-BOOL") x ,(if (= x 0) 0 1))
                 `(,(s "CONST-U32") x ,(ldb (byte 32 0) x))))
            (t (or (gpuxl-common-leaf-form name x kind arrays :allow-array-handle t)
                   (if (eq kind :bool)
                       `(,(s "CONST-BOOL") x (if (= ,x 0) 0 1))
                       `(,(s "CONST-U32") x (wrap 32 ,x))))))))

  (defun grvxl-op-form (name key &optional flush-envs)
    "Form emitting one core:grv step operation KEY = (op kind nargs) -> encoded node id (+ id 1)."
    (destructuring-bind (op kind nargs) key
      (flet ((s (suffix) (gpuxl-sym name suffix)))
        (let* ((fl-test (and flush-envs `(or ,@(loop for i in flush-envs collect `(= (,(s "ENV") x) ,i)))))
               (step
                (cond
                  ((eq op :bitcast) 'a)
                  ((eq op :fabs)
                   `(if (= (,(s "DRY") x) 1)
                        1
                        (let ((r (grv "and" (- a 1) (grv "const" :imm #x7FFFFFFF))))
                          (declare (type u32 r))
                          (+ 1 ,(if fl-test `(if ,fl-test (grvxl-flush-f32 r) r) 'r)))))
                  ((eq op :fneg)
                   `(if (= (,(s "DRY") x) 1)
                        1
                        (let ((r (grv "xor" (- a 1) (grv "const" :imm #x80000000))))
                          (declare (type u32 r))
                          (+ 1 ,(if fl-test `(if ,fl-test (grvxl-flush-f32 r) r) 'r)))))
                  ((eq op :fdaz)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grvxl-flush-f32 (- a 1)))))
                  ((eq op :fabs64)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grv "and64" (- a 1) (grv-const64 #x7FFFFFFFFFFFFFFF)))))
                  ((eq op :fneg64)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grv "xor64" (- a 1) (grv-const64 #x8000000000000000)))))
                  ((eq op :fceil64)
                   `(if (= (,(s "DRY") x) 1)
                        1
                        (let ((s64 (grv-const64 #x8000000000000000)))
                          (declare (type u32 s64))
                          (+ 1 (grv "xor64" (grv "ffloor64" (grv "xor64" (- a 1) s64)) s64)))))
                  ((eq op :frsq64)
                   `(if (= (,(s "DRY") x) 1)
                        1
                        (+ 1 (grv "fdiv64" (grv-const64 #x3FF0000000000000) (grv "fsqrt64" (- a 1))))))
                  ((eq op :ubfe32)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grvxl-ubfe32 (- a 1) (- b 1) (- c 1)))))
                  ((eq op :ibfe32)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grvxl-ibfe32 (- a 1) (- b 1) (- c 1)))))
                  ((eq op :umin)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grv "select" (grv "ult" (- a 1) (- b 1)) (- a 1) (- b 1)))))
                  ((eq op :umax)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grv "select" (grv "ult" (- b 1) (- a 1)) (- a 1) (- b 1)))))
                  ((eq op :smin)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grv "select" (grv "slt" (- a 1) (- b 1)) (- a 1) (- b 1)))))
                  ((eq op :smax)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grv "select" (grv "slt" (- b 1) (- a 1)) (- a 1) (- b 1)))))
                  ((eq op :bfi)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grvxl-bfi (- a 1) (- b 1) (- c 1) (- d 1)))))
                  ((eq op :umulhi)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grvxl-umulhi (- a 1) (- b 1)))))
                  ((eq op :smulhi)
                   `(if (= (,(s "DRY") x) 1) 1 (+ 1 (grvxl-smulhi (- a 1) (- b 1)))))
                  ((and (consp op) (eq (car op) :quad))
                   `(if (= (,(s "DRY") x) 1)
                        1
                        (+ 1 (grv ,(if (eq (second op) :swap) "quad-swap" "quad-bcast") (- a 1) :imm ,(third op)))))
                  ((and (consp op) (eq (car op) :window))
                   (case (second op)
                     (:load `(,(s "WINDOW-LOAD") x a)) (:load64 `(,(s "WINDOW-LOAD64") x a b c))
                     (:store `(,(s "WINDOW-STORE") x a b 32)) (:store8 `(,(s "WINDOW-STORE") x a b 8))
                     (:store16 `(,(s "WINDOW-STORE") x a b 16)) (:store64 `(,(s "WINDOW-STORE64") x a b c d 32))
                     (:store64-8 `(,(s "WINDOW-STORE64") x a b c d 8)) (:store64-16 `(,(s "WINDOW-STORE64") x a b c d 16))
                     (:local-load `(if (= (,(s "DRY") x) 1) 1 (let* ((ld (grv "local-load" (,(s "MEM") x) (- a 1))) (nl (,(s "NWIN-LD") x))) (declare (type u32 ld nl)) (when (>= nl 64) (,(s "FLUSH-WIN-LDS") x) (setq nl 0)) (setf (aref (,(s "WIN-LDS") x) nl) ld (,(s "NWIN-LD") x) (+ nl 1)) (+ 1 ld))))
                     (otherwise `(if (= (,(s "DRY") x) 1) 1 (progn (,(s "FLUSH-WIN-LDS") x) (setf (,(s "MEM") x) (grvxl-guarded-local-store (,(s "MEM") x) (,(s "GUARD-NODE") x) (- a 1) (- b 1))) 1)))))
                  ((and (consp op) (eq (car op) :array))
                   (let ((k (position (second op) *gpuxl-arrays* :key #'car)))
                     (unless k (error "define-grv-translator ~S: undeclared array ~S" name (second op)))
                     `(,(s "ARRAY-AT") x ,k a)))
                  ((and (consp op) (eq (car op) :tex))
                   (destructuring-bind (what dim mode flags comp) (cdr op)
                     (let ((wcode (ecase what (:sample 0) (:fetch 1) (:gather 2) (:query 3) (:grad 4) (:lod 5)))
                           (rest-args (loop for sym in (subseq '(b c d e f a6 a7 a8 a9) 0 (max 0 (- nargs 1)))
                                            collect `(if (= ,sym 0) 0 (- ,sym 1)))))
                       `(,(s "TEX") x ,wcode ,dim ,mode ,flags ,comp a
                         ,@rest-args ,@(make-list (max 0 (- 9 (max 0 (- nargs 1)))) :initial-element 0)))))
                  (t
                   (let ((args (loop for sym in (subseq '(a b c d e f) 0 nargs) collect `(- ,sym 1))))
                     `(if (= (,(s "DRY") x) 1)
                          1
                          (+ 1 (grv ,op ,@args))))))))
          (if (and (eq kind :f32) (not (grvxl-f32-exact-op-p op)))
              `(let ((res ,step))
                 (declare (type u32 res))
                 (if (= (,(s "FLUSH-MISSING") x) 1) (,(s "FLUSH-F32") x res) res))
              step)))))

  (defun grvxl-emitter ()
    "GPUXL emitter hooks for building core:grv RVSDG nodes."
    (list :leaf-form #'grvxl-leaf-form
          :bind (lambda (name) (declare (ignore name)) nil)
          :declare nil
          :bound nil
          :begin (lambda (name) `((setf (,(gpuxl-sym name "TEX-ID") x) 0)))))

  ;; ---- build time: control-flow forms over gpuxlf.lisp --------------------------------------------

  (defun grvxl-flow-slots (code-words stack)
    (let ((size (if stack (eval (getf stack :size)) 0)))
      `(,@(gpuxlf-slots code-words)
        (cnd 0 :type u32) (sel 0 :type u32) (next-blk 0 :type u32) (lastb 0 :type u32)
        (depth 0 :type u32)
        ,(gpuxl-arr-slot 'dstack :u32 (+ 1 (* 2 (max size 1)))))))

  (defun grvxl-flow-forms (name isa host tilings arrays skip decode bytes gzero &key allow-discard allow-dynamic const-read)
    (let* ((stack (core::find-stack isa nil))
           (size (if (and allow-dynamic stack) (eval (getf stack :size)) 0))
           (disc (and allow-discard (gpuxl-discard-slot isa)))
           (disc-k (and disc (gpuxl-slot-index name disc))))
      (multiple-value-bind (shared flow) (gpuxlf-forms name isa host tilings arrays skip decode bytes gzero :const-read const-read)
        (values
         (append
          shared
          (xlf-rename
           name
           `((defun xl-bool (x u)
               "Convert encoded u32/bool grv node ref U (+ id 1) to a raw core:grv +grv-bool+ node id."
               (declare (type xl-xl x) (type u32 u))
               (if (or (= (xl-dry x) 1) (= u 0))
                   0
                   (let ((n (- u 1)))
                     (declare (type u32 n))
                     (if (= (aref *grv-type* n) +grv-bool+)
                         n
                         (grv "ne" n (grv "const" :imm 0))))))

             (defun xl-cond-id (x index word pc eff c)
               "Encoded (+ 1 id) core:grv +grv-bool+ node of INDEX's guard AND condition of EFF (C static)."
               (declare (type xl-xl x) (type s32 index) (type (unsigned-byte ,(* 8 bytes)) word) (type u64 pc)
                        (type u8 eff) (type s64 c))
               (let* ((g-ref (if (= (xl-guard-static word) -1) (xl-guard-emit x word) 0))
                      (c-ref (if (= c -1) (xl-cond-emit x index word pc eff) 0)))
                 (declare (type u32 g-ref c-ref))
                 (if (= (xl-dry x) 1)
                     0
                     (let ((gb (if (/= g-ref 0) (xl-bool x g-ref) +grv-none+))
                           (cb (if (/= c-ref 0) (xl-bool x c-ref) +grv-none+)))
                       (declare (type u32 gb cb))
                       (+ 1 (cond ((and (/= gb +grv-none+) (/= cb +grv-none+)) (grv "band" gb cb))
                                  ((/= gb +grv-none+) gb)
                                  ((/= cb +grv-none+) cb)
                                  (t (grv-make (grv-kind "const") +grv-bool+ 1 0 0 0 0))))))))

             (defun xl-select (x c a b)
               "Encoded u32 grv select on encoded bool ref C (+ 1 id) between encoded refs A and B."
               (declare (type xl-xl x) (type u32 c a b))
               (if (= (xl-dry x) 1)
                   1
                   (+ 1 (grv "select" (- c 1) (- a 1) (- b 1)))))

             ,(gpuxlf-discard-form bytes disc-k '(xl-harness x) '(xl-const-u32 x 1))

             ,@(if (> size 0)
                   (gpuxlf-dyn-stack-forms
                    size :dry-p t
                    :dvar (lambda (k w) (if (= w 0) `(+ 1 ,k) `(+ ,(+ 1 size) ,k)))
                    :ld (lambda (p) `(aref (xl-dstack x) ,p))
                    :st (lambda (p v) `(setf (aref (xl-dstack x) ,p) ,v))
                    :c32 (lambda (v) `(grv "const" :imm ,v))
                    :c1 (lambda (v) `(+ 1 (grv-make (grv-kind "const") +grv-bool+ ,v 0 0 0 0)))
                    :cmp-eq (lambda (a b) `(+ 1 (grv "eq" ,a ,b)))
                    :cmp-ult (lambda (a b) `(+ 1 (grv "ult" ,a ,b)))
                    :band (lambda (a b) `(+ 1 (grv "band" (- ,a 1) (- ,b 1))))
                    :bor (lambda (a b) `(+ 1 (grv "bor" (- ,a 1) (- ,b 1))))
                    :add1 (lambda (a) `(grv "add" ,a (grv "const" :imm 1)))
                    :sel (lambda (c a b) `(grv "select" (- ,c 1) ,a ,b)))
                   '((defun xl-dyn-push (x c kind target)
                       (declare (type xl-xl x) (type u32 c kind target) (ignore x c kind target))
                       nil)
                     (defun xl-dyn-pop (x c kind next)
                       (declare (type xl-xl x) (type u32 c kind next) (ignore x c kind next))
                       (grv "const" :imm 0))))

             (defun xl-emit-block (x b n)
               "Emit guest basic block B into core:grv (or dry-run when XL-DRY=1) and set XL-NEXT-BLK."
               (declare (type xl-xl x) (type u32 b n))
               (let ((e (aref (xl-b-end x) b)))
                 (declare (type u32 e))
                 ,@(gpuxlf-block-body-forms
                    bytes skip '(xl-const-u32 x (xl-other x e))
                    :tail
                    `((when (= (xl-dry x) 0)
                        (cond ((= tm ,+xlt-none+) (setf (xl-next-blk x) (grv "const" :imm next)))
                              ((= tm ,+xlt-goto+)
                               (setf (xl-next-blk x)
                                     (grv "const" :imm (aref (xl-i-block x) (aref (xl-i-a x) e)))))
                              ((= tm ,+xlt-cond+)
                               (setf (xl-next-blk x)
                                     (grv "select" (- (xl-cnd x) 1)
                                          (grv "const" :imm (aref (xl-i-block x) (aref (xl-i-a x) e)))
                                          (grv "const" :imm next))))
                              ((= tm ,+xlt-cexit+)
                               (setf (xl-next-blk x)
                                     (grv "select" (- (xl-cnd x) 1)
                                          (grv "const" :imm (xl-exitb x))
                                          (grv "const" :imm next))))
                              ((= tm ,+xlt-pop+)
                               (setf (xl-next-blk x)
                                     (xl-dyn-pop x (if (= (aref (xl-i-c x) e) 1) 0 (xl-cnd x))
                                                 (aref (xl-i-a x) e) next)))
                              ((= tm ,+xlt-switch+)
                               (let ((first (aref (xl-i-vals x) e))
                                     (nc (aref (xl-i-nvals x) e))
                                     (nb-node (grv "const" :imm next))
                                     (sv (- (xl-sel x) 1)))
                                 (declare (type u32 first nc nb-node sv))
                                 (dotimes (k nc)
                                   (let* ((addr (aref (xl-vals x) (+ first k)))
                                          (rv (aref (xl-rvals x) (+ first k)))
                                          (tg (aref (xl-i-block x) (xl-index addr n))))
                                     (declare (type u32 addr rv tg))
                                     (setq nb-node (grv "select" (grv "eq" sv (grv "const" :imm rv))
                                                        (grv "const" :imm tg) nb-node))))
                                 (setf (xl-next-blk x) nb-node)))
                              (t (setf (xl-next-blk x) (grv "const" :imm (xl-exitb x)))))))))
               nil))))
         flow))))

  ;; ---- build time: backend compile form dispatch --------------------------------------------------

  (defun grvxl-backend-compile-form (name backend max-dwords any-nan-envs range &key entries device-modes
                                                                                     corner-set corner-storage cbank-set)
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      (ecase backend
        (:rdna
         `(progn
            (setq *grvrdna-no-params* 1)
            (let ((ndw (grvrdna-compile)))
              (declare (type u32 ndw))
              (setq *grvrdna-no-params* 0)
              (cond ((= ndw 0)
                     (,(s "FAIL") x (if (= *grvrdna-why* 1) ,+gpuxl-why-plan+ ,+gpuxl-why-room+)))
                    ((> ndw ,max-dwords)
                     (,(s "FAIL") x ,+gpuxl-why-room+))
                    (t
                     (dotimes (i ndw) (setf (aref (,(s "OUT") x) i) (aref *rd-code* i)))
                     (setf (,(s "COUNT") x) ndw
                           (,(s "VGPRS") x) *grvrdna-vgprs*
                           (,(s "SGPRS") x) *grvrdna-sgprs*))))))
        (:dxil
         (let ((cs (intern "+DXIL-STAGE-CS+" :isa.dxil))
               (vs (intern "+DXIL-STAGE-VS+" :isa.dxil))
               (ps (intern "+DXIL-STAGE-PS+" :isa.dxil)))
           `(let* ((dx-stage (cond ((= (,(s "HARNESS") x) 1) ,cs)
                                   ((= (,(s "STAGE") x) (gfx-code shade-stage vertex)) ,vs)
                                   ((= (,(s "STAGE") x) (gfx-code shade-stage fragment)) ,ps)
                                   (t ,cs)))
                   (rel ,(if any-nan-envs
                             `(if (or ,@(mapcar (lambda (e) `(= (,(s "ENV") x) ,e)) any-nan-envs)) 1 0)
                             0))
                   (nb (grvdxil-compile-iface dx-stage (,(s "IFACE") x) (,(s "IN-ATTR-TYPES") x)
                                              (,(s "OUT-RT-TYPES") x) (,(s "TEX-TYPES") x) rel ,range (,(s "FLIP-Y") x) (,(s "ORIGIN-BOTTOM") x) (,(s "DEPTH-NEG-ONE") x))))
              (declare (type u32 dx-stage rel nb))
              (if (= nb 0)
                  (,(s "FAIL") x (cond ((= *grvdxil-why* 1) ,+gpuxl-why-float+)
                                       ((= *grvdxil-why* 2) ,+gpuxl-why-plan+)
                                       ((= *grvdxil-why* 3) ,+gpuxl-why-range+)
                                       (t ,+gpuxl-why-room+)))
                  (progn
                    (when (> *gd-approx* 0)
                      (setf (,(s "RELAXED") x) (max (,(s "RELAXED") x) 1)))
                    (setf (,(s "COUNT") x) nb))))))
        (:spv
         `(let* ((env (,(s "ENV") x))
                 (has-fl (,(s "FLOATS") x))
                 (nan-p (if (= has-fl 0) 0
                            (case env
                              ,@(loop for e in entries for k from 0
                                      collect `(,k ,(if (and (member :nan-preserve (grvxl-modes (third e)))
                                                             (member :nan-preserve device-modes))
                                                        1 0)))
                              (otherwise 0))))
                 (den (if (= has-fl 0) 0
                          (case env
                            ,@(loop for e in entries for k from 0
                                    collect `(,k ,(case (getf (third e) :denorm)
                                                    (:preserve (if (member :denorm-preserve device-modes) 1 0))
                                                    (:flush (if (member :denorm-flush device-modes) 2 0))
                                                    (t 0))))
                            (otherwise 0))))
                 (fma (if (= has-fl 0) 0
                          (case env
                            ,@(loop for e in entries for k from 0
                                    collect `(,k ,(if (getf (third e) :fma) 1 0)))
                            (otherwise 0))))
                 (rel ,(if any-nan-envs
                           `(if (or ,@(mapcar (lambda (e) `(= env ,e)) any-nan-envs)) 1 0)
                           0))
                 (st-code (if (= (,(s "HARNESS") x) 1) (gfx-code shade-stage compute) (,(s "STAGE") x)))
                 (nw (grvspv-compile-spvxl st-code (,(s "SH") x) (,(s "WORDS") x) (,(s "HARNESS") x)
                                           ,(or corner-set 1) ,(or corner-storage 0) 1 1
                                           ,(or cbank-set 1) ,range nan-p den fma rel
                                           (,(s "RECONVERGE") x) has-fl (,(s "ORIGIN-BOTTOM") x))))
            (declare (type u8 env) (type u32 has-fl nan-p den fma rel st-code nw) (ignorable env))
            (when (= has-fl 0)
              (setf (,(s "MODES-MISSING") x) 0 (,(s "FLUSH-MISSING") x) 0))
            (if (= nw 0)
                (,(s "FAIL") x (cond ((= *grvspv-why* 1) ,+gpuxl-why-float+)
                                     ((= *grvspv-why* 2) ,+gpuxl-why-texture+)
                                     ((= *grvspv-why* 3) ,+gpuxl-why-range+)
                                     (t ,+gpuxl-why-room+)))
                  (progn
                    (when (> *gs-approx* 0)
                      (setf (,(s "RELAXED") x) (max (,(s "RELAXED") x) 1)))
                    (setf (,(s "SBUF") x) (aref *gs-sb* 1)
                          (,(s "COUNT") x) nw)))))))))

;;; ---- build time: DEFINE-GRV-TRANSLATOR macro ---------------------------------------------------

(defmacro define-grv-translator (name &key isa (host :grv-gpu-int) hosts (backend :rdna)
                                           (device-modes '(:nan-preserve :denorm-preserve :denorm-flush))
                                           decode guard skip arrays io track-handle const-read names
                                           (combine 2) (code-words 4096) (max-dwords 16384)
                                           (max-banks 2) (uniform-range 8256))
    "Generate a host-neutral static-Lisp run-time translator NAME from guest ISA onto core:grv, lowered by BACKEND."
    (let* ((combine (if (and combine (symbolp combine)) (symbol-value combine) combine))
           (rdna-p (eq backend :rdna))
           (spv-p (eq backend :spv))
           (entries (grvxl-entries (or hosts (list host)) device-modes spv-p))
           (host-tab (second (first entries)))
           (arr-cost (if rdna-p (lambda (d) (declare (ignore d)) 4)
                         (lambda (d) (grvxl-array-cost d spv-p))))
           (all-tilings (mapcar (lambda (e)
                                  (pair-search (format nil "grvxl ~(~A~) ~(~A~) ~(~A~)"
                                                       name (core::isa-key (core::find-isa isa)) (first e))
                                               (lambda ()
                                                 (guest-search isa (gpuxl-array-host (second e) arrays arr-cost)
                                                               :names names :combine (grvxl-combine-for isa e combine)))))
                                entries))
           (gpr (gpuxl-gpr-file isa))
           (gcount (core::rf-count gpr))
           (gzero (core::rf-zero gpr))
           (width (core::isa-width (core::find-isa isa)))
           (bytes (floor width 8))
           (end (gpuxl-end-slot isa))
           (lane (gpuxl-lane-slot isa))
           (*gpuxl-io* io)
           (*gpuxl-ufiles* (gpuxl-collect-ufiles isa io))
           (uf-count (reduce #'+ *gpuxl-ufiles* :key #'second :initial-value 0))
           (uf-zeros (loop for u in *gpuxl-ufiles* when (third u) collect (+ (fourth u) (third u))))
           (in-count (gpuxl-io-count isa (getf io :in)))
           (out-count (gpuxl-io-count isa (getf io :out)))
           (slots (remove-if (lambda (s) (or (eq (car s) 'npc) (and end (eq (car s) end)) (and lane (eq (car s) lane))))
                             (guest-slots isa)))
           (nslots (length slots))
           (huf (min uf-count (max 0 (- 128 nslots 32))))
           (hregs (- 128 nslots huf))
           (disc (and (not rdna-p) (gpuxl-discard-slot isa)))
           (disc-k (and disc (position (symbol-name disc) slots :key (lambda (s) (symbol-name (car s))) :test #'string=)))
           (dyn-size (let ((st (core::find-stack isa nil))) (if (and (not rdna-p) st) (eval (getf st :size)) 0)))
           (any-nan-envs (loop for e in entries for i from 0 when (eq (fourth e) :any-nan) collect i))
           (flush-envs (loop for e in entries for i from 0 when (eq (getf (third e) :denorm) :flush) collect i))
           (corner-decl (and spv-p (find-if (lambda (d) (getf (cdr d) :storage)) arrays)))
           (corner-storage (and corner-decl (getf (cdr corner-decl) :storage)))
           (corner-set (if corner-decl (getf (cdr corner-decl) :set 1) 1))
           (cbank-set (if arrays (getf (cdr (first arrays)) :set 1) 1))
           (tab (gpuxl-sym name "STEPS"))
           (xtab (gpuxl-sym name "EXTRA")))
      (let ((*gpuxl-slots* slots)
            (*gpuxl-lane* lane)
            (*gpuxl-arrays* arrays)
            (*gpuxl-max-args* 10)
            (*gpuxl-rows* nil) (*gpuxl-extra* nil) (*gpuxl-ops* nil) (*gpuxl-max-steps* 1) (*gpuxl-max-tests* 1)
            (*gpuxl-emitter* (grvxl-emitter)))
        (multiple-value-bind (flow-forms flow)
            (grvxl-flow-forms name isa host-tab (first all-tilings) arrays skip decode bytes gzero
                              :allow-discard (not rdna-p) :allow-dynamic (not rdna-p) :const-read const-read)
          (multiple-value-bind (fns cases)
              (gpuxl-multi-host-emitters name isa entries all-tilings flow end arrays width
                                         #'gpu-float-insn-p
                                         (lambda (body pkg e)
                                           (gpu-relaxed-p body pkg
                                                          (if (and spv-p (not (getf (third e) :fma)))
                                                              '("FAPPROX" "CANON" "FNEG" "FFMA")
                                                              '("FAPPROX" "CANON" "FNEG")))))
            (let* ((guard-forms (gpuxl-guard-forms name (and guard (gpuxl-guard-plan isa host-tab guard)) arrays width))
                   (rows (reverse *gpuxl-rows*))
                   (ops (reverse *gpuxl-ops*))
                   (flat (or (loop for r in rows append r) (list 0 0 0 0 0 0 0)))
                   (extra (or (reverse *gpuxl-extra*) (list 0)))
                   (msteps (max *gpuxl-max-steps* 1))
                   (mtests (max *gpuxl-max-tests* 1))
                   (arr-words (mapcar (lambda (d) (or (getf (cdr d) :bank-words) 16384)) arrays)))
              (flet ((s (suffix) (gpuxl-sym name suffix)))
                `(progn
                   (defstruct (,(s "XL") (:conc-name ,(intern (format nil "~A-" (symbol-name name)) :isel)))
                     ,@(when rdna-p `(,(gpuxl-arr-slot 'out :u32 max-dwords) (vgprs 1 :type u32) (sgprs 24 :type u32)))
                     ,@(when spv-p
                         (let ((mk-sh (intern "MAKE-SPV-SHADER" :isa.spirv))
                               (tp-sh (intern "SPV-SHADER" :isa.spirv))
                               (mk-w (intern "MAKE-SPV-WORDS" :isa.spirv))
                               (tot-w (funcall (intern "SPV-TOTAL-WORDS" :isa.spirv))))
                           `((sh (,mk-sh) :type ,tp-sh)
                             (words (,mk-w) :type (simple-array (unsigned-byte 32) (,tot-w)))
                             (modes-missing 0 :type u1)
                             (sbuf 0 :type u32) (array-base 0 :type u32)
                             (corner-slots 0 :type u32) (tex-corner-mask 0 :type u32) (tex-corner-unfit 0 :type u32)
                             (fixed-point-size 0 :type u8) (alpha-test 0 :type u8)
                             (fallback 0 :type u8) (nfallback 0 :type u32) (reconverge 0 :type u1))))
                     ,@(gpuxl-core-slots code-words width msteps mtests)
                     ,@(gpuxl-stage-slots gcount uf-count nslots in-count out-count :unit-count (if spv-p 16 20))
                     (flush-missing 0 :type u1)
                     (harness 0 :type u1) (dry 0 :type u1) (any-dynamic 0 :type u1) (guard-node 0 :type u32)
                     ,(gpuxl-arr-slot 'gpr-used :u8 gcount) ,(gpuxl-arr-slot 'gpr-wr :u8 gcount)
                     ,(gpuxl-arr-slot 'uf-used :u8 (max uf-count 1)) ,(gpuxl-arr-slot 'uf-wr :u8 (max uf-count 1))
                     ,(gpuxl-arr-slot 'slot-used :u8 (max nslots 1)) ,(gpuxl-arr-slot 'slot-wr :u8 (max nslots 1))
                     ,(gpuxl-arr-slot 'out-used :u8 (max out-count 1)) ,(gpuxl-arr-slot 'out-wr :u8 (max out-count 1))
                     (in-attr-types 0 :type u32) (out-rt-types 0 :type u32) (tex-types 0 :type u64) (flip-y 0 :type u1) (origin-bottom 0 :type u1) (depth-neg-one 0 :type u1)
                     ,(gpuxl-arr-slot 'tex-dim :u8 20) ,(gpuxl-arr-slot 'tex-flags :u8 20)
                     ,(gpuxl-arr-slot 'tex-has-dim :u8 20) ,(gpuxl-arr-slot 'tex-key :u32 15)
                     (win-used 0 :type u1) ,(gpuxl-arr-slot 'win-lds :u32 64) (nwin-ld 0 :type u32)
                     (hbase 0 :type u32) (mem 0 :type u32) (cur-part 0 :type u8)
                     ,(gpuxl-arr-slot 'live-kind :u8 256) ,(gpuxl-arr-slot 'live-idx :u32 256)
                     (nvars 0 :type u32) ,(gpuxl-arr-slot 'save-vals :u32 3072)
                     ,@(grvxl-flow-slots code-words (and (not rdna-p) (core::find-stack isa nil))))

                   ,@(gpuxl-table-def-forms tab flat)
                   ,@(gpuxl-table-def-forms xtab extra)

                   ,@(when (eq backend :dxil)
                       `((defun ,(s "WORDS") (x)
                           "Byte vector backing the finished DXBC+DXIL container."
                           (declare (type ,(s "XL") x) (ignore x))
                           (,(intern "DXM-OUT" :isa.dxil) *gd-m*))))

                   ,(gpuxl-fail-form name)

                   (defun ,(s "CONST-U32") (x v)
                     (declare (type ,(s "XL") x) (type u32 v))
                     (if (= (,(s "DRY") x) 1) 1 (+ 1 (grv "const" :imm v))))

                   (defun ,(s "CONST-U64") (x v)
                     (declare (type ,(s "XL") x) (type u64 v))
                     (if (= (,(s "DRY") x) 1) 1 (+ 1 (grv-const64 v))))

                   (defun ,(s "CONST-BOOL") (x v)
                     (declare (type ,(s "XL") x) (type u32 v))
                     (if (= (,(s "DRY") x) 1)
                         1
                         (+ 1 (grv-make (grv-kind "const") +grv-bool+ (if (= v 0) 0 1) 0 0 0 0))))

                   (defun ,(s "FLUSH-F32") (x u)
                     (declare (type ,(s "XL") x) (type u32 u))
                     (if (= (,(s "DRY") x) 1) 1 (+ 1 (grvxl-flush-f32 (- u 1)))))

                   (defun ,(s "LANE-LOAD") (x)
                     (declare (type ,(s "XL") x))
                     (if (= (,(s "DRY") x) 1)
                         1
                         (+ 1 (if (= (,(s "HARNESS") x) 1)
                                  (grv "and" (grv "local-id" :imm 0) (grv "const" :imm 31))
                                  (grv "lane-id")))))

                   (macrolet ((ssa-ld (arr used idx)
                                (list 'if (list '= (list ',(s "DRY") 'x) 1)
                                      (list 'progn (list 'setf (list 'aref (list used 'x) idx) 1) 1)
                                      (list '+ 1 (list 'aref (list arr 'x) idx))))
                              (ssa-st (arr used wr idx v)
                                (list 'if (list '= (list ',(s "DRY") 'x) 1)
                                      (list 'progn (list 'setf (list 'aref (list used 'x) idx) 1
                                                               (list 'aref (list wr 'x) idx) 1) 0)
                                      (list 'let (list (list 'nv (list '- v 1))
                                                       (list 'gn (list ',(s "GUARD-NODE") 'x)))
                                            '(declare (type u32 nv gn))
                                            (list 'setf (list 'aref (list arr 'x) idx)
                                                  (list 'if '(/= gn 0)
                                                        (list 'grv "select" '(- gn 1) 'nv (list 'aref (list arr 'x) idx))
                                                        'nv))
                                            0))))

                     (defun ,(s "GPR-LOAD") (x r)
                       (declare (type ,(s "XL") x) (type u32 r))
                       (cond ((>= r ,gcount) (,(s "FAIL") x ,+gpuxl-why-file+))
                             ,@(and gzero `(((= r ,gzero) (,(s "CONST-U32") x 0))))
                             (t (ssa-ld ,(s "GPR") ,(s "GPR-USED") r))))

                     (defun ,(s "GPR-STORE") (x r v)
                       (declare (type ,(s "XL") x) (type u32 r v))
                       (cond ((>= r ,gcount) (,(s "FAIL") x ,+gpuxl-why-file+))
                             ,@(and gzero `(((= r ,gzero) 0)))
                             (t (ssa-st ,(s "GPR") ,(s "GPR-USED") ,(s "GPR-WR") r v))))

                     (defun ,(s "UF-LOAD") (x fi r)
                       (declare (type ,(s "XL") x) (type u32 fi r) (ignorable x fi r))
                       ,(if *gpuxl-ufiles*
                            `(case fi
                               ,@(loop for (uname cnt z base) in *gpuxl-ufiles* for k from 0
                                       collect `(,k (cond ((>= r ,cnt) (,(s "FAIL") x ,+gpuxl-why-file+))
                                                          ,@(and z `(((= r ,z) (,(s "CONST-U32") x 0))))
                                                          (t (ssa-ld ,(s "UFS") ,(s "UF-USED") (+ ,base r))))))
                               (otherwise (,(s "FAIL") x ,+gpuxl-why-file+)))
                            `(,(s "FAIL") x ,+gpuxl-why-file+)))

                     (defun ,(s "UF-STORE") (x fi r v)
                       (declare (type ,(s "XL") x) (type u32 fi r v) (ignorable x fi r v))
                       ,(if *gpuxl-ufiles*
                            `(case fi
                               ,@(loop for (uname cnt z base) in *gpuxl-ufiles* for k from 0
                                       collect `(,k (cond ((>= r ,cnt) (,(s "FAIL") x ,+gpuxl-why-file+))
                                                          ,@(and z `(((= r ,z) 0)))
                                                          (t (ssa-st ,(s "UFS") ,(s "UF-USED") ,(s "UF-WR") (+ ,base r) v)))))
                               (otherwise (,(s "FAIL") x ,+gpuxl-why-file+)))
                            `(,(s "FAIL") x ,+gpuxl-why-file+)))

                     (defun ,(s "SLOT-LOAD") (x k)
                       (declare (type ,(s "XL") x) (type u32 k))
                       (if (>= k ,(max nslots 1))
                           (,(s "FAIL") x ,+gpuxl-why-file+)
                           (ssa-ld ,(s "SLOTS") ,(s "SLOT-USED") k)))

                     (defun ,(s "SLOT-STORE") (x k v)
                       (declare (type ,(s "XL") x) (type u32 k v))
                       (if (>= k ,(max nslots 1))
                           (,(s "FAIL") x ,+gpuxl-why-file+)
                           (ssa-st ,(s "SLOTS") ,(s "SLOT-USED") ,(s "SLOT-WR") k v)))

                     (defun ,(s "OUT-LOAD") (x i)
                       (declare (type ,(s "XL") x) (type u32 i))
                       (if (>= i ,(max out-count 1))
                           (,(s "FAIL") x ,+gpuxl-why-file+)
                           (ssa-ld ,(s "OUTS") ,(s "OUT-USED") i)))

                     (defun ,(s "OUT-STORE") (x i v)
                       (declare (type ,(s "XL") x) (type u32 i v))
                       (if (>= i ,(max out-count 1))
                           (,(s "FAIL") x ,+gpuxl-why-file+)
                           (ssa-st ,(s "OUTS") ,(s "OUT-USED") ,(s "OUT-WR") i v))))

                   (defun ,(s "IN-LOAD") (x i)
                     (declare (type ,(s "XL") x) (type u32 i))
                     (if (or (>= i ,(max in-count 1)) (= (,(s "HARNESS") x) 1) (= (aref (,(s "IN-MAP") x) i) 0))
                         (,(s "FAIL") x ,+gpuxl-why-interface+)
                         (let* ((e (- (aref (,(s "IN-MAP") x) i) 1))
                                (k (aref (,(s "IN-SCALE") x) i))
                                (slot0 (ash e -2))
                                (f (,(s "IFACE") x))
                                (is-i32 (grvxl-in-i32-p f (,(s "STAGE") x) (,(s "IN-ATTR-TYPES") x) slot0)))
                           (declare (type u32 e k slot0) (type shade-iface f) (type u8 is-i32))
                           (when (or (>= slot0 32) (= (aref (sif-in-kind f) slot0) (gfx-code shade-slot none)))
                             (return-from ,(s "IN-LOAD") (,(s "FAIL") x ,+gpuxl-why-interface+)))
                           (when (/= k 0)
                             (when (or (> k ,(max in-count 1)) (= (aref (,(s "IN-MAP") x) (- k 1)) 0))
                               (return-from ,(s "IN-LOAD") (,(s "FAIL") x ,+gpuxl-why-interface+)))
                             (let ((s2 (ash (- (aref (,(s "IN-MAP") x) (- k 1)) 1) -2)))
                               (declare (type u32 s2))
                               (when (or (>= s2 32) (= (aref (sif-in-kind f) s2) (gfx-code shade-slot none)))
                                 (return-from ,(s "IN-LOAD") (,(s "FAIL") x ,+gpuxl-why-interface+)))))
                           (when (= is-i32 0) (setf (,(s "FLOATS") x) 1))
                           (if (= (,(s "DRY") x) 1)
                               1
                               (let ((v (grv "input" :imm e)))
                                 (declare (type u32 v))
                                 (when (and (= is-i32 0) (/= k 0))
                                   (setq v (grv "fmul" v (grv "input" :imm (- (aref (,(s "IN-MAP") x) (- k 1)) 1)))))
                                 (+ 1 v))))))

                   (defun ,(s "ARRAY-LOAD") (x k index)
                     "Load static word INDEX from constant array K."
                     (declare (type ,(s "XL") x) (type u32 k index))
                     ,(if spv-p
                          `(case k
                             ,@(loop for decl in arrays for i from 0
                                     for bw = (or (getf (cdr decl) :bank-words) 16384)
                                     for storage = (getf (cdr decl) :storage)
                                     for nb = (or (grvxl-array-banks decl 64 t) 64)
                                     collect
                                     (if storage
                                         `(,i (let ((bank (floor index ,bw)) (word (mod index ,bw)))
                                                (declare (type u32 bank word))
                                                (if (>= bank ,nb)
                                                    (,(s "CONST-U32") x 0)
                                                    (progn
                                                      (setf (,(s "BANK-MASK") x) (logior (,(s "BANK-MASK") x) (ash 1 bank)))
                                                      (if (= (,(s "DRY") x) 1)
                                                          1
                                                          (let ((e (+ (,(s "ARRAY-BASE") x) bank)))
                                                            (declare (type u32 e))
                                                            (+ 1 (grvxl-storage-word (grv "const" :imm (* 2 e))
                                                                                     (grv "const" :imm (+ (* 2 e) 1))
                                                                                     (grv "const" :imm word)))))))))
                                         `(,i (let ((bank (floor index ,bw)) (word (mod index ,bw)))
                                                (declare (type u32 bank word))
                                                (if (or (>= (* word 4) ,uniform-range) (>= bank 20))
                                                    (,(s "FAIL") x ,+gpuxl-why-range+)
                                                    (progn
                                                      (setf (,(s "BANK-MASK") x) (logior (,(s "BANK-MASK") x) (ash 1 bank)))
                                                      (if (= (,(s "DRY") x) 1)
                                                          1
                                                          (+ 1 (grv "cbank" (grv "const" :imm word) :imm bank)))))))))
                             (otherwise (,(s "FAIL") x ,+gpuxl-why-range+)))
                          `(let ((bw (case k ,@(loop for w in arr-words for i from 0 collect `(,i ,w)) (otherwise 0))))
                             (declare (type u32 bw))
                             (if (= bw 0)
                                 (,(s "FAIL") x ,+gpuxl-why-range+)
                                 (let ((bank (floor index bw)) (word (mod index bw)))
                                   (declare (type u32 bank word))
                                   (if ,(if rdna-p
                                            `(>= bank ,max-banks)
                                            `(or (>= (* word 4) ,uniform-range) (>= bank 20)))
                                       (,(s "FAIL") x ,+gpuxl-why-range+)
                                       (progn
                                         (setf (,(s "BANK-MASK") x) (logior (,(s "BANK-MASK") x) (ash 1 bank)))
                                         (if (= (,(s "DRY") x) 1)
                                             1
                                             ,(if rdna-p
                                                  `(+ 1 (grv "load" (grv "state0" :imm (+ 1 bank))
                                                             (grv "const" :imm (* 4 word)) :imm (+ 1 bank)))
                                                  `(+ 1 (grv "cbank" (grv "const" :imm word) :imm bank)))))))))))

                   (defun ,(s "ARRAY-AT") (x k idx-ref)
                     "Load dynamic word IDX-REF from constant array K."
                     (declare (type ,(s "XL") x) (type u32 k idx-ref))
                     ,(cond
                        (rdna-p
                         `(let ((bw (case k ,@(loop for w in arr-words for i from 0 collect `(,i ,w)) (otherwise 0))))
                            (declare (type u32 bw))
                            (if (= bw 0)
                                (,(s "FAIL") x ,+gpuxl-why-range+)
                                (if (= (,(s "DRY") x) 1)
                                    1
                                    (let* ((idx (- idx-ref 1)) (mask (- bw 1)) (sh (if (= bw 16384) 14 0))
                                           (off (grv "shl" (grv "and" idx (grv "const" :imm mask)) (grv "const" :imm 2)))
                                           (v0 (grv "load" (grv "state0" :imm 1) off :imm 1)))
                                      (declare (type u32 idx mask sh off v0))
                                      (if (and (> ,max-banks 1) (/= sh 0))
                                          (let* ((bk (grv "shr" idx (grv "const" :imm sh)))
                                                 (v1 (grv "load" (grv "state0" :imm 2) off :imm 2)))
                                            (declare (type u32 bk v1))
                                            (+ 1 (grv "select" (grv "eq" bk (grv "const" :imm 0)) v0 v1)))
                                          (+ 1 v0)))))))
                        (spv-p
                         `(case k
                            ,@(loop for decl in arrays for i from 0
                                    for bw = (getf (cdr decl) :bank-words)
                                    for storage = (getf (cdr decl) :storage)
                                    for nb = (or (grvxl-array-banks decl 64 t) 64)
                                    collect
                                    (if (and storage (integerp bw) (> bw 0) (= (logcount bw) 1))
                                        `(,i (progn
                                               (setf (,(s "BANK-MASK") x) (logior (,(s "BANK-MASK") x) ,(1- (ash 1 nb))))
                                               (if (= (,(s "DRY") x) 1)
                                                   1
                                                   (let* ((idx (- idx-ref 1))
                                                          (c0 (grv "const" :imm 0))
                                                          (bank (grv "shr" idx (grv "const" :imm ,(1- (integer-length bw)))))
                                                          (w (grv "and" idx (grv "const" :imm ,(1- bw))))
                                                          (in (grv "ult" bank (grv "const" :imm ,nb)))
                                                          (e (grv "add" (grv "const" :imm (,(s "ARRAY-BASE") x))
                                                                  (grv "select" in bank c0)))
                                                          (first (grv "shl" e (grv "const" :imm 1)))
                                                          (size (grv "or" first (grv "const" :imm 1))))
                                                     (declare (type u32 idx c0 bank w in e first size))
                                                     (+ 1 (grv "select" in (grvxl-storage-word first size w) c0))))))
                                        `(,i (,(s "FAIL") x ,+gpuxl-why-range+))))
                            (otherwise (,(s "FAIL") x ,+gpuxl-why-range+))))
                        (t
                         `(case k
                            ,@(loop for decl in arrays for i from 0
                                    for bw = (getf (cdr decl) :bank-words)
                                    for nb = (grvxl-array-banks decl max-banks)
                                    collect
                                    (if (and nb (integerp bw) (> bw 0) (= (logcount bw) 1))
                                        `(,i (if (= (,(s "DRY") x) 1)
                                                 (progn (dotimes (b ,nb)
                                                          (setf (,(s "BANK-MASK") x)
                                                                (logior (,(s "BANK-MASK") x) (ash 1 b))))
                                                        1)
                                                 (+ 1 (grvxl-array-at-cbank ,nb ,(1- (integer-length bw))
                                                                            ,(1- bw) ,(floor uniform-range 4)
                                                                            (- idx-ref 1)))))
                                        `(,i (,(s "FAIL") x ,+gpuxl-why-range+))))
                            (otherwise (,(s "FAIL") x ,+gpuxl-why-range+))))))

                   (defun ,(s "FLUSH-WIN-LDS") (x)
                     "Order any pending window loads before a subsequent store or region close."
                     (declare (type ,(s "XL") x))
                     (let ((nl (,(s "NWIN-LD") x)))
                       (declare (type u32 nl))
                       (when (> nl 0)
                         (grv-stage 0 (,(s "MEM") x))
                         (dotimes (i nl) (grv-stage (+ 1 i) (aref (,(s "WIN-LDS") x) i)))
                         (setf (,(s "MEM") x) (grv-join (+ 1 nl)) (,(s "NWIN-LD") x) 0)))
                     nil)

                   (defun ,(s "WINDOW-LOAD") (x addr-ref)
                     (declare (type ,(s "XL") x) (type u32 addr-ref) (ignorable addr-ref))
                     ,(if spv-p
                          `(if (= (,(s "DRY") x) 1)
                               (progn (setf (,(s "WIN-USED") x) 1) 1)
                               (+ 1 (grvxl-window-load64 (- addr-ref 1) (grv "const" :imm 0) (grv "const" :imm 0))))
                          `(if (= (,(s "DRY") x) 1)
                               (progn (setf (,(s "WIN-USED") x) 1) 1)
                               (let* ((wb (if (= (,(s "HARNESS") x) 1) 1 0))
                                      (ld (grv "load" (,(s "MEM") x) (- addr-ref 1) :imm wb))
                                      (nl (,(s "NWIN-LD") x)))
                                 (declare (type u32 wb ld nl))
                                 (when (>= nl 64) (,(s "FLUSH-WIN-LDS") x) (setq nl 0))
                                 (setf (aref (,(s "WIN-LDS") x) nl) ld (,(s "NWIN-LD") x) (+ nl 1))
                                 (+ 1 ld)))))

                   (defun ,(s "WINDOW-LOAD64") (x lo-ref hi-ref off-ref)
                     (declare (type ,(s "XL") x) (type u32 lo-ref hi-ref off-ref) (ignorable lo-ref hi-ref off-ref))
                     ,(if (or spv-p (eq backend :dxil))
                          `(if (= (,(s "DRY") x) 1)
                               (progn (setf (,(s "WIN-USED") x) 1) 1)
                               (+ 1 (grvxl-window-load64 (- lo-ref 1) (- hi-ref 1) (- off-ref 1))))
                          `(,(s "FAIL") x ,+gpuxl-why-memory+)))

                   (defun ,(s "WINDOW-STORE") (x addr-ref val-ref bits)
                     (declare (type ,(s "XL") x) (type u32 addr-ref val-ref bits) (ignorable addr-ref val-ref bits))
                     (if (= (,(s "DRY") x) 1) (progn (setf (,(s "WIN-USED") x) 1) 1)
                         (progn (,(s "FLUSH-WIN-LDS") x)
                                (setf (,(s "MEM") x)
                                      ,(if spv-p
                                           `(grvxl-window-store64 (,(s "MEM") x) (,(s "GUARD-NODE") x) (- addr-ref 1) (grv "const" :imm 0) (grv "const" :imm 0) (- val-ref 1) bits)
                                           `(grvxl-guarded-store (,(s "MEM") x) (,(s "GUARD-NODE") x) (- addr-ref 1) (- val-ref 1) (if (= (,(s "HARNESS") x) 1) 1 0) bits)))
                                1)))

                   (defun ,(s "WINDOW-STORE64") (x lo-ref hi-ref off-ref val-ref bits)
                     (declare (type ,(s "XL") x) (type u32 lo-ref hi-ref off-ref val-ref bits) (ignorable lo-ref hi-ref off-ref val-ref bits))
                     ,(if (or spv-p (eq backend :dxil))
                          `(if (= (,(s "DRY") x) 1) (progn (setf (,(s "WIN-USED") x) 1) 1)
                               (progn (,(s "FLUSH-WIN-LDS") x)
                                      (setf (,(s "MEM") x) (grvxl-window-store64 (,(s "MEM") x) (,(s "GUARD-NODE") x) (- lo-ref 1) (- hi-ref 1) (- off-ref 1) (- val-ref 1) bits))
                                      1))
                          `(,(s "FAIL") x ,+gpuxl-why-memory+)))

                   ,@(gpuxl-handle-unit-forms name track-handle :tag-bit 0)

                   (defun ,(s "TEX-NOTE") (x what dim mode flags u)
                     "Record and validate Pass-1 resource requirements for texture op WHAT on 1-based unit U."
                     (declare (type ,(s "XL") x) (type u32 what dim mode flags u))
                     (when (or (= u 0) (> u 20))
                       (return-from ,(s "TEX-NOTE") (,(s "FAIL") x ,+gpuxl-why-texture+)))
                     (let* ((slot (- u 1))
                            (frag (if (= (,(s "STAGE") x) (gfx-code shade-stage fragment)) 1 0))
                            (f (,(s "IFACE") x))
                            (int-p (if (/= (logand (ash (,(s "TEX-TYPES") x) (- (* 2 slot))) 3) 0) 1 0))
                            (eff-fl (if (= what 1) (logand flags (lognot +shade-sample-shadow+)) flags)))
                       (declare (type u32 slot eff-fl) (type shade-iface f) (type u8 frag int-p))
                       (when (/= (grvxl-tex-invalid-p what dim mode flags frag int-p ,(if spv-p 1 0)) 0)
                         (return-from ,(s "TEX-NOTE") (,(s "FAIL") x ,+gpuxl-why-texture+)))
                       ,@(when spv-p
                           `((when (or (/= what 0) (/= dim (gfx-code shade-dim dim-2d))
                                       (logtest flags (logior +shade-sample-shadow+ +shade-sample-array+ +shade-sample-project+ 8)))
                               (setf (,(s "TEX-CORNER-UNFIT") x) (logior (,(s "TEX-CORNER-UNFIT") x) (ash 1 slot))))))
                       (unless (= what 3)
                         (let ((mask ,(if spv-p `(logior +shade-sample-shadow+ +shade-sample-array+ 8) `+shade-sample-shadow+)))
                           (declare (type u32 mask))
                           (when (and (= (aref (,(s "TEX-HAS-DIM") x) slot) 1)
                                      (or (/= (aref (,(s "TEX-DIM") x) slot) dim)
                                          (/= (logand (aref (,(s "TEX-FLAGS") x) slot) mask)
                                              (logand eff-fl mask))))
                             (return-from ,(s "TEX-NOTE") (,(s "FAIL") x ,+gpuxl-why-texture+))))
                         (setf (aref (,(s "TEX-HAS-DIM") x) slot) 1 (aref (,(s "TEX-DIM") x) slot) dim
                               (aref (,(s "TEX-FLAGS") x) slot) eff-fl
                               (aref (sif-sampler-dim f) slot) dim (aref (sif-sampler-flags f) slot) eff-fl))
                       (setf (,(s "TEX-USED") x) (logior (,(s "TEX-USED") x) (ash 1 slot))))
                     1)

                   (defun ,(s "TEX") (x what dim mode flags comp u a b c d e a6 a7 a8 a9)
                     "Emit or reuse component COMP of core:grv sample node WHAT on 1-based unit U -> encoded ref."
                     (declare (type ,(s "XL") x) (type u32 what dim mode flags comp u a b c d e a6 a7 a8 a9))
                     (when (= (,(s "DRY") x) 1)
                       (return-from ,(s "TEX") (,(s "TEX-NOTE") x what dim mode flags u)))
                     (when (or (= u 0) (> u 20))
                       (return-from ,(s "TEX") (,(s "FAIL") x ,+gpuxl-why-texture+)))
                     (let ((key (,(s "TEX-KEY") x)) (slot (- u 1)))
                       (declare (type u32 slot))
                       (when (or (= (,(s "TEX-ID") x) 0)
                                 (/= (aref key 0) what) (/= (aref key 1) dim) (/= (aref key 2) mode)
                                 (/= (aref key 3) flags) (/= (aref key 4) u) (/= (aref key 5) a)
                                 (/= (aref key 6) b) (/= (aref key 7) c) (/= (aref key 8) d) (/= (aref key 9) e)
                                 (/= (aref key 10) a6) (/= (aref key 11) a7) (/= (aref key 12) a8) (/= (aref key 13) a9))
                         (let* ((ca a) (cb b)
                                (imm (logior slot (ash dim 8) (ash mode 12) (ash flags 16) (ash what 24)))
                                (na (case what (3 1) (5 3) (1 4) (2 4) (4 9) (otherwise 5))))
                           (declare (type u32 ca cb imm na))
                           ,@(when corner-storage
                               `((when (and (= what 0) (= (,(s "STAGE") x) (gfx-code shade-stage fragment))
                                            (= (,(s "HARNESS") x) 0) (= dim (gfx-code shade-dim dim-2d))
                                            (not (logtest flags (logior +shade-sample-shadow+ +shade-sample-array+ +shade-sample-project+ 8)))
                                            (logbitp slot (,(s "CORNER-SLOTS") x)))
                                   (setq ca (grvxl-corner-coord slot 0 a)
                                         cb (grvxl-corner-coord slot 1 b)))))
                           (grv-stage 0 ca)
                           (when (> na 1) (grv-stage 1 cb))
                           (when (> na 2) (grv-stage 2 c))
                           (when (> na 3) (grv-stage 3 d))
                           (when (> na 4) (grv-stage 4 e))
                           (when (> na 5) (grv-stage 5 a6))
                           (when (> na 6) (grv-stage 6 a7))
                           (when (> na 7) (grv-stage 7 a8))
                           (when (> na 8) (grv-stage 8 a9))
                           (setf (aref key 0) what (aref key 1) dim (aref key 2) mode (aref key 3) flags
                                 (aref key 4) u (aref key 5) a (aref key 6) b (aref key 7) c (aref key 8) d
                                 (aref key 9) e (aref key 10) a6 (aref key 11) a7 (aref key 12) a8 (aref key 13) a9
                                 (,(s "TEX-ID") x) (+ 1 (grv-make-n (grv-kind "sample") +grv-tuple+ imm na)))))
                       (+ 1 (grv-out (- (,(s "TEX-ID") x) 1) comp +grv-u32+))))

                   (defun ,(s "STEP-OP") (x op a b c d e f a6 a7 a8 a9)
                     (declare (type ,(s "XL") x) (type u32 op a b c d e f a6 a7 a8 a9) (ignorable a b c d e f a6 a7 a8 a9))
                     (case op
                       ,@(loop for key in ops for i from 0
                               collect `(,i ,(if (grvxl-float-op-p key)
                                                 `(progn (setf (,(s "FLOATS") x) 1) ,(grvxl-op-form name key flush-envs))
                                                 (grvxl-op-form name key flush-envs))))
                       (otherwise 0)))

                   ,@(gpuxl-run-forms name tab 10 xtab)
                   ,@guard-forms
                   ,@(reverse fns)
                   ,(gpuxl-dispatch-form name width cases)

                   (defun ,(s "INSN") (x index word pc)
                     (declare (type ,(s "XL") x) (type s32 index) (type (unsigned-byte ,width) word) (type u64 pc))
                     (let ((g (,(s "GUARD-STATIC") word)))
                       (declare (type s64 g))
                       (cond ((= g 0) 0)
                             ((= g -2) (,(s "FAIL") x ,+gpuxl-why-guard+))
                             ((= g 1)
                              (setf (,(s "GUARD-NODE") x) 0)
                              (,(s "DISPATCH") x index word pc))
                             (t
                              (let ((ge (,(s "GUARD-EMIT") x word)))
                                (declare (type u32 ge))
                                (when (= (,(s "WHY") x) 0)
                                  (setf (,(s "GUARD-NODE") x)
                                        (if (= (,(s "DRY") x) 1) 0 (+ 1 (,(s "BOOL") x ge))))
                                  (,(s "DISPATCH") x index word pc)
                                  (setf (,(s "GUARD-NODE") x) 0))
                                0)))))

                   ,@flow-forms

                   (defun ,(s "LIVE-GET") (x k)
                     (declare (type ,(s "XL") x) (type u32 k))
                     (let ((kind (aref (,(s "LIVE-KIND") x) k)) (idx (aref (,(s "LIVE-IDX") x) k)))
                       (declare (type u8 kind) (type u32 idx))
                       (case kind
                         (0 (aref (,(s "GPR") x) idx))
                         (1 (aref (,(s "SLOTS") x) idx))
                         (2 (aref (,(s "UFS") x) idx))
                         (3 (aref (,(s "OUTS") x) idx))
                         (otherwise (aref (,(s "DSTACK") x) idx)))))

                   (defun ,(s "LIVE-SET") (x k val)
                     (declare (type ,(s "XL") x) (type u32 k val))
                     (let ((kind (aref (,(s "LIVE-KIND") x) k)) (idx (aref (,(s "LIVE-IDX") x) k)))
                       (declare (type u8 kind) (type u32 idx))
                       (case kind
                         (0 (setf (aref (,(s "GPR") x) idx) val))
                         (1 (setf (aref (,(s "SLOTS") x) idx) val))
                         (2 (setf (aref (,(s "UFS") x) idx) val))
                         (3 (setf (aref (,(s "OUTS") x) idx) val))
                         (otherwise (setf (aref (,(s "DSTACK") x) idx) val))))
                     nil)

                   (defun ,(s "EMIT-DISPATCH") (x lo hi n blk depth)
                     "Balanced binary gamma tree dispatching active block BLK in [LO, HI)."
                     (declare (type ,(s "XL") x) (type u32 lo hi n blk depth))
                     (cond
                       ((>= depth 11) (,(s "FAIL") x ,+gpuxl-why-room+))
                       ((<= (- hi lo) 1)
                        (,(s "EMIT-BLOCK") x lo n)
                        (,(s "FLUSH-WIN-LDS") x))
                       (t
                        (let* ((mid (ash (+ lo hi) -1))
                               (nv (,(s "NVARS") x))
                               (sb (* depth 256))
                               (p (grv "ult" blk (grv "const" :imm mid))))
                          (declare (type u32 mid nv sb p))
                          (dotimes (k nv) (setf (aref (,(s "SAVE-VALS") x) (+ sb k)) (,(s "LIVE-GET") x k)))
                          (setf (aref (,(s "SAVE-VALS") x) (+ sb nv)) (,(s "MEM") x))
                          (let ((rt (grv-region-open)))
                            (declare (type u32 rt))
                            (,(s "EMIT-DISPATCH") x lo mid n blk (+ depth 1))
                            (grv-stage 0 (,(s "NEXT-BLK") x))
                            (dotimes (k nv) (grv-stage (+ 1 k) (,(s "LIVE-GET") x k)))
                            (grv-stage (+ 1 nv) (,(s "MEM") x))
                            (grv-region-close rt (+ nv 2))
                            (dotimes (k nv) (,(s "LIVE-SET") x k (aref (,(s "SAVE-VALS") x) (+ sb k))))
                            (setf (,(s "MEM") x) (aref (,(s "SAVE-VALS") x) (+ sb nv)))
                            (let ((re (grv-region-open)))
                              (declare (type u32 re))
                              (,(s "EMIT-DISPATCH") x mid hi n blk (+ depth 1))
                              (grv-stage 0 (,(s "NEXT-BLK") x))
                              (dotimes (k nv) (grv-stage (+ 1 k) (,(s "LIVE-GET") x k)))
                              (grv-stage (+ 1 nv) (,(s "MEM") x))
                              (grv-region-close re (+ nv 2))
                              (let ((g (grv-gamma p rt re)))
                                (declare (type u32 g))
                                (setf (,(s "NEXT-BLK") x) (grv-out g 0 +grv-u32+))
                                (dotimes (k nv) (,(s "LIVE-SET") x k (grv-out g (+ 1 k) +grv-u32+)))
                                (setf (,(s "MEM") x) (grv-out g (+ 1 nv) +grv-state+))))))))
                     nil)

                   (defun ,(s "HARNESS-COPY") (x)
                     "Emit 1-VGPR theta loop copying all 128 harness words in[0..127] -> out[128..255]."
                     (declare (type ,(s "XL") x))
                     (let* ((hb (,(s "HBASE") x)) (m0 (,(s "MEM") x))
                            (r (grv-theta-open 2))
                            (k (grv-arg r 0 +grv-u32+)) (s (grv-arg r 1 +grv-state+))
                            (off (grv "add" hb (grv "shl" k (grv "const" :imm 2))))
                            (ld (grv "load" s off :imm 0)))
                       (declare (type u32 hb m0 r k s off ld))
                       (grv-stage 0 s) (grv-stage 1 ld)
                       (let* ((jn (grv-join 2))
                              (st (grv "store" jn (grv "add" off (grv "const" :imm 512)) ld :imm 0))
                              (kn (grv "add" k (grv "const" :imm 1)))
                              (rep (grv "ult" kn (grv "const" :imm 128))))
                         (declare (type u32 jn st kn rep))
                         (grv-stage 0 kn) (grv-stage 1 st) (grv-stage 2 rep)
                         (grv-region-close r 3)
                         (grv-stage 0 (grv "const" :imm 0)) (grv-stage 1 m0)
                         (setf (,(s "MEM") x) (grv-out (grv-theta r 2) 1 +grv-state+))))
                     nil)

                   (defun ,(s "STATE-INIT") (x)
                     "Initialize SSA state for either compute harness (HARNESS=1) or graphics stage (HARNESS=0)."
                     (declare (type ,(s "XL") x))
                     (let ((c0 (grv "const" :imm 0)))
                       (declare (type u32 c0))
                       (setf (,(s "MEM") x) (grv "state0" :imm 0) (,(s "NWIN-LD") x) 0)
                       (when (= (,(s "ANY-DYNAMIC") x) 1)
                         (dotimes (k ,(+ 1 (* 2 (max dyn-size 1)))) (setf (aref (,(s "DSTACK") x) k) c0)))
                       (dotimes (i ,(max out-count 1)) (setf (aref (,(s "OUTS") x) i) c0))
                       (if (= (,(s "HARNESS") x) 0)
                           (progn (dotimes (r ,gcount) (setf (aref (,(s "GPR") x) r) c0))
                             (dotimes (u ,(max uf-count 1)) (setf (aref (,(s "UFS") x) u) c0))
                             (dotimes (k ,(max nslots 1)) (setf (aref (,(s "SLOTS") x) k) c0))
                             (dotimes (sl 32)
                               (when (= (aref (sif-out-kind (,(s "IFACE") x)) sl) (gfx-code shade-slot position))
                                 (let ((pw (aref (,(s "OUT-WORD") x) (+ (* 4 sl) 3)))) (declare (type u32 pw))
                                   (when (and (/= pw 0) (<= pw ,(max out-count 1))) (setf (aref (,(s "OUTS") x) (- pw 1)) (grv "const" :imm #x3F800000)))))))
                           (let* ((gid (grv "add" (grv "shl" (grv "group-id" :imm 0) (grv "const" :imm 6))
                                            (grv "local-id" :imm 0)))
                                  (hb (grv "shl" gid (grv "const" :imm 10))))
                             (declare (type u32 gid hb))
                             (setf (,(s "HBASE") x) hb)
                             (,(s "HARNESS-COPY") x)
                             (let ((m0 (,(s "MEM") x)) (nld 0))
                               (declare (type u32 m0 nld))
                               (grv-stage 0 m0)
                               (dotimes (r ,gcount)
                                 (when (= (aref (,(s "GPR-USED") x) r) 1)
                                   (if (and (< r ,hregs) ,(if gzero `(/= r ,gzero) t))
                                       (let ((ld (grv "load" m0 (grv "add" hb (grv "const" :imm (* 4 r))) :imm 0)))
                                         (declare (type u32 ld))
                                         (setf (aref (,(s "GPR") x) r) ld)
                                         (setq nld (+ nld 1)) (grv-stage nld ld))
                                       (setf (aref (,(s "GPR") x) r) c0))))
                               ,@(when (> uf-count 0)
                                   `((dotimes (u ,uf-count)
                                       (when (= (aref (,(s "UF-USED") x) u) 1)
                                         (if (and (< u ,huf) ,@(mapcar (lambda (z) `(/= u ,z)) uf-zeros))
                                             (let ((ld (grv "load" m0 (grv "add" hb (grv "const" :imm (* 4 (+ ,hregs u)))) :imm 0)))
                                               (declare (type u32 ld))
                                               (setf (aref (,(s "UFS") x) u) ld)
                                               (setq nld (+ nld 1)) (grv-stage nld ld))
                                             (setf (aref (,(s "UFS") x) u) c0))))))
                               (dotimes (k ,(max nslots 1))
                                 (when (= (aref (,(s "SLOT-USED") x) k) 1)
                                   (if (< (+ ,hregs ,huf k) 128)
                                       (let ((ld (grv "load" m0 (grv "add" hb (grv "const" :imm (* 4 (+ ,hregs ,huf k)))) :imm 0)))
                                         (declare (type u32 ld))
                                         (setf (aref (,(s "SLOTS") x) k) ld)
                                         (setq nld (+ nld 1)) (grv-stage nld ld))
                                       (setf (aref (,(s "SLOTS") x) k) c0))))
                               (when (> nld 0) (setf (,(s "MEM") x) (grv-join (+ 1 nld))))))))
                     nil)

                   (defun ,(s "STATE-FINI") (x)
                     "Finalize outputs (harness stores, or fragment discard + stage outputs) and set grv-root."
                     (declare (type ,(s "XL") x))
                     (,(s "FLUSH-WIN-LDS") x)
                     (let ((st (,(s "MEM") x)))
                       (declare (type u32 st))
                       (if (= (,(s "HARNESS") x) 1)
                           (let ((hb (,(s "HBASE") x)))
                             (declare (type u32 hb))
                             (dotimes (r ,hregs)
                               (when (and (< r ,gcount) ,(if gzero `(/= r ,gzero) t) (= (aref (,(s "GPR-WR") x) r) 1))
                                 (setq st (grv "store" st (grv "add" hb (grv "const" :imm (+ 512 (* 4 r))))
                                               (aref (,(s "GPR") x) r) :imm 0))))
                             ,@(when (> huf 0)
                                 `((dotimes (u ,huf)
                                     (when (and (< u ,uf-count) ,@(mapcar (lambda (z) `(/= u ,z)) uf-zeros)
                                                (= (aref (,(s "UF-WR") x) u) 1))
                                       (setq st (grv "store" st (grv "add" hb (grv "const" :imm (+ 512 (* 4 (+ ,hregs u)))))
                                                     (aref (,(s "UFS") x) u) :imm 0))))))
                             (dotimes (k ,(max nslots 1))
                               (when (and (< (+ ,hregs ,huf k) 128) (= (aref (,(s "SLOT-WR") x) k) 1))
                                 (setq st (grv "store" st (grv "add" hb (grv "const" :imm (+ 512 (* 4 (+ ,hregs ,huf k)))))
                                               (aref (,(s "SLOTS") x) k) :imm 0)))))
                           (let ((f ,(if spv-p `(,(intern "SPS-IFACE" :isa.spirv) (,(s "SH") x)) `(,(s "IFACE") x)))
                                 (c0 (grv "const" :imm 0)))
                             (declare (type shade-iface f) (type u32 c0))
                             ,@(when disc-k
                                 `((when (and (= (aref (,(s "SLOT-WR") x) ,disc-k) 1)
                                              (= (,(s "STAGE") x) (gfx-code shade-stage fragment)))
                                     (setq st (grv "kill" st (,(s "BOOL") x (+ 1 (aref (,(s "SLOTS") x) ,disc-k))))))))
                             ,@(when corner-storage
                                 `((when (and (/= (,(s "ALPHA-TEST") x) 0)
                                              (= (,(s "STAGE") x) (gfx-code shade-stage fragment)))
                                     (let ((at (,(s "ALPHA-TEST") x)) (c0-slot 32))
                                       (declare (type u8 at c0-slot))
                                       (dotimes (slot 32)
                                         (when (and (= (aref (sif-out-kind f) slot) (gfx-code shade-slot color))
                                                    (= (aref (sif-out-index f) slot) 0))
                                           (setq c0-slot slot)))
                                       (let* ((a (if (< c0-slot 32)
                                                     (let ((w (aref (,(s "OUT-WORD") x) (+ (* 4 c0-slot) 3)))
                                                           (r (aref (,(s "OUT-REG") x) (+ (* 4 c0-slot) 3))))
                                                       (declare (type u32 w r))
                                                       (cond ((and (/= w 0) (<= w ,(max out-count 1)) (= (aref (,(s "OUT-WR") x) (- w 1)) 1))
                                                              (aref (,(s "OUTS") x) (- w 1)))
                                                             ((and (/= r 0) (< (- r 1) ,gcount) (= (aref (,(s "GPR-WR") x) (- r 1)) 1))
                                                              (aref (,(s "GPR") x) (- r 1)))
                                                             (t c0)))
                                                     c0))
                                              (pass (if (= at 1)
                                                        (grv-make (grv-kind "const") +grv-bool+ 0 0 0 0 0)
                                                        (let ((ref (grvxl-storage-at (grv "const" :imm 309))))
                                                          (declare (type u32 ref))
                                                          (case at
                                                            (2 (grv "flt" a ref))
                                                            (3 (grv "feq" a ref))
                                                            (4 (grv "fle" a ref))
                                                            (5 (grv "flt" ref a))
                                                            (6 (grv "bnot" (grv "feq" a ref)))
                                                            (otherwise (grv "fle" ref a)))))))
                                         (declare (type u32 a pass))
                                         (setq st (grv "kill" st (grv "bnot" pass))))))))
                             (dotimes (slot 32)
                               (let ((kind (aref (sif-out-kind f) slot)))
                                 (declare (type u8 kind))
                                 (unless (= kind (gfx-code shade-slot none))
                                   (let ((klim (if (or (= kind (gfx-code shade-slot depth))
                                                       (= kind (gfx-code shade-slot clip-distance))
                                                       (= kind (gfx-code shade-slot point-size)))
                                                   1 4)))
                                     (declare (type u32 klim))
                                     (dotimes (k klim)
                                       (let ((w (aref (,(s "OUT-WORD") x) (+ (* 4 slot) k))) (r (aref (,(s "OUT-REG") x) (+ (* 4 slot) k)))
                                             (val (if (and (= kind (gfx-code shade-slot position)) (= k 3)) (grv "const" :imm #x3F800000) c0)))
                                         (declare (type u32 w r val))
                                         (cond ((and (/= w 0) (<= w ,(max out-count 1)) (= (aref (,(s "OUT-WR") x) (- w 1)) 1)) (setq val (aref (,(s "OUTS") x) (- w 1))))
                                               ((and (/= r 0) (< (- r 1) ,gcount) (= (aref (,(s "GPR-WR") x) (- r 1)) 1)) (setq val (aref (,(s "GPR") x) (- r 1)))))
                                         (setq st (grv "output" st val :imm (+ (* 4 slot) k)))))))))
                             ,@(when corner-storage
                                 `((when (and (/= (,(s "FIXED-POINT-SIZE") x) 0)
                                              (= (,(s "STAGE") x) (gfx-code shade-stage vertex)))
                                     (let ((ps-slot 32))
                                       (declare (type u8 ps-slot))
                                       (dotimes (slot 32)
                                         (when (= (aref (sif-out-kind f) slot) (gfx-code shade-slot point-size))
                                           (setq ps-slot slot)))
                                       (when (or (= ps-slot 32) (= (,(s "FIXED-POINT-SIZE") x) 2))
                                         (when (= ps-slot 32)
                                           (dotimes (slot 32)
                                             (when (and (= ps-slot 32) (= (aref (sif-out-kind f) slot) (gfx-code shade-slot none)))
                                               (setf (aref (sif-out-kind f) slot) (gfx-code shade-slot point-size)
                                                     (aref (sif-out-index f) slot) 0)
                                               (setq ps-slot slot))))
                                         (when (< ps-slot 32)
                                           (setq st (grv "output" st (grvxl-storage-at (grv "const" :imm 308))
                                                         :imm (* 4 ps-slot)))))))))))
                       (setf (,(s "MEM") x) st)
                       (grv-root st))
                     nil)

                   (defun ,(s "ADD-LIVE") (x kind idx)
                     "Append one written state variable (KIND, IDX) to the CFG live-variable table."
                     (declare (type ,(s "XL") x) (type u8 kind) (type u32 idx))
                     (let ((nv (,(s "NVARS") x)))
                       (declare (type u32 nv))
                       (if (>= nv 252)
                           (,(s "FAIL") x ,+gpuxl-why-room+)
                           (setf (aref (,(s "LIVE-KIND") x) nv) kind
                                 (aref (,(s "LIVE-IDX") x) nv) idx
                                 (,(s "NVARS") x) (+ nv 1))))
                     nil)

                   (defun ,(s "COLLECT-LIVE") (x)
                     "Collect all written guest state (and dynamic CRS stack if active) for CFG theta/gamma."
                     (declare (type ,(s "XL") x))
                     (setf (,(s "NVARS") x) 0)
                     (dotimes (r ,gcount)
                       (when (and (= (aref (,(s "GPR-WR") x) r) 1) ,(if gzero `(/= r ,gzero) t))
                         (,(s "ADD-LIVE") x 0 r)))
                     (dotimes (k ,(max nslots 1))
                       (when (= (aref (,(s "SLOT-WR") x) k) 1) (,(s "ADD-LIVE") x 1 k)))
                     ,@(when (> uf-count 0)
                         `((dotimes (u ,uf-count)
                             (when (and (= (aref (,(s "UF-WR") x) u) 1)
                                        ,@(mapcar (lambda (z) `(/= u ,z)) uf-zeros))
                               (,(s "ADD-LIVE") x 2 u)))))
                     ,@(when (> out-count 0)
                         `((dotimes (i ,out-count)
                             (when (= (aref (,(s "OUT-WR") x) i) 1) (,(s "ADD-LIVE") x 3 i)))))
                     ,@(when (> dyn-size 0)
                         `((when (= (,(s "ANY-DYNAMIC") x) 1)
                             (dotimes (k ,(+ 1 (* 2 dyn-size))) (,(s "ADD-LIVE") x 4 k)))))
                     nil)

                   (defun ,(s "WALK-PART") (x n entry)
                     "Discover CFG and dry-run (DRY=1) or emit core:grv subgraph (DRY=0) for one shader part."
                     (declare (type ,(s "XL") x) (type u32 n entry))
                     (let ((m (min n ,code-words)))
                       (declare (type u32 m))
                       (when (or (= (,(s "DRY") x) 1) (> (,(s "PARTS") x) 1))
                         (setf (,(s "DYNAMIC") x) 0 (,(s "CND") x) 0 (,(s "SEL") x) 0)
                         (,(s "DISCOVER") x m entry)
                         (when (and (= (,(s "WHY") x) 0) (= (,(s "RESTART") x) 1))
                           ,(if rdna-p
                                `(,(s "FAIL") x ,+gpuxl-why-dynamic+)
                                `(progn (setf (,(s "DYNAMIC") x) 1 (,(s "ANY-DYNAMIC") x) 1)
                                        (,(s "DISCOVER") x m entry))))
                         (when (= (,(s "WHY") x) 0) (,(s "NUMBER-BLOCKS") x m entry)))
                       (when (= (,(s "WHY") x) 0)
                         (let ((nb (,(s "EXITB") x)))
                           (declare (type u32 nb))
                           (if (= (,(s "DRY") x) 1)
                               (let ((last 0))
                                 (declare (type u32 last))
                                 (dotimes (b nb)
                                   (setq last (max last (aref (,(s "B-END") x) b)))
                                   (when (= (,(s "WHY") x) 0) (,(s "EMIT-BLOCK") x b m)))
                                 (setf (aref (,(s "PART-LAST") x) (,(s "CUR-PART") x)) last))
                               (let ((straight (if (and (= nb 1)
                                                        (= (aref (,(s "I-TERM") x) (aref (,(s "B-END") x) 0)) ,+xlt-exit+))
                                                   1 0)))
                                 (declare (type u1 straight))
                                 (if (= straight 1)
                                     (progn (,(s "EMIT-BLOCK") x 0 m) (,(s "FLUSH-WIN-LDS") x))
                                     (progn
                                       (when (= (,(s "NVARS") x) 0) (,(s "COLLECT-LIVE") x))
                                       (when (= (,(s "WHY") x) 0)
                                         (,(s "FLUSH-WIN-LDS") x)
                                         (let* ((nv (,(s "NVARS") x))
                                                (ncarry (+ nv 2))
                                                (r (grv-theta-open ncarry))
                                                (blk (grv-arg r 0 +grv-u32+)))
                                           (declare (type u32 nv ncarry r blk))
                                           (dotimes (k nv) (setf (aref (,(s "SAVE-VALS") x) k) (,(s "LIVE-GET") x k)))
                                           (setf (aref (,(s "SAVE-VALS") x) nv) (,(s "MEM") x))
                                           (dotimes (k nv) (,(s "LIVE-SET") x k (grv-arg r (+ 1 k) +grv-u32+)))
                                           (setf (,(s "MEM") x) (grv-arg r (+ 1 nv) +grv-state+))
                                           (,(s "EMIT-DISPATCH") x 0 nb m blk 1)
                                           (when (= (,(s "WHY") x) 0)
                                             (let ((rep (grv "ne" (,(s "NEXT-BLK") x) (grv "const" :imm nb))))
                                               (declare (type u32 rep))
                                               (grv-stage 0 (,(s "NEXT-BLK") x))
                                               (dotimes (k nv) (grv-stage (+ 1 k) (,(s "LIVE-GET") x k)))
                                               (grv-stage (+ 1 nv) (,(s "MEM") x))
                                               (grv-stage ncarry rep)
                                               (grv-region-close r (+ ncarry 1))
                                               (grv-stage 0 (grv "const" :imm 0))
                                               (dotimes (k nv) (grv-stage (+ 1 k) (aref (,(s "SAVE-VALS") x) k)))
                                               (grv-stage (+ 1 nv) (aref (,(s "SAVE-VALS") x) nv))
                                               (let ((th (grv-theta r ncarry)))
                                                 (declare (type u32 th))
                                                 (dotimes (k nv) (,(s "LIVE-SET") x k (grv-out th (+ 1 k) +grv-u32+)))
                                                 (setf (,(s "MEM") x) (grv-out th (+ 1 nv) +grv-state+))))))))))))))
                     nil)

                   (defun ,(s "TRANSLATE-ENV") (x harness)
                     "Translate all parts of X under current ENV onto core:grv -> backend output count, or 0."
                     (declare (type ,(s "XL") x) (type u1 harness))
                     (setf (,(s "HARNESS") x) harness
                           (,(s "COUNT") x) 0 (,(s "WHY") x) 0 (,(s "FAIL-PC") x) 0 (,(s "FAIL-OP") x) -1
                           (,(s "PC") x) 0 (,(s "OP") x) -1 (,(s "DYNAMIC") x) 0 (,(s "ANY-DYNAMIC") x) 0
                           (,(s "FLOATS") x) 0 (,(s "RELAXED") x) 0 (,(s "BANK-MASK") x) 0
                           (,(s "TEX-USED") x) 0 (,(s "TEX-ID") x) 0 (,(s "WIN-USED") x) 0
                           (,(s "DRY") x) 1 (,(s "GUARD-NODE") x) 0 (,(s "NVARS") x) 0 (,(s "DEPTH") x) 0
                           ,@(when spv-p
                               `((,(s "TEX-CORNER-MASK") x) 0 (,(s "TEX-CORNER-UNFIT") x) 0
                                 (,(s "FALLBACK") x) 0
                                 (,(s "MODES-MISSING") x)
                                 (case (,(s "ENV") x)
                                   ,@(loop for e in entries for k from 0 collect `(,k ,(fifth e)))
                                   (otherwise 0))
                                 (,(s "FLUSH-MISSING") x)
                                 (case (,(s "ENV") x)
                                   ,@(loop for e in entries for k from 0
                                           collect `(,k ,(if (and (eq (getf (third e) :denorm) :flush)
                                                                  (not (member :denorm-flush device-modes)))
                                                             1 0)))
                                   (otherwise 0))))
                           ,@(when rdna-p `((,(s "VGPRS") x) 1 (,(s "SGPRS") x) 24)))
                     ,@(when spv-p
                         `((let ((f (,(intern "SPS-IFACE" :isa.spirv) (,(s "SH") x)))
                                 (g (,(s "IFACE") x)))
                             (shade-iface-reset f (if (= harness 1) (gfx-code shade-stage vertex) (,(s "STAGE") x)))
                             (dotimes (i 32)
                               (setf (aref (sif-in-kind f) i) (aref (sif-in-kind g) i)
                                     (aref (sif-in-index f) i) (aref (sif-in-index g) i)
                                     (aref (sif-in-interp f) i) (aref (sif-in-interp g) i)
                                     (aref (sif-out-kind f) i) (aref (sif-out-kind g) i)
                                     (aref (sif-out-index f) i) (aref (sif-out-index g) i))))))
                     (dotimes (r ,gcount)
                       (setf (aref (,(s "GPR") x) r) 0 (aref (,(s "GPR-USED") x) r) 0 (aref (,(s "GPR-WR") x) r) 0))
                     (dotimes (u ,(max uf-count 1))
                       (setf (aref (,(s "UFS") x) u) 0 (aref (,(s "UF-USED") x) u) 0 (aref (,(s "UF-WR") x) u) 0))
                     (dotimes (k ,(max nslots 1))
                       (setf (aref (,(s "SLOTS") x) k) 0 (aref (,(s "SLOT-USED") x) k) 0 (aref (,(s "SLOT-WR") x) k) 0))
                     (dotimes (i ,(max out-count 1))
                       (setf (aref (,(s "OUTS") x) i) 0 (aref (,(s "OUT-USED") x) i) 0 (aref (,(s "OUT-WR") x) i) 0))
                     (dotimes (i 20)
                       (setf (aref (,(s "TEX-WORD") x) i) #xFFFFFFFF (aref (,(s "TEX-BINDLESS") x) i) 0
                             (aref (,(s "TEX-DIM") x) i) 0 (aref (,(s "TEX-FLAGS") x) i) 0
                             (aref (,(s "TEX-HAS-DIM") x) i) 0))
                     (let ((np (min (,(s "PARTS") x) 4)))
                       (declare (type u32 np))
                       ;; Pass 1: CFG walk + dry run across all parts
                       (dotimes (k np)
                         (when (= (,(s "WHY") x) 0)
                           (setf (,(s "CUR-PART") x) k)
                           (,(s "WALK-PART") x (aref (,(s "PART-END") x) k) (aref (,(s "PART-ENTRY") x) k))))
                       ,@(when spv-p
                           `((let ((cap (if (and (= (,(s "STAGE") x) (gfx-code shade-stage fragment)) (= harness 0))
                                            (logand (,(s "TEX-USED") x) (lognot (,(s "TEX-CORNER-UNFIT") x)))
                                            0)))
                               (declare (type u32 cap))
                               (setf (,(s "TEX-CORNER-MASK") x) cap)
                               (when (and (= (,(s "WHY") x) 0) (/= (logand (,(s "CORNER-SLOTS") x) (lognot cap)) 0))
                                 (,(s "FAIL") x ,+gpuxl-why-texture+)))
                             (when (and (= (,(s "WHY") x) 0) (= (,(s "ANY-DYNAMIC") x) 1))
                               (setf (,(s "FALLBACK") x) ,+xlf-dynamic+
                                     (,(s "NFALLBACK") x) (+ (,(s "NFALLBACK") x) 1)))))
                       ;; Pass 2: build core:grv RVSDG graph and lower through target back end
                       (when (= (,(s "WHY") x) 0)
                         (setf (,(s "DRY") x) 0 (,(s "RELAXED") x) 0)
                         (grv-reset)
                         (setq *grv-group-log2* 6)
                         (,(s "STATE-INIT") x)
                         (dotimes (k np)
                           (when (= (,(s "WHY") x) 0)
                             (setf (,(s "CUR-PART") x) k)
                             (,(s "WALK-PART") x (aref (,(s "PART-END") x) k) (aref (,(s "PART-ENTRY") x) k))))
                         (when (= (,(s "WHY") x) 0)
                           (,(s "STATE-FINI") x)
                           (if (/= *grv-full* 0)
                               (,(s "FAIL") x ,+gpuxl-why-room+)
                               ,(grvxl-backend-compile-form name backend max-dwords any-nan-envs uniform-range
                                                            :entries entries :device-modes device-modes
                                                            :corner-set corner-set :corner-storage corner-storage
                                                            :cbank-set cbank-set)))))
                     (when (/= (,(s "WHY") x) 0) (setf (,(s "COUNT") x) 0))
                     (,(s "COUNT") x))

                   ,@(if rdna-p
                         `((defun ,(s "TRANSLATE") (x n)
                             "Translate words 0..N-1 of NAME-CODE via core:grv -> backend output count, or 0."
                             (declare (type ,(s "XL") x) (type u32 n))
                             (setf (,(s "PARTS") x) 1 (aref (,(s "PART-ENTRY") x) 0) 0 (aref (,(s "PART-END") x) 0) n
                                   (,(s "ENV") x) 0)
                             (,(s "TRANSLATE-ENV") x 1)))
                         (gpuxl-translate-entry-forms name (length entries)))))))))))

(defmacro define-rdna-translator (name &key isa (host :grv-gpu-int) decode guard skip arrays names
                                            (combine 2) (code-words 4096) (max-dwords 16384))
  "Backward-compatible wrapper lowering guest ISA through core:grv (DEFINE-GRV-TRANSLATOR) onto grvrdna."
  `(define-grv-translator ,name :isa ,isa :host ,host :backend :rdna
     :decode ,decode :guard ,guard :skip ,skip :arrays ,arrays :names ,names
     :combine ,combine :code-words ,code-words :max-dwords ,max-dwords :max-banks 2))

(defmacro define-dxil-translator (name &key isa (host :grv-gpu-mem) hosts names decode guard skip arrays io
                                            track-handle (code-words 4096) (uniform-range 8256) (combine 1))
  "Backward-compatible wrapper lowering guest ISA through core:grv (DEFINE-GRV-TRANSLATOR) onto grvdxil."
  `(define-grv-translator ,name :isa ,isa :host ,host :hosts ,hosts :backend :dxil
     :names ,names :decode ,decode :guard ,guard :skip ,skip :arrays ,arrays :io ,io
     :track-handle ,track-handle :code-words ,code-words :uniform-range ,uniform-range :combine ,combine))

(defmacro define-spv-translator (name &key isa (host :spv-scalar) hosts
                                           (device-modes '(:nan-preserve :denorm-preserve :denorm-flush))
                                           names decode guard skip arrays io track-handle const-read
                                           (code-words 4096) (uniform-range 16384) (combine 1))
  "Backward-compatible wrapper lowering guest ISA through core:grv (DEFINE-GRV-TRANSLATOR) onto grvspv."
  `(define-grv-translator ,name :isa ,isa :host ,host :hosts ,hosts :backend :spv :device-modes ,device-modes
     :names ,names :decode ,decode :guard ,guard :skip ,skip :arrays ,arrays :io ,io
     :track-handle ,track-handle :const-read ,const-read :code-words ,code-words :uniform-range ,uniform-range :combine ,combine))
