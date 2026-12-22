;;;; guest-a32.lisp - AArch32's semantics as isel reads them, in both roles: the state, the condition, the IT block.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What every pair of src/isa/a32 shares, as a guest (a32x86.lisp) and as
;;;; a host (a32.lisp: the tiles of the host model): one description, read
;;;; one way (src/isel/files.cmake loads it first for each). An
;;;; instruction's body is read with its condition holding (A32's cond field
;;;; AL; a Thumb branch's own, A32-COND-PASSED-CANON) and the IT state a
;;;; static value (A32-STATIC-VIEW: 0 outside an IT block); its registers
;;;; are 32 bits (A32-UWIDTH-LEAF); its state's registers are slots
;;;; (*A32-SLOTS*, A32-STATE-VIEW).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(a32-writes a32-isas a32-pc-len *a32-slots* itstate a32-canon a32-static-view a32-uwidth-leaf
            a32-cond-field a32-own-cond-p a32-field-widths a32-state-view a32-readers a32-sym
            a32-live-mask a32-write-contract a32-it-written a32-cond-plans a32-rec-tables))

  (defparameter *a32-isas* '(isa.a32::a32 isa.a32::t32 isa.a32::t16)
    "the three instruction sets of the AArch32 state")

  (defun a32-isas () *a32-isas*)

  (defun a32-pc-len (insn)
    (isa-insn-bytes (insn-isa insn)))

  (defparameter *a32-slots*
    '((cpsr . 32) (npc . 32) (fpscr . 32) (tpidrurw . 32) (tpidruro . 32) (idle . 32))
    "the AArch32 state's registers plans read ((:slot name) leaves) and write
     ((:slot name width) targets), with their widths (src/isa/a32/state.lisp)")

  (defparameter *a32-readers*
    '("ARM-R" "ARM-CPSR" "ARM-PC" "ARM-NPC" "ARM-EXC" "ARM-D" "ARM-FPSCR" "ARM-TPIDRURW" "ARM-TPIDRURO"
      "ARM-EXCL-ON" "ARM-EXCL-ADDR" "ARM-EXCL-SIZE" "ARM-EXCL-VALUE" "ARM-IDLE")
    "the state struct's readers (those the build has): calls to them are values (symexec)")

  (defun a32-readers ()
    (remove nil (mapcar (lambda (n) (find-symbol n :isa.a32)) *a32-readers*)))

  (defun a32-sym (name) (find-symbol name :isa.a32))

  (defun a32-uwidth-leaf (x)
    "the width of a leaf: a guest register 32 bits, a slot its width, a field
     its own (the PowerPC's rules for the rest, PPU-UWIDTH-LEAF)"
    (cond ((and (consp x) (eq (car x) :reg)) 32)
          ((a32-d-file-p x) 64)
          ((and (consp x) (eq (car x) :slot)) (cdr (assoc (second x) *a32-slots*)))
          (t (static-uwidth-leaf x *a32-slots* 32))))

  ;; ---- the state as the plans name it ----------------------------------------------

  (defun a32-norm-slot (name)
    "the *A32-SLOTS* name of register file NAME (any package), or nil"
    (car (find (symbol-name name) *a32-slots* :key (lambda (s) (symbol-name (car s))) :test #'string=)))

  (defun a32-slot-of (form)
    "the slot (a name of *A32-SLOTS*, or PC) that FORM, (arm-<slot> cpu),
     reads; else nil"
    (when (and (consp form) (symbolp (car form)) (= (length form) 2) (eq (second form) (a32-sym "CPU")))
      (let ((n (symbol-name (car form))))
        (when (and (> (length n) 4) (string= (subseq n 0 4) "ARM-"))
          (let ((slot (subseq n 4)))
            (if (string= slot "PC")
                'pc
                (find slot (mapcar #'car *a32-slots*) :key #'symbol-name :test #'string=)))))))

  (defun a32-field-of (place)
    "-> slot, width and position of PLACE, (:flag F f) of a slot register; else nil"
    (let ((slot (and (consp place) (eq (car place) :flag) (a32-norm-slot (second place)))))
      (when slot
        (multiple-value-bind (width pos) (field-position 'isa.a32::a32 place)
          (values slot width pos)))))

  (defparameter *a32-live-fields* '("N" "Z" "C" "V" "Q" "GE")
    "the CPSR's fields a block's liveness follows: the flags, which only
     instructions read and write. The mode, T and IT bits are the
     translator's own state, never left out")

  (defun a32-live-mask ()
    "the CPSR's bits of *A32-LIVE-FIELDS*, from the CPSR's declaration"
    (let ((m 0))
      (dolist (f *a32-live-fields* m)
        (multiple-value-bind (width pos) (field-position 'isa.a32::a32 (list :flag :cpsr (intern f :keyword)))
          (setq m (logior m (ash (- (ash 1 width) 1) pos)))))))

  (defun a32-write-contract (target)
    "the contract under which a block may leave the write to TARGET out
     (*WRITE-CONTRACT*): a field of the CPSR within A32-LIVE-MASK, dead;
     nil for any other place"
    (when (and (consp target) (eq (car target) :field) (eq (second target) 'cpsr))
      (let ((mask (ash (- (ash 1 (fourth target)) 1) (third target))))
        (when (= (logand mask (lognot (a32-live-mask))) 0)
          (list 'dead-fields 'cpsr mask)))))

  (defun a32-d-file-p (x)
    "is X a D register, (:rf d n)?"
    (and (consp x) (eq (car x) :rf) (string= (symbol-name (second x)) "D") (cddr x) t))

  (defparameter *a32-files* '(isa.a32::d)
    "the AArch32 state's register files plans read ((:rf d n) leaves) and write ((:rf d n) targets)")

  (defparameter *a32-max-writes* 8
    "the most writes (registers, state slots, stores) of an instruction the
     search takes (A32-EFFECTS): a load of a register list writes each
     register under a test of its bit, at an address the bits before it
     choose, and the choices of sixteen bits are not searched")

  (defparameter *a32-trap-place* '(:trap)
    "the place SYMEXEC writes an instruction's trap conditions to (*TRAP-PLACE*), and the plans' target")

  (defun a32-state-view (x)
    "X with the guest state it reads as plan leaves: (:rf cpsr) as (:slot
     cpsr), a field of it its bits; a D register (:fpr n); (arm-pc cpu) as
     PC, the instruction's address, known when it is translated"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (eq (car x) :rf) (null (cddr x)) (a32-norm-slot (second x)))
           (list :slot (a32-norm-slot (second x))))
          ((a32-field-of x)
           (multiple-value-bind (slot width pos) (a32-field-of x)
             (if (= width 1) `(bit-at (:slot ,slot) ,pos) `(bit-field (:slot ,slot) ,pos ,width))))
          ((a32-slot-of x)
           (let ((s (a32-slot-of x))) (if (eq s 'pc) 'pc (list :slot s))))
          (t (cons (car x) (mapcar #'a32-state-view (cdr x))))))


  ;; ---- the static state: the condition and the IT block -------------------------------

  (defun a32-it-field-p (x name)
    (and (consp x) (eq (car x) :flag) (string= (symbol-name (second x)) "CPSR")
         (string= (symbol-name (third x)) name)))

  (defun a32-cond-field (insn)
    "INSN's cond field (A32's, a Thumb branch's own), or nil"
    (first (find "COND" (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test #'string=)))

  (defun a32-static-view (x cond itstate)
    "X, a canonical body, with the static values in: the field COND (a
     symbol, or nil) AL, the reads of ITSTATE (the CPSR's IT bits) the value
     ITSTATE; the writes of the IT bits stay places"
    (labels ((walk (x)
               (cond ((and cond (eq x cond)) 14)
                     ((atom x) x)
                     ((eq (car x) 'quote) x)
                     ((a32-it-field-p x "IT-HI") (ash itstate -2))
                     ((a32-it-field-p x "IT-LO") (logand itstate 3))
                     ((eq (car x) 'setf)
                      (cons 'setf (loop for (p v) on (cdr x) by #'cddr append (list p (walk v)))))
                     ;; an operator is no field
                     ((symbolp (car x)) (cons (car x) (mapcar #'walk (cdr x))))
                     (t (mapcar #'walk x)))))
      (walk x)))

  (defun a32-own-cond-p (insn)
    "is INSN's cond field its own condition, a Thumb branch's (B<c>'s T1 and
     T3: (:own-cond t), src/isa/a32/defa.lisp), not A32's?"
    (and (a32-cond-field insn) (not (eq (insn-isa insn) 'isa.a32::a32))))

  (defun a32-cond-passed-canon (insn)
    "the canonical body of INSN, a Thumb branch with a condition of its own,
     with that condition holding: each (condition-holds cond) of its body
     true, the field left for its other reads"
    (let ((*isa-context* (insn-isa insn))
          (test (list (a32-sym "CONDITION-HOLDS") (a32-cond-field insn))))
      (canon-insn-word insn (mapcar #'canon (subst t test (insn-body insn) :test #'equal)))))

  (defvar *a32-canon* (make-hash-table :test 'equal) "(name isa itstate) -> A32-CANON")

  (defun a32-canon (insn itstate)
    "INSN's canonical body (INSN-CANON) with its condition holding (A32's
     cond field AL; a Thumb branch's own, A32-COND-PASSED-CANON) and ITSTATE
     the value ITSTATE (A32-STATIC-VIEW)"
    (let ((k (list (insn-name insn) (insn-isa insn) itstate)))
      (or (gethash k *a32-canon*)
          (setf (gethash k *a32-canon*)
                (if (a32-own-cond-p insn)
                    (a32-static-view (a32-cond-passed-canon insn) nil itstate)
                    (a32-static-view (insn-canon insn) (a32-cond-field insn) itstate))))))

  (defun a32-field-widths (insn)
    (list* (cons 'pc 32) (cons 'itstate 8) (mapcar (lambda (f) (cons (first f) (third f))) (insn-fields insn))))

  (defun a32-writes (insn assume itstate)
    "what INSN writes (symexec of A32-CANON under ITSTATE) under the field
     values ASSUME, latest first, the state's readers pure, a test that
     raises a write of the trap conditions' place (A32-EFFECTS)"
    (let ((*pure-fns* (a32-readers)) (*assume* assume) (*trap-place* *a32-trap-place*))
      (symexec (a32-canon insn itstate))))

  (defun a32-default-npc (insn)
    `(wrap 32 (+ (,(a32-sym "ARM-PC") ,(a32-sym "CPU")) ,(a32-pc-len insn))))

  (defun a32-it-written (insn)
    "the ITSTATE INSN writes, an expression of its fields (IT), or nil: the
     recompiler follows the IT block with it"
    (guest-predicate-carried-written (insn-isa insn) insn))

  (defun a32-cond-plans (host)
    "for each condition c of 0 to 13: (c cost plan expr), PLAN covering EXPR, (b2i
     (condition-holds c)) (state.lisp: a test of the CPSR's N Z C V) on HOST"
    (guest-predicate-plans 'isa.a32::a32 (if (keywordp host) (isel-host host) host)))

  (defun a32-ends-block-p (insn)
    "may INSN write the next pc (a branch, a write of R15)? Its code then
     ends a block"
    (labels ((walk (x) (cond ((atom x) (and (symbolp x) (string= (symbol-name x) "ARM-NPC")))
                             ((eq (car x) 'quote) nil)
                             (t (or (walk (car x)) (walk (cdr x)))))))
      (walk (insn-canon insn))))

  (defun a32-rec-tables ()
    "(ends it) for the recompiler: ENDS the names of the instructions that
     end a block, by ISA ((isa name ...) ...); IT ((name . expr) ...) the
     T16 instructions that write ITSTATE, an expression of their fields"
    (list (loop for isa in *a32-isas*
                collect (cons isa (loop for i in (isa-insn-list isa)
                                        when (a32-ends-block-p i) collect (insn-name i))))
          (loop for i in (isa-insn-list 'isa.a32::t16)
                for w = (a32-it-written i)
                when w collect (cons (insn-name i) w)))))
