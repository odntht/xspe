;;;; loop.lisp - Nintendo 3DS LLE dual-CPU + DSP step/run loop and sys.ctr entry hooks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ctr.lle)

(defconstant +lle-cpi+ 64)

(defmacro lle-exception (master cpu enter)
  "CPU's exception, if its step raised one, entered by ENTER; the run stops, said, at one with no vector of its own (an
   instruction or a register that the core refuses) and at a call into our stand-in for a boot ROM where it has nothing"
  `(when (/= (arm-exc ,cpu) 0)
     (if (and (= (arm-exc ,cpu) +exc-illegal+) (openrom-gap-p ,(if (= master 2) 1 0) (arm-pc ,cpu)))
         (progn (lle-say-stop ,master ,cpu "called an address of its boot ROM that our stand-in has no code for")
                (setq *lle-fault* 1 *lle-stop* 1))
         (when (= ,enter 0)
           (lle-say-stop ,master ,cpu "met an instruction or a register that the core refuses")
           (setq *lle-fault* 1 *lle-stop* 1)))))

(defmacro lle-say-stop (master cpu why)
  `(say 0 "lle: stopped: the " ,(ecase master (0 "ARM11's core 0") (1 "ARM11's core 1") (2 "ARM9")) ,(format nil " ~A: pc " why)
        (hex (arm-pc ,cpu) 8) ", lr " (hex (aref (arm-r ,cpu) 14) 8) ", cpsr " (hex (arm-cpsr ,cpu) 8)))

(defun lle-step ()
  "Run one ARM11 instruction step, paired ARM9 at 1:2 ratio, timers, and Teak DSP."
  (setq *bus-master* 0)
  (arm-step *arm11-0*)
  (setq *lle-insns* (+ *lle-insns* 1)
        *cpu-insns* *lle-insns*
        *lle-ticks* (+ *lle-ticks* +lle-cpi+)
        *ticks* *lle-ticks*)
  (when (= *arm11-1-awake* 1)
    (setq *bus-master* 1)
    (arm-step *arm11-1*)
    (lle-priv-timer-tick +lle-cpi+))
  (when (= (logand *lle-insns* 1) 0)
    (setq *bus-master* 2)
    (arm-step-of arm946e *arm9*)
    (setq *lle-arm9-insns* (+ *lle-arm9-insns* 1))
    (lle-timer9-tick (* 2 +lle-cpi+)))
  (setq *bus-master* 0)
  (lle-priv-timer-tick +lle-cpi+)
  (dsp-step-tick 1)
  (lle-poll-gpu-irq)
  (lle-exception 0 *arm11-0* (arm-take-exception *arm11-0*))
  (when (= *arm11-1-awake* 1) (lle-exception 1 *arm11-1* (arm-take-exception *arm11-1*)))
  (lle-exception 2 *arm9* (arm-take-exception-of arm946e *arm9*))
  nil)

(defun lle-run (until)
  "Step LLE until *LLE-TICKS* reaches UNTIL (0: next vblank); -> +CPU-GO+, +CPU-STOP+, or 1."
  (declare (type u64 until))
  (let ((target (if (= until 0) *lle-next-vblank* until)))
    (declare (type u64 target))
    (loop while (and (< *lle-ticks* target) (= *lle-stop* 0))
          do (lle-step)
             (when (>= *lle-ticks* *lle-next-vblank*)
               (setq *lle-frames* (+ *lle-frames* 1)
                     *vblanks* *lle-frames*
                     *lle-next-vblank* (+ *lle-next-vblank* +frame-ticks+))
               (pdc-on-vblank)
               (ctr-gpu-vblank)))
    (cond
      ((= *lle-fault* 1) 1)
      ((= *lle-stop* 1) +cpu-stop+)
      (t +cpu-go+))))

(defun lle-boot (img n b9 b9n b11 b11n)
  "Initialize 3DS LLE hardware; then a cold start from both boot ROMs, or the FIRM at IMG as a boot manager starts it, with
   our own code (openrom.lisp) for the open half of a ROM that is not given"
  (declare (type u32 img n b9 b9n b11 b11n))
  (lle-reset)
  (if (> b9n 0)
      (when (< (lle-load-file b9 b9n +boot9+ #x10000) 0) (return-from lle-boot fmt-e-io))
      (openrom-9))
  (if (> b11n 0)
      (when (< (lle-load-file b11 b11n +boot11+ #x10000) 0) (return-from lle-boot fmt-e-io))
      (openrom-11))
  (cond
    ((> n 0)
     (let* ((stage (stage-alloc +firm-max+))
            (bytes (lle-load-file img n stage +firm-max+)))
       (declare (type u32 stage) (type s64 bytes))
       (when (<= bytes 0) (return-from lle-boot fmt-e-io))
       (when (= (lle-check-firm stage (wrap 32 bytes)) 0) (return-from lle-boot fmt-e-format))
       (lle-load-firm-mem stage (wrap 32 bytes))
       (when (= *openrom-9* 1) (say 1 "ctr: no boot9: our own code stands for its open half"))
       (when (= *openrom-11* 1) (say 1 "ctr: no boot11: our own code stands for its open half"))
       0))
    ((and (> b9n 0) (> b11n 0)) (lle-coldboot-reset) 0)
    (t (say 0 "ctr: nothing to start: give a FIRM, or both boot ROMs (--boot9 and --boot11) for a cold start")
       fmt-e-notfound)))

(setq *lle-active* 1)

(defun sys.ctr::ctr-lle-boot (img n b9 b9n b11 b11n)
  (declare (type u32 img n b9 b9n b11 b11n))
  (lle-boot img n b9 b9n b11 b11n))

(defun sys.ctr::ctr-lle-load-nand (path len)
  (declare (type u32 path len))
  (if (or (= len 0) (>= (tmio-load-nand-file path len) 0)) 0 fmt-e-io))

(defun sys.ctr::ctr-lle-load-sd (path len)
  (declare (type u32 path len))
  (if (or (= len 0) (>= (tmio-load-sd-file path len) 0)) 0 fmt-e-io))

(defun sys.ctr::ctr-lle-load-otp (path len)
  (declare (type u32 path len))
  (if (or (= len 0) (>= (lle-load-file path len +otp+ #x100) 0)) 0 fmt-e-io))

(defun sys.ctr::ctr-lle-run (until)
  (declare (type u64 until) (ignorable until))
  (lle-run 0))

(defun sys.ctr::ctr-lle-peek (address)
  (declare (type u32 address))
  (lle-read32 0 address))

(defun sys.ctr::ctr-lle-summary (real-us)
  (declare (type u64 real-us))
  (say 0 "lle: insns11 " (udec *lle-insns*)
       " insns9 " (udec *lle-arm9-insns*)
       " dsp " (udec *lle-dsp-insns*)
       " frames " (udec *lle-frames*)
       " unanswered " (udec *lle-unmapped*)
       " real " (udec (floor real-us 1000)) " ms")
  nil)
