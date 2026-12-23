;;;; cpu.lisp - the CPU: the A32/Thumb interpreter's state, the kit's thunks, calls into guest code, the start.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One AArch32 state (*CPU*, src/isa/a32) runs the guest, interpreted or
;;;; recompiled (CPU-STEPS, src/rec/a32x86.lisp):
;;;; the thread on the CPU (the HLE's scheduler, hle/thread.lisp, keeps the
;;;; others' registers). (cpu-run n) runs at most N instructions -> a stop
;;;; code: +CPU-GO+ (N done), +CPU-RETURNED+ (a guest call returned, below),
;;;; +CPU-STOP+ (the program exited, or a fault: said).
;;;;
;;;; Thunks. The range at +THUNK-BASE+ (params.lisp) holds no code: the run
;;;; loop sees the pc there before it fetches, and does what the thunk is. A
;;;; thunk is 16 bytes: the kit's own first (+KIT-THUNKS+ of them: a guest
;;;; call's return, the next module_start, the program's exit, a thread's
;;;; entry returning, and from +K-HLE-FIRST+ the HLE's own: the return of
;;;; guest code that it calls, hle-kit-thunk), then the HLE's functions (link.lisp binds an import to
;;;; its HLE function's thunk), then the unknown imports'. An import's stub
;;;; reaches a thunk with BX R12 from a call (BL or BLX), so LR holds the
;;;; return address with its Thumb bit: after the HLE function or the unknown
;;;; import (R0 0, logged), the thunk returns as BX LR would, unless the HLE
;;;; has set the pc itself (*CPU-PC-SET*: it switched threads, or blocked the
;;;; thread, which then makes the call again when woken).
;;;;
;;;; The start. The console's process starts the modules it loaded with the
;;;; program, each module_start in turn (the game's shipped libc, libfios2,
;;;; libult...), then the program's own, on the main thread [SCARLETNX
;;;; src/vita/runtime/process.c, vita_module_start_next]. Here the main thread
;;;; begins at the kit's start thunk, which calls each start with its return
;;;; address the same thunk, and the program's last with its return address
;;;; the exit thunk: the program's module_start is its C runtime's start, which
;;;; runs main and returns its status when it ends. A module's start runs as
;;;; guest code on the main thread like any function, and may block.

(in-package :sys.vita)

(defconstant +cpu-go+ 0)
(defconstant +cpu-returned+ 1)
(defconstant +cpu-stop+ 2)

;; the kit's thunks
(defconstant +k-return+ 0)           ; a guest call returned (guest-call)
(defconstant +k-start-next+ 1)       ; a module_start returned: the next
(defconstant +k-exit+ 2)             ; the program's start returned: it exits with R0
(defconstant +k-thread-return+ 3)    ; a thread's entry returned (the HLE's thread-returned)
(defconstant +k-hle-first+ 4)        ; from here to +kit-thunks+: the HLE's own (hle-kit-thunk)
(defun kit-thunk (k) (declare (type u32 k)) (+ +thunk-base+ (* 16 k)))
(defconstant +return-thunk+ +thunk-base+)

