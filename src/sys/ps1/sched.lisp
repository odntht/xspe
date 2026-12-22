;;;; sched.lisp - the PS1's clock: CPU cycles, device events, video timing, interrupts, the run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Time is counted in CPU cycles (33.8688 MHz, [PSXSPX] "Hardware
;;;; Numbers"), in *NOW*; an instruction counts the cycles its fetch takes
;;;; (bus.lisp FETCH-CYCLES: 1 from the instruction cache, a miss's refill or
;;;; an uncached region's access time on top), or *CPI* each when --cpi sets
;;;; it; the data side's wait states and the multiplier's and GTE's latency
;;;; are not modelled. Each device that does something at a time of its
;;;; own (the video beam, the timers, the CD-ROM drive, DMA completions,
;;;; the serial port, the SPU's output) keeps one event slot: the cycle of
;;;; its next event, or none. *NEXT-EVENT* is the earliest; the run loop
;;;; checks it after each instruction and runs every event due. Reads and
;;;; writes of a device first bring it up to *NOW* (the timers count
;;;; between events, computed when read). Everything happens in that one
;;;; order: a run is the same for the same disc and input (the machine has
;;;; no other clock), which is what --deterministic means here.
;;;;
;;;; Video timing ([PSXSPX] "GPU Timings"): a scanline is 3413 GPU clocks
;;;; in NTSC and 3406 in PAL, 2560 of them visible (then hblank), at
;;;; 53.693175 MHz and 53.203425 MHz; a frame is 263 or 314 lines; vblank
;;;; starts at line 240 (as [XPS1EMU] has it) and raises IRQ0. GPU clocks
;;;; become CPU cycles by the exact ratio of the two clocks.
;;;;
;;;; The interrupt controller ([PSXSPX] "Interrupts"): I_STAT (1F801070h,
;;;; bits set by the devices, acknowledged by writing 0) and I_MASK
;;;; (1F801074h); their AND drives the CPU's Cause.IP2 (bit 10), late by a
;;;; rise's latency (IRQ-RAISE).

(in-package :sys.ps1)

;;; ---- the machine ---------------------------------------------------------------------------

(declaim (type mips *cpu*) (type gpu *gpu*))
(defvar *cpu* (make-mips))
(defvar *gpu* (make-gpu))

(declaim (type u64 *now* *next-event* *insns* *vblanks* *frames* *frame-limit* *insn-limit*)
         (type u32 *cpi*) (type u8 *ps1-stop*))
(defparameter *now* 0)
(defparameter *next-event* 0)
(defparameter *cpi* 0)                 ; 0: each instruction its fetch's cycles; N: N each (--cpi)
(declaim (type u32 *fetch-cycles* *data-cycles* *fetch-word*) (type u64 *muldiv-free* *gte-free*))
(defparameter *fetch-cycles* 1)         ; the cycles the instruction just fetched takes (bus.lisp FETCH-CYCLES)
(defparameter *data-cycles* 0)          ; the cycles its loads wait beyond that (bus.lisp LOAD-CYCLES)
(defparameter *fetch-word* 0)           ; the instruction just fetched (0, a NOP, when an interrupt came instead)
(defparameter *muldiv-free* 0)          ; when the multiplier, and the GTE, end what they run (isa timing3k.lisp)
(defparameter *gte-free* 0)
(declaim (type u64 *dma-busy-until*))
(defparameter *dma-busy-until* 0)       ; the end of a running DMA burst (dma.lisp DMA-KICK, bus.lisp DMA-WAIT)
(defparameter *insns* 0)
(defparameter *vblanks* 0)
(defparameter *frames* 0)              ; frames shown (one per vblank with the display on)
(defparameter *frame-limit* 0)         ; 0: none
(defparameter *insn-limit* 0)          ; 0: none
(defparameter *ps1-stop* 0)            ; 1: the run ends (a limit; 2 the program halted; 3 a fault)

;;; ---- code lines (the recompiler) -------------------------------------------------------------
;; A recompiler (src/rec/ps1.lisp) translates the CPU's code from RAM; what it translated must not change under
;; it. It marks the 256-byte lines of the 2 MiB it read code from (*CODE-LINES*); a write to RAM into a marked line
;; (every RAM-WRITE below: the CPU's stores, DMA, the HLE BIOS) unmarks it and queues it (*CODE-DIRTY*), and the
;; recompiler drops the blocks that may hold its code before it runs another (all of them when more lines were
;; written than the queue holds: *CODE-OVERFLOW*), as the N64's (src/sys/n64/rdram.lisp). They are the
;; recompiler's, not the machine's state (main.lisp's DEFINE-STATE leaves them out). A build whose CPU runs in its
;; interpreter only (the interp switch) has none of this.

;; the lines, the queue, CODE-MARK, CODE-LINE-CHECK and CODE-RANGE-CHECK (core, DEFINE-CODE-WATCH)
(define-code-watch :base 0 :bytes #x200000 :views (0 #x80000000 #xA0000000)) ; RAM: KUSEG, KSEG0, KSEG1

(defmacro code-write (p)
  "RAM at physical P is written (above)"
  `(build-case (:interp nil) (t (code-line-check ,p))))

;;; ---- RAM (the core's flat memory at the physical address, bus.lisp) --------------------------------------------------------------------------------------

(defmacro ram-read32 (p) `(bswap 32 (mem-read 32 ,p)))
(defmacro ram-read16 (p) `(bswap 16 (mem-read 16 ,p)))
(defmacro ram-read8 (p) `(mem-read 8 ,p))
(defmacro ram-write32 (p v) (let ((a (gensym "P"))) `(let ((,a ,p)) (code-write ,a) (mem-write 32 ,a (bswap 32 ,v)))))
(defmacro ram-write16 (p v) (let ((a (gensym "P"))) `(let ((,a ,p)) (code-write ,a) (mem-write 16 ,a (bswap 16 ,v)))))
(defmacro ram-write8 (p v) (let ((a (gensym "P"))) `(let ((,a ,p)) (code-write ,a) (mem-write 8 ,a ,v))))

;;; ---- interrupts ------------------------------------------------------------------------------

(defconstant +irq-vblank+ 0)
(defconstant +irq-gpu+ 1)
(defconstant +irq-cdrom+ 2)
(defconstant +irq-dma+ 3)
(defconstant +irq-timer0+ 4)
(defconstant +irq-timer1+ 5)
(defconstant +irq-timer2+ 6)
(defconstant +irq-sio+ 7)               ; controllers and memory cards
(defconstant +irq-sio1+ 8)
(defconstant +irq-spu+ 9)
(defconstant +irq-pio+ 10)              ; also lightpens

(declaim (type u32 *i-stat* *i-mask*) (type u64 *irq-due*))
(defparameter *i-stat* 0)
(defparameter *i-mask* 0)



;;; ---- events ----------------------------------------------------------------------------------

(defconstant ev-video 0)
(defconstant ev-timer 1)                ; 1, 2, 3: the timers
(defconstant ev-cdrom 4)
(defconstant ev-dma 5)
(defconstant ev-sio 6)
(defconstant ev-spu 7)
(defconstant ev-irq 8)                  ; a rise's latency ends (IRQ-RAISE)
;; the slots (src/lib/sched.lisp, as the N64's and the GameCube's)
(define-event-slots ev-count 9)

;;; ---- interrupt latency ---------------------------------------------------------------------

;; A program may poll I_STAT for a line whose interrupt is enabled while the kernel's handler acknowledges it (a
;; vblank wait with the pad's interrupt on). On the console the loop spends its time in the read of I_STAT, a bus
;; access the line can rise during: the read returns the bit set and the interrupt is taken once the load is done,
;; so the handler runs and the loop then sees the bit. Here time moves between instructions, so Cause.IP2 follows
;; a rise after the first instruction that reads I_STAT with an enabled line set, or +IRQ-LATENCY+ cycles after
;; the rise, whichever comes first (the PS2's INTC, src/sys/ps2/io.lisp): a polling loop of up to 32
;; instructions sees every rise. A line that rises while another enabled one is set leaves its time as it is.
(defconstant +irq-latency+ 64)
(defparameter *irq-due* 0)              ; the cycle from which Cause.IP2 follows I_STAT AND I_MASK

(defun irq-update ()
  "Cause.IP2 (bit 10) from I_STAT AND I_MASK once *IRQ-DUE* has come; until then the event at it"
  (let ((c (aref (mips-cop0 *cpu*) 13)) (on (/= (logand *i-stat* *i-mask*) 0)))
    (setf (aref (mips-cop0 *cpu*) 13)
          (if (and on (>= *now* *irq-due*)) (logior c #x400) (logand c #xFFFFFBFF)))
    (when (and on (> *irq-due* *now*)) (sched-at ev-irq *irq-due*)))
  nil)

(defun irq-raise (n)
  "interrupt line N of the controller: a rise while no enabled line is set waits +IRQ-LATENCY+"
  (declare (type u8 n))
  (when (and (not (logbitp n *i-stat*)) (= (logand *i-stat* *i-mask*) 0))
    (setq *irq-due* (+ *now* +irq-latency+)))
  (setq *i-stat* (logior *i-stat* (ash 1 n)))
  (irq-update))

(defun irq-stat-read ()
  "I_STAT as a read sees it: a rise still waiting is taken after the reading instruction"
  (when (and (/= (logand *i-stat* *i-mask*) 0) (> *irq-due* *now*))
    (setq *irq-due* *now*)
    (irq-update))
  *i-stat*)

;;; ---- video timing ---------------------------------------------------------------------------

(declaim (type u64 *video-base-cycle* *video-gclk* *video-base-gclk*)
         (type u32 *line* *odd-line* *in-hblank* *field*))
(defparameter *video-base-cycle* 0)     ; the CPU cycle at GPU clock *video-base-gclk*
(defparameter *video-base-gclk* 0)
(defparameter *video-gclk* 0)           ; the GPU clock of the next video event
(defparameter *line* 0)
(defparameter *in-hblank* 0)
(defparameter *odd-line* 0)             ; GPUSTAT.31
(defparameter *field* 0)                ; GPUSTAT.13 in interlaced modes

(defun ps1-pal-p () (gpu-pal-p *gpu*))

(defun gpu-hz () (if (ps1-pal-p) 53203425 53693175))

(defun gclk-cycle (g)
  "the CPU cycle of GPU clock G (on the current ratio, from the base)"
  (declare (type u64 g))
  (+ *video-base-cycle* (ceiling (* (- g *video-base-gclk*) 33868800) (gpu-hz))))

(defun video-schedule ()
  (sched-at ev-video (max *now* (gclk-cycle *video-gclk*))))

(defun video-rebase ()
  "before GP1(08h), which may change the GPU's clock (PAL or NTSC): the
   base moves to now, in the clock that ran until now"
  (setq *video-base-gclk* (min *video-gclk*
                               (+ *video-base-gclk* (floor (* (- *now* *video-base-cycle*) (gpu-hz)) 33868800)))
        *video-base-cycle* *now*)
  nil)

(declaim (notinline ps1-vblank rcnt-hblank rcnt-vblank))
(defun ps1-vblank () nil)               ; defined again by present.lisp and the HLE
(defun rcnt-hblank () nil)              ; rcnt.lisp
(defun rcnt-vblank () nil)

(defun video-event ()
  "an hblank starts, or a line ends"
  (let* ((pal (ps1-pal-p)) (scanl (if pal 3406 3413)) (lines (if pal 314 263)))
    (if (= *in-hblank* 0)
        (progn
          (setq *in-hblank* 1)
          (rcnt-hblank)
          (setq *video-gclk* (+ *video-gclk* (- scanl 2560))))
        (progn
          (setq *in-hblank* 0 *line* (+ *line* 1))
          (setq *odd-line* (if (and (< *line* 240) (logbitp 0 *line*)) 1 0))
          (when (= *line* 240)
            (setq *vblanks* (+ *vblanks* 1))
            (cards-step)
            (irq-raise +irq-vblank+)
            (rcnt-vblank)
            (ps1-vblank))
          (when (>= *line* lines)
            (setq *line* 0 *field* (logxor *field* 1)))
          (setq *video-gclk* (+ *video-gclk* 2560)))))
  (video-schedule))

;;; ---- the devices' events ----------------------------------------------------------------------

(declaim (notinline rcnt-event cdrom-event dma-event sio-event spu-event))
(defun rcnt-event (i) (declare (type u8 i) (ignore i)) nil)
(defun cdrom-event () nil)
(defun dma-event () nil)
(defun sio-event () nil)
(defun spu-event () nil)

(defun run-events ()
  "every event due at *NOW*"
  (loop
    (when (> *next-event* *now*) (return))
    (let ((slot 0) (at ev-never))
      (declare (type u8 slot) (type u64 at))
      (dotimes (i ev-count)
        (when (< (aref *ev-at* i) at) (setq at (aref *ev-at* i) slot i)))
      (setf (aref *ev-at* slot) ev-never)
      (sched-recompute)
      (case slot
        (0 (video-event))
        (1 (rcnt-event 0)) (2 (rcnt-event 1)) (3 (rcnt-event 2))
        (4 (cdrom-event))
        (5 (dma-event))
        (6 (sio-event))
        (7 (spu-event))
        (t (irq-update)))))
  nil)

;;; ---- the devices' ports (defined in their files) ---------------------------------------------

(declaim (notinline sio-read sio-write spu-read16 spu-write16 mdec-read mdec-write))
(defun sio-read (a) (declare (type u32 a) (ignore a)) 0)
(defun sio-write (a v) (declare (type u32 a v) (ignore a v)) nil)
(defun spu-read16 (a) (declare (type u32 a) (ignore a)) 0)
(defun spu-write16 (a v) (declare (type u32 a) (type u16 v) (ignore a v)) nil)
(defun mdec-read (a) (declare (type u32 a) (ignore a)) 0)
(defun mdec-write (a v) (declare (type u32 a v) (ignore a v)) nil)

(declaim (notinline spu-reset sio-reset mdec-reset))
(defun spu-reset () nil)
(defun sio-reset () nil)
(defun mdec-reset () nil)

;;; ---- the run loop --------------------------------------------------------------------------------

;; The HLE BIOS (src/sys/ps1/bios) lives at addresses in the BIOS ROM's
;; range that no ROM code uses: a pc in BFC10000h-BFC1FFFFh is a call into
;; it. PS1-HLE-TRAP (defined again by the BIOS) runs the call -> 0 go on,
;; 1 blocked (the CPU idles until an event, then the call runs again), 2
;; the program has ended.
(defconstant +hle-trap-base+ #xBFC10000)
(defconstant +hle-trap-ret+ #xBFC1FFF0)    ; where a guest function the HLE calls returns to
;; The HLE never runs the machine itself: a BIOS function that calls guest
;; functions (interrupt handlers, event callbacks) sets the CPU up to call
;; one with its return address at +HLE-TRAP-RET+ and goes on from there
;; when it returns (src/sys/ps1/bios/kernel.lisp, "continuations").

(declaim (notinline ps1-hle-trap))
(defun ps1-hle-trap () 2)

;; 1: the HLE BIOS runs (the default); 0: a real BIOS image is in the ROM
;; (--bios), whose code at those addresses runs as any other
(declaim (type u8 *hle-on*))
(defparameter *hle-on* 1)

(defun ps1-idle ()
  "nothing to run until the next event: time moves to it, then an
   interrupt that became pending is taken"
  (when (> *next-event* *now*)
    (setq *now* (if (= *next-event* ev-never) (+ *now* 1000) *next-event*)))
  (run-events)
  (r3000a-interrupt *cpu*)
  nil)

(defun ps1-limits ()
  (when (or (and (/= *frame-limit* 0) (>= *frames* *frame-limit*))
            (and (/= *insn-limit* 0) (>= *insns* *insn-limit*)))
    (when (= *ps1-stop* 0) (setq *ps1-stop* 1)))
  nil)

(defun ps1-cpu-charge (cpu)
  "the cycles the instruction just run by CPU costs (its word *FETCH-WORD*, its fetch's *FETCH-CYCLES*, its loads'
   *DATA-CYCLES*), on *NOW*"
  (declare (type mips cpu))
  (if (= *cpi* 0)
      ;; the instruction runs once its fetch is in, T; MFHI or MFLO, a GTE read or command, first waits for its
      ;; unit, and a multiply, a divide or a command keeps its unit busy from the cycle after its own
      (let* ((w *fetch-word*) (at (+ *now* *fetch-cycles* -1))
             (wait (max (if (and (= (r3k-reads-hilo w) 1) (> *muldiv-free* at)) (- *muldiv-free* at) 0)
                        (if (and (= (r3k-waits-gte w) 1) (> *gte-free* at)) (- *gte-free* at) 0)))
             (m (r3k-muldiv-cycles w (logand (aref (mips-gpr cpu) (bit-field w 21 5)) #xFFFFFFFF)))
             (g (r3k-gte-cycles w)))
        (declare (type u32 w) (type u64 at wait m g))
        (unless (= m 0) (setq *muldiv-free* (+ at wait 1 m)))
        (unless (= g 0) (setq *gte-free* (+ at wait 1 g)))
        (setq *now* (+ *now* *fetch-cycles* *data-cycles* wait)))
      (setq *now* (+ *now* *cpi*)))
  nil)

(defun ps1-cpu-step (cpu)
  "an instruction of CPU (or the interrupt it takes) and the cycles it costs"
  (declare (type mips cpu))
  (setq *fetch-cycles* 1 *data-cycles* 0 *fetch-word* 0)
  (r3000a-sys-step cpu)
  (ps1-cpu-charge cpu)
  (setq *insns* (+ *insns* 1))
  nil)

;; The instructions at the pc, their cycles on *NOW* and their count on *INSNS*: the interpreter steps one; the
;; recompiler (src/rec/ps1.lisp, loaded after this) redefines it to run a block when one may run, which ends
;; before anything the CPU would see happens (an event, an interrupt, a device access).
(declaim (notinline ps1-cpu-run))
(defun ps1-cpu-run (cpu)
  (declare (type mips cpu))
  (ps1-cpu-step cpu))

(defun ps1-run ()
  "run the machine until a limit (*FRAME-LIMIT*, *INSN-LIMIT*) or the end:
   *PS1-STOP* then says why (1 a limit, 2 the program ended)"
  (let ((cpu *cpu*))
    (loop
      (when (>= *now* *next-event*)
        (run-events)
        (ps1-limits))
      (when (/= *ps1-stop* 0) (return))
      (let ((pc (mips-pc cpu)))
        (if (and (= (logand pc #xFFFF0000) +hle-trap-base+) (= *hle-on* 1))
            (let ((r (the u8 (ps1-hle-trap))))
              (cond ((= r 1) (ps1-idle) (ps1-limits))
                    ((= r 2) (setq *ps1-stop* 2))))
            (ps1-cpu-run cpu)))))
  nil)
