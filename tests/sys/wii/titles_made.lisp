;;;; titles_made.lisp - titles made up for the tests of titles.lisp and flash_image.lisp: metadata, tickets, contents and keys.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The layouts are [DOLPHIN]'s (IOS/ES/Formats.h). The contents are encrypted with the kit's own AES, so the tests hold the
;;;; layouts and the chain (common key, title key, content) and not the cipher, which tests/core has.

(in-package :sys.gc)

(defun octets (n v) (loop for i from (- n 1) downto 0 collect (ldb (byte 8 (* 8 i)) v)))
(defun zeros (n) (loop repeat n collect 0))
(defun file (path &rest parts) (lib::ref-host-file-put path (apply #'append parts)))
(defun put (ea octets) (loop for o in octets for i from 0 do (mem-write 8 (+ ea i) o)))
(defun get-octets (ea n) (loop for i below n collect (mem-read 8 (+ ea i))))

(defvar *b* (stage-alloc #x20000))
(defvar *made-up-common* (loop for i below 16 collect (logxor #xA5 (* 7 i))))
(defvar *made-up-title-key* (loop for i below 16 collect (+ 16 (* 3 i))))

(defun crypt (key iv octets)
  "OCTETS, filled up to a block with zeros, encrypted"
  (let ((k (make-array 16 :element-type 'u8 :initial-contents key)) (n (* 16 (ceiling (length octets) 16))))
    (put *b* iv)
    (put (+ *b* 16) (append octets (zeros (- n (length octets)))))
    (aes-set-key-table k 0 128)
    (aes-set-iv *b*)
    (aes-cbc-encrypt (+ *b* 16) n)
    (get-octets (+ *b* 16) n)))

(defun sum (octets)
  (put *b* octets)
  (sha1-start)
  (sha1-guest *b* (length octets))
  (sha1-finish-guest (+ *b* #x18000))
  (get-octets (+ *b* #x18000) 20))

(defun tmd (id version contents &optional (kind #x10001))
  "a TMD: each of CONTENTS is (number index kind octets); KIND its signature's"
  (append (octets 4 kind) (zeros #x188) (octets 8 id) (zeros (- #x1DC #x194)) (octets 2 version) (octets 2 (length contents)) (octets 2 0)
          (zeros 2)
          (loop for (n index kind data) in contents
                append (append (octets 4 n) (octets 2 index) (octets 2 kind) (octets 8 (length data)) (sum data)))))

(defun ticket (id &optional (which 0) (kind #x10001) (console 0) (key *made-up-title-key*))
  "a ticket for the title ID with KEY in it: under the common key WHICH, for the console CONSOLE (0: any), KIND its signature's"
  (append (octets 4 kind) (zeros #x1BB) (crypt *made-up-common* (append (octets 8 id) (zeros 8)) key) (zeros (- #x1D8 #x1CF))
          (octets 4 console) (octets 8 id) (zeros (- #x1F1 #x1E4)) (list which) (zeros (- #x2A4 #x1F2))))

(defun sent (index data) (crypt *made-up-title-key* (append (octets 2 index) (zeros 14)) data))

(defun use-made-up-common-key ()
  (dotimes (i 16) (setf (aref *wii-common-key* i) (nth i *made-up-common*)))
  (setq *wii-key-read* 1))

(defun open-titles (path)
  (put *b* (map 'list #'char-code path))
  (titles-open *b* (length path)))
