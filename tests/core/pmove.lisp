;;;; pmove.lisp - parallel-move solver and DEFABI thunk planner (src/core/pmove.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors

(in-package :core)

(defun sim-pmove (ops init)
  "execute a sequence of (:move dst src) / (:swap a b) ops on alist INIT -> resulting alist"
  (let ((state (mapcar (lambda (p) (cons (car p) (cdr p))) init)))
    (labels ((getv (k)
               (let ((e (assoc k state :test #'equal)))
                 (unless e (error "sim-pmove: read of uninitialized ~S" k))
                 (cdr e)))
             (setv (k v)
               (let ((e (assoc k state :test #'equal)))
                 (if e (setf (cdr e) v) (push (cons k v) state)))))
      (dolist (op ops state)
        (ecase (first op)
          (:move (setv (second op) (getv (third op))))
          (:swap (let ((va (getv (second op))) (vb (getv (third op))))
                   (setv (second op) vb)
                   (setv (third op) va))))))))

(defun verify-pmove (label moves &key scratch allow-swap)
  (let* ((ops (plan-parallel-move moves :scratch scratch :allow-swap allow-swap))
         (keys (remove-duplicates (append (mapcar #'car moves) (mapcar #'cdr moves)) :test #'equal))
         (init (loop for k in keys for i from 100 collect (cons k i)))
         (after (sim-pmove ops init)))
    (dolist (m moves)
      (let ((want (cdr (assoc (cdr m) init :test #'equal)))
            (got  (cdr (assoc (car m) after :test #'equal))))
        (unless (= want got)
          (error "pmove ~A failed on ~S: got ~S want ~S (ops=~S)" label m got want ops))))
    ops))

;; 1. Verify chains, fan-out, 2-cycles, 3-cycles, disjoint cycles, and mixed cases (scratch and swap modes)
(dolist (tc '(("trivial"       ((0 . 0) (1 . 1)))
              ("chain"         ((0 . 1) (1 . 2) (2 . 3)))
              ("rev-chain"     ((3 . 2) (2 . 1) (1 . 0)))
              ("fan-out"       ((0 . 5) (1 . 5) (2 . 5) (5 . 6)))
              ("swap-2"        ((0 . 1) (1 . 0)))
              ("cycle-3"       ((0 . 1) (1 . 2) (2 . 0)))
              ("two-cycles"    ((0 . 1) (1 . 0) (2 . 3) (3 . 4) (4 . 2)))
              ("cycle-fanout"  ((0 . 1) (1 . 0) (2 . 1) (3 . 0)))))
  (let ((ops-sc (verify-pmove (first tc) (second tc) :scratch :tmp))
        (ops-sw (verify-pmove (first tc) (second tc) :allow-swap t)))
    (format t "pmove ~A: scratch=~D ops, swap=~D ops~%" (first tc) (length ops-sc) (length ops-sw))))

;; 2. Exhaustive verification over all 4! = 24 permutations of {0, 1, 2, 3}
(let ((perms nil))
  (labels ((gen (rem cur)
             (if (null rem)
                 (push (reverse cur) perms)
                 (dolist (x rem)
                   (gen (remove x rem) (cons x cur))))))
    (gen '(0 1 2 3) nil))
  (dolist (p perms)
    (let ((moves (loop for dst from 0 for src in p collect (cons dst src))))
      (verify-pmove "perm-sc" moves :scratch :tmp)
      (verify-pmove "perm-sw" moves :allow-swap t)))
  (format t "pmove all ~D permutations of 4 regs (scratch + swap): bit-exact~%" (length perms)))

;; 3. Derived thunk frames across all host ABIs
(dolist (abi-nm '(aapcs64 lp64d sysv-x86-64 win64 ppc64-elf ppc64-elfv2))
  (let ((tf (plan-thunk-frame abi-nm)))
    (format t "thunk ~(~A~): frame=~D align=~D int=~D(~D pairs) flt=~D(~D pairs) call=(~D,~D) ret=(~D,~D) fp=~S lr=~S~%"
            abi-nm
            (getf tf :frame-bytes) (getf tf :align)
            (length (getf tf :int-regs)) (length (getf tf :int-pairs))
            (length (getf tf :float-regs)) (length (getf tf :float-pairs))
            (getf tf :call-arg0) (getf tf :call-arg1)
            (getf tf :ret-int) (getf tf :ret-float)
            (getf tf :fp) (getf tf :link))))
