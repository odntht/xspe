;;;; spukit.lisp - blocks of the N64's RSP written for the SPU by the kit's own recompiler, as one entry.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The emitters are gen.lisp's, made from the pair's plans (the host :spu of src/isel/cellvec.lisp) and from the forms
;;;; of the accesses (spurungen.lisp). The blocks are straight ones of random instructions that these take, chosen when
;;;; the file is read. The entry writes each block and prints its bytes' number and digest: lowered to C the same code
;;;; must come out as in the evaluator (lower_rec_spukit), where spukitrun.lisp runs it against the RSP's own step.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *spu-guest* 'isa.mips::rsp)
  (defun spu-kit-file (name)
    "-> where the state has the file or register NAME, the bytes from one element to the next, and an element's bits"
    (multiple-value-bind (at bytes) (spu-slot (core::rf-slot (spu-guest-file (list name)))) (list (- at +spu-state+) bytes (spu-guest-bits (list name))))))

;; the guest's glue, as far as a straight block asks for it
(defmacro rec-state-off (slot) (- (spu-guest-place (list slot)) +spu-state+))
(defmacro rec-state-width (slot) (spu-guest-bits (list slot)))
(defmacro rec-file-off (file n) (let ((f (spu-kit-file file))) `(+ ,(first f) (* ,(second f) ,n))))
(defmacro rec-file-width (file) (spu-guest-bits (list file)))
(defmacro spu-kit-gpr-base () (first (spu-kit-file 'gpr)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *spu-kit-plain* nil "the instructions of plans alone that have an emitter"))

(defmacro define-spu-kit-plans (isa)
  "an emitter for each instruction of ISA that is no branch, has a plan that writes something, and fits"
  (let ((out nil))
    (dolist (r (isel::guest-search isa (isel::isel-host :spu) :names *spu-kit-names* :why t :seeds (isel::guest-seeds isa) :failed (lambda (name why) (list name :refused why))))
      (let ((vs (and (not (eq (second r) :refused)) (remove-if-not #'consp (rest r)))) (isel::*prove-isa* isa))
        (when (and (some #'third vs) (some #'variant-fits-p vs)
                   (notany (lambda (v) (some (lambda (w) (member (car (car w)) '(:branch :jump-reg))) (third v))) vs))
          (push (first r) *spu-kit-plain*)
          (push (gen-emitter (intern (format nil "KIT/~A" (symbol-name (first r))) :rec) (find-insn isa (first r)) vs) out))))
    `(progn ,@(reverse out))))
(define-spu-kit-plans isa.mips::rsp)
(define-rec-spu-steps kit isa.mips::rsp)

(defmacro define-spu-kit-native (isa)
  "(spu-kit-native insn emit): the emitter of the word INSN, nil when it has none or that takes it not"
  `(defun spu-kit-native (insn emit)
     (declare (type u32 insn))
     (cond ,@(loop for i in (isa-insn-list isa) for fn = (find (format nil "KIT/~A" (symbol-name (insn-name i))) (append (mapcar (lambda (n) (intern (format nil "KIT/~A" (symbol-name n)) :rec)) *spu-kit-plain*) *kit-steps*)
                                                               :key #'symbol-name :test #'string=)
                   when fn collect `((= (logand insn ,(insn-mask i)) ,(insn-match i)) (,fn insn emit)))
           (t nil))))
(define-spu-kit-native isa.mips::rsp)

(declaim (type (simple-array u32 (64)) *spu-kit-block*))
(defparameter *spu-kit-block* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) "the guest's words of the block to write")

