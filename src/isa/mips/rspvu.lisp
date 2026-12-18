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

;; the accumulator of lane N, signed; written back cut to 48 bits ("sext48")
(defmacro acc (n) `(sext 48 (reg rspacc ,n)))
(defmacro set-acc (n a) `(set-reg rspacc ,n (wrap 48 ,a)))
;; its low slice replaced by X
(defmacro set-acc-lo (n x) `(set-reg rspacc ,n (dpb ,x (byte 16 0) (reg rspacc ,n))))

;; bit N of a flag register; (set-flag file n b) writes it
(defmacro flag (file n) `(bit-at (reg ,file) ,n))
(defmacro set-flag (file n b) `(set-reg ,file (dpb ,b (byte 1 ,n) (reg ,file))))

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
  `(cond ((< ,e 2) ,n)
         ((< ,e 4) (logior (logand ,n 6) (logand ,e 1)))
         ((< ,e 8) (logior (logand ,n 4) (logand ,e 3)))
         (t (logand ,e 7))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rsp-elem-const (e n)
    "element index of vector lane N under selector E (constant specialization)"
    (cond ((< e 2) n)
          ((< e 4) (logior (logand n 6) (logand e 1)))
          ((< e 8) (logior (logand n 4) (logand e 3)))
          (t (logand e 7)))))

