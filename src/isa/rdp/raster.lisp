;;;; raster.lisp - the rasteriser: edge walker, coverage, spans, triangles, rectangles, fill and copy.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/rdp/rdp_raster.c ("Per-primitive context", "Edge
;;;; walker", "Primitives"), translated at native resolution (its scale
;;;; 1: what lands in RDRAM; its surfaces, threads and GPU spans are not
;;;; the picture's). Triangles arrive set up by the RSP as edges: H (major,
;;;; YH..YL), M (YH..YM) and L (YM..YL), each an x and an x-per-row slope in
;;;; s15.16, Y in s11.2; XH and XM at the row of YH, XL at YM. Attributes
;;;; (shade RGBA, texture S T W, Z) are a value at the major edge on the
;;;; first row and d/dx, d/de (along the edge) and d/dy. Rectangles are the
;;;; same with vertical edges. The hardware's steps, as software sees them:
;;;;
;;;;   - the edges are walked a quarter row at a time; each quarter row
;;;;     gives two edge places in eighths of a pixel, clamped to the
;;;;     scissor, with the chip's bit tests (absurd slopes wrap as they do);
;;;;     a row's four give the span and a coverage mask for each pixel;
;;;;   - coverage: eight samples a pixel, two each quarter row, at x 0 and
;;;;     1/2 on the first and third, 1/4 and 3/4 on the second and fourth;
;;;;     with antialiasing off the top-left sample alone decides;
;;;;   - attributes at the pixel's corner, or for a partly covered pixel at
;;;;     its first covered sample (pixel.lisp, CORRECT-ATTRIBUTES);
;;;;   - fill mode writes the fill register to every pixel of the span, copy
;;;;     mode texels four pixels a step.
;;;;
;;;; A span past the end of its row goes on into the rows below (the image
;;;; is one run of memory): [AETHER64]'s draw_row splits it among its
;;;; threads; one thread draws it whole, as here.
;;;;
;;;; LLE (grep ';; LLE:'):
;;;;   - fill-mode triangles into a 32-bit image, whose spans the console
;;;;     writes from a queue of byte masks (FILL-SPAN-QUEUED): measured on
;;;;     snapper64's captures only; HLE fills every pixel of the span.
;;;;   - a fill rectangle drawn in a window of its cycles (the tail,
;;;;     exec.lisp): WINDOW-ROW.
;;;;   - a triangle without shade whose combiner takes shade: every shade
;;;;     word reads as the command's first ([AETHER64] commit ace421b,
;;;;     snapper64 "Undefined Shade") is in both modes: it costs nothing.

(in-package :isa.rdp)

;;; ---- the primitive's context (ctx_init) -------------------------------------------------------

(defmacro rgb-in (slot sel)
  "the bank colour of selector SEL of the colour combiner's input SLOT (0 A, 1 B, 2 C, 3 D)"
  `(let ((x ,sel))
     (cond ((<= x 5) x)
           ((= ,slot 0) (case x (6 +cc-one+) (7 +cc-noise+) (t +cc-zero+)))
           ((= ,slot 1) (case x (6 +cc-key-center+) (7 +cc-k4+) (t +cc-zero+)))
           ((= ,slot 2) (case x (6 +cc-key-scale+) (7 +cc-combined-a+) (8 +cc-tex0-a+) (9 +cc-tex1-a+)
                          (10 +cc-prim-a+) (11 +cc-shade-a+) (12 +cc-env-a+) (13 +cc-lod-frac+)
                          (14 +cc-prim-lod-frac+) (15 +cc-k5+) (t +cc-zero+)))
           (t (if (= x 6) +cc-one+ +cc-zero+)))))

(defmacro alpha-in (slot sel)
  "the bank colour (its alpha read) of selector SEL of the alpha combiner's input SLOT; C has
   its own table: 0 the LOD fraction, 6 the primitive's"
  `(let ((x ,sel))
     (if (= ,slot 2)
         (case x (0 +cc-lod-frac+) (6 +cc-prim-lod-frac+) (7 +cc-zero+) (t x))
         (case x (6 +cc-one+) (7 +cc-zero+) (t x)))))

