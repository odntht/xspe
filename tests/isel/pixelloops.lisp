;;;; pixelloops.lisp - a pixel's instructions as loops over a line of pixels (src/core/pixelloops.lisp) against the executor, both made from one text.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine of this test alone, with what the loops treat each in its own way: values with a sign, a read through a
;;;; read, a read under a test, a store under one, a byte put into a word that two pixels share, a choice by a field
;;;; among registers and constants, one with an arm that has to be worked out, one inside another, a register that is the
;;;; same for all the pixels, one instruction that reads what another one stores.
;;;;
;;;; 1. Random programs, each on 64 random pixels: every register of every pixel and the whole memory after it, by the
;;;;    loops and by the executor, which runs the program for one pixel after the other. Lines of every length are among
;;;;    them, and the pixels past the end keep their memory.
;;;; 2. Each instruction left out of the loops in turn: a difference has to be seen.
;;;; 3. What NAME-load refuses: a word of no instruction, and a read of what an earlier instruction stored.
;;;; 4. The same machine with two registers in lines of 32 bits where 16 would do (:WIDE), and with lines of 32 pixels: the
;;;;    same values as the first one's.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *body-range* (lambda (x facts) (let ((*range-facts* facts)) (const-range x)))))

(defstruct (plx (:conc-name plx-))
  (mem (make-array 64 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (64)))
  (lut (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (16)))
  (part (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (at 0 :type u32) (c 0 :type u32) (keep 0 :type u32) (tone 0 :type u32)
  (words (make-array 64 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (64))))
(defregs plx
  (mem :count 64 :width 16 :slot plx-mem) (target :count 64 :width 16 :alias (mem 0))
  (lut :count 16 :width 8 :slot plx-lut)
  (part :count 4 :width 9 :slot plx-part)
  (at :width 6 :storage 32 :slot plx-at) (c :width 16 :slot plx-c :storage 32) (keep :width 1 :slot plx-keep :storage 32)
  (tone :width 9 :storage 32 :slot plx-tone :doc "the same for all the pixels"))

(defisa plix :width 16 :endian :big :state plx :doc "a pixel of the test's machine")
(definsn plix look "0001 s:2 ----------" (:doc "a texel of 4 bits, through the table")
  (let* ((v (reg lut (logand (ash (reg c) (- (ash s 2))) 15)))) (set-reg part 0 v)))
(definsn plix split "0010 ------------" (:doc "the channels, one of them with a sign on the way")
  (let* ((r (logand (reg c) 31)) (g (logand (ash (reg c) -5) 63)) (d (- r g)))
    (set-registers ((part 0) r) ((part 1) g) ((part 2) (if (< d 0) (- d) d)))))
(definsn plix mix "0011 a:4 --------" (:doc "by A sixteenths, saturated")
  (let* ((r (min 511 (ash (+ (* (reg part 0) a) (* (reg part 1) (- 16 a))) -3)))) (set-reg part 0 r)))
(definsn plix choose "0100 k:3 j:1 --------" (:doc "a register or a constant by a field; the choice in it by another one")
  (let* ((v (case k (0 (reg part 0)) (1 (reg part 1)) (2 (reg tone)) (3 511) (4 (case j (0 (reg part 2)) (t (reg part 3)))) (t 7))))
    (set-reg part 3 (logand (+ v 1) 511))))
(definsn plix choose-more "0101 k:3 ---------" (:doc "with an arm that has to be worked out for each pixel")
  (let* ((v (case k (0 (reg part 0)) (1 (reg tone)) (2 (logand (logxor (reg c) (reg part 1)) 511)) (t (reg part 2)))) (w (- v (reg part 3))))
    (set-reg part 1 (if (logbitp 0 (reg at)) (max w 0) v))))
(definsn plix shift "0110 n:4 l:1 -------" (:doc "a value with a sign by a count from a field, one by a count from the pixel")
  (let* ((s (sext 16 (reg c))) (r (ash s (- n))) (m (ash (logand (reg part 0) 15) (logand (reg part 1) 7))))
    (set-reg c (wrap 16 (if (= l 1) r (+ r m))))))
(definsn plix far "0111 ------------" (:doc "a word that is there, or 7: the place is good under the test alone")
  (let* ((i (logand (+ (reg part 0) (reg at)) 127)) (v (if (< i 64) (reg mem i) 7))) (set-reg c v)))
(definsn plix put "1000 ------------" (:doc "the word into the target, where the pixel is alive")
  (let* ((w (reg c)) (p (reg at))) (when (= (reg keep) 1) (set-reg target p w))))
(definsn plix put-byte "1001 ------------" (:doc "a byte into a word that two pixels share")
  (let* ((p (ash (reg at) -1)) (old (reg target p)) (b (logand (reg c) 255))
         (w (if (logbitp 0 (reg at)) (logior (logand old #xFF00) b) (logior (logand old 255) (ash b 8)))))
    (when (= (reg keep) 1) (set-reg target p w))))
(definsn plix test "1010 k:1 -----------" (:doc "a pixel fails")
  (set-reg keep (if (and (= k 1) (< (reg part 0) (reg tone))) 0 (reg keep))))
(define-executor plix-step plix)
(define-decoder plix-number plix)
(define-pixel-loops pl plix :pixel (at c keep part))
;; the same with some lines of 32 bits, shorter ones, and a program of eight words in wider elements
(define-pixel-loops wide plix :pixel (at c keep part) :wide (c keep) :words ((unsigned-byte 64) 8) :span 32)

(declaim (type plx *pl-x* *pl-y*) (type u64 *pl-seed*) (type (simple-array u32 (448)) *pl-in*))
(defvar *pl-x* (make-plx) "the loops' machine")
(defvar *pl-y* (make-plx) "the executor's")
(defvar *pl-in* (make-array 448 :element-type 'u32 :initial-element 0) "register K of pixel I at 64 K + I: AT, C, KEEP, PART 0 to 3")
(declaim (type (simple-array (unsigned-byte 64) (8)) *pl-eight*))
(defvar *pl-eight* (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0) "the words for WIDE, with more above their 16 bits")
(defparameter *pl-seed* 20261223)
(defun pl-any (n)
  "a random number below N"
  (declare (type u32 n))
  (setq *pl-seed* (wrap 64 (+ (* *pl-seed* 6364136223846793005) 1442695040888963407)))
  (wrap 32 (mod (ash *pl-seed* -24) n)))

(defun pl-word (k)
  "a random word of the K-th instruction"
  (declare (type u32 k))
  (loop (let ((w (wrap 16 (logior (ash (+ k 1) 12) (pl-any 4096))))) (when (= (wrap 32 (plix-number w)) k) (return w)))))

(defun pl-start (n)
  "a memory, a table and 64 random pixels for both machines, each pixel at a place of its own"
  (declare (type (integer 0 64) n))
  (dotimes (i 64) (let ((v (pl-any 65536))) (setf (aref (plx-mem *pl-x*) i) v (aref (plx-mem *pl-y*) i) v)))
  (dotimes (i 16) (let ((v (pl-any 256))) (setf (aref (plx-lut *pl-x*) i) v (aref (plx-lut *pl-y*) i) v)))
  (let ((v (pl-any 512)) (turn (pl-any 64)) (step (logior (pl-any 64) 1)))
    (declare (type u32 v turn step))
    (setf (plx-tone *pl-x*) v (plx-tone *pl-y*) v)
    (dotimes (i 64)
      (setf (aref *pl-in* i) (logand (+ turn (* i step)) 63) (aref *pl-in* (+ 64 i)) (pl-any 65536) (aref *pl-in* (+ 128 i)) (if (= (pl-any 4) 0) 0 1))
      (dotimes (k 4) (setf (aref *pl-in* (+ (* 64 (+ k 3)) i)) (pl-any 512)))))
  (dotimes (i 64)
    (setf (pl-at i at) (aref *pl-in* i) (pl-at i c) (aref *pl-in* (+ 64 i)) (pl-at i keep) (aref *pl-in* (+ 128 i))
          (pl-at i part 0) (aref *pl-in* (+ 192 i)) (pl-at i part 1) (aref *pl-in* (+ 256 i)) (pl-at i part 2) (aref *pl-in* (+ 320 i))
          (pl-at i part 3) (aref *pl-in* (+ 384 i))))
  n)

(defun pl-differ (steps n)
  "the N first pixels through the STEPS words of the executor's machine, one after the other -> how many registers and words differ"
  (declare (type (integer 0 64) steps n))
  (let ((bad 0) (y *pl-y*))
    (declare (type u32 bad))
    (dotimes (i n)
      (setf (plx-at y) (aref *pl-in* i) (plx-c y) (aref *pl-in* (+ 64 i)) (plx-keep y) (aref *pl-in* (+ 128 i)))
      (dotimes (k 4) (setf (aref (plx-part y) k) (aref *pl-in* (+ (* 64 (+ k 3)) i))))
      (dotimes (k steps) (plix-step y (aref (plx-words y) k)))
      (unless (and (= (plx-c y) (pl-at i c)) (= (plx-keep y) (pl-at i keep)) (= (aref (plx-part y) 0) (pl-at i part 0)) (= (aref (plx-part y) 1) (pl-at i part 1))
                   (= (aref (plx-part y) 2) (pl-at i part 2)) (= (aref (plx-part y) 3) (pl-at i part 3)))
        (setq bad (+ bad 1))))
    (dotimes (i 64) (unless (= (aref (plx-mem *pl-x*) i) (aref (plx-mem y) i)) (setq bad (+ bad 1))))
    bad))

(defun pl-programs (count without)
  "COUNT random programs, the instruction WITHOUT (none: 99) left out of the loops' -> of how many something differs"
  (declare (type u32 count without))
  (let ((wrong 0) (refused 0) (pixels 0))
    (declare (type u32 wrong refused pixels))
    (dotimes (r count)
      (let* ((steps (+ 1 (pl-any 8))) (n (if (= (pl-any 2) 0) 64 (+ 1 (pl-any 64)))) (m 0) (put 0))
        (declare (type (integer 0 64) steps n m) (type u32 put))
        (dotimes (k steps)
          ;; what is the host's to keep apart does not come: a second instruction that stores, and a store after FAR, which
          ;; reads another pixel's word. FAR after a store comes, and has to be refused
          (let* ((which (pl-any 10)) (which (if (and (or (= which 7) (= which 8)) (= put 1)) 0 which)) (w (pl-word which)))
            (declare (type u32 which) (type (unsigned-byte 16) w))
            (when (<= 6 which 8) (setq put 1))
            (setf (aref (plx-words *pl-y*) k) w)
            (unless (= which without) (setf (aref (plx-words *pl-x*) m) w m (min 64 (+ m 1))))))
        (pl-start n)
        (cond ((= (pl-load *pl-x* (plx-words *pl-x*) m) 0) (setq refused (+ refused 1)))
              (t (pl-run *pl-x* n)
                 (setq pixels (+ pixels n))
                 (when (> (pl-differ steps n) 0) (setq wrong (+ wrong 1)))))))
    (when (= without 99)
      (host-write-string "random programs: ") (host-write-udec count) (host-write-string ", ") (host-write-udec pixels)
      (host-write-string " pixels, refused ") (host-write-udec refused) (host-write-string ", differ ") (host-write-udec wrong) (host-newline))
    wrong))

(defun pl-same (count)
  "COUNT random programs by both kinds of lines -> of how many a register or a word differs"
  (declare (type u32 count))
  (let ((wrong 0))
    (declare (type u32 wrong))
    (dotimes (r count)
      (let ((steps (+ 1 (pl-any 8))) (bad 0))
        (declare (type (integer 0 64) steps) (type u32 bad))
        (dotimes (k steps) (let* ((which (pl-any 10)) (which (if (<= 6 which 8) 0 which))) (setf (aref (plx-words *pl-x*) k) (pl-word which))))
        (dotimes (k (min steps 8)) (setf (aref *pl-eight* k) (logior (aref (plx-words *pl-x*) k) (ash (- 65535 (* 4369 k)) 16))))
        (pl-start 32)
        (dotimes (i 32)
          (setf (wide-at i at) (pl-at i at) (wide-at i c) (pl-at i c) (wide-at i keep) (pl-at i keep) (wide-at i part 0) (pl-at i part 0)
                (wide-at i part 1) (pl-at i part 1) (wide-at i part 2) (pl-at i part 2) (wide-at i part 3) (pl-at i part 3)))
        (when (or (= (pl-load *pl-x* (plx-words *pl-x*) steps) 0) (= (wide-load *pl-x* *pl-eight* (min steps 8)) 0)) (setq bad 1))
        (pl-run *pl-x* 32) (wide-run *pl-x* 32)
        (dotimes (i 32)
          (unless (and (= (wide-at i c) (pl-at i c)) (= (wide-at i keep) (pl-at i keep)) (= (wide-at i part 0) (pl-at i part 0))
                       (= (wide-at i part 1) (pl-at i part 1)) (= (wide-at i part 2) (pl-at i part 2)) (= (wide-at i part 3) (pl-at i part 3)))
            (setq bad 1)))
        (setq wrong (+ wrong bad))))
    wrong))

(defun pl-refused (first second)
  "is the program of these two words refused?"
  (declare (type (unsigned-byte 16) first second))
  (setf (aref (plx-words *pl-x*) 0) first (aref (plx-words *pl-x*) 1) second)
  (if (= (pl-load *pl-x* (plx-words *pl-x*) 2) 0) 1 0))

(define-entry main "main" ()
  (let ((bad (pl-programs 2000 99)) (unseen 0) (wide 0))
    (declare (type u32 bad unseen wide))
    (dotimes (k 10)
      (when (= (pl-programs 200 k) 0)
        (host-write-string "left out and not seen: ") (host-write-udec k) (host-newline) (setq unseen (+ unseen 1))))
    (host-write-string "instructions left out that nothing shows: ") (host-write-udec unseen) (host-newline)
    (let ((none (pl-refused (pl-word 1) #xF000)) (again (pl-refused (pl-word 7) (pl-word 6))) (after (pl-refused (pl-word 6) (pl-word 7)))
          (byte (pl-refused (pl-word 8) (pl-word 1))))
      (declare (type u32 none again after byte))
      (host-write-string "refused: a word of no instruction ") (host-write-udec none) (host-write-string ", a read of what is stored before ") (host-write-udec again)
      (host-write-string ", the read first ") (host-write-udec after) (host-write-string ", a store that reads its own word ") (host-write-udec byte) (host-newline)
      (setq wide (pl-same 500))
      (host-write-string "programs that differ with other lines: ") (host-write-udec wide) (host-newline)
      (if (and (= bad 0) (= wide 0) (= unseen 0) (= none 1) (= again 1) (= after 0) (= byte 0)) 0 1))))
#-ctil (main)
