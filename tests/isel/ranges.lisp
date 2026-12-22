;; What the cover knows of an exact integer expression's width (src/isel/match.lisp's UWIDTH,
;; tile.lisp's CONST-RANGE), and the widths a choice's test gives to what its branches read
;; (TEST-RANGES, RANGE-ASSUME): a cover reads one expression at a time, so a difference that is
;; never negative on its path is written with its width, and the value is the same for every
;; input. The PPU's lfs and stfs are covered through these (isel_ppu).
(in-package :isel)

(let ((*print-pretty* nil)
      (e '(bit-field d 52 11)))
  ;; 1. widths with no path: a bit field, a sum of one, a count of leading zeros, a choice, a
  ;; shift down by a count that is never negative; a difference that may be negative has none
  (dolist (x (list e `(+ ,e 896) `(- 897 ,e) '(clz 64 (bit-field s 0 23)) '(- (clz 64 (bit-field s 0 23)) 11)
                   `(if (= ,e 0) 0 2047) `(ash (bit-field d 0 52) (- (wrap 5 n))) '(fsign :f64 d)
                   ;; a flush of a denormal is as wide as its operand: of a known one, and of one of no width
                   '(fdaz :f64 (wrap 64 d)) '(fftz :f32 (wrap 32 d)) '(fdaz :f64 d)))
    (format t "width of ~(~S~): ~S, range ~S~%" x (uwidth x) (multiple-value-list (const-range x))))
  ;; 2. what a test says of what it compares, true and false, through and/or as symexec writes them
  (dolist (c (list (list `(> ,e 896) nil) (list `(> (- 897 ,e) 24) nil) (list `(< ,e 255) t) (list `(= ,e 0) t)
                   (list `(= ,e 0) nil) (list `(if (> ,e 896) (> ,e 896) (fzero-p :f64 d)) nil)
                   (list `(if (> ,e 0) (< ,e 255) nil) t) (list `(if (> ,e 0) (< ,e 255) nil) nil) (list `(< 24 ,e) t)))
    (format t "~(~S~) ~:[false~;true~]: ~(~S~)~%" (first c) (second c) (test-ranges (first c) (second c))))
  ;; 3. the widths on a path: stfs's denormalization, its shift count a difference that is at least
  ;; 1 where the exponent is at most 896 and at most 24 inside the inner choice
  (let* ((expr `(if (or (> ,e 896) (fzero-p :f64 d))
                    (logior (ash (bit-field d 62 2) 30) (bit-field d 29 30))
                    (logior (ash (fsign :f64 d) 31)
                            (if (> (- 897 ,e) 24) 0
                                (bit-field (ash (logior ,(ash 1 52) (bit-field d 0 52)) (- (- 897 ,e))) 29 23)))))
         (assumed (range-assume expr)))
    (format t "on its path:~%  ~(~S~)~%" assumed)
    (format t "the same again (no second wrap): ~A~%" (if (equal (range-assume assumed) assumed) "T" "NIL"))
    ;; the same value for every input: every exponent with 6 fractions, both signs
    (let ((fa (eval `(function (lambda (d) ,expr)))) (fb (eval `(function (lambda (d) ,assumed)))) (n 0) (bad 0))
      (dotimes (x 2048)
        (dolist (f (list 0 1 (1- (ash 1 52)) (ash 1 51) #x5555555555555 #x8000020000000))
          (dotimes (s 2)
            (let ((d (logior (ash s 63) (ash x 52) f)))
              (incf n)
              (unless (eql (funcall fa d) (funcall fb d)) (incf bad))))))
      (format t "as written against on its path: ~D doubles, ~D differ~%" n bad))
    ;; outside a choice nothing is assumed
    (format t "the difference alone: ~(~S~)~%" (range-assume `(- 897 ,e)))))

;; UNIFY's identities of a word read through a sign extension or a wrap: a constant in the range where
;; (sext w v) or (wrap w v) changes nothing is v itself (out of range: no match), and (sext w v) against
;; (sext w e) for a sum, difference or product binds v to e wrapped (the normalisation removes that wrap)
(let ((*print-pretty* nil))
  (format t "unify (sext 32 b) 0: ~S~%" (unify '(sext 32 b) 0 '(b) nil))
  (format t "unify (sext 32 b) 2^31: ~S~%" (unify '(sext 32 b) (ash 1 31) '(b) nil))
  (format t "unify (wrap 8 b) 255: ~S~%" (unify '(wrap 8 b) 255 '(b) nil))
  (format t "unify (wrap 8 b) 256: ~S~%" (unify '(wrap 8 b) 256 '(b) nil))
  (format t "unify (sext 32 a) (sext 32 (+ x y)): ~S~%" (unify '(sext 32 a) '(sext 32 (+ x y)) '(a) nil))
  (format t "unify (sext 32 a) (sext 32 x): ~S~%" (unify '(sext 32 a) '(sext 32 x) '(a) nil)))

;; a symbol leaf's width bounds CONST-RANGE only where *RANGE-LEAF* gives it (a lane cover's lane
;; variables and the scalars it lifts): a front-end's *UWIDTH-LEAF* alone leaves the range unknown,
;; so no other cover reads a range it never had
(let ((*print-pretty* nil) (six (lambda (x) (and (eq x 'v) 6))))
  (let ((*uwidth-leaf* six))
    (format t "v under *uwidth-leaf* alone: ~S~%" (multiple-value-list (const-range 'v))))
  (let ((*range-leaf* six))
    (format t "v under *range-leaf*: ~S~%" (multiple-value-list (const-range 'v)))
    (format t "(ash 1 v) under *range-leaf*: ~S~%" (multiple-value-list (const-range '(ash 1 v))))))

;; UNIFY's identity of a value read to its low bits: (ldb (byte w 0) v) against a value whose range is
;; within w bits is v itself: a constant, and an expression that the test of the static choice around it
;; bounds (*RANGE-FACTS*, as tile.lisp's COVER-BRANCH binds them: a host's shift reads its count to five
;; bits, the guest's count is below 32 in that branch). Out of range, in the other branch or with no
;; fact: no match
(let ((*print-pretty* nil) (k '(bit-field word 20 6)))
  (format t "unify (ldb (byte 5 0) c) 31: ~S~%" (unify '(ldb (byte 5 0) c) 31 '(c) nil))
  (format t "unify (ldb (byte 5 0) c) 32: ~S~%" (unify '(ldb (byte 5 0) c) 32 '(c) nil))
  (format t "unify (ldb (byte 5 0) c) ~(~S~), no fact: ~S~%" k (unify '(ldb (byte 5 0) c) k '(c) nil))
  (let ((*range-facts* (test-ranges `(< ,k 32) t)))
    (format t "the same where (< k 32) holds: ~S~%" (unify '(ldb (byte 5 0) c) k '(c) nil))
    (format t "(ldb (byte 4 0) c) there: ~S~%" (unify '(ldb (byte 4 0) c) k '(c) nil)))
  (let ((*range-facts* (test-ranges `(< ,k 32) nil)))
    (format t "the same where it does not: ~S~%" (unify '(ldb (byte 5 0) c) k '(c) nil)))
  (format t "an (ldb (byte 5 0) x) is matched as written: ~S~%"
          (unify '(ldb (byte 5 0) c) '(ldb (byte 5 0) x) '(c) nil)))

;; a count read through a mask of k bits, x86's SHR r/m32, CL once STRIP-OPERAND-WRAPS (host.lisp) drops CL's
;; own wrap under it: UNIFY takes (logand c 2^k - 1) as (wrap k c), the guest's count (wrap 5 (- y)) of the
;; SPU's ROTHM binding c to (- y) (another width: no match), and MODULAR-WIDTH says the tile reads c modulo
;; 2^5, so a 32-bit register may hold (- y) wrapped (host.lisp's bind targets); unmasked, it says nothing
(let ((*print-pretty* nil))
  (format t "unify (logand c 31) (wrap 5 (- y)): ~S~%" (unify '(logand c 31) '(wrap 5 (- y)) '(c) nil))
  (format t "unify (logand c 31) (wrap 6 (- y)): ~S~%" (unify '(logand c 31) '(wrap 6 (- y)) '(c) nil))
  (format t "c's modular width in (ash d (- (logand c 31))): ~S~%" (modular-width 'c '(ash d (- (logand c 31)))))
  (format t "c's modular width in (ash d (- c)): ~S~%" (modular-width 'c '(ash d (- c)))))
;; one less than a power of two by a field (a mask of the field's width: the PowerPC's srawi carry): 0 to 2^31 - 1
(let ((*print-pretty* nil) (*field-widths* '((sh . 5))))
  (format t "range of (1- (ash 1 sh)), sh a 5-bit field: ~S~%" (multiple-value-list (const-range '(1- (ash 1 sh))))))
;; a complement of a constant (a vector's alignment mask, (lognot 15)): -16
(let ((*print-pretty* nil))
  (format t "range of (lognot 15): ~S~%" (multiple-value-list (const-range '(lognot 15)))))
;; a field immediate: a value of an instruction's fields alone, its range found by computing it at each of
;; their values (FIELD-IMMEDIATE-RANGE) where the range of its forms has none or one past 64 bits. A64's
;; DecodeBitMasks (src/isa/a64/int.lisp, BIT-MASK) of N, imms and immr, 13 bits: the element size, a mask
;; of ones, the replicated wmask below 2^64 (its forms' product bound is past 2^128); a shift by a field's
;; power of two past *FIELD-IMMEDIATE-MAX-BITS*, and a register read, have none
(let* ((*print-pretty* nil) (*field-widths* '((n . 1) (immr . 6) (imms . 6) (word . 32)))
       (len '(- (integer-length (logior (ash n 6) (logxor imms 63))) 1))
       (s `(logand imms (ones ,len))) (r `(logand immr (ones ,len))) (e `(ash 1 ,len))
       (elem `(logior (ash (ones (+ ,s 1)) (- ,r)) (ash (logand (ones (+ ,s 1)) (ones ,r)) (- ,e ,r))))
       (wmask `(* ,elem (floor (ones 64) (ones ,e)))))
  (dolist (c (list (cons "esize" e) (cons "ones(s + 1)" `(ones (+ ,s 1))) (cons "esize - r" `(- ,e ,r))
                   (cons "wmask" wmask) (cons "(ones (ash 1 immr))" '(ones (ash 1 immr)))
                   (cons "(floor 64 (logand imms 3))" '(floor 64 (logand imms 3)))
                   (cons "(+ (wrap 64 (:reg 1)) (ones imms))" '(+ (wrap 64 (:reg 1)) (ones imms)))
                   (cons "(logand word (ones imms)), word 32 bits" '(logand word (ones imms)))))
    (format t "field immediate ~A: range ~S, by its forms ~S~%" (car c) (multiple-value-list (const-range (cdr c)))
            (multiple-value-list (const-range-forms (cdr c)))))
  ;; the prover: a shift whose count is such a value, in an exact context (the guest's own spelling, A64's
  ;; ORR (immediate)), its count's vector past 8 bits: at the width of the count's values, so proved
  (format t "x or wmask against x or (wrap 64 wmask): ~S~%"
          (prove-same `(logior (wrap 64 (:reg 1)) ,wmask) `(logior (wrap 64 (:reg 1)) (wrap 64 ,wmask))
                      :fields '((n . 1) (immr . 6) (imms . 6))
                      :assume `(and (= n 1) (not (= (logand imms (ones ,len)) (ones ,len)))))))
;; a rotate of a power of two bits by a static count that may pass the width (A64's 32-bit UBFM rotates by
;; immr's 6 bits): also the rotate by the count's low bits, which a host's rotate by an immediate reads
(let ((*print-pretty* nil) (*field-widths* '((immr . 6) (sh . 5))))
  (dolist (x '((rotr 32 (:reg 1) immr) (rotl 64 (:reg 1) immr) (rotr 32 (:reg 1) sh)))
    (format t "rotate ~(~S~): ~(~S~)~%" x
            (remove-if-not (lambda (a) (and (consp a) (member (car a) '(rotl rotr)))) (vocabulary-alternatives x :i64)))))
;; ranges, widths and SIMP against the values themselves, counted: F of 3 bits and G of 4, every pair of them
(defun range-count (x)
  "the least and the greatest value of X, and whether SIMP's form of it is X everywhere"
  (let ((f (eval `(function (lambda (f g) (declare (ignorable f g)) ,x)))) (s (eval `(function (lambda (f g) (declare (ignorable f g)) ,(simp x)))))
        (lo nil) (hi nil) (same t))
    (dotimes (k 128 (values lo hi same))
      (let ((v (funcall f (ldb (byte 3 0) k) (ash k -3))))
        (unless (eql v (funcall s (ldb (byte 3 0) k) (ash k -3))) (setq same nil))
        (setq lo (if lo (min lo v) v) hi (if hi (max hi v) v))))))
(let ((*print-pretty* nil) (*field-widths* '((f . 3) (g . 4))))
  ;; a minimum and a maximum by a choice, all sixteen ways to write one, of a form and of a bare field: a strict test
  ;; leaves the bound to the other arm (a test says nothing of a bare field: TEST-RANGES)
  (dolist (op '(< <= > >=))
    (dolist (test '((v 4) (4 v)))
      (dolist (arms '((v 4) (4 v)))
        (let* ((x `(if (,op ,@test) ,@arms)) (form (subst '(wrap 3 f) 'v x)) (field (subst 'f 'v x)))
          (format t "~(~S~): range ~S, of a field ~S, counted ~S~%" x (multiple-value-list (const-range form))
                  (multiple-value-list (const-range field)) (subseq (multiple-value-list (range-count form)) 0 2))))))
  ;; random bodies
  (let ((seed 20261222) (known 0) (wide 0) (bad nil) (n 30000))
    (labels ((rnd (n) (setq seed (mod (+ (* seed 6364136223846793005) 1442695040888963407) (ash 1 64))) (mod (ash seed -20) n))
             (pick (l) (nth (rnd (length l)) l))
             (const () (pick '(-9 -8 -5 -1 0 1 2 3 4 5 7 8 15 16 17)))
             (test (d) (let ((c (list (pick '(< <= > >= < > = /=)) (body d) (if (= (rnd 3) 0) (body d) (const)))))
                         (case (rnd 8) (0 `(not ,c)) (1 `(and ,c (< ,(body d) ,(const)))) (2 `(or ,c (> ,(body d) ,(const)))) (t c))))
             (body (d)
               (if (or (= d 0) (= (rnd 6) 0))
                   (pick (list 'f 'g '(wrap 3 f) '(wrap 4 g) '(sext 3 f) '(- g 7) (const)))
                   (let ((a (body (1- d))) (b (if (= (rnd 2) 0) (body (1- d)) (const))))
                     (case (rnd 24)
                       ((0 1) `(+ ,a ,b)) ((2 3) `(- ,a ,b)) (4 `(* ,a ,b)) (5 `(min ,a ,b)) (6 `(max ,a ,b)) (7 `(abs ,a))
                       (8 `(ash ,a ,(- (rnd 6)))) (9 `(ash ,a ,(rnd 5))) (10 `(ash ,a (- f))) (11 `(logand ,a ,b)) (12 `(logior ,a ,b))
                       (13 `(logxor ,a ,b)) (14 `(lognot ,a)) (15 `(wrap ,(1+ (rnd 6)) ,a)) (16 `(sext ,(1+ (rnd 6)) ,a))
                       (17 `(,(pick '(mod floor)) ,a ,(1+ (rnd 9)))) (18 `(,(pick '(sats satu)) ,(1+ (rnd 5)) ,a))
                       ;; a clamp by a choice, its bound a constant or not
                       ((19 20 21) `(if (,(pick '(< <= > >=)) ,a ,b) ,@(if (= (rnd 2) 0) (list a b) (list b a))))
                       (t `(if ,(test (1- d)) ,a ,b)))))))
      (dotimes (k n)
        (let ((x (body 4)))
          (multiple-value-bind (l h) (const-range x)
            (let ((w (uwidth x)))
              (multiple-value-bind (lo hi same) (range-count x)
                (when l (incf known)) (when w (incf wide))
                (unless (and same (or (null l) (<= l lo hi h)) (or (null w) (and (>= lo 0) (<= (integer-length hi) w)))) (push x bad))))))))
    (format t "~D random bodies on all 128 values: ~D with a range, ~D with a width; a value outside, or changed by SIMP: ~D~%" n known wide (length bad))
    (loop for x in bad repeat 3 do (format t "  ~(~S~): ~S, ~S, counted ~S~%" x (multiple-value-list (const-range x)) (uwidth x) (multiple-value-list (range-count x))))))
