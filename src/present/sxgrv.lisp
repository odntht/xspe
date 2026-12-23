;;;; sxgrv.lisp - shader expressions built as grv nodes: SX's sink where the GPU host is not Vulkan.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; SX (sx.lisp) writes the presenter's shader forms as SPIR-V for the Vulkan host. A build whose GPU host
;;;; is a raw GPU (i915, Adreno, amdgpu) loads this file in its place: the same forms become nodes of grv,
;;;; the run-time RVSDG of src/isel/grv.lisp, which the back end lowers. The choice is the build's
;;;; (src/present/files.cmake), never made at run time: no SPIR-V is in such a kit.
;;;;
;;;;   (sx form)  -> the node of FORM, at expansion time a nest of grv calls
;;;;
;;;; Forms, as sx.lisp's on 32-bit and 64-bit integers, bools, f32 and f64: integers, symbols (nodes),
;;;; + - * logand logior logxor lognot, (ash x k) of a literal K, (shl x n) (shr x n) (lsr x n) by a node
;;;; (shr arithmetic), (truncate a b) and (rem a b) (signed), < <= > >= = /= (signed; a bool), and or not,
;;;; (if c a b), min max (signed), (clamp x lo hi), let, (i64 x) (u64 x) (i32 x), (f32 x) (f64 x) (bits-f32 x),
;;;; f+ f- f* f/ f< f<= f> f>= f= fmax fabs ffloor floor-i32 floor-i64, (param k), (up k), (mem x y),
;;;; (ldb (byte n p) x) of constant places, and a call of a function that DEFUN-IN-PLACE defines, read as its body.
;;;;
;;;; Bindings (4, matching sx.lisp):
;;;;   0  local memory (mem, sx-mem-read/write/and/or): linear u32 words of row stride *SX-MEM-W*
;;;;   1  the parameter block (param): byte offset is word 0 of the dispatch's constants, words 0..6 are
;;;;      words 1..7 of the constants as well; any other K is a load of binding 1
;;;;   2  the output picture (sx-out-write: linear 32-bit pixels of row stride (param :w), R G B X or, with
;;;;      *SX-OUT-BGRX*, B G R X bytes), or codec tables (sxgcd.lisp)
;;;;   3  the upload chunk (up: bulk data, word K at byte offset 4 * K)
;;;;
;;;; Memory is ordered per binding (SXG-STATE): SXG-STORE gives a binding its next state, after the loads of
;;;; the state before (grv.lisp's GRV-JOIN of the loads SXG-PEND keeps since); SXG-WHEN-BEGIN and -END make
;;;; a γ whose results are every binding's state (the loads before each end joined first: a store after the γ
;;;; comes after them).
;;;;
;;;; Structured control flow with mutable invocation variables (SX-PRIVATE, SX-LOAD, SX-STORE, SX-CTL-IF/ELSE/END,
;;;; SX-LOOP-ENTER/COND/CONT/EXIT): each private variable holds its current grv node; SX-CTL-IF/ELSE/END builds a γ
;;;; carrying all private variables and binding states; SX-LOOP-ENTER/COND/CONT/EXIT builds a θ carrying them with a
;;;; γ inside on the loop condition so 0-trip loops run 0 body effects while evaluating the condition once per turn.

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(sx define-sx define-sx-params sx-param-index param up i64 i32 shl shr lsr clamp
            bits-f32 f+ f- f* f/ f< f<= f> f>= f= fmax fabs ffloor floor-i32 floor-i64
            sx-begin sx-end sx-gid sx-const sx-param sx-mem-read sx-mem-write sx-mem-and sx-mem-or sx-out-write
            sx-when-begin sx-when-end sx-private sx-load sx-store
            sx-ctl-if sx-ctl-else sx-ctl-end sx-loop-enter sx-loop-cond sx-loop-cont sx-loop-exit
            *sx-mem-w* *sx-mem-h* *sx-mem-bits* *sx-wrote-mem* *sx-wrote-out*
            *sx-vk-raster* *sxg-group-y-log2* *sx-image-io*)))

(defconstant +sxg-bindings+ 4 "the bindings a shader may use: 0 to 3")

(defconstant +sxg-pend+ 31 "the loads of one state kept before they are joined (a join's operands - 1)")

(declaim (type (simple-array u32 (4)) *sxg-state* *sxg-npend*)
         (type (simple-array u32 (128)) *sxg-pend*)
         (type (simple-array u32 (256)) *sxg-saved*)
         (type (simple-array (unsigned-byte 8) (65536)) *sxg-kinds*)
         (type u32 *sxg-depth* *sxg-kinds-hi* *sx-mem-w* *sx-mem-h* *sx-mem-bits*
               *sxg-group-y-log2* *sx-image-io* *sx-vk-raster*)
         (type u8 *sx-wrote-mem* *sx-wrote-out*))
