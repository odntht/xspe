;;;; frontmem.lisp - the generic front's address translations: a declared range as the identity plus an offset.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest's load or store reaches memory through its own translation function (the VR4300's
;;;; VR4300-TRANSLATE: the TLB, the segments, the address errors), which symexec cannot follow: the
;;;; front refused every load and store of such a guest. A build declares what it knows of such a
;;;; function (DEFINE-GUEST-ADDRESS-MAP): in a range of virtual addresses the translation is an
;;;; expression of the address alone (the identity plus an offset, or a mask: the VR4300's KSEG0 and
;;;; KSEG1 are the low 512 MiB, unmapped), with no effect, for an access aligned to its size. The front
;;;; reads each call of the function as
;;;;
;;;;   (let ((va ADDRESS)) (if (not (and IN-A-RANGE ALIGNED)) (raise :address-map) PHYSICAL))
;;;;
;;;; and the trap conditions of the generic front (*TRAP-GUESTS*, docs/norm.md "Trap conditions in isel")
;;;; make the test a guard: the recompiled code tests it and leaves the access to the interpreter, which
;;;; runs the function (an address error, a TLB miss, an address of another segment). The proof holds the
;;;; plans to the guest's semantics with each call so read: the declaration is the build's axiom, not
;;;; proved here. At the start of an instruction no exception is pending, so the exceptions' place reads
;;;; 0 (the front's prefix), as GUEST-FLOW reads it.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-guest-address-map guest-address-maps guest-address-map-body guest-address-map-writes
            guest-address-map-sampling guest-address-map-windows guest-ram-window-guard
            guest-ram-window-phys guest-ram-window-steps guest-ram-window-step-phys
            guest-ram-window-read-expr prove-guest-ram-window-read)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *guest-address-maps* nil
    "((isa function address-arg size-arg ranges when windows) ...): DEFINE-GUEST-ADDRESS-MAP's declarations")

  (defmacro define-guest-address-map (isa function &key (address 1) size ranges (when t) windows)
    "declare that a call (FUNCTION cpu ...) of ISA's, its argument ADDRESS (0 the CPU) a virtual address
     VA and its argument SIZE the access's bytes (a constant at each call), is in each of RANGES ((low
     high physical) ...: LOW <= VA <= HIGH) the expression PHYSICAL of VA (the symbol VA), with no effect,
     where VA is a multiple of the size and WHEN holds: a test of the state, in the description's terms
     (the VR4300's kernel mode, which its Status gives), part of the guard (header). WINDOWS, when given,
     declares the machine's RAM window descriptors ((:name :ram ...) ...) for bus readers, fast paths and
     in-window miters"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *guest-address-maps*
             (cons (list ',isa ',function ,address ,size ',ranges ',when ',windows)
                   (remove-if (lambda (m) (and (eq (first m) ',isa) (eq (second m) ',function)))
                              *guest-address-maps*)))
       ',function))

  (defun guest-address-maps (isa)
    "ISA's declared address maps"
    (remove-if-not (lambda (m) (eq (first m) isa)) *guest-address-maps*))

  (defun guest-address-map-call (map form &optional env (guard t))
    "FORM, a call of MAP's function, as the header's guarded expression, or nil when its size is not a
     constant or its address is the translator's (below). ENV: ((variable . form) ...), the LET
     bindings in scope, for what a variable address reads"
    (destructuring-bind (isa fn address size ranges &optional (when t) windows) map
      (declare (ignore fn windows))
      (let* ((args (cdr form))
             (va (nth address args))
             (bytes (and size (nth size args)))
             (v (intern "VA" :isel)))
        ;; an address of the pc and the fields alone (a branch's target) is the translator's: the call stays,
        ;; and the translator runs it (frontflow.lisp)
        (when (and va (or (null size) (integerp bytes))
                   (flow-reads-state-p (sublis env va) (flow-control-names (find-control isa nil))))
          (let ((in (cons 'or (loop for (lo hi) in ranges collect `(and (<= ,lo ,v) (<= ,v ,hi)))))
                (phys (let ((x 0))
                        (dolist (r (reverse ranges) x)
                          (setq x (if (eq x 0)
                                      (subst v 'va (third r))
                                      `(if (and (<= ,(first r) ,v) (<= ,v ,(second r))) ,(subst v 'va (third r)) ,x)))))))
            (if guard
                `(let ((,v ,va))
                   (if (not (and ,@(and (not (eq when t)) (list when)) ,in
                                 ,@(and bytes (> bytes 1) (list `(= (logand ,v ,(1- bytes)) 0)))))
                       (core::raise :address-map)
                       ,phys))
                `(let ((,v ,va)) ,phys)))))))

  (defun guest-address-map-body (isa body &optional (guard t))
    "BODY (forms) with each call of ISA's declared address maps read as its guarded expression; BODY
     itself when ISA declares none or no call is rewritten. A second value: true when one was"
    (let ((maps (guest-address-maps isa)) (hit nil))
      (if (null maps)
          (values body nil)
          (labels ((walk (x env)
                     (cond ((atom x) x)
                           ((eq (car x) 'quote) x)
                           ;; a LET's bindings: each variable's form in scope after it (what an address
                           ;; read through a variable reads)
                           ((and (member (car x) '(let let*)) (listp (second x)))
                            (let ((inner env) (bs nil))
                              (dolist (b (second x))
                                (if (consp b)
                                    (let ((f (walk (second b) (if (eq (car x) 'let*) inner env))))
                                      (push (list (first b) f) bs)
                                      (push (cons (first b) (sublis inner f)) inner))
                                    (push b bs)))
                              (list* (car x) (nreverse bs) (mapcar (lambda (y) (walk y inner)) (cddr x)))))
                           (t (let* ((x (cons (walk (car x) env)
                                              (if (listp (cdr x)) (mapcar (lambda (y) (walk y env)) (cdr x)) (cdr x))))
                                     (m (and (symbolp (car x)) (find (car x) maps :key #'second)))
                                     (r (and m (guest-address-map-call m x env guard))))
                                (if r (progn (setq hit t) r) x))))))
            (let ((out (mapcar (lambda (y) (walk y nil)) body)))
              (values out hit))))))

  (defun guest-address-map-writes (isa w)
    "W (symexec's writes) without the exceptions' place's write of 0, the front's prefix (header)"
    (let* ((exc (find-exceptions isa nil))
           (place (and exc (list :place (core::exct-place exc)))))
      (if place
          (remove-if (lambda (p) (and (equal (car p) place) (eql (cdr p) 0))) w)
          w)))

  (defun guest-address-map-sampling (isa insn)
    "-> (values canon base) for the samples of INSN (VERIFY-PLANS's :canon and *VERIFY-BASE*) when ISA
     declares address maps: its body with each call its physical address (where the accesses are), and an
     address in the first range, so that the samples' addresses are ones the plans take; nil otherwise"
    (let ((maps (guest-address-maps isa)))
      (when maps
        (multiple-value-bind (canon hit) (guest-address-map-body isa (insn-canon insn) nil)
          (when hit
            (values canon (+ (first (first (fifth (or (find-if #'fourth maps) (first maps))))) #x1000)))))))

  ;; ---- RAM windows declared on DEFINE-GUEST-ADDRESS-MAP ----------------------------------------

  (defun normalize-guest-ram-window (w map-ranges map-when)
    "normalize one RAM window descriptor W against its map's RANGES and WHEN"
    (let* ((out (copy-list w))
           (has-spec (some (lambda (k) (getf out k))
                           '(:below :clear :mask :in :range :ranges :window :lo :steps)))
           (order (or (getf out :order) (if (getf out :bswap) :be :le))))
      (unless (getf out :name) (setf (getf out :name) :ram))
      (setf (getf out :order) order)
      (unless (member :align out) (setf (getf out :align) t))
      (unless (getf out :sizes) (setf (getf out :sizes) '(8 16 32)))
      (unless (member :when out) (setf (getf out :when) map-when))
      (when (and (not has-spec) map-ranges) (setf (getf out :ranges) map-ranges))
      (when (and (getf out :lo) (not (getf out :ranges)) (not (getf out :range)) (not (getf out :in)))
        (let* ((lo (getf out :lo))
               (hi (or (getf out :hi) (+ lo (getf out :size) -1)))
               (phys (or (getf out :phys) 'va)))
          (setf (getf out :ranges) (list (list lo hi phys)))))
      out))

  (defun guest-address-map-windows (isa &optional function)
    "the normalized RAM window descriptors declared on DEFINE-GUEST-ADDRESS-MAP for ISA (and FUNCTION when given)"
    (loop for m in (guest-address-maps isa)
          when (or (null function) (eq (second m) function))
            append (loop for w in (seventh m)
                         collect (normalize-guest-ram-window w (fifth m) (sixth m)))))

  (defun subst-named-sym (tree name new)
    "replace every symbol in TREE whose SYMBOL-NAME matches NAME with NEW"
    (cond ((symbolp tree) (if (string= (symbol-name tree) name) new tree))
          ((atom tree) tree)
          ((eq (car tree) 'quote) tree)
          (t (cons (subst-named-sym (car tree) name new)
                   (subst-named-sym (cdr tree) name new)))))

  (defun window-va32 (va bits)
    (if (> bits 32) `(wrap 32 ,va) va))

  (defun guest-ram-window-guard (window va &key bytes (bits 32) (align-p t) (include-when t) cpu)
    "guard predicate (in VA, a guest address form) for the in-window fast arm of WINDOW: checks :sext32,
     :window / :below / :clear / :in / :range / :ranges, optional BYTES alignment and :when"
    (let* ((va32 (window-va32 va bits))
           (clauses nil)
           (win (getf window :window))
           (below (getf window :below))
           (clear (getf window :clear))
           (mask (getf window :mask))
           (in (getf window :in))
           (range (getf window :range))
           (ranges (getf window :ranges))
           (when-g (getf window :when t)))
      (when below (push `(< ,va32 ,below) clauses))
      (when clear (push `(= (logand ,va32 ,clear) 0) clauses))
      (when in
        (let ((masked (if mask `(logand ,va32 ,mask) va32)))
          (push `(and (<= ,(first in) ,masked) (< ,masked ,(second in))) clauses)))
      (when range
        (push `(< (wrap 32 (- (logand ,va32 ,(first range)) ,(second range))) ,(third range)) clauses))
      (when ranges
        (push (if (null (cdr ranges))
                  `(and (<= ,(first (first ranges)) ,va) (<= ,va ,(second (first ranges))))
                  `(or ,@(loop for (lo hi) in ranges collect `(and (<= ,lo ,va) (<= ,va ,hi)))))
              clauses))
      (let ((main (nreverse clauses)))
        (when win
          (let ((wg `(and (<= ,(first win) ,va32) (< ,va32 ,(+ (first win) (second win))))))
            (setq main (list (if main
                                 `(or ,wg ,(if (cdr main) `(and ,@main) (car main)))
                                 wg)))))
        (when (and (getf window :sext32) (> bits 32))
          (push `(= ,va (wrap 64 (sext 32 ,va))) main))
        (when (and align-p (getf window :align t) (integerp bytes) (> bytes 1))
          (setq main (append main (list `(= (logand ,va ,(1- bytes)) 0)))))
        (when (and include-when (not (eq when-g t)))
          (push (if cpu (subst-named-sym when-g "CPU" cpu) when-g) main))
        (cond ((null main) t)
              ((null (cdr main)) (car main))
              (t `(and ,@main))))))

  (defun guest-ram-window-phys (window va &optional (bits 32))
    "physical memory offset expression (in VA) of an in-window access in WINDOW"
    (let* ((va32 (window-va32 va bits))
           (win (getf window :window))
           (phys (getf window :phys))
           (range (getf window :range))
           (mask (getf window :mask))
           (ranges (getf window :ranges))
           (main (cond (phys (subst-named-sym phys "VA" va))
                       (range `(wrap 32 (- (logand ,va32 ,(first range)) ,(second range))))
                       (mask `(logand ,va32 ,mask))
                       (ranges
                        (let ((x 0))
                          (dolist (r (reverse ranges) x)
                            (let ((p (subst-named-sym (third r) "VA" va)))
                              (setq x (if (eq x 0)
                                          p
                                          `(if (and (<= ,(first r) ,va) (<= ,va ,(second r))) ,p ,x)))))))
                       (t va32))))
      (if win
          `(if (and (<= ,(first win) ,va32) (< ,va32 ,(+ (first win) (second win)))) ,va32 ,main)
          main)))

  (defun guest-ram-window-read-expr (window n va &optional (bits 32))
    "canonical guest memory read expression of N bits in WINDOW at address VA"
    `(core:mem-read ,n ,(guest-ram-window-phys window va bits) ,(getf window :order)))

  (defun guest-ram-window-steps (window)
    "ordered DEFINE-REC-RAM-READ step list derived from normalized RAM WINDOW"
    (or (getf window :steps)
        (let ((steps nil)
              (ranges (getf window :ranges)))
          (when (getf window :sext32) (push :sext32 steps))
          (when (getf window :window) (push (cons :window (getf window :window)) steps))
          (when (getf window :below) (push (list :below (getf window :below)) steps))
          (when (getf window :clear) (push (list :clear (getf window :clear)) steps))
          (when (getf window :align t) (push :align steps))
          (when (getf window :range) (push (cons :range (getf window :range)) steps))
          (when (getf window :mask) (push (list :mask (getf window :mask)) steps))
          (when (getf window :in) (push (cons :in (getf window :in)) steps))
          (when (and ranges (not (or (getf window :range) (getf window :mask) (getf window :in)
                                     (getf window :below) (getf window :clear))))
            (when (cdr ranges)
              (error "guest-ram-window-steps: multiple :ranges (~S) need explicit :range/:mask/:steps" ranges))
            (destructuring-bind (lo hi phys) (first ranges)
              (let ((size (+ 1 (- hi lo))))
                (cond ((and (consp phys) (eq (car phys) '-) (= (length phys) 3)
                            (symbolp (second phys)) (string= (symbol-name (second phys)) "VA")
                            (eql (third phys) lo))
                       (push `(:range #xFFFFFFFF ,lo ,size) steps))
                      (t
                       (push `(:mask #xFFFFFFFF) steps)
                       (push `(:in ,lo ,(+ hi 1)) steps))))))
          (when (eq (getf window :order) :be) (push :bswap steps))
          (nreverse steps))))

  (defun guest-ram-window-step-phys (window va &optional (bits 32))
    "physical offset expression computed in K1 by the ordered recompiler steps of WINDOW"
    (let* ((va32 (window-va32 va bits))
           (cur va32))
      (dolist (st (guest-ram-window-steps window) cur)
        (cond ((and (consp st) (eq (car st) :window))
               ;; handled below via conditional around main offset if followed by main steps
               nil)
              ((and (consp st) (eq (car st) :range))
               (setq cur `(wrap 32 (- (logand ,va32 ,(second st)) ,(third st)))))
              ((and (consp st) (eq (car st) :mask))
               (setq cur `(logand ,va32 ,(second st))))))
      (let ((win (find-if (lambda (st) (and (consp st) (eq (car st) :window))) (guest-ram-window-steps window))))
        (if win
            `(if (< (wrap 32 (- ,va32 ,(second win))) ,(third win)) ,va32 ,cur)
            cur))))

  (defun prove-guest-ram-window-read (isa window n guest-expr host-expr &key assume fields (reg-width 64) slots)
    "miter verification on the in-window arm of WINDOW: prove GUEST-EXPR equals HOST-EXPR under ASSUME"
    (declare (ignore window n))
    (prove-same guest-expr host-expr :fields fields :reg-width reg-width :slots slots :assume assume :isa isa)))
