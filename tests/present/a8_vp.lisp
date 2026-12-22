;;;; a8_vp.lisp - GPU-free test (present_a8_vp_{a610,a830}): an RSX draw's vertices by the Adreno's vertex stage.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; RSX commands draw with the raw Adreno path on the reference KGSL. Each draw it gives the chip is taken as the chip
;;;; finds it: the program in its buffer, the inputs the fetch would read at each vertex, the constants, the registers they
;;;; go to. The reference Adreno (ir3exec.lisp) runs it, and each corner's position and varyings are the RSX's interpreter's
;;;; for that vertex, bit by bit. What the chip does not take goes to the CPU, by its name.

(in-package :present)

(defconstant +w+ 64)
(defconstant +h+ 64)
(defconstant +io+ #x10000000)
(defconstant +control+ #x0FFFF000)
(defconstant +labels+ #x0FF00000)
(defparameter *bad* 0)
(defparameter *g* nil "the draw's state")
(defparameter *corners* 0 "the corners checked")

(defun want (what got expected)
  (unless (equal got expected) (incf *bad*))
  (format t "~:[WRONG~;ok   ~] ~A: ~A~@[, not ~A~]~%" (equal got expected) what got (and (not (equal got expected)) expected)))

(defun rd (bo at) (isa.adreno::host-adreno-map-read32 (aref (isa.adreno::kmd-map *a8r-k*) bo) at))

(defparameter *last* nil "the varyings and the program of the last draw written whole: a draw in the same state writes neither")

(defun vertex-of (record)
  "the guest's number of the draw's vertex RECORD"
  (let ((gfx *g*)) (if (= *sw-vp-indexed* 1) (aref *sw-vp-vuniq* record) (+ (gs draw first) record))))

(defun corner-vertex (corner)
  "the vertex the draw's index buffer names for CORNER"
  (let ((ix isa.adreno::*adr-index*) (bo2 (aref (isa.adreno::kmd-iova *a8r-k*) 2)))
    (assert (= (aref ix isa.adreno::+adr-ix-on+) 1))
    (rd 2 (+ (- (logior (aref ix isa.adreno::+adr-ix-lo+) (ash (aref ix isa.adreno::+adr-ix-hi+) 32)) bo2) (* 4 corner)))))

(defparameter *r* nil "the RSX")
(defparameter *st* nil "the state the last draw written was given")

(defun window (offset scale clip w) (+ offset (* scale (/ clip w))))

(defun chip-window (gpr)
  "the pixel of a corner whose position is the program's in r0, by the viewport the chip was given"
  (flet ((f (k) (bits-f32 (aref gpr k))) (v (k) (bits-f32 (aref *st* k))))
    (list (window (v isa.adreno::+adr-st-xoff+) (v isa.adreno::+adr-st-xscale+) (f 0) (f 3))
          (window (v isa.adreno::+adr-st-yoff+) (v isa.adreno::+adr-st-yscale+) (f 1) (f 3)))))

(defun rsx-window ()
  "the pixel of the interpreter's position for the vertex, by the RSX's own registers of the viewport: its offset at 0A20, its
   scale at 0A30"
  (flet ((o (c) (sw-vs-out 0 0 c)) (reg (at) (bits-f32 (aref (isa.rsx::rsx-regs *r*) (ash at -2)))))
    (list (window (reg #xA20) (reg #xA30) (o 0) (o 3)) (window (reg #xA24) (reg #xA34) (o 1) (o 3)))))

(defun chip-draw (vbuf count nvary vs instructions)
  "the vertices of a draw as the chip makes them, against the interpreter's"
  (setq *last* (list nvary vs instructions))
  (let ((st isa.adreno::*adr-vs*) (iova (isa.adreno::kmd-iova *a8r-k*)))
    (when (= (aref st isa.adreno::+adr-vs-on+) 1)
      (let* ((nin (aref st isa.adreno::+adr-vs-nin+)) (first (* 4 (aref st isa.adreno::+adr-vs-first+))) (stride (* 16 nin))
             (code (make-array instructions)) (consts (make-array 1024 :initial-element 0)) (wrong 0))
        (dotimes (i instructions)
          (let ((at (+ (- vs (aref iova 1)) (* 8 i)))) (setf (aref code i) (logior (rd 1 at) (ash (rd 1 (+ at 4)) 32)))))
        (dotimes (i (aref st isa.adreno::+adr-vs-nconsts+)) (setf (aref consts i) (aref isa.adreno::*adr-vs-consts* i)))
        (dotimes (block (ceiling count 8))
          (let ((n (min 8 (- count (* 8 block)))))
            (isa.adreno::ir3-exec code instructions 1 n consts (make-array 16 :initial-element 0) (vector 0 0 0 0) nil
                                  (lambda (gpr l)
                                    (dotimes (k (* 4 nin))
                                      (setf (aref gpr (+ first k))
                                            (rd 2 (+ (- vbuf (aref iova 2)) (* stride (corner-vertex (+ (* 8 block) l))) (* 4 k)))))))
            (dotimes (l n)
              (let* ((corner (+ (* 8 block) l)) (tri (floor corner 3)) (gpr (aref isa.adreno::*ix-regs* l))
                     (record (case (mod corner 3) (0 (aref *sw-ta* tri)) (1 (aref *sw-tb* tri)) (t (aref *sw-tc* tri)))))
                (present-sw-vertex *g* 0 (vertex-of record))
                (incf *corners*)
                (when (and (= (aref st isa.adreno::+adr-vs-on+) 1) (some (lambda (a b) (> (abs (- a b)) 0.01)) (chip-window gpr) (rsx-window)))
                  (when (< (incf wrong) 4) (format t "corner ~D at the pixel ~{~,2F ~}, the RSX's ~{~,2F ~}~%" corner (chip-window gpr) (rsx-window))))
                (dotimes (s (+ nvary 1))
                  (let ((v (if (= s 0) 0 (+ (aref *a8r-vary* (- s 1)) 1))))
                    (unless (= v 17)
                      (dotimes (c 4)
                        (let ((ours (aref gpr (+ (* 4 s) c))) (ref (f32-bits (sw-vs-out 0 v c))))
                          (unless (= ours ref)
                            (when (< (incf wrong) 4)
                              (format t "corner ~D output ~D.~D: ~8,'0X, the interpreter's ~8,'0X~%" corner v c ours ref))))))))))))
        (when (> wrong 0) (incf *bad*))
        (format t "~:[WRONG~;ok   ~] ~D corners, ~D instructions, ~D inputs of 16 bytes, ~D constants, ~D varyings (the clip w ~D), cull ~D~%"
                (= wrong 0) count (- instructions 64) nin (- (aref st isa.adreno::+adr-vs-nconsts+) isel::+ad-cb-base+) nvary
                (aref st isa.adreno::+adr-vs-w+) (aref st isa.adreno::+adr-vs-cull+))))))

(let ((full #'isa.adreno::adreno-draw) (delta #'isa.adreno::adreno-draw-delta) (same #'a8r-emit-same-state-draw)
      (take #'a8r-vp-take-inputs))
  (setf (symbol-function 'isa.adreno::adreno-draw)
        (lambda (k at scratch target pitch width height vbuf count nvary vs n &rest more)
          (setq *st* (car (last more)))
          (chip-draw vbuf count nvary vs n)
          (apply full k at scratch target pitch width height vbuf count nvary vs n more))
        (symbol-function 'isa.adreno::adreno-draw-delta)
        (lambda (k at scratch dirty target pitch width height vbuf count nvary vs n &rest more)
          (setq *st* (car (last more)))
          (chip-draw vbuf count nvary vs n)
          (apply delta k at scratch dirty target pitch width height vbuf count nvary vs n more))
        (symbol-function 'a8r-emit-same-state-draw)
        (lambda (at vbuf count stride) (chip-draw vbuf count (first *last*) (second *last*) (third *last*)) (funcall same at vbuf count stride))
        (symbol-function 'a8r-vp-take-inputs)
        (lambda (gfx vp records) (setq *g* gfx) (funcall take gfx vp records))))

(defun words128 (list) (loop for i in list append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

(defun vp-lit ()
  "o0 = c0..c3 . v0, a reciprocal square root and a multiply-add in the colour, the texture's coordinate as it comes; o5,
   which the fragment program does not read, too"
  (flet ((v (n) (isa.rsx::vp-src-bits :input 0)) (c () (isa.rsx::vp-src-bits :const 0)) (r (n) (isa.rsx::vp-src-bits :temp n)))
    (declare (ignorable #'r))
    (words128
     (append
      (loop for row below 4 for m in '("x" "y" "z" "w")
            collect (isa.rsx::vp-assemble :vec 'isa.rsx::vdp4 :vres t :dst 0 :vmask m :isrc 0 :csrc row :src0 (v 0) :src1 (c)))
      (list (isa.rsx::vp-assemble :sca 'isa.rsx::srsq :stmp 1 :smask "xyzw" :isrc 0 :src2 (v 0))
            (isa.rsx::vp-assemble :vec 'isa.rsx::vmad :vres t :dst 1 :isrc 3 :csrc 4 :src0 (v 3) :src1 (c) :src2 (r 1))
            (isa.rsx::vp-assemble :vec 'isa.rsx::vmul :vres t :dst 5 :isrc 3 :src0 (v 3) :src1 (v 3))
            (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 7 :isrc 8 :src0 (v 8) :end t))))))

(defun vp-indexed ()
  "o0 = v0 + c[a0.x]: a constant at an address the program computes"
  (words128
   (list (isa.rsx::vp-assemble :vec 'isa.rsx::varl :dtmp 0 :isrc 3 :src0 (isa.rsx::vp-src-bits :input 0))
         (isa.rsx::vp-assemble :vec 'isa.rsx::vadd :vres t :dst 0 :isrc 0 :csrc 4 :icst t :src0 (isa.rsx::vp-src-bits :input 0)
                               :src2 (isa.rsx::vp-src-bits :const 0))
         (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3 :src0 (isa.rsx::vp-src-bits :input 0) :end t))))

(defun fp-two ()
  (isa.rsx::fp-memory-words
   (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0))
         (isa.rsx::fp-assemble 'isa.rsx::add :dst 0 :attr 4 :src0 (isa.rsx::fp-src-bits :temp 0)
                               :src1 (isa.rsx::fp-src-bits :input 0) :end t))))

(defun fp-w ()
  "the window position's w: the clip w goes with the vertex"
  (isa.rsx::fp-memory-words
   (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 0 :src0 (isa.rsx::fp-src-bits :input 0 :swz "wwww") :end t))))

(defun arrays (mode first count)
  `((NV4097_SET_BEGIN_END ,mode) (NV4097_DRAW_ARRAYS ,(logior first (ash (- count 1) 24))) (NV4097_SET_BEGIN_END 0)))
(defun indexed (mode count)
  `((NV4097_SET_BEGIN_END ,mode) (NV4097_DRAW_INDEX_ARRAY ,(ash (- count 1) 24)) (NV4097_SET_BEGIN_END 0)))
(defun program (words)
  `((NV4097_SET_TRANSFORM_PROGRAM_LOAD 0) (NV4097_SET_TRANSFORM_PROGRAM ,@words) (NV4097_SET_TRANSFORM_PROGRAM_START 0)))
(defun constants (at &rest floats)
  `((NV4097_SET_TRANSFORM_CONSTANT_LOAD ,at) (NV4097_SET_TRANSFORM_CONSTANT ,@(mapcar #'f32-bits floats))))

(setq isa.adreno::*kmd-kernel* :kgsl isa.adreno::*kmd-trace* nil isa.adreno::*kmd-maps* nil *a8r-dispatch-mode* 1)
(setq *sw-open* 1)
(setf (pr-open *present*) 1)
(let* ((r (isa.rsx::make-rsx))
       (src `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
              (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
              (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
              (NV4097_SET_SURFACE_COLOR_TARGET 1)
              (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_VIEWPORT_OFFSET 32.0 32.0 0.5 0.0 32.0 -32.0 0.5 0.0)
              (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_COLOR_CLEAR_VALUE #xFF102030)
              (NV4097_CLEAR_SURFACE #xF0)
              ,@(program (vp-lit))
              ,@(constants 0 0.75 0.125 0.0 0.0  -0.125 0.75 0.0 0.1  0.0 0.0 0.5 0.0  0.0 0.0 0.25 1.0)
              ,@(constants 4 0.5 0.25 0.75 1.0)
              (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK #x4001)
              (NV4097_SET_SHADER_CONTROL #x40)
              (NV4097_SET_SHADER_PROGRAM #x20001)
              (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000 0 0 0 0 #x80102000)
              (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444 0 0 0 0 #x0822)
              (NV4097_SET_CULL_FACE_ENABLE 1)
              (NV4097_SET_FRONT_FACE #x0901) (NV4097_SET_CULL_FACE #x0405)
              ;; a triangle list, then a mesh by indices, its constants changed before it
              ,@(arrays 5 0 6)
              ,@(constants 4 1.0 0.5 0.25 0.5)
              (NV4097_SET_INDEX_ARRAY_ADDRESS #x103000 #x11)
              ,@(indexed 5 24)
              ;; a strip, a restart, a strip: 4 triangles over 7 of the vertices
              (NV4097_SET_RESTART_INDEX_ENABLE 1) (NV4097_SET_RESTART_INDEX #xFFFF)
              (NV4097_SET_INDEX_ARRAY_ADDRESS #x103100 #x11)
              ,@(indexed 6 9)
              (NV4097_SET_RESTART_INDEX_ENABLE 0)
              ;; the front faces culled, then a clockwise front: quads, a strip, a fan
              (NV4097_SET_CULL_FACE #x0404)
              ,@(arrays 8 0 8)
              (NV4097_SET_FRONT_FACE #x0900)
              ,@(arrays 6 0 7)
              (NV4097_SET_CULL_FACE_ENABLE 0)
              ,@(arrays 7 0 5)
              ;; what stays the CPU's: points, and a constant at a computed address
              ,@(arrays 1 0 4)
              ,@(program (vp-indexed))
              ,@(arrays 5 0 6)
              ;; the first program again, for a fragment program that reads the window position's w, then as it was, found
              ,@(program (vp-lit))
              (NV4097_SET_SHADER_PROGRAM #x20101)
              ,@(arrays 5 0 3)
              (NV4097_SET_SHADER_PROGRAM #x20001)
              ,@(arrays 5 3 3)
              ;; a viewport of a part of the target, one of scale 1 (positions in pixels), and one so small that the chip's guard
              ;; band does not reach over the target: the CPU's
              (NV4097_SET_VIEWPORT_OFFSET 16.0 24.0 0.5 0.0 8.0 -12.0 0.5 0.0)
              ,@(arrays 5 0 3)
              (NV4097_SET_VIEWPORT_OFFSET 0.0 0.0 0.5 0.0 1.0 1.0 0.5 0.0)
              ,@(arrays 5 0 3)
              (NV4097_SET_VIEWPORT_OFFSET 0.0 0.0 0.5 0.0 0.125 0.125 0.5 0.0)
              ,@(arrays 5 0 3)
              (GCM_FLIP_COMMAND 0)
              done (:jump done)))
       (cmds (isa.rsx::rsx-assemble #x1000 src))
       (end (cdr (assoc 'done (isa.rsx::rsx-assemble-labels #x1000 src)))))
  (setq *r* r)
  (setf (isa.rsx::rsx-io-base r) +io+ (isa.rsx::rsx-io-size r) #x1000000
        (isa.rsx::rsx-control r) +control+ (isa.rsx::rsx-label-base r) +labels+
        (aref (isa.rsx::rsx-display-width r) 0) +w+ (aref (isa.rsx::rsx-display-height r) 0) +h+
        (aref (isa.rsx::rsx-display-pitch r) 0) (* 4 +w+) (isa.rsx::rsx-display-count r) 1)
  (dotimes (i 9)
    (let ((x (- (* 0.7 (mod i 3)) 0.7)) (y (- (* 0.7 (floor i 3)) 0.7)))
      (loop for f in (list x y (- (* 0.2 i) 0.8) 1.0) for k from 0 do (mem-write 32 (+ +io+ #x100000 (* 16 i) (* 4 k)) (f32-bits f)))
      (mem-write 32 (+ +io+ #x101000 (* 4 i)) (logior #xFF000000 (* i #x1B0D07)))
      (mem-write 32 (+ +io+ #x102000 (* 8 i)) (f32-bits (* 0.1 i)))
      (mem-write 32 (+ +io+ #x102004 (* 8 i)) (f32-bits (- 1.0 (* 0.1 i))))))
  ;; 8 triangles over the 9 vertices
  (loop for i in (loop for y below 2 append (loop for x below 2 for v = (+ (* 3 y) x) append (list v (+ v 1) (+ v 3) (+ v 1) (+ v 4) (+ v 3))))
        for k from 0 do (mem-write 16 (+ +io+ #x103000 (* 2 k)) i))
  (loop for i in '(0 1 3 4 #xFFFF 4 5 7 8) for k from 0 do (mem-write 16 (+ +io+ #x103100 (* 2 k)) i))
  (loop for w in (fp-two) for i from 0 do (mem-write 32 (+ #xC0020000 (* 4 i)) w))
  (loop for w in (fp-w) for i from 0 do (mem-write 32 (+ #xC0020100 (* 4 i)) w))
  (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
  ;; as at reset: z clipped to [-w, w]
  (isa.rsx::rsx-reset-clip r)
  (mem-write 32 (+ +control+ 4) #x1000)
  (mem-write 32 +control+ end)
  (isa.rsx::rsx-run r 2000))

(want "draws whose vertices the chip made, programs compiled" (list *a8r-vp-draws* *a8r-vp-compiled*) '(10 2))
(want "vertices given to it, each once a draw: 6, 9 of 24 corners, 7 of 12, 8, 7, 5 and four times 3" *a8r-vp-vertices* 54)
(want "corners checked: 6, 24, 12, 12, 15, 9 and four times 3" *corners* 90)
(want "the CPU's: no triangles, polygon mode, no graph, not compiled, varyings, room, viewport"
      (loop for k below 7 collect (aref *a8r-vp-why* k)) '(1 0 0 1 0 0 1))
(format t "~D wrong~%" *bad*)
(when (> *bad* 0) (error "present_a8_vp: ~D wrong" *bad*))
