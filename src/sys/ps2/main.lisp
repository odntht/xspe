;;;; main.lisp - the PS2 as a program: boot a disc image or executable, run it, show its pictures.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS2's part of the emulator binary of XSPE_MACHINE=ps2 (docs/run.md,
;;;; "The PS2"); the command line's shared options, the run loop, the
;;;; control mode and save states are the run interface's
;;;; (src/run/machine.lisp). Here: its options, boot (load.lisp: SYSTEM.CNF's
;;;; BOOT2, or an ELF), a run to the next vertical blank (run.lisp) that
;;;; stops at the program's exit, an exception or a deadlock, its status and
;;;; summary lines (which start with "run:").

(defpackage :sys.ps2.main
  (:use :cl :core :lib :sys.ps2 :run))

(in-package :sys.ps2.main)

(declaim (type u64 *opt-hashes* *opt-cards* *opt-osd-video* *opt-console-region* *opt-gs* *opt-vu1-interp*
               *opt-vu1-lockstep* *opt-trace-gif*)
         (type u8 *gs-refused*))
(defparameter *opt-hashes* 0)
(defparameter *opt-cards* 0)
(defparameter *opt-osd-video* 0)        ; 0 component, 1 rgb
(defparameter *opt-console-region* 0)   ; 0 the disc's, then japan usa europe asia china
(defparameter *opt-gs* 3)               ; --gs: 0 cpu, 1 gpu, 2 check; 3 not given (gpu where it can be)
(defparameter *opt-vu1-interp* 0)       ; --vu1-interp: VU1's programs interpreted where the build recompiles them
(defparameter *opt-vu1-lockstep* 0)     ; --vu1-lockstep: every recompiled VU1 block checked against the interpreter
(defparameter *opt-trace-gif* 0)        ; --trace-gif: the trace says the GIF's quadwords, not the primitives
(defparameter *gs-refused* 0)           ; 1: --gs asked for the device and it could not be had: nothing runs

(define-machine-options "IMAGE: a PS2 disc image (.chd, .iso, or a .bin of 2352-byte sectors), an ELF executable, or an IRX the IOP runs alone (as ps2link's execiop)"
  (:flag "--frame-hashes" *opt-hashes* "say each new picture's size and hash")
  (:flag "--cards" *opt-cards* "memory cards in both slots: FS-ROOT/ps2/mcard0.bin, mcard1.bin")
  (:flag "--vu1-interp" *opt-vu1-interp* "run VU1's micro programs in the interpreter (default: recompiled where the build has VU1's recompiler, src/rec/ps2x86.lisp)")
  (:flag "--vu1-lockstep" *opt-vu1-lockstep* "check every recompiled VU1 block against the interpreter run from the same state, and say the differences")
  (:flag "--trace-gif" *opt-trace-gif* "the control mode's trace N says each quadword the GIF's paths give the GS, and the privileged registers at each vertical blank, instead of the primitives")
  (:video-aspect ("4:3" "full" "16:9") "the TV's shape the OSD configuration tells the game (its screen type) and the window's: 4:3, full or 16:9, the last two shown 16:9 (default 4:3)")
  (:word "--osd-video" *opt-osd-video* "OUT" "the video output the OSD configuration tells the game: component (Y Cb/Cr) or rgb (SCART) (default component)" ("component" "rgb"))
  (:word "--console-region" *opt-console-region* "REGION" "the console's region, rom0:ROMVER's letter: disc (the boot file's), japan, usa, europe, asia or china (default disc)" ("disc" "japan" "usa" "europe" "asia" "china"))
  (:word "--gs" *opt-gs* "MODE" "where the GS's local memory lives: cpu, gpu (its transfers and picture on the presenter's device; the default where it has shaderInt64), check (gpu, and the device's memory and picture compared with the CPU's at every picture)"
   ("cpu" "gpu" "check") :default "gpu where the device has shaderInt64"))

;; the machine's state, for save states: the EE, the GS, the VUs, the kernel
;; and IOP HLE, the devices; RAM in guest memory
(define-state :packages (:sys.ps2)
              ;; the recompiler's code lines (mem.lisp), not the machine's
              :except (sys.ps2::*code-lines* sys.ps2::*code-dirty* sys.ps2::*code-ndirty* sys.ps2::*code-overflow*
                       ;; the pictures whose hashes the device layer makes later (show.lisp): the run's, not the machine's
                       sys.ps2::*gs-hash-pics* sys.ps2::*gs-hash-sizes* sys.ps2::*gs-hash-head* sys.ps2::*gs-hash-n*))

