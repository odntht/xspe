;;;; bpmp.lisp - the BPMP: an ARM7TDMI running the payload from IRAM, its every access on the T210's bus; the display shown.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The T210's boot and power processor is an ARM7TDMI ([HEKATE] runs on
;;;; it: its link script targets ARMv4T). src/isa/a32 with the model arm7tdmi
;;;; and the a32-bus switch: ARM-BUS-READ8 .. ARM-BUS-WRITE64 are defined
;;;; again here over the SoC's bus (SOC-READ, SOC-WRITE, src/sys/nx/soc), so
;;;; that IRAM, DRAM and every device window are what the CPU reaches. The
;;;; ARM7TDMI has no unaligned access on its bus: a halfword's or a word's
;;;; address drops its low bits here (an unaligned LDR's rotation is the
;;;; model's).
;;;;
;;;; The payload starts as RCM leaves it: the CPU at reset (Supervisor mode,
;;;; ARM state, IRQ and FIQ masked) with the pc at the payload, 4001_0000h.
;;;;
;;;; The CCPLEX (sys/nx/ccplex) runs beside it: an instruction of each of its
;;;; running cores for each of the BPMP's (CCPLEX-STEP); then one of the APE's
;;;; ADSP, a Cortex-A9 (sys/nx/adsp, ADSP-STEP), when it runs. The a32 bus is
;;;; the ADSP's (ADSP-READ-ANY, ADSP-WRITE-ANY) while *APE-MASTER* is 1.
;;;;
;;;; Time: the machine's microseconds (the TMR, the RTC, the display's
;;;; frames) follow the instructions run, +INSNS-PER-US+ to the microsecond:
;;;; not the BPMP's 408 MHz (its cycles are not modelled), a rate that keeps
;;;; a driver's waits short in instructions. A frame of the run loop is the
;;;; display's, 16 667 µs; at its end the DC's window A, if it shows a
;;;; picture, goes to the presenter turned as the console's panel is
;;;; mounted (BPMP-SHOW).
;;;;
;;;; An exception the payload raises (an undefined instruction, an SVC, an
;;;; abort) is taken through the vectors at 0: there is no boot ROM there,
;;;; so a payload that raises one stops the run, said with the registers.

(in-package :sys.nx.bpmp)

(defconstant +insns-per-us+ 32)
(defconstant +frame-us+ 16667)

(declaim (type arm *bpmp*) (type u64 *bpmp-insns* *bpmp-next-frame*) (type u32 *bpmp-stop* *bpmp-tick*))
(defparameter *bpmp* (make-arm))
(defparameter *bpmp-insns* 0)
(defparameter *bpmp-next-frame* +frame-us+)
(defparameter *bpmp-stop* 0)          ; 0 running, 1 a limit, 3 an exception
(defparameter *bpmp-tick* 0)          ; instructions since the last microsecond

;;; ---- the bus ---------------------------------------------------------------------------------------

(defun arm-bus-read8 (a)
  (declare (type u32 a))
  (if (= *ape-master* 1) (adsp-read-any a 1) (soc-read a 1)))