(defmacro rsp-vte (v e)
  "the vector V through element selector E"
  (let ((vv (gensym "V")) (ee (gensym "E")))
    `(let ((,vv (wrap 128 ,v)) (,ee (bit-field ,e 0 4)))
       (logior (if (< ,ee 2) ,vv 0)
               ,@(loop for k from 2 below 16
                       collect `(if (= ,ee ,k)
                                    (logior
                                      ,@(loop for n below 8
                                              for dst = (* 16 (- 7 n))
                                              for src = (* 16 (- 7 (rsp-elem-const k n)))
                                              for piece = (if (= src 0) `(wrap 16 ,vv) `(bit-field ,vv ,src 16))
                                              collect (if (= dst 0) piece `(ash ,piece ,dst))))
                                    0))))))

;; a computational instruction lane by lane: for N 0..7, S lane N of vs and
;; TV lane N of vt through e (both u16, read before anything is written);
;; BODY's value is lane N of vd
(defmacro rsp-vop ((n s tv) &body body)
  (let ((vsv (gensym "VS")) (vtv (gensym "VT")) (r (gensym "R")))
    `(let ((,vsv (reg rspvr vs)) (,vtv (rsp-vte (reg rspvr vt) e)) (,r 0))
       (declare (type (unsigned-byte 128) ,r))
       (dotimes (,n 8)
         (let ((,s (lane-be 16 ,vsv ,n)) (,tv (lane-be 16 ,vtv ,n)))
           (declare (type (unsigned-byte 16) ,s ,tv) (ignorable ,s ,tv))
           (setq ,r (set-lane-be 16 ,r ,n (progn ,@body)))))
       (set-reg rspvr vd ,r))))

;;; ---- the clamps (the header of rsp_vu.c) -------------------------------------------
;;; "the destination receives a clamped 16-bit slice" of the accumulator A:
;;; its hi:mid read as a signed 32-bit number, (ash a -16)

;; "signed mid: hi:mid clamped to s16"
(defmacro clamp-signed (a) `(wrap 16 (saturate -32768 32767 (ash ,a -16))))

;; "unsigned mid: negative -> 0, > 0x7FFF -> 0xFFFF"
(defmacro clamp-unsigned (a)
  (let ((hm (gensym "HM")))
    `(let ((,hm (ash ,a -16))) (cond ((< ,hm 0) 0) ((> ,hm 32767) #xFFFF) (t ,hm)))))

;; "low: low slice, or 0 / 0xFFFF when hi:mid is outside the s16 range"
(defmacro clamp-low (a)
  (let ((hm (gensym "HM")))
    `(let ((,hm (ash ,a -16))) (cond ((< ,hm -32768) 0) ((> ,hm 32767) #xFFFF) (t (wrap 16 ,a))))))

;;; ---- the multiplies (MULTIPLY, PRODUCT) ----------------------------------------------

;; the product of lanes S and TV for a multiply of KIND
(defmacro rsp-product (kind s tv)
  (ecase kind
    ((:f :u) `(* (sext 16 ,s) (sext 16 ,tv) 2))             ; "(i16)s * (i16)t * 2"
    (:dl `(ash (* ,s ,tv) -16))                             ; "((u32)s * (u32)t) >> 16"
    (:dm `(* (sext 16 ,s) ,tv))                             ; "(i16)s * (i64)t"
    (:dn `(* ,s (sext 16 ,tv)))                             ; "(i64)s * (i64)(i16)t"
    (:dh `(* (sext 16 ,s) (sext 16 ,tv) 65536))))           ; "((i16)s * (i16)t) * 65536"

;; "a = accumulate ? acc_get(vu, n) + p : p + (round ? 0x8000 : 0); a =
;; sext48(a); acc_set(vu, n, a)", then the clamp of KIND
(defmacro rsp-vmul (kind accumulate round)
  `(rsp-vop (n s tv)
     (let ((a (sext 48 (+ ,(cond (accumulate '(acc n)) (round #x8000) (t 0))
                          (rsp-product ,kind s tv)))))
       (set-acc n a)
       ,(ecase kind
          ((:f :dm :dh) '(clamp-signed a))
          (:u '(clamp-unsigned a))
          ((:dl :dn) '(clamp-low a))))))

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
;; acc_set; res[n] = clamp_signed(a)"; vs is the instruction's field
(defmacro rsp-vrnd (when-negative)
  `(rsp-vop (n s tv)
     (let ((a (acc n)))
       (when ,(if when-negative '(< a 0) '(>= a 0))
         (setq a (sext 48 (+ a (if (= (wrap 1 vs) 1) (* (sext 16 tv) 65536) (sext 16 tv)))))
         (set-acc n a))
       (clamp-signed a))))

(defmips vrndp (:only :rsp) (:asm "vrndp" vd vs vt e) (:doc "Vector Round (when the accumulator is not negative)")
  (rsp-vrnd nil))
(defmips vrndn (:only :rsp) (:asm "vrndn" vd vs vt e) (:doc "Vector Round (when the accumulator is negative)")
  (rsp-vrnd t))

;; VMULQ: "a = ((i16)s * (i16)t) * 65536; if (a < 0) a += 31 * 65536; a =
;; sext48(a); acc_set; res[n] = clamp_signed(a >> 1) & 0xFFF0"
(defmips vmulq (:only :rsp) (:asm "vmulq" vd vs vt e) (:doc "Vector Multiply Integer (MPEG quantization)")
  (rsp-vop (n s tv)
    (let ((a (* (sext 16 s) (sext 16 tv) 65536)))
      (when (< a 0) (setq a (+ a (* 31 65536))))
      (setq a (sext 48 a))
      (set-acc n a)
      (logand (clamp-signed (ash a -1)) #xFFF0))))

;; VMACQ: "if (a < 0 && !(a & (1 << 21))) a += 32 * 65536; else if (a >=
;; 32 * 65536 && !(a & (1 << 21))) a -= 32 * 65536; a = sext48(a); acc_set;
;; res[n] = clamp_signed(a >> 1) & 0xFFF0"
(defmips vmacq (:only :rsp) (:asm "vmacq" vd vs vt e) (:doc "Vector Accumulator Oddification (MPEG)")
  (rsp-vop (n s tv)
    (let ((a (acc n)))
      (cond ((and (< a 0) (= (bit-at a 21) 0)) (setq a (+ a (* 32 65536))))
            ((and (>= a (* 32 65536)) (= (bit-at a 21) 0)) (setq a (- a (* 32 65536)))))
      (setq a (sext 48 a))
      (set-acc n a)
      (logand (clamp-signed (ash a -1)) #xFFF0))))

;;; ---- add, subtract, absolute value --------------------------------------------------

;; VADD, VSUB: "carry = vco_carry[n]; r = (i16)s + (i16)t + carry" (or "s -
;; t - carry"); "acc_lo = (u16)r; res[n] = clamp16(r)"; then VCO is cleared
(defmacro rsp-vaddsub (sub)
  `(progn
     (rsp-vop (n s tv)
       (let ((r (,(if sub '- '+) (sext 16 s) (sext 16 tv) (flag rspvco n))))
         (set-acc-lo n (wrap 16 r))
         (wrap 16 (saturate -32768 32767 r))))
     (set-reg rspvco 0)))

(defmips vadd (:only :rsp) (:asm "vadd" vd vs vt e) (:doc "Vector Add (with VCO's carry, saturated)")
  (rsp-vaddsub nil))
(defmips vsub (:only :rsp) (:asm "vsub" vd vs vt e) (:doc "Vector Subtract (with VCO's carry, saturated)")
  (rsp-vaddsub t))

;; VABS: "if (sv < 0) { acc = -t; res = t == INT16_MIN ? 0x7FFF : acc } else
;; { acc = sv == 0 ? 0 : t; res = acc }; acc_lo = acc"
(defmips vabs (:only :rsp) (:asm "vabs" vd vs vt e) (:doc "Vector Absolute Value (vt times the sign of vs)")
  (rsp-vop (n s tv)
    (if (< (sext 16 s) 0)
        (let ((a (wrap 16 (- tv))))
          (set-acc-lo n a)
          (if (= tv #x8000) #x7FFF a))
        (let ((a (if (= s 0) 0 tv)))
          (set-acc-lo n a)
          a))))

;; VADDC: "r = (u32)s + t; res = (u16)r; acc_lo = res; vco_carry = r >>
;; 16", VCO's not-equal cleared
(defmips vaddc (:only :rsp) (:asm "vaddc" vd vs vt e) (:doc "Vector Add, carry out to VCO")
  (set-reg rspvco 0)
  (rsp-vop (n s tv)
    (let ((r (+ s tv)))
      (set-acc-lo n (wrap 16 r))
      (set-flag rspvco n (bit-at r 16))
      (wrap 16 r))))

;; VSUBC: "r = (i32)s - (i32)t; res = (u16)r; acc_lo = res; vco_carry = r <
;; 0; vco_ne = r != 0"
(defmips vsubc (:only :rsp) (:asm "vsubc" vd vs vt e) (:doc "Vector Subtract, borrow and not-equal out to VCO")
  (set-reg rspvco 0)
  (rsp-vop (n s tv)
    (let ((r (- s tv)))
      (set-acc-lo n (wrap 16 r))
      (set-flag rspvco n (b2i (< r 0)))
      (set-flag rspvco (+ n 8) (b2i (/= r 0)))
      (wrap 16 r))))

;; VSAR: "res[n] = e == 8 ? acc_hi[n] : e == 9 ? acc_mid[n] : e == 10 ?
;; acc_lo[n] : 0"; the accumulator is left as it is
(defmips vsar (:only :rsp) (:asm "vsar" vd vs vt e) (:doc "Vector Accumulator Read (a slice)")
  (case (wrap 4 e)
    (8 (set-reg rspvr vd (vlanes-be 16 (n) (bit-field (reg rspacc n) 32 16))))
    (9 (set-reg rspvr vd (vlanes-be 16 (n) (bit-field (reg rspacc n) 16 16))))
    (10 (set-reg rspvr vd (vlanes-be 16 (n) (bit-field (reg rspacc n) 0 16))))
    (t (set-reg rspvr vd 0))))

;;; ---- selects and compares --------------------------------------------------------
;;; COMPARE: "res[n] = cond ? s : t; vcc_lo = cond; acc_lo = res", then
;;; VCC's high byte and VCO cleared; carry and ne are VCO's bits of the lane

(defmacro rsp-vcompare (cond)
  `(progn
     (rsp-vop (n s tv)
       (let* ((ss (sext 16 s)) (ts (sext 16 tv))
              (carry (= (flag rspvco n) 1)) (ne (= (flag rspvco (+ n 8)) 1))
              (eq (= ss ts)) (c ,cond) (r (if c s tv)))
         (declare (ignorable ss ts carry ne eq))
         (set-flag rspvcc n (b2i c))
         (set-acc-lo n r)
         r))
     (set-reg rspvcc (logand (reg rspvcc) #xFF))
     (set-reg rspvco 0)))

;; "VLT: cond = s < t || (eq && carry && ne)"
(defmips vlt (:only :rsp) (:asm "vlt" vd vs vt e) (:doc "Vector Select Less Than")
  (rsp-vcompare (or (< ss ts) (and eq carry ne))))
;; "VEQ: cond = eq && !ne"
(defmips veq (:only :rsp) (:asm "veq" vd vs vt e) (:doc "Vector Select Equal")
  (rsp-vcompare (and eq (not ne))))
;; "VNE: cond = !eq || ne"
(defmips vne (:only :rsp) (:asm "vne" vd vs vt e) (:doc "Vector Select Not Equal")
  (rsp-vcompare (or (not eq) ne)))
;; "VGE: cond = s > t || (eq && !(carry && ne))"
(defmips vge (:only :rsp) (:asm "vge" vd vs vt e) (:doc "Vector Select Greater Than or Equal")
  (rsp-vcompare (or (> ss ts) (and eq (not (and carry ne))))))

;; VMRG: "res[n] = vcc_lo[n] ? s[n] : t[n]; acc_lo = res", VCO cleared
(defmips vmrg (:only :rsp) (:asm "vmrg" vd vs vt e) (:doc "Vector Select Merge (by VCC)")
  (rsp-vop (n s tv)
    (let ((r (if (= (flag rspvcc n) 1) s tv)))
      (set-acc-lo n r)
      r))
  (set-reg rspvco 0))

;;; ---- clip tests (VCH, VCL, VCR: "clip tests used for frustum clipping") ---------------

;; VCH: "sign = (s ^ t) < 0; if (sign) { sum = s + t; le = sum <= 0; ge = t
;; < 0; vce = sum == -1; eq = sum == 0; res = le ? -t : s } else { diff =
;; s - t; le = t < 0; ge = diff >= 0; eq = diff == 0; res = ge ? t : s };
;; ne = !(eq || vce)", every flag of the lane written, acc_lo = res
(defmips vch (:only :rsp) (:asm "vch" vd vs vt e) (:doc "Vector Select Clip Test High")
  (rsp-vop (n s tv)
    (let* ((ss (sext 16 s)) (ts (sext 16 tv)) (sign (< (logxor ss ts) 0))
           (le nil) (ge nil) (ce nil) (eq nil) (r 0))
      (declare (type (unsigned-byte 16) r))
      (if sign
          (let ((sum (+ ss ts)))
            (setq le (<= sum 0) ge (< ts 0) ce (= sum -1) eq (= sum 0)
                  r (if le (wrap 16 (- ts)) s)))
          (let ((diff (- ss ts)))
            (setq le (< ts 0) ge (>= diff 0) eq (= diff 0)
                  r (if ge tv s))))
      (set-flag rspvcc n (b2i le))
      (set-flag rspvcc (+ n 8) (b2i ge))
      (set-flag rspvco n (b2i sign))
      (set-flag rspvco (+ n 8) (b2i (not (or eq ce))))
      (set-flag rspvce n (b2i ce))
      (set-acc-lo n r)
      r)))

;; VCL: "sign, ne, vce, lo, hi" the lane's VCO, VCE and VCC; "if (sign) {
;; if (!ne) { sum = s + t; carry = sum > 0xFFFF; zero = (sum & 0xFFFF) ==
;; 0; lo = vce ? (zero || !carry) : (zero && !carry) }; res = lo ? -t : s }
;; else { if (!ne) hi = (i32)(s - t) >= 0; res = hi ? t : s }", s and t
;; unsigned; VCC written, acc_lo = res; then VCO and VCE cleared
(defmips vcl (:only :rsp) (:asm "vcl" vd vs vt e) (:doc "Vector Select Clip Test Low")
  (rsp-vop (n s tv)
    (let ((lo (= (flag rspvcc n) 1)) (hi (= (flag rspvcc (+ n 8)) 1)) (r 0))
      (declare (type (unsigned-byte 16) r))
      (if (= (flag rspvco n) 1)
          (progn
            (when (= (flag rspvco (+ n 8)) 0)
              (let* ((sum (+ s tv)) (carry (> sum #xFFFF)) (zero (= (wrap 16 sum) 0)))
                (setq lo (if (= (flag rspvce n) 1)
                             (or zero (not carry))
                             (and zero (not carry))))))
            (setq r (if lo (wrap 16 (- tv)) s)))
          (progn
            (when (= (flag rspvco (+ n 8)) 0)
              (setq hi (>= s tv)))
            (setq r (if hi tv s))))
      (set-flag rspvcc n (b2i lo))
      (set-flag rspvcc (+ n 8) (b2i hi))
      (set-acc-lo n r)
      r))
  (set-reg rspvco 0)
  (set-reg rspvce 0))

;; VCR: "sign = (s ^ t) < 0; if (sign) { ge = t < 0; le = s + t + 1 <= 0;
;; res = le ? ~t : s } else { le = t < 0; ge = s - t >= 0; res = ge ? t :
;; s }"; VCC written, acc_lo = res; VCO and VCE cleared
(defmips vcr (:only :rsp) (:asm "vcr" vd vs vt e) (:doc "Vector Select Clip Test Low (one's complement)")
  (rsp-vop (n s tv)
    (let* ((ss (sext 16 s)) (ts (sext 16 tv)) (sign (< (logxor ss ts) 0))
           (le (if sign (<= (+ ss ts 1) 0) (< ts 0)))
           (ge (if sign (< ts 0) (>= (- ss ts) 0)))
           (r (if sign (if le (wrap 16 (lognot tv)) s) (if ge tv s))))
      (set-flag rspvcc n (b2i le))
      (set-flag rspvcc (+ n 8) (b2i ge))
      (set-acc-lo n r)
      r))
  (set-reg rspvco 0)
  (set-reg rspvce 0))

;;; ---- logic ------------------------------------------------------------------------
;;; "res[n] = v; acc_lo = v"

(defmacro rsp-vlogic (form)
  `(rsp-vop (n s tv)
     (let ((v (wrap 16 ,form)))
       (set-acc-lo n v)
       v)))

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
                        (rsp-vop (n s tv)
                          (set-acc-lo n (wrap 16 (+ s tv)))
                          0)))))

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
;; << 14"; returned "^ mask". Both give a signed 32-bit integer.
(defun rsp-recip (input rsq)
  "the reciprocal (RSQ 0) or reciprocal square root (RSQ 1) of the signed
   32-bit INPUT, as the vector unit computes it: a signed 32-bit result"
  (declare (type (signed-byte 32) input) (type (unsigned-byte 1) rsq))
  (let* ((mask (if (< input 0) -1 0))
         (data (if (> input -32768) (- (logxor input mask) mask) (logxor input mask))))
    ;; "if (data == 0) return 0x7FFF'FFFF" (VU-RSQ: "if (input == 0)", the same)
    (cond ((= data 0) #x7FFFFFFF)
          ((= input -32768) (sext 32 #xFFFF0000))
          (t
           (let* ((shift (clz 32 data))
                  (index (bit-field (wrap 32 (ash data shift)) 22 9)))
             (if (= rsq 0)
                 (logxor (ash (ash (logior #x10000 (aref *rsp-rcp-rom* index)) 14) (- (- 31 shift))) mask)
                 (logxor (ash (ash (logior #x10000 (aref *rsp-rsq-rom* (logior (logand index #x1FE)
                                                                              (logand shift 1))))
                                   14)
                              (- (ash (- 31 shift) -1)))
                         mask)))))))

;; the single-lane instructions (SINGLE-LANE): the source is "vu->vr[vt][e &
;; 7]", the destination lane "de = vs & 7"; "memcpy(vu->acc_lo, vte,
;; ...)": every lane's low slice is vt through e; "vu->vr[vd][de] = out"
(defmacro rsp-single-lane (&body out)
  `(let* ((vte (rsp-vte (reg rspvr vt) e))
          (src (vlane vt (wrap 3 e)))
          (de (wrap 3 vs))
          (out (progn ,@out)))
     (declare (ignorable src))
     (dotimes (n 8) (set-acc-lo n (lane-be 16 vte n)))
     (case de
       ,@(loop for k below 8
               collect `(,k (set-reg rspvr vd (set-lane-be 16 (reg rspvr vd) ,k out)))))))

;; VRCP, VRSQ: "r = vu_rcp((i16)src); out = (u16)r; div_out = r >> 16; dph = false"
(defmacro rsp-vrecip-single (rsq)
  `(rsp-single-lane
     (let ((r (rsp-recip (sext 16 src) ,rsq)))
       (set-reg rspdivout (bit-field (wrap 32 r) 16 16))
       (set-reg rspdph 0)
       (wrap 16 r))))

;; VRCPL, VRSQL: "in = dph ? (i32)(((u32)div_in << 16) | src) : (i32)(i16)src"
(defmacro rsp-vrecip-low (rsq)
  `(rsp-single-lane
     (let ((r (rsp-recip (if (= (reg rspdph) 1)
                             (sext 32 (logior (ash (reg rspdivin) 16) src))
                             (sext 16 src))
                         ,rsq)))
       (set-reg rspdivout (bit-field (wrap 32 r) 16 16))
       (set-reg rspdph 0)
       (wrap 16 r))))

;; VRCPH, VRSQH: "div_in = src; out = div_out; dph = true"
(defmacro rsp-vrecip-high ()
  `(rsp-single-lane
     (let ((o (reg rspdivout)))
       (set-reg rspdivin src)
       (set-reg rspdph 1)
       o)))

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

(defmacro rsp-lane-be-case (v idx)
  (let ((gv (gensym "V")) (gi (gensym "IDX")))
    `(let ((,gv ,v) (,gi ,idx))
       (case ,gi
         ,@(loop for k below 7 collect `(,k (lane-be 16 ,gv ,k)))
         (t (lane-be 16 ,gv 7))))))

;; VMOV: "out = vte[de]"
(defmips vmov (:only :rsp) (:asm "vmov" vd vs vt e) (:doc "Vector Element Move")
  (rsp-single-lane (rsp-lane-be-case vte de)))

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

;; LBV LSV LLV LDV: "for (b = e; b < e + size && b < 16; b++) vr_set_byte(vt, b, dmem_r8(addr++))"
(defmacro rsp-load-bytes (size)
  `(let ((a (rsp-vaddr ,size)))
     ,@(loop for i below size
             collect `(let ((b (+ e ,i)))
                        (when (< b 16)
                          (set-vbyte vt b (dmem8 (+ a ,i))))))))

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
  (let ((a (rsp-vaddr 16)))
    (loop for b from e below (min 16 (- (+ 16 e) (wrap 4 a)))
          do (set-vbyte vt b (dmem8 (+ a (- b e)))))))

;; LRV: "the part before the boundary": "start = 16 - ((addr & 15) - e);
;; addr &= ~15; for (b = start; b < 16; b++) vr_set_byte(vt, b, dmem_r8(addr++))"
(defmips lrv (:only :rsp) (:asm "lrv" vt e (simm offset) rs) (:doc "Load Quad Right into Vector (before the 16-byte boundary)")
  (let* ((a (rsp-vaddr 16)) (start (- (+ 16 e) (wrap 4 a))) (base (logandc2 a 15)))
    (loop for b from start below 16
          do (set-vbyte vt b (dmem8 (+ base (- b start)))))))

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

(defmacro rsp-lfv-copy (vt e tmp)
  (let ((gvt (gensym "VT")) (ge (gensym "E")) (gt (gensym "TMP")) (gb (gensym "B")))
    `(let ((,gvt ,vt) (,ge ,e) (,gt ,tmp))
       ,@(loop for i below 8
               collect `(let ((,gb (+ ,ge ,i)))
                          (when (< ,gb 16)
                            (set-vbyte ,gvt ,gb (lane-be 8 ,gt ,gb))))))))

;; LFV: "every fourth byte << 7": "tmp[n] = dmem_r8(addr + ((index + n *
;; 4) & 15)) << 7; tmp[n + 4] = dmem_r8(addr + ((index + n * 4 + 8) & 15))
;; << 7" for n < 4; then bytes e .. min(e + 8, 16) - 1 of vt from tmp's
(defmips lfv (:only :rsp) (:asm "lfv" vt e (simm offset) rs) (:doc "Load Fourth Bytes into Vector (every fourth byte << 7)")
  (let* ((a (rsp-vaddr 16)) (index (- (wrap 3 a) e)) (base (logandc2 a 7))
         (tmp (vlanes-be 16 (n) (ash (dmem8 (+ base (wrap 4 (+ index (* (logand n 3) 4) (* (ash n -2) 8))))) 7))))
    (rsp-lfv-copy vt e tmp)))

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
    (loop for b from e below (+ e (- 16 (wrap 4 a)))
          do (set-dmem8 (+ a (- b e)) (vbyte vt b)))))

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
     ,@(loop for i below 8
             collect `(let ((b (+ e ,i)))
                        (set-dmem8 (+ a ,i)
                                   (if ,(if spv '(< (wrap 4 b) 8) '(>= (wrap 4 b) 8))
                                       (vbyte vt (ash (wrap 3 b) 1))
                                       (bit-field (vlane vt b) 7 8)))))))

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
