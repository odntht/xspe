;;;; pixel.lisp - a pixel of the PS1's GPU as a program of instructions: DEFPX, the rules, the program a primitive's registers give.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the GPU does to one pixel of a primitive ([PSXSPX] "GPU Rendering Attributes") is a chain of rules: its
;;;; colour, its texel's place, the texture window, the texel, the texture function, dithering, the narrowing to 5
;;;; bits, semi-transparency, the mask bits. Each is an instruction here, so that one text gives the processor's
;;;; code and a GPU's graph (docs/plan.md, "Every machine's graphics as grv graphs, both ways"). A graphics chip draws by
;;;; them (src/present/pixeldraws.lisp) and so does the processor (draw.lisp, line.lisp).
;;;;
;;;; An instruction's word is the number of its stage (*PX-STAGES*, 8 bits) above a register of the machine, 32 bits
;;;; as the machine holds them. The register's bits choose the instruction and are its fields:
;;;;
;;;;   the drawing command's first word   colour, place, function  (class, IIP, TME, TGE, the flat colour)
;;;;   GP0(E2h)'s bits 0-19 (GPU-WINDOW)  window
;;;;   GPUSTAT's bits 0-12 (GPU-STAT)     texel, dither, blend, mask-test, mask-set
;;;;
;;;; A pixel is the GPU with the registers below (PIXEL includes GPU). The memories are register files as well, each
;;;; under the name of its use, so that a host can choose a buffer, a texture or its own target for it: VRAM, where
;;;; the texture pages are; TARGET, the halfwords drawn into; CLUT, the primitive's colour table, by the entry alone.
;;;; On the PS1 TARGET is VRAM, so it is declared as a view of it: a read by one name after a write by the other is the
;;;; written value. A register has the width of what it holds, and one meaning: R, G and B are the channels before the
;;;; narrowing, 8 bits and a sign or more, R5, G5 and B5 after it. A body takes all its values before it writes its
;;;; first register.
;;;;
;;;; A rule that draws no pixel (a texel 0000h, the mask test) clears the register KEEP; the last instruction writes
;;;; the target where KEEP is 1.
;;;;
;;;; The registers a primitive gives, the same for all its pixels: an attribute's value at the first vertex (AT) and
;;;; its steps to the right and down (DX, DY: 20.12), by number: 0 red, 1 green, 2 blue, 3 U, 4 V. A line has its
;;;; steps along itself in DX (16.16), and the pixel's number on it in ALONG. They, and the row's covered pixels (FIRST
;;;; to PAST), come from the programs that run once a primitive and once a row (prim.lisp). COVER is the pixel's share
;;;; of coverage: who draws every pixel of a box needs it, who walks from FIRST to PAST does not, but for a line, whose
;;;; ALONG it gives.
;;;;
;;;; The CLUT is read when the primitive begins (PX-BIND-CLUT), into a table of its own as the GPU has a CLUT cache
;;;; ([BEETLEPSX] charges its loads): a primitive that draws over its own CLUT still has the old one.

(in-package :isa.psxgpu)

;;; ---- the pixel's registers -----------------------------------------------------------------------

(defstruct (pixel (:include gpu) (:conc-name pixel-))
  (clut (make-array 256 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (256)))
  ;; the primitive's
  (x0 0 :type u32) (y0 0 :type u32)
  (at (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (5)))
  (dx (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (5)))
  (dy (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (5)))
  (first 0 :type u32) (past 0 :type u32)
  (steps-of 0 :type u32) (steep 0 :type u32) (run-x 0 :type u32) (run-y 0 :type u32)
  ;; the pixel's
  (x 0 :type u32) (y 0 :type u32) (along 0 :type u32)
  (color 0 :type u32) (u 0 :type u32) (v 0 :type u32) (tu 0 :type u32) (tv 0 :type u32) (texel 0 :type u32)
  (r 0 :type u32) (g 0 :type u32) (b 0 :type u32) (r5 0 :type u32) (g5 0 :type u32) (b5 0 :type u32)
  (semi 0 :type u32) (bit15 0 :type u32) (keep 0 :type u32)
  ;; its program: at most one instruction a stage
  (program (make-array 12 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (12)))
  (steps 0 :type u32))

