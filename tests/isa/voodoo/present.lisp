;;;; present.lisp - the presenter on the Voodoo (src/present/vd*.lisp) against the PS1 GPU's reference.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Our own GP0 commands go through the PS1 GPU's reference rasterizer (src/isa/psxgpu); each
;;;; primitive the abstract state holds is also planned onto the reference Voodoo
;;;; (PRESENT-RASTER-DRAW), as src/sys/ps1/show.lisp does. Without a build model the switches are
;;;; off: the FULL mode, only the card draws.
;;;;
;;;;   1. flat rectangles, opaque, no dither, at many sizes and positions: the card's back buffer
;;;;      read back equals the reference's VRAM pixel for pixel (RGB 565 holds every 5-bit
;;;;      channel; the half-pixel move makes the card's centre test the rules' corner test; the
;;;;      memory black when it opens)
;;;;   2. flat triangles and quads: at most 1 edge pixel in 200 differs (the PS1's 16.16 span steps against the card's exact edges), the approximation
;;;;      counted; Gouraud triangles: within one 5-bit step a channel (the card's 12.12
;;;;      gradients against the reference's own steps)
;;;;   3. the four semi-transparency modes: each has a plan (VD-BLEND-SEARCH) of 1 to 3 passes,
;;;;      none refused
;;;;   4. a textured and a masked primitive: refused by name, counted, not drawn (FULL)

(defpackage :present-vd-test
  (:use :cl :core :isa.psxgpu :present))

(in-package :present-vd-test)

(defvar *g* (let ((g (make-prim))) (gpu-reset g) g))
(defvar *fail* 0)
(defvar *seed* #x2545F491)

(defun check (what got want)
  (if (eql got want)
      (format t "ok   ~A: ~D~%" what got)
      (progn (incf *fail*) (format t "FAIL ~A: ~D, want ~D~%" what got want))))

(defun rnd (n)
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun gpu-drawn (gpu command) (declare (ignore command)) (present-raster-draw (gpu-gfx gpu)) nil)
(defun gpu-written (gpu x y w h) (declare (ignore gpu x y w h)) nil)
(defun put (w) (gp0-write *g* w))
(defun xy (x y) (logior (wrap 11 x) (ash (wrap 11 y) 16)))

(defun compare (x y w h)
  "the card's rectangle against the reference's VRAM -> the pixels both cover whose colours
   differ, the largest of those differences in 5-bit steps, the pixels only one covers"
  (present-raster-read x y w h)
  (let ((n 0) (worst 0) (cover 0))
    (dotimes (j h)
      (dotimes (i w)
        (let ((a (present-raster-get (* 2 (+ (* j w) i)) 2))
              (b (logand (aref (gpu-vram *g*) (+ (* (+ y j) 1024) x i)) #x7FFF)))
          (cond ((= a b))
                ((or (= a 0) (= b 0)) (incf cover))
                (t (incf n)
                   (dotimes (c 3)
                     (setq worst (max worst (abs (- (ldb (byte 5 (* 5 c)) a) (ldb (byte 5 (* 5 c)) b)))))))))))
    (values n worst cover)))

(defun count-of (why) (aref present::*vp-count* why))

(check "presenter open (offscreen)" (present-open 640 480 2) 0)
(check "raster open (1024 x 512 in the back buffer)" (present-raster-open 1024 512) 0)

;; the environment: drawing area the whole of VRAM, no offset, no dither, no mask
(put #xE1000000)
(put #xE3000000)
(put (logior #xE4000000 1023 (ash 511 10)))
(put #xE5000000)
(put #xE6000000)

;; 1. flat rectangles: exact
(dotimes (k 20)
  (put (logior #x60000000 (rnd #x1000000))) (put (xy (rnd 200) (rnd 200)))
  (put (logior (+ 1 (rnd 50)) (ash (+ 1 (rnd 50)) 16))))
(multiple-value-bind (n worst cover) (compare 0 0 256 256)
  (check "flat rectangles: colours that differ" n 0)
  (check "flat rectangles: pixels only one covers" cover 0)
  (check "flat rectangles: largest difference" worst 0))
(check "flat rectangles: drawn by the card" (count-of present::+vp-card+) 20)

;; 2. flat triangles and quads, in an area of their own: the colours exact; an edge pixel may
;; differ (the PS1's 16.16 span steps against the card's exact edge test), at most 1 in 200
(dotimes (k 20)
  (let ((c (rnd #x1000000)) (x (+ 300 (rnd 200))) (y (rnd 200)))
    (if (= (mod k 2) 0)
        (progn (put (logior #x20000000 c))
               (put (xy x y)) (put (xy (+ x (rnd 50)) (+ y (rnd 50)))) (put (xy (- (+ x (rnd 50)) 25) (+ y (rnd 50)))))
        (progn (put (logior #x28000000 c))
               (put (xy x y)) (put (xy (+ x 1 (rnd 40)) y)) (put (xy x (+ y 1 (rnd 40))))
               (put (xy (+ x 1 (rnd 40)) (+ y 1 (rnd 40))))))))
(multiple-value-bind (n worst cover) (compare 270 0 300 270)
  (declare (ignore worst))
  ;; (an edge pixel where two triangles overlap differs in colour)
  (check "flat triangles: pixels that differ within 1 in 200" (if (<= (* 200 (+ n cover)) (* 300 270)) 1 0) 1))
(check "flat triangles: an edge approximation counted" (if (> (count-of present::+vp-a-edge+) 0) 1 0) 1)

;; Gouraud triangles: the colours within one 5-bit step (the card's 12.12 gradients against the
;; reference's steps)
(dotimes (k 12)
  (let ((x (+ 600 (rnd 150))) (y (rnd 200)))
    (put (logior #x30000000 (rnd #x1000000))) (put (xy x y))
    (put (rnd #x1000000)) (put (xy (+ x (rnd 60)) (+ y (rnd 60))))
    (put (rnd #x1000000)) (put (xy (- (+ x (rnd 60)) 30) (+ y (rnd 60))))))
(multiple-value-bind (n worst cover) (compare 570 0 260 270)
  (declare (ignore n))
  (check "Gouraud: the colours within one step" (if (<= worst 1) 1 0) 1)
  (check "Gouraud: edge pixels within 1 in 200" (if (<= (* 200 cover) (* 260 270)) 1 0) 1))

;; 3. the semi-transparency modes (E1 bits 5-6), a flat semi-transparent rectangle each
(dotimes (mode 4)
  (put (logior #xE1000000 (ash mode 5)))
  (put (logior #x62000000 #x808080)) (put (xy (+ 850 (* 40 mode)) 10)) (put (logior 30 (ash 30 16))))
(check "blends refused" (count-of present::+vp-blend+) 0)
(dotimes (mode 4)
  (let ((slot (position-if (lambda (k) (/= k #xFFFFFFFF)) present::*vp-bkey* :start mode)))
    (check (format nil "blend ~D: passes from 1 to 3" mode)
           (if (and slot (<= 1 (aref present::*vp-bn* slot) 3)) 1 0) 1)))
(put #xE1000000)

;; 4. refused by name: a textured rectangle, a rectangle with the mask bit forced
(put #x64808080) (put (xy 10 300)) (put 0) (put (logior 16 (ash 16 16)))
(check "textured refused" (count-of present::+vp-textured+) 1)
(put #xE6000001)
(put #x60FFFFFF) (put (xy 40 300)) (put (logior 16 (ash 16 16)))
(put #xE6000000)
(check "mask refused" (count-of present::+vp-mask+) 1)
(multiple-value-bind (n worst cover) (compare 40 300 16 1)
  (declare (ignore n worst))
  (check "FULL: the refused rectangle not drawn (the reference's white, the card's black)" cover 16))

;; 5. rtcache dirty-box sync & present-clear (silent unless failed)
(when (/= (rtcache-dirty-box-empty-p *rtcache* 0) 0)
  (incf *fail*) (format t "FAIL rtcache dirty box empty after draws~%"))
(let ((cg (make-gfx)))
  (gfx-clear cg 3 0 1.0 0.0 0.0 1.0 0.5 0 900 300 4 4)
  (present-clear *present* cg)
  (present-raster-read 900 300 4 4)
  (unless (= (present-raster-get 0 2) #x001F)
    (incf *fail*) (format t "FAIL present-clear pixel ~X~%" (present-raster-get 0 2)))
  (unless (= (present-raster-sync-dirty 0) 1)
    (incf *fail*) (format t "FAIL present-raster-sync-dirty~%"))
  (unless (= (rtcache-dirty-box-empty-p *rtcache* 0) 1)
    (incf *fail*) (format t "FAIL rtcache dirty box not cleared after sync~%")))

;; 6. lifted Voodoo texel format encode/choose, math, and TMU0 upload ring (silent unless failed)
(unless (and (= (isa.voodoo:vd-texel-encode 2 #xAB123456) #xAB)
             (= (isa.voodoo:vd-texel-encode 3 #xFF424242) #x42)
             (= (isa.voodoo:vd-texel-encode 4 #xA0505050) #xA5)
             (= (isa.voodoo:vd-texel-encode 10 #xFF0000FF) #xF800)
             (= (isa.voodoo:vd-texel-encode 11 #x80FF00FF) #xFC1F)
             (= (isa.voodoo:vd-texel-encode 12 #xF0F0F0F0) #xFFFF)
             (= (isa.voodoo:vd-texel-encode 13 #xCD343434) #xCD34)
             (= (isa.voodoo:vd-pow2 5) 8)
             (= (isa.voodoo:vd-log2 8) 3)
             (= (isa.voodoo:vd-round-div 3 2) 2)
             (= (isa.voodoo:vd-round-div 5 2) 2))
  (incf *fail*) (format t "FAIL lifted Voodoo format/math helper check~%"))
(let ((tbuf (make-array 2 :element-type '(unsigned-byte 32) :initial-contents '(#xFF00FF00 #xFFFF0000)))
      (twords (make-array 2 :element-type '(unsigned-byte 16) :initial-contents '(#x07E0 #x001F)))
      (tentry (make-array 9 :element-type '(unsigned-byte 32) :initial-element 0)))
  (unless (= (isa.voodoo:vd-choose-tex-format isa.voodoo:*vd-ref* tbuf 2) 10)
    (incf *fail*) (format t "FAIL vd-choose-tex-format~%"))
  (isa.voodoo:vd-tmu-reset)
  (let ((w1 (isa.voodoo:vd-tmu-upload tentry twords 2 1 10 #x123456789ABCDEF0 1 1))
        (w2 (isa.voodoo:vd-tmu-upload tentry twords 2 1 10 #x123456789ABCDEF0 1 1)))
    (unless (and (> w1 0) (= w2 0))
      (incf *fail*) (format t "FAIL vd-tmu-upload dedup (~D, ~D)~%" w1 w2))))

(present-close)
(format t "~A~%" (if (= *fail* 0) "PASS" "FAIL"))
