;;;; codemap.lisp - where a unit's code comes from when it runs, and what a line of it costs there
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One more byte of code costs what the memory costs that it is read from, and that depends on how much code runs
;;;; together (the working set), not on the instruction. A map says it for one unit, as the levels that hold code, the
;;;; nearest first:
;;;;
;;;;   (defcodemap cell-ppu
;;;;     :of cell-ppu                                              the cost table its names are properties of
;;;;     :levels ((:l1i :size :l1i-size :line :cache-line)
;;;;              (:l2 :size :l2-size :line :cache-line :latency :l2-hit-cycles)
;;;;              (:memory :size :xdr-bytes :line :cache-line :latency :xdr-miss-cycles))
;;;;     :ahead nil                                                does it fetch the lines ahead of the code?
;;;;     :source "...")
;;;;
;;;; A number is given as the name of a property of the unit's table (DEFCOSTMODEL), so that no fact stands twice, or
;;;; as it is where no table has it (the host's sizes, which the build reads from the system). :LATENCY is cycles for a
;;;; line, :RATE bytes a cycle. A unit that fetches ahead waits for a line's bytes over the rate; one that does not
;;;; waits for the latency. The last level may have no :SIZE: it holds all the rest. :LIMIT t on it: code beyond its
;;;; size does not fit at all (an SPU's local store).
;;;;
;;;; The host's own map is the unit HOST-CODE, of the fastest cluster of its cores: the build reads its sizes and lines
;;;; from the system (cmake/cputopo.cmake, <build>/gen/cputopo.lisp).
;;;;
;;;; A fact nobody has given is no default: CODE-LINE-PRICE then gives no price and says which one is missing.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(defcodemap code-map code-level code-line-price code-byte-price))

  (defvar *code-maps* nil "((unit :levels ((name :size n :line n :latency n :rate n :limit b) ...) :ahead b :source s) ...)")

  (defun code-map-read (of levels source)
    "-> LEVELS with their numbers, each name in them replaced by that property of the cost table OF, and nil; or nil and
     what is wrong with the map"
    (let ((props (and of (costm-props (find-cost-model of)))) (below 0) (out nil) (last (car (last levels))))
      (unless levels (return-from code-map-read (values nil "it has no level")))
      (unless (and (stringp source) (plusp (length source))) (return-from code-map-read (values nil "it has no :source")))
      (dolist (l levels)
        (let ((name (first l)) (size nil))
          (loop for (k v) on (rest l) by #'cddr
                unless (member k '(:size :line :latency :rate :limit))
                  do (return-from code-map-read (values nil (format nil "~S of the level ~S is no fact of a level" k name))))
          (when (and (getf (rest l) :limit) (or (not (eq l last)) (not (getf (rest l) :size))))
            (return-from code-map-read (values nil (format nil "the level ~S is a :limit, and not the last or without a :size" name))))
          (unless (and (getf (rest l) :line) (or (eq l last) (getf (rest l) :size)))
            (return-from code-map-read (values nil (format nil "the level ~S has no :line, or no :size and is not the last" name))))
          (push (cons name
                      (loop for (k v) on (rest l) by #'cddr
                            for n = (if (and (keywordp v) (not (eq k :limit))) (getf props v) v)
                            do (unless (or (eq k :limit) (and (numberp n) (> n 0)))
                                 (return-from code-map-read
                                   (values nil (format nil "~S ~S of the level ~S is ~S, no number above 0" k v name n))))
                               (when (eq k :size) (setq size n))
                            append (list k n)))
                out)
          (when size
            (when (<= size below)
              (return-from code-map-read (values nil (format nil "the level ~S has ~D bytes, the one before it ~D" name size below))))
            (setq below size))))
      (values (nreverse out) nil)))

  (defun register-code-map (unit of levels ahead source)
    (multiple-value-bind (levels problem) (code-map-read of levels source)
      (when problem (error "DEFCODEMAP ~(~A~): ~A" unit problem))
      (setq *code-maps* (cons (list unit :levels levels :ahead (and ahead t) :source source)
                              (remove unit *code-maps* :key #'car :test #'same-name-p)))
      unit))

  (defun code-map (unit)
    (or (cdr (assoc unit *code-maps* :test #'same-name-p))
        (error "no map of where the code of ~(~A~) comes from (DEFCODEMAP); there are ~{~(~A~)~^, ~}" unit (mapcar #'car *code-maps*))))

  (defun code-level (unit working-set)
    "the level that code of WORKING-SET bytes runs from on UNIT: the first that holds it all, the last where none does;
     nil where the last is a limit and it does not fit"
    (let* ((levels (getf (code-map unit) :levels)) (last (car (last levels))))
      (or (find-if (lambda (l) (or (null (getf (cdr l) :size)) (<= working-set (getf (cdr l) :size)))) levels)
          (and (not (getf (cdr last) :limit)) last))))

  (defun code-line-price (unit working-set)
    "the cycles UNIT waits for a line of code that is not in its first level, where WORKING-SET bytes of code run
     together: 0 where the first level holds them all. nil where there is no price, and why: :does-not-fit, or the name
     of the level and the fact that nobody has given"
    (let* ((map (code-map unit)) (level (code-level unit working-set)) (p (cdr level)))
      (cond ((null level) (values nil :does-not-fit))
            ((eq level (first (getf map :levels))) 0)
            ((getf map :ahead) (if (getf p :rate) (/ (float (getf p :line)) (getf p :rate)) (values nil (list (first level) :rate))))
            (t (or (getf p :latency) (values nil (list (first level) :latency)))))))

  (defun code-byte-price (unit working-set)
    "CODE-LINE-PRICE for one byte more of code that runs once in each pass of the working set"
    (multiple-value-bind (price why) (code-line-price unit working-set)
      (if price (/ (float price) (getf (cdr (code-level unit working-set)) :line)) (values nil why)))))

(defmacro defcodemap (unit &key of levels ahead source)
  "where the code of UNIT comes from when it runs (above)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-code-map ',unit ',of ',levels ',ahead ',source)))