(defun arm-bus-read16 (a)
  (declare (type u32 a))
  (if (= *ape-master* 1) (adsp-read-any a 2) (soc-read (logand a #xFFFFFFFE) 2)))
(defun arm-bus-read32 (a)
  (declare (type u32 a))
  (if (= *ape-master* 1) (adsp-read-any a 4) (soc-read (logand a #xFFFFFFFC) 4)))
(defun arm-bus-read64 (a)
  (declare (type u32 a))
  (if (= *ape-master* 1)
      (logior (adsp-read-any a 4) (ash (adsp-read-any (wrap 32 (+ a 4)) 4) 32))
      (let ((w (logand a #xFFFFFFFC)))
        (logior (soc-read w 4) (ash (soc-read (wrap 32 (+ w 4)) 4) 32)))))
(defun arm-bus-write8 (a v)
  (declare (type u32 a) (type u8 v))
  (if (= *ape-master* 1) (adsp-write-any a 1 v) (soc-write a 1 v))
  nil)
(defun arm-bus-write16 (a v)
  (declare (type u32 a) (type u16 v))
  (if (= *ape-master* 1) (adsp-write-any a 2 v) (soc-write (logand a #xFFFFFFFE) 2 v))
  nil)
(defun arm-bus-write32 (a v)
  (declare (type u32 a) (type u32 v))
  (if (= *ape-master* 1) (adsp-write-any a 4 v) (soc-write (logand a #xFFFFFFFC) 4 v))
  nil)
(defun arm-bus-write64 (a v)
  (declare (type u32 a) (type u64 v))
  (if (= *ape-master* 1)
      (progn (adsp-write-any a 4 (ldb (byte 32 0) v)) (adsp-write-any (wrap 32 (+ a 4)) 4 (ldb (byte 32 32) v)))
      (let ((w (logand a #xFFFFFFFC)))
        (soc-write w 4 (ldb (byte 32 0) v))
        (soc-write (wrap 32 (+ w 4)) 4 (ldb (byte 32 32) v))))
  nil)

;;; ---- reset and the run loop ------------------------------------------------------------------------

(defun bpmp-sync-lines ()
  "sync T210 LIC COP IRQ/FIQ lines into ARM7TDMI and wake FLOW_CTLR COP halt on pending interrupt (UNVERIFIED live boot)"
  (let ((c *bpmp*)
        (irq (lic-cop-irq-pending-p))
        (fiq (lic-cop-fiq-pending-p)))
    (setf (arm-irq-line c) irq
          (arm-fiq-line c) fiq)
    (when (and (= (flow-cop-halted-p) 1) (/= (logior irq fiq) 0))
      (flow-cop-wake)))
  nil)

(defun bpmp-reset (pc)
  "the CPU at reset, its pc at PC"
  (declare (type u32 pc))
  (let ((c *bpmp*))
    (arm-reset-of arm7tdmi c)
    (setf (arm-pc c) pc (arm-exc c) 0))
  (bpmp-sync-lines)
  (setq *bpmp-insns* 0 *bpmp-next-frame* +frame-us+ *bpmp-stop* 0 *bpmp-tick* 0)
  (ccplex-reset)
  (adsp-power-reset)
  nil)

(defun bpmp-say-regs ()
  (let ((c *bpmp*))
    (host-write-string "bpmp:")
    (dotimes (i 15) (host-write-string " r") (host-write-udec i) (host-write-string "=") (host-write-hex (aref (arm-r c) i) 8))
    (host-write-string " cpsr=") (host-write-hex (arm-cpsr c) 8)
    (host-newline)))

(defun bpmp-evp-dispatch (cpu vec-kind)
  "if T210 EVP_COP_*_VECTOR[VEC-KIND] is non-zero (or iROM is loaded, falling back to low vector VEC-KIND*4),
   wake from FLOW halt and vector CPU there (UNVERIFIED live boot)"
  (declare (type arm cpu) (type u32 vec-kind))
  (let* ((evp (evp-cop-vector vec-kind))
         (vec (if (/= evp 0) evp (if (= *soc-irom-loaded* 1) (ash vec-kind 2) 0))))
    (declare (type u32 evp vec))
    (if (or (/= evp 0) (= *soc-irom-loaded* 1))
        (progn
          (flow-cop-wake)
          (setf (arm-pc cpu) vec (arm-exc cpu) 0)
          1)
        0)))

(defun bpmp-handle-exception (cpu)
  "dispatch UND/SWI/PABT/DABT through T210 EVP_COP_*_VECTOR (or low vector when iROM is loaded); otherwise stop with diagnostics (UNVERIFIED live boot)"
  (declare (type arm cpu))
  (let* ((e (arm-exc cpu))
         (kind (cond ((= e +exc-illegal+) 1)
                     ((= e +exc-syscall+) 2)
                     ((= e +exc-breakpoint+) 3)
                     ((= e +exc-alignment+) 4)
                     (t 0))))
    (if (and (/= kind 0) (or (/= (evp-cop-vector kind) 0) (= *soc-irom-loaded* 1)))
        (progn
          (arm-take-exception-of arm7tdmi cpu)
          (bpmp-evp-dispatch cpu kind))
        (bpmp-stop-exception)))
  nil)

(defun bpmp-stop-exception ()
  (let* ((c *bpmp*) (pc (arm-pc c)) (e (arm-exc c)))
    (say 0 "bpmp: exception " (udec e) " (1 undefined, 2 unpredictable, 3 svc, 4 bkpt, 5 alignment) at "
         (hex pc 8) ": " (hex (if (logbitp 5 (arm-cpsr c)) (soc-read pc 2) (soc-read pc 4)) 8)
         " after " (udec *bpmp-insns*) " instructions")
    (bpmp-say-regs)
    (setq *bpmp-stop* 3))
  nil)

(defun bpmp-say-words (pc)
  "the 272 bytes up to 16 past PC, a word a line"
  (declare (type u32 pc))
  (let ((at (logand (- pc #x100) #xFFFFFFFC)))
    (say 0 "bpmp: the 272 bytes from " (hex at 8) ":")
    (dotimes (k 68) (say 0 "  " (hex (soc-read (+ at (* 4 k)) 4) 8))))
  nil)

(defparameter *bpmp-spset* (make-array 24 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *bpmp-spset-n* 0)
(declaim (type (simple-array (unsigned-byte 32) (24)) *bpmp-spset*) (type u32 *bpmp-spset-n*))
(defparameter *bpmp-wild-said* 0)
(defparameter *bpmp-sp-said* 0)
(declaim (type (unsigned-byte 8) *bpmp-sp-said*))
(declaim (type (unsigned-byte 8) *bpmp-wild-said*))

(defun bpmp-say-reset ()
  "the whole machine is about to reset: what asked for it, PMC 840h (where the secure monitor leaves the
   reason of an error reboot, [AMS] pkg1_error_types.hpp), and where each processor stands"
  (say 0 "nx soc: the machine resets, source " (udec *soc-pmc-reset-src*)
       " (1 a watchdog, 3 PMC_CNTRL's MAIN_RST), at " (udec *soc-us*) " us; PMC 840h "
       (hex (dev-reg *pmc* #x840) 8) "; the BPMP at " (hex (arm-pc *bpmp*) 8))
  (dotimes (n +ccplex-cores+)
    (when (/= (soc-cpu-running n) 0) (ccplex-say-core n)))
  nil)

(defun bpmp-run-frame (limit)
  "the BPMP until the display's frame ends (16 667 µs of the machine's time), LIMIT instructions in all
   (0: none) or an exception -> 1 when the frame ended"
  (declare (type u64 limit))
  (let ((c *bpmp*))
    (loop while (and (= *bpmp-stop* 0) (< *soc-us* *bpmp-next-frame*)) do
      (bpmp-sync-lines)
      (when (= (flow-cop-halted-p) 0)
        (let ((from (arm-pc c))
              (sp0 (aref (arm-r c) 13))
              (fiq-take (and (= (arm-fiq-line c) 1) (= (logand (arm-cpsr c) #x40) 0)))
              (irq-take (and (= (arm-irq-line c) 1) (= (logand (arm-cpsr c) #x80) 0))))
          (arm-step-of arm7tdmi c)
          (cond ((and fiq-take (= (arm-pc c) #x1C)) (bpmp-evp-dispatch c 7))
                ((and (not fiq-take) irq-take (= (arm-pc c) #x18)) (bpmp-evp-dispatch c 6)))
          ;; the stack pointer set outright (moved over 4 KiB): the last 8 places, for the reports below
          (let ((sp1 (aref (arm-r c) 13)))
            (when (> (if (> sp1 sp0) (- sp1 sp0) (- sp0 sp1)) #x1000)
              (let ((k (logand *bpmp-spset-n* 7)))
                (setf (aref *bpmp-spset* (* 3 k)) from (aref *bpmp-spset* (+ (* 3 k) 1)) sp1
                      (aref *bpmp-spset* (+ (* 3 k) 2)) (arm-cpsr c))
                (setq *bpmp-spset-n* (+ *bpmp-spset-n* 1)))))
          ;; the first fall to the boot ROM's low page from code that ran elsewhere: said once, with the
          ;; registers (a payload's wild jump; the BPMP's code lives in IRAM, DRAM or the boot ROM's high half)
          (when (and (= *bpmp-sp-said* 0) (< (aref (arm-r c) 13) #x40000000) (>= (aref (arm-r c) 13) #x3F000000))
            (setq *bpmp-sp-said* 1)
            (say 0 "bpmp: the stack below IRAM at " (hex from 8) " after " (udec *bpmp-insns*) " instructions")
            (bpmp-say-regs)
            (dotimes (j (min 8 *bpmp-spset-n*))
              (let ((k (* 3 (logand (- *bpmp-spset-n* 1 j) 7))))
                (say 0 "bpmp: sp set at " (hex (aref *bpmp-spset* k) 8) " to " (hex (aref *bpmp-spset* (+ k 1)) 8)
                     " cpsr " (hex (aref *bpmp-spset* (+ k 2)) 8))))
            (say 0 "bpmp: the last device accesses:")
            (soc-say-accesses)
            (say 0 "bpmp: the stack's code addresses, from its top:")
            (let ((a #x40000FFC))
              (loop while (>= a #x40000000) do
                (let ((w (soc-read a 4)))
                  (when (and (>= w #x40001000) (< w #x40040000) (logbitp 0 w)) (say 0 "  " (hex a 8) ": " (hex w 8))))
                (setq a (- a 4))))
            (bpmp-say-words from)
            (bpmp-say-words (aref (arm-r c) 14)))
          (when (and (= *bpmp-wild-said* 0) (= *soc-irom-loaded* 0) (< (arm-pc c) #x1000) (>= from #x1000))
            (setq *bpmp-wild-said* 1)
            (say 0 "bpmp: a jump from " (hex from 8) " to " (hex (arm-pc c) 8) " after " (udec *bpmp-insns*)
                 " instructions")
            (bpmp-say-regs)
            (bpmp-say-words from))))
      (ccplex-step)
      (adsp-step)
      (when (/= *soc-pmc-reset-req* 0)
        (bpmp-say-reset)
        (soc-pmc-reboot)
        (nx-cpu-direct-reset))
      (setq *bpmp-insns* (+ *bpmp-insns* 1) *bpmp-tick* (+ *bpmp-tick* 1))
      (when (>= *bpmp-tick* +insns-per-us+)
        (setq *bpmp-tick* 0)
        (soc-advance 1))
      (unless (= (arm-exc c) 0) (bpmp-handle-exception c))
      (when (and (/= limit 0) (>= *bpmp-insns* limit)) (setq *bpmp-stop* 1))))
  (if (>= *soc-us* *bpmp-next-frame*)
      (progn (setq *bpmp-next-frame* (+ *bpmp-next-frame* +frame-us+)) (bpmp-show) 1)
      0))

;;; ---- the display -----------------------------------------------------------------------------------

(defun bpmp-show ()
  "the DC's window A to the presenter as the console shows it: the 720 x 1280 panel is mounted on its side,
   so the picture turns a quarter clockwise, 1280 x 720; black while it shows nothing"
  (let ((d *dc*))
    (if (and (fb-shown-p d) (= (present:present-picture (fb-height d) (fb-width d)) 1))
        (let ((bpp (if (= (fb-format d) +fb-rgb565+) 2 4)) (w (fb-height d)) (h (fb-width d)))
          ;; the picture's (X, Y) is the window's (Y, height - 1 - X)
          (dotimes (y h)
            (dotimes (x w)
              (present:present-picture-put (+ (* y w) x)
                (logior #xFF000000 (tdc-fetch d *mc* (+ (* (- w 1 x) (fb-stride d)) (* y bpp)))))))
          (present:present-show))
        (present:present-show-black)))
  nil)

(defun bpmp-say-summary ()
  (say 0 "bpmp: instructions " (udec *bpmp-insns*) ", machine time " (udec (floor *soc-us* 1000)) " ms, pc "
       (hex (arm-pc *bpmp*) 8) ", display frames " (udec (fb-frames *dc*)) ", unmapped accesses "
       (udec *soc-unmapped*) ", the last at " (hex *soc-last-unmapped* 8)
       "; the last device register read " (hex *soc-last-read* 8))
  (if (fb-shown-p *dc*)
      (say 0 "bpmp: the display shows " (udec (fb-width *dc*)) " x " (udec (fb-height *dc*)) " at "
           (hex (fb-addr *dc*) 8) ", hash " (hex (tdc-hash *dc* *mc*) 8))
      (say 0 "bpmp: the display shows nothing"))
  (let ((card (sdhci-card *sdmmc1*)))
    (when (sd-present-p card)
      (say 0 "bpmp: the SD card: " (udec (floor (* 512 (sd-blocks card)) 1048576)) " MiB, "
           (udec (sd-written card)) " blocks written in its overlay"))))

;;; ---- the machine's boot-direct hooks (src/sys/nx/main.lisp) -----------------------------------------

(defun nx-cpu-direct-reset ()
  (bpmp-reset (if (= *soc-irom-loaded* 1) +irom+ #x40010000)))

(defun nx-run-direct (limit)
  "a frame of the BPMP -> 0 go on, 1 a limit reached, 3 an exception"
  (declare (type u64 limit))
  (bpmp-run-frame limit)
  *bpmp-stop*)

(defun nx-direct-insns () *bpmp-insns*)
(defun nx-direct-summary () (bpmp-say-summary) (ccplex-say-summary) (adsp-say-summary))
