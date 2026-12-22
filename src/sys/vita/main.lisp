;;;; main.lisp - the PS Vita as a program: load a game and the modules it ships, run it, show its frames.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The Vita's part of the emulator binary of XSPE_MACHINE=vita (docs/run.md,
;;;; "The Vita"); the shared options, the run loop and save states are the run
;;;; interface's (src/run/machine.lisp). IMAGE is a game's folder (ux0:app/
;;;; <title ID>: eboot.bin, sce_module/, sce_sys/); --update DIR its update's
;;;; (ux0:patch/<title ID>, looked for beside it when not given). Frames are
;;;; vblanks, 60 a second of the guest's clock.

(defpackage :sys.vita.main
  (:use :cl :core :lib :isa.a32 :sys.vita :run))

(in-package :sys.vita.main)

(declaim (type u32 *opt-update*) (type u64 *opt-hashes* *opt-state-hash*))
(defparameter *opt-update* arg-none)
(defparameter *opt-hashes* 0)
(defparameter *opt-state-hash* 0)

(define-machine-options "IMAGE: a Vita game's folder (eboot.bin, sce_module/, sce_sys/), as ux0:app/<title ID>, or a VPK, installed there first (FS-ROOT/vita/ux0/app/<title ID>)"
  (:path "--update" *opt-update* "DIR" "the game's update (ux0:patch/<title ID>: its eboot.bin and files over the game's)")
  (:flag "--frame-hashes" *opt-hashes* "say each shown frame's hash (headless: its pixels read back)")
  (:flag "--state-hash" *opt-state-hash* "at the end: a hash of the CPU's registers and of guest memory"))

;; a hash of the state a recompiled run must leave as the interpreter does:
;; the CPU's registers, and guest memory from the modules to the end of
;; CDRAM (params.lisp), by 64-bit words (FNV-1a's step [FNV])
(defmacro hash-mix (h w) `(setq ,h (wrap 64 (* (logxor ,h ,w) #x100000001B3))))

(defun state-hash ()
  (let ((h #xCBF29CE484222325) (c *cpu*) (a +module-base+))
    (declare (type u64 h a))
    (dotimes (i 15) (hash-mix h (aref (arm-r c) i)))
    (hash-mix h (arm-pc c))
    (hash-mix h (arm-cpsr c))
    (hash-mix h (arm-fpscr c))
    (dotimes (i 32) (hash-mix h (aref (arm-d c) i)))
    (loop while (< a +cdram-end+)
          do (hash-mix h (mem-read 64 a :le))
             (setq a (+ a 8)))
    h))

;; Version 1 has what each audio decoder was opened with (hle/audiodec.lisp), which the states before it lack
(define-state :packages (:sys.vita) :variables (*state-version*))
(define-state-version 1)

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3) *dsp-hash* (if (= *opt-hashes* 1) 1 0)))

(defun machine-size () (+ 960 (* 65536 544)))
(defun machine-title-id ()
  (and (= sys.vita::*game-title-from-sfo* 1)
       (title-bytes sys.vita::+game-title+ sys.vita::*game-title-len*)))
(define-machine-counters :frames *dsp-vblanks* :insns *cpu-insns* :clock (floor *cpu-insns* +insns-per-usec+)
                         :loaded ((apply-options) (rec-reset-if-any) (media-close-all) (sys.vita::ad-loaded)))
;; a block translated before the HLE rewrote its code (an import stub a module's load binds) must not run again
(defun sys.vita::cpu-code-changed () (rec-reset-if-any) nil)
(defun machine-peek (address) (declare (type u32 address)) (mem-read 32 address :le))

(defun machine-boot ()
  (apply-options)
  (stage-reset)
  (vnet-reset)
  (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4096))
         (u (stage-alloc 4096)) (un (if (= *opt-update* arg-none) 0 (host-arg *opt-update* u 4096))))
    (cond ((or (<= n 0) (< un 0)) fmt-e-io)
          ((= (vpk-p p (wrap 32 n)) 0)
           (let ((r (vita-load-game p (wrap 32 n) u (wrap 32 un))))
             (when (= r 0) (vita-start))
             r))
          ((/= un 0)
           (say 0 "vita: --update " (text u (wrap 32 un)) " with the VPK " (text p (wrap 32 n))
                ": a VPK's game is installed into ux0:app/<title ID>, and its update is looked for at"
                " ux0:patch/<title ID>, not in a host folder")
           fmt-e-format)
          ;; a VPK: installed into the platform's ux0:app/<title ID>, then read from there
          (t (let* ((g (stage-alloc 64)) (gn (vpk-install p (wrap 32 n) g)))
               (declare (type (signed-byte 32) gn))
               (if (< gn 0)
                   gn
                   (progn
                     (setq *game-fs* 1)
                     (let ((r (vita-load-game g (wrap 32 gn) 0 0)))
                       (when (= r 0) (vita-start))
                       r))))))))

(defun machine-run (until)
  (declare (type u64 until) (ignorable until))
  (let ((r (cpu-run 1000000)))
    (when (= r +cpu-go+) (hle-tick) (gpu-tick) (display-tick))
    (cond ((= r +cpu-go+) +run-go+)
          ((= *cpu-faulted* 1) +run-fault+)
          (t +run-exit+))))

(defun machine-status ()
  (say 0 "ok frame " (udec *dsp-vblanks*) " insns " (udec *cpu-insns*) " pc " (hex (arm-pc *cpu*) 8)))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (when (>= *fmt-verbose* 2) (say-trail))
  (hle-say-summary)
  (gpu-say-status)
  (say 0 "run: instructions " (udec *cpu-insns*) ", vblanks " (udec *dsp-vblanks*) ", frame buffers set "
       (udec *dsp-flips*) ", shown " (udec *dsp-shown*))
  (say 0 "run: hle todo calls " (udec *hle-todo-calls*) ", unknown calls " (udec *hle-unknown-calls*)
       ", virtual " (udec (floor *cpu-insns* 444000)) " ms, real " (udec (floor real-us 1000)) " ms")
  (rec-say-summary)
  (when (= *opt-state-hash* 1)
    (say 0 "run: state hash " (hex (state-hash) 16))))

(define-machine-entry)
