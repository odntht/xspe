;;;; pass.lisp - the DS's passes over the picture as instructions (src/isa/ndsgx/pass.lisp) against the reference rasterizer, on random pictures.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Two judges (tests/grv/judge.lisp), each state random rendering registers and, for the second, a random picture:
;;;;
;;;;   ds-rear   the rear plane or the clear image, against RASTER-CLEAR: colour, depth and attributes
;;;;   ds-end    edge marking and fog, as DISP3DCNT asks for them, against RASTER-EDGES and then RASTER-FOG
;;;;
;;;; The reference works on the whole picture of *TODAY*; the program runs at a pixel of *MADE*, the picture before it,
;;;; and its pixel is put back, so that no pixel sees another's. Each instruction is left out in turn in one of the two,
;;;; which must be missed: the rear plane's four in the first, the other six in the second.
;;;;
;;;; Shared by both sides, and not seen by these judges: a channel's 5 bits as 6 and the registers read from their bytes,
;;;; which ndsgx_pixel holds against the manual, and the attribute bits' numbers, which are this description's own.

(in-package :isa.ndsgx)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (import '(isel::define-judge isel::judge-random isel::judge-below isel::judge-give isel::judge-drawn isel::judge-left-out-p)))

(declaim (type gx *today*) (type picture *made*) (type (simple-array (unsigned-byte 16) (262144)) *tex-mem*) (type u32 *first*))
(defvar *today* (make-gx))
(defvar *made* (make-picture))
(defvar *tex-mem* (make-array 262144 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *first* 0 "the number of the instruction that the judge calls 0")
(define-decoder pass-number pass)

(defun gx-tex-read (gx width offset)
  "texture image memory; the passes read halfwords"
  (declare (type gx gx) (type u8 width) (type u32 offset) (ignore gx width))
  (if (>= offset #x80000) 0 (aref *tex-mem* (ash offset -1))))

(defun registers ()
  "random rendering registers in both, DISP3DCNT's passes and the fog's shift among them. The values with a rule of
   their own come often: 127 in the fog's table, 7FFFh as CLEAR_DEPTH"
  (let ((cnt (judge-below 65536)) (offset (judge-below 32768)) (last (judge-below 3)))
    (declare (type u32 cnt offset last))
    (dotimes (i 144)
      (let ((v (cond ((and (>= i #x30) (< i #x50) (= (judge-below 3) 0)) 127)
                     ((and (= last 0) (or (= i #x24) (= i #x25))) 255)
                     (t (judge-below 256)))))
        (declare (type u32 v))
        (setf (aref (gx-rraw *today*) i) v (aref (gx-rraw *made*) i) v)))
    ;; a fog that begins near, in half of the states: else most pixels lie before it
    (when (= (judge-below 2) 0) (setq offset (ash offset -4)))
    (setf (aref (gx-rraw *today*) #x2C) (logand offset 255) (aref (gx-rraw *made*) #x2C) (logand offset 255)
          (aref (gx-rraw *today*) #x2D) (ash offset -8) (aref (gx-rraw *made*) #x2D) (ash offset -8))
    (setf (gx-render-disp-cnt *today*) cnt (gx-render-disp-cnt *made*) cnt))
  (pass-bind *made*)
  nil)

(defun picture-of ()
  "the same random picture in both: few depths and few IDs, so that neighbours are often equal, and IDs that
   differ in one bit, each of the 6"
  (dotimes (i 49152)
    (let* ((n (judge-random)) (c (logior (bit-field n 0 6) (ash (bit-field n 6 6) 8) (ash (bit-field n 12 6) 16) (ash (bit-field n 18 5) 24)))
           (z (if (logbitp 23 n) (bit-field n 24 24) (* #x100000 (bit-field n 24 4))))
           (att (logior (case (bit-field n 48 3) (0 0) (1 1) (2 2) (3 4) (4 8) (5 16) (6 32) (t 63))
                        (ash (bit-field n 51 6) 6) (ash (bit-field n 57 4) 12))))
      (declare (type u32 c z att))
      (setf (aref (gx-col *today*) i) c (aref (gx-dep *today*) i) z (aref (gx-att *today*) i) att
            (aref (gx-col *made*) i) c (aref (gx-dep *made*) i) z (aref (gx-att *made*) i) att)))
  nil)

(defun say-state ()
  (host-write-string "  DISP3DCNT ") (host-write-hex (gx-render-disp-cnt *made*) 4)
  (host-write-string ", CLEAR_COLOR ") (host-write-hex (raw32 (gx-rraw *made*) #x350) 8)
  (host-write-string ", CLEAR_DEPTH ") (host-write-hex (raw16 (gx-rraw *made*) #x354) 4)
  (host-write-string ", FOG_COLOR ") (host-write-hex (picture-fog-color *made*) 8)
  (host-write-string ", FOG_OFFSET ") (host-write-hex (picture-fog-offset *made*) 4) (host-newline)
  nil)

(defmacro given (gx i) "the pixel I of GX, to the judge"
  `(progn (judge-give 1 (aref (gx-dep ,gx) ,i)) (judge-give 2 (aref (gx-att ,gx) ,i)) (aref (gx-col ,gx) ,i)))

(defun as-drawn (i)
  (declare (type u32 i))
  (unless (and (= (aref (gx-col *today*) i) (aref (gx-col *made*) i)) (= (aref (gx-dep *today*) i) (aref (gx-dep *made*) i))
               (= (aref (gx-att *today*) i) (aref (gx-att *made*) i)))
    (judge-drawn))
  (given *today* i))

(defun by-program (x y)
  "the program at X, Y of *MADE*, the judge told, and the pixel put back"
  (declare (type u32 x y))
  (let* ((p *made*) (i (+ x (* 256 y))) (c (aref (gx-col p) i)) (z (aref (gx-dep p) i)) (att (aref (gx-att p) i)) (new 0))
    (declare (type u32 i c z att new))
    (setf (picture-x p) x (picture-y p) y)
    (dotimes (k (pixel-steps p))
      (let ((w (aref (pixel-program p) k)))
        (unless (judge-left-out-p (wrap 32 (- (pass-number w) *first*))) (pass-step p w))))
    (setq new (given p i))
    (setf (aref (gx-col p) i) c (aref (gx-dep p) i) z (aref (gx-att p) i) att)
    new))

(define-judge ds-rear :size (256 192) :states 24 :lines 24 :words 3
  :state ((registers) (raster-clear *today*) (pass-assemble-rear *made*))
  :say ((say-state))
  :today ((x y) (as-drawn (+ x (* 256 y))))
  :made ((x y) (by-program x y))
  :without 4)

(define-judge ds-end :size (256 192) :states 60 :lines 32 :words 3
  :state ((registers) (picture-of)
          (when (logbitp 5 (gx-render-disp-cnt *today*)) (raster-edges *today*))
          (when (logbitp 7 (gx-render-disp-cnt *today*)) (raster-fog *today*))
          (pass-assemble-end *made*))
  :say ((say-state))
  :today ((x y) (as-drawn (+ x (* 256 y))))
  :made ((x y) (by-program x y))
  :without 6)

(define-entry main "main" ()
  (dotimes (i 262144) (setf (aref *tex-mem* i) (judge-below 65536)))
  (px-bind-textures *made*)
  (let ((bad (ds-rear)))
    (declare (type u32 bad))
    (setq *first* 4)
    (if (= (+ bad (ds-end)) 0) 0 1)))
