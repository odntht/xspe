;;;; onspv.lisp - the judge's back end SPIR-V: a machine's graph lowered by src/isel/grvspv.lisp, and each line kept as a case that a Vulkan device runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after judge.lisp, src/isa/spirv, src/isel/grvspv.lisp and the build's plans of it, and before the machine's
;;;; file. The cases go to *GRVSPV-DIR* in the form of tests/isel/gpurun.c, which grvspv.cmake builds and runs on the
;;;; device (lavapipe in the tests): NAME.spv, NAME.in the one buffer (JUDGE-DWORD), NAME.want today's line in it, NAME.u0
;;;; the parameters. NAME is JUDGE.sSTATE.yY.CASE; gpurun's "invocation I word 128 + K" is pixel I's word K.

(in-package :isel)

(defparameter *judge-spv-words* 0 "the module's words")
(defparameter *judge-spv-cases* 0)
(defparameter *judge-spv-list* "" "gpurun's lines, one a case")

(defun judge-spv-prepare ()
  (setq *judge-spv-words* (grvspv-compile))
  (cond ((= *judge-spv-words* 0)
         (format t "SPIR-V: the graph is refused, reason ~D, kind ~A~%" *grvspv-why*
                 (or (first (nth (- *grvspv-why-kind* 1) (grv-kind-list))) "-"))
         0)
        (t 1)))

(defun judge-spv-file (name kind n word)
  "the file of the case NAME and KIND: N dwords, (WORD i) each"
  (with-open-file (s (format nil "~A/~A.~A" (symbol-value '*grvspv-dir*) name kind)
                     :direction :output :element-type '(unsigned-byte 8) :if-exists :supersede)
    (dotimes (i n)
      (let ((v (funcall word i)))
        (dotimes (b 4) (write-byte (ldb (byte 8 (* 8 b)) v) s))))))

(defun judge-spv-line (judge state y w words)
  "line Y of STATE kept, its pixels by today's code in *JUDGE-LINE* -> 1"
  (let ((name (format nil "~A.s~D.y~D.~D" judge state y *judge-spv-cases*)))
    (judge-spv-file name "spv" *judge-spv-words* (lambda (i) (aref *gs-words* i)))
    (judge-spv-file name "in" (judge-buffer-dwords) #'judge-buffer-dword)
    (judge-spv-file name "want" *judge-block*
                    (lambda (i)
                      (let ((k (- (logand i 255) 128)))
                        (if (< -1 k words) (aref *judge-line* (+ (* +judge-width+ k) (ash i -8))) 0))))
    (judge-spv-file name "u0" 16 (lambda (i) (if (= i 0) y 0)))
    (judge-spv-file name "u1" 4 (lambda (i) (declare (ignore i)) 0))
    ;; the slot 32, that is the words 128 to 131, bit for bit: ABS -1
    (setq *judge-spv-list* (concatenate 'string *judge-spv-list* (format nil "~A ~D 1 -1 0~%" name w)))
    (with-open-file (s (format nil "~A/cases" (symbol-value '*grvspv-dir*)) :direction :output :if-exists :supersede)
      (write-string *judge-spv-list* s))
    (setq *judge-spv-cases* (+ *judge-spv-cases* 1))
    1))

(define-judge-host "SPIR-V" :stage 2 :group 6 :prepare judge-spv-prepare :line judge-spv-line :later t)
