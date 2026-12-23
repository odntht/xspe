;;;; mdec.lisp - the MDEC: the macroblock decoder at 1F801820h (run-length codes, IDCT, YUV to RGB).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "Macroblock Decoder (MDEC)": a command word and its parameters
;;;; at 1F801820h (or by DMA0), the decoded pixels read back there (or by
;;;; DMA1), status and control at 1F801824h. MDEC(1) decodes macroblocks:
;;;; colour ones (Cr, Cb, Y1-Y4, 16x16 pixels out at 24 or 15 bits) or
;;;; monochrome ones (one Y block, 8x8 at 8 or 4 bits); MDEC(2) sets the
;;;; quantisation tables, MDEC(3) the IDCT's scale table. "MDEC
;;;; Decompression": rl_decode_block (run lengths, zigzag order, the
;;;; quantiser, saturation to 11 bits), real_idct_core (the scale table's
;;;; products, "(sum+0fffh)/2000h"), yuv_to_rgb (the constants 1.402,
;;;; -0.3437, -0.7143, 1.772, here in 16.16 fixed point), y_to_mono.
;;;;
;;;; A command decodes once its last parameter word has arrived; its output
;;;; waits in the out FIFO, colour macroblocks already in the order DMA1
;;;; stores them (16 rows of 16 pixels). DMA1 started while the FIFO is
;;;; short of its transfer waits for it (dma.lisp: MDEC-DMA-READY, DMA-RETRY).

(in-package :sys.ps1)

(declaim (type (simple-array (unsigned-byte 32) (65536)) *mdec-in*)
         (type (simple-array (unsigned-byte 32) (131072)) *mdec-out*)
         (type (simple-array (unsigned-byte 8) (128)) *mdec-iq*)
         (type (simple-array (signed-byte 16) (64)) *mdec-scale*)
         (type (simple-array (signed-byte 32) (64)) *mdec-blk* *mdec-tmp* *mdec-cr* *mdec-cb*)
         (type (simple-array (unsigned-byte 8) (64)) *zagzig*)
         (type (simple-array (unsigned-byte 8) (768)) *mdec-pix*)
         (type u32 *mdec-cmd* *mdec-need* *mdec-have* *mdec-out-n* *mdec-out-pos* *mdec-ctrl* *mdec-src*
               *mdec-dropped*))
