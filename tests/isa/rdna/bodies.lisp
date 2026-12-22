;;;; bodies.lisp - RDNA's and Vega's lane semantics against a second reading of the guides (rdna_bodies_*)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Three sources of expected values. The worked examples that [RDNA1ISA] prints (tests/isa/gcn/examples.lisp), nobody's
;;;; reading. The rows of tests/isa/gcn/vectors.lisp, for the opcodes GCN has under the same name (tests/isa/gcn/ref.py's
;;;; header says whose reading that is). And *OWN*, for the fused and legacy multiply-adds, worked out by hand.
;;;;
;;;; What the two ISAs mean otherwise is left out: RDNA's V_CMPX writes EXEC alone, S_CMPK here reads its SGPR as S0,
;;;; Vega's V_ADD_I32 and V_SUB_I32 write no carry, V_CVT_PK_U8_F32 rounds here (a card's word) and truncates there. An opcode that differs is printed, and stays in the
;;;; golden file until its body is repaired: those now are hand-written ones of src/isa/rdna/sem.lisp.

(in-package :isa.rdna)

(defun rb-ldexp-form (fmt x e)
  `(let ((x ,x)) (if (fzero-p ,fmt x) x (ffma-scale ,fmt :rne x ,(ecase fmt (:f32 #x3F800000) (:f64 #x3FF0000000000000))
                                                    0 (sext 32 (wrap 32 ,e))))))
(defun rb-fn (sem)
  "the lane body of SEM as a function (s0 s1 s2 d scc vcc exec k lane) -> (d scc vcc exec), nil for what it does not write"
  (let ((fmt (if (search "f64" (string-downcase (string (rdnas-name sem)))) :f64 :f32)))
    (eval `(lambda (s0 s1 s2 d scc vcc exec k lane)
             (declare (ignorable s0 s1 s2 d scc vcc exec k lane))
             (let ((nd nil) (nscc nil) (nvcc nil) (nexec nil))
               (macrolet ((rdna-s (i) (ecase i (0 's0) (1 's1) (2 's2)))
                          (rdna-d (&optional (v nil vp)) (if vp `(setq nd ,v) 'd))
                          (rdna-scc () 'scc) (rdna-vcc () 'vcc) (rdna-exec () 'exec) (rdna-simm16 () 's1) (rdna-k () 'k)
                          (rdna-lane-id () 'lane)
                          (rdna-set-scc (v) `(setq nscc ,v)) (rdna-set-vcc (v) `(setq nvcc ,v))
                          (rdna-set-exec (v) `(setq nexec ,v))
                          (rdna-ldexp (x e) (rb-ldexp-form ,fmt x e)))
                 ,@(rdnas-body sem))
               (list nd nscc nvcc nexec))))))

;; not here: the guide gives it by a table of 2/pi and no body computes it yet
(defparameter *rb-later* '("V_TRIG_PREOP_F64"))
(defun rb-otherwise-p (name)
  (or (search "V_CMPX_" name) (search "S_CMPK_" name) (member name '("V_ADD_I32" "V_SUB_I32" "V_CVT_PK_U8_F32") :test #'string=)))

(let ((n 0) (bad 0))
  (dolist (e isa.gcn::*gcn-examples*)
    (let ((sem (find-rdna-sem (string-downcase (symbol-name (first e))))))
      (when sem
        (let ((fn (rb-fn sem)))
          (dolist (row (cddr e))
            (let* ((want (first (last row))) (in (butlast row))
                   (got (first (funcall fn (first in) (or (second in) 0) 0 0 0 0 0 0 0))))
              (incf n)
              (unless (if (= want #xFFC00000) (fnan-p :f32 got) (= got want)) (incf bad))))))))
  (format t "~D of the guide's worked examples: ~D differ~%" n bad))

(let ((bad 0) (ops 0) (rows 0))
  (dolist (want isa.gcn::*gcn-wants*)
    (destructuring-bind (op sig &key d scc vcc exec) want
      (let* ((name (symbol-name op)) (sem (find-rdna-sem (string-downcase name))))
        (when (and sem (not (rb-otherwise-p name)) (not (member name *rb-later* :test #'string=)))
          (let ((fn (rb-fn sem)) (wrong 0) (first nil) (n 0))
            (flet ((at (w i) (cond ((null w) nil) ((listp w) (nth i w)) ((logbitp i w) 1) (t 0))))
              (dolist (row (rest (assoc sig isa.gcn::*gcn-rows*)))
                (let* ((in (loop for i below 9 collect (or (nth i row) 0))) (got (apply fn in))
                       (exp (list (at d n) (at scc n) (at vcc n) (at exec n))))
                  (unless (every (lambda (e g) (or (null e) (eql e g))) exp got)
                    (when (= wrong 0) (setq first (list in exp got)))
                    (incf wrong))
                  (incf n))))
            (incf ops) (incf rows n)
            (when (> wrong 0)
              (incf bad)
              (format t "~(~A~): ~D of ~D rows, first (~{~X~^ ~}) should give (~{~X~^ ~}) and gives (~{~X~^ ~})~%"
                      name wrong n (first first) (second first) (third first))))))))
  (format t "~D opcodes GCN has too, ~D rows: ~D opcodes differ~%" ops rows bad))

;; (opcode (S0 S1 S2 D K) result). A product whose rounding shows: 3B77E346 * 40490FDB + 32DBC1E6 is 3C42B0E8 rounded
;; once and 3C42B0E7 rounded twice. In binary16 (1 + 2^-10)^2 is 1 + 2^-9 + 2^-20, a tie's hair above 3C02: less 3C02 it
;; leaves 2^-20 (10) when fused, 0 when not; in binary64 (1 + 2^-52)^2 less (1 + 2^-51) leaves 2^-104. The legacy
;; zero rule: 0 * infinity + 40490FDB is 40490FDB, and -0 added to a zero product is +0. A half converts to nearest,
;; 3F801800 (1.75 units past 3C00) to 3C01.
(defparameter *own*
  '((v_fma_f32 (#x3B77E346 #x40490FDB #x32DBC1E6 0 0) #x3C42B0E8)
    (v_fmac_f32 (#x3B77E346 #x40490FDB 0 #x32DBC1E6 0) #x3C42B0E8)
    (v_fmaak_f32 (#x3B77E346 #x40490FDB 0 0 #x32DBC1E6) #x3C42B0E8)
    (v_fmamk_f32 (#x3B77E346 #x32DBC1E6 0 0 #x40490FDB) #x3C42B0E8)
    (v_fma_f16 (#x3C01 #x3C01 #xBC02 0 0) #x0010)
    (v_fmac_f16 (#x3C01 #x3C01 0 #xBC02 0) #x0010)
    (v_fmaak_f16 (#x3C01 #x3C01 0 0 #xBC02) #x0010)
    (v_fmamk_f16 (#x3C01 #xBC02 0 0 #x3C01) #x0010)
    (v_fma_legacy_f16 (#x3C01 #x3C01 #xBC02 0 0) #x0010)
    (v_fma_f64 (#x3FF0000000000001 #x3FF0000000000001 #xBFF0000000000002 0 0) #x3970000000000000)
    (v_fma_legacy_f32 (#x3B77E346 #x40490FDB #x32DBC1E6 0 0) #x3C42B0E8)
    (v_fma_legacy_f32 (0 #x7F800000 #x40490FDB 0 0) #x40490FDB)
    (v_fma_legacy_f32 (#x7FC00000 #x80000000 #x80000000 0 0) 0)
    (v_fmac_legacy_f32 (#x3B77E346 #x40490FDB #x3F800000 #x32DBC1E6 0) #x3C42B0E8)
    (v_fmac_legacy_f32 (0 #x7F800000 #x3F800000 #x40490FDB 0) #x40490FDB)
    (v_mac_legacy_f32 (0 #x7F800000 #x3F800000 #x40490FDB 0) #x40490FDB)
    ;; what a card gave (floatcard.lisp): 0.61 to 1, 97.94 to 98 in byte 1, 1.5 to 2
    (v_cvt_pk_u8_f32 (#x3F1C360E #x3DD280C0 #xC2A9E44A 0 0) #xC2A9E401)
    (v_cvt_pk_u8_f32 (#x42C3E0E0 #x459EBDDA #x33000001 0 0) #x33620001)
    (v_cvt_pk_u8_f32 (#x3FC00000 0 0 0 0) 2)
    (v_mullit_f32 (#x7F800000 0 #x3F800000 0 0) 0)
    (v_mullit_f32 (#x40000000 #xC0400000 #x3F800000 0 0) #xC0C00000)
    (v_mullit_f32 (#x40000000 #xC0400000 0 0 0) #xFF7FFFFF)
    (v_madak_f32 (#x40000000 #x40400000 0 0 #x3F800000) #x40E00000)
    (v_cvt_f16_f32 (#x3F801800 0 0 0 0) #x3C01)
    (v_cvt_pkrtz_f16_f32 (#x3F801800 #x40001800 0 0 0) #x40003C00)
    ;; SCC, SIMM16 as S1: 80000000 is above 0 unsigned
    (s_cmpk_gt_u32 (#x80000000 0 0 0 0) 1) (s_cmpk_ge_u32 (#x80000000 0 0 0 0) 1)
    (s_cmpk_lt_u32 (#x80000000 0 0 0 0) 0) (s_cmpk_le_u32 (#x80000000 0 0 0 0) 0)))
(let ((n 0) (bad 0))
  (dolist (e *own*)
    (let ((sem (find-rdna-sem (string-downcase (symbol-name (first e))))))
      (when sem
        (destructuring-bind (s0 s1 s2 d k) (second e)
          (let* ((r (funcall (rb-fn sem) s0 s1 s2 d 0 0 0 k 0)) (got (or (first r) (second r))))
            (incf n)
            (unless (eql got (third e))
              (incf bad)
              (format t "~(~A~) (~{~X~^ ~}) should give ~X and gives ~X~%" (first e) (second e) (third e) got)))))))
  (format t "~D values worked out by hand: ~D differ~%" n bad))
