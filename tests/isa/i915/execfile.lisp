;;;; execfile.lisp - a batch and the sync file of its own end (I915-DRM-EXEC-FILE), on the reference kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; After smoke.lisp, whose batch it runs. Two batches have two files, on i915 and on xe, whose batches share one syncobj; a
;;;; look at a file does not wait; and a kernel that gives none still runs the batch, and says so once.

(in-package :isa.i915)

(setq *drm-trace* nil)
(defun exec-file (d)
  (host-dev-map-write32 (aref (drm-map d) 1) 16 0)
  (let ((f (i915-drm-exec-file d 0 (smoke-batch d) (i915-kmd-const "I915_EXEC_RENDER"))))
    (values f (host-dev-map-read32 (aref (drm-map d) 1) 16))))
(dolist (no-file '(nil t))
  (setq *drm-ref-no-file* no-file)
  (let ((d (make-i915-drm)))
    (unless (and (= (i915-drm-open d) 1) (= (i915-drm-context d) 1) (= (i915-drm-alloc d 4096) 0) (= (i915-drm-alloc d 4096) 1))
      (error "no device"))
    (multiple-value-bind (a x) (exec-file d)
      (multiple-value-bind (b y) (exec-file d)
        (format t "files ~:[none~*~;~:[the same~;two~]~]; the batches wrote ~8,'0X ~8,'0X~%" (>= (min a b) 0) (/= a b) x y)
        (when no-file (format t "answers ~D ~D, waited for in the driver: ~D~%" a b (i915-drm-wait d 0)))
        (unless no-file
          (let ((*dev-ref-fence-late* (lambda (file) (= file b))))
            (format t "the first is done ~D, the second ~D; waited for ~D~%"
                    (i915-drm-fence-ready a) (i915-drm-fence-ready b) (i915-drm-fence-wait b))))))
    ;; an address in no buffer: the check refuses it, and no file comes
    (host-dev-map-write32 (aref (drm-map d) 0) 4 #x7000000)
    (format t "a batch that is refused: ~D~%" (i915-drm-exec-file d 0 6 (i915-kmd-const "I915_EXEC_RENDER")))
    (i915-drm-close d)))
