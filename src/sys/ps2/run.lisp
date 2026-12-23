;;;; run.lisp - the PS2 machine's loop: the EE's instructions, its syscalls and interrupts, vertical blanks, timers, the IOP's answers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Time is the EE's clock on a virtual counter (*EE-CYCLES*): each
;;;; instruction counts +EE-CPI+ cycles (an approximation: the R5900's
;;;; caches, stalls and dual issue are not modelled). The events on it: the
;;;; vertical blank of the video mode SetGsCrt set (VIDEO-MODE-SET: NTSC's
;;;; 59.94 Hz, PAL's 50 Hz; VBLANK start, INTC line 2, the picture of the
;;;; field that ends there, then the GS's VSINT and the next field; VBLANK
;;;; end some lines later, line 3),
;;;; the timers' compares and overflows (io.lisp) and the kernel's alarms.
;;;; The EE runs in slices that end at the next event, at a syscall or an
;;;; exception; between slices the IOP catches up to the EE's clock at an
;;;; eighth of it (IOP-CATCH-UP), then the events due are raised, interrupts
;;;; taken (kern.lisp) and the IOP's queued answers delivered (iop.lisp). While an INTC line waits for
;;;; its interrupt (io.lisp), a slice is one instruction. With no thread
;;;; ready and no handler running, the clock jumps to the next event.

(in-package :sys.ps2)

(defconstant +vblank-ntsc+ 4920115)       ; 294 912 000 Hz / 59.94 Hz
(defconstant +vblank-pal+ 5898240)        ; 294 912 000 Hz / 50 Hz
(defconstant +slice+ 2000)                ; instructions in a slice at most: a device the EE programs
                                          ; during a slice (a timer, an interrupt mask) is seen at its end

;; SetGsCrt's mode (its argument's low byte; [PCSX2VID] R5900OpcodeImpl.cpp's SetGsCrt): 0 and 2 NTSC, 1 and 3 PAL,
;; 72h and 82h a DVD's NTSC, 73h and 83h a DVD's PAL, 1Ah up VESA, 50h 480p, 51h 1080i, 52h 720p, 53h 576p, 54h
;; 1080p. A PAL mode's vertical blank comes at 50 Hz, its line takes 64 us, its blank is 24.5 lines ([PCSX2VID]
;; Counters.cpp: 22.5 NTSC, 24.5 PAL; Counters.h: 625 lines a PAL frame, 25 frames a second); the other modes keep NTSC's timing (its blank 22 lines here), as before a
;; mode is set. Not modelled: the progressive rates of an NTSC or PAL mode that is not interlaced (59.82 and 49.76
;; Hz there: lines of 263 and 314) and the DTV and VESA modes' own rates
(defconstant +vblank-len-ntsc+ (* 22 +hsync-ntsc+))
(defconstant +vblank-len-pal+ (floor (* 49 +hsync-pal+) 2))
(declaim (type (unsigned-byte 64) *vblank-cycles* *vblank-len*) (type (unsigned-byte 8) *video-mode*))
(defparameter *video-mode* 2)             ; NTSC until SetGsCrt
(defparameter *vblank-cycles* +vblank-ntsc+)
(defparameter *vblank-len* +vblank-len-ntsc+)

