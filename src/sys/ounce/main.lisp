;;;; main.lisp - the Switch 2 as a program: load a program, run it on Horizon's kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The Switch 2's part of the emulator binary of XSPE_MACHINE=ounce, from
;;;; the Switch's (src/sys/nx/main.lisp) with no lle mode; the command
;;;; line's shared options, the run loop and save states are the run
;;;; interface's (src/run/machine.lisp). IMAGE is an NRO (a name that ends
;;;; in .nro), an NSP or an XCI (a game's dump, read in place with the
;;;; user's keys, src/os/horizon/loader/dump.lisp), or an ExeFS folder
;;;; (main.npdm, rtld, main, subsdk*, sdk):
;;;; Horizon's loader (src/os/horizon/loader) places and relocates it in the
;;;; wide space, and refuses an NPDM of the Switch by name (params.lisp). The
;;;; main thread starts at the first module's base, its stack pointer at
;;;; +CODE-BASE+ (the stack grows down below the code).
;;;;
;;;;   * In a build with the kernel (the services switch: the mle and hle
;;;;     modes, hle the default), the step that boots the kernel
;;;;     (horizon-boot, src/os/horizon/kernel/boot.lisp) resets the kernel,
;;;;     IPC and the services, launches the file system (the temporary
;;;;     storage emptied, the RomFS: a dump's, else the game folder's: the
;;;;     parent of the ExeFS folder; an NRO has none) and makes the main
;;;;     thread. The threads
;;;;     then run on the kernel until the process exits or a stop (said).
;;;;   * In a build with no kernel (-DXSPE_SERVICES=OFF), the main thread runs
;;;;     in the A64 interpreter until an SVC, where the run ends and says
;;;;     which.
;;;;
;;;; A save state does not hold the kernel's, the services', IPC's and fs's
;;;; part of the machine yet: a build with the kernel refuses to save or load one.

(defpackage :sys.ounce.main
  (:use :cl :core :lib :isa.a64 :os.horizon :sys.ounce :run))

(in-package :sys.ounce.main)

(declaim (type u64 *opt-tv-resolution*))
(defparameter *opt-tv-resolution* 0)          ; 0 1080, 1 2160
(declaim (type u32 *opt-keys* *opt-title-keys* *opt-update* *opt-mod* *opt-mods-dir* *opt-save*))
(defparameter *opt-keys* arg-none)
(defparameter *opt-title-keys* arg-none)
(defparameter *opt-update* arg-none)
(defparameter *opt-mod* arg-none)
(defparameter *opt-mods-dir* arg-none)
(defparameter *opt-save* arg-none)
(declaim (type u64 *opt-ldn-addr*))
(defparameter *opt-ldn-addr* 0)               ; 0 iface, 1 loop
(declaim (type u64 *opt-hook-verify*))
(defparameter *opt-hook-verify* 0)

(define-machine-options "IMAGE: a Switch 2 program: an NRO, an NSP or XCI (read in place, with the keys), or an ExeFS folder (main.npdm, main, subsdk*)"
  (:path "--keys" *opt-keys* "FILE" "prod.keys, read in place (default: ScarletNX's, in its data folder, else ~/.switch's)")
  (:path "--title-keys" *opt-title-keys* "FILE" "title.keys, for an NCA whose ticket the dump lacks (default: found as prod.keys is)")
  (:path "--update" *opt-update* "FILE" "an update's NSP or XCI, laid over the game's (default: the one IMAGE holds, if any)")
  (:path "--mod" *opt-mod* "DIR" "a mod folder (exefs/, romfs/) laid over the game's ExeFS and extracted RomFS; repeatable, later wins")
  (:path "--mods-dir" *opt-mods-dir* "DIR" "a parent folder of mod subdirectories (ScarletNX mods/ layout), applied in sorted order")
  (:path "--save" *opt-save* "DIR" "save data root directory (default: /nx/save)")
  (:word "--tv-resolution" *opt-tv-resolution* "R" "the picture am tells the game the TV in the dock shows: 1080 (1920x1080) or 2160 (3840x2160) (default 1080)" ("1080" "2160"))
  (:flag "--hook-verify" *opt-hook-verify* "each call of a hook that says what it may touch, the C library's first, runs the program's own code too: the differences and how many calls agreed; the threads on the deterministic scheduler")
  (:word "--ldn-addr" *opt-ldn-addr* "WHERE" "the address of local play (ldn) on --net lan and host: iface, the host's interface's (127.0.0.N when it has none); loop, 127.0.0.N, the first N that no other console on this host has, for several consoles on one host (default iface)" ("iface" "loop")))

;; the TV's picture to am and ldn's address to ldn (src/os/horizon/service/am.lisp, ldn.lisp), in a build with
;; the services: their variables are found when this expands, not named where a build without them reads them
(defmacro ounce-apply-tv ()
  (when (build-has :services)
    `(progn (setq ,(find-symbol "*AM-TV-2160*" "OS.HORIZON.SERVICE") (if (= *opt-tv-resolution* 1) 1 0))
            (setq ,(find-symbol "*LDN-ADDR-LOOP*" "OS.HORIZON.SERVICE") (if (= *opt-ldn-addr* 1) 1 0)))))

(defmacro ounce-apply-save (s sn)
  (when (build-has :services)
    `(,(find-symbol "FS-SET-SAVE-ROOT" "OS.HORIZON.FS") ,s ,sn)))

;; the save state: with the kernel, the thread machinery's too (sched's define-machine-state); sched is loaded
;; with the kernel only, so its macro is found when this expands, not named where a build without it reads it
(defmacro ounce-define-state ()
  ;; a dump's keys (src/os/horizon/loader/nca.lisp, keys.lisp) are left out: a state is a file
  (if (build-has :services)
      `(,(find-symbol "DEFINE-MACHINE-STATE" "SCHED") :packages (:os.horizon :sys.ounce) :except (*nca-key* *tik-key*))
      `(define-state :packages (:os.horizon :sys.ounce) :except (*nca-key* *tik-key*))))

