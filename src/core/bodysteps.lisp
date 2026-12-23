;;;; bodysteps.lisp - a rule's body in whole numbers as steps on 32 bits: each step a row of a table, with the ranges it needs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pixel's rule says what a manual says, in whole numbers: (min (ash (+ (* a ea) (* b eb)) -4) 31). A machine that
;;;; works on 32 bits has to be told where a sum is cut, which shift keeps a sign and which comparison is a signed one.
;;;; That follows from the operands' ranges, which the rule's owner knows: a channel is 0 to 31, a register of 11 bits
;;;; with a sign -1024 to 1023.
;;;;
;;;;   (body-steps x ranges)     X's low 32 bits as such steps; RANGES ((operand lo hi) ...), an operand of a negative
;;;;                             LO held as 32 bits in two's complement; nil when a step has no rule (*BODY-WHY*)
;;;;
;;;; Two tables say all of it. *BODY-WORDS* writes a word of core's vocabulary (MIN, SATU, LDB ...) in simpler ones, in
;;;; whole numbers. *BODY-RULES* gives a form its step: the first row whose operands are in the ranges it asks for. The
;;;; range of a form is the caller's to know (*BODY-RANGE*, a search's CONST-RANGE), with what the tests around it say
;;;; (TEST-RANGES).
;;;;
;;;; An operand of a row is the low 32 bits of a whole number, and a step's bits are its value's low 32: so the steps of
;;;; a body compose, and a row is proved alone, on all values of the ranges it asks for (bodyplan.lisp). A row that asks
;;;; for none (:ANY) reads low bits alone; its proof has operands of 40 bits, and that wider ones are no different follows
;;;; from what +, -, *, ASH to the left and the bitwise words are, not from the proof.
;;;;
;;;; A body is right only where the caller's ranges are: a range that is too narrow gives a wrong step, and no proof of a
;;;; row can see it.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(body-steps body-bounds body-expand body-value body-widths body-row-operands *body-rules* *body-words* *body-why* *body-range*))

  (defparameter *body-words*
    '(((1+ a) (+ a 1)) ((1- a) (- a 1))
      ((min a b) (if (< b a) b a)) ((max a b) (if (< a b) b a))
      ((abs a) (if (< a 0) (- a) a))
      ((sext :w a) (- (logxor (logand a (mask w)) (top w)) (top w))))
    "((word operand ...) form): the word in simpler ones, equal on every whole number; :W a width below 32, (mask w)
     its W ones and (top w) its highest bit alone. SEXT is here because its macro is a choice, and this is none; the
     other macros of core's words (SATU, WRAP, BIT-AT ...) are read as they open")

  (defparameter *body-rules*
    '(((+ a b) (wrap 32 (+ a b)) :any :any)
      ((- a) (wrap 32 (- 0 a)) :any)
      ((- a b) (wrap 32 (- a b)) :any :any)
      ((* a b) (wrap 32 (* a b)) :any :any)
      ((lognot a) (wrap 32 (lognot a)) :any)
      ((logand a b) (logand a b) :any :any)
      ((logior a b) (logior a b) :any :any)
      ((logxor a b) (logxor a b) :any :any)
      ;; the count's five bits named: a kind's shift by 32 and more has no value
      ((ash a (- b)) (ash a (- (logand b 31))) :unsigned :count)
      ((ash a (- b)) (wrap 32 (ash (sext 32 a) (- (logand b 31)))) :signed :count)
      ((ash a b) (wrap 32 (ash a (logand b 31))) :any :count)
      ((floor a b) (floor a b) :unsigned :divisor)
      ((truncate a b) (floor a b) :unsigned :divisor)
      ((truncate a b) (wrap 32 (truncate (sext 32 a) (sext 32 b))) :signed :divisor)
      ((mod a b) (mod a b) :unsigned :divisor)
      ((= a b) (b2i (= a b)) :unsigned :unsigned)
      ((= a b) (b2i (= a b)) :signed :signed)
      ((/= a b) (b2i (/= a b)) :unsigned :unsigned)
      ((/= a b) (b2i (/= a b)) :signed :signed)
      ((< a b) (b2i (< a b)) :unsigned :unsigned)
      ((< a b) (b2i (< (sext 32 a) (sext 32 b))) :signed :signed)
      ((<= a b) (b2i (<= a b)) :unsigned :unsigned)
      ((<= a b) (b2i (<= (sext 32 a) (sext 32 b))) :signed :signed)
      ((> a b) (b2i (< b a)) :unsigned :unsigned)
      ((> a b) (b2i (< (sext 32 b) (sext 32 a))) :signed :signed)
      ((>= a b) (b2i (<= b a)) :unsigned :unsigned)
      ((>= a b) (b2i (<= (sext 32 b) (sext 32 a))) :signed :signed))
    "((form operand ...) step class ...): FORM's low 32 bits, or a test's bit, as STEP on its operands' 32 bits, where
     each operand is of its CLASS (*BODY-CLASSES*); :ANY needs no range, only the low bits are read")

  (defvar *body-lane* 32 "the bits of a step's result: 32, or 16 where a host has twice the lanes for it (BODY-STEPS' third argument)")

  (defun body-class (class)
    "-> lo, hi: the values an operand of CLASS may have in a lane of *BODY-LANE* bits"
    (let ((n (ash 1 *body-lane*)))
      (ecase class (:unsigned (values 0 (1- n))) (:signed (values (- (ash n -1)) (1- (ash n -1)))) (:count (values 0 (1- *body-lane*)))
                   (:divisor (values 1 (1- (ash n -1)))))))

  (defun body-lane-rules ()
    "*BODY-RULES* for lanes of *BODY-LANE* bits: the table is written for 32, and says 31 for a lane's highest bit"
    (labels ((lane (x) (cond ((consp x) (cons (lane (car x)) (lane (cdr x)))) ((eql x 32) *body-lane*) ((eql x 31) (1- *body-lane*)) (t x))))
      (if (= *body-lane* 32) *body-rules* (lane *body-rules*))))

  (defun body-value (a class)
    "the whole number that the lane A stands for in an operand of CLASS; of :ANY, one of 8 bits more with A its low ones and
     (body-above a) the rest"
    (case class (:any `(sext ,(+ *body-lane* 8) (logior ,a (ash ,(body-above a) ,*body-lane*)))) (:signed `(sext ,*body-lane* ,a)) (t a)))

  (defun body-above (a) "the name of what :ANY's operand A has above its 32 bits" (intern (format nil "~A-ABOVE" a) :core))

  (defun body-row-operands (form)
    "the operands of a row's FORM, in their order; (- b) is a shift's count to the right"
    (mapcar (lambda (x) (if (consp x) (second x) x)) (cdr form)))

  (defun body-widths (form w)
    "FORM with (mask w) and (top w) of :W's value W as numbers"
    (cond ((atom form) (if (eq form :w) w form))
          ((eq (car form) 'mask) (1- (ash 1 w)))
          ((eq (car form) 'top) (ash 1 (1- w)))
          (t (mapcar (lambda (x) (body-widths x w)) form))))

  ;; ---- a body

  (defvar *body-range* nil "(x facts) -> lo, hi of the whole number X, or nil; FACTS ((form lo . hi) ...) hold where X stands")
  (defvar *body-facts* nil "what the tests around the form being read say (TEST-RANGES), and the operands' ranges")
  (defvar *body-memo* nil "form -> its steps where *BODY-FACTS* hold, so that a form read twice is one form")
  (defmacro with-body-facts (facts &body body)
    `(let ((*body-facts* ,facts) (*body-memo* (make-hash-table :test 'eq))) ,@body))
  (defvar *body-why* nil "why the last body has no steps: the form, and its operands' ranges")

  (defun body-refuse (x &rest ranges)
    (setq *body-why* (list* x ranges))
    (throw 'body-steps nil))

  (defun body-fold (y)
    "the form Y with its constants put together: a choice that is made already takes its arm"
    (let ((args (cdr y)))
      (cond ((eq (car y) 'if) (case (second y) ((t) (third y)) ((nil) (fourth y)) (t y)))
            ((eq (car y) 'not) (case (second y) ((t) nil) ((nil) t) (t y)))
            ((member (car y) '(and or))
             (let ((rest (remove (eq (car y) 'and) args)))
               (cond ((member (eq (car y) 'or) rest) (eq (car y) 'or))
                     ((null rest) (eq (car y) 'and))
                     (t (if (cdr rest) (cons (car y) rest) (car rest))))))
            ;; a shift by a choice: a choice of shifts, each by its constant
            ((and (eq (car y) 'ash) (consp (third y)) (eq (car (third y)) 'if))
             (destructuring-bind (test p q) (cdr (third y))
               `(if ,test ,(body-fold `(ash ,(second y) ,p)) ,(body-fold `(ash ,(second y) ,q)))))
            ((not (every #'integerp args)) y)
            ((member (car y) '(+ - * ash logand logior logxor lognot = /= < <= > >=)) (apply (car y) args))
            ((and (member (car y) '(floor truncate mod)) (/= (second args) 0)) (values (apply (car y) args)))
            (t y))))

  (defun body-expand (x)
    "X with its macros, CASEs and CONDs written out, the functions that have a form for it read in place, each of *BODY-WORDS* in simpler ones and its constants put
     together (BODY-FOLD); what X shares is shared"
    (let ((memo (make-hash-table :test 'eq)))
      (labels
          ((word (y)
             (dolist (row *body-words*)
               (destructuring-bind ((word &rest operands) form) row
                 (when (and (eq (car y) word) (= (length operands) (length (cdr y))))
                   (let ((w (and (member :w operands) (second y))))
                     (cond ((and w (not (integerp w))) (body-refuse y))
                           ;; the 32 bits are what every step gives: WRAP and SEXT of 32 stay
                           ((and w (>= w 32)) (return nil))
                           (t (return (sublis (loop for o in operands for v in (cdr y) unless (eq o :w) collect (cons o v))
                                              (if w (body-widths form w) form))))))))))
           (field (n p v) `(logand ,(if (eql p 0) v `(ash ,v (- ,p))) ,(1- (ash 1 n))))
           (walk (y)
             (cond ((atom y) y)
                   ((eq (car y) 'quote) (second y))
                   ((gethash y memo))
                   (t (setf (gethash y memo) (walk-1 y)))))
           (walk-1 (y)
             (case (car y)
               (cond (walk (cond-as-if y)))
               (case (let ((key (second y)))
                       (walk (reduce (lambda (clause rest)
                                       (let ((ks (first clause)) (v (car (last clause))))
                                         (if (member ks '(t otherwise)) v
                                             `(if ,(if (consp ks) `(or ,@(mapcar (lambda (k) `(= ,key ,k)) ks)) `(= ,key ,ks)) ,v ,rest))))
                                     (cddr y) :from-end t :initial-value 0))))
               ;; a macro's own bindings: X's are in place already
               ((let let*) (walk (let-inline y)))
               (the (walk (third y)))
               (eql (walk (cons '= (cdr y))))
               (ldb (destructuring-bind (byte n p) (second y)
                      (declare (ignore byte))
                      (unless (integerp n) (body-refuse y))
                      (walk (field n p (third y)))))
               ;; a field put into a whole number, of which the bits above the field stay
               (dpb (destructuring-bind (byte n p) (third y)
                      (declare (ignore byte))
                      (unless (and (integerp n) (integerp p)) (body-refuse y))
                      (let* ((m (1- (ash 1 n))) (field `(logand ,(second y) ,m)))
                        (walk `(logior (logand ,(fourth y) ,(lognot (ash m p))) ,(if (= p 0) field `(ash ,field ,p)))))))
               (bit-field (unless (integerp (fourth y)) (body-refuse y))
                (walk (field (fourth y) (third y) (second y))))
               (logbitp (walk `(/= (logand (ash ,(third y) (- ,(second y))) 1) 0)))
               ((when unless) (walk `(if ,(if (eq (car y) 'when) (second y) `(not ,(second y))) ,(car (last y)) 0)))
               ;; of three operands and more, two at a time
               ((+ * logand logior logxor min max)
                (if (cdddr y)
                    (walk (reduce (lambda (a b) (list (car y) a b)) (cdr y)))
                    (plain y)))
               (- (if (cdddr y) (walk `(- (- ,(second y) ,(third y)) ,@(cdddr y))) (plain y)))
               (t (plain y))))
           (in-place (form args)
             "the macro FORM on the operands ARGS, made on names of its own: what it binds is not what an operand is called"
             (let* ((args (mapcar #'walk args))
                    (names (mapcar (lambda (a) (if (or (integerp a) (member a '(t nil)) (keywordp a)) a (gensym "P"))) args)))
               (walk (sublis-shared (loop for n in names for a in args unless (eql n a) collect (cons n a))
                                    (walk (macroexpand-1 (cons form names)))))))
           (plain (y)
             (let ((w (word y)))
               (cond (w (walk w))
                     ;; WRAP and SEXT of 32 and more: BODY-BITS reads them
                     ((and (member (car y) '(wrap sext)) (integerp (second y)) (>= (second y) 32)) (list (car y) (second y) (walk (third y))))
                     ;; a function read in place: an ISA's (DEFSEMANTICS), whose first argument is the machine and no
                     ;; value, as CANON reads it; or one without a machine, which has its macro as :IN-PLACE
                     ((and (symbolp (car y)) (get (car y) :expansion)) (in-place (get (car y) :expansion) (cddr y)))
                     ((and (symbolp (car y)) (get (car y) :in-place)) (in-place (get (car y) :in-place) (cdr y)))
                     ((and (macro-function (car y)) (not (member (car y) '(and or)))) (walk (macroexpand-1 y)))
                     (t (body-fold (cons (car y) (mapcar #'walk (cdr y)))))))))
        (walk (let-inline x)))))

  (defun body-range (x)
    "-> lo, hi of the whole number X, or nil: the caller's"
    (funcall *body-range* x *body-facts*))

  (defun body-division-facts (x)
    "the ranges of X's divisions, the innermost first, as *BODY-FACTS*: the caller's ranges may have no rule for them. A
     quotient's ends are among those of the ends"
    (let ((seen nil))
      (labels ((walk (y)
                 (when (consp y)
                   (mapc #'walk (cdr y))
                   (when (and (member (car y) '(floor truncate)) (not (assoc y seen :test #'equal)))
                     (let ((*body-facts* (append seen *body-facts*)))
                       (multiple-value-bind (lo hi) (body-range (second y))
                         (multiple-value-bind (dl dh) (if (integerp (third y)) (values (third y) (third y)) (body-range (third y)))
                           (when (and lo dl (> dl 0))
                             (let ((ends (loop for a in (list lo hi) append (loop for d in (list dl dh) collect (values (funcall (car y) a d))))))
                               (push (list* y (reduce #'min ends) (reduce #'max ends)) seen))))))))))
        (walk x))
      seen))

  (defun body-class-p (class lo hi)
    (or (eq class :any)
        (multiple-value-bind (l h) (body-class class) (and lo (<= l lo) (<= hi h)))))

  (defun body-put (step env)
    "STEP with its operands' steps ENV put in, a constant count's arithmetic done, and a word that all bits or none of the
     other are taken of"
    (cond ((atom step) (let ((e (assoc step env))) (if e (cdr e) step)))
          (t (let* ((new (cons (car step) (mapcar (lambda (y) (body-put y env)) (cdr step)))) (op (car new)) (a (second new)) (b (third new)))
               (cond ((and (member op '(- logand)) (every #'integerp (cdr new))) (apply op (cdr new)))
                     ((not (member op '(logand logior logxor))) new)
                     ((and (eq op 'logand) (or (eql a 0) (eql b 0))) 0)
                     ((eql b (if (eq op 'logand) (1- (ash 1 *body-lane*)) 0)) a)
                     ((eql a (if (eq op 'logand) (1- (ash 1 *body-lane*)) 0)) b)
                     (t new))))))

  (defun body-divisor (d)
    "the divisor D, 1 to 2^31 - 1, as a word that is no other for any 32 bits: a kind that has no value at a divisor of 0
     is then right without anything being assumed"
    (if (integerp d) d (let ((e `(logand ,d ,(1- (ash 1 (1- *body-lane*)))))) `(if (= (b2i (= ,e 0)) 1) 1 ,e))))

  (defun body-step (x)
    "X, a form of whole numbers, as its row's step on its operands' own steps; a test as t, nil or its bit"
    ;; a shift by a constant: right where it is negative. Past the last bit nothing is left of a number that is not
    ;; negative; of the others the sign is, which 31 gives in the range that :SIGNED asks for
    (let ((x (cond ((and (eq (car x) 'ash) (integerp (third x)) (< (third x) (- 1 *body-lane*)))
                    (multiple-value-bind (lo hi) (body-range (second x))
                      (when (and lo (>= lo 0) (= (ash hi (third x)) 0)) (return-from body-step 0)))
                    `(ash ,(second x) (- ,(1- *body-lane*))))
                   ((and (eq (car x) 'ash) (integerp (third x)) (< (third x) 0)) `(ash ,(second x) (- ,(- (third x)))))
                   ((and (eq (car x) 'ash) (integerp (third x)) (> (third x) (1- *body-lane*))) (return-from body-step 0))
                   (t x)))
          (ranges nil))
      (dolist (row (body-lane-rules) (apply #'body-refuse x ranges))
        (destructuring-bind (form step &rest classes) row
          (when (and (eq (car form) (car x)) (= (length form) (length x)))
            (let ((args (loop for p in (cdr form) for v in (cdr x)
                              collect (cond ((symbolp p) v)
                                            ;; (- b) in a row: a shift right
                                            ((and (consp v) (eq (car v) '-) (null (cddr v))) (second v))
                                            (t :none)))))
              (unless (or (member :none args)
                          (and (eq (car form) 'ash) (symbolp (third form)) (consp (third x)) (eq (car (third x)) '-) (null (cddr (third x)))))
                (setq ranges (mapcar (lambda (v) (multiple-value-list (body-range v))) args))
                (when (every (lambda (c r) (body-class-p c (first r) (second r))) classes ranges)
                  (return (body-put step (mapcar (lambda (o v c) (cons o (if (eq c :divisor) (body-divisor (body-bits v)) (body-bits v))))
                                                 '(a b) args classes)))))))))))

  (defun body-bits (x)
    "the low bits of the whole number X (BODY-EXPAND's), a lane of them, as steps"
    (cond ((integerp x) (ldb (byte *body-lane* 0) x))
          ((atom x) x)
          ((gethash x *body-memo*))
          (t (setf (gethash x *body-memo*) (body-bits-1 x)))))

  (defun body-bits-1 (x)
    (cond ((and (member (car x) '(wrap sext)) (integerp (second x)) (>= (second x) *body-lane*)) (body-bits (third x)))
          ((eq (car x) 'if)
           (let ((c (body-test (second x))))
             (flet ((arm (y truth)
                      (with-body-facts (append (test-ranges (second x) truth) *body-facts*) (body-bits y))))
               (case c
                 ((t) (arm (third x) t))
                 ((nil) (arm (fourth x) nil))
                 (t (let ((a (arm (third x) t)) (b (arm (fourth x) nil))) (if (equal a b) a `(if (= ,c 1) ,a ,b))))))))
          ((eq (car x) 'b2i) (let ((c (body-test (second x)))) (case c ((t) 1) ((nil) 0) (t `(if (= ,c 1) 1 0)))))
          (t (body-step x))))

  (defun body-test (x)
    "the test X: t, nil, or its bit as steps"
    (flet ((join (op zero one a b) (cond ((or (eq a zero) (eq b zero)) zero) ((eq a one) b) ((eq b one) a) (t (list op a b))))
           (invert (a) (case a ((t) nil) ((nil) t) (t `(logxor ,a 1)))))
      (cond ((member x '(t nil)) x)
            ((atom x) (body-refuse x))
            ((eq (car x) 'not) (invert (body-test (second x))))
            ((member (car x) '(and or))
             (let ((facts *body-facts*) (r (eq (car x) 'and)))
               (dolist (y (cdr x) r)
                 (setq r (with-body-facts facts
                           (if (eq (car x) 'and) (join 'logand nil t r (body-test y)) (join 'logior t nil r (body-test y))))
                       facts (append (test-ranges y (eq (car x) 'and)) facts)))))
            ;; canon's AND and OR: a choice of tests
            ((eq (car x) 'if)
             (let ((c (body-test (second x))) (a (body-test (third x))) (b (body-test (fourth x))))
               (join 'logior t nil (join 'logand nil t c a) (join 'logand nil t (invert c) b))))
            ((and (member (car x) '(= /=)) (consp (second x)) (eq (car (second x)) 'b2i) (member (third x) '(0 1)))
             (let ((c (body-test (second (second x))))) (if (eq (eq (car x) '=) (= (third x) 1)) c (invert c))))
            ((and (member (car x) '(= /= < <= > >=)) (= (length x) 3))
             (multiple-value-bind (l1 h1) (body-range (second x))
               (multiple-value-bind (l2 h2) (body-range (third x))
                 (let ((d (decide-comparison-from-bounds (car x) l1 h1 l2 h2)))
                   (if (eq d :unknown) (body-step x) d)))))
            (t (body-refuse x)))))

  (defun body-on-ranges (x ranges f)
    "F of the body X, its operands the numbers that their 32 bits are, with what RANGES says of them as facts"
    (let* ((values (loop for (p lo) in ranges collect (cons p (if (< lo 0) `(sext 32 ,p) `(wrap 32 ,p)))))
           (whole (sublis-shared values (body-expand x)))
           (*body-facts* (loop for (nil . v) in values for (nil lo hi) in ranges collect (list* v lo hi))))
      (with-body-facts (append (body-division-facts whole) *body-facts*) (funcall f whole))))

  (defun body-steps (x ranges &optional (lane 32))
    "the low 32 bits of the body X as steps on 32 bits; RANGES ((operand lo hi) ...); nil when a step has no rule. LANE 16:
     its low 16 bits as steps on 16, each operand its low 16 bits; a step that needs all of a number then has no rule
     where the number may have more"
    (setq *body-why* nil)
    (let ((*body-lane* lane)) (catch 'body-steps (body-on-ranges x ranges #'body-bits))))

  (defun body-bounds (x ranges)
    "-> lo, hi of the whole number that the body X is; nil when the caller's ranges do not say"
    (catch 'body-steps (body-on-ranges x ranges #'body-range))))
