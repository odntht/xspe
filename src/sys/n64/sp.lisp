;;;; sp.lisp - the RSP's interface: DMEM and IMEM, the SP registers, their DMA, status, signals, semaphore; the RSP's runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/rsp/rsp.c (the SP interface and its DMA) and
;;;; src/rsp/rsp_core.c (rsp_run, rsp_sync, the BREAK), include/aether64/
;;;; rsp.h and n64.h (n64_advance) ([N64BREW] "Reality Signal Processor").
;;;;
;;;; DMEM and IMEM are 4 KiB each at 0400_0000h and 0400_1000h of the core's
;;;; guest memory, mirrored through 0400_0000h-0403_FFFFh for the CPU. The
;;;; registers at 0404_0000h:
;;;;
;;;;   00h SP_MEM_ADDR   the DMEM/IMEM address (bit 12 selects IMEM)
;;;;   04h SP_DRAM_ADDR  the RDRAM address
;;;;   08h SP_RD_LEN     written: a DMA RDRAM -> SP memory
;;;;   0Ch SP_WR_LEN     written: a DMA SP memory -> RDRAM
;;;;   10h SP_STATUS     read: halt (0), broke (1), DMA busy (2) and full (3),
;;;;                     IO full (4), single step (5), interrupt on break (6),
;;;;                     the signals 0-7 (7-14); written: clear/set pairs
;;;;   14h SP_DMA_FULL, 18h SP_DMA_BUSY
;;;;   1Ch SP_SEMAPHORE  read: the value, then it is set; written: cleared
;;;;   0408_0000h SP_PC  (12 bits), 0408_0004h SP_IBIST
;;;;
;;;; A DMA length register packs three fields: bits 11:0 the bytes of a row
;;;; less one (rounded up to 8), 19:12 the rows less one, 31:20 the RDRAM
;;;; bytes skipped between rows. The SP side wraps in its 4 KiB bank. The
;;;; DMA is done at once (a gap: its time, and DMA_BUSY while it runs, are
;;;; not described); then the address registers point past it and the
;;;; length reads FF8h with the count 0.
;;;;
;;;; The RSP (src/isa/mips, model rsp) runs at the RCP's clock, 2/3 of the
;;;; CPU's: after each CPU step of N PClocks it gets 2N/3 RCP cycles, one
;;;; instruction a cycle (its pipeline's stalls are not described), so the
;;;; two processors run in step; on a host thread of its own (rspthr.lisp)
;;;; it gets them a window of PClocks at a time. Its own accesses to these registers (its
;;;; COP0, RSP-COP0-READ and -WRITE) and its DMEM and IMEM are the same
;;;; state the CPU sees. A BREAK (+exc-break+ in mips-exc) halts it, sets
;;;; BROKE and, with interrupt on break, raises the SP interrupt; an MTC0 of
;;;; its own that halts it leaves +rsp-halt+ (bus.lisp), which ends its
;;;; run. The machine clears mips-exc before the RSP runs again.
;;;;
;;;; A task done in HLE (the n64-gfx switch, src/sys/n64/gfx): when the
;;;; CPU starts the RSP (SP_STATUS's halt cleared), RSP-HLE-START may watch
;;;; the boot (*RSP-HLE* 2): the RSP runs rspboot, and RSP-HLE-BOOTED sees
;;;; each step. At the microcode's start the HLE may take the task (1):
;;;; then the RSP does not run its instructions until RSP-HLE-FINISH, at
;;;; the event EV-SP-TASK, has done the task and ended it as the microcode
;;;; would (or given the rest of it to the RSP). These are defined again by
;;;; the HLE area; here they do nothing. SP-DMA-WRITTEN tells the HLE's
;;;; check build of each word a DMA writes to RDRAM.
;;;;
;;;; A build that recompiles the RSP (src/rec/n64x86.lisp, on x86-64)
;;;; defines RSP-BLOCK-STEPS again: the run takes its blocks,
;;;; each no longer than what is left of the budget, so that they run the
;;;; same instructions in the same cycles as steps; and RSP-IMEM-WRITTEN,
;;;; which every write into IMEM calls (a DMA, the CPU's stores, the boot),
;;;; so that its blocks, kept by their words, are compared again.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defconstant +dmem+ #x04000000)
(defconstant +imem+ #x04001000)

(defconstant sp-halt #x1)
(defconstant sp-broke #x2)
(defconstant sp-dma-busy #x4)
(defconstant sp-dma-full #x8)
(defconstant sp-intr-break #x40)

(declaim (type u32 *sp-mem-addr* *sp-dram-addr* *sp-rd-len* *sp-wr-len* *sp-status* *sp-semaphore*
               *rsp-budget* *sp-rdram-writes*)
         (type u64 *rsp-insns*))
(defparameter *sp-mem-addr* 0)
(defparameter *sp-dram-addr* 0)
(defparameter *sp-rd-len* 0)
(defparameter *sp-wr-len* 0)
(defparameter *sp-status* sp-halt)
(defparameter *sp-semaphore* 0)
(defparameter *rsp-budget* 0)          ; RCP cycles owed, in thirds of a PClock
(defparameter *sp-rdram-writes* 0)     ; SP DMA writes into RDRAM (lets CPU idle skip notice RDRAM writes)
(defparameter *rsp-insns* 0)
(declaim (type u8 *rsp-hle* *rsp-yield-on-obs* *rsp-idle-stopped*))
(defparameter *rsp-hle* 0)             ; 1: a task in HLE runs, the RSP's instructions wait;
                                       ; 2: rspboot runs on the RSP, RSP-HLE-BOOTED sees each step
(defparameter *rsp-yield-on-obs* 0)    ; 1 while RSP runs ahead of an idling CPU (bus.lisp yields on MI/DMA/event)
(defparameter *rsp-idle-stopped* 0)    ; 1 when RSP-RUN-UNTIL-OBS stopped early on an observable change

(declaim (notinline rsp-hle-start rsp-hle-booted rsp-hle-finish))
(defun rsp-hle-start () 0)             ; defined again by src/sys/n64/gfx: 2 when it watches the boot
(defun rsp-hle-booted (pc)             ; the RSP stepped from PC: 1 when the HLE takes the task
  (declare (type u32 pc) (ignore pc))
  0)
(defun rsp-hle-finish () nil)          ; the task's end (the event EV-SP-TASK)
(declaim (notinline sp-dma-written))
(defun sp-dma-written (a v)              ; the graphics HLE's check: a DMA wrote V at RDRAM A
  (declare (type u32 a) (type u64 v) (ignore a v))
  nil)
(declaim (type u8 *rsp-runner* *rsp-imem-new*) (notinline rsp-block-steps rsp-imem-written rsp-spu-open rsp-spu-steps rsp-spu-home rsp-spu-close))
(defparameter *rsp-runner* 0 "who runs the RSP's instructions: 0 the CPU's host, in blocks; 1 an SPU (rspspu.lisp)")
(defparameter *rsp-imem-new* 1 "1: IMEM was written since the runner looked at it")
(define-run-variables *rsp-runner* *rsp-imem-new*)
(defun rsp-spu-open (check)              ; defined again by rspspu.lisp, on LV2: the SPU's thread -> 0
  (declare (type u32 check))
  (if (= check 0) 0 (progn (say 0 "rsp: --rsp-spu-check " (udec check) ": this kit has no SPU to run the RSP on") -1)))
(defun rsp-spu-steps (cpu max)           ; defined again there: instructions run, 0: the next is the PPU's
  (declare (type mips cpu) (type u32 max) (ignore cpu max)) 0)
(defun rsp-spu-home (cpu) (declare (type mips cpu) (ignore cpu)) nil) ; and again: what the SPU has of CPU's registers comes back
(defun rsp-spu-close () nil)             ; defined again there: the thread's end, and what it did
(defmacro rsp-imem-changed (addr nbytes)
  `(progn (setq *rsp-imem-new* 1) (rsp-imem-written ,addr ,nbytes)))
(defun rsp-block-steps (cpu max)         ; defined again by the RSP's recompiler (header): instructions run, 0 none
  (declare (type mips cpu) (type u32 max) (ignore cpu max))
  0)
(defun rsp-imem-written (addr nbytes)    ; NBYTES written at IMEM offset ADDR (wrapping); defined again (header)
  (declare (type u32 addr nbytes) (ignore addr nbytes))
  nil)

(defun sp-reset ()
  (setq *sp-mem-addr* 0 *sp-dram-addr* 0 *sp-rd-len* 0 *sp-wr-len* 0 *sp-status* sp-halt *sp-semaphore* 0
        *rsp-budget* 0 *sp-rdram-writes* 0 *rsp-insns* 0 *rsp-hle* 0
        *rsp-yield-on-obs* 0 *rsp-idle-stopped* 0)
  (guest-zero +dmem+ #x2000)
  (rsp-imem-changed 0 #x1000)
  (rsp-set-pc *rsp* 0)
  nil)

;;; ---- the RSP's runs ------------------------------------------------------------------------------

(defmacro rsp-runner-steps (max)
  "at most MAX instructions by who runs the RSP (*RSP-RUNNER*) -> how many ran; 0: the next one is RSP-STEP's"
  `(if (= *rsp-runner* 1) (rsp-spu-steps *rsp* ,max) (rsp-block-steps *rsp* ,max)))
(defmacro rsp-runner-home ()
  "a run's end: whoever looks at the RSP between two of its runs finds it whole"
  `(when (= *rsp-runner* 1) (rsp-spu-home *rsp*)))

(defun rsp-break ()
  "the RSP ran BREAK"
  (setq *sp-status* (logior *sp-status* sp-halt sp-broke))
  (when (/= (logand *sp-status* sp-intr-break) 0) (mi-raise +mi-sp+))
  nil)

(defun rsp-run-cycles (cycles)
  "the RSP on by CYCLES PClocks (two RCP cycles for three), or nothing while halted"
  (declare (type u32 cycles))
  (if (or (/= (logand *sp-status* sp-halt) 0) (build-case (:n64-gfx (= *rsp-hle* 1)) (t nil)))
      (setq *rsp-budget* 0)
      (progn
        (setq *rsp-budget* (+ *rsp-budget* (* cycles 2)))
        (loop while (>= *rsp-budget* 3) do
          (let* ((pc (mips-pc *rsp*))
                 ;; recompiled blocks, unless the HLE watches each step (rspboot)
                 (n (if (build-case (:n64-gfx (= *rsp-hle* 2)) (t nil)) 0 (rsp-runner-steps (floor *rsp-budget* 3)))))
            (declare (type u32 pc n) (ignorable pc))
            (if (= n 0)
                (progn (setq *rsp-budget* (- *rsp-budget* 3) *rsp-insns* (+ *rsp-insns* 1))
                       (rsp-step *rsp*))
                (setq *rsp-budget* (- *rsp-budget* (* 3 n)) *rsp-insns* (+ *rsp-insns* n)))
            ;; a stop request: BREAK, or its own MTC0 that halted it (+rsp-halt+, rsp-cop0-write)
            (let ((e (mips-exc *rsp*)))
              (when (/= e 0)
                (setf (mips-exc *rsp*) 0)
                (when (= e +exc-break+) (rsp-break))))
            (when (/= (logand *sp-status* sp-halt) 0)
              (setq *rsp-budget* 0))
            ;; rspboot watched: at the microcode's start the HLE can take the task
            (build-case (:n64-gfx (when (and (= *rsp-hle* 2) (= (rsp-hle-booted pc) 1))
                                    (setq *rsp-budget* 0)))
                        (t nil))))
        (rsp-runner-home)))
  nil)

(defmacro rsp-advance (cycles)
  "the CPU spent CYCLES PClocks: the RSP runs as many RCP cycles, unless halted"
  `(when (= (logand *sp-status* sp-halt) 0)
     (rsp-run-cycles ,cycles)))

(defun rsp-run-until-obs (max-rcp b0 cpi)
  "run the RSP alone for up to MAX-RCP instructions while the CPU idles in step, keeping *NOW* at
   the CPU step time of each RSP instruction and stopping on the first instruction that halts the
   RSP, changes *MI-INTR*, writes RDRAM by SP DMA, or changes *NEXT-EVENT* / *RSP-HLE* -> RSP
   instructions executed (sets *RSP-IDLE-STOPPED* to 1 on early stop)"
  (declare (type u32 max-rcp b0 cpi))
  (setq *rsp-idle-stopped* 0)
  (when (or (= max-rcp 0) (/= (logand *sp-status* sp-halt) 0) (build-case (:n64-gfx (= *rsp-hle* 1)) (t nil)))
    (return-from rsp-run-until-obs 0))
  (let ((ran 0) (mi0 *mi-intr*) (ev0 *next-event*) (hle0 *rsp-hle*) (dma0 *sp-rdram-writes*)
        (t0 *now*) (den (* (the u64 2) cpi)))
    (declare (type u32 ran dma0) (type u8 mi0 hle0) (type u64 ev0 t0 den))
    (setq *rsp-yield-on-obs* 1)
    (loop while (< ran max-rcp) do
      ;; RSP instruction (ran + 1) runs during CPU step k (1-indexed) where b0 + 2*cpi*k >= 3*(ran + 1),
      ;; while *now* is at the start of that CPU step: t0 + cpi*(k - 1).
      (let ((step-off (floor (- (* (the u64 3) (+ ran 1)) b0 1) den)))
        (declare (type u64 step-off))
        (setq *now* (+ t0 (* step-off cpi))))
      (let* ((pc (mips-pc *rsp*))
             (n (if (build-case (:n64-gfx (= *rsp-hle* 2)) (t nil))
                    0
                    (rsp-runner-steps (- max-rcp ran)))))
        (declare (type u32 pc n) (ignorable pc))
        (if (= n 0)
            (progn (setq ran (+ ran 1) *rsp-insns* (+ *rsp-insns* 1))
                   (rsp-step *rsp*))
            (setq ran (+ ran n) *rsp-insns* (+ *rsp-insns* n)))
        (let ((e (mips-exc *rsp*)))
          (when (/= e 0)
            (setf (mips-exc *rsp*) 0)
            (when (= e +exc-break+) (rsp-break))))
        (build-case (:n64-gfx (when (and (= *rsp-hle* 2) (= (rsp-hle-booted pc) 1))
                                (setq *rsp-idle-stopped* 1)))
                    (t nil))
        (when (or (= *rsp-idle-stopped* 1)
                  (/= (logand *sp-status* sp-halt) 0)
                  (/= *mi-intr* mi0)
                  (/= *sp-rdram-writes* dma0)
                  (/= *next-event* ev0)
                  (/= *rsp-hle* hle0))
          (setq *rsp-idle-stopped* 1)
          (return))))
    (rsp-runner-home)
    (setq *now* t0 *rsp-yield-on-obs* 0)
    ran))

;;; ---- the memories, the registers, DMA ------------------------------------------------------------

(defun sp-mem-read (p)
  "the CPU's word of DMEM or IMEM (mirrored)"
  (declare (type u32 p))
  (mem-read 32 (+ +dmem+ (logand p #x1FFC))))

(defun sp-mem-write (p v mask)
  (declare (type u32 p v mask))
  (let ((a (+ +dmem+ (logand p #x1FFC))))
    (mem-write 32 a (logior (logand (mem-read 32 a) (lognot mask)) (logand v mask))))
  (when (logbitp 12 p) (rsp-imem-changed (logand p #xFFC) 4))
  nil)

(defun sp-dma (len-reg to-rdram)
  "a DMA of LEN-REG's rows between SP memory and RDRAM"
  (declare (type u32 len-reg) (type u8 to-rdram))
  (let* ((length (logior (logand len-reg #xFFF) 7))           ; a row's bytes less one
         (count (+ (logand (ash len-reg -12) #xFF) 1))
         (skip (logand (ash len-reg -20) #xFFF))
         (bank (+ +dmem+ (logand *sp-mem-addr* #x1000)))
         (mem (logand *sp-mem-addr* #xFF8))
         (dram (logand *sp-dram-addr* #x00FFFFF8)))
    (declare (type u32 length count skip bank mem dram))
    ;; into IMEM: its recompiled blocks are compared again (header)
    (when (and (= to-rdram 0) (/= (logand *sp-mem-addr* #x1000) 0))
      (rsp-imem-changed mem (* count (+ length 1))))
    (dotimes (row count)
      ;; 8 bytes at a time: both sides are 8-aligned and a row is a multiple of 8
      (dotimes (k (ash (+ length 1) -3))
        (let ((m (+ bank (logand (+ mem (* 8 k)) #xFFF))) (d (+ dram (* 8 k))))
          (if (= to-rdram 1)
              (when (< d *rdram-size*)
                (mem-write 64 d (mem-read 64 m))
                (rsp-code-write d)
                (build-case (:n64-gfx-check (sp-dma-written d (mem-read 64 m))) (t nil)))
              (mem-write 64 m (if (< d *rdram-size*) (mem-read 64 d) 0)))))
      (setq mem (logand (+ mem length 1) #xFFF) dram (+ dram length 1 skip)))
    (setq *sp-mem-addr* (logior (logand *sp-mem-addr* #x1000) mem)
          *sp-dram-addr* (logand dram #x00FFFFF8))
    (if (= to-rdram 1)
        (setq *sp-wr-len* (logior (ash skip 20) #xFF8)
              *sp-rdram-writes* (wrap 32 (+ *sp-rdram-writes* 1)))
        (setq *sp-rd-len* (logior (ash skip 20) #xFF8))))
  nil)

(defmacro clear-set (v clr set flag)
  "status bit FLAG cleared by V's bit CLR, set by its bit SET; both: nothing"
  `(let ((c (logbitp ,clr ,v)) (s (logbitp ,set ,v)))
     (when (and c (not s)) (setq *sp-status* (logand *sp-status* (lognot ,flag))))
     (when (and s (not c)) (setq *sp-status* (logior *sp-status* ,flag)))))

(defun sp-status-write (v)
  (declare (type u32 v))
  (let ((start (and (logbitp 0 v) (not (logbitp 1 v)) (/= (logand *sp-status* sp-halt) 0))))
    (clear-set v 0 1 sp-halt)
    (when (logbitp 2 v) (setq *sp-status* (logand *sp-status* (lognot sp-broke))))
    (let ((c (logbitp 3 v)) (s (logbitp 4 v)))
      (when (and c (not s)) (mi-clear +mi-sp+))
      (when (and s (not c)) (mi-raise +mi-sp+)))
    (clear-set v 5 6 #x20)                ; single step
    (clear-set v 7 8 sp-intr-break)
    (dotimes (k 8)
      (clear-set v (+ 9 (* 2 k)) (+ 10 (* 2 k)) (ash #x80 k)))
    ;; when the CPU starts an RSP that runs in windows, begin its window from *NOW* rather than halted idle time
    (when (and start (rsp-windowed-p) (not (rsp-side-p)))
      (setq *rsp-given* *now* *rsp-edge* (+ *now* +rsp-window+)))
    ;; the CPU started the RSP: a task the HLE does takes its place
    (build-case (:n64-gfx (when (and start (/= *rsp-hle* 1)) (rsp-hle-start)))
                (t (when start nil))))
  nil)

(defun sp-reg-read (p)
  (declare (type u32 p))
  (if (>= p #x04080000)
      (if (logbitp 2 p) 0 (logand (mips-pc *rsp*) #xFFC))     ; SP_PC, SP_IBIST
      (case (ash (logand p #x1F) -2)
        (0 *sp-mem-addr*)
        (1 *sp-dram-addr*)
        (2 *sp-rd-len*)
        (3 *sp-wr-len*)
        (4 *sp-status*)
        (5 (if (/= (logand *sp-status* sp-dma-full) 0) 1 0))
        (6 (if (/= (logand *sp-status* sp-dma-busy) 0) 1 0))
        (t (let ((v *sp-semaphore*)) (setq *sp-semaphore* 1) v)))))

(defun sp-reg-write (p v)
  (declare (type u32 p v))
  (if (>= p #x04080000)
      (unless (logbitp 2 p) (rsp-set-pc *rsp* (logand v #xFFC)))
      (case (ash (logand p #x1F) -2)
        (0 (setq *sp-mem-addr* (logand v #x1FF8)))
        (1 (setq *sp-dram-addr* (logand v #x00FFFFF8)))
        (2 (setq *sp-rd-len* v) (sp-dma v 0))
        (3 (setq *sp-wr-len* v) (sp-dma v 1))
        (4 (sp-status-write v))
        (7 (setq *sp-semaphore* 0))
        (t nil)))
  nil)
