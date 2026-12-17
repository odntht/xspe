;;;; pica.lisp - the PICA200 presenter adapter on Vulkan: the 3DS GPU's triangles through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The command processor (src/isa/pica) shades the vertices on the CPU and
;;;; hands over batches of triangles in clip coordinates (PICA-TRIANGLES),
;;;; with the registers derived into the abstract graphics state
;;;; (PICA-DERIVE). What only the PICA needs on Vulkan is here. Package
;;;; PICAVK. The binding contract with the shaders is in
;;;; src/present/envshade.lisp's header.
;;;;
;;;;   vertices   the batch's words as they are (24 floats a vertex), one
;;;;              binding of stride 96: location 0 the position (words 0-3),
;;;;              1 the colour (8-11), 2 texture coordinates 0 and 1
;;;;              (12-15), 3 texture coordinate 2 (22-23), 4 the normal's
;;;;              quaternion (4-7), 5 the view vector (18-20), 6 texture
;;;;              coordinate 0's w (16)
;;;;   transform  the vertex shader negates y and z: the PICA's clip z runs
;;;;              from 0 to -w, and the colour buffer's memory starts with
;;;;              its top row [AZAHAR] (rasterizer: y = height - y)
;;;;              *(unverified)*; the Vulkan viewport is the PICA's (corner
;;;;              and twice the half sizes) with y counted from the top, its
;;;;              depth range DEPTH_NEAR to DEPTH_NEAR - DEPTH_RANGE; the
;;;;              front face is the PICA's (the picture is not mirrored)
;;;;   fragments  the texture-environment stages, the depth fog and the
;;;;              alpha test (envshade.lisp), one module per state
;;;;              (PRESENT-ENV-KEY), cached
;;;;   textures   units 0-2 decoded on the CPU (PICA-TEXEL: every format
;;;;              with ETC1 and the 4-bit ones) into RGBA8 images, image row
;;;;              r = memory row r; every level the unit's LOD register
;;;;              asks for down to 8 x 8, one after another in memory;
;;;;              cached by address, format, size and levels, checked by a
;;;;              hash of their bytes once a frame; a unit at a colour
;;;;              target's address samples the target's image
;;;;   targets    the colour buffer as an RGBA8 image whatever its format
;;;;              (the format is applied when the image is written back),
;;;;              the depth buffer in its own format (the host's nearest),
;;;;              one per address
;;;;   coherence  before the CPU reads or writes GPU memory
;;;;              (PRESENT-PICA-SYNC, from the machine's transfers, fills and
;;;;              vblank), a target drawn since its last write-back is
;;;;              written back to memory in its format and 8x8 tiles (a
;;;;              depth target: its depth bytes; a D24S8 pixel's stencil
;;;;              byte stays), and every target in the range is marked stale
;;;;              (a new target is stale too): before the next draw to it, a
;;;;              stale target is loaded from memory (a depth target: its
;;;;              depth, and its stencil cleared to the first pixel's)
;;;;
;;;; Not drawn yet (counted and said once): shadow cube textures (drawn
;;;; as 2D), the shadow rendering mode, the stages' 8-bit arithmetic bit
;;;; for bit, the stencil written back or loaded pixel by pixel.
;;;;
;;;; The machine calls PRESENT-PICA-DRAW from ISA.PICA:PICA-TRIANGLES and
;;;; PRESENT-PICA-SYNC from its CTR-GPU-SYNC (src/sys/ctr/gpuvk.lisp).

(defpackage :picavk
  (:use :cl :core :isa.vk :present)
  (:export #:present-pica-draw #:present-pica-sync #:pica-vk-say-status
           #:*pv-draws* #:*pv-skips* #:*pv-writebacks* #:*pv-loads* #:*pv-depth-writebacks* #:*pv-depth-loads*))

(in-package :picavk)

(declaim (type u32 *pv-draws* *pv-skips* *pv-why* *pv-writebacks* *pv-loads* *pv-pending* *pv-vs*
               *pv-depth-writebacks* *pv-depth-loads* *pv-tex-decoded*)
         (type (simple-array u32 (9)) *pv-why-count*)
         (type pair-cache *pv-cache*))

(defparameter *pv-draws* 0)
(defparameter *pv-skips* 0)
(defparameter *pv-why* 0)                ; the last skip's reason: 1 modules, 2 data, 3 vertices, 4 pass,
                                         ; 5 pipeline, 6 viewport, 7 textures, 8 descriptors
(defparameter *pv-why-count* (make-array 9 :element-type 'u32 :initial-element 0))
(defparameter *pv-writebacks* 0)         ; colour targets written back to memory
(defparameter *pv-loads* 0)              ; colour targets loaded from memory
(defparameter *pv-depth-writebacks* 0)   ; depth targets written back
(defparameter *pv-depth-loads* 0)        ; depth targets loaded from memory
(defparameter *pv-pending* 0)            ; 1: draws recorded since the last flush
(defparameter *pv-vs* 0)                 ; the vertex shader's module: its slot + 1
;; the modules (by PRESENT-ENV-KEY), samplers, views and decoded textures (src/present/paircache.lisp)
(defparameter *pv-cache* (make-pair-cache))
(defparameter *pv-tex-decoded* 0)        ; textures decoded (new or changed)

(defconstant +pv-rgba8+ 37)              ; VK_FORMAT_R8G8B8A8_UNORM
(defconstant +pv-target-code+ #x17100)   ; pica-c-rgba8: every colour target's image

(defun pv-skip (p why)
  (declare (type present p) (type u32 why))
  (setq *pv-skips* (+ *pv-skips* 1) *pv-why* why)
  (when (< why 9) (setf (aref *pv-why-count* why) (+ (aref *pv-why-count* why) 1)))
  (present-skip p 0)
  nil)

(defun present-gpu-open (p)
  (declare (type present p) (ignorable p))
  (pair-cache-open *pv-cache*)
  (rtcache-reset)
  (setq *pv-vs* 0 *pv-pending* 0)
  nil)

(defun present-gpu-close (p)
  (declare (type present p))
  (pair-cache-close *pv-cache* p)
  (rtcache-reset)
  (setq *pv-vs* 0)
  nil)

;;; ---- targets and coherence ----------------------------------------------------------------------

(defun pv-write-back (p slot)
  "write back cached target SLOT (colour or depth) into memory in its PICA format and 8x8 tiles"
  (declare (type present p) (type u32 slot))
  (let* ((rc *rtcache*)
         (image (aref (rtc-image rc) slot)) (w (aref (rtc-width rc) slot)) (h (aref (rtc-height rc) slot))
         (address (wrap 32 (aref (rtc-address rc) slot))) (n (aref (rtc-guest-fmt rc) slot))
         (depth-p (aref (rtc-depth-p rc) slot)) (vkf (aref (rtc-host-fmt rc) slot))
         (tb (if (= depth-p 1) (pair-depth-texel vkf) 4))
         (bpp (isa.pica:pica-surface-bpp n depth-p))
         (wb-bytes (if (= depth-p 1) (min bpp 3) bpp))
         (bits (if (= depth-p 1) (isa.pica:pica-depth-bits n) 0)))
    (declare (type u32 image w h address n vkf tb bpp wb-bytes bits) (type u8 depth-p))
    (when (or (= bpp 0) (> (* tb w h) (* 16 1024 1024))) (return-from pv-write-back nil))
    (unless (= (present-read-rect p image 0 0 w h 0 tb 0) 0) (return-from pv-write-back nil))
    (setq *pv-pending* 0)
    (if (= depth-p 1)
        (setq *pv-depth-writebacks* (wrap 32 (+ *pv-depth-writebacks* 1)))
        (setq *pv-writebacks* (wrap 32 (+ *pv-writebacks* 1))))
    (dotimes (y h)
      (dotimes (x w)
        (let ((raw (host-vkp-get (* tb (+ x (* y w))) tb)))
          (declare (type u32 raw))
          (isa.pica:pica-write-bytes (wrap 32 (+ address (isa.pica:pica-tile8-offset x y w bpp))) wb-bytes
                                     (if (= depth-p 1)
                                         (pair-depth-to-bits vkf raw bits)
                                         (isa.pica:pica-pixel-encode n raw)))))))
  nil)

(defun present-pica-sync (pa bytes)
  "before the CPU reads or writes BYTES at physical PA (0 and 0: all of memory): the targets there drawn
   since their last write-back written back, every target there marked stale, the frame's draws submitted"
  (declare (type u32 pa bytes))
  (let ((p *present*) (rc *rtcache*))
    (when (= (pr-open p) 0) (return-from present-pica-sync nil))
    (do-rtcache-overlapping (slot pa bytes)
      (let ((start (wrap 32 (aref (rtc-address rc) slot))))
        (declare (type u32 start))
        (when (/= (aref (rtc-dirty rc) slot) 0)
          (pv-write-back p slot)
          (rtcache-finish-writeback slot start))
        (unless (= bytes 0)
          (rtcache-clear-slot rc slot))))
    (unless (= bytes 0)
      (let ((pa64 pa) (b64 bytes))
        (declare (type u64 pa64 b64))
        (pair-texture-recheck *pv-cache* pa (min #xFFFFFFFF (+ pa64 b64)))))
    (when (= *pv-pending* 1)
      (present-flush p)
      (setq *pv-pending* 0)))
  nil)

(defun pv-load-surface (p image address w h n depth-p)
  "a stale colour (DEPTH-P 0) or depth (DEPTH-P 1) target IMAGE loaded from memory at ADDRESS -> 1, or 0"
  (declare (type present p) (type u32 image address w h n) (type u8 depth-p))
  (let* ((bpp (isa.pica:pica-surface-bpp n depth-p))
         (vkf (if (= depth-p 1) (present-surface-vk-format (isa.pica:pica-depth-format n)) 0))
         (tb (if (= depth-p 1) (pair-depth-texel vkf) 4))
         (bits (if (= depth-p 1) (isa.pica:pica-depth-bits n) 0)))
    (declare (type u32 bpp vkf tb bits))
    (when (= bpp 0) (return-from pv-load-surface 0))
    (let ((ok (present-with-image-upload (p at image 0 0 w h (* tb w h))
                (dotimes (y h)
                  (dotimes (x w)
                    (let* ((raw (isa.pica:pica-read-bytes
                                 (wrap 32 (+ address (isa.pica:pica-tile8-offset x y w bpp))) bpp))
                           (v (if (= depth-p 1)
                                  (pair-depth-from-bits vkf (ldb (byte bits 0) raw) bits)
                                  (isa.pica:pica-pixel-decode n raw)))
                           (o (+ at (* tb (+ x (* y w))))))
                      (declare (type u32 raw v o))
                      (if (= tb 2) (host-vkp-put16 o v) (host-vkp-put32 o v))))))))
      (declare (type u32 ok))
      (when (= ok 1)
        (if (= depth-p 1)
            (setq *pv-depth-loads* (wrap 32 (+ *pv-depth-loads* 1)))
            (setq *pv-loads* (wrap 32 (+ *pv-loads* 1)))))
      ok)))

;;; ---- modules ------------------------------------------------------------------------------------

(define-pair-module pv-module *pv-cache* present-env-module g (logior (present-env-key g) 2) "picavk")

;;; ---- textures -----------------------------------------------------------------------------------

(defun pv-face (g address f)
  "the address of layer F of a texture at ADDRESS: ADDRESS for 0, else G's cube face F's"
  (declare (type gfx g) (type u32 address f))
  (if (= f 0) address (wrap 32 (gfx-ref g cube-face f address))))

(defun pv-texture-hashes (g address bytes layers)
  "the hash of LAYERS faces (PV-FACE) of BYTES each"
  (declare (type gfx g) (type u32 address bytes layers))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (dotimes (f layers h)
      (let ((face (pv-face g address f)))
        (declare (type u32 face))
        (dotimes (i (floor bytes 4))
          (setq h (present-mix h (isa.pica:pica-read32 (wrap 32 (+ face (* 4 i)))))))))))

(defun pv-decode-at (p image address n w h level layer flip)
  (declare (type present p) (type u32 image address n w h level layer flip))
  (let ((ok (present-with-image-upload (p at image level layer w h (* 4 w h))
              (dotimes (y h)
                (let ((dy (if (= flip 1) (- h 1 y) y)))
                  (declare (type u32 dy))
                  (dotimes (x w)
                    (host-vkp-put32 (+ at (* 4 (+ x (* dy w)))) (isa.pica:pica-texel address w n x y))))))))
    (declare (type u32 ok))
    (when (= ok 1) (setq *pv-tex-decoded* (wrap 32 (+ *pv-tex-decoded* 1))))
    ok))

(defun pv-decode-levels (p g image address n w h levels layers)
  "LEVELS levels of the texture at ADDRESS (with LAYERS 6, a cube: G's other faces) into IMAGE, then sampled -> 1,
   or 0 when one had no room. A 2D texture's row k is memory's row k, sampled at (s, 1 - t): [SCARLETNX]
   (raster.c texture_color) reads row h - 1 - t h. A cube face's rows are reversed: Vulkan's face coordinates
   are ScarletNX's (raster.c cube), and Vulkan reads row t h of the face"
  (declare (type present p) (type gfx g) (type u32 image address n w h levels layers))
  (let ((ok 1) (flip (if (= layers 6) 1 0)))
    (declare (type u32 ok flip))
    (dotimes (f layers)
      (let ((base (pv-face g address f)))
        (declare (type u32 base))
        (dotimes (k levels)
          (let ((addr (wrap 32 (+ base (isa.pica:pica-level-offset n w h k)))))
            (declare (type u32 addr))
            (when (= (pv-decode-at p image addr n (ash w (- k)) (ash h (- k)) k f flip) 0) (setq ok 0))))))
    (host-vkp-image-use image 1)
    ok))

(defun pv-texture-image (p g u)
  "unit U's image, decoded when new or changed -> (values image levels cube), or (values 0 0 0)"
  (declare (type present p) (type gfx g) (type u8 u))
  (let* ((c *pv-cache*) (address (wrap 32 (gfx-ref g texture u address)))
         (n (- (gfx-ref g texture u format) #x17000))
         (w (gfx-ref g texture u width)) (h (gfx-ref g texture u height))
         (levels (isa.pica:pica-texture-levels w h (gfx-ref g texture u levels)))
         (cube (if (and (= u 0) (= (gfx-ref g texture u kind) (gfx-code texture-kind cube))) 1 0))
         (key (logior n (ash w 8) (ash h 20) (ash levels 32) (ash cube 40)))
         (frame (+ (pr-frames p) 1)) (slot #xFFFFFFFF)
         (bytes (isa.pica:pica-level-offset n w h levels))
         (layers (if (= cube 1) 6 1))
         (out 0))
    (declare (type u32 address n w h levels slot bytes cube layers out) (type u64 key))
    (unless (or (> n 13) (= w 0) (= h 0) (> w 1024) (> h 1024) (= bytes 0))
      (setq slot (pair-texture-find c address key))
      (if (/= slot #xFFFFFFFF)
          (progn
            (when (= (pair-texture-check c slot frame) 1)
              (let ((hash (pv-texture-hashes g address bytes layers)))
                (unless (= hash (aref (pc-tex-hash c) slot))
                  (setf (aref (pc-tex-hash c) slot) hash)
                  (when (= (pv-decode-levels p g (aref (pc-tex-image c) slot) address n w h levels layers) 0)
                    (setf (aref (pc-tex-hash c) slot) 0)))))
            (setq out (aref (pc-tex-image c) slot)))
          (progn
            (setq slot (pair-texture-new c p frame))
            (unless (= slot #xFFFFFFFF)
              (let ((image (host-vkp-texture w h 1 layers levels +pv-rgba8+ cube)))
                (declare (type u32 image))
                (setf (aref (pc-tex-address c) slot) address (aref (pc-tex-key c) slot) key
                      (aref (pc-tex-image c) slot) image (aref (pc-tex-checked c) slot) frame
                      (aref (pc-tex-hash c) slot) (pv-texture-hashes g address bytes layers))
                (if (or (= image 0) (= (pv-decode-levels p g image address n w h levels layers) 0))
                    (setf (aref (pc-tex-address c) slot) 0 (aref (pc-tex-key c) slot) 0)
                    (setq out image)))))))
    (if (= out 0) (values 0 0 0) (values out levels cube))))

(defun pv-prepare-textures (p g)
  "units 0-2's views and samplers (before the rendering: decoding ends it) -> the mask of units to bind"
  (declare (type present p) (type gfx g))
  (dotimes (u 3)
    (setf (aref (pc-layouts *pv-cache*) u) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
    (if (= (gfx-ref g texture u enable) 0)
        (setf (aref (pc-views *pv-cache*) u) (pair-dummy *pv-cache* p 0))
        (let* ((addr (gfx-ref g texture u address))
               (rt (rtcache-at addr))
               (slot (if (= rt 0) (+rtcache-entries+) (rtcache-slot-of rt)))
               (target (if (and (< slot (+rtcache-entries+)) (= (aref (rtc-depth-p *rtcache*) slot) 0)) rt 0)))
          (declare (type u64 addr) (type u32 rt slot target))
          (if (/= target 0)
              ;; render to texture: the target's image
              (progn
                (when (and (< target (present-max-images)) (= (aref (pr-sampled p) target) 0))
                  (present-end-pass p)
                  (host-vkp-image-use target 1)
                  (setf (aref (pr-sampled p) target) 1))
                (setf (aref (pc-views *pv-cache*) u) (pair-view *pv-cache* p target 1 0)))
              (multiple-value-bind (image levels cube) (pv-texture-image p g u)
                (declare (type u32 image levels cube))
                (setf (aref (pc-views *pv-cache*) u)
                      (if (= image 0) (pair-dummy *pv-cache* p 0) (pair-view *pv-cache* p image levels cube)))))))
    (setf (aref (pc-samplers *pv-cache*) u) (pair-sampler *pv-cache* p g u)))
  (let ((m 0))
    (declare (type u32 m))
    (dotimes (u 3)
      (unless (or (= (aref (pc-views *pv-cache*) u) 0) (= (aref (pc-samplers *pv-cache*) u) 0)) (setq m (logior m (ash 1 u)))))
    m))

;;; ---- the draw's data ----------------------------------------------------------------------------

(defun pv-vertices (p b)
  "the batch's words into the upload buffer -> their offset, or #xFFFFFFFF when there is no room"
  (declare (type present p) (type isa.pica:pica-batch b))
  (let* ((n (* (isa.pica:pb-count b) isa.pica:+pica-vertex-words+))
         (at (present-upload-block p (* 4 n)))
         (words (isa.pica:pb-words b)))
    (declare (type u32 n at))
    (unless (= at #xFFFFFFFF)
      (dotimes (i n) (host-vkp-put32 (+ at (* 4 i)) (aref words i))))
    at))

(defun pv-vertex-input (pg)
  "the batch's layout (the header) into PG"
  (declare (type gfx pg))
  (present-reset-vertex-input pg (* 4 isa.pica:+pica-vertex-words+) 1)
  (dotimes (loc 7)
    (setf (gfx-ref pg vertex-attribute loc enable) 1 (gfx-ref pg vertex-attribute loc binding) 0
          (gfx-ref pg vertex-attribute loc format)
          (case loc
            (3 (vk-value VK_FORMAT_R32G32_SFLOAT))
            (5 (vk-value VK_FORMAT_R32G32B32_SFLOAT))
            (6 (vk-value VK_FORMAT_R32_SFLOAT))
            (otherwise (vk-value VK_FORMAT_R32G32B32A32_SFLOAT)))
          (gfx-ref pg vertex-attribute loc offset) (case loc (0 0) (1 32) (2 48) (3 88) (4 16) (5 72) (otherwise 64))))
  nil)

;;; ---- the draw -----------------------------------------------------------------------------------

(defun pv-prepare-target (p addr w h host-guest-fmt pica-fmt depth-p)
  "get or create target at (ADDR, W, H, HOST-GUEST-FMT) and ensure *RTCACHE* tracks it -> (values image stale-p)"
  (declare (type present p) (type u32 addr w h host-guest-fmt pica-fmt) (type u8 depth-p))
  (let ((img (present-target p addr w h host-guest-fmt))
        (bpp (isa.pica:pica-surface-bpp pica-fmt depth-p)))
    (declare (type u32 img bpp))
    (if (= img 0)
        (values 0 0)
        (values img (present-rtcache-ensure p img addr w h (present-surface-vk-format host-guest-fmt)
                                            pica-fmt (* w h (max bpp 1)) depth-p)))))

(defun present-pica-draw (g b)
  "the triangles of batch B with G's derived abstract state (PG-GFX), through the presenter"
  (declare (type isa.pica:pica-gpu g) (type isa.pica:pica-batch b))
  (let ((p *present*))
    (when (or (= (pr-open p) 0) (< (isa.pica:pb-count b) 3)) (return-from present-pica-draw nil))
    (present-frame p)
    (let* ((gfx (isa.pica:pg-gfx g)) (pg *present-gfx*) (a *present-arena*)
           (w (gfx-ref gfx pass width)) (h (gfx-ref gfx pass height))
           (n (- (gfx-ref gfx color-target 0 format) #x17100))
           (caddr (wrap 32 (gfx-ref gfx attachment 0 address)))
           (daddr (wrap 32 (gfx-ref gfx depth-attachment address)))
           (dn (- (gfx-ref gfx depth-target format) #x17200))
           (cimg 0) (dimg 0) (clear-depth 0) (fill 0) (textures 0) (vertices 0))
      (declare (type u32 w h n caddr daddr dn cimg dimg clear-depth textures vertices) (type u64 fill))
      (when (or (> n 4) (= w 0) (= h 0)) (return-from present-pica-draw (pv-skip p 4)))
      (let ((vw (gfx-ref gfx viewport 0 width)) (vh (gfx-ref gfx viewport 0 height)))
        (unless (and (> (abs vw) 0.5) (> (abs vh) 0.5) (< (abs vw) 4096.0) (< (abs vh) 4096.0)
                     (> (gfx-ref gfx scissor 0 width) 0) (> (gfx-ref gfx scissor 0 height) 0))
          (return-from present-pica-draw (pv-skip p 6))))
      ;; every colour target is an RGBA8 image: the PICA's format applies at the write-back
      (setf (gfx-ref gfx color-target 0 format) +pv-target-code+)
      ;; the targets, loaded or cleared when memory is newer (both end the rendering)
      (unless (= caddr 0)
        (multiple-value-bind (img stale) (pv-prepare-target p caddr w h +pv-target-code+ n 0)
          (declare (type u32 img) (type u8 stale))
          (setq cimg img)
          (when (= stale 1) (pv-load-surface p cimg caddr w h n 0))))
      (unless (or (= daddr 0) (= daddr caddr) (> dn 3))
        (multiple-value-bind (img stale) (pv-prepare-target p daddr w h (gfx-ref gfx depth-target format) dn 1)
          (declare (type u32 img) (type u8 stale))
          (setq dimg img)
          (when (= stale 1)
            ;; the depth from memory; the stencil (D24S8) cleared to the first pixel's, or both when the
            ;; load had no room
            (setq fill (isa.pica:pica-depth-fill daddr dn)
                  clear-depth (if (= (pv-load-surface p dimg daddr w h dn 1) 1) (if (= dn 3) 2 0) 1)))))
      ;; modules and textures first: uploads end the rendering
      (when (= *pv-vs* 0) (setq *pv-vs* (pv-module p gfx 0)))
      (let ((fs (pv-module p gfx 1)))
        (declare (type u32 fs))
        (when (or (= *pv-vs* 0) (= fs 0)) (return-from present-pica-draw (pv-skip p 1)))
        (setq textures (pv-prepare-textures p gfx))
        (when (= (present-env-data p gfx (isa.pica:pg-lut-light g) (isa.pica:pg-lut-proctex g)) 0) (return-from present-pica-draw (pv-skip p 2)))
        (setq vertices (pv-vertices p b))
        (when (= vertices #xFFFFFFFF) (return-from present-pica-draw (pv-skip p 3)))
        (when (= (present-pass p gfx) 0) (return-from present-pica-draw (pv-skip p 4)))
        (when (and (/= clear-depth 0) (/= (pr-pass-depth p) 0))
          (present-emit-clear p (logior (if (= clear-depth 1) 2 0) (if (= dn 3) 4 0))
                              0 0.0 0.0 0.0 0.0 (min 1.0 (max 0.0 (bits-f32 (ldb (byte 32 0) fill))))
                              (ldb (byte 8 32) fill) 0 0 w h))
        ;; the pipeline's state: the derived state, with the host's formats, the modules, one sample
        (present-draw-state p pg gfx (pair-module-at *pv-cache* (- *pv-vs* 1)) (pair-module-at *pv-cache* (- fs 1)))
        (pv-vertex-input pg)
        ;; a logic op of COPY is no logic op (the feature logicOp is not required)
        (when (= (gfx-ref pg logic-op op) (gfx-code logic-op copy)) (setf (gfx-ref pg logic-op enable) 0))
        (when (= (present-use-pipeline p a (pr-cb p) pg) 0) (return-from present-pica-draw (pv-skip p 5)))
        (when (= (pair-bind-textures *pv-cache* p textures) 0) (return-from present-pica-draw (pv-skip p 8)))
        (present-draw-batch p gfx (present-upload-buffer-of p vertices) (present-upload-local p vertices)
                            (isa.pica:pb-count b) 1 1)
        (unless (= cimg 0) (rtcache-mark-dirty cimg))
        (unless (or (= dimg 0) (= (pr-pass-depth p) 0) (= (gfx-ref pg depth write) 0))
          (rtcache-mark-dirty dimg))
        (setq *pv-pending* 1 *pv-draws* (+ *pv-draws* 1)))))
  nil)

(defun pica-vk-say-status ()
  "at the run's end: the draws, the skips by reason, the textures, the targets' traffic"
  (lib:say 0 "picavk: draws " (udec *pv-draws*) ", skipped " (udec *pv-skips*) " (modules "
           (udec (aref *pv-why-count* 1)) ", data " (udec (aref *pv-why-count* 2)) ", vertices "
           (udec (aref *pv-why-count* 3)) ", pass " (udec (aref *pv-why-count* 4)) ", pipeline "
           (udec (aref *pv-why-count* 5)) ", viewport " (udec (aref *pv-why-count* 6)) ", descriptors "
           (udec (aref *pv-why-count* 8)) "), fragment modules " (udec (pc-mod-count *pv-cache*)) ", textures decoded "
           (udec *pv-tex-decoded*) ", write-backs " (udec *pv-writebacks*) ", loads " (udec *pv-loads*)
           ", depth write-backs " (udec *pv-depth-writebacks*) ", depth loads " (udec *pv-depth-loads*))
  nil)
