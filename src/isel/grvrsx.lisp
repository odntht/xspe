;;;; grvrsx.lisp - the RSX back end of grv: a graph of grv.lisp lowered to a vertex program, by the build's proved plans.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A value is one component of a temporary (R0.x is 0, R0.y 1), given by core's allocator (grvalloc.lisp); a bool is
;;;; 1.0 or 0 there, as rsxfp.lisp's tiles have it. An instruction is one tile: its result goes to one component, so a
;;;; word uses one of its two slots and one of its four lanes (a packer is to come).
;;;;
;;;; An operand is read in place (*GRV-RA-DIRECT*) where the word can: an input, a word of constant bank 0, a literal, a
;;;; value negated or made absolute. A word names one input and one constant register: a second one of either is moved to
;;;; R0 first. The literals are constants too, behind the guest's: *GRX-LITS*, from register LIT-BASE.
;;;;
;;;; Not written here: which instruction serves a node (grvrules.lisp's plans on rsxfp.lisp's tiles, from the DEFINSNs), the
;;;; registers (core's grvalloc.lisp), a word's fields (core's ISA-WORD-PUT, from the encoding), where a slot's result goes
;;;; and how many registers there are (src/isa/rsx/vp.lisp). What is the vertex program's own here, and what its description
;;;; would have to state for it to go (issue #3988):
;;;;   - a word names one input and one constant register for its three sources: that an operand reads the field ISRC or
;;;;     CSRC is said in VP-OPERAND's code alone; as a fact of the operand it is a rule for any host's words;
;;;;   - the bits inside a source (type, temporary, component, sign) are in no DEFISA field, so VP-SRC-BITS writes them;
;;;;   - a bool is 1.0 or 0, and the choice is a write to a condition register and one under it: a tile of three words;
;;;;   - literals are constant registers behind the guest's: the description knows no constants of the program's own;
;;;;   - the last instruction has the END bit.
;;;;
;;;;   (grvrsx-vp-compile lit-base outs)  the graph made (roots given), RSXGRV-VP-GRAPH's numbers: input 4i + c, output
;;;;       4k + c, constant bank 0; OUTS bit k: o[k] is written -> the instructions in *GRX-CODE* (four words each, D0
;;;;       first), or 0 (*GRX-WHY*: 1 a kind of no form, *GRX-WHY-KIND*; 2 a branch or a loop; 3 the program's 544
;;;;       slots; 4 registers; 5 the graph is too big; 6 the constant registers)

(in-package :isel)

(defconstant +grx-max-insns+ (floor (isa.rsx::rsx-program-words) 4))
(defconstant +grx-consts+ (floor (isa.rsx::rsx-constant-words) 4))
(defconstant +grx-scratch+ 2 "R0.x and R0.y: a word's second and third constant or input")
(defconstant +grx-regs+ (* 4 isa.rsx::+vp-temps+))

(defconstant +grvrsx-vp-expand-slot+ (grv-reserve-expand-slot :rsx-vp))
(declaim (type (simple-array (unsigned-byte 8) (256)) *grvrsx-vp-expanded*)
         (type (simple-array u32 (2176)) *grx-code*) (type (simple-array u32 (1872)) *grx-lits*)
         (type (simple-array u32 (4)) *grx-w*) (type (simple-array u32 (3)) *grx-st* *grx-si* *grx-sc* *grx-sn* *grx-sa*)
         (type u32 *grx-n* *grx-nlits* *grx-lit-base* *grx-outs* *grx-why* *grx-why-kind* *grx-cc*))
(defvar *grvrsx-vp-expanded* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "the kinds the vertex program has expanded (grvexp.lisp)")
(defvar *grx-code* (make-array 2176 :element-type 'u32 :initial-element 0) "the instructions' words")
(defvar *grx-lits* (make-array 1872 :element-type 'u32 :initial-element 0) "the literals, four a register")
(defvar *grx-w* (make-array 4 :element-type 'u32 :initial-element 0) "the word being made")
(defvar *grx-st* (make-array 3 :element-type 'u32 :initial-element 0) "source J's type bits, 0 not read")
(defvar *grx-si* (make-array 3 :element-type 'u32 :initial-element 0) "its register")
(defvar *grx-sc* (make-array 3 :element-type 'u32 :initial-element 0) "its component")
(defvar *grx-sn* (make-array 3 :element-type 'u32 :initial-element 0) "1: negated")
(defvar *grx-sa* (make-array 3 :element-type 'u32 :initial-element 0) "1: absolute, before that")
(defparameter *grx-n* 0 "instructions")
(defparameter *grx-nlits* 0)
(defparameter *grx-lit-base* 0)
(defparameter *grx-outs* 0)
(defparameter *grx-why* 0)
(defparameter *grx-why-kind* 0)
(defparameter *grx-cc* 0 "the bool whose 1.0 or 0 is in CC0.x, its node, or +GRV-NONE+")

;;; ---- build time: the word's fields and a source's bits, from vp.lisp

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grx-src-base (type) (isa.rsx::vp-src-bits type 0 :swz "x"))
  (defparameter *grx-src-steps*
    (let ((x (grx-src-base :temp)))
      (list (- (isa.rsx::vp-src-bits :temp 1 :swz "x") x) (- (isa.rsx::vp-src-bits :temp 0 :swz "y") x)
            (- (isa.rsx::vp-src-bits :temp 0 :swz "x" :neg t) x)))
    "what a source's bits grow by for a register, a component and the negation")
  ;; a source's bits are that sum
  (loop for type in '(:temp :input :const)
        do (loop for i in '(0 1 47)
                 do (dotimes (c 4)
                      (dolist (neg '(nil t))
                        (unless (= (isa.rsx::vp-src-bits type i :swz (string (char "xyzw" c)) :neg neg)
                                   (+ (grx-src-base type) (* i (first *grx-src-steps*)) (* c (second *grx-src-steps*))
                                      (if neg (third *grx-src-steps*) 0)))
                          (error "grvrsx: a source's bits are no sum of its parts"))))))

  (defun grx-operand-lane (abs neg)
    (eval `(lambda (x) ,(rsxfp-lane (rsxfp-of :rsx-vp :operand) (cons 'abs abs) (cons 'neg neg)))))
  (defparameter *grx-sign* (funcall (grx-operand-lane 0 1) 0) "the bit a negation turns over")
  (defparameter *grx-mag* (funcall (grx-operand-lane 1 0) #xFFFFFFFF) "the bits an absolute value keeps")
  (dolist (v (append '(0 #xFFFFFFFF #x7FC00001 #xFF800001) (loop for b below 32 collect (ash 1 b))))
    (unless (and (= (funcall (grx-operand-lane 0 1) v) (logxor v *grx-sign*))
                 (= (funcall (grx-operand-lane 1 0) v) (logand v *grx-mag*))
                 (= (funcall (grx-operand-lane 1 1) v) (logior v *grx-sign*)))
      (error "grvrsx: the operand's negation and absolute value are not the sign bit's xor and and at ~X" v)))

  (defun grx-template (name)
    "-> the four words of instruction NAME with no source and no result, and whether it is of the scalar slot"
    (let* ((sym (intern name :isa.rsx)) (vec (find sym (isa-insn-list 'isa.rsx::rsx-vpv) :key #'insn-name)))
      (values (isa.rsx::vp-encode-words (isa.rsx::vp-assemble (if vec :vec :sca) sym :vmask "" :smask "" :src0 0 :src1 0 :src2 0))
              (if vec 0 1))))

  (defun grx-source-form (j spec bind args)
    (cond ((null spec) `(setf (aref *grx-st* ,j) 0))
          ((integerp spec) `(grx-operand ,j ,(funcall bind (nth spec args)) 0))
          ((eq (first spec) :neg) `(grx-operand ,j ,(funcall bind (nth (second spec) args)) 1))
          (t `(grx-literal ,j ,(second spec)))))

  (defun grx-emit-call (plan x bind)
    "PLAN's instructions with node X's value as their result, BIND the form of an operand's node"
    (destructuring-bind (op &rest args) plan
      (unless (every #'integerp args) (error "grvrsx: a plan of more than one form (~S)" plan))
      (if (eq (first op) :select)
          `(grx-select ,x ,(second op) ,@(mapcar bind args))
          (progn
            (unless (= 1 (length (rsxfp-forms (find (intern (first op) :isa.rsx) (rsxfp-insns :rsx-vp) :key #'insn-name))))
              (error "grvrsx: ~A gives its value in component ~D alone" (first op) (second op)))
            (multiple-value-bind (words sca) (grx-template (first op))
              `(progn ,@(loop for spec in (third op) for j from 0 collect (grx-source-form j spec bind args))
                      (grx-op ,@words ,sca (aref *grv-ra-reg* ,x) 0)))))))

  (defun grx-special-kinds (kinds expand)
    "((kind how operand op) ...): the kinds without a plan (of KINDS, or in EXPAND) that a tile has when one OPERAND is 1.0
     (HOW :one) or an absolute value (:abs): the kind's own meaning with that put in, as RSXFP-TILE writes a body, is the
     tile's on the one operand left"
    (loop for name in (remove-duplicates (append (loop for (n nil plan) in kinds unless plan collect n) expand) :test #'string=)
          append (let* ((params (grv-kind-prop name :params)) (body (grv-kind-prop name :body)) (n (length params)))
                   (loop for (how at left) in (cond ((= n 1) '((:abs 0 0))) ((= n 2) '((:one 0 1) (:one 1 0))) (t nil))
                         for with = (if (eq how :one) *rsxfp-one* (rsxfp-lane (rsxfp-of :rsx-vp :operand) '(abs . 1)))
                         for m = (canon (let-inline (explicit-conditions (subst with (nth at params) (if (= at left) body (subst 'x (nth left params) body))))))
                         for tl = (find-if (lambda (tl) (and (eq (getf tl :rkind) :u32) (= (length (getf tl :params)) 1)
                                                             (equal (subst 'x (first (getf tl :params)) (getf tl :body)) m)))
                                           (rsxfp-tiles :rsx-vp))
                         when (and tl (member name (append expand (mapcar #'first kinds)) :test #'string=))
                           return (list (list name how at left (getf tl :op))))))))

;; (the two slots are one word, whose fields each instruction has: VNOP's)
(defmacro grx-put (name v) `(isa-word-put *grx-w* isa.rsx::rsx-vpv isa.rsx::vnop ,name ,v))
(defmacro grx-set (name v) `(isa-word-set *grx-w* isa.rsx::rsx-vpv isa.rsx::vnop ,name ,v))

(defmacro grx-type (type) (ldb (byte 17 0) (grx-src-base type)))

;;; ---- the word

(defun grx-refuse (why kind)
  (declare (type u32 why kind))
  (when (= *grx-why* 0) (setq *grx-why* why *grx-why-kind* kind))
  nil)

(defun grx-begin (w0 w1 w2 w3)
  (declare (type u32 w0 w1 w2 w3))
  (setf (aref *grx-w* 0) w0 (aref *grx-w* 1) w1 (aref *grx-w* 2) w2 (aref *grx-w* 3) w3)
  nil)

(defun grx-end ()
  "the word made is the next instruction"
  (if (>= *grx-n* +grx-max-insns+)
      (grx-refuse 3 0)
      (progn (dotimes (i 4) (setf (aref *grx-code* (+ (* 4 *grx-n*) i)) (aref *grx-w* i)))
             (setq *grx-n* (+ *grx-n* 1))))
  nil)

(defun grx-src (type reg comp neg)
  (declare (type u32 type reg comp neg))
  (macrolet ((sum () `(+ type (* reg ,(first *grx-src-steps*)) (* comp ,(second *grx-src-steps*)) (* neg ,(third *grx-src-steps*)))))
    (the u32 (wrap 32 (sum)))))

(defmacro grx-begin-move () `(grx-begin ,@(grx-template (rsxfp-move :rsx-vp))))

(defun grx-put-place (sca kind reg)
  "where the result goes: KIND 0 temporary REG's component, 1 output's, 2 CC0"
  (declare (type u32 sca kind reg))
  (macrolet ((slot (isa)
               (destructuring-bind (&key temp out mask) (rest (assoc isa isa.rsx::*vp-results*))
                 `(progn (case kind
                           (0 (grx-set ,temp (ash reg -2)))
                           (1 (grx-set isa.rsx::dst (ash reg -2)) ,@(mapcar (lambda (f) `(grx-put ,f 1)) out))
                           (otherwise nil))
                         (case (logand reg 3) ,@(loop for f in mask for c from 0 collect `(,(if (= c 3) 'otherwise c) (grx-put ,f 1))))))))
    (if (= sca 1) (slot isa.rsx::rsx-vps) (slot isa.rsx::rsx-vpv)))
  nil)

;;; ---- operands

(defun grx-literal (j bits)
  "source J is the word BITS, a constant register's component"
  (declare (type u32 j bits))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (and (< i *grx-nlits*) (/= (aref *grx-lits* i) bits)) do (incf i))
    (when (= i *grx-nlits*)
      (if (>= (+ *grx-lit-base* (ash i -2)) +grx-consts+)
          (progn (grx-refuse 6 0) (setq i 0))
          (progn (setf (aref *grx-lits* i) bits) (setq *grx-nlits* (+ i 1)))))
    (setf (aref *grx-st* j) (grx-type :const) (aref *grx-si* j) (+ *grx-lit-base* (ash i -2)) (aref *grx-sc* j) (logand i 3)
          (aref *grx-sn* j) 0 (aref *grx-sa* j) 0))
  nil)

(defun grx-word-value (x)
  "the 32 bits of constant X in a register: a bool's are 1.0 or 0"
  (declare (type u32 x))
  (the u32 (if (= (aref *grv-type* x) +grv-bool+)
               (if (= (logand (grv-imm-of x) 1) 1) #x3F800000 0)
               (logand (grv-imm-of x) #xFFFFFFFF))))

(defun grx-sign-node (x)
  "1 when X is a value negated, 2 one made absolute, 3 both; its constant is the second operand"
  (declare (type u32 x))
  (let ((k (aref *grv-kind* x)))
    (declare (type u32 k))
    (if (and (or (= k (grv-kind "xor")) (= k (grv-kind "and")) (= k (grv-kind "or"))) (grv-const-p (grv-arg-of x 1)))
        (let ((c (grx-word-value (grv-arg-of x 1))))
          (declare (type u32 c))
          (macrolet ((sign () *grx-sign*) (mag () *grx-mag*))
            (the u32 (cond ((and (= k (grv-kind "xor")) (= c (sign))) 1)
                           ((and (= k (grv-kind "and")) (= c (mag))) 2)
                           ((and (= k (grv-kind "or")) (= c (sign))) 3)
                           (t 0)))))
        0)))

(defun grx-operand (j node neg)
  "source J is NODE's value, negated when NEG"
  (declare (type u32 j node neg))
  (let ((x (grv-ra-node-of node)) (n neg) (a 0))
    (declare (type u32 x n a))
    ;; the operand's own lane makes it absolute, then negates it: what is inside an absolute value has lost its sign
    (loop
      (let ((s (if (grv-ra-direct-p x) (grx-sign-node x) 0)))
        (declare (type u32 s))
        (when (= s 0) (return))
        (when (and (= a 0) (/= (logand s 1) 0)) (setq n (logxor n 1)))
        (when (/= (logand s 2) 0) (setq a 1))
        (setq x (grv-ra-node-of (grv-arg-of x 0)))))
    (let ((k (aref *grv-kind* x)))
      (declare (type u32 k))
      (cond ((= k (grv-kind "const")) (grx-literal j (grx-word-value x)))
            ((= k (grv-kind "input"))
             (setf (aref *grx-st* j) (grx-type :input) (aref *grx-si* j) (ash (grv-imm-of x) -2) (aref *grx-sc* j) (logand (grv-imm-of x) 3)))
            ((= k (grv-kind "cbank"))
             (let ((w (grv-imm-of (grv-arg-of x 0))))
               (setf (aref *grx-st* j) (grx-type :const) (aref *grx-si* j) (ash w -2) (aref *grx-sc* j) (logand w 3))))
            (t (let ((r (aref *grv-ra-reg* x)))
                 (declare (type u32 r))
                 (setf (aref *grx-st* j) (grx-type :temp) (aref *grx-si* j) (ash r -2) (aref *grx-sc* j) (logand r 3))))))
    (setf (aref *grx-sn* j) n (aref *grx-sa* j) a))
  nil)

(defun grx-one-of (type)
  "sources of TYPE name one register: another one's component is moved to R0"
  (declare (type u32 type))
  (let ((reg +grv-none+))
    (declare (type u32 reg))
    (dotimes (j 3)
      (when (= (aref *grx-st* j) type)
        (cond ((= reg +grv-none+) (setq reg (aref *grx-si* j)))
              ((/= reg (aref *grx-si* j))
               (grx-begin-move)
               (grx-put "SRC0" (grx-src type 0 (aref *grx-sc* j) 0))
               (if (= type (grx-type :input)) (grx-put "ISRC" (aref *grx-si* j)) (grx-put "CSRC" (aref *grx-si* j)))
               (grx-put-place 0 0 (- j 1))
               (grx-end)
               (setf (aref *grx-st* j) (grx-type :temp) (aref *grx-si* j) 0 (aref *grx-sc* j) (- j 1)))))))
  nil)

(defun grx-put-sources ()
  (dotimes (j 3)
    (let ((type (aref *grx-st* j)))
      (declare (type u32 type))
      (when (/= type 0)
        ;; an input's and a constant's register are the word's
        (let* ((own (= type (grx-type :temp)))
               (bits (grx-src type (if own (aref *grx-si* j) 0) (aref *grx-sc* j) (aref *grx-sn* j))))
          (declare (type u32 bits))
          (case j (0 (grx-put "SRC0" bits)) (1 (grx-put "SRC1" bits)) (otherwise (grx-put "SRC2" bits)))
          (when (= (aref *grx-sa* j) 1) (case j (0 (grx-put "ABS0" 1)) (1 (grx-put "ABS1" 1)) (otherwise (grx-put "ABS2" 1))))))))
  ;; (once each: GRX-PUT adds bits to a field of 0)
  (let ((in 0) (co 0))
    (declare (type u32 in co))
    (dotimes (j 3)
      (when (= (aref *grx-st* j) (grx-type :input)) (setq in (aref *grx-si* j)))
      (when (= (aref *grx-st* j) (grx-type :const)) (setq co (aref *grx-si* j))))
    (grx-put "ISRC" in)
    (grx-put "CSRC" co))
  nil)

;;; ---- instructions

(defun grx-op (w0 w1 w2 w3 sca reg kind)
  "the instruction of template W0..W3 on the three sources, its result in REG (GRX-PUT-PLACE's KIND)"
  (declare (type u32 w0 w1 w2 w3 sca reg kind))
  (grx-one-of (grx-type :input))
  (grx-one-of (grx-type :const))
  (grx-begin w0 w1 w2 w3)
  (grx-put-sources)
  (grx-put-place sca kind reg)
  (grx-end)
  nil)

(defun grx-move (node reg kind)
  "NODE's value to REG"
  (declare (type u32 node reg kind))
  (grx-operand 0 node 0)
  (setf (aref *grx-st* 1) 0 (aref *grx-st* 2) 0)
  (macrolet ((move () (multiple-value-bind (words sca) (grx-template (rsxfp-move :rsx-vp)) `(grx-op ,@words ,sca reg kind))))
    (move))
  nil)

(defun grx-select (x code p a b)
  "X is A where bool P holds, else B: P to CC0.x, B, then A under the condition CODE. X is on none of their registers: the
   allocator frees one after its last reader"
  (declare (type u32 x code p a b))
  (let ((c (grv-ra-node-of p)) (reg (aref *grv-ra-reg* x)))
    (declare (type u32 c reg))
    (when (/= c *grx-cc*)
      (grx-move p 0 2)
      (setq *grx-cc* c))
    (grx-move b reg 0)
    (grx-operand 0 a 0)
    (grx-begin-move)
    (grx-put-sources)
    (grx-put "CCT" 1)
    (grx-set "CCND" code)
    (grx-set "CSWY" 0) (grx-set "CSWZ" 0) (grx-set "CSWW" 0)
    (grx-put-place 0 0 reg)
    (grx-end))
  nil)

(defun grx-select-out (o p a b)
  "a γ's output O by the build's choice"
  (declare (type u32 o p a b))
  (macrolet ((choice () `(grx-select o ,(second (getf (rsxfp-select-tile) :op)) p a b))) (choice))
  nil)

(defmacro define-grvrsx-vp-plans (host kinds fusions &optional expand)
  "the vertex program's switches from grvrules.lisp's plans (the file cmake/grvrsx.lisp writes)"
  (declare (ignore host))
  `(progn
     (grv-populate-backend-tables *grvrsx-vp-expanded* :rsx-vp ,kinds
                                  ,(remove-if (lambda (n) (find n (grx-special-kinds kinds expand) :key #'first :test #'string=)) expand))
     (defun grvrsx-vp-emit-kind (x)
       "node X by its kind's form -> 1, or 0: no form"
       (declare (type u32 x))
       (let ((k (aref *grv-kind* x)))
         (declare (type u32 k))
         (cond ,@(loop for (name nil plan) in kinds
                       when plan
                         collect `((= k ,(grv-kind-number name)) ,(grx-emit-call plan 'x (lambda (n) `(grv-arg-of x ,n))) 1))
               ,@(loop for (name how at left op) in (grx-special-kinds kinds expand)
                       collect (let ((node `(grv-arg-of x ,at)))
                                 `((and (= k ,(grv-kind-number name))
                                        ,(if (eq how :one)
                                             `(and (grv-const-p ,node) (= (grx-word-value ,node) ,*rsxfp-one*))
                                             `(and (grv-ra-direct-p ,node) (= (grx-sign-node (grv-ra-node-of ,node)) 2))))
                                   ;; what is made absolute, the instruction makes so itself
                                   ,(grx-emit-call (list op 0) 'x (lambda (n) (declare (ignore n))
                                                                    (if (eq how :one) `(grv-arg-of x ,left)
                                                                        `(grv-arg-of (grv-ra-node-of ,node) 0))))
                                   1)))
               (t 0))))
     (define-grv-fuse-switches grvrsx-vp ,fusions grx-emit-call)))

;;; ---- the graph

(defun grx-mark-direct (on)
  "ON 1: mark what an instruction reads in place, and a fusion's inner node, whose operands live to the fusion; 0: no marks"
  (declare (type u32 on))
  (dotimes (x *grv-n*)
    (setf (aref *grv-ra-direct* x)
          (if (and (= on 1) (grv-live-p x))
              (let ((k (aref *grv-kind* x)))
                (declare (type u32 k))
                (if (or (= (aref *grv-p-absorbed* x) 1) (= k (grv-kind "input")) (/= (grx-sign-node x) 0)
                        (and (= k (grv-kind "cbank")) (= (grv-imm-of x) 0) (grv-const-p (grv-arg-of x 0))
                             (< (grv-imm-of (grv-arg-of x 0)) (* 4 +grx-consts+))))
                    1 0))
              0)))
  nil)

(defun grx-node (x)
  (declare (type u32 x))
  (let* ((k (aref *grv-kind* x)) (f (aref *grv-p-fuse* x)))
    (declare (type u32 k f))
    (cond ((= (aref *grv-ra-direct* x) 1) nil)
          ((or (= k (grv-kind "const")) (= k (grv-kind "state0")) (= k (grv-kind "join")) (= k (grv-kind "arg")) (= k (grv-kind "out"))) nil)
          ((= k (grv-kind "output"))
           (let ((o (grv-imm-of x)))
             (declare (type u32 o))
             (when (/= (logand *grx-outs* (ash 1 (logand (ash o -2) 31))) 0) (grx-move (grv-arg-of x 1) o 1))))
          ((= k (grv-kind "theta")) (grx-refuse 2 k))
          ((= k (grv-kind "gamma"))
           (if (= (grv-p-gamma-sel-p x 4) 0)
               (grx-refuse 2 k)
               (let* ((then (logand (grv-imm-of x) #xFFFF)) (else (logand (ash (grv-imm-of x) -16) #xFFFF)))
                 (declare (type u32 then else))
                 (grx-region then)
                 (grx-region else)
                 (dotimes (m (aref *grv-rg-nres* then))
                   (let ((o (grv-p-out x m)))
                     (declare (type u32 o))
                     (when (and (= (grv-p-own-out-p x o) 1) (grv-live-p o) (/= (aref *grv-type* o) +grv-state+))
                       (grx-select-out o (grv-arg-of x 0) (grv-result then m) (grv-result else m))))))))
          ((and (/= f 0) (= (aref *grv-p-absorbed* (grvrsx-vp-fuse-inner x f)) 1)) (grvrsx-vp-fuse-emit x f))
          ((= (grvrsx-vp-emit-kind x) 0) (grx-refuse 1 k))))
  nil)

(defun grx-region (r)
  (declare (type u32 r))
  (let ((x (aref *grv-rg-first* r)) (end (if (= r 0) *grv-n* (aref *grv-rg-end* r))))
    (declare (type u32 x end))
    (loop while (and (< x end) (= *grx-why* 0)) do
      (when (and (= (aref *grv-region* x) r) (grv-live-p x)) (grx-node x))
      (incf x)))
  nil)

(defun grvrsx-vp-compile (lit-base outs)
  (declare (type u32 lit-base outs))
  (setq *grx-n* 0 *grx-nlits* 0 *grx-lit-base* lit-base *grx-outs* outs *grx-why* 0 *grx-why-kind* 0 *grx-cc* +grv-none+)
  (grv-expand-graph *grvrsx-vp-expanded* +grvrsx-vp-expand-slot+)
  (when (/= *grv-full* 0) (grx-refuse 5 0) (return-from grvrsx-vp-compile 0))
  (grv-uniform)
  (grv-dead)
  (grv-p-fuse grvrsx-vp-fuse-match grvrsx-vp-fuse-inner)
  (grx-mark-direct 1)
  (let ((preds *grv-ra-npred*) (why 0))
    (declare (type u32 preds why))
    (setq *grv-ra-npred* 0)
    (setq why (grv-ra-alloc +grx-scratch+ +grx-regs+))
    (setq *grv-ra-npred* preds)
    (when (/= why 0) (grx-refuse 4 why)))
  (when (= *grx-why* 0) (grx-region 0))
  (grx-mark-direct 0)
  (when (/= *grx-why* 0) (return-from grvrsx-vp-compile 0))
  ;; a program of nothing is one instruction that does nothing
  (macrolet ((nothing () `(grx-begin ,@(isa.rsx::vp-encode-words (isa.rsx::vp-assemble :vmask "" :src0 0 :src1 0 :src2 0)))))
    (when (= *grx-n* 0) (nothing) (grx-end)))
  (let ((at (* 4 (- *grx-n* 1))))
    (declare (type u32 at))
    (dotimes (i 4) (setf (aref *grx-w* i) (aref *grx-code* (+ at i))))
    (grx-put "END" 1)
    (dotimes (i 4) (setf (aref *grx-code* (+ at i)) (aref *grx-w* i))))
  *grx-n*)
