;;;; es_titles.lisp - /dev/es answers from the titles of the user's folder (--titles, title.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; With a folder the lists are the folder's, and a title in it is answered with its own metadata and ticket. The running
;;;; title keeps ios_es.lisp's words, made-up metadata, where the folder lacks it; any other is not there (-106). Without a
;;;; folder those words are all there is but for the contents: only a title of the folder has any, so a content that is
;;;; opened without one is not there, and one that a save state had open can not be read.
;;;;
;;;; The numbers, the arguments and the errors are [DOLPHIN]'s (IOS/ES/ES.h; TitleInformation.cpp, Views.cpp,
;;;; TitleContents.cpp): a call with another count of arguments, or with no place for its answer, is refused (-1017). Read access is not asked for: every title may open every content *(unverified)*.

(in-package :sys.gc)

(defconstant +es-own+ #x7ABCDEF0)       ; no answer from here

(defun es-title-put (pa from n)
  "N bytes of the kit's memory at FROM to guest PA"
  (declare (type u32 pa from n))
  (dotimes (i n) (gc-write8 (+ pa i) (mem-read 8 (+ from i))))
  nil)

(defun es-title-load (hi lo)
  "the title HI LO loaded -> 0; or what to answer"
  (declare (type u32 hi lo))
  (ios-es-sync-disc-title)
  (cond ((= (title-load-id hi lo) 1) 0)
        ((and (= hi *es-title-id-hi*) (= lo *es-title-id-lo*)) +es-own+)
        (t +fs-enoent+)))

(defun es-title-open (hi lo index)
  "the content of INDEX of the title HI LO opened -> its number, or an error"
  (declare (type u32 hi lo index))
  (let ((r (es-title-load hi lo)))
    (declare (type u32 r))
    (when (= r +es-own+) (setq r +fs-enoent+)) ; the running title, which the folder lacks
    (when (= r 0)
      (let ((rec (title-by-index index)) (slot +title-none+))
        (declare (type u32 rec slot))
        (dotimes (k +es-max-contents+) (when (and (= slot +title-none+) (= (aref *es-cfd-open* k) 0)) (setq slot k)))
        (setq r (cond ((= rec +title-none+) +ipc-einval+)
                      ((= slot +title-none+) +fs-maxfd+)
                      ((= (title-content-form rec) 0) +fs-enoent+)
                      (t (setf (aref *es-cfd-open* slot) 1 (aref *es-cfd-pos* slot) 0 (aref *es-cfd-idx* slot) index
                               (aref *es-cfd-size* slot) (wrap 32 (title-content-size rec))
                               (aref *es-cfd-hi* slot) hi (aref *es-cfd-lo* slot) lo)
                         slot)))))
    r))

(defun es-title-read (cfd pa n)
  "the next N bytes of the open content CFD to guest PA -> how many, or an error"
  (declare (type u32 cfd pa n))
  (let ((r (es-title-load (aref *es-cfd-hi* cfd) (aref *es-cfd-lo* cfd))) (pos (aref *es-cfd-pos* cfd)) (done 0))
    (declare (type u32 r pos done))
    (if (/= r 0)
        +fs-enoent+
        (let ((rec (title-by-index (aref *es-cfd-idx* cfd))) (left (min n (- (aref *es-cfd-size* cfd) pos))))
          (declare (type u32 rec left))
          (loop while (< done left)
                do (let ((k (min +title-piece+ (- left done))))
                     (declare (type u32 k))
                     (when (= (title-content-read rec (+ pos done) (title-buffer) k) 0) (return-from es-title-read +fs-enoent+))
                     (es-title-put (+ pa done) (title-buffer) k)
                     (setq done (+ done k))))
          (setf (aref *es-cfd-pos* cfd) (+ pos done))
          done))))

(defun es-title-list (tickets pa len)
  "the titles with metadata, or with a ticket (TICKETS 1): as many as LEN bytes at PA take -> how many there are"
  (declare (type u8 tickets) (type u32 pa len))
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (s *titles-n*)
      (when (or (= tickets 0) (and (= (title-load s) 1) (= *title-has-tik* 1)))
        (when (<= (* 8 (+ n 1)) len)
          (gc-write32 (+ pa (* 8 n)) (aref *titles-hi* s))
          (gc-write32 (+ pa (* 8 n) 4) (aref *titles-lo* s)))
        (setq n (+ n 1))))
    n))

(defun es-title-contents (pa len)
  "the numbers of the loaded title's contents that are there, as many as LEN bytes at PA take -> how many there are"
  (declare (type u32 pa len))
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (i (title-count))
      (when (/= (title-content-form i) 0)
        (when (<= (* 4 (+ n 1)) len) (gc-write32 (+ pa (* 4 n)) (title-content-id i)))
        (setq n (+ n 1))))
    n))

