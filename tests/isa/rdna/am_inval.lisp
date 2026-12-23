;;;; am_inval.lisp - Verify surgical PKT3_ACQUIRE_MEM emission in amraster.lisp:
;;;;   1. Shader upload invalidates I$/GL0/GL1 (+gcr-icache-inv+), never full GL2 (+gcr-all-inv+).
;;;;   2. present-raster-read & present-raster-hash-rgb emit GL2_RANGE=2 scoped to target VA/size.
;;;;   3. present-raster-flush emits +gcr-gl2-wb+ (keeping GL2 clean & hot).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(defun present-pair-summary () (format t "am_inval summary~%"))

(defparameter *captured-acquires* nil)

(defun amr-on-submit (ib-dwords)
  (let* ((ib-m (aref (amdgpu-bo-map (am-device)) (amr-slot-of *amr-bo-ib*)))
         (ib-base (rdna-ib-base *amr-ib*))
         (pos 0))
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (+ ib-base (* pos 4)))))
               (if (= hdr #xFFFF1000)
                   (incf pos)
                   (let ((op (ldb (byte 8 8) hdr))
                         (cnt (+ 1 (ldb (byte 14 16) hdr))))
                     (when (= op #x58) ; PKT3_ACQUIRE_MEM (GFX10+: 7 body dwords)
                       (let ((sz-lo (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2) 4))))
                             (sz-hi (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 3) 4))))
                             (ba-lo (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 4) 4))))
                             (ba-hi (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 5) 4))))
                             (gcr   (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 7) 4)))))
                         (push (list gcr ba-lo ba-hi sz-lo sz-hi) *captured-acquires*)))
                     (incf pos (+ 1 cnt)))))))
  nil)

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((149 #x13C0))
      isa.rdna::*amdgpu-ref-trace* nil
      *amr-ib-bytes*       65536
      *amr-shader-bytes*   65536
      *amr-kernarg-bytes*  16384
      *amr-upload-bytes*   65536
      *amr-out-bytes*      16384
      *amr-readback-bytes* 16384)

(present-open 64 64 2)
(present-raster-memory 64 64 32)

(sx-begin)
(let* ((x (sx-gid 0)) (y (sx-gid 1))
       (inv (sx (and (< x (param :w)) (< y (param :h)))))
       (m (sx-when-begin inv)))
  (let ((v (sx (mem x y))))
    (sx-mem-write x y v)
    (sx-out-write x y 1 2 3))
  (sx-when-end m))
(sx-end)
(defparameter *p* (present-raster-module-pipeline))

(let ((wrong 0))
  (labels ((chk (name ok)
             (unless ok (incf wrong) (format t "FAIL: ~A~%" name))))
    ;; 1. Dispatch + present-raster-flush -> I$ inv (+gcr-icache-inv+) + GL2_WB-only (+gcr-gl2-wb+)
    (setq *captured-acquires* nil)
    (let ((blk (present-raster-block-data 64)))
      (present-raster-dispatch *p* blk 8 4)
      (present-raster-flush))
    (let ((acqs (nreverse *captured-acquires*)))
      (chk "flush-icache-surgical" (equal (first acqs) (list +gcr-icache-inv+ 0 0 #xFFFFFFFF #xFF)))
      (chk "flush-gl2-wb-only"     (equal (car (last acqs)) (list +gcr-gl2-wb+ 0 0 #xFFFFFFFF #xFF))))

    ;; 2. present-raster-read (8x4x4B = 128B -> 1 x 256B unit at rb-va) -> GL2_RANGE=2 scoped to rb-va
    (setq *captured-acquires* nil)
    (present-raster-read 0 0 8 4)
    (let* ((acqs (nreverse *captured-acquires*))
           (last-acq (car (last acqs)))
           (rb-va (aref (amdgpu-bo-va (am-device)) (amr-slot-of *amr-bo-rb*)))
           (want-ba-lo (ldb (byte 32 8) rb-va))
           (want-ba-hi (ldb (byte 24 40) rb-va)))
      (chk "read-range-gcr" (= (first last-acq) (logior +gcr-gl2-wb-inv+ +gcr-gl2-range+)))
      (chk "read-range-ba"  (and (= (second last-acq) want-ba-lo) (= (third last-acq) want-ba-hi)))
      (chk "read-range-sz"  (and (= (fourth last-acq) 1) (= (fifth last-acq) 0))))

    ;; 3. present-raster-hash-rgb (16x8x4B = 512B -> 2 x 256B units at out-va+pic-off) -> GL2_RANGE=2
    (setq *captured-acquires* nil)
    (let* ((img (present-raster-output 16 8))
           (blk (present-raster-block-data 64))
           (pic-off (gputrack:gputrack-slot-pic-off gputrack:*gputrack* *amr-slot*))
           (pic-va (+ (aref (amdgpu-bo-va (am-device)) (amr-slot-of *amr-bo-out*)) pic-off)))
      (present-raster-dispatch *p* blk 16 8)
      (present-raster-hash-rgb img 16 8)
      (let* ((acqs (nreverse *captured-acquires*))
             (last-acq (car (last acqs)))
             (want-ba-lo (ldb (byte 32 8) pic-va))
             (want-ba-hi (ldb (byte 24 40) pic-va)))
        (chk "hash-range-gcr" (= (first last-acq) (logior +gcr-gl2-wb-inv+ +gcr-gl2-range+)))
        (chk "hash-range-ba"  (and (= (second last-acq) want-ba-lo) (= (third last-acq) want-ba-hi)))
        (chk "hash-range-sz"  (and (= (fourth last-acq) 2) (= (fifth last-acq) 0)))))

    (present-close)
    (format t "am_raster_inval: wrong=~D~%" wrong)
    (when (> wrong 0)
      (error "am_raster_inval: ~D check(s) failed" wrong))))
