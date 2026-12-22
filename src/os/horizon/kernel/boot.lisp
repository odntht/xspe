;;;; boot.lisp - the program's launch on the kernel, and its run, for a machine's binary.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's binary calls these in a build that has the kernel (the
;;;; services switch; src/sys/nx/main.lisp), after Horizon's loader placed the
;;;; program. Loaded after every area of the kernel: it uses IPC's and fs's.
;;;; The nn hooks (src/os/horizon/nn, the hle switch's area) load after it
;;;; and define HOOK-INSTALL again; without them it does nothing.
;;;;
;;;;   (horizon-boot entry dir len stack) the kernel, IPC and the services
;;;;       reset as on a console fresh from the factory; the file system's
;;;;       launch (fs-launch: the temporary storage emptied, the RomFS of the
;;;;       game folder, the LEN bytes at flat DIR, LEN 0 for none); in an hle
;;;;       build, the nn hooks put in the program's modules (hook-install); the main
;;;;       thread ready at ENTRY, its stack pointer at STACK, with the
;;;;       NPDM's priority and core -> 0, or 1 (said)
;;;;   (horizon-run until max) the services' timed work (services-tick: hid's
;;;;       samples), then the threads for at most MAX instructions and to
;;;;       virtual time UNTIL -> 0 on, 1 the process exited, 2 a stop
;;;;       (said); the instructions run in *HORIZON-RAN*
;;;;   (horizon-clock) the virtual clock, microseconds
;;;;   (horizon-summary) the kernel's lines in the run's summary (the
;;;;       machine's MACHINE-SUMMARY), however the run ended: the exit, a
;;;;       stop, or the kit's limit, a closed window or a signal while the
;;;;       threads ran on: the services the program asked for that the kit
;;;;       does not serve (NOT-SERVED-SAY), and the heap the program set
;;;;       (VM-SAY-HEAP)
;;;;   (horizon-threads deterministic) the run's guest threads on the
;;;;       deterministic scheduler (DETERMINISTIC 1: the run's
;;;;       --deterministic, or a build without host threads), where the
;;;;       priorities and the core masks choose who runs, as on the console;
;;;;       else on host threads (src/core/sched/README.md). Before the boot.
;;;;
;;;; A stop is said as the other machines say theirs (a line, then the run
;;;; ends as a fault: the kit's status 3). A deadlock (every thread waits,
;;;; and no deadline or work of the system is left: src/core/sched/run.lisp) also
;;;; names each thread that waits, its wait kind and the word or address it
;;;; waits on (horizon-say-waits): a request parked with no deadline, in an
;;;; mle build, is the case that the console has too, which waits for ever.

(in-package :os.horizon.kernel)

(declaim (type (unsigned-byte 64) *horizon-ran*))
(defparameter *horizon-ran* 0)

(defconstant +hbl-config-base+ #x05FF0000)

(defun hbl-put-entry (addr key flags val0 val1)
  (declare (type (unsigned-byte 64) addr val0 val1)
           (type (unsigned-byte 32) key flags))
  (ww32 addr key)
  (ww32 (+ addr 4) flags)
  (ww64 (+ addr 8) val0)
  (ww64 (+ addr 16) val1)
  nil)

(defmacro hbl-put-string (addr s)
  `(progn
     ,@(loop for c across s for i from 0 collect `(ww8 (+ ,addr ,i) ,(char-code c)))
     (ww8 (+ ,addr ,(length s)) 0)
     nil))

