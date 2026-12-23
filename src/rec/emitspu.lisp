;;;; emitspu.lisp - writing a program of the Cell's SPU: the host layer of the recompiler on a machine that runs
;;;; code from its own memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program is made as a list of instructions and ends as words, the local store address they belong at, and an
;;;; entry; how they get there and how a run starts is not this file's.
;;;;
;;;; No instruction is named here:
;;;;   - a value (SPU-LET) is COVERed on the host :spu-vec (src/isel/cellvec.lisp) and the plan proved;
;;;;   - a load, a store, a branch (SPU-DO) is the cheapest instruction whose DEFINSN has that effect
;;;;     (SPU-INSN-EFFECT, from GUEST-WRITES);
;;;;   - the words are the encodings' (ISA-ENCODE).
;;;;
;;;; Still by hand, and the fact that would remove it:
;;;;   - the order of a program's instructions: the two pipes and in-order issue as facts of the cost model
;;;;     (src/isa/spu/cost.lisp), then core's list scheduler (portcost.lisp);
;;;;   - no branch is hinted: what a hint names (the branch, its target) and what it saves, facts beside HBR;
;;;;   - a register's number, in the order of first use: one file for scalars and vectors as a fact of the host's
;;;;     layer (regmap.lisp).

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  ;;; ---- instructions by their effect ------------------------------------------------------------------

  (defun spu-word-field (x)
    "is X the word in the preferred slot of a register field: -> the field"
    (and (consp x) (eq (car x) 'lane-le) (eql (second x) 32) (eql (fourth x) 3)
         (consp (third x)) (eq (car (third x)) :reg) (second (third x))))

  (defun spu-sum-fields (address)
    "the two register fields whose preferred words ADDRESS adds, nil for any other address"
    (let ((sums nil))
      (labels ((walk (x)
                 (when (consp x)
                   (when (and (eq (car x) '+) (= (length x) 3) (spu-word-field (second x)) (spu-word-field (third x)))
                     (push (list (spu-word-field (second x)) (spu-word-field (third x))) sums))
                   (mapc #'walk (remove-if-not #'consp (cdr x))))))
        (walk address))
      (and (= (length sums) 1) (first sums))))

  (defun spu-subform (form tree)
    "the first subtree of TREE whose operator is FORM"
    (and (consp tree)
         (if (eq (car tree) form) tree
             (some (lambda (x) (spu-subform form x)) (remove-if-not #'consp (cdr tree))))))

  (defun spu-npc-write (writes)
    "what WRITES put into the next instruction's address, nil when they leave it"
    (cdr (find-if (lambda (w) (equal (car w) '(:place (isa.spu::spu-npc cpu)))) writes)))

  (defun spu-insn-effect (insn)
    "INSN's effect as one of (:load value a b), (:store value a b), (:branch-if-nonzero test target),
     (:jump target): their register or address fields; nil when it is none of them"
    (let* ((writes (guest-writes insn (guest-assumptions insn)))
           (store (cdr (assoc '(:effect smem-write) writes :test #'equal)))
           (npc (spu-npc-write writes)))
      (cond (store
             (let ((ab (spu-sum-fields (third store))) (v (spu-subform :reg (fourth store))))
               (and ab v (eql (second store) 128) (list* :store (second v) ab))))
            (npc
             (cond ((and (eq (car npc) 'if) (eq (car (second npc)) '/=) (eql (third (second npc)) 0)
                         (spu-word-field (second (second npc))) (spu-subform 'sext (third npc)))
                    (list :branch-if-nonzero (spu-word-field (second (second npc))) (third (spu-subform 'sext (third npc)))))
                   ((and (not (eq (car npc) 'if)) (spu-subform 'lane-le npc))
                    (list :jump (spu-word-field (spu-subform 'lane-le npc))))))
            ((and (= (length writes) 1) (eq (car (car (first writes))) :reg))
             (let* ((read (spu-subform 'smem-read (cdr (first writes)))) (ab (and read (spu-sum-fields (third read)))))
               (and ab (eql (second read) 128) (list* :load (second (car (first writes))) ab)))))))

  (defun spu-effect-insn (effect)
    "-> the cheapest instruction with EFFECT, and its fields"
    (let ((best nil))
      (dolist (insn (isa-insn-list 'isa.spu::spu) (if best (values (second best) (third best)) (error "no SPU instruction does ~S" effect)))
        (let ((e (spu-insn-effect insn)))
          (when (eq (car e) effect)
            (let ((cost (isa.spu:spu-insn-cost-units insn)))
              (when (or (null best) (< cost (first best))) (setq best (list cost (insn-name insn) (cdr e))))))))))

  ;;; ---- a program: (label) and (insn (field . value) ...), a value a register's name or an integer --------

  (defvar *spu-code* nil "the program, last instruction first")
  (defvar *spu-registers* nil "((name . number) ...)")

  (defun spu-register (name)
    (or (cdr (assoc name *spu-registers* :test #'equal))
        (let ((n (1+ (spu-program-top))))
          (push (cons name n) *spu-registers*)
          n)))

  (defun spu-program-top ()
    "the highest register the program names"
    (reduce #'max (mapcar #'cdr *spu-registers*)))

  (defun spu-do (effect &rest operands)
    "append the instruction with EFFECT, its fields OPERANDS"
    (multiple-value-bind (name fields) (spu-effect-insn effect)
      (push (cons name (mapcar #'cons fields operands)) *spu-code*)))

  (defun spu-emit-plan (plan to)
    "append PLAN's instructions, its value in the register TO -> TO"
    (destructuring-bind (op name kind okinds &rest args) plan
      (declare (ignore kind okinds))
      (assert (eq op :op))
      (let* ((tile (or (find name (spu-vec-tiles) :key (lambda (x) (getf x :op))) (error "~S is no SPU tile" name)))
             (insn (find-insn 'isa.spu::spu name))
             (out (second (car (find :reg (guest-writes insn (guest-assumptions insn)) :key #'caar))))
             (vals (loop for a in args for k from 0
                         collect (if (eq (car a) :leaf)
                                     (if (consp (second a)) (second (second a)) (second a))
                                     (spu-emit-plan a (list to k))))))
        (push (list* name (cons out to) (mapcar #'cons (getf tile :params) vals)) *spu-code*)
        to)))

  (defun spu-let (to expr)
    "append the cheapest instructions that leave EXPR, 128 bits over (:reg name), in the register TO; proved"
    (let* ((names (remove-duplicates (let ((out nil))
                                       (labels ((walk (x) (when (consp x)
                                                            (if (eq (car x) :reg) (push (second x) out) (mapc #'walk (cdr x))))))
                                         (walk expr))
                                       (nreverse out))))
           (fields (mapcar (lambda (n) (cons n 7)) names)) (host (isel::isel-host :spu-vec)))
      (isel::with-isel-host (host)
        (let ((isel::*prove-isa* 'isa.spu::spu) (isel::*field-widths* fields)
              (isel::*uwidth-leaf* (lambda (x) (cond ((and (consp x) (member (car x) '(:reg :rf :slot))) 128)
                                               ((symbolp x) (cdr (assoc x fields)))))))
          (let ((plan (nth-value 1 (isel::cover (isel::simp expr) :v128 fields (make-hash-table :test 'equal)))))
            (unless plan (error "no cover of ~S" expr))
            (let ((p (car (prove-write '(:slot isel::out 128) expr plan :host host :fields fields :isa 'isa.spu::spu))))
              (unless (eq p :proved) (error "~S: ~S is ~A" expr plan p)))
            (spu-emit-plan plan to))))))

  (defun spu-program-words (origin)
    "-> *SPU-CODE*'s words at local store address ORIGIN"
    (let ((labels nil) (here origin) (code (reverse *spu-code*)))
      (dolist (i code) (if (cdr i) (incf here 4) (push (cons (car i) here) labels)))
      (setq here origin)
      (loop for i in code
            when (cdr i)
              collect (prog1 (apply #'isa-encode 'isa.spu::spu (car i)
                                    (loop for (field . v) in (cdr i)
                                          for width = (third (assoc field (insn-fields (find-insn 'isa.spu::spu (car i)))))
                                          append (list (intern (symbol-name field) :keyword)
                                                       (ldb (byte width 0)
                                                            (cond ((integerp v) v)
                                                                  ;; a label: words from this instruction
                                                                  ((assoc v labels) (ash (- (cdr (assoc v labels)) here) -2))
                                                                  (t (spu-register v)))))))
                        (incf here 4))))))
