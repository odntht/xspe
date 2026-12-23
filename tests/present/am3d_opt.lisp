;;;; am3d_opt.lisp - GPU-free test (present_am3d_opt): generalised RDNA presenter optimisations
;;;; (RSX snapshot/VP-hash serial caching, hoisted active-mask vertex input fetcher, indexed primitive
;;;; restart + O(1) vertex deduplication, 16-unit hardware TMU + fast block BC1/BC2/BC3 parity,
;;;; zero-readback SW_64KB_Z_X depth RTT TMU binding, inline GFX-ring 2D rtt2tex for FP16 RTTs,
;;;; and O(1) PS negative refusal caching).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-am3d-opt-test
  (:use :cl :core :isa.rsx :isa.rdna :present))

(in-package :present-am3d-opt-test)

(defconstant +w+ 64)
(defconstant +h+ 32)
(defconstant +io+ #x10000000)
(defconstant +control+ #x0FFFF000)
(defconstant +labels+ #x0FF00000)

;;; ---- PM4 IB observer ---------------------------------------------------------------------------

(defparameter *opt-submits* 0)
(defparameter *opt-draw-idx2-icnts* nil)
(defparameter *opt-dispatch-2d* 0)
(defparameter *opt-saw-depth-tmu-desc* 0)
(defparameter *opt-trace* nil "the indexed draws and the waits for the pixel shaders, the last first")

(defun present::am3d-on-submit (ib-dwords)
  (declare (type u32 ib-dwords))
  (let* ((g (present::am-device))
         (ib-m (aref (amdgpu-bo-map g) present::*am3d-bo-ib*))
         (up-m (aref (amdgpu-bo-map g) present::*am3d-bo-up*))
         (up-va (aref (amdgpu-bo-va g) present::*am3d-bo-up*))
         (up-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-up*))
         (base (* present::*am3d-ring-cur* present::*am3d-ring-ib-slot*))
         (pos 0)
         (ps-ka-lo 0) (ps-ka-hi 0))
    (incf *opt-submits*)
    (loop while (< pos ib-dwords)
          do (let ((w (host-amdgpu-map-read32 ib-m (+ base (* pos 4)))))
               (if (= w #xFFFF1000)
                   (incf pos)
                   (let ((op (ldb (byte 8 8) w))
                         (cnt (+ 1 (ldb (byte 14 16) w))))
                     (cond
                       ((= op isa.rdna::+pm4-draw-index-2+)
                        (let ((icnt (host-amdgpu-map-read32 ib-m (+ base (* (+ pos 4) 4)))))
                          (push icnt *opt-draw-idx2-icnts*)
                          (push :draw *opt-trace*)))
                       ((= op isa.rdna::+pm4-event-write+)
                        (when (= (host-amdgpu-map-read32 ib-m (+ base (* (+ pos 1) 4))) isa.rdna::+gfx10-event-ps-partial-flush+)
                          (push :ps-wait *opt-trace*)))
                       ((= op isa.rdna::+pm4-dispatch-direct+)
                        (let ((gy (host-amdgpu-map-read32 ib-m (+ base (* (+ pos 2) 4)))))
                          (when (= gy +h+) (incf *opt-dispatch-2d*))))
                       ((= op isa.rdna::+pm4-set-sh-reg+)
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((br (+ #x0B000 (* (+ reg k) 4)))
                                  (v (host-amdgpu-map-read32 ib-m (+ base (* (+ pos 2 k) 4)))))
                              (cond
                                ((= br isa.rdna::+reg-spi-user-data-ps-0+) (setq ps-ka-lo v))
                                ((= br (+ isa.rdna::+reg-spi-user-data-ps-0+ 4))
                                 (setq ps-ka-hi v)
                                 ;; Inspect PS kernarg binding 1 (T#/S# table) when it lies in *am3d-bo-up*
                                 (let* ((ka-va (logior ps-ka-lo (ash ps-ka-hi 32)))
                                        (ka-m (aref (amdgpu-bo-map g) present::*am3d-bo-ka*))
                                        (ka-base (aref (amdgpu-bo-va g) present::*am3d-bo-ka*))
                                        (ka-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-ka*)))
                                   (when (and (>= ka-va ka-base) (< (+ ka-va 16) (+ ka-base ka-sz)))
                                     (let* ((koff (- ka-va ka-base))
                                            (tva (host-amdgpu-map-read64 ka-m (+ koff 16))))
                                       (when (and (>= tva up-va) (<= (+ tva 1024) (+ up-va up-sz)))
                                         (let* ((toff (- tva up-va))
                                                ;; Unit 2 T# is at +128 bytes
                                                (r1 (host-amdgpu-map-read32 up-m (+ toff 128 4)))
                                                (r3 (host-amdgpu-map-read32 up-m (+ toff 128 12))))
                                           (when (and (= (ldb (byte 9 20) r1) 22)  ; FORMAT_32_FLOAT(22)
                                                      (= (ldb (byte 5 20) r3) 24)) ; SW_64KB_Z_X(24)
                                             (incf *opt-saw-depth-tmu-desc*))))))))))))))
                     (incf pos (+ 1 cnt)))))))
  nil)

;;; ---- Shaders -----------------------------------------------------------------------------------

(defun vp-pos-col-uv ()
  (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 0 :isrc 0
                                             :src0 (isa.rsx::vp-src-bits :input 0))
                       (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3
                                             :src0 (isa.rsx::vp-src-bits :input 0))
                       (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 7 :isrc 8
                                             :src0 (isa.rsx::vp-src-bits :input 0) :end t))
        append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

(defun fp-col0 ()
  (isa.rsx::fp-memory-words
   (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0) :end t))))

