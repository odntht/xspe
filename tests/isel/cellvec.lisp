;;;; cellvec.lisp - Generic 128-bit SIMD host-tile lane cover for Cell SPU and PPU VMX/AltiVec.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Verifies src/isel/cellvec.lisp:
;;;;   1. Automatic derivation of 128-bit :v128 tiles and per-lane views from src/isa/spu and
;;;;      src/isa/ppc DEFINSN semantics, with 100% SAT self-verification against raw GUEST-WRITES.
;;;;   2. Representative x86-64 SSE/AVX 128-bit operations (add, sub, mul, pmaddwd, vpdpwssd,
;;;;      bitwise, shift, rotate, compare, min/max, avg, abs, saturate, blend, pshufb) lowered
;;;;      and SAT-proved on both Cell SPU and Cell PPU VMX.
;;;;   3. Full x86-64 SSE/AVX 128-bit integer vector suite (all 351 register forms / 566 lane maps
;;;;      from tests/isel/x86cell.lisp) covered and SAT-proved on Cell SPU and Cell PPU VMX
;;;;      (before vs after baseline).
;;;;   4. x86-64 FP32 128-bit vector operations (comparisons, rounding, IEEE arithmetic) lowered
;;;;      and SAT-proved on Cell PPU VMX (under reset VSCR.NJ = 0).
;;;;   5. A64 NEON 128-bit lane maps (derived from src/isa/a64 DEFINSNs) covered and SAT-proved
;;;;      on Cell SPU and Cell PPU VMX (universal guest -> Cell host demonstration).
;;;;   6. Cross-covering Cell VMX <-> Cell SPU 128-bit lane maps, SAT-proved.

(in-package :isel)

(defparameter *cellvec-x86-features*
  '(:sse :sse2 :sse3 :ssse3 :sse4-1 :sse4-2 :avx :avx2 :fma :bmi1 :bmi2 :adx :lzcnt :popcnt :movbe :aes
    :pclmulqdq :gfni :vaes :avx512f :avx512bw :avx512dq :avx512vl :avx512cd :avx512vbmi :avx512vbmi2
    :avx512vnni :avx512vpopcntdq :avx512bitalg))

