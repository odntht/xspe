;;;; spuguest.lisp - what one word of a guest writes, as 128-bit values over registers of an SPU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The guest side of a block for the SPU: an instruction word's writes, from its DEFINSN (GUEST-WRITES) with the
;;;; word's fields put in, each the value of a whole SPU register. A guest register is called what the writes call
;;;; it, (rspvr 5); one of 128 bits is held as it is, a narrower one as a number in the preferred word, the other
;;;; words anything.
;;;;
;;;; A number read from a table (AREF of a global vector of numbers) is not one of these values: the local store is
;;;; read in the middle of the instruction. Such an instruction has steps before its writes: registers (:step K) of
;;;; its own, each a value over the old registers and the steps before it, or the aligned quadword of a table,
;;;; (:table NAME BITS OFFSET), at the byte offset that the register OFFSET holds.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(spu-guest-writes spu-guest-vector-writes))

  (defun word-insn (isa word)
    "the instruction of ISA that WORD is, nil for none"
    (find-if (lambda (i) (and (= (logand word (insn-mask i)) (insn-match i))
                              (notany (lambda (x) (= (logand word (car x)) (cdr x))) (core::insn-excludes i))))
             (isa-insn-list isa)))

  (defun spu-guest-writes (isa word)
    "((register . value) ...) of WORD, an instruction of ISA, every value over what the registers held before it,
     without the registers it leaves as they are, and its steps before them (SPU-TABLE-STEPS); nil and a reason
     when it writes anything that is no register, or a value that cannot be read off its description"
    (let ((insn (or (word-insn isa word) (return-from spu-guest-writes (values nil "no instruction"))))
          (out nil))
      (let* ((fields (loop for (f pos width) in (insn-fields insn) collect (cons f (ldb (byte width pos) word))))
             (writes (let ((isel::*canon-expand-calls* t)) (isel::latest-writes (isel::guest-writes insn fields)))))
        (labels ((width (rf)
                   (let ((f (find-if (lambda (r) (core::same-name-p (core::rf-name r) (second rf))) (core::find-regs isa nil))))
                     (core::static-value (core::rf-width f) nil)))
                 (name (rf) (cons (second rf) (mapcar (lambda (i) (isel::simp (view i))) (cddr rf))))
                 (view (x)
                   (cond ((symbolp x) (let ((f (assoc x fields))) (if f (cdr f) x)))
                         ((or (atom x) (eq (car x) 'quote)) x)
                         ((eq (car x) :rf)
                          (let ((r (list :reg (name x))) (w (width x)))
                            (if (= w 128) r `(wrap ,w (lane-le 32 ,r 3)))))
                         ((eq (car x) 'lambda) (list* 'lambda (second x) (mapcar #'view (cddr x))))
                         (t (mapcar #'view x)))))
          ;; (the refusal first: the values of a word with one may be large)
          (dolist (w writes)
            (unless (and (consp (car w)) (eq (caar w) :place) (consp (second (car w))) (eq (car (second (car w))) :rf)
                         (not (eq (cdr w) :unknown)))
              (return-from spu-guest-writes (values nil (format nil "it writes ~S" (car w))))))
          (dolist (w writes (values (spu-table-steps (nreverse out)) nil))
            (let ((rf (second (car w))))
              (let ((v (view (cdr w))) (n (width rf)) (r (name rf)))
                (unless (equal (cdr w) rf)
                  ;; (a narrow number: the bits of lanes gathered stand in the preferred word, any other is computed there)
                  (push (cons r (cond ((= n 128) `(wrap 128 ,v))
                                      ((or (integerp v) (isel::mentions-p v '(gather-bits))) `(wrap 128 (ash (wrap ,n ,v) 96)))
                                      (t (list :word `(wrap ,n ,v)))))
                        out)))))))))

  (defun spu-guest-word (x)
    "X, a number of at most 32 bits computed from numbers in preferred words and from lanes, as a map of 32-bit
     lanes: every word of the register computes it, the preferred one from the numbers"
    (let ((args nil))
      (labels ((leaf (arg)
                 (or (cdr (assoc arg args :test #'equal))
                     (let ((v (intern (format nil "%W~D" (length args)) :isel))) (setq args (append args (list (cons arg v)))) v)))
               (walk (x)
                 (cond ((or (atom x) (eq (car x) 'quote)) x)
                       ((and (eq (car x) 'lane-le) (eql (second x) 32) (eql (fourth x) 3) (consp (third x)) (eq (car (third x)) :reg)) (leaf (third x)))
                       ((eq (car x) 'lane-le) (leaf `(vsplat 32 ,x)))
                       (t (cons (car x) (mapcar #'walk (cdr x)))))))
        (let ((body (walk (isel::lane-normal x))))
          `(vmap 32 (lambda ,(mapcar #'cdr args) (wrap 32 ,body)) ,@(mapcar #'car args))))))

  (defun spu-table-steps (writes)
    "WRITES, with each number computed from a table's as steps before them, (:step K); every value simplified"
    (let ((steps nil) (n 0) (made nil))
      (labels ((reads-table-p (x) (isel::mentions-p x '(aref)))
               (add (step) (push (cons (list :step n) step) steps) (list :reg (list :step (1- (incf n)))))
               (table (x)            ; X with each number of a table as its element's step
                 (cond ((or (atom x) (eq (car x) 'quote)) x)
                       ((eq (car x) 'aref)
                        (let* ((bits (second (array-element-type (symbol-value (second x)))))
                               (at (add (isel::simp (spu-guest-word `(* ,(table (third x)) ,(floor bits 8))))))
                               (q (add (list :table (second x) bits (second at)))))
                          ;; the number at the top of the register, so at the top of the preferred word
                          `(bit-field (lane-le 32 ,(add `(rotl 128 ,q (* 8 (bit-field (ash ,at -96) 0 4)))) 3) ,(- 32 bits) ,bits)))
                       (t (cons (car x) (mapcar #'table (cdr x))))))
               (walk (x)
                 (cond ((or (atom x) (not (reads-table-p x))) x)
                       ((member (car x) '(wrap bit-field vsplat vmap)) (cons (car x) (mapcar #'walk (cdr x))))
                       (t (or (cdr (assoc x made :test #'equal))
                              (let ((r `(lane-le 32 ,(add (isel::simp (spu-guest-word (table x)))) 3))) (push (cons x r) made) r))))))
        (let ((out (loop for (r . v) in writes
                         collect (let* ((word (and (consp v) (eq (car v) :word))) (x (if word (second v) v))
                                        (x (walk (if (reads-table-p x) (isel::lane-normal x) x))))
                                   (cons r (isel::simp (if word (spu-guest-word x) x)))))))
          (append (reverse steps) out)))))

  (defun spu-guest-vector-writes (word)
    "SPU-GUEST-WRITES of WORD, an instruction of the N64's RSP"
    (spu-guest-writes 'isa.mips::rsp word)))
