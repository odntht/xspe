;;;; es_titles.lisp - /dev/es answers from the user's titles (src/sys/wii/es_titles.lisp), asked over the IPC.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The titles are made up (titles_made.lisp). What each call takes and gives is [DOLPHIN]'s (IOS/ES).

(in-package :sys.gc)

(defconstant +vec+ #x00100000)
(defconstant +in+ #x00101000)
(defconstant +out+ #x00110000)
(defconstant +a+ #x0000000100000A01)
(defconstant +b+ #x0000000100000B02)

(defun guest (n) (loop for i below n collect (gc-read8 (+ +out+ i))))
(defun number-at (at n) (let ((v 0)) (dotimes (i n v) (setq v (+ (* v 256) (gc-read8 (+ +out+ at i)))))))
(defun es (ioctl out-len &rest ins)
  "the call IOCTL with the octets of INS as its arguments and OUT-LEN bytes for its answer (nil: none) -> what it returns"
  (let ((at +in+) (v +vec+))
    (dolist (in ins)
      (gc-write32 v at) (gc-write32 (+ v 4) (length in))
      (dolist (o in) (gc-write8 at o) (incf at))
      (incf v 8))
    (when out-len
      (gc-write32 v +out+) (gc-write32 (+ v 4) out-len)
      (dotimes (i (+ out-len 4)) (gc-write8 (+ +out+ i) #x5A)))
    (let ((r (ios-handle-ioctlv 0 1 ioctl (length ins) (if out-len 1 0) +vec+)))
      (if (>= r #x80000000) (- r #x100000000) r))))

(defvar *own* (loop for i below 40000 collect (logand (+ (* i 31) (ash i -8)) 255)))
(defvar *shared* (loop for i below 100 collect (logxor i #x5A)))
(defvar *plain* (loop for i below 33 collect (- 200 i)))
(defvar *tmd-a* (tmd +a+ 10 (list (list #x10 0 1 *own*) (list #x1F 1 #x8001 *shared*) (list #x20 2 1 *plain*))))
(file "t/0000000100000A01/10/tmd.10" *tmd-a*)
(file "t/0000000100000A01/10/tik" (ticket +a+))
(file "t/0000000100000A01/10/00000010" (sent 0 *own*))
(file "t/0000000100000A01/10/0000001f" (sent 1 *shared*))
(file "t/0000000100000B02/title.tmd" (tmd +b+ 5 (list (list 1 0 1 *plain*) (list 2 1 #x8001 *plain*))))
(file "t/0000000100000B02/00000001.app" *plain*)
(file "t/0000000100000B02/00000002.app" *plain*)

(gc-reset)
(use-made-up-common-key)
(format t "no folder: ~D titles ~D~%" (es #x0E 4) (number-at 0 4))
(open-titles "t")

(format t "titles: ~D ~D," (es #x0E 4) (number-at 0 4))
(format t " ~D ~16,'0X ~16,'0X~%" (es #x0F 16 (octets 4 2)) (number-at 0 8) (number-at 8 8))
(format t "tickets: ~D ~D," (es #x0C 4) (number-at 0 4))
(format t " ~D ~16,'0X, past it ~2,'0X~%" (es #x0D 8 (octets 4 1)) (number-at 0 8) (number-at 8 1))
(dolist (id (list +a+ +b+ #x0000000100000C03))
  (let ((id (octets 8 id)))
    (format t "~{~2,'0X~}: contents ~D ~D," id (es #x10 4 id) (number-at 0 4))
    (format t " ~D ~8,'0X ~8,'0X; views ~D" (es #x11 8 id (octets 4 2)) (number-at 0 4) (number-at 4 4) (es #x12 4 id))
    (format t " ~D, view ~D ~2,'0X," (number-at 0 4) (es #x14 4 id) (number-at 0 4))
    (format t " metadata ~D ~D~%" (es #x34 4 id) (number-at 0 4))))
(let ((id (octets 8 +a+)))
  (format t "metadata: ~D ~A, too short ~D~%" (es #x35 (length *tmd-a*) id (octets 4 0)) (equal (guest (length *tmd-a*)) *tmd-a*)
          (es #x35 64 id (octets 4 0)))
  (format t "ticket view: ~D ~A~%" (es #x13 #xD8 id (octets 4 1)) (equal (subseq (guest #xD8) 4) (subseq (ticket +a+) #x1D0)))
  (format t "metadata view: ~D ~A~%" (es #x15 #x8C id (octets 4 #x8C))
          (equal (guest #x8C) (append (subseq *tmd-a* #x180 #x1D8) (subseq *tmd-a* #x1DC #x1E0)
                                      (loop for i below 3 append (subseq *tmd-a* (+ #x1E4 (* 36 i)) (+ #x1F4 (* 36 i))))))))
(format t "shared: ~D ~D," (es #x36 4) (number-at 0 4))
(format t " ~D ~A~%" (es #x37 40 (octets 4 2)) (equal (guest 40) (append (sum *shared*) (sum *plain*))))

;; a content opened by its title and index, read in parts across its pieces, sought, read to its end, closed
(let* ((view (zeros #xD8)) (fd (es #x24 nil (octets 8 +a+) view (octets 4 0))) (h (octets 4 fd)))
  (format t "open: ~D~%" fd)
  (format t "read: ~D ~A~%" (es #x0A 33000 h) (equal (guest 33000) (subseq *own* 0 33000)))
  (format t "on: ~D ~A, past it ~2,'0X~%" (es #x0A 8000 h) (equal (guest 7000) (subseq *own* 33000)) (number-at 7000 1))
  (format t "seek: ~D, read ~D ~A~%" (es #x23 nil h (octets 4 10) (octets 4 0)) (es #x0A 5 h) (equal (guest 5) (subseq *own* 10 15)))
  (format t "close: ~D, again ~D, read ~D~%" (es #x0B nil h) (es #x0B nil h) (es #x0A 5 h))
  (format t "no such index: ~D, its file lacks: ~D, no such title: ~D~%" (es #x24 nil (octets 8 +a+) view (octets 4 7))
          (es #x24 nil (octets 8 +a+) view (octets 4 2)) (es #x24 nil (octets 8 #x0000000100000C03) view (octets 4 0))))
;; What a program may get wrong. ESV: the call with vectors as they are given, each (address length); it says what is returned
;; and whether the first 1 KiB of memory, the call's own bytes at OUT and the 600 bytes after what fits stayed
(defun esv (ioctl ins outs &rest vectors)
  (loop for (pa len) in vectors for v from +vec+ by 8 do (gc-write32 v pa) (gc-write32 (+ v 4) len))
  (dotimes (i 1024) (gc-write8 i #x3C))
  (let ((r (ios-handle-ioctlv 0 1 ioctl ins outs +vec+)))
    (format t "~2,'0X ~D ~D: ~D~:[, low memory changed~;~]~%" ioctl ins outs (if (>= r #x80000000) (- r #x100000000) r)
            (loop for i below 1024 always (= (gc-read8 i) #x3C)))
    r))
(let* ((view (zeros #xD8)) (id #x00102000) (n #x00102010) (fd-at #x00102020))
  (loop for o in (octets 8 +a+) for i from 0 do (gc-write8 (+ id i) o))
  (gc-write32 n 1000)
  (gc-write32 fd-at (es #x24 nil (octets 8 +a+) view (octets 4 0)))
  (esv #x0A 1 2 (list fd-at 4) (list +out+ 512) (list (+ +out+ #x1000) 512)) ; two places for the answer
  (esv #x0A 4 1 (list fd-at 4) (list n 4) (list n 4) (list n 4) (list +out+ 512))
  (esv #x0A 1 1 (list fd-at 4) (list 0 512))                                  ; no place for the answer
  (esv #x0A 1 1 (list 0 4) (list +out+ 512))
  (esv #x11 2 1 (list id 8) (list n 4) (list 0 8))
  (esv #x15 2 1 (list id 8) (list n 4) (list 0 512))
  (esv #x35 2 1 (list id 8) (list n 4) (list 0 (length *tmd-a*)))
  (esv #x37 1 1 (list n 4) (list 0 40))
  (esv #x0F 1 1 (list n 4) (list 0 16))
  (esv #x35 1 1 (list id 8) (list +out+ (length *tmd-a*)))                    ; an argument too few
  (let ((h (octets 4 (gc-read32 fd-at))))
    (format t "seek: before the start ~D, past the end ~D, from the end ~D, no such way ~D~%" (es #x23 nil h (octets 4 #xFFFFFFFF) (octets 4 0))
            (es #x23 nil h (octets 4 #x7FFFFFFF) (octets 4 0)) (es #x23 nil h (octets 4 #xFFFFFFFE) (octets 4 2)) (es #x23 nil h (octets 4 0) (octets 4 3)))
    ;; a state with this content open, loaded by a run without the folder: the number is known, the content is not
    (titles-reset)
    (format t "without the folder: read ~D, open ~D, close ~D~%" (es #x0A 512 h) (es #x24 nil (octets 8 +a+) view (octets 4 0)) (es #x0B nil h))
    (open-titles "t")))
;; the running title's own, without its number
(es #x08 nil (octets 8 +b+) (zeros #xD8))
(let ((h (octets 4 (es #x09 nil (octets 4 0)))))
  (format t "running title: ~D ~A~%" (es #x0A 64 h) (equal (guest 33) *plain*)))
