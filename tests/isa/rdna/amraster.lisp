;;;; amraster.lisp - Step 5 test (am_raster_trace): amdgpu compute rasterizer (src/present/amraster.lisp) against kmd.lisp's reference kernel AND end-to-end PM4 IB execution on rdnaexec.lisp (no GPU hardware needed).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(defun present-pair-summary () (format t "pair summary~%"))

(defparameter *trace-vram* nil)
(defun trace-vram-buf (handle va sz)
  (let* ((key (cons handle va))
         (e (assoc key *trace-vram* :test #'equal)))
    (if e
        (cdr e)
        (let ((a (make-array (ash sz -2) :element-type 'u32 :initial-element 0)))
          (push (cons key a) *trace-vram*)
          a))))

;; Minimal PM4 Type-3 compute IB interpreter over *AM* BOs -> executes every DISPATCH_DIRECT on rdnaexec.lisp!
(defun exec-pm4-ib (ib-dwords)
  (let* ((g (am-device))
         (ib-m (aref (amdgpu-bo-map g) (amr-slot-of *amr-bo-ib*)))
         (ib-base (rdna-ib-base *amr-ib*))
         (n-dispatches 0) (n-flushes 0) (n-acquires 0) (n-nops 0)
         (pgm-lo 0) (pgm-hi 0) (rsrc1 0) (rsrc2 0) (local-x 32) (ka-lo 0) (ka-hi 0)
         (pos 0))
    ;; Map all active raster BOs into rdnaexec at their exact GPU VAs
    (isa.rdna:rdna-exec-reset-mem)
    (dolist (slot (mapcar #'amr-slot-of (list *amr-bo-sh* *amr-bo-ka* *amr-bo-mem* *amr-bo-up* *amr-bo-out* *amr-bo-rb*)))
      (let ((va (aref (amdgpu-bo-va g) slot))
            (sz (aref (amdgpu-bo-bytes g) slot))
            (h  (aref (amdgpu-bo-handle g) slot))
            (m  (aref (amdgpu-bo-map g) slot)))
        (isa.rdna:rdna-exec-map-va va sz)
        (if (= m 0)
            (let ((v (trace-vram-buf h va sz)))
              (dotimes (i (ash sz -2))
                (isa.rdna:rdna-exec-mem-write32 (+ va (* i 4)) (aref v i))))
            (dotimes (i (ash sz -2))
              (isa.rdna:rdna-exec-mem-write32 (+ va (* i 4)) (host-amdgpu-map-read32 m (* i 4)))))))
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (+ ib-base (* pos 4)))))
               (if (= hdr #xFFFF1000)
                   (progn (incf n-nops) (incf pos))
                   (let ((op (ldb (byte 8 8) hdr))
                         (cnt (+ 1 (ldb (byte 14 16) hdr))))
                     (cond
                       ((= op #x76) ; PKT3_SET_SH_REG
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((r (+ reg k))
                                  (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2 k) 4)))))
                              (case r
                                (#x20C (setq pgm-lo v))
                                (#x20D (setq pgm-hi v))
                                (#x212 (setq rsrc1 v))
                                (#x213 (setq rsrc2 v))
                                (#x207 (setq local-x v))
                                (#x240 (setq ka-lo v))
                                (#x241 (setq ka-hi v)))))))
                       ((= op #x15) ; PKT3_DISPATCH_DIRECT
                        (let* ((gx (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4))))
                               (gy (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2) 4))))
                               (sh-va (logior (ash pgm-lo 8) (ash pgm-hi 40)))
                               (ka-va (logior ka-lo (ash ka-hi 32)))
                               (wave (isa.rdna:make-rdna)))
                          ;; Load shader dwords from mapped shader BO VA up to s_endpgm
                          (let ((ndw 0))
                            (loop while (< ndw 16384)
                                  do (let ((w (isa.rdna:rdna-exec-mem-read32 (+ sh-va (* ndw 4)))))
                                       (isa.rdna:rdna-exec-prog-put ndw w)
                                       (incf ndw)
                                       (when (= w #xBF810000) (return)))) ; s_endpgm
                            (isa.rdna:rdna-exec-set-nprog ndw))
                          (dotimes (y gy)
                            (dotimes (x gx)
                              (isa.rdna:rdna-exec-init wave #xFFFFFFFF 0)
                              (isa.rdna:rdna-sgpr-set64 wave 0 ka-va)
                              (isa.rdna:rdna-sgpr-set32 wave 2 x)
                              (isa.rdna:rdna-sgpr-set32 wave 3 y)
                              (dotimes (l local-x) (isa.rdna:rdna-vgpr-set32 wave 0 l l))
                              (let ((st (isa.rdna:rdna-exec-run wave 500000)))
                                (unless (= st isa.rdna:+rdna-exec-ended+)
                                  (error "exec-pm4-ib: dispatch stopped status ~D bad-op ~D"
                                         st isa.rdna:*rdna-exec-bad-op*)))))
                          (incf n-dispatches)))
                       ((= op #x46) ; PKT3_EVENT_WRITE
                        (incf n-flushes))
                       ((= op #x58) ; PKT3_ACQUIRE_MEM
                        (incf n-acquires)))
                     (incf pos (+ 1 cnt))))))
    ;; Write back VRAM mem, out, and readback BOs from rdnaexec to mock amdgpu maps
    (dolist (slot (mapcar #'amr-slot-of (list *amr-bo-mem* *amr-bo-out* *amr-bo-rb*)))
      (let ((va (aref (amdgpu-bo-va g) slot))
            (sz (aref (amdgpu-bo-bytes g) slot))
            (h  (aref (amdgpu-bo-handle g) slot))
            (m  (aref (amdgpu-bo-map g) slot)))
        (if (= m 0)
            (let ((v (trace-vram-buf h va sz)))
              (dotimes (i (ash sz -2))
                (setf (aref v i) (isa.rdna:rdna-exec-mem-read32 (+ va (* i 4))))))
            (dotimes (i (ash sz -2))
              (host-amdgpu-map-write32 m (* i 4) (isa.rdna:rdna-exec-mem-read32 (+ va (* i 4))))))))
    (values n-dispatches n-flushes n-acquires n-nops rsrc1 rsrc2)))

;; 1. Verify built-in rect-copy kernels decode cleanly
(defun check-builtin-decode (arr len)
  (let ((i 0) (bad 0))
    (loop while (< i len)
          do (let* ((lo (aref arr i))
                    (hi (if (< (+ i 1) len) (aref arr (+ i 1)) 0))
                    (op (rdna-decode lo hi))
                    (dw (max 1 (rdna-insn-dwords lo hi))))
               (when (< op 0) (incf bad))
               (incf i dw)))
    bad))

(format t "builtin copy32: ~D dwords, decode bad ~D~%" (amr-copy32-len) (check-builtin-decode *amr-copy32* (amr-copy32-len)))
(format t "builtin copy16: ~D dwords, decode bad ~D~%" (amr-copy16-len) (check-builtin-decode *amr-copy16* (amr-copy16-len)))

;; 2. Open gfx1036 reference kernel & shrink raster BOs for fast Lisp test
(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((152 #x7590) (149 #x13C0))
      isa.rdna::*amdgpu-ref-trace* nil
      *amr-ib-bytes*       65536
      *amr-shader-bytes*   65536
      *amr-kernarg-bytes*  16384
      *amr-upload-bytes*   65536
      *amr-out-bytes*      16384
      *amr-readback-bytes* 16384)

(present-open 64 64 2)
;; Refusals on bad dimensions/bits
(format t "refuse non-pow2: ~D, bad bits: ~D~%"
        (present-raster-memory 48 32 32)
        (present-raster-memory 64 32 24))
;; Open 64 x 64 x 32-bit VRAM local memory (16 KiB)
(format t "open 64x64x32: ~D~%" (present-raster-memory 64 64 32))
;; Check BO domains: VRAM=4 for mem, GTT=2 for ib/sh/ka/up/out/rb
(format t "domains: ib=~D sh=~D ka=~D mem=~D up=~D out=~D rb=~D~%"
        (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-ib*)))
        (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-sh*)))
        (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-ka*)))
        (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-mem*)))
        (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-up*)))
        (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-out*)))
        (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-rb*))))

;; 3. Compile two SX -> grv -> grvrdna shaders into pipelines:
;;    Pipe 1: transform VRAM rect + bulk data into VRAM row+8 and RGBA8 output picture
;;      out_mem(x, y+8) = (mem(x, y) ^ up(x)) + param(5)
;;      out_pic(x, y)   = RGB from out_mem(x, y+8)
(defun build-test-shader ()
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (m (sx-when-begin inv)))
    (let* ((src (sx (mem x y)))
           (bulk (sx (up (+ (param 6) x))))
           (val (sx (+ (logxor src bulk) (param 5))))
           (r (sx (logand val 255)))
           (g (sx (logand (lsr val 8) 255)))
           (b (sx (logand (lsr val 16) 255))))
      (sx-mem-write x (sx (+ y 8)) val)
      (sx-out-write x y r g b))
    (sx-when-end m))
  (sx-end))

(build-test-shader)
(defparameter *p1* (present-raster-module-pipeline))
(format t "compiled pipe1: handle ~D, ~D dwords, ~D vgprs, ~D sgprs~%"
        *p1* (aref *amr-pipe-ndw* 0) (aref *amr-pipe-vgprs* 0) (aref *amr-pipe-sgprs* 0))

;; 4. Record full frame (upload 10x4 -> compute dispatch -> readback 10x4) in ONE IB and run on rdnaexec!
(let* ((w 10) (h 4)
       (up-at (present-raster-upload-begin w h))
       (blk (present-raster-block-data (* w 4)))
       (img (present-raster-output w h)))
  (dotimes (y h)
    (dotimes (x w)
      (present-raster-put32 (+ up-at (* (+ (* y w) x) 4)) (logior #x100000 (* y 256) x))))
  (present-raster-upload 0 0 w h up-at)
  (present-raster-put32 (+ blk (* 5 4)) #x00010203)
  (present-raster-put32 (+ blk (* 6 4)) (present-raster-data-word blk))
  (dotimes (x w)
    (present-raster-put32 (+ blk 1024 (* x 4)) (* x #x010101)))
  (present-raster-dispatch *p1* blk w h)
  ;; Also record readback copy of rows 8..11 before executing the single IB
  (amr-record-rect-copy (aref (amdgpu-bo-va (am-device)) (amr-slot-of *amr-bo-mem*))
                        (aref (amdgpu-bo-va (am-device)) (amr-slot-of *amr-bo-rb*))
                        0 8 0 0 w h *amr-mem-w* w 0)
  (let ((ib-dw (rdna-ib-pos *amr-ib*)))
    (multiple-value-bind (nd nf na nn r1 r2) (exec-pm4-ib ib-dw)
      (format t "pm4 IB: ~D dwords, dispatches=~D flushes=~D acquires=~D nops=~D rsrc1=~8,'0X rsrc2=~8,'0X~%"
              ib-dw nd nf na nn r1 r2)))
  ;; Submit once (one submission for the whole frame) via hash-rgb + present-frame-end
  (let ((s0 *amr-submits*))
    (let ((got-hash (present-raster-hash-rgb img w h))
          (bad 0) (want-hash #xCBF29CE484222325))
      (present-frame-end *present* img)
      (format t "frame submissions: ~D (early ~D)~%" (- *amr-submits* s0) *amr-early*)
      ;; Verify readback words & RGB picture hash against Lisp reference!
      (dotimes (y h)
        (dotimes (x w)
          (let* ((src (logior #x100000 (* y 256) x))
                 (want (wrap 32 (+ (logxor src (* x #x010101)) #x00010203)))
                 (got (present-raster-get (* (+ (* y w) x) 4) 4))
                 (rgb (logior (ash (ldb (byte 8 0) want) 16)
                              (ash (ldb (byte 8 8) want) 8)
                              (ldb (byte 8 16) want))))
            (unless (= got want) (incf bad))
            (setq want-hash (wrap 64 (* (logxor want-hash rgb) #x100000001B3))))))
      (format t "end-to-end rdnaexec: words apart ~D, hash match ~A (~16,'0X)~%"
              bad (= got-hash want-hash) got-hash)))
  ;; Output handle
  (format t "present-raster-output: ~D~%" img))

;; 5. Test early flush when upload ring fills & clean refusals
(let ((e0 *amr-early*) (s0 *amr-submits*))
  (dotimes (i 5)
    (let ((b (present-raster-block-data 16384)))
      (present-raster-dispatch *p1* b 4 1)))
  (present-raster-flush)
  (format t "early flush test: submits=~D early=~D~%" (- *amr-submits* s0) (- *amr-early* e0)))

(format t "refuse bad pipe: ~D, oversized data: ~8,'0X~%"
        (present-raster-dispatch 99 0 4 4)
        (present-raster-block-data #x20000))

(present-raster-status)
(present-close)

;; 6. No matching GPU node -> clean refusal
(setq isa.rdna::*amdgpu-ref-nodes* '((152 #x7590)))
(present-open 64 64 2)
(format t "no-gpu raster open: ~D, pipe: ~D~%"
        (present-raster-memory 64 64 32)
        (present-raster-module-pipeline))
(present-close)