(defvar *sxg-state* (make-array 4 :element-type 'u32 :initial-element 0) "each binding's current state")
(defvar *sxg-pend* (make-array 128 :element-type 'u32 :initial-element 0)
  "each binding's loads of its current state (32 a binding)")
(defvar *sxg-npend* (make-array 4 :element-type 'u32 :initial-element 0))
(defvar *sxg-saved* (make-array 256 :element-type 'u32 :initial-element 0)
  "per open when: its predicate, its then region, the states at its start (6 words a level)")
(defvar *sxg-kinds* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0)
  "float hint per grv node id: 3 f32, 4 f64, else 0 (integer/bool read from *GRV-TYPE* and *GRV-KIND-FLOAT*)")
(defparameter *sxg-depth* 0)
(defparameter *sxg-kinds-hi* 0)
(defparameter *sx-mem-w* 1024 "local memory width in words (power of two)")
(defparameter *sx-mem-h* 4096 "local memory height in rows (power of two)")
(defparameter *sx-mem-bits* 32 "local memory texel width in bits")
(defparameter *sxg-group-y-log2* 0 "log2 of Y workgroup dimension (0 for 1D, 3 for 8x8 Vulkan rasterizer)")
(defparameter *sx-image-io* 0 "1: emit 2D storage-image load/store/texel-atomics on bindings 0 and 2 (Vulkan rasterizer)")
(defparameter *sx-vk-raster* 0 "1 when Vulkan raster.lisp is active: SX-BEGIN selects 8x8 workgroups and image I/O")
(defparameter *sx-wrote-mem* 0 "1 when current SX shader writes binding 0 (mem)")
(defparameter *sx-wrote-out* 0 "1 when current SX shader writes binding 2 (out)")

(declaim (type (simple-array u32 (64)) *sxg-vals* *sxg-vtys*)
         (type (simple-array u32 (512)) *sxg-ifs*)
         (type (simple-array u32 (2560)) *sxg-loops*)
         (type (simple-array u32 (32)) *sxg-priv-val* *sxg-priv-ty* *sxg-ctl-tok* *sxg-ctl-n*
               *sxg-lp-tok* *sxg-lp-n* *sxg-lp-cond*)
         (type (simple-array u32 (1024)) *sxg-ctl-save*)
         (type u32 *sxg-nifs* *sxg-nloops* *sxg-npriv* *sxg-ctl-top* *sxg-lp-top*))
(defvar *sxg-vals* (make-array 64 :element-type 'u32 :initial-element 0) "the values a region carries")
(defvar *sxg-vtys* (make-array 64 :element-type 'u32 :initial-element 0) "their types: +GRV-U32+, +GRV-BOOL+, or +GRV-U64+")
(defvar *sxg-ifs* (make-array 512 :element-type 'u32 :initial-element 0)
  "per open if: its predicate, its then region, its else region, the states at its start (8 words a level)")
(defvar *sxg-loops* (make-array 2560 :element-type 'u32 :initial-element 0)
  "per open loop: its region, the states at its start, its N initial values (40 words a level)")
(defvar *sxg-priv-val* (make-array 32 :element-type 'u32 :initial-element 0) "current grv node of each SX-PRIVATE variable")
(defvar *sxg-priv-ty* (make-array 32 :element-type 'u32 :initial-element 0) "grv type of each SX-PRIVATE variable")
(defvar *sxg-ctl-tok* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *sxg-ctl-n* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *sxg-ctl-save* (make-array 1024 :element-type 'u32 :initial-element 0) "saved private values per open SX-CTL-IF (32 a level)")
(defvar *sxg-lp-tok* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *sxg-lp-n* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *sxg-lp-cond* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *sxg-nifs* 0)
(defparameter *sxg-nloops* 0)
(defparameter *sxg-npriv* 0)
(defparameter *sxg-ctl-top* 0)
(defparameter *sxg-lp-top* 0)

(defmacro sxg-node (name &rest operands) `(isel::grv ,name ,@operands))

(defun sxg-begin ()
  "an empty graph; each binding's state its first"
  (dotimes (i *sxg-kinds-hi*) (setf (aref *sxg-kinds* i) 0))
  (isel::grv-reset)
  (dotimes (b +sxg-bindings+) (setf (aref *sxg-state* b) (sxg-node "state0" :imm b) (aref *sxg-npend* b) 0))
  (setq *sxg-depth* 0 *sxg-nifs* 0 *sxg-nloops* 0 *sxg-npriv* 0 *sxg-ctl-top* 0 *sxg-lp-top* 0 *sxg-kinds-hi* 0)
  nil)

(defun sxg-note (id kind)
  "note float hint KIND (3 f32, 4 f64) on node ID -> ID"
  (declare (type u32 id kind))
  (when (< id 65536)
    (setf (aref *sxg-kinds* id) kind)
    (when (>= id *sxg-kinds-hi*) (setq *sxg-kinds-hi* (+ id 1))))
  id)

(defun sxg-kind (id)
  "SX kind of grv node ID: 0 i32, 1 i64, 2 bool, 3 f32, 4 f64"
  (declare (type u32 id))
  (let ((ty (aref isel::*grv-type* id)) (k (aref isel::*grv-kind* id)))
    (declare (type u32 ty k))
    (cond ((= ty isel::+grv-bool+) 2)
          ((= (aref isel::*grv-kind-float* k) 1) (if (= ty isel::+grv-u64+) 4 3))
          ((= ty isel::+grv-u64+) (if (= (aref *sxg-kinds* id) 4) 4 1))
          (t (if (= (aref *sxg-kinds* id) 3) 3 0)))))

(defun sxg-wide-p (id) (declare (type u32 id)) (= (aref isel::*grv-type* id) isel::+grv-u64+))

(defun sxg-const (v) (declare (type u32 v)) (sxg-node "const" :imm v))
(defun sxg-const64 (v) (declare (type u64 v)) (isel::grv-const64 v))
(defun sxg-fconst (bits) (declare (type u32 bits)) (sxg-note (sxg-node "const" :imm bits) 3))
(defun sxg-dconst (bits) (declare (type u64 bits)) (sxg-note (isel::grv-const64 bits) 4))

(defun sxg-gid (k)
  "component K of the invocation's global id: x/y scaled by *GRV-GROUP-LOG2* and *SXG-GROUP-Y-LOG2*"
  (declare (type u32 k))
  (cond ((= k 0)
         (sxg-node "add" (sxg-node "shl" (sxg-node "group-id" :imm 0) (sxg-const isel::*grv-group-log2*))
                   (sxg-node "local-id" :imm 0)))
        ((and (= k 1) (> *sxg-group-y-log2* 0))
         (sxg-node "add" (sxg-node "shl" (sxg-node "group-id" :imm 1) (sxg-const *sxg-group-y-log2*))
                   (sxg-node "local-id" :imm 1)))
        (t (sxg-node "group-id" :imm k))))

;; SX's own names, for the forms all GPU backends share (detilebody.lisp, sxspr.lisp, guest-gs.lisp)
(defun sx-begin ()
  (setq *sx-wrote-mem* 0 *sx-wrote-out* 0)
  (when (= *sx-vk-raster* 1)
    (setq isel::*grv-group-log2* 3 *sxg-group-y-log2* 3 *sx-image-io* 1))
  (sxg-begin))
(defun sx-const (v) (declare (type s32 v)) (sxg-const (wrap 32 v)))
(defun sx-gid (k) (declare (type u32 k)) (sxg-gid k))

(defun sxg-join (binding)
  "BINDING's state := its join with the loads of it (none: unchanged)"
  (declare (type u32 binding))
  (let ((n (aref *sxg-npend* binding)))
    (declare (type u32 n))
    (when (> n 0)
      (isel::grv-stage 0 (aref *sxg-state* binding))
      (dotimes (k n) (isel::grv-stage (+ k 1) (aref *sxg-pend* (+ (* 32 binding) k))))
      (setf (aref *sxg-state* binding) (isel::grv-join (+ n 1)) (aref *sxg-npend* binding) 0)))
  nil)

(defun sxg-joins () (dotimes (b +sxg-bindings+) (sxg-join b)) nil)

(defun sxg-read (binding x)
  "X, a load of BINDING's current state: kept for the join a store takes (once) -> X"
  (declare (type u32 binding x))
  (let ((n (aref *sxg-npend* binding)) (seen 0))
    (declare (type u32 n seen))
    (dotimes (k n) (when (= (aref *sxg-pend* (+ (* 32 binding) k)) x) (setq seen 1)))
    (when (= seen 0)
      (when (>= n +sxg-pend+) (sxg-join binding) (setq n 0))
      ;; a load of the state before the join: still of it (the join is that state, after it)
      (setf (aref *sxg-pend* (+ (* 32 binding) n)) x (aref *sxg-npend* binding) (+ n 1))))
  x)

(defun sxg-load (binding addr)
  (declare (type u32 binding addr))
  (sxg-read binding
            (isel::grv-node (isel::grv-kind "load") (isel::grv-type-of "load") binding (aref *sxg-state* binding)
                            addr 0 2)))

(defun sxg-store (binding addr v)
  (declare (type u32 binding addr v))
  (sxg-join binding)
  (setf (aref *sxg-state* binding)
        (isel::grv-node (isel::grv-kind "store") (isel::grv-type-of "store") binding (aref *sxg-state* binding)
                        addr v 3))
  nil)

(defun sxg-image-load (binding u v)
  "texel (U, V) of image BINDING (its binding table index)"
  (declare (type u32 binding u v))
  (sxg-read binding
            (isel::grv-node (isel::grv-kind "image-load") (isel::grv-type-of "image-load") binding
                            (aref *sxg-state* binding) u v 3)))

(defun sxg-image-store (binding u v value)
  (declare (type u32 binding u v value))
  (sxg-join binding)
  (setf (aref *sxg-state* binding) (isel::grv-image-store binding (aref *sxg-state* binding) u v value))
  nil)

(defun sxg-every (x first)
  "each binding's state := output FIRST + b of the tuple X"
  (declare (type u32 x first))
  (dotimes (b +sxg-bindings+)
    (setf (aref *sxg-state* b) (isel::grv-out x (+ first b) isel::+grv-state+)))
  nil)

(defun sxg-barrier ()
  "the work group's barrier, on every binding's state (each joined with its loads)"
  (sxg-joins)
  (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-state* b)))
  (sxg-every (isel::grv-barrier +sxg-bindings+) 0)
  nil)

(defun sxg-atomic-add (binding addr v)
  "V added to the dword at byte ADDR of BINDING, on every binding's state -> the dword's old value"
  (declare (type u32 binding addr v))
  (sxg-joins)
  (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-state* b)))
  (let ((x (isel::grv-atomic-add binding +sxg-bindings+ addr v)))
    (declare (type u32 x))
    (sxg-every x 1)
    (isel::grv-out x 0 isel::+grv-u32+)))

(defun sxg-atomic-and (binding addr v)
  "V ANDed into the dword at byte ADDR of BINDING, on every binding's state -> the dword's old value"
  (declare (type u32 binding addr v))
  (sxg-joins)
  (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-state* b)))
  (let ((x (isel::grv-atomic-and binding +sxg-bindings+ addr v)))
    (declare (type u32 x))
    (sxg-every x 1)
    (isel::grv-out x 0 isel::+grv-u32+)))

(defun sxg-atomic-or (binding addr v)
  "V ORed into the dword at byte ADDR of BINDING, on every binding's state -> the dword's old value"
  (declare (type u32 binding addr v))
  (sxg-joins)
  (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-state* b)))
  (let ((x (isel::grv-atomic-or binding +sxg-bindings+ addr v)))
    (declare (type u32 x))
    (sxg-every x 1)
    (isel::grv-out x 0 isel::+grv-u32+)))

(defun sxg-param (k)
  "word K (a node) of the parameter block"
  (declare (type u32 k))
  (if (and (isel::grv-const-p k) (< (isel::grv-imm-of k) 7))
      (sxg-node "param" :imm (+ (isel::grv-imm-of k) 1))
      (sxg-load 1 (sxg-node "add" (sxg-node "param" :imm 0) (sxg-node "shl" k (sxg-const 2))))))

(defun sx-param (k) (declare (type u32 k)) (sxg-param k))

(defun sxg-up (k)
  "word K (a node) of the upload chunk (binding 3)"
  (declare (type u32 k))
  (sxg-load 3 (sxg-node "shl" k (sxg-const 2))))

(defun sxg-mem-addr (x y)
  "byte address of word (X, Y) in local memory (binding 0, row stride *SX-MEM-W* words)"
  (declare (type u32 x y))
  (let* ((w *sx-mem-w*)
         (row (if (and (> w 0) (= (logand w (- w 1)) 0))
                  (sxg-node "shl" y (sxg-const (- (integer-length w) 1)))
                  (sxg-node "mul" y (sxg-const w)))))
    (declare (type u32 w row))
    (sxg-node "shl" (sxg-node "add" row x) (sxg-const 2))))

(defun sx-mem-read (x y)
  "word at (X, Y) of local memory (binding 0), wrapped to (*SX-MEM-W*, *SX-MEM-H*)"
  (declare (type u32 x y))
  (let ((xx (sxg-node "and" x (sxg-const (- *sx-mem-w* 1))))
        (yy (sxg-node "and" y (sxg-const (- *sx-mem-h* 1)))))
    (declare (type u32 xx yy))
    (if (= *sx-image-io* 1)
        (sxg-image-load 0 xx yy)
        (sxg-load 0 (sxg-mem-addr xx yy)))))

(defun sx-mem-write (x y v)
  "store word V at (X, Y) of local memory (binding 0); masked to 16 bits when *SX-MEM-BITS* is 16"
  (declare (type u32 x y v))
  (setq *sx-wrote-mem* 1)
  (let ((val (if (= *sx-mem-bits* 16) (sxg-node "and" v (sxg-const #xFFFF)) v)))
    (declare (type u32 val))
    (if (= *sx-image-io* 1)
        (sxg-image-store 0 x y val)
        (sxg-store 0 (sxg-mem-addr x y) val))))

(defun sxg-atomic-mem-addr (x y)
  (declare (type u32 x y))
  (if (= *sx-image-io* 1)
      (sxg-node "or" (sxg-node "and" x (sxg-const #xFFFF)) (sxg-node "shl" y (sxg-const 16)))
      (sxg-mem-addr x y)))

(defun sx-mem-and (x y v)
  "atomically AND V into word (X, Y) of local memory (binding 0)"
  (declare (type u32 x y v))
  (setq *sx-wrote-mem* 1)
  (sxg-atomic-and 0 (sxg-atomic-mem-addr x y) v)
  nil)

(defun sx-mem-or (x y v)
  "atomically OR V into word (X, Y) of local memory (binding 0)"
  (declare (type u32 x y v))
  (setq *sx-wrote-mem* 1)
  (sxg-atomic-or 0 (sxg-atomic-mem-addr x y) v)
  nil)

(declaim (type u32 *sx-out-bgrx*))
(defparameter *sx-out-bgrx* 0
  "the byte order SX-OUT-WRITE stores a pixel in, fixed when a shader is built: 0 R G B X (DRM's XB24, R the low
   byte), 1 B G R X (XR24, an X11 or Win32 window's own). A presenter whose screen takes its output picture as it
   is (amraster.lisp) sets it to the screen's order before it builds its shaders; the others keep 0")

(defun sx-out-write (x y r g b)
  "store opaque pixel (R, G, B, 255) at (X, Y) of the output picture (binding 2, stride :W), its bytes in the
   order *SX-OUT-BGRX* gives"
  (declare (type u32 x y r g b))
  (setq *sx-wrote-out* 1)
  (let* ((lo (if (= *sx-out-bgrx* 0) r b))
         (hi (if (= *sx-out-bgrx* 0) b r))
         (rg (sxg-node "or" (sxg-node "and" lo (sxg-const 255))
                       (sxg-node "shl" (sxg-node "and" g (sxg-const 255)) (sxg-const 8))))
         (ba (sxg-node "or" (sxg-node "shl" (sxg-node "and" hi (sxg-const 255)) (sxg-const 16))
                       (sxg-const #xFF000000)))
         (px (sxg-node "or" rg ba)))
    (declare (type u32 lo hi rg ba px))
    (if (= *sx-image-io* 1)
        (sxg-image-store 2 x y px)
        (let* ((w (sxg-param (sxg-const 3)))
               (addr (sxg-node "shl" (sxg-node "add" (sxg-node "mul" y w) x) (sxg-const 2))))
          (declare (type u32 w addr))
          (sxg-store 2 addr px)))))

;;; ---- 32/64-bit integer and float value helpers

(defun sxg-as (target id)
  "integer node ID at width TARGET (0 i32, 1 i64)"
  (declare (type u32 target id))
  (let ((w (sxg-wide-p id)))
    (cond ((= target 1) (if w id (sxg-node "sext64" id)))
          (t (if w (sxg-node "trunc64" id) id)))))

(defun sxg-zext (id)
  "zero-extend i32 node ID to i64 (an i64 as it is)"
  (declare (type u32 id))
  (if (sxg-wide-p id) id (sxg-node "zext64" id)))

(defun sxg-bits-f32 (id)
  "treat i32 node ID's bits as f32"
  (declare (type u32 id))
  (sxg-note id 3))

(defun sxg-tofloat (target id)
  "convert node ID to float TARGET (3 f32, 4 f64)"
  (declare (type u32 target id))
  (let ((k (sxg-kind id)))
    (declare (type u32 k))
    (if (= target 4)
        (cond ((= k 4) id)
              ((= k 3) (sxg-node "f2d" id))
              ((= k 1) (sxg-node "i64-to-d" id))
              (t (sxg-node "i2d" id)))
        (cond ((= k 3) id)
              ((= k 4) (sxg-node "d2f" id))
              ((= k 1) (sxg-node "i64-to-f" id))
              (t (sxg-node "i2f" id))))))

(defun sxg-fas (target id)
  "float node ID at width TARGET (3 f32, 4 f64)"
  (declare (type u32 target id))
  (if (and (= target 4) (not (sxg-wide-p id))) (sxg-node "f2d" id) id))

(defun sxg-binop (k32 k64 a b)
  "binary integer op K32 (i32) or K64 (i64) on A and B, widening the narrower operand"
  (declare (type u32 k32 k64 a b))
  (if (or (sxg-wide-p a) (sxg-wide-p b))
      (isel::grv-node k64 isel::+grv-u64+ 0 (sxg-as 1 a) (sxg-as 1 b) 0 2)
      (isel::grv-node k32 isel::+grv-u32+ 0 a b 0 2)))

(defun sxg-shift (k32 k64 a n)
  "shift op K32/K64 on A by count N (result keeps A's width; count narrowed to u32)"
  (declare (type u32 k32 k64 a n))
  (let ((cnt (sxg-as 0 n)))
    (declare (type u32 cnt))
    (if (sxg-wide-p a)
        (isel::grv-node k64 isel::+grv-u64+ 0 a cnt 0 2)
        (isel::grv-node k32 isel::+grv-u32+ 0 a cnt 0 2))))

(defun sxg-neg (a)
  (declare (type u32 a))
  (if (sxg-wide-p a)
      (sxg-node "sub64" (sxg-const64 0) a)
      (sxg-node "sub" (sxg-const 0) a)))

(defun sxg-lognot (a)
  (declare (type u32 a))
  (if (sxg-wide-p a) (sxg-node "not64" a) (sxg-node "not" a)))

(defun sxg-cmp (k32 k64 swap a b)
  "integer comparison K32/K64 on A and B (swapped when SWAP 1)"
  (declare (type u32 k32 k64 swap a b))
  (let ((x (if (= swap 1) b a)) (y (if (= swap 1) a b)))
    (declare (type u32 x y))
    (if (or (sxg-wide-p x) (sxg-wide-p y))
        (isel::grv-node k64 isel::+grv-bool+ 0 (sxg-as 1 x) (sxg-as 1 y) 0 2)
        (isel::grv-node k32 isel::+grv-bool+ 0 x y 0 2))))

(defun sxg-select (c a b)
  "select A where bool C holds else B, for bool, i32, i64, f32, or f64"
  (declare (type u32 c a b))
  (let ((ta (aref isel::*grv-type* a)) (tb (aref isel::*grv-type* b)))
    (declare (type u32 ta tb))
    (cond ((and (= ta isel::+grv-bool+) (= tb isel::+grv-bool+))
           (sxg-node "bor" (sxg-node "band" c a) (sxg-node "band" (sxg-node "bnot" c) b)))
          ((or (= ta isel::+grv-u64+) (= tb isel::+grv-u64+))
           (let* ((fl (or (>= (sxg-kind a) 3) (>= (sxg-kind b) 3)))
                  (x (if (= ta isel::+grv-u64+) a (if fl (sxg-node "f2d" a) (sxg-node "sext64" a))))
                  (y (if (= tb isel::+grv-u64+) b (if fl (sxg-node "f2d" b) (sxg-node "sext64" b))))
                  (r (sxg-node "select64" c x y)))
             (declare (type u32 x y r))
             (if fl (sxg-note r 4) r)))
          (t
           (let ((fl (or (= (sxg-kind a) 3) (= (sxg-kind b) 3)))
                 (r (sxg-node "select" c a b)))
             (declare (type u32 r))
             (if fl (sxg-note r 3) r))))))

(defun sxg-minmax (a b is-max)
  "signed min (IS-MAX 0) or max (1) on i32 or i64"
  (declare (type u32 a b is-max))
  (if (or (sxg-wide-p a) (sxg-wide-p b))
      (let ((x (sxg-as 1 a)) (y (sxg-as 1 b)))
        (declare (type u32 x y))
        (sxg-node "select64" (if (= is-max 1) (sxg-node "slt64" y x) (sxg-node "slt64" x y)) x y))
      (sxg-node "select" (if (= is-max 1) (sxg-node "slt" b a) (sxg-node "slt" a b)) a b)))

(defun sxg-fbinop (k32 k64 a b)
  "binary float op K32 (f32) or K64 (f64) on A and B, widening f32 to f64 if mixed"
  (declare (type u32 k32 k64 a b))
  (if (or (sxg-wide-p a) (sxg-wide-p b))
      (isel::grv-node k64 isel::+grv-u64+ 0 (sxg-fas 4 a) (sxg-fas 4 b) 0 2)
      (isel::grv-node k32 isel::+grv-u32+ 0 a b 0 2)))

(defun sxg-fcmp (k32 k64 swap a b)
  "ordered float comparison K32/K64 on A and B (swapped when SWAP 1)"
  (declare (type u32 k32 k64 swap a b))
  (let ((x (if (= swap 1) b a)) (y (if (= swap 1) a b)))
    (declare (type u32 x y))
    (if (or (sxg-wide-p x) (sxg-wide-p y))
        (isel::grv-node k64 isel::+grv-bool+ 0 (sxg-fas 4 x) (sxg-fas 4 y) 0 2)
        (isel::grv-node k32 isel::+grv-bool+ 0 x y 0 2))))

(defun sxg-fabs (a)
  (declare (type u32 a))
  (if (sxg-wide-p a)
      (sxg-note (sxg-node "and64" a (sxg-const64 #x7FFFFFFFFFFFFFFF)) 4)
      (sxg-note (sxg-node "and" a (sxg-const #x7FFFFFFF)) 3)))

(defun sxg-ffloor (a)
  (declare (type u32 a))
  (if (sxg-wide-p a) (sxg-node "ffloor64" a) (sxg-node "ffloor" a)))

(defun sxg-floor-int (wide a)
  "floor of float A as i32 (WIDE 0) or i64 (1)"
  (declare (type u32 wide a))
  (if (sxg-wide-p a)
      (let ((f (sxg-node "ffloor64" a)))
        (declare (type u32 f))
        (if (= wide 1) (sxg-node "d2i64" f) (sxg-node "d2i" f)))
      (let ((f (sxg-node "ffloor" a)))
        (declare (type u32 f))
        (if (= wide 1) (sxg-node "f2i64" f) (sxg-node "f2i" f)))))

;;; ---- regions: if, loop, when, and SX-PRIVATE / SX-CTL-* / SX-LOOP-*

(defun sxg-bconst (b) "the bool B (0 or 1)" (declare (type u32 b)) (isel::grv-make (isel::grv-kind "const") isel::+grv-bool+ b 0 0 0 0))

(defun sxg-stage-all (n)
  "the region's results: each binding's state, then *SXG-VALS*'s first N"
  (declare (type u32 n))
  (sxg-joins)
  (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-state* b)))
  (dotimes (k n) (isel::grv-stage (+ +sxg-bindings+ k) (aref *sxg-vals* k)))
  nil)

(defun sxg-if-begin (c)
  "a γ on the bool C, its then arm open -> its token"
  (declare (type u32 c))
  (sxg-joins)
  (let ((at (* 8 *sxg-nifs*)))
    (declare (type u32 at))
    (setf (aref *sxg-ifs* at) c)
    (dotimes (b +sxg-bindings+) (setf (aref *sxg-ifs* (+ at 3 b)) (aref *sxg-state* b)))
    (setf (aref *sxg-ifs* (+ at 1)) (isel::grv-region-open))
    (setq *sxg-nifs* (+ *sxg-nifs* 1))
    *sxg-nifs*))

(defun sxg-if-else (tok n)
  "the then arm of TOK closed with its N values staged; the else arm open, the states the γ's start's"
  (declare (type u32 tok n))
  (let ((at (* 8 (- tok 1))))
    (declare (type u32 at))
    (sxg-stage-all n)
    (isel::grv-region-close (aref *sxg-ifs* (+ at 1)) (+ +sxg-bindings+ n))
    (dotimes (b +sxg-bindings+) (setf (aref *sxg-state* b) (aref *sxg-ifs* (+ at 3 b))))
    (setf (aref *sxg-ifs* (+ at 2)) (isel::grv-region-open)))
  nil)

(defun sxg-if-end (tok n)
  "the else arm of TOK closed with its N values staged; the γ made: the states and *SXG-VALS* its outputs"
  (declare (type u32 tok n))
  (let ((at (* 8 (- tok 1))))
    (declare (type u32 at))
    (sxg-stage-all n)
    (isel::grv-region-close (aref *sxg-ifs* (+ at 2)) (+ +sxg-bindings+ n))
    (setq *sxg-nifs* (- tok 1))
    (let ((g (isel::grv-gamma (aref *sxg-ifs* at) (aref *sxg-ifs* (+ at 1)) (aref *sxg-ifs* (+ at 2)))))
      (declare (type u32 g))
      (sxg-every g 0)
      (dotimes (k n) (setf (aref *sxg-vals* k) (isel::grv-out g (+ +sxg-bindings+ k) (aref *sxg-vtys* k))))))
  nil)

(defun sxg-loop-begin (n)
  "a θ of the N values staged: its body open, the states and *SXG-VALS* its arguments -> its token"
  (declare (type u32 n))
  (sxg-joins)
  (let ((at (* 40 *sxg-nloops*)))
    (declare (type u32 at))
    (dotimes (b +sxg-bindings+) (setf (aref *sxg-loops* (+ at 1 b)) (aref *sxg-state* b)))
    (dotimes (k n) (setf (aref *sxg-loops* (+ at 5 k)) (aref *sxg-vals* k)))
    (let ((r (isel::grv-theta-open (+ +sxg-bindings+ n))))
      (declare (type u32 r))
      (setf (aref *sxg-loops* at) r)
      (dotimes (b +sxg-bindings+)
        (setf (aref *sxg-state* b) (isel::grv-arg r b isel::+grv-state+) (aref *sxg-npend* b) 0))
      (dotimes (k n) (setf (aref *sxg-vals* k) (isel::grv-arg r (+ +sxg-bindings+ k) (aref *sxg-vtys* k)))))
    (setq *sxg-nloops* (+ *sxg-nloops* 1))
    *sxg-nloops*))

(defun sxg-loop-end (lp n p)
  "the body of LP closed, its N next values staged, once more while the bool P; the θ made: the states
   and *SXG-VALS* its last values"
  (declare (type u32 lp n p))
  (let ((at (* 40 (- lp 1))) (r 0))
    (declare (type u32 at r))
    (setq r (aref *sxg-loops* at))
    (sxg-stage-all n)
    (isel::grv-stage (+ +sxg-bindings+ n) p)
    (isel::grv-region-close r (+ +sxg-bindings+ n 1))
    (setq *sxg-nloops* (- lp 1))
    (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-loops* (+ at 1 b))))
    (dotimes (k n) (isel::grv-stage (+ +sxg-bindings+ k) (aref *sxg-loops* (+ at 5 k))))
    (let ((th (isel::grv-theta r (+ +sxg-bindings+ n))))
      (declare (type u32 th))
      (sxg-every th 0)
      (dotimes (k n) (setf (aref *sxg-vals* k) (isel::grv-out th (+ +sxg-bindings+ k) (aref *sxg-vtys* k))))))
  nil)

(defun sxg-when-begin (c)
  "what is built from here to SXG-WHEN-END is done where the bool C holds -> the token for the end"
  (declare (type u32 c))
  (let ((at (* 6 *sxg-depth*)))
    (declare (type u32 at))
    (sxg-joins)
    (setf (aref *sxg-saved* at) c)
    (dotimes (b +sxg-bindings+) (setf (aref *sxg-saved* (+ at 2 b)) (aref *sxg-state* b)))
    (setf (aref *sxg-saved* (+ at 1)) (isel::grv-region-open))
    (setq *sxg-depth* (+ *sxg-depth* 1))
    *sxg-depth*))

(defun sxg-when-end (tok)
  "the γ of the when TOK: its outputs every binding's state"
  (declare (type u32 tok))
  (let* ((at (* 6 (- tok 1))) (then (aref *sxg-saved* (+ at 1))))
    (declare (type u32 at then))
    (setq *sxg-depth* (- tok 1))
    (sxg-joins)
    (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-state* b)))
    (isel::grv-region-close then +sxg-bindings+)
    (let ((else (isel::grv-region-open)))
      (declare (type u32 else))
      (dotimes (b +sxg-bindings+) (isel::grv-stage b (aref *sxg-saved* (+ at 2 b))))
      (isel::grv-region-close else +sxg-bindings+)
      (let ((g (isel::grv-gamma (aref *sxg-saved* at) then else)))
        (declare (type u32 g))
        (dotimes (b +sxg-bindings+) (setf (aref *sxg-state* b) (isel::grv-out g b isel::+grv-state+))))))
  nil)

(defun sx-when-begin (c) (declare (type u32 c)) (sxg-when-begin c))
(defun sx-when-end (tok) (declare (type u32 tok)) (sxg-when-end tok))

(defun sx-private (kind)
  "a mutable invocation variable of width KIND (0 i32, 1 i64, 2 bool, 3 f32, 4 f64, 5 u32) -> its slot"
  (declare (type u8 kind))
  (let* ((v *sxg-npriv*)
         (ty (cond ((or (= kind 1) (= kind 4)) isel::+grv-u64+)
                   ((= kind 2) isel::+grv-bool+)
                   (t isel::+grv-u32+)))
         (init (cond ((= kind 1) (sxg-const64 0))
                     ((= kind 4) (sxg-dconst 0))
                     ((= kind 2) (sxg-bconst 0))
                     ((= kind 3) (sxg-fconst 0))
                     (t (sxg-const 0)))))
    (declare (type u32 v ty init))
    (setf (aref *sxg-priv-val* v) init (aref *sxg-priv-ty* v) ty *sxg-npriv* (+ v 1))
    v))

(defun sx-load (kind slot)
  (declare (type u8 kind) (type u32 slot) (ignorable kind))
  (aref *sxg-priv-val* slot))

(defun sx-store (slot kind val)
  (declare (type u32 slot val) (type u8 kind) (ignorable kind))
  (setf (aref *sxg-priv-val* slot) val)
  0)

(defun sxg-priv-stage (n)
  (declare (type u32 n))
  (dotimes (k n)
    (setf (aref *sxg-vals* k) (aref *sxg-priv-val* k) (aref *sxg-vtys* k) (aref *sxg-priv-ty* k)))
  nil)

(defun sxg-priv-take (n)
  (declare (type u32 n))
  (dotimes (k n) (setf (aref *sxg-priv-val* k) (aref *sxg-vals* k)))
  nil)

(defun sx-ctl-if (cond)
  "structured if carrying all private variables and binding states"
  (declare (type u32 cond))
  (let ((i *sxg-ctl-top*) (n *sxg-npriv*))
    (declare (type u32 i n))
    (setf (aref *sxg-ctl-n* i) n)
    (dotimes (k n) (setf (aref *sxg-ctl-save* (+ (* 32 i) k)) (aref *sxg-priv-val* k)))
    (setf (aref *sxg-ctl-tok* i) (sxg-if-begin cond) *sxg-ctl-top* (+ i 1)))
  nil)

(defun sx-ctl-else ()
  (let* ((i (- *sxg-ctl-top* 1)) (n (aref *sxg-ctl-n* i)))
    (declare (type u32 i n))
    (sxg-priv-stage n)
    (sxg-if-else (aref *sxg-ctl-tok* i) n)
    (dotimes (k n) (setf (aref *sxg-priv-val* k) (aref *sxg-ctl-save* (+ (* 32 i) k)))))
  nil)

(defun sx-ctl-end ()
  (let* ((i (- *sxg-ctl-top* 1)) (n (aref *sxg-ctl-n* i)))
    (declare (type u32 i n))
    (sxg-priv-stage n)
    (sxg-if-end (aref *sxg-ctl-tok* i) n)
    (sxg-priv-take n)
    (setq *sxg-ctl-top* i))
  nil)

(defun sx-loop-enter ()
  "while-loop header: open a θ carrying all private variables and binding states"
  (let ((i *sxg-lp-top*) (n *sxg-npriv*))
    (declare (type u32 i n))
    (sxg-priv-stage n)
    (setf (aref *sxg-lp-n* i) n (aref *sxg-lp-tok* i) (sxg-loop-begin n) *sxg-lp-top* (+ i 1))
    (sxg-priv-take n))
  nil)

(defun sx-loop-cond (test)
  "while-loop guard: guard body and continue block inside a γ on TEST"
  (declare (type u32 test))
  (let ((i (- *sxg-lp-top* 1)))
    (declare (type u32 i))
    (setf (aref *sxg-lp-cond* i) test)
    (sx-ctl-if test))
  nil)

(defun sx-loop-cont ()
  "while-loop continue block: stays inside the condition γ's then arm"
  nil)

(defun sx-loop-exit ()
  "close the condition γ (else arm leaves states and privs unchanged), then close the θ on the saved test"
  (let* ((i (- *sxg-lp-top* 1)) (n (aref *sxg-lp-n* i)) (test (aref *sxg-lp-cond* i)))
    (declare (type u32 i n test))
    (sx-ctl-else)
    (sx-ctl-end)
    (sxg-priv-stage n)
    (sxg-loop-end (aref *sxg-lp-tok* i) n test)
    (sxg-priv-take n)
    (setq *sxg-lp-top* i))
  nil)

(defun sxg-end ()
  "the graph closed: each binding's last state a root"
  (dotimes (b +sxg-bindings+) (isel::grv-root (aref *sxg-state* b)))
  nil)

(defun sx-end () (sxg-end))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *sx-param-names* nil "((keyword . word index) ...): DEFINE-SX-PARAMS")
  (defvar *sx-expanders* nil "((name lambda-list body) ...): DEFINE-SX")
  (defparameter *sxg-binary*
    '((+ "add" "add64") (- "sub" "sub64") (* "mul" "mul64") (logand "and" "and64") (logior "or" "or64")
      (logxor "xor" "xor64") (truncate "sdiv" "sdiv64") (rem "srem" "srem64")))
  (defparameter *sxg-shift* '((shl "shl" "shl64") (shr "asr" "asr64") (lsr "shr" "shr64")))
  ;; (op swapped-p k32 k64): a > b is b < a
  (defparameter *sxg-compare*
    '((< 0 "slt" "slt64") (<= 0 "sle" "sle64") (> 1 "slt" "slt64") (>= 1 "sle" "sle64")
      (= 0 "eq" "eq64") (/= 0 "ne" "ne64")))
  (defparameter *sxg-float-binary*
    '((f+ "fadd" "fadd64") (f- "fsub" "fsub64") (f* "fmul" "fmul64") (f/ "fdiv" "fdiv64")))
  (defparameter *sxg-float-compare*
    '((f< 0 "flt" "flt64") (f<= 0 "fle" "fle64") (f> 1 "flt" "flt64") (f>= 1 "fle" "fle64") (f= 0 "feq" "feq64")))

  (defvar *sxg-in-place* nil "true in the body of a function read in place")
  (defun sxg-compile (f)
    (cond
      ((integerp f) `(sxg-const ,(ldb (byte 32 0) f)))
      ((symbolp f) f)
      ((not (consp f)) (error "sx: ~S is not an expression" f))
      (t
       (let ((head (car f)) (args (cdr f)))
         (cond
           ((and (eq head '-) (null (cdr args))) `(sxg-neg ,(sxg-compile (car args))))
           ((assoc head *sxg-binary*)
            (destructuring-bind (k32 k64) (cdr (assoc head *sxg-binary*))
              (reduce (lambda (acc x) `(sxg-binop (isel::grv-kind ,k32) (isel::grv-kind ,k64) ,acc ,(sxg-compile x)))
                      (cdr args) :initial-value (sxg-compile (car args)))))
           ((assoc head *sxg-shift*)
            (destructuring-bind (k32 k64) (cdr (assoc head *sxg-shift*))
              `(sxg-shift (isel::grv-kind ,k32) (isel::grv-kind ,k64) ,(sxg-compile (first args)) ,(sxg-compile (second args)))))
           ((eq head 'lognot) `(sxg-lognot ,(sxg-compile (car args))))
           ((eq head 'ash)
            (let ((k (second args)))
              (unless (integerp k) (error "sx: (ash x k) wants a literal k, not ~S" k))
              (cond ((= k 0) (sxg-compile (car args)))
                    ((> k 0) `(sxg-shift (isel::grv-kind "shl") (isel::grv-kind "shl64") ,(sxg-compile (car args)) (sxg-const ,k)))
                    (t `(sxg-shift (isel::grv-kind "asr") (isel::grv-kind "asr64") ,(sxg-compile (car args)) (sxg-const ,(- k)))))))
           ((assoc head *sxg-compare*)
            (destructuring-bind (swap k32 k64) (cdr (assoc head *sxg-compare*))
              `(sxg-cmp (isel::grv-kind ,k32) (isel::grv-kind ,k64) ,swap ,(sxg-compile (first args)) ,(sxg-compile (second args)))))
           ((member head '(and or))
            (let ((op (if (eq head 'and) "band" "bor")))
              (reduce (lambda (acc x) `(sxg-node ,op ,acc ,(sxg-compile x))) (cdr args)
                      :initial-value (sxg-compile (car args)))))
           ((eq head 'not) `(sxg-node "bnot" ,(sxg-compile (car args))))
           ((eq head 'if)
            `(sxg-select ,(sxg-compile (first args)) ,(sxg-compile (second args)) ,(sxg-compile (third args))))
           ((member head '(min max))
            `(sxg-minmax ,(sxg-compile (first args)) ,(sxg-compile (second args)) ,(if (eq head 'max) 1 0)))
           ((eq head 'clamp) (sxg-compile `(max (min ,(first args) ,(third args)) ,(second args))))
           ((member head '(let let*))
            `(let* ,(mapcar (lambda (b) (list (first b) (sxg-compile (second b)))) (first args))
               ,@(butlast (cdr args))
               ,(sxg-compile (car (last (cdr args))))))
           ((assoc head *sxg-float-binary*)
            (destructuring-bind (k32 k64) (cdr (assoc head *sxg-float-binary*))
              `(sxg-fbinop (isel::grv-kind ,k32) (isel::grv-kind ,k64) ,(sxg-compile (first args)) ,(sxg-compile (second args)))))
           ((assoc head *sxg-float-compare*)
            (destructuring-bind (swap k32 k64) (cdr (assoc head *sxg-float-compare*))
              `(sxg-fcmp (isel::grv-kind ,k32) (isel::grv-kind ,k64) ,swap ,(sxg-compile (first args)) ,(sxg-compile (second args)))))
           ((member head '(f32 f64))
            (if (or (integerp (first args)) (floatp (first args)))
                (if (eq head 'f32)
                    `(sxg-fconst (f32-bits (float ,(first args) 1.0)))
                    `(sxg-dconst (f64-bits (float ,(first args) 1.0d0))))
                `(sxg-tofloat ,(if (eq head 'f32) 3 4) ,(sxg-compile (first args)))))
           ((eq head 'bits-f32) `(sxg-bits-f32 ,(sxg-compile (first args))))
           ((eq head 'fmax) `(sxg-fbinop (isel::grv-kind "fmax") (isel::grv-kind "fmax64") ,(sxg-compile (first args)) ,(sxg-compile (second args))))
           ((eq head 'fabs) `(sxg-fabs ,(sxg-compile (first args))))
           ((eq head 'ffloor) `(sxg-ffloor ,(sxg-compile (first args))))
           ((eq head 'floor-i32) `(sxg-floor-int 0 ,(sxg-compile (first args))))
           ((eq head 'floor-i64) `(sxg-floor-int 1 ,(sxg-compile (first args))))
           ((eq head 'i64)
            (if (integerp (first args))
                `(sxg-const64 ,(ldb (byte 64 0) (first args)))
                `(sxg-as 1 ,(sxg-compile (first args)))))
           ((eq head 'u64) `(sxg-zext ,(sxg-compile (first args))))
           ((eq head 'i32) `(sxg-as 0 ,(sxg-compile (first args))))
           ((eq head 'param)
            (if (keywordp (first args))
                `(sxg-param (sxg-const ,(or (cdr (assoc (first args) *sx-param-names*))
                                            (error "sx: no parameter ~S" (first args)))))
                `(sxg-param ,(sxg-compile (first args)))))
           ((eq head 'up) `(sxg-up ,(sxg-compile (first args))))
           ((eq head 'mem) `(sx-mem-read ,(sxg-compile (first args)) ,(sxg-compile (second args))))
           ;; a field at a constant place
           ((and (eq head 'ldb) (every #'integerp (cdr (first args))))
            (destructuring-bind (n p) (cdr (first args)) (sxg-compile `(logand (lsr ,(second args) ,p) ,(1- (ash 1 n))))))
           ;; a function of core that can be read where it is called (DEFUN-IN-PLACE), and the macros of its body
           ((get head :in-place) (let ((*sxg-in-place* t)) (sxg-compile (macroexpand-1 (cons (get head :in-place) args)))))
           ((and *sxg-in-place* (macro-function head)) (sxg-compile (macroexpand-1 f)))
           ((assoc head *sx-expanders*)
            (destructuring-bind (params body) (cdr (assoc head *sx-expanders*))
              (sxg-compile (sublis (mapcar #'cons params args) body))))
           (t f)))))))

(defmacro define-sx (name params form)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *sx-expanders* (cons '(,name ,params ,form) (remove ',name *sx-expanders* :key #'car)))
     ',name))

(defmacro define-sx-params (&rest names)
  (let ((k 0) (out nil))
    (dolist (n names)
      (if (consp n)
          (progn (setq k (first n)) (push (cons (second n) k) out) (incf k))
          (progn (push (cons n k) out) (incf k))))
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *sx-param-names* (append ',(nreverse out) *sx-param-names*))
       nil)))

(defmacro sx-param-index (name)
  "the word index of parameter NAME"
  (or (cdr (assoc name *sx-param-names*)) (error "no shader parameter ~S" name)))

;; standard raster dispatch header words (matching raster.lisp): :w = 3, :h = 4
(define-sx-params :kind :ox :oy :w :h)

(defmacro sx (form)
  "the grv node of the shader expression FORM (see the header)"
  (sxg-compile form))
