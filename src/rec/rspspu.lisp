;;;; rspspu.lisp - straight blocks of the N64's RSP written for one of the Cell's SPUs, by a kit while it runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (rsp-spu-write pc to room) -> bytes, entry, words: the block of the WORDS words of IMEM at PC, its code in guest memory
;;;; from TO on and at most ROOM bytes. Without a block bytes and entry are 0, and so are words when none starts there that
;;;; this file can write; with words, it was ROOM that was too little. It ends before a branch, an access to COP0 that does
;;;; more than read or keep a word (*RSP-SPU-COP0*), and any instruction with no form here. What is in IMEM is read when it is written: a caller that keeps a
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

(defmacro define-rsp-spu-branches (isa)
  "the branches of ISA, whose plans have a goal: (rsp-spu-branch insn emit), their emitter, which leaves the condition or
   a register's target in a register that is kept over the delay slot; (rsp-spu-branch-kind insn), 0 no branch, 1 always
   to (rsp-spu-branch-target insn), 2 on the condition, 3 to where the register says; (rsp-spu-links-p insn), does it
   leave an address in a register beside that, the one that a return comes back to"
  (let ((defs nil) (emits nil) (kinds nil) (targets nil) (links nil))
    (dolist (r (rsp-spu-pair isa))
      (let* ((vs (and (not (eq (second r) :refused)) (remove-if-not #'consp (rest r)))) (insn (find-insn isa (first r))) (fn (intern (format nil "RSP-SPU-BRANCH/~A" (symbol-name (first r))) :rec))
             (isel::*prove-isa* isa) (goal (find-if (lambda (w) (member (car (car w)) '(:branch :jump-reg))) (third (first vs)))))
        (when goal
          (let ((is `(= (logand insn ,(insn-mask insn)) ,(insn-match insn)))
                (always (equal (cdr goal) '(:leaf 1))))
            ;; the goal's value is one that is kept, and gen.lisp writes it as any other
            (push (gen-emitter fn insn (mapcar (lambda (v) (list (first v) (second v) (mapcar (lambda (w) (if (member (car (car w)) '(:branch :jump-reg)) (cons '(:keep 0) (cdr w)) w)) (third v)) (fourth v))) vs)) defs)
            (push `(,is (,fn insn emit)) emits)
            (push `(,is ,(cond ((eq (car (car goal)) :jump-reg) 3) (always 1) (t 2))) kinds)
            (when (some (lambda (v) (find :gpr (third v) :key #'caar)) vs) (push is links))
            (when (eq (car (car goal)) :branch)
              (push `(,is (let ((isel::pc *rec-insn-pc*) ,@(loop for (f pos width) in (insn-fields insn) collect `(,f (ldb (byte ,width ,pos) insn))))
                            (declare (type u64 isel::pc) (ignorable isel::pc ,@(mapcar #'first (insn-fields insn))))
                            (logand (wrap 32 ,(second (car goal))) #xFFC)))
                    targets))))))
    `(progn ,@(reverse defs)
            (defun rsp-spu-branch (insn emit) (declare (type u32 insn)) (cond ,@emits (t nil)))
            (defun rsp-spu-branch-kind (insn) (declare (type u32 insn)) (cond ,@kinds (t 0)))
            (defun rsp-spu-branch-target (insn) (declare (type u32 insn)) (cond ,@targets (t 0)))
            (defun rsp-spu-links-p (insn) (declare (type u32 insn)) (or ,@links nil)))))
(define-rsp-spu-branches isa.mips::rsp)
(define-rec-spu-steps rsp-spu isa.mips::rsp)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +rsp-spu-cop0+ #xF00)
  (defparameter *rsp-spu-cop0*
    '((isa.mips:rsp-cop0-read (0) (1) (2) (3) (4) (5) (6) (8) (9) (10) (11) (13) (14) (15))
      (isa.mips:rsp-cop0-write (0 #x1FF8) (1 #xFFFFF8)))
    "((function (number [mask]) ...) ...): the COP0 registers that are only words while the RSP runs, at +RSP-SPU-COP0+ + 4 n
     of the state's page: the caller fills all of them before a run, and takes those that are written back after it, of
     which a write keeps the bits of MASK. Every other access does something, or changes by itself as the clock, 12, and is
     the caller's. Which do is the devices' fact and moves to their registers' description (#4210, DEVREG-READ-CHANGES-P and
     DEVREG-PLAIN-STORE)"))

(defmacro define-rsp-spu-cop0 (isa)
  "the emitters of ISA's instructions that call a function of *RSP-SPU-COP0*, for its numbers alone"
  (let ((defs nil))
    (dolist (i (isa-insn-list isa))
      (let ((writes (isel::guest-writes i (isel::guest-assumptions i))))
        (loop for (f . numbers) in *rsp-spu-cop0*
              do (let ((call (cdr (assoc (list :effect f) writes :test #'equal))) (to (find-if (lambda (w) (and (consp (car w)) (eq (caar w) :reg))) writes)) (fn (intern (format nil "RSP-SPU/~A" (symbol-name (insn-name i))) :rec)))
                   (when call
                     (push (insn-name i) *rsp-spu-plain*)
                     (push `(defun ,fn (insn emit)
                              (declare (type u32 insn))
                              (let ,(loop for (field pos width) in (insn-fields i) collect `(,field (ldb (byte ,width ,pos) insn)))
                                (declare (ignorable ,@(mapcar #'first (insn-fields i))))
                                (let ((n ,(second call)) (g ,(if to (second (car to)) (second (spu-subform :reg (third call))))))
                                  (declare (type u32 n g))
                                  (cond ((not (logbitp n ,(loop for (k) in numbers sum (ash 1 k)))) nil)
                                        (emit
                                         (rec-begin-insn)
                                         ,(if to
                                              `(when (/= g 0)
                                                 (let ((r (rec-gpr-want g)))
                                                   (declare (type u8 r))
                                                   (when (= r +no-reg+) (setq r (rec-temp)))
                                                   (rec-spu-ctx 4 1 r (+ +rsp-spu-cop0+ (* 4 n)))
                                                   (rec-gpr-out g r)))
                                              `(let ((r (rec-temp)))
                                                 (declare (type u8 r))
                                                 (rec-mov-imm r (case n ,@(loop for (k mask) in numbers collect (list k mask)) (t 0)))
                                                 (rec-spu (spuw and :rt r :ra r :rb (rec-gpr-in g)))
                                                 (rec-spu-ctx 4 0 r (+ +rsp-spu-cop0+ (* 4 n)))))
                                         t)
                                        (t (rec-need-temps 2) (rec-count g) t)))))
                           defs))))))
    `(progn ,@(reverse defs))))
(define-rsp-spu-cop0 isa.mips::rsp)

(defmacro define-rsp-spu-native (isa)
  "(rsp-spu-native insn emit): the emitter of the word INSN, nil when it has none or that takes it not"
  `(defun rsp-spu-native (insn emit)
     (declare (type u32 insn))
     (cond ,@(loop for i in (isa-insn-list isa) for fn = (find (format nil "RSP-SPU/~A" (symbol-name (insn-name i))) (append (mapcar (lambda (n) (intern (format nil "RSP-SPU/~A" (symbol-name n)) :rec)) *rsp-spu-plain*) *rsp-spu-steps*)
                                                               :key #'symbol-name :test #'string=)
                   when fn collect `((= (logand insn ,(insn-mask i)) ,(insn-match i)) (,fn insn emit)))
           (t nil))))
(define-rsp-spu-native isa.mips::rsp)

(defmacro define-rsp-spu-goes-on (isa)
  "(rsp-spu-goes-on-p insn): does the instruction after INSN run next, whoever runs INSN: it is no branch and raises nothing"
  `(defun rsp-spu-goes-on-p (insn)
     (declare (type u32 insn))
     (and (= (rsp-spu-branch-kind insn) 0)
          (not (or ,@(loop for i in (isa-insn-list isa)
                           when (assoc '(:effect raise) (isel::guest-writes i (isel::guest-assumptions i)) :test #'equal)
                             collect `(= (logand insn ,(insn-mask i)) ,(insn-match i))))))))
(define-rsp-spu-goes-on isa.mips::rsp)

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

;;; ---- a program --------------------------------------------------------------------------------------------------
;;;
;;; One content of IMEM as one program, which grows where the RSP goes. It is a piece of guest memory that the caller
;;; gives, at least +RSP-SPU-HEAD+ bytes and what follows:
;;;
;;;   0      the words of the head: +RSP-SPU-USED+ ... below; then a bit for each word of IMEM that the program was made
;;;          from, and one for each 8 bytes of the state that it reaches
;;;   256    IMEM's words, right where that bit is set
;;;   4352   the image of the local store from +SPU-PROGRAM+ on: the table of the code's address for each word of IMEM,
;;;          0 for none, then the code, up to the address that the word +RSP-SPU-USED+ has
;;;
;;; The program holds as long as each of its words is in IMEM (RSP-SPU-HOLDS-P). It runs with all shuffle tables at
;;; +RSP-SPU-TABLES+ of the local store (RSP-SPU-TABLES), which are the same for every program, and is entered at
;;; +RSP-SPU-ENTRY+ wherever the state's pc is. It returns as a block does, for one reason more: +SPU-STOP-NO-CODE+,
;;; nothing is written for the pc yet, and RSP-SPU-PIECE writes it.
;;;
;;; The hand-over: the way in begins with SYNC, so that nothing which the SPU fetched before the caller's last transfer
;;; is run. A caller has only to be done with the transfer before it enters; that is no one's habit to keep.
;;;
;;; Each block takes its instructions off what is left before it does anything, and where that is too few puts them back
;;; and stops at its begin: so the RSP stops at the same instruction whoever runs it, the caller doing the rest.
;;; A branch and its slot are one unit. What runs is what was given less what is left.
;;;
;;; Where the program is full, a pc may stay without code: the caller then makes its steps until there is some again
;;; (RSP-SPU-CODE), or an instruction is its own anyway.
;;;
;;; A block runs whole or not at all. Where too few are left the caller makes the steps, and is then in the middle of a
;;; block (RSP-SPU-INSIDE-P): it goes on until it is not, a block's length at most. A piece from there would be the rest of
;;; that block once more, for each instruction where a turn may end. Only where the program itself has jumped into the
;;; middle of a block, reason +SPU-STOP-NO-CODE+ after some instructions, is a piece from there one that comes back.

(defconstant +rsp-spu-head+ 4352)
(defconstant +rsp-spu-used+ 0)      ; the local store address behind the code
(defconstant +rsp-spu-room+ 4)      ; the local store address that it may reach
(defconstant +rsp-spu-pieces+ 8)    ; how often it grew
(defconstant +rsp-spu-blocks+ 12)
(defconstant +rsp-spu-insns+ 16)    ; the RSP's instructions in its blocks
(defconstant +rsp-spu-loads+ 20)    ; quadwords of the state that its code loads, and stores: registers kept over blocks
(defconstant +rsp-spu-stores+ 24)   ; would take one load and one store for each that is reached (+RSP-SPU-REACHED+)
(defconstant +rsp-spu-full+ 28)     ; blocks left out for want of room
(defconstant +rsp-spu-made-of+ 64)
(defconstant +rsp-spu-reached+ 192)
(defconstant +rsp-spu-words+ 256)
(defconstant +rsp-spu-entry+ #x4000)
(defconstant +rsp-spu-tables+ #x2C000)

;; registers of the SPU's that the program holds from its way in on; no map gives them a role
(defconstant +rsp-spu-left+ 100)
(defconstant +rsp-spu-given+ 101)
(defconstant +rsp-spu-pc+ 102)
(defconstant +rsp-spu-reason+ 103)
(defconstant +rsp-spu-t0+ 104)
(defconstant +rsp-spu-t1+ 105)

(declaim (type (simple-array u8 (1024)) *rsp-spu-leader*) (type (simple-array u32 (4096)) *rsp-spu-fix*) (type u32 *rsp-spu-nfix* *rsp-spu-p* *rsp-spu-dispatch* *rsp-spu-stop*))
(defparameter *rsp-spu-leader* (make-array 1024 :element-type '(unsigned-byte 8) :initial-element 0)
  "of each word of IMEM in the piece being written: 1 a block begins here, 2 and what follows it is known")
(defparameter *rsp-spu-fix* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "the piece's branches to places of the RSP's: the branch's local store address, the place")
(defparameter *rsp-spu-nfix* 0)
(defparameter *rsp-spu-p* 0 "the program being written")
(defparameter *rsp-spu-dispatch* 0 "the local store address of the way to the code for the pc in its register")
(defparameter *rsp-spu-stop* 0 "of the way out, the pc and the reason in theirs")

(defmacro rsp-spu-head (at) `(mem-read 32 (+ *rsp-spu-p* ,at)))
(defun rsp-spu-head-set (at v) (declare (type u32 at v)) (mem-write 32 (+ *rsp-spu-p* at) v) nil)
(defun rsp-spu-head-add (at v) (declare (type u32 at v)) (rsp-spu-head-set at (wrap 32 (+ (rsp-spu-head at) v))))
(defun rsp-spu-image (ls) "where the program has the local store's address LS" (declare (type u32 ls)) (wrap 32 (+ *rsp-spu-p* +rsp-spu-head+ (- ls +spu-program+))))
(defun rsp-spu-code (pc) "the address of the code for IMEM's word at PC, 0: none" (declare (type u32 pc)) (mem-read 32 (rsp-spu-image (+ +spu-program+ (logand pc #xFFC)))))

(defun rsp-spu-made-of (pc)
  "the program is made of IMEM's word at PC"
  (declare (type u32 pc))
  (let* ((k (ash (logand pc #xFFC) -2)) (at (+ +rsp-spu-made-of+ (* 4 (ash k -5)))))
    (declare (type u32 k at))
    (rsp-spu-head-set at (logior (rsp-spu-head at) (wrap 32 (ash 1 (logand k 31)))))
    (rsp-spu-head-set (+ +rsp-spu-words+ (* 4 k)) (rsp-spu-word pc)))
  nil)

(defun rsp-spu-inside-p (program pc)
  "is PC in PROGRAM only as a part of a block that begins before it, or the caller's instruction at its end"
  (declare (type u32 program pc))
  (setq *rsp-spu-p* program)
  (let ((i (ash (logand pc #xFFC) -2)))
    (and (= (rsp-spu-code pc) 0) (logbitp (logand i 31) (rsp-spu-head (+ +rsp-spu-made-of+ (* 4 (ash i -5))))))))

(defun rsp-spu-holds-p (program)
  "is each word that PROGRAM was made of in IMEM as it was"
  (declare (type u32 program))
  (setq *rsp-spu-p* program)
  (dotimes (i 32 t)
    (let ((bits (rsp-spu-head (+ +rsp-spu-made-of+ (* 4 i)))))
      (declare (type u32 bits))
      (when (/= bits 0)
        (dotimes (b 32)
          (when (and (logbitp b bits) (/= (rsp-spu-head (+ +rsp-spu-words+ (* 128 i) (* 4 b))) (rsp-spu-word (+ (* 128 i) (* 4 b)))))
            (return-from rsp-spu-holds-p nil)))))))

(defun rsp-spu-tables (to)
  "the shuffle tables, for +RSP-SPU-TABLES+ of the local store, to guest memory at TO -> their bytes"
  (declare (type u32 to))
  (dotimes (i (ash (length *rec-spu-tables*) -2))
    (let ((w 0))
      (declare (type u32 w))
      (dotimes (k 4) (setq w (logior (wrap 32 (ash w 8)) (aref *rec-spu-tables* (+ (* 4 i) k)))))
      (mem-write 32 (+ to (* 4 i)) w)))
  (length *rec-spu-tables*))

;;; ---- writing at the program's end

(defun rsp-spu-here () "the local store address of the next instruction" (wrap 32 (+ *rec-spu-at* *rec-pos*)))
(defmacro rsp-spu-to (ls) "the field of a relative branch from here to LS" `(logand (ash (- (the (signed-byte 32) ,ls) (the (signed-byte 32) (rsp-spu-here))) -2) #xFFFF))

(defun rsp-spu-open ()
  "code comes, at the program's end"
  (setq *rec-pos* 0 *rec-dirty* 0 *rec-npool* 0 *rec-nfix* 0 *rec-spu-ntable* 0 *rec-spu-at* (rsp-spu-head +rsp-spu-used+))
  nil)

(defun rsp-spu-close ()
  "it stands: a multiple of 16 bytes goes to the program's end"
  (rec-pool-pad)
  (dotimes (i (ash *rec-pos* -2))
    (let ((w 0))
      (declare (type u32 w))
      (dotimes (k 4) (setq w (logior (wrap 32 (ash w 8)) (aref *rec-code* (+ (* 4 i) k)))))
      (mem-write 32 (rsp-spu-image (+ *rec-spu-at* (* 4 i))) w)))
  (rsp-spu-head-set +rsp-spu-used+ (rsp-spu-here))
  nil)

(defun rsp-spu-go (pc)
  "a branch to the code for PC, or with a register's number in the high half on its not being 0; told where at the piece's end"
  (declare (type u32 pc))
  (let ((r (ash pc -16)))
    (declare (type u32 r))
    (setf (aref *rsp-spu-fix* (* 2 *rsp-spu-nfix*)) (rsp-spu-here) (aref *rsp-spu-fix* (+ (* 2 *rsp-spu-nfix*) 1)) (logand pc #xFFC))
    (setq *rsp-spu-nfix* (+ *rsp-spu-nfix* 1))
    (rec-spu (if (= r 0) (spuw br :i16 0) (spuw brnz :rt r :i16 0))))
  nil)

(defun rsp-spu-leave-at (pc reason)
  "out, the RSP's next instruction at PC, for REASON"
  (declare (type u32 pc reason))
  (rec-spu (spuw ila :rt +rsp-spu-pc+ :i18 (logand pc #xFFC)))
  (rec-spu (spuw il :rt +rsp-spu-reason+ :i16 reason))
  (rec-spu (spuw br :i16 (rsp-spu-to *rsp-spu-stop*)))
  nil)

(defun rsp-spu-begin (program)
  "PROGRAM is the one being written"
  (declare (type u32 program))
  (setq *rsp-spu-p* program *rsp-spu-stop* +rsp-spu-entry+ *rsp-spu-dispatch* 0)
  nil)

(defun rsp-spu-ways ()
  "the ways out, to the code for a pc, and in: the program's first code"
  ;; in, at +RSP-SPU-ENTRY+: a branch, as what it goes to is behind the others
  (rsp-spu-open)
  (rec-spu (spuw sync))
  (let ((in *rec-pos*) (none 0))
    (declare (type u32 in none))
    (rec-spu (spuw br :i16 0))
    ;; out
    (setq *rsp-spu-stop* (rsp-spu-here))
    (rec-spu-ctx 4 0 +rsp-spu-pc+ (rsp-spu-pc :pc))
    ;; as a step leaves them: the two after the pc are the instruction after it
    (rec-spu (spuw ai :rt +rsp-spu-t0+ :ra +rsp-spu-pc+ :i10 4))
    (rec-mov-imm +rsp-spu-t1+ #xFFC)
    (rec-spu (spuw and :rt +rsp-spu-t0+ :ra +rsp-spu-t0+ :rb +rsp-spu-t1+))
    (rec-spu-ctx 4 0 +rsp-spu-t0+ (rsp-spu-pc :npc))
    (rec-spu-ctx 4 0 +rsp-spu-t0+ (rsp-spu-pc :nnpc))
    (rec-spu-ctx 4 0 +rsp-spu-reason+ (rsp-spu-line 1))
    (rec-spu (spuw sf :rt +rsp-spu-t0+ :ra +rsp-spu-left+ :rb +rsp-spu-given+))
    (rec-spu-ctx 4 0 +rsp-spu-t0+ (rsp-spu-line 2))
    (rec-spu (spuw bi :ra 0))
    ;; in: what is left, and the pc
    (let ((w (logior (spuw br :i16 0) (ash (logand (ash (- *rec-pos* in) -2) #xFFFF) 7))))
      (declare (type u32 w))
      (dotimes (k 4) (setf (aref *rec-code* (+ in k)) (ldb (byte 8 (- 24 (* 8 k))) w))))
    (rec-spu-ctx 4 1 +rsp-spu-left+ (rsp-spu-line 0))
    (rec-mov +rsp-spu-given+ +rsp-spu-left+)
    (rec-spu-ctx 4 1 +rsp-spu-pc+ (rsp-spu-pc :pc))
    ;; to the code for the pc
    (setq *rsp-spu-dispatch* (rsp-spu-here))
    (rec-mov-imm +rsp-spu-t1+ #xFFC)
    (rec-spu (spuw and :rt +rsp-spu-pc+ :ra +rsp-spu-pc+ :rb +rsp-spu-t1+))
    (rec-mov-imm +rsp-spu-t0+ +spu-program+)
    (rec-spu (spuw lqx :rt +rsp-spu-t1+ :ra +rsp-spu-t0+ :rb +rsp-spu-pc+))
    (rec-spu (spuw rotqby :rt +rsp-spu-t1+ :ra +rsp-spu-t1+ :rb +rsp-spu-pc+))
    (setq none *rec-pos*)
    (rec-spu (spuw brz :rt +rsp-spu-t1+ :i16 2))
    (rec-spu (spuw bi :ra +rsp-spu-t1+))
    (rec-spu (spuw il :rt +rsp-spu-reason+ :i16 +spu-stop-no-code+))
    (rec-spu (spuw br :i16 (rsp-spu-to *rsp-spu-stop*))))
  (rsp-spu-close)
  nil)

(defun rsp-spu-program (at room)
  "an empty program at AT, in ROOM bytes of guest memory -> 1, or 0 when that is too little"
  (declare (type u32 at room))
  (when (< room (+ +rsp-spu-head+ 8192)) (return-from rsp-spu-program 0))
  (rsp-spu-begin at)
  (dotimes (i (ash (+ +rsp-spu-head+ 4096) -2)) (mem-write 32 (+ at (* 4 i)) 0))
  (rsp-spu-head-set +rsp-spu-used+ +rsp-spu-entry+)
  (rsp-spu-head-set +rsp-spu-room+ (min +rsp-spu-tables+ (+ +spu-program+ (- room +rsp-spu-head+))))
  (rsp-spu-start)
  (rsp-spu-ways)
  ;; where they are, for the pieces that follow
  (rsp-spu-head-set 32 *rsp-spu-dispatch*)
  (rsp-spu-head-set 36 *rsp-spu-stop*)
  1)

;;; ---- a piece

(defun rsp-spu-unit (pc)
  "what is at PC: 0 one for the caller, 1 an instruction, else a branch with a slot that can be written: RSP-SPU-BRANCH-KIND's + 1"
  (declare (type u32 pc))
  (let* ((w (rsp-spu-word pc)) (kind 0))
    (declare (type u32 w kind))
    (setq *rec-insn-pc* (logand pc #xFFC) kind (rsp-spu-branch-kind w))
    (cond ((= kind 0) (if (rsp-spu-native w nil) 1 0))
          ((not (rsp-spu-branch w nil)) 0)
          (t (let ((slot (rsp-spu-word (+ pc 4))))
               (declare (type u32 slot))
               (setq *rec-insn-pc* (logand (+ pc 4) #xFFC))
               (if (and (= (rsp-spu-branch-kind slot) 0) (rsp-spu-native slot nil)) (+ kind 1) 0))))))

(defun rsp-spu-scan (pc)
  "the piece from PC on: where blocks begin, along what runs next and along the branches"
  (declare (type u32 pc))
  (dotimes (i 1024) (setf (aref *rsp-spu-leader* i) 0))
  (setf (aref *rsp-spu-leader* (ash (logand pc #xFFC) -2)) 1)
  (let ((again t))
    (loop
      (setq again nil)
      (dotimes (i 1024)
        (when (= (aref *rsp-spu-leader* i) 1)
          (setf (aref *rsp-spu-leader* i) 2)
          (when (= (rsp-spu-code (* 4 i)) 0)
            (setq again t)
            (let ((at (* 4 i)) (n 0))
              (declare (type u32 at n))
              (loop
                (let ((u (rsp-spu-unit at)))
                  (declare (type u32 u))
                  (when (= u 0)
                    ;; the caller's: it comes back behind it
                    (when (rsp-spu-goes-on-p (rsp-spu-word at)) (rsp-spu-leads (+ at 4)))
                    (return))
                  (when (> u 1)
                    (let ((w (rsp-spu-word at)))
                      (declare (type u32 w))
                      (setq *rec-insn-pc* at)
                      (when (< u 4) (rsp-spu-leads (rsp-spu-branch-target w)))
                      ;; behind it: where a condition does not hold, and where a call comes back to
                      (when (or (= u 3) (rsp-spu-links-p w)) (rsp-spu-leads (+ at 8))))
                    (return))
                  (setq at (logand (+ at 4) #xFFC) n (+ n 1))
                  (when (rsp-spu-begins-p at) (return))
                  ;; one that is long is two
                  (when (>= n (- +rsp-spu-most+ 2)) (rsp-spu-leads at) (return))))))))
      (unless again (return))))
  nil)

(defun rsp-spu-begins-p (pc)
  "does a block begin at PC, in this piece or in the program so far"
  (declare (type u32 pc))
  (or (/= (aref *rsp-spu-leader* (ash (logand pc #xFFC) -2)) 0) (/= (rsp-spu-code pc) 0)))

(defun rsp-spu-leads (pc)
  (declare (type u32 pc))
  (let ((i (ash (logand pc #xFFC) -2))) (when (= (aref *rsp-spu-leader* i) 0) (setf (aref *rsp-spu-leader* i) 1)))
  nil)

(defun rsp-spu-block (pc)
  "the block at PC to the program's end -> 1, or 0 when there is no room"
  (declare (type u32 pc))
  (let ((at pc) (n 0) (unit 0) (plain 0) (short 0) (kept 0) (branches *rsp-spu-nfix*))
    (declare (type u32 at n unit plain short kept branches))
    (rsp-spu-start)
    (setq *rec-spu-loads* 0 *rec-spu-stores* 0)
    (loop
      (setq *rec-insn-index* n unit (rsp-spu-unit at))
      (when (/= unit 1) (return))
      (setq n (+ n 1) at (logand (+ at 4) #xFFC))
      (when (or (rsp-spu-begins-p at) (>= n (- +rsp-spu-most+ 2))) (return)))
    (setq plain n)
    (when (> unit 1) (setq n (+ n 2)))
    (rsp-spu-open)
    (when (> n 0)
      (rec-spu (spuw ai :rt +rsp-spu-left+ :ra +rsp-spu-left+ :i10 (- 1024 n)))
      (rec-spu (spuw cgti :rt +rsp-spu-t0+ :ra +rsp-spu-left+ :i10 1023))
      (setq short *rec-pos*)
      (rec-spu (spuw brz :rt +rsp-spu-t0+ :i16 0))
      (rec-choose-hot)
      (rec-load-hot-entry)
      (dotimes (i plain)
        (setq *rec-insn-pc* (logand (+ pc (* 4 i)) #xFFC) *rec-insn-index* i)
        (rsp-spu-native (rsp-spu-word *rec-insn-pc*) t))
      (when (> unit 1)
        (setq *rec-insn-pc* at *rec-insn-index* plain)
        (rsp-spu-branch (rsp-spu-word at) t)
        (setq kept (aref *rec-kept* 0) *rec-insn-pc* (logand (+ at 4) #xFFC) *rec-insn-index* (+ plain 1))
        (rsp-spu-native (rsp-spu-word *rec-insn-pc*) t))
      (setq *rec-reserved* 0)
      (rec-flush-dirty))
    (case unit
      (0 (rsp-spu-leave-at at +spu-stop-caller+))
      (1 (rsp-spu-go at))
      (2 (setq *rec-insn-pc* at) (rsp-spu-go (rsp-spu-branch-target (rsp-spu-word at))))
      (3 (setq *rec-insn-pc* at)
         (rsp-spu-go (logior (ash kept 16) (rsp-spu-branch-target (rsp-spu-word at))))
         (rsp-spu-go (logand (+ at 8) #xFFC)))
      (t (rec-mov +rsp-spu-pc+ kept)
         (rec-spu (spuw br :i16 (rsp-spu-to *rsp-spu-dispatch*)))))
    (when (> n 0)
      ;; too few are left: they go back, and nothing has happened
      (rec-pool-patch short *rec-pos* 0)
      (rec-spu (spuw ai :rt +rsp-spu-left+ :ra +rsp-spu-left+ :i10 n))
      (rsp-spu-leave-at pc +spu-stop-left+))
    (rec-pool-flush)
    ;; 16 bytes for each branch of the piece that may need a way of its own, and those behind this block
    (when (> (+ (rsp-spu-here) 64 (* 16 (+ *rsp-spu-nfix* 2))) (rsp-spu-head +rsp-spu-room+))
      (setq *rsp-spu-nfix* branches)
      (return-from rsp-spu-block 0))
    (mem-write 32 (rsp-spu-image (+ +spu-program+ pc)) *rec-spu-at*)
    (rsp-spu-close)
    (dotimes (i (+ n (if (= unit 0) 1 0))) (rsp-spu-made-of (+ pc (* 4 i))))
    ;; (a branch that is the caller's may be so for its slot)
    (when (and (= unit 0) (/= (rsp-spu-branch-kind (rsp-spu-word at)) 0)) (rsp-spu-made-of (+ at 4)))
    (rsp-spu-head-add +rsp-spu-blocks+ 1) (rsp-spu-head-add +rsp-spu-insns+ n)
    (rsp-spu-head-add +rsp-spu-loads+ *rec-spu-loads*) (rsp-spu-head-add +rsp-spu-stores+ *rec-spu-stores*)
    1))

(defun rsp-spu-tie ()
  "each branch of the piece to its code, or where there is none to a way that asks the table when it runs"
  (dotimes (i *rsp-spu-nfix*)
    (let* ((from (aref *rsp-spu-fix* (* 2 i))) (pc (aref *rsp-spu-fix* (+ (* 2 i) 1))) (to (rsp-spu-code pc)))
      (declare (type u32 from pc to))
      (when (= to 0)
        (rsp-spu-open)
        (setq to *rec-spu-at*)
        (rec-spu (spuw ila :rt +rsp-spu-pc+ :i18 pc))
        (rec-spu (spuw br :i16 (rsp-spu-to *rsp-spu-dispatch*)))
        (rsp-spu-close))
      (mem-write 32 (rsp-spu-image from) (logior (mem-read 32 (rsp-spu-image from)) (ash (logand (ash (- (the (signed-byte 32) to) (the (signed-byte 32) from)) -2) #xFFFF) 7)))))
  (setq *rsp-spu-nfix* 0)
  nil)

(defun rsp-spu-piece (program pc)
  "write what the RSP reaches from PC on and PROGRAM does not have yet, behind what it has -> the local store addresses
   that are new, first and past the last; the table before them has changed too. 0 and 0: there was no room, or it is there"
  (declare (type u32 program pc))
  (rsp-spu-begin program)
  (setq *rsp-spu-dispatch* (rsp-spu-head 32) *rsp-spu-stop* (rsp-spu-head 36) *rsp-spu-nfix* 0 *rec-spu-tables-at* +rsp-spu-tables+)
  (dotimes (i 8) (setf (aref *rec-spu-reached* i) 0))
  (let ((first (rsp-spu-head +rsp-spu-used+)))
    (declare (type u32 first))
    (rsp-spu-start)
    (rsp-spu-scan pc)
    ;; the one asked for before the others: it is the one that runs, whatever room there is
    (when (= (rsp-spu-code pc) 0) (when (= (rsp-spu-block (logand pc #xFFC)) 0) (rsp-spu-head-add +rsp-spu-full+ 1)))
    (dotimes (i 1024)
      (when (and (/= (aref *rsp-spu-leader* i) 0) (= (rsp-spu-code (* 4 i)) 0))
        (when (= (rsp-spu-block (* 4 i)) 0) (rsp-spu-head-add +rsp-spu-full+ 1))))
    (rsp-spu-tie)
    (setq *rec-spu-tables-at* 0)
    (dotimes (i 8)
      (let ((v (aref *rec-spu-reached* i)) (at (+ +rsp-spu-reached+ (* 8 i))))
        (declare (type u64 v) (type u32 at))
        (rsp-spu-head-set at (logior (rsp-spu-head at) (wrap 32 (ash v -32))))
        (rsp-spu-head-set (+ at 4) (logior (rsp-spu-head (+ at 4)) (wrap 32 v)))))
    (if (= first (rsp-spu-head +rsp-spu-used+))
        (values 0 0)
        (progn (rsp-spu-head-add +rsp-spu-pieces+ 1) (values first (rsp-spu-head +rsp-spu-used+))))))

;;; ---- who runs them ----------------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rsp-spu-reached ()
    "((from . to) ...): what of the state's page an instruction of the RSP reads or writes, COP0's words, and the caller's line"
    (let ((names nil) (files (core::find-regs 'isa.mips::rsp)))
      (labels ((note (f) (when f (pushnew f names)))
               (walk (x)
                 (cond ((consp x)
                        (case (car x)
                          (:reg (note (core::regs-file 'isa.mips::rsp 'gpr)))
                          (:rf (note (core::regs-file 'isa.mips::rsp (second x)))))
                        (walk (car x)) (walk (cdr x)))
                       ((and x (symbolp x)) (note (find x files :key #'core::rf-slot))))))
        (dolist (i (isa-insn-list 'isa.mips::rsp)) (walk (isel::guest-writes i (isel::guest-assumptions i)))))
      (append (loop for f in names
                    collect (multiple-value-bind (at bytes) (spu-slot (core::rf-slot f)) (cons (- at +spu-state+) (+ (- at +spu-state+) (* bytes (or (core::rf-count f) 1))))))
              (loop for key in '(:pc :npc :nnpc)
                    collect (multiple-value-bind (at bytes) (spu-slot (car (getf (find-control 'isa.mips::rsp) key))) (cons (- at +spu-state+) (+ (- at +spu-state+) bytes))))
              (list (cons +rsp-spu-cop0+ (+ +rsp-spu-cop0+ 64)) (cons (- +spu-line+ +spu-state+) (+ (- +spu-line+ +spu-state+) 16)))))))

;; COPY brings code or tables to the local store: from, how many bytes, to. RUN brings DMEM and the state, enters the
;; program, says that it begins to write, and takes them back
(defmacro define-rsp-spu-jobs (enter)
  `(define-spu-jobs rsp-spu-jobs
     :at #x3F000 :own #x3F800 :given (data state line) :wait :line :queue line :mark (line 128)
     :kinds ((copy (:get (:word 3) (:word 1) (:word 2)))
             (run (:get 0 data #x1000) (:get ,+spu-state+ state (:ranges ,@(rsp-spu-reached))) (:enter ,(eval enter))
                  (:begin (line 256)) (:put 0 data #x1000) (:put ,+spu-state+ state (:ranges ,@(rsp-spu-reached))))
             (end (:leave #x102)))))
(define-rsp-spu-jobs +rsp-spu-entry+)
