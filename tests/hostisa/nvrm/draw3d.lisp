;;;; draw3d.lisp - a triangle by the 3D class of a Pascal card, for the tests that change one part of its state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case is one triangle over a target of 16 by 16 pixels of its own, a pitch of 128 bytes, in one video memory
;;;; buffer: the targets from 0, the two programs at #x5000, the vertices at #x6000. The pixel program gives (0.8 0.8
;;;; 0.8 0.25), the target holds (#x40 #x40 #x40 #xC0) before. The programs are SM53's words (SM53-PROGRAM with its
;;;; scheduling), each after its header of 80 bytes ([MESANVC0] nvc0_program.c):
;;;;   vertex  (ald :rd 0 :offset #x80 :size 3 :wr-bar 0) (ast :rd 0 :offset #x70 :size 3 :wait 1 :rd-bar 1) (exit :wait 2)
;;;;   pixel   (mov32i :rd 0..2 0.8) (mov32i :rd 3 0.25) (exit)

(in-package :hostisa.nvrm)

(defvar *b3-nv* (make-nvrm-linux))
(defvar *b3-ex* (make-nvrm-linux-exec))
(defvar *b3-mem* (make-nvrm-linux-mem))
(declaim (type nvrm-linux *b3-nv*) (type nvrm-linux-exec *b3-ex*) (type nvrm-linux-mem *b3-mem*)
         (type u32 *b3-at* *b3-seq* *b3-bad*))
(defparameter *b3-at* 0)
(defparameter *b3-seq* #x100)
(defparameter *b3-bad* 0)
(declaim (type u32 *b3-indices*))
(defparameter *b3-indices* 0 "how many indices a draw takes from the state's index buffer; 0: three vertices, as they lie")
(declaim (type u32 *b3-format* *b3-count*))
(defparameter *b3-count* 3 "how many vertices a draw without indices has")
(defparameter *b3-format* (nvrm-3d-color-format :a8r8g8b8) "the target's")
(defconstant +b3-programs+ #x5000)
(defconstant +b3-vertices+ #x6000)
(defconstant +b3-before+ #xC0404040)

(defun b3-send (method value)
  "one method, by its byte offset, and its word"
  (declare (type u32 method value))
  (let ((m (nvrmx-buf-map *b3-ex*)) (at (+ (nvrmx-cmd-base *b3-ex*) *b3-at*)))
    (declare (type u32 m at))
    (host-nvrm-map-write32 m (wrap 64 at) (nvrm-pb-header (nvrm-const "NV_PB_MODE_INCREMENT") method (nvrm-const "NVRM_3D_SUBCH") 1))
    (host-nvrm-map-write32 m (wrap 64 (+ at 4)) value)
    (setq *b3-at* (+ *b3-at* 8)))
  nil)

(defmacro b3 (&rest sends)
  "SENDS are (METHOD VALUE) or ((METHOD INDEX) VALUE): Pascal's own table, which has methods that Ampere's has not"
  `(progn ,@(loop for (m v) in sends
                  collect `(b3-send ,(* 4 (apply #'dev.gpu.nvgpu:mx-method-index '(:host #xB197) (if (consp m) m (list m))))
                                    ,(if (keywordp v) (nvrm-3d-value (if (consp m) (first m) m) 'v v) v)))))
(defmacro b3-words (at &rest words)
  `(progn ,@(loop for w in words for i from 0
                  collect `(host-nvrm-map-write32 m (wrap 64 (+ ,at ,(* 4 i))) ,w))))
(defmacro b3-program (at header &rest code)
  "HEADER is ((WORD VALUE)...) of the 20 words"
  `(b3-words ,at ,@(loop for i below 20 collect (or (second (assoc i header)) 0)) ,@code))

(defun b3-fill (m)
  (declare (type u32 m))
  (dotimes (i (floor +b3-programs+ 4)) (host-nvrm-map-write32 m (wrap 64 (* i 4)) +b3-before+))
  ;; the code begins at a multiple of 64 bytes, the header 80 before it. Attribute 0 in, the position out
  (b3-program (+ +b3-programs+ #x30) ((0 #x20461) (6 #xF) (13 #xF000))
    #x3DE0070F #x005FBC01 #x0807FF00 #xEFD9FF80 #x0707FF00 #xEFF1FF80 #x0007000F #xE3000000)
  ;; the four parts of target 0. Word 5: a pixel program that does not take the position's W stops the card
  (b3-program (+ +b3-programs+ #x130) ((0 #x21462) (5 #x80000000) (18 #xF))
    #xFDE007EF #x001FBC00 #xCCD7F000 #x0103F4CC #xCCD7F001 #x0103F4CC #xCCD7F002 #x0103F4CC
    #xFDE007EF #x001FBC00 #x0007F003 #x0103E800 #x0007000F #xE3000000 #x00070F00 #x50B00000)
  ;; over the whole target
  (b3-words +b3-vertices+ #xBF800000 #xBF800000 0 #x3F800000 #x40400000 #xBF800000 0 #x3F800000
            #xBF800000 #x40400000 0 #x3F800000)
  (host-nvrm-fence)
  (if (= (host-nvrm-map-read32 m (wrap 64 (+ +b3-vertices+ 44))) #x3F800000) 1 0))

(defun b3-state (va)
  "what every case has"
  (declare (type u64 va))
  (let ((hi (wrap 32 (ash va -32))) (lo (wrap 32 va)))
    (declare (type u32 hi lo))
    (b3 (set-render-enable-c 1) (set-window-clip-enable 0) (set-anti-alias 0) (set-raster-enable 1)
        (set-surface-clip-horizontal (ash 16 16)) (set-surface-clip-vertical (ash 16 16))
        (set-ct-select 1) (set-zt-select 0) (set-single-ct-write-control 0) ((set-ct-write 0) #x1111)
        (set-depth-test 0) (set-stencil-test 0) (set-alpha-test 0) (set-logic-op 0) (set-stream-output 0)
        (set-api-mandated-early-z 0) (set-ps-output-sample-mask-usage 0) (set-da-primitive-restart 0)
        (set-hybrid-anti-alias-control 1) (set-sample-mask-x0-y0 #xFFFF) (set-sample-mask-x1-y0 #xFFFF)
        (set-sample-mask-x0-y1 #xFFFF) (set-sample-mask-x1-y1 #xFFFF)
        (set-front-polygon-mode :fill) (set-back-polygon-mode :fill) (ogl-set-cull 0)
        ;; without it a triangle in lines or points has none
        (set-edge-flag 1)
        ((set-scissor-enable 0) 0) (set-viewport-scale-offset 1) (set-viewport-z-clip 1)
        ((set-viewport-scale-x 0) #x41000000) ((set-viewport-offset-x 0) #x41000000)
        ((set-viewport-scale-y 0) #x41000000) ((set-viewport-offset-y 0) #x41000000)
        ((set-viewport-scale-z 0) #x3F000000) ((set-viewport-offset-z 0) #x3F000000)
        ((set-viewport-clip-horizontal 0) (ash 16 16)) ((set-viewport-clip-vertical 0) (ash 16 16))
        ((set-viewport-clip-min-z 0) 0) ((set-viewport-clip-max-z 0) #x3F800000)
        ;; the stream: 16 bytes a vertex, four floats
        ((set-vertex-stream-a-format 0) (logior 16 (ash 1 12)))
        ((set-vertex-stream-a-location-a 0) hi) ((set-vertex-stream-a-location-b 0) (+ lo +b3-vertices+))
        ((set-vertex-stream-limit-a-a 0) hi) ((set-vertex-stream-limit-a-b 0) (+ lo +b3-vertices+ 47))
        ((set-vertex-attribute-a 0) (logior (ash 1 21) (ash 7 27)))
        ;; the programs: the vertex one in place 1, the pixel one in place 5
        (set-program-region-a hi) (set-program-region-b 0)
        ((set-pipeline-shader 0) 0) ((set-pipeline-shader 1) #x11) ((set-pipeline-shader 2) #x20)
        ((set-pipeline-shader 3) #x30) ((set-pipeline-shader 4) #x40) ((set-pipeline-shader 5) #x51)
        ((set-pipeline-program 1) (+ lo +b3-programs+ #x30)) ((set-pipeline-program 5) (+ lo +b3-programs+ #x130))
        ((set-pipeline-register-count 1) 8) ((set-pipeline-register-count 5) 8)
        ((set-pipeline-binding 1) 0) ((set-pipeline-binding 5) 4)
        (invalidate-shader-caches #x1011)))
  nil)

(defun b3-draw (va)
  "the triangle on the target at VA, and the release after it -> 1 when it came"
  (declare (type u64 va))
  (b3 ((set-color-target-a 0) (wrap 32 (ash va -32))) ((set-color-target-b 0) (wrap 32 va))
      ((set-color-target-width 0) 128) ((set-color-target-height 0) 16)
      ((set-color-target-format 0) *b3-format*)
      ((set-color-target-memory 0) (nvrm-3d-word set-color-target-memory (layout :pitch)
                                                 (third-dimension-control :third-dimension-defines-array-size)))
      ((set-color-target-third-dimension 0) 1) ((set-color-target-array-pitch 0) 0) ((set-color-target-layer 0) 0)
      (set-vertex-array-start 0) (begin 4))
  (b3-finish))
(defun b3-finish ()
  "the vertices, and the release after them -> 1 when it came"
  (if (= *b3-indices* 0) (b3 (draw-vertex-array *b3-count*)) (b3 (set-index-buffer-f 0) (draw-index-buffer *b3-indices*)))
  (b3 (end 0))
  (setq *b3-seq* (+ *b3-seq* 1))
  (let ((at (+ (nvrmx-buf-gpu-va *b3-ex*) (wrap 64 (nvrmx-sem-off *b3-ex*)))))
    (declare (type u64 at))
    (b3 (set-report-semaphore-a (wrap 32 (ash at -32))) (set-report-semaphore-b (wrap 32 at))
        (set-report-semaphore-c *b3-seq*)
        (set-report-semaphore-d (nvrm-3d-word set-report-semaphore-d (operation :release)
                                              (release :after-all-preceeding-writes-complete) (pipeline-location :all)
                                              (structure-size :one-word) (flush-disable :false)))))
  (let ((st (nvrm-linux-exec-submit-pb *b3-ex* (nvrmx-cmd-base *b3-ex*) *b3-at*)))
    (declare (type s32 st))
    (setq *b3-at* 0)
    (if (= st 0) (nvrm-linux-exec-wait-sem *b3-ex* *b3-seq* 3000) 0)))

(defmacro define-b3-main (name cases)
  "the program NAME: the card opened, the state that every case has, then the form CASES"
  `(define-entry main "main" ()
  (let ((n *b3-nv*) (ex *b3-ex*) (b *b3-mem*) (ran 0))
    (declare (type u32 ran))
    (when (= (nvrm-linux-open n) 0)
      (nvrm-linux-close n)
      (host-write-string "SKIP: no usable /dev/nvidia* device") (host-newline)
      (return-from main nil))
    (when (or (= (nvrm-linux-rm-alloc-root n) 0)
              (/= (nvrm-linux-rm-alloc-device n #xD0000001 0) 0)
              (/= (nvrm-linux-rm-alloc-subdevice n #xD0000001 #xD0000002 0) 0)
              (/= (nvrm-linux-rm-get-arch-info n #xD0000002) 0))
      (nvrm-linux-close n)
      (host-write-string ,(format nil "~A: FAIL (RM init)" name)) (host-newline)
      (return-from main nil))
    (when (or (= (nvrml-compute-class n) 0) (>= (nvrml-sm n) 70))
      (host-write-string "SKIP: the programs are Pascal's, and this is ") (nvrm-say-sm (nvrml-sm n)) (host-newline)
      (nvrm-linux-close n)
      (return-from main nil))
    (when (and (= (nvrm-linux-exec-open ex n #x10000) 1) (/= (nvrmx-h3d ex) 0)
               (= (nvrm-linux-mem-alloc b ex n 32768 1 1) 1) (= (b3-fill (nvrmm-map b)) 1))
      (setq ran 1)
      (b3-state (nvrmm-gpu-va b))
      ,cases)
    (when (/= (nvrm-linux-exec-stop ex n) 0) (setq ran 0))
    (when (/= (nvrm-linux-mem-free b n) 0) (setq ran 0))
    (when (/= (nvrm-linux-exec-close ex n) 0) (setq ran 0))
    (nvrm-linux-close n)
    (host-write-string (if (and (= ran 1) (= *b3-bad* 0)) ,(format nil "~A: PASS" name) ,(format nil "~A: FAIL" name)))
    (host-newline))
  nil))
