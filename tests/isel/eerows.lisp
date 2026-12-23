;;;; eerows.lisp - what MIPS-REC-ROWS takes of a derived pair: a partial row, and one that takes no code.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The derived pair of the R5900 is replaced by one of two rows, no search: ADDU's with a guard more than it needs
;;;; (rs = 0), and OR's with nothing written (the r0 form alone). The partial row is taken with its guard, so
;;;; that every other case is the interpreter's; the r0 form is taken though no plan of it FITS.

(in-package :isel)

(let* ((isa 'isa.mips::r5900)
       (partial (list 252 '((/= isa.mips::rd 0) (= isa.mips::rs 0))
                      '(((:gpr isa.mips::rd) :leaf (sext32 (:reg isa.mips::rt)))) nil))
       (noop (list 0 '((= isa.mips::rd 0)) nil nil)))
  (flet ((rows (plans &rest more)
           (let ((*auto-pairs* (list (list isa :x86 (lambda () plans) "eerows"
                                           (lambda () '((isa.mips::addu "partial: no covering of one of its cases")))))))
             (apply #'mips-rec-rows :x86 isa more)))
         (guards (rows n) (second (first (second (assoc n rows))))))
    (let ((both (list (list 'isa.mips::addu partial) (list 'isa.mips::or noop))))
      (format t "addu, partial: ~:[not taken~;taken under its guard~]~%"
              (member '(= isa.mips::rs 0) (guards (rows both) 'isa.mips::addu) :test #'equal))
      (format t "when no plan fits:~{ ~(~A~)~}~%" (mapcar #'first (rows both :fits (constantly nil)))))))
