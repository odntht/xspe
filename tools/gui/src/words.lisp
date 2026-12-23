;;;; words.lisp - a line put together from parts, and what the end of a game's name says.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :gui.xmb)

;;; ---- the words ---------------------------------------------------------------------------

(declaim (type u32 *line* *line-n*))
(defparameter *line* 0)                 ; a line put together from parts, SLOT-SIZE bytes at most
(defparameter *line-n* 0)

(defun add-code (c)
  "the character C (below U+10000) at the line's end, as UTF-8"
  (declare (type u32 c))
  (when (< (+ *line-n* 4) slot-size)
    (macrolet ((put (v) `(progn (mem-write 8 (+ *line* *line-n*) ,v) (setq *line-n* (+ *line-n* 1)))))
      (cond ((< c #x80) (put c))
            ((< c #x800) (put (logior #xC0 (ash c -6))) (put (logior #x80 (logand c 63))))
            (t (put (logior #xE0 (logand 15 (ash c -12)))) (put (logior #x80 (logand (ash c -6) 63)))
               (put (logior #x80 (logand c 63)))))))
  nil)

(defun add-bytes (at n upper)
  "N bytes at AT; UPPER 1: a to z as capitals"
  (declare (type u32 at n upper))
  (dotimes (i (min n (- slot-size (min slot-size (+ *line-n* 1)))))
    (let ((c (mem-read 8 (+ at i))))
      (mem-write 8 (+ *line* *line-n*) (if (and (= upper 1) (>= c 97) (<= c 122)) (- c 32) c))
      (setq *line-n* (+ *line-n* 1))))
  nil)

(defun add-text (at)
  (declare (type u32 at))
  (add-bytes at (cstr-len at slot-size) 0))

(defun add-number (v)
  (declare (type u32 v))
  (let ((unit 1))
    (declare (type u32 unit))
    (loop while (>= (floor v unit) 10) do (setq unit (* unit 10)))
    (loop while (> unit 0) do (add-code (+ 48 (mod (floor v unit) 10))) (setq unit (floor unit 10))))
  nil)

(defmacro line-of (&rest parts)
  "a new line of PARTS: a string, (:text AT), (:number V) or (:code C)"
  `(progn (setq *line-n* 0)
          ,@(loop for p in parts
                  collect (cond ((stringp p) `(setq *line-n* (+ *line-n* (put-literal (+ *line* *line-n*) ,p))))
                                ((eq (car p) :text) `(add-text ,(second p)))
                                ((eq (car p) :number) `(add-number ,(second p)))
                                (t `(add-code ,(second p)))))))

(defmacro line-more (text) `(setq *line-n* (+ *line-n* (put-literal (+ *line* *line-n*) ,text))))

(defun ending (p n)
  "where the last point of a file's name is, N for none"
  (declare (type u32 p n))
  (dotimes (i n n)
    (when (= 46 (mem-read 8 (+ p (- n i 1)))) (return (- n i 1)))))

(defconstant kind-disc 0)
(defconstant kind-package 1)
(defconstant kind-cartridge 2)
(defconstant kind-program 3)

(defun kind-of (ui p n)
  "a game's kind, by the ending P of N bytes"
  (declare (type xmb ui) (type u32 p n))
  (dotimes (j format-count kind-program)
    (let ((e (slot-address ui (+ 672 j))))
      (when (and (= n (cstr-len e slot-size)) (bytes-equal-ci e p n)) (return (aref *format-kinds* j))))))
