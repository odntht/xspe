;;;; spurungen.lisp - emitters made from isel plans, at build time: the SPU's forms (src/isel/cellvec.lisp's host :spu).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of gen.lisp for the SPU, after spurun.lisp. A tile is one instruction, (:word op) the same one over
;;;; numbers, and :word, a number as the register that holds it, is none. An instruction that reads the register it
;;;; writes (IOHL, MPYHHA) gets that operand copied there first (REC-DEST, REC-VDEST), in a register that is no other
;;;; operand's.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *spu-host-tiles* nil "operation -> tile")

  (defun tile-of (op)
    (unless *spu-host-tiles*
      (setq *spu-host-tiles* (make-hash-table :test 'equal))
      (dolist (x (funcall (getf (isel::isel-host :spu) :tiles))) (setf (gethash (getf x :op) *spu-host-tiles*) x)))
    (gethash op *spu-host-tiles*))

  (define-rec-gen-defaults :tied t)

  (defun spu-target-field (insn)
    "the field that names the register INSN writes: its RT"
    (or (find "RT" (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test (lambda (n f) (string= n f)))
        (error "spurungen: ~S has no field RT" (insn-name insn))))

  (defun tied-operand (plan)
    "the operand of PLAN's tile that stands in the register it writes, by its place, or nil"
    (and (eq (car plan) :op)
         (let ((x (tile-of (second plan))))
           (and x (getf x :insn) (position (first (spu-target-field (spu-host-insn (getf x :insn)))) (getf x :params))))))

  (defun result-in-operand-p (plan) (and (tied-operand plan) t))
  (defun copy-units (kind) (if (member kind '(:i64 :v128)) 1 0))

  (defun gen-spu-op (p kind want new-var emit operands node const-slot)
    (declare (ignore kind node const-slot))
    (destructuring-bind (op rkind okinds &rest children) (cdr p)
      (declare (ignore children))
      (let ((args (funcall operands p)) (x (tile-of op)))
        (cond
          ((eq op :word) (first args))
          ((null x) (error "spurungen: no tile for the plan's ~S" op))
          (t (let* ((insn (spu-host-insn (getf x :insn))) (tied (tied-operand p)) (vector (eq rkind :v128)) (r (funcall new-var 'u8))
                    (others (loop for a in args for k in okinds for i from 0 when (and tied (atom k) (/= i tied)) collect a)))
               (funcall emit `(setq ,r (,(if vector 'rec-vdest 'rec-dest) ,want ,(if tied (nth tied args) 255) ,(or (first others) 255) ,(or (second others) 255))))
               (funcall emit `(rec-spu ,(spu-host-word insn (cons (cons (first (spu-target-field insn)) r)
                                                                  (loop for f in (getf x :params) for a in args for i from 0
                                                                        unless (eql i tied) collect (cons f a))))))
               (loop for a in args for k in okinds
                     do (case k (:i64 (funcall emit `(rec-temp-free ,a ,(if vector 255 r)))) (:v128 (funcall emit `(rec-vtemp-free ,a ,(if vector r 255))))))
               r))))))

  (defun gen-plan (plan kind want &optional share path)
    "-> (values forms result-var vars) emitting PLAN on the SPU"
    (gen-plan-core plan kind want share path #'gen-spu-op :share-kinds '(:i64 :v128))))

;;; ---- accesses and moves of bytes, as steps (spurun.lisp) ------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +spu-steps-in+ 32)
  (defconstant +spu-steps-constant+ 64)
  (defconstant +spu-steps-table+ 96)

  (defun spu-steps-code (way)
    "the code, in order, of WAY, how an instruction moves bytes (genspu.lisp), its address the register ADDRESS"
    (let ((*spu-code* nil) (*spu-cold* nil) (*spu-guest-tables* nil) (*spu-aligned* nil))
      (ecase (car way)
        (:moved (spu-guest-run-moved (second way) (third way)))
        (:bytes (let ((way (list* (second way) '(wrap 32 (:reg address)) (cdddr way))))
                  (multiple-value-bind (s run) (spu-guest-simple way)
                    (cond ((eql s 1) (funcall run))
                          ((eq (car way) :load) (spu-guest-run-load (second way) (cddr way)))
                          (t (spu-guest-run-store (second way) (cddr way))))))))
      (when *spu-cold* (error "steps out of line: ~S" way))
      (reverse *spu-code*)))

  (defun spu-steps (code names)
    "CODE as (steps constants tables temporaries outs reads): each step (word (place . register) ...), PLACE the bit where
     the register's field starts and REGISTER its place in *REC-SPU-REG*; OUTS a register for each of NAMES, the
     guest's, that CODE writes, or 255; READS a bit for each that it reads as it was"
    (let ((steps nil) (constants nil) (tables nil) (free nil) (temps 0) (reads 0) (now nil) (versions 0) (last (make-hash-table)) (coded nil))
      (labels ((guest-p (n) (member n names :test #'equal))
               (constant (v) (or (position v constants) (progn (setq constants (append constants (list v))) (1- (length constants)))))
               (table (v) (or (position v tables :test #'equal) (progn (setq tables (append tables (list v))) (1- (length tables)))))
               (source (v)
                 (cond ((and (consp v) (eq (car v) :constant)) (+ +spu-steps-constant+ (constant (second v))))
                       ((and (consp v) (eq (car v) :place-of) (eq (car (second v)) :table)) (+ +spu-steps-table+ (table (let ((tb (second (second v)))) (unless (eql (second tb) 8) (error "a table of no bytes: ~S" tb)) (first tb)))))
                       ((cdr (assoc v now :test #'equal)))
                       ((guest-p v) (let ((i (position v names :test #'equal))) (setq reads (logior reads (ash 1 i))) (+ +spu-steps-in+ i)))
                       (t (error "a step reads ~S, which nothing wrote" v)))))
        ;; each value a name of its own, (:made n), and where it is read last
        (loop for (op . fields) in code for at from 0
              do (when (consp op) (error "a step is a label: ~S" op))
                 (let ((out (cdr (spu-facts op))) (made nil) (args nil))
                   (loop for (f . v) in fields
                         do (cond ((eq f :tied) (error "a step reads the register it writes: ~S" op))
                                  ((eq f out) (setq made v))
                                  ((integerp v) (push (cons f v) args))
                                  (t (let ((x (source v))) (when (consp x) (setf (gethash (second x) last) at)) (push (cons f (list :register x)) args)))))
                   (when made
                     (setq now (cons (cons made (list :made (incf versions))) (remove made now :key #'car :test #'equal)))
                     (push (cons out (list :register (list :made versions))) args))
                   (push (cons op args) coded)))
        (dolist (n now) (when (guest-p (car n)) (setf (gethash (second (cdr n)) last) (length code))))
        (let ((place (make-hash-table)))
          (loop for (op . args) in (reverse coded) for at from 0
                do (let ((insn (find-insn 'isa.spu::spu op)) (word 0) (registers nil) (out (cdr (spu-facts op))) (dead nil))
                     (setq word (insn-match insn))
                     (flet ((field (f) (or (find f (insn-fields insn) :key #'first) (error "~S has no field ~S" op f))))
                       (dolist (a (sort (copy-list args) #'< :key (lambda (a) (if (eq (car a) out) 1 0))))
                         (destructuring-bind (name pos width) (field (car a))
                           (declare (ignore name))
                           (if (integerp (cdr a))
                               (setq word (logior word (ash (ldb (byte width 0) (cdr a)) pos)))
                               (let ((x (third a)))
                                 (when (consp x)
                                   (let ((n (second x)))
                                     (when (eq (car a) out)
                                       (setq free (append dead free) dead nil)
                                       (setf (gethash n place) (or (pop free) (prog1 temps (incf temps)))))
                                     (setq x (gethash n place))
                                     (when (= (gethash n last -1) at) (pushnew x dead))))
                                 (push (cons pos x) registers))))))
                     (push (cons word registers) steps)
                     (setq free (append dead free))))
          (list (reverse steps) constants tables temps
                (mapcar (lambda (n) (let ((v (cdr (assoc n now :test #'equal)))) (if v (gethash (second v) place) 255))) names)
                reads)))))

  (defun spu-steps-forms (isa)
    "((insn names offset (steps ...) ...) ...): the instructions of ISA that move bytes to, from or between registers, with
     the registers' names over the fields, for an access what is added to the base register, and the steps for each
     value of the field that names the element (one when there is none)"
    (let ((*spu-guest* isa) (out nil))
      (dolist (insn (isa-insn-list isa) (nreverse out))
        (let* ((e (find-if (lambda (f) (and (string= (symbol-name (first f)) "E") (= (third f) 4))) (insn-fields insn))) (offset nil) (names nil)
               (ways (loop for k below (if e (ash 1 (third e)) 1)
                           collect (let* ((fields (and e (list (cons (first e) k)))) (bytes (and (not (spu-steps-moves-p insn)) (spu-guest-bytes insn fields 0))))
                                     (cond ((eq (car bytes) :nothing) '(:nothing))
                                           (bytes (setq offset (spu-steps-offset (second bytes) insn)) (cons :bytes bytes))
                                           (t (let ((w (and (spu-steps-moves-p insn) (spu-guest-insn-writes insn fields 0))))
                                                (and (= (length w) 1) (eq (car (car (first w))) :reg)
                                                     (let* ((name (second (car (first w)))) (moved (spu-guest-moved name (cdr (first w))))) (and moved (list :moved name moved)))))))))))
          (when (and ways (notany #'null ways))
            (dolist (w ways)
              (dolist (n (case (car w)
                           (:moved (list (second w) (first (third w)) (second (third w))))
                           (:bytes (if (eq (second w) :load)
                                       (mapcar #'car (cdddr w))
                                       (loop for row in (cdddr w) append (loop for x in row when (consp x) collect (second x)))))))
                (pushnew n names :test #'equal)))
            (setq names (append (reverse names) (and offset (list 'address))))
            (push (list* insn names offset (mapcar (lambda (w) (if (eq (car w) :nothing) (list nil nil nil 0 (mapcar (constantly 255) names) 0) (spu-steps (spu-steps-code w) names))) ways)) out))))))

  (defun spu-steps-moves-p (insn)
    "does INSN have an element to move: MFC2, MTC2"
    (and (find "E" (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test #'string=)
         (find "RT" (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test #'string=)))

  (defun spu-steps-offset (at insn)
    "((gpr base) . what is added), of the address AT over INSN's fields, proved to be their sum"
    (let* ((names (spu-registers-in at)) (base (first names)) (rest (isel::simp (subst 0 (list :reg base) at :test #'equal))))
      (unless (and (= (length names) 1)
                   (eq :proved (car (prove-same (subst '(:reg base) (list :reg base) at :test #'equal) `(wrap ,(second at) (+ (:reg base) ,rest)) :reg-width 32
                                                :fields (loop for (f nil width) in (insn-fields insn) collect (cons f width))))))
        (error "an address that is no register and an offset: ~S" at))
      (cons base rest))))

(defmacro define-rec-spu-steps (prefix isa)
  "the emitters (PREFIX/NAME insn emit) of ISA's instructions that move bytes, over tables of their forms' steps; and
   (PREFIX/STEPS-NAMES), a list of them"
  (let ((forms nil) (steps nil) (constants nil) (tables nil) (numbers nil) (defs nil) (made nil) (most +rec-nvscratch+))
    (flet ((all-of (list all) (let ((at (search list all :test #'equal))) (if at (values at all) (values (length all) (append all list)))))
           (reg-file (name) (and (consp name) (car name))))
      (dolist (x (spu-steps-forms isa))
        (destructuring-bind (insn names offset &rest each) x
          (let ((base (/ (length forms) 6)) (need 0) (*spu-guest* isa) (fn (intern (format nil "~A/~A" (symbol-name prefix) (symbol-name (insn-name insn))) :rec))
                (e (find "E" (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test #'string=)))
            (dolist (f each)
              (setq need (max need (+ (fourth f) (length (second f)) (length (third f)) (logcount (logandc2 (sixth f) (if offset (ash 1 (1- (length names))) 0)))))))
            (when (<= need most)
              (dolist (f each)
                (destructuring-bind (st co ta temps outs reads) f
                  (let ((words (loop for (w . rs) in st append (list w (loop for k below 4 for r = (nth k rs) sum (ash (if r (logior (ash (cdr r) 5) (car r)) #xFFFF) (* 16 k)))))))
                    (multiple-value-bind (a s) (all-of words steps) (setq steps s)
                      (multiple-value-bind (b c) (all-of (loop for v in co append (list (ldb (byte 64 64) v) (ldb (byte 64 0) v))) constants) (setq constants c)
                        (let ((ns (mapcar (lambda (tb) (or (position tb tables :test #'equal) (progn (setq tables (append tables (list tb))) (1- (length tables))))) ta)))
                          (multiple-value-bind (d n) (all-of ns numbers) (setq numbers n)
                            (setq forms (append forms (list (logior (ash a 8) (length st)) (logior (ash b 8) (length co)) (logior (ash d 8) (length ta)) (logior (ash reads 8) temps)
                                                            (loop for o in (subseq (append outs '(255 255 255 255 255 255 255 255)) 0 4) for k from 0 sum (ash o (* 8 k)))
                                                            (loop for o in (subseq (append outs '(255 255 255 255 255 255 255 255)) 4 8) for k from 0 sum (ash o (* 8 k)))))))))))))
              (flet ((in (name i)
                       (cond ((eq name 'address) `(rec-spu-addi (rec-gpr-in ,(second (car offset))) (wrap 32 ,(cdr offset))))
                             ((eq (reg-file name) (spu-guest-gprs)) `(rec-gpr-in ,(second name)))
                             (t (if (gen-vec-file-p (car name)) `(rec-vslot-in (rec-file-off ,(car name) ,(second name))) `(rec-vstate-in (rec-file-off ,(car name) ,(second name)))))))
                     (out (name)
                       (cond ((eq name 'address) nil)
                             ((eq (reg-file name) (spu-guest-gprs)) `(unless (= ,(second name) 0) (rec-gpr-out ,(second name) r)))
                             (t (if (gen-vec-file-p (car name)) `(rec-vslot-out (rec-file-off ,(car name) ,(second name)) r) `(rec-vstate-out (rec-file-off ,(car name) ,(second name)) r))))))
                (push fn made)
                (push `(defun ,fn (insn emit)
                         (declare (type u32 insn))
                         (let ,(loop for (f pos width) in (insn-fields insn) collect `(,f (ldb (byte ,width ,pos) insn)))
                           (declare (ignorable ,@(mapcar #'first (insn-fields insn))))
                           (let* ((form (+ ,base ,(if e (first e) 0))) (reads (ash (aref *rec-spu-forms* (+ (* 6 form) 3)) -8)))
                             (declare (type u32 form reads) (ignorable reads))
                             (if emit
                                 (progn
                                   (rec-begin-insn)
                                   (rec-vec-begin)
                                   ,@(loop for n in names for i from 0 collect `(when (logbitp ,i reads) (setf (aref *rec-spu-reg* ,(+ +spu-steps-in+ i)) ,(in n i))))
                                   (rec-spu-steps form)
                                   ,@(loop for n in names for i from 0 when (out n) collect `(let ((r (rec-spu-steps-out form ,i))) (declare (type u8 r)) (when (/= r 255) ,(out n)))))
                                 (progn
                                   (rec-need-temps 2)
                                   (rec-need-vtemps ,need)
                                   ,@(when offset `((rec-count ,(second (car offset)))))
                                   ,@(loop for n in names when (eq (reg-file n) (spu-guest-gprs)) collect `(rec-count ,(second n)))
                                   ,@(loop for n in names unless (or (eq n 'address) (eq (reg-file n) (spu-guest-gprs)) (not (gen-vec-file-p (car n))))
                                           append `((rec-vslot-count (rec-file-off ,(car n) ,(second n))) (rec-vslot-read (rec-file-off ,(car n) ,(second n)))))))
                             t)))
                      defs))))))
      (format t "~D emitters of ~D forms: ~D steps, ~D constants, ~D tables~%" (length made) (/ (length forms) 6) (/ (length steps) 2) (/ (length constants) 2) (length tables))
      `(progn
         ,@(loop for (name type list) in `((*rec-spu-forms* u32 ,forms) (*rec-spu-steps* u64 ,steps) (*rec-spu-constants* u64 ,constants) (*rec-spu-numbers* u32 ,numbers)
                                           (*rec-spu-tables* u8 ,(loop for (bytes) in (mapcar #'list tables) append bytes)))
                 for l = (or list '(0))
                 append `((declaim (type (simple-array ,type (,(length l))) ,name))
                          (defparameter ,name (make-array ,(length l) :element-type ',(ecase type (u8 '(unsigned-byte 8)) (u32 '(unsigned-byte 32)) (u64 '(unsigned-byte 64))) :initial-contents ',l))))
         (defun rec-spu-steps-out (form i)
           "the register that FORM leaves the Ith of its instruction's registers in, or 255"
           (declare (type u32 form i))
           (let ((at (ldb (byte 8 (* 8 (logand i 3))) (aref *rec-spu-forms* (+ (* 6 form) 4 (ash i -2))))))
             (declare (type u32 at))
             (if (= at 255) 255 (aref *rec-spu-reg* at))))
         (defun rec-spu-steps (form)
           "append FORM's steps; what it reads is in *REC-SPU-REG*"
           (declare (type u32 form))
           (let* ((f (* 6 form)) (st (aref *rec-spu-forms* f)) (co (aref *rec-spu-forms* (+ f 1))) (ta (aref *rec-spu-forms* (+ f 2))) (temps (logand (aref *rec-spu-forms* (+ f 3)) 255)))
             (declare (type u32 f st co ta temps))
             (dotimes (i temps) (setf (aref *rec-spu-reg* i) (rec-vtemp)))
             (dotimes (i (logand co 255))
               (let ((c (+ (ash co -8) (* 2 i)))) (declare (type u32 c)) (setf (aref *rec-spu-reg* (+ ,+spu-steps-constant+ i)) (rec-vconst-in (aref *rec-spu-constants* c) (aref *rec-spu-constants* (+ c 1))))))
             (dotimes (i (logand ta 255)) (setf (aref *rec-spu-reg* (+ ,+spu-steps-table+ i)) (rec-spu-table-in (aref *rec-spu-numbers* (+ (ash ta -8) i)))))
             (dotimes (i (logand st 255))
               (let* ((at (+ (ash st -8) (* 2 i))) (w (aref *rec-spu-steps* at)) (rs (aref *rec-spu-steps* (+ at 1))))
                 (declare (type u32 at) (type u64 w rs))
                 (dotimes (k 4)
                   (let ((r (ldb (byte 16 (* 16 k)) rs)))
                     (declare (type u32 r))
                     (when (/= r #xFFFF) (setq w (logior w (ash (aref *rec-spu-reg* (ash r -5)) (logand r 31)))))))
                 (rec-spu w))))
           nil)
         (defun rec-spu-tables-flush ()
           "append the tables that the block names, each once, and tell its instructions where they are"
           (when (> *rec-spu-ntable* 0) (rec-pool-pad))
           (dotimes (i *rec-spu-ntable*)
             (let ((at (aref *rec-spu-table-fix* (* 2 i))) (table (aref *rec-spu-table-fix* (+ (* 2 i) 1))) (place #xFFFFFFFF))
               (declare (type u32 at table place))
               (dotimes (j i) (when (= (aref *rec-spu-table-fix* (+ (* 2 j) 1)) table) (setq place (aref *rec-spu-table-at* j))))
               (when (= place #xFFFFFFFF)
                 (setq place *rec-pos*)
                 (dotimes (k 256) (setf (aref *rec-code* (+ place k)) (aref *rec-spu-tables* (+ (* 256 table) k))))
                 (setq *rec-pos* (+ place 256)))
               (setf (aref *rec-spu-table-at* i) place)
               (let ((w (ash (+ *rec-spu-at* place) 7)))
                 (declare (type u32 w))
                 (dotimes (k 4) (setf (aref *rec-code* (+ at k)) (logior (aref *rec-code* (+ at k)) (ldb (byte 8 (- 24 (* 8 k))) w)))))))
           nil)
         ,@(reverse defs)
         (defparameter ,(intern (format nil "*~A-STEPS*" (symbol-name prefix)) :rec) ',(reverse made))))))
