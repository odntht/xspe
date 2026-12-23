;;;; i9f_lanes.lisp - the chunks of a draw in flight together (src/present/i9fragment.lisp), on the offline EU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A chunk of 1,024 fragments, so that a draw has several. Every pixel is compared with the processor's
;;;; own picture: with the chunks one after another, with as many in flight as there are slots, and with the GPU lost
;;;; while chunks are in flight, whose tiles the processor then draws.

(in-package :present-rsx-scene)

(setq isa.i915::*drm-trace* nil present::*i9f-chunk* 1024)
;; no batch is done at a look: only a wait ends it
(setq isa.i915::*drm-ref-late* (lambda (file) (declare (ignore file)) t))
(defvar *submits* 0)
(defvar *most* 0 "the most batches in flight before a new one is given")
(defvar *lose-at* nil "the submission at which the GPU is lost")
(defun present::i9r-on-submit (batch-dwords)
  (declare (ignore batch-dwords))
  (incf *submits*)
  (setq *most* (max *most* (gputrack:gt-slot-in-flight gputrack:*gputrack*)))
  (when (eql *submits* *lose-at*) (setq present::*i9-gpu* 0))
  nil)

(defun picture (slots lose-at gpu)
  "the scene with SLOTS slots, the GPU lost at submission LOSE-AT; GPU 0: the processor's"
  (setq present::*i9r-ring-slots* slots *lose-at* lose-at *submits* 0 *most* 0)
  (present-open +w+ +h+ 2)
  (setq present::*i9-gpu* gpu)
  (run-scene)
  (prog1 (copy-seq (snap-pixels))
    (format t "~D slots~@[, the GPU lost at submission ~D~]: ~D submissions, at most ~D in flight before one more, waits for ~
               fragments ~D~%"
            slots lose-at *submits* *most* (aref present::*i9r-wait-n* 3))
    (present-close)))

(let ((cpu (picture 1 nil 0)) (n (* +w+ +h+)))
  (dolist (c '((1 nil) (3 nil) (3 3)))
    (let ((got (picture (first c) (second c) 1)))
      (format t "  pixels that differ from the processor's: ~D of ~D~%" (loop for i below n count (/= (aref got i) (aref cpu i))) n)
      (unless (equalp got cpu) (error "present_i9f_lanes: another picture with ~S" c)))))
