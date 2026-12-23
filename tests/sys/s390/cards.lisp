;;;; cards.lisp - the System/370's card reader and punch: characters to columns and back, in code pages 037 and 1047.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The test writes a deck of one line of C, which has the six characters in which the two code pages differ or that C
;;;; needs, and a configuration with two readers and two punches: the first of each says nothing of a code page (037),
;;;; the second codepage=1047; a third reader asks for one that is not described, which is said, and has 037. Each
;;;; reader's card goes by a channel program to storage, where its columns are looked at (037: [ is BA, ] BB, ^ B0;
;;;; 1047: AD, BD, 5F), and from there by the punch of the same code page to a file, which must be the deck again.

(in-package :sys.s390)

(declaim (type u32 *fails* *name* *text*))
(defparameter *fails* 0)
(defparameter *name* 0 "a file's name, flat")
(defparameter *text* 0 "a file's bytes, flat")

(defun chk (what got want)
  (declare (type u64 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 2)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 2)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defmacro with-name ((n name) &body body)
  "BODY with the literal NAME at *NAME*, N its length"
  `(let ((,n ,(length name))) (put-literal *name* ,name) ,@body))

(defmacro write-file (name &rest lines)
  "the literal LINES, each ended by LF, as the file NAME"
  (let ((at 0))
    `(progn
       ,@(mapcar (lambda (l)
                   (prog1 `(progn (put-literal (+ *text* ,at) ,l) (mem-write 8 (+ *text* ,(+ at (length l))) 10))
                     (setq at (+ at (length l) 1))))
                 lines)
       (with-name (n ,name)
         (let ((h (host-file-create *name* n)))
           (declare (type s32 h))
           (host-file-write (wrap 32 h) 0 *text* ,at)
           (host-file-close (wrap 32 h)))))))

(defun remove-files ()
  (with-name (n "s390-cards.txt") (host-file-remove *name* n))
  (with-name (n "s390-cards.cnf") (host-file-remove *name* n))
  (with-name (n "s390-cards.037") (host-file-remove *name* n))
  (with-name (n "s390-cards.1047") (host-file-remove *name* n)))

(defun one-ccw (dev cmd)
  "START I/O to DEV of one command CMD on the 80 bytes at 2000 -> the CSW's status, its interruption taken"
  (declare (type u16 dev) (type u8 cmd))
  (mem-write 64 #x1000 (logior (ash cmd 56) (ash #x2000 32) 80) :be)
  (mem-write 32 72 #x1000 :be)
  (css-sio dev 0)
  (css-tio dev)
  (bit-field (mem-read 64 64 :be) 16 16))

(defun column (n) "column N, from 1, of the card at 2000" (declare (type u32 n)) (mem-read 8 (+ #x2000 (- n 1))))

(defun punched-same-p (n)
  "1 when the file whose name's N bytes are at *NAME* is the deck's line again"
  (declare (type u32 n))
  (let* ((h (host-file-open *name* n)) (got (host-file-read (wrap 32 h) 0 *text* 200)) (same 1))
    (declare (type s32 h) (type s64 got) (type u32 same))
    (host-file-close (wrap 32 h))
    (put-literal (+ *text* 512) "int a[2]; a[0] ^= ~1 | b;")
    (unless (= got 26) (setq same 0))
    (dotimes (i 25) (unless (= (mem-read 8 (+ *text* i)) (mem-read 8 (+ *text* 512 i))) (setq same 0)))
    same))

(define-entry main "main" ()
  (host-wmem-reserve 44)
  (setq *name* (stage-alloc 64) *text* (stage-alloc 1024))
  (remove-files)
  (write-file "s390-cards.txt" "int a[2]; a[0] ^= ~1 | b;")
  (write-file "s390-cards.cnf"
              "MAINSIZE 1"
              "000C 3505 s390-cards.txt eof"
              "010C 3505 s390-cards.txt eof codepage=1047"
              "020C 3505 s390-cards.txt eof codepage=500"
              "000D 3525 s390-cards.037 codepage=037"
              "010D 3525 s390-cards.1047 codepage=1047")
  (css-reset)
  (with-name (n "s390-cards.cnf") (chk "configured" (conf-load *name* n) 1))
  (s390-power-on 0)
  (chk "037: a card read" (one-ccw #x00C 2) #x0C00)
  (chk "037: [" (column 6) #xBA) (chk "037: ]" (column 8) #xBB) (chk "037: ^" (column 16) #xB0)
  (chk "037: |" (column 22) #x4F) (chk "037: a blank after the line" (column 80) #x40)
  (chk "037: punched" (one-ccw #x00D 1) #x0C00)
  (chk "1047: a card read" (one-ccw #x10C 2) #x0C00)
  (chk "1047: [" (column 6) #xAD) (chk "1047: ]" (column 8) #xBD) (chk "1047: ^" (column 16) #x5F)
  (chk "1047: |" (column 22) #x4F)
  (chk "1047: punched" (one-ccw #x10D 1) #x0C00)
  (chk "500, refused: a card read" (one-ccw #x20C 2) #x0C00)
  (chk "500, refused: [ in 037" (column 6) #xBA)
  (chk "no card left: unit exception" (logand (one-ccw #x00C 2) #xFF00) #x0D00)
  (with-name (n "s390-cards.037") (chk "037: the punched card is the deck's" (punched-same-p n) 1))
  (with-name (n "s390-cards.1047") (chk "1047: the punched card is the deck's" (punched-same-p n) 1))
  (remove-files)
  (host-write-string "failures: ") (host-write-udec *fails*) (host-newline))

#-ctil (main)
