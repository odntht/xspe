;;;; bu.lisp - the HLE BIOS's memory card files: the devices "bu00:" (slot 1) and "bu10:" (slot 2).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "BIOS Memory Card Functions": a card's files are opened, read,
;;;; written and found through the file functions; a file's size, whole
;;;; 2000h-byte blocks, is given when it is made (open's bit 9, the count in
;;;; bits 16-31) and never changes; reads and writes move whole 80h-byte
;;;; sectors from a position aligned to 80h; with open's bit 15 a read or a
;;;; write is asynchronous and its end is an event ("Memory Card - Higher
;;;; Level File/Device Events": class FD spec 4, F4000001h spec 4). "Memory
;;;; Card Data Format": frames 1 to 15 of block 0 describe blocks 1 to 15,
;;;; state 51h the first block of a file (its size and its name of up to 20
;;;; characters there), 52h a middle one, 53h the last, A0h free, A1h-A3h
;;;; deleted; the index of the file's next block, FFFFh at its last; the
;;;; frame's checksum at 7Fh. "BIOS File Functions": firstfile2's "?" (any one
;;;; character, also in the other functions) and "*" (anything after), the
;;;; direntry, the error numbers. [OPENBIOS] card/device.c is the second
;;;; reference: a new file takes the free blocks in order, "*" is read as "?"
;;;; up to the 20th character, a name matches when each of its characters is
;;;; the pattern's or "?" and the pattern ends there or goes on with "?".
;;;;
;;;; The frames are card.lisp's (*CARD-DATA*), each written back to the card's
;;;; file as it changes. Every function ends at once, as the sector functions
;;;; do here; an asynchronous transfer raises its events for the next
;;;; interrupt. A slot without a card, or a card without "MC" in its header,
;;;; fails with error 10h.

(in-package :sys.ps1.bios)

(defconstant bu-free-mask #xF0)         ; a directory state's 4 bits for free (A0h-A3h) or used (50h-53h)

(defun bu-slot (s)
  "the slot the guest path S names (\"bu00:\" 0, \"bu10:\" 1), 2 for a multitap's card (\"bu01:\" ..., none
   here), or 3 when S is no card's"
  (declare (type u32 s))
  (if (and (= (logior (rd8 s) 32) 98) (= (logior (rd8 (+ s 1)) 32) 117)
           (or (= (rd8 (+ s 2)) 48) (= (rd8 (+ s 2)) 49)) (>= (rd8 (+ s 3)) 48) (<= (rd8 (+ s 3)) 51)
           (= (rd8 (+ s 4)) 58))
      (if (= (rd8 (+ s 3)) 48) (- (rd8 (+ s 2)) 48) 2)
      3))

(defun bu-dir (p i)
  "the offset in *CARD-DATA* of slot P's directory frame for block I+1"
  (declare (type u32 p i))
  (+ (* p card-bytes) (* (+ i 1) 128)))

(defun bu-state (p i) (declare (type u32 p i)) (aref *card-data* (bu-dir p i)))

(defun bu-u32 (o)
  (declare (type u32 o))
  (logior (aref *card-data* o) (ash (aref *card-data* (+ o 1)) 8) (ash (aref *card-data* (+ o 2)) 16)
          (ash (aref *card-data* (+ o 3)) 24)))

(defun bu-set-u32 (o v)
  (declare (type u32 o v))
  (dotimes (k 4) (setf (aref *card-data* (+ o k)) (logand (ash v (* -8 k)) #xFF)))
  nil)

(defun bu-next (p i)
  (declare (type u32 p i))
  (logior (aref *card-data* (+ (bu-dir p i) 8)) (ash (aref *card-data* (+ (bu-dir p i) 9)) 8)))

(defun bu-save-dir (p i)
  "slot P's directory frame for block I+1: its checksum, then the card's file"
  (declare (type u32 p i))
  (card-frame-checksum p (+ i 1))
  (card-save-frame p (+ i 1))
  nil)

(defun bu-ready-p (p)
  "slot P holds a formatted card"
  (declare (type u32 p))
  (and (< p 2) (= (aref *card-on* p) 1)
       (= (aref *card-data* (* p card-bytes)) 77) (= (aref *card-data* (+ (* p card-bytes) 1)) 67)))

(defun bu-set-pattern (name star)
  "*BU-PATTERN* from the guest string NAME (past the device), at most 20 characters; with STAR 1 a \"*\" ends it
   with \"?\" up to the 20th"
  (declare (type u32 name star))
  (let ((n 0))
    (declare (type u32 n))
    (loop while (and (< n 20) (/= (rd8 (+ name n)) 0) (not (and (= star 1) (= (rd8 (+ name n)) 42)))) do
      (setf (aref *bu-pattern* n) (rd8 (+ name n)))
      (setq n (+ n 1)))
    (when (and (= star 1) (< n 20) (= (rd8 (+ name n)) 42))
      (loop while (< n 20) do (setf (aref *bu-pattern* n) 63) (setq n (+ n 1))))
    (setf (aref *bu-pattern* n) 0))
  nil)

(defun bu-match-p (p i)
  "the name in slot P's entry I matches *BU-PATTERN*"
  (declare (type u32 p i))
  (let ((o (+ (bu-dir p i) 10)) (k 0) (ok 1))
    (declare (type u32 o k ok))
    (loop while (and (= ok 1) (< k 21) (/= (aref *card-data* (+ o k)) 0)) do
      (unless (or (= (aref *bu-pattern* (min k 20)) 63) (= (aref *bu-pattern* (min k 20)) (aref *card-data* (+ o k))))
        (setq ok 0))
      (setq k (+ k 1)))
    (and (= ok 1) (> k 0) (or (>= k 20) (= (aref *bu-pattern* k) 0) (= (aref *bu-pattern* k) 63)))))

(defun bu-find (p from)
  "the first file of slot P from entry FROM whose name matches *BU-PATTERN* -> its entry, or #xFFFFFFFF"
  (declare (type u32 p from))
  (let ((r #xFFFFFFFF))
    (declare (type u32 r))
    (loop for i from from below 15 do
      (when (and (= r #xFFFFFFFF) (= (bu-state p i) #x51) (bu-match-p p i))
        (setq r i)))
    r))

(defun bu-create (p blocks)
  "a file named *BU-PATTERN* of BLOCKS blocks (one at least) in slot P's first free blocks -> its first entry,
   or #xFFFFFFFF when they are fewer"
  (declare (type u32 p blocks))
  (let ((free 0) (want (max blocks 1)) (first #xFFFFFFFF) (prev 0) (n 0))
    (declare (type u32 free want first prev n))
    (dotimes (i 15) (when (= (logand (bu-state p i) bu-free-mask) #xA0) (setq free (+ free 1))))
    (if (> want free)
        #xFFFFFFFF
        (progn
          (dotimes (i 15)
            (when (and (< n want) (= (logand (bu-state p i) bu-free-mask) #xA0))
              (let ((o (bu-dir p i)))
                (dotimes (k 127) (setf (aref *card-data* (+ o k)) 0))
                (setf (aref *card-data* o) (cond ((= n 0) #x51) ((= (+ n 1) want) #x53) (t #x52))
                      (aref *card-data* (+ o 8)) #xFF (aref *card-data* (+ o 9)) #xFF)
                (if (= n 0)
                    (progn
                      (setq first i)
                      (bu-set-u32 (+ o 4) (* blocks #x2000))
                      (let ((end 0))
                        (declare (type u32 end))
                        (dotimes (k 20)
                          (when (= (aref *bu-pattern* k) 0) (setq end 1))
                          (setf (aref *card-data* (+ o 10 k)) (if (= end 1) 0 (aref *bu-pattern* k))))))
                    (let ((po (bu-dir p prev)))
                      (setf (aref *card-data* (+ po 8)) i (aref *card-data* (+ po 9)) 0)
                      (bu-save-dir p prev)))
                (setq prev i n (+ n 1)))))
          (bu-save-dir p prev)
          first))))

(defun bu-open (name mode)
  "open (B(32h), A(00h)) of a card file: MODE bit 9 makes it with bits 16-31 blocks -> a descriptor, or -1"
  (declare (type u32 name mode))
  (let ((p (bu-slot name)))
    (if (not (bu-ready-p p))
        (file-fail ferr-general)
        (progn
          (bu-set-pattern (+ name 5) 0)
          (let ((e (bu-find p 0)) (fd #xFFFFFFFF))
            (declare (type u32 e fd))
            (loop for i from 2 below max-fds do (when (and (= fd #xFFFFFFFF) (= (aref *fd-used* i) 0)) (setq fd i)))
            (cond ((= fd #xFFFFFFFF) (file-fail ferr-nofds))
                  ((and (logbitp 9 mode) (/= e #xFFFFFFFF)) (file-fail ferr-exists))
                  ((and (not (logbitp 9 mode)) (= e #xFFFFFFFF)) (file-fail ferr-notfound))
                  (t
                   (when (logbitp 9 mode) (setq e (bu-create p (logand (ash mode -16) #xFFFF))))
                   (if (= e #xFFFFFFFF)
                       (file-fail ferr-nospace)
                       (progn
                         (setf (aref *fd-used* fd) 1 (aref *fd-dev* fd) (+ p 1) (aref *fd-mode* fd) mode
                               (aref *fd-lba* fd) e (aref *fd-size* fd) (bu-u32 (+ (bu-dir p e) 4))
                               (aref *fd-pos* fd) 0 (aref *fd-err* fd) 0)
                         fd)))))))))

(defun bu-changed (p)
  "slot P's card is another since a state was loaded: its open files have no byte left to read or write (their entries
   were the other card's), and a search on it is over"
  (declare (type u32 p))
  (dotimes (fd max-fds)
    (when (and (/= (aref *fd-used* fd) 0) (= (aref *fd-dev* fd) (+ p 1))) (setf (aref *fd-size* fd) 0)))
  (when (= *bu-find-slot* p) (setq *bu-find-slot* 2))
  nil)

(defun bu-frame (p e sector)
  "the card frame of a file's SECTOR (80h bytes from its start), its first block at entry E of slot P"
  (declare (type u32 p e sector))
  (let ((b e))
    (declare (type u32 b))
    (dotimes (k (floor sector 64)) (setq b (logand (bu-next p b) #xFF)))
    (+ (* (+ b 1) 64) (mod sector 64))))

(defun bu-transfer (fd buf len write)
  "read (WRITE 0) or write (1) of LEN bytes at BUF, whole sectors from the descriptor's position -> the bytes
   moved, 0 for an asynchronous one (its events raised), or -1"
  (declare (type u32 fd buf len write))
  (let* ((p (- (aref *fd-dev* fd) 1)) (pos (aref *fd-pos* fd)) (size (aref *fd-size* fd)))
    (if (or (/= (logand pos #x7F) 0) (>= pos size) (not (bu-ready-p p)))
        (progn (setf (aref *fd-err* fd) ferr-align) (file-fail ferr-align))
        (let ((n (min (ash len -7) (ash (- size pos) -7))) (e (aref *fd-lba* fd)))
          (declare (type u32 n e))
          (dotimes (k n)
            (let ((o (+ (* p card-bytes) (* 128 (bu-frame p e (+ (ash pos -7) k))))))
              (if (= write 1)
                  (progn
                    (dotimes (i 128) (setf (aref *card-data* (+ o i)) (rd8 (+ buf (* 128 k) i))))
                    (card-save-frame p (floor (- o (* p card-bytes)) 128)))
                  (dotimes (i 128) (wr8 (+ buf (* 128 k) i) (aref *card-data* (+ o i)))))))
          (setf (aref *fd-pos* fd) (+ pos (* 128 n)))
          (if (logbitp 15 (aref *fd-mode* fd))
              (progn (post-event evclass-swcard evspec-ioe) (post-event fd evspec-ioe) 0)
              (* 128 n))))))

(declaim (notinline card-done))
(defun card-done (port) (declare (type u32 port) (ignore port)) nil)   ; calls.lisp

(defun bu-firstfile (name dirent)
  "firstfile2 (B(42h)) on a card -> DIRENT filled with the first file matching NAME, or 0. It reads the card's
   directory, whose transfers end with the card events ([PSXSPX] \"Memory Card - Higher Level File/Device
   Events\", \"Lower Level Hardware I/O Events\": F4000001h and F0000011h, spec 4 done, 100h without a card)"
  (declare (type u32 name dirent))
  (let ((p (bu-slot name)))
    (when (< p 2) (card-done (* p #x10)))
    (setq *bu-find-slot* 2)
    (if (not (bu-ready-p p))
        0
        (progn
          (bu-set-pattern (+ name 5) 1)
          (setq *bu-find-slot* p)
          (bu-dirent p 0 dirent)))))

(defun bu-dirent (p from dirent)
  "the next match of slot P from entry FROM into DIRENT (name, attribute 50h, size, first sector) -> DIRENT or 0"
  (declare (type u32 p from dirent))
  (let ((e (bu-find p from)))
    (if (= e #xFFFFFFFF)
        (progn (setq *bu-find-slot* 2) 0)
        (let ((o (bu-dir p e)) (end 0))
          (declare (type u32 end))
          (setq *bu-find-index* e)
          (wr32 (+ dirent #x14) (logand (bu-state p e) bu-free-mask))
          (wr32 (+ dirent #x18) (bu-u32 (+ o 4)))
          (wr32 (+ dirent #x1C) 0)
          (wr32 (+ dirent #x20) (* (+ e 1) 64))
          (wr32 (+ dirent #x24) 0)
          ;; the name last, up to its 00h, as [OPENBIOS] strcpy's it: a name of 20 characters ends in the
          ;; attribute's low byte, so a guest's strcmp sees it end there
          (dotimes (k 21)
            (when (= end 0)
              (let ((c (if (< k 20) (aref *card-data* (+ o 10 k)) 0)))
                (wr8 (+ dirent k) c)
                (when (= c 0) (setq end 1)))))
          dirent))))

(defun bu-nextfile (dirent)
  "nextfile (B(43h)) after a firstfile2 on a card -> DIRENT or 0"
  (declare (type u32 dirent))
  (if (or (>= *bu-find-slot* 2) (not (bu-ready-p *bu-find-slot*)))
      0
      (bu-dirent *bu-find-slot* (+ *bu-find-index* 1) dirent)))

(defun bu-erase (name)
  "erase (B(45h)): the file's blocks become deleted (51h-53h to A1h-A3h) -> 1, or 0"
  (declare (type u32 name))
  (let ((p (bu-slot name)))
    (if (not (bu-ready-p p))
        (progn (file-fail ferr-general) 0)
        (progn
          (bu-set-pattern (+ name 5) 0)
          (let ((e (bu-find p 0)) (n 0))
            (declare (type u32 e n))
            (if (= e #xFFFFFFFF)
                (progn (file-fail ferr-notfound) 0)
                (progn
                  (loop while (and (< e 15) (< n 15)) do
                    (let ((next (bu-next p e)))
                      (setf (aref *card-data* (bu-dir p e)) (+ (bu-state p e) #x50))
                      (bu-save-dir p e)
                      (setq e (if (= next #xFFFF) 15 next) n (+ n 1))))
                  1)))))))

(defun bu-rename (old new)
  "rename (B(44h)) on one card -> 1, or 0 (no such file, the new name taken, another device)"
  (declare (type u32 old new))
  (let ((p (bu-slot old)))
    (cond ((not (bu-ready-p p)) (file-fail ferr-general) 0)
          ((/= (bu-slot new) p) (file-fail #x12) 0)
          (t
           (bu-set-pattern (+ new 5) 0)
           (if (/= (bu-find p 0) #xFFFFFFFF)
               (progn (file-fail ferr-exists) 0)
               (progn
                 (bu-set-pattern (+ old 5) 0)
                 (let ((e (bu-find p 0)))
                   (if (= e #xFFFFFFFF)
                       (progn (file-fail ferr-notfound) 0)
                       (let ((o (bu-dir p e)) (end 0))
                         (declare (type u32 end))
                         (dotimes (k 20)
                           (let ((c (if (= end 1) 0 (rd8 (+ new 5 k)))))
                             (when (= c 0) (setq end 1))
                             (setf (aref *card-data* (+ o 10 k)) c)))
                         (bu-save-dir p e)
                         1)))))))))

(defun bu-format (name)
  "format (B(41h)) of a card: block 0 blank, every file gone -> 1, or 0"
  (declare (type u32 name))
  (let ((p (bu-slot name)))
    (if (or (>= p 2) (= (aref *card-on* p) 0))
        (progn (file-fail ferr-general) 0)
        (progn
          (card-blank-dir p)
          (dotimes (f 64) (card-save-frame p f))
          1))))
