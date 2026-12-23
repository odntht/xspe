;;;; ps3am.lisp - GPU-free test (present_ps3am): PS3 RSX 3D draws on XSPE_GPU=amdgpu
;;;; (raster.lisp + rsxgrv.lisp + rastergrv.lisp + grvrdna.lisp + am3d.lisp), executing every
;;;; submitted PM4 compute IB on rdnaexec.lisp with strict binding/VA checks, then re-running the
;;;; exact same RSX command buffer on the CPU software rasterizer and verifying 0 pixels apart across
;;;; clears, smooth/depth-intersecting triangles, perspective W, depth-off with bound depth buffer,
;;;; additive & alpha blending, scissor clipping, flat shading, and 2D nearest & bilinear texturing.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-ps3am-test
  (:use :cl :core :isa.rsx :isa.rdna :present :present-rsx-scene))

(in-package :present-ps3am-test)

(defparameter *ib-runs* 0)
(defparameter *ib-dispatches* 0)
(defparameter *sim-vram* nil)

(defun sim-vram-buf (handle va sz)
  (let* ((key (cons handle va))
         (e (assoc key *sim-vram* :test #'equal)))
    (if e
        (cdr e)
        (let ((a (make-array (ash sz -2) :element-type 'u32 :initial-element 0)))
          (push (cons key a) *sim-vram*)
          a))))

(defun copy-bo-to-rdna (map-id handle base-va nbytes)
  (let ((n (ash nbytes -2)))
    (if (= map-id 0)
        (let ((v (sim-vram-buf handle base-va nbytes)))
          (dotimes (i n)
            (rdna-exec-mem-write32 (+ base-va (* i 4)) (aref v i))))
        (dotimes (i n)
          (rdna-exec-mem-write32 (+ base-va (* i 4)) (host-amdgpu-map-read32 map-id (* i 4)))))))

(defun copy-rdna-to-bo (map-id handle base-va nbytes)
  (let ((n (ash nbytes -2)))
    (if (= map-id 0)
        (let ((v (sim-vram-buf handle base-va nbytes)))
          (dotimes (i n)
            (setf (aref v i) (rdna-exec-mem-read32 (+ base-va (* i 4))))))
        (dotimes (i n)
          (host-amdgpu-map-write32 map-id (* i 4) (rdna-exec-mem-read32 (+ base-va (* i 4))))))))

(defun copy-map-to-rdna (map-id base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (rdna-exec-mem-write32 (+ base-va byte-off (* i 4))
                             (host-amdgpu-map-read32 map-id (+ byte-off (* i 4)))))))

(defun copy-rdna-to-map (map-id base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (host-amdgpu-map-write32 map-id (+ byte-off (* i 4))
                               (rdna-exec-mem-read32 (+ base-va byte-off (* i 4)))))))

(defun check-start (va rsrc1 initiator)
  "a program starts with the registers it uses and in the waves of the build's model: else the card hangs"
  (let ((uses (cond ((= va present::*am3d-clear-va*) present::*am3d-clear-vgprs*)
                    ((= va present::*am3d-clearw-va*) present::*am3d-clearw-vgprs*)
                    ((= va present::*am3d-copy-va*) present::*am3d-copy-vgprs*)
                    ((= va present::*am3d-rtt2tex-va*) present::*am3d-rtt2tex-vgprs*)
                    (t (let ((i (position va present::*am3d-p-va*))) (if i (aref present::*am3d-p-vgprs* i) 0)))))
        (gfx9 (< (rdna-gfx) 10)))
    (let ((vgprs (* (if gfx9 4 8) (+ 1 (ldb (byte 6 0) rsrc1)))))
      (when (< vgprs uses) (error "a program of ~D VGPRs starts with ~D" uses vgprs)))
    (when (and gfx9 (< (* 8 (+ 1 (ldb (byte 4 6) rsrc1))) 104))
      (error "a program starts with ~D SGPRs of 104" (* 8 (+ 1 (ldb (byte 4 6) rsrc1)))))
    (unless (= initiator (if gfx9 5 #x8005)) (error "a program starts with ~X" initiator))))

(defun present::am3d-on-submit (ib-dwords)
  "validate bindings/bounds and execute every PKT3_DISPATCH_DIRECT in the 3D PM4 IB on rdnaexec.lisp"
  (declare (type u32 ib-dwords))
  (let* ((g (present::am-device))
         (ib-m (aref (amdgpu-bo-map g) present::*am3d-bo-ib*))
         (sh-m (aref (amdgpu-bo-map g) present::*am3d-bo-sh*))
         (sh-base (aref (amdgpu-bo-va g) present::*am3d-bo-sh*))
         (ka-m (aref (amdgpu-bo-map g) present::*am3d-bo-ka*))
         (ka-va (aref (amdgpu-bo-va g) present::*am3d-bo-ka*))
         (ka-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-ka*))
         (up-m (aref (amdgpu-bo-map g) present::*am3d-bo-up*))
         (up-va (aref (amdgpu-bo-va g) present::*am3d-bo-up*))
         (up-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-up*))
         (c-m (aref (amdgpu-bo-map g) present::*am3d-bo-color*))
         (c-h (aref (amdgpu-bo-handle g) present::*am3d-bo-color*))
         (c-va (aref (amdgpu-bo-va g) present::*am3d-bo-color*))
         (c-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-color*))
         (z-m (aref (amdgpu-bo-map g) present::*am3d-bo-depth*))
         (z-h (aref (amdgpu-bo-handle g) present::*am3d-bo-depth*))
         (z-va (aref (amdgpu-bo-va g) present::*am3d-bo-depth*))
         (z-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-depth*))
         (t-m (aref (amdgpu-bo-map g) present::*am3d-bo-tex*))
         (t-va (aref (amdgpu-bo-va g) present::*am3d-bo-tex*))
         (t-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-tex*))
         (rb-m (aref (amdgpu-bo-map g) present::*am3d-bo-rb*))
         (rb-va (aref (amdgpu-bo-va g) present::*am3d-bo-rb*))
         (rb-sz (aref (amdgpu-bo-bytes g) present::*am3d-bo-rb*))
         (pgm-lo 0) (pgm-hi 0) (rsrc1 0) (local-x 32) (ka-lo 0) (ka-hi 0) (pos 0))
    (rdna-exec-reset-mem)
    (rdna-exec-map-va c-va c-sz)
    (rdna-exec-map-va z-va z-sz)
    (rdna-exec-map-va ka-va ka-sz)
    (rdna-exec-map-va up-va up-sz)
    (rdna-exec-map-va t-va t-sz)
    (rdna-exec-map-va rb-va rb-sz)
    (copy-bo-to-rdna c-m c-h c-va c-sz)
    (copy-bo-to-rdna z-m z-h z-va z-sz)
    (copy-map-to-rdna ka-m ka-va 0 ka-sz)
    (copy-map-to-rdna up-m up-va 0 up-sz)
    (copy-map-to-rdna t-m t-va 0 t-sz)
    (copy-map-to-rdna rb-m rb-va 0 rb-sz)
    (incf *ib-runs*)
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (* pos 4))))
               (if (= hdr #xFFFF1000)
                   (incf pos)
                   (let ((op (ldb (byte 8 8) hdr))
                         (cnt (+ 1 (ldb (byte 14 16) hdr))))
                     (cond
                       ((= op #x76) ; PKT3_SET_SH_REG
                        (let ((reg (host-amdgpu-map-read32 ib-m (* (+ pos 1) 4))))
                          (dotimes (k (- cnt 1))
                            (let ((r (+ reg k))
                                  (v (host-amdgpu-map-read32 ib-m (* (+ pos 2 k) 4))))
                              (case r
                                (#x20C (setq pgm-lo v))
                                (#x20D (setq pgm-hi v))
                                (#x212 (setq rsrc1 v))
                                (#x207 (setq local-x v))
                                (#x240 (setq ka-lo v))
                                (#x241 (setq ka-hi v)))))))
                       ((= op #x15) ; PKT3_DISPATCH_DIRECT
                        (let* ((gx (host-amdgpu-map-read32 ib-m (* (+ pos 1) 4)))
                               (gy (host-amdgpu-map-read32 ib-m (* (+ pos 2) 4)))
                               (sh-va (logior (ash pgm-lo 8) (ash pgm-hi 40)))
                               (sh-off (- sh-va sh-base))
                               (d-ka-va (logior ka-lo (ash ka-hi 32)))
                               (b0 (logior (rdna-exec-mem-read32 d-ka-va) (ash (rdna-exec-mem-read32 (+ d-ka-va 4)) 32)))
                               (b1 (logior (rdna-exec-mem-read32 (+ d-ka-va 8)) (ash (rdna-exec-mem-read32 (+ d-ka-va 12)) 32)))
                               (b2 (logior (rdna-exec-mem-read32 (+ d-ka-va 16)) (ash (rdna-exec-mem-read32 (+ d-ka-va 20)) 32)))
                               (p0 (rdna-exec-mem-read32 (+ d-ka-va 64)))
                               (wave (make-rdna)))
                          (check-start sh-va rsrc1 (host-amdgpu-map-read32 ib-m (* (+ pos 4) 4)))
                          ;; Strict hardware VM-fault guard: never dispatch draw with active colour/depth and NULL VA
                          (when (and (/= sh-va present::*am3d-clear-va*) (/= sh-va present::*am3d-copy-va*))
                            (let ((st-bits (rdna-exec-mem-read32 (+ b2 p0 28))))
                              (when (and (= (ldb (byte 1 14) st-bits) 1) (= b0 0))
                                (error "present_ps3am: has-color=1 with NULL b0 VA"))
                              (when (and (= (ldb (byte 1 15) st-bits) 1) (= b1 0))
                                (error "present_ps3am: has-depth=1 with NULL b1 VA"))))
                          (let ((ndw 0))
                            (loop while (< ndw 32768)
                                  do (let ((w (host-amdgpu-map-read32 sh-m (+ sh-off (* ndw 4)))))
                                       (rdna-exec-prog-put ndw w)
                                       (incf ndw)
                                       (when (= w #xBF810000) (return))))
                            (rdna-exec-set-nprog ndw))
                          (dotimes (y gy)
                            (dotimes (x gx)
                              (rdna-exec-init wave #xFFFFFFFF 0)
                              (rdna-sgpr-set64 wave 0 d-ka-va)
                              (rdna-sgpr-set32 wave 2 x)
                              (rdna-sgpr-set32 wave 3 y)
                              (dotimes (l local-x) (rdna-vgpr-set32 wave 0 l l))
                              (let ((st (rdna-exec-run wave 2000000)))
                                (unless (= st +rdna-exec-ended+)
                                  (error "present_ps3am: dispatch stopped status ~D bad-op ~D"
                                         st *rdna-exec-bad-op*)))))
                          (incf *ib-dispatches*))))
                     (incf pos (+ 1 cnt))))))
    (copy-rdna-to-bo c-m c-h c-va c-sz)
    (copy-rdna-to-bo z-m z-h z-va z-sz)
    (copy-rdna-to-map t-m t-va 0 t-sz)
    (copy-rdna-to-map rb-m rb-va 0 rb-sz))
  nil)

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* (if (< (rdna-gfx) 10) '((152 #x7590) (142 #x15D8)) '((152 #x7590) (149 #x13C0)))
      isa.rdna::*amdgpu-ref-trace* nil
      present::*am3d-ib-bytes*    65536
      present::*am3d-sh-bytes*    524288
      present::*am3d-ka-bytes*    16384
      present::*am3d-up-bytes*    65536
      present::*am3d-color-bytes* 65536
      present::*am3d-depth-bytes* 65536
      present::*am3d-tex-bytes*   16384
      present::*am3d-rb-bytes*    65536)

;; 1. Run on AMD RDNA wave32 compute rasterizer (am3d + grvrdna + rdnaexec);
;;    pin dispatch mode = 1 (GPU) so this 32x24 ISA test exercises the GPU rasterizer path.
(setq present::*am3d-dispatch-mode* 1)
(present-open +w+ +h+ 2)
(let ((cmds (run-scene))
      (gpu-px (snap-pixels))
      (gpu-frags present::*sw-frag-total*))
  (format t "commands ~D~%" cmds)
  (format t "gpu hash ~8,'0X, cpu fallback fragments ~D~%" (hash-pixels gpu-px) gpu-frags)
  (format t "rdnaexec submits ~D, dispatches ~D~%" *ib-runs* *ib-dispatches*)
  (present-close)
  ;; 2. Re-run the exact same RSX scene on the CPU software rasterizer and compare every pixel!
  (setq present::*am3d-state* 2)
  (present-open +w+ +h+ 2)
  (run-scene)
  (let ((cpu-px (snap-pixels))
        (diff 0))
    (dotimes (i (* +w+ +h+))
      (unless (= (aref gpu-px i) (aref cpu-px i))
        (when (< diff 8)
          (format t "DIFF at (~D,~D): gpu=~8,'0X cpu=~8,'0X~%"
                  (mod i +w+) (floor i +w+) (aref gpu-px i) (aref cpu-px i)))
        (incf diff)))
    (format t "cpu hash ~8,'0X, pixels apart ~D of ~D~%" (hash-pixels cpu-px) diff (* +w+ +h+))
    ;; GFX9: the clears are the card's; the draws' programs need more than its 102 SGPRs (a wave64 mask takes two), so
    ;; the CPU draws them
    (unless (and (= diff 0) (or (= gpu-frags 0) (< (rdna-gfx) 10)) (> *ib-dispatches* 0))
      (error "present_ps3am: mismatch (diff=~D, gpu-frags=~D)" diff gpu-frags)))
  (present-close))
