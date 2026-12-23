;;;; asm.lisp - assembling SM53 words and programs from named fields, and a listing of a word (tests, harnesses).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The test programs of SM53 are ours, made from the encodings of
;;;; gen/enc.lisp (no program of a game, no captured word):
;;;;
;;;;   (sm53-assemble 'iadd-r :rd 3 :ra 1 :rb 2)
;;;;
;;;; is ISA-ENCODE with the guard PT (pred 7) where the fields give no pred,
;;;; and the condition code's test T (cc-test 15) where the encoding has
;;;; one and the fields give none, a MOV's mask 15, and PT for each other predicate
;;;; not given. The encodings with no guard
;;;; (*SM53-UNGUARDED*, flow.lisp) get 0 in bits 16-19, as Mesa writes them
;;;; ([MESAGM107] emitInsn).
;;;;
;;;;   (sm53-program '((mov32i :rd 1 :imm32 5) loop (iadd32i :rd 1 :ra 1 :imm32 1)
;;;;                   (bra :target (:to loop))) :code #x10000)
;;;;
;;;; lays out a program's code: a scheduling word first and at every fourth
;;;; word from it (exec.lisp), then the instructions in order. A symbol in
;;;; the list is a label of the next instruction. A field's value (:to
;;;; LABEL) is the label's place: for TARGET its offset in bytes from the
;;;; next instruction (24 bits), for ADDR its address less the program
;;;; region (REGION), else its address. It returns the words, a vector, and
;;;; the labels with their addresses, an alist. A scheduling word is
;;;; +SM53-SCHED-WORD+: the hardware's issue hints are not described.
;;;;
;;;; A program for a GPU needs the hints. With :SCHED T the code is whole
;;;; bundles (NOPs fill the last) and each scheduling word is made from its
;;;; three instructions, whose items may give, beside their fields, :STALL
;;;; (the cycles before the next issue, 15), :WR-BAR and :RD-BAR (the
;;;; barrier 0-5 that falls when the result is written, or the sources are
;;;; read; 7 none) and :WAIT (a mask of barriers to wait for): 4 bits, a
;;;; yield bit, 3, 3, 6 and 4 bits of register reuse, 21 an instruction
;;;; (the control words of [MESAGM107]; run on a GTX 1050, nvrm_sm61_hw).
;;;;
;;;; SM53-DISASSEMBLE names a word's instruction and lists its nonzero
;;;; fields; it is for people, not a format another tool reads.

(in-package :isa.nvsass)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +sm53-sched-word+ 0)

  (defun sm53-field-p (name field)
    (find field (insn-fields (find name (isa-insn-list 'sm53) :key #'insn-name)) :key #'first
          :test #'string=))

  (defun sm53-assemble (name &rest fields)
    "the word of instruction NAME with FIELDS (a plist of the encoding's field names as keywords), with the
     defaults of the header"
    (let ((name (or (find-symbol (symbol-name name) :isa.nvsass) name))
          (f (copy-list fields)))
      (when (and (sm53-field-p name "PRED") (eq (getf f :pred :none) :none))
        (setf (getf f :pred) (if (member name *sm53-unguarded*) 0 7)))
      (when (and (sm53-field-p name "CC-TEST") (eq (getf f :cc-test :none) :none))
        (setf (getf f :cc-test) 15))
      (when (and (sm53-field-p name "MASK") (eq (getf f :mask :none) :none))
        (setf (getf f :mask) 15))
      (dolist (p '(:pred-d :pred-dn :pred-s :pred-a :pred-b :pred-c))
        (when (and (sm53-field-p name (symbol-name p)) (eq (getf f p :none) :none))
          (setf (getf f p) 7)))
      (apply #'isa-encode 'sm53 name f)))

  (defun sm53-layout (n)
    "the word index of the Nth instruction of a program (a scheduling word before each three)"
    (+ n (floor n 3) 1))

  (defun sm53-sched-bits (item)
    "the 21 bits of ITEM's hints (:STALL, :WR-BAR, :RD-BAR, :WAIT) in its scheduling word"
    (let ((f (cdr item)))
      (logior (getf f :stall 15) (ash (getf f :wr-bar 7) 5) (ash (getf f :rd-bar 7) 8) (ash (getf f :wait 0) 11))))

  (defun sm53-item-fields (item)
    "ITEM's fields without its scheduling hints"
    (loop for (k v) on (cdr item) by #'cddr
          unless (member k '(:stall :wr-bar :rd-bar :wait)) append (list k v)))

  (defun sm53-card-check (item)
    "why a card draws nothing by ITEM, with no error, or nil: an IPA that names a register in a field that it does not
use. RB is W in mode 1 alone, RC an offset that no program here has (seen on a GTX 1050: either one is enough)"
    (when (string= (symbol-name (car item)) "IPA")
      (let ((f (cdr item)))
        (cond ((/= (getf f :rc 0) 255) "IPA's RC has to be 255 for a card")
              ((and (/= (getf f :mode 0) 1) (/= (getf f :rb 0) 255)) "IPA's RB has to be 255 for a card but in mode 1")))))

  (defun sm53-program (items &key (code 0) (region 0) sched)
    "ITEMS laid out at CODE (see the header): the words and the labels"
    (when sched
      (dolist (it items)
        (let ((why (and (consp it) (sm53-card-check it)))) (when why (error "sm53-program: ~A: ~S" why it))))
      (setq items (append items (loop repeat (mod (- (count-if #'consp items)) 3) collect (list 'nop)))))
    (let ((labels nil) (insns nil) (n 0))
      (dolist (it items)
        (if (symbolp it)
            (push (cons it (+ code (* 8 (sm53-layout n)))) labels)
            (progn (push (cons (+ code (* 8 (sm53-layout n))) it) insns) (incf n))))
      (setf insns (nreverse insns))
      (let ((words (make-array (if (= n 0) 1 (+ (sm53-layout (- n 1)) 1)) :initial-element +sm53-sched-word+)))
        (dolist (x insns)
          (let* ((pc (car x)) (name (cadr x)) (fields (sm53-item-fields (cdr x))) (k (floor (- pc code) 8)))
            (when sched
              (setf (aref words (* 4 (floor k 4)))
                    (logior (aref words (* 4 (floor k 4))) (ash (sm53-sched-bits (cdr x)) (* 21 (- (mod k 4) 1))))))
            (loop for (k v) on fields by #'cddr
                  when (and (consp v) (eq (car v) :to))
                    do (let ((at (or (cdr (assoc (second v) labels))
                                     (error "sm53-program: no label ~S" (second v)))))
                         (setf (getf fields k)
                               (case k
                                 (:target (ldb (byte 24 0) (- at (+ pc 8))))
                                 (:addr (ldb (byte 32 0) (- at region)))
                                 (t at)))))
            (setf (aref words (floor (- pc code) 8)) (apply #'sm53-assemble name fields))))
        (values words (reverse labels)))))

  (defun sm53-disassemble (word)
    "WORD as text: its instruction's name and its nonzero fields (core's ISA-LISTING)"
    (isa-listing 'sm53 word)))
