;;;; shiftrange.lisp - a sign extension and a MIN that ranges make no-ops fold, and a shift by a register count refused with its name.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The generic part of G10 of Maty's RV32I on the UNIVAC 1219 survey. The 1219's RSHA is (ash (sext 36 a)
;;;; (- (min k 36))). For a guest's clean 32-bit value a and a 5-bit count k, (sext 36 a) is a and (min k 36) is
;;;; k, so the body is the guest's logical shift right. SIMP now folds both where CONST-RANGE proves them. A
;;;; shift by a register count, which the 1219 has not, is refused with that reason (GUEST-SEARCH-ENTRY). The
;;;; 1219's coverage itself waits for a 1219 host layer in the tree. Each value is checked against the form
;;;; written here.

(in-package :isel)

(defun shiftrange-check (what got want)
  (format t "~A: ~S~%" what got)
  (unless (equal got want) (error "~A: ~S, not ~S" what got want)))

(let ((*field-widths* '((k . 5) (shamt . 5))))
  (shiftrange-check "simp (sext 36 (wrap 32 x))" (simp '(sext 36 (wrap 32 x))) '(wrap 32 x))
  ;; the sign bit can be set: kept
  (shiftrange-check "simp (sext 32 (wrap 32 x))" (simp '(sext 32 (wrap 32 x))) '(sext 32 x))
  (shiftrange-check "simp (min k 36)" (simp '(min k 36)) 'k)
  (shiftrange-check "simp (min 36 k)" (simp '(min 36 k)) 'k)
  ;; k may pass 20: kept
  (shiftrange-check "simp (min k 20)" (simp '(min k 20)) '(min k 20))
  ;; the 1219's RSHA of a clean 32-bit value by a 5-bit count: neither the sign extension nor the MIN is left
  (let ((rsha (simp '(wrap 36 (ash (sext 36 (wrap 32 x)) (- (min k 36)))))))
    (format t "rsha of a 32-bit value: ~S~%" rsha)
    (when (or (mentions-p rsha '(sext)) (mentions-p rsha '(min)))
      (error "rsha: a SEXT or a MIN is left: ~S" rsha))))

;; a shift by a register count: found, and named in the refusal; a shift by a field: not
(shiftrange-check "register-count-shift of SLL"
                  (register-count-shift '(wrap 32 (ash (:reg rs1) (logand (:reg rs2) 31))))
                  '(ash (:reg rs1) (logand (:reg rs2) 31)))
(shiftrange-check "register-count-shift of SLLI" (register-count-shift '(wrap 32 (ash (:reg rs1) shamt))) nil)
(shiftrange-check "refusal of SLL"
                  (guest-search-entry 'sll t (list (list nil (list (cons '(:gpr rd) '(wrap 32 (ash (:reg rs1) (logand (:reg rs2) 31)))))
                                                         nil))
                                      nil)
                  '(sll :refused "no covering: a shift by a register count, which the host's tiles do not cover"))
(shiftrange-check "refusal of SLLI"
                  (guest-search-entry 'slli t (list (list nil (list (cons '(:gpr rd) '(wrap 32 (ash (:reg rs1) shamt))))
                                                          nil))
                                      nil)
                  '(slli :refused "no covering: the host's tiles cover none of its cases"))

;; UWIDTH of a quotient and a remainder of values that are never negative (the Allegrex's DIVU writes them to
;; LO and HI with no wrap). The quotient's bound only where the divisor's range excludes 0 (at 0 Lisp's
;; TRUNCATE has no value, a prover's division one of its own): a divisor of (+ 1 (wrap 16 ...)) has one, a register
;; alone none; the bound proved, (wrap 32 x) equal to x. The remainder's spelled form
;; (- a (* (truncate a b) b)): its lemma is independent of the width, 0 <= r < b for b > 0, and r = a for b = 0
;; whatever the quotient there is (it is multiplied by 0), so r < 2^w for every a below 2^w. The prover answers
;; :unknown at 32 bits; the lemma's test is exhaustive at 8 bits, every a and b, both orders of the product
(shiftrange-check "uwidth of a quotient whose divisor may be 0"
                  (uwidth '(truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))) nil)
(let* ((x '(truncate (wrap 32 (:reg 1)) (+ 1 (wrap 16 (:reg 2)))))
       (r (prove-same `(wrap 32 ,x) x :reg-width 64)))
  (shiftrange-check (format nil "uwidth ~S" x) (uwidth x) 32)
  (format t "  proved: ~S~%" (car r))
  (unless (eq (car r) :proved) (error "~S: ~S" x r)))
;; the else arm of a zero test: a value never negative that is not 0 is at least 1, a fact of the held-width
;; scan alone (ZERO-TEST-FACTS, UWIDTH-BY-ARMS; TEST-RANGES makes none), so the quotient by it has its bound
;; there; a value that may be negative gets no fact
(shiftrange-check "zero-test-facts of a false (= (wrap 32 b) 0)" (zero-test-facts '(= (wrap 32 (:reg 2)) 0) nil #'uwidth)
                  '(((wrap 32 (:reg 2)) 1)))
(shiftrange-check "zero-test-facts of a false (= (sext 32 b) 0)" (zero-test-facts '(= (sext 32 (:reg 2)) 0) nil #'uwidth) nil)
(shiftrange-check "test-ranges of a false (= (wrap 32 b) 0)" (test-ranges '(= (wrap 32 (:reg 2)) 0) nil) nil)
(shiftrange-check "uwidth-by-arms of a quotient in its divisor's zero test's else arm"
                  (uwidth-by-arms '(if (= (wrap 32 (:reg 2)) 0) (wrap 32 (:reg 1))
                                    (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))))
                  32)
(shiftrange-check "uwidth-by-arms of a quotient with no zero test"
                  (uwidth-by-arms '(truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))) nil)
(dolist (x '((- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 2))))
             (- (wrap 32 (:reg 1)) (* (wrap 32 (:reg 2)) (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))))))
  (shiftrange-check (format nil "uwidth ~S" x) (uwidth x) 32))
(let ((bad 0) (n 0))
  (dotimes (a 256)
    (dotimes (b 256)
      ;; at b = 0 any quotient: the largest of 8 bits, and 0
      (dolist (q (if (zerop b) '(0 255) (list (truncate a b))))
        (dolist (r (list (- a (* q b)) (- a (* b q))))
          (incf n)
          (unless (and (>= r 0) (< r 256) (or (zerop b) (< r b)) (or (plusp b) (= r a))) (incf bad))))))
  (format t "the remainder's lemma at 8 bits: ~D of ~D hold~%" (- n bad) n)
  (unless (zerop bad) (error "the remainder's lemma fails ~D times at 8 bits" bad)))
;; not a remainder: another quotient, or another divisor
(shiftrange-check "uwidth of a difference with another divisor"
                  (uwidth '(- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 3)))))
                  nil)
;; nested wrap: uwidth is the minimum of the outer wrap and the inner value's uwidth (silent: golden output preserved)
(unless (and (eql (uwidth '(wrap 64 (wrap 32 (:reg 1)))) 32)
             (eql (uwidth '(wrap 64 (wrap 32 (:reg 1)))) (uwidth '(wrap 32 (:reg 1))))
             (eql (uwidth '(wrap 16 (wrap 32 (:reg 1)))) 16)
             (eql (uwidth '(wrap 64 (:reg 1))) 64)
             (let ((*fexact-bindings* '((v (wrap 64 (let ((s (wrap 64 (:reg 1)))) (wrap 32 s))) . nil))))
               (eql (fexact-int-width 'v) 32)))
  (error "uwidth of nested wrap mismatch"))

;; One-sided *RANGE-FACTS* ((x lo . nil) / (x nil . hi)): RANGE-BOUNDS, STATIC-DECIDED, SIMP, and
;; COVER-BRANCH termination (including self-referential static-choice alternatives like rotated-word
;; masks where TEST-RANGES emits a one-sided fact). Silent on pass so isel_shiftrange's golden stays
;; focused on the G10 transcript.
(let ((*field-widths* '((mb . 5) (me . 5) (sh . 5))))
  ;; 1. range-bounds vs const-range on one-sided, combined, and contradictory facts
  (let ((*range-facts* '(((wrap 32 (:reg 2)) 1))))
    (multiple-value-bind (lo hi) (range-bounds '(wrap 32 (:reg 2)))
      (unless (and (eql lo 1) (eql hi (1- (ash 1 32))))
        (error "range-bounds of wrapped reg under >=1: (~S ~S)" lo hi)))
    (unless (equal (simp '(min (wrap 32 (:reg 2)) 0)) 0)
      (error "simp min under >=1 failed"))
    (unless (equal (simp '(min 0 (wrap 32 (:reg 2)))) 0)
      (error "simp min(0, x) under >=1 failed")))
  (let ((*range-facts* '(((:reg 2) 1))))
    (multiple-value-bind (lo hi) (range-bounds '(:reg 2))
      (unless (and (eql lo 1) (null hi))
        (error "range-bounds one-sided lower bound: (~S ~S)" lo hi)))
    (when (const-range '(:reg 2))
      (error "const-range must require both bounds on one-sided fact"))
    (unless (equal (simp '(min (:reg 2) 0)) 0)
      (error "simp min with unbounded upper failed")))
  (let ((*range-facts* '(((:reg 2) nil . 31))))
    (multiple-value-bind (lo hi) (range-bounds '(:reg 2))
      (unless (and (null lo) (eql hi 31))
        (error "range-bounds one-sided upper bound: (~S ~S)" lo hi)))
    (unless (equal (simp '(min (:reg 2) 36)) '(:reg 2))
      (error "simp min with unbounded lower failed")))
  (let ((*range-facts* '(((:reg 2) 1) ((:reg 2) nil . 31))))
    (multiple-value-bind (lo hi) (const-range '(:reg 2))
      (unless (and (eql lo 1) (eql hi 31))
        (error "const-range intersecting two one-sided facts: (~S ~S)" lo hi))))
  (let ((*range-facts* '(((:reg 2) 1) ((:reg 2) 0 . 0))))
    (multiple-value-bind (lo hi) (range-bounds '(:reg 2))
      (when (or lo hi)
        (error "contradictory range-bounds should be (nil nil), got (~S ~S)" lo hi))))
  ;; 2. static-decided on comparisons against one-sided facts (including static expressions with nil const-range-1)
  (let* ((m '(logior (ash #xFFFFFFFFFFFFFFFF (- (+ mb 32)))
                     (wrap 64 (ash #xFFFFFFFFFFFFFFFF (- 63 (+ me 32))))))
         (hi-m `(ash ,m -32)))
    (let ((*range-facts* (list (list* hi-m 1 nil))))
      (unless (and (eq (static-decided `(= ,hi-m 0)) nil)
                   (eq (static-decided `(/= ,hi-m 0)) t)
                   (eq (static-decided `(> ,hi-m 0)) t)
                   (eq (static-decided `(>= ,hi-m 0)) t)
                   (eq (static-decided `(< ,hi-m 0)) nil)
                   (eq (static-decided `(<= ,hi-m 0)) nil))
        (error "static-decided failed on one-sided lower bound 1"))
      (let ((s (simp `(wrap 64 ,hi-m))))
        (unless (consp s) (error "simp under one-sided fact failed: ~S" s))))
    ;; 3. cover-branch / vocabulary-alternatives termination on an rlwimi-shaped expression with a
    ;; self-referential branch under one-sided > 0 and under preexisting >= 1 fact
    (let* ((lo '(rotl 32 (:reg 1) sh))
           (expr `(logand (logior (ash ,lo 32) ,lo) ,m))
           (tiles (list (list :op 'and64 :rkind :i64 :params '(a b) :okinds '(:i64 :i64) :body '(logand a b))
                        (list :op 'or64  :rkind :i64 :params '(a b) :okinds '(:i64 :i64) :body '(logior a b))
                        (list :op 'shl64 :rkind :i64 :params '(a k) :okinds '(:i64 :i64) :body '(ash a k))))
           (*tile-source* (lambda () tiles))
           (*tile-cost* (lambda (op kind) (declare (ignore op kind)) 1))
           (*static-p* #'static-p)
           (*leaf-p* (lambda (x kind leaves)
                       (declare (ignore kind leaves))
                       (or (integerp x)
                           (and (consp x) (member (car x) '(:reg rotl)))
                           (static-p x))))
           (*alternatives* (lambda (x kind)
                             (let ((core (vocabulary-alternatives x kind)))
                               (if (equal x expr)
                                   (cons `(if (> ,hi-m 0) ,expr (logand ,lo ,m)) core)
                                   core)))))
      (multiple-value-bind (c p) (cover expr :i64 nil (make-hash-table :test 'equal))
        (unless (and c p)
          (error "cover failed on self-referential one-sided static-choice expression")))
      (let ((*range-facts* (list (list* hi-m 1 nil))))
        (multiple-value-bind (c p) (cover expr :i64 nil (make-hash-table :test 'equal))
          (unless (and c p (null (plan-static-guards p)))
            (error "cover under preexisting one-sided fact failed or kept bogus static guard: ~S ~S" c p)))))))

;; a count that the tests around a shift bound is read as its low bits (core's BOUNDED-COUNTS, which COVER-STRATEGY asks
;; where nothing covers): ARM's shifts by a register's low 8 bits, their carry, ASR's MIN. Each form, what comes of it,
;; and SAT's word that both are the same for every input. The last four stay: no test bounds the count, the bound is
;; the other arm's, the count can be below 0, the bit's place can be
(let ((*print-pretty* nil) (*uwidth-leaf* (lambda (x) (and (consp x) (eq (car x) :reg) 64))))
  (dolist (e '((if (>= (wrap 8 (:reg r)) 32) 0 (wrap 32 (ash (:reg x) (wrap 8 (:reg r)))))
               (if (< (wrap 8 (:reg r)) 33) (ash (wrap 32 (:reg x)) (- (wrap 8 (:reg r)))) 0)
               (wrap 32 (ash (sext 32 (:reg x)) (- (min (wrap 8 (:reg r)) 32))))
               (if (= (wrap 8 (:reg r)) 0) 1 (if (> (wrap 8 (:reg r)) 32) 0 (bit-at (:reg x) (- 32 (wrap 8 (:reg r))))))
               (wrap 32 (ash (:reg x) (wrap 8 (:reg r))))
               (if (>= (wrap 8 (:reg r)) 32) (wrap 32 (ash (:reg x) (wrap 8 (:reg r)))) 0)
               (if (< (sext 8 (:reg r)) 32) (wrap 32 (ash (:reg x) (sext 8 (:reg r)))) 0)
               (if (< (wrap 8 (:reg r)) 40) (bit-at (:reg x) (- 32 (wrap 8 (:reg r)))) 0)))
    (let ((b (core:bounded-counts e #'uwidth)))
      (format t "~(~S~)~%  ~:[-> ~(~S~), ~(~A~)~;as it is~]~%" e (equal b e) b (car (prove-same e b))))))
