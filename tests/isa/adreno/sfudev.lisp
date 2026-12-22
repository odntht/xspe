;;;; sfudev.lisp - the slow function unit's instructions and the half registers' as the back end makes them, on a device, against core's functions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Not a ctest (no device here): built as grvfsdev is (src/isa/adreno/README.md, "grv on the Adreno") and run on the phone.
;;;; A triangle over a 64x64 RGBA32 uint target; its varying's x and y go from 0 to 4. Each kind is drawn alone, its operand
;;;; x (and y), and each pixel compared with core's function of the operand read back: within a relative 2^-10, or an
;;;; absolute one near 0. A line a kind, "sfudev: PASS" when all are right.

(in-package :present)

(defvar *sfd* (isa.adreno::make-kmd))
(declaim (type isa.adreno::kmd *sfd*) (type u32 *sfd-n* *sfd-fails*))
(defparameter *sfd-n* 0)
(defparameter *sfd-fails* 0)
(defconstant +sfd-kinds+ 15)

(defun sfd-node (kind a b)
  (declare (type u32 kind a b))
  (case kind
    (0 (isel::grv "frcp" a)) (1 (isel::grv "frsq" a)) (2 (isel::grv "fsqrt" a)) (3 (isel::grv "flg2" a)) (4 (isel::grv "fex2" a))
    (5 (isel::grv "fsin" a)) (6 (isel::grv "fcos" a)) (7 (isel::grv "fpow" a b)) (8 (isel::grv "fdiv" a b))
    ;; by way of a half register: a float of 16 bits and back, its bits, those bits' float, and three at once
    (10 (isel::grv "fquant16" a)) (11 (isel::grv "f2h" a)) (12 (isel::grv "h2f" (isel::grv "f2h" b)))
    (13 (isel::grv "fadd" (isel::grv "fquant16" a) (isel::grv "fquant16" b)))
    (14 (isel::grv "fmul" (isel::grv "fquant16" (isel::grv "fadd" a b)) (isel::grv "fadd" (isel::grv "fquant16" a) (isel::grv "fquant16" b))))
    ;; a clamp to 0 .. 1 after a power, as a brightness curve has it
    (t (isel::grv "fmin2" (isel::grv "fmax2" (isel::grv "fpow" a (isel::grv "const" :imm #x3EE8BA2F)) (isel::grv "const" :imm 0))
                  (isel::grv "const" :imm #x3F800000)))))

(defun sfd-quant (a) (declare (type u32 a)) (fcvt :f32 :f16 :rne (fcvt :f16 :f32 :rne a)))

(defun sfd-want (kind a b)
  (declare (type u32 kind a b))
  (case kind
    (0 (fdiv :f32 :rne #x3F800000 a)) (1 (fdiv :f32 :rne #x3F800000 (fsqrt :f32 :rne a))) (2 (fsqrt :f32 :rne a)) (3 (flog2 :f32 a))
    (4 (fexp2 :f32 a)) (5 (fsin :f32 a)) (6 (fcos :f32 a)) (7 (fexp2 :f32 (fmul :f32 :rne b (flog2 :f32 a)))) (8 (fdiv :f32 :rne a b))
    (10 (sfd-quant a)) (11 (fcvt :f16 :f32 :rne a)) (12 (sfd-quant b)) (13 (fadd :f32 :rne (sfd-quant a) (sfd-quant b)))
    (14 (fmul :f32 :rne (sfd-quant (fadd :f32 :rne a b)) (fadd :f32 :rne (sfd-quant a) (sfd-quant b))))
    (t (let ((p (fexp2 :f32 (fmul :f32 :rne #x3EE8BA2F (flog2 :f32 a)))))
         (declare (type u32 p))
         (if (= (flt :f32 #x3F800000 p) 1) #x3F800000 p)))))

(defun sfd-name (kind)
  (declare (type u32 kind))
  (host-write-string (case kind (0 "frcp") (1 "frsq") (2 "fsqrt") (3 "flg2") (4 "fex2") (5 "fsin") (6 "fcos") (7 "fpow") (8 "fdiv") (10 "fquant16") (11 "f2h") (12 "h2f of f2h")
                           (13 "two of fquant16, added") (14 "three of fquant16") (t "a power, clamped")))
  nil)

(defun sfd-draw ()
  "the fragment program in *AD-CODE* over the target -> 1 when it ran"
  (let* ((k *sfd*) (pm (aref (isa.adreno::kmd-map k) 1)) (iova (isa.adreno::kmd-iova k)) (scratch (+ (aref iova 0) 16320)))
    (declare (type u32 pm) (type u64 scratch))
    (dotimes (i (+ *sfd-n* 64))
      (let ((w (if (< i *sfd-n*) (aref isel::*ad-code* i) 0)))
        (declare (type u64 w))
        (isa.adreno::host-adreno-map-write32 pm (+ 4096 (* 8 i)) (ldb (byte 32 0) w))
        (isa.adreno::host-adreno-map-write32 pm (+ 4096 (* 8 i) 4) (ldb (byte 32 32) w))))
    (let* ((at (adreno-present-init k scratch))
           (end (if (= at 0) 0
                    (isa.adreno::adreno-draw k at scratch (aref iova 3) 1024 64 64 (aref iova 2) 3 1
                                             (aref iova 1) isa.adreno::+drp-instructions+ (+ (aref iova 1) 4096) (+ *sfd-n* 64)
                                             isel::*ad-footprint* (max 2 (+ isel::*ad-stack* 1)) 0 isel::+ad-fs-out+
                                             isa.adreno::*adr-no-consts* 0 1 0 isa.adreno::*adr-no-st*))))
      (declare (type u32 at end))
      (if (and (/= end 0) (= (isa.adreno::kmd-submit k 0 end) 1) (= (isa.adreno::kmd-wait k 2000) 1)) 1 0))))

(defun sfd-near (got want)
  (declare (type u32 got want))
  (let* ((g (bits-f32 got)) (w (bits-f32 want)) (d (- g w)) (e (+ (* 0.0009765625 (if (< w 0.0) (- w) w)) 0.0009765625)))
    (declare (type single-float g w d e))
    (if (or (= got want) (and (< d e) (> d (- e)))) 1 0)))

(define-entry main "main" ()
  (let ((k *sfd*))
    (if (not (and (= (isa.adreno::kmd-open-kgsl k) 1) (= (isa.adreno::kmd-check-chip k) 1)
                  (= (isa.adreno::kmd-context k) 1) (= (isa.adreno::kmd-alloc k 16384) 0)
                  (= (isa.adreno::kmd-alloc k 65536) 1) (= (isa.adreno::kmd-alloc k 4096) 2) (= (isa.adreno::kmd-alloc k 65536) 3)))
        (progn (host-write-string "sfudev: no device") (host-newline))
        (let ((vm (aref (isa.adreno::kmd-map k) 2)) (tm (aref (isa.adreno::kmd-map k) 3)))
          (declare (type u32 vm tm))
          (isa.adreno::drp-write (aref (isa.adreno::kmd-map k) 1) 0 (isa.adreno::drp-vs))
          (dotimes (v 3)
            (let ((x (if (= v 1) 3.0 -1.0)) (y (if (= v 2) 3.0 -1.0)))
              (declare (type single-float x y))
              (dotimes (c 8)
                (isa.adreno::host-adreno-map-write32
                 vm (+ (* 32 v) (* 4 c)) (f32-bits (case c (0 x) (1 y) (2 0.0) (4 (* 2.0 (+ x 1.0))) (5 (* 2.0 (+ y 1.0))) (6 0.0) (t 1.0)))))))
          (dotimes (kind +sfd-kinds+)
            (isel::grv-reset)
            (let* ((s (isel::grv "state0" :imm 0)) (a (isel::grv "input" :imm 0)) (b (isel::grv "input" :imm 1)) (r (sfd-node kind a b)) (bad 0) (first 0))
              (declare (type u32 s a b r bad first))
              (setq s (isel::grv "output" s r :imm 0) s (isel::grv "output" s a :imm 1) s (isel::grv "output" s b :imm 2)
                    s (isel::grv "output" s r :imm 3))
              (isel::grv-root s)
              (setq *sfd-n* (isel::grvadreno-compile-fs))
              (host-write-string "sfudev: ") (sfd-name kind)
              (cond ((= *sfd-n* 0) (host-write-string " refused, why ") (host-write-udec isel::*grvadreno-why*) (setq *sfd-fails* (+ *sfd-fails* 1)))
                    ((= (sfd-draw) 0) (host-write-string " did not run") (setq *sfd-fails* (+ *sfd-fails* 1)))
                    (t
                     (dotimes (i 4096)
                       (let ((x (isa.adreno::host-adreno-map-read32 tm (+ (* 16 i) 4))) (y (isa.adreno::host-adreno-map-read32 tm (+ (* 16 i) 8))))
                         (declare (type u32 x y))
                         (when (= (sfd-near (isa.adreno::host-adreno-map-read32 tm (* 16 i)) (sfd-want kind x y)) 0)
                           (when (= bad 0) (setq first i))
                           (setq bad (+ bad 1)))))
                     (host-write-string ", ") (host-write-udec *sfd-n*) (host-write-string " instructions: ")
                     (if (= bad 0) (host-write-string "right")
                         (let* ((x (isa.adreno::host-adreno-map-read32 tm (+ (* 16 first) 4))) (y (isa.adreno::host-adreno-map-read32 tm (+ (* 16 first) 8))))
                           (declare (type u32 x y))
                           (setq *sfd-fails* (+ *sfd-fails* 1))
                           (host-write-udec bad) (host-write-string " pixels WRONG: of ") (host-write-hex x 8) (host-write-string ", ")
                           (host-write-hex y 8) (host-write-string " reads ") (host-write-hex (isa.adreno::host-adreno-map-read32 tm (* 16 first)) 8)
                           (host-write-string ", not ") (host-write-hex (sfd-want kind x y) 8)))))
              (host-newline)))
          (host-write-string (if (= *sfd-fails* 0) "sfudev: PASS" "sfudev: FAIL")) (host-newline)))))

#-ctil (main)
