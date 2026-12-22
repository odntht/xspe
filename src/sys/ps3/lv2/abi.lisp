;;;; abi.lisp - the PPU calling convention, DEFHLE / DEFLV2, guest helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The 64-bit PowerPC ELF ABI as the PS3 uses it, over the ppu struct of
;;;; src/isa/ppc/state.lisp:
;;;;   integer and pointer arguments  r3..r10, then the parameter save area
;;;;                                  at r1 + 48 + 8*i (i = 8, 9, ...)
;;;;   float arguments                f1..f13, counted apart from integers
;;;;   integer result                 r3 (an s32 error code sign-extended)
;;;;   float result                   f1
;;;;   return address                 LR; TOC pointer r2; TLS r13
;;;; A function pointer is the address of a descriptor (OPD): the entry
;;;; address in its first word and the callee's TOC in its second.
;;;;
;;;; (defhle "sysPrxForUser" "sys_initialize_tls"
;;;;     ((main-thread-id u64) (tls-seg-addr u32) (tls-seg-size u32) (tls-mem-size u32))
;;;;   (:returns void)
;;;;   body...)
;;;; defines HLE/SYSPRXFORUSER/SYS_INITIALIZE_TLS/BODY (cpu arg...), whose
;;;; body is runtime code (static subset) returning the result, and the
;;;; wrapper HLE/SYSPRXFORUSER/SYS_INITIALIZE_TLS (cpu), which reads the
;;;; arguments from the registers, sets NPC to LR (the return), calls the
;;;; body and stores the result. Options: (:returns TYPE) with TYPE one of
;;;; s32 (the default: error codes), u32, s64, u64, f32, f64, void; and
;;;; (:nid #x...) for a function whose name is not known (the name is then a
;;;; label only). The body runs inside (block hle ...), so (return-from hle
;;;; v) returns V. A body may redirect NPC (HLE-TAIL-CALL) after the return
;;;; has been set up; such a body is (:returns void) and sets r3 itself on
;;;; its other paths, or the wrapper would overwrite the callee's r3.
;;;;
;;;; A body that has to wait for another thread and has no LV2 object to
;;;; block on calls (HLE-RETRY CPU) (thread.lisp) and returns anything: the
;;;; thread gives its slice up and calls the function (or the syscall)
;;;; again when it next runs, and the wrapper leaves r3 alone, so the
;;;; arguments are still there.
;;;;
;;;; (deflv2 403 "sys_tty_write" ((ch s32) (buf u32) (len u32) (pwritelen u32)) body...)
;;;; is the same for syscall 403 (LV2/SYS_TTY_WRITE and .../BODY); a syscall
;;;; takes r3..r10 only and does not touch NPC (sc continues at the next
;;;; instruction). (deflv2 "sys_fs_read" body...) is a syscall that
;;;; src/os/lv2/svc.lisp declares, for this kernel and for a kit that runs on
;;;; LV2: its number, arguments and result are the declaration's.
;;;;
;;;; (defhle-todo "cellGcmSys" "cellGcmSetFlipMode" ...) and
;;;; (deflv2-todo (402 "sys_tty_read") ...) register known functions without
;;;; a body: calling one logs it and returns *HLE-UNIMPLEMENTED-RESULT*. An
;;;; entry (#x12345678 "label") registers a NID whose name is unknown.

(in-package :sys.ps3.lv2)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defparameter *hle-arg-regs*
    (mapcar (lambda (r) (abi-reg-number 'ppc64-elf r)) (abi-args 'ppc64-elf :int)))
  (defparameter *hle-arg-fprs*
    (mapcar (lambda (r) (parse-integer r :start 1)) (abi-args 'ppc64-elf :float)))
  (defparameter *hle-res-reg*
    (abi-reg-number 'ppc64-elf (first (abi-results 'ppc64-elf :int))))
  (defparameter *hle-res-fpr*
    (parse-integer (first (abi-results 'ppc64-elf :float)) :start 1))
  (defparameter *hle-sp-reg*
    (abi-reg-number 'ppc64-elf (abi 'ppc64-elf :sp)))
  (defparameter *hle-toc-reg*
    (abi-reg-number 'ppc64-elf (abi-reserved 'ppc64-elf :toc)))

  (defparameter *hle-int-types*
    '((u8 8 nil) (u16 16 nil) (u32 32 nil) (u64 64 nil)
      (s8 8 t) (s16 16 t) (s32 32 t) (s64 64 t)))

  (defun hle-type-kind (type)
    (cond ((assoc type *hle-int-types*) :int)
          ((member type '(f32 f64)) :float)
          ((eq type 'void) :void)
          (t (error "HLE type ~S is not one of u8..u64 s8..s64 f32 f64 void" type))))

  (defun hle-convert (type raw)
    "The form converting the register contents RAW to a value of TYPE."
    (let ((i (assoc type *hle-int-types*)))
      (cond ((and i (third i)) `(sext ,(second i) ,raw))
            (i `(ldb (byte ,(second i) 0) ,raw))
            ((eq type 'f64) `(bits-f64 ,raw))
            ((eq type 'f32) `(float (bits-f64 ,raw) 1.0))
            (t (error "bad argument type ~S" type)))))

  (defun hle-arg-forms (params syscall)
    "Forms reading each of PARAMS ((name type) ...) from the PPU state CPU."
    (let ((g 0) (f 0))
      (mapcar (lambda (p)
                (destructuring-bind (name type) p
                  (when (eq name 'cpu) (error "an HLE parameter may not be called CPU"))
                  (ecase (hle-type-kind type)
                    (:int
                     (when (and syscall (>= g (length *hle-arg-regs*)))
                       (error "a syscall takes at most ~D arguments" (length *hle-arg-regs*)))
                     (prog1 (hle-convert type `(hle-arg-gpr cpu ,g)) (incf g)))
                    (:float
                     (when (>= f (length *hle-arg-fprs*))
                       (error "more than ~D float arguments" (length *hle-arg-fprs*)))
                     (prog1 (hle-convert type `(hle-fpr cpu ,(nth f *hle-arg-fprs*))) (incf f))))))
              params)))

  (defun hle-split-options (body)
    (let ((opts nil))
      (loop while (and (consp (car body)) (keywordp (caar body)))
            do (let ((o (pop body))) (setq opts (list* (car o) (cadr o) opts))))
      (values opts body)))

  (defun hle-param-decls (params)
    (mapcar (lambda (p)
              (if (member (second p) '(f32 f64))
                  `(type ,(if (eq (second p) 'f32) 'single-float 'double-float) ,(first p))
                  `(type ,(second p) ,(first p))))
            params))

  (defun hle-split-decls (body)
    "-> the leading DECLARE forms of BODY, the rest"
    (let ((decls nil))
      (loop while (and (consp (car body)) (eq (caar body) 'declare)) do (push (pop body) decls))
      (values (reverse decls) body)))

  (defun hle-body-defun (bsym params body)
    (multiple-value-bind (decls forms) (hle-split-decls body)
      `(defun ,bsym (cpu ,@(mapcar #'first params))
         (declare (type ppu cpu) ,@(hle-param-decls params) (ignorable cpu ,@(mapcar #'first params)))
         ,@decls
         (block hle ,@forms))))

  (defun hle-todo-entry (e)
    "-> name, nid of a DEFHLE-TODO entry: \"name\" or (nid \"label\")"
    (if (consp e) (values (second e) (first e)) (values e (compute-nid e)))))

;;; ---- registers -----------------------------------------------------------

(defmacro hle-gpr (cpu n) `(aref (ppu-gpr ,cpu) ,n))
(defmacro hle-fpr (cpu n) `(aref (ppu-fpr ,cpu) ,n))

;; the raw 64-bit integer argument slot i (0-based): ppc64-elf's :int arg regs, then the stack
(defmacro hle-arg-gpr (cpu i)
  (if (< i (length *hle-arg-regs*))
      `(aref (ppu-gpr ,cpu) ,(nth i *hle-arg-regs*))
      `(mem-read 64 (+ (aref (ppu-gpr ,cpu) ,*hle-sp-reg*) ,(+ 48 (* 8 i))))))

;; store V as the result of TYPE (ppc64-elf's :int or :float result register)
(defmacro hle-set-result (cpu type v)
  (let ((i (assoc type *hle-int-types*)))
    (cond ((and i (third i)) `(setf (aref (ppu-gpr ,cpu) ,*hle-res-reg*) (wrap 64 (sext ,(second i) ,v))))
          (i `(setf (aref (ppu-gpr ,cpu) ,*hle-res-reg*) (ldb (byte ,(second i) 0) ,v)))
          ((member type '(f32 f64)) `(setf (aref (ppu-fpr ,cpu) ,*hle-res-fpr*) (f64-bits ,v)))
          (t (error "bad result type ~S" type)))))

;; return from the called function: continue at LR
(defmacro hle-return (cpu) `(setf (ppu-npc ,cpu) (ppu-lr ,cpu)))

;; continue in the guest function whose descriptor is at OPD, with
;; arguments ARGS in ppc64-elf's :int arg regs, returning to LR
(defmacro hle-tail-call (cpu opd lr &rest args)
  (let ((d (gensym "OPD")) (c (gensym "CPU")))
    `(let ((,c ,cpu) (,d ,opd))
       (setf (ppu-npc ,c) (mem-read 32 ,d)
             (aref (ppu-gpr ,c) ,*hle-toc-reg*) (mem-read 32 (+ ,d 4))
             (ppu-lr ,c) (ldb (byte 64 0) ,lr))
       ,@(loop for a in args for r in *hle-arg-regs*
               collect `(setf (aref (ppu-gpr ,c) ,r) (ldb (byte 64 0) ,a)))
       nil)))

;; A function that calls guest functions one after another (hle-tail-call back to its own thunk) keeps what it
;; has to remember between two of them in a frame on the calling thread's stack, as a guest function does: two
;; threads can be in it at once, and a callback can call it again. HLE-FRAME-PUSH makes the frame (the ABI's
;; back chain and the 112 bytes the callee may use, then 4 words of the function's own) and keeps LR in the
;; caller's; HLE-FRAME-WORD is word I of it, which the callback's return finds at the same r1;
;; HLE-FRAME-RETURN drops it and returns to the caller.
(defconstant hle-frame-size 144)

(defun hle-frame-push (cpu)
  (declare (type ppu cpu))
  (let ((sp (hle-gpr cpu 1)))
    (declare (type (unsigned-byte 64) sp))
    (mem-write 64 (wrap 32 (+ sp 16)) (ppu-lr cpu))
    (mem-write 64 (wrap 32 (- sp hle-frame-size)) sp)
    (setf (hle-gpr cpu 1) (wrap 64 (- sp hle-frame-size)))
    nil))

(defun hle-frame-word-ea (cpu i)
  (declare (type ppu cpu) (type (unsigned-byte 32) i))
  (wrap 32 (+ (hle-gpr cpu 1) 112 (* 8 i))))

(defmacro hle-frame-word (cpu i) `(mem-read 64 (hle-frame-word-ea ,cpu ,i)))
(defmacro hle-frame-word-set (cpu i v) `(mem-write 64 (hle-frame-word-ea ,cpu ,i) ,v))

(defun hle-frame-return (cpu)
  (declare (type ppu cpu))
  (let* ((sp (mem-read 64 (wrap 32 (hle-gpr cpu 1)))) (lr (mem-read 64 (wrap 32 (+ sp 16)))))
    (declare (type (unsigned-byte 64) sp lr))
    (setf (hle-gpr cpu 1) sp (ppu-lr cpu) lr (ppu-npc cpu) lr)
    nil))

;;; ---- definitions -----------------------------------------------------------

(declaim (type (unsigned-byte 1) *hle-retry*))
(defparameter *hle-retry* 0)          ; 1: the body asked to be called again (HLE-RETRY)

;; store the body's result, unless it asked to be called again
(defmacro hle-store-result (cpu type call)
  (let ((v (gensym "V")))
    `(let ((,v ,call))
       (if (= *hle-retry* 0)
           (hle-set-result ,cpu ,type ,v)
           (setq *hle-retry* 0)))))

;; (:lock :weak) among a DEFHLE's options: the function has a path that needs
;; no machine lock, as on the console it does not enter the kernel there (an
;; uncontended sys_lwmutex_lock). Its one body runs without the lock where
;; the build weakens it (the weak-locks switch; sched.lisp, os-call-weak) and
;; takes it where it reaches a (strongly (machine) ...); ctil checks the rest
;; (src/core/lock.lisp). Such a function never asks to be called again
;; (HLE-RETRY): *HLE-RETRY* is the lock's. A DEFLV2 refuses the option: a
;; syscall is the kernel, always under the lock.
(defmacro defhle (module name params &body body)
  (multiple-value-bind (opts body) (hle-split-options body)
    (let* ((ret (getf opts :returns 's32))
           (nid (or (getf opts :nid) (compute-nid name)))
           (weak (hle-lock-option (format nil "DEFHLE ~A::~A" module name) opts))
           (info (register-hle module name nid nil))
           (sym (hfn-sym info))
           (bsym (hle-symbol "HLE" module name "BODY"))
           (call `(,bsym cpu ,@(hle-arg-forms params nil))))
      (hle-type-kind ret)
      (setf (hfn-weak info) weak)
      `(progn
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (setf (hfn-weak (register-hle ,module ,name ,nid nil)) ,weak))
         ,(hle-body-defun bsym params body)
         (defun ,sym (cpu)
           (declare (type ppu cpu))
           (hle-return cpu)
           ,(cond ((and weak (eq ret 'void)) call)
                  (weak `(hle-set-result cpu ,ret ,call))
                  ((eq ret 'void) `(progn ,call (setq *hle-retry* 0)))
                  (t `(hle-store-result cpu ,ret ,call)))
           nil)
         ',sym))))

(defmacro defhle-todo (module &rest entries)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     ,@(mapcar (lambda (e)
                 (multiple-value-bind (name nid) (hle-todo-entry e)
                   (register-hle module name nid t)
                   `(register-hle ,module ,name ,nid t)))
               entries)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun lv2-parts (number more)
    "a DEFLV2's number, name, parameters, result and body: its own, or the declaration's of src/os/lv2/svc.lisp"
    (if (stringp number)
        (let ((d (or (os.lv2:svc-decl-by-name number)
                     (error "DEFLV2 ~S: src/os/lv2/svc.lisp declares no such call" number))))
          (when (hle-split-options more)
            (error "DEFLV2 ~S has options: src/os/lv2/svc.lisp declares its result, and a syscall takes no other" number))
          (flet ((here (x) (intern (symbol-name x))))   ; the declaration's names, in this package
            (values (first d) number
                    (mapcar (lambda (a) (list (here (first a)) (if (consp (second a)) 'u32 (second a)))) (getf (fourth d) :args))
                    (here (getf (fourth d) :ret)) more)))
        (destructuring-bind (name params &rest forms) more
          (when (os.lv2:svc-decl-by-name name)
            (error "DEFLV2 ~D ~A: src/os/lv2/svc.lisp declares this call, so its form is (deflv2 ~S body...)"
                   number name name))
          (multiple-value-bind (opts body) (hle-split-options forms)
            (when (hle-lock-option (format nil "DEFLV2 ~D ~A" number name) opts)
              (error "DEFLV2 ~D ~A: (:lock :weak) is for a DEFHLE; a syscall is the kernel, always under the machine lock"
                     number name))
            (values number name params (getf opts :returns 's32) body))))))

(defmacro deflv2 (number &body more)
  (multiple-value-bind (number name params ret body) (lv2-parts number more)
    (let* ((sym (lv2-sym (register-lv2 number name nil)))
           (bsym (hle-symbol "LV2" name "BODY"))
           (call `(,bsym cpu ,@(hle-arg-forms params t))))
      (hle-type-kind ret)
      `(progn
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (register-lv2 ,number ,name nil))
         ,(hle-body-defun bsym params body)
         (defun ,sym (cpu)
           (declare (type ppu cpu))
           ,(if (eq ret 'void) `(progn ,call (setq *hle-retry* 0)) `(hle-store-result cpu ,ret ,call))
           nil)
         ',sym))))

(defmacro deflv2-todo (&rest entries)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     ,@(mapcar (lambda (e)
                 (register-lv2 (first e) (second e) t)
                 `(register-lv2 ,(first e) ,(second e) t))
               entries)))

;; (call-hle "module" "name" cpu arg...) / (call-lv2 "name" cpu arg...):
;; call another definition's body directly
(defmacro call-hle (module name &rest args)
  (find-hle-fn module name)
  `(,(hle-symbol "HLE" module name "BODY") ,@args))

(defmacro call-lv2 (name &rest args)
  `(,(hle-symbol "LV2" name "BODY") ,@args))

;;; ---- import binding ------------------------------------------------------------
;;;; Every registered function (index k, see dispatch.lisp) gets an 8-byte
;;;; thunk at *HLE-THUNK-BASE* + 8k: the HLE trap word, then blr; and a
;;;; descriptor (OPD) at *HLE-OPD-BASE* + 8k: {thunk address, TOC 0}.
;;;; The trap word is primary opcode 1 (unused by the Cell PPU) with k in
;;;; the low 26 bits: the PPU executor runs (hle-call-index cpu k) for it,
;;;; and the call returns through LR (the blr is never reached).
;;;; At load time, for each import stub of a PRX/ELF (library name + FNID),
;;;; the loader finds the module with (hle-find-module name-ea name-len),
;;;; the function with (hle-resolve module nid), and writes the function's
;;;; OPD address (hle-opd-address k) into the stub's slot. An unknown NID
;;;; is entered with (hle-bind-unknown module nid) -> an index past the
;;;; known functions, whose thunk logs the module and NID when called and
;;;; returns *HLE-UNIMPLEMENTED-RESULT*. (hle-install-thunks) writes the
;;;; thunks and OPDs of the known functions; hle-bind-unknown writes its own.

(declaim (type (unsigned-byte 32) *hle-thunk-base* *hle-opd-base*))
(defparameter *hle-thunk-base* #x2DF00000)
(defparameter *hle-opd-base* #x2DF80000)

(defun hle-trap-word (index)
  (declare (type (unsigned-byte 26) index))
  (logior #x04000000 index))

(defun hle-trap-index (insn)
  "the function index of an HLE trap word, or -1"
  (declare (type (unsigned-byte 32) insn))
  (if (= (ldb (byte 6 26) insn) 1) (ldb (byte 26 0) insn) -1))

(defun hle-thunk-address (index)
  (declare (type (unsigned-byte 26) index))
  (+ *hle-thunk-base* (* 8 index)))

(defun hle-opd-address (index)
  (declare (type (unsigned-byte 26) index))
  (+ *hle-opd-base* (* 8 index)))

;;; ---- guest memory helpers ----------------------------------------------------

;; T when the bytes at EA are those of the string literal S
(defmacro guest-bytes= (ea s)
  `(lib:bytes= ,ea ,s))

;; store the string literal S and a NUL at EA
(defmacro guest-write-literal (ea s)
  (let ((e (gensym "EA")))
    `(let ((,e ,ea))
       (lib:put-literal ,e ,s)
       (mem-write 8 (+ ,e ,(length s)) 0)
       nil)))

(defun guest-fill (ea n byte)
  (declare (type u32 ea n) (type u8 byte))
  (if (= byte 0)
      (lib:guest-zero ea n)
      (dotimes (i n) (mem-write 8 (+ ea i) byte)))
  nil)

(defun guest-copy (dst src n)
  (declare (type u32 dst src n))
  (lib:guest-move dst src n))

(defun guest-strnlen (ea max)
  "the length of the NUL-terminated string at EA, at most MAX"
  (declare (type u32 ea max))
  (lib:cstr-len ea max))
