;;;; lutcover.lisp - a graph of bitwise operations covered with tables of up to three inputs, the fewest by price.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A host form that computes any bitwise function of three registers, its table an immediate (x86's VPTERNLOGD), or
;;;; one such function (A64's BSL, EOR3, BCAX), takes the place of a cone of plain operations: a set of nodes of
;;;; the plan that ends in one node and reads at most three values from outside. Which cones to take is the mapping of
;;;; a circuit onto lookup tables: every node's cones are listed by its CUTS (the values it may read, each input
;;;; itself or one of the input's own cuts), each cut's table worked out, and each node keeps the cut of least price,
;;;; its inputs' prices shared among their readers. A node that two cones hold is computed in both, so a value with
;;;; several readers is no wall. The readers are counted again on the graph taken, and the prices with them, a few
;;;; times over; the cheapest graph met is the answer, and the plain one when none is cheaper.
;;;;
;;;; Nothing is left to prove: a table is the function itself on every value of its three bits, and each bit of a
;;;; register is one such value. No host is named; the caller gives the tables of its forms and their prices.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defparameter *lut-patterns* '(#xF0 #xCC #xAA)
    "the eight values of three inputs, the first the highest bit of their number: an input is this byte, and what is
     computed from the three is the table's own byte")

  (defun lut-apply (table xs &optional (mask 255))
    "the bitwise function TABLE of the values XS, on the bits of MASK: bit R of TABLE is the result where the inputs'
     bits make the number R, the first input the highest"
    (let ((n (length xs)) (out 0))
      (dotimes (row (ash 1 n) out)
        (when (logbitp row table)
          (let ((m mask))
            (loop for x in xs for i from (1- n) downto 0
                  do (setq m (logand m (if (logbitp i row) x (logxor x mask)))))
            (setq out (logior out m)))))))

  (defun lut-table-of (fn n)
    "the table of FN, a function of N values of 128 bits, when each bit of its result is one function of that bit of
     each value: read off values all 0 or all 1, and held against others; nil when it is no such function"
    (let ((ones (1- (ash 1 128))) (table 0))
      (dotimes (row (ash 1 n))
        (let ((v (apply fn (loop for i from (1- n) downto 0 collect (if (logbitp i row) ones 0)))))
          (cond ((eql v ones) (setq table (logior table (ash 1 row)))) ((not (eql v 0)) (return-from lut-table-of nil)))))
      (let ((x #x9E3779B97F4A7C15F39CC0605CEDC834))
        (dotimes (k 6 table)
          (let ((xs (loop repeat n collect (setq x (logand ones (logxor (ash x -7) (* x 6364136223846793005) 11400714819323198485))))))
            (unless (eql (apply fn xs) (lut-apply table xs ones)) (return nil)))))))

  (defun lut-operands (xs leaves)
    "the byte of each of XS, nodes of LEAVES or :ZERO and :ONES, as LEAVES' places give it (*LUT-PATTERNS*)"
    (mapcar (lambda (x) (case x (:zero 0) (:ones 255) (t (nth (position x leaves) *lut-patterns*)))) xs))

  (defun lut-cuts (kids table cuts)
    "((leaves . table) ...): the cuts of at most three leaves of a node that computes TABLE of KIDS, CUTS each node's:
     a leaf that the function does not read is left out, and so is a cut whose leaves hold all of another's"
    (let ((picks (list nil)) (out nil))
      (dolist (x (reverse kids))
        (let ((opts (if (keywordp x) (list x) (cons (cons (list x) :self) (svref cuts x)))))
          (setq picks (loop for o in opts append
                        (loop for p in picks
                              for u = (remove-duplicates (append (if (consp o) (car o) nil) (car p)))
                              when (<= (length u) 3) collect (cons u (cons o (cdr p))))))))
      (dolist (p picks)
        (let* ((leaves (sort (copy-list (car p)) #'<))
               (f (lut-apply table (loop for o in (cdr p) for x in kids
                                         collect (cond ((keywordp o) (first (lut-operands (list o) nil)))
                                                       ((eq (cdr o) :self) (first (lut-operands (list x) leaves)))
                                                       (t (lut-apply-cut o leaves))))))
               (read (loop for x in leaves for m in *lut-patterns* for by in '(-4 -2 -1)
                           unless (= (ash (logand f m) by) (logand f (logxor m 255))) collect x))
               (cut (cons read (if (equal read leaves) f (lut-reorder f leaves read)))))
          (unless (some (lambda (c) (subsetp (car c) read)) out)
            (setq out (cons cut (remove-if (lambda (c) (subsetp read (car c))) out))))))
      (sort out #'< :key (lambda (c) (length (car c))))))

  (defun lut-apply-cut (cut leaves)
    "the byte of CUT's function where LEAVES, which hold its own, are the inputs"
    ;; a cut's table is over three places: those past its leaves are never read
    (lut-apply (cdr cut) (let ((b (lut-operands (car cut) leaves))) (append b (make-list (- 3 (length b)) :initial-element 0)))))

  (defun lut-reorder (f from to)
    "F, a table over FROM, as the table over TO, some of FROM that hold every one F reads"
    (let ((out 0))
      (dotimes (row 8 out)
        (let ((r (loop for x in from for i in '(2 1 0)
                       for at = (position x to)
                       sum (if (and at (logbitp (- 2 at) row)) (ash 1 i) 0))))
          (when (logbitp r f) (setq out (logior out (ash 1 row))))))))

  (defun lut-in-order (table leaves xs)
    "TABLE, over LEAVES, as the table over the three places XS, each of LEAVES in one of them at least"
    (let ((out 0))
      (dotimes (row 8 out)
        (let ((bits (loop for x in leaves collect (if (logbitp (- 2 (position x xs)) row) 255 0))))
          (when (logbitp 0 (lut-apply table (append bits (make-list (- 3 (length bits)) :initial-element 0))))
            (setq out (logior out (ash 1 row))))))))

  (defun lut-readers (choice kids tables roots)
    "the vector: node -> how many of ROOTS and of the nodes that CHOICE computes read it"
    (let* ((n (length kids)) (readers (make-array n :initial-element 0)))
      (dolist (r roots) (incf (svref readers r)))
      (loop for i from (1- n) downto 0
            do (when (> (svref readers i) 0)
                 (dolist (x (if (svref tables i) (car (svref choice i)) (svref kids i)))
                   (unless (keywordp x) (incf (svref readers x))))))
      readers))

  (defun lut-cover (kids tables roots price)
    "the cheapest cover found: -> (values choice cost plain-cost), CHOICE a vector: node -> its (leaves . table), or nil
     where NODE is no bitwise operation or is not computed. KIDS: node -> what it reads, nodes (each below it) or
     :ZERO and :ONES; TABLES: node -> its table over KIDS, or nil for any other form or a leaf; ROOTS: the nodes to
     compute; PRICE (node leaves table readers) -> what a bitwise node costs so, READERS a function: node -> how
     many read it. The other forms cost what they cost in every cover, so they are not counted"
    (let* ((n (length kids)) (cuts (make-array n :initial-element nil)) (est (make-array n :initial-element 0.0d0))
           (best nil) (best-cost nil) (plain nil))
      (dotimes (i n)
        (when (svref tables i) (setf (svref cuts i) (lut-cuts (svref kids i) (svref tables i) cuts))))
      (labels ((run (choice)
                 ;; what CHOICE computes: -> the readers of each node, its cost
                 (let ((readers (lut-readers choice kids tables roots)) (cost 0))
                   (dotimes (i n)
                     (when (and (svref tables i) (> (svref readers i) 0))
                       (incf cost (funcall price i (car (svref choice i)) (cdr (svref choice i)) (lambda (x) (svref readers x))))))
                   (when (or (null best-cost) (< cost best-cost)) (setq best choice best-cost cost))
                   (values readers cost))))
        ;; the plain operations first: the cost to beat, and the first count of readers
        (multiple-value-bind (readers cost)
            (run (let ((v (make-array n :initial-element nil)))
                   (dotimes (i n v)
                     (when (svref tables i)
                       (let ((own (remove-duplicates (remove-if #'keywordp (svref kids i)))))
                         (setf (svref v i) (cons own (lut-apply (svref tables i) (lut-operands (svref kids i) own)))))))))
          (setq plain cost)
          (dotimes (i n) (setf (svref est i) (float (max 1 (svref readers i)) 1.0d0))))
        (dotimes (round 8)
          (let ((flow (make-array n :initial-element 0.0d0)) (choice (make-array n :initial-element nil)))
            (dotimes (i n)
              (flet ((share (leaves) (loop for x in leaves unless (keywordp x) sum (/ (svref flow x) (svref est x)))))
                (if (svref tables i)
                    (let ((c nil))
                      (dolist (cut (svref cuts i))
                        (let ((v (+ (funcall price i (car cut) (cdr cut) (lambda (x) (svref est x))) (share (car cut)))))
                          (when (or (null c) (< v (- c 1.0d-9))) (setf c v (svref choice i) cut))))
                      (setf (svref flow i) c))
                    (setf (svref flow i) (float (share (svref kids i)) 1.0d0)))))
            (let ((readers (run choice)))
              (dotimes (i n) (setf (svref est i) (max 1.0d0 (/ (+ (svref est i) (* 2 (svref readers i))) 3.0d0)))))))
        (let ((readers (run best)))
          (dotimes (i n) (unless (> (svref readers i) 0) (setf (svref best i) nil))))
        (values best best-cost plain)))))
