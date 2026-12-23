;;;; pass.lisp - the DS rendering engine's passes over the whole picture as instructions: the rear plane, edge marking, fog.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Before the polygons the picture is the rear plane's; after them edges are marked and fog is laid over it (raster.lisp's
;;;; RASTER-CLEAR, RASTER-EDGES and RASTER-FOG, whose header names the sources). Each rule is an instruction here, as a
;;;; polygon's pixel has them (pixel.lisp), run once for each pixel of the picture. Two programs:
;;;;
;;;;   PASS-ASSEMBLE-REAR   the rear plane, or the clear image in texture memory: colour, depth and attributes
;;;;   PASS-ASSEMBLE-END    edge marking, then fog, where DISP3DCNT asks for them: the colour alone
;;;;
;;;; An instruction's word is its stage's number (*PASS-STAGES*, 8 bits) above a register of the machine (32 bits):
;;;; CLEAR_COLOR, CLEAR_DEPTH, CLRIMAGE_OFFSET or DISP3DCNT.
;;;;
;;;; A pixel is at X, Y, and every place in the picture is said with them, (PLACE x y), its neighbours' as well: with the
;;;; test that the neighbour is in the picture before it. All pixels of a pass may run at once, so none reads at another
;;;; place what the pass writes: edge marking reads its neighbours' depth and attributes, and writes colour. The colour
;;;; goes from edge marking to fog in the registers R, G, B and A.
;;;;
;;;; The registers a picture gives (PASS-BIND): EDGE_COLOR, the fog's table, FOG_COLOR and FOG_OFFSET.

(in-package :isa.ndsgx)

;;; ---- the registers -------------------------------------------------------------------------------

(defstruct (picture (:include pixel) (:conc-name picture-))
  (edge-color (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (8)))
  (fog-table (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (32)))
  (fog-color 0 :type u32) (fog-offset 0 :type u32)
  (x 0 :type u32) (y 0 :type u32) (flags 0 :type u32) (density 0 :type u32))

(defregs picture
  (target :count 49152 :width 32 :slot gx-col)
  (target-z :count 49152 :width 24 :slot gx-dep) (target-att :count 49152 :width 16 :slot gx-att)
  (texture :count 262144 :width 16 :slot pixel-texture)
  (edge-color :count 8 :width 16 :slot picture-edge-color) (fog-table :count 32 :width 8 :slot picture-fog-table)
  (fog-color :width 32 :slot picture-fog-color) (fog-offset :width 15 :slot picture-fog-offset)
  (x :width 8 :slot picture-x) (y :width 8 :slot picture-y)
  (r :width 6 :slot pixel-r) (g :width 6 :slot pixel-g) (b :width 6 :slot pixel-b) (a :width 5 :slot pixel-a)
  (z24 :width 24 :slot pixel-z24) (flags :width 16 :slot picture-flags)
  (density :width 8 :slot picture-density))           ; 0 to 128

;;; ---- the instructions -----------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *pass-stages* '(rear rear-depth rear-image store-all load edge density fog store)
    "the passes' stages, in their order; a stage's place is its number")
  (defun pass-stage (name)
    (or (position name *pass-stages*) (error "no stage ~S of a pass (the stages: ~{~(~A~)~^ ~})" name *pass-stages*))))

(defisa pass :width 40 :state picture :doc "the rules of a pass over the picture: a stage's number, then the machine's register")

