;;;; bcm4318.lisp - a Broadcom BCM4318 wireless card behind an SD bus: its cores, with nobody in the air.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The chip is a Sonics backplane with four cores of 4 KiB each from 18000000h, which the SD card's IO function 1 reaches:
;;;;   10000h on   the card's own registers; 1000Ah to 1000Ch choose the 32 KiB of the backplane that are seen (bits 15-31)
;;;;   08000h on   those 32 KiB, a word or a half at once; 00000h on the same, a byte at once
;;;; ([LINUXSSB] drivers/ssb/sdio.c).
;;;;
;;;; The cores, as two consoles' own Linux logs name them ([WIILOGS]): the chip common 800h revision 0Dh, the wireless core 812h
;;;; revision 9, PCI 804h revision 0Ch, PCMCIA 80Dh revision 7, all of the vendor 4243h; the chip 4318h, revision 2, package 2.
;;;; Each core's last 256 bytes are the backplane's part of it: who it is (FF8h, FFCh) and its reset and clock (F98h, F9Ch)
;;;; ([LINUXSSB] include/linux/ssb/ssb_regs.h).
;;;;
;;;; The wireless core has a memory of its own behind two registers ([LINUXB43] b43_shm_control_word): 160h chooses a store
;;;; (bits 23-16: 0 the microcode, 1 shared, 2 scratch, 3 the hardware's registers, 4 the addresses it receives for) and a
;;;; word of it (15-0); 164h is that word, 166h its upper half. Bits 24 and 25 step to the next word after a write and after
;;;; a read. Words behind the end of a store are not kept, said once. The microcode is the host's own: it is kept as any
;;;; other memory and it is not run.
;;;; The card's description of itself is a list of tuples: a number, a length, that many bytes; FFh ends it. The maker's own have
;;;; the number 80h and say in their first byte what they are ([LINUXSSB] drivers/ssb/sdio.c). The host reads of them:
;;;;   20h    the maker 02D0h and the card 044Bh ([LINUXSSB] sdio_ids.h)
;;;;   22h 04 the card's hardware address, 6 bytes, the machine's (WL-MAC-HI, WL-MAC-LO)
;;;;   80h 01 the chip's maker 14E4h and its number 4318h ([WIILOGS]); the lengths of all of them are the logs' too
;;;;   80h 00 the description's version, 02 the board's revision, 03 the amplifier's values and the greatest power,
;;;;   05 the country, 06 the antennas, 07 their gain, 08 the board's flags, 09 the lamps
;;;; *(what these last ones hold on a console is in no public source: the values here are made up, and with nobody in the air
;;;; they are for the host's checks alone. The logs show one more of 4 bytes, which is not here)*
;;;;
;;;; 604h and 606h are the halves of 18Ch ([LINUXB43] b43_validate_chipaccess).
;;;;
;;;; The parts that make and take the waves have registers of their own behind it: 3FCh chooses one of the PHY's and 3FEh is it;
;;;; 3F6h chooses one of the radio's and 3FAh is it, 3F8h its upper half. 3E0h says which PHY it is: 3207h, analog part 3, type
;;;; 2, revision 7; the radio's register 1 which radio: 8205017Fh, revision 8, number 2050h, maker 17Fh ([LINUXB43]
;;;; b43_phy_versioning; the values as Linux logs of PCI cards with the chip 4318h have them, *no console's log says them*).
;;;; They keep what is written. There is no radio behind them.
;;;;
;;;; A register with nothing said of it here keeps what is written and reads it back.

(in-package :dev.net.wlan)

(defconstant +wl-cores+ 4)
(defconstant +wl-enum+ #x18000000)
(defconstant +wl-stores+ 5)
(defconstant +wl-store+ 8192)            ; the words kept of each store *(the chip's own sizes are not described)*

(defstruct (wlan (:conc-name wl-))
  (window #x18000000 :type (unsigned-byte 32)) ; the backplane's address that the 32 KiB start at
  (regs (make-array 8192 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8192))) ; the cores' words; four of 1024 are used
  (shm (make-array 40960 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (40960))) ; the wireless core's five stores
  (phy (make-array 8192 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8192))) ; the PHY's 4096 registers, then the radio's
  (mac-hi 0 :type (unsigned-byte 32))    ; the hardware address, its first four bytes and its last two
  (mac-lo 0 :type (unsigned-byte 32))
  (cis-n 0 :type (unsigned-byte 32))
  (cis (make-array 512 :element-type '(unsigned-byte 8) :initial-element 255)
   :type (simple-array (unsigned-byte 8) (512))) ; the description from 1000h, function 1's from 2000h at 256
  (said 0 :type (unsigned-byte 32))      ; what was said once: bit 0 a word behind a store's end
  (card (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (256)))) ; the card's own registers from 10000h

(defmacro wl-reg (w core off) `(aref (wl-regs ,w) (+ (* 1024 ,core) (ash ,off -2))))

(defun wl-core-id (core)
  "the word FFCh of CORE: the vendor, the core and its revision"
  (declare (type u32 core))
  (logior #x42430000 (case core (0 #x800D) (1 #x8129) (2 #x804C) (t #x80D7))))

(defun wl-cis-put (w n v)
  "the N lowest bytes of V, the lowest first, behind the description so far"
  (declare (type wlan w) (type u32 n v))
  (dotimes (i n)
    (setf (aref (wl-cis w) (logand (wl-cis-n w) 511)) (ldb (byte 8 (* 8 i)) v) (wl-cis-n w) (+ (wl-cis-n w) 1)))
  nil)

(defun wl-describe (w)
  "the card's description of itself, and function 1's"
  (declare (type wlan w))
  (dotimes (i 512) (setf (aref (wl-cis w) i) 255))
  (setf (wl-cis-n w) 0)
  (wl-cis-put w 2 #x0420) (wl-cis-put w 4 #x044B02D0)   ; the maker, the card
  (wl-cis-put w 4 #x000C0221)                           ; an SDIO card
  (wl-cis-put w 4 #x00000422) (wl-cis-put w 2 #x3202)   ; function 0: blocks of 512 bytes, 25 MHz
  (wl-cis-put w 4 #x02000280) (wl-cis-put w 3 #x010580) (wl-cis-put w 4 #x431814E4)
  (wl-cis-put w 4 #x01020280)
  (wl-cis-put w 3 #x080580) (wl-cis-put w 4 0)
  (wl-cis-put w 3 #x030A80) (wl-cis-put w 4 0) (wl-cis-put w 4 #x3E000000) (wl-cis-put w 1 0)
  (wl-cis-put w 4 #x00050280) (wl-cis-put w 4 #x03060280) (wl-cis-put w 4 #x02070280)
  (wl-cis-put w 3 #x090580) (wl-cis-put w 4 #xFFFFFFFF)
  (wl-cis-put w 4 #x06040822)                           ; the hardware address
  (dotimes (i 4) (wl-cis-put w 1 (ldb (byte 8 (- 24 (* 8 i))) (wl-mac-hi w))))
  (wl-cis-put w 1 (ldb (byte 8 8) (wl-mac-lo w))) (wl-cis-put w 1 (ldb (byte 8 0) (wl-mac-lo w)))
  (setf (wl-cis-n w) 256)
  (wl-cis-put w 4 #x000C0221)
  nil)

(defun wlan-reset (w)
  "the card as power leaves it"
  (declare (type wlan w))
  (dotimes (i 8192) (setf (aref (wl-regs w) i) 0))
  (dotimes (i 256) (setf (aref (wl-card w) i) 0))
  (dotimes (i 40960) (setf (aref (wl-shm w) i) 0))
  (dotimes (i 8192) (setf (aref (wl-phy w) i) 0))
  (wl-describe w)
  (setf (wl-window w) +wl-enum+)
  (dotimes (c +wl-cores+)
    (setf (wl-reg w c #xFFC) (wl-core-id c)
          (wl-reg w c #xF98) #x10000))  ; running, not in reset
  (setf (wl-reg w 1 #xF9C) #x00010000  ; it has a PHY for 2.4 GHz ([LINUXB43] B43_TMSHIGH_HAVE_2GHZ_PHY)
        (wl-reg w 1 #x3E0) #x3207 (aref (wl-phy w) 4097) #x8205017F)
  (setf (wl-reg w 0 #x000) #x04224318)  ; the chip: four cores, package 2, revision 2, 4318h
  nil)

(defun wlan-power (w fns)
  "the host enabled the card's functions FNS"
  (declare (type wlan w) (type u32 fns) (ignore w fns))
  nil)

(defun wlan-asks (w)
  "the card's functions that ask for an interrupt, a bit each"
  (declare (type wlan w) (ignore w))
  0)

(defun wl-shm-at (w)
  "the place in the stores that 160h chooses, FFFFFFFFh for none"
  (declare (type wlan w))
  (let* ((ctl (wl-reg w 1 #x160)) (store (ldb (byte 8 16) ctl)) (word (ldb (byte 16 0) ctl)))
    (declare (type u32 ctl store word))
    (cond ((and (< store +wl-stores+) (< word +wl-store+)) (+ (* store +wl-store+) word))
          (t (when (= (logand (wl-said w) 1) 0)
               (setf (wl-said w) (logior (wl-said w) 1))
               (say 0 "wlan: word " (hex word 4) " of store " (hex store 2) " is not described: 5 stores of 2000h words are"))
             #xFFFFFFFF))))

(defun wl-shm-step (w bit)
  "160h to the next word where its BIT says so"
  (declare (type wlan w) (type u32 bit))
  (let ((ctl (wl-reg w 1 #x160)))
    (declare (type u32 ctl))
    (when (logbitp bit ctl)
      (setf (wl-reg w 1 #x160) (logior (logand ctl #xFFFF0000) (logand (+ ctl 1) #xFFFF)))))
  nil)

(defun wl-phy-at (w)
  "the PHY's register that 3FCh chooses"
  (declare (type wlan w))
  (logand (wl-reg w 1 #x3FC) #xFFF))
(defun wl-radio-at (w)
  "the radio's register that 3F6h chooses, behind the PHY's"
  (declare (type wlan w))
  (+ 4096 (ldb (byte 12 16) (wl-reg w 1 #x3F4))))

(defun wl-mac-read (w off)
  "the wireless core's word at OFF"
  (declare (type wlan w) (type u32 off))
  (cond ((= off #x164)
         (let* ((at (wl-shm-at w)) (v (if (= at #xFFFFFFFF) 0 (aref (wl-shm w) at))))
           (declare (type u32 at v))
           (wl-shm-step w 25)
           v))
        ((= off #x604) (wl-reg w 1 #x18C))
        ((= off #x3F8) (let ((v (aref (wl-phy w) (wl-radio-at w)))) (declare (type u32 v)) (logior (ash v -16) (wrap 32 (ash v 16)))))
        ((= off #x3FC) (logior (logand (wl-reg w 1 #x3FC) #xFFFF) (wrap 32 (ash (aref (wl-phy w) (wl-phy-at w)) 16))))
        (t (wl-reg w 1 off))))

(defun wl-mac-write (w off v mask)
  "the lanes MASK of V to the wireless core's word at OFF"
  (declare (type wlan w) (type u32 off v mask))
  (cond ((= off #x164)
         (let ((at (wl-shm-at w)))
           (declare (type u32 at))
           (unless (= at #xFFFFFFFF)
             (setf (aref (wl-shm w) at) (logior (logandc2 (aref (wl-shm w) at) mask) (logand v mask))))
           (wl-shm-step w 24)))
        ((= off #x3E0) (setf (wl-reg w 1 off) (logior (logandc2 (wl-reg w 1 off) (logand mask #xFFFF0000)) (logand v mask #xFFFF0000))))
        ((= off #x3F8)
         (let* ((at (wl-radio-at w)) (m (logior (ash mask -16) (wrap 32 (ash mask 16)))) (x (logior (ash v -16) (wrap 32 (ash v 16)))))
           (declare (type u32 at m x))
           (unless (= at 4097) (setf (aref (wl-phy w) at) (logior (logandc2 (aref (wl-phy w) at) m) (logand x m))))))
        ((= off #x3FC)
         (setf (wl-reg w 1 off) (logior (logandc2 (wl-reg w 1 off) (logand mask #xFFFF)) (logand v mask #xFFFF)))
         (when (/= (logand mask #xFFFF0000) 0) (setf (aref (wl-phy w) (wl-phy-at w)) (ash v -16))))
        (t (let ((at (if (= off #x604) #x18C off)))
             (declare (type u32 at))
             (setf (wl-reg w 1 at) (logior (logandc2 (wl-reg w 1 at) mask) (logand v mask))))))
  nil)

(defun wl-read (w addr)
  "the backplane's word at ADDR"
  (declare (type wlan w) (type u32 addr))
  (let ((core (ash (wrap 32 (- addr +wl-enum+)) -12)) (off (logand addr #xFFC)))
    (declare (type u32 core off))
    (cond ((>= core +wl-cores+) 0)
          ((= core 1) (wl-mac-read w off))
          (t (wl-reg w core off)))))

(defun wl-write (w addr v mask)
  (declare (type wlan w) (type u32 addr v mask))
  (let ((core (ash (wrap 32 (- addr +wl-enum+)) -12)) (off (logand addr #xFFC)))
    (declare (type u32 core off))
    (cond ((or (>= core +wl-cores+) (>= off #xFF8)) nil)
          ((= core 1) (wl-mac-write w off v mask))
          (t (setf (wl-reg w core off) (logior (logandc2 (wl-reg w core off) mask) (logand v mask))))))
  nil)

(defun wl-card-write (w addr v)
  (declare (type wlan w) (type u32 addr) (type u8 v))
  (let ((r (logand addr #xFF)))
    (declare (type u32 r))
    (setf (aref (wl-card w) r) v)
    (when (and (>= r #x0A) (<= r #x0C))
      (setf (wl-window w) (logior (ash (logand (aref (wl-card w) #x0A) #x80) 8) (ash (aref (wl-card w) #x0B) 16)
                                  (ash (aref (wl-card w) #x0C) 24)))))
  nil)

(defun wlan-io (w fn addr ea n rising write)
  "N bytes between the card's function FN at ADDR and the flat EA (SDIO-IO, src/dev/storage/sdcard/sdio.lisp)"
  (declare (type wlan w) (type u32 fn addr ea n rising write) (ignore fn))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i n)
          do (let* ((a (if (= rising 1) (+ addr i) addr)) (sb (logior (wl-window w) (logand a #x7FFF))) (sh (* 8 (logand a 3)))
                    (len (if (>= a #x10000) 1 (min (- n i) (- 4 (logand a 3))))) (v 0))
               (declare (type u32 a sb sh len v))
               (cond ((and (>= a #x10000) (= write 1)) (wl-card-write w a (mem-read 8 (+ ea i))))
                     ((>= a #x10000) (mem-write 8 (+ ea i) (aref (wl-card w) (logand a #xFF))))
                     ((= write 1)
                      (dotimes (k len) (setq v (logior v (ash (mem-read 8 (+ ea i k)) (+ sh (* 8 k))))))
                      (wl-write w (logandc2 sb 3) v (wrap 32 (ash (- (ash 1 (* 8 len)) 1) sh))))
                     (t (setq v (wl-read w (logandc2 sb 3)))
                        (dotimes (k len) (mem-write 8 (+ ea i k) (ldb (byte 8 (+ sh (* 8 k))) v)))))
               (setq i (+ i len)))))
  nil)

(defun wlan-cis (w addr)
  "the byte ADDR of the card's description of itself (SDIO-CIS)"
  (declare (type wlan w) (type u32 addr))
  (cond ((and (>= addr #x1000) (< addr #x1100)) (aref (wl-cis w) (- addr #x1000)))
        ((and (>= addr #x2000) (< addr #x2100)) (aref (wl-cis w) (+ 256 (- addr #x2000))))
        (t #xFF)))