;; VU1's recompiler (src/rec/ps2x86.lisp), in a build that has it: on unless --interp or --vu1-interp
(defmacro ps2-vu1-rec-options ()
  (let ((f (and (find-package :rec) (find-symbol "VU-REC-OPTIONS" :rec))))
    (and f (fboundp f)
         `(progn (setq ,(find-symbol "*VU-REC-STATUS-EXACT*" :rec) (if (exact-p vu-status) 1 0))
                 (,f (if (or (= *opt-interp* 1) (= *opt-vu1-interp* 1)) 0 1) (if (= *opt-vu1-lockstep* 1) 1 0))))))

(defmacro ps2-vu1-rec-summary ()
  (let ((f (and (find-package :rec) (find-symbol "VU-REC-SUMMARY" :rec))))
    (and f (fboundp f) `(,f))))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 2) *kern-log* (wrap 32 *opt-log*)
        sys.ps2::*pic-log* (wrap 32 *opt-hashes*) sys.ps2::*gif-trace* (wrap 8 *opt-trace-gif*)
        sys.ps2::*osd-screen* (wrap 8 *opt-video-aspect*) sys.ps2::*osd-video* (if (= *opt-osd-video* 0) 1 0)
        sys.ps2::*console-region* (wrap 8 *opt-console-region*))
  (ps2-vu1-rec-options)
  nil)

(defun clock-usec () (floor sys.ps2::*ee-cycles* 294))

;;; ---- the run interface's hooks (src/run/machine.lisp) ----------------------------------------

;; VU1's micro memory is another now, and its recompiler is told (src/rec/vu.lisp, VU-REC-STATUS-ASK)
(defun machine-loaded () (setq isa.vu::*vu-micro-written* 1) nil)

(defun machine-size () (+ 640 (* 65536 448)))
;; the GS on the device (src/sys/ps2/gsqueue.lisp) only writes the upload buffer: it may be device memory (ReBAR)
(defun machine-upload-write-only-p () t)
(define-machine-counters :frames sys.ps2::*vblanks* :insns sys.ps2::*ee-insns* :clock (clock-usec))
(defun machine-peek (address) (declare (type u32 address)) (sys.ps2::mips-bus-read32-peek address))
(defun machine-loaded ()
  "a state was loaded: the options again, the video mode told again; the GS's memory on the device goes back to the
   machine's"
  (apply-options)
  (rec-reset-if-any)
  (setq sys.ps2::*video-told* 0)
  ;; the key the last picture was made for came with the state: a still screen would be shown nothing
  (setq sys.ps2::*pic-key* #xFFFFFFFFFFFFFFFF)
  (sys.ps2::gs-loaded)
  (dotimes (slot 2)
    (when (= (sys.ps2::mc-loaded slot) 1) (sys.ps2::mcfs-changed slot)))
  nil)

(defun machine-before-save ()
  "a state is about to be saved: the GS's pages newer on the device come back into the machine's memory, and
   the CLUT the device loaded into the machine's; what the cards hold is noted"
  (sys.ps2::mc-note)
  (when (= sys.ps2::*gs-mode* 1)
    (sys.ps2::gs-want-all)
    (sys.ps2::gs-pull)
    (isa.gs:gs-clut-back sys.ps2:*gsm*))
  nil)

(defun machine-title-id ()
  (and (/= sys.ps2::*boot-path* 0) (= sys.ps2::*boot-irx* 0)
       (title-boot-serial sys.ps2::*boot-path* sys.ps2::*boot-path-len*)))

(defun machine-options-check ()
  "the options that would be given for nothing -> 0, or -1 after saying which"
  (if (and (= *opt-no-gpu* 1) (or (= *opt-gs* 1) (= *opt-gs* 2)))
      (progn (option-error
               (host-write-string (if (= *opt-gs* 1) "--gs gpu" "--gs check"))
               (host-write-string " keeps the GS's local memory on the presenter's device, and --no-gpu opens none"))
             -1)
      0))

(defun say-gs-why (r)
  "why GSVK-OPEN refused with R, after what the line said so far, and the line's end"
  (declare (type s32 r))
  (host-write-string (case r (-1 "the device has no shaderInt64") (-2 "the device layer did not make its memory")
                       (-4 "this GPU host has no GS shader pair yet")
                       (t "a shader was not built")))
  (host-newline)
  nil)

(defun machine-open ()
  "the presenter is open: the GS's local memory goes on its device (--gs gpu or check, or not given), or stays
   on the CPU; the run says which and why"
  (unless (= *opt-gs* 0)
    (setq sys.ps2::*gs-mode* (if (= *opt-gs* 2) 2 1))
    (let ((r (sys.ps2::gs-open)))
      (cond ((= r 0)
             (if (= *opt-gs* 2)
                 (say 1 "run: gs drawn on the GPU and on the CPU, compared at every picture (float semantics, HLE)")
                 (say 1 "run: gs drawn on the GPU with float semantics (HLE): pictures repeat on this device and driver only")))
            ((= *opt-gs* 3)
             (setq sys.ps2::*gs-mode* 0)
             (when (>= *fmt-verbose* 1)
               (host-write-string "run: gs drawn on the CPU: ")
               (say-gs-why r)))
            (t
             (setq sys.ps2::*gs-mode* 0 *gs-refused* 1)
             (host-write-string (if (= *opt-gs* 1) "run: refused: --gs gpu" "run: refused: --gs check"))
             (host-write-string " needs the GS's local memory on the device, and ")
             (say-gs-why r)))))
  0)

(defun machine-boot ()
  (apply-options)
  (stage-reset)
  (isa.gs:gs-reset *gsm*)
  (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4096))
         (r (if (<= n 0) fmt-e-io (ps2-boot-image p n))))
    (when (= r 0)
      (if (= sys.ps2::*boot-irx* 0)
          (kern-boot sys.ps2::*elf-entry* sys.ps2::*elf-gp*)
          (progn (sys.ps2::kern-boot-idle)
                 (setq r (sys.ps2::ps2-start-irx))))
      (sys.ps2::mc-reset)
      (when (= *opt-cards* 1)
        (when (= r 0) (setq r (sys.ps2::mc-open 0)))
        (when (= r 0) (setq r (sys.ps2::mc-open 1)))))
    r))

