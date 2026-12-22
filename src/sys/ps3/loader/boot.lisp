;;;; boot.lisp - from a host path to a PPU ready to run its first instruction.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (ldr-boot cpu path len) boots the host file named by the LEN guest
;;;; bytes at PATH: a disc image (*.iso: PARAM.SFO is shown and
;;;; PS3_GAME/USRDIR/EBOOT.BIN booted) or an executable (SELF or plain ELF).
;;;; It resets the HLE, installs its thunks, loads the executable and
;;;; prepares CPU as LV2 starts a process's main thread (the PS3 ABI, as
;;;; RPCS3 runs a game without liblv2.sprx):
;;;;   the stack            the primary stack size of sys_process_param, from
;;;;                        the HLE's stack arena; argv and envp at its top
;;;;                        (pointer arrays, then the strings), r1 0x70
;;;;                        below them
;;;;   r13                  the TLS of the main thread: sys_initialize_tls
;;;;                        has run with the PT_TLS segment
;;;;   r3..r10              argc, argv, envp, envc, the thread id and the
;;;;                        TLS image address, file size and memory size
;;;;   r11, r12             the entry OPD address, the malloc page size
;;;;   pc, r2               the entry OPD's code address and TOC
;;;;   lr                   the thunk of sys_process_exit: a return from
;;;;                        the entry function ends the process
;;;; In an mle build the process starts as on the console, in the firmware's
;;;; liblv2.sprx (src/sys/ps3/lv2/prx.lisp, "The firmware's libraries"):
;;;; liblv2 is loaded from /dev_flash/sys/external and its exports linked into
;;;; the executable's imports; pc and r2 are its start OPD's, r11 the
;;;; executable's entry OPD, which liblv2 calls once it has set the process
;;;; up (its TLS, r13, included: no sys_initialize_tls here). The registers
;;;; are otherwise the same ([RPCS3] ppu_load_exec, facts only).
;;;; -> 0, or a negative LDR-E- code. Then (ppu-run cpu stop max) runs it,
;;;; or (ldr-run cpu max), which runs every thread through the HLE
;;;; scheduler and also stops at the first HLE function or syscall that is
;;;; not implemented.

(in-package :sys.ps3.loader)

(declaim (type u32 *ldr-image* *ldr-image-size* *ldr-argv0* *ldr-argv0-len*)
         (type (unsigned-byte 8) *ldr-source*))
(defparameter *ldr-image* 0)         ; the executable as read (SELF or ELF)
(defparameter *ldr-image-size* 0)
(defparameter *ldr-argv0* 0)         ; the guest path the process sees as argv[0]
(defparameter *ldr-argv0-len* 0)
(defparameter *ldr-source* 0)        ; 0 a file, 1 a disc image

