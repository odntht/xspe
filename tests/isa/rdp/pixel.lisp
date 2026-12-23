;;;; pixel.lisp - the RDP's pixel on random states: its instructions (src/isa/rdp/rules.lisp) against the reference (SHADE-PIXEL).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each state is random commands of what rules.lisp describes: one cycle or two, copy and fill mode, every combiner selector, the key,
;;;; both dithers, coverage and alpha in all their modes, antialiasing and blending with every selector, the four Z
;;;; modes, tiles of every texel format with every shift, mask, mirror and clamp, palettes, point sampling, the filter
;;;; and the colour convert unit, perspective, every colour image, the images anywhere in RDRAM and some past its end,
;;;; sometimes both at one address. They come through RDP-EXECUTE, so the commands' own fields are in it. A pixel is
;;;; random as well: its place, attributes, coverage mask, and what is there; its depth lies often within a few steps of
;;;; the one there.
;;;;
;;;; The reference draws in flat memory and the instructions in RDPX's arrays, both over the same halfwords and their
;;;; hidden bits: word 0 is the colour image's halfword with its hidden bits, word 1 the Z image's, word 2 the one after
;;;; the first, the other half of a 32-bit pixel. Each pixel puts there what it finds. The compiled test has many more
;;;; states (pixelall.lisp), and then leaves out each instruction in turn: some pixel must differ, so the states reach
;;;; every one. At the end no pixel had a word without a rule, and then each state that rules.lisp does not describe yet
;;;; is given: every one has to have a word that is refused.
;;;;
;;;; Needs no GPU. The judge is tests/grv/judge.lisp's.

(in-package :isa.rdp)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (import '(isel::define-judge isel::judge-below isel::judge-random isel::judge-in isel::judge-give isel::judge-drawn
            isel::judge-left-out-p)))

(declaim (type rdpx *p*) (type u32 *steps*) (type (unsigned-byte 3) *tile*))
(defvar *p* (make-rdpx))
(defparameter *steps* 0 "the words of the state's program")
(defparameter *tile* 0)

;;; ---- a random state ----------------------------------------------------------------------------------

(defun chance (n) "true once in N" (declare (type u32 n)) (= (judge-below n) 0))
(defun signed-below (n) "a number from -N to N - 1" (declare (type u32 n)) (- (judge-below (* 2 n)) n))

