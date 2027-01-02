;;;; frame.lisp - the presenter: the abstract graphics state's renderings, clears and pipelines on Vulkan; frames.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Machine- and GPU-neutral: what it reads is the abstract graphics state
;;;; (src/core/gfx.lisp, docs/gfx.md), whatever GPU wrote it. While the
;;;; presenter is open (PRESENT-OPEN):
;;;;
;;;;   frame    the first event after a frame was shown begins one: the
;;;;            device layer hands out a command buffer (host-vkp-frame-begin)
;;;;   pass     the colour targets and the depth target of the state are
;;;;            images, one per guest address, size and format (a cache); a
;;;;            clear or a draw for other images ends the rendering and
;;;;            begins it again (the planner's :pass :restart)
;;;;   clear    vkCmdClearAttachments in the rendering, clamped to it
;;;;   pipeline a pipeline per key (a hash of every baked field the presenter
;;;;            does not leave to dynamic state) from a cache
;;;;   show     PRESENT-FRAME-END shows an image: a target, or a picture the
;;;;            machine made (picture.lisp)
;;;;
;;;; A GPU's own lowering adds its draws (the RSX's: src/isel/rsxvk*.lisp)
;;;; and defines PRESENT-GPU-OPEN and -CLOSE again for its caches; a
;;;; rasterizer's immediate primitives are drawn by raster.lisp.

(in-package :present)

;;; ---- the states the presenter leaves dynamic, and the pipeline key -------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *present-dynamic-states*
    '("VK_DYNAMIC_STATE_VIEWPORT" "VK_DYNAMIC_STATE_SCISSOR" "VK_DYNAMIC_STATE_CULL_MODE"
      "VK_DYNAMIC_STATE_FRONT_FACE" "VK_DYNAMIC_STATE_DEPTH_TEST_ENABLE" "VK_DYNAMIC_STATE_DEPTH_WRITE_ENABLE"
      "VK_DYNAMIC_STATE_DEPTH_COMPARE_OP" "VK_DYNAMIC_STATE_STENCIL_REFERENCE" "VK_DYNAMIC_STATE_BLEND_CONSTANTS"))

  (defun present-dynamic-mask ()
    (reduce #'logior (mapcar (lambda (d) (ash 1 (isa.vk::vk-dynamic-bit d))) *present-dynamic-states*)))

  (defun present-key-fields ()
    "the baked fields no dynamic state of the presenter's covers: what a pipeline is made of"
    (let ((dynamic (present-dynamic-mask)))
      (remove-if (lambda (f) (/= 0 (logand dynamic (isa.vk::vk-field-dynamic-mask f)))) (isa.vk::gfx-baked-fields)))))

(defmacro present-dynamic () (present-dynamic-mask))
(declaim (type u32 *present-max-color-targets*))
(defparameter *present-max-color-targets*
  (min 8 (max 4 (or (vk-limit isa.vk::max-color-attachments) 8))))
(defmacro present-max-color-targets () '*present-max-color-targets*)

(define-present-key-fn present-pipeline-key present-key-fields)

;;; ---- passplan compile-time policies (src/core/passplan.lisp, src/isa/vk/cost.lisp) --------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *present-vk-pass-host* (isa.vk:vk-active-pass-host :vk-calibrated))
  (when (eq (core:unit-passplan-host) :cpu)
    (core:unit-set-passplan-host *present-vk-pass-host*
                                 :unit-suffix (if (eq *present-vk-pass-host* :vk-calibrated) " ps" ""))))

(defmacro present-vk-defer-clear-p ()
  `(passplan-defer-clear-p ,*present-vk-pass-host*))

(defmacro present-vk-barrier-bits (domains mapping)
  `(passplan-barrier-bits ,*present-vk-pass-host* ,domains ,mapping))

(defconstant +vkp-defer-clear+ (present-vk-defer-clear-p))
(defconstant +vkp-barrier-color+
  (present-vk-barrier-bits (:color)
    ((:vk-barrier-color . 1) (:vk-barrier-color-tex . 1) (:vk-barrier-all . 7))))
(defconstant +vkp-barrier-depth+
  (present-vk-barrier-bits (:depth)
    ((:vk-barrier-depth . 2) (:vk-barrier-depth-tex . 2) (:vk-barrier-all . 7))))
(defconstant +vkp-barrier-color-depth+
  (present-vk-barrier-bits (:color :depth)
    ((:vk-barrier-color . 1) (:vk-barrier-depth . 2) (:vk-barrier-all . 7))))

;;; ---- opening and closing -------------------------------------------------------------------------

(declaim (type u8 *present-vk-slot-switched*))
(defvar *present-vk-slot-switched* 1
  "1 when the next PRESENT-FRAME must reset upload/TCB/recs cursors and retire old pipelines/kept state.")
(declaim (type u32 *present-vk-slot-epoch*))
(defvar *present-vk-slot-epoch* 0
  "upload-half epoch incremented only on a real upload-half switch or drain reset.")

(defun present-reset-vk (p)
  "reset Vulkan presenter continuation, pass-memo, dynamic-state, and index-bind state"
  (declare (type present p))
  (setq *present-win-written* 0
        *present-vk-slot-switched* 1
        *present-vk-slot-epoch* 0)
  (setf (pr-pass-serial p) 0 (pr-pass-cached p) 0 (pr-pass-daddr p) 0 (pr-pass-dfmt p) 0
        (pr-pass-layers p) 1 (pr-pass-hits p) 0 (pr-pass-wmask p) 0
        (pr-kept-valid p) 0 (pr-kept-key p) 0 (pr-kept-pipeline p) 0 (pr-kept-vs p) 0 (pr-kept-fs p) 0
        (pr-kept-pass-serial p) 0 (pr-cont-taken p) 0 (pr-dyn-valid p) 0
        (pr-dyn-draws p) 0 (pr-dyn-emitted p) 0 (pr-dyn-skipped p) 0 (pr-vb-valid p) 0
        (pr-ib-cb p) 0 (pr-ib-buf p) 0 (pr-ib-off p) 0 (pr-ib-type p) 0 (pr-ib-binds p) 0 (pr-ib-kept p) 0
        (pr-zpass-count p) 0
        (pr-pclear-valid p) 0 (pr-pclear-cmask p) 0 (pr-pclear-dmask p) 0 (pr-pclear-count p) 0
        (pr-pclear-w p) 0 (pr-pclear-h p) 0 (pr-pclear-layers p) 1
        (pr-pclear-depth p) 0 (pr-pclear-dfmt p) 0 (pr-pclear-sfmt p) 0
        (pr-pclear-dval p) 0.0 (pr-pclear-sval p) 0
        (pr-pp-clears-folded p) 0 (pr-pp-clears-dead p) 0
        (pr-pp-barriers-surgical p) 0 (pr-pp-barriers-elided p) 0)
  (dotimes (i 8)
    (setf (aref (pr-pass-caddr p) i) 0 (aref (pr-pass-cfmt p) i) 0
          (aref (pr-pclear-color p) i) 0))
  (dotimes (i 4) (setf (aref (pr-cont-why p) i) 0))
  (dotimes (i 16)
    (setf (aref (pr-vb-buf p) i) 0 (aref (pr-vb-off p) i) 0
          (aref (pr-vb-size p) i) 0 (aref (pr-vb-staged p) i) 0))
  (dotimes (i 32)
    (setf (aref (pr-pclear-rgba p) i) 0.0))
  (dotimes (i 5) (setf (aref (pr-ib-why p) i) 0))
  nil)

(defun present-cb-invalidate (p)
  "invalidate per-command-buffer cached pipeline/dynamic/index bindings"
  (declare (type present p))
  (setf (pr-kept-valid p) 0 (pr-dyn-valid p) 0 (pr-vb-valid p) 0 (pr-ib-cb p) 0)
  (present-dyn-hint-reset)
  (present-vkcache-invalidate-binds)
  nil)

(defun present-emit-dynamic-state (p a cb vpx vpy vpw vph vpmin vpmax scx scy scw sch
                                   dtest dwrite dcmp cull face ref0 ref1 same-ref bcr bcg bcb bca)
  "emit only the dynamic states that differ from what is already set on CB; SAME-REF=1 emits both
   stencil faces together (mask 3) when REF0 changes, else front (1) and back (2) independently.
   Honors PRESENT-DYN-HINT-SET when PR-DYN-VALID is 1 and resets the hint to +PRESENT-DYN-ALL+.
   Returns the 6-bit dirty-group bitmask (+PRESENT-DYN-*) that was emitted."
  (declare (type present p) (type vk-arena a) (type u64 cb)
           (type single-float vpx vpy vpw vph vpmin vpmax bcr bcg bcb bca)
           (type (signed-byte 32) scx scy)
           (type u32 scw sch ref0 ref1)
           (type u1 dtest dwrite same-ref) (type u8 dcmp cull face))
  (let* ((dv (pr-dyn-valid p))
         (mask (if (= dv 0) +present-dyn-all+ *present-dyn-hint*)))
    (declare (type u1 dv) (type u32 mask))
    (setq *present-dyn-hint* +present-dyn-all+)
    (when (and (= dv 1) (= mask 0))
      (setf (pr-dyn-draws p) (+ (pr-dyn-draws p) 1)
            (pr-dyn-skipped p) (+ (pr-dyn-skipped p) 6))
      (return-from present-emit-dynamic-state 0))
    (let ((dirty 0)
          (emitted 0))
      (declare (type u32 dirty emitted))
      (when (or (= dv 0) (/= (logand mask +present-dyn-vp+) 0))
        (let ((vpxb (f32-bits vpx)) (vpyb (f32-bits vpy)) (vpwb (f32-bits vpw)) (vphb (f32-bits vph))
              (vpminb (f32-bits vpmin)) (vpmaxb (f32-bits vpmax)))
          (declare (type u32 vpxb vpyb vpwb vphb vpminb vpmaxb))
          (when (or (= dv 0) (/= (pr-dyn-vp-x p) vpxb) (/= (pr-dyn-vp-y p) vpyb)
                    (/= (pr-dyn-vp-w p) vpwb) (/= (pr-dyn-vp-h p) vphb)
                    (/= (pr-dyn-vp-min p) vpminb) (/= (pr-dyn-vp-max p) vpmaxb))
            (vk-emit-viewport a cb 0 vpx vpy vpw vph vpmin vpmax)
            (setf (pr-dyn-vp-x p) vpxb (pr-dyn-vp-y p) vpyb (pr-dyn-vp-w p) vpwb (pr-dyn-vp-h p) vphb
                  (pr-dyn-vp-min p) vpminb (pr-dyn-vp-max p) vpmaxb)
            (setq dirty (logior dirty +present-dyn-vp+) emitted (1+ emitted)))))
      (when (or (= dv 0) (/= (logand mask +present-dyn-sc+) 0))
        (when (or (= dv 0) (/= (pr-dyn-sc-x p) scx) (/= (pr-dyn-sc-y p) scy)
                  (/= (pr-dyn-sc-w p) scw) (/= (pr-dyn-sc-h p) sch))
          (vk-emit-scissor a cb 0 scx scy scw sch)
          (setf (pr-dyn-sc-x p) scx (pr-dyn-sc-y p) scy (pr-dyn-sc-w p) scw (pr-dyn-sc-h p) sch)
          (setq dirty (logior dirty +present-dyn-sc+) emitted (1+ emitted))))
      (when (or (= dv 0) (/= (logand mask +present-dyn-depth+) 0))
        (when (or (= dv 0) (/= (pr-dyn-dtest p) dtest) (/= (pr-dyn-dwrite p) dwrite) (/= (pr-dyn-dcmp p) dcmp))
          (vk-emit-depth a cb dtest dwrite dcmp)
          (setf (pr-dyn-dtest p) dtest (pr-dyn-dwrite p) dwrite (pr-dyn-dcmp p) dcmp)
          (setq dirty (logior dirty +present-dyn-depth+) emitted (1+ emitted))))
      (when (or (= dv 0) (/= (logand mask +present-dyn-raster+) 0))
        (when (or (= dv 0) (/= (pr-dyn-cull p) cull) (/= (pr-dyn-face p) face))
          (vk-emit-raster a cb cull face)
          (setf (pr-dyn-cull p) cull (pr-dyn-face p) face)
          (setq dirty (logior dirty +present-dyn-raster+) emitted (1+ emitted))))
      (when (or (= dv 0) (/= (logand mask +present-dyn-stencil+) 0))
        (let ((st-dirty 0))
          (declare (type u1 st-dirty))
          (if (= same-ref 1)
              (when (or (= dv 0) (/= (pr-dyn-ref0 p) ref0) (/= (pr-dyn-ref1 p) ref0))
                (vk-emit-stencil-reference a cb 3 ref0)
                (setf (pr-dyn-ref0 p) ref0 (pr-dyn-ref1 p) ref0)
                (setq st-dirty 1))
              (progn
                (when (or (= dv 0) (/= (pr-dyn-ref0 p) ref0))
                  (vk-emit-stencil-reference a cb 1 ref0)
                  (setf (pr-dyn-ref0 p) ref0)
                  (setq st-dirty 1))
                (when (or (= dv 0) (/= (pr-dyn-ref1 p) ref1))
                  (vk-emit-stencil-reference a cb 2 ref1)
                  (setf (pr-dyn-ref1 p) ref1)
                  (setq st-dirty 1))))
          (when (= st-dirty 1)
            (setq dirty (logior dirty +present-dyn-stencil+) emitted (1+ emitted)))))
      (when (or (= dv 0) (/= (logand mask +present-dyn-blend+) 0))
        (let ((bcrb (f32-bits bcr)) (bcgb (f32-bits bcg)) (bcbb (f32-bits bcb)) (bcab (f32-bits bca)))
          (declare (type u32 bcrb bcgb bcbb bcab))
          (when (or (= dv 0) (/= (pr-dyn-bc-r p) bcrb) (/= (pr-dyn-bc-g p) bcgb)
                    (/= (pr-dyn-bc-b p) bcbb) (/= (pr-dyn-bc-a p) bcab))
            (vk-emit-blend-constants a cb bcr bcg bcb bca)
            (setf (pr-dyn-bc-r p) bcrb (pr-dyn-bc-g p) bcgb (pr-dyn-bc-b p) bcbb (pr-dyn-bc-a p) bcab)
            (setq dirty (logior dirty +present-dyn-blend+) emitted (1+ emitted)))))
      (setf (pr-dyn-valid p) 1
            (pr-dyn-draws p) (+ (pr-dyn-draws p) 1)
            (pr-dyn-emitted p) (+ (pr-dyn-emitted p) emitted)
            (pr-dyn-skipped p) (+ (pr-dyn-skipped p) (- 6 emitted)))
      dirty)))

(defhost host-vkp-bind-vertex-buffer ((command-buffer u64) (binding u32) (buffer u64) (offset u64) (size u64)) nil
  (present-ref-trace "bind-vertex-buffer" binding buffer offset size)
  (when isa.vk:*vk-reference-model*
    (let ((g (isa.vk::vkm-gfx isa.vk:*vk-reference-model*)))
      (when (< binding 16)
        (setf (gfx-ref g vertex-buffer binding buffer) buffer
              (gfx-ref g vertex-buffer binding offset) offset
              (gfx-ref g vertex-buffer binding size) (if (> size 0) size (isa.vk::vk-value VK_WHOLE_SIZE))))))
  nil)

(defun present-emit-vertex-buffer (p a cb b vbuf voff &optional (vsize 0))
  "bind vertex buffer VBUF at VOFF (and optional byte range VSIZE via vkCmdBindVertexBuffers2) on binding B only when not already bound on CB"
  (declare (type present p) (type vk-arena a) (type u64 cb vbuf voff vsize) (type u32 b))
  (when (and (< b 16)
             (or (= (logand (pr-vb-valid p) (ash 1 b)) 0)
                 (/= (aref (pr-vb-buf p) b) vbuf)
                 (/= (aref (pr-vb-off p) b) voff)
                 (/= (aref (pr-vb-size p) b) vsize)))
    (if (> vsize 0)
        (host-vkp-bind-vertex-buffer cb b vbuf voff vsize)
        (vk-emit-vertex-buffer a cb b vbuf voff))
    (setf (pr-vb-valid p) (logior (pr-vb-valid p) (ash 1 b))
          (aref (pr-vb-buf p) b) vbuf
          (aref (pr-vb-off p) b) voff
          (aref (pr-vb-size p) b) vsize))
  nil)

(defun present-emit-upload-vb (p b at)
  "bind upload-buffer offset AT on vertex binding B (deduplicated per command buffer)"
  (declare (type present p) (type u32 b at))
  (present-emit-vertex-buffer p *present-arena* (pr-cb p) b (present-upload-buffer-of p at) (present-upload-local p at)))

(defun present-reset (p)
  (declare (type present p))
  (present-reset-common p)
  (present-reset-vk p))

(defun present-cb-table-bytes (raw-sz raw-ch)
  "Bytes reserved at the end of the Vulkan upload space for the fixed-offset frame-persistent
   constant-buffer table (binding 3): on a single-chunk buffer, 64 MiB on >=128 MiB or 16 MiB on >=32 MiB;
   on a multi-chunk buffer (up_n >= 3) with chunks >= 32 MiB (or >= 16 MiB on >= 128 MiB total),
   the final chunk (raw-ch); else 0."
  (declare (type u32 raw-sz raw-ch))
  (cond ((= raw-ch raw-sz)
         (cond ((>= raw-sz (* 128 1024 1024)) (* 64 1024 1024))
               ((>= raw-sz (* 32 1024 1024)) (* 16 1024 1024))
               (t 0)))
        ((and (>= raw-sz (* 3 raw-ch))
              (or (>= raw-ch (* 32 1024 1024))
                  (and (>= raw-sz (* 128 1024 1024)) (>= raw-ch (* 16 1024 1024)))))
         raw-ch)
        (t 0)))

