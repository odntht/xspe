;;;; keyfile.lisp - a keys file, lines "name = hex digits": staged whole from the host, a key found by its name.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The keys a user dumps from a console come as text, one rule for every
;;;; machine that reads them: the Switch's prod.keys and title.keys
;;;; (Lockpick_RCM's: src/os/horizon/loader/keys.lisp), a Switch keys file at
;;;; the SoC's boot (src/sys/nx/soc/boot.lisp), the 3DS's aes_keys.txt
;;;; (Azahar's: src/sys/ctr/loader/crypt.lisp), the Wii's common key
;;;; (src/sys/gc/di.lisp). A line is a name, then =,
;;;; spaces and tabs around both, then the key's hex digits to the line's end
;;;; (spaces and a CR after them taken); any other line (a comment, a
;;;; section, a value that is no key) is passed by. A name is compared
;;;; without case. The first line of a name is its value: a file that holds
;;;; a retail console's block, then a dev console's, keeps the retail keys.
;;;; A later line that gives an asked name another value is said, once for
;;;; each name of a file read: the name, the first line, the later ones and
;;;; which is taken, never a value (they are keys). Values that differ only in
;;;; the case of their digits are the same key, and say nothing.
;;;;
;;;; (keyfile-stage path len max): the host file the LEN bytes at PATH name,
;;;; read whole into the staging area -> its address, 0 when it is not read
;;;; (*KEYFILE-STATE* says why); its length in *KEYFILE-LEN*. The path is
;;;; kept after the text, for what KEYFILE-FIND says. The caller zeroes the
;;;; text when it no longer needs it (guest-zero).
;;;; (keyfile-find text len name name-len out nbytes): NAME's key in the
;;;; staged TEXT, its NBYTES bytes to OUT -> 1; 0 when no line names it; -1
;;;; when its line's value is not NBYTES * 2 hex digits.

(in-package :lib)

(declaim (type u32 *keyfile-len*) (type (signed-byte 64) *keyfile-size*) (type (signed-byte 32) *keyfile-state*))
(defparameter *keyfile-len* 0)
(defparameter *keyfile-size* 0)          ; the file's size, when it is not one KEYFILE-STAGE takes
;; 1 read; -2 it cannot be opened, -3 its size (*KEYFILE-SIZE*) is not from 1 to the most asked, -4 it could not be
;; read whole
(defparameter *keyfile-state* 0)

;; the files KEYFILE-STAGE read, the last +KEYFILE-FILES+: each one's text and the path kept after it
(defconstant +keyfile-files+ 4)
;; the names a later line was said of: each one's first line, by its address (the text's plus the line's offset).
;; Past +KEYFILE-SAID-MAX+ names a file's message is said at each asking, never held back
(defconstant +keyfile-said-max+ 64)
(declaim (type (simple-array u32 (4)) *keyfile-texts* *keyfile-paths* *keyfile-path-lens*)
         (type (simple-array u32 (64)) *keyfile-said*)
         (type u32 *keyfile-next* *keyfile-said-n* *keyfile-v0* *keyfile-v1*))
(defparameter *keyfile-texts* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *keyfile-paths* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *keyfile-path-lens* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *keyfile-next* 0)
(defparameter *keyfile-said* (make-array 64 :element-type 'u32 :initial-element 0))
(defparameter *keyfile-said-n* 0)
;; the value KEYFILE-LINE-NAMES found: the offset of its first digit, and past its last
(defparameter *keyfile-v0* 0)
(defparameter *keyfile-v1* 0)

(defun keyfile-forget-range (ea end)
  "the names said of a text that lay from EA to END taken off *KEYFILE-SAID*: a file read there now is another"
  (declare (type u32 ea end))
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (i *keyfile-said-n*)
      (let ((a (aref *keyfile-said* i)))
        (declare (type u32 a))
        (unless (and (>= a ea) (< a end))
          (setf (aref *keyfile-said* n) a)
          (setq n (+ n 1)))))
    (setq *keyfile-said-n* n))
  nil)

(defun keyfile-stage (path len max)
  "the host file named by the LEN bytes at PATH, staged whole -> its address (its length in *KEYFILE-LEN*), or 0
   with *KEYFILE-STATE* below 0: -2 cannot be opened, -3 not 1 to MAX bytes (its size in *KEYFILE-SIZE*), -4 not
   read whole"
  (declare (type u32 path len max))
  (let ((h (host-file-open path len)) (text 0))
    (declare (type (signed-byte 32) h) (type u32 text))
    (setq *keyfile-state* -2 *keyfile-len* 0)
    (when (>= h 0)
      (let ((size (host-file-size (wrap 32 h))))
        (declare (type (signed-byte 64) size))
        (setq *keyfile-size* size)
        (if (or (<= size 0) (> size max))
            (setq *keyfile-state* -3)
            (let ((ea (stage-alloc (+ (wrap 32 size) len))))
              (declare (type u32 ea))
              (if (and (/= ea 0) (= (host-file-read (wrap 32 h) 0 ea (wrap 32 size)) size))
                  (let ((k *keyfile-next*))
                    (declare (type u32 k))
                    (setq text ea *keyfile-len* (wrap 32 size) *keyfile-state* 1)
                    ;; the path after the text: KEYFILE-FIND names the file it speaks of
                    (guest-move (+ ea *keyfile-len*) path len)
                    (keyfile-forget-range ea (+ ea *keyfile-len* len))
                    (dotimes (i +keyfile-files+)
                      (when (= (aref *keyfile-texts* i) ea) (setq k i)))
                    (setf (aref *keyfile-texts* k) ea (aref *keyfile-paths* k) (+ ea *keyfile-len*)
                          (aref *keyfile-path-lens* k) len)
                    (when (= k *keyfile-next*) (setq *keyfile-next* (mod (+ k 1) +keyfile-files+))))
                  (setq *keyfile-state* -4))))
        (host-file-close (wrap 32 h))))
    text))

(defun keyfile-hex (c)
  "the value of the hex digit C, 16 when it is none"
  (declare (type u32 c))
  (cond ((and (>= c 48) (<= c 57)) (- c 48))
        ((and (>= c 97) (<= c 102)) (- c 87))
        ((and (>= c 65) (<= c 70)) (- c 55))
        (t 16)))

(defmacro keyfile-blank-p (c) `(let ((b ,c)) (or (= b 32) (= b 9))))

(defun keyfile-line-names (text at e name name-len)
  "1 when TEXT's line from AT to E (its LF, or the text's end) names NAME (NAME-LEN bytes), its value's bounds then
   in *KEYFILE-V0* and *KEYFILE-V1* (the blanks and a CR around it taken off); else 0"
  (declare (type u32 text at e name name-len))
  (let ((i at) (r 0))
    (declare (type u32 i r))
    (loop while (and (< i e) (keyfile-blank-p (mem-read 8 (+ text i)))) do (setq i (+ i 1)))
    (when (<= (+ i name-len) e)
      (let ((same 1))
        (declare (type u32 same))
        (dotimes (k name-len)
          (when (/= (upcase8 (mem-read 8 (+ text i k))) (upcase8 (mem-read 8 (+ name k)))) (setq same 0)))
        (when (= same 1)
          (let ((j (+ i name-len)))
            (declare (type u32 j))
            (loop while (and (< j e) (keyfile-blank-p (mem-read 8 (+ text j)))) do (setq j (+ j 1)))
            ;; = ends the name: a longer name that starts with this one is another key
            (when (and (< j e) (= (mem-read 8 (+ text j)) 61))
              (setq j (+ j 1))
              (loop while (and (< j e) (keyfile-blank-p (mem-read 8 (+ text j)))) do (setq j (+ j 1)))
              (let ((end e))
                (declare (type u32 end))
                (loop while (and (> end j) (<= (mem-read 8 (+ text (- end 1))) 32)) do (setq end (- end 1)))
                (setq *keyfile-v0* j *keyfile-v1* end r 1)))))))
    r))

(defun keyfile-value (text v0 v1 out nbytes)
  "the value from V0 to V1 in TEXT, NBYTES * 2 hex digits, as NBYTES bytes to OUT -> 1, else -1"
  (declare (type u32 text v0 v1 out nbytes))
  (let ((d 0))
    (declare (type u32 d))
    (loop while (and (< (+ v0 d) v1) (< (keyfile-hex (mem-read 8 (+ text v0 d))) 16)) do (setq d (+ d 1)))
    (if (or (/= d (* 2 nbytes)) (/= (+ v0 d) v1))
        -1
        (progn
          (dotimes (k nbytes)
            (mem-write 8 (+ out k) (logior (ash (keyfile-hex (mem-read 8 (+ text v0 (* 2 k)))) 4)
                                           (keyfile-hex (mem-read 8 (+ text v0 (* 2 k) 1))))))
          1))))

(defun keyfile-same (text a0 a1 b0 b1)
  "1 when TEXT's values from A0 to A1 and from B0 to B1 are the same bytes, a letter's case aside, else 0"
  (declare (type u32 text a0 a1 b0 b1))
  (let ((r 1))
    (declare (type u32 r))
    (if (/= (- a1 a0) (- b1 b0))
        (setq r 0)
        (dotimes (k (- a1 a0))
          (when (/= (upcase8 (mem-read 8 (+ text a0 k))) (upcase8 (mem-read 8 (+ text b0 k)))) (setq r 0))))
    r))

(defun keyfile-say-again (text first-ea name name-len first other more)
  "NAME given another value on line OTHER (and MORE lines after it) than on its line FIRST, whose address is
   FIRST-EA, said once: the file's path when KEYFILE-STAGE read TEXT, the lines, never a value"
  (declare (type u32 text first-ea name name-len first other more))
  (let ((said 0))
    (declare (type u32 said))
    (dotimes (i *keyfile-said-n*)
      (when (= (aref *keyfile-said* i) first-ea) (setq said 1)))
    (when (= said 0)
      (when (< *keyfile-said-n* +keyfile-said-max+)
        (setf (aref *keyfile-said* *keyfile-said-n*) first-ea)
        (setq *keyfile-said-n* (+ *keyfile-said-n* 1)))
      (say-on 0 "keys: ")
      (dotimes (i +keyfile-files+)
        (when (and (= (aref *keyfile-texts* i) text) (/= text 0))
          (say-on 0 (text (aref *keyfile-paths* i) (aref *keyfile-path-lens* i)) ": ")))
      (say-on 0 (text name name-len) " is on line " (udec first) ", and again on line " (udec other))
      (cond ((= more 0) (say-on 0 " with another value"))
            ((= more 1) (say-on 0 " and 1 more line with other values"))
            (t (say-on 0 " and " (udec more) " more lines with other values")))
      (say 0 ": line " (udec first) "'s is taken")))
  nil)

(defun keyfile-find (text len name name-len out nbytes)
  "the key NAME (NAME-LEN bytes at NAME) in the staged TEXT (LEN bytes), its NBYTES bytes to OUT -> 1; 0 when no
   line names it; -1 when its line's value is not NBYTES * 2 hex digits. The first line of the name is taken; a
   later one with another value is said (KEYFILE-SAY-AGAIN)"
  (declare (type u32 text len name name-len out nbytes))
  (let ((at 0) (line 1) (r 0) (first 0) (first-at 0) (v0 0) (v1 0) (other 0) (more 0))
    (declare (type u32 at line first first-at v0 v1 other more) (type (signed-byte 32) r))
    (loop while (< at len) do
      (let ((e at))
        (declare (type u32 e))
        (loop while (and (< e len) (/= (mem-read 8 (+ text e)) 10)) do (setq e (+ e 1)))
        (when (= (keyfile-line-names text at e name name-len) 1)
          (cond ((= first 0)
                 (setq first line first-at at v0 *keyfile-v0* v1 *keyfile-v1*)
                 (setq r (keyfile-value text v0 v1 out nbytes)))
                ((= (keyfile-same text v0 v1 *keyfile-v0* *keyfile-v1*) 0)
                 (if (= other 0) (setq other line) (setq more (+ more 1))))))
        (setq at (+ e 1) line (+ line 1))))
    (when (/= other 0) (keyfile-say-again text (+ text first-at) name name-len first other more))
    r))

(defmacro keyfile-find-name (text len literal out nbytes)
  "KEYFILE-FIND of the name LITERAL (a string known when compiled), staged for the call"
  (let ((top (gensym "TOP")) (n (gensym "N")) (r (gensym "R")))
    `(let* ((,top *stage-top*) (,n (stage-alloc ,(max 1 (length literal)))) (,r 0))
       (declare (type u32 ,top ,n) (type (signed-byte 32) ,r))
       (put-literal ,n ,literal)
       (setq ,r (keyfile-find ,text ,len ,n ,(length literal) ,out ,nbytes))
       (setq *stage-top* ,top)
       ,r)))
