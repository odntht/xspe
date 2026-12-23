;;;; cellvec.lisp - Cell Broadband Engine (SPU & PPU VMX/AltiVec) 128-bit SIMD host tiles and lane cover.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Generic host-tile SIMD lane cover for both 128-bit vector execution units of the Cell BE:
;;;;   - Cell SPU (src/isa/spu): 128-bit GPRs (DEFSPU), derived automatically by walking
;;;;     (ISA-INSN-LIST 'ISA.SPU::SPU) via GUEST-WRITES.
;;;;   - Cell PPU VMX / AltiVec (src/isa/ppc/vmx.lisp): 128-bit VRs (DEFVMX), derived automatically
;;;;     by walking (ISA-INSN-LIST 'ISA.PPC::PPU) via GUEST-WRITES (fixing Rc = 0 for compares,
;;;;     recording VSCR.SAT clobbers, and evaluating IEEE binary32 ops under reset VSCR.NJ = 0).
;;;;
;;;; Zero hardcoded instruction tables: every :v128 whole-register tile and every per-lane
;;;; (:lane8, :lane16, :lane32, :lane64) tile view is extracted directly from DEFINSN semantics.
;;;; Both hosts delegate lane-body decomposition, scalar splat lifting, and :v128 plan lifting to
;;;; tile.lisp's shared host-neutral lane core (LANE-REGISTERS, NARROW-BIT-TESTS, LIFT-SCALARS,
;;;; LANE-PLAN-V128, VEC-LEAF-P, VEC-FINITE-BIND, VEC-LANE-COVER-BODY).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(spu-vec-tiles spu-vec-lane-tiles spu-vec-width-tiles spu-vec-lane-cover
            vmx-vec-tiles vmx-vec-lane-tiles vmx-vec-width-tiles vmx-vec-lane-cover
            cell-vec-lane-cover cell-lane-alternatives cell-vec-leaf-p cell-vec-leaf-cost
            cell-vec-bind-target cell-vec-operand-value)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  ;; ---- shared expression folding, purity checks and lane extraction ----------------------------

  (defun cell-vec-fold (x)
    "Fold constant subexpressions and constant IF/AND/OR tests after fixing state bits (e.g. VSCR.NJ = 0,
     FPSCR = 0, Rc = 0) while preserving core vocabulary forms and uninterpreted float primitives."
    (cond
      ((or (atom x) (eq (car x) 'quote)) x)
      ((eq (car x) 'lambda)
       (list* 'lambda (second x) (mapcar #'cell-vec-fold (cddr x))))
      ((member (car x) '(let let*))
       (list* (car x)
              (mapcar (lambda (b) (if (consp b) (list (first b) (cell-vec-fold (second b))) b)) (second x))
              (mapcar #'cell-vec-fold (cddr x))))
      ((eq (car x) 'if)
       (let ((c (cell-vec-fold (second x))))
         (cond ((or (eq c t) (integerp c)) (cell-vec-fold (third x)))
               ((null c) (cell-vec-fold (fourth x)))
               (t (let ((a (cell-vec-fold (third x)))
                        (b (cell-vec-fold (fourth x))))
                    (if (equal a b) a (list 'if c a b)))))))
      ((eq (car x) 'and)
       (let ((args nil))
         (dolist (a (cdr x) (cond ((null args) t) ((null (cdr args)) (car args)) (t (cons 'and (nreverse args)))))
           (let ((v (cell-vec-fold a)))
             (cond ((null v) (return nil))
                   ((eq v t))
                   (t (push v args)))))))
      ((eq (car x) 'or)
       (let ((args nil))
         (dolist (a (cdr x) (cond ((null args) nil) ((null (cdr args)) (car args)) (t (cons 'or (nreverse args)))))
           (let ((v (cell-vec-fold a)))
             (cond ((eq v t) (return t))
                   ((null v))
                   (t (push v args)))))))
      ;; a lane put into 0: its value where the lane stands (GBB's bits in the preferred word)
      ((and (eq (car x) 'set-lane-le) (eql (third x) 0) (integerp (fourth x)))
       (let* ((n (second x)) (v (cell-vec-fold (fifth x))) (u (uwidth v)))
         `(ash ,(if (and u (<= u n)) v `(wrap ,n ,v)) ,(* n (fourth x)))))
      ((eq (car x) 'not)
       (let ((v (cell-vec-fold (second x))))
         (cond ((eq v t) nil)
               ((null v) t)
               (t (list 'not v)))))
      (t
       (let ((y (cons (car x) (mapcar #'cell-vec-fold (cdr x)))))
         (if (and (not (free-symbols-p y)) (plain-calls-p y)
                  (not (member (car y) '(vmap vsplat fadd fsub fmul fdiv fsqrt ffma fcvt fround-int
                                         int-to-f fcvt-to-int fmax fmin fabs fneg fsign feq flt fle
                                         funord fnan-p fsnan-p fzero-p finf-p fsubnormal-p fquiet
                                         fdefault-nan fdaz fftz fflags fexp2 flog2))))
             (let ((v (eval y)))
               (if (or (integerp v) (eq v t) (null v)) v y))
             y)))))

  (defun cell-vec-closed-p (x &optional bound)
    "T when X references no leftover guest state (:reg/:rf/:flag/:slot/:effect), memory op,
     external ISA helper function, or :unknown."
    (cond ((null x) t)
          ((eq x :unknown) nil)
          ((atom x) t)
          ((eq (car x) 'quote) t)
          ((eq (car x) 'lambda)
           (every (lambda (f) (cell-vec-closed-p f (append (second x) bound))) (cddr x)))
          ((member (car x) '(let let*))
           (let ((b bound))
             (and (every (lambda (bind)
                           (let ((ok (if (consp bind) (cell-vec-closed-p (second bind) b) t)))
                             (when (eq (car x) 'let*)
                               (push (if (consp bind) (first bind) bind) b))
                             ok))
                         (second x))
                  (let ((body-bound (append (mapcar (lambda (bind) (if (consp bind) (first bind) bind))
                                                    (second x))
                                            bound)))
                    (every (lambda (f) (cell-vec-closed-p f body-bound)) (cddr x))))))
          ((eq (car x) 'cond)
           (every (lambda (cl) (every (lambda (f) (cell-vec-closed-p f bound)) cl)) (cdr x)))
          ((member (car x) '(:reg :rf :flag :slot :effect raise
                             mem-read mem-write wmem-read wmem-write smem-read smem-write
                             spu-ls-load spu-ls-store))
           nil)
          ((and (symbolp (car x)) (not (member (car x) bound))
                (let ((p (symbol-package (car x))))
                  (and p (member (package-name p) '("ISA.SPU" "ISA.PPC") :test #'string=))))
           nil)
          (t (every (lambda (y) (cell-vec-closed-p y bound)) (cdr x)))))

  (defun cell-pure-bitwise-p (x params w)
    "T when X is a pure bitwise expression over PARAMS independent of lane width W."
    (cond ((member x params) t)
          ((eql x 0) t)
          ((and (integerp x) (= x (1- (ash 1 w)))) t)
          ((atom x) nil)
          ((and (eq (car x) 'wrap) (eql (second x) w) (= (length x) 3))
           (cell-pure-bitwise-p (third x) params w))
          ((member (car x) '(logand logior logxor lognot))
           (every (lambda (a) (cell-pure-bitwise-p a params w)) (cdr x)))
          (t nil)))

  (defun cell-rewrap-bitwise (x w new-w)
    "Rescale pure bitwise expression X from width W to NEW-W."
    (cond ((and (integerp x) (= x (1- (ash 1 w)))) (1- (ash 1 new-w)))
          ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (eq (car x) 'wrap) (eql (second x) w) (= (length x) 3))
           (let ((inner (cell-rewrap-bitwise (third x) w new-w)))
             (if (and (consp inner) (member (car inner) '(logand logior logxor)))
                 inner
                 `(wrap ,new-w ,inner))))
          (t (cons (car x) (mapcar (lambda (a) (cell-rewrap-bitwise a w new-w)) (cdr x))))))

  (defun cell-lane-okinds (params body w vec-params imm-widths whole-params)
    "Compute the operand kinds of PARAMS for a lane tile at width W."
    (mapcar (lambda (p)
              (cond ((assoc p imm-widths) (list :imm (cdr (assoc p imm-widths)) :zext))
                    ((member p whole-params) :v128)
                    ((and (member p vec-params) (whole-only-p p body)) :v128)
                    (t (lane-kind w))))
            params))

  (defun cell-extract-lanes (body params okinds)
    "Derive all per-lane views ((w lane-params lane-body lane-okinds) ...) from a 128-bit vector
     tile BODY with PARAMS and OKINDS. Recognizes:
       1. Pure 128-bit bitwise forms (and/or/xor/andc/orc/nand/nor/eqv/selb, vand/.../vsel) -> all 4 lane widths.
       2. Bitwise op with a (vsplat w imm-expr) operand (e.g. SPU andi/andhi/andbi/ori/xori) -> lane width w.
       3. Direct (vmap w (lambda ...) args...) including vlanes-be forms lowered through tile.lisp's
          shared LANE-REGISTERS (e.g. shufb, vperm, dfa..dfcmgt)."
    (let* ((vec-params (loop for p in params for k in okinds when (eq k :v128) collect p))
           (imm-widths (loop for p in params for k in okinds
                             when (and (consp k) (eq (car k) :imm)) collect (cons p (second k))))
           (body (choice-as-lane-map
                  (if (and (consp body) (eq (car body) 'wrap) (eql (second body) 128) (= (length body) 3)
                           (consp (third body)) (member (car (third body)) '(vmap logand logior logxor if)))
                      (third body)
                      body))))
      (cond
        ;; 1. Pure 128-bit bitwise logic: valid at every lane width (8, 16, 32, 64)
        ((and vec-params (null imm-widths) (cell-pure-bitwise-p body vec-params 128))
         (loop for lw in *lane-widths*
               for lb = (simp (cell-rewrap-bitwise body 128 lw))
               for lparams = (remove-if-not (lambda (p) (tree-has p lb)) params)
               when lparams
                 collect (list lw lparams lb (loop repeat (length lparams) collect (lane-kind lw)))))

        ;; 2. Bitwise op of a vector register with a splatted immediate: (op reg (vsplat w expr))
        ((and (consp body) (member (car body) '(logand logior logxor)) (= (length body) 3)
              (let ((a (second body)) (b (third body)))
                (or (and (member a vec-params) (consp b) (eq (car b) 'vsplat) (member (second b) *lane-widths*))
                    (and (member b vec-params) (consp a) (eq (car a) 'vsplat) (member (second a) *lane-widths*)))))
         (let* ((op (car body))
                (a (second body)) (b (third body))
                (reg (if (member a vec-params) a b))
                (spl (if (member a vec-params) b a))
                (w (second spl))
                (spl-e (third spl))
                (lb (simp `(,op ,reg (wrap ,w ,spl-e))))
                (lparams (remove-if-not (lambda (p) (tree-has p lb)) params)))
           (when (and lparams (not (tree-has 'vsplat lb)))
             (list (list w lparams lb (cell-lane-okinds lparams lb w vec-params imm-widths nil))))))

        ;; 3. VMAP (including symexec's vlanes-be forms, normalized by tile.lisp's shared LANE-REGISTERS)
        ((and (consp body) (eq (car body) 'vmap))
         (let ((parts (vmap-parts body)))
           (when (and parts (member (first parts) *lane-widths*))
             (multiple-value-bind (reg-parts whole-alist) (lane-registers parts)
               (destructuring-bind (w lps lbody0 largs) reg-parts
                 ;; Reject structural shuffles/merges/packs whose body still depends on a constant index vector
                 (let ((const-params (loop for p in lps for a in largs when (integerp a) collect p)))
                   (unless (some (lambda (cp) (tree-has cp lbody0)) const-params)
                     ;; Map lane/whole placeholders back to the tile's own parameter symbols
                     (let* ((param-sub (append (loop for p in lps for a in largs
                                                     when (member a params) collect (cons p a))
                                               (loop for (wsym . v) in whole-alist
                                                     when (member v params) collect (cons wsym v))))
                            (whole-params (loop for (wsym . v) in whole-alist
                                                when (member v params) collect v)))
                       ;; Ensure every non-constant vmap argument mapped to a tile parameter
                       (when (every (lambda (p a) (or (integerp a) (member a params))) lps largs)
                         (let* ((lbody (let ((*uwidth-leaf*
                                               (lambda (x)
                                                 (cond ((member x whole-params) 128)
                                                       ((member x vec-params) w)
                                                       ((cdr (assoc x imm-widths)))
                                                       (t nil)))))
                                         (lane-low-fields (simp (width-tidy (simp (sublis param-sub lbody0 :test #'equal)))))))
                                (used (remove-if-not (lambda (p) (tree-has p lbody)) params)))
                           (when (and used (equal used params))
                             (list (list w used lbody
                                         (cell-lane-okinds used lbody w vec-params imm-widths whole-params))))))))))))))

        (t nil))))

  ;; ---- Cell SPU host vector tiles derived directly from src/isa/spu DEFINSNs -------------------

  (defun spu-fpscr-write-p (w)
    "T when symexec write W targets SPU's cumulative FPSCR register."
    (and (consp (car w)) (eq (caar w) :place) (consp (second (car w)))
         (eq (car (second (car w))) :rf) (symbolp (second (second (car w))))
         (string= (symbol-name (second (second (car w)))) "FPSCR")))

  (defun spu-derive-vec-tile (insn)
    "Derive one 128-bit :v128 tile (and its per-lane views) from SPU DEFINSN INSN, or nil when INSN
     accesses memory, control flow, channels, or unmodelled state, or is described by a stand-in (its fact :stand-in):
     what the machine computes there is something else."
    (let ((isa (insn-isa insn)))
     (unless (getf (core::insn-props insn) :stand-in)
      (multiple-value-bind (w0 traps) (tile-writes insn (guest-assumptions insn))
        (let* ((w0 (latest-writes w0))
               (clob-fpscr (some #'spu-fpscr-write-p w0))
               (w (remove-if #'spu-fpscr-write-p w0))
               (key (and (= (length w) 1) (car (first w))))
               (rhs0 (and key (cdr (first w)))))
          (when (and key (consp key) (eq (car key) :reg) (symbolp (second key))
                     (not (eq rhs0 :unknown)) (null traps))
            ;; Under reset FPSCR = 0 (round-to-nearest-even on both double slices), inline (:rf fpscr) -> 0
            (let* ((fpscr-sym (intern "FPSCR" (find-package :isa.spu)))
                   (rhs1 (cell-vec-fold (sublis (list (cons (list :rf fpscr-sym) 0)) rhs0 :test #'equal)))
                   (rhs (width-normal rhs1 insn key)))
              (when (cell-vec-closed-p
                     (sublis (loop for f in (insn-fields insn)
                                   collect (cons (list :reg (first f)) (first f)))
                             rhs :test #'equal))
                (let* ((regs (loop for f in (insn-fields insn)
                                   when (tree-has (list :reg (first f)) rhs) collect (first f)))
                       (imms (loop for f in (insn-fields insn)
                                   when (and (not (member (first f) regs)) (tree-has (first f) rhs))
                                     collect f))
                       (vars (mapcar (lambda (r) (cons (list :reg r) r)) regs))
                       (params (append regs (mapcar #'first imms)))
                       (okinds (append (loop repeat (length regs) collect :v128)
                                       (mapcar (lambda (f) (list :imm (third f) :zext)) imms)))
                       (body (simp (sublis vars rhs :test #'equal)))
                       (lanes (cell-extract-lanes body params okinds)))
                  (when params
                    (append (list :op (insn-name insn) :rkind :v128
                                  :params params :okinds okinds
                                  :body body :raw rhs0 :lanes lanes
                                  :insn (insn-name insn))
                            (when clob-fpscr (list :clobbers '(:fpscr))))))))))))))

  (defconstant +cell-word-place+ 96 "the bit where a vector register holds a scalar: the SPU's preferred word, VMX's element 0")
  (defvar *cell-word-tile* (list :op :word :rkind :i64 :params '(v) :okinds '(:v128) :body `(bit-field v ,+cell-word-place+ 32))
    "a scalar as the register that holds it: no instruction")

  (defvar *spu-vec-tiles* (make-hash-table :test 'eq) "SPU ISA -> derived :v128 tiles")
  (defvar *spu-vec-lane-tiles* (make-hash-table :test 'eq) "SPU ISA -> derived lane tiles")

  (defun spu-vec-tiles (&optional (isa (and (find-package :isa.spu) (intern "SPU" :isa.spu))))
    "Every 128-bit vector tile derived from SPU DEFINSNs (zero hand-authored tables)."
    (when (and isa (gethash isa core::*isas*))
      (or (gethash isa *spu-vec-tiles*)
          (setf (gethash isa *spu-vec-tiles*)
                (cons *cell-word-tile*
                      (remove nil (mapcar #'spu-derive-vec-tile (isa-insn-list isa))))))))

  (defun spu-vec-lane-tiles (&optional (isa (and (find-package :isa.spu) (intern "SPU" :isa.spu))))
    "Per-lane views (:lane8, :lane16, :lane32, :lane64) of SPU's derived :v128 tiles."
    (when (and isa (gethash isa core::*isas*))
      (or (gethash isa *spu-vec-lane-tiles*)
          (setf (gethash isa *spu-vec-lane-tiles*)
                (loop for tl in (spu-vec-tiles isa)
                      append (loop for (w params body okinds) in (getf tl :lanes)
                                   collect (list :op (getf tl :op) :rkind (lane-kind w)
                                                 :params params :okinds okinds :body body
                                                 :insn (getf tl :insn)
                                                 :clobbers (getf tl :clobbers))))))))

  (defun spu-vec-width-tiles (w &optional (isa (and (find-package :isa.spu) (intern "SPU" :isa.spu))))
    (remove-if-not (lambda (tl) (eq (getf tl :rkind) (lane-kind w))) (spu-vec-lane-tiles isa)))

  ;; ---- Cell PPU VMX / AltiVec host vector tiles derived directly from src/isa/ppc DEFINSNs -----

  (defun vmx-vr-place-p (key)
    "T when symexec write KEY is a PPU VMX vector register (:place (:rf vr f))."
    (and (consp key) (eq (car key) :place) (consp (second key))
         (eq (car (second key)) :rf) (symbolp (second (second key)))
         (string= (symbol-name (second (second key))) "VR")
         (symbolp (third (second key)))))

  (defun vmx-vscr-sat-write-p (w)
    "T when symexec write W is VMX's sticky saturation flag (:place (:flag vscr sat))."
    (and (consp (car w)) (eq (caar w) :place) (consp (second (car w)))
         (eq (car (second (car w))) :flag) (symbolp (second (second (car w))))
         (string= (symbol-name (second (second (car w)))) "VSCR")
         (symbolp (third (second (car w))))
         (string= (symbol-name (third (second (car w)))) "SAT")))

  (defun vmx-derive-vec-tile (insn)
    "Derive one 128-bit :v128 tile (and its per-lane views) from a PPU VMX DEFINSN, or nil when INSN
     is not a pure VR-writing vector operation."
    (let* ((isa (insn-isa insn))
           (ppc-pkg (find-package :isa.ppc))
           (vr-sym (and ppc-pkg (intern "VR" ppc-pkg)))
           (rc-sym (and ppc-pkg (intern "RC" ppc-pkg)))
           (vscr-sym (and ppc-pkg (intern "VSCR" ppc-pkg)))
           (nj-sym (and ppc-pkg (intern "NJ" ppc-pkg)))
           (has-vr (and vr-sym (tree-has vr-sym (insn-body insn)))))
      (when has-vr
        (let* ((*pure-fns* (if (fboundp 'ppu-readers) (ppu-readers) *pure-fns*))
               (has-rc (and rc-sym (find rc-sym (insn-fields insn) :key #'first)))
               (fixed (when has-rc (list (cons rc-sym 0))))
               (base (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions insn)))
               (assume (append fixed base)))
          (multiple-value-bind (w0 traps) (tile-writes insn assume)
            (let* ((w0 (latest-writes w0))
                   (clob-sat (some #'vmx-vscr-sat-write-p w0))
                   (w (remove-if #'vmx-vscr-sat-write-p w0))
                   (key (and (= (length w) 1) (car (first w))))
                   (rhs0 (and key (cdr (first w)))))
              (when (and key (vmx-vr-place-p key) (not (eq rhs0 :unknown)) (null traps))
                ;; Under reset VSCR.NJ = 0 (IEEE Java mode, no DAZ/FTZ) and Rc = 0
                (let* ((nj-place (list :flag vscr-sym nj-sym))
                       (rhs1 (cell-vec-fold (sublis (append (list (cons nj-place 0)) fixed) rhs0 :test #'equal)))
                       (rhs (let ((*uwidth-leaf*
                                    (lambda (x)
                                      (cond ((and (consp x) (eq (car x) :rf) (eq (second x) vr-sym)) 128)
                                            ((symbolp x)
                                             (let ((fs (find x (insn-fields insn) :key #'first)))
                                               (and fs (third fs))))
                                            (t nil)))))
                              (let ((y (simp (width-tidy (simp `(wrap 128 ,rhs1))))))
                                (loop for z = (simp (width-tidy y)) until (equal z y) do (setq y z))
                                y)))
                       (regs (loop for f in (insn-fields insn)
                                   when (tree-has (list :rf vr-sym (first f)) rhs) collect (first f)))
                       (imms (loop for f in (insn-fields insn)
                                   when (and (not (member (first f) regs))
                                             (not (assoc (first f) fixed))
                                             (tree-has (first f) rhs))
                                     collect f))
                       (vars (mapcar (lambda (r) (cons (list :rf vr-sym r) r)) regs))
                       (body (simp (sublis vars rhs :test #'equal))))
                  (when (and (or regs imms) (cell-vec-closed-p body))
                    (let* ((params (append regs (mapcar #'first imms)))
                           (okinds (append (loop repeat (length regs) collect :v128)
                                           (mapcar (lambda (f) (list :imm (third f) :zext)) imms)))
                           (lanes (cell-extract-lanes body params okinds)))
                      (append (list :op (insn-name insn) :rkind :v128
                                    :params params :okinds okinds
                                    :body body :raw rhs0 :lanes lanes
                                    :insn (insn-name insn))
                              (when fixed (list :fixed fixed))
                              (when (tree-has nj-place rhs0) (list :nj t)) ; right only while VSCR[NJ] is 0
                              (when clob-sat (list :clobbers '(:vscr-sat))))))))))))))

  (defvar *vmx-vec-tiles* (make-hash-table :test 'eq) "PPU ISA -> derived VMX :v128 tiles")
  (defvar *vmx-vec-lane-tiles* (make-hash-table :test 'eq) "PPU ISA -> derived VMX lane tiles")

  (defun vmx-vec-tiles (&optional (isa (and (find-package :isa.ppc) (intern "PPU" :isa.ppc))))
    "Every 128-bit VMX/AltiVec vector tile derived from PPU DEFINSNs (zero hand-authored tables)."
    (when (and isa (gethash isa core::*isas*))
      (or (gethash isa *vmx-vec-tiles*)
          (setf (gethash isa *vmx-vec-tiles*)
                (cons *cell-word-tile* (remove nil (mapcar #'vmx-derive-vec-tile (isa-insn-list isa))))))))

  (defun vmx-vec-lane-tiles (&optional (isa (and (find-package :isa.ppc) (intern "PPU" :isa.ppc))))
    "Per-lane views (:lane8, :lane16, :lane32, :lane64) of PPU VMX's derived :v128 tiles."
    (when (and isa (gethash isa core::*isas*))
      (or (gethash isa *vmx-vec-lane-tiles*)
          (setf (gethash isa *vmx-vec-lane-tiles*)
                (loop for tl in (vmx-vec-tiles isa)
                      append (loop for (w params body okinds) in (getf tl :lanes)
                                   collect (list :op (getf tl :op) :rkind (lane-kind w)
                                                 :params params :okinds okinds :body body
                                                 :insn (getf tl :insn)
                                                 :fixed (getf tl :fixed) :nj (getf tl :nj)
                                                 :clobbers (getf tl :clobbers))))))))

  (defun vmx-vec-width-tiles (w &optional (isa (and (find-package :isa.ppc) (intern "PPU" :isa.ppc))))
    (remove-if-not (lambda (tl) (eq (getf tl :rkind) (lane-kind w))) (vmx-vec-lane-tiles isa)))

  ;; ---- Cell host operand view, leaves, bind target and lane alternatives -----------------------

  (defun cell-vec-operand-value (kind x)
    "Operand X as a 128-bit Cell SIMD tile (SPU or VMX) sees it (PLAN-EXPR's OPERAND)."
    (cond ((eq kind :v128) `(wrap 128 ,x))
          ((eq kind :i64) `(wrap 64 ,x))
          ((eq kind :space) x)
          ((and (consp kind) (eq (car kind) :imm))
           (if (eq (third kind) :sext)
               `(sext ,(second kind) (wrap ,(second kind) ,x))
               `(wrap ,(second kind) ,x)))
          ((and (consp kind) (eq (car kind) :field)) `(wrap ,(second kind) ,x))
          (t x)))

  (defun cell-vec-leaf-p (expr kind leaves)
    "Free operand of KIND for a 128-bit Cell vector host (SPU or VMX): a 128-bit guest register
     (:reg, :rf, or :slot of width 128), a static 128-bit constant vector, or an immediate fitting KIND."
    (declare (ignore leaves))
    (cond ((eq kind :v128)
           (or (and (consp expr) (member (car expr) '(:reg :slot :rf)) (eql (uwidth expr) 128))
               ;; a narrower register of the guest, held in the preferred word with 0 beside it
               (and (consp expr) (eq (car expr) 'ash) (eql (third expr) +cell-word-place+) (consp (second expr))
                    (eq (car (second expr)) :slot) (<= (or (uwidth (second expr)) 128) 32) (word-place (second expr)))
               (static-p expr)))
          ((consp kind)
           (and (static-p expr)
                (multiple-value-bind (lo hi) (const-range expr)
                  (and lo
                       (if (eq (third kind) :sext)
                           (and (>= lo (- (ash 1 (1- (second kind))))) (< hi (ash 1 (1- (second kind)))))
                           (and (>= lo 0) (< hi (ash 1 (second kind)))))))))
          (t nil)))

  (defun cell-vec-leaf-cost (expr kind)
    "Leaf cost on Cell SPU/VMX: registers and immediates are free (0); a static constant vector
     materialised via splat/il/constant-pool pays 1."
    (cond ((eq kind :v128)
           (if (and (consp expr) (or (member (car expr) '(:reg :slot :rf)) (consp (second expr)))) 0 1))
          ((lane-kind-width kind)
           (if (and (or (static-p expr) (lane-constant-p expr)) (not (member expr *lane-leaves*))) 1 0))
          (t 0)))

  (defun cell-vec-bind-target (tile var kind sub)
    "Width-sound bind target for 128-bit Cell vector tiles (SPU & VMX)."
    (cond ((eq kind :v128)
           (cond ((let ((w (uwidth sub))) (and w (<= w 128))) sub)
                 ((modular-only-p var (getf tile :body) 128) (simp `(wrap 128 ,sub)))
                 (t :reject)))
          ((and (consp kind) (eq (car kind) :imm))
           (let ((m (modular-width var (getf tile :body))) (w (second kind)))
             (cond ((and m (<= m w) (not (cell-vec-leaf-p sub kind nil)))
                    (simp (if (eq (third kind) :sext) `(sext ,m (wrap ,m ,sub)) `(wrap ,m ,sub))))
                   ((and (eq (third kind) :zext) (signed-only-p var w (getf tile :body))
                         (static-p sub) (not (cell-vec-leaf-p sub kind nil))
                         (multiple-value-bind (lo hi) (const-range sub)
                           (and lo (>= lo (- (ash 1 (1- w)))) (< hi (ash 1 (1- w))))))
                    `(wrap ,w ,sub))
                   (t sub))))
          (t sub)))

  (defun cell-pow2-mask-bits (m)
    "If M = 2^k - 1 (k > 0), return k; else nil."
    (when (and (integerp m) (> m 0) (= (logand m (1+ m)) 0))
      (integer-length m)))

  (defun cell-log2 (w)
    (ecase w (8 3) (16 4) (32 5) (64 6)))

  (defun cell-lane-host-alternatives (expr w target)
    "Cell SPU (:spu) or PPU VMX (:vmx) host-specific lane spellings passed as HOST to tile.lisp's
     shared LANE-ALTERNATIVES. Every identity is exact over w-bit unsigned lane values and
     SAT-proved on every lowered plan."
    (when (or (static-p expr) (lane-constant-p expr))
      (return-from cell-lane-host-alternatives nil))
    (let ((out nil)
          (all-ones (1- (ash 1 w)))
          (top (ash 1 (1- w)))
          (lw (cell-log2 w))
          (spu-p (eq target :spu))
          (vmx-p (eq target :vmx)))
      (flet ((fits (x)
               (or (member x *lane-leaves*)
                   (and (integerp x) (<= 0 x all-ones))
                   (let ((u (uwidth x))) (and u (<= u w)))))
             (count-p (n)
               (or (member n *lane-leaves*)
                   (and (integerp n) (>= n 0))
                   (let ((u (uwidth n))) (and u (<= u w)))
                   (multiple-value-bind (lo) (const-range n) (and lo (>= lo 0)))))
             (neg-count (y)
               (cond ((and (integerp y) (< y 0)) (- y))
                     ((and (consp y) (eq (car y) '-) (= (length y) 2)) (second y))
                     (t nil)))
             ;; a count past the lane as the lane's width
             (at-most-w (n) (let ((u (uwidth n))) (if (and u (<= u lw)) n `(if (> ,n ,(1- w)) ,w ,n))))
             ;; a count these rules have made: a choice, a field, or a negation cut to its bits
             (made-count-p (n)
               (and (consp n) (or (member (car n) '(if bit-field logand))
                                  (and (eq (car n) 'wrap) (consp (third n)) (eq (car (third n)) '-) (= (length (third n)) 2)))))
             (shufb-form (a b ctrl)
               `(if (= (bit-field ,ctrl 6 2) 2) 0
                    (if (= (bit-field ,ctrl 5 3) 6) 255
                        (if (= (bit-field ,ctrl 5 3) 7) 128
                            (if (logbitp 4 ,ctrl)
                                (lane-le 8 ,b (- 15 (bit-field ,ctrl 0 4)))
                                (lane-le 8 ,a (- 15 (bit-field ,ctrl 0 4)))))))))
        (case (car expr)
          (wrap
           (when (and (eql (second expr) w) (= (length expr) 3) (consp (third expr)))
             (let ((e (third expr)))
               (case (car e)
                 ;; Bitwise NOT via NOR(x, x) -> SPU nor / VMX vnor in 1 op
                 (lognot
                  (when (= (length e) 2)
                    (let ((x (second e)))
                      (unless (and (consp x) (eq (car x) 'logior))
                        (push `(wrap ,w (lognot (logior ,x ,x))) out)))))
                 ;; Saturation: (wrap w (saturate lo hi e)) -> VMX (satu/sats w e) or SPU unsigned sat
                 (saturate
                  (when (= (length e) 4)
                    (let ((lo (second e)) (hi (third e)) (arg (fourth e)))
                      (cond
                        ((and (eql lo 0) (eql hi all-ones))
                         (when vmx-p (push `(satu ,w ,arg) out))
                         (when (and spu-p (member w '(16 32)) (consp arg) (= (length arg) 3))
                           (let ((a (second arg)) (b (third arg)))
                             (when (and (fits a) (fits b))
                               (cond
                                 ((eq (car arg) '+)
                                  (let ((s `(wrap ,w (+ ,a ,b))))
                                    (push `(logior ,s (if (> ,a ,s) ,all-ones 0)) out)))
                                 ((eq (car arg) '-)
                                  (push `(logand (wrap ,w (- ,a ,b)) (if (> ,a ,b) ,all-ones 0)) out)))))))
                        ((and vmx-p (eql lo (- top)) (eql hi (1- top)))
                         (push `(sats ,w ,arg) out))))))
                 ;; Multiply:
                 ;;   VMX w=16: (wrap 16 (* a b)) -> (wrap 16 (+ (* a b) 0)) (vmladduhm)
                 ;;   SPU w=32: (wrap 32 (* a b)) -> mpyu + mpyh + mpyh
                 (*
                  (when (= (length e) 3)
                    (let ((a (second e)) (b (third e)))
                      (when (and vmx-p (= w 16) (fits a) (fits b))
                        (push `(wrap 16 (+ (* ,a ,b) 0)) out))
                      ;; (a factor of at most 16 bits has no high half; a half read with its sign is LANE-FACTOR's)
                      (when (and spu-p (= w 32) (fits a) (fits b))
                        (let ((cross (loop for (x y) in (list (list a b) (list b a)) for u = (uwidth x)
                                           unless (and u (<= u 16))
                                             collect `(wrap 32 (ash (* (bit-field ,x 16 16) (wrap 16 ,y)) 16)))))
                          (when (and cross (notany (lambda (x) (let ((f (lane-factor x w #'fits))) (and (consp f) (eq (car f) 'sext)))) (list a b)))
                            (push `(wrap 32 (+ (* (wrap 16 ,a) (wrap 16 ,b))
                                               ,(if (cdr cross) `(wrap 32 (+ ,@cross)) (first cross))))
                                  out)))))))
                 ;; SPU PMADDWD: strip redundant (bit-field x 0 16) inside (sext 16 ...)
                 (+
                  (when (and spu-p (= w 32) (= (length e) 3))
                    (let ((t1 (second e)) (t2 (third e)))
                      (labels ((clean-lo16 (z)
                                 (if (and (consp z) (eq (car z) 'sext) (eql (second z) 16)
                                          (consp (third z)) (eq (car (third z)) 'bit-field)
                                          (eql (third (third z)) 0) (eql (fourth (third z)) 16))
                                     `(sext 16 ,(second (third z)))
                                     z))
                               (clean-prod (p)
                                 (if (and (consp p) (eq (car p) '*) (= (length p) 3))
                                     `(* ,(clean-lo16 (second p)) ,(clean-lo16 (third p)))
                                     p)))
                        (let ((c1 (clean-prod t1)) (c2 (clean-prod t2)))
                          (when (or (not (equal c1 t1)) (not (equal c2 t2)))
                            (push `(wrap 32 (+ ,c1 (wrap 32 ,c2))) out)
                            (push `(wrap 32 (+ ,c2 (wrap 32 ,c1))) out)))))))
                 ;; Arithmetic right shift & Left shift
                 (ash
                  (when (= (length e) 3)
                    (let ((x (second e)) (c (third e)))
                      (let ((n (neg-count c)))
                        (when (and n (consp x) (eq (car x) 'sext) (eql (second x) w) (= (length x) 3))
                          (let* ((v (third x))
                                 (base (cond
                                         ((and (consp n) (eq (car n) 'if) (= (length n) 4)
                                               (consp (second n)) (eq (car (second n)) '>)
                                               (eql (third (second n)) (1- w))
                                               (member (third n) (list w (1- w)))
                                               (equal (fourth n) (second (second n))))
                                          (second (second n)))
                                         (t n))))
                            (when (and base (count-p base)
                                       (not (made-count-p base)))
                              ;; VMX: clamp count to w - 1 so low log2(w) bits hold exact shift (sign-fill at w-1)
                              (when (and vmx-p (member w '(8 16 32)))
                                (let ((clamped-vmx (if (integerp base)
                                                       (min base (1- w))
                                                       `(if (> ,base ,(1- w)) ,(1- w) ,base))))
                                  (push `(wrap ,w (ash (sext ,w ,v) (- (bit-field ,clamped-vmx 0 ,lw)))) out)))
                              ;; SPU (16/32-bit): clamp count to w and negate for rotma/rotmah
                              (when (and spu-p (member w '(16 32)))
                                (let* ((clamped-spu (if (integerp base)
                                                        (min base w)
                                                        (at-most-w base)))
                                       (neg-n (if (integerp clamped-spu)
                                                  (ldb (byte w 0) (- clamped-spu))
                                                  `(wrap ,w (- 0 ,clamped-spu)))))
                                  (push `(wrap ,w (ash (sext ,w ,v) (- (wrap ,(1+ lw) (- ,neg-n))))) out)))))))
                      ;; Left shift (wrap w (ash x n))
                      (when (and (not (neg-count c)) (count-p c)
                                 (not (made-count-p c))
                                 (not (and (consp x) (eq (car x) 'sext))))
                        (let ((u (uwidth c)))
                          (when (and vmx-p (member w '(8 16 32)) u (<= u lw))
                            (push `(wrap ,w (ash ,x (bit-field ,c 0 ,lw))) out))
                          (when (and spu-p (member w '(16 32)) u (<= u (1+ lw)))
                            (push `(wrap ,w (ash ,x (bit-field ,c 0 ,(1+ lw)))) out)))
                        (if (integerp c)
                            (when (and (>= c 0) (< c w))
                              (when (and vmx-p (member w '(8 16 32)))
                                (push `(wrap ,w (ash ,x (bit-field ,c 0 ,lw))) out))
                              (when (and spu-p (member w '(16 32)))
                                (push `(wrap ,w (ash ,x (bit-field ,c 0 ,(1+ lw)))) out)))
                            (progn
                              (when (and vmx-p (member w '(8 16 32)))
                                (push `(if (< ,c ,w) (wrap ,w (ash ,x (bit-field ,c 0 ,lw))) 0) out))
                              (when (and spu-p (member w '(16 32)))
                                (push `(wrap ,w (ash ,x (bit-field ,(at-most-w c) 0 ,(1+ lw)))) out)))))))))))
           ;; Narrow wrap (wrap k x) -> (bit-field x 0 k) for shift/permute count matching (k <= 6)
           (when (and (integerp (second expr)) (< 0 (second expr) w) (<= (second expr) 6)
                      (= (length expr) 3)
                      (not (and (consp (third expr)) (member (car (third expr)) '(ash if bit-field wrap)))))
             (push `(bit-field ,(third expr) 0 ,(second expr)) out)))

          ;; Unwrapped saturate (saturate lo hi e) -> VMX (satu/sats w e) or SPU unsigned sat
          (saturate
           (when (= (length expr) 4)
             (let ((lo (second expr)) (hi (third expr)) (arg (fourth expr)))
               (cond
                 ((and (eql lo 0) (eql hi all-ones))
                  (when vmx-p (push `(satu ,w ,arg) out))
                  (when (and spu-p (member w '(16 32)) (consp arg) (= (length arg) 3))
                    (let ((a (second arg)) (b (third arg)))
                      (when (and (fits a) (fits b))
                        (cond
                          ((eq (car arg) '+)
                           (let ((s `(wrap ,w (+ ,a ,b))))
                             (push `(logior ,s (if (> ,a ,s) ,all-ones 0)) out)))
                          ((eq (car arg) '-)
                           (push `(logand (wrap ,w (- ,a ,b)) (if (> ,a ,b) ,all-ones 0)) out)))))))
                 ((and vmx-p (eql lo (- top)) (eql hi (1- top)))
                  (push `(sats ,w ,arg) out))))))

          ;; Logical right shift (ash x (- n)) and rounded average (ash (+ a b 1) -1)
          (ash
           (when (= (length expr) 3)
             (let ((x (second expr)) (c (third expr)))
               (when (and (member w '(8 16 32)) (eql c -1)
                          (consp x) (eq (car x) '+) (= (length x) 4) (eql (fourth x) 1)
                          (fits (second x)) (fits (third x)))
                 (push `(avgr ,w ,(second x) ,(third x)) out))
               (let ((n (neg-count c)))
                 (when (and n (count-p n) (fits x)
                            (not (made-count-p n)))
                   (let ((u (uwidth n)))
                     (when (and vmx-p (member w '(8 16 32)) u (<= u lw))
                       (push `(ash ,x (- (bit-field ,n 0 ,lw))) out)))
                   (if (integerp n)
                       (when (and (>= n 0) (< n w))
                         (when (and vmx-p (member w '(8 16 32)))
                           (push `(ash ,x (- (bit-field ,n 0 ,lw))) out))
                         (when (and spu-p (member w '(16 32)))
                           (push `(ash ,x (- (wrap ,(1+ lw) (- ,(ldb (byte w 0) (- n)))))) out)))
                       (progn
                         (when (and vmx-p (member w '(8 16 32)))
                           (push `(if (< ,n ,w) (ash ,x (- (bit-field ,n 0 ,lw))) 0) out))
                         (when (and spu-p (member w '(16 32)))
                           (push `(ash ,x (- (wrap ,(1+ lw) (- (wrap ,w (- 0 ,(at-most-w n))))))) out)))))))))

          ;; Rotates: rotl <-> bit-field count (SPU rot/roth vs VMX vrl*), rotr -> rotl(w, x, -n)
          (rotl
           (when (and (= (length expr) 4) (eql (second expr) w))
             (let ((x (third expr)) (n (fourth expr)))
               (when (and spu-p (member w '(16 32)))
                 (cond
                   ((and (consp n) (eq (car n) 'logand) (= (length n) 3)
                         (eql (cell-pow2-mask-bits (third n)) lw))
                    (push `(rotl ,w ,x (bit-field ,(second n) 0 ,lw)) out))
                   ((not (and (consp n) (member (car n) '(bit-field logand))))
                    (push `(rotl ,w ,x (bit-field ,n 0 ,lw)) out))))
               (when (and vmx-p (member w '(8 16 32)) (consp n))
                 (when (and (eq (car n) 'bit-field) (eql (third n) 0) (eql (fourth n) lw))
                   (push `(rotl ,w ,x ,(second n)) out))
                 (when (and (eq (car n) 'logand) (= (length n) 3)
                            (eql (cell-pow2-mask-bits (third n)) lw))
                   (push `(rotl ,w ,x ,(second n)) out))))))
          (rotr
           (when (and (= (length expr) 4) (eql (second expr) w))
             (let ((x (third expr)) (n (fourth expr)))
               (push `(rotl ,w ,x ,(if (integerp n) (mod (- n) w) `(wrap ,w (- 0 ,n)))) out))))

          ;; Bitwise ANDC / bit-field mask normalization
          (logand
           (when (= (length expr) 3)
             (let ((a (second expr)) (b (third expr)))
               (let ((k (cell-pow2-mask-bits b)))
                 (when (and k (< k w) (<= k 6)
                            (not (and (consp a) (member (car a) '(ash if bit-field wrap)))))
                   (push `(bit-field ,a 0 ,k) out)))
               (when (and (consp a) (eq (car a) 'lognot) (= (length a) 2))
                 (push `(logand ,b (wrap ,w (lognot ,(second a)))) out))
               (when (and (consp b) (eq (car b) 'lognot) (= (length b) 2))
                 (push `(logand ,a (wrap ,w (lognot ,(second b)))) out))
               (when (and (consp a) (eq (car a) 'wrap) (eql (second a) w)
                          (consp (third a)) (eq (car (third a)) 'lognot))
                 (push `(logand ,b ,a) out)))))

          ;; Bitwise mux (SPU selb / VMX vsel operand order), SPU ORC, and right-rotate shift-or
          (logior
           (when (= (length expr) 3)
             (let ((x (second expr)) (y (third expr)))
               ;; Right-rotate spelling (VPRORD): (logior (wrap w (ash a (- 0 r))) (wrap w (ash a (logand (- w r) (1- w)))))
               (when (and (consp x) (eq (car x) 'wrap) (eql (second x) w)
                          (consp (third x)) (eq (car (third x)) 'ash) (= (length (third x)) 3)
                          (consp (third (third x))) (eq (car (third (third x))) '-)
                          (= (length (third (third x))) 3) (eql (second (third (third x))) 0)
                          (consp y) (eq (car y) 'wrap) (eql (second y) w)
                          (consp (third y)) (eq (car (third y)) 'ash) (= (length (third y)) 3)
                          (equal (second (third x)) (second (third y))))
                 (let ((a (second (third x)))
                       (r (third (third (third x))))
                       (lcnt (third (third y))))
                   (when (equal lcnt `(logand (- ,w ,r) ,(1- w)))
                     (push `(rotl ,w ,a (wrap ,w (- 0 ,r))) out))))
               ;; Left-rotate spelling (VPROLD): (logior (wrap w (ash a r)) (wrap w (ash a (- (- w r)))))
               (when (and (consp x) (eq (car x) 'wrap) (eql (second x) w)
                          (consp (third x)) (eq (car (third x)) 'ash) (= (length (third x)) 3)
                          (consp y) (eq (car y) 'wrap) (eql (second y) w)
                          (consp (third y)) (eq (car (third y)) 'ash) (= (length (third y)) 3)
                          (equal (second (third x)) (second (third y))))
                 (let ((a (second (third x)))
                       (r (third (third x)))
                       (rcnt (third (third y))))
                   (when (or (equal rcnt `(- (- ,w ,r)))
                             (equal rcnt `(- ,r ,w)))
                     (push `(rotl ,w ,a ,r) out))))
               (when spu-p
                 (when (and (consp x) (eq (car x) 'lognot) (= (length x) 2))
                   (push `(logior ,y (wrap ,w (lognot ,(second x)))) out))
                 (when (and (consp y) (eq (car y) 'lognot) (= (length y) 2))
                   (push `(logior ,x (wrap ,w (lognot ,(second y)))) out)))
               (flet ((try-sel (p1 p2)
                        (when (and (consp p1) (eq (car p1) 'logand) (= (length p1) 3)
                                   (consp p2) (eq (car p2) 'logand) (= (length p2) 3))
                          (dolist (c (list (second p1) (third p1)))
                            (let ((b (if (eq c (second p1)) (third p1) (second p1))))
                              (dolist (nc (list (second p2) (third p2)))
                                (let ((a (if (eq nc (second p2)) (third p2) (second p2))))
                                  (when (or (equal nc `(lognot ,c))
                                            (equal nc `(wrap ,w (lognot ,c))))
                                    (if spu-p
                                        (push `(logior (logand ,c ,b) (logand ,a (wrap ,w (lognot ,c)))) out)
                                        (push `(logior (logand ,b ,c) (logand ,a (wrap ,w (lognot ,c)))) out))))))))))
                 (try-sel x y)
                 (try-sel y x)))))

          ;; Conditional forms: sign-bit test, PSHUFB, guarded shifts, two-table byte gather, float eq
          (if
           (when (= (length expr) 4)
             (destructuring-bind (test a b) (cdr expr)
               ;; Sign-bit test on w-bit lane: bit (w-1) == 1 <-> 0 > sext(w, m)
               (let ((sign-var
                       (cond
                         ((and (consp test) (eq (car test) 'logbitp) (eql (second test) (1- w)))
                          (third test))
                         ((and (consp test) (eq (car test) '=) (= (length test) 3) (eql (third test) 1)
                               (consp (second test)) (eq (car (second test)) 'bit-field)
                               (eql (third (second test)) (1- w)) (eql (fourth (second test)) 1))
                          (second (second test)))
                         ((and (consp test) (eq (car test) '/=) (= (length test) 3) (eql (third test) 0)
                               (consp (second test)) (eq (car (second test)) 'bit-field)
                               (eql (third (second test)) (1- w)) (eql (fourth (second test)) 1))
                          (second (second test)))
                         ((and (consp test) (eq (car test) '=) (= (length test) 3) (eql (third test) top)
                               (consp (second test)) (eq (car (second test)) 'logand)
                               (eql (third (second test)) top))
                          (second (second test)))
                         (t nil))))
                 (when (and sign-var (member w '(8 16 32)))
                   (push `(if (> (sext ,w 0) (sext ,w ,sign-var)) ,a ,b) out))
                 ;; PSHUFB on SPU: (if <bit 7 of idx> 0 (lane-le 8 tbl (idx & 15))) -> shufb in 3 ops
                 (when (and spu-p (= w 8) sign-var (eql a 0)
                            (consp b) (eq (car b) 'lane-le) (eql (second b) 8) (= (length b) 4)
                            (or (equal (fourth b) `(logand ,sign-var 15))
                                (equal (fourth b) `(bit-field ,sign-var 0 4))))
                   (let ((tbl (third b))
                         (ctrl `(logand (logxor ,sign-var 15) 143)))
                     (push (shufb-form tbl tbl ctrl) out))))
               ;; Reverse sign-bit test: (= (bit-field m (1- w) 1) 0) -> (if (> (sext w 0) (sext w m)) b a)
               (when (and (member w '(8 16 32))
                          (consp test) (eq (car test) '=) (= (length test) 3) (eql (third test) 0)
                          (consp (second test)) (eq (car (second test)) 'bit-field)
                          (eql (third (second test)) (1- w)) (eql (fourth (second test)) 1))
                 (push `(if (> (sext ,w 0) (sext ,w ,(second (second test)))) ,b ,a) out))
               ;; Guarded shifts: (if (< n w) (wrap w (ash x n)) 0) or (if (> n (1- w)) 0 (wrap w (ash x n)))
               (let ((sh-n nil) (sh-body nil))
                 (cond
                   ((and (eql b 0) (consp test) (eq (car test) '<) (eql (third test) w))
                    (setq sh-n (second test) sh-body a))
                   ((and (eql a 0) (consp test) (eq (car test) '>) (eql (third test) (1- w)))
                    (setq sh-n (second test) sh-body b)))
                 (when (and sh-n (not (integerp sh-n)) (count-p sh-n)
                            (not (and (consp sh-n) (member (car sh-n) '(if bit-field wrap logand)))))
                   ;; Left shift
                   (when (and (consp sh-body) (eq (car sh-body) 'wrap) (eql (second sh-body) w)
                              (consp (third sh-body)) (eq (car (third sh-body)) 'ash)
                              (equal (third (third sh-body)) sh-n))
                     (let ((x (second (third sh-body))))
                       (when (and vmx-p (member w '(8 16 32)))
                         (push `(if (< ,sh-n ,w) (wrap ,w (ash ,x (bit-field ,sh-n 0 ,lw))) 0) out))
                       (when (and spu-p (member w '(16 32)))
                         (push `(wrap ,w (ash ,x (bit-field ,(at-most-w sh-n) 0 ,(1+ lw)))) out))))
                   ;; Logical right shift
                   (let ((rsh (if (and (consp sh-body) (eq (car sh-body) 'wrap) (eql (second sh-body) w))
                                  (third sh-body) sh-body)))
                     (when (and (consp rsh) (eq (car rsh) 'ash) (equal (neg-count (third rsh)) sh-n)
                                (fits (second rsh)))
                       (let ((x (second rsh)))
                         (when (and vmx-p (member w '(8 16 32)))
                           (push `(if (< ,sh-n ,w) (ash ,x (- (bit-field ,sh-n 0 ,lw))) 0) out))
                         (when (and spu-p (member w '(16 32)))
                           (push `(ash ,x (- (wrap ,(1+ lw) (- (wrap ,w (- 0 ,(at-most-w sh-n)))))))
                                 out)))))))
               ;; Two-table byte gather (VMX vperm -> SPU shufb with ctrl & 31)
               (when (and spu-p (= w 8) (consp test) (eq (car test) 'logbitp) (eql (second test) 4)
                          (not (and (consp (third test)) (eq (car (third test)) 'logand) (eql (third (third test)) 31))))
                 (let ((la (if (and (consp a) (eq (car a) 'wrap) (eql (second a) 8)) (third a) a))
                       (lb (if (and (consp b) (eq (car b) 'wrap) (eql (second b) 8)) (third b) b)))
                   (when (and (consp la) (eq (car la) 'lane-le) (eql (second la) 8)
                              (consp lb) (eq (car lb) 'lane-le) (eql (second lb) 8)
                              (equal (fourth la) `(- 15 (bit-field ,(third test) 0 4)))
                              (equal (fourth lb) `(- 15 (bit-field ,(third test) 0 4))))
                     (push (shufb-form (third lb) (third la) `(logand ,(third test) 31)) out))))
               ;; Float comparison with flipped operands
               (when (and vmx-p (= w 32) (eql a all-ones) (eql b 0)
                          (consp test) (eq (car test) '=) (eql (third test) 1)
                          (consp (second test)) (= (length (second test)) 4)
                          (eq (second (second test)) :f32)
                          (eq (car (second test)) 'feq))
                 (push `(if (= (feq :f32 ,(fourth (second test)) ,(third (second test))) 1) ,all-ones 0) out)))))

          ;; Single-table byte gather (lane-le 8 tbl (idx & 15)) -> VMX vperm or SPU shufb
          (lane-le
           (when (and (= w 8) (eql (second expr) 8) (= (length expr) 4))
             (let* ((tbl (third expr))
                    (idx (fourth expr))
                    (base (cond ((and (consp idx) (eq (car idx) 'logand) (= (length idx) 3) (eql (third idx) 15))
                                 (second idx))
                                ((and (consp idx) (eq (car idx) 'bit-field) (eql (third idx) 0) (eql (fourth idx) 4))
                                 (second idx))
                                (t (multiple-value-bind (lo hi) (lane-range idx w) (and lo (<= 0 lo hi 15) idx))))))
               (when base
                 (let ((k `(logxor ,base 15)))
                   (when vmx-p
                     (push `(if (logbitp 4 ,k)
                                (lane-le 8 ,tbl (- 15 (bit-field ,k 0 4)))
                                (lane-le 8 ,tbl (- 15 (bit-field ,k 0 4))))
                           out))
                   (when spu-p
                     (push (shufb-form tbl tbl `(logand ,k 15)) out))))))))
        (nreverse out))))

  (defun cell-direct-tile-shape-p (expr w target)
    "T when EXPR is already in a native Cell host tile shape (SPU rotm/rotma/shl/shufb or VMX
     vsl*/vsr*/vsra*/vperm) so cover should match the tile directly without re-expanding it via
     LANE-ALTERNATIVES."
    (and (consp expr)
         (case (car expr)
           (ash
            (and (= (length expr) 3) (consp (third expr)) (eq (car (third expr)) '-)
                 (= (length (third expr)) 2) (consp (second (third expr)))
                 (or (and (eq target :spu) (eq (car (second (third expr))) 'wrap)
                          (consp (third (second (third expr)))) (eq (car (third (second (third expr)))) '-)
                          (= (length (third (second (third expr)))) 2))
                     (and (eq target :vmx) (eq (car (second (third expr))) 'bit-field)))))
           (wrap
            (and (eql (second expr) w) (= (length expr) 3) (consp (third expr))
                 (eq (car (third expr)) 'ash) (= (length (third expr)) 3)
                 (let ((c (third (third expr))))
                   (or (and (consp c) (eq (car c) 'bit-field))
                       (and (consp c) (eq (car c) '-) (= (length c) 2) (consp (second c))
                            (or (and (eq target :spu) (eq (car (second c)) 'wrap)
                                     (consp (third (second c))) (eq (car (third (second c))) '-))
                                (and (eq target :vmx) (eq (car (second c)) 'bit-field))))))))
           (rotl
            (and (eq target :spu) (= (length expr) 4) (eql (second expr) w)
                 (consp (fourth expr)) (eq (car (fourth expr)) 'bit-field)))
           (if
            (and (= w 8) (= (length expr) 4)
                 (or (and (eq target :spu) (eql (third expr) 0)
                          (consp (second expr)) (eq (car (second expr)) '=) (eql (third (second expr)) 2)
                          (consp (second (second expr))) (eq (car (second (second expr))) 'bit-field)
                          (eql (third (second (second expr))) 6) (eql (fourth (second (second expr))) 2))
                     (and (eq target :vmx)
                          (consp (second expr)) (eq (car (second expr)) 'logbitp) (eql (second (second expr)) 4)
                          (consp (third expr))
                          (or (eq (car (third expr)) 'lane-le)
                              (and (eq (car (third expr)) 'wrap) (consp (third (third expr)))
                                   (eq (car (third (third expr))) 'lane-le)))
                          (consp (fourth expr))
                          (or (eq (car (fourth expr)) 'lane-le)
                              (and (eq (car (fourth expr)) 'wrap) (consp (third (fourth expr)))
                                   (eq (car (third (fourth expr))) 'lane-le)))))))
           (t nil))))

  (defun cell-lane-alternatives (expr kind &optional (target :spu))
    "Other spellings of EXPR as a lane of KIND for Cell TARGET (:spu or :vmx): tile.lisp's
     host-neutral LANE-ALTERNATIVES with Cell host spellings."
    (let ((w (lane-kind-width kind)))
      (when (and w (consp expr) (not (cell-direct-tile-shape-p expr w target)))
        (lane-alternatives expr w (cell-lane-host-alternatives expr w target)))))

  ;; ---- generic Cell lane cover (delegating to tile.lisp's shared VEC-LANE-COVER-BODY) ----------

  (defun cell-vec-lane-cover (expr kind leaves memo width-tiles-fn &optional (target :spu))
    "Generic 128-bit SIMD lane cover for Cell host targets (:spu or :vmx): delegates VMAP / bitwise
     lane-body covering directly to tile.lisp's shared VEC-LANE-COVER-BODY with WIDTH-TILES-FN."
    (when (and (eq kind :v128) (consp expr))
      (let ((parts (vmap-parts (if (eq (car expr) 'vmap) expr (bitwise-as-lanes expr)))))
        (when (and parts (member (first parts) *lane-widths*))
          (destructuring-bind (w0 p0 b0 a0) parts
            (declare (ignore w0))
            (when (and (every #'static-p a0)
                       (static-p (sublis (mapcar (lambda (p) (cons p 0)) p0) b0)))
              (return-from cell-vec-lane-cover (values (cell-vec-leaf-cost expr :v128) (list :leaf expr)))))
          (multiple-value-bind (gc gplan) (perm-two-cover (funcall *tile-source*) parts leaves memo)
            (multiple-value-bind (c plan) (vec-lane-cover-body parts leaves memo width-tiles-fn
                                                               #'cell-vec-leaf-cost
                                                               (lambda (e k) (cell-lane-alternatives e k target)))
              (if (and gc (or (null c) (< gc c))) (values gc gplan) (values c plan))))))))

  (defun spu-vec-lane-cover (expr kind leaves memo)
    (cell-vec-lane-cover expr kind leaves memo #'spu-vec-width-tiles :spu))

  (defun vmx-vec-lane-cover (expr kind leaves memo)
    (cell-vec-lane-cover expr kind leaves memo #'vmx-vec-width-tiles :vmx))

  ;; ---- host tables for Cell SPU and Cell PPU VMX -----------------------------------------------

  (defun cell-vec-cost (op kind)
    (declare (ignore kind))
    (if (eq op :word) 0 1))

  (when (find-package :isa.spu) (register-host-bytes :spu-vec (intern "SPU" :isa.spu)))
  (define-isel-host :spu-vec
    :tiles spu-vec-tiles
    :leaf-p cell-vec-leaf-p
    :leaf-cost cell-vec-leaf-cost
    :cost cell-vec-cost
    :bind-target cell-vec-bind-target :unify-hook insn-unify-hook-64 :word-place 96
    :operand cell-vec-operand-value
    :lane-cover spu-vec-lane-cover)

  ;; The SPU whole: its vector tiles, and scalars, which have no registers of their own: a number is the preferred word
  ;; of a register, the other words anything. A tile that works on each 32-bit lane by itself is a scalar tile as it
  ;; stands, as its result's preferred word hangs on its operands' preferred words alone
  (defun spu-word-tiles ()
    "the tiles over 32-bit lanes with no operand read whole, as tiles over numbers of 32 bits: the operation (:word op)"
    (let ((lane (lane-kind 32)))
      (loop for x in (spu-vec-width-tiles 32)
            for kinds = (getf x :okinds) for params = (getf x :params)
            when (every (lambda (k) (or (eq k lane) (and (consp k) (eq (car k) :imm)))) kinds)
              collect (list :op (list :word (getf x :op)) :rkind :i64 :params params
                            :okinds (substitute :i64 lane kinds)
                            :body (simp `(wrap 32 ,(sublis (loop for p in params for k in kinds when (eq k lane) collect (cons p `(wrap 32 ,p)))
                                                           (getf x :body))))
                            :insn (getf x :insn) :clobbers (getf x :clobbers)))))

  (defun spu-number-leaf-p (x)
    "is X a register of the guest of at most 32 bits, or a constant"
    (or (static-p x)
        ;; (a GPR by what the guest's registers hold: its slot in the state may be wider)
        (and (consp x) (eq (car x) :reg) *prove-isa* (<= (target-width *prove-isa* '(:gpr nil)) 32))
        (and (consp x) (member (car x) '(:slot :rf)) (let ((u (uwidth x))) (and u (<= u 32))))))

  (defvar *spu-word-tiles* nil "SPU-WORD-TILES's answer")
  (defun spu-word-tiles-once () (or *spu-word-tiles* (setq *spu-word-tiles* (spu-word-tiles))))
  (defun spu-tiles () (append (spu-vec-tiles) (spu-word-tiles-once)))
  (defun spu-leaf-p (x kind leaves) (if (eq kind :i64) (spu-number-leaf-p x) (cell-vec-leaf-p x kind leaves)))
  (defun spu-leaf-cost (x kind) (if (eq kind :i64) (if (static-p x) 1 0) (cell-vec-leaf-cost x kind)))
  (defun spu-bind-target (tile var kind sub)
    (if (eq kind :i64) (funcall (width-bind-target 32) tile var kind sub) (cell-vec-bind-target tile var kind sub)))
  (defun spu-number-plan (plan args)
    "PLAN, of a register whose words each compute a number, as one of that number alone: ARGS ((leaf . number) ...); nil
     when a step of it moves something between the words"
    (labels ((number (x)
               (let ((a (assoc x args :test #'equal)))
                 (cond (a (cdr a))
                       ((and (consp x) (eq (car x) 'vsplat) (eql (second x) 32)) (third x))
                       ((and (integerp x) (= x (* (ldb (byte 32 0) x) (floor (1- (ash 1 128)) (1- (ash 1 32)))))) (ldb (byte 32 0) x))
                       (t (return-from spu-number-plan nil)))))
             (walk (p kind)
               (cond ((eq (car p) :leaf) (if (and (consp kind) (eq (car kind) :imm)) p (list :leaf (number (second p)))))
                     ((eq (car p) :static) (list :static (second p) (walk (third p) kind) (walk (fourth p) kind)))
                     (t (destructuring-bind (op rkind kinds &rest children) (cdr p)
                          (declare (ignore rkind))
                          (let ((x (find (list :word op) (spu-word-tiles-once) :key (lambda (x) (getf x :op)) :test #'equal)))
                            (unless x (return-from spu-number-plan nil))
                            (list* :op (list :word op) :i64 (substitute-if :i64 #'atom kinds) (mapcar #'walk children kinds))))))))
      (walk plan :v128)))

  (defun spu-number-cover (expr leaves)
    "the plan of EXPR, a number of at most 32 bits: what each word of a register computes from the words beside it"
    (let ((args nil))
      (labels ((walk (x)
                 (cond ((or (atom x) (eq (car x) 'quote) (static-p x)) x)
                       ((spu-number-leaf-p x)
                        (car (or (find x args :key #'cddr :test #'equal)
                                 (let ((v (intern (format nil "%NUMBER-~D" (length args)) :isel))) (car (push (list* v (list :slot v) x) args))))))
                       (t (cons (car x) (mapcar #'walk (cdr x)))))))
        (let ((body (walk expr)) (u (uwidth expr)))
          (when (and args u (<= u 32))
            (let* ((outer *uwidth-leaf*)
                   (*uwidth-leaf* (lambda (x) (cond ((assoc x args) 32) ((find x args :key #'cadr :test #'equal) 128) (outer (funcall outer x))))))
              (multiple-value-bind (c plan)
                  (vec-lane-cover-body (list 32 (mapcar #'car args) body (mapcar #'cadr args)) leaves (make-hash-table :test 'equal)
                                       #'spu-vec-width-tiles #'cell-vec-leaf-cost (lambda (e k) (cell-lane-alternatives e k :spu)))
                (let ((number (and c (spu-number-plan plan (mapcar #'cdr args))))) (and number (values c number))))))))))

  (defun spu-cover (expr kind leaves memo)
    (if (eq kind :i64) (spu-number-cover expr leaves) (spu-vec-lane-cover expr kind leaves memo)))
  (when (find-package :isa.spu) (register-host-bytes :spu (intern "SPU" :isa.spu)))
  (define-isel-host :spu
    :tiles spu-tiles
    :leaf-p spu-leaf-p
    :leaf-cost spu-leaf-cost
    :cost cell-vec-cost
    :bind-target spu-bind-target
    :unify-hook insn-unify-hook-64 :word-place 96 :gpr-width 32
    :operand cell-vec-operand-value
    :lane-cover spu-cover)

  (when (find-package :isa.ppc) (register-host-bytes :vmx (intern "PPU" :isa.ppc)))
  (define-isel-host :vmx
    :tiles vmx-vec-tiles
    :leaf-p cell-vec-leaf-p
    :leaf-cost cell-vec-leaf-cost
    :cost cell-vec-cost
    :bind-target cell-vec-bind-target :word-place 96
    :operand cell-vec-operand-value
    :lane-cover vmx-vec-lane-cover)

  ;; PowerPC with VMX: the scalar host's tiles and these, an operand's or a result's kind saying whose it is. The flags
  ;; of a guest's vector unit stay in vector registers, as nothing moves between those and the scalar ones but memory
  (defun ppc-vector-kind-p (kind) (or (eq kind :v128) (and (lane-kind-width kind) t) (and (consp kind) (eq (car kind) :imm))))
  (defun nj-tile-p (tile) (getf tile :nj))
  (defun ppc-with-vectors (scalar vector)
    "the host table SCALAR with VECTOR's tiles beside its own, but those that need VSCR[NJ] at 0: no block sets it"
    (flet ((pick (key at)
             (let ((s (host-entry scalar key)) (v (host-entry vector key)))
               (lambda (&rest args) (apply (if (ppc-vector-kind-p (nth at args)) v s) args))))
           (both (key)
             (let ((s (host-entry scalar key)) (v (host-entry vector :tiles)) (kept nil))
               (lambda (&rest args) (or kept (setq kept (append (apply s args) (remove-if #'nj-tile-p (apply v args)))))))))
      (let ((cost (host-entry scalar :cost)))
        (append (list :tiles (both :tiles) :search-tiles (both :search-tiles) :leaf-p (pick :leaf-p 1) :leaf-cost (pick :leaf-cost 1)
                      :bind-target (pick :bind-target 2) :operand (pick :operand 0) :word-role :vector
                      :cost (lambda (op kind) (if (eq op :word) 0 (funcall cost op kind))))
                (list :word-place (getf vector :word-place)
                      :lane-cover (lambda (expr kind leaves memo)
                                    (cell-vec-lane-cover expr kind leaves memo (lambda (w) (remove-if #'nj-tile-p (vmx-vec-width-tiles w))) :vmx)))
                scalar))))
  (when (and (assoc :ppc *isel-hosts*) (find-package :isa.ppc))
    (setf (cdr (assoc :ppc *isel-hosts*)) (ppc-with-vectors (cdr (assoc :ppc *isel-hosts*)) (cdr (assoc :vmx *isel-hosts*)))))
)
