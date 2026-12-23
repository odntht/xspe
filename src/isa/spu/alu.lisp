;;;; alu.lisp - SPU integer, logical, shift, rotate, compare, select, shuffle.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Lanes are big-endian (lane-be 0 = the preferred slot side), as the SPU ISA
;;;; numbers them. Immediates: I10 is sign-extended (byte forms use its low 8
;;;; bits), I16 and I18 as each instruction says, I7 is a shift/rotate count.
;;;; Shifts are exact integer shifts cut to the lane width, so counts that
;;;; reach the width give 0 (or the sign fill for the algebraic forms).

;;; ---- add, subtract, carry, borrow ---------------------------------------------

(in-package :isa.spu)

(defspu a :rr #x0c0 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (+ x y))) (reg gpr ra) (reg gpr rb))))
(defspu ah :rr #x0c8 (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (wrap 16 (+ x y))) (reg gpr ra) (reg gpr rb))))
(defspu ai :ri10 #x1c (rt ra i10)
  (set-reg gpr rt (vmap 32 (lambda (x) (wrap 32 (+ x (sext 10 i10)))) (reg gpr ra))))
(defspu ahi :ri10 #x1d (rt ra i10)
  (set-reg gpr rt (vmap 16 (lambda (x) (wrap 16 (+ x (sext 10 i10)))) (reg gpr ra))))

;; subtract from: rt = rb - ra
(defspu sf :rr #x040 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (- y x))) (reg gpr ra) (reg gpr rb))))
(defspu sfh :rr #x048 (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (wrap 16 (- y x))) (reg gpr ra) (reg gpr rb))))
(defspu sfi :ri10 #x0c (rt ra i10)
  (set-reg gpr rt (vmap 32 (lambda (x) (wrap 32 (- (sext 10 i10) x))) (reg gpr ra))))
(defspu sfhi :ri10 #x0d (rt ra i10)
  (set-reg gpr rt (vmap 16 (lambda (x) (wrap 16 (- (sext 10 i10) x))) (reg gpr ra))))

(defspu cg :rr #x0c2 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (carry-out 32 x y)) (reg gpr ra) (reg gpr rb))))
;; borrow generate: 1 when rb - ra does not borrow
(defspu bg :rr #x042 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (b2i (>= y x))) (reg gpr ra) (reg gpr rb))))
;; extended forms: bit 0 of each rt lane is the carry (borrow: 1 = none) in
(defspu addx :rr #x340 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y c) (wrap 32 (+ x y (bit-at c 0))))
                        (reg gpr ra) (reg gpr rb) (reg gpr rt))))
(defspu sfx :rr #x341 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y c) (wrap 32 (- y x (- 1 (bit-at c 0)))))
                        (reg gpr ra) (reg gpr rb) (reg gpr rt))))
(defspu cgx :rr #x342 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y c) (carry-out 32 x y (bit-at c 0)))
                        (reg gpr ra) (reg gpr rb) (reg gpr rt))))
(defspu bgx :rr #x343 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y c) (b2i (>= y (+ x (- 1 (bit-at c 0))))))
                        (reg gpr ra) (reg gpr rb) (reg gpr rt))))

;;; ---- multiply (16 x 16 -> 32 on the halfwords of each word) --------------------

(defspu mpy :rr #x3c4 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (* (sext 16 x) (sext 16 y)))) (reg gpr ra) (reg gpr rb))))
(defspu mpyu :rr #x3cc (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (* (wrap 16 x) (wrap 16 y))) (reg gpr ra) (reg gpr rb))))
(defspu mpyi :ri10 #x74 (rt ra i10)
  (set-reg gpr rt (vmap 32 (lambda (x) (wrap 32 (* (sext 16 x) (sext 10 i10)))) (reg gpr ra))))
(defspu mpyui :ri10 #x75 (rt ra i10)
  (set-reg gpr rt (vmap 32 (lambda (x) (* (wrap 16 x) (wrap 16 (sext 10 i10)))) (reg gpr ra))))
(defspu mpya :rrr #xc (rt ra rb rc)
  (set-reg gpr rt (vmap 32 (lambda (x y z) (wrap 32 (+ (* (sext 16 x) (sext 16 y)) z)))
                        (reg gpr ra) (reg gpr rb) (reg gpr rc))))
(defspu mpyh :rr #x3c5 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (ash (* (bit-field x 16 16) (wrap 16 y)) 16)))
                        (reg gpr ra) (reg gpr rb))))
