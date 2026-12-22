;;;; texdecw.lisp - the work of the texture codecs' decoders counted from their rows (src/present/texdecw.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

;; What the ASTC samples hold ([KHDF13] ASTC block modes): the dear cases are there, and the count is theirs.
(defun astc-sample-line (blocks)
  (let ((void 0) (dual 0) (trits 0) (quints 0) (parts (make-array 5 :initial-element 0)))
    (dotimes (i (length blocks))
      (let* ((b (aref blocks i)) (m (ldb (byte 11 0) (aref b 0))) (low (/= (logand m 3) 0)))
        (if (= (logand m #x1FF) #x1FC)
            (setq void (+ void 1))
            (let* ((r (logior (ldb (byte 1 4) m) (ash (if low (ldb (byte 2 0) m) (ldb (byte 2 2) m)) 1)))
                   (wide (and (not low) (= (ldb (byte 2 7) m) 2)))
                   (h (if wide 0 (ldb (byte 1 9) m)))
                   (p (+ 1 (ldb (byte 2 11) (aref b 0)))))
              (when (and (not wide) (= (ldb (byte 1 10) m) 1)) (setq dual (+ dual 1)))
              ;; the weights' levels: 3 6 12 24 in trits, 5 10 20 in quints
              (when (member r '(3 6)) (setq trits (+ trits 1)))
              (when (member (cons h r) '((0 . 5) (1 . 2) (1 . 5)) :test #'equal) (setq quints (+ quints 1)))
              (setf (aref parts p) (+ 1 (aref parts p)))))))
    (format t "  samples: void extent ~D, dual plane ~D, weights in trits ~D, in quints ~D, partitions 1: ~D 2: ~D 3: ~D 4: ~D~%"
            void dual trits quints (aref parts 1) (aref parts 2) (aref parts 3) (aref parts 4))))

(loop for (kind blocks) in (list (list +texdec-bc1+ 8) (list +texdec-bc4-snorm+ 8) (list +texdec-bc7+ 8)
                                 (list +texdec-e5b9g9r9+ 32) (list +texdec-astc+ 24)) do
  (let* ((row (texdec-row kind)) (side (if (eql (texdec-opt row :block) 1) 1 4)))
    (multiple-value-bind (forms why) (texdec-work kind side side blocks 32)
      (format t "~(~A~): ~D blocks of ~D tried, operations a texel~@[ ~A~]~%" (first row) blocks *tdw-tried* why)
      (when (= kind +texdec-astc+) (astc-sample-line (tdw-blocks row blocks side side)))
      (dolist (f forms)
        (format t "  ~(~A~) ~,1F:~{ ~{~(~A~) ~,1F~}~}~%" (first f) (grv-work-total (second f))
                (mapcar (lambda (c) (list (car c) (cdr c))) (second f)))))))
