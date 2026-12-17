;;;; gpu.lisp - the PS Vita's GPU in the machine: its time, the values it writes when a scene is done, its draws.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The GPU's state is src/isa/gxm's (*SGX*), which the driver writes (the
;;;; HLE's SceGxm). Here is what the machine adds:
;;;;
;;;;   time     a scene is the GPU's from its end on, and done at
;;;;            *GPU-DONE-AT* (in the guest's instructions): its end, or the
;;;;            previous scene's done, plus +GPU-SCENE-INSNS+ and
;;;;            +GPU-DRAW-INSNS+ a draw (a model of the GPU's time, not a
;;;;            measurement)
;;;;   fences   the values the GPU writes to memory when the work before them
;;;;            is done (a scene's notifications): queued with the done time,
;;;;            written by GPU-TICK, in order, once the guest's time is there
;;;;   events   GXM-EVENT (src/isa/gxm/state.lisp) defined again: each draw's
;;;;            abstract state derived, then drawn by the presenter
;;;;            (src/present/gxm.lisp) when it is open
;;;;
;;;; Nothing here depends on the HLE. The display (display.lisp) shows a
;;;; frame buffer the GPU drew from the presenter's image of it.

(in-package :sys.vita)

(defconstant +gpu-scene-insns+ (* 50 +insns-per-usec+))   ; 50 us a scene
(defconstant +gpu-draw-insns+ (* 2 +insns-per-usec+))     ; 2 us a draw
(defconstant +gpu-fences+ 64)

(declaim (type u64 *gpu-done-at* *gpu-scene-draws* *gpu-fences-written*)
         (type u32 *gpu-fence-count*)
         (type (simple-array u32 (64)) *gpu-fence-address* *gpu-fence-value*)
         (type (simple-array u64 (64)) *gpu-fence-due*))
(defparameter *gpu-done-at* 0)
(defparameter *gpu-scene-draws* 0)
(defparameter *gpu-fences-written* 0)
(defparameter *gpu-fence-count* 0)
(defparameter *gpu-fence-address* (make-array 64 :element-type 'u32 :initial-element 0))
(defparameter *gpu-fence-value* (make-array 64 :element-type 'u32 :initial-element 0))
(defparameter *gpu-fence-due* (make-array 64 :element-type 'u64 :initial-element 0))

(defun gpu-write-fences (n)
  "write the N oldest fences"
  (declare (type u32 n))
  (dotimes (i n)
    (mem-write 32 (aref *gpu-fence-address* i) (aref *gpu-fence-value* i) :le))
  (dotimes (i (- *gpu-fence-count* n))
    (setf (aref *gpu-fence-address* i) (aref *gpu-fence-address* (+ i n))
          (aref *gpu-fence-value* i) (aref *gpu-fence-value* (+ i n))
          (aref *gpu-fence-due* i) (aref *gpu-fence-due* (+ i n))))
  (setq *gpu-fence-count* (- *gpu-fence-count* n) *gpu-fences-written* (+ *gpu-fences-written* n))
  nil)

(defun gpu-tick ()
  "the fences whose time has come, written"
  (let ((n 0))
    (declare (type u32 n))
    (loop while (and (< n *gpu-fence-count*) (<= (aref *gpu-fence-due* n) *cpu-insns*)) do (setq n (+ n 1)))
    (unless (= n 0) (gpu-write-fences n)))
  nil)

(defun gpu-fence (address value)
  "VALUE written at ADDRESS once the GPU's work so far is done (the oldest written now when the queue is full)"
  (declare (type u32 address value))
  (when (= *gpu-fence-count* +gpu-fences+) (gpu-write-fences 1))
  (setf (aref *gpu-fence-address* *gpu-fence-count*) address (aref *gpu-fence-value* *gpu-fence-count*) value
        (aref *gpu-fence-due* *gpu-fence-count*) (max *gpu-done-at* *cpu-insns*))
  (setq *gpu-fence-count* (+ *gpu-fence-count* 1))
  nil)

(defun gpu-fence-due (address)
  "the time the last pending fence at ADDRESS is written, 0 when none is pending"
  (declare (type u32 address))
  (let ((due 0))
    (declare (type u64 due))
    (dotimes (i *gpu-fence-count*)
      (when (= (aref *gpu-fence-address* i) address) (setq due (aref *gpu-fence-due* i))))
    due))

(defun gpu-scene-end ()
  "the scene being recorded is the GPU's: its done time"
  (setq *gpu-done-at* (+ (max *gpu-done-at* *cpu-insns*) +gpu-scene-insns+ (* *gpu-scene-draws* +gpu-draw-insns+))
        *gpu-scene-draws* 0)
  *gpu-done-at*)

;;; ---- the shader translation hooks (called from src/present/gxm.lisp) -----------------------------------

(declaim (type isel:usse-shade-key *gpu-shade-key*))
(defparameter *gpu-shade-key* (isel:make-usse-shade-key))

(defun gxmvk::vita-shade-key-hash (tex-formats local-read depth-form)
  "the USSE translation's key hash for TEX-FORMATS, LOCAL-READ and DEPTH-FORM"
  (declare (type (simple-array u32 (16)) tex-formats) (type u8 local-read depth-form))
  (let ((k *gpu-shade-key*))
    (dotimes (i 16)
      (setf (aref (isel:usk-attr-kind k) i) 0
            (aref (isel:usk-tex-format k) i) (aref tex-formats i)))
    (setf (isel:usk-harness k) 0
          (isel:usk-local-read k) local-read
          (isel:usk-depth-form k) depth-form)
    (isel:ussespv-key-hash k)))

(defun gxmvk::vita-translate-gxp (p gxp stage)
  "translate GXP at STAGE under *GPU-SHADE-KEY*, emit its Vulkan module on P, and update GXMVK's iface state"
  (declare (type present:present p) (type u32 gxp) (type u8 stage))
  (let* ((mod (isel:ussespv-program gxp (if (= stage 0) (gfx-code shade-stage vertex) (gfx-code shade-stage fragment))
                                    *gpu-shade-key*))
         (n (isel:usm-count mod))
         (h (gxmvk::vita-emit-spv p (isel:usm-words mod) n))
         (f (isel:usm-iface mod)))
    (declare (type u32 n) (type u64 h))
    (when (and (= h 0) (>= lib:*fmt-verbose* 1))
      (host-write-string "gxmvk: the program (stage ")
      (host-write-udec stage)
      (host-write-string ") at ")
      (host-write-hex gxp 8)
      (host-write-string " is not translated (")
      (host-write-udec (isel:usm-why mod))
      (host-write-string ": ")
      (isel:ussespv-say-why mod)
      (host-write-string "); its draws are skipped")
      (host-newline))
    (setq gxmvk::*vita-prog-in* (sif-in-used f)
          gxmvk::*vita-prog-samplers* (sif-sampler-used f)
          gxmvk::*vita-prog-reads-color* (sif-reads-color f))
    h))

;;; ---- the events ----------------------------------------------------------------------------------------

(defun isa.gxm:gxm-event (g kind)
  (declare (type sgx g) (type u8 kind))
  (cond ((= kind +gxm-event-draw+)
         (setq *gpu-scene-draws* (+ *gpu-scene-draws* 1))
         (gxm-derive g)
         (gxm-trace-draw g)
         (gxmvk:present-vita-draw g))
        ((= kind +gxm-event-scene-begin+)
         (say 2 "gxm: scene " (udec (sgx-scenes g)) " " (udec (sgx-target-width g)) "x" (udec (sgx-target-height g))
              " colour " (hex (sgx-color-data g) 8) " format " (hex (sgx-color-format g) 8) " stride "
              (udec (sgx-color-stride g)) " type " (hex (sgx-color-type g) 8) " depth " (hex (sgx-depth-data g) 8)
              " format " (hex (sgx-depth-format g) 8))
         (gxm-derive g)
         (gxmvk:present-vita-scene-begin g))
        ((= kind +gxm-event-scene-end+)
         (gxmvk:present-vita-scene-end g)))
  nil)
