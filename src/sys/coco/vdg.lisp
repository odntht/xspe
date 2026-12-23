;;;; vdg.lisp - the CoCo's MC6847: what it sees of the machine as each line begins; a pixel is src/isa/mc6847's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coco)

(declaim (type (simple-array u8 (128)) *ram-marks*))
(defvar *ram-marks* (make-array 128 :element-type 'u8 :initial-element 0))     ; a page of 512 bytes was written
(define-run-variables *ram-marks*)

;; The SAM addresses the picture's memory, and of the MC6847's own addresses only the lowest bit is connected. Its counter
;; begins at F6 to F0 when the vertical sync ends, and its mode bits V2 to V0 say how many lines have the same bytes and how
;; many bytes a row has ([MC6883], "VDG Address Counter" and figure 5). It is one counter for the picture, so a mode that
;; changes on the way goes on from where it is. How far the count of a row's lines carries over is not said there: here it does.
(declaim (type u16 *sam-row*) (type u8 *sam-count*))
(defparameter *sam-row* 0)
(defparameter *sam-count* 0)
(define-run-variables *sam-row* *sam-count*)

(defun coco-line (y)
  "line Y of the picture begins"
  (declare (type u32 y))
  (if (= y 0)
      (setq *sam-row* *sam-vbase* *sam-count* 0)
      (next-picture-row *sam-row* *sam-count* (case *sam-vmode* (0 12) ((1 2) 3) ((3 4) 2) (t 1)) (case *sam-vmode* ((1 3 5) 16) (t 32))))
  (coco-rows-line y)
  nil)

;; the pins are PIA1's port B, the memory the 64 KiB of RAM: a line reads 32 bytes
(define-picture-rows coco-rows
  :isa isa.mc6847:vdg :step isa.mc6847:vdg-step :state (isa.mc6847:make-vdg)
  :size (256 192) :x isa.mc6847::x :y isa.mc6847::y :colour isa.mc6847::rgb
  :program (3 k (isa.mc6847:vdg-insn k *vdg-ctrl*))
  :values ((isa.mc6847::row *sam-row*))
  :memories ((isa.mc6847::memory 65536 i (mem-read 8 (+ +ram+ i)) :page 512 :marks *ram-marks*
                                 :seen (p (or (= p (ash *sam-row* -9)) (= p (ash (wrap 16 (+ *sam-row* 31)) -9)))))
             (isa.mc6847::palette 16 i (isa.mc6847:vdg-colour i))))
