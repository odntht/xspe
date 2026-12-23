;;;; tegra.lisp - tests of Tegra's blocks (src/dev/soc/tegra), driven by register sequences as [HEKATE]'s drivers write them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No CPU: each block is made, wired as the Switch's board wires it where
;;;; that matters (the PMIC on an I2C bus, the SD card on an SDMMC), and
;;;; reached through its read and write functions with byte offsets.
;;;; Expected values from the standards, not from the model: AES from
;;;; [FIPS197] appendix C.1 and [SP800-38A] F.2.1 (CBC) and F.5.1 (CTR),
;;;; SHA-256 from [FIPS180]'s examples ("abc", and the two-block message),
;;;; the FNV-1a hash ([FNV]) computed here from the pixels written, the
;;;; MAX77620's CID4 (35h, an Erista OTP: [HEKATE] bdk/power/max77620.h
;;;; *unverified* in the datasheet), the panel's id (10h 00h 09h, the JDI
;;;; panel [HEKATE] lists as 0910h).

(in-package :dev.soc.tegra)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+ #xFFFFFFFF)

(defun octets (hex)
  (loop for i from 0 below (length hex) by 2 collect (parse-integer hex :start i :end (+ i 2) :radix 16)))

(defun put-phys (pa bytes) (loop for b in bytes for i from 0 do (dev-dma-write8 (+ pa i) b)))
(defun get-phys (pa n) (loop for i below n collect (dev-dma-read8 (+ pa i))))
(defun hexs (bytes) (format nil "~{~(~2,'0x~)~}" bytes))

;;; ---- I2C ------------------------------------------------------------------------------------------

