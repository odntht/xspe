;;;; celltiles.lisp - the tiles of the Cell's two vector hosts against their own executors (isel_celltiles).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every tile of :spu-vec and of :vmx (src/isel/cellvec.lisp) is run as the instruction it names, by SPU-EXECUTE or
;;;; PPU-EXECUTE, on edge values and random ones: the register it writes is the tile's body on the same operands, bit
;;;; for bit, and each lane view of the tile gives each lane of it. A tile, or a view, changed by hand is told apart.

(in-package :isel)

(defvar *st-seed* 20261222)
(defun st-rand (n)
  (setq *st-seed* (ldb (byte 64 0) (+ (* *st-seed* 6364136223846793005) 1442695040888963407)))
  (mod (ash *st-seed* -33) n))
(defparameter *st-edges* '(0 1 2 15 16 31 32 #xFFFF #x7FFF #x8000 #x8001 #xFF80 #x10000 #x7FFFFFFF #x80000000 #xFFFFFFFF #xFFFF8000
                           #x7FFF8000 #x80007FFF #x3F800000 #xBF800000 #x007FFFFF #x00800000 #x7F800000 #x7FC00000 #x04050607))
(defun st-value ()
  "a register: its words edges, small counts or random bits"
  (let ((v 0))
    (dotimes (i 4 v)
      (setq v (logior (ash v 32) (case (st-rand 4)
                                   ((0 1) (nth (st-rand (length *st-edges*)) *st-edges*))
                                   (2 (* (st-rand 40) (if (= (st-rand 2) 0) 1 #x01010101)))
                                   (t (logior (ash (st-rand 65536) 16) (st-rand 65536)))))))))

(defun st-target (insn)
  "the field that names the register INSN writes"
  (let ((places (mapcar #'car (guest-writes insn (guest-assumptions insn)))))
    (or (second (find :reg places :key #'car)) (third (second (find :place places :key #'car))) (error "~A writes no register: ~S" (insn-name insn) places))))

(defun st-host (isa)
  "a processor of ISA: ISA, its registers of 128 bits and its executor"
  (if (eq isa 'isa.spu::spu)
      (let ((cpu (isa.spu::make-spu)))
        (list isa (isa.spu::spu-gpr cpu) (lambda (word) (setf (isa.spu::spu-fpscr cpu) 0) (isa.spu::spu-execute cpu word))))
      (let ((cpu (isa.ppc::make-ppu)))
        (list isa (isa.ppc::ppu-vr cpu)
              (lambda (word) (isa.ppc::ppu-execute cpu word)
                (unless (= 0 (isa.ppc::ppu-exc cpu)) (error "~X raised ~A" word (isa.ppc::ppu-exc cpu))))))))

(defun st-run (host insn target params okinds args)
  "the register INSN writes, its operands in registers 10 up, the others' values in every other register"
  (destructuring-bind (isa file execute) host
    (let ((regs nil) (fields nil))
      (dotimes (i (length file)) (setf (aref file i) (st-value)))
      (loop for p in params for k in okinds for a in args for n from 10
            do (if (eq k :v128) (progn (push (cons p n) regs) (setf (aref file n) a)) (push (cons p a) fields)))
      (let ((rt (or (cdr (assoc target regs)) 9)))
        (funcall execute (apply #'isa-encode isa (insn-name insn)
                                (loop for (f . v) in (append regs fields (unless (assoc target regs) (list (cons target rt))))
                                      append (list (intern (symbol-name f) :keyword) v))))
        (aref file rt)))))

(defun st-wrong (host tl rounds)
  "how many of ROUNDS runs of tile TL its body gives another register for, and how many lanes its views give wrong"
  (let* ((insn (find-insn (first host) (getf tl :insn))) (target (st-target insn))
         (params (getf tl :params)) (okinds (getf tl :okinds)) (whole 0) (lanes 0)
         (fn (eval `(lambda ,params (declare (ignorable ,@params)) (wrap 128 ,(getf tl :body)))))
         (views (loop for (w ps body ks) in (getf tl :lanes)
                      collect (list w (eval `(lambda ,ps (declare (ignorable ,@ps)) (wrap ,w ,body))) ps ks))))
    (dotimes (r rounds (values whole lanes))
      (let* ((args (mapcar (lambda (k) (if (eq k :v128) (st-value) (st-rand (ash 1 (second k))))) okinds))
             (got (st-run host insn target params okinds args)))
        (unless (= got (apply fn args)) (incf whole))
        (loop for (w f ps ks) in views
              do (dotimes (k (floor 128 w))
                   (unless (= (ldb (byte w (* w k)) got)
                              (apply f (loop for p in ps for o in ks
                                             collect (let ((a (nth (position p params) args)))
                                                       (if (lane-kind-width o) (ldb (byte w (* w k)) a) a)))))
                     (incf lanes))))))))

(defun st-judge (isa tiles)
  (let ((host (st-host isa)) (tiles (remove :word tiles :key (lambda (x) (getf x :op)))) (views 0) (*print-pretty* nil))
    (dolist (tl tiles)
      (incf views (length (getf tl :lanes)))
      (multiple-value-bind (whole lanes) (st-wrong host tl 24)
        (unless (= 0 whole lanes) (format t "~(~A~): ~D of 24 runs and ~D lanes of its views wrong~%" (getf tl :op) whole lanes))))
    (format t "~(~A~): ~D tiles and ~D lane views, 24 runs each~%" isa (length tiles) views)))
(st-judge 'isa.spu::spu (spu-vec-tiles))
(st-judge 'isa.ppc::ppu (vmx-vec-tiles))

;; one operation of a body, then of a view, another
(flet ((told (what isa tl) (multiple-value-bind (whole lanes) (st-wrong (st-host isa) tl 24)
                             (format t "~A: ~:[not found~;found~]~%" what (< 0 (+ whole lanes)))))
       (tile (op tiles) (find op tiles :key (lambda (x) (getf x :op)))))
  (let ((ah (tile 'isa.spu::ah (spu-vec-tiles))) (mpy (tile 'isa.spu::mpyhh (spu-vec-tiles))) (add (tile 'isa.ppc::vadduhm (vmx-vec-tiles))))
    (told "AH that subtracts" 'isa.spu::spu (list* :body (subst '- '+ (getf ah :body)) ah))
    (told "a lane view of MPYHH that reads the low half" 'isa.spu::spu
          (list* :lanes (subst '(bit-field isa.spu::ra 0 16) '(bit-field isa.spu::ra 16 16) (getf mpy :lanes) :test #'equal) mpy))
    (told "VADDUHM that subtracts" 'isa.ppc::ppu (list* :body (subst '- '+ (getf add :body)) add))))
