;;;; vdg.lisp - Motorola MC6847 VDG for TRS-80 MC-10 (256x192 SG4 / CG2 / CG3 / CG6 / RG6).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Controlled by BFFFh latch:
;;;;   bit 7: 1-bit sound DAC
;;;;   bit 6: CSS (colour set select: 0 = Green..Red, 1 = Buff..Orange)
;;;;   bit 5: A/G (0 = Alphanumeric/SG4, 1 = Graphics)
;;;;   bits 4..2: GM2, GM1, GM0
;;;;   bit 1: INT/EXT

(in-package :sys.mc10)

(declaim (type (simple-array u32 (9)) *vdg-pal*)
         (type u8 *vdg-latch*))

(defparameter *vdg-pal*
  (make-array 9 :element-type 'u32 :initial-contents
    '(#x00FF00 #xFFFF00 #x0000FF #xFF0000
      #xFFFFFF #x00FFFF #xFF00FF #xFF8000
      #x000000)))

(defparameter *vdg-latch* 0)

(defun vdg-pins ()
  "the MC6847's pins as its instructions have them, out of the latch at BFFFh: A/G from bit 5 to 7, GM2 to GM0 from bits 4
   to 2 to bits 6 to 4, CSS from bit 6 to 3"
  (logior (ash (logand *vdg-latch* #x3C) 2) (ash (logand *vdg-latch* #x40) -3)))

(defun vdg-pixel (x y)
  "compute 24-bit RGB pixel at (X, Y) from MC-10 VRAM at 4000h"
  (declare (type u32 x y))
  (when (or (>= x +screen-w+) (>= y +screen-h+))
    (return-from vdg-pixel 0))
  (let* ((ag  (if (logbitp 5 *vdg-latch*) 1 0))
         (gm  (logand (ash *vdg-latch* -2) 7))
         (css (if (logbitp 6 *vdg-latch*) 1 0))
         (pal-off (if (= css 1) 4 0)))
    (declare (type u8 ag gm css pal-off))
    (if (= ag 0)
        ;; Alphanumeric / Semigraphics-4 (32 cols x 16 rows, 8x12 pixels/cell, 512 bytes at 4000h)
        (let* ((col (ash x -3))
               (row (floor y 12))
               (cx (logand x 7))
               (cy (mod y 12))
               (b (mem-read 8 (+ +ram+ (+ (* row 32) col)))))
          (declare (type u32 col row cx cy) (type u8 b))
          (if (logbitp 7 b)
              (let* ((cidx (logand (ash b -4) 7))
                     (qbit (+ (if (< cx 4) 1 0) (if (< cy 6) 2 0))))
                (declare (type u8 cidx) (type u32 qbit))
                (if (logbitp qbit b) (aref *vdg-pal* cidx) #x000000))
              (if (logbitp 6 b) (aref *vdg-pal* pal-off) #x003300)))
        ;; Graphics modes (A/G = 1) reading from +ram+ (4000h)
        (case gm
          (7 ; RG6: 256x192 1-bpp (6144 bytes)
           (let* ((b (mem-read 8 (+ +ram+ (+ (* y 32) (ash x -3)))))
                  (lit (logbitp (- 7 (logand x 7)) b)))
             (declare (type u8 b))
             (if lit (aref *vdg-pal* pal-off) #x000000)))
          (6 ; CG6: 128x192 4-colour 2-bpp (6144 bytes)
           (let* ((px (ash x -1))
                  (b (mem-read 8 (+ +ram+ (+ (* y 32) (ash px -2)))))
                  (shift (- 6 (* (logand px 3) 2)))
                  (ci (logand (ash b (- 0 shift)) 3)))
             (declare (type u32 px) (type u8 b ci) (type s32 shift))
             (aref *vdg-pal* (+ pal-off ci))))
          (4 ; CG3: 128x96 4-colour 2-bpp (3072 bytes)
           (let* ((px (ash x -1))
                  (ry (ash y -1))
                  (b (mem-read 8 (+ +ram+ (+ (* ry 32) (ash px -2)))))
                  (shift (- 6 (* (logand px 3) 2)))
                  (ci (logand (ash b (- 0 shift)) 3)))
             (declare (type u32 px ry) (type u8 b ci) (type s32 shift))
             (aref *vdg-pal* (+ pal-off ci))))
          (t ; CG2: 128x64 4-colour 2-bpp (2048 bytes)
           (let* ((px (ash x -1))
                  (ry (floor y 3))
                  (b (mem-read 8 (+ +ram+ (+ (* ry 32) (ash px -2)))))
                  (shift (- 6 (* (logand px 3) 2)))
                  (ci (logand (ash b (- 0 shift)) 3)))
             (declare (type u32 px ry) (type u8 b ci) (type s32 shift))
             (aref *vdg-pal* (+ pal-off ci))))))))
