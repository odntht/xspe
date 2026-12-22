;;;; draw.lisp - a draw on the raw host: triangles of vertices already shaded, rasterized by the Adreno and shaded by an ir3 fragment program, through KGSL with no driver.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The stream is the one Mesa's turnip sends on the a830 for a draw in sysmem (direct rendering), read from its
;;;; own capture on the POCO F8 Pro (tests/isa/adreno/bringup/tudraw.c, FD_RD_DUMP, Mesa's cffdump; notas' artifact
;;;; tudraw-a830-sysmem-noubwc): every register of the draw's state written, by its name in the database and its
;;;; value by field where the database has the field, raw where cffdump prints a float, a count or an unnamed field,
;;;; the zeros by name (a new context's registers are no promise). Where it differs from turnip's: the colour target
;;;; is linear (the CPU and the 2D engine read it), there is no preamble, no texture prefetch and no constants, and
;;;; the vertex stage is a pass-through: the vertices come shaded (the presenter's vertex programs run before), each
;;;; a vec4 position and N vec4 varyings, fetched as floats into r0 (the position) and r1 .. rN, which the stage's
;;;; outputs name as they are.
;;;;
;;;;   (adreno-draw k at scratch target pitch width height vbuf count nvary vs vs-instr fs fs-instr fs-regs fs-stack
;;;;                fs-quad fs-out fs-consts fs-nconsts rt descriptors st)
;;;;       the commands from the command buffer's dword AT: COUNT vertices at VBUF (a triangle list: 4 + 4 NVARY
;;;;       floats a vertex, the position in clip space) drawn into the target at TARGET (RT 0: RGBA8 unorm, 4 bytes
;;;;       a pixel; RT 1: RGBA32 uint, 16 bytes a pixel, the colour register's bits as they are; RT 2: RGBA8 unorm in
;;;;       the bytes A R G B (a console's A8R8G8B8 in its own memory: swap ZYXW, as Mesa's A8R8G8B8); PITCH bytes a row,
;;;;       WIDTH x HEIGHT, the viewport and the scissor its whole), the vertex program VS (VS-INSTR instructions:
;;;;       none needed but its end) and the fragment program FS (FS-INSTR instructions, FS-REGS full registers, a branch
;;;;       stack FS-STACK deep (0 for a program with no branch), FS-QUAD 1 when it takes a fine derivative (its quads
;;;;       run whole: LODPIXMASK, Mesa's need_full_quad), the first FS-NCONSTS words of FS-CONSTS its constants c[0] on,
;;;;       the
;;;;       barycentrics in r0.x and r0.y, its colour in register FS-OUT), the bindless descriptor set 0 at
;;;;       DESCRIPTORS (0: none), the depth buffer, the blending, the viewport and the scissor ST says (+ADR-ST-...+: a
;;;;       vector of 16 words, all 0 for no depth buffer, no blending, the whole target) -> the dword after them, or 0
;;;;       and why
;;;;
;;;; ST's depth buffer and blending, as turnip writes them on the M3 (tudraw zblend, artifacts of xspe-ubwc): word +ADR-ST-FUNC+ 0 for no depth
;;;; buffer, else 1 + the test's adreno_compare_func (2 LESS); +ADR-ST-WRITE+ 1 to write depth; the D32 buffer at
;;;; +ADR-ST-LO+/+ADR-ST-HI+ (64-byte aligned, GPU memory alone: the RB lays it out its own way), +ADR-ST-PITCH+ bytes a
;;;; row (a multiple of 256) for +ADR-ST-ROWS+ rows (a multiple of 32); +ADR-ST-BLEND+ 0 for no blending, else target
;;;; 0's RB_MRT BLEND_CONTROL (its factors and operations as the register holds them). No LRZ. Its viewport, when
;;;; +ADR-ST-VIEW+'s bit 0 is 1: +ADR-ST-XOFF+ .. +ADR-ST-ZSCALE+ the floats' bits of Vulkan's xf = xscale xd + xoffset (and
;;;; y, z), the scissor's inclusive corners +ADR-ST-SC-TL+ and +ADR-ST-SC-BR+ (x | y << 16) inside the target. Bit 1: the
;;;; clip volume's z begins at -w, not at 0; bit 2: z is not clipped, the depth clamped.
;;;;
;;;; The a8xx's and the a6xx's state each from its own capture (tudraw-a830- and tudraw-a610-sysmem-noubwc); the draw's
;;;; own values are the same registers on both. A chip with neither capture is refused, said.

(in-package :isa.adreno)

(declaim (type (unsigned-byte 32) *adr-cl-cntl*))
(defconstant +adr-cl-base+ (apr-chip-case (6 (adreno-reg-value "GRAS_CL_CNTL" :zero_gb_scale_z 1 :vp_clip_code_ignore 1))
                                          (8 (adreno-reg-value "GRAS_CL_CNTL" :z_clamp_enable 1 :zero_gb_scale_z 1 :vp_clip_code_ignore 1)))
  "GRAS_CL_CNTL as the captures have it: z clipped to 0 .. w")
(defparameter *adr-cl-cntl* +adr-cl-base+ "what the open command buffer has in GRAS_CL_CNTL")

(defconstant +adr-r63x+ #xfc)                    ; no register: the value is not given
(declaim (type (unsigned-byte 8) *adr-pre-sync* *adr-post-sync*))
(defparameter *adr-pre-sync* 2 "pre-draw barrier kind: 0 :none, 1 :wait (WFI), 2 :visible (apr-caches)")
(defparameter *adr-post-sync* 2 "post-draw barrier kind: 0 :none, 1 :wait (WFI), 2 :visible (apr-caches)")

(defmacro adr-zeros (m &rest regs)
  "each of REGS (a name, or (array index member)) written 0, a 64-bit one in two dwords"
  `(progn
     ,@(loop for r in regs
             collect (let* ((spec (if (consp r) (adreno-member-spec (first r) (third r)) (adreno-reg-spec r)))
                            (off (if (consp r) `(adreno-reg ,(first r) ,(second r) ,(third r)) `(adreno-reg ,r)))
                            (wide (> (fourth spec) 32)))
                       (if wide
                           `(progn (apr-put ,m (adreno-pkt4 ,off 2)) (apr-put ,m 0) (apr-put ,m 0))
                           `(apr-reg ,m ,off 0))))))

(defun adr-put64 (m reg v)
  "a 64-bit register REG written with V"
  (declare (type (unsigned-byte 32) m reg) (type (unsigned-byte 64) v))
  (apr-put m (adreno-pkt4 reg 2))
  (apr-put m (ldb (byte 32 0) v))
  (apr-put m (ldb (byte 32 32) v)))

(defun adr-disabled (first n)
  "the VPC's transfer-disable word of components 32 FIRST .. 32 FIRST + 31: a bit set for each component not among
   the N carried"
  (declare (type (unsigned-byte 32) first n))
  (let ((w 0))
    (declare (type (unsigned-byte 32) w))
    (dotimes (b 32)
      (when (>= (+ (* 32 first) b) n) (setq w (logior w (ash 1 b)))))
    w))

;; STATE-BLOCK a string literal: a macro, as adreno-reg-value takes its enum values when it expands
(defmacro adr-load-program (m op state-block program instructions)
  "the program at PROGRAM (INSTRUCTIONS of ir3) loaded into STATE-BLOCK by OP, a CP_LOAD_STATE6_*"
  `(progn (apr-put ,m (adreno-pkt7 ,op 3))
          (apr-put ,m (adreno-reg-value (:packet "CP_LOAD_STATE6" "0") :state_type "ST6_SHADER"
                                        :state_src "SS6_INDIRECT" :state_block ,state-block
                                        :num_unit (ash (+ ,instructions 15) -4)))
          (apr-put ,m (ldb (byte 32 0) ,program))
          (apr-put ,m (ldb (byte 32 32) ,program))))

(declaim (type (simple-array (unsigned-byte 32) (1024)) *adr-no-consts*))
(defvar *adr-no-consts* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
  "a fragment program's constants when it takes none")

(defconstant +adr-st-func+ 0)
(defconstant +adr-st-write+ 1)
(defconstant +adr-st-lo+ 2)
(defconstant +adr-st-hi+ 3)
(defconstant +adr-st-pitch+ 4)
(defconstant +adr-st-rows+ 5)
(defconstant +adr-st-blend+ 6)
(defconstant +adr-st-view+ 7)
(defconstant +adr-st-xoff+ 8)
(defconstant +adr-st-xscale+ 9)
(defconstant +adr-st-yoff+ 10)
(defconstant +adr-st-yscale+ 11)
(defconstant +adr-st-zoff+ 12)
(defconstant +adr-st-zscale+ 13)
(defconstant +adr-st-sc-tl+ 14)
(defconstant +adr-st-sc-br+ 15)
(declaim (type (simple-array (unsigned-byte 32) (16)) *adr-no-st*)
         (type (simple-array (unsigned-byte 32) (64)) *adr-ext*))
(defvar *adr-no-st* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
  "no depth buffer, no blending, the whole target")

;; Extended 3D pipeline state (*adr-ext*): 0 when disabled (+adr-ex-on+ = 0) so existing callers emit the exact
;; turnip-matched baseline stream. When +adr-ex-on+ = 1, unlocks hardware write masks, logic ops, blend constants,
;; alpha test, separate stencil buffer & stencil ops, lines/points, and MRT 1..4 on both A6xx and A8xx.
(defconstant +adr-ex-on+            0 "1 when extended 3D pipeline state is active")
(defconstant +adr-ex-prim+          1 "0 DI_PT_TRILIST, 1 DI_PT_LINELIST, 2 DI_PT_POINTLIST")
(defconstant +adr-ex-ptsize+        2 "12.4 fixed-point GRAS_SU_POINT_SIZE (0 -> default 1.0 = #x10)")
(defconstant +adr-ex-wmask+         3 "packed 4-bit RGBA write masks for RT0..RT3 (rt0 | rt1<<4 | rt2<<8 | rt3<<12)")
(defconstant +adr-ex-rop+           4 "bit 0: rop_enable; bits 1..4: a3xx_rop_code (0..15, default 12 ROP_COPY)")
(defconstant +adr-ex-bconst-r+      5 "RB_BLEND_CONSTANT_RED_FP32 bits")
(defconstant +adr-ex-bconst-g+      6 "RB_BLEND_CONSTANT_GREEN_FP32 bits")
(defconstant +adr-ex-bconst-b+      7 "RB_BLEND_CONSTANT_BLUE_FP32 bits")
(defconstant +adr-ex-bconst-a+      8 "RB_BLEND_CONSTANT_ALPHA_FP32 bits")
(defconstant +adr-ex-alpha+         9 "bit 0: alpha_test; bits 1..3: adreno_compare_func; bits 8..15: alpha_ref")
(defconstant +adr-ex-stencil-on+   10 "1: hardware stencil test enabled")
(defconstant +adr-ex-stencil-cntl+ 11 "packed RB_STENCIL_CNTL value")
(defconstant +adr-ex-stencil-ref+  12 "RB_STENCIL_REF_CNTL (front | back<<8)")
(defconstant +adr-ex-stencil-mask+ 13 "RB_STENCIL_MASK (front | back<<8)")
(defconstant +adr-ex-stencil-wmask+ 14 "RB_STENCIL_WRITE_MASK (front | back<<8)")
(defconstant +adr-ex-sbuf-lo+      15 "separate stencil buffer IOVA low 32")
(defconstant +adr-ex-sbuf-hi+      16 "separate stencil buffer IOVA high 32")
(defconstant +adr-ex-sbuf-pitch+   17 "separate stencil buffer row pitch in bytes (64-byte aligned)")
(defconstant +adr-ex-sbuf-rows+    18 "separate stencil buffer height in rows")
(defconstant +adr-ex-nmrt+         19 "active colour render target count (0 or 1 -> 1; 2..4 -> MRT 2..4)")
(defconstant +adr-ex-mrt-base+     20 "MRT 1..3 descriptors, 6 words each (lo, hi, pitch, rt-kind, blend, out-reg)")
(defvar *adr-ext* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "extended 3D pipeline state (zeroed by default for baseline turnip-matched draws)")

(defun adr-reset-ext ()
  "clear extended 3D pipeline state to baseline defaults"
  (dotimes (i 64) (setf (aref *adr-ext* i) 0))
  nil)

(defun adr-ext-nmrt ()
  "active render target count (1..4)"
  (if (= (aref *adr-ext* +adr-ex-on+) 1)
      (max 1 (min 4 (aref *adr-ext* +adr-ex-nmrt+)))
      1))

(defun adr-ext-wmask (i rt)
  "4-bit colour write mask for MRT I (0 when depth-only RT=3)"
  (declare (type (unsigned-byte 32) i rt))
  (cond ((= rt 3) 0)
        ((= (aref *adr-ext* +adr-ex-on+) 1) (logand (ash (aref *adr-ext* +adr-ex-wmask+) (* -4 i)) #xf))
        (t #xf)))

(defun adr-ext-out-mask (nmrt rt)
  "packed RB_PS_OUTPUT_MASK / SP_PS_OUTPUT_MASK for NMRT active targets"
  (declare (type (unsigned-byte 32) nmrt rt))
  (let ((w 0))
    (declare (type (unsigned-byte 32) w))
    (dotimes (i nmrt w)
      (setq w (logior w (ash (adr-ext-wmask i rt) (* 4 i)))))))

(defun adr-ext-blend (i st)
  "RB_MRT[I].BLEND_CONTROL word (0 = disabled)"
  (declare (type (unsigned-byte 32) i) (type (simple-array (unsigned-byte 32) (16)) st))
  (if (= i 0)
      (aref st +adr-st-blend+)
      (if (= (aref *adr-ext* +adr-ex-on+) 1)
          (aref *adr-ext* (+ +adr-ex-mrt-base+ (* 6 (- i 1)) 4))
          0)))

;; The draw's index buffer (*ADR-INDEX*). Off (+ADR-IX-ON+ 0): its COUNT corners are its vertices in their order. On: they are
;; the vertices that COUNT words of 32 bits at +ADR-IX-HI+ and +ADR-IX-LO+ number, of the +ADR-IX-VERTICES+ in its buffer
(defconstant +adr-ix-on+ 0)
(defconstant +adr-ix-lo+ 1)
(defconstant +adr-ix-hi+ 2)
(defconstant +adr-ix-vertices+ 3)
(declaim (type (simple-array (unsigned-byte 32) (4)) *adr-index*))
(defvar *adr-index* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))

(defun adr-vertex-bytes (count stride)
  "the bytes of the vertex buffer of a draw of COUNT corners"
  (declare (type (unsigned-byte 32) count stride))
  (* stride (if (= (aref *adr-index* +adr-ix-on+) 1) (aref *adr-index* +adr-ix-vertices+) count)))

(defun adr-emit-prim-draw (m count)
  "emit CP_DRAW_INDX_OFFSET for COUNT corners, auto-indexed or by *ADR-INDEX*, with *adr-ext* primitive type"
  (declare (type (unsigned-byte 32) m count))
  (let ((pt (if (= (aref *adr-ext* +adr-ex-on+) 1) (aref *adr-ext* +adr-ex-prim+) 0)) (ix (aref *adr-index* +adr-ix-on+)))
    (declare (type (unsigned-byte 32) pt ix))
    (macrolet ((initiator (prim)
                 `(if (= ix 1)
                      (adreno-reg-value (:packet "CP_DRAW_INDX_OFFSET" "0") :prim_type ,prim :source_select "DI_SRC_SEL_DMA"
                                        :vis_cull "USE_VISIBILITY" :index_size "INDEX4_SIZE_32_BIT")
                      (adreno-reg-value (:packet "CP_DRAW_INDX_OFFSET" "0") :prim_type ,prim
                                        :source_select "DI_SRC_SEL_AUTO_INDEX" :vis_cull "USE_VISIBILITY" :index_size 3))))
      (apr-put m (adreno-pkt7 (adreno-op "CP_DRAW_INDX_OFFSET") (if (= ix 1) 7 3)))
      (apr-put m (cond ((= pt 1) (initiator "DI_PT_LINELIST")) ((= pt 2) (initiator "DI_PT_POINTLIST")) (t (initiator "DI_PT_TRILIST")))))
    (apr-put m 1)
    (apr-put m count)
    (when (= ix 1)
      ;; the first index, the buffer's address, the indices it holds
      (apr-put m 0)
      (apr-put m (aref *adr-index* +adr-ix-lo+))
      (apr-put m (aref *adr-index* +adr-ix-hi+))
      (apr-put m count)))
  nil)

(defun adr-emit-ext-mrt-blend-alpha-stencil (m height st rt fs-out)
  "when *adr-ext* is active, emit extended MRT 1..3, write masks, logic ops, blend constants, alpha test, stencil, and point size"
  (declare (type (unsigned-byte 32) m height rt fs-out) (type (simple-array (unsigned-byte 32) (16)) st))
  (when (= (aref *adr-ext* +adr-ex-on+) 1)
    (let* ((nmrt (adr-ext-nmrt))
           (omask (adr-ext-out-mask nmrt rt))
           (rop-word (aref *adr-ext* +adr-ex-rop+))
           (rop-en (logand rop-word 1))
           (rop-code (if (= rop-en 1) (logand (ash rop-word -1) 15) 12))
           (alpha-w (aref *adr-ext* +adr-ex-alpha+))
           (alpha-en (logand alpha-w 1))
           (ptsz (aref *adr-ext* +adr-ex-ptsize+))
           (bmask 0)
           (rmask 0))
      (declare (type (unsigned-byte 32) nmrt omask rop-word rop-en rop-code alpha-w alpha-en ptsz bmask rmask))
      (when (> ptsz 0)
        (apr-reg m (adreno-reg "GRAS_SU_POINT_SIZE") ptsz))
      ;; MRT count and per-RT output masks
      (apr-reg m (adreno-reg "RB_PS_MRT_CNTL") (adreno-reg-value "RB_PS_MRT_CNTL" :mrt nmrt))
      (apr-reg m (adreno-reg "SP_PS_MRT_CNTL") (adreno-reg-value "SP_PS_MRT_CNTL" :mrt nmrt))
      (apr-reg m (adreno-reg "RB_PS_OUTPUT_MASK") omask)
      (apr-reg m (adreno-reg "SP_PS_OUTPUT_MASK") omask)
      ;; Extra MRT targets 1..nmrt-1
      (dotimes (i nmrt)
        (let* ((wm (adr-ext-wmask i rt))
               (bc (if (= rop-en 1) 0 (adr-ext-blend i st)))
               (bon (if (/= bc 0) 1 0)))
          (declare (type (unsigned-byte 32) wm bc bon))
          (when (= bon 1) (setq bmask (logior bmask (ash 1 i)) rmask (logior rmask (ash 1 i))))
          (when (= rop-en 1) (setq rmask (logior rmask (ash 1 i))))
          (when (> i 0)
            (let* ((base (+ +adr-ex-mrt-base+ (* 6 (- i 1))))
                   (lo (aref *adr-ext* base))
                   (hi (aref *adr-ext* (+ base 1)))
                   (mpitch (aref *adr-ext* (+ base 2)))
                   (mrt-kind (aref *adr-ext* (+ base 3)))
                   (mreg (aref *adr-ext* (+ base 5)))
                   (miova (logior lo (ash hi 32))))
              (declare (type (unsigned-byte 32) base lo hi mpitch mrt-kind mreg)
                       (type (unsigned-byte 64) miova))
              (apr-reg m (adreno-reg "RB_MRT" i "BUF_INFO")
                       (if (= mrt-kind 2)
                           (adr-rt-format mrt-kind ("RB_MRT" "BUF_INFO") :color_tile_mode "TILE6_LINEAR" :color_swap "ZYXW")
                           (adr-rt-format mrt-kind ("RB_MRT" "BUF_INFO") :color_tile_mode "TILE6_LINEAR" :color_swap "WZYX")))
              (apr-reg m (adreno-reg "RB_MRT" i "PITCH") (ash mpitch -6))
              (apr-reg m (adreno-reg "RB_MRT" i "ARRAY_PITCH") (ash (* mpitch height) -6))
              (adr-put64 m (adreno-reg "RB_MRT" i "BASE") miova)
              (apr-reg m (adreno-reg "SP_PS_MRT" i "REG")
                       (adr-rt-format mrt-kind ("SP_PS_MRT" "REG") :color_uint (if (= mrt-kind 1) 1 0)))
              (apr-reg m (adreno-reg "SP_PS_OUTPUT" i "REG")
                       (adreno-reg-value ("SP_PS_OUTPUT" "REG") :regid (if (= mreg 0) (+ fs-out (* 4 i)) mreg)))))
          (apr-reg m (adreno-reg "RB_MRT" i "CONTROL")
                   (adreno-reg-value ("RB_MRT" "CONTROL") :color_blend_en bon :alpha_blend_en bon
                                     :rop_enable rop-en :rop_code rop-code :component_enable wm))
          (apr-reg m (adreno-reg "RB_MRT" i "BLEND_CONTROL") bc)
          (apr-chip-case
           (8 (apr-reg m (adreno-reg "SP_MRT_BLEND_CNTL" i "REG")
                       (adreno-reg-value ("SP_MRT_BLEND_CNTL" "REG") :color_blend_en bon :alpha_blend_en bon
                                         :component_write_mask wm))))))
      (apr-reg m (adreno-reg "SP_BLEND_CNTL")
               (adreno-reg-value "SP_BLEND_CNTL" :enable_blend bmask :independent_blend_en 1))
      (apr-reg m (adreno-reg "RB_BLEND_CNTL")
               (adreno-reg-value "RB_BLEND_CNTL" :blend_reads_dest rmask :independent_blend 1 :sample_mask #xffff))
      ;; Blend constants
      (when (/= bmask 0)
        (apr-reg m (adreno-reg "RB_BLEND_CONSTANT_RED_FP32") (aref *adr-ext* +adr-ex-bconst-r+))
        (apr-reg m (adreno-reg "RB_BLEND_CONSTANT_GREEN_FP32") (aref *adr-ext* +adr-ex-bconst-g+))
        (apr-reg m (adreno-reg "RB_BLEND_CONSTANT_BLUE_FP32") (aref *adr-ext* +adr-ex-bconst-b+))
        (apr-reg m (adreno-reg "RB_BLEND_CONSTANT_ALPHA_FP32") (aref *adr-ext* +adr-ex-bconst-a+)))
      ;; Hardware alpha test
      (apr-reg m (adreno-reg "RB_ALPHA_TEST_CNTL")
               (if (= alpha-en 1)
                   (adreno-reg-value "RB_ALPHA_TEST_CNTL" :alpha_test 1
                                     :alpha_test_func (logand (ash alpha-w -1) 7)
                                     :alpha_ref (logand (ash alpha-w -8) #xff))
                   0))
      (apr-chip-case
       (8 (apr-reg m (adreno-reg "SP_ALPHA_TEST_CNTL")
                   (if (= alpha-en 1) (adreno-reg-value "SP_ALPHA_TEST_CNTL" :alpha_test 1) 0))))
      ;; Hardware stencil test & separate 8-bit stencil buffer
      (if (= (aref *adr-ext* +adr-ex-stencil-on+) 1)
          (let ((sbase (logior (aref *adr-ext* +adr-ex-sbuf-lo+)
                               (ash (aref *adr-ext* +adr-ex-sbuf-hi+) 32)))
                (spitch (aref *adr-ext* +adr-ex-sbuf-pitch+))
                (srows (aref *adr-ext* +adr-ex-sbuf-rows+)))
            (declare (type (unsigned-byte 64) sbase) (type (unsigned-byte 32) spitch srows))
            (apr-reg m (adreno-reg "GRAS_SU_STENCIL_CNTL")
                     (adreno-reg-value "GRAS_SU_STENCIL_CNTL" :stencil_enable 1))
            (apr-reg m (adreno-reg "RB_STENCIL_CNTL") (aref *adr-ext* +adr-ex-stencil-cntl+))
            (apr-chip-case
             (6 (apr-reg m (adreno-reg "RB_STENCIL_BUFFER_INFO")
                         (adreno-reg-value "RB_STENCIL_BUFFER_INFO" :separate_stencil 1)))
             (8 (apr-reg m (adreno-reg "RB_STENCIL_BUFFER_INFO")
                         (adreno-reg-value "RB_STENCIL_BUFFER_INFO" :separate_stencil 1 :tilemode "TILE6_LINEAR"))))
            (apr-reg m (adreno-reg "RB_STENCIL_BUFFER_PITCH") (ash spitch -6))
            (apr-reg m (adreno-reg "RB_STENCIL_BUFFER_ARRAY_PITCH") (ash (* spitch srows) -6))
            (adr-put64 m (adreno-reg "RB_STENCIL_BUFFER_BASE") sbase)
            (apr-reg m (adreno-reg "RB_STENCIL_REF_CNTL") (aref *adr-ext* +adr-ex-stencil-ref+))
            (apr-reg m (adreno-reg "RB_STENCIL_MASK") (aref *adr-ext* +adr-ex-stencil-mask+))
            (apr-reg m (adreno-reg "RB_STENCIL_WRITE_MASK") (aref *adr-ext* +adr-ex-stencil-wmask+)))
          (progn
            (apr-reg m (adreno-reg "GRAS_SU_STENCIL_CNTL") 0)
            (apr-reg m (adreno-reg "RB_STENCIL_CNTL") 0)))))
  nil)

(defmacro adr-rt-format (rt reg &rest fields)
  "REG's value with the colour format of target kind RT (0 RGBA8 unorm, 1 RGBA32 uint) and FIELDS"
  `(if (= ,rt 1)
       (adreno-reg-value ,reg :color_format "FMT6_32_32_32_32_UINT" ,@fields)
       (adreno-reg-value ,reg :color_format "FMT6_8_8_8_8_UNORM" ,@fields)))

;; The chip clips x and y at its guard band, not at the viewport's edges; the scissor cuts the rest. The band is a multiple of
;; the viewport, GRAS_CL_GUARDBAND_CLIP_ADJ, 3 bits of exponent and 6 of fraction: 254 at most. Its rasterizer's coordinates end
;; 32768 pixels from the target's corner (Mesa's fd_calc_guardband), so a wide viewport has a smaller one
(defconstant +adr-gb-most+ 511)
(declaim (type (unsigned-byte 32) *adr-guard*))
(defparameter *adr-guard* (logior +adr-gb-most+ (ash +adr-gb-most+ 16)) "what the open command buffer has in it: x's, y's in 16")

(defun adr-guard-of (offset scale)
  "the field of a viewport axis of OFFSET and SCALE (float words): the largest multiple whose coordinates the rasterizer has"
  (declare (type (unsigned-byte 32) offset scale))
  (let* ((o (bits-f32 offset)) (r (abs (bits-f32 scale))) (gb (if (= r 0.0) 0.0 (/ (min (+ 32768.0 o) (- 32767.0 o)) r)))
         (w (f32-bits gb)))
    (declare (type single-float o r gb) (type (unsigned-byte 32) w))
    ;; 256 and more: the most; under 1 (a viewport the rasterizer does not hold): the most too, as Mesa has it
    (if (or (not (>= gb 1.0)) (>= gb 256.0))
        +adr-gb-most+
        (logior (ash (- (ash w -23) 127) 6) (logand (ash w -17) 63)))))

(defun adr-guard (m st)
  "the guard band of ST's viewport, where the command buffer has another"
  (declare (type (unsigned-byte 32) m) (type (simple-array (unsigned-byte 32) (16)) st))
  (let ((x +adr-gb-most+) (y +adr-gb-most+))
    (declare (type (unsigned-byte 32) x y))
    (when (logbitp 0 (aref st +adr-st-view+))
      (setq x (adr-guard-of (aref st +adr-st-xoff+) (aref st +adr-st-xscale+)) y (adr-guard-of (aref st +adr-st-yoff+) (aref st +adr-st-yscale+))))
    (unless (= (logior x (ash y 16)) *adr-guard*)
      (setq *adr-guard* (logior x (ash y 16)))
      (apr-reg m (adreno-reg "GRAS_CL_GUARDBAND_CLIP_ADJ") (adreno-reg-value "GRAS_CL_GUARDBAND_CLIP_ADJ" :horz x :vert y))))
  nil)

(defun adr-clip-z (m st)
  "the clip volume's z that ST asks, where the command buffer has another"
  (declare (type (unsigned-byte 32) m) (type (simple-array (unsigned-byte 32) (16)) st))
  (let ((cl +adr-cl-base+) (view (aref st +adr-st-view+)))
    (declare (type (unsigned-byte 32) cl view))
    (when (logbitp 1 view) (setq cl (logandc2 cl (adreno-reg-value "GRAS_CL_CNTL" :zero_gb_scale_z 1))))
    (when (logbitp 2 view)
      (setq cl (logior cl (adreno-reg-value "GRAS_CL_CNTL" :znear_clip_disable 1 :zfar_clip_disable 1 :z_clamp_enable 1))))
    (unless (= cl *adr-cl-cntl*) (setq *adr-cl-cntl* cl) (apr-reg m (adreno-reg "GRAS_CL_CNTL") cl)))
  nil)

;; The draw's vertex program (*ADR-VS*). Off (+ADR-VS-ON+ 0): the vertices come shaded, the position and NVARY varyings, and
;; the program the caller gives is its end alone, each left where the fetch put it. On: +ADR-VS-NIN+ inputs from register
;; +ADR-VS-FIRST+ on, +ADR-VS-REGS+ registers and +ADR-VS-STACK+ levels of branches, +ADR-VS-NCONSTS+ words of
;; *ADR-VS-CONSTS* in its constants; its outputs the position in r0 and varying i in r(1 + i), as the other's, but varying
;; +ADR-VS-W+ (from 1; 0 none), which is the position's w. Its triangles are not culled yet: +ADR-VS-CULL+ is
;; GRAS_SU_CNTL's bits (1 the front faces culled, 2 the back ones, 4 a clockwise front).
(defconstant +adr-vs-on+ 0)
(defconstant +adr-vs-nin+ 1)
(defconstant +adr-vs-first+ 2)
(defconstant +adr-vs-regs+ 3)
(defconstant +adr-vs-stack+ 4)
(defconstant +adr-vs-nconsts+ 5)
(defconstant +adr-vs-cull+ 6)
(defconstant +adr-vs-w+ 7)
(declaim (type (simple-array (unsigned-byte 32) (16)) *adr-vs*) (type (simple-array (unsigned-byte 32) (1024)) *adr-vs-consts*)
         (type (unsigned-byte 32) *adr-su-cntl*))
(defvar *adr-vs* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *adr-vs-consts* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defconstant +adr-su-base+ #x00002010 "GRAS_SU_CNTL of a draw whose triangles are culled already")
(defparameter *adr-su-cntl* +adr-su-base+ "what the open command buffer has in GRAS_SU_CNTL")

(defun adr-vs-attributes (nvary)
  "the vec4s a vertex of the draw has in its buffer"
  (declare (type (unsigned-byte 32) nvary))
  (if (= (aref *adr-vs* +adr-vs-on+) 1) (aref *adr-vs* +adr-vs-nin+) (+ nvary 1)))

(defun adr-vs-fetch (m nattr)
  "the fetch of a vertex's NATTR vec4 floats, each into its register"
  (declare (type (unsigned-byte 32) m nattr))
  (let ((first (if (= (aref *adr-vs* +adr-vs-on+) 1) (aref *adr-vs* +adr-vs-first+) 0)))
    (declare (type (unsigned-byte 32) first))
    (dotimes (i nattr)
      (apr-reg m (adreno-reg "VFD_FETCH_INSTR" i "INSTR")
               (logior (adreno-reg-value ("VFD_FETCH_INSTR" "INSTR") :offset (* 16 i)
                                         :format "FMT6_32_32_32_32_FLOAT" :swap "WZYX" :float 1)
                       (ash 1 30)))                  ; UNK30, as turnip's
      (apr-reg m (adreno-reg "VFD_FETCH_INSTR" i "STEP_RATE") 1)
      (apr-reg m (adreno-reg "VFD_DEST_CNTL" i "INSTR")
               (adreno-reg-value ("VFD_DEST_CNTL" "INSTR") :writemask #xf :regid (* 4 (+ first i)))))
    (apr-reg m (adreno-reg "VFD_CNTL_0") (adreno-reg-value "VFD_CNTL_0" :fetch_cnt nattr :decode_cnt nattr))
    (apr-chip-case
     (8 (apr-reg m (adreno-reg "PC_VS_INPUT_CNTL") (adreno-reg-value "PC_VS_INPUT_CNTL" :instr_cnt nattr)))))
  nil)

(defun adr-vs-raster (m)
  "the culling the draw's vertices need, where the command buffer has another"
  (declare (type (unsigned-byte 32) m))
  (let ((su +adr-su-base+))
    (declare (type (unsigned-byte 32) su))
    (when (= (aref *adr-vs* +adr-vs-on+) 1) (setq su (logior su (logand (aref *adr-vs* +adr-vs-cull+) 7))))
    (unless (= su *adr-su-cntl*) (setq *adr-su-cntl* su) (apr-reg m (adreno-reg "GRAS_SU_CNTL") su)))
  nil)

(defun adr-vs-outputs (m nvary)
  "the vertex stage's outputs and where the VPC has them"
  (declare (type (unsigned-byte 32) m nvary))
  ;; the vertex stage's outputs: the varyings rI at 4 (I - 1), the position r0 after them
  (let ((nout (+ nvary 1)) (posloc (* 4 nvary))
        (w (if (= (aref *adr-vs* +adr-vs-on+) 1) (aref *adr-vs* +adr-vs-w+) 0)))
    (declare (type (unsigned-byte 32) nout posloc w))
    (apr-reg m (adreno-reg "SP_VS_OUTPUT_CNTL") nout)
    (dotimes (j (ash (+ nout 1) -1))
      (let* ((a (+ (* 2 j) 1)) (b (+ (* 2 j) 2))
             (ra (if (<= a nvary) (* 4 a) 0)) (rb (if (<= b nvary) (* 4 b) 0)))
        (declare (type (unsigned-byte 32) a b ra rb))
        ;; the position (r0) is the last output: after varying NVARY
        (when (= a nout) (setq ra 0))
        (when (= b nout) (setq rb 0))
        ;; the clip w as a varying: r0.w, its first component the one read
        (when (and (> w 0) (= a w)) (setq ra 3))
        (when (and (> w 0) (= b w)) (setq rb 3))
        (apr-reg m (adreno-reg "SP_VS_OUTPUT" j "REG")
                 (adreno-reg-value ("SP_VS_OUTPUT" "REG") :a_regid ra :a_compmask (if (= ra 3) 1 #xf) :b_regid rb
                                   :b_compmask (if (<= b nout) (if (= rb 3) 1 #xf) 0)))))
    (dotimes (j (ash (+ nout 3) -2))
      (let ((d 0))
        (declare (type (unsigned-byte 32) d))
        (dotimes (q 4)
          (let ((o (+ (* 4 j) q)))
            (declare (type (unsigned-byte 32) o))
            (when (< o nout) (setq d (logior d (ash (* 4 o) (* 8 q)))))))
        (apr-reg m (adreno-reg "SP_VS_VPC_DEST" j "REG") d)))
    (apr-reg m (adreno-reg "VPC_VS_CNTL")
             (adreno-reg-value "VPC_VS_CNTL" :stride_in_vpc (+ posloc 4) :positionloc posloc :psizeloc 255))
    (apr-reg m (adreno-reg "PC_VS_CNTL") (adreno-reg-value "PC_VS_CNTL" :stride_in_vpc (+ posloc 4)))
    (apr-reg m (adreno-reg "VPC_PS_CNTL")
             (adreno-reg-value "VPC_PS_CNTL" :numnonposvar posloc :primidloc 255 :varying 1 :viewidloc 255))
    (dotimes (j 4)
      (apr-reg m (adreno-reg "VPC_VARYING_LM_TRANSFER_CNTL" j "DISABLE") (adr-disabled j posloc))))
  nil)

(defun adr-vs-registers (m nattr)
  "SP_VS_CNTL_0: the registers and the branches of the draw's program, or those of NATTR vec4s that pass"
  (declare (type (unsigned-byte 32) m nattr))
  (let ((on (aref *adr-vs* +adr-vs-on+)))
    (declare (type (unsigned-byte 32) on))
    (apr-reg m (adreno-reg "SP_VS_CNTL_0")
             (adreno-reg-value "SP_VS_CNTL_0" :mergedregs 1 :threadmode "MULTI"
                               :fullregfootprint (if (= on 1) (aref *adr-vs* +adr-vs-regs+) nattr)
                               :branchstack (if (= on 1) (aref *adr-vs* +adr-vs-stack+) 0))))
  nil)

(defun adr-vs-const-config (m)
  "SP_VS_CONST_CONFIG: its constants' vec4s, the field counting 4s (0 with none)"
  (declare (type (unsigned-byte 32) m))
  (let ((n (if (= (aref *adr-vs* +adr-vs-on+) 1) (aref *adr-vs* +adr-vs-nconsts+) 0)))
    (declare (type (unsigned-byte 32) n))
    (apr-reg m (adreno-reg "SP_VS_CONST_CONFIG")
             (adreno-reg-value "SP_VS_CONST_CONFIG" :constlen (if (= n 0) 0 (ash (+ n 15) -4)) :enabled 1)))
  nil)

(defun adr-vs-constants (m)
  "the vertex program's constants, inline: c[0] on, a vec4 a unit"
  (declare (type (unsigned-byte 32) m))
  (let* ((n (if (= (aref *adr-vs* +adr-vs-on+) 1) (aref *adr-vs* +adr-vs-nconsts+) 0)) (units (ash (+ n 3) -2)))
    (declare (type (unsigned-byte 32) n units))
    (when (> n 0)
      (apr-put m (adreno-pkt7 (adreno-op "CP_LOAD_STATE6_GEOM") (+ 3 (* 4 units))))
      (apr-put m (adreno-reg-value (:packet "CP_LOAD_STATE6" "0") :dst_off 0 :state_type "ST6_CONSTANTS"
                                   :state_src "SS6_DIRECT" :state_block "SB6_VS_SHADER" :num_unit units))
      (apr-put m 0)
      (apr-put m 0)
      (dotimes (i (* 4 units)) (apr-put m (if (< i n) (aref *adr-vs-consts* i) 0)))))
  nil)

(defun adreno-draw (k at scratch target pitch width height vbuf count nvary vs vs-instr fs fs-instr fs-regs
                    fs-stack fs-quad fs-out fs-consts fs-nconsts rt descriptors st)
  "the commands of a draw of COUNT shaded vertices, from the command buffer's dword AT -> the dword after them, or
   0 and why"
  (declare (type kmd k) (type (unsigned-byte 32) at pitch width height count nvary vs-instr fs-instr fs-regs fs-stack fs-quad fs-out fs-nconsts rt)
           (type (simple-array (unsigned-byte 32) (1024)) fs-consts) (type (simple-array (unsigned-byte 32) (16)) st)
           (type (unsigned-byte 64) scratch target vbuf vs fs descriptors))
  (cond
    ((and (/= +apr-chip+ 6) (/= +apr-chip+ 8))
     (host-write-string "adreno: the draw has a state for the a6xx and the a8xx (their captures): this build's chip is A")
     (host-write-udec +apr-chip+) (host-write-string "XX") (host-newline) 0)
    ((> rt 3)
     (host-write-string "adreno: a draw's target kind ") (host-write-udec rt)
     (host-write-string " is refused: 0 (RGBA8 unorm), 1 (RGBA32 uint), 2 (RGBA8 unorm, bytes A R G B) or 3 (depth only)") (host-newline) 0)
    ((or (= width 0) (= height 0) (> width 16384) (> height 16384) (/= (logand pitch 63) 0)
         (< pitch (* (if (= rt 1) 16 4) width)))
     (host-write-string "adreno: a draw's target of ") (host-write-udec width) (host-write-string "x")
     (host-write-udec height) (host-write-string ", ") (host-write-udec pitch)
     (host-write-string " bytes a row, is refused: 1 to 16384 a side, rows 64-byte aligned and holding the width")
     (host-newline) 0)
    ((and (/= (aref st +adr-st-func+) 0)
          (or (> (aref st +adr-st-func+) 8) (> (aref st +adr-st-write+) 1) (/= (logand (aref st +adr-st-lo+) 63) 0)
              (/= (logand (aref st +adr-st-pitch+) 255) 0) (< (aref st +adr-st-pitch+) (* 4 width))
              (>= (aref st +adr-st-pitch+) 1048576) (/= (logand (aref st +adr-st-rows+) 31) 0)
              (< (aref st +adr-st-rows+) height)))
     (host-write-string "adreno: a depth buffer of test ") (host-write-udec (aref st +adr-st-func+))
     (host-write-string ", write ") (host-write-udec (aref st +adr-st-write+)) (host-write-string ", ")
     (host-write-udec (aref st +adr-st-pitch+)) (host-write-string " bytes a row and ") (host-write-udec (aref st +adr-st-rows+))
     (host-write-string " rows at ") (host-write-hex (logior (ash (aref st +adr-st-hi+) 32) (aref st +adr-st-lo+)) 16)
     (host-write-string " is refused: test 1 to 8, write 0 or 1, the base 64-byte aligned, rows a multiple of 256 bytes")
     (host-write-string " under 1 MiB holding the width, a multiple of 32 of them holding the height") (host-newline) 0)
    ((and (logbitp 0 (aref st +adr-st-view+))
          (or (> (logand (aref st +adr-st-sc-tl+) #xFFFF) (logand (aref st +adr-st-sc-br+) #xFFFF))
              (> (ash (aref st +adr-st-sc-tl+) -16) (ash (aref st +adr-st-sc-br+) -16))
              (>= (logand (aref st +adr-st-sc-br+) #xFFFF) width) (>= (ash (aref st +adr-st-sc-br+) -16) height)))
     (host-write-string "adreno: a scissor from ") (host-write-hex (aref st +adr-st-sc-tl+) 8)
     (host-write-string " to ") (host-write-hex (aref st +adr-st-sc-br+) 8)
     (host-write-string " (x | y << 16) is refused: its corners in order, inside the ") (host-write-udec width)
     (host-write-string "x") (host-write-udec height) (host-write-string " target") (host-newline) 0)
    ((or (= (adr-program-placed "vertex" vs) 0) (= (adr-program-placed "fragment" fs) 0)) 0)
    ((> fs-nconsts 1024)
     (host-write-string "adreno: a fragment program of ") (host-write-udec fs-nconsts)
     (host-write-string " constant words is refused: 1024 at most (c0 .. c255)") (host-newline) 0)
    ((> nvary 15)
     (host-write-string "adreno: a draw of ") (host-write-udec nvary)
     (host-write-string " varyings is refused: 15 vec4s at most (the vertex fetch's 16 attributes, the position one)")
     (host-newline) 0)
    (t
     (let* ((m (aref (kmd-map k) 0)) (nattr (adr-vs-attributes nvary)) (stride (* 16 nattr))
           (vx (f32-bits (* 0.5 (float width)))) (vy (f32-bits (* 0.5 (float height)))))
       (declare (type (unsigned-byte 32) m nattr stride vx vy))
       (setq *apr-at* at)
       ;; the chip's state: turnip's draw's zeros (depth, stencil, LRZ, blending off, the other stages), then its
       ;; registers as turnip has them; the draw's own values after them
       (apr-chip-case
        (8 ;; turnip's a8xx static init (tu6_init_static_regs + emit_vpc_attr_buf, tudraw-a830-sysmem-noubwc):
           ;; programmed under CP_SET_THREAD_BOTH before switching to BR so both BV and BR see the GMEM VPC
           ;; attribute/position buffer layout and static modes (a fresh KGSL context promises none of these)
           (apr-put m (adreno-pkt7 (adreno-op "CP_THREAD_CONTROL") 1))
           (apr-put m (adreno-reg-value (:packet "CP_THREAD_CONTROL" "0") :thread "CP_SET_THREAD_BOTH"))
           ;; every stage's cached state dropped, as turnip's init does: the programs below are loaded anew
           (apr-reg m (adreno-reg "SP_UPDATE_CNTL")
                    (adreno-reg-value "SP_UPDATE_CNTL" :vs_state 1 :hs_state 1 :ds_state 1 :gs_state 1 :fs_state 1
                                      :cs_state 1))
           (apr-put m (adreno-pkt7 (adreno-op "CP_WAIT_FOR_IDLE") 0))
           (adr-zeros m
              ("GRAS_BIN_FOVEAT_XY_FDM" 0 "OFFSET")
              ("GRAS_BIN_FOVEAT_XY_FDM" 1 "OFFSET")
              ("GRAS_BIN_FOVEAT_XY_FDM" 2 "OFFSET")
              ("GRAS_BIN_FOVEAT_XY_FDM" 3 "OFFSET")
              ("GRAS_BIN_FOVEAT_XY_FDM" 4 "OFFSET")
              ("GRAS_BIN_FOVEAT_XY_FDM" 5 "OFFSET")
              "RB_UNKNOWN_8818"
              "RB_UNKNOWN_8819"
              "RB_UNKNOWN_881A"
              "RB_UNKNOWN_881B"
              "RB_UNKNOWN_881C"
              "RB_UNKNOWN_881D"
              "RB_UNKNOWN_881E"
              "RB_LRZ_CNTL2"
              "SP_UNKNOWN_AB01"
              "SP_HLSQ_MODE_CNTL"
              "SP_UNKNOWN_AB23"
              "TPL1_PS_ROTATION_CNTL"
              "TPL1_PS_SWIZZLE_CNTL"
              "SP_GFX_USIZE"
              "SP_UNKNOWN_A9A8"
              "VPC_REPLACE_MODE_CNTL"
              "VPC_ROTATION_CNTL"
              "GRAS_SC_SCREEN_SCISSOR_CNTL"
              "VFD_RENDER_MODE"
              "RB_ALPHA_TEST_CNTL"
              "SP_ALPHA_TEST_CNTL"
              "RB_A2D_DEST_BUFFER_ARRAY_PITCH")
           (apr-reg m (adreno-reg "RB_RESOLVE_CNTL_5") #x00000001)
           (apr-reg m (adreno-reg "PC_UNKNOWN_980B") #x00800280)
           (apr-reg m (adreno-reg "SP_PERFCTR_SHADER_MASK") #x0000003f)
           (apr-reg m (adreno-reg "VFD_MODE_CNTL") (adreno-reg-value "VFD_MODE_CNTL" :vertex 1 :instance 1))
           (apr-reg m (adreno-reg "RB_MODE_CNTL") #x00000010)
           (apr-reg m (adreno-reg "TPL1_MODE_CNTL")
                    (adreno-reg-value "TPL1_MODE_CNTL" :isammode "ISAMMODE_GL" :texcoordroundmode "COORD_TRUNCATE"
                                      :nearestmipsnap "CLAMP_ROUND_TRUNCATE" :destdatatypeoverride 1
                                      :clamp_disable 1))
           (apr-reg m (adreno-reg "PC_HS_BUFFER_SIZE") #x00040000)
           (apr-reg m (adreno-reg "PC_TF_BUFFER_SIZE") #x00004040)
           ;; GMEM sysmem VPC attribute/position buffers derived from the model's :gmem-size and :num-ccu
           ;; (without these, VPC_POS_BUF and VPC_ATTR_BUF collide in GMEM on a830)
           (when (> +apr-vpc-attr-size+ 0)
             (apr-reg m (adreno-reg "VPC_ATTR_BUF_GMEM_SIZE") +apr-vpc-attr-size+)
             (apr-reg m (adreno-reg "VPC_ATTR_BUF_GMEM_BASE") +apr-vpc-attr-base+)
             (apr-reg m (adreno-reg "PC_ATTR_BUF_GMEM_SIZE") +apr-vpc-attr-size+)
             (apr-reg m (adreno-reg "VPC_POS_BUF_GMEM_SIZE") +apr-vpc-pos-size+)
             (apr-reg m (adreno-reg "VPC_POS_BUF_GMEM_BASE") +apr-vpc-pos-base+)
             (apr-reg m (adreno-reg "PC_POS_BUF_GMEM_SIZE") +apr-vpc-pos-size+)
             (apr-reg m (adreno-reg "VPC_BV_POS_BUF_GMEM_BASE") +apr-vpc-bv-pos-base+)
             (apr-reg m (adreno-reg "VPC_BV_POS_BUF_GMEM_SIZE") +apr-vpc-bv-pos-size+)
             (apr-reg m (adreno-reg "PC_BV_POS_BUF_GMEM_SIZE") +apr-vpc-bv-pos-size+))
           (apr-put m (adreno-pkt7 (adreno-op "CP_SET_DRAW_STATE") 3))
           (apr-put m (adreno-reg-value (:packet "CP_SET_DRAW_STATE" "" "0") :disable_all_groups 1))
           (apr-put m 0)
           (apr-put m 0)
           (apr-put m (adreno-pkt7 (adreno-op "CP_BV_BR_COUNT_OPS") 2))
           (apr-put m (adreno-reg-value (:packet "CP_BV_BR_COUNT_OPS" "0") :op "PIPE_SET_BR_OFFSET"))
           (apr-put m 1)
           (apr-put m (adreno-pkt7 (adreno-op "CP_THREAD_CONTROL") 1))
           (apr-put m (adreno-reg-value (:packet "CP_THREAD_CONTROL" "0") :thread "CP_SET_THREAD_BR"
                                        :concurrent_bin_disable 1))
           (adr-zeros m
              "GRAS_SU_DEPTH_CNTL"
              "GRAS_SU_STENCIL_CNTL"
              "GRAS_SU_RENDER_CNTL"
              "GRAS_SU_DEPTH_PLANE_CNTL"
              "GRAS_SU_POLY_OFFSET_SCALE"
              "GRAS_SU_POLY_OFFSET_OFFSET"
              "GRAS_SU_POLY_OFFSET_OFFSET_CLAMP"
              "GRAS_SU_DEPTH_BUFFER_INFO"
              "GRAS_QUALITY_BUFFER_INFO"
              "GRAS_QUALITY_BUFFER_DIMENSION"
              "GRAS_QUALITY_BUFFER_BASE"
              "GRAS_QUALITY_BUFFER_PITCH"
              ("GRAS_CL_VIEWPORT_ZCLAMP" 0 "MIN")
              "GRAS_LRZ_CB_CNTL"
              "GRAS_LRZ_PS_INPUT_CNTL"
              "GRAS_LRZ_BUFFER_BASE"
              "GRAS_LRZ_FAST_CLEAR_BUFFER_BASE"
              "GRAS_LRZ_BUFFER_PITCH"
              "GRAS_LRZ_PS_SAMPLEFREQ_CNTL"
              "GRAS_LRZ_CNTL2"
              "GRAS_LRZ_DEPTH_BUFFER_INFO"
              "GRAS_LRZ_BUFFER_SLICE_PITCH"
              "GRAS_CL_VS_CLIP_CULL_DISTANCE"
              "GRAS_CL_ARRAY_SIZE"
              "GRAS_BIN_FOVEAT"
              "GRAS_VRS_CONFIG"
              "GRAS_SU_STEREO_CNTL"
              "GRAS_SU_CONSERVATIVE_RAS_CNTL"
              "GRAS_SU_VS_SIV_CNTL"
              "GRAS_LRZ_CNTL"
              "GRAS_SC_CNTL"
              "GRAS_SC_RAS_MSAA_CNTL"
              "GRAS_SC_WINDOW_SCISSOR_TL"
              "GRAS_SC_MSAA_SAMPLE_POS_CNTL"
              ("GRAS_SC_SCREEN_SCISSOR" 0 "TL")
              ("GRAS_SC_VIEWPORT_SCISSOR" 0 "TL")
              ("GRAS_CL_VIEWPORT" 0 "ZOFFSET")
              "GRAS_A2D_SCISSOR_TL"
              "RB_RENDER_CNTL"
              "RB_RAS_MSAA_CNTL"
              "RB_MSAA_SAMPLE_POS_CNTL"
              "RB_PS_INPUT_CNTL"
              "RB_PS_OUTPUT_CNTL"
              "RB_DITHER_CNTL"
              "RB_SRGB_CNTL"
              "RB_PS_SAMPLEFREQ_CNTL"
              "RB_DEPTH_GMEM_DIMENSION"
              "RB_STENCIL_GMEM_DIMENSION"
              ("RB_MRT" 0 "BLEND_CONTROL")
              ("RB_MRT" 0 "BASE_GMEM")
              ("RB_MRT" 1 "BUF_INFO")
              ("RB_MRT" 1 "PITCH")
              ("RB_MRT" 1 "ARRAY_PITCH")
              ("RB_MRT" 1 "BASE")
              ("RB_MRT" 1 "BASE_GMEM")
              ("RB_MRT" 2 "BUF_INFO")
              ("RB_MRT" 2 "PITCH")
              ("RB_MRT" 2 "ARRAY_PITCH")
              ("RB_MRT" 2 "BASE")
              ("RB_MRT" 2 "BASE_GMEM")
              ("RB_MRT" 3 "BUF_INFO")
              ("RB_MRT" 3 "PITCH")
              ("RB_MRT" 3 "ARRAY_PITCH")
              ("RB_MRT" 3 "BASE")
              ("RB_MRT" 3 "BASE_GMEM")
              ("RB_MRT" 4 "BUF_INFO")
              ("RB_MRT" 4 "PITCH")
              ("RB_MRT" 4 "ARRAY_PITCH")
              ("RB_MRT" 4 "BASE")
              ("RB_MRT" 4 "BASE_GMEM")
              ("RB_MRT" 5 "BUF_INFO")
              ("RB_MRT" 5 "PITCH")
              ("RB_MRT" 5 "ARRAY_PITCH")
              ("RB_MRT" 5 "BASE")
              ("RB_MRT" 5 "BASE_GMEM")
              ("RB_MRT" 6 "BUF_INFO")
              ("RB_MRT" 6 "PITCH")
              ("RB_MRT" 6 "ARRAY_PITCH")
              ("RB_MRT" 6 "BASE")
              ("RB_MRT" 6 "BASE_GMEM")
              ("RB_MRT" 7 "BUF_INFO")
              ("RB_MRT" 7 "PITCH")
              ("RB_MRT" 7 "ARRAY_PITCH")
              ("RB_MRT" 7 "BASE")
              ("RB_MRT" 7 "BASE_GMEM")
              "RB_BLEND_CONSTANT_RED_FP32"
              "RB_BLEND_CONSTANT_GREEN_FP32"
              "RB_BLEND_CONSTANT_BLUE_FP32"
              "RB_BLEND_CONSTANT_ALPHA_FP32"
              "RB_DEPTH_PLANE_CNTL"
              "RB_DEPTH_CNTL"
              "RB_DEPTH_BUFFER_INFO"
              "RB_DEPTH_BUFFER_PITCH"
              "RB_DEPTH_BUFFER_ARRAY_PITCH"
              "RB_DEPTH_BUFFER_BASE"
              "RB_DEPTH_GMEM_BASE"
              "RB_DEPTH_BOUND_MIN"
              "RB_DEPTH_BOUND_MAX"
              "RB_STENCIL_CNTL"
              "RB_STENCIL_BUFFER_INFO"
              "RB_STENCIL_REF_CNTL"
              "RB_STENCIL_MASK"
              "RB_STENCIL_WRITE_MASK"
              "RB_WINDOW_OFFSET"
              "RB_LRZ_CNTL"
              ("RB_VIEWPORT_ZCLAMP_MIN" 0 "REG")
              "RB_RESOLVE_CNTL_3"
              "RB_RESOLVE_WINDOW_OFFSET"
              "RB_CLEAR_TARGET"
              "RB_VRS_CONFIG"
              "RB_BIN_FOVEAT"
              ("RB_COLOR_FLAG_BUFFER" 0 "PITCH")
              ("RB_MRT_GMEM_DIMENSION" 0 "REG")
              ("RB_MRT_GMEM_DIMENSION" 1 "REG")
              ("RB_MRT_GMEM_DIMENSION" 2 "REG")
              ("RB_MRT_GMEM_DIMENSION" 3 "REG")
              ("RB_MRT_GMEM_DIMENSION" 4 "REG")
              ("RB_MRT_GMEM_DIMENSION" 5 "REG")
              ("RB_MRT_GMEM_DIMENSION" 6 "REG")
              ("RB_MRT_GMEM_DIMENSION" 7 "REG")
              "VPC_STEREO_RENDERING_VIEWMASK"
              "VPC_SO_MAPPING_WPTR"
              ("VPC_VARYING_INTERP_MODE" 0 "MODE")
              ("VPC_VARYING_INTERP_MODE" 1 "MODE")
              ("VPC_VARYING_INTERP_MODE" 2 "MODE")
              ("VPC_VARYING_INTERP_MODE" 3 "MODE")
              ("VPC_VARYING_INTERP_MODE" 4 "MODE")
              ("VPC_VARYING_INTERP_MODE" 5 "MODE")
              ("VPC_VARYING_INTERP_MODE" 6 "MODE")
              ("VPC_VARYING_INTERP_MODE" 7 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 0 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 1 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 2 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 3 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 4 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 5 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 6 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 7 "MODE")
              "VPC_SO_CNTL"
              "VPC_RAST_STREAM_CNTL"
              "VPC_PC_CNTL"
              "VPC_UNKNOWN_CNTL"
              "PC_CNTL"
              "PC_PS_CNTL"
              "PC_DGEN_SU_CONSERVATIVE_RAS_CNTL"
              "PC_DGEN_SO_CNTL"
              "PC_DS_PARAM"
              "PC_RESTART_INDEX"
              "VFD_CNTL_6"
              "VFD_INDEX_OFFSET"
              "VFD_INSTANCE_START_OFFSET"
              "SP_VS_PROGRAM_COUNTER_OFFSET"
              "SP_VS_PVT_MEM_PARAM"
              "SP_VS_PVT_MEM_BASE"
              "SP_VS_PVT_MEM_SIZE"
              "SP_VS_PVT_MEM_STACK_OFFSET"
              "SP_VS_VGS_CNTL"
              "SP_HS_CONFIG"
              "SP_HS_CONST_CONFIG"
              "SP_DS_CONFIG"
              "SP_DS_CONST_CONFIG"
              "SP_GS_CONFIG"
              "SP_GS_CONST_CONFIG"
              "SP_PS_PROGRAM_COUNTER_OFFSET"
              "SP_PS_PVT_MEM_PARAM"
              "SP_PS_PVT_MEM_BASE"
              "SP_PS_PVT_MEM_SIZE"
              "SP_SRGB_CNTL"
              ("SP_PS_MRT" 1 "REG")
              ("SP_PS_MRT" 2 "REG")
              ("SP_PS_MRT" 3 "REG")
              ("SP_PS_MRT" 4 "REG")
              ("SP_PS_MRT" 5 "REG")
              ("SP_PS_MRT" 6 "REG")
              ("SP_PS_MRT" 7 "REG")
              "SP_PS_PVT_MEM_STACK_OFFSET"
              "SP_RENDER_CNTL"
              "SP_DITHER_CNTL"
              "SP_VRS_CONFIG"
              "SP_PS_VGS_CNTL"
              "SP_PS_OUTPUT_CONST_CNTL"
              "SP_PS_OUTPUT_CONST_MASK"
              "SP_BIN_SIZE"
              "SP_WINDOW_OFFSET"
              "SP_UPDATE_CNTL"
              "TPL1_A2D_WINDOW_OFFSET"
              "TPL1_A2D_BIN_SIZE"
              "TPL1_RAS_MSAA_CNTL"
              "TPL1_BIN_SIZE"
              "TPL1_WINDOW_OFFSET")
           (apr-reg m (adreno-reg "GRAS_CL_INTERP_CNTL") (adreno-reg-value "GRAS_CL_INTERP_CNTL" :ij_persp_pixel 1))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT_ZCLAMP" 0 "MAX") #x3f800000)  ; 1.000000
           (apr-reg m (adreno-reg "GRAS_LRZ_MRT_BUFFER_INFO_0") (adr-rt-format rt "GRAS_LRZ_MRT_BUFFER_INFO_0"))
           (apr-reg m (adreno-reg "GRAS_CL_CNTL") +adr-cl-base+)
           (apr-reg m (adreno-reg "GRAS_CL_GUARDBAND_CLIP_ADJ") (adreno-reg-value "GRAS_CL_GUARDBAND_CLIP_ADJ" :horz 511 :vert 511))
           (apr-reg m (adreno-reg "GRAS_SU_CNTL") #x00002010)
           (apr-reg m (adreno-reg "GRAS_SU_POINT_MINMAX") #xffc00001)
           (apr-reg m (adreno-reg "GRAS_SU_POINT_SIZE") #x00000010)  ; 1.000000
           (apr-reg m (adreno-reg "GRAS_RAST_CNTL") (adreno-reg-value "GRAS_RAST_CNTL" :mode "POLYMODE6_TRIANGLES"))
           (apr-reg m (adreno-reg "GRAS_MODE_CNTL") #x00000002)  ; 0x2
           (apr-reg m (adreno-reg "GRAS_SC_BIN_CNTL") (adreno-reg-value "GRAS_SC_BIN_CNTL" :render_mode "RENDERING_PASS" :lrz_feedback_zmode_mask "LRZ_FEEDBACK_EARLY_Z_OR_EARLY_Z_LATE_Z"))
           (apr-reg m (adreno-reg "GRAS_SC_DEST_MSAA_CNTL") (adreno-reg-value "GRAS_SC_DEST_MSAA_CNTL" :samples "MSAA_ONE" :msaa_disable 1))
           (apr-reg m (adreno-reg "RB_CNTL") (adreno-reg-value "RB_CNTL" :render_mode "RENDERING_PASS" :lrz_feedback_zmode_mask "LRZ_FEEDBACK_EARLY_Z_OR_EARLY_Z_LATE_Z"))
           (apr-reg m (adreno-reg "RB_DEST_MSAA_CNTL") (adreno-reg-value "RB_DEST_MSAA_CNTL" :samples "MSAA_ONE" :msaa_disable 1))
           (apr-reg m (adreno-reg "RB_INTERP_CNTL") (adreno-reg-value "RB_INTERP_CNTL" :ij_persp_pixel 1 :interp_en 1))
           (apr-reg m (adreno-reg "RB_PS_MRT_CNTL") (adreno-reg-value "RB_PS_MRT_CNTL" :mrt 1))
           (apr-reg m (adreno-reg "RB_PS_OUTPUT_MASK") (adreno-reg-value "RB_PS_OUTPUT_MASK" :rt0 (if (= rt 3) 0 #xf)))
           (apr-reg m (adreno-reg "RB_BUFFER_CNTL") (adreno-reg-value "RB_BUFFER_CNTL" :z_sysmem 1 :s_sysmem 1 :rt0_sysmem 1 :rt1_sysmem 1 :rt2_sysmem 1 :rt3_sysmem 1 :rt4_sysmem 1 :rt5_sysmem 1 :rt6_sysmem 1 :rt7_sysmem 1))
           (apr-reg m (adreno-reg "RB_PS_CNTL") (adreno-reg-value "RB_PS_CNTL" :pixlodenable 1 :lodpixmask fs-quad))
           (apr-reg m (adreno-reg "RB_BLEND_CNTL") (adreno-reg-value "RB_BLEND_CNTL" :independent_blend 1 :sample_mask #xffff))
           (apr-reg m (adreno-reg "RB_LB_PARAM_LIMIT") (adreno-reg-value "RB_LB_PARAM_LIMIT" :primallocthreshold 7))
           (apr-reg m (adreno-reg "RB_VIEWPORT_ZCLAMP_MAX" 0 "REG") #x3f800000)  ; 1.000000
           (apr-reg m (adreno-reg "VPC_SO_OVERRIDE") (adreno-reg-value "VPC_SO_OVERRIDE" :disable 1))
           (apr-reg m (adreno-reg "VPC_PS_RAST_CNTL") (adreno-reg-value "VPC_PS_RAST_CNTL" :mode "POLYMODE6_TRIANGLES"))
           (apr-reg m (adreno-reg "VPC_VS_CLIP_CULL_CNTL") (adreno-reg-value "VPC_VS_CLIP_CULL_CNTL" :clip_dist_03_loc 255 :clip_dist_47_loc 255))
           (apr-reg m (adreno-reg "VPC_VS_SIV_CNTL") (adreno-reg-value "VPC_VS_SIV_CNTL" :layerloc 255 :viewloc 255 :shadingrateloc 255))
           (apr-reg m (adreno-reg "VPC_RAST_CNTL") (adreno-reg-value "VPC_RAST_CNTL" :mode "POLYMODE6_TRIANGLES"))
           (apr-reg m (adreno-reg "VPC_STEREO_RENDERING_CNTL") (adreno-reg-value "VPC_STEREO_RENDERING_CNTL" :disablemultipos 1 :views 1))
           (apr-reg m (adreno-reg "PC_DGEN_RAST_CNTL") (adreno-reg-value "PC_DGEN_RAST_CNTL" :mode "POLYMODE6_TRIANGLES"))
           (apr-reg m (adreno-reg "PC_MODE_CNTL") #x00003f00)  ; 0x3f00
           (apr-reg m (adreno-reg "PC_STEREO_RENDERING_CNTL") (adreno-reg-value "PC_STEREO_RENDERING_CNTL" :disablemultipos 1 :views 1))
           (apr-reg m (adreno-reg "VFD_CNTL_1") (adreno-reg-value "VFD_CNTL_1" :regid4vtx #xfc :regid4inst #xfc :regid4primid #xfc :regid4viewid #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_2") (adreno-reg-value "VFD_CNTL_2" :regid_hsrelpatchid #xfc :regid_invocationid #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_3") (adreno-reg-value "VFD_CNTL_3" :regid_dsprimid #xfc :regid_dsrelpatchid #xfc :regid_tessx #xfc :regid_tessy #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_4") (adreno-reg-value "VFD_CNTL_4" :regid_dsviewid #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_5") (adreno-reg-value "VFD_CNTL_5" :regid_gsheader #xfc :regid_gsviewid #xfc))
           (apr-reg m (adreno-reg "VFD_STEREO_RENDERING_CNTL") (adreno-reg-value "VFD_STEREO_RENDERING_CNTL" :disablemultipos 1 :views 1))
           (apr-reg m (adreno-reg "SP_BLEND_CNTL") (adreno-reg-value "SP_BLEND_CNTL" :independent_blend_en 1))
           (apr-reg m (adreno-reg "SP_PS_OUTPUT_MASK") (adreno-reg-value "SP_PS_OUTPUT_MASK" :rt0 (if (= rt 3) 0 #xf)))
           (apr-reg m (adreno-reg "SP_PS_OUTPUT_CNTL") (adreno-reg-value "SP_PS_OUTPUT_CNTL" :depth_regid #xfc :sampmask_regid #xfc :stencilref_regid #xfc))
           (apr-reg m (adreno-reg "SP_PS_MRT_CNTL") (adreno-reg-value "SP_PS_MRT_CNTL" :mrt 1))
           (apr-reg m (adreno-reg "SP_PS_MRT" 0 "REG") (adr-rt-format rt ("SP_PS_MRT" "REG") :color_uint (if (= rt 1) 1 0)))
           (apr-reg m (adreno-reg "SP_PS_CNTL_1") (adreno-reg-value "SP_PS_CNTL_1" :sysval_regs_count 2 :defer_wave_alloc_dis 1 :evict_buf_mode #x1))
           (apr-reg m (adreno-reg "SP_PS_WAVE_CNTL") (adreno-reg-value "SP_PS_WAVE_CNTL" :varyings 1))
           (apr-reg m (adreno-reg "SP_LB_PARAM_LIMIT") (adreno-reg-value "SP_LB_PARAM_LIMIT" :primallocthreshold 7))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_0") (adreno-reg-value "SP_REG_PROG_ID_0" :faceregid #xfc :sampleid #xfc :samplemask #xfc :centerrhw #xfc))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_1") (adreno-reg-value "SP_REG_PROG_ID_1" :ij_persp_pixel #x0 :ij_linear_pixel #xfc :ij_persp_centroid #xfc :ij_linear_centroid #xfc))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_2") (adreno-reg-value "SP_REG_PROG_ID_2" :ij_persp_sample #xfc :ij_linear_sample #xfc :xycoordregid #xfc :zwcoordregid #xfc))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_3") (adreno-reg-value "SP_REG_PROG_ID_3" :linelengthregid #xfc :foveationqualityregid #xfc))
           (apr-reg m (adreno-reg "SP_MRT_BLEND_CNTL" 0 "REG")
                    (adreno-reg-value ("SP_MRT_BLEND_CNTL" "REG") :component_write_mask (if (= rt 3) 0 #xf)))
           (apr-reg m (adreno-reg "SP_MODE_CNTL") (adreno-reg-value "SP_MODE_CNTL" :constant_demotion_enable 1 :isammode "ISAMMODE_GL"))
           (apr-reg m (adreno-reg "TPL1_DEST_MSAA_CNTL") (adreno-reg-value "TPL1_DEST_MSAA_CNTL" :samples "MSAA_ONE" :msaa_disable 1))
           ;; no texture prefetch
           (apr-reg m (adreno-reg "SP_PS_INITIAL_TEX_LOAD_CNTL")
                    (adreno-reg-value "SP_PS_INITIAL_TEX_LOAD_CNTL" :constslotid 511 :constslotid4coord 511)))
        (6 ;; turnip's init of the a6xx (tu6_init_hw), as it writes it: the 3D pipe's modes and tunings no context
           ;; promises (the vertex fetch's and the RB's modes, the UCHE's and the HLSQ's), raw where cffdump names no field
           (apr-reg m (adreno-reg "TPL1_DBG_ECO_CNTL") #x00000000)
           (apr-reg m (adreno-reg "GRAS_DBG_ECO_CNTL") #x00000000)
           (apr-reg m (adreno-reg "SP_CHICKEN_BITS") #x00000000)
           (apr-reg m (adreno-reg "SP_DBG_ECO_CNTL") #x00000000)
           (apr-reg m (adreno-reg "HLSQ_DBG_ECO_CNTL") #x00000000)
           (apr-reg m (adreno-reg "VPC_DBG_ECO_CNTL") #x00000000)
           (apr-reg m (adreno-reg "UCHE_UNKNOWN_0E12") #x10000000)
           (apr-reg m (adreno-reg "RB_RBP_CNTL") #x00000001)
           (apr-reg m (adreno-reg "RB_DBG_ECO_CNTL") #x04100000)
           (apr-reg m (adreno-reg "SP_NC_MODE_CNTL_2") #x00000000)
           (apr-reg m (adreno-reg "TPL1_UNKNOWN_B605") #x00000044)
           (apr-reg m (adreno-reg "HLSQ_UNKNOWN_BE00") #x00000080)
           (apr-reg m (adreno-reg "HLSQ_UNKNOWN_BE01") #x00000000)
           (apr-reg m (adreno-reg "SP_GFX_USIZE") #x00000000)
           (apr-reg m (adreno-reg "TPL1_PS_ROTATION_CNTL") #x00000000)
           (apr-reg m (adreno-reg "SP_UNKNOWN_A9A8") #x00000000)
           (apr-reg m (adreno-reg "VFD_MODE_CNTL") #x00000003)
           (apr-reg m (adreno-reg "RB_MODE_CNTL") #x00000010)
           (apr-reg m (adreno-reg "GRAS_MODE_CNTL") #x00000002)
           (apr-reg m (adreno-reg "RB_UNKNOWN_8818") #x00000000)
           (apr-reg m (adreno-reg "RB_UNKNOWN_8819") #x00000000)
           (apr-reg m (adreno-reg "RB_UNKNOWN_881A") #x00000000)
           (apr-reg m (adreno-reg "RB_UNKNOWN_881B") #x00000000)
           (apr-reg m (adreno-reg "RB_UNKNOWN_881C") #x00000000)
           (apr-reg m (adreno-reg "RB_UNKNOWN_881D") #x00000000)
           (apr-reg m (adreno-reg "RB_UNKNOWN_881E") #x00000000)
           (apr-reg m (adreno-reg "RB_UNKNOWN_88F0") #x00000000)
           (apr-reg m (adreno-reg "VPC_REPLACE_MODE_CNTL") #x00000000)
           (apr-reg m (adreno-reg "VPC_ROTATION_CNTL") #x00000000)
           (apr-reg m (adreno-reg "TPL1_PS_SWIZZLE_CNTL") #x00000000)
           (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR_CNTL") #x00000000)
           (apr-reg m (adreno-reg "GRAS_SU_CONSERVATIVE_RAS_CNTL") #x00000000)
           (apr-reg m (adreno-reg "PC_DGEN_SU_CONSERVATIVE_RAS_CNTL") #x00000000)
           (apr-reg m (adreno-reg "VPC_UNKNOWN_9210") #x00000000)
           (apr-reg m (adreno-reg "VPC_UNKNOWN_9211") #x00000000)
           (apr-reg m (adreno-reg "VPC_LB_MODE_CNTL") #x00000000)
           (apr-reg m (adreno-reg "PC_CONTEXT_SWITCH_GFX_PREEMPTION_MODE") #x00000000)
           (apr-reg m (adreno-reg "TPL1_MODE_CNTL") #x000000a2)
           (apr-reg m (adreno-reg "VFD_RENDER_MODE") #x00000000)
           (apr-reg m (adreno-reg "RB_ALPHA_TEST_CNTL") #x00000000)
           ;; every stage's cached state dropped, as turnip's init does: the programs below are loaded anew
           (apr-reg m (adreno-reg "SP_UPDATE_CNTL")
                    (adreno-reg-value "SP_UPDATE_CNTL" :vs_state 1 :hs_state 1 :ds_state 1 :gs_state 1 :fs_state 1
                                      :cs_state 1 :cs_uav 1 :gfx_uav 1 :cs_shared_const 1 :gfx_shared_const 1
                                      :cs_bindless 31 :gfx_bindless 31))
           (adr-zeros m
              "GRAS_CL_VS_CLIP_CULL_DISTANCE"
              "GRAS_CL_ARRAY_SIZE"
              ("GRAS_CL_VIEWPORT" 0 "ZOFFSET")
              ("GRAS_CL_VIEWPORT_ZCLAMP" 0 "MIN")
              "GRAS_SU_DEPTH_PLANE_CNTL"
              "GRAS_SU_POLY_OFFSET_SCALE"
              "GRAS_SU_POLY_OFFSET_OFFSET"
              "GRAS_SU_POLY_OFFSET_OFFSET_CLAMP"
              "GRAS_SU_DEPTH_BUFFER_INFO"
              "GRAS_SU_VS_SIV_CNTL"
              "GRAS_SC_RAS_MSAA_CNTL"
              "GRAS_SC_MSAA_SAMPLE_POS_CNTL"
              ("GRAS_SC_SCREEN_SCISSOR" 0 "TL")
              ("GRAS_SC_VIEWPORT_SCISSOR" 0 "TL")
              "GRAS_SC_WINDOW_SCISSOR_TL"
              "GRAS_LRZ_CNTL"
              "GRAS_LRZ_PS_INPUT_CNTL"
              "GRAS_LRZ_BUFFER_BASE"
              "GRAS_LRZ_BUFFER_PITCH"
              "GRAS_LRZ_FAST_CLEAR_BUFFER_BASE"
              "GRAS_LRZ_PS_SAMPLEFREQ_CNTL"
              "GRAS_SU_DEPTH_CNTL"
              "GRAS_SU_STENCIL_CNTL"
              "GRAS_A2D_SCISSOR_TL"
              "RB_RAS_MSAA_CNTL"
              "RB_MSAA_SAMPLE_POS_CNTL"
              "RB_PS_INPUT_CNTL"
              "RB_PS_OUTPUT_CNTL"
              "RB_DITHER_CNTL"
              "RB_SRGB_CNTL"
              "RB_PS_SAMPLEFREQ_CNTL"
              ("RB_MRT" 0 "BLEND_CONTROL")
              ("RB_MRT" 0 "BASE_GMEM")
              ("RB_MRT" 1 "BUF_INFO")
              ("RB_MRT" 1 "PITCH")
              ("RB_MRT" 1 "ARRAY_PITCH")
              ("RB_MRT" 1 "BASE")
              ("RB_MRT" 1 "BASE_GMEM")
              ("RB_MRT" 2 "BUF_INFO")
              ("RB_MRT" 2 "PITCH")
              ("RB_MRT" 2 "ARRAY_PITCH")
              ("RB_MRT" 2 "BASE")
              ("RB_MRT" 2 "BASE_GMEM")
              ("RB_MRT" 3 "BUF_INFO")
              ("RB_MRT" 3 "PITCH")
              ("RB_MRT" 3 "ARRAY_PITCH")
              ("RB_MRT" 3 "BASE")
              ("RB_MRT" 3 "BASE_GMEM")
              ("RB_MRT" 4 "BUF_INFO")
              ("RB_MRT" 4 "PITCH")
              ("RB_MRT" 4 "ARRAY_PITCH")
              ("RB_MRT" 4 "BASE")
              ("RB_MRT" 4 "BASE_GMEM")
              ("RB_MRT" 5 "BUF_INFO")
              ("RB_MRT" 5 "PITCH")
              ("RB_MRT" 5 "ARRAY_PITCH")
              ("RB_MRT" 5 "BASE")
              ("RB_MRT" 5 "BASE_GMEM")
              ("RB_MRT" 6 "BUF_INFO")
              ("RB_MRT" 6 "PITCH")
              ("RB_MRT" 6 "ARRAY_PITCH")
              ("RB_MRT" 6 "BASE")
              ("RB_MRT" 6 "BASE_GMEM")
              ("RB_MRT" 7 "BUF_INFO")
              ("RB_MRT" 7 "PITCH")
              ("RB_MRT" 7 "ARRAY_PITCH")
              ("RB_MRT" 7 "BASE")
              ("RB_MRT" 7 "BASE_GMEM")
              "RB_BLEND_CONSTANT_RED_FP32"
              "RB_BLEND_CONSTANT_GREEN_FP32"
              "RB_BLEND_CONSTANT_BLUE_FP32"
              "RB_BLEND_CONSTANT_ALPHA_FP32"
              "RB_DEPTH_PLANE_CNTL"
              "RB_DEPTH_CNTL"
              "RB_DEPTH_BUFFER_INFO"
              "RB_DEPTH_BUFFER_PITCH"
              "RB_DEPTH_BUFFER_ARRAY_PITCH"
              "RB_DEPTH_BUFFER_BASE"
              "RB_DEPTH_GMEM_BASE"
              "RB_DEPTH_BOUND_MIN"
              "RB_DEPTH_BOUND_MAX"
              "RB_STENCIL_CNTL"
              "RB_STENCIL_BUFFER_INFO"
              "RB_STENCIL_REF_CNTL"
              "RB_STENCIL_MASK"
              "RB_STENCIL_WRITE_MASK"
              "RB_WINDOW_OFFSET"
              "RB_LRZ_CNTL"
              "RB_VIEWPORT_ZCLAMP_MIN"
              "RB_RESOLVE_CNTL_3"
              "RB_RESOLVE_WINDOW_OFFSET"
              ("RB_COLOR_FLAG_BUFFER" 0 "PITCH")
              "VPC_RAST_STREAM_CNTL"
              ("VPC_VARYING_INTERP_MODE" 0 "MODE")
              ("VPC_VARYING_INTERP_MODE" 1 "MODE")
              ("VPC_VARYING_INTERP_MODE" 2 "MODE")
              ("VPC_VARYING_INTERP_MODE" 3 "MODE")
              ("VPC_VARYING_INTERP_MODE" 4 "MODE")
              ("VPC_VARYING_INTERP_MODE" 5 "MODE")
              ("VPC_VARYING_INTERP_MODE" 6 "MODE")
              ("VPC_VARYING_INTERP_MODE" 7 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 0 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 1 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 2 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 3 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 4 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 5 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 6 "MODE")
              ("VPC_VARYING_REPLACE_MODE" 7 "MODE")
              "VPC_SO_MAPPING_WPTR"
              "VPC_SO_CNTL"
              "PC_DS_PARAM"
              "PC_RESTART_INDEX"
              "PC_POWER_CNTL"
              "PC_PS_CNTL"
              "PC_RAST_STREAM_CNTL"
              "PC_CNTL"
              "VFD_CNTL_6"
              "VFD_INDEX_OFFSET"
              "VFD_INSTANCE_START_OFFSET"
              "VFD_POWER_CNTL"
              "SP_VS_PROGRAM_COUNTER_OFFSET"
              "SP_VS_PVT_MEM_PARAM"
              "SP_VS_PVT_MEM_BASE"
              "SP_VS_PVT_MEM_SIZE"
              "SP_VS_PVT_MEM_STACK_OFFSET"
              "SP_HS_CONFIG"
              "SP_DS_CONFIG"
              "SP_GS_CONFIG"
              "SP_PS_PROGRAM_COUNTER_OFFSET"
              "SP_PS_PVT_MEM_PARAM"
              "SP_PS_PVT_MEM_BASE"
              "SP_PS_PVT_MEM_SIZE"
              "SP_SRGB_CNTL"
              ("SP_PS_OUTPUT" 0 "REG")
              ("SP_PS_MRT" 1 "REG")
              ("SP_PS_MRT" 2 "REG")
              ("SP_PS_MRT" 3 "REG")
              ("SP_PS_MRT" 4 "REG")
              ("SP_PS_MRT" 5 "REG")
              ("SP_PS_MRT" 6 "REG")
              ("SP_PS_MRT" 7 "REG")
              "SP_PS_INITIAL_TEX_LOAD_CNTL"
              "SP_PS_PVT_MEM_STACK_OFFSET"
              "TPL1_RAS_MSAA_CNTL"
              "TPL1_MSAA_SAMPLE_POS_CNTL"
              "TPL1_WINDOW_OFFSET"
              "SP_WINDOW_OFFSET"
              "SP_HS_CONST_CONFIG"
              "SP_DS_CONST_CONFIG"
              "SP_GS_CONST_CONFIG"
              "HLSQ_SHARED_CONSTS")
           (apr-reg m (adreno-reg "GRAS_CL_CNTL") +adr-cl-base+)
           (apr-reg m (adreno-reg "GRAS_CL_INTERP_CNTL") (adreno-reg-value "GRAS_CL_INTERP_CNTL" :ij_persp_pixel 1))
           (apr-reg m (adreno-reg "GRAS_CL_GUARDBAND_CLIP_ADJ") (adreno-reg-value "GRAS_CL_GUARDBAND_CLIP_ADJ" :horz 511 :vert 511))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT_ZCLAMP" 0 "MAX") #x3f800000)  ; 1.000000
           (apr-reg m (adreno-reg "GRAS_SU_CNTL") #x00002010)
           (apr-reg m (adreno-reg "GRAS_SU_POINT_MINMAX") #xffc00001)
           (apr-reg m (adreno-reg "GRAS_SU_POINT_SIZE") #x00000010)  ; 1.000000
           (apr-reg m (adreno-reg "GRAS_SC_CNTL") (adreno-reg-value "GRAS_SC_CNTL" :ccusinglecachelinesize #x2 :single_prim_mode "NO_FLUSH" :raster_mode "TYPE_TILED" :raster_direction "LR_TB" :sequenced_thread_distribution "DIST_SCREEN_COORD"))
           (apr-reg m (adreno-reg "GRAS_SC_BIN_CNTL") (adreno-reg-value "GRAS_SC_BIN_CNTL" :render_mode "RENDERING_PASS" :force_lrz_write_dis 1 :buffers_location "BUFFERS_IN_SYSMEM" :lrz_feedback_zmode_mask "LRZ_FEEDBACK_NONE"))
           (apr-reg m (adreno-reg "GRAS_SC_DEST_MSAA_CNTL") (adreno-reg-value "GRAS_SC_DEST_MSAA_CNTL" :samples "MSAA_ONE" :msaa_disable 1))
           (apr-reg m (adreno-reg "GRAS_LRZ_MRT_BUFFER_INFO_0") (adr-rt-format rt "GRAS_LRZ_MRT_BUFFER_INFO_0"))
           (apr-reg m (adreno-reg "RB_CNTL") (adreno-reg-value "RB_CNTL" :render_mode "RENDERING_PASS" :force_lrz_write_dis 1 :buffers_location "BUFFERS_IN_SYSMEM" :lrz_feedback_zmode_mask "LRZ_FEEDBACK_NONE"))
           (apr-reg m (adreno-reg "RB_RENDER_CNTL") (adreno-reg-value "RB_RENDER_CNTL" :ccusinglecachelinesize #x2 :raster_mode "TYPE_TILED" :raster_direction "LR_TB"))
           (apr-reg m (adreno-reg "RB_DEST_MSAA_CNTL") (adreno-reg-value "RB_DEST_MSAA_CNTL" :samples "MSAA_ONE" :msaa_disable 1))
           (apr-reg m (adreno-reg "RB_INTERP_CNTL") (adreno-reg-value "RB_INTERP_CNTL" :ij_persp_pixel 1 :interp_en 1))
           (apr-reg m (adreno-reg "RB_PS_MRT_CNTL") (adreno-reg-value "RB_PS_MRT_CNTL" :mrt 1))
           (apr-reg m (adreno-reg "RB_PS_OUTPUT_MASK") (adreno-reg-value "RB_PS_OUTPUT_MASK" :rt0 (if (= rt 3) 0 #xf)))
           (apr-reg m (adreno-reg "RB_BLEND_CNTL") (adreno-reg-value "RB_BLEND_CNTL" :independent_blend 1 :sample_mask #xffff))
           (apr-reg m (adreno-reg "RB_VIEWPORT_ZCLAMP_MAX") #x3f800000)  ; 1.000000
           (apr-reg m (adreno-reg "VPC_VS_CLIP_CULL_CNTL") (adreno-reg-value "VPC_VS_CLIP_CULL_CNTL" :clip_dist_03_loc 255 :clip_dist_47_loc 255))
           (apr-reg m (adreno-reg "VPC_VS_SIV_CNTL") #x00ffffff)
           (apr-reg m (adreno-reg "VPC_RAST_CNTL") (adreno-reg-value "VPC_RAST_CNTL" :mode "POLYMODE6_TRIANGLES"))
           (apr-reg m (adreno-reg "VPC_SO_OVERRIDE") (adreno-reg-value "VPC_SO_OVERRIDE" :disable 1))
           (apr-reg m (adreno-reg "VPC_VS_CLIP_CULL_CNTL_V2") (adreno-reg-value "VPC_VS_CLIP_CULL_CNTL_V2" :clip_dist_03_loc 255 :clip_dist_47_loc 255))
           (apr-reg m (adreno-reg "VPC_VS_SIV_CNTL_V2") #x00ffffff)
           (apr-reg m (adreno-reg "PC_MODE_CNTL") (adreno-reg-value "PC_MODE_CNTL" :count1 15))
           (apr-reg m (adreno-reg "PC_DGEN_RAST_CNTL") (adreno-reg-value "PC_DGEN_RAST_CNTL" :mode "POLYMODE6_TRIANGLES"))
           (apr-reg m (adreno-reg "PC_STEREO_RENDERING_CNTL") (adreno-reg-value "PC_STEREO_RENDERING_CNTL" :disablemultipos 1 :views 1))
           (apr-reg m (adreno-reg "VFD_CNTL_1") (adreno-reg-value "VFD_CNTL_1" :regid4vtx #xfc :regid4inst #xfc :regid4primid #xfc :regid4viewid #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_2") (adreno-reg-value "VFD_CNTL_2" :regid_hsrelpatchid #xfc :regid_invocationid #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_3") (adreno-reg-value "VFD_CNTL_3" :regid_dsprimid #xfc :regid_dsrelpatchid #xfc :regid_tessx #xfc :regid_tessy #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_4") (adreno-reg-value "VFD_CNTL_4" :regid_dsviewid #xfc))
           (apr-reg m (adreno-reg "VFD_CNTL_5") (adreno-reg-value "VFD_CNTL_5" :regid_gsheader #xfc :regid_gsviewid #xfc))
           (apr-reg m (adreno-reg "VFD_STEREO_RENDERING_CNTL") (adreno-reg-value "VFD_STEREO_RENDERING_CNTL" :disablemultipos 1 :views 1))
           (apr-reg m (adreno-reg "SP_BLEND_CNTL") (adreno-reg-value "SP_BLEND_CNTL" :independent_blend_en 1))
           (apr-reg m (adreno-reg "SP_PS_OUTPUT_MASK") (adreno-reg-value "SP_PS_OUTPUT_MASK" :rt0 (if (= rt 3) 0 #xf)))
           (apr-reg m (adreno-reg "SP_PS_OUTPUT_CNTL") (adreno-reg-value "SP_PS_OUTPUT_CNTL" :depth_regid #xfc :sampmask_regid #xfc :stencilref_regid #xfc))
           (apr-reg m (adreno-reg "SP_PS_MRT_CNTL") (adreno-reg-value "SP_PS_MRT_CNTL" :mrt 1))
           (apr-reg m (adreno-reg "SP_PS_MRT" 0 "REG") (adr-rt-format rt ("SP_PS_MRT" "REG") :color_uint (if (= rt 1) 1 0)))
           (apr-reg m (adreno-reg "SP_MODE_CNTL") (adreno-reg-value "SP_MODE_CNTL" :constant_demotion_enable 1 :isammode "ISAMMODE_GL"))
           (apr-reg m (adreno-reg "TPL1_DEST_MSAA_CNTL") (adreno-reg-value "TPL1_DEST_MSAA_CNTL" :samples "MSAA_ONE" :msaa_disable 1))
           (apr-reg m (adreno-reg "SP_PS_WAVE_CNTL") (adreno-reg-value "SP_PS_WAVE_CNTL" :threadsize "THREAD64" :varyings 1))
           (apr-reg m (adreno-reg "SP_LB_PARAM_LIMIT") (adreno-reg-value "SP_LB_PARAM_LIMIT" :primallocthreshold 7))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_0") (adreno-reg-value "SP_REG_PROG_ID_0" :faceregid #xfc :sampleid #xfc :samplemask #xfc :centerrhw #xfc))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_1") (adreno-reg-value "SP_REG_PROG_ID_1" :ij_persp_pixel #x0 :ij_linear_pixel #xfc :ij_persp_centroid #xfc :ij_linear_centroid #xfc))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_2") (adreno-reg-value "SP_REG_PROG_ID_2" :ij_persp_sample #xfc :ij_linear_sample #xfc :xycoordregid #xfc :zwcoordregid #xfc))
           (apr-reg m (adreno-reg "SP_REG_PROG_ID_3") (adreno-reg-value "SP_REG_PROG_ID_3" :linelengthregid #xfc :foveationqualityregid #xfc))
           (apr-reg m (adreno-reg "SP_UPDATE_CNTL") (adreno-reg-value "SP_UPDATE_CNTL" :gfx_bindless #x1f))))
       ;; direct rendering: the target in memory, the scissors and the viewport the whole of it
       (apr-chip-case
        (8 (apr-reg m (adreno-reg "RB_CLEAR_TARGET") (adreno-reg-value "RB_CLEAR_TARGET" :clear_mode "CLEAR_MODE_SYSMEM"))))
       (apr-reg m (adreno-reg "GRAS_SC_WINDOW_SCISSOR_TL") 0)
       (apr-reg m (adreno-reg "GRAS_SC_WINDOW_SCISSOR_BR")
                (adreno-reg-value "GRAS_SC_WINDOW_SCISSOR_BR" :x (- width 1) :y (- height 1)))
       (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR" 0 "BR")
                (adreno-reg-value ("GRAS_SC_SCREEN_SCISSOR" "BR") :x (- width 1) :y (- height 1)))
       (apr-reg m (adreno-reg "GRAS_SC_VIEWPORT_SCISSOR" 0 "BR")
                (adreno-reg-value ("GRAS_SC_VIEWPORT_SCISSOR" "BR") :x (- width 1) :y (- height 1)))
       (apr-reg m (adreno-reg "GRAS_A2D_SCISSOR_BR") (adreno-reg-value "GRAS_A2D_SCISSOR_BR" :x (- width 1) :y (- height 1)))
       (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XOFFSET") vx)
       (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XSCALE") vx)
       (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YOFFSET") vy)
       (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YSCALE") vy)
       (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "ZSCALE") #x3f800000)  ; 1.0
       (setq *adr-cl-cntl* +adr-cl-base+ *adr-guard* (logior +adr-gb-most+ (ash +adr-gb-most+ 16)))
       (adr-clip-z m st)
       (adr-guard m st)
       ;; the state's viewport and scissor, over the whole target's
       (when (logbitp 0 (aref st +adr-st-view+))
         (let ((tl (aref st +adr-st-sc-tl+)) (br (aref st +adr-st-sc-br+)))
           (declare (type (unsigned-byte 32) tl br))
           (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR" 0 "TL")
                    (adreno-reg-value ("GRAS_SC_SCREEN_SCISSOR" "TL") :x (logand tl #xFFFF) :y (ash tl -16)))
           (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR" 0 "BR")
                    (adreno-reg-value ("GRAS_SC_SCREEN_SCISSOR" "BR") :x (logand br #xFFFF) :y (ash br -16)))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XOFFSET") (aref st +adr-st-xoff+))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XSCALE") (aref st +adr-st-xscale+))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YOFFSET") (aref st +adr-st-yoff+))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YSCALE") (aref st +adr-st-yscale+))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "ZOFFSET") (aref st +adr-st-zoff+))
           (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "ZSCALE") (aref st +adr-st-zscale+))))
       ;; the colour target, linear; PITCH counts 64 bytes, ARRAY_PITCH a layer's bytes in 64s (RT 3: depth-only, no colour writes)
       (apr-reg m (adreno-reg "RB_MRT" 0 "CONTROL")
                (adreno-reg-value ("RB_MRT" "CONTROL") :rop_code "ROP_COPY" :component_enable (if (= rt 3) 0 #xf)))
       (apr-reg m (adreno-reg "RB_MRT" 0 "BUF_INFO")
                (if (= rt 2)
                    (adr-rt-format rt ("RB_MRT" "BUF_INFO") :color_tile_mode "TILE6_LINEAR" :color_swap "ZYXW")
                    (adr-rt-format rt ("RB_MRT" "BUF_INFO") :color_tile_mode "TILE6_LINEAR" :color_swap "WZYX")))
       (apr-reg m (adreno-reg "RB_MRT" 0 "PITCH") (ash pitch -6))
       (apr-reg m (adreno-reg "RB_MRT" 0 "ARRAY_PITCH") (ash (* pitch height) -6))
       (adr-put64 m (adreno-reg "RB_MRT" 0 "BASE") target)
       (adr-put64 m (adreno-reg "RB_COLOR_FLAG_BUFFER" 0 "ADDR") target)
       ;; the depth buffer and the blending, after the chip's zeros (turnip's zblend draw's values)
       (unless (= (aref st +adr-st-func+) 0)
         (let ((zbase (logior (ash (aref st +adr-st-hi+) 32) (aref st +adr-st-lo+))))
           (declare (type (unsigned-byte 64) zbase))
           (apr-reg m (adreno-reg "GRAS_SU_DEPTH_CNTL") (adreno-reg-value "GRAS_SU_DEPTH_CNTL" :z_test_enable 1))
           (apr-reg m (adreno-reg "GRAS_SU_DEPTH_BUFFER_INFO")
                    (adreno-reg-value "GRAS_SU_DEPTH_BUFFER_INFO" :depth_format "DEPTH6_32"))
           (apr-chip-case
            (6 (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_INFO")
                        (adreno-reg-value "RB_DEPTH_BUFFER_INFO" :depth_format "DEPTH6_32")))
            (8 (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_INFO")
                        (adreno-reg-value "RB_DEPTH_BUFFER_INFO" :depth_format "DEPTH6_32" :tilemode "TILE6_3"))))
           (apr-reg m (adreno-reg "RB_DEPTH_CNTL")
                    (adreno-reg-value "RB_DEPTH_CNTL" :z_test_enable 1 :z_write_enable (aref st +adr-st-write+)
                                      :zfunc (- (aref st +adr-st-func+) 1) :z_read_enable 1))
           (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_PITCH") (ash (aref st +adr-st-pitch+) -6))
           (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_ARRAY_PITCH") (ash (* (aref st +adr-st-pitch+) (aref st +adr-st-rows+)) -6))
           (adr-put64 m (adreno-reg "RB_DEPTH_BUFFER_BASE") zbase)
           (apr-reg m (adreno-reg "RB_DEPTH_BOUND_MAX") #x3f800000)))
       (unless (= (aref st +adr-st-blend+) 0)
         (apr-reg m (adreno-reg "SP_BLEND_CNTL") (adreno-reg-value "SP_BLEND_CNTL" :enable_blend 1 :independent_blend_en 1))
         (apr-chip-case
          (8 (apr-reg m (adreno-reg "SP_MRT_BLEND_CNTL" 0 "REG")
                      (adreno-reg-value ("SP_MRT_BLEND_CNTL" "REG") :color_blend_en 1 :alpha_blend_en 1
                                        :component_write_mask #xf))))
         (apr-reg m (adreno-reg "RB_BLEND_CNTL")
                  (adreno-reg-value "RB_BLEND_CNTL" :blend_reads_dest 1 :independent_blend 1 :sample_mask #xffff))
         (apr-reg m (adreno-reg "RB_MRT" 0 "CONTROL")
                  (adreno-reg-value ("RB_MRT" "CONTROL") :color_blend_en 1 :alpha_blend_en 1 :rop_code "ROP_COPY"
                                    :component_enable #xf))
         (apr-reg m (adreno-reg "RB_MRT" 0 "BLEND_CONTROL") (aref st +adr-st-blend+)))
       ;; the vertices: NATTR vec4 floats each, attribute I at 16 I into rI
       (adr-put64 m (adreno-reg "VFD_VERTEX_BUFFER" 0 "BASE") vbuf)
       (apr-reg m (adreno-reg "VFD_VERTEX_BUFFER" 0 "SIZE") (adr-vertex-bytes count stride))
       (apr-reg m (adreno-reg "VFD_VERTEX_BUFFER" 0 "STRIDE") stride)
       (adr-vs-fetch m nattr)
       (setq *adr-su-cntl* +adr-su-base+)
       (adr-vs-raster m)
       (adr-vs-outputs m nvary)
       ;; the vertex program: no preamble, registers r0 .. rN
       (adr-vs-registers m nattr)
       (apr-reg m (adreno-reg "SP_VS_CONFIG") (adreno-reg-value "SP_VS_CONFIG" :enabled 1))
       (adr-vs-const-config m)
       (apr-reg m (adreno-reg "SP_VS_INSTR_SIZE") (ash (+ vs-instr 15) -4))
       (adr-put64 m (adreno-reg "SP_VS_BASE") vs)
       ;; the fragment program: the barycentrics in r0.x (SP_REG_PROG_ID_1), its colour in FS-OUT
       (apr-reg m (adreno-reg "SP_PS_CNTL_0")
                (adreno-reg-value "SP_PS_CNTL_0" :threadsize "THREAD64" :varying 1 :inoutregoverlap 1
                                  :pixlodenable 1 :mergedregs 1 :threadmode "MULTI" :fullregfootprint fs-regs
                                  :branchstack fs-stack :lodpixmask fs-quad))
       (apr-reg m (adreno-reg "SP_PS_CONFIG")
                (adreno-reg-value "SP_PS_CONFIG" :bindless_tex 1 :bindless_samp 1 :enabled 1))
       ;; CONSTLEN: the constants' vec4s, its field counting 4s (as the compute's)
       (apr-reg m (adreno-reg "SP_PS_CONST_CONFIG")
                (adreno-reg-value "SP_PS_CONST_CONFIG" :constlen (if (= fs-nconsts 0) 0 (ash (+ fs-nconsts 15) -4))
                                  :enabled 1))
       (apr-reg m (adreno-reg "SP_PS_INSTR_SIZE") (ash (+ fs-instr 15) -4))
       (adr-put64 m (adreno-reg "SP_PS_BASE") fs)
       ;; the a6xx loads each program into its stage from memory (turnip's CP_LOAD_STATE6, SS6_INDIRECT); the a8xx
       ;; fetches it from SP_*_BASE itself
       (apr-chip-case
        (6 (adr-load-program m (adreno-op "CP_LOAD_STATE6_GEOM") "SB6_VS_SHADER" vs vs-instr)
           (adr-load-program m (adreno-op "CP_LOAD_STATE6_FRAG") "SB6_FS_SHADER" fs fs-instr)))
       (adr-vs-constants m)
       ;; the fragment program's constants, inline: c[0] on, a vec4 a unit
       (when (> fs-nconsts 0)
         (let ((units (ash (+ fs-nconsts 3) -2)))
           (declare (type (unsigned-byte 32) units))
           (apr-put m (adreno-pkt7 (adreno-op "CP_LOAD_STATE6_FRAG") (+ 3 (* 4 units))))
           (apr-put m (adreno-reg-value (:packet "CP_LOAD_STATE6" "0") :dst_off 0 :state_type "ST6_CONSTANTS"
                                        :state_src "SS6_DIRECT" :state_block "SB6_FS_SHADER" :num_unit units))
           (apr-put m 0)
           (apr-put m 0)
           (dotimes (i (* 4 units)) (apr-put m (if (< i fs-nconsts) (aref fs-consts i) 0)))))
       (apr-reg m (adreno-reg "SP_PS_OUTPUT" 0 "REG") (adreno-reg-value ("SP_PS_OUTPUT" "REG") :regid fs-out))
       (when (/= descriptors 0)
         (adr-put64 m (adreno-reg "SP_GFX_BINDLESS_BASE" 0 "DESCRIPTOR")
                    (logior descriptors (adreno-reg-value ("SP_GFX_BINDLESS_BASE" "DESCRIPTOR")
                                                          :desc_size "BINDLESS_DESCRIPTOR_64B")))
         ;; the a6xx's HLSQ keeps a copy of it, as turnip writes it there too
         (apr-chip-case
          (6 (adr-put64 m (adreno-reg "HLSQ_BINDLESS_BASE" 0 "DESCRIPTOR")
                        (logior descriptors (adreno-reg-value ("HLSQ_BINDLESS_BASE" "DESCRIPTOR")
                                                              :desc_size "BINDLESS_DESCRIPTOR_64B"))))))
       (apr-reg m (adreno-reg "SP_GFX_BINDLESS_INVALIDATE") 1)
       (when (= (aref *adr-ext* +adr-ex-on+) 1)
         (adr-emit-ext-mrt-blend-alpha-stencil m height st rt fs-out))
       ;; direct rendering, the caches clean before and after
       (apr-put m (adreno-pkt7 (adreno-op "CP_SET_MARKER") 1))
       (apr-put m (adreno-reg-value (:packet "CP_SET_MARKER" "0") :marker_mode "SET_RENDER_MODE"
                                    :mode "RM6_DIRECT_RENDER"))
       (apr-barrier m scratch *adr-pre-sync*)
       ;; no visibility stream in direct rendering: every draw is drawn (turnip's sysmem pass)
       (apr-put m (adreno-pkt7 (adreno-op "CP_SET_VISIBILITY_OVERRIDE") 1))
       (apr-put m 1)
       (apr-put m (adreno-pkt7 (adreno-op "CP_SET_MODE") 1))
       (apr-put m 0)
       ;; auto-indexed: the initiator, the instances, the indices (turnip's three; a fourth dword, FIRST_INDX, is an
       ;; indexed draw's: the CP took it as the next packet's header and faulted on the TS address after it)
       (adr-emit-prim-draw m count)
       ;; the target out of the caches before the CPU or the 2D engine reads it (when post-sync is requested)
       (apr-barrier m scratch *adr-post-sync*)
       *apr-at*))))

;;; ---- Partial-state gpustate delta emission (continuation draws in an already-initialized IB) --------

(defun adreno-draw-delta (k at scratch dirty target pitch width height vbuf count nvary vs vs-instr fs fs-instr fs-regs
                          fs-stack fs-quad fs-out fs-consts fs-nconsts rt descriptors st)
  "emit ONLY the dirty gpustate register groups (DIRTY bitmask: bit 0 RT, 1 depth-stencil, 2 blend/rop/alpha/wmask,
   3 raster/varyings/prim, 4 viewport, 5 scissor, 6 VS, 7 PS, 8 constants, 9 bindings) plus VFD base/size and
   CP_DRAW_INDX_OFFSET into an already-initialized IB at dword AT -> new AT, skipping the ~500-dw static preamble
   and mid-IB CP_WAIT_FOR_IDLE on both A6xx and A8xx; 0 and why for a program where the chip does not begin one"
  (declare (type kmd k)
           (type (unsigned-byte 32) at dirty pitch width height count nvary vs-instr fs-instr fs-regs fs-stack fs-quad
                 fs-out fs-nconsts rt)
           (type (simple-array (unsigned-byte 32) (1024)) fs-consts)
           (type (simple-array (unsigned-byte 32) (16)) st)
           (type (unsigned-byte 64) scratch target vbuf vs fs descriptors))
  (let* ((m (aref (kmd-map k) 0)) (nattr (adr-vs-attributes nvary)) (stride (* 16 nattr)))
    (declare (type (unsigned-byte 32) m nattr stride))
    (when (or (= (adr-program-placed "vertex" vs) 0) (= (adr-program-placed "fragment" fs) 0)) (return-from adreno-draw-delta 0))
    (setq *apr-at* at)
    ;; bit 0: render target(s)
    (when (logbitp 0 dirty)
      (apr-reg m (adreno-reg "GRAS_SC_WINDOW_SCISSOR_BR")
               (adreno-reg-value "GRAS_SC_WINDOW_SCISSOR_BR" :x (- width 1) :y (- height 1)))
      (apr-reg m (adreno-reg "GRAS_SC_VIEWPORT_SCISSOR" 0 "BR")
               (adreno-reg-value ("GRAS_SC_VIEWPORT_SCISSOR" "BR") :x (- width 1) :y (- height 1)))
      (apr-reg m (adreno-reg "GRAS_A2D_SCISSOR_BR")
               (adreno-reg-value "GRAS_A2D_SCISSOR_BR" :x (- width 1) :y (- height 1)))
      (apr-reg m (adreno-reg "GRAS_LRZ_MRT_BUFFER_INFO_0") (adr-rt-format rt "GRAS_LRZ_MRT_BUFFER_INFO_0"))
      (apr-reg m (adreno-reg "RB_MRT" 0 "BUF_INFO")
               (if (= rt 2)
                   (adr-rt-format rt ("RB_MRT" "BUF_INFO") :color_tile_mode "TILE6_LINEAR" :color_swap "ZYXW")
                   (adr-rt-format rt ("RB_MRT" "BUF_INFO") :color_tile_mode "TILE6_LINEAR" :color_swap "WZYX")))
      (apr-reg m (adreno-reg "RB_MRT" 0 "PITCH") (ash pitch -6))
      (apr-reg m (adreno-reg "RB_MRT" 0 "ARRAY_PITCH") (ash (* pitch height) -6))
      (adr-put64 m (adreno-reg "RB_MRT" 0 "BASE") target)
      (adr-put64 m (adreno-reg "RB_COLOR_FLAG_BUFFER" 0 "ADDR") target)
      (apr-reg m (adreno-reg "SP_PS_MRT" 0 "REG")
               (adr-rt-format rt ("SP_PS_MRT" "REG") :color_uint (if (= rt 1) 1 0))))
    ;; bit 1: depth + stencil
    (when (logbitp 1 dirty)
      (if (= (aref st +adr-st-func+) 0)
          (progn
            (apr-reg m (adreno-reg "GRAS_SU_DEPTH_CNTL") 0)
            (apr-reg m (adreno-reg "RB_DEPTH_CNTL") 0))
          (let ((zbase (logior (ash (aref st +adr-st-hi+) 32) (aref st +adr-st-lo+))))
            (declare (type (unsigned-byte 64) zbase))
            (apr-reg m (adreno-reg "GRAS_SU_DEPTH_CNTL") (adreno-reg-value "GRAS_SU_DEPTH_CNTL" :z_test_enable 1))
            (apr-reg m (adreno-reg "GRAS_SU_DEPTH_BUFFER_INFO")
                     (adreno-reg-value "GRAS_SU_DEPTH_BUFFER_INFO" :depth_format "DEPTH6_32"))
            (apr-chip-case
             (6 (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_INFO")
                         (adreno-reg-value "RB_DEPTH_BUFFER_INFO" :depth_format "DEPTH6_32")))
             (8 (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_INFO")
                         (adreno-reg-value "RB_DEPTH_BUFFER_INFO" :depth_format "DEPTH6_32" :tilemode "TILE6_3"))))
            (apr-reg m (adreno-reg "RB_DEPTH_CNTL")
                     (adreno-reg-value "RB_DEPTH_CNTL" :z_test_enable 1 :z_write_enable (aref st +adr-st-write+)
                                       :zfunc (- (aref st +adr-st-func+) 1) :z_read_enable 1))
            (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_PITCH") (ash (aref st +adr-st-pitch+) -6))
            (apr-reg m (adreno-reg "RB_DEPTH_BUFFER_ARRAY_PITCH")
                     (ash (* (aref st +adr-st-pitch+) (aref st +adr-st-rows+)) -6))
            (adr-put64 m (adreno-reg "RB_DEPTH_BUFFER_BASE") zbase)
            (apr-reg m (adreno-reg "RB_DEPTH_BOUND_MAX") #x3f800000)))
      (when (= (aref *adr-ext* +adr-ex-on+) 0)
        (apr-reg m (adreno-reg "GRAS_SU_STENCIL_CNTL") 0)
        (apr-reg m (adreno-reg "RB_STENCIL_CNTL") 0)))
    ;; bit 0, 1, or 2: blend / ROP / write-mask / alpha / MRT / stencil via ext helper or fast 1-RT blend path
    (if (= (aref *adr-ext* +adr-ex-on+) 1)
        (when (or (logbitp 0 dirty) (logbitp 1 dirty) (logbitp 2 dirty))
          (adr-emit-ext-mrt-blend-alpha-stencil m height st rt fs-out))
        (when (or (logbitp 0 dirty) (logbitp 2 dirty))
          (let ((bon (if (/= (aref st +adr-st-blend+) 0) 1 0))
                (wm (if (= rt 3) 0 #xf)))
            (declare (type (unsigned-byte 32) bon wm))
            (apr-reg m (adreno-reg "RB_PS_OUTPUT_MASK") (adreno-reg-value "RB_PS_OUTPUT_MASK" :rt0 wm))
            (apr-reg m (adreno-reg "SP_PS_OUTPUT_MASK") (adreno-reg-value "SP_PS_OUTPUT_MASK" :rt0 wm))
            (apr-reg m (adreno-reg "SP_BLEND_CNTL")
                     (adreno-reg-value "SP_BLEND_CNTL" :enable_blend bon :independent_blend_en 1))
            (apr-chip-case
             (8 (apr-reg m (adreno-reg "SP_MRT_BLEND_CNTL" 0 "REG")
                         (adreno-reg-value ("SP_MRT_BLEND_CNTL" "REG") :color_blend_en bon :alpha_blend_en bon
                                           :component_write_mask wm))))
            (apr-reg m (adreno-reg "RB_BLEND_CNTL")
                     (adreno-reg-value "RB_BLEND_CNTL" :blend_reads_dest bon :independent_blend 1 :sample_mask #xffff))
            (apr-reg m (adreno-reg "RB_MRT" 0 "CONTROL")
                     (adreno-reg-value ("RB_MRT" "CONTROL") :color_blend_en bon :alpha_blend_en bon
                                       :rop_code "ROP_COPY" :component_enable wm))
            (apr-reg m (adreno-reg "RB_MRT" 0 "BLEND_CONTROL") (aref st +adr-st-blend+)))))
    ;; bit 4: viewport
    (when (logbitp 4 dirty)
      (adr-clip-z m st)
      (adr-guard m st)
      (if (logbitp 0 (aref st +adr-st-view+))
          (progn
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XOFFSET") (aref st +adr-st-xoff+))
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XSCALE") (aref st +adr-st-xscale+))
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YOFFSET") (aref st +adr-st-yoff+))
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YSCALE") (aref st +adr-st-yscale+))
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "ZOFFSET") (aref st +adr-st-zoff+))
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "ZSCALE") (aref st +adr-st-zscale+)))
          (let ((vx (f32-bits (* 0.5 (float width)))) (vy (f32-bits (* 0.5 (float height)))))
            (declare (type (unsigned-byte 32) vx vy))
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XOFFSET") vx)
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "XSCALE") vx)
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YOFFSET") vy)
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "YSCALE") vy)
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "ZOFFSET") 0)
            (apr-reg m (adreno-reg "GRAS_CL_VIEWPORT" 0 "ZSCALE") #x3f800000))))
    ;; bit 5: scissor
    (when (logbitp 5 dirty)
      (if (logbitp 0 (aref st +adr-st-view+))
          (let ((tl (aref st +adr-st-sc-tl+)) (br (aref st +adr-st-sc-br+)))
            (declare (type (unsigned-byte 32) tl br))
            (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR" 0 "TL")
                     (adreno-reg-value ("GRAS_SC_SCREEN_SCISSOR" "TL") :x (logand tl #xFFFF) :y (ash tl -16)))
            (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR" 0 "BR")
                     (adreno-reg-value ("GRAS_SC_SCREEN_SCISSOR" "BR") :x (logand br #xFFFF) :y (ash br -16))))
          (progn
            (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR" 0 "TL") 0)
            (apr-reg m (adreno-reg "GRAS_SC_SCREEN_SCISSOR" 0 "BR")
                     (adreno-reg-value ("GRAS_SC_SCREEN_SCISSOR" "BR") :x (- width 1) :y (- height 1))))))
    ;; bit 3: raster / varying layout (VFD + VPC)
    (when (logbitp 3 dirty)
      (apr-reg m (adreno-reg "VFD_VERTEX_BUFFER" 0 "STRIDE") stride)
      (adr-vs-fetch m nattr)
      (adr-vs-outputs m nvary))
    ;; bit 6: vertex shader program
    (when (logbitp 6 dirty)
      (adr-vs-raster m)
      (adr-vs-registers m nattr)
      (apr-reg m (adreno-reg "SP_VS_INSTR_SIZE") (ash (+ vs-instr 15) -4))
      (adr-put64 m (adreno-reg "SP_VS_BASE") vs)
      (apr-chip-case
       (6 (adr-load-program m (adreno-op "CP_LOAD_STATE6_GEOM") "SB6_VS_SHADER" vs vs-instr))))
    ;; bit 7: fragment shader program
    (when (logbitp 7 dirty)
      (apr-chip-case
       (8 (apr-reg m (adreno-reg "RB_PS_CNTL") (adreno-reg-value "RB_PS_CNTL" :pixlodenable 1 :lodpixmask fs-quad))))
      (apr-reg m (adreno-reg "SP_PS_CNTL_0")
               (adreno-reg-value "SP_PS_CNTL_0" :threadsize "THREAD64" :varying 1 :inoutregoverlap 1
                                 :pixlodenable 1 :mergedregs 1 :threadmode "MULTI" :fullregfootprint fs-regs
                                 :branchstack fs-stack :lodpixmask fs-quad))
      (apr-reg m (adreno-reg "SP_PS_INSTR_SIZE") (ash (+ fs-instr 15) -4))
      (adr-put64 m (adreno-reg "SP_PS_BASE") fs)
      (apr-reg m (adreno-reg "SP_PS_OUTPUT" 0 "REG") (adreno-reg-value ("SP_PS_OUTPUT" "REG") :regid fs-out))
      (apr-chip-case
       (6 (adr-load-program m (adreno-op "CP_LOAD_STATE6_FRAG") "SB6_FS_SHADER" fs fs-instr))))
    ;; bit 8: fragment shader inline constants
    (when (logbitp 8 dirty)
      (apr-reg m (adreno-reg "SP_PS_CONST_CONFIG")
               (adreno-reg-value "SP_PS_CONST_CONFIG" :constlen (if (= fs-nconsts 0) 0 (ash (+ fs-nconsts 15) -4))
                                 :enabled 1))
      (when (> fs-nconsts 0)
        (let ((units (ash (+ fs-nconsts 3) -2)))
          (declare (type (unsigned-byte 32) units))
          (apr-put m (adreno-pkt7 (adreno-op "CP_LOAD_STATE6_FRAG") (+ 3 (* 4 units))))
          (apr-put m (adreno-reg-value (:packet "CP_LOAD_STATE6" "0") :dst_off 0 :state_type "ST6_CONSTANTS"
                                       :state_src "SS6_DIRECT" :state_block "SB6_FS_SHADER" :num_unit units))
          (apr-put m 0)
          (apr-put m 0)
          (dotimes (i (* 4 units)) (apr-put m (if (< i fs-nconsts) (aref fs-consts i) 0))))))
    ;; bit 9: bindless texture/sampler descriptors
    (when (logbitp 9 dirty)
      (when (/= descriptors 0)
        (adr-put64 m (adreno-reg "SP_GFX_BINDLESS_BASE" 0 "DESCRIPTOR")
                   (logior descriptors (adreno-reg-value ("SP_GFX_BINDLESS_BASE" "DESCRIPTOR")
                                                         :desc_size "BINDLESS_DESCRIPTOR_64B")))
        (apr-chip-case
         (6 (adr-put64 m (adreno-reg "HLSQ_BINDLESS_BASE" 0 "DESCRIPTOR")
                       (logior descriptors (adreno-reg-value ("HLSQ_BINDLESS_BASE" "DESCRIPTOR")
                                                             :desc_size "BINDLESS_DESCRIPTOR_64B"))))))
      (apr-reg m (adreno-reg "SP_GFX_BINDLESS_INVALIDATE") 1))
    ;; a vertex program of the draw's own: its constants, which each draw changes
    (when (= (aref *adr-vs* +adr-vs-on+) 1)
      (adr-vs-const-config m)
      (adr-vs-constants m))
    ;; Always update VFD vertex buffer slice and fire draw (with hazard-driven pre/post sync)
    (adr-put64 m (adreno-reg "VFD_VERTEX_BUFFER" 0 "BASE") vbuf)
    (apr-reg m (adreno-reg "VFD_VERTEX_BUFFER" 0 "SIZE") (adr-vertex-bytes count stride))
    (apr-barrier m scratch *adr-pre-sync*)
    (adr-emit-prim-draw m count)
    (apr-barrier m scratch *adr-post-sync*)
    *apr-at*))
