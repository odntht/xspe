;;;; decimal.lisp - S/370 decimal instructions: AP SP ZAP CP MP DP SRP, PACK UNPK MVO MVN MVZ, ED EDMK.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [S370POP] (GA22-7000-10), chapter 8 "Decimal Instructions"
;;;; (8-1 to 8-12) and chapter 7 (MVN, MVO 7-27; MVZ 7-28; PACK 7-30;
;;;; UNPK 7-40). [HYPERION] (decimal.c, general1.c) was read as a cross-check
;;;; of facts only; no code of it is here.
;;;;
;;;; Packed format [S370POP] 8-1: one to 16 bytes, two digits a byte, the
;;;; rightmost nibble the sign. Digits are 0-9; signs are A C E F (plus) and
;;;; B D (minus). Results get the preferred codes C and D. A field of N bytes
;;;; has 2N-1 digits, at most 31, so its magnitude (< 10^31 < 2^104) and the
;;;; raw field (128 bits) each fit in a u128.
;;;;
;;;; Operands of the decimal-arithmetic instructions are read whole into
;;;; locals before any store. With operands that do not overlap, or that have
;;;; coincident rightmost bytes, or (ZAP) a first operand whose rightmost
;;;; byte is to the right of the second's, this gives the result "as if
;;;; operands were processed right to left" [S370POP] 8-3. An invalid code is
;;;; a data exception (code 7) before any store: the manual suppresses the
;;;; operation for a bad sign and terminates it for a bad digit; no store is
;;;; one of the results that termination allows.
;;;;
;;;; PACK, UNPK, MVO, MVN and MVZ are defined byte by byte for overlapping
;;;; fields [S370POP] 7-27, 7-28, 7-30, 7-40: they fetch and store one byte
;;;; at a time, in the order of their pages, and check no codes.
;;;;
;;;; Decimal overflow (code 10) is taken after the result is stored, when the
;;;; program-mask bit for decimal overflow (PSW bit 37, value 4 of the
;;;; four-bit PM) is one [S370POP] 8-2. Decimal divide is code 11.

(in-package :isa.s390)

;;; ---- Helpers ---------------------------------------------------------------

