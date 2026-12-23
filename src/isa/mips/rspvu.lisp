;;;; rspvu.lisp - the N64 RSP's coprocessor 2, the vector unit: registers, accumulators, flags, every instruction and the vector loads and stores.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Translated from [AETHER64] src/rsp/rsp_vu.c (the whole file: its
;;;; helpers, RSP-VU-ELEMENT-MAP, the reciprocal unit, RSP-VU-EXECUTE,
;;;; MOVES, RSP-VU-LOAD, RSP-VU-STORE), src/rsp/rsp_internal.h (the byte
;;;; view) and include/aether64/rsp.h (the state), with [N64BREW] "Reality
;;;; Signal Processor/CPU Core/Vector Unit". Quotes are [AETHER64]'s. The
;;;; encodings are rspenc.lisp's.
;;;;
;;;; State (state.lisp; [AETHER64] keeps the same as lanes of 16 bits):
;;;;  - rspvr: the 32 vector registers, each a v128 of 8 lanes of 16 bits,
;;;;    "lane 0 = most significant (it occupies bytes 0-1 in the big-endian
;;;;    byte view used by loads and stores)": core's LANE-BE 16, and byte b
;;;;    (0-15) of the register is LANE-BE 8 ("byte 2n is the high byte of
;;;;    lane n").
;;;;  - rspacc: the 48-bit accumulator of each lane, "high/mid/low 16-bit
;;;;    slices" (bits 47-32, 31-16, 15-0), two's complement.
;;;;  - rspvco: VCO, "carry (low byte) + not-equal (high byte)"; rspvcc:
;;;;    VCC, "compare/clip low + clip high"; rspvce: VCE, "clip equal to
;;;;    -1". "One bit per lane, lane 0 = bit 0, as the control registers
;;;;    show them" (CFC2 reads them as they are).
;;;;  - rspdivin, rspdivout, rspdph: "the reciprocal/rsqrt unit's
;;;;    DivIn/DivOut latches and the DPH flag that links a high-half op
;;;;    (VRCPH/VRSQH) to the following low-half op".
;;;;
;;;; A computational instruction reads vs and vt (vt through the element
;;;; selector e, RSP-VTE) before it writes vd, which may be either. "Other
;;;; operations write the accumulator's low slice with their result." The
;;;; functions the RSP lacks (VSUT, VADDB .. VSUM, 1Eh, 1Fh, 2Eh, 2Fh,
;;;; 38h-3Eh) "still write vs + vt to the accumulator and the destination
;;;; receives zero"; VNOP and VNULL do nothing.
;;;;
;;;; The reciprocal ROMs are computed from their formula at transpile time
;;;; ("rcp[i] = (2^34 / (512 + i) + 1) >> 8 (rounded, low 16 bits; entry 0
;;;; is all ones)"; rsq[i] from the loop of INIT-ROMS, which gives the
;;;; largest b of at least 2^17 with (512 + i) / (2 if i odd) * b^2 < 2^44,
;;;; halved: the comment beside it says "(b + 1)^2", the code b^2), and
;;;; checked against the hardware's tables in tests/isa/mips/rsp.lisp.
;;;;
;;;; LLE only: nothing. Commercial microcode uses nearly all of the vector
;;;; unit; what it does not use (the reserved functions, the odd elements
;;;; of the loads and stores) costs no more than the rest, so the whole
;;;; unit is in both modes (src/sys/n64/README.md "HLE and LLE").
;;;; Not described: the vector pipeline's stalls (timing).

(in-package :isa.mips)

;;; ---- registers, accumulators and flags -----------------------------------------

