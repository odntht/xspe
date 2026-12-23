;;;; present_grv_hw_gen.lisp - Emit GRV machine code loaders for live Linux NVRM nvgrv verification.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(defun nvrm-pgh-emit (fn-load fn-bytes fn-gprs buf len gprs)
  (format t "(defun ~A () ~D)~%" fn-bytes len)
  (format t "(defun ~A () ~D)~%" fn-gprs gprs)
  (format t "(defun ~A ()~%" fn-load)
  (dotimes (i len)
    (format t "  (setf (aref *nv-grv-code* ~D) #x~2,'0X)~%" i (aref buf i)))
  (format t "  nil)~%~%"))

(format t ";;;; Auto-generated GRV kernels for nvrm_present_grv_hw.~%(in-package :present)~%~%")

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
(multiple-value-bind (buf len gprs) (gen-compile "nvrm present_grv_hw k1")
  (nvrm-pgh-emit (gen-fn "present-grv-hw-load-k1") (gen-fn "present-grv-hw-k1-bytes") (gen-fn "present-grv-hw-k1-gprs") buf len gprs))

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
(multiple-value-bind (buf len gprs) (gen-compile "nvrm present_grv_hw k2")
  (nvrm-pgh-emit (gen-fn "present-grv-hw-load-k2") (gen-fn "present-grv-hw-k2-bytes") (gen-fn "present-grv-hw-k2-gprs") buf len gprs))
