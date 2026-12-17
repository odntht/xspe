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
  (export '(guest-register-fields guest-register-specials guest-flag-field-p guest-mode-field-p guest-assumptions
            guest-variant-assumptions guest-combined-assumptions guest-writes guest-guards field-position
            guest-pc-width guest-static-pc guest-static-field-widths
            merge-field-writes
            guest-uwidth-leaf file-value-width *guest-value-widths* guest-scratch-registers static-uwidth-leaf static-unchanged lane-write lane-map
            join-views join-view-fold join-view-unfold join-view-write
            +loaded-reg+ +loaded-high-reg+))

  ;; A guest's glue that loads a value itself (a MIPS load: src/rec/mips.lisp) gives its plans the bits as a
  ;; register of these numbers, above every guest's GPRs (src/rec/emit.lisp refuses a guest with as many):
  ;; one number means one thing in every guest's plans
  (defconstant +loaded-reg+ #x400 "the register a plan reads a value its guest's glue loaded as")
  (defconstant +loaded-high-reg+ (+ +loaded-reg+ 32)
    "its high half, on a host that holds a register as halves (a GPR's is its number + 32: mipsi386.lisp)")

  (defun asm-operand-names (insn)
    "the names of the fields INSN's assembler form takes as operands"
    (let ((out nil))
      (labels ((walk (x) (cond ((and x (symbolp x)) (push (symbol-name x) out))
                               ((consp x) (mapc #'walk x)))))
        (walk (cdr (insn-asm insn))))
      out))

  (defun guest-flag-field-p (insn f)
    "is field F of INSN a flag field: 1 bit wide, not an operand of its assembler form?"
    (let ((spec (find f (insn-fields insn) :key #'first)))
      (and spec (= (third spec) 1)
           (not (member (symbol-name f) (asm-operand-names insn) :test #'string=)))))

  (defun load-delay-place (insn)
    "the place where a load in flight of INSN's ISA leaves its register, or nil"
    (getf (getf (find-control (insn-isa insn) nil) :load-delay) :reg))

  (defun resolve-field-alias (x aliases fields)
    "the field symbol in FIELDS that X names directly or through LET aliases,
     or nil; a LET name bound to anything but a field hides the field of
     that name (A32's (let ((n (logior (ash n 3) rn))) ...) reads no field N)"
    (let* ((a (assoc x aliases))
           (y (if a (cdr a) x)))
      (and y (member y fields) y)))

  (defun walk-with-field-aliases (body fields fn)
    "walk BODY tracking trivial LET/LET* aliases of FIELDS, calling (FN form aliases)
     at every non-quoted cons form"
    (labels ((walk (x aliases)
               (when (and (consp x) (not (eq (car x) 'quote)))
                 (cond ((and (member (car x) '(let let*)) (listp (second x)))
                        (let ((next aliases))
                          (dolist (b (second x))
                            (when (consp b)
                              (let ((init (second b)) (env (if (eq (car x) 'let*) next aliases)))
                                (walk init env)
                                (let ((f (resolve-field-alias init env fields)))
                                  (if f
                                      (push (cons (first b) f) next)
                                      (push (cons (first b) nil) next))))))
                          (dolist (form (cddr x)) (walk form next))))
                       (t
                        (funcall fn x aliases)
                        (when (null (cdr (last x)))
                          (dolist (sub (cdr x)) (walk sub aliases))))))))
      (dolist (form body) (walk form nil))))

  (defun guest-register-fields (insn &optional (body (insn-canon insn)))
    "the fields of INSN that BODY uses as register numbers (directly or through
     LET aliases such as A64's xreg/set-x), in field order"
    (let ((fields (mapcar #'first (insn-fields insn))) (ld (load-delay-place insn)) (used nil)
          (isa (insn-isa insn)))
      (walk-with-field-aliases
       body fields
       (lambda (x aliases)
         (cond ((eq (car x) :reg)
                (let ((f (resolve-field-alias (second x) aliases fields)))
                  (when f (pushnew f used))))
               ;; a register of another operand file (host.lisp: the :fpr file, the CDC 6600's A and B)
               ((and (eq (car x) :rf) (consp (cdr x)) (symbolp (second x)) (consp (cddr x))
                     (operand-file (second x) isa))
                (let ((f (resolve-field-alias (third x) aliases fields)))
                  (when f (pushnew f used))))
               ((and ld (eq (car x) 'setf))
                (loop for (place v) on (cdr x) by #'cddr
                      for f = (and (equal place ld) (resolve-field-alias v aliases fields))
                      when f do (pushnew f used))))))
      (remove-if-not (lambda (f) (member f used)) fields)))

  (defun guest-register-specials (insn &optional (body (insn-canon insn)))
    "alist ((field k1 k2 ...) ...) of integer register constants K that BODY
     compares register field FIELD against (e.g. 0 for PowerPC reg0, 31 for
     A64 XZR), plus the GPR file's declared :zero / :zero-reads when present,
     each one the field's width can hold (A32's 15, the pc, is no value of a
     Thumb low register's 3-bit field)"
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
                 (f2 (resolve-field-alias (third x) aliases fields)))
             (cond ((and f1 (integerp (third x)))
                    (pushnew (third x) (cdr (assoc f1 map))))
                   ((and f2 (integerp (second x)))
                    (pushnew (second x) (cdr (assoc f2 map)))))))))
      (dolist (p map map)
        (let ((w (third (find (car p) (insn-fields insn) :key #'first))))
          (setf (cdr p) (sort (if (integerp w)
                                  (remove-if-not (lambda (k) (< -1 k (ash 1 w))) (cdr p))
                                  (cdr p))
                              #'<))))))

  (defvar *register-field-names* (make-hash-table :test 'eq)
    "an ISA -> the names of its instructions' register fields, sorted")

  (defun register-field-names (isa)
    "the names of ISA's register fields, made once per ISA: an empty list (the 6502's) is kept too"
    (multiple-value-bind (names made) (gethash isa *register-field-names*)
      (if made
          names
          (setf (gethash isa *register-field-names*)
                (sort (remove-duplicates (loop for i in (isa-insn-list isa)
                                               append (mapcar #'symbol-name (guest-register-fields i)))
                                         :test #'string=)
                      #'string<)))))

  (defun guest-mode-field-p (insn f)
    "is field F of INSN the addressing mode of one of its register fields (DEFSPECIFIERS' :mode-of)?"
    (and (find-mode-field (insn-isa insn) f)
         (find (find-mode-field (insn-isa insn) f) (insn-fields insn)
               :key (lambda (x) (symbol-name (first x))) :test #'string=)
         t))

  (defun guest-mode-field-modes (insn f)
    "the modes of mode field F of INSN in which its register field is a register"
    (nth-value 1 (find-mode-field (insn-isa insn) f)))

  (defun guest-assumptions (insn)
    "the base assumptions ((field . value) ...), in INSN's field order: a
     register field its value (the place of its name among the ISA's
     register field names, from 1), a flag field 0, a mode field its first
     register mode"
    (let ((regs (guest-register-fields insn)) (names (register-field-names (insn-isa insn))))
      (loop for f in (insn-fields insn)
            when (member (first f) regs)
              collect (cons (first f) (1+ (position (symbol-name (first f)) names :test #'string=)))
            else when (guest-flag-field-p insn (first f)) collect (cons (first f) 0)
            else when (guest-mode-field-p insn (first f))
                   collect (cons (first f) (first (guest-mode-field-modes insn (first f)))))))

  (defun guest-variant-assumptions (insn)
    "the assumptions plans are made under: the base ones, and each with one
     field changed (a flag field set, a register field set to each special
     constant it tests, e.g. 0 for PowerPC (RA|0) or 31 for A64 XZR, a mode
     field set to each other mode of its register field: the 680x0's An)"
    (let ((base (guest-assumptions insn))
          (specials (guest-register-specials insn)))
      (cons base
            (loop for a in base
                  append (cond ((guest-flag-field-p insn (car a))
                                (list (cons (cons (car a) 1) (remove a base))))
                               ((guest-mode-field-p insn (car a))
                                (loop for k in (guest-mode-field-modes insn (car a))
                                      unless (= k (cdr a))
                                        collect (cons (cons (car a) k) (remove a base))))
                               (t
                                (loop for k in (cdr (assoc (car a) specials))
                                      collect (cons (cons (car a) k) (remove a base)))))))))

  (defun guest-combined-assumptions (base changes most &optional named)
    "BASE with every set of 2 to MOST of CHANGES ((field . value) ...) at once, no two on one field, and with
     NAMED (lists of field names) only a set whose fields one of them holds all of: the sets in the order of
     CHANGES, the smaller first"
    (let ((out nil))
      (labels ((pick (from n chosen)
                 (if (= n 0)
                     (when (or (null named)
                               (some (lambda (set) (every (lambda (c) (member (car c) set)) chosen)) named))
                       (push (append (reverse chosen)
                                     (remove-if (lambda (a) (assoc (car a) chosen)) base))
                             out))
                     (loop for tail on from
                           unless (assoc (car (car tail)) chosen)
                             do (pick (cdr tail) (- n 1) (cons (car tail) chosen))))))
        (loop for n from 2 to most do (pick changes n nil)))
      (nreverse out)))

  (defvar *state-fields* (make-hash-table :test 'eq) "an ISA -> its STATE-FIELDS")

  (defun state-fields (isa)
    "((accessor slot . bits) ...): the integer fields of ISA's state struct that no DEFREGS file and no
     DEFCONTROL place (PC, NPC) names, each a slot (in :isel) of its type's bits: a register the description
     keeps as a plain field (the CDC 6600's RA, FL, EM). Liz: \"(b)\", every arch's, not a rule of one"
    (multiple-value-bind (hit there) (gethash isa *state-fields*)
      (if there
          hit
          (setf (gethash isa *state-fields*)
                (let* ((info (find-isa isa)) (st (and info (core::isa-state info)))
                       (ctrl (find-control isa nil))
                       (taken (append (mapcar #'core::rf-slot (core::find-regs isa nil))
                                      (and ctrl (loop for k in '(:pc :npc)
                                                      for f = (getf ctrl k)
                                                      when (consp f) collect (car f))))))
                  (and st
                       (loop for (name type) in (core::struct-slot-specs st)
                             for bits = (core::int-type-bits type)
                             for acc = (find-symbol (concatenate 'string (symbol-name st) "-" (symbol-name name))
                                                    (symbol-package st))
                             when (and bits acc (not (member acc taken)))
                               collect (list* acc (guest-slot-sym name) bits))))))))

  (defun state-array-element-bits (isa acc)
    "the bits of an element of ISA's state slot whose accessor is ACC, an array its initform makes with an
     integer :element-type ((make-array 32 :element-type '(unsigned-byte 32)): the MIPS DR); nil else"
    (let* ((info (find-isa isa)) (st (and info (core::isa-state info))))
      (when st
        (dolist (s #+ctil (get st '%struct-slots)
                   #-ctil (mapcar (lambda (d) (list (clos:slot-definition-name d) (clos:slot-definition-initform d)))
                                  (clos:class-slots (find-class st)))
                   nil)
          (let ((a (find-symbol (concatenate 'string (symbol-name st) "-" (symbol-name (first s))) (symbol-package st)))
                (init (second s)))
            (when (eq a acc)
              (return
                (and (consp init) (eq (car init) 'make-array)
                     (let ((et (getf (cddr init) :element-type)))
                       (and (consp et) (eq (car et) 'quote) (core::int-type-bits (second et))))))))))))

  (defun state-read-width (isa x)
    "the bits of X, a read of ISA's state the description keeps outside DEFREGS, by its declaration: (ACC
     CPU) of an integer slot (STATE-FIELDS: the MIPS LLBIT, 8; IC, 32), or (aref (ACC CPU) i) of an array slot
     (STATE-ARRAY-ELEMENT-BITS); nil for anything else"
    (cond ((and (consp x) (symbolp (car x)) (= (length x) 2) (symbolp (second x)))
           (cddr (assoc (car x) (state-fields isa))))
          ((and (consp x) (eq (car x) 'aref) (= (length x) 3) (consp (second x)) (= (length (second x)) 2)
                (symbolp (car (second x))) (symbolp (second (second x))))
           (state-array-element-bits isa (car (second x))))))

  (defun declared-call-width (x)
    "the bits of X, a call whose declaration gives its result's width: a DEFCALL's result bits, or a bus
     read's (DEFBUS: :bus-read-bits on its name, a machine's own definition of it too); nil for any other"
    (and (consp x) (symbolp (car x)) (car x)
         (let ((info (core:find-call (car x))))
           (or (and info (core:call-result-bits info))
               (let ((n (get (car x) :bus-read-bits))) (and (integerp n) n))))))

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

  (defun guest-writes (insn assume &key traps static-pc)
    "what INSN writes (symexec of its canonical body) under the field values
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
                               (t nil))))
      (if traps (symexec-traps (insn-canon insn)) (symexec (insn-canon insn)))))

  (defun alpha-equal (a b &optional (pairs (list nil)))
    "are A and B the same expression up to the names of their uninterned
     symbols, one for one? Each expansion of a macro names its LAMBDA's and
     LET's variables afresh (GENSYM), so two symexecs of one instruction
     differ by those names only"
    (cond ((and (symbolp a) (symbolp b) a b (null (symbol-package a)) (null (symbol-package b)))
           (let ((ab (assoc a (car pairs))) (ba (rassoc b (car pairs))))
             (cond (ab (eq (cdr ab) b))
                   (ba nil)
                   (t (push (cons a b) (car pairs)) t))))
          ((and (consp a) (consp b))
           (and (alpha-equal (car a) (car b) pairs) (alpha-equal (cdr a) (cdr b) pairs)))
          (t (equal a b))))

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
          (guards nil))
      (dolist (a base (nreverse guards))
        (let* ((f (car a)) (v (cdr a))
               (ks (cdr (assoc f specials))))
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
                   (dolist (b base)
                     (let ((bks (cdr (assoc (car b) specials))))
                       (unless (or (eq b a) (guest-flag-field-p insn (car b)) (guest-mode-field-p insn (car b))
                                   (member (cdr b) bks))
                         (try (cdr b) (if (string< (symbol-name f) (symbol-name (car b)))
                                          `(/= ,f ,(car b))
                                          `(/= ,(car b) ,f)))))))))))))

  (defun field-position (isa place)
    "-> width and position (a number, or an expression on fields for an
     element of an arrayed field) of PLACE, (:flag F f [i]) of ISA's
     registers; nil when it is none"
    (let* ((file (and (consp place) (eq (car place) :flag) (core::regs-file isa (second place) nil)))
           (spec (and file (core::rf-field file (third place)))))
      (when spec
        (destructuring-bind (name lsb width count stride) spec
          (declare (ignore name))
          (let ((i (fourth place)))
            (values width
                    ;; element i of an arrayed field, as an MSB-0 manual spells
                    ;; it ((- 31 bi) for a PowerPC CR bit bi)
                    (cond ((null count) lsb)
                          ((integerp i) (+ lsb (* i stride)))
                          ((= stride -1) `(- ,lsb ,i))
                          ((< stride 0) `(- ,lsb (* ,(- stride) ,i)))
                          ((= stride 1) `(+ ,lsb ,i))
                          (t `(+ ,lsb (* ,stride ,i))))))))))

  (defun merge-field-writes (isa w)
    "W (SYMEXEC's writes, newest first) with each register's field writes
     folded into one write of the register, (:place (:rf F)), at the place of
     its last write: the register as the instruction leaves it"
    (let ((regs nil))
      (dolist (p w)
        (let ((place (and (consp (car p)) (eq (car (car p)) :place) (second (car p)))))
          (when (field-position isa place) (pushnew (second place) regs :test #'equal))))
      (dolist (f regs w)
        (let* ((mine (lambda (p) (and (consp (car p)) (eq (car (car p)) :place) (consp (second (car p)))
                                      (member (car (second (car p))) '(:rf :flag))
                                      (equal (second (second (car p))) f))))
               (value (list :rf f)))
          ;; in program order: a whole write replaces, a field write puts its bits in
          (dolist (p (reverse (remove-if-not mine w)))
            (if (eq (car (second (car p))) :rf)
                (setq value (cdr p))
                (multiple-value-bind (width pos) (field-position isa (second (car p)))
                  (setq value `(dpb ,(cdr p) (byte ,width ,pos) ,value)))))
          (let ((at (position-if mine w)))
            (setq w (append (remove-if mine (subseq w 0 at))
                            (list (cons (list :place (list :rf f)) value))
                            (remove-if mine (subseq w at)))))))))

  (defun guest-scratch-registers (isa)
    "the names of ISA's registers DEFREGS declares :scratch: written and
     read within one instruction, so their writes are no result"
    (mapcar #'core::rf-name (remove-if-not #'core::rf-scratch (core::find-regs isa))))

  ;; A register of two files' same-numbered registers, a DEFREGS :join view (core/regs.lisp: the R5900's
  ;; 128-bit GPR, gprq, is gpr below gprhi), is one value to a plan: a leaf and a target (:rf VIEW n) of the
  ;; view's width, as a register of a vector file is (the PPU's (:rf vr n)). CANON reads a view as its parts'
  ;; bits, (logior (ash HIGH w) LOW); JOIN-VIEW-FOLD reads them back as the view, so a vector host's tiles
  ;; cover it whole, and JOIN-VIEW-UNFOLD gives a plan's view its parts again for a proof (PROVE reads no
  ;; view). A part of the :gpr file is (:reg n), as CANON-REG gives it. A recompiler reads and writes the
  ;; view through its parts (src/rec/vec.lisp, REC-VJOIN-IN and -OUT).
  (defun join-views (isa)
    "-> ((view low high low-width) ...): ISA's :join views of two files (their names), the low file's width;
     a view whose parts' widths for ISA's model are not its own is none"
    (let ((core::*isa-context* isa))
      (loop for v in (core::regs-views isa)
            for parts = (core::rf-join v)
            for (lw hw) = (and parts (= (length parts) 2)
                               (mapcar (lambda (p) (core::static-value (core::rf-width (core::regs-file isa p)) nil))
                                       parts))
            when (and (integerp lw) (integerp hw) (eql (+ lw hw) (core::static-value (core::rf-width v) nil)))
              collect (list (core::rf-name v) (first parts) (second parts) lw))))

  (defun join-part (isa file n)
    "the leaf of register N of ISA's file FILE as CANON gives it: (:reg n) for the :gpr file"
    (let ((f (core::regs-file isa file)))
      (if (eq (core::rf-role f) :gpr) (list :reg n) (list :rf (core::rf-name f) n))))

  (defun join-part-p (x isa file n)
    "is X register N of ISA's file FILE, as CANON gives it?"
    (let ((p (join-part isa file n)))
      (and (consp x) (eq (car x) (car p)) (= (length x) (length p)) (equal (car (last x)) n)
           (or (eq (car x) :reg) (core::same-name-p (second x) (second p))))))

  (defun join-view-fold (e isa)
    "E with each (logior (ash HIGH w) LOW), the parts of a register of one of ISA's :join views, as (:rf VIEW n)"
    (let ((views (join-views isa)))
      (labels ((reg-n (x) (and (consp x) (case (car x)
                                           (:reg (and (= (length x) 2) (list (second x))))
                                           (:rf (and (= (length x) 3) (list (third x)))))))
               (one (h l)
                 (and (consp h) (eq (car h) 'ash) (= (length h) 3)
                      (let ((n (reg-n l)))
                        (and n (loop for (v lo hi lw) in views
                                     thereis (and (eql (third h) lw) (join-part-p l isa lo (car n))
                                                  (join-part-p (second h) isa hi (car n))
                                                  (list :rf v (car n))))))))
               (walk (e)
                 (cond ((atom e) e)
                       ((and (eq (car e) 'logior) (= (length e) 3)
                             (or (one (second e) (third e)) (one (third e) (second e)))))
                       (t (cons (walk (car e)) (walk (cdr e)))))))
        (if views (walk e) e))))

  (defun join-view-unfold (e isa)
    "E with each (:rf VIEW n) of one of ISA's :join views as its parts, (logior (ash HIGH w) LOW)"
    (let ((views (join-views isa)))
      (labels ((walk (e)
                 (cond ((atom e) e)
                       ((and (eq (car e) :rf) (= (length e) 3) (symbolp (second e))
                             (find (second e) views :key #'first :test #'core::same-name-p))
                        (destructuring-bind (v lo hi lw) (find (second e) views :key #'first :test #'core::same-name-p)
                          (declare (ignore v))
                          `(logior (ash ,(join-part isa hi (third e)) ,lw) ,(join-part isa lo (third e)))))
                       (t (cons (walk (car e)) (walk (cdr e)))))))
        (if views (walk e) e))))

  (defun join-view-write (isa low-file high-file n low high)
    "-> the target (:rf VIEW n) and the whole value X when register N of LOW-FILE gets LOW and of HIGH-FILE
     HIGH, the parts of one of ISA's :join views given (wrap w X) and (wrap w' (ash X (- w))); else nil"
    (let ((x (and (consp low) (eq (car low) 'wrap) (= (length low) 3) (third low))))
      (loop for (v lo hi lw) in (join-views isa)
            when (and x (core::same-name-p lo low-file) (core::same-name-p hi high-file) (eql (second low) lw)
                      (consp high) (eq (car high) 'wrap) (equal (third high) `(ash ,x ,(- lw))))
              return (values (list :rf v n) x))))

  (defvar *guest-value-widths* nil
    "true where a pair holds each guest register as its value, zero-extended in the host's (src/rec's pairs onto
     x86-64 keep a 32-bit GPR so): GUEST-UWIDTH-LEAF then gives a GPR its file's width (FILE-VALUE-WIDTH). Nil: its
     slot's storage, the view of a pair that holds another image of it (mipsmips.lisp: the R3000A's GPRs as 64-bit
     sign-extended values)")

  (defun file-value-width (isa f)
    "the bits a register of file F of ISA holds as every write gives it (DEFREGS: set-reg's value is already of
     the file's width): its width, a model's form ((model-value :xlen), MIPS's 32 or 64) resolved for ISA's
     model; its slot's storage when the width is no number"
    (let* ((wf (core::rf-width f))
           (m (and (consp wf) (eq (car wf) 'core::model-value) (core::isa-model isa nil)))
           (w (if m (getf (core::find-model m) (second wf)) wf)))
      (if (integerp w) w (core::rf-storage f))))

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

  (defun lane-write (body &optional writes)
    "the value of BODY's one form when it writes a register: (setf (:reg f)
     V), or (W V) for W one of WRITES (the names of a guest's own write
     forms, the RSX programs' VP-VEC-WRITE ...); nil otherwise"
    (let ((form (and (= (length body) 1) (car body))))
      (cond ((and (consp form) (eq (car form) 'setf) (consp (second form)) (eq (car (second form)) :reg)
                  (= (length form) 3))
             (third form))
            ((and (consp form) (symbolp (car form)) (member (symbol-name (car form)) writes :test #'string=)
                  (= (length form) 2))
             (second form))
            (t nil))))

  (defun float-literals (x)
    "X with its float constants (FCONST) as their bits"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((eq (car x) 'fconst) (macroexpand-1 x))
          (t (mapcar #'float-literals x))))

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
