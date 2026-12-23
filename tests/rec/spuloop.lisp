;;;; spuloop.lisp - the smallest program with what a recompiler's block needs, for the tests that run one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Load eight 16-bit lanes from the local store, a value of them, store, branch back, return
;;;; (src/rec/emitspu.lisp). Its form, for a caller on the SPU: r3 the input's address, r4 the output's, r5 the
;;;; quadwords (1 or more), r0 the address to return to, each in the preferred slot; both areas on 16 bytes. It
;;;; changes r6 and up, to SPU-PROGRAM-TOP.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun spu-lane-loop (lane-expr &key hint)
    "the program that stores LANE-EXPR, eight 16-bit lanes of (:reg x), of each quadword at `in` at `out`;
     with HINT the branch back has a hint, once, before the loop"
    (setq *spu-code* nil *spu-registers* (list (cons 'count 5) (cons 'out 4) (cons 'in 3) (cons 'link 0)))
    (when hint (push '(:hint (:turn) :again) *spu-code*))
    ;; one index for both: from -16 count up to 0, over the ends of the two areas
    (spu-let 'at '(vmap 32 (lambda (n) (wrap 32 (- (ash n 4)))) (:reg count)))
    (spu-let 'in-end '(vmap 32 (lambda (a i) (wrap 32 (- a i))) (:reg in) (:reg at)))
    (spu-let 'out-end '(vmap 32 (lambda (a i) (wrap 32 (- a i))) (:reg out) (:reg at)))
    (push '(:again) *spu-code*)
    (spu-do :load 'x 'in-end 'at)
    (spu-let 'y lane-expr)
    (spu-do :store 'y 'out-end 'at)
    (spu-let 'at '(vmap 32 (lambda (i) (wrap 32 (+ i 16))) (:reg at)))
    (push '((:turn)) *spu-code*)
    (spu-do :branch-if-nonzero 'at :again)
    (spu-do :jump 'link)
    *spu-code*)

  (defun spu-number (word pieces fields)
    "the signed number that PIECES, (field width low-bit), give in WORD, whose encoding has FIELDS"
    (let ((v 0) (bits 0))
      (loop for (f width low) in pieces for (nil pos w) = (assoc f fields)
            do (setq v (logior v (ash (ldb (byte width low) (ldb (byte w pos) word)) bits)) bits (+ bits width)))
      (if (logbitp (1- bits) v) (- v (ash 1 bits)) v)))

  (defun spu-code-places ()
    "the places among the words of *SPU-CODE*, a program at an address that is a multiple of 16, that are no data"
    (let ((here 0) (out nil))
      (dolist (i (reverse *spu-code*) out)
        (let ((bytes (spu-item-bytes i here)))
          (when (and (= bytes 4) (not (member (car i) '(:data :align)))) (push (ash here -2) out))
          (incf here bytes)))))

  (defun spu-hints-wrong (words)
    "-> the hints among WORDS, those of *SPU-CODE*, that do not name a branch and what it goes to; and how many there are"
    (let ((wrong nil) (n 0) (words (coerce words 'vector)) (code (spu-code-places)))
      (multiple-value-bind (name hint) (spu-hint-insn)
        (let ((insn (find-insn 'isa.spu::spu name)))
          (dotimes (i (length words) (values (nreverse wrong) n))
            (when (and (member i code) (core::insn-word-p insn (aref words i)))
              (incf n)
              (let* ((at (+ i (spu-number (aref words i) (getf hint :branch) (insn-fields insn))))
                     (to (+ i (spu-number (aref words i) (getf hint :distance) (insn-fields insn))))
                     (word (and (< -1 at (length words)) (aref words at)))
                     (branch (and word (find-if (lambda (b) (core::insn-word-p b word)) (isa-insn-list 'isa.spu::spu))))
                     (effect (and branch (spu-insn-effect branch))))
                (unless (and (member (car effect) '(:branch :branch-if-nonzero :branch-if-zero))
                             (= to (+ at (spu-number word (list (list (car (last effect)) 16 0)) (insn-fields branch)))))
                  (push i wrong))))))))))
