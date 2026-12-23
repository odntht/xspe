;;;; lines.lisp - loaded after pixel.lisp: random triangles drawn in lines (src/isa/rdp/line.lisp) and a pixel at a time, compared.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each has a render state of pixel.lisp's and is drawn twice over the same images. What the two leave there, with the
;;;; hidden bits, and the pixels that they count have to be the same. The images lie over each other in some, and in some a row
;;;; goes on past the image's width: there the pixels' order shows. Where none does, no line may be taken for such a one: the picture would
;;;; be the same, but its pixels go one by one. Some have a state that the rules do not describe (a YUV
;;;; texture with a palette, or of a size that YUV has not), which the lines leave to SHADE-PIXEL.

(in-package :isa.rdp)

(declaim (type (unsigned-byte 1) *in-lines*))
(defparameter *in-lines* 0 "1: DRAW-PIXELS goes through the lines")
(declaim (type (unsigned-byte 1) *past*) (type u32 *needless* *ends-there*))
(defparameter *past* 0 "1: the primitive has drawn a pixel past the image's width")
(defparameter *needless* 0 "the spans whose line is taken for one with such a pixel, and the primitive has none")
(defparameter *ends-there* 0 "the spans that end at the image's width or past it, with no such pixel")
(defun draw-pixels (rdp y base top rx flip scdiff)
  (declare (type rdp rdp) (type s32 y rx) (type s64 base top) (type boolean flip) (type (unsigned-byte 12) scdiff))
  (cond ((on *in-lines*)
         (loop for x from (max base (rdp-ci-width rdp)) to top do
           (when (/= (aref (px-cvgbuf (rdp-px rdp)) (logand (- x base) 1023)) 0) (setq *past* 1)))
         (line-span *p* y base top rx flip scdiff)
         (when (= *past* 0)
           (when (>= top (rdp-ci-width rdp)) (setq *ends-there* (+ *ends-there* 1)))
           (when (on *line-past*) (setq *needless* (+ *needless* 1)))))
        (t (shade-span rdp y base top rx flip scdiff))))
(defun draw-pixels-end (rdp)
  (declare (type rdp rdp) (ignore rdp))
  (when (on *in-lines*) (line-end *p*) (setq *past* 0))
  nil)

(defconstant +rows+ 48 "a triangle lies in the images' first rows")