(defregs pixel
  (vram :count 524288 :width 16 :slot gpu-vram) (target :count 524288 :width 16 :alias (vram 0))
  (clut :count 256 :width 16 :slot pixel-clut)
  (x0 :width 32 :slot pixel-x0) (y0 :width 32 :slot pixel-y0)
  (at :count 5 :width 32 :slot pixel-at) (dx :count 5 :width 32 :slot pixel-dx) (dy :count 5 :width 32 :slot pixel-dy)
  (first :width 32 :slot pixel-first) (past :width 32 :slot pixel-past)     ; the row's covered pixels, PAST not one
  (steps-of :width 10 :slot pixel-steps-of) (steep :width 1 :slot pixel-steep) ; a line's steps, and 1 where they go down
  (run-x :width 32 :slot pixel-run-x) (run-y :width 32 :slot pixel-run-y)   ; what a step adds to its place: 16.16
  (x :width 32 :slot pixel-x) (y :width 32 :slot pixel-y) (along :width 32 :slot pixel-along)
  (color :width 24 :slot pixel-color)    ; #xBBGGRR
  (u :width 32 :slot pixel-u) (v :width 32 :slot pixel-v) (tu :width 8 :slot pixel-tu) (tv :width 8 :slot pixel-tv) (texel :width 16 :slot pixel-texel)
  (r :width 32 :slot pixel-r) (g :width 32 :slot pixel-g) (b :width 32 :slot pixel-b)
  (r5 :width 5 :slot pixel-r5) (g5 :width 5 :slot pixel-g5) (b5 :width 5 :slot pixel-b5)
  (semi :width 1 :slot pixel-semi)       ; 1: the pixel blends where its primitive is semi-transparent
  (bit15 :width 1 :slot pixel-bit15)     ; the mask bit it is written with
  (keep :width 1 :slot pixel-keep))      ; 0: it is not written

;;; ---- what the instructions share ------------------------------------------------------------------

(defmacro dither-offset (x y)
  "the dither matrix at pixel (X, Y): -4..3 ([PSXSPX] \"Dithering\")"
  `(- (logand (ash (if (logbitp 1 ,y) #x26374051 #x37265140) (- (logior (ash (logand ,y 1) 4) (ash (logand ,x 3) 2)))) 15) 4))

(defmacro sat5 (v)
  "an 8-bit channel value (maybe out of range) as 5 bits, saturated"
  `(satu 5 (ash ,v -3)))

(defmacro clamp31 (v) `(satu 5 ,v))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *psx-semi-modes*
    '((source destination fixed destination 64)   ; 0 B/2 + F/2
      (source zero fixed destination 128)          ; 1 B + F
      (zero source fixed destination 128)          ; 2 B - F
      (source zero fixed destination 32))          ; 3 B + F/4
    "the semi-transparency modes as the combine equation ((A - B) * C >> 7) + D on 5-bit channels: (A B C D
     FIXED), B the destination, F the source (docs/gfx.md, \"Combining\")"))

;;; ---- the instructions -----------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *px-stages* '(cover colour place window texel function dither narrow blend mask-test mask-set put)
    "a pixel's stages, in their order; a stage's place is its number")
  (defun px-stage (name)
    (or (position name *px-stages*) (error "no pixel stage ~S (the stages: ~{~(~A~)~^ ~})" name *px-stages*))))

(defisa px :width 40 :state pixel :doc "the rules of a pixel: a stage's number, then the machine's register")

(defmacro defpx (name stage encoding &body body)
  "the instruction NAME of STAGE where the machine's register is ENCODING (32 bits)"
  `(definsn px ,name ,(format nil "~8,'0B ~A" (px-stage stage) encoding) ,@body))

(defmacro halfword (x y) "the number of VRAM's halfword at X, Y" `(logior (ash (logand ,y 511) 10) (logand ,x 1023)))
(defmacro chan5 (h k) "channel K of the halfword H" `(logand (ash ,h ,(* -5 k)) 31))
(defmacro chan8 (c k) "channel K of the colour C" `(logand (ash ,c ,(* -8 k)) 255))
(defmacro plane (k)
  "attribute K at the pixel, over the triangle's plane from its first vertex, rounded"
  `(ash (sext 32 (wrap 32 (+ (ash (reg at ,k) 12) (* (sext 32 (reg dx ,k)) (- (sext 32 (reg x)) (sext 32 (reg x0))))
                             (* (sext 32 (reg dy ,k)) (- (sext 32 (reg y)) (sext 32 (reg y0)))) 2048)))
        -12))
