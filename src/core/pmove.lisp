;;;; pmove.lisp - parallel-move solver and DEFABI thunk frame planner (#3674).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; Register shuffles and C-to-guest thunks are derived from DEFABI and a
;;;; parallel move, with no register list or frame layout written by hand:
;;;;
;;;;   (plan-parallel-move MOVES &key scratch allow-swap)
;;;;       Given ((dst . src) ...) simultaneous transfers, emit an ordered list of
;;;;       (:move dst src) and (when ALLOW-SWAP) (:swap a b) steps that achieves
;;;;       the exact parallel assignment, handling chains, fan-out, and cycles.
;;;;       Refuses by name when SCRATCH appears as a source or destination in MOVES.
;;;;
;;;;   (plan-thunk-frame ABI &key (max-int 6) (max-float 8) (save-base 16))
;;;;       Derive a host C-to-guest thunk's saved argument slots, consecutive
;;;;       register pairs, aligned frame size, call argument registers, and
;;;;       return registers directly from DEFABI.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun pmove-round-up (n align)
    (let ((a (if (and align (> align 0)) align 1)))
      (* a (ceiling n a))))

  (defun abi-float-reg-number (reg-name)
    "extract the trailing decimal register number from a float/vector ABI register name (e.g. \"V0\" -> 0)"
    (let* ((s (if (symbolp reg-name) (symbol-name reg-name) reg-name))
           (len (length s))
           (i len))
      (loop while (and (> i 0) (digit-char-p (char s (1- i))))
            do (decf i))
      (when (= i len)
        (error "abi-float-reg-number: no register index in ~S" reg-name))
      (parse-integer s :start i)))

  (defun pmove-validate (moves)
    (let ((seen nil))
      (dolist (m moves)
        (let* ((dst (car m)) (src (cdr m))
               (prev (assoc dst seen :test #'equal)))
          (when prev
            (unless (equal (cdr prev) src)
              (error "plan-parallel-move: conflicting sources ~S and ~S for destination ~S"
                     (cdr prev) src dst)))
          (unless prev (push (cons dst src) seen))))
      (nreverse seen)))

  (defun plan-parallel-move (moves &key scratch allow-swap)
    "order simultaneous transfers ((dst . src) ...) into sequential (:move dst src) / (:swap a b) ops.
     Cycles are broken with :swap when ALLOW-SWAP is true, else through SCRATCH (which must not appear in MOVES)."
    (let ((valid (pmove-validate moves)))
      (when (and (not (null scratch))
                 (some (lambda (m) (or (equal (car m) scratch) (equal (cdr m) scratch))) valid))
        (error "plan-parallel-move: scratch register ~S appears in moves ~S" scratch moves))
      (let ((pending (remove-if (lambda (m) (equal (car m) (cdr m))) valid))
            (ops nil))
        (loop while pending do
          ;; 1. Greedily emit any move whose destination is not read by any remaining move
          (let ((ready (find-if (lambda (m)
                                  (not (find (car m) pending :key #'cdr :test #'equal)))
                                pending)))
            (if ready
                (progn
                  (push (list :move (car ready) (cdr ready)) ops)
                  (setq pending (remove ready pending :test #'eq)))
                ;; 2. All remaining destinations are also sources -> at least one permutation cycle.
                (let ((head (first pending)))
                  (cond
                    (allow-swap
                     ;; Break cycle starting at (a . b): swap(a, b) puts b into a and a into b,
                     ;; so drop (a . b) and redirect any remaining read of b to a.
                     (let ((a (car head)) (b (cdr head)))
                       (push (list :swap a b) ops)
                       (setq pending (remove head pending :test #'eq))
                       (setq pending
                             (remove-if (lambda (m) (equal (car m) (cdr m)))
                                        (mapcar (lambda (m)
                                                  (cond ((equal (cdr m) b) (cons (car m) a))
                                                        ((equal (cdr m) a) (cons (car m) b))
                                                        (t m)))
                                                pending)))))
                    ((not (null scratch))
                     ;; Break cycle by saving a's old value in SCRATCH, then replacing all
                     ;; remaining reads of a with SCRATCH so (a . b) becomes immediately ready.
                     (let ((a (car head)))
                       (push (list :move scratch a) ops)
                       (setq pending
                             (mapcar (lambda (m)
                                       (if (equal (cdr m) a) (cons (car m) scratch) m))
                                     pending))))
                    (t
                     (error "plan-parallel-move: cycle at ~S with neither :scratch nor :allow-swap"
                            head)))))))
        (nreverse ops))))

  (defun pmove-pair-slots (slots word-bytes)
    "group adjacent (reg . offset) entries into ((r1 r2 off) ...) when offsets differ by WORD-BYTES"
    (let ((out nil) (rem slots))
      (loop while rem do
        (let ((a (first rem)) (b (second rem)))
          (if (and b (= (cdr b) (+ (cdr a) word-bytes)))
              (progn (push (list (car a) (car b) (cdr a)) out)
                     (setq rem (cddr rem)))
              (progn (push (list (car a) nil (cdr a)) out)
                     (setq rem (cdr rem))))))
      (nreverse out)))

  (defun plan-thunk-frame (abi-name &key (max-int 6) (max-float 8) (save-base 16))
    "derive a host C-to-guest thunk's save layout, pair groupings, aligned frame size, call arg
     registers, and return registers directly from DEFABI ABI-NAME"
    (let* ((wb (floor (or (abi abi-name :word-bits) 64) 8))
           (align (or (abi abi-name :align) 16))
           (int-names (abi-args abi-name :int))
           (flt-names (abi-args abi-name :float))
           (n-int (min max-int (length int-names)))
           (n-flt (min max-float (length flt-names)))
           (int-regs (loop for i below n-int collect (abi-reg-number abi-name (nth i int-names))))
           (flt-regs (loop for i below n-flt collect (abi-float-reg-number (nth i flt-names))))
           (int-slots (loop for r in int-regs for i from 0 collect (cons r (+ save-base (* wb i)))))
           (flt-base (+ save-base (* wb n-int)))
           (flt-slots (loop for r in flt-regs for i from 0 collect (cons r (+ flt-base (* wb i)))))
           (raw-end (+ flt-base (* wb n-flt)))
           (frame-bytes (pmove-round-up raw-end align))
           (sp-name (abi abi-name :sp))
           (fp-name (abi abi-name :fp))
           (lk-name (abi abi-name :link))
           (res-i (first (abi-results abi-name :int)))
           (res-f (first (abi-results abi-name :float))))
      (list :abi abi-name
            :word-bytes wb
            :align align
            :save-base save-base
            :float-base flt-base
            :frame-bytes frame-bytes
            :int-regs int-regs
            :float-regs flt-regs
            :int-slots int-slots
            :float-slots flt-slots
            :int-pairs (pmove-pair-slots int-slots wb)
            :float-pairs (pmove-pair-slots flt-slots wb)
            :call-arg0 (and (>= (length int-names) 1) (abi-reg-number abi-name (first int-names)))
            :call-arg1 (and (>= (length int-names) 2) (abi-reg-number abi-name (second int-names)))
            :ret-int (and res-i (abi-reg-number abi-name res-i))
            :ret-float (and res-f (abi-float-reg-number res-f))
            :sp (and (stringp sp-name) (abi-reg-number abi-name sp-name))
            :fp (and (stringp fp-name) (abi-reg-number abi-name fp-name))
            :link (and (stringp lk-name) (abi-reg-number abi-name lk-name))))))
