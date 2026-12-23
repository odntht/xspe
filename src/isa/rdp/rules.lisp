;;;; rules.lisp - the RDP's pixel as an ISA: one instruction for each rule, its word the command that rules it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pixel of a primitive goes through the chain of pixel.lisp's header, and each rule of it is an instruction of the
;;;; ISA RDP-PIXEL, so that one text can give the processor's code and a GPU's graph (docs/plan.md, "Every machine's
;;;; graphics as grv graphs, both ways"). A word is the 64-bit command that set the state the rule follows (Set Other
;;;; Modes, Set Combine, Set Tile, Set Tile Size, Set Color Image, Set Z Image, Set Prim Depth), a stage's number in the
;;;; place of its opcode, the top byte. The fields are the command's own (cmd.lisp). A rule that needs two commands is
;;;; two stages with a value between them. RDP-PIXEL-PROGRAM gives the words of a primitive, and every pixel of it runs
;;;; them.
;;;;
;;;; The state of a pixel (RDPX) is an RDP and what one stage leaves for a later one. A register says the bits it
;;;; holds; a number with a sign is held in two's complement in just those bits. An instruction takes all its values
;;;; before it writes (SET-REGS).
;;;;
;;;; A memory is a register file with a name: TMEM; RDRAM by halfwords, and HIDDEN, the two ninth bits of each. The
;;;; colour image and the Z image lie in both, so COLOUR and DEPTH are views of RDRAM, COLOUR-BITS and DEPTH-BITS of
;;;; HIDDEN. RDRAM is the machine's flat memory, which a register file cannot name yet: here it is an array that only
;;;; the test makes, of the size and widths of the real one.
;;;;
;;;; Described so far: 1-cycle mode, RGBA texels of 16 bits and IA of 8, point sampling and the filter, a 16-bit RGBA
;;;; image, the four Z modes, antialiasing, blending. The encodings say so: the word of any other state is no
;;;; instruction, and is counted and said (RDP-PIXEL-UNASSIGNED). Not here either: which
;;;; pixels a primitive covers and what is interpolated for them (raster.lisp). Nothing draws with this yet:
;;;; pixel.lisp does, and the test rdp_pixel holds the two against each other.
;;;;
;;;; Two stand-ins of pixel.lisp's are stand-ins here too, since no source describes the chip's: the noise (NOISE) and
;;;; the perspective divide (PERSPECTIVE).

(in-package :isa.rdp)

;;; ---- a pixel's state ---------------------------------------------------------------------------------