;; the main thread's stack: the top of user memory (the HLE's memory blocks stay below it)
(defconstant +main-stack-top+ +user-end+)
(defconstant +main-stack-max+ #x01000000)
(defconstant +main-stack-default+ #x40000)   ; 256 KiB, the kernel's default [SCARLETNX process.c, MAIN_STACK]

;;; ---- the HLE's hooks (hle/ defines them again in hle mode) -------------------------------------

(declaim (type u32 *hle-todo-calls* *hle-unknown-calls*) (type u8 *cpu-pc-set*))
(defparameter *hle-todo-calls* 0)
(defparameter *hle-unknown-calls* 0)
(defparameter *cpu-pc-set* 0)        ; 1 when an HLE call set the pc itself: the thunk's return is not done
(declaim (notinline hle-call hle-tick thread-returned hle-say-summary cpu-set-tpidruro cpu-main-thread hle-kit-thunk
                    cpu-code-changed vnet-reset ad-loaded))
(defun hle-call (cpu index)
  "the guest called HLE function INDEX's thunk"
  (declare (type arm cpu) (type u32 index) (ignorable cpu index))
  nil)
(defun hle-tick ()
  "called by the machine's run loop between runs of the CPU (the HLE's time slices)"
  nil)
(defun thread-returned ()
  "a thread's entry returned (R0 its status): the HLE ends the thread; without it, the run stops"
  (say 0 "vita: a thread returned, and there is no kernel")
  (setq *cpu-stopped* 1)
  nil)
(defun hle-say-summary ()
  "at a run's end: the HLE's threads and counts"
  nil)
(defun vnet-reset ()
  "at each boot, after the staging area's reset: the HLE's network state (hle/net.lisp)"
  nil)
(defun ad-loaded ()
  "a state was loaded: the HLE's audio decoders (hle/audiodec.lisp)"
  nil)
(defun cpu-code-changed ()
  "the HLE changed guest code between the CPU's runs (a module loaded and its imports bound, or unloaded): a
   build that keeps translated code drops it (main.lisp defines this again in a build with the recompiler)"
  nil)
(defun hle-kit-thunk (k)
  "the guest reached the kit's thunk K (+K-HLE-FIRST+ or above), which the HLE uses as a return address
   of guest code it calls (a callback, a module_start, a fiber's entry): the HLE goes on and sets the
   pc; without it, the run stops"
  (declare (type u32 k))
  (say 0 "vita: kit thunk " (udec k) " is the HLE's, and there is no HLE")
  (setq *cpu-stopped* 1)
  nil)
(defun cpu-main-thread (sp tls)
  "the main thread begins with its stack at SP and its TLS area at TLS: the HLE's thread table"
  (declare (type u32 sp tls) (ignorable sp tls))
  nil)
;; TPIDRURO, the user read-only thread ID register (CP15 c13, c0, 3) [ARMARM B4.1.150], which the Vita's
;; kernel points at the thread's TLS area: the state's field, which MRC p15 reads; the machine keeps its
;; own copy for the thread switch
(declaim (type u32 *tpidruro*))
(defparameter *tpidruro* 0)
(defun cpu-set-tpidruro (cpu v)
  (declare (type arm cpu) (type u32 v))
  (setq *tpidruro* v)
  (setf (arm-tpidruro cpu) v)
  nil)

;;; ---- the state ----------------------------------------------------------------------------------

(declaim (type arm *cpu*) (type u64 *cpu-insns* *exit-code*) (type u8 *cpu-stopped* *cpu-faulted*)
         (type u32 *cpu-nested* *start-next* *start-sp*))
(defparameter *cpu* (make-arm))
(defparameter *cpu-insns* 0)
(defparameter *cpu-stopped* 0)       ; 1 once the program exited or faulted
(defparameter *cpu-faulted* 0)       ; 1 once it faulted (an exception the machine does not take)
(defparameter *exit-code* 0)
(defparameter *cpu-nested* 0)        ; guest calls running (no thread switches in them)
(defparameter *start-next* 0)        ; the next module whose start the chain runs
(defparameter *start-sp* 0)          ; the main thread's stack pointer for each start

(defmacro gr (n) "register N of the CPU" `(aref (arm-r *cpu*) ,n))

(defun cpu-jump (addr)
  "the pc to ADDR, Thumb when its bit 0 is set (BX)"
  (declare (type u32 addr))
  (let ((c *cpu*))
    (setf (arm-pc c) (logand addr #xFFFFFFFE)
          (arm-cpsr c) (logior (logand (arm-cpsr c) (lognot #x20)) (if (logbitp 0 addr) #x20 0))))
  nil)

(declaim (type (simple-array u32 (16)) *cpu-trail*))
(defparameter *cpu-trail* (make-array 16 :element-type 'u32 :initial-element 0))  ; the last addresses run

(defun say-trail ()
  "the last 16 addresses run, oldest first"
  (host-write-string "cpu: trail")
  (dotimes (i 16)
    (host-write-string " ") (host-write-hex (aref *cpu-trail* (wrap 4 (+ *cpu-insns* i))) 8))
  (host-newline))

(defun say-regs ()
  (let ((c *cpu*))
    (host-write-string "cpu:")
    (dotimes (i 15) (host-write-string " r") (host-write-udec i) (host-write-string "=") (host-write-hex (gr i) 8))
    (host-write-string " cpsr=") (host-write-hex (arm-cpsr c) 8)
    (host-newline)))

(defun say-stop ()
  "the CPU raised an exception: what, where, the instruction"
  (let* ((c *cpu*) (pc (arm-pc c)) (thumb (logbitp 5 (arm-cpsr c))))
    (host-write-string "cpu: exception ")
    (host-write-string (case (arm-exc c) (1 "undefined instruction") (2 "unpredictable") (3 "svc") (4 "bkpt")
                         (5 "alignment") (t "?")))
    (host-write-string (if thumb " at (thumb) " " at (arm) "))
    (host-write-hex pc 8)
    (say 0 ": " (hex (if thumb (logior (ash (mem-read 16 pc :le) 16) (mem-read 16 (+ pc 2) :le)) (mem-read 32 pc :le)) 8)
         " after " (udec *cpu-insns*) " instructions")
    (say-regs)
    (say-trail)))

;;; ---- thunks ---------------------------------------------------------------------------------------

(defun thunk-return ()
  "return from a thunk as BX LR"
  (cpu-jump (gr 14)))

(defun module-say-start (m)
  (declare (type u32 m))
  (say 1 "vita: start " (text (aref *mod-name* m) (cstr-len (aref *mod-name* m) 27)) " at "
       (hex (aref *mod-start* m) 8)))

(defun start-next ()
  "the start chain's thunk: the module_start that returned (R0 its result), then the next one; the
   program's own last, returning to the exit thunk"
  (when (> *start-next* 1)
    (let ((m (- *start-next* 1)))
      (say 1 "vita: module_start of " (text (aref *mod-name* m) (cstr-len (aref *mod-name* m) 27))
           " returned " (hex (gr 0) 8))))
  ;; the shipped modules (1 ...) that have a start, then the program (0)
  (loop while (and (< *start-next* *mod-count*) (= (aref *mod-start* *start-next*) 0))
        do (setq *start-next* (+ *start-next* 1)))
  (let ((m (if (< *start-next* *mod-count*) *start-next* 0)))
    (setq *start-next* (+ *start-next* 1))
    (setf (aref *mod-started* m) 1)
    (module-say-start m)
    (setf (gr 0) 0 (gr 1) 0 (gr 13) *start-sp*
          (gr 14) (kit-thunk (if (= m 0) +k-exit+ +k-start-next+)))
    (cpu-jump (aref *mod-start* m)))
  nil)

(defun unknown-call (j)
  "the unknown import J was called: counted, logged at its first call (every call at --log 3); R0 0"
  (declare (type u32 j))
  (setq *hle-unknown-calls* (+ *hle-unknown-calls* 1))
  (setf (aref *unk-calls* j) (wrap 32 (+ (aref *unk-calls* j) 1)))
  (when (or (= (aref *unk-calls* j) 1) (>= *fmt-verbose* 3))
    (when (>= *fmt-verbose* 1)
      (host-write-string "vita: unknown ")
      (host-write-bytes (aref *unk-libname* j) (cstr-len (aref *unk-libname* j) 64))
      (host-write-string "::")
      (vnid-say-name (aref *unk-nid* j))
      (say 1 " from " (hex (gr 14) 8) " (" (hex (gr 0) 1) ", " (hex (gr 1) 1) ", " (hex (gr 2) 1) ", "
           (hex (gr 3) 1) ")")))
  (setf (gr 0) 0)
  nil)

(defun thunk-call (pc)
  "the guest reached the thunk at PC"
  (declare (type u32 pc))
  (let ((k (floor (- pc +thunk-base+) 16)))
    (cond ((< k +kit-thunks+)
           (case k
             (1 (start-next))                        ; +k-start-next+
             (2                                      ; +k-exit+
              (say 1 "vita: the program exited (" (hex (gr 0) 8) ")")
              (setq *cpu-stopped* 1 *exit-code* (gr 0)))
             (3 (thread-returned))                   ; +k-thread-return+
             (t (hle-kit-thunk k))))
          ((< k +unk-first+)
           (setq *cpu-pc-set* 0)
           (hle-call *cpu* (- k +kit-thunks+))
           (if (= *cpu-pc-set* 1)
               (setq *cpu-pc-set* 0)
               (unless (= *cpu-stopped* 1) (thunk-return))))
          (t (unknown-call (- k +unk-first+))
             (thunk-return))))
  nil)

;;; ---- running ----------------------------------------------------------------------------------

;; The ordinary instructions at the pc: at most MAX (> 0) of them -> how many
;; ran. The interpreter steps one; the recompiler (src/rec/a32x86.lisp,
;; loaded after this) redefines it to run a block of recompiled code. A
;; block never holds a thunk (an address the loop below dispatches first).
(declaim (notinline cpu-steps))
(defun cpu-steps (c max)
  (declare (type arm c) (type u64 max) (ignore max))
  (arm-step c)
  1)

(defun cpu-run (n)
  "run at most N instructions -> +CPU-GO+, +CPU-RETURNED+ or +CPU-STOP+"
  (declare (type u64 n))
  (let ((c *cpu*) (k 0) (r +cpu-go+))
    (declare (type u64 k) (type u32 r))
    (loop while (and (< k n) (= r +cpu-go+))
          do (let ((pc (arm-pc c)))
               (if (and (>= pc +thunk-base+) (< pc (+ +thunk-base+ +thunk-size+)))
                   (if (= pc +return-thunk+)
                       (setq r +cpu-returned+)
                       (progn
                         ;; a call of the system counts as an instruction of the guest's time
                         (setq *cpu-insns* (+ *cpu-insns* 1))
                         (thunk-call pc)
                         (when (= *cpu-stopped* 1) (setq r +cpu-stop+))))
                   (progn
                     (setf (aref *cpu-trail* (wrap 4 *cpu-insns*)) pc)
                     (let ((m (cpu-steps c (- n k))))
                       (setq k (+ k m) *cpu-insns* (+ *cpu-insns* m)))
                     (unless (= (arm-exc c) 0)
                       (say-stop)
                       (setq *cpu-stopped* 1 *cpu-faulted* 1 *exit-code* 1 r +cpu-stop+))))))
    r))

(defun guest-call (addr a0 a1 a2 a3)
  "call the guest function at ADDR (bit 0: Thumb) with A0..A3 in R0..R3 and run until it returns
   -> R0; the caller's registers but R0 are kept. No thread switches in it"
  (declare (type u32 addr a0 a1 a2 a3))
  (let* ((c *cpu*) (saved-pc (arm-pc c)) (saved-cpsr (arm-cpsr c)) (saved-sp (gr 13)) (saved-lr (gr 14))
         (r +cpu-go+))
    (declare (type u32 r))
    (setq *cpu-nested* (+ *cpu-nested* 1))
    (setf (gr 0) a0 (gr 1) a1 (gr 2) a2 (gr 3) a3
          (gr 13) (logand (- saved-sp 64) #xFFFFFFF8) (gr 14) +return-thunk+)
    (cpu-jump addr)
    (loop while (= r +cpu-go+) do (setq r (cpu-run 1000000)))
    (when (= r +cpu-returned+)
      (setf (arm-pc c) saved-pc (arm-cpsr c) saved-cpsr (gr 13) saved-sp (gr 14) saved-lr))
    (setq *cpu-nested* (- *cpu-nested* 1))
    (gr 0)))

;;; ---- the start ------------------------------------------------------------------------------------

(defun main-stack-size ()
  "the main thread's stack size: the program's process parameters' (sceProcessParam: \"PSP2\" at 4,
   a pointer to the size at #x18 when set), else the kernel's default"
  (let ((pp (aref *mod-procparam* 0)) (size +main-stack-default+))
    (declare (type u32 pp size))
    (when (and (/= pp 0) (= (mem-read 32 (+ pp 4) :le) #x32505350))
      (let ((p (mem-read 32 (+ pp #x18) :le)))
        (when (/= p 0) (setq size (mem-read 32 p :le)))))
    (min +main-stack-max+ (max #x4000 size))))

(defconstant +main-tls+ +kdata-base+)     ; the main thread's TLS area (the HLE's thread 0)

(defun vita-start ()
  "the main thread at the start chain's thunk, its stack at the top of user memory"
  (let ((c *cpu*))
    (dotimes (i 15) (setf (gr i) 0))
    (setf (arm-cpsr c) #x10 (arm-exc c) 0)
    (setq *cpu-insns* 0 *cpu-stopped* 0 *start-next* 1 *start-sp* (- +main-stack-top+ 16))
    (guest-zero +main-tls+ #x1000)
    (cpu-set-tpidruro c (+ +main-tls+ #x800))
    (cpu-main-thread *start-sp* +main-tls+)
    (say 1 "vita: main thread stack " (hex (main-stack-size) 1) " at " (hex (- +main-stack-top+ (main-stack-size)) 8))
    (setf (gr 13) *start-sp*)
    (cpu-jump (kit-thunk +k-start-next+))
    nil))
