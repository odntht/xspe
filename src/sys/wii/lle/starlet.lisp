;;;; starlet.lisp - Starlet (ARM926EJ-S) CPU state, memory map, IRQ line, and IPC for Wii LLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded only in XSPE_MODE=lle (XSPE_DEVICES=ON, XSPE_A32_BUS=ON, XSPE_A32_MODELS=arm926ej).
;;;; XSPE_MODE=hle builds do not load this file and reference no ARM symbols.
;;;;
;;;; Starlet physical memory map (UNVERIFIED live):
;;;;   00000000-017FFFFF  MEM1 (24 MiB, shared with Broadway)
;;;;   0D000000-0D0FFFFF  Hollywood MMIO (shared mirror)
;;;;   0D400000-0D417FFF  Starlet internal SRAM (96 KiB)
;;;;   0D800000-0D8FFFFF  Hollywood MMIO (primary)
;;;;   10000000-13FFFFFF  MEM2 (64 MiB, shared with Broadway)
;;;;   FFFF0000-FFFF0FFF  boot0 ROM (4 KiB, read-only) while HW_BOOT0 bit 12 is clear
;;;;   FFFF0000-FFFF7FFF  Starlet internal SRAM mirror (32 KiB; HW_SRNPROT bit 5 selects low/high)

(in-package :sys.wii.lle)

