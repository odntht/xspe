;;;; sdcard.lisp - an SD memory card (SDHC/SDXC, UHS-I): its commands, registers, states and blocks, from a host image file.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SD Physical Layer spec (*unverified*: from memory of it, checked
;;;; against what [HEKATE] bdk/storage/sd.c and sd_def.h send and expect): a card answers the commands a host
;;;; controller sends on its CMD line and moves data on its DAT lines. This
;;;; is the card alone; the controller (src/dev/storage/sdhci) sends the commands,
;;;; collects the responses and moves the data to memory.
;;;;
;;;; The card's states (the SD Physical Layer spec 4.3): idle, ready, ident, stby, tran, data,
;;;; rcv, prg, dis; CMD0 returns to idle from any. Initialisation: CMD8
;;;; (voltage and check pattern, R7), CMD55 + ACMD41 until the OCR's busy
;;;; bit (31) is set (R3; CCS, bit 30, set: a block-addressed card; S18A,
;;;; bit 24, set when the host asked for 1.8 V with S18R), CMD11 to switch
;;;; to 1.8 V signalling, CMD2 (CID, R2), CMD3 (a new RCA, R6), then CMD9
;;;; (CSD), CMD7 (select: tran), ACMD6 (bus width), ACMD51 (SCR), CMD6
;;;; (switch function, 64 bytes), ACMD13 (SD status, 64 bytes), CMD19 (the
;;;; tuning block), CMD16, CMD17 and CMD18 (blocks of 512 bytes), CMD12,
;;;; CMD13, CMD23. A command the card does not have, or not in its state,
;;;; gets no response (the host's command timeout) and ILLEGAL_COMMAND
;;;; (bit 22) in the next status.
;;;;
;;;; R1's card status: OUT_OF_RANGE (31), WP_VIOLATION (26),
;;;; ILLEGAL_COMMAND (22), CURRENT_STATE (12:9), READY_FOR_DATA (8),
;;;; APP_CMD (5).
;;;;
;;;; The card's contents: a block medium of src/dev/storage/blk (a raw or an Android
;;;; sparse image under a write overlay, SD-SET-OVERLAY), in blocks of 512
;;;; bytes. A raw image reads zeros past its end up to the capacity its CSD
;;;; gives, whole 512 KiB units; a sparse image gives its whole capacity.
;;;; Without an overlay writes are refused (WP_VIOLATION in the status, said
;;;; once); a card over 128 GiB takes none. The card's registers (CID, CSD,
;;;; SCR, the SD status and the
;;;; switch status) hold the model's own values, set out below: a 3.0
;;;; card, UHS-I up to SDR104, speed class 10, UHS grade 1.
;;;;
;;;; The eMMC (SD-MMC 1): the same card speaking MMC (JEDEC eMMC 5.1,
;;;; *unverified*: from memory of it, checked against [HEKATE]
;;;; bdk/storage/mmc_def.h and emmc.c, and [AMS] libvapours sdmmc
;;;; sdmmc_mmc_device_accessor.cpp, which is how Horizon's FS drives one).
;;;; CMD1 (SEND_OP_COND, R3) answers ready at once: busy set, sector mode
;;;; (30:29 = 2), 1.70-1.95 and 2.7-3.6 V; CMD2 the CID; CMD3 takes the RCA
;;;; the host gives; CMD9 an MMC CSD (CSD_STRUCTURE 3, SPEC_VERS 4: the
;;;; EXT_CSD holds the capacity); CMD8 (SEND_EXT_CSD) the 512-byte EXT_CSD;
;;;; CMD6 (SWITCH, R1b) writes, sets or clears (access 1-3, 25:24) EXT_CSD
;;;; byte 23:16 with 15:8: PARTITION_CONFIG (179) bits 2:0 choose the user
;;;; area (0), BOOT0 (1) or BOOT1 (2) for the blocks, another (RPMB, GP)
;;;; SWITCH_ERROR (bit 7) in the next status; CMD21 the HS200 tuning
;;;; block (128 bytes); CMD35, 36 and 38 (erase) are taken, the blocks
;;;; kept; the others as the SD card's. EXT_CSD: EXT_CSD_REV 8 (5.1),
;;;; CSD_STRUCTURE 2, DEVICE_TYPE 17h (HS 26 and 52 MHz, DDR52, HS200 at
;;;; 1.8 V; not HS400), SEC_COUNT the user area's blocks, BOOT_SIZE_MULT
;;;; 32 (4 MiB), no RPMB.
;;;; The eMMC's blocks are a window of a backing image laid out as an
;;;; emuMMC is ([AMS] fusee_emummc.cpp): BOOT0 at the window's start, BOOT1
;;;; 4 MiB after it, the user area 8 MiB after it, to the image's end. The
;;;; window may be one of an SD card's image (SD-MMC-SHARE: the same
;;;; medium, so an emuMMC on the card and the eMMC are the same blocks) or a
;;;; file of its own (SD-MMC-INSERT, window 0).
;;;;
;;;; Data the card sends is pulled by the controller block by block
;;;; (SD-DATA-READ: the next block to the controller's buffer in the flat
;;;; space): the card's data source is a register buffer of 8 to 512 bytes
;;;; or its blocks.

