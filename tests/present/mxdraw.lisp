;; The first draws of the Switch's 3D engine (step 9f, src/sys/nx/gpudraw.lisp): SM53 programs translated at run time
;; (MXSPV), cached (src/core/gfx/progs.lisp) and drawn by PRESENT-DRAW (src/present/pdraw.lisp). Colour target 0 is
;; A8B8G8R8 (#xD5), block linear, 64 x 32, cleared to (0 0 1 1). Guest memory: GPU #x300000..#x3FFFFF maps guest
;; #x2000000000, the program region at #x300000, a vertex stream at #x340000 (float x y z w), a constant buffer at
;; #x350000 (bank 0 of the vertex group).
;;
;;   draw 1  VertexB alone (#x300000): attribute 0 to the position, the constant bank's words 0-3 to varying 0;
;;           the pixel program (#x300400) passes varying 0 (flat) to colour target 0 from R0-R3. One triangle over
;;           the target: every pixel the bank's colour (1.0 0.5 0.25 1.0)
;;   draw 2  the same draw again: the program cache's hit, no new module
;;   draw 3  a dual vertex program: VertexA (slot 0, #x300800) writes the position, VertexB (#x300C00) varying 0 =
;;           (0.5 0 0 0); a triangle over the left corner (-1 -1) (0 -1) (-1 3)
;;   draw 4  a vertex program whose branch goes to a word that no encoding matches: refused, counted
;;   draw 5  (step 9g) VertexB of draw 1, a triangle over the right part (0.5 -1) (3 -1) (0.5 3); the pixel program
;;           (#x1400) samples (TEXS 2D.LZ) at (0.75, 0.5) by handle word 1 of the bank SET_BINDLESS_TEXTURE selects
;;           (2, of the pixel group: bound at #x383000, word 0 #xFFFFFFFF and word 1 TIC 0 | TSC 1 << 20). Header 0:
;;           pitch A8B8G8R8, 2 x 1, at #x382000: texel 0 (#x10 #x20 #x30 #xFF), texel 1 (#xC0 #x80 #x40 #xFF).
;;           Sampler 1: clamp to edge, nearest. Its pixels are texel 1: C08040FF
;;   draw 6  the same with handle word 0 (#xFFFFFFFF: header #xFFFFF, past the pool's last), a triangle over the
;;           lower half of draw 5's part (0.5 -4) (3 0) (0.5 0): a 1 x 1 texture of zeros (src/dev/gpu/nvgpu/tic.lisp),
;;           which is read at address 0, and that is said. Its pixels are 00000000
;;   draw 7  VertexB (#x301C00) whose header also writes the first clip distance (OMAP_CLIP_DISTANCE0, a word with
;;           no place yet): its header is refused (reason 1), and the message names the word, not a word of code
;;
;; Lowered with the vulkan resolute (tests/present/gpu.cmake) it prints pixels of target 0; in ctil --eval
;; (mxdrawt.lisp) against the reference device and model.

(defpackage :present-mxdraw-test
  (:use :cl :core :lib :dev.gpu.nvgpu :isa.nvsass)
  (:import-from :dev.gpu.nvgpu #:mx-method-index #:mx-sph-lo #:mx-color-texfmt
                #:*mx-draws* #:*mx-vk-drawn* #:*mx-vk-unshaded* #:*mx-vk-tex-made* #:*mx-vk-why*)
  (:export #:main))

(in-package :present-mxdraw-test)

(defmacro mxi (name &rest idx) (apply #'mx-method-index :3d name idx))
(defun mxm (m v) (mx-3d-method 0 m v 1))

(defun count-line (label x)
  (declare (type (unsigned-byte 64) x))
  (host-write-string label) (host-write-string " ") (host-write-udec x) (host-newline))

(defun show (label x)
  (declare (type (unsigned-byte 32) x))
  (host-write-string label) (host-write-string " ") (host-write-hex x 8) (host-newline))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun sph-bits (words kind field n &optional (w 1) (v 1))
    "WORDS (a list of 20) with N fields of W bits from FIELD (an SPH field of KIND) set to V"
    (let ((lo (mx-sph-lo kind field)))
      (dotimes (k n words)
        (let ((b (+ lo (* k w))))
          (setf (nth (ash b -5) words) (logior (nth (ash b -5) words) (ash v (logand b 31))))))))

  (defun vtg-sph (imap-generic0 omap-position omap-generic0 &optional omap-ps-s)
    "a vertex program's header (type 1, shader type 1)"
    (let ((w (make-list 20 :initial-element 0)))
      (setf (nth 0 w) (logior 1 (ash 1 10)))
      (when imap-generic0 (sph-bits w :vtg 'generic-imap-x 4))
      (when omap-position (sph-bits w :vtg 'omap-position-x 4))
      (when omap-generic0 (sph-bits w :vtg 'generic-omap-x 4))
      (when omap-ps-s (sph-bits w :vtg 'omap-point-sprite-s 1))
      w))

  (defun ps-sph ()
    "a pixel program's header (type 2, shader type 5): generic vector 0 flat (1), colour target 0's four components"
    (let ((w (make-list 20 :initial-element 0)))
      (setf (nth 0 w) (logior 2 (ash 5 10)) (nth 18 w) #xF)
      (sph-bits w :ps 'generic-imap-x 4 2 1)
      w))

  (defun code-words (items)
    "ITEMS (SM53-PROGRAM) as 32-bit words, low then high"
    (loop for x across (isa.nvsass::sm53-program
                        (mapcar (lambda (it) (cons (intern (symbol-name (car it)) :isa.nvsass) (cdr it))) items))
          append (list (ldb (byte 32 0) x) (ldb (byte 32 32) x))))

  (defun mxdraw-programs ()
    "(offset . words): the programs at their offsets in the region"
    (list (cons #x000 (append (vtg-sph t t t)
                              (code-words '((ald :rd 0 :ra 255 :offset #x80 :size 3 :rc 255)
                                            (ast :rd 0 :ra 255 :offset #x70 :size 3 :rc 255)
                                            (mov-c :rd 4 :cbuf-bank 0 :cbuf-offset 0 :mask 15)
                                            (mov-c :rd 5 :cbuf-bank 0 :cbuf-offset 1 :mask 15)
                                            (mov-c :rd 6 :cbuf-bank 0 :cbuf-offset 2 :mask 15)
                                            (mov-c :rd 7 :cbuf-bank 0 :cbuf-offset 3 :mask 15)
                                            (ast :rd 4 :ra 255 :offset #x80 :size 3 :rc 255)
                                            (exit)))))
          (cons #x400 (append (ps-sph)
                              (code-words '((ipa :rd 0 :ra 255 :attr #x80 :mode 0 :pred-d 7)
                                            (ipa :rd 1 :ra 255 :attr #x84 :mode 0 :pred-d 7)
                                            (ipa :rd 2 :ra 255 :attr #x88 :mode 0 :pred-d 7)
                                            (ipa :rd 3 :ra 255 :attr #x8C :mode 0 :pred-d 7)
                                            (exit)))))
          (cons #x800 (append (vtg-sph t t nil)
                              (code-words '((ald :rd 0 :ra 255 :offset #x80 :size 3 :rc 255)
                                            (ast :rd 0 :ra 255 :offset #x70 :size 3 :rc 255)
                                            (exit)))))
          (cons #xC00 (append (vtg-sph nil nil t)
                              (code-words '((mov32i :rd 8 :imm32 #x3F000000)
                                            (ast :rd 8 :ra 255 :offset #x80 :size 0 :rc 255)
                                            (exit)))))
          (cons #x1000 (append (vtg-sph t t nil)
                               (code-words '((ald :rd 0 :ra 255 :offset #x80 :size 3 :rc 255)
                                             (bra :target 32)
                                             (ast :rd 0 :ra 255 :offset #x70 :size 3 :rc 255)
                                             (exit)))))
          (cons #x1400 (append (ps-sph)
                               (code-words '((mov32i :rd 4 :imm32 #x3F400000)
                                             (mov32i :rd 5 :imm32 #x3F000000)
                                             (texs :rd 0 :ra 4 :rb 5 :rd2 2 :offset 1 :swz 4 :ttype 2 :fp32 1)
                                             (exit)))))
          (cons #x1800 (append (ps-sph)
                               (code-words '((mov32i :rd 4 :imm32 #x3F400000)
                                             (mov32i :rd 5 :imm32 #x3F000000)
                                             (texs :rd 0 :ra 4 :rb 5 :rd2 2 :offset 0 :swz 4 :ttype 2 :fp32 1)
                                             (exit)))))
          (cons #x1C00 (append (vtg-sph t t nil t)
                               (code-words '((ald :rd 0 :ra 255 :offset #x80 :size 3 :rc 255)
                                             (ast :rd 0 :ra 255 :offset #x70 :size 3 :rc 255)
                                             (exit))))))))

(defmacro mxdraw-put-programs ()
  "the programs' words into guest memory"
  `(progn ,@(loop for (off . words) in (mxdraw-programs)
                  append (loop for w in words for i from 0
                               collect `(wmem-write 32 ,(+ #x2000000000 off (* 4 i)) ,w)))))

(defun put-f32 (gpa v)
  (declare (type (unsigned-byte 64) gpa) (type single-float v))
  (wmem-write 32 gpa (f32-bits v)))

(defun vertices (x0 y0 x1 y1 x2 y2)
  "three vertices (x y 0 1) into the stream"
  (declare (type single-float x0 y0 x1 y1 x2 y2))
  (let ((b (+ #x2000000000 #x40000)))
    (declare (type (unsigned-byte 64) b))
    (put-f32 b x0) (put-f32 (+ b 4) y0) (put-f32 (+ b 8) 0.0) (put-f32 (+ b 12) 1.0)
    (put-f32 (+ b 16) x1) (put-f32 (+ b 20) y1) (put-f32 (+ b 24) 0.0) (put-f32 (+ b 28) 1.0)
    (put-f32 (+ b 32) x2) (put-f32 (+ b 36) y2) (put-f32 (+ b 40) 0.0) (put-f32 (+ b 44) 1.0))
  nil)

(defun programs (vertex-a vertex-b &optional (pixel #x400))
  "slot 0 (VertexA) at VERTEX-A, or off (#xFFFFFFFF); slot 1 at VERTEX-B; slot 5 the pixel program at PIXEL"
  (declare (type (unsigned-byte 32) vertex-a vertex-b pixel))
  (mxm (mxi set-pipeline-shader 0) (if (= vertex-a #xFFFFFFFF) 0 1))
  (mxm (mxi set-pipeline-program 0) (if (= vertex-a #xFFFFFFFF) 0 vertex-a))
  (mxm (mxi set-pipeline-shader 1) (logior 1 (ash 1 4)))
  (mxm (mxi set-pipeline-program 1) vertex-b)
  (mxm (mxi set-pipeline-shader 5) (logior 1 (ash 5 4)))
  (mxm (mxi set-pipeline-program 5) pixel)
  nil)

(defun draw ()
  "BEGIN triangles, three vertices from 0, END"
  (mxm (mxi set-vertex-array-start) 0)
  (mxm (mxi begin) 4)
  (mxm (mxi draw-vertex-array) 3)
  (mxm (mxi end) 0)
  nil)

(defun setup ()
  (host-wmem-reserve 39)
  (maxwell-reset)
  (mx-3d-reset 0)
  (gmmu-map #x300000 #x2000000000 #x100000 0)
  (mxdraw-put-programs)
  ;; the bank: (1.0 0.5 0.25 1.0)
  (put-f32 (+ #x2000000000 #x50000) 1.0) (put-f32 (+ #x2000000000 #x50004) 0.5)
  (put-f32 (+ #x2000000000 #x50008) 0.25) (put-f32 (+ #x2000000000 #x5000C) 1.0)
  ;; the target, the surface clip, the colour writes
  (mxm (mxi set-ct-select) 1)
  (mxm #x200 0) (mxm #x201 #x100000) (mxm #x202 64) (mxm #x203 32)
  (mxm #x204 #xD5) (mxm #x205 0) (mxm #x206 1)
  (mxm (mxi set-surface-clip-horizontal) (ash 64 16)) (mxm (mxi set-surface-clip-vertical) (ash 32 16))
  (mxm (mxi set-ct-write 0) #x1111)
  ;; viewport 0 over the target, z from 0 to w
  (mxm (mxi set-viewport-scale-offset) 1)
  (mxm (mxi set-viewport-z-clip) (mxv :3d set-viewport-z-clip range zero-to-positive-w))
  (mxm (mxi set-viewport-scale-x 0) (f32-bits 32.0)) (mxm (mxi set-viewport-offset-x 0) (f32-bits 32.0))
  (mxm (mxi set-viewport-scale-y 0) (f32-bits 16.0)) (mxm (mxi set-viewport-offset-y 0) (f32-bits 16.0))
  (mxm (mxi set-viewport-scale-z 0) (f32-bits 0.5)) (mxm (mxi set-viewport-offset-z 0) (f32-bits 0.5))
  ;; the program region; stream 0 (stride 16) and attribute 0 (R32_G32_B32_A32 float, stream 0)
  (mxm (mxi set-program-region-a) 0) (mxm (mxi set-program-region-b) #x300000)
  (mxm (mxi set-vertex-stream-a-format 0) (logior 16 (ash 1 12)))
  (mxm (mxi set-vertex-stream-a-location-a 0) 0) (mxm (mxi set-vertex-stream-a-location-b 0) #x340000)
  (mxm (mxi set-vertex-stream-limit-a-a 0) 0) (mxm (mxi set-vertex-stream-limit-a-b 0) #x34002F)
  (mxm (mxi set-vertex-attribute-a 0) (logior (ash 1 21) (ash 7 27)))
  ;; constant buffer: 256 bytes at #x350000, bound to group 0 (vertex) slot 0
  (mxm (mxi set-constant-buffer-selector-a) #x100) (mxm (mxi set-constant-buffer-selector-b) 0)
  (mxm (mxi set-constant-buffer-selector-c) #x350000)
  (mxm (mxi bind-group-constant-buffer 0) 1)
  ;; step 9g: header 0 (pitch A8B8G8R8, 2 x 1, pitch 32: the words that are not 0, as tests/present/mxready.lisp's
  ;; header 1 with the format of its header 0), samplers 0 and 1 (1: clamp to edge, nearest: MAG and MIN_FILTER
  ;; 1, MIP_FILTER 1), the texels, the handles
  (wmem-write 32 (+ #x2000000000 #x80000) #x58D24908) (wmem-write 32 (+ #x2000000000 #x80004) #x382000)
  (wmem-write 32 (+ #x2000000000 #x80008) #x400000) (wmem-write 32 (+ #x2000000000 #x8000C) 1)
  (wmem-write 32 (+ #x2000000000 #x80010) #x3800001) (wmem-write 32 (+ #x2000000000 #x80014) #x80000000)
  (wmem-write 32 (+ #x2000000000 #x81000) #x92) (wmem-write 32 (+ #x2000000000 #x81004) #x62)
  (wmem-write 32 (+ #x2000000000 #x81020) #x92) (wmem-write 32 (+ #x2000000000 #x81024) #x51)
  (wmem-write 32 (+ #x2000000000 #x82000) #xFF302010) (wmem-write 32 (+ #x2000000000 #x82004) #xFF4080C0)
  (wmem-write 32 (+ #x2000000000 #x83000) #xFFFFFFFF) (wmem-write 32 (+ #x2000000000 #x83004) #x00100000)
  ;; SET_TEX_HEADER_POOL_A to _C (the last index 0), SET_TEX_SAMPLER_POOL_A to _C (1)
  (mxm #x55D 0) (mxm #x55E #x380000) (mxm #x55F 0)
  (mxm #x557 0) (mxm #x558 #x381000) (mxm #x559 1)
  ;; the handles' bank: 256 bytes at #x383000, the pixel group's (4) slot 2; SET_BINDLESS_TEXTURE slot 2
  (mxm (mxi set-constant-buffer-selector-a) #x100) (mxm (mxi set-constant-buffer-selector-b) 0)
  (mxm (mxi set-constant-buffer-selector-c) #x383000)
  (mxm (mxi bind-group-constant-buffer 4) (logior 1 (ash 2 4)))
  (mxm (mxi set-bindless-texture) 2)
  nil)

(define-entry main "main" ()
  (setup)
  (if (/= (present:present-open 64 32 2) 0)
      (progn (host-write-string "SKIP: no Vulkan device") (host-newline))
      (let ((p present:*present*))
        ;; cleared to blue
        (mxm (mxi set-color-clear-value 0) 0) (mxm (mxi set-color-clear-value 1) 0)
        (mxm (mxi set-color-clear-value 2) (f32-bits 1.0)) (mxm (mxi set-color-clear-value 3) (f32-bits 1.0))
        (mxm (mxi clear-surface) #x3C)
        (programs #xFFFFFFFF 0)
        (vertices -1.0 -1.0 3.0 -1.0 -1.0 3.0)
        ;; a draw a frame: a draw's data block takes a 16 MiB window of the upload space (binding 2's range)
        (draw) (present:present-flush p)
        (draw) (present:present-flush p)
        (programs #x800 #xC00)
        (vertices -1.0 -1.0 0.0 -1.0 -1.0 3.0)
        (draw) (present:present-flush p)
        (programs #xFFFFFFFF #x1000)
        (draw) (present:present-flush p)
        ;; step 9g: a textured draw, then one whose handle names no header
        (programs #xFFFFFFFF 0 #x1400)
        (vertices 0.5 -1.0 3.0 -1.0 0.5 3.0)
        (draw) (present:present-flush p)
        (programs #xFFFFFFFF 0 #x1800)
        (vertices 0.5 -4.0 3.0 0.0 0.5 0.0)
        (draw)
        (programs #xFFFFFFFF #x1C00)
        (draw)
        (count-line "maxwell draws" *mx-draws*)
        (count-line "drawn" *mx-vk-drawn*)
        (count-line "presenter draws" (present:pr-draws p))
        (count-line "unshaded" *mx-vk-unshaded*)
        (count-line "textures made" *mx-vk-tex-made*)
        (dotimes (k 9)
          (host-write-string "refused, reason ") (host-write-udec k) (count-line ":" (aref *mx-vk-why* k)))
        (count-line "presenter's last skip" present::*present-draw-why*)
        (count-line "skipped" (present:pr-skipped p))
        (present::progs-say)
        (present:present-frame-end p (present:present-target p #x100000 64 32 (mx-color-texfmt #xD5)))
        (show "corner (1,1), draw 3" (present:host-vkp-pixel 1 1))
        (show "middle (32,16), draw 1" (present:host-vkp-pixel 32 16))
        (show "far corner (62,30), draw 5" (present:host-vkp-pixel 62 30))
        (show "near corner (62,1), draw 6" (present:host-vkp-pixel 62 1))
        (present:present-close))))
