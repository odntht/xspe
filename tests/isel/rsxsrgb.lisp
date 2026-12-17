;;;; rsxsrgb.lisp - NV4097_SET_SHADER_PACKER linear-to-sRGB fragment output (isel_rsxsrgb).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(let ((ok t))
  (flet ((check (name cond)
           (unless cond
             (format t "FAIL ~A~%" name)
             (setq ok nil))))
    ;; 1. Hardware gating rule (isa.rsx:rsx-srgb-output-p)
    (let ((rsx (isa.rsx:make-rsx)))
      (flet ((set-reg (off val)
               (setf (aref (isa.rsx:rsx-regs rsx) (ash off -2)) val)))
        ;; A8R8G8B8 (8), 16-bit exports (no #x40), packer=0 -> 0
        (set-reg #x0208 8) (set-reg #x1D60 #x03000400) (set-reg #x1FEC 0)
        (check "packer-off" (= (isa.rsx:rsx-srgb-output-p rsx) 0))
        ;; A8R8G8B8 (8), 16-bit exports, packer=1 -> 1
        (set-reg #x1FEC 1)
        (check "packer-on-a8r8g8b8" (= (isa.rsx:rsx-srgb-output-p rsx) 1))
        ;; 32-bit exports (#x40) disables sRGB output even with packer=1
        (set-reg #x1D60 #x03000440)
        (check "packer-on-fp32-exports" (= (isa.rsx:rsx-srgb-output-p rsx) 0))
        ;; Floating-point surfaces (11 W16Z16Y16X16, 12 W32Z32Y32X32, 13 X32) disable sRGB output
        (set-reg #x1D60 #x03000400)
        (dolist (fmt '(11 12 13))
          (set-reg #x0208 fmt)
          (check (format nil "packer-on-float-fmt-~D" fmt) (= (isa.rsx:rsx-srgb-output-p rsx) 0)))))

    ;; 2. SPIR-V translator (guest-rsx.lisp): MOV H0, c0 with srgb-output 0 vs 1
    (let* ((rs (make-rsx-shade))
           (k (rss-key rs))
           (addr #x24000)
           (slots (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :half t
                                              :src0 (isa.rsx::fp-src-bits :const 0) :end t)
                        (isa.rsx::fp-constant 0.25 0.002 0.75 0.5))))
      (loop for w in (isa.rsx::fp-memory-words slots) for a from addr by 4 do (mem-write 32 a w))
      ;; 16-bit exports: srgb-output=1 changes hash and emits linear->sRGB instructions
      (setf (rsk-shader-control k) 0 (rsk-srgb-output k) 0)
      (let ((h0 (rsx-shade-key-hash k 1 0))
            (n0 (rsx-fp-translate rs addr)))
        (setf (rsk-srgb-output k) 1)
        (let ((h1 (rsx-shade-key-hash k 1 0))
              (n1 (rsx-fp-translate rs addr)))
          (check "spv-hash-differs" (/= h0 h1))
          (check "spv-srgb-emits-ops" (and (> n0 0) (> n1 n0)))))
      ;; 32-bit exports (#x40): srgb-output=1 must not emit sRGB encode
      (setf (rsk-shader-control k) #x40 (rsk-srgb-output k) 0)
      (let ((n0 (rsx-fp-translate rs addr)))
        (setf (rsk-srgb-output k) 1)
        (let ((n1 (rsx-fp-translate rs addr)))
          (check "spv-fp32-skips-srgb" (and (> n0 0) (= n0 n1)))))

      ;; 3. grv graph (rsxgrv.lisp): used by SW-x64, Raw RDNA, and Raw Adreno
      (let ((gh0 (rsxgrv-fp-hash addr 0))
            (gh1 (rsxgrv-fp-hash addr #x100000)))
        (check "grv-hash-differs" (/= gh0 gh1)))
      (let ((frame (make-array 8192 :element-type '(unsigned-byte 32) :initial-element 0))
            (banks (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)))
        (check "grv-build-srgb" (= (rsxgrv-fp-graph addr #x100000) 1))
        (grv-dead)
        (rsxgrv-fp-constants addr banks)
        (setf (aref frame +gf-ctl+) 255 (aref frame (+ +gf-ctl+ 1)) 255)
        (check "grv-run-srgb" (= (grvrun frame banks) 0))
        ;; Compare H0 outputs against FP-RUN + shade-srgb-encode on RGB (alpha unchanged)
        (let ((sh (make-shade)))
          (shade-reset sh)
          (isa.rsx:fp-run sh addr 65536)
          (dotimes (c 4)
            (let* ((hval (fcvt :f32 :f16 :rne (ldb (byte 16 (* 16 (logand c 1)))
                                                   (aref (sh-temp sh) (ash c -1)))))
                   (want (if (< c 3) (shade-srgb-encode hval) hval))
                   (got (aref frame (+ +gf-out+ (* 8 c)))))
              (unless (= got want)
                (format t "  chan ~D got=~8,'0X want=~8,'0X~%" c got want))
              (check (format nil "grv-srgb-chan-~D" c) (= got want)))))
        ;; With 32-bit exports (#x40), bit 20 (#x100000) must leave outputs linear
        (let ((slots32 (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0
                                                   :src0 (isa.rsx::fp-src-bits :const 0) :end t)
                             (isa.rsx::fp-constant 0.25 0.002 0.75 0.5)))
              (addr32 #x28000))
          (loop for w in (isa.rsx::fp-memory-words slots32) for a from addr32 by 4 do (mem-write 32 a w))
          (check "grv-build-fp32" (= (rsxgrv-fp-graph addr32 #x100040) 1))
          (grv-dead)
          (dotimes (i 4096) (setf (aref banks i) 0))
          (rsxgrv-fp-constants addr32 banks)
          (dotimes (i 8192) (setf (aref frame i) 0))
          (setf (aref frame +gf-ctl+) 255 (aref frame (+ +gf-ctl+ 1)) 255)
          (check "grv-run-fp32" (= (grvrun frame banks) 0))
          (unless (= (aref frame +gf-out+) (f32-bits 0.25))
            (format t "  fp32 got=~8,'0X want=~8,'0X~%" (aref frame +gf-out+) (f32-bits 0.25)))
          (check "grv-fp32-stays-linear" (= (aref frame +gf-out+) (f32-bits 0.25)))))))

  (if ok
      (format t "rsxsrgb: ok~%")
      (error "rsxsrgb failed")))