(defun cellvec-x86-vec-form-p (f)
  (and (isa.x86:x86f-body f) (null (isa.x86:x86f-unread f)) (not (isa.x86:x86f-float f))
       (not (isa.x86::x86f-absent f))
       (every (lambda (c) (member c *cellvec-x86-features*)) (isa.x86::x86f-cpuid f))
       (eq (third (first (isa.x86:x86f-operands f))) 'isa.x86::vec)
       (eql (fourth (first (isa.x86:x86f-operands f))) 128)
       (every (lambda (o) (or (and (eq (third o) 'isa.x86::vec) (eql (fourth o) 128))
                              (and (eq (third o) 'isa.x86::imm) (<= (fourth o) 8))))
              (isa.x86:x86f-operands f))))

(defun cellvec-x86-lane-expr (f lane)
  "Build the semantically exact 128-bit VMAP expression and field widths for x86 form F's LANE
   (w params body okinds), respecting :laneW, :v128 whole-register, and :imm scalar operands."
  (destructuring-bind (w params body okinds) lane
    (let* ((ops (isa.x86:x86f-operands f))
           (vparams (loop for p in params for k in okinds when (lane-kind-width k) collect p))
           (whole-sub (loop for p in params for k in okinds
                            when (eq k :v128) collect (cons p (list :reg p))))
           (vargs (mapcar (lambda (p) (list :reg p)) vparams))
           (fields (mapcar (lambda (p)
                             (let ((o (find p ops :key #'first)))
                               (cons p (if (and o (eq (third o) 'isa.x86::imm)) (fourth o) 4))))
                           params)))
      (values `(vmap ,w (lambda ,vparams ,(sublis whole-sub body :test #'equal)) ,@vargs)
              fields
              `(:slot ,(first (first ops)) 128)))))

(defun cellvec-lane-slice (x w k &optional env)
  "Extract the W-bit little-endian lane K of 128-bit vector expression X directly without
   expanding sibling lanes (sound for any pure vmap/bitwise/vsplat/let plan tree)."
  (cond
    ((integerp x) (ldb (byte w (* k w)) x))
    ((symbolp x) (let ((b (assoc x env))) (if b (cdr b) `(lane-le ,w ,x ,k))))
    ((atom x) x)
    ((eq (car x) '%plan-node) (cellvec-lane-slice (third x) w k env))
    ((eq (car x) 'let)
     (let ((next env))
       (dolist (b (second x))
         (push (cons (first b) (cellvec-lane-slice (second b) w k env)) next))
       (cellvec-lane-slice (third x) w k next)))
    ((and (eq (car x) 'wrap) (eql (second x) 128) (= (length x) 3))
     (cellvec-lane-slice (third x) w k env))
    ((and (eq (car x) 'vsplat) (eql (second x) w) (= (length x) 3))
     `(wrap ,w ,(third x)))
    ((and (eq (car x) 'vmap) (eql (second x) w) (consp (third x)) (eq (car (third x)) 'lambda))
     (let* ((ps (second (third x)))
            (body (third (third x)))
            (args (mapcar (lambda (a) (cellvec-lane-slice a w k env)) (cdddr x))))
       `(wrap ,w ,(sublis (mapcar #'cons ps args) body :test #'equal))))
    ((member (car x) '(logand logior logxor))
     (cons (car x) (mapcar (lambda (a) (cellvec-lane-slice a w k env)) (cdr x))))
    ((and (eq (car x) 'lognot) (= (length x) 2))
     `(wrap ,w (lognot ,(cellvec-lane-slice (second x) w k env))))
    (t `(lane-le ,w ,x ,k))))

(defun cellvec-split-limbs-32 (expr limb-map)
  "Rewrite a 32-bit lane expression using the exact 16-bit limb bijection
   L = lo + (ash hi 16) (lo, hi in [0, 2^16)) so (wrap 16 L) -> lo and (bit-field L 16 16) -> hi."
  (cond
    ((atom expr) expr)
    ((eq (car expr) 'quote) expr)
    ((and (eq (car expr) 'wrap) (eql (second expr) 16) (= (length expr) 3)
          (assoc (third expr) limb-map :test #'equal))
     (second (assoc (third expr) limb-map :test #'equal)))
    ((and (eq (car expr) 'bit-field) (= (length expr) 4)
          (eql (third expr) 16) (eql (fourth expr) 16)
          (assoc (second expr) limb-map :test #'equal))
     (third (assoc (second expr) limb-map :test #'equal)))
    ((assoc expr limb-map :test #'equal)
     (let ((e (assoc expr limb-map :test #'equal)))
       `(+ ,(second e) (ash ,(third e) 16))))
    (t (cons (car expr) (mapcar (lambda (a) (cellvec-split-limbs-32 a limb-map)) (cdr expr))))))

(defun cellvec-collect-lane-leaves (x)
  "Collect distinct (lane-le w (:reg r) k) leaves in X."
  (let ((out nil))
    (labels ((walk (e)
               (when (consp e)
                 (if (and (eq (car e) 'lane-le) (= (length e) 4)
                          (consp (third e)) (eq (car (third e)) :reg))
                     (pushnew e out :test #'equal)
                     (unless (eq (car e) 'quote) (mapc #'walk (cdr e)))))))
      (walk x)
      (nreverse out))))

(defun cellvec-prove-v128 (expr plan fields target host guest-isa)
  "Prove 128-bit PLAN against EXPR on HOST under GUEST-ISA. Uses full 128-bit SAT (PROVE-WRITE)
   for all plans except SPU 32-bit split-multiply plans (isa.spu::mpyh), where each of the 4
   32-bit lanes is proved exactly mod 2^32 via 16-bit limb bijection + POLY-IDENTITY-P."
  (if (and (consp expr) (eq (car expr) 'vmap) (eql (second expr) 32)
           (tree-has 'isa.spu::mpyh plan))
      (let ((h-expr (catch 'unprovable (host-plan-expr plan host))))
        (if (and (consp h-expr) (eq (car h-expr) :unsupported))
            (car h-expr)
            (loop for k below 4
                  for g-lane = (cellvec-lane-slice expr 32 k)
                  for h-lane = (cellvec-lane-slice h-expr 32 k)
                  for leaves = (remove-duplicates
                                (append (cellvec-collect-lane-leaves g-lane)
                                        (cellvec-collect-lane-leaves h-lane))
                                :test #'equal)
                  for lmap = (loop for lf in leaves for idx from 0
                                   collect (list lf
                                                 (intern (format nil "%LO~D" idx) :isel)
                                                 (intern (format nil "%HI~D" idx) :isel)))
                  for lfields = (append fields
                                        (loop for e in lmap
                                              append (list (cons (second e) 16) (cons (third e) 16))))
                  for gs = (cellvec-split-limbs-32 g-lane lmap)
                  for hs = (cellvec-split-limbs-32 h-lane lmap)
                  for r = (prove-same `(wrap 32 ,gs) `(wrap 32 ,hs)
                                      :fields lfields :reg-width 32 :isa guest-isa)
                  unless (eq (car r) :proved) return (car r)
                  finally (return :proved))))
      (car (prove-write target expr plan :host host :fields fields :isa guest-isa))))

(defun cellvec-cover-and-prove (expr fields target host guest-isa)
  "Cover 128-bit EXPR on HOST and SAT-prove the resulting plan against EXPR under GUEST-ISA.
   Returns (values cost status plan)."
  (with-isel-host (host)
    (let ((*prove-isa* guest-isa)
          (*field-widths* fields)
          (*uwidth-leaf* (lambda (x)
                           (cond ((and (consp x) (member (car x) '(:reg :rf :slot))) 128)
                                 ((symbolp x) (cdr (assoc x fields)))
                                 (t nil)))))
      (multiple-value-bind (c plan) (cover (simp expr) :v128 fields (make-hash-table :test 'equal))
        (if (null plan)
            (values nil :uncovered nil)
            (values c (cellvec-prove-v128 expr plan fields target host guest-isa) plan))))))

(defun cellvec-plan-ops (plan)
  "Distinct tile :op names in PLAN, in pre-order."
  (let ((ops nil))
    (labels ((walk (p)
               (when (consp p)
                 (case (car p)
                   (:op (pushnew (second p) ops :test #'equal) (mapc #'walk (cddddr p)))
                   (:static (walk (third p)) (walk (fourth p)))))))
      (walk plan)
      (nreverse ops))))

(defun cell-check-tiles (kind &optional isa)
  "SAT-verify every derived :v128 tile and every extracted lane view for KIND (:spu or :vmx)
   against the raw GUEST-WRITES of its underlying DEFINSN instruction (under reset FPSCR=0 / VSCR.NJ=0).
   Returns (values tiles-checked tiles-proved lanes-checked lanes-proved)."
  (let* ((tiles (ecase kind
                  (:spu (remove :word (if isa (spu-vec-tiles isa) (spu-vec-tiles)) :key (lambda (x) (getf x :op))))
                  (:vmx (remove :word (if isa (vmx-vec-tiles isa) (vmx-vec-tiles)) :key (lambda (x) (getf x :op))))))
         (target-isa (or isa (ecase kind
                               (:spu (intern "SPU" :isa.spu))
                               (:vmx (intern "PPU" :isa.ppc)))))
         (t-chk 0) (t-prv 0) (l-chk 0) (l-prv 0))
    (dolist (tl tiles (values t-chk t-prv l-chk l-prv))
      (let* ((params (getf tl :params))
             (okinds (getf tl :okinds))
             (fields (loop for p in params for k in okinds
                           when (and (consp k) (eq (car k) :imm)) collect (cons p (second k))))
             (reg-sub (loop for p in params for k in okinds
                            when (eq k :v128) collect (cons p (list :reg p))))
             (raw0 (getf tl :raw))
             (raw (ecase kind
                    (:spu (cell-vec-fold (sublis (list (cons (list :rf (intern "FPSCR" :isa.spu)) 0))
                                                 raw0 :test #'equal)))
                    (:vmx (let ((vr-sym (intern "VR" :isa.ppc))
                                (vscr-sym (intern "VSCR" :isa.ppc))
                                (nj-sym (intern "NJ" :isa.ppc)))
                            (cell-vec-fold
                             (sublis (append (list (cons (list :flag vscr-sym nj-sym) 0))
                                             (getf tl :fixed)
                                             (loop for p in params for k in okinds
                                                   when (eq k :v128)
                                                     collect (cons (list :rf vr-sym p) (list :reg p))))
                                     raw0 :test #'equal))))))
             (mine (sublis reg-sub (getf tl :body) :test #'equal)))
        (incf t-chk)
        (if (or (equal raw mine) (equal (simp `(wrap 128 ,raw)) (simp `(wrap 128 ,mine))))
            (incf t-prv)
            (let ((r (prove-same `(wrap 128 ,raw) `(wrap 128 ,mine)
                                 :fields fields :reg-width 128 :isa target-isa)))
              (when (eq (car r) :proved) (incf t-prv))))
        (dolist (lane (getf tl :lanes))
          (destructuring-bind (w lparams lbody lokinds) lane
            (incf l-chk)
            (let* ((vmap-params (loop for p in lparams for k in lokinds
                                      when (lane-kind-width k) collect p))
                   (vmap-args (mapcar (lambda (p) (list :reg p)) vmap-params))
                   (whole-sub (loop for p in lparams for k in lokinds
                                    when (eq k :v128) collect (cons p (list :reg p))))
                   (rebuilt `(vmap ,w (lambda ,vmap-params ,(sublis whole-sub lbody :test #'equal)) ,@vmap-args)))
              (let* ((same-vmap
                       (and (consp mine) (eq (car mine) 'vmap) (eql (second mine) w)
                            (equal (cdddr mine) vmap-args)
                            (consp (third mine)) (eq (car (third mine)) 'lambda)
                            (= (length (second (third mine))) (length vmap-params))
                            (equal (simp (lane-normal (sublis (mapcar #'cons (second (third mine)) vmap-params)
                                                              (third (third mine)))))
                                   (simp (lane-normal (sublis whole-sub lbody :test #'equal))))))
                     (same-vlanes
                       (and (consp mine) (eq (car mine) 'vmap) (eql (second mine) w)
                            (let ((parts (vmap-parts mine)))
                              (when parts
                                (multiple-value-bind (rp wh) (lane-registers parts)
                                  (destructuring-bind (rw rps rb ra) rp
                                    (declare (ignore rw))
                                    (and (null wh)
                                         (let ((sub (loop for p in rps for a in ra
                                                          for idx = (position a vmap-args :test #'equal)
                                                          when idx collect (cons p (nth idx vmap-params)))))
                                           (equal (simp (lane-normal (sublis sub rb :test #'equal)))
                                                  (simp (lane-normal (sublis whole-sub lbody :test #'equal)))))))))))))
                (if (or same-vmap same-vlanes (equal mine rebuilt)
                        (equal (simp `(wrap 128 ,mine)) (simp `(wrap 128 ,rebuilt))))
                    (incf l-prv)
                    (let ((r (prove-same `(wrap 128 ,mine) `(wrap 128 ,rebuilt)
                                         :fields fields :reg-width 128 :isa target-isa)))
                      (when (eq (car r) :proved) (incf l-prv))))))))))))

(let ((*print-pretty* nil))
  ;; ---- 1. Derived tiles and SAT self-check -----------------------------------------------------
  (let ((spu-ts (remove :word (spu-vec-tiles) :key (lambda (x) (getf x :op)))) ; its instructions, not a scalar's register
        (spu-ls (spu-vec-lane-tiles))
        (vmx-ts (remove :word (vmx-vec-tiles) :key (lambda (x) (getf x :op))))
        (vmx-ls (vmx-vec-lane-tiles)))
    (format t "=== Derived Cell Host Vector Tiles ===~%")
    (format t "SPU :v128 tiles: ~D, lane views: ~D (w8 ~D, w16 ~D, w32 ~D, w64 ~D)~%"
            (length spu-ts) (length spu-ls)
            (length (spu-vec-width-tiles 8)) (length (spu-vec-width-tiles 16))
            (length (spu-vec-width-tiles 32)) (length (spu-vec-width-tiles 64)))
    (format t "VMX :v128 tiles: ~D, lane views: ~D (w8 ~D, w16 ~D, w32 ~D, w64 ~D)~%"
            (length vmx-ts) (length vmx-ls)
            (length (vmx-vec-width-tiles 8)) (length (vmx-vec-width-tiles 16))
            (length (vmx-vec-width-tiles 32)) (length (vmx-vec-width-tiles 64)))
    (multiple-value-bind (tc tp lc lp) (cell-check-tiles :spu)
      (format t "SPU tile SAT self-check: ~D/~D tiles proved, ~D/~D lane views proved~%" tp tc lp lc))
    (multiple-value-bind (tc tp lc lp) (cell-check-tiles :vmx)
      (format t "VMX tile SAT self-check: ~D/~D tiles proved, ~D/~D lane views proved~%" tp tc lp lc)))

  ;; ---- 1b. A product of two halves, a factor at most 16 bits wide whatever its spelling ----------
  (dolist (body '((* (ash a -16) (ash b -16)) (wrap 32 (* (logand a 65535) (ash b -16)))))
    (multiple-value-bind (cost status plan)
        (cellvec-cover-and-prove `(vmap 32 (lambda (a b) ,body) (:reg isa.spu::ra) (:reg isa.spu::rb)) '((isa.spu::ra . 7) (isa.spu::rb . 7))
                                 '(:slot out 128) (isel-host :spu-vec) 'isa.spu::spu)
      (format t "SPU ~(~S~): ~A ~(~A~) (~(~{~A~^ ~}~))~%" body cost status (cellvec-plan-ops plan))))

  ;; ---- 2. Representative x86-64 -> Cell SPU & VMX lowerings ------------------------------------
  (format t "~%=== Representative x86-64 -> Cell SPU & VMX Plans ===~%")
  (let ((h-spu (isel-host :spu-vec))
        (h-vmx (isel-host :vmx)))
    (dolist (nm '("PADDB.XMM.XMM/M128" "PADDW.XMM.XMM/M128" "PADDD.XMM.XMM/M128"
                  "PSUBW.XMM.XMM/M128" "PSUBD.XMM.XMM/M128" "PADDSB.XMM.XMM/M128"
                  "PADDUSW.XMM.XMM/M128" "PMULLW.XMM.XMM/M128" "PMULLD.XMM.XMM/M128"
                  "PMADDWD.XMM.XMM/M128" "VPDPWSSD.XMM.XMM.XMM/M128~2"
                  "PAND.XMM.XMM/M128" "PANDN.XMM.XMM/M128" "POR.XMM.XMM/M128" "PXOR.XMM.XMM/M128"
                  "PAVGB.XMM.XMM/M128" "PAVGW.XMM.XMM/M128" "PABSD.XMM.XMM/M128"
                  "PMAXSD.XMM.XMM/M128" "PMINUB.XMM.XMM/M128"
                  "PCMPEQB.XMM.XMM/M128" "PCMPGTD.XMM.XMM/M128"
                  "PBLENDVB.XMM.XMM/M128" "PSHUFB.XMM.XMM/M128"
                  "PSLLD.XMM.IMM8" "PSRLD.XMM.IMM8" "PSRAD.XMM.IMM8"
                  "VPSLLVD.XMM.XMM.XMM/M128" "VPSRLVD.XMM.XMM.XMM/M128" "VPSRAVD.XMM.XMM.XMM/M128"
                  "VPROLD.XMM.XMM/M128.IMM8" "VPRORD.XMM.XMM/M128.IMM8"
                  "VPLZCNTD.XMM.XMM/M128" "VPOPCNTB.XMM.XMM/M128"))
      (let ((f (find nm (isa.x86::x86-form-list)
                     :key (lambda (x) (symbol-name (isa.x86:x86f-name x))) :test #'string=)))
        (when f
          (let ((lane (first (x86-form-lanes f))))
            (multiple-value-bind (e fields target) (cellvec-x86-lane-expr f lane)
              (multiple-value-bind (sc ss sp) (cellvec-cover-and-prove e fields target h-spu 'isa.x86::x86)
                (multiple-value-bind (vc vs vp) (cellvec-cover-and-prove e fields target h-vmx 'isa.x86::x86)
                  (format t "  ~(~A~): SPU=~A~@[ (~(~{~A~^ ~}~))~] | VMX=~A~@[ (~(~{~A~^ ~}~))~]~%"
                          (isa.x86:x86f-name f)
                          (if sc (format nil "~D ~(~A~)" sc ss) "-")
                          (and sc (mapcar #'symbol-name (cellvec-plan-ops sp)))
                          (if vc (format nil "~D ~(~A~)" vc vs) "-")
                          (and vc (mapcar #'symbol-name (cellvec-plan-ops vp))))))))))))

  ;; ---- 3. Full x86-64 SSE/AVX 128-bit integer forms -> Cell SPU & Cell PPU VMX -----------------
  (format t "~%=== x86-64 128-bit Integer Lane Maps -> Cell SPU & VMX ===~%")
  (let ((h-spu (isel-host :spu-vec))
        (h-vmx (isel-host :vmx))
        (forms 0) (maps 0)
        (spu-cov 0) (spu-prv 0) (spu-ref 0)
        (vmx-cov 0) (vmx-prv 0) (vmx-ref 0)
        (either-cov 0))
    (dolist (f (isa.x86::x86-form-list))
      (when (cellvec-x86-vec-form-p f)
        (let ((lanes (x86-form-lanes f)))
          (when lanes
            (incf forms)
            (dolist (l lanes)
              (incf maps)
              (multiple-value-bind (e fields target) (cellvec-x86-lane-expr f l)
                (let ((sc nil) (vc nil))
                  (multiple-value-bind (c st) (cellvec-cover-and-prove e fields target h-spu 'isa.x86::x86)
                    (setq sc c)
                    (when c (incf spu-cov))
                    (when (eq st :proved) (incf spu-prv))
                    (when (eq st :refuted)
                      (incf spu-ref)
                      (format t "REFUTED SPU ~A w~D~%" (isa.x86:x86f-name f) (first l))))
                  (multiple-value-bind (c st) (cellvec-cover-and-prove e fields target h-vmx 'isa.x86::x86)
                    (setq vc c)
                    (when c (incf vmx-cov))
                    (when (eq st :proved) (incf vmx-prv))
                    (when (eq st :refuted)
                      (incf vmx-ref)
                      (format t "REFUTED VMX ~A w~D~%" (isa.x86:x86f-name f) (first l))))
                  (when (or sc vc) (incf either-cov)))))))))
    (format t "x86-64 xmm forms: ~D, maps: ~D~%" forms maps)
    (format t "  Cell SPU: ~D/~D covered, ~D proved, ~D refuted (baseline insn-host: 28/566)~%"
            spu-cov maps spu-prv spu-ref)
    (format t "  Cell VMX: ~D/~D covered, ~D proved, ~D refuted (baseline: 0/566)~%"
            vmx-cov maps vmx-prv vmx-ref)
    (format t "  Cell (SPU or VMX): ~D/~D covered~%" either-cov maps))

  ;; ---- 4. x86-64 FP32 128-bit vector forms -> Cell PPU VMX (VSCR.NJ = 0) -----------------------
  (format t "~%=== x86-64 FP32 128-bit Lane Maps -> Cell PPU VMX ===~%")
  (let ((h-vmx (isel-host :vmx))
        (total 0) (cov 0) (prv 0) (ref 0)
        (fp-cases
          (list (list "cmpps-eq" '(vmap 32 (lambda (a b) (if (= (feq :f32 a b) 1) #xFFFFFFFF 0)) (:reg a) (:reg b)))
                (list "cmpps-lt" '(vmap 32 (lambda (a b) (if (= (flt :f32 a b) 1) #xFFFFFFFF 0)) (:reg a) (:reg b)))
                (list "cmpps-le" '(vmap 32 (lambda (a b) (if (= (fle :f32 a b) 1) #xFFFFFFFF 0)) (:reg a) (:reg b)))
                (list "cmpps-gt" '(vmap 32 (lambda (a b) (if (= (flt :f32 b a) 1) #xFFFFFFFF 0)) (:reg a) (:reg b)))
                (list "cmpps-ge" '(vmap 32 (lambda (a b) (if (= (fle :f32 b a) 1) #xFFFFFFFF 0)) (:reg a) (:reg b)))
                (list "roundps-rne" '(vmap 32 (lambda (a) (if (fnan-p :f32 a) (fquiet :f32 a) (fround-int :f32 :rne a))) (:reg a)))
                (list "roundps-rtz" '(vmap 32 (lambda (a) (if (fnan-p :f32 a) (fquiet :f32 a) (fround-int :f32 :rtz a))) (:reg a)))
                (list "roundps-rup" '(vmap 32 (lambda (a) (if (fnan-p :f32 a) (fquiet :f32 a) (fround-int :f32 :rup a))) (:reg a)))
                (list "roundps-rdn" '(vmap 32 (lambda (a) (if (fnan-p :f32 a) (fquiet :f32 a) (fround-int :f32 :rdn a))) (:reg a))))))
    (dolist (tc fp-cases)
      (incf total)
      (destructuring-bind (nm e) tc
        (multiple-value-bind (c st plan)
            (cellvec-cover-and-prove e '((a . 4) (b . 4)) '(:slot a 128) h-vmx 'isa.x86::x86)
          (when c (incf cov))
          (when (eq st :proved) (incf prv))
          (when (eq st :refuted) (incf ref))
          (format t "  ~A: ~D ~(~A~) (~(~{~A~^ ~}~))~%"
                  nm (or c 0) st (mapcar #'symbol-name (cellvec-plan-ops plan))))))
    (format t "  x86-64 FP32 -> VMX: ~D/~D covered, ~D proved, ~D refuted~%" cov total prv ref))

  ;; ---- 5. A64 NEON 128-bit lane maps -> Cell SPU & Cell PPU VMX --------------------------------
  (format t "~%=== A64 NEON 128-bit Lane Maps -> Cell SPU & VMX ===~%")
  (let ((h-spu (isel-host :spu-vec))
        (h-vmx (isel-host :vmx))
        (maps 0)
        (spu-cov 0) (spu-prv 0) (spu-ref 0)
        (vmx-cov 0) (vmx-prv 0) (vmx-ref 0)
        (either-cov 0))
    (dolist (tl (a64-neon-tiles))
      (when (and (eq (getf tl :rkind) :v128) (getf tl :lanes) (not (getf tl :finite)))
        (let* ((lane (first (getf tl :lanes))))
          (destructuring-bind (w lparams lbody lokinds) lane
            (when (every (lambda (k) (or (lane-kind-width k) (eq k :v128) (and (consp k) (eq (car k) :imm)))) lokinds)
              (incf maps)
              (let* ((vparams (loop for p in lparams for k in lokinds when (lane-kind-width k) collect p))
                     (whole-sub (loop for p in lparams for k in lokinds
                                      when (eq k :v128) collect (cons p (list :reg p))))
                     (fields (loop for p in lparams for k in lokinds
                                   collect (cons p (if (and (consp k) (eq (car k) :imm)) (second k) 5))))
                     (vargs (mapcar (lambda (p) (list :reg p)) vparams))
                     (e `(vmap ,w (lambda ,vparams ,(sublis whole-sub lbody :test #'equal)) ,@vargs))
                     (target '(:slot dst 128))
                     (sc nil) (vc nil))
                (multiple-value-bind (c st) (cellvec-cover-and-prove e fields target h-spu 'isa.a64::a64)
                  (setq sc c)
                  (when c (incf spu-cov))
                  (when (eq st :proved) (incf spu-prv))
                  (when (eq st :refuted)
                    (incf spu-ref)
                    (format t "REFUTED A64->SPU ~A w~D~%" (getf tl :op) w)))
                (multiple-value-bind (c st) (cellvec-cover-and-prove e fields target h-vmx 'isa.a64::a64)
                  (setq vc c)
                  (when c (incf vmx-cov))
                  (when (eq st :proved) (incf vmx-prv))
                  (when (eq st :refuted)
                    (incf vmx-ref)
                    (format t "REFUTED A64->VMX ~A w~D~%" (getf tl :op) w)))
                (when (or sc vc) (incf either-cov))))))))
    (format t "A64 NEON exact lane tiles: ~D~%" maps)
    (format t "  Cell SPU: ~D/~D covered, ~D proved, ~D refuted~%" spu-cov maps spu-prv spu-ref)
    (format t "  Cell VMX: ~D/~D covered, ~D proved, ~D refuted~%" vmx-cov maps vmx-prv vmx-ref)
    (format t "  Cell (SPU or VMX): ~D/~D covered~%" either-cov maps))

  ;; ---- 6. Cross-covering Cell VMX <-> Cell SPU -------------------------------------------------
  (format t "~%=== Cross-Covering Cell VMX <-> Cell SPU ===~%")
  (flet ((cross (src-tiles dst-host guest-isa label)
           (let ((total 0) (cov 0) (prv 0) (ref 0))
             (dolist (tl src-tiles)
               (when (getf tl :lanes)
                 (incf total)
                 (let* ((params (getf tl :params))
                        (okinds (getf tl :okinds))
                        (fields (loop for p in params for k in okinds
                                      collect (cons p (if (and (consp k) (eq (car k) :imm)) (second k) 7))))
                        (reg-sub (loop for p in params for k in okinds
                                       when (eq k :v128) collect (cons p (list :reg p))))
                        (e (sublis reg-sub (getf tl :body) :test #'equal))
                        (target '(:slot dst 128)))
                   (multiple-value-bind (c st) (cellvec-cover-and-prove e fields target dst-host guest-isa)
                     (when c (incf cov))
                     (when (eq st :proved) (incf prv))
                     (when (eq st :refuted)
                       (incf ref)
                       (format t "REFUTED ~A ~A~%" label (getf tl :op)))))))
             (format t "  ~A: ~D/~D covered, ~D proved, ~D refuted~%" label cov total prv ref))))
    (cross (vmx-vec-tiles) (isel-host :spu-vec) 'isa.ppc::ppu "VMX -> SPU")
    (cross (spu-vec-tiles) (isel-host :vmx) 'isa.spu::spu "SPU -> VMX")))
