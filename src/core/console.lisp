;;;; console.lisp - text output for diagnostics and tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(defhost host-write-string ((s string)) nil
  (write-string s) nil)

(defhost host-write-dec ((x (signed-byte 64))) nil
  (format t "~D" x) nil)

(defhost host-write-udec ((x (unsigned-byte 64))) nil
  (format t "~D" x) nil)

;; x in upper-case hexadecimal, zero-padded to at least digits digits
(defhost host-write-hex ((x (unsigned-byte 64)) (digits (unsigned-byte 8))) nil
  (format t "~v,'0X" digits x) nil)

;; write the character of code C to the console (a name or text kept as bytes: the command line's, a
;; disassembler's tables)
(defhost host-write-char ((c (unsigned-byte 32))) nil
  (write-char (code-char c)) nil)

(defhost host-newline () nil
  (terpri) nil)

;; the console's text as the lowering writes it (docs/ctil.md, "Text"): the first N bytes of S, which the
;; lowering made in a buffer on the stack (S is no Lisp string at run time)
(defhost host-write-buf ((s string) (n (unsigned-byte 32))) nil
  (write-string s :end n) nil)

;; a newline unless the console's text (stdout's) ended its line: what a guest printed without one stays apart
;; from the control mode's answer after it (~& and FRESH-LINE)
(defhost host-fresh-line () nil
  (fresh-line)
  nil)

;;; ---- the text of a run of output forms (docs/ctil.md, "Text") ---------------------------------------
;;; The description writes text with the standard forms: FORMAT T with a constant control string,
;;; WRITE-STRING, WRITE-LINE, WRITE-CHAR, PRINC, TERPRI and FRESH-LINE. ECL runs them as they are. ctil lowers
;;; a run of them in a body into one buffer on the stack, sized at build time, with the constant text joined at
;;; build time, and one HOST-WRITE-BUF. The hosts that TEXT-HOSTS names join a run by their reference bodies,
;;; which say what they print in those forms.

(defvar *ctil-text-hosts* nil
  "Host functions whose reference body is their text in the standard output forms: a call of one joins a run
   of output forms (TEXT-HOSTS).")

(defmacro text-hosts (&rest names)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (n ',names) (pushnew n *ctil-text-hosts*))
     nil))

(text-hosts host-write-string host-write-dec host-write-udec host-write-hex host-write-char host-newline)

;; the meaning of ~mincol,padcharR for an integer X: its digits in BASE (2 to 36), upper case, a '-' first when it
;; is negative, padded on the left with the character of code PAD up to MINCOL (the padding before the sign), as
;; FORMAT prints them; written into BUF from AT -> past the last byte. The magnitude is below 2^64: a wider one
;; traps, as its declared type. A macro: each site lowers its own loop, with its base and width constant there (a
;; function would be specialised for each buffer's size). The lowering asks %TEXT-DIRECTIVE for each directive's
;; form, which may be another form of this meaning that the solver found and proved.
(defmacro text-put-int (buf at x base mincol pad)
  (let ((b (gensym "B")) (p (gensym "P")) (v (gensym "V")) (neg (gensym "NEG")) (m (gensym "M"))
        (n (gensym "N")) (q (gensym "Q")) (len (gensym "LEN")) (w (gensym "W")) (e (gensym "E")) (d (gensym "D"))
        (i (gensym "I")) (r (gensym "R")) (pc (gensym "PC")))
    `(let* ((,b ,buf) (,p ,at) (,v ,x) (,r ,base) (,w ,mincol) (,pc ,pad)
            (,neg (minusp ,v))
            (,m (if ,neg (- ,v) ,v))
            (,n 0) (,q ,m))
       (declare (type (unsigned-byte 32) ,p ,r ,w ,n) (type (unsigned-byte 8) ,pc)
                (type (unsigned-byte 64) ,m ,q))
       (loop (setq ,n (1+ ,n) ,q (floor ,q ,r)) (when (zerop ,q) (return)))
       (let ((,len (if ,neg (1+ ,n) ,n)))
         (declare (type (unsigned-byte 32) ,len))
         (loop (when (>= ,len ,w) (return))
               (setf (aref ,b ,p) (%text-code ,pc))
               (setq ,p (1+ ,p) ,w (1- ,w)))
         (when ,neg (setf (aref ,b ,p) (%text-code 45)) (setq ,p (1+ ,p)))
         (let ((,e (+ ,p ,n)))
           (declare (type (unsigned-byte 32) ,e))
           (dotimes (,i ,n)
             (let ((,d (mod ,m ,r)))
               (setf (aref ,b (- ,e ,i 1)) (%text-code (if (< ,d 10) (+ 48 ,d) (+ 55 ,d))))
               (setq ,m (floor ,m ,r))))
           ,e)))))

;; the form that writes one directive of a run (KIND :D :X :O :B, or :R with BASE), X its integer form, into BUF
;; from AT, at lowering: the lowering lowers the form it gives, which gives the index past the text. The meaning
;; now; the solver's search on it is the next step (docs/ctil.md, "Text").
(defun %text-directive (kind x base mincol pad buf at)
  (declare (ignore kind))
  `(text-put-int ,buf ,at ,x ,base ,mincol ,pad))
