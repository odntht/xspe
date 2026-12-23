;;;; gpuvk-prog.lisp - the Switch's GPU programs on the Vulkan presenter: SM53's or SM86's translated to SPIR-V modules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors (render-target corner read in place, kept texture parts,
;;;;   and vertex-texture continuations, [SCARLETNX]).
;;;;
;;;; The program side of gpudraw.lisp's draws on a presenter that takes SPIR-V (src/sys/nx/files.cmake,
;;;; XSPE_GPU_HAS_VK): MX-VK-PROGRAM gives a draw stage's module, its program translated by the SPVXL translator
;;;; the build loaded before (gpuvk-sm53.lisp's MXSPV for the Switch, src/sys/ounce/gpuvk-sm86.lisp's SM86VK for the
;;;; Switch 2), adapted to the draw's interface (PRESENT-SPV-ADAPT-INTERFACE) and made a module (PRESENT-VK-MODULE),
;;;; then cached by the program cache (src/present/progs.lisp). A program the translator refuses is counted by its
;;;; reason (*MX-VK-WHY*) and said once.
;;;;
;;;; This file is the Vulkan presenter's program backend, beside the translators it drives, as gpupresent.lisp is the
;;;; DirectX 12 presenter's with DXIL. It stays in src/sys with them until the presenters' shader hooks are one
;;;; (spvxl to grvxl, #2578); gpudraw.lisp, the rest, names no presenter. It loads after gpudraw.lisp, whose
;;;; *MX-VK-MASK*, *MX-VK-ENTRY* and MX-VK-UNSHADED it uses.

(in-package :dev.gpu.nvgpu)

(defmacro mx-say-op (op)
  "write the active shader ISA instruction index OP's lowercase mnemonic"
  (let ((g (gensym "OP"))
        (isa (if (find-package :sm86vk)
                 (or (find-symbol "SM86" :isa.nvsass) (error "isa.nvsass lacks SM86"))
                 (or (find-symbol "SM53" :isa.nvsass) (error "isa.nvsass lacks SM53")))))
    `(let ((,g ,op))
       (declare (type (signed-byte 32) ,g))
       (case ,g
         ,@(loop for i in (isa-insn-list isa)
                 collect `(,(insn-index i) (host-write-string ,(string-downcase (symbol-name (insn-name i))))))
         (otherwise (host-write-string "?")))
       nil)))

(defmacro mx-sm86vk-why-form ()
  "Expand to the active shader translator's failure reason slot at macroexpansion time."
  (let ((pkg (find-package :sm86vk)))
    (if pkg
        `(,(or (find-symbol "SM86SPV-WHY" :isel) (error "isel lacks SM86SPV-WHY"))
          ,(or (find-symbol "*SM86VK-XL*" pkg) (error "sm86vk lacks *SM86VK-XL*")))
        `(isel::mxspv-why ,(or (find-symbol "*MX-XL*" :isa.nvsass) (error "isa.nvsass lacks *MX-XL*"))))))