(defmacro along (k)
  "channel K of a line's colour at the pixel, its steps from the first vertex"
  `(wrap 8 (ash (sext 32 (wrap 32 (+ (ash (reg at ,k) 16) (* (sext 32 (reg dx ,k)) (reg along))))) -16)))

(defpx colour-flat colour "-------- color:24"
  (:doc "a flat primitive's colour, the command's own")
  (set-reg color color))

(defpx colour-gouraud colour "001 1 ---- ------------------------"
  (:doc "a Gouraud polygon's colour: each channel over the plane, saturated")
  (set-reg color (logior (satu 8 (plane 0)) (ash (satu 8 (plane 1)) 8) (ash (satu 8 (plane 2)) 16))))

(defpx colour-line colour "010 1 ---- ------------------------"
  (:doc "a Gouraud line's colour")
  (set-reg color (logior (along 0) (ash (along 1) 8) (ash (along 2) 16))))

(defpx place-plane place "-------- ------------------------"
  (:doc "a polygon's texture coordinates, over the plane")
  (let* ((u1 (wrap 32 (plane 3))) (v1 (wrap 32 (plane 4))))
    (set-reg u u1) (set-reg v v1)))

(defpx place-rectangle place "011 ----- ------------------------"
  (:doc "a rectangle's: a texel a pixel, from its top left corner")
  (let* ((u1 (wrap 32 (+ (reg at 3) (- (reg x) (reg x0))))) (v1 (wrap 32 (+ (reg at 4) (- (reg y) (reg y0))))))
    (set-reg u u1) (set-reg v v1)))

(defmacro windowed (c mask offset)
  `(logand (logior (logand ,c (lognot (ash ,mask 3))) (ash (logand ,offset ,mask) 3)) 255))
(defpx window window "------------ oy:5 ox:5 my:5 mx:5"
  (:doc "\"Texcoord = (Texcoord AND (NOT (Mask*8))) OR ((Offset AND Mask)*8)\", in the page's 256 texels")
  (let* ((u1 (windowed (reg u) mx ox)) (v1 (windowed (reg v) my oy)))
    (set-reg tu u1) (set-reg tv v1)))

(defmacro page (k)
  "the halfword of the page that holds the pixel's texel, 2^K texels a halfword"
  `(reg vram (halfword (+ (ash tbx 6) (ash (reg tu) ,(- k))) (+ (ash tby 8) (reg tv)))))
(defmacro set-texel (form)
  "the texel FORM; 0000h is no pixel"
  `(let* ((p ,form) (k (if (= p 0) 0 (reg keep))))
     (set-reg texel p) (set-reg keep k)))

(defpx texel-4 texel "----------------------- 00 -- tby:1 tbx:4"
  (:doc "a 4-bit texel, the leftmost lowest, through the CLUT")
  (set-texel (reg clut (logand (ash (page 2) (- (ash (logand (reg tu) 3) 2))) 15))))

(defpx texel-8 texel "----------------------- 01 -- tby:1 tbx:4"
  (:doc "an 8-bit texel through the CLUT")
  (set-texel (reg clut (logand (ash (page 1) (- (ash (logand (reg tu) 1) 3))) 255))))

(defpx texel-15 texel "----------------------- 1- -- tby:1 tbx:4"
  (:doc "a 15-bit texel; depth 3 is reserved and draws the same")
  (set-texel (page 0)))

(defpx untextured function "-------- ------------------------"
  (:doc "no texture: the colour's channels, 8 bits each; all of its pixels blend")
  (let* ((r1 (chan8 (reg color) 0)) (g1 (chan8 (reg color) 1)) (b1 (chan8 (reg color) 2)))
    (set-reg r r1) (set-reg g g1) (set-reg b b1) (set-reg semi 1) (set-reg bit15 0)))