(in-package :dev.storage.sdcard)

(defconstant +sd-idle+ 0)
(defconstant +sd-ready+ 1)
(defconstant +sd-ident+ 2)
(defconstant +sd-stby+ 3)
(defconstant +sd-tran+ 4)
(defconstant +sd-data+ 5)
(defconstant +sd-rcv+ 6)
(defconstant +sd-prg+ 7)
(defconstant +sd-dis+ 8)

;; what a command answers: the response the controller is to collect
(defconstant +sd-rsp-none+ 0)      ; no response: the controller times out
(defconstant +sd-rsp-48+ 1)        ; R1, R3, R6, R7: 32 bits in RESP word 0
(defconstant +sd-rsp-136+ 2)       ; R2: 128 bits (CID or CSD) in RESP words 0-3, word 0 the low

;; the data source of a data command
(defconstant +sd-src-none+ 0)
(defconstant +sd-src-buf+ 1)
(defconstant +sd-src-blocks+ 2)
(defconstant +sd-src-write+ 3)     ; the card takes blocks (CMD24, CMD25)
(defconstant +sd-src-io-read+ 4)   ; an IO function gives or takes bytes (CMD53, sdio.lisp)
(defconstant +sd-src-io-write+ 5)

(defconstant +r1-out-of-range+ #x80000000)
(defconstant +r1-wp-violation+ #x04000000)
(defconstant +r1-illegal+ #x00400000)
(defconstant +r1-ready+ #x100)
(defconstant +r1-app-cmd+ #x20)

(defconstant +sd-ocr-window+ #x00FF8000)   ; 2.7-3.6 V
(defconstant +sd-ocr-busy+ #x80000000)
(defconstant +sd-ocr-ccs+ #x40000000)
(defconstant +sd-ocr-s18+ #x01000000)

(defstruct (sdcard (:conc-name sd-))
  (med (make-blk) :type blk)              ; the card's blocks (src/dev/storage/blk); no image: no card
  (blocks 0 :type (unsigned-byte 64))     ; the capacity in 512-byte blocks (CSD)
  (state 0 :type (unsigned-byte 32))
  (rca 0 :type (unsigned-byte 32))
  (ocr 0 :type (unsigned-byte 32))
  (app 0 :type (unsigned-byte 32))        ; 1: the next command is an ACMD
  (errors 0 :type (unsigned-byte 32))     ; status error bits for the next R1
  (width 1 :type (unsigned-byte 32))      ; 1 or 4 data lines
  (v18 0 :type (unsigned-byte 32))        ; 1.8 V signalling
  (access 0 :type (unsigned-byte 32))     ; CMD6 group 1: 0 SDR12 ... 4 DDR50
  (count 0 :type (unsigned-byte 32))      ; CMD23's block count, 0 none
  (resp (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (src 0 :type (unsigned-byte 32))
  (buf (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512)))
  (buflen 0 :type (unsigned-byte 32))
  (addr 0 :type (unsigned-byte 64))       ; the next block
  (left 0 :type (unsigned-byte 32))       ; blocks still to send, #xFFFFFFFF until CMD12
  (said 0 :type (unsigned-byte 32))       ; the refusals said, a bit each
  (mmc 0 :type (unsigned-byte 32))        ; 1: an eMMC
  (boot 0 :type (unsigned-byte 32))       ; 1: in JEDEC eMMC alternative boot-stream mode
  (window 0 :type (unsigned-byte 64))     ; the eMMC's first block (BOOT0's) in the image
  (io 0 :type (unsigned-byte 32))         ; the IO functions of a card without memory (sdio.lisp), 0: a memory card
  (io-ea 0 :type (unsigned-byte 32))      ; flat room for a byte
  (io-fn 0 :type (unsigned-byte 32))      ; a CMD53's function, address, whether it rises, block size, blocks left
  (io-at 0 :type (unsigned-byte 32))
  (io-rising 0 :type (unsigned-byte 32))
  (io-size 0 :type (unsigned-byte 32))
  (io-left 0 :type (unsigned-byte 32))
  (io-regs (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (2048))) ; function 0's registers
  (part 0 :type (unsigned-byte 32))       ; the eMMC's partition: 0 the user area, 1 BOOT0, 2 BOOT1
  (ext (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512))))  ; the eMMC's EXT_CSD

;; the medium's, as the card's API has always named them
(defun sd-bytes (c) (declare (type sdcard c)) (blk-bytes (sd-med c)))
(defun sd-sparse (c) (declare (type sdcard c)) (blk-sparse (sd-med c)))
(defun sd-chunks (c) (declare (type sdcard c)) (blk-chunks (sd-med c)))
(defun sd-written (c) (declare (type sdcard c)) (blk-written (sd-med c)))

(defun sd-insert (c path len)
  "the card's backing image: the host file named by the LEN bytes at flat PATH, raw or an Android sparse
   image -> 1, 0 when it cannot be opened or read"
  (declare (type sdcard c) (type u32 path len))
  (if (= (blk-open (sd-med c) path len 512) 0)
      0
      (let ((n (sd-bytes c)))
        (setf (sd-blocks c) (* 1024 (max 1 (floor (+ n (- (* 1024 512) 1)) (* 1024 512)))))   ; whole 512 KiB
        (sd-power-up c)                                                                  ; units of C_SIZE
        1)))

(defun sd-set-overlay (c base)
  "the write overlay at BASE in the wide space (sparse: nothing taken until written); 0: writes refused"
  (declare (type sdcard c) (type u64 base))
  (if (> (* 512 (sd-blocks c)) +blk-overlay-max+)
      (say 0 "sdcard: a card over 128 GiB takes no overlay: writes refused")
      (blk-set-overlay (sd-med c) base))
  nil)

;;; ---- the image: the medium's blocks ----------------------------------------------------------

(defconstant +mmc-boot-blocks+ 8192)     ; an eMMC boot partition: 4 MiB

(defun sd-image-block (c n)
  "the image's block that is the card's block N: for an eMMC, of its partition in its window"
  (declare (type sdcard c) (type u64 n))
  (if (= (sd-mmc c) 0)
      n
      (+ (sd-window c) n (case (sd-part c) (1 0) (2 +mmc-boot-blocks+) (t (* 2 +mmc-boot-blocks+))))))

(defun sd-part-blocks (c)
  "the blocks of the card, or of the eMMC's partition"
  (declare (type sdcard c))
  (if (and (= (sd-mmc c) 1) (/= (sd-part c) 0)) +mmc-boot-blocks+ (sd-blocks c)))

(defun sd-block-read (c card-blk ea)
  "the card's block CARD-BLK (512 bytes) to the flat space at EA"
  (declare (type sdcard c) (type u64 card-blk) (type u32 ea))
  (blk-read (sd-med c) (sd-image-block c card-blk) ea))

(defun sd-block-write (c card-blk ea)
  "512 bytes at flat EA to the card's block CARD-BLK, in the overlay"
  (declare (type sdcard c) (type u64 card-blk) (type u32 ea))
  (blk-write (sd-med c) (sd-image-block c card-blk) ea))

(defun sd-present-p (c)
  (declare (type sdcard c))
  (or (/= (sd-io c) 0) (blk-present-p (sd-med c))))

(defun sd-power-up (c)
  "power applied: idle, no RCA, 3.3 V signalling, one data line"
  (declare (type sdcard c))
  (setf (sd-state c) +sd-idle+ (sd-rca c) 0 (sd-ocr c) 0 (sd-app c) 0 (sd-errors c) 0
        (sd-width c) 1 (sd-v18 c) 0 (sd-access c) 0 (sd-count c) 0 (sd-left c) 0
        (sd-src c) +sd-src-none+ (sd-boot c) 0)
  (when (/= (sd-io c) 0) (sdio-reset c))
  nil)

(defun sd-status (c)
  "the card status of an R1, its error bits then cleared"
  (declare (type sdcard c))
  (let ((s (logior (sd-errors c) (ash (sd-state c) 9) +r1-ready+ (if (= (sd-app c) 1) +r1-app-cmd+ 0))))
    (setf (sd-errors c) 0)
    s))

;;; ---- the registers ----------------------------------------------------------------------------

(defun sd-cid (c)
  "the CID (the SD Physical Layer spec 5.2) as RESP words 0-3, bits 127:8 of it shifted down by 8 (the CRC dropped):
   MID 0, OID \"XS\", PNM \"XSPE0\", PRV 1.0, PSN 1, MDT 2026-12"
  (declare (type sdcard c))
  ;; bits 127:0 as four words, w3 the high: MID OID(2) PNM(5) PRV PSN(4) rsv MDT(12) CRC(7) 1
  (let ((w3 (logior (ash #x00 24) (ash #x58 16) (ash #x53 8) #x58))   ; MID 00, OID "XS", PNM[0] "X"
        (w2 (logior (ash #x53 24) (ash #x50 16) (ash #x45 8) #x30))   ; PNM "SPE0"
        (w1 (ash #x10 24))                                             ; PRV 1.0, PSN 31:8 = 0
        (w0 (logior (ash #x01 24) (ash (logior (ash 26 4) 12) 8) #x01))) ; PSN 7:0 = 1, MDT, CRC 0, 1
    (sd-set-r2 c w3 w2 w1 w0)))

(defun sd-csd (c)
  "the CSD, version 2.0 (the SD Physical Layer spec 5.3.3): READ_BL_LEN 9, C_SIZE the capacity in 512 KiB units less one"
  (declare (type sdcard c))
  (let* ((csize (- (floor (sd-blocks c) 1024) 1))
         ;; 127:126 CSD_STRUCTURE 1; 119:112 TAAC 0Eh; 111:104 NSAC 0; 103:96 TRAN_SPEED 32h (25 MHz)
         (w3 (logior (ash 1 30) (ash #x0E 16) (ash #x00 8) #x32))
         ;; 95:84 CCC 5B5h; 83:80 READ_BL_LEN 9; 69:64 C_SIZE 21:16
         (w2 (logior (ash #x5B5 20) (ash 9 16) (ldb (byte 6 16) csize)))
         ;; 63:48 C_SIZE 15:0; 46 ERASE_BLK_EN 1; 45:39 SECTOR_SIZE 7Fh; 38:32 WP_GRP_SIZE 0
         (w1 (logior (ash (ldb (byte 16 0) csize) 16) (ash 1 14) (ash #x7F 7)))
         ;; 28:26 R2W_FACTOR 2; 25:22 WRITE_BL_LEN 9; 7:1 CRC 0, 0:0 1
         (w0 (logior (ash 2 26) (ash 9 22) 1)))
    (sd-set-r2 c w3 w2 w1 w0)))

(defun sd-set-r2 (c w3 w2 w1 w0)
  "RESP words 0-3 from register bits 127:0 (words W3 high ... W0 low): bits 127:8, shifted down by 8"
  (declare (type sdcard c) (type u32 w3 w2 w1 w0))
  (setf (aref (sd-resp c) 0) (wrap 32 (logior (ash w0 -8) (ash w1 24)))
        (aref (sd-resp c) 1) (wrap 32 (logior (ash w1 -8) (ash w2 24)))
        (aref (sd-resp c) 2) (wrap 32 (logior (ash w2 -8) (ash w3 24)))
        (aref (sd-resp c) 3) (ash w3 -8))
  nil)

(defun sd-buf-clear (c n)
  (declare (type sdcard c) (type u32 n))
  (dotimes (i 512) (setf (aref (sd-buf c) i) 0))
  (setf (sd-buflen c) n (sd-src c) +sd-src-buf+)
  nil)

(defun sd-scr (c)
  "the SCR (the SD Physical Layer spec 5.6), 8 bytes most significant first: SCR_STRUCTURE 0, SD_SPEC 2, SD_SECURITY 3
   (SDHC), SD_BUS_WIDTHS 1 and 4 lines, SD_SPEC3 1, no CMD20/23/48 support bits but CMD23's"
  (declare (type sdcard c))
  (sd-buf-clear c 8)
  (setf (aref (sd-buf c) 0) #x02 (aref (sd-buf c) 1) #x35 (aref (sd-buf c) 2) #x80 (aref (sd-buf c) 3) #x02)
  nil)

(defun sd-put-bits (c pos width v)
  "V into bits POS+WIDTH-1:POS of the 512-bit block in BUF (byte 0 holds bits 511:504)"
  (declare (type sdcard c) (type u32 pos width v))
  (dotimes (k width)
    (let* ((bit (+ pos k)) (byte (- 63 (floor bit 8))) (sh (mod bit 8)))
      (when (logbitp k v)
        (setf (aref (sd-buf c) byte) (logior (aref (sd-buf c) byte) (ash 1 sh))))))
  nil)

(defun sd-ssr (c)
  "the SD status (the SD Physical Layer spec 4.10.2), 64 bytes: DAT_BUS_WIDTH, SPEED_CLASS 4 (class 10), AU_SIZE 9
   (4 MiB), UHS_SPEED_GRADE 1"
  (declare (type sdcard c))
  (sd-buf-clear c 64)
  (sd-put-bits c 510 2 (if (= (sd-width c) 4) 2 0))
  (sd-put-bits c 440 8 4)
  (sd-put-bits c 428 4 9)
  (sd-put-bits c 396 4 1)
  nil)

(defun sd-switch (c arg)
  "CMD6 (the SD Physical Layer spec 4.3.10): the 64-byte switch status for the functions ARG asks of each group;
   mode 1 (ARG bit 31) also switches. Group 1 (access mode) has SDR12, SDR25, SDR50, SDR104 and
   DDR50 (0-4), the last three only at 1.8 V; the other groups function 0 only"
  (declare (type sdcard c) (type u32 arg))
  (sd-buf-clear c 64)
  (sd-put-bits c 496 16 200)                              ; maximum current: 200 mA
  (sd-put-bits c 400 16 (if (/= (sd-v18 c) 0) #x1F #x03))  ; group 1's functions
  (dotimes (g 5) (sd-put-bits c (+ 416 (* 16 g)) 16 1))   ; groups 2-6: function 0
  (let ((want (ldb (byte 4 0) arg)) (supported (if (/= (sd-v18 c) 0) #x1F #x03)))
    (let ((got (cond ((= want #xF) (sd-access c))
                     ((and (< want 5) (logbitp want supported)) want)
                     (t #xF))))
      (sd-put-bits c 376 4 got)
      (when (and (logbitp 31 arg) (/= got #xF)) (setf (sd-access c) got))))
  (dotimes (g 5)                                          ; groups 2-6: what they have, function 0
    (let ((want (ldb (byte 4 (* 4 (+ g 1))) arg)))
      (sd-put-bits c (+ 380 (* 4 g)) 4 (if (or (= want 0) (= want #xF)) 0 #xF))))
  (sd-put-bits c 368 8 1)                                 ; data structure version 1
  nil)

;;; ---- commands ----------------------------------------------------------------------------------

(defun sd-r1 (c)
  (declare (type sdcard c))
  (setf (aref (sd-resp c) 0) (sd-status c))
  +sd-rsp-48+)

(defun sd-illegal (c)
  "a command the card does not take now: no response, ILLEGAL_COMMAND in the next status past idle"
  (declare (type sdcard c))
  (unless (= (sd-state c) +sd-idle+)
    (setf (sd-errors c) (logior (sd-errors c) +r1-illegal+)))
  +sd-rsp-none+)

(defun sd-read-start (c arg n)
  "the blocks from ARG (a block address: the card is SDHC), N of them (#xFFFFFFFF until CMD12)"
  (declare (type sdcard c) (type u32 arg n))
  (if (>= arg (sd-part-blocks c))
      (progn (setf (sd-errors c) (logior (sd-errors c) +r1-out-of-range+)) (sd-r1 c))
      (let ((r (sd-r1 c)))
        (setf (sd-addr c) arg (sd-left c) n (sd-src c) +sd-src-blocks+ (sd-state c) +sd-data+)
        r)))

(defun sd-command (c cmd arg)
  "the card takes command CMD (an ACMD after CMD55) with argument ARG -> +SD-RSP-...+; the response
   in SD-RESP, a data source set up for a data command"
  (declare (type sdcard c) (type u32 cmd arg))
  (cond
    ((not (sd-present-p c)) +sd-rsp-none+)
    ((/= (sd-io c) 0) (sdio-command c cmd arg))
    (t
      (let ((st (sd-state c)))
        (if (= (sd-app c) 1)
            ;; an ACMD: APP_CMD stays set in its own R1, then clears
            (let ((r (sd-acmd c cmd arg st)))
              (setf (sd-app c) 0)
              r)
            (if (= (sd-mmc c) 1) (sd-mmc-cmd c cmd arg st) (sd-cmd c cmd arg st)))))))

(defun sd-acmd (c cmd arg st)
  (declare (type sdcard c) (type u32 cmd arg st))
  (cond ((= cmd 6) (if (= st +sd-tran+)
                       (progn (setf (sd-width c) (if (= (logand arg 3) 2) 4 1)) (sd-r1 c))
                       (sd-illegal c)))
        ((= cmd 13) (if (= st +sd-tran+) (let ((r (sd-r1 c))) (sd-ssr c) r) (sd-illegal c)))
        ((= cmd 41)
         (if (/= st +sd-idle+)
             (sd-illegal c)
             (progn
               ;; the first ACMD41 with a voltage window and HCS (bit 30: the host takes a
               ;; block-addressed card) finishes the power-up at once; without HCS the card
               ;; stays busy
               (when (and (/= (logand arg +sd-ocr-window+) 0) (logbitp 30 arg))
                 (setf (sd-ocr c) (logior +sd-ocr-busy+ +sd-ocr-window+ +sd-ocr-ccs+
                                          (if (logbitp 24 arg) +sd-ocr-s18+ 0))
                       (sd-state c) +sd-ready+))
               (setf (aref (sd-resp c) 0) (if (= (sd-ocr c) 0) +sd-ocr-window+ (sd-ocr c)))
               +sd-rsp-48+)))
        ((= cmd 42) (if (= st +sd-tran+) (sd-r1 c) (sd-illegal c)))
        ((= cmd 51) (if (= st +sd-tran+) (let ((r (sd-r1 c))) (sd-scr c) r) (sd-illegal c)))
        ;; any other ACMD is the command of its number
        (t (sd-cmd c cmd arg st))))

(defun sd-cmd (c cmd arg st)
  (declare (type sdcard c) (type u32 cmd arg st))
  (cond ((= cmd 0) (sd-power-up c) +sd-rsp-none+)
        ((= cmd 2) (if (= st +sd-ready+)
                       (progn (setf (sd-state c) +sd-ident+) (sd-cid c) +sd-rsp-136+)
                       (sd-illegal c)))
        ((= cmd 3) (if (or (= st +sd-ident+) (= st +sd-stby+))
                       (progn
                         (setf (sd-rca c) (if (= (sd-rca c) 0) #xAAAA (wrap 16 (+ (sd-rca c) 1)))
                               (sd-state c) +sd-stby+)
                         ;; R6: RCA, then status bits 23, 22, 19, 12:0
                         (let ((s (sd-status c)))
                           (setf (aref (sd-resp c) 0)
                                 (logior (ash (sd-rca c) 16) (ash (ldb (byte 2 22) s) 14)
                                         (ash (ldb (byte 1 19) s) 13) (ldb (byte 13 0) s))))
                         +sd-rsp-48+)
                       (sd-illegal c)))
        ((= cmd 6) (if (= st +sd-tran+) (let ((r (sd-r1 c))) (sd-switch c arg) r) (sd-illegal c)))
        ((= cmd 7) (cond ((= (ldb (byte 16 16) arg) (sd-rca c))
                          (if (or (= st +sd-stby+) (= st +sd-tran+))
                              (let ((r (sd-r1 c))) (setf (sd-state c) +sd-tran+) r)
                              (sd-illegal c)))
                         ;; another card selected: this one leaves tran, without a response
                         (t (when (= st +sd-tran+) (setf (sd-state c) +sd-stby+)) +sd-rsp-none+)))
        ((= cmd 8) (if (= st +sd-idle+)
                       (progn (setf (aref (sd-resp c) 0) (logand arg #xFFF)) +sd-rsp-48+)
                       (sd-illegal c)))
        ((= cmd 9) (if (and (= st +sd-stby+) (= (ldb (byte 16 16) arg) (sd-rca c)))
                       (progn (sd-csd c) +sd-rsp-136+)
                       (sd-illegal c)))
        ((= cmd 10) (if (and (= st +sd-stby+) (= (ldb (byte 16 16) arg) (sd-rca c)))
                        (progn (sd-cid c) +sd-rsp-136+)
                        (sd-illegal c)))
        ((= cmd 11) (if (and (= st +sd-ready+) (/= (logand (sd-ocr c) +sd-ocr-s18+) 0))
                        (progn (setf (sd-v18 c) 1) (sd-r1 c))
                        (sd-illegal c)))
        ((= cmd 12) (if (or (= st +sd-data+) (= st +sd-rcv+))
                        (progn (setf (sd-state c) +sd-tran+ (sd-src c) +sd-src-none+ (sd-left c) 0)
                               (sd-r1 c))
                        (sd-illegal c)))
        ((= cmd 13) (if (= (ldb (byte 16 16) arg) (sd-rca c)) (sd-r1 c) +sd-rsp-none+))
        ((= cmd 16) (if (= st +sd-tran+) (sd-r1 c) (sd-illegal c)))   ; SDHC: always 512
        ((= cmd 17) (if (= st +sd-tran+) (sd-read-start c arg 1) (sd-illegal c)))
        ((= cmd 18) (if (= st +sd-tran+)
                        (let ((n (if (= (sd-count c) 0) #xFFFFFFFF (sd-count c))))
                          (setf (sd-count c) 0)
                          (sd-read-start c arg n))
                        (sd-illegal c)))
        ((= cmd 19) (if (= st +sd-tran+)
                        (let ((r (sd-r1 c))) (sd-buf-clear c 64) r)
                        (sd-illegal c)))
        ((= cmd 23) (if (= st +sd-tran+) (progn (setf (sd-count c) arg) (sd-r1 c)) (sd-illegal c)))
        ((or (= cmd 24) (= cmd 25))
         (cond ((/= st +sd-tran+) (sd-illegal c))
               ((not (blk-writable-p (sd-med c)))
                (unless (logbitp 0 (sd-said c))
                  (setf (sd-said c) (logior (sd-said c) 1))
                  (say 0 "sdcard: writes refused: the card has no write overlay"))
                (setf (sd-errors c) (logior (sd-errors c) +r1-wp-violation+))
                (sd-r1 c))
               ((>= arg (sd-part-blocks c))
                (setf (sd-errors c) (logior (sd-errors c) +r1-out-of-range+))
                (sd-r1 c))
               (t (let ((r (sd-r1 c))
                        (n (if (= cmd 24) 1 (if (= (sd-count c) 0) #xFFFFFFFF (sd-count c)))))
                    (setf (sd-count c) 0 (sd-addr c) arg (sd-left c) n (sd-src c) +sd-src-write+
                          (sd-state c) +sd-rcv+)
                    r))))
        ((= cmd 55) (if (or (= (sd-state c) +sd-idle+) (= (ldb (byte 16 16) arg) (sd-rca c)))
                        (progn (setf (sd-app c) 1) (sd-r1 c))
                        +sd-rsp-none+))
        (t (sd-illegal c))))

;;; ---- data ----------------------------------------------------------------------------------------

(defun sd-data-size (c)
  "the bytes of the next block the card sends: 512, a register's length, or 0 when it sends nothing"
  (declare (type sdcard c))
  (cond ((= (sd-src c) +sd-src-buf+) (sd-buflen c))
        ((>= (sd-src c) +sd-src-io-read+) (sd-io-size c))
        ((and (or (= (sd-src c) +sd-src-blocks+) (= (sd-src c) +sd-src-write+)) (/= (sd-left c) 0)) 512)
        (t 0)))

(defun sd-data-read (c ea)
  "the card's next block to the flat space at EA -> the bytes moved (0: it had none)"
  (declare (type sdcard c) (type u32 ea))
  (cond ((= (sd-src c) +sd-src-io-read+) (sdio-chunk c ea 0))
        ((= (sd-src c) +sd-src-buf+)
         (let ((n (sd-buflen c)))
           (dotimes (i n) (mem-write 8 (+ ea i) (aref (sd-buf c) i)))
           (setf (sd-src c) +sd-src-none+)
           n))
        ((and (= (sd-src c) +sd-src-blocks+) (/= (sd-left c) 0))
         (progn
           (sd-block-read c (sd-addr c) ea)
           (setf (sd-addr c) (+ (sd-addr c) 1))
           (when (/= (sd-left c) #xFFFFFFFF) (setf (sd-left c) (- (sd-left c) 1)))
           (when (= (sd-left c) 0) (setf (sd-src c) +sd-src-none+ (sd-state c) +sd-tran+))
           (when (and (/= (sd-left c) 0) (>= (sd-addr c) (sd-part-blocks c)))
             (setf (sd-errors c) (logior (sd-errors c) +r1-out-of-range+)
                   (sd-src c) +sd-src-none+ (sd-state c) +sd-tran+))
           512))
        (t 0)))

(defun sd-data-write (c ea)
  "the host's next block at flat EA to the card -> its bytes, 512 of a memory card, or 0 when the card takes none"
  (declare (type sdcard c) (type u32 ea))
  (when (= (sd-src c) +sd-src-io-write+) (return-from sd-data-write (sdio-chunk c ea 1)))
  (if (and (= (sd-src c) +sd-src-write+) (/= (sd-left c) 0))
      (progn
        (sd-block-write c (sd-addr c) ea)
        (setf (sd-addr c) (+ (sd-addr c) 1))
        (when (/= (sd-left c) #xFFFFFFFF) (setf (sd-left c) (- (sd-left c) 1)))
        (when (= (sd-left c) 0) (setf (sd-src c) +sd-src-none+ (sd-state c) +sd-tran+))
        (when (and (/= (sd-left c) 0) (>= (sd-addr c) (sd-part-blocks c)))
          (setf (sd-errors c) (logior (sd-errors c) +r1-out-of-range+)
                (sd-src c) +sd-src-none+ (sd-state c) +sd-tran+))
        512)
      0))
;;; ---- the eMMC ------------------------------------------------------------------------------------

(defun sd-mmc-ext-csd (c)
  "the EXT_CSD at power on (the header): SEC_COUNT the user area's blocks"
  (declare (type sdcard c))
  (let ((e (sd-ext c)))
    (dotimes (i 512) (setf (aref e i) 0))
    (dotimes (i 4) (setf (aref e (+ 212 i)) (ldb (byte 8 (* 8 i)) (sd-blocks c))))
    (setf (aref e 192) 8            ; EXT_CSD_REV: 5.1
          (aref e 194) 2            ; CSD_STRUCTURE
          (aref e 196) #x17         ; DEVICE_TYPE: HS26, HS52, DDR52 1.8/3 V, HS200 1.8 V
          (aref e 226) 32           ; BOOT_SIZE_MULT: 32 x 128 KiB
          (aref e 160) 7            ; PARTITIONING_SUPPORT
          (aref e 175) 1            ; ERASE_GROUP_DEF
          (aref e 221) 1 (aref e 222) 1 (aref e 224) 1   ; HC_WP_GRP_SIZE, REL_WR_SEC_C, HC_ERASE_GRP_SIZE
          (aref e 232) 1            ; TRIM_MULT
          (aref e 267) 1 (aref e 268) 1 (aref e 269) 1   ; the life time estimates and PRE_EOL_INFO: new
          (aref e 503) 1 (aref e 504) 1))                ; S_CMD_SET
  nil)

(defun sd-mmc-power-up (c)
  (declare (type sdcard c))
  (sd-power-up c)
  (setf (sd-part c) 0)
  (sd-mmc-ext-csd c)
  nil)

(defun sd-mmc-share (m c sector)
  "eMMC M: the window at SECTOR of card C's image (its backing image and overlay shared), the user area to
   the image's end -> 1, 0 when C has no image or the window does not fit"
  (declare (type sdcard m c) (type u64 sector))
  (if (or (not (sd-present-p c)) (> (+ sector (* 2 +mmc-boot-blocks+) 1) (floor (sd-bytes c) 512)))
      0
      (progn
        (blk-share (sd-med m) (sd-med c))
        (setf (sd-mmc m) 1 (sd-window m) sector
              (sd-blocks m) (- (floor (sd-bytes c) 512) sector (* 2 +mmc-boot-blocks+)))   ; the image's, not
                                                                                       ; the card's CSD capacity
        (sd-mmc-power-up m)
        1)))

(defun sd-mmc-insert (m path len)
  "eMMC M: the host file named by the LEN bytes at flat PATH as its image (BOOT0, BOOT1, the user area) -> 1,
   0 when it cannot be opened or is too small"
  (declare (type sdcard m) (type u32 path len))
  (if (= (sd-insert m path len) 0)
      0
      (if (<= (floor (sd-bytes m) 512) (* 2 +mmc-boot-blocks+))
          (progn (blk-close (sd-med m)) 0)
          (progn
            (setf (sd-mmc m) 1 (sd-window m) 0 (sd-blocks m) (- (floor (sd-bytes m) 512) (* 2 +mmc-boot-blocks+)))
            (sd-mmc-power-up m)
            1))))

(defun sd-mmc-csd (c)
  "an MMC CSD: CSD_STRUCTURE 3, SPEC_VERS 4, TRAN_SPEED 32h, READ_BL_LEN 9, C_SIZE FFFh (the EXT_CSD's SEC_COUNT
   holds the capacity), WRITE_BL_LEN 9"
  (declare (type sdcard c))
  (sd-set-r2 c (logior (ash 3 30) (ash 4 26) (ash #x0E 16) #x32)
             (logior (ash #x8F5 20) (ash 9 16) #x3FF)       ; CCC, READ_BL_LEN, C_SIZE 11:2
             (logior (ash 3 30) (ash 7 15) (ash #x1F 10))   ; C_SIZE 1:0, C_SIZE_MULT 7, ERASE_GRP_SIZE
             (logior (ash 2 26) (ash 9 22) 1)))

(defun sd-mmc-switch (c arg)
  "CMD6's write to the EXT_CSD: ARG's access 25:24 (1 set bits, 2 clear, 3 write), byte 23:16, value 15:8"
  (declare (type sdcard c) (type u32 arg))
  (let* ((acc (ldb (byte 2 24) arg)) (i (ldb (byte 8 16) arg)) (v (ldb (byte 8 8) arg))
         (old (aref (sd-ext c) i))
         (new (case acc (1 (logior old v)) (2 (logand old (logxor v #xFF))) (3 v) (t old))))
    (if (and (= i 179) (> (logand new 7) 2))
        (setf (sd-errors c) (logior (sd-errors c) #x80))   ; SWITCH_ERROR: RPMB and GP are not there
        (progn
          (setf (aref (sd-ext c) i) new)
          (when (= i 179) (setf (sd-part c) (logand new 7))))))
  nil)

(defun sd-mmc-boot-start (c)
  "enter JEDEC eMMC alternative boot-stream mode when EXT_CSD[179] bits [5:3] select BOOT0 (1), BOOT1 (2), or user area (7)"
  (declare (type sdcard c))
  (let ((boot-en (ldb (byte 3 3) (aref (sd-ext c) 179))))
    (cond ((or (= boot-en 1) (= boot-en 2) (= boot-en 7))
           (sd-power-up c)
           (setf (sd-boot c) 1
                 (sd-part c) (if (= boot-en 7) 0 boot-en)
                 (sd-addr c) 0
                 (sd-left c) (if (= boot-en 7) (sd-blocks c) +mmc-boot-blocks+)
                 (sd-src c) +sd-src-blocks+
                 (sd-state c) +sd-data+))
          (t (sd-mmc-power-up c))))
  nil)

(defun sd-mmc-cmd (c cmd arg st)
  (declare (type sdcard c) (type u32 cmd arg st))
  (cond ((= cmd 0)
         (cond ((= arg #xFFFFFFFA) (sd-mmc-boot-start c))
               ((= arg #xF0F0F0F0) (sd-mmc-power-up c))
               (t (sd-mmc-power-up c)))
         +sd-rsp-none+)
        ((= cmd 1) (if (or (= st +sd-idle+) (= st +sd-ready+))
                       (progn (setf (sd-ocr c) (logior +sd-ocr-busy+ (ash 2 29) #x00FF8080) (sd-state c) +sd-ready+)
                              (setf (aref (sd-resp c) 0) (sd-ocr c))
                              +sd-rsp-48+)
                       (sd-illegal c)))
        ((= cmd 3) (if (or (= st +sd-ident+) (= st +sd-stby+))
                       (progn (setf (sd-rca c) (ldb (byte 16 16) arg) (sd-state c) +sd-stby+) (sd-r1 c))
                       (sd-illegal c)))
        ;; R1b answers before the switch: its SWITCH_ERROR is in the next status (CMD13)
        ((= cmd 6) (if (= st +sd-tran+) (let ((r (sd-r1 c))) (sd-mmc-switch c arg) r) (sd-illegal c)))
        ((= cmd 8) (if (= st +sd-tran+)
                       (let ((r (sd-r1 c)))
                         (sd-buf-clear c 512)
                         (dotimes (i 512) (setf (aref (sd-buf c) i) (aref (sd-ext c) i)))
                         r)
                       (sd-illegal c)))
        ((= cmd 9) (if (and (= st +sd-stby+) (= (ldb (byte 16 16) arg) (sd-rca c)))
                       (progn (sd-mmc-csd c) +sd-rsp-136+)
                       (sd-illegal c)))
        ((= cmd 11) (sd-illegal c))
        ((= cmd 19) (sd-illegal c))
        ((= cmd 21) (if (= st +sd-tran+) (let ((r (sd-r1 c))) (sd-buf-clear c 128) r) (sd-illegal c)))
        ((= cmd 23) (if (= st +sd-tran+) (progn (setf (sd-count c) (ldb (byte 16 0) arg)) (sd-r1 c)) (sd-illegal c)))
        ((or (= cmd 35) (= cmd 36) (= cmd 38)) (if (= st +sd-tran+) (sd-r1 c) (sd-illegal c)))
        ((= cmd 55) (sd-illegal c))
        (t (sd-cmd c cmd arg st))))
