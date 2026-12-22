;;;; main.lisp - the PS3 as a program: boot an image, run it, show its frames.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS3's part of the emulator binary (docs/run.md); the command line's
;;;; shared options, the run loop, the control mode and save states are the
;;;; run interface's (src/run/machine.lisp). Here: its options, boot (a disc
;;;; image, SELF or ELF with the loader), runs of the process's threads with
;;;; the scheduler, the recompiler on unless --interp (src/run), which stop at the
;;;; process's exit, a fault or a deadlock, its status, trace and summary.
;;;; The platform's own events (the RSX, vblanks, audio, handlers:
;;;; lv2/plat.lisp) run between slices on the virtual clock.
;;;;
;;;; Time. Paced (the default), the virtual clock never runs ahead of real
;;;; time (src/run/pace.lisp): each sched-run stops at the pace limit, and
;;;; the run loop sleeps until real time catches up, so vblanks come at the
;;;; video mode's rate in real time and an idle game sleeps.
;;;; --deterministic runs on the virtual clock alone, as fast as the host
;;;; goes: the same instructions, the same frames, every time (the tests'
;;;; mode). The PPU's time base (mftb) and the guest's date are the
;;;; virtual clock's on the deterministic scheduler (from 2026-01-01
;;;; 00:00:00 UTC), the host's on host threads (src/sys/ps3/lv2/sched.lisp,
;;;; thread.lisp).
;;;;
;;;; HLE functions without a body, unknown imports and syscalls are
;;;; logged when called and the run goes on with the HLE's default result;
;;;; the summary counts them. The summary's lines start with "run:" and
;;;; are what the tests check.

