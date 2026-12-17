;;;; pvtgpu.lisp - differential GPU tests: PICA programs through the interpreter and through SPIR-V (isel_picaspvt_gpu).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Programs of our own, each translated via src/isel/guest-pica.lisp +
;;;; src/isel/grvspv.lisp in harness mode (a compute shader on a storage
;;;; buffer) and run on the interpreter (src/isa/pica, PICA-RUN) for 64
;;;; invocations: v0-v15 in slots 0-15, what the interpreter leaves in o0-o15
;;;; and r0-r15 in slots 32-63. tests/isel/gpurun.c (rsxgpu.cmake's runner)
;;;; runs the modules on the device and compares. The same file writes the
;;;; compute and vertex modules for spirv-val (isel_picaspvt_val, usseval.cmake).

(in-package :isel)

;; *SEED* is tile.lisp's (isel, loaded first: a DEFVAR here never set it), so these samples continue its sequence
;; RND is tile.lisp's
(defun rfloat (lo hi) (+ lo (/ (float (mod (rnd 16) (round (* 64 (- hi lo))))) 64.0)))

(defconstant +n+ 64)
(setq *grv-group-log2* 6)
(defvar *cpu* (isa.pica:make-pica))
(defvar *cases* nil)
(defconstant +inf+ #x7F800000)

(defun write-words (name ext words)
  (file-out-words (format nil "~A.~A" name ext) words))

(defun pa (name &rest fields) (apply #'isa.pica:pica-assemble (intern (symbol-name name) :isa.pica) fields))
(defun desc (&rest keys) (apply #'isa.pica:pica-opdesc-word keys))

;; the operand descriptors every case loads
(defparameter *descs*
  (list (desc)                                                       ; 0: all, as they are
        (desc :src1 "wzyx" :neg1 1 :src2 "yxwz")                     ; 1: swizzled, src1 negated
        (desc :mask "xz" :src1 "xxyy" :src2 "zwzw" :neg2 1)          ; 2: x and z written
        (desc :src3 "yzwx" :neg3 1)                                  ; 3: src3 swizzled, negated
        (desc :mask "xy")))                                          ; 4: x and y (MOVA)

(defun load-unit (words bools ints)
  (isa.pica:pica-reset *cpu*)
  (loop for w in words for i from 0 do (setf (aref (isa.pica:pica-code *cpu*) i) w))
  (loop for d in *descs* for i from 0 do (setf (aref (isa.pica:pica-opdesc *cpu*) i) d))
  (setq *seed* (+ *seed* 7))
  (dotimes (i 384) (setf (aref (isa.pica:pica-unif *cpu*) i) (f32-bits (rfloat -4.0 4.0))))
  (setf (isa.pica:pica-bools *cpu*) bools)
  (loop for (cx cy cz) in ints for i from 0
        do (setf (aref (isa.pica:pica-ints *cpu*) i) (logior cx (ash cy 8) (ash cz 16)))))

(defun run-case (name words bools ints inputs)
  "translate WORDS from word 0 in the harness, run them on the interpreter for each of INPUTS (64 lists of
   64 words: v0-v15), write the case"
  (load-unit words bools ints)
  (when (= (pica-grv-translate *cpu* 0 1 255) 0)
    (error "~A: pica-grv-translate harness failed: why ~D at ~D" name *pg-why* *pg-fail-pc*))
  (let ((n (grvspv-compile)))
    (when (= n 0) (error "~A: grvspv-compile failed: why ~D kind ~D" name *grvspv-why* *grvspv-why-kind*))
    (write-words name "spv" (loop for i below n collect (aref *gs-words* i))))
  (when (boundp '*usseval-dir*)
    (when (= (pica-grv-translate *cpu* 0 0 0) 0)
      (error "~A: pica-grv-translate vertex failed: why ~D at ~D" name *pg-why* *pg-fail-pc*))
    (let ((nv (grvspv-compile-vs)))
      (when (= nv 0) (error "~A: grvspv-compile-vs failed: why ~D kind ~D" name *grvspv-why* *grvspv-why-kind*))
      (write-words (format nil "~A_vs" name) "spv" (loop for i below nv collect (aref *gs-words* i)))))
  (let ((u0 (coerce (isa.pica:pica-unif *cpu*) 'list))
        (u1 (append (coerce (isa.pica:pica-ints *cpu*) 'list) (list (isa.pica:pica-bools *cpu*) 0 0 0))))
    (write-words name "u0" u0)
    (write-words name "u1" u1)
    (let ((in nil) (want nil))
      (dolist (inv inputs)
        (dotimes (i 64) (setf (aref (isa.pica:pica-input *cpu*) i) (nth i inv)
                              (aref (isa.pica:pica-temp *cpu*) i) 0 (aref (isa.pica:pica-out *cpu*) i) 0))
        (dotimes (i 3) (setf (aref (isa.pica:pica-addr *cpu*) i) 0))
        (setf (isa.pica:pica-cc *cpu*) 0)
        (isa.pica:pica-run *cpu* 0 100000)
        (unless (and (= (isa.pica:pica-exc *cpu*) 0) (= (isa.pica:pica-done *cpu*) 1))
          (error "~A: the interpreter stopped: exc ~D" name (isa.pica:pica-exc *cpu*)))
        (setq in (append in inv (make-list 192 :initial-element 0))
              want (append want inv (make-list 64 :initial-element 0)
                           (loop for i below 64 collect (aref (isa.pica:pica-out *cpu*) i))
                           (loop for i below 64 collect (aref (isa.pica:pica-temp *cpu*) i)))))
      (write-words name "in" (append in u0 u1))
      (write-words name "want" want)
      (write-words name "skip" (make-list (* +n+ 64) :initial-element 0))
      (push (format nil "~A ~D ~8,'0X 1e-4 2e-3" name +n+ #xFFFFFFFF) *cases*))))

(defun float-inputs ()
  (loop for g below +n+
        collect (let ((v (loop for i below 64 collect (f32-bits (rfloat -4.0 4.0)))))
                  ;; the PICA's multiply: 0 * inf and inf * 0 (+0), -0 * inf, in the first invocations
                  (when (< g 8)
                    (setf (nth 0 v) 0 (nth 1 v) +inf+ (nth 2 v) #x80000000 (nth 4 v) +inf+ (nth 5 v) 0
                          (nth 6 v) +inf+))
                  v)))

;;; the operations: the plans (ADD MUL MAD MADI MIN MAX SGE SLT FLR RCP RSQ EX2 LG2 MOV SGEI SLTI), the dot
;;; products, the operand descriptors
(run-case "arith"
          (list (pa 'add :dest #x10 :src1 0 :src2 1 :desc 0)
                (pa 'mul :dest #x11 :src1 0 :src2 1 :desc 1)
                (pa 'mul :dest #x12 :src1 #x20 :src2 2 :desc 0)
                (pa 'mad :dest #x13 :src1 0 :src2 #x21 :src3 1 :desc 3)
                (pa 'madi :dest #x14 :src1 2 :src2 3 :src3 #x22 :desc 0)
                (pa 'dp3 :dest #x15 :src1 0 :src2 1 :desc 2)
                (pa 'dp4 :dest #x16 :src1 #x23 :src2 4 :desc 0)
                (pa 'dph :dest #x17 :src1 5 :src2 6 :desc 0)
                (pa 'dphi :dest #x18 :src1 5 :src2 #x24 :desc 0)
                (pa 'rcp :dest #x19 :src1 7 :desc 0)
                (pa 'rsq :dest #x1A :src1 8 :desc 2)
                (pa 'min :dest #x1B :src1 0 :src2 1 :desc 1)
                (pa 'max :dest #x1C :src1 0 :src2 1 :desc 0)
                (pa 'sge :dest #x1D :src1 2 :src2 3 :desc 0)
                (pa 'slt :dest #x1E :src1 2 :src2 3 :desc 1)
                (pa 'flr :dest #x1F :src1 9 :desc 0)
                (pa 'mov :dest 0 :src1 #x10 :desc 1)
                (pa 'ex2 :dest 1 :src1 10 :desc 2)
                (pa 'lg2 :dest 2 :src1 11 :desc 0)
                (pa 'sgei :dest 3 :src1 4 :src2 #x25 :desc 0)
                (pa 'slti :dest 4 :src1 5 :src2 #x26 :desc 1)
                (pa 'mul :dest 5 :src1 #x11 :src2 #x12 :desc 0)
                (pa 'end))
          0 nil (float-inputs))

;;; MOVA and the address registers: c[5 + a0.x], c[90 + a0.y] (past c95, an offset out of -128..127), a loop
;;; reading c[aL], nested loops (aL back to the inner loop's start after it)
(run-case "addr"
          (list (pa 'mova :src1 0 :desc 4)
                (pa 'mov :dest #x10 :src1 #x25 :addr 1 :desc 0)
                (pa 'mov :dest #x11 :src1 #x7A :addr 2 :desc 0)
                (pa 'loop :id 0 :dest 5)
                (pa 'add :dest #x12 :src1 #x20 :addr 3 :src2 #x12 :desc 0)
                (pa 'add :dest #x13 :src1 1 :src2 #x13 :desc 0)
                (pa 'loop :id 2 :dest 9)
                (pa 'loop :id 3 :dest 8)
                (pa 'add :dest #x14 :src1 #x20 :addr 3 :src2 #x14 :desc 0)
                (pa 'add :dest #x15 :src1 #x20 :addr 3 :src2 #x15 :desc 0)
                (pa 'mov :dest 0 :src1 #x10 :desc 0)
                (pa 'end))
          0 '((3 2 5) (4 1 2) (2 0 1) (1 10 3))
          (mapcar (lambda (v)
                    (list* (f32-bits (+ (float (- (mod (rnd 12) 120) 10)) (if (= (rnd 1) 0) 0.5 -0.75)))
                           (f32-bits (float (- (mod (rnd 12) 300) 150)))
                           (cddr v)))
                  (float-inputs)))

;;; the flow control: CMP, IFC with an else part, IFU, CALLU, CALLC (a nested CALL), JMPC, JMPU, a LOOP
;;; left by BREAKC, an END under IFC; the subroutines after the program
(defun flow-program ()
  (let ((p (make-list 48 :initial-element (pa 'nop))))
    (loop for (at w) in
          (list (list 0 (pa 'cmp :src1 0 :src2 1 :cmpx 2 :cmpy 5 :desc 0))
                (list 1 (pa 'ifc :refx 1 :refy 1 :cond 1 :dest 4 :num 2))
                (list 2 (pa 'add :dest #x10 :src1 0 :src2 1 :desc 0))
                (list 3 (pa 'mov :dest 5 :src1 2 :desc 0))
                (list 4 (pa 'mul :dest #x10 :src1 0 :src2 1 :desc 0))
                (list 5 (pa 'mov :dest 6 :src1 3 :desc 0))
                (list 6 (pa 'ifu :id 3 :dest 8 :num 1))
                (list 7 (pa 'add :dest #x11 :src1 2 :src2 3 :desc 0))
                (list 8 (pa 'mov :dest #x11 :src1 4 :desc 1))
                (list 9 (pa 'callu :id 5 :dest 40 :num 3))
                (list 10 (pa 'callc :refx 0 :refy 1 :cond 0 :dest 44 :num 2))
                (list 11 (pa 'jmpc :refx 1 :refy 0 :cond 2 :dest 13))
                (list 12 (pa 'add :dest #x12 :src1 5 :src2 6 :desc 0))
                (list 13 (pa 'jmpu :id 3 :num 1 :dest 15))
                (list 14 (pa 'mov :dest #x13 :src1 7 :desc 0))
                (list 15 (pa 'loop :id 1 :dest 18))
                (list 16 (pa 'add :dest #x14 :src1 #x20 :addr 3 :src2 #x14 :desc 0))
                (list 17 (pa 'cmp :src1 #x14 :src2 8 :cmpx 4 :cmpy 0 :desc 0))
                (list 18 (pa 'breakc :refx 1 :refy 0 :cond 2))
                (list 19 (pa 'mov :dest 0 :src1 #x10 :desc 0))
                (list 20 (pa 'mov :dest 1 :src1 #x11 :desc 0))
                (list 21 (pa 'mov :dest 2 :src1 #x12 :desc 0))
                (list 22 (pa 'mov :dest 3 :src1 #x13 :desc 0))
                (list 23 (pa 'mov :dest 4 :src1 #x14 :desc 0))
                (list 24 (pa 'ifc :refx 0 :refy 0 :cond 0 :dest 26 :num 0))
                (list 25 (pa 'end))
                (list 26 (pa 'mov :dest 7 :src1 9 :desc 0))
                (list 27 (pa 'end))
                (list 40 (pa 'add :dest #x15 :src1 10 :src2 11 :desc 0))
                (list 41 (pa 'call :dest 46 :num 1))
                (list 42 (pa 'mul :dest #x16 :src1 #x15 :src2 12 :desc 0))
                (list 44 (pa 'add :dest #x17 :src1 13 :src2 14 :desc 0))
                (list 46 (pa 'mov :dest #x18 :src1 15 :desc 0)))
          do (setf (nth at p) w))
    p))

(run-case "flow" (flow-program) #x28 '((0 0 0) (4 1 2) (0 0 0) (0 0 0)) (float-inputs))
(run-case "flow2" (flow-program) 0 '((0 0 0) (4 1 2) (0 0 0) (0 0 0)) (float-inputs))

(file-out-text "cases" (with-output-to-string (f) (dolist (c (reverse *cases*)) (format f "~A~%" c))))
(format t "~D cases written~%" (length *cases*))
