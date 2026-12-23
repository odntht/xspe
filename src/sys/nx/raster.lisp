;;;; raster.lisp - Switch (NVGPU / SM53) 3D events on the shared software / compute-3D rasterizer (XSPE_PRESENT_SWRASTER).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Capability-driven pair of Maxwell 3D (*MX-GFX*, src/dev/gpu/nvgpu) with the shared
;;;; rasterizer (src/present/swraster.lisp, swshade.lisp), mirroring src/sys/ps3/raster.lisp:
;;;;   - 40-bit Maxwell GMMU reads for indices and vertex attributes (declarative TEXFMT-LOAD-FORM
;;;;     over all registered Maxwell vertex formats).
;;;;   - Per-worker SM53 reference interpreter (ISA.NVSASS::SM53-LANE-STEP) for VertexA/VertexB
;;;;     and Fragment stages, reading bound constant buffers into *SM53-CB* and writing clip
;;;;     position (#x70), varyings (#x80..), and fragment colour targets (R0..R15).
;;;;   - Forwards +MX-EVENT-LAUNCH+, +MX-EVENT-CLEAR+ and +MX-EVENT-DRAW+ (swshow.lisp: MX-SHOW-BUFFER) so any
;;;;     XSPE_PRESENT_SWRASTER host (sw, amdgpu/am3d, adreno/a8raster, i915, nvrm, future d3dkmt_nv)
;;;;     drives Switch 3D through the shared abstract core:gfx state without per-host glue.

(in-package :dev.gpu.nvgpu)

(declaim (type u32 *nxsw-ch*)
         (type u64 *nxsw-vs-prefix* *nxsw-vs-code* *nxsw-fs-code* *nxsw-region*))
(defparameter *nxsw-ch* 0)
(defparameter *nxsw-vs-prefix* 0)
(defparameter *nxsw-vs-code* 0)
(defparameter *nxsw-fs-code* 0)
(defparameter *nxsw-region* 0)

;; the pixel program's header says of each varying's word how it is interpolated: 0 not read, 1 constant, 2 by the
;; perspective, 3 over the screen. The hardware gives a word of 2 divided by W, and the program multiplies it (IPA's mode 1)
(declaim (type (simple-array u8 (64)) *nxsw-fs-imap*))
(defvar *nxsw-fs-imap* (make-array 64 :element-type 'u8 :initial-element 0))
(defmacro nxsw-imap-byte () "the header's byte of generic varying 0" (/ (mx-sph-lo :ps 'generic-imap-x) 8))

(defconstant +nxsw-sph-bytes+ (* +sph-words+ 4) "80-byte Maxwell SPH header before SM53 code")
(defconstant +nxsw-step-limit+ 65536 "per-invocation SM53 interpreter step guard")

(declaim (type (simple-array isa.nvsass::sm53 (32)) *nxsw-lanes*))
(defvar *nxsw-lanes*
  (let ((v (make-array 32)))
    (dotimes (i 32 v) (setf (aref v i) (isa.nvsass::make-sm53)))))

;;; ---- 40-bit GMMU read hooks for swraster ------------------------------------------------------------

(defun nxsw-read16 (ea)
  (declare (type u64 ea))
  (logior (mx-read8 ea) (ash (mx-read8 (+ ea 1)) 8)))

(defun nxsw-read64 (ea)
  (declare (type u64 ea))
  (logior (mx-read32 ea) (ash (mx-read32 (+ ea 4)) 32)))

(defun present::present-sw-read8 (ea)
  (declare (type u64 ea))
  (mx-read8 ea))

(defun present::present-sw-read16 (ea)
  (declare (type u64 ea))
  (nxsw-read16 ea))

(defun present::present-sw-read32 (ea)
  (declare (type u64 ea))
  (mx-read32 ea))

;;; ---- Declarative vertex attribute decode over 40-bit GMMU ------------------------------------------

(defmacro define-nxsw-attr-load ()
  "Generate NXSW-ATTR-LOAD decoding every registered plain texture/vertex format over 40-bit GMMU."
  (let ((entries
          (loop for f in core::*texfmts*
                for form = (core::texfmt-load-form
                             f
                             (lambda (bits off)
                               (let ((addr (if (= off 0) 'ea `(+ ea ,off))))
                                 (case bits
                                   (8 `(mx-read8 ,addr))
                                   (16 `(nxsw-read16 ,addr))
                                   (32 `(mx-read32 ,addr))
                                   (64 `(nxsw-read64 ,addr)))))
                             (lambda (k val)
                               `(setf (aref ain (+ base ,k)) (ldb (byte 32 0) ,val))))
                when form collect (list (core::tf-code f) form))))
    `(defun nxsw-attr-load (code ea ain base)
       (declare (type u32 code base) (type u64 ea)
                (type (simple-array (unsigned-byte 32) (256)) ain))
       (case code
         ,@entries
         (otherwise
           (setf (aref ain base) 0 (aref ain (+ base 1)) 0
                 (aref ain (+ base 2)) 0 (aref ain (+ base 3)) #x3F800000)))
       nil)))

(define-nxsw-attr-load)

;;; ---- Constant buffer loading & SM53 single-lane execution ------------------------------------------

(defun nxsw-load-stage-cbs (gfx group)
  "Load bound Maxwell constant buffers for bind GROUP (0=VS, 4=FS) into ISA.NVSASS::*SM53-CB*."
  (declare (type gfx gfx) (type u32 group))
  (dotimes (slot 18)
    (let* ((idx (+ (* group 18) slot))
           (addr (gs constant-buffer idx address))
           (bytes (gs constant-buffer idx size))
           (words (min 16384 (ash bytes -2)))
           (base (* slot 16384)))
      (declare (type u32 idx bytes words base) (type u64 addr))
      (when (and (/= addr 0) (> words 0))
        (dotimes (w words)
          (setf (aref isa.nvsass::*sm53-cb* (+ base w))
                (mx-read32 (+ addr (* w 4))))))))
  nil)

(defun nxsw-run-sm53 (lane sph-va region keep-aout)
  "Execute one SM53 shader starting at SPH-VA (+ 80-byte SPH) on LANE."
  (declare (type isa.nvsass::sm53 lane) (type u64 sph-va region) (type u8 keep-aout))
  (let ((code (+ sph-va +nxsw-sph-bytes+))
        (r (isa.nvsass::sm53-r lane)))
    (declare (type u64 code))
    (dotimes (i 256) (setf (aref r i) 0))
    (when (= keep-aout 0)
      (let ((aout (isa.nvsass::sm53-aout lane)))
        (dotimes (i 256) (setf (aref aout i) 0))))
    (setf (isa.nvsass::sm53-pr lane) #x80
          (isa.nvsass::sm53-cc lane) 0
          (isa.nvsass::sm53-crs-depth lane) 0
          (isa.nvsass::sm53-done lane) 0
          (isa.nvsass::sm53-killed lane) 0
          (isa.nvsass::sm53-exc lane) 0
          (isa.nvsass::sm53-code lane) code
          (isa.nvsass::sm53-region lane) region
          (isa.nvsass::sm53-pc lane) (+ code 8))
    (let ((steps 0))
      (declare (type u32 steps))
      (loop while (and (< steps +nxsw-step-limit+)
                       (= (isa.nvsass::sm53-done lane) 0)
                       (= (isa.nvsass::sm53-exc lane) 0))
            do (let* ((pc (isa.nvsass::sm53-pc lane))
                      (insn (logior (mx-read32 pc) (ash (mx-read32 (+ pc 4)) 32))))
                 (declare (type u64 pc insn))
                 (isa.nvsass::sm53-lane-step lane insn)
                 (setq steps (+ steps 1))))))
  nil)

;;; ---- swshade.lisp hooks ----------------------------------------------------------------------------

(defun present:present-sw-program-begin (gfx)
  "Prepare active Maxwell Vertex and Fragment programs for swraster."
  (declare (type gfx gfx))
  (setq *nxsw-vs-prefix* (gs program (gfx-code shade-stage vertex) prefix)
        *nxsw-vs-code* (gs program (gfx-code shade-stage vertex) identity)
        *nxsw-fs-code* (gs program (gfx-code shade-stage fragment) identity)
        *nxsw-region* 0)
  (when (or (= *nxsw-vs-code* 0) (= *nxsw-fs-code* 0))
    (return-from present:present-sw-program-begin 0))
  (setq present:*sw-varying-mask* #x7FFF
        present:*sw-fs-kills* 1
        present:*sw-fs-writes-depth* 0)
  (let ((flat (= (gs raster shade-model) (gfx-code shade-model flat))))
    (dotimes (k 16)
      (setf (aref present:*sw-varying-interp* k)
            (if (and flat (< k 4)) (gfx-code shade-interp flat) (gfx-code shade-interp smooth))))
    (dotimes (k 15)
      (let ((m (ldb (byte 8 0) (ash (mx-read32 (+ *nxsw-fs-code* (logandc2 (+ (nxsw-imap-byte) k) 3))) (- (* 8 (logand k 3)))))))
        (declare (type u32 m))
        (dotimes (c 4)
          (let ((how (logand (ash m (- (* 2 c))) 3)))
            (declare (type u32 how))
            (setf (aref *nxsw-fs-imap* (+ (* 4 k) c)) how)
            (when (= how 1) (setf (aref present:*sw-varying-interp* k) (gfx-code shade-interp flat))))))))
  (nxsw-load-stage-cbs gfx 4)
  (nxsw-load-stage-cbs gfx 0)
  (present::present-sw-programs-ready)
  1)

(defun present:present-sw-vertex (gfx w v)
  "Run Maxwell VertexA (optional) + VertexB for vertex V on worker W."
  (declare (type gfx gfx) (type u32 w v))
  (let* ((lane (aref *nxsw-lanes* w))
         (ain (isa.nvsass::sm53-ain lane))
         (aout (isa.nvsass::sm53-aout lane)))
    (dotimes (i 256) (setf (aref ain i) 0 (aref aout i) 0))
    (setf (aref (isa.nvsass::sm53-sv lane) #x21) v)
    (dotimes (i 16)
      (when (= (gs vertex-attribute i enable) 1)
        (let* ((b (gs vertex-attribute i binding))
               (stride (gs vertex-binding b stride))
               (f (gs vertex-buffer b frequency))
               (e (if (> f 1) (if (= (gs vertex-buffer b modulo) 1) (mod v f) (floor v f)) v))
               (ea (+ (gs vertex-buffer b address) (gs vertex-attribute i offset) (* stride e))))
          (declare (type u8 b) (type u32 stride f e) (type u64 ea))
          (nxsw-attr-load (gs vertex-attribute i format) ea ain (+ 32 (* 4 i))))))
    (when (/= *nxsw-vs-prefix* 0)
      (nxsw-run-sm53 lane *nxsw-vs-prefix* *nxsw-region* 1))
    (nxsw-run-sm53 lane *nxsw-vs-code* *nxsw-region* (if (/= *nxsw-vs-prefix* 0) 1 0))
    ;; Clip position at aout[#x70..#x7C] (words 28..31) -> sw-vs-out slot 0
    (dotimes (c 4)
      (setf (present:sw-vs-out w 0 c) (bits-f32 (aref aout (+ 28 c)))))
    ;; Generic varyings at aout[#x80..] (words 32..91) -> sw-vs-out slots 1..15
    (dotimes (k 15)
      (dotimes (c 4)
        (setf (present:sw-vs-out w (+ k 1) c) (bits-f32 (aref aout (+ 32 (* 4 k) c)))))))
  nil)

(defun present:present-sw-fragment (w)
  "Run Maxwell Fragment program on worker W -> 1, or 0 if killed."
  (declare (type u32 w))
  (let* ((lane (aref *nxsw-lanes* w))
         (ain (isa.nvsass::sm53-ain lane))
         (r (isa.nvsass::sm53-r lane)))
    (dotimes (i 256) (setf (aref ain i) 0))
    ;; gl_FragCoord at ain[#x70..#x7C] (words 28..31)
    (setf (aref ain 28) (f32-bits (present:sw-fs-x w))
          (aref ain 29) (f32-bits (present:sw-fs-y w))
          (aref ain 30) (f32-bits (present:sw-fs-z w))
          (aref ain 31) (f32-bits (present:sw-fs-w w)))
    ;; Generic varyings 0..14 at ain[#x80..] (words 32..91)
    (dotimes (k 15)
      (dotimes (c 4)
        (let ((v (present:sw-fs-in w k c)))
          (declare (type single-float v))
          (setf (aref ain (+ 32 (* 4 k) c))
                (f32-bits (if (= (aref *nxsw-fs-imap* (+ (* 4 k) c)) 2) (* v (present:sw-fs-w w)) v))))))
    ;; Front-facing at ain[#x3FC] (word 255)
    (setf (aref ain 255) (if (= (present:sw-fs-facing w) 1) #xFFFFFFFF 0))
    (nxsw-run-sm53 lane *nxsw-fs-code* *nxsw-region* 0)
    (when (= (isa.nvsass::sm53-killed lane) 1)
      (return-from present:present-sw-fragment 0))
    ;; Colour outputs in R[4*tg + 0..3]
    (dotimes (tg 4)
      (dotimes (c 4)
        (setf (present:sw-fs-out w tg c) (bits-f32 (aref r (+ (* 4 tg) c)))))))
  1)

;;; ---- Maxwell events (the display: swshow.lisp) ----------------------------------------------------------

(defmacro nxsw-comp-launch (p ch)
  (let ((sym (find-symbol "MX-COMP-LAUNCH" :dev.gpu.nvgpu)))
    (if sym `(,sym ,p ,ch) 'nil)))

(defun mx-event (ch kind)
  "Forward Switch 3D and compute engine events to the shared swraster / compute-3D presenter."
  (declare (type (unsigned-byte 32) ch) (type (unsigned-byte 8) kind))
  (let ((p present:*present*))
    (cond ((= kind +mx-event-launch+) (nxsw-comp-launch p ch))
          ((= (present:pr-open p) 1)
           (setq *nxsw-ch* ch)
           (cond ((= kind +mx-event-clear+) (present:present-sw-clear *mx-gfx*))
                 ((= kind +mx-event-draw+) (present:present-sw-draw *mx-gfx*))
                 ((= kind +mx-event-draw-texture+) (present:present-sw-draw *mx-gfx*))))))
  nil)

(defun present:present-pair-summary ()
  "Print Switch swraster presenter summary on close."
  (host-write-string "present: NVGPU on swraster: flips ") (host-write-udec *nxsw-flips*)
  (host-write-string ", shown from guest memory ") (host-write-udec *nxsw-shown-guest*)
  (host-newline)
  (present::present-sw-gpu-summary))