(defun es-title-view (pa)
  "the loaded metadata's view at PA: 58h bytes from 180h, the version, the count, and 16 bytes a content"
  (declare (type u32 pa))
  (es-title-put pa (+ *title-tmd* #x180) #x58)
  (es-title-put (+ pa #x58) (+ *title-tmd* #x1DC) 4)
  (dotimes (i (title-count)) (es-title-put (+ pa #x5C (* 16 i)) (title-record i) 16))
  nil)

(defun es-in-word (vec-pa k)
  "the word that the argument K of the call points to, or +TITLE-NONE+"
  (declare (type u32 vec-pa k))
  (let ((pa (ipc-vec-ptr vec-pa k)))
    (declare (type u32 pa))
    (if (or (= pa 0) (< (ipc-vec-len vec-pa k) 4)) +title-none+ (gc-read32 pa))))

(defun es-shared-sums (pa room)
  "the SHA-1 of as many shared contents as ROOM bytes at PA take: TITLE-SHARED's walk to its end leaves them all"
  (declare (type u32 pa room))
  (title-shared +title-none+)
  (es-title-put pa (title-shared-sums) (* 20 (min (floor room 20) *title-shared-n*)))
  nil)

(defun es-titles-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "the answer of the user's titles to a call of /dev/es, or +ES-OWN+"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  (let ((ins (case ioctl ((#x0C #x0E #x36) 0) ((#x09 #x0A #x0B #x0D #x0F #x10 #x12 #x14 #x34 #x37) 1) ((#x11 #x13 #x15 #x35) 2)
               ((#x23 #x24) 3) (t 255)))
        (outs (case ioctl ((#x09 #x0B #x23 #x24) 0) (t 1)))
        (contents (case ioctl ((#x09 #x0A #x0B #x23 #x24) 1) (t 0))))
    (declare (type u32 ins outs contents))
    (when (or (= ins 255) (and (= *titles-n* 0) (= contents 0))) (return-from es-titles-ioctlv +es-own+))
    (when (or (/= in-cnt ins) (/= out-cnt outs) (= vec-pa 0)) (return-from es-titles-ioctlv +ipc-einval+))
    (let* ((in (if (= ins 0) 0 (ipc-vec-ptr vec-pa 0))) (in-len (if (= ins 0) 0 (ipc-vec-len vec-pa 0)))
           (out (if (= outs 0) 0 (ipc-vec-ptr vec-pa ins))) (out-len (if (= outs 0) 0 (ipc-vec-len vec-pa ins)))
           (word (if (= ins 0) 0 (es-in-word vec-pa 0))))
      (declare (type u32 in in-len out out-len word))
      (when (or (and (= outs 1) (= out 0)) (and (/= ins 0) (= in 0))) (return-from es-titles-ioctlv +ipc-einval+))
      (macrolet ((give (v) `(if (< out-len 4) +ipc-einval+ (progn (gc-write32 out ,v) 0)))
                 (with-content (&body body)
                   `(if (or (>= word +es-max-contents+) (= (aref *es-cfd-open* word) 0)) +ipc-einval+ (progn ,@body)))
                 (with-title (&body body)
                   `(if (/= in-len 8)
                        +ipc-einval+
                        (let ((r (es-title-load word (gc-read32 (+ in 4)))))
                          (declare (type u32 r))
                          (if (= r 0) (progn ,@body) r)))))
        (case ioctl
          (#x09 (if (/= in-len 4)
                    +ipc-einval+
                    (progn (ios-es-sync-disc-title) (es-title-open *es-title-id-hi* *es-title-id-lo* word))))
          (#x24 (if (or (/= in-len 8) (/= (ipc-vec-len vec-pa 2) 4) (= (ipc-vec-ptr vec-pa 2) 0))
                    +ipc-einval+
                    (es-title-open word (gc-read32 (+ in 4)) (es-in-word vec-pa 2))))
          (#x0A (with-content (es-title-read word out out-len)))
          (#x0B (with-content (setf (aref *es-cfd-open* word) 0) 0))
          (#x23 (if (or (< (ipc-vec-len vec-pa 1) 4) (< (ipc-vec-len vec-pa 2) 4) (= (ipc-vec-ptr vec-pa 1) 0)
                        (= (ipc-vec-ptr vec-pa 2) 0))
                    +ipc-einval+
                    (es-seek-content word (es-in-word vec-pa 1) (es-in-word vec-pa 2))))
          ((#x0C #x0E) (give (es-title-list (if (= ioctl #x0C) 1 0) 0 0)))
          ((#x0D #x0F) (es-title-list (if (= ioctl #x0D) 1 0) out out-len) 0)
          (#x10 (with-title (give (es-title-contents 0 0))))
          (#x11 (with-title (es-title-contents out out-len) 0))
          (#x12 (let ((r (with-title (give *title-has-tik*)))) (declare (type u32 r)) (if (= r +fs-enoent+) (give 0) r)))
          (#x13 (with-title
                  (cond ((= *title-has-tik* 0) +fs-enoent+)
                        ((< out-len +es-tikview-size+) +ipc-einval+)
                        (t (gc-write32 out 0)
                           (gc-write8 out (mem-read 8 (+ *title-tik* #x1BC)))
                           (es-title-put (+ out 4) (+ *title-tik* #x1D0) #xD4)
                           0))))
          (#x14 (with-title (give (+ #x5C (* 16 (title-count))))))
          (#x15 (with-title (if (< out-len (+ #x5C (* 16 (title-count)))) +ipc-einval+ (progn (es-title-view out) 0))))
          (#x34 (with-title (give *title-tmd-len*)))
          (#x35 (with-title (if (/= out-len *title-tmd-len*) +ipc-einval+ (progn (es-title-put out *title-tmd* out-len) 0))))
          (#x36 (title-shared +title-none+) (give *title-shared-n*))
          (#x37 (es-shared-sums out out-len) 0)
          (t +es-own+))))))
