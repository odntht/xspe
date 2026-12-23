;;;; devsweep.lisp - each register of a device, from its DEFDEVREG table: at reset, after ones and zeros, a lane at a time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (sweep-device NAME (reset-form ...) &key skip)
;;;;
;;;; For every register, and for every word of the window with none, from a fresh reset each time: what it reads, what it
;;;; reads after all ones and then all zeros are written, and, for a device with lanes, after ones in each byte alone. A write
;;;; that changes what another offset reads says so. SKIP names registers whose write starts more than a sweep can wait for.
;;;; Then a register whose read is taken to change nothing (no :READ-ACTS) is read three times: its value and every other
;;;; register stay as they were, or the line says "A READ CHANGES", with the offsets.

(in-package :core)

(defun sweep-one (label read write reset words at lanes acting)
  "ACTING: the words whose read acts, which a look at the others leaves alone"
  (let ((before (make-array words)))
    (labels ((look () (dotimes (k words) (unless (member k acting) (setf (aref before k) (funcall read (* 4 k))))))
             (others () (dotimes (k words)
                          (unless (or (= k at) (member k acting))
                            (let ((now (funcall read (* 4 k))))
                              (unless (= now (aref before k)) (format t " [~2,'0X ~8,'0X]" (* 4 k) now))))))
             (try (name word mask)
               (look)
               (if lanes (funcall write (* 4 at) word mask) (funcall write (* 4 at) word))
               (format t ", ~A ~8,'0X" name (funcall read (* 4 at)))
               (others)))
      (funcall reset)
      (format t "~A ~2,'0X: ~8,'0X" label (* 4 at) (funcall read (* 4 at)))
      (try "ones" #xFFFFFFFF #xFFFFFFFF)
      (try "zeros" 0 #xFFFFFFFF)
      (unless (member at acting)
        (funcall reset) (if lanes (funcall write (* 4 at) #xFFFFFFFF #xFFFFFFFF) (funcall write (* 4 at) #xFFFFFFFF))
        (look)
        (dotimes (n 3) (funcall read (* 4 at)))
        (dotimes (k words)
          (unless (or (member k acting) (= (aref before k) (funcall read (* 4 k))))
            (format t ", A READ CHANGES ~2,'0X" (* 4 k)))))
      (when lanes
        (dotimes (b 4) (funcall reset) (try (format nil "byte ~D" b) #xFFFFFFFF (ash #xFF (* 8 b)))))
      (terpri))))

(defmacro sweep-device (name reset &key skip)
  (let* ((d (device-entry name)) (words (ash (getf (cdr d) :size) -2)) (lanes (getf (cdr d) :lanes))
         (acting (loop for at below words when (devreg-read-changes-p name (* 4 at)) collect at))
         (read (device-symbol name "~A-READ" (first d))) (write (device-symbol name "~A-WRITE" (first d))))
    `(progn
       ,@(loop for at below words
               for r = (find-if (lambda (r) (member (* 4 at) (reg-offsets r))) (device-registers name))
               unless (and r (member (getf r :name) skip :test #'same-name-p))
                 collect `(sweep-one ,(format nil "~(~A ~:[none~;~:*~A~]~)" (first d) (and r (getf r :name)))
                                     #',read #',write (lambda () ,@reset) 
                                     ,words ,at ,(and lanes t) ',acting)))))
