;;;; tms9918.lisp - unit tests for shared Texas Instruments TMS9918A VDP (src/dev/video/tms9918).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :dev.video.tms9918)

(defparameter *fails* 0)

(defun chk (name got want)
  (when (/= got want)
    (setq *fails* (+ *fails* 1))
    (format t "FAIL ~A: got ~8,'0X want ~8,'0X~%" name got want)))

(defun wr-reg (r v)
  (tms-write-ctrl v)
  (tms-write-ctrl (logior #x80 (logand r 7))))

(defun set-vram-wr (addr)
  (tms-write-ctrl (logand addr #xFF))
  (tms-write-ctrl (logior #x40 (logand (ash addr -8) #x3F))))

(defun set-vram-rd (addr)
  (tms-write-ctrl (logand addr #xFF))
  (tms-write-ctrl (logand (ash addr -8) #x3F)))

(defun run-tests ()
  (tms-reset)
  ;; 1. VRAM write & read-ahead buffer
  (set-vram-wr #x0100)
  (tms-write-data #xA5)
  (tms-write-data #x5A)
  (set-vram-rd #x0100)
  (chk "vram-rd0" (tms-read-data) #xA5)
  (chk "vram-rd1" (tms-read-data) #x5A)

  ;; 2. VBlank status & IE IRQ flag
  (wr-reg 1 #xE0) ; display on + IE=1
  (chk "irq-before" (tms-irq-p) 0)
  (tms-vblank)
  (chk "irq-after" (tms-irq-p) 1)
  (chk "status-f" (logand (tms-read-status) #x80) #x80)
  (chk "irq-cleared" (tms-irq-p) 0)

  ;; 3. Graphics I tile + sprite rendering + collision
  (tms-reset)
  (wr-reg 0 #x00)
  (wr-reg 1 #xC0) ; display on, 8x8 sprites
  (wr-reg 2 #x06) ; name table = 1800h
  (wr-reg 3 #x80) ; color table = 2000h
  (wr-reg 4 #x00) ; pattern table = 0000h
  (wr-reg 5 #x36) ; SAT = 1B00h
  (wr-reg 6 #x07) ; SPG = 3800h
  (wr-reg 7 #x04) ; backdrop = dark blue (4)
  ;; Tile 1: solid row 0 = FFh, color group 0 = white(15) on black(1)
  (set-vram-wr #x0008) (dotimes (i 8) (tms-write-data #xFF))
  (set-vram-wr #x2000) (tms-write-data #xF1)
  (set-vram-wr #x1800) (tms-write-data 1) ; tile 1 at (0,0)
  ;; Sprite pattern 0: solid 8x8
  (set-vram-wr #x3800) (dotimes (i 8) (tms-write-data #xFF))
  ;; Two overlapping sprites at y=0 (sy=FFh), x=16, colour 8 (med red) & 2 (med green)
  (set-vram-wr #x1B00)
  (tms-write-data #xFF) (tms-write-data 16) (tms-write-data 0) (tms-write-data 8)
  (tms-write-data #xFF) (tms-write-data 16) (tms-write-data 0) (tms-write-data 2)
  (tms-write-data #xD0)
  (tms-line 0)
  (chk "g1-tile" (tms-pixel 0 0) #xFFFFFF)
  (chk "g1-bg" (tms-pixel 8 0) #x000000)
  (chk "g1-spr" (tms-pixel 16 0) #xFC5554)
  (chk "spr-coll" (logand (tms-read-status) #x20) #x20)

  ;; 4. Text mode (40x24)
  (wr-reg 1 #xD0) ; display on + M1=1 (Text)
  (wr-reg 7 #xF4) ; white fg on dark blue bg
  (tms-line 0)
  (chk "text-border" (tms-pixel 0 0) #x5455ED)
  (chk "text-fg" (tms-pixel 8 0) #xFFFFFF)

  (format t "dev_tms9918: ~D failures~%" *fails*))

(run-tests)
