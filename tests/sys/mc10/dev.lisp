;;;; dev.lisp - TRS-80 MC-10 unit test: MC6803 internal RAM & timer OCF, MC6847 VDG, 1-bit DAC.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.mc10)

(defparameter *fails* 0)
(defun chk (name ok)
  (unless ok
    (setq *fails* (+ *fails* 1))
    (format t "FAIL ~A~%" name)))

(defun run ()
  (mc10-power-on 1)
  ;; 1. MC6803 internal 128-byte RAM (0080h..00FFh) & 20 KiB external RAM (4000h..8FFFh)
  (mc10-write8 #x0080 #x5A)
  (mc10-write8 #x4000 #x9F) ; SG4 Yellow full cell
  (mc10-write8 #x4001 #xAF) ; SG4 Blue full cell
  (chk "iram" (= (mc10-read8 #x0080) #x5A))
  ;; 2. VDG latch & 1-bit sound bit at BFFFh
  (mc10-write8 #xBFFF #x80) ; Sound bit=1, SG4 mode
  (chk "snd-bit" (= *sound-bit* 1))
  (dotimes (y 3) (mc10-line y))
  (chk "sg4-yellow" (= (screen-pixel 2 2) #xFFFF00))
  (chk "sg4-blue"   (= (screen-pixel 10 2) #x0000FF))
  ;; the latch's other bits: four colours with the second set, then two with the first
  (mc10-write8 #x4000 #x1B)
  (mc10-write8 #xBFFF #x78)
  (mc10-line 0)
  (chk "cg6-buff"   (= (screen-pixel 0 0) #xFFFFFF))
  (chk "cg6-orange" (= (screen-pixel 7 0) #xFF8000))
  (mc10-write8 #xBFFF #x3C)
  (mc10-line 0)
  (chk "rg6-black"  (= (screen-pixel 2 0) #x000000))
  (chk "rg6-green"  (= (screen-pixel 3 0) #x00FF00))
  ;; 3. MC6803 Output Compare Timer (OCR = 100, TCSR EOCI = 08h)
  (mc10-write8 #x000B #x00)
  (mc10-write8 #x000C #x64)
  (mc10-write8 #x0008 #x08)
  (mc10-timer-advance 120)
  (chk "ocf-flag" (= (logand (mc10-read8 #x0008) #x40) #x40))
  (chk "ocf-irq"  (= (m6800-ocf *cpu*) 1))
  ;; Reading TCSR then writing OCR clears OCF
  (mc10-write8 #x000C #xFF)
  (chk "ocf-clr"  (= (m6800-ocf *cpu*) 0))
  (format t "mc10-dev: ~D failures~%" *fails*)
  (if (= *fails* 0) (format t "PASS~%") (format t "FAIL~%")))

(run)
