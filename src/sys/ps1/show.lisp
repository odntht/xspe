;;;; show.lisp - the PS1 through the presenter: its primitives drawn on Vulkan, its display area shown.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded by the binary only (XSPE_MACHINE_MAIN), after the presenter.
;;;;
;;;; With *VK-RASTER* 1 (--raster 1) the presenter keeps a copy of VRAM on
;;;; the GPU (src/present/raster.lisp): every primitive the GPU draws is
;;;; drawn there from the GPU's own rules (src/isa/psxgpu/prim.lisp and
;;;; pixel.lisp, by src/present/pixeldraws.lisp), and what VRAM gets otherwise (fills, copies, transfers from the CPU) is
;;;; uploaded from the machine's VRAM; the display area is shown from that
;;;; copy. The machine's VRAM stays the reference rasterizer's, the one the
;;;; CPU reads and the frame hashes are made of: --raster-check N compares
;;;; the two every N frames.
;;;;
;;;; In a build whose GPU host is the Voodoo (src/present/vdraster.lisp) the
;;;; copy is the card's back buffer: a primitive the card does not draw comes
;;;; back as 2, and its rectangle is uploaded from the machine's VRAM (the
;;;; hybrid's CPU side); a 24-bit display area is shown as a picture.
;;;;
;;;; The console's output mode for the presenter (PRESENT-VIDEO-MODE): a TV's
;;;; picture, 640x480 for NTSC and 768x576 for PAL whatever the GPU's
;;;; horizontal resolution (all five fill the same 4:3 picture), in the
;;;; window's shape --video-aspect gives (4:3, 16:9, or none: stretched),
;;;; said again when the game changes between NTSC and PAL. The PS1 has no
;;;; video setting a game reads: --video-out auto changes nothing in it.
;;;;
;;;; With *VK-RASTER* 0 the display area of the machine's VRAM (present.lisp)
;;;; becomes a picture of its size (src/present/picture.lisp). Either way
;;;; the frame is blitted to the window or, offscreen, to the image the
;;;; device layer reads back and, with --dump-frames, writes as a PPM.

(in-package :sys.ps1)

(declaim (type u8 *vk-raster* *video-aspect* *video-told*) (type u64 *raster-check* *raster-check-draws*))
(defparameter *vk-raster* 0)
(defparameter *raster-check* 0)
(defparameter *raster-check-draws* 0)   ; --raster-check-draws: the differing draws still to name
(defparameter *video-aspect* 0)         ; --video-aspect: 0 4:3, 1 16:9, 2 stretch
(defparameter *video-told* 0)           ; the mode last told to the presenter: 0 none, 1 NTSC, 2 PAL

(defun ps1-video-mode ()
  "the console's output mode to the presenter, when it is not the one told last"
  (let ((m (if (gpu-pal-p *gpu*) 2 1)))
    (unless (= m *video-told*)
      (setq *video-told* m)
      (present:present-video-mode (if (= m 2) 768 640) (if (= m 2) 576 480)
                                  (case *video-aspect* (0 4) (1 16) (t 0)) (case *video-aspect* (0 3) (1 9) (t 0)))))
  nil)

(defun ps1-raster-open ()
  "the presenter's copy of VRAM, from the machine's -> 0, or negative (drawn in software only then)"
  (let ((r (present:present-raster-open 1024 512)))
    (if (/= r 0)
        (setq *vk-raster* 0)
        (progn (setq *vk-raster* 1) (raster-upload 0 0 1024 512)))
    r))

(defun raster-upload (x y w h)
  "VRAM's rectangle (in VRAM) to the presenter's copy"
  (declare (type u32 x y w h))
  (let ((at (present:present-raster-upload-begin w h)) (o 0))
    (declare (type u32 o))
    (dotimes (j h)
      (dotimes (i w)
        (present:present-raster-put16 (+ at o) (vram-ref *gpu* (+ x i) (+ y j)))
        (setq o (+ o 2))))
    (present:present-raster-upload x y w h at))
  nil)

