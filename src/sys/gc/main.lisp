;;;; main.lisp - the GameCube as a program: boot a DOL as the IPL leaves one, run it, show its fields.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The entry of the emulator binary of a GameCube build (XSPE_MACHINE=gc,
;;;; docs/run.md, "The GameCube"). It reads the command line
;;;; (src/run/cli.lisp), loads the DOL (dol.lisp), opens the presenter (a
;;;; window, or offscreen with --headless) and runs the machine a field
;;;; (a frame) at a time until a limit (--frames, --insns), a fault or the
;;;; window's close.
;;;;
;;;; Time is the machine's cycle count (sched.lisp): a run is the same for
;;;; the same DOL and input. The shared options, the run loop, the control
;;;; mode and save states are the run interface's (src/run/machine.lisp);
;;;; this file is the GameCube's part: its options (--frame-hash and --cpi,
;;;; as the PS1's and the N64's), boot, a frame's run, its status and
;;;; summary lines (which start with "run:").

(defpackage :sys.gc.main
  (:use :cl :core :lib :isa.ppc :sys.gc :run))

(in-package :sys.gc.main)

(declaim (type u64 *opt-hash* *opt-cpi* *opt-raster-check*))
(defparameter *opt-hash* 0)
(defparameter *opt-cpi* 1)
(defparameter *opt-raster-check* 0)
(declaim (type u32 *opt-keys* *opt-titles* *opt-nand* *opt-nand-rw* *opt-otp* *opt-make-nand*))
(defparameter *opt-keys* arg-none)
(defparameter *opt-titles* arg-none)
(defparameter *opt-nand* arg-none)
(defparameter *opt-nand-rw* 0)
(defparameter *opt-otp* arg-none)
(defparameter *opt-make-nand* arg-none)

(define-machine-options "IMAGE: a DOL or GameCube/Wii disc image (.iso, .gcm, .rvz, .wia, .wbfs)"
  (:number "--frame-hash" *opt-hash* "N" "print a hash of the VI's picture every N frames (default 0: never)")
  (:number "--cpi" *opt-cpi* "N" "core cycles an instruction takes, 1 to 64 (default 1)" :range (1 64))
  (:number "--raster-check" *opt-raster-check* "N" "every N-th EFB copy or CPU read of the EFB after a draw, the GPU's EFB against the reference rasterizer's (default 0: never)")
  (:path "--keys" *opt-keys* "FILE" "the Wii's common key, from your own console, for an encrypted disc: a line wii_common_key = 32 hex digits, or the key's 16 bytes alone (default: none, and such a disc is refused)")
  (:path "--titles" *opt-titles* "DIR" "the Wii's titles, from your own console: a folder for each, DIR/TITLE/VERSION, with its tmd, its tik and its contents (.app)")
  (:path "--nand" *opt-nand* "FILE" "the Wii's flash (XSPE_MODE=lle): 21000000h bytes, or 400h more with the console's keys; what is written goes to FILE.xov")
  (:flag "--nand-rw" *opt-nand-rw* "the flash's file is written in place, not its overlay")
  (:path "--otp" *opt-otp* "FILE" "the Wii's one-time memory (XSPE_MODE=lle), 128 bytes, or a flash dump's 1024 of keys (default: a made-up console's)")
  (:path "--make-nand" *opt-make-nand* "FILE" "make the flash FILE from the --titles, for the run's one-time memory, and run with it; never over a file that is there"))

;; the machine's state, for save states: the Gekko, the devices, MEM1, ARAM and locked cache in guest memory; what is the
;; run's own of them, state.lisp says. Version 1 puts ARAM at 02000000h and the locked cache at 03000000h; version 2 has the
;; addresses of the disc's reader with the memory they are of, and where the stage ended.
;; Version 3 has the Wii's other CPU, Starlet, in the lle kit (no other build has that package), and what it leaves Broadway;
;; version 4 which flash it was made with.
(define-state :packages (:sys.gc :sys.wii.lle) :variables (*state-version*))
(defconstant gc-state-version 4)

(defun apply-options ()
  "the options that set the machine's globals (again after a state is loaded)"
  (setq *fmt-verbose* (min *opt-log* 3) *hash-every* *opt-hash* *cpi* *opt-cpi* *gc-deterministic* (if (= *opt-deterministic* 1) 1 0))
  (gc-gpu-set-raster-check *opt-raster-check*))

