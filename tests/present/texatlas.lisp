;; Textures the CPU goes on writing after their first use: a font's atlas
;; gets its glyphs as the text comes, a few texels at a time. Each must be
;; seen at the texture's next use in a new frame, wherever it lies. One
;; written between two uses in the same frame is seen in the next frame, also
;; when the guest says that it wrote (NV4097_INVALIDATE_L2). Two linear
;; A8R8G8B8 textures, 512 x 512 (1 MiB) and 256 x 80 (80 KiB), are drawn
;; over a 16 x 16 display buffer, one texel a pixel. Every glyph here lies
;; past the first 256 bytes of its 4 KiB, where a look at samples of a
;; texture above 64 KiB does not find it. Each line: the glyph's pixel and
;; the uploads the step took. Lowered with the vulkan resolute
;; (tests/present/gpu.cmake) the pixel is the device's; in ctil --eval
;; (cpufliptrace.lisp) the reference device has none, and the uploads say it.
;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ps3.present)

(defconstant +io+ #x10000000)           ; IO offset 0
(defconstant +control+ #x0FFFF000)
(defconstant +local+ #xC0000000)
(defconstant +small+ #xC0100000)        ; 512 x 512, rows 2048 bytes apart
(defconstant +narrow+ #xC0400000)       ; 256 x 80, rows 1024 bytes apart

;; (define-words name words-form): a typed u32 array computed at compile time
(defmacro define-words (name form)
  (let ((words (eval form)))
    `(progn
       (declaim (type (simple-array (unsigned-byte 32) (,(length words))) ,name))
       (defparameter ,name (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                       :initial-contents ',words)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun atlas-vp-words ()
    "o[0] = v[0]"
    (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 0 :isrc 0
                                               :src0 (isa.rsx::vp-src-bits :input 0) :end t))
          append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

  (defun atlas-fp-words ()
    "R0 = TEX0(WPOS / 16)"
    (isa.rsx::fp-memory-words
     (list (isa.rsx::fp-assemble 'isa.rsx::mul :dst 1 :attr 0 :src0 (isa.rsx::fp-src-bits :input 0)
                                 :src1 (isa.rsx::fp-src-bits :const 0))
           (isa.rsx::fp-constant 0.0625 0.0625 0.0 0.0)
           (isa.rsx::fp-assemble 'isa.rsx::tex :dst 0 :tex 0 :src0 (isa.rsx::fp-src-bits :temp 1) :end t))))

  (defun texture (offset width height)
    "texture 0: A8R8G8B8, linear, nearest, at local OFFSET, packed rows"
    `((NV4097_SET_TEXTURE_OFFSET ,offset ,(logior 1 8 (ash 2 4) (ash #xA5 8) (ash 1 16)) #x00030303 #x80000000 #xAAE4
                                 ,(logior (ash 1 16) (ash 1 24)) ,(logior (ash width 16) height))
      (NV4097_SET_TEXTURE_CONTROL3 ,(* 4 width))))

  (defparameter *quad*
    `((NV4097_SET_BEGIN_END 8) (NV4097_DRAW_ARRAYS ,(ash 3 24)) (NV4097_SET_BEGIN_END 0)))

  (defparameter *atlas-source*
    `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
      (NV4097_SET_SURFACE_COLOR_TARGET 1)
      (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash 16 16) ,(ash 16 16) #x108 64 0)
      (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash 16 16) ,(ash 16 16))
      (NV4097_SET_VIEWPORT_OFFSET 8.0 8.0 0.5 0.0 8.0 8.0 0.5 0.0)
      (NV4097_SET_SCISSOR_HORIZONTAL ,(ash 16 16) ,(ash 16 16))
      (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
      (NV4097_SET_TRANSFORM_PROGRAM ,@(atlas-vp-words))
      (NV4097_SET_TRANSFORM_PROGRAM_START 0)
      (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 1)
      (NV4097_SET_SHADER_CONTROL #x40)
      (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000)
      (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042)
      (NV4097_SET_SHADER_PROGRAM #x20001)
      ,@(texture #x100000 512 512) ,@*quad* (GCM_FLIP_COMMAND 0) step-1
      ,@*quad* (GCM_FLIP_COMMAND 0) step-2
      ,@*quad* (GCM_FLIP_COMMAND 0) step-3
      ,@*quad* step-4
      (NV4097_INVALIDATE_L2 0) ,@*quad* (GCM_FLIP_COMMAND 0) step-5
      ,@*quad* (GCM_FLIP_COMMAND 0) step-6
      ,@(texture #x400000 256 80) ,@*quad* (GCM_FLIP_COMMAND 0) step-7
      ,@*quad* (GCM_FLIP_COMMAND 0) step-8
      ,@*quad* (GCM_FLIP_COMMAND 0) step-9
      (:jump step-9))))

(define-words *stream* (rsx-assemble #x1000 *atlas-source*))
(define-words *fragment-program* (atlas-fp-words))
(define-words *positions* (mapcar #'f32-bits '(-1.0 -1.0 0.5 1.0  1.0 -1.0 0.5 1.0  1.0 1.0 0.5 1.0  -1.0 1.0 0.5 1.0)))
(define-words *steps* (let ((labels (rsx-assemble-labels #x1000 *atlas-source*)))
                        (loop for k from 1 to 9
                              collect (cdr (assoc (format nil "STEP-~D" k) labels :key #'symbol-name :test #'string=)))))

(declaim (type rsx *rsx*))
(defvar *rsx* (make-rsx))

(defmacro put-words (ea words)
  "the u32 array WORDS at guest EA"
  `(dotimes (i (length ,words)) (mem-write 32 (+ ,ea (* 4 i)) (aref ,words i))))

(defun atlas-step (k y label)
  "run step K (1 the first): the pixel at 15, Y of the picture it flips, and the uploads"
  (declare (type (unsigned-byte 32) k y))
  (let* ((r *rsx*) (pc (present-replay-pc)) (uploads (pc-tex-uploads pc)) (flips (rsx-flips r)))
    (declare (type (unsigned-byte 32) uploads flips))
    (mem-write 32 +control+ (aref *steps* (- k 1)))
    (rsx-run r 1000)
    (host-write-string label)
    (unless (= (rsx-status r) +rsx-idle+)
      (host-write-string ": status ") (host-write-udec (rsx-status r)))
    (unless (= (rsx-flips r) flips)
      (host-write-string ": ") (host-write-hex (host-vkp-pixel 15 y) 8))
    (host-write-string ", uploads ") (host-write-udec (- (pc-tex-uploads pc) uploads))
    (host-newline))
  nil)

(define-entry main "main" ()
  (let ((r *rsx*))
    (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000 (rsx-control r) +control+ (rsx-label-base r) #x0FF00000
          (aref (rsx-display-width r) 0) 16 (aref (rsx-display-height r) 0) 16
          (aref (rsx-display-pitch r) 0) 64 (rsx-display-count r) 1)
    (put-words (+ +io+ #x100000) *positions*)
    (put-words (+ +local+ #x20000) *fragment-program*)
    (put-words (+ +io+ #x1000) *stream*)
    ;; the texels the 16 x 16 pixels read, and no others: the rest is 0
    (dotimes (i 256)
      (let ((x (mod i 16)) (y (floor i 16)))
        (mem-write 32 (+ +small+ (* 2048 (+ 16 (* 32 y))) (* 4 (+ 16 (* 32 x)))) #xFF102030)
        (mem-write 32 (+ +narrow+ (* 1024 (+ 2 (* 5 y))) (* 4 (+ 8 (* 16 x)))) #xFF102030)))
    (mem-write 32 (+ +control+ 4) #x1000)
    (when (/= (present-open 16 16 2) 0)
      (host-write-string "SKIP: no Vulkan device") (host-newline)
      (return-from main nil))
    (atlas-step 1 4 "1 MiB, its first use")
    (atlas-step 2 4 "nothing written")
    (mem-write 32 (+ +small+ (* 2048 144) (* 4 496)) #xFFAABBCC)          ; pixel 15, 4: 1984 bytes into its 4 KiB
    (atlas-step 3 4 "a glyph, the next frame")
    (atlas-step 4 4 "a draw, the frame goes on")
    (mem-write 32 (+ +small+ (* 2048 272) (* 4 496)) #xFF445566)          ; pixel 15, 8
    (atlas-step 5 8 "a glyph and an invalidate in that frame, not seen yet")
    (atlas-step 6 8 "the frame after it")
    (atlas-step 7 4 "80 KiB, its first use")
    (atlas-step 8 4 "nothing written")
    (mem-write 32 (+ +narrow+ (* 1024 22) (* 4 248)) #xFF778899)          ; pixel 15, 4: 3040 bytes into its 4 KiB
    (atlas-step 9 4 "a glyph, the next frame")
    (host-write-string "skipped ") (host-write-udec (pr-skipped *present*)) (host-newline)
    (host-vkp-dump "present.ppm")
    (present-close)))
