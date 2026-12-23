;;;; sm53fset.lisp - SM53 FSET.BF operand-modifier combinations on SPIR-V (isel_sm53fset).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(let ((fails 0))
  (flet ((check (what ok)
           (format t "~A: ~:[FAIL~;ok~]~%" what ok)
           (unless ok (incf fails))))

    ;; 1. Verify and prove FSET.BF with FTZ and operand modifiers (abs-a, abs-a+neg-b)
    (let* ((isa 'isa.nvsass::sm53)
           (host (isel-host :spv-float-flush))
           (*prove-fdir32* t))
      (dolist (spec '((isa.nvsass::fset-i ((isa.nvsass::ftz . 1) (isa.nvsass::bf . 1) (isa.nvsass::abs-a . 1)) "fset-i ftz+bf+abs-a")
                      (isa.nvsass::fset-r ((isa.nvsass::ftz . 1) (isa.nvsass::bf . 1) (isa.nvsass::abs-a . 1) (isa.nvsass::neg-b . 1)) "fset-r ftz+bf+abs-a+neg-b")))
        (destructuring-bind (name fields label) spec
          (let* ((variants (remove-if-not
                            (lambda (v) (every (lambda (f) (equal (assoc (car f) (fourth v)) f)) fields))
                            (cdr (assoc name (guest-search isa host :names (list name)
                                                           :combine isa.nvsass::*sm53-modifier-sets*)))))
                 (all-ok (and (consp variants)
                              (with-isel-host (host)
                                (let ((*prove-isa* isa) (*seed* (guest-sample-seed name)))
                                  (every (lambda (v)
                                           (multiple-value-bind (ok n) (verify-guest-variant isa host name v 8)
                                             (and (= ok n) (> n 0)
                                                  (eq (car (prove-guest-variant isa host name v)) :proved))))
                                         variants))))))
            (check label all-ok)))))

    ;; 2. End-to-end fragment translator lowering of FSET.BF.GT.FTZ R6, |R1|, 1.0, PT and FSET.BF.GT.FTZ R7, |R1|, -R6, PT
    (define-spv-translator sm53fset :isa isa.nvsass::sm53
      :hosts (:spv-float-flush-fma :spv-float-fma)
      :device-modes (:nan-preserve :denorm-preserve :denorm-flush :fma)
      :decode isa.nvsass::sm53-decode :guard isa.nvsass::sm53-guard :skip isa.nvsass::sm53-sched-p
      :combine isa.nvsass::*sm53-modifier-sets*
      :io (:in isa.nvsass::ain :out isa.nvsass::aout :handles isa.nvsass::th)
      :arrays ((isa.nvsass::*sm53-cb* :bank-words 16384 :set 1 :storage 2 :banks 18))
      :names (isa.nvsass::exit isa.nvsass::ipa isa.nvsass::fset-i isa.nvsass::fset-r))

    (let* ((x (make-sm53fset-xl))
           (f (sm53fset-iface x))
           (prog (isa.nvsass::sm53-program
                  '((isa.nvsass::ipa :rd 1 :ra 255 :attr #x80 :mode 0 :pred-d 7)
                    (isa.nvsass::fset-i :rd 6 :ra 1 :imm #x3F800 :imm-sign 0 :ftz 1 :bf 1 :abs-a 1 :cmp 4 :pred-s 7)
                    (isa.nvsass::fset-r :rd 7 :ra 1 :rb 6 :ftz 1 :bf 1 :abs-a 1 :neg-b 1 :cmp 4 :pred-s 7)
                    (isa.nvsass::exit)))))
      (shade-iface-reset f (gfx-code shade-stage fragment))
      (shade-iface-input f 0 (gfx-code shade-slot varying) 0 (gfx-code shade-interp smooth))
      (shade-iface-output f 0 (gfx-code shade-slot color) 0)
      (setf (sm53fset-stage x) (gfx-code shade-stage fragment)
            (aref (sm53fset-in-map x) 32) 1
            (aref (sm53fset-out-reg x) 0) 7
            (aref (sm53fset-out-reg x) 1) 8
            (aref (sm53fset-out-reg x) 2) 2
            (aref (sm53fset-out-reg x) 3) 2)
      (dotimes (i (length prog)) (setf (aref (sm53fset-code x) i) (aref prog i)))
      (let ((n (sm53fset-translate x (length prog) 0 0)))
        (check "fset-i/fset-r fragment translate" (and (> n 0) (= (sm53fset-why x) 0)))))

    (format t "isel_sm53fset: ~D failures~%" fails)
    (unless (= fails 0) (error "isel_sm53fset failed (~D)" fails))))
