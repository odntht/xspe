;;;; ebcdic.lisp - EBCDIC code pages 037 and 1047 to Latin-1 and back (src/lib/ebcdic.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each table is the other's inverse, and characters from [CP037] stand where the code page has them. IBM-1047, the
;;;; code page of z/OS's C compilers, is 037 with three pairs of bytes exchanged: 5F and B0, AD and BA, BB and BD. The
;;;; test names what each of the six is in the two.

(in-package :lib)

(defmacro each (n bytes form)
  "FORM for each of the literal BYTES as N"
  `(progn ,@(mapcar (lambda (b) (subst b n form)) bytes)))

(defun main ()
  (let ((wrong 0))
    (declare (type u32 wrong))
    (dotimes (i 256)
      (unless (= (latin1-ebcdic (ebcdic-latin1 i)) i) (setq wrong (+ wrong 1)))
      (unless (= (ebcdic-latin1 (latin1-ebcdic i)) i) (setq wrong (+ wrong 1))))
    (say 0 "there and back: " (udec wrong) " of 512 wrong"))
  (each c (#x00 #x0A #x20 #x24 #x30 #x39 #x41 #x49 #x4A #x52 #x53 #x5A #x61 #x7A #x7C #xA2)
    (say 0 "Latin-1 " (hex c 2) " is " (hex (latin1-ebcdic c) 2)))
  (each b (#x5F #xB0 #xAD #xBA #xBB #xBD)
    (say 0 (hex b 2) " is Latin-1 " (hex (ebcdic-latin1 b) 2) " in 037, " (hex (ebcdic1047-latin1 b) 2) " in 1047"))
  (let ((wrong 0) (differ 0))
    (declare (type u32 wrong differ))
    (dotimes (i 256)
      (unless (= (latin1-ebcdic1047 (ebcdic1047-latin1 i)) i) (setq wrong (+ wrong 1)))
      (unless (= (ebcdic1047-latin1 i) (ebcdic-latin1 i)) (setq differ (+ differ 1))))
    (say 0 "1047 there and back: " (udec wrong) " of 256 wrong; " (udec differ) " bytes are not 037's"))
  nil)

(define-entry ebcdic-main "main" () (main))
