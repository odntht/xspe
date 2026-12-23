;;;; amframe.lisp - the presenter where an AMD GPU is the GPU host (XSPE_GPU=amdgpu): the GPU fills guest memory; pictures shown, shot.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The card, its memory, its channel and the end of its work come through src/core/gfx/gpucard.lisp alone, here by
;;;; src/hostisa/amdgpu/card.lisp: Linux's amdgpu driver, with no Mesa, libdrm or ROCm, and the render node of the
;;;; build's model only (on a desktop, the integrated GPU, not the discrete one the compositor draws with). No mode
;;;; setting, no scanout buffer. amraster.lisp and am3d.lisp still go to the driver by themselves, on the same device
;;;; (AM-DEVICE), with the buffers that AM-BO and the calls beside it make. Five blocks, all made when the GPU opens (nothing
;;;; is allocated in a frame): the job's packets (block 1), the kernels (2: the fill kernel, the copy kernel 256 bytes
;;;; in), their arguments (3) and the readback (16 MiB); and in the card's own memory the render target (16 MiB), which
;;;; the CPU never touches. Each is ours alone: the GPU writes no memory but these.
;;;;
;;;; One submission a frame, not one a clear. A clear records one dispatch of the fill kernel below into the
;;;; frame's packets (pm4.lisp's RDNA-CP-DISPATCH-BODY: 64 lanes a group), over a region of the
;;;; target of its own: the regions follow one another from the target's start, each at a multiple of 64
;;;; pixels, so a group's pixels past a fill's end fall in its own padding. At the frame's end (the flip,
;;;; before its display buffer is read; the close) the job is finished and submitted: a CS partial flush, one
;;;; dispatch of the copy kernel over all the regions to the readback in GTT (the GPU's copy, counted), one
;;;; wait (one second at most); then each clear's rows go from the readback to guest memory (the CPU's copy,
;;;; counted: neither buffer is guest memory). A frame whose clears do not fit (more than *AM-BATCH-MAX*
;;;; clears, the indirect buffer, or the target's pixels) submits early, counted. A clear larger than the
;;;; whole target is cut in whole rows, a submission each part.
;;;;
;;;; So a clear lands in guest memory at its frame's end. A guest that reads, or writes with its CPU, the
;;;; pixels of a clear before that frame's flip sees the pixels before the clear, or loses its writes: the
;;;; description has no fence for it yet (docs/design.md, the maintainer's question). A fill of more than *AM-JOB-PIXELS* (the target's
;;;; 4194304 pixels) is several dispatches of whole rows, each waited for; a row longer than that is refused. A submit or a wait that fails turns the GPU off for the run (said
;;;; once, counted): no job is submitted again.
;;;;
;;;; The fill kernel is written at build time by ISA.RDNA's encoder (encode.lisp), in the ABI of
;;;; RDNA-CP-DISPATCH-BODY: s[0:1] the arguments' address (the target's address, then the value), s2 the
;;;; group's number, v0 the lane's number in the group.
;;;;
;;;;   s_load_dwordx4 s[4:7], s[0:1], 0      the target's address s[4:5], the value s6
;;;;   s_lshl_b32 s10, s2, 6                  the group's first pixel
;;;;   v_add_nc_u32 v1, s10, v0               the lane's pixel
;;;;   v_lshlrev_b32 v2, 2, v1                its byte offset
;;;;   s_waitcnt 0
;;;;   v_mov_b32 v3, s6
;;;;   global_store_dword v2, v3, s[4:5]
;;;;   s_waitcnt 0
;;;;   s_endpgm
;;;;
;;;; The copy kernel, in the same ABI (s[4:5] the source's address, s[6:7] the destination's):
;;;;
;;;;   s_load_dwordx4 s[4:7], s[0:1], 0
;;;;   s_lshl_b32 s10, s2, 6
;;;;   v_add_nc_u32 v1, s10, v0
;;;;   v_lshlrev_b32 v2, 2, v1
;;;;   s_waitcnt 0
;;;;   global_load_dword v3, v2, s[4:5]
;;;;   s_waitcnt 0
;;;;   global_store_dword v2, v3, s[6:7]
;;;;   s_waitcnt 0
;;;;   s_endpgm
;;;;
;;;; Every group writes its 64 pixels: a dispatch of N pixels writes up to 63 past them, inside the target
;;;; (its size is a multiple of 64 pixels), and only the N are written back.
;;;;
;;;; A picture a machine makes itself (a flip's display buffer) goes to the platform's screen as on the i915
;;;; (i9frame.lisp; vdhosts.lisp: a window, or offscreen with --headless), at most 1920 x 1080.
;;;;
;;;;   (present-open w h mode)          -> 0, or negative (the screen's); the GPU opened, or said why not
;;;;   (present-am-fill-guest ea pitch w h value)  W x H pixels (4 bytes) of value VALUE (the bytes of
;;;;                                    guest memory, little-endian) at EA, rows PITCH apart -> 1, or 0
;;;;   (present-am-compute code n vgprs mode in nin ea)  a guest's compute kernel (grvrdna.lisp's ABI) run
;;;;                                    as one job, after the frame's clears; its result to guest memory at EA
;;;;   (present-picture w h) (present-picture-put i rgba) (present-show) (present-shot path)

(in-package :gpucard)
(define-cards (0 :hostisa.amdgpu))

(in-package :present)

(defconstant +am-card+ 0 "the slot of DEFINE-CARDS")
(defconstant +am-code+ 2 "the kernels' block; block 1 has the job's packets")
(defconstant +am-args+ 3 "their arguments' block")
(define-words am)

(defconstant +am-pic-max+ 2073600 "1920 x 1080")
(defconstant +am-target-bytes+ #x1000000 "the fill target: 16 MiB")
(defconstant +am-target-pixels+ #x400000 "its pixels, 4 bytes each: a multiple of a group's 64")
(declaim (type u32 *am-job-pixels*))
(defparameter *am-job-pixels* +am-target-pixels+ "a clear's region's pixels at most: the target's (a test makes it smaller); a larger clear is cut in whole rows")
(defconstant +am-small-bytes+ 4096 "the kernels, their arguments")
(defconstant +am-ib-bytes+ 65536 "the frame's indirect buffer")
(defconstant +am-ib-reserve+ 1024 "the indirect buffer's bytes kept for the frame's end: the flush, the copy, the padding")
(defconstant +am-batch-max+ 128 "a frame's clears in one submission at most: their arguments, 16 bytes each")
(declaim (type u32 *am-batch-max*))
(defparameter *am-batch-max* +am-batch-max+ "a submission's clears at most (a test makes it smaller)")
(defconstant +am-group+ 64 "a group's lanes: two waves of 32")
(defconstant +am-vgprs+ 4 "the fill kernel's VGPRs: v0 to v3")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun am-enc (name &rest fields)
    (multiple-value-bind (w n) (apply #'rdna-encode name fields)
      (loop for i below n collect (ldb (byte 32 (* 32 i)) w))))
  (defun am-fill-kernel ()
    "the fill kernel's dwords (the header above; GFX9 / RDNA 2 / RDNA 3 / RDNA 4 by (RDNA-GFX))"
    (cond
      ((>= (rdna-gfx) 12)
       (append
        (am-enc 's_load_b128 :sdata 4 :sbase 0 :ioffset 0 :soffset +src-null+)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_wait_kmcnt :simm16 0)
        (am-enc 'v_mov_b32 :vdst 3 :src0 6)
        (am-enc 'global_store_b32 :vaddr 2 :vsrc 3 :saddr 4 :ioffset 0)
        (am-enc 's_wait_storecnt :simm16 0)
        (am-enc 's_endpgm)))
      ((= (rdna-gfx) 11)
       (append
        (am-enc 's_load_b128 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_waitcnt :simm16 #xFC07)
        (am-enc 'v_mov_b32 :vdst 3 :src0 6)
        (am-enc 'global_store_b32 :addr 2 :data 3 :saddr 4 :offset 0)
        (am-enc 's_waitcnt_vscnt :sdst +src-null+ :simm16 0)
        (am-enc 's_endpgm)))
      ((< (rdna-gfx) 10)
       (append
        (am-enc 's_load_dwordx4 :sdata 4 :sbase 0 :offset 0 :imm 1)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 'v_mov_b32 :vdst 3 :src0 6)
        (am-enc 'global_store_dword :addr 2 :data 3 :saddr 4 :offset 0)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 's_endpgm)))
      (t
       (append
        (am-enc 's_load_dwordx4 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 'v_mov_b32 :vdst 3 :src0 6)
        (am-enc 'global_store_dword :addr 2 :data 3 :saddr 4 :offset 0)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 's_endpgm)))))
  (defun am-copy-kernel ()
    "the copy kernel's dwords (the header above; GFX9 / RDNA 2 / RDNA 3 / RDNA 4 by (RDNA-GFX))"
    (cond
      ((>= (rdna-gfx) 12)
       (append
        (am-enc 's_load_b128 :sdata 4 :sbase 0 :ioffset 0 :soffset +src-null+)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_wait_kmcnt :simm16 0)
        (am-enc 'global_load_b32 :vdst 3 :vaddr 2 :saddr 4 :ioffset 0)
        (am-enc 's_wait_loadcnt :simm16 0)
        (am-enc 'global_store_b32 :vaddr 2 :vsrc 3 :saddr 6 :ioffset 0)
        (am-enc 's_wait_storecnt :simm16 0)
        (am-enc 's_endpgm)))
      ((= (rdna-gfx) 11)
       (append
        (am-enc 's_load_b128 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_waitcnt :simm16 #xFC07)
        (am-enc 'global_load_b32 :vdst 3 :addr 2 :saddr 4 :offset 0)
        (am-enc 's_waitcnt :simm16 #x03F7)
        (am-enc 'global_store_b32 :addr 2 :data 3 :saddr 6 :offset 0)
        (am-enc 's_waitcnt_vscnt :sdst +src-null+ :simm16 0)
        (am-enc 's_endpgm)))
      ((< (rdna-gfx) 10)
       (append
        (am-enc 's_load_dwordx4 :sdata 4 :sbase 0 :offset 0 :imm 1)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 'global_load_dword :vdst 3 :addr 2 :saddr 4 :offset 0)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 'global_store_dword :addr 2 :data 3 :saddr 6 :offset 0)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 's_endpgm)))
      (t
       (append
        (am-enc 's_load_dwordx4 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+)
        (am-enc 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6))
        (am-enc 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0)
        (am-enc 'v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand 2) :vsrc1 1)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 'global_load_dword :vdst 3 :addr 2 :saddr 4 :offset 0)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 'global_store_dword :addr 2 :data 3 :saddr 6 :offset 0)
        (am-enc 's_waitcnt :simm16 0)
        (am-enc 's_endpgm))))))

;; a kernel's dwords as a typed array, made at build time: (am-kernel-def VAR LEN-MACRO BUILDER)
(defmacro am-kernel-def (var len builder)
  (let ((w (funcall builder)))
    `(progn
       (defmacro ,len () ,(length w))
       (declaim (type (simple-array u32 (,(length w))) ,var))
       (defparameter ,var (make-array ,(length w) :element-type 'u32 :initial-contents ',w)))))
(am-kernel-def *am-kernel* am-kernel-len am-fill-kernel)
(am-kernel-def *am-copy* am-copy-len am-copy-kernel)
(defconstant +am-copy-at+ 256 "the copy kernel's offset in the kernels' block")
(defconstant +am-copy-args+ 3072 "the copy's arguments' offset in their block (the clears' are at 16 bytes each from 0)")

(declaim (type u8 *am-open* *am-screen* *am-gpu*) (type u32 *am-pic-w* *am-pic-h* *am-shown-w* *am-shown-h*)
         (type u64 *am-frames* *am-fills* *am-jobs* *am-pixels* *am-copied* *am-failed*))
(defparameter *am-open* 0)
(defparameter *am-screen* 0)
(defparameter *am-gpu* 0 "1 while the device takes jobs")
(defparameter *am-pic-w* 0)
(defparameter *am-pic-h* 0)
(defparameter *am-shown-w* 640)
(defparameter *am-shown-h* 480)
(defparameter *am-frames* 0)
(defvar *am-in-place* 0 "frames shown in place: a display buffer of guest memory, no copy (present-show-guest)")
(declaim (type u64 *am-in-place*))
(defparameter *am-fills* 0)
(defparameter *am-jobs* 0)
(defparameter *am-pixels* 0)
(defparameter *am-copied* 0 "bytes copied from the readback to guest memory")
(declaim (type u64 *am-early* *am-gpu-copied*) (type u32 *am-batch-n* *am-batch-px*)
         (type (simple-array u32 (128)) *am-b-ea* *am-b-pitch* *am-b-w* *am-b-h* *am-b-at*))
(defparameter *am-early* 0 "submissions beyond one a frame: a frame's clears that did not fit")
(defparameter *am-gpu-copied* 0 "bytes the GPU copied from the target to the readback")
(defparameter *am-batch-n* 0 "the clears recorded in the frame's job")
(defparameter *am-batch-px* 0 "the target's pixels the job's regions take")
(defvar *am-b-ea* (make-array 128 :element-type 'u32 :initial-element 0))
(defvar *am-b-pitch* (make-array 128 :element-type 'u32 :initial-element 0))
(defvar *am-b-w* (make-array 128 :element-type 'u32 :initial-element 0))
(defvar *am-b-h* (make-array 128 :element-type 'u32 :initial-element 0))
(defvar *am-b-at* (make-array 128 :element-type 'u32 :initial-element 0))
(defparameter *am-failed* 0)

(declaim (type (simple-array u32 (2073600)) *am-pic*))
(defvar *am-pic* (make-array 2073600 :element-type 'u32 :initial-element 0))
(defmacro am-device ()
  "the card's own device, for amraster.lisp and am3d.lisp: its place, as a variable of that value would be a copy in C"
  '(hostisa.amdgpu::cd-g gpucard::*card-0*))
(declaim (type u32 *am-ib-at* *am-job-bytes* *am-fill-target* *am-fill-out*))
(defparameter *am-ib-at* 0 "the bytes of the job's packets so far")
(defparameter *am-job-bytes* 0 "and of the last job's, which still lie in block 1 (the tests read them)")
(defparameter *am-fill-target* 0 "the fills' target, a block in the card's own memory, or 0: not made")
(defparameter *am-fill-out* 0 "their readback, or 0")

(declaim (notinline am-fill-needed-p))
(defun am-fill-needed-p ()
  "1 when amframe's fill-path buffers (fill-target, fill-out) are allocated at open;
   overridden by amraster.lisp from bufplan-unread-buffers when neither is read"
  1)

(defun am-bo (size)
  "a buffer in GTT, coherent and mapped, bound in the GPU's VM -> its number, or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_GTT")
                   (logior (amdgpu-const "AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED")
                           (amdgpu-const "AMDGPU_GEM_CREATE_COHERENT"))
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE")
                           (amdgpu-const "AMDGPU_VM_PAGE_EXECUTABLE"))))

(defun am-wc-bo (size)
  "a write-combined buffer in GTT (AMDGPU_GEM_CREATE_CPU_GTT_USWC), mapped and bound in the GPU's VM -> its number, or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_GTT")
                   (logior (amdgpu-const "AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED")
                           (amdgpu-const "AMDGPU_GEM_CREATE_CPU_GTT_USWC"))
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))

(defun am-vram-bo (size)
  "a render target in VRAM, the GPU's alone (AMDGPU_GEM_CREATE_NO_CPU_ACCESS: no CPU mmap), bound in the GPU's VM -> its number, or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_VRAM")
                   (amdgpu-const "AMDGPU_GEM_CREATE_NO_CPU_ACCESS")
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))

(defun am-vram-mapped-bo (size)
  "a CPU-visible write-combined buffer in device-local VRAM (AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED), mapped and bound in the GPU's VM -> its number, or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_VRAM")
                   (amdgpu-const "AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED")
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))

(defun am-bo-av (size)
  "PR 10: a private always-valid buffer in GTT (AMDGPU_GEM_CREATE_VM_ALWAYS_VALID; omitted from per-submit BO list) -> slot or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_GTT")
                   (logior (amdgpu-const "AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED")
                           (amdgpu-const "AMDGPU_GEM_CREATE_COHERENT")
                           (amdgpu-const "AMDGPU_GEM_CREATE_VM_ALWAYS_VALID"))
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE")
                           (amdgpu-const "AMDGPU_VM_PAGE_EXECUTABLE"))))

(defun am-wc-bo-av (size)
  "PR 10: a private always-valid write-combined buffer in GTT (VM_ALWAYS_VALID) -> slot or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_GTT")
                   (logior (amdgpu-const "AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED")
                           (amdgpu-const "AMDGPU_GEM_CREATE_CPU_GTT_USWC")
                           (amdgpu-const "AMDGPU_GEM_CREATE_VM_ALWAYS_VALID"))
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))

(defun am-vram-bo-av (size)
  "PR 10: a private always-valid render target in VRAM (NO_CPU_ACCESS | VM_ALWAYS_VALID) -> slot or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_VRAM")
                   (logior (amdgpu-const "AMDGPU_GEM_CREATE_NO_CPU_ACCESS")
                           (amdgpu-const "AMDGPU_GEM_CREATE_VM_ALWAYS_VALID"))
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))

(defun am-vram-mapped-bo-av (size)
  "PR 10: a private always-valid CPU-visible write-combined buffer in VRAM (VM_ALWAYS_VALID) -> slot or -1"
  (declare (type u64 size))
  (amdgpu-bo-alloc (am-device) size (amdgpu-const "AMDGPU_GEM_DOMAIN_VRAM")
                   (logior (amdgpu-const "AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED")
                           (amdgpu-const "AMDGPU_GEM_CREATE_VM_ALWAYS_VALID"))
                   (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE") (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))

(defun am-fill-ensure ()
  "the fills' target and readback, made when first needed, and their addresses for the copy -> 1 or 0"
  (when (/= *am-fill-out* 0) (return-from am-fill-ensure 1))
  (let* ((target (block-open +am-card+ +am-target-bytes+ +block-card+ 0))
         (out (if (= target 0) 0 (block-open +am-card+ +am-target-bytes+ +block-direct+ 1))))
    (declare (type u32 target out))
    (when (= out 0)
      (when (/= target 0) (block-close +am-card+ target))
      (return-from am-fill-ensure 0))
    (setq *am-fill-target* target *am-fill-out* out)
    ;; the copy's arguments never change: the target, then the readback
    (am-args-set64 +am-copy-args+ (block-address +am-card+ target))
    (am-args-set64 (+ +am-copy-args+ 8) (block-address +am-card+ out))
    1))
(defun am-args-set64 (at v)
  (declare (type u32 at) (type u64 v))
  (block-write32 +am-card+ +am-args+ at (wrap 32 v))
  (block-write32 +am-card+ +am-args+ (+ at 4) (wrap 32 (ash v -32)))
  nil)

(defun am-gpu-open ()
  "the card, its channel, the blocks (the fills' unless elided) and the kernels in theirs -> 1, or 0 (said why)"
  (setq *am-fill-target* 0 *am-fill-out* 0 *am-ib-at* 0)
  (when (or (= (card-open +am-card+ +any-place+) 0)
            (= (channel-open +am-card+ +work-compute+ +am-ib-bytes+) 0)
            (/= (block-open +am-card+ +am-small-bytes+ +block-direct+ 0) +am-code+)
            (/= (block-open +am-card+ +am-small-bytes+ +block-direct+ 1) +am-args+)
            (and (= (am-fill-needed-p) 1) (= (am-fill-ensure) 0)))
    (host-write-string "present: clears are not drawn: ")
    (card-say-refusal +am-card+)
    (host-newline)
    (card-close +am-card+)
    (return-from am-gpu-open 0))
  (dotimes (i (am-kernel-len)) (block-write32 +am-card+ +am-code+ (* i 4) (aref *am-kernel* i)))
  (dotimes (i (am-copy-len)) (block-write32 +am-card+ +am-code+ (+ +am-copy-at+ (* i 4)) (aref *am-copy* i)))
  (host-write-string "present: on the amdgpu (its render node): ")
  (card-say +am-card+)
  (host-write-string "; the RSX's clears filled by the GPU, its draws not yet")
  (host-newline)
  1)

(defun present-open (width height mode)
  "the platform's screen: MODE 0 a window if there is a display, 1 a window, 2 offscreen -> 0, or negative"
  (declare (type u32 width height mode))
  (when (= *am-open* 1)
    (return-from present-open 0))
  (let ((r (host-scr-open width height (logand mode 3))))
    (declare (type s32 r))
    (unless (= r 0)
      (return-from present-open r)))
  (setq *am-open* 1 *am-screen* 1 *am-frames* 0)
  (setf (pr-open *present*) 1 (pr-frames *present*) 0)
  (setq *am-gpu* (am-gpu-open))
  0)

(defun present-am-gpu () "1 while the GPU takes jobs" *am-gpu*)

(defun am-gpu-failed ()
  "the GPU turned off for the run"
  (setq *am-gpu* 0 *am-failed* (+ *am-failed* 1))
  (host-write-string "present: the amdgpu job failed: the GPU is off for the rest of the run")
  (host-newline)
  0)

(defun am-groups (n) (declare (type u32 n)) (floor (+ n (- +am-group+ 1)) +am-group+))

(defun am-put (bytes)
  "the word buffer's first BYTES behind the job's packets"
  (declare (type u32 bytes))
  (am-words-put +am-card+ 1 *am-ib-at* 0 (ash bytes -2))
  (setq *am-ib-at* (+ *am-ib-at* bytes))
  nil)
(defmacro am-dispatch (program arguments vgprs sgprs groups local-x &optional (float-mode #xC0))
  "GROUPS groups of the program at PROGRAM of the kernels' block, its arguments at ARGUMENTS of theirs, and the wait for them"
  `(let ((program (+ (block-address +am-card+ +am-code+) ,program)) (arguments (+ (block-address +am-card+ +am-args+) ,arguments)))
     (declare (type u64 program arguments))
     (am-put (rdna-cp-dispatch-body am-words-set32 0 program arguments ,vgprs ,sgprs ,groups ,local-x ,float-mode))))

(defun am-run ()
  "the job submitted and waited for, a second at most -> 1, or 0 (said why, the GPU off)"
  (let ((align (work-align +am-card+)))
    (declare (type u32 align))
    (loop while (/= (logand *am-ib-at* (- align 1)) 0)
          do (block-write32 +am-card+ 1 *am-ib-at* +pm4-nop-1dw+)
             (setq *am-ib-at* (+ *am-ib-at* 4)))
    (setq *am-jobs* (+ *am-jobs* 1))
    (let* ((value (submit +am-card+ +work-compute+ 1 0 *am-ib-at*))
           (end (if (= value 0) +wait-dead+ (wait +am-card+ +work-compute+ value 1000))))
      (declare (type u64 value) (type u32 end))
      (setq *am-job-bytes* *am-ib-at* *am-ib-at* 0)
      (when (= end +wait-passed+) (return-from am-run 1))
      (host-write-string "present: ")
      (cond ((= value 0) (card-say-refusal +am-card+))
            ((= end +wait-late+) (host-write-string "the card did not end its work in a second"))
            (t (host-write-string "the card's work has no end: errno ") (host-write-udec (wait-reason +am-card+))))
      (host-newline)
      (am-gpu-failed))))

(defun am-submit ()
  "the frame's job finished, submitted and waited for, its clears written to guest memory -> 1, or 0 (a failure:
   the GPU off). Nothing recorded: nothing submitted"
  (let ((n *am-batch-n*))
    (declare (type u32 n))
    (when (or (= n 0) (= *am-fill-out* 0))
      (return-from am-submit 1))
    (am-put (rdna-cp-body am-words-set32 0 :compute (event-write :event 7 :index 4)))
    (am-dispatch +am-copy-at+ +am-copy-args+ +am-vgprs+ 16 (am-groups *am-batch-px*) +am-group+)
    (setq *am-batch-n* 0 *am-gpu-copied* (+ *am-gpu-copied* (* 4 *am-batch-px*)) *am-batch-px* 0)
    (when (= (am-run) 0) (return-from am-submit 0))
    (dotimes (c n)
      (let ((w (aref *am-b-w* c)) (at (aref *am-b-at* c)))
        (declare (type u32 w at))
        (dotimes (k (aref *am-b-h* c))
          (block-to-guest +am-card+ *am-fill-out* (* (+ at (* k w)) 4)
                          (wrap 32 (+ (aref *am-b-ea* c) (* k (aref *am-b-pitch* c)))) (* w 4)))
        (setq *am-copied* (+ *am-copied* (* 4 w (aref *am-b-h* c))))))
    1))

(defun am-record (ea pitch w h value)
  "one clear's fill dispatch recorded in the frame's job, over a region of its own (the room checked) -> 1"
  (declare (type u32 ea pitch w h value))
  (let* ((c *am-batch-n*) (at *am-batch-px*) (n (* w h)) (args (* c 16)))
    (declare (type u32 c at n args))
    (am-args-set64 args (+ (block-address +am-card+ *am-fill-target*) (* at 4)))
    (block-write32 +am-card+ +am-args+ (+ args 8) value)
    (am-dispatch 0 args +am-vgprs+ 16 (am-groups n) +am-group+)
    (setf (aref *am-b-ea* c) ea (aref *am-b-pitch* c) pitch (aref *am-b-w* c) w (aref *am-b-h* c) h
          (aref *am-b-at* c) at)
    (setq *am-batch-n* (+ c 1) *am-batch-px* (+ at (* (am-groups n) +am-group+)))
    1))

(defun am-fits (n)
  "1 when a clear of N pixels fits in the frame's job as it is"
  (declare (type u32 n))
  (if (and (< *am-batch-n* *am-batch-max*)
           (<= (+ *am-batch-px* (* (am-groups n) +am-group+)) +am-target-pixels+)
           (<= (+ *am-ib-at* 256 +am-ib-reserve+) +am-ib-bytes+))
      1 0))

(defun present-am-submit ()
  "the frame's end: its clears submitted as one job and written to guest memory -> 1, or 0 (a failure)"
  (if (= *am-gpu* 0) 0 (am-submit)))

(defun present-am-fill-guest (ea pitch width height value)
  "WIDTH x HEIGHT pixels of 4 bytes, VALUE each (little-endian: its low byte first in memory), at guest EA,
   rows PITCH bytes apart: recorded in the frame's job, written to guest memory at the frame's end
   (PRESENT-AM-SUBMIT) -> 1, or 0 (no GPU, a row longer than the target, or a failure)"
  (declare (type u32 ea pitch width height value))
  (when (or (= *am-gpu* 0) (= width 0) (= height 0) (> width *am-job-pixels*))
    (return-from present-am-fill-guest 0))
  (when (= (am-fill-ensure) 0)
    (return-from present-am-fill-guest 0))
  (let ((rows (floor *am-job-pixels* width)) (y 0))
    (declare (type u32 rows y))
    (loop while (< y height)
          do (let ((r (min rows (- height y))))
               (declare (type u32 r))
               (when (= (am-fits (* r width)) 0)
                 ;; the frame's job is full: submitted now, early
                 (setq *am-early* (+ *am-early* 1))
                 (when (= (am-submit) 0)
                   (return-from present-am-fill-guest 0)))
               (am-record (wrap 32 (+ ea (* y pitch))) pitch width r value)
               (setq y (+ y r)))))
  (setq *am-fills* (+ *am-fills* 1) *am-pixels* (+ *am-pixels* (* width height)))
  1)

(defconstant +am-user-at+ 1024 "a guest's compute kernel's offset in the kernels' block (dx12rdna.lisp), 3072 bytes at most")
(defconstant +am-user-words+ 768 "its dwords at most")
(defconstant +am-io-at+ 3584 "its io words' offset in the arguments' block: its inputs, then its result")
(defconstant +am-kernarg-at+ 3712 "its grvrdna kernarg's offset in the same: binding 0 VA -> io words (+am-io-at+)")
(declaim (type u64 *am-computes*))
(defparameter *am-computes* 0 "a guest's compute kernels run")

(defun present-am-compute (code n vgprs float-mode inputs nin out-ea)
  "a guest's compute kernel (N dwords of CODE, VGPRS of them, made at build time: grvrdna.lisp's wave32 ABI)
   run as one job of one lane, with FLOAT-MODE (COMPUTE_PGM_RSRC1's: the mode it was proved under): its io
   words the NIN words of INPUTS, then its result, at binding 0 (+AM-IO-AT+, pointed to by the kernarg at
   +AM-KERNARG-AT+); the result goes to guest memory at OUT-EA (4 bytes). The frame's clears recorded before
   it are submitted first, so the guest's order is kept -> 1, or 0 (no GPU, a kernel larger than its room or
   more than 8 inputs, or a failure)"
  (declare (type (simple-array u32 (768)) code) (type (simple-array u32 (8)) inputs)
           (type u32 n vgprs float-mode nin out-ea))
  (when (or (= *am-gpu* 0) (> n +am-user-words+) (> nin 8))
    (return-from present-am-compute 0))
  (when (= (am-submit) 0)
    (return-from present-am-compute 0))
  (dotimes (i n)
    (block-write32 +am-card+ +am-code+ (+ +am-user-at+ (* i 4)) (aref code i)))
  (dotimes (i 9)
    (block-write32 +am-card+ +am-args+ (+ +am-io-at+ (* i 4)) (if (< i nin) (aref inputs i) 0)))
  (am-args-set64 +am-kernarg-at+ (+ (block-address +am-card+ +am-args+) +am-io-at+))
  (dotimes (i 11)
    (am-args-set64 (+ +am-kernarg-at+ 8 (* i 8)) 0))
  (am-dispatch +am-user-at+ +am-kernarg-at+ vgprs 102 1 1 float-mode)
  (when (= (am-run) 0) (return-from present-am-compute 0))
  (block-to-guest +am-card+ +am-args+ (+ +am-io-at+ (* nin 4)) out-ea 4)
  (setq *am-computes* (+ *am-computes* 1) *am-copied* (+ *am-copied* 4))
  1)

(defun present-am-status ()
  "the GPU's counts, a line"
  (host-write-string "present: amdgpu: ")
  (host-write-string (if (= *am-gpu* 1) "on" "off"))
  (host-write-string ", fills ") (host-write-udec *am-fills*)
  (host-write-string ", submissions ") (host-write-udec *am-jobs*)
  (host-write-string " (early ") (host-write-udec *am-early*) (host-write-string ")")
  (host-write-string ", pixels ") (host-write-udec *am-pixels*)
  (host-write-string ", bytes copied by the GPU to the readback ") (host-write-udec *am-gpu-copied*)
  (host-write-string ", by the CPU to guest memory ") (host-write-udec *am-copied*)
  (when (> *am-computes* 0)
    (host-write-string ", a guest's compute kernels run ") (host-write-udec *am-computes*))
  (host-write-string ", failed ") (host-write-udec *am-failed*)
  (host-write-string ", frames shown ") (host-write-udec *am-frames*)
  (host-write-string " (in place ") (host-write-udec *am-in-place*) (host-write-string ")")
  (host-newline)
  nil)

(defun present-video-mode (width height aspect-w aspect-h)
  "the console's output mode: the screen takes each picture's size"
  (declare (type u32 width height aspect-w aspect-h) (ignore width height aspect-w aspect-h))
  nil)

(defun present-poll ()
  "1 once the window was asked to close"
  (if (= *am-screen* 1) (if (= (host-scr-poll) 1) 1 0) 0))

(defun present-picture (width height)
  "begin a WIDTH x HEIGHT picture -> 1, or 0 when the presenter is closed or the picture is empty or
   larger than 1920 x 1080 pixels"
  (declare (type u32 width height))
  (if (or (= *am-open* 0) (= width 0) (= height 0) (> width 1920) (> (* width height) +am-pic-max+))
      0
      (progn (setq *am-pic-w* width *am-pic-h* height) 1)))

(defmacro present-picture-put (i rgba)
  "pixel I of the picture (rows packed): R in the low byte, alpha in the top"
  `(setf (aref *am-pic* ,i) (wrap 32 ,rgba)))

(defun present-picture-guest (ea)
  "the picture's pixels from guest memory at EA, R G B A bytes, rows packed"
  (declare (type u32 ea))
  (dotimes (i (* *am-pic-w* *am-pic-h*))
    (setf (aref *am-pic* i) (mem-read 32 (wrap 32 (+ ea (* 4 i))) :le)))
  nil)

(defun am-screen-show (w h)
  (declare (type u32 w h))
  (setq *am-shown-w* w *am-shown-h* h *am-frames* (+ *am-frames* 1))
  (setf (pr-frames *present*) *am-frames*)
  (when (= *am-screen* 1)
    (host-scr-show w h))
  nil)

(defun present-show-guest (ea width height pitch fourcc buf)
  "display buffer BUF of guest memory, WIDTH x HEIGHT at EA, rows of PITCH bytes, its pixels the DRM format FOURCC,
   shown in place by the screen (the window samples guest memory: no copy) -> 1, or 0: the caller shows it as a
   picture"
  (declare (type u32 ea width height pitch fourcc buf))
  (if (and (= *am-open* 1) (= *am-screen* 1) (= (host-scr-guest ea width height pitch fourcc buf) 1))
      (progn
        (setq *am-shown-w* width *am-shown-h* height *am-frames* (+ *am-frames* 1) *am-in-place* (+ *am-in-place* 1))
        (setf (pr-frames *present*) *am-frames*)
        1)
      0))

(defmacro maybe-touch-overlay-am (w h (idx col) &body body)
  (let ((sym (and (find-package :lib) (find-symbol "TOUCH-OVERLAY-PUT" :lib))))
    (if sym `(,sym ,w ,h (,idx ,col) ,@body) nil)))

(defun present-show ()
  "the picture to the screen"
  (when (= *am-open* 1)
    (host-scr-begin *am-pic-w* *am-pic-h*)
    (dotimes (i (* *am-pic-w* *am-pic-h*))
      (host-scr-put i (aref *am-pic* i)))
    (maybe-touch-overlay-am *am-pic-w* *am-pic-h* (idx col)
      (host-scr-put idx col))
    (am-screen-show *am-pic-w* *am-pic-h*))
  nil)

(defun present-show-black ()
  "a black picture of the size shown last (a display turned off)"
  (when (= *am-open* 1)
    (host-scr-begin *am-shown-w* *am-shown-h*)
    (dotimes (i (* *am-shown-w* *am-shown-h*))
      (host-scr-put i #xFF000000))
    (am-screen-show *am-shown-w* *am-shown-h*))
  nil)

(defun present-shot (path)
  "the picture shown last as a PPM file at PATH -> 0, or negative"
  (declare (type string path))
  (cond ((= *am-open* 0) -1)
        ((= *am-screen* 0) -2)
        ((= (host-scr-dump path) 0) 0)
        (t -2)))

(declaim (notinline present-pair-summary present-am-raster-close present-am-3d-close))
(defun present-pair-summary ()
  "the machine's pair summary, overridden by the machine when it has one"
  nil)
(defun present-am-raster-close ()
  "overridden by amraster.lisp to print raster counts and release raster BOs on close"
  nil)
(defun present-am-3d-close ()
  "overridden by am3d.lisp to flush/release 3D compute rasterizer BOs on close"
  nil)

(defun present-close ()
  "the summary; the GPU's buffers, context and node closed; the screen closed"
  (when (= *am-open* 1)
    (present-am-submit)
    (present-am-status)
    (present-am-raster-close)
    (present-am-3d-close)
    (present-pair-summary)
    (card-close +am-card+)
    (when (= *am-screen* 1) (host-scr-close))
    (setq *am-open* 0 *am-screen* 0 *am-gpu* 0 *am-fill-target* 0 *am-fill-out* 0)
    (setf (pr-open *present*) 0))
  nil)

;;; ---- guest-agnostic compute-only core:gfx stream replay & kernel dispatch ----

(declaim (type u64 *am-gfx-clears* *am-gfx-clears-refused* *am-gfx-draws-refused* *am-gfx-dispatches*)
         (type u32 *am-gfx-said*)
         (type (simple-array u32 (8)) *am-gfx-in*))
(defvar *am-gfx-clears* 0)
(defvar *am-gfx-clears-refused* 0)
(defvar *am-gfx-draws-refused* 0)
(defvar *am-gfx-dispatches* 0)
(defvar *am-gfx-said* 0)
(defvar *am-gfx-in* (make-array 8 :element-type 'u32 :initial-element 0))

(defun present-am-gfx-reset ()
  (setq *am-gfx-clears* 0 *am-gfx-clears-refused* 0 *am-gfx-draws-refused* 0
        *am-gfx-dispatches* 0 *am-gfx-said* 0)
  0)

(defun present-am-gfx-say-once (bit text)
  (declare (type u32 bit))
  (when (= (logand *am-gfx-said* bit) 0)
    (setq *am-gfx-said* (logior *am-gfx-said* bit))
    (host-write-string text) (host-newline))
  0)

(defun present-am-gfx-refuse-clear (bit text)
  (declare (type u32 bit))
  (setq *am-gfx-clears-refused* (+ *am-gfx-clears-refused* 1))
  (present-am-gfx-say-once bit text))

(defun present-am-gfx-refuse-draw (text)
  (setq *am-gfx-draws-refused* (+ *am-gfx-draws-refused* 1))
  (present-am-gfx-say-once 1 text))

(defun present-am-gfx-dispatch (code n vgprs float-mode nin w0 w1 out-ea)
  "Dispatch a compiled compute kernel with W0 W1 (NIN inputs) writing its result to guest OUT-EA -> 1 or 0."
  (declare (type (simple-array u32 (768)) code) (type u32 n vgprs float-mode nin w0 w1 out-ea))
  (setf (aref *am-gfx-in* 0) w0 (aref *am-gfx-in* 1) w1)
  (let ((r (present-am-compute code n vgprs float-mode *am-gfx-in* nin out-ea)))
    (declare (type u32 r))
    (when (= r 1) (setq *am-gfx-dispatches* (+ *am-gfx-dispatches* 1)))
    r))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun am-ops-inputs (ops)
    (let ((defs nil) (ins nil))
      (dolist (o ops (length ins))
        (dolist (a (fifth o))
          (unless (or (integerp a) (member a defs) (member a ins)) (push a ins)))
        (push (first o) defs)))))

(defmacro present-am-define-compute-kernel (var count-name vgprs-name inputs-name op-lambda ops)
  "Compile SSA OPS via grv-ops + OP-LAMBDA -> grvrdna-compile into static 768-dword array VAR."
  (let ((n-in (am-ops-inputs ops))
        (s-gl2 (intern "*GRV-GROUP-LOG2*" :isel)) (s-rst (intern "GRV-RESET" :isel))
        (s-ops (intern "GRV-OPS" :isel)) (s-cmp (intern "GRVRDNA-COMPILE" :isel))
        (s-why (intern "*GRVRDNA-WHY*" :isel)) (s-wk (intern "*GRVRDNA-WHY-KIND*" :isel))
        (s-cd (intern "*RD-CODE*" :isel)) (s-pc (intern "*RD-PC*" :isel))
        (s-vg (intern "*GRVRDNA-VGPRS*" :isel)))
    `(progn
       (declaim (type (simple-array u32 (768)) ,var))
       (defvar ,var
         (let ((a (make-array 768 :element-type 'u32 :initial-element 0)) (,s-gl2 0))
           (,s-rst)
           (,s-ops ,ops ,op-lambda)
           (let ((n (,s-cmp)))
             (when (= n 0) (error "amframe: no RDNA kernel for ~S (why ~D, kind ~D)" ',ops ,s-why ,s-wk))
             (when (> n 768) (error "amframe: kernel of ~S is ~D dwords, 768 max" ',ops n))
             (dotimes (i n a) (setf (aref a i) (aref ,s-cd i))))))
       (defconstant ,count-name ,s-pc)
       (defconstant ,vgprs-name ,s-vg)
       (defconstant ,inputs-name ,n-in))))

(defmacro present-am-gfx-flush (dg clear-serial-place draw-serial-place
                                t-ea t-pitch t-w t-h t-fmt format-ok-fn pack-clear-fn
                                no-target-msg bad-fmt-msg draw-msg)
  "Flush any pending core:gfx clear (via present-am-fill-guest) or draw (refused) on the compute-only amdgpu host."
  `(let* ((dg ,dg) (cs (core:gfx-clear-serial dg)) (ds (core:gfx-draw-serial dg)))
     (declare (type u32 cs ds))
     (when (/= cs ,clear-serial-place)
       (setf ,clear-serial-place cs)
       (when (/= (logand (core:gfx-clear-aspects dg) 1) 0)
         (let* ((att (core:gfx-clear-attachment dg))
                (fmt (if (< att 8) (aref ,t-fmt att) 0))
                (tw (if (< att 8) (aref ,t-w att) 0)) (th (if (< att 8) (aref ,t-h att) 0))
                (x (max 0 (core:gfx-clear-x dg))) (y (max 0 (core:gfx-clear-y dg)))
                (w (if (= (core:gfx-clear-width dg) 0) tw (core:gfx-clear-width dg)))
                (h (if (= (core:gfx-clear-height dg) 0) th (core:gfx-clear-height dg))))
           (declare (type u32 att fmt tw th w h) (type s32 x y))
           (cond
             ((or (= tw 0) (= th 0)) (present-am-gfx-refuse-clear 4 ,no-target-msg))
             ((= (,format-ok-fn fmt) 0) (present-am-gfx-refuse-clear 2 ,bad-fmt-msg))
             (t (let ((cw (if (>= x tw) 0 (min w (- tw x)))) (ch (if (>= y th) 0 (min h (- th y)))))
                  (declare (type u32 cw ch))
                  (when (and (> cw 0) (> ch 0))
                    (if (= (present-am-fill-guest
                            (wrap 32 (+ (aref ,t-ea att) (* y (aref ,t-pitch att)) (* x 4)))
                            (aref ,t-pitch att) cw ch
                            (,pack-clear-fn fmt (core:gfx-clear-r dg) (core:gfx-clear-g dg)
                                            (core:gfx-clear-b dg) (core:gfx-clear-a dg))) 1)
                        (setq *am-gfx-clears* (+ *am-gfx-clears* 1))
                        (setq *am-gfx-clears-refused* (+ *am-gfx-clears-refused* 1))))))))))
     (when (/= ds ,draw-serial-place)
       (setf ,draw-serial-place ds)
       (present-am-gfx-refuse-draw ,draw-msg))
     0))
