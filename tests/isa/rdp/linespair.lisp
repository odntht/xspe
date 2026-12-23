;;;; linespair.lisp - loaded after src/sys/n64/rdplines.lisp, in a build whose card has the drawing: what the card refuses is drawn by
;;;; the processor, and the card hears of each halfword that changes, or its own picture of that memory would be an old one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.rdp)

(defvar *told* (make-hash-table) "the halfwords that the card was told of")
(defun pair-written (a) (declare (type u32 a)) (setf (gethash (ash a -1) *told*) t) nil)

(defconstant +colour-at+ #x100000)
(defconstant +z-at+ #x180000)
(defun halves () "the images' halfwords and their hidden bits, 32 rows of 64" (loop for at in (list +colour-at+ +z-at+) append (loop for i below 2048 collect (logior (mem-read 16 (+ at (* 2 i))) (ash (hid (+ (ash at -1) i)) 16)))))

(let ((p sys.n64::*rdp*) (changed 0) (untold 0))
  (dolist (paired '(1 0))
    (clrhash *told*) (setq changed 0 untold 0)
    (rdp-reset p) (setf (rdp-rdram-size p) #x400000 (rdp-pair p) paired)
    (dotimes (i 2048) (mem-write 16 (+ +colour-at+ (* 2 i)) #x1234) (mem-write 16 (+ +z-at+ (* 2 i)) #xFFFC))
    (dolist (w (list (rdp-command set-color-image (format 0) (size 2) (width 63) (addr +colour-at+)) (rdp-command set-z-image (addr +z-at+))
                     (c-scissor 0 0 256 128) (rdp-command set-other-modes (cycle 0) (zupd 1) (zcmp 1) (imread 1) (force 1))
                     (rdp-command set-combine (a0 8) (b0 8) (c0 31) (d0 4) (aa0 7) (ab0 7) (ac0 7) (ad0 4) (a1 8) (b1 8) (c1 31) (d1 4) (aa1 7) (ab1 7) (ac1 7) (ad1 4))))
      (rdp-execute p w))
    (px-init p 0 1)
    ;; a shaded triangle with depth, 40 wide and 24 high, in the command buffer
    (let ((cmd (rdp-cmd p)) (before (halves)))
      (setf (aref cmd 0) (logior (ash #x0D 56) (ash 1 55) (ash 104 32) (ash 56 16) 8) (aref cmd 1) (ash (ash 44 16) 32) (aref cmd 2) (ash (ash 4 16) 32) (aref cmd 3) (ash (ash 44 16) 32))
      (loop for k from 4 below 22 do (setf (aref cmd k) (if (= k 4) #x00C0008000400FF0 0)))
      (draw-triangle p 13)
      (let ((n 0))
        (loop for a in before for b in (halves)
              do (unless (= a b)
                   (incf changed)
                   (unless (gethash (+ (ash (if (< n 2048) +colour-at+ +z-at+) -1) (mod n 2048)) *told*) (incf untold)))
                 (incf n))))
    (format t "~A: ~D halfwords changed, ~D that the card was not told of~%" (if (= paired 1) "the card has the drawing" "it has not") changed untold)))
