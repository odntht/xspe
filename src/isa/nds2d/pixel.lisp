;;;; pixel.lisp - a pixel of the DS's 2D engines as a program of instructions: the windows, the layers, the colour effects.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What line.lisp does to a pixel (BG-LINE and COMPOSE-LINE; its header names the sources) once the objects' line is
;;;; made, as rules from which the processor's loop and a GPU's graph both come (docs/plan.md, "Every machine's
;;;; graphics as grv graphs, both ways"). line.lisp is still what draws; the test nds2d_pixel compares the two.
;;;;
;;;; An instruction's word is its stage (*P2-STAGES*, 6 bits) and a background's number (2 bits, 0 where the stage has none)
;;;; above a register of the machine, of which it has only the bits that choose the instruction:
;;;;
;;;;   DISPCNT   screen-agb (bits 0 to 2, the mode), blank (bit 7), window (bits 13 to 15, all set where any window is on)
;;;;   BGxCNT    texel (bit 7: 256 colours)
;;;;   BLDCNT    effect (bits 6 and 7), and THREE (bit 28), 1 where background 0 is the 3D picture
;;;;
;;;; A program is known by its words, and a GPU has a pipeline for each. So the rest of the registers are values (BGCNT,
;;;; BLDCNT, BLDALPHA, ...): a game moves a map, changes a priority or fades with the same program.
;;;;
;;;; Two layers show at a pixel, the front one and the one behind it, which a blend takes. Each layer that has a dot there
;;;; comes with a KEY: its priority times 8, then 0 for the objects and 1 + the number for a background, so that a smaller key
;;;; is in front. The backdrop's is behind them all. TOP and UNDER keep the two smallest keys, whatever the order the layers
;;;; come in: the order of the layers, which of them DISPCNT shows and what the windows let through are values too.
;;;;
;;;; A text background's dot is made in four steps: its PLACE in the background, moved by the scroll and held by the mosaic; its
;;;; tile's ENTRY in the MAP; the TEXEL, the number of its colour; the COLOUR, into BG. A rotated one is TURNED by its matrix
;;;; and HELD to its size, where it repeats or shows nothing (OUTSIDE). Then a map of tiles goes on as a text one, and a
;;;; bitmap has its DOT's number, for a colour's number or the colour itself (DIRECT). A background that DISPCNT does not show
;;;; is made and not taken; one that its mode does not have is not in the program. The 3D picture has no rules here: who runs
;;;; the program puts its dot into BG before it begins.
;;;;
;;;; The memories are register files, each under the name of its use, in halfwords as the engine sees them: VRAM the
;;;; backgrounds' (engine B has 128 KiB), EXTENDED the four slots of extended palettes, PALETTE the palettes of both engines.
;;;; The GBA's display (E2D-AGB) has the same windows and text backgrounds, and stages of its own (...-AGB, DEFP2-KINDS) where it differs:
;;;; its colours have 5 bits a channel, its effects do not round, and it has no 3D picture and no bitmap objects.
;;;; A place past the VRAM reads 0, as the machine's does today (src/sys/nds/vram.lisp).

(in-package :isa.nds2d)

;;; ---- the pixel's registers -----------------------------------------------------------------------

(defstruct (p2 (:conc-name p2-))
  (vram (make-array 262144 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (262144)))
  (extended (make-array 16384 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (16384)))
  (palette (make-array 1024 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (1024)))
  ;; the line's, for the text backgrounds
  (hofs (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (4)))
  (vofs (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (4)))
  (bgcnt (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (4)))
  (ref-x (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (ref-y (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (pa (make-array 2 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (2)))
  (pc (make-array 2 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (2)))
  (win-on 0 :type u32) (bldcnt 0 :type u32) (bldalpha 0 :type u32) (frame 0 :type u32) (mosaic-w 0 :type u32) (mosaic-h 0 :type u32) (tiles-at 0 :type u32) (maps-at 0 :type u32) (engine-b 0 :type u32)
  ;; the pixel's
  (control 0 :type u32) (turned-x 0 :type u32) (turned-y 0 :type u32) (outside 0 :type u32) (dot 0 :type u32) (from 0 :type u32) (xo 0 :type u32) (yo 0 :type u32) (entry 0 :type u32) (index 0 :type u32)
  ;; the line's
  (on 0 :type u32) (y 0 :type u32) (backdrop 0 :type u32) (evy 0 :type u32) (winin 0 :type u32) (winout 0 :type u32)
  (win-h (make-array 2 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (2)))
  (win-v (make-array 2 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (2)))
  ;; the pixel's
  (x 0 :type u32)
  (bg (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (o-col 0 :type u32) (o-prio 0 :type u32) (o-kind 0 :type u32) (o-alpha 0 :type u32) (o-win 0 :type u32)
  (mask 0 :type u32) (top 0 :type u32) (under 0 :type u32) (top-key 0 :type u32) (under-key 0 :type u32) (out 0 :type u32)
  (program (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (32)))
  (steps 0 :type u32))

(defregs p2
  (vram :count 262144 :width 16) (extended :count 16384 :width 16) (palette :count 1024 :width 16)
  (bgcnt :count 4 :width 16 :doc "BGxCNT") (control :width 16 :storage 32 :doc "that of the background being made")
  (win-on :width 3 :storage 32 :doc "DISPCNT bits 13 to 15: window 0, window 1, the objects'")
  (bldcnt :width 16 :storage 32) (bldalpha :width 16 :storage 32)
  (hofs :count 4 :width 9 :storage 16) (vofs :count 4 :width 9 :storage 16)
  (ref-x :count 2 :width 30 :storage 32 :doc "BG2's and BG3's point for the line, signed, 8 fraction bits; the mosaic block's first line's under mosaic")
  (ref-y :count 2 :width 30 :storage 32) (pa :count 2 :width 16 :doc "what a dot to the right adds to it, signed") (pc :count 2 :width 16)
  (frame :width 16 :storage 32 :doc "where the GBA's bitmap begins, in bytes: 0, or A000h by DISPCNT bit 4")
  (turned-x :width 23 :storage 32 :doc "the dot's place in a rotated background, signed") (turned-y :width 23 :storage 32)
  (outside :width 1 :storage 32 :doc "1: past the background's edge, which shows nothing")
  (dot :width 20 :storage 32 :doc "in a bitmap: the dot's number from its first one") (from :width 19 :storage 32 :doc "and where that is, in bytes")
  (mosaic-w :width 4 :storage 32 :doc "MOSAIC: a background's block, its width and height less one") (mosaic-h :width 4 :storage 32)
  (tiles-at :width 3 :storage 32 :doc "DISPCNT bits 24 to 26, in 64 KiB; engine B has none")
  (maps-at :width 3 :storage 32 :doc "bits 27 to 29, for the maps")
  (engine-b :width 1 :storage 32 :doc "1: the second engine, whose palettes come after the first's")
  (xo :width 10 :storage 32 :doc "the dot's place in the background") (yo :width 10 :storage 32)
  (entry :width 16 :storage 32 :doc "its tile's entry in the map") (index :width 8 :storage 32 :doc "its colour's number")
  (on :width 4 :storage 32 :doc "the backgrounds shown, DISPCNT bits 8 to 11")
  (y :width 8 :storage 32) (x :width 8 :storage 32)
  (backdrop :width 24 :storage 32 :doc "palette entry 0, 6 bits a channel") (evy :width 5 :storage 32 :doc "BLDY")
  (winin :width 16 :storage 32) (winout :width 16 :storage 32)
  (win-h :count 2 :width 16 :doc "WINxH: the end, and the start above it") (win-v :count 2 :width 16)
  (bg :count 4 :width 32 :doc "each background's dot: 0 none, a 15-bit colour with bit 16 set, or the 3D picture's R G B at 6
bits and alpha in bits 24 to 28")
  (o-col :width 16 :storage 32 :doc "the objects' dot") (o-prio :width 3 :storage 32 :doc "its priority; 4: there is none")
  (o-kind :width 2 :storage 32 :doc "1 semi-transparent, 2 a bitmap object") (o-alpha :width 5 :storage 32)
  (o-win :width 1 :storage 32 :doc "1: in the objects' window")
  (mask :width 6 :storage 32 :doc "what the windows let through: the backgrounds, the objects, the effects")
  (top :width 24 :storage 32) (under :width 24 :storage 32) (top-key :width 6 :storage 32) (under-key :width 6 :storage 32)
  (out :width 24 :storage 32 :doc "what the engine shows, before the master brightness"))

;;; ---- the instructions -----------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *p2-stages* '(blank begin window objects place map texel colour colour-extended layer picture effect
                              turn hold-map hold-bitmap hold-large map-turned map-turned-wide texel-bitmap direct
                              blank-agb objects-agb layer-agb effect-agb screen-agb direct-agb)
    "a pixel's stages; a stage's place is its number")
  (defun p2-stage (name)
    (or (position name *p2-stages*) (error "no pixel stage ~S (the stages: ~{~(~A~)~^ ~})" name *p2-stages*))))

(defisa p2 :width 40 :state p2 :doc "the rules of a pixel: a stage, a background, then the machine's register")

(defmacro defp2 (name stage encoding &body body)
  "the instruction NAME of STAGE where the background and the machine's register are ENCODING (2 and 32 bits)"
  `(definsn p2 ,name ,(format nil "~6,'0B ~A" (p2-stage stage) encoding) ,@body))

(defmacro defp2-kinds (name stage encoding &body body)
  "the instruction NAME of STAGE for the DS, and NAME-AGB of STAGE-AGB for the GBA, from one text: (AGB-OR agb ds) and
   (CH-MAX) as in DEFUN-KINDS (state.lisp)"
  `(progn (defp2 ,name ,stage ,encoding ,@(kind-form body nil))
          (defp2 ,(agb-name name) ,(agb-name stage) ,encoding ,@(kind-form body t))))

(defconstant +backdrop-key+ 37 "behind priority 3: 4 * 8, and 5, the backdrop's place in the target bits")

(defp2-kinds blank blank "00 ------------------------ 1 -------"
  (:doc "forced blank: white")
  (set-reg out (agb-or #x1F1F1F #x3F3F3F)))

(defp2 begin begin "00 --------------------------------"
  (:doc "the backdrop is in front and behind, until a layer comes")
  (let* ((c (reg backdrop)))
    (set-reg top c) (set-reg under c) (set-reg top-key +backdrop-key+) (set-reg under-key +backdrop-key+)))

(defp2 no-window window "00 ---------------- 000 -------------"
  (:doc "no window is on: everything shows")
  (set-reg mask #x3F))
(defmacro inside (v w) "is V in the window's span W: from its high byte to before its low one, round the end where that is smaller"
  `(let ((lo (ash ,w -8)) (hi (logand ,w #xFF)))
     (if (<= lo hi) (and (>= ,v lo) (< ,v hi)) (or (>= ,v lo) (< ,v hi)))))
(defp2 windows window "00 ---------------- 111 -------------"
  (:doc "window 0 over window 1 over the objects' window over what is outside them")
  (let* ((in0 (and (logbitp 0 (reg win-on)) (inside (reg y) (reg win-v 0)) (inside (reg x) (reg win-h 0))))
         (in1 (and (logbitp 1 (reg win-on)) (inside (reg y) (reg win-v 1)) (inside (reg x) (reg win-h 1))))
         (in2 (and (logbitp 2 (reg win-on)) (= (reg o-win) 1))))
    (set-reg mask (cond (in0 (bit-field (reg winin) 0 6)) (in1 (bit-field (reg winin) 8 6))
                        (in2 (bit-field (reg winout) 8 6)) (t (bit-field (reg winout) 0 6))))))

(defmacro take-layer (shows key colour)
  "a layer of KEY whose dot is COLOUR among the two in front, where it SHOWS"
  `(let* ((c ,colour) (k ,key) (k0 (reg top-key)) (k1 (reg under-key)) (c0 (reg top)) (c1 (reg under))
          (first (and ,shows (< k k0))) (second (and ,shows (< k k1))))
     (set-reg top (if first c c0)) (set-reg top-key (if first k k0))
     (set-reg under (cond (first c0) (second c) (t c1))) (set-reg under-key (cond (first k0) (second k) (t k1)))))
(defmacro six (c15) "a 15-bit colour at 6 bits a channel; bit 15 is green's low bit"
  `(let ((h ,c15))
     (logior (ash (logand h #x1F) 1) (ash (logior (logand (ash h -4) #x3E) (bit-field h 15 1)) 8) (ash (logand (ash h -9) #x3E) 16))))

;; a text background

(defmacro halfword (i) "halfword I of the backgrounds' VRAM" `(let ((h ,i)) (if (< h 262144) (reg vram h) 0)))
(defmacro for-each-background (name stage bits doc &body body)
  "the instruction of STAGE for each background, N its number in BODY: a graph has their registers by number, not at a
   place it computes. (NAME DEFINER) in place of NAME: defined by DEFINER and not by DEFP2"
  (let ((definer (if (consp name) (second name) 'defp2)) (name (if (consp name) (first name) name)))
    `(progn ,@(loop for k below 4
                    collect `(,definer ,(intern (format nil "~A-~D" name k)) ,stage ,(format nil "~2,'0B ~A" k bits)
                               (:doc ,(format nil "background ~D: ~A" k doc))
                               ,@(subst k 'n body))))))

(for-each-background place place "--------------------------------" "where the dot lies in it, and its BGxCNT for the next steps"
  (let* ((c (reg bgcnt n)) (w (if (logbitp 6 c) (+ (reg mosaic-w) 1) 1)) (h (if (logbitp 6 c) (+ (reg mosaic-h) 1) 1))
         (x1 (* w (floor (reg x) w))) (y1 (* h (floor (reg y) h))))
    (set-reg control c) (set-reg outside 0)
    (set-reg xo (logand (+ x1 (reg hofs n)) #x1FF)) (set-reg yo (logand (+ y1 (reg vofs n)) #x1FF))))
(defp2 map map "-- --------------------------------"
  (:doc "the entry of the dot's tile: maps of 32 x 32, up to two side by side and two one above the other")
  (let* ((base (bit-field (reg control) 8 5)) (wide (bit-field (reg control) 14 1)) (tall (bit-field (reg control) 15 1))
         (column (bit-field (reg xo) 3 5)) (row (bit-field (reg yo) 3 5)) (right (logand wide (bit-field (reg xo) 8 1)))
         (below (logand tall (bit-field (reg yo) 8 1))))
    (set-reg entry (halfword (+ (* 1024 (+ (* 32 (reg maps-at)) base right (* below (+ 1 wide)))) (* 32 row) column)))))
(defmacro in-tile (bit place) "the dot's row or column in its tile, turned round where the entry's BIT says so"
  `(logxor (logand ,place 7) (if (logbitp ,bit (reg entry)) 7 0)))
(defp2 texel-16 texel "-- ------------------------ 0 -------"
  (:doc "16 colours: 4 bits a dot, the leftmost in the lowest; the entry's bits 12 to 15 are the palette")
  (let* ((tx (in-tile 10 (reg xo))) (ty (in-tile 11 (reg yo)))
         (v (halfword (+ (* 8192 (+ (* 4 (reg tiles-at)) (bit-field (reg control) 2 4))) (* 16 (logand (reg entry) #x3FF)) (* 2 ty) (ash tx -2))))
         (i (logand (ash v (- (* 4 (logand tx 3)))) 15)))
    (set-reg index (if (= i 0) 0 (logior i (* 16 (bit-field (reg entry) 12 4)))))))
(defp2 texel-256 texel "-- ------------------------ 1 -------"
  (:doc "256 colours: a byte a dot")
  (let* ((tx (in-tile 10 (reg xo))) (ty (in-tile 11 (reg yo)))
         (v (halfword (+ (* 8192 (+ (* 4 (reg tiles-at)) (bit-field (reg control) 2 4))) (* 32 (logand (reg entry) #x3FF)) (* 4 ty) (ash tx -1)))))
    (set-reg index (logand (ash v (- (* 8 (logand tx 1)))) 255))))
(defmacro set-dot (n colour) "background N's dot: COLOUR, or none where its number is 0 or it lies outside"
  `(let* ((c ,colour)) (set-reg bg ,n (if (or (= (reg index) 0) (= (reg outside) 1)) 0 (logior #x10000 c)))))
(for-each-background colour colour "--------------------------------" "its colour, by the engine's palette"
  (set-dot n (reg palette (+ (* 512 (reg engine-b)) (reg index)))))
(for-each-background extended colour-extended "--------------------------------"
    "its colour, by the extended palettes: one of 16 in its slot, which is 2 more for backgrounds 0 and 1 with bit 13"
  (set-dot n (reg extended (+ (* 4096 (+ n (if (< n 2) (* 2 (bit-field (reg control) 13 1)) 0))) (* 256 (bit-field (reg entry) 12 4)) (reg index)))))

;; a rotated background: BG2 and BG3

(defmacro for-each-turned (name stage doc &body body)
  "the instruction of STAGE for BG2 and BG3: N the background's number in BODY, M its place among the two"
  `(progn ,@(loop for m below 2 for k = (+ m 2)
                  collect `(defp2 ,(intern (format nil "~A-~D" name k)) ,stage ,(format nil "~2,'0B --------------------------------" k)
                             (:doc ,(format nil "background ~D: ~A" k doc))
                             ,@(subst m 'm (subst k 'n body))))))
(defmacro byte-at (place) "the byte at PLACE of the backgrounds' VRAM"
  `(let* ((b ,place) (v (halfword (ash b -1)))) (logand (ash v (- (* 8 (logand b 1)))) 255)))

(for-each-turned turn turn "its point, moved by PA and PC a dot, in whole texels; and its BGxCNT for the next steps"
  (let* ((c (reg bgcnt n)) (w (if (logbitp 6 c) (+ (reg mosaic-w) 1) 1)) (x1 (* w (floor (reg x) w))))
    (set-reg control c)
    (set-reg turned-x (wrap 23 (ash (+ (sext 30 (reg ref-x m)) (* (sext 16 (reg pa m)) x1)) -8)))
    (set-reg turned-y (wrap 23 (ash (+ (sext 30 (reg ref-y m)) (* (sext 16 (reg pc m)) x1)) -8)))))
(defmacro with-held ((w h &key (in-w `(- ,w 1)) (in-h `(- ,h 1)) (repeats '(logbitp 13 (reg control)))) &body body)
  "BODY with U and V, the turned place held to W by H texels: it REPEATS, or it is OUTSIDE past the edge"
  `(let* ((w ,w) (h ,h) (across (sext 23 (reg turned-x))) (down (sext 23 (reg turned-y)))
          (u (logand (reg turned-x) ,(subst 'w w in-w))) (v (logand (reg turned-y) ,(subst 'h h in-h))))
     (set-reg outside (if (or ,repeats (and (>= across 0) (>= down 0) (< across w) (< down h))) 0 1))
     ,@body))
(defp2 hold-map hold-map "-- --------------------------------"
  (:doc "a map of tiles: 128 to 1024 texels a side")
  (with-held ((ash 128 (bit-field (reg control) 14 2)) (ash 128 (bit-field (reg control) 14 2)))
    (set-reg xo u) (set-reg yo v)))
(defp2 hold-bitmap hold-bitmap "-- --------------------------------"
  (:doc "the DS's bitmap: 128 x 128, 256 x 256, 512 x 256 or 512 x 512, in steps of 16 KiB")
  (with-held ((case (bit-field (reg control) 14 2) (0 128) (1 256) (t 512)) (case (bit-field (reg control) 14 2) (0 128) (3 512) (t 256)))
    (set-reg dot (+ (* v w) u)) (set-reg from (* 16384 (bit-field (reg control) 8 5)))))
(defp2 hold-large hold-large "-- --------------------------------"
  (:doc "mode 6's bitmap: 512 x 1024 or 1024 x 512, all of the VRAM")
  (with-held ((if (logbitp 14 (reg control)) 1024 512) (if (logbitp 14 (reg control)) 512 1024))
    (set-reg dot (+ (* v w) u)) (set-reg from 0)))
(defp2 screen-agb screen-agb "-- --------------------------------"
  (:doc "the GBA's bitmap of modes 3 and 4: 240 x 160")
  (with-held (240 160 :in-w 255 :in-h 255 :repeats nil) (set-reg dot (+ (* v w) u)) (set-reg from (reg frame))))
(defp2 small-screen-agb screen-agb "-- ----------------------------- 101"
  (:doc "mode 5's: 160 x 128")
  (with-held (160 128 :in-w 255 :in-h 255 :repeats nil) (set-reg dot (+ (* v w) u)) (set-reg from (reg frame))))

(defmacro turned-cell () "the tile's number in a map as wide as it is tall"
  '(+ (* (ash 16 (bit-field (reg control) 14 2)) (ash (reg yo) -3)) (ash (reg xo) -3)))
(defp2 map-turned map-turned "-- --------------------------------"
  (:doc "the entry of the dot's tile, a byte: its number alone")
  (set-reg entry (byte-at (+ (* 2048 (+ (* 32 (reg maps-at)) (bit-field (reg control) 8 5))) (turned-cell)))))
(defp2 map-turned-wide map-turned-wide "-- --------------------------------"
  (:doc "the DS's extended background: an entry as a text background has it")
  (set-reg entry (halfword (+ (* 1024 (+ (* 32 (reg maps-at)) (bit-field (reg control) 8 5))) (turned-cell)))))
(defp2 texel-bitmap texel-bitmap "-- --------------------------------"
  (:doc "a bitmap's colour by its number, a byte a dot")
  (set-reg index (byte-at (+ (reg from) (reg dot)))))
(for-each-turned direct direct "a bitmap's colour itself, 16 bits a dot; none without bit 15"
  (let* ((c (halfword (+ (ash (reg from) -1) (reg dot)))))
    (set-reg bg n (if (or (= (reg outside) 1) (not (logbitp 15 c))) 0 (logior #x10000 c)))))
(defp2 direct-agb direct-agb "10 --------------------------------"
  (:doc "the GBA's, 15 bits a dot: every one of them shows")
  (let* ((c (halfword (+ (ash (reg from) -1) (reg dot)))))
    (set-reg bg 2 (if (= (reg outside) 1) 0 (logior #x10000 (logand c #x7FFF))))))

;; the two front layers

(defmacro five (c15) "a 15-bit colour at the GBA's 5 bits a channel"
  `(let ((h ,c15)) (logior (logand h #x1F) (ash (bit-field h 5 5) 8) (ash (bit-field h 10 5) 16))))

(defp2-kinds objects objects "00 --------------------------------"
  (:doc "the objects' dot: in front of the backgrounds of its priority")
  (take-layer (and (< (reg o-prio) 4) (logbitp 4 (reg mask))) (* 8 (logand (reg o-prio) 3)) (agb-or (five (reg o-col)) (six (reg o-col)))))
(for-each-background (layer defp2-kinds) layer "--------------------------------" "its dot, if it has one"
  (take-layer (and (/= (reg bg n) 0) (logbitp n (reg on)) (logbitp n (reg mask))) (+ (* 8 (bit-field (reg bgcnt n) 0 2)) n 1)
              (agb-or (five (logand (reg bg n) #xFFFF)) (six (logand (reg bg n) #xFFFF)))))
(defp2 picture picture "00 --------------------------------"
  (:doc "engine A's 3D picture as background 0: its dots have 6 bits a channel")
  (take-layer (and (/= (reg bg 0) 0) (logbitp 0 (reg on)) (logbitp 0 (reg mask))) (+ (* 8 (bit-field (reg bgcnt 0) 0 2)) 1)
              (logand (reg bg 0) #xFFFFFF)))

(defmacro each-channel (max form) "FORM, of the channels A and B of TOP and UNDER, each up to MAX, for each of the three"
  `(logior ,@(loop for k below 3
                   collect `(let ((a (bit-field c0 ,(* 8 k) ,(integer-length max))) (b (bit-field c1 ,(* 8 k) ,(integer-length max))))
                              (declare (ignorable a b))
                              (ash ,form ,(* 8 k))))))
(defmacro target-bit (key at)
  "BLDCNT's bit of the layer of KEY among the six from bit AT: the backgrounds, the objects, the backdrop"
  `(let ((l (logand ,key 7))) (logand (ash bld (- (+ ,at (cond ((= l 0) 4) ((= l 5) 5) (t (logand (- l 1) 3)))))) 1)))
(defmacro define-effects (&rest effects)
  "an instruction for each of BLDCNT's effects: OUT by the blends that a layer asks for itself, whatever the effect (a
   semi-transparent object, and the DS's bitmap objects and 3D picture, whose field is THREE), else FORM where BLDCNT names
   the front layer and the windows let effects through"
  `(progn ,@(loop for (name bits doc form) in effects
                  collect `(defp2-kinds ,name effect ,(format nil "00 --- three:1 -------------------- ~A ------" bits)
                             (:doc ,doc)
                             (let* ((c0 (reg top)) (c1 (reg under)) (bld (reg bldcnt))
                                    (l0 (logand (reg top-key) 7)) (behind (= (target-bit (reg under-key) 8) 1))
                                    (ea (min 16 (bit-field (reg bldalpha) 0 5))) (eb (min 16 (bit-field (reg bldalpha) 8 5))) (ey (min 16 (reg evy)))
                                    (blended (each-channel (ch-max) (min (ch-max) (ash (+ (* a ea) (* b eb) (agb-or 0 8)) -4))))
                                    (effect (if (and (= (target-bit (reg top-key) 0) 1) (logbitp 5 (reg mask))) ,form c0)))
                               (declare (ignorable ey))
                               (agb-or
                                (set-reg out (if (and behind (= three 0) (= l0 0) (= (reg o-kind) 1)) blended effect))
                                (let* ((a3 (bit-field (reg bg 0) 24 5)) (oa (reg o-alpha)) (ob (- 16 (min 16 oa)))
                                       (kind (cond ((= l0 0) (reg o-kind)) ((and (= three 1) (= l0 1)) 3) (t 0))))
                                  (set-reg out
                                    (cond ((not behind) effect)
                                          ((= kind 2) (each-channel 63 (min 63 (ash (+ (* a oa) (* b ob) 8) -4))))
                                          ((= kind 1) blended)
                                          ((= kind 3)
                                           (if (= a3 31) c0 (each-channel 63 (min 63 (ash (+ (* a (+ a3 1)) (* b (- 31 a3)) 16) -5)))))
                                          (t effect))))))))))
(define-effects
  (no-effect "00" "no effect of BLDCNT's: the blends that an object or the 3D picture asks for" c0)
  (alpha-blend "01" "the front layer and the one behind it, where that is a second target" (if behind blended c0))
  (brighter-effect "10" "toward white by BLDY" (each-channel (ch-max) (logand (+ a (ash (+ (* (- (ch-max) a) ey) (agb-or 0 8)) -4)) (ch-max))))
  (darker-effect "11" "toward black by BLDY" (each-channel (ch-max) (logand (- a (ash (+ (* a ey) (agb-or 0 7)) -4)) (ch-max)))))

(defun p2-illegal (cpu insn)
  (declare (type p2 cpu) (type (unsigned-byte 40) insn) (ignore cpu))
  (host-write-string "nds2d: no instruction of a pixel has the word ") (host-write-hex insn 10) (host-newline)
  nil)
(define-executor p2-step p2 :illegal p2-illegal)

;;; ---- a line's program and values ------------------------------------------------------------------

(defmacro p2-emit (stage n register)
  `(setf (aref (p2-program p) (p2-steps p)) (logior (ash (logior ,(ash (p2-stage stage) 2) ,n) 32) ,register)
         (p2-steps p) (+ (p2-steps p) 1)))

(defun p2-ground (e n)
  "what engine E's background N is in DISPCNT's mode (BG-LINE): 0 the mode has none, 1 text, 2 a rotated map, 3 the DS's
   extended background, 4 its large bitmap, 5 the GBA's bitmap, 6 the 3D picture"
  (declare (type e2d e) (type u32 n))
  (let* ((cnt (e2d-dispcnt e)) (mode (logand cnt 7)))
    (declare (type u32 cnt mode))
    (cond ((= (e2d-agb e) 1)
           (cond ((or (= mode 0) (and (= mode 1) (< n 2))) 1)
                 ((or (and (= mode 1) (= n 2)) (and (= mode 2) (>= n 2))) 2)
                 ((and (>= mode 3) (<= mode 5) (= n 2)) 5)
                 (t 0)))
          ((= n 0) (if (and (= (e2d-id e) 0) (logbitp 3 cnt)) 6 1))
          ((= n 1) (if (= mode 6) 0 1))
          ((>= mode 6) (if (and (= mode 6) (= n 2)) 4 0))
          ((= n 2) (cond ((or (< mode 2) (= mode 3)) 1) ((= mode 5) 3) (t 2)))
          (t (cond ((= mode 0) 1) ((>= mode 3) 3) (t 2))))))

(defun p2-bind (p e)
  "the memories as the board maps them for engine E"
  (declare (type p2 p) (type e2d e))
  (dotimes (i 262144) (setf (aref (p2-vram p) i) (e2d-vram e 16 +sp-bg+ (* 2 i))))
  (when (= (e2d-agb e) 1) ; no extended palettes, and the backgrounds' 256 colours alone
    (dotimes (i 256) (setf (aref (p2-palette p) i) (e2d-pal e 16 (* 2 i))))
    (return-from p2-bind nil))
  (dotimes (i 16384) (setf (aref (p2-extended p) i) (e2d-vram e 16 +sp-bgext+ (* 2 i))))
  (dotimes (i 1024) (setf (aref (p2-palette p) i) (e2d-pal e 16 (* 2 i))))
  nil)

(defun p2-assemble (p e y)
  "the program of engine E's line Y and the values it takes, from the registers as they are"
  (declare (type p2 p) (type e2d e) (type u32 y))
  (let* ((cnt (e2d-dispcnt e)) (agb (e2d-agb e)) (main (if (and (= agb 0) (= (e2d-id e) 0)) 1 0))
         (three (if (and (= main 1) (logbitp 3 cnt)) 1 0)) (dot0 (e2d-pal e 16 (* (e2d-id e) #x400))))
    (declare (type u32 cnt agb main three dot0))
    (setf (p2-steps p) 0 (p2-y p) y (p2-on p) (bit-field cnt 8 4) (p2-backdrop p) (if (= agb 1) (five dot0) (six dot0))
          (p2-win-on p) (bit-field cnt 13 3) (p2-bldcnt p) (reg16 e #x50) (p2-bldalpha p) (reg16 e #x52)
          (p2-evy p) (logand (reg16 e #x54) 31) (p2-winin p) (reg16 e #x48) (p2-winout p) (reg16 e #x4A))
    (dotimes (n 4)
      ;; the GBA's BGxCNT has nothing in bits 4 and 5, where the DS's has more of the tiles' place
      (setf (aref (p2-bgcnt p) n) (logand (bgcnt e n) (if (= agb 1) #xFFCF #xFFFF))
            (aref (p2-hofs p) n) (logand (reg16 e (+ #x10 (* 4 n))) #x1FF)
            (aref (p2-vofs p) n) (logand (reg16 e (+ #x12 (* 4 n))) #x1FF)))
    ;; the points of the line; under mosaic those of its block's first line, which this line may be (MAKE-LINE)
    (dotimes (m 2)
      (let ((first (and (logbitp 6 (bgcnt e (+ m 2))) (/= (mod y (+ 1 (bit-field (reg16 e #x4C) 4 4))) 0))) (at (+ #x20 (* 16 m))))
        (declare (type u32 at))
        (setf (aref (p2-ref-x p) m) (wrap 30 (if first (aref (e2d-mref-x e) m) (aref (e2d-ref-x e) m)))
              (aref (p2-ref-y p) m) (wrap 30 (if first (aref (e2d-mref-y e) m) (aref (e2d-ref-y e) m)))
              (aref (p2-pa p) m) (reg16 e at) (aref (p2-pc p) m) (reg16 e (+ at 4)))))
    (setf (p2-frame p) (if (and (= agb 1) (>= (logand cnt 7) 4) (logbitp 4 cnt)) #xA000 0))
    (setf (p2-mosaic-w p) (bit-field (reg16 e #x4C) 0 4) (p2-mosaic-h p) (bit-field (reg16 e #x4C) 4 4) (p2-engine-b p) (e2d-id e)
          (p2-tiles-at p) (if (= main 1) (bit-field cnt 24 3) 0) (p2-maps-at p) (if (= main 1) (bit-field cnt 27 3) 0))
    (dotimes (w 2)
      (setf (aref (p2-win-h p) w) (reg16 e (+ #x40 (* 2 w))) (aref (p2-win-v p) w) (reg16 e (+ #x44 (* 2 w)))))
    (when (logbitp 7 cnt)
      (if (= agb 1) (p2-emit blank-agb 0 #x80) (p2-emit blank 0 #x80))
      (return-from p2-assemble nil))
    (p2-emit begin 0 0) (p2-emit window 0 (if (= (p2-win-on p) 0) 0 #xE000))
    (if (= agb 1) (p2-emit objects-agb 0 0) (p2-emit objects 0 0))
    (dotimes (n 4)
      (let* ((bg (aref (p2-bgcnt p) n)) (deep (logand bg #x80)) (kind (p2-ground e n)) (bitmap (or (= kind 4) (and (= kind 3) (/= deep 0)))))
        (declare (type u32 bg deep kind))
        (cond ((= kind 1) (p2-emit place n 0) (p2-emit map 0 0) (p2-emit texel 0 deep)
                          (if (and (/= deep 0) (logbitp 30 cnt)) (p2-emit colour-extended n 0) (p2-emit colour n 0)))
              ((or (= kind 0) (= kind 6)) nil)
              (t (p2-emit turn n 0)
                 (cond ((= kind 5) (p2-emit screen-agb 0 (logand cnt 7)))
                       ((= kind 4) (p2-emit hold-large 0 0))
                       (bitmap (p2-emit hold-bitmap 0 0))
                       (t (p2-emit hold-map 0 0)))
                 (cond ((and (= kind 5) (/= (logand cnt 7) 4)) (p2-emit direct-agb n 0))
                       ((and bitmap (= kind 3) (logbitp 2 bg)) (p2-emit direct n 0))
                       ((or bitmap (= kind 5)) (p2-emit texel-bitmap 0 0) (p2-emit colour n 0))
                       (t (if (= kind 3) (p2-emit map-turned-wide 0 0) (p2-emit map-turned 0 0))
                          (p2-emit texel 0 #x80)
                          (if (and (= kind 3) (logbitp 30 cnt)) (p2-emit colour-extended n 0) (p2-emit colour n 0))))))
        (cond ((= kind 0) nil)
              ((= agb 1) (p2-emit layer-agb n 0))
              ((= kind 6) (p2-emit picture 0 0))
              (t (p2-emit layer n 0)))))
    (let ((effect (logior (logand (p2-bldcnt p) #xC0) (ash three 28))))
      (declare (type u32 effect))
      (if (= agb 1) (p2-emit effect-agb 0 effect) (p2-emit effect 0 effect))))
  nil)
