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
;;;; Described so far: 1-cycle and 2-cycle mode, every texel format (of YUV the one of 16 bits, without a palette),
;;;; point sampling, the filter, the colour convert unit, the key, every colour image, the four Z modes, antialiasing,
;;;; blending; copy mode into images of 8 and 16 bits, and fill mode. The encodings say so: the word of any other state is
;;;; no instruction, and is counted and said (RDP-PIXEL-UNASSIGNED). Not here: which pixels a primitive covers and what is interpolated for
;;;; them (raster.lisp). The machine's kit draws with it in lines (line.lisp); pixel.lisp draws the rest, and the test
;;;; rdp_pixel holds the two against each other.
;;;;
;;;; One stand-in of pixel.lisp's is one here too, since the one text has to say what the other does: the noise (NOISE).

(in-package :isa.rdp)

;;; ---- a pixel's state ---------------------------------------------------------------------------------

(defstruct (rdpx (:include rdp) (:conc-name rdpx-))
  ;; the primitive's
  (dx (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (dy (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (zdx 0 :type u32) (zdy 0 :type u32) (dz-top 0 :type u32) (dz-log 0 :type u32) (seq 0 :type u32)
  (k (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (6)))
  ;; the pixel's
  (x 0 :type u32) (y 0 :type u32) (mask 0 :type u32) (step 0 :type u32)
  (attr (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (st (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (w 0 :type u32) (zin 0 :type u32)
  (at 0 :type u32) (z 0 :type u32) (cvg 0 :type u32)
  (shade (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (scaled (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (cell (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (part (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (past (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (last (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (frac (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (tu (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (tv (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (raw (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (high (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (taps (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (16)))
  (tex0 (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (tex (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (grain 0 :type u32)
  (sum (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (prev (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (c (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (alpha 0 :type u32) (first-alpha 0 :type u32) (key-alpha 0 :type u32) (dc 0 :type u32) (da 0 :type u32)
  (mem (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (mcvg 0 :type u32) (over 0 :type u32) (mix 0 :type u32) (less-a 0 :type u32) (less-b 0 :type u32)
  (oz 0 :type u32) (odz 0 :type u32) (oe 0 :type u32) (there 0 :type u32)
  (keep 0 :type u32) (final 0 :type u32)
  ;; its program
  (words (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (64)))
  (steps 0 :type u32) (refused 0 :type u32))

(defisa rdp-pixel :width 64 :endian :big :state rdpx
  :doc "the RDP's pixel, [N64BREW] \"Reality Display Processor/Pipeline\": a command that rules it, a stage for its opcode")

;; tables of the description (state.lisp), the same for every RDP
(defmacro rdp-divider (rdp) (declare (ignore rdp)) '*blend-div*)
(defmacro rdp-reciprocal (rdp) (declare (ignore rdp)) '*reciprocal*)

(defregs rdpx
  ;; the memories, the guest's own (state.lisp, +RDP-HIDDEN-BASE+)
  (rdram :count 4194304 :width 16 :memory 0 :order :be :doc "RDRAM, 8 MiB of it at most, by halfwords")
  (hidden :count 4194304 :width 8 :memory #x05000000 :order :be :below 4 :doc "the ninth bits of each halfword's two bytes")
  (colour :count 4194304 :width 16 :alias (rdram 0)) (colour-bits :count 4194304 :width 8 :alias (hidden 0))
  (depth :count 4194304 :width 16 :alias (rdram 0)) (depth-bits :count 4194304 :width 8 :alias (hidden 0))
  (tmem :count 4096 :width 8 :slot rdp-tmem)
  (reciprocal :count 65 :width 15 :slot rdp-reciprocal :doc "of W: 2^20 / (64 + the entry)")
  (divider :count 32768 :width 8 :slot rdp-divider :doc "the blender's: a sum's 11 bits below the weights' 4")
  ;; the render state that is a value alone
  (size :width 32 :slot rdp-rdram-size :doc "RDRAM's bytes: nothing is read or written past them")
  (prim :width 32 :slot rdp-prim :doc "colours, R in the top byte") (env :width 32 :slot rdp-env)
  (blend :width 32 :slot rdp-blend) (fog :width 32 :slot rdp-fog) (fill :width 32 :slot rdp-fill-color)
  (prim-lod :width 8 :slot rdp-prim-lod-frac)
  (key-width :count 3 :width 12 :storage 32 :slot rdp-key-width)
  (key-center :count 3 :width 8 :storage 32 :slot rdp-key-center) (key-scale :count 3 :width 8 :storage 32 :slot rdp-key-scale)
  (k :count 6 :width 9 :storage 32 :doc "Set Convert's K0 to K5, signed")
  ;; the primitive's
  (dx :count 4 :width 13 :storage 32 :doc "R G B A a pixel to the right, coarse, signed") (dy :count 4 :width 13 :storage 32)
  (zdx :width 22 :storage 32 :doc "the depth's, signed") (zdy :width 22 :storage 32)
  (dz-top :width 16 :storage 32 :doc "the depth's range over a pixel: its top bit alone") (dz-log :width 4 :storage 32 :doc "its log2")
  (seq :width 12 :storage 32 :doc "the primitive's number, modulo 4096, for the noise")
  ;; what the rasterizer gives a pixel
  (x :width 10 :storage 32) (y :width 10 :storage 32)
  (mask :width 8 :storage 32 :doc "the samples it covers (raster.lisp)")
  (step :width 2 :storage 32 :doc "copy mode: which of the four pixels of a step it is")
  (attr :count 4 :width 18 :storage 32 :doc "R G B A at its corner, 9.2 with a sign and room above")
  (st :count 2 :width 16 :storage 32 :doc "S and T, signed, in 1/32 of a texel; divided by W where the primitive has perspective")
  (w :width 16 :storage 32 :doc "signed") (zin :width 22 :storage 32 :doc "the depth at its corner")
  ;; what a stage leaves
  (at :width 20 :storage 32 :doc "its number in the images")
  (z :width 18 :storage 32 :doc "its depth") (cvg :width 4 :storage 32 :doc "the samples it covers, 0 to 8")
  (shade :count 4 :width 8 :storage 32)
  (scaled :count 2 :width 16 :storage 32 :doc "S and T by the tile's shifts, signed")
  (cell :count 2 :width 12 :storage 32 :doc "S and T from the tile's corner: the texel, signed")
  (part :count 2 :width 5 :storage 32 :doc "and how far into it, in 1/32")
  (past :count 2 :width 1 :storage 32 :doc "1: past the tile's other corner")
  (last :count 2 :width 10 :storage 32 :doc "the tile's last texel")
  (frac :count 2 :width 5 :storage 32 :doc "how far the point lies from its texel to the next, in 1/32")
  (tu :count 2 :width 13 :storage 32 :doc "the column of its texel, and of the next")
  (tv :count 2 :width 9 :storage 32 :doc "the row modulo 256, and the next")
  (raw :count 4 :width 16 :storage 32 :doc "the four texels as TMEM has them, or their numbers in the palette; of 32 bits the half in TMEM's upper half")
  (high :count 4 :width 16 :storage 32 :doc "and the half in its lower one: R and G, or U and V")
  (taps :count 16 :width 8 :storage 32
   :doc "the four texels, R G B A each: its own, the next, the one below, that one's next. A YUV one is U V Y Y")
  (tex :count 4 :width 9 :storage 32 :doc "the texel, R G B A; in 2-cycle mode the second tile's")
  (tex0 :count 4 :width 9 :storage 32 :doc "in 2-cycle mode the first tile's")
  (grain :width 12 :storage 32 :doc "the pixel's noise")
  (prev :count 4 :width 9 :storage 32 :doc "the first cycle's result, COMBINED")
  (sum :count 4 :width 9 :storage 32 :doc "the combiner's sums, R G B A")
  (c :count 3 :width 8 :storage 32 :doc "the colour")
  (alpha :width 9 :storage 32 :doc "its alpha: 100h for a full one, until ALPHA")
  (first-alpha :width 8 :storage 32 :doc "the first cycle's alpha, for the alpha test") (key-alpha :width 8 :storage 32)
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
    '(index attributes prim-depth divide shift origin wrap single stored0 texel0 stored1 texel1 stored2 texel2 stored3 texel3
      number0 entry0 number1 entry1 number2 entry2 number3 entry3 filter filter-yuv first-texel second-filter second-filter-yuv
      noise combine combine-first between combine-second clamp keyed keyed-second dither first-alpha alpha
      target unread overflow stored-depth depth-test alpha-test covered first-blend pass round coverage put-colour put-depth
      run run-bytes copy-test copy fill)
    "a pixel's stages, in their order; a stage's place is its number")
  (defun rdp-pixel-stage (name)
    (or (position name *rdp-pixel-stages*)
        (error "no stage ~S of a pixel (the stages: ~{~(~A~)~^ ~})" name *rdp-pixel-stages*)))
  (defun rdp-pixel-encoding (stage command fixed)
    "COMMAND's encoding with STAGE's number for its opcode, its fields in FIXED ((name bits) ...) being BITS, or not them
     where they begin with !"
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
              (unless (= (length (string-left-trim "!" (second f))) (parse-integer token :start (+ colon 1)))
                (error "~S's field ~A is ~A bits, and ~S is given" command (first f) (subseq token (+ colon 1)) (second f))))
            (push (cond ((null f) token) ((char= (char (second f) 0) #\!) (format nil "~A~A" token (second f))) (t (second f)))
                  tokens))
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
    "S and T over W: times W's reciprocal, which a table has for its highest seven bits, on a straight line to the next
     entry; held to 16 bits, and the most there is where W is not above 0"
  (let* ((none (if (or (logbitp 15 (reg w)) (= (reg w) 0)) 1 0)) (w0 (if (= none 1) 1 (logand (reg w) #x7FFF)))
         ;; W's highest bit to bit 14, UP places
         (a (if (< w0 128) 8 0)) (w1 (ash w0 a)) (b (if (< w1 2048) 4 0)) (w2 (ash w1 b))
         (c (if (< w2 8192) 2 0)) (w3 (ash w2 c)) (d (if (< w3 16384) 1 0)) (n (logand (ash w3 d) #x3FFF))
         (up (min 14 (+ a b c d)))
         (p (reg reciprocal (ash n -8))) (next (reg reciprocal (+ (ash n -8) 1)))
         (by (wrap 15 (- p (ash (+ (* (- p next) (logand n 255)) 255) -8)))))
    (set-regs ((st i 2) (if (= none 1)
                            #x7FFF
                            (wrap 16 (max -32768 (min 32767 (ash (* 2 (sext 16 (reg st i)) by) (- (- 14 up)))))))))))

(defmacro tile-shifted (c n)
  "a tile's shift: right by up to ten bits, or left by sixteen less the amount"
  `(let ((c (sext 16 ,c))) (wrap 16 (if (< ,n 11) (ash c (- ,n)) (ash c (logand (- 16 ,n) 7))))))
(defrdpixel shift shift (set-tile)
    "the tile's scale of S and T"
  (set-regs ((scaled 0) (tile-shifted (reg st 0) shifts)) ((scaled 1) (tile-shifted (reg st 1) shiftt))))

(defrdpixel origin origin (set-tile-size)
    "S and T from the tile's corner, and whether they are past the other"
  ;; the corner is in quarters of a texel, S and T in eighths of those
  (let* ((s (sext 16 (reg scaled 0))) (v (sext 16 (reg scaled 1))) (qs (- (ash s -3) sl)) (qv (- (ash v -3) tl)))
    (set-regs ((cell 0) (wrap 12 (ash qs -2))) ((cell 1) (wrap 12 (ash qv -2)))
              ((part 0) (logior (ash (logand qs 3) 3) (logand s 7))) ((part 1) (logior (ash (logand qv 3) 3) (logand v 7)))
              ((past 0) (if (>= (ash s -3) sh) 1 0)) ((past 1) (if (>= (ash v -3) th) 1 0))
              ((last 0) (wrap 10 (- (ash sh -2) (ash sl -2)))) ((last 1) (wrap 10 (- (ash th -2) (ash tl -2)))))))

(defmacro set-wrapped (k file clamp mirror mask row)
  "coordinate K held to the tile where it clamps, then repeated or mirrored every 2^MASK texels: its texel and the next
   one's in FILE. At a mirror's seam the next one is itself; where it repeats, the first. ROW: TMEM's rows count modulo 256"
  `(let* ((held (if (or (= ,clamp 1) (= ,mask 0)) 1 0)) (low (if (logbitp 11 (reg cell ,k)) 1 0))
          (n (sext 12 (reg cell ,k)))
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
     (set-regs ((frac ,k) (if (and (= held 1) (or (= (reg past ,k) 1) (= low 1))) 0 (reg part ,k)))
               ((,file 0) ,(if row 'from '(wrap 12 a))) ((,file 1) (wrap ,(if row 9 12) b)))))
(defrdpixel wrap wrap (set-tile)
    "S and T clamped, repeated or mirrored: the texel, the next one, and how far the point lies between them"
  (progn (set-wrapped 0 tu cs ms masks nil)
         (set-wrapped 1 tv ct mt maskt t)))

;;; ---- the texel ---------------------------------------------------------------------------------------

(defrdpixel single single (set-other-modes (tlut "1-") (quad "0"))
    "point sampling through a palette: the four texels are the one, and only their palettes differ"
  (set-regs ((tu 1) (reg tu 0)) ((tv 1) (reg tv 0))))

(defmacro define-rdp-taps (stage name (command &rest fixed) doc binds &rest values)
  "NAME0 to NAME3 at the stages STAGE0 to STAGE3, one for each of the four texels: K is its number, and in a Set Tile
   its column is U, its row's first word BASE, and ODD is 1 on the rows whose halves are swapped. VALUES is what RAW
   takes, or RAW and HIGH, or the texel's R G B A"
  `(progn
     ,@(loop for k below 4
             collect (subst k 'k
                            `(defrdpixel ,(intern (format nil "~A-~D" name k) :isa.rdp) ,(intern (format nil "~A~D" stage k) :isa.rdp)
                                 (,command ,@fixed)
                                 ,doc
                               (let* (,@(when (eq command 'set-tile)
                                          `((u (reg tu ,(logand k 1))) (v (reg tv ,(ash k -1))) (odd (logand v 1))
                                            (base (+ (* line v) tmem))))
                                      ,@binds)
                                 (declare (ignorable ,@(when (eq command 'set-tile) '(u odd base))))
                                 (set-regs ,@(if (cddr values)
                                                 (loop for v in values for i from (* 4 k) collect `((taps ,i) ,v))
                                                 `(((raw ,k) ,(first values)) ,@(when (rest values) `(((high ,k) ,(second values)))))))))))))

(defmacro tmem-half (n) "TMEM's 16-bit word N" `(let ((n ,n)) (logior (ash (reg tmem (* 2 n)) 8) (reg tmem (+ (* 2 n) 1)))))
(defmacro tmem-nibble (mask)
  `(let ((b (reg tmem (logand (logxor (ash (+ (ash base 4) u) -1) (* 4 odd)) ,mask)))) (if (logbitp 0 u) (logand b 15) (ash b -4))))
(defmacro tmem-byte (mask) `(reg tmem (logand (logxor (+ (ash base 3) u) (* 4 odd)) ,mask)))
(defmacro half-place (mask) `(logand (logxor (+ (ash base 2) u) (* 2 odd)) ,mask))

(define-rdp-taps stored stored-4 (set-tile (format "!001") (size "00"))
  "a texel of 4 bits, the left one of a byte in its high half" ()
  (tmem-nibble #xFFF))
(define-rdp-taps stored stored-8 (set-tile (format "!001") (size "01"))
  "a texel of 8 bits" ()
  (tmem-byte #xFFF))
(define-rdp-taps stored stored-16 (set-tile (format "!001") (size "1-"))
  "a texel of 16 bits; one of 32 that is not RGBA is read so too" ()
  (tmem-half (half-place #x7FF)))
(define-rdp-taps stored stored-32 (set-tile (format "000") (size "11"))
  "an RGBA texel of 32 bits: R and G in TMEM's lower half, B and A in the upper" ((n (half-place #x3FF)))
  (tmem-half (+ n 1024)) (tmem-half n))

(define-rdp-taps stored stored-yuv (set-tile (format "001") (size "10"))
  "a YUV texel: U and V of a pair of texels in TMEM's lower half, each texel's Y in the upper. To the right the next pair's
   U and V count, a step further out" ((far (+ (ash base 3) (if (= (logand k 1) 1) (- (* 2 u) (reg tu 0)) u))))
  (reg tmem (+ 2048 (logand (logxor (+ (ash base 3) u) (* 4 odd)) #x7FF)))
  (tmem-half (logand (logxor (ash far -1) (* 2 odd)) #x3FF)))

(defmacro expanded5 (h lsb) "five bits of H as eight" `(let ((f (ldb (byte 5 ,lsb) ,h))) (logior (ash f 3) (ash f -2))))
(defmacro byte-of (x n) `(ldb (byte 8 ,(* 8 n)) ,x))
(defmacro nibble-of (x n) "a digit of X as eight bits" `(* 17 (ldb (byte 4 ,(* 4 n)) ,x)))

(define-rdp-taps texel rgba (set-tile (format "000"))
  "RGBA: 8 8 8 8, 5 5 5 1; with fewer bits an intensity in all four" ((h (reg raw k)) (g (reg high k)))
  (case size (0 (nibble-of h 0)) (1 (byte-of h 0)) (2 (expanded5 h 11)) (t (byte-of g 1)))
  (case size (0 (nibble-of h 0)) (1 (byte-of h 0)) (2 (expanded5 h 6)) (t (byte-of g 0)))
  (case size (0 (nibble-of h 0)) (1 (byte-of h 0)) (2 (expanded5 h 1)) (t (byte-of h 1)))
  (case size (0 (nibble-of h 0)) (1 (byte-of h 0)) (2 (if (logbitp 0 h) 255 0)) (t (byte-of h 0))))
(define-rdp-taps texel ci (set-tile (format "010"))
  "a palette's number where no palette is asked for: with 4 bits the tile's palette above it"
  ((h (reg raw k)) (n (if (= size 0) (logior (ash palette 4) (logand h 15)) (byte-of h 0))) (top (if (< size 2) n (byte-of h 1))))
  top n top n)
(define-rdp-taps texel ia (set-tile (format "011"))
  "IA: 8 8, 4 4, 3 1"
  ((h (reg raw k))
   (i (case size
        (0 (logior (ash (logand h 14) 4) (ash (logand h 14) 1) (ash (logand h 14) -2))) (1 (nibble-of h 1)) (t (byte-of h 1))))
   (a (case size (0 (if (logbitp 0 h) 255 0)) (1 (nibble-of h 0)) (t (byte-of h 0)))))
  ;; 32 bits of IA have no meaning of their own: G is the low byte
  i (if (= size 3) a i) i a)
(define-rdp-taps texel i (set-tile (format "1--"))
  "I, and the formats 5 to 7, which do not exist"
  ((h (reg raw k)) (n (if (= size 0) (nibble-of h 0) (byte-of h 0))) (top (if (< size 2) n (byte-of h 1))))
  top n top n)

(define-rdp-taps texel yuv (set-tile (format "001") (size "10"))
  "YUV: U and V are 80h too high until the filter's end, which their differences do not see" ((h (reg raw k)) (g (reg high k)))
  (byte-of g 1) (byte-of g 0) (byte-of h 0) (byte-of h 0))

(define-rdp-taps number number-4 (set-tile (format "!001") (size "00"))
  "a texel's entry in the palettes, the tile's palette above it; TMEM's lower half holds the texels" ()
  (logior (ash palette 4) (tmem-nibble #x7FF)))
(define-rdp-taps number number-8 (set-tile (format "!001") (size "01"))
  "the same of 8 bits" ()
  (tmem-byte #x7FF))
(define-rdp-taps number number-16 (set-tile (format "!001") (size "1-"))
  "of 16 bits and more, the high byte" ()
  (ash (tmem-half (half-place #x3FF)) -8))

(defmacro entry-word (k)
  "the entry RAW K: each has four copies in TMEM's upper half, one for each texel, in the other order in the filter's
   upper triangle"
  `(tmem-half (+ 1024 (* 4 (logand (reg raw ,k) 255)) (if (>= (+ (reg frac 0) (reg frac 1)) 32) ,(- 3 k) ,k))))
(define-rdp-taps entry entry-rgba (set-other-modes (tlut "10"))
  "the palette's colour, 5 5 5 1" ((h (entry-word k)))
  (expanded5 h 11) (expanded5 h 6) (expanded5 h 1) (if (logbitp 0 h) 255 0))
(define-rdp-taps entry entry-ia (set-other-modes (tlut "11"))
  "the palette's colour, 8 8" ((h (entry-word k)))
  (byte-of h 1) (byte-of h 1) (byte-of h 1) (byte-of h 0))

(defmacro tap (k i) "channel I of the texel K" `(reg taps ,(+ (* 4 k) i)))
(defmacro with-triangle ((yuv) &body body)
  "BODY with the point's place in the square of the four texels, S and V, and UPPER 1 in the triangle away from its first
   corner; MIDDLE 1 at the centre where MID asks for the four. A YUV tile's U and V have their own, CS, CUPPER, CMIDDLE:
   a pair of texels is their step"
  `(let* ((s (reg frac 0)) (v (reg frac 1)) (upper (if (>= (+ s v) 32) 1 0))
          (middle (if (and (= mid 1) (= s 16) (= v 16)) 1 0))
          ,@(when yuv
              '((cs (logior (ash s -1) (* 16 (logand (reg tu 0) 1)))) (cupper (if (>= (+ cs v) 32) 1 0))
                (cmiddle (if (and (= mid 1) (= cs 16) (= v 16)) 1 0)))))
     (declare (ignorable middle ,@(when yuv '(cmiddle))))
     ,@body))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun of-channel (yuv i form)
    "FORM for channel I: in a YUV tile S, UPPER and MIDDLE are U's and V's own"
    (if (and yuv (< i 2)) (sublis '((s . cs) (upper . cupper) (middle . cmiddle)) form) form))
  (defun too-high (yuv i) "what channel I is too high" (if (and yuv (< i 2)) 128 0)))

(defmacro three-taps (yuv i)
  "channel I of three of the four texels by their distance: the point's corner of the square and its two neighbours; at
   the very middle of the four"
  (of-channel yuv i
    `(- (cond ((= middle 1)
               (+ (tap 3 ,i) (ash (+ (tap 0 ,i) (tap 1 ,i) (tap 2 ,i) (* -3 (tap 3 ,i)) 2) -2)))
              ((= upper 1)
               (+ (tap 3 ,i) (ash (+ (* (- 32 s) (- (tap 2 ,i) (tap 3 ,i))) (* (- 32 v) (- (tap 1 ,i) (tap 3 ,i))) 16) -5)))
              (t (+ (tap 0 ,i) (ash (+ (* s (- (tap 1 ,i) (tap 0 ,i))) (* v (- (tap 2 ,i) (tap 0 ,i))) 16) -5))))
        ,(too-high yuv i))))
(defmacro weighed-taps (yuv i)
  "the same with the first cycle's texel: its R and G are the weights, and its B is added"
  (of-channel yuv i
    `(+ (sext 9 (reg tex0 2))
        (ash (cond ((= middle 1)
                    (+ (* (sext 9 (reg tex0 0)) (- (tap 2 ,i) (tap 3 ,i))) (* (sext 9 (reg tex0 1)) (- (tap 1 ,i) (tap 3 ,i)))
                       (* 64 (- (tap 0 ,i) (tap 3 ,i) 1)) #xC0))
                   ((= upper 1)
                    (+ (* (sext 9 (reg tex0 0)) (- (tap 2 ,i) (tap 3 ,i))) (* (sext 9 (reg tex0 1)) (- (tap 1 ,i) (tap 3 ,i))) #x80))
                   (t (+ (* (sext 9 (reg tex0 0)) (- (tap 1 ,i) (tap 0 ,i))) (* (sext 9 (reg tex0 1)) (- (tap 2 ,i) (tap 0 ,i))) #x80)))
             -8))))
(defmacro nearest-tap (yuv i) "channel I of the corner of the point's triangle"
  (of-channel yuv i `(- (if (= upper 1) (tap 3 ,i) (tap 0 ,i)) ,(too-high yuv i))))

(defmacro factor (n) "K0 to K3 as a fraction of 8 bits: 2 K + 1" `(+ (* 2 (sext 9 (reg k ,n))) 1))
(defmacro set-converted (u v y)
  "the colour convert unit: R = Y + K0 V, G = Y + K1 U + K2 V, B = Y + K3 U"
  `(let* ((cu ,u) (cv ,v) (cy ,y))
     (set-regs ((tex 0) (wrap 9 (+ cy (ash (+ (* (factor 0) cv) #x80) -8))))
               ((tex 1) (wrap 9 (+ cy (ash (+ (* (factor 1) cu) (* (factor 2) cv) #x80) -8))))
               ((tex 2) (wrap 9 (+ cy (ash (+ (* (factor 3) cu) #x80) -8))))
               ((tex 3) (wrap 9 cy)))))

(defmacro define-rdp-filters (stage names yuv filters converts)
  "the texel of one cycle from the four, of a YUV tile where YUV: NAMES its instructions at STAGE. The bits FILTERS of Set
   Other Modes let the filter work, CONVERTS the colour convert unit in its place. A palette has four texels where only
   one is asked for, so point sampling is what is left without it"
  (destructuring-bind (point three convert-point convert-three) names
    `(progn
       (defrdpixel ,point ,stage (set-other-modes (tlut "0-") (quad "0") ,@filters)
           "point sampling: the texel itself"
         (set-regs ,@(loop for i below 4 collect `((tex ,i) (wrap 9 (- (tap 0 ,i) ,(too-high yuv i)))))))
       (defrdpixel ,three ,stage (set-other-modes ,@filters)
           "the texels around the point"
         (with-triangle (,yuv) (set-regs ((tex i 4) (wrap 9 (three-taps ,yuv i))))))
       (defrdpixel ,convert-point ,stage (set-other-modes (tlut "0-") (quad "0") ,@converts)
           "point sampling through the colour convert unit"
         (set-converted (- (tap 0 0) ,(too-high yuv 0)) (- (tap 0 1) ,(too-high yuv 1)) (tap 0 2)))
       (defrdpixel ,convert-three ,stage (set-other-modes ,@converts)
           "the same of the corner that is nearest, for U and V in their own triangle"
         (with-triangle (,yuv)
           (set-converted (nearest-tap ,yuv 0) (nearest-tap ,yuv 1) (nearest-tap ,yuv 2)))))))
(define-rdp-filters filter (point-0 three-0 convert-point-0 convert-three-0) nil ((bilerp0 "1")) ((bilerp0 "0")))
(define-rdp-filters filter-yuv (yuv-point-0 yuv-three-0 yuv-convert-point-0 yuv-convert-three-0) t ((bilerp0 "1")) ((bilerp0 "0")))
(define-rdp-filters second-filter (point-1 three-1 convert-point-1 convert-three-1) nil
  ((bilerp1 "1") (convert1 "0")) ((bilerp1 "0") (convert1 "0")))
(define-rdp-filters second-filter-yuv (yuv-point-1 yuv-three-1 yuv-convert-point-1 yuv-convert-three-1) t
  ((bilerp1 "1") (convert1 "0")) ((bilerp1 "0") (convert1 "0")))

(defmacro define-rdp-again (stage names yuv)
  "convert one, in the second cycle: NAMES are the filter with the first cycle's texel for its weights, that texel's B
   alone, and that texel through the colour convert unit"
  `(progn
     (defrdpixel ,(first names) ,stage (set-other-modes (bilerp1 "1") (convert1 "1"))
         "convert one: the filter's weights are the first cycle's texel"
       (with-triangle (,yuv) (set-regs ((tex i 4) (wrap 9 (weighed-taps ,yuv i))))))
     (defrdpixel ,(second names) ,stage (set-other-modes (tlut "0-") (quad "0") (bilerp1 "1") (convert1 "1"))
         "convert one, point sampling: the first cycle's B in all four"
       (set-regs ((tex i 4) (reg tex0 2))))
     (defrdpixel ,(third names) ,stage (set-other-modes (bilerp1 "0") (convert1 "1"))
         "convert one: the first cycle's texel through the colour convert unit"
       (set-converted (sext 9 (reg tex0 0)) (sext 9 (reg tex0 1)) (sext 9 (reg tex0 2))))))
(define-rdp-again second-filter (again-three again-blue again-convert) nil)
(define-rdp-again second-filter-yuv (yuv-again-three yuv-again-blue yuv-again-convert) t)

(defrdpixel first-texel first-texel (set-other-modes (cycle "01"))
    "2-cycle mode: the first tile's texel is kept, and the texel's rules run once more for the next tile"
  (set-regs ((tex0 i 4) (reg tex i))))

;;; ---- noise, the combiner and the dither ----------------------------------------------------------------

(defrdpixel noise noise (set-other-modes)
    "STAND-IN for the chip's noise (pixel.lisp, NOISE-OF): one number for the combiner, the dithers and the alpha test"
  (set-regs (grain (noise-of (reg seq) (reg x) (reg y)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun combiner-texels (cycle)
    "the files of COMBINED (nil: 0), TEXEL0 and TEXEL1 in CYCLE: the only one of 1-cycle mode, where both texels are the
     one, or the first or the second of two; in the second the two texels have changed places"
    (ecase cycle (:one '(nil tex tex)) (:first '(nil tex0 tex)) (:second '(prev tex tex0))))
  (defun combiner-colour (cycle slot i)
    "the cases of a selector of the combiner's input SLOT (:a :b :c :d), channel I"
    (destructuring-bind (combined texel0 texel1) (combiner-texels cycle)
      `(,@(when combined `((0 (reg ,combined ,i))))
        (1 (reg ,texel0 ,i)) (2 (reg ,texel1 ,i)) (3 (channel (reg prim) ,i)) (4 (reg shade ,i)) (5 (channel (reg env) ,i))
        ,@(ecase slot
            (:a '((6 #x100) (7 (noise-combiner (reg grain)))))
            (:b `((6 (reg key-center ,i)) (7 (reg k 4))))
            (:c `((6 (reg key-scale ,i)) ,@(when combined `((7 (reg ,combined 3)))) (8 (reg ,texel0 3)) (9 (reg ,texel1 3))
                  (10 (channel (reg prim) 3)) (11 (reg shade 3)) (12 (channel (reg env) 3)) (14 (reg prim-lod)) (15 (reg k 5))))
            (:d '((6 #x100))))
        (t 0)))))
(defmacro combiner-in (cycle slot i selector) `(case ,selector ,@(combiner-colour cycle slot i)))
(defmacro combiner-alpha (cycle selector)
  (destructuring-bind (combined texel0 texel1) (combiner-texels cycle)
    `(case ,selector ,@(when combined `((0 (reg ,combined 3)))) (1 (reg ,texel0 3)) (2 (reg ,texel1 3))
       (3 (channel (reg prim) 3)) (4 (reg shade 3)) (5 (channel (reg env) 3)) (6 #x100) (t 0))))
(defmacro combiner-factor (cycle selector) "the alpha's C: it has no COMBINED and no one"
  `(case ,selector (0 0) (6 (reg prim-lod)) (t (combiner-alpha ,cycle ,selector))))
(defmacro wide9 (v) "A, B or D: nine bits, below 0 from 180h on" `(let ((n (logand ,v #x1FF))) (if (>= n #x180) (- n #x200) n)))
(defmacro with-combined ((a b c d) &body body)
  "BODY with COMBINED, (A - B) C + D and a half, C in 1/256, and COMBINED-BELOW, the 8 bits below it. The product is made
   of two: by C's upper bits and by its lower four, so that no number in it has more than 16"
  `(let* ((x (- (wide9 ,a) (wide9 ,b))) (c (sext 9 ,c)) (p (* x (ash c -4))) (q (+ (* x (logand c 15)) #x80))
          (combined (+ (ash (+ p (ash q -4)) -4) (wide9 ,d))) (combined-below (logand (+ (* 16 p) q) 255)))
     (declare (ignorable combined-below))
     ,@body))
(defmacro set-combined (cycle a b c d aa ab ac ad)
  `(set-regs ((sum i 3) (with-combined ((combiner-in ,cycle :a i ,a) (combiner-in ,cycle :b i ,b) (combiner-in ,cycle :c i ,c)
                                        (combiner-in ,cycle :d i ,d))
                          (wrap 9 combined)))
             ((sum 3) (with-combined ((combiner-alpha ,cycle ,aa) (combiner-alpha ,cycle ,ab) (combiner-factor ,cycle ,ac)
                                      (combiner-alpha ,cycle ,ad))
                        (wrap 9 combined)))))

(defrdpixel combine combine (set-combine)
    "1-cycle mode: (A - B) C + D, on the second cycle's selectors; the LOD fraction is 0 (+GAP-LOD+)"
  (set-combined :one a1 b1 c1 d1 aa1 ab1 ac1 ad1))
(defrdpixel combine-first combine-first (set-combine)
    "the first of two cycles"
  (set-combined :first a0 b0 c0 d0 aa0 ab0 ac0 ad0))
(defrdpixel between between (set-other-modes (cycle "01"))
    "the first cycle's result, for the second"
  (set-regs ((prev i 4) (reg sum i))))
(defrdpixel combine-second combine-second (set-combine)
    "the second"
  (set-combined :second a1 b1 c1 d1 aa1 ab1 ac1 ad1))

(defrdpixel clamp clamp (set-other-modes)
    "the sums as a colour and an alpha; a full alpha is 100h"
  (let ((a (clamped9 (reg sum 3))))
    (set-regs ((c i 3) (clamped9 (reg sum i)))
              (alpha (if (= a 255) #x100 a)))))

(defmacro set-keyed (cycle)
  "the chroma key after the last cycle: its alpha is how far the channels of the combiner's sum, with the bits below them,
   lie inside the key at least, from the width down; its colour is the combiner's input A"
  (flet ((n (i) (intern (format nil "N~D" i) :isa.rdp)) (in (i) (intern (format nil "IN~D" i) :isa.rdp)))
    `(let* (,@(loop for i below 3
                    collect `(,(n i) (with-combined ((combiner-in ,cycle :a ,i a1) (combiner-in ,cycle :b ,i b1) (combiner-in ,cycle :c ,i c1)
                                                     (combiner-in ,cycle :d ,i d1))
                                       (+ (* 256 (sext 9 combined)) combined-below)))
                    collect `(,(in i) (+ (* 16 (reg key-width ,i))
                                         (if (> ,(n i) 0) (if (= (logand ,(n i) 15) 8) (- 16 ,(n i)) (- ,(n i))) ,(n i))))))
       (set-regs (key-alpha (max 0 (min 255 ,@(loop for i below 3 collect (in i)))))
                 ((c i 3) (clamped9 (combiner-in ,cycle :a i a1)))))))
(defrdpixel keyed keyed (set-combine) "the chroma key" (set-keyed :one))
(defrdpixel keyed-second keyed-second (set-combine) "the same in 2-cycle mode" (set-keyed :second))

(defmacro dither-of (rows)
  "the pixel's entry of a matrix whose four rows are ROWS, a digit a pixel from the right"
  `(logand (ash (case (logand (reg y) 3) (0 ,(first rows)) (1 ,(second rows)) (2 ,(third rows)) (t ,(fourth rows)))
                (- (* 4 (logand (reg x) 3))))
           7))
(defrdpixel dither dither (set-other-modes)
    "what is dithered with: the magic square or Bayer's matrix, noise, or 7, which changes nothing; for the alpha the
     same, its complement, noise, or 0"
  (let* ((p (if (= (logand rgbdither 1) 0) (dither-of (#x7160 #x3524 #x4253 #x0617)) (dither-of (#x5140 #x1504 #x6273 #x2637)))))
    (set-regs (dc (case rgbdither (2 (noise-colour (reg grain))) (3 #x1FF) (t (* p #x49))))
              (da (case alphadither (0 p) (1 (- 7 p)) (2 (noise-alpha (reg grain))) (t 0))))))

(defmacro covered-share (alpha) "ALPHA (100h: full) of the coverage" `(ash (+ (* ,alpha (reg cvg)) 4) -3))
(defrdpixel first-alpha first-alpha (set-other-modes (cycle "01"))
    "2-cycle mode: the alpha test takes the first cycle's alpha, dithered or from the coverage as the pixel's own"
  (let* ((n (clamped9 (reg prev 3))) (a (if (= n 255) #x100 n)))
    (set-regs (first-alpha (min 255 (if (= alphacvg 0) (+ a (reg da)) (if (= cvgalpha 1) (covered-share a) (* 32 (reg cvg)))))))))

(defrdpixel alpha alpha (set-other-modes)
    "coverage x alpha: the alpha takes its share of the coverage; alpha from coverage: the coverage is the alpha;
     else the key's, or the alpha dithered"
  (let* ((share (covered-share (reg alpha)))
         (n (if (= cvgalpha 1) (logand (ash share -5) 15) (reg cvg))))
    (set-regs (cvg n)
              (alpha (min 255 (if (= alphacvg 1)
                                  (if (= cvgalpha 1) share (ash n 5))
                                  (if (= key 1) (reg key-alpha) (+ (reg alpha) (reg da)))))))))

;;; ---- what is there, and the tests --------------------------------------------------------------------

(defmacro with-half ((p there n) &body body)
  "BODY with P the number N of a halfword of RDRAM, modulo its 16 MiB, and THERE 1 where RDRAM has it"
  `(let* ((h (wrap 23 ,n)) (,p (logand h #x3FFFFF)) (,there (if (< h (ash (reg size) -1)) 1 0)))
     ,@body))
(defmacro with-image ((p there) addr &body body) "BODY with the pixel's halfword of the image at ADDR"
  `(with-half (,p ,there (+ (ash ,addr -1) (reg at))) ,@body))
(defmacro with-pair-of-halves (addr &body body)
  "BODY with P, Q the two halfwords of the pixel of a 32-bit image at ADDR, an even one, and P-THERE, Q-THERE"
  `(with-half (p p-there (+ (ash ,addr -1) (* 2 (reg at))))
     (with-half (q q-there (+ (ash ,addr -1) (* 2 (reg at)) 1)) ,@body)))
(defmacro with-byte-of-image (addr &body body)
  "BODY with P the halfword that has the pixel's byte of an 8-bit image at ADDR, LOW 1 where it is the second, THERE"
  `(let ((low (logand (+ ,addr (reg at)) 1))) (with-half (p there (ash (+ ,addr (reg at)) -1)) ,@body)))

(defrdpixel target-rgba16 target (set-color-image (format "000") (size "-0"))
    "the colour image's pixel, 5 5 5, and the coverage stored with it: its low bit and the two hidden ones. One of 4 bits
     is not described (+GAP-IMAGE4+), and is taken for one of 16"
  (with-image (p there) addr
    (let* ((h (if (= there 1) (reg colour p) 0)) (k (if (= there 1) (reg colour-bits p) 0)))
      (set-regs ((mem 0) (* 8 (ldb (byte 5 11) h))) ((mem 1) (* 8 (ldb (byte 5 6) h))) ((mem 2) (* 8 (ldb (byte 5 1) h)))
                (mcvg (logior (* 4 (logand h 1)) k))))))

(defrdpixel target-16 target (set-color-image (format "!000") (size "-0"))
    "a 16-bit image that is not RGBA: its high byte, and the coverage"
  (with-image (p there) addr
    (let* ((h (if (= there 1) (reg colour p) 0)) (k (if (= there 1) (reg colour-bits p) 0)))
      (set-regs ((mem i 3) (ash h -8)) (mcvg (logior (* 4 (logand h 1)) k))))))

(defrdpixel target-32 target (set-color-image (size "11"))
    "a 32-bit image: 8 8 8, and the coverage in the top of the last byte"
  (with-pair-of-halves addr
    (let* ((there (if (and (= p-there 1) (= q-there 1)) 1 0))
           (h (if (= there 1) (reg colour p) 0)) (k (if (= there 1) (reg colour q) 0)))
      (set-regs ((mem 0) (ash h -8)) ((mem 1) (logand h 255)) ((mem 2) (ash k -8)) (mcvg (ldb (byte 3 5) k))))))

(defrdpixel target-8 target (set-color-image (size "01"))
    "an 8-bit image; it has no coverage, which counts as full"
  (with-byte-of-image addr
    (let ((h (if (= there 1) (reg colour p) 0)))
      (set-regs ((mem i 3) (if (= low 1) (logand h 255) (ash h -8))) (mcvg 7)))))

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
          ;; the chip ORs the two and takes the top bit, which is the higher one's
          (top (max (reg dz-top) range))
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
  `(let* ((past (if (= (reg there) 0) 1 0)) (n (reg dz-log)))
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

(defmacro threshold () '(if (= noisecmp 1) (noise-threshold (reg grain)) (channel (reg blend) 3)))
(defrdpixel alpha-test alpha-test (set-other-modes (cycle "00") (acmp "1"))
    "an alpha below the blend colour's, or below noise, is not drawn"
  (set-regs (keep (if (< (reg alpha) (threshold)) 0 (reg keep)))))
(defrdpixel alpha-test-first alpha-test (set-other-modes (cycle "01") (acmp "1"))
    "in 2-cycle mode the first cycle's"
  (set-regs (keep (if (< (reg first-alpha) (threshold)) 0 (reg keep)))))

(defrdpixel covered covered (set-other-modes (aa "0"))
    "without antialiasing the first sample decides"
  (set-regs (keep (if (logbitp 7 (reg mask)) (reg keep) 0))))

(defrdpixel covered-in-part covered (set-other-modes (aa "1"))
    "with it any sample does"
  (set-regs (keep (if (= (reg cvg) 0) 0 (reg keep)))))

;;; ---- the colour written ------------------------------------------------------------------------------

(defmacro blender-colour (selector i)
  `(case ,selector (0 (reg c ,i)) (1 (reg mem ,i)) (2 (channel (reg blend) ,i)) (t (channel (reg fog) ,i))))
(defmacro with-weights ((a b) &body body)
  "BODY with the blender's weights WA and WB, five bits each, by the selectors A: the pixel's alpha, the fog's, the
   shade's dithered one, or 0; and B: the rest to one, what is there, full, or 0. With what is there they are shifted by
   the ranges of depth. FULL: the pixel's own alpha is, and stands alone"
  `(let* ((fa (case ,a (0 (min 255 (reg alpha))) (1 (channel (reg fog) 3)) (2 (min 255 (+ (reg shade 3) (reg da)))) (t 0)))
          (fb (case ,b (0 (- 255 fa)) (1 (* 32 (reg mcvg))) (2 255) (t 0)))
          (wa (if (= ,b 1) (logand (ash fa (- (+ (reg less-a) 3))) #x3C) (ash fa -3)))
          (wb (if (= ,b 1) (logior (ash fb (- (+ (reg less-b) 3))) 3) (ash fb -3)))
          (full (if (and (= ,a 0) (= ,b 0) (>= (reg alpha) 255)) 1 0)))
     (declare (ignorable full))
     ,@body))
(defmacro weighed (p m i) "P A + M (B + 1)" `(+ (* (blender-colour ,p ,i) wa) (* (blender-colour ,m ,i) (+ wb 1))))

(defrdpixel first-blend first-blend (set-other-modes (cycle "01"))
    "the first of two cycles: (P A + M B) / 32, always; the second has it for the pixel's colour"
  (with-weights (a0 b0) (set-regs ((c i 3) (logand (ash (weighed p0 m0 i) -5) 255)))))

(defmacro written-p () "colour on coverage: only a pixel that completes the one there gives its colour"
  '(or (= oncvg 0) (= (reg over) 1)))
(defmacro define-rdp-blends (cycle names p a m b)
  "the last cycle of the blender in the mode CYCLE, on its selectors P A M B: NAMES without blending, forced, divided"
  `(progn
     (defrdpixel ,(first names) pass (set-other-modes (cycle ,cycle) (force "0") (aa "0"))
         "no blending: P as it is, or M"
       (set-regs ((c i 3) (if (written-p) (blender-colour ,p i) (blender-colour ,m i)))))
     (defrdpixel ,(second names) pass (set-other-modes (cycle ,cycle) (force "1"))
         "(P A + M B) / 32; where the alpha is full and only the pixel's own, P"
       (with-weights (,a ,b)
         (set-regs ((c i 3) (cond ((not (written-p)) (blender-colour ,m i))
                                  ((= full 1) (blender-colour ,p i))
                                  (t (logand (ash (weighed ,p ,m i) -5) 255)))))))
     (defrdpixel ,(third names) pass (set-other-modes (cycle ,cycle) (force "0") (aa "1"))
         "(P A + M B) / (A + B) by the chip's divider, where the pixel blends"
       (with-weights (,a ,b)
         (let ((by (* 2048 (+ (ash wa -2) (ash wb -2) 1))))
           (set-regs ((c i 3) (cond ((not (written-p)) (blender-colour ,m i))
                                    ((or (= full 1) (= (reg mix) 0)) (blender-colour ,p i))
                                    (t (reg divider (logand (+ by (logand (ash (weighed ,p ,m i) -2) #x7FF)) #x7FFF)))))))))))
(define-rdp-blends "00" (pass blend-forced blend-divided) p0 a0 m0 b0)
(define-rdp-blends "01" (pass-second blend-forced-second blend-divided-second) p1 a1 m1 b1)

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

(defrdpixel put-rgba16 put-colour (set-color-image (format "000") (size "-0"))
    "the pixel, 5 5 5, and its coverage"
  (with-image (p there) addr
    (let* ((h (logior (ash (ash (reg c 0) -3) 11) (ash (ash (reg c 1) -3) 6) (ash (ash (reg c 2) -3) 1) (ash (reg final) -2)))
           (k (logand (reg final) 3)))
      (when (and (= (reg keep) 1) (= there 1))
        (set-reg colour p h) (set-reg colour-bits p k)))))

(defrdpixel put-16 put-colour (set-color-image (format "!000") (size "-0"))
    "R, and the coverage below it"
  (with-image (p there) addr
    (let ((h (logior (ash (reg c 0) 8) (ash (reg final) 5))))
      (when (and (= (reg keep) 1) (= there 1))
        (set-reg colour p h) (set-reg colour-bits p 0)))))

(defrdpixel put-32 put-colour (set-color-image (size "11"))
    "8 8 8, and the coverage; G's lowest bit is both hidden bits of its halfword"
  (with-pair-of-halves addr
    (let* ((h (logior (ash (reg c 0) 8) (reg c 1))) (k (logior (ash (reg c 2) 8) (ash (reg final) 5))) (n (* 3 (logand h 1))))
      (when (and (= (reg keep) 1) (= p-there 1)) (set-reg colour p h) (set-reg colour-bits p n))
      (when (and (= (reg keep) 1) (= q-there 1)) (set-reg colour q k) (set-reg colour-bits q 0)))))

(defmacro set-byte-of-image (addr value)
  "VALUE as the pixel's byte; the second byte of a halfword has its lowest bit as both hidden bits"
  `(with-byte-of-image ,addr
     (let* ((byte ,value) (old (reg colour p)) (bits (reg colour-bits p))
            (h (if (= low 1) (logior (logand old #xFF00) byte) (logior (logand old 255) (ash byte 8))))
            (k (if (= low 1) (* 3 (logand byte 1)) bits)))
       (when (and (= (reg keep) 1) (= there 1))
         (set-reg colour p h) (set-reg colour-bits p k)))))
(defrdpixel put-8 put-colour (set-color-image (size "01"))
    "R in the pixel's byte"
  (set-byte-of-image addr (reg c 0)))

(defrdpixel put-depth put-depth (set-z-image)
    "the depth as the Z image's float, and the log2 of the pixel's range"
  (with-image (p there) addr
    (let* ((z (reg z))
           (e (cond ((< z #x20000) 0) ((< z #x30000) 1) ((< z #x38000) 2) ((< z #x3C000) 3) ((< z #x3E000) 4)
                    ((< z #x3F000) 5) ((< z #x3F800) 6) (t 7)))
           (n (reg dz-log))
           (m (logand (ash (- z (- #x40000 (ash #x40000 (- e)))) (- (if (< e 6) (- 6 e) 0))) #x7FF))
           (h (logior (ash e 13) (ash m 2) (ash n -2))) (k (logand n 3)))
      (when (and (= (reg keep) 1) (= there 1))
        (set-reg depth p h) (set-reg depth-bits p k)))))

;;; ---- copy and fill mode --------------------------------------------------------------------------------

(defmacro set-run (column)
  "the texel in COLUMN of the tile's row, repeated or mirrored but never held; COLUMN of S, the first texel of the step.
   There is no way between two texels"
  `(let* ((s (sext 12 (reg cell 0))) (v (sext 12 (reg cell 1))) (u ,column))
     (set-regs ((tu 0) (wrap 13 (repeated u ms masks))) ((tv 0) (logand (repeated v mt maskt) 255)) ((frac i 2) 0))))
(defmacro repeated (c mirror mask)
  "the texel C of a row that repeats every 2^MASK texels, every other time backwards where MIRROR is"
  `(let* ((c ,c) (n (min ,mask 10)) (odd (if (= ,mirror 1) (logand (ash c (- n)) 1) 0)))
     (if (= ,mask 0) c (logand (if (= odd 1) (lognot c) c) (- (ash 1 n) 1)))))
(defrdpixel run run (set-tile (format "!001"))
    "copy mode moves on by four pixels: a pixel's texel is the first one's plus its place among them"
  (set-run (+ s (reg step))))
(defrdpixel run-bytes run-bytes (set-tile (format "!001") (size "01"))
    "of 8 bits without a palette: that and the third one's, then the even texels of two words"
  (set-run (case (reg step) (0 s) (1 (+ s 2)) (2 (* 2 (ash (+ s 2) -1))) (t (* 2 (ash (+ s 3) -1))))))

(defrdpixel copy-test copy-test (set-other-modes (cycle "10") (acmp "1"))
    "with alpha compare a texel of alpha 0 is not written"
  (set-regs (keep (if (= (reg taps 3) 0) 0 (reg keep)))))

(defrdpixel copy-16 copy (set-color-image (size "10"))
    "the texel, 5 5 5 1, and its last bit as both hidden bits"
  (with-image (p there) addr
    (let* ((bit (ash (reg taps 3) -7)) (k (* 3 bit))
           (h (logior (ash (ash (reg taps 0) -3) 11) (ash (ash (reg taps 1) -3) 6) (ash (ash (reg taps 2) -3) 1) bit)))
      (when (and (= (reg keep) 1) (= there 1))
        (set-reg colour p h) (set-reg colour-bits p k)))))
(defrdpixel copy-8 copy (set-color-image (size "01"))
    "the texel's R"
  (set-byte-of-image addr (reg taps 0)))

(defrdpixel fill-16 fill (set-color-image (size "-0"))
    "fill mode: the fill register's two halves in turn, their lowest bit as both hidden bits. An image of 4 bits is taken
     for one of 16 (+GAP-IMAGE4+)"
  (with-image (p there) addr
    (let* ((h (if (= (logand (reg at) 1) 1) (logand (reg fill) #xFFFF) (ash (reg fill) -16))) (k (* 3 (logand h 1))))
      (when (= there 1) (set-reg colour p h) (set-reg colour-bits p k)))))
(defrdpixel fill-32 fill (set-color-image (size "11"))
    "the whole register"
  (with-pair-of-halves addr
    (let* ((h (ash (reg fill) -16)) (k (logand (reg fill) #xFFFF)) (m (* 3 (logand h 1))) (n (* 3 (logand k 1))))
      (when (= p-there 1) (set-reg colour p h) (set-reg colour-bits p m))
      (when (= q-there 1) (set-reg colour q k) (set-reg colour-bits q n)))))
(defrdpixel fill-8 fill (set-color-image (size "01"))
    "its four bytes in turn, the highest first"
  (set-byte-of-image addr (logand (ash (reg fill) (- (* 8 (- 3 (logand (reg at) 3))))) 255)))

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

(defun rdp-tile-word (p k)
  "the Set Tile that made the tile K as it is"
  (declare (type rdpx p) (type (unsigned-byte 3) k))
  (rdp-command set-tile
    (format (aref (rdp-t-format p) k)) (size (aref (rdp-t-size p) k)) (line (aref (rdp-t-line p) k))
    (tmem (aref (rdp-t-tmem p) k)) (tile k) (palette (aref (rdp-t-palette p) k))
    (ct (aref (rdp-t-clamp-t p) k)) (mt (aref (rdp-t-mirror-t p) k)) (maskt (aref (rdp-t-mask-t p) k))
    (shiftt (aref (rdp-t-shift-t p) k)) (cs (aref (rdp-t-clamp-s p) k)) (ms (aref (rdp-t-mirror-s p) k))
    (masks (aref (rdp-t-mask-s p) k)) (shifts (aref (rdp-t-shift-s p) k))))
(defun rdp-corners-word (p k)
  "and its Set Tile Size"
  (declare (type rdpx p) (type (unsigned-byte 3) k))
  (rdp-command set-tile-size (sl (aref (rdp-t-sl p) k)) (tl (aref (rdp-t-tl p) k)) (tile k)
                             (sh (aref (rdp-t-sh p) k)) (th (aref (rdp-t-th p) k))))

(defun rdp-pixel-program (p tile)
  "the program of a primitive of P's render state whose first tile is TILE -> its words; a rule that the state switches
   off has none. What the primitive gives (DX, DY, ZDX, ZDY, DZ-TOP, DZ-LOG, SEQ) is RDP-PIXEL-BEGIN's"
  (declare (type rdpx p) (type u8 tile))
  (let* ((om (rdp-other-modes p)) (n 0) (two (= (ldb (byte 2 52) om) 1))
         (modes (logior (rdp-command set-other-modes) om)) (mux (logior (rdp-command set-combine) (rdp-combine p)))
         (image (rdp-command set-color-image (format (rdp-ci-format p)) (size (rdp-ci-size p)) (width (- (rdp-ci-width p) 1))
                             (addr (rdp-ci-addr p))))
         (z-image (rdp-command set-z-image (addr (rdp-z-image p)))))
    (declare (type u64 om modes mux image z-image) (type u32 n))
    (dotimes (i 6) (setf (aref (rdpx-k p) i) (logand (aref (rdp-convert p) i) #x1FF)))
    (macrolet ((stage (name word)
                 `(setf (aref (rdpx-words p) n) (dpb ,(rdp-pixel-stage name) (byte 8 56) ,word) n (+ n 1)))
               (stages (word &rest names) `(progn ,@(mapcar (lambda (name) `(stage ,name ,word)) names)))
               (mode (bit) `(logbitp ,bit om)))
      (stage index image)
      ;; fill and copy mode take nothing of what follows
      (when (= (ldb (byte 2 52) om) 3)
        (stage fill image)
        (setf (rdpx-steps p) n)
        (return-from rdp-pixel-program n))
      (when (= (ldb (byte 2 52) om) 2)
        (let* ((k (logand tile 7)) (tile-word (rdp-tile-word p k)))
          (declare (type u8 k) (type u64 tile-word))
          (stage shift tile-word) (stage origin (rdp-corners-word p k))
          (if (and (= (aref (rdp-t-size p) k) +siz-8+) (not (mode 47))) (stage run-bytes tile-word) (stage run tile-word))
          (cond ((mode 47) (stage number0 tile-word) (stage entry0 modes)) (t (stages tile-word stored0 texel0)))
          (when (mode 0) (stage copy-test modes))
          (stage copy image))
        (setf (rdpx-steps p) n)
        (return-from rdp-pixel-program n))
      (stage attributes modes)
      (when (mode 2) (stage prim-depth (rdp-command set-prim-depth (z (rdp-prim-z p)) (dz (rdp-prim-dz p)))))
      (when (mode 51) (stage divide modes))
      ;; in 2-cycle mode once more for the next tile
      (dotimes (again (if two 2 1))
        (let* ((k (logand (+ tile again) 7))
               (tile-word (rdp-tile-word p k)) (corners (rdp-corners-word p k)))
          (declare (type u8 k) (type u64 tile-word corners))
          (stage shift tile-word) (stage origin corners) (stage wrap tile-word)
          (cond ((mode 47)
                 (unless (mode 45) (stage single modes))
                 (stage number0 tile-word) (stage entry0 modes) (stage number1 tile-word) (stage entry1 modes)
                 (stage number2 tile-word) (stage entry2 modes) (stage number3 tile-word) (stage entry3 modes))
                (t
                 (stages tile-word stored0 texel0)
                 (when (mode 45) (stages tile-word stored1 texel1 stored2 texel2 stored3 texel3))))
          (if (= (aref (rdp-t-format p) k) +fmt-yuv+)
              (if (= again 0) (stage filter-yuv modes) (stage second-filter-yuv modes))
              (if (= again 0) (stage filter modes) (stage second-filter modes)))
          (when (and two (= again 0)) (stage first-texel modes))))
      ;; the noise, where something takes it
      (when (or (= (ldb (byte 4 37) mux) 7) (and two (= (ldb (byte 4 52) mux) 7)) (= (ldb (byte 2 38) om) 2)
                (= (ldb (byte 2 36) om) 2) (= (logand om 3) 3))
        (stage noise modes))
      (cond (two (stage combine-first mux) (stage between modes) (stage combine-second mux))
            (t (stage combine mux)))
      (stage clamp modes)
      (when (mode 40) (if two (stage keyed-second mux) (stage keyed mux)))
      (stage dither modes)
      (when (and two (mode 0)) (stage first-alpha modes))
      (stage alpha modes)
      (stage target image)
      (unless (mode 6) (stage unread modes))
      (stage overflow modes)
      (when (mode 4) (stage stored-depth z-image) (stage depth-test modes))
      (when (mode 0) (stage alpha-test modes))
      (stage covered modes)
      (when two (stage first-blend modes))
      (stages modes pass round coverage)
      (stage put-colour image)
      (when (mode 5) (stage put-depth z-image)))
    (setf (rdpx-steps p) n)
    n))

(defun rdp-pixel-begin (p tile)
  "a primitive whose first tile is TILE begins: RDP-PIXEL-PROGRAM, and what WALK-EDGES has found for its pixels -> its words"
  (declare (type rdpx p) (type u8 tile))
  (let ((px (rdp-px p)))
    (dotimes (i 4)
      (setf (aref (rdpx-dx p) i) (wrap 13 (aref (px-c-dx px) i)) (aref (rdpx-dy p) i) (wrap 13 (aref (px-c-dy px) i))))
    (setf (rdpx-zdx p) (wrap 22 (aref (px-c-dx px) 4)) (rdpx-zdy p) (wrap 22 (aref (px-c-dy px) 4))
          (rdpx-dz-top p) (top-bit16 (wrap 16 (px-dzpix px))) (rdpx-dz-log p) (px-dzenc px) (rdpx-seq p) (wrap 12 (px-seq px))))
  (rdp-pixel-program p tile))
