;;;; gssw.lisp - GPU-free test (present_gssw): full PS2 GS pair (src/present/gsvk.lisp + guest-gs.lisp)
;;;; over sxgrv.lisp + grvrun.lisp + swgrvraster.lisp against the CPU GS reference (src/isa/gs):
;;;; 0 words apart and bit-equal FNV-1a RGB picture hash.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-gssw-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gssw-test)

(defvar *g* (make-gsm))
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))

(defun isa.gs::gs-written (g bp bw psm x0 y0 x1 y1)
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignorable g))
  (gsvk-pages-of *newer* bp bw psm x0 y0 x1 y1 1)
  nil)

(defun isa.gs::gs-transfer-begun (g)
  (declare (type gsm g))
  (let ((bb (aref (gsm-reg g) #x50)) (pos (aref (gsm-reg g) #x51)) (reg (aref (gsm-reg g) #x52)))
    (unless (= (gsvk-xfer-begin bb pos reg) 0)
      (isa.gs::gs-written g (gsf bb 32 14) (gsf bb 48 6) (gsf bb 56 6) 0 0 2047 2047)))
  nil)

(defun isa.gs::gs-transfer-word (g value)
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

(defun isa.gs::gs-drawn-elsewhere (g)
  (declare (type gsm g))
  (sync-pages)
  (if (= (gsvk-draw g) 1) 2 0))

(defun isa.gs::gs-clut-loaded-elsewhere (g csm bp bw psm x y four base)
  (declare (type gsm g) (type u32 bp bw x y base) (type u8 csm psm four) (ignorable g))
  (sync-pages)
  (gsvk-clut-load csm bp bw psm x y four base)
  2)

(defun compare-pages (first n)
  (unless (= (gsvk-read first n) 0)
    (error "present_gssw: gsvk-read failed"))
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

(present-open 64 64 2)
(format t "gsvk-open: ~D, pipelines ~D~%" (gsvk-open) present::*swg-npipes*)

;; 1. Page upload + readback (pages 0..1)
(let ((m (gsm-mem *g*)))
  (dotimes (i (* 2 2048))
    (setf (aref m i) (wrap 32 (+ #x11223300 (* i #x010101))))))
(gsvk-upload-pages *g* 0 2)
(format t "upload pages 0..1: ~D words apart~%" (compare-pages 0 2))

;; 2. Host-to-local transfers (PSMCT32 + PSMCT16 into page 2 & page 4)
(gs-write *g* #x50 (logior (ash (* 2 32) 32) (ash 1 48) (ash #x00 56)))
(gs-write *g* #x51 (logior (ash 0 32) (ash 0 48)))
(gs-write *g* #x52 (logior 16 (ash 8 32)))
(gs-write *g* #x53 0)
(dotimes (i 64)
  (let ((lo (wrap 32 (logior #x80000000 (* i #x030507))))
        (hi (wrap 32 (logior #x40000000 (* (+ i 1) #x05070B)))))
    (gs-write *g* #x54 (logior lo (ash hi 32)))))

(gs-write *g* #x50 (logior (ash (* 4 32) 32) (ash 1 48) (ash #x02 56)))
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

;; 4. Batched primitives (flat sprite + Gouraud triangle + line) into page 0
(gs-write *g* #x4C (logior 0 (ash 1 16) (ash #x00 24)))
(gs-write *g* #x4E (logior 8 (ash #x00 24)))
(gs-write *g* #x40 (logior 0 (ash 63 16) (ash 0 32) (ash 31 48)))
(gs-write *g* #x18 0)
(gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
(gs-write *g* #x46 1)
(gs-write *g* #x45 0)

(gs-write *g* #x00 6)
(gs-write *g* #x01 (logior #xFF203040 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash 0 0) (ash 0 16) (ash #x100 32)))
(gs-write *g* #x05 (logior (ash (* 32 16) 0) (ash (* 16 16) 16) (ash #x100 32)))

(gs-write *g* #x47 (logior (ash 1 16) (ash 2 17)))
(gs-write *g* #x00 (logior 3 (ash 1 3)))
(gs-write *g* #x01 (logior #xFF10E020 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 4 16) 0) (ash (* 2 16) 16) (ash #x200 32)))
(gs-write *g* #x01 (logior #xFFE02010 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 26 16) 0) (ash (* 3 16) 16) (ash #x200 32)))
(gs-write *g* #x01 (logior #xFF2040F0 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 14 16) 0) (ash (* 14 16) 16) (ash #x200 32)))

(gs-write *g* #x00 1)
(gs-write *g* #x01 (logior #xFFFFFF00 (ash (f32-bits 1.0) 32)))
(gs-write *g* #x05 (logior (ash (* 2 16) 0) (ash (* 12 16) 16) (ash #x300 32)))
(gs-write *g* #x05 (logior (ash (* 28 16) 0) (ash (* 4 16) 16) (ash #x300 32)))

(format t "draws (sprite+tri+line): ~D words apart (drawn ~D, batches ~D)~%"
        (compare-pages 0 1) (gsvk-drawn) (gsvk-batches))

;; 5. Picture output + bit-equal FNV-1a RGB hash + present-frame-end
(setf (aref (gsm-priv *g*) 0) #x00000001
      (aref (gsm-priv *g*) 7) (logior 0 (ash 1 9) (ash #x00 15)))
(let* ((img (gsvk-picture *g* 32 16))
       (gpu-hash (gsvk-picture-hash img 32 16))
       (cpu-hash (cpu-picture-hash 32 16)))
  (gsvk-flush)
  (present-frame-end *present* img)
  (format t "picture 32x16: img ~D, hash match ~A (~16,'0X)~%"
          img (= gpu-hash cpu-hash) gpu-hash))

(present-close)