(defun video-pal-mode-p (mode)
  (declare (type (unsigned-byte 8) mode))
  (or (= mode 1) (= mode 3) (= mode #x73) (= mode #x83)))

(defun video-mode-set (mode)
  "SetGsCrt's MODE: the vertical blank's period and length and the line's from the next vertical blank on"
  (declare (type (unsigned-byte 8) mode))
  (let ((pal (if (video-pal-mode-p mode) 1 0)) (was (if (video-pal-mode-p *video-mode*) 1 0)))
    (unless (= pal was)
      (if (= pal 1)
          (say 1 "kern: SetGsCrt mode " (hex mode 2) ": the vertical blank at 50 Hz (PAL), was 59.94 Hz (NTSC)")
          (say 1 "kern: SetGsCrt mode " (hex mode 2) ": the vertical blank at 59.94 Hz (NTSC), was 50 Hz (PAL)")))
    (setq *video-mode* mode
          *vblank-cycles* (if (= pal 1) +vblank-pal+ +vblank-ntsc+)
          *vblank-len* (if (= pal 1) +vblank-len-pal+ +vblank-len-ntsc+)
          *hsync-cycles* (if (= pal 1) +hsync-pal+ +hsync-ntsc+)))
  nil)

(declaim (type (unsigned-byte 64) *next-vblank* *next-vblank-end* *vblanks* *ee-insns*)
         (type (unsigned-byte 8) *run-stop*))
(defparameter *next-vblank* +vblank-ntsc+)
(defparameter *next-vblank-end* #xFFFFFFFFFFFFFFFF)
(defparameter *vblanks* 0)
(defparameter *ee-insns* 0)
(defparameter *run-stop* 0)               ; 0 running, 1 exit, 2 exception, 3 deadlock

(defun next-event ()
  (min *next-vblank* *next-vblank-end* (timers-next-event) (alarm-next-due)
       (if (intc-waiting-p) *intc-due* #xFFFFFFFFFFFFFFFF)))

(defun vblank-start ()
  (intc-raise 2)
  (when (= *iop-lle-on* 1) (iop-intc-raise 0))       ; the IOP's VBLANK start
  (icnt-vblank)
  ;; the picture is of the field scanned out before this blank: its DISPFB and CSR.FIELD, before the
  ;; field changes (an interlaced frame-mode field is placed by CSR.FIELD, src/isa/gs/priv.lisp)
  (when (= (ps2-picture) 1)
    (ps2-show))
  (when (gif-tracing-p) (gif-vsync-traced))
  (gs-vsync *gsm*)
  (unless (= *vsync-flag* 0)
    (poke32 *vsync-flag* 1))
  (unless (= *vsync-csr* 0)
    (let ((a (ee-addr *vsync-csr*)))
      (unless (= a 0) (ram-write64 a (gsm-csr *gsm*)))))
  (pad-update (wrap 32 (* 2 *vblanks*)))
  (mc-step)
  (mc-flush-late)
  (setq *vblanks* (+ *vblanks* 1)
        *next-vblank-end* (+ *next-vblank* *vblank-len*)
        *next-vblank* (+ *next-vblank* *vblank-cycles*))
  nil)

(defun run-events ()
  "the events due by now"
  (when (>= *ee-cycles* *next-vblank*) (vblank-start))
  (when (>= *ee-cycles* *next-vblank-end*)
    (intc-raise 3)
    (when (= *iop-lle-on* 1) (iop-intc-raise 11))     ; the IOP's VBLANK end
    (setq *next-vblank-end* #xFFFFFFFFFFFFFFFF))
  (timers-update)
  (sif-deliver)
  nil)

(defun run-between-slices ()
  "between two slices of the EE: the IOP first catches up to the EE's clock, then the events due now (a VBLANK's
   edges) are raised and the EE's interrupts taken. When the EE idled to the next event, the IOP so runs the time
   before it without the event's line already raised"
  (iop-catch-up)
  (run-events)
  (kern-interrupts)
  nil)

(defun say-exception ()
  (let ((c *ee*))
    (say 0 "run: exception " (udec (mips-exc c)) " at pc " (hex (mips-pc c) 8) " insn "
         (hex (ram-read32 (ee-addr (mips-pc c))) 8) " ra " (hex (ldb (byte 32 0) (aref (mips-gpr c) 31)) 8)
         " thread " (udec *cur*))))

(defun vu1-status-refuse ()
  "VU0 read VU1's status where it is no longer known (isa.vu's *VU-STATUS-GONE*): the run ends, and says how it does not"
  (when (= *run-stop* 0)
    (say 0 "run: refused: VU0 reads VU1's status at 4300h of its data memory, and VU1's blocks have left it out (vu-status, "
         "docs/relaxations.md): VU0's pc " (hex (isa.vu:vu-tpc *vu0*) 4) ", the EE's " (hex (mips-pc *ee*) 8)
         "; run again with --exact vu-status")
    (setq *run-stop* 2))
  nil)

;; The EE's instructions at the pc, at most MAX, until one raises an exception -> how many ran (the one that raised
;; among them). The interpreter steps them; the recompiler (src/rec/ps2.lisp, loaded after this) redefines it to run
;; blocks.
(declaim (notinline cpu-steps))
(defun cpu-steps (cpu max)
  (declare (type mips cpu) (type (unsigned-byte 32) max))
  (isa.mips::r5900-run cpu #xFFFFFFFF max))

(defun ps2-run (insns-limit vblank-limit until)
  "run until INSNS-LIMIT instructions or VBLANK-LIMIT vertical blanks (0: none), the virtual
   clock UNTIL (cycles), the program's exit, an exception or a deadlock -> *RUN-STOP*"
  (declare (type (unsigned-byte 64) insns-limit vblank-limit until))
  (loop
    (when (or (/= *run-stop* 0) (= *kern-exit* 1)
              (and (/= insns-limit 0) (>= *ee-insns* insns-limit))
              (and (/= vblank-limit 0) (>= *vblanks* vblank-limit))
              (>= *ee-cycles* until))
      (when (= *kern-exit* 1) (setq *run-stop* 1))
      (return *run-stop*))
    (run-between-slices)
    (if (or (/= *cur* 0) (= *in-irq* 1))
        (let* ((ev (min (next-event) until))
               (room (if (> ev *ee-cycles*) (floor (- ev *ee-cycles*) +ee-cpi+) 0))
               ;; one instruction at a time while INT0 waits: a read of I_STAT may bring it forward (io.lisp)
               (n (if (intc-waiting-p)
                      1
                      (max 1 (min +slice+ room (if (= insns-limit 0) +slice+ (max 1 (- insns-limit *ee-insns*)))))))
               (ran (cpu-steps *ee* n)))
          (setq *ee-insns* (+ *ee-insns* ran) *ee-cycles* (+ *ee-cycles* (* ran +ee-cpi+))
                *ee-retired-mark* (mips-retired *ee*))
          (let ((exc (mips-exc *ee*)))
            (cond ((= exc 0))
                  ((= exc +exc-syscall+)
                   (setq *ee-cycles* (+ *ee-cycles* +ee-cpi+) *ee-insns* (+ *ee-insns* 1))
                   (kern-syscall))
                  (t (say-exception) (setq *run-stop* 2)))))
        (let ((ev (next-event)))
          (if (and (= ev #xFFFFFFFFFFFFFFFF) (= *iop-lle-on* 0))
              (progn (say 0 "run: deadlock: no thread is ready and no event will come")
                     (setq *run-stop* 3))
              ;; the EE idles: its clock goes on to its next event, or by a slice while the IOP has work
              (setq *ee-cycles* (max *ee-cycles* (min ev until (if (and (= *iop-lle-on* 1) (= *iop-idle* 0))
                                                                     (+ *ee-cycles* (* 8 +slice+))
                                                                     #xFFFFFFFFFFFFFFFF)))))))))

;; The IOP runs beside the EE at an eighth of its clock (36.864 MHz, [PS2TEK] "IOP"): before each slice of the
;; EE, it catches up to the EE's clock. Until modules run on it (*IOP-LLE-ON*), only its clock moves.

(defun iop-catch-up ()
  (let ((n (floor (- *ee-cycles* *iop-ee-mark*) 8)))
    (when (> n 0)
      (setq *iop-ee-mark* (+ *iop-ee-mark* (* 8 n)))
      (if (= *iop-lle-on* 1)
          (iop-run (min n #xFFFFFFFF))
          (setq *iop-cycles* (+ *iop-cycles* n)))))
  nil)
