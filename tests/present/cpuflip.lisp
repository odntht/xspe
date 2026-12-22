;; A display buffer that the CPU writes, shown by a flip: a change of one word
;; must be seen, wherever it lies. The buffer is 160 x 120 (76800 bytes): a
;; program that draws a little at a time slips through a hash of samples, its
;; picture staying the first one, so a display buffer is hashed whole
;; (rsx-picture-hash, src/isa/rsx/nv406e.lisp). Each line: the pixel of the changed word, the uploads the flip took, and
;; the flips counted as the CPU's frames
;; (rsx-display-check, src/isa/rsx/nv406e.lisp). Lowered with the vulkan
;; resolute (tests/present/gpu.cmake) the pixel is the device's; in ctil --eval
;; (cpufliptrace.lisp) the reference device has none, and the counts say it.
;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ps3.present)

(defconstant +width+ 160)
(defconstant +height+ 120)
(defconstant +buffer+ #xC0000000)       ; display buffer 0, local offset 0, rows 640 bytes apart

(declaim (type rsx *rsx*))
(defvar *rsx* (make-rsx))

(defun shown (label x y)
  "flip buffer 0; the pixel at X, Y, and what the flip took"
  (declare (type (unsigned-byte 32) x y))
  (let* ((r *rsx*) (pc (present-replay-pc)) (uploads (pc-tex-uploads pc)) (frames (rsx-cpu-frames r)))
    (declare (type (unsigned-byte 32) uploads frames))
    (rsx-flip r 0)
    (host-write-string label)
    (host-write-string ": ")
    (host-write-hex (host-vkp-pixel x y) 8)
    (host-write-string ", uploads ")
    (host-write-udec (- (pc-tex-uploads pc) uploads))
    (host-write-string ", CPU frames ")
    (host-write-udec (- (rsx-cpu-frames r) frames))
    (host-newline))
  nil)

(defun plot (x y colour)
  "the CPU writes one pixel, A R G B"
  (declare (type (unsigned-byte 32) x y colour))
  (mem-write 32 (+ +buffer+ (* 640 y) (* 4 x)) colour))

(define-entry main "main" ()
  (let ((r *rsx*))
    (setf (aref (rsx-display-width r) 0) +width+ (aref (rsx-display-height r) 0) +height+
          (aref (rsx-display-pitch r) 0) 640 (rsx-display-count r) 1)
    (when (/= (present-open +width+ +height+ 2) 0)
      (host-write-string "SKIP: no Vulkan device") (host-newline)
      (return-from main nil))
    (dotimes (i (* +width+ +height+)) (mem-write 32 (+ +buffer+ (* 4 i)) #xFF102030))
    (shown "the first picture" 0 8)
    (shown "the same" 0 8)
    (plot 0 8 #xFFAABBCC)                                      ; byte 5120, #x400 past a 4 KiB step
    (shown "one word between two samples" 0 8)
    (plot 32 6 #xFF445566)                                     ; byte 3968, before a 4 KiB step
    (shown "one word before a sample" 32 6)
    (plot 64 6 #xFF445566)                                     ; byte 4096, in a sample
    (shown "one word in a sample" 64 6)
    (plot 159 119 #xFF778899)                                  ; the last word, byte 76796
    (shown "the last word" 159 119)
    (shown "the same" 159 119)
    ;; row 20 starts at byte 12800, a step of the hash's four lanes: pixels 0 and 1 are its first, 2 and 3 its second
    (plot 0 20 #xFF112244) (plot 2 20 #xFF112244)
    (shown "the same change in two lanes" 2 20)
    (plot 0 20 #xFF0000FF)
    (shown "one of them again" 0 20)
    (plot 0 20 #xFF112244) (plot 2 20 #xFF0000FF)
    (shown "two words that change places" 2 20)
    (plot 0 24 #xFF336699) (rsx-display-wrote r (+ +buffer+ (* 640 24)) 4)     ; as a copy of the RSX's does
    (shown "one word, by a copy" 0 24)
    ;; counted as the CPU's though nothing changed: the flip before, an RSX write's, kept no hash to compare with
    (shown "the same" 0 24)
    (host-vkp-dump "present.ppm")
    (present-close)))