(ounce-define-state)

;; the main thread's stack: below the code region
(defconstant +stack-top+ +code-base+)

;; the hooks judged by the program's own code (src/os/horizon/nn/verify.lisp), in a build with hooks: its variable
;; and its last lines are found when these expand, not named where a build without them reads them
(defmacro ounce-apply-hook-verify ()
  (if (build-has :hle)
      `(setq ,(find-symbol "*HOOK-VERIFY*" "OS.HORIZON.NN") (if (= *opt-hook-verify* 1) 1 0))
      '(when (= *opt-hook-verify* 1) (say 0 "ounce: --hook-verify: this build has no hooks to judge (they are the hle mode's)"))))
(defmacro ounce-say-hook-verify ()
  (when (build-has :hle) `(,(find-symbol "HOOK-VERIFY-SAY" "OS.HORIZON.NN"))))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3) *horizon-trace* (if (>= *opt-log* 4) 1 0))
  (ounce-apply-tv)
  ;; the kernel's threads on host threads, unless the run is to be the same every time (--deterministic) or a
  ;; hook is judged by the program's own code (--hook-verify)
  (build-case (:services (horizon-threads (if (machine-deterministic-p) 1 0))) (t nil))
  (ounce-apply-hook-verify)
  nil)

(defun machine-deterministic-p ()
  "the kernel's threads on the deterministic scheduler: --deterministic, --hook-verify, or a build without host
   threads"
  (build-case (:services (or (= *opt-deterministic* 1) (= *opt-hook-verify* 1) (not (build-has :threads-host))))
              (t t)))

(defun machine-size () (+ 1280 (* 65536 720)))

(defun machine-title-id ()
  (title-hex *npdm-title* 16))

