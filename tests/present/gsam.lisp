;;;; gsam.lisp - Step 6 test (present_gsam): full PS2 GS pair (src/isel/gsvk.lisp + guest-gs.lisp) over
;;;; sxgrv.lisp + grvrdna.lisp + amraster.lisp, executing every submitted PM4 IB on rdnaexec.lisp against
;;;; the CPU GS reference (0 words apart and bit-equal FNV-1a RGB picture hash, no GPU hardware needed).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-gsam-test
  (:use :cl :core :isa.gs :isa.rdna :present :gsvk))

(in-package :present-gsam-test)

;; Sparse slices of *AM* BOs mapped into rdnaexec's 512 KiB flat store:
;;   mem pages 0..15 (128 KiB), CLUT rows 1024..1026 (12 KiB), snap rows +snap-row+..+snap-row++1 (8 KiB)
;;   ka (16 KiB), up (64 KiB), out (16 KiB), rb (128 KiB) -> total 372 KiB <= 512 KiB
(defconstant +mem-lo-bytes+   (* 16 2048 4))
(defconstant +clut-byte-off+  (* +clut-row+ 1024 4))
(defconstant +clut-bytes+     (* 3 1024 4))
(defconstant +snap-byte-off+  (* +snap-row+ 1024 4))
(defconstant +snap-bytes+     (* 2 1024 4))