(defun px-init (rdp tile seq)
  "the primitive's context from the render state: TILE its first tile, SEQ its command number"
  (declare (type rdp rdp) (type u8 tile) (type u32 seq))
  (let* ((px (rdp-px rdp)) (cm (rdp-combine rdp)) (om (rdp-other-modes rdp))
         (mux (px-mux px)) (cc (px-cc px)) (bl (px-bl px)) (cycle (ldb (byte 2 52) om)))
    (setf (px-cycle px) cycle (px-tile px) tile (px-seq px) seq)
    ;; the combiner's selectors: cycle 0's at 0-7, cycle 1's at 8-15
    (setf (aref mux 0) (rgb-in 0 (ldb (byte 4 52) cm)) (aref mux 1) (rgb-in 1 (ldb (byte 4 28) cm))
          (aref mux 2) (rgb-in 2 (ldb (byte 5 47) cm)) (aref mux 3) (rgb-in 3 (ldb (byte 3 15) cm))
          (aref mux 4) (alpha-in 0 (ldb (byte 3 44) cm)) (aref mux 5) (alpha-in 1 (ldb (byte 3 12) cm))
          (aref mux 6) (alpha-in 2 (ldb (byte 3 41) cm)) (aref mux 7) (alpha-in 3 (ldb (byte 3 9) cm))
          (aref mux 8) (rgb-in 0 (ldb (byte 4 37) cm)) (aref mux 9) (rgb-in 1 (ldb (byte 4 24) cm))
          (aref mux 10) (rgb-in 2 (ldb (byte 5 32) cm)) (aref mux 11) (rgb-in 3 (ldb (byte 3 6) cm))
          (aref mux 12) (alpha-in 0 (ldb (byte 3 21) cm)) (aref mux 13) (alpha-in 1 (ldb (byte 3 3) cm))
          (aref mux 14) (alpha-in 2 (ldb (byte 3 18) cm)) (aref mux 15) (alpha-in 3 (ldb (byte 3 0) cm)))
    (dotimes (k 2)
      (setf (aref (px-blm px) (* 4 k)) (ldb (byte 2 (- 30 (* 2 k))) om)
            (aref (px-blm px) (+ (* 4 k) 1)) (ldb (byte 2 (- 26 (* 2 k))) om)
            (aref (px-blm px) (+ (* 4 k) 2)) (ldb (byte 2 (- 22 (* 2 k))) om)
            (aref (px-blm px) (+ (* 4 k) 3)) (ldb (byte 2 (- 18 (* 2 k))) om)))
    (setf (px-persp px) (ldb (byte 1 51) om) (px-force-blend px) (ldb (byte 1 14) om)
          (px-alpha-cmp px) (ldb (byte 1 0) om) (px-dither-alpha px) (ldb (byte 1 1) om)
          (px-alpha-cvg px) (ldb (byte 1 13) om) (px-cvg-x-alpha px) (ldb (byte 1 12) om)
          (px-antialias px) (ldb (byte 1 3) om) (px-color-on-cvg px) (ldb (byte 1 7) om)
          (px-image-read px) (ldb (byte 1 6) om) (px-key px) (ldb (byte 1 40) om)
          (px-cvg-dest px) (ldb (byte 2 8) om) (px-rgb-dither px) (ldb (byte 2 38) om)
          (px-alpha-dither px) (ldb (byte 2 36) om) (px-z-cmp px) (ldb (byte 1 4) om)
          (px-z-upd px) (ldb (byte 1 5) om) (px-z-prim px) (ldb (byte 1 2) om) (px-z-mode px) (ldb (byte 2 10) om))
    (let ((last (if (= cycle +cycle-2+) 4 0)))
      (setf (px-partial-reject px) (bool (and (= (aref (px-blm px) (+ last 1)) 0) (= (aref (px-blm px) (+ last 3)) 0)))))
    (setf (px-fb-addr px) (rdp-ci-addr rdp) (px-fb-width px) (rdp-ci-width rdp) (px-fb-size px) (rdp-ci-size rdp)
          (px-fb-format px) (rdp-ci-format rdp) (px-z-addr px) (rdp-z-image rdp)
          (px-clip-xh px) (rdp-scissor-xh rdp) (px-clip-yh px) (rdp-scissor-yh rdp)
          (px-clip-xl px) (rdp-scissor-xl rdp) (px-clip-yl px) (rdp-scissor-yl rdp))
    ;; the colour banks' inputs fixed for the primitive
    (dotimes (k (* 4 +cc-colours+)) (setf (aref cc k) 0))
    (set-colour-u32 cc (* 4 +cc-prim+) (rdp-prim rdp))
    (set-colour-u32 cc (* 4 +cc-env+) (rdp-env rdp))
    (splat cc (* 4 +cc-one+) #x100)
    (let ((kc (rdp-key-center rdp)) (ks (rdp-key-scale rdp)) (kv (rdp-convert rdp)))
      (set-colour cc (* 4 +cc-key-center+) (aref kc 0) (aref kc 1) (aref kc 2) 0)
      (set-colour cc (* 4 +cc-key-scale+) (aref ks 0) (aref ks 1) (aref ks 2) 0)
      (splat cc (* 4 +cc-k4+) (aref kv 4))
      (splat cc (* 4 +cc-k5+) (aref kv 5)))
    (splat cc (* 4 +cc-prim-a+) (ldb (byte 8 0) (rdp-prim rdp)))
    (splat cc (* 4 +cc-env-a+) (ldb (byte 8 0) (rdp-env rdp)))
    (splat cc (* 4 +cc-prim-lod-frac+) (rdp-prim-lod-frac rdp))
    (dotimes (k 24) (setf (aref bl k) 0))
    (set-colour-u32 bl (* 4 +bl-blend+) (rdp-blend rdp))
    (set-colour-u32 bl (* 4 +bl-fog+) (rdp-fog rdp))
    (setf (px-win-on px) 0)
    (px-gaps rdp)
    nil))

(defun px-gaps (rdp)
  "the gaps (state.lisp) the primitive's modes meet, counted once for the primitive"
  (declare (type rdp rdp))
  (let* ((px (rdp-px rdp)) (mux (px-mux px)) (cycle (px-cycle px)) (om (rdp-other-modes rdp))
         (first (if (= cycle +cycle-2+) 0 8)) (noise nil) (lod nil))
    (when (= (px-fb-size px) +siz-4+) (rdp-gap rdp +gap-image4+))
    (when (and (= cycle +cycle-copy+) (= (px-fb-size px) +siz-32+)) (rdp-gap rdp +gap-copy32+))
    ;; copy mode's alpha compare also takes a random threshold with the dithered alpha
    ;; ([N64BREW] "Reality Display Processor/Pipeline", the copy pipeline)
    (when (and (<= cycle +cycle-copy+) (on (px-alpha-cmp px)) (on (px-dither-alpha px)))
      (setq noise t))
    (when (<= cycle +cycle-2+)
      (loop for k from first below 16 do
        (let ((m (aref mux k)))
          (when (= m +cc-noise+) (setq noise t))
          (when (= m +cc-lod-frac+) (setq lod t))))
      (when (or (= (px-rgb-dither px) 2) (= (px-alpha-dither px) 2)) (setq noise t))
      (when (or lod (/= (ldb (byte 3 48) om) 0)) (rdp-gap rdp +gap-lod+)))
    (setf (px-noisy px) (bool noise))
    (when noise (rdp-gap rdp +gap-noise+))
    nil))

;;; ---- the edge walker ------------------------------------------------------------------------

(defun edge-x (rdp x)
  "an edge's place in eighths of a pixel (quarters, the lowest bit 'and a bit more'), clamped to
   the scissor; PX-UNDER and PX-OVER say it was clamped. X is s11.16 in a 32-bit register; the
   comparisons look at its bits as the chip does"
  (declare (type rdp rdp) (type s64 x))
  (let* ((px (rdp-px rdp)) (v (wrap 32 x))
         (sticky (bool (/= (logand (ash v -1) #x1FFF) 0)))
         (near (logior (logand (ash v -13) #x1FFE) sticky))
         (lo (ash (px-clip-xh px) 1)) (hi (ash (px-clip-xl px) 1))
         (under (or (logbitp 27 v) (and (< near lo) (not (logbitp 26 v))))))
    (declare (type u32 near))
    (setq near (if under lo (logior (logand (ash v -13) #x3FFE) sticky)))
    (let ((over (or (logbitp 13 near) (>= (logand near #x1FFF) hi))))
      (when over (setq near hi))
      (setf (px-under px) (bool under) (px-over px) (bool over))
      (logand near #x1FFF))))

(defmacro left-cvg (x fmask) `(logand (ash #xF (- (ash (+ (logand ,x 7) 1) -1))) ,fmask))
(defmacro right-cvg (x fmask) `(logand (ash #xF0 (- (ash (+ (logand ,x 7) 1) -1))) ,fmask))

(defun span-coverage (rdp lo hi)
  "the coverage masks of pixels LO..HI of the span into PX-CVGBUF"
  (declare (type rdp rdp) (type s32 lo hi))
  (let* ((px (rdp-px rdp)) (buf (px-cvgbuf px)) (flip (on (px-flip px))))
    (loop for k from lo to hi do (setf (aref buf (- k lo)) #xFF))
    (dotimes (i 4)
      (let* ((fmask (if (logbitp 0 i) 5 #xA)) (shift (if (< i 2) 4 0))
             (clear (logand (lognot (ash fmask shift)) #xFF)))
        (if (on (aref (px-sp-invalid px) i))
            (loop for k from lo to hi do (setf (aref buf (- k lo)) (logand (aref buf (- k lo)) clear)))
            (let* ((left (if flip (aref (px-sp-major px) i) (aref (px-sp-minor px) i)))
                   (right (if flip (aref (px-sp-minor px) i) (aref (px-sp-major px) i)))
                   (li (ash left -3)) (ri (ash right -3)))
              (loop for k from lo to (min li hi) do (setf (aref buf (- k lo)) (logand (aref buf (- k lo)) clear)))
              (loop for k from (max ri lo) to hi do (setf (aref buf (- k lo)) (logand (aref buf (- k lo)) clear)))
              (cond ((> ri li)
                     (when (and (>= li lo) (<= li hi))
                       (setf (aref buf (- li lo)) (logior (aref buf (- li lo)) (ash (left-cvg left fmask) shift))))
                     (when (and (>= ri lo) (<= ri hi))
                       (setf (aref buf (- ri lo)) (logior (aref buf (- ri lo)) (ash (right-cvg right fmask) shift)))))
                    ((and (= ri li) (>= li lo) (<= li hi))
                     (setf (aref buf (- li lo))
                           (logior (aref buf (- li lo))
                                   (ash (logand (left-cvg left fmask) (right-cvg right fmask)) shift)))))))))
    nil))

;;; ---- fill-mode triangles (LLE) ----------------------------------------------------------------
;;; A span of a fill-mode triangle as the RDP writes it ([AETHER64]
;;; fill_span_queued, measured against snapper64's captures): from its
;;; right end leftwards in slots of eight 64-bit words, the bytes of each
;;; slot from a "line" of masks. The slots: floor(n / 8) + 1, n the span's
;;; words. The lines, computed as if the span ran the other way, from byte
;;; S = 4 rx + 3 to E = 4 (2 rx - lx): nE = word(E) - word(S) + 1 words in
;;; floor(nE / 8) + 1 lines, line 0 from byte S & 7, the last to E & 7. The
;;; lines wait in a queue of three, the oldest lost when a fourth comes;
;;; each slot writes the line it takes. Words left of word(lx) are never
;;; written. At the triangle's end the oldest line left goes out over the
;;; last span.

(defmacro fill-queued-p (px)
  "spans go through the queue: fill-mode triangles (right-major; rectangles are left-major)
   into a 32-bit image"
  ;; LLE: the console's queue of byte masks, measured on snapper64's captures only
  `(build-case (:hle nil)
               (t (and (= (px-cycle ,px) +cycle-fill+) (= (px-fb-size ,px) +siz-32+) (not (on (px-flip ,px)))))))

(defun fill-word (rdp row wd m)
  "one 64-bit word WD of a row at ROW of fill colour under byte mask M (bit 7 the first byte);
   a byte's ninth bit follows bit 0 of the 16-bit lane written"
  (declare (type rdp rdp) (type u32 row) (type s32 wd) (type u8 m))
  (let* ((px (rdp-px rdp)) (fill (rdp-fill-color rdp)))
    (dotimes (b 8)
      (when (and (logbitp (- 7 b) m) (< (+ (* wd 2) (ash b -2)) (px-fb-width px)))
        (let ((a (logand (+ row (* wd 8) b) #xFFFFFF)))
          (if (< a (rdp-rdram-size rdp))
              (progn
                (mem-write 8 a (ldb (byte 8 (- 24 (* 8 (logand b 3)))) fill))
                (with-pair rdp (pair-written a))
                (let ((lane (ldb (byte 1 (if (logbitp 1 b) 0 16)) fill))
                      (which (if (logbitp 0 a) 1 2)) (i (ash a -1)))
                  (set-hid i (if (= lane 1) (logior (hid i) which) (logand (hid i) (logxor #xFF which))))))
              (rdp-gap rdp +gap-beyond+)))))
    nil))

(defun fill-q-push (px count first last reader-waiting)
  "a line of masks into the queue: a fourth pushes the oldest out, unless that one has masks and
   this step also writes memory (then it is written first)"
  (declare (type rpx px) (type u8 count first last reader-waiting))
  (let ((c (px-fq-count px)) (f (px-fq-first px)) (l (px-fq-last px)))
    (when (and (= (px-fq-len px) 3) (not (and (on reader-waiting) (/= (aref c 0) 0))))
      (dotimes (i 2)
        (setf (aref c i) (aref c (+ i 1)) (aref f i) (aref f (+ i 1)) (aref l i) (aref l (+ i 1))))
      (setf (px-fq-len px) 2))
    (let ((n (px-fq-len px)))
      (setf (aref c n) count (aref f n) first (aref l n) last (px-fq-len px) (+ n 1)))
    nil))

(defun fill-line-out (rdp y lx rx j)
  "the oldest queued line into slot J of the span (Y, LX..RX), and off the queue; nothing if
   none is queued"
  (declare (type rdp rdp) (type s32 y lx rx j))
  (let* ((px (rdp-px rdp)) (c (px-fq-count px)) (f (px-fq-first px)) (l (px-fq-last px)))
    (when (> (px-fq-len px) 0)
      (let ((count (aref c 0)) (first (aref f 0)) (last (aref l 0))
            (top (ash rx -1)) (first-word (ash lx -1))
            (row (wrap 32 (+ (px-fb-addr px) (* y (px-fb-width px) 4)))))
        (dotimes (i (- (px-fq-len px) 1))
          (setf (aref c i) (aref c (+ i 1)) (aref f i) (aref f (+ i 1)) (aref l i) (aref l (+ i 1))))
        (setf (px-fq-len px) (- (px-fq-len px) 1))
        (block words
          (dotimes (i count)
            (let ((wd (- top (* 8 j) i)) (m #xFF))
              (declare (type u8 m))
              (when (< wd first-word) (return-from words))
              (when (= i 0) (setq m (logand m (ash #xFF (- first)))))
              (when (= i (- count 1)) (setq m (logand m (ash #xFF (- 7 last)))))
              (fill-word rdp row wd m))))))
    nil))

(defun fill-span-queued (rdp y lx rx unscrx)
  "a span of a fill-mode triangle written the way the RDP writes it"
  (declare (type rdp rdp) (type s32 y lx rx unscrx))
  (let ((px (rdp-px rdp)))
    ;; a span of one pixel has no masks of its own: it writes the last byte of its word when
    ;; the span before was two words long (seen on the console)
    (when (= lx rx)
      (when (>= (px-fill-prev-words px) 2)
        (fill-word rdp (wrap 32 (+ (px-fb-addr px) (* y (px-fb-width px) 4))) (ash rx -1) 1))
      (setf (px-fill-prev-words px) 1)
      (return-from fill-span-queued nil))
    (let* ((s (+ (* 4 rx) 3)) (e (* 4 (- (* 2 rx) lx)))
           (slots (+ (truncate (+ (- (ash rx -1) (ash lx -1)) 1) 8) 1))
           (beyond (- unscrx rx)))
      (declare (type s32 e slots))
      ;; cut by the scissor on the right: the walk runs on a word for every two pixels the edge
      ;; lies beyond, and memory is written in one burst fewer
      (when (> beyond 0)
        (setq e (+ e (* 8 (truncate (+ beyond 1) 2))) slots (- slots 1)))
      (let* ((masks (+ (- (ash e -3) (ash s -3)) 1)) (lines (+ (truncate masks 8) 1)))
        (loop for j from 0 while (or (< j lines) (< j slots)) do
          (when (< j lines)
            (let ((left (- masks (* 8 j))))
              (fill-q-push px (min left 8) (if (= j 0) (logand s 7) 0) (if (<= left 8) (logand e 7) 7)
                           (bool (< j slots)))))
          (when (< j slots)
            (fill-line-out rdp y lx rx j))))
      (setf (px-fill-prev-words px) (+ (- (ash rx -1) (ash lx -1)) 1)
            (px-fl-y px) y (px-fl-lx px) lx (px-fl-rx px) rx (px-fl-drawn px) 1))
    nil))

;;; ---- spans ----------------------------------------------------------------------------------

(defun window-row (rdp y)
  "LLE, the tail (pixel.lisp): the pixels of row Y of a windowed fill rectangle, those that read
   their colours more than WIN-LO and at most WIN-HI cycles before the rectangle's last; -> the
   first and last x as (first << 32 | last), or -1 for none"
  (declare (type rdp rdp) (type s32 y))
  (let* ((px (rdp-px rdp)) (two (= (px-cycle px) +cycle-2+))
         (step (if two 2 1)) (least (if two 6 8)) (gap (if two 3 1))
         (row (- y (px-win-y px))) (w (px-win-w px)))
    (declare (type s64 row))
    (when (or (< y 0) (< row 0) (>= row (px-win-h px)))
      (return-from window-row -1))
    (let* ((busy (max (* w step) least))
           (at (+ (* (- (px-win-h px) 1 row) (+ busy gap)) busy))
           (from (- at (px-win-hi px))) (to (- at (px-win-lo px) 1))
           (k0 (if (<= from 0) 0 (truncate (+ from step -1) step)))
           (k1 (if (< to 0) -1 (truncate to step))))
      (declare (type s64 k0 k1))
      (when (>= k1 w) (setq k1 (- w 1)))
      (if (> k0 k1)
          -1
          (logior (ash (+ (px-win-x px) k0) 32) (+ (px-win-x px) k1))))))

(defmacro walk-pixels ((rdp base top rx flip scdiff) &body body)
  "BODY for each pixel of BASE to TOP that is covered (PX-CVGBUF), from the major edge on: X, its MASK, and A0 to A7, its
   attributes. They start as the edge's at this row (PX-WV), moved to the edge's column before the scissor, SCDIFF pixels away"
  (flet ((s (f k) (intern (format nil "~A~D" f k) :isa.rdp)))
    (let ((as (loop for k below 8 collect (s 'a k))) (ds (loop for k below 8 collect (s 'd k))))
      `(let* ((px (rdp-px ,rdp)) (dd (px-d-dx px)) (wv (px-wv px)) (wdiff (px-wdiff px)) (wdxh (px-wdxh px)) (buf (px-cvgbuf px))
              (xfrac (px-sp-xfrac px)) (x (sext 32 (if ,flip ,base ,top))) (dx (if ,flip 1 -1)) (b (sext 32 ,base))
              (j (sext 32 (+ ,scdiff (if ,flip (- ,base ,rx) (- ,rx ,top)))))
              ,@(loop for d in ds for k from 0 collect `(,d (let ((d (wrap 32 (aref dd ,k)))) (declare (type u32 d)) (if ,flip d (wrap 32 (- 0 d))))))
              ,@(loop for a in as for d in ds for k from 0
                      collect `(,a (wrap 32 (+ (logand (wrap 32 (+ (logand (aref wv ,k) (lognot #x1FF)) (aref wdiff ,k) (- (* xfrac (aref wdxh ,k)))))
                                                       #xFFFFFC00)
                                               (* ,d j))))))
         (declare (type s32 x j b) (type (integer -1 1) dx) (type u32 xfrac ,@ds ,@as))
         (dotimes (n (wrap 32 (max 0 (min 1024 (+ (- ,top ,base) 1)))))
           (let ((mask (aref buf (logand (- x b) 1023))))
             (declare (type u8 mask))
             (when (and (/= mask 0) (>= x 0)) ,@body))
           (setq ,@(loop for a in as for d in ds append `(,a (wrap 32 (+ ,a ,d)))) x (+ x dx)))))))

(defun shade-span (rdp y base top rx flip scdiff)
  "the pixels BASE to TOP of row Y, one after the other (WALK-PIXELS)"
  (declare (type rdp rdp) (type s32 y rx) (type s64 base top) (type boolean flip) (type (unsigned-byte 12) scdiff))
  (let ((fr (px-fr (rdp-px rdp))))
    (walk-pixels (rdp base top rx flip scdiff)
      (setf (aref fr 0) (ash (sext 32 a0) -14) (aref fr 1) (ash (sext 32 a1) -14) (aref fr 2) (ash (sext 32 a2) -14)
            (aref fr 3) (ash (sext 32 a3) -14) (aref fr 4) (ash (sext 32 a4) -16) (aref fr 5) (ash (sext 32 a5) -16)
            (aref fr 6) (ash (sext 32 a6) -16) (aref fr 7) (ash a7 -10))
      (shade-pixel rdp x y mask)))
  nil)

(defun draw-pixels (rdp y base top rx flip scdiff)
  "the pixels BASE to TOP of row Y; the machine's own where it draws them in lines (line.lisp)"
  (declare (type rdp rdp) (type s32 y rx) (type s64 base top) (type boolean flip) (type (unsigned-byte 12) scdiff))
  (shade-span rdp y base top rx flip scdiff))

(defun draw-pixels-end (rdp)
  "the primitive has no more pixels"
  (declare (type rdp rdp) (ignore rdp))
  nil)

(defun draw-span (rdp y first last)
  "the pixels of row Y's span whose x is FIRST to LAST, walking from the major edge"
  (declare (type rdp rdp) (type s32 y) (type s64 first last))
  (let* ((px (rdp-px rdp)) (flip (on (px-flip px)))
         (lx (px-sp-lx px)) (rx (px-sp-rx px)) (unscrx (px-sp-unscrx px))
         (len (if flip (- lx rx) (- rx lx))) (xinc (if flip 1 -1)))
    (when (or (< len 0) (< y 0))
      (return-from draw-span nil))
    (let* ((from (if flip (- first rx) (- rx last))) (to (if flip (- last rx) (- rx first)))
           (j0 (max from 0)) (j1 (min to len)))
      (declare (type s64 j0 j1))
      (when (> j0 j1)
        (return-from draw-span nil))
      (cond
        ((= (px-cycle px) +cycle-fill+)
         (loop for j from j0 to j1 do
           (let ((x (+ rx (* j xinc))))
             (when (>= x 0) (fb-fill rdp x y))))
         (setf (rdp-pixels rdp) (wrap 64 (+ (rdp-pixels rdp) (+ (- j1 j0) 1)))))
        ((= (px-cycle px) +cycle-copy+)
         ;; steps of four pixels, counted from the edge before the scissor; S and T move once a
         ;; step (so DsDx is 4.0 for a 1:1 copy)
         (let* ((skipped (if flip (- rx unscrx) (- unscrx rx))) (dx (px-d-dx px))
                (sinc (if flip (aref dx 4) (- (aref dx 4)))) (tinc (if flip (aref dx 5) (- (aref dx 5))))
                (vs (aref (px-sp-v px) 4)) (vt (aref (px-sp-v px) 5)))
           (loop for j from j0 to j1 do
             (let* ((x (+ rx (* j xinc))) (native (wrap 32 (+ j skipped))) (step (ash native -2))
                    (s (ash (sext 32 (+ vs (* sinc step))) -16))
                    (tt (ash (sext 32 (+ vt (* tinc step))) -16)))
               (when (>= x 0)
                 (copy-pixel rdp x y s tt (logand native 3)))))))
        (t
         ;; the attributes stepped from the edge before the scissor to the first pixel: the
         ;; distance is a 12-bit count in the chip
         (let ((scdiff (logand (if flip (- rx unscrx) (- unscrx rx)) #xFFF))
               (lo (max first (if flip rx lx))) (hi (min last (if flip lx rx))))
           (declare (type s64 lo hi))
           (loop for base from lo to hi by 1024 do
             (let ((top (min (+ base 1023) hi)))
               (span-coverage rdp base top)
               (draw-pixels rdp y base top rx flip scdiff)))))))
    nil))

(defun draw-row (rdp y)
  "row Y's span (LLE: only the window's pixels of a windowed fill rectangle)"
  (declare (type rdp rdp) (type s32 y))
  (let ((lo (- (ash 1 31))) (hi (- (ash 1 31) 1)))
    (declare (type s64 lo hi))
    ;; LLE: the tail (exec.lisp); no game draws a rectangle in pieces
    (build-case (:hle nil)
                (t (when (on (px-win-on (rdp-px rdp)))
                     (let ((w (window-row rdp y)))
                       (when (< w 0) (return-from draw-row nil))
                       (setq lo (ash w -32) hi (logand w #xFFFFFFFF))))))
    (draw-span rdp y lo hi)))

(defun walk-edges (rdp)
  "walk the primitive's edges (PX-E-...) a quarter row at a time, drawing each row's span"
  (declare (type rdp rdp))
  (let* ((px (rdp-px rdp)) (flip (on (px-flip px)))
         (edx (px-e-dx px)) (ede (px-e-de px)) (edy (px-e-dy px))
         (ddx (px-d-dx px)) (cdx (px-c-dx px)) (cdy (px-c-dy px))
         (wv (px-wv px)) (wdiff (px-wdiff px)) (wdxh (px-wdxh px)) (spv (px-sp-v px)))
    (setf (px-fq-len px) 0 (px-fill-prev-words px) 0 (px-fl-drawn px) 0)
    ;; what the pixel pipeline needs of the gradients
    (dotimes (k 8)
      (setf (aref ddx k) (if (= k 7) (aref edx k) (logand (aref edx k) (lognot #x1F)))))
    (dotimes (k 4)
      (setf (aref cdx k) (sext 13 (ash (aref ddx k) -14)) (aref cdy k) (sext 13 (ash (aref edy k) -14))))
    (setf (aref cdx 4) (sext 22 (ash (aref edx 7) -10)) (aref cdy 4) (sext 22 (ash (aref edy 7) -10)))
    (if (on (px-z-prim px))
        (setf (px-dzpix px) (rdp-prim-dz rdp))
        (let* ((dy (ldb (byte 16 16) (aref edy 7))) (dx (ldb (byte 16 16) (aref edx 7)))
               (sum (+ (if (logbitp 15 dy) (logand (lognot dy) #x7FFF) dy)
                       (if (logbitp 15 dx) (logand (lognot dx) #x7FFF) dx))))
          (setf (px-dzpix px) (normalize-dz (logand sum #xFFFF)))))
    (setf (px-dzenc px) (log2-16 (logand (px-dzpix px) #xFFFF)))
    ;; the attributes are given at the top of the first row but wanted at the quarter row the
    ;; span is latched on: where that is the last one, three quarters of a row down the edge
    (let* ((offset (not (on (logxor (px-e-dxneg px) (px-flip px)))))
           (ldflag (if offset 3 0)))
      (dotimes (k 8)
        (let ((deh (logand (aref ede k) (lognot #x1FF))) (dyh (logand (aref edy k) (lognot #x1FF))))
          (setf (aref wdiff k) (if offset (sext 32 (+ (- deh (ash deh -2) dyh) (ash dyh -2))) 0)
                (aref wdxh k) (logand (ash (aref edx k) -8) (lognot 1))
                (aref wv k) (wrap 32 (aref (px-e-v px) k)))))
      (let* ((xright (logand (px-e-xh px) (lognot 1))) (xleft (logand (px-e-xm px) (lognot 1)))
             (xright-inc (logand (ash (px-e-dxhdy px) -2) (lognot 1)))
             (xleft-inc (logand (ash (px-e-dxmdy px) -2) (lognot 1)))
             (yl (px-e-yl px)) (ym (px-e-ym px))
             (yllimit (min yl (px-clip-yl px))) (yhlimit (max (px-e-yh px) (px-clip-yh px)))
             (ylfar (logior yllimit 3)) (yhclose (logand yhlimit (lognot 3)))
             (allover 1) (allunder 1) (allinval 1) (far-minor 0) (near-major 0))
        (declare (type s64 xright xleft xright-inc xleft-inc) (type s32 ylfar far-minor near-major)
                 (type u8 allover allunder allinval))
        (when (> (ash yl -2) (ash ylfar -2)) (setq ylfar (+ ylfar 4)))
        (loop for k from (px-e-ystart px) to ylfar do
          (when (= k ym)
            (setq xleft (logand (px-e-xl px) (lognot 1))
                  xleft-inc (logand (ash (px-e-dxldy px) -2) (lognot 1))))
          (let ((spix (logand k 3)))
            (when (>= k yhclose)
              (let ((invalid (or (< k yhlimit) (>= k yllimit))))
                (when (= spix 0)
                  (setq far-minor (if flip 0 #x7FFFFFFF) near-major (if flip #x7FFFFFFF 0)
                        allover 1 allunder 1 allinval 1))
                (let ((major 0) (minor 0)
                      (ql (sext 14 (ash xleft -14))) (qr (sext 14 (ash xright -14))))
                  (declare (type s32 major minor))
                  (setq major (edge-x rdp xright)
                        allover (logand allover (px-over px)) allunder (logand allunder (px-under px)))
                  (setq minor (edge-x rdp xleft)
                        allover (logand allover (px-over px)) allunder (logand allunder (px-under px)))
                  (setf (aref (px-sp-major px) spix) major (aref (px-sp-minor px) spix) minor)
                  ;; the edges crossed: nothing on this quarter row
                  (when (if flip (< ql qr) (< qr ql)) (setq invalid t))
                  (setf (aref (px-sp-invalid px) spix) (bool invalid))
                  (setq allinval (logand allinval (bool invalid)))
                  (unless invalid
                    (let ((mi (ash minor -3)) (ma (ash major -3)))
                      (if flip
                          (setq far-minor (max far-minor mi) near-major (min near-major ma))
                          (setq far-minor (min far-minor mi) near-major (max near-major ma)))))))
              (when (= spix ldflag)
                (setf (px-sp-unscrx px) (sext 12 (ash xright -16)))
                (let ((xfrac (logand (ash xright -8) #xFF)))
                  (declare (type u32 xfrac))
                  (setf (px-sp-xfrac px) xfrac)
                  ;; the others' start is WALK-PIXELS' to find
                  (when (= (px-cycle px) +cycle-copy+)
                    (loop for a from 4 to 5 do
                      (setf (aref spv a)
                            (sext 32 (logand (+ (logand (aref wv a) (lognot #x1FF)) (aref wdiff a)
                                                (- (* xfrac (aref wdxh a))))
                                             #xFFFFFC00)))))))
              (when (= spix 3)
                (setf (px-sp-lx px) far-minor (px-sp-rx px) near-major)
                (unless (or (on allinval) (on allover) (on allunder))
                  (if (fill-queued-p px)
                      ;; LLE: fill-mode triangles into 32-bit images, from snapper64's captures
                      (when (>= near-major far-minor)
                        (fill-span-queued rdp (ash k -2) far-minor near-major (px-sp-unscrx px))
                        (setf (rdp-pixels rdp) (wrap 64 (+ (rdp-pixels rdp) (+ (- near-major far-minor) 1)))))
                      (draw-row rdp (ash k -2))))))
            (when (= spix 3)
              (dotimes (a 8) (setf (aref wv a) (wrap 32 (+ (aref wv a) (aref ede a))))))
            (setq xleft (sext 32 (+ xleft xleft-inc)) xright (sext 32 (+ xright xright-inc)))))
        (when (fill-queued-p px)
          ;; the end of a fill-mode triangle: the oldest line still queued over the last span
          (when (on (px-fl-drawn px))
            (fill-line-out rdp (px-fl-y px) (px-fl-lx px) (px-fl-rx px) 0)))))
    (draw-pixels-end rdp)
    nil))

;;; ---- primitives -----------------------------------------------------------------------------

(defun clear-edges (px)
  (declare (type rpx px))
  (dotimes (k 8)
    (setf (aref (px-e-v px) k) 0 (aref (px-e-dx px) k) 0 (aref (px-e-de px) k) 0 (aref (px-e-dy px) k) 0))
  (setf (px-e-dxhdy px) 0 (px-e-dxmdy px) 0 (px-e-dxldy px) 0 (px-e-dxneg px) 0)
  nil)

(defun parse-attr (rdp index base lane same)
  "lane LANE of an attribute block of eight words from BASE of the command (or, SAME, all eight
   the command's first): words 0/2 the integer/fraction of the value, 1/3 of d/dx, 4/6 d/de,
   5/7 d/dy"
  (declare (type rdp rdp) (type u8 index base lane same))
  (let* ((px (rdp-px rdp)) (cmd (rdp-cmd rdp)) (sh (- 48 (* 16 lane))))
    (macrolet ((half (i) `(ldb (byte 16 sh) (aref cmd (if (on same) 0 (+ base ,i))))))
      (setf (aref (px-e-v px) index) (sext 32 (logior (ash (half 0) 16) (half 2)))
            (aref (px-e-dx px) index) (sext 32 (logior (ash (half 1) 16) (half 3)))
            (aref (px-e-de px) index) (sext 32 (logior (ash (half 4) 16) (half 6)))
            (aref (px-e-dy px) index) (sext 32 (logior (ash (half 5) 16) (half 7)))))
    nil))

(defun triangle-setup (rdp op)
  "the edges and attributes of a triangle command (OP 08h-0Fh: shade, texture, Z) in the
   command buffer into the primitive's context (PX-E-...); a host pair reads them there"
  (declare (type rdp rdp) (type u8 op))
  (let* ((px (rdp-px rdp)) (cmd (rdp-cmd rdp))
         (w0 (aref cmd 0)) (w1 (aref cmd 1)) (w2 (aref cmd 2)) (w3 (aref cmd 3))
         (yh (sext 14 (ldb (byte 14 0) w0))))
    (clear-edges px)
    (setf (px-flip px) (ldb (byte 1 55) w0)
          (px-e-yl px) (sext 14 (ldb (byte 14 32) w0)) (px-e-ym px) (sext 14 (ldb (byte 14 16) w0))
          (px-e-yh px) yh (px-e-ystart px) (logand yh (lognot 3))
          (px-e-xl px) (sext 28 (ldb (byte 32 32) w1)) (px-e-xh px) (sext 28 (ldb (byte 32 32) w2))
          (px-e-xm px) (sext 28 (ldb (byte 32 32) w3))
          (px-e-dxldy px) (sext 30 w1) (px-e-dxhdy px) (sext 30 w2) (px-e-dxmdy px) (sext 30 w3)
          (px-e-dxneg px) (ldb (byte 1 31) w2))
    (let ((q 4))
      (declare (type u8 q))
      (if (logbitp 2 op)
          (progn (dotimes (k 4) (parse-attr rdp k q k 0)) (setq q (+ q 8)))
          ;; no shade: if the combiner asks for it, every shade word reads as the command's
          ;; first (a console's, snapper64 "Undefined Shade"; [AETHER64])
          (dotimes (k 4) (parse-attr rdp k 0 k 1)))
      (when (logbitp 1 op)
        (dotimes (k 3) (parse-attr rdp (+ 4 k) q k 0))
        (setq q (+ q 8)))
      (when (logbitp 0 op)
        (let ((z0 (aref cmd q)) (z1 (aref cmd (+ q 1))))
          (setf (aref (px-e-v px) 7) (sext 32 (ash z0 -32)) (aref (px-e-dx px) 7) (sext 32 z0)
                (aref (px-e-de px) 7) (sext 32 (ash z1 -32)) (aref (px-e-dy px) 7) (sext 32 z1)))))
    nil))

(defun draw-triangle (rdp op)
  "a triangle command (OP 08h-0Fh: shade, texture, Z) in the command buffer"
  (declare (type rdp rdp) (type u8 op))
  (triangle-setup rdp op)
  (walk-edges rdp))

(defun rect-edges (rdp w)
  "a rectangle (W its first word) as a primitive with two vertical edges, the left one major;
   in fill and copy mode the bottom row is drawn whole"
  (declare (type rdp rdp) (type u64 w))
  (let* ((px (rdp-px rdp)) (yl (ldb (byte 12 32) w)) (yh (ldb (byte 12 0) w)))
    (clear-edges px)
    (when (>= (px-cycle px) +cycle-copy+) (setq yl (logior yl 3)))
    (setf (px-flip px) 1 (px-e-yl px) yl (px-e-ym px) yl (px-e-yh px) yh (px-e-ystart px) (logand yh (lognot 3))
          (px-e-xl px) (ash (ldb (byte 12 44) w) 14) (px-e-xm px) (ash (ldb (byte 12 44) w) 14)
          (px-e-xh px) (ash (ldb (byte 12 12) w) 14))
    nil))

(defun draw-fill-rect (rdp w window-lo window-hi)
  "Fill Rectangle (first word W); with WINDOW-LO >= 0 (LLE, the tail) only the pixels that read
   their colours more than WINDOW-LO and at most WINDOW-HI cycles before the last"
  (declare (type rdp rdp) (type u64 w) (type s32 window-lo window-hi))
  (rect-edges rdp w)
  (when (>= window-lo 0)
    ;; the rectangle as the scissor leaves it, in pixels
    (let ((px (rdp-px rdp))
          (xl (min (ldb (byte 12 44) w) (rdp-scissor-xl rdp))) (yl (min (ldb (byte 12 32) w) (rdp-scissor-yl rdp)))
          (xh (max (ldb (byte 12 12) w) (rdp-scissor-xh rdp))) (yh (max (ldb (byte 12 0) w) (rdp-scissor-yh rdp))))
      (when (or (<= xl xh) (<= yl yh))
        (return-from draw-fill-rect nil))
      (setf (px-win-on px) 1 (px-win-x px) (ash xh -2) (px-win-y px) (ash yh -2)
            (px-win-w px) (+ (- (ash (- xl 1) -2) (ash xh -2)) 1)
            (px-win-h px) (+ (- (ash (- yl 1) -2) (ash yh -2)) 1)
            (px-win-lo px) window-lo (px-win-hi px) window-hi)))
  (walk-edges rdp))

(defun tex-rect-setup (rdp flip)
  "Texture Rectangle (FLIP: S and T swapped) in the command buffer into the primitive's
   context: S and T s10.5, the steps s5.10; as span values texels carry 21 fraction bits"
  (declare (type rdp rdp) (type u8 flip))
  (let* ((px (rdp-px rdp)) (w1 (aref (rdp-cmd rdp) 1))
         (s (sext 16 (ldb (byte 16 48) w1))) (tt (sext 16 (ldb (byte 16 32) w1)))
         (ds (ash (sext 16 (ldb (byte 16 16) w1)) 11)) (dt (ash (sext 16 (ldb (byte 16 0) w1)) 11)))
    (rect-edges rdp (aref (rdp-cmd rdp) 0))
    (setf (aref (px-e-v px) 4) (sext 32 (ash s 16)) (aref (px-e-v px) 5) (sext 32 (ash tt 16)))
    (if (on flip)
        (setf (aref (px-e-dx px) 5) dt (aref (px-e-de px) 4) ds (aref (px-e-dy px) 4) ds)
        (setf (aref (px-e-dx px) 4) ds (aref (px-e-de px) 5) dt (aref (px-e-dy px) 5) dt))
    nil))

(defun draw-tex-rect (rdp flip)
  "Texture Rectangle (FLIP: S and T swapped) in the command buffer"
  (declare (type rdp rdp) (type u8 flip))
  (tex-rect-setup rdp flip)
  (walk-edges rdp))

(defun copy-pixel (rdp x y s tt k)
  "copy mode: texel K of the step at (S, TT) to (X, Y) untouched; with alpha compare a texel of
   alpha 0 is not written"
  (declare (type rdp rdp) (type s32 x y s tt) (type u8 k))
  (let* ((px (rdp-px rdp)) (tp (px-tp px)) (index (+ (* y (px-fb-width px)) x)))
    (tex-copy rdp (px-tile px) (sext 16 s) (sext 16 tt) k 0)
    (unless (and (on (px-alpha-cmp px)) (= (aref tp 3) 0))
      (let ((r (aref tp 0)) (g (aref tp 1)) (b (aref tp 2)) (a (aref tp 3)))
        (cond ((= (px-fb-size px) +siz-16+)
               (let ((v (wrap 16 (logior (ash (ash r -3) 11) (ash (ash g -3) 6) (ash (ash b -3) 1) (if (>= a 128) 1 0)))))
                 (store16 rdp (wrap 32 (+ (px-fb-addr px) (* index 2))) v (if (logbitp 0 v) 3 0))))
              ((= (px-fb-size px) +siz-8+)
               (store8 rdp (wrap 32 (+ (px-fb-addr px) index)) (wrap 8 r)))))
      (setf (rdp-pixels rdp) (wrap 64 (+ (rdp-pixels rdp) 1))))
    nil))