(defpackage :sys.ps3.main
  (:use :cl :core :lib :isa.ppc :sys.ps3.lv2 :sys.ps3.loader :sys.ps3.rec :sys.ps3.present :run)
  (:import-from :run #:machine-before-save))    ; run does not export it: a defun here without this is never called

(in-package :sys.ps3.main)

;;; ---- options ---------------------------------------------------------------------------------

(declaim (type u64 *opt-spu-interp* *opt-spu-lockstep* *opt-quantum* *opt-profile*) (type u32 *opt-watch*))
(defparameter *opt-spu-interp* 0)
(defparameter *opt-spu-lockstep* 0)
(defparameter *opt-watch* arg-none)    ; the argument ADDR[,LEN] of --watch
(declaim (type u64 *opt-flip-log* *opt-line-log*))
(defparameter *opt-flip-log* 0)
(defparameter *opt-line-log* 0)
;; the system's video setting (src/sys/ps3/lv2/vidout.lisp): --video-out auto's, or the one given
(declaim (type u64 *opt-video-resolution* *opt-video-scan* *opt-video-refresh*))
(defparameter *opt-video-resolution* 0)  ; 0 1080, 1 720, 2 576, 3 480
(defparameter *opt-video-scan* 0)        ; 0 progressive, 1 interlaced
(defparameter *opt-video-refresh* 2)     ; 0 59.94, 1 50, 2 not given: 50 at 576, else 59.94

;; the flip log's clock (src/sys/ps3/lv2/timeline.lisp)
(defun sched-usec () (host-real-usec))
(defparameter *opt-profile* 0)
(defparameter *opt-quantum* 0)         ; 0: the scheduler's default

(define-machine-options "IMAGE: a disc image (.iso), a PS3 package (.pkg, PS3HEN debug or retail), or a SELF or ELF executable"
  (:setting "--dump-programs" "RSX_DUMP" "DIR" "write each RSX vertex/fragment program to DIR (default: none written)")
  (:flag "--spu-interp" *opt-spu-interp* "interpret the SPUs' instructions, the PPU's recompiled (default: both recompiled)")
  (:flag "--spu-lockstep" *opt-spu-lockstep*
         "check every recompiled SPU block against the interpreter, every slot of its state (default: off)")
  (:number "--quantum" *opt-quantum* "N" "instructions a thread runs before the next one (default 10000)" :range (1 nil))
  (:setting "--dkey" "DISC_KEY" "KEY" "the disc key: 32 hex digits, or a .dkey file (default: looked for, --keys)")
  (:setting "--keys" "KEYS_DIR" "DIR" "where <image name>.dkey is looked for (default: keys/ beside the image)")
  (:setting "--app-home" "APP_HOME" "DIR" "the guest's /app_home (default FS-ROOT/app_home)")
  (:setting "--flash" "FLASH" "FILE|DIR" "the guest's /dev_flash, read-only: a PS3UPDAT.PUP file or an extracted firmware dump directory (default FS-ROOT/dev_flash, when there is one)" :needs (:mle))
  (:setting "--tty" "TTY_OUT" "FILE" "append the guest's TTY to FILE (default: to stdout)")
  (:flag "--profile" *opt-profile* "at the end: HLE calls and where threads spend their slices")
  (:flag "--flip-log" *opt-flip-log* "a line per flip: wall and virtual time, the RSX's counts, PPU, SPU and platform time")
  (:flag "--line-log" *opt-line-log* "keep the last 64 stores into each reservation line, for the dump of a run that hangs")
  (:video-aspect ("16:9" "4:3") "the TV's shape the system tells the game (cellVideoOut) and the window's: 16:9 or 4:3 (default 16:9)")
  (:word "--video-resolution" *opt-video-resolution* "R" "the system's output resolution, the game choosing it or one under it: 1080, 720, 576 or 480 (default 1080)" ("1080" "720" "576" "480"))
  (:word "--video-scan" *opt-video-scan* "SCAN" "the output's scan: progressive or interlaced (1080i is 1080 interlaced; 720 has no interlaced mode) (default progressive)" ("progressive" "interlaced"))
  (:word "--video-refresh" *opt-video-refresh* "HZ" "the output's refresh rate: 59.94 or 50 (default 59.94, 50 at 576)" ("59.94" "50") :default "59.94, 50 at 576")
  (:setting "--bdvd" "BDVD" "DIR" "/dev_bdvd as a host directory, when IMAGE is an executable (default: the image's disc)")
  (:setting "--rap-dir" "RAP_DIR" "DIR" "where an NPDRM content's <content id>.rap is looked for (default: none)")
  (:setting "--swkbd-text" "SWKBD_TEXT" "TEXT" "the text the on-screen keyboard answers in the player's place, UTF-8 (default: none: the game's own text, else the user name)")
  (:setting "--klicensee" "KLICENSEE" "HEX" "an NPDRM klicensee, 32 hex digits (default: none)")
  (:setting "--pkg" "PKG_INSTALL" "FILE" "unpack a companion PS3 .pkg (PS3HEN debug or retail: DLC, update, homebrew data) into FS-ROOT before booting IMAGE")
  (:path "--watch" *opt-watch* "ADDR[,LEN]" "log each write to LEN bytes (4; 1 to 64) from ADDR, its writer and pc; the PPU runs interpreted"))

;;; ---- the run --------------------------------------------------------------------------------
;;;
;;; Save states (docs/run.md): the machine is the HLE's globals (the
;;; scheduler, threads, kernel objects, the RSX), the boot thread's PPU and
;;; the run's counters, with guest memory and the platform's share (pad 0,
;;; open host files). The loader's globals are not in it (the same image
;;; boots to the same ones, and they hold keys), nor the presenter's and
;;; the recompiler's (host objects; the recompiler starts empty).

(defconstant run-chunk 2000000)        ; instructions per sched-run call at most

(declaim (type ppu *cpu*))
(defvar *cpu* (make-ppu))

(declaim (type u64 *run-total* *run-todo* *run-unknown*))
(defparameter *run-total* 0)           ; instructions run
(defparameter *run-todo* 0)            ; calls of HLE functions and syscalls without a body
(defparameter *run-unknown* 0)         ; calls of unknown imports and syscalls

