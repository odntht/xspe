;;;; genppc.lisp - emitters made from isel plans, at build time: PPC64 DEFPPU forms.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of gen.lisp for PPC64 (src/isel/ppc.lisp automatic DEFPPU
;;;; tiles via host.lisp, emitppc.lisp runtime). Handles base DEFPPU tiles,
;;;; derived rotate-and-mask forms (:clrlwi, :slwi, :srwi, :sldi, :srdi),
;;;; 5-bit masked variable shifts (:shift5), zero-base indexed memory (:ra0),
;;;; and CR0 comparison materialization (:cc).

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *ppc-tile-table* nil "cached hash table: tile op -> tile plist")

  (defun tile-of (op)
    "the PPC64 DEFPPU tile OP (derived from src/isa/ppc via isel:ppc-tiles)"
    (unless *ppc-tile-table*
      (let ((ht (make-hash-table :test 'equal)))
        (dolist (tl (funcall (isel::host-entry (isel::isel-host :ppc) :tiles))) ; VMX's among them
          (unless (eq (getf tl :op) :word) (setf (gethash (getf tl :op) ht) tl))) ; no instruction
        (setq *ppc-tile-table* ht)))
    (gethash op *ppc-tile-table*))

  (define-rec-gen-defaults :tied t)
  (defun copy-units (kind) (if (member kind '(:i64 :v128 :f32 :f64)) 1 0))

  (defun ppc-fp-kind-p (kind) (member kind '(:f32 :f64)))

  (defparameter *ppc-mem-insns*
    '("LBZ" "LHZ" "LHA" "LWZ" "LWA" "LD"
      "LBZX" "LHZX" "LHAX" "LWZX" "LWAX" "LDX" "LHBRX" "LWBRX" "LDBRX"
      "STB" "STH" "STW" "STD"
      "STBX" "STHX" "STWX" "STDX" "STHBRX" "STWBRX" "STDBRX"
      "LVX" "LVXL" "STVX" "STVXL"
      "LFS" "LFD" "LFSX" "LFDX" "STFS" "STFD" "STFSX" "STFDX"
      "DCBZ")
    "PPC64 memory instructions whose ra operand addresses guest memory ([membase + ra ...])")

  (defun ppc-tree-uses-mem-p (x)
    "t when IR expression X reads or writes guest memory (mem-read / mem-write)"
    (cond ((atom x) nil)
          ((member (car x) '(mem-read mem-write)) t)
          (t (some #'ppc-tree-uses-mem-p (cdr x)))))

  (defun ppc-mem-tile-p (tile insn-name)
    (or (and (symbolp insn-name) (member (symbol-name insn-name) *ppc-mem-insns* :test #'string=))
        (ppc-tree-uses-mem-p (getf tile :body))))

  (defun ppc-dest-field (insn-name)
    "the destination register field keyword (:vd, :frt, :rt or :ra) of PPU instruction INSN-NAME"
    (let* ((i (ppc-enc-insn insn-name))
           (fnames (mapcar (lambda (f) (symbol-name (first f))) (insn-fields i))))
      (cond ((member "VD" fnames :test #'string=) :vd)
            ((member "FRT" fnames :test #'string=) :frt)
            ((member "RT" fnames :test #'string=) :rt)
            ((member "RA" fnames :test #'string=) :ra)
            (t (error "genppc: ~S has no destination field (~S)" insn-name fnames)))))

  (defun ppc-tied-index (tile)
    "0-based operand index when TILE's destination GPR field also appears in :params (e.g. rlwimi, rldimi), else nil"
    (let* ((op (getf tile :op))
           (insn-name (or (getf tile :insn) op))
           (params (getf tile :params)))
      (when (and (symbolp op) (not (eq (getf tile :rkind) :effect)))
        (position (ppc-dest-field insn-name) params :key #'rec-field-key))))

  (defun result-in-operand-p (plan)
    "does PLAN's form write its result over one of its read operands (rlwimi, rldimi)?"
    (and (eq (car plan) :op) (let ((tl (tile-of (second plan)))) (and tl (ppc-tied-index tl) t))))

  (defun tied-operand (plan)
    "operand index written over by PLAN's form (rlwimi, rldimi), else nil"
    (and (eq (car plan) :op) (let ((tl (tile-of (second plan)))) (and tl (ppc-tied-index tl)))))

  (defun ppc-emit-insn-form (tile rd vals &optional tied-copied-p)
    "build the runtime form(s) emitting PPC64 tile TILE into RD (nil for a store/effect) with operand VALS"
    (let* ((op (getf tile :op))
           (insn-name (or (getf tile :insn) op))
           (params (getf tile :params))
           (fixed (getf tile :fixed)))
      (cond
        ;; immediate shift tiles derived from rlwinm / rldicr / rldicl
        ((equal op '(:slwi))
         (let ((sh (second vals)))
           `(rec-ppc (ppcw rlwinm :rs ,(first vals) :ra ,rd
                           :sh (ldb (byte 5 0) ,sh) :mb 0 :me (- 31 (ldb (byte 5 0) ,sh))))))
        ((equal op '(:srwi))
         (let ((sh (second vals)))
           `(rec-ppc (ppcw rlwinm :rs ,(first vals) :ra ,rd
                           :sh (logand (- 32 (ldb (byte 5 0) ,sh)) 31) :mb (ldb (byte 5 0) ,sh) :me 31))))
        ((equal op '(:sldi))
         `(rec-ppc-sldi ,rd ,(first vals) (ldb (byte 6 0) ,(second vals))))
        ((equal op '(:srdi))
         `(rec-ppc-srdi ,rd ,(first vals) (ldb (byte 6 0) ,(second vals))))
        ;; 5-bit masked variable shifts: clrlwi ip0, rb, 27 + shift
        ((and (consp op) (eq (car op) :shift5))
         `(progn
            (rec-ppc (ppcw rlwinm :rs ,(second vals) :ra +ppc-ip0+ :sh 0 :mb 27 :me 31))
            (rec-ppc (ppcw ,insn-name :rs ,(first vals) :ra ,rd :rb +ppc-ip0+))))
        ;; CR0 comparison tiles: cmp/cmpl/cmpi/cmpli + mfcr + rlwinm [+ xori 1]
        ((and (consp op) (eq (car op) :cc))
         (let ((fields nil))
           (dolist (fv fixed)
             (setq fields (append fields (list (rec-field-key (car fv)) (cdr fv)))))
           (loop for p in params for v in vals
                 do (setq fields (append fields (list (rec-field-key p) v))))
           `(progn
              (rec-ppc (ppcw ,insn-name ,@fields))
              (rec-ppc (ppcw mfocrf :rt ,rd :one 0 :fxm 0))
              (rec-ppc (ppcw rlwinm :rs ,rd :ra ,rd :sh ,(1+ (getf tile :cr-bit)) :mb 31 :me 31))
              ,@(when (getf tile :invert)
                  `((rec-ppc (ppcw xori :rs ,rd :ra ,rd :ui 1)))))))
        ;; base DEFPPU, :clrlwi, and :ra0 memory tiles
        (t
         (let* ((mem-p (ppc-mem-tile-p tile insn-name))
                (dest-f (and rd (ppc-dest-field insn-name)))
                (pre nil)
                (fields nil))
           (when rd (setq fields (list dest-f rd)))
           (dolist (fv fixed)
             (let ((fname (symbol-name (car fv))) (val (cdr fv)))
               (if (and mem-p (string= fname "RA") (eql val 0))
                   (setq fields (append fields (list :ra '(rec-reg :membase))))
                   (setq fields (append fields (list (rec-field-key (car fv)) val))))))
           (loop for p in params for v in vals
                 for pk = (rec-field-key p)
                 do (cond
                      ;; Tied destination operand (rlwimi / rldimi :ra): copy into rd unless rec-dest already did,
                      ;; and emit the destination field only once so ppcw never ORs two register numbers together.
                      ((and rd (eq pk dest-f))
                       (unless tied-copied-p
                         (push `(when (/= ,rd ,v) (rec-mov ,rd ,v)) pre)))
                      ((and mem-p (eq pk :ra))
                       (push `(rec-ppc (ppcw add :rt +ppc-ip0+ :ra (rec-reg :membase) :rb ,v)) pre)
                       (setq fields (append fields (list :ra '+ppc-ip0+))))
                      (t
                       (setq fields (append fields (list pk v))))))
           (if pre
               `(progn ,@(nreverse pre) (rec-ppc (ppcw ,insn-name ,@fields)))
               `(rec-ppc (ppcw ,insn-name ,@fields))))))))

  (defun gen-ppc-op (p kind want new-var emit operands node const-slot)
    "PPC64 :op emitter callback for GEN-PLAN-CORE: scalar GPR, VMX :v128, :word extract, and scalar FPR :f32/:f64"
    (let* ((op (second p))
           (rkind (third p))
           (okinds (fourth p)))
      (labels ((free-all (args gkeep vkeep fkeep)
                 (loop for a in args for k in okinds
                       do (cond ((eq k :i64) (funcall emit `(rec-temp-free ,a ,gkeep)))
                                ((eq k :v128) (funcall emit `(rec-vtemp-free ,a ,vkeep)))
                                ((ppc-fp-kind-p k) (funcall emit `(rec-ftemp-free ,a ,fkeep)))))))
        (cond
          ;; :word tile: extract VMX word 0 (bits 96..127) to a GPR
          ((eq op :word)
           (let ((args (funcall operands p)) (r (funcall new-var 'u8)))
             (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
             (funcall emit `(rec-v2g-word0 ,r ,(first args)))
             (free-all args r 255 255)
             r))
          ;; VMX (:v128) and scalar FP (:f32/:f64) forms (plus ops whose operands are :v128 or :f32/:f64)
          ((or (eq rkind :v128) (ppc-fp-kind-p rkind)
               (some (lambda (k) (or (eq k :v128) (ppc-fp-kind-p k))) okinds))
           (let* ((tile (or (tile-of op) (error "genppc: unknown tile ~S" op)))
                  (args (funcall operands p))
                  (is-vec (eq rkind :v128))
                  (is-fp (ppc-fp-kind-p rkind))
                  (tied-i (ppc-tied-index tile))
                  (same-regs (loop for a in args for k in okinds
                                   when (cond (is-vec (eq k :v128))
                                              (is-fp (ppc-fp-kind-p k))
                                              (t (eq k :i64)))
                                     collect a))
                  (r (unless (eq rkind :effect) (funcall new-var 'u8))))
             (when r
               (funcall emit `(setq ,r ,(cond (is-vec
                                               `(rec-vdest ,want ,(if tied-i (nth tied-i args) 255)
                                                           ,(or (first same-regs) 255)
                                                           ,(or (second same-regs) 255)))
                                              (is-fp
                                               `(rec-fdest ,want ,(if tied-i (nth tied-i args) 255)
                                                           ,(or (first same-regs) 255)
                                                           ,(or (second same-regs) 255)))
                                              (t
                                               `(rec-dest ,want ,(if tied-i (nth tied-i args) 255)
                                                          ,(or (first same-regs) 255)
                                                          ,(or (second same-regs) 255)))))))
             (funcall emit (ppc-emit-insn-form tile r args (and tied-i t)))
             (free-all args (if (and r (not is-vec) (not is-fp)) r 255)
                       (if is-vec r 255) (if is-fp r 255))
             r))
          ;; scalar GPR / memory / :cc forms (existing shared path)
          (t
           (rec-gen-scalar-op 'rec-ppc-mem 'rec-ppc-space #'ppc-emit-insn-form #'ppc-tied-index
                              p kind want new-var emit operands node const-slot))))))

  (defun gen-ppc-post-root (root kind want new-var emit)
    "gen.lisp commits :f32/:f64 roots via scalar rec-state-out (which expects a GPR):
     move the final scalar FP FPR result to a GPR via rec-f2g and free the FPR temp."
    (if (and root (ppc-fp-kind-p kind))
        (let ((g (funcall new-var 'u8)))
          (funcall emit `(setq ,g (rec-dest ,want 255 255 255)))
          (funcall emit `(rec-f2g ,(if (eq kind :f32) 32 64) ,g ,root))
          (funcall emit `(rec-ftemp-free ,root 255))
          g)
        root))

  (defun gen-plan (plan kind want &optional share path)
    "-> (values forms result-var vars) emitting PLAN on PPC64"
    (gen-plan-core plan kind want share path #'gen-ppc-op
                   :share-kinds '(:i64 :v128) :post-root #'gen-ppc-post-root)))