(defparameter *mdec-in* (make-array 65536 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mdec-out* (make-array 131072 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mdec-iq* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *mdec-scale* (make-array 64 :element-type '(signed-byte 16) :initial-element 0))
(defparameter *mdec-blk* (make-array 64 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *mdec-tmp* (make-array 64 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *mdec-cr* (make-array 64 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *mdec-cb* (make-array 64 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *mdec-pix* (make-array 768 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *mdec-cmd* 0)
(defparameter *mdec-need* 0)            ; parameter words the command takes
(defparameter *mdec-have* 0)            ; received
(defparameter *mdec-out-n* 0)           ; words in the out FIFO
(defparameter *mdec-out-pos* 0)         ; the next one read
(defparameter *mdec-ctrl* 0)            ; control bits 29-30 (the DMA requests)
(defparameter *mdec-src* 0)             ; the halfword being decoded
(defparameter *mdec-dropped* 0)         ; words of this decode past the out FIFO's end
;; The decoder takes about 512 cycles for 8 x 8 values, on the average of many blocks ([BEETLEPSX] mdec.c,
;; WriteImageData): 3072 for a colour macroblock's six. Here it decodes at once, and DMA1 takes the time for each word
(declaim (type u32 *mdec-word-cycles*))
(defparameter *mdec-word-cycles* 24)

;; "zagzig[0..63] (reversed zigzag table)" of [PSXSPX]'s zigzag table
(defparameter *zagzig*
  (let ((zz '(0 1 5 6 14 15 27 28 2 4 7 13 16 26 29 42 3 8 12 17 25 30 41 43 9 11 18 24 31 40 44 53
              10 19 23 32 39 45 52 54 20 22 33 38 46 51 55 60 21 34 37 47 50 56 59 61 35 36 48 49 57 58 62 63))
        (a (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0)))
    (loop for z in zz for i from 0 do (setf (aref a z) i))
    a))

(defun mdec-reset ()
  (setq *mdec-cmd* 0 *mdec-need* 0 *mdec-have* 0 *mdec-out-n* 0 *mdec-out-pos* 0 *mdec-ctrl* 0)
  nil)

(defun mdec-half (i)
  "parameter halfword I"
  (declare (type u32 i))
  (let ((w (aref *mdec-in* (ash i -1))))
    (if (logbitp 0 i) (ash w -16) (logand w #xFFFF))))

(defun mdec-idct (blk)
  "real_idct_core: BLK times the scale table, twice"
  (declare (type (simple-array (signed-byte 32) (64)) blk))
  (let ((src blk) (dst *mdec-tmp*))
    (dotimes (pass 2)
      (dotimes (x 8)
        (dotimes (y 8)
          (let ((sum 0))
            (declare (type s64 sum))
            (dotimes (z 8)
              (setq sum (+ sum (* (aref src (+ y (* z 8))) (truncate (aref *mdec-scale* (+ x (* z 8))) 8)))))
            (setf (aref dst (+ x (* y 8))) (truncate (+ sum #xFFF) #x2000)))))
      (if (= pass 0)
          (setq src *mdec-tmp* dst blk)
          nil)))
  nil)

(defun mdec-rl-block (blk qt)
  "rl_decode_block from *MDEC-SRC* into BLK with quant table QT (0 Y, 64 colour) -> 0, or 1 when the data ran out"
  (declare (type (simple-array (signed-byte 32) (64)) blk) (type u32 qt))
  (let ((end (* 2 *mdec-need*)) (k 0) (n 0))
    (declare (type u32 end k n))
    (dotimes (i 64) (setf (aref blk i) 0))
    (loop
      (when (>= *mdec-src* end) (return-from mdec-rl-block 1))
      (setq n (mdec-half *mdec-src*) *mdec-src* (+ *mdec-src* 1))
      (unless (= n #xFE00) (return)))
    (let* ((q (logand (ash n -10) #x3F))
           (val (* (sext 10 (logand n #x3FF)) (aref *mdec-iq* qt))))
      (declare (type s32 val))
      (loop
        (when (= q 0) (setq val (* (sext 10 (logand n #x3FF)) 2)))
        (setq val (max -1024 (min 1023 val)))
        (if (> q 0)
            (setf (aref blk (aref *zagzig* k)) val)
            (setf (aref blk k) val))
        (when (>= *mdec-src* end) (return))
        (setq n (mdec-half *mdec-src*) *mdec-src* (+ *mdec-src* 1))
        (setq k (+ k (logand (ash n -10) #x3F) 1))
        (when (> k 63) (return))
        (setq val (truncate (+ (* (sext 10 (logand n #x3FF)) (aref *mdec-iq* (+ qt k)) q) 4) 8))))
    (mdec-idct blk)
    0))

(defun mdec-put-byte (i b)
  (declare (type u32 i b))
  (setf (aref *mdec-pix* i) (logand b #xFF)))

(defun mdec-flush-pixels (bytes)
  "BYTES of *MDEC-PIX* to the out FIFO as words"
  (declare (type u32 bytes))
  (dotimes (w (ash bytes -2))
    (if (< *mdec-out-n* 131072)
        (progn
          (setf (aref *mdec-out* *mdec-out-n*)
                (logior (aref *mdec-pix* (* 4 w)) (ash (aref *mdec-pix* (+ (* 4 w) 1)) 8)
                        (ash (aref *mdec-pix* (+ (* 4 w) 2)) 16) (ash (aref *mdec-pix* (+ (* 4 w) 3)) 24)))
          (setq *mdec-out-n* (+ *mdec-out-n* 1)))
        (setq *mdec-dropped* (+ *mdec-dropped* 1))))
  nil)

(defmacro clamp8s (v)
  (let ((s (gensym "V"))) `(let ((,s ,v)) (max -128 (min 127 ,s)))))

(defun mdec-yuv (xx yy depth signed bit15)
  "yuv_to_rgb of the Y block in *MDEC-BLK* at (XX, YY) of the macroblock, into *MDEC-PIX*"
  (declare (type u32 xx yy depth signed bit15))
  (dotimes (y 8)
    (dotimes (x 8)
      (let* ((ci (+ (ash (+ x xx) -1) (* 8 (ash (+ y yy) -1))))
             (cr (aref *mdec-cr* ci)) (cb (aref *mdec-cb* ci))
             (g (ash (- (* -22525 cb) (* 46812 cr)) -16))
             (r (ash (* 91881 cr) -16)) (b (ash (* 116130 cb) -16))
             (l (aref *mdec-blk* (+ x (* 8 y))))
             (rr (logand (clamp8s (+ l r)) #xFF)) (gg (logand (clamp8s (+ l g)) #xFF)) (bb (logand (clamp8s (+ l b)) #xFF))
             (p (+ x xx (* 16 (+ y yy)))))
        (when (= signed 0) (setq rr (logxor rr #x80) gg (logxor gg #x80) bb (logxor bb #x80)))
        (if (= depth 3)
            (let ((v (logior (ash rr -3) (ash (ash gg -3) 5) (ash (ash bb -3) 10) (ash bit15 15))))
              (mdec-put-byte (* 2 p) v) (mdec-put-byte (+ (* 2 p) 1) (ash v -8)))
            (progn (mdec-put-byte (* 3 p) rr) (mdec-put-byte (+ (* 3 p) 1) gg) (mdec-put-byte (+ (* 3 p) 2) bb))))))
  nil)

(defun mdec-decode ()
  "MDEC(1): every macroblock of the parameters to the out FIFO"
  (let* ((cmd *mdec-cmd*) (depth (bit-field cmd 27 2)) (signed (bit-at cmd 26)) (bit15 (bit-at cmd 25)))
    (setq *mdec-src* 0
          *mdec-word-cycles* (case depth (0 (floor 512 8)) (1 (floor 512 16)) (2 (floor 3072 192)) (t (floor 3072 128))))
    (loop
      (if (>= depth 2)
          (progn
            (when (= (mdec-rl-block *mdec-cr* 64) 1) (return))
            (when (= (mdec-rl-block *mdec-cb* 64) 1) (return))
            (dotimes (b 4)
              (when (= (mdec-rl-block *mdec-blk* 0) 1) (return-from mdec-decode nil))
              (mdec-yuv (* 8 (logand b 1)) (* 8 (ash b -1)) depth signed bit15))
            (mdec-flush-pixels (if (= depth 3) 512 768)))
          (progn
            (when (= (mdec-rl-block *mdec-blk* 0) 1) (return))
            ;; y_to_mono: 9 bits, saturated to 8, unsigned by 80h; at 4 bits
            ;; the upper halves, the first pixel in the low nibble
            (dotimes (i 64)
              (let ((v (clamp8s (sext 9 (logand (aref *mdec-blk* i) #x1FF)))))
                (setf (aref *mdec-tmp* i) (if (= signed 0) (logxor (logand v #xFF) #x80) (logand v #xFF)))))
            (dotimes (i (if (= depth 1) 64 32))
              (mdec-put-byte i (if (= depth 1)
                                   (aref *mdec-tmp* i)
                                   (logior (ash (aref *mdec-tmp* (* 2 i)) -4)
                                           (logand (aref *mdec-tmp* (+ (* 2 i) 1)) #xF0)))))
            (mdec-flush-pixels (if (= depth 1) 64 32))))))
  nil)

(defun mdec-command-done ()
  (let ((cmd *mdec-cmd*))
    (case (ash cmd -29)
      (1 (let ((before *mdec-out-n*))
           (setq *mdec-dropped* 0)
           (mdec-decode)
           (when (> *mdec-dropped* 0)
             (say 0 "mdec: the out FIFO is full (131072 words): decode " (hex cmd 8) " made "
                  (udec (+ (- *mdec-out-n* before) *mdec-dropped*)) " words, " (udec (- *mdec-out-n* before))
                  " taken, " (udec *mdec-dropped*) " dropped")))
         (dma-retry 1))
      (2 (dotimes (i (if (logbitp 0 cmd) 128 64))
           (setf (aref *mdec-iq* i) (logand (ash (aref *mdec-in* (ash i -2)) (* -8 (logand i 3))) #xFF))))
      (3 (dotimes (i 64)
           (setf (aref *mdec-scale* i) (sext 16 (mdec-half i)))))
      (t nil)))
  (setq *mdec-need* 0 *mdec-have* 0)
  nil)

(defun mdec-dma-write (w)
  "a parameter (or command) word"
  (declare (type u32 w))
  (mdec-write #x820 w))

(defun mdec-dreq0 ()
  "DREQ0 ([PSXSPX] status bit 28, enabled by control bit 30): a command takes parameters. With none under way
   DMA0 waits for the CPU to write one"
  (and (< *mdec-have* *mdec-need*) (logbitp 30 *mdec-ctrl*)))

(defun mdec-dma-ready (words)
  "the out FIFO holds WORDS words: DMA1 may run"
  (declare (type u32 words))
  (>= (- *mdec-out-n* *mdec-out-pos*) words))

(defun mdec-dma-read ()
  (if (< *mdec-out-pos* *mdec-out-n*)
      (let ((v (aref *mdec-out* *mdec-out-pos*)))
        (setq *mdec-out-pos* (+ *mdec-out-pos* 1))
        (when (= *mdec-out-pos* *mdec-out-n*) (setq *mdec-out-pos* 0 *mdec-out-n* 0))
        v)
      0))

(defun mdec-read (o)
  (declare (type u32 o))
  (if (= o #x820)
      (mdec-dma-read)
      ;; bit 29, "Busy receiving or processing parameters" ([PSXSPX] "MDEC Status Register"): the console's
      ;; MDEC processes a decode until its last macroblock leaves the small out FIFO, so it stays busy while
      ;; the output decoded here at once is not read out (a movie player ends its frame when it drops)
      (let* ((cmd *mdec-cmd*) (empty (= *mdec-out-n* 0)) (busy (< *mdec-have* *mdec-need*)))
        (logior (if empty #x80000000 0) (if (or busy (not empty)) #x20000000 0)
                (if (mdec-dreq0) #x10000000 0)
                (if (and (not empty) (logbitp 29 *mdec-ctrl*)) #x08000000 0)
                (ash (bit-field cmd 25 4) 23)
                (logand (- (if busy (- *mdec-need* *mdec-have*) 0) 1) #xFFFF)))))

(defun mdec-write (o v)
  (declare (type u32 o v))
  (if (= o #x820)
      (if (< *mdec-have* *mdec-need*)
          (progn
            (setf (aref *mdec-in* (logand *mdec-have* #xFFFF)) v)
            (setq *mdec-have* (+ *mdec-have* 1))
            (when (= *mdec-have* *mdec-need*) (mdec-command-done)))
          ;; a command word: a transfer into the MDEC that stopped for want of one goes on
          (progn
            (setq *mdec-cmd* v *mdec-have* 0
                  *mdec-need* (case (ash v -29) (1 (logand v #xFFFF)) (2 (if (logbitp 0 v) 32 16)) (3 32) (t 0)))
            (when (= *mdec-need* 0) (mdec-command-done))
            (when (and (logbitp 24 (aref *dma-chcr* 0)) (= (aref *dma-done-at* 0) ev-never)) (dma-retry 0))))
      (progn
        (when (logbitp 31 v) (mdec-reset))
        (setq *mdec-ctrl* (logand v #x60000000))))
  nil)
