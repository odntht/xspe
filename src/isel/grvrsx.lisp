;;;; grvrsx.lisp - the RSX back end of grv: a graph of grv.lisp lowered to a vertex or a fragment program, by the build's proved plans.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A value is one component of a temporary (R0.x is 0, R0.y 1), given by core's allocator (grvalloc.lisp); a bool is
;;;; 1.0 or 0 there, as rsxfp.lisp's tiles have it. An instruction is one tile: its result goes to one component, so a
;;;; word uses one of its four lanes, and a vertex program's one of its two slots (a packer is to come).
;;;;
;;;; An operand is read in place (*GRV-RA-DIRECT*) where the word can: an input, a word of its constant bank, a literal, a
;;;; value negated or made absolute. A word names one input, and a vertex program's one constant register: a second one of
;;;; either is moved to a register of our own first.
;;;;
;;;; The two programs are one back end, *GRX-PROG* says which is made; GRX-BY has what differs:
;;;;
;;;;                 the vertex program                             the fragment program
;;;;   literals      constant registers behind the guest's,         the four words after the instruction, its own
;;;;                 *GRX-LITS*, from register LIT-BASE
;;;;   results       output registers                               temporaries: R0, R2, R3, R4, the depth R1.z
;;;;   constants     constant registers: bank 0                     bank 1: words behind the instruction as well, which the caller
;;;;                                                                fills in at each draw: *GRX-PATCH-AT*, -FROM*
;;;;   a kill        none                                           KIL under the condition
;;;;   a sample      none                                           the instruction whose DEFINSN gives FP-SAMPLE the node's level
;;;;                                                                and flags; the unit's state says the rest of the texture
;;;;
;;;; Not written here: which instruction serves a node (grvrules.lisp's plans on rsxfp.lisp's tiles, from the DEFINSNs), the
;;;; registers (core's grvalloc.lisp), a word's fields (core's ISA-WORD-PUT, from the encoding), where a result goes and how
;;;; many registers there are (src/isa/rsx/vp.lisp, fp.lisp). What the descriptions would have to state for more of this to
;;;; go (issue #3988):
;;;;   - a vertex program's word names one input and one constant register for its three sources: that an operand reads the
;;;;     field ISRC or CSRC is said in VP-OPERAND's code alone; as a fact of the operand it is a rule for any host's words;
;;;;     the same for the fragment program's ATTR;
;;;;   - the bits inside a source (type, temporary, component, sign) are in no DEFISA field, so VP-SRC-BITS and FP-SRC-BITS
;;;;     write them;
;;;;   - a bool is 1.0 or 0, and the choice is a write to a condition register and one under it: a tile of three words;
;;;;   - literals: neither description knows constants of the program's own;
;;;;   - the last instruction has the END bit.
;;;;
;;;;   (grvrsx-vp-compile lit-base outs)  the graph made (roots given), RSXGRV-VP-GRAPH's numbers: input 4i + c, output
;;;;       4k + c, constant bank 0; OUTS bit k: o[k] is written -> the instructions in *GRX-CODE* (four words each, D0
;;;;       first), or 0 (*GRX-WHY*: 1 a kind of no form, *GRX-WHY-KIND*; 2 a branch or a loop; 3 the program's 544
;;;;       slots; 4 registers; 5 the graph is too big; 6 the constant registers)
;;;;   (grvrsx-fp-compile outs)  the same for RSXGRV-FP-GRAPH's numbers: input 4i + c, colour k's output 4k + c, the depth
;;;;       16 (OUTS bit 4) -> the slots in *GRX-CODE*, a literal's among them, W0 first; GRVRSX-FP-MEMORY-WORD gives word I as
;;;;       the chip reads it from memory, *GRX-REGISTERS* how many temporaries it has. Inputs 1 and 2 (COL0, COL1) are what
;;;;       the chip gives, held to 0..1.

(in-package :isel)

(defconstant +grx-max-insns+ (floor (isa.rsx::rsx-program-words) 4))
(defconstant +grx-consts+ (floor (isa.rsx::rsx-constant-words) 4))
(defconstant +grx-bank+ 2048 "a constant bank's")
(defconstant +grx-scratch+ 2 "a word's second and third constant or input are moved to two components of a register")

(defconstant +grvrsx-vp-expand-slot+ (grv-reserve-expand-slot :rsx-vp))
(defconstant +grvrsx-fp-expand-slot+ (grv-reserve-expand-slot :rsx-fp))
(declaim (type (simple-array (unsigned-byte 8) (256)) *grvrsx-vp-expanded* *grvrsx-fp-expanded*)
         (type (simple-array u32 (2176)) *grx-code*) (type (simple-array u32 (1872)) *grx-lits*)
         (type (simple-array u32 (4)) *grx-w*) (type (simple-array u32 (3)) *grx-st* *grx-si* *grx-sc* *grx-sn* *grx-sa*)
         (type (simple-array u32 (4)) *grx-own* *grx-own-from*) (type (simple-array u32 (2176)) *grx-patch-at* *grx-patch-from*)
         (type u32 *grx-prog* *grx-nown* *grx-npatches* *grx-last* *grx-move-reg* *grx-registers* *grx-tex-reg* *grx-lanes*)
         (type u32 *grx-n* *grx-nlits* *grx-lit-base* *grx-outs* *grx-why* *grx-why-kind* *grx-cc*))
(defvar *grvrsx-vp-expanded* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "the kinds the vertex program has expanded (grvexp.lisp)")
(defvar *grvrsx-fp-expanded* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "the fragment program's")
(defparameter *grx-prog* 0 "0 the vertex program is made, 1 the fragment program")
(defvar *grx-own* (make-array 4 :element-type 'u32 :initial-element 0) "the literals of the fragment program's instruction being made")
(defvar *grx-own-from* (make-array 4 :element-type 'u32 :initial-element 0) "the word of bank 1 that each is, or +GRV-NONE+")
(defparameter *grx-nown* 0)
(defvar *grx-patch-at* (make-array 2176 :element-type 'u32 :initial-element 0) "words of *GRX-CODE* that are words of bank 1")
(defvar *grx-patch-from* (make-array 2176 :element-type 'u32 :initial-element 0) "which")
(defparameter *grx-npatches* 0)
(defparameter *grx-last* 0 "the place of the last instruction, which is not that of its literals")
(defparameter *grx-registers* 0 "the program's temporaries: one more than the number of the highest that it writes, what a draw tells the chip")
(defparameter *grx-move-reg* 0 "the register a word's second and third input or constant go to")
(defparameter *grx-tex-reg* 0 "the register where a sample's coordinates and texel are, in a program that has one")
(defparameter *grx-lanes* 0 "what source 0's bits get when its four lanes read four components and not one")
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
  (defparameter *grx-progs* '(:rsx-vp :rsx-fp) "as *GRX-PROG* numbers them")
  (defun grx-src-bits (prog type i swz neg)
    (if (eq prog :rsx-vp) (isa.rsx::vp-src-bits type i :swz swz :neg neg) (isa.rsx::fp-src-bits type i :swz swz :neg neg)))
  (defun grx-src-base (prog type) (grx-src-bits prog type 0 "x" nil))
  (defun grx-src-steps (prog)
    "what a source's bits grow by for a register, a component and the negation"
    (let ((x (grx-src-base prog :temp)))
      (list (- (grx-src-bits prog :temp 1 "x" nil) x) (- (grx-src-bits prog :temp 0 "y" nil) x) (- (grx-src-bits prog :temp 0 "x" t) x))))
  ;; a source's bits are that sum
  (dolist (prog *grx-progs*)
    (destructuring-bind (reg comp sign) (grx-src-steps prog)
      (dolist (type '(:temp :input :const))
        (dolist (i '(0 1 47))
          (dotimes (c 4)
            (dolist (neg '(nil t))
              (unless (= (grx-src-bits prog type i (string (char "xyzw" c)) neg)
                         (+ (grx-src-base prog type) (* i reg) (* c comp) (if neg sign 0)))
                (error "grvrsx: a source's bits are no sum of its parts"))))))))

  (defun grx-lane-steps (prog)
    "what a source's bits grow by for a component in each of its lanes"
    (loop for swz in '("yxxx" "xyxx" "xxyx" "xxxy") collect (- (grx-src-bits prog :temp 0 swz nil) (grx-src-base prog :temp))))
  (dolist (prog *grx-progs*)
    (unless (= (reduce #'+ (grx-lane-steps prog)) (second (grx-src-steps prog))) (error "grvrsx: a component is no sum of its lanes")))

  (defun grx-samples ()
    "((instruction level flags source) ...): the fragment program's instructions that write a sample at source 0's four lanes,
     with the level's kind, the flags, and whether source 1 is the level; from their DEFINSNs"
    (loop for insn in (isa-insn-list 'isa.rsx::rsx-fp)
          for x = (car (last (insn-body insn)))
          for call = (and (consp x) (consp (second x)) (rsxgrv-head-p x "FP-WRITE") (rsxgrv-head-p (second x) "FP-SAMPLE") (second x))
          when (and call (rsxgrv-head-p (fourth call) "FP-SRC"))
            append (destructuring-bind (kind level dx dy flags) (nthcdr 4 call)
                     (let ((level-p (and (consp level) (equal (third level) 0) (rsxgrv-head-p (second level) "FP-SRC"))))
                       ;; (one with two gradients has its two other sources whole: not written yet)
                       (when (and (or level-p (eql level 0)) (eql dx 0) (eql dy 0))
                         (list (list (symbol-name (insn-name insn)) (eval kind) (eval flags) level-p)))))))

  (defun grx-operand-lane (prog abs neg)
    (eval `(lambda (x) ,(rsxfp-lane (rsxfp-of prog :operand) (cons 'abs abs) (cons 'neg neg)))))
  (defparameter *grx-sign* (funcall (grx-operand-lane :rsx-vp 0 1) 0) "the bit a negation turns over")
  (defparameter *grx-mag* (funcall (grx-operand-lane :rsx-vp 1 0) #xFFFFFFFF) "the bits an absolute value keeps")
  (dolist (prog *grx-progs*)
    (dolist (v (append '(0 #xFFFFFFFF #x7FC00001 #xFF800001) (loop for b below 32 collect (ash 1 b))))
      (unless (and (= (funcall (grx-operand-lane prog 0 1) v) (logxor v *grx-sign*))
                   (= (funcall (grx-operand-lane prog 1 0) v) (logand v *grx-mag*))
                   (= (funcall (grx-operand-lane prog 1 1) v) (logior v *grx-sign*)))
        (error "grvrsx: ~S's negation and absolute value are not the sign bit's xor and and at ~X" prog v))))

  (defun grx-reads-p (x k)
    "does body X read source K?"
    (cond ((atom x) nil)
          ((and (eql (second x) k) (some (lambda (h) (rsxgrv-head-p x h)) '("FP-SRC" "FP-SRCX" "VP-SRC" "VP-SRCX"))) t)
          (t (some (lambda (y) (grx-reads-p y k)) x))))
  (defun grx-unread (insn bits)
    "an assembler's sources of INSN: 0 for one it reads, BITS for another"
    (loop for key in '(:src0 :src1 :src2) for k from 0 append (list key (if (grx-reads-p (insn-body insn) k) 0 bits))))

  (defun grx-template (prog name)
    "-> the four words of PROG's instruction NAME with no result, 0 for each source that it reads, and whether it is of the
     scalar slot"
    (let ((sym (intern name :isa.rsx)))
      (if (eq prog :rsx-fp)
          (let ((w (apply #'isa.rsx::fp-assemble sym :mask "" (grx-unread (find-insn 'isa.rsx::rsx-fp sym) isa.rsx::*fp-unread-source*))))
            (values (loop for at in '(96 64 32 0) collect (ldb (byte 32 at) w)) 0))
          (let ((vec (find sym (isa-insn-list 'isa.rsx::rsx-vpv) :key #'insn-name)))
            (values (isa.rsx::vp-encode-words
                     (apply #'isa.rsx::vp-assemble (if vec :vec :sca) sym :vmask "" :smask ""
                            (grx-unread (find sym (rsxfp-insns prog) :key #'insn-name) isa.rsx::*vp-unread-source*)))
                    (if vec 0 1))))))

  (defun grx-source-form (j spec bind args)
    (cond ((null spec) `(setf (aref *grx-st* ,j) 0))
          ((integerp spec) `(grx-operand ,j ,(funcall bind (nth spec args)) 0))
          ((eq (first spec) :neg) `(grx-operand ,j ,(funcall bind (nth (second spec) args)) 1))
          (t `(grx-literal ,j ,(second spec)))))

  (defun grx-emit-call-of (prog plan x bind)
    "PLAN's instructions in PROG with node X's value as their result, BIND the form of an operand's node"
    (destructuring-bind (op &rest args) plan
      (unless (every #'integerp args) (error "grvrsx: a plan of more than one form (~S)" plan))
      (if (eq (first op) :select)
          `(grx-select ,x ,(second op) ,@(mapcar bind args))
          (let ((one (= 1 (length (rsxfp-forms (find (intern (first op) :isa.rsx) (rsxfp-insns prog) :key #'insn-name))))))
            (unless (or one (< (second op) +grx-scratch+))
              (error "grvrsx: ~A gives its value in component ~D alone, and ours are ~D" (first op) (second op) +grx-scratch+))
            (multiple-value-bind (words sca) (grx-template prog (first op))
              `(progn ,@(loop for spec in (third op) for j from 0 collect (grx-source-form j spec bind args))
                      ;; a value that one component alone gives goes to ours, and from there to its place
                      ,@(if one
                            `((grx-op ,@words ,sca (aref *grv-ra-reg* ,x) 0))
                            `((grx-op ,@words ,sca (+ (* 4 *grx-move-reg*) ,(second op)) 0)
                              (grx-copy (+ (* 4 *grx-move-reg*) ,(second op)) (aref *grv-ra-reg* ,x))))))))))

  (defun grx-emit-call (plan x bind) (grx-emit-call-of :rsx-vp plan x bind))
  (defun grx-fp-emit-call (plan x bind) (grx-emit-call-of :rsx-fp plan x bind))

  (defun grx-special-kinds (prog kinds expand)
    "((kind how operand op) ...): the kinds without a plan (of KINDS, or in EXPAND) that a tile has when one OPERAND is 1.0
     (HOW :one) or an absolute value (:abs): the kind's own meaning with that put in, as RSXFP-TILE writes a body, is the
     tile's on the one operand left"
    (loop for name in (remove-duplicates (append (loop for (n nil plan) in kinds unless plan collect n) expand) :test #'string=)
          append (let* ((params (grv-kind-prop name :params)) (body (grv-kind-prop name :body)) (n (length params)))
                   (loop for (how at left) in (cond ((= n 1) '((:abs 0 0))) ((= n 2) '((:one 0 1) (:one 1 0))) (t nil))
                         for with = (if (eq how :one) *rsxfp-one* (rsxfp-lane (rsxfp-of prog :operand) '(abs . 1)))
                         for m = (canon (let-inline (explicit-conditions (subst with (nth at params) (if (= at left) body (subst 'x (nth left params) body))))))
                         for tl = (find-if (lambda (tl) (and (eq (getf tl :rkind) :u32) (= (length (getf tl :params)) 1)
                                                             (equal (subst 'x (first (getf tl :params)) (getf tl :body)) m)))
                                           (rsxfp-tiles prog))
                         when (and tl (member name (append expand (mapcar #'first kinds)) :test #'string=))
                           return (list (list name how at left (getf tl :op))))))))

(defmacro grx-by (vertex fragment) "what the program being made has of the two" `(if (= *grx-prog* 0) ,vertex ,fragment))
;; a field by its name in the vertex program and in the fragment program, nil where one has none.
;; (The vertex program's two slots are one word, whose fields each instruction has: VNOP's)
(defmacro grx-put (name v &optional (fragment name))
  `(grx-by ,(and name `(isa-word-put *grx-w* isa.rsx::rsx-vpv isa.rsx::vnop ,name ,v))
           ,(and fragment `(isa-word-put *grx-w* isa.rsx::rsx-fp isa.rsx::nop ,fragment ,v))))
(defmacro grx-set (name v &optional (fragment name))
  `(grx-by ,(and name `(isa-word-set *grx-w* isa.rsx::rsx-vpv isa.rsx::vnop ,name ,v))
           ,(and fragment `(isa-word-set *grx-w* isa.rsx::rsx-fp isa.rsx::nop ,fragment ,v))))

(defmacro grx-type (type) (ecase type (:temp 1) (:input 2) (:const 3)))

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
             (setq *grx-last* *grx-n* *grx-n* (+ *grx-n* 1))))
  nil)

(defun grx-finish ()
  "the word made is the next instruction, a fragment program's literals behind it"
  (grx-end)
  (when (> *grx-nown* 0)
    (if (>= *grx-n* +grx-max-insns+)
        (grx-refuse 3 0)
        (progn (dotimes (i 4)
                 (setf (aref *grx-code* (+ (* 4 *grx-n*) i)) (if (< i *grx-nown*) (aref *grx-own* i) 0))
                 (when (and (< i *grx-nown*) (/= (aref *grx-own-from* i) +grv-none+))
                   (setf (aref *grx-patch-at* *grx-npatches*) (+ (* 4 *grx-n*) i) (aref *grx-patch-from* *grx-npatches*) (aref *grx-own-from* i))
                   (setq *grx-npatches* (+ *grx-npatches* 1))))
               (setq *grx-n* (+ *grx-n* 1))))
    (setq *grx-nown* 0))
  nil)

(defun grx-src (type reg comp neg)
  (declare (type u32 type reg comp neg))
  (macrolet ((sum (prog)
               (destructuring-bind (r c n) (grx-src-steps prog)
                 `(+ (case type (1 ,(grx-src-base prog :temp)) (2 ,(grx-src-base prog :input)) (otherwise ,(grx-src-base prog :const)))
                     (* reg ,r) (* comp ,c) (* neg ,n)))))
    (the u32 (wrap 32 (grx-by (sum :rsx-vp) (sum :rsx-fp))))))

(defmacro grx-begin-move ()
  `(grx-by (grx-begin ,@(grx-template :rsx-vp (rsxfp-move :rsx-vp))) (grx-begin ,@(grx-template :rsx-fp (rsxfp-move :rsx-fp)))))

(defun grx-colour-place (k)
  "the component of a temporary that is the fragment program's output K"
  (declare (type u32 k))
  (macrolet ((places () (destructuring-bind (&key colours depth &allow-other-keys) isa.rsx::*fp-results*
                          `(case (ash k -2) ,@(loop for r in colours for i from 0 collect `(,i (+ ,(* 4 r) (logand k 3))))
                             (otherwise ,(+ (* 4 (first depth)) (second depth)))))))
    (the u32 (places))))

(defun grx-put-place (sca kind reg)
  "where the result goes: KIND 0 temporary REG's component, 1 output's, 2 CC0"
  (declare (type u32 sca kind reg))
  (let ((r (grx-by (if (= kind 0) (+ (ash reg -2) 1) 0)
                   (case kind (0 (+ (ash reg -2) 1)) (1 (+ (ash (grx-colour-place reg) -2) 1)) (otherwise 0)))))
    (declare (type u32 r))
    (when (> r *grx-registers*) (setq *grx-registers* r)))
  (macrolet ((slot (isa)
               (destructuring-bind (&key temp out mask) (rest (assoc isa isa.rsx::*vp-results*))
                 `(progn (case kind
                           (0 (grx-set ,temp (ash reg -2) nil))
                           (1 (grx-set isa.rsx::dst (ash reg -2) nil) ,@(mapcar (lambda (f) `(grx-put ,f 1 nil)) out))
                           (otherwise nil))
                         (case (logand reg 3) ,@(loop for f in mask for c from 0 collect `(,(if (= c 3) 'otherwise c) (grx-put ,f 1 nil))))))))
    (grx-by (if (= sca 1) (slot isa.rsx::rsx-vps) (slot isa.rsx::rsx-vpv))
            (macrolet ((result ()
                         (destructuring-bind (&key temp mask none cc &allow-other-keys) isa.rsx::*fp-results*
                           `(let ((r (if (= kind 1) (grx-colour-place reg) reg)))
                              (declare (type u32 r))
                              (if (= kind 2)
                                  (progn (grx-put nil 1 ,none) (grx-put nil 1 ,cc))
                                  (grx-put nil (ash r -2) ,temp))
                              (case (logand r 3) ,@(loop for f in mask for c from 0 collect `(,(if (= c 3) 'otherwise c) (grx-put nil 1 ,f))))))))
              (result))))
  nil)

;;; ---- operands

(defun grx-own-word (j bits from)
  "source J is a word behind the fragment program's instruction: BITS, or word FROM of bank 1"
  (declare (type u32 j bits from))
  (let ((i 0))
    (declare (type u32 i))
    ;; (three sources, so never more than three words)
    (loop while (and (< i *grx-nown*) (not (and (= (aref *grx-own* i) bits) (= (aref *grx-own-from* i) from)))) do (incf i))
    (when (= i *grx-nown*)
      (setf (aref *grx-own* (logand i 3)) bits (aref *grx-own-from* (logand i 3)) from)
      (setq *grx-nown* (+ i 1)))
    (setf (aref *grx-st* j) (grx-type :const) (aref *grx-si* j) 0 (aref *grx-sc* j) (logand i 3)))
  nil)

(defun grx-literal (j bits)
  "source J is the word BITS, a constant register's component, or one of the instruction's own"
  (declare (type u32 j bits))
  (let ((i 0))
    (declare (type u32 i))
    (when (= *grx-prog* 1)
      (grx-own-word j bits +grv-none+)
      (setf (aref *grx-sn* j) 0 (aref *grx-sa* j) 0)
      (return-from grx-literal nil))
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
               (declare (type u32 w))
               (grx-by (setf (aref *grx-st* j) (grx-type :const) (aref *grx-si* j) (ash w -2) (aref *grx-sc* j) (logand w 3))
                       (grx-own-word j 0 w))))
            (t (let ((r (aref *grv-ra-reg* x)))
                 (declare (type u32 r))
                 (setf (aref *grx-st* j) (grx-type :temp) (aref *grx-si* j) (ash r -2) (aref *grx-sc* j) (logand r 3))))))
    (setf (aref *grx-sn* j) n (aref *grx-sa* j) a))
  nil)

(defun grx-one-of (type)
  "sources of TYPE name one register: another one's component is moved to a register of our own"
  (declare (type u32 type))
  (let ((reg +grv-none+))
    (declare (type u32 reg))
    (dotimes (j 3)
      (when (= (aref *grx-st* j) type)
        (cond ((= reg +grv-none+) (setq reg (aref *grx-si* j)))
              ((/= reg (aref *grx-si* j))
               (grx-begin-move)
               (grx-put "SRC0" (grx-src type 0 (aref *grx-sc* j) 0) "S0")
               (if (= type (grx-type :input)) (grx-put "ISRC" (aref *grx-si* j) "ATTR") (grx-put "CSRC" (aref *grx-si* j) nil))
               (grx-put-place 0 0 (+ (* 4 *grx-move-reg*) (- j 1)))
               (grx-end)
               (setf (aref *grx-st* j) (grx-type :temp) (aref *grx-si* j) *grx-move-reg* (aref *grx-sc* j) (- j 1)))))))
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
          (when (= j 0) (setq bits (wrap 32 (+ bits *grx-lanes*)) *grx-lanes* 0))
          (case j (0 (grx-put "SRC0" bits "S0")) (1 (grx-put "SRC1" bits "S1")) (otherwise (grx-put "SRC2" bits "S2")))
          (when (= (aref *grx-sa* j) 1) (case j (0 (grx-put "ABS0" 1)) (1 (grx-put "ABS1" 1)) (otherwise (grx-put "ABS2" 1))))))))
  ;; (once each: GRX-PUT adds bits to a field of 0)
  (let ((in 0) (co 0))
    (declare (type u32 in co))
    (dotimes (j 3)
      (when (= (aref *grx-st* j) (grx-type :input))
        (setq in (aref *grx-si* j))
        (grx-set nil isa.rsx::+fp-areg-input+ "AREG"))
      (when (= (aref *grx-st* j) (grx-type :const)) (setq co (aref *grx-si* j))))
    (grx-put "ISRC" in "ATTR")
    (grx-put "CSRC" co nil))
  nil)

;;; ---- instructions

(defun grx-op (w0 w1 w2 w3 sca reg kind)
  "the instruction of template W0..W3 on the three sources, its result in REG (GRX-PUT-PLACE's KIND)"
  (declare (type u32 w0 w1 w2 w3 sca reg kind))
  (grx-one-of (grx-type :input))
  (grx-by (grx-one-of (grx-type :const)) nil)
  (grx-begin w0 w1 w2 w3)
  (grx-put-sources)
  (grx-put-place sca kind reg)
  (grx-finish)
  nil)

(defun grx-move-source (reg kind)
  "source 0 to REG"
  (declare (type u32 reg kind))
  (setf (aref *grx-st* 1) 0 (aref *grx-st* 2) 0)
  (macrolet ((move (prog) (multiple-value-bind (words sca) (grx-template prog (rsxfp-move prog)) `(grx-op ,@words ,sca reg kind))))
    (grx-by (move :rsx-vp) (move :rsx-fp)))
  nil)

(defun grx-move (node reg kind)
  "NODE's value to REG"
  (declare (type u32 node reg kind))
  (grx-operand 0 node 0)
  (grx-move-source reg kind)
  nil)

(defun grx-copy (from to)
  "the temporary component FROM to another"
  (declare (type u32 from to))
  (setf (aref *grx-st* 0) (grx-type :temp) (aref *grx-si* 0) (ash from -2) (aref *grx-sc* 0) (logand from 3) (aref *grx-sn* 0) 0 (aref *grx-sa* 0) 0)
  (grx-move-source to 0)
  nil)

(defun grx-under (code)
  "the word made is done where CC0.x compares as CODE (1 less, 2 equal, 4 greater than 0)"
  (declare (type u32 code))
  (grx-put "CCT" 1 nil)
  (grx-set "CCND" code nil)
  (grx-set nil (ldb (byte 1 0) code) "ELT") (grx-set nil (ldb (byte 1 1) code) "EEQ") (grx-set nil (ldb (byte 1 2) code) "EGT")
  (grx-set "CSWY" 0) (grx-set "CSWZ" 0) (grx-set "CSWW" 0)
  nil)

(defun grx-test (p)
  "bool P is in CC0.x"
  (declare (type u32 p))
  (let ((c (grv-ra-node-of p)))
    (declare (type u32 c))
    (when (/= c *grx-cc*)
      (grx-move p 0 2)
      (setq *grx-cc* c)))
  nil)

(defun grx-select (x code p a b)
  "X is A where bool P holds, else B: P to CC0.x, B, then A under the condition CODE. X is on none of their registers: the
   allocator frees one after its last reader"
  (declare (type u32 x code p a b))
  (let ((reg (aref *grv-ra-reg* x)))
    (declare (type u32 reg))
    (grx-test p)
    (grx-move b reg 0)
    (grx-operand 0 a 0)
    (setf (aref *grx-st* 1) 0 (aref *grx-st* 2) 0)
    (grx-begin-move)
    (grx-put-sources)
    (grx-under code)
    (grx-put-place 0 0 reg)
    (grx-finish))
  nil)

(defmacro grx-true-code () "the condition that a bool's 1.0 meets and its 0 does not" (second (getf (rsxfp-select-tile) :op)))

(defun grx-kill (p)
  "the fragment is discarded where bool P holds"
  (declare (type u32 p))
  (grx-test p)
  (macrolet ((kil () `(grx-begin ,@(grx-template :rsx-fp "KIL")))) (kil))
  (grx-under (grx-true-code))
  (grx-finish)
  nil)

(defun grx-coordinates (x need)
  "sample X's coordinates of mask NEED are source 0: where they are, when that is one register, else in *GRX-TEX-REG*"
  (declare (type u32 x need))
  (let ((one 1) (type 0) (reg 0) (c0 0) (lanes 0))
    (declare (type u32 one type reg c0 lanes))
    (dotimes (k 4)
      (when (logbitp k need)
        (grx-operand 0 (grv-arg-of x k) 0)
        (let ((c (aref *grx-sc* 0)))
          (declare (type u32 c))
          (when (= k 0) (setq type (aref *grx-st* 0) reg (aref *grx-si* 0) c0 c))
          (when (or (/= (aref *grx-st* 0) type) (/= (aref *grx-si* 0) reg) (= type (grx-type :const)) (/= (logior (aref *grx-sn* 0) (aref *grx-sa* 0)) 0))
            (setq one 0))
          ;; (a lane that is not read has lane 0's component)
          (macrolet ((step (k) `(case ,k ,@(loop for s in (grx-lane-steps :rsx-fp) for i from 0 collect `(,(if (= i 3) 'otherwise i) ,s)))))
            (setq lanes (wrap 32 (+ lanes (* (wrap 32 (- c c0)) (the u32 (step k))))))))))
    (setq *grx-nown* 0)
    (when (= one 0)
      (dotimes (k 4) (when (logbitp k need) (grx-move (grv-arg-of x k) (+ (* 4 *grx-tex-reg*) k) 0)))
      (setq type (grx-type :temp) reg *grx-tex-reg* c0 0 lanes 0)
      (macrolet ((all () `(progn ,@(loop for s in (grx-lane-steps :rsx-fp) for k from 0
                                         collect `(when (logbitp ,k need) (setq lanes (wrap 32 (+ lanes ,(* k s)))))))))
        (all)))
    (setf (aref *grx-st* 0) type (aref *grx-si* 0) reg (aref *grx-sc* 0) c0 (aref *grx-sn* 0) 0 (aref *grx-sa* 0) 0)
    (setq *grx-lanes* lanes))
  nil)

(defun grx-sample (x)
  "sample X: its texel in *GRX-TEX-REG*, each component that is read from there to its place. The unit's state says how many
   dimensions the texture has, whether its texel is compared and whether its coordinates are texels. Refused is what the chip
   has no instruction for: a layer, and what is no plain sample (a fetch, a gather, a size, a level's number)"
  (declare (type u32 x))
  (let* ((imm (grv-imm-of x)) (level (logand (ash imm -12) 15)) (flags (ash imm -16)) (how (logand flags +shade-sample-project+))
         (need (grv-sample-reads imm)) (found 0))
    (declare (type u32 imm level flags how need found))
    (when (or (/= (logand flags (lognot (logior +shade-sample-project+ +shade-sample-shadow+ +shade-sample-texels+))) 0)
              (> (logand imm 255) 15))
      (return-from grx-sample (grx-refuse 1 (aref *grv-kind* x))))
    (macrolet ((each ()
                 `(cond ,@(loop for (name kind fl level-p) in (grx-samples)
                                collect `((and (= level ,kind) (= how ,fl))
                                          (setq found 1)
                                          (grx-coordinates x need)
                                          ,(if level-p `(grx-operand 1 (grv-arg-of x 4) 0) `(setf (aref *grx-st* 1) 0))
                                          (setf (aref *grx-st* 2) 0)
                                          (grx-one-of (grx-type :input))
                                          (grx-begin ,@(grx-template :rsx-fp name))
                                          (grx-put-sources)))
                        (t nil))))
      (each))
    (when (= found 0) (return-from grx-sample (grx-refuse 1 (aref *grv-kind* x))))
    (grx-put nil (logand imm 15) "TEX")
    (dotimes (c 4) (when (/= (grv-p-read-out x c) +grv-none+) (grx-put-place 0 0 (+ (* 4 *grx-tex-reg*) c))))
    (grx-finish)
    (dotimes (c 4)
      (let ((o (grv-p-read-out x c)))
        (declare (type u32 o))
        (when (/= o +grv-none+) (grx-copy (+ (* 4 *grx-tex-reg*) c) (aref *grv-ra-reg* o))))))
  nil)

(defun grx-select-out (o p a b)
  "a γ's output O by the build's choice"
  (declare (type u32 o p a b))
  (grx-select o (grx-true-code) p a b)
  nil)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grx-plans-form (prog prefix emit-call kinds fusions expand)
    "PROG's switches from grvrules.lisp's plans, their functions' names from PREFIX"
    (let* ((special (grx-special-kinds prog kinds expand))
           (extra (loop for (name how at left op) in special
                        collect (let ((node `(grv-arg-of x ,at)))
                                  `((and (= (aref *grv-kind* x) ,(grv-kind-number name))
                                         ,(if (eq how :one)
                                              `(and (grv-const-p ,node) (= (grx-word-value ,node) ,*rsxfp-one*))
                                              `(and (grv-ra-direct-p ,node) (= (grx-sign-node (grv-ra-node-of ,node)) 2))))
                                    ;; what is made absolute, the instruction makes so itself
                                    ,(grx-emit-call-of prog (list op 0) 'x (lambda (n) (declare (ignore n))
                                                                             (if (eq how :one) `(grv-arg-of x ,left)
                                                                                 `(grv-arg-of (grv-ra-node-of ,node) 0))))
                                    1)))))
      `(define-grv-plans ,prefix ,prog ,kinds ,fusions
         ,(remove-if (lambda (n) (find n special :key #'first :test #'string=)) expand)
         :emit-fn ,emit-call :extra-clauses ,extra))))

(defmacro define-grvrsx-vp-plans (host kinds fusions &optional expand)
  "the vertex program's switches from grvrules.lisp's plans (the file cmake/grvrsx.lisp writes)"
  (declare (ignore host))
  (grx-plans-form :rsx-vp 'grvrsx-vp 'grx-emit-call kinds fusions expand))
(defmacro define-grvrsx-fp-plans (host kinds fusions &optional expand)
  "the fragment program's"
  (declare (ignore host))
  (grx-plans-form :rsx-fp 'grvrsx-fp 'grx-fp-emit-call kinds fusions expand))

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
                        (and (= k (grv-kind "cbank")) (= (grv-imm-of x) *grx-prog*) (grv-const-p (grv-arg-of x 0))
                             (< (grv-imm-of (grv-arg-of x 0)) (grx-by (* 4 +grx-consts+) +grx-bank+))))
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
          ((= k (grv-kind "kill")) (grx-by (grx-refuse 1 k) (grx-kill (grv-arg-of x 1))))
          ((= k (grv-kind "sample")) (grx-by (grx-refuse 1 k) (grx-sample x)))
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
          ((and (/= f 0) (= (aref *grv-p-absorbed* (grx-by (grvrsx-vp-fuse-inner x f) (grvrsx-fp-fuse-inner x f))) 1))
           (grx-by (grvrsx-vp-fuse-emit x f) (grvrsx-fp-fuse-emit x f)))
          ((= (grx-by (grvrsx-vp-emit-kind x) (grvrsx-fp-emit-kind x)) 0) (grx-refuse 1 k))))
  nil)

(defun grx-region (r)
  (declare (type u32 r))
  (let ((x (aref *grv-rg-first* r)) (end (if (= r 0) *grv-n* (aref *grv-rg-end* r))))
    (declare (type u32 x end))
    (loop while (and (< x end) (= *grx-why* 0)) do
      (when (and (= (aref *grv-region* x) r) (grv-live-p x)) (grx-node x))
      (incf x)))
  nil)

(defun grx-compile (first-reg regs)
  "the graph as the program *GRX-PROG*, its values in the components from FIRST-REG to REGS -> its slots, or 0"
  (declare (type u32 first-reg regs))
  (setq *grx-n* 0 *grx-nlits* 0 *grx-nown* 0 *grx-npatches* 0 *grx-registers* 0 *grx-last* 0 *grx-why* 0 *grx-why-kind* 0 *grx-cc* +grv-none+ *grx-lanes* 0)
  (grx-by (grv-expand-graph *grvrsx-vp-expanded* +grvrsx-vp-expand-slot+) (grv-expand-graph *grvrsx-fp-expanded* +grvrsx-fp-expand-slot+))
  (when (/= *grv-full* 0) (grx-refuse 5 0) (return-from grx-compile 0))
  (grv-uniform)
  (grv-dead)
  (grx-by (grv-p-fuse grvrsx-vp-fuse-match grvrsx-vp-fuse-inner) (grv-p-fuse grvrsx-fp-fuse-match grvrsx-fp-fuse-inner))
  (grx-mark-direct 1)
  (let ((preds *grv-ra-npred*) (why 0))
    (declare (type u32 preds why))
    (setq *grv-ra-npred* 0)
    (setq why (grv-ra-alloc first-reg regs))
    (setq *grv-ra-npred* preds)
    (when (/= why 0) (grx-refuse 4 why)))
  (when (= *grx-why* 0) (grx-region 0))
  (grx-mark-direct 0)
  (when (/= *grx-why* 0) (return-from grx-compile 0))
  ;; a program of nothing is one instruction that does nothing
  (macrolet ((nothing (prog) `(grx-begin ,@(if (eq prog :rsx-fp) (grx-template prog "NOP")
                                               (grx-template prog "VNOP")))))
    (when (= *grx-n* 0) (grx-by (nothing :rsx-vp) (nothing :rsx-fp)) (grx-end)))
  (let ((at (* 4 *grx-last*)))
    (declare (type u32 at))
    (dotimes (i 4) (setf (aref *grx-w* i) (aref *grx-code* (+ at i))))
    (grx-put "END" 1)
    (dotimes (i 4) (setf (aref *grx-code* (+ at i)) (aref *grx-w* i))))
  *grx-n*)

(defun grvrsx-vp-compile (lit-base outs)
  (declare (type u32 lit-base outs))
  (setq *grx-prog* 0 *grx-lit-base* lit-base *grx-outs* outs *grx-move-reg* 0)
  (grx-compile +grx-scratch+ (* 4 isa.rsx::+vp-temps+)))

(defun grvrsx-fp-compile (outs)
  "R1 has the depth and two components of our own; the registers of the colours that OUTS names are theirs"
  (declare (type u32 outs))
  (setq *grx-prog* 1 *grx-outs* outs *grx-move-reg* 1)
  (let ((first-reg 8))
    (declare (type u32 first-reg))
    (loop for k from 1 to 3 do
      (when (logbitp k outs) (setq first-reg (max first-reg (+ (grx-colour-place (* 4 k)) 4)))))
    ;; a register for the samples' coordinates and texels
    (when (dotimes (x *grv-n* nil) (when (= (aref *grv-kind* x) (grv-kind "sample")) (return t)))
      (setq *grx-tex-reg* (ash first-reg -2) first-reg (+ first-reg 4)))
    (grx-compile first-reg (* 4 isa.rsx::+fp-registers+))))

(defun grvrsx-fp-memory-word (i)
  "word I of the fragment program as it lies in memory: its halves are swapped"
  (declare (type u32 i))
  (let ((w (aref *grx-code* i)))
    (declare (type u32 w))
    (the u32 (logior (wrap 32 (ash w 16)) (ash w -16)))))
