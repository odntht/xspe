;;;; present_grv_hw_gen.lisp - Emit GRVSM89 machine code loaders for live RTX 4090 nvgrv verification.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(defun pgh-emit (fn-load fn-bytes fn-gprs buf len gprs)
  (format t "(defun ~A () ~D)~%" fn-bytes len)
  (format t "(defun ~A () ~D)~%" fn-gprs gprs)
  (format t "(defun ~A ()~%" fn-load)
  (dotimes (i len)
    (format t "  (setf (aref *nv-grv-code* ~D) #x~2,'0X)~%" i (aref buf i)))
  (format t "  nil)~%~%"))

(format t ";;;; Auto-generated GRVSM89 kernels for d3dkmt_nv_present_grv_hw.~%(in-package :present)~%~%")

;; K1: out[tid] = p0 + tid * p1
(grv-reset)
(let* ((s0  (grv-node (grv-kind "state0") +grv-state+ 0 0 0 0 0))
       (tid (grv-node (grv-kind "local-id") +grv-u32+ 0 0 0 0 0))
       (p0  (grv-node (grv-kind "param") +grv-u32+ 0 0 0 0 0))
       (p1  (grv-node (grv-kind "param") +grv-u32+ 1 0 0 0 0))
       (val (grv "add" p0 (grv "mul" tid p1)))
       (off (grv "shl" tid (grv-node (grv-kind "const") +grv-u32+ 2 0 0 0 0)))
       (st  (grv-node (grv-kind "store") +grv-state+ 0 s0 off val 3)))
  (grv-root st))
(let* ((buf (make-array 3072 :element-type '(unsigned-byte 8) :initial-element 0))
       (len (grvsm89-compile-bytes buf 0))
       (gprs (grvsm89-gpr-count)))
  (when (= len 0) (error "present_grv_hw k1 compile failed: ~A" *grvsm89-why*))
  (pgh-emit "present-grv-hw-load-k1" "present-grv-hw-k1-bytes" "present-grv-hw-k1-gprs" buf len gprs))

;; K2: out[tid] = (p0 ^ tid) + p1
(grv-reset)
(let* ((s0  (grv-node (grv-kind "state0") +grv-state+ 0 0 0 0 0))
       (tid (grv-node (grv-kind "local-id") +grv-u32+ 0 0 0 0 0))
       (p0  (grv-node (grv-kind "param") +grv-u32+ 0 0 0 0 0))
       (p1  (grv-node (grv-kind "param") +grv-u32+ 1 0 0 0 0))
       (val (grv "add" (grv "xor" p0 tid) p1))
       (off (grv "shl" tid (grv-node (grv-kind "const") +grv-u32+ 2 0 0 0 0)))
       (st  (grv-node (grv-kind "store") +grv-state+ 0 s0 off val 3)))
  (grv-root st))
(let* ((buf (make-array 3072 :element-type '(unsigned-byte 8) :initial-element 0))
       (len (grvsm89-compile-bytes buf 0))
       (gprs (grvsm89-gpr-count)))
  (when (= len 0) (error "present_grv_hw k2 compile failed: ~A" *grvsm89-why*))
  (pgh-emit "present-grv-hw-load-k2" "present-grv-hw-k2-bytes" "present-grv-hw-k2-gprs" buf len gprs))
