;;;; flash_image.lisp - the flash image made from two made-up titles (src/sys/wii/lle/sffs.lisp), read back by another
;;;; description of it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The reader is this file's own, after [WIIQT] (nandbin.cpp GetFST, GetFAT, CheckHmacData, CheckHmacMeta; nandspare.cpp
;;;; CalcEcc as a parity for each address line): it shares with the writer the cipher and the hash only. The clusters are kept
;;;; here and not in a file of half a gigabyte.

(in-package :sys.gc)

(defvar *stored* (make-hash-table))
(defvar *erased* nil)
(defun fs-store (cl) (setf (gethash cl *stored*) (coerce (get-octets *fs-out* +fs-stored+) 'vector)))
(defun fs-erased (from to) (push (list from to) *erased*))

;;; ---- the reader ----------------------------------------------------------------------------------------------------

(defun lines-ecc (v base)
  "the parity of the 512 bytes of V at BASE for each address line, clear and set: (zeros ones)"
  (let ((zero 0) (one 0) (bits nil))
    (dotimes (i 512) (dotimes (k 8) (when (logbitp k (aref v (+ base i))) (push (+ (* 8 i) k) bits))))
    (dotimes (line 12)
      (let ((set (count-if (lambda (b) (logbitp line b)) bits)))
        (when (oddp set) (setq one (logior one (ash 1 line))))
        (when (oddp (- (length bits) set)) (setq zero (logior zero (ash 1 line))))))
    (list zero one)))

(defun read-page (cl p)
  "the page P of CL, corrected by its ECC -> 2112 octets and how: 0 right, 1 a bit turned back, or :refused"
  (let ((v (subseq (gethash cl *stored*) (* p 2112) (* (+ p 1) 2112))) (how 0))
    (dotimes (q 4)
      (destructuring-bind (zero one) (lines-ecc v (* 512 q))
        (let* ((e (+ 2048 48 (* 4 q)))
               (dz (logxor zero (aref v e) (ash (aref v (+ e 1)) 8))) (do (logxor one (aref v (+ e 2)) (ash (aref v (+ e 3)) 8))))
          (cond ((= dz do 0))
                ((= (logxor dz do) #xFFF)
                 (setf (aref v (+ (* 512 q) (floor do 8))) (logxor (aref v (+ (* 512 q) (floor do 8))) (ash 1 (mod do 8))))
                 (setq how 1))
                (t (setq how :refused))))))
    (values v how)))

(defun read-cluster (cl)
  (apply #'append (loop for p below 8 collect (coerce (subseq (read-page cl p) 0 2048) 'list))))

(defun stored-code (cl)
  "the code in the spare bytes of CL's last two pages, or the reason why it is none"
  (let* ((a (coerce (subseq (read-page cl 6) 2049 2081) 'list)) (b (coerce (subseq (read-page cl 7) 2049 2057) 'list)) (code (subseq a 0 20)))
    (if (and (equal (subseq a 20) (subseq code 0 12)) (equal b (subseq code 12))) code :torn)))

(defun code-of (salt data)
  (let ((key (make-array 20 :element-type 'u8)) (out (make-array 20 :element-type 'u8)) (all (append salt (zeros (- #x40 (length salt))) data)))
    (dotimes (i 20) (setf (aref key i) (ldb (byte 8 (* 8 (- 3 (mod i 4)))) (aref *hw-otp* (+ 17 (floor i 4))))))
    (let ((at (stage-alloc (length all)))) (put at all) (hmac-sha1 key 20 at (length all) out))
    (coerce out 'list)))

(defun be (v at n) (let ((x 0)) (dotimes (i n x) (setq x (+ (* x 256) (aref v (+ at i)))))))
(defvar *super* nil)
(defun fat (cl) (be *super* (+ #xC (* 2 cl)) 2))
(defun node (n at size) (be *super* (+ #x1000C (* 32 n) at) size))
(defun node-name (n)
  (coerce (loop for i below 12 for c = (node n i 1) until (= c 0) collect (code-char c)) 'string))

(defun file-of (n)
  "the bytes of the file of node N, or the reason why not"
  (let ((key (make-array 16 :element-type 'u8)) (all nil))
    (dotimes (i 16) (setf (aref key i) (ldb (byte 8 (* 8 (- 3 (mod i 4)))) (aref *hw-otp* (+ 22 (floor i 4))))))
    (loop with cl = (node n 14 2) for index from 0 until (= cl #xFFFB)
          do (put *b* (read-cluster cl))
             (aes-set-key-table key 0 128)
             (aes-set-iv-zero)
             (aes-cbc-decrypt *b* #x4000)
             (let ((plain (get-octets *b* #x4000)))
               (unless (equal (stored-code cl)
                              (code-of (append (octets 4 (node n 22 4)) (loop for i below 12 collect (node n i 1)) (octets 4 index)
                                               (octets 4 n) (octets 4 (node n 28 4)))
                                       plain))
                 (return-from file-of :code-differs))
               (setq all (append all plain) cl (fat cl))))
    (let ((size (node n 18 4)))
      (if (every #'zerop (nthcdr size all)) (subseq all 0 size) :tail-not-zero))))

(defvar *files* nil)
(defun walk (n path)
  (loop until (= n #xFFFF)
        do (let ((name (concatenate 'string path "/" (node-name n))) (mode (node n 12 1)))
             (if (= (logand mode 3) 2)
                 (progn (format t "  ~A/ ~2,'0X owner ~X group ~X~%" name mode (node n 22 4) (node n 26 2)) (walk (node n 14 2) name))
                 (let ((data (file-of n)))
                   (push (cons name data) *files*)
                   (format t "  ~A ~2,'0X ~D bytes~@[ ~A~]~%" name mode (node n 18 4) (and (symbolp data) data)))))
           (setq n (node n 16 2))))

;;; ---- two titles, and their image -------------------------------------------------------------------------------------

(defconstant +a+ #x0000000100000A01)
(defconstant +b+ #x0000000100000B02)
(defvar *own* (loop for i below 40000 collect (logand (+ (* i 31) (ash i -8)) 255)))
(defvar *shared* (loop for i below 100 collect (logxor i #x5A)))
(defvar *plain* (loop for i below 33 collect (- 200 i)))
(defvar *tmd-a* (tmd +a+ 10 (list (list #x10 0 1 *own*) (list #x1F 1 #x8001 *shared*))))

(file "t/0000000100000A01/10/tmd.10" *tmd-a*)
(file "t/0000000100000A01/10/tik" (ticket +a+))
(file "t/0000000100000A01/10/00000010" (sent 0 *own*))
(file "t/0000000100000A01/10/0000001f" (sent 1 *shared*))
(file "t/0000000100000B02/title.tmd" (tmd +b+ 5 (list (list 1 0 1 *plain*) (list 2 1 #x8001 *shared*) (list 3 2 #x8001 *plain*))))
(file "t/0000000100000B02/00000001.app" *plain*)
(file "t/0000000100000B02/00000002.app" *shared*)
(file "t/0000000100000B02/00000003.app" *plain*)

(gc-reset)
(use-made-up-common-key)
(setq *fs-supers* 2)
(defvar *name* (stage-alloc 64))
(defun make (path)
  (clrhash *stored*)
  (setq *erased* nil)
  (put *name* (map 'list #'char-code path))
  (nand-make *name* (length path)))
(defun there-p (path) (if (gethash path lib::*ref-host-files*) 1 0))

(format t "no titles: ~D~%" (make "flash.bin"))
(open-titles "t")
(format t "made: ~D, there ~D~%" (make "flash.bin") (there-p "flash.bin"))
(format t "erased:~{ ~{~4,'0X-~4,'0X~}~}~%" (reverse *erased*))

(dolist (cl '(#x7F00 #x7F10))
  (setq *super* (coerce (loop for i below 16 append (read-cluster (+ cl i))) 'vector))
  (format t "superblock ~4,'0X: ~A generation ~D, code ~A~%" cl (map 'string #'code-char (subseq *super* 0 4)) (be *super* 4 4)
          (equal (stored-code (+ cl 15)) (code-of (append (zeros 16) (octets 4 cl)) (coerce *super* 'list)))))
(format t "clusters: ~4,'0X ~4,'0X ~4,'0X~%" (fat #x3F) (fat #x7EFF) (fat #x7F00))
(walk 0 "")
(flet ((same (path data) (format t "~A: ~A~%" path (equal (cdr (assoc path *files* :test #'string=)) data))))
  (same "///title/00000001/00000a01/content/00000010.app" *own*)
  (same "///title/00000001/00000a01/content/title.tmd" *tmd-a*)
  (same "///ticket/00000001/00000a01.tik" (ticket +a+))
  (same "///title/00000001/00000b02/content/00000001.app" *plain*)
  (same "///shared1/00000000.app" *shared*)
  (same "///shared1/00000001.app" *plain*)
  (same "///shared1/content.map" (append (map 'list #'char-code "00000000") (sum *shared*) (map 'list #'char-code "00000001") (sum *plain*)))
  (same "///sys/uid.sys" (append (octets 8 +a+) (octets 4 #x1000) (octets 8 +b+) (octets 4 #x1001))))

;; one bit turned over is turned back; two in the same 512 bytes are refused
(let* ((cl #x42) (at (+ (* 3 2112) 700)) (good (read-page cl 3)))
  (setf (aref (gethash cl *stored*) at) (logxor (aref (gethash cl *stored*) at) #x10))
  (multiple-value-bind (page how) (read-page cl 3) (format t "one bit: ~A ~A~%" how (equalp page good)))
  (setf (aref (gethash cl *stored*) (+ at 9)) (logxor (aref (gethash cl *stored*) (+ at 9)) #x02))
  (format t "two bits: ~A~%" (nth-value 1 (read-page cl 3))))

;; never over a file; and none where a content is not what its title says
(format t "again: ~D~%" (make "flash.bin"))
(file "t/0000000100000B02/00000003.app" (cons 0 (cdr *plain*)))
(format t "a wrong content: ~D, there ~D~%" (make "new.bin") (there-p "new.bin"))

;; A console's settings file, in the system menu's data folder: its area is the menu's, by the low five bits of its version
;; ([WIIBREW] System Menu). Read back by the page's rule: each byte with the lowest 8 bits of 73B5DBFAh, turned left a bit a byte
(defun setting-of (version)
  "an image of the menu of VERSION alone, its settings file's lines"
  (file "m/0000000100000002/title.tmd" (tmd #x0000000100000002 version (list (list 1 0 1 *plain*))))
  (file "m/0000000100000002/00000001.app" *plain*)
  (open-titles "m")
  (setq *files* nil)
  (let ((r (make (format nil "m~D.bin" version))) (key #x73B5DBFA))
    (if (/= r 0)
        r
        (progn
          (setq *super* (coerce (loop for i below 16 append (read-cluster (+ #x7F10 i))) 'vector))
          (walk 0 "")
          (let ((data (cdr (assoc "///title/00000001/00000002/data/setting.txt" *files* :test #'string=))))
            (list (length data)
                  (loop for b in data for c = (logxor b (logand key 255)) until (= b 0)
                        do (setq key (logior (logand (ash key 1) #xFFFFFFFF) (ash key -31)))
                        collect (case c (13 #\;) (10 #\space) (t (code-char c))))))))))
(dolist (version '(513 514 3))
  (let ((r (setting-of version)))
    (if (listp r)
        (format t "menu ~D: ~D bytes, ~A~%" version (first r) (coerce (second r) 'string))
        (format t "menu ~D: ~D~%" version r))))
