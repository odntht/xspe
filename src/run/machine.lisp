;;;; machine.lisp - one machine interface: the shared command line, run loop, control mode, save states and summary.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An emulator binary is this file's entry around one machine. The
;;;; machine's main.lisp (its XSPE_MACHINE_MAIN) declares its own options
;;;; with DEFINE-MACHINE-OPTIONS (the shared ones below come first) and
;;;; defines again the hooks this file calls; nothing here knows which
;;;; machine it runs:
;;;;
;;;;   (machine-boot)            boot *OPT-IMAGE* -> 0, or an error (said)
;;;;   (machine-open)            after the presenter opened (its GPU's share) -> 0
;;;;   (machine-frames)          frames shown so far (flips, vblanks)
;;;;   (machine-clock)           the virtual clock, microseconds
;;;;   (machine-insns)           guest instructions run
;;;;   (machine-run until)       run on, at most to the next frame, the
;;;;                             instruction limit and virtual time UNTIL ->
;;;;                             +RUN-GO+, +RUN-EXIT+ (the program ended) or
;;;;                             +RUN-FAULT+ (said why)
;;;;   (machine-status)          the control mode's "ok frame ..." line
;;;;   (machine-trace frames)    the control mode's trace N -> 0, or -1 when the machine has none
;;;;   (machine-before-load)     a state is about to load
;;;;   (machine-before-save)     a state is about to be saved: what the machine keeps elsewhere (a GPU) into its globals
;;;;   (machine-state-check r)   host-state-load gave R -> R, or -4 when the machine refuses the globals the
;;;;                             file put in place (they replaced the running machine's), after saying why
;;;;   (machine-loaded)          a state was loaded: settings again, host caches reset
;;;;   (machine-summary real-us) the "run:" lines
;;;;   (machine-peek address)    a guest word, for --peek
;;;;   (machine-stall-dump)      the watchdog fired: every guest thread's
;;;;                             state, for a run that goes on with no new
;;;;                             frame -> T when said now, NIL when the
;;;;                             machine says it in its run's next turn
;;;;                             (where its threads are at work), with the
;;;;                             watchdog's last line
;;;;   (machine-needed-check)    defined by DEFINE-MACHINE-OPTIONS: 0, or -1
;;;;                             after saying which option this build's
;;;;                             mode needs (:needs) is not given
;;;;   (machine-options-check)   the options parsed: 0, or -1 after saying
;;;;                             (OPTION-ERROR) which the machine refuses
;;;;                             together or without another
;;;;   (machine-title-id)        the game's ID (a disc's serial, a title ID) to the
;;;;                             window's title being written -> T, or NIL
;;;;                             when the machine knows none
;;;;   (machine-image-optional-p) T when the machine runs with no IMAGE (the
;;;;                             q35's firmware): no IMAGE is then not refused
;;;;   (machine-upload-write-only-p) T when the machine's presenter never reads
;;;;                             the upload buffer back (host-vkp-upload-to-guest):
;;;;                             it may then be device memory the host writes
;;;;                             (present-open's mode 16)
;;;;   (machine-deterministic-p) T when this run's guest threads are on the
;;;;                             deterministic scheduler (or the machine has
;;;;                             none on host threads): states are saved and
;;;;                             loaded only then (state-refused-p)
;;;;
;;;; Time: paced (the default) the virtual clock never runs ahead of real
;;;; time (pace.lisp); --deterministic runs on the virtual clock alone, the
;;;; same run every time. Pads: a pad script applies its lines due at each
;;;; frame (host-pad-script-step); the control mode reads commands between
;;;; runs (host-control-read). Save states: the machine's DEFINE-STATE
;;;; globals with guest memory (host-state-save, -load; docs/run.md).
;;;; Frames: the presenter shows them (src/present), --dump-frames writes
;;;; them, the machine hashes its own (its options).

(in-package :run)

(defconstant +run-go+ 0)
(defconstant +run-exit+ 1)
(defconstant +run-fault+ 2)
(defconstant +run-stopped+ 3)   ; a signal asked the binary to stop (host-stop-requested)

;;; ---- the shared options ----------------------------------------------------------------------

(declaim (type u32 *opt-image*)
         (type u64 *opt-headless* *opt-no-gpu* *opt-frames* *opt-insns* *opt-deterministic* *opt-unpaced* *opt-log*
               *opt-control* *opt-peek* *opt-width* *opt-height* *opt-help* *opt-shot* *opt-watchdog*
               *opt-video-out* *opt-fullscreen* *opt-video-aspect* *opt-net* *opt-touch-overlay*))
(defparameter *opt-image* arg-none)
(defparameter *opt-headless* 0)
(defparameter *opt-no-gpu* 0)
(defparameter *opt-frames* 0)          ; 0: no limit
(defparameter *opt-insns* 0)           ; 0: no limit
(defparameter *opt-deterministic* 0)
(defparameter *opt-unpaced* 0)
(defparameter *opt-log* 1)
(defparameter *opt-control* 0)
(defparameter *opt-peek* 0)            ; 0: none
(defparameter *opt-width* 0)           ; 0: the machine's (machine-size)
(defparameter *opt-height* 0)
(defparameter *opt-help* 0)
(defparameter *opt-watchdog* 60)       ; seconds of running with no new frame; 0: no watchdog
(defparameter *opt-shot* 0)
(defparameter *opt-video-out* 0)       ; the index of --video-out's word: 0 auto
(defparameter *opt-net* 0)             ; the index of --net's word: 0 loop, 1 off, 2 lan, 3 host
(defparameter *opt-fullscreen* 0)
(defparameter *opt-touch-overlay* 0)
(defparameter *opt-video-aspect* 0)    ; the index of --video-aspect's word, in the machine's words (its first: the default)
(declaim (type u64 *opt-interp*))
(defparameter *opt-exact* 0)           ; --exact NAME: 1 + the weakening's place in EXACT-NAMES, 0 none
(defparameter *opt-interp* 0)          ; --interp: the CPU interpreted in a build with its recompiler (CPU-RECOMPILED-P)
(declaim (type u32 *opt-explore*))
(defparameter *opt-explore* arg-none)  ; --explore FILE: the argument's index (a build with the explore switch)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *shared-options*
    '((:flag "--headless" *opt-headless* "render offscreen, no window (default: a window when a display is there)")
      (:flag "--touch-overlay" *opt-touch-overlay* "draw the raw touch controller overlay and map touches to pad 0")
      (:flag "--no-gpu" *opt-no-gpu* "no presenter: the GPU draws in the machine, nothing is shown")
      (:number "--frames" *opt-frames* "N" "stop after N frames (default 0: no limit)")
      (:number "--insns" *opt-insns* "N" "stop after N guest instructions (default 0: no limit)")
      (:setting "--dump-frames" "PRESENT_DUMP" "DIR" "headless: write each frame shown as DIR/frame-NNNNN.ppm (default: none written)")
      (:flag "--interp" *opt-interp* "interpret every guest instruction (default: recompiled where the machine has a recompiler onto this host, as a run's first line says)")
      (:flag "--deterministic" *opt-deterministic* "time deterministic: the virtual clock alone, as fast as the host goes, the same run every time with the same input (default: time paced)")
      (:flag "--unpaced" *opt-unpaced* "time unpaced: keep host threads, no real-time pacing (as fast as the host goes)")
      (:number "--log" *opt-log* "N" "0 quiet, 1 boot and summary (default), more: the machine's")
      (:setting "--pad-script" "PAD_SCRIPT" "FILE" "pad 0 from FILE, the keyboard and the first gamepad merged over it (docs/run.md, \"Scripted input\"; default: the keyboard and the first gamepad)")
      (:setting "--pad-route" "PAD_ROUTE" "FILE" "a scripted run's input as the guest got it, the live presses merged over the script, written as a pad script that replays it (default: none written)")
      (:flag "--control" *opt-control* "commands on stdin: run N, press/release B, stick L|R X Y, shot, status, save F, load F, trace N, quit")
      (:setting "--control-log" "CONTROL_LOG" "FILE" "with --control: log the pad commands with their frames, a pad script (default: no log)")
      (:setting "--load-state" "LOAD_STATE" "FILE" "start from a save state (written by the control mode's save)")
      (:number "--width" *opt-width* "N" "the presenter's width (default 0: the machine's)")
      (:number "--height" *opt-height* "N" "the presenter's height (default 0: the machine's)")
      (:number "--peek" *opt-peek* "ADDR" "at the end: 64 guest words from ADDR (for a disassembler)")
      (:number "--watchdog" *opt-watchdog* "S" "after S seconds of running with no new frame, every guest thread's state, once (default 60; 0: never)")
      (:flag "--shot" *opt-shot* "headless: at the end, the shown frame to kit-shot.ppm")
      (:word "--video-out" *opt-video-out* "MODE" "the video modes the console offers the game: auto, the best it has (docs/run.md, \"Video out\"; default auto)" ("auto"))
      (:word "--net" *opt-net* "MODE" "the network the console has (docs/run.md, \"Network\"): loop, its loopback alone; off, none; lan and host, the host's network, in a build with it (default loop)" ("loop" "off" "lan" "host"))
      (:flag "--fullscreen" *opt-fullscreen* "the window full screen, at the screen's resolution, the picture in its aspect (default: a window the size of the console's mode)")
      (:flag "--help" *opt-help* "this text"))
    "the options every machine's binary takes")
  ;; --explore (docs/run.md, "Explore"): in a build with the explore switch an option, else refused with the switch
  ;; that puts it in a build (and no line of --help, which the GUI reads for it)
  (defun explore-option ()
    (if (member :explore (core::build-features))
        '(:path "--explore" *opt-explore* "FILE"
          "the main CPU's assembly in FILE (or its words, .word) through the kit's recompiler: the host code it makes, disassembled, on stdout; no IMAGE (docs/run.md, \"Explore\")")
        '(:refuse "--explore" "this kit was built without --explore (-DXSPE_WITH_EXPLORE=ON puts it in a build)")))
  ;; the machine's recompiler (cmake/switch.cmake: XSPE_MACHINE_REC, the interp switch; docs/rec.md)
  (defun rec-pairs ()
    "the machine's recompiler pairs onto the CPU host (the build model's :rec), whether the interp switch leaves
     them out of the build or not: nil for a machine with none there"
    (getf (find-model 'core::build nil) :rec))
  (defun cpu-recompiled-p ()
    "T in a build whose machine runs its CPU in its recompiler: it has a pair, the interp switch is off and
     src/rec is loaded (a test's binary may load the build model without it)"
    (and (rec-pairs) (not (member :interp (core::build-features))) (find-package :rec) t)))

;;; ---- shorthands -------------------------------------------------------------------------------
;;; QEMU's way of naming a machine's media and ROMs (docs/run.md, "Shorthands"): the same names on every
;;; machine, each the thing of that machine most like what QEMU means by it (--hda its first hard disk, or what
;;; it has for one: an S/370's DASD, a Quadra's SCSI disk). The catalog below is every shorthand; a machine
;;; declares the ones it takes among its options,
;;;
;;;   (:shorthand "--cdrom" VAR "FILE" "what it becomes")            as :path: VAR the argument's index
;;;   (:shorthand "--hda" VAR "FILE" "what" :through "--hdz")       a run of them: VAR a u32 array, one each
;;;   (... :through "--hdz" :rw RWVAR)                              and --hda-rw..--hdz-rw: the image written in
;;;                                                                 place (RWVAR's element 1), and --commit [NAME]
;;;                                                                 (src/dev/storage/blk, docs/run.md "Disks")
;;;   (:shorthand "-m" VAR "SIZE" "what" :mib (LO HI))              QEMU's -m: VAR the size in MiB (a M, G or T
;;;                                                                 suffix as QEMU's), LO to HI (HI nil: no top)
;;;   (... :mib (LO HI) :banks (:simms N :bits B :table TABLE))      and the board's banks, for the GUI's picture of
;;;                                                                 them (tools/gui, mopts.c): TABLE a list or a
;;;                                                                 constant of the machine, ((MIB D0 D1 ...) ...),
;;;                                                                 each bank's N SIMMs of D M words of B bits
;;;   (:device "-device" "DRIVER[,PROP=VALUE]..." "what" (DRIVER...))
;;;                                                                 QEMU's -device: the cards the machine's bus
;;;                                                                 takes, each with its properties (cli.lisp)
;;;
;;; and every other one is refused by name, with what it is and the ones the machine takes; a machine may give
;;; its own words for one with (:refuse "--NAME" "why"), and an option of its own of the same name (the PS1's
;;; --bios) is its own. A firmware path with a default is read with lib's ARG-PATH.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *shorthands*
    '((:qemu "--hda" "--hdz" "a hard disk")
      (:qemu "--cdrom" nil "a CD-ROM drive's disc")
      (:qemu "--fda" "--fdb" "a floppy disk")
      (:qemu "--sd" nil "an SD card")
      (:qemu "--bios" nil "the firmware's ROM image")
      (:qemu "--vgabios" nil "the video card's option ROM image, QEMU's romfile=")
      (:qemu "-m" nil "the RAM's size")
      (:qemu "-device" nil "a card on the machine's bus (DRIVER[,PROP=VALUE]...)"))
    "every shorthand: (:qemu FIRST LAST-OR-NIL \"what it stands for\")")
  (defun commit-option ()
    "--commit [NAME], of a machine whose disks take :rw: its variables the block medium's (src/dev/storage/blk)"
    (let ((p (or (find-package :dev.storage.blk)
                 (error ":rw on a machine's disks: the machine loads src/dev/storage/blk before src/run"))))
      (list :path-opt "--commit" (find-symbol "*OPT-COMMIT*" p) (find-symbol "*OPT-COMMIT-GIVEN*" p) "NAME"
            "commit the disks' overlays (IMAGE.xov) into their images before the run starts: all, or the one NAME names (hda..hdz or its image's path, the argument after --commit)")))
  (defun exact-names ()
    "the weakenings (src/core/weaken.lisp) that a run can switch off: those that this build takes and that a recompiler
     tests while it runs. A lock's is the build's, by its switch"
    (remove-if-not (lambda (n) (eq (first (getf (core::find-weakening n) :what)) :field)) (core::weakenings-taken)))
  (defun exact-options ()
    "--exact NAME, where the build has one"
    (let ((names (exact-names)))
      (when names
        (list (list :word "--exact" '*opt-exact* "NAME"
                    "keep exact what this build weakens under NAME (docs/relaxations.md; default none)"
                    (cons "none" (mapcar (lambda (n) (string-downcase (symbol-name n))) names)))))))
  (defun shorthand-names (first last) (if last (range-names first last) (list first)))
  (defun shorthand-of (o)
    "a machine's (:shorthand ...) as cli.lisp's form, or O"
    (if (eq (first o) :shorthand)
        (destructuring-bind (name var meta what &key through mib needs rw banks) (rest o)
          (declare (ignore banks))      ; the GUI's (the picture of the banks), not the run's
          (cond ((and through rw) (list :path-range name through var meta what :rw rw))
                (through (list :path-range name through var meta what))
                (mib (list :number name var meta what :range mib :unit :mib))
                (needs (list :path name var meta what :needs needs))
                (t (list :path name var meta what))))
        o))
  (defun shorthand-refusals (options)
    "the catalog's shorthands no option in OPTIONS (cli.lisp's forms, the shared ones among them) names, each as
     (:refuse-shorthand NAME WHY)"
    (let* ((own (loop for o in options
                      append (case (first o)
                               ((:arg :group) nil)
                               (:path-range (range-names (second o) (third o)))
                               (t (list (second o))))))
           (taken (loop for o in options
                        when (eq (first o) :path-range) collect (format nil "~A..~A" (second o) (third o))))
           (taken (append taken (loop for o in options
                                      when (and (member (first o) '(:path :number))
                                                (find (second o) *shorthands* :key #'second :test #'string=))
                                        collect (second o))))
           (said (if taken (format nil "; its shorthands: ~{~A~^, ~}" taken) "; it takes no shorthand")))
      (loop for (nil lo hi what) in *shorthands*
            append (loop for name in (shorthand-names lo hi)
                         unless (member name own :test #'string=)
                           collect (list :refuse-shorthand name
                                         (format nil "~A (QEMU's shorthand for ~A) names nothing this machine has~A"
                                                 name what said)))))))

;;; ---- the ACPI options ---------------------------------------------------------------------------------
;;; Every machine with ACPI tables (src/lib/acpi, XSPE_ACPI) takes the same options: it names (:acpi) among its
;;; options and gets them all, their variables src/lib/acpi/option.lisp's, which FORM-SET reads. A real board's
;;; firmware is emulated by its header fields and its dumped tables.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *acpi-options*
    '((:path "--acpi-oem-id" "*OPT-ACPI-OEM-ID*" "ID" "the OEM ID of every ACPI table and of the RSDP, up to 6 characters (default XSPE)")
      (:path "--acpi-oem-table-id" "*OPT-ACPI-OEM-TABLE-ID*" "ID" "the OEM Table ID of every ACPI table, up to 8 characters (default XSPE and the table's signature)")
      (:number "--acpi-oem-revision" "*OPT-ACPI-OEM-REVISION*" "N" "the OEM Revision of every ACPI table (default 1)" :range (0 #xFFFFFFFF))
      (:path "--acpi-creator-id" "*OPT-ACPI-CREATOR-ID*" "ID" "the Creator ID of every ACPI table, up to 4 characters (default XSPE)")
      (:number "--acpi-creator-revision" "*OPT-ACPI-CREATOR-REVISION*" "N" "the Creator Revision of every ACPI table (default 1)" :range (0 #xFFFFFFFF))
      (:path "--acpi-tables" "*OPT-ACPI-TABLES*" "FILE" "dumped ACPI tables (binary, acpidump's text or a RAM image) served in place of the machine's, their pointers and checksums made again")
      (:path "--acpi-merge" "*OPT-ACPI-MERGE*" "FILE" "dumped ACPI tables over the machine's: each in place of the machine's of its signature, an SSDT added"))
    "the ACPI options: (KIND NAME VARIABLE-IN-LIB.ACPI META WHAT ...)")
  (defun acpi-options ()
    "the ACPI options as cli.lisp's forms, their variables LIB.ACPI's (a machine that names (:acpi) loads it)"
    (let ((p (or (find-package :lib.acpi)
                 (error "(:acpi) among a machine's options: the machine loads src/lib/acpi (XSPE_ACPI) before src/run"))))
      (loop for (kind name var . rest) in *acpi-options*
            collect (list* kind name (or (find-symbol var p) (error "lib.acpi has no ~A" var)) rest)))))

;;; ---- the options a mode needs ------------------------------------------------------------------------
;;; A :path option (or a path shorthand) names the modes that need it, after "what": (:path "--bios" VAR "FILE"
;;; "what" :needs (:lle)), :mle and :lle only (hle replaces the system's own code). In a build of one of those modes (XSPE_MODE, the build model's :mode), a run without
;;; it is refused before the machine boots (MACHINE-NEEDED-CHECK); in the other modes it stays optional. The
;;; GUI (tools/gui/dumb.c) reads the same declaration, and asks for the file before a game starts.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun option-needs (o)
    "the modes that need option O (cli.lisp's form): its :needs, for a :path; nil for any other"
    (and (eq (first o) :path) (getf (nthcdr 5 o) :needs)))
  (defun needed-check (options)
    "MACHINE-NEEDED-CHECK's definition for OPTIONS (cli.lisp's forms), for this build's mode"
    (let* ((mode (getf (find-model 'core::build nil) :mode))
           (needed (remove-if-not (lambda (o) (and mode (member mode (option-needs o)))) options)))
      (dolist (o options)
        (dolist (m (option-needs o))
          (unless (member m '(:mle :lle))
            (error "~A's :needs names ~S: it takes :mle and :lle (hle replaces the system's own code, and needs no file of it)"
                   (second o) m))))
      `(defun machine-needed-check ()
         "0, or -1 after saying which option this build's mode needs (its :needs) is not given"
         (cond
           ,@(loop for o in needed
                   collect `((= ,(third o) arg-none)
                             (option-error
                               (host-write-string ,(format nil "~A ~A is needed in this build's mode, ~(~A~): ~A"
                                                           (second o) (fourth o) mode (fifth o))))
                             -1))
           (t 0))))))

;; (define-machine-options "what IMAGE is" option...): the command line, the
;; image, the shared options, the machine's (cli.lisp's forms; its :shorthand
;; forms the shorthands it takes, above), then the platform's settings that the
;; loaded subsystems declare (define-host-setting, src/core/host.lisp), each an
;; option, but those the machine declares itself with a (:setting ...) of its
;; own (its :needs, say): PARSE-ARGS, USAGE and MACHINE-NEEDED-CHECK. The parse
;; takes the whole command line, the settings' options among it, so the entry
;; does not parse them again (core's *OWN-COMMAND-LINE*, src/core/setting.lisp)
(defmacro define-machine-options (image &rest options)
  "(:video-aspect (W...) \"what\") among OPTIONS: the shared --video-aspect takes the machine's
   words W, the first its default, into *OPT-VIDEO-ASPECT*; (:acpi): the ACPI options (above)"
  (let* ((options (loop for o in options
                        append (cond ((eq (first o) :video-aspect)
                                      (list (list :word "--video-aspect" '*opt-video-aspect* "ASPECT" (third o) (second o))))
                                     ((eq (first o) :acpi) (acpi-options))
                                     ((and (eq (first o) :shorthand) (getf (nthcdr 5 o) :rw))
                                      (list (shorthand-of o) (commit-option)))
                                     (t (list (shorthand-of o))))))
         (own options)
         (declared (loop for o in (append *shared-options* own)
                         when (eq (first o) :setting) collect (third o)))
         (host-settings (remove-if (lambda (s) (member (third s) declared :test #'string=))
                                   (active-host-settings))))
    `(progn
      (eval-when (:compile-toplevel :load-toplevel :execute)
        (setq *own-command-line* t))
      ,(needed-check own)
      ;; what the user asks of this run is in no state, whatever package holds it. A list inside an option is not looked
      ;; into, on purpose: those of a :device are a card's registers' places, read at each access, so the card is the
      ;; machine's and stays in its state
      (define-run-variables ,@(loop for o in own
                                    append (remove-if-not (lambda (x)
                                                            (and x (symbolp x) (not (keywordp x))
                                                                 (char= (char (symbol-name x) 0) #\*)))
                                                          (rest o))))
      (define-options parse-args usage
       (:arg *opt-image* "IMAGE" ,image)
       (:group "options of every machine:")
       ,@*shared-options*
       ,(explore-option)
       ,@(exact-options)
       ,@(when own `((:group "options of this machine:") ,@own))
       ,@(when host-settings
           `((:group "options of the platform (settings its resolutes read):")
             ,@host-settings))
       ,@(shorthand-refusals (append *shared-options* (list (explore-option)) own host-settings))))))

;;; ---- what the binary is, and how a run goes -----------------------------------------------------
;;; Four things, said in the same words by --help, by a run's first line and by docs/run.md:
;;;   mode    hle, mle or lle: the build's (XSPE_MODE; docs/design.md, "HLE, MLE and LLE")
;;;   cpu     recompiled (the default where the machine has a recompiler onto the CPU host) or interpreted:
;;;           --interp, the build's -DXSPE_MACHINE_INTERP=ON, or no recompiler for the machine on its host
;;;   time    paced (the default: the virtual clock never ahead of real time) or deterministic
;;;           (--deterministic: the virtual clock alone)
;;;   guest threads   on host threads, or on the deterministic scheduler (machine-deterministic-p)

(defmacro say-cpu ()
  "\"; cpu ...\" of a run's first line: what runs the machine's CPU, and the option or switch that changes it"
  (let ((host (getf (find-model 'core::build nil) :rec-host)))
    (cond ((cpu-recompiled-p)
           `(host-write-string (if (= *opt-interp* 1)
                                   "; cpu interpreted (--interp)"
                                   "; cpu recompiled (--interp: interpreted)")))
          ((and (rec-pairs) (member :interp (core::build-features)))
           `(host-write-string "; cpu interpreted (-DXSPE_MACHINE_INTERP=ON)"))
          (host `(host-write-string ,(format nil "; cpu interpreted (no recompiler for this machine on ~(~A~))" host)))
          (t `(host-write-string "; cpu interpreted (no recompiler in this build)")))))

(defmacro exact-p (name)
  "did the user ask for NAME to be kept exact (--exact)? nil where this build does not take the weakening"
  (let ((k (position name (exact-names) :test #'core::same-name-p)))
    (and k `(= *opt-exact* ,(+ k 1)))))

(defmacro say-exact ()
  "a run's line with the weakening it keeps exact"
  (let ((names (exact-names)))
    (when names
      `(when (/= *opt-exact* 0)
         (host-write-string "run: kept exact (--exact): ")
         (host-write-string (case *opt-exact*
                              ,@(loop for n in names for k from 1 collect `(,k ,(string-downcase (symbol-name n))))
                              (t "")))
         (host-newline)))))

(defmacro say-weakenings (before)
  "a line with BEFORE and the weakenings that this build takes (src/core/weaken.lisp), none where it takes none: so a
   wrong picture can be traced to one by its name"
  (let ((names (core::weakenings-taken)))
    (when names
      `(progn (host-write-string ,(format nil "~A~{~A~^, ~} (docs/relaxations.md)" before
                                             (mapcar #'core::weakening-label names))) (host-newline)))))

(defmacro rec-set-enabled ()
  "--interp to the recompiler: off for the run, the machine's CPU interpreted, and a second guest it recompiles (the
   N64's RSP: *RSP-REC-ENABLED*, src/rec/n64x86.lisp) too (nothing in a build without it)"
  (when (cpu-recompiled-p)
    `(progn
       (setq ,(find-symbol "*REC-ENABLED*" :rec) (if (= *opt-interp* 1) 0 1))
       ,@(let ((rsp (find-symbol "*RSP-REC-ENABLED*" :rec)))
           (when (and rsp (boundp rsp))
             `((setq ,rsp (if (= *opt-interp* 1) 0 1))))))))

(defmacro build-words ()
  "\"machine M, mode MODE\" of this build, and the plan set its kit has (cmake/planset.cmake), at build time (a binary with
   no build model: a test's)"
  (format nil "machine ~(~A~), mode ~(~A~)~@[, plans of the set ~A~]" (build-value :machine :none) (build-value :mode :none)
          (getf (find-model 'core::plan-set) :name)))

(defmacro build-title-words ()
  "\"MACHINE-CPU-MODE\" of this build for a window's title, as \"ps3-cell-hle\": the machine, its main CPU's model
   where its machine.cmake names one (XSPE_MACHINE_CPU), and the mode, at build time"
  (format nil "~(~A~)~@[-~(~A~)~]-~(~A~)" (build-value :machine :none) (build-value :cpu nil) (build-value :mode :none)))

(defmacro build-host-words ()
  "the host this build is for, at build time: its system and its C compiler with their versions, \"FreeBSD 15.0 clang
   22.1.8\" (<build>/gen/hostwords.lisp)"
  (getf (find-model 'core::host-words) :words))

(defmacro build-cost-words ()
  "the cost models the build selected (XSPE_COST_GPU, XSPE_COST_CPU), at build time, as \", gpu ga104, cpu znver4\":
   one the build loads none of is left out, and both leave \"\""
  (format nil "~@[, gpu ~(~A~)~]~@[, cpu ~(~A~)~]" *cost-gpu* *cost-cpu*))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun gpu-model-words ()
    "--help's line of the build's GPU cost model and why (src/isa/vk/gpus.lisp, *cost-gpu-device*), or nil in a
     build without Vulkan"
    (let ((d *cost-gpu-device*))
      (cond ((null d) nil)
            ((and *cost-gpu* (string-equal (string *cost-gpu*) (string (car d))))
             (format nil "gpu cost model: ~(~a~), this GPU's (~a)" (car d) (cdr d)))
            (t (format nil "gpu cost model: ~(~a~) (-DXSPE_COST_GPU); this GPU's would be ~(~a~) (~a)"
                       *cost-gpu* (car d) (cdr d)))))))

(defmacro say-gpu-model ()
  "--help's line of the build's GPU cost model and why, at build time; nothing in a build without Vulkan"
  (let ((w (gpu-model-words)))
    (and w `(progn (host-write-string ,w) (host-newline)))))

(defmacro build-modes-words ()
  "the modes the build's machine has, at build time: \"hle, mle, lle\""
  (format nil "~{~(~A~)~^, ~}" (or (build-value :modes nil) (list (build-value :mode :none)))))

(defun say-build ()
  "--help's lines after the usage line: the build's machine and mode, and what a run's first line says"
  (host-write-string "this build: ")
  (host-write-string (build-words))
  (host-write-string " (the build's, -DXSPE_MODE; the machine's modes: ")
  (host-write-string (build-modes-words))
  (host-write-string ")")
  (host-newline)
  (host-write-string "a run's first line says them, its CPU, its time and its scheduler: run: ")
  (host-write-string (build-words))
  (say-cpu)
  (host-write-string "; time paced; guest threads on ")
  (host-write-string (if (build-has :threads-host) "host threads" "the deterministic scheduler"))
  (host-newline)
  (host-write-string "  mode: hle hooks a game's known functions, mle answers the system's kernel and services, lle runs the system's own firmware on modelled hardware")
  (host-newline)
  (host-write-string "  cpu: recompiled, where the machine has a recompiler onto this host (the default), or interpreted: --interp, -DXSPE_MACHINE_INTERP=ON, or no recompiler")
  (host-newline)
  (host-write-string "  time: paced (the default) keeps the virtual clock from running ahead of real time; deterministic (--deterministic) runs on the virtual clock alone")
  (host-newline)
  (host-write-string (if (build-has :threads-host)
                         "  guest threads: on host threads (the default), or on the deterministic scheduler (--deterministic)"
                         "  guest threads: on the deterministic scheduler (this build carries no host threads)"))
  (host-newline)
  (say-weakenings "  weakened: ")
  (say-gpu-model)
  nil)

(defun net-mode-of-word (w)
  "--net's word W as the network state's mode (src/lib/net.lisp)"
  (declare (type u64 w))
  (case w (1 +net-mode-off+) (2 +net-mode-lan+) (3 +net-mode-host+) (t +net-mode-loop+)))

(defun say-net-mode ()
  "a run's second line: the network the console has"
  (host-write-string (case *net-mode*
                       (0 "run: network off, no socket opens")
                       (2 "run: network lan, the host's, to its loopback and its LAN alone")
                       (3 "run: network host, the host's")
                       (t "run: network loop, the console's loopback alone")))
  (host-write-string (if (build-has :net-host) " (--net: loop, off, lan, host)" " (--net: loop, off)"))
  (host-newline)
  nil)

(defun say-input-mode ()
  "a run's third line: that the host's input devices are not read (--input-dev none), or that a deterministic run
   reads them"
  (cond ((setting-is "INPUT_DEV" "none")
         (host-write-string "run: the host's keyboard, pads and pointer are not read (--input-dev none): input is a script's, or none")
         (host-newline))
        ((and (= *opt-deterministic* 1) (not (build-has :input-none)))
         (host-write-string "run: the host's keyboard, pads and pointer are read: a key or a button pressed changes this --deterministic run (--input-dev none: not read)")
         (host-newline)))
  nil)

(defun say-run-mode ()
  "a run's first line: the build's machine and mode, what runs its CPU, this run's time and scheduler"
  (host-write-string "run: ")
  (host-write-string (build-words))
  (say-cpu)
  (host-write-string (cond ((= *opt-deterministic* 1) "; time deterministic")
                           ((= *opt-unpaced* 1) "; time unpaced")
                           (t "; time paced")))
  (host-write-string (if (machine-deterministic-p)
                         "; guest threads on the deterministic scheduler"
                         "; guest threads on host threads"))
  (host-newline)
  (say-weakenings "run: this build weakens: ")
  (say-exact)
  nil)

;;; ---- the window's title ------------------------------------------------------------------------
;;; "ps3-cell-hle (50 FPS) - NPXX00000 - paced, host threads, 954cab1, FreeBSD 15.0 clang 22.1.8, <the Vulkan
;;; device>, gpu ga104, cpu znver4": the build's words (BUILD-TITLE-WORDS) and the frames shown in the last second of
;;; real time; after the first hyphen the game's ID when the machine knows one (MACHINE-TITLE-ID: the PS3's
;;; PARAM.SFO TITLE_ID, a PS1 or PS2 disc's serial), and no hyphen for it when there is none: as the binary is a
;;; core, its frontend has the machine and the ID, from which it finds the game's name; then what a reader of a
;;; picture of the window wants to know of the run and the build, in this order: the run's time (paced or deterministic) and its guest threads' scheduler, as a run's first line
;;; has them (SAY-RUN-MODE); the checkout's commit; the host's system and C compiler with their versions; the
;;; Vulkan device's name; the GPU and CPU cost models the build selected. A title bar often shows 32 characters
;;; or so: the words and the frames come first and fit in 32 (cmake/switch.cmake refuses a build whose words do
;;; not), what is after the hyphen is as long as it needs. The window takes it a character at a time (present's
;;; host-vkp-title); the commit and the device's name are the platform's to add (host-vkp-title-fact).

(defmacro title-literal (&rest parts)
  "PARTS, strings known at build time (a macro's too), to the title being written"
  `(progn ,@(loop for part in parts
                  append (map 'list (lambda (c) `(present:host-vkp-title ,(char-code c)))
                              (if (stringp part) part (macroexpand part))))))

(defun title-number (v)
  "V in decimal to the title being written"
  (declare (type u32 v))
  (let ((d 1))
    (declare (type u32 d))
    (loop while (>= (floor v d) 10) do (setq d (* d 10)))
    (loop while (>= d 1) do
      (present:host-vkp-title (+ 48 (mod (floor v d) 10)))
      (setq d (floor d 10))))
  nil)

(defun run-title (fps)
  "the window's title with FPS frames a second"
  (declare (type u32 fps))
  (title-literal (build-title-words) " (")
  (title-number fps)
  (title-literal " FPS) - ")
  (when (machine-title-id) (title-literal " - "))
  (cond ((= *opt-deterministic* 1) (title-literal "deterministic, "))
        ((= *opt-unpaced* 1) (title-literal "unpaced, "))
        (t (title-literal "paced, ")))
  (if (machine-deterministic-p) (title-literal "deterministic scheduler, ") (title-literal "host threads, "))
  (present:host-vkp-title-fact 2)
  (title-literal ", " (build-host-words) ", ")
  (present:host-vkp-title-fact 1)
  (title-literal (build-cost-words))
  (present:host-vkp-title 0)
  nil)

(defun title-boot-serial (ea len)
  "the serial of a PS1 or PS2 disc whose boot file is the LEN bytes at EA (\"cdrom0:\\ABCD_123.45;1\"): its name
   from four letters and an underscore to the version's semicolon, as ABCD-12345, to the title being written -> T,
   or NIL (nothing written) for a name of another form"
  (declare (type u32 ea len))
  (let ((b 0) (e len))
    (declare (type u32 b e))
    (dotimes (i len)
      (let ((c (mem-read 8 (+ ea i))))
        (cond ((or (= c 92) (= c 58) (= c 47)) (setq b (+ i 1) e len))
              ((and (= c 59) (= e len)) (setq e i)))))
    (let ((ok (if (and (>= e (+ b 6)) (< e (+ b 16)) (= (mem-read 8 (+ ea b 4)) 95)) 1 0)))
      (when (= ok 1)
        (dotimes (k 4)
          (let ((c (logior (mem-read 8 (+ ea b k)) 32)))
            (unless (and (>= c 97) (<= c 122)) (setq ok 0)))))
      (when (= ok 1)
        (loop for i from b below e do
          (let ((c (mem-read 8 (+ ea i))))
            (cond ((= c 95) (present:host-vkp-title 45))       ; _ as -
                  ((= c 46))                                  ; the dot dropped
                  (t (present:host-vkp-title c))))))
      (= ok 1))))

(defun title-hex (v digits)
  "V as DIGITS uppercase hexadecimal digits to the title being written -> T when V is non-zero, else NIL"
  (declare (type u64 v) (type u32 digits))
  (if (or (= v 0) (= digits 0))
      nil
      (progn
        (dotimes (i digits)
          (let ((d (ldb (byte 4 (* 4 (- digits 1 i))) v)))
            (present:host-vkp-title (if (< d 10) (+ 48 d) (+ 55 d)))))
        t)))

(defun title-word-code (w)
  "four ASCII bytes of a little-endian word W (a GBA or DS game code) to the title being written -> T when all
   four are printable non-space ASCII, else NIL"
  (declare (type u32 w))
  (let ((ok 1))
    (declare (type u32 ok))
    (dotimes (k 4)
      (let ((c (ldb (byte 8 (* 8 k)) w)))
        (unless (and (>= c 33) (<= c 126)) (setq ok 0))))
    (when (= ok 1)
      (dotimes (k 4)
        (present:host-vkp-title (ldb (byte 8 (* 8 k)) w))))
    (= ok 1)))

(defun title-bytes (ea len)
  "the printable ASCII ID in up to LEN guest bytes at EA (stopping at NUL, leading and trailing spaces trimmed)
   to the title being written -> T when non-empty and all printable ASCII, else NIL"
  (declare (type u32 ea len))
  (let ((end 0))
    (declare (type u32 end))
    (loop while (and (< end len) (/= (mem-read 8 (+ ea end)) 0)) do (setq end (+ end 1)))
    (let ((b 0) (e end))
      (declare (type u32 b e))
      (loop while (and (< b e) (= (mem-read 8 (+ ea b)) 32)) do (setq b (+ b 1)))
      (loop while (and (> e b) (= (mem-read 8 (+ ea (- e 1))) 32)) do (setq e (- e 1)))
      (let ((ok (if (> e b) 1 0)))
        (declare (type u32 ok))
        (loop for i from b below e do
          (let ((c (mem-read 8 (+ ea i))))
            (unless (and (>= c 32) (<= c 126)) (setq ok 0))))
        (when (= ok 1)
          (loop for i from b below e do
            (present:host-vkp-title (mem-read 8 (+ ea i)))))
        (= ok 1)))))

(defun title-sfo-id (sfo size disc-p)
  "the TITLE_ID (DISC-P 0) or DISC_ID (DISC-P 1) of an SFO (SIZE bytes at SFO) to the title being written -> T,
   or NIL when absent or malformed"
  (declare (type u32 sfo size disc-p))
  (when (and (/= sfo 0) (= (psf-check sfo size) fmt-ok))
    (let ((e (if (= disc-p 0)
                 (psf-entry-bounded sfo size "TITLE_ID")
                 (psf-entry-bounded sfo size "DISC_ID"))))
      (declare (type u32 e))
      (when (/= e 0)
        (let ((data-off (le32 (+ sfo 12)))
              (vlen (le32 (+ e 4)))
              (doff (le32 (+ e 12))))
          (declare (type u32 data-off vlen doff))
          (when (< doff (- size data-off))
            (return-from title-sfo-id
              (title-bytes (+ sfo data-off doff) (min 16 (min vlen (- (- size data-off) doff))))))))))
  nil)

(defun title-json-title-id (buf size)
  "the string value of \"titleId\" in a JSON file (SIZE bytes at BUF, a PS5 param.json) to the title being
   written -> T, or NIL when absent"
  (declare (type u32 buf size))
  (let ((done nil) (i 0))
    (declare (type u32 i))
    (loop while (and (not done) (>= size 9) (<= i (- size 9))) do
      (when (and (= (mem-read 8 (+ buf i)) 34) (bytes= (+ buf i) "\"titleId\""))
        (let ((j (+ i 9)))
          (declare (type u32 j))
          (loop while (and (< j size) (let ((c (mem-read 8 (+ buf j)))) (or (= c 32) (= c 9) (= c 10) (= c 13))))
                do (setq j (+ j 1)))
          (when (and (< j size) (= (mem-read 8 (+ buf j)) 58))
            (setq j (+ j 1))
            (loop while (and (< j size) (let ((c (mem-read 8 (+ buf j)))) (or (= c 32) (= c 9) (= c 10) (= c 13))))
                  do (setq j (+ j 1)))
            (when (and (< j size) (= (mem-read 8 (+ buf j)) 34))
              (setq j (+ j 1))
              (let ((start j))
                (declare (type u32 start))
                (loop while (and (< j size) (/= (mem-read 8 (+ buf j)) 34) (< (- j start) 16))
                      do (setq j (+ j 1)))
                (when (and (< j size) (= (mem-read 8 (+ buf j)) 34))
                  (setq done (title-bytes (+ buf start) (- j start)))))))))
      (setq i (+ i 1)))
    done))

(defun title-fps (frames us)
  "FRAMES shown in US microseconds of real time as frames a second, to the nearest"
  (declare (type u64 frames us))
  (if (= us 0) 0 (wrap 32 (floor (+ (* frames 1000000) (floor us 2)) us))))

(declaim (type u64 *title-at* *title-frames*))
(defparameter *title-at* 0)             ; when the title was last written, real microseconds
(defparameter *title-frames* 0)         ; the frames shown by then

(defun title-reset ()
  "the window is open: its title, no frame shown yet"
  (setq *title-at* (host-real-usec) *title-frames* (present:pr-frames present:*present*))
  (run-title 0)
  nil)

(defun title-step ()
  "once a second of real time: the frames shown in it into the window's title"
  (let* ((p present:*present*) (now (host-real-usec)) (us (wrap 64 (- now *title-at*))))
    (declare (type u64 now us))
    (when (and (= (present:pr-open p) 1) (>= us 1000000))
      (run-title (title-fps (wrap 64 (- (present:pr-frames p) *title-frames*)) us))
      (setq *title-at* now *title-frames* (present:pr-frames p))))
  nil)

;;; ---- the hooks ---------------------------------------------------------------------------------
;;; Defined again by the machine's main.lisp: no direct calls.

(declaim (notinline machine-image-optional-p machine-upload-write-only-p))
(declaim (notinline machine-boot machine-open machine-frames machine-clock machine-insns machine-run
                    machine-status machine-trace machine-loaded machine-summary machine-peek machine-size machine-stall-dump
                    machine-before-load machine-before-save machine-state-check machine-deterministic-p machine-state-lacks-p
                    machine-options-check machine-title-id machine-exit-status))

(defun machine-boot () -1)
(defun machine-open () 0)
(defun machine-frames () 0)
(defun machine-clock () 0)
(defun machine-insns () 0)
(defun machine-run (until) (declare (type u64 until) (ignorable until)) +run-exit+)
(defun machine-status () (host-write-string "ok") (host-newline) nil)
(defun machine-trace (frames) (declare (type u64 frames) (ignorable frames)) -1)
(defun machine-loaded () nil)
(defun machine-stall-dump ()
  (host-write-string "run: watchdog: this machine shows no thread state")
  (host-newline)
  t)
(defun machine-deterministic-p () t)
(defun machine-state-lacks-p (what save)
  "T, after a line WHAT: why, when a state of this machine as it is now would not be whole (SAVE 1), or none ever is
   (SAVE 0 too, for a load)"
  (declare (type string what) (type u8 save) (ignorable what save))
  nil)
(defun machine-options-check () 0)
(defun machine-before-load () nil)
(defun machine-before-save () nil)
(defun machine-state-check (r) (declare (type (signed-byte 32) r)) r)
(defun machine-summary (real-us) (declare (type u64 real-us) (ignorable real-us)) nil)
(defun machine-exit-status () "the kit's exit status when the program ended (+run-exit+): its own, 0 here" 0)
(defun machine-peek (address) (declare (type u32 address) (ignorable address)) 0)
(defun machine-size () "the presenter's default width + 65536 * height" (+ 640 (* 65536 480)))
(defun machine-title-id () "the game's ID to the window's title being written -> T, or NIL when it has none" nil)
(defun machine-image-optional-p ()
  "T for a machine that runs with no IMAGE (a PC's firmware boots with no disk): run-main then refuses none"
  nil)

(defun machine-upload-write-only-p ()
  "T for a machine whose presenter never reads the upload buffer back (host-vkp-upload-to-guest): it may then
   be device memory the host writes (present-open's mode 16)"
  nil)

;; (define-state-version N): what the machine's states hold is of version N, and a state of another one is refused.
;; A machine raises N when a state gains or loses a part of the machine: the loader reports a global that the file
;; lacks and keeps the booted value (docs/run.md, "Save states"), which for a device's registers is a wrong machine.
;; DEFINE-STATE's :variables names *STATE-VERSION*. It is 0 while a state loads, so a file from before the machine
;; had a version leaves 0.
(defconstant +state-refused+ -4)   ; machine-state-check refused the globals loaded: the machine cannot go on
(declaim (type u32 *state-version*))
(defparameter *state-version* 0)

(defun state-version-check (r version)
  "HOST-STATE-LOAD gave R -> R, or +STATE-REFUSED+ (said) when the state it loaded is not of VERSION"
  (declare (type (signed-byte 32) r) (type u32 version))
  (cond ((/= r 0) r)
        ((= *state-version* version) 0)
        (t (say 0 "run: the state was saved by another version of this machine's kit and is not loaded; the save files of"
                " the game are not touched (it is of version " (udec *state-version*) ", this kit loads version "
                (udec version) ")")
           +state-refused+)))

(defmacro define-state-version (version)
  `(progn
     (defun machine-before-save () (setq *state-version* ,version) nil)
     (defun machine-before-load () (setq *state-version* 0) nil)
     (defun machine-state-check (r)
       (declare (type (signed-byte 32) r))
       (state-version-check r ,version))))

;; (define-machine-counters :frames F :insns I :clock C :loaded (FORM...)): the hooks most machines
;; define as one form each, in one place: (machine-frames) F, (machine-insns) I, (machine-clock) C,
;; and (machine-loaded) FORM... then nil; a key not given keeps the default above
(defmacro define-machine-counters (&key (frames nil frames-p) (insns nil insns-p) (clock nil clock-p)
                                        (loaded nil loaded-p))
  `(progn
     ,@(when frames-p `((defun machine-frames () ,frames)))
     ,@(when insns-p `((defun machine-insns () ,insns)))
     ,@(when clock-p `((defun machine-clock () ,clock)))
     ,@(when loaded-p `((defun machine-loaded () ,@loaded nil)))))

(defmacro define-machine-ram-peek (base mask)
  "Read a little-endian word for --peek, wrapping each byte inside the RAM window."
  `(defun machine-peek (address)
     (declare (type u32 address))
     (let ((a (logand address ,mask)))
       (declare (type u32 a))
       (logior (mem-read 8 (+ ,base a))
               (ash (mem-read 8 (+ ,base (logand (+ a 1) ,mask))) 8)
               (ash (mem-read 8 (+ ,base (logand (+ a 2) ,mask))) 16)
               (ash (mem-read 8 (+ ,base (logand (+ a 3) ,mask))) 24)))))

(defmacro define-machine-frame (run stop frame-limit insn-limit &key exit-code)
  "Run to the next frame or instruction limit. Stop 1 is a limit, 2 a fault
unless the machine has an exit code, in which case 2 exits and 3 faults."
  `(progn
     (defun machine-run (until)
       (declare (type u64 until) (ignore until))
       (setq ,frame-limit (wrap 64 (+ (machine-frames) 1)) ,insn-limit *opt-insns* ,stop 0)
       (,run)
       (case ,stop
         ,@(when exit-code '((2 +run-exit+)))
         (,(if exit-code 3 2) +run-fault+)
         (t +run-go+)))
     ,@(when exit-code `((defun machine-exit-status () (wrap 32 ,exit-code))))))

;;; ---- the run --------------------------------------------------------------------------------

(defun window-closed-p ()
  "T once the window was asked to close: by its close button (the presenter pumps the window's events, and the
   window state's ring has the close with its stamp: WINDOW-EVENTS), or by the tests' hand (the setting PAD_LIVE)"
  (or (= (present:present-poll) 1) (= (window-events) 1) (/= *win-close-ns* 0) (= (host-hand-close) 1)))

(defun limit-reached-p ()
  (or (and (/= *opt-frames* 0) (>= (machine-frames) *opt-frames*))
      (and (/= *opt-insns* 0) (>= (machine-insns) *opt-insns*))
      (window-closed-p)))

;;; ---- the watchdog --------------------------------------------------------------------------------
;;; A run that goes on with no new frame (its guest threads run, livelocked, and show nothing) says once, after
;;; --watchdog seconds of it, what every guest thread is doing (machine-stall-dump), and goes on; the summary
;;; says it fired. The seconds are those the guest ran (machine-run): the control mode's pauses and the
;;; pacer's sleeps do not count, and a guest that runs no instruction (stopped, or deadlocked) does not fire it.

(declaim (type u64 *wd-frames* *wd-insns* *wd-run-us* *wd-fired-frame* *wd-fired-insns*) (type u8 *wd-fired*))
(defparameter *wd-frames* 0 "the frames at the last new one")
(defparameter *wd-insns* 0 "the instructions run at the last new frame")
(defparameter *wd-run-us* 0 "microseconds of running since the last new frame")
(defparameter *wd-fired* 0 "1: the watchdog fired (once a run)")
(defparameter *wd-fired-frame* 0 "the frame it fired at")
(defparameter *wd-fired-insns* 0 "the instructions run with no new frame when it fired")

(defun watchdog-step (frames insns us)
  "a machine-run of US real microseconds ended at FRAMES and INSNS -> T when the watchdog fires now"
  (declare (type u64 frames insns us))
  (if (/= frames *wd-frames*)
      (progn (setq *wd-frames* frames *wd-insns* insns *wd-run-us* 0) nil)
      (progn
        (setq *wd-run-us* (wrap 64 (+ *wd-run-us* us)))
        (when (and (/= *opt-watchdog* 0) (= *wd-fired* 0) (> insns *wd-insns*)
                   (>= *wd-run-us* (wrap 64 (* *opt-watchdog* 1000000))))
          (setq *wd-fired* 1 *wd-fired-frame* frames *wd-fired-insns* (- insns *wd-insns*))
          t))))

(defun run-until (table frames)
  "the virtual time the next machine-run may run to. Deterministic, none; paced with the frame's table (TABLE 1),
   a frame just ended (the machine's frames are not FRAMES) waits for the next one's start in the table's one
   deadline wait (HOST-FRAME-WAIT), and a frame then runs at once to its end; a guest that shows no frame for
   *FRAME-AHEAD* is paced; without the table, PACE-WAIT keeps the virtual clock to real time"
  (declare (type u32 table) (type u64 frames))
  (cond ((or (= *opt-deterministic* 1) (= *opt-unpaced* 1)) #xFFFFFFFFFFFFFFFF)
        ((= table 0) (pace-wait (machine-clock)) (pace-limit))
        ((/= (machine-frames) frames) (host-frame-wait (pace-due (machine-clock))) (frame-limit))
        (t (when (>= (machine-clock) (frame-limit))
             (pace-wait (wrap 64 (- (machine-clock) *frame-ahead*))))
           (frame-limit))))

(defun run-loop ()
  "run until a limit or the end -> the last stop code"
  (pace-reset (machine-clock))
  (let ((table (if (or (= *opt-deterministic* 1) (= *opt-unpaced* 1)) 0 (host-frame-on))) (frames (machine-frames)))
    (declare (type u32 table) (type u64 frames))
   (loop
    (when (/= (host-stop-requested) 0) (return +run-stopped+))
    (when (limit-reached-p) (return +run-go+))
    (host-pad-script-step (machine-frames))
    (let ((until (run-until table frames)))
      (setq frames (machine-frames))
      (let* ((t0 (host-real-usec)) (stop (machine-run until)))
        (declare (type u64 t0))
        (when (watchdog-step (machine-frames) (machine-insns) (wrap 64 (- (host-real-usec) t0)))
          (say 0 "run: watchdog: " (udec *opt-watchdog*) " s of running with no new frame, at frame "
               (udec *wd-fired-frame*) ", " (udec *wd-fired-insns*) " instructions run meanwhile; the guest's threads:")
          (when (machine-stall-dump)
            (say 0 "run: watchdog: the run goes on")))
        (title-step)
        (unless (= stop +run-go+)
          (return stop)))))))

(defun load-state ()
  "load the state file (host-state-load) -> 0 loaded, 1 none, negative an error (+STATE-REFUSED+: the machine's
   own check, after the file replaced its globals)"
  (machine-before-load)
  (let ((r (machine-state-check (host-state-load))))
    (when (= r 0)
      (net-loaded)
      (machine-loaded))
    r))

(defun state-refused-p (what save)
  "T, after saying why, when WHAT (the control mode's save or load of a state, SAVE 1 or 0; --load-state is refused with
   the options, run-main) cannot be done in this run: its guest threads are host threads, whose places in their code a state does not
   hold; or the machine has a part that a state does not hold (MACHINE-STATE-LACKS-P)"
  (declare (type string what) (type u8 save))
  (if (machine-deterministic-p)
      (machine-state-lacks-p what save)
      (progn
        (host-write-string what)
        (host-write-string " needs the deterministic scheduler, and this run's guest threads are host threads: ")
        (host-write-string "run it with --deterministic")
        (host-newline)
        t)))

(defconstant +control-tend-usec+ 20000) ; how long the control mode waits for a command before it tends the window

(defun control-loop ()
  "commands from the platform until quit or the end of the run -> the last stop code. While it waits for one the
   window's events are read every +CONTROL-TEND-USEC+, so the window keeps answering its window manager (one that
   does not is offered to be terminated, SIGABRT); a close asked meanwhile ends the run, as a close during a run
   does. Each answer starts on a line of its own, whatever the guest printed last"
  (loop
    (when (/= (host-stop-requested) 0) (return +run-stopped+))
    (let ((ready (host-control-wait (machine-frames) +control-tend-usec+)))
      (when (window-closed-p)
        (host-fresh-line)
        (say 0 "run: the window was asked to close while the control mode waited for a command: the run ends at frame "
             (udec (machine-frames)))
        (return +run-go+))
      (when (= ready 1)
        (let ((code (host-control-read (machine-frames))))
          (unless (= code 1) (host-fresh-line))
          (case code
            (0 (return +run-go+))
            (1 (setq *opt-frames* (+ (machine-frames) (host-control-arg)))
               (let ((stop (run-loop)))
                 (host-fresh-line)
                 (unless (= stop +run-go+)
                   (when (= stop +run-exit+) (say 0 "ok the program ended"))
                   (return stop)))
               (say 0 "ok frame " (udec (machine-frames))))
            (2 (say 0 "ok"))
            (3 (when (shot-or-say "error: ")
                 (say 0 "ok shot kit-shot.ppm frame " (udec (machine-frames)))))
            (4 (machine-status))
            (6 (unless (state-refused-p "error: save" 1)
                 (let ((r (progn (machine-before-save) (host-state-save))))
                   (if (= r 0)
                       (say 0 "ok saved frame " (udec (machine-frames)))
                       (say 0 "error: the state was not saved (" (dec r) ")")))))
            (7 (unless (state-refused-p "error: load" 0)
                 (let ((r (load-state)))
                   (cond ((= r 0) (say 0 "ok loaded frame " (udec (machine-frames))))
                         ((= r +state-refused+)
                          (say 0 "error: the state was not loaded (" (dec r) "): it replaced the machine's globals, so the run stops")
                          (return +run-fault+))
                         (t (say 0 "error: the state was not loaded (" (dec r) ")"))))))
            (8 (let ((r (machine-trace (+ (machine-frames) (host-control-arg)))))
                 (host-fresh-line)
                 (if (= r 0)
                     (say 0 "ok trace to frame " (udec (+ (machine-frames) (host-control-arg))))
                     (say 0 "error: no trace on this machine"))))
            (otherwise (say 0 "error: not a command"))))))))

(defmacro explore-refusal ()
  "why this kit's --explore has nothing to show: it has no recompiler for the main CPU that the explorer drives"
  `(option-error
     (host-write-string
       ,(format nil "--explore shows what the recompiler makes of the main CPU's code, and this kit has none: ~A"
                (cond ((and (rec-pairs) (member :interp (core::build-features)))
                       "it was built with -DXSPE_MACHINE_INTERP=ON")
                      ((rec-pairs)
                       "its recompiler translates through block.lisp's hooks, which the explorer does not drive yet (docs/run.md, \"Explore\")")
                      (t "the machine's CPU is interpreted on this host"))))))

;; Defined again by src/run/explore.lisp in a build with the explorer (docs/lisp.md): no direct calls.
(declaim (notinline explore-main))

(defun explore-main (arg)
  "--explore FILE (argument ARG) -> the exit status. src/run/explore.lisp defines it again in a build whose main
   CPU has the explorer; here it is refused (the command line's status)"
  (declare (type u32 arg) (ignorable arg))
  (explore-refusal)
  2)

(defmacro input-host-word ()
  "the build's input back end (XSPE_INPUT_HOST), as configure names it"
  (substitute #\_ #\- (string-downcase (symbol-name (hid-input-host)))))

(defun shared-options-check ()
  "the shared options that are given for nothing -> 0, or -1 after saying which"
  (cond ((and (= *opt-no-gpu* 1) (= (host-setting-given "PRESENT_DUMP") 1))
         (option-error
           (host-write-string "--dump-frames writes the frames the presenter shows, and --no-gpu opens none: no frame would be written"))
         -1)
        ((and (= *opt-fullscreen* 1) (or (= *opt-headless* 1) (= *opt-no-gpu* 1)))
         (option-error
           (host-write-string (if (= *opt-no-gpu* 1)
                                  "--fullscreen fills the screen with the presenter's window, and --no-gpu opens none"
                                  "--fullscreen fills the screen with the presenter's window, and --headless opens it offscreen")))
         -1)
        ((and (= *opt-fullscreen* 1) (build-case (:gpu-voodoo t) (:gpu-pica t) (t nil)))
         (option-error
           (host-write-string "--fullscreen is not supported on this GPU host (XSPE_GPU=voodoo or pica)"))
         -1)
        ((and (>= *opt-net* 2) (= *opt-deterministic* 1) (build-has :net-host))
         (option-error
           (host-write-string (if (= *opt-net* 2) "--net lan" "--net host"))
           (host-write-string " with --deterministic: the host's network is not deterministic (loop or off is)"))
         -1)
        ((and (>= *opt-net* 2) (not (build-has :net-host)))
         (option-error
           (host-write-string (if (= *opt-net* 2) "--net lan" "--net host"))
           (host-write-string " is the host's network, and this build has none (-DXSPE_NET_HOST=auto puts it in a build): loop or off"))
         -1)
        ((and (= (host-setting-given "INPUT_DEV") 1) (not (setting-is "INPUT_DEV" "none")) (not (build-has :input-evdev)))
         (option-error
           (host-write-string "--input-dev takes device paths from the evdev input back end alone, and this build's is ")
           (host-write-string (input-host-word))
           (host-write-string ": none, the devices not read, is the one value it has here"))
         -1)
        ((and (= *opt-control* 0) (= (host-setting-given "CONTROL_LOG") 1))
         (option-error
           (host-write-string "--control-log logs the control mode's pad commands, and --control is not given: nothing would be logged"))
         -1)
        (t 0)))

(defun run-main ()
  "the binary: the command line, boot, the presenter, a state, the run, the summary -> the exit status"
  (unless (= (parse-args) 0)
    (return-from run-main 2))
  (when (= *opt-help* 1)
    (host-write-string "usage: kit [options] IMAGE")
    (host-newline)
    (say-build)
    (usage)
    (return-from run-main 0))
  (unless (= *opt-explore* arg-none)
    (unless (= *opt-image* arg-none)
      (option-error (host-write-string "--explore FILE runs no game, and was given the IMAGE '")
                    (say-arg *opt-image*)
                    (host-write-string "'"))
      (return-from run-main 2))
    (return-from run-main (explore-main *opt-explore*)))
  (when (and (= *opt-image* arg-none) (not (machine-image-optional-p)))
    (option-error (host-write-string "no IMAGE given (kit [options] IMAGE)"))
    (return-from run-main 2))
  (unless (= (machine-needed-check) 0)
    (return-from run-main 2))
  (unless (= (shared-options-check) 0)
    (return-from run-main 2))
  (unless (= (machine-options-check) 0)
    (return-from run-main 2))
  (when (and (= (host-state-given) 1) (not (machine-deterministic-p)))
    (option-error
      (host-write-string "--load-state needs the deterministic scheduler, and this run's guest threads are host threads: ")
      (host-write-string "run it with --deterministic"))
    (return-from run-main 2))
  (when (and (= (host-state-given) 1) (machine-state-lacks-p "--load-state" 0))
    (return-from run-main 2))
  ;; a deterministic run starts from an empty file system (the maintainer's answer D (a)): what an earlier
  ;; run saved there (a game's save data) would take it another way; a root given (--fs-root)
  ;; is kept
  (when (and (= *opt-deterministic* 1) (= (host-setting-given "FS_ROOT") 0))
    (unless (= (host-setting-fresh-dir "FS_ROOT") 0)
      (option-error (host-write-string "--deterministic: no fresh file system root could be made: give one with --fs-root"))
      (return-from run-main 2)))
  ;; and nobody else writes there while it runs: a root is a deterministic run's alone, or any number of others'
  (unless (= (host-fs-root-hold (if (= *opt-deterministic* 1) 1 0)) 0)
    (option-error
      (host-write-string "the file system root (--fs-root) is in use by another run")
      (host-write-string (if (= *opt-deterministic* 1)
                             ", whose writes would take a --deterministic one another way: give this run a root of its own"
                             ", a --deterministic one, which these writes would take another way: give this run a root of its own")))
    (return-from run-main 2))
  ;; the host's input devices are read unless the run says none: a deterministic run too, which may be played
  (when (setting-is "INPUT_DEV" "none")
    (host-hid-devices 0))
  (rec-set-enabled)
  (setq *net-mode* (net-mode-of-word *opt-net*))
  (when (>= *opt-log* 1)
    (say-run-mode)
    (say-net-mode)
    (say-input-mode))
  (let ((r (machine-boot)))
    (unless (= r 0)
      (say-boot-error r)
      (return-from run-main 1)))
  (unless (= *opt-no-gpu* 1)
    (let* ((size (machine-size))
           (r (present:present-open (if (= *opt-width* 0) (ldb (byte 16 0) size) *opt-width*)
                                    (if (= *opt-height* 0) (ldb (byte 16 16) size) *opt-height*)
                                    ;; a window full screen (4), or of the user's size (8), not the mode's;
                                    ;; the upload buffer never read back (16)
                                    (logior (if (= *opt-headless* 1) 2 0) (if (= *opt-fullscreen* 1) 4 0)
                                            (if (or (/= *opt-width* 0) (/= *opt-height* 0)) 8 0)
                                            (if (machine-upload-write-only-p) 16 0)))))
      (cond ((= r 0)
             (cond ((= *opt-touch-overlay* 1) (kit-touch-set-mode 2))
                   ((= (host-win-get 0 win-host) win-host-android) (kit-touch-set-mode 1)))
             (title-reset) (machine-open))
            ((= r -5)
             (say 0 "run: refused: a display is there and this binary has no window, built without SDL3 "
                  "(XSPE_WITH_SDL3=OFF, or SDL3 not found); give --headless or --no-gpu, or build it with SDL3")
             (return-from run-main 2))
            (t (say 0 "run: no presenter (" (dec r) "): frames are not shown")))))
  (let ((r (load-state)))
    (cond ((= r 0) (say 1 "run: state loaded at frame " (udec (machine-frames))))
          ((< r 0)
           (say 0 "run: the state was not loaded (" (dec r) ")")
           (present:present-close)
           (return-from run-main 1))))
  (let* ((v0 (machine-clock))
         (t0 (host-real-usec))
         (stop (if (= *opt-control* 1) (control-loop) (run-loop)))
         (real (wrap 64 (- (host-real-usec) t0))))
    (when (= stop +run-exit+) (say 1 "run: the program ended"))
    ;; a close the presenter's pump saw first is still in the window's ring, its stamp unread
    (window-events)
    ;; the control mode says its own close
    (when (and (= *opt-control* 0) (= stop +run-go+) (window-closed-p))
      (say 0 "run: the window was asked to close: the run ends at frame " (udec (machine-frames))))
    ;; the window's close, from the window system's stamp of it to here: how long the run took to stop
    (unless (= *win-close-ns* 0)
      (say 1 "run: the window was closed, " (udec (floor (wrap 64 (- (host-win-now) *win-close-ns*)) 1000))
           " us before the run stopped"))
    (when (= stop +run-stopped+) (say 0 "run: stopped by signal " (dec (host-stop-requested))))
    (machine-summary real)
    ;; the host's network: its calls, on `lan' and `host' (none on `loop' and `off': tests/run, net_quiet)
    (when (or (>= *net-mode* +net-mode-lan+) (/= *net-host-calls* 0))
      (say 0 "run: host network calls " (udec *net-host-calls*)))
    (unless (= *wd-fired* 0)
      (say 0 "run: the watchdog fired at frame " (udec *wd-fired-frame*) ": " (udec *opt-watchdog*)
           " s of running with no new frame (--watchdog), " (udec *wd-fired-insns*) " instructions run meanwhile"))
    ;; the control mode waits for its commands in real time, which no machine time stands for
    (when (and (= *opt-deterministic* 0) (= *opt-unpaced* 0) (= *opt-control* 0))
      (say-pace (wrap 64 (- (machine-clock) v0)) real))
    (unless (= *opt-peek* 0)
      (dotimes (i 64)
        (let ((a (wrap 32 (+ *opt-peek* (* 4 i)))))
          (say 0 "peek " (hex a 8) " " (hex (machine-peek a) 8)))))
    (when (and (= *opt-shot* 1) (shot-or-say "run: "))
      (say 0 "run: shot kit-shot.ppm"))
    (present:present-close)
    (cond ((= stop +run-fault+) 3)
          ((= stop +run-stopped+) (+ 128 (host-stop-requested)))   ; as the signal's default would
          ((= stop +run-exit+) (machine-exit-status))
          (t 0))))

(defun say-boot-error (code)
  "say why *OPT-IMAGE* did not boot: the IMAGE argument, status CODE and its reason when known"
  (declare (type s32 code))
  (when (>= *fmt-verbose* 0)
    (host-write-string "run: ")
    (say-arg *opt-image*)
    (host-write-string " did not boot: ")
    (host-write-dec code)
    (when (fmt-error-known-p code)
      (host-write-string ", ")
      (say-fmt-error code))
    (host-newline))
  nil)

(defun shot-or-say (prefix)
  "the shown frame to kit-shot.ppm -> T, or NIL after saying (PREFIX first) why no file was written"
  (declare (type string prefix))
  (let ((r (present:present-shot "kit-shot.ppm")))
    (cond ((= r 0) t)
          ((= *opt-no-gpu* 1)
           (host-write-string prefix)
           (host-write-string "shot kit-shot.ppm not written: --no-gpu, so no presenter holds a frame")
           (host-newline)
           nil)
          (t
           (host-write-string prefix)
           (host-write-string "shot kit-shot.ppm not written: ")
           (host-write-string (cond ((= r -1) "no presenter is open")
                                    ((= *opt-headless* 0)
                                     "the presenter's read-back failed (windowed mode has no offscreen read-back; give --headless)")
                                    (t "the presenter's read-back failed")))
           (host-write-string " (")
           (host-write-dec r)
           (host-write-string ")")
           (host-newline)
           nil))))

(defun say-pace (virtual real)
  "a paced run's line: whether the machine kept up with real time (its VIRTUAL microseconds at least 98% of the
   REAL ones it took), both times, and when it fell behind, the fraction of real speed it ran at"
  (declare (type u64 virtual real))
  (let ((kept (>= (* virtual 100) (* real 98))))
    (host-write-string (if kept "run: paced, kept up with real time: virtual " "run: paced, fell behind real time: virtual "))
    (say-hundredths (ratio100 virtual 1000000))
    (host-write-string " s in real ")
    (say-hundredths (ratio100 real 1000000))
    (host-write-string " s")
    (unless kept
      (host-write-string ", ")
      (say-hundredths (ratio100 virtual real))
      (host-write-string " of real speed"))
    (host-newline))
  nil)

;; the binary's entry: in the machine's main.lisp, after its hooks
(defmacro define-machine-entry ()
  `(define-entry main "main" ()
     (host-exit-status (run-main))
     nil))

;;; ---- for the machines' summaries ---------------------------------------------------------------

;; a machine whose guest has a recompiler (src/rec, docs/rec.md): its counts for the summary, and its blocks dropped
;; (a state loaded, the guest's code changed). Each expands where the machine uses it, after src/rec: to nothing
;; in a build without it. A block's run is counted in the host thread's counters, which REC-ENTERED, REC-RAN
;; and REC-RAN-NATIVE read (a guest of define-rec-guest, A64's, counts there only).
(defmacro rec-say-summary ()
  (let ((p (find-package :rec)))
    (when (and p (find-symbol "REC-RAN" p))
      (flet ((s (n) (find-symbol n p)))
        `(progn
           (say 1 "run: blocks " (udec ,(s "*REC-BLOCKS*")) ", entered " (udec (,(s "REC-ENTERED")))
                ", native " (udec ,(s "*REC-NATIVE*")) ", interpreted " (udec ,(s "*REC-FALLBACK*")))
           (say 1 "run: instructions in blocks " (udec (,(s "REC-RAN"))) ", native " (udec (,(s "REC-RAN-NATIVE")))))))))

(defmacro rec-reset-if-any ()
  (let ((p (find-package :rec)))
    (when (and p (find-symbol "REC-RESET" p)) `(,(find-symbol "REC-RESET" p)))))

(defun ratio100 (n d)
  "N / D with two decimals, as hundredths"
  (declare (type u64 n d))
  (if (= d 0) 0 (floor (* n 100) d)))

(defun say-hundredths (x)
  (declare (type u64 x))
  (host-write-udec (floor x 100))
  (host-write-string ".")
  (host-write-udec (floor (mod x 100) 10))
  (host-write-udec (mod x 10)))

(defun say-run-times (virtual real frames insns)
  "the summary's line of times: the machine's VIRTUAL and the REAL microseconds the run took, the FRAMES a second
   in each, and the INSNS a real microsecond (millions a second)"
  (declare (type u64 virtual real frames insns))
  (host-write-string "run: virtual ")
  (say-hundredths (ratio100 virtual 1000000))
  (host-write-string " s, real ")
  (say-hundredths (ratio100 real 1000000))
  (host-write-string " s; fps emulated ")
  (say-hundredths (ratio100 (* frames 1000000) virtual))
  (host-write-string ", real ")
  (say-hundredths (ratio100 (* frames 1000000) real))
  (host-write-string "; ")
  (host-write-udec (if (= real 0) 0 (floor insns real)))
  (host-write-string " M instructions/s")
  (host-newline)
  nil)
