;;;; ir3.lisp - the Adreno host layer: ir3's integer ALU instructions on one 32-bit lane as tiles.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As i915.lisp is gen 9's: a tile is one form of an ir3 instruction, what its DEFINSN (src/isa/adreno/alu.lisp)
;;;; writes at the full width, 32 bits, with its choices fixed: no (sat), no source modifier, a compare's condition one of the
;;;; six (cmps.u.lt ... cmps.s.ne). Its lane kinds :u32 (a full register's 32 bits) and :bool (a register of 0 or
;;;; 1: what cmps writes and what sel.b32 tests): a bool's logic is and.b, or.b and xor.b on those registers. The
;;;; tile's :op names the form; IR3-TILE-EMIT gives the instruction and its condition. The price of a tile is 1
;;;; (one issue: Mesa's ir3 schedules every ALU instruction alike, ir3_delay.c), but for madsh.m16 and the 24-bit
;;;; products, kept above the plain forms. The host table :ir3-scalar is what grvadreno.lisp's plans cover grv
;;;; with (cmake/grvadreno.lisp). The forms' table is ir3forms.lisp's.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ir3-tile (spec)
    "the tile of SPEC (an entry of *IR3-TILE-SPECS*): what its DEFINSN writes with SPEC's choices in the word's fields"
    (destructuring-bind (op name cond rkind okinds &key (cost 1) float mods approx) spec
      (declare (ignore cost float))
      (let* ((insn (find-insn 'isa.adreno:adreno (isa.adreno:ir3-insn-name name)))
             (params (subseq '(s0 s1 s2) 0 (length okinds)))
             ;; computed only near: its kind's meaning as a host that flushes computes it, as gen 9's MATH is its
             ;; kind's (eusem.lisp); alu.lisp's FAPPROX states the bound
             (body (if approx
                       (ir3-flush-form (sublis (mapcar #'cons (grv-kind-prop approx :params) params)
                                               (grv-kind-prop approx :body)))
                       (multiple-value-bind (fields srcs) (isa.adreno:ir3-form-fields name :cond cond :mods mods)
                         (sublis (mapcar (lambda (f p) (cons (list :reg f) p)) srcs params)
                                 (or (nth-value 1 (insn-result-under insn fields))
                                     (error "ir3.lisp: ~A's DEFINSN gives no one result as ~A" name op))
                                 :test #'equal)))))
        ;; a :bool operand is 0 or 1, the solver's promise: where the instruction tests it for not zero (sel.b32),
        ;; that is grv's (= c 1)
        (loop for p in params for k in okinds
              when (eq k :bool) do (setq body (subst `(= ,p 1) `(/= ,p 0) body :test #'equal)))
        (list :op op :rkind rkind :params params :okinds okinds :approx (and approx t)
              :body (canon (let-inline (explicit-conditions body))) :lanes 1))))

  (defvar *ir3-tiles* nil)

  (defun ir3-tiles ()
    "every ir3 form as a tile"
    (or *ir3-tiles* (setq *ir3-tiles* (mapcar #'ir3-tile *ir3-tile-specs*))))

  (defun ir3-tile-cost (op kind)
    (declare (ignore kind))
    (or (getf (nthcdr 5 (assoc op *ir3-tile-specs* :test #'string=)) :cost) 1))

  ;; A float kind's meaning on a host that flushes f32 denormals (Liz's (a), 09/12): each float primitive's
  ;; operands read as alu.lisp's IR3-FIN reads them (FDAZ) and its result written as IR3-FOUT writes it (FFTZ),
  ;; so a kind's plan is proved against what the hardware computes. Comparisons and conversions to integers take
  ;; the operands' flush alone.
  ;; each float primitive: whether its result is a float (flushed), and which of its arguments after the format
  ;; are float values (flushed); a rounding mode, an integer or a bound is as it is
  (defparameter *ir3-float-prims*
    '((fadd t 1 2) (fsub t 1 2) (fmul t 1 2) (fdiv t 1 2) (ffma t 1 2 3) (fsqrt t 1) (fminnum t 0 1) (fmaxnum t 0 1)
      (fround-int t 1) (fexp2 t 0) (flog2 t 0) (fsin t 0) (fcos t 0) (fpow t 0 1) (int-to-f t)
      (flt nil 0 1) (fle nil 0 1) (feq nil 0 1) (funord nil 0 1) (fcvt-to-int nil 1)))

  (defun ir3-flush-form (x)
    (let ((p (and (consp x) (assoc (car x) *ir3-float-prims*))))
      (cond ((atom x) x)
            (p (let* ((fmt (second x))
                      ;; an operand that is a flushed result is read as it is: FDAZ of FFTZ is FFTZ (no subnormal left
                      ;; to flush), so mad.f32's product, flushed once, is fmad's
                      (args (loop for a in (cddr x) for i from 0
                                  collect (let ((f (ir3-flush-form a)))
                                            (if (and (member i (cddr p)) (not (and (consp f) (eq (car f) 'fftz))))
                                                `(fdaz ,fmt ,f)
                                                f))))
                      (call `(,(car x) ,fmt ,@args)))
                 (if (second p) `(fftz ,fmt ,call) call)))
            (t (cons (ir3-flush-form (car x)) (mapcar #'ir3-flush-form (cdr x)))))))

  (defun ir3-flush-meaning (lam)
    "the meaning LAM ((lambda params body)) of a float kind as a host that flushes f32 denormals computes it"
    (list (first lam) (second lam) (ir3-flush-form (third lam))))

  (defun ir3-leaf-p (expr kind leaves)
    (or (and (eq kind :u32) (or (member expr leaves) (integerp expr)))
        (and (eq kind :bool) (or (member expr leaves) (eql expr 0) (eql expr 1)))))

  (defun ir3-operand-value (kind x)
    (if (eq kind :u32) `(wrap 32 ,x) x))

  (define-isel-host :ir3-scalar
    :tiles ir3-tiles :leaf-p ir3-leaf-p :cost ir3-tile-cost :operand ir3-operand-value :partial t :expand t
    :floats t :flush-meaning ir3-flush-meaning
    ;; binary16 through a half register by cat1's cov (AD-HALF); fdiv via rcp*a (AD-FDIV); fpow via log2/mul/exp2
    ;; (AD-FPOW); fsub via add.f with (neg) on src2; f2i/f2u/i2f/u2f via native cat1 cov; clz via clz.b + min.u
    :own ("f2h" "h2f" "fquant16" "fdiv" "fsub" "fpow" "f2i" "f2u" "i2f" "u2f" "clz" "funpack-unorm8")))
