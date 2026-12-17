;;;; gs.lisp - tests of the GS: local memory layouts, GIF packets, transfers, primitives, the CLUT, the picture.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Self-checking (an error is a failure): known addresses of the swizzled
;;;; layouts ([GSUM] tables, as PCSX2's GSTables.cpp [PCSX2] gives them),
;;;; every format's page being a permutation of its bytes, round trips;
;;;; GIF PACKED, REGLIST and IMAGE packets; transfers each way; a sprite, two
;;;; triangles sharing an edge (each pixel drawn once, counted by additive
;;;; blending), a CLUT texture, alpha and depth tests, a flat strip of both
;;;; windings, a sprite of ST past range; the display picture.

(in-package :isa.gs)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defvar *g* (make-gsm))
(defvar *f* (make-gif))
(gs-reset *g*)

;;; ---- layouts --------------------------------------------------------------------------------

;; known positions: columnTable32 (2, 1) = 6, blockTable32 block (1, 1) = 3, columnTable8 (4, 2) = 1
(check "addr32 (2,1)" (texfmt-gs-addr32 0 1 2 1 0) 6)
(check "addr32 block (1,1)" (texfmt-gs-addr32 0 1 8 8 0) (* 3 64))
(check "addr32 page 1" (texfmt-gs-addr32 0 2 64 0 0) (* 32 64))
(check "addr32 z xor" (texfmt-gs-addr32 0 1 0 0 1) (* #x18 64))
(check "addr16 (8,0)" (texfmt-gs-addr16 0 1 8 0 0 0) 1)
(check "addr16s block (2,0)" (texfmt-gs-addr16 0 1 32 0 1 0) (* 16 128))
(check "addr8 (4,2)" (texfmt-gs-addr8 0 2 4 2) 1)
(check "addr8 (0,4)" (texfmt-gs-addr8 0 2 0 4) 96)
(check "addr4 (8,0)" (texfmt-gs-addr4 0 2 8 0) 2)
(check "addr4 (4,2)" (texfmt-gs-addr4 0 2 4 2) 1)

;; a page of each format covers its 8 KiB exactly once (UNIT: twice the bytes of an address)
(defun page-permutation-p (w h unit fn)
  (let ((seen (make-hash-table)))
    (dotimes (y h) (dotimes (x w) (setf (gethash (funcall fn x y) seen) t)))
    (and (= (hash-table-count seen) (* w h))
         (loop for k being the hash-keys of seen always (< k (floor (* 8192 2) unit))))))
(check "page psmct32" (page-permutation-p 64 32 8 (lambda (x y) (texfmt-gs-addr32 0 1 x y 0))) t)
(check "page psmct16" (page-permutation-p 64 64 4 (lambda (x y) (texfmt-gs-addr16 0 1 x y 0 0))) t)
(check "page psmct16s" (page-permutation-p 64 64 4 (lambda (x y) (texfmt-gs-addr16 0 1 x y 1 0))) t)
(check "page psmt8" (page-permutation-p 128 64 2 (lambda (x y) (texfmt-gs-addr8 0 2 x y))) t)
(check "page psmt4" (page-permutation-p 128 128 1 (lambda (x y) (texfmt-gs-addr4 0 2 x y))) t)

;; round trips of every format over a 40 x 40 rectangle at block 64
(dolist (psm (list +psmct32+ +psmct24+ +psmct16+ +psmct16s+ +psmt8+ +psmt4+ +psmt8h+ +psmt4hl+ +psmt4hh+
                   +psmz32+ +psmz24+ +psmz16+ +psmz16s+))
  (let ((mask (1- (ash 1 (gs-psm-bits psm)))) (ok t))
    (dotimes (y 40) (dotimes (x 40) (gs-write-pixel *g* psm 64 2 x y (logand (+ (* x 7919) (* y 104729)) mask))))
    (dotimes (y 40) (dotimes (x 40)
      (unless (= (gs-read-pixel *g* psm 64 2 x y) (logand (+ (* x 7919) (* y 104729)) mask)) (setq ok nil))))
    (check (format nil "round trip psm ~2,'0X" psm) ok t)))

;;; ---- GIF packets ------------------------------------------------------------------------------

(defun gif-tag (nloop eop flg nreg regs &key (pre 0) (prim 0))
  (values (logior nloop (ash eop 15) (ash pre 46) (ash prim 47) (ash flg 58) (ash nreg 60)) regs))

(defun send (lo hi) (gif-qword *f* *g* lo hi))
(defun send-tag (&rest args) (multiple-value-bind (lo hi) (apply #'gif-tag args) (send lo hi)))
(defun ad (reg value) (send value reg))

;; a 64 x 64 PSMCT32 frame buffer at page 0 (FBW 1), scissor all, no tests, context 1
(defun setup-frame (&key (psm 0))
  (send-tag 6 1 0 1 #xE)
  (ad #x4C (logior 0 (ash 1 16) (ash psm 24)))          ; FRAME_1: FBP 0, FBW 1
  (ad #x40 (logior 0 (ash 63 16) (ash 0 32) (ash 63 48)))  ; SCISSOR_1
  (ad #x18 0)                                            ; XYOFFSET_1
  (ad #x47 (ash 1 1))                                    ; TEST_1: ATE 0, ZTE 0
  (ad #x46 1)                                            ; COLCLAMP
  (ad #x1A 1))                                           ; PRMODECONT: PRIM's attributes

(defun fb (x y) (gs-read-pixel *g* +psmct32+ 0 1 x y))
(defun clear-fb () (dotimes (y 64) (dotimes (x 64) (gs-write-pixel *g* +psmct32+ 0 1 x y 0))))

(setup-frame)
(check "gif idle after eop" (gif-idle-p *f*) t)
(check "frame stored" (ldb (byte 6 16) (aref (gsm-reg *g*) #x4C)) 1)

;; a sprite (PACKED: PRIM via PRE, RGBAQ, XYZ2, XYZ2) from (4, 4) to (20, 12): 16 x 8 pixels
(clear-fb)
(send-tag 1 1 0 3 #x551 :pre 1 :prim 6)
(send (logior #x10 (ash #x20 32)) (logior #x30 (ash #x80 32)))     ; RGBAQ: R 10 G 20 B 30 A 80
(send (logior (* 4 16) (ash (* 4 16) 32)) 0)                       ; XYZ2
(send (logior (* 20 16) (ash (* 12 16) 32)) 0)
(let ((n 0)) (dotimes (y 64) (dotimes (x 64) (unless (= (fb x y) 0) (incf n))))
  (check "sprite pixels" n 128))
(check "sprite colour" (fb 4 4) #x80302010)
(check "sprite right edge out" (fb 20 4) 0)
;; the sprite as the abstract state says it (gs-state)
(let ((gfx (gsm-gfx *g*)))
  (check "abstract scissor" (gs scissor 0 width) 64)
  (check "abstract topology" (gs primitive topology) (gfx-code topology rectangle-list))
  (check "abstract vertices" (list (gs immediate count) (gs immediate 1 x) (gs immediate 1 y) (gs immediate 0 color))
         (list 2 320 192 #x80302010))
  (check "abstract target" (list (gs color-target 0 format) (gs attachment 0 pitch) (gs attachment 0 layout))
         (list (texfmt-code a8b8g8r8) 64 (gfx-code texture-layout gs-swizzle)))
  (check "abstract coordinates" (list (gs coordinates xy-fraction) (gs coordinates perspective)) (list 4 1)))

;; two triangles sharing the diagonal of a 16 x 16 square, blended Cs + Cd: every pixel once
(clear-fb)
(send-tag 2 1 0 1 #xE)
(ad #x42 (logior 0 (ash 2 2) (ash 2 4) (ash 1 6) (ash #x80 32)))   ; ALPHA_1: (Cs - 0) * FIX >> 7 + Cd
(ad #x01 #x80000001)                                                ; RGBAQ: R 1
(send-tag 1 1 1 6 #x555555 :pre 1 :prim (logior 3 (ash 1 6)))      ; REGLIST: 6 XYZ2, triangles with ABE
(send (logior 0 (ash 0 16)) (logior (* 16 16) (ash 0 16)))
(send (logior (* 16 16) (ash (* 16 16) 16)) (logior 0 (ash 0 16)))
(send (logior (* 16 16) (ash (* 16 16) 16)) (logior 0 (ash (* 16 16) 16)))
(let ((once 0) (twice 0))
  (dotimes (y 64) (dotimes (x 64) (case (logand (fb x y) 255) (1 (incf once)) (2 (incf twice)))))
  (check "triangles once" (list once twice) (list 256 0)))
(let ((gfx (gsm-gfx *g*)))
  (check "abstract combine" (list (gs combine enable) (gs combine a) (gs combine b) (gs combine c) (gs combine d)
                                  (gs combine fixed))
         (list 1 (gfx-code combine-color source) (gfx-code combine-color zero) (gfx-code combine-alpha fixed)
               (gfx-code combine-color destination) #x80)))

;; IMAGE: an 8 x 2 PSMT8 texture of indices 0..15, a 16-entry ... 256-entry CLUT (PSMCT32,
;; CSM1) at block 200 whose entry i is i * #x010101 + alpha #x80
(send-tag 4 0 0 1 #xE)
(ad #x50 (logior (ash 100 32) (ash 2 48) (ash +psmt8+ 56)))        ; BITBLTBUF: DBP 100, DBW 2, PSMT8
(ad #x51 0)                                                         ; TRXPOS
(ad #x52 (logior 8 (ash 2 32)))                                     ; TRXREG 8 x 2
(ad #x53 0)                                                         ; TRXDIR host -> local
(send-tag 1 1 2 0 0)                                                ; IMAGE, 1 quadword: 16 bytes
(send #x0706050403020100 #x0F0E0D0C0B0A0908)
(check "image texel" (gs-read-pixel *g* +psmt8+ 100 2 3 1) 11)
(check "transfer done" (gsm-xfer-dir *g*) 3)
(dotimes (i 256)
  (let* ((j (logior (logand i #xE7) (ash (logand i 8) 1) (ash (logand i 16) -1))))
    (gs-write-pixel *g* +psmct32+ 200 1 (logand j 15) (ash j -4) (logior #x80000000 (* i #x010101)))))
(clear-fb)
(send-tag 4 1 0 1 #xE)
(ad #x06 (logior 100 (ash 2 14) (ash +psmt8+ 20) (ash 3 26) (ash 1 30) (ash 1 34) (ash 1 35)
                 (ash 200 37) (ash 0 51) (ash 1 61)))              ; TEX0_1: 8 x 2, decal, CLUT at 200, CLD 1
(ad #x00 (logior 6 (ash 1 4) (ash 1 8)))                           ; PRIM: sprite, TME, FST
(ad #x03 0)                                                         ; UV (0, 0)
(ad #x05 0)                                                         ; XYZ2 (0, 0)
(send-tag 2 1 0 1 #xE)
(ad #x03 (logior (* 8 16) (ash (* 2 16) 16)))
(ad #x05 (logior (* 8 16) (ash (* 2 16) 16)))
(check "clut texel (3,1)" (fb 3 1) (logior #x80000000 (* 11 #x010101)))
(check "clut texel (7,0)" (fb 7 0) (logior #x80000000 (* 7 #x010101)))

;; local -> local copy and local -> host read back
(send-tag 4 1 0 1 #xE)
(ad #x50 (logior 0 (ash 1 16) (ash 0 24) (ash 512 32) (ash 1 48) (ash 0 56)))
(ad #x51 (logior 0 (ash 0 16) (ash 1 32) (ash 1 48)))
(ad #x52 (logior 8 (ash 2 32)))
(ad #x53 2)
(check "local copy" (gs-read-pixel *g* +psmct32+ 512 1 4 2) (fb 3 1))
(gs-write *g* #x50 (logior 512 (ash 1 16)))
(gs-write *g* #x51 (logior 1 (ash 1 16)))
(gs-write *g* #x52 (logior 2 (ash 1 32)))
(gs-write *g* #x53 1)
(check "read back" (gs-xfer-read *g*) (logior (fb 0 0) (ash (fb 1 0) 32)))

;; alpha test (ATST LESS 0x40, AFAIL KEEP) and depth test (Z32, GEQUAL)
(clear-fb)
(send-tag 5 1 0 1 #xE)
(ad #x4E (logior 64 (ash 0 24)))                                    ; ZBUF_1: ZBP 64 (pages), Z32
(ad #x47 (logior 1 (ash 2 1) (ash #x40 4) (ash 1 16) (ash 2 17)))  ; TEST_1
(ad #x00 6)                                                         ; PRIM: sprite
(ad #x01 #x30FFFFFF)                                                ; A 0x30 passes
(ad #x05 (logior 0 (ash 0 16) (ash 100 32)))
(send-tag 1 1 0 1 #xE)
(ad #x05 (logior (* 4 16) (ash (* 4 16) 16) (ash 100 32)))
(check "alpha pass, z written" (list (fb 0 0) (gs-read-pixel *g* +psmz32+ (* 64 32) 1 0 0)) (list #x30FFFFFF 100))
(send-tag 3 1 0 1 #xE)
(ad #x01 #x10000001)
(ad #x05 (logior 0 (ash 0 16) (ash 50 32)))
(ad #x05 (logior (* 4 16) (ash (* 4 16) 16) (ash 50 32)))
(check "depth fail keeps" (fb 1 1) #x30FFFFFF)

;;; ---- the picture -------------------------------------------------------------------------------

(gs-priv-write *g* #x0000 2 64)                                    ; PMODE: EN2
(gs-priv-write *g* #x0090 (logior 0 (ash 1 9) (ash 0 15)) 64)     ; DISPFB2: FBP 0, FBW 1, PSMCT32
(gs-priv-write *g* #x00A0 (logior (ash 3 23) (ash 255 32) (ash 31 44)) 64) ; DISPLAY2: MAGH 3, DW 255, DH 31
(check "display size" (gs-display-size *g*) (logior 64 (ash 32 16)))
(check "display pixel" (gs-display-pixel *g* 1 1) #x30FFFFFF)
;; interlaced frame mode (SMODE2 INT 1, FFMD 1): 32 frame lines, a field's rows 0 to 15 on every other
;; line, line doubled; field 0 (even) has row Y at lines 2Y and 2Y + 1, field 1 (odd) one line lower
(dotimes (y 4) (gs-write-pixel *g* +psmct32+ 0 1 2 y (+ #x01000000 y)))
(gs-priv-write *g* #x0020 3 64)                                    ; SMODE2: INT, FFMD
(check "frame mode size" (gs-display-size *g*) (logior 64 (ash 32 16)))
(check "frame mode, field 0" (list (gs-display-field *g*) (gs-display-halves *g*)) (list 0 1))
(check "field 0 lines 0-5" (loop for y below 6 collect (logand (gs-display-pixel *g* 2 y) 15)) '(0 0 1 1 2 2))
(gs-vsync *g*)                                                     ; CSR.FIELD 1
(check "frame mode, field 1" (gs-display-field *g*) 1)
(check "field 1 lines 0-5" (loop for y below 6 collect (logand (gs-display-pixel *g* 2 y) 15)) '(0 0 0 1 1 2))
(gs-priv-write *g* #x0020 1 64)                                    ; SMODE2: INT, field mode
(check "field mode: line Y reads row Y" (list (gs-display-field *g*) (gs-display-halves *g*)
                                              (logand (gs-display-pixel *g* 2 3) 15)) (list 0 0 3))
(gs-priv-write *g* #x0020 0 64)
(gs-vsync *g*)                                                     ; CSR.FIELD 0 again
(gs-vsync *g*)
(gs-priv-write *g* #x1010 (ldb (byte 32 0) (lognot (ash 1 11))) 32)   ; IMR: VSYNC unmasked
(check "vsync interrupt" (gs-interrupt-p *g*) t)
(gs-priv-write *g* #x1000 +gs-csr-vsint+ 32)
(check "vsync cleared" (gs-interrupt-p *g*) nil)
;; a quad of two Gouraud triangles (a strip) over a sprite of the same depth, Z24 and GEQUAL, as a racing game
;; draws its loading bar: the three vertices of a triangle have one depth and one colour, so each of its pixels
;; has exactly them, passes the test and is drawn. Rows 8 to 16 are looked at: 8 rows of 56 pixels are the quad's
(clear-fb)
(send-tag 6 1 0 1 #xE)
(ad #x4E (logior 64 (ash 1 24)))                                    ; ZBUF_1: ZBP 64 (pages), Z24
(ad #x47 (logior (ash 1 16) (ash 2 17)))                            ; TEST_1: ZTE, GEQUAL
(ad #x00 6)                                                         ; PRIM: sprite
(ad #x01 #x80101010)
(ad #x05 (logior 0 (ash 0 16) (ash #xFFFFFF 32)))
(ad #x05 (logior (* 64 16) (ash (* 64 16) 16) (ash #xFFFFFF 32)))
(send-tag 6 1 0 1 #xE)
(ad #x00 (logior 4 (ash 1 3)))                                      ; PRIM: triangle strip, Gouraud
(ad #x01 #x80808080)
(ad #x05 (logior (* 2 16) (ash (* 8 16) 16) (ash #xFFFFFF 32)))
(ad #x05 (logior (* 2 16) (ash (* 16 16) 16) (ash #xFFFFFF 32)))
(ad #x05 (logior (* 58 16) (ash (* 8 16) 16) (ash #xFFFFFF 32)))
(ad #x05 (logior (* 58 16) (ash (* 16 16) 16) (ash #xFFFFFF 32)))
(let ((drawn 0) (flat 0) (depth 0))
  (loop for y from 8 to 16 do
    (loop for x from 2 below 58 do
      (unless (= (fb x y) #x80101010) (incf drawn))
      (when (= (fb x y) #x80808080) (incf flat))
      (when (= (gs-read-pixel *g* +psmz24+ (* 64 32) 1 x y) #xFFFFFF) (incf depth))))
  (check "a strip at the depth under it: its 448 pixels drawn, of its one colour; the depth kept in the 9 rows"
         (list drawn flat depth) (list 448 448 504)))
;; the quad's rows are 8 to 15, as a sprite's between the same corners: its top edge's row is its own, the row
;; of its bottom edge is not
(check "the strip's rows: 8 its first, 16 not its own" (list (fb 2 7) (fb 2 8) (fb 57 8) (fb 2 15) (fb 57 15) (fb 2 16) (fb 58 8))
       (list #x80101010 #x80808080 #x80808080 #x80808080 #x80808080 #x80101010 #x80101010))
;; a flat strip: each triangle in the colour of the vertex that kicked it, though its first triangle (vertices 0
;; 1 2) and its second (1 2 3) are wound opposite ways (a game's globe of strips had every other triangle in a
;; neighbour's colour when the winding chose the vertex)
(clear-fb)
(send-tag 10 1 0 1 #xE)
(ad #x47 (ash 1 1))                                                 ; TEST_1: ATE 0, ZTE 0
(ad #x00 4)                                                         ; PRIM: triangle strip, flat
(ad #x01 #x80000010) (ad #x05 (logior (* 2 16) (ash (* 8 16) 16)))
(ad #x01 #x80000020) (ad #x05 (logior (* 2 16) (ash (* 16 16) 16)))
(ad #x01 #x80000030) (ad #x05 (logior (* 58 16) (ash (* 8 16) 16)))
(ad #x01 #x80000040) (ad #x05 (logior (* 58 16) (ash (* 16 16) 16)))
(check "a flat strip: each triangle its last vertex's colour, both windings" (list (fb 10 9) (fb 50 15))
       (list #x80000030 #x80000040))
;; an ST of all exponent bits is a number on the PS2, past the texture's range: S's positive, T's negative,
;; and CLAMP's clamp takes them to the last column and the first row
(dotimes (y 2) (dotimes (x 2) (gs-write-pixel *g* +psmct32+ 512 1 x y (+ #x80112233 (* 16 x) (* 256 y)))))
(clear-fb)
(send-tag 9 1 0 1 #xE)
(ad #x06 (logior 512 (ash 1 14) (ash +psmct32+ 20) (ash 1 26) (ash 1 30) (ash 1 34) (ash 1 35)))  ; TEX0_1: 2 x 2, decal
(ad #x08 (logior 1 (ash 1 2)))                                      ; CLAMP_1: clamp both
(ad #x00 (logior 6 (ash 1 4)))                                      ; PRIM: sprite, TME, STQ
(ad #x01 (ash #x3F800000 32))                                       ; RGBAQ: Q 1
(ad #x02 (logior #x7FC00000 (ash #xFF800000 32)))                   ; ST
(ad #x05 0)
(ad #x02 (logior #x7FC00000 (ash #xFF800000 32)))
(ad #x05 (logior (* 4 16) (ash (* 4 16) 16)))
(ad #x00 0)
(check "a sprite of ST past range (all exponent bits): clamped to texel (1, 0) at each pixel" (list (fb 0 0) (fb 3 3))
       (list #x80112243 #x80112243))
;; and a Q of all exponent bits: S / Q next to 0, texel (0, 0)
(clear-fb)
(send-tag 6 1 0 1 #xE)
(ad #x00 (logior 6 (ash 1 4)))
(ad #x01 (ash #x7F800000 32))                                       ; RGBAQ: Q past range
(ad #x02 (logior #x3F800000 (ash #x3F800000 32)))                   ; ST: 1, 1
(ad #x05 0)
(ad #x05 (logior (* 4 16) (ash (* 4 16) 16)))
(ad #x00 0)
(check "a sprite of Q past range: texel (0, 0)" (fb 2 2) #x80112233)
(format t "draws ~D pixels ~D~%" (gsm-draws *g*) (gsm-pixels *g*))

;;; ---- page, format, texel, bounds and conflict helpers ------------------------------------

(check "gs-page-h" (list (gs-page-h +psmct32+) (gs-page-h +psmct16+) (gs-page-h +psmt4+)) (list 32 64 128))
(check "gs-absdiff" (list (gs-absdiff 3 10) (gs-absdiff 10 3)) (list 7 7))
(check "gs-psm-of"
       (list (gs-psm-of (texfmt-code a8b8g8r8) (gfx-code texture-layout gs-swizzle))
             (gs-psm-of (texfmt-code a1b5g5r5) (gfx-code texture-layout gs-swizzle-s))
             (gs-psm-of (texfmt-code d16) (gfx-code texture-layout linear)))
       (list #x00 #x0A #x3F))
(check "gs-compare-code"
       (list (gs-compare-code (gfx-code compare-op greater-or-equal) 1)
             (gs-compare-code (gfx-code compare-op less) 0))
       (list 2 2))
(check "gs-wrap-code" (gs-wrap-code (gfx-code address-mode region-clamp)) 2)
(check "gs-written-bits"
       (list (gs-written-bits +psmct32+ #x000000FF) (gs-written-bits +psmt8+ #xF0))
       (list #xFFFFFF00 #x0F0F0F0F))
(check "gs-clamp-texel" (list (gs-clamp-texel -2 8 1 0 0) (gs-clamp-texel -2 8 0 0 0)) (list 0 -1))
(check "gs-texel-wrap" (gs-texel-wrap -1 8 0 0 0) 7)
(check "gs-texel-floor16" (gs-texel-floor16 2000000000.0) 1073741824)
(let ((c (make-array 2 :element-type '(signed-byte 32) :initial-element 0)))
  (gs-texel-set c 24 1 8 0 0 0)
  (check "gs-texel-set" (list (aref c 0) (aref c 1)) (list 1 2)))
(let ((pages (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
      (pl (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)))
  (let ((n (gs-page-mark pages pl 0 0 2 +psmct32+ 0 0 127 31)))
    (check "gs-page-mark count" n 2)
    (check "gs-page-mark pages" (list (aref pages 0) (aref pages 1) (aref pages 2)) (list 1 1 0))
    (gs-pages-clear pages pl n)
    (check "gs-pages-clear" (list (aref pages 0) (aref pages 1)) (list 0 0)))
  (gs-pages-of pages 0 2 +psmct32+ 0 0 127 31 3)
  (check "gs-pages-of" (list (aref pages 0) (aref pages 1) (aref pages 2)) (list 3 3 0)))
(let ((g (make-gfx))
      (box (make-array 4 :element-type '(signed-byte 32) :initial-element 0)))
  (setf (gfx-ref g immediate 0 x) 16 (gfx-ref g immediate 0 y) 32
        (gfx-ref g immediate 1 x) 160 (gfx-ref g immediate 1 y) 96)
  (check "gs-prim-box" (gs-prim-box g box (gfx-code topology rectangle-list) 0 0 639 447) 1)
  (check "gs-prim-box coords" (list (aref box 0) (aref box 1) (aref box 2) (aref box 3)) (list 1 2 10 6)))
(let ((bp (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
      (bz (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
      (bt (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)))
  (check "gs-band-pages-meet-p no" (gs-band-pages-meet-p bp bz bt 0 1 +psmct32+ 32 +psmz32+ 1 0 0 1 +psmct32+ 0 0 0 0 0 0 63 31) 0)
  (check "gs-band-pages-meet-p yes" (gs-band-pages-meet-p bp bz bt 0 1 +psmct32+ 0 +psmz32+ 1 0 0 1 +psmct32+ 0 0 0 0 0 0 63 31) 1))
(check "gs-span-alone-p"
       (list (gs-span-alone-p 1 +psmct32+ 0 0 63 31) (gs-span-alone-p 1 +psmct32+ 0 0 64 31))
       (list t nil))
(check "gs-xfer-alone-p"
       (list (gs-xfer-alone-p (ash 1 48) 0 (logior 64 (ash 32 32)))
             (gs-xfer-alone-p (ash 1 48) 0 (logior 65 (ash 32 32))))
       (list t nil))
