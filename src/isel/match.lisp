;;;; match.lisp - matching guest semantics against host semantics: canonical forms, unification.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Nobody writes guest-to-host rules. Both sides describe their operations
;;;; in the core vocabulary (docs/isel.md); this file has what every pair of
;;;; ISAs uses to find, for a guest instruction, a host operation with the
;;;; same meaning, and how its operands map. A pair's front-end
;;;; (src/isel/<guest><host>.lisp) applies it to its two ISAs.
;;;;
;;;; 1. CANON: the semantics with the area's own macros expanded (the core
;;;;    vocabulary and CL forms stay as written: they are the common
;;;;    language), (gpr r) as the operand (:reg r), declarations dropped.
;;;; 2. LIFT-IMMEDIATES: inside a VMAP, a subform that uses an instruction
;;;;    field but no lane variable (an immediate, such as (sext 10 i10)) is
;;;;    made an extra lane operand, splatted: a guest immediate becomes a
;;;;    host constant vector operand.
;;;; 3. UNIFY: the host operation's lane body is a pattern whose variables
;;;;    are its operands; they must bind to the guest lane variables. Operand
;;;;    order falls out of the binding (rb - ra is (sub b a)).
;;;;
;;;; Whole-register logic, (logand (gpr ra) (gpr rb)), is the same lane-wise
;;;; at any lane width: BITWISE-AS-LANES writes it as a 32-bit vmap.
;;;;
;;;; A host result that is undefined for some input never matches: a defined
;;;; guest result cannot be translated into an undefined one.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun declare-form-p (x) (and (consp x) (eq (car x) 'declare)))

  (defvar *vocabulary-macros* nil
    "names of area macros that count as core vocabulary (core candidates a
     pair's front-end adds): CANON keeps them as written")

  (defun area-macro-p (sym)
    "a macro of a description area: neither CL nor the core vocabulary"
    (and (symbolp sym) (macro-function sym)
         (not (member (symbol-name sym) *vocabulary-macros* :test #'string=))
         (let ((p (symbol-package sym)))
           (and p (not (member (package-name p) '("COMMON-LISP" "CORE") :test #'string=))))))

  ;; ---- the normalized forms (docs/norm.md, "How isel ... read the forms") ----
  ;; With the ISA in scope (*ISA-CONTEXT*: INSN-CANON binds it), the core's
  ;; register forms become places of their own: a GPR (:reg n), another
  ;; file's register (:rf F n) or (:rf F), a flags field (:flag F f [i]) so
  ;; that liveness is per field; a view's register (DEFREGS :alias, :join)
  ;; the bits of the files it names, so a view and its files are one place; the forms that only read the state (the
  ;; model forms, memory in the ISA's order, pc-relative values) are
  ;; expanded, and so is BRANCH-TO: the writes of the control's places
  ;; (npc, or nnpc and taken) that a conditional branch merges like any
  ;; other place; RAISE, NULLIFY, SET-REG-LOAD and END-BLOCK stay as
  ;; written, effects to symexec.

  (defparameter *canon-expand*
    '("MODEL-CASE" "FEATURE-CASE" "MODEL-VALUE" "MODEL-HAS" "BUILD-CASE" "BUILD-HAS" "BUILD-VALUE"
      "MEM" "SET-MEM" "EA" "MEM-ORDER" "INSN-PC" "PC-REL" "LINK-ADDRESS" "SET-REG-EXT"
      "SET-REG-FIELD" "BRANCH-TO" "SET-REG-LOAD"
      ;; arithmetic helpers no host tile names yet: their definitions
      "MULH" "AS-INT")
    "core forms CANON expands (those that depend on it, for the ISA in scope)")

  (defun core-form-p (form name)
    (and (consp form) (symbolp (car form))
         (eq (symbol-package (car form)) (find-package :core))
         (string= (symbol-name (car form)) name)))

  (defun canon-file (file)
    "the register file FILE of the ISA in scope, or nil without one"
    (and *isa-context* (regs-file *isa-context* file nil)))

  (defun canon-reg (file n)
    (let ((f (canon-file file)))
      (cond ((and n (or (and f (eq (rf-role f) :gpr))
                        (and (null f) (string= (symbol-name file) "GPR"))))
             (list :reg (canon n)))
            (n (list :rf file (canon n)))
            (t (list :rf file)))))

  (defvar *canon-place-bits* nil
    "the width of the register file whose register takes the value CANON reads, or nil outside one")

  (defun lane-body-pure-p (x)
    "does the canonical lane body X write no state, raise nothing and read no memory? Run for a lane
     its instruction does not have, it then computes a value and nothing else"
    (cond ((atom x) t)
          ((eq (car x) 'quote) t)
          ((and (symbolp (car x))
                (or (member (symbol-name (car x))
                            '("SETF" "SETQ" "INCF" "DECF" "RAISE" "NULLIFY" "END-BLOCK" "SET-REG-LOAD")
                            :test #'string=)
                    (search "MEM" (symbol-name (car x)))))
           nil)
          (t (every #'lane-body-pure-p x))))

  ;; A lane that sets a sticky bit (A64's FPSR.QC where it saturates) writes one place a constant where
  ;; its test holds. Each lane writes the same, and no lane reads that place, so the map's writes are
  ;; one: the place set where some lane's test holds. LANE-STICKY-SPLIT takes a canonical lane body
  ;; apart so: its value with the writes left out, and a lane of 0 or 1, 1 where it writes.

  (defun lane-sticky-write (x bound)
    "(setf P k) when X writes the constant k to the place P, as (setf P k) or (let ((g k)) (setf P g)),
     and P names no variable of BOUND; else nil"
    (flet ((place-p (p) (and (consp p) (not (mentions-p p bound)))))
      (cond ((and (consp x) (eq (car x) 'setf) (= (length x) 3) (integerp (third x)) (place-p (second x)))
             x)
            ((and (consp x) (eq (car x) 'let) (= (length x) 3) (consp (second x)) (null (cdr (second x)))
                  (consp (first (second x))) (= (length (first (second x))) 2)
                  (integerp (second (first (second x))))
                  (consp (third x)) (eq (car (third x)) 'setf) (= (length (third x)) 3)
                  (eq (third (third x)) (first (first (second x)))) (place-p (second (third x))))
             (list 'setf (second (third x)) (second (first (second x)))))
            (t nil))))

  (defun lane-sticky-split (body var)
    "BODY, a canonical lane body of the lane variable VAR, whose writes are each the same sticky write
     (LANE-STICKY-WRITE) under a test of values, read by no value or test:
     -> (values its value, its flag (0 or 1) and the write); nil for another body"
    (let ((write nil))
      (labels ((fail () (return-from lane-sticky-split nil))
               (any (fs)
                 (let ((fs (remove 0 fs)))
                   (cond ((null fs) 0) ((null (cdr fs)) (car fs)) (t (cons 'logior fs)))))
               ;; X -> (values its value, its flag), BOUND the variables bound around it
               (split (x bound)
                 (cond ((lane-body-pure-p x) (values x 0))
                       ((member (car x) '(let let*))
                        (let ((names (mapcar (lambda (b) (if (consp b) (first b) b)) (second x)))
                              (binds nil) (flags nil) (seen bound))
                          ;; the flag reads every init's name at once: no name bound twice
                          (unless (= (length names) (length (remove-duplicates names))) (fail))
                          (dolist (b (second x))
                            (if (consp b)
                                (multiple-value-bind (v f) (split (second b) (if (eq (car x) 'let*) seen bound))
                                  ;; a LET's inits read the names outside it
                                  (when (and (eq (car x) 'let) (mentions-p f names)) (fail))
                                  (push (list (first b) v) binds)
                                  (push f flags))
                                (push b binds))
                            (push (if (consp b) (first b) b) seen))
                          (multiple-value-bind (v f) (split-forms (cddr x) (append names bound))
                            (let ((f (any (cons f (reverse flags)))))
                              (values (list* (car x) (reverse binds) v)
                                      (if (eql f 0) 0 (list (car x) (reverse binds) f)))))))
                       ((eq (car x) 'progn)
                        (multiple-value-bind (v f) (split-forms (cdr x) bound)
                          (values (if (cdr v) (cons 'progn v) (car v)) f)))
                       ;; the write where a test holds
                       ((and (eq (car x) 'when) (= (length x) 3) (lane-body-pure-p (second x))
                             (lane-sticky-write (third x) (cons var bound)))
                        (let ((w (lane-sticky-write (third x) (cons var bound))))
                          (when (and write (not (equal w write))) (fail))
                          (setq write w)
                          (values nil (list 'b2i (second x)))))
                       ((and (eq (car x) 'if) (= (length x) 4) (lane-body-pure-p (second x)))
                        (multiple-value-bind (a fa) (split (third x) bound)
                          (multiple-value-bind (b fb) (split (fourth x) bound)
                            (values (list 'if (second x) a b)
                                    (if (and (eql fa 0) (eql fb 0)) 0 (list 'if (second x) fa fb))))))
                       ;; a function of core's or Lisp's: its arguments, each run, in any order (no value
                       ;; reads the place)
                       ((and (symbolp (car x))
                             (not (member (car x) '(quote function lambda setf setq when unless cond case and or)))
                             (member (symbol-package (car x)) (list (find-package :cl) (find-package :core))))
                        (let ((args nil) (flags nil))
                          (dolist (a (cdr x))
                            (multiple-value-bind (v f) (split a bound) (push v args) (push f flags)))
                          (values (cons (car x) (reverse args)) (any (reverse flags)))))
                       (t (fail))))
               ;; forms run in order, those before the last for their writes: -> (values the forms kept, flag)
               (split-forms (forms bound)
                 (let ((vals nil) (flags nil))
                   (loop for (x . more) on forms
                         do (multiple-value-bind (v f) (split x bound)
                              (push f flags)
                              (when (or (null more) (consp v)) (push v vals))))
                   (values (reverse vals) (any (reverse flags))))))
        (multiple-value-bind (v f) (split body nil)
          (when (and write (not (eql f 0)))
            ;; the state the write names (its leaves: (:slot fpsr) ...), which no value or test may read
            (let ((leaves nil))
              (labels ((walk (y) (when (consp y) (if (keywordp (car y)) (push y leaves) (mapc #'walk y))))
                       (has (y l) (or (equal y l) (and (consp y) (not (eq (car y) 'quote))
                                                       (some (lambda (z) (has z l)) y)))))
                (walk (second write))
                (unless (some (lambda (l) (or (has v l) (has f l))) leaves)
                  (values v f write)))))))))

  (defun canon-vlanes-le (w n var body)
    "(vlanes-le W N (VAR) BODY), BODY canonical, as isel reads it: a map over the vector of the lanes'
     indices where its lanes fill 128 bits, or where they fill fewer of a 128-bit register and BODY only
     computes a value (the low bits of that map); else the form itself"
    (let ((iota 0))
      (cond ((and (= (* w n) 128) (core-vocabulary-p body))
             (dotimes (k n) (setq iota (logior iota (ash k (* w k)))))
             (list 'vmap w (list 'lambda (list var) body) iota))
            ((and (eql *canon-place-bits* 128) (zerop (mod 128 w)) (< 0 (* w n) 128)
                  (core-vocabulary-p body) (lane-body-pure-p body))
             (dotimes (k (floor 128 w)) (setq iota (logior iota (ash k (* w k)))))
             (list 'wrap (* w n) (list 'vmap w (list 'lambda (list var) body) iota)))
            (t (list 'core::vlanes-le w n (list var) body)))))

  (defun canon-norm (form)
    "FORM, one of the core's normalized forms, as isel reads it; or :none"
    (let ((op (and (consp form) (symbolp (car form))
                   (eq (symbol-package (car form)) (find-package :core))
                   (symbol-name (car form)))))
      (cond
        ((null op) :none)
        ;; a view (DEFREGS :alias, :join) is the bits of the files it names: one place with them
        ((and (member op '("REG" "REG0" "SET-REG") :test #'string=)
              (let ((f (canon-file (second form)))) (and f (core::rf-view-p f))))
         (canon (macroexpand-1 form *canon-env*)))
        ((string= op "REG") (canon-reg (second form) (third form)))
        ((string= op "REG0")
         (let ((n (canon (third form))))
           (list 'if (list '= n 0) 0 (canon-reg (second form) n))))
        ((string= op "SET-REG")
         (let* ((file (second form)) (one (null (cdddr form)))
                (n (if one nil (canon (third form))))
                (f (canon-file file))
                (v (let ((*canon-place-bits* (and f (let ((bits (core::static-value (core::rf-width f) nil)))
                                                      (and (integerp bits) bits)))))
                     (canon (if one (third form) (fourth form)))))
                (w (list 'setf (canon-reg file n) v)))
           (if (and f (rf-zero f) n)
               (list 'unless (list '= n (rf-zero f)) w)
               w)))
        ((string= op "REG-FIELD")
         (list* :flag (second form) (third form) (mapcar #'canon (cdddr form))))
        ((string= op "SET-REG-FIELDS")
         ;; every value is read before any field is written
         (let ((binds nil) (sets nil))
           (loop for (spec v) on (cddr form) by #'cddr
                 do (let ((g (gensym "F")))
                      (push (list g (canon v)) binds)
                      (push (if (consp spec)
                                (list* :flag (second form) (first spec) (mapcar #'canon (rest spec)))
                                (list :flag (second form) spec))
                            sets)
                      (push g sets)))
           (list 'let (reverse binds) (cons 'setf (reverse sets)))))
        ((string= op "MODEL-CHOICE") (canon (second form)))
        ((string= op "LANE-BE")
         (destructuring-bind (w v i &optional (total 128)) (cdr form)
           (let ((top (1- (floor total w))) (i (canon i)))
             (list 'lane-le w (canon v) (if (integerp i) (- top i) (list '- top i))))))
        ;; lanes made from their index: a map over the vector holding each
        ;; lane's index, so that lane i of the result is the body at i; only
        ;; for a body in the core vocabulary once canonical: an ISA's macro
        ;; that spells core forms (the SPU's lane-mask) is put in, while a
        ;; state read one makes (the R5900's (vf r l) of VU0) stays inside the form
        ((and (string= op "VLANES-BE") (integerp (second form)) (consp (third form))
              (= (length (third form)) 1) (null (cddddr form)) (core-vocabulary-p (canon (fourth form))))
         (let* ((w (second form)) (n (floor 128 w)) (iota 0))
           (dotimes (k n) (setq iota (logior iota (ash k (* w (- n 1 k))))))
           (list 'vmap w (list 'lambda (third form) (canon (fourth form))) iota)))
        ;; lanes that set a sticky bit where a test holds (LANE-STICKY-SPLIT): the map of their values,
        ;; and the bit set where a lane of the map of their tests is not 0
        ((and (string= op "VLANES-LE") (integerp (second form)) (integerp (third form))
              (consp (fourth form)) (= (length (fourth form)) 1) (symbolp (first (fourth form)))
              (let ((b (canon (fifth form))))
                (and (core-vocabulary-p b) (not (lane-body-pure-p b)) (lane-sticky-split b (first (fourth form))))))
         (destructuring-bind (w n (var) body) (cdr form)
           (declare (ignore body))
           (multiple-value-bind (v f write) (lane-sticky-split (canon (fifth form)) var)
             (list 'progn
                   (list 'when (list '/= (canon-vlanes-le w n var f) 0) write)
                   (canon-vlanes-le w n var v)))))
        ((and (string= op "VLANES-LE") (integerp (second form)) (integerp (third form))
              (= (* (second form) (third form)) 128) (consp (fourth form)) (= (length (fourth form)) 1)
              (core-vocabulary-p (canon (fifth form))))
         (let* ((w (second form)) (iota 0))
           (dotimes (k (third form)) (setq iota (logior iota (ash k (* w k)))))
           (list 'vmap w (list 'lambda (fourth form) (canon (fifth form))) iota)))
        ;; fewer lanes than the 128-bit register they are written to holds (A64's
        ;; 64-bit arrangements): the low bits of the whole map, as the body
        ;; only computes a value (LANE-BODY-PURE-P), which the WRAP drops for
        ;; the lanes past the last; the cover then has a lane map to take
        ((and (string= op "VLANES-LE") (eql *canon-place-bits* 128)
              (integerp (second form)) (integerp (third form))
              (zerop (mod 128 (second form))) (< 0 (* (second form) (third form)) 128)
              (consp (fourth form)) (= (length (fourth form)) 1)
              (core-vocabulary-p (canon (fifth form))) (lane-body-pure-p (canon (fifth form))))
         (let* ((w (second form)) (iota 0))
           (dotimes (k (floor 128 w)) (setq iota (logior iota (ash k (* w k)))))
           (list 'wrap (* w (third form))
                 (list 'vmap w (list 'lambda (fourth form) (canon (fifth form))) iota))))
        ((string= op "SET-LANE-BE")
         (destructuring-bind (w v i x &optional (total 128)) (cdr form)
           (let ((top (1- (floor total w))) (i (canon i)))
             (list 'set-lane-le w (canon v) (if (integerp i) (- top i) (list '- top i)) (canon x)))))
        ;; an access in a byte order: the core memory's big-endian access,
        ;; swapped for :le (what MEM-READ expands to on that layout)
        ((and (string= op "MEM-READ") (fourth form))
         (let* ((n (second form)) (r (list 'mem-read n (canon (third form)))))
           (if (core::mem-swap-p n (fourth form) nil) (list 'bswap n r) r)))
        ((and (string= op "MEM-WRITE") (fifth form))
         (let ((n (second form)) (v (canon (fourth form))))
           (list 'mem-write n (canon (third form))
                 (if (core::mem-swap-p n (fifth form) nil) (list 'bswap n (list 'wrap n v)) v))))
        ;; declared secondary memory spaces (DEFMEM :space): canonicalized to
        ;; little-endian WMEM-READ/WMEM-WRITE (wide space) or SMEM-READ/SMEM-WRITE
        ;; (per-state wrapping space), byte-swapped when the guest order is :be
        ((string= op "WMEM-READ")
         (let* ((n (second form))
                (o (if (fourth form) (core::mem-order-key (fourth form) nil) :le))
                (r (list 'wmem-read n (canon (third form)))))
           (if (and (> n 8) (eq o :be)) (list 'bswap n r) r)))
        ((string= op "WMEM-WRITE")
         (let* ((n (second form)) (v (canon (fourth form)))
                (o (if (fifth form) (core::mem-order-key (fifth form) nil) :le)))
           (list 'wmem-write n (canon (third form))
                 (if (and (> n 8) (eq o :be)) (list 'bswap n (list 'wrap n v)) v))))
        ((and (string= op "SMEM-READ") (not (integerp (second form))))
         (let* ((bits (third form)) (n (fourth form))
                (o (if (sixth form) (core::mem-order-key (sixth form) nil) :le))
                (r (list 'smem-read n (canon (fifth form)) bits)))
           (if (and (> n 8) (eq o :be)) (list 'bswap n r) r)))
        ((and (string= op "SMEM-WRITE") (not (integerp (second form))))
         (let* ((bits (third form)) (n (fourth form)) (v (canon (sixth form)))
                (o (if (seventh form) (core::mem-order-key (seventh form) nil) :le)))
           (list 'smem-write n (canon (fifth form))
                 (if (and (> n 8) (eq o :be)) (list 'bswap n (list 'wrap n v)) v)
                 bits)))
        ((member op *canon-expand* :test #'string=) (canon (macroexpand-1 form *canon-env*)))
        (t :none))))

  (defvar *insn-canon-memo* nil
    "INSN-CANON's bodies by instruction (an EQ hash table, or nil: none kept), bound by a pair whose
     code reads them without changing them (alphaalpha.lisp): each call gives the same body, with the
     names a macro's expansion made (GENSYM) the same each time")

  (defvar *canon-expand-calls* nil
    "true: CANON reads a call of a function that has an expansion (its symbol's :EXPANSION, a macro of
     the call's arguments after the state: A64's FP functions, src/isa/a64/fp.lisp) as that expansion,
     so that a guest's front sees the forms of core the function computes with and the state it
     writes, where the interpreter calls it. A pair's front binds it (GUEST-EFFECTS); a host's tiles
     read the calls (src/isel/a64vec.lisp inlines them itself)")

  (defvar *insn-canon-expanded-memo* nil
    "INSN-CANON's bodies by instruction under *CANON-EXPAND-CALLS*, as *INSN-CANON-MEMO* keeps the others")

  (defmacro with-insn-canon-memo (&body body)
    "BODY with INSN-CANON's bodies kept (*INSN-CANON-MEMO*), in the table of a WITH-INSN-CANON-MEMO
     around it if there is one"
    `(let ((*insn-canon-memo* (or *insn-canon-memo* (make-hash-table :test 'eq)))
           (*insn-canon-expanded-memo* (or *insn-canon-expanded-memo* (make-hash-table :test 'eq))))
       ,@body))

  (defun insn-canon (insn)
    "INSN's semantics as isel reads them: CANON with its ISA in scope (kept in *INSN-CANON-MEMO*, or
     under *CANON-EXPAND-CALLS* in *INSN-CANON-EXPANDED-MEMO*)"
    (let ((memo (if *canon-expand-calls* *insn-canon-expanded-memo* *insn-canon-memo*)))
      (if memo
          (multiple-value-bind (body kept) (gethash insn memo)
            (if kept body (setf (gethash insn memo) (insn-canon-1 insn))))
          (insn-canon-1 insn))))

  (defun insn-canon-1 (insn)
    "INSN-CANON, without the memo"
    (let ((*isa-context* (insn-isa insn)))
      (canon-insn-word insn (mapcar #'canon (insn-body insn)))))

  ;; ---- the instruction word as its encoding ----------------------------------
  ;; A body may read the word INSN itself (A64's AdvSIMDExpandImm reads op, cmode and abc:defgh by
  ;; their places in the word, as the Sail does, because the shifts by immediate share it). The
  ;; decoder took the word only where its fixed bits match (core/isa.lisp: MASK and MATCH), and binds
  ;; each field to its bits, so each bit of the word that the encoding names is a constant or a bit of
  ;; a field. CANON-INSN-WORD writes each read of such bits so: a test on them is then a test on the
  ;; fields, decided when the instruction is translated (STATIC-P), and a proof reads the fields. A
  ;; bit that the encoding does not decode (. or -) stays a read of INSN.

  (defun insn-word-bits (insn)
    "a vector, for each bit k of INSN's ISA width: 0 or 1 (a fixed bit), (field . j) (bit j of a
     field), or nil (a bit not decoded)"
    (let* ((width (core::isa-width (find-isa (insn-isa insn))))
           (v (make-array width :initial-element nil)))
      (dotimes (k width)
        (when (logbitp k (insn-mask insn)) (setf (aref v k) (if (logbitp k (insn-match insn)) 1 0))))
      (dolist (f (insn-fields insn) v)
        (loop for j below (third f) for k = (+ (second f) j)
              when (< k width) do (setf (aref v k) (cons (first f) j))))))

  (defun insn-word-field-width (insn field)
    (third (assoc field (insn-fields insn))))

  (defun insn-word-piece (insn bits pos width)
    "the value of WIDTH bits of the word from POS, as constants and fields (BITS: INSN-WORD-BITS),
     or nil when one of them is not decoded"
    (when (and (>= pos 0) (<= (+ pos width) (length bits)))
      (let ((const 0) (terms nil) (j 0))
        (loop while (< j width)
              do (let ((b (aref bits (+ pos j))))
                   (cond ((null b) (return-from insn-word-piece nil))
                         ((integerp b) (setq const (logior const (ash b j))) (incf j))
                         (t ;; a run of consecutive bits of one field
                          (let ((n 1))
                            (loop while (and (< (+ j n) width)
                                             (let ((c (aref bits (+ pos j n))))
                                               (and (consp c) (eq (car c) (car b)) (= (cdr c) (+ (cdr b) n)))))
                                  do (incf n))
                            (let* ((f (car b))
                                   (x (cond ((and (= (cdr b) 0) (= n (insn-word-field-width insn f))) f)
                                            ((= n 1) (list 'bit-at f (cdr b)))
                                            (t (list 'bit-field f (cdr b) n)))))
                              (push (if (= j 0) x (list 'ash x j)) terms))
                            (incf j n))))))
        (let ((terms (nreverse terms)))
          (cond ((null terms) const)
                ((and (= const 0) (null (cdr terms))) (first terms))
                ((= const 0) (cons 'logior terms))
                (t (list* 'logior const terms)))))))

  (defun insn-word-rebinds-p (form)
    "does FORM bind the name INSN again (a LET, a lambda list, a lane map's binding list), or bind a
     variable by a form CANON-INSN-WORD does not rename in (a DO, a DOLIST, a LOOP ...)?"
    (cond ((atom form) nil)
          ((eq (car form) 'quote) nil)
          ((member (car form) '(do do* dolist loop destructuring-bind flet labels macrolet symbol-macrolet
                                prog prog* progv))
           t)
          ((and (member (car form) '(let let*)) (consp (cdr form)) (listp (second form))
                (some (lambda (b) (eq (if (consp b) (car b) b) 'insn)) (second form)))
           t)
          ((and (member (car form) '(lambda multiple-value-bind)) (consp (cdr form)) (listp (second form))
                (member 'insn (second form)))
           t)
          ((and (eq (car form) 'dotimes) (consp (cdr form)) (consp (second form)) (eq (car (second form)) 'insn)) t)
          ((and (sx-lane-binder-position form) (equal (nth (1+ (sx-lane-binder-position form)) form) '(insn))) t)
          (t (loop for x on form
                   thereis (and (consp x) (insn-word-rebinds-p (car x)))))))

  (defun canon-insn-word (insn forms)
    "FORMS (INSN's canonical body) with each read of the word INSN written as the constants and
     fields its encoding gives: (bit-at insn k), (bit-field insn p w), (ldb (byte w p) insn), and INSN
     alone where each bit is decoded; FORMS as they are where none reads it or one binds the name again.
     A variable of the body named as a field (A64's lane variable E beside the field e of MOVI) is named
     afresh where it is bound, so that a field put in its scope stays the field"
    (if (or (not (mentions-p forms '(insn))) (insn-word-rebinds-p forms))
        forms
        (let* ((bits (insn-word-bits insn))
               (whole (insn-word-piece insn bits 0 (length bits)))
               (fields (mapcar #'first (insn-fields insn)))
               ;; a form met again in the body's DAG, outside any renaming: its one result
               (seen (make-hash-table :test 'eq)))
          (labels ((fresh (vars ren)
                     (dolist (v vars ren)
                       (when (and (symbolp v) (member v fields))
                         (push (cons v (make-symbol (symbol-name v))) ren))))
                   (rn (v ren) (let ((r (and (symbolp v) (assoc v ren)))) (if r (cdr r) v)))
                   (walk-all (xs ren) (mapcar (lambda (y) (walk y ren)) xs))
                   (walk (x ren)
                     (if (and (null ren) (consp x))
                         (multiple-value-bind (y hit) (gethash x seen)
                           (if hit y (setf (gethash x seen) (walk-1 x ren))))
                         (walk-1 x ren)))
                   (walk-1 (x ren)
                     (cond ((eq x 'insn) (or whole x))
                           ((symbolp x) (rn x ren))
                           ((atom x) x)
                           ((eq (car x) 'quote) x)
                           ((not (null (cdr (last x)))) x)
                           ((and (eq (car x) 'bit-at) (= (length x) 3) (eq (second x) 'insn) (integerp (third x)))
                            (or (insn-word-piece insn bits (third x) 1) x))
                           ((and (eq (car x) 'bit-field) (= (length x) 4) (eq (second x) 'insn)
                                 (integerp (third x)) (integerp (fourth x)))
                            (or (insn-word-piece insn bits (third x) (fourth x)) x))
                           ((and (eq (car x) 'ldb) (= (length x) 3) (eq (third x) 'insn)
                                 (consp (second x)) (eq (car (second x)) 'byte)
                                 (integerp (second (second x))) (integerp (third (second x))))
                            (or (insn-word-piece insn bits (third (second x)) (second (second x))) x))
                           ((and (member (car x) '(let let*)) (consp (cdr x)) (listp (second x)))
                            (let ((inner ren) (bs nil))
                              (dolist (b (second x))
                                (let* ((v (if (consp b) (car b) b))
                                       (init (and (consp b) (walk (second b) (if (eq (car x) 'let*) inner ren)))))
                                  (setq inner (fresh (list v) inner))
                                  (push (if (consp b) (list (rn v inner) init) (rn v inner)) bs)))
                              (list* (car x) (nreverse bs) (walk-all (cddr x) inner))))
                           ((and (eq (car x) 'lambda) (consp (cdr x)) (listp (second x)))
                            (let ((inner (fresh (second x) ren)))
                              (list* 'lambda (mapcar (lambda (v) (rn v inner)) (second x)) (walk-all (cddr x) inner))))
                           ((and (eq (car x) 'multiple-value-bind) (consp (cdr x)) (listp (second x)) (consp (cddr x)))
                            (let ((inner (fresh (second x) ren)))
                              (list* (car x) (mapcar (lambda (v) (rn v inner)) (second x)) (walk (third x) ren)
                                     (walk-all (cdddr x) inner))))
                           ((and (eq (car x) 'dotimes) (consp (cdr x)) (consp (second x)))
                            (let* ((spec (second x)) (inner (fresh (list (first spec)) ren)))
                              (list* 'dotimes
                                     (list* (rn (first spec) inner) (walk (second spec) ren) (walk-all (cddr spec) inner))
                                     (walk-all (cddr x) inner))))
                           ((sx-lane-binder-position x)
                            (let* ((k (sx-lane-binder-position x))
                                   (var (first (nth (1+ k) x)))
                                   (inner (fresh (list var) ren)))
                              (cons (car x)
                                    (loop for a in (cdr x) for j from 0
                                          collect (cond ((= j k) (list (rn var inner)))
                                                        ((> j k) (walk a inner))
                                                        (t (walk a ren)))))))
                           (t (cons (if (consp (car x)) (walk (car x) ren) (car x)) (walk-all (cdr x) ren))))))
            (walk-all forms nil)))))

  (defun sign-bit-primitive-p (sym)
    "core's float sign-bit primitives (fneg fabs fcopysign, docs/float.md):
     exact bit operations, which CANON spells as such"
    (and (symbolp sym) (eq (symbol-package sym) (find-package "CORE"))
         (member (symbol-name sym) '("FNEG" "FABS" "FCOPYSIGN") :test #'string=)))

  (defun sign-bit-form (form)
    "a sign-bit primitive as the bit operation it is: fabs a (wrap n a), fneg
     a (logxor a 2^n), -|a| (logior a 2^n); n the sign bit's position"
    (let* ((name (symbol-name (car form)))
           (n (float-sign-bit (second form)))
           (a (third form)))
      (cond ((string= name "FABS") `(wrap ,n ,a))
            ((and (string= name "FNEG") (consp a) (sign-bit-primitive-p (car a))
                  (string= (symbol-name (car a)) "FABS") (eq (second a) (second form)))
             `(logior ,(third a) ,(ash 1 n)))
            ((string= name "FNEG") `(logxor ,a ,(ash 1 n)))
            (t (macroexpand-1 form)))))

  (defun core-vocabulary-p (x)
    "is every operator X calls Common Lisp's, core's or isel's (a leaf such
     as (:reg r) counts as one), so that X says all it reads? An ISA's macro
     may read state no leaf names"
    (cond ((atom x) t)
          ((keywordp (car x)) t)
          ((eq (car x) 'quote) t)
          ((and (eq (car x) 'lambda) (consp (cdr x))) (every #'core-vocabulary-p (cddr x)))
          ;; the special forms whose lists are no calls: bindings, clauses
          ((and (member (car x) '(let let*)) (consp (cdr x)) (listp (second x)))
           (and (every (lambda (b) (or (atom b) (core-vocabulary-p (second b)))) (second x))
                (every #'core-vocabulary-p (cddr x))))
          ((eq (car x) 'cond)
           (every (lambda (c) (and (listp c) (every #'core-vocabulary-p c))) (cdr x)))
          ((eq (car x) 'case)
           (and (core-vocabulary-p (second x))
                (every (lambda (c) (and (consp c) (every #'core-vocabulary-p (cdr c)))) (cddr x))))
          ((and (symbolp (car x))
                (member (symbol-package (car x)) (list (find-package :cl) (find-package :core) (find-package :isel))))
           (every #'core-vocabulary-p (cdr x)))
          (t nil)))

  (defun canon (form)
    (if (and (consp form) (member (car form) '(let let*)) (listp (second form)))
        ;; a binding is not a form: (let ((ea ...)) ...) binds a variable that
        ;; may share a name with a core form
        (list* (car form)
               (mapcar (lambda (b) (if (consp b) (list (first b) (canon (second b))) b)) (second form))
               (mapcar #'canon (cddr form)))
        (let ((norm (canon-norm form)))
          (if (eq norm :none) (canon-1 form) norm))))

  ;; A MACROLET in a body (the PDP-11's WITH-OPERAND, which tells the
  ;; forms inside which specifier field an operand's location comes from)
  ;; is read as its body, the macros in it expanded in an environment with
  ;; the local macros (*CANON-ENV*): what the transpiler expands them in.
  (defvar *canon-macrolets* nil "the MACROLET definitions around the form CANON reads, outermost first")
  (defvar *canon-env* nil "the macro environment of those definitions, or nil")

  (defmacro %canon-env (&environment e) `',e)

  (defun canon-env (defs)
    "the macro environment of the MACROLET definition lists DEFS, outermost first"
    (eval (reduce (lambda (d inner) `(macrolet ,d ,inner)) defs
                  :from-end t :initial-value '(%canon-env))))

  (defun local-macro-p (sym)
    (some (lambda (d) (assoc sym d)) *canon-macrolets*))

  (defun canon-1 (form)
    (cond ((atom form) form)
          ((eq (car form) 'quote) form)
          ((eq (car form) 'macrolet)
           (let* ((*canon-macrolets* (append *canon-macrolets* (list (second form))))
                  (*canon-env* (canon-env *canon-macrolets*)))
             (cons 'progn (mapcar #'canon (remove-if #'declare-form-p (cddr form))))))
          ((and (symbolp (car form)) (string= (symbol-name (car form)) "GPR"))
           (list :reg (canon (second form))))
          ((or (area-macro-p (car form)) (local-macro-p (car form)))
           (canon (macroexpand-1 form *canon-env*)))
          ((sign-bit-primitive-p (car form)) (canon (sign-bit-form form)))
          ;; a call of a function with an expansion, its state argument left out (*CANON-EXPAND-CALLS*)
          ((and *canon-expand-calls* (symbolp (car form)) (get (car form) :expansion))
           (canon (macroexpand-1 (cons (get (car form) :expansion) (cddr form)) *canon-env*)))
          ((eq (car form) 'lambda)
           (list* 'lambda (second form)
                  (mapcar #'canon (remove-if #'declare-form-p (cddr form)))))
          ((symbolp (car form)) (cons (car form) (mapcar #'canon (cdr form))))
          (t (mapcar #'canon form))))

  ;; ---- normalisation: one spelling for equal values ----------------------
  ;; Under (wrap w ...) through + - * and the logic operations only the low w
  ;; bits of each operand count, so an inner (wrap v x) with v > w or
  ;; (sext v x) with v >= w is just x; (sext n (wrap m x)) and (sext n (sext m x)) with m >= n
  ;; are (sext n x).
  (defun strip-mod (x w)
    (cond ((atom x) x)
          ;; a wider wrap, or a sext at least as wide, cannot change the low w
          ;; bits; a wrap of the same width is kept: it marks where a value
          ;; becomes a register value
          ((and (eq (car x) 'wrap) (integerp (second x)) (> (second x) w))
           (strip-mod (third x) w))
          ((and (eq (car x) 'sext) (integerp (second x)) (>= (second x) w))
           (strip-mod (third x) w))
          ((member (car x) '(+ - * logand logior logxor lognot))
           (cons (car x) (mapcar (lambda (y) (strip-mod y w)) (cdr x))))
          ((and (eq (car x) 'ash) (integerp (third x)) (>= (third x) 0))
           (list 'ash (strip-mod (second x) w) (third x)))
          (t x)))

  (defun ash-of-wide-p (x n)
    "is X (ash (wrap m y) k) or (ash (sext m y) k), m >= N, k a count no value of which is negative (a number,
     or a value UWIDTH bounds: a field, a masked register)? Its low N bits are (ash y k)'s"
    (and (consp x) (eq (car x) 'ash) (= (length x) 3)
         (consp (second x)) (member (car (second x)) '(wrap sext)) (= (length (second x)) 3)
         (integerp (second (second x))) (>= (second (second x)) n)
         (let ((k (third x)))
           (cond ((integerp k) (>= k 0))
                 ;; a field: unsigned
                 ((and (symbolp k) (assoc k *field-widths*)) t)
                 (t (and (uwidth k) t))))))

  (defun ash-wide-fold (x)
    "X with each (wrap n (ash (wrap m y) k)) or (sext n ...) of ASH-OF-WIDE-P (m >= n, k never negative) as
     (wrap n (ash y k)): the low n bits of a left shift read only the low n bits of what it shifts. Not a
     SIMP rule: a host with no narrow shift reads the operand's width from the inner wrap (the CDC 6600's,
     the 6502's ASL), so the cover takes this spelling beside X and keeps the cheaper plan (COVER-STRATEGY)"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (member (car x) '(wrap sext)) (= (length x) 3) (integerp (second x))
                (ash-of-wide-p (third x) (second x)))
           (list (car x) (second x) (list 'ash (ash-wide-fold (third (second (third x)))) (third (third x)))))
          (t (cons (car x) (mapcar #'ash-wide-fold (cdr x))))))

  (defvar *uwidth-leaf* nil
    "a function (x) -> n when the leaf X is known to lie in [0, 2^n) (a
     64-bit guest register (:reg r), say), or nil")

  (defvar *sized-forms* (list 'bswap 'bitrev 'mem-read 'wmem-read 'smem-read)
    "forms (f n ...) whose value is an N-bit unsigned value; a pair's
     front-end adds its host's memory reads")

  (defparameter *memo-limit* 131072
    "the most answers a search's memo of one function of forms (UWIDTH's, STATIC-P's, SIMP's) keeps: the
     cover makes forms of its own all the time (a tile's operands bound, a value put in), so a memo that
     kept every one until the search ends would keep them all (the cons container of a VU upper with a
     broadcast was full). A memo at the limit starts again empty: it keeps the answers of the forms in
     use now, and an answer it lost is found again the same")

  (defun memo-keep (table key value)
    "VALUE kept in TABLE for KEY (a memo of *MEMO-LIMIT* answers at most) -> VALUE"
    (when (>= (hash-table-count table) *memo-limit*)
      (clrhash table))
    (setf (gethash key table) value))

  (defvar *uwidth-memo* nil
    "UWIDTH's answers for the forms of the instruction being searched (an EQ hash table, or nil: none
     kept), each with the *UWIDTH-LEAF*, *FIELD-WIDTHS* and *SIZED-FORMS* it was found under")

  (defvar *range-facts* nil
    "((expr lo . hi) ...): what the tests of the choices around the expression being read say of
     an expression's range (tile.lisp's RANGE-ASSUME; lo or hi nil: not bounded by them)")

  (defun uwidth (x)
    "n when X is provably in [0, 2^n), else nil"
    ;; an answer found under a choice's facts holds in that branch only: not kept
    (if (and *uwidth-memo* (consp x) (null *range-facts*))
        (let ((m (gethash x *uwidth-memo*)))
          (if (and m (eq (first m) *uwidth-leaf*) (eq (second m) *field-widths*) (eq (third m) *sized-forms*))
              (fourth m)
              (let ((v (uwidth-1 x)))
                (memo-keep *uwidth-memo* x (list *uwidth-leaf* *field-widths* *sized-forms* v))
                v)))
        (uwidth-1 x)))

  (defun remainder-divisor (a p)
    "B when P is (* (truncate A B) B) or (* B (truncate A B)), so that (- A P) is A's remainder by B; else nil"
    (and (consp p) (eq (car p) '*) (= (length p) 3)
         (let* ((q (find-if (lambda (y) (and (consp y) (eq (car y) 'truncate) (= (length y) 3) (equal (second y) a)))
                            (cdr p)))
                (other (and q (if (eq q (second p)) (third p) (second p)))))
           (and q (equal other (third q)) other))))

  (defun uwidth-1 (x)
    "UWIDTH, without the memo"
    (cond ((integerp x) (and (>= x 0) (integer-length x)))
          ((and *uwidth-leaf* (funcall *uwidth-leaf* x)))
          ;; a constant by its name (a mask the description names)
          ((and (symbolp x) x (not (eq x t)) (not (keywordp x)) (constantp x) (integerp (symbol-value x)))
           (and (>= (symbol-value x) 0) (integer-length (symbol-value x))))
          ((atom x) nil)
          ((and (member (car x) '(wrap)) (integerp (second x))) (second x))
          ((and (eq (car x) 'ldb) (consp (second x)) (integerp (second (second x)))) (second (second x)))
          ((member (car x) '(b2i bit-at carry-out borrow-out add-overflow sub-overflow even-parity)) 1)
          ;; a bit field is as wide as its width, or at most its source's width
          ((eq (car x) 'bit-field)
           (or (and (integerp (fourth x)) (fourth x)) (uwidth (second x))))
          ((and (member (car x) '(fsign flt fle feq funord)) (keywordp (second x))) 1)
          ;; an operation's IEEE flags word: five flags (src/core/float.lisp, FFLAGS)
          ((eq (car x) 'fflags) 5)
          ((and (eq (car x) 'fsat) (= (length x) 2)) 32)
          ((and (member (car x) *sized-forms*) (integerp (second x))) (second x))
          ((and (member (car x) '(rotl rotr)) (integerp (second x))) (second x))
          ((and (eq (car x) 'clmul) (integerp (second x))) (* 2 (second x)))
          ((eq (car x) 'crc32-le) 32)
          ;; a quotient of values that are never negative is no wider than its dividend, where the divisor is
          ;; not 0 by what is known of its range (CONST-RANGE, with the facts of the choices around it): at 0
          ;; TRUNCATE has no value, and a prover's division gives one of its own
          ((and (eq (car x) 'truncate) (= (length x) 3) (uwidth (third x))
                (let ((lo (const-range (third x)))) (and lo (>= lo 1))))
           (uwidth (second x)))
          ;; a remainder of values that are never negative is below the divisor: the spelling
          ;; (- a (* (truncate a b) b)) of the same a and b (the Allegrex's DIVU's HI)
          ((and (eq (car x) '-) (= (length x) 3) (remainder-divisor (second x) (third x)) (uwidth (second x)))
           (uwidth (remainder-divisor (second x) (third x))))
          ;; (mod x m) for a positive integer m lies in [0, m - 1]
          ((and (eq (car x) 'mod) (= (length x) 3) (integerp (third x)) (> (third x) 0))
           (integer-length (1- (third x))))
          ((and (eq (car x) 'clz) (integerp (second x))) (integer-length (second x)))
          ((and (eq (car x) 'popcnt) (integerp (second x))) (integer-length (second x)))
          ((member (car x) '(vmap vsplat)) 128)
          ((member (car x) '(aes-shift-rows aes-inv-shift-rows aes-sub-bytes aes-inv-sub-bytes
                             aes-mix-columns aes-inv-mix-columns))
           128)
          ((member (car x) '(aes-sub-word aes-rot-word)) 32)
          ;; a texture's component (src/core/shade.lisp): one 32-bit word
          ((member (car x) '(shade-tex-sample shade-tex-fetch shade-tex-gather shade-tex-query shade-tex-grad
                             shade-tex-lod))
           32)
          ;; a float primitive's result is a pattern of its format
          ((and (member (car x) '(fconst fadd fsub fmul fdiv ffma fsqrt fround-int int-to-f fcvt fquiet
                                  fneg fabs fdefault-nan fapprox fmin fmax fexp2 flog2 fsin fcos))
                (member (second x) '(:f16 :f32 :f64)))
           (ecase (second x) (:f16 16) (:f32 32) (:f64 64)))
          ((and (eq (car x) 'fcvt-to-int) (= (length x) 6)
                (integerp (fifth x)) (>= (fifth x) 0) (integerp (sixth x)) (>= (sixth x) (fifth x)))
           (max 1 (integer-length (sixth x))))
          ;; a flush of a denormal is its operand, or that operand with the bits below the sign cleared
          ((and (member (car x) '(fdaz fftz)) (= (length x) 3)) (uwidth (third x)))
          ((eq (car x) 'logand)
           (let ((ws (remove nil (mapcar #'uwidth (cdr x))))) (and ws (reduce #'min ws))))
          ((member (car x) '(logior logxor))
           (let ((ws (mapcar #'uwidth (cdr x)))) (and (every #'identity ws) (reduce #'max ws))))
          ;; a product of unsigned values: no wider than their widths added (MULX's high half)
          ((and (eq (car x) '*) (cdr x))
           (let ((ws (mapcar #'uwidth (cdr x)))) (and (every #'identity ws) (reduce #'+ ws))))
          ((and (eq (car x) 'ash) (integerp (third x)))
           (let ((w (uwidth (second x)))) (and w (max 1 (+ w (third x))))))
          ;; a shift down by a count that is never negative: no wider than the value shifted
          ((and (eq (car x) 'ash) (consp (third x)) (eq (car (third x)) '-) (= (length (third x)) 2)
                (uwidth (second (third x))))
           (uwidth (second x)))
          ;; a choice: the wider of its two values
          ((and (eq (car x) 'if) (= (length x) 4))
           (let ((a (uwidth (third x))) (b (uwidth (fourth x)))) (and a b (max a b))))
          ;; an exact sum or difference that is never negative: the width of its largest value
          ;; (CONST-RANGE: a field's size, a count of leading zeros, constants)
          ((member (car x) '(+ -))
           (multiple-value-bind (lo hi) (const-range x)
             (and lo (>= lo 0) (integer-length hi))))
          (t nil)))

  ;; ---- bit permutations: one spelling for a value made of another's bits ----
  ;; Host and guest write byte swaps and plain copies in different ways: a
  ;; host manual may write a byte-swapping load as four DPBs of BIT-FIELDs
  ;; into the destination. BIT-MAP
  ;; reads such a form as where each of its low N bits comes from: a leaf's
  ;; bit (leaf . i) or a constant 0 or 1; any form that is not a bit
  ;; operation is a leaf. BIT-CANON names the map: the leaf itself (wrapped)
  ;; or its byte swap.
  (defun bit-map (x n)
    "the low N bits of X, bit 0 first, as (leaf . i) or 0 or 1; nil when unknown"
    (flet ((zeros (k) (make-list (max 0 k) :initial-element 0)))
      (cond ((integerp x) (loop for i below n collect (ldb (byte 1 i) x)))
            ((or (atom x) (not (symbolp (car x)))) (loop for i below n collect (cons x i)))
            ((and (eq (car x) 'wrap) (integerp (second x)))
             (let ((m (bit-map (third x) (min n (second x)))))
               (and m (append m (zeros (- n (second x)))))))
            ((and (eq (car x) 'bit-field) (integerp (third x)) (integerp (fourth x)))
             (let* ((pos (third x)) (width (fourth x)) (m (bit-map (second x) (+ pos (min n width)))))
               (and m (append (nthcdr pos m) (zeros (- n width))))))
            ((and (eq (car x) 'dpb) (consp (third x)) (eq (car (third x)) 'byte)
                  (integerp (second (third x))) (integerp (third (third x))))
             (let* ((size (second (third x))) (pos (third (third x)))
                    (v (bit-map (second x) size)) (old (bit-map (fourth x) n)))
               (and v old (loop for i below n
                                collect (if (and (>= i pos) (< i (+ pos size))) (nth (- i pos) v) (nth i old))))))
            ((and (eq (car x) 'ash) (integerp (third x)) (>= (third x) 0))
             (let ((m (bit-map (second x) (max 0 (- n (third x))))))
               (and m (append (zeros (min n (third x))) m))))
            ((eq (car x) 'logior)
             (let ((ms (mapcar (lambda (y) (bit-map y n)) (cdr x))))
               (and (every #'identity ms)
                    (loop for i below n
                          collect (let ((bits (remove 0 (mapcar (lambda (m) (nth i m)) ms))))
                                    (cond ((null bits) 0)
                                          ((null (cdr bits)) (car bits))
                                          ((member 1 bits) 1)
                                          (t (return nil))))))))
            (t (loop for i below n collect (cons x i))))))

  (defun bit-canon (x n)
    "X's low N bits as (wrap k leaf) (zero-extended to N) or (bswap n leaf)
     when they are those of one leaf, in order or byte-swapped; else nil"
    (let ((m (bit-map x n)))
      (when (and m (consp (car m)))
        (let* ((leaf (car (car m)))
               (k (or (position-if-not (lambda (b) (and (consp b) (equal (car b) leaf))) m) n))
               (head (subseq m 0 k))
               (tail (nthcdr k m)))
          (when (and (> k 0) (every (lambda (b) (eql b 0)) tail))
            (let ((bits (mapcar #'cdr head)))
              (cond ((equal bits (loop for i below k collect i)) `(wrap ,k ,leaf))
                    ((and (= k n) (> n 8) (= (mod n 8) 0)
                          (equal bits (loop for i below n
                                            collect (+ (* 8 (- (floor n 8) 1 (floor i 8))) (mod i 8)))))
                     `(bswap ,n ,leaf))
                    (t nil))))))))

  (defun vmap-param-order (params body)
    "PARAMS ordered by their first appearance in BODY (unused params last)"
    (let ((seen nil))
      (labels ((walk (x)
                 (cond ((member x params) (pushnew x seen))
                       ((and (consp x) (not (eq (car x) 'quote))) (mapc #'walk x)))))
        (walk body))
      (let ((used (nreverse seen)))
        (append used (remove-if (lambda (p) (member p used)) params)))))

  (defun dpb-drop-dead-base (x w)
    "when X is a chain of constant-byte DPBs covering every bit in [0, W),
     replace its base with 0 (under (wrap W ...), the old base is dead)"
    (let ((covered 0) (full (1- (ash 1 w))))
      (labels ((walk (e)
                 (if (and (consp e) (eq (car e) 'dpb) (= (length e) 4)
                          (consp (third e)) (eq (car (third e)) 'byte)
                          (integerp (second (third e))) (integerp (third (third e))))
                     (let* ((sz (second (third e))) (pos (third (third e)))
                            (mask (ash (1- (ash 1 sz)) pos)))
                       (setq covered (logior covered (logand mask full)))
                       (if (= covered full)
                           `(dpb ,(second e) ,(third e) 0)
                           `(dpb ,(second e) ,(third e) ,(walk (fourth e)))))
                     e)))
        (let ((r (walk x)))
          (if (= covered full) r x)))))

  (defun roll-lanes (x)
    "X, (wrap N (dpb v (byte w pos) ... 0)) that writes every W-bit lane of N bits once, each V the
     same function of the same operands' lanes at its own place, as (vmap w (lambda params body)
     operands...); nil when it is not. Lane K reads an operand X only inside its own bits [K*W, K*W+W):
     (bit-field X p m) and (bit-at X p) there, lane 0 also (wrap m X) and (sext m X), m <= W. An
     operand read any other way, a read of any other value's bits, or a lane that differs, is no lane
     map; a read is spelt one way, the
     whole lane as the variable and a part as its BIT-FIELD. The descriptions spell a lane map both ways
     (the SDM's pseudocode unrolled, or VMAP), and the cover matches the VMAP"
    (let ((n (second x)) (lanes nil) (w nil) (e (third x)))
      (loop while (and (consp e) (eq (car e) 'dpb) (= (length e) 4))
            do (let ((b (third e)))
                 (unless (and (consp b) (eq (car b) 'byte) (integerp (second b)) (integerp (third b))
                              (or (null w) (eql w (second b))) (> (second b) 0) (zerop (mod (third b) (second b))))
                   (return-from roll-lanes nil))
                 (setq w (second b))
                 (when (assoc (third b) lanes) (return-from roll-lanes nil))
                 (push (cons (third b) (second e)) lanes)
                 (setq e (fourth e))))
      (unless (and w (eql e 0) (> (length lanes) 1) (= (* w (length lanes)) n)) (return-from roll-lanes nil))
      (let ((ops nil))
        (labels ((inside (p m pos) (and (integerp p) (integerp m) (> m 0) (<= pos p) (<= (+ p m) (+ pos w))))
                 ;; the operands: what the lanes past the first read inside their bits
                 (find-ops (y pos)
                   (cond ((atom y))
                         ((eq (car y) 'quote))
                         ((and (eq (car y) 'bit-field) (= (length y) 4) (inside (third y) (fourth y) pos))
                          (pushnew (second y) ops :test #'equal))
                         ((and (eq (car y) 'bit-at) (= (length y) 3) (inside (third y) 1 pos))
                          (pushnew (second y) ops :test #'equal))
                         (t (dolist (z (cdr y)) (find-ops z pos))))))
          (dolist (l lanes) (unless (= (car l) 0) (find-ops (cdr l) (car l))))
          (setq ops (reverse ops))
          (unless ops (return-from roll-lanes nil))
          (let* ((vars (loop for i below (length ops) collect (intern (format nil "R~D" i) :isel)))
                 (body nil))
            (labels ((var (o) (nth (position o ops :test #'equal) vars))
                     (opp (y) (member y ops :test #'equal))
                     (abs-lane (y pos)
                       (cond ((opp y) (return-from roll-lanes nil))
                             ((atom y) y)
                             ((eq (car y) 'quote) y)
                             ((and (eq (car y) 'bit-field) (= (length y) 4) (opp (second y)))
                              (cond ((not (inside (third y) (fourth y) pos)) (return-from roll-lanes nil))
                                    ((and (= (third y) pos) (= (fourth y) w)) (var (second y)))
                                    (t (list 'bit-field (var (second y)) (- (third y) pos) (fourth y)))))
                             ((and (eq (car y) 'bit-at) (= (length y) 3) (opp (second y)))
                              (if (inside (third y) 1 pos)
                                  (list 'bit-at (var (second y)) (- (third y) pos))
                                  (return-from roll-lanes nil)))
                             ((and (= pos 0) (member (car y) '(wrap sext)) (= (length y) 3) (opp (third y))
                                   (integerp (second y)) (<= 1 (second y) w))
                              ;; the low M bits as the other lanes spell them
                              (let ((low (if (= (second y) w) (var (third y)) (list 'bit-field (var (third y)) 0 (second y)))))
                                (if (eq (car y) 'wrap) low (list 'sext (second y) low))))
                             (t (cons (car y) (mapcar (lambda (z) (abs-lane z pos)) (cdr y)))))))
              (dolist (l lanes)
                (let ((b (abs-lane (cdr l) (car l))))
                  (cond ((null body) (setq body b))
                        ((not (equal b body)) (return-from roll-lanes nil))))))
            ;; a lane reads no bits but its own: a read of another value's bits (PSHUFB's byte at the
            ;; place its control gives) is no lane map
            (labels ((other-read-p (y)
                       (and (consp y) (not (eq (car y) 'quote))
                            (or (and (member (car y) '(bit-field bit-at ldb lane-le)) (consp (cdr y))
                                     (not (member (if (eq (car y) 'ldb) (third y) (second y)) vars)))
                                (some #'other-read-p (cdr y))))))
              (when (other-read-p body) (return-from roll-lanes nil)))
            (list* 'vmap w (list 'lambda vars body) ops))))))

;; ---- forms as DAGs -----------------------------------------------------------------
  ;; A form the cover reads is a DAG: a LET's value put in at each of its variable's reads is one form,
  ;; read there each time. CL's SUBST and SUBLIS (ctil's prelude) copy the tree: each read becomes a
  ;; copy of its own, and a copy of copies at each nesting, so a lane body of nested LETs (the EE's
  ;; adder, eefloat.lisp) grew from 556 conses to 280 thousand. DAG-SUBST and DAG-SUBLIS keep each
  ;; part that changes nothing as it is, and walk each shared part once.

  (defun dag-walk (fn tree)
    "TREE with each part FN gives a value for (a second value true) as that value, the rest kept:
     each cons whose parts change nothing is TREE's own, and a cons met again is not walked again"
    (let ((memo nil) (n 0))
      (labels ((walk (x)
                 (multiple-value-bind (v hit) (funcall fn x)
                   (cond (hit v)
                         ((atom x) x)
                         ((and memo (nth-value 1 (gethash x memo))) (gethash x memo))
                         (t (let* ((a (walk (car x))) (d (walk (cdr x)))
                                   (r (if (and (eq a (car x)) (eq d (cdr x))) x (cons a d))))
                              ;; the table for a form past a few dozen conses: a small one is walked alone
                              (when (and (null memo) (> (setq n (1+ n)) 64))
                                (setq memo (make-hash-table :test 'eq)))
                              (when memo (setf (gethash x memo) r))
                              r))))))
        (walk tree))))

  (defun dag-rewrite (fn form)
    "FORM with each subform (head . operands) rewritten: (FN x walk) gives its value and true, or nil and
     nil for x with its operands walked (WALK, the walk itself, for FN's own operands); atoms and quoted
     forms are kept. A form whose operands change nothing is FORM's own, and a form met again is not
     walked again: a DAG stays one"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (x)
                 (if (or (atom x) (eq (car x) 'quote))
                     x
                     (multiple-value-bind (hit found) (gethash x memo)
                       (if found
                           hit
                           (setf (gethash x memo)
                                 (multiple-value-bind (v done) (funcall fn x #'walk)
                                   (if done
                                       v
                                       (let ((ops (mapcar #'walk (cdr x))))
                                         (if (every #'eq ops (cdr x)) x (cons (car x) ops)))))))))))
        (walk form))))

  (defun dag-subst (new old tree &key (test #'eql))
    "SUBST's answer, sharing (DAG-WALK)"
    (dag-walk (lambda (x) (if (funcall test old x) (values new t) (values nil nil))) tree))

  (defun dag-sublis (alist tree &key (test #'eql))
    "SUBLIS's answer, sharing (DAG-WALK)"
    (dag-walk (lambda (x) (let ((p (assoc x alist :test test))) (if p (values (cdr p) t) (values nil nil)))) tree))

  ;; SIMP is a function of its form and of what UWIDTH and CONST-RANGE read (*UWIDTH-LEAF*,
  ;; *FIELD-WIDTHS*, *SIZED-FORMS*, *RANGE-LEAF*; *RANGE-FACTS* none). A search (SEARCH-VARIANTS) keeps
  ;; its answers by the form (EQ), one table for each of those contexts: the cover asks again for the
  ;; forms it has (a tile's operand cut to a register's width, a form with a static count set to each
  ;; of its values), and a form read twice in a DAG is walked once. A lane map's body is simplified
  ;; under its lanes' widths: that context is one function for each width, lanes and outer context,
  ;; so that it is one context each time.

  (defvar *simp-memo* nil
    "while a search runs, (contexts): each context (uwidth-leaf field-widths sized-forms range-leaf) with
     its EQ table of SIMP's answers (the last 16 kept); nil: none kept")

  (defvar *simp-lane-leaves* nil
    "while a search runs, (entries): the lane maps' *UWIDTH-LEAF* functions made for SIMP, each
     (w params outer function)")

  (defun simp-memo-table ()
    "the EQ table of SIMP's answers in the context now"
    (let ((l *uwidth-leaf*) (f *field-widths*) (z *sized-forms*) (r *range-leaf*))
      (or (cdr (find-if (lambda (e) (let ((c (car e)))
                                      (and (eq (first c) l) (eq (second c) f) (eq (third c) z) (eq (fourth c) r))))
                        (car *simp-memo*)))
          (let ((tab (make-hash-table :test 'eq)))
            (push (cons (list l f z r) tab) (car *simp-memo*))
            (when (> (length (car *simp-memo*)) 16)
              (setf (car *simp-memo*) (subseq (car *simp-memo*) 0 16)))
            tab))))

  (defun simp-lane-leaf (w params outer)
    "the *UWIDTH-LEAF* of a lane map's body: PARAMS are W bits, or fewer where OUTER already knows one
     narrower (a 32-bit lane covered in 64-bit lanes: x86vec.lisp's X86-VEC-WIDENED-COVER), the rest OUTER's;
     one function for each (w params outer) while a search runs"
    (flet ((make () (lambda (y)
                      (let ((o (and outer (funcall outer y))))
                        (if (member y params) (if (and o (< o w)) o w) o)))))
      (if (null *simp-lane-leaves*)
          (make)
          (let ((e (find-if (lambda (e) (and (eql (first e) w) (equal (second e) params) (eq (third e) outer)))
                            (car *simp-lane-leaves*))))
            (if e
                (fourth e)
                (let ((f (make)))
                  (push (list w params outer f) (car *simp-lane-leaves*))
                  f))))))

  (defun keep-same (x new)
    "X when NEW, a list rebuilt from X, holds the same elements (EQ), else NEW: a form rebuilt with
     nothing changed stays the form, so that the EQ memos of a search (SIMP's, UWIDTH's, STATIC-P's) know
     it, and a form read twice in a DAG stays one object"
    (do ((a x (cdr a)) (b new (cdr b)))
        ((or (atom a) (atom b)) (if (and (null a) (null b)) x new))
      (unless (eq (car a) (car b)) (return new))))

  (defun range-within-p (x lo hi)
    "does X's range (CONST-RANGE) lie within LO .. HI?"
    (multiple-value-bind (a b) (const-range x)
      (and a b (<= lo a) (<= b hi))))

  (defconstant +simp-fold-bits+ 1023
    "the widest integer SIMP computes from constants: ctil's at transpile time are 1024-bit two's
     complement (tools/btil/src/lisp.h), an operation past that an error that ends the run (builtin.c,
     CHK-OVF)")

  (defconstant +simp-ldb-bits+ 510
    "the widest SEXT whose bounds SIMP computes (an LDB of its constant, a range): ctil's LOW_MASK
     (tools/btil/src/builtin.c) refuses a byte size past 510, an error that ends the run")

  (defun simp-fold-past (x)
    "could X, an operation of integers that SIMP computes ((ONES n [pos]), + - * ASH LOGAND LOGIOR
     LOGXOR), give an integer wider than +SIMP-FOLD-BITS+? (fnprove.lisp's FN-FOLD-PAST, the same bounds)"
    (flet ((len (v) (if (integerp v) (integer-length v) 0)))
      (> (cond ((eq (car x) 'ones) (+ (or (second x) 0) (or (third x) 0)))
               ((eq (car x) 'ash)
                (cond ((not (integerp (third x))) (len (second x)))
                      ((> (third x) 0) (+ (len (second x)) (third x)))
                      ((< (third x) (- +simp-fold-bits+)) (1+ +simp-fold-bits+))
                      (t (len (second x)))))
               ((eq (car x) '*) (1+ (reduce #'+ (mapcar #'len (cdr x)))))
               ((member (car x) '(+ -))
                (+ (reduce #'max (mapcar #'len (cdr x)) :initial-value 0) (max 1 (integer-length (1- (length (cdr x)))))))
               (t (reduce #'max (mapcar #'len (cdr x)) :initial-value 0)))
         +simp-fold-bits+)))

  (defun simp (x)
    "X simplified (SIMP-1), the answer kept while a search runs (*SIMP-MEMO*)"
    (if (or (atom x) (null *simp-memo*) *range-facts*)
        (simp-1 x)
        (let ((tab (simp-memo-table)))
          (multiple-value-bind (hit found) (gethash x tab)
            (if found hit (memo-keep tab x (simp-1 x)))))))

  (defun simp-1 (x)
    ;; a step an effort budget counts (core's EFFORT-CHECK)
    (effort-check)
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ;; canonicalize VMAP lane lambdas (alpha-renamed in first-use order,
          ;; lane body wrapped to lane width W) so guest and host lane ops unify
          ((and (eq (car x) 'vmap) (integerp (second x)) (consp (third x))
                (eq (car (third x)) 'lambda) (= (length (cddr (third x))) 1))
           (let* ((w (second x))
                  (params (second (third x)))
                  (args (mapcar #'simp (cdddr x)))
                  (ordered (vmap-param-order params (third (third x))))
                  (canon-params (loop for i below (length ordered)
                                      collect (intern (format nil "%L~D" i) :isel)))
                  (rename (mapcar #'cons ordered canon-params))
                  (reordered-args (mapcar (lambda (p) (nth (position p params) args)) ordered))
                  (outer-leaf *uwidth-leaf*)
                  (*uwidth-leaf* (simp-lane-leaf w canon-params outer-leaf))
                  (body (simp (list 'wrap w (sublis rename (third (third x)))))))
             (list* 'vmap w (list 'lambda canon-params body) reordered-args)))
          (t (let ((x (keep-same x (if (symbolp (car x)) (cons (car x) (mapcar #'simp (cdr x))) (mapcar #'simp x)))))
               (cond ;; constant-index lane access in bit-shift / dpb form so vector
                     ;; extract/insert tiles (pextrd, pinsrd, movd, movq) unify directly
                     ((and (eq (car x) 'lane-le) (integerp (second x)) (integerp (fourth x)))
                      (let ((w (second x)) (pos (* (second x) (fourth x))))
                        (simp (list 'wrap w (if (= pos 0) (third x) (list 'ash (third x) (- pos)))))))
                     ((and (eq (car x) 'set-lane-le) (integerp (second x)) (integerp (fourth x)))
                      (let ((w (second x)) (pos (* (second x) (fourth x))))
                        (simp (list 'dpb (fifth x) (list 'byte w pos) (third x)))))
                     ;; a constant byte as the shift and wrap the hosts' forms spell (mulh's
                     ;; high half as IMUL's RDX)
                     ((and (eq (car x) 'ldb) (consp (second x)) (eq (car (second x)) 'byte)
                           (integerp (second (second x))) (integerp (third (second x))))
                      (let ((w (second (second x))) (p (third (second x))))
                        (simp (list 'wrap w (if (= p 0) (third x) (list 'ash (third x) (- p)))))))
                     ((and (eq (car x) 'wrap) (integerp (second x)) (mentions-p (third x) '(dpb))
                           (let ((d (dpb-drop-dead-base (third x) (second x))))
                             (not (equal d (third x)))))
                      (simp (list 'wrap (second x) (dpb-drop-dead-base (third x) (second x)))))
                     ((and (eq (car x) 'wrap) (integerp (second x)) (mentions-p (third x) '(dpb))
                           (let ((c (bit-canon (third x) (second x))))
                             (and c (not (mentions-p (third c) '(dpb))))))
                      (simp (bit-canon (third x) (second x))))
                     ;; a lane map written lane by lane, past what BIT-CANON folds (a copy of bits): the map (ROLL-LANES)
                     ((and (eq (car x) 'wrap) (integerp (second x)) (consp (third x)) (eq (car (third x)) 'dpb)
                           (roll-lanes x))
                      (simp (roll-lanes x)))
                     ;; a wrap of a choice: the choice of the wraps
                     ((and (eq (car x) 'wrap) (integerp (second x)) (consp (third x))
                           (eq (car (third x)) 'if) (= (length (third x)) 4))
                      (let ((c (third x)))
                        (list 'if (second c) (simp (list 'wrap (second x) (third c)))
                              (simp (list 'wrap (second x) (fourth c))))))
                     ;; forms that read only the low n bits of an operand
                     ((and (member (car x) '(rotl rotr bswap)) (integerp (second x)) (consp (third x))
                           (member (car (third x)) '(wrap sext)) (integerp (second (third x)))
                           (>= (second (third x)) (second x)))
                      (list* (car x) (second x) (third (third x)) (cdddr x)))
                     ;; a float primitive's rounding mode as a code known (0..4: a guest's mode field
                     ;; folded, PowerPC's FPSCR[RN] by a seed) is its keyword (core's *rounding-modes*),
                     ;; the spelling the hosts' tiles have
                     ((and (member (car x) '(fadd fsub fmul fdiv fsqrt ffma fround-int int-to-f fcvt-to-int))
                           (integerp (third x)) (<= 0 (third x) 4))
                      (list* (car x) (second x) (nth (third x) *rounding-modes*) (cdddr x)))
                     ((and (eq (car x) 'fcvt) (integerp (fourth x)) (<= 0 (fourth x) 4))
                      (list* 'fcvt (second x) (third x) (nth (fourth x) *rounding-modes*) (cddddr x)))
                     ((and (eq (car x) 'fflags) (consp (cdr x)) (symbolp (second x))
                           (let ((k (if (eq (second x) 'fcvt) 4 3))) (and (integerp (nth k x)) (<= 0 (nth k x) 4))))
                      (let ((k (if (eq (second x) 'fcvt) 4 3)))
                        (append (subseq x 0 k) (list (nth (nth k x) *rounding-modes*)) (nthcdr (1+ k) x))))
                     ;; core's (ones n [pos]) of constants is its value: a description's all-ones
                     ;; (u1219's OC-ADD) is a number, as a guest's is
                     ((and (eq (car x) 'ones) (integerp (second x)) (<= 0 (second x))
                           (or (null (cddr x)) (and (integerp (third x)) (<= 0 (third x)) (null (cdddr x))))
                           (not (simp-fold-past x)))
                      (ash (lognot (ash -1 (second x))) (or (third x) 0)))
                     ;; arithmetic on constants, left as it is where the value could be past
                     ;; +SIMP-FOLD-BITS+ (SIMP-FOLD-PAST)
                     ((and (member (car x) '(+ - * ash logand logior logxor))
                           (cdr x) (every #'integerp (cdr x))
                           (or (not (eq (car x) 'ash)) (= (length x) 3))
                           (not (simp-fold-past x)))
                      (apply (car x) (cdr x)))
                     ;; shifts and rotates by 0, or of 0
                     ((and (eq (car x) 'ash) (= (length x) 3) (or (eql (second x) 0) (eql (third x) 0)))
                      (if (eql (second x) 0) 0 (second x)))
                     ((and (member (car x) '(rotl rotr)) (= (length x) 4) (integerp (second x)) (> (second x) 0)
                           (or (eql (third x) 0) (eql (fourth x) 0)))
                      (if (eql (third x) 0) 0 (simp (list 'wrap (second x) (third x)))))
                     ;; x mod 2^k = (wrap k x) (0 for mod 1)
                     ((and (eq (car x) 'mod) (= (length x) 3) (integerp (third x)) (> (third x) 0)
                           (= (logcount (third x)) 1))
                      (if (= (third x) 1)
                          0
                          (simp (list 'wrap (1- (integer-length (third x))) (second x)))))
                     ;; a mask that keeps every bit a value can have
                     ((and (eq (car x) 'logand) (= (length x) 3) (integerp (third x)) (> (third x) 0)
                           (< (integer-length (third x)) +simp-fold-bits+)
                           (= (logand (third x) (1+ (third x))) 0)
                           (uwidth (second x)) (<= (uwidth (second x)) (integer-length (third x))))
                      (second x))
                     ;; a sign extension of a value whose range is below the sign bit changes nothing: the
                     ;; 1219's RSHA reads (sext 36 a), a guest's a clean 32-bit value (CONST-RANGE)
                     ((and (eq (car x) 'sext) (integerp (second x)) (= (length x) 3) (consp (third x))
                           (<= (second x) +simp-ldb-bits+)
                           (range-within-p (third x) 0 (1- (ash 1 (1- (second x))))))
                      (third x))
                     ;; (min a b) is a where a's range lies at or below b's: the 1219's count (min k 36), k a
                     ;; 5-bit field
                     ((and (eq (car x) 'min) (= (length x) 3)
                           (multiple-value-bind (la ha) (const-range (second x))
                             (declare (ignore la))
                             (multiple-value-bind (lb hb) (const-range (third x))
                               (declare (ignore hb))
                               (and ha lb (<= ha lb)))))
                      (second x))
                     ((and (eq (car x) 'min) (= (length x) 3)
                           (multiple-value-bind (la ha) (const-range (second x))
                             (declare (ignore ha))
                             (multiple-value-bind (lb hb) (const-range (third x))
                               (declare (ignore lb))
                               (and la hb (<= hb la)))))
                      (third x))
                     ;; a signed value of fewer bits is the same signed value
                     ((and (eq (car x) 'sext) (integerp (second x)) (consp (third x))
                           (eq (car (third x)) 'sext) (integerp (second (third x)))
                           (<= (second (third x)) (second x)))
                      (third x))
                     ;; signed values are equal when their bits are (no wider than ctil's LDB takes,
                     ;; +SIMP-LDB-BITS+)
                     ((and (member (car x) '(= /=)) (= (length x) 3)
                           (consp (second x)) (eq (car (second x)) 'sext) (integerp (second (second x)))
                           (<= (second (second x)) +simp-ldb-bits+)
                           (integerp (third x))
                           (<= (- (ash 1 (1- (second (second x))))) (third x) (1- (ash 1 (1- (second (second x)))))))
                      (simp (list (car x) (list 'wrap (second (second x)) (third (second x)))
                                  (ldb (byte (second (second x)) 0) (third x)))))
                     ((and (member (car x) '(= /=)) (= (length x) 3)
                           (consp (second x)) (consp (third x))
                           (eq (car (second x)) 'sext) (eq (car (third x)) 'sext)
                           (integerp (second (second x))) (integerp (second (third x))))
                      (let ((w (max (second (second x)) (second (third x)))))
                        (simp (list (car x)
                                    (list 'wrap w (if (= (second (second x)) w) (third (second x)) (second x)))
                                    (list 'wrap w (if (= (second (third x)) w) (third (third x)) (third x)))))))
                     ;; neither less nor greater: equal
                     ((and (eq (car x) 'not) (consp (second x)) (eq (car (second x)) 'if)
                           (let ((c (second x)))
                             (and (= (length c) 4) (equal (second c) (third c)) (consp (second c))
                                  (consp (fourth c)) (eq (car (second c)) '<) (eq (car (fourth c)) '>)
                                  (equal (cdr (second c)) (cdr (fourth c))))))
                      (cons '= (cdr (second (second x)))))
                     ;; a field of 0, wherever it lies (a seed's field folded, read at a lane's place)
                     ((and (member (car x) '(bit-field bit-at)) (eql (second x) 0)) 0)
                     ;; a comparison of two integer constants, and a boolean choice/cast/negation on nil or t
                     ((and (member (car x) '(< <= > >= = /=)) (= (length x) 3)
                           (integerp (second x)) (integerp (third x)))
                      (and (funcall (car x) (second x) (third x)) t))
                     ((and (eq (car x) 'not) (= (length x) 2) (member (second x) '(t nil)))
                      (not (second x)))
                     ((and (eq (car x) 'b2i) (= (length x) 2) (member (second x) '(t nil)))
                      (if (second x) 1 0))
                     ((and (eq (car x) 'if) (= (length x) 4) (member (second x) '(t nil)))
                      (if (second x) (third x) (fourth x)))
                     ;; a choice on two integers compared: its outcome
                     ((and (eq (car x) 'if) (= (length x) 4) (consp (second x)) (member (car (second x)) '(= /=))
                           (= (length (second x)) 3) (integerp (second (second x))) (integerp (third (second x))))
                      (if (eq (= (second (second x)) (third (second x))) (eq (car (second x)) '=)) (third x) (fourth x)))
                     ;; a choice on an integer's zerop: its outcome (a remainder rewrite's zero-divisor test of a
                     ;; constant divisor, tile.lisp's SREM-AS-SDIV-MUL-SUB)
                     ((and (eq (car x) 'if) (= (length x) 4) (consp (second x)) (eq (car (second x)) 'zerop)
                           (= (length (second x)) 2) (integerp (second (second x))))
                      (if (zerop (second (second x))) (third x) (fourth x)))
                     ;; 0 added
                     ((and (eq (car x) '+) (member 0 (cdr x)))
                      (let ((terms (remove 0 (cdr x))))
                        (cond ((null terms) 0) ((null (cdr terms)) (car terms)) (t (cons '+ terms)))))
                     ((and (eq (car x) 'wrap) (integerp (second x)))
                      (let ((y (strip-mod (third x) (second x))))
                        (cond ((and (uwidth y) (<= (uwidth y) (second x))) y) ; cannot change y
                              ((and (consp y) (eq (car y) 'wrap) (integerp (second y)))
                               (list 'wrap (min (second x) (second y)) (third y)))
                              (t (list 'wrap (second x) y)))))
                     ;; a byte swap undone
                     ((and (eq (car x) 'bswap) (integerp (second x)) (consp (third x))
                           (eq (car (third x)) 'bswap) (eql (second (third x)) (second x)))
                      (simp (list 'wrap (second x) (third (third x)))))
                     ((and (eq (car x) 'sext) (integerp (second x)) (consp (third x))
                           (member (car (third x)) '(wrap sext)) (integerp (second (third x)))
                           (>= (second (third x)) (second x)))
                      (simp (list 'sext (second x) (third (third x)))))
                     (t x))))))

  (defun mask-and-not (x &optional w)
    "X with each (logandc2 Y C), C a constant, inside a (wrap W ...) as the mask (logand Y M), M the bits below
     W that C leaves: the form a cover may find tiles for where the and-not has none. The low W bits pass
     through the bitwise operations and an IF's arms"
    (cond ((atom x) x)
          ((and (eq (car x) 'wrap) (integerp (second x)) (= (length x) 3))
           (list 'wrap (second x) (mask-and-not (third x) (second x))))
          ((and w (eq (car x) 'logandc2) (= (length x) 3) (integerp (third x)))
           (list 'logand (mask-and-not (second x) w) (logand (lognot (third x)) (1- (ash 1 w)))))
          ((and w (member (car x) '(logior logand logxor)))
           (cons (car x) (mapcar (lambda (y) (mask-and-not y w)) (cdr x))))
          ((and w (eq (car x) 'if) (= (length x) 4))
           (list 'if (mask-and-not (second x)) (mask-and-not (third x) w) (mask-and-not (fourth x) w)))
          (t (mapcar #'mask-and-not x))))

  (defvar *mentions-memo* nil
    "while a search runs (SEARCH-VARIANTS), an EQ table: a form -> ((syms . place) ...), MENTIONS-P's
     answers for the lists SYMS (EQUAL) it was asked with, the place of the tail it gave (nil: none); at
     most 4 lists a form; nil: none kept. SIMP asks it of each form it
     builds, and the cover of each subform, so the same forms are asked again and again")

  (defun mentions-p (form syms)
    "does FORM name one of SYMS (outside a quote)? -> its tail of SYMS. A form met again in a DAG is
     not walked again (a table past a few dozen conses); a form asked again while a search runs is not
     walked again (*MENTIONS-MEMO*)"
    (if (and *mentions-memo* (consp form) (not (eq (car form) 'quote)))
        (let* ((kept (gethash form *mentions-memo*))
               (hit (assoc syms kept :test #'equal)))
          (if hit
              ;; the answer is a tail of SYMS: kept as its place, for a list EQUAL to the one asked first
              (and (cdr hit) (nthcdr (cdr hit) syms))
              (let ((answer (mentions-p-1 form syms)))
                (memo-keep *mentions-memo* form
                           (cons (cons syms (and answer (- (length syms) (length answer))))
                                 (if (cdr (cdr (cdr kept))) (list (first kept) (second kept) (third kept)) kept)))
                answer)))
        (mentions-p-1 form syms)))

  (defun mentions-p-1 (form syms)
    "MENTIONS-P, without the memo"
    (let ((seen nil) (n 0))
      (labels ((walk (form)
                 (cond ((symbolp form) (member form syms))
                       ((consp form)
                        (cond ((eq (car form) 'quote) nil)
                              ((and seen (gethash form seen)) nil)
                              (t (when (and (null seen) (> (setq n (1+ n)) 64))
                                   (setq seen (make-hash-table :test 'eq)))
                                 (when seen (setf (gethash form seen) t))
                                 (some #'walk form))))
                       (t nil))))
        (walk form))))

  (defun lift-immediates (vmap fields &optional (widths nil))
    "VMAP is (vmap w (lambda params body) args...): immediates in the body (subforms
     that use a field but no lane variable) become extra splatted operands. A
     lane holds an immediate modulo 2^w, so an immediate is lifted only where
     that is exact: in a modular context (under (wrap w ...) through + - *
     and the logic operations), when it is already (wrap w ...), or when it is
     an unsigned field of at most w bits. A signed immediate (sext n ...)
     (n <= w) elsewhere is read as (sext w K) with K = (wrap w imm). WIDTHS
     gives the fields' widths (an alist)."
    (destructuring-bind (w (lam params &rest body) &rest args) (cdr vmap)
      (declare (ignore lam))
      (let ((lifted nil) (n 0))
        (labels ((fresh (value)
                   (let ((k (intern (format nil "K~D" n) :isel)))
                     (incf n)
                     (push (cons k value) lifted)
                     k))
                 (immediate-p (x)
                   (and (not (mentions-p x params)) (mentions-p x fields)))
                 (narrow-sext-p (x)
                   (and (consp x) (eq (car x) 'sext) (integerp (second x)) (<= (second x) w)))
                 (lift (x modular)
                   (cond
                     ((and (immediate-p x) (consp x) (eq (car x) 'sext) (eql (second x) w)
                           (narrow-sext-p (third x)))
                      `(sext ,w ,(fresh `(wrap ,w ,(third x)))))
                     ((and (immediate-p x)
                           (or modular
                               (and (consp x) (eq (car x) 'wrap) (eql (second x) w))
                               (and (symbolp x) (<= (or (cdr (assoc x widths)) 999) w))))
                      (fresh x))
                     ((and (immediate-p x) (narrow-sext-p x))
                      `(sext ,w ,(fresh `(wrap ,w ,x))))
                     ((atom x) x)
                     ((eq (car x) 'quote) x)
                     ((and (eq (car x) 'wrap) (eql (second x) w))
                      (list 'wrap w (lift (third x) t)))
                     ((member (car x) '(+ - * logand logior logxor lognot))
                      (cons (car x) (mapcar (lambda (y) (lift y modular)) (cdr x))))
                     (t (cons (car x) (mapcar (lambda (y) (lift y nil)) (cdr x)))))))
          (let ((new-body (mapcar (lambda (x) (lift x nil)) body)))
            (setq lifted (nreverse lifted))
            `(vmap ,w (lambda (,@params ,@(mapcar #'car lifted)) ,@new-body)
                   ,@args ,@(mapcar (lambda (l) `(vsplat ,w ,(cdr l))) lifted)))))))

  (defun bitwise-as-lanes (form)
    "a whole-register bitwise expression over registers and 32-bit splats as
     a 32-bit vmap, or nil"
    (let ((vars nil) (args nil) (n 0))
      (labels ((leaf (x)
                 (let ((v (intern (format nil "L~D" n) :isel)))
                   (incf n)
                   (push v vars)
                   (push x args)
                   v))
               (lanes (x)
                 (cond ((and (consp x) (eq (car x) :reg)) (leaf x))
                       ((and (consp x) (eq (car x) 'vsplat) (eql (second x) 32)) (leaf x))
                       ((and (consp x) (member (car x) '(logand logior logxor)))
                        (let ((parts (mapcar #'lanes (cdr x))))
                          (and (every #'identity parts) (cons (car x) parts))))
                       ((and (consp x) (eq (car x) 'wrap) (eql (second x) 128)
                             (consp (third x)) (eq (car (third x)) 'lognot))
                        (let ((y (lanes (second (third x)))))
                          (and y `(wrap 32 (lognot ,y)))))
                       (t nil))))
        (let ((body (and (consp form) (member (car form) '(logand logior logxor wrap)) (lanes form))))
          (and body `(vmap 32 (lambda ,(reverse vars) ,body) ,@(reverse args)))))))

  (defvar *unify-hook* nil
    "a function (pattern subject vars bindings) -> bindings, :fail, or :none
     to unify as usual; a pair binds one to read an immediate operand's view
     ((sext 32 imm), (wrap 5 imm)) as any constant that fits it")

  (defun unify (pattern subject vars bindings)
    "bindings (alist) under which PATTERN, with variables VARS, equals SUBJECT,
     or :FAIL"
    (cond ((eq bindings :fail) :fail)
          ((member pattern vars)
           (let ((b (assoc pattern bindings)))
             (cond ((null b) (acons pattern subject bindings))
                   ((equal (cdr b) subject) bindings)
                   (t :fail))))
          ;; (sext w v) reads v modulo 2^w: a sum, difference or product in its place is that word (the
          ;; normalisation removes its wrap there), so v is it wrapped
          ((and (consp pattern) (eq (car pattern) 'sext) (= (length pattern) 3) (integerp (second pattern))
                (member (third pattern) vars) (consp subject) (eq (car subject) 'sext) (eql (second subject) (second pattern))
                (consp (third subject)) (member (car (third subject)) '(+ - *)))
           (unify (third pattern) `(wrap ,(second pattern) ,(third subject)) vars bindings))
          (t
           (let ((r (cond ((and (consp pattern) (consp subject))
                           (if (/= (length pattern) (length subject))
                               :fail
                               (let ((b bindings))
                                 (loop for p in pattern for s in subject
                                       do (setq b (unify p s vars b)))
                                 b)))
                          ((equal pattern subject) bindings)
                          (t :fail))))
             ;; a constant the pattern reads through (sext w v) or (wrap w v) is v itself when it is in the
             ;; range where that changes nothing: a tile compares with (sext 32 b), the guest with 0
             (when (and (eq r :fail) (integerp subject) (consp pattern) (member (car pattern) '(sext wrap))
                        (= (length pattern) 3) (integerp (second pattern)) (member (third pattern) vars)
                        (<= 0 subject) (< subject (ash 1 (if (eq (car pattern) 'sext) (1- (second pattern)) (second pattern)))))
               (setq r (unify (third pattern) subject vars bindings)))
             ;; a constant the pattern reads through (logxor v c), c a constant: v is the constant's xor
             ;; with c (xor undoes itself). SIMP folds the guest's (logxor 1 (ones 18)) to 262142, where a
             ;; tile with a field q reads (logxor q (ones 18)): the CDC adders' complement (host-cdc.lisp)
             (when (and (eq r :fail) (integerp subject) (consp pattern) (eq (car pattern) 'logxor)
                        (= (length pattern) 3)
                        (or (and (member (second pattern) vars) (integerp (third pattern)))
                            (and (member (third pattern) vars) (integerp (second pattern)))))
               (multiple-value-bind (v c) (if (integerp (third pattern))
                                              (values (second pattern) (third pattern))
                                              (values (third pattern) (second pattern)))
                 (setq r (unify v (logxor subject c) vars bindings))))
             ;; (logand v 2^k - 1) is (wrap k v), the same value: a tile's count read to k bits (x86's
             ;; SHR r/m32, CL, (logand cl 31) once STRIP-OPERAND-WRAPS drops CL's own wrap under the
             ;; mask, host.lisp) is the guest's count written (wrap k c), (wrap 5 (- y)) for the SPU's
             ;; ROTHM, with v the count c itself
             (when (and (eq r :fail) (consp pattern) (eq (car pattern) 'logand) (= (length pattern) 3)
                        (member (second pattern) vars) (integerp (third pattern)) (> (third pattern) 0)
                        (= (logand (third pattern) (1+ (third pattern))) 0)
                        (consp subject) (eq (car subject) 'wrap) (= (length subject) 3)
                        (eql (second subject) (integer-length (third pattern))))
               (setq r (unify (second pattern) (third subject) vars bindings)))
             ;; (ldb (byte w 0) v) is the value itself where its range is within w bits: a tile's shift count
             ;; read to five bits, the guest's a count the choice around it bounds below 32 (CONST-RANGE under
             ;; *RANGE-FACTS*, tile.lisp's COVER-BRANCH)
             (when (and (eq r :fail) (consp pattern) (eq (car pattern) 'ldb) (= (length pattern) 3)
                        (member (third pattern) vars)
                        (consp (second pattern)) (eq (car (second pattern)) 'byte) (integerp (second (second pattern)))
                        (eql (third (second pattern)) 0)
                        (not (and (consp subject) (eq (car subject) 'ldb))))
               (multiple-value-bind (lo hi) (const-range subject)
                 (when (and lo (>= lo 0) (< hi (ash 1 (second (second pattern)))))
                   (setq r (unify (third pattern) subject vars bindings)))))
             ;; as written failed: the pair's own reading of an operand's view
             (if (and (eq r :fail) *unify-hook* (consp pattern))
                 (let ((h (funcall *unify-hook* pattern subject vars bindings)))
                   (if (eq h :none) :fail h))
                 r)))))

  ;; ---- what a pattern needs of any subject it unifies with -----------------------
  ;; The cover unifies a node with each tile a host has for its shape and with each rewrite (TILES-FOR,
  ;; REWRITES-OF), and most of those fail. UNIFY fails at once where a part of the pattern that no
  ;; reading through (the constant and LDB readings above, the pair's *UNIFY-HOOK*) can match is not the
  ;; subject's: the pattern's SHAPE (UNIFY-SHAPE), checked without a binding (SHAPE-FITS-P). A candidate
  ;; whose shape does not fit fails UNIFY, so the cover leaves it out with the same result.

  (defvar *unify-hook-opens* nil
    "((hook . opens) ...): for a unify hook HOOK (a function), the function (pattern vars) -> true when
     HOOK may bind PATTERN, a form, to some subject (DEFINE-UNIFY-HOOK-OPENS). A hook with no entry may
     bind any form")

  (defmacro define-unify-hook-opens (hook opens)
    "declare that the unify hook HOOK (a function name) binds only a pattern for which OPENS (a function
     name: (pattern vars) -> true) is true, and returns :none for every other"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *unify-hook-opens*
             (cons (cons ',hook ',opens) (remove ',hook *unify-hook-opens* :key #'car)))
       ',hook))

  (defun unify-hook-opens ()
    "-> the function (pattern vars) -> true where *UNIFY-HOOK* may bind PATTERN; nil when there is no
     hook (it binds nothing); t when it may bind any form"
    (cond ((null *unify-hook*) nil)
          ((loop for (h . o) in *unify-hook-opens*
                 when (and (fboundp h) (eq (symbol-function h) *unify-hook*))
                   return (symbol-function o)))
          (t t)))

  (defun unify-reads-through-p (p vars)
    "does UNIFY read form P through a view when the subject differs: (sext w v), (wrap w v) and (logxor v c)
     against a constant, (ldb (byte w 0) v) against a value in range, (sext w v) against a sum's sext"
    (and (= (length p) 3)
         (or (and (member (car p) '(sext wrap)) (integerp (second p)) (member (third p) vars))
             (and (eq (car p) 'logxor)
                  (or (and (member (second p) vars) (integerp (third p)))
                      (and (member (third p) vars) (integerp (second p)))))
             (and (eq (car p) 'ldb) (member (third p) vars)
                  (consp (second p)) (eq (car (second p)) 'byte) (integerp (second (second p)))
                  (eql (third (second p)) 0)))))

  (defun unify-rigid-p (p vars opens)
    "does UNIFY read form P (over VARS) only as written, under the hook whose OPENS UNIFY-HOOK-OPENS
     gives: no view of UNIFY's and none of the hook's reads through it"
    (not (or (not (listp (cdr (last p)))) (unify-reads-through-p p vars)
             (eq opens t) (and opens (funcall opens p vars)))))

  (defun unify-shape (p vars opens)
    "what PATTERN P (over VARS) needs of every subject UNIFY binds it to, under the hook whose OPENS
     UNIFY-HOOK-OPENS gives: nil, nothing; (:eq x), the atom x itself (EQUAL); (:len n), a form of n
     elements; (:form n shape...), a form of n elements whose elements fit the shapes. A form UNIFY or
     the hook may read through needs nothing"
    (cond ((member p vars) nil)
          ((atom p) (list :eq p))
          ((not (unify-rigid-p p vars opens)) nil)
          (t (let ((parts (mapcar (lambda (x) (unify-shape x vars opens)) p)))
               (if (every #'null parts)
                   (list :len (length p))
                   (list* :form (length p) parts))))))

  (defun shape-fits-p (shape x)
    "does X fit SHAPE (UNIFY-SHAPE)?"
    (case (car shape)
      ((nil) t)
      (:eq (equal (second shape) x))
      (:len (and (consp x) (= (length x) (second shape))))
      (t (and (consp x) (= (length x) (second shape))
              (loop for s in (cddr shape) for y in x always (shape-fits-p s y))))))

  (defun vmap-parts (form)
    "-> width, lane params, lane body (one form), operands; or nil"
    (when (and (consp form) (eq (car form) 'vmap))
      (destructuring-bind (w (lam params &rest body) &rest args) (cdr form)
        (when (and (eq lam 'lambda) (integerp w) (= (length body) 1))
          (list w params (car body) args)))))

  (defun lane-lambda (form)
    "-> params and the single body form of the lane lambda of a VMAP or
     SPV-VMAP form (SPIR-V's vmap of any lane count and widths), or nil"
    (when (consp form)
      (let ((lam (cond ((eq (car form) 'vmap) (third form))
                       ((string= (symbol-name (car form)) "SPV-VMAP") (fifth form)))))
        (when (and (consp lam) (eq (car lam) 'lambda) (= (length (cddr lam)) 1))
          (values (second lam) (third lam))))))

  (defun match-vmap (pattern subject)
    "operands of the host operation PATTERN, (lambda ops (vmap w (lambda ops
     body) ops...)), that compute the guest vmap SUBJECT, or :FAIL"
    (let ((p (vmap-parts (car (last (cddr pattern)))))
          (s (vmap-parts subject)))
      (if (not (and p s (= (first p) (first s))))
          :fail
          (destructuring-bind (pw pparams pbody pargs) p
            (declare (ignore pw pargs))
            (destructuring-bind (sw sparams sbody sargs) s
              (declare (ignore sw))
              (let ((b (unify pbody sbody pparams nil)))
                (if (or (eq b :fail)
                        (some (lambda (pp) (not (member (cdr (assoc pp b)) sparams))) pparams))
                    :fail
                    (mapcar (lambda (pp) (nth (position (cdr (assoc pp b)) sparams) sargs))
                            pparams)))))))))
