;; SPDX-License-Identifier: GPL-3.0-or-later
;; a loop that writes one array by a slot and by a global of its own, four elements apart: eval ends with 100 to 107,
;; then 104 to 107; the C of two arrays, or of one array split as if it were two, with 100 to 103 three times
(in-package :core)
(defstruct gs-buf (bytes (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
                         :type (simple-array (unsigned-byte 8) (32))))
(defvar *gs-o* (make-gs-buf))
(defvar *gs-bytes* (gs-buf-bytes *gs-o*))
(declaim (type gs-buf *gs-o*) (type (simple-array (unsigned-byte 8) (32)) *gs-bytes*))
(define-entry main "main" ()
  (dotimes (i 8) (mem-write 8 (+ #x2000 i) (+ 100 i)))
  (dotimes (i 8)
    (let ((b (mem-read 8 (+ #x2000 i)))) (setf (aref *gs-bytes* i) b (aref (gs-buf-bytes *gs-o*) (+ 4 i)) b)))
  (dotimes (i 12) (host-write-udec (aref (gs-buf-bytes *gs-o*) i)) (host-newline))
  0)
