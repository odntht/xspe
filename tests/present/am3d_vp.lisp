;;;; am3d_vp.lisp - Solver-driven GPU VP+FP placement, lazy CPU shader skip, and RDNA GPU-VP PM4 checks
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :test-am3d-vp
  (:use :cl :core :isa.rsx :isa.rdna :present))

(in-package :test-am3d-vp)

(defconstant +w+ 64)
(defconstant +h+ 64)
(defconstant +io+ #x10000000)
(defconstant +control+ #x0FFFF000)
(defconstant +labels+ #x0FF00000)

;;; ---- 1. Declarative core:passplan joint (:shade-vp -> :shade-fp) solver checks across host profiles

(define-passplan-rt-table init-pp-rdna :rdna)
(define-passplan-rt-table init-pp-phoenix :rdna-apu-phoenix)

(defun check-dag-placement (label init-fn dom-cpu mem-host mem-dev vcnt px gpu-res)
  (let ((tbl (make-pp-rt-table))
        (dag (make-pp-rt-dag)))
    (funcall init-fn tbl)
    (pp-rt-dag-reset dag)
    (pp-rt-dag-add-op dag +pp-op-shade-vp+ vcnt (* vcnt 64) 1 2 mem-host #xFFFFFFFF +pp-flag-fused-launch+ 0)
    (pp-rt-dag-add-op dag +pp-op-shade-fp+ px (* px 4) 2 3 #xFFFFFFFF
                      (if (= gpu-res 1) mem-dev #xFFFFFFFF) +pp-flag-fused-launch+ 0)
    (pp-rt-solve-dag dag tbl)
    (let ((d-vp (aref (ppd-op-domain dag) 0))
          (d-fp (aref (ppd-op-domain dag) 1)))
      (format t "dag ~A: vp=~A fp=~A~%" label
              (if (= d-vp dom-cpu) "cpu" "gpu")
              (if (= d-fp dom-cpu) "cpu" "gpu"))
      (values (= d-vp dom-cpu) (= d-fp dom-cpu)))))

(multiple-value-bind (vp-tiny fp-tiny)
    (check-dag-placement "rdna-tiny-host" #'init-pp-rdna
                         (passplan-domain-index :rdna :cpu)
                         (passplan-mem-index :rdna :host)
                         (passplan-mem-index :rdna :device) 3 16 0)
  (multiple-value-bind (vp-big fp-big)
      (check-dag-placement "rdna-big" #'init-pp-rdna
                           (passplan-domain-index :rdna :cpu)
                           (passplan-mem-index :rdna :host)
                           (passplan-mem-index :rdna :device) 1200 16384 0)
    (multiple-value-bind (vp-res fp-res)
        (check-dag-placement "rdna-gpu-res" #'init-pp-rdna
                             (passplan-domain-index :rdna :cpu)
                             (passplan-mem-index :rdna :host)
                             (passplan-mem-index :rdna :device) 6 4096 1)
      (multiple-value-bind (vp-phx fp-phx)
          (check-dag-placement "phoenix-med" #'init-pp-phoenix
                               (passplan-domain-index :rdna-apu-phoenix :cpu)
                               (passplan-mem-index :rdna-apu-phoenix :host)
                               (passplan-mem-index :rdna-apu-phoenix :host) 64 2048 0)
        (unless (and vp-tiny fp-tiny
                     (not vp-big) (not fp-big)
                     (not vp-res) (not fp-res)
                     (not vp-phx) (not fp-phx))
          (error "present_am3d_vp: passplan joint (:shade-vp -> :shade-fp) placement invariant failed"))))))

;;; ---- 2. PM4 packet & register-dedup verifier for inline GPU compute VP + DRAW_INDEX_AUTO / DRAW_INDEX_2

(defvar *vp-pkt-dispatch* 0)
(defvar *vp-pkt-draw-auto* 0)
(defvar *vp-pkt-draw-idx2* 0)
(defvar *vp-pkt-idx-type32* 0)
(defvar *vp-idx2-maxsize-ok* 0)
(defvar *vp-sh-pgm-lo* 0)
(defvar *vp-sh-cs-init* 0)
(defvar *vp-sh-user0* 0)
(defvar *vp-saw-cull-back-ccw* 0)
(defvar *vp-saw-cull-back-cw* 0)
(defvar *vp-exec-capture* nil)
(defvar *vp-cap-vport* (make-array 4 :element-type 'u32 :initial-element 0))
(defvar *vp-cap-pos* (make-array 16 :element-type 'u32 :initial-element 0))

(defun run-captured-vp-on-rdna (sh-va d-ka-va gx)
  (let* ((g (present::am-device))
         (sh-m (aref (amdgpu-bo-map g) present::*am3d-bo-sh*))
         (sh-base (aref (amdgpu-bo-va g) present::*am3d-bo-sh*))
         (ka-m (aref (amdgpu-bo-map g) present::*am3d-bo-ka*))
         (ka-va (aref (amdgpu-bo-va g) present::*am3d-bo-ka*))
         (ka-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-ka*))
         (up-m (aref (amdgpu-bo-map g) present::*am3d-bo-up*))
         (up-va (aref (amdgpu-bo-va g) present::*am3d-bo-up*))
         (up-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-up*))
         (sh-off (- sh-va sh-base))
         (ndw 0))
    (rdna-exec-reset-mem)
    (rdna-exec-map-va ka-va ka-sz)
    (rdna-exec-map-va up-va up-sz)
    (dotimes (k (ash ka-sz -2))
      (rdna-exec-mem-write32 (+ ka-va (* k 4)) (host-amdgpu-map-read32 ka-m (* k 4))))
    (dotimes (k (ash up-sz -2))
      (rdna-exec-mem-write32 (+ up-va (* k 4)) (host-amdgpu-map-read32 up-m (* k 4))))
    (loop while (< ndw 32768) do
      (let ((w (host-amdgpu-map-read32 sh-m (+ sh-off (* ndw 4)))))
        (rdna-exec-prog-put ndw w)
        (incf ndw)
        (when (= w #xBF810000) (return))))
    (rdna-exec-set-nprog ndw)
    (let ((wave (make-rdna)))
      (dotimes (x gx)
        (rdna-exec-init wave #xFFFFFFFF 0)
        (rdna-sgpr-set64 wave 0 d-ka-va)
        (rdna-sgpr-set32 wave 2 x)
        (dotimes (l 32) (rdna-vgpr-set32 wave 0 l l))
        (let ((st (rdna-exec-run wave 2000000)))
          (unless (= st +rdna-exec-ended+)
            (error "present_am3d_vp: captured VP dispatch stopped status ~D bad-op ~D" st *rdna-exec-bad-op*)))))
    ;; Read back POS0 of first 4 vertices (stride = (1 + 1) * 16 = 32 bytes for nv=1)
    (let ((vout-off (rdna-exec-mem-read32 (+ d-ka-va 80))))
      (dotimes (v 4)
        (dotimes (c 4)
          (setf (aref *vp-cap-pos* (+ (* 4 v) c))
                (rdna-exec-mem-read32 (+ up-va vout-off (* v 32) (* c 4)))))))))

(defun present::am3d-on-submit (ib-dwords)
  (let* ((g (present::am-device))
         (m (aref (amdgpu-bo-map g) present::*am3d-bo-ib*))
         (base (* present::*am3d-ring-cur* present::*am3d-ring-ib-slot*))
         (pgm-lo 0) (pgm-hi 0) (ka-lo 0) (ka-hi 0)
         (i 0))
    (loop while (< i ib-dwords) do
      (let ((w (host-amdgpu-map-read32 m (+ base (* i 4)))))
        (cond
          ((= w #xFFFF1000) (incf i))
          ((= (ldb (byte 2 30) w) 3)
           (let ((op (ldb (byte 8 8) w))
                 (cnt (+ (ldb (byte 14 16) w) 1)))
             (cond
               ((= op isa.rdna::+pm4-dispatch-direct+)
                (incf *vp-pkt-dispatch*)
                (when *vp-exec-capture*
                  (let ((gx (host-amdgpu-map-read32 m (+ base (* (+ i 1) 4))))
                        (sh-va (logior (ash pgm-lo 8) (ash pgm-hi 40)))
                        (d-ka-va (logior ka-lo (ash ka-hi 32))))
                    (run-captured-vp-on-rdna sh-va d-ka-va gx))))
               ((= op isa.rdna::+pm4-draw-index-auto+) (incf *vp-pkt-draw-auto*))
               ((= op isa.rdna::+pm4-index-type+)
                (when (= (host-amdgpu-map-read32 m (+ base (* (+ i 1) 4))) 1)
                  (incf *vp-pkt-idx-type32*)))
               ((= op isa.rdna::+pm4-draw-index-2+)
                (let ((max-sz (host-amdgpu-map-read32 m (+ base (* (+ i 1) 4))))
                      (icnt   (host-amdgpu-map-read32 m (+ base (* (+ i 4) 4)))))
                  (incf *vp-pkt-draw-idx2*)
                  (when (and (= max-sz icnt) (= icnt 6))
                    (incf *vp-idx2-maxsize-ok*))))
               ((= op isa.rdna::+pm4-set-sh-reg+)
                (let ((reg (host-amdgpu-map-read32 m (+ base (* (+ i 1) 4)))))
                  (dotimes (k (- cnt 1))
                    (let ((r (+ reg k))
                          (v (host-amdgpu-map-read32 m (+ base (* (+ i 2 k) 4)))))
                      (cond
                        ((= r isa.rdna::+sh-compute-pgm-lo+) (setq pgm-lo v) (when (= k 0) (incf *vp-sh-pgm-lo*)))
                        ((= r (+ isa.rdna::+sh-compute-pgm-lo+ 1)) (setq pgm-hi v))
                        ((= r isa.rdna::+sh-compute-num-thread-x+) (when (= k 0) (incf *vp-sh-cs-init*)))
                        ((= r isa.rdna::+sh-compute-user-data-0+) (setq ka-lo v) (when (= k 0) (incf *vp-sh-user0*)))
                        ((= r (+ isa.rdna::+sh-compute-user-data-0+ 1)) (setq ka-hi v)))))))
               ((= op isa.rdna::+pm4-set-context-reg+)
                (let ((reg (host-amdgpu-map-read32 m (+ base (* (+ i 1) 4)))))
                  (dotimes (k (- cnt 1))
                    (let ((a (+ #x28000 (* 4 (+ reg k))))
                          (v (host-amdgpu-map-read32 m (+ base (* (+ i 2 k) 4)))))
                      (cond
                        ((= a isa.rdna::+reg-pa-su-sc-mode-cntl+)
                         (when (= (logand v 7) 2) (incf *vp-saw-cull-back-ccw*))
                         (when (= (logand v 7) 6) (incf *vp-saw-cull-back-cw*)))
                        ((and *vp-exec-capture* (>= a isa.rdna::+reg-pa-cl-vport-xscale+)
                              (< a (+ isa.rdna::+reg-pa-cl-vport-xscale+ 16)))
                         (setf (aref *vp-cap-vport* (ash (- a isa.rdna::+reg-pa-cl-vport-xscale+) -2)) v))))))))
             (incf i (+ 1 cnt))))
          (t (incf i))))))
  nil)

;;; ---- 3. End-to-end RSX GPU-VP scene: tri-list + quad-list + tri-strip + tri-fan + culling + VP dedup

(defun vp-scale-col ()
  (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmul :vres t :dst 0 :isrc 0 :csrc 0
                                             :src0 (isa.rsx::vp-src-bits :input 0)
                                             :src1 (isa.rsx::vp-src-bits :const 0))
                       (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3
                                             :src0 (isa.rsx::vp-src-bits :input 0) :end t))
        append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

(defun vp-pos-col ()
  (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 0 :isrc 0
                                             :src0 (isa.rsx::vp-src-bits :input 0))
                       (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3
                                             :src0 (isa.rsx::vp-src-bits :input 0) :end t))
        append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

(defun fp-col ()
  (isa.rsx::fp-memory-words
   (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0) :end t))))

(defun mk-draw (mode first count)
  `((NV4097_SET_BEGIN_END ,mode) (NV4097_DRAW_ARRAYS ,(logior first (ash (- count 1) 24))) (NV4097_SET_BEGIN_END 0)))

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((149 #x13C0))
      isa.rdna::*amdgpu-ref-trace* nil
      present::*am3d-ib-bytes*     #x30000
      present::*am3d-sh-bytes*     #x80000
      present::*am3d-ka-bytes*     #x18000
      present::*am3d-up-bytes*     #x30000
      present::*am3d-color-bytes*  #x40000
      present::*am3d-depth-bytes*  #x40000
      present::*am3d-tex-bytes*    #x10000
      present::*am3d-rb-bytes*     #x40000
      present::*am3d-dispatch-mode* 2
      present::*am3d-gfx-force-emit* 1)

(present-open +w+ +h+ 2)
(let* ((r (make-rsx))
       (src `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
              (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
              (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
              (NV4097_SET_SURFACE_COLOR_TARGET 1)
              (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_VIEWPORT_OFFSET 32.0 32.0 0.5 0.0 32.0 -32.0 0.5 0.0)
              (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_COLOR_CLEAR_VALUE #xFF102030)
              (NV4097_CLEAR_SURFACE #xF0)
              (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
              (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-scale-col))
              (NV4097_SET_TRANSFORM_PROGRAM_START 0)
              (NV4097_SET_TRANSFORM_CONSTANT_LOAD 0)
              (NV4097_SET_TRANSFORM_CONSTANT ,(f32-bits 1.0) ,(f32-bits 1.0) ,(f32-bits 1.0) ,(f32-bits 1.0))
              (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 3)
              (NV4097_SET_SHADER_CONTROL #x40)
              (NV4097_SET_SHADER_PROGRAM #x20001)
              (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000)
              (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444)
              ;; 1. Triangle list (DRAW_INDEX_AUTO) with CCW cull-back
              (NV4097_SET_CULL_FACE_ENABLE 1)
              (NV4097_SET_FRONT_FACE #x0901) (NV4097_SET_CULL_FACE #x0405)
              ,@(mk-draw 5 0 3)
              ;; 2. Quad list (INDEX_TYPE=32 + DRAW_INDEX_2, 4 verts -> 6 indices, same VP -> dedup!)
              (NV4097_SET_FRONT_FACE #x0900)
              ,@(mk-draw 8 0 4)
              ;; 3. Triangle strip (DRAW_INDEX_2, 4 verts -> 6 indices, same VP -> dedup!)
              ,@(mk-draw 6 0 4)
              ;; 4. Triangle fan (DRAW_INDEX_2, 4 verts -> 6 indices, second VP -> 2nd PGM_LO write)
              (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
              (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-pos-col))
              (NV4097_SET_TRANSFORM_PROGRAM_START 0)
              ,@(mk-draw 7 0 4)
              (GCM_FLIP_COMMAND 0)
              done (:jump done)))
       (cmds (rsx-assemble #x1000 src))
       (end (cdr (assoc 'done (rsx-assemble-labels #x1000 src)))))
  (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000
        (rsx-control r) +control+ (rsx-label-base r) +labels+
        (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
        (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)
  (loop for (x y z w col) in '((-0.8 -0.8 0.5 1.0 #xFFFF2020)
                               ( 0.8 -0.8 0.5 1.0 #xFF20FF20)
                               ( 0.8  0.8 0.5 1.0 #xFF2020FF)
                               (-0.8  0.8 0.5 1.0 #xFFFFFF20))
        for i from 0 do
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 0) (f32-bits x))
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 4) (f32-bits y))
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 8) (f32-bits z))
        (mem-write 32 (+ +io+ #x100000 (* 16 i) 12) (f32-bits w))
        (mem-write 32 (+ +io+ #x101000 (* 4 i)) col))
  (loop for w in (fp-col) for i from 0 do (mem-write 32 (+ #xC0020000 (* 4 i)) w))
  (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
  (mem-write 32 (+ +control+ 4) #x1000)
  (mem-write 32 +control+ end)
  (rsx-run r 1000))

(format t "vp-gpu: draws=~D compiled=~D refused=~D routed=~D cpu_tris=~D cpu_frags=~D~%"
        present::*am3d-vp-draws* present::*am3d-vp-compiled* present::*am3d-vp-refused*
        present::*am3d-pp-vp-gpu-routed* present::*sw-tris* present::*sw-frag-total*)
(format t "vp-pm4: dispatches=~D draw_auto=~D draw_idx2=~D idx32=~D maxsize_ok=~D pgm_lo=~D cs_init=~D user0=~D cull=(ccw=~D,cw=~D)~%"
        *vp-pkt-dispatch* *vp-pkt-draw-auto* *vp-pkt-draw-idx2* *vp-pkt-idx-type32*
        *vp-idx2-maxsize-ok* *vp-sh-pgm-lo* *vp-sh-cs-init* *vp-sh-user0*
        *vp-saw-cull-back-ccw* *vp-saw-cull-back-cw*)
(unless (and (= present::*am3d-vp-draws* 4)
             (= present::*am3d-vp-compiled* 2)
             (= present::*am3d-vp-refused* 0)
             (= present::*am3d-pp-vp-gpu-routed* 4)
             (= present::*sw-tris* 0)
             (= present::*sw-frag-total* 0)
             (= *vp-pkt-dispatch* 4)
             (= *vp-pkt-draw-auto* 2) ; 1 clear + 1 tri-list draw
             (= *vp-pkt-draw-idx2* 3) ; quad-list + tri-strip + tri-fan
             (= *vp-pkt-idx-type32* 3)
             (= *vp-idx2-maxsize-ok* 3)
             (= *vp-sh-pgm-lo* 2)     ; deduped across draws 1..3, reloaded for draw 4
             (= *vp-sh-cs-init* 1)    ; emitted once per IB
             (= *vp-sh-user0* 4)      ; 1 kernarg bind per draw
             (= *vp-saw-cull-back-ccw* 1)
             (= *vp-saw-cull-back-cw* 1))
  (error "present_am3d_vp: GPU-VP PM4/dedup invariant check failed"))
(present-close)

;;; ---- 4. RSX window-space viewport (scale=1, offset=0, pixel coords 0..64): GPU-VP on rdnaexec + CPU swraster

(defun vp-vtxl-refused ()
  (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vtxl :vres t :dst 0 :isrc 0
                                             :src0 (isa.rsx::vp-src-bits :input 0) :end t))
        append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

(defun run-window-space-quad (mode)
  (setq *vp-exec-capture* (= mode 1)
        present::*am3d-dispatch-mode* mode
        present::*am3d-gfx-force-emit* 1)
  (dotimes (i 4) (setf (aref *vp-cap-vport* i) 0))
  (dotimes (i 16) (setf (aref *vp-cap-pos* i) 0))
  (present-open +w+ +h+ 2)
  (let* ((r (make-rsx))
         (src `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
                (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
                (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
                (NV4097_SET_SURFACE_COLOR_TARGET 1)
                (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                ;; Window-space RSX viewport: offset=(0,0), scale=(1,1) -> vertices are in pixel coords [0..64]
                (NV4097_SET_VIEWPORT_OFFSET 0.0 0.0 0.5 0.0 1.0 1.0 0.5 0.0)
                (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_COLOR_CLEAR_VALUE #xFF102030)
                (NV4097_CLEAR_SURFACE #xF0)
                (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
                (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-pos-col))
                (NV4097_SET_TRANSFORM_PROGRAM_START 0)
                (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 3)
                (NV4097_SET_SHADER_CONTROL #x40)
                (NV4097_SET_SHADER_PROGRAM #x20001)
                (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000)
                (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444)
                (NV4097_SET_CULL_FACE_ENABLE 0)
                ,@(mk-draw 8 0 4)
                (GCM_FLIP_COMMAND 0)
                done (:jump done)))
         (cmds (rsx-assemble #x1000 src))
         (end (cdr (assoc 'done (rsx-assemble-labels #x1000 src)))))
    (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000
          (rsx-control r) +control+ (rsx-label-base r) +labels+
          (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
          (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)
    (loop for (x y z w col) in '(( 0.0  0.0 0.5 1.0 #xFFFF2020)
                                 (64.0  0.0 0.5 1.0 #xFFFF2020)
                                 (64.0 64.0 0.5 1.0 #xFFFF2020)
                                 ( 0.0 64.0 0.5 1.0 #xFFFF2020))
          for i from 0 do
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 0) (f32-bits x))
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 4) (f32-bits y))
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 8) (f32-bits z))
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 12) (f32-bits w))
          (mem-write 32 (+ +io+ #x101000 (* 4 i)) col))
    (loop for w in (fp-col) for i from 0 do (mem-write 32 (+ #xC0020000 (* 4 i)) w))
    (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
    (mem-write 32 (+ +control+ 4) #x1000)
    (mem-write 32 +control+ end)
    (rsx-run r 1000)
    (let ((covered 0))
      (when (= mode 0)
        (dotimes (py +h+)
          (dotimes (px +w+)
            (when (= (present-sw-surface-pixel #xC0000000 px py) #x2020FFFF)
              (incf covered)))))
      (present-close)
      (setq *vp-exec-capture* nil)
      covered)))

;; GPU-VP check: hardware viewport is pass-sized (32,32,32,32) and VP outputs pass-normalised [-1,1]
(run-window-space-quad 1)
(let ((vp-ok (and (= (aref *vp-cap-vport* 0) (f32-bits 32.0))
                  (= (aref *vp-cap-vport* 1) (f32-bits 32.0))
                  (= (aref *vp-cap-vport* 2) (f32-bits 32.0))
                  (= (aref *vp-cap-vport* 3) (f32-bits 32.0))))
      (pos-ok (and (= (aref *vp-cap-pos* 0)  (f32-bits -1.0)) (= (aref *vp-cap-pos* 1)  (f32-bits -1.0))
                   (= (aref *vp-cap-pos* 4)  (f32-bits  1.0)) (= (aref *vp-cap-pos* 5)  (f32-bits -1.0))
                   (= (aref *vp-cap-pos* 8)  (f32-bits  1.0)) (= (aref *vp-cap-pos* 9)  (f32-bits  1.0))
                   (= (aref *vp-cap-pos* 12) (f32-bits -1.0)) (= (aref *vp-cap-pos* 13) (f32-bits  1.0)))))
  (format t "win-viewport gpu: vport_ok=~D pos_ok=~D~%" (if vp-ok 1 0) (if pos-ok 1 0))
  (unless (and vp-ok pos-ok)
    (error "present_am3d_vp: window-space RSX viewport clip remap failed (vport=~8,'0X,~8,'0X pos1=~8,'0X,~8,'0X)"
           (aref *vp-cap-vport* 0) (aref *vp-cap-vport* 1) (aref *vp-cap-pos* 4) (aref *vp-cap-pos* 9))))

;; CPU swraster check: all 64*64 = 4096 pixels covered by quad colour (ABGR #x2020FFFF from BE RGBA #xFFFF2020)
(let ((covered (run-window-space-quad 0)))
  (format t "win-viewport cpu: covered=~D/~D~%" covered (* +w+ +h+))
  (unless (= covered (* +w+ +h+))
    (error "present_am3d_vp: CPU swraster clipped window-space quad (covered=~D/~D)" covered (* +w+ +h+))))

;; Nonzero surface clip origin (x=16, width=48): CPU swraster must cover all 48*64 = 3072 pixels in [16..63]
(let ((covered 0))
  (setq *vp-exec-capture* nil present::*am3d-dispatch-mode* 0 present::*am3d-gfx-force-emit* 1)
  (present-open +w+ +h+ 2)
  (let* ((r (make-rsx))
         (src `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
                (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(logior 16 (ash 48 16)) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
                (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
                (NV4097_SET_SURFACE_COLOR_TARGET 1)
                (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_VIEWPORT_OFFSET 32.0 32.0 0.5 0.0 32.0 32.0 0.5 0.0)
                (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
                (NV4097_SET_COLOR_CLEAR_VALUE #xFF102030)
                (NV4097_CLEAR_SURFACE #xF0)
                (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
                (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-pos-col))
                (NV4097_SET_TRANSFORM_PROGRAM_START 0)
                (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 3)
                (NV4097_SET_SHADER_CONTROL #x40)
                (NV4097_SET_SHADER_PROGRAM #x20001)
                (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000)
                (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444)
                (NV4097_SET_CULL_FACE_ENABLE 0)
                ,@(mk-draw 8 0 4)
                (GCM_FLIP_COMMAND 0)
                done (:jump done)))
         (cmds (rsx-assemble #x1000 src))
         (end (cdr (assoc 'done (rsx-assemble-labels #x1000 src)))))
    (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000
          (rsx-control r) +control+ (rsx-label-base r) +labels+
          (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
          (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)
    (loop for (x y z w col) in '((-1.0 -1.0 0.5 1.0 #xFFFF2020)
                                 ( 1.0 -1.0 0.5 1.0 #xFFFF2020)
                                 ( 1.0  1.0 0.5 1.0 #xFFFF2020)
                                 (-1.0  1.0 0.5 1.0 #xFFFF2020))
          for i from 0 do
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 0) (f32-bits x))
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 4) (f32-bits y))
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 8) (f32-bits z))
          (mem-write 32 (+ +io+ #x100000 (* 16 i) 12) (f32-bits w))
          (mem-write 32 (+ +io+ #x101000 (* 4 i)) col))
    (loop for w in (fp-col) for i from 0 do (mem-write 32 (+ #xC0020000 (* 4 i)) w))
    (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
    (mem-write 32 (+ +control+ 4) #x1000)
    (mem-write 32 +control+ end)
    (rsx-run r 1000)
    (dotimes (py +h+)
      (dotimes (px +w+)
        (when (= (present-sw-surface-pixel #xC0000000 px py) #x2020FFFF)
          (incf covered))))
    (present-close))
  (format t "offset-clip cpu: covered=~D/3072~%" covered)
  (unless (= covered 3072)
    (error "present_am3d_vp: CPU swraster lost columns with nonzero surface clip origin (covered=~D/3072)" covered)))

;;; ---- 5. Dynamic shader pool reclamation, overflow warning (no silent permanent refusal), and refused-VP index skip

(setq present::*am3d-dispatch-mode* 1 present::*am3d-gfx-force-emit* 1)
(present-open +w+ +h+ 2)
(let* ((r (make-rsx))
       (src `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
              (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
              (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
              (NV4097_SET_SURFACE_COLOR_TARGET 1)
              (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_VIEWPORT_OFFSET 32.0 32.0 0.5 0.0 32.0 -32.0 0.5 0.0)
              (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
              (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
              (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-pos-col))
              (NV4097_SET_TRANSFORM_PROGRAM_START 0)
              (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 3)
              (NV4097_SET_SHADER_CONTROL #x40)
              (NV4097_SET_SHADER_PROGRAM #x20001)
              (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000)
              (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444)
              (NV4097_SET_CULL_FACE_ENABLE 0)
              ,@(mk-draw 8 0 4)
              done (:jump done)))
       (cmds (rsx-assemble #x1000 src))
       (end (cdr (assoc 'done (rsx-assemble-labels #x1000 src)))))
  (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000
        (rsx-control r) +control+ (rsx-label-base r) +labels+
        (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
        (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)
  (loop for w in (fp-col) for i from 0 do (mem-write 32 (+ #xC0020000 (* 4 i)) w))
  (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
  (mem-write 32 (+ +control+ 4) #x1000)
  (mem-write 32 +control+ end)
  ;; Force dynamic shader pool nearly full before draw -> must reclaim (*am3d-sh-gen* increments) and succeed
  (let ((gen0 present::*am3d-sh-gen*))
    (setq present::*am3d-sh-next* (- present::*am3d-sh-bytes* 256))
    (rsx-run r 1000)
    (format t "shader-pool reclaim: gen_delta=~D vp_draws=~D vp_refused=~D~%"
            (- present::*am3d-sh-gen* gen0) present::*am3d-vp-draws* present::*am3d-vp-refused*)
    (unless (and (> present::*am3d-sh-gen* gen0) (= present::*am3d-vp-draws* 1) (= present::*am3d-vp-refused* 0))
      (error "present_am3d_vp: shader pool reclamation failed")))
  ;; Genuine overflow: pool too small even after reset -> warns once and does NOT cache permanent refusal
  (let ((saved-bytes present::*am3d-sh-bytes*))
    (setq present::*am3d-sh-bytes* present::*am3d-sh-fixed*)
    (let ((res (present::am3d-vp-program 2)))
      (setq present::*am3d-sh-bytes* saved-bytes)
      (let ((retry (present::am3d-vp-program 2)))
        (format t "shader-pool full: res=#x~8,'0X warned=~D retry=~D~%"
                res present::*am3d-sh-warned* retry)
        (unless (and (= res #xFFFFFFFF) (= present::*am3d-sh-warned* 1) (/= retry #xFFFFFFFF))
          (error "present_am3d_vp: shader pool full cached permanent refusal or failed to warn")))))
  ;; Refused VP (vtxl) on quad-list must not invoke sw-vp-prepare-draw before returning 0
  (let* ((src2 `((NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
                 (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-vtxl-refused))
                 (NV4097_SET_TRANSFORM_PROGRAM_START 0)
                 ,@(mk-draw 8 0 4)
                 done2 (:jump done2)))
         (cmds2 (rsx-assemble #x2000 src2))
         (end2 (cdr (assoc 'done2 (rsx-assemble-labels #x2000 src2)))))
    (loop for w in cmds2 for i from 0 do (mem-write 32 (+ +io+ #x2000 (* 4 i)) w))
    (setf (aref present::*sw-vp-idx-buf* 0) #xDEADBEEF)
    (mem-write 32 (+ +control+ 4) #x2000)
    (mem-write 32 +control+ end2)
    (rsx-run r 1000)
    (let ((untouched (= (aref present::*sw-vp-idx-buf* 0) #xDEADBEEF)))
      (format t "refused-vp idx-skip: untouched=~D~%" (if untouched 1 0))
      (unless untouched
        (error "present_am3d_vp: refused VP still called sw-vp-prepare-draw")))))
(present-close)
