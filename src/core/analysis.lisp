;;;; analysis.lisp - generic analyses of a description that a selection calls, its own analysis given as functions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The parts of a width analysis that belong to no pair and no ISA: the bits a register of a file holds
;;;; (FILE-VALUE-WIDTH), the registers narrower than their places (NARROW-REGISTERS), an invariant that every
;;;; instruction's writes keep (WRITES-KEEP-WIDTHS-P), the widths that a declaration of the state gives
;;;; (STATE-INT-FIELDS, STATE-READ-WIDTH) or a call's (DECLARED-CALL-WIDTH), the bounds of a quotient and a
;;;; remainder (QUOTIENT-REMAINDER-WIDTH), and a choice read arm by arm under its test's facts (WIDTH-BY-ARMS,
;;;; ZERO-TEST-FACTS). The analysis of a value itself (its width, the ranges a test gives) is the caller's
;;;; (isel's UWIDTH, CONST-RANGE, TEST-RANGES): each function here takes it as an argument, so that core loads
;;;; first and names no ISA.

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

  (defun test-ranges (test truth)
    "-> ((expr lo . hi) ...): what TEST being true (TRUTH) or false says of each expression it
     compares with a constant, through AND, OR and NOT (symexec writes (and p q) as (if p q nil)
     and (or p q) as (if p t q) or (if p p q))"
    (cond ((atom test) nil)
          ((and (eq (car test) 'if) (= (length test) 4))
           (destructuring-bind (p q r) (cdr test)
             (cond ((and (null r) truth) (append (test-ranges p t) (test-ranges q t)))
                   ((and (or (eq q t) (equal q p)) (not truth)) (append (test-ranges p nil) (test-ranges r nil)))
                   (t nil))))
          ((eq (car test) 'and) (and truth (loop for c in (cdr test) append (test-ranges c t))))
          ((eq (car test) 'or) (and (not truth) (loop for c in (cdr test) append (test-ranges c nil))))
          ((eq (car test) 'not) (test-ranges (second test) (not truth)))
          ((and (member (car test) '(> < >= <= =)) (= (length test) 3))
           (destructuring-bind (op a b) test
             ;; the constant on the right; with it on the left the comparison reads the other way
             (when (and (integerp a) (not (integerp b)))
               (psetq a b b a op (case op (> '<) (< '>) (>= '<=) (<= '>=) (t op))))
             (let ((eff (if truth op (case op (> '<=) (< '>=) (>= '<) (<= '>) (t nil)))))
               (cond ((and (integerp b) (consp a))
                      (case eff
                        (> (list (list* a (1+ b) nil)))
                        (>= (list (list* a b nil)))
                        (< (list (list* a nil (1- b))))
                        (<= (list (list* a nil b)))
                        (= (list (list* a b b)))
                        (t nil)))
                     ((and (member eff '(< <=))
                           (consp b) (eq (car b) '-) (= (length b) 3) (integerp (second b)))
                      (let* ((n (second b)) (x (third b))
                             (hi (if (eq eff '<) (1- n) n)))
                        (list (list* (list '+ x a) nil hi)
                              (list* (list '+ a x) nil hi))))
                     (t nil)))))
          (t nil)))

  (defun signed-bitwise-range (args range)
    "-> (values lo hi) for two's-complement bitwise ops over ARGS when all operands are bounded by RANGE"
    (let ((k 0))
      (dolist (a args (values (- (ash 1 k)) (1- (ash 1 k))))
        (multiple-value-bind (l h) (funcall range a)
          (unless l (return nil))
          (setq k (max k (integer-length (if (< l 0) (- -1 l) l))
                       (integer-length (if (< h 0) (- -1 h) h))))))))

  (defun signed64-range-p (x range)
    "T when X's RANGE fits within signed 64-bit two's complement [-2^63, 2^63 - 1]"
    (multiple-value-bind (lo hi) (funcall range x)
      (and lo hi (>= lo (- (ash 1 63))) (< hi (ash 1 63)))))

  (defun signed64-vocabulary-alternatives (expr uwidth simp range)
    "target-neutral :i64 core-vocabulary identities over bounded signed values, clamps,
     wrapped multi-arg arithmetic/logic, negated flags, and bit-tests"
    (let ((out nil))
      (when (consp expr)
        (cond
          ((and (eq (car expr) 'saturate) (= (length expr) 4)
                (integerp (second expr)) (integerp (third expr)))
           (let ((lo (second expr)) (hi (third expr)) (x (fourth expr)))
             (push `(if (< ,x ,lo) ,lo (if (> ,x ,hi) ,hi ,x)) out)))
          ((and (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (<= 1 (second expr) 64)
                (consp (third expr)) (eq (car (third expr)) 'saturate) (= (length (third expr)) 4)
                (integerp (second (third expr))) (integerp (third (third expr))))
           (let* ((w (second expr)) (s (third expr)) (lo (second s)) (hi (third s)) (x (fourth s)))
             (push `(wrap ,w (if (< ,x ,lo) ,(ldb (byte w 0) lo) (if (> ,x ,hi) ,(ldb (byte w 0) hi) ,x))) out)))
          ((and (eq (car expr) 'wrap) (eql (second expr) 64) (= (length expr) 3)
                (consp (third expr)) (member (car (third expr)) '(+ - * logand logior logxor))
                (cdddr (third expr)))
           (let* ((inner (third expr)) (op (car inner)) (args (cdr inner)))
             (push `(wrap 64 (,op (wrap 64 (,op ,(first args) ,(second args))) ,@(cddr args))) out)
             (when (member op '(+ * logand logior logxor))
               (push `(wrap 64 (,op ,(first args) (wrap 64 (,op ,@(cdr args))))) out))))
          ((and (eq (car expr) 'wrap) (eql (second expr) 64) (= (length expr) 3)
                (consp (third expr)) (eq (car (third expr)) 'ash) (= (length (third expr)) 3))
           (let ((a (second (third expr))) (c (third (third expr))))
             (when (and (null (funcall uwidth a))
                        (not (and (consp a) (eq (car a) 'sext) (eql (second a) 64)))
                        (or (and (integerp c) (< -64 c 0))
                            (and (consp c) (eq (car c) '-) (= (length c) 2)
                                 (integerp (second c)) (< 0 (second c) 64)))
                        (signed64-range-p a range))
               (push `(wrap 64 (ash (sext 64 (wrap 64 ,a)) ,c)) out))))
          ((and (member (car expr) '(< <= > >=)) (= (length expr) 3)
                (signed64-range-p (second expr) range) (signed64-range-p (third expr) range))
           (flet ((s64 (v)
                    (cond ((and (consp v) (eq (car v) 'sext) (eql (second v) 64)) v)
                          ((and (integerp v) (<= (- (ash 1 31)) v (1- (ash 1 31)))) v)
                          (t `(sext 64 (wrap 64 ,v))))))
             (let ((a (s64 (second expr))) (b (s64 (third expr))))
               (unless (and (eq a (second expr)) (eq b (third expr)))
                 (push `(,(car expr) ,a ,b) out)))))
          ((and (member (car expr) '(= /=)) (= (length expr) 3)
                (or (null (funcall uwidth (second expr))) (null (funcall uwidth (third expr))))
                (signed64-range-p (second expr) range) (signed64-range-p (third expr) range))
           (let ((a (if (funcall uwidth (second expr)) (second expr) (funcall simp `(wrap 64 ,(second expr)))))
                 (b (if (funcall uwidth (third expr)) (third expr) (funcall simp `(wrap 64 ,(third expr))))))
             (unless (and (eq a (second expr)) (eq b (third expr)))
               (push `(,(car expr) ,a ,b) out))))
          ((and (eq (car expr) 'if) (= (length expr) 4)
                (null (funcall uwidth expr))
                (signed64-range-p (third expr) range) (signed64-range-p (fourth expr) range))
           (push `(wrap 64 (if ,(second expr)
                               ,(funcall simp `(wrap 64 ,(third expr)))
                               ,(funcall simp `(wrap 64 ,(fourth expr)))))
                 out))
          ((and (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr))
                (eq (car (second expr)) 'not) (= (length (second expr)) 2))
           (push `(if ,(second (second expr)) 0 1) out)
           (push `(logxor (b2i ,(second (second expr))) 1) out))
          ((and (eq (car expr) 'bit-at) (= (length expr) 3) (integerp (third expr)) (<= 0 (third expr) 63)
                (null (funcall uwidth (second expr))))
           (push `(bit-at (wrap 64 ,(second expr)) ,(third expr)) out))))
      out))
)
