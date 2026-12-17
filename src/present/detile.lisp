;;;; detile.lisp - a texture layout's detile shader, written from the machine's own offset function.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GPU that lays its textures out in tiles describes the layout once: a
;;;; lane function (core DEFLANE) from a byte's place (x its byte in the row,
;;;; y its row, z its slice) and the layout's own words to the byte's offset
;;;; in the guest's bytes (the Switch's MX-BL-OFFSET, src/dev/gpu/nvgpu/gob.lisp).
;;;; DEFINE-DETILE makes the compute shader that lays such a texture out in
;;;; packed rows from that function's body, through SX (sx.lisp): no layout
;;;; is written here, and none is done on the CPU. This is the Vita's way
;;;; (docs/texfmt.md, "Layouts": one integer form is both the CPU's function
;;;; and, through SX, the presenter's compute shader, src/present/gxm.lisp),
;;;; with the form kept by core DEFLANE.
;;;;
;;;; DETILE-FORM puts a lane's body into the terms of SX before SX reads it:
;;;; a call of a lane is its body with the arguments put in; a constant
;;;; +NAME+ is (sx-const +NAME+); (wrap n x) is x for n of 32 or more (every
;;;; operation is modulo 2^32) and a mask below; let* is let, progn its last
;;;; form, declarations go; (ash x k) by a form is (shl x k), or (shr x k)
;;;; for k = (- e) (a lane names a right shift by a form so); truncate and
;;;; rem of values that are not negative are OpSDiv and OpSRem.
;;;;
;;;;   (define-detile name lane n)   NAME, the dispatch of LANE's shader; LANE
;;;;                                 takes (x y z) and N words of its own
;;;;   (detile-reserve p src-bytes out-bytes)
;;;;                                 a block of the upload space -> its offset
;;;;                                 AT, or #xFFFFFFFF when it has no room: the
;;;;                                 caller puts the guest's bytes at AT + 64
;;;;   (name p at row-bytes rows word e1 .. eN)
;;;;                                 the shader over the last block reserved
;;;;                                 -> the offset of the packed rows (for
;;;;                                 host-vkp-texture-copy), or #xFFFFFFFF when
;;;;                                 the shader cannot be made
;;;;   (name-close p)                its pipeline destroyed (the device closes)
;;;;
;;;; The block at a dynamic offset of set 1 binding 2 (words): 0 the output
;;;; words, 1 the source's first word (16), 2 the output's first word, 3 the
;;;; bytes of a packed row, 4 the rows of a slice, 5 the last word a read may
;;;; take, 6 invocations a row of the dispatch, 7 1 when four bytes of the
;;;; output that start at a multiple of 4 are four bytes of the source that
;;;; do (the word path: one offset, one load; else four of each), 8 on the
;;;; layout's own words. Word w of the output is byte 4w (to 4w + 3) of the
;;;; packed rows: x = i rem row-bytes, y = (i / row-bytes) rem rows, z =
;;;; i / (row-bytes rows).
;;;;
;;;; The bound: a block is at most 16 MiB (the window of binding 2,
;;;; GCN_DATA_BYTES), so each offset the shader works out is less than 2^24,
;;;; and SX's 32-bit arithmetic gives the lane's exact value: its +, *, left
;;;; shifts, AND and OR are the same modulo 2^32 as in 64 bits, and its right
;;;; shifts take only the place and the layout's words, each less than 2^31.
;;;; A texture past the bound is the caller's to refuse.

(in-package :present)

(defun detile-div (a b)
  "A / B (ids of values that are not negative)"
  (declare (type u32 a b))
  (isa.spirv:spv-op *present-spv* OpSDiv *sx-i32* :new a b))

(defun detile-rem (a b)
  (declare (type u32 a b))
  (if (sx-op-banned-p "OpSRem")
      (let* ((q (isa.spirv:spv-op *present-spv* OpSDiv *sx-i32* :new a b))
             (p (isa.spirv:spv-op *present-spv* OpIMul *sx-i32* :new q b)))
        (isa.spirv:spv-op *present-spv* OpISub *sx-i32* :new a p))
      (isa.spirv:spv-op *present-spv* OpSRem *sx-i32* :new a b)))

(defun detile-store (index value)
  "word INDEX (an i32 id) of the block := VALUE"
  (declare (type u32 index value))
  (isa.spirv:spv-op *present-spv* OpStore
                    (isa.spirv:spv-op *present-spv* OpAccessChain *sx-p-param* :new *sx-params* (sx-const 0) index)
                    value)
  nil)

;;; ---- the blocks and the shader -------------------------------------------------------------------------------

(defconstant +detile-window+ #x1000000) ; the bytes of binding 2's window: a block's most

(declaim (type u32 *detile-out* *detile-dst*))
(defparameter *detile-out* 0)           ; the last block's output words
(defparameter *detile-dst* 0)           ; and its output's first word

(defun detile-reserve (p src-bytes out-bytes)
  "a block of the upload space for SRC-BYTES of the guest's and OUT-BYTES of packed rows -> its offset, or
   #xFFFFFFFF when the frame's upload space or the window has no room"
  (declare (type present p) (type u32 src-bytes out-bytes))
  (let* ((at (logand (+ (pr-upload p) 255) (lognot 255)))
         (src-words (floor (+ src-bytes 3) 4))
         (dst (logand (+ 16 src-words 3) (lognot 3)))  ; 16 bytes aligned, for any texel's copy
         (out-words (floor (+ out-bytes 3) 4))
         (end (* 4 (+ dst out-words))))
    (declare (type u32 at src-words dst out-words end))
    (when (or (> (+ src-bytes 64) +detile-window+) (> out-bytes +detile-window+) (> end +detile-window+)
              (> (+ at end) (pr-upload-size p)) (> at (- (pr-upload-size p) +detile-window+)))
      (return-from detile-reserve #xFFFFFFFF))
    (setf (pr-upload p) (+ at end) *detile-out* out-words *detile-dst* dst)
    (host-vkp-put32 at out-words)
    (host-vkp-put32 (+ at 4) 16)
    (host-vkp-put32 (+ at 8) dst)
    (host-vkp-put32 (+ at 20) (max 16 (+ 15 src-words)))
    at))

(defun detile-begin-head ()
  "the compute module's head up to ExecutionMode (block at set 1 binding 2, invocation id, 64/wg) -> main id"
  (let ((m *present-spv*))
    (present-spv-clear m)
    (sx-reset-tables)
    (isa.spirv:spv-op m OpCapability 'Shader)
    (isa.spirv:spv-op m OpMemoryModel 'Logical 'GLSL450)
    (let ((main (isa.spirv::spv-id m)))
      (setq *sx-void* (isa.spirv:spv-op m OpTypeVoid :new)
            *sx-i32* (isa.spirv:spv-op m OpTypeInt :new 32 1)
            *sx-u32* (isa.spirv:spv-op m OpTypeInt :new 32 0)
            *sx-bool* (isa.spirv:spv-op m OpTypeBool :new))
      (setq *sx-v3u* (isa.spirv:spv-op m OpTypeVector :new *sx-u32* 3))
      (let* ((fn (isa.spirv:spv-op m OpTypeFunction :new *sx-void*))
             (rt (isa.spirv:spv-op m OpTypeRuntimeArray :new *sx-i32*))
             (st (isa.spirv:spv-op m OpTypeStruct :new rt))
             (pst (isa.spirv:spv-op m OpTypePointer :new 'Uniform st))
             (pgid (isa.spirv:spv-op m OpTypePointer :new 'Input *sx-v3u*)))
        (setq *sx-main-fn-ty* fn
              *sx-p-param* (isa.spirv:spv-op m OpTypePointer :new 'Uniform *sx-i32*)
              *sx-params* (isa.spirv:spv-op-in m :types OpVariable pst :new 'Uniform)
              *sx-gid* (isa.spirv:spv-op-in m :types OpVariable pgid :new 'Input))
        (isa.spirv:spv-op m OpDecorate rt 'ArrayStride 4)
        (isa.spirv:spv-op m OpMemberDecorate st 0 'Offset 0)
        (isa.spirv:spv-op m OpDecorate st 'BufferBlock)
        (isa.spirv:spv-op m OpDecorate *sx-params* 'DescriptorSet 1)
        (isa.spirv:spv-op m OpDecorate *sx-params* 'Binding 2)
        (isa.spirv:spv-op m OpDecorate *sx-gid* 'BuiltIn 'GlobalInvocationId)
        (isa.spirv:spv-op m OpEntryPoint 'GLCompute main "main" *sx-gid*)
        (isa.spirv:spv-op m OpExecutionMode main 'LocalSize 64 1 1))
      main)))

(defun detile-begin-main (main)
  "start MAIN's entry function body and label"
  (declare (type u32 main))
  (let ((m *present-spv*))
    (isa.spirv:spv-op m OpFunction *sx-void* main 'None *sx-main-fn-ty*)
    (isa.spirv:spv-op m OpLabel :new))
  main)

(defun detile-begin ()
  "the compute module's head: the block at set 1 binding 2, the invocation's id, 64 a workgroup"
  (let ((main (detile-begin-head)))
    (detile-begin-main main)))

(defun detile-pipeline-of (p)
  "the module built since DETILE-BEGIN, ended, as a compute pipeline -> its handle, 0 on failure"
  (declare (type present p))
  (sx-end)
  (let* ((m *present-spv*) (words *present-spv-words*) (n (isa.spirv:spv-finish m words #x00010000)) (pipe 0))
    (declare (type u32 n) (type u64 pipe))
    (unless (= n 0)
      (let* ((a *present-arena*) (code (vk-alloc a "uint32_t" n)))
        (unless (= (vka-overflow a) 1)
          (dotimes (i n) (vk-set a "uint32_t" (vk-elt "uint32_t" code i) (aref words i)))
          (let ((module (vk-emit-shader-module a (pr-device p) code (* 4 n))))
            (unless (= module 0)
              (setq pipe (host-vkp-compute-pipeline module))
              ;; the pipeline keeps what it needs of the module
              (host-vk-destroy-shader-module (pr-device p) module 0))))
        (vka-reset a)))
    pipe))

(defun detile-run (p pipe at row-bytes rows word)
  "PIPE over the last block DETILE-RESERVE gave, at AT (its words 8 on from the caller) -> the packed rows' offset"
  (declare (type present p) (type u64 pipe) (type u32 at row-bytes rows word))
  (let* ((out-words (max 1 *detile-out*)) (groups (floor (+ out-words 63) 64))
         (gx (min groups 32768)) (gy (floor (+ groups gx -1) gx)))
    (declare (type u32 out-words groups gx gy))
    (host-vkp-put32 (+ at 12) row-bytes)
    (host-vkp-put32 (+ at 16) rows)
    (host-vkp-put32 (+ at 24) (* 64 gx))
    (host-vkp-put32 (+ at 28) word)
    (present-end-pass p)
    (host-vkp-compute-dispatch pipe at 0 0 gx gy 1)
    (+ at (* 4 *detile-dst*))))

;; (define-detile name lane n): NAME, the dispatch of the detile shader of LANE, a lane function of (x y z) and N
;; words of its layout; its pipeline made at first use (*NAME-PIPE*)
(defmacro define-detile (name lane n)
  (let ((pipe (intern (format nil "*~A-PIPE*" (symbol-name name)) (symbol-package name)))
        (body (intern (format nil "~A-BODY" (symbol-name name)) (symbol-package name)))
        (close (intern (format nil "~A-CLOSE" (symbol-name name)) (symbol-package name)))
        (es (loop for k below n collect (intern (format nil "E~D" k) :present))))
    `(progn
       (declaim (type u64 ,pipe))
       (defparameter ,pipe 0)
       ,(detile-body-defun body lane es)
       (defun ,close (p)
         (declare (type present p))
         (unless (= ,pipe 0) (host-vk-destroy-pipeline (pr-device p) ,pipe 0))
         (setq ,pipe 0)
         nil)
       (defun ,name (p at row-bytes rows word ,@es)
         "the detile shader over the block at AT (DETILE-RESERVE) -> the packed rows' offset, or #xFFFFFFFF"
         (declare (type present p) (type u32 at row-bytes rows word ,@es))
         (when (= ,pipe 0)
           (detile-begin)
           (,body)
           (setq ,pipe (detile-pipeline-of p)))
         (if (= ,pipe 0)
             #xFFFFFFFF
             (progn
               ,@(loop for e in es for k from 8 collect `(host-vkp-put32 (+ at ,(* 4 k)) ,e))
               (detile-run p ,pipe at row-bytes rows word)))))))
