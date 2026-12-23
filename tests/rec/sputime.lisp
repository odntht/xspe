;;;; sputime.lisp - the cycles of a program of the SPU, by the handbook's rules of issue, while its own executor runs it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Instructions are issued in program order. Two aligned to 8 bytes are issued in one cycle when the first is of the
;;;; even pipe, the second of the odd one, and both have what they read; else the second waits a cycle at least
;;;; ([CBEPH] 1.11, B.1.3.2, p. 779-780). A result is there after its instruction's latency (src/isa/spu/cost.lisp). A
;;;; branch that goes where the SPU does not expect it costs :branch-mispredict-cycles; it expects the next instruction,
;;;; or what the last hint says, once the hint has had its time (:hint-lead-insns, :hint-lead-cycles). Nothing is known
;;;; here of the local store's other users: instruction fetches and DMA.

(in-package :rec)

(defvar *spu-word-facts* (make-hash-table) "a word -> (name pipe latency read-fields write-field effect hint-distances)")

(defun spu-word-facts (word)
  (or (gethash word *spu-word-facts*)
      (setf (gethash word *spu-word-facts*)
            (let* ((insn (or (word-insn 'isa.spu::spu word) (error "~8,'0X is no instruction of the SPU" word)))
                   (name (insn-name insn)) (facts (spu-facts name)) (writes (guest-writes insn (guest-assumptions insn)))
                   (value (lambda (f) (let ((e (assoc f (insn-fields insn)))) (ldb (byte (third e) (second e)) word))))
                   (reads (let ((out nil))
                            (labels ((walk (x) (when (consp x)
                                                 (if (and (eq (car x) :reg) (symbolp (second x)) (assoc (second x) (insn-fields insn)))
                                                     (pushnew (funcall value (second x)) out)
                                                     (progn (walk (car x)) (walk (cdr x)))))))
                              (dolist (w writes) (walk (cdr w))))
                            out))
                   (hint (getf (core::insn-props insn) :hint)))
              (list name (isa.spu:spu-insn-pipe name) (floor (spu-latency name)) reads
                    (and (cdr facts) (funcall value (cdr facts))) (car facts)
                    (and hint
                         (list (spu-number word (getf hint :branch) (insn-fields insn))
                               (and (getf hint :distance) (spu-number word (getf hint :distance) (insn-fields insn)))
                               (and (getf hint :register) (funcall value (getf hint :register))))))))))

(defvar *spu-surprises* nil "SPU-TIMED-RUN's: a table of the branches that surprised, by address, and how often")

(defun spu-timed-run (spu limit)
  "run SPU on until it stops, LIMIT instructions at most -> the cycles, the instructions, those issued with another,
   and the branches that surprised"
  (let* ((m (core::costm-props (core::find-cost-model 'isa.spu:cell-spu))) (miss (getf m :branch-mispredict-cycles))
         (lead-insns (getf m :hint-lead-insns)) (lead (+ (getf m :hint-lead-cycles) (floor lead-insns 2)))
         (ready (make-array 128 :initial-element 0)) (last -1) (last-pc -8) (last-pipe nil) (floor-cycle 0)
         (n 0) (pairs 0) (surprises 0) (hint nil) (dual nil))
    (setq *spu-surprises* (make-hash-table))
    (loop
      (when (or (>= n limit) (not (logtest (isa.spu::spu-status spu) isa.spu::+spu-running+))) (return))
      (let ((pc (isa.spu::spu-pc spu)))
        (destructuring-bind (name pipe latency reads write effect distances) (spu-word-facts (isa.spu::spu-ls-load spu pc 4))
          (declare (ignorable name))
          (let* ((data (max floor-cycle (reduce #'max (mapcar (lambda (r) (aref ready r)) (if (third distances) (cons (third distances) reads) reads)) :initial-value 0)))
                 (with-last (and (= (logand pc 7) 4) (= last-pc (- pc 4)) (eq last-pipe :even) (eq pipe :odd) (not dual) (<= data last)))
                 (at (if with-last last (max (1+ last) data))) (branch (member (car effect) '(:branch :branch-if-nonzero :branch-if-zero :jump)))
                 (hinted (and branch hint (= (first hint) pc) (>= (- n (fourth hint)) lead-insns) hint)))
            (when hinted (setq at (max at (+ (third hint) lead))))
            (when with-last (incf pairs))
            (setq dual with-last)
            (isa.spu::spu-step spu)
            (incf n)
            (when write (setf (aref ready write) (+ at latency)))
            (when distances
              (setq hint (list (logand (+ pc (* 4 (first distances))) #x3FFFC)
                               (logand (if (second distances) (+ pc (* 4 (second distances))) (ash (aref (isa.spu::spu-gpr spu) (third distances)) -96)) #x3FFFC)
                               at n)))
            (setq floor-cycle 0)
            (when branch
              (unless (= (isa.spu::spu-pc spu) (if hinted (second hint) (+ pc 4)))
                (incf surprises)
                (incf (gethash pc *spu-surprises* 0))
                (setq floor-cycle (+ at 1 miss)))
              ;; what a branch goes to begins a new pair
              (unless (= (isa.spu::spu-pc spu) (+ pc 4)) (setq pipe nil)))
            (setq last at last-pc pc last-pipe pipe)))))
    (values (1+ last) n pairs surprises)))
