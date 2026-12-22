;;;; main.lisp - the Xbox Series X|S as a program: load a title's executable and DLLs, run it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine's part of the emulator binary of XSPE_MACHINE=xsx; the
;;;; command line's shared options, the run loop and save states are the run
;;;; interface's (src/run/machine.lisp). IMAGE is the title's executable (a
;;;; PE32+ image); the DLLs it imports that the HLE does not provide are
;;;; loaded from its directory. The D3D12 frame path reaches the presenter only
;;;; through the two hooks below (render target clears and the flip); the rest
;;;; of the GPU is refused and counted (src/os/xbox/hle/xd3gfx.lisp).

(defpackage :sys.xsx.main
  (:use :cl :core :lib :sys.x64 :os.xbox :run))

(in-package :sys.xsx.main)

(declaim (type u32 *opt-game-dir*))
(defparameter *opt-game-dir* arg-none)   ; the argument of --game-dir

(define-machine-options "IMAGE: an Xbox title's executable (a PE32+ image)"
  (:path "--game-dir" *opt-game-dir* "DIR"
         "the folder the title sees as its drive G: (read only; default: the folder IMAGE is in)"))

;; the machine's state, for save states
(define-state :packages (:sys.x64 :os.xbox))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3)))

;;; ---- the run interface's hooks (src/run/machine.lisp) ----------------------------------------

(define-machine-counters :insns *cpu-insns* :loaded ((apply-options) (hle-loaded)))

(defun title-folder (p n)
  "the folder of the LEN-byte path at P, the part before its last /: the title's drive G: when --game-dir is not given"
  (declare (type u32 p n))
  (let ((k 0))
    (declare (type u32 k))
    (dotimes (i n) (when (= (mem-read 8 (+ p i)) 47) (setq k i)))
    (values p k)))

(defun machine-deterministic-p ()
  "the kernel's threads on the deterministic scheduler: --deterministic, or a build without host threads"
  (or (= *opt-deterministic* 1) (not (build-has :threads-host))))

(defun machine-boot ()
  (apply-options)
  (setq sched:*sched-host* (if (machine-deterministic-p) 0 1))
  ;; the wide space, for the decoders that run in it (src/os/xbox/hle/xapush.lisp stages into it)
  (host-wmem-reserve 32)
  (stage-reset)
  (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4096)))
    (if (<= n 0)
        fmt-e-io
        (let ((r (xbox-load-title p (wrap 32 n))))
          (when (= r fmt-ok)
            (if (= *opt-game-dir* arg-none)
                (multiple-value-bind (folder len) (title-folder p (wrap 32 n))
                  (xfile-mount folder len))
                (let* ((d (stage-alloc 4096)) (dn (host-arg *opt-game-dir* d 4000)))
                  (when (>= dn 0) (xfile-mount d (wrap 32 dn)))))
            (xbox-say 0 "entry " (hex (aref *mod-entry* 0) 8) " of " (udec *mod-count*) " modules; imports: "
                      (udec *link-module*) " from modules, " (udec *link-hle*) " HLE, " (udec *link-unknown*) " unknown")
            (xbox-start))
          r))))

(defun machine-exit-status ()
  "the title's exit code (its entry's result, or ExitProcess's), a 32-bit Windows code as the signed status the host takes"
  (sext 32 (wrap 32 *exit-code*)))

(defun machine-peek (address) (declare (type u32 address)) (mem-read 32 address :le))

(defun machine-run (until)
  (declare (type u64 until) (ignorable until))
  ;; the threads, at most a million instructions, and no more than --insns leaves (os-xbox's xbox-run)
  (let ((more (xbox-run (if (= *opt-insns* 0) 1000000 (max 1 (min 1000000 (- *opt-insns* (min *opt-insns* *cpu-insns*))))))))
    (hle-slice)
    (if (and (= more 1) (= *cpu-stopped* 0)) +run-go+ +run-exit+)))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (when (>= *fmt-verbose* 2)
    (say 0 "cpu: at " (hex (isa.x86:x86-rip *cpu*) 8))
    (say-trail))
  (say 0 "run: instructions " (udec *cpu-insns*) ", hle todo calls " (udec *hle-todo-calls*)
       ", unknown calls " (udec *hle-unknown-calls*) ", exit " (udec *exit-code*)
       ", real " (udec (floor real-us 1000)) " ms"))

(define-machine-entry)
