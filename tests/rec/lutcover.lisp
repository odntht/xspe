;;;; lutcover.lisp - src/rec/lutcover.lisp: graphs of bitwise operations covered with tables of three inputs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No host is read. First one graph by hand, a value chosen among four by three masks (as a byte permute with
;;;; constants for some controls is written): seven operations, two tables. Then random graphs, with shared values,
;;;; constants of all ones and zeros, three-input operations and several roots: what the cover computes is held
;;;; against the graph on random values of 128 bits, and it costs no more. Last, the table of a function read from the
;;;; function, and none for a sum.

(in-package :rec)

(defun lct-value (kids tables leaves choice)
  "the vector of what each node computes: by its own operation, or by CHOICE's table of the leaves it names"
  (let* ((n (length kids)) (v (make-array n :initial-element nil)) (ones (1- (ash 1 128))))
    (flet ((at (x) (case x (:zero 0) (:ones ones) (t (svref v x)))))
      (dotimes (i n v)
        (setf (svref v i)
              (cond ((null (svref tables i)) (svref leaves i))
                    ((null choice) (lut-apply (svref tables i) (mapcar #'at (svref kids i)) ones))
                    ((null (svref choice i)) nil)
                    (t (let ((xs (mapcar #'at (car (svref choice i)))))
                         (lut-apply (cdr (svref choice i)) (append xs (make-list (- 3 (length xs)) :initial-element 0)) ones)))))))))

(defun lct-price (i leaves table readers)
  (declare (ignore i readers))
  (if (or (null leaves) (and (null (cdr leaves)) (= table #xF0))) 0 1))

;; nodes 0 to 4: the value, three masks, a constant; and (1000), or (1110), and-not of the first (0010)
(let ((kids (vector nil nil nil nil nil '(1 0) '(4 1) '(5 6) '(2 7) '(:ones 2) '(8 9) '(3 10)))
      (tables (vector nil nil nil nil nil #b0010 #b1000 #b1110 #b0010 #b1000 #b1110 #b0010)))
  (multiple-value-bind (choice cost plain) (lut-cover kids tables '(11) #'lct-price)
    (format t "four values by three masks: ~D operations, ~D tables: ~S~%" plain cost
            (loop for c across choice for i from 0 when c collect (list i c)))))

(let ((state 20261222) (graphs 300) (wrong 0) (plain-sum 0) (sum 0) (dearer 0))
  (flet ((r (n) (setq state (mod (+ (* state 1103515245) 12345) 2147483648)) (mod (ash state -8) n)))
    (dotimes (g graphs)
      (let* ((nl (+ 5 (r 8))) (n (+ nl 3 (r 40)))
             (kids (make-array n :initial-element nil)) (tables (make-array n :initial-element nil)) (leaves (make-array n :initial-element nil)))
        (dotimes (i nl) (setf (svref leaves i) (loop for k below 5 sum (ash (r 4194304) (* 22 k)))))
        (loop for i from nl below n
              do (let ((three (= (r 8) 0)))
                   (setf (svref kids i) (loop repeat (if three 3 2)
                                              collect (case (r 40) (0 :zero) (1 :ones) (t (if (= (r 2) 0) (r i) (max 0 (- i 1 (r (min i 6))))))))
                         (svref tables i) (if three (r 256) (nth (r 5) '(#b1000 #b1110 #b0110 #b0010 #b0111))))))
        (let ((roots (cons (1- n) (loop repeat (r 3) collect (+ nl (r (- n nl)))))))
          (multiple-value-bind (choice cost plain) (lut-cover kids tables roots #'lct-price)
            (let ((want (lct-value kids tables leaves nil)) (got (lct-value kids tables leaves choice)))
              (incf plain-sum plain) (incf sum cost)
              (when (> cost plain) (incf dearer))
              (dolist (x roots) (unless (eql (svref want x) (svref got x)) (incf wrong)))))))))
  (format t "~D random graphs: ~D roots wrong, ~D dearer than the plain operations; ~D operations, ~D tables~%"
          graphs wrong dearer plain-sum sum))

(format t "tables read from functions: and ~S, a choice ~S, a sum ~S~%"
        (lut-table-of (lambda (a b) (logand a b)) 2)
        (lut-table-of (lambda (a b c) (logior (logand a b) (logand (logxor a (1- (ash 1 128))) c))) 3)
        (lut-table-of (lambda (a b) (logand (+ a b) (1- (ash 1 128)))) 2))
