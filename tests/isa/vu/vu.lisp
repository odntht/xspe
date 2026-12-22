;;;; vu.lisp - tests of the vector units' micro mode and of the VIF.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Self-checking (an error is a failure): the decoders against the
;;;; positions of PCSX2's micro tables ([PCSX2] pcsx2/VUops.cpp:
;;;; _UPPER_OPCODE, _UPPER_FD_xx, _LOWER_OPCODE, LowerOP, LowerOP_T3_xx);
;;;; a micro program (FMAC with broadcast, flags, integer ops, load/store,
;;;; a branch and its delay slot, the E bit's delay slot, the I bit, the
;;;; pair's read-before-write, the lane field fsf) on values worked by hand from [VUUM]; the
;;;; latencies: flags 4 cycles late, Q 7 and WAITQ, P 11 to 54 and WAITP, a branch's old VI, and
;;;; the stalls (a read of an FMAC's lanes, FDIV after FDIV); VIF
;;;; codes: STCYCL, STMASK, STROW, STCOL, MPG, UNPACK in several formats
;;;; (signed, unsigned, V4-5, masked, skipping and filling writes, MODE
;;;; 1 and 2), MSCAL running the program.

(in-package :isa.vu)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun up-name (w) (let ((i (vu-decode-upper w))) (and (>= i 0) (insn-name (nth i (core::isa-insn-list 'vu-upper))))))
(defun lo-name (w) (let ((i (vu-decode-lower w))) (and (>= i 0) (insn-name (nth i (core::isa-insn-list 'vu-lower))))))

;;; ---- decoding -------------------------------------------------------------------------------

;; upper: op in bits 5-0; ops 60-63 take bits 10-6 too
(defun up (op &optional (fd 0)) (logior (ash fd 6) op))
(dolist (c '((#x00 0 addbc) (#x07 0 subbc) (#x0A 0 maddbc) (#x0F 0 msubbc) (#x12 0 maxbc) (#x15 0 minibc)
             (#x19 0 mulbc) (#x1C 0 mulq) (#x1D 0 maxi) (#x1E 0 muli) (#x1F 0 minii) (#x20 0 addq) (#x21 0 maddq)
             (#x22 0 addi) (#x23 0 maddi) (#x24 0 subq) (#x25 0 msubq) (#x26 0 subi) (#x27 0 msubi)
             (#x28 0 add) (#x29 0 madd) (#x2A 0 mul) (#x2B 0 max) (#x2C 0 sub) (#x2D 0 msub) (#x2E 0 opmsub)
             (#x2F 0 mini) (#x3C 0 addabc) (#x3D 1 subabc) (#x3E 2 maddabc) (#x3F 3 msubabc) (#x3C 4 itof)
             (#x3F 5 ftoi) (#x3D 6 mulabc) (#x3C 7 mulaq) (#x3D 7 abs) (#x3E 7 mulai) (#x3F 7 clip)
             (#x3C 8 addaq) (#x3D 8 maddaq) (#x3E 8 addai) (#x3F 8 maddai) (#x3C 9 subaq) (#x3D 9 msubaq)
             (#x3E 9 subai) (#x3F 9 msubai) (#x3C 10 adda) (#x3D 10 madda) (#x3E 10 mula) (#x3C 11 suba)
             (#x3D 11 msuba) (#x3E 11 opmula) (#x3F 11 nop)))
  (check (format nil "upper ~(~A~)" (third c)) (symbol-name (up-name (up (first c) (second c)))) (symbol-name (third c))))
(check "upper op 48 illegal" (vu-decode-upper (up #x30)) -1)
(check "upper special 10/3 illegal" (vu-decode-upper (up #x3F 10)) -1)

;; lower: opcode in bits 31-25; #x40 then bits 5-0; bits 5-0 #x3C-#x3F then bits 10-6
(defun lo (op) (ash op 25))
(defun lo40 (fn &optional (sub 0)) (logior (ash #x40 25) (ash sub 6) fn))
(dolist (c `((,(lo 0) lq) (,(lo 1) sq) (,(lo 4) ilw) (,(lo 5) isw) (,(lo 8) iaddiu) (,(lo 9) isubiu)
             (,(lo #x10) fceq) (,(lo #x11) fcset) (,(lo #x12) fcand) (,(lo #x13) fcor) (,(lo #x14) fseq)
             (,(lo #x15) fsset) (,(lo #x16) fsand) (,(lo #x17) fsor) (,(lo #x18) fmeq) (,(lo #x1A) fmand)
             (,(lo #x1B) fmor) (,(lo #x1C) fcget) (,(lo #x20) b) (,(lo #x21) bal) (,(lo #x24) jr) (,(lo #x25) jalr)
             (,(lo #x28) ibeq) (,(lo #x29) ibne) (,(lo #x2C) ibltz) (,(lo #x2D) ibgtz) (,(lo #x2E) iblez)
             (,(lo #x2F) ibgez) (,(lo40 #x30) iadd) (,(lo40 #x31) isub) (,(lo40 #x32) iaddi) (,(lo40 #x34) iand)
             (,(lo40 #x35) ior) (,(lo40 #x3C 12) move) (,(lo40 #x3D 12) mr32) (,(lo40 #x3C 13) lqi)
             (,(lo40 #x3D 13) sqi) (,(lo40 #x3E 13) lqd) (,(lo40 #x3F 13) sqd) (,(lo40 #x3C 14) div)
             (,(lo40 #x3D 14) sqrt) (,(lo40 #x3E 14) rsqrt) (,(lo40 #x3F 14) waitq) (,(lo40 #x3C 15) mtir)
             (,(lo40 #x3D 15) mfir) (,(lo40 #x3E 15) ilwr) (,(lo40 #x3F 15) iswr) (,(lo40 #x3C 16) rnext)
             (,(lo40 #x3D 16) rget) (,(lo40 #x3E 16) rinit) (,(lo40 #x3F 16) rxor) (,(lo40 #x3C 25) mfp)
             (,(lo40 #x3C 26) xtop) (,(lo40 #x3D 26) xitop) (,(lo40 #x3C 27) xgkick) (,(lo40 #x3C 28) esadd)
             (,(lo40 #x3D 28) ersadd) (,(lo40 #x3E 28) eleng) (,(lo40 #x3F 28) erleng) (,(lo40 #x3C 29) eatanxy)
             (,(lo40 #x3D 29) eatanxz) (,(lo40 #x3E 29) esum) (,(lo40 #x3C 30) esqrt) (,(lo40 #x3D 30) ersqrt)
             (,(lo40 #x3E 30) ercpr) (,(lo40 #x3F 30) waitp) (,(lo40 #x3C 31) esin) (,(lo40 #x3D 31) eatan)
             (,(lo40 #x3E 31) eexp)))
  (check (format nil "lower ~(~A~)" (second c)) (symbol-name (lo-name (first c))) (symbol-name (second c))))
(check "lower op 2 illegal" (vu-decode-lower (lo 2)) -1)
(check "lower T3 17 illegal" (vu-decode-lower (lo40 #x3C 17)) -1)

;;; ---- a micro program ------------------------------------------------------------------------

(defconstant +micro+ #x11000000)
(defconstant +data+ #x11004000)
(defvar *u* (make-vu :id 0 :micro-base +micro+ :micro-mask #xFFF :data-base +data+ :data-mask #xFFF))

(defun f (x) (f32-bits (float x 1.0)))
;; vf r is a 128-bit vector, lane l (x y z w) at bit 32 l
(defun bits (u r l) (ldb (byte 32 (* 32 l)) (aref (vu-vf u) r)))
(defun set-bits (u r x y z w) (setf (aref (vu-vf u) r) (logior x (ash y 32) (ash z 64) (ash w 96))))
(defun fv (u r l) (bits-f32 (bits u r l)))
(defun set-v (u r x y z w) (set-bits u r (f x) (f y) (f z) (f w)))
(defun dword (q l) (bswap 32 (mem-read 32 (+ +data+ (* 16 q) (* 4 l)))))

;; upper word: flags I E (31 30), dest, ft, fs, fd, op; lower words by field
(defun uw (&key (i 0) (e 0) (dest 15) (ft 0) (fs 0) (fd 0) (op #x2FF))
  (logior (ash i 31) (ash e 30) (ash dest 21) (ash ft 16) (ash fs 11) (ash fd 6) op))
(defun lw-iaddiu (it is imm) (logior (lo 8) (ash (ldb (byte 4 11) imm) 21) (ash it 16) (ash is 11) (ldb (byte 11 0) imm)))
(defun lw-iaddi (it is imm) (logior (lo40 #x32) (ash it 16) (ash is 11) (ash (ldb (byte 5 0) imm) 6)))
(defun lw-sq (dest fs it imm) (logior (lo 1) (ash dest 21) (ash it 16) (ash fs 11) (ldb (byte 11 0) imm)))
(defun lw-lq (dest ft is imm) (logior (lo 0) (ash dest 21) (ash ft 16) (ash is 11) (ldb (byte 11 0) imm)))
(defun lw-ibne (it is imm) (logior (lo #x29) (ash it 16) (ash is 11) (ldb (byte 11 0) imm)))
(defun lw-move (dest ft fs) (logior (lo40 #x3C 12) (ash dest 21) (ash ft 16) (ash fs 11)))
(defun lw-div (fs fsf ft ftf) (logior (lo40 #x3C 14) (ash ftf 23) (ash fsf 21) (ash ft 16) (ash fs 11)))
(defconstant +lnop+ #x8000033C)        ; move vf0, vf0

(defun put-program (pairs)
  (loop for (lower upper) in pairs for a from +micro+ by 8 do
    (mem-write 32 a (bswap 32 lower)) (mem-write 32 (+ a 4) (bswap 32 upper))))

(set-v *u* 1 1 2 3 4)
(set-v *u* 2 0.5 0.5 0.5 2)
(put-program
 (list
  ;; 0: vf3 = vf1 + vf2.w (bc w)                     (vi1 = 3, the loop counter, set before)
  (list +lnop+ (uw :ft 2 :fs 1 :fd 3 :op #x03))
  ;; 1: vf4 = vf4 + vf3 (accumulate)                 vi1 = vi1 - 1
  (list (lw-iaddi 1 1 -1) (uw :ft 3 :fs 4 :fd 4 :op #x28))
  ;; 2: nop                                           loop to 1 while vi1 /= 0, vi1 read as before the
  ;;                                                  IADDI (the latencies): one pass more than its count
  (list (lw-ibne 1 0 -2) (uw))
  ;; 3: (the branch's delay slot) nop                 vi2 += 1 (counts the slot's runs)
  (list (lw-iaddi 2 2 1) (uw))
  ;; 4: vf5 = vf5 + vf5, the lower reads the old vf5  vf6 = vf5
  (list (lw-move 15 6 5) (uw :ft 5 :fs 5 :fd 5 :op #x28))
  ;; 5: vf7.x = vf1.x * I (I is 5.0 still: the pair's upper reads I before the I bit's
  ;;    value lands, as PCSX2's interpreter orders them), then I = 10.0
  (list (f 10) (uw :i 1 :dest 8 :fs 1 :fd 7 :op #x1E))
  ;; 6: Q = vf1.w / vf2.x; store vf4 at quadword 2; E: the next pair is the last
  (list (lw-sq 15 4 0 2) (uw :e 1))
  ;; 7: the E bit's delay slot: Q = 4 / 0.5          vf8 = vf1 * Q in the next program
  (list (lw-div 1 3 2 0) (uw))
  ;; 8: not run
  (list (lw-iaddiu 3 0 99) (uw))))
(set-v *u* 5 1.5 0 0 0)
(setf (vu-i *u*) (f 5) (aref (vu-vi *u*) 1) 3)
(vu-run *u* 0)
(check "vf3 = vf1 + vf2.w" (list (fv *u* 3 0) (fv *u* 3 1) (fv *u* 3 2) (fv *u* 3 3)) (list 3.0 4.0 5.0 6.0))
(check "loop: vf4 = 4 vf3" (list (fv *u* 4 0) (fv *u* 4 3)) (list 12.0 24.0))
(check "loop counter, delay slots" (list (aref (vu-vi *u*) 1) (aref (vu-vi *u*) 2)) (list #xFFFF 4))
(check "pair: lower reads the old vf5" (list (fv *u* 5 0) (fv *u* 6 0)) (list 3.0 1.5))
(check "I and MULi.x" (list (bits-f32 (vu-i *u*)) (fv *u* 7 0) (fv *u* 7 1)) (list 10.0 5.0 0.0))
(check "sq" (list (bits-f32 (dword 2 0)) (bits-f32 (dword 2 3))) (list 12.0 24.0))
(check "E delay slot ran: Q" (bits-f32 (vu-q *u*)) 8.0)
(check "after E: not run" (aref (vu-vi *u*) 3) 0)
(check "MAC flags of the last FMAC (MULi.x: x positive, nonzero)" (vu-mac *u*) 0)
(check "steps" (vu-steps *u*) 17)

;; flags: SUB giving zero and negative lanes: MAC Z x, S y; status Z S and sticky
(set-v *u* 10 1 1 0 0)
(set-v *u* 11 1 2 0 0)
(put-program (list (list +lnop+ (uw :e 1 :dest 12 :ft 11 :fs 10 :fd 12 :op #x2C)) (list +lnop+ (uw))))
(setf (vu-status *u*) 0)
(vu-run *u* 0)
(check "MAC Z.x S.y" (vu-mac *u*) #x0048)
(check "status Z S sticky" (vu-status *u*) #xC3)

;; the adder (src/isa/mips/eefloat.lisp, EE-ALIGN): the smaller operand
;; aligned with one guard bit. ADDi's x is the result PCSX2 names [PCSX2]
;; (pcsx2/VUops.cpp, vuADD_TriAceHack); the others are worked by hand with
;; exact fractions (the exact sums truncated: 42546665; 3F3FFFFF C117FFFF;
;; 3F3FFFFF). SQRT of -0 is +0 (PCSX2's _vuSQRT), DIV truncates.
(defun lw-sqrt (ft ftf) (logior (lo40 #x3D 14) (ash ftf 23) (ash ft 16)))
(set-bits *u* 20 #xB3E2A619 0 0 0)
(set-bits *u* 23 #x3F800000 #xC1200000 0 0)
(set-bits *u* 24 #x3E800001 #xBF000007 0 0)
(set-bits *u* 25 #xBE800001 0 0 0)
(set-bits *u* 26 #x80000000 #x40400000 0 0)
(setf (vu-i *u*) #x42546666 (vu-acc *u*) (dpb #x3F800000 (byte 32 0) (vu-acc *u*)) (vu-q *u*) #x12345678 (vu-status *u*) 0)
(put-program
 (list
  ;; 0: vf22.x = vf20.x + I                           Q = sqrt(vf26.x), -0
  (list (lw-sqrt 26 0) (uw :dest 8 :fs 20 :fd 22 :op #x22))
  ;; 1: vf27.xy = vf23 - vf24
  (list +lnop+ (uw :dest 12 :ft 24 :fs 23 :fd 27 :op #x2C))
  ;; 2: vf28.x = ACC.x + vf25.x * vf0.w; E
  (list +lnop+ (uw :e 1 :dest 8 :ft 0 :fs 25 :fd 28 :op #x0B))
  (list +lnop+ (uw))))
(vu-run *u* 0)
(check "ADDi by the adder" (bits *u* 22 0) #x42546666)
(check "SUB by the adder" (list (bits *u* 27 0) (bits *u* 27 1)) '(#x3F400000 #xC1180000))
(check "MADDw: the sum by the adder" (bits *u* 28 0) #x3F400000)
(check "SQRT -0 = +0, no I" (list (vu-q *u*) (logand (vu-status *u*) #x30)) '(0 0))
(put-program (list (list (lw-div 0 3 26 1) (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "DIV 1 / 3 truncated" (vu-q *u*) #x3EAAAAAA)
;; the lane field fsf is bits 22-21 ([PCSX2] VUops.cpp's _Fsf_), as DIV's: MTIR, RINIT, RXOR and the
;; EFU's one-lane ops read fs.fsf; bits 23-22 would give the lanes y, y, x and y here
(defun lw-fsf (fn sub fs fsf &optional (it 0)) (logior (lo40 fn sub) (ash fsf 21) (ash it 16) (ash fs 11)))
(set-bits *u* 30 #x11110001 #x22220002 #x33330003 #x44440004)
(set-v *u* 31 1 4 9 16)
(put-program (list (list (lw-fsf #x3C 15 30 3 4) (uw))        ; MTIR vi4 = vf30.w
                   (list (lw-fsf #x3E 16 30 2) (uw))          ; RINIT R = vf30.z
                   (list (lw-fsf #x3C 30 31 2) (uw :e 1))     ; ESQRT P = sqrt vf31.z
                   (list +lnop+ (uw))))
(vu-run *u* 0)
(check "MTIR reads fs.fsf (w)" (aref (vu-vi *u*) 4) 4)
(check "RINIT reads fs.fsf (z)" (vu-r *u*) #x3FB30003)
(check "ESQRT reads fs.fsf (z)" (bits-f32 (vu-preg *u*)) 3.0)
(put-program (list (list (lw-fsf #x3F 16 30 1) (uw :e 1)) (list +lnop+ (uw))))   ; RXOR R ^= vf30.y
(vu-run *u* 0)
(check "RXOR reads fs.fsf (y)" (vu-r *u*) #x3F910001)
;; the decode cache (micro.lisp): a pair written again between runs runs as its new words. The lower
;; word alone (IADDIU 1, then 2), then the upper alone (an I bit: the lower word is I, vi5 kept)
(put-program (list (list (lw-iaddiu 5 0 1) (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "decode cache: the first program" (aref (vu-vi *u*) 5) 1)
(let ((m (vu-dc-misses *u*)))
  (vu-run *u* 0)
  (check "decode cache: the same words again, no decode" (- (vu-dc-misses *u*) m) 0))
(mem-write 32 +micro+ (bswap 32 (lw-iaddiu 5 0 2)))
(vu-run *u* 0)
(check "decode cache: the lower word written again" (aref (vu-vi *u*) 5) 2)
(mem-write 32 (+ +micro+ 4) (bswap 32 (uw :i 1 :e 1)))
(vu-run *u* 0)
(check "decode cache: the upper word written again (I bit)" (list (aref (vu-vi *u*) 5) (vu-i *u*)) (list 2 (lw-iaddiu 5 0 2)))

;;; ---- the latencies (micro.lisp's header) ------------------------------------------------------

(defun lw-fmand (it is) (logior (lo #x1A) (ash it 16) (ash is 11)))
(defun lw-fsand (it imm) (logior (lo #x16) (ash (ldb (byte 1 11) imm) 21) (ash it 16) (ldb (byte 11 0) imm)))
(defun lw-fcget (it) (logior (lo #x1C) (ash it 16)))
(defun lw-ibeq (it is imm) (logior (lo #x28) (ash it 16) (ash is 11) (ldb (byte 11 0) imm)))
(defconstant +lwaitq+ (logior (ash #x40 25) (ash 14 6) #x3F))
(defun uw-mulq (fd fs) (uw :fs fs :fd fd :op #x1C))
(defun vis (&rest rs) (mapcar (lambda (r) (aref (vu-vi *u*) r)) rs))

;; MAC: a SUB sets Z.x S.y (#x48); FMAND in its pair and the 3 after reads the MAC from before (2), the
;; 4th its own, as a game's culling reads its cross product's sign 4 pairs on
(set-v *u* 10 1 1 0 0)
(set-v *u* 11 1 2 0 0)
(setf (aref (vu-vi *u*) 3) #xFFFF (vu-mac *u*) 2)
(put-program (list (list (lw-fmand 1 3) (uw :dest 12 :ft 11 :fs 10 :fd 12 :op #x2C)) (list (lw-fmand 2 3) (uw))
                   (list +lnop+ (uw)) (list (lw-fmand 4 3) (uw)) (list (lw-fmand 5 3) (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "MAC 4 pairs late: FMAND in the SUB's pair, 1 and 3 after it, 4 after" (vis 1 2 4 5) '(2 2 2 #x48))
;; status: the same SUB's Z S and their sticky copies (#xC3), FSAND 3 then 4 pairs after it
(setf (vu-status *u*) 0)
(put-program (list (list +lnop+ (uw :dest 12 :ft 11 :fs 10 :fd 12 :op #x2C)) (list +lnop+ (uw)) (list +lnop+ (uw))
                   (list (lw-fsand 6 #xFFF) (uw)) (list (lw-fsand 7 #xFFF) (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "status 4 pairs late: FSAND 3, then 4 pairs after" (vis 6 7) '(0 #xC3))
;; clip: CLIP of (2, -2, 0.5) against w 1 is +x, -y (9); FCGET 3 then 4 pairs after it
(set-v *u* 20 2 -2 0.5 1)
(setf (vu-clip *u*) 0)
(put-program (list (list +lnop+ (uw :dest 14 :ft 20 :fs 20 :fd 7 :op #x3F)) (list +lnop+ (uw)) (list +lnop+ (uw))
                   (list (lw-fcget 8) (uw)) (list (lw-fcget 9) (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "clip 4 pairs late: FCGET 3, then 4 pairs after" (vis 8 9) '(0 9))
;; Q: DIV 4 / 0.5 reaches Q 7 pairs on: MULQ 1 and 6 pairs after it take the old Q (2), 7 after the new
;; (8); DIV 1 / 2 then WAITQ: the next MULQ takes 0.5
(set-v *u* 1 1 2 3 4)
(set-v *u* 2 0.5 0.5 0.5 2)
(setf (vu-q *u*) (f 2))
(put-program (list (list (lw-div 1 3 2 0) (uw)) (list +lnop+ (uw-mulq 13 1)) (list +lnop+ (uw)) (list +lnop+ (uw))
                   (list +lnop+ (uw)) (list +lnop+ (uw)) (list +lnop+ (uw-mulq 14 1)) (list +lnop+ (uw-mulq 15 1))
                   (list (lw-div 1 0 2 3) (uw)) (list +lwaitq+ (uw)) (list +lnop+ (uw-mulq 16 1))
                   (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "Q 7 pairs late: MULQ 1, 6 and 7 pairs after a DIV, and after WAITQ"
       (list (fv *u* 13 0) (fv *u* 14 0) (fv *u* 15 0) (fv *u* 16 0)) '(2.0 2.0 8.0 0.5))
;; P: ESQRT's result lands 12 cycles after its issue, and the EFU takes the next op a cycle before that. ESQRT 4
;; at cycle 0 and ESQRT 9 at 11, no WAITP: MFP at cycles 5 and 10 reads the P from before (7), at 12 and 22 the
;; first's 2, at 23, the cycle the second's lands, its 3
(defun lw-mfp (ft) (logior (lo40 #x3C 25) (ash 8 21) (ash ft 16)))
(defconstant +lwaitp+ (lo40 #x3F 30))
(defun lw-esqrt (fs fsf) (lw-fsf #x3C 30 fs fsf))
(defun at-cycles (&rest ops)
  "a program of the lowers OPS ((cycle word) ...) at their cycles, NOPs between, and its end"
  (append (loop for c from 0 to (reduce #'max (mapcar #'first ops))
                collect (list (or (second (assoc c ops)) +lnop+) (uw)))
          (list (list +lnop+ (uw :e 1)) (list +lnop+ (uw)))))
(set-v *u* 31 4 9 16 1)
(setf (vu-preg *u*) (f 7))
(put-program (at-cycles (list 0 (lw-esqrt 31 0)) (list 5 (lw-mfp 20)) (list 10 (lw-mfp 21)) (list 11 (lw-esqrt 31 1))
                        (list 12 (lw-mfp 22)) (list 22 (lw-mfp 23)) (list 23 (lw-mfp 24))))
(vu-run *u* 0)
(check "P 12 cycles late, two ESQRTs under way: MFP reads the one before"
       (loop for r from 20 to 24 collect (fv *u* r 0)) '(7.0 7.0 2.0 2.0 3.0))
;; a branch after IADDIU vi1 = 5 reads vi1 as before (0): taken, the pair after its slot not run
(setf (aref (vu-vi *u*) 1) 0 (aref (vu-vi *u*) 2) 0)
(put-program (list (list (lw-iaddiu 1 0 5) (uw)) (list (lw-ibeq 1 0 2) (uw)) (list +lnop+ (uw))
                   (list (lw-iaddiu 2 0 1) (uw)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "branch the pair after IADDIU: the old VI" (vis 1 2) '(5 0))
;; a pair between: the new value (vi1 = 0 from 5: taken)
(setf (aref (vu-vi *u*) 1) 5 (aref (vu-vi *u*) 2) 0)
(put-program (list (list (lw-iaddiu 1 0 0) (uw)) (list +lnop+ (uw)) (list (lw-ibeq 1 0 2) (uw)) (list +lnop+ (uw))
                   (list (lw-iaddiu 2 0 1) (uw)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "branch two pairs after: the new VI" (vis 1 2) '(0 0))
;; a chain of writes: the value from before it (0, taken)
(setf (aref (vu-vi *u*) 1) 0 (aref (vu-vi *u*) 2) 0)
(put-program (list (list (lw-iaddiu 1 0 5) (uw)) (list (lw-iaddiu 1 0 7) (uw)) (list (lw-ibeq 1 0 2) (uw))
                   (list +lnop+ (uw)) (list (lw-iaddiu 2 0 1) (uw)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "branch after a chain of IADDIU: the VI from before the chain" (vis 1 2) '(7 0))
;; a flag read's VI is read new: FMAND vi1 = 0 (from 5), the branch after it taken
(setf (aref (vu-vi *u*) 1) 5 (aref (vu-vi *u*) 2) 0 (aref (vu-vi *u*) 3) #xFFFF (vu-mac *u*) 0)
(put-program (list (list (lw-fmand 1 3) (uw)) (list (lw-ibeq 1 0 2) (uw)) (list +lnop+ (uw))
                   (list (lw-iaddiu 2 0 1) (uw)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "branch the pair after FMAND: the new VI" (vis 1 2) '(0 0))

;; ---- the stalls (micro.lisp's pipeline), counted in cycles
(defun run-stalls (pairs)
  "the cycles PAIRS waited, run as a program"
  (let ((s0 (vu-stalls *u*))) (put-program pairs) (vu-run *u* 0) (- (vu-stalls *u*) s0)))
(defconstant +usub12+ (uw :dest 12 :ft 11 :fs 10 :fd 12 :op #x2C))     ; vf12.xy = vf10 - vf11: MAC #x48
(defun uw-add13 (dest) (uw :dest dest :ft 12 :fs 12 :fd 13 :op #x28))   ; vf13 = vf12 + vf12
(defun nops (n) (loop repeat n collect (list +lnop+ (uw))))
;; the SUB's vf12.xy read 1, 2, 3 and 4 pairs after it: the reader waits 3, 2, 1 and 0 cycles, and the
;; FMAND in its pair reads the SUB's MAC (cycle 4), not the 2 from before
(check "an FMAC result read 1, 2, 3, 4 pairs on: the cycles waited, the MAC then"
       (loop for k from 1 to 4
             collect (progn (setf (vu-mac *u*) 2 (aref (vu-vi *u*) 1) 0)
                            (list (run-stalls (append (list (list +lnop+ +usub12+)) (nops (- k 1))
                                                      (list (list (lw-fmand 1 3) (uw-add13 12))
                                                            (list +lnop+ (uw :e 1)) (list +lnop+ (uw)))))
                                  (aref (vu-vi *u*) 1))))
       '((3 #x48) (2 #x48) (1 #x48) (0 #x48)))
(setf (vu-mac *u*) 2)
(check "a read of other lanes (vf12.w) does not wait: the MAC from before"
       (list (run-stalls (list (list +lnop+ +usub12+) (list (lw-fmand 1 3) (uw-add13 1)) (list +lnop+ (uw :e 1))
                               (list +lnop+ (uw))))
             (vis 1))
       '(0 (2)))
;; the lower's reads and writes: SQ of the SUB's vf12 waits 3; an ADD of LQ's vf12 the pair after it 3
(check "SQ of an FMAC result, an upper read of LQ's: the cycles waited"
       (list (run-stalls (list (list +lnop+ +usub12+) (list (lw-sq 12 12 0 5) (uw :e 1)) (list +lnop+ (uw))))
             (run-stalls (list (list (lw-lq 15 12 0 5) (uw)) (list +lnop+ (uw-add13 15)) (list +lnop+ (uw :e 1))
                               (list +lnop+ (uw)))))
       '(3 3))
;; status after a stall: the SUB at cycle 0 (Z S, sticky: #xC3), the ADD of its vf12.y at cycle 4 (-2: S,
;; #xC2); FSAND 1, 3 and 4 pairs after the ADD (cycles 5, 7, 8) reads the SUB's, the SUB's, the ADD's
(set-v *u* 10 1 1 0 0)
(set-v *u* 11 1 2 0 0)
(setf (vu-status *u*) 0)
(put-program (list (list +lnop+ +usub12+) (list +lnop+ (uw-add13 4)) (list (lw-fsand 6 #xFFF) (uw)) (list +lnop+ (uw))
                   (list (lw-fsand 7 #xFFF) (uw)) (list (lw-fsand 8 #xFFF) (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "status after a stall, 4 cycles late" (vis 6 7 8) '(#xC3 #xC3 #xC2))
;; DIV then DIV: the second waits 6 cycles for the first, so the FMAND after it (cycle 8) reads the SUB's
;; MAC; the MULQ beside the FMAND takes the first's 8, the program's end the second's 0.5
(setf (vu-q *u*) (f 2) (vu-mac *u*) 2)
(check "DIV then DIV: the cycles waited, the MAC then, MULQ, Q at the end"
       (list (run-stalls (list (list (lw-div 1 3 2 0) +usub12+) (list (lw-div 1 0 2 3) (uw))
                               (list (lw-fmand 1 3) (uw-mulq 13 1)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
             (fv *u* 13 0) (bits-f32 (vu-q *u*)))
       '(6 8.0 0.5))
(check "FMAND in the pair after the second DIV" (vis 1) '(#x48))
;; RSQRT then WAITQ: 12 cycles
(defun lw-rsqrt (fs fsf ft ftf) (logior (lo40 #x3E 14) (ash ftf 23) (ash fsf 21) (ash ft 16) (ash fs 11)))
(check "RSQRT then WAITQ: the cycles waited"
       (run-stalls (list (list (lw-rsqrt 1 3 2 3) (uw)) (list +lwaitq+ (uw :e 1)) (list +lnop+ (uw)))) 12)
;; the EFU: an op or WAITP the pair after an ESQRT waits 10 cycles, to the cycle before its result lands, and the
;; pairs from there on read it; the program's end waits for the last one's
(setf (vu-preg *u*) (f 7))
(check "ESQRT then ESQRT, then WAITP: the cycles waited, MFP after each, P at the end"
       (list (run-stalls (list (list (lw-esqrt 31 0) (uw)) (list (lw-esqrt 31 1) (uw)) (list (lw-mfp 20) (uw :e 1))
                               (list +lnop+ (uw))))
             (fv *u* 20 0) (bits-f32 (vu-preg *u*))
             (run-stalls (list (list (lw-esqrt 31 2) (uw)) (list +lwaitp+ (uw)) (list (lw-mfp 21) (uw :e 1)) (list +lnop+ (uw))))
             (fv *u* 21 0))
       '(10 2.0 3.0 10 4.0))
;; each EFU op's cycles to P: WAITP after it waits one less, and one less for the pair itself
(check "WAITP the pair after each EFU op: the cycles waited"
       (loop for (fn sub) in '((#x3C 28) (#x3D 28) (#x3E 28) (#x3F 28) (#x3C 29) (#x3D 29) (#x3E 29) (#x3C 30) (#x3D 30)
                               (#x3E 30) (#x3C 31) (#x3D 31) (#x3E 31))
             collect (run-stalls (list (list (lw-fsf fn sub 31 0) (uw)) (list +lwaitp+ (uw :e 1)) (list +lnop+ (uw)))))
       (mapcar (lambda (c) (- c 2)) '(11 18 18 24 54 54 12 12 18 12 29 54 44)))
;; MTIR's read of fs.fsf waits for that lane only: vf12.z (the SUB writes xy) at once, vf12.y 3 cycles
(check "MTIR of an FMAC result's lane z, then y: the cycles waited"
       (loop for fsf in '(2 1)
             collect (run-stalls (list (list +lnop+ +usub12+) (list (lw-fsf #x3C 15 12 fsf 5) (uw :e 1))
                                       (list +lnop+ (uw)))))
       '(0 3))
;; DIV 4 / 0.5 with no WAITQ, a pair after it that waits 3 cycles: MULQ 2 pairs after the DIV (cycle 5)
;; takes the old Q (2), 4 pairs after it (cycle 7) the new (8), where counting pairs would wait for 7
(setf (vu-q *u*) (f 2))
(put-program (list (list (lw-div 1 3 2 0) +usub12+) (list +lnop+ (uw-add13 12)) (list +lnop+ (uw-mulq 14 1))
                   (list +lnop+ (uw)) (list +lnop+ (uw-mulq 15 1)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "Q 7 cycles late after a stall: MULQ 2, then 4 pairs after the DIV" (list (fv *u* 14 0) (fv *u* 15 0)) '(2.0 8.0))
;; a branch whose pair waits reads the VI new: IADDIU vi1 = 5 beside the SUB, the IBEQ beside the ADD that
;; waits for it: not taken
(setf (aref (vu-vi *u*) 1) 0 (aref (vu-vi *u*) 2) 0)
(put-program (list (list (lw-iaddiu 1 0 5) +usub12+)
                   (list (lw-ibeq 1 0 2) (uw-add13 12)) (list +lnop+ (uw))
                   (list (lw-iaddiu 2 0 1) (uw)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "a branch whose pair waits: the new VI" (vis 1 2) '(5 1))

;; the stalls word each pair keeps in the decode cache (micro.lisp's VU-PAIR-STALLS), and its fast path (no
;; lane written later than the cycle): each of these waits where a wrong word or a skipped read would not
(defconstant +uadd20+ (uw :dest 15 :ft 11 :fs 10 :fd 20 :op #x28))     ; vf20 = vf10 + vf11
(check "a write to another VF between: the read of the SUB's still waits"
       (run-stalls (list (list +lnop+ +usub12+) (list +lnop+ +uadd20+) (list +lnop+ (uw-add13 8))
                         (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
       2)
;; the upper's read waits 2 (to cycle 4), the lower's 3 (to 5), and the other way round: the later wins
(check "the upper and the lower read a pending VF each: the later lane"
       (list (run-stalls (list (list +lnop+ +usub12+) (list (lw-lq 15 15 0 5) (uw))
                               (list (lw-sq 15 15 0 6) (uw-add13 12)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw))))
             (run-stalls (list (list (lw-lq 15 15 0 5) (uw)) (list +lnop+ +usub12+)
                               (list (lw-sq 15 15 0 6) (uw-add13 12)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw)))))
       '(3 3))
;; DIV's ft.ftf (the lower's ft field): vf12.y waits 3, vf12.z not
(check "DIV of an FMAC result's ft lane y, then z: the cycles waited"
       (loop for ftf in '(1 2)
             collect (run-stalls (list (list +lnop+ +usub12+) (list (lw-div 1 0 12 ftf) (uw :e 1)) (list +lnop+ (uw))
                                       (list +lwaitq+ (uw)))))
       '(3 0))
;; MR32 reads the lane after each dest lane: w reads x (waits 3), z reads w (none), x reads y (3)
(defun lw-mr32 (dest ft fs) (logior (lo40 #x3D 12) (ash dest 21) (ash ft 16) (ash fs 11)))
(check "MR32 of an FMAC result, dest w, z, x: the cycles waited"
       (loop for dest in '(1 2 8)
             collect (run-stalls (list (list +lnop+ +usub12+) (list (lw-mr32 dest 16 12) (uw :e 1)) (list +lnop+ (uw)))))
       '(3 0 3))
;; a pair written again in micro memory takes its new reads: vf12.w (none), then vf12.x (3)
(check "a pair written again: its new read waits"
       (loop for dest in '(1 8)
             collect (run-stalls (list (list +lnop+ +usub12+) (list +lnop+ (uw-add13 dest)) (list +lnop+ (uw :e 1))
                                       (list +lnop+ (uw)))))
       '(0 3))
;; the pipes run out between programs: the SUB in the last pair, its vf12.x read first in the next
(check "a read of the last program's last FMAC result: no wait"
       (+ (run-stalls (list (list +lnop+ (uw :e 1)) (list +lnop+ +usub12+)))
          (run-stalls (list (list +lnop+ (uw-add13 8)) (list +lnop+ (uw :e 1)) (list +lnop+ (uw)))))
       0)

;;; ---- the VIF -------------------------------------------------------------------------------

(defvar *v* (make-vif :id 1))
(defvar *u1* (make-vu :id 1 :micro-base #x11008000 :micro-mask #x3FFF :data-base #x1100C000 :data-mask #x3FFF))
(defun vw (&rest words) (dolist (w words) (vif-word *v* *u1* w)))
(defun code (cmd &key (num 0) (imm 0)) (logior (ash cmd 24) (ash num 16) imm))
(defun q1 (q l) (bswap 32 (mem-read 32 (+ #x1100C000 (* 16 q) (* 4 l)))))
(defun qv (q) (list (q1 q 0) (q1 q 1) (q1 q 2) (q1 q 3)))

;; UNPACK V4-32: two quadwords at 0
(vw (code 1 :imm #x0404) (code #x6C :num 2 :imm 0) 1 2 3 4 5 6 7 8)
(check "unpack v4-32" (list (qv 0) (qv 1)) '((1 2 3 4) (5 6 7 8)))
;; V2-16 signed: v0 v1 v0 v1
(vw (code #x65 :num 2 :imm 10) #xFFFE0003 #x00050004)
(check "unpack v2-16 signed" (list (qv 10) (qv 11)) '((3 #xFFFFFFFE 3 #xFFFFFFFE) (4 5 4 5)))
;; S-8 unsigned (USN): one value in x y z w
(vw (code #x62 :num 4 :imm (logior 20 #x4000)) #xFF800102)
(check "unpack s-8 unsigned" (list (qv 20) (qv 23)) '((2 2 2 2) (#xFF #xFF #xFF #xFF)))
;; V4-5: 5-5-5-1 colours
(vw (code #x6F :num 2 :imm 30) (logior #x801F (ash #x03E0 16)))
(check "unpack v4-5" (list (qv 30) (qv 31)) '((#xF8 0 0 #x80) (0 #xF8 0 0)))
;; skipping writes: CL 4 WL 2 writes 2 of every 4 quadwords
(vw (code 1 :imm #x0204) (code #x6C :num 4 :imm 40) 1 1 1 1 2 2 2 2 3 3 3 3 4 4 4 4)
(check "skipping" (list (q1 40 0) (q1 41 0) (q1 42 0) (q1 44 0) (q1 45 0)) '(1 2 0 3 4))
;; filling writes with the mask: CL 1 WL 2: the second of each pair from ROW (mask 1 in cycle row 1)
(vw (code #x30) 100 101 102 103                ; STROW
    (code #x20) #x5500                         ; STMASK: cycle row 1 all ROW
    (code 1 :imm #x0201) (code #x7C :num 4 :imm 50) 7 7 7 7 8 8 8 8)
(check "filling masked" (list (qv 50) (qv 51) (qv 52) (qv 53)) '((7 7 7 7) (100 101 102 103) (8 8 8 8) (100 101 102 103)))
;; MODE 1 (offset: + ROW) and 2 (difference: ROW accumulates)
(vw (code 1 :imm #x0101) (code 5 :imm 1) (code #x6C :num 1 :imm 60) 1 1 1 1)
(check "mode offset" (qv 60) '(101 102 103 104))
(vw (code 5 :imm 2) (code #x6C :num 2 :imm 61) 1 1 1 1 1 1 1 1)
(check "mode difference" (list (qv 61) (qv 62)) '((101 102 103 104) (102 103 104 105)))
(vw (code 5 :imm 0))
;; MPG and MSCAL: a program that stores vf0 (0 0 0 1.0) at quadword 70, then ends
(vw (code #x4A :num 2 :imm 0)
    (lw-sq 15 0 0 70) (uw :e 1) +lnop+ (uw)
    (code #x14 :imm 0))
(check "mpg + mscal" (qv 70) (list 0 0 0 #x3F800000))
(check "vu1 programs" (vu-programs *u1*) 1)
;; MPG over the same pair, then MSCAL: the new program runs (the decode cache sees the new words)
(vw (code #x4A :num 2 :imm 0)
    (lw-sq 15 0 0 71) (uw :e 1) +lnop+ (uw)
    (code #x14 :imm 0))
(check "mpg again + mscal: the new program" (qv 71) (list 0 0 0 #x3F800000))
(check "vif unpacks" (vif-unpacks *v*) 8)
;; VIF1's double buffer: BASE, OFFSET, then MSCAL flips TOPS; UNPACK with FLG adds TOPS
(vw (code 3 :imm 100) (code 2 :imm 50) (code #x14 :imm 0))
(check "top, tops after mscal" (list (aref (vif-regs *v*) 14) (aref (vif-regs *v*) 12)) '(100 150))
(vw (code 1 :imm #x0101) (code #x6C :num 1 :imm (logior 5 #x8000)) 9 9 9 9)
(check "unpack flg + tops" (q1 155 0) 9)
;; a code with the interrupt bit: at its end (after its data) STAT's INT and VIS, and the VIF stalls; the words
;; after it wait until FBRST's STC, which clears them and takes the words; ERR's MII masks the bit
(defun vstat () (ldb (byte 2 10) (aref (vif-regs *v*) 0)))
(defun vbase () (aref (vif-regs *v*) 10))
(vw (logior #x80000000 (code 3 :imm 7)) (code 3 :imm 9))
(check "interrupt bit: stalled, INT and VIS, the next code held" (list (vif-stall *v*) (vstat) (vbase)) '(1 3 7))
(check "stall cancelled: the held code taken" (list (vif-cancel-stall *v* *u1*) (vif-stall *v*) (vstat) (vbase))
       '(1 0 0 9))
(vw (logior #x80000000 (code #x30)) 11 12 13 14 (code 3 :imm 15))
(check "interrupt bit with data: stalled after them" (list (vif-stall *v*) (aref (vif-regs *v*) 16)
                                                           (aref (vif-regs *v*) 19) (vbase))
       '(1 11 14 9))
(vif-cancel-stall *v* *u1*)
(vw (logior #x80000000 (code 3 :imm 17)) (logior #x80000000 (code 3 :imm 18)) (code 3 :imm 19))
(check "two interrupt codes: a stall for each" (list (vbase) (vif-cancel-stall *v* *u1*) (vbase)
                                                    (vif-cancel-stall *v* *u1*) (vbase))
       '(17 0 18 1 19))
(setf (aref (vif-regs *v*) 2) 1)
(vw (logior #x80000000 (code 3 :imm 20)) (code 3 :imm 21))
(check "ERR.MII: no stall" (list (vif-stall *v*) (vstat) (vbase)) '(0 0 21))
(setf (aref (vif-regs *v*) 2) 0)
;;; ---- the FMAC family as lane maps (micro.lisp's VU-FMAC) against the EE's functions --------------
;; Each case one upper instruction run alone on random operands (a fixed LCG; exponents at the edges:
;; zeros, the smallest, 1.0, near the top, 255, and differences about the adder's guard bit): fd's or
;; ACC's lanes and MAC against ISA.MIPS's EE-FMUL, EE-SUM, EE-DIFF (functions) and LANE-MAC, the lanes
;; dest leaves kept. MAC from the lane maps is a test of each exact double (VU-OP-FLAG), LANE-MAC one
;; of the packed result: they agree on every case.
(defvar *seed* 12345)
(defun rnd (n) (setq *seed* (logand (+ (* *seed* 1103515245) 12345) #x7FFFFFFF)) (mod (ash *seed* -8) n))
(defun rnd-single (e0)
  (let ((e (case (rnd 10) (0 0) (1 1) (2 254) (3 255) (4 127) (t (max 0 (min 255 (+ e0 (- (rnd 60) 30))))))))
    (logior (ash (rnd 2) 31) (ash e 23) (if (= (rnd 4) 0) 0 (logior (ash (rnd 2048) 12) (rnd 4096))))))
(defun ref-mac (r l) (case l (0 (lane-mac r 0)) (1 (lane-mac r 1)) (2 (lane-mac r 2)) (t (lane-mac r 3))))
(defun ref-lane (op a b c)
  (flet ((madd (neg) (let* ((p (isa.mips::ee-fmul a b))
                            (r (isa.mips::ee-sum c (wrap 32 (if neg (isa.mips::ee-fneg (wrap 32 p)) p)))))
                       (logior r (logand p #xF00000000)))))
    (ecase op (mul (isa.mips::ee-fmul a b)) (add (isa.mips::ee-sum a b)) (sub (isa.mips::ee-diff a b))
               (madd (madd nil)) (msub (madd t)))))
;; (name op fd-or-nil-for-ACC opcode-fd-field opcode src): src :ft, :bc, :i or :q
(defparameter *fmac-cases*
  '((mul mul t 0 #x2A :ft) (add add t 0 #x28 :ft) (sub sub t 0 #x2C :ft) (madd madd t 0 #x29 :ft)
    (msub msub t 0 #x2D :ft) (mulbc mul t 0 #x18 :bc) (addbc add t 0 #x00 :bc) (maddbc madd t 0 #x08 :bc)
    (msubbc msub t 0 #x0C :bc) (mulq mul t 0 #x1C :q) (muli mul t 0 #x1E :i) (subi sub t 0 #x26 :i)
    (mula mul nil 10 #x3E :ft) (madda madd nil 10 #x3D :ft) (adda add nil 10 #x3C :ft) (suba sub nil 11 #x3C :ft)
    (msuba msub nil 11 #x3D :ft) (mulabc mul nil 6 #x3C :bc) (maddabc madd nil 2 #x3C :bc) (msubabc msub nil 3 #x3C :bc)))
(let ((bad nil) (n 0))
  (dolist (c *fmac-cases*)
    (setq bad nil)
    (destructuring-bind (name op fd-p fdf opc src) c
      (dotimes (k 300)
        (let* ((e0 (+ 1 (rnd 254))) (dest (+ 1 (rnd 15))) (bc (rnd 4))
               (a (loop for l below 4 collect (rnd-single e0))) (b (loop for l below 4 collect (rnd-single e0)))
               (c0 (loop for l below 4 collect (rnd-single e0))) (old (loop for l below 4 collect (rnd-single e0)))
               (i (rnd-single e0)) (q (rnd-single e0))
               (w (logior (ash dest 21) (ash 2 16) (ash 1 11)
                          (ash (if fd-p 3 fdf) 6) (if (eq src :bc) (+ opc bc) opc)))
               (bv (loop for l below 4 collect (ecase src (:ft (nth l b)) (:bc (nth bc b)) (:i i) (:q q))))
               (want-lanes (loop for l below 4
                                 collect (if (logbitp (- 3 l) dest) (ref-lane op (nth l a) (nth l bv) (nth l c0)) nil)))
               (want-v (loop for l below 4 for r in want-lanes collect (if r (ldb (byte 32 0) r) (nth l old))))
               (want-mac (loop for l below 4 for r in want-lanes sum (if r (ref-mac r l) 0))))
          (apply #'set-bits *u* 1 a) (apply #'set-bits *u* 2 b) (apply #'set-bits *u* 3 old)
          (setf (vu-acc *u*) (if fd-p (logior (nth 0 c0) (ash (nth 1 c0) 32) (ash (nth 2 c0) 64) (ash (nth 3 c0) 96))
                                 (logior (nth 0 old) (ash (nth 1 old) 32) (ash (nth 2 old) 64) (ash (nth 3 old) 96)))
                (vu-i *u*) i (vu-q *u*) q (vu-mac *u*) 0)
          (when (member op '(madd msub))
            ;; the ACC forms read ACC and write it: their ACC is the old value's
            (unless fd-p (setq want-lanes (loop for l below 4
                                                collect (if (logbitp (- 3 l) dest) (ref-lane op (nth l a) (nth l bv) (nth l old)) nil))
                               want-v (loop for l below 4 for r in want-lanes collect (if r (ldb (byte 32 0) r) (nth l old)))
                               want-mac (loop for l below 4 for r in want-lanes sum (if r (ref-mac r l) 0)))))
          (vu-upper-run *u* (vu-decode-upper w) w)
          (let ((got-v (if fd-p (loop for l below 4 collect (bits *u* 3 l))
                           (loop for l below 4 collect (ldb (byte 32 (* 32 l)) (vu-acc *u*))))))
            (setq n (+ n 1))
            (unless (and (equal got-v want-v) (= (vu-mac *u*) want-mac))
              (unless bad (setq bad (list name dest (mapcar (lambda (x) (format nil "~8,'0X" x)) (append a bv c0))
                                          :got got-v (vu-mac *u*) :want want-v want-mac))))))))
    (check (format nil "fmac ~(~A~) lanes and MAC" (first c)) bad nil))
  (format t "fmac cases ~D~%" n))
(format t "vu steps ~D vif codes ~D~%" (vu-steps *u1*) (vif-codes *v*))