(defconstant ldr-max-image #x10000000)

(defmacro set-argv0 (path)
  `(let ((s (stage-alloc 64)))
     (setq *ldr-argv0* s *ldr-argv0-len* (put-literal s ,path))))

(defun ldr-read-iso (h)
  "the EBOOT.BIN of the disc image open as H into staging -> 0 or an error"
  (declare (type s32 h))
  (let ((r (iso-open h)))
    (when (< r 0) (return-from ldr-read-iso r)))
  (when (= (iso-lookup-literal "PS3_GAME/PARAM.SFO") 0)
    (let* ((size *iso-file-size*) (psf (stage-alloc (+ size iso-sector))))
      (when (and (/= psf 0) (= (iso-read *iso-file-lba* size psf) 0) (= (psf-check psf size) 0))
        (psf-say psf "TITLE_ID")
        (psf-say psf "TITLE")
        (psf-say psf "CATEGORY")
        (psf-say psf "APP_VER")
        (psf-say psf "PS3_SYSTEM_VER")
        (hle-set-game-sfo psf size))))           ; for cellGame and cellSaveData
  (when (/= (iso-lookup-literal "PS3_GAME/USRDIR/EBOOT.BIN") 0)
    (say 1 "boot: no PS3_GAME/USRDIR/EBOOT.BIN on the disc")
    (return-from ldr-read-iso ldr-e-notfound))
  (let* ((size *iso-file-size*) (ea (stage-alloc (+ size iso-sector))))
    (when (or (= ea 0) (> size ldr-max-image)) (return-from ldr-read-iso ldr-e-space))
    (say 1 "boot: EBOOT.BIN at sector " (udec *iso-file-lba*) ", " (udec size) " bytes")
    (let ((r (iso-read *iso-file-lba* size ea)))
      (when (< r 0) (return-from ldr-read-iso r)))
    (setq *ldr-image* ea *ldr-image-size* size *ldr-source* 1)
    (set-argv0 "/dev_bdvd/PS3_GAME/USRDIR/EBOOT.BIN")
    0))

;; A game installed on the HDD is /dev_hdd0/game/<dir>/USRDIR/EBOOT.BIN of
;; the console's file system: a host path that ends that way is such a
;; game's executable, <dir> its directory (31 bytes at most, LV2's
;; CELL_GAME_DIRNAME_SIZE less the NUL). The process then sees that path as
;; argv[0], and cellGame is told the directory (hle-set-game-dir).
(declaim (type u32 *ldr-game-dir* *ldr-game-dir-len*))
(defparameter *ldr-game-dir* 0)      ; the guest address of <dir> in the boot path
(defparameter *ldr-game-dir-len* 0)  ; 0: not a game installed on the HDD

(defun ldr-find-game-dir (path len)
  "does the host PATH (LEN bytes) name the executable of a game installed on the HDD? -> T with
   *LDR-GAME-DIR* and its length set, else NIL with the length 0"
  (declare (type u32 path len))
  (setq *ldr-game-dir* 0 *ldr-game-dir-len* 0)
  (when (path-has-suffix path len "/USRDIR/EBOOT.BIN")
    (let* ((end (- len 17)) (start end))
      (declare (type u32 end start))
      (loop while (and (> start 0) (/= (mem-read 8 (+ path start -1)) 47)) do
        (setq start (- start 1)))
      (when (and (> start 0) (> end start) (< (- end start) 32)
                 (path-has-suffix path (- start 1) "/dev_hdd0/game"))
        (setq *ldr-game-dir* (+ path start) *ldr-game-dir-len* (- end start))
        t))))

(defun ldr-read-pkg (h)
  "unpack a PS3 .pkg (PS3HEN debug or retail) open as H into FS_ROOT and stage its EBOOT.BIN -> 0 or < 0"
  (declare (type s32 h))
  (let ((r (pkg-load-for-boot h ldr-max-image)))
    (when (< r 0) (return-from ldr-read-pkg r)))
  (setq *ldr-image* *pkg-eboot-ea* *ldr-image-size* *pkg-eboot-size* *ldr-source* 0)
  (let* ((tid-ea (stage-alloc 64))
         (s (stage-alloc 96))
         (n (put-literal s "/dev_hdd0/game/")))
    (declare (type u32 tid-ea s n))
    (dotimes (k *pkg-title-len*)
      (mem-write 8 (+ tid-ea k) (aref *pkg-title-id* k)))
    (guest-move (+ s n) tid-ea *pkg-title-len*)
    (setq *ldr-argv0* s
          *ldr-argv0-len* (+ n *pkg-title-len*
                             (put-literal (+ s n *pkg-title-len*) "/USRDIR/EBOOT.BIN")))
    (hle-set-game-dir tid-ea *pkg-title-len*)
    (say 1 "boot: PKG unpacked (" (udec *pkg-files-extracted*) " files) to /dev_hdd0/game/"
         (text tid-ea *pkg-title-len*)))
  0)

(defun ldr-load-file (path len)
  "read the executable named by the host PATH (LEN guest bytes) into
   staging -> 0 (*LDR-IMAGE*, *LDR-IMAGE-SIZE*) or an error"
  (declare (type u32 path len))
  (let ((h (host-file-open path len)))
    (when (< h 0)
      (say 1 "boot: cannot open " (text path len))
      (return-from ldr-load-file ldr-e-io))
    (cond
      ((path-has-suffix path len ".iso")
       (ldr-read-iso h))                         ; the image stays open for later reads
      ((or (pkg-probe-handle h) (path-has-suffix path len ".pkg"))
       (ldr-read-pkg h))
      (t
       (let* ((size (host-file-size h))
              (ea (if (and (> size 0) (<= size ldr-max-image)) (stage-alloc size) 0)))
         (when (= ea 0)
           (host-file-close h)
           (return-from ldr-load-file ldr-e-space))
         (let ((n (host-file-read h 0 ea size)))
           (host-file-close h)
           (when (/= n size) (return-from ldr-load-file ldr-e-io)))
         (setq *ldr-image* ea *ldr-image-size* size *ldr-source* 0)
         (if (ldr-find-game-dir path len)
             (let* ((s (stage-alloc 96)) (n (put-literal s "/dev_hdd0/game/")))
               (guest-move (+ s n) *ldr-game-dir* *ldr-game-dir-len*)
               (setq *ldr-argv0* s
                     *ldr-argv0-len* (+ n *ldr-game-dir-len*
                                        (put-literal (+ s n *ldr-game-dir-len*) "/USRDIR/EBOOT.BIN")))
               (hle-set-game-dir *ldr-game-dir* *ldr-game-dir-len*)
               (say 1 "boot: a game installed on the HDD, /dev_hdd0/game/"
                    (text *ldr-game-dir* *ldr-game-dir-len*)))
             (set-argv0 "/app_home/EBOOT.BIN"))
         0)))))

(declaim (type u32 *ldr-lv2-start*))
(defparameter *ldr-lv2-start* 0)     ; mle: liblv2.sprx's start OPD, where the process enters; 0 in hle

(defun ldr-self-managed-p ()
  "T when the executable is a root system process with no PT_PRX_PARAM imports (e.g. VSH), which
   statically links liblv2/sysPrxForUser and initializes its own TLS and module tables"
  (and (logtest *process-ctrl-flags* #xC0000000) (= *prx-main-imports* *prx-main-imports-end*)))

(defun ldr-setup-main-thread (cpu)
  "the main thread's stack, TLS and registers -> 0 or an error"
  (declare (type ppu cpu))
  (let* ((size *proc-stack-size*)
         (stack (arena-alloc *stack-arena* size 4096))
         (entry (if (= *ldr-lv2-start* 0) *elf-entry* *ldr-lv2-start*)))
    (when (= stack 0) (return-from ldr-setup-main-thread ldr-e-space))
    (guest-zero stack size)
    (dotimes (i 32) (setf (aref (ppu-gpr cpu) i) 0))
    (setf (ppu-exc cpu) 0)
    (let* ((tid (hle-init-main-thread entry stack size *proc-prio*))
           (top (+ stack size))
           ;; argv[0], NULL, envp NULL: 8 * align(1 + 0 + 2, 2) pointer bytes
           (ptrs 32)
           (strings (* 16 (ceiling (+ *ldr-argv0-len* 1) 16)))
           (args (- top ptrs strings))
           (argv args) (envp (+ args 16)) (data (+ args ptrs)))
      (guest-move data *ldr-argv0* *ldr-argv0-len*)
      (mem-write 64 argv data)
      (dotimes (i 3) (mem-write 64 (+ argv 8 (* 8 i)) 0))
      (setf (ppu-lr cpu) (hle-thunk-address (hle-index "sysPrxForUser" "sys_process_exit")))
      (setf (aref (ppu-gpr cpu) 1) (- args #x70))
      ;; sys_initialize_tls through its thunk's dispatch (CALL-HLE interns the
      ;; body's name in the caller's package, so it only works inside SYS.PS3.LV2);
      ;; liblv2 and self-managed root executables (VSH) set TLS up themselves
      (when (and (= *ldr-lv2-start* 0) (not (ldr-self-managed-p)))
        (setf (aref (ppu-gpr cpu) 3) tid
              (aref (ppu-gpr cpu) 4) *elf-tls-addr*
              (aref (ppu-gpr cpu) 5) *elf-tls-filesz*
              (aref (ppu-gpr cpu) 6) *elf-tls-memsz*)
        (hle-call-index cpu (hle-index "sysPrxForUser" "sys_initialize_tls")))
      (setf (aref (ppu-gpr cpu) 3) 1
            (aref (ppu-gpr cpu) 4) argv
            (aref (ppu-gpr cpu) 5) envp
            (aref (ppu-gpr cpu) 6) 0
            (aref (ppu-gpr cpu) 7) tid
            (aref (ppu-gpr cpu) 8) *elf-tls-addr*
            (aref (ppu-gpr cpu) 9) *elf-tls-filesz*
            (aref (ppu-gpr cpu) 10) *elf-tls-memsz*
            (aref (ppu-gpr cpu) 11) *elf-entry*
            (aref (ppu-gpr cpu) 12) *proc-malloc-pagesize*
            (aref (ppu-gpr cpu) 2) (mem-read 32 (+ entry 4))
            (ppu-pc cpu) (mem-read 32 entry)
            (ppu-npc cpu) (mem-read 32 entry))
      (say 1 "boot: main thread " (hex tid 8) " stack " (hex stack 8) "+" (hex size 6)
           " r13 " (hex (aref (ppu-gpr cpu) 13) 8) " pc " (hex (ppu-pc cpu) 8))
      0)))

(defun ldr-boot (cpu path len)
  "boot the host file named by the LEN guest bytes at PATH on CPU -> 0 or an error"
  (declare (type ppu cpu) (type u32 path len))
  (stage-reset)
  (hle-reset)
  (hle-install-thunks)
  (when (>= *iso-handle* 0)                 ; the disc image of the last boot
    (host-file-close *iso-handle*)
    (setq *iso-handle* -1))
  ;; the path is in guest memory the staging area may reuse: copy it first
  (let ((p (stage-alloc len)))
    (guest-move p path len)
    (let ((r (ldr-load-file p len)))
      (when (< r 0) (return-from ldr-boot r))))
  (let ((elf *ldr-image*) (size *ldr-image-size*))
    (when (= (mem-read 32 elf) sce-magic)
      (let ((n (self-to-elf elf size)))
        (when (< n 0)
          (say 1 "boot: the SELF did not decrypt (" (dec n) ")")
          (return-from ldr-boot n))
        (say 1 "self: plain ELF of " (udec n) " bytes")
        ;; the process's program authority ID (sys_ss_access_control_engine) and control flags;
        ;; root system processes (VSH) receive 240 MiB of user memory so they can partition containers
        (setq *process-authid*
              (guest-ref self-prog-id auth-id (+ elf (wrap 32 (guest-ref self-ext-header prog-id (+ elf #x20)))))
              *process-ctrl-flags* (self-ctrl-flags))
        (when (logtest *process-ctrl-flags* #xC0000000)
          (user-arena-set-size #x0F000000))
        (setq elf *self-elf* size n)))
    (let ((r (ldr-load-elf elf size)))
      (when (< r 0) (return-from ldr-boot r))))
  (setq *ldr-lv2-start* 0)
  (when (and (prx-mle-p) (not (ldr-self-managed-p)))
    (setq *ldr-lv2-start* (prx-boot-liblv2 cpu))
    (when (= *ldr-lv2-start* 0) (return-from ldr-boot ldr-e-notfound)))
  (ldr-setup-main-thread cpu))

(defmacro ldr-boot-literal (cpu path)
  "boot the host file PATH, a string literal"
  `(let ((p (stage-alloc ,(length path))))
     (ldr-boot ,cpu p (put-literal p ,path))))

(defun ldr-boot-arg (cpu i)
  "boot the host file named by command-line argument I"
  (declare (type ppu cpu) (type u32 i))
  (stage-reset)
  (let* ((p (stage-alloc 4096)) (n (host-arg i p 4096)))
    (if (<= n 0) ldr-e-io (ldr-boot cpu p n))))

;;; ---- a run that stops at what is missing -----------------------------------------------------

(defconstant run-max-steps 0)
(defconstant run-exception 1)
(defconstant run-hle-todo 2)        ; an HLE function without a body
(defconstant run-hle-unknown 3)     ; an import the HLE does not know
(defconstant run-syscall-todo 4)
(defconstant run-syscall-unknown 5)
(defconstant run-exit 6)            ; the process or thread exited

(declaim (type (unsigned-byte 8) *run-stop*) (type u64 *run-steps*) (type u32 *run-insn*))
(defparameter *run-stop* 0)
(defparameter *run-steps* 0)
(defparameter *run-insn* 0)          ; the last instruction word

(defconstant run-deadlock 7)        ; every thread waits for something nothing will do

(defun ldr-run (cpu max)
  "run the process (every PPU thread, through the HLE scheduler; the first
   run adopts CPU as the main thread) for at most MAX instructions; stop at
   an exception, an HLE function or syscall that is not implemented, the
   process's exit or a deadlock -> the number of instructions run, with the
   reason in *RUN-STOP* (the scheduler's stop codes are the same). CPU gets
   a copy of the registers of the thread whose own stop ended the run, else of the thread that ran last."
  (declare (type ppu cpu) (type u64 max))
  (let ((n (sched-run cpu max)))
    (setq *run-stop* *sched-stop* *run-steps* n *run-insn* (sched-stop-insn))
    (ppu-copy-state cpu (sched-stop-cpu))
    (let ((c cpu))
      (say-on 1 "run: " (udec *run-steps*) " instructions, stop " (dec *run-stop*) " at pc " (hex (ppu-pc c) 8) " ")
      (when (>= *fmt-verbose* 1) (hle-write-insn *run-insn*))
      (say 1 " lr " (hex (ppu-lr c) 8)))
    *run-steps*))
