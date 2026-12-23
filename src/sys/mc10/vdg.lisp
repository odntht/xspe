;;;; vdg.lisp - the MC-10's MC6847: what it sees of the machine as each line begins; a pixel is src/isa/mc6847's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Controlled by BFFFh latch:
;;;;   bit 7: 1-bit sound DAC
;;;;   bit 6: CSS (colour set select: 0 = Green..Red, 1 = Buff..Orange)
;;;;   bit 5: A/G (0 = Alphanumeric/SG4, 1 = Graphics)
;;;;   bits 4..2: GM2, GM1, GM0
;;;;   bit 1: INT/EXT

(in-package :sys.mc10)

(declaim (type u8 *vdg-latch*))
(defparameter *vdg-latch* 0)

(defun vdg-pins ()
  "the MC6847's pins as its instructions have them, out of the latch at BFFFh: A/G from bit 5 to 7, GM2 to GM0 from bits 4
   to 2 to bits 6 to 4, CSS from bit 6 to 3"
  (logior (ash (logand *vdg-latch* #x3C) 2) (ash (logand *vdg-latch* #x40) -3)))

(declaim (type (simple-array u8 (128)) *ram-marks*))
(defvar *ram-marks* (make-array 128 :element-type 'u8 :initial-element 0))     ; a page of 512 bytes was written
(define-run-variables *ram-marks*)

;; The MC6847 counts its rows itself, by the mode: 12 lines of text, 3, 2 or 1 of graphics have the same 32 bytes. Every
;; picture begins with the 20 KiB of RAM at 4000h.
(declaim (type u16 *vdg-row*) (type u8 *vdg-count*))
(defparameter *vdg-row* 0)
(defparameter *vdg-count* 0)
(define-run-variables *vdg-row* *vdg-count*)

(defun mc10-line (y)
  "line Y of the picture begins"
  (declare (type u32 y))
  (if (= y 0)
      (setq *vdg-row* 0 *vdg-count* 0)
      (next-picture-row *vdg-row* *vdg-count*
                        (if (logbitp 5 *vdg-latch*) (case (logand (ash *vdg-latch* -2) 7) ((6 7) 1) (4 2) (t 3)) 12) 32))
  (mc10-rows-line y)
  nil)

(define-picture-rows mc10-rows
  :isa isa.mc6847:vdg :step isa.mc6847:vdg-step :state (isa.mc6847:make-vdg)
  :size (256 192) :x isa.mc6847::x :y isa.mc6847::y :colour isa.mc6847::rgb
  :program (3 k (isa.mc6847:vdg-insn k (vdg-pins)))
  :values ((isa.mc6847::row *vdg-row*))
  :memories ((isa.mc6847::memory 65536 i (if (< i #x5000) (mem-read 8 (+ +ram+ i)) 0) :page 512 :marks *ram-marks*
                                 :seen (p (= p (ash *vdg-row* -9))))
             (isa.mc6847::palette 16 i (isa.mc6847:vdg-colour i))))
