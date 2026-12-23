;;;; hook.lisp - the hooks' forms, the trap at a hooked entry, the waits and the original code.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/hook.c, hook.h and version.c, and its
;;;; docs/platforms/nx/hooks.md ([SCARLETNX]).
;;;;
;;;; Each hooked function is declared once, with its body if it has one:
;;;; the function's symbol as the module's dynamic symbol table spells it,
;;;; its arguments and result, its handler, the versions it holds for and
;;;; the struct layouts it reads (README.md, "Declarations"):
;;;;
;;;;   (defhook HANDLER "SYMBOL" :family F :ret TYPE :args ((NAME TYPE) ...)
;;;;            [:key K :lo LO :hi HI] [:layouts ((STRUCT INDEX) ...)]
;;;;            [:effects E] [:pattern 1] [:a32 1] [:check NAME] [:via :patch|:import|:none] [:install :thunk]
;;;;     BODY...)
;;;;   (defhook-family NAME)
;;;;   (defhook-struct "nn::os::X" SYMBOL INDEX :key K :lo LO :hi HI :size N :fields ((NAME TYPE OFFSET) ...))
;;;;
;;;; :key is :any (the default, LO 0 and HI #xFFFFFFFF: every version),
;;;; :sdk, :nvn or :movie. A handler's body is given once, by one of its
;;;; forms; its other forms (other symbols, or other versions with other
;;;; layouts) have none. A form with no body declares a function whose own
;;;; code runs (stubs/, src/sys/nx/nvn/decls.lisp). The body describes
;;;; what the function does:
;;;;
;;;; Each argument is the :args of the form with the body, in its order, read from the
;;;; registers as AAPCS64 passes it ([AAPCS64]: an integer, a bool or an
;;;; address in the next of X0-X7): a uN zero-extended, an iN sign-extended,
;;;; a bool 0 or 1. The body's value is the result, in X0 (a 32-bit one
;;;; zero-extended); a :void function's value is dropped. Then the function
;;;; returns to X30. In the body, (field STRUCT NAME) is the offset of a
;;;; field of a struct the declaration uses, in the layout of the module's
;;;; version, and (struct-size STRUCT) its size: constants, as the table
;;;; gives one entry for each variant. A declaration with a float argument
;;;; or result, or a pattern ('*' in its symbol), has no entry here yet: the
;;;; A64 description has no FP registers, and a module's names are matched
;;;; whole.
;;;;
;;;; A hook that waits does so as the SDK function would, through the
;;;; kernel's wait (sched-block), with no SVC:
;;;;
;;;;   * (hook-block cpu KIND OBJ USEC): the thread waits; when it is woken
;;;;     it returns to X30, as from the function.
;;;;   * (hook-block-resume cpu KIND OBJ USEC): the thread waits; when it is
;;;;     woken it runs the body again with the same arguments,
;;;;     (hook-resumed) 1 and (hook-woke) the result that ended the wait.
;;;;
;;;; (hook-retry cpu) ends the call with no effect, and the thread calls the
;;;; function again after the others had a turn: for a lock word the SDK's
;;;; own code (a function that is not hooked) holds while it is preempted.
;;;;
;;;; (hook-original cpu) runs the function's own code instead, from its entry
;;;; with the registers as the call left them: a tail call to the original
;;;; first instruction, kept in the site's trampoline, then a jump back past
;;;; the trap.
;;;;
;;;; The hook area (+HOOK-BASE+, params.lisp) holds resume SVCs (+0, +4) and
;;;; a 48-byte trampoline slot for each site: the first instruction (relocated
;;;; when PC-relative via X17, or X16 when a literal load targets X17), followed
;;;; by a jump back past the trap (`ldr x17, lit; br x17`). X17 (IP1) and X16
;;;; (IP0) are the intra-procedure-call registers AAPCS64 reserves for veneers.
;;;; Unallocated encodings keep *HOOK-NO-ORIGINAL*.

(in-package :os.horizon.nn)