(defstruct (rdpx (:include rdp) (:conc-name rdpx-))
  (rdram (make-array 4194304 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4194304)))
  (hidden (make-array 4194304 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4194304)))
  ;; the primitive's
  (dx (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (dy (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (zdx 0 :type u32) (zdy 0 :type u32) (dz 0 :type u32) (seq 0 :type u32)
  (kx (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  ;; the pixel's
  (x 0 :type u32) (y 0 :type u32) (mask 0 :type u32)
  (attr (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (st (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (w 0 :type u32) (zin 0 :type u32)
  (at 0 :type u32) (z 0 :type u32) (cvg 0 :type u32)
  (shade (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (rel (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (past (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (last (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (frac (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (tu (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (tv (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (taps (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (16)))
  (tex (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (grain 0 :type u32) (grain-dither 0 :type u32) (grain-alpha 0 :type u32)
  (sum (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (c (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (alpha 0 :type u32) (dc 0 :type u32) (da 0 :type u32)
  (mem (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (mcvg 0 :type u32) (over 0 :type u32) (mix 0 :type u32) (less-a 0 :type u32) (less-b 0 :type u32)
  (oz 0 :type u32) (odz 0 :type u32) (oe 0 :type u32) (there 0 :type u32)
  (keep 0 :type u32) (final 0 :type u32)
  ;; its program: at most one instruction a stage
  (words (make-array 40 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (40)))
  (steps 0 :type u32) (refused 0 :type u32))

(defisa rdp-pixel :width 64 :endian :big :state rdpx
  :doc "the RDP's pixel, [N64BREW] \"Reality Display Processor/Pipeline\": a command that rules it, a stage for its opcode")

;; the chip's divider is a table of the description (state.lisp), the same for every RDP
(defmacro rdp-divider (rdp) (declare (ignore rdp)) '*blend-div*)

(defregs rdpx
  ;; the memories
  (rdram :count 4194304 :width 16 :doc "RDRAM, 8 MiB of it at most, by halfwords")
  (hidden :count 4194304 :width 2 :storage 8 :doc "the ninth bits of each halfword's two bytes")
  (colour :count 4194304 :width 16 :alias (rdram 0)) (colour-bits :count 4194304 :width 2 :alias (hidden 0))
  (depth :count 4194304 :width 16 :alias (rdram 0)) (depth-bits :count 4194304 :width 2 :alias (hidden 0))
  (tmem :count 4096 :width 8 :slot rdp-tmem)
  (divider :count 32768 :width 8 :slot rdp-divider :doc "the blender's: a sum's 11 bits below the weights' 4")
  ;; the render state that is a value alone
  (size :width 32 :slot rdp-rdram-size :doc "RDRAM's bytes: nothing is read or written past them")
  (prim :width 32 :slot rdp-prim :doc "colours, R in the top byte") (env :width 32 :slot rdp-env)
  (blend :width 32 :slot rdp-blend) (fog :width 32 :slot rdp-fog)
  (prim-lod :width 8 :slot rdp-prim-lod-frac)
  (key-center :count 3 :width 8 :storage 32 :slot rdp-key-center) (key-scale :count 3 :width 8 :storage 32 :slot rdp-key-scale)
  (kx :count 2 :width 9 :storage 32 :doc "Set Convert's K4 and K5, signed")
  ;; the primitive's
  (dx :count 4 :width 13 :storage 32 :doc "R G B A a pixel to the right, coarse, signed") (dy :count 4 :width 13 :storage 32)
  (zdx :width 22 :storage 32 :doc "the depth's, signed") (zdy :width 22 :storage 32)
  (dz :width 16 :storage 32 :doc "the depth's range over a pixel, a power of two")
  (seq :width 32 :doc "the primitive's number, for the noise")
  ;; what the rasterizer gives a pixel
  (x :width 10 :storage 32) (y :width 10 :storage 32)
  (mask :width 8 :storage 32 :doc "the samples it covers (raster.lisp)")
  (attr :count 4 :width 18 :storage 32 :doc "R G B A at its corner, 9.2 with a sign and room above")
  (st :count 2 :width 16 :storage 32 :doc "S and T, signed, in 1/32 of a texel; divided by W where the primitive has perspective")
  (w :width 16 :storage 32 :doc "signed") (zin :width 22 :storage 32 :doc "the depth at its corner")
  ;; what a stage leaves
  (at :width 20 :storage 32 :doc "its number in the images")
  (z :width 18 :storage 32 :doc "its depth") (cvg :width 4 :storage 32 :doc "the samples it covers, 0 to 8")
  (shade :count 4 :width 8 :storage 32)
  (rel :count 2 :width 17 :storage 32 :doc "S and T from the tile's corner, signed")
  (past :count 2 :width 1 :storage 32 :doc "1: past the tile's other corner")
  (last :count 2 :width 10 :storage 32 :doc "the tile's last texel")
  (frac :count 2 :width 5 :storage 32 :doc "how far the point lies from its texel to the next, in 1/32")
  (tu :count 2 :width 12 :storage 32 :doc "the column of its texel, and of the next")
  (tv :count 2 :width 9 :storage 32 :doc "the row, and the next")
  (taps :count 16 :width 8 :storage 32 :doc "the four texels, R G B A each: its own, the next, the one below, that one's next")
  (tex :count 4 :width 9 :storage 32 :doc "the texel, R G B A")
  (grain :width 9 :storage 32 :doc "the combiner's NOISE") (grain-dither :width 12 :storage 32) (grain-alpha :width 8 :storage 32)
  (sum :count 4 :width 17 :storage 32 :doc "the combiner's sums: R G B with 8 fraction bits, A without")
  (c :count 3 :width 8 :storage 32 :doc "the colour")
  (alpha :width 9 :storage 32 :doc "its alpha: 100h for a full one, until ALPHA")
  (dc :width 9 :storage 32 :doc "the dither of R G B, 3 bits each") (da :width 3 :storage 32 :doc "the alpha's")
  (mem :count 3 :width 8 :storage 32 :doc "the colour that is there") (mcvg :width 3 :storage 32 :doc "the coverage there, less 1")
  (over :width 1 :storage 32 :doc "1: the two coverages are more than a pixel")
  (mix :width 1 :storage 32 :doc "1: the pixel blends with what is there")
  (less-a :width 3 :storage 32 :doc "how far the blender's weight A is shifted down, and B, where the ranges of depth differ")
  (less-b :width 3 :storage 32)
  (oz :width 18 :storage 32 :doc "the depth that is there") (odz :width 4 :storage 32 :doc "the log2 of its range")
  (oe :width 3 :storage 32 :doc "its exponent") (there :width 1 :storage 32 :doc "0: it lies past RDRAM")
  (keep :width 1 :storage 32 :doc "1: no test has failed")
  (final :width 3 :storage 32 :doc "the coverage that is stored"))

;;; ---- the forms of a stage ----------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rdp-pixel-stages*
    '(index attributes prim-depth divide shift origin wrap tap0 tap1 tap2 tap3 filter noise combine clamp dither alpha
      target unread overflow stored-depth depth-test alpha-test covered pass round coverage put-colour put-depth)
    "a pixel's stages, in their order; a stage's place is its number")
  (defun rdp-pixel-stage (name)
    (or (position name *rdp-pixel-stages*)
        (error "no stage ~S of a pixel (the stages: ~{~(~A~)~^ ~})" name *rdp-pixel-stages*)))
  (defun rdp-pixel-encoding (stage command fixed)
    "COMMAND's encoding with STAGE's number for its opcode, its fields in FIXED ((name bits) ...) being BITS"
    (let* ((e (insn-encoding (find-insn 'rdp command))) (tokens nil) (i (position #\Space e)) (used 0))
      (unless (= i 8) (error "~S's opcode is not the top byte: ~S" command e))
      (loop
        (let* ((start (position-if-not (lambda (c) (member c '(#\Space #\Newline))) e :start i))
               (end (and start (or (position-if (lambda (c) (member c '(#\Space #\Newline))) e :start start) (length e)))))
          (unless start (return))
          (let* ((token (subseq e start end)) (colon (position #\: token))
                 (f (and colon (find (subseq token 0 colon) fixed :key #'first :test #'string-equal))))
            (when f
              (incf used)
              (unless (= (length (second f)) (parse-integer token :start (+ colon 1)))
                (error "~S's field ~A is ~A bits, and ~S is given" command (first f) (subseq token (+ colon 1)) (second f))))
            (push (if f (second f) token) tokens))
          (setq i end)))
      (unless (= used (length fixed)) (error "~S has not all of the fields ~S" command fixed))
      (format nil "~8,'0B ~{~A~^ ~}" (rdp-pixel-stage stage) (reverse tokens)))))

(defmacro defrdpixel (name stage (command &rest fixed) doc &body body)
  "the instruction NAME of STAGE where COMMAND has the fields of FIXED ((name bits) ...) at those bits"
  `(definsn rdp-pixel ,name ,(rdp-pixel-encoding stage command fixed) (:doc ,doc) ,@body))

(defmacro set-regs (&rest writes)
  "the registers written, each (register value), ((file n) value) or, for I from 0 below N in VALUE, ((file i n) value):
   every value is made before the first write"
  (let ((all (loop for (place value) in writes
                   append (if (and (consp place) (cddr place))
                              (loop for k below (third place)
                                    collect (list (list (first place) k) (subst k (second place) value)))
                              (list (list (if (consp place) place (list place)) value)))))
        (n -1))
    (let ((names (mapcar (lambda (w) (declare (ignore w)) (intern (format nil "%V~D" (incf n)) :isa.rdp)) all)))
      `(let* ,(mapcar (lambda (name w) (list name (second w))) names all)
         (declare (type (unsigned-byte 32) ,@names))
         ,@(mapcar (lambda (name w) `(set-reg ,@(first w) ,name)) names all)
         nil))))

(defmacro clamped9 (v)
  "nine bits held to eight: 100h to 17Fh are too much, 180h and up are below 0"
  `(let ((n (logand ,v #x1FF))) (if (< n #x100) n (if (< n #x180) 255 0))))
(defmacro channel (colour i) "channel I (R G B A) of #xRRGGBBAA" `(ldb (byte 8 ,(- 24 (* 8 i))) ,colour))

;;; ---- where the pixel is, its shade and its depth ------------------------------------------------------

(defrdpixel index index (set-color-image)
    "the pixel's number in the images, whose rows are one after the other"
  (set-regs (at (wrap 20 (+ (* (reg y) (+ width 1)) (reg x))))))

(defmacro covered-p (&rest samples) `(/= (logand (reg mask) ,(reduce #'+ (mapcar (lambda (k) (ash 1 k)) samples))) 0))
(defrdpixel attributes attributes (set-other-modes)
    "the coverage counted; the shade and the depth at the first sample covered, a quarter pixel a step from the corner"
  (let* ((ox (cond ((covered-p 7) 0) ((covered-p 5) 2) ((covered-p 6) 1) ((covered-p 4) 3)
                   ((covered-p 3) 0) ((covered-p 1) 2) ((covered-p 2) 1) ((covered-p 0) 3) (t 0)))
         (oy (cond ((covered-p 7 5) 0) ((covered-p 6 4) 1) ((covered-p 3 1) 2) ((covered-p 2 0) 3) (t 0)))
         (v (ash (+ (* (reg zin) 4) (* ox (sext 22 (reg zdx))) (* oy (sext 22 (reg zdy)))) -5)))
    (set-regs (cvg (+ (bit-at (reg mask) 0) (bit-at (reg mask) 1) (bit-at (reg mask) 2) (bit-at (reg mask) 3)
                      (bit-at (reg mask) 4) (bit-at (reg mask) 5) (bit-at (reg mask) 6) (bit-at (reg mask) 7)))
              ((shade i 4) (clamped9 (ash (+ (* (sext 18 (reg attr i)) 4) (* ox (sext 13 (reg dx i)))
                                             (* oy (sext 13 (reg dy i))))
                                          -4)))
              (z (case (ldb (byte 2 17) v) (2 #x3FFFF) (3 0) (t (logand v #x3FFFF)))))))

(defrdpixel prim-depth prim-depth (set-prim-depth)
    "Z source primitive: one depth for all"
  (set-regs (z (ash (logand z #x7FFF) 3))))

;;; ---- the texel's place --------------------------------------------------------------------------------

(defrdpixel perspective divide (set-other-modes (persp "1"))
    "S and T over W. STAND-IN for the chip's divider: an exact division, the largest there is where W is not above 0"
  (let* ((w (sext 16 (reg w))) (by (if (<= w 0) 1 w)))
    (set-regs ((st i 2) (if (<= w 0)
                            #x7FFF
                            (wrap 16 (max #x-100000 (min #x100000 (truncate (* (sext 16 (reg st i)) 32768) by)))))))))

(defmacro tile-shifted (c n)
  "a tile's shift: right by up to ten bits, or left by sixteen less the amount"
  `(let ((c (sext 16 ,c))) (wrap 16 (if (< ,n 11) (ash c (- ,n)) (ash c (- 16 ,n))))))
(defrdpixel shift shift (set-tile)
    "the tile's scale of S and T"
  (set-regs ((st 0) (tile-shifted (reg st 0) shifts)) ((st 1) (tile-shifted (reg st 1) shiftt))))

(defrdpixel origin origin (set-tile-size)
    "S and T from the tile's corner, and whether they are past the other"
  (let* ((s (sext 16 (reg st 0))) (v (sext 16 (reg st 1))))
    (set-regs ((rel 0) (wrap 17 (- s (ash sl 3)))) ((rel 1) (wrap 17 (- v (ash tl 3))))
              ((past 0) (if (>= (ash s -3) sh) 1 0)) ((past 1) (if (>= (ash v -3) th) 1 0))
              ((last 0) (wrap 10 (- (ash sh -2) (ash sl -2)))) ((last 1) (wrap 10 (- (ash th -2) (ash tl -2)))))))

(defmacro set-wrapped (k file clamp mirror mask row)
  "coordinate K held to the tile where it clamps, then repeated or mirrored every 2^MASK texels: its texel and the next
   one's in FILE. At a mirror's seam the next one is itself; where it repeats, the first. ROW: TMEM's rows count modulo 256"
  `(let* ((held (if (or (= ,clamp 1) (= ,mask 0)) 1 0)) (low (if (logbitp 16 (reg rel ,k)) 1 0))
          (n (ash (sext 17 (reg rel ,k)) -5))
          (c (if (= held 0) n (if (= (reg past ,k) 1) (reg last ,k) (if (= low 1) 0 n))))
          (ones (- (ash 1 (min ,mask 10)) 1))
          (odd (if (= ,mirror 1) (logand (ash c (- (min ,mask 10))) 1) 0))
          (m (logand (if (= odd 1) (lognot c) c) ones))
          (seam (if (= (logand (- m odd) ones) ones) 1 0))
          (a (if (= ,mask 0) c m))
          (from ,(if row '(logand a 255) 'a))
          (b (cond ((= ,mask 0) (+ from 1))
                   ((= seam 0) (- (+ from 1) (* 2 odd)))
                   ((= ,mirror 1) from)
                   (t 0))))
     (set-regs ((frac ,k) (if (and (= held 1) (or (= (reg past ,k) 1) (= low 1))) 0 (logand (reg rel ,k) 31)))
               ((,file 0) ,(if row 'from '(wrap 12 a))) ((,file 1) (wrap ,(if row 9 12) b)))))
(defrdpixel wrap wrap (set-tile)
    "S and T clamped, repeated or mirrored: the texel, the next one, and how far the point lies between them"
  (progn (set-wrapped 0 tu cs ms masks nil)
         (set-wrapped 1 tv ct mt maskt t)))

;;; ---- the texel ---------------------------------------------------------------------------------------

(defmacro define-rdp-taps (name fixed doc value)
  "NAME0 to NAME3: the four texels of a tile whose fields FIXED are so, each VALUE (r g b a) of the texel's column U and
   the row's first word BASE, ODD 1 on the rows whose halves are swapped"
  `(progn
     ,@(loop for k below 4
             collect `(defrdpixel ,(intern (format nil "~A-~D" name k) :isa.rdp) ,(intern (format nil "TAP~D" k) :isa.rdp)
                          (set-tile ,@fixed)
                          ,doc
                        (let* ((u (reg tu ,(logand k 1))) (v (reg tv ,(ash k -1))) (odd (logand v 1)) (base (+ (* line v) tmem))
                               ,@(first value))
                          (set-regs ,@(loop for form in (rest value) for i from 0 collect `((taps ,(+ (* 4 k) i)) ,form))))))))

(defmacro expanded5 (h lsb) "five bits of H as eight" `(let ((f (ldb (byte 5 ,lsb) ,h))) (logior (ash f 3) (ash f -2))))
(define-rdp-taps rgba16 ((format "000") (size "10"))
  "a 16-bit RGBA texel: 5 5 5 1"
  (((n (logand (logxor (+ (ash base 2) u) (* 2 odd)) #x7FF))
    (h (logior (ash (reg tmem (* 2 n)) 8) (reg tmem (+ (* 2 n) 1)))))
   (expanded5 h 11) (expanded5 h 6) (expanded5 h 1) (if (logbitp 0 h) 255 0)))
(define-rdp-taps ia8 ((format "011") (size "01"))
  "an 8-bit IA texel: 4 4"
  (((b (reg tmem (logand (logxor (+ (ash base 3) u) (* 4 odd)) #xFFF))) (i (* (ash b -4) 17)))
   i i i (* (logand b 15) 17)))

(defrdpixel filter-point filter (set-other-modes (tlut "0-") (quad "0") (bilerp0 "1"))
    "point sampling: the texel itself"
  (set-regs ((tex i 4) (reg taps i))))

(defmacro tap (k i) "channel I of the texel K" `(reg taps ,(+ (* 4 k) i)))
(defrdpixel filter-three filter (set-other-modes (tlut "0-") (quad "1") (bilerp0 "1"))
    "three of the four texels by their distance: the point's corner of the square and its two neighbours; at the very
     middle, where MID asks for it, the four"
  (let* ((s (reg frac 0)) (v (reg frac 1)) (upper (if (>= (+ s v) 32) 1 0))
         (middle (if (and (= mid 1) (= s 16) (= v 16)) 1 0)))
    (set-regs ((tex i 4)
               (wrap 9 (cond ((= middle 1)
                              (+ (tap 3 i)
                                 (ash (+ (* 64 (+ (tap 1 i) (tap 2 i))) (* -128 (tap 3 i))
                                         (* 64 (- (tap 0 i) (tap 3 i) 1)) #xC0)
                                      -8)))
                             ((= upper 1)
                              (+ (tap 3 i) (ash (+ (* (- 32 s) (- (tap 2 i) (tap 3 i))) (* (- 32 v) (- (tap 1 i) (tap 3 i))) 16)
                                                -5)))
                             (t (+ (tap 0 i) (ash (+ (* s (- (tap 1 i) (tap 0 i))) (* v (- (tap 2 i) (tap 0 i))) 16) -5)))))))))

;;; ---- noise, the combiner and the dither ----------------------------------------------------------------

(defmacro noise-bits (salt)
  "PIXEL-NOISE's hash of the primitive's number and the pixel's place"
  `(let* ((a (logxor (wrap 32 (* (reg seq) #x9E3779B1)) (wrap 32 (* (reg x) #x85EBCA6B)) (wrap 32 (* (reg y) #xC2B2AE35)) ,salt))
          (b (wrap 32 (* (logxor a (ash a -15)) #x2C1B3C6D))))
     (ash (logxor b (ash b -12)) -8)))
(defrdpixel noise noise (set-other-modes)
    "STAND-IN for the chip's noise: three hashes, for the combiner, the dither and the alpha test"
  (set-regs (grain (logior (ash (logand (noise-bits 0) 7) 6) #x20))
            (grain-dither (logand (noise-bits 1) #xFFF))
            (grain-alpha (logand (noise-bits 2) #xFF))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun combiner-colour (slot i)
    "the cases of a selector of the combiner's input SLOT (:a :b :c :d), channel I: COMBINED is 0 in 1-cycle mode, and
     both texels are the one"
    `((1 (reg tex ,i)) (2 (reg tex ,i)) (3 (channel (reg prim) ,i)) (4 (reg shade ,i)) (5 (channel (reg env) ,i))
      ,@(ecase slot
          (:a '((6 #x100) (7 (reg grain))))
          (:b `((6 (reg key-center ,i)) (7 (reg kx 0))))
          (:c `((6 (reg key-scale ,i)) (8 (reg tex 3)) (9 (reg tex 3)) (10 (channel (reg prim) 3)) (11 (reg shade 3))
                (12 (channel (reg env) 3)) (14 (reg prim-lod)) (15 (reg kx 1))))
          (:d '((6 #x100))))
      (t 0))))
(defmacro combiner-in (slot i selector) `(case ,selector ,@(combiner-colour slot i)))
(defmacro combiner-alpha (selector)
  `(case ,selector (1 (reg tex 3)) (2 (reg tex 3)) (3 (channel (reg prim) 3)) (4 (reg shade 3)) (5 (channel (reg env) 3))
     (6 #x100) (t 0)))
(defmacro wide9 (v) "A, B or D: nine bits, below 0 from 180h on" `(let ((n (logand ,v #x1FF))) (if (>= n #x180) (- n #x200) n)))
(defmacro combined (a b c d) `(+ (* (- (wide9 ,a) (wide9 ,b)) (sext 9 ,c)) (* 256 (wide9 ,d)) #x80))
(defrdpixel combine combine (set-combine)
    "(A - B) C + D, on the second cycle's selectors; the LOD fraction is 0 (+GAP-LOD+)"
  (set-regs ((sum i 3) (wrap 17 (combined (combiner-in :a i a1) (combiner-in :b i b1) (combiner-in :c i c1) (combiner-in :d i d1))))
            ((sum 3) (wrap 9 (ash (combined (combiner-alpha aa1) (combiner-alpha ab1)
                                            (case ac1 (0 0) (6 (reg prim-lod)) (t (combiner-alpha ac1)))
                                            (combiner-alpha ad1))
                                  -8)))))

(defrdpixel clamp clamp (set-other-modes (key "0"))
    "the sums as a colour and an alpha; a full alpha is 100h"
  (let ((a (clamped9 (reg sum 3))))
    (set-regs ((c i 3) (clamped9 (ash (reg sum i) -8)))
              (alpha (if (= a 255) #x100 a)))))

(defmacro dither-of (rows)
  "the pixel's entry of a matrix whose four rows are ROWS, a digit a pixel from the right"
  `(logand (ash (case (logand (reg y) 3) (0 ,(first rows)) (1 ,(second rows)) (2 ,(third rows)) (t ,(fourth rows)))
                (- (* 4 (logand (reg x) 3))))
           7))
(defrdpixel dither dither (set-other-modes)
    "what is dithered with: the magic square or Bayer's matrix, noise, or 7, which changes nothing; for the alpha the
     same, its complement, noise, or 0"
  (let* ((p (if (= (logand rgbdither 1) 0) (dither-of (#x7160 #x3524 #x4253 #x0617)) (dither-of (#x5140 #x1504 #x6273 #x2637)))))
    (set-regs (dc (case rgbdither (2 (logand (reg grain-dither) #x1FF)) (3 #x1FF) (t (* p #x49))))
              (da (case alphadither (0 p) (1 (- 7 p)) (2 (ash (reg grain-dither) -9)) (t 0))))))

(defrdpixel alpha alpha (set-other-modes)
    "coverage x alpha: the alpha takes its share of the coverage; alpha from coverage: the coverage is the alpha;
     else the alpha is dithered"
  (let* ((share (ash (+ (* (reg alpha) (reg cvg)) 4) -3))
         (n (if (= cvgalpha 1) (logand (ash share -5) 15) (reg cvg))))
    (set-regs (cvg n)
              (alpha (min 255 (if (= alphacvg 1)
                                  (if (= cvgalpha 1) share (ash n 5))
                                  (+ (reg alpha) (reg da))))))))

;;; ---- what is there, and the tests --------------------------------------------------------------------

(defmacro with-image ((p there) addr &body body)
  "BODY with P the pixel's halfword of the image at ADDR and THERE 1 where RDRAM has it"
  `(let* ((h (wrap 23 (+ (ash ,addr -1) (reg at)))) (,p (logand h #x3FFFFF)) (,there (if (< h (ash (reg size) -1)) 1 0)))
     ,@body))

(defrdpixel target-rgba16 target (set-color-image (format "000") (size "10"))
    "the colour image's pixel, 5 5 5, and the coverage stored with it: its low bit and the two hidden ones"
  (with-image (p there) addr
    (let* ((h (if (= there 1) (reg colour p) 0)) (k (if (= there 1) (reg colour-bits p) 0)))
      (set-regs ((mem 0) (* 8 (ldb (byte 5 11) h))) ((mem 1) (* 8 (ldb (byte 5 6) h))) ((mem 2) (* 8 (ldb (byte 5 1) h)))
                (mcvg (logior (* 4 (logand h 1)) k))))))

(defrdpixel unread unread (set-other-modes (imread "0"))
    "without image read the coverage there counts as full"
  (set-regs (mcvg 7)))

(defrdpixel overflow overflow (set-other-modes)
    "the coverage wraps: this pixel completes the one there. Until the depth says more, a pixel blends where it is told
     to, or with antialiasing where it does not complete it"
  (let ((o (bit-at (+ (reg mcvg) (reg cvg)) 3)))
    (set-regs (over o) (mix (if (or (= force 1) (and (= aa 1) (= o 0))) 1 0)) (less-a 0) (less-b 0))))

(defrdpixel stored-depth stored-depth (set-z-image)
    "the Z image's entry: a 14-bit float of the 18-bit depth, and the log2 of its range, two bits of it hidden"
  (with-image (p there) addr
    (let* ((h (if (= there 1) (reg depth p) 0)) (k (if (= there 1) (reg depth-bits p) 0)) (e (ash h -13)))
      (set-regs (there there)
                (oe e)
                (oz (logand (+ (- #x40000 (ash #x40000 (- e))) (ash (ldb (byte 11 2) h) (if (< e 6) (- 6 e) 0))) #x3FFFF))
                (odz (logior (* 4 (logand h 3)) k))))))

(defmacro with-depths (&body body)
  "BODY with 1 or 0 in FRONT: before what is there; FAR and NEAR: not before it, not behind it, by the wider of the two
   ranges, a power of two TOP; ANY: nothing is there yet. Where the float is coarse the range there is twice as wide,
   and of the widest one (FLAT) every depth is within"
  `(let* ((flat (if (and (< (reg oe) 3) (= (reg odz) 15)) 1 0))
          (range (if (or (= flat 1) (>= (reg oe) 3)) (ash 1 (reg odz)) (max (ash 16 (- (reg oe))) (ash 2 (reg odz)))))
          (b0 (logand (logior (reg dz) range) #xFFFF)) (b1 (logior b0 (ash b0 -1))) (b2 (logior b1 (ash b1 -2)))
          (b3 (logior b2 (ash b2 -4))) (b4 (logior b3 (ash b3 -8))) (top (- b4 (ash b4 -1)))
          (any (if (= (reg oz) #x3FFFF) 1 0)) (front (if (< (reg z) (reg oz)) 1 0))
          (far (if (or (= flat 1) (>= (+ (reg z) (* 8 top)) (reg oz))) 1 0))
          (near (if (or (= flat 1) (<= (- (reg z) (* 8 top)) (reg oz))) 1 0)))
     (declare (ignorable far))
     ,@body))

(defmacro log2-of (v) "the log2 of a power of two of 16 bits; of any other number, what the chip's four ORs give"
  `(logior (if (/= (logand ,v #xFF00) 0) 8 0) (if (/= (logand ,v #xF0F0) 0) 4 0)
           (if (/= (logand ,v #xCCCC) 0) 2 0) (if (/= (logand ,v #xAAAA) 0) 1 0)))

(defmacro set-tested (passes &rest writes)
  "the pixel kept where PASSES or nothing is there to compare with; what the depth says of blending; and WRITES"
  `(let* ((past (if (= (reg there) 0) 1 0)) (n (log2-of (reg dz))))
     (set-regs (keep (if (or (= past 1) ,passes) (reg keep) 0))
               (mix (if (= past 1) (reg mix) (if (or (= force 1) (and (= aa 1) (= (reg over) 0) (= far 1))) 1 0)))
               (less-a (if (= past 1) 0 (max 0 (min 4 (- n (reg odz)))))) (less-b (if (= past 1) 0 (max 0 (min 4 (- (reg odz) n)))))
               ,@writes)))

(defmacro opaque-p () "before what is there, or where the pixel is still open not behind it"
  '(or (= any 1) (= (if (= (reg over) 1) front near) 1)))

(defrdpixel depth-opaque depth-test (set-other-modes (zmode "00") (zcmp "1"))
    "Z mode 0"
  (with-depths (set-tested (opaque-p))))

(defrdpixel depth-interpenetrating depth-test (set-other-modes (zmode "01") (zcmp "1"))
    "Z mode 1: as mode 0, but where two surfaces meet the coverage is what of the pixel lies before the other"
  (with-depths
    (let* ((meet (if (and (= front 1) (= far 1) (= (reg over) 1)) 1 0)) (k (log2-of top))
           (share (logand (- (ash (reg oz) (- k)) (ash (reg z) (- k))) 15)))
      (set-tested (or (= meet 1) (opaque-p))
                  (cvg (if (= meet 1) (logand (ash (* share (reg cvg)) -3) 15) (reg cvg)))))))

(defrdpixel depth-transparent depth-test (set-other-modes (zmode "10") (zcmp "1"))
    "Z mode 2: before what is there"
  (with-depths (set-tested (or (= front 1) (= any 1)))))

(defrdpixel depth-decal depth-test (set-other-modes (zmode "11") (zcmp "1"))
    "Z mode 3: on what is there, within the ranges"
  (with-depths (set-tested (and (= far 1) (= near 1) (= any 0)))))

(defrdpixel alpha-test alpha-test (set-other-modes (acmp "1"))
    "an alpha below the blend colour's, or below noise, is not drawn"
  (set-regs (keep (if (< (reg alpha) (if (= noisecmp 1) (reg grain-alpha) (channel (reg blend) 3))) 0 (reg keep)))))

(defrdpixel covered covered (set-other-modes (aa "0"))
    "without antialiasing the first sample decides"
  (set-regs (keep (if (logbitp 7 (reg mask)) (reg keep) 0))))

(defrdpixel covered-in-part covered (set-other-modes (aa "1"))
    "with it any sample does"
  (set-regs (keep (if (= (reg cvg) 0) 0 (reg keep)))))

;;; ---- the colour written ------------------------------------------------------------------------------

(defmacro blender-colour (selector i)
  `(case ,selector (0 (reg c ,i)) (1 (reg mem ,i)) (2 (channel (reg blend) ,i)) (t (channel (reg fog) ,i))))
(defmacro written-p () "colour on coverage: only a pixel that completes the one there gives its colour"
  '(or (= oncvg 0) (= (reg over) 1)))
(defrdpixel pass pass (set-other-modes (cycle "00") (force "0") (aa "0"))
    "no blending: the blender's P as it is, or M"
  (set-regs ((c i 3) (if (written-p) (blender-colour p0 i) (blender-colour m0 i)))))

(defmacro with-weights (&body body)
  "BODY with the blender's weights WA and WB, five bits each: of the pixel's alpha, the fog's, the shade's dithered one;
   and of the rest to one, what is there, or full. With what is there they are shifted by the ranges of depth"
  `(let* ((fa (case a0 (0 (min 255 (reg alpha))) (1 (channel (reg fog) 3)) (2 (min 255 (+ (reg shade 3) (reg da)))) (t 0)))
          (fb (case b0 (0 (- 255 fa)) (1 (* 32 (reg mcvg))) (2 255) (t 0)))
          (wa (if (= b0 1) (logand (ash fa (- (+ (reg less-a) 3))) #x3C) (ash fa -3)))
          (wb (if (= b0 1) (logior (ash fb (- (+ (reg less-b) 3))) 3) (ash fb -3)))
          (full (if (and (= a0 0) (= b0 0) (>= (reg alpha) 255)) 1 0)))
     ,@body))
(defmacro weighed (i) "P A + M (B + 1)" `(+ (* (blender-colour p0 ,i) wa) (* (blender-colour m0 ,i) (+ wb 1))))

(defrdpixel blend-forced pass (set-other-modes (cycle "00") (force "1"))
    "(P A + M B) / 32; where the alpha is full and only the pixel's own, P"
  (with-weights
    (set-regs ((c i 3) (cond ((not (written-p)) (blender-colour m0 i))
                             ((= full 1) (blender-colour p0 i))
                             (t (logand (ash (weighed i) -5) 255)))))))

(defrdpixel blend-divided pass (set-other-modes (cycle "00") (force "0") (aa "1"))
    "(P A + M B) / (A + B) by the chip's divider, where the pixel blends"
  (with-weights
    (let ((by (* 2048 (+ (ash wa -2) (ash wb -2) 1))))
      (set-regs ((c i 3) (cond ((not (written-p)) (blender-colour m0 i))
                               ((or (= full 1) (= (reg mix) 0)) (blender-colour p0 i))
                               (t (reg divider (logand (+ by (logand (ash (weighed i) -2) #x7FF)) #x7FFF)))))))))

(defrdpixel round round (set-other-modes)
    "up to the next step of five bits where the bits below it are more than the dither"
  (set-regs ((c i 3) (if (> (logand (reg c i) 7) (ldb (byte 3 (* 3 i)) (reg dc)))
                         (min 255 (+ (logand (reg c i) #xF8) 8))
                         (reg c i)))))

(defrdpixel coverage coverage (set-other-modes)
    "the coverage stored: this pixel's, with what is there where it blends, at most full; the sum of the two; full; or the
     one there"
  (let ((n (if (= (reg mix) 1) (+ (reg cvg) (reg mcvg)) (- (reg cvg) 1))))
    (set-regs (final (case cvgdest
                       (0 (if (logbitp 3 n) 7 (logand n 7)))
                       (1 (logand (+ (reg cvg) (reg mcvg)) 7))
                       (2 7)
                       (t (reg mcvg)))))))

(defrdpixel put-colour put-colour (set-color-image (format "000") (size "10"))
    "the pixel, 5 5 5, and its coverage"
  (with-image (p there) addr
    (let* ((h (logior (ash (ash (reg c 0) -3) 11) (ash (ash (reg c 1) -3) 6) (ash (ash (reg c 2) -3) 1) (ash (reg final) -2)))
           (k (logand (reg final) 3)))
      (when (and (= (reg keep) 1) (= there 1))
        (set-reg colour p h) (set-reg colour-bits p k)))))

(defrdpixel put-depth put-depth (set-z-image)
    "the depth as the Z image's float, and the log2 of the pixel's range"
  (with-image (p there) addr
    (let* ((z (reg z))
           (e (cond ((< z #x20000) 0) ((< z #x30000) 1) ((< z #x38000) 2) ((< z #x3C000) 3) ((< z #x3E000) 4)
                    ((< z #x3F000) 5) ((< z #x3F800) 6) (t 7)))
           (n (log2-of (reg dz)))
           (m (logand (ash (- z (- #x40000 (ash #x40000 (- e)))) (- (if (< e 6) (- 6 e) 0))) #x7FF))
           (h (logior (ash e 13) (ash m 2) (ash n -2))) (k (logand n 3)))
      (when (and (= (reg keep) 1) (= there 1))
        (set-reg depth p h) (set-reg depth-bits p k)))))

(defun rdp-pixel-unassigned (p word)
  "a word of no instruction, of a state that is not described yet: counted, and said the first time"
  (declare (type rdpx p) (type u64 word))
  (when (= (rdpx-refused p) 0)
    (host-write-string "rdp: a pixel's stage ") (host-write-udec (wrap 32 (ash word -56)))
    (host-write-string " has no rule for the command's bits ") (host-write-hex (ldb (byte 56 0) word) 14) (host-newline))
  (setf (rdpx-refused p) (wrap 32 (+ (rdpx-refused p) 1)))
  nil)

(define-executor rdp-pixel-step rdp-pixel :illegal rdp-pixel-unassigned)

;;; ---- a primitive's program ---------------------------------------------------------------------------

(defmacro rdp-command (name &rest fields)
  "the command NAME with its FIELDS (name value), the others 0"
  (let ((i (find-insn 'rdp name)))
    `(logior ,(insn-match i)
             ,@(loop for (f value) in fields
                     collect (destructuring-bind (at width) (rest (or (find f (insn-fields i) :key #'first)
                                                                      (error "~S has no field ~S" name f)))
                               `(ash (ldb (byte ,width 0) ,value) ,at))))))

(defun rdp-pixel-program (p tile)
  "the program of a primitive of P's render state whose tile is TILE -> its words; a rule that the state switches off
   has none. What the primitive gives (DX, DY, ZDX, ZDY, DZ, SEQ) is the caller's"
  (declare (type rdpx p) (type u8 tile))
  (let* ((k (logand tile 7)) (om (rdp-other-modes p)) (n 0)
         (modes (logior (rdp-command set-other-modes) om)) (mux (logior (rdp-command set-combine) (rdp-combine p)))
         (tile-word (rdp-command set-tile
                      (format (aref (rdp-t-format p) k)) (size (aref (rdp-t-size p) k)) (line (aref (rdp-t-line p) k))
                      (tmem (aref (rdp-t-tmem p) k)) (tile k) (palette (aref (rdp-t-palette p) k))
                      (ct (aref (rdp-t-clamp-t p) k)) (mt (aref (rdp-t-mirror-t p) k)) (maskt (aref (rdp-t-mask-t p) k))
                      (shiftt (aref (rdp-t-shift-t p) k)) (cs (aref (rdp-t-clamp-s p) k)) (ms (aref (rdp-t-mirror-s p) k))
                      (masks (aref (rdp-t-mask-s p) k)) (shifts (aref (rdp-t-shift-s p) k))))
         (corners (rdp-command set-tile-size (sl (aref (rdp-t-sl p) k)) (tl (aref (rdp-t-tl p) k)) (tile k)
                               (sh (aref (rdp-t-sh p) k)) (th (aref (rdp-t-th p) k))))
         (image (rdp-command set-color-image (format (rdp-ci-format p)) (size (rdp-ci-size p)) (width (- (rdp-ci-width p) 1))
                             (addr (rdp-ci-addr p))))
         (z-image (rdp-command set-z-image (addr (rdp-z-image p)))))
    (declare (type u8 k) (type u64 om modes mux tile-word corners image z-image) (type u32 n))
    (dotimes (i 2) (setf (aref (rdpx-kx p) i) (logand (aref (rdp-convert p) (+ i 4)) #x1FF)))
    (macrolet ((stage (name word)
                 `(setf (aref (rdpx-words p) n) (dpb ,(rdp-pixel-stage name) (byte 8 56) ,word) n (+ n 1)))
               (mode (bit) `(logbitp ,bit om)))
      (stage index image)
      (stage attributes modes)
      (when (mode 2) (stage prim-depth (rdp-command set-prim-depth (z (rdp-prim-z p)) (dz (rdp-prim-dz p)))))
      (when (mode 51) (stage divide modes)) (stage shift tile-word) (stage origin corners) (stage wrap tile-word)
      (stage tap0 tile-word)
      (when (mode 45) (stage tap1 tile-word) (stage tap2 tile-word) (stage tap3 tile-word))
      (stage filter modes)
      ;; the noise, where something takes it
      (when (or (= (ldb (byte 4 37) (rdp-combine p)) 7) (= (ldb (byte 2 38) om) 2) (= (ldb (byte 2 36) om) 2)
                (= (logand om 3) 3))
        (stage noise modes))
      (stage combine mux) (stage clamp modes) (stage dither modes) (stage alpha modes)
      (stage target image)
      (unless (mode 6) (stage unread modes))
      (stage overflow modes)
      (when (mode 4) (stage stored-depth z-image) (stage depth-test modes))
      (when (mode 0) (stage alpha-test modes))
      (stage covered modes) (stage pass modes) (stage round modes) (stage coverage modes)
      (stage put-colour image)
      (when (mode 5) (stage put-depth z-image)))
    (setf (rdpx-steps p) n)
    n))