(defspu mpys :rr #x3c7 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (ash (* (sext 16 x) (sext 16 y)) -16)))
                        (reg gpr ra) (reg gpr rb))))
(defspu mpyhh :rr #x3c6 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (* (sext 16 (bit-field x 16 16))
                                                      (sext 16 (bit-field y 16 16)))))
                        (reg gpr ra) (reg gpr rb))))
(defspu mpyhha :rr #x346 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y z) (wrap 32 (+ (* (sext 16 (bit-field x 16 16))
                                                          (sext 16 (bit-field y 16 16)))
                                                       z)))
                        (reg gpr ra) (reg gpr rb) (reg gpr rt))))
(defspu mpyhhu :rr #x3ce (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (* (bit-field x 16 16) (bit-field y 16 16)))
                        (reg gpr ra) (reg gpr rb))))
(defspu mpyhhau :rr #x34e (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y z) (wrap 32 (+ (* (bit-field x 16 16) (bit-field y 16 16)) z)))
                        (reg gpr ra) (reg gpr rb) (reg gpr rt))))

;;; ---- bit counts, sign extension, sums ------------------------------------------

(defspu clz :rr #x2a5 (rt ra)
  (set-reg gpr rt (vmap 32 (lambda (x) (clz 32 x)) (reg gpr ra))))
(defspu cntb :rr #x2b4 (rt ra)
  (set-reg gpr rt (vmap 8 (lambda (x) (popcnt 8 x)) (reg gpr ra))))
(defspu xsbh :rr #x2b6 (rt ra)
  (set-reg gpr rt (vmap 16 (lambda (x) (wrap 16 (sext 8 x))) (reg gpr ra))))
(defspu xshw :rr #x2ae (rt ra)
  (set-reg gpr rt (vmap 32 (lambda (x) (wrap 32 (sext 16 x))) (reg gpr ra))))
(defspu xswd :rr #x2a6 (rt ra)
  (set-reg gpr rt (vmap 64 (lambda (x) (wrap 64 (sext 32 x))) (reg gpr ra))))
(defspu absdb :rr #x053 (rt ra rb)
  (set-reg gpr rt (vmap 8 (lambda (x y) (abs (- y x))) (reg gpr ra) (reg gpr rb))))
(defspu avgb :rr #x0d3 (rt ra rb)
  (set-reg gpr rt (vmap 8 (lambda (x y) (ash (+ x y 1) -1)) (reg gpr ra) (reg gpr rb))))
;; each word: upper halfword the sum of rb's four bytes, lower ra's
(defspu sumb :rr #x253 (rt ra rb)
  (let ((va (reg gpr ra)) (vb (reg gpr rb)))
    (set-reg gpr rt (vlanes-be 32 (i)
                      (logior (ash (+ (lane-be 8 vb (* 4 i)) (lane-be 8 vb (+ (* 4 i) 1))
                                      (lane-be 8 vb (+ (* 4 i) 2)) (lane-be 8 vb (+ (* 4 i) 3)))
                                   16)
                              (+ (lane-be 8 va (* 4 i)) (lane-be 8 va (+ (* 4 i) 1))
                                 (lane-be 8 va (+ (* 4 i) 2)) (lane-be 8 va (+ (* 4 i) 3))))))))

;;; ---- logical ------------------------------------------------------------------

