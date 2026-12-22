;;;; rsxfptiles.lisp - the RSX host layer's tiles against the RSX's own interpreters (isel_rsxfp_tiles).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every tile of both programs (src/isel/rsxfp.lisp) is written as the instruction its op names, with its sources in
;;;; the x of temporaries, negated or constant as the op says, and run by VP-RUN or FP-RUN on edge values and random
;;;; ones: component K of the result is the tile's body on the same values, bit for bit; a bool is 1.0 or 0. A tile
;;;; whose instruction gives the same form in every component is right in all four. The choice is its three writes.

(in-package :isel)

(defvar *rt-seed* 20261222)
(defun rt-rand (n)
  (setq *rt-seed* (ldb (byte 64 0) (+ (* *rt-seed* 6364136223846793005) 1442695040888963407)))
  (mod (ash *rt-seed* -33) n))
(defparameter *rt-edges* '(0 #x80000000 #x3F800000 #xBF800000 #x3F000000 #x40490FDB #x7F800000 #xFF800000 #x7FC00000 1
                           #x007FFFFF #x00800000 #x7F7FFFFF #x4B000000 #x4B800001 #xC2FE0000))
(defun rt-value () (if (= (rt-rand 3) 0) (nth (rt-rand (length *rt-edges*)) *rt-edges*) (logior (ash (rt-rand 65536) 16) (rt-rand 65536))))

(defun rt-letter (k) (string (char "xyzw" k)))
(defun rt-sym (name) (intern name :isa.rsx))

;; the sources of an op as KEYS of an assembler: (values plist constants); SRC makes an operand's bits
(defun rt-sources (specs src)
  (let ((consts nil) (keys nil))
    (loop for spec in specs for k from 0
          do (when spec
               (push (nth k '(:src0 :src1 :src2)) keys)
               (push (cond ((integerp spec) (funcall src :temp spec :swz "x"))
                           ((eq (first spec) :neg) (funcall src :temp (second spec) :swz "x" :neg t))
                           (t (setq consts (append consts (rest spec)))
                              (funcall src :const 0 :swz (rt-letter (1- (length consts))))))
                     keys)))
    (values (reverse keys) (append consts (make-list (- 4 (length consts)) :initial-element 0)))))

(defun rt-vec (words) (logior (ash (first words) 96) (ash (second words) 64) (ash (third words) 32) (fourth words)))

(defun rt-vp-insns (op)
  "the vertex program's words of tile OP, the result in R10; and the constants of c[5]"
  (if (eq (first op) :select)
      (let ((mov (rt-sym (rsxfp-move :rsx-vp))) (tx (lambda (n) (isa.rsx::vp-src-bits :temp n :swz "x"))))
        (values (list (isa.rsx::vp-assemble :vec mov :vmask "x" :src0 (funcall tx 0))
                      (isa.rsx::vp-assemble :vec mov :dtmp 10 :src0 (funcall tx 2))
                      (isa.rsx::vp-assemble :vec mov :dtmp 10 :src0 (funcall tx 1) :cct t :cond (second op) :csw "x" :end t))
                (list 0 0 0 0)))
      (multiple-value-bind (keys consts) (rt-sources (third op) #'isa.rsx::vp-src-bits)
        (let* ((name (rt-sym (first op))) (vec (find name (isa-insn-list 'isa.rsx::rsx-vpv) :key #'insn-name)))
          (values (list (apply #'isa.rsx::vp-assemble :csrc 5 :end t
                               (append (if vec (list :vec name :dtmp 10) (list :sca name :stmp 10 :smask "xyzw")) keys)))
                  consts)))))

(defun rt-fp-insns (op)
  "the fragment program's slots of tile OP, a constant's behind its instruction"
  (if (eq (first op) :select)
      (let ((mov (rt-sym (rsxfp-move :rsx-fp))) (tx (lambda (n) (isa.rsx::fp-src-bits :temp n :swz "x"))))
        (list (isa.rsx::fp-assemble mov :nodst t :setcc t :mask "x" :src0 (funcall tx 0))
              (isa.rsx::fp-assemble mov :dst 10 :src0 (funcall tx 2))
              (isa.rsx::fp-assemble mov :dst 10 :src0 (funcall tx 1) :csw "x" :end t
                                        :cond (format nil "~:[~;lt ~]~:[~;eq ~]~:[~;gt~]" (logbitp 0 (second op))
                                                      (logbitp 1 (second op)) (logbitp 2 (second op))))))
      (multiple-value-bind (keys consts) (rt-sources (third op) #'isa.rsx::fp-src-bits)
        (cons (apply #'isa.rsx::fp-assemble (rt-sym (first op)) :dst 10 :end t keys)
              (if (find-if (lambda (s) (and (consp s) (eq (first s) :const))) (third op)) (list (rt-vec consts)) nil)))))

(defun rt-run (prog op values)
  "R10 after tile OP of PROG with VALUES in the x of R0.. (its other components other values)"
  (let ((sh (make-shade)))
    (shade-reset sh)
    (loop for v in values for n from 0 do (shade-set-temp sh n (rt-vec (list v (rt-value) (rt-value) (rt-value)))))
    (if (eq prog :rsx-vp)
        (multiple-value-bind (insns consts) (rt-vp-insns op)
          (let ((words (make-array 2176 :element-type '(unsigned-byte 32) :initial-element 0)))
            (loop for w in (mapcan #'isa.rsx::vp-encode-words insns) for i from 0 do (setf (aref words i) w))
            (shade-set-const sh 5 (rt-vec consts))
            (isa.rsx::vp-run sh words 0 16)))
        (progn
          (loop for w in (isa.rsx::fp-memory-words (rt-fp-insns op)) for a from #x2000 by 4 do (mem-write 32 a w))
          (isa.rsx::fp-run sh #x2000 16)))
    (shade-temp sh 10)))

(dolist (prog '(:rsx-fp :rsx-vp))
  (let ((tiles (rsxfp-tiles prog)) (runs 0) (bools 0) (all4 0))
    (dolist (tl tiles)
      (let* ((op (getf tl :op)) (params (getf tl :params)) (okinds (getf tl :okinds)) (bool (eq (getf tl :rkind) :bool))
             (fn (eval `(lambda ,params (declare (ignorable ,@params)) (wrap 32 ,(getf tl :body)))))
             (same (or (eq (first op) :select)
                       (= 1 (length (rsxfp-forms (find (rt-sym (first op)) (rsxfp-insns prog) :key #'insn-name))))))
             (k (if (eq (first op) :select) 0 (second op))))
        (when bool (incf bools))
        (when same (incf all4))
        (dotimes (round (if (member :u32 okinds) 40 4))
          (let* ((args (loop for o in okinds for i from 0 collect (if (eq o :bool) (ldb (byte 1 i) round) (rt-value))))
                 (want (apply fn args)) (want (if bool (* want *rsxfp-one*) want))
                 (got (rt-run prog op (loop for a in args for o in okinds collect (if (eq o :bool) (* a *rsxfp-one*) a)))))
            (incf runs)
            (loop for c in (if same '(0 1 2 3) (list k))
                  do (unless (= (ldb (byte 32 (* 32 (- 3 c))) got) want)
                       (error "~A: tile ~S of ~X gives ~8,'0X in component ~D, its body ~8,'0X" prog op args
                              (ldb (byte 32 (* 32 (- 3 c))) got) c want)))))))
    (format t "~(~A~): ~D tiles, ~D of them of a bool, ~D right in every component; ~D runs, each as the interpreter's~%"
            prog (length tiles) bools all4 runs)))