(defun machine-options-check ()
  "the options that would be given for nothing -> 0, or -1 after saying which"
  (cond ((and (/= *opt-raster-check* 0) (= *opt-no-gpu* 1))
         (option-error
           (host-write-string "--raster-check compares the EFB the GPU draws with the reference rasterizer's, and --no-gpu opens no GPU: nothing would be compared"))
         -1)
        ((and (= +gc-wii+ 0) (or (/= *opt-titles* arg-none) (/= *opt-nand* arg-none) (/= *opt-otp* arg-none)
                                 (/= *opt-make-nand* arg-none)))
         (option-error (host-write-string "--titles, --nand, --otp and --make-nand are the Wii's: the GameCube has none of them"))
         -1)
        ((and (= *opt-nand-rw* 1) (= *opt-nand* arg-none) (= *opt-make-nand* arg-none))
         (option-error (host-write-string "--nand-rw: there is no --nand FILE to write into"))
         -1)
        ((and (/= *opt-keys* arg-none) (= +gc-wii+ 0))
         (option-error (host-write-string "--keys is the Wii's: no GameCube disc is encrypted"))
         -1)
        (t 0)))

(defun virtual-usec ()
  "the machine's time in microseconds (+cpu-hz+ / 1000000 core cycles each)"
  (floor *now* (floor +cpu-hz+ 1000000)))

;;; ---- the run interface's hooks (src/run/machine.lisp) ----------------------------------------

(defun machine-size () (+ 640 (* 65536 480)))
(define-machine-counters :frames *frames* :insns *insns* :clock (virtual-usec)
                         :loaded ((apply-options) (state-loaded) (rec-reset-if-any)))
(defun machine-peek (address)
  (declare (type u32 address))
  (gc-read32 (logand address (if (= +gc-wii+ 1) #x3FFFFFFC #x01FFFFFC))))
;; GX's copies kept on the GPU: into memory before a state is saved, forgotten before one loads over it
(defun machine-before-save () (gc-gpu-write-back-all) (state-note) (gc-media-note) (setq *state-version* gc-state-version) nil)
(defun machine-before-load () (gc-gpu-forget-all) (gc-media-forget) (setq *state-version* 0) nil)
(defun machine-state-check (r)
  (declare (type (signed-byte 32) r))
  (gc-media-check (state-version-check r gc-state-version)))

(defun machine-boot ()
  (apply-options)
  (gc-reset)
  (when (= +gc-wii+ 1)
    (let ((path (stage-path-arg *opt-keys*)))
      (declare (type u32 path))
      (wii-keys-load path *path-arg-len*))
    (let* ((titles (stage-path-arg *opt-titles*)) (titles-n *path-arg-len*)
           (nand (stage-path-arg *opt-nand*)) (nand-n *path-arg-len*)
           (otp (stage-path-arg *opt-otp*)) (otp-n *path-arg-len*)
           (make (stage-path-arg *opt-make-nand*)) (make-n *path-arg-len*))
      (declare (type u32 titles titles-n nand nand-n otp otp-n make make-n))
      (when (/= (wii-files-load titles titles-n nand nand-n *opt-nand-rw* otp otp-n make make-n) 0)
        (return-from machine-boot fmt-e-io))))
  (let ((r (dol-load *opt-image*)))
    (when (= r 0) (image-boot))
    r))


(defun machine-run (until)
  "a field, or to the instruction limit"
  (declare (type u64 until) (ignore until))
  (setq *frame-limit* (+ *frames* 1) *insn-limit* (if (= *opt-insns* 0) 0 *opt-insns*))
  (when (= *gc-stop* 1) (setq *gc-stop* 0))
  (gc-run)
  (if (= *gc-stop* 3) +run-fault+ +run-go+))


(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*) " pc " (hex (wrap 32 (ppu-pc *cpu*)) 8)
       " msr " (hex (ppu-msr *cpu*) 8) " pi " (hex *pi-cause* 8) "/" (hex *pi-mask* 8)))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (let ((virtual (virtual-usec)))
    (say 0 "run: instructions " (udec *insns*) ", frames " (udec *frames*) ", pc " (hex (wrap 32 (ppu-pc *cpu*)) 8)
         ", unmapped accesses " (udec *gc-unmapped*) ", UART bytes " (udec *uart-bytes*))
    (say-run-times virtual real-us *frames* *insns*)
    (rec-say-summary)
    (cpu-block-say)
    (gc-say-other)
    ;; GX: what the transform of its vertices cost the host, a frame (the CPU's side: src/isa/gx/vtx.lisp)
    (let ((g *gx*))
      (say 0 "run: gx vertices " (udec (isa.gx:fl-vertices g)) ", transformed in " (udec (isa.gx:fl-xform-usec g))
           " us of the host's time, " (udec (floor (* 1000 (isa.gx:fl-xform-usec g)) (max 1 *frames*))) " ns a frame"))
    (unless (= (present:pr-open present:*present*) 0) (gc-gpu-say-status))
    (say 2 "run: msr " (hex (ppu-msr *cpu*) 8) " lr " (hex (wrap 32 (ppu-lr *cpu*)) 8) " pi "
         (hex *pi-cause* 8) "/" (hex *pi-mask* 8) " srr0 " (hex (aref (ppu-spr *cpu*) 26) 8))))

(define-machine-entry)
