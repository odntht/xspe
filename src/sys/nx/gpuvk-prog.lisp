;;;; gpuvk-prog.lisp - the Switch's GPU programs on the Vulkan presenter: SM53's or SM86's translated to SPIR-V modules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;; BY HAND (docs/plan.md, "Presenters"): the bridge of one API to the presenter. Wanted: one for every presenter.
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

(defun mx-vk-stage-unit-range (stage)
  "the texture units (values base count) of Maxwell shader STAGE on the Vulkan presenter. A fragment program has all 20
   bindings of set 0. Its units 16..19 are the vertex stage's bindings, so a draw that needs one of them twice is
   refused (gpudraw.lisp)"
  (declare (type (unsigned-byte 8) stage))
  (if (= stage (gfx-code shade-stage vertex)) (values 16 4) (values 0 20)))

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
           ;; set 0's units: the fragment stage's 0 .. 19, the vertex stage's 16 .. 19 (docs/shade.md)
           (multiple-value-bind (ubase ucount) (mx-vk-stage-unit-range stage)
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
                   ;; SampledCubeArray requires VkPhysicalDeviceFeatures.imageCubeArray
                   (when (and (/= n 0) (/= isel:*gs-cap-cube-arr* 0) (= (present:host-vkp-image-cube-array) 0))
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
                 (let ((f (isa.spirv::sps-iface (,(slot "SH") x))))
                   (when (= stage (gfx-code shade-stage vertex))
                     (present::progs-set-in-mask i (present:progs-iface-attr-mask f)))
                   (when (= stage (gfx-code shade-stage fragment))
                     (present::progs-set-corner i (,(slot "TEX-CORNER-MASK") x)))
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

(defmacro mx-define-vk-comp-translate ()
  "Define MX-VK-COMP-TRANSLATE and MX-VK-COMP-DISPATCH over the active SPIR-V translator (SM86VK or SM53 MXSPV)."
  (let* ((pkg (find-package :sm86vk))
         (sm86 (not (null pkg)))
         (pfx (if sm86 "SM86SPV-" "MXSPV-"))
         (xl (if sm86 (or (find-symbol "*SM86VK-XL*" pkg) (error "sm86vk lacks *SM86VK-XL*"))
                      (or (find-symbol "*MX-XL*" :isa.nvsass) (error "isa.nvsass lacks *MX-XL*")))))
    (flet ((slot (name) (or (find-symbol (concatenate 'string pfx name) :isel) (error "isel lacks ~A~A" pfx name))))
      `(progn
         (defun mx-vk-comp-translate (p code tx ty tz lds-dwords)
           "Translate SM53 or SM86 compute shader at GPU VA CODE to SPIR-V and store in progs cache -> cache idx."
           (declare (type present:present p) (type (unsigned-byte 64) code) (type (unsigned-byte 32) tx ty tz lds-dwords))
           (let* ((x ,xl)
                  (stage (gfx-code shade-stage compute))
                  (key (mx-comp-key tx ty tz lds-dwords))
                  (h 0) (loaded 0))
             (declare (type (unsigned-byte 8) stage) (type (unsigned-byte 64) key h) (type (unsigned-byte 32) loaded))
             (setf (,(slot "STAGE") x) stage
                   (,(slot "ARRAY-BASE") x) 0
                   (,(slot "UNIT-BASE") x) 0
                   (,(slot "UNIT-COUNT") x) 28
                   (,(slot "CORNER-SLOTS") x) 0
                   (,(slot "FIXED-POINT-SIZE") x) 0
                   (,(slot "ALPHA-TEST") x) 0
                   (,(slot "CS-X") x) tx (,(slot "CS-Y") x) ty (,(slot "CS-Z") x) tz
                   (,(slot "CS-LDS") x) lds-dwords)
             (mx-comp-iface (,(slot "IFACE") x) (,(slot "IN-MAP") x) (,(slot "IN-SCALE") x)
                            (,(slot "OUT-WORD") x) (,(slot "OUT-REG") x))
             (setq loaded ,(if sm86 `(mx-comp-load-code128 code (,(slot "CODE") x) 4096)
                                    `(mx-comp-load-code64 code (,(slot "CODE") x) 8192)))
             (if (= loaded 0)
                 (setf (,(slot "WHY") x) 255)
                 (progn
                   (setf (,(slot "PARTS") x) 1
                         (aref (,(slot "PART-ENTRY") x) 0) 0
                         (aref (,(slot "PART-END") x) 0) loaded)
                   (let ((n (,(slot "TRANSLATE-PARTS") x 0)))
                     (declare (type (unsigned-byte 32) n))
                     (when (and (/= n 0) (= (,(slot "WIN-WRITTEN") x) 0))
                       (setq h (present:present-vk-module (present:pr-device p) (,(slot "WORDS") x) n))
                       (when (= h 0) (setf (,(slot "WHY") x) 254))))))
             (let* ((pl (aref (,(slot "PART-LAST") x) 0))
                    (wb (if (or (= h 0) (= pl 0)) (min 256 (max 16 (* 2 loaded)))
                            (min 16384 (* ,(if sm86 4 2) (+ pl 1)))))
                    (idx (present:progs-store code 0 stage key (mx-program-hash code wb 0 0) code (* 4 wb) h
                                              (logior (,(slot "BANK-MASK") x)
                                                      (if (= (,(slot "WIN-USED") x) 1) (ash 1 63) 0)
                                                      (if (/= (,(slot "TEX-USED") x) 0) (ash 1 62) 0))
                                              wb)))
               (declare (type (unsigned-byte 32) pl wb idx))
               (unless (= h 0)
                 (let ((f (isa.spirv::sps-iface (,(slot "SH") x))))
                   (dotimes (k 28)
                     (let ((w (aref (,(slot "TEX-WORD") x) k))
                           (bt (aref (,(slot "TEX-BINDLESS") x) k)))
                       (declare (type (unsigned-byte 32) w) (type (unsigned-byte 64) bt))
                       (unless (= w #xFFFFFFFF)
                         (present::progs-set-unit-bindless idx k bt)
                         (present::progs-set-unit idx k (isel:mxgfx-pack-unit-word w (aref (sif-sampler-flags f) k)
                                                                                   (aref (sif-sampler-dim f) k))))))))
               (when (and (= h 0) (>= lib:*fmt-verbose* 2))
                 (say 2 "maxwell: compute at 0x" (hex code 10) " refused: reason " (udec (,(slot "WHY") x))
                      " at word " (udec (,(slot "FAIL-PC") x)) " gswhy=" (udec isel::*grvspv-why*)
                      " gsk=" (udec isel::*grvspv-why-kind*)))
               idx)))

         (defun mx-vk-comp-dispatch (p ch)
           "Offload *MX-LAUNCH-* compute dispatch to Vulkan via shared core:grv -> SPIR-V -> present-compute-dispatch -> 1/0."
           (declare (type present:present p) (type (unsigned-byte 32) ch))
           (let* ((gx (aref *mx-launch-grid* 0)) (gy (aref *mx-launch-grid* 1)) (gz (aref *mx-launch-grid* 2))
                  (tx (aref *mx-launch-block* 0)) (ty (aref *mx-launch-block* 1)) (tz (aref *mx-launch-block* 2))
                  (n-thr (* tx ty tz))
                  (code *mx-launch-code*)
                  (lds-dw (floor (+ *mx-launch-shared* 3) 4)))
             (declare (type (unsigned-byte 32) gx gy gz tx ty tz n-thr lds-dw) (type (unsigned-byte 64) code))
             (when (or (= (present:pr-open p) 0) (= gx 0) (= gy 0) (= gz 0)
                       (= n-thr 0) (> n-thr 1024) (= code 0) (> lds-dw 12288))
               (return-from mx-vk-comp-dispatch 0))
             (let* ((stage (gfx-code shade-stage compute))
                    (key (mx-comp-key tx ty tz lds-dw))
                    (idx (present:progs-find code 0 stage key)))
               (declare (type (unsigned-byte 8) stage) (type (unsigned-byte 64) key) (type (unsigned-byte 32) idx))
               (when (or (>= idx (present:+progs-entries+))
                         (and (= (present:progs-fast-hit-p idx) 0)
                              (= (present:progs-check idx (mx-program-hash code (present:progs-extra idx) 0 0)) 0)))
                 (setq idx (mx-vk-comp-translate p code tx ty tz lds-dw)))
               (let ((h (present:progs-handle idx))
                     (mask (present:progs-mask idx)))
                 (declare (type (unsigned-byte 64) h mask))
                 (when (= h 0) (return-from mx-vk-comp-dispatch 0))
                 (let ((has-ssbo (if (logbitp 63 mask) 1 0))
                       (cb-mask (logand (logior *mx-launch-cb-on* (logand mask #xFF)) #xFF))
                       (tex-mask 0)
                       (tex-ok 1))
                   (declare (type (unsigned-byte 32) has-ssbo cb-mask tex-mask tex-ok))
                   (when (logbitp 62 mask)
                     (mx-comp-install-cbufs)
                     (dotimes (u 28)
                       (let ((w (present::progs-unit idx u)))
                         (declare (type (unsigned-byte 32) w))
                         (unless (= w 0)
                           (if (= (mx-vk-unit p ch stage idx u w) 0)
                               (setq tex-mask (logior tex-mask (ash 1 u)))
                               (progn (setq tex-ok 0) (return))))))
                     (mx-comp-restore-cbufs)
                     (when (= tex-ok 0) (return-from mx-vk-comp-dispatch 0)))
                   (when (/= has-ssbo 0)
                     (present:present-win-reset)
                     (mx-comp-collect-ssbos present:present-win-add))
                   (present:present-compute-dispatch p h gx gy gz cb-mask *mx-launch-cb-addr* *mx-launch-cb-size*
                                                     +gmmu-va-limit+ has-ssbo tex-mask))))))))))

(mx-define-vk-comp-translate)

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
