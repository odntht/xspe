;;;; rules.lisp - deterministic tests for TMS9918A colour-0 sprites, combined mode bits, and fifth-sprite gating (#4180).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :dev.video.tms9918)

(defun check (label got want)
  (if (= got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got #x~X want #x~X" label got want)))

(defun wr-reg (r v)
  (tms-write-ctrl v)
  (tms-write-ctrl (logior #x80 (logand r 7))))

(defun wr-vram (addr bytes)
  (tms-write-ctrl (logand addr #xFF))
  (tms-write-ctrl (logior #x40 (logand (ash addr -8) #x3F)))
  (dolist (b bytes) (tms-write-data b)))

(defun put-spr (idx y x pat attr)
  (let ((sat (ash (logand (aref *tms-regs* 5) #x7F) 7)))
    (wr-vram (+ sat (* idx 4)) (list y x pat attr))))

(defun pal (c) (aref *tms-palette* c))

(defun render-frame ()
  (dotimes (y 192) (tms-line y)))

(defun run-tms-rules-tests ()
  ;; 1. Colour-0 sprite transparency, collision, and 4-sprite limit ([TMS9918A-DM] 2.3.2, 2.4; [TMS9918A-SY] 4.1, 4.3)
  (tms-reset)
  (wr-reg 0 #x00)
  (wr-reg 1 #x40) ; Graphics I, display on, 8x8 sprites
  (wr-reg 2 #x06) ; NT = 1800h
  (wr-reg 3 #x80) ; CT = 2000h
  (wr-reg 4 #x00) ; PT = 0000h
  (wr-reg 5 #x36) ; SAT = 1B00h
  (wr-reg 6 #x07) ; SPG = 3800h
  (wr-reg 7 #x04) ; backdrop = dark blue (4)
  (wr-vram #x3800 '(#xFF #xFF #xFF #xFF #xFF #xFF #xFF #xFF)) ; solid 8x8 sprite pattern 0
  ;; Sprite 0: colour 0 (transparent) at x=16; Sprite 1: colour 8 (red) at x=16; Sprite 2: colour 2 (green) at x=16
  (put-spr 0 #xFF 16 0 0)
  (put-spr 1 #xFF 16 0 8)
  (put-spr 2 #xFF 16 0 2)
  (put-spr 3 #xD0 0 0 0)
  (tms-line 0)
  (check "colour-0 sprite lets sprite 1 show through" (tms-pixel 16 0) (pal 8))
  (check "colour-0 sprite still triggers collision flag C" (logand (tms-read-status) #x20) #x20)
  ;; Four colour-0 sprites + 5th opaque sprite at x=32 -> 5th sprite dropped and latched as 5S (#x44)
  (put-spr 0 #xFF 0 0 0)
  (put-spr 1 #xFF 8 0 0)
  (put-spr 2 #xFF 16 0 0)
  (put-spr 3 #xFF 24 0 0)
  (put-spr 4 #xFF 32 0 8)
  (put-spr 5 #xD0 0 0 0)
  (tms-line 0)
  (check "four colour-0 sprites count toward 4-sprite limit" (tms-pixel 32 0) (pal 4))
  (check "fifth sprite after four colour-0 sprites sets 5S=4" (logand (tms-read-status) #x5F) #x44)

  ;; 2. Fifth-sprite flag gated on frame flag F=0 ([TMS9918A-DM] 2.3.3)
  (tms-read-status)
  ;; Preserve a known sprite index (4) in bits 4..0, then clear 5S and set F=1 via VBlank
  (tms-line 0)
  (check "baseline 5S with F=0 sets 5S and index 4" (logand (tms-read-status) #xDF) #x44)
  ;; Now set sprite 4 off-screen and sprite 5 as the 5th sprite, with F=1 set before scanline
  (put-spr 4 #xC0 0 0 8)
  (put-spr 5 #xFF 40 0 8)
  (put-spr 6 #xD0 0 0 0)
  (tms-vblank) ; F=1, 5S=0, low 5 bits still 4 from prior read
  (tms-line 0)
  (let ((st (tms-read-status)))
    (check "with F=1, fifth sprite does not set 5S" (logand st #xC0) #x80)
    (check "with F=1, fifth sprite keeps previous low 5 bits" (logand st #x1F) 4))
  (check "with F=1, fifth sprite is still not drawn" (tms-pixel 40 0) (pal 4))
  ;; After status read cleared F, the same line latches 5S with index 5
  (tms-line 0)
  (check "after F clears, fifth sprite latches 5S=5" (logand (tms-read-status) #xDF) #x45)

  ;; 3. Bitmap Text: M1=1, M2=0, M3=1 ([TMS9918A-SY] 3.5)
  (tms-reset)
  (wr-reg 0 #x02) ; M3=1
  (wr-reg 1 #x50) ; display on + M1=1
  (wr-reg 2 #x06) ; NT = 1800h (40 bytes/row)
  (wr-reg 4 #x03) ; PT base = 0000h, thirds mask bits 1..0 = 11b (banks 0000h, 0800h, 1000h)
  (wr-reg 5 #x36) ; SAT = 1B00h
  (wr-reg 6 #x07) ; SPG = 3800h
  (wr-reg 7 #xF4) ; ink=white(15), ground=dark blue(4)
  ;; Name 1 at column 0 of row 0 (y=0, third 0), row 8 (y=64, third 1), row 16 (y=128, third 2)
  (wr-vram (+ #x1800 (* 0 40)) '(1))
  (wr-vram (+ #x1800 (* 8 40)) '(1))
  (wr-vram (+ #x1800 (* 16 40)) '(1))
  ;; Distinct patterns for name 1 row 0 in each third:
  ;;   third 0 (#x0008): 100000xx (bit 7 lit: x=8 ink, x=9..10 ground)
  ;;   third 1 (#x0808): 010000xx (bit 6 lit: x=9 ink)
  ;;   third 2 (#x1008): 001000xx (bit 5 lit: x=10 ink)
  (wr-vram #x0008 '(#x80))
  (wr-vram #x0808 '(#x40))
  (wr-vram #x1008 '(#x20))
  ;; Put an opaque red sprite at x=8 on y=0 to verify sprites stay off in Bitmap Text
  (wr-vram #x3800 '(#xFF))
  (put-spr 0 #xFF 8 0 8)
  (put-spr 1 #xD0 0 0 0)
  (render-frame)
  (check "bitmap-text border left" (tms-pixel 0 0) (pal 4))
  (check "bitmap-text third 0 dot 0" (tms-pixel 8 0) (pal 15))
  (check "bitmap-text third 0 dot 1 (no sprite)" (tms-pixel 9 0) (pal 4))
  (check "bitmap-text third 1 dot 0" (tms-pixel 8 64) (pal 4))
  (check "bitmap-text third 1 dot 1" (tms-pixel 9 64) (pal 15))
  (check "bitmap-text third 2 dot 2" (tms-pixel 10 128) (pal 15))
  ;; With R4=01h (mask bit 1 clear), third 2 reads bank 0 instead of bank 2
  (wr-reg 4 #x01)
  (render-frame)
  (check "bitmap-text R4 mask bit 1 clear mirrors bank 0" (tms-pixel 8 128) (pal 15))
  (check "bitmap-text R4 mask bit 1 clear leaves dot 2 ground" (tms-pixel 10 128) (pal 4))

  ;; 4. Bitmap Multicolour: M1=0, M2=1, M3=1 ([TMS9918A-SY] 3.6)
  (tms-reset)
  (wr-reg 0 #x02) ; M3=1
  (wr-reg 1 #x48) ; display on + M2=1
  (wr-reg 2 #x06) ; NT = 1800h (32 bytes/row)
  (wr-reg 4 #x03) ; PT base = 0000h, thirds mask = 11b
  (wr-reg 5 #x36) ; SAT = 1B00h
  (wr-reg 6 #x07) ; SPG = 3800h
  (wr-reg 7 #x04) ; backdrop = 4
  (wr-vram (+ #x1800 (* 0 32)) '(1))
  (wr-vram (+ #x1800 (* 8 32)) '(1))
  (wr-vram (+ #x1800 (* 16 32)) '(1))
  ;; Pattern byte 0 of name 1 in each third: (left 4px, right 4px)
  ;;   third 0: (2, 3), third 1: (6, 7), third 2: (10, 11)
  (wr-vram #x0008 '(#x23))
  (wr-vram #x0808 '(#x67))
  (wr-vram #x1008 '(#xAB))
  ;; Sprite 0: colour 15 (white) at x=16 on y=0 -> sprites ARE active in Bitmap Multicolour
  (wr-vram #x3800 '(#xFF))
  (put-spr 0 #xFF 16 0 15)
  (put-spr 1 #xD0 0 0 0)
  (render-frame)
  (check "bitmap-mc third 0 left" (tms-pixel 0 0) (pal 2))
  (check "bitmap-mc third 0 right" (tms-pixel 4 0) (pal 3))
  (check "bitmap-mc third 1 left" (tms-pixel 0 64) (pal 6))
  (check "bitmap-mc third 1 right" (tms-pixel 4 64) (pal 7))
  (check "bitmap-mc third 2 left" (tms-pixel 0 128) (pal 10))
  (check "bitmap-mc third 2 right" (tms-pixel 4 128) (pal 11))
  (check "bitmap-mc sprites active" (tms-pixel 16 0) (pal 15))

  ;; 5. Mode 1+2 (M1=1, M2=1, M3=0) and Mode 1+2+3 (M1=1, M2=1, M3=1) ([TMS9918A-SY] 3.7)
  (dolist (r0 '(#x00 #x02))
    (tms-reset)
    (wr-reg 0 r0)
    (wr-reg 1 #x58) ; display on + M1=1 + M2=1
    (wr-reg 5 #x36)
    (wr-reg 6 #x07)
    (wr-reg 7 #xE5) ; ink=grey(14), ground=light blue(5)
    ;; Put a sprite at x=12 (backdrop gap) to confirm sprites are off
    (wr-vram #x3800 '(#xFF))
    (put-spr 0 #xFF 12 0 8)
    (put-spr 1 #xD0 0 0 0)
    (tms-line 0)
    (check (format nil "m1+m2 r0=~2,'0X left border" r0) (tms-pixel 7 0) (pal 5))
    (check (format nil "m1+m2 r0=~2,'0X col 0 dot 0 ink" r0) (tms-pixel 8 0) (pal 14))
    (check (format nil "m1+m2 r0=~2,'0X col 0 dot 3 ink" r0) (tms-pixel 11 0) (pal 14))
    (check (format nil "m1+m2 r0=~2,'0X col 0 dot 4 ground (no sprite)" r0) (tms-pixel 12 0) (pal 5))
    (check (format nil "m1+m2 r0=~2,'0X col 0 dot 5 ground" r0) (tms-pixel 13 0) (pal 5))
    (check (format nil "m1+m2 r0=~2,'0X col 1 dot 0 ink" r0) (tms-pixel 14 0) (pal 14))
    (check (format nil "m1+m2 r0=~2,'0X col 39 dot 3 ink" r0) (tms-pixel 245 0) (pal 14))
    (check (format nil "m1+m2 r0=~2,'0X col 39 dot 4 ground" r0) (tms-pixel 246 0) (pal 5))
    (check (format nil "m1+m2 r0=~2,'0X right border" r0) (tms-pixel 248 0) (pal 5))))

(run-tms-rules-tests)
