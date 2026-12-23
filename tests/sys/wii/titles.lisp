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
;; B: no folder of a version, other names, contents decrypted; the shared one is A's again; one is not there
(file "t/0000000100000b02/title.tmd"
      (tmd +b+ 5 (list (list 1 0 1 *plain*) (list 2 1 #x8001 *shared*) (list 3 2 #x8001 *plain*) (list 4 3 1 *plain*))))
(file "t/0000000100000b02/00000001.app" *plain*)
(file "t/0000000100000b02/00000002.app" *shared*)
(file "t/0000000100000b02/00000003.app" *plain*)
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
(format t "past: ~D ~D ~D~%" (title-content-read 0 70016 *b* 16) (title-content-read 1 95 *b* 10) (title-content-read 0 0 *b* 40000))
(format t "record 7: ~D ~D~%" (title-content-read 7 0 *b* 10) (title-content-form 7))
(format t "by index: ~D ~D~%" (title-by-index 1) (title-by-index 7))

;; the shared contents: each once, A's first
(format t "shared: ~D of ~D~%" (title-shared +title-none+) *title-shared-n*)
(dotimes (k 2)
  (let ((rec (title-shared k)))
    (format t "  ~D: title ~8,'0X content ~8,'0X ~A~%" k (aref *titles-lo* *title-slot*) (title-content-id rec)
            (equal (get-octets (+ (title-record rec) 16) 20) (sum (if (= k 0) *shared* *plain*))))))

;; Titles that are broken or lie, each a folder of its own: none is taken, and each says why
(defun made (id where) (format nil "l/~16,'0X/~A" id where))
(defun lie (id tmd &rest files)
  "the title ID in the folder of the version 2 with TMD, and FILES, each a name and its octets"
  (file (made id "2/tmd.2") tmd)
  (loop for (name data) on files by #'cddr do (file (made id (concatenate 'string "2/" name)) data)))
(defun one (id &optional (version 2) (kind #x10001)) (tmd id version (list (list 1 0 1 *plain*)) kind))
(defconstant +l+ #x0000000100001000)
(lie (+ +l+ 1) (one (+ +l+ 1) 3) "00000001.app" *plain*)                                    ; another version
(lie (+ +l+ 2) (one (+ +l+ 2)) "tik" (ticket +a+) "00000001" (sent 0 *plain*))               ; another title's ticket
(lie (+ +l+ 3) (one (+ +l+ 3)) "tik" (ticket (+ +l+ 3) 0 #x10001 0 (reverse *made-up-title-key*)) "00000001" (sent 0 *plain*))
(lie (+ +l+ 4) (one (+ +l+ 4)) "tik" (ticket (+ +l+ 4) 0 #x10001 #x1234567) "00000001" (sent 0 *plain*)) ; for one console: taken, unread
(lie (+ +l+ 5) (tmd (+ +l+ 5) 2 (list (list 1 0 1 *plain*) (list 2 1 1 *plain*) (list 3 0 1 *plain*)))) ; an index twice
(lie (+ +l+ 6) (one (+ +l+ 6) 2 #x10000) "00000001.app" *plain*)                            ; other kinds of signature
(lie (+ +l+ 7) (one (+ +l+ 7)) "tik" (ticket (+ +l+ 7) 0 #x10002) "00000001.app" *plain*)
(lie (+ +l+ 8) (subseq (one (+ +l+ 8)) 0 #x200))                                           ; cut short
(lie (+ +l+ 9) (subseq (one (+ +l+ 9)) 0 #x100))
(lie (+ +l+ 10) (one (+ +l+ 10)) "tik" (subseq (ticket (+ +l+ 10)) 0 #x2A0))
(lie (+ +l+ 11) (one (+ +l+ 11)) "00000001.app" (append *plain* (list 0)))                  ; a content too long, too short
(lie (+ +l+ 12) (one (+ +l+ 12)) "tik" (ticket (+ +l+ 12)) "00000001" (subseq (sent 0 *plain*) 0 32))
(lie (+ +l+ 13) (one (+ +l+ 13)) "00000001.app" (cons 0 (cdr *plain*)))                     ; another content
(file (made (+ +l+ 14) "2/tik") (ticket (+ +l+ 14)))                                        ; no metadata, empty metadata
(lie (+ +l+ 15) nil)
(lie #x000000010000AB01 (one #x000000010000AB01) "00000001.app" *plain*)                    ; one title in two folders
(file "l/000000010000ab01/2/tmd.2" (one #x000000010000AB01))
(format t "lies:~%")
(format t "taken: ~D~%" (open-titles "l"))
(dotimes (s *titles-n*) (format t "  ~8,'0X~%" (aref *titles-lo* s)))
(format t "for one console: ~D ~D~%" (title-load-id 1 #x1004) (title-content-read 0 0 *b* 10))
(format t "no title: ~D ~D ~D ~D~%" (title-load-id 1 #x1001) (title-count) (title-by-index 0) (title-content-read 0 0 *b* 10))
;; Files that change after they were taken in: the metadata, of another version and of the same one with another content; the
;; ticket, with another key, gone, and come where there was none
(file "c/0000000100000001/2/tmd.2" (one #x0000000100000001))
(file "c/0000000100000001/2/tik" (ticket #x0000000100000001))
(file "c/0000000100000001/2/00000001" (sent 0 *plain*))
(file "c/0000000100000002/2/tmd.2" (one #x0000000100000002))
(file "c/0000000100000002/2/00000001.app" *plain*)
(format t "to be changed: ~D~%" (open-titles "c"))
(defun again (what lo)
  (title-load-id 1 (if (= lo 1) 2 1))
  (format t "~A: ~D, then ~D~%" what (title-load-id 1 lo) (title-content-read 0 0 *b* 10)))
(again "as it was" 1)
(file "c/0000000100000001/2/tmd.2" (one #x0000000100000001 3))
(again "another version" 1)
(file "c/0000000100000001/2/tmd.2" (tmd #x0000000100000001 2 (list (list 1 0 1 *shared*))))
(again "another content" 1)
(file "c/0000000100000001/2/tmd.2" (one #x0000000100000001))
(file "c/0000000100000001/2/tik" (ticket #x0000000100000001 0 #x10001 0 (reverse *made-up-title-key*)))
(again "another key" 1)
(remhash "c/0000000100000001/2/tik" lib::*ref-host-files*)
(again "no ticket" 1)
(file "c/0000000100000002/2/tik" (ticket #x0000000100000002))
(again "a ticket" 2)
(file "c/0000000100000001/2/tik" (ticket #x0000000100000001))
(again "as it was" 1)
