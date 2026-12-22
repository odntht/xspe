;;;; gif.lisp - tests of the GIF in the machine: PATH3's mask by GIF_MODE and by VIF1's MSKPATH3.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Through the registers the EE writes and VIF1's FIFO: a GIF channel
;;;; (DMA 2) started while PATH3 is masked waits, its packet not in the GS,
;;;; and runs when the mask goes (MSKPATH3's: at the VIF code that takes it
;;;; away, before the codes after it); GIF_STAT says the mask (M3R
;;;; bit 0, M3P bit 1) and, while the channel waits, its request (P3Q) and
;;;; the quadwords in the GIF's FIFO (FQC: what the channel has to send, up
;;;; to 16) [EEUM] "GIF_STAT", "MSKPATH3". A mask set again holds PATH3 at
;;;; the end of the packet in progress: textures sent in thirteen packets over
;;;; two buffers in turn, each drawn with before the next covers it. A VIF1 chain stopped by a code
;;;; with the interrupt bit, and going on at FBRST's STC. Then the control mode's trace of
;;;; the GS's primitives (src/sys/ps2/present.lisp).

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun vif1-codes (a b c d)
  "four VIF codes into VIF1's FIFO, as the EE writes them"
  (io-write128 #x10005000 (logior a (ash b 32)) (logior c (ash d 32))))

(defun test1 () (aref (isa.gs:gsm-reg *gsm*) #x47))

(defun gif-packet (value)
  "at #x80000: a GIF tag (NLOOP 1, EOP, PACKED, one register A+D), then TEST_1 = VALUE"
  (ram-write64 #x80000 (logior 1 (ash 1 15) (ash 1 60))) (ram-write64 #x80008 #xE)
  (ram-write64 #x80010 value) (ram-write64 #x80018 #x47))

(defun gif-dma ()
  "the GIF channel from #x80000, two quadwords, normal mode -> its STR after the start"
  (io-write32 #x1000A010 #x80000) (io-write32 #x1000A020 2) (io-write32 #x1000A000 #x101)
  (ldb (byte 1 8) (io-read32 #x1000A000)))

(defun cis2 () (ldb (byte 1 2) (io-read32 #x1000E010)))

;;; ---- PATH3 a packet at a time ---------------------------------------------------------------

(defvar *at* 0)
(defun q (lo &optional (hi 0))
  "a quadword at *AT*, which moves on"
  (ram-write64 *at* lo) (ram-write64 (+ *at* 8) hi)
  (setq *at* (+ *at* 16)))
(defun words (&rest w)
  "32-bit words, four a quadword, zeros (VIF NOPs) to its end"
  (loop while w do
    (let ((a (or (pop w) 0)) (b (or (pop w) 0)) (c (or (pop w) 0)) (d (or (pop w) 0)))
      (q (logior a (ash b 32)) (logior c (ash d 32))))))
(defun dma-tag (id qwc &optional (addr 0)) (q (logior qwc (ash id 28) (ash addr 32))))
(defun a+d-tag (nloop eop) (q (logior nloop (ash eop 15) (ash 1 60)) #xE))

(defconstant +packets+ 13)
(defun texel (n i) (logior #x80000000 (ash (+ n 1) 8) i))
(defun half (n) (if (evenp n) #x400 #x420))         ; the two buffers' base blocks, in turn

(defun textures-chain ()
  "at #xA0000, the GIF channel's chain: packet N uploads an 8 x 8 PSMCT32 texture to its half; its last quadwords and
   the first of packet N + 1 come with a call, so the channel stops inside it"
  (setq *at* #xA8000)                               ; the routine: two A+D NOPs, ret
  (dma-tag 6 2) (q 0 #x7F) (q 0 #x7F)
  (dotimes (n +packets+)
    (setq *at* (+ #xB0000 (* n #x200)))
    (q (logior 16 (ash 2 58)))                      ; IMAGE, 16 quadwords
    (dotimes (i 16)
      (let ((k (* 4 i)))
        (q (logior (texel n k) (ash (texel n (+ k 1)) 32)) (logior (texel n (+ k 2)) (ash (texel n (+ k 3)) 32))))))
  (setq *at* #xA0000)
  (dotimes (n +packets+)
    (dma-tag 1 5)
    (a+d-tag 4 0)
    (q (logior (ash (half n) 32) (ash 1 48)) #x50)   ; BITBLTBUF: DBP, DBW 1, PSMCT32
    (q 0 #x51) (q (logior 8 (ash 8 32)) #x52) (q 0 #x53)
    (dma-tag 3 17 (+ #xB0000 (* n #x200)))
    (if (= n (- +packets+ 1))
        (progn (dma-tag 7 2) (a+d-tag 1 1) (q 0 #x7F))
        (progn (dma-tag 5 3 #xA8000) (a+d-tag 1 1) (q 0 #x7F) (a+d-tag 2 0)))))

(defun draws-chain (beside nops)
  "at #xC0000, VIF1's chain: for each packet FLUSHA, MSKPATH3 0, NOPS NOPs, MSKPATH3 1, and a sprite with a packet's
   texture at (8 N, 0): with BESIDE 0 this packet's, after another FLUSHA; with 1 the packet's before, in the other
   buffer, and the last one's after all"
  (setq *at* #xC0000)
  (dotimes (w (+ +packets+ beside))
    (let* ((tag *at*) (n (max 0 (- w beside))) (x (* 128 n)))
      (dma-tag 1 0)
      (when (< w +packets+)
        (words #x13000000 0 0 #x06000000)
        (apply #'words (make-list nops :initial-element 0))
        (words #x06008000 0 0 0))
      (words #x11000000 (if (and (= beside 1) (< 0 w +packets+)) 0 #x13000000) 0 (logior #x50000000 7))
      (a+d-tag 6 1)
      (q (logior (half n) (ash 1 14) (ash 3 26) (ash 3 30) (ash 1 34) (ash 1 35)) #x06)   ; TEX0_1: 8 x 8, RGBA, decal
      (q (logior 6 (ash 1 4) (ash 1 8)) #x00)       ; PRIM: a sprite, TME, FST
      (q 0 #x03) (q x #x05)
      (q (logior 128 (ash 128 16)) #x03) (q (logior (+ x 128) (ash 128 16)) #x05)
      (ram-write64 tag (logior (- (ash (- *at* tag) -4) 1) (ash 1 28)))))
  (dma-tag 7 0))

(defun start-chain (ch base)
  (io-write32 (+ (dma-ch-base ch) #x30) base) (io-write32 (+ (dma-ch-base ch) #x20) 0)
  (io-write32 (dma-ch-base ch) #x105))
(defun str-of (ch) (ldb (byte 1 8) (io-read32 (dma-ch-base ch))))

(defun drawn-right ()
  "the packets whose sprite shows their texture whole"
  (loop for n below +packets+
        when (loop for i below 64
                   always (= (isa.gs:gs-read-pixel *gsm* isa.gs:+psmct32+ 0 2 (+ (* 8 n) (logand i 7)) (ash i -3)) (texel n i)))
          collect n))

(defun screen-reset ()
  (isa.gs:gs-reset *gsm*)
  (loop for (reg value) in `((#x4C ,(ash 2 16)) (#x4E ,(ash 1 32)) (#x18 0) (#x40 ,(logior (ash 127 16) (ash 63 48)))
                             (#x47 #x30000) (#x1A 1) (#x14 0) (#x08 0))
        do (isa.gs:gs-write *gsm* reg value)))

(defun path3-packets ()
  "PATH3's packets one at a time through VIF1's windows"
  (let ((all (loop for n below +packets+ collect n)))
    ;; windows of 96 NOPs, 24 quadwords, and of 256, 64 quadwords; a packet has 27
    (vif1-codes #x06008000 0 0 0)
    (loop for (beside nops label) in '((0 96 "13 packets over two buffers, a window of NOPs for each: every sprite its own texture")
                                       (1 96 "the draws beside the next packet: every sprite its own texture")
                                       (1 256 "windows of 256 NOPs: the same"))
          do (screen-reset)
             (io-write32 #x1000E010 6)
             (textures-chain)
             (draws-chain beside nops)
             (start-chain 2 #xA0000)
             (start-chain 1 #xC0000)
             (check label (drawn-right) all)
             (check "  then both channels ended" (list (str-of 1) (str-of 2) (cis2)) '(0 0 1)))
    (io-write32 #x1000E010 6))
  ;; small packets, TEST_1 = 1, 2, ...: a chain that stops inside its call
  (setq *at* #xA8000) (dma-tag 6 2) (q 2 #x47) (q 0 #x7F)
  (setq *at* #xA0000)
  (dma-tag 5 3 #xA8000) (a+d-tag 1 1) (q 1 #x47) (a+d-tag 2 1)
  (dma-tag 7 4) (a+d-tag 1 1) (q 3 #x47) (a+d-tag 1 1) (q 4 #x47)
  (flet ((window (&rest codes)
           (setq *at* #xC0000) (apply #'words codes)
           (io-write32 #x10009010 #xC0000) (io-write32 #x10009020 (ash (- *at* #xC0000) -4))
           (io-write32 #x10009000 #x101))
         (state () (list (test1) (str-of 2) (cis2) (ldb (byte 24 0) (io-read32 #x10003020))
                         (ldb (byte 5 24) (io-read32 #x10003020)))))
    (start-chain 2 #xA0000)
    (window #x06000000 0 0 #x06008000)
    (check "a packet, then masked: STR, no CIS, M3P and P3Q, FQC 7 counted from inside the call" (state) '(1 1 0 #x42 7))
    (window #x13000000 0 0 0)
    (check "FLUSHA while masked, packets left: VIF1 goes on, PATH3 waits" (cons (str-of 1) (state)) '(0 1 1 0 #x42 7))
    (window #x06000000 #x11000000 #x06008000 0)
    (check "FLUSH in a window waits for no more of PATH3" (state) '(2 1 0 #x42 4))
    (io-write32 #x10003010 1)
    (window #x06000000 #x13000000 0 0)
    (check "GIF_MODE's M3R holds it when VIF1's mask goes" (state) '(2 1 0 #x41 4))
    (window #x06008000 0 0 0)
    (io-write32 #x10003010 0)
    (check "and VIF1's when M3R goes" (state) '(2 1 0 #x42 4))
    (window #x06000000 0 0 #x06008000)
    (check "a stop in the last tag's data" (state) '(3 1 0 #x42 2))
    (window #x06000000 0 0 #x06008000)
    (check "the last packet, and the channel's end" (state) '(4 0 1 2 0))
    (io-write32 #x1000E010 6)
    ;; FLUSHA in a window: all of them go before the DIRECT's TEST_1 = 9
    (start-chain 2 #xA0000)
    (window #x06000000 #x13000000 #x06008000 #x50000002 (logior 1 (ash 1 15)) #x10000000 #xE 0 9 0 #x47 0)
    (check "FLUSHA in a window waits for all PATH3 has" (state) '(9 0 1 2 0))
    (io-write32 #x1000E010 6)
    ;; work in a window: once VIF1 took as many quadwords as the first packet's two, the second goes
    (start-chain 2 #xA0000)
    (window #x06000000 #x03000001 0 0 #x03000002 0 0 0 #x06008000 0 0 0)
    (check "a window with as much work as a packet: two go" (state) '(2 1 0 #x42 4))
    ;; left unmasked at the end of VIF1's transfer: the rest goes
    (window #x06000000 0 0 0)
    (check "VIF1's transfer over, PATH3 unmasked: it ends" (state) '(4 0 1 0 0))
    (io-write32 #x1000E010 6)
    ;; intermittent mode is said, and read back in GIF_STAT
    (io-write32 #x10003010 4)
    (check "GIF_MODE's IMT in GIF_STAT" (io-read32 #x10003020) 4)
    (io-write32 #x10003010 0))
  nil)

(defun gif-main ()
  (stage-reset)
  (isa.gs:gs-reset *gsm*)
  (io-write32 #x1000E000 1)                         ; D_CTRL: DMAE
  (check "GIF_STAT: nothing masked" (io-read32 #x10003020) 0)
  ;; VIF1's MSKPATH3 (#x06, bit 15 of its immediate)
  (vif1-codes #x06008000 0 0 0)
  (check "MSKPATH3 1: GIF_STAT's M3P" (io-read32 #x10003020) 2)
  (gif-packet #x5)
  (check "a GIF channel started while masked waits: STR" (gif-dma) 1)
  (check "its packet is not in the GS, its CIS clear" (list (test1) (cis2)) '(0 0))
  (check "GIF_STAT: M3P, P3Q, the FIFO holds its 2 quadwords" (io-read32 #x10003020) (logior 2 #x40 (ash 2 24)))
  (vif1-codes #x06000000 0 0 0)
  (check "MSKPATH3 0: GIF_STAT" (io-read32 #x10003020) 0)
  (check "the channel ran: STR clear, TEST_1, CIS" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2))
         '(0 5 1))
  (io-write32 #x1000E010 4)                         ; CIS 2 cleared
  ;; GIF_MODE's M3R
  (io-write32 #x10003010 1)
  (check "GIF_MODE M3R: GIF_STAT bit 0" (io-read32 #x10003020) 1)
  (gif-packet #x7)
  (check "masked by GIF_MODE: the channel waits" (list (gif-dma) (test1) (cis2)) '(1 5 0))
  (io-write32 #x10003010 0)
  (check "M3R gone: it ran" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2)) '(0 7 1))
  (io-write32 #x1000E010 4)
  ;; both masks: the channel waits for the last to go
  (io-write32 #x10003010 1)
  (vif1-codes #x06008000 0 0 0)
  (gif-packet #x9)
  (check "both masks: GIF_STAT, the channel waits" (list (io-read32 #x10003020) (gif-dma) (test1)) '(3 1 7))
  (io-write32 #x10003010 0)
  (check "M3R gone, M3P still on: still waits" (list (io-read32 #x10003020) (test1)) (list (logior 2 #x40 (ash 2 24)) 7))
  (vif1-codes #x06000000 0 0 0)
  (check "both gone: it ran" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2)) '(0 9 1))
  (io-write32 #x1000E010 4)
  ;; MSKPATH3 off in a VIF1 transfer: the GIF channel runs at that code
  (vif1-codes #x06008000 0 0 0)
  (gif-packet #xB)
  (gif-dma)
  (ram-write64 #x81000 #x06000000) (ram-write64 #x81008 0)
  (io-write32 #x10009010 #x81000) (io-write32 #x10009020 1) (io-write32 #x10009000 #x101)
  (check "MSKPATH3 0 in VIF1's transfer: both channels ran" (list (ldb (byte 1 8) (io-read32 #x10009000))
                                                                  (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2))
         '(0 0 11 1))
  ;; MSKPATH3 off, FLUSHA, then a DIRECT packet in one VIF1 transfer, as a game unmasks PATH3 for a texture and
  ;; draws with it: the GIF channel that waited (TEST_1 = #xD) goes before the DIRECT's packet (TEST_1 = #xF)
  (io-write32 #x1000E010 4)
  (vif1-codes #x06008000 0 0 0)
  (gif-packet #xD)
  (gif-dma)
  (ram-write64 #x81000 (logior #x06000000 (ash #x13000000 32))) (ram-write64 #x81008 (ash #x50000002 32))
  (ram-write64 #x81010 (logior 1 (ash 1 15) (ash 1 60))) (ram-write64 #x81018 #xE)
  (ram-write64 #x81020 #xF) (ram-write64 #x81028 #x47)
  (io-write32 #x10009010 #x81000) (io-write32 #x10009020 3) (io-write32 #x10009000 #x101)
  (check "MSKPATH3 0, FLUSHA, DIRECT: the waiting PATH3 packet first, then PATH2's"
         (list (ldb (byte 1 8) (io-read32 #x10009000)) (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2)) '(0 0 15 1))
  ;; chains: the FIFO's count follows the tags, up to 16
  (io-write32 #x1000E010 4)
  (vif1-codes #x06008000 0 0 0)
  (ram-write64 #x82000 (logior 3 (ash 1 28))) (ram-write64 #x82008 0)       ; cnt, 3 quadwords
  (dotimes (i 6) (ram-write64 (+ #x82010 (* 8 i)) 0))
  (ram-write64 #x82040 (logior 0 (ash 2 28) (ash #x83000 32))) (ram-write64 #x82048 0) ; next #x83000
  (ram-write64 #x83000 (logior 2 (ash 7 28))) (ram-write64 #x83008 0)       ; end, 2 quadwords
  (dotimes (i 4) (ram-write64 (+ #x83010 (* 8 i)) (if (= i 2) (ash 1 15) 0)))   ; the last a tag with EOP: the packet ends
  (io-write32 #x1000A030 #x82000) (io-write32 #x1000A020 0) (io-write32 #x1000A000 #x105)
  (check "a chain of cnt 3, next, end 2: FQC 5" (ldb (byte 5 24) (io-read32 #x10003020)) 5)
  (vif1-codes #x06000000 0 0 0)
  (check "the chain ran" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (cis2)) '(0 1))
  (io-write32 #x1000E010 4)
  (vif1-codes #x06008000 0 0 0)
  (ram-write64 #x82000 (logior 40 (ash 0 28) (ash #x84000 32))) (ram-write64 #x82008 0) ; refe, 40 quadwords
  (io-write32 #x1000A030 #x82000) (io-write32 #x1000A020 0) (io-write32 #x1000A000 #x105)
  (check "refe of 40: FQC 16, the FIFO full" (ldb (byte 5 24) (io-read32 #x10003020)) 16)
  (vif1-codes #x06000000 0 0 0)
  (check "it ran" (ldb (byte 1 8) (io-read32 #x1000A000)) 0)
  ;; a code with the interrupt bit in a VIF1 chain: the VIF stalls (STAT's INT and VIS), INTC line 5 rises, the
  ;; channel stops with STR set and no CIS, the rest of the quadword held; FBRST's STC goes on to the chain's end
  (flet ((vif1-base () (io-read32 #x10003CA0))
         (str1 () (ldb (byte 1 8) (io-read32 #x10009000)))
         (cis1 () (ldb (byte 1 1) (io-read32 #x1000E010))))
    (io-write32 #x1000F000 (io-read32 #x1000F000))                          ; I_STAT cleared
    (io-write32 #x1000E010 2)                                               ; CIS 1 of the transfers above
    (ram-write64 #x85000 (logior 1 (ash 1 28))) (ram-write64 #x85008 0)    ; cnt, 1 quadword
    (ram-write64 #x85010 (logior #x83000005 (ash #x03000006 32))) (ram-write64 #x85018 0) ; BASE 5 (i), BASE 6
    (ram-write64 #x85020 (logior 1 (ash 7 28))) (ram-write64 #x85028 0)    ; end, 1 quadword
    (ram-write64 #x85030 #x03000008) (ram-write64 #x85038 0)                ; BASE 8
    (io-write32 #x10009030 #x85000) (io-write32 #x10009020 0) (io-write32 #x10009000 #x105)
    (check "VIF1's interrupt bit: stopped, STR set, no CIS, STAT's INT and VIS, line 5, BASE 5, TADR at the next tag"
           (list (str1) (cis1) (ldb (byte 2 10) (io-read32 #x10003C00)) (ldb (byte 1 5) (io-read32 #x1000F000))
                 (vif1-base) (io-read32 #x10009030))
           '(1 0 3 1 5 #x85020))
    (io-write32 #x10003C10 8)                                               ; FBRST: STC
    (check "STC: the held BASE 6, then the end tag's BASE 8; STR clear, CIS"
           (list (str1) (cis1) (ldb (byte 2 10) (io-read32 #x10003C00)) (vif1-base)) '(0 1 0 8))
    (io-write32 #x1000E010 2)
    ;; in the end tag's data, a quadword left: at STC that quadword goes and the channel ends, the next tag unread
    (ram-write64 #x86000 (logior 2 (ash 7 28))) (ram-write64 #x86008 0)    ; end, 2 quadwords
    (ram-write64 #x86010 #x83000009) (ram-write64 #x86018 0)                ; BASE 9 (i)
    (ram-write64 #x86020 #x0300000A) (ram-write64 #x86028 0)                ; BASE 10
    (ram-write64 #x86030 (logior 1 (ash 7 28))) (ram-write64 #x86038 0)    ; not to be read
    (ram-write64 #x86040 #x0300000B) (ram-write64 #x86048 0)
    (io-write32 #x10009030 #x86000) (io-write32 #x10009020 0) (io-write32 #x10009000 #x105)
    (check "stalled in the end tag's data: it waits, QWC 1" (list (str1) (cis1) (vif1-base) (io-read32 #x10009020))
           '(1 0 9 1))
    (io-write32 #x10003C10 8)
    (check "STC: its last quadword, then it ends" (list (str1) (cis1) (vif1-base) (io-read32 #x10009030))
           '(0 1 10 #x86000))
    (io-write32 #x1000E010 2)
    ;; at the chain's last quadword: the channel ends, the VIF stays stalled until STC ([PCSX2] Vif1_Dma.cpp)
    (ram-write64 #x86000 (logior 1 (ash 7 28)))                             ; end, 1 quadword
    (ram-write64 #x86010 #x8300000C)                                        ; BASE 12 (i)
    (io-write32 #x10009030 #x86000) (io-write32 #x10009020 0) (io-write32 #x10009000 #x105)
    (check "stalled at the chain's last quadword: the channel ends, the VIF stalled"
           (list (str1) (cis1) (ldb (byte 2 10) (io-read32 #x10003C00)) (vif1-base)) '(0 1 3 12))
    (io-write32 #x10003C10 8)
    (check "STC: the stall cancelled" (ldb (byte 2 10) (io-read32 #x10003C00)) 0)
    (io-write32 #x1000E010 2)
    (io-write32 #x1000F000 (io-read32 #x1000F000)))
  ;; VIF0 has no MSKPATH3
  (io-write128 #x10004000 #x06008000 0)
  (check "VIF0's code #x06 masks nothing" (io-read32 #x10003020) 0)
  ;; PATH3 bulk IMAGE DMA: 16x4 PSMCT32 texture via DMA channel 2 -> GIF3 IMAGE mode -> GS local memory
  (isa.gs:gs-write *gsm* #x50 (logior (ash 256 32) (ash 1 48) (ash isa.gs:+psmct32+ 56)))
  (isa.gs:gs-write *gsm* #x51 0)
  (isa.gs:gs-write *gsm* #x52 (logior 16 (ash 4 32)))
  (isa.gs:gs-write *gsm* #x53 0)
  (ram-write64 #x90000 (logior 16 (ash 1 15) (ash 2 58))) (ram-write64 #x90008 0) ; IMAGE tag: 16 qwords = 64 pixels
  (dotimes (i 32)
    (let ((p0 (+ #x80100000 (* 2 i))) (p1 (+ #x80100001 (* 2 i))))
      (ram-write64 (+ #x90010 (* 8 i)) (logior p0 (ash p1 32)))))
  (io-write32 #x1000E010 4)
  (io-write32 #x1000A010 #x90000) (io-write32 #x1000A020 17) (io-write32 #x1000A000 #x101)
  (check "PATH3 bulk IMAGE DMA: done, MADR advanced, QWC 0, transfer complete, pixels exact"
         (list (ldb (byte 1 8) (io-read32 #x1000A000)) (io-read32 #x1000A010) (io-read32 #x1000A020)
               (isa.gs:gsm-xfer-dir *gsm*)
               (isa.gs:gs-read-pixel *gsm* isa.gs:+psmct32+ 256 1 0 0)
               (isa.gs:gs-read-pixel *gsm* isa.gs:+psmct32+ 256 1 15 3))
         '(0 #x90110 0 3 #x80100000 #x8010003F))
  ;; the control mode's trace N: a line per primitive given the GS before frame N, the registers that place
  ;; and colour it when they changed; none at or past it
  (setq *gs-trace-until* (+ *vblanks* 1))
  (isa.gs:gs-write *gsm* #x1A 1)                                    ; PRMODECONT: PRIM's attributes
  (isa.gs:gs-write *gsm* #x00 (logior 3 (ash 1 3)))                ; PRIM: triangle, Gouraud
  (dotimes (k 2)
    (dotimes (i 3)
      (isa.gs:gs-write *gsm* #x01 (+ #x80402010 i))
      (isa.gs:gs-write *gsm* #x05 (logior (* 16 (+ 10 (* 8 i) k)) (ash (* 16 (+ 20 (* 5 (logand i 1)))) 16) (ash (+ 5 i) 32)))))
  (setq *gs-trace-until* *vblanks*)
  (dotimes (i 3) (isa.gs:gs-write *gsm* #x05 (logior (* 16 (+ 30 i)) (ash (* 16 (+ 40 i)) 16))))
  (check "two triangles traced, the third past the frame not" *gs-traced* 2)
  ;; and a VU1 program started while tracing (a NOP pair with E, then a NOP pair)
  (setq *gs-trace-until* (+ *vblanks* 1))
  (mem-write 32 +vu1-micro+ (bswap 32 #x8000033C)) (mem-write 32 (+ +vu1-micro+ 4) (bswap 32 #x400002FF))
  (mem-write 32 (+ +vu1-micro+ 8) (bswap 32 #x8000033C)) (mem-write 32 (+ +vu1-micro+ 12) (bswap 32 #x000002FF))
  (isa.vu:vif-start-micro *vif1* *vu1* 0)
  (setq *gs-trace-until* *vblanks*)
  ;; --trace-gif: the same trace says each quadword a path gives the GS instead (PATH3's DMA, PATH2's DIRECT, an IMAGE), and no
  ;; primitive; the privileged registers and the field at a vertical blank; nothing at or past frame N
  (let ((prims *gs-traced*))
    (setq *gif-trace* 1 *gs-trace-until* (+ *vblanks* 1))
    (gif-packet #x1234) (gif-dma)
    (vif1-codes 0 0 0 #x50000001) (io-write128 #x10005000 (logior 1 (ash 1 15) (ash 1 60)) #xE)
    (vif1-codes 0 0 0 #x50000001) (io-write128 #x10005000 #x5678 #x47)
    ;; an IMAGE packet over PATH3, which goes in bulk when nothing is traced: 8 x 1 pixels
    (isa.gs:gs-write *gsm* #x50 (logior (ash 256 32) (ash 1 48) (ash isa.gs:+psmct32+ 56)))
    (isa.gs:gs-write *gsm* #x51 0) (isa.gs:gs-write *gsm* #x52 (logior 8 (ash 1 32))) (isa.gs:gs-write *gsm* #x53 0)
    (ram-write64 #x90000 (logior 2 (ash 1 15) (ash 2 58))) (ram-write64 #x90008 0)
    (dotimes (i 4) (ram-write64 (+ #x90010 (* 8 i)) (logior (+ #x80200000 (* 2 i)) (ash (+ #x80200001 (* 2 i)) 32))))
    (io-write32 #x1000A010 #x90000) (io-write32 #x1000A020 3) (io-write32 #x1000A000 #x101)
    (gif-vsync-traced)
    (setq *gs-trace-until* *vblanks*)
    (gif-packet #x9ABC) (gif-dma)
    (setq *gif-trace* 0)
    (check "--trace-gif: the quadwords are drawn from as ever, no primitive said"
           (list (test1) (- *gs-traced* prims) (isa.gs:gs-read-pixel *gsm* isa.gs:+psmct32+ 256 1 7 0)) '(#x9ABC 0 #x80200007)))
  (path3-packets)
  nil)

(gif-main)