(defmacro defpass (name stage encoding &body body)
  "the instruction NAME of STAGE where the machine's register is ENCODING (32 bits)"
  `(definsn pass ,name ,(format nil "~8,'0B ~A" (pass-stage stage) encoding) ,@body))

(defmacro place (x y) "the number of the picture's pixel at X, Y" `(+ (ash ,y 8) ,x))
(defmacro deep (d) "a 15-bit depth as 24 bits: the last value is the farthest" `(+ (* ,d #x200) (if (= ,d #x7FFF) #x1FF 0)))

(defpass rear rear "-- id:6 --- alpha:5 fog:1 color:15"
  (:doc "CLEAR_COLOR: the rear plane's colour, alpha, fog flag and polygon ID")
  (let* ((r1 (chan6 color 0)) (g1 (chan6 color 1)) (b1 (chan6 color 2)) (t1 (logior id (ash fog 12))))
    (set-rgb r1 g1 b1) (set-reg a alpha) (set-reg flags t1)))
(defpass rear-depth rear-depth "----------------- depth:15"
  (:doc "CLEAR_DEPTH")
  (set-reg z24 (deep depth)))
(defpass rear-image rear-image "---------------- oy:8 ox:8"
  (:doc "the clear image, scrolled by CLRIMAGE_OFFSET: colour and alpha in texture slot 2, depth and fog in slot 3")
  (let* ((i (+ (ash (logand (+ (reg y) oy) 255) 8) (logand (+ (reg x) ox) 255)))
         (c (reg texture (+ #x20000 i))) (d (reg texture (+ #x30000 i)))
         (r1 (chan6 c 0)) (g1 (chan6 c 1)) (b1 (chan6 c 2)) (a1 (if (logbitp 15 c) 31 0))
         (z1 (deep (logand d #x7FFF))) (t1 (logior (logand (reg flags) 63) (if (logbitp 15 d) +att-fog+ 0))))
    (set-rgb r1 g1 b1) (set-reg a a1) (set-reg z24 z1) (set-reg flags t1)))

(defmacro packed () "R, G, B and A as the picture holds them" '(logior (reg r) (ash (reg g) 8) (ash (reg b) 16) (ash (reg a) 24)))
(defpass store-all store-all "--------------------------------"
  (:doc "the pixel's colour, depth and attributes into the picture")
  (let* ((i (place (reg x) (reg y))) (c (packed)) (z1 (reg z24)) (t1 (reg flags)))
    (set-reg target i c) (set-reg target-z i z1) (set-reg target-att i t1)))

(defpass load load "--------------------------------"
  (:doc "the pixel as the polygons left it")
  (let* ((i (place (reg x) (reg y))) (c (reg target i)) (z1 (reg target-z i)) (t1 (reg target-att i))
         (r1 (bit-field c 0 6)) (g1 (bit-field c 8 6)) (b1 (bit-field c 16 6)) (a1 (bit-field c 24 5)))
    (set-rgb r1 g1 b1) (set-reg a a1) (set-reg z24 z1) (set-reg flags t1)))

(defmacro behind (inside x y)
  "1 where the neighbour at X, Y is in the picture (INSIDE), of another polygon ID, and farther"
  `(if ,inside
       (if (/= (logand (logxor (reg target-att (place ,x ,y)) (reg flags)) 63) 0)
           (if (< (reg z24) (reg target-z (place ,x ,y))) 1 0)
           0)
       0))
(defpass edge edge "-------------------------- 1 -----"
  (:doc "an opaque edge pixel beside a farther one of another polygon takes EDGE_COLOR's entry for its ID; its alpha stays")
  (let* ((mark (logior (behind (> (reg x) 0) (- (reg x) 1) (reg y)) (behind (< (reg x) 255) (+ (reg x) 1) (reg y))
                       (behind (> (reg y) 0) (reg x) (- (reg y) 1)) (behind (< (reg y) 191) (reg x) (+ (reg y) 1))))
         (own (if (= (logand (reg flags) (logior +att-edge+ +att-trans+)) +att-edge+) mark 0))
         (c (reg edge-color (bit-field (reg flags) 3 3)))
         (r1 (if (= own 1) (chan6 c 0) (reg r))) (g1 (if (= own 1) (chan6 c 1) (reg g))) (b1 (if (= own 1) (chan6 c 2) (reg b))))
    (set-rgb r1 g1 b1)))