(defun ps1-draw-check (gpu)
  "--raster-check-draws: the rectangle of the primitive the presenter drew, its pixels against the
   reference's; a draw that differs is named with its state"
  (declare (type gpu gpu))
  (let* ((gfx (gpu-gfx gpu)) (x (present:present-raster-want-x)) (y (present:present-raster-want-y))
         (w (present:present-raster-want-w)) (h (present:present-raster-want-h)) (n 0) (first 0))
    (declare (type u32 n first))
    (when (and (> w 0) (> h 0) (<= (+ x w) 1024) (<= (+ y h) 512)
               (= (present:present-raster-read x y w h) 0))
      (dotimes (j h)
        (dotimes (i w)
          (unless (= (present:present-raster-get (* 2 (+ i (* j w))) 2) (vram-ref gpu (+ x i) (+ y j)))
            (when (= n 0) (setq first (+ i (* j w))))
            (setq n (+ n 1)))))
      (unless (= n 0)
        (setq *raster-check-draws* (- *raster-check-draws* 1))
        (say 0 "raster check draw, frame " (udec *frames*) ": " (udec n) " pixels differ in " (udec x) "," (udec y)
             " " (udec w) "x" (udec h) ", the first at +" (udec (mod first w)) ",+" (udec (floor first w))
             " host " (hex (present:present-raster-get (* 2 first) 2) 4)
             " ref " (hex (vram-ref gpu (+ x (mod first w)) (+ y (floor first w))) 4)
             "; topology " (udec (gs primitive topology)) " textured " (udec (gs texture 0 enable))
             " format " (hex (gs texture 0 format) 5) " function " (udec (gs texture 0 function))
             " page " (hex (gs texture 0 address) 6) " clut " (hex (gs texture 0 clut-address) 6)
             " colour " (hex (gs immediate 0 color) 6) " uv " (udec (gs immediate 0 u)) "," (udec (gs immediate 0 v))
             " combine " (udec (gs combine enable)) " dither " (udec (gs raster dither)))
        (when (= (gs texture 0 enable) 1)
          (let* ((format (gs texture 0 format))
                 (pw (cond ((= format (texfmt-code index4)) 64) ((= format (texfmt-code index8)) 128) (t 256)))
                 (cn (cond ((= format (texfmt-code index4)) 16) ((= format (texfmt-code index8)) 256) (t 0)))
                 (px (logand (ash (gs texture 0 address) -1) 1023)) (py (ash (gs texture 0 address) -11))
                 (cx (logand (ash (gs texture 0 clut-address) -1) 1023)) (cy (ash (gs texture 0 clut-address) -11)))
            (declare (type u32 format pw cn px py cx cy))
            (say 0 "  its page " (udec px) "," (udec py) " differs in " (udec (ps1-region-diff gpu px py (min pw (- 1024 px)) (min 256 (- 512 py))))
                 " pixels, its CLUT " (udec cx) "," (udec cy) " in " (udec (ps1-region-diff gpu cx cy (min cn (- 1024 cx)) 1))))))))
  nil)

(defun ps1-region-diff (gpu x y w h)
  "how many pixels of VRAM's rectangle (X, Y, W, H) the presenter's copy has other than the reference"
  (declare (type gpu gpu) (type u32 x y w h))
  (let ((n 0))
    (declare (type u32 n))
    (when (and (> w 0) (> h 0) (= (present:present-raster-read x y w h) 0))
      (dotimes (j h)
        (dotimes (i w)
          (unless (= (present:present-raster-get (* 2 (+ i (* j w))) 2) (vram-ref gpu (+ x i) (+ y j)))
            (setq n (+ n 1))))))
    n))