(defun present-gcn-data-bytes-for (raw-sz raw-ch &optional (max-ssbo #xFFFFFFFF))
  "Binding 2 gets half a chunk. A single buffer also shares its usable bytes between frame slots."
  (declare (type u32 raw-sz raw-ch max-ssbo))
  (min max-ssbo (if (= raw-sz raw-ch)
                    (ash (- raw-ch (present-cb-table-bytes raw-sz raw-ch)) -2)
                    (ash raw-ch -1))))

(defun present-gcn-data-bytes ()
  "Binding-2 storage-buffer window bytes for the active Vulkan GPU and upload configuration."
  (let ((lim (the u64 (isa.vk:vk-limit-rt isa.vk::max-storage-buffer-range))))
    (declare (type u64 lim))
    (present-gcn-data-bytes-for (host-vkp-upload-size) (host-vkp-upload-chunk)
                                (if (> lim #xFFFFFFFF) #xFFFFFFFF (wrap 32 lim)))))

(declaim (notinline present-pair-reset idxrepack-close idxrepack-reset vicgrv-close vicgrv-reset
                    rtwbgrv-close rtwbgrv-reset
                    texrepackgrv-close texrepackgrv-reset
                    dmagrv-close dmagrv-reset))
(defun present-open (width height mode)
  "Open the device and a WIDTH x HEIGHT window (MODE 1), an offscreen image
   (2), or whichever the platform has (0) -> 0, or a negative error; MODE's
   bit 2 (4): the window full screen, bit 3 (8): its size is the user's, not
   the console's mode's (PRESENT-VIDEO-MODE), bit 4 (16): the description
   never reads the upload buffer back (HOST-VKP-UPLOAD-TO-GUEST), so it may
   be device memory the host writes (resizable BAR). From then on RSX events
   are presented."
  (declare (type u32 width height mode))
  (let ((p *present*) (a *present-arena*))
    (when (= (pr-open p) 1)
      (return-from present-open 0))
    (present-reset p)
    (let ((r (host-vkp-open width height mode)))
      (unless (= r 0)
        (return-from present-open r)))
    (setq *gfx-writeback-limit* (host-vkp-writeback-size)
          *gfx-writeback-chunk* (ash *gfx-writeback-limit* -1)
          *gfx-writeback-align* (host-vkp-writeback-align)
          isa.vk::*vk-texture-bindings* (host-vkp-texture-bindings))
    (setf *present-max-color-targets*
          (min 8 (max 4 (the u32 (isa.vk:vk-limit-rt isa.vk::max-color-attachments)))))
    (vka-init a)
    (let* ((raw-sz (host-vkp-upload-size))
           (raw-ch (host-vkp-upload-chunk))
           (tcb-tail (present-cb-table-bytes raw-sz raw-ch))
           (avail (- raw-sz tcb-tail))
           (multi-p (and (> raw-ch 0) (> raw-sz raw-ch)))
           (in-fl (if (and (>= (host-vkp-in-flight) 2) (>= avail (* 2 1024 1024))) 2 1))
           ;; Keep an even number of whole chunks when double-buffering multi-chunk upload spaces
           ;; so pr-slot 0 and pr-slot 1 never split a chunk mid-buffer.
           (up-total (if (and multi-p (= in-fl 2))
                         (* (logand (floor avail raw-ch) (lognot 1)) raw-ch)
                         avail))
           ;; what stays from frame to frame (kept.lisp) gets as much of the space as a frame in flight, or a whole chunk
           (keep (cond ((= (present-kept-wanted) 0) 0)
                       (multi-p raw-ch)
                       (t (logand (floor avail (1+ in-fl)) #xFFFFF000))))
           (keep-at 0))
      (declare (type u32 raw-sz raw-ch tcb-tail avail in-fl up-total keep keep-at))
      (when (/= keep 0)
        (setq keep-at (if multi-p
                          (let ((n (- (floor avail raw-ch) 1)))
                            (declare (type u32 n))
                            (* (if (= in-fl 2) (logand n (lognot 1)) n) raw-ch))
                          (* in-fl keep)))
        (if (= keep-at 0) (setq keep 0) (setq up-total keep-at)))
      (setf (pr-device p) (host-vkp-device)
            (pr-layout p) (host-vkp-pipeline-layout)
            (pr-upload-total p) up-total
            (pr-upload-chunk p) (max 1 (if (= keep 0) (min raw-ch up-total) raw-ch))
            (pr-in-flight p) in-fl
            (pr-slot p) 0
            *present-vk-slot-switched* 1
            *present-vk-slot-epoch* 0
            (pr-upload-limit p) (if (= in-fl 2) (ash up-total -1) up-total))
      (present-kept-open keep-at (if (= keep 0) 0 (+ keep-at keep)) in-fl)
      (setq *present-vk-ssbo-size* (host-vkp-ssbo-size)
            *present-vk-ssbo-ptr* 0))
    (dotimes (k 8)
      (setf (aref (pr-upload-buffers p) k)
            (if (< (* (the u64 k) (pr-upload-chunk p)) (max (pr-upload-total p) (present-kept-end))) (host-vkp-upload-buffer k) 0)))
    (present-upload-chunk-at p 0)
    (setf (pr-vs p) (present-shader-module a (pr-device p) 0))
    (vka-reset a)
    (setf (pr-fs p) (present-shader-module a (pr-device p) 1))
    (vka-reset a)
    (when (or (= (pr-vs p) 0) (= (pr-fs p) 0))
      (present-vk-null-reset p)
      (host-vkp-close)
      (return-from present-open -3))
    (setf (pr-open p) 1)
    (present-pick-depth)
    (present-pick-formats)
    (present-vk-sync-plan)
    (idxrepack-reset)
    (vicgrv-reset)
    (rtwbgrv-reset)
    (texrepackgrv-reset)
    (dmagrv-reset)
    (present-gpu-open p)
    (present-pair-reset)
    0))

(declaim (notinline present-close))
(defun present-close ()
  "End the frame being recorded and close the device"
  (let ((p *present*))
    (when (> (texrefusal-count (pr-refusal p)) (texrefusal-said (pr-refusal p)))
      (host-write-string "present: ")
      (host-write-udec (texrefusal-count (pr-refusal p)))
      (host-write-string " times a render target was not made for want of a Vulkan format")
      (host-newline))
    (unless (= (pr-target-evicted p) 0)
      (host-write-string "present: render targets: ")
      (host-write-udec (pr-target-made p))
      (host-write-string " made, ")
      (host-write-udec (pr-target-evicted p))
      (host-write-string " put out by another, the table holding ")
      (host-write-udec (present-targets))
      (unless (= (pr-target-lost p) 0)
        (host-write-string "; ")
        (host-write-udec (pr-target-lost p))
        (host-write-string " of them drawn and never written back")
        (unless (= (pr-target-lost-reads p) 0)
          (host-write-string " (")
          (host-write-udec (pr-target-lost-reads p))
          (host-write-string " reads hit a lost address)")))
      (host-newline))
    (when (= (pr-open p) 1)
      (when (and (= *present-vk-flushing-wb* 0) (> (gfx-win-wb-count) 0))
        (present-before-flush p))
      (gfx-win-wb-reset)
      (setq *present-vk-ssbo-ptr* 0 *present-vk-ssbo-size* 0)
      (unless (= (pr-cb p) 0)
        (present-materialize-clears p 0)
        (present-end-pass-raw p 0)
        (host-vkp-frame-end 0))
      (setf (pr-pclear-valid p) 0
            *present-vk-slot-switched* 1
            *present-vk-slot-epoch* 0)
      (when (= (pr-in-flight p) 2)
        (maybe-prof-wait +pconc-wait-site-teardown+ (host-vkp-wait)))
      (dotimes (i (pr-pipe-count p))
        (let ((h (present-pipe-handle-at p i)))
          (declare (type u64 h))
          (unless (= h 0)
            (host-vk-destroy-pipeline (pr-device p) h 0))))
      (present-pipe-ht-reset p)
      (present-destroy-retired p)
      (when (= (pr-in-flight p) 2)
        (present-destroy-retired p))
      (present-close-tables p)
      (present-gpu-close p)
      (idxrepack-close p)
      (vicgrv-close p)
      (rtwbgrv-close p)
      (texrepackgrv-close p)
      (dmagrv-close p)
      (present-pbufcache-reset)
      (present-kept-open 0 0 1)
      (present-wpg-set-hw 0)
      (present-pair-reset)
      (host-vk-destroy-shader-module (pr-device p) (pr-vs p) 0)
      (host-vk-destroy-shader-module (pr-device p) (pr-fs p) 0)
      (dotimes (i 9)
        (unless (= (aref (pr-cfs p) i) 0)
          (host-vk-destroy-shader-module (pr-device p) (aref (pr-cfs p) i) 0)
          (setf (aref (pr-cfs p) i) 0)))
      (dotimes (i 3)
        (unless (= (aref (pr-cvs p) i) 0)
          (host-vk-destroy-shader-module (pr-device p) (aref (pr-cvs p) i) 0)
          (setf (aref (pr-cvs p) i) 0)))
      (dotimes (i 16)
        (unless (= (aref (pr-cifs p) i) 0)
          (host-vk-destroy-shader-module (pr-device p) (aref (pr-cifs p) i) 0)
          (setf (aref (pr-cifs p) i) 0)))
      (dotimes (i 8)
        (unless (= (aref (pr-tex-fs p) i) 0)
          (host-vk-destroy-shader-module (pr-device p) (aref (pr-tex-fs p) i) 0)
          (setf (aref (pr-tex-fs p) i) 0)))
      (present-vk-null-reset p)
      (host-vkp-close)
      (present-targets-reset p)
      (rtcache-reset)
      (setf (pr-open p) 0 (pr-cb p) 0))
    nil))

(defun present-poll ()
  "1 once the window was asked to close: its events are read here too, so that a guest that
   does not flip (present-frame-end reads them at each flip) still sees its window close"
  (let ((p *present*))
    (when (and (= (pr-open p) 1) (= (pr-quit p) 0) (= (host-vkp-poll) 1))
      (setf (pr-quit p) 1))
    (pr-quit p)))

;;; ---- what a GPU's lowering adds ------------------------------------------------------------------
;;; A GPU whose own objects the presenter keeps (the RSX's textures and
;;; translated programs, src/isel/rsxvk*.lisp) defines these again.

(declaim (notinline present-gpu-open present-gpu-close present-vk-sync-plan))

(defun present-vk-sync-plan ()
  "sync :vk-pages buffer-plan classes and apply present/dump plan choices (defined in raster.lisp)"
  nil)

(defun present-pair-reset ()
  "reset per-machine presenter bridge state on presenter open/close (overridden by machine pairs)"
  nil)

(defun idxrepack-reset ()
  "reset cached Vulkan idxrepack pipeline handle on open (overridden in detile.lisp)"
  nil)

(defun idxrepack-close (p)
  "destroy cached Vulkan idxrepack pipeline on close (overridden in detile.lisp)"
  (declare (type present p) (ignorable p))
  nil)

(defun vicgrv-reset ()
  "reset cached Vulkan vicgrv pipeline handle on open (overridden in detile.lisp)"
  nil)

(defun vicgrv-close (p)
  "destroy cached Vulkan vicgrv pipeline on close (overridden in detile.lisp)"
  (declare (type present p) (ignorable p))
  nil)

(defun rtwbgrv-reset ()
  "reset cached Vulkan rtwbgrv pipeline handle on open (overridden in detile.lisp)"
  nil)

(defun rtwbgrv-close (p)
  "destroy cached Vulkan rtwbgrv pipeline on close (overridden in detile.lisp)"
  (declare (type present p) (ignorable p))
  nil)

(defun texrepackgrv-reset ()
  "reset cached Vulkan texrepackgrv pipeline handle on open (overridden in detile.lisp)"
  nil)

(defun texrepackgrv-close (p)
  "destroy cached Vulkan texrepackgrv pipeline on close (overridden in detile.lisp)"
  (declare (type present p) (ignorable p))
  nil)

(defun dmagrv-reset ()
  "reset cached Vulkan dmagrv pipeline handle on open (overridden in detile.lisp)"
  nil)

(defun dmagrv-close (p)
  "destroy cached Vulkan dmagrv pipeline on close (overridden in detile.lisp)"
  (declare (type present p) (ignorable p))
  nil)

(defun present-gpu-open (p)
  "the presenter was opened: the GPU's caches start empty"
  (declare (type present p) (ignorable p))
  nil)

(defun present-gpu-close (p)
  "the presenter is closing: the GPU's objects are destroyed"
  (declare (type present p) (ignorable p))
  nil)

;;; ---- frames, images, renderings ------------------------------------------------------------------

(defun present-frame (p)
  "begin a frame unless one is being recorded; flush and drain when the active upload half is nearly full"
  (declare (type present p))
  (when (/= (pr-cb p) 0)
    (let* ((half (if (= (pr-in-flight p) 2) (ash (pr-upload-total p) -1) (pr-upload-total p)))
           (base (if (and (= (pr-in-flight p) 2) (= (pr-slot p) 1)) half 0))
           (slot-size (- (pr-upload-limit p) base))
           (headroom (min (* 20 1024 1024) (ash slot-size -2))))
      (declare (type u32 half base slot-size headroom))
      (when (and (> (pr-upload p) base)
                 (> headroom 0)
                 (or (>= (pr-upload p) (pr-upload-limit p))
                     (< (- (pr-upload-limit p) (pr-upload p)) headroom)))
        (present-flush-drain p))))
  (when (= (pr-cb p) 0)
    (if (= *present-vk-slot-switched* 0)
        (progn
          (setf (pr-cb p) (maybe-prof-phase 0 (host-vkp-frame-begin))
                (pr-pipeline p) 0 (pr-pass-open p) 0 (pr-pass-cached p) 0
                (pr-uploads p) (wrap 32 (+ (pr-uploads p) 1)))
          (present-cb-invalidate p))
        (let* ((half (if (= (pr-in-flight p) 2) (ash (pr-upload-total p) -1) (pr-upload-total p)))
               (base (if (and (= (pr-in-flight p) 2) (= (pr-slot p) 1)) half 0))
               (lim  (if (and (= (pr-in-flight p) 2) (= (pr-slot p) 0)) half (pr-upload-total p))))
          (setf (pr-cb p) (maybe-prof-phase 0 (host-vkp-frame-begin))
                (pr-pipeline p) 0 (pr-pass-open p) 0 (pr-pass-cached p) 0
                (pr-uploads p) (wrap 32 (+ (pr-uploads p) 1))
                (pr-upload-limit p) lim
                *present-vk-slot-switched* 0
                *present-vk-slot-epoch* (wrap 32 (+ *present-vk-slot-epoch* 1)))
          (present-cb-invalidate p)
          (present-upload-chunk-at p base)
          ;; this slot's previous frame is done (host-vkp-frame-begin waited for it): what it evicted can go
          (present-destroy-retired p)
          (present-kept-turn))))
  ;; a draw begins: with less room than a draw's in the chunk, the next chunk
  (present-upload-room p (min (* 32 1024 1024) (floor (pr-upload-chunk p) 4)))
  nil)

(defun present-destroy-retired (p)
  (declare (type present p))
  (macrolet ((vk-free-pipe (h) `(host-vk-destroy-pipeline (pr-device p) ,h 0))
             (vk-free-mod (h) `(host-vk-destroy-shader-module (pr-device p) ,h 0)))
    (present-drain-retire-queues p (= (pr-in-flight p) 2) vk-free-pipe vk-free-mod))
  nil)

(defun present-drain-retired (p)
  "Flush, wait for idle, and drain all retired pipelines and shader modules on P."
  (declare (type present p))
  (present-flush p)
  (maybe-prof-wait +pconc-wait-site-teardown+ (host-vkp-wait))
  (present-destroy-retired p)
  (when (= (pr-in-flight p) 2)
    (present-destroy-retired p))
  nil)

(defun present-retire-shader (p mod)
  "retire evicted shader module MOD and invalidate/retire any cached pipelines compiled with it"
  (declare (type present p) (type u64 mod))
  (present-retire-shader-with p mod present-drain-retired
                              (when (or (= (pr-kept-vs p) mod) (= (pr-kept-fs p) mod))
                                (setf (pr-kept-valid p) 0 (pr-kept-pipeline p) 0))))

(defun present-mode-apply (width height aspect-w aspect-h)
  "record display aspect for PRESENT-PLACE and trace the mode to the Vulkan device layer; window
   sizing is handled once above all presenters in winmode.lisp / src/lib/window.lisp"
  (declare (type u32 width height aspect-w aspect-h))
  (let ((p *present*))
    (setf (pr-aspect-w p) aspect-w (pr-aspect-h p) aspect-h)
    (when (= (pr-open p) 1)
      (host-vkp-video-mode width height)))
  nil)

(defun present-place (p)
  "the picture's place in the shown image for the console's mode, given to the device layer when it changes"
  (declare (type present p))
  (let ((place (if (= (pr-aspect-w p) 0)
                   0
                   (let ((size (host-vkp-surface-size)))
                     (present-fit-rect (ldb (byte 16 0) size) (ldb (byte 16 16) size) (pr-aspect-w p) (pr-aspect-h p))))))
    (declare (type u64 place))
    (unless (= place (pr-place p))
      (setf (pr-place p) place)
      (host-vkp-show-rect (ldb (byte 16 0) place) (ldb (byte 16 16) place) (ldb (byte 16 32) place)
                          (ldb (byte 16 48) place))))
  nil)

(declaim (type u8 *present-vk-flushing-wb* *present-ssbo-staging*))
(defparameter *present-vk-flushing-wb* 0)
(defparameter *present-ssbo-staging* 0)
(declaim (type u32 *present-vk-ssbo-size* *present-vk-ssbo-ptr*))
(defparameter *present-vk-ssbo-size* 0)
(defparameter *present-vk-ssbo-ptr* 0)

;; Offsets captured before staging a draw can become stale independently of
;; the upload ring. An append or a write in place does not relocate a binding.
(declaim (type u32 *present-vk-ssbo-epoch*))
(defparameter *present-vk-ssbo-epoch* 0)

(defun present-vk-input-stamp (p)
  "The two allocation generations plus one. Zero denotes independent inputs."
  (declare (type present p))
  (+ (logior (ash (the u64 *present-vk-ssbo-epoch*) 32) (the u64 (pr-uploads p))) 1))

(defun present-vk-relocate-inputs ()
  ;; Keep room for the +1 even at the last upload generation.
  (setq *present-vk-ssbo-epoch*
        (if (= *present-vk-ssbo-epoch* #xFFFFFFFE) 0 (+ *present-vk-ssbo-epoch* 1)))
  nil)

(defun present-vk-reset-ssbo-cursor ()
  (when (/= *present-vk-ssbo-ptr* 0)
    (present-vk-relocate-inputs)
    (setq *present-vk-ssbo-ptr* 0))
  nil)

(defmacro define-present-vk-ssbo-sort ()
  (let ((wcap (build-value :gfx-wins 32)))
    `(progn
       (declaim (type (simple-array (unsigned-byte 32) (,wcap)) *present-vk-ssbo-sort*))
       (defparameter *present-vk-ssbo-sort*
         (make-array ,wcap :element-type '(unsigned-byte 32) :initial-element 0)))))
(define-present-vk-ssbo-sort)

(defun present-vk-ssbo-reset-if-empty ()
  "Reset the persistent SSBO bump cursor once no persistent SSBO-resident GFX-WIN-WB windows remain."
  (let ((n (gfx-win-wb-count))
        (ssbo-cnt 0))
    (declare (type u32 n ssbo-cnt))
    (dotimes (i n)
      (when (/= (logand (gfx-win-wb-off i) #x80000000) 0)
        (setq ssbo-cnt (1+ ssbo-cnt))))
    (when (= ssbo-cnt 0)
      (present-vk-reset-ssbo-cursor)))
  nil)

(defun present-vk-compact-ssbo (p)
  "Compact live persistent P.ssbo_buf GFX-WIN-WB windows toward offset 0 on GPU without overlapping
   vkCmdCopyBuffer regions (VUID-vkCmdCopyBuffer-pRegions-00117). Uses non-overlapping high-water
   scratch when dst < src < dst + sz, or leaves the entry in place if scratch does not fit -> new ptr."
  (declare (type present p))
  (let ((n (gfx-win-wb-count))
        (cap *present-vk-ssbo-size*)
        (cnt 0)
        (hi *present-vk-ssbo-ptr*))
    (declare (type u32 n cap cnt hi))
    (when (or (= n 0) (= cap 0) (= (pr-cb p) 0) (> n (+gfx-win-wb-cap+)))
      (return-from present-vk-compact-ssbo *present-vk-ssbo-ptr*))
    (dotimes (i n)
      (let ((off (gfx-win-wb-off i)))
        (declare (type u32 off))
        (when (/= (logand off #x80000000) 0)
          (when (>= cnt (+gfx-win-wb-cap+))
            (return-from present-vk-compact-ssbo *present-vk-ssbo-ptr*))
          (let* ((src (logand off #x7FFFFFFF))
                 (aln (gfx-align-up-u32 (gfx-win-wb-size i) 16))
                 (end (wrap 32 (+ src aln)))
                 (pos cnt))
            (declare (type u32 src aln end pos))
            (when (> end hi) (setq hi end))
            ;; Insertion sort ascending by persistent P.ssbo_buf byte offset.
            (loop while (and (> pos 0)
                             (> (logand (gfx-win-wb-off (aref *present-vk-ssbo-sort* (1- pos))) #x7FFFFFFF) src)) do
              (setf (aref *present-vk-ssbo-sort* pos) (aref *present-vk-ssbo-sort* (1- pos)))
              (setq pos (1- pos)))
            (setf (aref *present-vk-ssbo-sort* pos) i)
            (setq cnt (1+ cnt))))))
    (when (= cnt 0)
      (present-vk-reset-ssbo-cursor)
      (return-from present-vk-compact-ssbo 0))
    ;; Refuse compaction cleanly before ending pass or issuing copies if any two sorted ranges overlap.
    (let* ((prev-idx (aref *present-vk-ssbo-sort* 0))
           (prev-src (logand (gfx-win-wb-off prev-idx) #x7FFFFFFF))
           (prev-aln (gfx-align-up-u32 (gfx-win-wb-size prev-idx) 16))
           (prev-end (+ (the u64 prev-src) (the u64 prev-aln))))
      (declare (type u32 prev-idx prev-src prev-aln) (type u64 prev-end))
      (dotimes (j (1- cnt))
        (let* ((idx (aref *present-vk-ssbo-sort* (1+ j)))
               (src (logand (gfx-win-wb-off idx) #x7FFFFFFF))
               (aln (gfx-align-up-u32 (gfx-win-wb-size idx) 16)))
          (declare (type u32 idx src aln))
          (when (> prev-end (the u64 src))
            (return-from present-vk-compact-ssbo *present-vk-ssbo-ptr*))
          (setq prev-end (+ (the u64 src) (the u64 aln))))))
    (present-end-pass p)
    (let ((dst 0)
          (moved 0))
      (declare (type u32 dst) (type u8 moved))
      (dotimes (k cnt)
        (let* ((idx (aref *present-vk-ssbo-sort* k))
               (src (logand (gfx-win-wb-off idx) #x7FFFFFFF))
               (sz (gfx-win-wb-size idx))
               (aln (gfx-align-up-u32 sz 16)))
          (declare (type u32 idx src sz aln))
          (cond
            ((= dst src)
             (setq dst (wrap 32 (+ dst aln))))
            ((and (< dst src) (<= (+ (the u64 dst) (the u64 sz)) (the u64 src)))
             (if (/= (host-vkp-copy-ssbo (logior #x80000000 dst) (logior #x80000000 src) sz) 0)
                 (progn
                   (gfx-win-wb-set-off idx (logior #x80000000 dst))
                   (setq dst (wrap 32 (+ dst aln))
                         moved 1))
                 (setq dst (max dst (wrap 32 (+ src aln))))))
            ((< dst src)
             ;; dst < src < dst + sz: bounce through disjoint tail scratch [hi, hi + sz) if it fits, else leave in place.
             (let ((scratch (gfx-align-up-u32 hi 16)))
               (declare (type u32 scratch))
               (if (and (<= (+ (the u64 scratch) (the u64 sz)) (the u64 cap))
                        (/= (host-vkp-copy-ssbo (logior #x80000000 scratch) (logior #x80000000 src) sz) 0)
                        (/= (host-vkp-copy-ssbo (logior #x80000000 dst) (logior #x80000000 scratch) sz) 0))
                   (progn
                     (gfx-win-wb-set-off idx (logior #x80000000 dst))
                     (setq dst (wrap 32 (+ dst aln))
                           moved 1))
                   (setq dst (max dst (wrap 32 (+ src aln)))))))
            (t
             (setq dst (max dst (wrap 32 (+ src aln))))))))
      (setq *present-vk-ssbo-ptr* dst)
      (when (/= moved 0)
        (present-vk-relocate-inputs)
        (gfx-win-wb-gen-bump))
      dst)))

(defun present-vk-persist-win-wb (p &optional (skip-marked 0))
  "Relocate any upload-ring-resident GFX-WIN-WB entries (skipping marked entries when SKIP-MARKED /= 0)
   into persistent P.ssbo_buf on GPU before PRESENT-FLUSH / PRESENT-FRAME-END submits and rotates
   the upload slot -> 1 if persisted, 0 to fall back."
  (declare (type present p) (type u8 skip-marked))
  (let ((n (gfx-win-wb-count))
        (cap *present-vk-ssbo-size*))
    (declare (type u32 n cap))
    (when (= n 0)
      (return-from present-vk-persist-win-wb 1))
    (when (= cap 0)
      (return-from present-vk-persist-win-wb 0))
    (let ((need-bytes 0)
          (live-bytes 0)
          (up-cnt 0)
          (ssbo-cnt 0))
      (declare (type u64 need-bytes live-bytes) (type u32 up-cnt ssbo-cnt))
      (dotimes (i n)
        (let ((off (gfx-win-wb-off i))
              (aln (the u64 (gfx-align-up-u32 (gfx-win-wb-size i) 16))))
          (declare (type u32 off) (type u64 aln))
          (if (= (logand off #x80000000) 0)
              (when (or (= skip-marked 0) (= (gfx-win-wb-mark-p i) 0))
                (setq up-cnt (1+ up-cnt)
                      need-bytes (+ need-bytes aln)))
              (setq ssbo-cnt (1+ ssbo-cnt)
                    live-bytes (+ live-bytes aln)))))
      (when (= ssbo-cnt 0)
        (present-vk-reset-ssbo-cursor))
      (when (= up-cnt 0)
        (return-from present-vk-persist-win-wb 1))
      (when (= (pr-cb p) 0)
        (return-from present-vk-persist-win-wb 0))
      (let ((ptr (gfx-align-up-u32 *present-vk-ssbo-ptr* 16)))
        (declare (type u32 ptr))
        (when (> (+ (the u64 ptr) need-bytes) (the u64 cap))
          (when (or (= ssbo-cnt 0) (> (+ live-bytes need-bytes) (the u64 cap)))
            (return-from present-vk-persist-win-wb 0))
          (setq ptr (gfx-align-up-u32 (present-vk-compact-ssbo p) 16))
          (when (> (+ (the u64 ptr) need-bytes) (the u64 cap))
            (return-from present-vk-persist-win-wb 0)))
        (dotimes (i n)
          (let ((off (gfx-win-wb-off i))
                (sz (gfx-win-wb-size i)))
            (declare (type u32 off sz))
            (when (and (= (logand off #x80000000) 0)
                       (or (= skip-marked 0) (= (gfx-win-wb-mark-p i) 0)))
              (when (= (host-vkp-copy-up-to-ssbo ptr off sz) 0)
                (setq *present-vk-ssbo-ptr* ptr)
                (return-from present-vk-persist-win-wb 0))
              (gfx-win-wb-set-off i (logior #x80000000 ptr))
              (setq ptr (wrap 32 (+ ptr (gfx-align-up-u32 sz 16)))))))
        (setq *present-vk-ssbo-ptr* ptr)
        (gfx-win-wb-gen-bump)
        1))))

(declaim (notinline present-before-flush))
(defun present-before-flush (p)
  "Optional machine hook called before PRESENT-FLUSH / PRESENT-FRAME-END submits and switches slots."
  (declare (type present p) (ignorable p))
  nil)

(defun present-frame-end (p image)
  "end the frame and show IMAGE (0: black) in its place (PRESENT-PLACE); the window's close is noted"
  (declare (type present p) (type u32 image))
  (unless (= (pr-cb p) 0)
    (present-materialize-clears p 0)
    (present-end-pass-raw p 0))
  (when (and (= *present-vk-flushing-wb* 0) (> (gfx-win-wb-count) 0)
             (= (present-vk-persist-win-wb p) 0))
    (present-before-flush p))
  (present-frame p)
  (present-materialize-clears p 0)
  (present-end-pass-raw p 0)
  (present-place p)
  (present-vk-sync-plan)
  (maybe-prof-phase-void 2 (maybe-prof-finish-void 0 (host-vkp-frame-end image)))
  (when (= (pr-in-flight p) 2)
    (setf (pr-slot p) (logxor (pr-slot p) 1)))
  (setf *present-vk-slot-switched* 1
        (pr-cb p) 0 (pr-pipeline p) 0 (pr-pass-cached p) 0 (pr-frames p) (+ (pr-frames p) 1))
  (frame-shown)
  (progs-advance-submit)
  (present-pipe-frame-roll p)
  (progs-frame-roll)
  (maybe-prof-cache-report p t)
  (present-cb-invalidate p)
  (maybe-prof-present 0)
  (when (= (host-vkp-poll) 1)
    (setf (pr-quit p) 1))
  nil)

(defun present-flush (p)
  "submit what the frame recorded without showing it; stay on the active upload half so mid-frame flushes pipeline across 8 command slots"
  (declare (type present p))
  (unless (= (pr-cb p) 0)
    (present-materialize-clears p 0)
    (present-end-pass-raw p 0))
  (when (and (= *present-vk-flushing-wb* 0) (> (gfx-win-wb-count) 0)
             (= (present-vk-persist-win-wb p) 0))
    (present-before-flush p))
  (unless (= (pr-cb p) 0)
    (present-materialize-clears p 0)
    (present-end-pass-raw p 0)
    (maybe-prof-phase-void 2 (maybe-prof-finish-void 0 (host-vkp-flush))))
  (progs-advance-submit)
  (setf (pr-cb p) 0 (pr-pipeline p) 0 (pr-pass-cached p) 0 (pr-pclear-valid p) 0)
  (present-cb-invalidate p)
  nil)

(defun present-flush-drain (p)
  "flush and drain all in-flight command buffers before resetting the active upload/TCB/recs half to its base"
  (declare (type present p))
  (present-flush p)
  (maybe-prof-wait +pconc-wait-site-teardown+ (host-vkp-wait))
  (setf *present-vk-slot-switched* 1)
  nil)

(defun present-pass-barrier-mask (has-color has-depth)
  "surgical barrier domain bitmask from passplan :vk model for active attachment domains"
  (declare (type u1 has-color has-depth))
  (cond ((and (= has-color 1) (= has-depth 1)) +vkp-barrier-color-depth+)
        ((= has-color 1) +vkp-barrier-color+)
        ((= has-depth 1) +vkp-barrier-depth+)
        (t 0)))

(defun present-materialize-clears (p emit-barrier)
  "flush any passplan-deferred full-target clear as a LOAD_OP_CLEAR rendering"
  (declare (type present p) (type u1 emit-barrier))
  (when (= (pr-pclear-valid p) 1)
    (setf (pr-pclear-valid p) 0)
    (unless (= (pr-cb p) 0)
      (let* ((pg *present-gfx*)
             (n (pr-pclear-count p))
             (depth (pr-pclear-depth p))
             (cmask (pr-pclear-cmask p))
             (dmask (pr-pclear-dmask p))
             (dload (if (logbitp 1 dmask) 1 0))
             (sload (if (logbitp 2 dmask) 1 0))
             (dom (present-pass-barrier-mask (if (/= cmask 0) 1 0) (if (/= dmask 0) 1 0))))
        (declare (type u32 n depth dom) (type u8 cmask dmask dload sload))
        (present-image-attach depth 0)
        (dotimes (i 8) (present-image-attach (aref (pr-pclear-color p) i) 0))
        (dotimes (i 8) (setf (gfx-ref pg attachment i read) 0))
        (setf (gfx-ref pg color-target count) n
              (gfx-ref pg depth-attachment view) (host-vkp-image-view depth)
              (gfx-ref pg depth-target format) (pr-pclear-dfmt p)
              (gfx-ref pg depth-target stencil-format) (pr-pclear-sfmt p)
              (gfx-ref pg pass x) 0 (gfx-ref pg pass y) 0
              (gfx-ref pg pass width) (pr-pclear-w p) (gfx-ref pg pass height) (pr-pclear-h p)
              (gfx-ref pg pass layers) (pr-pclear-layers p))
        (dotimes (i 8)
          (setf (gfx-ref pg attachment i view) (host-vkp-image-view (aref (pr-pclear-color p) i))))
        (let ((gfx pg))
          (vk-emit-begin-rendering-ops *present-arena* (pr-cb p) gfx cmask dload sload
                                       (pr-pclear-rgba p) (pr-pclear-dval p) (pr-pclear-sval p)))
        (vka-reset *present-arena*)
        (vk-emit-end-rendering *present-arena* (pr-cb p))
        (setf (pr-pp-clears-folded p) (+ (pr-pp-clears-folded p) 1))
        (if (= emit-barrier 1)
            (when (/= dom 0)
              (host-vkp-pass-barrier-domains dom)
              (setf (pr-pp-barriers-surgical p) (+ (pr-pp-barriers-surgical p) 1)))
            (setf (pr-pp-barriers-elided p) (+ (pr-pp-barriers-elided p) 1))))))
  nil)

(defun present-end-pass-raw (p emit-barrier)
  "end an open dynamic rendering; emit a passplan surgical barrier when EMIT-BARRIER is 1"
  (declare (type present p) (type u1 emit-barrier))
  (when (= (pr-pass-open p) 1)
    (let* ((has-color (if (or (/= (aref (pr-pass-color p) 0) 0) (/= (aref (pr-pass-color p) 1) 0)
                              (/= (aref (pr-pass-color p) 2) 0) (/= (aref (pr-pass-color p) 3) 0)
                              (/= (aref (pr-pass-color p) 4) 0) (/= (aref (pr-pass-color p) 5) 0)
                              (/= (aref (pr-pass-color p) 6) 0) (/= (aref (pr-pass-color p) 7) 0))
                          1 0))
           (has-depth (if (/= (pr-pass-depth p) 0) 1 0))
           (dom (present-pass-barrier-mask has-color has-depth)))
      (declare (type u1 has-color has-depth) (type u32 dom))
      (vk-emit-end-rendering *present-arena* (pr-cb p))
      (if (= emit-barrier 1)
          (when (/= dom 0)
            (host-vkp-pass-barrier-domains dom)
            (setf (pr-pp-barriers-surgical p) (+ (pr-pp-barriers-surgical p) 1)))
          (setf (pr-pp-barriers-elided p) (+ (pr-pp-barriers-elided p) 1)))
      (setf (pr-pass-open p) 0 (pr-pass-cached p) 0 (pr-kept-valid p) 0
            (pr-pass-serial p) (+ (pr-pass-serial p) 1))
      (present-rt-tmemo-invalidate)))
  nil)

(defun present-end-pass (p)
  (declare (type present p))
  (present-materialize-clears p 1)
  (present-end-pass-raw p 1)
  nil)

;;; ---- Persistent device-local GPU buffer cache hooks (pbufcache.lisp -> vulkan/present.c) ----

(defun present-pbuf-supported-p ()
  (if (= (pr-open *present*) 1) (host-vkp-pbuf-supported-p) 0))

(defun present-pbuf-alloc (bytes)
  (declare (type u32 bytes))
  (if (= (pr-open *present*) 1) (host-vkp-pbuf-alloc bytes) 0))

(defun present-pbuf-free (handle)
  (declare (type u64 handle))
  (when (and (= (pr-open *present*) 1) (/= handle 0))
    (host-vkp-pbuf-free handle))
  nil)

(defun present-pbuf-patch (handle dst-off upload-off bytes)
  (declare (type u64 handle) (type u32 dst-off upload-off bytes))
  (let ((p *present*))
    (when (or (= (pr-open p) 0) (= (pr-cb p) 0) (= handle 0) (= bytes 0))
      (return-from present-pbuf-patch 0))
    (when (= (pr-pass-open p) 1)
      (present-end-pass p))
    (host-vkp-pbuf-patch handle dst-off upload-off bytes)))

(defun present-surface-vk-format (code)
  "the VkFormat of the image a surface format CODE (colour or depth) becomes, 0 for none"
  (declare (type u32 code))
  (let ((c (vk-format-of code :color)))
    (if (/= c 0) c (vk-format-of code :depth))))

(defun present-image-attach (image read)
  "IMAGE is about to be an attachment again: one its draws read in place when READ (GENERAL), else in
   its attachment layout"
  (declare (type u32 image) (type u1 read))
  (let ((p *present*))
    (unless (= image 0)
      (host-vkp-image-use image (if (= read 1) 5 0))
      (when (< image (present-max-images)) (setf (aref (pr-sampled p) image) 0))))
  nil)

;; A draw that reads its pixel's colour needs (gs attachment 0 read): the attachment's layout in the pass.
;; Only vkCmdBeginRendering sets it (the vk planner's plan: a pass restart), so a rendering open without it
;; ends and begins again; one open with it serves every draw. Checked when the kit is built.
(defmacro present-read-restarts ()
  (let* ((isa.vk:*vk-cost-hook* (or isa.vk:*vk-cost-hook* (isa.vk:vk-cost-hook-from-model)))
         (plan (isa.vk:vk-state-change-plan '((attachment read)))))
    (unless (eq (getf plan :pass) :restart)
      (error "present-pass: (attachment read) is no longer a pass restart: ~S" plan))
    1))

(defun present-no-format (p width height format)
  "say, once for each surface format, that a WIDTH x HEIGHT target of surface format FORMAT
   has no Vulkan format; for a depth format, which depth/stencil formats the device has"
  (declare (type present p) (type u32 width height format))
  (when (and (= (present-note-no-format p width height format "Vulkan") 1)
             (= (present-surface-depth-p format) 1))
    ;; on the error stream: it is the device's, and the GPU tests compare the output
    (host-vkp-say-depth-formats))
  nil)

(declaim (notinline present-pick-depth))
(defmacro define-present-depth-pick ()
  "PRESENT-PICK-DEPTH: for each \"one of\" group of depth formats (*VK-SPEC-ONE-OF*) a guest
   depth format was planned on (a spec build), the first format the device attaches"
  (let ((groups (loop for grp in *vk-spec-one-of* for gi from 0
                      when (some (lambda (g) (let ((a (vk-depth-alternatives g))) (and a (= (car a) gi))))
                                 (isa.vk::vk-guest-formats :depth))
                        collect (cons gi grp))))
    `(defun present-pick-depth ()
       "each \"one of\" group's format the device has, in *VK-DEPTH-PICK* and *VK-DEPTH-HAS*, said on the error stream
        (the device's: the GPU tests compare the output)"
       ,@(loop for (gi . names) in groups
               collect `(progn
                          (setf (aref *vk-depth-has* ,gi)
                                (logior ,@(loop for n in names for ai from 0
                                                collect `(if (logbitp 0 (host-vkp-format-features ,(isa.vk::vk-find-value n nil)))
                                                             ,(ash 1 ai) 0)))
                                (aref *vk-depth-pick* ,gi)
                                (cond ,@(loop for n in names for ai from 0
                                              collect `((logbitp ,ai (aref *vk-depth-has* ,gi)) ,ai))
                                      (t #xFF)))
                          (case (aref *vk-depth-pick* ,gi)
                            ,@(loop for n in names for ai from 0
                                    collect `(,ai (host-vkp-say
                                                   ,(format nil "present: depth attachments: ~A, the first the device has of the spec's \"one of\" (~{~A~^, ~})" n names))))
                            (otherwise (host-vkp-say
                                        ,(format nil "present: the device attaches none of ~{~A~^, ~} (the spec's \"one of\"): a depth surface planned on them is not made" names))))))
       nil)))
(define-present-depth-pick)

(declaim (type u8 *present-format-verbose*))
(defparameter *present-format-verbose* 0
  "when non-zero, PRESENT-PICK-FORMATS logs optional format choices via HOST-VKP-SAY")

(defmacro define-present-format-pick ()
  "PRESENT-PICK-FORMATS: in a dynamic build, each optional host format (BC, ASTC LDR, ETC2/EAC) a guest
   texture format has a native plan on, 1 in *VK-FORMAT-ON* when the run's device samples it and copies
   into it and no driver table line turns it or its compression feature off; then VK-FORMAT-OF takes the
   native plan, else the decode plan. Nothing in a baked build"
  (let ((used (remove-duplicates
               (loop for g in (isa.vk::vk-guest-formats :texture)
                     for o = (vk-optional-plan g :texture)
                     when o collect (getf o :host))))
        (hosts (vk-optional-hosts)))
    `(defun present-pick-formats ()
       "the optional formats the device has, in *VK-FORMAT-ON*, said on the error stream when verbose"
       ,@(loop for h in hosts for i from 0
               for fkey = (getf (tf-props h) :feature-key)
               when (member h used)
                 collect `(progn
                            (setf (aref *vk-format-on* ,i)
                                  (if (and (= (logand (host-vkp-format-features ,(tf-code h)) 20) 20)
                                           (= (host-vkp-key-off ,(string (tf-name h))) 0)
                                           ,@(when fkey `((= (host-vkp-key-off ,fkey) 0))))
                                      1 0))
                            (when (/= *present-format-verbose* 0)
                              (host-vkp-say (if (= (aref *vk-format-on* ,i) 1)
                                                ,(format nil "present: ~A: the device's, sampled natively" (tf-name h))
                                                ,(format nil "present: ~A: not on the device, decoded on the GPU" (tf-name h)))))))
       nil)))
(define-present-format-pick)

(declaim (notinline present-rtcache-evicted present-target-evicted))

(defun present-rtcache-evicted (slot)
  "Called before *RTCACHE* slot SLOT is cleared or evicted. A machine may define it again."
  (declare (type (unsigned-byte 32) slot) (ignore slot))
  nil)

(defun present-target-evicted (p slot address)
  "Called before an LRU-evicted *RTCACHE* slot SLOT (being displaced by ADDRESS) is cleared and freed.
   A machine may define it again to write back dirty GPU render targets to guest RAM."
  (declare (type present p) (type (unsigned-byte 32) slot) (type (unsigned-byte 64) address)
           (ignore p address))
  (present-rtcache-evicted slot)
  nil)

(defun present-target-image-gone (p image)
  "IMAGE, a target's, is about to be freed: the pass has it no more, and what gets its number is not in the layout that
   a texture is read in"
  (declare (type present p) (type u32 image))
  (dotimes (k 8)
    (when (= (aref (pr-pass-color p) k) image) (setf (aref (pr-pass-color p) k) 0))
    (when (= (aref (pr-want-color p) k) image) (setf (aref (pr-want-color p) k) 0)))
  (when (= (pr-pass-depth p) image) (setf (pr-pass-depth p) 0))
  (when (< image (present-max-images)) (setf (aref (pr-sampled p) image) 0))
  nil)

(defun present-target-layers-swap (p address width height format layers keep-img)
  "the image of the surface at ADDRESS with at least LAYERS array layers -> (values image deferred-old).
   Allocates the new image before releasing any replaced image; when KEEP-IMG is non-zero, never reuses
   or evicts KEEP-IMG's slot (returning (values 0 0) if the table is full and KEEP-IMG is the oldest victim)
   so KEEP-IMG stays live and intact in its slot until the caller decides whether to drop it."
  (declare (type present p) (type u64 address) (type u32 width height format layers keep-img))
  (let* ((need (max 1 layers))
         (slot (present-target-find-slot p address width height format))
         (same-desc (if (>= slot 0) 1 0))
         (vkfmt (present-surface-vk-format format)))
    (declare (type u32 need vkfmt) (type s32 slot) (type u1 same-desc))
    (when (and (>= slot 0) (>= (aref (pr-target-layers p) slot) need))
      (present-target-used p slot)
      (return-from present-target-layers-swap (values (aref (pr-target-image p) slot) 0)))
    (when (= vkfmt 0)
      (present-no-format p width height format)
      (return-from present-target-layers-swap (values 0 0)))
    ;; a new image's layout moves in the frame's commands: not inside a rendering; materialize deferred clears first
    (present-end-pass p)
    ;; Reuse an existing non-attached slot at the same guest ADDRESS when dims/format changed
    ;; (matching DX12 rtcache-pick-slot so transient RT pool reuse never leaks duplicate slots),
    ;; unless KEEP-IMG protects that slot from being overwritten.
    (when (< slot 0)
      (let ((at (present-target-at p address)))
        (declare (type u32 at))
        (when (/= at 0)
          (let* ((cand (1- at))
                 (cimg (aref (pr-target-image p) cand))
                 (busy (if (and (/= keep-img 0)
                                (or (= cimg keep-img) (= (aref (pr-target-new p) cand) 1)))
                           1 0)))
            (declare (type u32 cand cimg) (type u1 busy))
            (dotimes (k 8)
              (when (or (= (aref (pr-want-color p) k) cimg)
                        (and (= (pr-pclear-valid p) 1) (= (aref (pr-pclear-color p) k) cimg)))
                (setq busy 1)))
            (when (or (and (= (pr-pass-open p) 1) (= (pr-pass-depth p) cimg))
                      (and (= (pr-pclear-valid p) 1) (= (pr-pclear-depth p) cimg)))
              (setq busy 1))
            (when (= busy 0)
              (setq slot cand))))))
    ;; Refuse allocation if the table is full and storing would evict KEEP-IMG.
    (when (and (< slot 0) (/= keep-img 0)
               (>= (pr-target-count p) (present-targets))
               (= (aref (pr-target-image p) (present-target-oldest p)) keep-img))
      (return-from present-target-layers-swap (values 0 0)))
    (let ((image (if (<= need 1)
                     (host-vkp-image width height vkfmt)
                     (host-vkp-image-layers width height vkfmt need)))
          (deferred 0))
      (declare (type u32 image deferred))
      (when (= image 0)
        (return-from present-target-layers-swap (values 0 0)))
      (if (>= slot 0)
          (let ((old (aref (pr-target-image p) slot)))
            (declare (type u32 old))
            (present-target-image-gone p old)
            (setf (pr-pass-cached p) 0)
            (unless (= old 0)
              (present-target-img-ht-remove p slot old)
              (setf (aref (pr-target-image p) slot) 0)
              (present-vkcache-invalidate-rt p old)
              (let ((rs (rtcache-slot-of old)))
                (declare (type u32 rs))
                (when (< rs (+rtcache-entries+))
                  (present-rtcache-evicted rs)
                  (rtcache-clear-slot *rtcache* rs)))
              (when (= same-desc 1)
                (setf (pr-target-relayered p) (wrap 32 (+ (pr-target-relayered p) 1))))
              (if (and (/= keep-img 0) (= old keep-img))
                  (setq deferred old)
                  (host-vkp-image-free old)))
            (setf (aref (pr-target-image p) slot) image
                  (aref (pr-target-width p) slot) width
                  (aref (pr-target-height p) slot) height
                  (aref (pr-target-format p) slot) format
                  (aref (pr-target-layers p) slot) need)
            (when (= same-desc 0)
              (setf (aref (pr-target-new p) slot) 0
                    (aref (pr-target-pitch p) slot) 0))
            (present-target-used p slot)
            (present-target-img-ht-insert p slot image))
          (let ((evicted (present-target-store p address width height format image need)))
            (declare (type u32 evicted))
            (unless (= evicted 0)
              (present-vkcache-invalidate-rt p evicted)
              (let ((had-cb (if (/= (pr-cb p) 0) 1 0))
                    (rs (rtcache-slot-of evicted)))
                (declare (type u1 had-cb) (type u32 rs))
                (when (< rs (+rtcache-entries+))
                  (present-target-evicted p rs address)
                  (rtcache-clear-slot *rtcache* rs))
                (setf (pr-pass-cached p) 0)
                (present-target-image-gone p evicted)
                (if (and (/= keep-img 0) (= evicted keep-img))
                    (setq deferred evicted)
                    (host-vkp-image-free evicted))
                ;; If present-target-evicted flushed the active frame (setting pr-cb = 0),
                ;; re-open a fresh frame so callers (present-pass, present-try-defer-clear,
                ;; present-clear, present-prepare-targets) never see a null command buffer.
                (when (and (= had-cb 1) (= (pr-cb p) 0))
                  (present-frame p))))))
      (values image deferred))))

(defun present-target-layers (p address width height format layers)
  "the image of the surface at ADDRESS with at least LAYERS array layers -> its number, 0 when it cannot be made"
  (declare (type present p) (type u64 address) (type u32 width height format layers))
  (multiple-value-bind (image old) (present-target-layers-swap p address width height format layers 0)
    (declare (type u32 image old) (ignore old))
    image))

(defun present-target (p address width height format)
  "the image of the surface at ADDRESS, of surface format FORMAT (a guest format code) -> its
   number, 0 when it cannot be made"
  (declare (type present p) (type u64 address) (type u32 width height format))
  (present-target-layers p address width height format 1))

(defun present-ensure-color-target (p address width height guest-fmt layout pitch tile-mode span)
  "Ensure a colour render target exists in P and *RTCACHE* for (ADDRESS, WIDTH, HEIGHT, GUEST-FMT) -> image or 0."
  (declare (type present p) (type u64 address span) (type u32 width height guest-fmt layout pitch tile-mode))
  (when (or (= (pr-open p) 0) (= address 0) (= width 0) (= height 0)
            (> width 16384) (> height 16384) (= guest-fmt 0) (= span 0))
    (return-from present-ensure-color-target 0))
  (let ((vkf (vk-format-of guest-fmt :color)))
    (declare (type u32 vkf))
    (when (= vkf 0)
      (return-from present-ensure-color-target 0))
    (let ((img (present-target p address width height guest-fmt)))
      (declare (type u32 img))
      (when (= img 0)
        (return-from present-ensure-color-target 0))
      (let* ((rc *rtcache*)
             (slot (rtcache-slot-of img))
             (lay (wrap 8 layout))
             (tile (wrap 8 tile-mode)))
        (declare (type u32 slot) (type u8 lay tile))
        (if (and (< slot (+rtcache-entries+))
                 (= (aref (rtc-address rc) slot) address)
                 (= (aref (rtc-width rc) slot) width)
                 (= (aref (rtc-height rc) slot) height)
                 (= (aref (rtc-host-fmt rc) slot) vkf))
            (rtcache-record slot img 0 address width height vkf guest-fmt lay pitch tile span 0)
            (progn
              (when (< slot (+rtcache-entries+))
                (present-rtcache-evicted slot)
                (rtcache-clear-slot rc slot))
              (let ((pick (rtcache-pick-slot address)))
                (declare (type u32 pick))
                (when (/= (aref (rtc-image rc) pick) 0)
                  (let ((had-cb (if (/= (pr-cb p) 0) 1 0)))
                    (declare (type u1 had-cb))
                    (present-target-evicted p pick address)
                    (when (and (= had-cb 1) (= (pr-cb p) 0))
                      (present-frame p))))
                (rtcache-record pick img 1 address width height vkf guest-fmt lay pitch tile span 0)))))
      img)))

(defun present-ensure-depth-target (p address width height guest-fmt layout pitch tile-mode span)
  "Ensure a depth render target exists in P and *RTCACHE* for (ADDRESS, WIDTH, HEIGHT, GUEST-FMT) -> image or 0."
  (declare (type present p) (type u64 address span) (type u32 width height guest-fmt layout pitch tile-mode))
  (when (or (= (pr-open p) 0) (= address 0) (= width 0) (= height 0)
            (> width 16384) (> height 16384) (= guest-fmt 0) (= span 0))
    (return-from present-ensure-depth-target 0))
  (let ((vkf (vk-format-of guest-fmt :depth)))
    (declare (type u32 vkf))
    (when (= vkf 0)
      (return-from present-ensure-depth-target 0))
    (let ((img (present-target p address width height guest-fmt)))
      (declare (type u32 img))
      (when (= img 0)
        (return-from present-ensure-depth-target 0))
      (let* ((rc *rtcache*)
             (slot (rtcache-slot-of img))
             (lay (wrap 8 layout))
             (tile (wrap 8 tile-mode)))
        (declare (type u32 slot) (type u8 lay tile))
        (if (and (< slot (+rtcache-entries+))
                 (= (aref (rtc-address rc) slot) address)
                 (= (aref (rtc-width rc) slot) width)
                 (= (aref (rtc-height rc) slot) height)
                 (= (aref (rtc-host-fmt rc) slot) vkf))
            (rtcache-record slot img 0 address width height vkf guest-fmt lay pitch tile span 1)
            (progn
              (when (< slot (+rtcache-entries+))
                (present-rtcache-evicted slot)
                (rtcache-clear-slot rc slot))
              (let ((pick (rtcache-pick-slot address)))
                (declare (type u32 pick))
                (when (/= (aref (rtc-image rc) pick) 0)
                  (let ((had-cb (if (/= (pr-cb p) 0) 1 0)))
                    (declare (type u1 had-cb))
                    (present-target-evicted p pick address)
                    (when (and (= had-cb 1) (= (pr-cb p) 0))
                      (present-frame p))))
                (rtcache-record pick img 1 address width height vkf guest-fmt lay pitch tile span 1)))))
      img)))

(defun present-target-drop (p i)
  "the target in slot I freed (the device frees it once the frame's commands are done), and the last one put in its slot"
  (declare (type present p) (type u32 i))
  (let ((image (aref (pr-target-image p) i)))
    (declare (type u32 image))
    (present-end-pass p)
    (present-target-image-gone p image)
    (unless (= image 0)
      (present-vkcache-invalidate-rt p image)
      (let ((rs (rtcache-slot-of image)))
        (declare (type u32 rs))
        (when (< rs (+rtcache-entries+))
          (present-rtcache-evicted rs)
          (rtcache-clear-slot *rtcache* rs)))
      (host-vkp-image-free image))
    (present-target-table-drop-slot p i))
  nil)

(defun present-target-drop-image (p image)
  "Drop the render target slot holding IMAGE (if still resident in P's target table) and defer-free IMAGE."
  (declare (type present p) (type u32 image))
  (unless (= image 0)
    (do-present-ht-probe (i (pr-target-img-ht p) (present-target-hash-bucket image)
                          (present-target-ht-cap) (present-target-ht-mask) (present-targets))
      (when (= (aref (pr-target-image p) i) image)
        (present-target-drop p i)
        (return))))
  nil)

(defun present-target-forget (p address)
  "the targets at ADDRESS freed (the device frees them once the frame's commands are done), their
   slots given to the others; a pair forgets its views of them first (PAIR-FORGET-VIEWS)"
  (declare (type present p) (type u64 address))
  (let ((i 0))
    (declare (type u32 i))
    (loop
      (when (>= i (pr-target-count p)) (return))
      (if (/= (aref (pr-target-address p) i) address)
          (setq i (1+ i))
          (progn (present-target-drop p i)
                 (setf (pr-target-forgotten p) (wrap 32 (+ (pr-target-forgotten p) 1)))))))
  nil)

(defun present-target-drop-unattached (p image)
  "Drop unattached cached render target IMAGE from P's target table without ending the active render pass."
  (declare (type present p) (type u32 image))
  (when (= image 0) (return-from present-target-drop-unattached nil))
  (dotimes (k 8)
    (when (= (aref (pr-pass-color p) k) image)
      (return-from present-target-drop-unattached nil)))
  (when (= (pr-pass-depth p) image)
    (return-from present-target-drop-unattached nil))
  (let ((i 0))
    (declare (type u32 i))
    (loop
      (when (>= i (pr-target-count p)) (return))
      (if (/= (aref (pr-target-image p) i) image)
          (setq i (1+ i))
          (progn
            (dotimes (k 8)
              (when (= (aref (pr-want-color p) k) image) (setf (aref (pr-want-color p) k) 0)))
            (when (< image (present-max-images)) (setf (aref (pr-sampled p) image) 0))
            (present-vkcache-invalidate-rt p image)
            (present-tex-views-drop p image)
            (host-vkp-image-free image)
            (setf (pr-target-forgotten p) (wrap 32 (+ (pr-target-forgotten p) 1)))
            (present-target-table-drop-slot p i)
            (return)))))
  nil)

(defun present-vk-evict-covered (p g img)
  "Evict unattached cached RTs provably overwritten by cleared single-slice RT IMG and drop their pr-target entries."
  (declare (type present p) (type gfx g) (type u32 img))
  (let* ((slot (rtcache-slot-of img))
         (bpp (if (< slot (+rtcache-entries+))
                  (let ((gfmt (aref (rtc-guest-fmt *rtcache*) slot))
                        (dp (aref (rtc-depth-p *rtcache*) slot)))
                    (declare (type u32 gfmt) (type u8 dp))
                    (if (= dp 1) (vk-format-host-bytes gfmt :depth) (vk-format-host-bytes gfmt :color)))
                  0))
         (n (rtcache-evict-covered g img 0 bpp)))
    (declare (type u32 slot bpp n))
    (when (> n 0)
      (present-tmemo-invalidate)
      (dotimes (k (min n 512))
        (present-rtcache-evicted (aref *rtcache-evict-slots* k))
        (present-target-drop-unattached p (aref *rtcache-evict-imgs* k)))))
  nil)

(defun present-slot-writes-p (g i)
  "1 when colour slot I has write-enable and a non-zero write-mask"
  (declare (type gfx g) (type u32 i))
  (if (and (/= (gfx-ref g blend i write-enable) 0)
           (/= (logand (gfx-ref g blend i write-mask) #xF) 0))
      1 0))

(declaim (type u1 *present-targets-cut-said*))
(defvar *present-targets-cut-said* 0)

(declaim (type u1 *present-depth-clip-control-said*)
         (type u64 *present-depth-clip-control-dropped*))
(defvar *present-depth-clip-control-said* 0)
(defvar *present-depth-clip-control-dropped* 0)

(defun present-note-depth-clip-control (g)
  "count and say once when G asks for z in [-w, w] (depth-negative-one) on a device without VK_EXT_depth_clip_control"
  (declare (type gfx g))
  (when (and (= (gfx-ref g raster depth-negative-one) 1)
             (= (vk-on "VK_EXT_depth_clip_control") 0))
    (setq *present-depth-clip-control-dropped* (+ *present-depth-clip-control-dropped* 1))
    (when (= *present-depth-clip-control-said* 0)
      (setq *present-depth-clip-control-said* 1)
      (host-write-string "present: a pipeline asks for z in [-w, w] (depth-negative-one), and this device has no VK_EXT_depth_clip_control: vertices with z in [-w, 0) will clip (further drops counted)")
      (host-newline)))
  nil)

(defun present-note-targets-cut (g)
  "say once that the state G writes a colour target past the host limit: it stays undrawn"
  (declare (type gfx g))
  (let ((lim (present-max-color-targets)))
    (declare (type u32 lim))
    (when (and (= *present-targets-cut-said* 0) (< lim 8))
      (loop for i of-type u32 from lim below (min 8 (gfx-ref g color-target count)) do
        (when (and (/= (gfx-ref g attachment i address) 0) (/= (gfx-ref g color-target i format) 0)
                   (= (present-slot-writes-p g i) 1))
          (setq *present-targets-cut-said* 1)
          (host-write-string "present: a draw has ") (host-write-udec (gfx-ref g color-target count))
          (host-write-string " colour targets, and this host draws the first ") (host-write-udec lim)
          (host-write-string ": target ") (host-write-udec i)
          (host-write-string " and those after it stay undrawn")
          (host-newline)
          (return)))))
  nil)

(defun present-writes-mask (g n)
  "bit I: G writes its colour slot I, of the first N"
  (declare (type gfx g) (type u32 n))
  (let ((mask 0))
    (declare (type u8 mask))
    (dotimes (i n mask)
      (when (= (present-slot-writes-p g i) 1) (setq mask (logior mask (ash 1 i)))))))

(defun present-depth-used-p (g clear)
  "1 when the draw of G reads or writes its depth surface, or, with CLEAR, its clear does"
  (declare (type gfx g) (type u1 clear))
  (if (if (= clear 1)
          (/= (logand (gfx-ref g clear aspects) 6) 0)
          (or (/= (gfx-ref g depth test) 0) (/= (gfx-ref g stencil test) 0) (/= (gfx-ref g depth bounds-test) 0)))
      1 0))

(defun present-color-used-p (g i clear)
  "1 when the draw of G writes its colour slot I, or, with CLEAR, its clear is that slot's"
  (declare (type gfx g) (type u32 i) (type u1 clear))
  (if (or (= (present-slot-writes-p g i) 1)
          (and (= clear 1) (logbitp 0 (gfx-ref g clear aspects)) (= (gfx-ref g clear attachment) i)))
      1 0))

;; A state names surfaces that its draw does not touch: a colour pass without a depth test leaves the depth surface of
;; the pass before it, or none was ever set and its address is where the memory begins. No image is made for one: it
;; would be as large as the pass, another for each size, and put out a target that somebody still reads. One that is
;; there stays attached, so that draws with and without a depth test share a pass. A draw that touches none of its
;; surfaces gets them all, as its samples may be counted.
;; CLEAR says what a pass is opened for: 0 a draw, 1 the state's clear, and this a caller that clears or fills a surface
;; of the state by its own hand, whatever the state's draw touches
(defconstant +present-pass-whole+ 2)

(defun present-depth-address (p g n w h clear)
  "the address of G's depth surface when its pass is to have it, else 0"
  (declare (type present p) (type gfx g) (type u32 n w h) (type u8 clear))
  (let ((address (gfx-ref g depth-attachment address)) (format (gfx-ref g depth-target format)))
    (declare (type u64 address) (type u32 format))
    (cond ((= (present-depth-aliased-p g n address) 1) 0)
          ((or (= address 0) (= format 0) (= clear +present-pass-whole+) (= (present-depth-used-p g clear) 1)) address)
          ((and (= (pr-pass-open p) 1) (= (pr-pass-cached p) 1) (= (pr-pass-daddr p) address)
                (= (pr-pass-dfmt p) format) (= (pr-pass-width p) w) (= (pr-pass-height p) h))
           address)
          ((and (= clear 0) (= (present-writes-mask g n) 0)) address)
          ((>= (present-target-find-slot p address w h format) 0) address)
          (t 0))))

(defun present-color-wanted-p (p g i w h clear idle)
  "1 when the pass is to have G's colour slot I. IDLE: G touches none of its surfaces"
  (declare (type present p) (type gfx g) (type u32 i w h) (type u8 clear) (type u1 idle))
  (if (or (= clear +present-pass-whole+) (= (present-color-used-p g i clear) 1) (= idle 1)
          (>= (present-target-find-slot p (gfx-ref g attachment i address) w h (gfx-ref g color-target i format)) 0))
      1 0))

(defun present-idle-p (g n clear)
  (declare (type gfx g) (type u32 n) (type u8 clear))
  (if (and (= clear 0) (= (present-writes-mask g n) 0) (= (present-depth-used-p g 0) 0)) 1 0))

(defun present-pass-extent (g)
  "Render area width, height, and layer count of G clamped to VkPhysicalDeviceLimits -> (values w h layers)."
  (declare (type gfx g))
  (values (min (gfx-pass-right g) (max 1 (wrap 32 (isa.vk:vk-limit-rt isa.vk::max-framebuffer-width))))
          (min (gfx-pass-bottom g) (max 1 (wrap 32 (isa.vk:vk-limit-rt isa.vk::max-framebuffer-height))))
          (min (max 1 (gfx-ref g pass layers))
               (max 1 (wrap 32 (isa.vk:vk-limit-rt isa.vk::max-framebuffer-layers))))))

(defun present-prepare-targets (p g)
  "Pre-resolve active color and depth render targets of G before draw preparation and uniform/descriptor
   staging so any LRU eviction writeback flush completes beforehand and pr-target-* is up to date."
  (declare (type present p) (type gfx g))
  (multiple-value-bind (w h layers) (present-pass-extent g)
    (let* ((n (min (present-max-color-targets) (gfx-ref g color-target count)))
           (daddr (present-depth-address p g n w h 0))
           (dfmt (if (= daddr 0) 0 (gfx-ref g depth-target format)))
           (wmask (present-writes-mask g n)) (idle (present-idle-p g n 0)))
      (declare (type u32 n w h layers dfmt) (type u64 daddr) (type u8 wmask) (type u1 idle))
      (when (or (= w 0) (= h 0))
        (return-from present-prepare-targets nil))
      ;; Fast path: already open on the exact same cached target set -> nothing to allocate/evict.
      (when (and (= (pr-pass-open p) 1) (= (pr-pass-cached p) 1)
                 (= n (pr-pass-count p)) (= w (pr-pass-width p)) (= h (pr-pass-height p))
                 (= layers (pr-pass-layers p))
                 (= wmask (pr-pass-wmask p))
                 (= (pr-pass-daddr p) daddr)
                 (= (pr-pass-dfmt p) dfmt))
        (let ((ok 1))
          (declare (type u1 ok))
          (dotimes (i n)
            (unless (and (= (aref (pr-pass-caddr p) i) (gfx-ref g attachment i address))
                         (= (aref (pr-pass-cfmt p) i) (gfx-ref g color-target i format)))
              (setq ok 0)))
          (when (= ok 1)
            (return-from present-prepare-targets nil))))
      (let ((want (pr-want-color p)))
        (dotimes (i 8) (setf (aref want i) 0))
        (dotimes (i n)
          (let ((address (gfx-ref g attachment i address))
                (format (gfx-ref g color-target i format))
                (writes (present-slot-writes-p g i))
                (dup 0))
            (declare (type u64 address) (type u32 format) (type u1 writes dup))
            (unless (or (= address 0) (= format 0))
              ;; Mirror present-pass's dup skip check so non-writing MRT slots aliasing another slot
              ;; do not allocate bogus extra targets or trigger spurious evictions.
              (when (= writes 0)
                (dotimes (k n)
                  (when (and (/= k i)
                             (= (gfx-ref g attachment k address) address)
                             (/= (gfx-ref g color-target k format) 0)
                             (or (= (present-slot-writes-p g k) 1) (< k i)))
                    (setq dup 1))))
              (when (and (= dup 0) (= (present-color-wanted-p p g i w h 0 idle) 1))
                (setf (aref want i) (present-target-layers p address w h format layers)))))))
      (unless (or (= daddr 0) (= dfmt 0))
        (present-target-layers p daddr w h dfmt layers))))
  nil)

(declaim (type u8 *present-win-written*))
(defparameter *present-win-written* 0)

(defun present-attachmentless-ok-p (p g clear)
  "Non-nil when an attachmentless dynamic rendering pass for G is permitted (non-clear draw with shader/query side effects)."
  (declare (type present p) (type gfx g) (type u8 clear))
  (and (= clear 0)
       (or (/= (gfx-ref g stream-out enable) 0)
           (/= *present-frag-sto-mask* 0)
           (/= *present-win-written* 0)
           (> (pr-zpass-count p) 0))))

(defun present-pass (p g &optional (clear 0))
  "the rendering to the colour and depth targets of the state G, open -> 1, or 0 when there is nothing to render to.
   CLEAR: 0 for G's draw, 1 for its clear, +PRESENT-PASS-WHOLE+ for every surface that G names"
  (declare (type present p) (type gfx g) (type u8 clear))
  (multiple-value-bind (w h layers) (present-pass-extent g)
    (let* ((pg *present-gfx*) (want (pr-want-color p))
           (n (min (present-max-color-targets) (gfx-ref g color-target count)))
           (daddr (present-depth-address p g n w h clear))
           (dfmt (if (= daddr 0) 0 (gfx-ref g depth-target format)))
           (wmask (present-writes-mask g n)) (idle (present-idle-p g n clear)) (depth 0) (any 0) (same 1))
      (declare (type u32 w h layers dfmt depth) (type u64 daddr) (type u8 wmask) (type u1 idle any same))
      (when (or (= w 0) (= h 0))
        (return-from present-pass 0))
      (when (and (= (pr-pass-open p) 1) (= (pr-pass-cached p) 1)
                 (= n (pr-pass-count p)) (= w (pr-pass-width p)) (= h (pr-pass-height p))
                 (= layers (pr-pass-layers p))
                 (= wmask (pr-pass-wmask p))
                 (or (= (pr-want-read p) 0) (= (pr-pass-read p) 1) (= (present-read-restarts) 0))
                 (= (pr-pass-daddr p) daddr)
                 (= (pr-pass-dfmt p) dfmt)
                 (or (/= (pr-pass-count p) 0) (/= (pr-pass-depth p) 0)
                     (present-attachmentless-ok-p p g clear)))
        ;; a clear's colour slot may have been left out of the pass, as no draw wrote it
        (let ((ok (if (and (= clear 1) (logbitp 0 (gfx-ref g clear aspects)) (< (gfx-ref g clear attachment) n)
                           (= (aref (pr-pass-color p) (gfx-ref g clear attachment)) 0))
                      0 1)))
          (declare (type u1 ok))
          (dotimes (i n)
            (unless (and (= (aref (pr-pass-caddr p) i) (gfx-ref g attachment i address))
                         (= (aref (pr-pass-cfmt p) i) (gfx-ref g color-target i format))
                         (not (and (= clear +present-pass-whole+) (= (aref (pr-pass-color p) i) 0)
                                   (/= (gfx-ref g attachment i address) 0) (/= (gfx-ref g color-target i format) 0))))
              (setq ok 0)))
          (when (= ok 1)
            (setf (gfx-ref pg color-target count) n
                  (pr-pass-hits p) (+ (pr-pass-hits p) 1))
            (return-from present-pass 1))))
      (dotimes (i 8)
        (setf (aref want i) 0)
        (when (< i n)
          (let ((address (gfx-ref g attachment i address)) (format (gfx-ref g color-target i format))
                (writes (present-slot-writes-p g i)) (dup 0))
            (declare (type u64 address) (type u32 format) (type u1 writes dup))
            (unless (or (= address 0) (= format 0))
              (when (= writes 0)
                (dotimes (k n)
                  (when (and (/= k i)
                             (= (gfx-ref g attachment k address) address)
                             (/= (gfx-ref g color-target k format) 0)
                             (or (= (present-slot-writes-p g k) 1) (< k i)))
                    (setq dup 1))))
              (when (and (= dup 0) (= (present-color-wanted-p p g i w h clear idle) 1))
                (setf (aref want i) (present-target-layers p address w h format layers))
                (unless (= (aref want i) 0) (setq any 1)))))))
      (unless (or (= daddr 0) (= dfmt 0))
        (setq depth (present-target-layers p daddr w h dfmt layers))
        (unless (= depth 0) (setq any 1)))
      (when (= (pr-cb p) 0)
        (present-frame p))
      (when (= (pr-cb p) 0)
        (return-from present-pass 0))
      (dotimes (i 8)
        (let ((img (aref want i)) (bad 0))
          (declare (type u32 img) (type u1 bad))
          (when (/= img 0)
            (when (= (host-vkp-image-view img) 0) (setq bad 1))
            (when (and (= bad 0) (= (present-slot-writes-p g i) 0))
              (dotimes (k 8)
                (when (and (/= k i) (= (aref want k) img)
                           (or (= (present-slot-writes-p g k) 1) (< k i)))
                  (setq bad 1))))
            (when (/= bad 0) (setf (aref want i) 0)))))
      (when (> (gfx-ref g color-target count) (present-max-color-targets)) (present-note-targets-cut g))
      (setq any (if (/= depth 0) 1 0))
      (dotimes (i 8) (unless (= (aref want i) 0) (setq any 1)))
      (when (= any 0)
        (unless (present-attachmentless-ok-p p g clear)
          (return-from present-pass 0))
        (setq n 0 wmask 0))
      (unless (and (= (pr-pass-open p) 1) (= (pr-pass-count p) n) (= (pr-pass-depth p) depth)
                   (= (pr-pass-width p) w) (= (pr-pass-height p) h) (= (pr-pass-layers p) layers))
        (setq same 0))
      (dotimes (i 8)
        (unless (= (aref want i) (aref (pr-pass-color p) i)) (setq same 0)))
      (when (and (= (pr-want-read p) 1) (= (pr-pass-read p) 0) (= (present-read-restarts) 1))
        (setq same 0))
      (when (= same 0)
        (let ((cmask 0) (dload 0) (sload 0))
          (declare (type u8 cmask dload sload))
          (when (= (pr-pclear-valid p) 1)
            (let ((match (if (and (= (pr-pclear-count p) n) (= (pr-pclear-depth p) depth)
                                  (= (pr-pclear-w p) w) (= (pr-pclear-h p) h) (= (pr-pclear-layers p) layers))
                             1 0)))
              (declare (type u1 match))
              (when (= match 1)
                (dotimes (i 8)
                  (unless (= (aref want i) (aref (pr-pclear-color p) i)) (setq match 0))))
              (if (= match 1)
                  (progn
                    (setq cmask (pr-pclear-cmask p)
                          dload (if (logbitp 1 (pr-pclear-dmask p)) 1 0)
                          sload (if (logbitp 2 (pr-pclear-dmask p)) 1 0))
                    (setf (pr-pclear-valid p) 0
                          (pr-pp-clears-folded p) (+ (pr-pp-clears-folded p) 1)))
                  (present-materialize-clears p 1))))
          (present-end-pass-raw p 1)
          (present-image-attach depth 0)
          (dotimes (i 8) (present-image-attach (aref want i) (if (= i 0) (pr-want-read p) 0)))
          (setf (pr-pass-read p) (pr-want-read p))
          (dotimes (i 8) (setf (gfx-ref pg attachment i read) 0))
          (setf (gfx-ref pg attachment 0 read) (pr-want-read p))
          (setf (gfx-ref pg color-target count) n
                (gfx-ref pg depth-attachment view) (host-vkp-image-view depth)
                (gfx-ref pg depth-target format) (if (= depth 0) 0 (present-surface-vk-format (gfx-ref g depth-target format)))
                (gfx-ref pg depth-target stencil-format) (if (= depth 0) 0 (present-surface-vk-format
                                                                             (gfx-ref g depth-target stencil-format)))
                (gfx-ref pg pass x) 0 (gfx-ref pg pass y) 0 (gfx-ref pg pass width) w (gfx-ref pg pass height) h
                (gfx-ref pg pass layers) layers)
          (dotimes (i 8)
            (setf (gfx-ref pg attachment i view) (host-vkp-image-view (aref want i))
                  (aref (pr-pass-color p) i) (aref want i)))
          (let ((gfx pg))
            (if (or (/= cmask 0) (/= dload 0) (/= sload 0))
                (vk-emit-begin-rendering-ops *present-arena* (pr-cb p) gfx cmask dload sload
                                             (pr-pclear-rgba p) (pr-pclear-dval p) (pr-pclear-sval p))
                (vk-emit-begin-rendering *present-arena* (pr-cb p) gfx 0)))
          (vka-reset *present-arena*)
          (setf (pr-pass-open p) 1 (pr-pass-count p) n (pr-pass-depth p) depth
                (pr-pass-width p) w (pr-pass-height p) h (pr-pass-layers p) layers
                (pr-pass-serial p) (+ (pr-pass-serial p) 1)
                (pr-dyn-valid p) 0)
          (present-rt-tmemo-invalidate)))
      (setf (gfx-ref pg color-target count) n)
      (dotimes (i 8)
        (setf (aref (pr-pass-caddr p) i) (if (< i n) (gfx-ref g attachment i address) 0)
              (aref (pr-pass-cfmt p) i) (if (< i n) (gfx-ref g color-target i format) 0)))
      (setf (pr-pass-daddr p) daddr
            (pr-pass-dfmt p) dfmt
            (pr-pass-wmask p) wmask
            (pr-pass-cached p) 1)
      1)))

;;; ---- clears --------------------------------------------------------------------------------------

(defun present-clear-begin-layer (p g pg layer)
  "end the current pass and open a single-layer rendering on LAYER of P's bound targets"
  (declare (type present p) (type gfx g pg) (type u32 layer))
  (present-end-pass p)
  (let ((n (pr-pass-count p))
        (depth (pr-pass-depth p)))
    (dotimes (i 8) (setf (gfx-ref pg attachment i read) 0))
    (setf (gfx-ref pg attachment 0 read) (pr-pass-read p)
          (gfx-ref pg color-target count) n
          (gfx-ref pg depth-attachment view) (if (= depth 0) 0 (host-vkp-image-layer-view depth layer))
          (gfx-ref pg depth-target format) (if (= depth 0) 0 (present-surface-vk-format (gfx-ref g depth-target format)))
          (gfx-ref pg depth-target stencil-format) (if (= depth 0) 0 (present-surface-vk-format
                                                                       (gfx-ref g depth-target stencil-format)))
          (gfx-ref pg pass x) 0 (gfx-ref pg pass y) 0
          (gfx-ref pg pass width) (pr-pass-width p) (gfx-ref pg pass height) (pr-pass-height p)
          (gfx-ref pg pass layers) 1)
    (dotimes (i 8)
      (let ((img (aref (pr-pass-color p) i)))
        (setf (gfx-ref pg attachment i view) (if (= img 0) 0 (host-vkp-image-layer-view img layer)))))
    (let ((gfx pg))
      (vk-emit-begin-rendering *present-arena* (pr-cb p) gfx 0))
    (vka-reset *present-arena*)
    (setf (pr-pass-open p) 1 (pr-pass-cached p) 0 (pr-pass-serial p) (+ (pr-pass-serial p) 1))
    (present-rt-tmemo-invalidate))
  nil)

(defun present-try-defer-clear (p g)
  "stage a full-target, unmasked clear into P's pending LOAD_OP_CLEAR state when passplan allows
   and no pass is open on the same targets -> 1 if staged/handled, 0 to fall back to in-pass clear"
  (declare (type present p) (type gfx g))
  (when (= +vkp-defer-clear+ 0)
    (return-from present-try-defer-clear 0))
  (multiple-value-bind (w h layers) (present-pass-extent g)
    (let* ((n (min (present-max-color-targets) (gfx-ref g color-target count)))
           (aspects (gfx-ref g clear aspects))
           (att (gfx-ref g clear attachment))
           (smask (gfx-ref g clear stencil-mask))
           (layer (gfx-ref g clear layer)))
      (declare (type u32 n w h layers aspects smask layer))
    (when (or (= w 0) (= h 0) (/= layers 1) (/= layer 0) (= aspects 0))
      (return-from present-try-defer-clear 0))
    ;; full pass area only
    (when (or (/= (gfx-ref g clear x) 0) (/= (gfx-ref g clear y) 0)
              (< (gfx-ref g clear width) w) (< (gfx-ref g clear height) h))
      (return-from present-try-defer-clear 0))
    ;; full write / stencil masks only (check color and depth/stencil independently)
    (when (logbitp 0 aspects)
      (when (or (>= att (present-max-color-targets)) (>= att n) (/= (gfx-ref g clear write-mask) #xF))
        (return-from present-try-defer-clear 0)))
    (when (/= (logand aspects 6) 0)
      (let ((sfmt (present-surface-vk-format (gfx-ref g depth-target stencil-format))))
        (declare (type u32 sfmt))
        (when (or (= sfmt 0) (= smask 0)) (setq aspects (logand aspects (lognot 4))))
        (when (and (logbitp 2 aspects) (/= smask #xFF))
          (return-from present-try-defer-clear 0))))
    (when (= aspects 0)
      (return-from present-try-defer-clear 0))
    ;; if a pass is open on the exact same target set, keep clearing inside the open pass
    (let* ((daddr (present-depth-address p g n w h 1))
           (dfmt (if (= daddr 0) 0 (gfx-ref g depth-target format)))
           (wmask (present-writes-mask g n)))
      (declare (type u64 daddr) (type u32 dfmt) (type u8 wmask))
      (when (= (pr-pass-open p) 1)
        (when (= (pr-pass-cached p) 0)
          (return-from present-try-defer-clear 0))
        (when (and (= n (pr-pass-count p)) (= w (pr-pass-width p)) (= h (pr-pass-height p))
                   (= layers (pr-pass-layers p))
                   (= wmask (pr-pass-wmask p))
                   (= (pr-pass-daddr p) daddr)
                   (= (pr-pass-dfmt p) dfmt))
          (let ((same 1))
            (declare (type u1 same))
            (dotimes (i n)
              (unless (and (= (aref (pr-pass-caddr p) i) (gfx-ref g attachment i address))
                           (= (aref (pr-pass-cfmt p) i) (gfx-ref g color-target i format)))
                (setq same 0)))
            (when (= same 1)
              (return-from present-try-defer-clear 0))))
        ;; different target set: close the old pass before resolving/staging the new pass's clears
        (present-end-pass p))
      ;; resolve target images (may materialize an older pclear if a new image is created)
      (let ((want (pr-want-color p)) (depth 0) (any 0))
        (declare (type u32 depth) (type u1 any))
        (dotimes (i 8)
          (setf (aref want i) 0)
          (when (< i n)
            (let ((address (gfx-ref g attachment i address)) (format (gfx-ref g color-target i format)))
              (unless (or (= address 0) (= format 0) (= (present-color-wanted-p p g i w h 1 0) 0))
                (setf (aref want i) (present-target-layers p address w h format layers))
                (unless (= (aref want i) 0) (setq any 1))))))
        (unless (or (= daddr 0) (= dfmt 0))
          (setq depth (present-target-layers p daddr w h dfmt layers))
          (unless (= depth 0) (setq any 1)))
      (when (= any 0)
        (when (= (pr-pclear-valid p) 0)
          (dotimes (i 8) (setf (aref (pr-pass-color p) i) 0))
          (setf (pr-pass-count p) 0 (pr-pass-depth p) 0))
        (setf (pr-skipped p) (+ (pr-skipped p) 1))
        (return-from present-try-defer-clear 1))
      ;; validate targets being cleared exist (independently for color and depth/stencil)
      (when (and (logbitp 0 aspects) (= (aref want att) 0))
        (setq aspects (logand aspects (lognot 1))))
      (when (and (/= (logand aspects 6) 0) (= depth 0))
        (setq aspects (logand aspects 1)))
      (when (= aspects 0)
        (when (= (pr-pclear-valid p) 0)
          (dotimes (i 8) (setf (aref (pr-pass-color p) i) 0))
          (setf (pr-pass-count p) 0 (pr-pass-depth p) 0))
        (setf (pr-skipped p) (+ (pr-skipped p) 1))
        (return-from present-try-defer-clear 1))
      ;; if another target set has a pending clear, materialize it first
      (when (= (pr-cb p) 0)
        (present-frame p))
      (when (= (pr-cb p) 0)
        (return-from present-try-defer-clear 0))
      (when (= (pr-pclear-valid p) 1)
        (let ((match (if (and (= (pr-pclear-count p) n) (= (pr-pclear-depth p) depth)
                              (= (pr-pclear-w p) w) (= (pr-pclear-h p) h) (= (pr-pclear-layers p) layers))
                         1 0)))
          (declare (type u1 match))
          (when (= match 1)
            (dotimes (i 8)
              (unless (= (aref want i) (aref (pr-pclear-color p) i)) (setq match 0))))
          (when (= match 0)
            (present-materialize-clears p 1))))
      ;; initialise or merge into pending LOAD_OP_CLEAR state
      (when (= (pr-pclear-valid p) 0)
        (setf (pr-pclear-valid p) 1 (pr-pclear-cmask p) 0 (pr-pclear-dmask p) 0
              (pr-pclear-count p) n (pr-pclear-w p) w (pr-pclear-h p) h (pr-pclear-layers p) layers
              (pr-pclear-depth p) depth
              (pr-pclear-dfmt p) (if (= depth 0) 0 (present-surface-vk-format (gfx-ref g depth-target format)))
              (pr-pclear-sfmt p) (if (= depth 0) 0 (present-surface-vk-format (gfx-ref g depth-target stencil-format))))
        (dotimes (i 8) (setf (aref (pr-pclear-color p) i) (aref want i))))
      (when (logbitp 0 aspects)
        (let ((base (* att 4)))
          (when (logbitp att (pr-pclear-cmask p))
            (setf (pr-pp-clears-dead p) (+ (pr-pp-clears-dead p) 1)))
          (setf (pr-pclear-cmask p) (logior (pr-pclear-cmask p) (ash 1 att))
                (aref (pr-pclear-rgba p) base) (gfx-ref g clear r)
                (aref (pr-pclear-rgba p) (1+ base)) (gfx-ref g clear g)
                (aref (pr-pclear-rgba p) (+ base 2)) (gfx-ref g clear b)
                (aref (pr-pclear-rgba p) (+ base 3)) (gfx-ref g clear a))))
      (when (/= (logand aspects 6) 0)
        (when (or (and (logbitp 1 aspects) (logbitp 1 (pr-pclear-dmask p)))
                  (and (logbitp 2 aspects) (logbitp 2 (pr-pclear-dmask p))))
          (setf (pr-pp-clears-dead p) (+ (pr-pp-clears-dead p) 1)))
        (when (logbitp 1 aspects)
          (setf (pr-pclear-dmask p) (logior (pr-pclear-dmask p) 2)
                (pr-pclear-dval p) (gfx-ref g clear depth)))
        (when (logbitp 2 aspects)
          (setf (pr-pclear-dmask p) (logior (pr-pclear-dmask p) 4)
                (pr-pclear-sval p) (gfx-ref g clear stencil))))
      ;; expose the staged targets through pr-pass-* (keeping pr-pass-open = 0 so the next
      ;; present-pass still folds LOAD_OP_CLEAR) and clear pr-sampled so any later texture read
      ;; materializes the deferred clear and transitions the image back to SHADER_READ_ONLY
      (dotimes (i 8)
        (let ((img (aref want i)))
          (declare (type u32 img))
          (setf (aref (pr-pass-color p) i) img)
          (when (and (/= img 0) (< img (present-max-images)))
            (setf (aref (pr-sampled p) img) 0))))
      (setf (pr-pass-count p) n
            (pr-pass-depth p) depth
            (pr-pass-width p) w
            (pr-pass-height p) h
            (pr-pass-layers p) layers)
        (when (and (/= depth 0) (< depth (present-max-images)))
          (setf (aref (pr-sampled p) depth) 0))
        (when (= layers 1)
          (when (and (logbitp 0 aspects) (< att 8) (/= (aref want att) 0))
            (let ((cimg (aref want att)))
              (declare (type u32 cimg))
              (multiple-value-bind (rw rh) (rtcache-dims cimg)
                (declare (type u32 rw rh))
                (when (= (rtcache-full-color-clear-p g 0 0 w h rw rh) 1)
                  (present-vk-evict-covered p g cimg)))))
          (when (and (/= (logand aspects 6) 0) (/= depth 0))
            (multiple-value-bind (rw rh) (rtcache-dims depth)
              (declare (type u32 rw rh))
              (when (= (rtcache-full-depth-clear-p g aspects (if (/= (pr-pclear-sfmt p) 0) 1 0) 0 0 w h rw rh) 1)
                (present-vk-evict-covered p g depth)))))
        (setf (pr-clears p) (+ (pr-clears p) 1))
        1)))))

(defun present-clear (p g)
  "the clear event of the state G, in the rendering to its targets"
  (declare (type present p) (type gfx g))
  (present-frame p)
  (when (= (present-try-defer-clear p g) 1)
    (return-from present-clear nil))
  (let* ((pg *present-gfx*)
         (aspects (gfx-ref g clear aspects))
         (att (gfx-ref g clear attachment))
         (smask (gfx-ref g clear stencil-mask))
         (layer (gfx-ref g clear layer)))
    (declare (type u32 aspects smask layer))
    (when (= (present-pass p g 1) 0)
      (setf (pr-skipped p) (+ (pr-skipped p) 1))
      (return-from present-clear nil))
    (when (>= layer (pr-pass-layers p))
      (setf (pr-skipped p) (+ (pr-skipped p) 1))
      (return-from present-clear nil))
    ;; what the rendering has: the colour attachment, depth, stencil (checked independently)
    (when (logbitp 0 aspects)
      (when (or (>= att (present-max-color-targets)) (= (aref (pr-pass-color p) att) 0))
        (setq aspects (logand aspects (lognot 1)))))
    (when (/= (logand aspects 6) 0)
      (when (= (pr-pass-depth p) 0)
        (setq aspects (logand aspects 1)))
      (when (or (= (gfx-ref pg depth-target stencil-format) 0) (= smask 0))
        (setq aspects (logand aspects (lognot 4)))))
    (let* ((x (min (max (gfx-ref g clear x) 0) (pr-pass-width p)))
           (y (min (max (gfx-ref g clear y) 0) (pr-pass-height p)))
           (w (min (gfx-ref g clear width) (- (pr-pass-width p) x)))
           (h (min (gfx-ref g clear height) (- (pr-pass-height p) y))))
      (if (or (= aspects 0) (= w 0) (= h 0))
          (setf (pr-skipped p) (+ (pr-skipped p) 1))
          (let* ((masked-color (and (logbitp 0 aspects) (/= (gfx-ref g clear write-mask) #xF)))
                 (partial-stencil (and (logbitp 2 aspects) (/= smask #xFF)))
                 (direct-aspects (logand aspects
                                         (if masked-color (lognot 1) 7)
                                         (if partial-stencil (lognot 4) 7))))
            (declare (type u32 direct-aspects))
            (when (/= direct-aspects 0)
              (gfx-clear pg direct-aspects att (gfx-ref g clear r) (gfx-ref g clear g) (gfx-ref g clear b)
                         (gfx-ref g clear a) (gfx-ref g clear depth) (gfx-ref g clear stencil) x y w h)
              (setf (gfx-ref pg clear layer) layer)
              (let ((gfx pg))
                (vk-emit-clear *present-arena* (pr-cb p) gfx))
              (vka-reset *present-arena*)
              (when (= (pr-pass-layers p) 1)
                (when (and (logbitp 0 direct-aspects) (< att 8) (/= (aref (pr-pass-color p) att) 0))
                  (let ((cimg (aref (pr-pass-color p) att)))
                    (declare (type u32 cimg))
                    (multiple-value-bind (rw rh) (rtcache-dims cimg)
                      (declare (type u32 rw rh))
                      (when (= (rtcache-full-color-clear-p g x y w h rw rh) 1)
                        (present-vk-evict-covered p g cimg)))))
                (when (and (/= (logand direct-aspects 6) 0) (/= (pr-pass-depth p) 0))
                  (let ((dimg (pr-pass-depth p)))
                    (declare (type u32 dimg))
                    (multiple-value-bind (rw rh) (rtcache-dims dimg)
                      (declare (type u32 rw rh))
                      (when (= (rtcache-full-depth-clear-p g direct-aspects
                                                           (if (/= (gfx-ref pg depth-target stencil-format) 0) 1 0)
                                                           x y w h rw rh) 1)
                        (present-vk-evict-covered p g dimg))))))
              (setf (pr-clears p) (+ (pr-clears p) 1)))
            (when masked-color
              ;; Vulkan clears every channel: the masked clear is a draw (vk-op-plan's :presenter)
              (present-clear-masked p g att (gfx-ref g clear write-mask) x y w h))
            (when partial-stencil
              (present-clear-stencil p g smask x y w h layer))))))
  nil)

(defun present-clear-vertex (at x y r g b a)
  "a vertex of the masked clear at AT: position (X Y 0 1) in clip coordinates, colour (R G B A)"
  (declare (type u32 at) (type single-float x y r g b a))
  (host-vkp-put32 at (f32-bits x)) (host-vkp-put32 (+ at 4) (f32-bits y))
  (host-vkp-put32 (+ at 8) 0) (host-vkp-put32 (+ at 12) (f32-bits 1.0))
  (host-vkp-put32 (+ at 16) (f32-bits r)) (host-vkp-put32 (+ at 20) (f32-bits g))
  (host-vkp-put32 (+ at 24) (f32-bits b)) (host-vkp-put32 (+ at 28) (f32-bits a))
  nil)

(defun present-clear-masked (p g att mask x y w h)
  "the clear event of G on colour attachment ATT, of the channels in MASK (bits R G B A) only,
   in the rectangle X Y W H of the rendering: two triangles of the clear colour drawn with
   that colour write mask (matching float, UINT or SINT shader pair; the other attachments'
   masks are 0)"
  (declare (type present p) (type gfx g) (type u8 att) (type u4 mask) (type u32 x y w h))
  (when (= mask 0)                                      ; no channel: nothing to write
    (setf (pr-skipped p) (+ (pr-skipped p) 1))
    (return-from present-clear-masked nil))
  (let* ((n (max 1 (min 8 (pr-pass-count p))))   ; the rendering's attachments
         (nk (vk-format-numeric-kind (present-surface-vk-format (gfx-ref g color-target att format))))
         (vs (if (= nk 0) (pr-vs p) (aref (pr-cvs p) nk)))
         (cidx (if (= nk 0) 0 (+ (* (1- nk) 8) att)))
         (fs (cond ((/= nk 0) (aref (pr-cifs p) cidx))
                   ((= n 1) (pr-fs p))
                   (t (aref (pr-cfs p) n)))))
    (declare (type u8 nk cidx) (type u64 vs fs))
    (when (and (/= nk 0) (= vs 0))
      (setq vs (present-shader-module *present-arena* (pr-device p) 0 nk))
      (vka-reset *present-arena*)
      (setf (aref (pr-cvs p) nk) vs))
    (when (= fs 0)
      (setq fs (present-clear-fs-module *present-arena* (pr-device p) n nk att))
      (vka-reset *present-arena*)
      (if (= nk 0)
          (setf (aref (pr-cfs p) n) fs)
          (setf (aref (pr-cifs p) cidx) fs)))
    (when (or (= vs 0) (= fs 0))
      (host-write-string "present: the masked clear's shader module was not made: a clear of channels #x")
      (host-write-hex mask 1)
      (host-write-string " (bits R G B A) is not drawn")
      (host-newline)
      (setf (pr-skipped p) (+ (pr-skipped p) 1))
      (return-from present-clear-masked nil))
    (present-clear-quad p g att mask 0 0 vs fs nk x y w h (gfx-ref g clear layer)))
  nil)

(defun present-clear-stencil (p g smask x y w h layer)
  "draw a quad replacing only the stencil bits in SMASK in rectangle X Y W H on layer LAYER"
  (declare (type present p) (type gfx g) (type u32 smask x y w h layer))
  (let ((sref (logand (gfx-ref g clear stencil) #xFF)))
    (declare (type u32 sref))
    (present-clear-quad p g 0 0 smask sref (pr-vs p) (pr-fs p) 0 x y w h layer))
  nil)

(defun present-clear-quad (p g att color-mask stencil-mask stencil-ref vs fs nk x y w h layer)
  "execute a masked colour or stencil clear quad draw, opening a single-layer view when LAYER > 0"
  (declare (type present p) (type gfx g) (type u8 att nk) (type u4 color-mask)
           (type u32 stencil-mask stencil-ref x y w h layer) (type u64 vs fs))
  (if (= layer 0)
      (present-clear-draw p g att color-mask stencil-mask stencil-ref vs fs nk x y w h)
      (progn
        (present-clear-begin-layer p g *present-gfx* layer)
        (present-clear-draw p g att color-mask stencil-mask stencil-ref vs fs nk x y w h)
        (present-end-pass p)))
  nil)

(defun present-sample-image (p image)
  "end active pass and transition IMAGE to shader-read once if not already marked sampled, and refresh its LRU use stamp"
  (declare (type present p) (type u32 image))
  (unless (= image 0)
    (present-target-touch-image p image)
    (rtcache-touch image))
  (when (and (/= image 0) (< image (present-max-images)) (= (aref (pr-sampled p) image) 0))
    (present-end-pass p)
    (host-vkp-image-use image 1)
    (setf (aref (pr-sampled p) image) 1))
  nil)

(defun present-quad-vertices (at x0 y0 u0 v0 x1 y1 u1 v1 b a)
  "stage 6 quad vertices (two triangles) at upload offset AT with clip bounds (X0,Y0)-(X1,Y1) and attr3 (U0..V1, B, A)"
  (declare (type u32 at) (type single-float x0 y0 u0 v0 x1 y1 u1 v1 b a))
  (present-clear-vertex at x0 y0 u0 v0 b a)
  (present-clear-vertex (+ at 32) x1 y0 u1 v0 b a)
  (present-clear-vertex (+ at 64) x1 y1 u1 v1 b a)
  (present-clear-vertex (+ at 96) x0 y0 u0 v0 b a)
  (present-clear-vertex (+ at 128) x1 y1 u1 v1 b a)
  (present-clear-vertex (+ at 160) x0 y1 u0 v1 b a)
  nil)

(defun present-init-quad-gfx (p cg g vs fs colfmt keep-blend0)
  "configure quad pipeline state CG from G for active pass of P with shaders VS/FS and attr3 format COLFMT"
  (declare (type present p) (type gfx cg g) (type u64 vs fs) (type u32 colfmt) (type u1 keep-blend0))
  (let ((rgba (vk-value VK_FORMAT_R32G32B32A32_SFLOAT)))
    (declare (type u32 rgba))
    (present-copy-gfx cg g)
    (dotimes (i 8)
      (setf (gfx-ref cg color-target i format)
            (if (/= (aref (pr-pass-color p) i) 0) (present-surface-vk-format (gfx-ref g color-target i format)) 0))
      (when (or (= keep-blend0 0) (> i 0))
        (setf (gfx-ref cg blend i enable) 0 (gfx-ref cg blend i write-enable) 1 (gfx-ref cg blend i write-mask) 0)))
    (setf (gfx-ref cg color-target count) (pr-pass-count p)
          (gfx-ref cg blend count) (pr-pass-count p)
          (gfx-ref cg depth-target format)
          (if (= (pr-pass-depth p) 0) 0 (present-surface-vk-format (gfx-ref g depth-target format)))
          (gfx-ref cg depth-target stencil-format)
          (if (= (pr-pass-depth p) 0) 0 (present-surface-vk-format (gfx-ref g depth-target stencil-format)))
          (gfx-ref cg program (gfx-code shade-stage vertex) identity) vs
          (gfx-ref cg program (gfx-code shade-stage fragment) identity) fs
          (gfx-ref cg primitive topology) (gfx-code topology triangle-list) (gfx-ref cg primitive restart) 0
          (gfx-ref cg vertex-binding count) 1 (gfx-ref cg vertex-binding 0 stride) 32
          (gfx-ref cg vertex-binding 0 input-rate) (gfx-code input-rate vertex) (gfx-ref cg vertex-binding 0 divisor) 1
          (gfx-ref cg raster discard) 0 (gfx-ref cg raster cull-mode) (gfx-code cull-mode none)
          (gfx-ref cg raster polygon-mode-front) (gfx-code polygon-mode fill)
          (gfx-ref cg raster polygon-mode-back) (gfx-code polygon-mode fill)
          (gfx-ref cg raster depth-negative-one) 0
          (gfx-ref cg depth test) 0 (gfx-ref cg depth write) 0 (gfx-ref cg depth bounds-test) 0
          (gfx-ref cg stencil test) 0 (gfx-ref cg alpha-test enable) 0
          (gfx-ref cg multisample samples) 1 (gfx-ref cg multisample alpha-to-coverage) 0
          (gfx-ref cg viewport count) 1 (gfx-ref cg scissor count) 1)
    (dotimes (i 16)
      (setf (gfx-ref cg vertex-attribute i enable) 0))
    (setf (gfx-ref cg vertex-attribute 0 enable) 1 (gfx-ref cg vertex-attribute 0 binding) 0
          (gfx-ref cg vertex-attribute 0 format) rgba (gfx-ref cg vertex-attribute 0 offset) 0
          (gfx-ref cg vertex-attribute 3 enable) 1 (gfx-ref cg vertex-attribute 3 binding) 0
          (gfx-ref cg vertex-attribute 3 format) colfmt (gfx-ref cg vertex-attribute 3 offset) 16))
  nil)

(defun present-clear-draw (p g att mask stencil-mask stencil-ref vs fs nk x y w h)
  "PRESENT-CLEAR-MASKED / PRESENT-CLEAR-STENCIL draw, with vertex shader VS, fragment shader FS and numeric kind NK"
  (declare (type present p) (type gfx g) (type u8 att nk) (type u4 mask)
           (type u32 stencil-mask stencil-ref x y w h) (type u64 vs fs))
  (let* ((cg *present-clear-gfx*) (a *present-arena*) (cb (pr-cb p))
         (pw (float (pr-pass-width p) 1.0)) (ph (float (pr-pass-height p) 1.0))
         (x0 (- (/ (* 2.0 (float x 1.0)) pw) 1.0)) (x1 (- (/ (* 2.0 (float (+ x w) 1.0)) pw) 1.0))
         (y0 (- (/ (* 2.0 (float y 1.0)) ph) 1.0)) (y1 (- (/ (* 2.0 (float (+ y h) 1.0)) ph) 1.0))
         (r (gfx-ref g clear r)) (gr (gfx-ref g clear g)) (b (gfx-ref g clear b)) (al (gfx-ref g clear a))
         (colfmt (case nk
                   (1 (vk-value VK_FORMAT_R32G32B32A32_UINT))
                   (2 (vk-value VK_FORMAT_R32G32B32A32_SINT))
                   (otherwise (vk-value VK_FORMAT_R32G32B32A32_SFLOAT)))))
    ;; the pipeline: the rendering's formats, the clear's shaders and vertices, its write mask
    (present-init-quad-gfx p cg g vs fs colfmt 0)
    (setf (gfx-ref cg blend count) (pr-pass-count p)
          (gfx-ref cg logic-op enable) 0)
    (when (and (< att 8) (/= mask 0))
      (setf (gfx-ref cg blend att write-mask) mask))
    (unless (= stencil-mask 0)
      (setf (gfx-ref cg stencil test) 1)
      (dotimes (face 2)
        (setf (gfx-ref cg stencil-face face fail-op) (gfx-code stencil-op keep)
              (gfx-ref cg stencil-face face depth-fail-op) (gfx-code stencil-op keep)
              (gfx-ref cg stencil-face face pass-op) (gfx-code stencil-op replace)
              (gfx-ref cg stencil-face face compare) (gfx-code compare-op always)
              (gfx-ref cg stencil-face face compare-mask) #xFF
              (gfx-ref cg stencil-face face write-mask) stencil-mask
              (gfx-ref cg stencil-face face reference) stencil-ref)))
    (let ((pipeline (present-pipeline p cg))
          (at (logand (+ (pr-upload p) 15) (lognot 15))))
      (declare (type u64 pipeline) (type u32 at))
      (when (or (= pipeline 0) (> (+ at (* 6 32)) (pr-upload-size p)))
        (setf (pr-skipped p) (+ (pr-skipped p) 1))
        (return-from present-clear-draw nil))
      (present-quad-vertices at x0 y0 r gr x1 y1 r gr b al)
      (setf (pr-upload p) (+ at (* 6 32)))
      (unless (= pipeline (pr-pipeline p))
        (vk-emit-bind-pipeline a cb pipeline)
        (setf (pr-pipeline p) pipeline))
      (setf (pr-kept-valid p) 0 (pr-vb-valid p) 0)
      (present-dyn-hint-reset)
      ;; the dynamic state of the presenter's pipelines (*present-dynamic-states*)
      (present-emit-dynamic-state
       p a cb 0.0 0.0 pw ph 0.0 1.0
       x y w h
       0 0 (gfx-code compare-op always)
       (gfx-code cull-mode none) (gfx-code front-face counter-clockwise)
       (if (/= stencil-mask 0) stencil-ref 0) (if (/= stencil-mask 0) stencil-ref 0) 1
       0.0 0.0 0.0 0.0)
      (host-vkp-bind-vertex-buffer cb 0 (present-upload-buffer-of p at) (present-upload-local p at) 192)
      (vk-emit-draw a cb 6 1 0 0)
      (setf (pr-dyn-valid p) 0)
      (vka-reset a)
      (setf (pr-clears p) (+ (pr-clears p) 1))))
  nil)

(defun present-draw-texture-quad (p g x0 y0 w h sx0 sy0 du dv tex-w tex-h unnorm lower-left
                                    views samplers layouts zpass-on)
  "draw a textured quad into G's active pass on target 0 using unit 0 in VIEWS/SAMPLERS/LAYOUTS -> 1 if drawn, 0 if skipped"
  (declare (type present p) (type gfx g)
           (type double-float x0 y0 w h sx0 sy0 du dv)
           (type u32 tex-w tex-h) (type u1 unnorm lower-left zpass-on)
           (type (simple-array u64 (32)) views samplers)
           (type (simple-array u32 (32)) layouts))
  (let* ((cg *present-clear-gfx*)
         (a *present-arena*)
         (alpha-en (gfx-ref g alpha-test enable))
         (alpha-cmp (logand (gfx-ref g alpha-test compare) 7))
         (alpha-ref (if (= alpha-en 1) (gfx-ref g alpha-test reference) 0.0))
         (fs (present-texture-fs p alpha-en alpha-cmp)))
    (declare (type u8 alpha-en alpha-cmp) (type single-float alpha-ref) (type u64 fs))
    (when (= fs 0) (return-from present-draw-texture-quad 0))
    (when (or (= (present-pass p g) 0) (= (aref (pr-pass-color p) 0) 0))
      (return-from present-draw-texture-quad 0))
    (let ((pw (pr-pass-width p))
          (ph (pr-pass-height p)))
      (declare (type u32 pw ph))
      (when (or (= pw 0) (= ph 0))
        (return-from present-draw-texture-quad 0))
      (multiple-value-bind (nx0 ny0 nx1 ny1) (gfx-overlay-ndc-rect x0 y0 w h pw ph t)
        (multiple-value-bind (u0 v0 u1 v1)
            (gfx-overlay-uv-rect sx0 sy0 w h du dv (if (/= unnorm 0) 1 tex-w) (if (/= unnorm 0) 1 tex-h))
          (declare (type single-float nx0 ny0 nx1 ny1 u0 v0 u1 v1))
          (present-init-quad-gfx p cg g (pr-vs p) fs (vk-value VK_FORMAT_R32G32B32A32_SFLOAT) 1)
          (let ((pipeline (present-pipeline p cg))
                (at (present-align p))
                (cb (pr-cb p))
                (writes (vk-texture-writes a 1 views samplers layouts 0)))
            (declare (type u64 pipeline writes cb) (type u32 at))
            (when (or (= pipeline 0) (= writes 0) (> (+ at (* 6 32)) (pr-upload-size p)))
              (vka-reset a)
              (setf (pr-skipped p) (+ (pr-skipped p) 1))
              (return-from present-draw-texture-quad 0))
            (present-quad-vertices at nx0 ny0 u0 v0 nx1 ny1 u1 v1 alpha-ref 1.0)
            (setf (pr-upload p) (+ at (* 6 32)))
            (vk-emit-descriptors a cb (pr-layout p) (pr-device p)
                                 (host-vkp-texture-pool) (host-vkp-texture-set-layout)
                                 1 writes)
            (present-vkcache-invalidate-binds)
            (unless (= pipeline (pr-pipeline p))
              (vk-emit-bind-pipeline a cb pipeline)
              (setf (pr-pipeline p) pipeline))
            (setf (pr-kept-valid p) 0 (pr-dyn-valid p) 0 (pr-vb-valid p) 0)
            (let ((scx (min (max (gfx-ref g scissor 0 x) 0) pw))
                  (scy (min (max (gfx-ref g scissor 0 y) 0) ph)))
              (declare (type (signed-byte 32) scx scy))
              (present-emit-dynamic-state
               p a cb 0.0 (if (/= lower-left 0) (float ph 1.0) 0.0)
               (float pw 1.0) (if (/= lower-left 0) (- 0.0 (float ph 1.0)) (float ph 1.0))
               0.0 1.0
               scx scy
               (min (gfx-ref g scissor 0 width) (- pw scx))
               (min (gfx-ref g scissor 0 height) (- ph scy))
               0 0 (gfx-code compare-op always)
               (gfx-code cull-mode none) (gfx-code front-face counter-clockwise)
               0 0 1
               (gfx-ref g blend-constant r) (gfx-ref g blend-constant g)
               (gfx-ref g blend-constant b) (gfx-ref g blend-constant a)))
            (present-emit-vertex-buffer
             p a cb 0 (present-upload-buffer-of p at) (present-upload-local p at))
            (let ((q-on (if (= zpass-on 1) (host-vkp-query-begin) 0)))
              (declare (type u32 q-on))
              (vk-emit-draw a cb 6 1 0 0)
              (when (= q-on 1)
                (host-vkp-query-end)))
            (setf (pr-dyn-valid p) 0)
            (vka-reset a)
            1))))))

;;; ---- pipelines and the upload buffer ----------------------------------------------------------

(defun present-pipeline (p gfx)
  "the pipeline of state GFX, from the cache or made -> its handle, 0 on failure"
  (declare (type present p) (type gfx gfx))
  (let* ((key (present-pipeline-key gfx))
         (cached (present-pipeline-find p key)))
    (declare (type u64 key cached))
    (unless (= cached 0)
      (return-from present-pipeline cached))
    ;; the cache full and every slot already evicted once in this frame: no pipeline (a skip), as the evicted
    ;; ones may still be in the frame's commands
    (unless (present-pipeline-room-p p)
      (return-from present-pipeline 0))
    (when (and (/= (gfx-ref gfx program (gfx-code shade-stage geometry) identity) 0)
               (= (host-vkp-geom-ok) 0))
      (return-from present-pipeline 0))
    (present-note-depth-clip-control gfx)
    (present-with-pipe-create (p handle)
        (vk-emit-graphics-pipeline *present-arena* (pr-device p) (pr-layout p) gfx (present-dynamic))
      (vka-reset *present-arena*)
      (unless (= handle 0)
        (present-pipeline-store p key handle
                                (gfx-ref gfx program (gfx-code shade-stage vertex) identity)
                                (gfx-ref gfx program (gfx-code shade-stage fragment) identity)
                                (gfx-ref gfx program (gfx-code shade-stage tess-control) identity)
                                (gfx-ref gfx program (gfx-code shade-stage tess-eval) identity)
                                (gfx-ref gfx program (gfx-code shade-stage geometry) identity))
        (when (= (pr-pipe-kept-slot p) +gfxc-none+)
          (setf (pr-kept-valid p) 0 (pr-kept-pipeline p) 0)))
      handle)))

(defun present-use-pipeline (p a cb pg)
  "obtain the pipeline of state PG and bind it on CB when different from the active one -> handle, or 0 on failure"
  (declare (type present p) (type vk-arena a) (type u64 cb) (type gfx pg))
  (let ((pipeline (present-pipeline p pg)))
    (declare (type u64 pipeline))
    (when (and (/= pipeline 0) (/= pipeline (pr-pipeline p)))
      (vk-emit-bind-pipeline a cb pipeline)
      (setf (pr-pipeline p) pipeline))
    pipeline))

(defun present-clear-pass-rect (p aspects att r g b a depth stencil x y w h)
  "emit an in-pass vkCmdClearAttachments on P's open pass for ASPECTS/ATT in rectangle (X, Y, W, H)"
  (declare (type present p) (type u32 aspects att stencil x y w h) (type single-float r g b a depth))
  (let ((pg *present-gfx*))
    (gfx-clear pg aspects att r g b a depth stencil x y w h)
    (let ((gfx pg)) (vk-emit-clear *present-arena* (pr-cb p) gfx))
    (vka-reset *present-arena*))
  nil)

(defun present-reset-blend-default (pg &optional (write-mask #xF))
  "reset all 8 colour blend attachments of PG to disabled identity blending with WRITE-MASK"
  (declare (type gfx pg) (type u4 write-mask))
  (dotimes (i 8)
    (setf (gfx-ref pg blend i enable) 0 (gfx-ref pg blend i write-enable) 1 (gfx-ref pg blend i write-mask) write-mask
          (gfx-ref pg blend i src-color) (gfx-code blend-factor one) (gfx-ref pg blend i dst-color) (gfx-code blend-factor zero)
          (gfx-ref pg blend i color-op) (gfx-code blend-op add)
          (gfx-ref pg blend i src-alpha) (gfx-code blend-factor one) (gfx-ref pg blend i dst-alpha) (gfx-code blend-factor zero)
          (gfx-ref pg blend i alpha-op) (gfx-code blend-op add) (gfx-ref pg blend i write-bits) #xFFFFFFFF))
  nil)

(defmacro present-emit-rewritten-draw ((p a cb topo count indexed-p k-var on-empty on-full &key bulk-index-fn (instances 1)) index-expr)
  "Emit an indexed or direct Vulkan draw for TOPO/COUNT/INSTANCES, staging u32 rewritten/guest indices via INDEX-EXPR (bound to K-VAR),
   or calling optional BULK-INDEX-FN (P A CB COUNT INSTANCES -> 1 emitted, 0 fallback, #xFFFFFFFF full) when no topology rewrite is needed."
  (let ((pv (gensym "P")) (av (gensym "A")) (cbv (gensym "CB")) (tv (gensym "TOPO")) (cv (gensym "CNT"))
        (iv (gensym "IDX")) (inv (gensym "INST")) (at (gensym "AT")) (n (gensym "N")) (h (gensym "H")) (bk (gensym "BK")))
    `(let ((,pv ,p) (,av ,a) (,cbv ,cb) (,tv ,topo) (,cv ,count) (,iv ,indexed-p) (,inv (max 1 ,instances)))
       (declare (type present ,pv) (type vk-arena ,av) (type u64 ,cbv) (type u8 ,tv) (type u32 ,cv ,inv))
       (if (or ,iv (= (gfx-rewrite-indexed ,tv) 1))
           (let ((,bk ,(if bulk-index-fn
                           `(if (and ,iv (= (gfx-rewrite-indexed ,tv) 0))
                                (,bulk-index-fn ,pv ,av ,cbv ,cv ,inv)
                                0)
                           0)))
             (declare (type u32 ,bk))
             (cond ((= ,bk #xFFFFFFFF) ,on-full)
                   ((= ,bk 1) nil)
                   (t
                    (let* ((,n (gfx-rewrite-count ,tv ,cv)) (,at (if (= ,n 0) 0 (present-upload-block ,pv (* 4 ,n)))))
                      (declare (type u32 ,n ,at))
                      (when (= ,n 0) ,on-empty)
                      (when (= ,at #xFFFFFFFF) ,on-full)
                      (dotimes (,h ,n)
                        (let ((,k-var (gfx-rewrite-source ,tv ,h ,cv)))
                          (declare (type u32 ,k-var))
                          (host-vkp-put32 (+ ,at (* 4 ,h)) (if ,iv ,index-expr ,k-var))))
                      (vk-emit-index-buffer ,av ,cbv (present-upload-buffer-of ,pv ,at) (present-upload-local ,pv ,at)
                                            (gfx-code index-type uint32))
                      (vk-emit-draw-indexed ,av ,cbv ,n ,inv 0 0 0)))))
           (vk-emit-draw ,av ,cbv ,cv ,inv 0 0)))))

(defmacro present-readback-compute-buffers ((p nbuf buf-wr buf-addr buf-bytes buf-off data-base addr-var) &body on-write)
  "If any of NBUF compute buffers was written (BUF-WR /= 0), flush and wait on P, run ON-WRITE with ADDR-VAR
   bound to each written buffer's guest address, and copy its bytes back from UPLOAD[DATA-BASE + BUF-OFF]."
  (let ((pv (gensym "P")) (nv (gensym "N")) (dbv (gensym "DB")) (stored (gensym "ST")) (b (gensym "B")))
    `(let ((,pv ,p) (,nv ,nbuf) (,dbv ,data-base) (,stored 0))
       (declare (type present ,pv) (type u32 ,nv ,dbv ,stored))
       (dotimes (,b ,nv) (setq ,stored (logior ,stored (aref ,buf-wr ,b))))
       (unless (= ,stored 0)
         (present-flush ,pv)
         (maybe-prof-wait +pconc-wait-site-comp-wb+ (host-vkp-wait))
         (dotimes (,b ,nv)
           (unless (= (aref ,buf-wr ,b) 0)
             (let ((,addr-var (aref ,buf-addr ,b)))
               (declare (type u64 ,addr-var))
               ,@on-write
               (host-vkp-upload-to-guest (wrap 32 ,addr-var) (+ ,dbv (aref ,buf-off ,b))
                                         (aref ,buf-bytes ,b)))))))))

(defun present-reserve-gcn-data (p)
  "ensure the uniform/GCN descriptor binding range fits in the active upload chunk at a storage-buffer
   boundary -> aligned offset, or #xFFFFFFFF when there is no room"
  (declare (type present p))
  (let* ((gcn-bytes (present-gcn-data-bytes))
         (align (max 4 (the u32 (isa.vk:vk-limit-rt isa.vk::min-storage-buffer-offset-alignment))))
         (mask (1- align)))
    (declare (type u32 gcn-bytes align mask))
    (present-upload-room p (+ align gcn-bytes))
    (let ((at (logand (+ (pr-upload p) mask) (lognot mask))))
      (declare (type u32 at))
      (if (> (+ at gcn-bytes) (pr-upload-size p)) #xFFFFFFFF at))))

(defmacro present-ubo-align () (or (vk-limit isa.vk::min-uniform-buffer-offset-alignment) 256))
(defmacro present-nan-preserve () (if (vk-limit isa.vk::shader-signed-zero-inf-nan-preserve-float32) 1 0))

(defun present-ubo-alloc (p bytes)
  "allocate BYTES at minUniformBufferOffsetAlignment in P's upload buffer -> offset, or #xFFFFFFFF"
  (declare (type present p) (type u32 bytes))
  (let ((at (logand (+ (pr-upload p) (- (present-ubo-align) 1)) (lognot (- (present-ubo-align) 1)))))
    (declare (type u32 at))
    (if (> (+ at bytes) (pr-upload-size p)) #xFFFFFFFF (progn (setf (pr-upload p) (+ at bytes)) at))))

(defmacro define-present-skip (name skips-var why-var &optional count-var (limit 9))
  "Define a presenter skip counter function NAME incrementing SKIPS-VAR, recording WHY-VAR (and COUNT-VAR[why]),
   and notifying PRESENT-SKIP."
  `(defun ,name (p why)
     (declare (type present p) (type u32 why))
     (setq ,skips-var (+ ,skips-var 1) ,why-var why)
     ,@(when count-var `((when (< why ,limit) (setf (aref ,count-var why) (+ (aref ,count-var why) 1)))))
     (present-skip p 0)
     nil))

(defun present-valid-viewport-p (g max-dim &optional (check-scissor 0))
  "non-nil when viewport 0 of G is non-degenerate (within (0.5, MAX-DIM)), plus non-empty scissor 0 when CHECK-SCISSOR=1"
  (declare (type gfx g) (type single-float max-dim) (type u8 check-scissor))
  (let ((vw (gfx-ref g viewport 0 width)) (vh (gfx-ref g viewport 0 height)))
    (and (> (abs vw) 0.5) (> (abs vh) 0.5) (< (abs vw) max-dim) (< (abs vh) max-dim)
         (or (= check-scissor 0)
             (and (> (gfx-ref g scissor 0 width) 0) (> (gfx-ref g scissor 0 height) 0))))))

(defun present-prepare-pipeline-gfx (p pg g vs fs)
  "copy guest state G into pipeline state PG and populate pass VkFormats, shader modules VS/FS, and Vulkan
   dynamic-rendering defaults (viewport/scissor/sample counts, disabling depth/stencil when absent from pass)"
  (declare (type present p) (type gfx pg g) (type u64 vs fs))
  (present-copy-gfx pg g)
  (dotimes (i 8)
    (setf (gfx-ref pg color-target i format)
          (if (= (aref (pr-pass-color p) i) 0)
              0
              (present-surface-vk-format (gfx-ref g color-target i format)))))
  (setf (gfx-ref pg program (gfx-code shade-stage vertex) identity) vs
        (gfx-ref pg program (gfx-code shade-stage fragment) identity) fs
        (gfx-ref pg viewport count) 1 (gfx-ref pg scissor count) 1 (gfx-ref pg multisample samples) 1
        (gfx-ref pg primitive restart) 0
        (gfx-ref pg depth-target format)
        (if (= (pr-pass-depth p) 0) 0 (present-surface-vk-format (gfx-ref g depth-target format)))
        (gfx-ref pg depth-target stencil-format)
        (if (= (pr-pass-depth p) 0) 0 (present-surface-vk-format (gfx-ref g depth-target stencil-format))))
  (when (= (pr-pass-depth p) 0)
    (setf (gfx-ref pg depth test) 0 (gfx-ref pg depth write) 0))
  (when (= (gfx-ref pg depth-target stencil-format) 0)
    (setf (gfx-ref pg stencil test) 0))
  (when (= (gfx-ref pg logic-op op) (gfx-code logic-op copy))
    (setf (gfx-ref pg logic-op enable) 0))
  nil)

(defun present-read-image-wait (p image w h texel &optional (wait-last 0))
  "end pass, read IMAGE (W x H, TEXEL bytes/texel) into the write-back buffer, flush and wait -> 0 or negative error"
  (declare (type present p) (type u32 image w h texel) (type u8 wait-last))
  (present-end-pass p)
  (present-frame p)
  (let ((r (host-vkp-read-image image w h 0 texel)))
    (declare (type (signed-byte 32) r))
    (when (= r 0)
      (present-flush p)
      (if (= wait-last 1)
          (maybe-prof-wait +pconc-wait-site-rt-read+ (host-vkp-wait-last))
          (maybe-prof-wait +pconc-wait-site-rt-read+ (host-vkp-wait))))
    r))

(defun present-writeback-sync-p (mode)
  "1 when eager synchronous write-back is forced (MODE >= 2 or --vk-sync-writeback 1)"
  (declare (type u8 mode))
  (if (or (>= mode 2) (/= (host-vkp-sync-writeback) 0)) 1 0))

(defun present-writeback-ask (p slot bytes at)
  "record the read-back of colour target SLOT, its rows packed, to byte AT of the write-back buffer -> the bytes it
   takes there, 0 when it cannot be or does not fit behind AT. PRESENT-READ-FLUSH-WAIT waits for all of them"
  (declare (type present p) (type u32 slot bytes at))
  (let* ((i (1- slot)) (code (aref (pr-target-format p) i)) (w (aref (pr-target-width p) i))
         (h (aref (pr-target-height p) i)))
    (declare (type u32 i code w h))
    (if (or (= (vk-format-transform code :color) 1) (vk-depth-format-p (present-surface-vk-format code))
            (> (+ at (* w h bytes)) (host-vkp-writeback-size))
            (/= (present-read-rect-enqueue p (aref (pr-target-image p) i) 0 0 w h at bytes 0) 0))
        0
        (* w h bytes))))

(defun present-writeback-put (p slot bytes pitch at)
  "the rows of colour target SLOT, which PRESENT-WRITEBACK-ASK had put at AT, to guest memory at PITCH (min w*BYTES)"
  (declare (type present p) (type u32 slot bytes pitch at))
  (let* ((i (1- slot)) (row (* (aref (pr-target-width p) i) bytes)))
    (declare (type u32 i row))
    (host-vkp-get-guest-rect (wrap 32 (aref (pr-target-address p) i)) at row (aref (pr-target-height p) i)
                             (max pitch row) (vk-format-transform (aref (pr-target-format p) i) :color)))
  nil)

(defun present-writeback-piece (p slot at bytes ea)
  "BYTES at AT of the rows that PRESENT-WRITEBACK-ASK put in the write-back buffer, colour target SLOT's, to guest EA"
  (declare (type present p) (type u32 slot at bytes ea))
  (host-vkp-get-guest ea at bytes (vk-format-transform (aref (pr-target-format p) (1- slot)) :color))
  nil)

(defun present-writeback-units (p slot at row ea places x x-end y y-end)
  "bytes X to X-END of rows Y to Y-END of a tile, at AT of the same rows, ROW bytes each, to the tile whose first byte
   is at guest EA, its units of 32 bytes as PLACES has them (HOST-VKP-GET-GUEST-UNITS)"
  (declare (type present p) (type u32 slot at row ea x x-end y y-end) (type (simple-array u16 (512)) places))
  (host-vkp-get-guest-units ea at row places x x-end y y-end
                            (vk-format-transform (aref (pr-target-format p) (1- slot)) :color))
  nil)

(defun present-writeback-display (p slot bytes pitch mode finish-p)
  "defer (FINISH-P nil) or finish (FINISH-P t) display write-back for target SLOT -> byte extent, or 0"
  (declare (type present p) (type u32 slot bytes pitch) (type u8 mode))
  (when (= slot 0) (return-from present-writeback-display 0))
  (when finish-p (maybe-prof-wait +pconc-wait-site-rt-read+ (host-vkp-wait-last)))
  (let* ((i (1- slot)) (code (aref (pr-target-format p) i)) (swap (vk-format-transform code :color))
         (w (aref (pr-target-width p) i)) (h (aref (pr-target-height p) i))
         (stride (max pitch (* w bytes))) (address (wrap 32 (aref (pr-target-address p) i))))
    (declare (type u32 i code swap w h stride address))
    (if finish-p
        (host-vkp-get-guest-rect address 0 (* w bytes) h stride swap)
        (when (and (= mode 1) (= (present-writeback-sync-p mode) 0) (/= swap 1))
          (host-vkp-defer-writeback (aref (pr-target-image p) i) w h bytes address stride swap)))
    (* h stride)))

(defun present-read-target-at (p address width height bytes)
  "end pass and record a copy of the target at ADDRESS (>= WIDTH x HEIGHT, BYTES/texel) to write-back -> 1 or 0"
  (declare (type present p) (type u64 address) (type u32 width height bytes))
  (when (= (pr-open p) 0) (return-from present-read-target-at 0))
  (dotimes (i (pr-target-count p) 0)
    (when (and (= (aref (pr-target-address p) i) address)
               (>= (aref (pr-target-width p) i) width) (>= (aref (pr-target-height p) i) height))
      (present-frame p)
      (present-end-pass p)
      (return (if (= (host-vkp-read-image (aref (pr-target-image p) i) width height 0 bytes) 0) 1 0)))))


(defun present-texture-fs (p alpha-en alpha-cmp)
  "cached textured-quad fragment shader module for alpha-test ALPHA-EN and COMPARE -> handle, or 0"
  (declare (type present p) (type u8 alpha-en alpha-cmp))
  (let* ((cmp (logand alpha-cmp 7))
         (slot (if (and (= alpha-en 1) (< cmp 7)) (1+ cmp) 0)))
    (declare (type u8 cmp slot))
    (when (= (aref (pr-tex-fs p) slot) 0)
      (setf (aref (pr-tex-fs p) slot)
            (present-texture-shader-module *present-arena* (pr-device p) alpha-en cmp))
      (vka-reset *present-arena*))
    (aref (pr-tex-fs p) slot)))

(defun present-read-tile-w (w h px-bytes)
  "tile width for reading back a W x H x PX-BYTES image within the writeback buffer limit"
  (declare (type u32 w h px-bytes))
  (gfx-readback-tile-w w h px-bytes))

(defun present-read-tile-h (w h px-bytes)
  "tile height paired with PRESENT-READ-TILE-W"
  (declare (type u32 w h px-bytes))
  (gfx-readback-tile-h w h px-bytes))

(defun present-read-rect-enqueue (p img x y w h offset texel-bytes aspect)
  "record a copy of rectangle (X, Y, W, H) of IMG into the writeback buffer at OFFSET without flushing -> 0 or -1"
  (declare (type present p) (type u32 img x y w h offset texel-bytes aspect))
  (present-frame p)
  (present-end-pass p)
  (host-vkp-read-image-rect img x y w h offset texel-bytes aspect))

(defun present-read-rect-enqueue-active (p img x y w h offset texel-bytes aspect)
  "record a copy of rectangle (X, Y, W, H) of IMG into the writeback buffer at OFFSET on the ALREADY-ACTIVE
   command buffer without calling PRESENT-FRAME (so low upload-ring headroom cannot flush mid-batch) -> 0 or -1"
  (declare (type present p) (type u32 img x y w h offset texel-bytes aspect))
  (if (= (pr-cb p) 0)
      -1
      (progn
        (present-end-pass p)
        (host-vkp-read-image-rect img x y w h offset texel-bytes aspect))))

(defun present-read-flush-wait (p)
  "flush queued writeback copies and wait for completion of the active frame slot"
  (declare (type present p))
  (present-flush p)
  (maybe-prof-wait +pconc-wait-site-rt-batch+ (host-vkp-wait-last))
  (setq *present-wait-gen* (wrap 64 (+ *present-wait-gen* 1)))
  nil)

(defun present-read-rect (p img x y w h offset texel-bytes aspect)
  "copy rectangle (X, Y, W, H) of IMG into the writeback buffer and wait for this slot -> 0 or -1"
  (declare (type present p) (type u32 img x y w h offset texel-bytes aspect))
  (let ((rc (present-read-rect-enqueue p img x y w h offset texel-bytes aspect)))
    (declare (type s32 rc))
    (when (= rc 0)
      (present-flush p)
      (maybe-prof-wait +pconc-wait-site-rt-read+ (host-vkp-wait-last))
      (setq *present-wait-gen* (wrap 64 (+ *present-wait-gen* 1))))
    rc))

(defun present-read-depth-stencil-rect (p img x y w h d-hbpp s-off s-hbpp)
  "copy depth and/or stencil aspects of rectangle (X, Y, W, H) of IMG into the writeback buffer and wait for this slot -> 0 or -1"
  (declare (type present p) (type u32 img x y w h d-hbpp s-off s-hbpp))
  (present-frame p)
  (present-end-pass p)
  (let ((ok (and (or (= d-hbpp 0)
                     (= (host-vkp-read-image-rect img x y w h 0 d-hbpp (vk-value VK_IMAGE_ASPECT_DEPTH_BIT)) 0))
                 (or (= s-hbpp 0)
                     (= (host-vkp-read-image-rect img x y w h s-off 1 (vk-value VK_IMAGE_ASPECT_STENCIL_BIT)) 0)))))
    (if ok
        (progn
          (present-flush p)
          (maybe-prof-wait +pconc-wait-site-rt-read+ (host-vkp-wait-last))
          (setq *present-wait-gen* (wrap 64 (+ *present-wait-gen* 1)))
          0)
        -1)))

(defun present-reserve-upload (p image use-detile bytes-a bytes-b can-flush)
  "reserve upload/detile space, flushing the active frame once if CAN-FLUSH is 1 -> offset or #xFFFFFFFF"
  (declare (type present p) (type u32 image bytes-a bytes-b) (type u8 use-detile can-flush))
  (let ((at (if (= use-detile 1)
                (detile-reserve p bytes-a bytes-b)
                (present-upload-block p bytes-a))))
    (declare (type u32 at))
    (when (and (= at #xFFFFFFFF) (= can-flush 1))
      (present-flush-drain p)
      (present-frame p)
      (unless (= image 0)
        (host-vkp-image-use image 3))
      (setq at (if (= use-detile 1)
                   (detile-reserve p bytes-a bytes-b)
                   (present-upload-block p bytes-a))))
    (unless (= at #xFFFFFFFF)
      (maybe-prof-upload (the u64 bytes-a)))
    at))

(defmacro present-with-image-upload ((p at image level layer w h bytes) &body body)
  "End any open pass, reserve BYTES in the upload buffer as AT, run BODY, and copy into IMAGE (LEVEL, LAYER, W x H) -> T on fit, NIL when full."
  (let ((pv (gensym "P")) (iv (gensym "IMG")) (lv (gensym "LVL")) (lyv (gensym "LAY"))
        (wv (gensym "W")) (hv (gensym "H")) (bv (gensym "BYTES")))
    `(let* ((,pv ,p) (,iv ,image) (,lv ,level) (,lyv ,layer) (,wv ,w) (,hv ,h) (,bv ,bytes))
       (declare (type present ,pv) (type u32 ,iv ,lv ,lyv ,wv ,hv ,bv))
       (present-end-pass ,pv)
       (let ((,at (present-upload-block ,pv ,bv)))
         (declare (type u32 ,at))
         (unless (= ,at #xFFFFFFFF)
           (host-vkp-tex-cpu-begin ,at ,bv)
           ,@body
           (host-vkp-texture-copy ,iv ,lv ,lyv ,wv ,hv 1 ,at)
           (host-vkp-tex-cpu-end)
           (maybe-prof-upload ,bv)
           t)))))

(defun present-image-layers (p image)
  "Array layer count of Vulkan host IMAGE -> layers (>= 1), or 0 if invalid."
  (declare (type present p) (type u32 image))
  (when (or (= (pr-open p) 0) (= image 0)) (return-from present-image-layers 0))
  (let ((g (make-array 7 :element-type 'u32 :initial-element 0)))
    (declare (type (simple-array u32 (7)) g))
    (if (= (host-vkp-image-geom image g) 0) 0 (max 1 (aref g 3)))))

(defun present-color-direct-p (guest-fmt)
  "1 when guest color format GUEST-FMT maps 1:1 to a direct Vulkan color format with no texel transform."
  (declare (type u32 guest-fmt))
  (if (and (/= (vk-format-of guest-fmt :color) 0) (= (vk-format-transform guest-fmt :color) 0)) 1 0))

(defun present-put-wmem (off ea bytes)
  "Copy BYTES from guest physical address EA into the Vulkan upload buffer at OFF."
  (declare (type u32 off bytes) (type u64 ea))
  (host-vkp-put-wmem off ea bytes))

(defun present-upload-2d-begin (p image layer w h row-bytes bytes)
  "Begin a non-flushing 2D upload of BYTES into Vulkan IMAGE (level 0, LAYER, W x H) -> offset or #xFFFFFFFF."
  (declare (type present p) (type u32 image layer w h row-bytes bytes) (ignore image layer w h row-bytes))
  (when (or (= (pr-open p) 0) (= bytes 0)) (return-from present-upload-2d-begin #xFFFFFFFF))
  (present-end-pass p)
  (present-frame p)
  (let ((at (present-upload-block p bytes)))
    (declare (type u32 at))
    (unless (= at #xFFFFFFFF)
      (host-vkp-tex-cpu-begin at bytes))
    at))

(defun present-upload-2d-end (p image layer w h at bytes)
  "Finish a 2D upload staged at AT into Vulkan IMAGE (level 0, LAYER, W x H) and leave it in attachment layout."
  (declare (type present p) (type u32 image layer w h at bytes) (ignore p))
  (host-vkp-texture-copy image 0 layer w h 1 at)
  (host-vkp-tex-cpu-end)
  (host-vkp-image-use image 0)
  (maybe-prof-upload bytes)
  nil)

(defun present-copy-image-rect (p g)
  "Execute the active core:gfx COPY-IMAGE op on Vulkan via host-vkp-blit-image-rect -> 1 if recorded, 0 to fall back."
  (declare (type present p) (type core:gfx g))
  (when (= (pr-open p) 0) (return-from present-copy-image-rect 0))
  (present-end-pass p)
  (present-frame p)
  (let* ((dst-img (gfx-ref g copy-image dst-image))
         (src-img (gfx-ref g copy-image src-image))
         (flags (logior (if (= (gfx-ref g copy-image filter) (gfx-code filter linear)) 1 0)
                        (ash (logand (gfx-ref g copy-image flip-h) 1) 1)
                        (ash (logand (gfx-ref g copy-image flip-v) 1) 2)))
         (rc (host-vkp-blit-image-rect dst-img src-img
                                       (gfx-ref g copy-image dst-x) (gfx-ref g copy-image dst-y)
                                       (gfx-ref g copy-image dst-w) (gfx-ref g copy-image dst-h)
                                       (gfx-ref g copy-image src-x) (gfx-ref g copy-image src-y)
                                       (gfx-ref g copy-image src-w) (gfx-ref g copy-image src-h)
                                       (gfx-ref g copy-image dst-layer) (gfx-ref g copy-image src-layer)
                                       flags)))
    (declare (type u32 dst-img src-img rc) (type u8 flags))
    ;; Clear sampled state unconditionally because step 1 of an overlapping self-blit may have
    ;; already transitioned src even if step 2 returned 0.
    (when (< src-img (present-max-images)) (setf (aref (pr-sampled p) src-img) 0))
    (when (< dst-img (present-max-images)) (setf (aref (pr-sampled p) dst-img) 0))
    rc))

(defun present-stage-cwb-image (p gva scode bpp w h pitch goff)
  "Stage a pitch-linear GPU-resident compute-WB source at GOFF into a transient Vulkan image -> image handle or 0."
  (declare (type present p) (type u64 gva) (type u32 scode bpp w h pitch goff) (ignore gva))
  (when (or (= (pr-open p) 0) (= w 0) (= h 0) (> w 16384) (> h 16384)
            (= bpp 0) (= scode 0) (= goff #xFFFFFFFF)
            (/= (vk-format-transform scode :color) 0)
            (/= (vk-format-host-bytes scode :color) bpp))
    (return-from present-stage-cwb-image 0))
  (let* ((vkf (vk-format-of scode :color))
         (row-bytes (* (the u64 w) bpp)))
    (declare (type u32 vkf) (type u64 row-bytes))
    (when (or (= vkf 0) (< (the u64 pitch) row-bytes) (/= (mod pitch bpp) 0))
      (return-from present-stage-cwb-image 0))
    (let ((row-texels (floor pitch bpp)))
      (declare (type u32 row-texels))
      (present-end-pass p)
      (present-frame p)
      (let ((img (host-vkp-image w h vkf)))
        (declare (type u32 img))
        (when (= img 0) (return-from present-stage-cwb-image 0))
        (when (= (host-vkp-copy-ssbo-to-tex img 0 0 w h 1 goff row-texels bpp) 0)
          (host-vkp-image-free img)
          (return-from present-stage-cwb-image 0))
        img))))

(defun present-free-cwb-image (p img)
  "Deferred-retire a transient CWB-staged Vulkan image allocated by PRESENT-STAGE-CWB-IMAGE."
  (declare (type present p) (type u32 img) (ignore p))
  (when (/= img 0)
    (host-vkp-image-free img))
  nil)

(defun present-refresh-crop (p rt-image crop w h tb)
  "Copy render target RT-IMAGE (W x H) into cropped image CROP on GPU via host-vkp-copy-image-slice, falling back to readback+upload."
  (declare (type present p) (type u32 rt-image crop w h tb))
  (present-end-pass p)
  (present-frame p)
  (when (/= (host-vkp-copy-image-slice crop 0 rt-image w h) 0)
    (host-vkp-image-use crop 1)
    (return-from present-refresh-crop crop))
  (let* ((w64 w) (h64 h) (tb64 tb) (bytes (* w64 h64 tb64)))
    (declare (type u64 w64 h64 tb64 bytes))
    (when (= (host-vkp-read-image rt-image w h 0 tb) 0)
      (present-flush p)
      (maybe-prof-wait +pconc-wait-site-rt-read+ (host-vkp-wait))
      (present-frame p)
      (let ((at (present-upload-block p (wrap 32 bytes))) (k 0))
        (declare (type u32 at k))
        (unless (= at #xFFFFFFFF)
          (host-vkp-tex-cpu-begin at (wrap 32 bytes))
          (loop while (<= (+ k 4) bytes)
                do (host-vkp-put32 (+ at k) (host-vkp-get k 4)) (setq k (+ k 4)))
          (loop while (< k bytes)
                do (host-vkp-put8 (+ at k) (host-vkp-get k 1)) (setq k (1+ k)))
          (host-vkp-image-use crop 3)
          (host-vkp-texture-copy crop 0 0 w h 1 at)
          (host-vkp-tex-cpu-end)
          (host-vkp-image-use crop 1))))
    crop))

(defun present-show-target (p gva width height &optional (flip-v 0))
  "End the frame showing the most-recently-used cached colour target at (GVA, WIDTH, HEIGHT) -> 1 when found, else 0."
  (declare (type present p) (type u64 gva) (type u32 width height flip-v))
  (let ((image 0) (best-age #xFFFFFFFF) (stamp (pr-target-stamp p)))
    (declare (type u32 image best-age stamp))
    (when (= (pr-open p) 0) (return-from present-show-target 0))
    (unless (= gva 0)
      (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket gva)
                            (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                            :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
        (when (and (= (aref (pr-target-address p) i) gva)
                   (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height)
                   (/= (aref (pr-target-image p) i) 0)
                   (= (present-surface-depth-p (aref (pr-target-format p) i)) 0))
          (let ((age (wrap 32 (- stamp (aref (pr-target-use p) i)))))
            (declare (type u32 age))
            (when (or (= image 0) (< age best-age))
              (setq image (aref (pr-target-image p) i) best-age age))))))
    (host-vkp-set-flip-v flip-v)
    (present-frame-end p image)
    (if (= image 0) 0 1)))

(defmacro present-invalidate-targets (p gva bytes &optional drop-view-fn)
  "Drop and forget any cached render targets overlapping [GVA, GVA + BYTES)."
  (let ((pv (gensym "P")) (gv (gensym "GVA")) (bv (gensym "BYTES"))
        (rc (gensym "RC")) (i (gensym "I")) (j (gensym "J"))
        (img (gensym "IMG")) (tgva (gensym "TGVA")) (jimg (gensym "JIMG")))
    `(let ((,pv ,p) (,gv ,gva) (,bv ,bytes) (,rc *rtcache*))
       (when (and (= (pr-open ,pv) 1) (> ,bv 0))
         (do-rtcache-overlapping (,i ,gv ,bv)
           (let ((,img (aref (rtc-image ,rc) ,i))
                 (,tgva (aref (rtc-address ,rc) ,i)))
             (declare (type (unsigned-byte 32) ,img) (type (unsigned-byte 64) ,tgva))
             ,@(when drop-view-fn `((,drop-view-fn ,pv ,img)))
             (present-target-forget ,pv ,tgva)
             (present-rtcache-evicted ,i)
             (rtcache-clear-slot ,rc ,i)
             (dotimes (,j (+rtcache-entries+))
               (let ((,jimg (aref (rtc-image ,rc) ,j)))
                 (declare (type (unsigned-byte 32) ,jimg))
                 (when (and (/= ,jimg 0) (= (aref (rtc-address ,rc) ,j) ,tgva))
                   ,@(when drop-view-fn `((,drop-view-fn ,pv ,jimg)))
                   (present-rtcache-evicted ,j)
                   (rtcache-clear-slot ,rc ,j))))))))))

(defmacro present-note-target-writes (p gfx valid-va-fn bpp-fn span-fn depth-written)
  "Record layout/span of active attachment images of GFX in *RTCACHE* and bump the write generation of the colour ones, and
   of the depth one where DEPTH-WRITTEN is true (GFX-DEPTH-STATE-INFO's for a draw, the aspects' for a clear)."
  (let ((pv (gensym "P")) (gv (gensym "GFX")) (rc (gensym "RC")) (n (gensym "N"))
        (pw (gensym "PW")) (ph (gensym "PH")) (deferred (gensym "DEF"))
        (colors (gensym "COLS")) (pass-d (gensym "PASSD"))
        (i (gensym "I"))
        (rec (gensym "REC")) (img (gensym "IMG")) (addr (gensym "ADDR"))
        (fmt (gensym "FMT")) (layout (gensym "LAY")) (pitch (gensym "PITCH"))
        (tile (gensym "TILE")) (depth-p (gensym "DP"))
        (bpp (gensym "BPP")) (vkf (gensym "VKF")) (span (gensym "SPAN"))
        (slot (gensym "SLOT")) (pick (gensym "PICK")))
    `(let* ((,pv ,p) (,gv ,gfx) (,rc *rtcache*)
            (,n (min 8 (gfx-ref ,gv color-target count)))
            (,pw (gfx-pass-right ,gv)) (,ph (gfx-pass-bottom ,gv))
            (,deferred (and (= (pr-pass-open ,pv) 0) (= (pr-pclear-valid ,pv) 1)))
            (,colors (if ,deferred (pr-pclear-color ,pv) (pr-pass-color ,pv)))
            (,pass-d (if ,deferred (pr-pclear-depth ,pv) (pr-pass-depth ,pv))))
       (declare (type (unsigned-byte 32) ,n ,pw ,ph ,pass-d)
                (type (simple-array (unsigned-byte 32) (8)) ,colors))
       (flet ((,rec (,img ,addr ,fmt ,layout ,pitch ,tile ,depth-p)
                (declare (type (unsigned-byte 32) ,img ,fmt ,pitch) (type (unsigned-byte 64) ,addr)
                         (type (unsigned-byte 8) ,layout ,tile ,depth-p))
                (when (and (/= ,img 0) (< ,img (present-max-images)) (,valid-va-fn ,addr)
                           (> ,pw 0) (> ,ph 0)
                           (or (not ,deferred)
                               (present-has-target-image-p ,pv ,img)))
                  (let* ((,vkf (present-surface-vk-format ,fmt))
                         (,slot (rtcache-slot-of ,img)))
                    (declare (type (unsigned-byte 32) ,vkf ,slot))
                    (if (and (< ,slot (+rtcache-entries+))
                             (= (aref (rtc-address ,rc) ,slot) ,addr)
                             (= (aref (rtc-width ,rc) ,slot) ,pw)
                             (= (aref (rtc-height ,rc) ,slot) ,ph)
                             (= (aref (rtc-host-fmt ,rc) ,slot) ,vkf))
                        (let ((,span (if (and (= (aref (rtc-guest-fmt ,rc) ,slot) ,fmt)
                                              (= (aref (rtc-layout ,rc) ,slot) ,layout)
                                              (= (aref (rtc-pitch ,rc) ,slot) ,pitch)
                                              (= (aref (rtc-tile-mode ,rc) ,slot) ,tile))
                                         (aref (rtc-span-bytes ,rc) ,slot)
                                         (let ((,bpp (,bpp-fn ,fmt)))
                                           (declare (type (unsigned-byte 32) ,bpp))
                                           (if (/= ,bpp 0) (,span-fn ,pw ,ph ,pitch ,layout ,tile ,bpp) 0)))))
                          (declare (type (unsigned-byte 64) ,span))
                          (rtcache-record ,slot ,img 0 ,addr ,pw ,ph ,vkf ,fmt ,layout ,pitch ,tile ,span ,depth-p))
                        (let* ((,bpp (,bpp-fn ,fmt))
                               (,span (if (/= ,bpp 0) (,span-fn ,pw ,ph ,pitch ,layout ,tile ,bpp) 0)))
                          (declare (type (unsigned-byte 32) ,bpp) (type (unsigned-byte 64) ,span))
                          (when (< ,slot (+rtcache-entries+))
                            (present-rtcache-evicted ,slot)
                            (rtcache-clear-slot ,rc ,slot))
                          (let ((,pick (rtcache-pick-slot ,addr)))
                            (declare (type (unsigned-byte 32) ,pick))
                            (when (/= (aref (rtc-image ,rc) ,pick) 0)
                              (present-rtcache-evicted ,pick))
                            (rtcache-record ,pick ,img 1 ,addr ,pw ,ph ,vkf ,fmt ,layout ,pitch ,tile ,span ,depth-p))))
                    ;; a depth target that the draw only tests stays clean: a texture read of it then
                    ;; writes it back one time, not at each draw
                    (when (or (= ,depth-p 0) ,depth-written)
                      (rtcache-mark-dirty ,img))))))
         (rtcache-active-clear ,rc)
         (dotimes (,i ,n)
           (rtcache-active-set ,rc ,i (aref ,colors ,i)))
         (rtcache-active-set ,rc 8 ,pass-d)
         (dotimes (,i ,n)
           (,rec (aref ,colors ,i) (gfx-ref ,gv attachment ,i address) (gfx-ref ,gv color-target ,i format)
                 (gfx-ref ,gv attachment ,i layout) (gfx-ref ,gv attachment ,i pitch)
                 (gfx-ref ,gv attachment ,i tile-mode) 0))
         (,rec ,pass-d (gfx-ref ,gv depth-attachment address) (gfx-ref ,gv depth-target format)
               (gfx-ref ,gv depth-attachment layout) (gfx-ref ,gv depth-attachment pitch)
               (gfx-ref ,gv depth-attachment tile-mode) 1)))))