;; UNVERIFIED: SwitchBrew Homebrew ABI LoaderConfig for standalone NRO boot
(defun hbl-config-setup (main-handle)
  (declare (type (unsigned-byte 64) main-handle))
  (vm-change +hbl-config-base+ #x1000 7 ms-normal perm-rw ma-all 0)
  (host-wmem-zero +hbl-config-base+ #x1000)
  (hbl-put-string (+ +hbl-config-base+ #x200) "sdmc:/")
  (if (and (> *nro-sd-path-len* 0) (<= *nro-sd-path-len* 500))
      (progn
        (dotimes (i *nro-sd-path-len*)
          (declare (type (unsigned-byte 32) i))
          (ww8 (+ +hbl-config-base+ #x206 i) (aref *nro-sd-path* i)))
        (ww8 (+ +hbl-config-base+ #x206 *nro-sd-path-len*) 0))
      (hbl-put-string (+ +hbl-config-base+ #x206) "switch/app.nro"))
  (hbl-put-entry (+ +hbl-config-base+ #x00) 1 0 main-handle 0)
  (hbl-put-entry (+ +hbl-config-base+ #x18) 5 0 0 (+ +hbl-config-base+ #x200))
  (hbl-put-entry (+ +hbl-config-base+ #x30) 6 0 #xFFFFFFFFFFFFFFFF #xFFFFFFFFFFFFFFFF)
  (hbl-put-entry (+ +hbl-config-base+ #x48) 7 0 0 0)
  (hbl-put-entry (+ +hbl-config-base+ #x60) 0 0 0 0)
  (setf (aref *k-arg* 0) +hbl-config-base+
        *k-hbl* 1)
  nil)

(defun horizon-boot (entry dir len stack)
  (declare (type (unsigned-byte 64) entry stack) (type (unsigned-byte 32) dir len))
  (kernel-reset)
  (vm-boot stack)
  (os.horizon.ipc:ipc-reset)
  (os.horizon.fs:fs-launch dir len)
  (hook-install)
  (when (= *horizon-trace* 1) (import-trace 0))
  (let ((h (kernel-boot entry 0 stack *npdm-prio* *npdm-core*)))
    (if (= h 0)
        (progn (say 0 "nx: the kernel could not make the main thread") 1)
        (progn
          (when (and (> *mod-count* 0) (= (aref *mod-kind* 0) +mod-nro+))
            (hbl-config-setup h))
          0))))

(defun horizon-write-wait (w)
  "the name of the wait kind W"
  (declare (type (unsigned-byte 8) w))
  (host-write-string (cond ((= w wait-sleep) "SleepThread") ((= w wait-lock) "a mutex")
                           ((= w wait-cv) "a condition variable") ((= w wait-addr) "WaitForAddress")
                           ((= w wait-sync) "WaitSynchronization") ((= w wait-request) "a parked IPC request")
                           ((= w wait-pause) "its pause (SetThreadActivity)")
                           ((= w wait-settle) "the pause of the thread in slot")
                           ((= w wait-ipc) "a local IPC reply")
                           ((= w wait-reply) "ReplyAndReceive")
                           (t "?"))))

(defun horizon-say-waits ()
  "each thread that waits, on a line: its slot and handle, its wait kind, the word or address it waits on (the
   handles of WaitSynchronization; a parked request's word of its service, which nvdrv makes of its tag, the
   syncpoint's id and the value), its deadline and its pc"
  (dotimes (i thread-max)
    (when (= (aref *thr-state* i) thread-waiting)
      (let ((w (aref *thr-wait* i)) (d (aref *thr-deadline* i)))
        (declare (type (unsigned-byte 8) w) (type (unsigned-byte 64) d))
        (host-write-string "nx:   thread ") (host-write-udec i)
        (host-write-string " (handle ") (host-write-hex (aref *k-handle* i) 8)
        (host-write-string ") waits on ") (horizon-write-wait w)
        (cond ((= w wait-sync)
               (host-write-string ", ") (host-write-udec (aref *thr-warg1* i))
               (host-write-string " handles at ") (host-write-hex (aref *thr-warg0* i) 10))
              ((= w wait-request)
               (host-write-string ", the word ") (host-write-hex (aref *thr-wobj* i) 16))
              ((= w wait-settle)
               (host-write-string " ") (host-write-udec (aref *thr-wobj* i)))
              ((and (/= w wait-sleep) (/= w wait-pause))
               (host-write-string ", the address ") (host-write-hex (aref *thr-wobj* i) 10)))
        (if (= d no-deadline)
            (host-write-string ", no deadline")
            (progn (host-write-string ", until ") (host-write-udec d) (host-write-string " us")))
        (say 0 ", pc " (hex (k-pc i) 10)))))
  nil)

;; the trace of an exception (*HORIZON-TRACE*, --log 4): the thread, x30 with its module and offset (a jump
;; to 0 through BLR leaves the caller there), sp and x0 to x29, 4 to a line, then the pc and the lr (x30 less
;; 4) in their symbol function (say-symbol-at) and the 9 words around the pc (say-words-around). At address
;; 0, each import whose slot holds 0 (import-trace, relocate.lisp)
(defun fault-trace (cpu)
  (declare (type a64 cpu))
  (host-write-string "nx: [trace] thread ")
  (host-write-udec (aref *k-id* (sched-stop-thread)))
  (host-write-string ", exception at ")
  (host-write-hex (a64-pc cpu) 10)
  (host-write-string ", lr ")
  (host-write-hex (aref (a64-x cpu) 30) 10)
  (say-module-at (aref (a64-x cpu) 30))
  (say 0 ", sp " (hex (aref (a64-x cpu) 31) 10))
  (dotimes (row 8)
    (host-write-string "nx: [trace]  ")
    (dotimes (k 4)
      (let ((i (+ (* row 4) k)))
        (when (< i 30)
          (host-write-string (if (< i 10) " x0" " x"))
          (host-write-udec i)
          (host-write-string " ")
          (host-write-hex (aref (a64-x cpu) i) 16))))
    (host-newline))
  (host-write-string "nx: [trace]   pc in ")
  (say-symbol-at (a64-pc cpu))
  (host-newline)
  (host-write-string "nx: [trace]   lr in ")
  (say-symbol-at (wrap 64 (- (aref (a64-x cpu) 30) 4)))
  (host-newline)
  (say-words-around (a64-pc cpu))
  (when (= (a64-pc cpu) 0) (import-trace 1))
  nil)

(defun horizon-say-stop (stop)
  "the run stopped for STOP, which is not a limit or the exit"
  (declare (type (unsigned-byte 32) stop))
  ;; the thread whose own stop it was: on host threads another one may have run since
  (let* ((slot (sched-stop-thread))
         (cpu (aref *k-cpu* slot))
         (pc (k-pc slot)))
    (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) pc))
    (cond ((or (= stop sched-stop-syscall-todo) (= stop sched-stop-syscall-unknown))
           ;; os-call moved the pc past the SVC; *k-svc-pc* holds the SVC address
           (let* ((spc (aref *k-svc-pc* slot))
                  (n (if (proc32-p) (k-arm-svc-num-at slot) (ldb (byte 16 5) (wr32 spc)))))
             (declare (type (unsigned-byte 64) spc) (type (unsigned-byte 32) n))
             (host-write-string "nx: svc #")
             (host-write-hex n 2)
             (host-write-string " ")
             (svc-say-name n)
             (if (= stop sched-stop-syscall-todo)
                 (say 0 " at " (hex spc 10) ": the kernel has no body for it")
                 (say 0 " at " (hex spc 10) ": no SVC has the number"))))
          ((= stop sched-stop-exception)
           (let ((e (k-exc slot)))
             (declare (type (unsigned-byte 8) e))
             (if (and (not (proc32-p)) (= e +exc-refused+))
                 (say 0 "nx: refused (not described yet) at " (hex pc 10))
                 (say 0 "nx: exception " (udec e) " at " (hex pc 10))))
           (when (= *horizon-trace* 1)
             (if (proc32-p) (k-arm-fault-trace slot) (fault-trace cpu))))
          ((= stop sched-stop-deadlock)
           (say 0 "nx: deadlock: every thread waits:")
           (horizon-say-waits))
          (t (say 0 "nx: the run stopped (" (udec stop) ")")))
    nil))

(defun horizon-threads (deterministic)
  (declare (type (unsigned-byte 64) deterministic))
  (sched-host-set (if (and (/= deterministic 1) (build-has :threads-host)) 1 0))
  nil)

(defun horizon-run (until max)
  (declare (type (unsigned-byte 64) until max))
  (setq *sched-until* until)
  ;; the services' timed work changes the kernel's and the services' state (the GPU's queue and the presenter,
  ;; the threads an event wakes): on host threads it takes the machine lock, as a call does (src/core/sched/host.lisp)
  (when (sched-host-mode-p) (sched-lock-enter +sched-lc-tick+))
  (os.horizon.ipc:services-tick (clock-now))
  (when (sched-host-mode-p) (sched-lock-leave))
  (setq *horizon-ran* (kernel-run max))
  (let ((stop *sched-stop*))
    (cond ((= stop sched-stop-max-steps) 0)
          ((= stop sched-stop-exit) (say 1 "nx: the process exited") 1)
          (t (horizon-say-stop stop) 2))))

(defun horizon-summary ()
  "the kernel's lines in the summary of a run, whatever ended it: the services the kit does not serve, the heap
   the program set"
  (os.horizon.ipc:not-served-say)
  (vm-say-heap))

(defun horizon-clock () (clock-now))