(macrolet ((px-card () `(present:define-pixel-draws (px-card ,@(first *px-draws*)) ,@(rest *px-draws*)))) (px-card))

(declaim (type u32 *drawn-command*))
(defparameter *drawn-command* 0 "the first word of the primitive that is being drawn")

(defun gpu-drawing (gpu command)
  "what the primitive reads, before the processor has drawn it (the hosts that draw it by its rules)"
  (declare (type u32 command))
  (setq *drawn-command* command)
  (build-case ((:gpu-voodoo :gpu-pica) nil) (t (when (= *vk-raster* 1) (px-take *gpu* command 1))))
  nil)

(defun gpu-drawn (gpu)
  "the primitive the processor drew, to the presenter: by its rules, or said in the abstract state to a card with other
   means (src/present/vdraster.lisp), whose 2 is the part that the processor does: the rectangle it wants from VRAM"
  (when (= *vk-raster* 1)
    (build-case
      ((:gpu-voodoo :gpu-pica)
       (let ((r (present:present-raster-draw (gpu-gfx gpu))))
         (declare (type u8 r))
         (if (= r 2)
             (gpu-written gpu (present:present-raster-want-x) (present:present-raster-want-y)
                          (present:present-raster-want-w) (present:present-raster-want-h))
             (when (and (= r 1) (> *raster-check-draws* 0))
               (ps1-draw-check gpu)))))
      (t (do-px-draws (*gpu* *drawn-command* from to) (px-card *gpu* *drawn-command* from to)
           (gpu-written gpu 0 (wrap 32 from) 1024 (wrap 32 (max 0 (- to from))))))))
  nil)

(defun gpu-written (gpu x y w h)
  "the rectangle, wrapped at VRAM's edges: up to four pieces"
  (declare (type u32 x y w h) (ignorable gpu))
  (when (and (= *vk-raster* 1) (> w 0) (> h 0))
    (let* ((x0 (logand x 1023)) (y0 (logand y 511))
           (w0 (min w (- 1024 x0))) (h0 (min h (- 512 y0)))
           (w1 (- (min w 1024) w0)) (h1 (- (min h 512) h0)))
      (raster-upload x0 y0 w0 h0)
      (when (> w1 0) (raster-upload 0 y0 w1 h0))
      (when (> h1 0) (raster-upload x0 0 w0 h1))
      (when (and (> w1 0) (> h1 0)) (raster-upload 0 0 w1 h1))))
  nil)

(defun ps1-raster-check ()
  "the presenter's VRAM against the machine's: say how many pixels differ, the first of them -> that count"
  (if (/= (present:present-raster-read 0 0 1024 512) 0)
      0
      (let ((n 0) (first #xFFFFFFFF))
        (declare (type u32 n first))
        (dotimes (i 524288)
          (unless (= (present:present-raster-get (* 2 i) 2) (aref (gpu-vram *gpu*) i))
            (when (= n 0) (setq first i))
            (setq n (+ n 1))))
        (if (= n 0)
            (say 0 "raster check frame " (udec *frames*) ": VRAM equal")
            (say 0 "raster check frame " (udec *frames*) ": " (udec n) " pixels differ, the first at "
                 (udec (logand first 1023)) "," (udec (ash first -10)) " vk " (hex (present:present-raster-get (* 2 first) 2) 4)
                 " ref " (hex (aref (gpu-vram *gpu*) first) 4)))
        n)))

(define-picture-show ps1-show-pixels
  (if (= *show-vram* 1) (+ 1024 (* 65536 512)) (display-size))
  (x y)
  (logior (ash (if (= *show-vram* 1) (vram-rgb (vram-ref *gpu* x y)) (display-rgb *gpu* x y)) 8) #xFF))

(defun ps1-show ()
  "show the display area (all of VRAM with *SHOW-VRAM*), or black with the display off"
  (ps1-video-mode)
  (when (and (/= *raster-check* 0) (= *vk-raster* 1) (= (mod *frames* *raster-check*) 0))
    (ps1-raster-check))
  (let* ((s (if (= *show-vram* 1) (+ 1024 (* 65536 512)) (display-size))) (w (logand s #xFFFF)) (h (ash s -16)))
    (cond ((or (and (= *show-vram* 0) (not (gpu-display-enabled-p *gpu*))) (= w 0) (= h 0))
           (present:present-show-black))
          ;; 1: the presenter's memory cannot show it (24-bit on a Voodoo): the picture below
          ((and (= *vk-raster* 1)
                (= (if (= *show-vram* 1)
                       (present:present-raster-show 0 0 1024 512 0)
                       (present:present-raster-show (gpu-disp-x *gpu*) (gpu-disp-y *gpu*) w h
                                                    (if (gpu-24bit-p *gpu*) 1 0)))
                   0))
           nil)
          (t (ps1-show-pixels))))
  nil)
