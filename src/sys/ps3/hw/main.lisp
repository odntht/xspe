;;;; main.lisp - the PS3 in lle as a program: LV0 placed, the PPU's threads run, a frame each 1/60 s of its time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS3's entry in the lle mode (README.md); the shared options, the
;;;; run loop and save states are the run interface's (src/run/machine.lisp).
;;;; --lv0 names LV0's ELF, --lv1 LV1's (boot.lisp). IMAGE, which may be left out, is the
;;;; disc: no unit reads it yet, so it is only named. No picture is made
;;;; yet: the RSX is not described.

(defpackage :sys.ps3.hw.main
  (:use :cl :core :lib :isa.ppc :sys.ps3.hw :run))

(in-package :sys.ps3.hw.main)

(declaim (type u32 *frames*) (type u64 *next-frame*))
(defparameter sys.ps3.hw:*opt-lv0* arg-none)
(defparameter sys.ps3.hw:*opt-lv1* arg-none)
(defparameter sys.ps3.hw:*opt-flash* arg-none)
(defparameter sys.ps3.hw:*opt-ros* arg-none)
(defparameter sys.ps3.hw:*opt-keys* arg-none)
(defparameter *frames* 0)
(defparameter *next-frame* 0)

(defconstant +frame-ticks+ (floor +ppu-hz+ 60))

(define-machine-options "IMAGE: the disc (an ISO), or none"
  (:path "--lv0" sys.ps3.hw:*opt-lv0* "FILE" "LV0, the first PPU program, as an ELF (the firmware's lv0, decrypted)")
  (:path "--lv1" sys.ps3.hw:*opt-lv1* "FILE" "LV1, the hypervisor, as an ELF (the firmware's lv1.self, decrypted): what lv1ldr places when LV0 asks")
  (:path "--otheros" sys.ps3.hw:*opt-otheros* "FILE" "OtherOS image (petitboot dtbImage.ps3.bin), booted directly on xspe's LV1 hypercall layer")
  (:path "--flash" sys.ps3.hw:*opt-flash* "FILE" "the NOR flash's image: a 16 MiB dump of the console")
  (:path "--ros" sys.ps3.hw:*opt-ros* "FILE" "the CORE_OS package's decrypted payload, to build the flash's image when --flash is not given")
  (:path "--hdd" sys.ps3.hw:*opt-hdd* "FILE" "the disk on the Southbridge's ATA controller 2, unit 0: its image, read-only, its writes in an overlay")
  (:flag "--hdd-rw" sys.ps3.hw:*opt-hdd-rw* "the --hdd image is written in place, not its overlay")
  (:path "--keys" sys.ps3.hw:*opt-keys* "FILE" "a keys file (name = hex), read in place: spp_erk and spp_riv decrypt the security profile for spp_verifier")
  (:path "--bd" sys.ps3.hw:*opt-bd* "FILE" "the disc of the BD drive (an ATAPI DVD-ROM drive) on the Southbridge's ATA controller 1, unit 0: an ISO"))

(defun machine-image-optional-p () t)
(defun machine-options-check () 0)

(define-state :packages (:sys.ps3.hw) :variables (*frames* *next-frame* dev.storage.blk:*blk-disks*)
  :except (sys.ps3.hw::*pc-now* sys.ps3.hw::*hw-lock-held* sys.ps3.hw::*now* sys.ps3.hw::*slice-i*
           sys.ps3.hw::*hw-mmio-written* sys.ps3.hw::*hw-rec-page-pa*
           sys.ps3.hw::*smp-on* sys.ps3.hw::*smp-started* sys.ps3.hw::*smp-done* sys.ps3.hw::*smp-stop-req*
           sys.ps3.hw::*smp-parked* sys.ps3.hw::*smp-epoch* sys.ps3.hw::*smp-slice-n* sys.ps3.hw::*smp-rc*
           sys.ps3.hw::*hw-flush-due* sys.ps3.hw::*hw-runs-at*))

;; the disks' files are the run's and not the state's: a state made with others is refused (src/dev/storage/blk)
(defun machine-before-save () (dev.storage.blk:blk-state-note) nil)
(defun machine-before-load () (dev.storage.blk:blk-state-forget) nil)
(defun machine-state-check (r) (declare (type (signed-byte 32) r)) (dev.storage.blk:blk-state-check r))

(defun apply-options () (setq *fmt-verbose* (min *opt-log* 3)))

