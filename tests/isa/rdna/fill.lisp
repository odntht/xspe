;;;; fill.lisp - the amdgpu presenter's fill (src/present/amframe.lisp) against the reference kernel: the node, the kernel, the jobs, the copy.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The reference kernel (src/isa/rdna/kmd.lisp) answers the ioctls; it does not run a dispatch, so what
;;;; is checked here is what the presenter gives the device: the render node it keeps (renderD128 a GPU of
;;;; GC 12.0.0, renderD129 the model's, gfx1036: family 149), its buffers, the fill kernel's words read back by
;;;; the decoder (rdna-decode), the frame's indirect buffer (its clears' fill dispatches, the flush, the one
;;;; copy), one submission a frame and the early ones, the regions of whole rows a clear is cut into, and the
;;;; rows written back to guest memory at their pitch at the frame's end. What the kernel writes on the device is
;;;; rdna_fill_hw_gfx*'s (tests.cmake), each value read back.

(in-package :present)

;; the machine's glue defines it (src/sys/ps3/raster.lisp): here, a line
(defun present-pair-summary () (format t "the pair's summary~%"))

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu isa.rdna::*amdgpu-ref-nodes* '((152 #x7590) (149 #x13C0)))
(present-open 64 64 2)
(format t "gpu ~D~%" (present-am-gpu))
;; the fill kernel, as the decoder reads it
(let ((i 0))
  (loop while (< i (am-kernel-len))
        do (let* ((lo (aref *am-kernel* i)) (hi (if (< (+ i 1) (am-kernel-len)) (aref *am-kernel* (+ i 1)) 0))
                  (n (rdna-insn-dwords lo hi)))
             (format t "~3D:" i)
             (dotimes (k n) (format t " ~8,'0X" (aref *am-kernel* (+ i k))))
             (format t "  ")
             (rdna-say-op (rdna-decode lo hi))
             (terpri)
             (setq i (+ i n)))))
;; the copy kernel, as the decoder reads it
(let ((i 0))
  (loop while (< i (am-copy-len))
        do (let* ((lo (aref *am-copy* i)) (hi (if (< (+ i 1) (am-copy-len)) (aref *am-copy* (+ i 1)) 0))
                  (n (rdna-insn-dwords lo hi)))
             (format t "copy ~3D:" i)
             (dotimes (k n) (format t " ~8,'0X" (aref *am-copy* (+ i k))))
             (format t "  ")
             (rdna-say-op (rdna-decode lo hi))
             (terpri)
             (setq i (+ i n)))))
(defun say-ib (what)
  (format t "~A (~D dwords):~{ ~8,'0X~}~%" what (ash *am-job-bytes* -2)
          (loop for k below (ash *am-job-bytes* -2) collect (host-amdgpu-map-read32 (aref (amdgpu-bo-map (am-device)) 0) (* 4 k)))))
(defun say-rows (at rows cols pitch)
  (dotimes (y rows)
    (format t "~4,'0X:~{ ~8,'0X~}~%" (+ at (* y pitch))
            (loop for x below cols collect (mem-read 32 (+ at (* y pitch) (* 4 x)) :le)))))
;; the reference does not run the kernels: the readback's pixels (buffer 4) are set here as the device's copy
;; would leave them, before the frame's end writes them to guest memory
(defun ref-readback (at n v) (dotimes (k n) (host-amdgpu-map-write32 (aref (amdgpu-bo-map (am-device)) 4) (* 4 (+ at k)) v)))
(setq isa.rdna::*amdgpu-ref-trace* nil)
;; one frame, two clears: 5 x 3 at guest 1004h (rows 32 bytes apart), 3 x 2 at 1104h; recorded, nothing submitted
(let ((j *am-jobs*))
  (format t "5 x 3: ~D, 3 x 2: ~D, submissions ~D~%" (present-am-fill-guest #x1004 32 5 3 #x44332211)
          (present-am-fill-guest #x1104 32 3 2 #x55555555) (- *am-jobs* j)))
(format t "the regions: ~D at ~D, ~D at ~D; the target's pixels taken ~D~%" (* 5 3) (aref *am-b-at* 0)
        (* 3 2) (aref *am-b-at* 1) *am-batch-px*)
(format t "the clears' arguments: ~X ~8,'0X, ~X ~8,'0X; the copy's: ~X -> ~X~%"
        (host-amdgpu-map-read64 (aref (amdgpu-bo-map (am-device)) 2) 0) (host-amdgpu-map-read32 (aref (amdgpu-bo-map (am-device)) 2) 8)
        (host-amdgpu-map-read64 (aref (amdgpu-bo-map (am-device)) 2) 16) (host-amdgpu-map-read32 (aref (amdgpu-bo-map (am-device)) 2) 24)
        (host-amdgpu-map-read64 (aref (amdgpu-bo-map (am-device)) 2) +am-copy-args+)
        (host-amdgpu-map-read64 (aref (amdgpu-bo-map (am-device)) 2) (+ +am-copy-args+ 8)))
;; buffer 3 is handle 4, buffer 4 handle 5 (the reference counts handles from 1): VRAM is 4, GTT 2
(format t "the target: domains ~D; the readback: domains ~D~%" (isa.rdna::amdgpu-ref-bo-domain 4)
        (isa.rdna::amdgpu-ref-bo-domain 5))
(ref-readback 0 15 #x44332211)
(ref-readback 64 6 #x55555555)
(let ((j *am-jobs*))
  (format t "the frame's end: ~D, submissions ~D~%" (present-am-submit) (- *am-jobs* j)))
(say-ib "the frame's IB")
(say-rows #x1000 4 7 32)
(say-rows #x1100 3 5 32)
(let ((j *am-jobs*))
  (format t "the frame's end again, nothing recorded: ~D, submissions ~D~%" (present-am-submit) (- *am-jobs* j)))
;; 7 x 5 with at most 16 pixels a region: regions of two rows, two rows, one row, in one submission
(setq *am-job-pixels* 16)
(let ((j *am-jobs*))
  (format t "7 x 5, 16 pixels a region: ~D, regions ~D" (present-am-fill-guest #x2000 64 7 5 #xAABBCCDD) *am-batch-n*)
  (format t ", the frame's end ~D, submissions ~D~%" (present-am-submit) (- *am-jobs* j)))
;; two clears a submission at most: three clears are two submissions, one of them early
(setq *am-job-pixels* +am-target-pixels+ *am-batch-max* 2)
(let ((j *am-jobs*) (e *am-early*))
  (dotimes (k 3) (present-am-fill-guest (+ #x3000 (* k #x100)) 16 4 1 k))
  (present-am-submit)
  (format t "three clears, two a submission: submissions ~D, early ~D~%" (- *am-jobs* j) (- *am-early* e)))
(setq *am-batch-max* +am-batch-max+)
;; a row longer than a region: refused, nothing recorded
(setq *am-job-pixels* 16)
(format t "17 x 1, 16 pixels a region: ~D, regions ~D~%" (present-am-fill-guest #x3000 68 17 1 1) *am-batch-n*)
(setq *am-job-pixels* +am-target-pixels+)
(present-am-status)
(present-close)
;; no node of the model's family: the GPU is off, a fill is refused
(setq isa.rdna::*amdgpu-ref-nodes* '((152 #x7590)))
(present-open 64 64 2)
(format t "gpu ~D, fill ~D~%" (present-am-gpu) (present-am-fill-guest #x1004 32 5 3 1))
(present-close)