;; the frames shown: with the kernel, vi's count (src/os/horizon/service/vi.lisp, *VI-SHOWN*), as the Switch's
;; (src/sys/nx/main.lisp, NX-FRAMES); with no kernel, none. vi's variable is found when this expands
(defmacro ounce-frames ()
  (if (build-has :services) (find-symbol "*VI-SHOWN*" "OS.HORIZON.SERVICE") 0))
(define-machine-counters :frames (ounce-frames) :insns *ounce-insns*
                         :clock (build-case (:services (horizon-clock)) (t 0)) :loaded ((apply-options) (rec-reset-if-any)))

(defun ounce-apply-mod-options ()
  "register all --mod and --mods-dir command-line arguments in order (later wins)"
  (program-set-mod 0 0)
  (when (or (/= *opt-mod* arg-none) (/= *opt-mods-dir* arg-none))
    (let* ((top *stage-top*) (buf (stage-alloc 4096)) (i 0))
      (declare (type u32 top buf i))
      (when (/= buf 0)
        (loop
          (when (= (host-arg-byte i 0) -2) (return))
          (cond ((and (arg-is i "--mod") (/= (host-arg-byte (+ i 1) 0) -2))
                 (let ((n (host-arg (+ i 1) buf 4096)))
                   (declare (type (signed-byte 32) n))
                   (when (> n 0) (program-add-mod buf (wrap 32 n))))
                 (setq i (+ i 2)))
                ((and (arg-is i "--mods-dir") (/= (host-arg-byte (+ i 1) 0) -2))
                 (let ((n (host-arg (+ i 1) buf 4096)))
                   (declare (type (signed-byte 32) n))
                   (when (> n 0) (program-add-mods-dir buf (wrap 32 n))))
                 (setq i (+ i 2)))
                (t (setq i (+ i 1))))))
      (setq *stage-top* top)))
  nil)

(defun machine-boot ()
  (apply-options)
  (host-wmem-reserve +aspace-bits+)
  (aspace-say)
  (stage-reset)
  (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4096)))
    (if (<= n 0)
        fmt-e-io
        (let* ((u (stage-path-arg *opt-update*)) (un *path-arg-len*)
               (sv (stage-path-arg *opt-save*)) (svn *path-arg-len*)
               (k (stage-path-arg *opt-keys*)) (kn *path-arg-len*)
               (tk (stage-path-arg *opt-title-keys*)) (tn *path-arg-len*))
          (declare (type u32 u un sv svn k kn tk tn))
          (dump-options u un k kn tk tn)
          (ounce-apply-mod-options)
          (when (> svn 0) (ounce-apply-save sv svn))
          (let ((r (program-load-image p n)))
            (declare (type (signed-byte 32) r))
            (when (= r fmt-ok)
              (if (= *program-entry* (aref *mod-base* 0))
                  (say 0 "ounce: " (udec *mod-count*) " modules from " (hex (aref *mod-base* 0) 10)
                       "; the program relocates itself, as on the console")
                  (say 0 "ounce: " (udec *mod-count*) " modules from " (hex (aref *mod-base* 0) 10)
                       "; relocated by the loader (no rtld)"))
              (build-case
                ;; the step that boots the kernel
                (:services (let ((d (program-game-dir p n)))
                             (when (/= (horizon-boot *program-entry* d *game-dir-len* +stack-top+) 0)
                               (setq r fmt-e-unsupported))))
                (t (let ((cpu *ounce-cpu*))
                     (setf (a64-pc cpu) *program-entry*
                           (aref (a64-x cpu) 31) +stack-top+)))))
            r)))))

(defun machine-run (until)
  "with the kernel: its threads up to virtual time UNTIL or a million
   instructions; else: the main thread until an exception, where the run ends"
  (declare (type u64 until) (ignorable until))
  (build-case
    (:services (let ((r (horizon-run until 1000000)))
                 (setq *ounce-insns* (+ *ounce-insns* *horizon-ran*))
                 (case r (0 +run-go+) (1 +run-exit+) (t +run-fault+))))
    (t (machine-run-interp))))

