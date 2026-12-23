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
;;;; holds nothing of the host's.
;;;;
;;;; A title is taken in as a whole or not at all: its metadata and its ticket must be of the kind known here, of the title
;;;; and the version that the folders say, with each index once, and every content that is there must have the size and the
;;;; SHA-1 that the metadata gives. The contents are hashed that once and not at each read: one that changes later without
;;;; changing its size is not noticed. The metadata's and the ticket's own SHA-1 are kept, and each time they are loaded they
;;;; must be the ones that were taken in. What is not right is said, with the file, what it has and what it should have. A content that can not be decrypted (no key, no ticket, or one made for
;;;; a single console) is not checked, and not read either.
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
(defconstant +sig-rsa2048+ #x10001)     ; the one kind of signature whose length the offsets here fit
(defconstant +shared-max+ 1024)
(defconstant +title-piece+ 32752)       ; the most of a content that is read at once
(defconstant +title-work+ 69888)        ; *TITLE-WORK*'s size

(declaim (type u32 *title-shared-n* *titles-n* *titles-paths* *titles-sums* *title-tmd* *title-tik* *title-tmd-len* *title-slot* *title-work*)
         (type u8 *title-has-tik* *title-key-ready* *title-form*)
         (type (simple-array u32 (128)) *titles-hi* *titles-lo* *titles-version* *titles-folder* *titles-path-len*)
         (type (simple-array u8 (16)) *title-key*))
(defparameter *titles-n* 0)
(defparameter *title-shared-n* 0)
(defparameter *titles-paths* 0)         ; +TITLES-MAX+ paths of +TITLE-PATH+ bytes
(defparameter *titles-sums* 0)          ; 40 bytes a title: the SHA-1 of its metadata and of its ticket, zeros where it has none
(defparameter *titles-hi* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *titles-lo* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *titles-version* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *titles-folder* (make-array 128 :element-type 'u32 :initial-element 0)) ; the version its folder says, or none
(defparameter *titles-path-len* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *title-slot* #xFFFFFFFF)  ; whose TMD and ticket are in the buffers
(defparameter *title-tmd* 0)
(defparameter *title-tmd-len* 0)
(defparameter *title-tik* 0)
(defparameter *title-has-tik* 0)
(defparameter *title-form* 0)           ; TITLE-CONTENT-OPEN's
(defparameter *title-key-ready* 0)      ; *TITLE-KEY* is this title's, decrypted
(defparameter *title-key* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *title-work* 0)           ; a path being made (4096), a name of a folder's (256), and 64 KiB of a content

;; the folder is this run's, not the machine's: a state holds none of it
(define-run-variables *title-shared-n* *titles-n* *titles-paths* *titles-sums* *titles-hi* *titles-lo* *titles-version* *titles-folder*
                      *titles-path-len* *title-slot* *title-tmd* *title-tmd-len* *title-tik* *title-has-tik* *title-key-ready*
                      *title-form* *title-key* *title-work*)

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
  "the host file named by the LEN bytes at EA, whole, to TO -> its size; or 0: there is none, 1: it is empty, past MAX or not
   to be read to its end"
  (declare (type u32 ea len to max))
  (let ((h (host-file-open ea len)))
    (declare (type s32 h))
    (if (< h 0)
        0
        (let* ((hu (wrap 32 h)) (size (host-file-size hu)) (got 1))
          (declare (type u32 hu got) (type s64 size))
          (when (and (> size 0) (<= size max) (= (host-file-read hu 0 to (wrap 32 size)) size)) (setq got (wrap 32 size)))
          (host-file-close hu)
          got))))

(defun title-file (slot which)
  "the metadata (WHICH 0) or the ticket (1) of SLOT into its buffer, by the names it may have -> TITLE-READ-FILE's"
  (declare (type u32 slot) (type u8 which))
  (let* ((p *title-work*) (dir (title-path-ea slot)) (n (aref *titles-path-len* slot))
         (to (if (= which 0) *title-tmd* *title-tik*)) (got 0))
    (declare (type u32 p dir n to got))
    (macrolet ((try (&rest pieces)
                 `(when (= got 0) (setq got (title-read-file p (title-put p (dir n) ,@pieces) to +title-tmd-max+)))))
      (if (= which 0)
          (progn
            (when (/= (aref *titles-folder* slot) +title-none+)
              (let ((dec (+ p 2048)) (k 0))
                (declare (type u32 dec k))
                (setq k (title-decimal dec (aref *titles-folder* slot)))
                (try "/tmd." (dec k))))
            (try "/title.tmd") (try "/tmd"))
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

(defun title-count ()
  "the contents of the loaded title; 0 where none is loaded"
  (if (= *title-slot* +title-none+) 0 (mem-read 16 (+ *title-tmd* #x1DE))))
(defun title-record (i) (declare (type u32 i)) (+ *title-tmd* +tmd-contents+ (* 36 i)))
(defun title-content-index (i) (declare (type u32 i)) (mem-read 16 (+ (title-record i) 4)))
(defun title-content-id (i) (declare (type u32 i)) (mem-read 32 (title-record i)))
(defun title-content-size (i) (declare (type u32 i)) (mem-read 64 (+ (title-record i) 8)))
(defun title-content-shared-p (i) (declare (type u32 i)) (logbitp 15 (mem-read 16 (+ (title-record i) 6))))
(defun title-by-index (index)
  "which record of the loaded TMD has INDEX, or +TITLE-NONE+"
  (declare (type u32 index))
  (let ((r +title-none+))
    (declare (type u32 r))
    (dotimes (i (title-count)) (when (= (title-content-index i) index) (setq r i)))
    r))

(defmacro title-no (slot &rest items)
  "0, after saying that SLOT's title is not taken, and why"
  `(let ((s ,slot))
     (declare (type u32 s))
     (say 0 "wii: titles: " (text (title-path-ea s) (aref *titles-path-len* s)) ": " ,@items ": not read")
     0))

(defun title-blob-right (slot ea n head at what)
  "are the N bytes at EA (TITLE-READ-FILE's) a signed piece of at least HEAD bytes, of a known kind, with SLOT's title AT? WHAT
   0 the metadata, 1 the ticket -> 1, or 0 with the reason said"
  (declare (type u32 slot ea n head at) (type u8 what))
  (macrolet ((no (&rest items)
               `(if (= what 0) (title-no slot "its metadata (tmd) " ,@items) (title-no slot "its ticket (tik) " ,@items))))
    (cond ((= n 0) (no "is not there"))
          ((= n 1) (no "is empty, larger than " (udec +title-tmd-max+) " bytes, or not to be read to its end"))
          ((< n 4) (no "has " (udec n) " bytes"))
          ((/= (mem-read 32 ea) +sig-rsa2048+)
           (no "has a signature of kind " (hex (mem-read 32 ea) 8) ", and only " (hex +sig-rsa2048+ 8) " is known"))
          ((< n head) (no "is cut short: it has " (udec n) " bytes of " (udec head)))
          ((or (/= (mem-read 32 (+ ea at)) (aref *titles-hi* slot)) (/= (mem-read 32 (+ ea at 4)) (aref *titles-lo* slot)))
           (no "is of the title " (hex (mem-read 32 (+ ea at)) 8) (hex (mem-read 32 (+ ea at 4)) 8) ", and its folder says "
               (hex (aref *titles-hi* slot) 8) (hex (aref *titles-lo* slot) 8)))
          (t 1))))

(defun title-same (slot ea n what)
  "keeps the SHA-1 of the N bytes at EA (0: zeros), the metadata (WHAT 0) or the ticket (1) of SLOT, while its title is taken in;
   later, are they the ones kept? -> 1, or 0 with the reason said"
  (declare (type u32 slot ea n what))
  (let ((at (+ *titles-sums* (* 40 slot) (* 20 what))) (sum *title-work*) (same 1))
    (declare (type u32 at sum) (type u8 same))
    (if (= n 0)
        (dotimes (k 5) (mem-write 32 (+ sum (* 4 k)) 0))
        (progn (sha1-start) (sha1-guest ea n) (sha1-finish-guest sum)))
    (dotimes (k 5)
      (if (= slot *titles-n*)
          (mem-write 32 (+ at (* 4 k)) (mem-read 32 (+ sum (* 4 k))))
          (when (/= (mem-read 32 (+ at (* 4 k))) (mem-read 32 (+ sum (* 4 k)))) (setq same 0))))
    (cond ((= same 1) 1)
          ((= what 0) (title-no slot "its metadata (tmd) changed since the title was taken in: its SHA-1 is " (hex (mem-read 32 sum) 8)
                                ".., and was " (hex (mem-read 32 at) 8) ".."))
          (t (title-no slot "its ticket (tik) changed since the title was taken in: its SHA-1 is " (hex (mem-read 32 sum) 8)
                       ".., and was " (hex (mem-read 32 at) 8) ".. (zeros: there is none)")))))

(defun title-load (slot)
  "the metadata and the ticket of SLOT into the buffers -> 1, or 0 with the reason said and no title loaded"
  (declare (type u32 slot))
  (when (and (= slot *title-slot*) (/= slot +title-none+)) (return-from title-load 1))
  (setq *title-slot* +title-none+ *title-key-ready* 0 *title-has-tik* 0)
  (when (>= slot +titles-max+) (return-from title-load 0))
  (let ((n (title-file slot 0)) (folder (aref *titles-folder* slot)) (len 0))
    (declare (type u32 n folder len))
    (when (= (title-blob-right slot *title-tmd* n +tmd-contents+ #x18C 0) 0) (return-from title-load 0))
    (setq len (+ +tmd-contents+ (* 36 (mem-read 16 (+ *title-tmd* #x1DE)))))
    (cond ((< n len)
           (return-from title-load (title-no slot "its metadata (tmd) is cut short: it has " (udec n) " bytes of " (udec len))))
          ((and (/= folder +title-none+) (/= folder (mem-read 16 (+ *title-tmd* #x1DC))))
           (return-from title-load (title-no slot "its metadata (tmd) is of version " (udec (mem-read 16 (+ *title-tmd* #x1DC)))
                                             ", and its folder says " (udec folder)))))
    (when (= (title-same slot *title-tmd* len 0) 0) (return-from title-load 0))
    (setq n (title-file slot 1))
    (when (/= n 0)
      (when (= (title-blob-right slot *title-tik* n +tik-size+ #x1DC 1) 0) (return-from title-load 0))
      (setq *title-has-tik* 1))
    (when (= (title-same slot *title-tik* (if (= n 0) 0 +tik-size+) 1) 0) (setq *title-has-tik* 0) (return-from title-load 0))
    ;; what follows the records, a chain of certificates, is not the metadata's
    (setq *title-tmd-len* len *title-slot* slot)
    1))

(defun title-take (slot)
  "SLOT's title as a whole: loaded, each index once, and each content that is there right -> 1, or 0 with the reason said"
  (declare (type u32 slot))
  (when (= (title-load slot) 0) (return-from title-take 0))
  (dotimes (i (title-count))
    (dotimes (k i)
      (when (= (title-content-index k) (title-content-index i))
        (return-from title-take
          (title-no slot "its contents " (hex (title-content-id k) 8) " and " (hex (title-content-id i) 8) " both have the index "
                    (udec (title-content-index i)))))))
  (let ((said 0))
    (declare (type u8 said))
    (dotimes (i (title-count))
      (let ((form (title-content-form i)))
        (declare (type u32 form))
        (cond ((= form 0))
              ((and (= form 2) (/= (title-key-missing) 0))
               (when (= said 0) (setq said 1) (title-key-say)))
              ((= (title-content-right i) 0) (return-from title-take 0))))))
  1)

(defun title-find (hi lo)
  "the slot of the title HI LO, or +TITLE-NONE+"
  (declare (type u32 hi lo))
  (let ((r +title-none+))
    (declare (type u32 r))
    (dotimes (i *titles-n*) (when (and (= (aref *titles-hi* i) hi) (= (aref *titles-lo* i) lo)) (setq r i)))
    r))

(defun title-load-id (hi lo)
  "the title HI LO loaded -> 1; or 0, and no title is loaded: it is not in the folder"
  (declare (type u32 hi lo))
  (let ((s (title-find hi lo)))
    (declare (type u32 s))
    (if (= s +title-none+) (progn (setq *title-slot* +title-none+) 0) (title-load s))))

;;; ---- the folder --------------------------------------------------------------------------------------------------

(defun title-add (dir n hi lo version)
  "a title in the folder of the N bytes at DIR, VERSION the number of the folder of its version, or +TITLE-NONE+: taken if it is
   right (TITLE-TAKE)"
  (declare (type u32 dir n hi lo version))
  (cond ((>= n +title-path+) (say 0 "wii: titles: " (text dir n) " is too long a path: left out"))
        ((>= *titles-n* +titles-max+) (say 0 "wii: titles: more than " (udec +titles-max+) ": " (text dir n) " left out"))
        ((/= (title-find hi lo) +title-none+)
         (let ((s (title-find hi lo)))
           (declare (type u32 s))
           (say 0 "wii: titles: " (text dir n) ": " (text (title-path-ea s) (aref *titles-path-len* s))
                " is the same title: not read")))
        (t (let ((s *titles-n*))
             (declare (type u32 s))
             (dotimes (i n) (mem-write 8 (+ (title-path-ea s) i) (mem-read 8 (+ dir i))))
             (setf (aref *titles-hi* s) hi (aref *titles-lo* s) lo (aref *titles-folder* s) version (aref *titles-path-len* s) n)
             (setq *title-slot* +title-none+)
             (if (= (title-take s) 1)
                 (progn (setf (aref *titles-version* s) (mem-read 16 (+ *title-tmd* #x1DC))) (setq *titles-n* (+ s 1)))
                 (setq *title-slot* +title-none+)))))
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
    (let ((ea (stage-alloc (+ (* +titles-max+ (+ +title-path+ 40)) (* 2 +title-tmd-max+) +title-work+ 4096))))
      (declare (type u32 ea))
      (when (= ea 0) (say 0 "wii: titles: no room for them in the kit's memory: none is read") (return-from titles-open 0))
      (setq *titles-paths* ea *title-tmd* (+ ea (* +titles-max+ +title-path+)) *title-tik* (+ *title-tmd* +title-tmd-max+)
            *title-work* (+ *title-tik* +title-tmd-max+) *titles-sums* (+ *title-work* +title-work+ 4096))))
  (loop while (and (> len 1) (= (mem-read 8 (+ path (- len 1))) 47)) do (setq len (- len 1)))
  (let ((name (+ *title-work* 4096)) (dir (+ *title-work* +title-work+)) (i 0) (e 0))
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
              (title-add dir n hi lo best)))))
      (setq i (+ i 1)))
    (say 1 "wii: titles: " (udec *titles-n*) " in " (text path len)))
  *titles-n*)

(defun title-hex-p (at n)
  "1 where the N letters at AT are all hexadecimal digits"
  (declare (type u32 at n))
  (let ((ok 1)) (declare (type u8 ok)) (dotimes (i n) (when (= (title-digit (mem-read 8 (+ at i)) 16) 255) (setq ok 0))) ok))

;;; ---- a content's bytes ------------------------------------------------------------------------------------------

(defun title-key-missing ()
  "what the loaded title's encrypted contents lack: 0 nothing, 1 the ticket, 2 it was made for one console, which takes that
   console's own keys too, 3 it is under another common key, 4 the common key was not given"
  (cond ((= *title-has-tik* 0) 1)
        ((/= (mem-read 32 (+ *title-tik* #x1D8)) 0) 2)
        ((/= (mem-read 8 (+ *title-tik* #x1F1)) 0) 3)
        ((= *wii-key-read* 0) 4)
        (t 0)))

(defun title-key-say ()
  "why the loaded title's encrypted contents are not read"
  (macrolet ((no (&rest items) `(title-no *title-slot* "its contents are encrypted, and " ,@items)))
    (case (title-key-missing)
      (1 (no "there is no ticket (tik) beside them"))
      (2 (no "its ticket (tik) was made for one console: the number at 1D8h is not 0, and that takes the console's own keys"))
      (3 (no "its ticket (tik) is under the common key " (udec (mem-read 8 (+ *title-tik* #x1F1))) ", and only key 0 is known"))
      (4 (no "there is no key for them: give them decrypted (.app), or --keys FILE with a line wii_common_key = 32 hex digits,"
             " from your own console"))
      (t nil)))
  nil)

(defun title-key-make ()
  "*TITLE-KEY* from the loaded ticket and the user's common key -> 1, or 0 with what is missing said"
  (cond ((= *title-key-ready* 1) 1)
        ((/= (title-key-missing) 0) (title-key-say) 0)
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

(defun title-content-open (i)
  "the host file of the content of record I -> its handle, *TITLE-FORM* 1 where it is decrypted (.app) and 2 as it was sent; or
   negative, *TITLE-FORM* 0: there is none"
  (declare (type u32 i))
  (setq *title-form* 0)
  (if (>= i (title-count))
      -1
      (let ((p *title-work*) (h -1) (id (title-content-id i)))
        (declare (type u32 p id) (type s32 h))
        (dotimes (k 4)                  ; .app in upper and lower case, then the two without it
          (when (< h 0)
            (let ((n (title-put p ((title-path-ea *title-slot*) (aref *titles-path-len* *title-slot*)) "/")))
              (declare (type u32 n))
              (title-hex (+ p n) id (if (logbitp 0 k) 0 1))
              (setq n (+ n 8))
              (when (< k 2) (setq n (+ n (title-put (+ p n) ".app"))))
              (setq h (host-file-open p n))
              (when (>= h 0) (setq *title-form* (if (< k 2) 1 2))))))
        h)))

(defun title-content-form (i)
  "the content of record I: 0 it has no file, 1 one decrypted, 2 one as it was sent"
  (declare (type u32 i))
  (let ((h (title-content-open i)))
    (declare (type s32 h))
    (when (>= h 0) (host-file-close (wrap 32 h)))
    *title-form*))

(defun title-content-read (i pos ea n)
  "N bytes (at most +TITLE-PIECE+) from POS of the content of record I to EA -> 1; or 0, said: no title is loaded, it has no such
   record, the content ends before, it is not there or not to be read"
  (declare (type u32 i ea n) (type u64 pos))
  (cond ((= *title-slot* +title-none+) (say 0 "wii: titles: a content is asked for, and no title is loaded: not read") 0)
        ((>= i (title-count))
         (title-no *title-slot* "its content number " (udec i) " is asked for, and it has " (udec (title-count))))
        ((or (> n +title-piece+) (> pos (title-content-size i)) (> n (- (title-content-size i) pos)))
         (title-no *title-slot* (udec n) " bytes from " (udec pos) " of its content " (hex (title-content-id i) 8)
                   " are asked for, and it has " (udec (title-content-size i)) ", read at most " (udec +title-piece+) " at once"))
        (t (let ((h (title-content-open i)) (ok 0))
             (declare (type s32 h) (type u8 ok))
             (cond ((= *title-form* 0)
                    (return-from title-content-read
                      (title-no *title-slot* "its content " (hex (title-content-id i) 8) " (.app) is not there")))
                   ((= *title-form* 1) (when (= (host-file-read (wrap 32 h) pos ea n) n) (setq ok 1)))
                   ((= (title-key-make) 0) (host-file-close (wrap 32 h)) (return-from title-content-read 0))
                   (t ;; CBC: a block needs the one before it; the first one, the content's index and zeros
                    (let* ((w (+ *title-work* 4352)) (from (* 16 (floor pos 16))) (skip (wrap 32 (- pos from)))
                           (len (wrap 32 (* 16 (ceiling (+ skip n) 16)))))
                      (declare (type u32 w skip len) (type u64 from))
                      (dotimes (k 16) (mem-write 8 (+ w k) 0))
                      (if (= from 0)
                          (mem-write 16 w (title-content-index i))
                          (host-file-read (wrap 32 h) (- from 16) w 16))
                      (when (= (host-file-read (wrap 32 h) from (+ w 16) len) len)
                        (aes-set-key-table *title-key* 0 128)
                        (aes-set-iv w)
                        (aes-cbc-decrypt (+ w 16) len)
                        (dotimes (k n) (mem-write 8 (+ ea k) (mem-read 8 (+ w 16 skip k))))
                        (setq ok 1)))))
             (host-file-close (wrap 32 h))
             (when (= ok 0) (title-no *title-slot* "its content " (hex (title-content-id i) 8) " ends before its size"))
             ok))))

(defun title-content-right (i)
  "is the content of record I what its metadata says, by its size and its SHA-1? -> 1, or 0 with the reason said"
  (declare (type u32 i))
  (when (>= i (title-count)) (return-from title-content-right (title-content-read i 0 0 0)))
  (let ((h (title-content-open i)) (size (title-content-size i)) (pos 0) (buf (title-buffer)) (have 0))
    (declare (type s32 h) (type u64 size pos have) (type u32 buf))
    (when (>= h 0) (setq have (host-file-size (wrap 32 h))) (host-file-close (wrap 32 h)))
    (when (and (/= *title-form* 0) (/= have (if (= *title-form* 1) size (* 16 (ceiling size 16)))))
      (return-from title-content-right
        (title-no *title-slot* "its content " (hex (title-content-id i) 8) " has " (udec have) " bytes, and its metadata says "
                  (udec size))))
    (sha1-start)
    (loop while (< pos size)
          do (let ((n (wrap 32 (min +title-piece+ (- size pos)))))
               (declare (type u32 n))
               (when (= (title-content-read i pos buf n) 0) (return-from title-content-right 0))
               (sha1-guest buf n)
               (setq pos (+ pos n))))
    (sha1-finish-guest *title-work*)
    (dotimes (k 5)
      (when (/= (mem-read 32 (+ *title-work* (* 4 k))) (mem-read 32 (+ (title-record i) 16 (* 4 k))))
        (return-from title-content-right
          (title-no *title-slot* "its content " (hex (title-content-id i) 8) " has the SHA-1 " (hex (mem-read 32 *title-work*) 8)
                    ".., and its metadata says " (hex (mem-read 32 (+ (title-record i) 16)) 8)
                    "..: it is another file, or the ticket or the key is not its own"))))
    1))

;;; ---- the shared contents ------------------------------------------------------------------------------------------

(defun title-shared-sums () "the SHA-1 of the shared contents that TITLE-SHARED's last walk met, 20 bytes each" (+ *title-work* 4352))

(defun title-shared (want)
  "the content WANT of those that titles share, each once, in the titles' order -> its record, its title loaded; or
   +TITLE-NONE+ past the last one, how many there are in *TITLE-SHARED-N*"
  (declare (type u32 want))
  (let ((n 0) (seen (title-shared-sums)))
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

(defun titles-take (titles titles-n)
  "the titles' folder of the user -> 0; or -1, said: it has no title, so it was given for nothing"
  (declare (type u32 titles titles-n))
  (cond ((= titles-n 0) 0)
        ((/= (titles-open titles titles-n) 0) 0)
        (t (say 0 "wii: --titles " (text titles titles-n) " has no title: a folder named by 16 hex digits, with its tmd in it or in"
                " a folder of its version")
           -1)))

(defun wii-files-load (titles titles-n nand nand-n nand-rw otp otp-n make make-n)
  "DI.LISP's: the titles' folder. The flash's files are the lle kit's (lle/nand.lisp)"
  (declare (type u32 titles titles-n nand nand-n nand-rw otp otp-n make make-n) (ignore nand nand-rw otp make))
  (if (= (logior nand-n otp-n make-n) 0)
      (titles-take titles titles-n)
      (progn
        (say 0 "wii: --nand, --otp and --make-nand are for the console's own firmware, which only the kit built with"
             " XSPE_MODE=lle runs; this one is built with hle")
        -1)))