(defmacro send (name &rest fields) "the command NAME through the decoder" `(rdp-execute *p* (rdp-command ,name ,@fields)))
(defun any-word () (logior (ash (judge-below #x10000) 16) (judge-below #x10000)))

(defun random-modes ()
  "Set Other Modes: 1-cycle or 2-cycle; the rest random"
  (let ((r (judge-random)))
    (declare (type u64 r))
    (send set-other-modes (atomic (ash r -1)) (cycle (if (chance 2) 1 0)) (persp (ash r -2)) (lod 0) (tlut (if (chance 3) (ash r -39) (logand r 1))) (quad (ash r -3))
          (mid (ash r -4)) (bilerp0 (if (chance 4) 0 1)) (bilerp1 (if (chance 4) 0 1)) (convert1 (if (chance 3) 1 0)) (key (if (chance 4) 1 0)) (rgbdither (ash r -7))
          (alphadither (ash r -9)) (p0 (ash r -11)) (p1 (ash r -13)) (a0 (ash r -15)) (a1 (ash r -17)) (m0 (ash r -19))
          (m1 (ash r -21)) (b0 (ash r -23)) (b1 (ash r -25)) (force (if (chance 3) 1 0)) (alphacvg (ash r -27))
          (cvgalpha (ash r -28)) (zmode (ash r -29)) (cvgdest (ash r -31)) (oncvg (ash r -33)) (imread (ash r -37))
          (zupd (ash r -34)) (zcmp (ash r -35)) (aa (ash r -38)) (zprim (if (chance 6) 1 0)) (noisecmp (ash r -36))
          (acmp (if (chance 4) 1 0))))
  nil)

(defun random-tile (k)
  (declare (type u8 k))
  (let ((r (judge-random)) (yuv (and (chance 4) (= (other-bit *p* 47) 0))) (corner (if (chance 2) 0 (judge-below 4096))) (other (judge-below 4096)))
    (declare (type u64 r) (type u32 corner other))
    (send set-tile (format (if yuv 1 (let ((f (judge-below 7))) (if (< f 1) 0 (+ f 1))))) (size (if yuv 2 (ash r -25))) (line (judge-below (if (chance 2) 32 512))) (tmem (judge-below 512))
          (tile k) (palette (ash r -1)) (ct (ash r -5)) (mt (ash r -6)) (maskt (if (chance 3) 0 (ash r -7)))
          (shiftt (if (chance 2) 0 (ash r -11))) (cs (ash r -15)) (ms (ash r -16)) (masks (if (chance 3) 0 (ash r -17)))
          (shifts (if (chance 2) 0 (ash r -21))))
    (send set-tile-size (sl corner) (tl (if (chance 2) corner other)) (tile k) (sh (judge-below 4096)) (th (judge-below 4096))))
  nil)

(defun key-width () (if (chance 2) (judge-below 4096) (judge-below 512)))

(defun random-state ()
  (when (= (rdp-commands *p*) 0)
    (dotimes (i 4096) (setf (aref (rdp-tmem *p*) i) (judge-below 256))))
  (setf (rdp-rdram-size *p*) (if (chance 2) #x800000 #x400000) (rdp-commands *p*) (+ (judge-below 100000) 1))
  (random-modes)
  (let* ((r (judge-random)) (k (judge-below 8))
        (size (if (chance 3) 2 (judge-below 4)))
        ;; a 32-bit image lies at an even address
        (image (logand (if (chance 4) (judge-below #x1000000) (judge-below #x200000)) (if (= size 3) #xFFFFFE #xFFFFFF))))
    (declare (type u64 r) (type u8 k) (type u32 image size))
    (send set-combine (a0 (if (chance 4) (judge-below 16) (judge-below 8))) (c0 (ash r -5)) (b0 (ash r -10)) (aa0 (ash r -29))
          (ac0 (ash r -32)) (d0 (ash r -35)) (ab0 (ash r -38)) (ad0 (ash r -41))
          (a1 (if (chance 4) (judge-below 16) (judge-below 8))) (c1 (judge-below 32))
          (b1 (if (chance 4) (judge-below 16) (judge-below 8))) (aa1 (ash r -14)) (ac1 (ash r -17)) (d1 (ash r -20))
          (ab1 (ash r -23)) (ad1 (ash r -26)))
    (setq *tile* (logand k 7))
    (random-tile k)
    (random-tile (logand (+ k 1) 7))
    (send set-prim-color (lodfrac (judge-below 256)) (color (any-word)))
    (send set-env-color (color (any-word)))
    (send set-blend-color (color (any-word)))
    (send set-fog-color (color (any-word)))
    ;; the key's widths often small enough that its alpha is between 0 and full
    (send set-key-r (wr (key-width)) (cr (judge-below 256)) (sr (judge-below 256)))
    (send set-key-gb (wg (key-width)) (wb (key-width)) (cg (judge-below 256)) (sg (judge-below 256)) (cb (judge-below 256)) (sb (judge-below 256)))
    ;; K4 and K5 often where nine bits turn: 100h is one, from 180h on they are below 0
    (send set-convert (k0 (judge-below 512)) (k1 (judge-below 512)) (k2 (judge-below 512)) (k3 (judge-below 512))
          (k4 (if (chance 2) (judge-below 512) (+ 383 (judge-below 3))))
          (k5 (if (chance 2) (judge-below 512) (+ 255 (judge-below 3)))))
    (send set-prim-depth (z (judge-below 65536)) (dz (judge-below 65536)))
    (send set-color-image (format (if (chance 2) 0 (judge-below 8))) (size size) (width (if (chance 2) 319 (judge-below 1024))) (addr image))
    (send set-z-image (addr (if (chance 8) image (if (chance 4) (judge-below #x1000000) (judge-below #x200000)))))
    ;; the key counts from 0 in both directions: sums within 8 of it, (P - E) L + 80h with E one more than P
    (when (and (= (other-bit *p* 40) 1) (chance 3))
      (send set-combine (a1 3) (b1 5) (c1 14) (d1 7) (aa1 1) (ab1 7) (ac1 1) (ad1 7))
      (let ((c (judge-below #xFEFEFE)))
        (declare (type u32 c))
        (setq c (logand c #x7F7F7F))
        (send set-prim-color (lodfrac (+ 120 (judge-below 17))) (color (ash c 8)))
        (send set-env-color (color (ash (+ c #x010101) 8)))))
    (px-init *p* k (judge-below 1000000))
    ;; what the primitive's setup gives a pixel (raster.lisp, WALK-EDGES)
    (let ((px (rdp-px *p*)))
      (dotimes (i 4)
        (setf (aref (px-c-dx px) i) (signed-below (if (chance 2) 64 4096)) (aref (px-c-dy px) i) (signed-below (if (chance 2) 64 4096))))
      (setf (aref (px-c-dx px) 4) (signed-below (if (chance 2) 4096 2097152))
            (aref (px-c-dy px) 4) (signed-below (if (chance 2) 4096 2097152))
            (px-dzpix px) (if (chance 8) (judge-below 65536) (ash 1 (judge-below 16)))
            (px-dzenc px) (log2-16 (px-dzpix px)))
      (dotimes (i 4)
        (setf (aref (rdpx-dx *p*) i) (wrap 13 (aref (px-c-dx px) i)) (aref (rdpx-dy *p*) i) (wrap 13 (aref (px-c-dy px) i))))
      (setf (rdpx-zdx *p*) (wrap 22 (aref (px-c-dx px) 4)) (rdpx-zdy *p*) (wrap 22 (aref (px-c-dy px) 4))
            (rdpx-dz-top *p*) (top-bit16 (wrap 16 (px-dzpix px))) (rdpx-dz-log *p*) (px-dzenc px) (rdpx-seq *p*) (wrap 12 (px-seq px))))
    (setq *steps* (rdp-pixel-program *p* k)))
  nil)

;;; ---- a random pixel ----------------------------------------------------------------------------------
;;; Inputs: 0 X, 1 Y, 2 the mask, 3 to 6 R G B A, 7 S, 8 T, 9 W, 10 Z; 11 and 12 the two halfwords there and 13 the one
;;; after the first, their hidden bits above them.

(defun random-coordinate (corner other)
  "S or T: small, any, or by one of the tile's two corners (10.2), often at just half a texel from it"
  (declare (type u32 corner other))
  (wrap 32 (sext 16 (case (judge-below 4)
                      (0 (signed-below 2048))
                      (1 (signed-below 32768))
                      (2 (+ (* 8 corner) 16 (* 32 (signed-below 40))))
                      (t (+ (* 8 other) (signed-below 12)))))))

(defun random-depth ()
  "a depth at the pixel's corner, three more bits than the Z image has: any, by a step of the image's exponent, or one
   that its float holds exactly"
  (let ((k (judge-below 8)))
    (declare (type u8 k))
    (case (judge-below 4)
      (0 (wrap 22 (ash (+ (- #x40000 (ash #x40000 (- k))) (signed-below 2)) 3)))
      (1 (ash (judge-below 8192) 9))
      (t (judge-below #x400000)))))

(defun depth-step ()
  (let ((n (ash 1 (judge-below 18))))
    (declare (type u32 n))
    (case (judge-below 3) (0 (signed-below n)) (1 n) (t (- 0 n)))))

(defun random-pixel (i)
  (declare (type (unsigned-byte 10) i))
  (let* ((wide (rdp-ci-width *p*)) (z (random-depth))
         ;; its number in the images: any, or by RDRAM's end where one of them reaches it
         (end (if (chance 2)
                  (let ((n (- (rdp-rdram-size *p*) (rdp-ci-addr *p*)))) (case (rdp-ci-size *p*) (3 (ash n -2)) (1 n) (t (ash n -1))))
                  (ash (- (rdp-rdram-size *p*) (rdp-z-image *p*)) -1)))
         (at (+ end (judge-below 3) -1)))
    (declare (type u32 wide z) (type s32 end at))
    (setf (judge-in 0 i) (judge-below 1024) (judge-in 1 i) (judge-below 1024)
          (judge-in 2 i) (if (chance 2) 255 (judge-below 256)))
    (when (and (chance 4) (> end 0) (< at (* wide 1024)))
      (setf (judge-in 0 i) (mod (wrap 32 at) wide) (judge-in 1 i) (floor (wrap 32 at) wide)))
    (dotimes (k 4) (setf (judge-in (+ 3 k) i) (wrap 32 (if (chance 4) (signed-below 131072) (judge-below 1024)))))
    (setf (judge-in 7 i) (random-coordinate (aref (rdp-t-sl *p*) *tile*) (aref (rdp-t-sh *p*) *tile*))
          (judge-in 8 i) (random-coordinate (aref (rdp-t-tl *p*) *tile*) (aref (rdp-t-th *p*) *tile*))
          (judge-in 9 i) (wrap 32 (case (judge-below 8) (0 0) (1 (signed-below 32768)) (t (+ 1 (judge-below 32767)))))
          (judge-in 10 i) z
          (judge-in 11 i) (judge-below #x40000) (judge-in 13 i) (judge-below #x40000)
          ;; the depth there: any, none yet, or near the pixel's own, often at just a power of two from it
          (judge-in 12 i) (case (judge-below 4)
                            (0 (judge-below #x40000))
                            (1 (logior #xFFFC (judge-below 4) (ash (judge-below 4) 16)))
                            (t (let ((near (max 0 (min #x3FFFF (+ (logand (ash z -3) #x3FFFF) (depth-step))))))
                                 (declare (type s32 near))
                                 (logior (z-compress (wrap 32 near)) (judge-below 4) (ash (judge-below 4) 16)))))))
  nil)

(defmacro image-byte (addr size)
  "the byte in RDRAM of the pixel's first halfword of the image at ADDR, whose texels have SIZE"
  `(let ((n (wrap 32 (+ (* (judge-in 1 i) (rdp-ci-width *p*)) (judge-in 0 i)))))
     (declare (type u32 n))
     (logand (wrap 32 (+ ,addr (case ,size (3 (* 4 n)) (1 n) (t (* 2 n))))) #xFFFFFE)))
(defmacro next-half (a) "the byte of the halfword after A's" `(logand (+ ,a 2) #xFFFFFE))

(defun today (i)
  (declare (type (unsigned-byte 10) i))
  (let* ((px (rdp-px *p*)) (fr (px-fr px)) (a (image-byte (rdp-ci-addr *p*) (rdp-ci-size *p*))) (b (image-byte (rdp-z-image *p*) 2)) (c (next-half a))
         (n (rdp-pixels *p*)))
    (declare (type u32 a b c) (type u64 n) (type (simple-array (signed-byte 32) (8)) fr))
    (dotimes (k 8) (setf (aref fr k) (sext 32 (judge-in (+ 3 k) i))))
    (mem-write 16 b (logand (judge-in 12 i) #xFFFF)) (set-hid (ash b -1) (ash (judge-in 12 i) -16))
    (mem-write 16 c (logand (judge-in 13 i) #xFFFF)) (set-hid (ash c -1) (ash (judge-in 13 i) -16))
    (mem-write 16 a (logand (judge-in 11 i) #xFFFF)) (set-hid (ash a -1) (ash (judge-in 11 i) -16))
    (let ((x (sext 32 (judge-in 0 i))) (y (sext 32 (judge-in 1 i))))
      (declare (type s32 x y))
      (case (other-bits *p* 53 52)
        (2 (copy-pixel *p* x y (sext 32 (judge-in 7 i)) (sext 32 (judge-in 8 i)) (logand (judge-in 2 i) 3)))
        (3 (fb-fill *p* x y) (judge-drawn))
        (t (shade-pixel *p* x y (logand (judge-in 2 i) 255)))))
    (unless (= (rdp-pixels *p*) n) (judge-drawn))
    (judge-give 1 (logior (mem-read 16 b) (ash (hid (ash b -1)) 16)))
    (judge-give 2 (logior (mem-read 16 c) (ash (hid (ash c -1)) 16)))
    (logior (mem-read 16 a) (ash (hid (ash a -1)) 16))))

(define-decoder rdp-pixel-number rdp-pixel)

(defun put-half (a word)
  "WORD, a halfword with its hidden bits above it, at the byte A of the instructions' RDRAM; past its 8 MiB there is none"
  (declare (type u32 a word))
  (let ((n (ash a -1)))
    (declare (type u32 n))
    (when (< n 4194304)
      (setf (aref (rdpx-rdram *p*) n) (logand word #xFFFF) (aref (rdpx-hidden *p*) n) (ash word -16))))
  nil)
(defun half-there (a word)
  "what is at the byte A, or WORD, which was to be there, past the end"
  (declare (type u32 a word))
  (let ((n (ash a -1)))
    (declare (type u32 n))
    (if (< n 4194304) (logior (aref (rdpx-rdram *p*) n) (ash (aref (rdpx-hidden *p*) n) 16)) word)))

(defun made (i)
  (declare (type (unsigned-byte 10) i))
  (let* ((p *p*) (a (image-byte (rdp-ci-addr p) (rdp-ci-size p))) (b (image-byte (rdp-z-image p) 2)) (c (next-half a)))
    (declare (type u32 a b c))
    (put-half b (judge-in 12 i)) (put-half c (judge-in 13 i)) (put-half a (judge-in 11 i))
    (setf (rdpx-x p) (judge-in 0 i) (rdpx-y p) (judge-in 1 i) (rdpx-mask p) (judge-in 2 i) (rdpx-step p) (logand (judge-in 2 i) 3)
          (rdpx-keep p) 1
          (aref (rdpx-st p) 0) (wrap 16 (judge-in 7 i)) (aref (rdpx-st p) 1) (wrap 16 (judge-in 8 i))
          (rdpx-w p) (wrap 16 (judge-in 9 i)) (rdpx-zin p) (judge-in 10 i))
    (dotimes (k 4) (setf (aref (rdpx-attr p) k) (wrap 18 (judge-in (+ 3 k) i))))
    (dotimes (k *steps*)
      (let ((word (aref (rdpx-words p) k)))
        (unless (judge-left-out-p (wrap 32 (rdp-pixel-number word))) (rdp-pixel-step p word))))
    ;; two images may lie at one place, past the end too: what was put there last is there
    (judge-give 1 (half-there b (cond ((= b a) (judge-in 11 i)) ((= b c) (judge-in 13 i)) (t (judge-in 12 i)))))
    (judge-give 2 (half-there c (judge-in 13 i)))
    (half-there a (judge-in 11 i))))

(defun say-state ()
  "the state's program: each word"
  (dotimes (k *steps*) (host-write-string " ") (host-write-hex (aref (rdpx-words *p*) k) 16))
  (host-newline)
  nil)

;;; Without antialiasing a pixel that its first sample does not cover is not drawn, so the shade and the depth of a
;;; pixel covered in part are compared by themselves: the first word is the shade, the second the depth and the count.

(defun attributes-today (i)
  (declare (type (unsigned-byte 10) i))
  (let* ((px (rdp-px *p*)) (fr (px-fr px)) (cc (px-cc px)) (mask (logand (judge-in 2 i) 255)) (n (aref *cvg-count* mask)))
    (declare (type u8 mask n) (type (simple-array (signed-byte 32) (8)) fr) (type (simple-array (signed-byte 32) (88)) cc))
    (dotimes (k 8) (setf (aref fr k) (sext 32 (judge-in (+ 3 k) i))))
    (judge-give 1 (logior (correct-attributes *p* mask n) (ash n 24)))
    (logior (ash (cc-ref cc +cc-shade+ 0) 24) (ash (cc-ref cc +cc-shade+ 1) 16) (ash (cc-ref cc +cc-shade+ 2) 8)
            (cc-ref cc +cc-shade+ 3))))

(defun attributes-made (i)
  (declare (type (unsigned-byte 10) i))
  (let* ((p *p*) (shade (rdpx-shade p)))
    (declare (type (simple-array u32 (4)) shade))
    (setf (rdpx-mask p) (judge-in 2 i) (rdpx-zin p) (judge-in 10 i))
    (dotimes (k 4) (setf (aref (rdpx-attr p) k) (wrap 18 (judge-in (+ 3 k) i))))
    ;; the program's second word: INDEX, ATTRIBUTES
    (rdp-pixel-step p (aref (rdpx-words p) 1))
    (judge-give 1 (logior (rdpx-z p) (ash (rdpx-cvg p) 24)))
    (logior (ash (aref shade 0) 24) (ash (aref shade 1) 16) (ash (aref shade 2) 8) (aref shade 3))))

(define-judge rdp-attributes-judge :size (64 1) :states 300 :lines 1 :words 2
  :state ((random-state))
  :line ((y) (dotimes (i 64) (random-pixel i)))
  :today ((x y) (attributes-today x))
  :made ((x y) (attributes-made x))
  :say ((say-state)))

;;; ---- copy and fill mode --------------------------------------------------------------------------------

(defun random-copy-state ()
  "a random state in copy or fill mode, of an image and a tile that they have rules for"
  (random-state)
  (let ((fill (chance 3)))
    (setf (rdp-other-modes *p*) (dpb (if fill 3 2) (byte 2 52) (rdp-other-modes *p*)))
    (unless fill
      (setf (rdp-ci-size *p*) (if (chance 2) +siz-16+ +siz-8+))
      (when (= (aref (rdp-t-format *p*) *tile*) +fmt-yuv+) (setf (aref (rdp-t-format *p*) *tile*) +fmt-ci+))))
  (send set-fill-color (color (any-word)))
  (px-init *p* *tile* (judge-below 1000000))
  (setq *steps* (rdp-pixel-program *p* *tile*))
  nil)
(defun random-any-state () (if (chance 5) (random-copy-state) (random-state)))

(define-judge rdp-pixel-judge :size (64 1)
  :states (if (boundp 'isel::*rdp-pixel-states*) (symbol-value 'isel::*rdp-pixel-states*) 400) :lines 1 :words 3
  :state ((random-any-state))
  :line ((y) (dotimes (i 64) (random-pixel i)))
  :today ((x y) (today x))
  :made ((x y) (made x))
  :say ((say-state))
  :without (if (boundp 'isel::*rdp-pixel-states*) (length (isa-insn-list 'rdp-pixel)) nil))

;;; ---- what is not described yet -----------------------------------------------------------------------

(defun undescribed ()
  "each state that has no rules yet: how many of them ran without a word refused"
  (let ((taken 0))
    (declare (type u32 taken))
    (dotimes (k 6)
      (random-state)
      (let ((om (logand (rdp-other-modes *p*) (lognot (ash 3 52)))))
        (declare (type u64 om))
        (case k
          (0 (setf (rdp-other-modes *p*) (logior om (ash 2 52)) (rdp-ci-size *p*) +siz-32+))    ; copy mode, 32 bits
          (1 (setf (rdp-other-modes *p*) (logior om (ash 2 52)) (rdp-ci-size *p*) +siz-16+)     ; copy mode of YUV
             (setf (aref (rdp-t-format *p*) *tile*) +fmt-yuv+))
          (t (setf (aref (rdp-t-format *p*) *tile*) +fmt-yuv+ (aref (rdp-t-size *p*) *tile*) +siz-16+)))
        (case k
          (2 (setf (rdp-other-modes *p*) (logior om (ash 1 47))))                 ; YUV through a palette
          (3 (setf (aref (rdp-t-size *p*) *tile*) +siz-4+))                       ; YUV of another size
          (4 (setf (aref (rdp-t-size *p*) *tile*) +siz-8+))
          (5 (setf (aref (rdp-t-size *p*) *tile*) +siz-32+))
          (t nil)))
      (setf (rdpx-refused *p*) 0)
      (dotimes (n (rdp-pixel-program *p* *tile*)) (rdp-pixel-step *p* (aref (rdpx-words *p*) n)))
      (when (= (rdpx-refused *p*) 0)
        (setq taken (+ taken 1))
        (host-write-string "taken without a rule: state ") (host-write-udec k) (host-newline)))
    taken))

;; tests/grv/run.lisp calls it by this name
(define-entry isel::main "main" ()
  (let ((bad (+ (rdp-attributes-judge) (rdp-pixel-judge))) (refused (rdpx-refused *p*)) (taken 0))
    (declare (type u32 bad refused taken))
    (host-write-string "words without a rule: ") (host-write-udec refused) (host-newline)
    (setq taken (undescribed))
    (host-write-string "states not described that were taken: ") (host-write-udec taken) (host-newline)
    (if (= (+ bad refused taken) 0) 0 1)))
#-ctil (isel::main)
