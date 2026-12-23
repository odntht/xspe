;;;; state.lisp - shared presenter state struct definition across GPU hosts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

;;; refusal accounting shared by render targets and textures: the count of refusals and the
;;; guest format codes already said, up to eight, so one format is said once.

(defconstant +texrefusal-codes+ 8)

(defstruct (texrefusal (:conc-name texrefusal-))
  (count 0 :type u32)
  (said 0 :type u8)
  (codes (make-array +texrefusal-codes+ :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))) ; the type bound must equal +texrefusal-codes+

(defun texrefusal-reset (r)
  "forget the refusals (the device was opened or closed)"
  (declare (type texrefusal r))
  (setf (texrefusal-count r) 0 (texrefusal-said r) 0)
  (dotimes (i +texrefusal-codes+) (setf (aref (texrefusal-codes r) i) 0))
  nil)

(defun texrefusal-record (r code)
  "record guest format CODE as said, once -> 1 when it is new and there is room, else 0"
  (declare (type texrefusal r) (type u32 code))
  (dotimes (i (texrefusal-said r))
    (when (= (aref (texrefusal-codes r) i) code)
      (return-from texrefusal-record 0)))
  (when (< (texrefusal-said r) +texrefusal-codes+)
    (setf (aref (texrefusal-codes r) (texrefusal-said r)) code
          (texrefusal-said r) (+ (texrefusal-said r) 1))
    (return-from texrefusal-record 1))
  0)