;; before the first store of a move that goes right to left (MVO, PACK, UNPK): the first operand's N1 bytes at A1, and
;; of the second operand's N2 bytes at A2 the rightmost, at most USED, that the first has room for
(defmacro probe-move (a1 n1 a2 n2 used)
  (let ((n (gensym "N")))
    `(let ((,n (min ,n2 ,used)))
       (probe-fetch (dec-addr ,a2 (- ,n2 ,n)) ,n)
       (probe-store ,a1 ,n1))))

;; the address K bytes after A, in the addressing mode
(defmacro dec-addr (a k) `(s390-mask-addr cpu (wrap 64 (+ ,a ,k))))

;; the N bytes at A (N <= 16), the leftmost the most significant
(defmacro dec-fetch (a n)
  (let ((v (gensym "V")) (k (gensym "K")) (av (gensym "A")) (nv (gensym "N")))
    `(let ((,v 0) (,av ,a) (,nv ,n))
       (declare (type (unsigned-byte 128) ,v) (type (unsigned-byte 64) ,av))
       (dotimes (,k ,nv)
         (setq ,v (wrap 128 (logior (ash ,v 8) (mem 8 (dec-addr ,av ,k))))))
       ,v)))

;; store the low N bytes of V at A (N <= 16), the leftmost the most significant
(defmacro dec-store (a n v)
  (let ((vv (gensym "V")) (k (gensym "K")) (av (gensym "A")) (nv (gensym "N")))
    `(let ((,vv ,v) (,av ,a) (,nv ,n))
       (declare (type (unsigned-byte 128) ,vv) (type (unsigned-byte 64) ,av))
       (probe-store ,av ,nv)
       (dotimes (,k ,nv)
         (set-mem 8 (dec-addr ,av (- ,nv 1 ,k)) (wrap 8 ,vv))
         (setq ,vv (ash ,vv -8))))))

;; decimal overflow: the program interruption when the PM bit is one [S370POP] 8-2
(defmacro dec-overflow-trap ()
  `(when (/= (logand (s390-pm cpu) 4) 0) (raise :decimal-overflow)))

(defun s390-pow10 (k)
  "10^K for K <= 32 (10^32 < 2^107)."
  (declare (type (unsigned-byte 8) k))
  (let ((p 1))
    (declare (type (unsigned-byte 128) p))
    (dotimes (i k) (setq p (wrap 128 (* p 10))))
    p))

(defun s390-dec-valid (v n)
  "1 when the N-byte packed field V has a sign code (A-F) and a digit code (0-9) in each digit place [S370POP] 8-2."
  (declare (type (unsigned-byte 128) v) (type (unsigned-byte 8) n))
  (let ((ok (if (>= (logand v 15) 10) 1 0)) (x (ash v -4)))
    (declare (type (unsigned-byte 1) ok) (type (unsigned-byte 128) x))
    (dotimes (k (- (* 2 n) 1))
      (when (> (logand x 15) 9) (setq ok 0))
      (setq x (ash x -4)))
    ok))

(defun s390-dec-neg (v)
  "1 when the sign nibble of packed V is a minus code (B or D) [S370POP] 8-2."
  (declare (type (unsigned-byte 128) v))
  (let ((s (logand v 15)))
    (if (or (= s 11) (= s 13)) 1 0)))

(defun s390-dec-mag (v n)
  "The magnitude of the N-byte packed field V (its 2N-1 digits)."
  (declare (type (unsigned-byte 128) v) (type (unsigned-byte 8) n))
  (let ((m 0) (x (ash v -4)) (p 1))
    (declare (type (unsigned-byte 128) m x p))
    (dotimes (k (- (* 2 n) 1))
      (setq m (wrap 128 (+ m (* (logand x 15) p)))
            p (wrap 128 (* p 10))
            x (ash x -4)))
    m))

(defun s390-dec-pack (m neg n)
  "The N-byte packed field of the low 2N-1 digits of M, sign D when NEG is 1, else C."
  (declare (type (unsigned-byte 128) m) (type (unsigned-byte 1) neg) (type (unsigned-byte 8) n))
  (let ((r (if (= neg 1) 13 12)) (x m) (sh 4))
    (declare (type (unsigned-byte 128) r x) (type (unsigned-byte 8) sh))
    (dotimes (k (- (* 2 n) 1))
      (setq r (logior r (wrap 128 (ash (rem x 10) sh)))
            x (floor x 10)
            sh (+ sh 4)))
    r))

(defun s390-dec-cc (m neg ovf)
  "CC of a decimal result: 3 overflow, 0 zero, 1 less than zero, 2 greater than zero [S370POP] 8-5."
  (declare (type (unsigned-byte 128) m) (type (unsigned-byte 1) neg ovf))
  (cond ((= ovf 1) 3) ((= m 0) 0) ((= neg 1) 1) (t 2)))

;; AP, SP and ZAP [S370POP] 8-5, 8-11, 8-12. SUB 1 negates the second
;; operand; ZERO 1 adds the second operand to zero and does not fetch or
;; check the first. The low 2N1-1 digits of the sum are stored; on an
;; overflow the sign is the true sum's, else a zero is plus.
(defmacro dec-add (sub zero)
  `(let* ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n1 (+ l1 1)) (n2 (+ l2 1))
          ,@(unless zero '((v1 (dec-fetch a1 n1))))
          (v2 (dec-fetch a2 n2)))
     (declare (type (unsigned-byte 128) ,@(unless zero '(v1)) v2))
     (when (or ,@(unless zero '((= (s390-dec-valid v1 n1) 0)))
               (= (s390-dec-valid v2 n2) 0))
       (raise :data))
     (let* ((m1 ,(if zero 0 '(s390-dec-mag v1 n1)))
            (s1 ,(if zero 0 '(s390-dec-neg v1)))
            (m2 (s390-dec-mag v2 n2))
            (s2 ,(if sub '(logxor (s390-dec-neg v2) 1) '(s390-dec-neg v2)))
            (m 0) (neg 0))
       (declare (type (unsigned-byte 128) m1 m2 m) (type (unsigned-byte 1) s1 s2 neg))
       (cond ((= s1 s2) (setq m (wrap 128 (+ m1 m2)) neg s1))
             ((>= m1 m2) (setq m (wrap 128 (- m1 m2)) neg s1))
             (t (setq m (wrap 128 (- m2 m1)) neg s2)))
       (let* ((lim (s390-pow10 (- (* 2 n1) 1)))
              (ovf (if (>= m lim) 1 0))
              (r (rem m lim))
              (rs (if (and (= ovf 0) (= r 0)) 0 neg)))
         (declare (type (unsigned-byte 128) lim r) (type (unsigned-byte 1) ovf rs))
         (dec-store a1 n1 (s390-dec-pack r rs n1))
         (set-cc (s390-dec-cc r rs ovf))
         (when (= ovf 1) (dec-overflow-trap))))))

;; MP and DP: the second operand at most 8 bytes and shorter than the first,
;; else a specification exception [S370POP] 8-6, 8-10
(defmacro dec-check-lengths ()
  `(when (or (> l2 7) (<= l1 l2)) (raise :specification)))

;;; ---- Decimal arithmetic ----------------------------------------------------

(defs390 ap (:since :s360) (:doc "Add Decimal [S370POP] 8-5")
  (dec-add nil nil))

(defs390 sp (:since :s360) (:doc "Subtract Decimal [S370POP] 8-11")
  (dec-add t nil))

(defs390 zap (:since :s360) (:doc "Zero and Add [S370POP] 8-12")
  (dec-add nil t))

;; [S370POP] 8-5: algebraic; a minus zero equals a plus zero; CC 0 equal,
;; 1 first low, 2 first high
(defs390 cp (:since :s360) (:doc "Compare Decimal [S370POP] 8-5")
  (let* ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n1 (+ l1 1)) (n2 (+ l2 1))
         (v1 (dec-fetch a1 n1)) (v2 (dec-fetch a2 n2)))
    (declare (type (unsigned-byte 128) v1 v2))
    (when (or (= (s390-dec-valid v1 n1) 0) (= (s390-dec-valid v2 n2) 0))
      (raise :data))
    (let* ((m1 (s390-dec-mag v1 n1)) (m2 (s390-dec-mag v2 n2))
           (e1 (if (= m1 0) 0 (s390-dec-neg v1)))
           (e2 (if (= m2 0) 0 (s390-dec-neg v2))))
      (declare (type (unsigned-byte 128) m1 m2) (type (unsigned-byte 1) e1 e2))
      (set-cc (cond ((/= e1 e2) (if (= e1 1) 1 2))
                    ((= m1 m2) 0)
                    ((= e1 0) (if (< m1 m2) 1 2))
                    (t (if (> m1 m2) 1 2)))))))

;; [S370POP] 8-10: the multiplicand needs as many leftmost zero bytes as
;; the multiplier has bytes (else a data exception), so the product
;; (< 10^(2*L1)) fits; its sign follows algebra even for a zero. CC unchanged.
(defs390 mp (:since :s360) (:doc "Multiply Decimal [S370POP] 8-10")
  (dec-check-lengths)
  (let* ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n1 (+ l1 1)) (n2 (+ l2 1))
         (v1 (dec-fetch a1 n1)) (v2 (dec-fetch a2 n2)))
    (declare (type (unsigned-byte 128) v1 v2))
    (when (or (= (s390-dec-valid v1 n1) 0) (= (s390-dec-valid v2 n2) 0)
              (/= (ash v1 (- (* 8 (- n1 n2)))) 0))
      (raise :data))
    (let ((m (wrap 128 (* (s390-dec-mag v1 n1) (s390-dec-mag v2 n2))))
          (neg (logxor (s390-dec-neg v1) (s390-dec-neg v2))))
      (declare (type (unsigned-byte 128) m) (type (unsigned-byte 1) neg))
      (dec-store a1 n1 (s390-dec-pack m neg n1)))))

;; [S370POP] 8-5, 8-6: the quotient (N1-N2 bytes) leftmost and the
;; remainder (N2 bytes) rightmost in the first operand. A zero divisor or a
;; quotient of more than 2(N1-N2)-1 digits is a decimal-divide exception,
;; nothing stored. The quotient's sign follows algebra and the remainder's is
;; the dividend's, also for zeros. CC unchanged.
(defs390 dp (:since :s360) (:doc "Divide Decimal [S370POP] 8-5")
  (dec-check-lengths)
  (let* ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n1 (+ l1 1)) (n2 (+ l2 1))
         (v1 (dec-fetch a1 n1)) (v2 (dec-fetch a2 n2)))
    (declare (type (unsigned-byte 128) v1 v2))
    (when (or (= (s390-dec-valid v1 n1) 0) (= (s390-dec-valid v2 n2) 0))
      (raise :data))
    (let* ((m1 (s390-dec-mag v1 n1)) (m2 (s390-dec-mag v2 n2))
           (s1 (s390-dec-neg v1)) (s2 (s390-dec-neg v2))
           (nq (- n1 n2)))
      (declare (type (unsigned-byte 128) m1 m2) (type (unsigned-byte 1) s1 s2))
      (when (= m2 0) (raise :decimal-divide))
      (let ((q (floor m1 m2)) (r (rem m1 m2)))
        (declare (type (unsigned-byte 128) q r))
        (when (>= q (s390-pow10 (- (* 2 nq) 1))) (raise :decimal-divide))
        (dec-store a1 n1 (logior (wrap 128 (ash (s390-dec-pack q (logxor s1 s2) nq) (* 8 n2)))
                                 (s390-dec-pack r s1 n2)))))))

;; [S370POP] 8-10, 8-11: bits 26-31 of the second-operand address are a
;; signed shift count (positive left). A right shift adds the rounding digit
;; I3 (field m2) to the leftmost digit shifted out. A nonzero digit shifted
;; out to the left is an overflow: the result keeps the original sign with
;; the preferred code. Without overflow a zero is plus.
(defs390 srp (:since :s370) (:doc "Shift and Round Decimal [S370POP] 8-10")
  (let* ((a1 (ea-bd b1 d1)) (n1 (+ l1 1))
         (sh (sext 6 (ea-bd b2 d2)))
         (v1 (dec-fetch a1 n1)))
    (declare (type (unsigned-byte 128) v1))
    (when (or (= (s390-dec-valid v1 n1) 0) (> m2 9))
      (raise :data))
    (let* ((m (s390-dec-mag v1 n1)) (neg (s390-dec-neg v1))
           (nd (- (* 2 n1) 1)) (ovf 0) (r 0))
      (declare (type (unsigned-byte 128) m r) (type (unsigned-byte 1) neg ovf))
      (cond ((< sh 0)
             (let ((s (- sh)))
               (setq r (floor (wrap 128 (+ m (* m2 (s390-pow10 (- s 1))))) (s390-pow10 s)))))
            ((>= sh nd)
             (setq ovf (if (= m 0) 0 1) r 0))
            (t
             (let ((lim (s390-pow10 (- nd sh))))
               (declare (type (unsigned-byte 128) lim))
               (setq ovf (if (>= m lim) 1 0)
                     r (wrap 128 (* (rem m lim) (s390-pow10 sh)))))))
      (let ((rs (if (and (= ovf 0) (= r 0)) 0 neg)))
        (declare (type (unsigned-byte 1) rs))
        (dec-store a1 n1 (s390-dec-pack r rs n1))
        (set-cc (s390-dec-cc r rs ovf))
        (when (= ovf 1) (dec-overflow-trap))))))

;;; ---- Zoned and packed moves (no code checks) -------------------------------

;; [S370POP] 7-27: the numeric (right) four bits of each second-operand byte
;; into the first operand, left to right, each byte stored after its fetches
(defs390 mvn (:since :s360) (:doc "Move Numerics [S370POP] 7-27")
  (let ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n (+ l 1)))
    (probe-fetch a2 n)
    (probe-store a1 n)
    (dotimes (k n)
      (let* ((p1 (dec-addr a1 k))
             (x2 (mem 8 (dec-addr a2 k)))
             (x1 (mem 8 p1)))
        (set-mem 8 p1 (logior (logand x1 #xF0) (logand x2 #x0F)))))))

;; [S370POP] 7-28: as MVN for the zone (left) four bits
(defs390 mvz (:since :s360) (:doc "Move Zones [S370POP] 7-28")
  (let ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n (+ l 1)))
    (probe-fetch a2 n)
    (probe-store a1 n)
    (dotimes (k n)
      (let* ((p1 (dec-addr a1 k))
             (x2 (mem 8 (dec-addr a2 k)))
             (x1 (mem 8 p1)))
        (set-mem 8 p1 (logior (logand x1 #x0F) (logand x2 #xF0)))))))

;; [S370POP] 7-27: the second operand, offset by four bits, to the left of
;; the first operand's rightmost four bits; right to left, a byte stored
;; after its fetch, the left digit of each second-operand byte kept for the
;; next result byte; zeros past the second operand's left end
(defs390 mvo (:since :s360) (:doc "Move with Offset [S370POP] 7-27")
  (let ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n1 (+ l1 1)) (carry 0))
    (declare (type (unsigned-byte 4) carry))
    (probe-move a1 n1 a2 (+ l2 1) n1)
    (dotimes (j n1)
      (let ((p1 (dec-addr a1 (- l1 j)))
            (x2 (if (<= j l2) (mem 8 (dec-addr a2 (- l2 j))) 0)))
        (if (= j 0)
            (set-mem 8 p1 (logior (ash (logand x2 15) 4) (logand (mem 8 p1) 15)))
            (set-mem 8 p1 (logior (ash (logand x2 15) 4) carry)))
        (setq carry (ash x2 -4))))))

;; [S370POP] 7-30: zoned to packed, right to left. The rightmost byte's
;; nibbles swap (zone as sign); each other result byte takes the numeric
;; bits of two second-operand bytes, stored after their fetches
(defs390 pack (:since :s360) (:doc "Pack [S370POP] 7-30")
  (let ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2)) (n1 (+ l1 1)))
    (probe-move a1 n1 a2 (+ l2 1) (+ (* 2 l1) 1))
    (dotimes (j n1)
      (let ((p1 (dec-addr a1 (- l1 j))))
        (if (= j 0)
            (let ((x (mem 8 (dec-addr a2 l2))))
              (set-mem 8 p1 (logior (ash (logand x 15) 4) (ash x -4))))
            (let* ((i (- (* 2 j) 1))
                   (lo (if (<= i l2) (logand (mem 8 (dec-addr a2 (- l2 i))) 15) 0))
                   (hi (if (<= (+ i 1) l2) (logand (mem 8 (dec-addr a2 (- l2 (+ i 1)))) 15) 0)))
              (set-mem 8 p1 (logior (ash hi 4) lo))))))))

;; [S370POP] 7-40: packed to zoned, right to left. The rightmost byte's
;; nibbles swap (sign as zone); each other second-operand byte gives two
;; result bytes with zone F, stored after its one fetch
(defs390 unpk (:since :s360) (:doc "Unpack [S370POP] 7-40")
  (let* ((a1 (ea-bd b1 d1)) (a2 (ea-bd b2 d2))
         (x0 (mem 8 (dec-addr a2 l2))))
    (probe-move a1 (+ l1 1) a2 (+ l2 1) (+ 1 (ash (+ l1 1) -1)))
    (set-mem 8 (dec-addr a1 l1) (logior (ash (logand x0 15) 4) (ash x0 -4)))
    (let ((k 1) (j 1))
      (loop while (<= j l1) do
        (let ((x (if (<= k l2) (mem 8 (dec-addr a2 (- l2 k))) 0)))
          (set-mem 8 (dec-addr a1 (- l1 j)) (logior #xF0 (logand x 15)))
          (when (< j l1)
            (set-mem 8 (dec-addr a1 (- l1 (+ j 1))) (logior #xF0 (ash x -4))))
          (setq j (+ j 2) k (+ k 1)))))))

;;; ---- EDIT and EDIT AND MARK -------------------------------------------------

;; [S370POP] 8-6 to 8-9, figure "Summary of Editing Functions". The first
;; pattern byte is the fill byte. 20 digit selector, 21 significance
;; starter, 22 field separator, any other a message byte. A source byte is
;; fetched once: its left digit is examined first (a code above 9 is a data
;; exception) and its right four bits then: a sign (A-F) ends the byte, and
;; a plus sign turns the significance indicator off after the examination;
;; a digit stays for the next selector. CC: 0 last field zero or empty,
;; 1 nonzero with the indicator on, 2 nonzero with it off. With MARK, GR1
;; gets the address of the rightmost digit made significant while the
;; indicator was off (bits 8-31 in the 24-bit mode).
;; The source bytes used depend on the pattern and on the signs met, so a source of up to N bytes that crosses a 2K
;; block is gone through once without a store ([S370POP] 5-12, "Trial Execution for Editing Instructions").
(defmacro dec-edit-trial ()
  (if *s390-bus-on*
      '(when (crosses-block-p (ea-bd b2 d2) (+ l 1))
         (let ((s (ea-bd b2 d2)) (half 0))
           (declare (type (unsigned-byte 64) s) (type (unsigned-byte 1) half))
           (dotimes (k (+ l 1))
             (let ((pb (mem 8 (dec-addr (ea-bd b1 d1) k))))
               (when (or (= pb #x20) (= pb #x21))
                 (if (= half 1)
                     (setq half 0)
                     (progn (setq half (if (> (logand (mem 8 s) 15) 9) 0 1))
                            (setq s (dec-addr s 1)))))))))
      nil))

(defmacro dec-edit (mark)
  `(let* ((a1 (ea-bd b1 d1)) (src (ea-bd b2 d2)) (n (+ l 1))
          (fb (mem 8 a1)) (si 0) (nz 0) (right 0) (cur 0)
          ,@(when mark '((mk 0) (marked 0))))
     (declare (type (unsigned-byte 64) src) (type (unsigned-byte 8) cur)
              (type (unsigned-byte 1) si nz right)
              ,@(when mark '((type (unsigned-byte 64) mk) (type (unsigned-byte 1) marked))))
     (probe-store a1 n)
     (dec-edit-trial)
     (dotimes (k n)
       (let* ((p (dec-addr a1 k)) (pb (mem 8 p)))
         (cond
           ((or (= pb #x20) (= pb #x21))
            (let ((d 0) (plus 0))
              (declare (type (unsigned-byte 4) d) (type (unsigned-byte 1) plus))
              (if (= right 1)
                  (setq d (logand cur 15) right 0)
                  (progn
                    (setq cur (mem 8 src) src (dec-addr src 1) d (ash cur -4))
                    (when (> d 9) (raise :data))
                    (let ((rn (logand cur 15)))
                      (if (> rn 9)
                          (setq plus (if (or (= rn 11) (= rn 13)) 0 1))
                          (setq right 1)))))
              (if (or (= si 1) (/= d 0))
                  (progn
                    ,@(when mark '((when (= si 0) (setq mk p marked 1))))
                    (set-mem 8 p (logior #xF0 d))
                    (setq si 1))
                  (progn
                    (set-mem 8 p fb)
                    (when (= pb #x21) (setq si 1))))
              (when (/= d 0) (setq nz 1))
              (when (= plus 1) (setq si 0))))
           ((= pb #x22)
            (set-mem 8 p fb)
            (setq si 0 nz 0))
           ((= si 0)
            (set-mem 8 p fb)))))
     ,@(when mark
         '((when (= marked 1)
             (let ((am (s390-amode cpu)))
               (cond ((= am 64) (set-g64 1 mk))
                     ((= am 31) (set-g32 1 (logior (logand (g32 1) #x80000000) mk)))
                     (t (set-g32 1 (logior (logand (g32 1) #xFF000000) mk))))))))
     (set-cc (cond ((= nz 0) 0) ((= si 1) 1) (t 2)))))

(defs390 ed (:since :s360) (:doc "Edit [S370POP] 8-6")
  (dec-edit nil))

(defs390 edmk (:since :s360) (:doc "Edit and Mark [S370POP] 8-9")
  (dec-edit t))
