;;;; bodies.lisp - every GCN ALU opcode's lane semantics against vectors.lisp, a second reading of the guides (gcn_bodies).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; vectors.lisp is what ref.py prints: Python that shares no code with the kit, but the same author's reading
;;;; of the same guides, so a misreading could be in both. The guide's worked examples below are not his.
;;;; Each output is compared, and one the opcode does not write must stay unwritten.

(in-package :isa.gcn)

(defun gb-fn (sem)
  "the lane body of SEM as a function (s0 s1 s2 d scc vcc exec k lane) -> (d scc vcc exec), nil for what it does not write"
  (let* ((fmt (if (= (gcns-width sem) 64) :f64 :f32)) (one (ecase fmt (:f32 #x3F800000) (:f64 #x3FF0000000000000))))
    (eval `(lambda (s0 s1 s2 d scc vcc exec k lane)
             (declare (ignorable s0 s1 s2 d scc vcc exec k lane))
             (let ((nd nil) (nscc nil) (nvcc nil) (nexec nil))
               (macrolet ((gcn-s (i) (ecase i (0 's0) (1 's1) (2 's2)))
                          (gcn-d (&optional (v nil vp)) (if vp `(setq nd ,v) 'd))
                          (gcn-scc () 'scc) (gcn-vcc () 'vcc) (gcn-exec () 'exec) (gcn-simm16 () 's1) (gcn-k () 'k)
                          (gcn-lane-id () 'lane)
                          (gcn-log2 (x) x)      ; no exact result: only what a body does to it is tested
                          (gcn-set-scc (v) `(setq nscc ,v)) (gcn-set-vcc (v) `(setq nvcc ,v))
                          (gcn-set-exec (v) `(setq nexec ,v))
                          ;; x * 2^e, one rounding; a zero keeps its sign
                          (gcn-ldexp (x e)
                            (list 'gb-ldexp ,fmt ,one x e)))
                 ,@(gcns-body sem))
               (list nd nscc nvcc nexec))))))
(defmacro gb-ldexp (fmt one x e)
  `(let ((x ,x)) (if (fzero-p ,fmt x) x (ffma-scale ,fmt :rne x ,one 0 (sext 32 (wrap 32 ,e))))))

;; V_LOG_CLAMP_F32 ([AMDCI] 12.8, "clamp -infinity to -max_float"), S0 standing for its own logarithm
(dolist (c '((#xFF800000 #xFF7FFFFF) (#x7F800000 #x7F800000) (#xC0000000 #xC0000000)))
  (let ((got (first (funcall (gb-fn (find-gcn-sem 'v_log_clamp_f32)) (first c) 0 0 0 0 0 0 0 0))))
    (unless (= got (second c)) (error "v_log_clamp_f32 of a logarithm ~X gives ~X, not ~X" (first c) got (second c)))))

;; not here, for the guides give it by a table of 2/pi and no body computes it yet
(defparameter *gb-later* '(v_trig_preop_f64))

;; The guide's own worked examples: the 100 that [RDNA1ISA] chapter 12 prints under the opcodes GCN has too, its
;; section, then rows of the operands and the result. They were written by neither author of the two readings.
;; A result of #xFFC00000 there is any NaN: the default one's sign is the generation's.
(defparameter *gcn-examples*
  '(
    (s_absdiff_i32 "12.1" (2 5 3) (#xFFFFFFFF 0 1) (#x80000000 0 #x80000000) (#x80000000 1 #x7FFFFFFF)
   (#x80000000 #xFFFFFFFF #x7FFFFFFF) (#x80000000 #xFFFFFFFE #x7FFFFFFE))
    (s_bcnt0_i32_b32 "12.3" (0 #x20) (#xCCCCCCCC #x10) (#xFFFFFFFF 0) (0 #x20) (#xCCCCCCCC #x10) (#xFFFFFFFF 0))
    (s_bcnt1_i32_b32 "12.3" (0 0) (#xCCCCCCCC #x10) (#xFFFFFFFF #x20) (0 0) (#xCCCCCCCC #x10) (#xFFFFFFFF #x20))
    (s_ff0_i32_b32 "12.3" (#xAAAAAAAA 0) (#x55555555 1) (0 0) (#xFFFFFFFF #xFFFFFFFF) (#xFFFEFFFF #x10)
   (#xAAAAAAAA 0) (#x55555555 1) (0 0) (#xFFFFFFFF #xFFFFFFFF) (#xFFFEFFFF #x10))
    (s_ff1_i32_b32 "12.3" (#xAAAAAAAA 1) (#x55555555 0) (0 #xFFFFFFFF) (#xFFFFFFFF 0) (#x10000 #x10) (#xAAAAAAAA 1)
   (#x55555555 0) (0 #xFFFFFFFF) (#xFFFFFFFF 0) (#x10000 #x10))
    (s_flbit_i32_b32 "12.3" (0 #xFFFFFFFF) (#xCCCC #x10) (#xFFFF3333 0) (#x7FFFFFFF 1) (#x80000000 0) (#xFFFFFFFF 0)
   (0 #xFFFFFFFF) (#xCCCC #x10) (#xFFFF3333 0) (#x7FFFFFFF 1) (#x80000000 0) (#xFFFFFFFF 0))
    (s_flbit_i32 "12.3" (0 #xFFFFFFFF) (#xCCCC #x10) (#xFFFF3333 #x10) (#x7FFFFFFF 1) (#x80000000 1)
   (#xFFFFFFFF #xFFFFFFFF) (0 #xFFFFFFFF) (#xCCCC #x10) (#xFFFF3333 #x10) (#x7FFFFFFF 1) (#x80000000 1)
   (#xFFFFFFFF #xFFFFFFFF))
    (s_abs_i32 "12.3" (1 1) (#x7FFFFFFF #x7FFFFFFF) (#x80000000 #x80000000) (#x80000001 #x7FFFFFFF)
   (#x80000002 #x7FFFFFFE) (#xFFFFFFFF 1))
    (v_rcp_f32 "12.8" (#xFF800000 #x80000000) (#xC0000000 #xBF000000) (#x80000000 #xFF800000) (0 #x7F800000)
   (#x7F800000 0))
    (v_rsq_f32 "12.8" (#xFF800000 #xFFC00000) (#x80000000 #xFF800000) (0 #x7F800000) (#x40800000 #x3F000000)
   (#x7F800000 0))
    (v_sqrt_f32 "12.8" (#xFF800000 #xFFC00000) (#x80000000 #x80000000) (0 0) (#x40800000 #x40000000)
   (#x7F800000 #x7F800000))
    (v_ffbh_u32 "12.8" (0 #xFFFFFFFF) (#x800000FF 0) (#x100000FF 3) (#xFFFF #x10) (1 #x1F))
    (v_ffbl_b32 "12.8" (0 #xFFFFFFFF) (#xFF000001 0) (#xFF000008 3) (#xFFFF0000 #x10) (#x80000000 #x1F))
    (v_ffbh_i32 "12.8" (0 #xFFFFFFFF) (#x40000000 1) (#x80000000 1) (#xFFFFFFF 4) (#xFFFF0000 #x10)
   (#xFFFFFFFE #x1F) (#xFFFFFFFF #xFFFFFFFF))))

(let ((n 0) (bad 0))
  (dolist (e *gcn-examples*)
    (let ((fn (gb-fn (find-gcn-sem (first e)))))
      (dolist (row (cddr e))
        (let* ((want (first (last row))) (in (butlast row))
               (got (first (funcall fn (first in) (or (second in) 0) 0 0 0 0 0 0 0))))
          (incf n)
          (unless (if (= want #xFFC00000) (fnan-p :f32 got) (= got want))
            (incf bad)
            (format t "~(~A~) [RDNA1ISA] ~A: (~{~X~^ ~}) should give ~X and gives ~X~%" (first e) (second e) in want got))))))
  (format t "~D of the guide's worked examples: ~D differ~%" n bad))

(let ((bad 0) (rows 0) (ops 0))
  (dolist (want *gcn-wants*)
    (destructuring-bind (name sig &key d scc vcc exec) want
      (unless (member name *gb-later*)
        (let ((fn (gb-fn (or (find-gcn-sem name) (error "~A has no semantics" name)))) (wrong 0) (first nil) (n 0))
          (flet ((at (w i) (cond ((null w) nil) ((listp w) (nth i w)) ((logbitp i w) 1) (t 0))))
            (dolist (row (rest (assoc sig *gcn-rows*)))
              (let* ((in (loop for i below 9 collect (or (nth i row) 0))) (got (apply fn in))
                     (exp (list (at d n) (at scc n) (at vcc n) (at exec n))))
                (unless (equal got exp)
                  (when (= wrong 0) (setq first (list in exp got)))
                  (incf wrong))
                (incf n))))
          (incf rows n) (incf ops)
          (when (> wrong 0)
            (incf bad)
            (format t "~(~A~): ~D of ~D rows, first (~{~X~^ ~}) should give (~{~X~^ ~}) and gives (~{~X~^ ~})~%"
                    name wrong n (first first) (second first) (third first)))))))
  (format t "~D opcodes, ~D rows: ~D opcodes differ; later: ~(~{~A~^ ~}~)~%" ops rows bad *gb-later*))
