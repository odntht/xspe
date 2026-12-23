;;;; sdhci.lisp - an SD host controller of the standard register set: commands, responses, SDMA, ADMA2, tuning, interrupts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SD Host Controller Standard (*unverified*: from memory of it, checked
;;;; against [HEKATE] bdk/storage/sdmmc_driver.c and sdmmc_t210.h): the registers 00h-FFh every
;;;; such controller has (a vendor's own come after: Tegra's SDMMC derives
;;;; from this one and adds 100h-1FFh), driving one card (src/dev/storage/sdcard).
;;;;
;;;;   00h  SDMA system address (version 3), argument 2
;;;;   04h  block size (11:0; 14:12 the SDMA boundary, 4 KiB << n), 06h block count
;;;;   08h  argument
;;;;   0Ch  transfer mode: DMA (0), block count enable (1), auto command
;;;;        (3:2, 01b CMD12), read (4), multiple blocks (5)
;;;;   0Eh  command: response type (1:0: none, 136 bits, 48, 48 with
;;;;        busy), data present (5), type (7:6), index (13:8); writing its
;;;;        upper byte sends the command
;;;;   10h  the response, 4 words
;;;;   24h  present state (read only, below)
;;;;   28h  host control 1: 4-bit bus (1), high speed (2), DMA select (4:3:
;;;;        00b SDMA, 10b ADMA2 32-bit, 11b ADMA2 64-bit); 29h power
;;;;        control: bus power (0), voltage (3:1)
;;;;   2Ch  clock control: internal clock enable (0), stable (1, read
;;;;        only), SD clock enable (2); 2Eh timeout; 2Fh software reset: all
;;;;        (0), CMD line (1), DAT line (2), each clearing itself
;;;;   30h  normal interrupt status: command complete (0), transfer
;;;;        complete (1), DMA (3), buffer read ready (5), error (15, the OR
;;;;        of the error status); 32h error status: command timeout (0),
;;;;        data timeout (4), ADMA (9); both write-one-to-clear
;;;;   34h, 36h  status enables: a status bit latches only when enabled
;;;;   38h, 3Ah  signal enables: the interrupt line
;;;;   3Eh  host control 2: UHS mode (2:0), 1.8 V signalling (3), execute
;;;;        tuning (6), sampling clock select (7), version 4 enable (12),
;;;;        64-bit addressing (13)
;;;;   40h, 44h  capabilities, 48h maximum current (the derived controller's)
;;;;   58h, 5Ch  ADMA system address (in version 4 also SDMA's)
;;;;   FEh  host controller version (the derived controller's)
;;;;
;;;; Present state: no command or data line is ever inhibited but by a
;;;; transfer stopped at an SDMA boundary; card inserted (16), stable (17)
;;;; and its detect pin (18) when a card is there; write enabled (19); the
;;;; DAT lines (23:20) and the CMD line (24) high while the card is powered.
;;;;
;;;; A command goes to the card when the card has bus power and the SD
;;;; clock, else it times out; a command the card does not answer times out
;;;; unless it expects no response. A data command moves its blocks at
;;;; once, the card's into memory for a read, memory's to the card for a
;;;; write (the card's write overlay, src/dev/storage/sdcard), by SDMA (stopping at each boundary until
;;;; the address register is written again, with the DMA interrupt) or by
;;;; ADMA2 descriptors (valid 0, end 1, interrupt 2, action 5:4: nop,
;;;; transfer, link); the block count counts down; transfer complete ends
;;;; it, after CMD12 when the transfer mode asks for it (its response in
;;;; RESP word 3). The tuning command (CMD19, CMD21) with execute tuning
;;;; set reads one tuning block: buffer read ready, execute tuning cleared,
;;;; the sampling clock selected. A write the card refuses (no overlay) has
;;;; a data timeout; without DMA the data goes through the buffer data port
;;;; (20h) by way of STAGE, a block at a time: a read with BUFFER_READ_ENABLE /
;;;; BUFFER_READ_READY, a write with BUFFER_WRITE_ENABLE / BUFFER_WRITE_READY. A
;;;; write whose block size is not the card's has a data timeout.
;;;;
;;;; The memory is the wide space, or the flat one where a machine sets SDHCI-FLAT: SDMA alone there, ADMA is refused, said
;;;; once, with an ADMA error.

(in-package :dev.storage.sdhci)

(defconstant +int-cmd+ #x0001)
(defconstant +int-xfer+ #x0002)
(defconstant +int-dma+ #x0008)
(defconstant +int-buf-wr+ #x0010)
(defconstant +int-buf-rd+ #x0020)
(defconstant +int-error+ #x8000)
(defconstant +err-cmd-timeout+ #x0001)
(defconstant +err-data-timeout+ #x0010)
(defconstant +err-adma+ #x0200)

(defstruct (sdhci (:include dev) (:conc-name sdhci-))
  (card (make-sdcard) :type sdcard)
  (stage 0 :type (unsigned-byte 32))       ; a flat 512-byte block buffer, from SDHCI-ATTACH
  (paused 0 :type (unsigned-byte 32))      ; 1: an SDMA transfer stopped at a boundary
  (left 0 :type (unsigned-byte 32))        ; its blocks still to move
  (addr 0 :type (unsigned-byte 64))        ; its next address
  (pio-left 0 :type (unsigned-byte 32))    ; PIO read blocks still to move (including current)
  (pio-off 0 :type (unsigned-byte 32))     ; byte offset into STAGE for current PIO read block
  (pio-len 0 :type (unsigned-byte 32))     ; valid bytes in STAGE for current PIO read block (0 = idle)
  (pio-out 0 :type (unsigned-byte 32))     ; the bytes of a PIO write's block that STAGE waits for (0 = none)
  (client 0 :type (unsigned-byte 32))      ; the machine's name of it as a DMA client (SDHCI-IOVA), 0 none
  (flat 0 :type (unsigned-byte 32))        ; 1: the machine's memory is the flat space and not the wide one
  (vpage 0 :type (unsigned-byte 64))       ; the last 4 KiB page translated, all ones none
  (ppage 0 :type (unsigned-byte 64)))      ; its physical page

(defmacro sdhci-r (h off) `(dev-reg ,h ,off))

;;; ---- DMA addresses ------------------------------------------------------------------------
;;; The addresses the controller puts on the bus are the machine's to
;;; translate (an IOMMU: the T210's SMMU, src/sys/nx/soc). SDHCI-IOVA is
;;; declared notinline so a machine defines it again: here an address is
;;; physical. SDHCI-PA keeps the last page's translation for one transfer.

(declaim (notinline sdhci-iova))

(defun sdhci-iova (h a)
  "the physical address of the controller's bus address A"
  (declare (type sdhci h) (type u64 a) (ignore h))
  a)

(defun sdhci-pa (h a)
  (declare (type sdhci h) (type u64 a))
  (let ((vp (ash a -12)))
    (when (/= vp (sdhci-vpage h))
      (setf (sdhci-vpage h) vp (sdhci-ppage h) (ash (sdhci-iova h (ash vp 12)) -12)))
    (logior (ash (sdhci-ppage h) 12) (logand a #xFFF))))

(defun sdhci-new-transfer (h)
  "a transfer starts: the translations taken again (the machine may have changed its tables)"
  (declare (type sdhci h))
  (setf (sdhci-vpage h) #xFFFFFFFFFFFFFFFF)
  nil)

(defun sdhci-to-flat (h a ea n)
  (declare (type sdhci h) (type u64 a) (type u32 ea n))
  (if (= (sdhci-flat h) 1)
      (dotimes (i n) (mem-write 8 (+ ea i) (mem-read 8 (wrap 32 (sdhci-pa h (+ a i))))))
      (dotimes (i n) (mem-write 8 (+ ea i) (dev-dma-read8 (sdhci-pa h (+ a i))))))
  nil)

(defun sdhci-from-flat (h a ea n)
  (declare (type sdhci h) (type u64 a) (type u32 ea n))
  (if (= (sdhci-flat h) 1)
      (dotimes (i n) (mem-write 8 (wrap 32 (sdhci-pa h (+ a i))) (mem-read 8 (+ ea i))))
      (dotimes (i n) (dev-dma-write8 (sdhci-pa h (+ a i)) (mem-read 8 (+ ea i)))))
  nil)

(defun sdhci-attach (h)
  "the controller's block buffer: once, before its first command"
  (declare (type sdhci h))
  (setf (sdhci-stage h) (stage-alloc 512))
  nil)

;;; ---- interrupts --------------------------------------------------------------------------------

(defun sdhci-update-irq (h)
  (declare (type sdhci h))
  (let* ((st (sdhci-r h #x30)) (err (ldb (byte 16 16) st))
         (nor (logior (logand st #x7FFF) (if (/= err 0) +int-error+ 0))))
    (setf (sdhci-r h #x30) (logior nor (ash err 16)))
    (setf (dev-irq h) (if (/= 0 (logand (logior nor (ash err 16)) (sdhci-r h #x38))) 1 0)))
  nil)

(defun sdhci-raise (h bits)
  "normal interrupt status BITS, those enabled latched"
  (declare (type sdhci h) (type u32 bits))
  (setf (sdhci-r h #x30) (logior (sdhci-r h #x30) (logand bits (sdhci-r h #x34) #x7FFF)))
  (sdhci-update-irq h))

(defun sdhci-error (h bits)
  "error status BITS, those enabled latched"
  (declare (type sdhci h) (type u32 bits))
  (setf (sdhci-r h #x30) (logior (sdhci-r h #x30) (ash (logand bits (ldb (byte 16 16) (sdhci-r h #x34))) 16)))
  (sdhci-update-irq h))

;;; ---- the fields ----------------------------------------------------------------------------------

(defun sdhci-v4-p (h) (declare (type sdhci h)) (logbitp 28 (sdhci-r h #x3C)))
(defun sdhci-64-p (h) (declare (type sdhci h)) (logbitp 29 (sdhci-r h #x3C)))
(defun sdhci-blksize (h) (declare (type sdhci h)) (ldb (byte 12 0) (sdhci-r h #x04)))
(defun sdhci-blkcnt (h) (declare (type sdhci h)) (ldb (byte 16 16) (sdhci-r h #x04)))

(defun sdhci-dma-addr (h)
  "the DMA address: SDMA's register in version 3, the ADMA system address in version 4 or for ADMA2"
  (declare (type sdhci h))
  (if (and (not (sdhci-v4-p h)) (= (ldb (byte 2 3) (sdhci-r h #x28)) 0))
      (sdhci-r h #x00)
      (logior (sdhci-r h #x58) (if (sdhci-64-p h) (ash (sdhci-r h #x5C) 32) 0))))

(defun sdhci-set-dma-addr (h a)
  (declare (type sdhci h) (type u64 a))
  (if (sdhci-v4-p h)
      (setf (sdhci-r h #x58) (ldb (byte 32 0) a) (sdhci-r h #x5C) (if (sdhci-64-p h) (ldb (byte 32 32) a) 0))
      (setf (sdhci-r h #x00) (ldb (byte 32 0) a)))
  nil)

(defun sdhci-powered-p (h)
  (declare (type sdhci h))
  (and (logbitp 8 (sdhci-r h #x28)) (sd-present-p (sdhci-card h))))

(defun sdhci-check-v18 (h)
  "complete CMD11 1.8 V switch once 1.8 V signalling and the SD clock are both enabled"
  (declare (type sdhci h))
  (let ((card (sdhci-card h)))
    (when (and (= (sd-v18 card) 1) (logbitp 2 (sdhci-r h #x2C)) (logbitp 19 (sdhci-r h #x3C)))
      (setf (sd-v18 card) 2)))
  nil)

(defun sdhci-present (h)
  "the present state register"
  (declare (type sdhci h))
  (let* ((card (sdhci-card h))
         (present (sd-present-p card))
         (busy (sdhci-paused h))
         (pio-rd (and (> (sdhci-pio-len h) 0) (< (sdhci-pio-off h) (sdhci-pio-len h))))
         (pio-wr (> (sdhci-pio-out h) 0))
         ;; SDHCI 3.0 3.6.1: during CMD11 switch (sd-v18 = 1) DAT[3:0]/CMD drop low until 1.8 V + SD clock
         (lines (and (sdhci-powered-p h)
                     (not (and (= (sd-v18 card) 1)
                               (or (not (logbitp 2 (sdhci-r h #x2C)))
                                   (not (logbitp 19 (sdhci-r h #x3C)))))))))
    (logior (if (or (= busy 1) pio-rd pio-wr) #x6 0)
            (if pio-rd #xA00 0)
            (if pio-wr #x500 0)          ; a write goes on, and the port takes its data
            (if present #x70000 0)
            #x80000
            (if lines #x1F00000 0))))

;;; ---- data ----------------------------------------------------------------------------------------

(defun sdhci-block-count (h)
  "the blocks a data command moves: the block count when enabled for a multiple-block transfer, else 1"
  (declare (type sdhci h))
  (let ((mode (ldb (byte 16 0) (sdhci-r h #x0C))))
    (if (and (logbitp 5 mode) (logbitp 1 mode)) (sdhci-blkcnt h) 1)))

(defun sdhci-count-down (h)
  (declare (type sdhci h))
  (when (logbitp 1 (sdhci-r h #x0C))
    (setf (sdhci-r h #x04) (logior (ldb (byte 16 0) (sdhci-r h #x04)) (ash (wrap 16 (- (sdhci-blkcnt h) 1)) 16))))
  nil)

(defun sdhci-finish (h)
  "the transfer done: the auto CMD12 the transfer mode asks for, then transfer complete"
  (declare (type sdhci h))
  (setf (sdhci-paused h) 0 (sdhci-left h) 0
        (sdhci-pio-left h) 0 (sdhci-pio-off h) 0 (sdhci-pio-len h) 0 (sdhci-pio-out h) 0)
  (let ((mode (ldb (byte 16 0) (sdhci-r h #x0C))) (card (sdhci-card h)))
    (when (and (logbitp 5 mode) (= (ldb (byte 2 2) mode) 1))
      (when (/= (sd-command card 12 0) +sd-rsp-none+)
        (setf (sdhci-r h #x1C) (aref (sd-resp card) 0)))))
  (sdhci-raise h +int-xfer+))

(defun sdhci-to-card-p (h)
  "the transfer moves memory to the card (the transfer mode's read bit, 4, clear)"
  (declare (type sdhci h))
  (not (logbitp 4 (sdhci-r h #x0C))))

(defun sdhci-sdma (h)
  "SDMA from the current address: blocks until the transfer ends or crosses a boundary"
  (declare (type sdhci h))
  (let* ((card (sdhci-card h)) (bs (sdhci-blksize h))
         (boundary (ash 4096 (ldb (byte 3 12) (sdhci-r h #x04)))) (stop 0))
    (sdhci-new-transfer h)
    (loop while (and (= stop 0) (> (sdhci-left h) 0)) do
      (if (= (if (sdhci-to-card-p h)
                 (progn (sdhci-to-flat h (sdhci-addr h) (sdhci-stage h) bs) (sd-data-write card (sdhci-stage h)))
                 (sd-data-read card (sdhci-stage h)))
             0)
          (progn (sdhci-error h +err-data-timeout+) (setf (sdhci-left h) 0 (sdhci-paused h) 0) (setq stop 2))
          (progn
            (unless (sdhci-to-card-p h) (sdhci-from-flat h (sdhci-addr h) (sdhci-stage h) bs))
            (setf (sdhci-addr h) (+ (sdhci-addr h) bs) (sdhci-left h) (- (sdhci-left h) 1))
            (sdhci-count-down h)
            (when (and (> (sdhci-left h) 0) (= (mod (sdhci-addr h) boundary) 0))
              (sdhci-set-dma-addr h (sdhci-addr h))
              (setf (sdhci-paused h) 1)
              (sdhci-raise h +int-dma+)
              (setq stop 1)))))
    (when (= stop 0) (sdhci-finish h)))
  nil)

(defun sdhci-adma (h)
  "ADMA2: the descriptor table at the ADMA system address, 8-byte descriptors (12 in 64-bit mode,
   16 in version 4's 64-bit mode); each transfer descriptor takes the card's bytes in order"
  (declare (type sdhci h))
  (let* ((card (sdhci-card h))
         ;; SDHCI 4.0: Host Version 4 + 64-bit Addressing uses 16-byte 64-bit ADMA2 descriptors even with DMA Select = 10b
         (wide (or (= (ldb (byte 2 3) (sdhci-r h #x28)) 3)
                   (and (sdhci-v4-p h) (sdhci-64-p h))))
         (dsize (if wide (if (sdhci-v4-p h) 16 12) 8))
         (d (sdhci-dma-addr h)) (have 0) (used 0) (done 0) (steps 0))
    (sdhci-new-transfer h)
    (loop while (= done 0) do
      (let* ((attr (dev-dma-read32 (sdhci-pa h d))) (len (ldb (byte 16 16) attr))
             (a (logior (dev-dma-read32 (sdhci-pa h (+ d 4))) (if wide (ash (dev-dma-read32 (sdhci-pa h (+ d 8))) 32) 0)))
             (act (ldb (byte 2 4) attr)) (n (if (= len 0) 65536 len)))
        (setq steps (+ steps 1))
        (cond ((or (not (logbitp 0 attr)) (> steps 65536))
               (sdhci-error h +err-adma+) (setq done 1))
              ((= act 3) (setq d a))                               ; link
              (t (when (= act 2)                                   ; transfer
                   (if (sdhci-to-card-p h)
                       ;; to the card: the bytes gathered, a block each 512
                       (dotimes (i n)
                         (mem-write 8 (+ (sdhci-stage h) used) (dev-dma-read8 (sdhci-pa h (+ a i))))
                         (setq used (+ used 1))
                         (when (= used 512)
                           (when (= (sd-data-write card (sdhci-stage h)) 0) (setq have 1))
                           (setq used 0)))
                       (dotimes (i n)
                         (when (= used have)
                           (setq have (sd-data-read card (sdhci-stage h)) used 0)
                           (when (= have 0) (setq have 1)              ; the card ran dry: zeros
                             (mem-write 8 (sdhci-stage h) 0)))
                         (dev-dma-write8 (sdhci-pa h (+ a i)) (mem-read 8 (+ (sdhci-stage h) used)))
                         (setq used (+ used 1)))))
                 (when (logbitp 2 attr) (sdhci-raise h +int-dma+))
                 (if (logbitp 1 attr) (setq done 2) (setq d (+ d dsize)))))))
    (setf (sdhci-r h #x58) (ldb (byte 32 0) d))
    (when (= done 2) (sdhci-finish h)))
  nil)

(defun sdhci-pio-fill (h)
  "load the next block from the card into STAGE for PIO read through BUFFER_DATA_PORT (20h)"
  (declare (type sdhci h))
  (let* ((bs (sdhci-blksize h))
         (n (sd-data-read (sdhci-card h) (sdhci-stage h)))
         (len (if (and (> bs 0) (< bs n)) bs n)))
    (declare (type u32 bs n len))
    (if (= len 0)
        (progn
          (setf (sdhci-pio-left h) 0 (sdhci-pio-off h) 0 (sdhci-pio-len h) 0)
          (sdhci-error h +err-data-timeout+))
        (progn
          (setf (sdhci-pio-off h) 0 (sdhci-pio-len h) len)
          (sdhci-raise h +int-buf-rd+))))
  nil)

(defun sdhci-pio-start (h)
  "start a PIO read transfer (DMA=0): load the first block and assert BUFFER_READ_READY"
  (declare (type sdhci h))
  (let ((cnt (sdhci-block-count h)))
    (declare (type u32 cnt))
    (if (= cnt 0)
        (sdhci-finish h)
        (progn
          (setf (sdhci-pio-left h) cnt (sdhci-pio-off h) 0 (sdhci-pio-len h) 0)
          (sdhci-pio-fill h))))
  nil)

(defun sdhci-pio-read (h)
  "read one 32-bit word from BUFFER_DATA_PORT (20h) during a PIO read transfer"
  (declare (type sdhci h))
  (let ((off (sdhci-pio-off h))
        (len (sdhci-pio-len h)))
    (declare (type u32 off len))
    (if (or (= len 0) (>= off len))
        0
        (let ((w (if (<= (+ off 4) len)
                     (mem-read 32 (+ (sdhci-stage h) off) :le)
                     (let ((acc 0))
                       (declare (type u32 acc))
                       (dotimes (i (- len off))
                         (setq acc (logior acc (ash (mem-read 8 (+ (sdhci-stage h) off i)) (* 8 i)))))
                       acc))))
          (declare (type u32 w))
          (setq off (+ off 4))
          (setf (sdhci-pio-off h) off)
          (when (>= off len)
            (setf (sdhci-pio-off h) 0 (sdhci-pio-len h) 0)
            (sdhci-count-down h)
            (when (> (sdhci-pio-left h) 0)
              (setf (sdhci-pio-left h) (- (sdhci-pio-left h) 1)))
            (if (> (sdhci-pio-left h) 0)
                (sdhci-pio-fill h)
                (sdhci-finish h)))
          w))))

(defun sdhci-pio-out-start (h)
  "start a PIO write (DMA=0): the port waits for the first block"
  (declare (type sdhci h))
  (let ((cnt (sdhci-block-count h)) (bs (sdhci-blksize h)))
    (declare (type u32 cnt bs))
    (cond ((= cnt 0) (sdhci-finish h))
          ((or (= bs 0) (> bs 512) (/= bs (sd-data-size (sdhci-card h)))) (sdhci-error h +err-data-timeout+))
          (t (setf (sdhci-pio-left h) cnt (sdhci-pio-off h) 0 (sdhci-pio-len h) 0 (sdhci-pio-out h) bs)
             (sdhci-raise h +int-buf-wr+))))
  nil)

(defun sdhci-pio-write (h v mask)
  "the lanes MASK selects of V through BUFFER_DATA_PORT (20h): a block that is full goes to the card"
  (declare (type sdhci h) (type u32 v mask))
  (dotimes (k 4)
    (when (and (/= (logand mask (ash #xFF (* 8 k))) 0) (< (sdhci-pio-off h) (sdhci-pio-out h)))
      (mem-write 8 (+ (sdhci-stage h) (sdhci-pio-off h)) (ldb (byte 8 (* 8 k)) v))
      (setf (sdhci-pio-off h) (+ (sdhci-pio-off h) 1))))
  (when (and (> (sdhci-pio-out h) 0) (>= (sdhci-pio-off h) (sdhci-pio-out h)))
    (setf (sdhci-pio-off h) 0)
    (if (= (sd-data-write (sdhci-card h) (sdhci-stage h)) 0)
        (progn (setf (sdhci-pio-out h) 0 (sdhci-pio-left h) 0) (sdhci-error h +err-data-timeout+))
        (progn
          (sdhci-count-down h)
          (setf (sdhci-pio-left h) (- (sdhci-pio-left h) 1))
          (if (= (sdhci-pio-left h) 0) (sdhci-finish h) (sdhci-raise h +int-buf-wr+)))))
  nil)

(defun sdhci-data (h)
  "the data phase of the command just sent"
  (declare (type sdhci h))
  (let ((mode (ldb (byte 16 0) (sdhci-r h #x0C))))
    (cond ((and (not (logbitp 4 mode)) (= (sd-data-size (sdhci-card h)) 0))
           ;; to the card, which takes nothing (writes refused): no data, the data timeout
           (sdhci-error h +err-data-timeout+))
          ((not (logbitp 0 mode))
           (if (logbitp 4 mode)
               (sdhci-pio-start h)
               (sdhci-pio-out-start h)))
          ((= (ldb (byte 2 3) (sdhci-r h #x28)) 0)
           (setf (sdhci-left h) (sdhci-block-count h) (sdhci-addr h) (sdhci-dma-addr h))
           (sdhci-sdma h))
          ((= (sdhci-flat h) 1)
           (dev-refuse h 1 "sdhci: ADMA over a memory in the flat space is not described yet")
           (sdhci-error h +err-adma+))
          (t (sdhci-adma h))))
  nil)

;;; ---- commands --------------------------------------------------------------------------------

(defun sdhci-command (h)
  "the command in 0Eh to the card: its response, then its data"
  (declare (type sdhci h))
  (let* ((w (sdhci-r h #x0C)) (idx (ldb (byte 6 24) w)) (rtype (ldb (byte 2 16) w))
         (data (logbitp 21 w)) (card (sdhci-card h)))
    (if (not (and (sdhci-powered-p h) (logbitp 2 (sdhci-r h #x2C))))
        (sdhci-error h +err-cmd-timeout+)
        (let ((r (sd-command card idx (sdhci-r h #x08))))
          (cond ((and (= r +sd-rsp-none+) (/= rtype 0)) (sdhci-error h +err-cmd-timeout+))
                (t
                 (if (= r +sd-rsp-136+)
                     (dotimes (i 4) (setf (sdhci-r h (+ #x10 (* 4 i))) (aref (sd-resp card) i)))
                     (setf (sdhci-r h #x10) (aref (sd-resp card) 0)))
                 (sdhci-raise h +int-cmd+)
                 (when data
                   (if (and (or (= idx 19) (= idx 21)) (logbitp 22 (sdhci-r h #x3C)))
                       ;; tuning: one block read, the sampling point taken
                       (progn
                         (sd-data-read card (sdhci-stage h))
                         (setf (sdhci-r h #x3C) (logior (logand (sdhci-r h #x3C) (lognot (ash 1 22))) (ash 1 23)))
                         (sdhci-raise h +int-buf-rd+))
                       (sdhci-data h))))))))
  nil)

;;; ---- the registers ---------------------------------------------------------------------------

(defun sdhci-reset (h mask)
  "software reset: MASK 1 all, 2 the CMD line, 4 the DAT line (the capabilities and 40h-4Fh, FCh-FFh stay)"
  (declare (type sdhci h) (type u32 mask))
  (when (logbitp 0 mask)
    ;; 00h-3Fh and 50h-7Fh: the registers that are not capabilities
    (dotimes (i 16) (setf (sdhci-r h (* 4 i)) 0))
    (dotimes (i 12) (setf (sdhci-r h (+ #x50 (* 4 i))) 0)))
  (when (logbitp 1 mask)
    ;; SW_RESET_CMD: clear CMD-line error interrupt status (bits 19:16: timeout, CRC, end bit, index)
    (setf (sdhci-r h #x30) (logand (sdhci-r h #x30) (lognot #x000F0000))))
  (when (logbitp 2 mask)
    ;; SW_RESET_DAT: clear DAT-line error/buffer status (bits 22:20 data errors, bit 5 buffer read ready)
    (setf (sdhci-r h #x30) (logand (sdhci-r h #x30) (lognot #x00700020))))
  (when (/= 0 (logand mask 5))
    (setf (sdhci-paused h) 0 (sdhci-left h) 0
          (sdhci-pio-left h) 0 (sdhci-pio-off h) 0 (sdhci-pio-len h) 0 (sdhci-pio-out h) 0))
  (sdhci-update-irq h))

(defun sdhci-read (h off)
  "the word at byte offset OFF (00h-FFh)"
  (declare (type sdhci h) (type u32 off))
  (cond ((= off #x20) (sdhci-pio-read h))
        ((= off #x24) (sdhci-present h))
        (t (dev-read h off))))

(defun sdhci-write (h off v mask)
  "the lanes MASK selects of V to the word at byte offset OFF (00h-FFh)"
  (declare (type sdhci h) (type u32 off v mask))
  (cond ((= off #x00)
         (dev-store h off v mask)
         (when (and (= (sdhci-paused h) 1) (not (sdhci-v4-p h)) (logbitp 31 mask))
           (setf (sdhci-paused h) 0 (sdhci-addr h) (sdhci-r h #x00))
           (sdhci-sdma h)))
        ((= off #x0C)
         (dev-store h off v mask)
         (when (logbitp 31 mask) (sdhci-command h)))
        ((or (and (>= off #x10) (< off #x20)) (= off #x24) (and (>= off #x40) (< off #x50)) (= off #xFC))
         nil)                                              ; read only
        ((= off #x20) (sdhci-pio-write h v mask))
        ((= off #x28)
         (let ((was (logbitp 8 (sdhci-r h #x28))))
           (dev-store h off v mask)
           (when (and (not was) (logbitp 8 (sdhci-r h #x28))) (sd-power-up (sdhci-card h)))))
        ((= off #x2C)
         (let ((rst (if (logbitp 31 mask) (ldb (byte 8 24) v) 0)))
           (dev-store h off (logand v #x00FFFFFF) (logand mask #x00FFFFFF))
           ;; the internal clock is stable as soon as it is enabled
           (setf (sdhci-r h #x2C) (logior (logand (sdhci-r h #x2C) (lognot 2)) (ash (ldb (byte 1 0) (sdhci-r h #x2C)) 1)))
           (when (/= rst 0) (sdhci-reset h rst))
           (sdhci-check-v18 h)))
        ((= off #x30)
         (dev-w1c h off (logand v #xFFFF7FFF) mask)
         (sdhci-update-irq h))
        ((or (= off #x34) (= off #x38))
         (dev-store h off v mask)
         (sdhci-update-irq h))
        ((= off #x5C)
         (dev-store h off v mask)
         (when (and (= (sdhci-paused h) 1) (sdhci-v4-p h))
           (setf (sdhci-paused h) 0 (sdhci-addr h) (sdhci-dma-addr h))
           (sdhci-sdma h)))
        ((= off #x58)
         (dev-store h off v mask)
         (when (and (= (sdhci-paused h) 1) (sdhci-v4-p h) (not (sdhci-64-p h)))
           (setf (sdhci-paused h) 0 (sdhci-addr h) (sdhci-dma-addr h))
           (sdhci-sdma h)))
        (t (dev-store h off v mask)
           (when (= off #x3C) (sdhci-check-v18 h))))
  nil)
