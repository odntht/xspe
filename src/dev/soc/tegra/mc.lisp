;;;; mc.lisp - Tegra's memory controller (MC) and external memory controller (EMC) with its DRAM's mode registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; MC: the arbiter between the SoC's clients and DRAM. [HEKATE] bdk/mem/mc.c
;;;; and mc_t210.h (the T210 TRM "MC", not read here: *unverified* beyond
;;;; that use): its registers are configuration a driver writes and reads
;;;; back (the carveouts, the video protect region, the arbitration), with
;;;; these that do something:
;;;;
;;;;   10h SMMU_CONFIG: 1 turns on the SMMU's translation (TMC-TRANSLATE)
;;;;   1Ch SMMU_PTB_ASID, 20h SMMU_PTB_DATA: an ASID (6:0) chosen, then its
;;;;       page directory's entry read or written
;;;;   30h SMMU_TLB_FLUSH, 34h SMMU_PTC_FLUSH_0, 9B8h SMMU_PTC_FLUSH_1: kept
;;;;       (the model keeps no TLB or PTC: each access walks the tables)
;;;;   the clients' ASID registers (SDMMC1A at A94h, SDMMC2A A98h, SDMMC3A
;;;;       A9Ch, SDMMC4A AA0h, ...): bit 31 translates the client; byte T
;;;;       is the ASID of the device addresses T x 4 GiB on (only byte 0 for
;;;;       a client with 32-bit addresses). The GPU's two: GPU_ASID (AA8h),
;;;;       whose enable is hard-wired off, and GPUB_ASID (AACh), hard-wired on
;;;;       ([T210TRM] 18.11.1.135, 18.11.1.136): bit 31 reads so, whatever
;;;;       is written; the GM20B's accesses are GPUB's (gm20b.lisp)
;;;;   50h EMEM_CFG: the DRAM's size in MiB, which the machine reads to place
;;;;       its memory (MC-DRAM-MIB)
;;;;   65Ch IRAM_BOM, 660h IRAM_TOM: the window of IRAM the AHB clients
;;;;       reach (kept; every client of this model reaches all memory)
;;;;   200h CLIENT_HOTRESET_CTRL, 970h _CTRL_1: a client's FLUSH_ENABLE (kept);
;;;;   204h CLIENT_HOTRESET_STATUS, 974h _STATUS_1, read only: each
;;;;       client's bit is FLUSH_DONE (1) when its flush is done, and when
;;;;       no flush was requested ([T210TRM] 18.11.1.56, 18.11.1.57,
;;;;       18.11.1.115; the power-gating procedure, 12.2.7: software sets
;;;;       FLUSH_ENABLE and polls STATUS for 1). This MC has no pipe (each
;;;;       access is done at once), so a flush is done at once: the status
;;;;       reads FLUSH_DONE in every client's bit (the bits that the TRM
;;;;       names; the others 0)
;;;;
;;;; EMC: the DRAM's controller, [HEKATE] bdk/mem/sdram.c and emc_t210.h:
;;;; the timing and pad registers a DRAM bring-up writes are kept; these do
;;;; something:
;;;;
;;;;   28h TIMING_CONTROL: 1 latches the shadowed timings: done at once
;;;;   ECh MRR: a write (rank 31:30, mode register 23:16) reads the DRAM's
;;;;       mode register into its data (15:0) and sets MRR_DIVLD; a read
;;;;       clears it
;;;;   2B4h EMC_STATUS: MRR_DIVLD (20)
;;;;
;;;; The DRAM's mode registers (JESD209-4 LPDDR4, *unverified*): MR5 its
;;;; manufacturer (the model: 01h, Samsung), MR6 and MR7 revisions (0), MR8
;;;; its type, density and width (the model: 10h, 8 Gb per channel, x16).
;;;; Each of EMC0 and EMC1 (the two channels) is an instance of its own.

(in-package :dev.soc.tegra)

(defstruct (tegra-mc (:include dev) (:conc-name tmc-))
  (ptb (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))   ; each ASID's page directory entry
  (tlb-flushes 0 :type (unsigned-byte 32))
  (ptc-flushes 0 :type (unsigned-byte 32)))