(defun image-pass (addr halves fill)
  "HALVES halfwords of RDRAM from ADDR and their hidden bits: where FILL is not 0, a value of each one's own, by FILL; else
   nothing, and -> their hash"
  (declare (type u32 addr halves fill))
  (let ((h #xCBF29CE484222325) (first (ash addr -1)))
    (declare (type u64 h) (type u32 first))
    (dotimes (i halves h)
      (let ((n (+ first i)))
        (declare (type u32 n))
        (when (< n 4194304)
          (if (= fill 0)
              (setq h (wrap 64 (* (logxor h (mem-read 16 (* 2 n)) (ash (hid n) 16)) #x100000001B3)))
              (let ((v (wrap 32 (* (logxor n fill) #x9E3779B1))))
                (declare (type u32 v))
                ;; half of the depths are far
                (mem-write 16 (* 2 n) (if (logbitp 31 v) (logior #xFF00 (logand (ash v -8) 255)) (logand (ash v -12) #xFFFF)))
                (set-hid n (logand (ash v -4) 3)))))))))

(defun images (fill)
  "both images' rows, filled or -> their hashes together"
  (declare (type u32 fill))
  (let ((n (wrap 32 (+ (* (rdp-ci-width *p*) +rows+) 1024))))
    (declare (type u32 n))
    (let ((z (image-pass (rdp-z-image *p*) n fill)) (c (image-pass (rdp-ci-addr *p*) (* 2 n) fill)))
      (declare (type u64 z c))
      (logxor z (wrap 64 (* c 3))))))

(defun random-edges ()
  "a triangle's words, its attributes with them, into the command buffer -> its opcode"
  (let* ((cmd (rdp-cmd *p*)) (op (logior 8 (judge-below 8))) (flip (judge-below 2)) (wide (if (chance 3) (judge-below 300) (judge-below 40)))
         (yh (judge-below 64)) (ym (+ yh (judge-below 48))) (yl (min (- (* 4 +rows+) 1) (+ ym (judge-below 48))))
         (xh (if (chance 3) (if (= flip 1) (- (max wide (rdp-ci-width *p*)) wide) (max wide (rdp-ci-width *p*))) (+ (judge-below (if (chance 4) 1000 300)) (if (= flip 1) 0 wide)))) (xm (if (= flip 1) (+ xh wide) (- xh wide))))
    (declare (type u32 op flip wide yh ym yl xh xm))
    (flet ((x (column) (declare (type u32 column)) (logior (ash (wrap 28 (+ (ash column 16) (judge-below 65536))) 32) (wrap 30 (signed-below 98304)))))
      (setf (aref cmd 0) (logior (ash op 56) (ash flip 55) (ash yl 32) (ash ym 16) yh)
            (aref cmd 1) (x xm) (aref cmd 2) (x xh) (aref cmd 3) (x xm)))
    ;; the start of an attribute any, its steps small in most
    (loop for k from 4 below 22 do
      (setf (aref cmd k) (if (and (chance 2) (< k 20)) (logand (logior (ash (any-word) 32) (any-word)) #x000F000F000F000F) (logior (ash (any-word) 32) (any-word)))))
    op))

(define-entry isel::main "main" ()
  (let ((differ 0) (pixels 0) (none 0) (count 6000))
    (declare (type u32 differ none count) (type u64 pixels))
    (dotimes (r count)
      (random-state)
      (when (chance 2) (setf (rdp-other-modes *p*) (logior (rdp-other-modes *p*) (ash 1 48))))    ; LOD
      (when (chance 16) (setf (aref (rdp-t-format *p*) *tile*) +fmt-yuv+))
      (when (chance 8) (setf (rdp-z-image *p*) (logand (+ (rdp-ci-addr *p*) (* 2 (signed-below 4096))) #xFFFFFE)))
      ;; the scissor at the image's width in three of four
      (rdp-execute *p* (c-scissor 0 0 (* 4 (if (chance 4) 1023 (rdp-ci-width *p*))) (* 4 +rows+)))
      (let ((fill (logior (judge-below 1000000) 1)) (op (random-edges)) (seq (judge-below 1000000)) (first 0) (n 0) (drawn 0))
        (declare (type u32 fill seq) (type u8 op) (type u64 first n drawn))
        (dotimes (way 2)
          (images fill)
          (setq *in-lines* way n (rdp-pixels *p*))
          (px-init *p* *tile* seq)
          (draw-triangle *p* op)
          (let ((h (images 0)) (m (wrap 64 (- (rdp-pixels *p*) n))))
            (declare (type u64 h m))
            (if (= way 0)
                (setq first h drawn m pixels (+ pixels m) none (+ none (bool (= m 0))))
                (unless (and (= h first) (= m drawn))
                  (setq differ (+ differ 1))
                  (when (< differ 4) (host-write-string "differs: ") (host-write-udec r) (host-write-string ", pixels ") (host-write-udec drawn)
                    (host-write-string " and ") (host-write-udec m) (host-newline))))))))
    (host-write-string "triangles ") (host-write-udec count) (host-write-string ", pixels ") (host-write-udec pixels)
    (host-write-string ", with none ") (host-write-udec none) (host-write-string ", other in lines ") (host-write-udec differ) (host-newline)
    (host-write-string "spans that end at the image's width with no pixel past it ") (host-write-udec *ends-there*)
    (host-write-string ", taken for one that has ") (host-write-udec *needless*) (host-newline)
    (if (= (+ differ *needless*) 0) 0 1)))
#-ctil (isel::main)
