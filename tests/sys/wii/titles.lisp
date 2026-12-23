;;;; titles.lisp - the titles of the user's folder (src/sys/wii/title.lisp): found, their newest version taken, their contents
;;;; opened and checked, and what is not right refused with its reason.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every title, key and content is made up by titles_made.lisp and this file.

(in-package :sys.gc)

(defvar *own* (loop for i below 70000 collect (logand (+ (* i 31) (ash i -8)) 255)))
(defvar *shared* (loop for i below 100 collect (logxor i #x5A)))
(defvar *plain* (loop for i below 33 collect (- 200 i)))

(defconstant +a+ #x0000000100000A01)
(defconstant +b+ #x0000000100000B02)

;; A: three folders, the newest by its number and not by its letters; its contents encrypted
(file "t/0000000100000A01/9/tmd.9" (tmd +a+ 9 nil))
(let ((cs (list (list #x10 0 1 *own*) (list #x1F 1 #x8001 *shared*))))
  (file "t/0000000100000A01/10/tmd.10" (tmd +a+ 10 cs))
  (file "t/0000000100000A01/10/tik" (ticket +a+))
  (file "t/0000000100000A01/10/00000010" (sent 0 *own*))
  (file "t/0000000100000A01/10/0000001f" (sent 1 *shared*)))
(file "t/0000000100000A01/notes/readme" (list 1))
;; B: no folder of a version, other names, contents decrypted; the shared one is A's again; one lacks, one is not what it says
(file "t/0000000100000b02/title.tmd"
      (tmd +b+ 5 (list (list 1 0 1 *plain*) (list 2 1 #x8001 *shared*) (list 3 2 #x8001 *plain*) (list 4 3 1 *plain*)
                       (list 5 4 1 *plain*))))
(file "t/0000000100000b02/00000001.app" *plain*)
(file "t/0000000100000b02/00000002.app" *shared*)
(file "t/0000000100000b02/00000003.app" *plain*)
(file "t/0000000100000b02/00000005.app" (cons 0 (cdr *plain*)))
;; C: encrypted, and no ticket; D: a ticket under another common key; E: the metadata of another title; and what is no title
(file "t/0000000100000C03/1/tmd.1" (tmd #x0000000100000C03 1 (list (list 1 0 1 *plain*))))
(file "t/0000000100000C03/1/00000001" (sent 0 *plain*))
(file "t/0000000100000D04/1/tmd.1" (tmd #x0000000100000D04 1 (list (list 1 0 1 *plain*))))
(file "t/0000000100000D04/1/tik" (ticket #x0000000100000D04 1))
(file "t/0000000100000D04/1/00000001" (sent 0 *plain*))
(file "t/0000000100000E05/1/tmd.1" (tmd +a+ 1 nil))
(file "t/00000001notitle0/1/tmd.1" (tmd +a+ 1 nil))
(file "t/0000000100000F06" (list 0))

(format t "titles: ~D~%" (open-titles "t/"))
(dotimes (s *titles-n*)
  (format t "  ~8,'0X~8,'0X version ~D contents ~D~%" (aref *titles-hi* s) (aref *titles-lo* s) (aref *titles-version* s)
          (progn (title-load s) (title-count))))
(format t "none: ~D, not there: ~D~%" (open-titles "nothing") (title-load-id 1 #xA01))

(defun right (id)
  (title-load-id (ash id -32) (logand id #xFFFFFFFF))
  (dotimes (i (title-count))
    (format t "  ~8,'0X content ~D: ~D~%" (title-content-id i) i (title-content-right i))))

(open-titles "t")
(format t "without the common key:~%")
(right +a+)
(right +b+)
(use-made-up-common-key)
(format t "with it:~%")
(right +a+)
(right #x0000000100000C03)
(right #x0000000100000D04)

;; a piece from the middle, across blocks, and the last bytes; past the end nothing
(title-load-id 1 #xA01)
(format t "piece: ~D ~A~%" (title-content-read 0 32761 *b* 40) (equal (get-octets *b* 40) (subseq *own* 32761 32801)))
(format t "end: ~D ~A~%" (title-content-read 0 69990 *b* 10) (equal (get-octets *b* 10) (subseq *own* 69990)))
(format t "past: ~D~%" (title-content-read 0 70016 *b* 16))
(format t "by index: ~D ~D~%" (title-by-index 1) (title-by-index 7))

;; the shared contents: each once, A's first
(format t "shared: ~D of ~D~%" (title-shared +title-none+) *title-shared-n*)
(dotimes (k 2)
  (let ((rec (title-shared k)))
    (format t "  ~D: title ~8,'0X content ~8,'0X ~A~%" k (aref *titles-lo* *title-slot*) (title-content-id rec)
            (equal (get-octets (+ (title-record rec) 16) 20) (sum (if (= k 0) *shared* *plain*))))))
