;;;; gpu.lisp - the PS5's GPU in the machine: submissions to the graphics ring, flips, interrupts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The command processor (src/isa/pm4, with gfx10's packets) runs a
;;;; submitted command buffer at once, whole, as the PS4's does
;;;; (src/sys/ps4/gpu.lisp): the GPU is synchronous with the CPU, its clock the
;;;; guest's (the CPU's instructions at 1.6 GHz, halved). What the machine
;;;; adds is the PS5's flip: libSceAgc writes it into the command buffer as a
;;;; tag in SQ_THREAD_TRACE_USERDATA_2 (bits 31:24 #xC7, the flip mode in
;;;; 11:8, the buffer in 7:3, #x1F none), the flip argument in
;;;; SQ_THREAD_TRACE_USERDATA_3, then a RELEASE_MEM that writes the buffer's
;;;; label and interrupts (KytyPS5's src/libs/agc.cpp, set_flip, and
;;;; src/graphics/guest_gpu/pm4.h [KYTYPS5]). The tag marks a flip pending;
;;;; the end of pipe after it queues it on the display (src/os/orbis/display.lisp).
;;;; Interrupts wait in *lvp* until the machine's libraries take them
;;;; (gpu-take-irq). A draw goes to the presenter (src/isel/rdnavk.lisp:
;;;; the programs translated, the colour target an image), and so does a
;;;; compute dispatch (its buffer stores back in guest memory before the
;;;; next packet). Nothing here
;;;; depends on the HLE.

(in-package :sys.ps5)

(defconstant +flip-tag+ #xC7)

(declaim (type u64 *gpu-submits* *gpu-flip-index* *gpu-flips*) (type u8 *gpu-flip-pending*))
(defparameter *gpu-submits* 0)
(defparameter *gpu-flip-pending* 0)
(defparameter *gpu-flip-index* 0)
(defparameter *gpu-flips* 0)

(defun gpu-submit (addr dwords)
  "run the command buffer of DWORDS dwords at ADDR -> its status (+lvp-ok+, +lvp-error+)"
  (declare (type u64 addr dwords))
  (let ((g *lvp*))
    ;; the first submission finds the registers in their power-on state: the clear state
    (when (= *gpu-submits* 0) (pm4-reset g))
    (setf (lvp-clock g) (floor *cpu-insns* 2))
    (setq *gpu-submits* (+ *gpu-submits* 1))
    (let ((r (pm4-run g (wrap 32 addr) (wrap 32 dwords))))
      (say 2 "gpu: submit " (hex addr 8) " " (udec dwords) " dwords: packets " (udec (lvp-packets g))
           " draws " (udec (lvp-draws g)) " unknown " (udec (lvp-unknown g)) " waits failed "
           (udec (lvp-waits-failed g)))
      r)))

(defun gpu-take-irq ()
  "the interrupts raised since the last call (bits +irq-eop+ ...), cleared"
  (let ((i (lvp-irq *lvp*)))
    (setf (lvp-irq *lvp*) 0)
    i))

;;; ---- what a draw runs, said (log 3) ---------------------------------------------------------------
;;; Registers by Mesa's gfx103.json [MESAREGS] (SH at #xB000, context at #x28000, UCONFIG at #x30000,
;;; four bytes each): SPI_SHADER_PGM_LO_PS #x2C08, SPI_SHADER_PGM_LO_ES #x2CC8 (the PS5's vertex stage,
;;; a GS: KytyPS5's agc.cpp [KYTYPS5]), SPI_SHADER_USER_DATA_PS_0 #x2C0C, _GS_0 #x2C8C, CB_COLOR0_BASE
;;; #xA318, CB_COLOR0_INFO #xA31C, VGT_PRIMITIVE_TYPE #xC242.

(declaim (type (simple-array u32 (32)) *gpu-said*) (type u32 *gpu-said-n*))
(defparameter *gpu-said* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *gpu-said-n* 0)

(defun gpu-say-program (what lo hi ud)
  "the program of stage WHAT (0 GS, 1 PS, 2 CS) at PGM_LO/HI LO HI (its user data at register UD): its address, user data, and, the first
   time, its instructions to S_ENDPGM"
  (declare (type u32 what lo hi ud))
  (let ((a (wrap 32 (logior (ash lo 8) (ash (logand hi #xFF) 40)))) (g *lvp*))
    (say-on 3 "gpu:   ") (case what (0 (say-on 3 "GS")) (1 (say-on 3 "PS")) (otherwise (say-on 3 "CS")))
    (say 3 " at " (hex a 8) " user data " (hex (pm4-reg g ud) 8) " " (hex (pm4-reg g (+ ud 1)) 8)
         " " (hex (pm4-reg g (+ ud 2)) 8) " " (hex (pm4-reg g (+ ud 3)) 8))
    (unless (or (= a 0) (dotimes (i *gpu-said-n* nil) (when (= (aref *gpu-said* i) a) (return t))))
      (when (< *gpu-said-n* 32) (setf (aref *gpu-said* *gpu-said-n*) a) (setq *gpu-said-n* (+ *gpu-said-n* 1)))
      (let ((at a) (end (+ a 8192)))
        (declare (type u32 at end))
        (loop while (< at end) do
          (let* ((lo (mem-read 32 at :le)) (hi (mem-read 32 (+ at 4) :le)) (n (isa.rdna:rdna-insn-dwords lo hi)))
            (when (>= *fmt-verbose* 3)
              (host-write-string "gpu:     ") (host-write-hex (- at a) 4) (host-write-string " ")
              (isa.rdna:rdna-say-op (isa.rdna:rdna-decode lo hi))
              (dotimes (i n) (host-write-string " ") (host-write-hex (mem-read 32 (+ at (* 4 i)) :le) 8))
              (host-newline))
            (setq at (if (= lo #xBF810000) end (+ at (* 4 (max n 1)))))))))))

(defun gpu-say-draw (lvp)
  (declare (type lvp lvp))
  (say 3 "gpu: draw " (udec (lvp-draw-count lvp)) " indexed " (udec (lvp-draw-index lvp)) " primitive "
       (hex (pm4-reg lvp #xC242) 1) " CB_COLOR0 " (hex (pm4-reg lvp #xA318) 8) " info " (hex (pm4-reg lvp #xA31C) 8)
       " attrib " (hex (pm4-reg lvp #xA31D) 8))
  (gpu-say-program 0 (pm4-reg lvp #x2CC8) (pm4-reg lvp #x2CC9) #x2C8C)
  (gpu-say-program 1 (pm4-reg lvp #x2C08) (pm4-reg lvp #x2C09) #x2C0C)
  nil)

(defparameter *gs-walk* (isel:make-gcn-walk :stage 0 :isa isel:+amd-gfx10+))
(defparameter *ps-walk* (isel:make-gcn-walk :stage 1 :isa isel:+amd-gfx10+))
(defparameter *cs-walk* (isel:make-gcn-walk :stage 2 :isa isel:+amd-gfx10+))
(defparameter *xl* (isel:make-gcn-xl))

(defun gpu-rdna-derive-image (g u img base)
  "gfx10 T#/S# at IMG[BASE..BASE+11] into texture/sampler U of G -> SW_MODE + 1 or 0"
  (declare (type gfx g) (type u8 u) (type (simple-array u32 (192)) img) (type u32 base))
  (let* ((t1 (aref img (+ base 1))) (sw (ldb (byte 5 20) (aref img (+ base 3))))
         (sw-ok (if (or (= sw 0) (= sw isa.rdna:+tile-mode-render-target+) (= sw isa.rdna:+tile-mode-std-256b+)
                        (= sw isa.rdna:+tile-mode-std-4kb+) (= sw isa.rdna:+tile-mode-std-64kb+))
                    1 0)))
    (declare (type u32 t1 sw sw-ok))
    (pm4-rdna-derive-image g u img base (isa.rdna:rdna-desc-format (ldb (byte 9 20) t1)) sw-ok)))

(defun gpu-walk (lvp w pgm user n ngg)
  "walk the RDNA program at PGM with N user SGPRs from USER (NGG 1 for ES/GS vertex stage) -> 1 or 0"
  (declare (type lvp lvp) (type isel:gcn-walk w) (type u32 pgm user n ngg))
  (let ((address (wrap 32 (ash (logior (pm4-reg lvp pgm) (ash (ldb (byte 8 0) (pm4-reg lvp (+ pgm 1))) 32)) 8))))
    (declare (type u32 address))
    (when (= address 0) (return-from gpu-walk 0))
    (dotimes (i 128) (setf (aref (isel:gw-sgpr w) i) 0))
    (dotimes (i 32)
      (let ((v (if (< i n) (pm4-reg lvp (+ user i)) 0)))
        (setf (aref (isel:gw-table w) i) v (aref (isel:gw-sgpr w) i) v)))
    (when (= ngg 1) (isel::rdna-ngg-walk-start (isel:gw-sgpr w) 32))
    (let ((r (isel:gcn-walk-program w address)))
      (when (= r 0)
        (say 2 "gpu: stage " (udec (isel:gw-stage w)) " at " (hex address 8) " not walked: why "
             (udec (isel:gw-why w)) " after " (udec (isel:gw-n w)) " instructions")
        (when (>= *fmt-verbose* 2) (isel:amd-say-bad-src (isel:gw-bad-src w) 0)))
      r)))

(defun gpu-module (p w ps-ena extra)
  "compile or look up walked RDNA stage W via amdgrv -> core:grv -> present-vkgfx-module"
  (declare (type present:present p) (type isel:gcn-walk w) (type u32 ps-ena) (type u64 extra))
  (let* ((cs (= (isel:gw-stage w) 2))
         (st (cond (cs (gfx-code shade-stage compute))
                   ((= (isel:gw-stage w) 1) (gfx-code shade-stage fragment))
                   (t (gfx-code shade-stage vertex)))))
    (declare (type u32 st))
    (setq isel::*gx-lds-why* 0 isel::*gx-buf-why* 0)
    (present:present-vkgfx-module
      (present:*vkgfx* p (wrap 64 (logxor (isel:gw-hash w) (* ps-ena #x9E3779B9) extra)) st
       :sb-readonly (if cs 0 1) :lds-dwords (if cs (isel::gx-lds-dwords *xl*) 0)
       :local-x (if cs (isel::gx-cs-x *xl*) 0) :local-y (if cs (isel::gx-cs-y *xl*) 0) :local-z (if cs (isel::gx-cs-z *xl*) 0)
       :translate (isel:amdgrv-translate *xl* w ps-ena)
       :copy-iface (isel:amdgrv-copy-iface isel:*gs-iface*)
       :failed-code (isel:gx-failed *xl*)
       :on-fail (progn
                  (say 2 "gpu: stage " (udec (isel:gw-stage w)) " not translated: " (hex (present:vgx-failed-op present:*vkgfx*) 1))
                  (when (and (< (isel:gx-failed *xl*) #x10000) (>= *fmt-verbose* 2))
                    (say-on 2 "gpu:   the opcode ") (isa.rdna:rdna-say-op (- (isel:gx-failed *xl*) 1)) (say 2 ""))
                  (when (>= *fmt-verbose* 2) (isel:amd-say-bad-src (isel:gx-bad-src *xl*) 0)))))))

(defun gpu-texture-image (p g u)
  "ensure unit U's RDNA detiled image in the shared presenter cache -> slot+1 or 0"
  (declare (type present:present p) (type gfx g) (type u8 u))
  (let* ((code (gfx-ref g texture u format)) (w (gfx-ref g texture u width)) (h (gfx-ref g texture u height))
         (gbytes (gcn-format-bytes code)) (mode (gfx-ref g texture u tile-mode))
         (srgb-flag (if (= (gfx-ref g texture u srgb) 7) 1 0))
         (base (wrap 32 (gfx-ref g texture u address))))
    (declare (type u32 code w h gbytes mode srgb-flag base))
    (present:present-vkgfx-texture-image
      (present:*vkgfx* p g u w h 1 w h gbytes (/= mode 0)
       (present:present-mix (logior code (ash w 16) (ash h 32)) (logior mode (ash srgb-flag 8)))
       (* w h gbytes) x y z :max-texels (* 4096 4096))
      (wrap 32 (+ base (* gbytes y w)))
      (wrap 32 (+ base (if (= mode isa.rdna:+tile-mode-render-target+)
                           (isa.rdna:rt-tile-offset gbytes x y w)
                           (isa.rdna:std-tile-offset mode gbytes x y w)))))))

(defun gpu-prepare-textures (p g w)
  "prepare walk W's sampled RDNA textures at units 0.. -> unit bitmask"
  (declare (type present:present p) (type gfx g) (type isel:gcn-walk w))
  (let ((img (isel:gw-img w)))
    (present:present-vkgfx-prepare-textures
      (present:*vkgfx* p g 0 (min (isel:gw-nimg w) 16) k u key)
      (gpu-rdna-derive-image g u img (* 12 k))
      (dotimes (i 4) (setq key (present:present-mix key (aref img (+ (* 12 k) 8 i)))))
      (gpu-texture-image p g u))))

(defun gpu-draw (lvp)
  "run LVP's RDNA draw through the guest-agnostic presenter layer"
  (declare (type lvp lvp))
  (let* ((g (lvp-gfx lvp)) (ena (pm4-reg lvp #xA1B3)) (cntl-hash 0))
    (declare (type u32 ena) (type u64 cntl-hash))
    (present:present-vkgfx-draw
      (present:*vkgfx* g (lvp-draw-count lvp) (= (lvp-draw-index lvp) 1) p pg
       :depth-mask t
       :pre-derive (progn (pm4-rdna-derive-target lvp g) (pm4-rdna-derive-viewport lvp g))
       :walk-form (if (or (= (gpu-walk lvp *gs-walk* #x2CC8 #x2C8C (pm4-user-sgprs lvp #x2C8B) 1) 0)
                          (= (gpu-walk lvp *ps-walk* #x2C08 #x2C0C (pm4-user-sgprs lvp #x2C0B) 0) 0))
                      0
                      (progn
                        (setq cntl-hash (pm4-ps-cntl-fill lvp #xA191 (isel::gx-ps-cntl *xl*)))
                        (setf (isel:gx-rect *xl*) 0) 1))
       :compile-vs (gpu-module p *gs-walk* 0 0)
       :compile-fs (gpu-module p *ps-walk* ena cntl-hash)
       :stage-data (present:present-vkgfx-stage-draw-data
                     (p isel:+gcn-data-buffers+ isel:+gcn-table-dwords+ *gs-walk* *ps-walk*
                      isel:gw-nbuf isel:gw-buf-addr isel:gw-buf-bytes isel:gw-buf-slot isel:gw-table isel:gw-tn))
       :prepare-textures (gpu-prepare-textures p g *ps-walk*)
       :patch-pipeline (setf (gfx-ref pg depth-target format) 0 (gfx-ref pg depth test) 0 (gfx-ref pg depth write) 0
                             (gfx-ref pg depth-target stencil-format) 0 (gfx-ref pg stencil test) 0)
       :tex-mask #xFFFF
       :blend-r (bits-f32 (pm4-reg lvp #xA105)) :blend-g (bits-f32 (pm4-reg lvp #xA106))
       :blend-b (bits-f32 (pm4-reg lvp #xA107)) :blend-a (bits-f32 (pm4-reg lvp #xA108))
       :index-var k :index-form (pm4-index lvp k)))))

(defun gpu-dispatch (lvp)
  "run LVP's RDNA compute dispatch through the guest-agnostic presenter layer"
  (declare (type lvp lvp))
  (let* ((g (lvp-gfx lvp)) (w *cs-walk*) (x *xl*) (cs-img (present:vgx-cs-img present:*vkgfx*))
         (rsrc2 (pm4-reg lvp #x2E13)) (w32 (ldb (byte 1 15) (pm4-reg lvp #x2E00)))
         (tx (ldb (byte 16 0) (pm4-reg lvp #x2E07))) (ty (ldb (byte 16 0) (pm4-reg lvp #x2E08)))
         (tz (ldb (byte 16 0) (pm4-reg lvp #x2E09))) (lds (* 128 (ldb (byte 9 15) rsrc2))))
    (declare (type u32 rsrc2 w32 tx ty tz lds))
    (present:present-vkgfx-dispatch
      (present:*vkgfx* p 16 (isel:gw-nsto w) (isel::gx-sto-format x) (isel:gw-hash w)
       rsrc2 tx ty tz lds (lvp-dispatch-x lvp) (lvp-dispatch-y lvp) (lvp-dispatch-z lvp) extra
       :walk-form (let ((nu (min 16 (ldb (byte 5 1) rsrc2))))
                    (setf (isel::gw-vary-from w) nu)
                    (let ((ok (gpu-walk lvp w #x2E0C #x2E40 nu 0)))
                      (when (= ok 1)
                        (setf (isel::gx-cs-rsrc2 x) rsrc2 (isel::gx-cs-x x) tx (isel::gx-cs-y x) ty (isel::gx-cs-z x) tz
                              (isel::gx-lds-dwords x) lds))
                      ok))
       :prepare-storage (present:pair-prepare-storage-images
                          ((present:vgx-pc present:*vkgfx*) p g (isel:gw-nsto w) (isel::gx-sto-format x) 16 k u
                           :pre-reject-form (= (gfx-ref g texture u srgb) 7))
                          (progn (dotimes (i 12) (setf (aref cs-img (+ (* 12 k) i)) (if (< i 8) (aref (isel:gw-sto w) (+ (* 8 k) i)) 0)))
                                 (gpu-rdna-derive-image g u cs-img (* 12 k)))
                          (gpu-texture-image p g u))
       :prepare-textures (gpu-prepare-textures p g w)
       :compile-module (gpu-module p w 0 extra)
       :stage-data (present:pair-stage-compute-data p (isel:gw-nbuf w) (isel:gw-buf-addr w) (isel:gw-buf-bytes w)
                                                    (isel:gw-buf-slot w) (isel:gw-table w) (isel:gw-tn w)
                                                    (present:pc-cs-buf-off (present:vgx-pc present:*vkgfx*)) isel:+gcn-data-buffers+)
       :nbuf (isel:gw-nbuf w) :buf-wr (isel:gw-buf-wr w) :buf-addr (isel:gw-buf-addr w) :buf-bytes (isel:gw-buf-bytes w)
       :addr-var addr :on-writeback (pm4-meta-cleared lvp addr) :aux-inc w32))))

(defun pm4-event (lvp kind)
  (declare (type lvp lvp) (type u8 kind))
  (let ((vx present:*vkgfx*))
    (cond ((= kind +pm4-event-draw+)
           (when (>= *fmt-verbose* 3) (gpu-say-draw lvp))
           (gpu-draw lvp))
          ((= kind +pm4-event-dispatch+)
           (let ((skips (present:vgx-dispatch-skips vx)))
             (gpu-dispatch lvp)
             (say 2 "gpu: dispatch " (udec (lvp-dispatches lvp)) " " (udec (lvp-dispatch-x lvp)) "x"
                  (udec (lvp-dispatch-y lvp)) "x" (udec (lvp-dispatch-z lvp)) " threads " (hex (pm4-reg lvp #x2E07) 1)
                  " " (hex (pm4-reg lvp #x2E08) 1) " " (hex (pm4-reg lvp #x2E09) 1) " rsrc2 " (hex (pm4-reg lvp #x2E13) 1)
                  " initiator " (hex (pm4-reg lvp #x2E00) 1) " skips " (udec (- (present:vgx-dispatch-skips vx) skips))
                  " why " (udec (present:vgx-dispatch-why vx)) " failed op " (hex (present:vgx-failed-op vx) 1))
             (when (>= *fmt-verbose* 3)
               (gpu-say-program 2 (pm4-reg lvp #x2E0C) (pm4-reg lvp #x2E0D) #x2E40))))
          ((= kind +pm4-event-userdata+)
           (let ((v (pm4-reg lvp +reg-userdata-2+)))
             (when (= (ldb (byte 8 24) v) +flip-tag+)
               (setq *gpu-flip-pending* 1 *gpu-flip-index* (ldb (byte 5 3) v)))))
          ((and (= kind +pm4-event-eop+) (= *gpu-flip-pending* 1))
           (setq *gpu-flip-pending* 0 *gpu-flips* (+ *gpu-flips* 1))
           (say 2 "gpu: flip to " (udec *gpu-flip-index*) " argument " (hex (lvp-userdata lvp) 1))
           ;; buffer #x1F: none (a flip that shows nothing, -1)
           (display-queue-flip (if (= *gpu-flip-index* #x1F) #xFFFFFFFF *gpu-flip-index*) (lvp-userdata lvp)))))
  nil)