(defparameter *ib-runs* 0)
(defparameter *ib-dispatches* 0)
;; Simulated device-local VRAM slices for NO_CPU_ACCESS BO (bo-map == 0)
(defparameter *sim-vram-key* nil)
(defparameter *sim-vram-lo* (make-array (ash +mem-lo-bytes+ -2) :element-type 'u32 :initial-element 0))
(defparameter *sim-vram-clut* (make-array (ash +clut-bytes+ -2) :element-type 'u32 :initial-element 0))
(defparameter *sim-vram-snap* (make-array (ash +snap-bytes+ -2) :element-type 'u32 :initial-element 0))

(defun copy-arr-to-rdna (arr base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (rdna-exec-mem-write32 (+ base-va byte-off (* i 4)) (aref arr i)))))

(defun copy-rdna-to-arr (arr base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (setf (aref arr i) (rdna-exec-mem-read32 (+ base-va byte-off (* i 4)))))))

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

(defun present::amr-on-submit (ib-dwords)
  "execute every PKT3_DISPATCH_DIRECT in the submitted PM4 IB on rdnaexec.lisp against *AM*'s BOs"
  (declare (type u32 ib-dwords))
  (let* ((g (present::am-device))
         (ib-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-ib*)))
         (ib-base (rdna-ib-base present::*amr-ib*))
         (sh-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-sh*)))
         (sh-base (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-sh*)))
         (mem-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-mem*)))
         (mem-h (aref (amdgpu-bo-handle g) (present::amr-slot-of present::*amr-bo-mem*)))
         (mem-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-mem*)))
         (ka-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-ka*)))
         (ka-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-ka*)))
         (ka-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-ka*)))
         (up-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-up*)))
         (up-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-up*)))
         (up-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-up*)))
         (recs-bo (present::amr-slot-of present::*amr-bo-recs*))
         (recs-m (if (>= recs-bo 0) (aref (amdgpu-bo-map g) recs-bo) 0))
         (recs-va (if (>= recs-bo 0) (aref (amdgpu-bo-va g) recs-bo) 0))
         (recs-sz (if (>= recs-bo 0) (aref (amdgpu-bo-bytes g) recs-bo) 0))
         (out-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-out*)))
         (out-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-out*)))
         (out-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-out*)))
         (rb-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-rb*)))
         (rb-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-rb*)))
         (rb-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-rb*)))
         (uptr-slot (present::amr-slot-of present::*amr-bo-userptr*))
         (uptr-arr (when (>= uptr-slot 0)
                     (cdr (assoc (aref (amdgpu-bo-userptr-addr g) uptr-slot)
                                 isa.rdna::*amdgpu-ref-userptrs*))))
         (pgm-lo 0) (pgm-hi 0) (local-x 32) (ka-lo 0) (ka-hi 0) (pos 0))
    (rdna-exec-reset-mem)
    (rdna-exec-map-va mem-va +mem-lo-bytes+)
    (rdna-exec-map-va (+ mem-va +clut-byte-off+) +clut-bytes+)
    (rdna-exec-map-va (+ mem-va +snap-byte-off+) +snap-bytes+)
    (rdna-exec-map-va ka-va ka-sz)
    (rdna-exec-map-va up-va up-sz)
    (when (and (>= recs-bo 0) (> recs-sz 0))
      (rdna-exec-map-va recs-va recs-sz))
    (rdna-exec-map-va out-va out-sz)
    (rdna-exec-map-va rb-va rb-sz)
    (when uptr-arr
      (let ((va (aref (amdgpu-bo-va g) uptr-slot)))
        (rdna-exec-map-va va +mem-lo-bytes+)
        (copy-arr-to-rdna uptr-arr va 0 +mem-lo-bytes+)))
    (if (= mem-m 0)
        (progn
          (unless (equal *sim-vram-key* (cons mem-h mem-va))
            (fill *sim-vram-lo* 0) (fill *sim-vram-clut* 0) (fill *sim-vram-snap* 0)
            (setq *sim-vram-key* (cons mem-h mem-va)))
          (copy-arr-to-rdna *sim-vram-lo* mem-va 0 +mem-lo-bytes+)
          (copy-arr-to-rdna *sim-vram-clut* mem-va +clut-byte-off+ +clut-bytes+)
          (copy-arr-to-rdna *sim-vram-snap* mem-va +snap-byte-off+ +snap-bytes+))
        (progn
          (copy-map-to-rdna mem-m mem-va 0 +mem-lo-bytes+)
          (copy-map-to-rdna mem-m mem-va +clut-byte-off+ +clut-bytes+)
          (copy-map-to-rdna mem-m mem-va +snap-byte-off+ +snap-bytes+)))
    (copy-map-to-rdna ka-m ka-va 0 ka-sz)
    (copy-map-to-rdna up-m up-va 0 up-sz)
    (when (and (>= recs-bo 0) (> recs-sz 0))
      (copy-map-to-rdna recs-m recs-va 0 recs-sz))
    (copy-map-to-rdna out-m out-va 0 out-sz)
    (copy-map-to-rdna rb-m rb-va 0 rb-sz)
    (incf *ib-runs*)
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (+ ib-base (* pos 4)))))
               (if (= hdr #xFFFF1000)
                   (incf pos)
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
                                (#x207 (setq local-x v))
                                (#x240 (setq ka-lo v))
                                (#x241 (setq ka-hi v)))))))
                       ((= op #x15) ; PKT3_DISPATCH_DIRECT
                        (let* ((gx (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4))))
                               (gy (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2) 4))))
                               (sh-va (logior (ash pgm-lo 8) (ash pgm-hi 40)))
                               (sh-off (- sh-va sh-base))
                               (d-ka-va (logior ka-lo (ash ka-hi 32)))
                               (wave (make-rdna)))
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
                                  (error "present_gsam: dispatch stopped status ~D bad-op ~D"
                                         st *rdna-exec-bad-op*)))))
                          (incf *ib-dispatches*))))
                     (incf pos (+ 1 cnt))))))
    (if (= mem-m 0)
        (progn
          (copy-rdna-to-arr *sim-vram-lo* mem-va 0 +mem-lo-bytes+)
          (copy-rdna-to-arr *sim-vram-clut* mem-va +clut-byte-off+ +clut-bytes+)
          (copy-rdna-to-arr *sim-vram-snap* mem-va +snap-byte-off+ +snap-bytes+))
        (progn
          (copy-rdna-to-map mem-m mem-va 0 +mem-lo-bytes+)
          (copy-rdna-to-map mem-m mem-va +clut-byte-off+ +clut-bytes+)
          (copy-rdna-to-map mem-m mem-va +snap-byte-off+ +snap-bytes+)))
    (copy-rdna-to-map out-m out-va 0 out-sz)
    (copy-rdna-to-map rb-m rb-va 0 rb-sz)
    (when uptr-arr
      (copy-rdna-to-arr uptr-arr (aref (amdgpu-bo-va g) uptr-slot) 0 +mem-lo-bytes+)))
  nil)

;;; ---- GS reference hooks (both CPU reference and amdgpu gsvk draw) --------------------------------

(defvar *g* (make-gsm))
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))

(defun gs-written (g bp bw psm x0 y0 x1 y1)
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignorable g))
  (gsvk-pages-of *newer* bp bw psm x0 y0 x1 y1 1)
  nil)

