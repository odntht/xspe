;;;; pixel.lisp - the GS's pixel as an ISA: one instruction for each rule, its word the general register that rules it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pixel of a primitive goes through the rules of [GSUM] "Pixel Operation": scissor, texture, fog, the tests,
;;;; blending, the stores. Each rule is an instruction of the ISA GS-PIXEL. Its word is a stage's number (8 bits)
;;;; above a general register's value (64 bits), as the primitive's context holds it: the fields are the register's
;;;; own (regs.lisp), so TEST rules three stages and TEX0 three. A drawing state's program is the list of the words
;;;; its registers give (GS-PIXEL-PROGRAM), and every pixel of the primitive runs it.
;;;;
;;;; The state of a pixel (GSPX) is what one stage leaves for a later one: the place, the depth, the colour, the
;;;; texel, the target's pixel, and what the tests still let it write. A rule that needs two registers is two stages
;;;; with a value between them (TEX0's size for CLAMP, FRAME's width for ZBUF). An instruction reads the state
;;;; before it: all its values are made before its first write (SET-REGISTERS).
;;;;
;;;; A memory is a register file with a name, never an array: VRAM where a texel is read, CLUT, TARGET (FRAME's
;;;; buffer) and DEPTH (ZBUF's). A host may give each one a place of its own. In the GS all but CLUT are local
;;;; memory, TARGET and DEPTH views of VRAM, so a word may be written by one name and read by another: a program
;;;; keeps the order of its reads and writes.
;;;;
;;;; A triangle's pixel finds out itself whether it is covered (COVER), its depth and its colour (DEPTH, GOURAUD), from
;;;; the registers of its row and its triangle, which prim.lisp's instructions write. Not here: the other primitives,
;;;; a triangle's fog and texture coordinates (draw.lisp's GS-TRIANGLE), the rule for a texture in the primitive's own
;;;; target (GS-OWN-P), CLUT loads and transfers. Nothing draws with this description yet: draw.lisp does, and
;;;; gs_pixel and gs_triangle (tests/isa/gs) hold the two against each other.

(in-package :isa.gs)

;;; ---- a pixel's state ---------------------------------------------------------------------------------

