;;;; psf.lisp - PARAM.SFO (PSF): the little-endian key/value table of Sony game metadata.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A PSF is little-endian: a 20-byte header ("\0PSF", version, key table
;;;; offset, data table offset, entry count), then 16-byte entries (key
;;;; offset u16, format u16, length u32, maximum length u32, data offset u32).
;;;; Formats: 0x0004 a UTF-8 string without its NUL, 0x0204 a NUL-terminated
;;;; UTF-8 string, 0x0404 an unsigned 32-bit integer. Layout facts from
;;;; RPCS3's Loader/PSF.cpp [RPCS3].
;;;;
;;;; Shared by the PS3 loader and LV2 HLE (cellGame, cellSaveData,
;;;; _sys_process_get_paramsfo) and the run loop's window-title reader
;;;; (src/run/machine.lisp: TITLE-SFO-ID, used by PS3, PS4, PS5 and PSP).

(in-package :lib)

(defconstant psf-magic #x46535000)     ; "\0PSF" read little-endian
(defconstant psf-fmt-utf8-special #x0004)
(defconstant psf-fmt-utf8 #x0204)
(defconstant psf-fmt-int #x0404)

(defun psf-check (base size)
  "FMT-OK when the SIZE bytes at BASE hold a PSF whose header and tables fit, else FMT-E-FORMAT"
  (declare (type u32 base size))
  (if (and (>= size 20) (= (le32 base) psf-magic)
           (<= (+ 20 (* 16 (le32 (+ base 16)))) size)
           (<= (le32 (+ base 8)) size)
           (<= (le32 (+ base 12)) size))
      fmt-ok
      fmt-e-format))

(defun psf-count (base) (declare (type u32 base)) (le32 (+ base 16)))
(defun psf-entry-at (base i) (declare (type u32 base i)) (+ base 20 (* 16 i)))

(defun psf-key (base entry)
  (declare (type u32 base entry))
  (+ base (le32 (+ base 8)) (le16 entry)))

(defun psf-format (entry) (declare (type u32 entry)) (le16 (+ entry 2)))

(defun psf-value (base entry)
  (declare (type u32 base entry))
  (+ base (le32 (+ base 12)) (le32 (+ entry 12))))

(defun psf-length (base entry)
  "the value's length in bytes; a UTF-8 string's without its NUL"
  (declare (type u32 base entry))
  (let ((len (le32 (+ entry 4))))
    (if (= (psf-format entry) psf-fmt-utf8)
        (cstr-len (psf-value base entry) len)
        len)))

(defun psf-int (base entry)
  (declare (type u32 base entry))
  (le32 (psf-value base entry)))

(defun psf-find (base key len)
  "the entry address in PSF at BASE whose key matches the LEN guest bytes at KEY, or 0"
  (declare (type u32 base key len))
  (dotimes (i (psf-count base) 0)
    (let* ((e (psf-entry-at base i)) (k (psf-key base e)))
      (when (and (= (mem-read 8 (+ k len)) 0)
                 (dotimes (j len t)
                   (unless (= (mem-read 8 (+ k j)) (mem-read 8 (+ key j))) (return nil))))
        (return e)))))

(defun psf-find-bounded (base size key len)
  "like PSF-FIND, validating BASE/SIZE and checking key bounds against SIZE -> entry address or 0"
  (declare (type u32 base size key len))
  (if (/= (psf-check base size) fmt-ok)
      0
      (let ((keys-off (le32 (+ base 8))))
        (declare (type u32 keys-off))
        (dotimes (i (psf-count base) 0)
          (let* ((e (psf-entry-at base i))
                 (koff (le16 e))
                 (k (+ base keys-off koff)))
            (declare (type u32 e koff k))
            (when (and (<= koff (- size keys-off))
                       (<= (+ len 1) (- (- size keys-off) koff))
                       (= (mem-read 8 (+ k len)) 0)
                       (dotimes (j len t)
                         (unless (= (mem-read 8 (+ k j)) (mem-read 8 (+ key j))) (return nil))))
              (return e)))))))

(defmacro psf-entry (base key)
  (let ((b (gensym "BASE")) (i (gensym "I")) (e (gensym "E")) (k (gensym "K")))
    `(let ((,b ,base))
       (dotimes (,i (psf-count ,b) 0)
         (let* ((,e (psf-entry-at ,b ,i)) (,k (psf-key ,b ,e)))
           (when (and (bytes= ,k ,key) (= (mem-read 8 (+ ,k ,(length key))) 0))
             (return ,e)))))))

(defmacro psf-entry-bounded (base size key)
  "like PSF-ENTRY, validating BASE/SIZE and checking key bounds against SIZE (no scratch buffer) -> entry address or 0"
  (let ((b (gensym "BASE")) (sz (gensym "SIZE")) (koff0 (gensym "KEYS"))
        (i (gensym "I")) (e (gensym "E")) (koff (gensym "KOFF")) (k (gensym "K"))
        (klen (length key)))
    `(let ((,b ,base) (,sz ,size))
       (declare (type u32 ,b ,sz))
       (if (/= (psf-check ,b ,sz) fmt-ok)
           0
           (let ((,koff0 (le32 (+ ,b 8))))
             (declare (type u32 ,koff0))
             (dotimes (,i (psf-count ,b) 0)
               (let* ((,e (psf-entry-at ,b ,i)) (,koff (le16 ,e)) (,k (+ ,b ,koff0 ,koff)))
                 (declare (type u32 ,e ,koff ,k))
                 (when (and (<= ,koff (- ,sz ,koff0))
                            (<= ,(+ klen 1) (- (- ,sz ,koff0) ,koff))
                            (bytes= ,k ,key)
                            (= (mem-read 8 (+ ,k ,klen)) 0))
                   (return ,e)))))))))

(defun psf-copy-string (base entry dst max)
  "copy the string of ENTRY (or nothing when ENTRY = 0) to DST, NUL-terminated, truncated to MAX bytes in all"
  (declare (type u32 base entry dst max))
  (when (> max 0)
    (let ((n 0))
      (declare (type u32 n))
      (when (/= entry 0)
        (let* ((src (psf-value base entry))
               (len (cstr-len src (min (le32 (+ entry 4)) (- max 1)))))
          (declare (type u32 src len))
          (guest-move dst src len)
          (setq n len)))
      (mem-write 8 (+ dst n) 0)))
  nil)

;; print an entry: "psf: KEY VALUE" (nothing when missing)
(defmacro psf-say (base key)
  (let ((b (gensym "BASE")) (e (gensym "E")))
    `(let* ((,b ,base) (,e (psf-entry ,b ,key)))
       (when (/= ,e 0)
         (if (= (psf-format ,e) psf-fmt-int)
             (say 1 ,(format nil "psf: ~A " key) (hex (psf-int ,b ,e) 8))
             (say 1 ,(format nil "psf: ~A " key) (text (psf-value ,b ,e) (psf-length ,b ,e))))))))

;; (psf-build dst ("KEY" :int form) ("KEY" :str ea-form max) ...) with keys in ascending order:
;; write the PSF at DST -> its byte size (a constant)
(defmacro psf-build (dst &rest entries)
  (let* ((n (length entries))
         (key-start (+ 20 (* 16 n)))
         (key-bytes (reduce #'+ (mapcar (lambda (e) (1+ (length (first e)))) entries)))
         (data-start (* 4 (ceiling (+ key-start key-bytes) 4)))
         (d (gensym "DST")) (forms nil) (koff 0) (doff 0))
    (loop for e in entries for i from 0 do
      (destructuring-bind (key kind form &optional (max 4)) e
        (let ((ent (+ 20 (* 16 i))) (s (gensym "SRC")) (len (gensym "LEN")))
          (push `(progn (put-literal (+ ,d ,(+ key-start koff)) ,key)
                        (mem-write 8 (+ ,d ,(+ key-start koff (length key))) 0))
                forms)
          (push `(mem-write 16 (+ ,d ,ent) ,koff :le) forms)
          (push `(mem-write 16 (+ ,d ,(+ ent 2)) ,(if (eq kind :int) psf-fmt-int psf-fmt-utf8) :le) forms)
          (push `(mem-write 32 (+ ,d ,(+ ent 8)) ,max :le) forms)
          (push `(mem-write 32 (+ ,d ,(+ ent 12)) ,doff :le) forms)
          (if (eq kind :int)
              (push `(progn (mem-write 32 (+ ,d ,(+ ent 4)) 4 :le)
                            (mem-write 32 (+ ,d ,(+ data-start doff)) ,form :le))
                    forms)
              (push `(let* ((,s ,form) (,len (cstr-len ,s ,(- max 1))))
                       (declare (type u32 ,s ,len))
                       (mem-write 32 (+ ,d ,(+ ent 4)) (+ ,len 1) :le)
                       (guest-zero (+ ,d ,(+ data-start doff)) ,max)
                       (guest-move (+ ,d ,(+ data-start doff)) ,s ,len))
                    forms))
          (incf koff (1+ (length key)))
          (incf doff max))))
    `(let ((,d ,dst))
       (declare (type u32 ,d))
       (guest-zero ,d ,data-start)
       (mem-write 32 ,d psf-magic :le)
       (mem-write 32 (+ ,d 4) #x101 :le)
       (mem-write 32 (+ ,d 8) ,key-start :le)
       (mem-write 32 (+ ,d 12) ,data-start :le)
       (mem-write 32 (+ ,d 16) ,n :le)
       ,@(reverse forms)
       ,(+ data-start doff))))
