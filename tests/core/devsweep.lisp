;;;; devsweep.lisp - each register of a device, from its DEFDEVREG table: at reset, after ones and zeros, a lane at a time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (sweep-device NAME (reset-form ...) &key skip)
;;;;
;;;; For every register, and for every word of the window with none, from a fresh reset each time: what it reads, what it
;;;; reads after all ones and then all zeros are written, and, for a device with lanes, after ones in each byte alone. A write
;;;; that changes what another offset reads says so. SKIP names registers whose write starts more than a sweep can wait for.

(in-package :core)

(defun sweep-one (label read write reset words at lanes)
  (let ((before (make-array words)))
    (labels ((look () (dotimes (k words) (setf (aref before k) (funcall read (* 4 k)))))
             (others () (loop for k below words for now = (funcall read (* 4 k))
                              unless (or (= k at) (= now (aref before k)))
                                do (format t " [~2,'0X ~8,'0X]" (* 4 k) now)))
             (try (name word mask)
               (look)
               (if lanes (funcall write (* 4 at) word mask) (funcall write (* 4 at) word))
               (format t ", ~A ~8,'0X" name (funcall read (* 4 at)))
               (others)))
      (funcall reset)
      (format t "~A ~2,'0X: ~8,'0X" label (* 4 at) (funcall read (* 4 at)))
      (try "ones" #xFFFFFFFF #xFFFFFFFF)
      (try "zeros" 0 #xFFFFFFFF)
      (when lanes
        (dotimes (b 4) (funcall reset) (try (format nil "byte ~D" b) #xFFFFFFFF (ash #xFF (* 8 b)))))
      (terpri))))

(defmacro sweep-device (name reset &key skip)
  (let* ((d (device-entry name)) (words (ash (getf (cdr d) :size) -2)) (lanes (getf (cdr d) :lanes))
         (read (device-symbol name "~A-READ" (first d))) (write (device-symbol name "~A-WRITE" (first d))))
    `(progn
       ,@(loop for at below words
               for r = (find-if (lambda (r) (member (* 4 at) (reg-offsets r))) (device-registers name))
               unless (and r (member (getf r :name) skip :test #'same-name-p))
                 collect `(sweep-one ,(format nil "~(~A ~:[none~;~:*~A~]~)" (first d) (and r (getf r :name)))
                                     #',read #',write (lambda () ,@reset) ,words ,at ,(and lanes t))))))
