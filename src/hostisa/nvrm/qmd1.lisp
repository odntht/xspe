;;;; qmd1.lisp - OS-independent QMD v2.01 builders for Pascal 0xC0C0 (sm60) and 0xC1C0 (sm61).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The layout is [OPENGPUDOC] classes/compute/clc0c0qmd.h and clc1c0qmd.h (PASCAL_COMPUTE_A/B, "Queue Meta
;;;; Data, Version 02_01", commit 9fdf5c4062007929d9f4e6cbad9c9771fe61b880, MIT). Every field below has the
;;;; same MW(HI:LO) bit range in both headers. Hardware verification on GTX 1050 (GP107, 0xC1C0) confirmed
;;;; that PASCAL_COMPUTE_B validates QMD v2.01 (not v1.07, which fails SKEDCHECK03/05/06/23). Against QMD
;;;; v2.03 (qmd2.lisp) and v3.00 (qmd3.lisp), v2.01:
;;;;   - has PROGRAM_OFFSET at 287:256, one 32-bit byte offset added to SET_PROGRAM_REGION_A/B (#x1608/#x160C)
;;;;     (no PROGRAM_ADDRESS_LOWER/UPPER);
;;;;   - shares the 49-bit constant-buffer layout (1024 + 64*i, CONSTANT_BUFFER_SIZE_SHIFTED4 at 1087:1075),
;;;;     CTA_RASTER_DEPTH (463:448), BARRIER_COUNT (959:955) and RELEASE0/1 (736 + 96*i, enables 138/139)
;;;;     with QMD v2.03;
;;;;   - has REGISTER_COUNT at 991:984 (8 bits) and SASS_VERSION at 1023:1016, with no SM_CONFIG carveout
;;;;     fields (575:562 and 671:648 are reserved).

(in-package :hostisa.nvrm)

(defnvrm-qmd :v21 2 1 "classes/compute/clc0c0qmd.h" "NVC0C0_QMDV02_01_"
  (:qmd-group-id 133 128)
  (:sm-global-caching-enable 134 134)
  (:semaphore-release-enable 138 138 1)
  (:invalidate-texture-header-cache 186 186)
  (:invalidate-texture-sampler-cache 187 187)
  (:invalidate-texture-data-cache 188 188)
  (:invalidate-shader-data-cache 189 189)
  (:invalidate-instruction-cache 190 190)
  (:invalidate-shader-constant-cache 191 191)
  (:program-offset 287 256)
  (:release-membar-type 366 366)
  (:cwd-membar-type 369 368)
  (:api-visible-call-limit 378 378)
  (:sampler-index 382 382)
  (:cta-raster-width 415 384)
  (:cta-raster-height 431 416)
  (:cta-raster-depth 463 448)
  (:shared-memory-size 561 544)
  (:qmd-version 579 576)
  (:qmd-major-version 583 580)
  (:cta-thread-dimension0 607 592)
  (:cta-thread-dimension1 623 608)
  (:cta-thread-dimension2 639 624)
  (:constant-buffer-valid 640 640 1)
  (:release-address-lower 767 736 96)
  (:release-address-upper 775 768 96)
  (:release-structure-size 799 799 96)
  (:release-payload 831 800 96)
  (:shader-local-memory-low-size 951 928)
  (:barrier-count 959 955)
  (:shader-local-memory-high-size 983 960)
  (:register-count 991 984)
  (:shader-local-memory-crs-size 1015 992)
  (:sass-version 1023 1016)
  (:constant-buffer-addr-lower 1055 1024 64)
  (:constant-buffer-addr-upper 1072 1056 64)
  (:constant-buffer-invalidate 1074 1074 64)
  (:constant-buffer-size-shifted4 1087 1075 64))

(defmacro nvrm-qmd1-init-body (get32 set32 arg-off class-id prog-gpu-va gx gy gz bx by bz gpr-count)
  "Populate a 256-byte QMD v2.01 descriptor for Pascal CLASS-ID (0xC0C0 Pascal A, 0xC1C0 Pascal B) -> 256.
The lower 32 bits of PROG-GPU-VA go into PROGRAM_OFFSET; pair with SET_PROGRAM_REGION_A/B for the upper bits."
  (let ((off (gensym "OFF")) (cls (gensym "CLS")) (pva (gensym "PVA"))
        (vgx (gensym "GX")) (vgy (gensym "GY")) (vgz (gensym "GZ"))
        (vbx (gensym "BX")) (vby (gensym "BY")) (vbz (gensym "BZ"))
        (i (gensym "I")) (regs (gensym "REGS")))
    `(let ((,off ,arg-off) (,cls ,class-id) (,pva ,prog-gpu-va)
           (,vgx ,gx) (,vgy ,gy) (,vgz ,gz)
           (,vbx ,bx) (,vby ,by) (,vbz ,bz)
           (,regs (nvrm-qmd3-round-gpr-count ,gpr-count))
           (,i 0))
       (declare (type u32 ,off ,cls ,vgx ,vgy ,vgz ,vbx ,vby ,vbz ,regs ,i) (type u64 ,pva))
       (loop while (< ,i 64) do
         (,set32 (+ ,off (* ,i 4)) 0)
         (incf ,i))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :qmd-group-id #x3F)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :sm-global-caching-enable 1)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :invalidate-texture-header-cache 1)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :invalidate-texture-sampler-cache 1)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :invalidate-texture-data-cache 1)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :invalidate-shader-data-cache 1)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :invalidate-instruction-cache 1)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :invalidate-shader-constant-cache 1)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :cwd-membar-type
                     (wrap 64 (nvrm-const "NVRM_QMD_CWD_MEMBAR_L1_SYSMEMBAR")))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :api-visible-call-limit 1)          ; NO_CHECK
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :sampler-index 1)                   ; VIA_HEADER_INDEX
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :cta-raster-width (wrap 64 ,vgx))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :cta-raster-height (wrap 64 ,vgy))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :cta-raster-depth (wrap 64 ,vgz))
       (nvrm-qmd-version-body ,get32 ,set32 ,off :v21)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :cta-thread-dimension0 (wrap 64 ,vbx))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :cta-thread-dimension1 (wrap 64 ,vby))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :cta-thread-dimension2 (wrap 64 ,vbz))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :register-count (wrap 64 ,regs))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :sass-version
                     (wrap 64 (nvrm-sass-version-for-sm (nvrm-class-select ,cls :sm))))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :program-offset (wrap 64 (wrap 32 ,pva)))
       (nvrm-const "NVRM_QMDV02_01_BYTES"))))

(defmacro nvrm-qmd1-set-cbuf-body (get32 set32 arg-off slot cb-gpu-va cb-bytes)
  "Configure QMD v2.01 constant buffer SLOT (0..7) at byte offset ARG-OFF: CB-BYTES at CB-GPU-VA."
  `(nvrm-qmd-set-cbuf-layout-body ,get32 ,set32 ,arg-off :v21 ,slot ,cb-gpu-va ,cb-bytes))

(defmacro nvrm-qmd1-set-release-body (get32 set32 arg-off slot sem-gpu-va payload)
  "Configure QMD v2.01 RELEASE slot (0 or 1): an FE_SYSMEMBAR four-word semaphore release at ARG-OFF."
  (let ((off (gensym "OFF")) (s (gensym "SLOT")) (va (gensym "VA")) (pay (gensym "PAY")))
    `(let ((,off ,arg-off)
           (,s (logand ,slot 1))
           (,va ,sem-gpu-va)
           (,pay ,payload))
       (declare (type u32 ,off ,s ,pay) (type u64 ,va))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :release-address-lower (wrap 64 (wrap 32 ,va)) ,s)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :release-address-upper (logand (ash ,va -32) #xFF) ,s)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :release-structure-size
                     (wrap 64 (nvrm-const "NVRM_QMDV02_01_RELEASE_STRUCT_FOUR_WORDS")) ,s)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :release-payload (wrap 64 ,pay) ,s)
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :release-membar-type
                     (wrap 64 (nvrm-const "NVRM_QMDV02_01_RELEASE_MEMBAR_FE_SYSMEMBAR")))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :semaphore-release-enable 1 ,s)
       nil)))

(defmacro nvrm-qmd1-set-shared-body (get32 set32 arg-off shared-bytes barrier-count)
  "Configure QMD v2.01 CTA shared-memory bytes and BARRIER_COUNT at ARG-OFF."
  (let ((off (gensym "OFF")) (sh (gensym "SH")) (bc (gensym "BC")))
    `(let ((,off ,arg-off) (,sh ,shared-bytes) (,bc ,barrier-count))
       (declare (type u32 ,off ,sh ,bc))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :shared-memory-size (wrap 64 (logand ,sh #x3FFFF)))
       (nvrm-qmd-put ,get32 ,set32 ,off :v21 :barrier-count (wrap 64 (logand ,bc #x1F)))
       nil)))

(defmacro nvrm-pb-emit-program-region-body (set32 arg-off region-gpu-va)
  "Emit subchannel-1 SET_PROGRAM_REGION_A/B (#x1608/#x160C) for Pascal QMD v2.01 at ARG-OFF -> 12."
  (let ((off (gensym "OFF")) (rva (gensym "RVA")) (subch (gensym "SUBCH")) (inc (gensym "INC")))
    `(let ((,off ,arg-off)
           (,rva ,region-gpu-va)
           (,subch (nvrm-const "NVRM_COMPUTE_SUBCH"))
           (,inc (nvrm-const "NV_PB_MODE_INCREMENT")))
       (declare (type u32 ,off ,subch ,inc) (type u64 ,rva))
       (,set32 ,off (nvrm-pb-header ,inc (nvrm-const "NVRM_SET_PROGRAM_REGION_A") ,subch 2))
       (,set32 (+ ,off 4) (wrap 32 (ash ,rva -32)))
       (,set32 (+ ,off 8) (wrap 32 ,rva))
       12)))

(defun nvrm-pb-emit-program-region (words byte-off region-gpu-va)
  "Emit subchannel-1 SET_PROGRAM_REGION_A/B into WORDS at BYTE-OFF -> 12 (bytes)."
  (declare (type (simple-array u32 (*)) words) (type u32 byte-off) (type u64 region-gpu-va))
  (macrolet ((w-set (o v) `(setf (aref words (ash ,o -2)) ,v)))
    (nvrm-pb-emit-program-region-body w-set byte-off region-gpu-va)))

;;; ---- The Pascal compute kernels: gen/sm61k.lisp's words, made from sm61k.lisp's instructions ---------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *nvrm-sm61-kernels* nil "((name variable doc words) ...), the last defined first"))

(defmacro defnvrm-sm61k (name doc &rest words)
  "The kernel NAME: WORDS are its bundles, each a scheduling word and three instructions."
  (let ((var (intern (format nil "*NVRM-SM61K-~A*" name) :hostisa.nvrm)) (n (length words)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *nvrm-sm61-kernels* (cons '(,name ,var ,doc ,n) (remove ',name *nvrm-sm61-kernels* :key #'first))))
       (declaim (type (simple-array (unsigned-byte 64) (,n)) ,var))
       (defvar ,var (make-array ,n :element-type '(unsigned-byte 64) :initial-contents '(,@words)) ,doc))))

(defmacro define-nvrm-sm61-kernels (prefix set32)
  "Define <PREFIX>-BUILD-<KERNEL>-KERNEL for each kernel: it writes the words at a byte offset with SET32 -> its bytes."
  `(progn
     ,@(loop for (name var doc n) in (reverse *nvrm-sm61-kernels*)
             collect `(defun ,(intern (format nil "~A-BUILD-~A-KERNEL" prefix name) *package*) (arg-off)
                        ,doc
                        (declare (type u32 arg-off))
                        (dotimes (i ,n)
                          (let ((w (aref ,var i)) (at (+ arg-off (* 8 i))))
                            (declare (type u64 w) (type u32 at))
                            (,set32 at (wrap 32 w))
                            (,set32 (+ at 4) (wrap 32 (ash w -32)))))
                        ,(* 8 n)))))

;;; ---- The reference GPU's Pascal launch: QMD v2.01 read back, its grid run, its semaphores released -----------

(defvar *nvrm-ref-sm61-grid* nil
  "a function that runs a grid of Pascal's SASS (sm61ref.lisp, on src/isa/nvsass's executor), or nil")

(defun nvrm-ref-release-qmd1 (read-u32 write-u32 qmd-va slot &key skip-4word-p)
  "Evaluated reference helper: fire Pascal QMD v2.01 RELEASE slot (0 or 1) at 736 + 96*slot."
  (when (= (nvrm-ref-read-bits read-u32 qmd-va (+ 138 slot) (+ 138 slot)) 1)
    (let* ((base (+ 736 (* slot 96)))
           (rel-lo (nvrm-ref-read-bits read-u32 qmd-va base (+ base 31)))
           (rel-hi (nvrm-ref-read-bits read-u32 qmd-va (+ base 32) (+ base 39)))
           (rel-va (logior (ash rel-hi 32) rel-lo))
           (ssz (nvrm-ref-read-bits read-u32 qmd-va (+ base 63) (+ base 63)))
           (pay (nvrm-ref-read-bits read-u32 qmd-va (+ base 64) (+ base 95))))
      (funcall write-u32 rel-va pay)
      (when (and (= ssz 0) (not (and skip-4word-p (funcall skip-4word-p rel-va))))
        (funcall write-u32 (+ rel-va 4) 0)
        (funcall write-u32 (+ rel-va 8) #x1000)
        (funcall write-u32 (+ rel-va 12) 1)))))

(defun nvrm-ref-exec-qmd1 (read-u32 write-u32 qmd-va prog-region-va &key skip-4word-p)
  "Evaluated reference GPU Pascal QMD v2.01 compute executor: interpret SM60/SM61 program and fire RELEASE0/1."
  (let ((major (nvrm-ref-read-bits read-u32 qmd-va 580 583))
        (minor (nvrm-ref-read-bits read-u32 qmd-va 576 579))
        (prog-off (nvrm-ref-read-bits read-u32 qmd-va 256 287))
        (gx (nvrm-ref-read-bits read-u32 qmd-va 384 415))
        (gy (nvrm-ref-read-bits read-u32 qmd-va 416 431))
        (gz (nvrm-ref-read-bits read-u32 qmd-va 448 463))
        (bx (nvrm-ref-read-bits read-u32 qmd-va 592 607))
        (by (nvrm-ref-read-bits read-u32 qmd-va 608 623))
        (bz (nvrm-ref-read-bits read-u32 qmd-va 624 639))
        (shmem (nvrm-ref-read-bits read-u32 qmd-va 544 561)))
    (let ((prog-va (+ prog-region-va prog-off)))
      (unless (and (= major 2) (= minor 1)
                   (/= prog-va 0)
                   (> (* gx gy gz) 0) (> (* bx by bz) 0))
        (return-from nvrm-ref-exec-qmd1 nil))
      (let ((cbufs (make-array 8 :initial-element nil)))
        (dotimes (slot 8)
          (let* ((valid (= (nvrm-ref-read-bits read-u32 qmd-va (+ 640 slot) (+ 640 slot)) 1))
                 (base (+ 1024 (* slot 64)))
                 (lo (nvrm-ref-read-bits read-u32 qmd-va base (+ base 31)))
                 (hi (nvrm-ref-read-bits read-u32 qmd-va (+ base 32) (+ base 48))))
            (setf (aref cbufs slot) (cons valid (logior (ash hi 32) lo)))))
        (unless *nvrm-ref-sm61-grid*
          (error "the reference GPU runs Pascal's SASS on its ISA: load XSPE_NVSASS_SM61 and sm61ref.lisp"))
        (funcall *nvrm-ref-sm61-grid* read-u32 prog-va cbufs gx gy gz bx by bz shmem))
      (nvrm-ref-release-qmd1 read-u32 write-u32 qmd-va 0 :skip-4word-p skip-4word-p)
      (nvrm-ref-release-qmd1 read-u32 write-u32 qmd-va 1 :skip-4word-p skip-4word-p)))
  nil)