;; LV2's globals and the thread machinery's (define-lv2-state), with the boot thread's PPU and the run's counters
(define-lv2-state :variables (*cpu* *run-total* *run-todo* *run-unknown* *state-version*))

;; what the states hold is of this version, and a state of another one is refused. Version 1: a flip that waits for the
;; vblank has the FIFO past it (rsx-flip-wait), where the FIFO stood at it in the states before
(defconstant ps3-state-version 1)

;;; ---- --watch ADDR[,LEN] (src/sys/ps3/lv2/watch.lisp) -------------------------------------------

(declaim (type u32 *watch-arg-ea* *watch-arg-len* *watch-k*))
(defparameter *watch-arg-ea* 0)
(defparameter *watch-arg-len* 0)        ; 0: no watch
(defparameter *watch-k* 0)              ; the byte of the argument being read

(defun watch-digit (c base)
  "the value of character code C as a digit of BASE, or 255"
  (declare (type s32 c) (type u8 base))
  (let ((d (cond ((and (>= c 48) (<= c 57)) (- c 48))
                 ((and (>= c 97) (<= c 102)) (- c 87))
                 ((and (>= c 65) (<= c 70)) (- c 55))
                 (t 255))))
    (if (< d base) d 255)))

(defun watch-field (i)
  "the number of argument I from byte *WATCH-K* up to a comma or the end
   (decimal, or hex after 0x or #x), *WATCH-K* past it -> ARG-BAD-NUMBER when
   there is none or it does not fit 32 bits"
  (declare (type u32 i))
  (let ((base 10) (v 0) (digits 0))
    (declare (type u8 base) (type u64 v) (type u32 digits))
    (when (and (or (= (host-arg-byte i *watch-k*) 35) (= (host-arg-byte i *watch-k*) 48))
               (= (host-arg-byte i (+ *watch-k* 1)) 120))
      (setq *watch-k* (+ *watch-k* 2) base 16))
    (loop
      (let ((d (watch-digit (host-arg-byte i *watch-k*) base)))
        (when (or (= d 255) (> v #xFFFFFFFF)) (return))
        (setq v (+ (* v base) d) *watch-k* (+ *watch-k* 1) digits (+ digits 1))))
    (let ((c (host-arg-byte i *watch-k*)))
      (if (or (= digits 0) (> v #xFFFFFFFF) (not (or (= c -1) (= c 44)))) arg-bad-number v))))

(defmacro watch-refused (&rest body)
  "refuse --watch's argument: BODY writes why, after the option and the argument given"
  `(option-error
     (host-write-string "--watch ")
     (say-arg *opt-watch*)
     (host-write-string ": ")
     ,@body))

(defun watch-option ()
  "read --watch's ADDR[,LEN] -> 0, or 1 after saying what is wrong"
  (if (= *opt-watch* arg-none)
      0
      (progn
        (setq *watch-k* 0)
        (let ((ea (watch-field *opt-watch*)) (len 4))
          (declare (type u64 ea len))
          (when (= ea arg-bad-number)
            (watch-refused (host-write-string "ADDR is not a number (decimal, or hex after 0x or #x)"))
            (return-from watch-option 1))
          (when (= (host-arg-byte *opt-watch* *watch-k*) 44)
            (setq *watch-k* (+ *watch-k* 1) len (watch-field *opt-watch*))
            (when (or (= len arg-bad-number) (/= (host-arg-byte *opt-watch* *watch-k*) -1))
              (watch-refused (host-write-string "LEN is not a number (decimal, or hex after 0x or #x)"))
              (return-from watch-option 1)))
          (when (or (= len 0) (> len 64))
            (watch-refused (host-write-string "LEN ")
                           (host-write-udec len)
                           (host-write-string " is not from 1 to 64"))
            (return-from watch-option 1))
          (when (> (+ ea len) #x100000000)
            (watch-refused (host-write-string "the range ends past the 4 GiB of guest addresses"))
            (return-from watch-option 1))
          (setq *watch-arg-ea* ea *watch-arg-len* len)
          0))))

(defun apply-options ()
  "the options that set the HLE's globals (again after a state is loaded)"
  (setq *fmt-verbose* (min *opt-log* 2)
        *sched-log* (if (>= *opt-log* 3) 1 0)
        *sched-profile* (if (= *opt-profile* 1) 1 0)
        ;; the guest threads on host threads, unless the run is to be the same every time
        sched:*sched-host* (if (= *opt-deterministic* 1) 0 1))
  (sched:sched-lock-prof-set (if (and (= *opt-profile* 1) (sched:sched-host-mode-p)) 1 0))
  ;; a watch sees the PPU's stores only interpreted: recompiled blocks store straight to memory
  (ps3-rec-options (if (or (= *opt-interp* 1) (/= *watch-arg-len* 0)) 0 1)
                   (if (or (= *opt-interp* 1) (= *opt-spu-interp* 1)) 0 1)
                   (if (= *opt-spu-lockstep* 1) 1 0))
  (unless (= *opt-quantum* 0)                    ; 0: not given
    (setq *sched-quantum* *opt-quantum*)))

(defun flips ()
  "the flips the RSX has done"
  (isa.rsx:rsx-flips *gcm-rsx*))

(defun run-budget ()
  "the instructions the next sched-run may run"
  (if (= *opt-insns* 0)
      run-chunk
      (min run-chunk (- *opt-insns* *run-total*))))

(defun say-stop (what)
  "the run ended for a reason other than a limit or the exit"
  (declare (type u8 what))
  (cond ((= what sched-stop-exception)
         (let ((c (sched-stop-cpu)))
           (say 0 "run: exception " (dec (ppu-exc c)) " in thread " (hex (ppu-thread-id (sched-stop-thread)) 8)
                " at pc " (hex (ppu-pc c) 8) " insn " (hex (sched-stop-insn) 8) " lr " (hex (ppu-lr c) 8))
           ;; what a call through a pointer read from memory (an OPD, a vtable) came from
           (ppu-say-gprs c)))
        ((= what sched-stop-deadlock) (say 0 "run: deadlock: every thread waits"))
        (t (say 0 "run: stopped (" (dec what) ")"))))

;;; ---- the run interface's hooks (src/run/machine.lisp) ----------------------------------------

(defun machine-size () (+ 1280 (* 65536 720)))
(define-machine-counters :frames (flips) :insns *run-total* :clock (clock-now))
(defun machine-peek (address) (declare (type u32 address)) (mem-read 32 address))

(defun watch-begin ()
  "start the watch of --watch, after a boot or a state's load"
  (unless (= *watch-arg-len* 0)
    (watch-start *watch-arg-ea* *watch-arg-len*)
    (say 1 "run: watching " (udec *watch-arg-len*) " bytes from " (hex *watch-arg-ea* 8)
         "; the PPU runs interpreted")))

(defun machine-options-check ()
  "the options that contradict each other, or the run's scheduler -> 0, or -1 after saying which"
  (cond ((and (= *opt-spu-lockstep* 1) (or (= *opt-interp* 1) (= *opt-spu-interp* 1) (build-has :threads-host)))
         (option-error
           (host-write-string
             (cond ((= *opt-interp* 1)
                    "--spu-lockstep checks the recompiled SPU blocks, and --interp leaves none: not run")
                   ((= *opt-spu-interp* 1)
                    "--spu-lockstep checks the recompiled SPU blocks, and --spu-interp leaves none: not run")
                   (t "--spu-lockstep keeps one interpreter copy for every SPU, and this build runs each SPU on a host thread of its own (XSPE_THREADS_HOST=ON): not run"))))
         -1)
        ((and (= *opt-video-resolution* 2) (= *opt-video-refresh* 0))
         (option-error (host-write-string "--video-resolution 576 is a 50 Hz mode, and --video-refresh 59.94 was given"))
         -1)
        ((and (= *opt-video-resolution* 3) (= *opt-video-refresh* 1))
         (option-error (host-write-string "--video-resolution 480 is a 59.94 Hz mode, and --video-refresh 50 was given"))
         -1)
        ((and (= *opt-video-resolution* 1) (= *opt-video-scan* 1))
         (option-error (host-write-string "--video-resolution 720 has no interlaced mode, and --video-scan interlaced was given"))
         -1)
        ((/= (watch-option) 0) -1)
        ;; the watch checks the PPU's stores between the deterministic scheduler's slices
        ((and (/= *opt-watch* arg-none) (not (machine-deterministic-p)))
         (watch-refused
           (host-write-string "the watch needs the deterministic scheduler, and this run's guest threads ")
           (host-write-string "are host threads: run it with --deterministic"))
         -1)
        (t 0)))

(defun display-memory ()
  "RSX local memory is the display memory: the display buffers a flip shows are in it (gcmsys.lisp)"
  (host-fmem-display sys.ps3.lv2::rsx-local-base sys.ps3.lv2::rsx-local-size))

(defmacro copy-setting-bytes (name ea max)
  "copy platform setting NAME (a string literal) into guest EA (cap MAX) -> length, or -1 when unset/empty"
  (let ((c0 (gensym "C0")) (n (gensym "N")) (c (gensym "C")) (dst (gensym "EA")) (cap (gensym "MAX")))
    `(let ((,dst ,ea) (,cap ,max) (,c0 (host-setting-byte ,name 0)))
       (declare (type u32 ,dst ,cap) (type s32 ,c0))
       (if (< ,c0 0)
           -1
           (let ((,n 0))
             (declare (type u32 ,n))
             (loop while (< ,n ,cap) do
               (let ((,c (host-setting-byte ,name ,n)))
                 (declare (type s32 ,c))
                 (when (< ,c 0) (return))
                 (mem-write 8 (+ ,dst ,n) ,c)
                 (setq ,n (+ ,n 1))))
             ,n)))))

(defun prepare-flash-pup ()
  "when FLASH (--flash) names a PS3UPDAT.PUP file, unpack its dev_flash into
   <FS_ROOT>/.pup-cache/<sha256>/dev_flash (reusing an existing cache) and point FLASH there -> 0 or < 0"
  (stage-reset)
  (let* ((flash-ea (stage-alloc 4096))
         (root-ea (stage-alloc 4096))
         (out-ea (stage-alloc 4096)))
    (declare (type u32 flash-ea root-ea out-ea))
    (when (= out-ea 0) (return-from prepare-flash-pup fmt-e-space))
    (let ((flen (copy-setting-bytes "FLASH" flash-ea 4095)))
      (declare (type s32 flen))
      (when (<= flen 0) (return-from prepare-flash-pup 0))
      (when (= (pup-probe flash-ea flen) 0)
        (return-from prepare-flash-pup 0))
      (let* ((rlen0 (copy-setting-bytes "FS_ROOT" root-ea 4095))
             (rlen (if (> rlen0 0) rlen0 (put-literal root-ea "./kit-fs")))
             (olen (pup-extract-to-cache flash-ea flen root-ea rlen out-ea 4095)))
        (declare (type s32 rlen0 olen) (type u32 rlen))
        (when (< olen 0) (return-from prepare-flash-pup olen))
        (when (/= (host-setting-set "FLASH" out-ea olen) 0)
          (say 0 "pup: cannot redirect FLASH setting to extracted cache")
          (return-from prepare-flash-pup fmt-e-io))
        (stage-reset)
        0))))

(defun prepare-install-pkg ()
  "when PKG_INSTALL (--pkg) is set, unpack that PS3 .pkg (PS3HEN debug or retail) into FS_ROOT -> 0 or < 0"
  (stage-reset)
  (let* ((pkg-ea (stage-alloc 4096))
         (root-ea (stage-alloc 4096)))
    (declare (type u32 pkg-ea root-ea))
    (when (= root-ea 0) (return-from prepare-install-pkg fmt-e-space))
    (let ((plen (copy-setting-bytes "PKG_INSTALL" pkg-ea 4095)))
      (declare (type s32 plen))
      (when (<= plen 0) (return-from prepare-install-pkg 0))
      (let* ((rlen0 (copy-setting-bytes "FS_ROOT" root-ea 4095))
             (rlen (if (> rlen0 0) rlen0 (put-literal root-ea "./kit-fs")))
             (res (pkg-unpack-file pkg-ea plen root-ea rlen)))
        (declare (type s32 rlen0 res) (type u32 rlen))
        (stage-reset)
        (if (< res 0) res 0)))))

(defun machine-boot ()
  (apply-options)
  (display-memory)
  (when (and (= (ps3-rec-built) 1) (= (ps3-spu-rec-on) 0) (= *opt-interp* 0))
    (say 1 "run: the SPUs interpreted, the PPU recompiled (--spu-interp)"))
  (unless (= (ps3-spu-lockstep-on) 0)
    (say 1 "run: every recompiled SPU block checked against the interpreter (--spu-lockstep)"))
  ;; the system's video setting, the output's mode until the game configures one
  (let ((id (case *opt-video-resolution* (0 1) (1 2) (2 5) (t 4))))
    (sys.ps3.lv2::video-system-set
      id (if (= *opt-video-scan* 1) 0 1) (if (= *opt-video-aspect* 1) 1 2)
      (cond ((= *opt-video-refresh* 1) 2) ((= *opt-video-refresh* 0) 1) ((= id 5) 2) (t 1))))
  (let ((pr (prepare-flash-pup)))
    (when (< pr 0) (return-from machine-boot pr)))
  (let ((kr (prepare-install-pkg)))
    (when (< kr 0) (return-from machine-boot kr)))
  (let ((r (ldr-boot-arg *cpu* *opt-image*)))
    (when (= r 0)
      (watch-begin)
      (setq *line-log* (wrap 8 *opt-line-log*))
      (when (= *opt-flip-log* 1) (time-start *gcm-rsx*)))
    r))

(defun machine-stall-dump () (lv2-stall-report))

;; the output's mode for the presenter (PRESENT-VIDEO-MODE), said again when the game configures another: the
;; mode's lines in its aspect (1080 16:9: 1920x1080; the horizontal-scaled 1080 modes are 1080 outputs)
(declaim (type u32 *video-told*))
(defparameter *video-told* 0)            ; the resolution id | aspect << 8 | 1 << 16 told last, 0 none

(defun video-tell-presenter ()
  (let ((key (logior sys.ps3.lv2::*video-resolution-id* (ash sys.ps3.lv2::*video-aspect* 8) #x10000)))
    (unless (= key *video-told*)
      (setq *video-told* key)
      (let* ((h (sys.ps3.lv2::video-resolution-height sys.ps3.lv2::*video-resolution-id*))
             (wide (/= sys.ps3.lv2::*video-aspect* 1)))
        (present:present-video-mode (if wide (floor (+ (* h 16) 4) 9) (floor (+ (* h 4) 1) 3)) h
                                    (if wide 16 4) (if wide 9 3)))))
  nil)

;; the game's TITLE_ID from its PARAM.SFO (the disc's, or the HDD's once the game asked for it): its key found in
;; the guest copy without the HLE's scratch, as the run loop's thread reads it beside the guest's
(defun machine-title-id ()
  (let ((sfo sys.ps3.lv2::*game-sfo*) (size sys.ps3.lv2::*game-sfo-size*) (done nil))
    (declare (type u32 sfo size))
    (when (and (/= size 0) (>= size 20) (= (le32 sfo) #x46535000))
      (let ((keys (+ sfo (le32 (+ sfo 8)))) (data (+ sfo (le32 (+ sfo 12)))))
        (declare (type u32 keys data))
        (dotimes (i (min (le32 (+ sfo 16)) 64))
          (let ((e (+ sfo 20 (* 16 i))))
            (when (and (not done) (bytes= (+ keys (le16 e)) "TITLE_ID") (= (mem-read 8 (+ keys (le16 e) 8)) 0))
              (let ((v (+ data (le32 (+ e 12)))) (n (min 16 (le32 (+ e 4)))))
                (dotimes (k n)
                  (let ((c (mem-read 8 (+ v k))))
                    (when (or (= c 0) (< c 32) (> c 126)) (return))
                    (present:host-vkp-title c)
                    (setq done t)))))))))
    done))

(defun machine-deterministic-p ()
  "the guest threads on the deterministic scheduler: --deterministic, or a build without host threads"
  (or (= *opt-deterministic* 1) (not (build-has :threads-host))))

(defun machine-state-lacks-p (what save)
  "a save while an encrypted file is open: a state has no keys in it, so the file could not be read on after a load"
  (declare (type string what) (type u8 save))
  (let ((n (if (= save 1) (sys.ps3.lv2::fs-edata-open-n) 0)))
    (declare (type u32 n))
    (when (> n 0)
      (host-write-string what)
      (lib:say 0 ": " (udec n) " encrypted files (EDAT or SDAT) are open, whose keys a state does not hold: save"
               " again once the program has closed them"))
    (> n 0)))

(defun machine-before-save () (setq *state-version* ps3-state-version) nil)
(defun machine-before-load () (setq *state-version* 0) (hle-state-before-load))
(defun machine-state-check (r)
  (declare (type (signed-byte 32) r))
  (hle-state-after-load (state-version-check r ps3-state-version)))

(defun machine-loaded ()
  "a state was loaded: the recompiler starts empty, the options again, the output's mode told again; the arrays
   the presenter keeps in the upload space for a draw to take again are forgotten, the memory they came from being
   the state's now"
  (ps3-rec-reset)
  (lib:media-close-all)
  (sys.ps3.lv2::codec-reset)
  (sys.ps3.lv2::jpgdec-loaded)
  (isa.rsx:rsx-state-loaded *gcm-rsx*)
  (ps3-present-forget-uploads)
  ;; guest memory was mapped again, with no shared range: the display memory said again
  (display-memory)
  (setq *video-told* 0)
  (apply-options)
  (watch-begin)
  (setq *time-log* 0 *line-log* (wrap 8 *opt-line-log*))
  (when (= *opt-flip-log* 1) (time-start *gcm-rsx*))
  nil)

(defun machine-run (until)
  "the threads up to virtual time UNTIL or a chunk of instructions"
  (declare (type u64 until))
  (video-tell-presenter)
  (setq *sched-until* until)
  (setq *run-total* (+ *run-total* (sched-run *cpu* (run-budget))))
  (let ((stop *sched-stop*))
    (cond ((= stop sched-stop-max-steps) +run-go+)
          ((or (= stop sched-stop-hle-todo) (= stop sched-stop-syscall-todo))
           (setq *run-todo* (+ *run-todo* 1))
           +run-go+)
          ((or (= stop sched-stop-hle-unknown) (= stop sched-stop-syscall-unknown))
           (setq *run-unknown* (+ *run-unknown* 1))
           +run-go+)
          ((= stop sched-stop-exit) +run-exit+)
          (t (say-stop stop) +run-fault+))))

(defun machine-trace (frames)
  "the control mode's trace N: a line per draw up to frame FRAMES (src/sys/ps3/present.lisp)"
  (declare (type u64 frames))
  (ps3-trace-until frames)
  0)

(defun machine-status ()
  "the control mode's status line: the frame, instructions, threads, the current thread's pc"
  (let ((c (sched-current-cpu)))
    (say-on 0 "ok frame " (udec (flips)) " insns " (udec *run-total*) " threads " (udec *thr-created*)
         " pc " (hex (ppu-pc c) 8))
    (ps3-present-status)
    (say-on 0
         ;; the RSX's own counts, which --no-gpu keeps too (the presenter's above stay 0)
         " rsx draws " (udec (isa.rsx:rsx-draws *gcm-rsx*)) " clears " (udec (isa.rsx:rsx-clears *gcm-rsx*))
         " transfers " (udec (isa.rsx:rsx-transfers *gcm-rsx*)) " blits " (udec (isa.rsx:rsx-blits *gcm-rsx*))
         " cpu frames " (udec (isa.rsx:rsx-cpu-frames *gcm-rsx*)))
    (ps3-rec-status)
    (host-newline)))

(defun machine-summary (real-us)
  "the run's summary lines"
  (declare (type u64 real-us))
  (lv2-stall-pending)
  (let ((virtual (clock-now)) (n (flips)))
    ;; what made the frames, from the RSX itself: with --no-gpu the presenter counts nothing
    (say 0 "run: instructions " (udec *run-total*) ", threads " (udec *thr-created*)
         ", flips " (udec n) ", draws " (udec (isa.rsx:rsx-draws *gcm-rsx*))
         ", clears " (udec (isa.rsx:rsx-clears *gcm-rsx*)) ", transfers " (udec (isa.rsx:rsx-transfers *gcm-rsx*))
         ", blits " (udec (isa.rsx:rsx-blits *gcm-rsx*)) ", frames the CPU wrote " (udec (isa.rsx:rsx-cpu-frames *gcm-rsx*)))
    (unless (= (isa.rsx:rsx-first-draw *gcm-rsx*) 0)
      (say 0 "run: first draw in frame " (udec (isa.rsx:rsx-first-draw *gcm-rsx*))))
    ;; the texture formats the game set, as the RSX numbers them (81 B8 .. 85 A8R8G8B8, 86 to 88 DXT ..)
    (unless (= (isa.rsx:rsx-texture-formats *gcm-rsx*) 0)
      (say-on 0 "run: texture formats set:")
      (dotimes (k 32)
        (when (logbitp k (isa.rsx:rsx-texture-formats *gcm-rsx*)) (say-on 0 " " (hex (+ #x80 k) 2))))
      (say 0))
    (unless (= (isa.rsx:rsx-first-content *gcm-rsx*) 0)
      (say 0 "run: first flip showing more than one colour: " (udec (isa.rsx:rsx-first-content *gcm-rsx*))))
    (say 0 "run: todo calls " (udec *run-todo*) ", unknown calls " (udec *run-unknown*))
    (ps3-present-summary)
    (audio-say-forgotten)
    (if (sched:sched-host-mode-p)
        (say 1 "run: the guest's date and the PPU's time base (mftb) are the host's (host threads)")
        (say 1 "run: the guest's date and the PPU's time base (mftb) are the virtual clock's, from "
             "2026-01-01 00:00:00 UTC (the deterministic scheduler)"))
    (say-run-times virtual real-us n *run-total*)
    (ps3-rec-summary)
    (unless (= sys.ps3.lv2::*spu-line-wakes* 0)
      (say 1 "run: spu sleeps for a lost reservation that a store ended " (udec sys.ps3.lv2::*spu-line-wakes*)))
    (ps3-rec-lockstep-summary)
    (when (= *opt-profile* 1)
      (hle-write-calls (max 1 (floor *run-total* 1000000)))
      (sched-profile-report 50)
      (when (sched:sched-host-mode-p)
        (sched:sched-lock-prof-dump)))))

(define-machine-entry)