;;; ---- the forms, read at transpile time -----------------------------------------------------------------------
;;; The prototype's grammar, its types, the tables and the struct layouts are core's, which the other HLE
;;; platforms share (src/core/hook.lisp); the Switch's declarations are those of ABI :aapcs64. A hook is
;;; installed by :patch (a module's export: the trap at its entry) or :import (a lookup's stub: NVN's
;;; procedures); the default :any takes both, :none neither (dispatch.lisp).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *hook-nx-vias* '(:patch :import) "the ways the Switch installs a hook")
  (defparameter *hook-arg-regs*
    (mapcar (lambda (r) (abi-reg-number 'aapcs64 r)) (abi-args 'aapcs64 :int)))
  (defparameter *hook-arg-vregs*
    (mapcar (lambda (r) (parse-integer r :start 1)) (abi-args 'aapcs64 :float)))
  (defparameter *hook-res-reg*
    (abi-reg-number 'aapcs64 (first (abi-results 'aapcs64 :int))))
  (defparameter *hook-res-vreg*
    (parse-integer (first (abi-results 'aapcs64 :float)) :start 1))
  (defparameter *hook-sp-reg*
    (abi-reg-number 'aapcs64 (abi 'aapcs64 :sp)))
  (defparameter *hook-link-reg*
    (abi-reg-number 'aapcs64 (abi 'aapcs64 :link))))
(defmacro hook-arg-reg (i) (nth i *hook-arg-regs*))
(defmacro hook-arg-count () (length *hook-arg-regs*))
(defmacro hook-res-reg () *hook-res-reg*)
(defmacro hook-res-vreg () *hook-res-vreg*)
(defmacro hook-sp-reg () *hook-sp-reg*)
(defmacro hook-link-reg () *hook-link-reg*)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun hook-fnv (name)
    "FNV-1a 64 ([FNV]) of the bytes of NAME, as hook-name-hash computes them in guest memory"
    (let ((h #xCBF29CE484222325))
      (loop for c across name
            do (setq h (ldb (byte 64 0) (* (logxor h (char-code c)) #x100000001B3))))
      h)))

(defmacro defhook-family (name)
  (unless (member name *hook-families*) (setq *hook-families* (append *hook-families* (list name))))
  nil)

(defmacro defhook-struct (name sym index &rest plist)
  (declare (ignore name))
  (push (list sym index plist) *hook-structs*)
  nil)

(defmacro defhook (handler symbol &rest plist-and-body)
  "the function SYMBOL (as the module's dynamic symbol table spells it) and its hook: the keyword plist of its
   prototype, then the body of HANDLER, if this form gives it (the header)"
  (multiple-value-bind (plist body) (hook-split plist-and-body)
    (let* ((pkg (find-package "OS.HORIZON.NN")) (h (intern (symbol-name handler) pkg)))
      (hook-declare symbol
                    (list* :family (intern (symbol-name (getf plist :family)) pkg) :handler h
                          :ret (getf plist :ret) :args (getf plist :args)
                          :key (or (getf plist :key) :any) :lo (or (getf plist :lo) 0)
                          :hi (or (getf plist :hi) #xFFFFFFFF) :layouts (getf plist :layouts)
                          :effects (or (getf (hook-check-proto symbol plist) :effects) :any) :check (getf plist :check)
                          :pattern (or (getf plist :pattern) 0) :a32 (or (getf plist :a32) 0)
                          :weak (or (getf plist :weak) nil)
                          :abi :aapcs64
                          :via (hook-check-via symbol plist *hook-nx-vias* :any)
                          :install (hook-check-install symbol plist '(:thunk) :thunk)
                          (hook-clobbers-given plist)))
      (when body
        (when (find h *hook-bodies* :key #'first)
          (error "DEFHOOK: ~A has a body already" h))
        (push (list h (mapcar #'first (getf plist :args)) body) *hook-bodies*))))
  nil)

;;; ---- the state of the sites and of the threads in a hook --------------------------------------------------

(defconstant hook-site-max 2048)
(defconstant +hook-call-ret+ (+ +hook-trap+ hook-site-max 1))
(defconstant +hook-call-max+ 4)
(defconstant +hook-depth-max+ 8)

(declaim (type (unsigned-byte 32) *hook-sites* *hook-site* *hook-resumed* *hook-woke* *hook-pc-set*)
         (type (simple-array (unsigned-byte 64) (2048)) *hook-site-addr* *hook-site-tramp-pc*)
         (type (simple-array (unsigned-byte 32) (2048)) *hook-site-entry* *hook-site-tramp* *hook-site-orig-word*)
         (type (simple-array (unsigned-byte 8) (2048)) *hook-site-invalid*))
(defparameter *hook-sites* 0)       ; the functions hooked
(defparameter *hook-site-addr* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *hook-site-entry* (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-site-tramp* (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0)) ; 1: it has one
(defparameter *hook-site-orig-word* (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hook-site-invalid* (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0))
(weak-globals :frozen *hook-sites* *hook-site-entry* *hook-site-invalid*)
(defparameter *hook-site-tramp-pc* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *hook-site* 0)        ; the site the running body was entered at
(defparameter *hook-resumed* 0)     ; 1: the body runs again after its wait
(defparameter *hook-woke* 0)        ; then: the result that ended the wait
(defparameter *hook-pc-set* 0)      ; 1: the body chose where the thread goes on
(declaim (type (unsigned-byte 32) *hook-verify*) (type (unsigned-byte 64) *hook-call-vres*))
(defparameter *hook-verify* 0)      ; 1: calls are judged by the program's own code (verify.lisp); 2: that code runs now
(defparameter *hook-call-vres* 0)   ; the float result of the last function hook-call-guest called

;; Boot-frozen weak dispatch table for lock-free nn hooks (src/core/lock.lisp).
;; *HOOK-BOOT-SITES* and *HOOK-BOOT-WEAK-KIND* are populated once at the end of HOOK-INSTALL (before any
;; guest thread starts) and never mutated during execution. *HOOK-BOOT-DIRTY* is set under sched_lock in
;; HOOK-RESTORE if any boot site is invalidated and checked under sched_lock in HOOK-WEAK-ALLOW-P.
;; *HOOK-WEAK-CALLS* uses 16 u64s (128 bytes) per thread slot to avoid false sharing across cache lines.
(defconstant +hook-weak-none+ 0)
(defconstant +hook-weak-cs-init+ 1)
(defconstant +hook-weak-cs-enter+ 2)
(defconstant +hook-weak-cs-try-enter+ 3)
(defconstant +hook-weak-cs-leave+ 4)
(defconstant +hook-weak-cs-mine+ 5)
(defconstant +hook-weak-sdk-lock+ 6)
(defconstant +hook-weak-sdk-try-lock+ 7)
(defconstant +hook-weak-sdk-unlock+ 8)
(defconstant +hook-weak-steady-now+ 9)
(defconstant +hook-weak-core-number+ 10)
(defconstant +hook-weak-kind-count+ 10)
(defconstant +hook-weak-stride+ 16)

(declaim (type (unsigned-byte 32) *hook-boot-sites*)
         (type (unsigned-byte 8) *hook-boot-dirty*)
         (type (simple-array (unsigned-byte 8) (2048)) *hook-boot-weak-kind*)
         (type (simple-array (unsigned-byte 64) (4096)) *hook-weak-calls*))
(defparameter *hook-boot-sites* 0)
(defparameter *hook-boot-dirty* 0)
(defparameter *hook-boot-weak-kind* (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *hook-weak-calls* (make-array 4096 :element-type '(unsigned-byte 64) :initial-element 0))
(weak-globals :frozen *hook-boot-sites* *hook-boot-weak-kind*)
(weak-globals :own *hook-weak-calls*)

(defun hook-weak-allow-p ()
  "Under sched_lock: T when boot-frozen nn hook sites are still clean (no boot site invalidated by hook-restore),
   and no call is judged (--hook-verify): the lock-free path calls the bodies past the judge."
  (and (= *hook-boot-dirty* 0) (= *hook-verify* 0)))

(defun hook-weak-count (kind)
  "Weak lock-free nn hook calls completed across all threads for KIND (1..+HOOK-WEAK-KIND-COUNT+, or 0 for all)."
  (declare (type (unsigned-byte 32) kind))
  (let ((n 0))
    (declare (type (unsigned-byte 64) n))
    (if (= kind 0)
        (dotimes (slot thread-max n)
          (let ((base (* slot +hook-weak-stride+)))
            (declare (type (unsigned-byte 32) base))
            (dotimes (k +hook-weak-kind-count+)
              (setq n (wrap 64 (+ n (aref *hook-weak-calls* (+ base k))))))))
        (let ((off (- kind 1)))
          (declare (type (unsigned-byte 32) off))
          (dotimes (slot thread-max n)
            (setq n (wrap 64 (+ n (aref *hook-weak-calls* (+ (* slot +hook-weak-stride+) off))))))))))

(defun hook-weak-kinds ()
  "How many of the +HOOK-WEAK-KIND-COUNT+ weakened Horizon nn hook kinds ran at least once without sched_lock."
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (k +hook-weak-kind-count+ n)
      (when (> (hook-weak-count (+ k 1)) 0) (setq n (+ n 1))))))

(defmacro def-hook-thread-tables ()
  "Per-thread hook resume state sized to SCHED:THREAD-MAX slots (saved AAPCS64 integer arg regs each)."
  (let ((n (symbol-value 'thread-max))
        (save (* (symbol-value 'thread-max) (length *hook-arg-regs*))))
    `(progn
       (declaim (type (simple-array (unsigned-byte 32) (,n)) *hook-resume*)
                (type (simple-array (unsigned-byte 64) (,save)) *hook-save*))
       (defparameter *hook-resume* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)) ; site + 1, by thread
       (defparameter *hook-save* (make-array ,save :element-type '(unsigned-byte 64) :initial-element 0))))) ; arg regs, by thread
(def-hook-thread-tables)

(declaim (type (unsigned-byte 32) *hook-no-original-said*))
(defparameter *hook-no-original-said* 0)

(defun hook-svc-word (imm)
  "the A64 word of `svc #IMM`"
  (declare (type (unsigned-byte 32) imm))
  (logior #xD4000001 (ash (wrap 16 imm) 5)))

(defun hook-tramp-at (site)
  (declare (type (unsigned-byte 32) site))
  (if (< site 1024)
      (+ +hook-base+ (* 48 (+ site 1)))
      (+ +hook-base+ #x100000 (* 48 (- site 1024)))))

(declaim (notinline hook-call-guest))
(defun hook-call-guest (fn a0 a1 a2 a3)
  "call guest A64 function FN(A0, A1, A2, A3) synchronously inside a hook -> 1 if returned, 0 otherwise;
   dispatch.lisp defines this again with A64 state save/restore"
  (declare (type (unsigned-byte 64) fn a0 a1 a2 a3) (ignorable fn a0 a1 a2 a3))
  0)

(declaim (type (unsigned-byte 64) *hook-attach-event-fn* *hook-destroy-event-fn*))
(defparameter *hook-attach-event-fn* 0)   ; nn::os::AttachReadableHandleToSystemEvent guest VA
(defparameter *hook-destroy-event-fn* 0)  ; nn::os::DestroySystemEvent guest VA

(defun hook-attach-handle (event handle)
  "attach readable kernel handle HANDLE to guest SystemEventType EVENT via
   nn::os::AttachReadableHandleToSystemEvent -> T on success, NIL otherwise (closing HANDLE) (UNVERIFIED)"
  (declare (type (unsigned-byte 64) event) (type (unsigned-byte 32) handle))
  (when (or (= event 0) (= handle 0) (= *hook-attach-event-fn* 0))
    (when (/= handle 0) (handle-close handle))
    (return-from hook-attach-handle nil))
  (if (/= (hook-call-guest *hook-attach-event-fn* event handle 1 1) 0)
      t
      (progn
        (handle-close handle)
        nil)))

(defun hook-attach-event (event)
  "create a readable kernel event and attach it to guest SystemEventType EVENT -> event index, or event-max
   (UNVERIFIED)"
  (declare (type (unsigned-byte 64) event))
  (when (or (= event 0) (= *hook-attach-event-fn* 0)) (return-from hook-attach-event event-max))
  (let ((e (event-new 0)))
    (declare (type (unsigned-byte 32) e))
    (when (= e event-max) (return-from hook-attach-event event-max))
    (let ((h (event-new-handle e)))
      (declare (type (unsigned-byte 32) h))
      (when (= h 0)
        (event-unref e)
        (return-from hook-attach-event event-max))
      (if (hook-attach-handle event h)
          e
          (progn
            (event-unref e)
            event-max)))))

(defun hook-destroy-event (event)
  "destroy guest SystemEventType EVENT via nn::os::DestroySystemEvent when exported -> T or NIL (UNVERIFIED)"
  (declare (type (unsigned-byte 64) event))
  (and (/= event 0) (/= *hook-destroy-event-fn* 0)
       (/= (hook-call-guest *hook-destroy-event-fn* event 0 0 0) 0)))

;;; ---- a body's helpers --------------------------------------------------------------------------------------

(defun hook-tag ()
  "the calling thread's tag: its handle, as the SDK writes it in a lock's word"
  (aref *k-handle* *thr-current*))

(defmacro hook-resumed () '(= *hook-resumed* 1))
(defmacro hook-woke () '*hook-woke*)

(defmacro hook-save-arg-regs (cpu slot)
  `(progn ,@(loop for r in *hook-arg-regs* for i from 0
                  collect `(setf (aref *hook-save* (+ (* ,slot ,(length *hook-arg-regs*)) ,i)) (aref (a64-x ,cpu) ,r)))))

(defmacro hook-restore-arg-regs (cpu slot)
  `(progn ,@(loop for r in *hook-arg-regs* for i from 0
                  collect `(setf (aref (a64-x ,cpu) ,r) (aref *hook-save* (+ (* ,slot ,(length *hook-arg-regs*)) ,i))))))

(defun hook-block (cpu kind obj usec)
  "the calling thread waits for KIND on OBJ (USEC microseconds at most, 0
   none), and returns from the function when it is woken"
  (declare (type a64 cpu) (type (unsigned-byte 8) kind) (type (unsigned-byte 64) obj usec))
  (setf (a64-pc cpu) (aref (a64-x cpu) (hook-link-reg)))
  (setq *hook-pc-set* 1)
  (sched-block *thr-current* kind obj usec))

(defun hook-block-resume (cpu kind obj usec)
  "the calling thread waits as in hook-block, and runs the body again with
   its arguments when it is woken"
  (declare (type a64 cpu) (type (unsigned-byte 8) kind) (type (unsigned-byte 64) obj usec))
  (let ((slot *thr-current*))
    (hook-save-arg-regs cpu slot)
    (setf (aref *hook-resume* slot) (+ *hook-site* 1)
          (a64-pc cpu) +hook-base+)
    (setq *hook-pc-set* 1)
    (sched-block slot kind obj usec)))

(defun hook-retry (cpu)
  "the call starts again at the function's entry, after the other threads' turn"
  (declare (type a64 cpu))
  (setf (a64-pc cpu) (aref *hook-site-addr* *hook-site*))
  (setq *hook-pc-set* 1 *sched-switch* 1)
  nil)

(defun hook-original (cpu)
  "the function's own code runs for this call -> 1, or 0 when its site has
   none (said once)"
  (declare (type a64 cpu))
  (if (= (aref *hook-site-tramp* *hook-site*) 1)
      (progn (setf (a64-pc cpu) (hook-tramp-at *hook-site*))
             (setq *hook-pc-set* 1)
             1)
      (progn (when (= *hook-no-original-said* 0)
               (setq *hook-no-original-said* 1)
               (say 1 "hooks: a function whose first instruction reads the pc has no original code to run: "
                    "the call returns"))
             0)))
