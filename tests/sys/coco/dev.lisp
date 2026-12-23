;;;; dev.lisp - TRS-80 Color Computer unit tests: SAM, MC6847 VDG, dual PIAs, 6-bit DAC.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coco)

(defparameter *fails* 0)

(defun chk (name got want)
  (when (/= got want)
    (setq *fails* (+ *fails* 1))
    (format t "FAIL ~A: got ~8,'0X want ~8,'0X~%" name got want)))

(defun run-tests ()
  (coco-power-on 1)
  ;; SAM video base F=3 -> 0600h (FFC7 sets F0, FFC9 sets F1)
  (coco-bus-write8 #xFFC7 0)
  (coco-bus-write8 #xFFC9 0)
  (chk "sam-vbase" *sam-vbase* #x0600)
  ;; PIA1 Port B -> VDG CG6 mode (E0h: A/G=1, GM=110, CSS=0)
  (coco-bus-write8 #xFF23 #x00) (coco-bus-write8 #xFF22 #xF8)
  (coco-bus-write8 #xFF23 #x3C) (coco-bus-write8 #xFF22 #xE0)
  ;; Write CG6 byte 1Bh (00, 01, 10, 11 -> Green, Yellow, Blue, Red)
  (coco-bus-write8 #x0600 #x1B)
  (coco-bus-write8 #xFFC3 0) (coco-bus-write8 #xFFC5 0)       ; the SAM's CG6: a row a line
  (coco-line 0)
  (chk "cg6-g" (screen-pixel 0 0) #x00FF00)
  (chk "cg6-y" (screen-pixel 2 0) #xFFFF00)
  (chk "cg6-b" (screen-pixel 4 0) #x0000FF)
  (chk "cg6-r" (screen-pixel 6 0) #xFF0000)
  ;; PIA0 FS CB1 falling-edge IRQ wired to 6809 IRQ
  (coco-bus-write8 #xFF03 #x05)
  (pia-cb1-edge *pia0* 1)
  (pia-cb1-edge *pia0* 0)
  (coco-update-irqs)
  (chk "fs-irq" (m6809-irq *cpu*) 1)
  (coco-bus-read8 #xFF02)
  (chk "fs-clr" (m6809-irq *cpu*) 0)
  ;; A mode that changes while the beam goes down, in line 64 and back in line 99: the SAM's count goes on, 64 lines of CG6 to
  ;; 0E00h, then text, 3 rows in 36 lines to 0E60h, then CG6 again. Memory is as it was when the line began, and a new start
  ;; waits for the next picture
  (coco-bus-write8 #x0E00 #xBF) (coco-bus-write8 #x0E20 #xCF) (coco-bus-write8 #x0E60 #x1B)
  (dotimes (y 192)
    (coco-line y)
    (case y
      (10 (coco-bus-write8 #xFFCD 0))
      (64 (coco-bus-write8 #xFF22 #x00) (coco-bus-write8 #xFFC2 0) (coco-bus-write8 #xFFC4 0))
      (99 (coco-bus-write8 #xFF22 #xE0) (coco-bus-write8 #xFFC3 0) (coco-bus-write8 #xFFC5 0))
      (109 (coco-bus-write8 (+ #x0E60 (* 32 10)) #xFF))
      (110 (coco-bus-write8 (+ #x0E60 (* 32 10)) #x55))))
  (chk "split-above" (screen-pixel 6 0) #xFF0000)
  (chk "split-text" (screen-pixel 0 65) #xFF0000)
  (chk "split-row" (screen-pixel 0 76) #xFFFFFF)
  (chk "split-below" (screen-pixel 2 100) #xFFFF00)
  (chk "split-late" (screen-pixel 0 110) #xFF0000)
  (chk "split-draws" *coco-rows-draws* 3)
  (chk "split-bands" *coco-rows-bands0* 2)
  (coco-line 0)
  (chk "next-start" *sam-row* #x1600)
  (format t "coco_dev: ~D failures~%" *fails*))

(run-tests)