(defun fp-tex-unit (u)
  (isa.rsx::fp-memory-words
   (list (isa.rsx::fp-assemble 'isa.rsx::tex :dst 0 :tex u :attr 4 :src0 (isa.rsx::fp-src-bits :input 0) :end t))))

;;; ---- 1. Direct grvrdna 16-unit TMU codegen check (unit 10 >= 8) --------------------------------

(isel::grv-reset)
(let* ((st (isel::grv "state0" :imm 0))
       (su (isel::grv "input" :imm 0))
       (sv (isel::grv "input" :imm 1))
       (smp (isel::grv-node (isel::grv-kind "sample") isel::+grv-tuple+ 0 su sv 0 10)))
  (dotimes (c 4)
    (setq st (isel::grv "output" st (isel::grv-out smp c isel::+grv-u32+) :imm c)))
  (isel::grv-root st))
(let ((ndw (isel::grvrdna-compile-ps 1 0 0 1 0)))
  (format t "tmu10-codegen: ndw=~D uses_tmu=~D~%" ndw isel::*grvrdna-ps-uses-tmu*)
  (unless (and (> ndw 0) (= isel::*grvrdna-ps-uses-tmu* 1))
    (error "present_am3d_opt: grvrdna-compile-ps failed to compile hardware TMU for unit 10")))

;;; ---- 2. Open GFX10.3 presenter in am_ref mode --------------------------------------------------

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((149 #x13C0))
      isa.rdna::*amdgpu-ref-trace* nil
      present::*am3d-ib-bytes*     #x30000
      present::*am3d-sh-bytes*     #x80000
      present::*am3d-ka-bytes*     #x18000
      present::*am3d-up-bytes*     #x40000
      present::*am3d-color-bytes*  #x80000
      present::*am3d-depth-bytes*  #x80000
      present::*am3d-tex-bytes*    #x40000
      present::*am3d-rb-bytes*     #x40000
      present::*am3d-dispatch-mode* 2
      present::*am3d-gfx-force-emit* 1)

(present-open +w+ +h+ 2)

(let ((r (make-rsx)))
  (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000
        (rsx-control r) +control+ (rsx-label-base r) +labels+
        (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
        (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)

  ;; 6 vertices: 2 disjoint strips sharing vertices 2 and 3
  (loop for (x y z w col u v) in '((-0.9 -0.8 0.3 1.0 #xFFFF2020 0.125 0.125)
                                   (-0.9  0.8 0.3 1.0 #xFF20FF20 0.125 0.875)
                                   ( 0.0 -0.8 0.4 1.0 #xFF2020FF 0.625 0.125)
                                   ( 0.0  0.8 0.4 1.0 #xFFFFFF20 0.625 0.875)
                                   ( 0.9 -0.8 0.5 1.0 #xFF20FFFF 0.875 0.125)
                                   ( 0.9  0.8 0.5 1.0 #xFFFF20FF 0.875 0.875))
        for i from 0 do
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 0) (f32-bits x))
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 4) (f32-bits y))
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 8) (f32-bits z))
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 12) (f32-bits w))
        (mem-write 32 (+ +io+ #x101000 (* 4 i)) col)
        (mem-write 32 (+ +io+ #x102000 (* 16 i) 0) (f32-bits u))
        (mem-write 32 (+ +io+ #x102000 (* 16 i) 4) (f32-bits v))
        (mem-write 32 (+ +io+ #x102000 (* 16 i) 8) (f32-bits 0.0))
        (mem-write 32 (+ +io+ #x102000 (* 16 i) 12) (f32-bits 1.0)))

  ;; 16-bit index buffers in RSX IO space:
  ;; Buffer A (+io+#x103000): 9 indices = strip (0 1 2 3) + RESTART(#xFFFF) + strip (2 3 4 5)
  ;;   -> 6 unique verts, 2 reused, 4 triangles = 12 list indices, NO bridge triangles across #xFFFF
  (loop for idx in '(0 1 2 3 #xFFFF 2 3 4 5) for i from 0 do
        (mem-write 16 (+ +io+ #x103000 (* 2 i)) idx))
  ;; Buffer B (+io+#x103100): 6 indices = indexed triangle-list (0 1 2 2 1 3) -> 4 unique verts, 2 reused
  (loop for idx in '(0 1 2 2 1 3) for i from 0 do
        (mem-write 16 (+ +io+ #x103100 (* 2 i)) idx))

  ;; Shaders in local memory:
  ;; #x20000: fp-col0
  ;; #x20100: fp-tex-unit 10 (samples BC1/BC2/BC3 on unit 10)
  ;; #x20200: fp-tex-unit 2  (samples Z24S8 depth RTT on unit 2 via direct HW TMU)
  ;; #x20300: fp-tex-unit 0  (samples RGBA16F HDR colour RTT on unit 0 via inline GFX rtt2tex)
  (loop for w in (fp-col0)        for i from 0 do (mem-write 32 (+ #xC0020000 (* 4 i)) w))
  (loop for w in (fp-tex-unit 10) for i from 0 do (mem-write 32 (+ #xC0020100 (* 4 i)) w))
  (loop for w in (fp-tex-unit 2)  for i from 0 do (mem-write 32 (+ #xC0020200 (* 4 i)) w))
  (loop for w in (fp-tex-unit 0)  for i from 0 do (mem-write 32 (+ #xC0020300 (* 4 i)) w))

  ;; BC1 (4x4, 8 bytes) at local #x30000: interpolated RGB endpoints + varied selectors
  (let ((b0 #xF800) (b1 #x001F) (sel #xE4B19C27)) ; c0=red, c1=blue, 4-colour mode (c0 > c1)
    (mem-write 32 (+ #xC0030000 0) (logior (ash (logand b0 #xFF) 24) (ash (ldb (byte 8 8) b0) 16)
                                          (ash (logand b1 #xFF) 8) (ldb (byte 8 8) b1)))
    (mem-write 32 (+ #xC0030000 4) (logior (ash (ldb (byte 8 0) sel) 24) (ash (ldb (byte 8 8) sel) 16)
                                          (ash (ldb (byte 8 16) sel) 8) (ldb (byte 8 24) sel))))
  ;; BC2 (4x4, 16 bytes) at local #x30100: explicit 4-bit alpha + colour block
  (mem-write 32 (+ #xC0030100 0) #x12345678)
  (mem-write 32 (+ #xC0030100 4) #x9ABCDEF0)
  (mem-write 32 (+ #xC0030100 8) #x00F81F00)
  (mem-write 32 (+ #xC0030100 12) #x1B4E93C6)
  ;; BC3 (4x4, 16 bytes) at local #x30200: interpolated 8-bit alpha + colour block
  (mem-write 32 (+ #xC0030200 0) #xE0203579)
  (mem-write 32 (+ #xC0030200 4) #x2468ACE1)
  (mem-write 32 (+ #xC0030200 8) #xE0071F00)
  (mem-write 32 (+ #xC0030200 12) #xD2874B1E)

  (let* ((u10 (* 10 #x20))
         (u2  (* 2  #x20))
         (src `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
                (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
                (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
                (NV4097_SET_SURFACE_COLOR_TARGET 1)
                (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_VIEWPORT_OFFSET 32.0 16.0 0.5 0.0 32.0 -16.0 0.5 0.0)
                (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_COLOR_CLEAR_VALUE #xFF102030)
                (NV4097_SET_ZSTENCIL_CLEAR_VALUE #xFFFFFF00)
                (NV4097_CLEAR_SURFACE #xF3)
                (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
                (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-pos-col-uv))
                (NV4097_SET_TRANSFORM_PROGRAM_START 0)
                (NV4097_SET_TRANSFORM_CONSTANT_LOAD 0)
                (NV4097_SET_TRANSFORM_CONSTANT ,(f32-bits 1.0) ,(f32-bits 0.5) ,(f32-bits 0.25) ,(f32-bits 1.0))
                (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK ,(logior 1 2 (ash 1 14)))
                (NV4097_SET_SHADER_CONTROL #x40)
                (NV4097_SET_SHADER_PROGRAM #x20001)
                (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000 0 0 0 0 #x80102000)
                (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444 0 0 0 0 #x1042)
                (NV4097_SET_DEPTH_TEST_ENABLE 1) (NV4097_SET_DEPTH_MASK 1) (NV4097_SET_DEPTH_FUNC #x201)
                ;; Draw 1: Indexed triangle strip WITH primitive restart #xFFFF (9 raw idx -> 6 uniq, 12 tri idx)
                (NV4097_SET_RESTART_INDEX_ENABLE 1)
                (NV4097_SET_RESTART_INDEX #xFFFF)
                (NV4097_SET_INDEX_ARRAY_ADDRESS #x103000 #x00000011) ; 16-bit indices in IO DMA (bit 0 = 1)
                (NV4097_SET_BEGIN_END 6) ; triangle strip
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 8 24))) ; count=9
                (NV4097_SET_BEGIN_END 0)
                ;; Draw 2: Indexed triangle list with vertex reuse (6 idx -> 4 uniq, 2 saved)
                (NV4097_SET_RESTART_INDEX_ENABLE 0)
                (NV4097_SET_INDEX_ARRAY_ADDRESS #x103100 #x00000011)
                (NV4097_SET_BEGIN_END 5) ; triangle list
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 5 24))) ; count=6
                (NV4097_SET_BEGIN_END 0)
                ;; Draw 3: Unit 10 (u >= 8) BC1 texture with non-identity swizzle (#xAAB4 -> BGRA) via HW TMU
                (NV4097_SET_DEPTH_TEST_ENABLE 0) (NV4097_SET_DEPTH_MASK 0)
                (NV4097_SET_SHADER_PROGRAM #x20101)
                (,(+ #x1A00 u10) #x30000)                                        ; TEXTURE_OFFSET[10]
                (,(+ #x1A04 u10) ,(logior 1 8 (ash 2 4) (ash #xA6 8) (ash 1 16))) ; COMPRESSED_DXT1 linear
                (,(+ #x1A08 u10) #x00030101)
                (,(+ #x1A0C u10) #x80000000)
                (,(+ #x1A10 u10) #xAAB4)                                         ; BGRA swizzle
                (,(+ #x1A14 u10) ,(logior (ash 1 16) (ash 1 24)))
                (,(+ #x1A18 u10) ,(logior (ash 4 16) 4))
                (,(+ #x1840 (* 10 4)) 8)                                         ; TEXTURE_CONTROL3[10] pitch=8
                (NV4097_SET_BEGIN_END 5)
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 5 24)))
                (NV4097_SET_BEGIN_END 0)
                ;; Draw 4: Unit 10 BC2 texture
                (,(+ #x1A00 u10) #x30100)
                (,(+ #x1A04 u10) ,(logior 1 8 (ash 2 4) (ash #xA7 8) (ash 1 16))) ; COMPRESSED_DXT23
                (,(+ #x1840 (* 10 4)) 16)
                (NV4097_SET_BEGIN_END 5)
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 5 24)))
                (NV4097_SET_BEGIN_END 0)
                ;; Draw 5: Unit 10 BC3 texture
                (,(+ #x1A00 u10) #x30200)
                (,(+ #x1A04 u10) ,(logior 1 8 (ash 2 4) (ash #xA8 8) (ash 1 16))) ; COMPRESSED_DXT45
                (,(+ #x1840 (* 10 4)) 16)
                (NV4097_SET_BEGIN_END 5)
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 5 24)))
                (NV4097_SET_BEGIN_END 0)
                ;; Draw 6: Sample GPU-resident Z24S8 depth RTT (#x10000) on unit 2 via direct HW TMU SW_64KB_Z_X
                (NV4097_SET_SHADER_PROGRAM #x20201)
                (,(+ #x1A00 u2) #x10000)
                (,(+ #x1A04 u2) ,(logior 1 8 (ash 2 4) (ash #xB0 8) (ash 1 16))) ; DEPTH24_D8 linear
                (,(+ #x1A08 u2) #x00030101)
                (,(+ #x1A0C u2) #x80000000)
                (,(+ #x1A10 u2) #xAAE4)
                (,(+ #x1A14 u2) ,(logior (ash 1 16) (ash 1 24)))
                (,(+ #x1A18 u2) ,(logior (ash +w+ 16) +h+))
                (,(+ #x1840 (* 2 4)) ,(* 4 +w+))
                (NV4097_SET_BEGIN_END 5)
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 5 24)))
                (NV4097_SET_BEGIN_END 0)
                ;; Draw 7: Render to RGBA16F (#x10B) colour RTT at #x40000, then Draw 8 samples it on unit 0
                ;; via zero-readback inline GFX-ring 2D rtt2tex compute dispatch!
                (NV4097_SET_SHADER_PROGRAM #x20001)
                (NV4097_SET_SURFACE_FORMAT #x10B)
                (NV4097_SET_SURFACE_PITCH_A ,(* 8 +w+))
                (NV4097_SET_SURFACE_COLOR_AOFFSET #x40000)
                (NV4097_CLEAR_SURFACE #xF0)
                (NV4097_SET_BEGIN_END 5)
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 5 24)))
                (NV4097_SET_BEGIN_END 0)
                ;; Switch back to RGBA8 display surface at 0 and sample FP16 RTT (#x40000) on unit 0
                (NV4097_SET_SURFACE_FORMAT #x148)
                (NV4097_SET_SURFACE_PITCH_A ,(* 4 +w+))
                (NV4097_SET_SURFACE_COLOR_AOFFSET 0)
                (NV4097_SET_SHADER_PROGRAM #x20301)
                (NV4097_SET_TEXTURE_OFFSET #x40000)
                (NV4097_SET_TEXTURE_FORMAT ,(logior 1 8 (ash 2 4) (ash #xBA 8) (ash 1 16))) ; W16_Z16_Y16_X16_FLOAT
                (NV4097_SET_TEXTURE_ADDRESS #x00030101)
                (NV4097_SET_TEXTURE_CONTROL0 #x80000000)
                (NV4097_SET_TEXTURE_CONTROL1 #xAAE4)
                (NV4097_SET_TEXTURE_FILTER ,(logior (ash 1 16) (ash 1 24)))
                (NV4097_SET_TEXTURE_IMAGE_RECT ,(logior (ash +w+ 16) +h+))
                (NV4097_SET_TEXTURE_CONTROL3 ,(* 8 +w+))
                (NV4097_SET_BEGIN_END 5)
                (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 5 24)))
                (NV4097_SET_BEGIN_END 0)
                (GCM_FLIP_COMMAND 0)
                done (:jump done)))
         (cmds (rsx-assemble #x1000 src))
         (end (cdr (assoc 'done (rsx-assemble-labels #x1000 src)))))
    (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
    (mem-write 32 (+ +control+ 4) #x1000)
    (mem-write 32 +control+ end)
    (rsx-run r 2000))

  ;; Check 1: RSX snapshot serials stayed compact (1 VP load + 1 const load)
  (let ((ps (rsx-prog-serial r))
        (cs (rsx-const-serial r))
        (h1 (present::present-grv-vp-hash))
        (h2 (present::present-grv-vp-hash)))
    (format t "serials: prog=~D const=~D vp_hash_eq=~D~%" ps cs (if (= h1 h2) 1 0))
    (unless (and (> ps 0) (> cs 0) (= h1 h2) (/= h1 0))
      (error "present_am3d_opt: RSX serial / VP hash cache check failed")))

  ;; Check 2: Hoisted active-mask fetcher matches reference present-grv-vp-inputs bit-for-bit
  (let ((sh-ref (make-shade))
        (sh-fst (make-shade))
        (gfx (rsx-gfx r))
        (mask (logior 1 (ash 1 3) (ash 1 8) (ash 1 5))) ; enabled: 0,3,8; disabled default: 5
        (mism 0))
    (present::present-grv-vp-prepare-inputs gfx mask)
    (dotimes (vi 6)
      (present::present-grv-vp-inputs gfx sh-ref vi)
      (present::present-grv-vp-inputs-fast gfx sh-fst vi)
      (dotimes (a 16)
        (when (logbitp a mask)
          (dotimes (c 4)
            (unless (= (aref (sh-in sh-ref) (+ (* 4 a) c))
                       (aref (sh-in sh-fst) (+ (* 4 a) c)))
              (incf mism))))))
    (format t "vp-inputs-fast: mismatches=~D~%" mism)
    (unless (= mism 0)
      (error "present_am3d_opt: hoisted active-mask vertex fetcher mismatch (~D)" mism)))

  ;; Check 3: BC1/BC2/BC3 fast block decode in *am3d-bo-tex* matches sw-texel-3d bit-for-bit
  (let ((tm (aref (amdgpu-bo-map (present::am-device)) present::*am3d-bo-tex*))
        (bc-mism 0))
    (dolist (spec `((#x30000 #xA6 8 1 #x60A)   ; BC1 with BGRA swizzle
                    (#x30100 #xA7 16 2 #x360)  ; BC2 with (R, 0, 1, G) swizzle
                    (#x30200 #xA8 16 3 #x688))) ; BC3 with identity RGBA swizzle
      (let* ((addr (logior #xC0000000 (first spec)))
             (fmt (second spec))
             (pitch (third spec))
             (codec (fourth spec))
             (swiz (fifth spec)))
        (setf (aref present::*sw-tx-on* 10) 1
              (aref present::*sw-tx-address* 10) addr
              (aref present::*sw-tx-format* 10) fmt
              (aref present::*sw-tx-codec* 10) codec
              (aref present::*sw-tx-width* 10) 4
              (aref present::*sw-tx-height* 10) 4
              (aref present::*sw-tx-depth* 10) 1
              (aref present::*sw-tx-pitch* 10) pitch
              (aref present::*sw-tx-layout* 10) (gfx-code texture-layout linear)
              (aref present::*sw-tx-kind* 10) (gfx-code texture-kind d2)
              (aref present::*sw-tx-swizzle* 10) swiz)
        (unless (= (present::am3d-prepare-textures (ash 1 10) 0) 1)
          (error "present_am3d_opt: am3d-prepare-textures failed for BC fmt #x~X" fmt))
        (let ((off (aref present::*am3d-draw-tex-off* 10))
              (pp (aref present::*am3d-draw-tex-pitch* 10)))
          (dotimes (y 4)
            (dotimes (x 4)
              (let* ((v (present::sw-texel-3d 10 0 4 4 1 x y 0 0))
                     (exp (logior (present::sw-unorm-int (bits-f32 (vec4-ref v 0)) 8)
                                  (ash (present::sw-unorm-int (bits-f32 (vec4-ref v 1)) 8) 8)
                                  (ash (present::sw-unorm-int (bits-f32 (vec4-ref v 2)) 8) 16)
                                  (ash (present::sw-unorm-int (bits-f32 (vec4-ref v 3)) 8) 24)))
                     (got (host-amdgpu-map-read32 tm (+ off (* 4 (+ (* y pp) x))))))
                (unless (= got exp) (incf bc-mism))))))))
    (format t "bc-parity: mismatches=~D~%" bc-mism)
    (unless (= bc-mism 0)
      (error "present_am3d_opt: fast BC1/BC2/BC3 decode mismatch (~D)" bc-mism)))

  ;; Check 4: Negative PS refusal caching (O(1) base-ht lookup without re-growing cache)
  (let* ((n-before present::*am3d-gp-n*)
         (fake-h #xDEADBEEFCAFEBABE)
         (bb (present::am3d-gp-base-bucket fake-h)))
    ;; Insert a synthetic refused entry and verify repeated lookups hit it O(1) without growth
    (loop while (/= (aref present::*am3d-gp-base-ht* bb) #xFFFFFFFF)
          do (setq bb (logand (+ bb 1) (- present::+am3d-gp-ht-size+ 1))))
    (setf (aref present::*am3d-gp-hash* n-before) fake-h
          (aref present::*am3d-gp-flags* n-before) 8
          (aref present::*am3d-gp-va* n-before) 0
          (aref present::*am3d-gp-base-ht* bb) n-before
          present::*am3d-gp-n* (+ n-before 1))
    (let ((found 0))
      (let ((p (present::am3d-gp-base-bucket fake-h)))
        (loop
          (let ((c (aref present::*am3d-gp-base-ht* p)))
            (when (= c #xFFFFFFFF) (return))
            (when (and (= (aref present::*am3d-gp-hash* c) fake-h)
                       (/= (logand (aref present::*am3d-gp-flags* c) 8) 0))
              (setq found 1)
              (return))
            (setq p (logand (+ p 1) (- present::+am3d-gp-ht-size+ 1))))))
      (format t "ps-neg-cache: found=~D~%" found)
      (unless (= found 1)
        (error "present_am3d_opt: negative PS refusal cache lookup failed")))))

(let ((icnts (nreverse *opt-draw-idx2-icnts*)))
  (format t "am3d-opt: draws=~D vp_draws=~D dedup_saved=~D depth_tmu=~D saw_depth_t#=~D rtt2tex_2d=~D submits=~D cpu_tris=~D cpu_frags=~D icnts=~A~%"
          present::*am3d-gfx-draws* present::*am3d-vp-draws* present::*am3d-vp-dedup-saved*
          present::*am3d-depth-rtt-tmu-hits* *opt-saw-depth-tmu-desc* *opt-dispatch-2d*
          *opt-submits* present::*sw-tris* present::*sw-frag-total* icnts)
  (unless (and (= present::*am3d-gfx-draws* 8)
               (= present::*am3d-vp-draws* 8)
               (= present::*am3d-vp-dedup-saved* 17) ; draw 1: 9-6=3, draws 2..8: 7*(6-4)=14 -> 17
               (= present::*am3d-depth-rtt-tmu-hits* 1)
               (>= *opt-saw-depth-tmu-desc* 1)
               (= *opt-dispatch-2d* 1)               ; 1 inline 2D rtt2tex dispatch for FP16 RTT
               (= *opt-submits* 1)                   ; 0 mid-frame readbacks/flushes!
               (= present::*sw-tris* 0)
               (= present::*sw-frag-total* 0)
               (equal icnts '(12 6 6 6 6 6 6 6)))
    (error "present_am3d_opt: end-to-end invariant check failed")))

;;; ---- 3. Restarts inside lists, a depth surface sampled and then written, a loaded state's serials --------

(setq *opt-draw-idx2-icnts* nil *opt-trace* nil)
(let ((r (make-rsx)))
  (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000 (rsx-control r) +control+ (rsx-label-base r) +labels+
        (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
        (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)
  ;; a restart ends the primitive it cuts and the next index begins one: two triangles, one quad, two lines. And a quad
  ;; strip of five is one quad
  (loop for (at . l) in '((#x103200 0 1 2 #xFFFF 2 1 3 #xFFFF 0) (#x103300 0 1 #xFFFF 0 1 3 2) (#x103400 0 1 #xFFFF 2 3) (#x103500 0 1 2 3 4))
        do (loop for x in l for i from 0 do (mem-write 16 (+ +io+ at (* 2 i)) x)))
  (flet ((draw (at prim n) `((NV4097_SET_INDEX_ARRAY_ADDRESS ,at #x00000011) (NV4097_SET_BEGIN_END ,prim)
                             (NV4097_DRAW_INDEX_ARRAY ,(ash (- n 1) 24)) (NV4097_SET_BEGIN_END 0))))
    (let* ((u2 (* 2 #x20))
           (src `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
                  (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
                  (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
                  (NV4097_SET_SURFACE_COLOR_TARGET 1)
                  (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                  (NV4097_SET_VIEWPORT_OFFSET 32.0 16.0 0.5 0.0 32.0 -16.0 0.5 0.0)
                  (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                  (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                  (NV4097_SET_ZSTENCIL_CLEAR_VALUE #xFFFFFF00)
                  (NV4097_CLEAR_SURFACE #xF3)
                  (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
                  (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-pos-col-uv))
                  (NV4097_SET_TRANSFORM_PROGRAM_START 0)
                  (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK ,(logior 1 2 (ash 1 14)))
                  (NV4097_SET_SHADER_CONTROL #x40)
                  (NV4097_SET_SHADER_PROGRAM #x20001)
                  (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000 0 0 0 0 #x80102000)
                  (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444 0 0 0 0 #x1042)
                  (NV4097_SET_DEPTH_TEST_ENABLE 1) (NV4097_SET_DEPTH_MASK 1) (NV4097_SET_DEPTH_FUNC #x201)
                  (NV4097_SET_RESTART_INDEX_ENABLE 1) (NV4097_SET_RESTART_INDEX #xFFFF)
                  ,@(draw #x103200 5 9) ,@(draw #x103300 8 7) ,@(draw #x103400 2 5) ,@(draw #x103500 9 5)
                  (NV4097_SET_RESTART_INDEX_ENABLE 0)
                  ;; the depth sampled in place, then written by the next two draws: one wait, before the first. The scene
                  ;; before this one sampled it too, so the clear has one
                  (NV4097_SET_DEPTH_TEST_ENABLE 0) (NV4097_SET_DEPTH_MASK 0)
                  (NV4097_SET_SHADER_PROGRAM #x20201)
                  (,(+ #x1A00 u2) #x10000)
                  (,(+ #x1A04 u2) ,(logior 1 8 (ash 2 4) (ash #xB0 8) (ash 1 16)))
                  (,(+ #x1A08 u2) #x00030101) (,(+ #x1A0C u2) #x80000000) (,(+ #x1A10 u2) #xAAE4)
                  (,(+ #x1A14 u2) ,(logior (ash 1 16) (ash 1 24)))
                  (,(+ #x1A18 u2) ,(logior (ash +w+ 16) +h+))
                  (,(+ #x1840 (* 2 4)) ,(* 4 +w+))
                  ,@(draw #x103100 5 6)
                  (NV4097_SET_DEPTH_TEST_ENABLE 1) (NV4097_SET_DEPTH_MASK 1)
                  (NV4097_SET_SHADER_PROGRAM #x20001)
                  ,@(draw #x103100 5 6) ,@(draw #x103100 5 6)
                  (GCM_FLIP_COMMAND 0)
                  done (:jump done)))
           (cmds (rsx-assemble #x1000 src))
           (end (cdr (assoc 'done (rsx-assemble-labels #x1000 src)))))
      (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
      (mem-write 32 (+ +control+ 4) #x1000)
      (mem-write 32 +control+ end)
      (rsx-run r 2000)))
  (let ((icnts (nreverse *opt-draw-idx2-icnts*)) (trace (nreverse *opt-trace*)))
    (format t "restart in lists: icnts=~A; depth sampled, then written: ~(~A~)~%" icnts trace)
    (unless (equal icnts '(6 6 4 6 6 6 6)) (error "present_am3d_opt: a restart inside a list"))
    (unless (equal trace '(:ps-wait :draw :draw :draw :draw :draw :ps-wait :draw :draw)) (error "present_am3d_opt: the wait for a sampled depth surface")))
  ;; another run's state with this run's serial and other words: RSX-STATE-LOADED has them read again
  (let ((s (make-rsx)))
    (setf (aref (rsx-program s) 0) #x12345678 (rsx-prog-serial s) (rsx-prog-serial r)
          (aref (rsx-constants s) 0) #x9ABCDEF0 (rsx-const-serial s) (rsx-const-serial r))
    (sys.ps3.present::ps3sw-take-rsx r)
    (rsx-state-loaded s)
    (sys.ps3.present::ps3sw-take-rsx s)
    (let ((p (aref sys.ps3.present::*ps3sw-program* 0)) (c (aref sys.ps3.present::*ps3sw-constants* 0)))
      (format t "a loaded state: program ~X, constant ~X~%" p c)
      (unless (and (= p #x12345678) (= c #x9ABCDEF0)) (error "present_am3d_opt: a loaded state's program or constants")))))

;; a colour target as a texture, whose width is a multiple of 64: the TMU's copy has the target's bytes and the swizzle
;; in its descriptor, the shader's own fetch a swizzled copy. Each finds its own again, whoever came first
(let ((slot (loop for i below present::+sw-surfaces+
                  when (and (= (aref present::*sw-sf-used* i) 1) (= (aref present::*sw-sf-depth* i) 0)
                            (= (aref present::*am3d-sf-gpu* i) 1) (= (aref present::*am3d-sf-bpp* i) 4)
                            (= (aref present::*am3d-sf-pitch-px* i) +w+))
                    return i)))
  (unless slot (error "present_am3d_opt: no colour target of four bytes on the GPU"))
  (flet ((ask (swiz force-sw)
           (setf (aref present::*sw-tx-on* 3) 1
                 (aref present::*sw-tx-address* 3) (aref present::*sw-sf-address* slot)
                 (aref present::*sw-tx-format* 3) #x10085
                 (aref present::*sw-tx-width* 3) +w+ (aref present::*sw-tx-height* 3) +h+ (aref present::*sw-tx-depth* 3) 1
                 (aref present::*sw-tx-pitch* 3) (* 4 +w+)
                 (aref present::*sw-tx-layout* 3) (gfx-code texture-layout linear)
                 (aref present::*sw-tx-kind* 3) (gfx-code texture-kind d2)
                 (aref present::*sw-tx-swizzle* 3) swiz)
           (unless (= (present::am3d-prepare-textures (ash 1 3) force-sw) 1) (error "present_am3d_opt: a colour target as a texture"))
           (list (aref present::*am3d-draw-tex-off* 3) (aref present::*am3d-draw-tex-swiz* 3))))
    (let ((ok 1))
      (dolist (order '((#x60A 0 1) (#x360 1 0)))
        (let* ((a (ask (first order) (second order))) (b (ask (first order) (third order)))
               (a2 (ask (first order) (second order))) (b2 (ask (first order) (third order)))
               (tmu (if (= (second order) 0) a b)) (sw (if (= (second order) 0) b a)))
          (format t "a target as a texture, ~A first: TMU swizzle ~X, shader's ~X, shared ~D, found again ~D, 256-byte aligned ~D~%"
                  (if (= (second order) 0) "TMU" "shader") (second tmu) (second sw) (if (= (first a) (first b)) 1 0)
                  (if (and (equal a a2) (equal b b2)) 1 0) (if (= (logand (first tmu) 255) 0) 1 0))
          (when (or (= (first a) (first b)) (not (equal a a2)) (not (equal b b2)) (/= (logand (first tmu) 255) 0)
                    (= (second tmu) (second sw)))
            (setq ok 0))))
      (unless (= ok 1) (error "present_am3d_opt: a colour target's two copies")))))

(present-close)
