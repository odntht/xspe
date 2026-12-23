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
;; ---- a sprite whose texture is the buffer it draws into: each texel as it was before the sprite, wherever it lies
;; from the pixel it is read for (a game blurs a picture so); a second sprite reads what the first wrote. The
;; buffer's pixel (X, Y) is #x80000000 + 256 Y + X at first
(defun own-sprite (x0 y0 x1 y1 du dv &optional (page 0) (abe 0) (z 0) (clamp (logior 1 (ash 1 2))))
  "a sprite over X0..X1, Y0..Y1 of page 0, decal, its texel (X + DU, Y + DV) of the same page, or of PAGE; ABE: blended; its depth Z; CLAMP_1"
  (send-tag 7 1 0 1 #xE)
  (ad #x06 (logior (* 32 page) (ash 1 14) (ash +psmct32+ 20) (ash 6 26) (ash 5 30) (ash 1 34) (ash 1 35)))   ; TEX0_1: 64 x 32
  (ad #x08 clamp)                                                   ; clamp both, when not given
  (ad #x00 (logior 6 (ash 1 4) (ash abe 6) (ash 1 8)))              ; PRIM: sprite, TME, ABE, FST
  (flet ((uv (x y) (ad #x03 (logior (* 16 (+ x du)) (ash (* 16 (+ y dv)) 16)))) (xy (x y) (ad #x05 (logior (* 16 x) (ash (* 16 y) 16) (ash z 32)))))
    (uv x0 y0) (xy x0 y0) (uv x1 y1) (xy x1 y1)))
(defun number-fb () (dotimes (y 64) (dotimes (x 64) (gs-write-pixel *g* +psmct32+ 0 1 x y (+ #x80000000 (* 256 y) x)))))
(defun fb-moved-p (du dv)
  "is each pixel of 8..23, 8..23 the first buffer's (X + DU, Y + DV)?"
  (loop for y from 8 below 24 always (loop for x from 8 below 24 always (= (fb x y) (+ #x80000000 (* 256 (+ y dv)) x du)))))
(send-tag 2 1 0 1 #xE)
(ad #x47 (ash 1 1))                                                 ; TEST_1: ATE 0, ZTE 0
(ad #x14 0)                                                         ; TEX1_1: nearest
(check "a sprite of its own buffer's texels, from above, below, left and right: those from before it"
       (loop for (du dv) in '((0 -3) (0 3) (-3 0) (3 0) (-2 -5))
             collect (progn (number-fb) (own-sprite 8 8 24 24 du dv) (fb-moved-p du dv)))
       '(t t t t t))
(own-sprite 8 8 24 24 0 0)
(own-sprite 8 8 24 24 1 0)
(check "the next sprite reads what the one before wrote" (list (fb 8 8) (fb 22 8) (fb 23 8))
       (list (+ #x80000000 (* 256 3) 7) (+ #x80000000 (* 256 3) 21) (+ #x80000000 (* 256 8) 24)))
;; a region clamp whose MINV (104) is above its MAXV (0) gives row 104 for every row: row 8 of page 3, the target here
(let ((frame (aref (gsm-reg *g*) #x4C)))
  (dotimes (y 32) (dotimes (x 64) (gs-write-pixel *g* +psmct32+ 96 1 x y (+ #x80000000 (* 256 y) x))))
  (send-tag 1 1 0 1 #xE)
  (ad #x4C (logior 3 (ash 1 16)))                                   ; FRAME_1: page 3, 64 wide
  (own-sprite 0 0 16 16 1 0 0 0 0 (logior 1 (ash 2 2) (ash 104 24)))
  (check "its target reached only by a region clamp's MIN above its MAX"
         (loop for y in '(7 8 9 15) collect (gs-read-pixel *g* +psmct32+ 96 1 3 y)) (list #x80000804 #x80000804 #x80000804 #x80000804))
  (send-tag 1 1 0 1 #xE)
  (ad #x4C frame))
;; FRAME and ZBUF in one page: a pixel reads the colour and the depth that pixels before it left there, with a texture
;; in that page as with one elsewhere (page 8, which holds page 0 as it was). Pixel (X, Y)'s depth is the word of the
;; colour of (X + 32, Y + 16), so the sprite spans both
(let ((zbuf (aref (gsm-reg *g*) #x4E)) (alpha (aref (gsm-reg *g*) #x42)))
  (flet ((drawn (page)
           (number-fb)
           (replace (gsm-mem *g*) (gsm-mem *g*) :start1 (* 8 2048) :start2 0 :end2 2048)
           (own-sprite 8 8 60 31 -2 -5 page 1 #x90000000)
           (subseq (gsm-mem *g*) 0 2048)))
    (send-tag 3 1 0 1 #xE)
    (ad #x4E 0) (ad #x47 (logior (ash 1 16) (ash 2 17)))             ; ZBUF_1: page 0, PSMZ32; TEST_1: ZTE, GEQUAL
    (ad #x42 (logior 0 (ash 1 2) (ash 2 4) (ash 1 6) (ash #x40 32))) ; ALPHA_1: half the source, half the target
    (let ((own (drawn 0)) (far (drawn 8)))
      (check "its own texels with FRAME and ZBUF in one page: what a texture elsewhere gives" (mismatch own far) nil)))
  (send-tag 3 1 0 1 #xE)
  (ad #x4E zbuf) (ad #x42 alpha) (ad #x47 (ash 1 1)))
;; ---- host to local IMAGE transfers: gs-hwreg & gs-hwreg-bulk parity across formats, odd widths, unaligned & 2048 wrap
(let ((ea #x100000))
  (dotimes (i 256)
    (mem-write 64 (+ ea (ash i 3)) (wrap 64 (* (+ i 1) #x9E3779B97F4A7C15)) :le))
  (dolist (case-spec (list (list +psmct32+ 0 0 16 4)
                           (list +psmct32+ 3 5 13 5)
                           (list +psmct32+ 2045 2046 7 4)
                           (list +psmz32+ 2 1 10 3)
                           (list +psmct24+ 0 0 12 4)
                           (list +psmct24+ 1 2 7 3)
                           (list +psmct16+ 0 0 24 4)
                           (list +psmct16+ 2 3 13 5)
                           (list +psmct16s+ 4 1 16 4)
                           (list +psmt8+ 0 0 32 4)
                           (list +psmt8+ 3 2 19 5)
                           (list +psmt8+ 2044 2046 11 4)
                           (list +psmt4+ 0 0 48 4)
                           (list +psmt4+ 5 3 23 5)
                           (list +psmt8h+ 0 0 16 4)
                           (list +psmt4hl+ 0 0 16 4)
                           (list +psmt4hh+ 0 0 16 4)))
    (let* ((psm (first case-spec)) (dx (second case-spec)) (dy (third case-spec))
           (w (fourth case-spec)) (h (fifth case-spec))
           (bits (gs-psm-bits psm))
           (nwords (floor (+ (* w h bits) 63) 64))
           (g1 (make-gsm)) (g2 (make-gsm)) (f2 (make-gif))
           (bb (logior (ash 64 32) (ash 2 48) (ash psm 56)))
           (pos (logior (ash dx 32) (ash dy 48)))
           (reg (logior w (ash h 32))))
      (gs-reset g1) (gs-reset g2) (gif-reset f2)
      ;; Path 1: word-by-word gs-hwreg
      (gs-write g1 #x50 bb) (gs-write g1 #x51 pos) (gs-write g1 #x52 reg) (gs-write g1 #x53 0)
      (dotimes (i (+ nwords 2)) (gs-hwreg g1 (mem-read 64 (+ ea (ash i 3)) :le)))
      ;; Path 2: bulk gs-hwreg-bulk (and gif-image-bulk when even words)
      (gs-write g2 #x50 bb) (gs-write g2 #x51 pos) (gs-write g2 #x52 reg) (gs-write g2 #x53 0)
      (gs-hwreg-bulk g2 ea (+ nwords 2))
      (let ((ok (and (= (gsm-xfer-dir g1) 3) (= (gsm-xfer-dir g2) 3))))
        (dotimes (y h)
          (dotimes (x w)
            (let ((px (logand (+ dx x) 2047)) (py (logand (+ dy y) 2047)))
              (unless (= (gs-read-pixel g1 psm 64 2 px py) (gs-read-pixel g2 psm 64 2 px py))
                (setq ok nil)))))
        (check (format nil "gs-hwreg-bulk sw parity psm ~2,'0X (~Dx~D at ~D,~D)" psm w h dx dy) ok t))
      ;; Verify xfer-there=1 completion & final (x,y) parity on partial + full transfers
      (gs-reset g1) (gs-reset g2)
      (gs-write g1 #x50 bb) (gs-write g1 #x51 pos) (gs-write g1 #x52 reg) (gs-write g1 #x53 0)
      (gs-write g2 #x50 bb) (gs-write g2 #x51 pos) (gs-write g2 #x52 reg) (gs-write g2 #x53 0)
      (setf (gsm-xfer-there g1) 1 (gsm-xfer-there g2) 1)
      (let ((half (max 1 (ash nwords -1))))
        (dotimes (i half) (gs-hwreg g1 (mem-read 64 (+ ea (ash i 3)) :le)))
        (gs-hwreg-bulk g2 ea half)
        (check (format nil "gs-hwreg-bulk xfer-there=1 partial psm ~2,'0X" psm)
               (list (gsm-xfer-dir g2) (isa.gs::gsm-xfer-x g2) (isa.gs::gsm-xfer-y g2))
               (list (gsm-xfer-dir g1) (isa.gs::gsm-xfer-x g1) (isa.gs::gsm-xfer-y g1)))
        (dotimes (i (+ (- nwords half) 2)) (gs-hwreg g1 (mem-read 64 (+ ea (ash (+ half i) 3)) :le)))
        (gs-hwreg-bulk g2 (+ ea (ash half 3)) (+ (- nwords half) 2))
        (check (format nil "gs-hwreg-bulk xfer-there=1 done psm ~2,'0X" psm)
               (list (gsm-xfer-dir g1) (gsm-xfer-dir g2)) '(3 3))))))
;; Verify 24-bit local->host read back (cross-word 64-bit packing with zero 128-bit accumulator)
(dotimes (x 4) (gs-write-pixel *g* +psmct24+ 512 1 x 0 (+ #x112233 (* x #x010203))))
(gs-write *g* #x50 (logior 512 (ash 1 16) (ash +psmct24+ 24)))
(gs-write *g* #x51 0)
(gs-write *g* #x52 (logior 4 (ash 1 32)))
(gs-write *g* #x53 1)
(check "read back psmct24 cross-word"
       (list (gs-xfer-read *g*) (gs-xfer-read *g*) (gsm-xfer-dir *g*))
       (list (logior #x112233 (ash #x122436 24) (ash (logand #x132639 #xFFFF) 48))
             (logior (ash #x132639 -16) (ash #x14283C 8))
             3))
(format t "draws ~D pixels ~D~%" (gsm-draws *g*) (gsm-pixels *g*))

;; a triangle's colour and depth are the exact quotients of its planes, rounded down. At each of these pixels a single
;; float missed the colour by one step, or a double the depth; the values are worked out apart, in fractions (the
;; first one's R, G, B, A: 11841/107, 59, 18865/107, 12759/107; the last depth is 0.0000001 under the next number).
;; The scissor leaves the one pixel: X Y in sixteenths, Z, the colour, of each vertex
(gs-write *g* #x1A 1) (gs-write *g* #x18 0) (gs-write *g* #x46 1) (gs-write *g* #x4A 0) (gs-write *g* #x45 0) (gs-write *g* #x22 0)
(gs-write *g* #x4C (ash 8 16)) (gs-write *g* #x4E 128)                 ; FRAME PSMCT32, 512 wide; ZBUF PSMZ32 behind it
(gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))                      ; TEST: ZTE, ALWAYS
(loop for (label x y color depth . vertices) in
      '(("R, 24 pixels" 15 13 #x77B03B6E nil (93 299 0 #x6FEED5E9) (317 297 0 #x3A750F12) (184 24 0 #xDDF33BCB))
        ("B and A, 24 pixels" 9 8 #x2CBEB6A7 nil (153 7 0 #xBD403CBA) (36 188 0 #x38D6DA05) (179 115 0 #x20BEB2DC))
        ("R, 21 pixels" 14 12 #xB173C78C nil (18 291 0 #x7DF0EF6C) (313 147 0 #xC83FB799) (93 345 0 #x9A91D299))
        ("depth, 290 pixels" 255 374 nil #xC355717E (1307 5266 #xDD4F6906 0) (5929 7869 #xE6F87300 0) (5838 4707 #x71A223A8 0))
        ("depth, 512 pixels" 402 197 nil #x89302276 (7340 8189 #x7E163635 0) (7504 3 #x6D609BAF 0) (2394 3576 #xDF746A2D 0)))
      do (gs-write *g* #x40 (logior x (ash x 16) (ash y 32) (ash y 48)))
         (gs-write *g* #x00 (logior 3 (ash 1 3)))                       ; PRIM: triangle, Gouraud
         (loop for (vx vy z c) in vertices do (gs-write *g* #x01 c) (gs-write *g* #x05 (logior vx (ash vy 16) (ash z 32))))
         (check (format nil "exact ~A" label)
                (if color (gs-read-pixel *g* +psmct32+ 0 8 x y) (gs-read-pixel *g* +psmz32+ (* 128 32) 8 x y)) (or color depth)))

;; U and V are the exact quotients too. Drawn texel for pixel from U V 0, a single float put the pixel 13 of a sprite 22
;; wide on texel 12, and so in 847 of the widths 1 to 1000; and in a triangle likewise. The texture's texel (X, Y) is
;; X + 256 Y. Of each: the pixels drawn, those that show another texel than the one the last column names
(gs-write *g* #x47 0) (gs-write *g* #x4E (ash 1 32)) (gs-write *g* #x40 (logior (ash 511 16) (ash 511 48))) (gs-write *g* #x14 0) (gs-write *g* #x08 0)
(gs-write *g* #x06 (logior (* 32 60) (ash 1 14) (ash +psmct32+ 20) (ash 6 26) (ash 5 30) (ash 1 34) (ash 1 35)))      ; TEX0: 64 x 32, decal
(dotimes (y 32) (dotimes (x 64) (setf (aref (gsm-mem *g*) (texfmt-gs-addr32 (* 32 60) 1 x y 0)) (logior x (ash y 8)))))
(loop for (label prim drawn texel . vertices) in
      '(("sprite, 22 wide" 6 176 (+ x (* 256 y)) (0 0 0 0) (352 128 352 128))
        ("sprite, 23 wide" 6 184 (+ x (* 256 y)) (0 0 0 0) (368 128 368 128))
        ("sprite, 29 high" 6 232 (+ x (* 256 y)) (0 0 0 0) (128 464 128 464))
        ("sprite, 37 wide, its corners the other way" 6 296 (+ x (* 256 y)) (592 128 592 128) (0 0 0 0))
        ("sprite, 23 wide, from right to left" 6 184 (+ (- 23 x) (* 256 y)) (0 0 368 0) (368 128 0 128))
        ("sprite, 3 texels on 4 pixels, 44 wide" 6 352 (+ (floor (* 3 x) 4) (* 256 y)) (0 0 0 0) (704 128 528 128))
        ("triangle, half of 22 x 22" 3 253 (+ x (* 256 y)) (0 0 0 0) (352 0 352 0) (0 352 0 352))
        ("triangle, half of 37 x 29" 3 569 (+ x (* 256 y)) (0 0 0 0) (592 0 592 0) (0 464 0 464)))
      do (dotimes (y 64) (dotimes (x 64) (setf (aref (gsm-mem *g*) (texfmt-gs-addr32 0 8 x y 0)) #xFFFFFFFF)))
         (gs-write *g* #x00 (logior prim (ash 1 4) (ash 1 8)))          ; PRIM: textured, by U and V
         (loop for (vx vy u v) in vertices do (gs-write *g* #x03 (logior u (ash v 16))) (gs-write *g* #x05 (logior vx (ash vy 16))))
         (let ((n 0) (other 0) (want (eval `(lambda (x y) (declare (ignorable x y)) ,texel))))
           (dotimes (y 64)
             (dotimes (x 64)
               (let ((got (gs-read-pixel *g* +psmct32+ 0 8 x y)))
                 (unless (= got #xFFFFFFFF) (incf n) (unless (= got (funcall want x y)) (incf other))))))
           (check (format nil "texels of a ~A" label) (list n other) (list drawn 0))))