(defun gs-transfer-begun (g)
  (declare (type gsm g))
  (let ((bb (aref (gsm-reg g) #x50)) (pos (aref (gsm-reg g) #x51)) (reg (aref (gsm-reg g) #x52)))
    (unless (= (gsvk-xfer-begin bb pos reg) 0)
      (gs-written g (gsf bb 32 14) (gsf bb 48 6) (gsf bb 56 6) 0 0 2047 2047)))
  nil)

(defun gs-transfer-word (g value)
  (declare (type gsm g) (type u64 value) (ignorable g))
  (gsvk-xfer-word value)
  nil)

(defun sync-pages ()
  (let ((p 0))
    (loop while (< p 512) do
      (if (= (aref *newer* p) 0)
          (incf p)
          (let ((q p))
            (loop while (and (< q 512) (= (aref *newer* q) 1)) do
              (setf (aref *newer* q) 0)
              (incf q))
            (gsvk-upload-pages *g* p (- q p))
            (setq p q)))))
  nil)

(defun gs-drawn-elsewhere (g)
  (declare (type gsm g))
  (sync-pages)
  (if (= (gsvk-draw g) 1) 2 0))

(defun gs-clut-loaded-elsewhere (g csm bp bw psm x y four base)
  (declare (type gsm g) (type u32 bp bw x y base) (type u8 csm psm four) (ignorable g))
  (sync-pages)
  (gsvk-clut-load csm bp bw psm x y four base)
  2)

(defun compare-pages (first n)
  (unless (= (gsvk-read first n) 0)
    (error "present_gsam: gsvk-read failed"))
  (let ((m (gsm-mem *g*)) (w0 (* first 2048)) (apart 0))
    (dotimes (i (* n 2048))
      (unless (= (gsvk-word i) (aref m (+ w0 i)))
        (incf apart)))
    apart))

(defun cpu-picture-hash (w h)
  (let ((hash #xCBF29CE484222325))
    (dotimes (y h)
      (dotimes (x w)
        (let* ((c (gs-display-pixel *g* x y))
               (rgb (logior (ash (ldb (byte 8 0) c) 16)
                            (ash (ldb (byte 8 8) c) 8)
                            (ldb (byte 8 16) c))))
          (setq hash (wrap 64 (* (logxor hash rgb) #x100000001B3))))))
    hash))

;;; ---- run end-to-end PS2 GS tests on amdgpu -------------------------------------------------------

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((152 #x7590) (149 #x13C0))
      isa.rdna::*amdgpu-ref-trace* nil
      present::*amr-ib-bytes*       65536
      present::*amr-shader-bytes*   524288
      present::*amr-kernarg-bytes*  16384
      present::*amr-upload-bytes*   65536
      present::*amr-recs-bytes*     32768
      present::*amr-out-bytes*      16384
      present::*amr-readback-bytes* 131072)

(present-open 64 64 2)
(format t "gsvk-open: ~D, pipelines ~D~%" (gsvk-open) present::*amr-npipes*)

;; 1. Page upload + readback (pages 0..1)
(let ((m (gsm-mem *g*)))
  (dotimes (i (* 2 2048))
    (setf (aref m i) (wrap 32 (+ #x11223300 (* i #x010101))))))
(gsvk-upload-pages *g* 0 2)
(format t "upload pages 0..1: ~D words apart~%" (compare-pages 0 2))

;; 2. Host-to-local transfers (PSMCT32 + PSMCT16 into page 2 & page 4)
(gs-write *g* #x50 (logior (ash (* 2 32) 32) (ash 1 48) (ash #x00 56))) ; BITBLTBUF: dst block 64 (page 2), bw 1, PSMCT32
(gs-write *g* #x51 (logior (ash 0 32) (ash 0 48)))                       ; TRXPOS: (0, 0)
(gs-write *g* #x52 (logior 16 (ash 8 32)))                              ; TRXREG: 16 x 8 pixels
(gs-write *g* #x53 0)                                                   ; TRXDIR: host -> local
(dotimes (i 64)
  (let ((lo (wrap 32 (logior #x80000000 (* i #x030507))))
        (hi (wrap 32 (logior #x40000000 (* (+ i 1) #x05070B)))))
    (gs-write *g* #x54 (logior lo (ash hi 32)))))

;; 16-bit transfer into page 4 (block 128)
(gs-write *g* #x50 (logior (ash (* 4 32) 32) (ash 1 48) (ash #x02 56))) ; PSMCT16
(gs-write *g* #x51 (logior (ash 0 32) (ash 0 48)))
(gs-write *g* #x52 (logior 16 (ash 4 32)))
(gs-write *g* #x53 0)
(dotimes (i 16)
  (gs-write *g* #x54 (logior (wrap 32 (+ #x12345678 (* i #x01020304)))
                             (ash (wrap 32 (+ #x9ABCDEF0 (* i #x04030201))) 32))))
(format t "transfers (32+16-bit): ~D words apart~%" (compare-pages 2 3))

;; 3. CLUT load (PSMCT32 from page 2 into CLUT ring) + readback compare
(gs-write *g* #x06 (logior (* 6 32) (ash 1 14) (ash #x13 20) (ash 4 26) (ash 3 30)
                           (ash 1 34) (ash 0 35) (ash (* 2 32) 37) (ash 0 51) (ash 0 55) (ash 0 56) (ash 1 61)))
(let ((ref-clut (make-array 256 :element-type 'u32)))
  (dotimes (i 256) (setf (aref ref-clut i) (aref (gsm-clut *g*) i)))
  (dotimes (i 256) (setf (aref (gsm-clut *g*) i) 0))
  (let ((r (gsvk-clut-read *g*)) (bad 0))
    (dotimes (i 256)
      (unless (= (aref (gsm-clut *g*) i) (aref ref-clut i)) (incf bad)))
    (format t "clut load+read: rc ~D, ~D entries apart~%" r bad)))

;; 4. Batched primitives (flat sprite + Gouraud triangle + line) into page 0 (FRAME1: bp 0, bw 1, PSMCT32)
;;    ZBUF1 at page 8 (block 256, PSMZ32)
(gs-write *g* #x4C (logior 0 (ash 1 16) (ash #x00 24)))                 ; FRAME_1: fbp=0, fbw=1 (64px), PSMCT32
(gs-write *g* #x4E (logior 8 (ash #x00 24)))                           ; ZBUF_1: zbp=8, PSMZ32
(gs-write *g* #x40 (logior 0 (ash 63 16) (ash 0 32) (ash 31 48)))      ; SCISSOR_1: 0..63 x 0..31
(gs-write *g* #x18 0)                                                   ; XYOFFSET_1: (0, 0)
(gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))                     ; TEST_1: ZTE=1, ZTST=ALWAYS
(gs-write *g* #x46 1)                                                   ; COLCLAMP=1
(gs-write *g* #x45 0)                                                   ; DTHE=0

;; Clear 32x16 sprite (red-ish background)
(gs-write *g* #x00 6)                                                   ; PRIM: SPRITE
(gs-write *g* #x01 (logior #xFF203040 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash 0 0) (ash 0 16) (ash #x100 32)))
(gs-write *g* #x05 (logior (ash (* 32 16) 0) (ash (* 16 16) 16) (ash #x100 32)))

;; Gouraud triangle on top (with ZTST=GEQUAL)
(gs-write *g* #x47 (logior (ash 1 16) (ash 2 17)))                     ; ZTE=1, ZTST=GEQUAL
(gs-write *g* #x00 (logior 3 (ash 1 3)))                               ; PRIM: TRIANGLE + IIP (Gouraud)
(gs-write *g* #x01 (logior #xFF10E020 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 4 16) 0) (ash (* 2 16) 16) (ash #x200 32)))
(gs-write *g* #x01 (logior #xFFE02010 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 26 16) 0) (ash (* 3 16) 16) (ash #x200 32)))
(gs-write *g* #x01 (logior #xFF2040F0 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 14 16) 0) (ash (* 14 16) 16) (ash #x200 32)))

;; Line across the frame (dispatched via gs-line-shader)
(gs-write *g* #x00 1)                                                   ; PRIM: LINE
(gs-write *g* #x01 (logior #xFFFFFF00 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 2 16) 0) (ash (* 12 16) 16) (ash #x300 32)))
(gs-write *g* #x05 (logior (ash (* 28 16) 0) (ash (* 4 16) 16) (ash #x300 32)))

(format t "draws (sprite+tri+line): ~D words apart (drawn ~D, batches ~D)~%"
        (compare-pages 0 1) (gsvk-drawn) (gsvk-batches))

;; 5. Picture output + bit-equal FNV-1a RGB hash + present-frame-end
(setf (aref (gsm-priv *g*) 0) #x00000001                                ; PMODE: EN1=1
      (aref (gsm-priv *g*) 7) (logior 0 (ash 1 9) (ash #x00 15)))       ; DISPFB1: FBP=0, FBW=1, PSMCT32
(let* ((img (gsvk-picture *g* 32 16))
       (gpu-hash (gsvk-picture-hash img 32 16))
       (cpu-hash (cpu-picture-hash 32 16)))
  (gsvk-flush)
  (present-frame-end *present* img)
  (format t "picture 32x16: img ~D, hash match ~A (~16,'0X)~%"
          img (= gpu-hash cpu-hash) gpu-hash))

(format t "amdgpu submits ~D, rdnaexec dispatches ~D~%" *ib-runs* *ib-dispatches*)
(present-close)
