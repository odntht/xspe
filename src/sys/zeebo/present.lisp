;;;; present.lisp - Zeebo MDP framebuffer scan-out (RGB565 / XRGB8888), hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.zeebo)

(defun zeebo-size ()
  "Packed (width | (height << 16)) for lib picture helpers."
  (+ *mdp-w* (ash *mdp-h* 16)))

(defun mdp-format ()
  "the display controller's format, by the numbers of the frame buffer's description"
  (if (= (logand *mdp-ctrl* 1) 0)
      isa.scanout:+blank+
      (case (ldb (byte 2 1) *mdp-ctrl*)
        (0 isa.scanout:+rgb565+)
        (1 isa.scanout:+xrgb8888+)
        (t isa.scanout:+blank+))))

;; 640 x 480 is the most that the size registers take (hw.lisp); the stride's register counts bytes
(define-fb-picture zeebo
  :size (640 480) :now (*mdp-w* *mdp-h*) :format (mdp-format)
  :stride (ash *mdp-stride* (if (= (mdp-format) isa.scanout:+xrgb8888+) -2 -1))
  :word (i (zb-read32 (wrap 32 (+ *mdp-fb-addr* (* i 4))))))

(declaim (type u32 *mdp-stride-said*))
(defparameter *mdp-stride-said* 0)

(define-picture-hash zeebo-frame-hash (zeebo-size) (x y) (zeebo-pixel x y))

(declaim (notinline zeebo-show))
(defun zeebo-show () nil)

(defun zeebo-present-frame ()
  (setq *frame-presented* 1)
  (when (and (/= (logand *mdp-stride* (if (= (mdp-format) isa.scanout:+xrgb8888+) 3 1)) 0) (= *mdp-stride-said* 0))
    (setq *mdp-stride-said* 1)
    (host-write-string "zeebo: a display stride of ") (host-write-udec *mdp-stride*)
    (host-write-string " bytes is no whole number of pixels: its fraction is left out") (host-newline))
  (zeebo-latch)
  (picture-frame-end *frames* 1 zeebo-show *hash-every* zeebo-frame-hash (zeebo-size))
  nil)
