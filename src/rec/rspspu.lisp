;;;; rspspu.lisp - straight blocks of the N64's RSP written for one of the Cell's SPUs, by a kit while it runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (rsp-spu-write pc to room) -> bytes, entry, words: the block of the WORDS words of IMEM at PC, its code in guest memory
;;;; from TO on and at most ROOM bytes. Without a block bytes and entry are 0, and so are words when none starts there that
;;;; this file can write; with words, it was ROOM that was too little. It ends before a branch, an access
;;;; to COP0, and any instruction with no form here. What is in IMEM is read when it is written: a caller that keeps a
;;;; block keeps it by its words, and only those of the block count. PC is no delay slot's.
;;;;
;;;; The code is for +SPU-PROGRAM+ of the local store, to be entered at ENTRY, and keeps to genspu.lisp's contract: DMEM
;;;; at 0, the state from +SPU-STATE+, the caller's line at +SPU-LINE+ with `left` in its first word, the way back in r0,
;;;; r1 a multiple of 16 and kept. Where `left` is less than the block's instructions nothing runs: reason
;;;; +SPU-STOP-LEFT+, count 0. Else the state is written back, its pc behind the block: reason +SPU-STOP-CALLER+, and
;;;; the count is the block's instructions. It uses 768 bytes from +SPU-STATE+ + C00h on for values that have no register, and
;;;; may change every register but r1, those that the SPU's ABI has a called function keep among them.
;;;;
;;;; The emitters are gen.lisp's, from the pair's plans on the host :spu (src/isel/cellvec.lisp), and spurungen.lisp's
;;;; from the forms of the accesses.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *spu-guest* 'isa.mips::rsp)
  (defun rsp-spu-file (name)
    "-> where the state has the file or register NAME, the bytes from one element to the next, and an element's bits"
    (multiple-value-bind (at bytes) (spu-slot (core::rf-slot (spu-guest-file (list name)))) (list (- at +spu-state+) bytes (spu-guest-bits (list name))))))

;; the guest's glue, as far as a straight block asks for it
(defmacro rec-state-off (slot) (- (spu-guest-place (list slot)) +spu-state+))
(defmacro rec-state-width (slot) (spu-guest-bits (list slot)))
(defmacro rec-file-off (file n) (let ((f (rsp-spu-file file))) `(+ ,(first f) (* ,(second f) ,n))))
(defmacro rec-file-width (file) (spu-guest-bits (list file)))
(defmacro rsp-spu-pc (key) (- (spu-slot (car (getf (find-control 'isa.mips::rsp) key))) +spu-state+))
(defmacro rsp-spu-gpr-base () (first (rsp-spu-file 'gpr)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rsp-spu-pair* nil "RSP-SPU-PAIR's answer")
  (defun rsp-spu-pair (isa)
    "the plans of ISA on the SPU, ((name variant ...) ...), searched once; those refused are said"
    (or *rsp-spu-pair*
        (setq *rsp-spu-pair*
              (if *rsp-spu-prove*
                  (multiple-value-bind (plans refused) (isel::guest-plans isa (isel::isel-host :spu) :names *rsp-spu-names*)
                    (format t "~(~A~) on the SPU: ~D instructions with proved plans; refused, whole or in part: ~{~(~A~)~^ ~}~%" (core::isa-key isa) (length plans) (mapcar #'first refused))
                    plans)
                  (isel::guest-search isa (isel::isel-host :spu) :names *rsp-spu-names* :why t :seeds (isel::guest-seeds isa)
                                      :failed (lambda (name why) (list name :refused why)))))))
  (defvar *rsp-spu-plain* nil "the instructions of plans alone that have an emitter"))

(defmacro define-rsp-spu-plans (isa)
  "an emitter for each instruction of ISA that is no branch, has a plan that fits, and writes something or by its
   description nothing at all (VNOP): what only calls a function of the machine is the caller's (COP0)"
  (let ((out nil))
    (dolist (r (rsp-spu-pair isa))
      (let ((vs (and (not (eq (second r) :refused)) (remove-if-not #'consp (rest r)))) (isel::*prove-isa* isa))
        (when (and (or (some #'third vs) (null (isel::guest-writes (find-insn isa (first r)) nil))) (some #'variant-fits-p vs)
                   (notany (lambda (v) (some (lambda (w) (member (car (car w)) '(:branch :jump-reg))) (third v))) vs))
          (push (first r) *rsp-spu-plain*)
          (push (gen-emitter (intern (format nil "RSP-SPU/~A" (symbol-name (first r))) :rec) (find-insn isa (first r)) vs) out))))
    `(progn ,@(reverse out))))
(define-rsp-spu-plans isa.mips::rsp)
(define-rec-spu-steps rsp-spu isa.mips::rsp)