(defspu and :rr #x0c1 (rt ra rb) (set-reg gpr rt (logand (reg gpr ra) (reg gpr rb))))
(defspu or :rr #x041 (rt ra rb) (set-reg gpr rt (logior (reg gpr ra) (reg gpr rb))))
(defspu xor :rr #x241 (rt ra rb) (set-reg gpr rt (logxor (reg gpr ra) (reg gpr rb))))
(defspu andc :rr #x2c1 (rt ra rb) (set-reg gpr rt (logand (reg gpr ra) (wrap 128 (lognot (reg gpr rb))))))
(defspu orc :rr #x2c9 (rt ra rb) (set-reg gpr rt (logior (reg gpr ra) (wrap 128 (lognot (reg gpr rb))))))
(defspu nand :rr #x0c9 (rt ra rb) (set-reg gpr rt (wrap 128 (lognot (logand (reg gpr ra) (reg gpr rb))))))
(defspu nor :rr #x049 (rt ra rb) (set-reg gpr rt (wrap 128 (lognot (logior (reg gpr ra) (reg gpr rb))))))
(defspu eqv :rr #x249 (rt ra rb) (set-reg gpr rt (wrap 128 (lognot (logxor (reg gpr ra) (reg gpr rb))))))

(defspu andi :ri10 #x14 (rt ra i10) (set-reg gpr rt (logand (reg gpr ra) (vsplat 32 (sext 10 i10)))))
(defspu andhi :ri10 #x15 (rt ra i10) (set-reg gpr rt (logand (reg gpr ra) (vsplat 16 (sext 10 i10)))))
(defspu andbi :ri10 #x16 (rt ra i10) (set-reg gpr rt (logand (reg gpr ra) (vsplat 8 i10))))
(defspu ori :ri10 #x04 (rt ra i10) (set-reg gpr rt (logior (reg gpr ra) (vsplat 32 (sext 10 i10)))))
(defspu orhi :ri10 #x05 (rt ra i10) (set-reg gpr rt (logior (reg gpr ra) (vsplat 16 (sext 10 i10)))))
(defspu orbi :ri10 #x06 (rt ra i10) (set-reg gpr rt (logior (reg gpr ra) (vsplat 8 i10))))
(defspu xori :ri10 #x44 (rt ra i10) (set-reg gpr rt (logxor (reg gpr ra) (vsplat 32 (sext 10 i10)))))
(defspu xorhi :ri10 #x45 (rt ra i10) (set-reg gpr rt (logxor (reg gpr ra) (vsplat 16 (sext 10 i10)))))
(defspu xorbi :ri10 #x46 (rt ra i10) (set-reg gpr rt (logxor (reg gpr ra) (vsplat 8 i10))))

;; OR across the words into the preferred slot
(defspu orx :rr #x1f0 (rt ra)
  (let ((v (reg gpr ra)))
    (set-reg gpr rt (pref32 (logior (lane-be 32 v 0) (lane-be 32 v 1) (lane-be 32 v 2) (lane-be 32 v 3))))))

;;; ---- constant formation ----------------------------------------------------

(defspu il :ri16 #x081 (rt i16) (set-reg gpr rt (vsplat 32 (sext 16 i16))))
(defspu ilh :ri16 #x083 (rt i16) (set-reg gpr rt (vsplat 16 i16)))
(defspu ilhu :ri16 #x082 (rt i16) (set-reg gpr rt (vsplat 32 (ash i16 16))))
(defspu ila :ri18 #x21 (rt i18) (set-reg gpr rt (vsplat 32 i18)))
(defspu iohl :ri16 #x0c1 (rt i16) (set-reg gpr rt (logior (reg gpr rt) (vsplat 32 i16))))
;; form select mask: bit 15 - i of I16 fills byte lane i
(defspu fsmbi :ri16 #x065 (rt i16)
  (set-reg gpr rt (vlanes-be 8 (i) (lane-mask 8 (logbitp (- 15 i) i16)))))

;;; ---- gather bits / form select masks ------------------------------------------

(defspu gb :rr #x1b0 (rt ra) (set-reg gpr rt (pref32 (gather-bits 32 (reg gpr ra)))))
(defspu gbh :rr #x1b1 (rt ra) (set-reg gpr rt (pref32 (gather-bits 16 (reg gpr ra)))))
(defspu gbb :rr #x1b2 (rt ra) (set-reg gpr rt (pref32 (gather-bits 8 (reg gpr ra)))))

;; the low 4/8/16 bits of the preferred slot expand to lane masks
(defspu fsm :rr #x1b4 (rt ra)
  (let ((m (slot32 ra))) (set-reg gpr rt (vlanes-be 32 (i) (lane-mask 32 (logbitp (- 3 i) m))))))
(defspu fsmh :rr #x1b5 (rt ra)
  (let ((m (slot32 ra))) (set-reg gpr rt (vlanes-be 16 (i) (lane-mask 16 (logbitp (- 7 i) m))))))
(defspu fsmb :rr #x1b6 (rt ra)
  (let ((m (slot32 ra))) (set-reg gpr rt (vlanes-be 8 (i) (lane-mask 8 (logbitp (- 15 i) m))))))

;;; ---- select and shuffle ------------------------------------------------------

;; per bit: rc ? rb : ra
(defspu selb :rrr #x8 (rt ra rb rc)
  (let ((c (reg gpr rc)))
    (set-reg gpr rt (logior (logand c (reg gpr rb)) (logand (reg gpr ra) (wrap 128 (lognot c)))))))

;; each byte of rc selects: 10xxxxxx -> 0x00, 110xxxxx -> 0xFF, 111xxxxx ->
;; 0x80, otherwise byte (x & 31) of the 32-byte concatenation ra:rb
(defspu shufb :rrr #xb (rt ra rb rc)
  (let ((va (reg gpr ra)) (vb (reg gpr rb)) (vc (reg gpr rc)))
    (set-reg gpr rt (vlanes-be 8 (i)
                      (let ((c (lane-be 8 vc i)))
                        (cond ((= (bit-field c 6 2) 2) 0)
                              ((= (bit-field c 5 3) 6) #xFF)
                              ((= (bit-field c 5 3) 7) #x80)
                              ((logbitp 4 c) (lane-be 8 vb (bit-field c 0 4)))
                              (t (lane-be 8 va (bit-field c 0 4)))))))))

;; generate controls for insertion: the shufb control that inserts the
;; preferred element of size SIZE bytes at byte offset (addr & 15 & -SIZE)
;; of a quadword: the identity pattern 0x10..0x1F with that element's bytes
;; taken from ra (0x03 for a byte, 0x02 0x03 for a halfword, 0x00..0x03 for a
;; word, 0x00..0x07 for a doubleword)
(defmacro insert-control (size addr)
  (let ((at (gensym "AT")) (i (gensym "I")))
    `(let ((,at (logand ,addr ,(logand 15 (- size)))))
       (vlanes-be 8 (,i)
         (if (= (logand ,i ,(logand 15 (- size))) ,at)
             (+ (- ,i ,at) ,(if (= size 8) 0 (- 4 size)))
             (+ 16 ,i))))))

(defspu cbd :ri7 #x1f4 (rt i7 ra) (set-reg gpr rt (insert-control 1 (+ (slot32 ra) (sext 7 i7)))))
(defspu chd :ri7 #x1f5 (rt i7 ra) (set-reg gpr rt (insert-control 2 (+ (slot32 ra) (sext 7 i7)))))
(defspu cwd :ri7 #x1f6 (rt i7 ra) (set-reg gpr rt (insert-control 4 (+ (slot32 ra) (sext 7 i7)))))
(defspu cdd :ri7 #x1f7 (rt i7 ra) (set-reg gpr rt (insert-control 8 (+ (slot32 ra) (sext 7 i7)))))
(defspu cbx :rr #x1d4 (rt ra rb) (set-reg gpr rt (insert-control 1 (+ (slot32 ra) (slot32 rb)))))
(defspu chx :rr #x1d5 (rt ra rb) (set-reg gpr rt (insert-control 2 (+ (slot32 ra) (slot32 rb)))))
(defspu cwx :rr #x1d6 (rt ra rb) (set-reg gpr rt (insert-control 4 (+ (slot32 ra) (slot32 rb)))))
(defspu cdx :rr #x1d7 (rt ra rb) (set-reg gpr rt (insert-control 8 (+ (slot32 ra) (slot32 rb)))))

;;; ---- lane shifts and rotates -----------------------------------------------------

(defspu shl :rr #x05b (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (ash x (bit-field y 0 6))))
                        (reg gpr ra) (reg gpr rb))))
(defspu shlh :rr #x05f (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (wrap 16 (ash x (bit-field y 0 5))))
                        (reg gpr ra) (reg gpr rb))))
(defspu shli :ri7 #x07b (rt ra i7)
  (let ((n (bit-field i7 0 6)))
    (set-reg gpr rt (vmap 32 (lambda (x) (wrap 32 (ash x n))) (reg gpr ra)))))
(defspu shlhi :ri7 #x07f (rt ra i7)
  (let ((n (bit-field i7 0 5)))
    (set-reg gpr rt (vmap 16 (lambda (x) (wrap 16 (ash x n))) (reg gpr ra)))))

(defspu rot :rr #x058 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (rotl 32 x (bit-field y 0 5))) (reg gpr ra) (reg gpr rb))))
(defspu roth :rr #x05c (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (rotl 16 x (bit-field y 0 4))) (reg gpr ra) (reg gpr rb))))
(defspu roti :ri7 #x078 (rt ra i7)
  (set-reg gpr rt (vmap 32 (lambda (x) (rotl 32 x (bit-field i7 0 5))) (reg gpr ra))))
(defspu rothi :ri7 #x07c (rt ra i7)
  (set-reg gpr rt (vmap 16 (lambda (x) (rotl 16 x (bit-field i7 0 4))) (reg gpr ra))))

;; rotate and mask: a logical right shift by (-count) mod 64 (mod 32 for halfwords)
(defspu rotm :rr #x059 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (ash x (- (wrap 6 (- y)))))
                        (reg gpr ra) (reg gpr rb))))
(defspu rothm :rr #x05d (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (ash x (- (wrap 5 (- y)))))
                        (reg gpr ra) (reg gpr rb))))
(defspu rotmi :ri7 #x079 (rt ra i7)
  (let ((n (wrap 6 (- i7))))
    (set-reg gpr rt (vmap 32 (lambda (x) (ash x (- n))) (reg gpr ra)))))
(defspu rothmi :ri7 #x07d (rt ra i7)
  (let ((n (wrap 5 (- i7))))
    (set-reg gpr rt (vmap 16 (lambda (x) (ash x (- n))) (reg gpr ra)))))

;; rotate and mask algebraic: an arithmetic right shift, counts >= width give the sign fill
(defspu rotma :rr #x05a (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (wrap 32 (ash (sext 32 x) (- (wrap 6 (- y))))))
                        (reg gpr ra) (reg gpr rb))))
(defspu rotmah :rr #x05e (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (wrap 16 (ash (sext 16 x) (- (wrap 5 (- y))))))
                        (reg gpr ra) (reg gpr rb))))
(defspu rotmai :ri7 #x07a (rt ra i7)
  (let ((n (wrap 6 (- i7))))
    (set-reg gpr rt (vmap 32 (lambda (x) (wrap 32 (ash (sext 32 x) (- n)))) (reg gpr ra)))))
(defspu rotmahi :ri7 #x07e (rt ra i7)
  (let ((n (wrap 5 (- i7))))
    (set-reg gpr rt (vmap 16 (lambda (x) (wrap 16 (ash (sext 16 x) (- n)))) (reg gpr ra)))))

;;; ---- quadword shifts and rotates ---------------------------------------------
;;; The count comes from the preferred slot of rb (or from I7). "by bytes"
;;; forms count bytes, "bi" forms count bits (0..7), "bybi" forms take a
;;; byte count from bits 3..7 of the slot. rotqm* shift right by the
;;; negated count; shl* shift left; counts of 16 bytes or more give 0.

(defspu rotqby :rr #x1dc (rt ra rb)
  (set-reg gpr rt (rotl 128 (reg gpr ra) (* 8 (bit-field (slot32 rb) 0 4)))))
(defspu rotqbybi :rr #x1cc (rt ra rb)
  (set-reg gpr rt (rotl 128 (reg gpr ra) (* 8 (bit-field (slot32 rb) 3 4)))))
(defspu rotqbyi :ri7 #x1fc (rt ra i7)
  (set-reg gpr rt (rotl 128 (reg gpr ra) (* 8 (bit-field i7 0 4)))))
(defspu rotqbi :rr #x1d8 (rt ra rb)
  (set-reg gpr rt (rotl 128 (reg gpr ra) (bit-field (slot32 rb) 0 3))))
(defspu rotqbii :ri7 #x1f8 (rt ra i7)
  (set-reg gpr rt (rotl 128 (reg gpr ra) (bit-field i7 0 3))))

(defspu rotqmby :rr #x1dd (rt ra rb)
  (set-reg gpr rt (ash (reg gpr ra) (- (* 8 (wrap 5 (- (slot32 rb))))))))
(defspu rotqmbybi :rr #x1cd (rt ra rb)
  (set-reg gpr rt (ash (reg gpr ra) (- (* 8 (wrap 5 (- (bit-field (slot32 rb) 3 5))))))))
(defspu rotqmbyi :ri7 #x1fd (rt ra i7)
  (set-reg gpr rt (ash (reg gpr ra) (- (* 8 (wrap 5 (- i7)))))))
(defspu rotqmbi :rr #x1d9 (rt ra rb)
  (set-reg gpr rt (ash (reg gpr ra) (- (wrap 3 (- (slot32 rb)))))))
(defspu rotqmbii :ri7 #x1f9 (rt ra i7)
  (set-reg gpr rt (ash (reg gpr ra) (- (wrap 3 (- i7))))))

(defspu shlqby :rr #x1df (rt ra rb)
  (set-reg gpr rt (wrap 128 (ash (reg gpr ra) (* 8 (bit-field (slot32 rb) 0 5))))))
(defspu shlqbybi :rr #x1cf (rt ra rb)
  (set-reg gpr rt (wrap 128 (ash (reg gpr ra) (* 8 (bit-field (slot32 rb) 3 5))))))
(defspu shlqbyi :ri7 #x1ff (rt ra i7)
  (set-reg gpr rt (wrap 128 (ash (reg gpr ra) (* 8 (bit-field i7 0 5))))))
(defspu shlqbi :rr #x1db (rt ra rb)
  (set-reg gpr rt (wrap 128 (ash (reg gpr ra) (bit-field (slot32 rb) 0 3)))))
(defspu shlqbii :ri7 #x1fb (rt ra i7)
  (set-reg gpr rt (wrap 128 (ash (reg gpr ra) (bit-field i7 0 3)))))

;;; ---- compares (all-ones lanes where true) ------------------------------------------

(defspu ceq :rr #x3c0 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (lane-mask 32 (= x y))) (reg gpr ra) (reg gpr rb))))
(defspu ceqh :rr #x3c8 (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (lane-mask 16 (= x y))) (reg gpr ra) (reg gpr rb))))
(defspu ceqb :rr #x3d0 (rt ra rb)
  (set-reg gpr rt (vmap 8 (lambda (x y) (lane-mask 8 (= x y))) (reg gpr ra) (reg gpr rb))))
(defspu ceqi :ri10 #x7c (rt ra i10)
  (set-reg gpr rt (vmap 32 (lambda (x) (lane-mask 32 (= x (wrap 32 (sext 10 i10))))) (reg gpr ra))))
(defspu ceqhi :ri10 #x7d (rt ra i10)
  (set-reg gpr rt (vmap 16 (lambda (x) (lane-mask 16 (= x (wrap 16 (sext 10 i10))))) (reg gpr ra))))
(defspu ceqbi :ri10 #x7e (rt ra i10)
  (set-reg gpr rt (vmap 8 (lambda (x) (lane-mask 8 (= x (wrap 8 i10)))) (reg gpr ra))))

(defspu cgt :rr #x240 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (lane-mask 32 (> (sext 32 x) (sext 32 y)))) (reg gpr ra) (reg gpr rb))))
(defspu cgth :rr #x248 (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (lane-mask 16 (> (sext 16 x) (sext 16 y)))) (reg gpr ra) (reg gpr rb))))
(defspu cgtb :rr #x250 (rt ra rb)
  (set-reg gpr rt (vmap 8 (lambda (x y) (lane-mask 8 (> (sext 8 x) (sext 8 y)))) (reg gpr ra) (reg gpr rb))))
(defspu cgti :ri10 #x4c (rt ra i10)
  (set-reg gpr rt (vmap 32 (lambda (x) (lane-mask 32 (> (sext 32 x) (sext 10 i10)))) (reg gpr ra))))
(defspu cgthi :ri10 #x4d (rt ra i10)
  (set-reg gpr rt (vmap 16 (lambda (x) (lane-mask 16 (> (sext 16 x) (sext 10 i10)))) (reg gpr ra))))
(defspu cgtbi :ri10 #x4e (rt ra i10)
  (set-reg gpr rt (vmap 8 (lambda (x) (lane-mask 8 (> (sext 8 x) (sext 8 i10)))) (reg gpr ra))))

(defspu clgt :rr #x2c0 (rt ra rb)
  (set-reg gpr rt (vmap 32 (lambda (x y) (lane-mask 32 (> x y))) (reg gpr ra) (reg gpr rb))))
(defspu clgth :rr #x2c8 (rt ra rb)
  (set-reg gpr rt (vmap 16 (lambda (x y) (lane-mask 16 (> x y))) (reg gpr ra) (reg gpr rb))))
(defspu clgtb :rr #x2d0 (rt ra rb)
  (set-reg gpr rt (vmap 8 (lambda (x y) (lane-mask 8 (> x y))) (reg gpr ra) (reg gpr rb))))
(defspu clgti :ri10 #x5c (rt ra i10)
  (set-reg gpr rt (vmap 32 (lambda (x) (lane-mask 32 (> x (wrap 32 (sext 10 i10))))) (reg gpr ra))))
(defspu clgthi :ri10 #x5d (rt ra i10)
  (set-reg gpr rt (vmap 16 (lambda (x) (lane-mask 16 (> x (wrap 16 (sext 10 i10))))) (reg gpr ra))))
(defspu clgtbi :ri10 #x5e (rt ra i10)
  (set-reg gpr rt (vmap 8 (lambda (x) (lane-mask 8 (> x (wrap 8 i10)))) (reg gpr ra))))
