;;;; flagview.lisp - a guest's flags as registers of 0 or 1, and each write of it a result of its own.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the 6502 -> CDC 6600 pair's own front did (Maty's gap report), for any guest of the generic front
;;;; (front.lisp, which calls these): a host with no flags holds each guest flag in a register; D is a static
;;;; choice of the block; a write the front cannot take is refused alone. GUEST-SLOTS, GUEST-STATE-VIEW and
;;;; GUEST-EFFECTS read *FLAG-REGISTERS*, *STATIC-FLAGS* and *GUEST-EFFECTS-EACH*; VERIFY.LISP's STATE-ACCESS
;;;; reads a flag's slot as its bit. WRITEPLAN.LISP covers and proves each write.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(*flag-registers* *static-flags* *guest-effects-each* guest-flags-file guest-flag-fields
            guest-flag-field guest-gpr-held-width guest-static-flag guest-static-flag-guards guest-flag-view-writes)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *guest-effects-each* nil
    "when true, GUEST-EFFECTS keeps a write it cannot take as (:refused place . reason) among the others,
     in place of failing the instruction: each write a result of its own (GUEST-WRITE-PLANS)")

  ;; ---- the flags as registers -------------------------------------------------------
  ;; A host with no flags (the CDC 6600, MIPS, RISC-V, the Alpha) holds a guest's flag in a register of its
  ;; own, 0 or 1. For a guest of *FLAG-REGISTERS*, the front reads its :flags register (DEFREGS :role
  ;; :flags, one register: the 6502's P) so:
  ;;   - each flag (a field of one bit that an instruction writes alone: the 6502's C Z I D V N) is a slot
  ;;     of one bit, (:slot c), in the flags register's place among the slots (GUEST-SLOTS);
  ;;   - a write of a flag is a write of its slot, (:slot c 1); a write of the register whole (PLP, RTI) is
  ;;     one write for each flag, its bit of the value; a field that is no flag (the 6502's B and U, which
  ;;     no state holds apart) is no state of the view, and its write falls away;
  ;;   - a read of the register whole (PHP, BRK) is the flags at their positions (GUEST-STATE-VIEW).
  ;; A flag of *STATIC-FLAGS* (the 6502's D) is a static choice of the block: the front reads it as the
  ;; value given there, so the pair plans the block's variant for that value, and the variant's guard says
  ;; which (GUEST-STATIC-FLAG-GUARDS). The interpreter's state is the same: VERIFY.LISP's STATE-ACCESS
  ;; reads and writes a flag's slot as its bit of the register.

  (defvar *flag-registers* nil
    "the guest ISAs (their symbols) whose :flags register the front reads as its flags, each a slot of one
     bit (above). A pair or a test names its guest here")

  (defvar *static-flags* nil
    "((isa (flag . value) ...) ...): the flags of a guest of *FLAG-REGISTERS* that are a static choice of the
     block (the 6502's D, decimal mode), each read as VALUE (above)")

  (defvar *guest-flag-fields* (make-hash-table :test 'eq) "an ISA -> GUEST-FLAG-FIELDS's result")

  (defun guest-flags-file (isa)
    "ISA's :flags register (DEFREGS :role :flags, one register) when ISA is a guest of *FLAG-REGISTERS*, else nil"
    (and (member isa *flag-registers*)
         (find-if (lambda (f) (and (eq (core::rf-role f) :flags) (null (core::rf-count f)) (not (core::rf-scratch f))))
                  (core::find-regs isa nil))))

  (defun guest-flag-fields (isa)
    "((field slot position) ...): the flags of ISA's :flags register (GUEST-FLAGS-FILE), the fields of one bit
     that one of its instructions writes alone, in the order of their positions; nil for another ISA"
    (let ((file (guest-flags-file isa)))
      (when file
        (multiple-value-bind (hit there) (gethash isa *guest-flag-fields*)
          (if there
              hit
              (setf (gethash isa *guest-flag-fields*)
                    (let ((written nil))
                      (dolist (i (isa-insn-list isa))
                        (dolist (w (guest-writes i (guest-assumptions i)))
                          (let ((place (and (consp (car w)) (eq (car (car w)) :place) (second (car w)))))
                            (when (and (consp place) (eq (car place) :flag) (null (cdddr place))
                                       (core::same-name-p (second place) (core::rf-name file)))
                              (multiple-value-bind (width pos) (field-position isa place)
                                (when (and (eql width 1) (integerp pos))
                                  (pushnew (list (third place) (guest-slot-sym (third place)) pos) written
                                           :key #'first)))))))
                      (sort written #'< :key #'third))))))))

  (defvar *guest-gpr-held-widths* (make-hash-table :test 'eq) "an ISA -> GUEST-GPR-HELD-WIDTH's result")

  (defun zero-test-facts (test truth)
    "((x 1)) when TEST is (= x 0) or (= 0 x), false (TRUTH nil), and UWIDTH says x is never negative: x is
     then at least 1 (a divisor the else arm of its zero test reads: the Allegrex's DIVU); else nil. For the
     held-width scan alone (UWIDTH-BY-ARMS): as a fact of TEST-RANGES, which every cover reads, a lower bound
     with no upper one made SIMP overflow in the PPU's rlwimi"
    (and (not truth) (consp test) (eq (car test) '=) (= (length test) 3)
         (let ((x (cond ((eql (third test) 0) (second test)) ((eql (second test) 0) (third test)))))
           (and (consp x) (uwidth x) (list (list* x 1 nil))))))

  (defun uwidth-by-arms (x)
    "UWIDTH of X, each arm of a choice in it read under what the choice's test says there (TEST-RANGES, and
     ZERO-TEST-FACTS, in *RANGE-FACTS*), as RANGE-ASSUME reads them: the larger of the arms', nil where an
     arm has none (a quotient of the else arm of its divisor's zero test, the Allegrex's DIVU)"
    (if (and (consp x) (eq (car x) 'if) (= (length x) 4))
        (let ((a (let ((*range-facts* (append (test-ranges (second x) t) *range-facts*))) (uwidth-by-arms (third x))))
              (b (let ((*range-facts* (append (test-ranges (second x) nil) (zero-test-facts (second x) nil)
                                              *range-facts*)))
                   (uwidth-by-arms (fourth x)))))
          (and a b (max a b)))
        (uwidth x)))

  (defun guest-narrow-registers (isa)
    "((file . width) ...): ISA's GPR file and its registers of a file of one (DEFREGS) whose :width, WIDTH, is
     below their :storage (the R3000A's GPRs, HI and LO: 32 bits in places of 64)"
    (loop for f in (core::find-regs isa nil)
          for w = (and (core::rf-storage f) (or (eq (core::rf-role f) :gpr) (null (core::rf-count f)))
                       (file-value-width isa f))
          when (and (integerp w) (< w (core::rf-storage f)))
            collect (cons f w)))

  (defun guest-gpr-held-width (isa)
    "for a guest of *FLAG-REGISTERS* (its registers held in a host's registers), or one with registers
     narrower than their place in the state (GUEST-NARROW-REGISTERS: the R3000A's GPRs, HI and LO, 32 bits in
     places of 64), the bits its GPRs hold: their :width W when every instruction writes each such register a
     value of at most its width, read from such registers of their widths (an invariant the writes keep
     together: the 6502's A, X and Y hold 8 bits in a place of 16, the 65C816's; the R3000A's GPRs, HI and LO
     32 bits zero-extended, MFHI's GPR from HI), so a plan is proved for registers of W bits (PROVE-WRITE)
     and sees them so (GUEST-UWIDTH-LEAF-FOR); nil for another ISA (its registers as wide as their places),
     or when a write may be wider"
    (let ((narrow (guest-narrow-registers isa)))
      (when (or (guest-flags-file isa) narrow)
        (multiple-value-bind (hit there) (gethash isa *guest-gpr-held-widths*)
          (if there
              hit
              (setf (gethash isa *guest-gpr-held-widths*)
                    (let* ((gpr (find :gpr (core::find-regs isa nil) :key #'core::rf-role))
                           (w (and gpr (file-value-width isa gpr)))
                           (sl (guest-slots isa))
                           (single (lambda (name)
                                     (find-if (lambda (n) (and (not (eq (car n) gpr))
                                                               (core::same-name-p (core::rf-name (car n)) name)))
                                              narrow))))
                      (and (integerp w)
                           (let ((*uwidth-leaf* (lambda (x)
                                                  (cond ((and (consp x) (eq (car x) :reg)) w)
                                                        ((and (consp x) (eq (car x) :flag) (guest-flag-field isa x)) 1)
                                                        ((and (consp x) (eq (car x) :rf) (null (cddr x)))
                                                         (let ((n (funcall single (second x))))
                                                           (if n (cdr n) (cdr (assoc (guest-slot-sym (second x)) sl)))))
                                                        ((symbolp x) (cdr (assoc x *field-widths*)))
                                                        ;; a plain field of the state, by its declaration
                                                        (t (or (state-read-width isa x) (declared-call-width x))))))
                                 (*uwidth-memo* nil))
                             (block scan
                               (dolist (i (isa-insn-list isa) w)
                                 (let ((*field-widths* (guest-field-widths isa i)))
                                   (dolist (x (guest-writes i (guest-assumptions i)))
                                     (let* ((place (car x))
                                            (rf (and (consp place) (eq (car place) :place) (consp (second place))
                                                     (eq (car (second place)) :rf) (null (cddr (second place)))
                                                     (second (second place))))
                                            (limit (cond ((and (consp place) (eq (car place) :reg)) w)
                                                         (rf (cdr (funcall single rf))))))
                                       (when limit
                                         (let ((u (and (not (eq (cdr x) :unknown)) (uwidth-by-arms (simp (cdr x))))))
                                           (unless (and u (<= u limit))
                                             (return-from scan nil))))))))))))))))))

  (defun guest-flag-field (isa place)
    "the flag (GUEST-FLAG-FIELDS's entry) that PLACE, (:flag F f), of ISA's :flags register names, or nil"
    (let ((file (guest-flags-file isa)))
      (and file (consp place) (eq (car place) :flag) (null (cdddr place))
           (core::same-name-p (second place) (core::rf-name file))
           (find (third place) (guest-flag-fields isa) :key #'first :test #'core::same-name-p))))

  (defun guest-static-flag (isa slot)
    "the value a static flag SLOT (*STATIC-FLAGS*) of ISA is read as, or nil"
    (cdr (find (symbol-name slot) (cdr (assoc isa *static-flags*)) :key (lambda (s) (symbol-name (car s)))
               :test #'string=)))

  (defun guest-static-flag-guards (isa)
    "the guards of a variant planned under ISA's static flags: (= (:slot d) value) for each"
    (loop for (f . v) in (cdr (assoc isa *static-flags*))
          collect `(= (:slot ,(guest-slot-sym f)) ,v)))

  (defun guest-flag-view-writes (isa w)
    "W, SYMEXEC's writes (newest first), with each write of ISA's :flags register as writes of its flags'
     slots, (:place (:slot c)): a flag's own write as it is, a whole write as each flag's bit of it, a field
     that is no flag dropped (above); W as it is when ISA is no guest of *FLAG-REGISTERS*"
    (let ((file (guest-flags-file isa)))
      (if (null file)
          w
          (loop for p in w
                for place = (and (consp (car p)) (eq (car (car p)) :place) (second (car p)))
                append (cond ((not (and (consp place) (member (car place) '(:rf :flag))
                                        (core::same-name-p (second place) (core::rf-name file))))
                              (list p))
                             ((eq (car place) :rf)
                              (loop for (nil slot pos) in (guest-flag-fields isa)
                                    collect (cons (list :place (list :slot slot))
                                                  (if (eq (cdr p) :unknown) :unknown `(bit-at ,(cdr p) ,pos)))))
                             ((guest-flag-field isa place)
                              (list (cons (list :place (list :slot (second (guest-flag-field isa place)))) (cdr p))))
                             (t nil)))))))