(defpx modulate function "class:3!010 -- 1 - 0 ------------------------"
  (:doc "texel times colour / 128 at 8 bits a channel; the texel's bit 15 says whether it blends, and is kept")
  (let* ((r1 (ash (* (chan5 (reg texel) 0) (chan8 (reg color) 0)) -4))
         (g1 (ash (* (chan5 (reg texel) 1) (chan8 (reg color) 1)) -4))
         (b1 (ash (* (chan5 (reg texel) 2) (chan8 (reg color) 2)) -4)) (s (bit-at (reg texel) 15)))
    (set-reg r r1) (set-reg g g1) (set-reg b b1) (set-reg semi s) (set-reg bit15 s)))

(defpx raw function "class:3!010 -- 1 - 1 ------------------------"
  (:doc "the texel as it is, 5 bits a channel already")
  (let* ((r1 (chan5 (reg texel) 0)) (g1 (chan5 (reg texel) 1)) (b1 (chan5 (reg texel) 2)) (s (bit-at (reg texel) 15)))
    (set-reg r5 r1) (set-reg g5 g1) (set-reg b5 b1) (set-reg semi s) (set-reg bit15 s)))

(defpx dither dither "---------------------- on:1 ---------"
  (:doc "the 4 x 4 matrix added to each channel, where it is on")
  (let* ((d (if (= on 1) (dither-offset (reg x) (reg y)) 0))
         (r1 (wrap 32 (+ (reg r) d))) (g1 (wrap 32 (+ (reg g) d))) (b1 (wrap 32 (+ (reg b) d))))
    (set-reg r r1) (set-reg g g1) (set-reg b b1)))

(defpx narrow narrow "--------------------------------"
  (:doc "8 bits a channel to 5, saturated")
  (let* ((r1 (sat5 (sext 32 (reg r)))) (g1 (sat5 (sext 32 (reg g)))) (b1 (sat5 (sext 32 (reg b)))))
    (set-reg r5 r1) (set-reg g5 g1) (set-reg b5 b1)))