(defun machine-size () (+ 1280 (* 65536 720)))
(defun machine-open () (present:present-video-mode 1280 720 16 9) 0)
(define-machine-counters :frames *frames* :insns *insns* :clock (floor *ticks* (floor +ppu-hz+ 1000000))
                         :loaded ((apply-options) (rec-reset-if-any)))
(defun machine-peek (address) (declare (type u32 address)) (phys-read address 4))

(defun present-lv1-fb ()
  (when (= (lv1-fb-take) 1)
    (let* ((w *lv1-fb-w*) (h *lv1-fb-h*) (stride *lv1-fb-stride*)
           (base (+ *lv1-fb-xdr* *lv1-fb-src-off*))
           (lim (+ sys.ps3.hw::+lv1-vram-pa+ sys.ps3.hw::+lv1-vram-size+))
           (end (if (> h 0) (+ base (* (- h 1) stride) (* w 4)) base)))
      (declare (type u32 w h stride) (type u64 base lim end))
      (when (and (> w 0) (> h 0) (<= w 1920) (<= h 1200) (<= end lim)
                 (= (present:present-picture w h) 1))
        ;; X8R8G8B8 big-endian bytes (X,R,G,B) read little-endian as B<<24|G<<16|R<<8|X -> (ash px -8)|#xFF000000
        (dotimes (y h)
          (let ((row (+ base (* y stride))) (dst (* y w)))
            (declare (type u64 row) (type u32 dst))
            (dotimes (x w)
              (let ((px (host-wmem-read32 (+ row (* x 4)))))
                (declare (type u32 px))
                (present:present-picture-put (+ dst x) (logior (ash px -8) #xFF000000))))))
        (present:present-show))))
  nil)

(defun machine-boot ()
  (apply-options)
  (stage-reset)
  (setq *lv1-active* (if (/= *opt-otheros* arg-none) 1 0))
  (mem-reset)
  (if (= *lv1-active* 1)
      (let ((r (load-otheros)))
        (declare (type s32 r))
        (unless (= r 0) (return-from machine-boot r)))
      (progn
        (let ((r (load-lv0)))
          (declare (type s32 r))
          (unless (= r 0) (return-from machine-boot r)))
        (let ((r (load-flash (cond ((/= *opt-flash* arg-none) 1) ((/= *opt-ros* arg-none) 2) (t 0)))))
          (declare (type s32 r))
          (unless (= r 0) (return-from machine-boot r)))
        (lv0ldr-handoff)
        (spp-keys-load (if (/= *opt-keys* arg-none) 1 0))))
  (cpu-reset)
  ;; no barrier between the PPU's two threads where they take turns on one host thread
  (setq *guests-at-once* (if (machine-deterministic-p) 0 1))
  (rec-reset-if-any)
  (setq *frames* 0 *next-frame* +frame-ticks+ *ticks* 0 *insns* 0)
  (if (= *lv1-active* 1)
      (say 1 "ps3: lle, OtherOS placed; both PPU threads at 0x100 on LV1")
      (say 1 "ps3: lle, LV0 placed; thread 0 at the system reset vector"))
  0)

(defun machine-deterministic-p ()
  (or (not (build-has :threads-host)) (= *opt-deterministic* 1)))

(defun hw-smp-wanted-p ()
  (and (build-has :threads-host) (not (machine-deterministic-p))))

(defun machine-run (until)
  "the machine to the next frame (1/60 s of its time)"
  (declare (type u64 until) (ignorable until))
  (let ((r (cpu-run *next-frame*)))
    (when (= r +cpu-go+)
      (present-lv1-fb)
      (setq *frames* (+ *frames* 1) *next-frame* (+ *next-frame* +frame-ticks+)))
    (if (= r +cpu-go+) +run-go+ +run-fault+)))

(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*))
  (say-cpu))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (when (>= *fmt-verbose* 2) (say-cpu))
  (sio-flush)
  (sc-tty-flush)
  (say-unassigned)
  (say-gelic)
  (say-sbpic)
  (say-patac)
  (say-lv1)
  (rec-say-summary)
  (hw-cpu-block-say)
  (say 1 "run: exceptions " (udec sys.ps3.hw::*faults*) ", interrupts " (udec sys.ps3.hw::*intrs*))
  (say 0 "run: instructions " (udec *insns*) ", frames " (udec *frames*) ", virtual "
       (udec (floor *ticks* (floor +ppu-hz+ 1000))) " ms, real " (udec (floor real-us 1000)) " ms"))

(define-machine-entry)