;; byte B (0 most significant) of vector register V; a register with it replaced
(defmacro vbyte (v b) `(lane-be 8 (reg rspvr ,v) (wrap 4 ,b)))
(defmacro set-vbyte (v b x) `(set-reg rspvr ,v (set-lane-be 8 (reg rspvr ,v) (wrap 4 ,b) ,x)))
;; lane L of vector register V
(defmacro vlane (v l) `(lane-be 16 (reg rspvr ,v) (wrap 3 ,l)))

;; the lane of vt that lane N of an operand comes from, by element selector
;; E (RSP-VU-ELEMENT-MAP): "0-1 use every lane as-is; 2-3 ("0q/1q")
;; replicate even or odd lanes in pairs; 4-7 ("0h-3h") replicate one lane
;; per half; 8-15 broadcast lane e-8"
(defmacro rsp-elem (e n)
  (let ((m (gensym "M")))
    `(let ((,m (logand (ash #o0000000044446677 (* -3 ,e)) 7)))
       (logior (logand ,n ,m) (logand ,e (logxor ,m 7))))))

;; the vector V through element selector E. A tool reads the one move of lanes that E makes (RSP-VTE-FORM); the
;; function is a choice among its eleven values, each a move by constants, which an executor does at once
(defmacro rsp-vte-form (v e)
  (let ((vv (gensym "V")) (ev (gensym "E")))
    `(let ((,vv ,v) (,ev ,e))
       (declare (type (unsigned-byte 128) ,vv) (type (unsigned-byte 4) ,ev))
       (vlanes-be 16 (n) (lane-be 16 ,vv (rsp-elem ,ev n))))))
(defun rsp-vte (v e)
  (declare (type (unsigned-byte 128) v) (type (unsigned-byte 4) e))
  (macrolet ((choice (lo hi)
               (cond ((and (= lo 0) (= hi 1)) 'v)
                     ((= lo hi) `(vlanes-be 16 (n) (lane-be 16 v (rsp-elem ,lo n))))
                     (t (let ((mid (ash (+ lo hi 1) -1))) `(if (< e ,mid) (choice ,lo ,(1- mid)) (choice ,mid ,hi)))))))
    (choice 0 15)))
(eval-when (:compile-toplevel :load-toplevel :execute) (setf (get 'rsp-vte :in-place) 'rsp-vte-form))

;; a computational instruction as lane maps: s-v is vs and t-v is vt through e in BODY; (LANES (params) form
;; vectors) is a map of 16-bit lanes
(defmacro rsp-lane-op (bindings &body body)
  `(let* ((s-v (reg rspvr vs)) (t-v (rsp-vte (reg rspvr vt) e)) ,@bindings)
     (declare (type (unsigned-byte 128) s-v t-v ,@(mapcar #'car bindings)))
     ,@body))
(defmacro rsp-lanes (params form &rest vectors) `(vmap 16 (lambda ,params ,form) ,@vectors))

;;; ---- the multiplies (MULTIPLY, PRODUCT) ----------------------------------------------

;; the clamps of one lane by the accumulator's slices H and M (hi:mid as one signed number fits 16 bits where H is
;; M's sign spread) and L, each of 16 bits (the header of rsp_vu.c): "signed mid: hi:mid clamped to s16", "unsigned
;; mid: negative -> 0, > 0x7FFF -> 0xFFFF", "low: low slice, or 0 / 0xFFFF when hi:mid is outside the s16 range"
(defmacro rsp-fits-p (h m) `(= ,h (if (logbitp 15 ,m) #xFFFF 0)))
(defmacro rsp-clamp-s (h m) `(if (rsp-fits-p ,h ,m) ,m (if (logbitp 15 ,h) #x8000 #x7FFF)))
(defmacro rsp-clamp-u (h m) `(if (logbitp 15 ,h) 0 (if (rsp-fits-p ,h ,m) ,m #xFFFF)))
(defmacro rsp-clamp-l (h m l) `(if (rsp-fits-p ,h ,m) ,l (if (logbitp 15 ,h) 0 #xFFFF)))

;; one of a flag register's two bytes, 0 the low one and 1 the high one, as eight lanes: all ones where the lane's
;; bit is 1, 0 where it is 0
(defmacro rsp-flag-lanes (reg byte)
  `(vmap 16 (lambda (v m) (if (= (logand v m) 0) 0 #xFFFF))
         (vsplat 16 (reg ,reg)) ,(ecase byte (0 #x00010002000400080010002000400080) (1 #x01000200040008001000200040008000))))
;; all ones where the lane has both of its bits, the low byte's and the high byte's
(defmacro rsp-flag-both (reg)
  `(rsp-lanes (v m) (if (= (logand v m) m) #xFFFF 0) (vsplat 16 (reg ,reg)) #x01010202040408081010202040408080))
;; the flag register whose low byte has bit n from lane n of LO and whose high byte has it from HI, two vectors
;; of all-ones lanes and 0 lanes: their bytes packed, lane 0 last, then one bit of each
(defmacro rsp-flags (lo hi)
  `(let ((lo-v ,lo) (hi-v ,hi))
     (declare (type (unsigned-byte 128) lo-v hi-v))
     (gather-bits 8 (vlanes-be 8 (i) (if (< i 8) (lane-be 8 hi-v (- 15 (* 2 (logand i 7)))) (lane-be 8 lo-v (- 15 (* 2 (logand i 7)))))))))

;; the same for a register of one byte
(defmacro rsp-flag-byte (lo)
  `(let ((lo-v ,lo)) (declare (type (unsigned-byte 128) lo-v)) (gather-bits 16 (vlanes-be 16 (i) (lane-be 16 lo-v (- 7 i))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rsp-sum-slices (kind)
    "bindings of AH AM AL, the accumulator's slices plus the product of KIND (RSP-VMUL; :rnd, RSP-VRND's value): slice
     by slice, a carry (the sum cut to the lane is below what was added to) an all-ones lane, -1. The low slice's
     carry goes into MID, the product's own middle slice, first, and HI, its sign, is read after that: a product with
     7FFFh there has 0 in its low slice, so gets no carry (the largest of :dm and :dn is 7FFE8001h, of :f below
     80000000h 7FFF0000h), and MID with the carry is a number of 16 bits and a sign. :f's 80000000h alone is
     positive with MID's top bit set: HIGH, the undoubled product's half, has its sign"
    (let ((add '(lambda (x y) (wrap 16 (+ x y)))) (less '(lambda (x c) (wrap 16 (- x c)))) (carry '(lambda (x s) (if (> x s) #xFFFF 0))) (m '(reg rspaccm)))
      `(,@(if (eq kind :dh)
              `((al (reg rspaccl)) (am (vmap 16 ,add ,m mid)))
              `((al (vmap 16 ,add (reg rspaccl) lo)) (c-lo (vmap 16 ,carry (reg rspaccl) al))
                ,@(if (eq kind :dl)
                      `((am (vmap 16 ,less ,m c-lo)))
                      `((mid-c (vmap 16 ,less mid c-lo))
                        (hi (vmap 16 (lambda (x) (if (logbitp 15 x) #xFFFF 0)) ,(if (eq kind :f) '(logand high mid-c) 'mid-c)))
                        (am (vmap 16 ,add ,m mid-c))))))
        (c-mid (vmap 16 ,carry ,m am))
        (ah (vmap 16 ,less ,(if (eq kind :dl) '(reg rspacch) `(vmap 16 ,add (reg rspacch) hi)) c-mid))))))

;; "a = accumulate ? acc_get(vu, n) + p : p + (round ? 0x8000 : 0); a = sext48(a); acc_set(vu, n, a)", then the
;; clamp of KIND. P is three 16-bit slices HI MID LO of the lane, as the accumulator is:
;; from the product's HIGH and LOW halves, each a lane:
;;   :f :u  twice the signed product (the rounding 4000h before it is doubled)
;;   :dl    the unsigned product's high half
;;   :dm    vs signed by vt unsigned, :dn the other way round: the signed product and, where the unsigned lane's top
;;          bit is set, the signed lane once more in the high half (s * t = s * (t - 65536) + 65536 s)
;;   :dh    the signed product 16 bits up
;; and the sum goes from slice to slice, a carry an all-ones lane, -1.
(defmacro rsp-vmul (kind accumulate round)
  (let ((sign '(lambda (x) (if (logbitp 15 x) #xFFFF 0)))
        (vd (ecase kind
              ((:f :dm :dh) '(vmap 16 (lambda (h m) (rsp-clamp-s h m)) ah am))
              (:u '(vmap 16 (lambda (h m) (rsp-clamp-u h m)) ah am))
              ((:dl :dn) '(vmap 16 (lambda (h m l) (rsp-clamp-l h m l)) ah am al)))))
    `(rsp-lane-op
         ((high ,(if (eq kind :dl)
                     '(vmap 16 (lambda (s tv) (ash (* s tv) -16)) s-v t-v)
                     '(vmap 16 (lambda (s tv) (wrap 16 (ash (* (sext 16 s) (sext 16 tv)) -16))) s-v t-v)))
          ,@(unless (eq kind :dl) '((low (vmap 16 (lambda (s tv) (wrap 16 (* s tv))) s-v t-v))))
          ,@(when round
              '((low-r (vmap 16 (lambda (x) (wrap 16 (+ x #x4000))) low))
                (up (vmap 16 (lambda (x s) (if (> x s) #xFFFF 0)) low low-r)) (high-r (vmap 16 (lambda (h c) (wrap 16 (- h c))) high up))))
          ,@(ecase kind
              ((:f :u) (let ((h (if round 'high-r 'high)) (l (if round 'low-r 'low)))
                         `(,@(unless accumulate `((hi (vmap 16 ,sign ,h)))) ; (else RSP-SUM-SLICES' own)
                           (mid (vmap 16 (lambda (h l) (logior (wrap 16 (ash h 1)) (ash l -15))) ,h ,l))
                           (lo (vmap 16 (lambda (l) (wrap 16 (ash l 1))) ,l)))))
              (:dl (if accumulate '((lo high)) '((hi 0) (mid 0) (lo high))))
              ((:dm :dn) `((mid (vmap 16 (lambda (x s u) (wrap 16 (+ x (if (logbitp 15 u) s 0)))) high ,@(if (eq kind :dm) '(s-v t-v) '(t-v s-v))))
                           ,@(unless accumulate `((hi (vmap 16 ,sign mid)))) (lo low)))
              (:dh '((hi high) (mid low) (lo 0))))
          ,@(if accumulate (rsp-sum-slices (if (eq kind :u) :f kind)) '((al lo) (am mid) (ah hi)))
          (r ,(cond (accumulate vd) ((eq kind :dl) 'al) ((eq kind :dm) 'am) ((eq kind :dn) 'al) (t vd))))
       (set-reg rspacch ah)
       (set-reg rspaccm am)
       (set-reg rspaccl al)
       (set-reg rspvr vd r))))

(defmips vmulf (:only :rsp) (:asm "vmulf" vd vs vt e) (:doc "Vector Multiply Signed Fractions")
  (rsp-vmul :f nil t))
(defmips vmulu (:only :rsp) (:asm "vmulu" vd vs vt e) (:doc "Vector Multiply Unsigned Fractions")
  (rsp-vmul :u nil t))
(defmips vmudl (:only :rsp) (:asm "vmudl" vd vs vt e) (:doc "Vector Multiply Low Partial Products")
  (rsp-vmul :dl nil nil))
(defmips vmudm (:only :rsp) (:asm "vmudm" vd vs vt e) (:doc "Vector Multiply Mid Partial Products (signed vs)")
  (rsp-vmul :dm nil nil))
(defmips vmudn (:only :rsp) (:asm "vmudn" vd vs vt e) (:doc "Vector Multiply Mid Partial Products (signed vt)")
  (rsp-vmul :dn nil nil))
(defmips vmudh (:only :rsp) (:asm "vmudh" vd vs vt e) (:doc "Vector Multiply High Partial Products")
  (rsp-vmul :dh nil nil))
(defmips vmacf (:only :rsp) (:asm "vmacf" vd vs vt e) (:doc "Vector Multiply-Accumulate Signed Fractions")
  (rsp-vmul :f t nil))
(defmips vmacu (:only :rsp) (:asm "vmacu" vd vs vt e) (:doc "Vector Multiply-Accumulate Unsigned Fractions")
  (rsp-vmul :u t nil))
(defmips vmadl (:only :rsp) (:asm "vmadl" vd vs vt e) (:doc "Vector Multiply-Accumulate Low Partial Products")
  (rsp-vmul :dl t nil))
(defmips vmadm (:only :rsp) (:asm "vmadm" vd vs vt e) (:doc "Vector Multiply-Accumulate Mid Partial Products (signed vs)")
  (rsp-vmul :dm t nil))
(defmips vmadn (:only :rsp) (:asm "vmadn" vd vs vt e) (:doc "Vector Multiply-Accumulate Mid Partial Products (signed vt)")
  (rsp-vmul :dn t nil))
(defmips vmadh (:only :rsp) (:asm "vmadh" vd vs vt e) (:doc "Vector Multiply-Accumulate High Partial Products")
  (rsp-vmul :dh t nil))

;; VRNDP, VRNDN: "value = (i16)t[n]; if (vs & 1) value *= 65536; apply =
;; funct == VRNDP ? a >= 0 : a < 0; if (apply) a = sext48(a + value),
;; acc_set; res[n] = clamp_signed(a)"; vs is the instruction's field. The
;; value as slices, 0 where it does not apply
(defmacro rsp-vrnd (when-negative)
  `(rsp-lane-op
       ((value (vmap 16 (lambda (a x) (if (logbitp 15 a) ,@(if when-negative '(x 0) '(0 x)))) (reg rspacch) t-v))
        (signs (vmap 16 (lambda (x) (if (logbitp 15 x) #xFFFF 0)) value))
        (mid (if (= (wrap 1 vs) 1) value signs)) (lo (if (= (wrap 1 vs) 1) 0 value))
        ,@(rsp-sum-slices :rnd))
     (set-reg rspacch ah)
     (set-reg rspaccm am)
     (set-reg rspaccl al)
     (set-reg rspvr vd (vmap 16 (lambda (h m) (rsp-clamp-s h m)) ah am))))

(defmips vrndp (:only :rsp) (:asm "vrndp" vd vs vt e) (:doc "Vector Round (when the accumulator is not negative)")
  (rsp-vrnd nil))
(defmips vrndn (:only :rsp) (:asm "vrndn" vd vs vt e) (:doc "Vector Round (when the accumulator is negative)")
  (rsp-vrnd t))

;; "res[n] = clamp_signed(a >> 1) & 0xFFF0", from the slices H and M of a
(defmacro rsp-half-clamped (h m)
  `(let ((half-h (vmap 16 (lambda (h) (wrap 16 (ash (sext 16 h) -1))) ,h))
         (half-m (vmap 16 (lambda (h m) (logior (wrap 16 (ash h 15)) (ash m -1))) ,h ,m)))
     (declare (type (unsigned-byte 128) half-h half-m))
     (vmap 16 (lambda (h m) (logand (rsp-clamp-s h m) #xFFF0)) half-h half-m)))

;; VMULQ: "a = ((i16)s * (i16)t) * 65536; if (a < 0) a += 31 * 65536; a =
;; sext48(a); acc_set; res[n] = clamp_signed(a >> 1) & 0xFFF0"
(defmips vmulq (:only :rsp) (:asm "vmulq" vd vs vt e) (:doc "Vector Multiply Integer (MPEG quantization)")
  (rsp-lane-op
      ((high (vmap 16 (lambda (s tv) (wrap 16 (ash (* (sext 16 s) (sext 16 tv)) -16))) s-v t-v))
       (low (vmap 16 (lambda (s tv) (wrap 16 (* s tv))) s-v t-v))
       (am (vmap 16 (lambda (h l) (if (logbitp 15 h) (wrap 16 (+ l 31)) l)) high low))
       (ah (vmap 16 (lambda (h l m) (if (> l m) (wrap 16 (+ h 1)) h)) high low am)))
    (set-reg rspacch ah)
    (set-reg rspaccm am)
    (set-reg rspaccl 0)
    (set-reg rspvr vd (rsp-half-clamped ah am))))

;; VMACQ: "if (a < 0 && !(a & (1 << 21))) a += 32 * 65536; else if (a >=
;; 32 * 65536 && !(a & (1 << 21))) a -= 32 * 65536; a = sext48(a); acc_set;
;; res[n] = clamp_signed(a >> 1) & 0xFFF0": bit 21 is bit 5 of the middle
;; slice, so the sum only sets it, and the difference may borrow from the
;; high slice
(defmips vmacq (:only :rsp) (:asm "vmacq" vd vs vt e) (:doc "Vector Accumulator Oddification (MPEG)")
  (rsp-lane-op
      ((h-v (reg rspacch)) (m-v (reg rspaccm))
       (down (vmap 16 (lambda (h m) (if (or (logbitp 5 m) (logbitp 15 h) (and (= h 0) (< m 32))) 0 #xFFFF)) h-v m-v))
       (am (vmap 16 (lambda (h m d) (if (/= d 0) (wrap 16 (- m 32)) (if (logbitp 15 h) (logior m 32) m))) h-v m-v down))
       (ah (vmap 16 (lambda (h m d) (if (and (/= d 0) (< m 32)) (wrap 16 (- h 1)) h)) h-v m-v down)))
    (set-reg rspacch ah)
    (set-reg rspaccm am)
    (set-reg rspvr vd (rsp-half-clamped ah am))))

;;; ---- add, subtract, absolute value --------------------------------------------------

;; VADD, VSUB: "carry = vco_carry[n]; r = (i16)s + (i16)t + carry" (or "s -
;; t - carry"); "acc_lo = (u16)r; res[n] = clamp16(r)"; then VCO is cleared
;; the sum of three passes a signed lane where s and t (or s and -t) have one sign and the low slice the other, and is
;; then the largest value of s's sign
(defmacro rsp-vaddsub (sub)
  (destructuring-bind (op back) (if sub '(- +) '(+ -)) ; (a carry is an all-ones lane, -1)
    `(rsp-lane-op ((carry (rsp-flag-lanes rspvco 0))
                   (r (rsp-lanes (s tv c) (wrap 16 (,back (wrap 16 (,op s tv)) c)) s-v t-v carry)))
       (set-reg rspaccl r)
       (set-reg rspvr vd (rsp-lanes (s tv r) (if (logbitp 15 (logand (logxor s r) ,(if sub '(logxor s tv) '(logxor tv r))))
                                                 (if (logbitp 15 s) #x8000 #x7FFF)
                                                 r)
                                    s-v t-v r))
       (set-reg rspvco 0))))

(defmips vadd (:only :rsp) (:asm "vadd" vd vs vt e) (:doc "Vector Add (with VCO's carry, saturated)")
  (rsp-vaddsub nil))
(defmips vsub (:only :rsp) (:asm "vsub" vd vs vt e) (:doc "Vector Subtract (with VCO's carry, saturated)")
  (rsp-vaddsub t))

;; VABS: "if (sv < 0) { acc = -t; res = t == INT16_MIN ? 0x7FFF : acc } else
;; { acc = sv == 0 ? 0 : t; res = acc }; acc_lo = acc"
(defmips vabs (:only :rsp) (:asm "vabs" vd vs vt e) (:doc "Vector Absolute Value (vt times the sign of vs)")
  (rsp-lane-op ()
    (set-reg rspaccl (vmap 16 (lambda (s tv) (if (< (sext 16 s) 0) (wrap 16 (- tv)) (if (= s 0) 0 tv))) s-v t-v))
    (set-reg rspvr vd (vmap 16 (lambda (s tv) (if (< (sext 16 s) 0) (if (= tv #x8000) #x7FFF (wrap 16 (- tv))) (if (= s 0) 0 tv))) s-v t-v))))

;; VADDC: "r = (u32)s + t; res = (u16)r; acc_lo = res; vco_carry = r >>
;; 16", VCO's not-equal cleared
(defmips vaddc (:only :rsp) (:asm "vaddc" vd vs vt e) (:doc "Vector Add, carry out to VCO")
  (rsp-lane-op ((r (rsp-lanes (s tv) (wrap 16 (+ s tv)) s-v t-v))
                (carry (rsp-lanes (s r) (if (> s r) #xFFFF 0) s-v r)))
    (set-reg rspaccl r)
    (set-reg rspvr vd r)
    (set-reg rspvco (rsp-flags carry 0))))

;; VSUBC: "r = (i32)s - (i32)t; res = (u16)r; acc_lo = res; vco_carry = r <
;; 0; vco_ne = r != 0"
(defmips vsubc (:only :rsp) (:asm "vsubc" vd vs vt e) (:doc "Vector Subtract, borrow and not-equal out to VCO")
  (rsp-lane-op ((r (rsp-lanes (s tv) (wrap 16 (- s tv)) s-v t-v))
                (borrow (rsp-lanes (s tv) (if (< s tv) #xFFFF 0) s-v t-v))
                (ne (rsp-lanes (s tv) (if (= s tv) 0 #xFFFF) s-v t-v)))
    (set-reg rspaccl r)
    (set-reg rspvr vd r)
    (set-reg rspvco (rsp-flags borrow ne))))

;; VSAR: "res[n] = e == 8 ? acc_hi[n] : e == 9 ? acc_mid[n] : e == 10 ?
;; acc_lo[n] : 0"; the accumulator is left as it is
(defmips vsar (:only :rsp) (:asm "vsar" vd vs vt e) (:doc "Vector Accumulator Read (a slice)")
  (set-reg rspvr vd (case e
                      (8 (reg rspacch))
                      (9 (reg rspaccm))
                      (10 (reg rspaccl))
                      (t 0))))

;;; ---- selects and compares --------------------------------------------------------
;;; COMPARE: "res[n] = cond ? s : t; vcc_lo = cond; acc_lo = res", then
;;; VCC's high byte and VCO cleared; carry and ne are VCO's bits of the lane

;; Every condition is a mask, a lane all ones or 0, and works on whole vectors.
(defmacro rsp-mask (params test &rest vectors) `(rsp-lanes ,params (if ,test #xFFFF 0) ,@vectors))
(defmacro rsp-not (m) `(wrap 128 (lognot ,m)))
;; A's lanes where the mask M is all ones, B's where it is 0
(defmacro rsp-pick (m a b) `(rsp-lanes (m a b) (logior (logand m a) (logand (wrap 16 (lognot m)) b)) ,m ,a ,b))
(defmacro rsp-negative (v) `(rsp-mask (x) (< (sext 16 x) 0) ,v))

(defmacro rsp-vcompare (cond &rest masks)
  `(rsp-lane-op (,@masks (eq (rsp-mask (s tv) (= s tv) s-v t-v)) (c ,cond) (r (rsp-pick c s-v t-v)))
     (set-reg rspaccl r)
     (set-reg rspvr vd r)
     (set-reg rspvcc (rsp-flags c 0))
     (set-reg rspvco 0)))

;; "VLT: cond = s < t || (eq && carry && ne)"
(defmips vlt (:only :rsp) (:asm "vlt" vd vs vt e) (:doc "Vector Select Less Than")
  (rsp-vcompare (logior (rsp-mask (s tv) (< (sext 16 s) (sext 16 tv)) s-v t-v) (logand eq both)) (both (rsp-flag-both rspvco))))
;; "VEQ: cond = eq && !ne"
(defmips veq (:only :rsp) (:asm "veq" vd vs vt e) (:doc "Vector Select Equal")
  (rsp-vcompare (logand eq (rsp-not ne)) (ne (rsp-flag-lanes rspvco 1))))
;; "VNE: cond = !eq || ne"
(defmips vne (:only :rsp) (:asm "vne" vd vs vt e) (:doc "Vector Select Not Equal")
  (rsp-vcompare (rsp-not (logand eq (rsp-not ne))) (ne (rsp-flag-lanes rspvco 1))))
;; "VGE: cond = s > t || (eq && !(carry && ne))"
(defmips vge (:only :rsp) (:asm "vge" vd vs vt e) (:doc "Vector Select Greater Than or Equal")
  (rsp-vcompare (logior (rsp-mask (s tv) (> (sext 16 s) (sext 16 tv)) s-v t-v) (logand eq (rsp-not both))) (both (rsp-flag-both rspvco))))

;; VMRG: "res[n] = vcc_lo[n] ? s[n] : t[n]; acc_lo = res", VCO cleared
(defmips vmrg (:only :rsp) (:asm "vmrg" vd vs vt e) (:doc "Vector Select Merge (by VCC)")
  (rsp-lane-op ((c (rsp-flag-lanes rspvcc 0)) (r (rsp-pick c s-v t-v)))
    (set-reg rspaccl r)
    (set-reg rspvr vd r)
    (set-reg rspvco 0)))

;;; ---- clip tests (VCH, VCL, VCR: "clip tests used for frustum clipping") ---------------
;;; The result is s or X, which is t where the signs are the same (VCL: VCO says so) and -t (VCR: ~t) where they
;;; differ: X where LE says so in the lanes that differ, where GE does in the others.

(defmacro rsp-vclip (bindings x &body body)
  `(rsp-lane-op (,@bindings (x ,x) (r (rsp-pick (rsp-pick sign le ge) x s-v)))
     (set-reg rspaccl r)
     (set-reg rspvr vd r)
     (set-reg rspvcc (rsp-flags le ge))
     ,@body))
;; T-V negated where SIGN is all ones
(defmacro rsp-negated () `(rsp-lanes (tv sg) (wrap 16 (- (logxor tv sg) sg)) t-v sign))

;; VCH: "sign = (s ^ t) < 0; if (sign) { sum = s + t; le = sum <= 0; ge = t
;; < 0; vce = sum == -1; eq = sum == 0; res = le ? -t : s } else { diff =
;; s - t; le = t < 0; ge = diff >= 0; eq = diff == 0; res = ge ? t : s };
;; ne = !(eq || vce)", every flag of the lane written, acc_lo = res
;; Where the signs differ the sum fits a signed lane, where they are the same the difference is not needed: s and
;; t are compared. EQ is s = X in both.
(defmips vch (:only :rsp) (:asm "vch" vd vs vt e) (:doc "Vector Select Clip Test High")
  (rsp-vclip ((sign (rsp-negative (logxor s-v t-v)))
              (sum (rsp-lanes (s tv) (wrap 16 (+ s tv)) s-v t-v))
              (neg (rsp-negative t-v))
              (le (rsp-pick sign (rsp-mask (m) (<= (sext 16 m) 0) sum) neg))
              (ge (rsp-pick sign neg (rsp-mask (s tv) (>= (sext 16 s) (sext 16 tv)) s-v t-v)))
              (ce (logand sign (rsp-mask (m) (= m #xFFFF) sum))))
      (rsp-negated)
    (set-reg rspvco (rsp-flags sign (rsp-not (logior ce (rsp-mask (s y) (= s y) s-v x)))))
    (set-reg rspvce (rsp-flag-byte ce))))

;; VCL: "sign, ne, vce, lo, hi" the lane's VCO, VCE and VCC; "if (sign) {
;; if (!ne) { sum = s + t; carry = sum > 0xFFFF; zero = (sum & 0xFFFF) ==
;; 0; lo = vce ? (zero || !carry) : (zero && !carry) }; res = lo ? -t : s }
;; else { if (!ne) hi = (i32)(s - t) >= 0; res = hi ? t : s }", s and t
;; unsigned; VCC written, acc_lo = res; then VCO and VCE cleared
(defmips vcl (:only :rsp) (:asm "vcl" vd vs vt e) (:doc "Vector Select Clip Test Low")
  (rsp-vclip ((sign (rsp-flag-lanes rspvco 0)) (ne (rsp-flag-lanes rspvco 1))
              (ce (rsp-flag-lanes rspvce 0))
              (sum (rsp-lanes (s tv) (wrap 16 (+ s tv)) s-v t-v))
              (zero (rsp-mask (m) (= m 0) sum))
              (fits (rsp-mask (m s) (>= m s) sum s-v)) ; no carry
              (le (rsp-pick (logand sign (rsp-not ne)) (rsp-pick ce (logior zero fits) (logand zero fits)) (rsp-flag-lanes rspvcc 0)))
              (ge (rsp-pick (logior sign ne) (rsp-flag-lanes rspvcc 1) (rsp-mask (s tv) (>= s tv) s-v t-v))))
      (rsp-negated)
    (set-reg rspvco 0)
    (set-reg rspvce 0)))

;; VCR: "sign = (s ^ t) < 0; if (sign) { ge = t < 0; le = s + t + 1 <= 0;
;; res = le ? ~t : s } else { le = t < 0; ge = s - t >= 0; res = ge ? t :
;; s }"; VCC written, acc_lo = res; VCO and VCE cleared
(defmips vcr (:only :rsp) (:asm "vcr" vd vs vt e) (:doc "Vector Select Clip Test Low (one's complement)")
  (rsp-vclip ((sign (rsp-negative (logxor s-v t-v)))
              (neg (rsp-negative t-v))
              (le (rsp-pick sign (rsp-mask (s tv) (< (sext 16 (wrap 16 (+ s tv))) 0) s-v t-v) neg))
              (ge (rsp-pick sign neg (rsp-mask (s tv) (>= (sext 16 s) (sext 16 tv)) s-v t-v))))
      (logxor t-v sign)
    (set-reg rspvco 0)
    (set-reg rspvce 0)))

;;; ---- logic ------------------------------------------------------------------------
;;; "res[n] = v; acc_lo = v"

(defmacro rsp-vlogic (form)
  `(let* ((s (reg rspvr vs)) (tv (rsp-vte (reg rspvr vt) e)) (v (wrap 128 ,form)))
     (declare (type (unsigned-byte 128) s tv v))
     (set-reg rspaccl v)
     (set-reg rspvr vd v)))

(defmips vand (:only :rsp) (:asm "vand" vd vs vt e) (:doc "Vector AND")
  (rsp-vlogic (logand s tv)))
(defmips vnand (:only :rsp) (:asm "vnand" vd vs vt e) (:doc "Vector NAND")
  (rsp-vlogic (lognot (logand s tv))))
(defmips vor (:only :rsp) (:asm "vor" vd vs vt e) (:doc "Vector OR")
  (rsp-vlogic (logior s tv)))
(defmips vnor (:only :rsp) (:asm "vnor" vd vs vt e) (:doc "Vector NOR")
  (rsp-vlogic (lognot (logior s tv))))
(defmips vxor (:only :rsp) (:asm "vxor" vd vs vt e) (:doc "Vector XOR")
  (rsp-vlogic (logxor s tv)))
(defmips vnxor (:only :rsp) (:asm "vnxor" vd vs vt e) (:doc "Vector NXOR")
  (rsp-vlogic (lognot (logxor s tv))))

;;; ---- the functions the RSP lacks; VNOP, VNULL ------------------------------------------

;; "the adder still writes vs + vt to the accumulator and the destination
;; receives zero"
(defmacro defrsp-reserved (&rest names)
  `(progn
     ,@(loop for name in names
             collect `(defmips ,name (:only :rsp) (:asm ,(string-downcase (symbol-name name)) vd vs vt e)
                        (:doc "a function the vector unit lacks: vs + vt to the accumulator, 0 to vd")
                        (let ((s-v (reg rspvr vs)) (t-v (rsp-vte (reg rspvr vt) e)))
                          (declare (type (unsigned-byte 128) s-v t-v))
                          (set-reg rspaccl (vmap 16 (lambda (s tv) (wrap 16 (+ s tv))) s-v t-v))
                          (set-reg rspvr vd 0))))))

(defrsp-reserved vsut vaddb vsubb vaccb vsucb vsad vsac vsum v30 v31 v46 v47
                 v70 v71 v72 v73 v74 v75 v76)

(defmips vnop (:only :rsp) (:asm "vnop") (:doc "Vector No Operation")
  nil)
(defmips vnull (:only :rsp) (:asm "vnull") (:doc "Vector No Operation (function 3Fh)")
  nil)

;;; ---- the reciprocal unit -------------------------------------------------------------
;;; "The hardware looks up a 512-entry ROM indexed by the 9 bits after the
;;; leading one of |input| (plus the exponent parity for rsqrt), forms a
;;; 17-bit mantissa 1.xxxx and shifts it by the exponent."

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rsp-rcp-entry (i)
    "\"rcp_rom[i] = i ? (u16)((((1ull << 34) / (512 + i)) + 1) >> 8) : 0xFFFF\""
    (if (= i 0) #xFFFF (ldb (byte 16 0) (ash (+ (floor (ash 1 34) (+ 512 i)) 1) -8))))
  (defun rsp-rsq-entry (i)
    "\"a = (i + 512) >> (i & 1); b = 1 << 17; while (a * (b + 1) * (b + 1) <
     (1 << 44)) b++; rsq_rom[i] = (u16)(b >> 1)\": the loop stops at the
     first b with a * (b + 1)^2 >= 2^44, so b is the largest with a * b^2 <
     2^44, isqrt((2^44 - 1) / a), or 2^17 if that is less"
    (let* ((a (ash (+ i 512) (- (logand i 1))))
           (b (max (ash 1 17) (isqrt (floor (1- (ash 1 44)) a)))))
      (ldb (byte 16 0) (ash b -1)))))

(declaim (type (simple-array (unsigned-byte 16) (512)) *rsp-rcp-rom* *rsp-rsq-rom*))
(defvar *rsp-rcp-rom*
  (let ((v (make-array 512 :element-type '(unsigned-byte 16))))
    (dotimes (i 512 v) (setf (aref v i) (rsp-rcp-entry i)))))
(defvar *rsp-rsq-rom*
  (let ((v (make-array 512 :element-type '(unsigned-byte 16))))
    (dotimes (i 512 v) (setf (aref v i) (rsp-rsq-entry i)))))

;; VU-RCP and VU-RSQ: "mask = input >> 31; data = input ^ mask; if (input >
;; -32768) data -= mask"; the ROM's index "((data << shift) & 0x7FC00000)
;; >> 22" after the leading zeros SHIFT; "result = (0x10000 | rom[index])
;; << 14"; returned "^ mask"; "if (data == 0) return 0x7FFF'FFFF" (VU-RSQ: "if
;; (input == 0)", the same), and FFFF0000h of -32768. Here INPUT and the value
;; are the 32 bits of those signed numbers, and the shift down, 31 less SHIFT,
;; is halved for the root.
(defmacro rsp-recip-value (input rsq)
  `(let* ((in ,input) (mask (if (logbitp 31 in) #xFFFFFFFF 0))
          (data (if (> (sext 32 in) -32768) (wrap 32 (- (logxor in mask) mask)) (logxor in mask)))
          (shift (clz 32 data)) (down (wrap 5 (- 31 shift)))
          (index (bit-field (wrap 32 (ash data shift)) 22 9)))
     (declare (type (unsigned-byte 32) in mask data) (type (unsigned-byte 6) shift) (type (unsigned-byte 9) index))
     (if (= data 0) #x7FFFFFFF
         (if (= in #xFFFF8000) #xFFFF0000
             (logxor (ash (ash (logior #x10000 ,(if (= rsq 0) '(aref *rsp-rcp-rom* index)
                                                    '(aref *rsp-rsq-rom* (logior (logand index #x1FE) (logand shift 1)))))
                               14)
                          (- ,(if (= rsq 0) 'down '(ash down -1))))
                     mask)))))
(defun rsp-recip (input rsq)
  "the reciprocal (RSQ 0) or reciprocal square root (RSQ 1) of the signed
   32-bit INPUT, as the vector unit computes it: a signed 32-bit result"
  (declare (type (signed-byte 32) input) (type (unsigned-byte 1) rsq))
  (let ((x (wrap 32 input))) (declare (type (unsigned-byte 32) x))
    (sext 32 (if (= rsq 0) (rsp-recip-value x 0) (rsp-recip-value x 1)))))

;; the single-lane instructions (SINGLE-LANE): the source is "vu->vr[vt][e &
;; 7]", the destination lane "de = vs & 7"; "memcpy(vu->acc_lo, vte,
;; ...)": every lane's low slice is vt through e; "vu->vr[vd][de] = out": OUT's value is a vector that holds out in
;; lane de
(defmacro rsp-single-lane (&body out)
  `(let* ((vte (rsp-vte (reg rspvr vt) e))
          (src (vlane vt (wrap 3 e)))
          (de (wrap 3 vs))
          (out (progn ,@out)))
     (declare (type (unsigned-byte 128) vte out) (ignorable src))
     (set-reg rspaccl vte)
     (set-reg rspvr vd (vmap 16 (lambda (n x old) (if (= n de) x old))
                            #x00000001000200030004000500060007 out (reg rspvr vd)))))

;; VRCP, VRSQ: "r = vu_rcp((i16)src); out = (u16)r; div_out = r >> 16; dph = false"
(defmacro rsp-vrecip-single (rsq)
  `(rsp-single-lane
     (let ((r (rsp-recip-value (wrap 32 (sext 16 src)) ,rsq)))
       (declare (type (unsigned-byte 32) r))
       (set-reg rspdivout (bit-field r 16 16))
       (set-reg rspdph 0)
       (vsplat 16 (wrap 16 r)))))

;; VRCPL, VRSQL: "in = dph ? (i32)(((u32)div_in << 16) | src) : (i32)(i16)src"
(defmacro rsp-vrecip-low (rsq)
  `(rsp-single-lane
     (let ((r (rsp-recip-value (if (= (reg rspdph) 1)
                                   (logior (ash (reg rspdivin) 16) src)
                                   (wrap 32 (sext 16 src)))
                               ,rsq)))
       (declare (type (unsigned-byte 32) r))
       (set-reg rspdivout (bit-field r 16 16))
       (set-reg rspdph 0)
       (vsplat 16 (wrap 16 r)))))

;; VRCPH, VRSQH: "div_in = src; out = div_out; dph = true"
(defmacro rsp-vrecip-high ()
  `(rsp-single-lane
     (let ((o (reg rspdivout)))
       (set-reg rspdivin src)
       (set-reg rspdph 1)
       (vsplat 16 o))))

(defmips vrcp (:only :rsp) (:asm "vrcp" vd vs vt e) (:doc "Vector Element Reciprocal (single precision)")
  (rsp-vrecip-single 0))
(defmips vrcpl (:only :rsp) (:asm "vrcpl" vd vs vt e) (:doc "Vector Element Reciprocal (low input, double after VRCPH)")
  (rsp-vrecip-low 0))
(defmips vrcph (:only :rsp) (:asm "vrcph" vd vs vt e) (:doc "Vector Element Reciprocal (high input; the high result out)")
  (rsp-vrecip-high))
(defmips vrsq (:only :rsp) (:asm "vrsq" vd vs vt e) (:doc "Vector Element Reciprocal Square Root (single precision)")
  (rsp-vrecip-single 1))
(defmips vrsql (:only :rsp) (:asm "vrsql" vd vs vt e) (:doc "Vector Element Reciprocal Square Root (low input)")
  (rsp-vrecip-low 1))
(defmips vrsqh (:only :rsp) (:asm "vrsqh" vd vs vt e) (:doc "Vector Element Reciprocal Square Root (high input)")
  (rsp-vrecip-high))

;; VMOV: "out = vte[de]"
(defmips vmov (:only :rsp) (:asm "vmov" vd vs vt e) (:doc "Vector Element Move")
  (rsp-single-lane vte))

;;; ---- moves (MOVES) -------------------------------------------------------------------

;; MFC2: "v = vr_byte(vs, e) << 8 | vr_byte(vs, (e + 1) & 15); r[rt] = (i16)v"
(defmips mfc2 (:only :rsp) (:asm "mfc2" rt vs e) (:doc "Move From COP2 (a vector register's 16 bits at byte e)")
  (set-gpr32 rt (sext 16 (logior (ash (vbyte vs e) 8) (vbyte vs (+ e 1))))))

;; MTC2: "vr_set_byte(vs, e, r[rt] >> 8); if (e != 15) vr_set_byte(vs, e + 1, r[rt])"
(defmips mtc2 (:only :rsp) (:asm "mtc2" rt vs e) (:doc "Move To COP2 (16 bits into a vector register at byte e)")
  (let ((v (reg gpr rt)))
    (set-vbyte vs e (bit-field v 8 8))
    (unless (= e 15)
      (set-vbyte vs (+ e 1) (wrap 8 v)))))

;; CFC2: "switch (vs & 3) { 0: VCO; 1: VCC; default: VCE }", sign-extended from 16 bits
(defmips cfc2 (:only :rsp) (:asm "cfc2" rt vs) (:doc "Move Control From COP2 (VCO, VCC, VCE)")
  (set-gpr32 rt (sext 16 (case (wrap 2 vs)
                           (0 (reg rspvco))
                           (1 (reg rspvcc))
                           (t (reg rspvce))))))

;; CTC2: VCO and VCC take 16 bits, VCE 8
(defmips ctc2 (:only :rsp) (:asm "ctc2" rt vs) (:doc "Move Control To COP2 (VCO, VCC, VCE)")
  (let ((v (reg gpr rt)))
    (case (wrap 2 vs)
      (0 (set-reg rspvco (wrap 16 v)))
      (1 (set-reg rspvcc (wrap 16 v)))
      (t (set-reg rspvce (wrap 8 v))))))

;;; ---- LWC2 and SWC2 (RSP-VU-LOAD, RSP-VU-STORE) --------------------------------------
;;; "[25:21] base [20:16] vt [15:11] op [10:7] element [6:0] offset. The
;;; 7-bit signed offset is scaled by the access size." Each DMEM byte's
;;; address wraps at 4 KiB (DMEM8).

;; the address: "r[base] + off * ls_scale[op]", SCALE the form's
(defmacro rsp-vaddr (scale) `(wrap 32 (+ (reg gpr rs) (* (sext 7 offset) ,scale))))

;; A load puts some bytes in a row of DMEM into some in a row of vt and keeps the others: the bytes as a value from
;; the register's top (byte 0) on, moved down to byte B, with a mask of the bytes it has.
(defmacro rsp-put-bytes (bytes mask b)
  `(let ((new ,bytes) (has ,mask) (down (* 8 ,b)) (old (reg rspvr vt)))
     (declare (type (unsigned-byte 128) new has old) (type (unsigned-byte 32) down))
     (set-reg rspvr vt (logior (ash new (- down)) (logand old (logxor (ash has (- down)) #xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF))))))
;; the 16 bytes of DMEM around offset A
(defmacro dmem-quad (a) `(mem-read 128 (+ +rsp-dmem+ (logand ,a #xFF0))))

;; LBV LSV LLV LDV: "for (b = e; b < e + size && b < 16; b++) vr_set_byte(vt, b, dmem_r8(addr++))"
(defmacro rsp-load-bytes (size)
  `(let ((a (wrap 12 (rsp-vaddr ,size))))
     (rsp-put-bytes (ash (the (unsigned-byte ,(* 8 size))
                              ,(if (= size 1) '(dmem8 a) `(if (<= a ,(- 4096 size)) (mem-read ,(* 8 size) (+ +rsp-dmem+ a)) (rsp-dmem-read ,(* 8 size) a))))
                         ,(- 128 (* 8 size)))
                    ,(ash (1- (ash 1 (* 8 size))) (- 128 (* 8 size))) e)))

(defmips lbv (:only :rsp) (:asm "lbv" vt e (simm offset) rs) (:doc "Load Byte into Vector")
  (rsp-load-bytes 1))
(defmips lsv (:only :rsp) (:asm "lsv" vt e (simm offset) rs) (:doc "Load Short into Vector")
  (rsp-load-bytes 2))
(defmips llv (:only :rsp) (:asm "llv" vt e (simm offset) rs) (:doc "Load Long into Vector")
  (rsp-load-bytes 4))
(defmips ldv (:only :rsp) (:asm "ldv" vt e (simm offset) rs) (:doc "Load Double into Vector")
  (rsp-load-bytes 8))

;; LQV: "up to the 16-byte boundary": "end = 16 + e - (addr & 15), at most
;; 16; for (b = e; b < end; b++) vr_set_byte(vt, b, dmem_r8(addr++))"
(defmips lqv (:only :rsp) (:asm "lqv" vt e (simm offset) rs) (:doc "Load Quad into Vector (to the 16-byte boundary)")
  (let* ((a (rsp-vaddr 16)) (k (* 8 (wrap 4 a))))
    (declare (type (unsigned-byte 32) k))
    (rsp-put-bytes (wrap 128 (ash (dmem-quad a) k)) (wrap 128 (ash #xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF k)) e)))

;; LRV: "the part before the boundary": "start = 16 - ((addr & 15) - e);
;; addr &= ~15; for (b = start; b < 16; b++) vr_set_byte(vt, b, dmem_r8(addr++))"
(defmips lrv (:only :rsp) (:asm "lrv" vt e (simm offset) rs) (:doc "Load Quad Right into Vector (before the 16-byte boundary)")
  (let* ((a (rsp-vaddr 16)) (n (wrap 4 a)))
    (when (> n e) (rsp-put-bytes (dmem-quad a) #xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF (- 16 (- n e))))))

;; LPV, LUV, LHV: "index = (addr & 7) - e; addr &= ~7", lane n from
;; "dmem_r8(addr + ((index + n * STEP) & 15)) << SHIFT"
(defmacro rsp-load-packed (step shift)
  `(let* ((a (rsp-vaddr ,(if (= step 1) 8 16))) (index (- (wrap 3 a) e)) (base (logandc2 a 7)))
     (set-reg rspvr vt (vlanes-be 16 (n) (ash (dmem8 (+ base (wrap 4 (+ index (* n ,step))))) ,shift)))))

(defmips lpv (:only :rsp) (:asm "lpv" vt e (simm offset) rs) (:doc "Load Packed Signed into Vector (bytes << 8)")
  (rsp-load-packed 1 8))
(defmips luv (:only :rsp) (:asm "luv" vt e (simm offset) rs) (:doc "Load Packed Unsigned into Vector (bytes << 7)")
  (rsp-load-packed 1 7))
(defmips lhv (:only :rsp) (:asm "lhv" vt e (simm offset) rs) (:doc "Load Alternate Bytes into Vector (every other byte << 7)")
  (rsp-load-packed 2 7))

;; LFV: "every fourth byte << 7": "tmp[n] = dmem_r8(addr + ((index + n *
;; 4) & 15)) << 7; tmp[n + 4] = dmem_r8(addr + ((index + n * 4 + 8) & 15))
;; << 7" for n < 4; then bytes e .. min(e + 8, 16) - 1 of vt from tmp's
(defmips lfv (:only :rsp) (:asm "lfv" vt e (simm offset) rs) (:doc "Load Fourth Bytes into Vector (every fourth byte << 7)")
  (let* ((a (rsp-vaddr 16)) (index (- (wrap 3 a) e)) (base (logandc2 a 7))
         (tmp (vlanes-be 16 (n) (ash (dmem8 (+ base (wrap 4 (+ index (* (logand n 3) 4) (* (ash n -2) 8))))) 7))))
    (loop for b from e below (min (+ e 8) 16)
          do (set-vbyte vt b (lane-be 8 tmp b)))))

;; LTV: "transposed load": "begin = addr & ~7; addr = begin + ((e + (addr &
;; 8)) & 15); base = vt & ~7; off = e >> 1"; for n < 8 two bytes of
;; register base + off at 2n, 2n + 1, the address wrapping within the 16
;; bytes from begin; "off = (off + 1) & 7"
(defmips ltv (:only :rsp) (:asm "ltv" vt e (simm offset) rs) (:doc "Load Transposed (a diagonal of eight registers)")
  (let* ((a (rsp-vaddr 16)) (begin (logandc2 a 7)) (k (wrap 4 (+ e (logand a 8))))
         (base (logandc2 vt 7)) (off (ash e -1)))
    (dotimes (n 8)
      (set-vbyte (+ base off) (* 2 n) (dmem8 (+ begin k)))
      (setq k (wrap 4 (+ k 1)))
      (set-vbyte (+ base off) (+ (* 2 n) 1) (dmem8 (+ begin k)))
      (setq k (wrap 4 (+ k 1)))
      (setq off (wrap 3 (+ off 1))))))

;; SBV SSV SLV SDV: "for (n = 0; n < size; n++) dmem_w8(addr + n, vr_byte(vt, (e + n) & 15))"
(defmacro rsp-store-bytes (size)
  `(let ((a (rsp-vaddr ,size)))
     (dotimes (n ,size)
       (set-dmem8 (+ a n) (vbyte vt (+ e n))))))

(defmips sbv (:only :rsp) (:asm "sbv" vt e (simm offset) rs) (:doc "Store Byte from Vector")
  (rsp-store-bytes 1))
(defmips ssv (:only :rsp) (:asm "ssv" vt e (simm offset) rs) (:doc "Store Short from Vector")
  (rsp-store-bytes 2))
(defmips slv (:only :rsp) (:asm "slv" vt e (simm offset) rs) (:doc "Store Long from Vector")
  (rsp-store-bytes 4))
(defmips sdv (:only :rsp) (:asm "sdv" vt e (simm offset) rs) (:doc "Store Double from Vector")
  (rsp-store-bytes 8))

;; SQV: "end = e + (16 - (addr & 15)); for (b = e; b < end; b++)
;; dmem_w8(addr++, vr_byte(vt, b & 15))"
(defmips sqv (:only :rsp) (:asm "sqv" vt e (simm offset) rs) (:doc "Store Quad from Vector (to the 16-byte boundary)")
  (let ((a (rsp-vaddr 16)))
    (if (= (wrap 4 a) 0)
        (mem-write 128 (+ +rsp-dmem+ (wrap 12 a)) (rotl 128 (reg rspvr vt) (* 8 e)))
        (loop for b from e below (+ e (- 16 (wrap 4 a)))
              do (set-dmem8 (+ a (- b e)) (vbyte vt b))))))

;; SRV: "end = e + (addr & 15); base = 16 - (addr & 15); addr &= ~15; for
;; (b = e; b < end; b++) dmem_w8(addr++, vr_byte(vt, (b + base) & 15))"
(defmips srv (:only :rsp) (:asm "srv" vt e (simm offset) rs) (:doc "Store Quad Right from Vector (before the 16-byte boundary)")
  (let* ((a (rsp-vaddr 16)) (shift (- 16 (wrap 4 a))) (base (logandc2 a 15)))
    (loop for b from e below (+ e (wrap 4 a))
          do (set-dmem8 (+ base (- b e)) (vbyte vt (+ b shift))))))

;; SPV, SUV: "for (b = e; b < e + 8; b++) { packed_half = ((b & 15) < 8)
;; == (op == SPV); v = packed_half ? vr_byte(vt, (b & 7) << 1) :
;; (u8)(vr[vt][b & 7] >> 7); dmem_w8(addr++, v) }"
(defmacro rsp-store-packed (spv)
  `(let ((a (rsp-vaddr 8)))
     (loop for b from e below (+ e 8)
           do (set-dmem8 (+ a (- b e))
                         (if ,(if spv '(< (wrap 4 b) 8) '(>= (wrap 4 b) 8))
                             (vbyte vt (ash (wrap 3 b) 1))
                             (bit-field (vlane vt b) 7 8))))))

(defmips spv (:only :rsp) (:asm "spv" vt e (simm offset) rs) (:doc "Store Packed Signed from Vector (the high bytes)")
  (rsp-store-packed t))
(defmips suv (:only :rsp) (:asm "suv" vt e (simm offset) rs) (:doc "Store Packed Unsigned from Vector (lanes >> 7)")
  (rsp-store-packed nil))

;; SHV: "index = addr & 7; addr &= ~7; for (n = 0; n < 8; n++) { b = e + n *
;; 2; v = vr_byte(vt, b & 15) << 1 | vr_byte(vt, (b + 1) & 15) >> 7;
;; dmem_w8(addr + ((index + n * 2) & 15), v) }"
(defmips shv (:only :rsp) (:asm "shv" vt e (simm offset) rs) (:doc "Store Alternate Bytes from Vector (lanes >> 7)")
  (let* ((a (rsp-vaddr 16)) (index (wrap 3 a)) (base (logandc2 a 7)))
    (dotimes (n 8)
      (let ((b (+ e (* n 2))))
        (set-dmem8 (+ base (wrap 4 (+ index (* n 2))))
                   (logior (ash (vbyte vt b) 1) (ash (vbyte vt (+ b 1)) -7)))))))

;; SFV: four lanes >> 7, to every fourth byte: "base = addr & 7; addr &= ~7;
;; for (n = 0; n < 4; n++) dmem_w8(addr + ((base + n * 4) & 15), valid[e] ?
;; (u8)(vr[vt][lanes[e][n]] >> 7) : 0)"; the lanes by e: 0 and 15 {0, 1,
;; 2, 3}, 1 {6, 7, 4, 5}, 4 {1, 2, 3, 0}, 5 {7, 4, 5, 6}, 8 {4, 5, 6, 7},
;; 11 {3, 0, 1, 2}, 12 {5, 6, 7, 4}: the half (0 or 4) plus (first + n) mod
;; 4; any other e stores zeros
(defmips sfv (:only :rsp) (:asm "sfv" vt e (simm offset) rs) (:doc "Store Fourth Bytes from Vector (four lanes >> 7)")
  (let* ((a (rsp-vaddr 16)) (index (wrap 3 a)) (base (logandc2 a 7))
         (half (case e ((1 5 8 12) 4) (t 0)))
         (first (case e ((0 15 8) 0) ((4 12) 1) (1 2) ((5 11) 3) (t 0)))
         (valid (case e ((0 1 4 5 8 11 12 15) t) (t nil))))
    (dotimes (n 4)
      (set-dmem8 (+ base (wrap 4 (+ index (* n 4))))
                 (if valid (bit-field (vlane vt (+ half (wrap 2 (+ first n)))) 7 8) 0)))))

;; SWV: "base = addr & 7; addr &= ~7; for (b = e; b < e + 16; b++)
;; dmem_w8(addr + (base++ & 15), vr_byte(vt, b & 15))"
(defmips swv (:only :rsp) (:asm "swv" vt e (simm offset) rs) (:doc "Store Wrapped from Vector (16 bytes, rotated within 16)")
  (let* ((a (rsp-vaddr 16)) (index (wrap 3 a)) (base (logandc2 a 7)))
    (dotimes (n 16)
      (set-dmem8 (+ base (wrap 4 (+ index n))) (vbyte vt (+ e n))))))

;; STV: "transposed store": "start = vt & ~7; element = 16 - (e & ~1); base
;; = (addr & 7) - (e & ~1); addr &= ~7"; for each register of the eight from
;; start, two bytes "dmem_w8(addr + (base++ & 15), vr_byte(reg, element++ & 15))"
(defmips stv (:only :rsp) (:asm "stv" vt e (simm offset) rs) (:doc "Store Transposed (a diagonal of eight registers)")
  (let* ((a (rsp-vaddr 16)) (start (logandc2 vt 7)) (el (- 16 (logandc2 e 1)))
         (k (wrap 4 (- (wrap 3 a) (logandc2 e 1)))) (base (logandc2 a 7)))
    (dotimes (i 8)
      (set-dmem8 (+ base k) (vbyte (+ start i) el))
      (setq k (wrap 4 (+ k 1)) el (+ el 1))
      (set-dmem8 (+ base k) (vbyte (+ start i) el))
      (setq k (wrap 4 (+ k 1)) el (+ el 1)))))
