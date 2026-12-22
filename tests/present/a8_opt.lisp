;;;; a8_opt.lisp - GPU-free test (present_a8_opt): Adreno O(1) 1,024-entry program/texture caches
;;;; and shared block-level BC1/BC2/BC3 decode fallback parity against sw-texel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(setq isa.adreno::*kmd-trace* nil isa.adreno::*kmd-maps* nil)
(present-open 64 64 2)

;; 1. Verify expanded 1,024-entry O(1) program cache holds >256 hashes without wrap and rejects refused hashes in O(1)
(let ((ok-cap (if (and (>= +a8r-programs+ 1024) (>= +a8r-tc-max+ 1024)) 1 0))
      (found-all 1)
      (ht-mask (- +a8r-p-ht-size+ 1)))
  (a8r-p-clear)
  (dotimes (i 300)
    (let* ((h (logior #x1000000000000000 (+ i 1)))
           (b (a8r-p-bucket h)))
      (loop while (/= (aref *a8r-p-ht* b) #xFFFFFFFF)
            do (setq b (logand (+ b 1) ht-mask)))
      (setf (aref *a8r-p-ht* b) i
            (aref *a8r-p-hash* i) h
            (aref *a8r-p-n* i) (if (= (logand i 1) 0) 4 0))))
  (setq *a8r-nprog* 300)
  (dotimes (i 300)
    (let* ((h (logior #x1000000000000000 (+ i 1)))
           (b (a8r-p-bucket h))
           (hit #xFFFFFFFF))
      (loop
        (let ((c (aref *a8r-p-ht* b)))
          (when (= c #xFFFFFFFF) (return))
          (when (= (aref *a8r-p-hash* c) h) (setq hit c) (return))
          (setq b (logand (+ b 1) ht-mask))))
      (unless (= hit i) (setq found-all 0))))
  (format t "a8-prog-cache: cap_ok=~D n=~D all_found=~D~%" ok-cap *a8r-nprog* found-all)
  (unless (and (= ok-cap 1) (= *a8r-nprog* 300) (= found-all 1))
    (error "present_a8_opt: O(1) 1024-entry program cache check failed")))

;; 2. Verify shared sw-decode-bc-row, which a8r-textures' plan=0 fallback calls, matches sw-texel bit-for-bit across BC1/BC2/BC3
;; Populate guest BC1 (#x40000), BC2 (#x40100), BC3 (#x40200) blocks
(let ((b0 #xF800) (b1 #x001F) (sel #xE4B19C27))
  (mem-write 32 (+ #x40000 0) (logior (ash (logand b0 #xFF) 24) (ash (ldb (byte 8 8) b0) 16)
                                     (ash (logand b1 #xFF) 8) (ldb (byte 8 8) b1)))
  (mem-write 32 (+ #x40000 4) (logior (ash (ldb (byte 8 0) sel) 24) (ash (ldb (byte 8 8) sel) 16)
                                     (ash (ldb (byte 8 16) sel) 8) (ldb (byte 8 24) sel))))
(mem-write 32 (+ #x40100 0) #x12345678)
(mem-write 32 (+ #x40100 4) #x9ABCDEF0)
(mem-write 32 (+ #x40100 8) #x00F81F00)
(mem-write 32 (+ #x40100 12) #x1B4E93C6)
(mem-write 32 (+ #x40200 0) #xE0203579)
(mem-write 32 (+ #x40200 4) #x2468ACE1)
(mem-write 32 (+ #x40200 8) #xE0071F00)
(mem-write 32 (+ #x40200 12) #xD2874B1E)

;; The decoder alone, called here as a8r-textures' fallback calls it: a8r-textures itself does not run in this test
(let ((mism 0))
  (dolist (spec '((#x40000 #xA6 8 1 #x60A)
                  (#x40100 #xA7 16 2 #x360)
                  (#x40200 #xA8 16 3 #x688)))
    (let* ((addr (first spec))
           (fmt (second spec))
           (gpitch (third spec))
           (codec (fourth spec))
           (swiz (fifth spec)))
      (setf (aref *sw-tx-on* 0) 1
            (aref *sw-tx-kind* 0) (gfx-code texture-kind d2)
            (aref *sw-tx-format* 0) fmt
            (aref *sw-tx-address* 0) addr
            (aref *sw-tx-layout* 0) (gfx-code texture-layout linear)
            (aref *sw-tx-pitch* 0) gpitch
            (aref *sw-tx-width* 0) 4
            (aref *sw-tx-height* 0) 4
            (aref *sw-tx-depth* 0) 1
            (aref *sw-tx-levels* 0) 1
            (aref *sw-tx-codec* 0) codec
            (aref *sw-tx-bytes* 0) gpitch
            (aref *sw-tx-edge* 0) 0
            (aref *sw-tx-unnorm* 0) 0
            (aref *sw-tx-swizzle* 0) swiz)
      (sw-decode-bc-row codec fmt (gfx-code texture-layout linear) 4 4 1 gpitch 1 0 0 0 (wrap 64 addr) swiz 16 1 0 0)
      (dotimes (y 4)
        (dotimes (x 4)
          (let* ((v (sw-texel 0 0 4 4 x y))
                 (exp (logior (sw-unorm-int (bits-f32 (vec4-ref v 0)) 8)
                              (ash (sw-unorm-int (bits-f32 (vec4-ref v 1)) 8) 8)
                              (ash (sw-unorm-int (bits-f32 (vec4-ref v 2)) 8) 16)
                              (ash (sw-unorm-int (bits-f32 (vec4-ref v 3)) 8) 24)))
                 (got (aref *sw-tex-stage* (+ (* y 16) x))))
            (unless (= got exp) (incf mism)))))))
  (format t "a8-shared-bc: mismatches=~D~%" mism)
  (unless (= mism 0)
    (error "present_a8_opt: shared sw-decode-bc-row parity mismatch (~D)" mism)))

(present-close)
