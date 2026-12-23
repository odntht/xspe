;;;; gpuxl.lisp - what the generated run-time translators of the GPU hosts share: plans as step tables, guards, emitters.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest whose invocation is one lane (SM53) is translated at run time by
;;;; code that a host's macro generates from the ISA's description and the
;;;; host's table: DEFINE-SPV-TRANSLATOR (spvxl.lisp) onto SPIR-V,
;;;; DEFINE-RDNA-TRANSLATOR (rdnaxl.lisp) onto RDNA dwords for ROCm. What
;;;; does not depend on the host is here, once, for both:
;;;;
;;;;   GPUXL-DAG            a variant's plans as one graph of steps (a value two writes read is one step)
;;;;   GPUXL-STATIC-TESTS,  the tests of its static choices and a step's value where the fields decide it
;;;;   GPUXL-STATIC-VALUE
;;;;   GPUXL-ROW, -OP-INDEX the graph as rows of the translator's step table and its distinct operations,
;;;;                        so the generated code holds only the static tests and the leaves
;;;;   GPUXL-BLOCK          the forms that write a block's live steps, then its body
;;;;   GPUXL-GUARD-PLAN,    the plan of the ISA's guard and the two functions made of it
;;;;   GPUXL-GUARD-FORMS
;;;;   GPUXL-VARIANT-BODY,  one instruction's emitter: the first variant whose field tests hold writes its
;;;;   GPUXL-INSN-EMITTER   plans, every write's value before any is stored
;;;;   GPUXL-FAIL-FORM,     the functions that refuse a translation with its first reason and walk a
;;;;   GPUXL-RUN-FORMS      block's rows (liveness from the roots, then the live operations in order)
;;;;   GPUXL-ARRAY-TILES,   a tile for each declared array, (:array A): a word of A at an index read at
;;;;   GPUXL-ARRAY-HOST     run time, and a host table with them and the index's identities
;;;;
;;;; and the reasons a translation is refused (+GPUXL-WHY-...+: one numbering
;;;; for every host; a host gives the ones it can).
;;;;
;;;; The host's part. Its macro binds *GPUXL-EMITTER*, a list of
;;;;   :leaf-form (lambda (name x kind arrays))  the form writing leaf X of KIND -> its id (0: refused)
;;;;   :bind (lambda (name))                     bindings each emitter starts with (SPIR-V: SH, the builder)
;;;;   :declare, :bound                          their type declarations and their names
;;;;   :begin (lambda (name))                    forms a block starts with, after its steps are cleared
;;;; and defines the functions the generated forms call, named from the
;;;; translator's NAME: NAME-GPR-STORE, NAME-SLOT-STORE, NAME-OUT-STORE (a
;;;; write's store: x, the register or slot, the value's id), NAME-STEP-OP
;;;; (x, an operation's number, its six argument ids -> its id), and the
;;;; slots NAME-WHY, -FAIL-PC, -FAIL-OP, -PC, -OP, -IDS, -LIVE, -TV of its
;;;; state NAME-XL. An id is a u32 the host chooses the meaning of (a SPIR-V
;;;; result id; an RDNA operand); 0 is "none" for every host.

(in-package :isel)

(defconstant +gpuxl-why-encoding+ 1)
(defconstant +gpuxl-why-plan+ 2)
(defconstant +gpuxl-why-flow+ 3)
(defconstant +gpuxl-why-end+ 4)
(defconstant +gpuxl-why-memory+ 5)
(defconstant +gpuxl-why-range+ 6)
(defconstant +gpuxl-why-open+ 7)
(defconstant +gpuxl-why-file+ 8)
(defconstant +gpuxl-why-float+ 9)
(defconstant +gpuxl-why-interface+ 10)
(defconstant +gpuxl-why-texture+ 11)
(defconstant +gpuxl-why-trap+ 12)
(defconstant +gpuxl-why-crs+ 13)
(defconstant +gpuxl-why-brx+ 14)
(defconstant +gpuxl-why-room+ 15)
;; a guard with no plan on this host (RDNA; SPIR-V says +gpuxl-why-plan+)
(defconstant +gpuxl-why-guard+ 16)
;; a control stack the walk cannot keep as a value (two paths reach an instruction with two stacks, or a push
;; under a condition read at run time) on a host that keeps none at run time (RDNA; SPIR-V's fallback keeps it)
(defconstant +gpuxl-why-dynamic+ 17)
;; an instruction the translator was not made with (outside :names)
(defconstant +gpuxl-why-unlisted+ 18)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(gpuxl-guard-plan gpuxl-dag gpuxl-array-tiles gpuxl-array-host))

  (defvar *gpuxl-emitter* nil "the host's part of the translator being made (header)")
  (defun gpuxl-hook (key)
    (let ((tail (member key *gpuxl-emitter*)))
      (unless tail (error "a GPU translator's host gives no ~S (*GPUXL-EMITTER*)" key))
      (second tail)))
  (defun gpuxl-bindings (name) (funcall (gpuxl-hook :bind) name))

  (defun gpuxl-sym (name suffix)
    (intern (format nil "~A-~A" (symbol-name name) suffix) :isel))

  (defun gpuxl-unquote (form)
    "FORM with each quoted integer as the integer (the front's (eql f '3))"
    (cond ((atom form) form)
          ((and (eq (car form) 'quote) (integerp (second form))) (second form))
          (t (mapcar #'gpuxl-unquote form))))

  ;; ---- a variant's plans as one graph of steps -----------------------------------

  (defun gpuxl-dag (roots)
    "ROOTS ((plan . kind) ...) as one graph: -> the steps in the order they
     are computed, each (var kind :leaf x), (var kind :static test a b) or
     (var kind :op name arg...), A and B a var or :none, and the root vars
     (:none for no plan). An equal subplan of an equal kind is one step"
    (let ((table (make-hash-table :test 'equal)) (steps nil) (n 0))
      (labels ((node (p kind)
                 (if (null p)
                     :none
                     (let ((key (cons kind p)))
                       (or (gethash key table)
                           (let ((step (ecase (car p)
                                         (:leaf (list :leaf (second p)))
                                         (:static (list :static (gpuxl-unquote (second p))
                                                        (node (third p) kind) (node (fourth p) kind)))
                                         (:op (list* :op (second p)
                                                     (mapcar #'node (cddddr p) (fourth p))))))
                                 (v (intern (format nil "%~D" (incf n)) :isel)))
                             ;; an operation's result has its own kind
                             (push (list* v (if (eq (car p) :op) (third p) kind) step) steps)
                             (setf (gethash key table) v)))))))
        (let ((rs (mapcar (lambda (r) (node (car r) (cdr r))) roots)))
          (values (reverse steps) rs)))))

  (defun gpuxl-static-tests (steps)
    "the distinct tests of STEPS' static choices"
    (let ((out nil))
      (dolist (s steps (reverse out))
        (when (eq (third s) :static) (pushnew (fourth s) out :test #'equal)))))

  (defun gpuxl-static-value (steps v)
    "a form: the value of step V when the fields decide it (a constant on
     the chosen path), -1 when it is read at run time, -2 when the path has
     no plan"
    (if (eq v :none)
        -2
        (let ((s (assoc v steps)))
          (destructuring-bind (kind what &rest rest) (cdr s)
            (declare (ignore kind))
            (case what
              ;; a constant or a field's form is known; a register, a slot or an array word is read at run time
              (:leaf (let ((x (gpuxl-unquote (first rest))))
                       (cond ((integerp x) (ldb (byte 32 0) x))
                             ((or (and (consp x) (keywordp (car x))) (gpuxl-array-word-p x)) -1)
                             (t `(ldb (byte 32 0) ,x)))))
              (:static `(if ,(first rest) ,(gpuxl-static-value steps (second rest))
                            ,(gpuxl-static-value steps (third rest))))
              (t -1))))))

  (defvar *gpuxl-slots* nil "the slots of the translator being made: ((slot . width) ...)")
  (defvar *gpuxl-lane* nil "the read-only :role :lane slot of the translator being made, or nil")
  (defvar *gpuxl-ufiles* nil "the uniform multi-register files of the translator being made: ((name count zero base) ...)")
  (defvar *gpuxl-arrays* nil "the arrays it declares (:ARRAYS)")
  (defvar *gpuxl-io* nil "its interface files (:IO): (:in FILE :out FILE)")

  (defun gpuxl-collect-ufiles (isa io)
    "Uniform multi-register files of ISA outside GPR and IO: ((name count zero base) ...)."
    (let ((base 0) (io-names (list (getf io :in) (getf io :out) (getf io :handles))))
      (loop for f in (core::find-regs isa nil)
            when (and (core::rf-count f) (core::rf-uniform f)
                      (not (eq (core::rf-role f) :gpr))
                      (not (member (core::rf-name f) io-names :test #'core::same-name-p)))
              collect (prog1 (list (guest-slot-sym (core::rf-name f)) (core::rf-count f) (core::rf-zero f) base)
                        (incf base (core::rf-count f))))))

  (defun gpuxl-harness-slot-form (name hregs huf gcount gzero uf-zeros)
    "Static-Lisp form reading the harness variable/alloca for slot K (0..127), expanding UF-ZEROS at compile time."
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      `(cond ((< k ,hregs) (if (and ,(if gzero `(/= k ,gzero) t) (< k ,gcount)) (aref (,(s "GPR") x) k) 0))
             ,@(when (> huf 0)
                 `(((and (>= k ,hregs) (< k ,(+ hregs huf)))
                    (let ((u (- k ,hregs)))
                      ,(if uf-zeros
                           `(if (or ,@(mapcar (lambda (z) `(= u ,z)) uf-zeros)) 0 (aref (,(s "UFS") x) u))
                           `(aref (,(s "UFS") x) u))))))
             (t (aref (,(s "SLOTS") x) (- k ,(+ hregs huf)))))))

  (defun gpuxl-arr-slot (slot type n &optional (init 0))
    "Defstruct slot for a fixed-size typed simple-array of N elements (TYPE :u8/:u16/:u32/:u64/:s8/:s32 or element-type)."
    (let ((et (case type
                (:u8 '(unsigned-byte 8)) (:u16 '(unsigned-byte 16)) (:u32 '(unsigned-byte 32))
                (:u64 '(unsigned-byte 64)) (:s8 '(signed-byte 8)) (:s32 '(signed-byte 32))
                (otherwise type))))
      `(,slot (make-array ,n :element-type ',et :initial-element ,init) :type (simple-array ,et (,n)))))

  (defun gpuxl-core-slots (code-words width nmax tmax)
    "Common translator state slots shared by all GPU backends (SPIR-V, DXIL, RDNA)."
    `((count 0 :type u32)
      ,(gpuxl-arr-slot 'code `(unsigned-byte ,width) code-words)
      (why 0 :type u8) (fail-pc 0 :type u32) (fail-op -1 :type s32)
      (pc 0 :type u32) (op -1 :type s32)
      ,(gpuxl-arr-slot 'ids :u32 nmax) ,(gpuxl-arr-slot 'live :u8 nmax) ,(gpuxl-arr-slot 'tv :u8 tmax)))

  (defun gpuxl-stage-slots (gcount uf-count nslots in-count out-count &key (unit-count 20))
    "Shared shader-stage, register-file, multi-part, and texture-unit slots for SPIR-V and DXIL translators."
    `((env 0 :type u8) (relaxed 0 :type u32) (floats 0 :type u1)
      ,(gpuxl-arr-slot 'gpr :u32 gcount) ,(gpuxl-arr-slot 'ufs :u32 (max uf-count 1))
      ,(gpuxl-arr-slot 'slots :u32 (max nslots 1)) ,(gpuxl-arr-slot 'banks :u32 64) (bank-mask 0 :type u64)
      (stage 0 :type u8) (iface (make-shade-iface) :type shade-iface)
      ,(gpuxl-arr-slot 'in-map :u16 (max in-count 1)) ,(gpuxl-arr-slot 'in-scale :u16 (max in-count 1))
      ,(gpuxl-arr-slot 'out-word :u16 128) ,(gpuxl-arr-slot 'out-reg :u16 128)
      ,(gpuxl-arr-slot 'outs :u32 (max out-count 1))
      (parts 1 :type u8) ,(gpuxl-arr-slot 'part-entry :u32 4)
      ,(gpuxl-arr-slot 'part-end :u32 4) ,(gpuxl-arr-slot 'part-last :u32 4)
      (unit-base 0 :type u8) (unit-count ,unit-count :type u8) (tex-used 0 :type u32) (tex-id 0 :type u32)
      ,(gpuxl-arr-slot 'tex-word :u32 20 #xFFFFFFFF) ,(gpuxl-arr-slot 'tex-bindless :u64 20)))

  (defun gpuxl-table-def-forms (tab vals)
    "Declaim + defparameter forms for a constant u32 step/extra table TAB."
    `((declaim (type (simple-array (unsigned-byte 32) (,(length vals))) ,tab))
      (defparameter ,tab
        (let ((a (make-array ,(length vals) :element-type '(unsigned-byte 32))) (i 0))
          (declare (type u32 i))
          (dolist (v ',vals a) (setf (aref a i) v) (incf i))))))

  (defun gpuxl-common-leaf-form (name x kind arrays &key allow-array-handle (end-why +gpuxl-why-end+) (io-p t))
    "Shared leaf emission forms for :handle, :reg, :slot, :rf (:in/ufile/:out), and array-word leaves; nil otherwise."
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      (cond ((eq kind :handle)
             (cond ((or (and (consp x) (eq (car x) :rf) (gpuxl-io-file-p (second x) :handles))
                        (and allow-array-handle (gpuxl-array-word-p x)))
                    `(,(s "HANDLE-UNIT") x (wrap 32 ,(third x))))
                   ((and (consp x) (eq (car x) :reg))
                    `(,(s "HANDLE-REG-UNIT") x (wrap 32 ,(second x))))
                   (t `(,(s "FAIL") x ,+gpuxl-why-texture+))))
            ((and (consp x) (eq (car x) :reg)) `(,(s "GPR-LOAD") x (wrap 32 ,(second x))))
            ((and (consp x) (eq (car x) :slot) (not (gpuxl-slot-p (second x))))
             `(,(s "FAIL") x ,(if (string= (symbol-name (second x)) "NPC") +gpuxl-why-flow+ end-why)))
            ((and (consp x) (eq (car x) :slot)) `(,(s "SLOT-LOAD") x ,(gpuxl-slot-index name (second x))))
            ((and io-p (consp x) (eq (car x) :rf) (cddr x) (gpuxl-io-file-p (second x) :in)
                  (not (mentions-p (third x) '(:reg :rf :slot))))
             `(,(s "IN-LOAD") x (wrap 32 ,(third x))))
            ((and io-p (consp x) (eq (car x) :rf) (cddr x) (gpuxl-ufile-entry (second x))
                  (not (mentions-p (third x) '(:reg :rf :slot))))
             `(,(s "UF-LOAD") x ,(gpuxl-ufile-index (second x)) (wrap 32 ,(third x))))
            ((and io-p (consp x) (eq (car x) :rf) (cddr x) (gpuxl-io-file-p (second x) :out)
                  (not (mentions-p (third x) '(:reg :rf :slot))))
             `(,(s "OUT-LOAD") x (wrap 32 ,(third x))))
            ((and (consp x) (eq (car x) :rf)) `(,(s "FAIL") x ,+gpuxl-why-file+))
            ((gpuxl-array-word-p x)
             (let ((k (position (second x) arrays :key #'car)))
               (unless k (error "GPU translator ~S: undeclared array ~S" name (second x)))
               `(,(s "ARRAY-LOAD") x ,k (wrap 32 ,(third x)))))
            (t nil))))

  (defun gpuxl-multi-host-emitters (name isa entries all-tilings flow end arrays width float-fn relaxed-fn &key log-missing)
    "Build per-instruction multi-host emitter defuns and dispatch cases -> (values fns cases)."
    (let ((fns nil) (cases nil))
      (dolist (x (remove-if (lambda (x) (member (insn-index (find-insn isa (car x))) flow)) (first all-tilings)))
        (let* ((insn (find-insn isa (car x)))
               (pkg (symbol-package (insn-name insn)))
               (why (if (funcall float-fn (insn-body insn) pkg) +gpuxl-why-float+ +gpuxl-why-plan+))
               (made nil) (arms nil))
          (loop for e in entries for tl in all-tilings for k from 0
                do (let* ((variants (cdr (assoc (car x) tl)))
                          (relaxed (and (eq (fourth e) :any-nan) (funcall relaxed-fn (insn-body insn) pkg e)))
                          (old (assoc variants made :test #'equal))
                          (fn (cond ((null variants)
                                     (when log-missing (format t "~&plan: no variants for ~A under host ~S~%" (car x) (first e)))
                                     nil)
                                    (old (cdr old))
                                    (t (let ((f (gpuxl-sym name (format nil "I~D-~D" (insn-index insn) k))))
                                         (push (gpuxl-insn-emitter name f insn variants end 'npc arrays why width) fns)
                                         (push (cons variants f) made)
                                         f)))))
                     (push `(,k ,(cond ((null fn) `(,(gpuxl-sym name "FAIL") x ,why))
                                       (relaxed `(progn (setf (,(gpuxl-sym name "RELAXED") x)
                                                              (+ (,(gpuxl-sym name "RELAXED") x) 1))
                                                        (,fn x word pc)))
                                       (t `(,fn x word pc))))
                           arms)))
          (push `(,(insn-index insn) (case (,(gpuxl-sym name "ENV") x)
                                       ,@(reverse arms)
                                       (otherwise (,(gpuxl-sym name "FAIL") x ,why))))
                cases)))
      (values fns cases)))

  (defun gpuxl-dispatch-form (name width cases)
    "Build NAME-DISPATCH over per-opcode CASES."
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      `(defun ,(s "DISPATCH") (x index word pc)
         (declare (type ,(s "XL") x) (type s32 index) (type (unsigned-byte ,width) word) (type u64 pc))
         (case index ,@(reverse cases) (otherwise (,(s "FAIL") x ,+gpuxl-why-unlisted+) 0)))))

  (defun gpuxl-handle-unit-forms (name track-handle &key (tag-bit 0))
    "Build NAME-HANDLE-SLOT, NAME-HANDLE-UNIT, and NAME-HANDLE-REG-UNIT for texture unit allocation."
    (flet ((s (suffix) (gpuxl-sym name suffix))
           (ret (expr) (if (= tag-bit 0) expr `(logior ,expr ,tag-bit))))
      `((defun ,(s "HANDLE-SLOT") (x word tag)
          (declare (type ,(s "XL") x) (type u32 word) (type u64 tag))
          (let ((n (min (,(s "UNIT-COUNT") x) 20)))
            (dotimes (k n)
              (let ((tw (aref (,(s "TEX-WORD") x) k)))
                (declare (type u32 tw))
                (when (and (= tw word) (= (aref (,(s "TEX-BINDLESS") x) k) tag))
                  (return-from ,(s "HANDLE-SLOT") ,(ret `(+ (,(s "UNIT-BASE") x) k 1))))
                (when (= tw #xFFFFFFFF)
                  (setf (aref (,(s "TEX-WORD") x) k) word (aref (,(s "TEX-BINDLESS") x) k) tag)
                  (return-from ,(s "HANDLE-SLOT") ,(ret `(+ (,(s "UNIT-BASE") x) k 1))))))
            (,(s "FAIL") x ,+gpuxl-why-texture+)))
        (defun ,(s "HANDLE-UNIT") (x i)
          (declare (type ,(s "XL") x) (type u32 i))
          (,(s "HANDLE-SLOT") x i 0))
        (defun ,(s "HANDLE-REG-UNIT") (x r)
          (declare (type ,(s "XL") x) (type u32 r) (ignorable r))
          ,(if track-handle
               `(let ((tag (,track-handle (,(s "CODE") x) (,(s "I-BLOCK") x) (,(s "B-START") x)
                                          (,(s "B-END") x) (,(s "I-TERM") x) (,(s "I-A") x)
                                          (,(s "EXITB") x) (,(s "PC") x) r)))
                  (declare (type (unsigned-byte 64) tag))
                  (if (= tag 0) (,(s "FAIL") x ,+gpuxl-why-texture+) (,(s "HANDLE-SLOT") x #xFFFFFFFE tag)))
               `(,(s "FAIL") x ,+gpuxl-why-texture+))))))

  (defun gpuxl-translate-entry-forms (name nentries)
    "Build NAME-TRANSLATE and multi-host retry loop NAME-TRANSLATE-PARTS."
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      `((defun ,(s "TRANSLATE") (x n entry harness)
          (declare (type ,(s "XL") x) (type u32 n entry) (type u1 harness))
          (setf (,(s "PARTS") x) 1 (aref (,(s "PART-ENTRY") x) 0) entry (aref (,(s "PART-END") x) 0) n)
          (,(s "TRANSLATE-PARTS") x harness))
        (defun ,(s "TRANSLATE-PARTS") (x harness)
          (declare (type ,(s "XL") x) (type u1 harness))
          (let ((k 0) (count 0))
            (declare (type u8 k) (type u32 count))
            (loop
              (setf (,(s "ENV") x) k)
              (setq count (,(s "TRANSLATE-ENV") x harness))
              (when (or (/= count 0) (>= (+ k 1) ,nentries)
                        (not (or (= (,(s "WHY") x) ,+gpuxl-why-plan+) (= (,(s "WHY") x) ,+gpuxl-why-float+))))
                (return count))
              (setq k (+ k 1))))))))

  (defun gpuxl-ufile-entry (f)
    (find (symbol-name f) *gpuxl-ufiles* :key (lambda (x) (symbol-name (first x))) :test #'string=))

  (defun gpuxl-ufile-index (f)
    (position (symbol-name f) *gpuxl-ufiles* :key (lambda (x) (symbol-name (first x))) :test #'string=))

  (defun gpuxl-io-file-p (f dir)
    "is F (a file's name, any package) the interface file of direction DIR (:in, :out)?"
    (let ((io (getf *gpuxl-io* dir)))
      (and io (string= (symbol-name f) (symbol-name io)))))

  (defun gpuxl-array-word-p (x)
    "is leaf X a word of a declared array? (The cover's GPU-SCALAR-ARRAY-WORD-P
     also asks that its index is static, which the plan already says)"
    (and (consp x) (eq (car x) 'aref) (= (length x) 3) (member (second x) *gpuxl-arrays* :key #'car) t))

  ;; ---- a word of a declared array at an index read at run time --------------------
  ;; A guest's array of words (SM53's constant banks) is a leaf where its index
  ;; is static (GPU-SCALAR-ARRAY-WORD-P). Where the index is read at run time
  ;; (LDC from a register), each declared array has one tile, (:array A): its
  ;; operand is the index, its body the guest's own form (aref A i), so a plan
  ;; that takes it is proved as any other (prove.lisp reads (aref A i) at an
  ;; unknown i as a word of A's space). The cover writes the index with the
  ;; integer tiles (SM53's 14-bit wrap of the word stays in the plan); where
  ;; the word lives is the host's translator's (spvxl.lisp, NAME-ARRAY-AT).

  (defun gpuxl-array-tiles (arrays)
    "one tile for each declared array of ARRAYS ((A key value ...) ...): (:array A), word I of A"
    (mapcar (lambda (a)
              (list :op (list :array (car a)) :rkind :u32 :params '(i) :okinds '(:u32) :lanes 1
                    :body `(aref ,(car a) i)))
            arrays))

  (defun gpuxl-array-host (host arrays cost)
    "HOST (a table) with the tiles of ARRAYS (GPUXL-ARRAY-TILES); COST (a function of an array's
     declaration -> the host's cost of a read) is the cost of each, the host's own cost the others'.
     The index's forms the integer tiles cover (GPU-SCALAR-INDEX-ALTERNATIVES: a wrap as a mask, a
     shift down by a constant, a sum or a product of at most 32 bits) are added to HOST's alternatives"
    (let* ((tiles (append (funcall (host-entry host :tiles)) (gpuxl-array-tiles arrays)))
           (old (host-entry host :cost nil))
           (alts (host-entry host :alternatives 'vocabulary-alternatives)))
      (list* :tiles (lambda () tiles)
             :cost (lambda (op kind)
                     (if (and (consp op) (eq (car op) :array))
                         (funcall cost (assoc (second op) arrays))
                         (if old (funcall old op kind) 1)))
             :alternatives (lambda (expr kind)
                             (append (funcall alts expr kind) (gpu-scalar-index-alternatives expr kind)))
             host)))

  (defun gpuxl-slot-p (s)
    (find (symbol-name s) *gpuxl-slots* :key (lambda (x) (symbol-name (car x))) :test #'string=))

  (defun gpuxl-slot-index (name s)
    (or (position (symbol-name s) *gpuxl-slots* :key (lambda (x) (symbol-name (car x))) :test #'string=)
        (error "a GPU translator ~S: no slot ~S" name s)))

  (defvar *gpuxl-rows* nil "the step table's rows so far, last first: (what a b c d) each")
  (defvar *gpuxl-ops* nil "the distinct operations of the steps, last first: (op kind nargs) each")
  (defvar *gpuxl-max-steps* 1 "the most steps of one block")
  (defvar *gpuxl-max-tests* 1 "the most static tests of one block")

  (defconstant +gpuxl-none+ #xFFFFFFFF "a row's absent argument")
  (defvar *gpuxl-max-args* 6 "maximum operand slots supported by gpuxl-row")
  (defvar *gpuxl-extra* nil "overflow operand slots (reversed) for steps with > 6 arguments")

  (defun gpuxl-op-index (op kind nargs)
    "the number of operation OP (of KIND, NARGS arguments) in NAME-STEP-OP"
    (let ((key (list op kind nargs)))
      (or (position key (reverse *gpuxl-ops*) :test #'equal)
          (progn (push key *gpuxl-ops*) (1- (length *gpuxl-ops*))))))

  (defun gpuxl-row (step tests index)
    "STEP's row of the step table: (what a b c d e f), WHAT 0 a leaf, 1 + 256 t
     a static choice on test T (A when it holds, else B), 2 + 256 k
     operation K on A .. F (<= 6 args), 3 + 256 k operation K with > 6 args
     (first 5 in A .. E, rest in *GPUXL-EXTRA* at offset F)"
    (destructuring-bind (v kind what &rest rest) step
      (declare (ignore v))
      (let ((width *gpuxl-max-args*))
        (flet ((arg (a) (if (eq a :none) +gpuxl-none+ (funcall index a))))
          (ecase what
            (:leaf (list* 0 (make-list 6 :initial-element +gpuxl-none+)))
            (:static (list* (+ 1 (* 256 (position (first rest) tests :test #'equal)))
                            (arg (second rest)) (arg (third rest)) (make-list 4 :initial-element +gpuxl-none+)))
            (:op (let ((args (cdr rest)))
                   (when (> (length args) width)
                     (error "a GPU translator: the operation ~S has ~D arguments, the table holds ~D"
                            (first rest) (length args) width))
                   (if (<= (length args) 6)
                       (cons (+ 2 (* 256 (gpuxl-op-index (first rest) kind (length args))))
                             (loop for k below 6 collect (if (< k (length args)) (arg (nth k args)) +gpuxl-none+)))
                       (let ((off (length *gpuxl-extra*)))
                         (loop for k from 5 below width
                               do (push (if (< k (length args)) (arg (nth k args)) +gpuxl-none+) *gpuxl-extra*))
                         (list (+ 3 (* 256 (gpuxl-op-index (first rest) kind (length args))))
                               (arg (nth 0 args)) (arg (nth 1 args)) (arg (nth 2 args))
                               (arg (nth 3 args)) (arg (nth 4 args)) off))))))))))

  (defun gpuxl-block (name steps live-roots arrays body &optional hints)
    "the forms that write STEPS' live steps (LIVE-ROOTS the vars the writes
     read), then BODY, with each root's var bound to its id (0 when it is not
     live). The steps are rows of NAME's step table, which NAME-LIVENESS and
     NAME-RUN walk; only the leaves and the static tests are code here"
    (let* ((tests (gpuxl-static-tests steps))
           (n (length steps))
           (base (length *gpuxl-rows*))
           (index (lambda (v) (position v steps :key #'first)))
           (roots (remove-duplicates live-roots))
           (pre-run (second (member :pre-run *gpuxl-emitter*)))
           (ids (gpuxl-sym name "IDS")) (live (gpuxl-sym name "LIVE")))
      (dolist (s steps) (push (gpuxl-row s tests index) *gpuxl-rows*))
      (setq *gpuxl-max-steps* (max *gpuxl-max-steps* n)
            *gpuxl-max-tests* (max *gpuxl-max-tests* (length tests)))
      `(progn
         (,(gpuxl-sym name "BEGIN") x ,n)
         ,@(loop for test in tests for k from 0
                 collect `(setf (aref (,(gpuxl-sym name "TV") x) ,k) (if ,test 1 0)))
         ,@(mapcar (lambda (r) `(setf (aref (,live x) ,(funcall index r)) 1)) roots)
         (,(gpuxl-sym name "LIVENESS") x ,base ,n)
         ,@(loop for s in steps for i from 0
                 when (eq (third s) :leaf)
                   collect `(when (= (aref (,live x) ,i) 1)
                              (setf (aref (,ids x) ,i)
                                    ,(funcall (gpuxl-hook :leaf-form) name (gpuxl-unquote (fourth s)) (second s) arrays))))
         ,@(and pre-run (funcall pre-run name hints base n index roots))
         (,(gpuxl-sym name "RUN") x ,base ,n)
         (let (,@(mapcar (lambda (r) `(,r (aref (,ids x) ,(funcall index r)))) roots))
           (declare (type u32 ,@roots) (ignorable ,@roots))
           ,@body))))

  ;; ---- the guard -----------------------------------------------------------------

  (defun gpuxl-guard-plan (isa host guard)
    "-> the plan (kind :u32) of (GUARD word), WORD the instruction word,
     known when it is translated: symexec, the state's view, the cover"
    (let* ((width (core::isa-width (core::find-isa isa)))
           (*field-widths* `((word . ,width) (pc . 64)))
           (*pure-fns* (guest-readers isa))
           (form (let ((core::*isa-context* isa)) (canon `(,guard word))))
           (v (cdr (assoc 'result (symexec (list `(setq result ,form))))))
           (e (simp (guest-state-view isa v))))
      (with-isel-host (host)
        (let ((*static-p* #'static-p) (*uwidth-leaf* (guest-uwidth-leaf-for isa)))
          (multiple-value-bind (cost plan) (cover (static-split (simp `(wrap 32 ,e))) :u32 nil
                                                  (make-hash-table :test 'equal))
            (unless cost (error "a GPU translator: no plan for the guard ~S of ~S" guard isa))
            plan)))))

  ;; ---- one instruction's emitter -------------------------------------------------

  (defun gpuxl-variant-body (name variant end npc arrays)
    "the forms writing VARIANT's plans and stores -> 0"
    (destructuring-bind (cost guards writes assume) variant
      (declare (ignore cost guards assume))
      ;; every write is a uint (GPU-SCALAR-WRITE-KIND)
      (progn
        (multiple-value-bind (steps roots) (gpuxl-dag (mapcar (lambda (w) (cons (cdr w) :u32)) writes))
          (let ((stores nil) (checks nil) (live nil) (hints nil))
            (loop for w in writes for r in roots
                  do (let ((target (car w)))
                       (cond ((eq r :none)
                              (push `(,(gpuxl-sym name "FAIL") x ,+gpuxl-why-plan+) checks))
                             ((eq (car target) :store)
                              (push r live)
                              (push `(when (= ,r 0) (,(gpuxl-sym name "FAIL") x ,+gpuxl-why-memory+)) checks))
                             ((and (eq (car target) :slot) (string= (symbol-name (second target)) (symbol-name npc)))
                              (push `(,(gpuxl-sym name "FAIL") x ,+gpuxl-why-flow+) checks))
                             ((and (eq (car target) :slot) end
                                   (string= (symbol-name (second target)) (symbol-name end)))
                              (push `(,(gpuxl-sym name "FAIL") x ,+gpuxl-why-flow+) checks))
                             ((eq (car target) :gpr)
                              (push r live)
                              (push (list :gpr (second target) r) hints)
                              (push `(when (= ,r 0) (,(gpuxl-sym name "FAIL") x ,+gpuxl-why-plan+)) checks)
                              (push `(,(gpuxl-sym name "GPR-STORE") x (wrap 32 ,(second target)) ,r) stores))
                             ((eq (car target) :slot)
                              (push r live)
                              (push (list :slot (gpuxl-slot-index name (second target)) r) hints)
                              (push `(when (= ,r 0) (,(gpuxl-sym name "FAIL") x ,+gpuxl-why-plan+)) checks)
                              (push `(,(gpuxl-sym name "SLOT-STORE") x ,(gpuxl-slot-index name (second target)) ,r)
                                    stores))
                             ((and (eq (car target) :rf) (cddr target) (gpuxl-ufile-entry (second target))
                                   (not (mentions-p (third target) '(:reg :rf :slot))))
                              (push r live)
                              (push `(when (= ,r 0) (,(gpuxl-sym name "FAIL") x ,+gpuxl-why-plan+)) checks)
                              (push `(,(gpuxl-sym name "UF-STORE") x ,(gpuxl-ufile-index (second target))
                                      (wrap 32 ,(third target)) ,r)
                                    stores))
                             ((and (eq (car target) :rf) (cddr target) (gpuxl-io-file-p (second target) :out)
                                   (not (mentions-p (third target) '(:reg :rf :slot))))
                              (push r live)
                              (push `(when (= ,r 0) (,(gpuxl-sym name "FAIL") x ,+gpuxl-why-plan+)) checks)
                              (push `(,(gpuxl-sym name "OUT-STORE") x (wrap 32 ,(third target)) ,r) stores))
                             (t (push `(,(gpuxl-sym name "FAIL") x ,+gpuxl-why-file+) checks)))))
            (gpuxl-block name steps (remove :none live) arrays
                         `(,@(reverse checks)
                           (when (= (,(gpuxl-sym name "WHY") x) 0)
                             ,@(reverse stores))
                           0)
                         (reverse hints)))))))

  (defun gpuxl-insn-emitter (name fn insn variants end npc arrays why &optional (width 64))
    "(FN x word pc) for INSN's VARIANTS: the first whose field tests hold
     writes its plans; none -> refused, WHY the reason"
    (let ((fields (insn-fields insn)))
      `(defun ,fn (x word pc)
         (declare (type ,(gpuxl-sym name "XL") x) (type (unsigned-byte ,width) word) (type u64 pc)
                  (ignorable word pc))
         (let (,@(gpuxl-bindings name)
               ,@(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) word))) fields))
           (declare ,@(gpuxl-hook :declare) (ignorable ,@(gpuxl-hook :bound) ,@(mapcar #'first fields)))
           (cond
             ,@(loop for v in variants
                     unless (some #'seed-guard-p (second v))
                       collect `((and ,@(gpuxl-unquote (second v)))
                                 ,(gpuxl-variant-body name v end npc arrays)))
             (t (,(gpuxl-sym name "FAIL") x ,why) 0))))))

  (defun gpuxl-end-slot (isa)
    "the name of ISA's register of :role :end, or nil"
    (let ((f (find :end (core::find-regs isa nil) :key #'core::rf-role)))
      (and f (guest-slot-sym (core::rf-name f)))))

  (defun gpuxl-discard-slot (isa)
    "the name of ISA's register of :role :discard (the fragment is discarded), or nil"
    (let ((f (find :discard (core::find-regs isa nil) :key #'core::rf-role)))
      (and f (guest-slot-sym (core::rf-name f)))))

  (defun gpuxl-lane-slot (isa)
    "the name of ISA's read-only :role :lane invocation-id register, or nil"
    (let ((f (find :lane (core::find-regs isa nil) :key #'core::rf-role)))
      (and f (guest-slot-sym (core::rf-name f)))))

  (defun gpuxl-io-count (isa f)
    "the registers of ISA's file F (an interface file), 1 without one"
    (if f
        (let ((rf (core::regs-file isa f nil)))
          (unless (and rf (core::rf-count rf))
            (error "a GPU translator: ~S has no register file ~S of many registers" isa f))
          (core::rf-count rf))
        1))

  (defun gpuxl-gpr-file (isa)
    (or (find :gpr (core::find-regs isa nil) :key #'core::rf-role)
        (error "a GPU translator: ~S has no register file of :role :gpr" isa)))

  ;; ---- the run-time functions every host's translator has -----------------------

  (defun gpuxl-fail-form (name)
    "NAME-FAIL: the translation is refused, the first reason kept"
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      `(defun ,(s "FAIL") (x why)
         "the translation is refused, WHY the first reason kept -> 0"
         (declare (type ,(s "XL") x) (type u8 why))
         (when (= (,(s "WHY") x) 0)
           (setf (,(s "WHY") x) why (,(s "FAIL-PC") x) (,(s "PC") x) (,(s "FAIL-OP") x) (,(s "OP") x)))
         0)))

  (defun gpuxl-run-forms (name tab &optional (max-args 6) extra-tab)
    "NAME-BEGIN, -LIVENESS, -ARG and -RUN over the 7-word step table TAB (and EXTRA-TAB for > 6 args):
     what walks a block's rows at run time. NAME-STEP-OP, which writes an operation, is the host's"
    (let* ((extra-n (max 0 (- max-args 5)))
           (extra-syms (subseq '(a5 a6 a7 a8 a9 a10 a11) 0 extra-n))
           (zeros (make-list (max 0 (- max-args 6)) :initial-element 0)))
      (flet ((s (suffix) (gpuxl-sym name suffix)))
        (list
         `(defun ,(s "BEGIN") (x n)
            "a block of N steps: none live, no ids (and what the host starts a block with)"
            (declare (type ,(s "XL") x) (type u32 n))
            (dotimes (i n) (setf (aref (,(s "LIVE") x) i) 0 (aref (,(s "IDS") x) i) 0))
            ,@(funcall (gpuxl-hook :begin) name)
            nil)
         `(defun ,(s "LIVENESS") (x base n)
            "from the live roots, last step first: a live step's arguments are
             live (a static choice's on the path its test chooses)"
            (declare (type ,(s "XL") x) (type u32 base n))
            (dotimes (j n)
              (let ((i (- n 1 j)))
                (declare (type u32 i))
                (when (= (aref (,(s "LIVE") x) i) 1)
                  (let* ((w (* 7 (+ base i))) (head (aref ,tab w)) (what (ldb (byte 8 0) head))
                         (k (ldb (byte 24 8) head))
                         (a (aref ,tab (+ w 1))) (b (aref ,tab (+ w 2))) (c (aref ,tab (+ w 3)))
                         (d (aref ,tab (+ w 4))) (e (aref ,tab (+ w 5))) (f (aref ,tab (+ w 6))))
                    (declare (type u32 w head what k a b c d e f))
                    (cond ((= what 1)
                           (let ((pick (if (= (aref (,(s "TV") x) k) 1) a b)))
                             (declare (type u32 pick))
                             (unless (= pick ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) pick) 1))))
                          ((= what 2)
                           (unless (= a ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) a) 1))
                           (unless (= b ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) b) 1))
                           (unless (= c ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) c) 1))
                           (unless (= d ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) d) 1))
                           (unless (= e ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) e) 1))
                           (unless (= f ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) f) 1)))
                          ,@(when (and extra-tab (> max-args 6))
                              `(((= what 3)
                                 (unless (= a ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) a) 1))
                                 (unless (= b ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) b) 1))
                                 (unless (= c ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) c) 1))
                                 (unless (= d ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) d) 1))
                                 (unless (= e ,+gpuxl-none+) (setf (aref (,(s "LIVE") x) e) 1))
                                 ,@(loop for idx below extra-n
                                         collect `(let ((ea (aref ,extra-tab (+ f ,idx))))
                                                    (declare (type u32 ea))
                                                    (unless (= ea ,+gpuxl-none+)
                                                      (setf (aref (,(s "LIVE") x) ea) 1))))))))))))
            nil)
         `(defun ,(s "ARG") (x a)
            (declare (type ,(s "XL") x) (type u32 a))
            (if (= a ,+gpuxl-none+) 0 (aref (,(s "IDS") x) a)))
         `(defun ,(s "RUN") (x base n)
            "the live steps that are no leaves, in order: a static choice takes
             its path's id, an operation is written"
            (declare (type ,(s "XL") x) (type u32 base n))
            (dotimes (i n)
              (when (= (aref (,(s "LIVE") x) i) 1)
                (let* ((w (* 7 (+ base i))) (head (aref ,tab w)) (what (ldb (byte 8 0) head))
                       (k (ldb (byte 24 8) head))
                       (a (aref ,tab (+ w 1))) (b (aref ,tab (+ w 2))) (c (aref ,tab (+ w 3)))
                       (d (aref ,tab (+ w 4))) (e (aref ,tab (+ w 5))) (f (aref ,tab (+ w 6))))
                  (declare (type u32 w head what k a b c d e f))
                  (cond ((= what 1)
                         (setf (aref (,(s "IDS") x) i)
                               (if (= (aref (,(s "TV") x) k) 1) (,(s "ARG") x a) (,(s "ARG") x b))))
                        ((= what 2)
                         ,@(let ((run-op (second (member :run-op *gpuxl-emitter*))))
                             (if run-op
                                 (funcall run-op name)
                                 `((setf (aref (,(s "IDS") x) i)
                                         (,(s "STEP-OP") x k (,(s "ARG") x a) (,(s "ARG") x b)
                                          (,(s "ARG") x c) (,(s "ARG") x d) (,(s "ARG") x e)
                                          (,(s "ARG") x f) ,@zeros))))))
                        ,@(when (and extra-tab (> max-args 6))
                            `(((= what 3)
                               (let ,(loop for sym in extra-syms for idx from 0
                                           collect `(,sym (aref ,extra-tab (+ f ,idx))))
                                 (declare (type u32 ,@extra-syms))
                                 (setf (aref (,(s "IDS") x) i)
                                       (,(s "STEP-OP") x k (,(s "ARG") x a) (,(s "ARG") x b)
                                        (,(s "ARG") x c) (,(s "ARG") x d) (,(s "ARG") x e)
                                        ,@(loop for sym in extra-syms
                                                collect `(,(s "ARG") x ,sym))))))))))))
            nil)))))

  (defun gpuxl-guard-forms (name guard-plan arrays &optional (width 64))
    "NAME-GUARD-STATIC (the guard's value when the word's fields decide it; -1: read at run time, -2: no
     plan) and NAME-GUARD-EMIT (its id), from the guard's plan; with no guard, 1 and nothing"
    (flet ((s (suffix) (gpuxl-sym name suffix)))
      (if guard-plan
          (multiple-value-bind (steps roots) (gpuxl-dag (list (cons guard-plan :u32)))
            (let ((tests (gpuxl-static-tests steps)))
              `((defun ,(s "GUARD-STATIC") (word)
                  (declare (type (unsigned-byte ,width) word) (ignorable word))
                  (let* (,@(loop for test in tests for k from 0
                                 collect `(,(intern (format nil "T~D" k) :isel) (if ,test 1 0))))
                    (declare (ignorable ,@(loop for k below (length tests)
                                                collect (intern (format nil "T~D" k) :isel))))
                    ,(sublis (loop for test in tests for k from 0
                                   collect (cons test `(= ,(intern (format nil "T~D" k) :isel) 1)))
                             (gpuxl-static-value steps (first roots)) :test #'equal)))
                (defun ,(s "GUARD-EMIT") (x word)
                  (declare (type ,(s "XL") x) (type (unsigned-byte ,width) word) (ignorable word))
                  (let (,@(gpuxl-bindings name))
                    (declare ,@(gpuxl-hook :declare) (ignorable ,@(gpuxl-hook :bound)))
                    ,(gpuxl-block name steps (remove :none roots) arrays (list (first roots))))))))
          `((defun ,(s "GUARD-STATIC") (word) (declare (type (unsigned-byte ,width) word) (ignore word)) 1)
            (defun ,(s "GUARD-EMIT") (x word) (declare (ignore x word)) 0))))))
