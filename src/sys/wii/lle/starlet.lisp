;;;; starlet.lisp - Starlet (ARM926EJ-S) CPU state, memory map, IRQ line, and IPC for Wii LLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded only in XSPE_MODE=lle (XSPE_DEVICES=ON, XSPE_A32_BUS=ON, XSPE_A32_MODELS=arm926ej).
;;;; XSPE_MODE=hle builds do not load this file and reference no ARM symbols.
;;;;
;;;; Starlet is big-endian, from reset on (the ARM926EJ-S's pin BIGENDINIT): its programs are big-endian ELF
;;;; files ([MINI] mini.ld OUTPUT_FORMAT, starlet.mk), and what they share with Broadway, a big-endian CPU, lies in
;;;; memory as it is ([MINI] ipc.c). A word is a word on the bus; a half or a byte of a register counts from the
;;;; top: [MINI] hollywood.h has two halves of one word at 0D8B4228h and 0D8B422Ah.
;;;;
;;;; Starlet physical memory map ([MINI] mini.ld MEMORY, memory.c mem_initialize and dma_addr; the rest *(unverified)*):
;;;;   00000000-017FFFFF  MEM1 (24 MiB, shared with Broadway)
;;;;   0D000000-0D0FFFFF  Hollywood MMIO (shared mirror)
;;;;   0D400000-0D417FFF  Starlet internal SRAM: 64 KiB, then 32 KiB
;;;;   0D800000-0D8FFFFF  Hollywood MMIO (primary)
;;;;   10000000-13FFFFFF  MEM2 (64 MiB, shared with Broadway)
;;;;   FFFE0000-FFFFFFFF  the SRAM again: with HW_SRNPROT bit 5 set its 64 KiB at FFFF0000h and its 32 KiB at
;;;;                      FFFE0000h. With it clear the other way round *(unverified, and [WIIBREW] says otherwise: "Enables
;;;;                      the SRAM mirror at 0xfffe0000 when set", so there would be nothing then)*. [MINI] dma_addr
;;;;                      changes 0D4xxxxxh and 0DCxxxxxh over with the bit too; here 0D400000h stays and 0DC00000h
;;;;                      answers nothing *(unverified)*
;;;;   FFFF0000-FFFF0FFF  boot0 ROM (4 KiB, read-only) over it while HW_BOOT0 bit 12 is clear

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

(defun starlet-high-sram-offset (addr)
  "where the SRAM's mirror at FFFE0000h-FFFFFFFFh has ADDR, from the SRAM's start: bit 5 of HW_SRNPROT changes its two
   parts over ([MINI] memory.c dma_addr, for the bit set; clear *(unverified)*, see the header); at
   +STARLET-SRAM-SIZE+ or past it nothing is there"
  (declare (type u32 addr))
  (logand (if (/= (logand sys.gc::*hw-srnprot* #x20) 0) (logxor addr #x10000) addr) #x1FFFF))

(defun starlet-high-p (addr)
  "true if ADDR lies in the SRAM's mirror (or in boot0's ROM over it)"
  (declare (type u32 addr))
  (and (>= addr #xFFFE0000) (< (starlet-high-sram-offset addr) +starlet-sram-size+)))

(defun starlet-boot0-p (addr)
  "true if ADDR reads boot0's ROM now"
  (declare (type u32 addr))
  (and (>= addr +starlet-high-base+) (< (- addr +starlet-high-base+) +starlet-boot0-size+)
       (= (starlet-boot0-active-p) 1)))

(defun starlet-mmio-shift (addr bytes)
  "how far the half (BYTES 2) or the byte (1) at ADDR lies above its register's bit 0"
  (declare (type u32 addr bytes))
  (ash (- 4 bytes (logand addr (- 4 bytes))) 3))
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
  "the 32-bit word at OFF of Starlet's internal SRAM"
  (declare (type u32 off))
  (if (<= (+ off 4) +starlet-sram-size+)
      (logior (ash (aref *starlet-sram* off) 24)
              (ash (aref *starlet-sram* (+ off 1)) 16)
              (ash (aref *starlet-sram* (+ off 2)) 8)
              (aref *starlet-sram* (+ off 3)))
      0))
(defun starlet-sram-write32 (off val)
  "write the 32-bit word VAL at OFF of Starlet's internal SRAM"
  (declare (type u32 off val))
  (when (<= (+ off 4) +starlet-sram-size+)
    (setf (aref *starlet-sram* off)       (logand (ash val -24) #xFF)
          (aref *starlet-sram* (+ off 1)) (logand (ash val -16) #xFF)
          (aref *starlet-sram* (+ off 2)) (logand (ash val -8) #xFF)
          (aref *starlet-sram* (+ off 3)) (logand val #xFF)))
  nil)
(defun starlet-boot0-read8 (off)
  (declare (type u32 off))
  (if (< off +starlet-boot0-size+)
      (aref *starlet-boot0* off)
      0))

(defun starlet-boot0-write32 (off val)
  "write the 32-bit word VAL into the boot0 ROM image at OFF"
  (declare (type u32 off val))
  (when (<= (+ off 4) +starlet-boot0-size+)
    (setf (aref *starlet-boot0* off)       (logand (ash val -24) #xFF)
          (aref *starlet-boot0* (+ off 1)) (logand (ash val -16) #xFF)
          (aref *starlet-boot0* (+ off 2)) (logand (ash val -8) #xFF)
          (aref *starlet-boot0* (+ off 3)) (logand val #xFF)))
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
  "true if PA points to Starlet internal SRAM (0D400000h-0D417FFFh or its mirror)."
  (declare (type u32 pa))
  (or (and (>= pa +starlet-sram-base+) (< pa (+ +starlet-sram-base+ +starlet-sram-size+)))
      (starlet-high-p pa)))
(defun starlet-sram-byte (pa)
  "the byte at PA of the SRAM or its mirror, boot0's ROM where it lies over it"
  (declare (type u32 pa))
  (cond ((< pa +starlet-high-base+)
         (starlet-sram-read8 (if (>= pa #xFFFE0000) (starlet-high-sram-offset pa) (- pa +starlet-sram-base+))))
        ((starlet-boot0-p pa) (starlet-boot0-read8 (- pa +starlet-high-base+)))
        (t (starlet-sram-read8 (starlet-high-sram-offset pa)))))

(defun starlet-sram-set-byte (pa val)
  "write the byte VAL at PA of the SRAM or its mirror; boot0's ROM keeps what it has"
  (declare (type u32 pa) (type u8 val))
  (cond ((< pa #xFFFE0000) (starlet-sram-write8 (- pa +starlet-sram-base+) val))
        ((starlet-boot0-p pa) nil)
        (t (starlet-sram-write8 (starlet-high-sram-offset pa) val)))
  nil)

(defun sys.gc::hw-dma-ram-p (pa)
  "true if PA points to MEM1, MEM2, or Starlet internal SRAM."
  (declare (type u32 pa))
  (or (sys.gc::mem1-p pa 8)
      (sys.gc::mem2-p pa 8)
      (starlet-sram-addr-p pa)))

(defun sys.gc::hw-dma-read8 (pa)
  "read 1 byte from MEM1, MEM2, or Starlet internal SRAM for Hollywood DMA engines."
  (declare (type u32 pa))
  (if (starlet-sram-addr-p pa) (starlet-sram-byte pa) (sys.gc::gc-read8 pa)))
(defun sys.gc::hw-dma-write8 (pa val)
  "write 1 byte VAL to MEM1, MEM2, or Starlet internal SRAM for Hollywood DMA engines."
  (declare (type u32 pa) (type u8 val))
  (if (starlet-sram-addr-p pa) (starlet-sram-set-byte pa val) (sys.gc::gc-write8 pa val))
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

(defun starlet-mem-p (addr)
  "true if ADDR lies in MEM1 or MEM2, whose words Broadway's accessors read (big-endian, as Starlet's)"
  (declare (type u32 addr))
  (or (< addr +mem1-size+) (and (>= addr +mem2-base+) (< addr (+ +mem2-base+ +mem2-size+)))))

(defun starlet-no-device ()
  "an address nothing answers: counted, it reads 0"
  (setq *starlet-unmapped* (+ *starlet-unmapped* 1))
  nil)

(defun starlet-phys-read8 (addr)
  (declare (type u32 addr))
  (cond ((starlet-mem-p addr) (sys.gc::gc-read8 addr))
        ((starlet-sram-addr-p addr) (starlet-sram-byte addr))
        ((= (starlet-mmio-p addr) 1)
         (logand (ash (starlet-mmio-read32 (logand addr #xFFFFFFFC)) (- (starlet-mmio-shift addr 1))) #xFF))
        (t (starlet-no-device) 0)))

(defun starlet-mmio-write-part (addr val bytes)
  "a half or a byte of a register written: the rest of its word goes with it as it reads"
  (declare (type u32 addr val bytes))
  (let* ((aligned (logand addr #xFFFFFFFC)) (shift (starlet-mmio-shift addr bytes))
         (mask (wrap 32 (ash (if (= bytes 1) #xFF #xFFFF) shift))))
    (declare (type u32 aligned shift mask))
    (starlet-mmio-write32 aligned (logior (logandc2 (starlet-mmio-read32 aligned) mask)
                                          (logand (wrap 32 (ash val shift)) mask))))
  nil)

(defun starlet-phys-write8 (addr val)
  (declare (type u32 addr) (type u8 val))
  (cond ((starlet-mem-p addr) (sys.gc::gc-write8 addr val))
        ((starlet-sram-addr-p addr) (starlet-sram-set-byte addr val))
        ((= (starlet-mmio-p addr) 1) (starlet-mmio-write-part addr val 1))
        (t (starlet-no-device)))
  nil)

(defun starlet-phys-read16 (addr)
  (declare (type u32 addr))
  (let ((a (logand addr #xFFFFFFFE)))
    (declare (type u32 a))
    (cond ((starlet-mem-p a) (sys.gc::gc-read16 a))
          ((= (starlet-mmio-p a) 1)
           (logand (ash (starlet-mmio-read32 (logand a #xFFFFFFFC)) (- (starlet-mmio-shift a 2))) #xFFFF))
          (t (logior (ash (starlet-phys-read8 a) 8) (starlet-phys-read8 (wrap 32 (+ a 1))))))))

(defun starlet-phys-write16 (addr val)
  (declare (type u32 addr) (type u16 val))
  (let ((a (logand addr #xFFFFFFFE)))
    (declare (type u32 a))
    (cond ((starlet-mem-p a) (sys.gc::gc-write16 a val))
          ((= (starlet-mmio-p a) 1) (starlet-mmio-write-part a val 2))
          (t (starlet-phys-write8 a (logand (ash val -8) #xFF))
             (starlet-phys-write8 (wrap 32 (+ a 1)) (logand val #xFF)))))
  nil)

(defun starlet-phys-read32 (addr)
  (declare (type u32 addr))
  (let ((a (logand addr #xFFFFFFFC)))
    (declare (type u32 a))
    (cond ((starlet-mem-p a) (sys.gc::gc-read32 a))
          ((= (starlet-mmio-p a) 1) (starlet-mmio-read32 a))
          ((starlet-sram-addr-p a)
           (cond ((starlet-boot0-p a)
                  (logior (ash (starlet-sram-byte a) 24) (ash (starlet-sram-byte (+ a 1)) 16)
                          (ash (starlet-sram-byte (+ a 2)) 8) (starlet-sram-byte (+ a 3))))
                 ((>= a #xFFFE0000) (starlet-sram-read32 (starlet-high-sram-offset a)))
                 (t (starlet-sram-read32 (- a +starlet-sram-base+)))))
          (t (starlet-no-device) 0))))

(defun starlet-phys-write32 (addr val)
  (declare (type u32 addr val))
  (let ((a (logand addr #xFFFFFFFC)))
    (declare (type u32 a))
    (cond ((starlet-mem-p a) (sys.gc::gc-write32 a val))
          ((= (starlet-mmio-p a) 1) (starlet-mmio-write32 a val))
          ((starlet-sram-addr-p a)
           (cond ((starlet-boot0-p a) nil)
                 ((>= a #xFFFE0000) (starlet-sram-write32 (starlet-high-sram-offset a) val))
                 (t (starlet-sram-write32 (- a +starlet-sram-base+) val))))
          (t (starlet-no-device))))
  nil)

(defun starlet-read8 (addr)
  (declare (type u32 addr))
  (let ((pa (starlet-mmu-translate *starlet* addr 0)))
    (declare (type s64 pa))
    (if (< pa 0) 0 (starlet-phys-read8 (wrap 32 pa)))))

(defun starlet-write8 (addr val)
  (declare (type u32 addr) (type u8 val))
  (let ((pa (starlet-mmu-translate *starlet* addr 0)))
    (declare (type s64 pa))
    (when (>= pa 0)
      (starlet-phys-write8 (wrap 32 pa) val)))
  nil)

(defun starlet-read16 (addr)
  (declare (type u32 addr))
  (let* ((fetch-p *starlet-fetch-pending*)
         (pa (progn (setq *starlet-fetch-pending* 0)
                    (starlet-mmu-translate *starlet* addr fetch-p))))
    (declare (type u8 fetch-p) (type s64 pa))
    (if (< pa 0)
        (if (= fetch-p 1) #x46C0 0)
        (starlet-phys-read16 (wrap 32 pa)))))

(defun starlet-write16 (addr val)
  (declare (type u32 addr) (type u16 val))
  (let ((pa (starlet-mmu-translate *starlet* addr 0)))
    (declare (type s64 pa))
    (when (>= pa 0)
      (starlet-phys-write16 (wrap 32 pa) val)))
  nil)

(defun starlet-read32 (addr)
  (declare (type u32 addr))
  (let* ((fetch-p *starlet-fetch-pending*)
         (pa (progn (setq *starlet-fetch-pending* 0)
                    (starlet-mmu-translate *starlet* addr fetch-p))))
    (declare (type u8 fetch-p) (type s64 pa))
    (if (< pa 0)
        (if (= fetch-p 1) #xE1A00000 0)
        (starlet-phys-read32 (wrap 32 pa)))))

(defun starlet-write32 (addr val)
  (declare (type u32 addr val))
  (let ((pa (starlet-mmu-translate *starlet* addr 0)))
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
        ;; V, the high vectors, and B, big-endian: two pins of the core, and no program may change B later (cp15.lisp)
        (aref (arm-cp15 *starlet*) +cp15-control+)
        (logior (aref (arm-cp15 *starlet*) +cp15-control+) #x2080))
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