(defmacro gs-words (n) `(make-array ,n :element-type '(unsigned-byte 32) :initial-element 0))
(defmacro gs-doubles (n) `(make-array ,n :element-type '(unsigned-byte 64) :initial-element 0))

;; a GS with a pixel in it: the memories are the GS's own
(defstruct (gspx (:include gsm) (:conc-name gspx-))
  (x 0 :type (unsigned-byte 32)) (y 0 :type (unsigned-byte 32)) (z 0 :type (unsigned-byte 32))
  (f 0 :type (unsigned-byte 32))
  (u 0 :type (unsigned-byte 32)) (v 0 :type (unsigned-byte 32))
  (c (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (o (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (tw 0 :type (unsigned-byte 32)) (th 0 :type (unsigned-byte 32))
  (iu 0 :type (unsigned-byte 32)) (iv 0 :type (unsigned-byte 32))
  (fu 0 :type (unsigned-byte 32)) (fv 0 :type (unsigned-byte 32))
  (tu 0 :type (unsigned-byte 32)) (tv 0 :type (unsigned-byte 32))
  (raw 0 :type (unsigned-byte 32)) (kind 0 :type (unsigned-byte 32))
  (te (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (sum (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (dst 0 :type (unsigned-byte 32)) (dbit 0 :type (unsigned-byte 32)) (fw 0 :type (unsigned-byte 32))
  (dc (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (zd 0 :type (unsigned-byte 32))
  (keep 1 :type (unsigned-byte 32)) (wc 1 :type (unsigned-byte 32)) (wa 1 :type (unsigned-byte 32))
  (wz 1 :type (unsigned-byte 32)) (mix 1 :type (unsigned-byte 32))
  ;; the row's and the primitive's (prim.lisp)
  (first 0 :type (unsigned-byte 32)) (past 0 :type (unsigned-byte 32))
  (aq (gs-words 5) :type (simple-array (unsigned-byte 32) (5))) (ar (gs-words 5) :type (simple-array (unsigned-byte 32) (5)))
  (af (gs-words 5) :type (simple-array (unsigned-byte 32) (5)))
  (i1 1 :type (unsigned-byte 32)) (i2 2 :type (unsigned-byte 32)) (area 1 :type (unsigned-byte 32)) (refused 0 :type (unsigned-byte 32))
  (y0 0 :type (unsigned-byte 32)) (y1 0 :type (unsigned-byte 32))
  (side (gs-words 3) :type (simple-array (unsigned-byte 32) (3)))
  (eq (gs-words 3) :type (simple-array (unsigned-byte 32) (3))) (eqy (gs-words 3) :type (simple-array (unsigned-byte 32) (3)))
  (er (gs-words 3) :type (simple-array (unsigned-byte 32) (3))) (ery (gs-words 3) :type (simple-array (unsigned-byte 32) (3)))
  (em (make-array 3 :element-type '(unsigned-byte 32) :initial-element 1) :type (simple-array (unsigned-byte 32) (3)))
  (pq (gs-doubles 5) :type (simple-array (unsigned-byte 64) (5))) (pqy (gs-doubles 5) :type (simple-array (unsigned-byte 64) (5)))
  (pr (gs-doubles 5) :type (simple-array (unsigned-byte 64) (5))) (pry (gs-doubles 5) :type (simple-array (unsigned-byte 64) (5)))
  (aqx (gs-words 5) :type (simple-array (unsigned-byte 32) (5))) (arx (gs-words 5) :type (simple-array (unsigned-byte 32) (5)))
  (afx (gs-words 5) :type (simple-array (unsigned-byte 32) (5))))

(defisa gs-pixel :width 8 :word 72 :endian :little :state gspx
  :doc "the Graphics Synthesizer's pixel, [GSUM] \"Pixel Operation\": a stage's number above the register that rules it")

(defregs gspx
  (x :width 32 :doc "the pixel's place, in window coordinates") (y :width 32)
  (z :width 32 :doc "its depth; from ZLOAD on as ZBUF's format holds it")
  (f :width 8 :storage 32 :doc "its fog coefficient")
  (u :width 32 :doc "its texture coordinates in sixteenths of a texel, two's complement") (v :width 32)
  (c :count 4 :width 8 :storage 32 :doc "its colour, R G B A")
  (o :count 3 :width 32 :doc "R G B between blending and COLCLAMP, signed")
  (tw :width 11 :storage 32 :doc "the texture's width and height less 1") (th :width 11 :storage 32)
  (iu :width 32 :doc "the first of its texels, unwrapped") (iv :width 32)
  (fu :width 4 :storage 32 :doc "how far it lies from that one to the next, in sixteenths") (fv :width 4 :storage 32)
  (tu :width 11 :storage 32 :doc "the texel that TEXEL reads") (tv :width 11 :storage 32)
  (raw :width 32 :doc "that texel as stored, or its CLUT entry")
  (kind :width 2 :storage 32 :doc "what TEXA gives it: 0 nothing, 1 the alpha of 24 bits, 2 the widening of 16")
  (te :count 4 :width 8 :storage 32 :doc "the texel, R G B A")
  (sum :count 4 :width 16 :storage 32 :doc "the filter's sum so far, 256 texels' at most")
  (dst :width 32 :doc "FRAME's pixel as stored") (dc :count 4 :width 8 :storage 32 :doc "the same as R G B A")
  (dbit :width 2 :storage 32 :doc "the bit DATE tests, 2: the format has none")
  (fw :width 6 :storage 32 :doc "FRAME's width, which is ZBUF's too")
  (zd :width 32 :doc "ZBUF's pixel")
  (keep :width 1 :storage 32 :doc "1: no test has failed")
  (wc :width 1 :storage 32 :doc "1: the colour may be written") (wa :width 1 :storage 32 :doc "its alpha")
  (wz :width 1 :storage 32 :doc "the depth")
  (mix :width 1 :storage 32 :doc "1: BLEND blends")
  ;; the row's, which GS-ROW's instructions write (prim.lisp). A value is one of five: 0 the depth, 1 to 4 the colour's R G B A
  (first :width 32 :doc "the first of the row's pixels the primitive covers, signed, and the one past the last") (past :width 32)
  (aq :count 5 :width 32 :doc "a value at FIRST is AQ + AR / AREA, and one pixel on AQX + ARX / AREA more") (ar :count 5 :width 31 :storage 32)
  (af :count 5 :width 21 :storage 32 :doc "AR / AREA in 20 bits of fraction, rounded down, and 1; AFX the same of ARX")
  ;; the primitive's, which GS-SETUP's write
  (aqx :count 5 :width 32) (arx :count 5 :width 31 :storage 32) (afx :count 5 :width 21 :storage 32)
  (area :width 31 :storage 32 :doc "twice the triangle's area in square sixteenths of a pixel; 1 where it has none")
  (refused :width 2 :storage 32 :doc "why the programs draw nothing of it: 0 they do, 1 AREA would need more than 31 bits, 2 a texture, 3 fog")
  (y0 :width 32 :doc "the first row it may cover, signed, and the one past the last") (y1 :width 32)
  (vx :count 4 :width 32 :slot gsm-vx :doc "the vertices' places in sixteenths, signed, their depths and colours") (vy :count 4 :width 32 :slot gsm-vy)
  (vz :count 4 :width 32 :slot gsm-vz) (vc :count 4 :width 32 :slot gsm-vc)
  (i1 :width 2 :storage 32 :doc "vertices 1 and 2 in the order that has the inside on each edge's right hand") (i2 :width 2 :storage 32)
  (side :count 3 :width 2 :storage 32 :doc "what an edge bounds in a row: 0 nothing, 1 the first pixel, 2 the last one")
  (eq :count 3 :width 32 :doc "that bound in row Y: EQ + EQY Y + floor((ER + ERY Y) / EM)") (eqy :count 3 :width 32)
  (er :count 3 :width 32) (ery :count 3 :width 32) (em :count 3 :width 32)
  (pq :count 5 :width 64 :doc "a value at pixel (0, Y): PQ + PQY Y + (PR + PRY Y) / AREA") (pqy :count 5 :width 64)
  (pr :count 5 :width 64) (pry :count 5 :width 64)
  ;; the memories
  (vram :count 1048576 :width 32 :slot gsm-mem :doc "local memory, where a texel is read")
  (clut :count 256 :width 32 :slot gsm-clut :doc "the CLUT buffer")
  (target :count 1048576 :width 32 :alias (vram 0) :doc "local memory, FRAME's buffer")
  (depth :count 1048576 :width 32 :alias (vram 0) :doc "local memory, ZBUF's buffer"))

;;; ---- the forms of a stage -----------------------------------------------------------------------------

(defmacro defgspixel (name stage reg doc &body body)
  "the instruction NAME of stage STAGE, its word general register REG's, its fields REG's"
  (let ((e (insn-encoding (gs-reg-insn reg))))
    `(definsn gs-pixel ,name ,(format nil "~8,'0B~A" stage (subseq e (position #\Space e)))
       (:doc ,doc)
       ,@body)))

(defmacro defgspixel4 (name stage reg doc &body body)
  "NAME0 to NAME3 at stages STAGE to STAGE + 3: the filter's four texels, DU and DV 0 or 1 in BODY"
  `(progn ,@(loop for k below 4
                  collect `(defgspixel ,(intern (format nil "~A~D" name k) :isa.gs) ,(+ stage k) ,reg ,doc
                             ,@(subst (ash k -1) 'dv (subst (logand k 1) 'du body))))))

;;; ---- a pixel of a buffer: a field of a word -----------------------------------------------------------

(defmacro gs-place-word (psm bp bw x y)
  "the word of local memory that holds pixel (X, Y) of a buffer of format PSM (lmem.lisp)"
  `(case ,psm
     ((#x30 #x31) (texfmt-gs-addr32 ,bp ,bw ,x ,y 1))
     (#x02 (ash (texfmt-gs-addr16 ,bp ,bw ,x ,y 0 0) -1)) (#x0A (ash (texfmt-gs-addr16 ,bp ,bw ,x ,y 1 0) -1))
     (#x32 (ash (texfmt-gs-addr16 ,bp ,bw ,x ,y 0 1) -1)) (#x3A (ash (texfmt-gs-addr16 ,bp ,bw ,x ,y 1 1) -1))
     (#x13 (ash (texfmt-gs-addr8 ,bp ,bw ,x ,y) -2)) (#x14 (ash (texfmt-gs-addr4 ,bp ,bw ,x ,y) -3))
     (t (texfmt-gs-addr32 ,bp ,bw ,x ,y 0))))

(defmacro gs-place-bit (psm bp bw x y)
  "the bit of that word it starts at"
  `(case ,psm
     (#x02 (* 16 (logand (texfmt-gs-addr16 ,bp ,bw ,x ,y 0 0) 1))) (#x0A (* 16 (logand (texfmt-gs-addr16 ,bp ,bw ,x ,y 1 0) 1)))
     (#x32 (* 16 (logand (texfmt-gs-addr16 ,bp ,bw ,x ,y 0 1) 1))) (#x3A (* 16 (logand (texfmt-gs-addr16 ,bp ,bw ,x ,y 1 1) 1)))
     (#x13 (* 8 (logand (texfmt-gs-addr8 ,bp ,bw ,x ,y) 3))) (#x14 (* 4 (logand (texfmt-gs-addr4 ,bp ,bw ,x ,y) 7)))
     ((#x1B #x24) 24) (#x2C 28) (t 0)))

(defmacro gs-place-mask (psm)
  "the bits a pixel of format PSM has, from bit 0; a PSM the GS does not name is a word"
  `(case ,psm ((#x01 #x31) #xFFFFFF) ((#x02 #x0A #x32 #x3A) #xFFFF) ((#x13 #x1B) #xFF) ((#x14 #x24 #x2C) #xF)
     (t #xFFFFFFFF)))

(defmacro gs-place-read (memory psm bp bw x y)
  "pixel (X, Y) of a buffer in the memory named MEMORY, its bits alone"
  `(logand (ash (reg ,memory (gs-place-word ,psm ,bp ,bw ,x ,y)) (- (gs-place-bit ,psm ,bp ,bw ,x ,y)))
           (gs-place-mask ,psm)))

(defmacro gs-place-write (allowed memory psm bp bw x y value)
  "VALUE's bits as that pixel where ALLOWED holds, the word's other bits kept"
  `(let* ((a (gs-place-word ,psm ,bp ,bw ,x ,y)) (s (gs-place-bit ,psm ,bp ,bw ,x ,y)) (m (gs-place-mask ,psm))
          (w (logior (logand (reg ,memory a) (wrap 32 (lognot (wrap 32 (ash m s))))) (wrap 32 (ash (logand ,value m) s)))))
     (declare (type (unsigned-byte 32) a m w) (type (integer 0 28) s))
     (when ,allowed (set-reg ,memory a w))
     nil))

(defmacro gs-pack16 (v)
  "the 16-bit colour of V's top bits (A8B8G8R8)"
  `(logior (ldb (byte 5 3) ,v) (ash (ldb (byte 5 11) ,v) 5) (ash (ldb (byte 5 19) ,v) 10) (ash (ldb (byte 1 31) ,v) 15)))

;;; ---- which pixels -------------------------------------------------------------------------------------

(defgspixel scissor #x01 SCISSOR "the scissor rectangle"
  (set-registers (keep (if (or (< (reg x) scax0) (> (reg x) scax1) (< (reg y) scay0) (> (reg y) scay1)) 0 (reg keep)))))

(defgspixel scanmsk #x02 SCANMSK "the lines left out: 2 the even ones, 3 the odd ones"
  (set-registers (keep (if (and (>= msk 2) (= (logand (reg y) 1) (- msk 2))) 0 (reg keep)))))

;;; ---- the texel ---------------------------------------------------------------------------------------

(defgspixel texsize #x10 TEX0 "the texture's size, for CLAMP"
  (set-registers (tw (- (ash 1 (min 10 tw)) 1)) (th (- (ash 1 (min 10 th)) 1))))

(defgspixel texpoint #x11 TEX1
    "the texel under the point; LINEAR: the first of the four around it, whose centres are at half a texel"
  (set-registers (fu (logand (- (reg u) 8) 15))
          (fv (logand (- (reg v) 8) 15))
          (iu (wrap 32 (ash (sext 32 (wrap 32 (- (reg u) (if (= mmag 1) 8 0)))) -4)))
          (iv (wrap 32 (ash (sext 32 (wrap 32 (- (reg v) (if (= mmag 1) 8 0)))) -4)))))

(defmacro gs-clamped (c mode last lo hi)
  "texel coordinate C (32 bits, signed) by CLAMP's MODE: repeat, clamp, region clamp, region repeat"
  `(let ((c (sext 32 (wrap 32 ,c))))
     (declare (type (signed-byte 32) c))
     (case ,mode (0 (logand c ,last)) (1 (max 0 (min c ,last))) (2 (max ,lo (min c ,hi))) (t (logior (logand c ,lo) ,hi)))))

(defgspixel4 clamp #x14 CLAMP "the wrap modes, on one of the four texels"
  (set-registers (tu (gs-clamped (+ (reg iu) du) wms (reg tw) minu maxu)) (tv (gs-clamped (+ (reg iv) dv) wmt (reg th) minv maxv))))

(defgspixel texel #x18 TEX0 "the texel in local memory, or its CLUT entry (CSA: which 16 of them a 4-bit one has)"
  (let ((s (gs-place-read vram psm tbp0 tbw (reg tu) (reg tv))))
    (declare (type (unsigned-byte 32) s))
    (set-registers (raw (case psm
                   ((#x13 #x1B) (logand (reg clut (logand s 255)) (if (= cpsm 0) #xFFFFFFFF #xFFFF)))
                   ((#x14 #x24 #x2C) (logand (reg clut (logand (+ (* 16 csa) s) 255)) (if (= cpsm 0) #xFFFFFFFF #xFFFF)))
                   (t s)))
            (kind (case psm
                    ((#x01 #x31) 1) ((#x02 #x0A #x32 #x3A) 2)
                    ((#x13 #x1B #x14 #x24 #x2C) (if (= cpsm 0) 0 2))
                    (t 0))))))

(defgspixel texa #x19 TEXA "the stored texel as R G B A of 8 bits; the alpha it lacks is TA0, TA1, or 0 (AEM, a black one)"
  (set-registers ((te 0) (if (= (reg kind) 2) (ash (ldb (byte 5 0) (reg raw)) 3) (ldb (byte 8 0) (reg raw))))
          ((te 1) (if (= (reg kind) 2) (ash (ldb (byte 5 5) (reg raw)) 3) (ldb (byte 8 8) (reg raw))))
          ((te 2) (if (= (reg kind) 2) (ash (ldb (byte 5 10) (reg raw)) 3) (ldb (byte 8 16) (reg raw))))
          ((te 3) (case (reg kind)
                    (0 (ldb (byte 8 24) (reg raw)))
                    (1 (if (and (= aem 1) (= (reg raw) 0)) 0 ta0))
                    (t (if (logbitp 15 (reg raw)) ta1 (if (and (= aem 1) (= (logand (reg raw) #x7FFF) 0)) 0 ta0)))))))

(defgspixel4 filter #x1C TEX1 "LINEAR: one of the four texels by its share, and with the last the sum as the texel"
  (let ((w (* (if (= du 1) (reg fu) (- 16 (reg fu))) (if (= dv 1) (reg fv) (- 16 (reg fv))))))
    (declare (type (unsigned-byte 32) w))
    ;; DU and DV are the stage's own: one of the two is left
    (if (= (+ du dv) 2)
        (set-registers ((te i 4) (wrap 8 (ash (+ (reg sum i) (* w (reg te i))) -8))))
        (set-registers ((sum i 4) (wrap 16 (+ (if (= (+ du dv) 0) 0 (reg sum i)) (* w (reg te i)))))))))

(defgspixel tfx #x20 TEX0 "the texture function: 0 modulate, 1 decal, 2 highlight, 3 highlight2; TCC: the texel's alpha counts"
  (set-registers ((c i 3) (case tfx
                     (0 (min 255 (ash (* (reg c i) (reg te i)) -7)))
                     (1 (reg te i))
                     (t (min 255 (+ (ash (* (reg c i) (reg te i)) -7) (reg c 3))))))
          ((c 3) (if (= tcc 0)
                     (reg c 3)
                     (case tfx
                       (0 (min 255 (ash (* (reg c 3) (reg te 3)) -7)))
                       (2 (min 255 (+ (reg te 3) (reg c 3))))
                       (t (reg te 3)))))))

(defgspixel fog #x21 FOGCOL "towards the fog's colour: (F C + (255 - F) FOGCOL) >> 8"
  (set-registers ((c 0) (wrap 8 (ash (+ (* (reg f) (reg c 0)) (* (- 255 (reg f)) fcr)) -8)))
          ((c 1) (wrap 8 (ash (+ (* (reg f) (reg c 1)) (* (- 255 (reg f)) fcg)) -8)))
          ((c 2) (wrap 8 (ash (+ (* (reg f) (reg c 2)) (* (- 255 (reg f)) fcb)) -8)))))

;;; ---- the tests ---------------------------------------------------------------------------------------

(defgspixel atest #x28 TEST "the alpha test, and what AFAIL still writes: 0 nothing, 1 the colour, 2 the depth, 3 R G B"
  (let ((pass (if (or (= ate 0)
                      (case atst
                        (0 nil) (1 t) (2 (< (reg c 3) alpha-ref)) (3 (<= (reg c 3) alpha-ref)) (4 (= (reg c 3) alpha-ref))
                        (5 (>= (reg c 3) alpha-ref)) (6 (> (reg c 3) alpha-ref)) (t (/= (reg c 3) alpha-ref))))
                  1 0)))
    (declare (type (unsigned-byte 1) pass))
    (set-registers (keep (if (or (= pass 1) (/= afail 0)) (reg keep) 0))
            (wz (if (or (= pass 1) (= afail 2)) (reg wz) 0))
            (wc (if (or (= pass 1) (/= afail 2)) (reg wc) 0))
            (wa (if (or (= pass 1) (/= afail 3)) (reg wa) 0)))))

(defgspixel fload #x29 FRAME "the target's pixel: as stored, and as R G B A (a 24-bit one's alpha is 80h)"
  (let ((d (gs-place-read target psm (* 32 fbp) fbw (logand (reg x) 2047) (logand (reg y) 2047))))
    (declare (type (unsigned-byte 32) d))
    (set-registers (dst d)
            (fw fbw)
            (dbit (case psm (#x01 2) ((#x02 #x0A) (ldb (byte 1 15) d)) (t (ldb (byte 1 31) d))))
            ((dc 0) (case psm ((#x02 #x0A #x32 #x3A) (ash (ldb (byte 5 0) d) 3)) (t (ldb (byte 8 0) d))))
            ((dc 1) (case psm ((#x02 #x0A #x32 #x3A) (ash (ldb (byte 5 5) d) 3)) (t (ldb (byte 8 8) d))))
            ((dc 2) (case psm ((#x02 #x0A #x32 #x3A) (ash (ldb (byte 5 10) d) 3)) (t (ldb (byte 8 16) d))))
            ((dc 3) (case psm
                      ((#x02 #x0A #x32 #x3A) (ash (ldb (byte 1 15) d) 7)) ((#x01 #x31) #x80) (t (ldb (byte 8 24) d)))))))

(defgspixel date #x2A TEST "the destination alpha test: a target with an alpha passes where its top bit is DATM"
  (set-registers (keep (if (and (= date 1) (/= (reg dbit) 2) (/= (reg dbit) datm)) 0 (reg keep)))))

(defgspixel zload #x2B ZBUF "the depth held to what ZBUF's format keeps, and the one there; ZMSK: none is written"
  (let ((form (logior #x30 psm)))
    (declare (type (unsigned-byte 8) form))
    (set-registers (z (case form (#x30 (reg z)) (#x31 (min (reg z) #xFFFFFF)) (t (min (reg z) #xFFFF))))
            (zd (gs-place-read depth form (* 32 zbp) (reg fw) (logand (reg x) 2047) (logand (reg y) 2047)))
            (wz (if (= zmsk 1) 0 (reg wz))))))

(defgspixel ztest #x2C TEST "the depth test: never, always, not farther, nearer"
  (set-registers (keep (if (case ztst (0 nil) (1 t) (2 (>= (reg z) (reg zd))) (t (> (reg z) (reg zd)))) (reg keep) 0))))

;;; ---- the colour written ------------------------------------------------------------------------------

(defgspixel pabe #x30 PABE "blended only where the source alpha's top bit is set"
  (set-registers (mix (if (and (= pabe 1) (< (reg c 3) 128)) 0 (reg mix)))))

(defmacro gs-side (k i) "ALPHA's A, B or D: the source's channel I, the target's, or 0" `(case ,k (0 (reg c ,i)) (1 (reg dc ,i)) (t 0)))

(defgspixel blend #x31 ALPHA "((A - B) * C >> 7) + D, not held to 8 bits yet"
  (let ((k (case c (0 (reg c 3)) (1 (reg dc 3)) (t fix))))
    (declare (type (unsigned-byte 8) k))
    (set-registers ((o i 3) (if (= (reg mix) 1)
                         (wrap 32 (+ (ash (* (- (gs-side a i) (gs-side b i)) k) -7) (gs-side d i)))
                         (reg c i))))))

(defgspixel plain #x32 PRIM "no blending (ABE 0): the colour as it is"
  (set-registers ((o i 3) (reg c i))))

(defgspixel dither #x33 DIMX "the dither matrix's value for the pixel's place, signed 3 bits: two of its rows are 32 bits"
  (let* ((rows (if (= (logand (reg y) 2) 0) (ldb (byte 32 0) insn) (ldb (byte 32 32) insn)))
         (m (logand (ash rows (- (+ (* 16 (logand (reg y) 1)) (* 4 (logand (reg x) 3))))) 7)))
    (declare (type (unsigned-byte 32) rows) (type (unsigned-byte 3) m))
    (set-registers ((o i 3) (wrap 32 (+ (reg o i) (if (>= m 4) (- m 8) m)))))))

(defgspixel colclamp #x34 COLCLAMP "back to 8 bits: held at 0 and 255, or wrapped"
  (set-registers ((c i 3) (if (= clamp 1) (satu 8 (sext 32 (reg o i))) (logand (reg o i) 255)))))

(defgspixel fba #x35 FBA "the stored alpha's top bit set"
  (set-registers ((c 3) (if (= fba 1) (logior (reg c 3) #x80) (reg c 3)))))

;;; ---- the stores --------------------------------------------------------------------------------------

(defgspixel zstore #x38 ZBUF "the depth"
  (let ((form (logior #x30 psm)))
    (declare (type (unsigned-byte 8) form))
    (gs-place-write (and (= (reg keep) 1) (= (reg wz) 1))
                    depth form (* 32 zbp) (reg fw) (logand (reg x) 2047) (logand (reg y) 2047) (reg z))))

(defgspixel fstore #x39 FRAME
    "the colour as the target's format keeps it; the bits of FBMSK, and the alpha where only R G B is written, stay"
  (let* ((o (logior (reg c 0) (ash (reg c 1) 8) (ash (reg c 2) 16) (ash (reg c 3) 24)))
         ;; AFAIL's R G B alone is a rule of the 32-bit formats ([PCSX2] GSRegs.h GetAFAIL)
         (stay (if (and (= (reg wa) 0) (= (logand psm 15) 0)) (logior fbmsk #xFF000000) fbmsk))
         (new (case psm ((#x02 #x0A) (gs-pack16 o)) (t o)))
         (old (case psm ((#x02 #x0A) (gs-pack16 stay)) (t stay))))
    (declare (type (unsigned-byte 32) o stay new old))
    (gs-place-write (and (= (reg keep) 1) (= (reg wc) 1))
                    target psm (* 32 fbp) fbw (logand (reg x) 2047) (logand (reg y) 2047)
                    (logior (logand (reg dst) old) (logand new (wrap 32 (lognot old)))))))

;;; ---- what a triangle gives the pixel ------------------------------------------------------------------
;;; PRIM is their word, the primitive's own register; it has no field that rules them.
;;;
;;; A value at the pixel, K after its row's first, is the quotient (N + NX K) / AREA of whole numbers, rounded down. ROW and
;;; SET-UP have divided: N = AQ AREA + AR and NX = AQX AREA + ARX. What is left is floor((AR + ARX K) / AREA), and 32
;;; bits give it exactly:
;;;
;;;   EST = (AF + AFX K) >> 20       the same in 20 bits of fraction. AF and AFX are rounded up, each by at most one
;;;                                  unit, so the sum is above the true quotient, by at most K + 1 units: 2^11 of the
;;;                                  2^20 that make one. So EST is the quotient or one more, never two
;;;   REST = AR + ARX K - EST AREA   below 0, and at least -AREA, exactly where it is one more; else below AREA. AREA is
;;;                                  below 2^31, so the 32 bits of REST have its sign, whatever was cut above them
;;;
;;; isel_gsplane (tests/isel/gsplane.lisp) has the solver prove each step for every AREA below 2^31 and K below 2^11.

(defmacro gs-value (n)
  "value N at the pixel, in 32 bits"
  `(let* ((k (wrap 11 (- (reg x) (reg first)))) (est (ash (+ (reg af ,n) (* (reg afx ,n) k)) -20))
          (rest (wrap 32 (- (+ (reg ar ,n) (* (reg arx ,n) k)) (* est (reg area))))))
     (declare (type (unsigned-byte 11) k) (type (unsigned-byte 12) est) (type (unsigned-byte 32) rest))
     (wrap 32 (- (+ (reg aq ,n) (* (reg aqx ,n) k) est) (ash rest -31)))))

(defgspixel cover #x03 PRIM "is the pixel one of those its row covers?"
  (set-registers (keep (if (and (<= (sext 32 (reg first)) (sext 32 (reg x))) (< (sext 32 (reg x)) (sext 32 (reg past)))) (reg keep) 0))))

(defgspixel depth #x04 PRIM "a triangle's depth"
  (set-registers (z (gs-value 0))))

(defgspixel gouraud #x05 PRIM "a triangle's colour (IIP 1)"
  (set-registers ((c 0) (wrap 8 (gs-value 1))) ((c 1) (wrap 8 (gs-value 2))) ((c 2) (wrap 8 (gs-value 3))) ((c 3) (wrap 8 (gs-value 4)))))

(defun gs-pixel-unassigned (p stage value)
  "a stage of no instruction, which no program of GS-PIXEL-PROGRAM's has: counted with the unknown register writes"
  (declare (type gspx p) (type (unsigned-byte 8) stage) (type (unsigned-byte 64) value) (ignore stage value))
  (setf (gsm-unknown p) (wrap 32 (+ (gsm-unknown p) 1)))
  nil)

(define-executor gs-pixel-step gs-pixel :illegal gs-pixel-unassigned :parts ((stage 8) (value 64)))

;;; ---- a drawing state's program -----------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 8) (40)) *gs-pixel-stage*)
         (type (simple-array (unsigned-byte 64) (40)) *gs-pixel-word*))
;; 40 is more than any program has: every stage once, TEXEL and TEXA for each of the four texels
(defvar *gs-pixel-stage* (make-array 40 :element-type '(unsigned-byte 8) :initial-element 0) "the program's stages")
(defvar *gs-pixel-word* (make-array 40 :element-type '(unsigned-byte 64) :initial-element 0) "and their registers")

(defun gs-pixel-program (g attr)
  "the program of a primitive of attributes ATTR, from the registers of its context, into *GS-PIXEL-STAGE* and
   *GS-PIXEL-WORD* -> its words. A stage that its register switches off is left out. A triangle's pixel starts with
   the colour of the vertex that kicked it, for a flat one, and has the rest from its row (prim.lisp)"
  (declare (type gsm g) (type (unsigned-byte 32) attr))
  (let* ((n 0) (ctx (gs-field PRIM ctxt attr)) (tex0 (greg tex0 ctx)) (tex1 (greg tex1 ctx)) (test (greg test ctx))
         (frame (greg frame ctx)) (fpsm (gs-field FRAME psm frame)) (zte (gs-field TEST zte test)))
    (declare (type (unsigned-byte 32) n))
    (macrolet ((stage (name value)
                 `(setf (aref *gs-pixel-stage* n) ,(ash (insn-match (find-insn 'gs-pixel name)) -64)
                        (aref *gs-pixel-word* n) ,value
                        n (+ n 1)))
               (texel (k)
                 `(progn (stage ,(intern (format nil "CLAMP~D" k) :isa.gs) (greg clamp ctx))
                         (stage texel tex0) (stage texa (greg texa)))))
      ;; a triangle's pixel: covered by its row (which the scissor has cut), and what it interpolates
      (when (<= 3 (gs-field PRIM prim attr) 5)
        (stage cover attr)
        (when (= zte 1) (stage depth attr))
        (when (= (gs-field PRIM iip attr) 1) (stage gouraud attr)))
      (stage scissor (greg scissor ctx))
      (when (>= (gs-field SCANMSK msk (greg scanmsk)) 2) (stage scanmsk (greg scanmsk)))
      (when (= (gs-field PRIM tme attr) 1)
        (stage texsize tex0) (stage texpoint tex1)
        (if (= (gs-field TEX1 mmag tex1) 0)
            (texel 0)
            (progn (texel 0) (stage filter0 tex1) (texel 1) (stage filter1 tex1)
                   (texel 2) (stage filter2 tex1) (texel 3) (stage filter3 tex1)))
        (stage tfx tex0))
      (when (= (gs-field PRIM fge attr) 1) (stage fog (greg fogcol)))
      (when (= (gs-field TEST ate test) 1) (stage atest test))
      (stage fload frame)
      (when (= (gs-field TEST date test) 1) (stage date test))
      (when (= zte 1) (stage zload (greg zbuf ctx)) (stage ztest test))
      (if (= (gs-field PRIM abe attr) 0)
          (stage plain attr)
          (progn (when (= (gs-field PABE pabe (greg pabe)) 1) (stage pabe (greg pabe)))
                 (stage blend (greg alpha ctx))))
      ;; DIMX is for the 16-bit formats of a colour alone
      (when (and (= (gs-field DTHE dthe (greg dthe)) 1) (or (= fpsm #x02) (= fpsm #x0A))) (stage dither (greg dimx)))
      (stage colclamp (greg colclamp))
      (when (= (gs-field FBA fba (greg fba ctx)) 1) (stage fba (greg fba ctx)))
      (when (= zte 1) (stage zstore (greg zbuf ctx)))
      (stage fstore frame))
    n))

(defun gs-pixel-start (p x y z color fog u v)
  "P as a primitive gives a pixel: at (X, Y), depth Z, COLOR (A8B8G8R8, before the texture), FOG, the texture
   coordinates U V in sixteenths of a texel; nothing tested yet"
  (declare (type gspx p) (type (signed-byte 32) x y u v) (type (unsigned-byte 32) z color) (type (unsigned-byte 8) fog))
  (setf (gspx-x p) (wrap 32 x) (gspx-y p) (wrap 32 y) (gspx-z p) z (gspx-f p) fog (gspx-u p) (wrap 32 u) (gspx-v p) (wrap 32 v)
        (gspx-keep p) 1 (gspx-wc p) 1 (gspx-wa p) 1 (gspx-wz p) 1 (gspx-mix p) 1)
  (dotimes (i 4) (setf (aref (gspx-c p) i) (ldb (byte 8 (* 8 i)) color)))
  nil)
