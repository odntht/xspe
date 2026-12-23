;;;; ps1rules.lisp - the PS1's primitives by the graphics chip from their rules (src/isa/psxgpu/prim.lisp, pixel.lisp), against the reference.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; On a host that runs without a card (loaded before this). Random commands go to one GPU: raster.lisp draws them into its
;;;; VRAM, and DEFINE-PIXEL-DRAWS (src/present/pixeldraws.lisp) into the host's copy. After each the corner that is drawn
;;;; into has to be the same. Textures and CLUTs lie elsewhere at first, so no primitive reads what it draws; then some have
;;;; their page where they draw. Those are the processor's (PX-REACH), and the corner has to be the same as well.
;;;;
;;;; The test counts which rules the primitives that drew something had, each instruction and each setting of its switches, and
;;;; fails where one of them was never there: random numbers that make no texture would find no fault in one.

(defpackage :ps1-rules-test (:use :cl :core :isa.psxgpu :present))

(in-package :ps1-rules-test)

(defvar *seed* 5)
(defun below (n)
  "a random number below N, of 32 bits at most: a command has 29 random ones"
  (flet ((half () (setq *seed* (logand (+ (* *seed* 1103515245) 12345) #x7FFFFFFF)) (logand (ash *seed* -12) #xFFFF)))
    (mod (logior (ash (half) 16) (half)) n)))
(defun send (x y w h)
  (let ((at (present-raster-upload-begin w h)) (o 0))
    (dotimes (j h) (dotimes (i w) (present-raster-put16 (+ at o) (vram-ref *drawn-on* (+ x i) (+ y j))) (incf o 2)))
    (present-raster-upload x y w h at)))
(defun isa.psxgpu::gpu-written (gpu x y w h) (declare (ignore gpu)) (when (and (> w 0) (> h 0)) (send x y w h)))
(defun put (w) (gp0-write *drawn-on* w))
(defun xy (x y) (logior (wrap 11 x) (ash (wrap 11 y) 16)))
(defun differ ()
  (unless (= (present-raster-read 0 0 64 48) 0) (error "the host's memory was not read"))
  (let ((n 0)) (dotimes (j 48) (dotimes (i 64) (unless (= (present-raster-get (* 2 (+ (* j 64) i)) 2) (vram-ref *drawn-on* i j)) (incf n)))) n))

(defvar *own* nil "true: the texture pages are where the primitives are drawn")
(defun vertex () (xy (- (below 90) 12) (- (below 70) 10)))
(defun environment ()
  (put (logior #xE1000000 (logand (below 2048) (if *own* #x7E0 #x7FF)) (if *own* 0 16)))                                      ; the page in VRAM's lower half
  (put (logior #xE2000000 (if (= (below 2) 0) 0 (below 1048576))))
  (put (logior #xE3000000 (below 12) (ash (below 8) 10))) (put (logior #xE4000000 (+ 44 (below 20)) (ash (+ 36 (below 12)) 10)))
  (put (logior #xE6000000 (below 4))))
(defun clut () (ash (logior (below 64) (ash (+ 256 (below 256)) 6)) 16))
(defun primitive ()
  "a random polygon, rectangle or line -> its class"
  (let* ((class (+ 1 (below 3))) (c (logior (ash class 29) (below #x20000000))) (page (ash (if *own* (logand (below 512) #x1E0) (logior (below 512) 16)) 16)))
    (case class
      (1 (let ((iip (ldb (byte 1 28) c)) (tme (ldb (byte 1 26) c)) (n (+ 3 (ldb (byte 1 27) c))))
           (put c)
           (dotimes (i n)
             (when (and (> i 0) (= iip 1)) (put (below #x1000000)))
             (put (vertex))
             (when (= tme 1) (put (logior (below 65536) (case i (0 (clut)) (1 page) (t 0))))))))
      (2 (let ((c (logand c (lognot #x08000000))))
           (put c) (put (vertex)) (when (logbitp 28 c) (put (below #x1000000))) (put (vertex))))
      (t (put c) (put (vertex)) (when (logbitp 26 c) (put (logior (below 65536) (clut))))
         (when (= (ldb (byte 2 27) c) 0) (put (logior (below 50) (ash (below 40) 16))))))
    class))

(defvar *reached* nil "((rule or (rule setting)) . primitives that had it and drew something)")
(defparameter *wanted*
  (append (mapcar #'insn-name (isa-insn-list 'isa.psxgpu::px))
          (loop for (name . settings) in '((isa.psxgpu::blend 0 1 2 3) (isa.psxgpu::dither 0 1) (isa.psxgpu::mask-test 0 1) (isa.psxgpu::mask-set 0 1))
                append (loop for s in settings collect (list name s)))))
(defun reach ()
  "the rules of the primitive that was just drawn"
  (dotimes (k (isa.psxgpu::pixel-steps *drawn-on*))
    (let* ((w (aref (isa.psxgpu::pixel-program *drawn-on*) k)) (name (insn-name (nth (core::psxgpu-px-nodes-kind w) (isa-insn-list 'isa.psxgpu::px)))))
      (dolist (what (cons name (case name (isa.psxgpu::blend (list (list name (ldb (byte 2 5) w)))) (isa.psxgpu::dither (list (list name (ldb (byte 1 9) w))))
                                 (isa.psxgpu::mask-test (list (list name (ldb (byte 1 12) w)))) (isa.psxgpu::mask-set (list (list name (ldb (byte 1 11) w)))))))
        (let ((e (assoc what *reached* :test #'equal))) (if e (incf (cdr e)) (push (cons what 1) *reached*)))))))

(present-open 64 32 2)
(unless (= (present-raster-memory 1024 512 16) 0) (error "no memory"))
(gpu-reset *drawn-on*)
(dotimes (i 524288) (setf (aref (gpu-vram *drawn-on*) i) (if (= (below 5) 0) 0 (below 65536))))
(send 0 0 1024 512)
(let ((wrong 0) (seen (list 0 0 0)))
  (dotimes (n *primitives*)
    (when (= (mod n 4) 0) (environment))
    (let ((before (gpu-pixels *drawn-on*))) (incf (nth (- (primitive) 1) seen)) (when (> (gpu-pixels *drawn-on*) before) (reach)))
    (let ((d (differ))) (when (> d 0) (incf wrong) (when (< wrong 6) (format t "primitive ~D, ~8,'0X: ~D pixels differ~%" n *drawn-command* d)) (send 0 0 64 48))))
  (when (> isa.psxgpu::*px-card-met* 0) (error "a primitive was taken for one that reads what it draws"))
  (setq *own* t)
  (dotimes (n 60)
    (when (= (mod n 4) 0) (environment))
    (primitive)
    (let ((d (differ))) (when (> d 0) (incf wrong) (format t "with its own texture, ~8,'0X: ~D pixels differ~%" *drawn-command* d) (send 0 0 64 48))))
  (format t "60 more with their texture where they draw: ~D were left to the processor for that~%" isa.psxgpu::*px-card-met*)
  (when (= isa.psxgpu::*px-card-met* 0) (error "none of them met what it reads"))
  ;; a half-transparent quad whose first triangle alone lies on its texture's page: the rows that the processor sends for that
  ;; one have the second in them already, and it would be blended twice
  (put #xE2000000) (put #xE3000000) (put (logior #xE4000000 200 (ash 100 10))) (put #xE6000000)
  (let ((left *left*) (drawn *drawn*))
    (put #x2E808080)
    (loop for (x y more) in `((80 4 ,(clut)) (50 4 ,(ash #x21 16)) (50 40 0) (10 20 0)) do (put (xy x y)) (put (logior (below 65536) more)))
    (let ((d (differ))) (when (> d 0) (incf wrong) (send 0 0 128 48))
      (format t "a quad whose first triangle meets its texture: ~D parts drawn, ~D left, ~D pixels differ~%" (- *drawn* drawn) (- *left* left) d)))
  (format t "~D polygons, ~D rectangles, ~D lines: ~D of them wrong~%" (first seen) (third seen) (second seen) wrong)
  (format t "their parts: ~D drawn, ~D that cover nothing, ~D left to the processor; ~D programs~%" *drawn* *nothing* *left* isa.psxgpu::*px-card-made*))
(let ((never (remove-if (lambda (w) (assoc w *reached* :test #'equal)) *wanted*)))
  (format t "~D rules and settings of them, the rarest in ~D primitives; never there: ~A~%" (length *wanted*)
          (loop for w in *wanted* minimize (or (cdr (assoc w *reached* :test #'equal)) 0)) (or never "none"))
  (when never (error "the primitives reached not all of the rules")))
(present-close)
