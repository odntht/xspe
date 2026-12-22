;; A target's memory used again: what wrote an address last is what a
;; texture there reads (src/present/vkgfx.lisp, "a target and the guest
;; memory under it"). A 16 x 16 A8R8G8B8 target T is drawn by the RSX and
;; its memory written by the CPU or by a copy of the RSX's, in turn, in one
;; command buffer that stops at each step (a run of the FIFO each); after
;; each, T's address is sampled over the display's surface and flipped. At the
;; end two targets whose rows lie further apart than their picture is wide are
;; copied, one after the other with no draw between: the copies must have each
;; row of the picture where the surface has it. Each
;; line says the case, the pixel at (4, 4) as R G B A, and if the texture
;; unit read the target or the memory. Lowered with the vulkan resolute
;; (tests/present/gpu.cmake) the pixels are the device's; in ctil --eval
;; (rttreusetrace.lisp) the reference device has none, and the last word
;; still says which was read.
;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ps3.present)

(defconstant +io+ #x10000000)           ; IO offset 0
(defconstant +control+ #x0FFFF000)
(defconstant +labels+ #x0FF00000)
(defconstant +target+ #xC0040000)       ; T, local #x40000
(defconstant +small+ #xC0050000)        ; a 64 x 64 target whose first bytes only are used again
(defconstant +source+ #xC0070000)       ; what the RSX copies
(defconstant +copies+ #xC0090000)       ; the copies of the wide targets, #x800 bytes each

;; (define-words name words-form): a typed u32 array computed at compile time
(defmacro define-words (name form)
  (let ((words (eval form)))
    `(progn
       (declaim (type (simple-array (unsigned-byte 32) (,(length words))) ,name))
       (defparameter ,name (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                       :initial-contents ',words)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun reuse-vp-words ()
    "o[0] = v[0], o[1] = v[3]"
    (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 0 :isrc 0
                                               :src0 (isa.rsx::vp-src-bits :input 0))
                         (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3
                                               :src0 (isa.rsx::vp-src-bits :input 0) :end t))
          append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

  (defun reuse-fp-words ()
    "local #x20000: R0 = TEX0(WPOS / 16) in 3 slots; local #x20040: R0 = COL0"
    (append (isa.rsx::fp-memory-words
             (list (isa.rsx::fp-assemble 'isa.rsx::mul :dst 1 :attr 0 :src0 (isa.rsx::fp-src-bits :input 0)
                                         :src1 (isa.rsx::fp-src-bits :const 0))
                   (isa.rsx::fp-constant 0.0625 0.0625 0.0 0.0)
                   (isa.rsx::fp-assemble 'isa.rsx::tex :dst 0 :tex 0 :src0 (isa.rsx::fp-src-bits :temp 1) :end t)))
            (make-list 4 :initial-element 0)
            (isa.rsx::fp-memory-words
             (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0) :end t)))))

  (defun surface (offset side &optional (pitch (* 4 side)) (width side))
    "the colour surface: A8R8G8B8 at local OFFSET, WIDTH (SIDE) x SIDE, rows PITCH bytes apart (packed), no depth"
    `((NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash width 16) ,(ash side 16) #x108 ,pitch ,offset)
      (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash side 16) ,(ash side 16))
      (NV4097_SET_VIEWPORT_OFFSET ,(/ side 2.0) ,(/ side 2.0) 0.5 0.0 ,(/ side 2.0) ,(/ side 2.0) 0.5 0.0)
      (NV4097_SET_SCISSOR_HORIZONTAL ,(ash side 16) ,(ash side 16))
      (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash side 16) ,(ash side 16))))

  (defun cleared (offset side colour)
    "that surface cleared to COLOUR"
    `(,@(surface offset side) (NV4097_SET_COLOR_CLEAR_VALUE ,colour) (NV4097_CLEAR_SURFACE #xF0)))

  (defun two-colours (offset top bottom)
    "a 16 x 16 target at local OFFSET, its rows 128 bytes apart: rows 0 to 7 TOP, 8 to 15 BOTTOM"
    `(,@(surface offset 16 128) (NV4097_SET_COLOR_CLEAR_VALUE ,top) (NV4097_CLEAR_SURFACE #xF0)
      (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash 16 16) ,(logior (ash 8 16) 8))
      (NV4097_SET_COLOR_CLEAR_VALUE ,bottom) (NV4097_CLEAR_SURFACE #xF0)))

  (defun copied (from to &optional (rows 16))
    "16 x ROWS A8R8G8B8 texels at local FROM, rows 128 bytes apart, to local TO in the same way (NV3089)"
    `((NV3062_SET_CONTEXT_DMA_IMAGE_DESTIN #xFEED0000)
      (NV3062_SET_COLOR_FORMAT 10 ,(logior (ash 128 16) 128) 0 ,to)
      (NV3089_SET_CONTEXT_DMA_IMAGE #xFEED0000) (NV3089_SET_CONTEXT_SURFACE #x313371C3)
      (NV3089_SET_COLOR_CONVERSION 1 3 3 0 ,(logior (ash rows 16) 16) 0 ,(logior (ash rows 16) 16) #x100000 #x100000)
      (NV3089_IMAGE_IN_SIZE ,(logior (ash rows 16) 16) 128 ,from 0)))

  (defun quad (program)
    `((NV4097_SET_SHADER_PROGRAM ,program)
      (NV4097_SET_BEGIN_END 8) (NV4097_DRAW_ARRAYS ,(ash 3 24)) (NV4097_SET_BEGIN_END 0)))

  (defun sampled (offset code side bytes)
    "texture 0: format CODE, linear, at local OFFSET, SIDE x SIDE of BYTES a texel, over the display's surface,
     and a flip"
    `(,@(cleared 0 16 #xFF000000)
      (NV4097_SET_TEXTURE_OFFSET ,offset ,(logior 1 8 (ash 2 4) (ash (logior code #x20) 8) (ash 1 16))
                                 #x00030303 #x80000000 #xAAE4 ,(logior (ash 1 16) (ash 1 24))
                                 ,(logior (ash side 16) side))
      (NV4097_SET_TEXTURE_CONTROL3 ,(* side bytes))
      ,@(quad #x20001)
      (GCM_FLIP_COMMAND 0)))

  (defparameter *reuse-source*
    `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
      (NV4097_SET_SURFACE_COLOR_TARGET 1)
      (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
      (NV4097_SET_TRANSFORM_PROGRAM ,@(reuse-vp-words))
      (NV4097_SET_TRANSFORM_PROGRAM_START 0)
      (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 3)
      (NV4097_SET_SHADER_CONTROL #x40)
      (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80100100)
      (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444)
      ;; 1: T cleared, then sampled
      ,@(cleared #x40000 16 #xFF112233) ,@(sampled #x40000 #x85 16 4)
      step-1
      ;; 2: the CPU wrote bytes there: as B8
      ,@(sampled #x40000 #x81 16 1)
      step-2
      ;; 3: the RSX clears T again, after the CPU
      ,@(cleared #x40000 16 #xFF445566) ,@(sampled #x40000 #x85 16 4)
      step-3
      ;; 4: the CPU wrote a picture of T's own format and size
      ,@(sampled #x40000 #x85 16 4)
      step-4
      ;; 5: the RSX draws T again, after the CPU (no clear)
      ,@(surface #x40000 16) ,@(quad #x20041) ,@(sampled #x40000 #x85 16 4)
      step-5
      ;; 6: nothing wrote T since: still the target
      ,@(sampled #x40000 #x85 16 4)
      step-6
      ;; 7: the RSX copies 1 KiB there (NV0039)
      (NV0039_SET_CONTEXT_DMA_BUFFER_IN #xFEED0000 #xFEED0000)
      (NV0039_OFFSET_IN #x70000 #x40000 64 64 64 16 #x101 0)
      ,@(sampled #x40000 #x85 16 4)
      step-7
      ;; 8: a 64 x 64 target, of which the CPU writes the first 64 bytes: as a 4 x 4 picture of its format
      ,@(cleared #x50000 64 #xFF778899)
      step-8
      ,@(sampled #x50000 #x85 4 4)
      step-9
      ;; 9: a depth surface bound at the CPU's picture by a draw with the depth test off, which does not write it
      ,@(cleared 0 16 #xFF000000) (NV4097_SET_SURFACE_FORMAT #x148 64 0 #x60000) (NV4097_SET_SURFACE_PITCH_Z 64)
      ,@(quad #x20041) ,@(sampled #x60000 #x85 16 4)
      step-10
      ;; 10: the CPU wrote the display buffer after the RSX: the flip shows the CPU's picture
      (GCM_FLIP_COMMAND 0)
      step-11
      ;; 11: two targets drawn, then both copied; the first drawn again and copied again
      ,@(two-colours #x80000 #xFF102030 #xFF405060) ,@(two-colours #x81000 #xFF708090 #xFFA0B0C0)
      ,@(copied #x80000 #x90000) ,@(copied #x81000 #x90800)
      ,@(two-colours #x80000 #xFF0D0E0F #xFF1D1E1F) ,@(copied #x80000 #x91000)
      ;; a copy that begins in a target's last rows, past the bytes its picture would take if its rows were packed
      ,@(two-colours #x82000 #xFF2A2B2C #xFF3A3B3C) ,@(copied #x82500 #x91800 6)
      ;; the same memory as a 32 x 16 target, then as a 16 x 16 one: the later is copied
      ,@(surface #x83000 16 128 32) (NV4097_SET_COLOR_CLEAR_VALUE #xFF4A4B4C) (NV4097_CLEAR_SURFACE #xF0)
      ,@(two-colours #x83000 #xFF5A5B5C #xFF6A6B6C) ,@(copied #x83000 #x92000)
      ;; a draw with its depth surface on the colour surface's memory, tested and written: the colour is copied
      ,@(surface #x84000 16 128) (NV4097_SET_SURFACE_FORMAT #x148 128 #x84000 #x84000) (NV4097_SET_SURFACE_PITCH_Z 128)
      (NV4097_SET_DEPTH_FUNC #x207) (NV4097_SET_DEPTH_MASK 1) (NV4097_SET_DEPTH_TEST_ENABLE 1)
      ,@(quad #x20041) (NV4097_SET_DEPTH_TEST_ENABLE 0) ,@(copied #x84000 #x92800)
      ;; two targets side by side in one row length: the second alone is copied
      ,@(two-colours #x85000 #xFF7A7B7C #xFF8A8B8C) ,@(two-colours #x85040 #xFF9A9B9C #xFFAAABAC)
      ,@(copied #x85040 #x93000)
      step-12
      (:jump step-12))))

(define-words *stream* (rsx-assemble #x1000 *reuse-source*))
(define-words *fragment-programs* (reuse-fp-words))
(define-words *positions* (mapcar #'f32-bits '(-1.0 -1.0 0.5 1.0  1.0 -1.0 0.5 1.0  1.0 1.0 0.5 1.0  -1.0 1.0 0.5 1.0)))
(define-words *steps* (let ((labels (rsx-assemble-labels #x1000 *reuse-source*)))
                        (loop for k from 1 to 12
                              collect (cdr (assoc (format nil "STEP-~D" k) labels :key #'symbol-name :test #'string=)))))

(declaim (type rsx *rsx*))
(defvar *rsx* (make-rsx))

(defmacro put-words (ea words)
  "the u32 array WORDS at guest EA"
  `(dotimes (i (length ,words)) (mem-write 32 (+ ,ea (* 4 i)) (aref ,words i))))

(defun fill-words (ea n x)
  "the CPU's (or a copy's source's) N words of X at EA"
  (declare (type (unsigned-byte 32) ea n x))
  (dotimes (i n) (mem-write 32 (+ ea (* 4 i)) x)))

(defun reuse-run (k)
  "run to the end of step K (1 the first)"
  (declare (type (unsigned-byte 32) k))
  (let ((r *rsx*))
    (mem-write 32 +control+ (aref *steps* (- k 1)))
    (rsx-run r 1000)
    (unless (= (rsx-status r) +rsx-idle+)
      (host-write-string "status ") (host-write-udec (rsx-status r)) (host-newline)))
  nil)

(defun reuse-step (k label)
  "run step K, then the flipped picture's pixel and what the texture unit read"
  (declare (type (unsigned-byte 32) k))
  (let ((before (pc-tex-rtt (present-replay-pc))))
    (declare (type (unsigned-byte 32) before))
    (reuse-run k)
    (host-write-string label)
    (host-write-string ": (4,4) ")
    (host-write-hex (host-vkp-pixel 4 4) 8)
    (host-write-string (if (= before (pc-tex-rtt (present-replay-pc))) ", memory" ", the target"))
    (host-newline))
  nil)

(defun reuse-copy (k)
  "of the copy K of a wide target: a word of row 1, of row 9 and of the gap after row 1's picture"
  (declare (type (unsigned-byte 32) k))
  (let ((ea (+ +copies+ (* #x800 k))))
    (declare (type (unsigned-byte 32) ea))
    (host-write-string "a wide target's copy: row 1 ") (host-write-hex (mem-read 32 (+ ea 128 16)) 8)
    (host-write-string ", row 9 ") (host-write-hex (mem-read 32 (+ ea (* 9 128) 16)) 8)
    (host-write-string ", beside row 1 ") (host-write-hex (mem-read 32 (+ ea 128 64)) 8)
    (host-newline))
  nil)

(define-entry main "main" ()
  (let ((r *rsx*))
    (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000 (rsx-control r) +control+ (rsx-label-base r) +labels+
          (aref (rsx-display-width r) 0) 16 (aref (rsx-display-height r) 0) 16
          (aref (rsx-display-pitch r) 0) 64 (rsx-display-count r) 1)
    (put-words (+ +io+ #x100000) *positions*)
    (fill-words (+ +io+ #x100100) 4 #xAABBCCFF)                ; the drawn colour, R G B A
    (put-words #xC0020000 *fragment-programs*)
    (put-words (+ +io+ #x1000) *stream*)
    (mem-write 32 (+ +control+ 4) #x1000)
    (when (/= (present-open 16 16 2) 0)
      (host-write-string "SKIP: no Vulkan device") (host-newline)
      (return-from main nil))
    (reuse-step 1 "cleared, sampled")
    (fill-words +target+ 64 #x5A5A5A5A)
    (reuse-step 2 "the CPU's bytes, as B8")
    (reuse-step 3 "cleared again")
    (fill-words +target+ 256 #xFFC08040)
    (reuse-step 4 "the CPU's picture, same format and size")
    (reuse-step 5 "drawn again")
    (reuse-step 6 "sampled again")
    (fill-words +source+ 256 #xFF20E0A0)
    (reuse-step 7 "the RSX's copy")
    (reuse-run 8)
    (fill-words +small+ 16 #x3C3C3C3C)
    (reuse-step 9 "the CPU's 4 x 4 picture in a 64 x 64 target")
    (fill-words #xC0060000 256 #xFF99AA77)
    (reuse-step 10 "the CPU's picture under an unused depth surface")
    (fill-words #xC0000000 256 #xFF0A0B0C)
    (reuse-step 11 "the CPU's display buffer, flipped")
    (reuse-run 12)
    (reuse-copy 0)
    (reuse-copy 1)
    (reuse-copy 2)                                             ; the first one's second picture
    (reuse-copy 3)                                             ; from row 10 on: its row 1 is the target's 11
    (reuse-copy 4)                                             ; the 16 x 16 target, not the 32 x 16 one before it
    (reuse-copy 5)                                             ; the drawn colour, AABBCC
    (reuse-copy 6)                                             ; the right one of two side by side
    (host-write-string "overwritten targets ") (host-write-udec (present-replay-overwritten))
    (host-write-string ", skipped ") (host-write-udec (pr-skipped *present*))
    (host-newline)
    (host-vkp-dump "present.ppm")
    (present-close)))