(defun machine-run-interp ()
  "the main thread in the A64 interpreter until an exception: no kernel, so the run ends there"
  (let* ((cpu *ounce-cpu*) (n (a64-run cpu 0 1000000)))
    (setq *ounce-insns* (+ *ounce-insns* n))
    (cond ((= (a64-exc cpu) 0) +run-go+)
          ((= (a64-exc cpu) +exc-syscall+)
           (let ((n (ldb (byte 16 5) (wmem-read 32 (ldb (byte +aspace-bits+ 0) (a64-pc cpu))))))
             (host-write-string "ounce: svc #")
             (host-write-hex n 2)
             (host-write-string " ")
             (svc-say-name n)
             (say 0 " at " (hex (a64-pc cpu) 10) ": no kernel in this build"))
           +run-exit+)
          (t (say 0 "ounce: exception " (udec (a64-exc cpu)) " at " (hex (a64-pc cpu) 10))
             +run-fault+))))

(defun machine-state-lacks-p (what save)
  "a build with the kernel saves and loads no state: it would hold OS.HORIZON's part of the machine alone"
  (declare (type string what) (type u8 save) (ignorable what save))
  (build-case
    (:services (host-write-string what)
               (say 0 ": a state does not hold the kernel's, the services', IPC's and the file system's part of the machine yet")
               t)
    (t nil)))

(defun machine-peek (address)
  "the word at ADDRESS (--peek ADDR): the program's memory, for a disassembler"
  (declare (type u32 address))
  (wr32 (wrap 64 address)))

(defun machine-status ()
  (say 0 "ok frame " (udec (ounce-frames)) " insns " (udec *ounce-insns*)))

