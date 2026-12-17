;;;; picaspv.lisp - PICA200 programs -> grv -> SPIR-V: every lane-mapped op against PICA semantics (isel_picaspv).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each PICA instruction with a PICA-LANE-MAP is assembled into a minimal
;;;; shader, lowered to a grv graph (src/isel/guest-pica.lisp), verified via
;;;; GRVRUN against the instruction's PICA lane body across 60 samples, and
;;;; compiled to a Vertex SPIR-V module via GRVSPV-COMPILE-VS.

(in-package :isel)

(defparameter *specials*
  (list #x00000000 #x80000000 #x3F800000 #xBF800000 #x7F800000 #xFF800000 #x7FC00000 #x00000001 #x80400000
        #x3F000000 #x40490FDB #xC2C80000 #x4B000001 #x3EAAAAAB))

(defun sample (k kind)
  (cond ((eq kind :u32) (if (< k 6) (nth k '(0 1 #xFFFFFFFF #x80000000 31 32)) (rnd 32)))
        ((< k (length *specials*)) (nth k *specials*))
        (t (logior (ash (rnd 1) 31) (ash (+ 110 (rnd 4)) 23) (rnd 23)))))

(defun nan-p (a) (and (= (ldb (byte 8 23) a) 255) (/= (ldb (byte 23 0) a) 0)))
(defun close-p (a b inexact)
  (or (= a b) (and (nan-p a) (nan-p b))
      (and inexact (not (nan-p a)) (not (nan-p b))
           (let ((x (bits-f32 a)) (y (bits-f32 b)))
             (and (< (abs x) 1e30) (<= (abs (- x y)) (* (expt 2.0 -20) (max (abs x) (abs y)))))))))

(let ((cpu (isa.pica:make-pica))
      (frame (make-array +gf-size+ :element-type 'u32 :initial-element 0))
      (banks (make-array 4096 :element-type 'u32 :initial-element 0))
      (ops 0) (checked 0) (failed nil))
  (setf (aref frame +gf-ctl+) #xFF (aref frame (+ +gf-ctl+ 1)) #xFF)
  (dolist (insn (isa-insn-list 'isa.pica::pica))
    (multiple-value-bind (params body) (pica-lane-map insn)
      (when params
        (incf ops)
        (isa.pica:pica-reset cpu)
        (let* ((fnames (mapcar (lambda (f) (symbol-name (first f))) (insn-fields insn)))
               (args (list :dest 0 :desc 0)))
          (when (member "ADDR" fnames :test #'string=) (setq args (append args '(:addr 0))))
          (when (member "SRC1" fnames :test #'string=) (setq args (append args '(:src1 0))))
          (when (member "SRC2" fnames :test #'string=) (setq args (append args '(:src2 1))))
          (when (member "SRC3" fnames :test #'string=) (setq args (append args '(:src3 2))))
          (setf (aref (isa.pica:pica-code cpu) 0) (apply #'isa.pica:pica-assemble (insn-name insn) args)
                (aref (isa.pica:pica-code cpu) 1) (isa.pica:pica-assemble 'isa.pica::end)
                (aref (isa.pica:pica-opdesc cpu) 0) (isa.pica:pica-opdesc-word)))
        (unless (= (pica-grv-translate cpu 0 0 255) 1)
          (error "~A: pica-grv-translate failed: why ~D at ~D" (insn-name insn) *pg-why* *pg-fail-pc*))
        (when (= (grvspv-compile-vs) 0)
          (error "~A: grvspv-compile-vs failed: why ~D kind ~D" (insn-name insn) *grvspv-why* *grvspv-why-kind*))
        (grv-dead)
        (let ((inexact (member (symbol-name (insn-name insn)) '("EX2" "LG2" "RCP" "RSQ") :test #'string=)))
          (dotimes (s 60)
            (let* ((vals (loop for i below (length params)
                               collect (sample (if (< s 14) (mod (+ s (* 5 i)) 14) (+ 14 s)) :f32)))
                   (want (eval `(let ,(mapcar #'list params vals) (declare (ignorable ,@params)) ,body))))
              (loop for v in vals for r from 0 do (setf (aref frame (+ +gf-in+ (* r 4 8))) v))
              (unless (= (grvrun frame banks) 0)
                (error "~A: grvrun failed: why ~D" (insn-name insn) *grvrun-why*))
              (let ((got (aref frame +gf-out+)))
                (incf checked)
                (unless (close-p (ldb (byte 32 0) want) (ldb (byte 32 0) got) inexact)
                  (pushnew (list (insn-name insn) vals want got) failed :key #'first)))))))))
  (format t "ops: ~D, ~D samples, each against the PICA semantics~@[; differ: ~S~]~%" ops checked failed)
  (when failed (error "FAILED")))
