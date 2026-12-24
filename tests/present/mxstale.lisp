;;;; mxstale.lisp - what the Switch's draw path remembers, and what has to make it forget (src/core/gfx/common.lisp, texcache.lisp, src/sys/nx).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case is a way in which an old picture, or none, could come out of a cache: a texture that the processor writes without
;;;; a word, a pool of texture headers that changes, a render target that comes to lie on a texture, memory that is mapped anew,
;;;; an index buffer that is filled again in the next frame, a render target in the memory between two stores of a compute
;;;; program, an array of which not every slice is a target, and a depth target that a draw writes, or only tests. On the reference device: "vkp read-image" is a target written back.

(in-package :dev.gpu.nvgpu)

(defmacro mxi (name &rest idx) (apply #'mx-method-index :3d name idx))
(defun mxm (m v) (mx-3d-method 0 m v 1))
(defvar *failed* 0)
(defun check (what got want)
  (unless (equal got want) (incf *failed*))
  (format t "~A ~A: ~A~@[, wanted ~A~]~%" (if (equal got want) "ok  " "FAIL") what got (if (equal got want) nil want)))

(defun target (gva w h)
  "a pitch-linear target of 32-bit pixels at GVA, cleared: the card alone has its picture"
  (mxm (mxi set-ct-select) 1)
  (loop for (m v) in `((#x200 ,(ldb (byte 8 32) gva)) (#x201 ,(ldb (byte 32 0) gva)) (#x202 ,(* 4 w)) (#x203 ,h) (#x204 #xD5)
                       (#x205 ,(ash 1 12)) (#x206 1) (#x3F8 0) (#x3F9 0) (#x3FA 0) (#x3FB 0) (#x48A ,w) (#x48B ,h) (#x48C 1) (#x54E 0)
                       (#x3FD ,(ash w 16)) (#x3FE ,(ash h 16)) (#x43E 0) (#x674 #x3C))
        do (mxm m v)))

(defun surface-code (gva)
  "the presenter's code for the format of the target at GVA"
  (aref (present:pr-target-format present:*present*) (- (present:present-target-at present:*present* gva) 1)))

(defun epoch () (present:texcache-look-epoch 1 *mx-jobs*))
(defun remember (h) (present:present-tmemo-store h 7 (epoch) #x111 #x222))
(defun remembered (h) (values (present:present-tmemo-lookup h 7 (epoch))))
(defmacro kept-over (what want &body body)
  `(progn (remember 5) ,@body (check ,what (remembered 5) ,want)))

(defun stale-texture ()
  (present::texcache-reset)
  (let ((i (present::texcache-find #x180000 #x18116 64 64 1 1 10 2 256 16384)) (last 1) (most 0) (jobs 0))
    (flet ((now (frame) (present:texcache-look-gen frame jobs)))
      ;; memory was mapped before this began: every texture is due once for that
      (present::texcache-needs-recheck-p i (now 1))
      (present::texcache-set-image i 100) (present::texcache-uploaded i) (present::texcache-reset-clean i (now 1))
      (check "a new texture, looked at again at once" (present::texcache-needs-recheck-p i (now 1)) 0)
      (present:texcache-signal)
      (check "after a signal" (present::texcache-needs-recheck-p i (now 1)) 1)
      (present::texcache-note-clean i (now 1))
      (incf jobs)
      (check "after a job" (present::texcache-needs-recheck-p i (now 1)) 1)
      ;; a thousand frames of three jobs in which it does not change: the longest time without a look at it
      (loop for frame from 2 to 1000 do
        (dotimes (k 3)
          (incf jobs)
          (when (= (present::texcache-needs-recheck-p i (now frame)) 1)
            (setq most (max most (- frame last)) last frame)
            (present::texcache-note-clean i (now frame)))))
      (check "frames between two looks at a texture that does not change, at most" most 8)
      (gmmu-map #x700000 #x2000700000 #x10000 0)
      (check "and in the frame after new memory was mapped" (present::texcache-needs-recheck-p i (now (+ last 1))) 1))))

(defun stale-units ()
  (kept-over "a unit, nothing happened" 1)
  (kept-over "a signal" 0 (mx-flush-targets))
  (kept-over "a job's end" 0 (incf *mx-jobs*))
  (kept-over "the header cache invalidated" 0 (mxm (mxi invalidate-texture-header-cache-no-wfi) 0))
  (kept-over "the sampler cache invalidated" 0 (mxm (mxi invalidate-sampler-cache-no-wfi) 0))
  (kept-over "another header pool" 0 (mxm (mxi set-tex-header-pool-b) #x40000))
  (kept-over "the same header pool again" 1 (mxm (mxi set-tex-header-pool-b) #x40000))
  (kept-over "another sampler pool" 0 (mxm (mxi set-tex-sampler-pool-b) #x50000))
  (kept-over "memory mapped" 0 (gmmu-map #x710000 #x2000710000 #x10000 0))
  (kept-over "memory unmapped" 0 (gmmu-unmap #x710000 #x10000 0 0))
  (kept-over "a target on pages that had none" 0 (mx-rt-bloom-add #x3000000 #x4000))
  (kept-over "the same target again" 1 (mx-rt-bloom-add #x3000000 #x4000))
  (target #x380000 16 16)
  (let ((code (surface-code #x380000)))
    (kept-over "a target made" 0 (present:present-target present:*present* #x3100000 64 64 code))))

(defun stale-indices ()
  (let ((p present:*present*))
    (present::present-ibmax-lookup p #x190000 6 2)
    (present::present-ibmax-store #x190000 6 2 99)
    (check "an index buffer's largest vertex, in the same frame" (present::present-ibmax-lookup p #x190000 6 2) 99)
    (setf (present:pr-uploads p) (wrap 32 (+ (present:pr-uploads p) 1)))
    (check "and in the next" (present::present-ibmax-lookup p #x190000 6 2) #xFFFFFFFF)))

(defun traced (what thunk)
  (format t "~A:~%" what)
  (setq present::*present-trace* t) (funcall thunk) (setq present::*present-trace* nil))

(defun compute-stores ()
  ;; two stores, a target in the memory between them
  (target #x100000 16 16)
  (traced "stores before and behind a target"
          (lambda () (mx-comp-clean-reset) (mx-comp-gmmu-write32 #x0E0000 1) (mx-comp-gmmu-write32 #x140000 1) (mx-comp-wrote #x0E0000 #x140004)))
  ;; a store into it: its other pixels are its own
  (target #x100000 16 16)
  (traced "a store into a target" (lambda () (mx-comp-clean-reset) (mx-comp-gmmu-write32 #x100040 1)))
  ;; a read by another address of the same memory
  (gmmu-map #x900000 #x2000100000 #x10000 0)
  (target #x100000 16 16)
  (traced "a read of a target by another mapping" (lambda () (mx-comp-clean-reset) (mx-comp-gmmu-read32 #x900080)))
  (target #x100000 16 16)
  (traced "a read beside it" (lambda () (mx-comp-clean-reset) (mx-comp-gmmu-read32 #x160000)))
  (mx-flush-targets))

(defun slices ()
  "an array of 16 x 16 slices, 1024 bytes each: its first is a target, then also its second"
  (target #x200000 16 16)
  (let ((p present:*present*) (g (make-gfx)) (vkf (present::present-surface-vk-format (surface-code #x200000))))
    (flet ((hit (layers levels)
             (values (present:present-tex-rt-lookup p g #x200000 (gfx-code texture-kind d2-array) 16 16 1 layers levels vkf 4 0 0 1024))))
      (check "an array of two slices, one of them a target" (hit 2 1) 0)
      (target #x200400 16 16)
      (check "both of them targets" (hit 2 1) 1)
      (check "with four levels, of which a target has one" (hit 2 4) 0))))

(defun depth-target ()
  "a Z24S8 target at #x240000 beside a colour target: written back once, it is the card's alone again after what writes it, and
   only then. A draw is here what MX-VK-DRAW does with the targets: the state, the pass, the note of what was written"
  (target #x220000 16 16)
  (loop for (m v) in '((#x3F8 0) (#x3F9 #x240000) (#x3FA #x14) (#x3FB 0) (#x54E 1)) do (mxm m v))
  (mxm (mxi set-depth-test) 1)
  (let ((p present:*present*))
    (labels ((state (write stencil) (mxm (mxi set-depth-write) write) (mxm (mxi set-stencil-test) stencil))
             (draw () (mx-3d-derive 0 (gfx-ref *mx-gfx* primitive topology)) (present::present-pass p *mx-gfx*) (mx-vk-note-target-writes p 0))
             (dirty () (aref (present:rtc-dirty present:*rtcache*) (present:rtcache-slot-of (present:rtcache-at #x240000)))))
      (macrolet ((after (what want &body body) `(progn (mx-flush-targets) ,@body (check ,what (dirty) ,want))))
        (state 1 0)
        (draw)
        (after "a depth target, written back" 0)
        (after "a draw that only tests it" 0 (state 0 0) (draw))
        (after "a draw that writes depth" 1 (state 1 0) (draw))
        (after "and one that only tests it, before it is written back" 1 (state 1 0) (draw) (state 0 0) (draw))
        (after "a draw with a stencil test" 1 (state 0 1) (draw))
        ;; CLEAR_SURFACE takes its aspects from its own word: depth write and the stencil test have no say in it
        (state 0 0)
        (after "a clear of its depth, depth write off" 1 (mxm (mxi clear-surface) 1))
        (after "a clear of its stencil, stencil test off" 1 (mxm (mxi clear-surface) 2))
        (after "a clear of the colour beside it" 0 (mxm (mxi clear-surface) #x3C))))))

(host-wmem-reserve 39)
(maxwell-reset)
(mx-3d-reset 0)
(gmmu-map #x0E0000 #x20000E0000 #x300000 0)
(let ((model (isa.vk:make-vk-model)))
  (setq present:*present-arena* (isa.vk:vkm-arena model) isa.vk:*vk-reference-model* model present::*present-trace* nil))
(unless (= (present:present-open 64 32 2) 0) (error "no reference device"))
(stale-texture)
(stale-units)
(stale-indices)
(compute-stores)
(slices)
(depth-target)
(format t "~D failed~%" *failed*)
(unless (= *failed* 0) (error "something old stays"))
