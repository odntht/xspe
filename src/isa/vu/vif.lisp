;;;; vif.lisp - the VIF: VIF codes as an instruction set on a vector unit's memories and registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [VUUM] ch. 6 "VIF Commands"; PCSX2 [PCSX2] (pcsx2/Vif_Codes.cpp,
;;;; Vif_Unpack.cpp at v2.2.0) where it settles what the manual calls
;;;; indeterminate. A VIF code is a word: CMD in bits 24-30, the interrupt
;;;; bit 31, NUM 16-23, IMMEDIATE 0-15; some are followed by data words:
;;;;
;;;;   #x00 NOP          #x10 FLUSHE   #x20 STMASK (1 word)   #x4A MPG (NUM x 2 words)
;;;;   #x01 STCYCL       #x11 FLUSH    #x30 STROW (4)         #x50 DIRECT (IMM x 4)
;;;;   #x02 OFFSET (1)   #x13 FLUSHA   #x31 STCOL (4)         #x51 DIRECTHL
;;;;   #x03 BASE (1)     #x14 MSCAL                           #x60-#x7F UNPACK
;;;;   #x04 ITOP         #x15 MSCALF   (1): VIF1 only
;;;;   #x05 STMOD        #x17 MSCNT
;;;;   #x06 MSKPATH3 (1) #x07 MARK
;;;;
;;;; UNPACK (CMD = #x60 | m << 4 | vn << 2 | vl; IMM: ADDR 0-9, USN 14,
;;;; FLG 15 adds TOPS) writes NUM quadwords from packed vectors of vn + 1
;;;; elements of 32 >> vl bits (vn 3 vl 3: 5-5-5-1 colours), signed unless
;;;; USN: S fills x y z w with one value, V2 writes v0 v1 v0 v1, V3 is read
;;;; as V4 (its w the next element: real hardware, PCSX2's note). With
;;;; CYCLE's CL >= WL it writes WL quadwords of every CL (skipping); with
;;;; CL < WL it writes WL of which the first CL take new data (filling:
;;;; the others repeat the next vector, normally masked). MODE 1 adds ROW,
;;;; 2 accumulates into ROW, 3 sets ROW; the MASK register (m set) chooses
;;;; per element and cycle row data, ROW, COL or no write.
;;;;
;;;; A code with the interrupt bit, at its end (its data words taken):
;;;; unless ERR's MII (bit 0) masks it, STAT's INT (bit 11) and VIS (10)
;;;; are set, the machine's line is raised, and the VIF stalls before its
;;;; next code; FBRST's STC clears VSS, VFS, VIS, INT, ER0 and ER1 (STAT
;;;; bits 8-13) and the VIF goes on [VUUM] "VIF1_STAT", "VIF1_FBRST";
;;;; [PCSX2] Vif_Transfer.cpp vifTransferLoop and vifTransfer, Vif.cpp
;;;; vif1FBRST. The words that come while it is stalled wait in the VIF
;;;; (its FIFO; 64 here, the rest counted as lost) until then: the
;;;; machine's DMA stops at a stall, so at most a quadword's rest waits.
;;;;
;;;; The machine provides what a VIF reaches beyond its VU, by defining
;;;; again: VIF-DIRECT-QWORD (DIRECT's quadwords to the GIF's PATH2),
;;;; VIF-START-MICRO (MSCAL/MSCNT: run the micro program, by default to its
;;;; end at once), VIF-RAISE (a code with the interrupt bit), VIF-MSKPATH3,
;;;; VIF-FLUSHA (VIF1 waits for PATH3 too).

(in-package :isa.vu)

(defconstant +vif-stat+ 0)
(defconstant +vif-err+ 2)
(defconstant +vif-mark+ 3)
(defconstant +vif-cycle+ 4)
(defconstant +vif-mode+ 5)
(defconstant +vif-num+ 6)
(defconstant +vif-mask+ 7)
(defconstant +vif-code+ 8)
(defconstant +vif-itops+ 9)
(defconstant +vif-base+ 10)
(defconstant +vif-ofst+ 11)
(defconstant +vif-tops+ 12)
(defconstant +vif-itop+ 13)
(defconstant +vif-top+ 14)
(defconstant +vif-r0+ 16)
(defconstant +vif-c0+ 20)