(defun i2c-normal-recv (c addr reg)
  "a byte of register REG of the slave at ADDR, in normal mode (a write of REG, then a read)"
  (ti2c-write c #x04 (ash addr 1) +all+)
  (ti2c-write c #x0C reg +all+)
  (ti2c-write c #x00 #xA00 +all+)
  (ti2c-write c #x04 (logior (ash addr 1) 1) +all+)
  (ti2c-write c #x00 #xA40 +all+)
  (logand (ti2c-read c #x0C) #xFF))

(defun i2c-normal-send (c addr word)
  "normal mode: the two bytes of WORD (the register in bits 7:0, its value in 15:8) to the slave at ADDR"
  (ti2c-write c #x04 (ash addr 1) +all+)
  (ti2c-write c #x0C word +all+)
  (ti2c-write c #x00 #xA02 +all+))

(defun i2c-packet (c addr size flags &rest payload)
  "a packet: the three header words, then PAYLOAD's words"
  (ti2c-write c #x00 #xC00 +all+)
  (ti2c-write c #x50 #x10 +all+)
  (ti2c-write c #x50 (- size 1) +all+)
  (ti2c-write c #x50 (logior (ash addr 1) flags) +all+)
  (dolist (w payload) (ti2c-write c #x50 w +all+)))

(defun test-i2c ()
  (let* ((c (make-tegra-i2c)) (b (ti2c-bus c)))
    (i2c-attach b #x3C +max77620+)
    (check "i2c normal: MAX77620 CID4 (Erista)" (i2c-normal-recv c #x3C #x5C) #x35)
    (check "i2c normal: GO clears itself, STATUS 0" (list (logbitp 9 (ti2c-read c 0)) (ti2c-read c #x1C)) '(nil 0))
    (check "i2c normal: LDO0 CFG2 POK" (logand (i2c-normal-recv c #x3C #x24) 8) 8)
    (i2c-normal-recv c #x50 0)
    (check "i2c normal: no slave at 50h: no acknowledge, INT_STATUS 8"
           (list (logand (ti2c-read c #x1C) #xF) (logand (ti2c-read c #x68) 8)) '(1 8))
    (ti2c-write c #x68 +all+ +all+)
    (check "i2c: INT_STATUS is write one to clear" (logand (ti2c-read c #x68) (lognot 3)) 0)
    (check "i2c: TFIFO_DATA_REQ follows the empty TX FIFO, RFIFO_DATA_REQ the empty RX FIFO"
           (logand (ti2c-read c #x68) 3) 2)
    (ti2c-write c #x5C (ash 7 5) +all+)
    (check "i2c: FIFO_CONTROL keeps the triggers, its flushes read 0" (ti2c-read c #x5C) (ash 7 5))
    ;; packet mode: register 45h written with A5h, then read back (a write with REP_START, a read)
    (i2c-packet c #x3C 2 0 #xA545)
    (check "i2c packet write: PACKET_TRANSFER_STATUS, INT_STATUS"
           (list (ti2c-read c #x58) (logand (ti2c-read c #x68) #xC0)) (list (logior (ash 1 24) (ash 1 4)) #xC0))
    (i2c-packet c #x3C 1 (ash 1 16) #x45)
    (i2c-packet c #x3C 1 (ash 1 19))
    (check "i2c packet read: one RX word" (logand (ti2c-read c #x60) #xF) 1)
    (check "i2c packet read: the byte written" (logand (ti2c-read c #x54) #xFF) #xA5)
    (check "i2c packet read: the FIFO empty" (logand (ti2c-read c #x60) #xF) 0)
    ;; the line: the packet's completion, enabled in INTERRUPT_MASK
    (ti2c-write c #x68 +all+ +all+)
    (ti2c-write c #x64 #x80 +all+)
    (check "i2c line: low with nothing complete" (dev-irq c) 0)
    (i2c-packet c #x3C 1 (ash 1 16) #x00)
    (ti2c-write c #x68 +all+ +all+)
    (i2c-packet c #x3C 40 (ash 1 19))
    (check "i2c long read: the RX FIFO full (8 words), not yet complete"
           (list (logand (ti2c-read c #x60) #xF) (logand (ti2c-read c #x68) #x80) (dev-irq c)) '(8 0 0))
    (dotimes (i 8) (ti2c-read c #x54))
    (check "i2c long read: the last 2 words after the first 8 are read, complete, the line up"
           (list (logand (ti2c-read c #x60) #xF) (logand (ti2c-read c #x68) #x80) (dev-irq c)) (list 2 #x80 1))
    (ti2c-write c #x64 0 +all+)
    (check "i2c line: down when masked" (dev-irq c) 0)
    ;; the PMIC's RTC: an update request clears itself; UPDATE1 then holds its done flag alone, read or not
    (i2c-attach b #x68 +max77620-rtc+)
    (i2c-normal-send c #x68 #x0104)
    (check "max77620 rtc: WRITE_UPDATE done: UPDATE0 0, UPDATE1 UDF"
           (list (i2c-normal-recv c #x68 #x04) (i2c-normal-recv c #x68 #x05)) '(0 1))
    (i2c-normal-send c #x68 #x1004)
    (check "max77620 rtc: READ_UPDATE done: RBUDF alone, kept after a read"
           (list (i2c-normal-recv c #x68 #x05) (i2c-normal-recv c #x68 #x05)) '(2 2))
    ;; INTERRUPT_SOURCE (74h), pre-GO TX FIFO queuing, and CONT_XFER continuation write
    (ti2c-write c #x68 +all+ +all+)
    (ti2c-write c #x64 #x80 +all+)
    (ti2c-write c #x00 0 +all+)
    (ti2c-write c #x50 #x10 +all+)
    (ti2c-write c #x50 0 +all+)
    (ti2c-write c #x50 (logior (ash #x3C 1) (ash 1 15)) +all+)
    (ti2c-write c #x50 #x45 +all+)
    (check "i2c pre-GO TX FIFO: 4 free slots in #x60" (ldb (byte 4 4) (ti2c-read c #x60)) 4)
    (ti2c-write c #x00 #xC00 +all+)
    (check "i2c packet GO drains TX FIFO and latches INTERRUPT_SOURCE"
           (list (ldb (byte 4 4) (ti2c-read c #x60)) (logand (ti2c-read c #x74) #x80)) '(8 #x80))
    (i2c-packet c #x3C 1 0 #xB7)
    (ti2c-write c #x64 0 +all+)
    (check "i2c CONT_XFER writes continuation byte without re-START" (i2c-normal-recv c #x3C #x45) #xB7)
    ;; bus clear: enabled, then a configuration load
    (ti2c-write c #x84 1 +all+)
    (ti2c-write c #x8C 1 +all+)
    (check "i2c bus clear: done, status 1, CONFIG_LOAD reads 0"
           (list (logand (ti2c-read c #x68) #x800) (ti2c-read c #x88) (ti2c-read c #x8C)) '(#x800 1 0))
    ;; ti2c-reset clears controller registers and detaches bus slaves
    (ti2c-reset c)
    (check "i2c reset: bus slaves cleared and interrupt status at reset"
           (list (i2c-find b #x3C) (i2c-find b #x68) (ti2c-read c #x68)) '(255 255 2))))

;;; ---- GPIO -----------------------------------------------------------------------------------------

(defun test-gpio ()
  (let ((g (make-tegra-gpio)) (pz #x604))   ; port Z (25): bank 6, port 1 of it
    (tgpio-drive g 25 2 1)
    (tgpio-write g (+ pz #x00) 2 +all+)      ; PZ1 a GPIO, an input
    (check "gpio: PZ1 reads the board's pull-up" (logand (tgpio-read g (+ pz #x30)) 2) 2)
    ;; falling edge on PZ1: INT_LVL edge (bit 9), active level low (bit 1 clear)
    (tgpio-write g (+ pz #x60) (ash 2 8) +all+)
    (tgpio-write g (+ pz #x50) 2 +all+)
    (tgpio-drive g 25 2 0)
    (check "gpio: a card in: PZ1 low, its edge latched, bank 6's line"
           (list (logand (tgpio-read g (+ pz #x30)) 2) (tgpio-read g (+ pz #x40)) (dev-irq g)) (list 0 2 (ash 1 6)))
    (tgpio-write g (+ pz #x70) 2 +all+)
    (check "gpio: INT_CLR clears it, the line drops" (list (tgpio-read g (+ pz #x40)) (dev-irq g)) '(0 0))
    (tgpio-drive g 25 2 1)
    (check "gpio: a rising edge does not latch a falling-edge interrupt" (tgpio-read g (+ pz #x40)) 0)
    ;; [T210TRM] 9.13.5: no status latched for a pin whose interrupt is not enabled
    (tgpio-write g (+ pz #x50) 0 +all+)
    (tgpio-write g (+ pz #x60) 0 +all+)        ; a low-level interrupt
    (tgpio-drive g 25 2 0)
    (check "gpio: a pin at its level, not enabled, latches nothing" (tgpio-read g (+ pz #x40)) 0)
    ;; [T210TRM] 9.13.7: DELTA only with EDGE; enabled, a level pin at its level latches
    (tgpio-write g (+ pz #x60) (ash 2 16) +all+)
    (tgpio-write g (+ pz #x50) 2 +all+)
    (check "gpio: a level pin with DELTA, enabled at its level, latches" (tgpio-read g (+ pz #x40)) 2)
    (tgpio-write g (+ pz #x50) 0 +all+)
    (tgpio-write g (+ pz #x70) 2 +all+)
    (tgpio-drive g 25 2 1)
    ;; masked writes on port A: bits 15:8 select the pins
    (tgpio-write g #x80 #x0303 +all+)
    (tgpio-write g #x90 #x0101 +all+)
    (tgpio-write g #xA0 #x0101 +all+)
    (tgpio-write g #xA0 #x0200 +all+)
    (check "gpio: masked CNF, OE, OUT" (list (tgpio-read g #x00) (tgpio-read g #x10) (tgpio-read g #x20)) '(3 1 1))
    (check "gpio: a driven pin reads what it drives" (logand (tgpio-read g #x30) 1) 1)))

;;; ---- MC and EMC -----------------------------------------------------------------------------------

(defun test-mc ()
  (let ((m (make-tegra-mc)) (e (make-tegra-emc)))
    (tmc-write m #x50 4096 +all+)
    (check "mc: EMEM_CFG, the DRAM's MiB" (tmc-dram-mib m) 4096)
    (temc-write e #xEC (ash 8 16) +all+)
    (check "emc: MRR of MR8: EMC_STATUS's MRR_DIVLD" (logbitp 20 (temc-read e #x2B4)) t)
    (check "emc: MR8's value" (logand (temc-read e #xEC) #xFF) #x10)
    (check "emc: reading MRR takes the data" (logbitp 20 (temc-read e #x2B4)) nil)
    (temc-write e #xEC (ash 5 16) +all+)
    (check "emc: MR5, the vendor" (logand (temc-read e #xEC) #xFF) 1)
    (temc-write e #x28 1 +all+)
    (check "emc: TIMING_CONTROL's update done at once" (temc-read e #x28) 0)))

;;; ---- SDMMC and the SD card ------------------------------------------------------------------------

(defun sd-cmd (s idx arg rtype &optional (data 0) (mode 0))
  "a command as the driver sends it: the argument, then the transfer mode and the command in one word"
  (tsdmmc-write s #x08 arg +all+)
  (tsdmmc-write s #x0C (logior mode (ash idx 24) (ash data 21) rtype) +all+)
  (let ((st (tsdmmc-read s #x30)))
    (tsdmmc-write s #x30 st +all+)
    st))

(defun test-sdmmc ()
  (let* ((s (make-tegra-sdmmc)) (img (loop for i below (* 4 512) collect (mod (+ i (floor i 512)) 251)))
         (name (stage-alloc 64)))
    (ref-host-file-put "/test/sd.img" img)
    (loop for ch across "/test/sd.img" for k from 0 do (mem-write 8 (+ name k) (char-code ch)))
    (tsdmmc-reset s)
    (sdhci-attach s)
    (check "sdmmc: capabilities, version" (list (tsdmmc-read s #x40) (ldb (byte 8 16) (tsdmmc-read s #xFC))) '(#x376CD08C 3))
    (check "sdmmc: no card: PRNSTS without CARD_INSERTED" (logbitp 16 (tsdmmc-read s #x24)) nil)
    (check "sdmmc: the card's image opened" (sd-insert (sdhci-card s) name 12) 1)
    (tsdmmc-write s #x2C 1 +all+)
    (check "sdmmc: the internal clock stable once enabled" (logand (tsdmmc-read s #x2C) 3) 3)
    (tsdmmc-write s #x2C 5 +all+)
    (tsdmmc-write s #x28 #x0F00 +all+)
    (tsdmmc-write s #x34 +all+ +all+)
    (check "sdmmc: PRNSTS: inserted, stable, detect, DAT lines high"
           (logand (tsdmmc-read s #x24) #x1F70000) #x1F70000)
    (tsdmmc-write s #x108 #xA5 +all+)
    (check "sdmmc: VENDOR_ERR_INTR_STATUS is W1C"
           (progn (setf (dev-reg s #x108) #xF) (tsdmmc-write s #x108 #x5 +all+) (tsdmmc-read s #x108))
           #xA)
    (tsdmmc-write s #x104 #x13 +all+)
    (check "sdmmc: VENDOR_SYS_SW_CNTRL SW_RESET self-clears" (tsdmmc-read s #x104) #x12)
    (setf (dev-reg s #x108) #x3F)
    (tsdmmc-write s #x104 #x1 +all+)
    (check "sdmmc: SW_RESET clears VENDOR_ERR_INTR_STATUS" (tsdmmc-read s #x108) 0)
    (tsdmmc-write s #x1B0 #x80000005 +all+)
    (check "sdmmc: DLLCAL_CFG CALIBRATE self-clears and DLLCAL_CFG_STA ACTIVE=0"
           (list (tsdmmc-read s #x1B0) (logbitp 31 (tsdmmc-read s #x1BC))) '(5 nil))
    (tsdmmc-write s #x1E4 #x80000000 +all+)
    (check "sdmmc: auto calibration done, pull-up and pull-down offsets"
           (list (tsdmmc-read s #x1E4) (tsdmmc-read s #x1EC)) '(0 #x1010))
    ;; the init: CMD0, unsupported CMD5 probe (timeout, no R1 ILLEGAL_COMMAND leak), CMD8, ACMD41 (HCS+S18R), CMD11, CMD2, CMD3, CMD7
    (sd-cmd s 0 0 0)
    (check "sd CMD5: unsupported probe times out" (logbitp 16 (sd-cmd s 5 0 2 0 (ash 2 16))) t)
    (check "sd CMD8: the echo" (progn (sd-cmd s 8 #x1AA 2) (logand (tsdmmc-read s #x10) #xFFF)) #x1AA)
    (sd-cmd s 55 0 2)
    (check "sd CMD55: clean R1 after idle CMD5" (logbitp 22 (tsdmmc-read s #x10)) nil)
    (sd-cmd s 41 #x41FF8000 2)
    (check "sd ACMD41: powered up, CCS (SDHC), S18A"
           (list (ldb (byte 2 30) (tsdmmc-read s #x10)) (logbitp 24 (tsdmmc-read s #x10))) '(3 t))
    (sd-cmd s 11 0 2)
    (tsdmmc-write s #x2C 1 +all+)
    (check "sd CMD11: DAT and CMD lines low while SD clock stopped" (ldb (byte 5 20) (tsdmmc-read s #x24)) 0)
    (tsdmmc-write s #x3C (ash 1 19) +all+)
    (tsdmmc-write s #x2C 5 +all+)
    (check "sd CMD11: DAT and CMD lines high after 1.8 V and SD clock on"
           (ldb (byte 5 20) (tsdmmc-read s #x24)) #x1F)
    (sd-cmd s 2 0 1)
    (check "sd CMD2: the CID's OID (\"XS\") in RESP bits 111:96" (ldb (byte 16 0) (tsdmmc-read s #x1C)) #x5853)
    (sd-cmd s 3 0 2)
    (let ((rca (ldb (byte 16 16) (tsdmmc-read s #x10))))
      (check "sd CMD3: an RCA" (/= rca 0) t)
      (sd-cmd s 7 (ash rca 16) 2)
      (check "sd CMD13: transfer state" (progn (sd-cmd s 13 (ash rca 16) 2) (ldb (byte 4 9) (tsdmmc-read s #x10))) 4)
      (tsdmmc-write s #x04 64 +all+)
      (tsdmmc-write s #x00 #x80001800 +all+)
      (sd-cmd s 6 #x00FFFFFF 2 1 #x11)
      (check "sd CMD6: 1.8 V access modes (SDR50/SDR104) offered" (nth 13 (get-phys #x80001800 64)) #x1F))
    ;; CMD17 by SDMA to 8000_1000h
    (tsdmmc-write s #x04 512 +all+)
    (tsdmmc-write s #x00 #x80001000 +all+)
    (let ((st (sd-cmd s 17 1 2 1 #x11)))
      (check "sd CMD17 by SDMA: command and transfer complete" (logand st 3) 3)
      (check "sd CMD17: block 1's bytes" (get-phys #x80001000 8) (subseq img 512 520)))
    ;; CMD18 of 2 blocks with auto CMD12
    (tsdmmc-write s #x04 (logior 512 (ash 2 16)) +all+)
    (tsdmmc-write s #x00 #x80002000 +all+)
    (let ((st (sd-cmd s 18 2 2 1 #x37)))
      (check "sd CMD18 of 2 blocks: transfer complete, block count 0" (list (logand st 2) (ldb (byte 16 16) (tsdmmc-read s #x04))) '(2 0))
      (check "sd CMD18: blocks 2 and 3" (list (get-phys #x80002000 4) (get-phys #x80002200 4))
             (list (subseq img 1024 1028) (subseq img 1536 1540))))
    ;; CMD17 by ADMA2: one descriptor, valid, end, transfer
    (tsdmmc-write s #x28 #x0F10 +all+)
    (dev-dma-write32 #x80003000 (logior (ash 512 16) #x23))
    (dev-dma-write32 #x80003004 #x80004000)
    (tsdmmc-write s #x58 #x80003000 +all+)
    (tsdmmc-write s #x04 512 +all+)
    (let ((st (sd-cmd s 17 0 2 1 #x11)))
      (check "sd CMD17 by ADMA2: transfer complete" (logand st 2) 2)
      (check "sd CMD17 by ADMA2: block 0" (get-phys #x80004000 8) (subseq img 0 8)))
    ;; CMD17 by SDHCI v4 64-bit ADMA2 (DMA Select = 10b, v4 = 1, 64-bit = 1 -> 16-byte descriptor)
    (tsdmmc-write s #x3C (logior (ash 1 28) (ash 1 29) (ash 1 19)) +all+)
    (dev-dma-write32 #x80003100 (logior (ash 512 16) #x23))
    (dev-dma-write32 #x80003104 #x80004200)
    (dev-dma-write32 #x80003108 0)
    (dev-dma-write32 #x8000310C 0)
    (tsdmmc-write s #x58 #x80003100 +all+)
    (tsdmmc-write s #x5C 0 +all+)
    (tsdmmc-write s #x04 512 +all+)
    (let ((st (sd-cmd s 17 1 2 1 #x11)))
      (check "sd CMD17 by v4 64-bit ADMA2: transfer complete" (logand st 2) 2)
      (check "sd CMD17 by v4 64-bit ADMA2: block 1" (get-phys #x80004200 8) (subseq img 512 520)))
    (tsdmmc-write s #x3C (ash 1 19) +all+)
    ;; SW_RESET_CMD and SW_RESET_DAT clear CMD/DAT error bits
    (sd-cmd s 5 0 2 0 (ash 2 16))
    (tsdmmc-write s #x2C (ash 2 24) (ash #xFF 24))
    (check "sdmmc SW_RESET_CMD clears cmd timeout" (logbitp 16 (tsdmmc-read s #x30)) nil)
    (check "sd CMD24: refused (write protected), data timeout"
           (logbitp 20 (sd-cmd s 24 0 2 1 #x01)) t)
    (tsdmmc-write s #x2C (ash 4 24) (ash #xFF 24))
    (check "sdmmc SW_RESET_DAT clears data timeout" (logbitp 20 (tsdmmc-read s #x30)) nil)
    ;; the write overlay: CMD25 of 2 blocks by SDMA from 8000_6000h, then read back by CMD18
    (sd-set-overlay (sdhci-card s) #x4000000000)
    (put-phys #x80006000 (loop for i below 1024 collect (logand (* 7 i) #xFF)))
    (tsdmmc-write s #x28 #x0F00 +all+)
    (tsdmmc-write s #x04 (logior 512 (ash 2 16)) +all+)
    (tsdmmc-write s #x00 #x80006000 +all+)
    (check "sd CMD25 of 2 blocks into the overlay: transfer complete"
           (logand (sd-cmd s 25 1 2 1 #x27) 2) 2)
    (check "sd overlay: 2 blocks written" (sd-written (sdhci-card s)) 2)
    (tsdmmc-write s #x04 (logior 512 (ash 3 16)) +all+)
    (tsdmmc-write s #x00 #x80008000 +all+)
    (sd-cmd s 18 0 2 1 #x37)
    (check "sd overlay: block 0 from the image, 1 and 2 as written"
           (list (get-phys #x80008000 4) (get-phys #x80008200 4) (get-phys #x80008400 4))
           (list (subseq img 0 4) '(0 7 14 21) (list (logand (* 7 512) #xFF) (logand (* 7 513) #xFF)
                                                    (logand (* 7 514) #xFF) (logand (* 7 515) #xFF))))
    ;; VENDOR_SYS_SW_CNTRL SW_RESET self-clears; VENDOR_ERR_INTR_STATUS is W1C
    (tsdmmc-write s #x104 #x9 +all+)
    (setf (dev-reg s #x108) #xA)
    (tsdmmc-write s #x108 #x2 +all+)
    (check "sdmmc vendor SW_CNTRL & ERR_INTR_STATUS W1C"
           (list (tsdmmc-read s #x104) (tsdmmc-read s #x108)) '(#x8 #x8))))

(defun le (n bytes) (loop for i below bytes collect (ldb (byte 8 (* 8 i)) n)))

(defun test-sparse ()
  "an Android sparse image ([SIMG]) of 4096-byte blocks: RAW 1 block, FILL 2 blocks, DONT_CARE 1, CRC32, RAW 1"
  (let* ((s (make-tegra-sdmmc)) (name (stage-alloc 64))
         (raw0 (loop for i below 4096 collect (mod i 253))) (raw4 (loop for i below 4096 collect (mod (* 3 i) 256)))
         (simg (append (le #xED26FF3A 4) (le 1 2) (le 0 2) (le 28 2) (le 12 2) (le 4096 4) (le 5 4) (le 5 4) (le 0 4)
                       (le #xCAC1 2) (le 0 2) (le 1 4) (le (+ 12 4096) 4) raw0
                       (le #xCAC2 2) (le 0 2) (le 2 4) (le 16 4) (le #xA5A55A5A 4)
                       (le #xCAC3 2) (le 0 2) (le 1 4) (le 12 4)
                       (le #xCAC4 2) (le 0 2) (le 0 4) (le 16 4) (le 0 4)
                       (le #xCAC1 2) (le 0 2) (le 1 4) (le (+ 12 4096) 4) raw4)))
    (ref-host-file-put "/test/sd.simg" simg)
    (loop for ch across "/test/sd.simg" for k from 0 do (mem-write 8 (+ name k) (char-code ch)))
    (check "sparse: inserted" (sd-insert (sdhci-card s) name 13) 1)
    (check "sparse: its chunks and capacity" (list (sd-sparse (sdhci-card s)) (sd-chunks (sdhci-card s)) (sd-bytes (sdhci-card s)))
           '(1 4 20480))
    (let ((c (sdhci-card s)) (ea (stage-alloc 512)))
      (flet ((blk (n k) (dev.storage.sdcard::sd-block-read c n ea) (loop for i below k collect (mem-read 8 (+ ea i)))))
        (check "sparse: RAW, its second sector" (blk 1 4) (subseq raw0 512 516))
        (check "sparse: FILL" (blk 9 8) '(#x5A #x5A #xA5 #xA5 #x5A #x5A #xA5 #xA5))
        (check "sparse: DONT_CARE reads zeros" (blk 25 4) '(0 0 0 0))
        (check "sparse: the RAW after the CRC32 chunk" (blk 33 4) (subseq raw4 512 516))))))

;;; ---- the eMMC ------------------------------------------------------------------------------------

(defun test-emmc ()
  "an eMMC sharing a card's image from sector 8 (src/dev/storage/sdcard): a sparse image of 4100 blocks of 4096 bytes
   (32800 sectors), RAW blocks 1 (sector 8: BOOT0), 1025 (sector 8200: BOOT1) and 2049 (sector 16392: the user
   area), 13h, 25h and 37h, the rest DONT_CARE; the user area 32800 - 8 - 16384 = 16408 blocks"
  (let* ((card (make-tegra-sdmmc)) (s (make-tegra-sdmmc)) (name (stage-alloc 64))
         (fill (lambda (v) (loop repeat 4096 collect v)))
         (simg (append (le #xED26FF3A 4) (le 1 2) (le 0 2) (le 28 2) (le 12 2) (le 4096 4) (le 4100 4) (le 6 4) (le 0 4)
                       (le #xCAC1 2) (le 0 2) (le 2 4) (le (+ 12 8192) 4) (funcall fill 0) (funcall fill #x13)
                       (le #xCAC3 2) (le 0 2) (le 1023 4) (le 12 4)
                       (le #xCAC1 2) (le 0 2) (le 1 4) (le (+ 12 4096) 4) (funcall fill #x25)
                       (le #xCAC3 2) (le 0 2) (le 1023 4) (le 12 4)
                       (le #xCAC1 2) (le 0 2) (le 1 4) (le (+ 12 4096) 4) (funcall fill #x37)
                       (le #xCAC3 2) (le 0 2) (le 2050 4) (le 12 4))))
    (ref-host-file-put "/test/emmc.simg" simg)
    (loop for ch across "/test/emmc.simg" for k from 0 do (mem-write 8 (+ name k) (char-code ch)))
    (check "emmc: the card's image" (sd-insert (sdhci-card card) name 15) 1)
    (check "emmc: a window past the card's end refused" (sd-mmc-share (sdhci-card s) (sdhci-card card) 20000) 0)
    (check "emmc: the window from sector 8" (sd-mmc-share (sdhci-card s) (sdhci-card card) 8) 1)
    (tsdmmc-reset s)
    (sdhci-attach s)
    (tsdmmc-write s #x2C 5 +all+)
    (tsdmmc-write s #x28 #x0F00 +all+)
    (tsdmmc-write s #x34 +all+ +all+)
    (sd-cmd s 0 0 0)
    (sd-cmd s 1 #x40000080 2)
    (check "emmc CMD1: OCR busy (ready), sector mode, the voltages" (tsdmmc-read s #x10) #xC0FF8080)
    (sd-cmd s 2 0 1)
    (sd-cmd s 3 (ash 2 16) 2)
    (check "emmc CMD3: the host's RCA taken" (sd-rca (sdhci-card s)) 2)
    (sd-cmd s 9 (ash 2 16) 1)
    ;; RESP holds R2's bits 127:8: CSD_STRUCTURE (127:126) and SPEC_VERS (125:122) in 0x1C's 23:16
    (check "emmc CMD9: CSD_STRUCTURE 3, SPEC_VERS 4" (ldb (byte 8 16) (tsdmmc-read s #x1C)) #xD0)
    (sd-cmd s 7 (ash 2 16) 3)
    (tsdmmc-write s #x04 512 +all+)
    (tsdmmc-write s #x00 #x80001000 +all+)
    (check "emmc CMD8 by SDMA: transfer complete" (logand (sd-cmd s 8 0 2 1 #x11) 2) 2)
    (let ((e (get-phys #x80001000 512)))
      (check "emmc EXT_CSD: SEC_COUNT the user area, rev 8, DEVICE_TYPE 17h, BOOT_SIZE_MULT 32"
             (list (logior (nth 212 e) (ash (nth 213 e) 8) (ash (nth 214 e) 16) (ash (nth 215 e) 24))
                   (nth 192 e) (nth 196 e) (nth 226 e))
             '(16408 8 #x17 32)))
    (flet ((blk0 (pa)
             (tsdmmc-write s #x04 512 +all+)
             (tsdmmc-write s #x00 pa +all+)
             (sd-cmd s 17 0 2 1 #x11)
             (get-phys pa 2)))
      (check "emmc: the user area's block 0" (blk0 #x80002000) '(#x37 #x37))
      (sd-cmd s 6 (logior (ash 3 24) (ash 179 16) (ash 1 8)) 3)
      (check "emmc CMD6 PARTITION_CONFIG 1: BOOT0's block 0" (blk0 #x80002200) '(#x13 #x13))
      (sd-cmd s 6 (logior (ash 3 24) (ash 179 16) (ash 2 8)) 3)
      (check "emmc CMD6 PARTITION_CONFIG 2: BOOT1's block 0" (blk0 #x80002400) '(#x25 #x25))
      (sd-cmd s 6 (logior (ash 3 24) (ash 179 16) (ash 3 8)) 3)
      (check "emmc CMD6 PARTITION_CONFIG 3 (RPMB): SWITCH_ERROR, still BOOT1"
             (list (logbitp 7 (progn (sd-cmd s 13 (ash 2 16) 2) (tsdmmc-read s #x10))) (sd-part (sdhci-card s)))
             '(t 2))
      (check "emmc: BOOT1 is 8192 blocks: block 8192 out of range"
             (logbitp 31 (progn (sd-cmd s 17 8192 2 1 #x11) (tsdmmc-read s #x10))) t)
      (sd-cmd s 6 (logior (ash 2 24) (ash 179 16) (ash 7 8)) 3)
      (check "emmc CMD6 clear bits: the user area again" (blk0 #x80002600) '(#x37 #x37)))))

;;; ---- the SMMU -------------------------------------------------------------------------------------

(defun test-smmu ()
  "Mesosphère's tables ([AMS] kern_k_device_page_table.cpp): ASID 5's directory at 8010_0000h; its entry 200h a
   table at 8010_1000h whose entry 3 maps 8000_3000h to 8023_4000h; its entry 201h a 4 MiB page at 9000_0000h"
  (let ((m (make-tegra-mc)))
    (dev-dma-write32 (+ #x80100000 (* 4 #x200)) (logior #xF0000000 (ash #x80101000 -12)))
    (dev-dma-write32 (+ #x80101000 (* 4 3)) (logior #xE0000000 (ash #x80234000 -12)))
    (dev-dma-write32 (+ #x80100000 (* 4 #x201)) (logior #xE0000000 (ash #x90000000 -12)))
    (tmc-write m #x1C 5 +all+)
    (tmc-write m #x20 (logior #xE0000000 (ash #x80100000 -12)) +all+)
    (check "smmu: PTB_DATA reads back ASID 5's" (tmc-read m #x20) (logior #xE0000000 (ash #x80100000 -12)))
    (tmc-write m #x1C 6 +all+)
    (check "smmu: ASID 6's is its own" (tmc-read m #x20) 0)
    ;; SDMMC1A (A94h): an HS client, byte 0 ASID 6 (no tables), byte 1 ASID 5
    (tmc-write m #xA94 (logior #x80000000 (ash 5 8) 6) +all+)
    (tmc-write m #x04 (ash 1 10) +all+)
    (check "smmu: off, an address is physical" (tmc-translate m #xA94 #x180003010) #x180003010)
    (tmc-write m #x10 1 +all+)
    (check "smmu: a 4 KiB page (the second 4 GiB: byte 1's ASID 5)" (tmc-translate m #xA94 #x180003010) #x80234010)
    (check "smmu: a 4 MiB page" (tmc-translate m #xA94 #x180412345) #x90012345)
    (check "smmu: the first 4 GiB (ASID 6, no directory): a fault, the address as it is"
           (tmc-translate m #xA94 #x80003010) #x80003010)
    (check "smmu: fault latched MC_INTSTATUS, MC_ERR_ADR, dev-irq, and W1C clears"
           (list (tmc-read m #x00) (tmc-read m #x08) (tmc-read m #x0C) (dev-irq m)
                 (progn (tmc-write m #x00 (ash 1 10) +all+) (list (tmc-read m #x00) (dev-irq m))))
           (list (ash 1 10) #x60000060 #x80003010 1 '(0 0)))
    (tmc-write m #x30 0 +all+)
    (tmc-write m #x34 0 +all+)
    (check "smmu: TLB and PTC flushes counted" (list (tmc-tlb-flushes m) (tmc-ptc-flushes m)) '(1 1))
    (check "smmu: an entry not in the table: a fault" (tmc-translate m #xA94 #x180004000) #x180004000)
    (tmc-write m #xA94 (ash 5 8) +all+)
    (check "smmu: a client without bit 31 not translated" (tmc-translate m #xA94 #x180003010) #x180003010)))

;;; ---- DC -------------------------------------------------------------------------------------------

(defun fnv1a (bytes)
  (let ((h #x811C9DC5))
    (dolist (b bytes h) (setq h (logand #xFFFFFFFF (* (logxor h b) #x01000193))))))

(defun test-dc ()
  (let ((d (make-tegra-dc)) (pix nil))
    ;; four by two B8G8R8A8 pixels (the word AARRGGBB) at 8000_5000h, a stride of 32 bytes
    (dotimes (y 2)
      (dotimes (x 4)
        (let ((r (* 16 x)) (g (* 64 y)) (b (+ x y)))
          (dev-dma-write32 (+ #x80005000 (* 32 y) (* 4 x)) (logior (ash #xFF 24) (ash r 16) (ash g 8) b))
          (setq pix (append pix (list r g b #xFF))))))
    (tdc-write d (* 4 #x42) #x10 +all+)            ; window A
    (tdc-write d (* 4 #x703) #x0C +all+)
    (tdc-write d (* 4 #x705) (logior (ash 2 16) 4) +all+)
    (tdc-write d (* 4 #x70A) 32 +all+)
    (tdc-write d (* 4 #x800) #x80005000 +all+)
    (tdc-write d (* 4 #x700) (ash 1 30) +all+)
    (check "dc: no picture before the activation request" (fb-shown-p d) nil)
    (tdc-write d (* 4 #x41) 2 +all+)
    (check "dc: the request taken at once" (tdc-read d (* 4 #x41)) 0)
    (tdc-write d (* 4 #x32) (ash 1 5) +all+)
    (check "dc: window A shown, 4 by 2" (list (fb-shown-p d) (fb-width d) (fb-height d)) '(t 4 2))
    (check "dc: the picture's hash" (fb-hash d) (fnv1a pix))
    (tdc-write d (* 4 #x39) 2 +all+)
    (tdc-frame d)
    (check "dc: a frame: FRAME_END latched, the line up, counted" (list (logand (tdc-read d (* 4 #x37)) 2) (dev-irq d) (fb-frames d)) '(2 1 1))
    (tdc-write d (* 4 #x37) 6 +all+)
    (check "dc: INT_STATUS cleared, the line down" (list (tdc-read d (* 4 #x37)) (dev-irq d)) '(0 0))))

;;; ---- DSI ------------------------------------------------------------------------------------------

(defun test-dsi ()
  (let ((s (make-tegra-dsi)))
    (tdsi-write s (* 4 #x0A) (logior (ash 3 8) #x37) +all+)    ; SET_MAXIMUM_RETURN_PACKET_SIZE 3
    (tdsi-write s (* 4 #x13) 2 +all+)
    (tdsi-write s (* 4 #x0A) (logior (ash 4 8) #x06) +all+)    ; DCS read 04h (the panel's id)
    (tdsi-write s (* 4 #x13) 2 +all+)
    (tdsi-write s (* 4 #x13) 0 +all+)
    (tdsi-write s (* 4 #x0F) 8 +all+)                          ; IMM_BTA
    (check "dsi: IMM_BTA clears itself" (logand (tdsi-read s (* 4 #x0F)) 8) 0)
    (check "dsi: three RX words" (tdsi-read s (* 4 #x15)) 3)
    (check "dsi: the reply: the acknowledge, a long read reply of 3, the id"
           (list (tdsi-read s (* 4 #x09)) (tdsi-read s (* 4 #x09)) (tdsi-read s (* 4 #x09)))
           (list #x87 (logior #x1C (ash 3 8)) #x090010))))

;;; ---- SE -------------------------------------------------------------------------------------------

(defun se-key (s slot quad bytes)
  "BYTES (16) into words QUAD*4.. of SLOT, through KEYTABLE_ADDR and KEYTABLE_DATA"
  (dotimes (w 4)
    (tse-write s #x31C (logior (ash slot 4) (* 4 quad) w) +all+)
    (tse-write s #x320 (loop for k below 4 sum (ash (nth (+ (* 4 w) k) bytes) (* 8 k))) +all+)))

(defun se-ll (pa addr size)
  (dev-dma-write32 pa 0) (dev-dma-write32 (+ pa 4) addr) (dev-dma-write32 (+ pa 8) size))

(defun se-run (s cfg crypto bytes &optional (dst #x80031000))
  "an operation over BYTES at 8003_0000h to DST -> INT_STATUS"
  (put-phys #x80030000 bytes)
  (se-ll #x80032000 #x80030000 (length bytes))
  (se-ll #x80032010 dst (length bytes))
  (tse-write s #x14 cfg +all+)
  (tse-write s #x304 crypto +all+)
  (tse-write s #x318 (- (floor (length bytes) 16) 1) +all+)
  (tse-write s #x18 #x80032000 +all+)
  (tse-write s #x24 #x80032010 +all+)
  (tse-write s #x10 +all+ +all+)
  (tse-write s #x08 1 +all+)
  (tse-read s #x10))

(defun se-sha (s msg)
  (let ((n (length msg)))
    (put-phys #x80030000 msg)
    (se-ll #x80032000 #x80030000 n)
    (tse-write s #x14 (logior (ash 5 24) (ash 3 12) (ash 1 2)) +all+)
    (tse-write s #x204 (* 8 n) +all+)
    (tse-write s #x214 (* 8 n) +all+)
    (tse-write s #x200 1 +all+)
    (tse-write s #x18 #x80032000 +all+)
    (tse-write s #x08 1 +all+)
    (format nil "~{~(~8,'0x~)~}" (loop for i below 8 collect (tse-read s (+ #x30 (* 4 i)))))))

(defun test-se ()
  (let ((s (make-tegra-se)) (enc (logior (ash 1 12))) (dec (logior (ash 1 8))))
    (tse-attach s)
    ;; FIPS-197 C.1: AES-128 ECB in slot 3
    (se-key s 3 0 (octets "000102030405060708090a0b0c0d0e0f"))
    (check "se ECB encrypt: OP_DONE, IN_DONE, OUT_DONE, no error"
           (se-run s enc (logior (ash 3 24) (ash 1 8)) (octets "00112233445566778899aabbccddeeff")) #x1A)
    (check "se ECB encrypt: FIPS-197 C.1" (hexs (get-phys #x80031000 16)) "69c4e0d86a7b0430d8cdb78070b4c55a")
    (se-run s dec (ash 3 24) (octets "69c4e0d86a7b0430d8cdb78070b4c55a"))
    (check "se ECB decrypt: back" (hexs (get-phys #x80031000 16)) "00112233445566778899aabbccddeeff")
    ;; SP 800-38A F.2.1: CBC-AES128, two blocks, the IV in slot 5's original IV
    (se-key s 5 0 (octets "2b7e151628aed2a6abf7158809cf4f3c"))
    (se-key s 5 2 (octets "000102030405060708090a0b0c0d0e0f"))
    (se-run s enc (logior (ash 5 24) (ash 1 8) (ash 2 5) (ash 2 1))
            (octets "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"))
    (check "se CBC encrypt: F.2.1" (hexs (get-phys #x80031000 32))
           "7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2")
    (tse-write s #x31C (logior (ash 5 4) 12) +all+)
    (check "se CBC: the updated IV, the last block's output" (tse-read s #x320) #x9BCB8650)
    (se-run s dec (logior (ash 5 24) (ash 3 5) (ash 3 1))
            (octets "7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2"))
    (check "se CBC decrypt: F.2.2" (hexs (get-phys #x80031000 32))
           "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")
    ;; SP 800-38A F.5.1: CTR-AES128, the counter in LINEAR_CTR
    (let ((ctr (octets "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")))
      (dotimes (w 4) (tse-write s (+ #x308 (* 4 w)) (loop for k below 4 sum (ash (nth (+ (* 4 w) k) ctr) (* 8 k))) +all+)))
    (se-run s enc (logior (ash 5 24) (ash 1 8) (ash 3 1) (ash 3 3) (ash 1 11))
            (octets "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"))
    (check "se CTR: F.5.1" (hexs (get-phys #x80031000 32))
           "874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff")
    (check "se CTR: the counter stepped twice" (tse-read s #x314) #x01FFFDFC)
    ;; the key slot's read protection
    (tse-write s #x31C (logior (ash 3 4) 0) +all+)
    (check "se KEYTABLE_ACCESS: at reset a key reads back" (tse-read s #x320) #x03020100)
    (tse-write s (+ #x284 (* 4 3)) #xFFFFFF7E +all+)              ; Hekate's ~flags: KEYREAD off
    (check "se KEYTABLE_ACCESS: a protected key reads 0" (tse-read s #x320) 0)
    (tse-write s (+ #x284 (* 4 3)) #xFFFFFFFF +all+)
    (check "se KEYTABLE_ACCESS: sticky, 7 bits" (list (tse-read s (+ #x284 (* 4 3))) (tse-read s #x320)) '(#x7E 0))
    (tse-write s (+ #x284 (* 4 3)) #x7C +all+)                    ; KEYUPDATE off
    (tse-write s #x320 #x11111111 +all+)
    (tse-write s (+ #x284 (* 4 4)) #x7D +all+)                    ; slot 4: KEYREAD on, KEYUPDATE off
    (tse-write s #x31C (logior (ash 4 4) 0) +all+)
    (tse-write s #x320 #x22222222 +all+)
    (check "se KEYTABLE_ACCESS: KEYUPDATE off drops the write" (tse-read s #x320) 0)
    (tse-write s #x330 (ash 4 8) +all+)
    (se-run s (logior (ash 2 12) (ash 2 2)) (ash 1 3) (make-list 16 :initial-element 0))
    (tse-write s #x31C (logior (ash 4 4) 0) +all+)
    (check "se KEYTABLE_DST: KEYUPDATE off drops RNG to slot 4" (tse-read s #x320) 0)
    (tse-write s #x330 (ash 6 8) +all+)
    (se-run s (logior (ash 2 12) (ash 2 2)) (ash 1 3) (make-list 16 :initial-element 0))
    (tse-write s #x31C (logior (ash 6 4) 0) +all+)
    (check "se KEYTABLE_DST: RNG writes key to slot 6 when allowed" (/= (tse-read s #x320) 0) t)
    ;; the security registers: at reset, then sticky (SOFT_SETTING free)
    (check "se security registers at reset"
           (mapcar (lambda (o) (tse-read s o)) '(#x000 #x004 #x280 #x40C #x410 #x414))
           '(#x10005 1 #xFFFF 3 7 7))
    (tse-write s #x000 #x00001 +all+)
    (tse-write s #x000 #x10007 +all+)
    (check "se SE_SECURITY: PERKEY_SETTING sticky, SOFT_SETTING free" (tse-read s #x000) #x10003)
    (check "se ENG_DIS: an operation fails" (logand (se-run s (ash 1 12) (ash 1 8) (make-list 16 :initial-element 0)) #x10000) #x10000)
    (tse-write s #x000 #x10001 +all+)                             ; ENG_DIS off again
    (tse-write s #x804 #xFFFFFFFF +all+)                          ; and its error with it
    (tse-write s #x280 #xFFDF +all+)
    (tse-write s #x280 #xFFFFFFFF +all+)
    (check "se CRYPTO_SECURITY_PERKEY: sticky, 16 bits" (tse-read s #x280) #xFFDF)
    ;; SHA-256
    (check "se SHA-256 \"abc\"" (se-sha s (map 'list #'char-code "abc"))
           "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    (check "se SHA-256 of FIPS 180's two-block message"
           (se-sha s (map 'list #'char-code "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
           "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    ;; the random source: two blocks, not the same
    (se-run s (ash 2 12) (ash 1 3) (make-list 16 :initial-element 0))
    (let ((a (get-phys #x80031000 16)))
      (se-run s (ash 2 12) (ash 1 3) (make-list 16 :initial-element 0))
      (check "se RNG: two blocks differ" (equal a (get-phys #x80031000 16)) nil))
    ;; RNG into the SRK (the secure monitor's start): done, no error, nothing written to memory
    (put-phys #x80031000 (make-list 16 :initial-element #xAA))
    (check "se RNG to the SRK: OP_DONE, no ERR_STAT"
           (logand (se-run s (logior (ash 2 12) (ash 3 2)) (ash 1 3) (make-list 16 :initial-element 0)) #x10010) #x10)
    (check "se RNG to the SRK: ERR_STATUS 0, memory untouched"
           (list (tse-read s #x804) (get-phys #x80031000 16)) (list 0 (make-list 16 :initial-element #xAA)))
    (check "se RSA: refused, ERR_STAT"
           (logand (se-run s (ash 4 12) 0 (make-list 16 :initial-element 0)) #x10000) #x10000)
    ;; 0-byte SHA-256: valid empty input without touching source DMA address 0
    (check "se SHA-256 of 0 bytes" (se-sha s nil) "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    ;; SHA-1 ("abc")
    (let ((msg (map 'list #'char-code "abc")))
      (put-phys #x80030000 msg)
      (se-ll #x80032000 #x80030000 3)
      (tse-write s #x14 (logior (ash 0 24) (ash 3 12) (ash 1 2)) +all+)
      (tse-write s #x204 24 +all+) (tse-write s #x214 24 +all+)
      (tse-write s #x200 1 +all+) (tse-write s #x18 #x80032000 +all+)
      (tse-write s #x08 1 +all+)
      (check "se SHA-1 \"abc\""
             (format nil "~{~(~8,'0x~)~}" (loop for i below 8 collect (tse-read s (+ #x30 (* 4 i)))))
             "a9993e364706816aba3e25717850c26c9cd0d89d000000000000000000000000"))
    ;; KEYUSE clear on slot 3: the secure world's operation runs, as the secure monitor's own do on its slots 8 to 15
    ;; ([AMS] secmon_setup.cpp, ExpectedSeStickyBits); a non-secure one is refused by name
    (tse-write s (+ #x284 (* 4 3)) #xFFFFFFBF +all+)
    (check "se KEYUSE off: a secure AES operation runs"
           (logand (se-run s enc (logior (ash 3 24) (ash 1 8)) (octets "00112233445566778899aabbccddeeff")) #x10000)
           0)
    (tse-write-ns s #x08 1 +all+ 1)
    (check "se KEYUSE off: a non-secure AES operation is refused with ERR_STAT" (logand (tse-read s #x10) #x10000) #x10000)
    ;; tse-reset wipes registers and hash state
    (tse-reset s)
    (check "se reset: status and hash zeroed" (list (tse-read s #x800) (tse-read s #x010)) '(0 0))))

;;; ---- TSEC -----------------------------------------------------------------------------------------

(defun test-tsec ()
  (let ((ts (make-tegra-tsec)))
    (put-phys #x80040010 '(#xDE #xAD #xBE #xEF))
    (ttsec-write ts #x1110 (ash #x80040000 -8) +all+)
    (ttsec-write ts #x1114 #x100 +all+)
    (ttsec-write ts #x111C 0 +all+)
    (ttsec-write ts #x1118 (logior (ash 1 4) (ash 6 8)) +all+)
    (check "tsec DMA: 256 bytes into IMEM at 100h" (loop for i from #x110 below #x114 collect (aref (ttsec-imem ts) i))
           '(#xDE #xAD #xBE #xEF))
    (check "tsec DMA: idle" (logand (ttsec-read ts #x1118) 2) 2)
    (ttsec-write ts #x1010 #x10 +all+)
    (ttsec-write ts #x1100 2 +all+)
    (check "tsec STARTCPU: refused, halted, the mailboxes unchanged"
           (list (ttsec-read ts #x1100) (ttsec-read ts #x1040) (ttsec-read ts #x1044)) '(#x10 0 0))
    (check "tsec HALT irqstat & dev-irq, cleared by IRQSCLR"
           (list (ttsec-read ts #x1008) (dev-irq ts)
                 (progn (ttsec-write ts #x1004 #x10 +all+) (list (ttsec-read ts #x1008) (dev-irq ts))))
           '(#x10 1 (0 0)))
    ;; the HLE answer (an open issue): STARTCPU halts with a keygen firmware's success in MAILBOX1
    (setf (ttsec-answer ts) 1)
    (ttsec-write ts #x1100 2 +all+)
    (check "tsec STARTCPU answered (HLE): halted, MAILBOX1 B0B0B0B0h, counted"
           (list (ttsec-read ts #x1100) (ttsec-read ts #x1044) (ttsec-answered ts)) '(#x10 #xB0B0B0B0 1))))

(defun test-gm20b ()
  (tgm20b-write 0 #x55 +all+)
  (tgm20b-write #x200 #x55 +all+)
  (check "gm20b: NV_PMC_BOOT_0 reads 12B000A1h, read only; other registers kept"
         (list (tgm20b-read 0) (tgm20b-read #x200)) (list #x12B000A1 #x55))
  ;; the GPC PLL, as nouveau's gk20a_pllg_enable drives it
  (tgm20b-write #x137000 #x12 +all+)                      ; IDDQ, LOCK_DET_OFF
  (check "gm20b: GPCPLL_CFG: in IDDQ, no lock" (logbitp 17 (tgm20b-read #x137000)) nil)
  (tgm20b-write #x137000 #x11 +all+)                      ; ENABLE, lock detection still off
  (check "gm20b: GPCPLL_CFG: enabled, lock detection off: no lock" (logbitp 17 (tgm20b-read #x137000)) nil)
  (tgm20b-write #x137000 #x1 +all+)
  (check "gm20b: GPCPLL_CFG: enabled, lock detected" (tgm20b-read #x137000) #x20001)
  (tgm20b-write #x137014 #x20000000 +all+)
  (check "gm20b: GPCPLL_DVFS1: no calibration asked, not done" (tgm20b-read #x137014) #x20000000)
  (tgm20b-write #x137014 #x60000000 +all+)
  (check "gm20b: GPCPLL_DVFS1: EN_DFS_CAL, DFS_CAL_DONE" (tgm20b-read #x137014) #xE0000000)
  (tgm20b-write #x13701C (ash 1 31) +all+)
  (check "gm20b: NDIV_SLOWDOWN EN_DYNRAMP: the ramp done (DYNRAMP_DONE_SYNCED)" (tgm20b-read #x1328A0) (ash 1 24))
  (tgm20b-write #x13701C 0 +all+)
  (check "gm20b: no ramp: not done" (tgm20b-read #x1328A0) 0)
  ;; the flushes (nvgpu's hw_flush_gm20b.h): asked, done at once
  (check "gm20b: FB_FLUSH, L2 invalidate, clean, flush: neither pending nor outstanding"
         (loop for r in '(#x70000 #x70004 #x7000C #x70010) collect (progn (tgm20b-write r 1 +all+) (tgm20b-read r)))
         '(0 0 0 0))
  (tgm20b-write #x100CD0 5 +all+)
  (check "gm20b: MMU_VPR_INFO: the fetch done, the index kept" (tgm20b-read #x100CD0) 1)
  (tgm20b-write #x100C80 #x1800 +all+)
  (check "gm20b: MMU_CTRL: the PRI FIFO empty, space 8, the rest as written" (tgm20b-read #x100C80) #x89800)
  ;; PTOP (built, unverified): read only; the table walked as nouveau's gk104_top_parse walks it
  (tgm20b-write #x22430 7 +all+)
  (check "gm20b: PTOP: GPCs, TPCs per GPC, FBPs, LTCs, slices; read only"
         (mapcar #'tgm20b-read '(#x22430 #x22434 #x22438 #x22450 #x22454 #x2245C)) '(1 2 1 1 1 2))
  (let ((engines '()) (type 0) (eng 0) (rl 0) (intr -1) (reset 0))
    (dotimes (i 64)
      (let ((d (tgm20b-read (+ #x22700 (* 4 i)))))
        (case (logand d 3)
          (2 (when (logbitp 5 d) (setq eng (ldb (byte 4 26) d)))
             (when (logbitp 4 d) (setq rl (ldb (byte 4 21) d)))
             (setq intr (if (logbitp 3 d) (ldb (byte 5 15) d) -1))
             (when (logbitp 2 d) (setq reset (ldb (byte 5 9) d))))
          (3 (setq type (ldb (byte 29 2) d))))
        (when (and (/= (logand d 3) 0) (not (logbitp 31 d)))
          (push (list type eng rl intr reset) engines))))
    (check "gm20b: DEVICE_INFO: GR (type 0) and CE2 (type 3): engine, runlist, intr, reset"
           (reverse engines) '((0 0 0 12 12) (3 1 0 -1 21))))
  (check "gm20b: PBDMA_MAP(0): runlist 0" (tgm20b-read #x2390) 1)
  (tgm20b-write #x10A040 #xBAD +all+)
  (tgm20b-write #x10A104 #x10000 +all+)
  (tgm20b-write #x10A100 2 +all+)
  (check "gm20b: the PMU's STARTCPU halts it at once with MAILBOX0 0 (HLE)"
         (list (tgm20b-read #x10A100) (tgm20b-read #x10A040)) '(#x10 0))
  (tgm20b-write #x409840 #xFFFFFFFF +all+)
  (tgm20b-write #x409130 2 +all+)
  (let ((init (tgm20b-read #x409800)))
    (tgm20b-write #x409840 #xFFFFFFFF +all+)
    (tgm20b-write #x409500 0 +all+)
    (tgm20b-write #x409504 #x10 +all+)
    (let ((golden (tgm20b-read #x409800)))
      (tgm20b-write #x409804 0 +all+)
      (tgm20b-write #x409504 #x39 +all+)
      (tgm20b-write #x409A10 7 +all+)
      (check "gm20b: FECS (HLE): InitComplete, a golden size, start_ctxsw's pass, the arbiter done"
             (list init (/= golden 0) (tgm20b-read #x409804) (tgm20b-read #x409A10))
             '(1 t 1 0))))
  ;; BAR1 through the GMMU (the SMMU off): an instance block at 8010_0000h, its directory at 8010_1000h with
  ;; 128 KiB big pages; offset 1_0000h in a small page at 8020_0000h, 4_0004h in a big page at 8040_0000h
  (let ((m (make-tegra-mc)))
    (dev-dma-write32 (+ #x80100000 #x200) #x80101000)
    (dev-dma-write32 (+ #x80100000 #x204) 0)
    (dev-dma-write32 #x80101000 (logior 2 (ash (ash #x80103000 -12) 4)))      ; the big table
    (dev-dma-write32 #x80101004 (logior 2 (ash (ash #x80102000 -12) 4)))      ; the small table
    (dev-dma-write32 (+ #x80102000 (* 8 #x10)) (logior 1 (ash (ash #x80200000 -12) 4)))
    (dev-dma-write32 (+ #x80103000 (* 8 2)) (logior 1 (ash (ash #x80400000 -12) 4)))
    (dev-dma-write32 #x80200000 #xDEADBEEF)
    (dev-dma-write32 #x80400004 #x12345678)
    (tgm20b-write #x1704 (logior #x80000000 (ash #x80100000 -12)) +all+)
    (check "gm20b: BAR1: a small page and a big page through the GMMU"
           (list (tgm20b-bar1-read m #x10000) (tgm20b-bar1-read m #x40004)) '(#xDEADBEEF #x12345678))
    (tgm20b-bar1-write m #x10000 #x55 #xFF)
    (check "gm20b: BAR1: a write's lane reaches memory" (dev-dma-read32 #x80200000) #xDEADBE55)
    (check "gm20b: BAR1: an unmapped page reads 0" (tgm20b-bar1-read m #x11000) 0)
    (check "mc: GPUB_ASID's enable reads 1, GPU_ASID's 0, whatever is written"
           (progn (tmc-write m #xAA8 #x80000001 +all+) (tmc-write m #xAAC 1 +all+)
                  (list (tmc-read m #xAA8) (tmc-read m #xAAC)))
           '(1 #x80000001))))

(defun test-dfll ()
  ;; DIV 128: a sample each 32 x 128 / 51 = 80.3 us
  (let ((d (make-tegra-dfll)))
    (tdfll-reset d)
    (tdfll-write d #x04 #x80 +all+ 0)
    (tdfll-write d #x28 6 +all+ 0)
    (check "dfll: disabled: the monitor says no rate, no sample ended" (tdfll-read d #x2C 10) 0)
    (check "dfll: disabled: no output sent" (tdfll-read d #x48 10) 0)
    (tdfll-write d #x14 #x10408DA4 +all+ 100)
    (tdfll-write d #x20 #x4C0E0B00 +all+ 100)
    (tdfll-write d 0 2 +all+ 100)
    (check "dfll: closed in sample 1: sample 1 ended, the old rate" (tdfll-read d #x2C 170) #x10000)
    (check "dfll: NEW cleared by the read" (tdfll-read d #x2C 175) 0)
    (check "dfll: sample 2 started after the change: locked, VAL = 2 x MULT" (tdfll-read d #x2C 250)
           (logior #x10000 72))
    (check "dfll: closed loop: the output at MIN" (tdfll-read d #x48 250) (ash #x0B 1))
    (tdfll-write d #x24 #x4C +all+ 250)
    (check "dfll: the output forced" (tdfll-read d #x48 250) (ash #x0C 1))
    (tdfll-write d #x2C 0 +all+ 260)
    (check "dfll: MONITOR_DATA is read only" (tdfll-read d #x2C 400) (logior #x10000 72))))

;;; ---- XUSB -----------------------------------------------------------------------------------------

(defun test-xusb ()
  (let ((x (make-tegra-xusb)))
    (txusb-reset x)
    ;; Port 1 shares port 0's PORTSC reset value (PP = 200h)
    (check "xusb reset: port 0 and port 1 PORTSC share PP"
           (list (txusb-read x 3 #x420) (txusb-read x 3 #x430)) '(#x200 #x200))
    ;; Falcon L2IMEM write and STARTCPU HLE clears CNR (800h)
    (txusb-write x 2 #x41C (ash #x101A14 -9) +all+)
    (txusb-write x 2 (+ #x800 (logand #x101A14 #x1FF)) 1 +all+)
    (check "xusb csb L2IMEMOP_RESULT valid bit set"
           (logand (txusb-read x 2 (+ #x800 (logand #x101A18 #x1FF))) #x80000000) #x80000000)
    (txusb-write x 2 #x41C (ash #x100 -9) +all+)
    (txusb-write x 2 (+ #x800 (logand #x100 #x1FF)) 2 +all+)
    (check "xusb falcon HLE: HCSPARAMS1 9 ports, CNR cleared, HCH set"
           (list (ldb (byte 8 24) (txusb-read x 3 #x04)) (txusb-read x 3 #x24)) '(9 1))
    ;; USBCMD RS toggles USBSTS HCH; HCRST resets operational regs and self-clears
    (txusb-write x 3 #x20 1 +all+)
    (check "xusb USBCMD.RS clears USBSTS.HCH" (txusb-read x 3 #x24) 0)
    (txusb-write x 3 #x20 2 +all+)
    (check "xusb USBCMD.HCRST self-clears, sets HCH, preserves ready CNR"
           (list (txusb-read x 3 #x20) (txusb-read x 3 #x24) (txusb-read x 3 #x430)) '(0 1 #x200))
    ;; PORTSC RW1C bits (CSC/PED) clear when written 1; empty-port PR clears at once
    (setf (dev-reg (txusb-xhci x) #x430) #x00220202)
    (txusb-write x 3 #x430 #x00220212 +all+)
    (check "xusb PORTSC: RW1C cleared, empty PR cleared, PP kept" (txusb-read x 3 #x430) #x200)
    ;; IMAN0 IP (bit 0) and ERDP0 EHB (bit 3) are RW1C
    (setf (dev-reg (txusb-xhci x) #x820) 3 (dev-reg (txusb-xhci x) #x838) #x8008)
    (txusb-write x 3 #x820 3 +all+)
    (txusb-write x 3 #x838 #x1008 +all+)
    (check "xusb IMAN0 IP / ERDP0 EHB RW1C"
           (list (txusb-read x 3 #x820) (txusb-read x 3 #x838)) '(2 #x1000))))

(defun test-host1x ()
  (let ((h (make-tegra-host1x)))
    (th1x-reset h)
    (th1x-write h #x3080 #xFFFFFFFE +all+)
    (th1x-write h #x3380 1 +all+)
    (th1x-thresh-enable h 0 1)
    (check "host1x: syncpt FFFFFFFEh below thresh 1, no IRQ"
           (list (th1x-read h #x3080) (th1x-read h #x3380) (dev-irq h)) '(#xFFFFFFFE 1 0))
    (th1x-incr h 0)
    (th1x-incr h 0)
    (check "host1x: wraparound past 0 does not fire until 1" (list (th1x-read h #x3080) (dev-irq h)) '(0 0))
    (th1x-incr h 0)
    (check "host1x: reaching thresh 1 asserts dev-irq" (list (th1x-read h #x3080) (dev-irq h)) '(1 1))
    (th1x-thresh-ack h 0)
    (check "host1x: ack clears dev-irq" (dev-irq h) 0)
    ;; MMIO threshold mask (#x3058) and W1C status (#x3040)
    (th1x-write h #x3084 9 +all+)
    (th1x-write h #x3384 10 +all+)
    (th1x-write h #x3058 2 +all+)
    (th1x-incr h 1)
    (check "host1x MMIO mask+status fires and W1C acks"
           (list (th1x-read h #x3058) (th1x-read h #x3040) (dev-irq h)
                 (progn (th1x-write h #x3040 2 +all+) (list (th1x-read h #x3040) (dev-irq h))))
           '(2 2 1 (0 0)))))

(defun tegra-main ()
  (host-wmem-reserve 39)
  (test-i2c) (test-gpio) (test-mc) (test-sdmmc) (test-sparse) (test-emmc) (test-smmu) (test-dc) (test-dsi) (test-se) (test-tsec) (test-gm20b) (test-dfll) (test-xusb) (test-host1x)
  nil)

(tegra-main)
