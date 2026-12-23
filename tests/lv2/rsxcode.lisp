;;;; rsxcode.lisp - programs and commands for the RSX printed as C, for the tests that ask a console (drawcode, wholecode, texturecode)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every program is grv's, through src/isel/grvrsx.lisp and the build's plans.
;;;; The commands are for these tests alone. Their order is no order of a presenter's: which methods a draw needs, and which
;;;; before which, is what the tests ask a console. The starting point is what [PSL1GHT]'s library and its sample rsxtest
;;;; send before a draw, which a console is known to take.
(in-package :isel)

(format t "#include <stdint.h>~%struct rsx_item { const char *name; uint16_t at, n; }; /* a method's words in its list */~%")
(defvar *draw-size* 128 "the surface: so many pixels each way")
(defvar *draw-height* nil "or *DRAW-SIZE* of them to the right and so many down")
(defvar *draw-window* nil "true: a pixel is drawn only inside (x y width height)")
(defvar *draw-pixel* 4 "bytes of one")
(defvar *draw-format* 8 "CELL_GCM_SURFACE_: 8 A8R8G8B8, 12 four floats")
(defparameter *draw-surface* #x1000000 "its place in the RSX's memory, behind the display's buffers")
(defparameter *draw-fragment* #x1100000 "the fragment program's")
(defparameter *draw-depth* #x1200000 "a depth surface's that nothing is to touch")

(defun draw-c (name words)
  (format t "static const uint32_t ~A[] = {~%~{0x~8,'0Xu, 0x~8,'0Xu,~^~%~}~%};~%" name (if (evenp (length words)) words (append words '(0)))))

(defun draw-graph (&rest outs)
  "a graph whose output 4 O + K is node (VALUE K), for each (O VALUE) of OUTS and K below 4"
  (grv-reset)
  (let ((s (grv "state0" :imm 0)))
    (loop for (o value) in outs do (dotimes (k 4) (setq s (grv "output" s (funcall value k) :imm (+ (* 4 o) k)))))
    (grv-root s)))
(defun draw-words (n word)
  "the words of a program of N slots, WORD I its word I"
  (when (= n 0) (error "drawcode: no program, reason ~D, kind ~D" *grx-why* *grx-why-kind*))
  (loop for i below (* 4 n) collect (funcall word i)))
(defun draw-vertex (outs &rest graph)
  "the words of the vertex program of GRAPH (DRAW-GRAPH's), whose output registers are OUTS"
  (apply #'draw-graph graph)
  (prog1 (draw-words (grvrsx-vp-compile 0 outs) (lambda (i) (aref *grx-code* i)))
    ;; a number of the graph's would be a constant register's, which these lists do not send
    (when (> *grx-nlits* 0) (error "rsxcode: the vertex program has ~D numbers of its own" *grx-nlits*))))
(defun draw-control (&optional kills)
  "what a draw tells the chip of the fragment program just made: its registers, never less than two; its colour is in R0
   whole; KILLS whether it has a kill"
  (isa.rsx:rsx-word NV4097_SET_SHADER_CONTROL :registers (max 2 *grx-registers*) :bit-10 1 :whole 1 :kills (if kills 1 0)))
(defun draw-fragment (name value)
  "the fragment program whose colour is VALUE, printed as NAME -> DRAW-CONTROL's of it"
  (draw-graph (list 0 value))
  (draw-c name (draw-words (grvrsx-fp-compile 1) #'grvrsx-fp-memory-word))
  (draw-control))
(defun draw-m (name &rest args)
  "a write of ARGS to method NAME, or (NAME element)"
  (cons (if (consp name) (list (intern (first name) :isa.rsx) (second name)) (intern name :isa.rsx)) args))
(defvar *draw-items* nil "true: each list also has a table of its methods, NAME_items")
(defun draw-out (name items)
  (draw-c name (isa.rsx::rsx-assemble 0 items))
  (when *draw-items*
    (format t "static const struct rsx_item ~A_items[] = {~%" name)
    (let ((at 0))
      (dolist (i items)
        (let ((n (isa.rsx::rsx-item-size i)))
          (format t "{ \"~A\", ~D, ~D },~%" (if (consp (first i)) (format nil "~A ~D" (first (first i)) (second (first i))) (first i)) at n)
          (incf at n))))
    (format t "};~%")))

(defun draw-state (name vertex inputs outputs fragment control &optional more)
  "the state of a draw, everything that this file knows a draw to read; VERTEX the program's words, INPUTS and OUTPUTS its
   masks, FRAGMENT where the other one is, MORE methods of this draw's own. The surface: *DRAW-SIZE* pixels each way,
   *DRAW-FORMAT*, *DRAW-PIXEL* bytes each"
  (let* ((n *draw-size*) (down (or *draw-height* n)) (half (/ n 2.0)) (half-down (/ down 2.0)) (local #xFEED0000) (main #xFEED0001)
         (extent (ash n 16)) (extent-down (ash down 16)) (window (or *draw-window* (list 0 0 n down))))
    (draw-out
     name
     (append
      (list
       (draw-m "NV4097_SET_OBJECT" #x31337000)
       ;; every memory that the 3D class can read or write through, before any of it is used: a console stood still on a
       ;; state that did not name A and B, where the fragment program is read from. The notifier's, A, B, colour B, the
       ;; state's (none), colour A, depth, the vertices' two, the labels', the reports', two that are none, colours C and D:
       ;; what [PS3GCMSYS] names at the start
       (draw-m "NV4097_SET_CONTEXT_DMA_NOTIFIES" #x66604200)
       (draw-m "NV4097_SET_CONTEXT_DMA_A" local main local 0 local local local main #x66606660 #x66626660 0 0 local local)
       ;; the surface: a depth format though no depth is used, linear
       (draw-m "NV4097_SET_SURFACE_FORMAT" (logior *draw-format* (ash 2 5) (ash 1 8) (ash (integer-length (1- n)) 16) (ash (integer-length (1- down)) 24)))
       (draw-m "NV4097_SET_SURFACE_PITCH_A" (* *draw-pixel* n)) (draw-m "NV4097_SET_SURFACE_COLOR_AOFFSET" *draw-surface*)
       (draw-m "NV4097_SET_SURFACE_ZETA_OFFSET" *draw-depth*) (draw-m "NV4097_SET_SURFACE_PITCH_Z" (* 4 n))
       (draw-m "NV4097_SET_SURFACE_PITCH_B" 64) (draw-m "NV4097_SET_SURFACE_PITCH_C" 64) (draw-m "NV4097_SET_SURFACE_PITCH_D" 64)
       (draw-m "NV4097_SET_SURFACE_COLOR_TARGET" 1)
       (draw-m "NV4097_SET_WINDOW_OFFSET" 0)
       (draw-m "NV4097_SET_SURFACE_CLIP_HORIZONTAL" extent) (draw-m "NV4097_SET_SURFACE_CLIP_VERTICAL" extent-down)
       (draw-m "NV4097_SET_SHADER_WINDOW" (logior down (ash 1 12)))
       ;; every pixel of it, in the picture's own rows from the top
       (draw-m "NV4097_SET_VIEWPORT_HORIZONTAL" extent) (draw-m "NV4097_SET_VIEWPORT_VERTICAL" extent-down)
       (draw-m "NV4097_SET_SCISSOR_HORIZONTAL" (logior (ash (third window) 16) (first window)))
       (draw-m "NV4097_SET_SCISSOR_VERTICAL" (logior (ash (fourth window) 16) (second window)))
       (draw-m "NV4097_SET_CLIP_MIN" 0.0) (draw-m "NV4097_SET_CLIP_MAX" 1.0)
       (draw-m "NV4097_SET_VIEWPORT_OFFSET" half half-down 0.5 0.0)
       (draw-m "NV4097_SET_VIEWPORT_SCALE" half (- half-down) 0.5 0.0)
       (draw-m "NV4097_SET_COLOR_MASK" #x01010101) (draw-m "NV4097_SET_COLOR_MASK_MRT" 0)
       (draw-m "NV4097_SET_DEPTH_TEST_ENABLE" 0) (draw-m "NV4097_SET_DEPTH_MASK" 0) (draw-m "NV4097_SET_STENCIL_TEST_ENABLE" 0)
       (draw-m "NV4097_SET_BLEND_ENABLE" 0) (draw-m "NV4097_SET_ALPHA_TEST_ENABLE" 0) (draw-m "NV4097_SET_LOGIC_OP_ENABLE" 0)
       (draw-m "NV4097_SET_CULL_FACE_ENABLE" 0) (draw-m "NV4097_SET_FRONT_FACE" #x901) (draw-m "NV4097_SET_DITHER_ENABLE" 0)
       (draw-m "NV4097_SET_USER_CLIP_PLANE_CONTROL" 0) (draw-m "NV4097_SET_SHADE_MODE" #x1D01)
       (draw-m "NV4097_SET_ZMIN_MAX_CONTROL" #x10)
       ;; the programs. 32 registers and a limit of 65535 instructions
       (draw-m "NV4097_SET_TRANSFORM_PROGRAM_LOAD" 0) (draw-m "NV4097_SET_TRANSFORM_PROGRAM_START" 0))
      ;; the method has 32 words, eight instructions; the next ones go behind them
      (loop for from from 0 below (length vertex) by 32
            collect (apply #'draw-m '("NV4097_SET_TRANSFORM_PROGRAM" 0) (subseq vertex from (min (length vertex) (+ from 32)))))
      (list
       (draw-m "NV4097_SET_VERTEX_ATTRIB_INPUT_MASK" inputs) (draw-m "NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK" outputs)
       (draw-m "NV4097_SET_TRANSFORM_TIMEOUT" #x0020FFFF)
       (draw-m "NV4097_SET_SHADER_PROGRAM" (logior fragment 1))
       (draw-m '("NV4097_SET_TEX_COORD_CONTROL" 0) 0)
       (draw-m "NV4097_SET_SHADER_CONTROL" control))
      ;; eight windows that cut nothing away
      (loop for i below 8
            collect (draw-m (list "NV4097_SET_WINDOW_CLIP_HORIZONTAL" i) (ash (1- n) 16))
            collect (draw-m (list "NV4097_SET_WINDOW_CLIP_VERTICAL" i) (ash (1- down) 16)))
      ;; no attribute from memory: 16 of no component
      (loop for i below 16 collect (draw-m (list "NV4097_SET_VERTEX_DATA_ARRAY_FORMAT" i) 2))
      more))))

(defun draw-triangle (name corners colours)
  "CORNERS in pixels, attribute 3 one of COLOURS each before the position, which makes the vertex"
  (let ((half (/ *draw-size* 2.0)) (half-down (/ (or *draw-height* *draw-size*) 2.0)))
    (draw-out
     name
     (append (list (draw-m "NV4097_SET_BEGIN_END" 5))
             (loop for (x y) in corners for c in (or colours '(nil nil nil))
                   append (append (and c (list (apply #'draw-m '("NV4097_SET_VERTEX_DATA4F_M" 12) c)))
                                  (list (draw-m '("NV4097_SET_VERTEX_DATA4F_M" 0) (/ (- x half) half) (/ (- half-down y) half-down) 0.0 1.0))))
             (list (draw-m "NV4097_SET_BEGIN_END" 0) (draw-m "NV4097_WAIT_FOR_IDLE" 0))))))

(defun draw-copy ()
  "the surface into main memory, where the program writes the place into word DRAW_COPY_TO"
  (let ((pitch (* *draw-pixel* *draw-size*)))
    (draw-out "draw_copy"
              (list (draw-m "NV0039_SET_OBJECT" #x31337303)
                    (draw-m "NV0039_SET_CONTEXT_DMA_BUFFER_IN" #xFEED0000 #xFEED0001)
                    (draw-m "NV0039_OFFSET_IN" *draw-surface* 0 pitch pitch pitch (or *draw-height* *draw-size*) #x101 0)))
    (format t "enum { DRAW_COPY_TO = 7 };~%")
    (format t "#define DRAW_REFERENCE 0x~Xu /* NV406E_SET_REFERENCE, one word */~%" (isa.rsx::rmi-base (isa.rsx::rsx-find-method "NV406E_SET_REFERENCE")))
    (format t "enum { DRAW_SIZE = ~D, DRAW_SURFACE = 0x~X, DRAW_FRAGMENT = 0x~X };~%" *draw-size* *draw-surface* *draw-fragment*)))