(defmacro vreg (v i) `(aref (vif-regs ,v) ,i))

(defun vif-reg-index (offset)
  "the register index of OFFSET from the VIF's register base"
  (declare (type (unsigned-byte 32) offset))
  (ldb (byte 5 4) offset))

;;; ---- the machine's hooks ------------------------------------------------------------------

(declaim (notinline vif-direct-qword vif-start-micro vif-raise vif-mskpath3 vif-flusha))
(defun vif-direct-qword (v lo hi)
  "a quadword of DIRECT/DIRECTHL for the GIF (the machine's PATH2)"
  (declare (type vif v) (type (unsigned-byte 64) lo hi) (ignore v lo hi))
  nil)
(defun vif-start-micro (v u pc)
  "MSCAL/MSCALF/MSCNT: start U's micro program at PC (bytes)"
  (declare (type vif v) (type vu u) (type (unsigned-byte 32) pc) (ignore v))
  (vu-run u pc)
  nil)
(defun vif-raise (v)
  "a VIF code with the interrupt bit has run"
  (declare (type vif v) (ignore v))
  nil)
(defun vif-mskpath3 (v on)
  (declare (type vif v) (type (unsigned-byte 1) on) (ignore v on))
  nil)
(defun vif-flusha (v)
  "FLUSHA: the codes after it wait for PATH3's transfers too"
  (declare (type vif v) (ignore v))
  nil)

;;; ---- UNPACK -------------------------------------------------------------------------------

(defun vif-unpack-bits (cmd)
  "the bits of one packed vector of UNPACK CMD"
  (declare (type (unsigned-byte 32) cmd))
  (let ((vn (ldb (byte 2 2) cmd)) (vl (ldb (byte 2 0) cmd)))
    (if (= vl 3) 16 (* (+ vn 1) (ash 32 (- vl))))))

(defun vif-unpack-words (v cmd num)
  "the data words of UNPACK CMD writing NUM quadwords with the current CYCLE"
  (declare (type vif v) (type (unsigned-byte 32) cmd num))
  (let* ((cl (ldb (byte 8 0) (vreg v +vif-cycle+))) (wl (max 1 (ldb (byte 8 8) (vreg v +vif-cycle+))))
         (vectors (if (>= cl wl) num (+ (* (floor num wl) cl) (min (mod num wl) cl)))))
    (ceiling (* vectors (vif-unpack-bits cmd)) 32)))

(defun vif-data-element (v byte bits usn)
  "the element of BITS at BYTE of UNPACK's data, extended to 32 bits"
  (declare (type vif v) (type (unsigned-byte 32) byte) (type (unsigned-byte 8) bits) (type (unsigned-byte 1) usn))
  (let* ((w (aref (vif-buf v) (logand (ash byte -2) 1023)))
         (e (ldb (byte bits (* 8 (logand byte 3))) w)))
    (cond ((= bits 32) e)
          ((= usn 1) e)
          ((logbitp (- bits 1) e) (wrap 32 (- e (ash 1 bits))))
          (t e))))

(defun vif-write-element (v u addr k data cl doMask mode)
  "element K of quadword ADDR of U's data memory, from DATA, by MASK and MODE"
  (declare (type vif v) (type vu u) (type (unsigned-byte 32) addr data) (type (unsigned-byte 8) k cl mode)
           (type (unsigned-byte 1) doMask))
  (let* ((m (if (= doMask 1) (ldb (byte 2 (+ (* 8 (min cl 3)) (* 2 k))) (vreg v +vif-mask+)) 0))
         (a (+ (vu-data-base u) (logand (+ (* 16 addr) (* 4 k)) (vu-data-mask u))))
         (row (+ +vif-r0+ k)))
    (case m
      (0 (mem-write 32 a (bswap 32 (case mode
                                     (1 (wrap 32 (+ data (vreg v row))))
                                     (2 (setf (vreg v row) (wrap 32 (+ (vreg v row) data))) (vreg v row))
                                     (3 (setf (vreg v row) data) data)
                                     (t data)))))
      (1 (mem-write 32 a (bswap 32 (vreg v row))))
      (2 (mem-write 32 a (bswap 32 (vreg v (+ +vif-c0+ (min cl 3))))))
      (t nil)))
  nil)

(defun vif-unpack (v u)
  "UNPACK, its data in BUF"
  (declare (type vif v) (type vu u))
  (let* ((cmd (vif-cmd v)) (imm (ldb (byte 16 0) cmd)) (code (ldb (byte 7 24) cmd))
         (vn (ldb (byte 2 2) code)) (vl (ldb (byte 2 0) code)) (domask (ldb (byte 1 4) code))
         (usn (ldb (byte 1 14) imm))
         (num (let ((n (ldb (byte 8 16) cmd))) (if (= n 0) 256 n)))
         (cl (ldb (byte 8 0) (vreg v +vif-cycle+))) (wl (max 1 (ldb (byte 8 8) (vreg v +vif-cycle+))))
         (filling (< cl wl)) (mode (if (and (= vn 3) (= vl 3)) 0 (logand (vreg v +vif-mode+) 3)))
         (bits (if (= vl 3) 16 (ash 32 (- vl)))) (vbytes (ash (vif-unpack-bits code) -3))
         (addr (logand (+ (ldb (byte 10 0) imm) (if (and (= (vif-id v) 1) (logbitp 15 imm)) (vreg v +vif-tops+) 0))
                       #x3FF))
         (data 0) (c 0))
    (declare (type (unsigned-byte 32) addr data c))
    (setf (vif-unpacks v) (wrap 64 (+ (vif-unpacks v) 1)))
    (dotimes (i num)
      (if (and (= vn 3) (= vl 3))
          (let ((h (vif-data-element v data 16 1)))
            (vif-write-element v u addr 0 (ash (ldb (byte 5 0) h) 3) c domask 0)
            (vif-write-element v u addr 1 (ash (ldb (byte 5 5) h) 3) c domask 0)
            (vif-write-element v u addr 2 (ash (ldb (byte 5 10) h) 3) c domask 0)
            (vif-write-element v u addr 3 (ash (ldb (byte 1 15) h) 7) c domask 0))
          (let* ((eb (ash bits -3))
                 (e0 (vif-data-element v data bits usn))
                 (e1 (if (= vn 0) e0 (vif-data-element v (+ data eb) bits usn)))
                 (e2 (case vn (0 e0) (1 e0) (t (vif-data-element v (+ data (* 2 eb)) bits usn))))
                 (e3 (case vn (0 e0) (1 e1) (t (vif-data-element v (+ data (* 3 eb)) bits usn)))))
            (vif-write-element v u addr 0 e0 c domask mode)
            (vif-write-element v u addr 1 e1 c domask mode)
            (vif-write-element v u addr 2 e2 c domask mode)
            (vif-write-element v u addr 3 e3 c domask mode)))
      (setq addr (logand (+ addr 1) #x3FF) c (+ c 1))
      (if filling
          (progn
            (when (<= c cl) (setq data (+ data vbytes)))
            (when (= c wl) (setq c 0)))
          (progn
            (setq data (+ data vbytes))
            (when (>= c wl)
              (setq addr (logand (+ addr (- cl wl)) #x3FF) c 0)))))
    (setf (vreg v +vif-num+) 0))
  nil)

;;; ---- codes ---------------------------------------------------------------------------------

(defun vif-micro (v u pc)
  "MSCAL / MSCALF / MSCNT: ITOP <- ITOPS; VIF1's double buffer: TOP <- TOPS, DBF flips, TOPS
   <- BASE (+ OFST when DBF is now set); then the program"
  (declare (type vif v) (type vu u) (type (unsigned-byte 32) pc))
  (setf (vreg v +vif-itop+) (vreg v +vif-itops+))
  (when (= (vif-id v) 1)
    (setf (vreg v +vif-top+) (logand (vreg v +vif-tops+) #x3FF))
    (if (logbitp 7 (vreg v +vif-stat+))
        (setf (vreg v +vif-tops+) (vreg v +vif-base+)
              (vreg v +vif-stat+) (logand (vreg v +vif-stat+) (lognot #x80)))
        (setf (vreg v +vif-tops+) (logand (+ (vreg v +vif-base+) (vreg v +vif-ofst+)) #x3FF)
              (vreg v +vif-stat+) (logior (vreg v +vif-stat+) #x80))))
  (vif-start-micro v u pc)
  nil)

(defun vif-code (v u w)
  "a VIF code: run it, or note the data words it takes"
  (declare (type vif v) (type vu u) (type (unsigned-byte 32) w))
  (let ((code (ldb (byte 7 24) w)) (imm (ldb (byte 16 0) w)) (num (ldb (byte 8 16) w)))
    (setf (vreg v +vif-code+) w (vif-cmd v) w (vif-pos v) 0 (vif-left v) 0
          (vif-codes v) (wrap 64 (+ (vif-codes v) 1)))
    (cond
      ((= code #x00))
      ((= code #x01) (setf (vreg v +vif-cycle+) imm))
      ((= code #x02) (setf (vreg v +vif-ofst+) (logand imm #x3FF)
                           (vreg v +vif-stat+) (logand (vreg v +vif-stat+) (lognot #x80))
                           (vreg v +vif-tops+) (vreg v +vif-base+)))
      ((= code #x03) (setf (vreg v +vif-base+) (logand imm #x3FF)))
      ((= code #x04) (setf (vreg v +vif-itops+) (logand imm #x3FF)))
      ((= code #x05) (setf (vreg v +vif-mode+) (logand imm 3)))
      ((= code #x06) (vif-mskpath3 v (ldb (byte 1 15) imm)))
      ((= code #x07) (setf (vreg v +vif-mark+) imm (vreg v +vif-stat+) (logior (vreg v +vif-stat+) #x40)))
      ((or (= code #x10) (= code #x11)))
      ((= code #x13) (vif-flusha v))
      ((or (= code #x14) (= code #x15)) (vif-micro v u (* 8 imm)))
      ((= code #x17) (vif-micro v u (vu-tpc u)))
      ((= code #x20) (setf (vif-left v) 1))
      ((or (= code #x30) (= code #x31)) (setf (vif-left v) 4))
      ((= code #x4A) (setf (vif-left v) (* 2 (if (= num 0) 256 num)) (vif-addr v) (* 8 imm)))
      ((or (= code #x50) (= code #x51)) (setf (vif-left v) (* 4 (if (= imm 0) 65536 imm))))
      ((>= code #x60)
       (let ((n (if (= num 0) 256 num)))
         (setf (vreg v +vif-num+) num
               (vif-left v) (vif-unpack-words v code n))
         (when (= (vif-left v) 0)
           (vif-unpack v u))))
      (t (setf (vif-unknown v) (wrap 32 (+ (vif-unknown v) 1)))))
    (when (and (logbitp 31 w) (= (vif-left v) 0))
      (vif-interrupt v)))
  nil)

;; whether micro memory was written since a recompiler last asked (src/rec/vu.lisp, VU-REC-STATUS-ASK)
(declaim (type (unsigned-byte 8) *vu-micro-written*))
(defparameter *vu-micro-written* 1)

(defun vif-data (v u w)
  "a data word of the current code"
  (declare (type vif v) (type vu u) (type (unsigned-byte 32) w))
  (let ((code (ldb (byte 7 24) (vif-cmd v))) (pos (vif-pos v)))
    (cond
      ((= code #x20) (setf (vreg v +vif-mask+) w))
      ((= code #x30) (setf (vreg v (+ +vif-r0+ (logand pos 3))) w))
      ((= code #x31) (setf (vreg v (+ +vif-c0+ (logand pos 3))) w))
      ((= code #x4A) (mem-write 32 (+ (vu-micro-base u) (logand (vif-addr v) (vu-micro-mask u))) (bswap 32 w))
                     (setq *vu-micro-written* 1)
                     (setf (vif-addr v) (wrap 32 (+ (vif-addr v) 4))))
      ((or (= code #x50) (= code #x51))
       (setf (aref (vif-qacc v) (logand pos 3)) w)
       (when (= (logand pos 3) 3)
         (vif-direct-qword v (logior (aref (vif-qacc v) 0) (ash (aref (vif-qacc v) 1) 32))
                           (logior (aref (vif-qacc v) 2) (ash (aref (vif-qacc v) 3) 32)))))
      (t (setf (aref (vif-buf v) (logand pos 1023)) w)))
    (setf (vif-pos v) (+ pos 1) (vif-left v) (- (vif-left v) 1))
    (when (= (vif-left v) 0)
      (when (>= code #x60)
        (vif-unpack v u))
      (when (logbitp 31 (vif-cmd v))
        (vif-interrupt v))))
  nil)

(defun vif-interrupt (v)
  "a code with the interrupt bit has ended: unless ERR's MII masks it, STAT's INT and VIS, the stall, the line"
  (declare (type vif v))
  (unless (logbitp 0 (vreg v +vif-err+))
    (setf (vreg v +vif-stat+) (logior (vreg v +vif-stat+) #xC00) (vif-stall v) 1)
    (vif-raise v))
  nil)

(defun vif-take (v u w)
  (declare (type vif v) (type vu u) (type (unsigned-byte 32) w))
  (if (> (vif-left v) 0)
      (vif-data v u w)
      (vif-code v u w))
  nil)

(defun vif-word (v u w)
  "the next word of the VIF's stream: taken, or held while the VIF is stalled"
  (declare (type vif v) (type vu u) (type (unsigned-byte 32) w))
  (cond ((= (vif-stall v) 0) (vif-take v u w))
        ((< (vif-nheld v) 64) (setf (aref (vif-held v) (vif-nheld v)) w (vif-nheld v) (+ (vif-nheld v) 1)))
        (t (setf (vif-lost v) (wrap 32 (+ (vif-lost v) 1)))))
  nil)

(defun vif-cancel-stall (v u)
  "FBRST's STC: STAT's VSS, VFS, VIS, INT, ER0 and ER1 cleared; the held words taken in order, until one stalls
   the VIF again -> 1 when the VIF is no longer stalled"
  (declare (type vif v) (type vu u))
  (setf (vreg v +vif-stat+) (logand (vreg v +vif-stat+) (lognot #x3F00)) (vif-stall v) 0)
  (let ((i 0) (n (vif-nheld v)))
    (declare (type (unsigned-byte 32) i n))
    (loop while (and (< i n) (= (vif-stall v) 0)) do
      (vif-take v u (aref (vif-held v) i))
      (setq i (+ i 1)))
    ;; the words not taken move to the front
    (dotimes (k (- n i))
      (setf (aref (vif-held v) k) (aref (vif-held v) (+ k i))))
    (setf (vif-nheld v) (- n i)))
  (if (= (vif-stall v) 0) 1 0))
