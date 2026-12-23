;;;; guest.lisp - the guest side every pair shares: an instruction's register and flag fields, the field values its writes are found under, those writes and their guards.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Read from the instruction and its ISA's declarations (docs/norm.md),
;;;; never named per ISA:
;;;;
;;;;   - a register field is a field the canonical body uses as a register
;;;;     number of its GPR file, (:reg f), or as the register of a load in
;;;;     flight (the place DEFCONTROL's :load-delay names);
;;;;   - a flag field is a field of 1 bit that the assembler does not take as
;;;;     an operand: a mnemonic modifier (PowerPC's rc, oe, lk and aa:
;;;;     "add.", "addo", "bl", "ba");
;;;;   - the base assumptions give each register field a distinct nonzero
;;;;     value, the same for a field name in every instruction of the ISA (1,
;;;;     2 ... in the order of the names of the ISA's register fields: MIPS's
;;;;     rd 1, rs 2, rt 3), so that a verifier knows which register a field
;;;;     reads, and each flag field 0;
;;;;     a variant changes one of them (a flag set, a register field 0: (RA|0)
;;;;     reads 0);
;;;;   - an operand specifier field (DEFSPECIFIERS: an addressing mode and a
;;;;     register, the PDP-11's ss and dd) is a register field where its
;;;;     mode is 0: the body uses it as a register there, its assumed value
;;;;     is a register field's, and its guards are mode 0, (< dd 8), and the
;;;;     registers it may not name ((/= dd 7): the PDP-11's PC);
;;;;   - the guards are the field tests under which an instruction writes what
;;;;     the assumptions gave (GUEST-GUARDS);
;;;;   - a field of a register (:flag F f [i]) is the bits DEFREGS declares
;;;;     (FIELD-POSITION), and the field writes of one register fold into one
;;;;     write of it (MERGE-FIELD-WRITES); a leaf's width is its register
;;;;     file's or its field's (GUEST-UWIDTH-LEAF);
;;;;   - a vector instruction whose semantics is one write of a map of lanes
;;;;     (LANE-WRITE, LANE-MAP: the SPU's, the RSX programs') gives its lane
;;;;     body, the lane variables and the operands they stand for.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(guest-register-fields guest-register-specials guest-split-registers guest-flag-field-p
            guest-tested-flag-fields guest-mode-field-p guest-assumptions
            guest-variant-assumptions guest-combined-assumptions guest-writes guest-guards field-position
            guest-pc-width guest-static-pc guest-static-field-widths
            merge-field-writes
            guest-uwidth-leaf *guest-value-widths* guest-scratch-registers static-uwidth-leaf static-unchanged lane-write lane-map
            join-views join-view-fold join-view-unfold join-view-write
            +loaded-reg+ +loaded-high-reg+))

  ;; A guest's glue that loads a value itself (a MIPS load: src/rec/mips.lisp) gives its plans the bits as a
  ;; register of these numbers, above every guest's GPRs (src/rec/emit.lisp refuses a guest with as many):
  ;; one number means one thing in every guest's plans
  (defconstant +loaded-reg+ #x400 "the register a plan reads a value its guest's glue loaded as")
  (defconstant +loaded-high-reg+ (+ +loaded-reg+ 32)
    "its high half, on a host that holds a register as halves (a GPR's is its number + 32: mipsi386.lisp)")

  (defun guest-register-fields (insn &optional (body (insn-canon insn)))
    "the fields of INSN that BODY uses as register numbers (directly, through
     LET aliases such as A64's xreg/set-x, or via Thumb16 split high-register
     forms (logior (ash hi shift) lo)), in field order"
    (let ((fields (mapcar #'first (insn-fields insn))) (ld (load-delay-place insn)) (used nil)
          (isa (insn-isa insn)))
      (flet ((note-reg (x aliases)
               (let ((f (resolve-field-alias x aliases fields)))
                 (if f
                     (pushnew f used)
                     (let ((sp (resolve-split-register x aliases fields)))
                       (when sp
                         (pushnew (first sp) used)
                         (pushnew (third sp) used)))))))
        (walk-with-field-aliases
         body fields
         (lambda (x aliases)
           (cond ((eq (car x) :reg) (note-reg (second x) aliases))
                 ;; a register of another operand file (host.lisp: the :fpr file, the CDC 6600's A and B)
                 ((and (eq (car x) :rf) (consp (cdr x)) (symbolp (second x)) (consp (cddr x))
                       (operand-file (second x) isa))
                  (note-reg (third x) aliases))
                 ((and ld (eq (car x) 'setf))
                  (loop for (place v) on (cdr x) by #'cddr
                        when (equal place ld) do (note-reg v aliases)))))))
      (remove-if-not (lambda (f) (member f used)) fields)))

  (defun guest-split-registers (insn &optional (body (insn-canon insn)))
    "alist (((hi shift lo) k1 k2 ...) ...) of split register expressions
     (logior (ash hi shift) lo) used as registers in BODY and the integer
     constants K compared against them"
    (let ((fields (mapcar #'first (insn-fields insn)))
          (ld (load-delay-place insn))
          (isa (insn-isa insn))
          (map nil))
      (flet ((ensure-split (sp)
               (when sp
                 (or (assoc sp map :test #'equal)
                     (let ((e (list sp))) (push e map) e)))))
        (walk-with-field-aliases
         body fields
         (lambda (x aliases)
           (cond ((eq (car x) :reg)
                  (ensure-split (resolve-split-register (second x) aliases fields)))
                 ((and (eq (car x) :rf) (consp (cdr x)) (symbolp (second x)) (consp (cddr x))
                       (operand-file (second x) isa))
                  (ensure-split (resolve-split-register (third x) aliases fields)))
                 ((and ld (eq (car x) 'setf))
                  (loop for (place v) on (cdr x) by #'cddr
                        when (equal place ld)
                          do (ensure-split (resolve-split-register v aliases fields))))
                 ((and (member (car x) '(= /=)) (= (length x) 3))
                  (let ((s1 (resolve-split-register (second x) aliases fields))
                        (s2 (resolve-split-register (third x) aliases fields)))
                    (cond ((and s1 (integerp (third x)))
                           (let ((e (ensure-split s1))) (pushnew (third x) (cdr e))))
                          ((and s2 (integerp (second x)))
                           (let ((e (ensure-split s2))) (pushnew (second x) (cdr e)))))))))))
      (dolist (e (nreverse map) (nreverse map))
        (setf (cdr e) (sort (remove-if-not (lambda (k) (>= k 0)) (cdr e)) #'<)))))

  (defun guest-register-specials (insn &optional (body (insn-canon insn)))
    "alist ((field k1 k2 ...) ...) of integer register constants K that BODY
     compares register field FIELD (or a split high-register expression over it)
     against (e.g. 0 for PowerPC reg0, 31 for A64 XZR), plus the GPR file's
     declared :zero / :zero-reads when present, each one the field's width can
     hold (A32's 15, the pc, is no value of a Thumb low register's 3-bit field)"
    (let* ((fields (guest-register-fields insn body))
           (gpr (find :gpr (core::find-regs (insn-isa insn) nil) :key #'core::rf-role))
           (dz (remove nil (remove-duplicates (list (and gpr (core::rf-zero gpr))
                                                    (and gpr (core::rf-zero-reads gpr))))))
           (map (mapcar (lambda (f) (cons f (copy-list dz))) fields)))
      (walk-with-field-aliases
       body fields
       (lambda (x aliases)
         (when (and (member (car x) '(= /=)) (= (length x) 3))
           (let ((f1 (resolve-field-alias (second x) aliases fields))
                 (f2 (resolve-field-alias (third x) aliases fields))
                 (s1 (resolve-split-register (second x) aliases fields))
                 (s2 (resolve-split-register (third x) aliases fields)))
             (cond ((and f1 (integerp (third x)))
                    (pushnew (third x) (cdr (assoc f1 map))))
                   ((and f2 (integerp (second x)))
                    (pushnew (second x) (cdr (assoc f2 map))))
                   ((and s1 (integerp (third x)) (>= (third x) 0))
                    (let ((k (third x)))
                      (pushnew (ash k (- (second s1))) (cdr (assoc (first s1) map)))
                      (pushnew (ldb (byte (second s1) 0) k) (cdr (assoc (third s1) map)))))
                   ((and s2 (integerp (second x)) (>= (second x) 0))
                    (let ((k (second x)))
                      (pushnew (ash k (- (second s2))) (cdr (assoc (first s2) map)))
                      (pushnew (ldb (byte (second s2) 0) k) (cdr (assoc (third s2) map))))))))))
      (dolist (p map map)
        (let ((w (third (find (car p) (insn-fields insn) :key #'first))))
          (setf (cdr p) (sort (if (integerp w)
                                  (remove-if-not (lambda (k) (< -1 k (ash 1 w))) (cdr p))
                                  (cdr p))
                              #'<))))))

  (defun guest-register-thresholds (insn &optional (body (insn-canon insn)))
    "alist ((field k1 k2 ...) ...) of integer split thresholds K (0 < K < 2^width)
     where BODY compares multi-bit register field FIELD with <, <=, > or >= against
     a constant, normalized to the (< FIELD K) / (>= FIELD K) boundary"
    (let* ((fields (remove-if-not (lambda (f)
                                    (let ((spec (find f (insn-fields insn) :key #'first)))
                                      (and spec (> (third spec) 1))))
                                  (guest-register-fields insn body)))
           (map (mapcar #'list fields)))
      (flet ((note (f k)
               (let ((w (third (find f (insn-fields insn) :key #'first))))
                 (when (and (integerp w) (< 0 k (ash 1 w)))
                   (pushnew k (cdr (assoc f map)))))))
        (walk-with-field-aliases
         body fields
         (lambda (x aliases)
           (when (and (member (car x) '(< <= > >=)) (= (length x) 3))
             (let ((f1 (resolve-field-alias (second x) aliases fields))
                   (f2 (resolve-field-alias (third x) aliases fields)))
               (cond ((and f1 (integerp (third x)))
                      (note f1 (if (member (car x) '(< >=)) (third x) (1+ (third x)))))
                     ((and f2 (integerp (second x)))
                      (note f2 (if (member (car x) '(> <=)) (second x) (1+ (second x)))))))))))
      (dolist (p map map)
        (setf (cdr p) (sort (cdr p) #'<)))))

  (defvar *register-field-names* (make-hash-table :test 'eq)
    "an ISA -> the names of its instructions' multi-bit register fields, sorted")

  (defun register-field-names (isa)
    "the names of ISA's multi-bit register fields, made once per ISA: an empty
     list (the 6502's) is kept too"
    (multiple-value-bind (names made) (gethash isa *register-field-names*)
      (if made
          names
          (setf (gethash isa *register-field-names*)
                (sort (remove-duplicates
                       (loop for i in (isa-insn-list isa)
                             append (loop for f in (guest-register-fields i)
                                          for spec = (find f (insn-fields i) :key #'first)
                                          when (and spec (> (third spec) 1))
                                            collect (symbol-name f)))
                       :test #'string=)
                      #'string<)))))

  (defun guest-tested-flag-fields (insn)
    "1-bit flag fields of INSN (excluding split high-register bits) that INSN's
     canonical body tests in IF/WHEN/UNLESS/CASE/ECASE/COND"
    (let ((regs (guest-register-fields insn)))
      (remove-if-not (lambda (f)
                       (and (not (member f regs))
                            (guest-flag-field-p insn f)))
                     (tested-insn-fields (mapcar #'first (insn-fields insn)) (insn-canon insn)))))

  (defun guest-assumptions (insn)
    "the base assumptions ((field . value) ...), in INSN's field order: a
     register field its value (the place of its name among the ISA's
     multi-bit register field names, from 1; 0 for a 1-bit high-register
     piece), a flag field 0, a mode field its first register mode"
    (let ((regs (guest-register-fields insn)) (names (register-field-names (insn-isa insn))))
      (loop for f in (insn-fields insn)
            when (member (first f) regs)
              collect (cons (first f)
                            (if (= (third f) 1)
                                0
                                (1+ (position (symbol-name (first f)) names :test #'string=))))
            else when (guest-flag-field-p insn (first f)) collect (cons (first f) 0)
            else when (guest-mode-field-p insn (first f))
                   collect (cons (first f) (first (guest-mode-field-modes insn (first f)))))))

  (defun guest-variant-assumptions (insn)
    "the assumptions plans are made under: the base ones, each with one
     field changed (a flag field set, a register field set to each special
     constant it tests, e.g. 0 for PowerPC (RA|0) or 31 for A64 XZR, a mode
     field set to each other mode of its register field: the 680x0's An),
     and each split high-register pair set together to each special constant
     it tests (e.g. Thumb16 d:1 + rd:3 = 15)"
    (let* ((base (guest-assumptions insn))
           (specials (guest-register-specials insn))
           (thresholds (guest-register-thresholds insn))
           (singles
             (cons base
                   (loop for a in base
                         append (cond ((guest-flag-field-p insn (car a))
                                       (list (cons (cons (car a) 1) (remove a base))))
                                      ((guest-mode-field-p insn (car a))
                                       (loop for k in (guest-mode-field-modes insn (car a))
                                             unless (= k (cdr a))
                                               collect (cons (cons (car a) k) (remove a base))))
                                      (t
                                       (let* ((ks (cdr (assoc (car a) specials)))
                                              (ts (loop for tk in (cdr (assoc (car a) thresholds))
                                                        for alt = (if (< (cdr a) tk) tk (1- tk))
                                                        unless (or (= alt (cdr a)) (member alt ks))
                                                          collect alt)))
                                         (loop for k in (remove-duplicates (append ks ts))
                                               collect (cons (cons (car a) k) (remove a base)))))))))
           (splits nil))
      (dolist (sp (guest-split-registers insn))
        (destructuring-bind ((hi shift lo) . ks) sp
          (let ((bh (assoc hi base)) (bl (assoc lo base))
                (wh (third (find hi (insn-fields insn) :key #'first)))
                (wl (third (find lo (insn-fields insn) :key #'first))))
            (when (and bh bl (integerp wh) (integerp wl))
              (dolist (k ks)
                (let ((kh (ash k (- shift)))
                      (kl (ldb (byte shift 0) k)))
                  (when (and (< -1 kh (ash 1 wh)) (< -1 kl (ash 1 wl))
                             (not (and (eql (cdr bh) kh) (eql (cdr bl) kl))))
                    (let ((cand (cons (cons hi kh) (cons (cons lo kl) (remove bh (remove bl base))))))
                      (unless (or (member cand singles :test #'equal)
                                  (member cand splits :test #'equal))
                        (push cand splits))))))))))
      (append singles (nreverse splits))))

  (defvar *state-fields* (make-hash-table :test 'eq) "an ISA -> its STATE-FIELDS")

  (defun state-fields (isa)
    "((accessor slot . bits) ...): STATE-INT-FIELDS (core), each slot a symbol in :isel: a register the
     description keeps as a plain field (the CDC 6600's RA, FL, EM). Liz: \"(b)\", every arch's, not a rule of one"
    (multiple-value-bind (hit there) (gethash isa *state-fields*)
      (if there
          hit
          (setf (gethash isa *state-fields*)
                (mapcar (lambda (f) (list* (first f) (guest-slot-sym (second f)) (cddr f))) (state-int-fields isa))))))

  (defun guest-pc-width (isa)
    "width in bits of ISA's guest PC from DEFCONTROL (:addr-width), or nil when undeclared"
    (let ((ctrl (find-control isa nil)))
      (and ctrl (getf ctrl :pc) (integerp (getf ctrl :addr-width)) (getf ctrl :addr-width))))

  (defun guest-static-pc (isa expr)
    "rewrite every occurrence of ISA's DEFCONTROL :pc place (e.g. (m6502-pc cpu)) in EXPR
     to the translation-time static field symbol PC"
    (let* ((ctrl (find-control isa nil))
           (pc-place (and ctrl (getf ctrl :pc))))
      (if (null pc-place)
          expr
          (labels ((walk (x)
                     (cond ((equal x pc-place) 'pc)
                           ((atom x) x)
                           ((eq (car x) 'quote) x)
                           (t (cons (walk (car x)) (mapcar #'walk (cdr x)))))))
            (walk expr)))))

  (defun guest-static-field-widths (insn &key (include-pc t))
    "((field . width) ...) for INSN's fields, prepending (pc . addr-width) when INCLUDE-PC
     is true and INSN's ISA declares DEFCONTROL :pc and :addr-width"
    (let ((fields (mapcar (lambda (f) (cons (first f) (third f))) (insn-fields insn)))
          (pw (and include-pc (guest-pc-width (insn-isa insn)))))
      (if (and pw (not (assoc 'pc fields)))
          (cons (cons 'pc pw) fields)
          fields)))

  (defun guest-writes (insn assume &key traps static-pc canon)
    "what INSN writes (symexec of its canonical body, or CANON) under the field values
     ASSUME, latest first; with TRAPS, SYMEXEC-TRAPS's: the writes when no
     trap condition holds, and those conditions. Under *SX-STATE-VIEW* a scalar field of the state
     (STATE-FIELDS) is a slot and DEFCONTROL's places are PC and the slot NPC; with STATIC-PC,
     DEFCONTROL's :pc place reads as the translation-time static symbol PC even outside *SX-STATE-VIEW*"
    (let* ((*assume* assume)
           (view *sx-state-view*)
           (*sx-state-fields* (and view (mapcar (lambda (f) (cons (first f) (second f))) (state-fields (insn-isa insn)))))
           (ctrl (and (or view static-pc) (find-control (insn-isa insn) nil)))
           (*sx-control* (cond ((and view ctrl (consp (getf ctrl :pc)) (consp (getf ctrl :npc)))
                                (cons (getf ctrl :pc) (getf ctrl :npc)))
                               ((and static-pc ctrl (consp (getf ctrl :pc)))
                                (cons (getf ctrl :pc) nil))
                               (t nil)))
           (body (or canon (insn-canon insn))))
      (if traps (symexec-traps body) (symexec body))))

  (defun guest-guards (insn writes &optional (base (guest-assumptions insn)))
    "the tests on INSN's fields under which what it writes (WRITES, a function
     of the instruction and the assumptions) is what the assumptions BASE
     gave: each assumption is changed in turn (a flag to its other value, a
     register field to each special constant it tests and to each other
     register field, a special constant to a fresh non-special register, a
     mode field to each other mode), and one that changes the writes becomes
     a guard: (= rc 0), (/= ra 0), (/= rd 31), (/= ra rt), (= ra 0),
     (= rd 31), (= em 1). A mode field is no register: no register field is
     tried at its value"
    (let ((w0 (funcall writes insn base))
          (specials (guest-register-specials insn))
          (thresholds (guest-register-thresholds insn))
          (guards nil))
      (dolist (a base)
        (let* ((f (car a)) (v (cdr a))
               (ks (cdr (assoc f specials)))
               (tks (cdr (assoc f thresholds))))
          (flet ((try (alt guard)
                   (unless (or (member guard guards :test #'equal)
                               (alpha-equal (funcall writes insn (cons (cons f alt) (remove a base))) w0))
                     (push guard guards))))
            (cond ((guest-flag-field-p insn f) (try (- 1 v) `(= ,f ,v)))
                  ;; a mode field: each other mode of its width
                  ((guest-mode-field-p insn f)
                   (let ((w (third (find f (insn-fields insn) :key #'first))))
                     (dotimes (k (ash 1 w))
                       (unless (= k v) (try k `(= ,f ,v))))))
                  ;; an operand specifier: its mode 0, and each other
                  ;; register its low bits can name (the PDP-11's R7, the PC)
                  ((find-specifier (insn-isa insn) f)
                   (let ((n (ash 1 (find-specifier (insn-isa insn) f))))
                     (unless (= (nth-value 1 (find-specifier (insn-isa insn) f)) 0)
                       (push `(< ,f ,n) guards))
                     (dotimes (k n)
                       (unless (= k v)
                         (let ((b (find-if (lambda (b) (and (not (eq b a)) (= (cdr b) k)
                                                            (not (guest-flag-field-p insn (car b)))
                                                            (not (guest-mode-field-p insn (car b)))))
                                           base)))
                           (try k (cond ((null b) `(/= ,f ,k))
                                        ((string< (symbol-name f) (symbol-name (car b))) `(/= ,f ,(car b)))
                                        (t `(/= ,(car b) ,f)))))))))
                  ((member v ks)
                   (let ((fresh (loop for r from 1
                                      unless (or (member r ks) (find r base :key #'cdr))
                                        return r)))
                     (try fresh `(= ,f ,v))))
                  (t
                   (dolist (k ks) (try k `(/= ,f ,k)))
                   (dolist (tk tks)
                     (if (>= v tk)
                         (try (1- tk) `(>= ,f ,tk))
                         (try tk `(< ,f ,tk))))
                   (dolist (b base)
                     (let ((bks (cdr (assoc (car b) specials))))
                       (unless (or (eq b a) (guest-flag-field-p insn (car b)) (guest-mode-field-p insn (car b))
                                   (member (cdr b) bks)
                                   (some (lambda (tk)
                                           (let ((tg (if (>= v tk) `(>= ,f ,tk) `(< ,f ,tk))))
                                             (and (member tg guards :test #'equal)
                                                  (not (eq (>= (cdr b) tk) (>= v tk))))))
                                         tks))
                         (try (cdr b) (if (string< (symbol-name f) (symbol-name (car b)))
                                          `(/= ,f ,(car b))
                                          `(/= ,(car b) ,f)))))))))))
      ;; split high-register expressions (e.g. Thumb16 d:1 + rd:3): test combined specials
      ;; when neither piece alone matches the special's value in BASE
      (dolist (sp (guest-split-registers insn) (nreverse guards))
        (destructuring-bind ((hi shift lo) . ks) sp
          (let ((bh (assoc hi base)) (bl (assoc lo base))
                (wh (third (find hi (insn-fields insn) :key #'first)))
                (wl (third (find lo (insn-fields insn) :key #'first))))
            (when (and bh bl (integerp wh) (integerp wl))
              (dolist (k ks)
                (let ((kh (ash k (- shift)))
                      (kl (ldb (byte shift 0) k)))
                  (when (and (< -1 kh (ash 1 wh)) (< -1 kl (ash 1 wl))
                             (/= (cdr bh) kh) (/= (cdr bl) kl))
                    (let ((guard `(/= (logior (ash ,hi ,shift) ,lo) ,k))
                          (alt (cons (cons hi kh) (cons (cons lo kl) (remove bh (remove bl base))))))
                      (unless (or (member guard guards :test #'equal)
                                  (alpha-equal (funcall writes insn alt) w0))
                        (push guard guards))))))))))))

  (defvar *guest-value-widths* nil
    "true where a pair holds each guest register as its value, zero-extended in the host's (src/rec's pairs onto
     x86-64 keep a 32-bit GPR so): GUEST-UWIDTH-LEAF then gives a GPR its file's width (FILE-VALUE-WIDTH). Nil: its
     slot's storage, the view of a pair that holds another image of it (mipsmips.lisp: the R3000A's GPRs as 64-bit
     sign-extended values)")

  (defun guest-uwidth-leaf (insn)
    "a function giving the width of a leaf of INSN's expressions: a GPR its
     file's storage (with *GUEST-VALUE-WIDTHS*, its width: FILE-VALUE-WIDTH),
     a field of INSN its own, PC its DEFCONTROL :addr-width; nil for others"
    (let* ((gpr (find :gpr (core::find-regs (insn-isa insn)) :key #'core::rf-role))
           (w (and gpr (if *guest-value-widths*
                           (file-value-width (insn-isa insn) gpr)
                           (or (core::rf-storage gpr) (core::rf-width gpr)))))
           (fpr (find :fpr (core::find-regs (insn-isa insn)) :key #'core::rf-role))
           (fw (and fpr (or (core::rf-storage fpr) (core::rf-width fpr))))
           (pw (guest-pc-width (insn-isa insn))))
      (lambda (x)
        (cond ((and (consp x) (eq (car x) :reg)) (and (integerp w) w))
              ((and fpr (consp x) (eq (car x) :rf) (eq (second x) (core::rf-name fpr)))
               (and (integerp fw) fw))
              ((symbolp x)
               (or (third (find x (insn-fields insn) :key #'first))
                   (and (eq x 'pc) pw)))
              (t nil)))))

  (defun target-old-leaf (target)
    "leaf expression reading TARGET's own value, or nil"
    (case (car target)
      (:gpr (list :reg (second target)))
      (:rf target)
      (:slot (list :slot (second target)))
      (t nil)))

  ;; a place a pair's front has no target for may still be written only
  ;; under static conditions (an exception for an unknown SPR, PowerPC's
  ;; mtspr): the instruction is native where it keeps its value
  (defun static-unchanged (old v)
    "a static test under which V, a place's new value, is its OLD value (t:
     always), or nil when there is none"
    (cond ((equal v old) t)
          ((and (consp v) (eq (car v) 'if) (= (length v) 4) (static-p (second v)))
           (let ((a (static-unchanged old (third v))) (b (static-unchanged old (fourth v))))
             (cond ((and (eq a t) (eq b t)) t)
                   ((and (null a) (null b)) nil)
                   ((null a) (if (eq b t) `(not ,(second v)) `(and (not ,(second v)) ,b)))
                   ((null b) (if (eq a t) (second v) `(and ,(second v) ,a)))
                   (t `(if ,(second v) ,a ,b)))))
          (t nil)))

  ;; the width of a leaf of a CPU pair's expressions (the cover's
  ;; *UWIDTH-LEAF*), the same for every guest: a register its width, a state
  ;; slot its own, a field its own, and a static value the bits of its range
  (defun static-uwidth-leaf (x slots reg-width)
    "the width of leaf X: a GPR or a register held in the state (:reg, :fpr)
     REG-WIDTH, a slot of SLOTS ((name . width) ...) its width, a field its
     width (*FIELD-WIDTHS*), a static value, a shift of one by a static
     count or a field put in at a static place the bits of its range; else
     nil"
    (cond ((and (consp x) (member (car x) '(:reg :fpr))) reg-width)
          ((and (consp x) (eq (car x) :slot)) (cdr (assoc (second x) slots)))
          ((symbolp x) (cdr (assoc x *field-widths*)))
          ((and (consp x) (static-p x))
           (multiple-value-bind (lo hi) (const-range x)
             (and lo (>= lo 0) (max 1 (integer-length hi)))))
          ;; a shift by a static count
          ((and (consp x) (eq (car x) 'ash) (static-p (third x)) (not (integerp (third x))))
           (let ((w (uwidth (second x))))
             (multiple-value-bind (lo hi) (const-range (third x))
               (and w lo (max 1 (+ w hi))))))
          ;; a field put in at a static place
          ((and (consp x) (eq (car x) 'dpb) (consp (third x)) (eq (car (third x)) 'byte)
                (integerp (second (third x))) (static-p (third (third x))))
           (let ((w (uwidth (fourth x))))
             (multiple-value-bind (lo hi) (const-range (third (third x)))
               (and w lo (>= lo 0) (max w (+ (second (third x)) hi))))))
          (t nil)))

  ;; ---- lane maps ---------------------------------------------------------------------

  (defun lane-map (value fields &key (width 32) (operand-p (constantly t)) static)
    "-> the lane variables, the lane body and the operands of VALUE, what a
     vector instruction writes, when it is a map of WIDTH-bit lanes (a VMAP,
     or a whole-register bitwise form) whose operands OPERAND-P accepts; its
     immediates (uses of FIELDS, ((name . width) ...), that are no lane's)
     lifted into splatted operands, its float constants their bits; nil
     otherwise. STATIC: a pair translates one instruction word, so its
     fields are known values: they stay in the body as static leaves (the
     cover decides a test on them at translation, *STATIC-P*), not lifted"
    (let* ((v (or (bitwise-as-lanes value) value)) (parts (vmap-parts v)))
      (when (and parts (= (first parts) width))
        (destructuring-bind (w params body args)
            (if static parts (vmap-parts (lift-immediates v (mapcar #'car fields) fields)))
          (declare (ignore w))
          (when (every operand-p args)
            (values params (float-literals body) args)))))))
