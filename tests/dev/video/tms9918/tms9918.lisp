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

(defun check-line (name y want)
  "the lines up to Y drawn, and the first pixels of line Y: k black, b dark blue, G medium green, R medium red, W white, . not looked at"
  (dotimes (k (+ y 1)) (tms-line k))
  (dotimes (x (length want))
    (let ((c (ecase (char want x) (#\k #x000000) (#\b #x5455ED) (#\G #x21C842) (#\R #xFC5554) (#\W #xFFFFFF) (#\. nil))))
      (when (and c (/= c (tms-pixel x y)))
        (setq *fails* (+ *fails* 1))
        (format t "FAIL ~A, line ~D, pixel ~D: got ~6,'0X want ~6,'0X~%" name y x (tms-pixel x y) c)))))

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

  ;; 5. A sprite of colour 0 is not seen, and the next one is ([TMS9918A-DM] 2.4); the two meet all the same (2.3.2)
  (wr-reg 1 #xC0)
  (set-vram-wr #x1B00)
  (tms-write-data #xFF) (tms-write-data 16) (tms-write-data 0) (tms-write-data 0)
  (tms-write-data #xFF) (tms-write-data 20) (tms-write-data 0) (tms-write-data 2)
  (tms-write-data #xD0)
  (tms-read-status)
  (check-line "clear-sprite" 0 "................kkkkGGGGGGGGkkkk")
  (chk "clear-coll" (tms-read-status) #x20)

  ;; 6. A fifth sprite on a line is told, but not while the frame flag is set ([TMS9918A-DM] 2.3.3)
  (set-vram-wr #x1B00)
  (dotimes (i 6) (tms-write-data #xFF) (tms-write-data (* 20 i)) (tms-write-data 0) (tms-write-data 2))
  (tms-write-data #xD0)
  (tms-read-status)
  (tms-vblank) (tms-line 0)
  (chk "fifth-in-frame" (logand (tms-read-status) #xE0) #x80)
  (tms-line 0)
  (chk "fifth" (tms-read-status) #x44)

  ;; 7. M3 with text: a pattern table for each third of the screen ([TMS9918A-SY] 3.5). Pattern 1 is full in the first table,
  ;; A8h in the second, 54h in the third; R4 may leave the second and the third out, one by one
  (dotimes (k 24) (set-vram-wr (+ #x1800 (* 40 k))) (tms-write-data 1))
  (set-vram-wr #x0808) (dotimes (i 8) (tms-write-data #xA8))
  (set-vram-wr #x1008) (dotimes (i 8) (tms-write-data #x54))
  (wr-reg 0 #x02) (wr-reg 1 #xD0) (wr-reg 4 #x03)
  (check-line "text-thirds" 63 "bbbbbbbbWWWWWWbbbbbb")
  (check-line "text-thirds" 64 "bbbbbbbbWbWbWbbbbbbb")
  (check-line "text-thirds" 128 "bbbbbbbbbWbWbWbbbbbb")
  (wr-reg 4 #x01)
  (check-line "text-second" 64 "bbbbbbbbWbWbWbbbbbbb")
  (check-line "text-second" 128 "bbbbbbbbWWWWWWbbbbbb")

  ;; 8. M3 with multicolour: the same thirds (3.6), and sprites. A byte is the colours of two blocks
  (set-vram-wr #x1800) (dotimes (k 768) (tms-write-data 1))
  (set-vram-wr #x1B00) (tms-write-data 63) (tms-write-data 2) (tms-write-data 0) (tms-write-data 8) (tms-write-data #xD0)
  (set-vram-wr #x0808) (dotimes (i 8) (tms-write-data #x2F))
  (set-vram-wr #x1008) (dotimes (i 8) (tms-write-data #x81))
  (wr-reg 1 #xC8) (wr-reg 4 #x03)
  (check-line "multicolour-thirds" 0 "WWWWWWWWWWWW")
  (check-line "multicolour-thirds" 64 "GGRRRRRRRRGGWWWW")
  (check-line "multicolour-thirds" 128 "RRRRkkkkRRRR")

  ;; 9. M1 and M2, with M3 or without: 4 dots of text's colour and 2 of backdrop, whatever the memory has, no sprites (3.7)
  (wr-reg 1 #xD8)
  (check-line "bars" 64 "bbbbbbbbWWWWbbWWWWbb")
  (wr-reg 0 #x00)
  (check-line "bars" 65 "bbbbbbbbWWWWbbWWWWbb")
  (chk "bars-end" (logior (if (= (tms-pixel 245 65) #xFFFFFF) 1 0) (if (= (tms-pixel 246 65) #x5455ED) 2 0) (if (= (tms-pixel 248 65) #x5455ED) 4 0)) 7)

  (format t "dev_tms9918: ~D failures~%" *fails*))

(run-tests)
