;;;; state.lisp - the RDP as a machine: render state, tiles, TMEM, the command buffer, RDRAM's hidden bits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The N64's Reality Display Processor [N64BREW] "Reality Display
;;;; Processor", from [AETHER64]'s include/aether64/rdp.h (rdp_state,
;;;; rdp_tile, rdp_image, rdp_t's command part) and src/rdp/rdp_internal.h
;;;; (the other modes' bits, the colour helpers), src/rdp/rdp_raster.c (its
;;;; tables: coverage, the blender's divider, the 9-bit clamp, the Z
;;;; format, the dither matrices) and src/memory/rdram.c (the hidden bits
;;;; as a CPU write leaves them).
;;;;
;;;;   rdram-size  bytes of RDRAM at physical 0 (4 or 8 MiB; the machine
;;;;               sets it): the RDP reads 0 past it and writes nothing
;;;;   tmem        TMEM, 4 KiB, as big-endian 16-bit words (tmem.lisp)
;;;;   cmd cmd-len the words of a command not yet complete (exec.lisp)
;;;;   other-modes combine fill-color fog blend prim env prim-*, convert,
;;;;               key-*, ti-* (texture image), ci-* (colour image),
;;;;               z-image, scissor-* (10.2): the render state, as the
;;;;               Set commands leave it; colours as #xRRGGBBAA
;;;;   t-*         the eight tiles, one array per field (SoA): format,
;;;;               size, line and tmem (64-bit words), palette, clamp,
;;;;               mirror, mask and shift in T and S, sl tl sh th (10.2)
;;;;   commands    commands executed (the seed of each primitive's noise)
;;;;   pixels      pixels written (statistics)
;;;;   tail-*      a fill rectangle whose last pixels a Set Env Color may
;;;;               still reach (LLE, exec.lisp)
;;;;   px          the primitive being drawn (rpx, raster.lisp)
;;;;
;;;; The hidden bits. RDRAM's bytes are nine bits wide; the CPU does not
;;;; see the ninth, the RDP uses the two of each 16-bit word: the low
;;;; coverage bits of a 16-bit pixel and the low bits of a Z entry's depth
;;;; range ([AETHER64] rdp_raster.c "Memory access"). They live in guest
;;;; memory at +RDP-HIDDEN-BASE+ (0500_0000h) + address / 2, one byte for
;;;; each 16-bit word of RDRAM (bit 1 the first byte's, bit 0 the
;;;; second's), where the machine (src/sys/n64, its +hidden-base+) keeps
;;;; them too: the guest memory of core holds eight bits a byte, and the
;;;; place is outside the N64's physical space. Every other writer of
;;;; RDRAM (the CPU, the RSP's and PI's DMA) sets the bits of the bytes it
;;;; writes to the lowest bit of their 16-bit lane: the machine calls
;;;; RDP-HIDDEN-WRITE32 for that, as [AETHER64]'s memory/rdram.c
;;;; rdram_hidden_write32 does, and RDP-HIDDEN-READ32 for a read that
;;;; sees them. RDP-RESET leaves them, as it leaves RDRAM.

(in-package :isa.rdp)

;;; ---- the other modes (Set Other Modes, rdp_internal.h) ------------------------------------
;;;  53:52 cycle type (0 1-cycle, 1 2-cycle, 2 copy, 3 fill)   51 perspective   47 TLUT
;;;  46 TLUT type (1 = IA16)   45 bilinear   44 mid-texel   43, 42 bilerp cycle 0, 1
;;;  41 convert one   40 key   39:38 RGB dither   37:36 alpha dither   31:16 blender
;;;  14 force blend   13 alpha to coverage   12 coverage x alpha   11:10 Z mode   9:8 coverage
;;;  destination   7 colour on coverage   6 image read   5 Z update   4 Z compare
;;;  3 antialias   2 Z source primitive   1 dither alpha   0 alpha compare

(defconstant +cycle-1+ 0)
(defconstant +cycle-2+ 1)
(defconstant +cycle-copy+ 2)
(defconstant +cycle-fill+ 3)

;; image formats and texel sizes (Set Tile, Set ... Image)
(defconstant +fmt-rgba+ 0)
(defconstant +fmt-yuv+ 1)
(defconstant +fmt-ci+ 2)
(defconstant +fmt-ia+ 3)
(defconstant +fmt-i+ 4)
(defconstant +siz-4+ 0)
(defconstant +siz-8+ 1)
(defconstant +siz-16+ 2)
(defconstant +siz-32+ 3)

;;; ---- the combiner's inputs: one bank of colours -------------------------------------------
;;; Every input of the colour combiner is a colour of this bank, four
;;; channels each (r g b a); a selector of a combiner input is turned into
;;; its place in the bank once a primitive (raster.lisp, PX-INIT). The
;;; splats are a scalar in all four channels.

(defconstant +cc-combined+ 0)
(defconstant +cc-tex0+ 1)
(defconstant +cc-tex1+ 2)
(defconstant +cc-prim+ 3)
(defconstant +cc-shade+ 4)
(defconstant +cc-env+ 5)
(defconstant +cc-one+ 6)         ; 0x100
(defconstant +cc-noise+ 7)
(defconstant +cc-zero+ 8)
(defconstant +cc-key-center+ 9)  ; r g b, alpha 0
(defconstant +cc-k4+ 10)         ; convert K4
(defconstant +cc-key-scale+ 11)  ; r g b, alpha 0
(defconstant +cc-combined-a+ 12)
(defconstant +cc-tex0-a+ 13)
(defconstant +cc-tex1-a+ 14)
(defconstant +cc-prim-a+ 15)
(defconstant +cc-shade-a+ 16)
(defconstant +cc-env-a+ 17)
(defconstant +cc-lod-frac+ 18)   ; 0: LOD is the gap +gap-lod+
(defconstant +cc-prim-lod-frac+ 19)
(defconstant +cc-k5+ 20)         ; convert K5
(defconstant +cc-out+ 21)        ; a combiner cycle's result
(defconstant +cc-colours+ 22)

;; the blender's bank: the pixel, the first cycle's result, memory, the blend and fog colours
(defconstant +bl-pixel+ 0)
(defconstant +bl-blended+ 1)
(defconstant +bl-mem+ 2)
(defconstant +bl-blend+ 3)
(defconstant +bl-fog+ 4)
(defconstant +bl-out+ 5)         ; the last cycle's result

;;; ---- the primitive being drawn ------------------------------------------------------------
;;; What [AETHER64]'s pixel_ctx, edges and span hold, kept here so the
;;; per-pixel path allocates nothing (raster.lisp, pixel.lisp).

(defstruct (rpx (:conc-name px-))
  (cycle 0 :type u8) (tile 0 :type u8) (seq 0 :type u32)
  ;; the combiner's selectors as places in the colour bank: (+ (* 8 cycle) k), k 0-3 the
  ;; colour's A B C D, 4-7 alpha's
  (mux (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))
  ;; the blender's selectors: (+ (* 4 cycle) k), k 0-3 P A M B
  (blm (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (persp 0 :type u8) (force-blend 0 :type u8) (alpha-cmp 0 :type u8) (dither-alpha 0 :type u8)
  (alpha-cvg 0 :type u8) (cvg-x-alpha 0 :type u8) (antialias 0 :type u8) (color-on-cvg 0 :type u8)
  (image-read 0 :type u8) (key 0 :type u8) (z-cmp 0 :type u8) (z-upd 0 :type u8) (z-prim 0 :type u8)
  (z-mode 0 :type u8) (cvg-dest 0 :type u8) (rgb-dither 0 :type u8) (alpha-dither 0 :type u8)
  (partial-reject 0 :type u8)
  (noisy 0 :type u8)                       ; 1: something of the primitive reads the noise
  ;; the target
  (fb-addr 0 :type u32) (fb-width 0 :type u32) (fb-size 0 :type u8) (fb-format 0 :type u8)
  (z-addr 0 :type u32)
  (clip-xh 0 :type s32) (clip-yh 0 :type s32) (clip-xl 0 :type s32) (clip-yl 0 :type s32)
  ;; the primitive: the major edge on the left; per-pixel steps R G B A S T W Z; the coarse
  ;; R G B A Z gradients of the coverage offset; the depth range of a pixel and its log2
  (flip 0 :type u8)
  (d-dx (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  (c-dx (make-array 5 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (5)))
  (c-dy (make-array 5 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (5)))
  (dzpix 0 :type s32) (dzenc 0 :type u8)
  ;; EDGE-X's flags; Z-TEST's results; the coverage being worked on
  (under 0 :type u8) (over 0 :type u8)
  (zpass 0 :type u8) (zblend 0 :type u8) (zwrapped 0 :type u8) (zsa 0 :type u8) (zsb 0 :type u8)
  (cvg 0 :type u8)
  ;; fill-mode triangles (LLE): the lines of masks waiting, the last span
  (fq-count (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4)))
  (fq-first (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4)))
  (fq-last (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4)))
  (fq-len 0 :type u8) (fill-prev-words 0 :type s32)
  (fl-y 0 :type s32) (fl-lx 0 :type s32) (fl-rx 0 :type s32) (fl-drawn 0 :type u8)
  ;; a fill rectangle drawn in a window of its cycles (LLE)
  (win-on 0 :type u8) (win-x 0 :type s32) (win-y 0 :type s32) (win-w 0 :type s32) (win-h 0 :type s32)
  (win-lo 0 :type s32) (win-hi 0 :type s32)
  ;; the edges: Y in quarter rows, X in s.16 pixels, slopes per row; attributes at (XH, ystart)
  (e-dxneg 0 :type u8)
  (e-yh 0 :type s32) (e-ym 0 :type s32) (e-yl 0 :type s32) (e-ystart 0 :type s32)
  (e-xh 0 :type s64) (e-xm 0 :type s64) (e-xl 0 :type s64)
  (e-dxhdy 0 :type s32) (e-dxmdy 0 :type s32) (e-dxldy 0 :type s32)
  (e-v (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  (e-dx (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  (e-de (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  (e-dy (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  ;; one scanline: the span's ends, the major edge's pixel before the scissor, the edges per
  ;; quarter row (eighths of a pixel), the attributes at unscrx
  (sp-lx 0 :type s32) (sp-rx 0 :type s32) (sp-unscrx 0 :type s32)
  (sp-major (make-array 4 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (4)))
  (sp-minor (make-array 4 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (4)))
  (sp-invalid (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4)))
  (sp-v (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  ;; the walker's running attributes, their offsets and x steps
  (wv (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (wdiff (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  (wdxh (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  ;; a span's attributes at its first pixel and their steps; its coverage masks
  (dv (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (dinc (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  (cvgbuf (make-array 1024 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (1024)))
  ;; a pixel's attributes: r g b a (9.2), s t w (integer parts), z (the span value >> 10)
  (fr (make-array 8 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (8)))
  ;; the texture unit: four texels, four palette addresses and words, a load's four places
  (tp (make-array 16 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (16)))
  (qa (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (qc (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (ls (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  ;; the colour banks: the combiner's (+cc-colours+ colours) and the blender's
  (cc (make-array 88 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (88)))
  (bl (make-array 24 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (24)))
  ;; the shade alpha with the alpha dither added, the blender's A input 2
  (shade-a 0 :type s32))

;;; ---- the RDP ------------------------------------------------------------------------------

(defstruct (rdp (:conc-name rdp-))
  (rdram-size #x800000 :type u32)
  ;; in a build with the voodoo switch: 1 when its drawing goes to the Voodoo2 presenter
  ;; (src/sys/n64/rdppair.lisp, WITH-PAIR)
  (pair 0 :type u8)
  (tmem (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4096)))
  (cmd (make-array 44 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (44)))
  (cmd-len 0 :type u8)
  (other-modes 0 :type u64) (combine 0 :type u64) (fill-color 0 :type u32)
  (fog 0 :type u32) (blend 0 :type u32) (prim 0 :type u32) (env 0 :type u32)
  (prim-lod-min 0 :type u8) (prim-lod-frac 0 :type u8) (prim-z 0 :type u16) (prim-dz 0 :type u16)
  (convert (make-array 6 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (6)))
  (key-center (make-array 3 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (3)))
  (key-scale (make-array 3 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (3)))
  (key-width (make-array 3 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (3)))
  (ti-format 0 :type u8) (ti-size 0 :type u8) (ti-width 0 :type u16) (ti-addr 0 :type u32)
  (ci-format 0 :type u8) (ci-size 0 :type u8) (ci-width 0 :type u16) (ci-addr 0 :type u32)
  (z-image 0 :type u32)
  (scissor-xh 0 :type u16) (scissor-yh 0 :type u16) (scissor-xl 0 :type u16) (scissor-yl 0 :type u16)
  ;; the tiles
  (t-format (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-size (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-line (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (t-tmem (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (t-palette (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-clamp-t (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-mirror-t (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-mask-t (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-shift-t (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-clamp-s (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-mirror-s (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-mask-s (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-shift-s (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (t-sl (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (t-tl (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (t-sh (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (t-th (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (commands 0 :type u64) (pixels 0 :type u64)
  ;; LLE: a fill rectangle in 1- or 2-cycle mode, not drawn yet (exec.lisp, the tail)
  (tail-live 0 :type u8) (tail-rect 0 :type u64) (tail-reach 0 :type s32) (tail-sets 0 :type s32)
  (tail-n 0 :type u8)
  (tail-env (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (tail-seq (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (tail-cut (make-array 32 :element-type '(signed-byte 32) :initial-element 0)
   :type (simple-array (signed-byte 32) (32)))
  ;; what the description does not do: a count for each gap, and the gaps already said
  (gaps (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (said 0 :type u32)
  (px (make-rpx) :type rpx))

(defmacro other-bit (rdp bit) `(ldb (byte 1 ,bit) (rdp-other-modes ,rdp)))
(defmacro other-bits (rdp hi lo) `(ldb (byte ,(+ (- hi lo) 1) ,lo) (rdp-other-modes ,rdp)))

(defun rdp-reset (rdp)
  "the RDP as at power-on ([AETHER64] rdp_init): no command pending, the render state, the
   tiles and TMEM cleared; RDRAM-SIZE and the hidden bits kept (RDRAM's, the machine's)"
  (declare (type rdp rdp))
  (setf (rdp-cmd-len rdp) 0 (rdp-other-modes rdp) 0 (rdp-combine rdp) 0 (rdp-fill-color rdp) 0
        (rdp-fog rdp) 0 (rdp-blend rdp) 0 (rdp-prim rdp) 0 (rdp-env rdp) 0
        (rdp-prim-lod-min rdp) 0 (rdp-prim-lod-frac rdp) 0 (rdp-prim-z rdp) 0 (rdp-prim-dz rdp) 0
        (rdp-ti-format rdp) 0 (rdp-ti-size rdp) 0 (rdp-ti-width rdp) 0 (rdp-ti-addr rdp) 0
        (rdp-ci-format rdp) 0 (rdp-ci-size rdp) 0 (rdp-ci-width rdp) 0 (rdp-ci-addr rdp) 0
        (rdp-z-image rdp) 0
        (rdp-scissor-xh rdp) 0 (rdp-scissor-yh rdp) 0 (rdp-scissor-xl rdp) 0 (rdp-scissor-yl rdp) 0
        (rdp-commands rdp) 0 (rdp-pixels rdp) 0 (rdp-tail-live rdp) 0)
  (dotimes (i 6) (setf (aref (rdp-convert rdp) i) 0))
  (dotimes (i 3)
    (setf (aref (rdp-key-center rdp) i) 0 (aref (rdp-key-scale rdp) i) 0 (aref (rdp-key-width rdp) i) 0))
  (dotimes (i 8)
    (setf (aref (rdp-t-format rdp) i) 0 (aref (rdp-t-size rdp) i) 0 (aref (rdp-t-line rdp) i) 0
          (aref (rdp-t-tmem rdp) i) 0 (aref (rdp-t-palette rdp) i) 0
          (aref (rdp-t-clamp-t rdp) i) 0 (aref (rdp-t-mirror-t rdp) i) 0 (aref (rdp-t-mask-t rdp) i) 0
          (aref (rdp-t-shift-t rdp) i) 0 (aref (rdp-t-clamp-s rdp) i) 0 (aref (rdp-t-mirror-s rdp) i) 0
          (aref (rdp-t-mask-s rdp) i) 0 (aref (rdp-t-shift-s rdp) i) 0
          (aref (rdp-t-sl rdp) i) 0 (aref (rdp-t-tl rdp) i) 0 (aref (rdp-t-sh rdp) i) 0
          (aref (rdp-t-th rdp) i) 0))
  (dotimes (i 4096) (setf (aref (rdp-tmem rdp) i) 0))
  nil)

;;; ---- what the description does not do --------------------------------------------------------
;;; Each gap has a name (below). RDP-GAP counts it each time a command meets it and says it on
;;; the console the first time ("rdp: " and its reason); RDP-GAP-COUNT gives the count. The
;;; counts and what was said stay over RDP-RESET (one run says each gap one time).
;;;
;;;   +gap-opcode+  an opcode no command has (01h-07h, 10h-23h, 31h): no source says what the
;;;                 chip does with one; nothing is done
;;;   +gap-field+   Set Scissor's interlace bits (field on): which rows of the box the chip
;;;                 then skips is not described; every row is drawn
;;;   +gap-span+    the span buffer registers (DPS_*): not described; a read gives 0, a write
;;;                 does nothing (RDP-SPAN-READ, RDP-SPAN-WRITE)
;;;   +gap-noise+   a primitive that reads noise (the combiner's NOISE, RGB or alpha dither 2,
;;;                 the dithered alpha compare): no source describes the chip's generator; a
;;;                 formula of the command number and the pixel (pixel.lisp, NOISE-OF) stands in
;;;   +gap-lod+     LOD (other modes bits 48-50, texture LOD, sharpen, detail; the combiner's
;;;                 LOD fraction): not described ([AETHER64] has none); the tile is the
;;;                 primitive's, the LOD fraction 0
;;;   +gap-image4+  a colour image of 4-bit pixels: not described; drawn as 16-bit pixels
;;;   +gap-copy32+  copy mode into a 32-bit colour image: not described; nothing is written
;;;   +gap-beyond+  a read or write past RDRAM-SIZE: what the chip reads there is not
;;;                 described; a read gives 0, a write is dropped

(defconstant +gap-opcode+ 0)
(defconstant +gap-field+ 1)
(defconstant +gap-span+ 2)
(defconstant +gap-noise+ 3)
(defconstant +gap-lod+ 4)
(defconstant +gap-image4+ 5)
(defconstant +gap-copy32+ 6)
(defconstant +gap-beyond+ 7)

(defun gap-say (gap)
  "the console line of GAP"
  (declare (type u8 gap))
  (host-write-string "rdp: ")
  (case gap
    (0 (host-write-string "an opcode that is not a command is refused: no source describes it"))
    (1 (host-write-string "Set Scissor's interlace field is not described: every row is drawn"))
    (2 (host-write-string "the span buffer registers are not described: reads give 0"))
    (3 (host-write-string "the chip's noise is not described: a hash of the command and the pixel stands in"))
    (4 (host-write-string "LOD is not described: the primitive's tile, LOD fraction 0"))
    (5 (host-write-string "a colour image of 4-bit pixels is not described: drawn as 16-bit pixels"))
    (6 (host-write-string "copy mode into a 32-bit image is not described: nothing is written"))
    (t (host-write-string "a read or write past RDRAM is not described: reads give 0, writes are dropped")))
  (host-newline)
  nil)

(defun rdp-gap (rdp gap)
  "GAP met once more: counted, and said the first time"
  (declare (type rdp rdp) (type u8 gap))
  (setf (aref (rdp-gaps rdp) gap) (wrap 64 (+ (aref (rdp-gaps rdp) gap) 1)))
  (unless (logbitp gap (rdp-said rdp))
    (setf (rdp-said rdp) (logior (rdp-said rdp) (ash 1 gap)))
    (gap-say gap))
  nil)

(defmacro beyond (rdp)
  "a read past RDRAM: counted, 0"
  `(progn (rdp-gap ,rdp +gap-beyond+) 0))

(defun rdp-gap-count (rdp gap)
  "how many times GAP was met"
  (declare (type rdp rdp) (type u8 gap))
  (aref (rdp-gaps rdp) gap))

(defun rdp-span-read (rdp reg)
  "a read of span register REG (DPS_TBIST, TEST_MODE, BUFTEST_ADDR, BUFTEST_DATA): refused, 0"
  (declare (type rdp rdp) (type u8 reg) (ignorable reg))
  (rdp-gap rdp +gap-span+)
  0)

(defun rdp-span-write (rdp reg value)
  "a write of VALUE to span register REG: refused"
  (declare (type rdp rdp) (type u8 reg) (type u32 value) (ignorable reg value))
  (rdp-gap rdp +gap-span+)
  nil)

;;; ---- RDRAM: what the RDP reads and writes ---------------------------------------------------
;;; Physical addresses, 24 bits; nothing past RDRAM-SIZE ([AETHER64]
;;; rdp_raster.c rdram_at, rdp_tmem.c rdram_byte, rdp.c fetch_word).

(defmacro in-rdram (rdp addr len)
  "ADDR (masked to 24 bits) with LEN bytes from it all in RDRAM"
  `(let ((a (logand ,addr #xFFFFFF)) (size (rdp-rdram-size ,rdp)))
     (and (< a size) (<= ,len (- size a)))))

(defun rdram-byte (rdp addr)
  "the byte at ADDR, 0 past RDRAM"
  (declare (type rdp rdp) (type u32 addr))
  (let ((a (logand addr #xFFFFFF)))
    (if (< a (rdp-rdram-size rdp)) (mem-read 8 a) (progn (rdp-gap rdp +gap-beyond+) 0))))

;; the hidden byte of 16-bit word I (= address >> 1), in guest memory at +RDP-HIDDEN-BASE+ + I
(defconstant +rdp-hidden-base+ #x05000000)
(defmacro hid (i) `(mem-read 8 (+ +rdp-hidden-base+ ,i)))
(defmacro set-hid (i v) `(mem-write 8 (+ +rdp-hidden-base+ ,i) ,v))

(defun rdp-hidden-ref (rdp addr)
  "the two hidden bits of the 16-bit word at ADDR (bit 1 its first byte's), 0 past RDRAM"
  (declare (type rdp rdp) (type u32 addr))
  (let ((a (logand addr #xFFFFFF)))
    (if (< a (rdp-rdram-size rdp)) (logand (hid (ash a -1)) 3) 0)))

(defun rdp-hidden-set (rdp addr v)
  "the hidden bits of the 16-bit word at ADDR are V (two bits)"
  (declare (type rdp rdp) (type u32 addr) (type u8 v))
  (let ((a (logand addr #xFFFFFF)))
    (when (< a (rdp-rdram-size rdp))
      (set-hid (ash a -1) (logand v 3)))
    nil))

(defun rdp-hidden-write32 (rdp addr word mask)
  "a write of WORD's bytes under MASK to the 32-bit word at ADDR by another than the RDP: each
   byte written takes the lowest bit of its 16-bit lane as its ninth ([AETHER64]
   memory/rdram.c rdram_hidden_write32)"
  (declare (type rdp rdp) (type u32 addr word mask))
  (let ((a (logand addr #xFFFFFC)))
    (when (< a (rdp-rdram-size rdp))
      (dotimes (k 2)
        (let* ((shift (* 16 (- 1 k))) (bit (logand (ash word (- shift)) 1))
               (m (ash mask (- shift))) (i (+ (ash a -1) k)))
          (when (/= (logand m #xFF00) 0)
            (set-hid i (logior (logand (hid i) (logxor #xFF 2)) (ash bit 1))))
          (when (/= (logand m #xFF) 0)
            (set-hid i (logior (logand (hid i) (logxor #xFF 1)) bit))))))
    nil))

(defun rdp-hidden-read32 (rdp addr)
  "the four hidden bits of the 32-bit word at ADDR, its first byte's highest ([AETHER64]
   rdram_hidden_read32)"
  (declare (type rdp rdp) (type u32 addr))
  (let ((a (logand addr #xFFFFFC)))
    (if (< a (rdp-rdram-size rdp))
        (logior (ash (logand (hid (ash a -1)) 3) 2) (logand (hid (+ (ash a -1) 1)) 3))
        0)))

(defun store16 (rdp addr v hidden)
  "the RDP's write of 16-bit V and its two hidden bits at ADDR (rounded down to even)"
  (declare (type rdp rdp) (type u32 addr) (type u16 v) (type u8 hidden))
  (let ((a (logand addr #xFFFFFE)))
    (if (in-rdram rdp a 2)
        (progn (mem-write 16 a v) (set-hid (ash a -1) hidden) (with-pair rdp (pair-written a)))
        (rdp-gap rdp +gap-beyond+))
    nil))

(defun store8 (rdp addr v)
  "the RDP's write of byte V at ADDR: an odd byte's word takes V's lowest bit as both hidden bits"
  (declare (type rdp rdp) (type u32 addr) (type u8 v))
  (let ((a (logand addr #xFFFFFF)))
    (if (< a (rdp-rdram-size rdp))
        (progn (mem-write 8 a v)
               (with-pair rdp (pair-written a))
               (when (logbitp 0 a)
                 (set-hid (ash a -1) (if (logbitp 0 v) 3 0))))
        (rdp-gap rdp +gap-beyond+))
    nil))

;;; ---- tables ([AETHER64] rdp_raster.c rdp_raster_init, the Z format) ------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun cvg-rows (i)
    "the four quarter rows of coverage mask I as 4-bit rows, x 0 the highest bit (mask bits,
     most significant first: row 0 at x 0 and 2, row 1 at 1 and 3, row 2 at 0 and 2, row 3
     at 1 and 3)"
    (list (logior (ash (ldb (byte 1 7) i) 3) (ash (ldb (byte 1 5) i) 1))
          (logior (ash (ldb (byte 1 6) i) 2) (ldb (byte 1 4) i))
          (logior (ash (ldb (byte 1 3) i) 3) (ash (ldb (byte 1 1) i) 1))
          (logior (ash (ldb (byte 1 2) i) 2) (ldb (byte 1 0) i))))
  (defun cvg-first (i)
    "(x y): mask I's first covered sample in quarter pixels, (0 0) for none"
    (let* ((rows (cvg-rows i))
           (y (or (position-if #'plusp (butlast rows)) 3))
           (row (nth y rows)))
      (if (= row 0)
          (list 0 0)
          (list (or (position-if (lambda (x) (logbitp (- 3 x) row)) '(0 1 2)) 3) y))))
  (defun blend-div-entry (i)
    "the blender's divider: 11-bit numerator, 4-bit denominator, non-restoring, with its
     quirk in the low bits"
    (let* ((d (ldb (byte 4 11) i)) (n (logand i #x7FF)) (invd (logand (lognot d) 15))
           (res 0) (ps (logand (+ invd (ash n -8) 1) 7)))
      (dotimes (k 8 res)
        (let* ((nbit (ldb (byte 1 (- 7 k)) n))
               (temp (if (/= (logand res (ash #x100 (- k))) 0)
                         (+ invd (ash ps 1) nbit 1)
                         (+ d (ash ps 1) nbit))))
          (setq ps (logand temp 7))
          (when (logbitp 4 temp)
            (setq res (logior res (ash 1 (- 7 k))))))))))

(defmacro table-of (type n (i) expr)
  `(let ((v (make-array ,n :element-type ',type :initial-element 0)))
     (dotimes (,i ,n v) (setf (aref v ,i) ,expr))))

(declaim (type (simple-array (unsigned-byte 8) (256)) *cvg-count* *cvg-offx* *cvg-offy*)
         (type (simple-array (unsigned-byte 8) (32768)) *blend-div*)
         (type (simple-array (unsigned-byte 8) (512)) *clamp9*)
         (type (simple-array (unsigned-byte 32) (8)) *z-base*)
         (type (simple-array (unsigned-byte 8) (8)) *z-shift*)
         (type (simple-array (unsigned-byte 8) (16)) *bayer* *magic*))

;; a coverage mask's samples, and its first covered one
(defvar *cvg-count* (table-of (unsigned-byte 8) 256 (i) (logcount i)))
(defvar *cvg-offx* (table-of (unsigned-byte 8) 256 (i) (first (cvg-first i))))
(defvar *cvg-offy* (table-of (unsigned-byte 8) 256 (i) (second (cvg-first i))))
(defvar *blend-div* (table-of (unsigned-byte 8) 32768 (i) (blend-div-entry i)))
;; the perspective divider's reciprocals ([PARALLELRDP] perspective.h): 2^20 / (64 + I), rounded, but that entry 6 is
;; one lower. Between two of them the chip goes in a straight line
(declaim (type (simple-array (unsigned-byte 16) (65)) *reciprocal*))
(defvar *reciprocal* (table-of (unsigned-byte 16) 65 (i) (if (= i 6) #x3A83 (ash (+ (floor 2097152 (+ 64 i)) 1) -1))))
;; a 9-bit result: 100h-17Fh saturate high, 180h-1FFh are negative and clamp to 0
(defvar *clamp9* (table-of (unsigned-byte 8) 512 (i) (if (logbitp 8 i) (if (logbitp 7 i) 0 255) i)))
;; a Z entry: a 14-bit float (3-bit exponent, 11-bit mantissa) of the 18-bit depth
(defvar *z-base* (make-array 8 :element-type '(unsigned-byte 32)
                               :initial-contents '(#x00000 #x20000 #x30000 #x38000 #x3C000 #x3E000 #x3F000 #x3F800)))
(defvar *z-shift* (make-array 8 :element-type '(unsigned-byte 8) :initial-contents '(6 5 4 3 2 1 0 0)))
(defvar *bayer* (make-array 16 :element-type '(unsigned-byte 8)
                              :initial-contents '(0 4 1 5 4 0 5 1 3 7 2 6 7 3 6 2)))
(defvar *magic* (make-array 16 :element-type '(unsigned-byte 8)
                              :initial-contents '(0 6 1 7 4 2 5 3 3 5 2 4 7 1 6 0)))

;;; ---- colour helpers (rdp_internal.h) --------------------------------------------------------

(defmacro expand5 (v) `(let ((x ,v)) (logior (ash x 3) (ash x -2))))
(defmacro sign9 (v) `(sext 9 ,v))
(defmacro bool (x) `(if ,x 1 0))
(defmacro on (x) `(/= ,x 0))

;; canonical guest formats for the host-neutral RDP -> core:grv presenter (src/sys/n64/rdpgrv.lisp):
;; decoded TMEM texels and RGBA8 colour target (R in bits 7..0, matching RDP-TILE-TEXEL), and 16-bit depth
(deftexfmt rdp-abgr8 (:code #x19000 :usage (:color :texture) :channels (r g b a))
  (32 (a 8 unorm) (b 8 unorm) (g 8 unorm) (r 8 unorm)))
(deftexfmt rdp-d16 (:code #x19001 :usage (:depth) :channels (d 0 0 1))
  (16 (d 16 unorm)))

;; paired presenter hooks: defined again by src/sys/n64/rdppair.lisp (:voodoo) or src/sys/n64/rdpgrv.lisp (:rdp-grv)
(declaim (notinline pair-triangle pair-tex-rect pair-fill-rect pair-tmem-load pair-written pair-list-begin pair-sync-full))
(defun pair-triangle (r op) (declare (type rdp r) (type u64 op) (ignorable r op)) nil)
(defun pair-tex-rect (r flip) (declare (type rdp r) (type u64 flip) (ignorable r flip)) nil)
(defun pair-fill-rect (r w) (declare (type rdp r) (type u64 w) (ignorable r w)) nil)
(defun pair-tmem-load (r w kind) (declare (type rdp r) (type u64 w) (type u8 kind) (ignorable r w kind)) nil)
(defun pair-written (a) (declare (type u32 a) (ignorable a)) nil)
(defun pair-list-begin (r) (declare (type rdp r) (ignorable r)) nil)
(defun pair-sync-full (r) (declare (type rdp r) (ignorable r)) nil)

(defmacro with-pair (rdp pair-form &optional (form nil))
  "PAIR-FORM when RDP's drawing goes to a paired presenter (:voodoo or :rdp-grv, with the
   PAIR slot on: src/sys/n64/rdppair.lisp or src/sys/n64/rdpgrv.lisp defines PAIR-...), else FORM"
  `(build-case (:voodoo (if (on (rdp-pair ,rdp)) ,pair-form ,form))
               (:rdp-grv (if (on (rdp-pair ,rdp)) ,pair-form ,form))
               (t ,form)))

(defmacro set-colour (arr off r g b a)
  "colour (R G B A) into ARR's four channels from OFF"
  `(let ((o ,off))
     (setf (aref ,arr o) ,r (aref ,arr (+ o 1)) ,g (aref ,arr (+ o 2)) ,b (aref ,arr (+ o 3)) ,a)))

(defmacro set-colour-u32 (arr off v)
  "#xRRGGBBAA V into ARR's channels from OFF"
  `(let ((c ,v))
     (set-colour ,arr ,off (ldb (byte 8 24) c) (ldb (byte 8 16) c) (ldb (byte 8 8) c) (ldb (byte 8 0) c))))

(defmacro splat (arr off v)
  `(let ((x ,v)) (set-colour ,arr ,off x x x x)))
