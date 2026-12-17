;;;; analysis.lisp - generic analyses of a description that a selection calls, its own analysis given as functions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The parts of a width analysis that belong to no pair and no ISA: the bits a register of a file holds
;;;; (FILE-VALUE-WIDTH), the registers narrower than their places (NARROW-REGISTERS), an invariant that every
;;;; instruction's writes keep (WRITES-KEEP-WIDTHS-P), the widths that a declaration of the state gives
;;;; (STATE-INT-FIELDS, STATE-READ-WIDTH) or a call's (DECLARED-CALL-WIDTH), the bounds of a quotient and a
;;;; remainder (QUOTIENT-REMAINDER-WIDTH), a choice read arm by arm under its test's facts (WIDTH-BY-ARMS,
;;;; ZERO-TEST-FACTS), a left shift's fold (ASH-WIDE-FOLD), and a table of tables that a later analysis
;;;; shares with an earlier one (SUB-TABLE). The analysis of a value itself (its width, the ranges a test
;;;; gives) is the caller's (isel's UWIDTH, CONST-RANGE, TEST-RANGES): each function here takes it as an
;;;; argument, so that core loads first and names no ISA.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun file-value-width (isa f)
    "the bits a register of file F of ISA holds as every write gives it (DEFREGS: set-reg's value is already of
     the file's width): its width, a model's form ((model-value :xlen)) resolved for ISA's model; its slot's
     storage when the width is no number"
    (let* ((wf (rf-width f))
           (m (and (consp wf) (eq (car wf) 'model-value) (isa-model isa nil)))
           (w (if m (getf (find-model m) (second wf)) wf)))
      (if (integerp w) w (rf-storage f))))

  (defun narrow-registers (isa)
    "((file . width) ...): ISA's GPR file and its registers of a file of one (DEFREGS) whose width
     (FILE-VALUE-WIDTH) is below their :storage (32 bits in places of 64)"
    (loop for f in (find-regs isa nil)
          for w = (and (rf-storage f) (or (eq (rf-role f) :gpr) (null (rf-count f))) (file-value-width isa f))
          when (and (integerp w) (< w (rf-storage f)))
            collect (cons f w)))

  (defun writes-keep-widths-p (insns within limit width)
    "true when each write (place . value) of each of INSNS to a place that LIMIT bounds (place -> bits, or nil)
     has a value of at most that many bits (WIDTH: value -> bits, or nil; a value :unknown has none): an
     induction over the instructions, which holds for all of them or for none. WITHIN (insn fn) calls FN on
     INSN's writes in INSN's context (its fields' widths), and returns what FN returns"
    (dolist (i insns t)
      (unless (funcall within i
                       (lambda (writes)
                         (every (lambda (x)
                                  (let ((l (funcall limit (car x))))
                                    (or (null l)
                                        (let ((u (and (not (eq (cdr x) :unknown)) (funcall width (cdr x)))))
                                          (and u (<= u l))))))
                                writes)))
        (return nil))))

  (defun state-int-fields (isa)
    "((accessor slot . bits) ...): the integer fields of ISA's state struct that no DEFREGS file and no
     DEFCONTROL place (PC, NPC) names, SLOT the struct's own slot name, BITS its type's: a register the
     description keeps as a plain field"
    (let* ((info (find-isa isa)) (st (and info (isa-state info)))
           (ctrl (find-control isa nil))
           (taken (append (mapcar #'rf-slot (find-regs isa nil))
                          (and ctrl (loop for k in '(:pc :npc)
                                          for f = (getf ctrl k)
                                          when (consp f) collect (car f))))))
      (and st
           (loop for (name type) in (struct-slot-specs st)
                 for bits = (int-type-bits type)
                 for acc = (find-symbol (concatenate 'string (symbol-name st) "-" (symbol-name name))
                                        (symbol-package st))
                 when (and bits acc (not (member acc taken)))
                   collect (list* acc name bits)))))

  (defun state-array-element-bits (isa acc)
    "the bits of an element of ISA's state slot whose accessor is ACC, an array its initform makes with an
     integer :element-type ((make-array 32 :element-type '(unsigned-byte 32))); nil else"
    (let* ((info (find-isa isa)) (st (and info (isa-state info))))
      (when st
        (dolist (s #+ctil (get st '%struct-slots)
                   #-ctil (mapcar (lambda (d) (list (clos:slot-definition-name d) (clos:slot-definition-initform d)))
                                  (clos:class-slots (find-class st)))
                   nil)
          (let ((a (find-symbol (concatenate 'string (symbol-name st) "-" (symbol-name (first s))) (symbol-package st)))
                (init (second s)))
            (when (eq a acc)
              (return
                (and (consp init) (eq (car init) 'make-array)
                     (let ((et (getf (cddr init) :element-type)))
                       (and (consp et) (eq (car et) 'quote) (int-type-bits (second et))))))))))))

  (defun state-read-width (isa x fields)
    "the bits of X, a read of ISA's state the description keeps outside DEFREGS, by its declaration: (ACC
     CPU) of an integer slot (FIELDS, STATE-INT-FIELDS' entries or the caller's of the same form), or
     (aref (ACC CPU) i) of an array slot (STATE-ARRAY-ELEMENT-BITS); nil for anything else"
    (cond ((and (consp x) (symbolp (car x)) (= (length x) 2) (symbolp (second x)))
           (cddr (assoc (car x) fields)))
          ((and (consp x) (eq (car x) 'aref) (= (length x) 3) (consp (second x)) (= (length (second x)) 2)
                (symbolp (car (second x))) (symbolp (second (second x))))
           (state-array-element-bits isa (car (second x))))))

  (defun declared-call-width (x)
    "the bits of X, a call whose declaration gives its result's width: a DEFCALL's result bits, or a bus
     read's (DEFBUS: :bus-read-bits on its name, a machine's own definition of it too); nil for any other"
    (and (consp x) (symbolp (car x)) (car x)
         (let ((info (find-call (car x))))
           (or (and info (call-result-bits info))
               (let ((n (get (car x) :bus-read-bits))) (and (integerp n) n))))))

  (defun remainder-divisor (a p)
    "B when P is (* (truncate A B) B) or (* B (truncate A B)), so that (- A P) is A's remainder by B; else nil"
    (and (consp p) (eq (car p) '*) (= (length p) 3)
         (let* ((q (find-if (lambda (y) (and (consp y) (eq (car y) 'truncate) (= (length y) 3) (equal (second y) a)))
                            (cdr p)))
                (other (and q (if (eq q (second p)) (third p) (second p)))))
           (and q (equal other (third q)) other))))

  (defun quotient-remainder-width (x width low)
    "the bits of X, a quotient or a remainder of values never negative (WIDTH: x -> its bits as such a value,
     or nil): (truncate a b) no wider than a, where b is not 0 by the low end of its range (LOW: x -> it, or
     nil; at 0 TRUNCATE has no value, and a prover's division gives one of its own); the spelling
     (- a (* (truncate a b) b)) of the same a and b, either order of the product, below b. Nil for another X"
    (cond ((and (consp x) (eq (car x) 'truncate) (= (length x) 3) (funcall width (third x))
                (let ((lo (funcall low (third x)))) (and lo (>= lo 1))))
           (funcall width (second x)))
          ((and (consp x) (eq (car x) '-) (= (length x) 3) (remainder-divisor (second x) (third x))
                (funcall width (second x)))
           (funcall width (remainder-divisor (second x) (third x))))))

  (defun zero-test-facts (test truth width)
    "((x 1)) when TEST is (= x 0) or (= 0 x), false (TRUTH nil), and WIDTH (x -> bits, or nil) says x is never
     negative: x is then at least 1 (a divisor that the else arm of its zero test reads); else nil. A fact of
     a scan's arms alone (WIDTH-BY-ARMS): a lower bound with no upper one, in the facts every cover reads, can
     make a rewrite loop"
    (and (not truth) (consp test) (eq (car test) '=) (= (length test) 3)
         (let ((x (cond ((eql (third test) 0) (second test)) ((eql (second test) 0) (third test)))))
           (and (consp x) (funcall width x) (list (list* x 1 nil))))))

  (defun width-by-arms (x width assume)
    "WIDTH of X (x -> bits, or nil), each arm of a choice (if test a b) in it read under what its test says
     there: ASSUME (test truth facts fn) calls FN with TEST's facts at TRUTH and FACTS (ZERO-TEST-FACTS') in
     effect. The larger of the arms' bounds, nil where an arm has none"
    (if (and (consp x) (eq (car x) 'if) (= (length x) 4))
        (let ((a (funcall assume (second x) t nil (lambda () (width-by-arms (third x) width assume))))
              (b (funcall assume (second x) nil (zero-test-facts (second x) nil width)
                          (lambda () (width-by-arms (fourth x) width assume)))))
          (and a b (max a b)))
        (funcall width x)))

  (defun ash-of-wide-p (x n count-ok)
    "is X (ash (wrap m y) k) or (ash (sext m y) k), m >= N, k a count no value of which is negative (a number
     at least 0, or a value COUNT-OK, k -> true or nil, says is never negative)? Its low N bits are (ash y k)'s"
    (and (consp x) (eq (car x) 'ash) (= (length x) 3)
         (consp (second x)) (member (car (second x)) '(wrap sext)) (= (length (second x)) 3)
         (integerp (second (second x))) (>= (second (second x)) n)
         (let ((k (third x)))
           (if (integerp k) (>= k 0) (and (funcall count-ok k) t)))))

  (defun ash-wide-fold (x count-ok)
    "X with each (wrap n (ash (wrap m y) k)) or (sext n ...) of ASH-OF-WIDE-P (m >= n, k never negative by
     COUNT-OK) as (wrap n (ash y k)): the low n bits of a left shift read only the low n bits of what it
     shifts. Not a rewrite to apply always: a host with no narrow shift reads the operand's width from the
     inner wrap, so a selection covers this spelling beside X and keeps the cheaper plan"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (member (car x) '(wrap sext)) (= (length x) 3) (integerp (second x))
                (ash-of-wide-p (third x) (second x) count-ok))
           (list (car x) (second x) (list 'ash (ash-wide-fold (third (second (third x))) count-ok) (third (third x)))))
          (t (cons (car x) (mapcar (lambda (y) (ash-wide-fold y count-ok)) (cdr x))))))

  (defun sub-table (table key test)
    "TABLE's entry for KEY, a hash table of TEST that is made and kept there when TABLE has none: a memo of
     memos, which a later analysis shares with an earlier one"
    (or (gethash key table) (setf (gethash key table) (make-hash-table :test test))))
)
