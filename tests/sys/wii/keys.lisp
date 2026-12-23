;;;; keys.lisp - the Wii's common key from the user's file: both forms of the file, the files that are none, an encrypted disc refused.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every key here is made up. What is printed is whether the key that was read is the one in the file, never the key.
;;;; The encrypted disc is a header and nothing more: that it is refused for want of a key, and not as a broken disc, says
;;;; that nothing past the header was read.

(in-package :sys.gc)

(defun octets (text) (map 'vector #'char-code text))
(defun made-up (n) "N bytes: 11h, 22h and on" (map 'vector (lambda (i) (logand (* 17 (+ i 1)) 255)) (loop for i below n collect i)))
(defun digits (bytes) (format nil "~{~2,'0x~}" (coerce bytes 'list)))

(defun key-now-p () (equalp (coerce *wii-common-key* 'list) (coerce (made-up 16) 'list)))
(defun left-behind-p ()
  "is the key, its bytes or its digits, still in the staging area?"
  (let ((bytes (coerce (made-up 16) 'list)) (text (coerce (octets (digits (made-up 16))) 'list)))
    (loop for at from *stage-top* below (+ *stage-top* 8192)
          thereis (or (loop for b in bytes for i from 0 always (= b (mem-read 8 (+ at i))))
                      (loop for b in text for i from 0 always (= b (mem-read 8 (+ at i))))))))

(defun try (what name content)
  "the file NAME of CONTENT (nil: there is none) given as --keys"
  (when content (ref-host-file-put name content))
  (let* ((top *stage-top*) (path (stage-alloc 32)))
    (dotimes (i (length name)) (mem-write 8 (+ path i) (char-code (char name i))))
    (let ((r (wii-keys-load path (length name))))
      (setq *stage-top* top)
      (format t "~A: read ~D, the file's key ~A, all zero ~A, left behind ~A~%" what r (if (key-now-p) "yes" "no")
              (if (every #'zerop *wii-common-key*) "yes" "no") (if (left-behind-p) "YES" "no")))))

(defun header-only (no-crypt)
  (let ((disc (make-array #x80 :element-type '(unsigned-byte 8) :initial-element 0)))
    (loop for b in '(#x5D #x1C #x9E #xA3) for i from #x18 do (setf (aref disc i) b))
    (setf (aref disc #x61) no-crypt)
    disc))
(defun boot (what disc)
  (ref-host-file-put "header.iso" disc)
  (setq *ref-host-args* '("header.iso"))
  (let ((rc (dol-load 0)))
    (format t "~A: ~A, a disc is in ~A~%" what
            (cond ((= rc fmt-e-nokey) "no key") ((= rc fmt-e-format) "not a disc that can be opened") (t rc))
            (if (di-disc-present-p) "yes" "no"))))

(gc-reset)
(boot "encrypted, no file named" (header-only 0))
(boot "not encrypted, no file named" (header-only 1))

(try "a line" "line.keys" (octets (format nil "# made up~%other_key = 00~%  Wii_Common_Key=~A  ~%" (digits (made-up 16)))))
(boot "encrypted, with the key" (header-only 0))
(try "no such file" "none.keys" nil)
(boot "encrypted, after a file that is not there" (header-only 0))
(try "16 bytes" "raw.bin" (made-up 16))
(try "15 bytes" "short.bin" (made-up 15))
(try "17 bytes" "long.bin" (made-up 17))
(try "nothing in it" "empty.bin" (made-up 0))
(try "31 digits" "digits.keys" (octets (format nil "wii_common_key = ~A~%" (subseq (digits (made-up 16)) 1))))
(try "a letter that is no digit" "letter.keys" (octets (format nil "wii_common_key = ~AG~%" (subseq (digits (made-up 16)) 1))))
(try "another key's line" "other.keys" (octets (format nil "wii_common_key_2 = ~A~%" (digits (made-up 16)))))
(boot "encrypted, after a file without the key" (header-only 0))
