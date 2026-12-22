;;;; present.lisp - the PS2's picture: the GS's display circuits read from local memory, hashed, handed to whoever shows it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; At each vertical blank the picture the GS's read circuits make
;;;; (src/isa/gs/priv.lisp) is read pixel by pixel into staging memory as
;;;; RGBA bytes, when anything that could change it changed (drawing,
;;;; transfers, the display registers). A new picture is hashed (64-bit
;;;; FNV-1a of its bytes: what the tests compare) and shown by PS2-SHOW,
;;;; which the binary defines again over the presenter (show.lisp); the
;;;; machine alone (its tests) shows nothing. With the GS's local memory on
;;;; the GPU (show.lisp, --gs gpu) the picture is made there: *PIC-CPU* 0
;;;; leaves the CPU's out, and its hash is the GPU picture's, read back only
;;;; when asked (--frame-hashes, the run's summary); --frame-hashes's lines
;;;; then come once the device has run the picture's frame (show.lisp), in
;;;; the pictures' order.

(in-package :sys.ps2)

(declaim (type (unsigned-byte 32) *pic-buf* *pic-w* *pic-h* *pictures* *pic-log* *pic-cpu*)
         (type (unsigned-byte 64) *pic-key* *pic-hash*))
(defparameter *pic-buf* 0)               ; staging: 1024 x 1024 RGBA at most
(defparameter *pic-w* 0)
(defparameter *pic-h* 0)
(defparameter *pic-key* 0)               ; what the last picture was made from
(defparameter *pic-hash* 0)
(defparameter *pictures* 0)              ; pictures made
(defparameter *pic-log* 0)               ; 1: say each picture's hash (--frame-hashes)
(defparameter *pic-cpu* 1)               ; 1: the CPU makes the picture; 0: the GPU does (show.lisp)

;; the binary defines it again (show.lisp): no direct calls
(declaim (notinline ps2-show))
(declaim (notinline ps2-frame-hash))
(defun ps2-show ()
  "show the last picture: nothing without a presenter"
  nil)

(defun pic-say-of (n w h hash)
  "--frame-hashes: picture N's size W x H and HASH"
  (declare (type (unsigned-byte 32) n w h) (type (unsigned-byte 64) hash))
  (when (= *pic-log* 1)
    (say 0 "frame " (udec n) " " (udec w) "x" (udec h) " hash " (hex hash 16)))
  nil)

(defun pic-say ()
  "--frame-hashes: the last picture's size and hash"
  (pic-say-of *pictures* *pic-w* *pic-h* *pic-hash*))

(defun pic-key ()
  "what the picture depends on, folded: drawn pixels, transfers, the display registers, the field shown"
  ;; a GPU that draws counts no pixels here: its primitives then
  (let ((h (logxor (if (= *pic-cpu* 1) (gsm-pixels *gsm*) (gsm-prims *gsm*)) (ash (gsm-xfers *gsm*) 20)
                   (ash (gs-display-field *gsm*) 63))))
    (declare (type (unsigned-byte 64) h))
    (dotimes (k 11)
      (when (or (= k 0) (= k 2) (>= k 7))
        (setq h (wrap 64 (* (logxor h (aref (gsm-priv *gsm*) k)) #x100000001B3)))))
    h))

(defun ps2-picture ()
  "make the picture when it may have changed -> 1 when a new one was made"
  (let ((key (pic-key)))
    (when (and (= key *pic-key*) (/= *pictures* 0))
      (return-from ps2-picture 0))
    (setq *pic-key* key))
  (when (= *pic-buf* 0)
    (setq *pic-buf* (stage-alloc (* 4 1024 1024))))
  (let* ((size (gs-display-size *gsm*)) (w (min 1024 (ldb (byte 16 0) size))) (h (min 1024 (ldb (byte 16 16) size)))
         (hash #xCBF29CE484222325))
    (declare (type (unsigned-byte 64) hash))
    (setq *pic-w* w *pic-h* h)
    (when (= *pic-cpu* 0)
      (setq *pictures* (+ *pictures* 1))
      (return-from ps2-picture 1))
    (dotimes (y h)
      (dotimes (x w)
        (let ((c (gs-display-pixel *gsm* x y)) (a (+ *pic-buf* (* 4 (+ x (* y w))))))
          ;; bytes R G B A (the opaque picture: alpha 255)
          (let ((rgba (logior (ash (ldb (byte 8 0) c) 24) (ash (ldb (byte 8 8) c) 16) (ash (ldb (byte 8 16) c) 8) #xFF)))
            (mem-write 32 a rgba)
            (setq hash (wrap 64 (* (logxor hash (ldb (byte 24 8) rgba)) #x100000001B3)))))))
    (setq *pic-hash* hash *pictures* (+ *pictures* 1))
    (pic-say))
  1)

(defun ps2-frame-hash () *pic-hash*)

;;; ---- the control mode's trace N ---------------------------------------------------------------
;;; A line per primitive the GS is given before frame N (GS-TRACED): "gs state" when a register that
;;; places or colours it changed since the last one traced (the context's FRAME ZBUF TEX0 TEX1 CLAMP
;;; TEST ALPHA SCISSOR FBA, then TEXA, all 64 bits in hex), then "gs prim": the frame, the primitive's
;;; number, PRIM's attributes (with PRMODE's) and each vertex as queued: X Y in sixteenths of a pixel
;;; less XYOFFSET, Z, the colour (A B G R), S T Q as their float bits, U V in sixteenths of a texel,
;;; fog. And "vu1 program" for each program VU1 starts then (its address in bytes, its integer registers
;;; VI0..VI15), and once, at the
;;; trace's start, "vu1 micro": its 16 KiB of micro memory, 8 words a line, each pair lower then upper.

(declaim (type (unsigned-byte 64) *gs-trace-until* *gs-traced*)
         (type (simple-array (unsigned-byte 64) (10)) *gs-trace-regs*))
(defparameter *gs-trace-until* 0)        ; trace primitives while *vblanks* is below it
(defparameter *gs-traced* 0)             ; primitives traced
(defparameter *gs-trace-regs* (make-array 10 :element-type '(unsigned-byte 64) :initial-element 0))

(defun gs-trace-reg (addr)
  "the register at ADDR as the trace says it"
  (declare (type (unsigned-byte 8) addr))
  (aref (gsm-reg *gsm*) addr))

;; --trace-gif: the trace says what the GS is given instead, so that another GS can be given the same: "gif", the
;; path (1 to 3) and the quadword (its low 64 bits, then its high) for each quadword of the GIF's paths; at each
;; vertical blank "gs priv" for each privileged register (its number, its value), then "gs vsync" and the
;; field shown. With a save state made just before the trace, that is all a frame is drawn from
(declaim (type (unsigned-byte 8) *gif-trace*))
(defparameter *gif-trace* 0)             ; --trace-gif

(defun gif-tracing-p ()
  "does the trace say the GIF's quadwords now?"
  (and (= *gif-trace* 1) (< *vblanks* *gs-trace-until*)))

(defun gif-traced (path lo hi)
  "--trace-gif: a quadword about to go on PATH"
  (declare (type (unsigned-byte 8) path) (type (unsigned-byte 64) lo hi))
  (host-write-string "gif ") (host-write-udec path) (host-write-string " ") (host-write-hex lo 16)
  (host-write-string " ") (host-write-hex hi 16) (host-newline)
  nil)

(defun gif-vsync-traced ()
  "--trace-gif: a vertical blank, the privileged registers before it"
  (dotimes (k 32)
    (host-write-string "gs priv ") (host-write-udec k) (host-write-string " ")
    (host-write-hex (aref (gsm-priv *gsm*) k) 16) (host-newline))
  (host-write-string "gs vsync ") (host-write-udec (gs-display-field *gsm*)) (host-newline)
  nil)

(defun gs-traced (g attr)
  "the control mode's trace N: the primitive about to be drawn (the header above)"
  (declare (type gsm g) (type (unsigned-byte 32) attr))
  (when (and (= *gif-trace* 0) (< *vblanks* *gs-trace-until*))
    (let ((ctx (ldb (byte 1 9) attr)) (changed 0) (regs *gs-trace-regs*))
      (dotimes (k 10)
        (let ((v (gs-trace-reg (if (= k 9) #x3B
                                   (+ ctx (case k (0 #x4C) (1 #x4E) (2 #x06) (3 #x14) (4 #x08) (5 #x47) (6 #x42)
                                                (7 #x40) (t #x4A)))))))
          (unless (and (= v (aref regs k)) (/= *gs-traced* 0))
            (setq changed 1))
          (setf (aref regs k) v)))
      (when (= changed 1)
        (host-write-string "gs state ctx ") (host-write-udec ctx)
        (dotimes (k 10)
          (host-write-string (case k (0 " frame ") (1 " zbuf ") (2 " tex0 ") (3 " tex1 ") (4 " clamp ") (5 " test ")
                               (6 " alpha ") (7 " scissor ") (8 " fba ") (t " texa ")))
          (host-write-hex (aref regs k) 16))
        (host-newline))
      (host-write-string "gs prim frame ") (host-write-udec *vblanks*) (host-write-string " n ")
      (host-write-udec *gs-traced*) (host-write-string " attr ") (host-write-hex attr 3)
      (dotimes (i (isa.gs::gs-prim-vertices (logand attr 7)))
        (host-write-string " | ") (host-write-dec (aref (isa.gs::gsm-vx g) i))
        (host-write-string " ") (host-write-dec (aref (isa.gs::gsm-vy g) i))
        (host-write-string " z ") (host-write-udec (aref (isa.gs::gsm-vz g) i))
        (host-write-string " c ") (host-write-hex (aref (isa.gs::gsm-vc g) i) 8)
        (host-write-string " stq ") (host-write-hex (f32-bits (aref (isa.gs::gsm-vs g) i)) 8)
        (host-write-string " ") (host-write-hex (f32-bits (aref (isa.gs::gsm-vt g) i)) 8)
        (host-write-string " ") (host-write-hex (f32-bits (aref (isa.gs::gsm-vq g) i)) 8)
        (host-write-string " uv ") (host-write-udec (aref (isa.gs::gsm-vu g) i))
        (host-write-string " ") (host-write-udec (aref (isa.gs::gsm-vv g) i))
        (host-write-string " f ") (host-write-udec (aref (isa.gs::gsm-vf g) i)))
      (host-newline)
      (setq *gs-traced* (+ *gs-traced* 1))))
  nil)

(defun vu1-micro-say ()
  "VU1's micro memory as the trace says it"
  (dotimes (line 512)
    (host-write-string "vu1 micro ") (host-write-hex (* line 32) 4) (host-write-string ":")
    (dotimes (k 8)
      (host-write-string " ") (host-write-hex (bswap 32 (mem-read 32 (+ +vu1-micro+ (* line 32) (* k 4)))) 8))
    (host-newline))
  nil)

(defun vu1-program-traced (pc)
  "a program VU1 starts at PC, said while the trace runs"
  (declare (type (unsigned-byte 32) pc))
  (when (and (= *gif-trace* 0) (< *vblanks* *gs-trace-until*))
    (host-write-string "vu1 program frame ") (host-write-udec *vblanks*) (host-write-string " pc ")
    (host-write-hex pc 4) (host-write-string " vi")
    (dotimes (i 16) (host-write-string " ") (host-write-hex (aref (isa.vu:vu-vi *vu1*) i) 4))
    (host-newline))
  nil)
