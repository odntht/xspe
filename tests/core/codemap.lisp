;;;; codemap.lisp - what a line of code costs by unit and working set (src/core/cost/codemap.lisp)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :core)

(defun say-prices (unit)
  (format t "~(~A~):~%" unit)
  (dolist (k '(16 32 33 256 512 513 1024 65536 524288))
    (multiple-value-bind (line why) (code-line-price unit (* k 1024))
      (format t "  ~6D KiB from ~(~A~): " k (or (first (code-level unit (* k 1024))) "nowhere"))
      (if line
          (format t "~A a line, ~A a byte~%" line (code-byte-price unit (* k 1024)))
          (format t "no price, ~(~S~)~%" why)))))

;; a host as the build finds it, whose rates nobody has measured; and one with made-up rates: 64 bytes at 16 and 8 a cycle
(defcodemap host-found :levels ((:l1 :size 32768 :line 64) (:l2 :size 1048576 :line 64) (:memory :line 64))
  :ahead t :source "a test")
(defcodemap host-rated :levels ((:l1 :size 32768 :line 64) (:l2 :size 1048576 :line 64 :rate 16) (:memory :line 64 :rate 8))
  :ahead t :source "a test")
(mapc #'say-prices '(cell-ppu cell-spu host-found host-rated))

(dolist (x '((nil nil "s") (nil ((:l1 :size 1 :line 1)) nil)
             (nil ((:l1 :size 32768 :line 64) (:l2 :size 32768 :line 64)) "s")
             (cell-ppu ((:l1 :size :l9-size :line :cache-line)) "s")
             (nil ((:l1 :size 1024 :line 64 :ways 8)) "s")
             (nil ((:l1 :line 64) (:l2 :size 32768 :line 64)) "s")
             (nil ((:l1 :size 64 :line 64 :limit t) (:l2 :size 32768 :line 64)) "s")
             (nil ((:l1 :line 64 :limit t)) "s")))
  (format t "~(~S~): ~A~%" (second x) (nth-value 1 (apply #'code-map-read x))))
;; a unit without a map stops the build
(code-line-price 'cell-gpu 1)