(defmacro define-rsp-spu-native (isa)
  "(rsp-spu-native insn emit): the emitter of the word INSN, nil when it has none or that takes it not"
  `(defun rsp-spu-native (insn emit)
     (declare (type u32 insn))
     (cond ,@(loop for i in (isa-insn-list isa) for fn = (find (format nil "RSP-SPU/~A" (symbol-name (insn-name i))) (append (mapcar (lambda (n) (intern (format nil "RSP-SPU/~A" (symbol-name n)) :rec)) *rsp-spu-plain*) *rsp-spu-steps*)
                                                               :key #'symbol-name :test #'string=)
                   when fn collect `((= (logand insn ,(insn-mask i)) ,(insn-match i)) (,fn insn emit)))
           (t nil))))
(define-rsp-spu-native isa.mips::rsp)

;;; ---- a block ------------------------------------------------------------------------------------------------

(defconstant +rsp-spu-most+ 48 "the instructions of a block")

(defun rsp-spu-start ()
  (setq *rec-counting* 1 *rec-temps-max* 0 *rec-reserved* 0 *rec-gpr-base* (rsp-spu-gpr-base) *rec-spill-base* #xC00 *rec-pc-at* #xFF0 *rec-npc-at* #xFF4
        *rec-spu-at* +spu-program+)
  (dotimes (g *rec-gprs-held*) (setf (aref *rec-uses* g) 0))
  (rec-vbegin-block)
  nil)

(defmacro rsp-spu-line (word) `(+ (- +spu-line+ +spu-state+) (* 4 ,word)))

(defun rsp-spu-word (pc)
  "IMEM's word at PC"
  (declare (type u32 pc))
  (mem-read 32 (+ isa.mips:+rsp-imem+ (logand pc #xFFC))))

(defun rsp-spu-put (off v)
  "the state's or the line's word at OFF = V, through a temporary: no value of the guest is in one here"
  (declare (type u32 off v))
  (let ((r (aref *rec-scratch* 0)))
    (declare (type u8 r))
    (rec-mov-imm r v)
    (rec-spu-ctx 4 0 r off))
  nil)

(defun rsp-spu-answer (reason ran)
  "why it stopped and how many ran, and back"
  (declare (type u32 reason ran))
  (rsp-spu-put (rsp-spu-line 1) reason)
  (rsp-spu-put (rsp-spu-line 2) ran)
  (rec-spu (spuw bi :ra 0))
  nil)

(defun rsp-spu-write (pc to room)
  "-> the bytes written at TO, the address to start at, and the words of IMEM that it is made of (the head of this file)"
  (declare (type u32 pc to room))
  (let ((n 0) (first (logand pc #xFFC)) (short 0))
    (declare (type u32 n first short))
    (rsp-spu-start)
    (loop
      (when (or (>= n +rsp-spu-most+) (>= (+ first (* 4 n)) #x1000)) (return))
      (setq *rec-insn-pc* (+ first (* 4 n)) *rec-insn-index* n)
      (unless (rsp-spu-native (rsp-spu-word (+ first (* 4 n))) nil) (return))
      (setq n (+ n 1)))
    (when (= n 0) (return-from rsp-spu-write (values 0 0 0)))
    (setq *rec-pos* 0 *rec-dirty* 0 *rec-npool* 0 *rec-nfix* 0 *rec-spu-ntable* 0)
    ;; is that much left?
    (rec-spu (spuw lqa :rt +spu-own0+ :i16 (ash +spu-line+ -2)))
    (rec-mov-imm +spu-own1+ n)
    (rec-spu (spuw cgt :rt +spu-own1+ :ra +spu-own1+ :rb +spu-own0+))
    (setq short *rec-pos*)
    (rec-spu (spuw brnz :rt +spu-own1+ :i16 0))
    (rec-choose-hot)
    (rec-load-hot-entry)
    (dotimes (i n)
      (setq *rec-insn-pc* (+ first (* 4 i)) *rec-insn-index* i)
      (rsp-spu-native (rsp-spu-word (+ first (* 4 i))) t))
    (rec-flush-dirty)
    ;; as a step leaves them: the two after the pc are the instruction after it
    (let ((next (logand (+ first (* 4 n)) #xFFC)))
      (declare (type u32 next))
      (rsp-spu-put (rsp-spu-pc :pc) next)
      (rsp-spu-put (rsp-spu-pc :npc) (logand (+ next 4) #xFFC))
      (rsp-spu-put (rsp-spu-pc :nnpc) (logand (+ next 4) #xFFC)))
    (rsp-spu-answer +spu-stop-caller+ n)
    ;; too little: the branch at SHORT comes here
    (rec-pool-patch short *rec-pos* 0)
    (rsp-spu-answer +spu-stop-left+ 0)
    (rec-pool-flush)
    (rec-spu-tables-flush)
    (rec-pool-pad)
    (when (> *rec-pos* room) (return-from rsp-spu-write (values 0 0 n)))
    (dotimes (i (ash *rec-pos* -2))
      (let ((w 0))
        (declare (type u32 w))
        (dotimes (k 4) (setq w (logior (wrap 32 (ash w 8)) (aref *rec-code* (+ (* 4 i) k)))))
        (mem-write 32 (+ to (* 4 i)) w)))
    (values *rec-pos* +spu-program+ n)))
