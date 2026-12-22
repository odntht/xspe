;;;; cmd.lisp - GX's command stream on hand-made cases: a quad's coverage and colour, the TEV, textures, a copy, the XFB.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case sends the words libogc's GX sends (gx.c) through the
;;;; write-gather pipe's stream, then prints what GX drew; its label holds
;;;; the value worked out by hand from the registers' meaning (README.md).
;;;; The set-up is Amberlith's gcgx suite's: a 640 x 480 viewport, guOrtho
;;;; from 0 to 10, one colour channel from the vertices, one texture
;;;; coordinate from the vertices through the identity at XF F0h.

(in-package :isa.gx)

(declaim (type flipper *g*))
(defvar *g* (make-flipper))

(defun show (what v)
  (format t "~A:~{ ~X~}~%" what (if (listp v) v (list v))))

(defun f32w (f) (f32-bits (float f 1.0)))
(defun push8 (b) (gx-fifo-push *g* 1 b))
(defun push16 (h) (gx-fifo-push *g* 2 h))
(defun push32 (w) (gx-fifo-push *g* 4 w))
(defun bp-load (reg v) (push8 #x61) (push32 (logior (ash reg 24) (logand v #xFFFFFF))))
(defun cp-load (reg v) (push8 #x08) (push8 reg) (push32 v))
(defun xf-load (addr &rest words)
  (push8 #x10) (push16 (- (length words) 1)) (push16 addr) (dolist (w words) (push32 w)))

(defun vertex (x y z color s tt)
  (push32 (f32w x)) (push32 (f32w y)) (push32 (f32w z)) (push32 color) (push32 (f32w s)) (push32 (f32w tt)))

(defun quad (x0 y0 x1 y1 z color)
  (push8 #x80) (push16 4)
  (vertex x0 y0 z color 0 0) (vertex x1 y0 z color 1 0) (vertex x1 y1 z color 1 1) (vertex x0 y1 z color 0 1))

(defun pix (x y) (gx-peek-color *g* x y 1))

(defun tev-pass ()
  "stage 0: d = the rasterized colour and alpha, as GX_PASSCLR"
  (bp-load #xC0 (logior 10 (ash 15 4) (ash 15 8) (ash 15 12) (ash 1 19)))
  (bp-load #xC1 (logior (ash 5 4) (ash 7 7) (ash 7 10) (ash 7 13) (ash 1 19))))

(defun setup ()
  (gx-reset *g*)
  ;; vertex format 0: position XYZ f32, colour 0 RGBA8, texture 0 ST f32; all three in the vertex
  (cp-load #x50 (logior (ash 1 9) (ash 1 13)))
  (cp-load #x60 1)
  (cp-load #x70 (logior 1 (ash 4 1) (ash 1 13) (ash 5 14) (ash 1 21) (ash 4 22)))
  ;; the position matrix 0 and the identity at GX_IDENTITY (60: words F0h-FBh)
  (xf-load 0 (f32w 1) 0 0 0 0 (f32w 1) 0 0 0 0 (f32w 1) 0)
  (xf-load #xF0 (f32w 1) 0 0 0 0 (f32w 1) 0 0 0 0 (f32w 1) 0)
  (xf-load #x1018 (ash 60 6))
  ;; guOrtho(0, 480, 0, 640, 0, 10), then GX_SetViewport(0, 0, 640, 480, 0, 1)
  (xf-load #x1020 (f32w (/ 2.0 640)) (f32w -1) (f32w (/ -1.0 240)) (f32w 1) (f32w -0.1) (f32w -1) 1)
  (xf-load #x101A (f32w 320) (f32w -240) (f32w 16777215) (f32w 662) (f32w 582) (f32w 16777215))
  ;; one channel from the vertex, unlit; one texture coordinate from texture 0
  (xf-load #x1009 1)
  (xf-load #x100E 1) (xf-load #x1010 1)
  (xf-load #x103F 1) (xf-load #x1040 (ash 5 7))
  ;; one texture coordinate, one channel, one stage; the scissor the whole 640 x 480; swap table 0
  ;; the identity; the alpha test always passes; colour updates; depth before the TEV
  (bp-load #x00 (logior 1 (ash 1 4)))
  (bp-load #x20 (logior 342 (ash 342 12))) (bp-load #x21 (logior (+ 479 342) (ash (+ 639 342) 12)))
  (bp-load #x59 (logior 171 (ash 171 10)))
  (bp-load #xF6 4) (bp-load #xF7 (logior 2 (ash 3 2)))
  (bp-load #xF3 (logior (ash 7 16) (ash 7 19)))
  (bp-load #x41 8) (bp-load #x43 (ash 1 6))
  (bp-load #x28 0)
  (tev-pass))

(defun run-cmd ()
  (setup)
  ;; a rectangle from (100, 40) to (164, 80) in #x3CB478FF over a fill of #x123456FF
  (quad 90 30 180 90 -9 #x123456FF)
  (quad 100 40 164 80 -2 #x3CB478FF)
  (show "rectangle: (100,40) (163,79) inside, (99,40) (164,79) (100,80) outside (FF3CB478 FF3CB478 FF123456 FF123456 FF123456)"
        (list (pix 100 40) (pix 163 79) (pix 99 40) (pix 164 79) (pix 100 80)))
  (show "triangles drawn, pixels written: 90 x 60 + 64 x 40 = 7960 (4 1F18)" (list (fl-triangles *g*) (fl-pixels *g*)))
  ;; a draw-done and a token with its interrupt
  (bp-load #x45 2) (bp-load #x48 #xBEEF)
  (show "finish, token, token interrupts (1 BEEF 1)" (list (fl-finish *g*) (fl-token *g*) (fl-token-int *g*)))
  ;; the TEV: d = C0, a = C1, c zero: C0 + C1 = (40 50 60) + (11 22 33) = 51 72 93
  (bp-load #xE2 (logior #x40 (ash #xFF 12))) (bp-load #xE3 (logior #x60 (ash #x50 12)))
  (bp-load #xE4 (logior #x11 (ash #xFF 12))) (bp-load #xE5 (logior #x33 (ash #x22 12)))
  (bp-load #xC0 (logior 2 (ash 15 4) (ash 15 8) (ash 4 12) (ash 1 19)))
  (quad 200 40 216 56 -2 #x000000FF)
  (show "TEV C0 + C1 (FF517293)" (pix 208 48))
  ;; c = HALF: (a (256 - 129) + b 129 + 128) >> 8 of a = C0 (0 64 C8), b = C1 (64 C8 FA): 32 96 E1
  (bp-load #xE2 (ash #xFF 12)) (bp-load #xE3 (logior #xC8 (ash #x64 12)))
  (bp-load #xE4 (logior #x64 (ash #xFF 12))) (bp-load #xE5 (logior #xFA (ash #xC8 12)))
  (bp-load #xC0 (logior 15 (ash 13 4) (ash 4 8) (ash 2 12) (ash 1 19)))
  (quad 200 40 216 56 -2 #x000000FF)
  (show "TEV lerp by one half (FF3296E1)" (pix 208 48))
  ;; an alpha compare of red, green-red and blue-green-red reads the colour operands, a constant one too ([DOLPHIN]
  ;; Tev.cpp fills the inputs of both from the stage's constant): alpha 1 where a = K0 = (10 20 30) equals b = C0, the
  ;; same colour, then where it is greater than b = 0; the pixel format RGBA6 keeps the alpha, and the peek reads it as it is
  (bp-load #x43 (logior 1 (ash 1 6))) (bp-load #x41 (logior 8 16))
  (bp-load #xE2 #x10) (bp-load #xE3 (logior #x30 (ash #x20 12)))
  (bp-load #xE0 (logior #x10 (ash 1 23))) (bp-load #xE1 (logior #x30 (ash #x20 12) (ash 1 23)))
  (bp-load #xF6 (logior 4 (ash 12 4)))               ; the colour's constant K0, the alpha's 1
  (show "alpha compares of the constant: equal to C0, greater than 0, each by R8 GR16 BGR24 (FF102030 six times)"
        (loop for (b equal) in '((2 1) (15 0))
              append (loop for size below 3
                           do (bp-load #xC0 (logior 15 (ash 15 4) (ash b 8) (ash 14 12) (ash 1 19)))
                              (bp-load #xC1 (logior (ash 7 4) (ash 6 7) (ash 7 10) (ash 7 13) (ash 3 16) (ash equal 18)
                                                    (ash 1 19) (ash size 20)))
                              (quad 200 40 216 56 -2 #x000000FF)
                           collect (gx-peek-color *g* 208 48 2))))
  (bp-load #x43 (ash 1 6)) (bp-load #x41 8) (bp-load #xF6 4)
  ;; sixteen stages each adding their constant: K0-K3 = (1 2 3) (4 5 6) (7 8 9) (A B C) four times: 58 68 78
  (dotimes (k 4)
    (bp-load (+ #xE0 (* 2 k)) (logior (+ 1 (* 3 k)) (ash 1 23)))
    (bp-load (+ #xE1 (* 2 k)) (logior (+ 3 (* 3 k)) (ash (+ 2 (* 3 k)) 12) (ash 1 23))))
  (bp-load #x00 (logior 1 (ash 1 4) (ash 15 10)))
  (dotimes (s 16)
    (bp-load (+ #xC0 (* 2 s)) (logior (if (= s 0) 15 0) (ash 15 4) (ash 15 8) (ash 14 12) (ash 1 19)))
    (bp-load (+ #xC1 (* 2 s)) (logior (ash 5 4) (ash 7 7) (ash 7 10) (ash 7 13) (ash 1 19))))
  (dotimes (p 8)
    (bp-load (+ #xF6 p) (logior (if (= p 0) 4 (if (= p 1) (logior 2 (ash 3 2)) 0))
                                (ash (+ 12 (logand (* 2 p) 3)) 4) (ash (+ 12 (logand (+ (* 2 p) 1) 3)) 14)))
    (bp-load (+ #x28 p) 0))
  (quad 200 40 216 56 -2 #x000000FF)
  (show "sixteen stages of K0-K3 (FF586878)" (pix 208 48))
  (bp-load #x00 (logior 1 (ash 1 4)))
  (bp-load #xF6 4) (bp-load #xF7 (logior 2 (ash 3 2)))
  (tev-pass)
  ;; an I8 texture of 16 x 8 at 10000h, texel (x, y) = 16 y + x, drawn at one texel a pixel from (64, 256)
  (dotimes (y 8)
    (dotimes (x 16)
      (mem-write 8 (+ #x10000 (* 32 (+ (* (ash y -2) 2) (ash x -3))) (* 8 (logand y 3)) (logand x 7)) (+ (* 16 y) x))))
  (bp-load #x80 0)                                   ; clamp, nearest
  (bp-load #x88 (logior 15 (ash 7 10) (ash 1 20)))   ; 16 x 8, I8
  (bp-load #x94 (ash #x10000 -5))
  (bp-load #x30 15) (bp-load #x31 7)
  (bp-load #x28 (logior 0 (ash 0 3) (ash 1 6)))      ; texture map 0, coordinate 0, on
  (bp-load #xC0 (logior 8 (ash 15 4) (ash 15 8) (ash 15 12) (ash 1 19)))
  (quad 64 256 80 264 -2 #x000000FF)
  (show "I8 texels (0,0) (15,0) (3,5) (15,7): (FF000000 FF0F0F0F FF535353 FF7F7F7F)"
        (list (pix 64 256) (pix 79 256) (pix 67 261) (pix 79 263)))
  ;; a CMPR texture of 8 x 8 at 18000h, its first row's indices 0 1 2 3 in both upper blocks: the left
  ;; block red over black (four colours: the third 5/8 red, 9F; the fourth 3/8, 5F), the right black
  ;; under blue (three: the third and fourth the mean, 7F)
  (dolist (b '((#x18000 #xF800 #x0000) (#x18008 #x0000 #x001F)))
    (mem-write 16 (first b) (second b)) (mem-write 16 (+ (first b) 2) (third b))
    (dotimes (r 4) (mem-write 8 (+ (first b) 4 r) #x1B)))
  (bp-load #x88 (logior 7 (ash 7 10) (ash 14 20)))
  (bp-load #x94 (ash #x18000 -5))
  (bp-load #x30 7) (bp-load #x31 7)
  (quad 120 256 128 264 -2 #x000000FF)
  (show "CMPR row 0: (FFFF0000 FF000000 FF9F0000 FF5F0000 FF000000 FF0000FF FF00007F FF00007F)"
        (loop for x from 120 below 128 collect (pix x 256)))
  (bp-load #x28 0) (tev-pass)
  ;; an RGBA8 texture copy of (100, 40) 4 x 4 to 20000h: the rectangle's colour in every texel
  (bp-load #x49 (logior 100 (ash 40 10))) (bp-load #x4A (logior 3 (ash 3 10)))
  (bp-load #x4B (ash #x20000 -5)) (bp-load #x4D 2)
  (bp-load #x53 (logior (ash 21 12) (ash 22 18))) (bp-load #x54 21)  ; 0 0 21 22 21 0 0, as libogc's default
  (bp-load #x52 (logior (ash 6 4)))
  (show "RGBA8 copy, texel 0's AR and GB, texel 15's (FF3C B478 FF3C B478)"
        (list (mem-read 16 #x20000) (mem-read 16 #x20020) (mem-read 16 #x2001E) (mem-read 16 #x2003E)))
  ;; a display copy of 4 x 2 at (100, 40): black's and the colour's Y'CbCr; white: Y' EB
  (quad 300 40 316 42 -2 #xFFFFFFFF)
  (bp-load #x49 (logior 300 (ash 40 10))) (bp-load #x4A (logior 3 (ash 1 10)))
  (bp-load #x4B (ash #x30000 -5)) (bp-load #x4D 1) (bp-load #x4E 256)
  (bp-load #x52 (ash 1 14))
  (show "display copy of white: Y0 Cb Y1 Cr (EB 80 EB 80)"
        (list (mem-read 8 #x30000) (mem-read 8 #x30001) (mem-read 8 #x30002) (mem-read 8 #x30003)))
  (show "copies (2)" (fl-copies *g*))
  (show "gaps: opcode lighting primitive clip format (0 0 0 0 0)"
        (list (gx-gap-count *g* +gap-opcode+) (gx-gap-count *g* +gap-lighting+) (gx-gap-count *g* +gap-primitive+)
              (gx-gap-count *g* +gap-clip+) (gx-gap-count *g* +gap-format+)))
  ;; fog: its kind is F1h's bits 21-23 (GX_SetFog); EEh holds A, 20 bits
  (bp-load #xEE #xE00000) (quad 400 40 402 42 -2 #xFFFFFFFF)
  (show "EEh's high bits ask for no fog (0)" (gx-gap-count *g* +gap-fog+))
  (bp-load #xEE 0) (bp-load #xF1 (ash 2 21)) (quad 400 40 402 42 -2 #xFFFFFFFF)
  (show "F1h's kind 2 on 4 pixels: said to be left out (4)" (gx-gap-count *g* +gap-fog+))
  (bp-load #xF1 0)
  nil)

(run-cmd)

;; a copy a host keeps (GX-HOST-COPY): the pages it covers counted, an access of GX's that lands on one, at either
;; end, asks the host to write its copies back first (GX-TOUCH); one that lands on none asks nothing
(defvar *heard* nil)
(defun gx-host-write-back (g pa bytes)
  (declare (ignore g))
  (push pa *heard*) (push bytes *heard*)
  nil)
(setf (aref (fl-host-pages *g*) (ash #x40000 -12)) 1)
(gx-read8 *g* #x40010)
(gx-read32 *g* #x40FFE)
(gx-read32 *g* #x3FFFE)
(gx-read16 *g* #x41000)
(gx-read8 *g* #x3FFFF)
(gx-write8 *g* #x40020 1)
(show "accesses heard, address and bytes (40010 1 40FFE 4 3FFFE 4 40020 1)" (reverse *heard*))