(defun machine-run (until)
  "at most to the next vertical blank (a pad script applies between them)"
  (declare (type u64 until))
  (unless (= *gs-refused* 0)
    (return-from machine-run +run-fault+))
  (let ((stop (sys.ps2::ps2-run *opt-insns* (+ sys.ps2::*vblanks* 1)
                                (if (= until #xFFFFFFFFFFFFFFFF) until (* 294 until)))))
    (cond ((= stop 0) +run-go+)
          ((= stop 1) +run-exit+)
          (t +run-fault+))))

(defun machine-trace (frames)
  "the control mode's trace N: a line per GS primitive up to frame FRAMES (src/sys/ps2/present.lisp)"
  (declare (type u64 frames))
  (setq sys.ps2::*gs-trace-until* frames)
  (when (= *opt-trace-gif* 0) (sys.ps2::vu1-micro-say))
  0)

(defun machine-status ()
  (say 0 "ok frame " (udec sys.ps2::*vblanks*) " insns " (udec sys.ps2::*ee-insns*)
       " pictures " (udec sys.ps2::*pictures*) " threads " (udec (sys.ps2::thr-count))))

;; the recompiler's counts (src/rec/ps2.lisp, REC-SUMMARY), in a build that has it
(defmacro ps2-rec-summary ()
  (let ((f (and (find-package :rec) (find-symbol "REC-SUMMARY" :rec))))
    (and f (fboundp f) `(,f))))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (save-files-last (sys.ps2::mc-flush-late))
  (let ((g sys.ps2::*gsm*))
    ;; --frame-hashes: the pictures whose hashes the device makes after their frames, said before the summary
    (sys.ps2::ps2-frame-hash)
    ;; where the run ends: each processor's threads and what they wait on, the DMA and interrupt state
    (when (>= *opt-log* 1)
      (sys.ps2::kern-say-threads)
      (when (= sys.ps2::*iop-lle-on* 1) (sys.ps2::iop-say-threads))
      (host-write-string "run: intc I_STAT ") (host-write-hex sys.ps2::*intc-stat* 8)
      (host-write-string " I_MASK ") (host-write-hex sys.ps2::*intc-mask* 8)
      (host-write-string ", dmac D_STAT ") (host-write-hex (sys.ps2::d-stat) 8)
      (host-write-string ", CHCR of channels 0-9:")
      (dotimes (ch 10) (host-write-string " ") (host-write-hex (sys.ps2::d-chcr ch) 8))
      (host-newline))
    (say 0 "run: instructions " (udec sys.ps2::*ee-insns*) ", vblanks " (udec sys.ps2::*vblanks*)
         ", pictures " (udec sys.ps2::*pictures*) ", threads " (udec (sys.ps2::thr-count))
         ", syscalls " (udec sys.ps2::*kern-syscalls*))
    (unless (= sys.ps2::*gs-mode* 0)
      (sys.ps2::ps2-gs-summary)
      (when (= sys.ps2::*gs-mode* 2)
        (say 0 "run: gs check: " (udec sys.ps2::*gs-checks*) " pictures, " (udec sys.ps2::*gs-check-words*)
             " words of local memory differed, " (udec sys.ps2::*gs-check-far*) " of them far (float semantics, HLE), "
             (udec sys.ps2::*gs-check-pictures*) " pictures' hashes differed")))
    (say 0 "run: gs prims " (udec (isa.gs:gsm-prims g)) ", pixels " (udec (isa.gs:gsm-pixels g))
         ", transfers " (udec (isa.gs:gsm-xfers g)) ", dma quadwords " (udec sys.ps2::*dma-qwords*)
         ", vu1 programs " (udec (isa.vu:vu-programs sys.ps2::*vu1*))
         ", vu0 programs " (udec (isa.vu:vu-programs sys.ps2::*vu0*)))
    (say 0 "run: vu0 window on vu1's registers: read " (udec isa.vu:*vu-window-reads*) ", status among them "
         (udec isa.vu:*vu-window-status*) ", written " (udec isa.vu:*vu-window-writes*)
         ", of a register not known " (udec isa.vu:*vu-window-unknown*))
    (say 1 "run: gs pmode " (hex (aref (isa.gs:gsm-priv g) 0) 8) " smode2 " (hex (aref (isa.gs:gsm-priv g) 2) 8)
         " dispfb1 " (hex (aref (isa.gs:gsm-priv g) 7) 16) " display1 " (hex (aref (isa.gs:gsm-priv g) 8) 16)
         " dispfb2 " (hex (aref (isa.gs:gsm-priv g) 9) 16) " display2 " (hex (aref (isa.gs:gsm-priv g) 10) 16))
    (say 1 "run: gs frame1 " (hex (aref (isa.gs:gsm-reg g) #x4C) 16) " frame2 " (hex (aref (isa.gs:gsm-reg g) #x4D) 16)
         " prim " (hex (aref (isa.gs:gsm-reg g) 0) 8) " scissor1 " (hex (aref (isa.gs:gsm-reg g) #x40) 16)
         " test1 " (hex (aref (isa.gs:gsm-reg g) #x47) 8) " xyoffset1 " (hex (aref (isa.gs:gsm-reg g) #x18) 16))
    (say 0 "run: todo calls " (udec *kern-todo*) ", unknown calls " (udec *kern-unknown*)
         ", iop calls " (udec sys.ps2::*iop-calls*) ", iop servers without HLE " (udec sys.ps2::*iop-unknown*))
    (if (= sys.ps2::*iop-modules* 0)
        (say 0 "run: iop modules loaded 0")
        (say 0 "run: iop modules loaded " (udec sys.ps2::*iop-modules*) ", the last "
             (text sys.ps2::*iop-last-module* sys.ps2::*iop-last-module-len*)))
    (unless (= sys.ps2::*iop-calls* 0)
      (say 0 "run: iop last call: server " (hex sys.ps2::*iop-last-sid* 8) " function " (hex sys.ps2::*iop-last-fn* 8)))
    (unless (= sys.ps2::*iop-io-unknown* 0)
      (say 0 "run: iop accesses to registers not modelled " (udec sys.ps2::*iop-io-unknown*)
           " (the first 16 said at --log 1)"))
    (unless (= sys.ps2::*iop-bind-none* 0)
      (say 0 "run: iop binds answered none " (udec sys.ps2::*iop-bind-none*) ", the first of server "
           (hex sys.ps2::*iop-bind-none-sid* 8)))
    (host-write-string "run: virtual ")
    (say-hundredths (floor (* (clock-usec) 100) 1000000))
    (host-write-string " s, real ")
    (say-hundredths (floor (* real-us 100) 1000000))
    (host-write-string " s; ")
    (host-write-udec (if (= real-us 0) 0 (floor sys.ps2::*ee-insns* real-us)))
    (host-write-string " M instructions/s; last picture hash ")
    (host-write-hex (ps2-frame-hash) 16)
    (host-newline)
    (rec-say-summary)
    (ps2-rec-summary)
    (ps2-vu1-rec-summary)))

(define-machine-entry)
