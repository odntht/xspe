;;;; host.lisp - entry points and host interfaces.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The description never touches the platform directly. A DEFHOST declares a
;;;; function the platform provides; ctil resolves each call to the C of the
;;;; selected resolute (tools/ctil/resolute/<name>/). The body of a DEFHOST is
;;;; its reference implementation in Common Lisp: what ECL runs, and the
;;;; behaviour every resolute must reproduce.

(in-package :core)

(defvar *ctil-entries* nil
  "Functions ctil exports to C, with the C name of each: ((lisp-name . c-name) ...).")

(defvar *ctil-hosts* nil
  "Host interfaces: ((name ((param type) ...) result-type) ...).")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *own-command-line* nil
    "T once the program declares a parse of its whole command line (define-machine-options), which takes the
     settings' options itself: its entry \"main\" then has no parse of its own (setting.lisp)"))

;; (define-entry name c-name lambda-list body...): a function the platform
;; calls; ctil emits it as an extern C function named <prefix>_c-name
;; (ctil --prefix, default kit: "main" is kit_main). The entry "main" of a
;; program that loads setting.lisp first hands the settings' options on the
;; command line to the platform (SETTINGS-PARSE-FORM), unless the program
;; parses its whole command line itself (*OWN-COMMAND-LINE*); a missing value
;; ends it with status 2 before its body runs.
(defmacro define-entry (name c-name lambda-list &body body)
  ;; the build's exceptions to the form of the page tables name only tables that exist (src/core/pt.lisp)
  (when (fboundp 'pt-forms-check) (funcall 'pt-forms-check))
  `(progn
     (setq *ctil-entries* (cons (cons ',name ,c-name)
                                (remove ',name *ctil-entries* :key #'car)))
     (defun ,name ,lambda-list
       ,@(if (and (equal c-name "main") (not *own-command-line*) (fboundp 'settings-parse-form))
             `((if (= ,(funcall 'settings-parse-form) 0) (let () ,@body) nil))
             body))))

(defvar *ctil-engines* nil
  "ctil's own parts written in the static subset: ((engine (lisp-name . c-name) ...) ...).")

;; (define-engine-entry engine name c-name lambda-list body...): an entry of
;; ENGINE, a part of ctil written in the static subset (docs/ctil.md,
;; "Engines"). ctil --emit --engine ENGINE lowers ENGINE's entries in place of
;; the kit's, and a ctil built with that C runs them instead of their Lisp.
;; Their own list keeps them out of every kit that loads the engine's file.
(defmacro define-engine-entry (engine name c-name lambda-list &body body)
  `(progn
     (let ((e (assoc ',engine *ctil-engines*)))
       (unless e
         (setq e (list ',engine))
         (setq *ctil-engines* (cons e *ctil-engines*)))
       (setf (cdr e) (cons (cons ',name ,c-name) (remove ',name (cdr e) :key #'car))))
     (defun ,name ,lambda-list ,@body)))

;; (build-setting "NAME"): ctil's --set NAME=VALUE at compile time (a string), or NIL; ECL has no --set and
;; gives NIL. For a tool's capacities, which its build sets and its tests leave at their defaults.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun build-setting (name)
    #+ctil (cl::%setting name)
    #-ctil (progn name nil)))

(defmacro defstore (name var &rest slots)
  "the struct NAME and the one global VAR that holds it: an engine's store (docs/ctil.md,
   \"Engines\"). A slot is (name) for a 32-bit counter, (name nil type) for a counter of another
   type, (name size) for an array of 32-bit numbers, (name size type) for another element type"
  (flet ((slot (s)
           (destructuring-bind (slot &optional size (type '(unsigned-byte 32))) s
             (if size
                 (let ((n (symbol-value size)))
                   `(,slot (make-array ,n :element-type ',type :initial-element ,(coerce 0 type))
                          :type (simple-array ,type (,n))))
                 `(,slot ,(coerce 0 type) :type ,type)))))
    `(progn
       (defstruct (,name (:conc-name ,(intern (format nil "~A-" name)))) ,@(mapcar #'slot slots))
       (declaim (type ,name ,var))
       (defvar ,var (,(intern (format nil "MAKE-~A" name)))))))

(defvar *ctil-state* nil
  "The machine's state, for save states: package names (strings) and symbols.")
(defvar *ctil-state-except* nil
  "Globals of the state's packages that are not the machine's state (counters for diagnostics).")
(defvar *ctil-state-run* nil
  "The globals DEFINE-RUN-VARIABLES named.")

;; (define-state :packages (pkg ...) :variables (sym ...) :except (sym ...)):
;; the globals that are the machine's state, every global of the packages and
;; the variables named, less those in :except. ctil lists them for the
;; resolute (<prefix>_state[], name, address and size each), which saves and
;; loads them with guest memory.
(defmacro define-state (&key packages variables except)
  `(setq *ctil-state* (append ',(mapcar #'string packages) ',variables)
         *ctil-state-except* (append ',except *ctil-state-run*)))

;; (define-run-variables sym ...): globals that are the run's and not the machine's, though their package is in the
;; state: what the user asked of this run (define-machine-options names its own), and what follows from it, as an
;; address the run gave out. A load leaves them as they are. Before or after define-state
(defmacro define-run-variables (&rest variables)
  `(setq *ctil-state-run* (append ',variables *ctil-state-run*)
         *ctil-state-except* (append ',variables *ctil-state-except*)))

;; Calls once for each page (docs/ctil.md): (define-paged fn arg bits)
;; declares that FN keeps the low BITS bits of its argument number ARG (0 is
;; the first) in its result, that the other bits of its result depend only on
;; the other bits of that argument (its page), on its other arguments and on
;; memory, and that a call may be skipped when the same call of the page was
;; made and no memory changed since (its own effects, such as a refusal said
;; once, come again the same). In a DOTIMES that stores nothing, ctil then
;; computes FN once for each page. ECL calls FN each time: the result is the
;; same.
(defmacro define-paged (fn arg bits)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setf (get ',fn :ctil-paged) (list ,arg ,bits))
     ',fn))

(defvar *ctil-storeless-hosts* nil
  "Host functions that store nothing that the description reads (they read, or change the host's own state
   only): a DOTIMES that calls them can still store nothing (DEFINE-PAGED).")

(defmacro storeless-hosts (&rest names)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (n ',names) (pushnew n *ctil-storeless-hosts*))
     nil))

;; Declarative section placement & alignment hints for lowered C (core:hot-section-placement):
;;   *ctil-hot-fns*        : functions explicitly marked hot for L1i .stext placement ((sym . align) ...)
;;   *ctil-cold-fns*       : functions explicitly marked cold/noinline (traps, error/diagnostic paths)
;;   *ctil-aligned-globals*: static data/code-pool globals aligned to N bytes ((sym . align) ...)
(defvar *ctil-hot-fns* nil
  "Functions explicitly marked hot for solver-driven .stext placement: ((sym . align-bytes) ...).")

(defvar *ctil-cold-fns* nil
  "Functions explicitly marked cold/noinline (error, trap, fallback, diagnostic helpers).")

(defvar *ctil-aligned-globals* nil
  "Globals declared with explicit cache-line alignment: ((sym . align-bytes) ...).")

(defvar *ctil-tls-globals* nil
  "Globals declared thread-local (each host thread gets its own copy in lowered C).")

(defvar *ctil-host-vars* nil
  "Globals shared between Lisp and the C resolutes: ((sym c-name tls-p volatile-p) ...).")

(defmacro define-host-var (name c-name &key tls volatile)
  "Export global NAME to C as <prefix>_C-NAME (with its struct layout if NAME is a DEFSTRUCT).
   TLS places it in thread-local storage (CTIL_TLS); VOLATILE qualifies it volatile."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *ctil-host-vars*
           (cons (list ',name ,c-name ,(and tls t) ,(and volatile t))
                 (remove ',name *ctil-host-vars* :key #'car)))
     ',name))

(defmacro define-hot (name &key (align 64))
  "Mark NAME hot for L1i .stext placement with ALIGN-byte entry alignment (checked against L1i budget)."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *ctil-hot-fns* (cons (cons ',name ,align)
                                (remove ',name *ctil-hot-fns* :key #'car)))
     ',name))

(defmacro define-cold (&rest names)
  "Mark NAMES cold/noinline so the C compiler outlines them out of hot L1i paths."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (n ',names) (pushnew n *ctil-cold-fns*))
     nil))

(defmacro define-aligned (name &optional (align 64))
  "Align the lowered C storage of global NAME to ALIGN bytes (power of two, e.g. 64-byte cache line)."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *ctil-aligned-globals* (cons (cons ',name ,align)
                                        (remove ',name *ctil-aligned-globals* :key #'car)))
     ',name))

(defmacro define-tls (&rest names)
  "Mark global NAMES thread-local in lowered C (CTIL_TLS); each host thread owns its copy."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (n ',names) (pushnew n *ctil-tls-globals*))
     nil))

;; Declarative platform settings: each subsystem declares the settings its resolute reads, right beside its
;; defhosts, optionally gated by :when against defmodel build (host-setting-active-p in model.lisp). Each is an
;; option of the binary: DEFINE-MACHINE-OPTIONS collects active-host-settings at build time as cli.lisp's
;; (:setting OPTION NAME META WHAT) forms, so the parse hands the option's value to the platform
;; (host-arg-setting, tools/ctil/resolute/common/setting.h) and --help says it, from the loaded Lisp alone.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *host-settings* nil
    "Platform settings declared by loaded subsystems, in declaration order: ((name meta what when option) ...).")

  (defun host-setting-option (name)
    "the option a setting NAME has unless it names its own: --NAME in lower case, each _ a - (VK_DEVICE: --vk-device)"
    (concatenate 'string "--" (substitute #\- #\_ (string-downcase name))))

  (defun register-host-setting (name meta what when &optional option)
    (let ((entry (list name meta what when (or option (host-setting-option name)))))
      (setq *host-settings*
            (append (remove name *host-settings* :key #'first :test #'string=)
                    (list entry)))
      name)))

(defmacro define-host-setting (name meta what &key when option)
  "Declare a platform setting NAME, its value META (\"N\", \"FILE\"), WHAT it does (its default in it), owned by the
   loaded subsystem: the option OPTION sets it (default HOST-SETTING-OPTION's, --name).
   WHEN gates it against defmodel build: NIL (always active when this file is loaded), a feature keyword,
   (:any s...), (:all s...), (:not s), (:machine m...), (:platform p...), or (:os o...)."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-host-setting ,name ,meta ,what ',when ,option)))

;; (defhost name ((param type) ...) result-type body...)
;; result-type NIL: the host function returns nothing.
(defmacro defhost (name params result &body reference)
  `(progn
     (setq *ctil-hosts* (cons (list ',name ',params ',result)
                              (remove ',name *ctil-hosts* :key #'car)))
     (defun ,name ,(mapcar #'car params)
       (declare (ignorable ,@(mapcar #'car params)))
       ,@(or reference
             `((error "host function ~S has no reference implementation" ',name))))))

;; (defos-call name c-name ((param type) ...) result-type [:conv :c|:stdcall] [:variadic n] [:effects ...] [:body (...)])
;; Declare a direct host OS / ABI entry (no C wrapper function in tools/ctil/resolute/).
;; TYPE is a fixed-width integer type or :ptr, :cptr, :size, :ssize, :long, :ulong.
;; :VARIADIC N (or T for 1) emits a C variadic prototype with N fixed parameters before ", ...".
;; ctil emits an extern C prototype only when the lowered program calls NAME.
(defmacro defos-call (name c-name params result &key (conv :c) variadic effects body)
  (let ((meta (list :extern c-name :conv conv :variadic variadic :effects effects)))
    `(progn
       (setq *ctil-hosts* (cons (list ',name ',params ',result ',meta)
                                (remove ',name *ctil-hosts* :key #'car)))
       (defun ,name ,(mapcar #'car params)
         (declare (ignorable ,@(mapcar #'car params)))
         ,@(or body
               `((error "OS call ~S (~A) has no reference implementation" ',name ,c-name)))))))

;; Raw host memory, pointer, errno and charset primitives for Lisp host layers.
;; Lowered directly inline by ctil (tools/btil/src/lower.c); reference bodies below for ECL / --eval.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *host-raw-bufs* nil "Reference buffer table for HOST-BUF-ADDR / HOST-PEEK* / HOST-POKE*.")
  (defvar *host-raw-errno* 0)
  (defun host-raw-find (addr)
    (dolist (e *host-raw-bufs* (error "host-raw: unknown address #x~X" addr))
      (let ((base (car e)) (arr (cdr e)))
        (when (and (>= addr base) (< addr (+ base (length arr))))
          (return (values arr (- addr base))))))))

(defun host-buf-addr (arr &optional (off 0))
  (let ((e (find arr *host-raw-bufs* :key #'cdr :test #'eq)))
    (unless e
      (let ((base (* (+ (length *host-raw-bufs*) 1) #x1000000)))
        (setq e (cons base arr))
        (push e *host-raw-bufs*)))
    (+ (car e) off)))

(defun host-peek8 (addr)
  (multiple-value-bind (arr i) (host-raw-find addr) (aref arr i)))
(defun host-peek16 (addr)
  (logior (host-peek8 addr) (ash (host-peek8 (+ addr 1)) 8)))
(defun host-peek32 (addr)
  (logior (host-peek16 addr) (ash (host-peek16 (+ addr 2)) 16)))
(defun host-peek64 (addr)
  (logior (host-peek32 addr) (ash (host-peek32 (+ addr 4)) 32)))
(defun host-poke8 (addr v)
  (multiple-value-bind (arr i) (host-raw-find addr) (setf (aref arr i) (logand v #xFF))) nil)
(defun host-poke16 (addr v)
  (host-poke8 addr v) (host-poke8 (+ addr 1) (ash v -8)) nil)
(defun host-poke32 (addr v)
  (host-poke16 addr v) (host-poke16 (+ addr 2) (ash v -16)) nil)
(defun host-poke64 (addr v)
  (host-poke32 addr v) (host-poke32 (+ addr 4) (ash v -32)) nil)
(defun host-atomic-load32 (addr) (host-peek32 addr))
(defun host-atomic-store32 (addr v) (host-poke32 addr v))
(defun host-os-errno () *host-raw-errno*)
(defun host-guest-to-host-byte (b) (logand b #xFF))
(defun host-host-to-guest-byte (b) (logand b #xFF))

;; (define-state-mirror copy same type): two functions over TYPE, a DEFSTRUCT
;; of integer slots and arrays of integers (a guest's state): (copy dst src)
;; sets every slot of DST to SRC's, and (same a b) -> t when every slot
;; agrees, else nil after saying the first that does not (its name, the
;; element, both values). What a lockstep check of a recompiler compares
;; with the interpreter: every slot, not a list kept by hand, but those
;; :unchecked names, which copy copies and same skips: the recompiler's own
;; bookkeeping kept in the state, which the interpreter alone does not keep.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun struct-slot-specs (type)
    "((name type) ...) of TYPE's slots, in order"
    #+ctil (mapcar (lambda (s) (list (first s) (third s))) (get type '%struct-slots))
    #-ctil (mapcar (lambda (s) (list (clos:slot-definition-name s) (clos:slot-definition-type s)))
                   (clos:class-slots (find-class type))))

  (defun int-type-bits (ty)
    "the bits of an integer type spec, or nil"
    (cond ((and (consp ty) (member (car ty) '(unsigned-byte signed-byte))) (second ty))
          ((and (symbolp ty) (string= (symbol-name ty) "BIT")) 1)
          (t nil))))

(defmacro define-state-mirror (copy same type &key unchecked)
  (let ((specs (struct-slot-specs type))
        (conc (concatenate 'string (symbol-name type) "-"))
        (copies nil) (checks nil))
    (unless specs (error "define-state-mirror: ~S has no slots known" type))
    (dolist (u unchecked)
      (unless (find (symbol-name u) specs :key (lambda (sp) (symbol-name (first sp))) :test #'string=)
        (error "define-state-mirror: ~S, which :unchecked names, is no slot of ~S" u type)))
    (flet ((acc (name) (intern (concatenate 'string conc (symbol-name name)) (symbol-package type)))
           (say-hex (v bits)
             (if (> bits 64)
                 `(progn (host-write-hex (ldb (byte 64 64) ,v) 16) (host-write-hex (ldb (byte 64 0) ,v) 16))
                 `(host-write-hex ,v ,(ceiling bits 4)))))
      (dolist (s specs)
        (destructuring-bind (name ty) s
          (let ((a (acc name)))
            (cond ((and (int-type-bits ty) (member name unchecked :test #'string= :key #'symbol-name))
                   (push `(setf (,a dst) (,a src)) copies))
                  ((int-type-bits ty)
                   (let ((bits (int-type-bits ty)))
                     (push `(setf (,a dst) (,a src)) copies)
                     (push `(unless (= (,a x) (,a y))
                              (host-write-string ,(format nil "state mirror: slot ~(~A~) " name))
                              ,(say-hex `(,a x) bits) (host-write-string " / ") ,(say-hex `(,a y) bits)
                              (host-newline)
                              (return-from ,same nil))
                           checks)))
                  ((and (consp ty) (eq (car ty) 'simple-array) (int-type-bits (second ty))
                        (consp (third ty)) (= (length (third ty)) 1)
                        (member name unchecked :test #'string= :key #'symbol-name))
                   (let ((n (first (third ty))))
                     (push `(let ((d (,a dst)) (s (,a src))) (dotimes (i ,n) (setf (aref d i) (aref s i)))) copies)))
                  ((and (consp ty) (eq (car ty) 'simple-array) (int-type-bits (second ty))
                        (consp (third ty)) (= (length (third ty)) 1))
                   (let ((bits (int-type-bits (second ty))) (n (first (third ty))))
                     (push `(let ((d (,a dst)) (s (,a src))) (dotimes (i ,n) (setf (aref d i) (aref s i)))) copies)
                     (push `(let ((p (,a x)) (q (,a y)))
                              (dotimes (i ,n)
                                (unless (= (aref p i) (aref q i))
                                  (host-write-string ,(format nil "state mirror: slot ~(~A~) element " name))
                                  (host-write-udec i) (host-write-string " ")
                                  ,(say-hex '(aref p i) bits) (host-write-string " / ") ,(say-hex '(aref q i) bits)
                                  (host-newline)
                                  (return-from ,same nil))))
                           checks)))
                  (t (error "define-state-mirror: ~S's slot ~S has the type ~S: integers and arrays of them only"
                            type name ty)))))))
    `(progn
       (defun ,copy (dst src)
         (declare (type ,type dst src))
         ,@(nreverse copies)
         nil)
       (defun ,same (x y)
         (declare (type ,type x y))
         ,@(nreverse checks)
         t))))

;; 64-bit monotonic hardware timestamp counter (x86 RDTSC, A64 CNTVCT_EL0) and fixed-point
;; frequency calibration (scale = floor(hz * 2^64 / tsc_hz), 0 when unavailable).
(defvar *host-tsc-value* 0)
(defhost host-tsc () (unsigned-byte 64) *host-tsc-value*)
(defhost host-tsc-scale ((hz (unsigned-byte 32))) (unsigned-byte 64) (declare (ignore hz)) 0)
(defhost host-tsc-offset ((hz (unsigned-byte 32))) (unsigned-byte 64) (declare (ignore hz)) 0)
