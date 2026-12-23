;;;; pixelloops.lisp - a pixel's instructions as loops over a line of pixels: the processor's code, from the bodies that the executor runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's pixel is a program of instructions (grvpixel.lisp's head). An executor runs it a pixel at a time, and every
;;;; value goes from one instruction to the next through the state. Here each instruction runs over a line of pixels before
;;;; the next one begins, and a register that differs from pixel to pixel is a line of values:
;;;;
;;;;   (define-pixel-loops NAME ISA :pixel (file ...) :span 64)
;;;;
;;;;     (NAME-load state words n)   the program of the first N of WORDS is made ready -> 1, or 0 where it cannot run this way
;;;;     (NAME-run state n)          the program over the pixels 0 to N - 1 of the lines, N at most SPAN
;;;;     (NAME-at i file [number])   pixel I's value of a register: a place for SETF
;;;;
;;;; (define-pixel-loops ... :wide (file ...)) gives those registers lines of 32 bits though 16 would do. It changes no result:
;;;; a loop that has one line of 16 bits runs over twice the pixels at once, which costs an instruction of many wide values
;;;; more than its few narrow lines save. Such an instruction's narrow registers are best named here.
;;;;
;;;; A kit has no search in it, which the ranges need. Its machine names a file with the DEFINE-PIXEL-LOOPS form in
;;;; XSPE_MACHINE_LOOPS, and the build writes out once what that defines (cmake/pixelloops.lisp, cmake/kit.cmake).
;;;;
;;;; WORDS is an array of 64 of the ISA's words. (define-pixel-loops ... :words (ELEMENT LENGTH)) takes the machine's own: LENGTH
;;;; elements of the type ELEMENT, each with a word in its low bits, such as words of 40 bits in ((unsigned-byte 64) 32).
;;;;
;;;; :PIXEL names the registers that a line comes with (the pixels' places, what is interpolated for them). Those and every
;;;; register that an instruction writes are lines. The others are the same for all the pixels, as a word's fields are: they
;;;; are read when the program is loaded, and it is loaded again when one of them changes. So one loop in C serves every word
;;;; of its instruction.
;;;;
;;;; What is the same for all the pixels is worked out in NAME-load, as far as it goes, and lies in memory as a vector, equal
;;;; values as one: on
;;;; a processor whose vector unit has no way to the integer registers but through memory (VMX), a value that is taken over
;;;; just before its use makes the unit wait for its store. A CASE by such a value is no choice for each pixel: NAME-load
;;;; takes the line of the arm that counts, and the loop reads that line. An arm that is no register has a line of its own.
;;;;
;;;; BODY-CUT gives an instruction's steps, and BODY-STEPS each value in 32 bits by the ranges of what it reads. A compiler
;;;; can make vectors of such a loop, but not of a memory's reads at computed places. So the loop is cut there: the places,
;;;; the reads, what is made of them; a value that is needed past a cut has a line. The stores are a loop of their own, in
;;;; the pixels' order. An instruction that reads the memory it stores into (a byte put into a wider word) is one loop, a
;;;; pixel at a time, because the pixel before may have changed it. Only stores are made for just the N pixels: every other
;;;; loop goes on to a multiple of 16, so that it has no rest that is no whole vector. The lines are long enough, and a place
;;;; is known to be inside its memory whatever the registers hold.
;;;;
;;;; A register of at most 16 bits has a line of 16-bit values, and an instruction whose values all fit in 16 bits, by their
;;;; ranges, is worked out in 16 bits (BODY-STEPS' lanes of 16): twice the pixels in a vector, and VMX has a multiplication of
;;;; 16 bits but none of 32. An instruction that has wider values reads and writes such lines as well.
;;;;
;;;; Some hundred lines are in use at once. 64 pixels of each fit a first-level cache of 32 KiB together; lines of 1024
;;;; values, each 4 KiB from the next, put one another out of it (3 times slower on a Zen core).
;;;;
;;;; The program that is loaded, the lines and the values held are one set for each NAME: one thread at a time may use it.
;;;;
;;;; The executor runs a pixel's whole program before the next pixel's. The loops give the same where no pixel reads a word
;;;; that another pixel of the line stores. NAME-load sees to one half of that: it gives 0 for a program in which an
;;;; instruction reads a memory, by the storage behind its name, that an earlier one stores into. The other half is the
;;;; host's to know, because it lies in the places: each pixel reads, of a memory that the program stores into, only
;;;; words that no other pixel of the line stores, and two pixels do not store at one place in two instructions.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-pixel-loops))

  (defconstant +loops-block+ 16 "the pixels of a loop's inner part, and the copies of a value that is the same for all")

  (defstruct (loops (:conc-name lp-))
    "one instruction being made"
    key
    ranges      ; ((name lo hi) ...)
    line        ; (register) -> its line, (bits . number), or nil
    (lane 32)   ; the bits that its values are worked out in, 32 or 16
    alike       ; the names that are the same for all the pixels
    made        ; ((name form) ...) of those that the body makes, the last first
    whole       ; ((name . part of the body) ...) of those that LOOPS-ALONE made
    kept        ; the forms that lie ready as vectors, the last first
    picks       ; ((name (selector bits) (keys . arm) ...) ...), the last first: BITS of the lines that it chooses among
    lines       ; ((name . bits) ...) of the values that have a line or are read from one
    (n 0))

  (defun loops-symbol (fmt &rest args) (intern (string-upcase (apply #'format nil fmt args))))

  (defun loops-names (x names)
    "those of NAMES that the form X has anywhere"
    (remove-if-not (lambda (n) (labels ((in (y) (if (consp y) (or (in (car y)) (in (cdr y))) (eq y n)))) (in x))) names))

  (defun loops-alike-p (lp x)
    "true when the form X is the same for all the pixels, and no constant"
    (let ((names (loops-names x (mapcar #'first (lp-ranges lp)))))
      (and names (null (set-difference names (lp-alike lp))))))

  (defun loops-choices (x ranges &optional (lane 32))
    "the steps X with each IF as a choice of bits: both sides are made, and no jump is left, which a loop of vectors cannot
     have. A mask that a name of RANGES has no bit outside of goes: in the C it would make a sign's extension one of 64 bits"
    (flet ((below (v mask) (let ((r (cdr (assoc v ranges)))) (and r (<= 0 (first r)) (<= (second r) mask)))))
      (cond ((atom x) x)
            ((eq (car x) 'if)
             (destructuring-bind (test a b) (mapcar (lambda (y) (loops-choices y ranges lane)) (cdr x))
               (let ((bit (if (and (consp test) (eq (car test) '=) (eql (third test) 1)) (second test) `(b2i ,test))))
                 (if (and (eql a 1) (eql b 0)) bit `(loops-choice ,lane (wrap ,lane (- 0 ,bit)) ,a ,b)))))
            ;; not a count's: that is where ctil sees that a shift is one of 32 bits
            ((and (eq (car x) 'ash) (consp (third x)))
             (list 'ash (loops-choices (second x) ranges lane)
                   (let* ((n (third x)) (m (if (and (eq (car n) '-) (null (cddr n))) (second n) n)))
                     (if (and (consp m) (eq (car m) 'logand) (eql (third m) (1- lane)))
                         (let ((m (list 'logand (loops-choices (second m) ranges lane) (1- lane)))) (if (eq (car n) '-) (list '- m) m))
                         (loops-choices n ranges lane)))))
            ((and (eq (car x) 'logand) (= (length x) 3) (symbolp (second x)) (integerp (third x)) (= (logand (third x) (1+ (third x))) 0)
                  (below (second x) (third x)))
             (second x))
            (t (cons (car x) (mapcar (lambda (y) (loops-choices y ranges lane)) (cdr x)))))))

  (defun loops-low (x lane)
    "the body X, where each field out of a number's low LANE bits is a field of those bits alone: more of it need not fit"
    (cond ((atom x) x)
          ((and (eq (car x) 'ldb) (every #'integerp (cdr (second x))) (<= (reduce #'+ (cdr (second x))) lane))
           `(ldb ,(second x) (wrap ,lane ,(loops-low (third x) lane))))
          (t (cons (car x) (mapcar (lambda (y) (loops-low y lane)) (cdr x))))))

  (defun loops-form (lp x &optional (as x) (lane (lp-lane lp)))
    "the body X in steps on LANE bits, and its range, which the same value AS says"
    (flet ((used (x) (remove-if-not (lambda (r) (loops-names x (list (first r)))) (lp-ranges lp))))
      (let ((form (body-steps (if (< lane 32) (loops-low x lane) x) (used x) lane)))
        (unless form (body-cut-refuse "no steps for a value, and the form that has none" x *body-why*))
        (multiple-value-bind (lo hi) (pixel-bounds as (used as)) (values (loops-choices form (lp-ranges lp) lane) lo hi)))))

  (defun loops-same (lp x)
    "the value X, the same for all the pixels, as a name that NAME-load gives it, in steps on 32 bits; nil where it has none"
    (if (atom x) x
        (or (car (find x (lp-whole lp) :key #'cdr :test #'equal))
            (multiple-value-bind (form lo hi) (catch 'body-cut (loops-form lp x x 32))
              (when form
                (let ((v (loops-new lp "SAME")))
                  (push (list v lo hi) (lp-ranges lp)) (push v (lp-alike lp)) (push (list v form) (lp-made lp)) (push (cons v x) (lp-whole lp))
                  v))))))

  (defun loops-alone (lp x)
    "the body X with each part that is the same for all the pixels, and more than a name, as a name that NAME-load gives a
     value: in 32 bits, whatever X is worked out in"
    (cond ((atom x) x)
          ;; a count: where it is below 0 the shift is one to the right, which its minus says
          ((and (eq (car x) 'ash) (consp (third x)) (not (loops-alike-p lp x)))
           (list 'ash (loops-alone lp (second x))
                 (labels ((count (y) (cond ((atom y) y)
                                           ((and (eq (car y) '-) (null (cddr y))) (list '- (loops-alone lp (second y))))
                                           ((eq (car y) 'if) (list 'if (loops-alone lp (second y)) (count (third y)) (count (fourth y))))
                                           ((>= (or (catch 'body-cut (nth-value 1 (loops-form lp y y 32))) -1) 0) (loops-alone lp y))
                                           (t y))))
                   (count (third x)))))
          ((and (member (car x) '(+ - * ash logand logior logxor lognot min max wrap sext ldb if case)) (loops-alike-p lp x))
           (or (loops-same lp x) x))
          ((eq (car x) 'case)
           (list* 'case (loops-alone lp (second x)) (mapcar (lambda (c) (list (first c) (loops-alone lp (second c)))) (cddr x))))
          ((member (car x) '(ldb byte quote)) (if (eq (car x) 'ldb) (list 'ldb (second x) (loops-alone lp (third x))) x))
          (t (cons (car x) (mapcar (lambda (y) (loops-alone lp y)) (cdr x))))))

  (defun loops-new (lp prefix) (intern (format nil "%~A~D" prefix (incf (lp-n lp))) :core))

  (defun loops-bits (lp v)
    "the bits of the line that the value V is read from or would have: 16 where it is worked out in 16 or is no more by its range"
    (or (cdr (assoc v (lp-lines lp)))
        (destructuring-bind (lo hi) (cdr (assoc v (lp-ranges lp))) (if (or (= (lp-lane lp) 16) (and (<= 0 lo) (< hi 65536))) 16 32))))

  (defun loops-pick (lp x put)
    "the body X with a CASE by a value that is the same for all the pixels as a name whose line NAME-load takes. That is
     cheaper than a choice of bits where the arms are registers or the same for all the pixels as well; one arm may be
     something to work out for each pixel, which is given to PUT, with the bits that its line has to have, and so has a line
     before the CASE is read. PUT is nil where no loop comes before: a CASE of more than the lines
     of registers stays a choice of bits there"
    (labels ((walk (x)
               (cond ((atom x) x)
                     ((and (eq (car x) 'case) (loops-alike-p lp (second x)) (not (loops-alike-p lp x))) (pick (cons 'case (mapcar #'walk (cdr x)))))
                     (t (cons (car x) (mapcar #'walk (cdr x))))))
             (alike (arm) (or (integerp arm) (loops-alike-p lp arm)))
             (range (arm) (cond ((integerp arm) (list arm arm)) ((assoc arm (lp-ranges lp)) (cdr (assoc arm (lp-ranges lp))))
                                (t (cdr (multiple-value-list (loops-form lp arm))))))
             (pick (x)
               ;; NAME-load works out steps alone, never a form of the rule's: what is the same for all the pixels is a name here
               (let ((on (loops-same lp (second x))) (arms (mapcar (lambda (c) (if (alike (second c)) (loops-same lp (second c)) (second c))) (cddr x))))
                 (if (and on (notany #'null arms)) (take (list* 'case on (mapcar (lambda (c a) (list (first c) a)) (cddr x) arms))) x)))
             (take (x)
               (let* ((arms (mapcar #'second (cddr x))) (work (remove-duplicates (remove-if (lambda (a) (or (atom a) (alike a))) arms) :test #'equal))
                      (ranges (mapcar #'range arms)) (lo (reduce #'min ranges :key #'first)) (hi (reduce #'max ranges :key #'second))
                      (kinds (remove-duplicates (loop for a in arms when (and (symbolp a) (not (alike a))) collect (loops-bits lp a)))) (bits (first kinds)))
                 ;; a line says no sign, and the lines that are chosen among have values of one size
                 (if (or (cdr work) (and (null put) (or work (some (lambda (a) (and (symbolp a) (not (alike a)) (not (assoc a (lp-lines lp))))) arms))) (< lo 0) (/= (length kinds) 1) (>= hi (ash 1 bits)))
                     x
                     (let* ((arms (loop for (keys arm) in (cddr x) collect (cons keys (if (member arm work :test #'equal) (funcall put arm bits) arm))))
                            (old (find-if (lambda (p) (and (equal (second p) (list (second x) bits)) (equal (cddr p) arms))) (lp-picks lp))))
                       (if old
                           (first old)
                           (let ((v (loops-new lp "PICK")))
                             (push (list v lo hi) (lp-ranges lp)) (push (cons v bits) (lp-lines lp))
                             (push (list* v (list (second x) bits) arms) (lp-picks lp))
                             v)))))))
      (walk x)))

  (defun loops-items (lp steps)
    "what the instruction of STEPS does, in groups that are a loop each: ((v form) ...) values or reads, (:store memory
     place v when) and (:write register v)"
    (let* ((groups nil) (stores nil) (writes nil) (arms nil) (key (lp-key lp))
           (read (loop for s in steps when (eq (car s) :read) collect (body-storage key (third s))))
           ;; what reads the memory that it stores into sees the pixel before it: one loop, a pixel at a time
           (alone (some (lambda (s) (and (eq (car s) :store) (member (body-storage key (second s)) read))) steps)))
      (labels ((range (v) (if (integerp v) (list v v) (cdr (assoc v (lp-ranges lp)))))
               (made-here (v)
                 "does the open loop make V, or an arm of the CASE V? A loop reads the lines of its CASEs before it makes anything"
                 (or (find v (cdr (first groups)) :key #'first)
                     (some (lambda (a) (made-here (cdr a))) (cddr (assoc v (lp-picks lp))))))
               (put (kind item)
                 (if (and (eq kind (car (first groups))) (notany #'made-here (loops-names item (mapcar #'first (lp-picks lp)))))
                     (push item (cdr (first groups)))
                     (push (list kind item) groups)))
               (whole (x)
                 "the form X with the forms of the steps that it names"
                 (if (consp x) (cons (car x) (mapcar #'whole (cdr x)))
                     (let ((s (find-if (lambda (s) (and (eq (car s) :value) (eq (second s) x))) steps))) (if (and x s) (whole (third s)) x))))
               (value (v x)
                 (let* ((as x) (x (loops-pick lp (loops-alone lp x) (if alone nil #'arm))))
                   (multiple-value-bind (form lo hi) (loops-form lp x as)
                     (cond ((loops-alike-p lp as) (push v (lp-alike lp)) (push (list v (loops-form lp as as 32)) (lp-made lp)))
                           (t (put :values (list v form))))
                     (push (list v lo hi) (lp-ranges lp))))
                 v)
               (arm (x bits)
                 "a value for a CASE, in a loop before the one that reads it, with a line of BITS as the CASE's other arms have"
                 (or (cdr (assoc (list bits x) arms :test #'equal))
                     (let ((v (loops-new lp "ARM")))
                       (multiple-value-bind (form lo hi) (loops-form lp x)
                         (put :arms (list v form)) (push (list v lo hi) (lp-ranges lp)) (push (cons v bits) (lp-lines lp)) (push (cons (list bits x) v) arms))
                       v)))
               (held (what v n)
                 (destructuring-bind (lo hi) (range v)
                   (unless (and (<= 0 lo) (< hi n)) (body-cut-refuse "a number past what it is for: from, to, what, its size" lo hi what n))))
               (inside (memory place) (held memory place (rf-count (regs-file key memory))))
               (narrow-bits (n) (when (> n (lp-lane lp)) (body-cut-refuse "more than a lane" n)))
               (narrow (v)
                 "a number that is wanted whole: it has to fit a lane"
                 (narrow-bits (integer-length (second (range v))))))
        (dolist (s steps)
          (ecase (car s)
            (:value (value (second s) (third s)))
            (:read (destructuring-bind (v memory place when) (cdr s)
                     ;; read only under a test, and outside of the memory else: at 0 where the test does not hold
                     (when (and when (destructuring-bind (lo hi) (range place) (not (and (<= 0 lo) (< hi (rf-count (regs-file key memory)))))))
                       (setq place (value (loops-new lp "HELD") `(if ,(whole when) ,(whole place) 0))))
                     (inside memory place)
                     (narrow place) (narrow-bits (rf-width (regs-file key memory)))
                     (push (list v 0 (1- (regs-limit key (body-storage key memory)))) (lp-ranges lp))
                     (put :reads (list v `(reg ,memory ,place)))))
            (:write (held (second s) (third s) (ash 1 (pixel-width key (car (second s))))) (narrow (third s)) (push s writes))
            (:store (destructuring-bind (memory place v when) (cdr s)
                      (declare (ignore when))
                      (inside memory place) (held memory v (ash 1 (pixel-width key memory))) (narrow place) (narrow v))
                    (push s stores))))
        ;; the writes last: a store may still read what the register had
        (dolist (s (reverse stores)) (put :stores s))
        (dolist (w (reverse writes)) (put :values w))
        (setq groups (mapcar (lambda (g) (reverse (cdr g))) (reverse groups)))
        (if alone (list (reduce #'append groups)) groups))))

  (defparameter *loops-whole* '(wrap b2i ldb logand logior logxor loops-choice)
    "the steps whose value is a number of 32 bits without a sign, whatever stands around them")

  (defun loops-keep (lp x)
    "X with each part that is the same for all the pixels as (:kept K), a vector that NAME-load makes"
    (flet ((kept (y) (unless (member y (lp-kept lp) :test #'equal) (push y (lp-kept lp)))
             (list :kept (- (length (lp-kept lp)) 1 (position y (lp-kept lp) :test #'equal)))))
      (cond ((atom x) (if (member x (lp-alike lp)) (kept x) x))
            ((eq (car x) 'reg) (list 'reg (second x) (loops-keep lp (third x))))
            ;; a count keeps its bound where the shift is, for the compiler to see
            ((and (consp (car (last x))) (eq (car x) 'ash))
             (list 'ash (loops-keep lp (second x))
                   (labels ((count (y) (cond ((and (eq (car y) 'logand) (integerp (third y))) (list 'logand (loops-keep lp (second y)) (third y)))
                                             ((and (eq (car y) '-) (null (cddr y)) (consp (second y))) (list '- (count (second y))))
                                             (t (loops-keep lp y)))))
                     (count (third x)))))
            ((and (member (car x) *loops-whole*) (loops-alike-p lp x)) (kept x))
            (t (cons (car x) (mapcar (lambda (y) (loops-keep lp y)) (cdr x)))))))

  (defun loops-insn (cut key line)
    "the instruction of CUT (PIXEL-CUTS) -> what LOOPS-CODE writes of it, or nil where it is refused (*BODY-CUT-WHY*); LINE
     (register) -> the register's line, or nil. In 16 bits where all of its values have room there"
    (destructuring-bind (insn steps operands) cut
      (let* ((named (multiple-value-list (pixel-word-fields steps))) (fields (append (insn-fields insn) (first named)))
             (lp nil) (groups nil) (past nil))
        (dolist (lane '(16 32))
          (setq lp (make-loops :key key :line line :lane lane
                               :ranges (append (loop for ((file) . v) in operands collect (list v 0 (1- (ash 1 (pixel-width key file)))))
                                               (loop for (f nil w) in fields collect (list f 0 (1- (ash 1 w)))))
                               :lines (loop for (r . v) in operands when (funcall line r) collect (cons v (car (funcall line r))))
                               :alike (append (loop for (r . v) in operands unless (funcall line r) collect v) (mapcar #'first fields)))
                groups (catch 'body-cut (loops-items lp (second named))))
          (when groups (return)))
        (unless groups (return-from loops-insn nil))
        ;; a value past a cut: its line's bits, and its number among those
        (let ((n (list (cons 16 -1) (cons 32 -1))))
          (setq past (loop for (g . later) on groups
                           append (loop for (v) in g
                                        when (and v (not (keywordp v)) (or (loops-names later (list v)) (loops-names (lp-picks lp) (list v))))
                                          collect (let ((bits (loops-bits lp v))) (list v bits (incf (cdr (assoc bits n)))))))))
        (setq groups (mapcar (lambda (g)
                               (mapcar (lambda (it)
                                         (case (first it)
                                           (:store (list* :store (second it) (mapcar (lambda (y) (loops-keep lp y)) (cddr it))))
                                           (:write (list :write (second it) (loops-keep lp (third it))))
                                           (t (list (first it) (loops-keep lp (second it))))))
                                       g))
                             groups))
        (values lp groups past
                (append (loop for (r . v) in operands unless (funcall line r) collect (list v (if (cdr r) `(reg ,(car r) ,(cdr r)) `(reg ,(car r)))))
                        (loop for (f at w) in fields collect (list f `(ldb (byte ,w ,at) insn))))
                (loop for (r . v) in operands when (funcall line r) collect (cons v (funcall line r))))))))

(defmacro loops-choice (lane mask a b)
  "A where MASK, of LANE bits, is all ones, B where it is 0"
  (let ((m (gensym "M")))
    (flet ((bits (x) (if (integerp x) (ldb (byte lane 0) x) `(wrap ,lane ,x))))
      `(let ((,m ,mask)) (declare (type (unsigned-byte ,lane) ,m)) (logior (logand ,m ,(bits a)) (logandc2 ,(bits b) ,m))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +loops-steps+ 64 "the words of a program at most, where :WORDS names no other number")
  (defconstant +loops-values+ 256 "the different values of each size that are the same for all the pixels, at most")
  (defconstant +loops-places+ 2048 "the places that a program's steps have of those and of the lines that a CASE takes, at most")

  (defstruct (looplines (:conc-name ll-))
    "the lines of one size, and the vectors of values that are the same for all the pixels"
    bits lines kept where-held where-kept free used hold keep
    named      ; the lines of registers and of values past a cut: the first ones
    count)     ; all of them, a power of two: the rest hold a value for every pixel

  (defun loops-lines-code (l span length full)
    "the arrays of L (LOOPLINES), and the functions that find a value in them or put it there"
    (flet ((finder (name array held-in first free limit copies text)
             `(defun ,name (x)
                ,text
                (declare (type (unsigned-byte ,(ll-bits l)) x))
                (let* ((h (ash (wrap 32 (* x 2654435761)) -24)) (k (aref ,held-in h)))
                  (declare (type (unsigned-byte 8) h) (type u32 k))
                  (when (and (<= ,first k) (< k ,free) (= (aref ,array (* ,copies (logand k ,(1- limit)))) x))
                    (return-from ,name (* ,copies (logand k ,(1- limit)))))
                  (setq k ,free)
                  (loop for i from ,first below ,free do (when (= (aref ,array (* ,copies (logand i ,(1- limit)))) x) (setq k i)))
                  (when (>= k ,limit) (setq ,length 0 ,full 1) (return-from ,name 0))
                  (setf (aref ,held-in h) k)
                  (when (= k ,free)
                    (dotimes (i ,copies) (setf (aref ,array (+ (* ,copies (logand k ,(1- limit))) i)) x))
                    (setq ,free (+ ,free 1)))
                  (* ,copies (logand k ,(1- limit)))))))
      (let ((element `(unsigned-byte ,(ll-bits l))) (size (* span (ll-count l))) (kept (* +loops-values+ +loops-block+)))
        `((declaim (type (simple-array ,element (,size)) ,(ll-lines l)) (type (simple-array ,element (,kept)) ,(ll-kept l))
                   (type (simple-array (unsigned-byte 16) (256)) ,(ll-where-held l) ,(ll-where-kept l))
                   (type (integer 0 ,(ll-count l)) ,(ll-free l)) (type (integer 0 ,+loops-values+) ,(ll-used l)))
          ;; whole vectors at their own places: VMX has no store at any other, and goes through the integer registers there
          (define-aligned ,(ll-lines l) 64) (define-aligned ,(ll-kept l) 64)
          (defvar ,(ll-lines l) (make-array ,size :element-type ',element :initial-element 0) "the registers' lines, those past a cut, the held values'")
          (defvar ,(ll-kept l) (make-array ,kept :element-type ',element :initial-element 0) "the values that are the same for all the pixels, each once")
          (defvar ,(ll-where-held l) (make-array 256 :element-type '(unsigned-byte 16) :initial-element 0))
          (defvar ,(ll-where-kept l) (make-array 256 :element-type '(unsigned-byte 16) :initial-element 0))
          (defparameter ,(ll-free l) ,(ll-named l)) (defparameter ,(ll-used l) 0)
          ;; A value once made stays for the programs after this one, which mostly want the same ones; a table by a hash of
          ;; the value says where it was put last, and is only believed where the value is there. When an array is full,
          ;; NAME-load begins with empty ones
          ,(finder (ll-keep l) (ll-kept l) (ll-where-kept l) 0 (ll-used l) +loops-values+ +loops-block+ "a vector that has X in every lane -> its first place")
          ,(finder (ll-hold l) (ll-lines l) (ll-where-held l) (ll-named l) (ll-free l) (ll-count l) span "a line that has X for every pixel -> its first place")))))

  (defun loops-load-code (entry kinds span from)
    "the values of ENTRY's instruction that are the same for all the pixels, into the list of places FROM, at P"
    (destructuring-bind (lp groups past still lines-of) (rest entry)
      (declare (ignore groups))
      (let* ((all (append still (reverse (lp-made lp)))) (own (cdr (assoc (lp-lane lp) kinds))) (picks (reverse (lp-picks lp))) (nkept (length (lp-kept lp))))
        (labels ((place (k) `(aref ,from (logand (+ p ,k) ,(1- +loops-places+))))
                 (of-size (bits l) "L's number, which is one among the lines of BITS"
                   (unless (= bits (car l)) (error "a CASE of ~S reads lines of ~D bits, an arm's has ~D" (insn-name (first entry)) bits (car l)))
                   (if (consp (cdr l)) (cadr l) (cdr l)))
                 (cut (x) "the step X on operands of a lane, as its proof has them: here they are held in 32 bits, with their sign"
                   (cond ((and (symbolp x) (assoc x all)) `(wrap ,(lp-lane lp) ,x)) ((atom x) x) (t (cons (car x) (mapcar #'cut (cdr x))))))
                 (key (k) (cond ((integerp k) (ldb (byte 32 0) k)) ((consp k) (mapcar #'key k)) (t k)))
                 (arm (arm bits)
                   (cond ((assoc arm lines-of) (* span (of-size bits (cdr (assoc arm lines-of)))))
                         ((assoc arm past) (* span (+ (loops-registers bits kinds) (of-size bits (cdr (assoc arm past))))))
                         ;; a CASE in a CASE: the inner one is taken before
                         ((assoc arm picks) (place (+ nkept (position arm picks :key #'first))))
                         (t `(,(ll-hold (cdr (assoc bits kinds))) (wrap ,bits ,arm))))))
          `(let* ,all
             (declare (type u32 ,@(mapcar #'first all)) (ignorable ,@(mapcar #'first all)))
             ,@(loop for x in (reverse (lp-kept lp)) for k from 0 collect `(setf ,(place k) (,(ll-keep own) (wrap ,(lp-lane lp) ,(if (< (lp-lane lp) 32) (cut x) x)))))
             ,@(loop for (nil (selector bits) . arms) in picks for k from nkept
                     collect `(setf ,(place k) (case ,selector ,@(loop for (keys . a) in arms collect (list (key keys) (arm a bits))))))
             nil)))))

  (defvar *loops-registers* nil "((bits . how many registers have lines of them) ...) of the ISA being made")
  (defun loops-registers (bits kinds) (declare (ignore kinds)) (cdr (assoc bits *loops-registers*)))

  (defun loops-run-code (entry kinds line span from)
    "the loops of ENTRY's instruction over the first N pixels, BLOCKS times +LOOPS-BLOCK+ of them where it is no store"
    (destructuring-bind (lp groups past still lines-of) (rest entry)
      (declare (ignore still))
      (let* ((lane (lp-lane lp)) (own (cdr (assoc lane kinds))) (picks (reverse (lp-picks lp))) (nkept (length (lp-kept lp)))
             (slots (loop for k below nkept collect (intern (format nil "%KEPT~D" k) :core)))
             (from-pick (loop for (p) in picks collect (cons p (intern (format nil "~A-LANE" p) :core)))))
        (labels ((place (k) `(aref ,from (logand (+ p ,k) ,(1- +loops-places+))))
                 (array-of (bits) (ll-lines (cdr (assoc bits kinds))))
                 (scratch (v) (destructuring-bind (bits k) (cdr (assoc v past)) (values bits (* span (+ (loops-registers bits kinds) k)))))
                 (read-in (bits form) (if (> bits lane) `(wrap ,lane ,form) form))
                 (over-blocks (body)
                   ;; arithmetic alone: the compiler is told that it may make vectors of it, whatever it thinks they cost
                   `(dotimes (b blocks)
                      (let ((at (logand (* ,+loops-block+ b) ,(- span +loops-block+))))   ; the bound said, for the compiler to see
                        (dotimes (j ,+loops-block+) (declare (independent :lanes)) ,body))))
                 (code (g)
                   (let* ((made (remove-if #'keywordp g :key #'first)) (made-names (mapcar #'first made)) (stores (find :store g :key #'first))
                          ;; a read of a memory, or a store: no loop of vectors
                          (plain (or stores (find-if (lambda (m) (and (consp (second m)) (eq (car (second m)) 'reg))) made))))
                     (labels ((at (bits place) `(aref ,(array-of bits) (+ ,place ,@(if plain '(i) '(at j)))))
                              (lanes (x)
                                "X with its vectors read"
                                (cond ((integerp x) (ldb (byte lane 0) x))
                                      ((atom x) (or (cdr (assoc x from-pick)) x))
                                      ((eq (car x) :kept) `(aref ,(ll-kept own) ,(if plain (nth (second x) slots) `(+ ,(nth (second x) slots) j))))
                                      (t (inside x))))
                              ;; constants inside a step stay as they are
                              (inside (x) (cons (car x) (mapcar (lambda (y) (cond ((integerp y) y) ((or (atom y) (eq (car y) :kept)) (lanes y)) (t (inside y)))) (cdr x))))
                              (named (v) (loops-names g (list v))))
                       (let* ((from (append (loop for (v bits . k) in lines-of when (named v) collect (list v bits (* span k)))
                                            (loop for (v) in past when (and (named v) (not (member v made-names)))
                                                  collect (list* v (multiple-value-list (scratch v))))
                                            (loop for (p (nil bits)) in picks when (named p) collect (list (cdr (assoc p from-pick)) bits p))))
                              (to (append (loop for v in made-names when (assoc v past) collect (list* v (multiple-value-list (scratch v))))
                                          (loop for (kind r v) in g when (eq kind :write) collect (destructuring-bind (bits . k) (funcall line r) (list v bits (* span k))))))
                              )
                         (let* ((in (loop for (v bits place) in from collect (list v (read-in bits (at bits place)))))
                                (body
                                  `(let* (,@in ,@(loop for (v x) in made collect (list v (lanes x))))
                                     (declare (type (unsigned-byte ,lane) ,@(mapcar #'first in) ,@made-names))
                                     ,@(loop for (kind memory place v when) in g
                                             when (eq kind :store)
                                               collect (let ((form `(set-reg ,memory ,(lanes place) ,(lanes v)))) (if when `(when (/= ,(lanes when) 0) ,form) form)))
                                     ,@(loop for (v bits place) in to collect `(setf ,(at bits place) ,(if (< bits lane) `(wrap ,bits ,(lanes v)) (lanes v)))))))
                           (if plain
                               (list `(dotimes (i ,(if stores 'n `(* ,+loops-block+ blocks))) ,body))
                               (list (over-blocks body)))))))))
          `(let (,@(loop for s in slots for k from 0 collect `(,s (logand ,(place k) ,(* (1- +loops-values+) +loops-block+))))
                 ,@(loop for (p (nil bits)) in picks for k from nkept
                         collect `(,p (logand ,(place k) ,(* span (1- (ll-count (cdr (assoc bits kinds)))))))))
             (declare (type u32 ,@slots ,@(mapcar #'first picks)) (ignorable ,@slots ,@(mapcar #'first picks)))
             ,@(mapcan #'code groups)
             nil))))))

(defmacro pixel-loops-code (name isa &key pixel wide words (span 64))
  "what DEFINE-PIXEL-LOOPS defines"
  (unless (and (= (mod span +loops-block+) 0) (= (logcount span) 1))
    (error "~S: a line of ~D pixels is given; a power of two from ~D on is taken" name span +loops-block+))
  (let* ((cuts (pixel-cuts isa)) (info (find-isa isa)) (key (isa-state info)) (word `(unsigned-byte ,(isa-word-bits info)))
         (element (if words (first words) word)) (steps (if words (second words) +loops-steps+))
         (written (loop for (nil steps) in cuts append (loop for s in steps when (eq (car s) :write) collect (second s))))
         (read (loop for (nil nil operands) in cuts append (mapcar #'car operands)))
         (registers (remove-duplicates (append written (remove-if-not (lambda (r) (member (car r) pixel :test #'same-name-p)) read)) :test #'equal))
         (storages (remove-duplicates (loop for (nil steps) in cuts
                                            append (loop for s in steps when (eq (car s) :read) collect (body-storage key (third s))
                                                                        when (eq (car s) :store) collect (body-storage key (second s))))))
         (n (list (cons 16 0) (cons 32 0)))
         ;; a register's line: the bits of its values, and its number among the lines of that size
         (line-of (loop for r in registers
                        collect (let ((bits (if (or (> (pixel-width key (car r)) 16) (member (car r) wide :test #'same-name-p)) 32 16))) (prog1 (list* r bits (cdr (assoc bits n))) (incf (cdr (assoc bits n)))))))
         (*loops-registers* n)
         (line (lambda (r) (cdr (assoc r line-of :test #'equal))))
         (insns (loop for c in cuts
                      collect (list* (first c) (let ((l (multiple-value-list (loops-insn c key line))))
                                                 (if (first l) l (error "~S has no loops: ~S" (insn-name (first c)) *body-cut-why*))))))
         (code (loops-symbol "*~A-code*" name)) (from (loops-symbol "*~A-from*" name)) (length (loops-symbol "*~A-length*" name)) (full (loops-symbol "*~A-full*" name))
         (load (loops-symbol "~A-load-once" name))
         (kinds (loop for bits in '(16 32)
                      collect (let* ((deepest (loop for (nil nil nil past) in insns maximize (or (loop for (nil b k) in past when (= b bits) maximize (1+ k)) 0)))
                                     (named (+ (cdr (assoc bits n)) (or deepest 0))))
                                (flet ((sym (what) (loops-symbol "*~A-~A-~D*" name what bits)))
                                  (cons bits (make-looplines :bits bits :lines (sym "lines") :kept (sym "kept") :where-held (sym "where-held") :where-kept (sym "where-kept")
                                                             :free (sym "free") :used (sym "used") :hold (loops-symbol "~A-hold-~D" name bits)
                                                             :keep (loops-symbol "~A-keep-~D" name bits) :named named :count (ash 1 (integer-length (+ named 24))))))))))
    (when words
      (unless (and (= (length words) 2) (typep steps '(integer 1 256))) (error "~S: :WORDS is given as ~S; (ELEMENT LENGTH) is taken, of 1 to 256 elements" name words))
      (unless (typep (1- (ash 1 (isa-word-bits info))) element) (error "~S: a word of ~S has ~D bits, an element of :WORDS is ~S" name isa (isa-word-bits info) element)))
    (when (> (length storages) 16) (error "~S: ~D memories, 16 are taken: ~S" name (length storages) storages))
    (dolist (f wide) (unless (find f registers :key #'car :test #'same-name-p) (error "~S: ~S of :WIDE has no line" name f)))
    (dolist (f pixel)
      (unless (find f read :key #'car :test #'same-name-p) (error "~S: no instruction of ~S reads the pixel's register ~S" name isa f)))
    (labels ((fn (entry kind) (loops-symbol "~A-~A-~A" name kind (insn-name (first entry))))
             (memories (cut)
               (let ((mask 0))
                 (dolist (s (second cut) mask)
                   (when (member (car s) '(:read :store))
                     (let ((bit (position (body-storage key (if (eq (car s) :read) (third s) (second s))) storages)))
                       (setq mask (logior mask (ash 1 (+ bit (if (eq (car s) :read) 0 16)))))))))))
      `(progn
         (declaim (type (simple-array (unsigned-byte 16) (,+loops-places+)) ,from) (type (simple-array u32 (,(* 2 steps))) ,code)
                  (type (integer 0 ,steps) ,length) (type (unsigned-byte 1) ,full))
         (defvar ,from (make-array ,+loops-places+ :element-type '(unsigned-byte 16) :initial-element 0)
           "each step's: the places of its values, and of the lines that its CASEs take")
         (defvar ,code (make-array ,(* 2 steps) :element-type 'u32 :initial-element 0) "each step's instruction, and its first place in the one above")
         (defparameter ,length 0) (defparameter ,full 0 "1: the program found no room for a value")
         ,@(loop for (nil . l) in kinds append (loops-lines-code l span length full))
         (defmacro ,(loops-symbol "~A-at" name) (i file &optional number)
           (let ((l (cdr (find-if (lambda (r) (and (same-name-p (car (first r)) file) (eql (cdr (first r)) number))) ',line-of))))
             (unless l (error "~S has no line of ~S ~@[~S~]" ',name file number))
             (list 'aref (if (= (car l) 16) ',(ll-lines (cdr (assoc 16 kinds))) ',(ll-lines (cdr (assoc 32 kinds)))) (list '+ (* ,span (cdr l)) (list 'logand i ,(1- span))))))
         ,@(loop for e in insns
                 collect `(defun ,(fn e "load") (cpu insn p)
                            (declare (type ,key cpu) (type ,word insn) (type (integer 0 ,+loops-places+) p) (ignorable cpu insn p))
                            (with-isa (,isa) ,(loops-load-code e kinds span from)))
                 collect `(defun ,(fn e "run") (cpu n blocks p)
                            (declare (type ,key cpu) (type (integer 0 ,span) n) (type (integer 0 ,(floor span +loops-block+)) blocks)
                                     (type (integer 0 ,+loops-places+) p) (ignorable cpu n blocks p))
                            (with-isa (,isa) ,(loops-run-code e kinds line span from))))
         (defun ,load (cpu words n)
           (declare (type ,key cpu) (type (simple-array ,element (,steps)) words) (type (integer 0 ,steps) n))
           (let ((p 0) (stored 0))
             (declare (type (integer 0 ,+loops-places+) p) (type u32 stored))
             (setq ,length n)
             (dotimes (k n)
               (let* ((insn ,(if (equal element word) `(aref words k) `(wrap ,(isa-word-bits info) (aref words k)))) (memories 0) (more 0)
                      (which ,(decode-tree (isa-insn-list isa) 0
                                           (lambda (i)
                                             (let* ((e (assoc i insns)) (lp (second e)))
                                               `(progn (setq memories ,(memories (assoc i cuts)) more ,(+ (length (lp-kept lp)) (length (lp-picks lp))))
                                                       ,(position e insns))))
                                           (length insns))))
                 (declare (type u32 memories more which))
                 ;; a word of no instruction, one that reads what is stored before, or too much for the list of places
                 (when (or (= which ,(length insns)) (/= (logand memories stored) 0) (> (+ p more) ,+loops-places+))
                   (setq ,length 0)
                   (return-from ,load 0))
                 (setq stored (logior stored (ash memories -16)))
                 (setf (aref ,code (* 2 k)) which (aref ,code (+ (* 2 k) 1)) p)
                 (case which ,@(loop for e in insns for i from 0 collect `(,i (,(fn e "load") cpu insn p))) (t nil))
                 (setq p (min ,+loops-places+ (+ p more)))))
             (if (= ,length n) 1 0)))
         (defun ,(loops-symbol "~A-load" name) (cpu words n)
           ,(format nil "the program of the first N of WORDS is made ready for ~A-RUN -> 1, or 0 where it cannot run this way" name)
           (declare (type ,key cpu) (type (simple-array ,element (,steps)) words) (type (integer 0 ,steps) n))
           (setq ,full 0)
           (let ((ready (,load cpu words n)))
             (declare (type u32 ready))
             (when (= ,full 1)
               (setq ,@(loop for (nil . l) in kinds append (list (ll-free l) (ll-named l) (ll-used l) 0)) ready (,load cpu words n)))
             ready))
         (defun ,(loops-symbol "~A-run" name) (cpu n)
           "the program that is ready over the pixels 0 to N - 1 of the lines"
           (declare (type ,key cpu) (type (integer 0 ,span) n))
           (let ((blocks (ash (+ n ,(1- +loops-block+)) ,(- (1- (integer-length +loops-block+))))))
             (declare (type (integer 0 ,(floor span +loops-block+)) blocks))
             (dotimes (k ,length)
               (let ((p (min ,+loops-places+ (aref ,code (+ (* 2 k) 1)))))
                 (declare (type (integer 0 ,+loops-places+) p))
                 (case (aref ,code (* 2 k)) ,@(loop for e in insns for i from 0 collect `(,i (,(fn e "run") cpu n blocks p))) (t nil)))))
           nil)))))

(defvar *pixel-loops-take* nil "in the build step that writes loops into a file: a function of their name and code, which are not defined then")

(defmacro define-pixel-loops (name isa &rest options)
  (let ((code `(pixel-loops-code ,name ,isa ,@options)))
    (if *pixel-loops-take* (progn (funcall *pixel-loops-take* name (macroexpand-1 code)) nil) code)))
