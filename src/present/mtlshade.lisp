;;;; mtlshade.lisp - built-in binary AIR 2.9 shaders for the Metal 4 presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Emits binary AIR 2.9 LLVM bitcode wrapped in an MTLB v1.2.9 container
;;;; using src/isa/air/shade.lisp in the static Lisp subset (no consing, no
;;;; runtime MSL compiler) and loads them via MTLDevice.newLibraryWithData:error:.

(in-package :present)

(declaim (type air-shader *mtl-air-shader*) (type shade-iface *mtl-air-iface*))
(defvar *mtl-air-shader* (make-air-shader))
(defvar *mtl-air-iface* (make-shade-iface))

(defun mtl-load-air-library (a device sh)
  "Finalize AIR-SHADER SH, copy its MTLB container into MTL-ARENA A, and load MTLLibrary on DEVICE"
  (declare (type mtl-arena a) (type (unsigned-byte 64) device) (type air-shader sh))
  (let ((len (ais-finish sh)))
    (declare (type u32 len))
    (when (or (/= (isa.air::ash-failed sh) 0) (= len 0))
      (return-from mtl-load-air-library 0))
    (let ((addr (isa.mtl::mtla-alloc a len 16)))
      (declare (type u64 addr))
      (when (or (= addr 0) (= (mtla-overflow a) 1))
        (return-from mtl-load-air-library 0))
      (let ((off (mtla-off a addr))
            (src (air-mtlb-bytes (isa.air::ash-mtlb sh)))
            (dst (isa.mtl::mtla-bytes a)))
        (declare (type u32 off))
        (dotimes (i len)
          (setf (aref dst (+ off i)) (aref src i))))
      (mtl-emit-library a device addr len))))

(defun present-mtl-build-vs (a device)
  "Build and load the default passthrough AIR vertex shader (attr 0 pos, attr 1 col -> position, varying 0)"
  (declare (type mtl-arena a) (type (unsigned-byte 64) device))
  (let ((sh *mtl-air-shader*)
        (iface *mtl-air-iface*))
    (shade-iface-reset iface (gfx-code shade-stage vertex))
    (shade-iface-input iface 0 (gfx-code shade-slot attribute) 0 (gfx-code shade-interp smooth))
    (shade-iface-input iface 1 (gfx-code shade-slot attribute) 1 (gfx-code shade-interp smooth))
    (setf (sif-in-used iface) #b11)
    (shade-iface-output iface 0 (gfx-code shade-slot position) 0)
    (shade-iface-output iface 1 (gfx-code shade-slot varying) 0)
    (setf (sif-out-used iface) #b11)
    (ais-begin-vertex sh iface)
    (ais-out sh 0 (ais-in sh 0))
    (ais-out sh 1 (ais-in sh 1))
    (mtl-load-air-library a device sh)))

(defun present-mtl-build-fs (a device ncolors)
  "Build and load a passthrough AIR fragment shader writing varying 0 to NCOLORS color attachments (1..4)"
  (declare (type mtl-arena a) (type (unsigned-byte 64) device) (type u32 ncolors))
  (let ((sh *mtl-air-shader*)
        (iface *mtl-air-iface*)
        (n (max 1 (min 4 ncolors))))
    (declare (type u32 n))
    (shade-iface-reset iface (gfx-code shade-stage fragment))
    (shade-iface-input iface 0 (gfx-code shade-slot frag-coord) 0 (gfx-code shade-interp noperspective))
    (shade-iface-input iface 1 (gfx-code shade-slot varying) 0 (gfx-code shade-interp smooth))
    (setf (sif-in-used iface) #b11)
    (dotimes (i n)
      (shade-iface-output iface i (gfx-code shade-slot color) i))
    (setf (sif-out-used iface) (- (ash 1 n) 1))
    (ais-begin-fragment sh iface)
    (let ((col (ais-in sh 1)))
      (dotimes (i n)
        (ais-out sh i col)))
    (mtl-load-air-library a device sh)))

(defun present-mtl-build-clear-fs (a device att kind)
  "Build and load a clear fragment shader that writes colour attachment ATT alone, as floats (KIND 0),
   unsigned (1) or signed (2) integers: the flat varying 0 holds the value as floats"
  (declare (type mtl-arena a) (type (unsigned-byte 64) device) (type u32 att kind))
  (let ((sh *mtl-air-shader*)
        (iface *mtl-air-iface*))
    (shade-iface-reset iface (gfx-code shade-stage fragment))
    (shade-iface-input iface 0 (gfx-code shade-slot frag-coord) 0 (gfx-code shade-interp noperspective))
    (shade-iface-input iface 1 (gfx-code shade-slot varying) 0 (gfx-code shade-interp flat))
    (setf (sif-in-used iface) #b11)
    (shade-iface-output iface 0 (gfx-code shade-slot color) att)
    (setf (sif-out-used iface) #b1)
    (ais-begin-fragment sh iface)
    (let ((v (ais-in sh 1)))
      (unless (= kind 0)
        (setf (aref (isa.air::ash-out-ty sh) 0) isa.air::+aty-v4i32+
              (isa.air::ash-out-sint sh) (if (= kind 2) 1 0))
        (setq v (isa.air::ais-cast sh isa.air::+aty-v4i32+
                                   (if (= kind 2) isa.air::+cast-fptosi+ isa.air::+cast-fptoui+) v)))
      (ais-out sh 0 v))
    (mtl-load-air-library a device sh)))

(defun present-mtl-compute-program (a device sh)
  "Load the finished AIR module SH as a Metal 4 compute pipeline -> it, or 0"
  (declare (type mtl-arena a) (type (unsigned-byte 64) device) (type air-shader sh))
  (let ((lib (mtl-load-air-library a device sh)))
    (mtla-reset a)
    (if (= lib 0) 0 (host-mtlp-compute-pipeline lib "cs_main"))))

(defun present-mtl-program (a device stage sh)
  "Load the finished AIR module SH as STAGE's program -> its function handle, or 0"
  (declare (type mtl-arena a) (type (unsigned-byte 64) device) (type u8 stage) (type air-shader sh))
  (let ((lib (mtl-load-air-library a device sh)))
    (mtla-reset a)
    (when (= lib 0)
      (return-from present-mtl-program 0))
    ;; a kernel's entry is cs_main: the name belongs to the stage, so a compute pair finds its own
    (host-mtlp-library-function lib
      (cond ((= stage (gfx-code shade-stage vertex)) "vs_main")
            ((= stage (gfx-code shade-stage fragment)) "fs_main")
            (t "cs_main")))))