(defun tmc-update-irq (m)
  (declare (type tegra-mc m))
  (setf (dev-irq m) (if (/= (logand (dev-reg m #x00) (dev-reg m #x04)) 0) 1 0))
  nil)

(defun tmc-reset (m)
  (declare (type tegra-mc m))
  (dev-reset m)
  (dotimes (i 128) (setf (aref (tmc-ptb m) i) 0))
  (setf (tmc-tlb-flushes m) 0 (tmc-ptc-flushes m) 0 (dev-irq m) 0)
  nil)

(defun tmc-read (m off)
  (declare (type tegra-mc m) (type u32 off))
  (cond ((= off #x20) (aref (tmc-ptb m) (ldb (byte 7 0) (dev-reg m #x1C))))
        ;; CLIENT_HOTRESET_STATUS: bits 31-29, 22, 20-17, 15, 14, 11, 9-6, 3-0 ([T210TRM] 18.11.1.57)
        ((= off #x204) #xE05ECBCF)
        ;; CLIENT_HOTRESET_STATUS_1: bits 13-11, 8-5, 2-0 ([T210TRM] 18.11.1.115)
        ((= off #x974) #x39E7)
        ((= off #xAA8) (logand (dev-read m off) #x7FFFFFFF))
        ((= off #xAAC) (logior (dev-read m off) #x80000000))
        (t (dev-read m off))))

;; The carve-outs' locks: a REG_CTRL whose bit 0 set disables the writes to its registers ([HEKATE] bdk/mem/mc_t210.h and
;; [AMS] tegra_mc.hpp: the offsets and WRITE_ACCESS; that a set one stays set until the reset is *unverified*).
;; EMEM_CFG_ACCESS_CTRL (664h) is no lock of these; what it stops is not described
(defun tmc-lock-of (off)
  "the REG_CTRL that locks the MC register at OFF, or 0: VIDEO_PROTECT's, IRAM_BOM and _TOM's, SEC_CARVEOUT's, MTS_CARVEOUT's"
  (declare (type u32 off))
  (case off
    ((#x648 #x64C #x978 #x650) #x650)
    ((#x65C #x660 #x964) #x964)
    ((#x670 #x674 #x9D4 #x678) #x678)
    ((#x9A0 #x9A4 #x9A8 #x9AC) #x9AC)
    (t 0)))

(defun tmc-write-ns (m off v mask ns)
  (declare (type tegra-mc m) (type u32 off v mask ns))
  (cond ((= off #x00) (dev-w1c m off v mask) (tmc-update-irq m))
        ((= off #x04) (dev-store m off v mask) (tmc-update-irq m))
        ((or (= off #x08) (= off #x0C)) nil)
        ((= off #x20)
         (let ((i (ldb (byte 7 0) (dev-reg m #x1C))))
           (setf (aref (tmc-ptb m) i) (dev-merge (aref (tmc-ptb m) i) v mask))))
        ((= off #x30) (dev-store m off v mask) (setf (tmc-tlb-flushes m) (wrap 32 (+ (tmc-tlb-flushes m) 1))))
        ((or (= off #x34) (= off #x9B8))
         (dev-store m off v mask)
         (setf (tmc-ptc-flushes m) (wrap 32 (+ (tmc-ptc-flushes m) 1))))
        ;; TZDRAM: its base (SECURITY_CFG0, bits 31-20), size (CFG1) and base above 4 GiB (CFG3), the secure world's to write
        ((or (= off #x070) (= off #x074) (= off #x9BC)) (when (= ns 0) (dev-store m off v mask)))
        ;; a carve-out whose lock is set takes no write, its lock neither
        ((and (/= (tmc-lock-of off) 0) (logbitp 0 (dev-reg m (tmc-lock-of off)))) nil)
        (t (dev-store m off v mask)))
  nil)

(defun tmc-write (m off v mask)
  (declare (type tegra-mc m) (type u32 off v mask))
  (tmc-write-ns m off v mask 0))

(defun tmc-dram-region-hit-p (pa base hi size-mb)
  "true if PA is in the SIZE-MB MiB from BASE (bits 31-20), HI the base's bits 33-32"
  (declare (type u64 pa) (type u32 base hi size-mb))
  (let ((mb (ldb (byte 13 0) size-mb)))
    (and (> mb 0)
         (let ((start (logior (ash (ldb (byte 2 0) hi) 32) (logand base #xFFF00000))))
           (and (>= pa start)
                (< (- pa start) (ash mb 20)))))))

(defun tmc-dram-denied-p (m pa ns)
  "true if non-secure access (NS /= 0) to physical DRAM address PA falls in TZDRAM or a locked carveout (UNVERIFIED)"
  (declare (type tegra-mc m) (type u64 pa) (type u32 ns))
  (and (/= ns 0)
       (or (tmc-dram-region-hit-p pa (dev-reg m #x070) (dev-reg m #x9BC) (dev-reg m #x074))
           (and (logbitp 0 (dev-reg m #x678))
                (tmc-dram-region-hit-p pa (dev-reg m #x670) (dev-reg m #x9D4) (dev-reg m #x674)))
           (and (logbitp 0 (dev-reg m #x9AC))
                (tmc-dram-region-hit-p pa (dev-reg m #x9A0) (dev-reg m #x9A8) (dev-reg m #x9A4))))))

;;; ---- the SMMU ([AMS] libmesosphere kern_k_device_page_table.cpp, the way
;;; Horizon's kernel builds its tables; the T210 TRM "SMMU" not read:
;;; *unverified* beyond that use) -----------------------------------------
;;; A device address has 34 bits. An entry is a word: bit 31 readable, 30
;;; writable, 29 non-secure, 28 a table, 21:0 a physical page number (34-bit
;;; physical addresses); valid when readable or writable. The ASID's entry
;;; (SMMU_PTB_DATA) gives its page directory: 1024 entries by device address
;;; bits 31:22, each a 4 MiB page, or a table of 1024 entries by bits 21:12,
;;; each a 4 KiB page.

(defconstant +tmc-dir-compat+ 0)
(defconstant +tmc-dir-read+   1)
(defconstant +tmc-dir-write+  2)
(defconstant +tmc-fault+      #xFFFFFFFFFFFFFFFF)

(defmacro tmc-entry-valid (e) `(/= (ldb (byte 2 30) ,e) 0))
(defmacro tmc-entry-base (e) `(ash (ldb (byte 22 0) ,e) 12))

(defun tmc-client-id (client-reg write-p)
  "Tegra210 MC client ID from tegra210-mc.h for ASID register offset CLIENT-REG and direction WRITE-P"
  (declare (type u32 client-reg))
  (cond ((= client-reg #x240) 1)                  ; display0a
        ((= client-reg #x270) (if write-p 59 29)) ; PPCS read=29 write=59
        ((= client-reg #xA94) (if write-p 100 96)) ; SDMMC1A read=96 write=100
        (t (logand client-reg #xFF))))

(defun tmc-perm-ok (e dir)
  "true if SMMU entry E permits transfer direction DIR (0=compat/unchecked, 1=read bit 31, 2=write bit 30)"
  (declare (type u32 e dir))
  (cond ((= dir +tmc-dir-write+) (logbitp 30 e))
        ((= dir +tmc-dir-read+)  (logbitp 31 e))
        (t t)))

(defun tmc-record-fault (m client va &optional (dir +tmc-dir-compat+) (entry 0))
  "latch MC_ERR_ADR / MC_ERR_STATUS / MC_INTSTATUS bit 10 (invalid SMMU page) per Linux drivers/memory/tegra
   and tegra210-mc.h: ERR_STATUS bits 30:28=6 (SMMU fault), bit 27=entry R (bit 31), bit 26=entry W (bit 30),
   bit 25=entry NS (bit 29), bits 21:20=VA[33:32], bit 16=write (access direction), bits 7:0=MC client ID"
  (declare (type tegra-mc m) (type u32 client dir entry) (type u64 va))
  (let ((write-p (= dir +tmc-dir-write+)))
    (setf (dev-reg m #x0C) (ldb (byte 32 0) va)
          (dev-reg m #x08) (logior (ash 6 28)
                                   (ash (ldb (byte 3 29) entry) 25)
                                   (ash (ldb (byte 2 32) va) 20)
                                   (if write-p (ash 1 16) 0)
                                   (tmc-client-id client write-p))
          (dev-reg m #x00) (logior (dev-reg m #x00) (ash 1 10))))
  (tmc-update-irq m)
  nil)

(defun tmc-translate-checked (m client va dir)
  "the physical address of client CLIENT's (its ASID register's offset) device address VA; VA itself when the
   SMMU is off or does not translate the client. DIR is 0 (+tmc-dir-compat+: no R/W check),
   1 (+tmc-dir-read+: check PDE/PTE bit 31 R), or 2 (+tmc-dir-write+: check PDE/PTE bit 30 W).
   Returns +tmc-fault+ on any SMMU fault."
  (declare (type tegra-mc m) (type u32 client dir) (type u64 va))
  (let ((reg (dev-reg m client)))
    (if (or (not (logbitp 0 (dev-reg m #x10))) (= client #xAA8) (and (not (logbitp 31 reg)) (/= client #xAAC)))
        va
        (let* ((asid (ldb (byte 7 (* 8 (ldb (byte 2 32) va))) reg))
               (ptb (aref (tmc-ptb m) asid))
               (pde (if (tmc-entry-valid ptb)
                        (dev-dma-read32 (+ (tmc-entry-base ptb) (* 4 (ldb (byte 10 22) va))))
                        0)))
          (cond ((or (not (tmc-entry-valid pde)) (not (tmc-perm-ok pde dir)))
                 (tmc-record-fault m client va dir (if (tmc-entry-valid pde) pde 0))
                 (dev-refuse m 1 "tegra mc: an SMMU fault: client " (hex client 3) " ASID " (hex asid 2)
                             " device address " (hex va 9) " (said once)")
                 +tmc-fault+)
                ((logbitp 28 pde)
                 (let ((pte (dev-dma-read32 (+ (tmc-entry-base pde) (* 4 (ldb (byte 10 12) va))))))
                   (if (and (tmc-entry-valid pte) (tmc-perm-ok pte dir))
                       (logior (tmc-entry-base pte) (ldb (byte 12 0) va))
                       (progn
                         (tmc-record-fault m client va dir (if (tmc-entry-valid pte) pte 0))
                         (dev-refuse m 1 "tegra mc: an SMMU fault: client " (hex client 3) " ASID " (hex asid 2)
                                     " device address " (hex va 9) " (said once)")
                         +tmc-fault+))))
                (t (+ (tmc-entry-base pde) (ldb (byte 22 0) va))))))))

(defun tmc-translate (m client va)
  "the physical address of client CLIENT's (its ASID register's offset) device address VA; VA itself when the
   SMMU is off or does not translate the client; on a fault (said once) VA"
  (declare (type tegra-mc m) (type u32 client) (type u64 va))
  (let ((pa (tmc-translate-checked m client va +tmc-dir-compat+)))
    (if (= pa +tmc-fault+) va pa)))

;; a translation keeps the page offset (bits 11:0; a 4 MiB page's base is a 4 KiB page's) and depends on the
;; page and the tables: computed once for each page by a loop that stores nothing (the DC's fetches,
;; dc.lisp); the fault it refuses is said once
(define-paged tmc-translate 2 12)

(defun tmc-dram-mib (m)
  "the DRAM's size in MiB, as EMEM_CFG says"
  (declare (type tegra-mc m))
  (dev-reg m #x50))

(defstruct (tegra-emc (:include dev) (:conc-name temc-)))

(defun temc-update-irq (e)
  "update EMC interrupt line from INTSTATUS (00h) and INTMASK (04h) (alula/tegra_slopemu emc.c, UNVERIFIED)"
  (declare (type tegra-emc e))
  (setf (dev-irq e) (if (/= (logand (dev-reg e #x00) (dev-reg e #x04)) 0) 1 0))
  nil)

(defun temc-reset (e)
  "reset EMC registers and IRQ line (alula/tegra_slopemu emc.c, UNVERIFIED)"
  (declare (type tegra-emc e))
  (dev-reset e)
  (setf (dev-irq e) 0)
  nil)

(defun temc-mode-register (n)
  "the DRAM's mode register N, as MRR reads it (MR6=05h per alula/tegra_slopemu Erista Samsung HB-MGCH, UNVERIFIED)"
  (declare (type u32 n))
  (cond ((= n 5) #x01)
        ((= n 6) #x05)
        ((= n 8) #x10)
        (t 0)))

(defun temc-read (e off)
  "the DRAM interface settled at once: INTSTATUS (00h) CLKCHANGE_COMPLETE (4); EMC_STATUS (2B4h) no timing
   update stalled (23), no power-down (5:4), no self-refresh (9:8), the request FIFO empty (0); DIG_DLL_STATUS
   (2C4h) the DLL locked (15) and its lock done (17) ([HEKATE] modules/hekate_libsys_minerva waits on these)"
  (declare (type tegra-emc e) (type u32 off))
  (cond ((= off #xEC)
         (let ((v (dev-reg e off)))
           (dev-clear-bits e #x2B4 (ash 1 20))
           v))
        ((= off #x28) 0)
        ((= off #x00) (logior (dev-read e off) #x10))
        ((= off #x2B4) (logior (logand (dev-read e off) (lognot (logior (ash 1 23) #x330))) 1))
        ((= off #x2C4) (logior (dev-read e off) #x28000))
        (t (dev-read e off))))

(defun temc-write (e off v mask)
  (declare (type tegra-emc e) (type u32 off v mask))
  (cond ((= off #xEC)
         (let ((w (dev-merge (dev-reg e off) v mask)))
           (setf (dev-reg e off) (logior (logand w #xFFFF0000) (temc-mode-register (ldb (byte 8 16) w))))
           (dev-set-bits e #x2B4 (ash 1 20))))
        ((= off #x2B4) nil)
        ((= off #x00) (dev-w1c e off v mask) (temc-update-irq e))
        ((= off #x04) (dev-store e off v mask) (temc-update-irq e))
        (t (dev-store e off v mask)))
  nil)
