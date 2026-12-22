;;;; main.lisp - the Xbox as a program: load a game's XISO, run it, a frame each vblank.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The Xbox's part of the emulator binary of XSPE_MACHINE=xbox (README.md);
;;;; the shared options, the run loop and save states are the run interface's
;;;; (src/run/machine.lisp). IMAGE is an XISO (a game disc's partition,
;;;; XDVDFS); its default.xbe runs. Frames are vblanks of the guest's clock
;;;; (cpu.lisp's *FRAME-TICKS*).

(defpackage :sys.xbox.main
  (:use :cl :core :lib :isa.i386 :sys.xbox :run))

(in-package :sys.xbox.main)

(declaim (type u64 *opt-state-hash*))
(defparameter *opt-state-hash* 0)

(define-machine-options "IMAGE: an Xbox game disc's image, XISO (XDVDFS)"
  (:flag "--state-hash" *opt-state-hash* "at the end: a hash of the running thread's registers and of the program's image"))

(defun state-hash ()
  "the running thread's registers and the program's image, by 64-bit words (FNV-1a's step [FNV])"
  (let ((h +gfx-fnv-offset+) (c (cpu)) (a *xbe-base*) (end (+ *xbe-base* *xbe-image-size*)))
    (declare (type u64 h a end))
    (dotimes (i 8) (setq h (gfx-mix h (aref (i386-gprs c) i))))
    (setq h (gfx-mix h (i386-eip c)))
    (loop while (< a end)
          do (setq h (gfx-mix h (mem-read 64 a :le)))
             (setq a (+ a 8)))
    h))

(define-state :packages (:sys.xbox))

(defun apply-options () (setq *fmt-verbose* (min *opt-log* 3)))

(defun machine-size () (+ 640 (* 65536 480)))
(defun machine-title-id () (title-hex *xbe-title-id* 8))
(define-machine-counters :frames *vblanks* :insns *cpu-insns* :clock (floor (* *ticks* 1000000) +cpu-hz+)
                         :loaded ((apply-options) (mem-realias) (isa.i386:i386-cache-flush)))
(defun machine-peek (address) (declare (type u32 address)) (mem-read 32 address :le))

(defun machine-boot ()
  (apply-options)
  (stage-reset)
  (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4096)))
    (if (<= n 0) fmt-e-io (xbox-boot p (wrap 32 n)))))

(defun machine-run (until)
  "the CPU to the next vblank, then the vblank"
  (declare (type u64 until) (ignorable until))
  (let ((r (cpu-run *next-vblank*)))
    (when (= r +cpu-go+)
      (setq *vblanks* (+ *vblanks* 1) *next-vblank* (+ *next-vblank* *frame-ticks*))
      (gpu-vblank)
      (hle-vblank))
    (cond ((= r +cpu-go+) +run-go+)
          ((= *cpu-faulted* 1) +run-fault+)
          (t +run-exit+))))

(defun machine-status ()
  (say 0 "ok frame " (udec *vblanks*) " insns " (udec *cpu-insns*) " eip " (hex (i386-eip (cpu)) 8)))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (when (>= *fmt-verbose* 2) (say-trail))
  (hle-say-summary)
  (bus-say-summary)
  (ports-say-summary)
  (say 0 "run: instructions " (udec *cpu-insns*) ", kernel calls " (udec *kcalls*) ", vblanks " (udec *vblanks*)
       ", virtual " (udec (floor *ticks* (floor +cpu-hz+ 1000))) " ms, real " (udec (floor real-us 1000)) " ms")
  (when (= *opt-state-hash* 1)
    (say 0 "run: state hash " (hex (state-hash) 16))))

(define-machine-entry)
