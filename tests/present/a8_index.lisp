;;;; a8_index.lisp - GPU-free test (present_a8_index_{a610,a830}): a draw's corners are indices, its vertices in the buffer once each.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Two triangles of a quad share two vertex records, and a third triangle starts at a record of its own. What the chip finds:
;;;; the draw's packet with the index buffer, the vertex buffer's size, the indices, and each vertex they name.

(in-package :present-a8-inplace-test)

(defun rd (bo at) (isa.adreno::host-adreno-map-read32 (aref (isa.adreno::kmd-map present::*a8r-k*) bo) at))
(defun bo2 (address) (- address (aref (isa.adreno::kmd-iova present::*a8r-k*) 2)))

(defun last-draw ()
  "the last draw of the open command buffer: its corners, its indices, the vertex buffer's bytes and its x coordinates by corner"
  (let ((at present::*a8r-cmd-base*) (vbuf 0) (bytes 0) (draw nil))
    (loop while (< at present::*a8r-cmd-at*)
          do (let* ((w (rd 0 (* 4 at))) (n (if (= (ash w -28) 4) (logand w 127) (logand w 16383))))
               (if (= (ash w -28) 4)
                   (dotimes (i n)
                     (let ((reg (+ (ldb (byte 18 8) w) i)) (v (rd 0 (* 4 (+ at i 1)))))
                       (cond ((= reg (isa.adreno:adreno-reg "VFD_VERTEX_BUFFER" 0 "BASE")) (setq vbuf (logior (logand vbuf (ash #xFFFFFFFF 32)) v)))
                             ((= reg (+ 1 (isa.adreno:adreno-reg "VFD_VERTEX_BUFFER" 0 "BASE"))) (setq vbuf (logior (logand vbuf #xFFFFFFFF) (ash v 32))))
                             ((= reg (isa.adreno:adreno-reg "VFD_VERTEX_BUFFER" 0 "SIZE")) (setq bytes v)))))
                   (when (= (ldb (byte 7 16) w) #x38)
                     (setq draw (list (loop for i from 1 to n collect (rd 0 (* 4 (+ at i)))) vbuf bytes))))
               (setq at (+ at n 1))))
    (destructuring-bind ((initiator instances corners &optional first lo hi most) vbuf bytes) draw
      (declare (ignore initiator))
      (let* ((indices (loop for i below corners collect (rd 2 (+ (bo2 (logior lo (ash hi 32))) (* 4 i))))) (stride 32))
        (list (list instances corners first most) indices bytes
              (loop for i in indices collect (bits-f32 (rd 2 (+ (bo2 vbuf) (* stride i))))))))))

(defun mesh (gfx &rest triangles)
  "TRIANGLES of vertex records, record R at x R / 16"
  (dotimes (r 16)
    (setf (present::sw-v r 0) (/ r 16.0) (present::sw-v r 1) 0.5 (present::sw-v r 2) 0.5 (present::sw-v r 3) 1.0)
    (dotimes (k 4) (setf (present::sw-v r (+ 4 k)) 1.0)))
  (loop for (a b c) in triangles for i from 0
        do (setf (aref present::*sw-ta* i) a (aref present::*sw-tb* i) b (aref present::*sw-tc* i) c (aref present::*sw-tkind* i) 0))
  (setf present::*sw-ntri* (length triangles) (aref present::*sw-cslot* 0) 0)
  (want "the draw: taken" (present::present-sw-gpu-draw gfx) 1))

(let ((gfx (make-gfx)))
  (begin gfx)
  (mesh gfx '(4 5 6) '(4 6 7) '(9 5 6))
  (want "nine corners over five vertices of 32 bytes" (last-draw)
        '((1 9 0 9) (0 1 2 0 2 3 4 1 2) 160 (0.25 0.3125 0.375 0.25 0.375 0.4375 0.5625 0.3125 0.375)))
  (mesh gfx '(6 5 4))
  (want "the next draw's, in the same command buffer: its own" (last-draw) '((1 3 0 3) (0 1 2) 96 (0.375 0.3125 0.25))))
(done "present_a8_index")