(defun mx-vk-quad-ok-p (stage)
  "1 when the device has subgroup quad operations in STAGE (VkPhysicalDeviceVulkan11Properties), which Vulkan does not
   promise; a stage other than the fragment one counts as without them"
  (declare (type (unsigned-byte 8) stage))
  (let ((ops (isa.vk:vk-limit-rt isa.vk::subgroup-supported-operations))
        (stages (isa.vk:vk-limit-rt isa.vk::subgroup-supported-stages)))
    (declare (type (unsigned-byte 64) ops stages))
    (cond ((= (logand ops #x80) 0) 0)                                        ; VK_SUBGROUP_FEATURE_QUAD_BIT
          ((= stage (gfx-code shade-stage fragment)) (if (/= (logand stages #x10) 0) 1 0))
          (t 0))))

(defmacro mx-define-vk-translate ()
  "Define MX-VK-TRANSLATE parameterized over the active SPVXL translator (SM86VK when loaded, else SM53 MXSPV)."
  (let* ((pkg (find-package :sm86vk))
         (sm86 (not (null pkg)))
         (pfx (if sm86 "SM86SPV-" "MXSPV-"))
         (hdr (if sm86 32 20))
         (stride (if sm86 4 2))
         (xl (if sm86 (or (find-symbol "*SM86VK-XL*" pkg) (error "sm86vk lacks *SM86VK-XL*")) (or (find-symbol "*MX-XL*" :isa.nvsass) (error "isa.nvsass lacks *MX-XL*"))))
         (refused (if sm86
                      (or (find-symbol "*SM86-SPH4-REFUSED*" :isa.nvsass) (error "isa.nvsass lacks *SM86-SPH4-REFUSED*"))
                      '*mx-sph-refused*)))
    (flet ((slot (name)
             (or (find-symbol (concatenate 'string pfx name) :isel)
                 (error "isel lacks ~A~A" pfx name)))
           (s86 (name)
             (or (find-symbol name pkg) (error "sm86vk lacks ~A" name))))
      `(defun mx-vk-translate (p stage a b &optional (key 0))
         "the module of STAGE's program at GPU address B (A its VertexA, 0 for none), translated with KEY -> its cache
          entry, its handle 0 when it failed"
         (declare (type present:present p) (type (unsigned-byte 8) stage) (type (unsigned-byte 64) a b key))
         (let* ((x ,xl) (half ,(if sm86 '(if (= a 0) 4096 2048) '(if (= a 0) 8192 4096))) (h 0))
           (declare (type (unsigned-byte 32) half) (type (unsigned-byte 64) h))
           ;; set 0's units: the fragment stage's 0 .. 15, the vertex stage's 16 .. 19 (docs/shade.md)
           (multiple-value-bind (ubase ucount) (isel:mxgfx-stage-unit-range stage)
             (declare (type (unsigned-byte 8) ubase ucount))
             (setf (,(slot "ARRAY-BASE") x) (* 18 (isel:mxgfx-stage-cbuf-group stage))
                   (,(slot "UNIT-BASE") x) ubase
                   (,(slot "UNIT-COUNT") x) ucount
                   (,(slot "CORNER-SLOTS") x) (if (= stage (gfx-code shade-stage fragment)) (logand key #xFFFF) 0)
                   (,(slot "FIXED-POINT-SIZE") x) (if (= stage (gfx-code shade-stage vertex)) (ldb (byte 2 40) key) 0)
                   (,(slot "ALPHA-TEST") x) (if (= stage (gfx-code shade-stage fragment)) (ldb (byte 3 24) key) 0)
                   (,(slot "ORIGIN-BOTTOM") x) (if (= stage (gfx-code shade-stage fragment)) (ldb (byte 1 27) key) 0)))
           (if (= ,(if sm86
                       `(,(s86 "SM86VK-SETUP") stage a b half)
                       `(progn
                          (setf (,(slot "STAGE") x) stage)
                          (isel:mxgfx-sph-prepare a b *mx-sph-a* *mx-sph-b* *mx-sph* stage
                                                  (,(slot "IFACE") x) (,(slot "IN-MAP") x)
                                                  (,(slot "IN-SCALE") x) (,(slot "OUT-WORD") x) (,(slot "OUT-REG") x))))
                  0)
               (setf (,(slot "WHY") x) 255)
               (progn
                 ;; the parts' words: VertexA's from word 0, the program's after it (or from word 0)
                 ,@(if sm86
                       `((let ((k 0))
                           (declare (type (unsigned-byte 32) k))
                           (unless (= a 0)
                             (,(s86 "SM86VK-LOAD-CODE") a 0 half)
                             (setq k 1))
                           (,(s86 "SM86VK-LOAD-CODE") b (* k half) half)
                           (when (= k 0)
                             (setf (aref (,(slot "PART-ENTRY") x) 0) 0 (aref (,(slot "PART-END") x) 0) half))))
                       `((setf (,(slot "PARTS") x)
                               (mx-load-shader-parts a b half (,(slot "CODE") x)
                                                     (,(slot "PART-ENTRY") x) (,(slot "PART-END") x)))))
                 (let ((n (,(slot "TRANSLATE-PARTS") x 0)))
                   (declare (type (unsigned-byte 32) n))
                   (when (and (/= n 0)
                              (if (= stage (gfx-code shade-stage vertex))
                                  (or (/= (logand key #x000000FFFFFFFFFF) 0)
                                      (= (ldb (byte 1 60) key) 1))
                                  (/= (logand key #xFFFFFFFF00FF0000) 0)))
                     (setq n (present:present-spv-adapt-interface (,(slot "SH") x) stage key
                                                                  (,(slot "UNIT-BASE") x) (,(slot "UNIT-COUNT") x)
                                                                  (,(slot "WORDS") x) n))
                     (when (= n 0) (setf (,(slot "WHY") x) 254)))
                   ;; SPIR-V 1.3: the program swaps values within its quad
                   (when (and (/= n 0) (= (aref (,(slot "WORDS") x) 1) #x00010300) (= (mx-vk-quad-ok-p stage) 0))
                     (setf n 0 (,(slot "WHY") x) 253))
                   (unless (= n 0)
                     (setq h (present:present-vk-module (present:pr-device p) (,(slot "WORDS") x) n))
                     (when (= h 0) (setf (,(slot "WHY") x) 254))))))
           ;; the bytes it read: the headers and each part to its last word (or to fail-pc on translation failure so a
           ;; different shader loaded at the same address with the same SPH header never hits a cached failure)
           (let* ((why (,(slot "WHY") x))
                  (fpc (,(slot "FAIL-PC") x))
                  (last-p (if (> (,(slot "PARTS") x) 0) (- (,(slot "PARTS") x) 1) 0)))
             (declare (type (unsigned-byte 32) why fpc last-p))
             (multiple-value-bind (wb wa hash lo span)
                 (mx-prog-span-hash a b ,hdr ,stride half why fpc
                                            (aref (,(slot "PART-ENTRY") x) last-p)
                                            (aref (,(slot "PART-LAST") x) last-p)
                                            (aref (,(slot "PART-LAST") x) 0))
               (declare (type (unsigned-byte 32) wb wa) (type (unsigned-byte 64) hash lo span))
               (let ((i (present::progs-store b a stage key hash lo span h
                                              (if (= h 0) 0
                                                  (logior (,(slot "BANK-MASK") x)
                                                          (if (= (,(slot "WIN-USED") x) 1) (ash 1 63) 0)))
                                              (logior wb (ash wa 32)))))
               (declare (type (unsigned-byte 32) i))
               (unless (= present::*progs-evicted* 0)
                 (present:present-retire-shader p present::*progs-evicted*))
               ;; the units the module samples: the handle word, the sample's flags and dimension (MX-VK-UNITS)
               (unless (= h 0)
                 (when (= stage (gfx-code shade-stage fragment))
                   (present::progs-set-corner i (,(slot "TEX-CORNER-MASK") x)))
                 (let ((f (isa.spirv::sps-iface (,(slot "SH") x))))
                   (dotimes (k (,(slot "UNIT-COUNT") x))
                     (let ((w (aref (,(slot "TEX-WORD") x) k))
                           (bt (aref (,(slot "TEX-BINDLESS") x) k))
                           (u (+ (,(slot "UNIT-BASE") x) k)))
                       (declare (type (unsigned-byte 32) w u) (type (unsigned-byte 64) bt))
                       (unless (= w #xFFFFFFFF)
                         (present::progs-set-unit-bindless i u bt)
                         (present::progs-set-unit i u (isel:mxgfx-pack-unit-word w (aref (sif-sampler-flags f) u)
                                                                                 (aref (sif-sampler-dim f) u))))))))
               ;; reason 255: the translator did not run, so its word is not said; the header's reason is (sph.lisp)
               (when (and (= h 0) (= (,(slot "WHY") x) 253))
                 (say 0 "maxwell: the program at 0x" (hex b 10) " (stage " (udec stage)
                      ") swaps values within its quad, which this Vulkan device cannot do there: it is refused"))
               (when (and (= h 0) (>= lib:*fmt-verbose* 1))
                 (if (= (,(slot "WHY") x) 255)
                     (let ((r ,refused))
                       (declare (type (unsigned-byte 32) r))
                       (say-on 0 "maxwell: the program at 0x" (hex b 10) " (stage " (udec stage) ") is not translated: reason 255, ")
                       (case (ash r -12)
                         (1 (say 0 "the header's output word at 0x" (hex (logand r #xFFF) 3) " has no place"))
                         (2 (say 0 "the header's input word at 0x" (hex (logand r #xFFF) 3) " has no place"))
                         (3 (say 0 "two interpolations in the generic vector at 0x" (hex (logand r #xFFF) 3)))
                         (4 (say 0 "the header's type is not the stage's"))
                         (otherwise (say 0 "more than 32 slots"))))
                     (progn
                       (say 0 "maxwell: the program at 0x" (hex b 10) " (stage " (udec stage) ") is not translated: reason "
                            (udec (,(slot "WHY") x)) " at word " (udec (,(slot "FAIL-PC") x)))
                       (when (>= lib:*fmt-verbose* 2)
                         (say-on 2 "maxwell:   op ")
                         (mx-say-op (,(slot "FAIL-OP") x))
                         ,(if sm86
                              `(let ((w (aref (,(slot "CODE") x) (,(slot "FAIL-PC") x))))
                                 (say 2 " word 0x" (hex (ldb (byte 64 64) w) 16) (hex (ldb (byte 64 0) w) 16)))
                              `(say 2 " word 0x" (hex (aref (,(slot "CODE") x) (,(slot "FAIL-PC") x)) 16)))))))
               i))))))))

(mx-define-vk-translate)

(defun mx-vk-program (p ch stage &optional (key 0))
  "the module of channel CH's program of STAGE in *MX-GFX* -> its handle, 0 when refused (counted by reason); its
   banks in *MX-VK-MASK*"
  (declare (type present:present p) (type (unsigned-byte 32) ch) (type (unsigned-byte 8) stage)
           (type (unsigned-byte 64) key) (ignorable ch))
  (let* ((gfx *mx-gfx*) (b (gs program stage identity)) (a (gs program stage prefix)))
    (declare (type (unsigned-byte 64) b a))
    (macrolet ((unshaded (r) `(mx-vk-unshaded p ,r)))
      (present::progs-resolve b a stage key mx-program-hash
                              (mx-vk-translate p stage a b key)
                              *mx-vk-mask* *mx-vk-entry* (mx-sm86vk-why-form) unshaded))))