(defun spu-kit-start ()
  (setq *rec-counting* 1 *rec-temps-max* 0 *rec-reserved* 0 *rec-gpr-base* (spu-kit-gpr-base) *rec-spill-base* #xC00 *rec-pc-at* #xFF0 *rec-npc-at* #xFF4
        *rec-spu-at* #x3000)
  (dotimes (g *rec-gprs-held*) (setf (aref *rec-uses* g) 0))
  (rec-vbegin-block)
  nil)

(defun spu-kit-write (n)
  "write the block of the first N words of *SPU-KIT-BLOCK* -> its bytes, 0 when one of them has no emitter"
  (declare (type u32 n))
  (let ((all 1))
    (declare (type u8 all))
    (spu-kit-start)
    (dotimes (i n)
      (setq *rec-insn-pc* (* 4 i) *rec-insn-index* i)
      (unless (spu-kit-native (aref *spu-kit-block* i) nil) (setq all 0)))
    (if (= all 0)
        0
        (progn
          (rec-spu-block-enter)
          (dotimes (i n)
            (setq *rec-insn-pc* (* 4 i) *rec-insn-index* i)
            (spu-kit-native (aref *spu-kit-block* i) t))
          (rec-spu-block-leave)))))

;;; ---- the blocks ---------------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *spu-kit-seed* 1)
  (defun spu-kit-random () (setq *spu-kit-seed* (ldb (byte 31 0) (+ (* *spu-kit-seed* 1103515245) 12345))) (ldb (byte 16 12) *spu-kit-seed*))
  (defun spu-kit-word (isa insn)
    "a random word of INSN's that its emitter takes, or nil after 200 tries: its fields small in a third, so that registers meet"
    (dotimes (k 200 nil)
      (let ((w (insn-match insn)))
        (loop for (nil pos width) in (insn-fields insn)
              do (setq w (logior w (ash (ldb (byte width 0) (if (= 0 (mod (spu-kit-random) 3)) (mod (spu-kit-random) 4) (logior (ash (spu-kit-random) 16) (spu-kit-random)))) pos))))
        (when (and (eq (word-insn isa w) insn) (progn (spu-kit-start) (spu-kit-native w nil))) (return w)))))
  (defun spu-kit-blocks (isa)
    "each instruction that has an emitter three times alone, then blocks of 4, 16 and 48 of them -> ((word ...) ...)"
    (let ((insns nil) (blocks nil))
      (dolist (i (isa-insn-list isa))
        (let ((ws (loop repeat 3 for w = (spu-kit-word isa i) while w collect w)))
          (when ws (push i insns) (dolist (w ws) (push (list w) blocks)))))
      (setq insns (reverse insns))
      (dolist (n '(4 4 4 4 16 16 16 16 48 48 48 48))
        (push (loop repeat n collect (loop for w = (spu-kit-word isa (nth (mod (spu-kit-random) (length insns)) insns)) until w finally (return w))) blocks))
      (reverse blocks))))

(defmacro define-spu-kit-blocks (isa)
  (let* ((blocks (spu-kit-blocks isa)) (sizes (mapcar #'length blocks)) (words (apply #'append blocks)))
    `(progn
       (declaim (type (simple-array u32 (,(length sizes))) *spu-kit-sizes*) (type (simple-array u32 (,(length words))) *spu-kit-words*))
       (defparameter *spu-kit-sizes* (make-array ,(length sizes) :element-type '(unsigned-byte 32) :initial-contents ',sizes))
       (defparameter *spu-kit-words* (make-array ,(length words) :element-type '(unsigned-byte 32) :initial-contents ',words)))))
(define-spu-kit-blocks isa.mips::rsp)

(defun spu-kit-digest (n)
  "of the first N bytes of the code"
  (declare (type u32 n))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (dotimes (i n h) (setq h (wrap 64 (* (logxor h (aref *rec-code* i)) #x100000001B3))))))

(defun spu-kit-main ()
  (let ((at 0) (bytes 0) (all #xCBF29CE484222325) (instructions 0))
    (declare (type u32 at bytes instructions) (type u64 all))
    (dotimes (b (length *spu-kit-sizes*))
      (let ((n (aref *spu-kit-sizes* b)))
        (declare (type u32 n))
        (dotimes (i n) (setf (aref *spu-kit-block* i) (aref *spu-kit-words* (+ at i))))
        (let ((size (spu-kit-write n)))
          (declare (type u32 size))
          (setq at (+ at n) bytes (+ bytes size) instructions (+ instructions n) all (wrap 64 (* (logxor all (spu-kit-digest size)) #x100000001B3)))
          (when (> n 1)
            (host-write-udec n) (host-write-string " instructions: ") (host-write-udec size) (host-write-string " bytes, digest ") (host-write-hex (spu-kit-digest size) 16) (host-newline)))))
    (host-write-udec instructions) (host-write-string " instructions in ") (host-write-udec (length *spu-kit-sizes*))
    (host-write-string " blocks: ") (host-write-udec bytes) (host-write-string " bytes, digest ") (host-write-hex all 16) (host-newline)
    0))

(define-entry spu-kit-entry "main" () (spu-kit-main))