(defmacro blended (file k)
  "channel K after semi-transparency: ((A - B) * FIXED >> 7) + D on 5-bit channels, by the MODE of *PSX-SEMI-MODES*"
  (flet ((arm (row) (destructuring-bind (a b nothing d fixed) row
                      (declare (ignore nothing))
                      (flet ((term (x) (ecase x (source `(reg ,file)) (destination `(chan5 old ,k)) (zero 0))))
                        `(clamp31 (+ (ash (* (- ,(term a) ,(term b)) ,fixed) -7) ,(term d)))))))
    `(if (= (reg semi) 1)
         (case mode ,@(loop for row in (butlast *psx-semi-modes*) for m from 0 collect (list m (arm row))) (t ,(arm (car (last *psx-semi-modes*)))))
         (reg ,file))))
(defpx blend blend "------------------------- mode:2 -----"
  (:doc "semi-transparency: 0 the average, 1 the sum, 2 the difference, 3 the sum with a quarter")
  (let* ((old (reg target (halfword (reg x) (reg y)))) (r1 (blended r5 0)) (g1 (blended g5 1)) (b1 (blended b5 2)))
    (set-reg r5 r1) (set-reg g5 g1) (set-reg b5 b1)))

(defpx mask-test mask-test "------------------- on:1 ------------"
  (:doc "a pixel whose mask bit is set is not written, where that is asked")
  (set-reg keep (if (= (logand on (ash (reg target (halfword (reg x) (reg y))) -15)) 1) 0 (reg keep))))

(defpx mask-set mask-set "-------------------- on:1 -----------"
  (:doc "every pixel is written with its mask bit set, where that is asked")
  (set-reg bit15 (logior (reg bit15) on)))

(defpx put put "--------------------------------"
  (:doc "the pixel into the target")
  (let* ((at (halfword (reg x) (reg y))) (p (wrap 16 (logior (reg r5) (ash (reg g5) 5) (ash (reg b5) 10) (ash (reg bit15) 15)))))
    (when (= (reg keep) 1) (set-reg target at p))))

;; last, so that the numbers of those before are the same with and without them
(defpx cover-span cover "-------- ------------------------"
  (:doc "a polygon's or a rectangle's pixel: one of its row's")
  (set-reg keep (if (and (>= (sext 32 (reg x)) (sext 32 (reg first))) (< (sext 32 (reg x)) (sext 32 (reg past)))) (reg keep) 0)))
(defmacro stepped-to (from run i) "where step I of a line lies on an axis: from the pixel's middle, 16.16"
  `(ash (sext 32 (wrap 32 (+ (ash ,from 16) 32768 (* ,run ,i)))) -16))
(defpx cover-line cover "010 ----- ------------------------"
  (:doc "a line's pixel: its longer axis moves by one pixel a step, so the pixel names the step, and is covered where that
         step's place is the pixel")
  (let* ((d (wrap 32 (if (= (reg steep) 1) (- (reg y) (reg y0)) (- (reg x) (reg x0))))) (i (if (logbitp 31 d) (wrap 32 (- d)) d))
         (on (and (<= i (reg steps-of)) (= (stepped-to (reg x0) (reg run-x) i) (sext 32 (reg x))) (= (stepped-to (reg y0) (reg run-y) i) (sext 32 (reg y)))
                  (>= (sext 32 (reg x)) (sext 32 (reg first))) (< (sext 32 (reg x)) (sext 32 (reg past)))))
         (k (if on (reg keep) 0)))
    (set-reg along i) (set-reg keep k)))

;; a page is 256 texels each way from its corner: 64, 128 or 256 halfwords across. The CLUT is read before the primitive begins
(define-pixel-reach px-reach px (vram 1024 512)
  (texel-4 (ash tbx 6) (ash tby 8) 64 256) (texel-8 (ash tbx 6) (ash tby 8) 128 256) (texel-15 (ash tbx 6) (ash tby 8) 256 256))

(defun px-illegal (cpu insn)
  (declare (type pixel cpu) (type (unsigned-byte 40) insn) (ignore cpu))
  (host-write-string "psxgpu: no instruction of a pixel has the word ") (host-write-hex insn 10) (host-newline)
  nil)
(define-executor px-step px :illegal px-illegal)

;;; ---- a primitive's program ------------------------------------------------------------------------

(defun px-bind-clut (px clut)
  "the colour table of the CLUT attribute CLUT (16-halfword steps across, a line), as many entries as GPUSTAT's
   texture depth has"
  (declare (type pixel px) (type u32 clut))
  (let ((depth (bit-field (gpu-stat px) 7 2)))
    (when (< depth 2)
      (dotimes (i (if (= depth 0) 16 256))
        (setf (aref (pixel-clut px) i) (vram-ref px (+ (ash (logand clut 63) 4) i) (ash clut -6))))))
  nil)

(defmacro px-emit (stage register)
  "the instruction of STAGE for the machine's REGISTER, next in the program"
  `(setf (aref (pixel-program px) (pixel-steps px)) (logior ,(ash (px-stage stage) 32) ,register)
         (pixel-steps px) (+ (pixel-steps px) 1)))

(defun px-assemble (px command box)
  "the program of a primitive whose first word is COMMAND (a polygon's, a line's or a rectangle's), from it, GPUSTAT
   and the texture window; a rule that can change nothing for such a primitive has no instruction in it; one that GPUSTAT switches
   has, so that a switch is no other program. BOX 1: it runs at every pixel of a box,
   covered or not; 0: from FIRST to PAST alone"
  (declare (type pixel px) (type u32 command) (type u8 box))
  (let* ((stat (gpu-stat px)) (class (bit-field command 29 3))
         (textured (and (/= class 2) (logbitp 26 command))) (raw (and textured (logbitp 24 command)))
         (gouraud (and (/= class 3) (logbitp 28 command))))
    (declare (type u32 stat class))
    (setf (pixel-steps px) 0)
    (when (or (= box 1) (= class 2)) (px-emit cover command))
    (unless raw (px-emit colour command))
    (when textured
      (px-emit place command)
      (px-emit window (gpu-window px))
      (px-emit texel stat))
    (px-emit function command)
    ;; "affects ONLY polygons that do use gouraud shading or modulation", and Gouraud lines; never a rectangle
    (when (and (not raw) (/= class 3) (or gouraud textured))
      (px-emit dither stat))
    (unless raw (px-emit narrow command))
    (when (logbitp 25 command) (px-emit blend stat))
    (px-emit mask-test stat)
    (px-emit mask-set stat)
    (px-emit put stat))
  nil)