(defconstant +starlet-sram-size+  #x18000)    ; 96 KiB internal SRAM
(defconstant +starlet-boot0-size+ #x01000)    ; 4 KiB boot0 ROM
(defconstant +starlet-sram-base+  #x0D400000)
(defconstant +starlet-high-base+  #xFFFF0000)
(defconstant +starlet-hw-base+    #x0D800000)
(defconstant +starlet-hw-mirror+  #x0D000000)

(declaim (type arm *starlet*)
         (type (simple-array u8 (#x18000)) *starlet-sram*)
         (type (simple-array u8 (#x01000)) *starlet-boot0*)
         (type u8 *starlet-fetch-pending* *starlet-ppc-was-reset*)
         (type u64 *starlet-insns* *starlet-unmapped*))

(defparameter *starlet* (make-arm))
(defparameter *starlet-sram* (make-array #x18000 :element-type 'u8 :initial-element 0))
(defparameter *starlet-boot0* (make-array #x01000 :element-type 'u8 :initial-element 0))
(defparameter *starlet-fetch-pending* 0)
(defparameter *starlet-insns* 0)
(defparameter *starlet-unmapped* 0)
(defparameter *starlet-ppc-was-reset* 0)

(defun starlet-boot0-active-p ()
  "1 if HW_BOOT0 bit 12 (boot0 disable) is clear, else 0."
  (if (= (logand sys.gc::*hw-boot0* #x1000) 0) 1 0))

(defun starlet-be-p ()
  "1 if CP15 SCTLR bit 7 (B, big-endian) is set, else 0.
Note: isa.a32 cp15.lisp currently refuses guest MCR writes to B (returns :unpredictable)
and executes LE instructions only; this hook selects BE/LE bus data byte order."
  (if (/= (logand (aref (arm-cp15 *starlet*) +cp15-control+) #x80) 0)
      1
      0))

(defun starlet-bswap16 (v)
  (declare (type u16 v))
  (logior (ash (logand v #xFF) 8)
          (logand (ash v -8) #xFF)))

(defun starlet-bswap32 (v)
  (declare (type u32 v))
  (logior (ash (logand v #xFF) 24)
          (ash (logand (ash v -8) #xFF) 16)
          (ash (logand (ash v -16) #xFF) 8)
          (logand (ash v -24) #xFF)))

(defun starlet-high-sram-offset (addr)
  "Offset inside *STARLET-SRAM* for high mirror FFFF0000h-FFFF7FFFh (HW_SRNPROT bit 5, SRAM_MIRROR)."
  (declare (type u32 addr))
  (logand (if (/= (logand sys.gc::*hw-srnprot* #x20) 0) (logxor addr #x10000) addr) #x1FFFF))
(defun starlet-high-p (addr)
  (declare (type u32 addr))
  (and (>= addr #xFFFE0000) (< (starlet-high-sram-offset addr) +starlet-sram-size+)))

(defun starlet-mmio-p (addr)
  "1 if ADDR lies in Hollywood MMIO (0D000000h-0D0FFFFFh or 0D800000h-0D8FFFFFh)."
  (declare (type u32 addr))
  (if (or (and (>= addr #x0D000000) (< addr #x0D100000))
          (and (>= addr #x0D800000) (< addr #x0D900000)))
      1
      0))

(defun starlet-update-irqs ()
  "Drive Starlet ARM926EJ-S IRQ/FIQ lines from (HW_ARMIRQFLAG & HW_ARMIRQMASK/HW_ARMFIQMASK)."
  (setf (arm-irq-line *starlet*)
        (if (/= (logand sys.gc::*hw-arm-irq-flag* sys.gc::*hw-arm-irq-mask*) 0)
            1
            0)
        (arm-fiq-line *starlet*)
        (if (/= (logand sys.gc::*hw-arm-irq-flag* sys.gc::*hw-arm-fiq-mask*) 0)
            1
            0))
  nil)

(defun starlet-sram-read8 (off)
  (declare (type u32 off))
  (if (< off +starlet-sram-size+)
      (aref *starlet-sram* off)
      0))

(defun starlet-sram-write8 (off val)
  (declare (type u32 off) (type u8 val))
  (when (< off +starlet-sram-size+)
    (setf (aref *starlet-sram* off) val))
  nil)

(defun starlet-sram-read32 (off)
  "Read 32-bit word from Starlet internal SRAM at OFF (honors CP15 SCTLR.B)."
  (declare (type u32 off))
  (if (<= (+ off 4) +starlet-sram-size+)
      (let ((w (logior (aref *starlet-sram* off)
                       (ash (aref *starlet-sram* (+ off 1)) 8)
                       (ash (aref *starlet-sram* (+ off 2)) 16)
                       (ash (aref *starlet-sram* (+ off 3)) 24))))
        (declare (type u32 w))
        (if (= (starlet-be-p) 1) (starlet-bswap32 w) w))
      0))

(defun starlet-sram-write32 (off val)
  "Write 32-bit word VAL to Starlet internal SRAM at OFF (honors CP15 SCTLR.B)."
  (declare (type u32 off val))
  (when (<= (+ off 4) +starlet-sram-size+)
    (let ((w (if (= (starlet-be-p) 1) (starlet-bswap32 val) val)))
      (declare (type u32 w))
      (setf (aref *starlet-sram* off)       (logand w #xFF)
            (aref *starlet-sram* (+ off 1)) (logand (ash w -8) #xFF)
            (aref *starlet-sram* (+ off 2)) (logand (ash w -16) #xFF)
            (aref *starlet-sram* (+ off 3)) (logand (ash w -24) #xFF))))
  nil)

(defun starlet-boot0-read8 (off)
  (declare (type u32 off))
  (if (< off +starlet-boot0-size+)
      (aref *starlet-boot0* off)
      0))

(defun starlet-boot0-write32 (off val)
  "Write little-endian 32-bit word VAL into boot0 ROM image at OFF."
  (declare (type u32 off val))
  (when (<= (+ off 4) +starlet-boot0-size+)
    (setf (aref *starlet-boot0* off)       (logand val #xFF)
          (aref *starlet-boot0* (+ off 1)) (logand (ash val -8) #xFF)
          (aref *starlet-boot0* (+ off 2)) (logand (ash val -16) #xFF)
          (aref *starlet-boot0* (+ off 3)) (logand (ash val -24) #xFF)))
  nil)

(defun starlet-load-boot0 (src len)
  "Copy up to 4 KiB from flat guest memory address SRC (length LEN) into boot0 ROM."
  (declare (type u32 src len))
  (let ((n (if (< len +starlet-boot0-size+) len +starlet-boot0-size+)))
    (declare (type u32 n))
    (dotimes (i n)
      (setf (aref *starlet-boot0* i) (mem-read 8 (wrap 32 (+ src i))))))
  nil)

(defun starlet-set-otp-word (idx val)
  "Write 32-bit word VAL into Hollywood OTP slot IDX (0..31)."
  (declare (type u32 idx val))
  (when (< idx 32)
    (setf (aref sys.gc::*hw-otp* idx) val))
  nil)

(defun starlet-set-seeprom-word (idx val)
  "Write 16-bit word VAL into Hollywood 93C56 SEEPROM slot IDX (0..127)."
  (declare (type u32 idx) (type u16 val))
  (sys.gc::hw-set-seeprom-word idx val)
  nil)

(defun starlet-nand-poke8 (page off val)
  "Write byte VAL into Hollywood NAND backing PAGE (mod 64) at byte offset OFF (0..2047)."
  (declare (type u32 page off) (type u8 val))
  (when (< off sys.gc::+hw-nand-page-size+)
    (setf (aref sys.gc::*hw-nand-data* (+ (ash (logand page 63) 11) off)) val))
  nil)

(defun starlet-sdhc-poke8 (ch off val)
  "Write byte VAL into Hollywood SDHC0/SDHC1 backing buffer at byte offset OFF (0..8191)."
  (declare (type u32 ch off) (type u8 val))
  (when (and (< ch 2) (< off sys.gc::+hw-sdhc-data-size+))
    (setf (aref sys.gc::*hw-sdhc-data*
                (+ (if (= ch 0) 0 sys.gc::+hw-sdhc-data-size+) off))
          val))
  nil)

;;; ---- SRAM-Capable Hollywood DMA Hooks (NAND / AES / SHA) --------------------------------

(defun starlet-sram-addr-p (pa)
  "true if PA points to Starlet internal SRAM (0D400000h-0D417FFFh or FFFF0000h-FFFF7FFFh mirror)."
  (declare (type u32 pa))
  (or (and (>= pa +starlet-sram-base+) (< pa (+ +starlet-sram-base+ +starlet-sram-size+)))
      (starlet-high-p pa)))

(defun sys.gc::hw-dma-ram-p (pa)
  "true if PA points to MEM1, MEM2, or Starlet internal SRAM."
  (declare (type u32 pa))
  (or (sys.gc::mem1-p pa 8)
      (sys.gc::mem2-p pa 8)
      (starlet-sram-addr-p pa)))

(defun sys.gc::hw-dma-read8 (pa)
  "read 1 byte from MEM1, MEM2, or Starlet internal SRAM for Hollywood DMA engines."
  (declare (type u32 pa))
  (cond
    ((and (>= pa +starlet-sram-base+) (< pa (+ +starlet-sram-base+ +starlet-sram-size+)))
     (starlet-sram-read8 (- pa +starlet-sram-base+)))
    ((starlet-high-p pa)
     (if (and (< (wrap 32 (- pa +starlet-high-base+)) +starlet-boot0-size+)
              (= (starlet-boot0-active-p) 1))
         (starlet-boot0-read8 (- pa +starlet-high-base+))
         (starlet-sram-read8 (starlet-high-sram-offset pa))))
    (t (sys.gc::gc-read8 pa))))

(defun sys.gc::hw-dma-write8 (pa val)
  "write 1 byte VAL to MEM1, MEM2, or Starlet internal SRAM for Hollywood DMA engines."
  (declare (type u32 pa) (type u8 val))
  (cond
    ((and (>= pa +starlet-sram-base+) (< pa (+ +starlet-sram-base+ +starlet-sram-size+)))
     (starlet-sram-write8 (- pa +starlet-sram-base+) val))
    ((starlet-high-p pa)
     (unless (and (< (wrap 32 (- pa +starlet-high-base+)) +starlet-boot0-size+)
                  (= (starlet-boot0-active-p) 1))
       (starlet-sram-write8 (starlet-high-sram-offset pa) val)))
    (t (sys.gc::gc-write8 pa val)))
  nil)

(defun starlet-mmio-read32 (addr)
  (declare (type u32 addr))
  (sys.gc::hw-read32 (logand addr #xFFFFF)))

(defun starlet-mmio-write32 (addr val)
  "Starlet-side Hollywood MMIO write with bidirectional IPC control and ARM IRQ update."
  (declare (type u32 addr val))
  (let ((off (logand addr #xFFFFF)))
    (declare (type u32 off))
    (cond
      ((= off #x00C)
       ;; HW_IPC_ARMCTRL:
       ;;   bit 0 X1  (W1C by ARM) -> clears X1 in ARMCTRL/PPCCTRL
       ;;   bit 1 Y2  (W1S by ARM) -> sets Y2 in ARMCTRL/PPCCTRL; IRQs PPC if PPCCTRL.IY2 (bit 5)
       ;;   bit 2 Y1  (W1S by ARM) -> sets Y1 in ARMCTRL/PPCCTRL; IRQs PPC if PPCCTRL.IY1 (bit 4)
       ;;   bit 3 X2  (W1C by ARM) -> clears X2 in ARMCTRL/PPCCTRL
       ;;   bit 4 IY1 (R/W ARM IRQ enable on X1)
       ;;   bit 5 IY2 (R/W ARM IRQ enable on X2)
       (let* ((clr (logand val #x09))
              (set (logand val #x06))
              (arm-ctrl (logior (logandc2 (logand sys.gc::*ipc-armctrl* #x0F) clr)
                                set
                                (logand val #x30)))
              (ppc-ctrl (logior (logandc2 (logand sys.gc::*ipc-ppcctrl* #x0F) clr)
                                set
                                (logand sys.gc::*ipc-ppcctrl* #x30))))
         (declare (type u32 clr set arm-ctrl ppc-ctrl))
         (setq sys.gc::*ipc-armctrl* arm-ctrl
               sys.gc::*ipc-ppcctrl* ppc-ctrl)
         (when (or (and (/= (logand set #x04) 0) (/= (logand ppc-ctrl #x10) 0))
                   (and (/= (logand set #x02) 0) (/= (logand ppc-ctrl #x20) 0)))
           (setq sys.gc::*hw-ppc-irq-flag*
                 (logior sys.gc::*hw-ppc-irq-flag* sys.gc::+hw-irq-ipc+)))
         (sys.gc::hw-update-irqs)
         (starlet-update-irqs)))
      ((= off #x038)
       (setq sys.gc::*hw-arm-irq-flag* (logandc2 sys.gc::*hw-arm-irq-flag* val))
       (starlet-update-irqs))
      ((= off #x03C)
       (setq sys.gc::*hw-arm-irq-mask* val)
       (starlet-update-irqs))
      ((= off #x040)
       (setq sys.gc::*hw-arm-fiq-mask* val)
       (starlet-update-irqs))
      (t (sys.gc::hw-write32 off val)
         (starlet-update-irqs))))
  nil)

(defun starlet-phys-read8 (addr)
  (declare (type u32 addr))
  (cond
    ((< addr +mem1-size+)
     (sys.gc::gc-read8 addr))
    ((and (>= addr +mem2-base+) (< addr (+ +mem2-base+ +mem2-size+)))
     (sys.gc::gc-read8 addr))
    ((and (>= addr +starlet-sram-base+) (< addr (+ +starlet-sram-base+ +starlet-sram-size+)))
     (starlet-sram-read8 (- addr +starlet-sram-base+)))
    ((starlet-high-p addr)
     (if (and (< (wrap 32 (- addr +starlet-high-base+)) +starlet-boot0-size+)
              (= (starlet-boot0-active-p) 1))
         (starlet-boot0-read8 (- addr +starlet-high-base+))
         (starlet-sram-read8 (starlet-high-sram-offset addr))))
    ((= (starlet-mmio-p addr) 1)
     (let ((shift (ash (logand (if (= (starlet-be-p) 1) (logxor addr 3) addr) 3) 3)))
       (declare (type u32 shift))
       (logand (ash (starlet-mmio-read32 (logand addr #xFFFFFFFC)) (- shift)) #xFF)))
    (t (setq *starlet-unmapped* (+ *starlet-unmapped* 1)) 0)))

(defun starlet-phys-write8 (addr val)
  (declare (type u32 addr) (type u8 val))
  (cond
    ((< addr +mem1-size+)
     (sys.gc::gc-write8 addr val))
    ((and (>= addr +mem2-base+) (< addr (+ +mem2-base+ +mem2-size+)))
     (sys.gc::gc-write8 addr val))
    ((and (>= addr +starlet-sram-base+) (< addr (+ +starlet-sram-base+ +starlet-sram-size+)))
     (starlet-sram-write8 (- addr +starlet-sram-base+) val))
    ((starlet-high-p addr)
     (unless (and (< (wrap 32 (- addr +starlet-high-base+)) +starlet-boot0-size+)
                  (= (starlet-boot0-active-p) 1))
       (starlet-sram-write8 (starlet-high-sram-offset addr) val)))
    ((= (starlet-mmio-p addr) 1)
     (let* ((aligned (logand addr #xFFFFFFFC))
            (shift (ash (logand (if (= (starlet-be-p) 1) (logxor addr 3) addr) 3) 3))
            (mask (logand (ash #xFF shift) #xFFFFFFFF))
            (cur (starlet-mmio-read32 aligned)))
       (declare (type u32 aligned shift mask cur))
       (starlet-mmio-write32 aligned (logior (logandc2 cur mask)
                                             (ash (logand val #xFF) shift)))))
    (t (setq *starlet-unmapped* (+ *starlet-unmapped* 1))))
  nil)

(defun starlet-phys-read16 (addr)
  (declare (type u32 addr))
  (let ((a (logand addr #xFFFFFFFE)))
    (declare (type u32 a))
    (cond
      ((or (and (< a +mem1-size+) (<= (+ a 2) +mem1-size+))
           (and (>= a +mem2-base+) (<= (+ a 2) (+ +mem2-base+ +mem2-size+))))
       (let ((h (logior (sys.gc::gc-read8 a)
                        (ash (sys.gc::gc-read8 (wrap 32 (+ a 1))) 8))))
         (declare (type u16 h))
         (if (= (starlet-be-p) 1) (starlet-bswap16 h) h)))
      ((= (starlet-mmio-p a) 1)
       (let ((shift (ash (logand (if (= (starlet-be-p) 1) (logxor a 2) a) 2) 3)))
         (declare (type u32 shift))
         (logand (ash (starlet-mmio-read32 (logand a #xFFFFFFFC)) (- shift)) #xFFFF)))
      (t
       (let ((h (logior (starlet-phys-read8 a)
                        (ash (starlet-phys-read8 (wrap 32 (+ a 1))) 8))))
         (declare (type u16 h))
         (if (= (starlet-be-p) 1) (starlet-bswap16 h) h))))))

(defun starlet-phys-write16 (addr val)
  (declare (type u32 addr) (type u16 val))
  (let ((a (logand addr #xFFFFFFFE)))
    (declare (type u32 a))
    (cond
      ((or (and (< a +mem1-size+) (<= (+ a 2) +mem1-size+))
           (and (>= a +mem2-base+) (<= (+ a 2) (+ +mem2-base+ +mem2-size+))))
       (let ((h (if (= (starlet-be-p) 1) (starlet-bswap16 val) val)))
         (declare (type u16 h))
         (sys.gc::gc-write8 a (logand h #xFF))
         (sys.gc::gc-write8 (wrap 32 (+ a 1)) (logand (ash h -8) #xFF))))
      ((= (starlet-mmio-p a) 1)
       (let* ((aligned (logand a #xFFFFFFFC))
              (shift (ash (logand (if (= (starlet-be-p) 1) (logxor a 2) a) 2) 3))
              (mask (logand (ash #xFFFF shift) #xFFFFFFFF))
              (cur (starlet-mmio-read32 aligned)))
         (declare (type u32 aligned shift mask cur))
         (starlet-mmio-write32 aligned (logior (logandc2 cur mask)
                                               (ash (logand val #xFFFF) shift)))))
      (t
       (let ((h (if (= (starlet-be-p) 1) (starlet-bswap16 val) val)))
         (declare (type u16 h))
         (starlet-phys-write8 a (logand h #xFF))
         (starlet-phys-write8 (wrap 32 (+ a 1)) (logand (ash h -8) #xFF))))))
  nil)

(defun starlet-phys-read32 (addr)
  (declare (type u32 addr))
  (let ((a (logand addr #xFFFFFFFC)))
    (declare (type u32 a))
    (cond
      ((= (starlet-mmio-p a) 1)
       (starlet-mmio-read32 a))
      ((and (>= a +starlet-sram-base+) (<= (+ a 4) (+ +starlet-sram-base+ +starlet-sram-size+)))
       (starlet-sram-read32 (- a +starlet-sram-base+)))
      ((starlet-high-p a)
       (if (and (< (wrap 32 (- a +starlet-high-base+)) +starlet-boot0-size+)
                (= (starlet-boot0-active-p) 1))
           (let* ((o (- a +starlet-high-base+))
                  (w (logior (aref *starlet-boot0* o)
                             (ash (aref *starlet-boot0* (+ o 1)) 8)
                             (ash (aref *starlet-boot0* (+ o 2)) 16)
                             (ash (aref *starlet-boot0* (+ o 3)) 24))))
             (declare (type u32 o w))
             (if (= (starlet-be-p) 1) (starlet-bswap32 w) w))
           (starlet-sram-read32 (starlet-high-sram-offset a))))
      ((or (and (< a +mem1-size+) (<= (+ a 4) +mem1-size+))
           (and (>= a +mem2-base+) (<= (+ a 4) (+ +mem2-base+ +mem2-size+))))
       (let ((w (logior (sys.gc::gc-read8 a)
                        (ash (sys.gc::gc-read8 (wrap 32 (+ a 1))) 8)
                        (ash (sys.gc::gc-read8 (wrap 32 (+ a 2))) 16)
                        (ash (sys.gc::gc-read8 (wrap 32 (+ a 3))) 24))))
         (declare (type u32 w))
         (if (= (starlet-be-p) 1) (starlet-bswap32 w) w)))
      (t (setq *starlet-unmapped* (+ *starlet-unmapped* 1)) 0))))

(defun starlet-phys-write32 (addr val)
  (declare (type u32 addr val))
  (let ((a (logand addr #xFFFFFFFC)))
    (declare (type u32 a))
    (cond
      ((= (starlet-mmio-p a) 1)
       (starlet-mmio-write32 a val))
      ((and (>= a +starlet-sram-base+) (<= (+ a 4) (+ +starlet-sram-base+ +starlet-sram-size+)))
       (starlet-sram-write32 (- a +starlet-sram-base+) val))
      ((starlet-high-p a)
       (unless (and (< (wrap 32 (- a +starlet-high-base+)) +starlet-boot0-size+)
                    (= (starlet-boot0-active-p) 1))
         (starlet-sram-write32 (starlet-high-sram-offset a) val)))
      ((or (and (< a +mem1-size+) (<= (+ a 4) +mem1-size+))
           (and (>= a +mem2-base+) (<= (+ a 4) (+ +mem2-base+ +mem2-size+))))
       (let ((w (if (= (starlet-be-p) 1) (starlet-bswap32 val) val)))
         (declare (type u32 w))
         (sys.gc::gc-write8 a (logand w #xFF))
         (sys.gc::gc-write8 (wrap 32 (+ a 1)) (logand (ash w -8) #xFF))
         (sys.gc::gc-write8 (wrap 32 (+ a 2)) (logand (ash w -16) #xFF))
         (sys.gc::gc-write8 (wrap 32 (+ a 3)) (logand (ash w -24) #xFF))))
      (t (setq *starlet-unmapped* (+ *starlet-unmapped* 1)))))
  nil)

(defun starlet-read8 (addr)
  (declare (type u32 addr))
  (let ((pa (starlet-mmu-translate *starlet* *starlet-sram* addr 0)))
    (declare (type s64 pa))
    (if (< pa 0) 0 (starlet-phys-read8 (wrap 32 pa)))))

(defun starlet-write8 (addr val)
  (declare (type u32 addr) (type u8 val))
  (let ((pa (starlet-mmu-translate *starlet* *starlet-sram* addr 0)))
    (declare (type s64 pa))
    (when (>= pa 0)
      (starlet-phys-write8 (wrap 32 pa) val)))
  nil)

(defun starlet-read16 (addr)
  (declare (type u32 addr))
  (let* ((fetch-p *starlet-fetch-pending*)
         (pa (progn (setq *starlet-fetch-pending* 0)
                    (starlet-mmu-translate *starlet* *starlet-sram* addr fetch-p))))
    (declare (type u8 fetch-p) (type s64 pa))
    (if (< pa 0)
        (if (= fetch-p 1) #x46C0 0)
        (starlet-phys-read16 (wrap 32 pa)))))

(defun starlet-write16 (addr val)
  (declare (type u32 addr) (type u16 val))
  (let ((pa (starlet-mmu-translate *starlet* *starlet-sram* addr 0)))
    (declare (type s64 pa))
    (when (>= pa 0)
      (starlet-phys-write16 (wrap 32 pa) val)))
  nil)

(defun starlet-read32 (addr)
  (declare (type u32 addr))
  (let* ((fetch-p *starlet-fetch-pending*)
         (pa (progn (setq *starlet-fetch-pending* 0)
                    (starlet-mmu-translate *starlet* *starlet-sram* addr fetch-p))))
    (declare (type u8 fetch-p) (type s64 pa))
    (if (< pa 0)
        (if (= fetch-p 1) #xE1A00000 0)
        (starlet-phys-read32 (wrap 32 pa)))))

(defun starlet-write32 (addr val)
  (declare (type u32 addr val))
  (let ((pa (starlet-mmu-translate *starlet* *starlet-sram* addr 0)))
    (declare (type s64 pa))
    (when (>= pa 0)
      (starlet-phys-write32 (wrap 32 pa) val)))
  nil)

(defun starlet-reset ()
  "Reset Starlet ARM926EJ-S, clear internal SRAM/boot0, and start at high vector FFFF0000h."
  (dotimes (i +starlet-sram-size+)
    (setf (aref *starlet-sram* i) 0))
  (dotimes (i +starlet-boot0-size+)
    (setf (aref *starlet-boot0* i) 0))
  (arm-reset *starlet*)
  (setf (arm-cpsr *starlet*) #xD3
        (arm-pc *starlet*) +starlet-high-base+
        (arm-vbase *starlet*) +starlet-high-base+
        (aref (arm-cp15 *starlet*) +cp15-control+)
        (logior (aref (arm-cp15 *starlet*) +cp15-control+) #x2080)) ; V, and B: the pin BIGENDINIT
  (setq *starlet-insns* 0
        *starlet-unmapped* 0
        *starlet-ppc-was-reset* 0
        *starlet-mmu-faults* 0
        *starlet-fetch-pending* 0
        sys.gc::*starlet-ipc-lle* 0)
  (starlet-tlb-flush)
  (starlet-update-irqs)
  nil)

(defun starlet-set-ipc-lle (on)
  "Enable (1) or disable (0) dual-CPU Hollywood IPC LLE mode (disables HLE IOS dispatch)."
  (declare (type u8 on))
  (setq sys.gc::*starlet-ipc-lle* on)
  nil)

(defun starlet-step (n)
  "Step Starlet (ARM926EJ-S) for N instructions."
  (declare (type u32 n))
  (dotimes (i n)
    (sys.gc::hw-check-alarm)
    (starlet-update-irqs)
    (setq *starlet-fetch-pending* 1)
    (arm-step-of arm926ej *starlet*)
    (setq *starlet-fetch-pending* 0)
    (when (/= (arm-exc *starlet*) 0)
      (arm-take-exception *starlet*))
    (setq *starlet-insns* (+ *starlet-insns* 1)))
  nil)

(defun starlet-step-dual (ppc-steps arm-per-ppc)
  "Interleave Broadway and Starlet execution: PPC-STEPS Broadway steps, each followed by ARM-PER-PPC Starlet steps."
  (declare (type u32 ppc-steps arm-per-ppc))
  (let ((cpu sys.gc::*cpu*)
        (cpi sys.gc::*cpi*))
    (declare (type u32 cpi))
    (dotimes (i ppc-steps)
      (if (sys.gc::hw-ppc-in-reset-p)
          (setq *starlet-ppc-was-reset* 1
                sys.gc::*now* (+ sys.gc::*now* cpi))
          (progn
            (when (/= *starlet-ppc-was-reset* 0)
              (setq *starlet-ppc-was-reset* 0))
            (if (= (sys.gc::take-interrupt cpu) 0)
                (sys.gc::gc-step-one cpu cpi)
                (setq sys.gc::*now* (+ sys.gc::*now* cpi)))))
      (when (>= sys.gc::*now* sys.gc::*next-event*)
        (sys.gc::run-events))
      (starlet-step arm-per-ppc)))
  nil)

;;; ---- isa.a32 Bus Callbacks (XSPE_A32_BUS) ----------------------------------------------

(defun arm-bus-read8 (addr)
  (declare (type u32 addr))
  (starlet-read8 addr))

(defun arm-bus-read16 (addr)
  (declare (type u32 addr))
  (starlet-read16 addr))

(defun arm-bus-read32 (addr)
  (declare (type u32 addr))
  (starlet-read32 addr))

(defun arm-bus-read64 (addr)
  (declare (type u32 addr))
  (let* ((lo (starlet-read32 addr))
         (hi (if (= (arm-exc *starlet*) 0) (starlet-read32 (wrap 32 (+ addr 4))) 0)))
    (declare (type u32 lo hi))
    (logior lo (ash hi 32))))

(defun arm-bus-write8 (addr val)
  (declare (type u32 addr) (type u8 val))
  (starlet-write8 addr val)
  nil)

(defun arm-bus-write16 (addr val)
  (declare (type u32 addr) (type u16 val))
  (starlet-write16 addr val)
  nil)

(defun arm-bus-write32 (addr val)
  (declare (type u32 addr val))
  (starlet-write32 addr val)
  nil)

(defun arm-bus-write64 (addr val)
  (declare (type u32 addr) (type u64 val))
  (starlet-write32 addr (logand val #xFFFFFFFF))
  (when (= (arm-exc *starlet*) 0)
    (starlet-write32 (wrap 32 (+ addr 4)) (logand (ash val -32) #xFFFFFFFF)))
  nil)

(defun arm-cp15-written (c key v)
  (declare (type arm c) (type u32 key v) (ignore c v))
  (when (or (= key #x0100) ; SCTLR
            (= key #x0200) ; TTBR0
            (= key #x0300) ; DACR
            (= (logand key #x0F00) #x0800)) ; c8 TLB invalidate operations
    (starlet-tlb-flush))
  nil)