(defmacro present-targets ()
  (getf (core:find-model 'core::build nil) :rt-targets 128))
(defmacro present-target-ht-cap ()
  (* 2 (getf (core:find-model 'core::build nil) :rt-targets 128)))
(defmacro present-target-ht-mask ()
  (- (* 2 (getf (core:find-model 'core::build nil) :rt-targets 128)) 1))
(defmacro present-pipelines () 1024)
(defmacro present-pipe-ht-cap () 2048)
(defmacro present-pipe-ht-mask () 2047)
(defmacro present-max-images () 2049)

(defmacro define-present-state (&body extra-slots)
  "Define struct PRESENT (:conc-name PR-) with all backend-neutral slots shared by common.lisp plus EXTRA-SLOTS"
  (let* ((rt-cap (getf (core:find-model 'core::build nil) :rt-targets 128))
         (rt-ht-cap (* 2 rt-cap)))
    `(defstruct (present (:conc-name pr-))
     (open 0 :type u1)
     (quit 0 :type u1)                    ; the window was asked to close
     (device 0 :type u64)
     ;; upload space: chunks of UPLOAD-CHUNK bytes, each its own buffer; a range used lies in one chunk.
     ;; UPLOAD-SIZE is the end of the chunk being filled, UPLOAD-BUFFER its buffer
     (upload-buffers (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (8)))
     (upload-chunk 0 :type u32)
     (upload-total 0 :type u32)
     (upload-limit 0 :type u32)           ; end of the active frame slot's slice of the upload space
     (upload-buffer 0 :type u64)
     (upload-size 0 :type u32)
     (upload 0 :type u32)                 ; the next free byte of the upload space in this frame
     (in-flight 1 :type u8)               ; frames in flight (upload & command buffer slots), 1 headless
     (slot 0 :type u8)                    ; active frame-in-flight slot
     (cb 0 :type u64)                     ; the frame's command buffer, 0 between frames
     ;; the rendering open in the frame
     (pass-open 0 :type u1)
     (pass-count 0 :type u8)
     (pass-color (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (4)))
     (pass-depth 0 :type u32)
     (pass-width 0 :type u32)
     (pass-height 0 :type u32)
     (pass-read 0 :type u1)               ; colour target 0 is read in place by draws
     (want-read 0 :type u1)               ; the next draw reads its pixel's colour (present-pass)
     (want-color (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (4)))
     ;; render targets: guest surface -> image
     (target-address (make-array ,rt-cap :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (,rt-cap)))
     (target-width (make-array ,rt-cap :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (,rt-cap)))
     (target-height (make-array ,rt-cap :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (,rt-cap)))
     (target-format (make-array ,rt-cap :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (,rt-cap)))
     (target-image (make-array ,rt-cap :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (,rt-cap)))
     (target-layers (make-array ,rt-cap :element-type '(unsigned-byte 32) :initial-element 1)
      :type (simple-array (unsigned-byte 32) (,rt-cap)))
     (target-use (make-array ,rt-cap :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (,rt-cap)))
     ;; for a write-back (PRESENT-TARGET-DRAWN): the bytes from a row to the next in guest memory, 0: packed; and 1
     ;; while the GPU's picture is newer than the last one written back
     (target-pitch (make-array ,rt-cap :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (,rt-cap)))
     (target-new (make-array ,rt-cap :element-type '(unsigned-byte 8) :initial-element 0)
      :type (simple-array (unsigned-byte 8) (,rt-cap)))
     (target-ht (make-array ,rt-ht-cap :element-type '(unsigned-byte 32) :initial-element ,rt-cap)
      :type (simple-array (unsigned-byte 32) (,rt-ht-cap)))
     (target-img-ht (make-array ,rt-ht-cap :element-type '(unsigned-byte 32) :initial-element ,rt-cap)
      :type (simple-array (unsigned-byte 32) (,rt-ht-cap)))
     (target-stamp 0 :type u32)
     (target-count 0 :type u32)
     (target-next 0 :type u32)            ; the slot to replace when the cache is full
     (target-made 0 :type u32) (target-evicted 0 :type u32)  ; targets stored in all, and those another replaced
     (target-forgotten 0 :type u32) (target-relayered 0 :type u32)  ; ... forgotten, and made again with more layers
     (target-last ,rt-cap :type u32)          ; MRU slot hint (present-targets = none)
     (target-probe-steps 0 :type u64)         ; cumulative HT probe iterations across target lookups
     ;; pipelines: key -> handle
     (pipe-key (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (1024)))
     (pipe-handle (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (1024)))
     (pipe-vs (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (1024)))
     (pipe-fs (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (1024)))
     (pipe-ht (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 1024)
      :type (simple-array (unsigned-byte 32) (2048)))
     (pipe-last 1024 :type u32)           ; MRU slot hint (1024 = none)
     (pipe-count 0 :type u32)
     (pipe-next 0 :type u32)
     ;; objects retired from caches: delayed destruction across in-flight frames
     (pipe-retired (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (1024)))
     (pipe-retired-count 0 :type u32)
     (pipe-retired-prev (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (1024)))
     (pipe-retired-prev-count 0 :type u32)
     (mod-retired (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (512)))
     (mod-retired-count 0 :type u32)
     (mod-retired-prev (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
      :type (simple-array (unsigned-byte 64) (512)))
     (mod-retired-prev-count 0 :type u32)
     (pipeline 0 :type u64)               ; bound in this frame
     ;; the picture a machine made itself
     (pic-image 0 :type u32) (pic-width 0 :type u32) (pic-height 0 :type u32)
     ;; images used as attachments that were since sampled (render to texture), by 1-based image number
     (sampled (make-array 2049 :element-type '(unsigned-byte 8) :initial-element 0)
      :type (simple-array (unsigned-byte 8) (2049)))
     ;; counters and placement
     (frames 0 :type u32)
     (uploads 0 :type u32)                ; upload space begun again (each frame, after a flush): older offsets are gone
     (aspect-w 0 :type u32) (aspect-h 0 :type u32) (place 0 :type u64)
     (draws 0 :type u32)
     (clears 0 :type u32)
     (skipped 0 :type u32)
     (dyn-draws 0 :type u64)
     (dyn-emitted 0 :type u64)
     (dyn-skipped 0 :type u64)
     ;; render targets not made for want of a host format: count and eight codes said once
     (refusal (make-texrefusal) :type texrefusal)
     (skip-why (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (8)))
     ,@extra-slots)))
