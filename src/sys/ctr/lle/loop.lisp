;;;; loop.lisp - Nintendo 3DS LLE dual-CPU + DSP step/run loop and sys.ctr entry hooks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ctr.lle)

(defconstant +lle-cpi+ 64)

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
  (when (/= (arm-exc *arm11-0*) 0)
    (when (= (arm-take-exception *arm11-0*) 0)
      (setq *lle-fault* 1 *lle-stop* 1)))
  (when (and (= *arm11-1-awake* 1) (/= (arm-exc *arm11-1*) 0))
    (when (= (arm-take-exception *arm11-1*) 0)
      (setq *lle-fault* 1 *lle-stop* 1)))
  (when (/= (arm-exc *arm9*) 0)
    (when (= (arm-take-exception-of arm946e *arm9*) 0)
      (setq *lle-fault* 1 *lle-stop* 1)))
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
  "Initialize 3DS LLE hardware, load optional boot9/boot11, and load FIRM IMAGE."
  (declare (type u32 img n b9 b9n b11 b11n))
  (lle-reset)
  (when (> b9n 0)
    (when (< (lle-load-file b9 b9n +boot9+ #x10000) 0)
      (return-from lle-boot fmt-e-io)))
  (when (> b11n 0)
    (when (< (lle-load-file b11 b11n +boot11+ #x10000) 0)
      (return-from lle-boot fmt-e-io)))
  (if (> n 0)
      (let* ((stage #x27000000)
             (bytes (lle-load-file img n stage #x01000000)))
        (declare (type u32 stage) (type s64 bytes))
        (if (or (<= bytes 0) (= (lle-load-firm-mem stage (wrap 32 bytes)) 0))
            fmt-e-io
            0))
      (progn
        (when (or (> b9n 0) (> b11n 0))
          (lle-coldboot-reset))
        0)))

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
       " real " (udec (floor real-us 1000)) " ms")
  nil)
