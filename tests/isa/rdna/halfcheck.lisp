;;;; halfcheck.lisp - the executor against what a card gave for the float opcodes and the 16-bit results (rdna_halfcard).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; After halfcard.lisp and floatcard.lisp, which have the numbers and where they are from.

(in-package :isa.rdna)

(loop for (ins outs) in (list (list *card-in* *card-out*) (list cl-user::*fcard-in* cl-user::*fcard-out*)) do
 (let ((c (make-rdna)) (equal 0) (allowed nil) (wrong 0))
  (dolist (r outs)
    (let* ((name (rdnas-name (find-rdna-sem (first r)))) (uses (rdna-exec-src-uses (rdnas-body (rdna-exec-find-sem name)))))
      (multiple-value-bind (w n) (apply #'rdna-encode-vop3 name :vdst 20 :src0 266
                                        (append (when (logbitp 1 uses) '(:src1 267)) (when (logbitp 2 uses) '(:src2 268))))
        (loop for i below n do (rdna-exec-prog-put i (ldb (byte 32 (* 32 i)) w)))
        (rdna-exec-set-nprog n)
        (loop for in in ins for want in (rest r)
              do (rdna-exec-init c 1)
                 (loop for v in in for reg from 10 do (rdna-vgpr-set32 c reg 0 v))
                 (rdna-vgpr-set32 c 20 0 #xABCD1234)
                 (let* ((st (rdna-exec-step c)) (got (rdna-vgpr-get32 c 20 0)))
                   (cond ((/= st +rdna-exec-running+) (incf wrong) (format t "~(~A~): refused~%" name))
                         ((= got want) (incf equal))
                         ((card-allowed-p name in got want) (pushnew name allowed))
                         (t (incf wrong)
                            (format t "~(~A~) of ~{~8,'0X~^ ~}: ~8,'0X, the card ~8,'0X~%" name in got want))))))))
  (format t "~D opcodes on ~D lanes: ~D results are the card's, ~D wrong; differing as allowed:~{ ~(~A~)~}~%"
          (length outs) (length ins) equal wrong (reverse allowed))
  (unless (= wrong 0) (error "~D results are not the card's" wrong))))