(defpass density density "-------------------- shift:4 --------"
  (:doc "the fog's density at the pixel's depth: the table's entries lie 400h >> SHIFT apart from FOG_OFFSET on, in
         between it is mixed, before the first and past the last it is theirs; 127 is whole")
  (let* ((from (* (reg fog-offset) #x200)) (at (wrap 32 (ash (ash (wrap 32 (- (reg z24) from)) -2) shift)))
         (n (ash at -17)) (part (logand at #x1FFFF)) (before (< (reg z24) from))
         (lower (if before 0 (if (= n 0) 0 (min 31 (- n 1))))) (upper (if before 0 (min 31 n)))
         (d (ash (+ (* (logand (reg fog-table lower) 127) (- #x20000 part)) (* (logand (reg fog-table upper) 127) part)) -17)))
    (set-reg density (if (= d 127) 128 d))))

(defmacro fogged (file channel) "FILE mixed with the fog's CHANNEL by the density"
  `(wrap 6 (ash (+ (* ,channel (reg density)) (* (reg ,file) (- 128 (reg density)))) -7)))
(defmacro fog-alpha () '(wrap 5 (ash (+ (* (bit-field (reg fog-color) 16 5) (reg density)) (* (reg a) (- 128 (reg density)))) -7)))
(defpass fog-all fog "------------------------- 0 ------"
  (:doc "a pixel with the fog flag is mixed with FOG_COLOR, its alpha too")
  (when (/= (logand (reg flags) +att-fog+) 0)
    (let* ((r1 (fogged r (chan6 (reg fog-color) 0))) (g1 (fogged g (chan6 (reg fog-color) 1)))
           (b1 (fogged b (chan6 (reg fog-color) 2))) (a1 (fog-alpha)))
      (set-rgb r1 g1 b1) (set-reg a a1))))
(defpass fog-alone fog "------------------------- 1 ------"
  (:doc "DISP3DCNT bit 6: the alpha alone")
  (when (/= (logand (reg flags) +att-fog+) 0)
    (set-reg a (fog-alpha))))

(defpass store store "--------------------------------"
  (:doc "the pixel's colour into the picture")
  (let* ((i (place (reg x) (reg y))) (c (packed)))
    (set-reg target i c)))

(defun pass-illegal (cpu insn)
  (declare (type picture cpu) (type (unsigned-byte 40) insn) (ignore cpu))
  (host-write-string "ndsgx: no instruction of a pass has the word ") (host-write-hex insn 10) (host-newline)
  nil)
(define-executor pass-step pass :illegal pass-illegal)

;;; ---- the programs ---------------------------------------------------------------------------------

(defun pass-bind (px)
  "EDGE_COLOR and the fog's registers as the last swap latched them"
  (declare (type picture px))
  (let ((rr (gx-rraw px)))
    (dotimes (i 8) (setf (aref (picture-edge-color px) i) (raw16 rr (+ #x330 (* 2 i)))))
    (dotimes (i 32) (setf (aref (picture-fog-table px) i) (raw8 rr (+ #x360 i))))
    (setf (picture-fog-color px) (raw32 rr #x358) (picture-fog-offset px) (logand (raw16 rr #x35C) #x7FFF)))
  nil)

(defmacro pass-emit (stage register)
  "the instruction of STAGE for the machine's REGISTER, next in the program"
  `(setf (aref (pixel-program px) (pixel-steps px)) (logior ,(ash (pass-stage stage) 32) ,register)
         (pixel-steps px) (+ (pixel-steps px) 1)))

(defun pass-assemble-rear (px)
  "the program of the picture before the first polygon"
  (declare (type picture px))
  (let ((rr (gx-rraw px)))
    (setf (pixel-steps px) 0)
    (pass-emit rear (raw32 rr #x350))
    (if (logbitp 14 (gx-render-disp-cnt px))
        (pass-emit rear-image (raw16 rr #x356))
        (pass-emit rear-depth (raw16 rr #x354)))
    (pass-emit store-all 0))
  nil)

(defun pass-assemble-end (px)
  "the program of the picture after the last polygon; empty where DISP3DCNT asks for neither edges nor fog"
  (declare (type picture px))
  (let ((cnt (gx-render-disp-cnt px)))
    (declare (type u32 cnt))
    (setf (pixel-steps px) 0)
    (when (/= (logand cnt #xA0) 0)
      (pass-emit load cnt)
      (when (logbitp 5 cnt) (pass-emit edge cnt))
      (when (logbitp 7 cnt) (pass-emit density cnt) (pass-emit fog cnt))
      (pass-emit store cnt)))
  nil)
