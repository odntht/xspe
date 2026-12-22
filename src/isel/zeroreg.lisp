;;;; zeroreg.lisp - a zero register's aliases: each form with an operand at a register that reads 0, a tile of its own.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For every host from its DEFREGS :zero (the Alpha's R31 and F31, the CDC 6600's B0, RISC-V's and MIPS's r0):
;;;; INSN-TILES (host.lisp) adds a DEFINSN host's aliases, alpha.lisp its own, c60.lisp the 6600's cross tiles'.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(zero-clean zero-fold file-zero zero-alias-tiles insn-zero-aliases oc-zero-add-variant)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  ;; ---- a zero register's aliases ----------------------------------------------------
  ;; A file whose register reads 0 (DEFREGS :zero: the Alpha's R31 and F31, MIPS's and RISC-V's r0, the
  ;; CDC 6600's B0) makes each instruction that reads a register of it a second form: that operand the zero
  ;; register, read as 0. The Alpha's ADDQ R31,#lit is a constant, the 6600's SXi B0+K an 18-bit constant.
  ;; ZERO-ALIAS-TILES derives them for any host from its own tiles and DEFREGS, the instruction built again
  ;; with the field fixed (an assumption of its value) and the register read as 0 (ZERO-FOLD).

  (defun zero-clean-1 (x)
    "one bottom-up pass of exact zero-folding identities for zero-register aliases"
    (if (or (atom x) (eq (car x) 'quote))
        x
        (let ((y (cons (car x) (mapcar #'zero-clean-1 (cdr x)))))
          (case (car y)
            (+ (let ((args (remove 0 (cdr y))))
                 (cond ((null args) 0) ((null (cdr args)) (car args)) (t (cons '+ args)))))
            (- (cond ((and (= (length y) 3) (eql (second y) 0)) `(- ,(third y)))
                     ((and (= (length y) 3) (eql (third y) 0)) (second y))
                     ((and (= (length y) 2) (eql (second y) 0)) 0)
                     (t y)))
            (* (if (member 0 (cdr y)) 0 y))
            (logand (if (member 0 (cdr y)) 0 y))
            (logior (let ((args (remove 0 (cdr y))))
                      (cond ((null args) 0) ((null (cdr args)) (car args)) (t (cons 'logior args)))))
            (logxor (let ((args (remove 0 (cdr y))))
                      (cond ((null args) 0) ((null (cdr args)) (car args)) (t (cons 'logxor args)))))
            (logandc2 (cond ((and (= (length y) 3) (eql (second y) 0)) 0)
                            ((and (= (length y) 3) (eql (third y) 0)) (second y))
                            (t y)))
            (logorc2 (cond ((and (= (length y) 3) (eql (second y) 0)) `(lognot ,(third y)))
                           ((and (= (length y) 3) (eql (third y) 0)) -1)
                           (t y)))
            (ash (cond ((eql (second y) 0) 0)
                       ((eql (third y) 0) (second y))
                       (t y)))
            ((wrap sext) (if (eql (third y) 0) 0 y))
            (t y)))))

  (defun zero-clean (x)
    "exact zero-folding identities iterated to a fixed point"
    (loop for y = x then z
          for z = (zero-clean-1 y)
          until (equal z y)
          finally (return y)))

  (defun file-zero (isa kind)
    "the register that reads 0 (DEFREGS :zero) of the file an operand of KIND names in ISA: :i64 the :gpr
     file's, :fpr the :fpr file's, (:rf F w) F's; nil when it has none"
    (let ((f (cond ((eq kind :i64) (find :gpr (core::find-regs isa) :key #'core::rf-role))
                   ((eq kind :fpr) (find :fpr (core::find-regs isa) :key #'core::rf-role))
                   ((and (consp kind) (eq (car kind) :rf)) (core::regs-file isa (second kind) nil)))))
      (and f (core::rf-zero f))))

  (defun zero-fold (x fixed isa)
    "X, a value of an instruction of ISA, with each register FIXED ((field . n) ...) fixes at its file's zero
     register read as 0: (:reg f) of the :gpr file, (:rf F f) of another operand file; X when none does.
     The second value: does one of FIXED name a zero register?"
    (let ((sub (loop for (f . v) in fixed
                     append (append (and (eql v (file-zero isa :i64)) (list (cons (list :reg f) 0)))
                                    (loop for file in (operand-files isa)
                                          when (eql v (core::rf-zero (core::regs-file isa file nil)))
                                            collect (cons (list :rf file f) 0))))))
      (values (if sub (sublis sub x :test #'equal) x) (and sub t))))

  (defun tile-size (x)
    "the atoms and nodes of X"
    (if (atom x) 1 (+ 1 (loop for y in x sum (tile-size y)))))

  (defun trivial-alias-p (body params)
    "is BODY, a zero register's alias, a constant, a parameter or a wrapped parameter (a move the cover makes
     without it)?"
    (or (integerp body)
        (member body params)
        (and (consp body) (eq (car body) 'wrap) (member (third body) params))))

  (defun tile-canon-key (tl)
    "TL's (body . okinds) with its parameters named by their places: two tiles that compute one value of
     the same operands have one key"
    (let ((sub (loop for p in (getf tl :params) for i from 0 collect (cons p (intern (format nil "P~D" i) :isel)))))
      (cons (sublis sub (getf tl :body) :test #'eq) (getf tl :okinds))))

  (defun zero-alias-tiles (isa base build &key cost (max-size 10))
    "the aliases of ISA's tiles BASE with one register operand at its file's zero register (FILE-ZERO): for
     each tile with no traps and a register result, each such operand P, (BUILD insn assume op fixed) the
     tile of the instruction with P fixed at Z, op NAME/PZ; kept when it has operands left, is small (MAX-SIZE
     nodes, nil: any) and is no move or constant (TRIVIAL-ALIAS-P) nor any BASE tile's value; of the aliases
     with one value, the cheapest instruction's (COST: name -> units; the first without)"
    (let ((seen (make-hash-table :test #'equal)) (best (make-hash-table :test #'equal)) (order nil))
      (dolist (tl base) (setf (gethash (tile-canon-key tl) seen) t))
      (dolist (tl base)
        (let ((i (let ((n (or (getf tl :insn) (getf tl :op)))) (and (symbolp n) (find n (isa-insn-list isa) :key (function insn-name))))))
          (when (and i (null (getf tl :traps)) (not (eq (getf tl :rkind) :effect)))
            (let ((assume0 (guest-assumptions i)))
              (loop for p in (getf tl :params)
                    for k in (getf tl :okinds)
                    for z = (file-zero isa k)
                    when z
                      do (let* ((op (intern (format nil "~A/~A~D" (symbol-name (insn-name i)) (symbol-name p) z)
                                            (symbol-package (insn-name i))))
                                (atl (funcall build i (cons (cons p z) (remove p assume0 :key #'car)) op
                                              (list (cons p z)))))
                           (when (and atl (null (getf atl :traps))
                                      (getf atl :params)
                                      (not (tree-has nil (getf atl :body)))
                                      (or (null max-size) (<= (tile-size (getf atl :body)) max-size))
                                      (not (trivial-alias-p (getf atl :body) (getf atl :params))))
                             (let ((key (tile-canon-key atl)))
                               (unless (gethash key seen)
                                 (let ((c (if cost (funcall cost (insn-name i)) 1))
                                       (old (gethash key best)))
                                   (cond ((null old)
                                          (setf (gethash key best) (cons c atl))
                                          (push key order))
                                         ((< c (car old))
                                          (setf (gethash key best) (cons c atl))))))))))))))
      (loop for key in (nreverse order) collect (cdr (gethash key best)))))

  (defun insn-zero-aliases (isa base &key cost)
    "ZERO-ALIAS-TILES of ISA's tiles BASE, each built by BUILD-INSN-TILE from INSN-RESULT under its assumption,
     its body in SIMP's normal form, its op (:zero NAME P Z): a host's price of NAME is the alias's. Of any
     size: the one's complement adders' bodies (the 6600's SXi B0+K) are larger than an Alpha's"
    (zero-alias-tiles isa base
                      (lambda (i assume op fixed)
                        (declare (ignore op))
                        (multiple-value-bind (key e traps clobbers) (insn-result-under i assume t)
                          (when key
                            (let ((tl (build-insn-tile i key e traps
                                                       :op (list :zero (insn-name i) (car (first fixed)) (cdr (first fixed)))
                                                       :clobbers clobbers :fixed fixed)))
                              (list* :body (simp (getf tl :body)) tl)))))
                      :cost cost :max-size nil))

  (defun oc-zero-add-variant (tl width)
    "for an alias TL whose body adds 0 on a one's complement adder (OC-ARITH-PARTS :add, a = 0: the 6600's
     SXi B0+K), the same tile with the sum read as the other operand, B, where that is exact (0 <= B <
     2^n - 1, n the adder's bits: B = 2^n - 1 is -0, which the adder gives as +0; below 2^(n-1) when the sum
     is sign-extended) and undefined elsewhere, WIDTH its result's bits: the cover matches it (a field
     that fits, the 6502's immediate), the proof keeps TL's body (the first of the op); nil when TL has no
     such sum"
    (let ((hit nil))
      (labels ((find-sum (x)
                 (when (and (consp x) (not hit))
                   ;; the sum wrapped to the adder's bits, or sign-extended from them (SX's 18 to 60)
                   (multiple-value-bind (kind n a b)
                       (oc-arith-parts (if (and (eq (car x) 'sext) (= (length x) 3) (integerp (second x)))
                                           `(wrap ,(second x) ,(third x))
                                           x))
                     (if (and (eq kind :add) (eql a 0) (symbolp b))
                         (setq hit (list x n b (if (eq (car x) 'sext) 'sext 'wrap)))
                         (mapc #'find-sum (cdr x)))))))
        (find-sum (getf tl :body)))
      (when hit
        (destructuring-bind (sum n b how) hit
          ;; B itself where the wrap or the sign extension cannot change it: below 2^n - 1 (wrapped), below
          ;; 2^(n-1) (sign-extended)
          (let ((lim (if (eq how 'sext) (ash 1 (1- n)) (1- (ash 1 n)))))
            (list* :body `(if (or (< ,b 0) (>= ,b ,lim))
                              (undefined ,width)
                              ,(let ((v (simp (subst b sum (getf tl :body) :test #'equal))))
                                 ;; (wrap W b) of a b below 2^W is b: the tile then matches any value
                                 ;; the guard holds for, a guest field alone
                                 (if (and (consp v) (eq (car v) 'wrap) (eq (third v) b) (integerp (second v))
                                          (<= lim (ash 1 (second v))))
                                     b
                                     v)))
                   tl)))))))