(defmacro ounce-define-stall ()
  (flet ((ksym (s) (or (find-symbol s "OS.HORIZON.KERNEL") (error "missing os.horizon.kernel symbol ~A" s)))
         (ssym (s) (or (find-symbol s "SCHED") (error "missing sched symbol ~A" s))))
    (cond
      ((build-has :services)
       `(progn
          (defun ounce-stall-write-state (st)
            (declare (type (unsigned-byte 8) st))
            (host-write-string
              (cond ((= st ,(ssym "THREAD-CREATED")) "created")
                    ((= st ,(ssym "THREAD-READY")) "ready")
                    ((= st ,(ssym "THREAD-WAITING")) "waiting")
                    ((= st ,(ssym "THREAD-ZOMBIE")) "zombie")
                    (t "?"))))

          (defun ounce-stall-body ()
            (say 0 "ounce: clock " (udec (,(ssym "CLOCK-NOW"))) " us, stop " (dec ,(ssym "*SCHED-STOP*"))
                 ", current slot " (udec ,(ssym "*THR-CURRENT*")))
            (dotimes (i ,(ssym "THREAD-MAX"))
              (let ((st (aref ,(ssym "*THR-STATE*") i)))
                (declare (type (unsigned-byte 8) st))
                (unless (= st ,(ssym "THREAD-FREE"))
                  (let ((cpu (aref ,(ksym "*K-CPU*") i))
                        (w (aref ,(ssym "*THR-WAIT*") i))
                        (d (aref ,(ssym "*THR-DEADLINE*") i)))
                    (declare (type (unsigned-byte 8) w) (type (unsigned-byte 64) d))
                    (host-write-string "ounce:   thread ")
                    (host-write-udec (aref ,(ksym "*K-ID*") i))
                    (host-write-string " (slot ") (host-write-udec i)
                    (host-write-string ", handle ") (host-write-hex (aref ,(ksym "*K-HANDLE*") i) 8)
                    (host-write-string ") ")
                    (ounce-stall-write-state st)
                    (when (and (= st ,(ssym "THREAD-WAITING")) (/= w ,(ssym "WAIT-NONE")))
                      (host-write-string " on ")
                      (,(ksym "HORIZON-WRITE-WAIT") w)
                      (cond ((or (= w ,(ksym "WAIT-SYNC")) (= w ,(ksym "WAIT-REPLY")))
                             (host-write-string " ") (host-write-udec (aref ,(ssym "*THR-WARG1*") i))
                             (host-write-string " handles at ") (host-write-hex (aref ,(ssym "*THR-WARG0*") i) 10))
                            ((= w ,(ksym "WAIT-REQUEST"))
                             (host-write-string " ") (host-write-hex (aref ,(ssym "*THR-WOBJ*") i) 16))
                            ((= w ,(ksym "WAIT-SETTLE"))
                             (host-write-string " ") (host-write-udec (aref ,(ssym "*THR-WOBJ*") i)))
                            ((and (/= w ,(ksym "WAIT-SLEEP")) (/= w ,(ksym "WAIT-PAUSE")))
                             (host-write-string " ") (host-write-hex (aref ,(ssym "*THR-WOBJ*") i) 10)))
                      (if (= d ,(ssym "NO-DEADLINE"))
                          (host-write-string ", no deadline")
                          (progn (host-write-string ", until ") (host-write-udec d) (host-write-string " us"))))
                    (when (,(ssym "SCHED-HOST-MODE-P"))
                      (host-write-string (if (= (aref ,(ssym "*THR-HOST*") i) 1) ", on a host thread" ", no host thread")))
                    (let ((pc (a64-pc cpu))
                          (lr (aref (a64-x cpu) 30))
                          (sp (aref (a64-x cpu) 31)))
                      (declare (type u64 pc lr sp))
                      (host-write-string ", prio ") (host-write-dec (aref ,(ssym "*THR-PRIO*") i))
                      (host-write-string ", core ") (host-write-dec (aref ,(ssym "*THR-CORE*") i))
                      (host-write-string ", pc ") (host-write-hex pc 10) (say-module-at pc)
                      (host-write-string ", lr ") (host-write-hex lr 10) (say-module-at lr)
                      (say 0 ", sp " (hex sp 10)))))))
            nil)

          (defun machine-stall-dump ()
            (if (,(ssym "SCHED-HOST-MODE-P"))
                (progn
                  (say 0 "  (host threads: said in the run's next turn, with the units at work)")
                  (setq ,(ssym "*SCHED-DUMP*") 1)
                  nil)
                (progn (ounce-stall-body) t)))

          (defun ,(ssym "OS-STALL-DUMP") ()
            (ounce-stall-body)
            (say 0 "run: watchdog: the run goes on")
            nil)

          (defun ounce-stall-pending ()
            (unless (= ,(ssym "*SCHED-DUMP*") 0)
              (setq ,(ssym "*SCHED-DUMP*") 0)
              (say 0 "run: watchdog: the run ended before its next turn; its threads as it ended:")
              (when (,(ssym "SCHED-HOST-MODE-P")) (,(ssym "HOST-SCHED-LOCK")))
              (ounce-stall-body)
              (when (,(ssym "SCHED-HOST-MODE-P")) (,(ssym "HOST-SCHED-UNLOCK"))))
            nil)))
      (t `(progn
            (defun machine-stall-dump ()
              (let* ((cpu *ounce-cpu*)
                     (pc (a64-pc cpu))
                     (lr (aref (a64-x cpu) 30))
                     (sp (aref (a64-x cpu) 31)))
                (declare (type u64 pc lr sp))
                (host-write-string "ounce: main thread, pc ") (host-write-hex pc 10) (say-module-at pc)
                (host-write-string ", lr ") (host-write-hex lr 10) (say-module-at lr)
                (say 0 ", sp " (hex sp 10))
                t))
            (defun ounce-stall-pending () nil))))))

(ounce-define-stall)

(defun machine-summary (real-us)
  (declare (type u64 real-us) (ignorable real-us))
  (ounce-stall-pending)
  (nvn-lookups-say)                                     ; at --log 4, when no frame was shown
  (build-case (:services (horizon-summary)))
  (ounce-say-hook-verify)
  (say 0 "run: instructions " (udec *ounce-insns*) ", frames " (udec (ounce-frames)))
  (rec-say-summary))

(define-machine-entry)
