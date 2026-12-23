;;;; title.lisp - the console's titles as the user's folder holds them: found, their metadata read, their contents opened.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A title is a program or a piece of the system: a 64-bit number, a version, metadata (its TMD: which system it needs,
;;;; and each content's number, index, kind, size and SHA-1) and a ticket. The user names a folder (--titles) in the form
;;;; in which a downloader leaves them, from his own console or for it:
;;;;
;;;;   DIR/TTTTTTTTTTTTTTTT/V/tmd.V (or title.tmd, or tmd), tik (or title.tik), CCCCCCCC.app each content decrypted
;;;;   (or CCCCCCCC as it was sent, encrypted: read with the common key of the user's file, --keys)
;;;;
;;;; the newest version where there are more. All is read in place, one read at a time: no file stays open, so a save state
;;;; holds nothing of the host's. What is there and is not what its name says is said and left out.
;;;;
;;;; The layouts are [DOLPHIN]'s (IOS/ES/Formats.h TMDHeader, Content, Ticket; Formats.cpp GetRawView and GetRawTicketView;
;;;; the title key's and a content's first block, ES.cpp). This is the one reading of titles: /dev/es and the flash image for
;;;; the console's own firmware are to take them from here.

(in-package :sys.gc)

(defconstant +titles-max+ 128)
(defconstant +title-path+ 512)          ; the bytes kept of a title's folder's path
(defconstant +title-tmd-max+ 65536)
(defconstant +title-none+ #xFFFFFFFF)
(defconstant +tmd-contents+ #x1E4)      ; the TMD's content records, 36 bytes each: number, index, kind, size (8), SHA-1
(defconstant +tik-size+ #x2A4)
(defconstant +shared-max+ 1024)
(defconstant +title-piece+ 32752)        ; the most of a content read at once by TITLE-BUFFER's users

(declaim (type u32 *title-shared-n* *titles-n* *titles-paths* *title-tmd* *title-tik* *title-tmd-len* *title-slot* *title-work*)
         (type u8 *title-has-tik* *title-key-ready*)
         (type (simple-array u32 (128)) *titles-hi* *titles-lo* *titles-version* *titles-path-len*)
         (type (simple-array u8 (16)) *title-key*))
(defparameter *titles-n* 0)
(defparameter *title-shared-n* 0)
(defparameter *titles-paths* 0)         ; +TITLES-MAX+ paths of +TITLE-PATH+ bytes
(defparameter *titles-hi* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *titles-lo* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *titles-version* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *titles-path-len* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *title-slot* #xFFFFFFFF)  ; whose TMD and ticket are in the buffers
(defparameter *title-tmd* 0)
(defparameter *title-tmd-len* 0)
(defparameter *title-tik* 0)
(defparameter *title-has-tik* 0)
(defparameter *title-key-ready* 0)      ; *TITLE-KEY* is this title's, decrypted
(defparameter *title-key* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *title-work* 0)           ; a path being made (4096), a name of a folder's (256), and 64 KiB of a content

;; the folder is this run's, not the machine's: a state holds none of it
(define-run-variables *title-shared-n* *titles-n* *titles-paths* *titles-hi* *titles-lo* *titles-version* *titles-path-len* *title-slot*
                      *title-tmd* *title-tmd-len* *title-tik* *title-has-tik* *title-key-ready* *title-key* *title-work*)

(defun title-buffer () "room for +TITLE-PIECE+ bytes of a content" (+ *title-work* 4352 32784))

(defun title-hex (at v upper)
  "V as eight hexadecimal digits at AT"
  (declare (type u32 at v) (type u8 upper))
  (dotimes (i 8)
    (let ((n (logand (ash v (- (* 4 i) 28)) 15)))
      (declare (type u32 n))
      (mem-write 8 (+ at i) (cond ((< n 10) (+ 48 n)) ((= upper 1) (+ 55 n)) (t (+ 87 n))))))
  nil)

(defun title-digit (c base)
  "the value of the letter C as a digit of BASE, or 255"
  (declare (type u8 c base))
  (let ((d (cond ((and (>= c 48) (<= c 57)) (- c 48)) ((and (>= c 97) (<= c 102)) (- c 87)) ((and (>= c 65) (<= c 70)) (- c 55))
                 (t 255))))
    (declare (type u8 d))
    (if (< d base) d 255)))

(defun title-number (at n base)
  "the N digits of BASE at AT as a number -> it, or +TITLE-NONE+ where one is none"
  (declare (type u32 at n) (type u8 base))
  (let ((v 0) (bad (if (or (= n 0) (> n 9)) 1 0)))
    (declare (type u32 v) (type u8 bad))
    (dotimes (i n)
      (let ((d (title-digit (mem-read 8 (+ at i)) base)))
        (declare (type u8 d))
        (if (= d 255) (setq bad 1) (setq v (wrap 32 (+ (* v base) d))))))
    (if (= bad 1) +title-none+ v)))

(defmacro title-put (at &rest pieces)
  "the PIECES one after the other at AT, each a string or (ea n) -> the length"
  (let ((n (gensym "N")) (a (gensym "AT")))
    `(let ((,a ,at) (,n 0))
       (declare (type u32 ,a ,n))
       ,@(loop for p in pieces
               append (if (stringp p)
                          `(,@(loop for c across p for i from 0 collect `(mem-write 8 (+ ,a ,n ,i) ,(char-code c)))
                            (setq ,n (+ ,n ,(length p))))
                          `((dotimes (i ,(second p)) (mem-write 8 (+ ,a ,n i) (mem-read 8 (+ ,(first p) i))))
                            (setq ,n (+ ,n ,(second p))))))
       ,n)))

(defun title-path-ea (slot) (declare (type u32 slot)) (+ *titles-paths* (* slot +title-path+)))

(defun title-read-file (ea len to max)
  "the host file named by the LEN bytes at EA, whole, to TO -> its size, or 0 where there is none or it is past MAX"
  (declare (type u32 ea len to max))
  (let ((h (host-file-open ea len)))
    (declare (type s32 h))
    (if (< h 0)
        0
        (let* ((hu (wrap 32 h)) (size (host-file-size hu)) (got 0))
          (declare (type u32 hu got) (type s64 size))
          (when (and (> size 0) (<= size max) (= (host-file-read hu 0 to (wrap 32 size)) size)) (setq got (wrap 32 size)))
          (host-file-close hu)
          got))))

(defun title-file (slot which)
  "the TMD (WHICH 0) or the ticket (1) of SLOT into its buffer, by the names it may have -> its size, or 0"
  (declare (type u32 slot) (type u8 which))
  (let* ((p *title-work*) (dir (title-path-ea slot)) (n (aref *titles-path-len* slot))
         (to (if (= which 0) *title-tmd* *title-tik*)) (got 0))
    (declare (type u32 p dir n to got))
    (macrolet ((try (&rest pieces)
                 `(when (= got 0) (setq got (title-read-file p (title-put p (dir n) ,@pieces) to +title-tmd-max+)))))
      (if (= which 0)
          (let ((dec (+ p 2048)) (k 0))
            (declare (type u32 dec k))
            (setq k (title-decimal dec (aref *titles-version* slot)))
            (try "/tmd." (dec k)) (try "/title.tmd") (try "/tmd"))
          (progn (try "/tik") (try "/title.tik") (try "/cetk"))))
    got))

(defun title-decimal (at v)
  "V in decimal at AT -> how many digits"
  (declare (type u32 at v))
  (let ((n 1) (top 10))
    (declare (type u32 n) (type u64 top))
    (loop while (>= v top) do (setq n (+ n 1) top (* top 10)))
    (let ((x v))
      (declare (type u32 x))
      (dotimes (i n) (mem-write 8 (+ at (- n 1 i)) (+ 48 (mod x 10))) (setq x (floor x 10))))
    n))

(defun title-count () (mem-read 16 (+ *title-tmd* #x1DE)))
(defun title-record (i) (declare (type u32 i)) (+ *title-tmd* +tmd-contents+ (* 36 i)))
(defun title-content-id (i) (declare (type u32 i)) (mem-read 32 (title-record i)))
(defun title-content-size (i) (declare (type u32 i)) (mem-read 64 (+ (title-record i) 8)))
(defun title-content-shared-p (i) (declare (type u32 i)) (logbitp 15 (mem-read 16 (+ (title-record i) 6))))
(defun title-by-index (index)
  "which record of the loaded TMD has INDEX, or +TITLE-NONE+"
  (declare (type u32 index))
  (let ((r +title-none+))
    (declare (type u32 r))
    (dotimes (i (title-count)) (when (= (mem-read 16 (+ (title-record i) 4)) index) (setq r i)))
    r))

(defun title-load (slot)
  "the TMD and the ticket of SLOT into the buffers -> 1, or 0 where the TMD is not this title's (said once a title)"
  (declare (type u32 slot))
  (when (= slot *title-slot*) (return-from title-load 1))
  (setq *title-slot* +title-none+ *title-key-ready* 0)
  (let ((n (title-file slot 0)))
    (declare (type u32 n))
    (if (or (< n +tmd-contents+) (< n (+ +tmd-contents+ (* 36 (title-count))))
            (/= (mem-read 32 (+ *title-tmd* #x18C)) (aref *titles-hi* slot))
            (/= (mem-read 32 (+ *title-tmd* #x190)) (aref *titles-lo* slot)))
        0
        (progn
          (setq *title-tmd-len* n *title-slot* slot
                *title-has-tik* (if (>= (title-file slot 1) +tik-size+) 1 0))
          1))))

(defun title-find (hi lo)
  "the slot of the title HI LO, or +TITLE-NONE+"
  (declare (type u32 hi lo))
  (let ((r +title-none+))
    (declare (type u32 r))
    (dotimes (i *titles-n*) (when (and (= (aref *titles-hi* i) hi) (= (aref *titles-lo* i) lo)) (setq r i)))
    r))

(defun title-load-id (hi lo)
  "the title HI LO loaded -> 1, or 0: it is not in the folder"
  (declare (type u32 hi lo))
  (let ((s (title-find hi lo))) (declare (type u32 s)) (if (= s +title-none+) 0 (title-load s))))

;;; ---- the folder --------------------------------------------------------------------------------------------------

(defun title-add (dir n hi lo version)
  "a title in the folder of the N bytes at DIR; kept if its TMD is its own"
  (declare (type u32 dir n hi lo version))
  (cond ((>= n +title-path+) (say 0 "wii: titles: " (text dir n) " is too long a path: left out"))
        ((>= *titles-n* +titles-max+) (say 0 "wii: titles: more than " (udec +titles-max+) ": " (text dir n) " left out"))
        (t (let ((s *titles-n*))
             (declare (type u32 s))
             (dotimes (i n) (mem-write 8 (+ (title-path-ea s) i) (mem-read 8 (+ dir i))))
             (setf (aref *titles-hi* s) hi (aref *titles-lo* s) lo (aref *titles-version* s) version
                   (aref *titles-path-len* s) n)
             (if (= (title-load s) 1)
                 (progn (setf (aref *titles-version* s) (mem-read 16 (+ *title-tmd* #x1DC))) (setq *titles-n* (+ s 1)))
                 (say 0 "wii: titles: " (text dir n) " has no metadata of the title it is named after: left out")))))
  nil)

(defun titles-reset ()
  "no titles"
  (setq *titles-n* 0 *title-slot* +title-none+ *title-key-ready* 0)
  nil)

(defun titles-open (path len)
  "the titles below the folder of the LEN bytes at PATH -> how many"
  (declare (type u32 path len))
  (titles-reset)
  (when (= *titles-paths* 0)
    (setq *titles-paths* (stage-alloc (* +titles-max+ +title-path+)) *title-tmd* (stage-alloc +title-tmd-max+)
          *title-tik* (stage-alloc +title-tmd-max+) *title-work* (stage-alloc (+ 4096 256 65536))))
  (loop while (and (> len 1) (= (mem-read 8 (+ path (- len 1))) 47)) do (setq len (- len 1)))
  (let ((name (+ *title-work* 4096)) (dir (stage-alloc 4096)) (i 0) (e 0))
    (declare (type u32 name dir i) (type s32 e))
    (loop
      (setq e (if (> len 3500) -1 (host-file-dirent path len i name 255)))
      (when (< e 0) (return))
      (when (= e #x10010)               ; a folder with a name of 16 letters
        (let ((hi (title-number name 8 16)) (lo (title-number (+ name 8) 8 16)))
          (declare (type u32 hi lo))
          (when (= (title-hex-p name 16) 1)
            (let ((n (title-put dir (path len) "/" (name 16))) (best +title-none+) (best-len 0) (j 0) (f 0))
              (declare (type u32 n best best-len j) (type s32 f))
              ;; the newest of its versions, or the title's own folder where it has none below it
              (loop
                (setq f (host-file-dirent dir n j name 255))
                (when (< f 0) (return))
                (when (> f #x10000)
                  (let ((v (title-number name (wrap 32 (- f #x10000)) 10)))
                    (declare (type u32 v))
                    (when (and (/= v +title-none+) (or (= best +title-none+) (> v best)))
                      (setq best v best-len (wrap 32 (- f #x10000)))
                      (dotimes (k best-len) (mem-write 8 (+ dir 3800 k) (mem-read 8 (+ name k)))))))
                (setq j (+ j 1)))
              (when (/= best +title-none+) (setq n (+ n (title-put (+ dir n) "/" ((+ dir 3800) best-len)))))
              (title-add dir n hi lo (if (= best +title-none+) 0 best))))))
      (setq i (+ i 1)))
    (say 1 "wii: titles: " (udec *titles-n*) " in " (text path len)))
  *titles-n*)

(defun title-hex-p (at n)
  "1 where the N letters at AT are all hexadecimal digits"
  (declare (type u32 at n))
  (let ((ok 1)) (declare (type u8 ok)) (dotimes (i n) (when (= (title-digit (mem-read 8 (+ at i)) 16) 255) (setq ok 0))) ok))

;;; ---- a content's bytes ------------------------------------------------------------------------------------------

(defun title-key-make ()
  "*TITLE-KEY* from the loaded ticket and the user's common key -> 1, or 0 with what is missing said"
  (cond ((= *title-key-ready* 1) 1)
        ((= *title-has-tik* 0)
         (say 0 "wii: the title " (hex (aref *titles-hi* *title-slot*) 8) (hex (aref *titles-lo* *title-slot*) 8)
              " has encrypted contents and no ticket (tik) beside them")
         0)
        ((/= (mem-read 8 (+ *title-tik* #x1F1)) 0)
         (say 0 "wii: the title's key is under the common key " (udec (mem-read 8 (+ *title-tik* #x1F1)))
              ", and only key 0 is asked for: its contents are not read")
         0)
        ((= *wii-key-read* 0)
         (say 0 "wii: the title " (hex (aref *titles-hi* *title-slot*) 8) (hex (aref *titles-lo* *title-slot*) 8)
              " has encrypted contents: give them decrypted (.app), or --keys FILE with a line wii_common_key = 32 hex digits,"
              " from your own console")
         0)
        (t (let ((w *title-work*))
             (declare (type u32 w))
             (dotimes (i 8) (mem-write 8 (+ w i) (mem-read 8 (+ *title-tik* #x1DC i))) (mem-write 8 (+ w 8 i) 0))
             (dotimes (i 16) (mem-write 8 (+ w 16 i) (mem-read 8 (+ *title-tik* #x1BF i))))
             (aes-set-key-table *wii-common-key* 0 128)
             (aes-set-iv w)
             (aes-cbc-decrypt (+ w 16) 16)
             (dotimes (i 16) (setf (aref *title-key* i) (mem-read 8 (+ w 16 i))))
             (setq *title-key-ready* 1)
             1))))

(defun title-content-file (i suffix)
  "the host file of the content of record I, decrypted (SUFFIX 1, .app) or as it was sent (0) -> its handle, or negative"
  (declare (type u32 i) (type u8 suffix))
  (let* ((p *title-work*) (h -1) (id (title-content-id i)))
    (declare (type u32 p id) (type s32 h))
    (dotimes (upper 2)
      (when (< h 0)
        (let ((n (title-put p ((title-path-ea *title-slot*) (aref *titles-path-len* *title-slot*)) "/")))
          (declare (type u32 n))
          (title-hex (+ p n) id (if (= upper 0) 1 0))
          (setq n (+ n 8))
          (when (= suffix 1) (setq n (+ n (title-put (+ p n) ".app"))))
          (setq h (host-file-open p n)))))
    h))

(defun title-content-there (i)
  "1 where the content of record I has a file, else 0"
  (declare (type u32 i))
  (let ((h (title-content-file i 1)))
    (declare (type s32 h))
    (when (< h 0) (setq h (title-content-file i 0)))
    (if (< h 0) 0 (progn (host-file-close (wrap 32 h)) 1))))

(defun title-content-read (i pos ea n)
  "N bytes (at most 32 KiB) from POS of the content of record I to EA -> 1, or 0: it is not there, or not to be read (said)"
  (declare (type u32 i ea n) (type u64 pos))
  (let ((h (title-content-file i 1)))
    (declare (type s32 h))
    (when (>= h 0)
      (let ((got (host-file-read (wrap 32 h) pos ea n)))
        (declare (type s64 got))
        (host-file-close (wrap 32 h))
        (return-from title-content-read (if (= got n) 1 0))))
    (setq h (title-content-file i 0))
    (when (< h 0)
      (say 0 "wii: the title " (hex (aref *titles-hi* *title-slot*) 8) (hex (aref *titles-lo* *title-slot*) 8)
           " lacks its content " (hex (title-content-id i) 8) " (" (hex (title-content-id i) 8) ".app)")
      (return-from title-content-read 0))
    (when (= (title-key-make) 0) (host-file-close (wrap 32 h)) (return-from title-content-read 0))
    ;; CBC: a block needs the one before it; the first one, the content's index and zeros
    (let* ((w (+ *title-work* 4352)) (from (* 16 (floor pos 16))) (skip (wrap 32 (- pos from)))
           (len (wrap 32 (* 16 (ceiling (+ skip n) 16)))) (ok 0))
      (declare (type u32 w skip len) (type u64 from) (type u8 ok))
      (dotimes (k 16) (mem-write 8 (+ w k) 0))
      (if (= from 0)
          (mem-write 16 w (mem-read 16 (+ (title-record i) 4)))
          (host-file-read (wrap 32 h) (- from 16) w 16))
      (when (= (host-file-read (wrap 32 h) from (+ w 16) len) len)
        (aes-set-key-table *title-key* 0 128)
        (aes-set-iv w)
        (aes-cbc-decrypt (+ w 16) len)
        (dotimes (k n) (mem-write 8 (+ ea k) (mem-read 8 (+ w 16 skip k))))
        (setq ok 1))
      (host-file-close (wrap 32 h))
      ok)))

(defun title-content-right (i)
  "is the content of record I the one its TMD names, by its SHA-1? -> 1, or 0"
  (declare (type u32 i))
  (let ((size (title-content-size i)) (pos 0) (buf (title-buffer)) (ok 1))
    (declare (type u64 size pos) (type u32 buf) (type u8 ok))
    (sha1-start)
    (loop while (and (< pos size) (= ok 1))
          do (let ((n (wrap 32 (min +title-piece+ (- size pos)))))
               (declare (type u32 n))
               (setq ok (title-content-read i pos buf n))
               (when (= ok 1) (sha1-guest buf n))
               (setq pos (+ pos n))))
    (when (= ok 1)
      (sha1-finish-guest *title-work*)
      (dotimes (k 20)
        (when (/= (mem-read 8 (+ *title-work* k)) (mem-read 8 (+ (title-record i) 16 k))) (setq ok 0))))
    ok))

;;; ---- the shared contents ------------------------------------------------------------------------------------------

(defun title-shared (want)
  "the content WANT of those that titles share, each once, in the titles' order -> its record, its title loaded; or
   +TITLE-NONE+ past the last one, how many there are in *TITLE-SHARED-N*"
  (declare (type u32 want))
  (let ((n 0) (seen (+ *title-work* 4352)))
    (declare (type u32 n seen))
    (dotimes (s *titles-n*)
      (when (= (title-load s) 1)
        (dotimes (i (title-count))
          (when (title-content-shared-p i)
            (let ((sum (+ (title-record i) 16)) (old 0))
              (declare (type u32 sum) (type u8 old))
              (dotimes (k n)
                (let ((same 1))
                  (declare (type u8 same))
                  (dotimes (b 5) (when (/= (mem-read 32 (+ seen (* 20 k) (* 4 b))) (mem-read 32 (+ sum (* 4 b)))) (setq same 0)))
                  (when (= same 1) (setq old 1))))
              (when (= old 0)
                (when (= n want) (return-from title-shared i))
                (when (= n +shared-max+)
                  (say 0 "wii: titles: more than " (udec +shared-max+) " shared contents: the others are left out")
                  (setq *title-shared-n* n)
                  (return-from title-shared +title-none+))
                (dotimes (b 5) (mem-write 32 (+ seen (* 20 n) (* 4 b)) (mem-read 32 (+ sum (* 4 b)))))
                (setq n (+ n 1))))))))
    (setq *title-shared-n* n)
    +title-none+))
