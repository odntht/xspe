;;;; spuloop.lisp - the smallest program with what a recompiler's block needs, for the tests that run one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Load eight 16-bit lanes from the local store, a value of them, store, branch back, return
;;;; (src/rec/emitspu.lisp). Its form, for a caller on the SPU: r3 the input's address, r4 the output's, r5 the
;;;; quadwords (1 or more), r0 the address to return to, each in the preferred slot; both areas on 16 bytes. It
;;;; changes r6 and up, to SPU-PROGRAM-TOP.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun spu-lane-loop (lane-expr)
    "the program that stores LANE-EXPR, eight 16-bit lanes of (:reg x), of each quadword at `in` at `out`"
    (setq *spu-code* nil *spu-registers* (list (cons 'count 5) (cons 'out 4) (cons 'in 3) (cons 'link 0)))
    ;; one index for both: from -16 count up to 0, over the ends of the two areas
    (spu-let 'at '(vmap 32 (lambda (n) (wrap 32 (- (ash n 4)))) (:reg count)))
    (spu-let 'in-end '(vmap 32 (lambda (a i) (wrap 32 (- a i))) (:reg in) (:reg at)))
    (spu-let 'out-end '(vmap 32 (lambda (a i) (wrap 32 (- a i))) (:reg out) (:reg at)))
    (push '(again) *spu-code*)
    (spu-do :load 'x 'in-end 'at)
    (spu-let 'y lane-expr)
    (spu-do :store 'y 'out-end 'at)
    (spu-let 'at '(vmap 32 (lambda (i) (wrap 32 (+ i 16))) (:reg at)))
    (spu-do :branch-if-nonzero 'at 'again)
    (spu-do :jump 'link)
    *spu-code*))
