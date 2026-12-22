;;;; cards.lisp - the PS1's memory card files (ps1_cards): what --cards makes of each file it finds, and when it writes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host's files are this file's. Each line is what CARD-OPEN answers (0 the run goes on, -2 nothing is run), the
;;;; file after it (its bytes, the first two, byte 5) and how many times one was written. A file shorter than a card is
;;;; somebody's, cut short: it is refused and stays, as is one of more than 1 MiB. What a longer one has after the card
;;;; stays in it. Then a change of two frames: nothing is written before the vertical blank, one whole card at it, and
;;;; nothing at the next; and one in the card with a note, which is in the file after it.

(in-package :sys.ps1)

(defvar *t-file* nil)                   ; the card's bytes; nil: there is none
(defvar *t-new* nil)                    ; those of the file being written beside it
(defvar *t-writes* 0)
(defvar *t-at* 0)                       ; where the next read starts
(setf (symbol-function 'lib::host-fs-mkdir) (lambda (p l) (declare (ignore p l)) 0)
      (symbol-function 'lib::host-fs-open) (lambda (p l f)
        (declare (ignore p l))
        (setq *t-at* 0)
        (if (= f 0) (if *t-file* 3 -1) 4))
      (symbol-function 'lib::host-fs-seek) (lambda (h off whence) (declare (ignore h whence)) (setq *t-at* off))
      (symbol-function 'lib::host-fs-close) (lambda (h) (declare (ignore h)) 0)
      (symbol-function 'lib::host-fs-size) (lambda (h) (declare (ignore h)) (length *t-file*))
      (symbol-function 'lib::host-fs-read)
      (lambda (h ea n)
        (declare (ignore h))
        (let ((m (min n (- (length *t-file*) *t-at*))))
          (dotimes (i m) (mem-write 8 (+ ea i) (aref *t-file* (+ *t-at* i))))
          (setq *t-at* (+ *t-at* m))
          m))
      (symbol-function 'lib::host-fs-write)
      (lambda (h ea n)
        (declare (ignore h))
        (setq *t-new* (make-array n :element-type '(unsigned-byte 8)))
        (dotimes (i n n) (setf (aref *t-new* i) (mem-read 8 (+ ea i)))))
      (symbol-function 'lib::host-fs-replace)
      (lambda (p l q m) (declare (ignore p l q m)) (setq *t-file* *t-new* *t-writes* (+ *t-writes* 1)) 0))

(defun t-line (what r)
  (format t "~A: ~D, file of ~D bytes ~{~2,'0X~^ ~}, written ~D times~%" what r (length *t-file*)
          (if (> (length *t-file*) 5) (list (aref *t-file* 0) (aref *t-file* 1) (aref *t-file* 5)) nil) *t-writes*))

(setq *fmt-verbose* 0)
(loop for (what size) in '(("no file" nil) ("a card" 131072) ("a card with a note of 128 bytes" 131200)
                           ("a card cut short" 8192) ("an empty file" 0) ("1 MiB and a byte" 1048577))
      do (setq *t-file* (and size (make-array size :element-type '(unsigned-byte 8) :initial-element #x5A)) *t-writes* 0)
         (t-line what (card-open 0)))

(setq *t-file* (make-array card-bytes :element-type '(unsigned-byte 8) :initial-element #x5A) *t-writes* 0)
(t-line "a card again" (card-open 0))
(format t "in the card: ~2,'0X~%" (aref *card-data* 5))
(setf (aref *card-data* 5) #xC3 (aref *card-data* 200) #xC3)
(card-save-frame 0 0)
(card-save-frame 0 1)
(t-line "two frames changed" 0)
(card-flush)
(t-line "the vertical blank" 0)
(card-flush)
(t-line "the next" 0)

(setq *t-file* (make-array 131200 :element-type '(unsigned-byte 8) :initial-element #x5A) *t-writes* 0)
(dotimes (i 128) (setf (aref *t-file* (+ card-bytes i)) (+ 1 i)))
(t-line "a card with a note again" (card-open 0))
(setf (aref *card-data* 5) #xC3)
(card-save-frame 0 0)
(card-flush)
(t-line "changed" 0)
(format t "its note: ~D of 128 bytes as they were~%"
        (loop for i below 128
              count (and (> (length *t-file*) (+ card-bytes i)) (= (aref *t-file* (+ card-bytes i)) (+ 1 i)))))
