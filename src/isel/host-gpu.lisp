;;;; host-gpu.lisp - what the scalar GPU hosts share: the guest view of a DEFINSN guest whose invocation is one lane.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GPU host (SPIR-V, spv.lisp; RDNA through ROCm, rdna.lisp) covers a
;;;; guest whose invocation is one 32-bit lane (SM53) through the generic
;;;; front (front.lisp). What such a guest's operations are made of is the
;;;; same whatever the host's tiles: each of the guest's registers, register
;;;; files' registers and state slots of 32 bits or less is a 32-bit value, a
;;;; leaf (:reg f), (:rf F n) or (:slot s); a predicate bit or a flag is a bit
;;;; of its slot, which the cover reads into a bool where a tile takes one;
;;;; what a guest instruction knows when it is translated (its fields, PC, a
;;;; constant) is a constant leaf, and so is a word of a guest's global word
;;;; array at such an index (a constant buffer's word,
;;;; GPU-SCALAR-ARRAY-WORD-P); a guard is the front's (static guards,
;;;; variants) or a select in the plan. Every write is a 32-bit lane (:u32)
;;;; and a store an effect. The identities the cover also tries
;;;; (GPU-SCALAR-ALTERNATIVES): a bit as a field of one bit, a value of one
;;;; bit as a bool (its test against 0), an array word wrapped to 32 bits or
;;;; more as the word. GPU-OPERAND-VALUE is how a tile sees an operand.
;;;;
;;;; Each host's table names these (src/isel/files.cmake loads this file
;;;; before the host layers of the family gpu: XSPE_ISEL_FAMILY_spirv,
;;;; XSPE_ISEL_FAMILY_rdna). Where a value lives is each host's translator's
;;;; choice (spvxl.lisp, rdnaxl.lisp).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(gpu-operand-value gpu-scalar-leaf-p gpu-scalar-array-word-p gpu-float-form-p gpu-scalar-alternatives
            gpu-dxil-bit-alternatives gpu-dxil-any-nan-alternatives
            gpu-body-mentions-p gpu-float-insn-p gpu-relaxed-p
            *gpu-float-rules* apply-gpu-float-rules gpu-tex-tiles
            gpu-scalar-bind-target gpu-scalar-write-kind gpu-scalar-index-alternatives gpu-scalar-width
            *float-relax-ffma* float-relax float-relaxations fnan-bits-p
            *grv-float-model* float-directed-rounding-p float-relax-rounding
            gpu-directed-rounding-op-p gpu-rounding-relaxed-p gpu-body-directed-rounding-p
            gpu-btag-make gpu-btag-mode gpu-btag-op gpu-btag-bank1 gpu-btag-off1
            gpu-btag-bank2 gpu-btag-off2 gpu-btag-imm gpu-combine-tags gpu-eval-bindless gpu-page-walk
            define-gpu-texfmt-helpers gpu-gfx-index-bytes gpu-gfx-normalize-viewports gpu-gfx-clamp-scissor
            gpu-tex-levels gpu-bl-level-bh gpu-bl-level-bd))

  (defun gpu-operand-value (kind x)
    "operand X as a tile sees it, for an operand of lane KIND (PLAN-EXPR's
     OPERAND): a 32-bit lane its 32 bits, a boolean lane its 0 or 1"
    (if (member kind '(:u32 :f32)) `(wrap 32 ,x) x))

  (defun gpu-scalar-leaf-p (expr kind leaves)
    "a free operand of the scalar view (header): for a uint, a register
     ((:reg f), (:rf F n)), a state slot ((:slot s)), an integer of 32 bits
     or what the instruction knows when it is translated (*STATIC-P*, a
     constant); for a bool, the constants 0 and 1"
    (declare (ignorable leaves))
    (case kind
      (:u32 (or (and (integerp expr) (<= 0 expr #xFFFFFFFF))
                (and (consp expr) (member (car expr) '(:reg :rf :slot)))
                (gpu-scalar-array-word-p expr)
                ;; a field (a symbol) or a form of fields and constants
                (and (or (symbolp expr) (consp expr)) *static-p* (funcall *static-p* expr)
                     (not (mentions-p expr '(if))))))
      (:bool (and (integerp expr) (<= 0 expr 1)))
      ;; a float: what a uint leaf is, read as a float (OpBitcast of the
      ;; register's uint; a constant's bits as a float constant)
      (:f32 (gpu-scalar-leaf-p expr :u32 leaves))
      ;; a texture's handle: a word of a register file (bound) or a GPR (bindless) at an index known
      ;; when the instruction is translated; which texture it is, is the translator's (spvxl.lisp)
      (:handle (or (and (consp expr) (eq (car expr) :rf) (= (length expr) 3)
                        (or (integerp (third expr)) (and *static-p* (funcall *static-p* (third expr)))))
                   (and (consp expr) (eq (car expr) :reg) (= (length expr) 2)
                        (or (integerp (second expr)) (and *static-p* (funcall *static-p* (second expr)))))
                   (gpu-scalar-array-word-p expr)))
      (t nil)))

  (defun gpu-word-arms (x)
    "X, a uint that is read whole, where it is within 32 bits: itself; a choice made at translation, arm by arm; another
     form of fields under the test that it is, (:no-cover), which nothing covers, for its other values; else nil"
    (cond ((or (and (consp x) (member (car x) '(:reg :rf :slot))) (gpu-scalar-array-word-p x)
               (let ((w (gpu-scalar-width x))) (and w (<= w 32)))) x)
          ((and (consp x) (eq (car x) 'if) (= (length x) 4) *static-p* (funcall *static-p* (second x)))
           (let ((a (gpu-word-arms (third x))) (b (gpu-word-arms (fourth x))))
             (and (or a b) (list 'if (second x) (or a '(:no-cover)) (or b '(:no-cover))))))
          ((and *static-p* (funcall *static-p* x)) `(if (and (>= ,x 0) (<= ,x #xFFFFFFFF)) ,x (:no-cover)))))

  (defun gpu-scalar-array-word-p (expr)
    "is EXPR a word of a guest's global array of 32-bit words at an index
     known when the instruction is translated, (aref *array* index)? It is a
     uint leaf (header): SM53's constant buffer word c[bank][offset]. Where
     the array lives in the module is the translator's (spvxl.lisp, :arrays)"
    (and (consp expr) (eq (car expr) 'aref) (= (length expr) 3)
         (symbolp (second expr)) (boundp (second expr))
         (typep (symbol-value (second expr)) '(simple-array (unsigned-byte 32) (*)))
         *static-p* (funcall *static-p* (third expr))))

  (defun gpu-float-form-p (x)
    "does X read a float: its class, a comparison, or a float operation's value?"
    (cond ((atom x) nil)
          ((eq (car x) 'quote) nil)
          ((member (car x) '(fnan-p finf-p fzero-p fsign flt fle feq funord fadd fsub fmul fdiv ffma fsqrt
                             fneg fabs fdaz fftz fsat fmin fmax fexp2 flog2 fsin fcos fapprox fconst
                             int-to-f fcvt fcvt-to-int fround-int))
           t)
          (t (some #'gpu-float-form-p (cdr x)))))

  (defun gpu-scalar-unwrap-bswap (expr)
    "double byte-swap (bswap w (bswap w x)) as X (or (wrap w x) if wider)"
    (when (and (consp expr) (eq (car expr) 'bswap) (= (length expr) 3) (integerp (second expr))
               (consp (third expr)) (eq (car (third expr)) 'bswap) (= (length (third expr)) 3)
               (eql (second expr) (second (third expr))))
      (let* ((w (second expr)) (inner (third (third expr))) (uw (uwidth inner)))
        (if (and uw (<= uw w)) inner `(wrap ,w ,inner)))))

  (defun gpu-scalar-mask32-align4-p (x)
    "is X a bitmask clearing bits 0..1 across all 32 bits (-4 or (lognot 3))?"
    (or (and (integerp x) (= (ldb (byte 32 0) x) #xFFFFFFFC))
        (equal x '(lognot 3))))

  (defun gpu-scalar-hi32-zero-p (x)
    "is X provably 0 modulo 2^32 by simple shift/constant structure?"
    (cond ((eql x 0) t)
          ((and (consp x) (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) 32)) t)
          ((and (consp x) (eq (car x) 'if) (= (length x) 4))
           (and (gpu-scalar-hi32-zero-p (third x)) (gpu-scalar-hi32-zero-p (fourth x))))
          (t nil)))

  (defun gpu-scalar-wrap32 (x)
    "X modulo 2^32 with outer wraps >= 32 stripped and multi-term sums associated"
    (labels ((wrap-leaf (y)
               (let ((w (uwidth y)))
                 (if (and w (<= w 32)) y `(wrap 32 ,y))))
             (w32 (y)
               (cond ((and (consp y) (eq (car y) 'wrap) (= (length y) 3) (integerp (second y)) (>= (second y) 32))
                      (w32 (third y)))
                     ((and (consp y) (eq (car y) 'logior) (= (length y) 3))
                      (cond ((gpu-scalar-hi32-zero-p (second y)) (w32 (third y)))
                            ((gpu-scalar-hi32-zero-p (third y)) (w32 (second y)))
                            (t `(wrap 32 (logior ,(w32 (second y)) ,(w32 (third y)))))))
                     ((and (consp y) (eq (car y) 'logand) (= (length y) 3)
                           (gpu-scalar-mask32-align4-p (third y)))
                      `(wrap 32 (logand ,(w32 (second y)) #xFFFFFFFC)))
                     ((and (consp y) (eq (car y) '+) (>= (length y) 3))
                      (if (= (length y) 3)
                          `(wrap 32 (+ ,(w32 (second y)) ,(w32 (third y))))
                          `(wrap 32 (+ ,(w32 (second y)) ,(w32 (cons '+ (cddr y)))))))
                     ((and (consp y) (eq (car y) 'if) (= (length y) 4))
                      (let ((a (w32 (third y))) (b (w32 (fourth y))))
                        (if (equal a b) a `(if ,(second y) ,a ,b))))
                     (t (wrap-leaf y)))))
      (w32 x)))

  (defun gpu-scalar-aligned-word (addr)
    "32-bit-wrapped word-aligned address ADDR normalized for spv-window-tiles, or nil"
    (when (and (consp addr) (eq (car addr) 'wrap) (= (length addr) 3) (integerp (second addr)) (>= (second addr) 32))
      (let ((cur (third addr)))
        (loop while (and (consp cur) (eq (car cur) 'wrap) (= (length cur) 3) (integerp (second cur)) (>= (second cur) 32))
              do (setq cur (third cur)))
        (labels ((wrap-for-tile (b)
                   (if (and (consp b) (eq (car b) 'wrap)) `(wrap 32 ,b) b)))
          (cond ((and (consp cur) (eq (car cur) 'logand) (= (length cur) 3) (gpu-scalar-mask32-align4-p (third cur)))
                 `(logand (wrap 32 ,(wrap-for-tile (gpu-scalar-wrap32 (second cur)))) #xFFFFFFFC))
                ((and (consp cur) (eq (car cur) '+) (= (length cur) 3))
                 (let ((m (cond ((and (integerp (third cur)) (= (logand (third cur) 3) 0)
                                      (consp (second cur)) (eq (car (second cur)) 'logand)
                                      (= (length (second cur)) 3) (gpu-scalar-mask32-align4-p (third (second cur))))
                                 (cons (second (second cur)) (third cur)))
                                ((and (integerp (second cur)) (= (logand (second cur) 3) 0)
                                      (consp (third cur)) (eq (car (third cur)) 'logand)
                                      (= (length (third cur)) 3) (gpu-scalar-mask32-align4-p (third (third cur))))
                                 (cons (second (third cur)) (second cur))))))
                   (when m
                     (let ((b (gpu-scalar-wrap32 (car m))))
                       (if (= (cdr m) 0)
                           `(logand (wrap 32 ,(wrap-for-tile b)) #xFFFFFFFC)
                           `(logand (wrap 32 (wrap 32 (+ ,b ,(cdr m)))) #xFFFFFFFC))))))
                (t nil))))))

  (defun gpu-cmp-form-p (x)
    "Is X a comparison or boolean combination of comparisons (eligible for OpSelect)?"
    (and (consp x)
         (or (member (car x) '(< <= > >= = /=))
             (and (eq (car x) 'not) (= (length x) 2) (gpu-cmp-form-p (second x)))
             (and (eq (car x) 'if) (= (length x) 4)
                  (gpu-cmp-form-p (second x))
                  (or (null (fourth x)) (equal (third x) (second x)) (eq (third x) t))))))

  (defun gpu-scalar-alternatives (expr kind)
    "the forms the scalar view also covers EXPR as (the host's
     :alternatives): the vocabulary's, and a bit of a value, (bit-at x k), as
     a field of one bit, (bit-field x k 1), which OpBitFieldUExtract reads
     (a predicate of PR, a flag of CC); a word of a guest's array
     (GPU-SCALAR-ARRAY-WORD-P) wrapped to 32 bits or more, the word; a
     value of at most one bit where a bool is read (OpSelect's condition), its
     test against 0, (b2i (/= x 0)), which OpINotEqual makes (a predicate of
     PR read by SEL, or a masked false compare); 1 minus a 0/1 comparison,
     (- 1 (b2i test)), as (b2i (not test)) (ISET/ISETP cmp 5); a 32-bit
     arithmetic right shift by a constant count (-k, folded by simp when
     SHR's count clamps to 31) as (- k); a choice that reads a float, (if
     test a b), as (if (= (b2i test) 1) a b), OpSelect on the test as a bool;
     a float comparison (0 or 1) read as a word, (if (= cmp 1) 1 0), OpSelect
     on the comparison as a bool. Each an identity"
    (let ((out (append (float-alternatives expr) (vocabulary-alternatives expr kind))))
      (when (and (consp expr) (eq (car expr) '-) (= (length expr) 3)
                 (eql (second expr) 1) (eql (uwidth (third expr)) 1))
        (push `(logxor ,(third expr) 1) out))
      (cond ((and (eq kind :bool) (not (integerp expr)) (not (and (consp expr) (eq (car expr) 'b2i)))
                  (let ((w (uwidth expr))) (and w (<= w 1))))
             (cons `(b2i (/= ,expr 0)) out))
            ;; a float comparison read as a word (FSETP's predicate): OpSelect of 1 or 0 on it as a bool
            ((and (eq kind :u32) (consp expr)
                  (or (member (car expr) '(feq flt fle funord))
                      (and (member (car expr) '(- logand logior logxor))
                           (eql (uwidth expr) 1) (gpu-float-form-p expr))))
             (cons `(if (= ,expr 1) 1 0) out))
            ((gpu-scalar-unwrap-bswap expr)
             (cons (gpu-scalar-unwrap-bswap expr) out))
            ((and (consp expr) (eq (car expr) 'logior) (= (length expr) 3) (eql (third expr) 0))
             (cons (second expr) out))
            ((and (consp expr) (eq (car expr) 'logior) (= (length expr) 3) (eql (second expr) 0))
             (cons (third expr) out))
            ((and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr))
                  (consp (third expr)) (eq (car (third expr)) 'wrap) (= (length (third expr)) 3)
                  (integerp (second (third expr))) (<= (second expr) (second (third expr))))
             (cons `(wrap ,(second expr) ,(third (third expr))) out))
            ((and (consp expr) (eq (car expr) 'le-mem) (eql (second expr) 32) (= (length expr) 3)
                  (gpu-scalar-aligned-word (third expr)))
             (cons `(le-mem 32 ,(gpu-scalar-aligned-word (third expr))) out))
            ((and (consp expr) (eq (car expr) 'le-store) (eql (second expr) 32) (= (length expr) 4)
                  (let* ((uw (or (gpu-scalar-unwrap-bswap (fourth expr)) (fourth expr)))
                         (w (uwidth uw)))
                    (or (gpu-scalar-aligned-word (third expr))
                        (not (eq uw (fourth expr)))
                        (and w (<= w 32) (not (and (consp uw) (eq (car uw) 'wrap) (eql (second uw) 32)))))))
             (let* ((a (or (gpu-scalar-aligned-word (third expr)) (third expr)))
                    (uw (or (gpu-scalar-unwrap-bswap (fourth expr)) (fourth expr)))
                    (w (uwidth uw))
                    (v (if (and w (<= w 32) (not (and (consp uw) (eq (car uw) 'wrap) (eql (second uw) 32))))
                           `(wrap 32 ,uw)
                           uw)))
               (cons `(le-store 32 ,a ,v) out)))
            ((and (consp expr) (eq (car expr) 'bit-at) (= (length expr) 3))
             (cons `(bit-field ,(second expr) ,(third expr) 1) out))
            ((and (consp expr) (eq (car expr) 'wrap) (integerp (second expr)) (>= (second expr) 32)
                  (gpu-scalar-array-word-p (third expr)))
             (cons (third expr) out))
            ;; 1 minus a 0/1 comparison: (- 1 (b2i test)) as (b2i (not test))
            ((and (consp expr) (eq (car expr) '-) (= (length expr) 3) (eql (second expr) 1)
                  (consp (third expr)) (eq (car (third expr)) 'b2i) (= (length (third expr)) 2))
             (cons `(b2i (not ,(second (third expr)))) out))
            ;; (b2i (not p)) / (b2i (if p q nil)) / (b2i (if p p q)) for SPIR-V OpLogical* bool ops
            ((and (eq kind :bool) (consp expr) (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr)))
             (let ((p (second expr)))
               (cond ((and (eq (car p) 'not) (= (length p) 2))
                      (cons `(logxor (b2i ,(second p)) 1) out))
                     ((and (eq (car p) 'if) (= (length p) 4) (null (fourth p)))
                      (cons `(logand (b2i ,(second p)) (b2i ,(third p))) out))
                     ((and (eq (car p) 'if) (= (length p) 4)
                           (or (equal (third p) (second p)) (eq (third p) t)))
                      (cons `(logior (b2i ,(second p)) (b2i ,(fourth p))) out))
                     (t out))))
            ;; 32-bit arithmetic right shift by a constant count -k -> (- k)
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'wrap) (eql (second expr) 32)
                  (consp (third expr)) (eq (car (third expr)) 'ash) (= (length (third expr)) 3)
                  (consp (second (third expr))) (eq (car (second (third expr))) 'sext)
                  (eql (second (second (third expr))) 32)
                  (integerp (third (third expr))) (< -32 (third (third expr)) 0))
             (cons `(wrap 32 (ash ,(second (third expr)) (- ,(- (third (third expr)))))) out))
            ;; A narrow wrap (< 32 bits) of a dynamic value as a mask (OpBitwiseAnd) for SHL/SHR counts
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'wrap) (integerp (second expr)) (< 0 (second expr) 32)
                  (not (and *static-p* (funcall *static-p* (third expr))))
                  (not (and (consp (third expr)) (eq (car (third expr)) 'logand))))
             (cons `(logand ,(third expr) ,(1- (ash 1 (second expr)))) out))
            ;; Recover (wrap 32 ...) when simp stripped it on a modular arithmetic/shift form <= 32 bits.
            ;; Never wrap right-shifts (ash x neg), whose shift argument must stay distinct from OpShiftLeftLogical.
            ((and (eq kind :u32) (consp expr)
                  (member (car expr) '(+ - ash lognot))
                  (not (and (eq (car expr) 'ash) (= (length expr) 3)
                            (multiple-value-bind (lo hi) (const-range (third expr))
                              (declare (ignore hi))
                              (or (null lo) (< lo 0)))))
                  (let ((w (gpu-scalar-width expr))) (and w (<= w 32))))
             (cons `(wrap 32 ,expr) out))
            ;; Binary-associate n-ary bitwise ops and distribute (wrap 32 ...) through bitwise ops (egraph wrap-and/or)
            ((and (eq kind :u32) (consp expr) (member (car expr) '(logand logior logxor)) (>= (length expr) 4))
             (cons `(,(car expr) ,(second expr) (,(car expr) ,@(cddr expr))) out))
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'wrap) (eql (second expr) 32)
                  (consp (third expr)) (member (car (third expr)) '(logand logior logxor)) (= (length (third expr)) 3))
             (let* ((op (car (third expr))) (a (second (third expr))) (b (third (third expr)))
                    (wrap-arg (lambda (x)
                                (if (or (gpu-scalar-leaf-p x :u32 nil)
                                        (let ((w (uwidth x))) (and w (<= w 32)))
                                        (and (consp x) (eq (car x) 'ash) (= (length x) 3)
                                             (multiple-value-bind (lo hi) (const-range (third x))
                                               (declare (ignore lo))
                                               (and hi (<= hi 0)))))
                                    x
                                    `(wrap 32 ,x)))))
               (cons `(,op ,(funcall wrap-arg a) ,(funcall wrap-arg b)) out)))
            ;; (ash a (- x y)) -> (ash a (- (- y x))) when (- y x) is provably in [0, 31]
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'ash) (= (length expr) 3)
                  (let ((wa (uwidth (second expr)))) (and wa (<= wa 32)))
                  (consp (third expr)) (= (length (third expr)) 3)
                  (or (eq (car (third expr)) '-)
                      (and (eq (car (third expr)) '+)
                           (integerp (second (third expr))) (< (second (third expr)) 0)))
                  *static-p*)
             (let* ((y (if (eq (car (third expr)) '-) (third (third expr)) (- (second (third expr)))))
                    (x (if (eq (car (third expr)) '-) (second (third expr)) (third (third expr))))
                    (k `(- ,y ,x)))
               (if (and (funcall *static-p* k) (not (mentions-p k '(if))))
                   (multiple-value-bind (lo hi) (const-range k)
                     (if (and lo (>= lo 0) hi (< hi 32))
                         (cons `(ash ,(second expr) (- ,k)) out)
                         out))
                   out)))
            ;; Split out-of-range (>= 32) or signed (- x 32) / (- 32 x) static shift counts so 5-bit GPU shifts are exact
            ((and (eq kind :u32) (consp expr) *static-p*
                  (or (and (eq (car expr) 'ash) (= (length expr) 3)
                           (consp (third expr)) (eq (car (third expr)) '-) (= (length (third expr)) 2)
                           (let ((wa (uwidth (second expr)))) (and wa (<= wa 32))))
                      (and (eq (car expr) 'wrap) (eql (second expr) 32)
                           (consp (third expr)) (eq (car (third expr)) 'ash) (= (length (third expr)) 3))))
             (let* ((bare-rshr (eq (car expr) 'ash))
                    (ash-e (if bare-rshr expr (third expr)))
                    (a (second ash-e))
                    (cnt (third ash-e))
                    (sext-a (and (not bare-rshr) (consp a) (eq (car a) 'sext) (eql (second a) 32)
                                 (let ((wb (uwidth (third a)))) (and wb (<= wb 32)))))
                    (u32-a (let ((wa (uwidth a))) (and wa (<= wa 32)))))
               (flet ((sub-32-arg (c)
                        (cond ((and (consp c) (eq (car c) '-) (= (length c) 3) (eql (third c) 32))
                               (values :x-minus-32 (second c)))
                              ((and (consp c) (eq (car c) '+) (= (length c) 3) (eql (second c) -32))
                               (values :x-minus-32 (third c)))
                              ((and (consp c) (eq (car c) '-) (= (length c) 3) (eql (second c) 32))
                               (values :32-minus-x (third c)))
                              (t (values nil nil)))))
                 (cond
                   ;; Simple right shift (- k) or left shift k with k >= 0 possibly >= 32
                   ((let ((k (if bare-rshr (second cnt) cnt)))
                      (and (funcall *static-p* k) (not (mentions-p k '(if)))
                           (or bare-rshr u32-a)
                           (multiple-value-bind (lo hi) (const-range k)
                             (and lo (>= lo 0) hi (>= hi 32)))))
                    (let ((k (if bare-rshr (second cnt) cnt)))
                      (cons `(if (< ,k 32)
                                 ,(if bare-rshr
                                      `(ash ,a (- (logand ,k 31)))
                                      `(wrap 32 (ash ,a (logand ,k 31))))
                                 0)
                            out)))
                   ;; (wrap 32 (ash a (- x 32))) or (- 32 x) with x >= 0 across the 0 / 32 / 64 boundaries
                   ((and (not bare-rshr) (or u32-a sext-a))
                    (multiple-value-bind (kind32 x) (sub-32-arg cnt)
                      (if (and kind32 (funcall *static-p* x) (not (mentions-p x '(if)))
                               (multiple-value-bind (xlo xhi) (const-range x)
                                 (declare (ignore xhi))
                                 (and xlo (>= xlo 0))))
                          (let ((ua (if sext-a (third a) a)))
                            (if (eq kind32 :x-minus-32)
                                (if u32-a
                                    (cons `(if (< ,x 32)
                                               (if (= ,x 0) 0 (ash ,ua (- (logand (- 32 ,x) 31))))
                                               (if (< (- ,x 32) 32) (wrap 32 (ash ,ua (logand (- ,x 32) 31))) 0))
                                          out)
                                    out)
                                ;; :32-minus-x: right-hand side is >=0 arithmetic or logical shift when x >= 32
                                (cons `(if (< ,x 32)
                                           (if (= ,x 0) 0 (wrap 32 (ash ,ua (logand (- 32 ,x) 31))))
                                           (if (< (- ,x 32) 32)
                                               ,(if sext-a
                                                    `(wrap 32 (ash ,a (- (logand (- ,x 32) 31))))
                                                    `(ash ,ua (- (logand (- ,x 32) 31))))
                                               ,(if sext-a
                                                    `(wrap 32 (ash ,a (- 31)))
                                                    0)))
                                      out)))
                          out)))
                   (t out)))))
            ;; (logand x #xFFFFFFFF) == (wrap 32 x); and under a 32-bit masked logand, wrap wider operands to 32 bits
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'logand) (= (length expr) 3)
                  (or (eql (second expr) #xFFFFFFFF) (eql (third expr) #xFFFFFFFF)))
             (cons `(wrap 32 ,(if (eql (second expr) #xFFFFFFFF) (third expr) (second expr))) out))
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'logand) (= (length expr) 3)
                  (let ((wa (uwidth (second expr))) (wb (uwidth (third expr)))
                        (la (gpu-scalar-leaf-p (second expr) :u32 nil))
                        (lb (gpu-scalar-leaf-p (third expr) :u32 nil)))
                    (or (and wb (<= wb 32) (not la) (or (null wa) (> wa 32)))
                        (and wa (<= wa 32) (not lb) (or (null wb) (> wb 32))))))
             (let* ((wb (uwidth (third expr)))
                    (a (if (and wb (<= wb 32) (not (gpu-scalar-leaf-p (second expr) :u32 nil)))
                           `(wrap 32 ,(second expr))
                           (second expr)))
                    (b (if (and wb (<= wb 32)) (third expr) `(wrap 32 ,(third expr)))))
               (cons `(logand ,a ,b) out)))
            ;; Branchless bit-masked select: (if (= (bit-at tb k) 1) x 0) == (logand x (wrap 32 (- 0 (bit-field tb k 1))))
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'if) (= (length expr) 4)
                  (eql (fourth expr) 0)
                  (consp (second expr)) (eq (car (second expr)) '=) (= (length (second expr)) 3)
                  (eql (third (second expr)) 1)
                  (consp (second (second expr))) (eq (car (second (second expr))) 'bit-at)
                  (= (length (second (second expr))) 3))
             (let ((ba (second (second expr))))
               (cons `(logand ,(third expr) (wrap 32 (- 0 (bit-field ,(second ba) ,(third ba) 1)))) out)))
            ;; (wrap 32 (dpb ins (byte w off) base)) == (dpb ins (byte w off) base) when base <= 32b and off+w <= 32
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'wrap) (eql (second expr) 32)
                  (consp (third expr)) (eq (car (third expr)) 'dpb) (= (length (third expr)) 4)
                  (consp (third (third expr))) (eq (car (third (third expr))) 'byte)
                  (= (length (third (third expr))) 3)
                  (let ((ub (uwidth (fourth (third expr))))) (and ub (<= ub 32)))
                  (multiple-value-bind (lo hi)
                      (const-range `(+ ,(third (third (third expr))) ,(second (third (third expr)))))
                    (and lo (>= lo 0) (<= hi 32))))
             (cons (third expr) out))
            ;; FLO identity: (wrap 32 (- 31 (clz 32 v))) == (if (= v 0) (ones 32) (- 31 (clz 32 v)))
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'wrap) (eql (second expr) 32)
                  (consp (third expr)) (eq (car (third expr)) '-) (= (length (third expr)) 3)
                  (eql (second (third expr)) 31)
                  (consp (third (third expr))) (eq (car (third (third expr))) 'clz)
                  (eql (second (third (third expr))) 32) (= (length (third (third expr))) 3))
             (let ((v (third (third (third expr)))))
               (cons `(if (= ,v 0) (ones 32) (- 31 (clz 32 ,v))) out)))
            ;; SHL (w=0): (if (< n 32) (wrap 32 (ash a n)) 0) == (if (< n 32) (wrap 32 (ash a (wrap 5 n))) 0)
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'if) (= (length expr) 4)
                  (consp (second expr)) (eq (car (second expr)) '<) (= (length (second expr)) 3)
                  (eql (third (second expr)) 32) (eql (fourth expr) 0)
                  (consp (third expr)) (eq (car (third expr)) 'wrap) (eql (second (third expr)) 32)
                  (consp (third (third expr))) (eq (car (third (third expr))) 'ash)
                  (= (length (third (third expr))) 3)
                  (equal (third (third (third expr))) (second (second expr))))
             (let ((n (second (second expr))) (a (second (third (third expr)))))
               (cons `(if (< ,n 32) (wrap 32 (ash ,a (wrap 5 ,n))) 0) out)))
            ;; (dpb v (byte w off) base) with a run-time W or OFF: OpBitFieldInsert takes
            ;; its offset and its count as uint operands, so the shifts and the masks that
            ;; do the same have plans where the instruction has none (SM53's BFI_I packs
            ;; both in its immediate and BFI_R in a register; sm53/int.lisp's bfi-body)
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'dpb) (= (length expr) 4)
                  (consp (third expr)) (eq (car (third expr)) 'byte) (= (length (third expr)) 3)
                  (not (and (integerp (second (third expr))) (integerp (third (third expr))))))
             (let* ((v (second expr)) (w (second (third expr))) (o (third (third expr)))
                    (base (fourth expr))
                    ;; 1 << w for w <= 31, and all ones at 32: (ash 1 32) is undefined
                    (mask `(if (>= ,w 32) #xFFFFFFFF (- (ash 1 (logand ,w 31)) 1))))
               (cons `(logior (logand ,base (lognot (ash ,mask ,o)))
                              (ash (logand ,v ,mask) ,o))
                     out)))
            ;; Rewrite > to < in integer choices so UMin/UMax/SMin/SMax match without >
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'if) (= (length expr) 4)
                  (consp (second expr)) (eq (car (second expr)) '>) (= (length (second expr)) 3))
             (cons `(if (< ,(third (second expr)) ,(second (second expr))) ,(third expr) ,(fourth expr)) out))
            ;; Collapse redundant (if (if p p nil) a b) -> (if p a b) (from (or p nil), e.g. BFE)
            ((and (consp expr) (eq (car expr) 'if) (= (length expr) 4)
                  (consp (second expr)) (eq (car (second expr)) 'if) (= (length (second expr)) 4)
                  (equal (second (second expr)) (third (second expr))) (null (fourth (second expr))))
             (cons `(if ,(second (second expr)) ,(third expr) ,(fourth expr)) out))
            ;; Widening F16 -> F32 is exact in all rounding modes; extract non-zero offset half via OpBitFieldUExtract.
            ;; Narrowing F32 -> F16 (:rne/:rtz): (fdaz :f32 x) flushes |x| < 2^-126 -> +-0 which already rounds to +-0 in F16.
            ((and (eq kind :f32) (consp expr) (eq (car expr) 'fcvt) (= (length expr) 5)
                  (eq (second expr) :f32) (eq (third expr) :f16)
                  (let* ((rm (fourth expr)) (src (fifth expr))
                         (rm-alt (if (member rm '(0 :rne)) rm :rne))
                         (src-alt (if (and (consp src) (eq (car src) 'bit-field) (= (length src) 4)
                                           (eql (fourth src) 16) (not (eql (third src) 0)))
                                      `(bit-field ,src 0 16)
                                      src)))
                    (when (or (not (equal rm-alt rm)) (not (equal src-alt src)))
                      (setq out (cons `(fcvt :f32 :f16 ,rm-alt ,src-alt) out))
                      t)))
             out)
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'fcvt) (= (length expr) 5)
                  (eq (second expr) :f16) (eq (third expr) :f32) (member (fourth expr) '(0 :rne 2 :rtz))
                  (consp (fifth expr)) (eq (car (fifth expr)) 'fdaz) (= (length (fifth expr)) 3))
             (cons `(fcvt :f16 :f32 ,(fourth expr) ,(third (fifth expr))) out))
            ;; OpSNegate reads (sext 32 x) after simp stripped the redundant sign extension under wrap 32
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'wrap) (eql (second expr) 32)
                  (consp (third expr)) (eq (car (third expr)) '-) (= (length (third expr)) 2)
                  (not (and (consp (second (third expr))) (eq (car (second (third expr))) 'sext))))
             (cons `(wrap 32 (- (sext 32 ,(second (third expr))))) out))
            ;; (sext k (- x)) mod 2^k = OpBitFieldSExtract of (wrap 32 (- x)) at bits 0..k-1
            ((and (eq kind :u32) (consp expr) (eq (car expr) 'wrap) (eql (second expr) 32)
                  (consp (third expr)) (eq (car (third expr)) 'sext) (= (length (third expr)) 3)
                  (integerp (second (third expr))) (< 0 (second (third expr)) 32)
                  (consp (third (third expr))) (eq (car (third (third expr))) '-)
                  (= (length (third (third expr))) 2))
             (let ((k (second (third expr))) (x (second (third (third expr)))))
               (cons `(wrap 32 (sext ,k (bit-field (wrap 32 (- ,x)) 0 ,k))) out)))
            ;; narrow (sext k x) inside int-to-f -> OpConvertSToF of wrapped OpBitFieldSExtract,
            ;; or narrow (sext 64 x) when x is statically within signed 32-bit range
            ((and (consp expr) (eq (car expr) 'int-to-f) (= (length expr) 4)
                  (consp (fourth expr)) (eq (car (fourth expr)) 'sext) (= (length (fourth expr)) 3)
                  (integerp (second (fourth expr)))
                  (or (< 0 (second (fourth expr)) 32)
                      (and (> (second (fourth expr)) 32)
                           (multiple-value-bind (lo hi) (const-range (third (fourth expr)))
                             (and lo (>= lo (- (ash 1 31))) (< hi (ash 1 31)))))))
             (let ((k (second (fourth expr))) (x (third (fourth expr))))
               (cons `(int-to-f ,(second expr) ,(third expr)
                                ,(if (< k 32) `(sext 32 (wrap 32 (sext ,k ,x))) `(sext 32 (wrap 32 ,x))))
                     out)))
            ;; a choice on a test: OpSelect's condition is the test as a bool
            ((and (consp expr) (eq (car expr) 'if) (= (length expr) 4)
                  (not (and (consp (second expr)) (eq (car (second expr)) '=) (eql (third (second expr)) 1)
                            (let* ((x (second (second expr))) (w (and (not (and (consp x) (eq (car x) 'b2i))) (uwidth x)))) (not (and w (> w 1))))))
                  (not (and *static-p* (funcall *static-p* (second expr))))
                  (or (some #'gpu-float-form-p (cdr expr))
                      (gpu-cmp-form-p (second expr))))
             (cons `(if (= (b2i ,(second expr)) 1) ,(third expr) ,(fourth expr)) out))
            (t out))))

  (defun gpu-scalar-index-alternatives (expr kind)
    "the forms a uint index read at run time (SM53's LDC: a bank's first word plus a word, wrapped to 14
     bits) is also covered as, each an identity of integers: the low W bits of a value, (wrap w x), as
     the value masked (OpBitwiseAnd); a shift down by a constant, (ash x -k), as the shift by the count
     (OpShiftRightLogical's form); a sum or a product of at most 32 bits (GPU-SCALAR-WIDTH) as itself
     modulo 2^32 (OpIAdd, OpIMul). A translator's host takes them with its arrays' tiles (gpuxl.lisp,
     GPUXL-ARRAY-HOST)"
    (cond ((not (and (eq kind :u32) (consp expr) (= (length expr) 3))) nil)
          ((and *static-p* (funcall *static-p* expr)) nil)
          ((and (eq (car expr) 'wrap) (integerp (second expr)) (< 0 (second expr) 32)
                (not (and *static-p* (funcall *static-p* (third expr))))
                (not (and (consp (third expr)) (eq (car (third expr)) 'logand))))
           (list `(logand ,(third expr) ,(1- (ash 1 (second expr))))))
          ((and (eq (car expr) 'ash) (integerp (third expr)) (< -32 (third expr) 0)
                (let ((w (gpu-scalar-width (second expr)))) (and w (<= w 32))))
           (list `(ash ,(second expr) (- ,(- (third expr))))))
          ((and (member (car expr) '(+ *)) (let ((w (gpu-scalar-width expr))) (and w (<= w 32))))
           (list `(wrap 32 ,expr)))
          (t nil)))

  (defun gpu-scalar-width (x)
    "n when X, an integer form, is provably in [0, 2^n) (UWIDTH, or CONST-RANGE's bound), a sum or a
     product of two such forms by their operands' widths; else nil"
    (or (uwidth x)
        (and (consp x) (member (car x) '(+ *)) (= (length x) 3)
             (let ((a (gpu-scalar-width (second x))) (b (gpu-scalar-width (third x))))
               (and a b (if (eq (car x) '+) (+ 1 (max a b)) (+ a b)))))
        (multiple-value-bind (lo hi) (const-range x)
          (and lo (>= lo 0) (integer-length hi)))))

  (defun gpu-scalar-write-kind (target)
    "the cover's kind of a write to TARGET in the scalar view (header): a
     store an effect, every register and slot a uint"
    (if (member (car target) '(:store :sstore)) :effect :u32))

  (defun gpu-scalar-bind-target (tile p k target)
    "General host-GPU :bind-target hook: reject a :u32 <- :f32 identity bitcast
     tile over a float-to-int conversion (if/wrap mentioning fcvt-to-int), so static
     cover-1 cannot take the NaN=0 arm as a cost-0 bitcast with an uncovered branch."
    (declare (ignore p k))
    (let ((body (getf tile :body))
          (params (getf tile :params)))
      (if (and (eq (getf tile :rkind) :u32)
               (equal (getf tile :okinds) '(:f32))
               (= (length params) 1)
               (or (eq body (first params)) (equal body `(wrap 32 ,(first params))))
               (consp target) (member (car target) '(if wrap))
               (mentions-p target '(fcvt-to-int)))
          :reject
          target)))

  ;; ---- the :any-nan float relaxation policy (shared by SPIR-V and DXIL hosts) ----

  (defvar *float-relax-ffma* nil "does FLOAT-RELAX take an FFMA as the rounded product, then the rounded sum?")

  (defun float-directed-rounding-p (rm)
    "True when RM is a directed rounding mode (:rdn/RM, :rup/RP, or :rtz/RZ)."
    (member rm '(2 3 4 :rtz :rup :rdn)))

  (defun float-relax-rounding (expr)
    "EXPR with directed rounding (RM/RP/RZ) on fadd, fsub, fmul, fdiv, and ffma
     replaced by :rne (round to nearest, ties to even)."
    (if (or (atom expr) (eq (car expr) 'quote))
        expr
        (let ((e (mapcar #'float-relax-rounding expr)))
          (if (and (member (car e) '(fadd fsub fmul fdiv ffma))
                   (member (second e) '(:f16 :f32 :f64))
                   (float-directed-rounding-p (third e)))
              `(,(car e) ,(second e) :rne ,@(cdddr e))
              e))))

  (defun fnan-bits-p (fmt bits)
    "is BITS a NaN of FMT?"
    (multiple-value-bind (e m) (ecase fmt (:f16 (values 5 10)) (:f32 (values 8 23)) (:f64 (values 11 52)))
      (and (= (ldb (byte e m) bits) (1- (ash 1 e))) (/= (ldb (byte m 0) bits) 0))))

  (defun float-relax (expr)
    "EXPR with the :any-nan policy's identities, inner forms first: (fapprox
     fmt unit bound x) as X; under *GRV-FLOAT-MODEL* = :UNSAFE, directed
     rounding (RM/RP/RZ) on fadd, fsub, fmul, fdiv, and ffma as :rne; with
     *FLOAT-RELAX-FFMA*, (ffma fmt rne a b c) as (fadd fmt rne (fmul fmt
     rne a b) c), the product flushed ((FDAZ fmt (FFTZ fmt p))) when the
     three operands are (FDAZ); (if (fnan-p fmt x) nan x), a NaN result made
     canonical, as X when NAN is a NaN; (if c x x) as X"
    (if (or (atom expr) (eq (car expr) 'quote))
        expr
        (let ((e (mapcar #'float-relax expr)))
          ;; Directed rounding (RM/RP/RZ -> RNE) is gated strictly behind :unsafe
          ;; so :exact builds never silently drop RM/RP/RZ rounding semantics.
          (when (and (eq *grv-float-model* :unsafe)
                     (member (car e) '(fadd fsub fmul fdiv ffma))
                     (member (second e) '(:f16 :f32 :f64))
                     (float-directed-rounding-p (third e)))
            (setq e `(,(car e) ,(second e) :rne ,@(cdddr e))))
          (cond ((and (eq (car e) 'fapprox) (= (length e) 5)) (fifth e))
                ((and *float-relax-ffma* (eq (car e) 'ffma) (= (length e) 6) (member (third e) '(0 :rne)))
                 (destructuring-bind (fmt rm a b c) (cdr e)
                   ;; operands flushed (FTZ): the device's product is flushed too
                   (let ((p `(fmul ,fmt ,rm ,a ,b)))
                     `(fadd ,fmt ,rm ,(if (every (lambda (x) (and (consp x) (eq (car x) 'fdaz))) (list a b c))
                                          `(fdaz ,fmt (fftz ,fmt ,p))
                                          p)
                            ,c))))
                ((and (eq (car e) 'fftz) (= (length e) 3) (eq (second e) :f16)) (third e))
                ((and (eq (car e) 'if) (= (length e) 4) (equal (third e) (fourth e))) (third e))
                ((and (eq (car e) 'if) (= (length e) 4)
                      (consp (second e)) (integerp (third e))
                      (let* ((cond-e (second e))
                             (fmt (cond ((and (eq (car cond-e) 'fnan-p)
                                              (equal (third cond-e) (fourth e)))
                                         (second cond-e))
                                        ((and (eq (car cond-e) 'if) (null (fourth cond-e))
                                              (consp (second cond-e)) (eq (car (second cond-e)) 'fnan-p)
                                              (consp (third cond-e)) (eq (car (third cond-e)) 'fnan-p))
                                         (second (second cond-e))))))
                        (and (member fmt '(:f16 :f32 :f64))
                             (fnan-bits-p fmt (third e)))))
                 (fourth e))
                (t e)))))

  (defun gpu-dxil-bit-alternatives (expr kind)
    "Bit/shift/MSB solver rewrites shared by targets lacking standalone integer negate/NOT or
     MSB-from-LSB instructions (e.g. DXIL sub(0, a), xor(a, -1), shift-and-mask DPB, firstbithi,
     and dynamic funnel-shift halves)."
    (let ((out (gpu-scalar-alternatives expr kind)))
      (when (consp expr)
        (cond
          ;; (wrap w (- a)) and (wrap w (- (sext w a))) -> (wrap w (- 0 inner))
          ((and (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr))
                (consp (third expr)) (eq (car (third expr)) '-) (= (length (third expr)) 2))
           (let* ((w (second expr))
                  (arg (second (third expr)))
                  (inner (if (and (consp arg) (eq (car arg) 'sext) (= (length arg) 3) (eql (second arg) w))
                             (third arg)
                             arg)))
             (push `(wrap ,w (- 0 ,inner)) out)))
          ;; (wrap w (lognot a)) -> (logxor a (1- (ash 1 w)))
          ((and (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr))
                (consp (third expr)) (eq (car (third expr)) 'lognot) (= (length (third expr)) 2))
           (push `(logxor ,(second (third expr)) ,(1- (ash 1 (second expr)))) out))
          ;; (wrap 32 (dpb ins (byte w o) base)) with static, if-free w >= 0 and o in [0, 31]
          ((and (eq kind :u32) (eq (car expr) 'wrap) (eql (second expr) 32) (= (length expr) 3)
                (consp (third expr)) (eq (car (third expr)) 'dpb) (= (length (third expr)) 4)
                (consp (third (third expr))) (eq (car (third (third expr))) 'byte)
                (= (length (third (third expr))) 3)
                *static-p*
                (let* ((d (third expr)) (w (second (third d))) (o (third (third d))))
                  (and (funcall *static-p* w) (funcall *static-p* o)
                       (not (mentions-p w '(if))) (not (mentions-p o '(if)))
                       (multiple-value-bind (lo hi) (const-range o)
                         (and lo (>= lo 0) (<= hi 31)))
                       (multiple-value-bind (wlo whi) (const-range w)
                         (declare (ignore whi))
                         (and wlo (>= wlo 0))))))
           (let* ((d (third expr)) (ins (second d)) (w (second (third d))) (o (third (third d))) (base (fourth d))
                  (mask `(wrap 32 (ash (- (ash 1 ,w) 1) ,o))))
             (push `(logior (logand ,base (wrap 32 (lognot ,mask)))
                            (logand (wrap 32 (ash ,ins ,o)) ,mask))
                   out)))
          ;; Dynamic funnel shift: (ash a (- x 32)) / (ash a (+ -32 x)) with non-static x >= 0
          ((and (eq kind :u32) (eq (car expr) 'ash) (= (length expr) 3)
                (let ((wa (uwidth (second expr)))) (and wa (<= wa 32)))
                (consp (third expr)) (= (length (third expr)) 3)
                (or (and (eq (car (third expr)) '-) (eql (third (third expr)) 32))
                    (and (eq (car (third expr)) '+) (eql (second (third expr)) -32))))
           (let* ((a (second expr))
                  (c (third expr))
                  (x (if (eq (car c) '-) (second c) (third c))))
             (when (and *static-p* (not (funcall *static-p* x)))
               (multiple-value-bind (xlo xhi) (const-range x)
                 (declare (ignore xhi))
                 (when (and xlo (>= xlo 0))
                   (let ((alt `(if (< ,x 32)
                                   (if (= ,x 0) 0 (ash ,a (- (logand (- 32 ,x) 31))))
                                   (if (< (- ,x 32) 32) (wrap 32 (ash ,a (logand (- ,x 32) 31))) 0))))
                     (setq out (append out (list alt)))))))))
          ;; FLO (sh=0): (wrap 32 (- 31 (clz 32 v))) -> FirstbitHi + 31 - msb
          ((and (eq kind :u32) (eq (car expr) 'wrap) (eql (second expr) 32) (= (length expr) 3)
                (consp (third expr)) (eq (car (third expr)) '-) (= (length (third expr)) 3)
                (eql (second (third expr)) 31)
                (consp (third (third expr))) (eq (car (third (third expr))) 'clz)
                (eql (second (third (third expr))) 32) (= (length (third (third expr))) 3))
           (let* ((v (third (third (third expr))))
                  (alt `(if (= ,v 0) (ones 32) (wrap 32 (- 31 (if (= ,v 0) (ones 32) (clz 32 ,v)))))))
             (setq out (append out (list alt)))))
          ;; Sign-bit selection: (if (= (bit-field x 31 1) 1) ...) -> (if (logbitp 31 x) ...)
          ((and (eq kind :u32) (eq (car expr) 'if) (= (length expr) 4)
                (consp (second expr)) (eq (car (second expr)) '=) (= (length (second expr)) 3)
                (eql (third (second expr)) 1)
                (consp (second (second expr)))
                (member (car (second (second expr))) '(bit-at bit-field))
                (eql (third (second (second expr))) 31))
           (let ((alt `(if (logbitp 31 ,(second (second (second expr)))) ,(third expr) ,(fourth expr))))
             (setq out (append out (list alt)))))))
      out))

  (defun gpu-dxil-any-nan-alternatives (expr kind)
    "GPU-DXIL-BIT-ALTERNATIVES plus :any-nan FLOAT-RELAXATIONS and fsub(-0.0, a) for bitwise float negate."
    (let ((out (append (float-relaxations expr) (gpu-dxil-bit-alternatives expr kind))))
      (when (and (eq kind :f32) (consp expr) (eq (car expr) 'logxor)
                 (= (length expr) 3) (eql (third expr) #x80000000))
        (push `(fsub :f32 :rne #x80000000 ,(second expr)) out))
      out))

  (defparameter *gpu-float-rules*
    '((same-result (c x) (if c x x) x)
      (square-root (f x) (if (and (= (fsign f x) 1) (not (fzero-p f x))) (fdefault-nan f) (fsqrt f :rne x))
       (fsqrt f :rne x))
      (nan-flushed (f x) (fnan-p f (fdaz f x)) (fnan-p f x))
      (inf-flushed (f x) (finf-p f (fdaz f x)) (finf-p f x))
      (log2-one (x) (if (= (feq :f32 x (fconst :f32 1.0)) 1) 0 (flog2 :f32 x)) (flog2 :f32 x))
      (fcvt-u32-guard (v x)
       (if (or (finf-p :f32 v) (fnan-p :f32 v))
           (undefined-behavior)
           (if (<= 0 (fcvt-to-int :f32 :rtz x -1 4294967296) (ones 32))
               (fcvt-to-int :f32 :rtz x -1 4294967296)
               (undefined-behavior)))
       (if (not (and (= (flt :f32 #xBF800000 x) 1) (= (flt :f32 x #x4F800000) 1)))
           (undefined-behavior)
           (fcvt-to-int :f32 :rtz x 0 4294967295)))
      (fcvt-s32-guard (v x)
       (if (or (finf-p :f32 v) (fnan-p :f32 v))
           (undefined-behavior)
           (if (<= -2147483648 (fcvt-to-int :f32 :rtz x -2147483649 2147483648) 2147483647)
               (wrap 32 (fcvt-to-int :f32 :rtz x -2147483649 2147483648))
               (undefined-behavior)))
       (if (not (and (= (fle :f32 #xCF000000 x) 1) (= (flt :f32 x #x4F000000) 1)))
           (undefined-behavior)
           (wrap 32 (fcvt-to-int :f32 :rtz x -2147483648 2147483647)))))
    "IEEE float semantic normalization rules shared across GPU targets (SPIR-V, DXIL).")

  (defun apply-gpu-float-rules (x &optional extra-rules)
    "Recursively rewrite X under EXTRA-RULES and *GPU-FLOAT-RULES*."
    (let ((x (if (and (consp x) (not (eq (car x) 'quote)))
                 (mapcar (lambda (y) (apply-gpu-float-rules y extra-rules)) x)
                 x)))
      (dolist (r (append extra-rules *gpu-float-rules*) x)
        (destructuring-bind (name vars pattern replacement) r
          (declare (ignore name))
          (let ((b (unify pattern x vars nil)))
            (unless (eq b :fail)
              (return (apply-gpu-float-rules (sublis b replacement) extra-rules))))))))

  (defun gpu-body-mentions-p (form package names)
    "True when FORM or any expanded macro from PACKAGE references a symbol in NAMES."
    (cond ((atom form) nil)
          ((eq (car form) 'quote) nil)
          ((and (symbolp (car form)) (member (symbol-name (car form)) names :test #'string=)) t)
          ((and (symbolp (car form)) (eq (symbol-package (car form)) package) (macro-function (car form)))
           (gpu-body-mentions-p (macroexpand-1 form) package names))
          (t (loop for f on form thereis (gpu-body-mentions-p (car f) package names)))))

  (defun gpu-float-insn-p (form package)
    "True when guest instruction body FORM computes with floating-point operations."
    (gpu-body-mentions-p form package
                         '("FADD" "FSUB" "FMUL" "FFMA" "FDIV" "FSQRT" "FAPPROX" "FCVT" "INT-TO-F"
                           "FCVT-TO-INT" "FROUND-INT" "FLT" "FLE" "FEQ" "FUNORD" "FMIN" "FMAX")))

  (defun gpu-directed-rounding-op-p (expr)
    "True when EXPR contains fadd, fsub, fmul, fdiv, or ffma with directed rounding (RM/RP/RZ)."
    (cond ((or (atom expr) (eq (car expr) 'quote)) nil)
          ((and (member (car expr) '(fadd fsub fmul fdiv ffma))
                (member (second expr) '(:f16 :f32 :f64))
                (float-directed-rounding-p (third expr)))
           t)
          (t (some #'gpu-directed-rounding-op-p (cdr expr)))))

  (defun gpu-rounding-relaxed-p (guest-expr plan host)
    "Non-nil (:unsafe-rm->rne) when *GRV-FLOAT-MODEL* is :UNSAFE, HOST has :policy :any-nan,
     GUEST-EXPR uses directed rounding on fadd/fsub/fmul/fdiv/ffma, and PLAN lowers it without
     directed rounding (relaxed to :rne rather than an exact directed sequence)."
    (when (and (eq *grv-float-model* :unsafe)
               (consp host)
               (eq (getf host :policy) :any-nan)
               (gpu-directed-rounding-op-p guest-expr))
      (let ((hexpr (catch 'unprovable (host-plan-expr plan host))))
        (when (and (not (and (consp hexpr) (eq (car hexpr) :unsupported)))
                   (not (gpu-directed-rounding-op-p hexpr)))
          :unsafe-rm->rne))))

  (defun gpu-body-directed-rounding-p (form package)
    "True when unexpanded guest instruction body FORM may emit directed rounding via RM-OF
     or an explicit directed rounding mode on fadd/fsub/fmul/fdiv/ffma."
    (cond ((atom form) nil)
          ((eq (car form) 'quote) nil)
          ((and (symbolp (car form)) (string= (symbol-name (car form)) "RM-OF")) t)
          ((and (member (car form) '(fadd fsub fmul fdiv ffma))
                (float-directed-rounding-p (third form)))
           t)
          ((and (symbolp (car form)) (eq (symbol-package (car form)) package) (macro-function (car form)))
           (gpu-body-directed-rounding-p (macroexpand-1 form) package))
          (t (loop for f on form thereis (gpu-body-directed-rounding-p (car f) package)))))

  (defun gpu-relaxed-p (form package &optional (names '("FAPPROX" "CANON")))
    "True when guest instruction body FORM exercises :any-nan relaxation rules."
    (or (gpu-body-mentions-p form package names)
        (and (eq *grv-float-model* :unsafe)
             (gpu-body-directed-rounding-p form package))))

  (defvar *gpu-tex-tiles* nil)

  (defun gpu-tex-tiles ()
    "Shared scalar GPU texture sample/fetch/gather/query tiles over core's SHADE-TEX-* forms."
    (or *gpu-tex-tiles*
        (setq *gpu-tex-tiles*
              (flet ((tex-tile (op params okinds body)
                       (list :op op :rkind :u32 :lanes 1 :params params :okinds okinds :body body)))
                (let ((out nil))
                  (dotimes (dim 4)
                    (dolist (flags '(0 2 4 6))
                      (dotimes (k 4)
                        (dolist (lod-kind '(0 1 2))
                          (push (tex-tile `(:tex :sample ,dim ,lod-kind ,flags ,k) '(h x y z ref lod)
                                          '(:handle :f32 :f32 :f32 :f32 :f32)
                                          `(shade-tex-sample ,k h ,dim ,lod-kind ,flags x y z ref lod))
                                out))
                        (when (member flags '(0 4))
                          (push (tex-tile `(:tex :fetch ,dim 0 ,flags ,k) '(h x y z lod)
                                          '(:handle :u32 :u32 :u32 :u32)
                                          `(shade-tex-fetch ,k h ,dim ,flags x y z lod))
                                out))
                        (when (member flags '(0 2 4 6))
                          (dotimes (comp 4)
                            (push (tex-tile `(:tex :gather ,dim ,comp ,flags ,k) '(h x y z ref)
                                            '(:handle :f32 :f32 :f32 :f32)
                                            `(shade-tex-gather ,k h ,dim ,flags ,comp x y z ref))
                                  out))))))
                  (dotimes (k 4)
                    (push (tex-tile `(:tex :query 0 0 0 ,k) '(h lod) '(:handle :u32)
                                    `(shade-tex-query ,k h lod))
                          out))
                  (nreverse out))))))

  (defun float-relaxations (expr)
    "the forms the :any-nan policy also takes for EXPR: FLOAT-RELAX's, where it changes EXPR"
    (let ((r (float-relax expr)))
      (if (equal r expr) nil (list r)))))

;;; ---- shared runtime GPU / core:gfx / format / block-linear helpers (C99-lowerable) ----------------------------

(defun gpu-btag-make (mode op bank1 off1 bank2 off2 imm)
  "Encode a bindless handle descriptor into u64: bit 63=1, 60..62 mode, 59 op, 0..18 bank1:5|off1:14, 20..51."
  (declare (type (unsigned-byte 8) mode op bank1 bank2)
           (type (unsigned-byte 32) off1 off2 imm))
  (logior (ash 1 63)
          (ash (logand mode 7) 60)
          (ash (logand op 1) 59)
          (logand bank1 31)
          (ash (logand off1 #x3FFF) 5)
          (if (or (= mode 3) (= mode 4))
              (ash (logand imm #xFFFFFFFF) 20)
              (logior (ash (logand bank2 31) 20) (ash (logand off2 #x3FFF) 25)))))

(defun gpu-btag-mode (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 3 60) tag))
(defun gpu-btag-op (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 1 59) tag))
(defun gpu-btag-bank1 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 5 0) tag))
(defun gpu-btag-off1 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 14 5) tag))
(defun gpu-btag-bank2 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 5 20) tag))
(defun gpu-btag-off2 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 14 25) tag))
(defun gpu-btag-imm (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 32 20) tag))

(defun gpu-combine-tags (op t1 t2)
  "Combine two tracked bindless tags T1 and T2 by OP (0 OR, 1 ADD), 0 when not representable."
  (declare (type (unsigned-byte 8) op) (type (unsigned-byte 64) t1 t2))
  (when (or (= t1 0) (= t2 0)) (return-from gpu-combine-tags 0))
  (let ((m1 (gpu-btag-mode t1)) (m2 (gpu-btag-mode t2)))
    (declare (type (unsigned-byte 8) m1 m2))
    (when (and (= m1 3) (= m2 3))
      (let* ((a (gpu-btag-imm t1)) (b (gpu-btag-imm t2))
             (v (logand (if (= op 0) (logior a b) (+ a b)) #xFFFFFFFF)))
        (declare (type (unsigned-byte 32) a b v))
        (return-from gpu-combine-tags (gpu-btag-make 3 0 0 0 0 0 v))))
    (when (and (= m2 3) (= (gpu-btag-imm t2) 0)) (return-from gpu-combine-tags t1))
    (when (and (= m1 3) (= (gpu-btag-imm t1) 0)) (return-from gpu-combine-tags t2))
    (when (and (= m1 3) (/= m2 3))
      (let ((tmp t1)) (setq t1 t2 t2 tmp m1 m2 m2 3)))
    (cond ((and (= m1 1) (= m2 1))
           (gpu-btag-make 2 op (gpu-btag-bank1 t1) (gpu-btag-off1 t1)
                          (gpu-btag-bank1 t2) (gpu-btag-off1 t2) 0))
          ((and (= m1 1) (= m2 3))
           (gpu-btag-make 4 op (gpu-btag-bank1 t1) (gpu-btag-off1 t1) 0 0 (gpu-btag-imm t2)))
          ((and (= m1 4) (= m2 3) (= (gpu-btag-op t1) op))
           (let* ((a (gpu-btag-imm t1)) (b (gpu-btag-imm t2))
                  (v (logand (if (= op 0) (logior a b) (+ a b)) #xFFFFFFFF)))
             (declare (type (unsigned-byte 32) a b v))
             (gpu-btag-make 4 op (gpu-btag-bank1 t1) (gpu-btag-off1 t1) 0 0 v)))
          (t 0))))

(defmacro gpu-eval-bindless (tag (bank-var off-var) &body read-word)
  "Evaluate tracked bindless descriptor TAG using READ-WORD over (BANK-VAR OFF-VAR) -> u32 handle."
  (let ((tg (gensym "TAG")) (mode (gensym "MODE")) (op (gensym "OP"))
        (a (gensym "A")) (b (gensym "B")))
    (flet ((rd (bk of)
             `(let ((,bank-var ,bk) (,off-var ,of))
                (declare (type (unsigned-byte 32) ,bank-var ,off-var))
                ,@read-word)))
      `(let* ((,tg ,tag) (,mode (gpu-btag-mode ,tg)) (,op (gpu-btag-op ,tg)))
         (declare (type (unsigned-byte 64) ,tg) (type (unsigned-byte 8) ,mode ,op))
         (case ,mode
           (1 ,(rd `(gpu-btag-bank1 ,tg) `(gpu-btag-off1 ,tg)))
           (2 (let ((,a ,(rd `(gpu-btag-bank1 ,tg) `(gpu-btag-off1 ,tg)))
                    (,b ,(rd `(gpu-btag-bank2 ,tg) `(gpu-btag-off2 ,tg))))
                (logand (if (= ,op 0) (logior ,a ,b) (+ ,a ,b)) #xFFFFFFFF)))
           (3 (gpu-btag-imm ,tg))
           (4 (let ((,a ,(rd `(gpu-btag-bank1 ,tg) `(gpu-btag-off1 ,tg)))
                    (,b (gpu-btag-imm ,tg)))
                (logand (if (= ,op 0) (logior ,a ,b) (+ ,a ,b)) #xFFFFFFFF)))
           (otherwise 0))))))

(defmacro gpu-page-walk ((gva bytes translate-sym pa-var pos-var &key (off 0) off-var)
                         &key unmap-w unmap-b word-form byte-form)
  "Walk guest GPU virtual memory range [GVA, GVA + BYTES) in 4 KiB page chunks via TRANSLATE-SYM."
  (let ((n (gensym "N")) (done (gensym "DONE")) (cur-gva (gensym "GVA"))
        (rem (gensym "REM")) (chunk (gensym "CHUNK")) (cpu (gensym "CPU"))
        (cur-off (or off-var (gensym "OFF"))))
    `(let ((,done 0) (,cur-off ,off) (,cur-gva ,gva) (,n (wrap 32 ,bytes)))
       (declare (type (unsigned-byte 32) ,done ,cur-off ,n) (type (unsigned-byte 64) ,cur-gva))
       (loop while (< ,done ,n) do
         (let* ((,rem (- #x1000 (logand ,cur-gva #xFFF)))
                (,chunk (min (- ,n ,done) ,rem))
                (,cpu (,translate-sym ,cur-gva))
                (,pos-var 0))
           (declare (type (unsigned-byte 32) ,rem ,chunk ,pos-var) (type (unsigned-byte 64) ,cpu))
           (if (= ,cpu 0)
               (progn
                 (loop while (<= (+ ,pos-var 4) ,chunk) do
                   ,unmap-w (setq ,pos-var (+ ,pos-var 4)))
                 (loop while (< ,pos-var ,chunk) do
                   ,unmap-b (setq ,pos-var (+ ,pos-var 1))))
               (let ((,pa-var (ldb (byte 39 0) ,cpu)))
                 (declare (type (unsigned-byte 64) ,pa-var))
                 (loop while (and (< ,pos-var ,chunk) (/= (logand (+ ,pa-var ,pos-var) 3) 0)) do
                   ,byte-form (setq ,pos-var (+ ,pos-var 1)))
                 (loop while (<= (+ ,pos-var 4) ,chunk) do
                   ,word-form (setq ,pos-var (+ ,pos-var 4)))
                 (loop while (< ,pos-var ,chunk) do
                   ,byte-form (setq ,pos-var (+ ,pos-var 1)))))
           (setq ,done (+ ,done ,chunk)
                 ,cur-off (wrap 32 (+ ,cur-off ,chunk))
                 ,cur-gva (wrap 64 (+ ,cur-gva ,chunk))))))))

(defmacro define-gpu-texfmt-helpers (kind-fn attr-fn rt-fn &key (min-code 0))
  "Generate C99-lowerable numeric-kind (0=float/norm, 1=uint, 2=sint) lookup and packed
   vertex-attr / render-target numeric-type masks over core:*texfmts* and core:gfx."
  (let ((cases nil))
    (dolist (f core::*texfmts*)
      (let ((code (core::tf-code f)))
        (when (>= code min-code)
          (let* ((fields (core::texfmt-fields f))
                 (nk (if (or (null fields)
                             (some (lambda (c) (member (symbol-name (first c)) '("D" "S") :test #'string=)) fields))
                         0
                         (cond ((some (lambda (c) (string= (symbol-name (third c)) "UINT")) fields) 1)
                               ((some (lambda (c) (string= (symbol-name (third c)) "SINT")) fields) 2)
                               (t 0)))))
            (when (/= nk 0) (push `(,code ,nk) cases))))))
    `(progn
       (defun ,kind-fn (code)
         "Numeric kind of texel format CODE: 0 float/norm, 1 uint, 2 sint."
         (declare (type (unsigned-byte 32) code))
         (case code ,@(nreverse cases) (otherwise 0)))
       (defun ,attr-fn (gfx)
         "Packed 2-bit per-attribute numeric kind (1=uint, 2=sint) for active vertex attrs of GFX."
         (declare (type gfx gfx))
         (let ((mask 0))
           (declare (type (unsigned-byte 64) mask))
           (dotimes (i 32 mask)
             (when (/= (gfx-ref gfx vertex-attribute i enable) 0)
               (let ((k (,kind-fn (gfx-ref gfx vertex-attribute i format))))
                 (declare (type (unsigned-byte 8) k))
                 (when (/= k 0)
                   (setq mask (logior mask (ash k (* 2 i))))))))))
       (defun ,rt-fn (gfx)
         "Packed 2-bit per-target numeric kind (1=uint, 2=sint) for active color render targets of GFX."
         (declare (type gfx gfx))
         (let ((mask 0) (nrt (min 8 (gfx-ref gfx color-target count))))
           (declare (type (unsigned-byte 32) mask nrt))
           (dotimes (c nrt mask)
             (let ((addr (gfx-ref gfx attachment c address))
                   (fmt (gfx-ref gfx color-target c format)))
               (declare (type (unsigned-byte 64) addr) (type (unsigned-byte 32) fmt))
               (when (and (/= addr 0) (/= fmt 0))
                 (let ((k (,kind-fn fmt)))
                   (declare (type (unsigned-byte 8) k))
                   (when (/= k 0)
                     (setq mask (logior mask (ash k (* 2 c))))))))))))))

(defun gpu-gfx-index-bytes (itype)
  "Byte stride (1, 2, or 4) of core:gfx index-type code ITYPE."
  (declare (type (unsigned-byte 8) itype))
  (gfx-index-bytes itype))

(defun gpu-gfx-normalize-viewports (pg)
  "Flip negative viewport widths/heights and clamp depth range onto [0, 1] in PG."
  (declare (type gfx pg))
  (gfx-normalize-viewports pg))

(defun gpu-gfx-clamp-scissor (dst src idx pw ph)
  "Clamp scissor IDX from SRC into DST within pass bounds PW x PH."
  (declare (type gfx dst src) (type (unsigned-byte 32) idx pw ph))
  (gfx-clamp-scissor dst src idx pw ph))

(defun gpu-tex-levels (w h d is-cube levels)
  "Clamp mip count LEVELS to the valid mip chain length for W x H x D."
  (declare (type (unsigned-byte 32) w h d levels))
  (gfx-tex-levels w h d is-cube levels))

(defun gpu-bl-level-bh (rows bh)
  "Block height (log2 GOBs) for a block-linear mip level ROWS block-rows high from base BH."
  (declare (type (unsigned-byte 32) rows bh))
  (gfx-bl-level-bh rows bh))

(defun gpu-bl-level-bd (d bd level)
  "Block depth (log2 slices) for block-linear mip LEVEL from base depth D and base BD."
  (declare (type (unsigned-byte 32) d bd level))
  (gfx-bl-level-bd d bd level))
