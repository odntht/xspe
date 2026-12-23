;;;; screencode.lisp - what screen.c sends the RSX, printed as C: a machine's whole screen out of the machine's own rules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine is the MC6847 (src/isa/mc6847): a pixel is a program of four instructions, the pins of the chip saying which.
;;;; DEFINE-PIXEL-NODES makes a graph of their bodies, and that graph becomes a fragment program:
;;;;
;;;;   - each whole number is held in a float that is it exactly (src/core/grvwhole.lisp), as the RSX has no others;
;;;;   - the pixel's place is the floor of texture coordinate 0, so a picture of any size has the machine's own pixels;
;;;;   - where the picture begins in memory is a constant of the program's, which the processor writes into it;
;;;;   - the machine's memory is a texture of 256 x 256 bytes (unit 0), its colours one of 16 texels (unit 1). A word that a
;;;;     rule reads is a sample at the middle of its texel.
;;;;
;;;; A whole number is exact as long as grv knows its range, so the graph is taken apart before grv makes it cheaper, and the
;;;; floats are made cheaper afterwards. Nothing here is of the MC6847 but its registers' names and its program.
;;;; (rsxcode.lisp, before this file, has what the draws share)
(in-package :isel)

(setq *draw-items* t *draw-depth* #x1C00000)
(defparameter *screen-memory* #x1700000 "the machine's memory, a byte a texel")
(defparameter *screen-colours* #x1710000 "its colours")
(defparameter *screen-other* #x1720000 "a picture that the processor made")
(defparameter *screen-large* #x1800000 "a surface of the display's size that is not shown")
(defparameter *screen-pins* '(#x00 #x80 #x90 #xC0 #xE0 #xE8 #xF0 #xF8) "the settings asked for; the last one is the large picture")

;;; ---- the rules as a graph in floats

(defvar *screen-reads* nil "((node memory place) ...): the words that the rules read, in their order")
(defun screen-read (memory place)
  "a node for the word of MEMORY (0 the bytes, 1 the colours) at PLACE, as wide as it is, until it is a sample"
  (let ((n (grv "and" (grv "input" :imm (+ 64 (length *screen-reads*))) (grv "const" :imm (if (= memory 0) 255 #xFFFFFF)))))
    (setq *screen-reads* (append *screen-reads* (list (list n memory place))))
    n))
(defmacro screen-word (memory place) (if (core::same-name-p memory 'memory) `(screen-read 0 ,place) `(screen-read 1 ,place)))
(define-pixel-nodes vdg-nodes isa.mc6847:vdg :read screen-word)

(defun screen-c (x) (grv "const" :imm (f32-bits x)))
(defun screen-sample (unit s te)
  (loop for x in (list s te (screen-c 0.0) (screen-c 1.0)) for i from 0 do (grv-stage i x))
  (grv-sample unit (gfx-code shade-dim dim-2d) (gfx-code shade-lod implicit) 0 4))
(defun screen-texel (x size) "the middle of texel X of SIZE" (grv "fmul" (grv "fadd" x (screen-c 0.5)) (screen-c (/ 1.0 size))))
(defun screen-given (width hi float) "a register WIDTH bits wide whose number, to HI, the node FLOAT holds"
  (let ((n (grv "and" (grv "input" :imm (+ 80 *screen-givens*)) (grv "const" :imm (1- (ash 1 width))))))
    (incf *screen-givens*)
    (list n float hi)))
(defvar *screen-givens* 0)

(defun screen-graph (pins)
  "the graph of a pixel with PINS, its colour the output"
  (let ((vdg (isa.mc6847:make-vdg)) (nodes (make-array (pixel-registers vdg-nodes) :element-type 'u32 :initial-element 0))
        (x nil) (y nil) (base nil) (sample 0))
    (grv-reset)
    (pixel-begin)
    (setq *screen-reads* nil *screen-givens* 0)
    (isa.mc6847:vdg-assemble vdg pins)
    (setq x (screen-given 8 255 (grv "ffloor" (grv "input" :imm 16))) y (screen-given 8 191 (grv "ffloor" (grv "input" :imm 17)))
          base (screen-given 16 65535 (grv "cbank" (grv "const" :imm 0) :imm 1)))
    (dotimes (k (length nodes)) (setf (aref nodes k) +pixel-unset+))
    (setf (aref nodes (pixel-register vdg-nodes x)) (first x) (aref nodes (pixel-register vdg-nodes y)) (first y)
          (aref nodes (pixel-register vdg-nodes base)) (first base))
    (dotimes (k isa.mc6847:+vdg-steps+) (vdg-nodes (aref (isa.mc6847:vdg-program vdg) k) nodes))
    (let ((rgb (aref nodes (pixel-register vdg-nodes rgb))))
      (when (/= *pixel-why* 0) (error "screencode: ~X: no graph, reason ~D" pins *pixel-why*))
      (dotimes (i *grv-n*) (setf (aref *grv-flags* i) (logior (aref *grv-flags* i) +grv-live+)))
      (grv-p-bounds)
      (grv-whole-begin 16777216)
      (dolist (g (list x y base)) (grv-whole-given (first g) (second g) 0 (third g)))
      (dolist (r *screen-reads*)
        (destructuring-bind (node memory place) r
          (let ((p (grv-whole-number place)))
            (if (= memory 0)
                (let* ((row (grv "ffloor" (grv "fmul" p (screen-c (/ 1.0 256.0))))) (column (grv "fsub" p (grv "fmul" row (screen-c 256.0)))))
                  (setq sample (screen-sample 0 (screen-texel column 256.0) (screen-texel row 256.0)))
                  ;; a byte is a texel's number over 255
                  (grv-whole-given node (grv "ffloor" (grv "fadd" (grv "fmul" (grv-out sample 0 +grv-u32+) (screen-c 255.0)) (screen-c 0.5))) 0 255))
                (setq sample (screen-sample 1 (screen-texel p 16.0) (screen-c 0.5)))))))
      (when (/= *grv-whole-why* 0) (error "screencode: ~X: a number that no float holds, reason ~D, kind ~D" pins *grv-whole-why* *grv-whole-why-kind*))
      ;; the colour is the last word read, as it is
      (unless (eql rgb (first (car (last *screen-reads*)))) (error "screencode: ~X: the colour is no word of the machine's" pins)))
    (let ((s (grv "state0" :imm 0)))
      (dotimes (c 4) (setq s (grv "output" s (if (= c 3) (screen-c 1.0) (grv-out sample c +grv-u32+)) :imm c)))
      (grv-root s))
    (grv-p-optimize)))

;;; ---- the draws

(defun screen-unit (unit at format width height pitch)
  "the methods of texture UNIT: WIDTH x HEIGHT texels in rows of PITCH bytes at AT, the nearest one, held at the edges"
  (macrolet ((m (name &rest parts) `(cons (list ',(find-symbol (symbol-name name) :isa.rsx) unit) (list (isa.rsx:rsx-word ,name ,@parts)))))
    (let ((edge (isa.rsx:gfx->rsx address-mode (gfx-code address-mode clamp-to-edge))))
      (list (draw-m (list "NV4097_SET_TEXTURE_OFFSET" unit) at)
            (m NV4097_SET_TEXTURE_FORMAT :location 1 :borderless 1 :dimension 2 :format format :levels 1)
            (m NV4097_SET_TEXTURE_CONTROL1 :sources #xE4 :choices #xAA)
            (m NV4097_SET_TEXTURE_IMAGE_RECT :width width :height height)
            (m NV4097_SET_TEXTURE_CONTROL3 :depth 1 :pitch pitch)
            (m NV4097_SET_TEXTURE_CONTROL0 :enable 1)
            (m NV4097_SET_TEXTURE_FILTER :convolution 1 :min 1 :mag 1)
            (m NV4097_SET_TEXTURE_ADDRESS :wrap-s edge :wrap-t edge :wrap-r edge)))))
;; B8 and A8R8G8B8, both in rows
(defparameter *screen-units*
  (append (screen-unit 0 *screen-memory* #xA1 256 256 256) (screen-unit 1 *screen-colours* #xA5 16 1 64) (list (draw-m "NV4097_INVALIDATE_L2" 1))))
(defparameter *screen-other-units* (append (screen-unit 0 *screen-other* #xA5 256 192 1024) (list (draw-m "NV4097_INVALIDATE_L2" 1))))

(defun screen-corners (name x y w h)
  "a triangle over the picture at X Y, W x H pixels of the surface for the machine's 256 x 192"
  (draw-triangle name (list (list x y) (list (+ x (* 2 w)) y) (list x (+ y (* 2 h))))
                 '((0.0 0.0 0.0 1.0) (512.0 0.0 0.0 1.0) (0.0 384.0 0.0 1.0))))

(defvar *screen-vertex* nil)
(defun screen-state (name program window units)
  (let ((*draw-window* window))
    (draw-state name *screen-vertex* 9 #x4020 (+ *draw-fragment* (* #x4000 (first program))) (second program) units)))

(setq *screen-vertex* (draw-vertex #x81 (list 0 (lambda (c) (grv "input" :imm c))) (list 7 (lambda (c) (grv "input" :imm (+ 12 c))))))
(let ((programs nil) (table nil) (last nil) (n (length *screen-pins*)))
  (loop for pins in *screen-pins* for k from 0
        do (screen-graph pins)
           (let ((slots (grvrsx-fp-compile 1)))
             (when (= slots 0) (error "screencode: ~X: no program, reason ~D, kind ~D" pins *grx-why* *grx-why-kind*))
             (draw-c (format nil "screen_program_~D" k) (draw-words slots #'grvrsx-fp-memory-word))
             (push (list k (draw-control)) programs)
             (push (list k pins slots *grx-registers* (loop for i below *grx-npatches* collect (aref *grx-patch-at* i))) table)))
  ;; a picture that the processor made: its texels as they are
  (draw-graph (list 0 (let ((sample nil))
                        (lambda (c) (unless sample (setq sample (screen-sample 0 (grv "fmul" (grv "input" :imm 16) (screen-c (/ 1.0 256.0)))
                                                                               (grv "fmul" (grv "input" :imm 17) (screen-c (/ 1.0 192.0))))))
                          (grv-out sample c +grv-u32+)))))
  (draw-c "screen_program_other" (draw-words (grvrsx-fp-compile 1) #'grvrsx-fp-memory-word))
  (setq last (list n (draw-control)))
  (setq programs (reverse programs))
  ;; each alone, a pixel of the surface for one of the machine's
  (setq *draw-size* 256 *draw-height* 192)
  (dolist (p programs) (screen-state (format nil "screen_state_~D" (first p)) p nil *screen-units*))
  (screen-corners "screen_corners" 0 0 256 192)
  (draw-copy)
  ;; all of the display's pixels by one program, in a surface that is not shown: the text's and the last one's
  (setq *draw-size* 1280 *draw-height* 720)
  (let ((*draw-surface* *screen-large*))
    (screen-state "screen_full_text" (first programs) nil *screen-units*)
    (screen-state "screen_full_dots" (car (last programs)) nil *screen-units*))
  (screen-corners "screen_full_corners" 0 0 1280 720)
  ;; the display: the last one large, the processor's beside it, the others below. Where the display's buffer is, the
  ;; program writes into the states
  (loop for p in (append programs (list last)) for k from 0
        for window = (cond ((= k n) '(672 48 512 384)) ((= k (1- n)) '(96 48 512 384)) (t (list (+ 16 (* k 180)) 504 168 126)))
        do (screen-state (format nil "screen_shown_state_~D" k) p window (if (= k n) *screen-other-units* *screen-units*))
           (apply #'screen-corners (format nil "screen_shown_corners_~D" k) window))
  (format t "enum { SCREEN_PROGRAMS = ~D, SCREEN_MEMORY = 0x~X, SCREEN_COLOURS = 0x~X, SCREEN_OTHER = 0x~X, SCREEN_LARGE = 0x~X };~%"
          n *screen-memory* *screen-colours* *screen-other* *screen-large*)
  (format t "static const uint32_t screen_colours[16] = {~{ 0x~6,'0Xu,~} };~%" isa.mc6847:*vdg-colours*)
  (dolist (e table) (format t "static const uint32_t screen_base_~D[] = {~{ ~D,~} }; /* its words that are the start of the picture */~%" (first e) (fifth e)))
  (format t "#define SCREEN_TABLE \\~%~{~A \\~%~}~%"
          (loop for (k pins slots registers) in (reverse table)
                collect (format nil "{ 0x~2,'0X, ~D, ~D, screen_program_~D, sizeof screen_program_~D / 4, screen_state_~D, sizeof screen_state_~D / 4, screen_base_~D, sizeof screen_base_~D / 4 },"
                                pins slots registers k k k k k k)))
  (format t "#define SCREEN_SHOWN \\~%~{~A \\~%~}~%"
          (loop for k to n collect (format nil "{ screen_shown_state_~D, sizeof screen_shown_state_~D / 4, screen_shown_state_~D_items, sizeof screen_shown_state_~D_items / sizeof(struct rsx_item), screen_shown_corners_~D, sizeof screen_shown_corners_~D / 4 }," k k k k k k))))
(draw-out "screen_clear" (list (draw-m "NV4097_SET_COLOR_CLEAR_VALUE" #xFF101028) (draw-m "NV4097_CLEAR_SURFACE" #xF0) (draw-m "NV4097_WAIT_FOR_IDLE" 0)))
