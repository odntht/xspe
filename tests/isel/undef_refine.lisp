;;;; undef_refine.lisp - architectural (undefined w) refinement soundness (#2439)
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(let ((pass 0) (fail 0))
  (flet ((check (label ok &optional detail)
           (if ok
               (incf pass)
               (progn (incf fail)
                      (format t "FAIL: ~A~@[ (~S)~]~%" label detail))))
         (tree-has-undef-p (x)
           (labels ((walk (v)
                      (cond ((atom v) nil)
                            ((and (symbolp (car v))
                                  (member (symbol-name (car v)) '("UNDEFINED" "UNDEFINED-BEHAVIOR") :test #'string=))
                             t)
                            (t (or (walk (car v)) (walk (cdr v)))))))
             (walk x))))

    ;; 1. (undefined w) and (undefined-behavior) are never static constants
    (check "static-p rejects (undefined 64)" (null (static-p '(undefined 64))))
    (check "static-p rejects (wrap 64 (undefined 64))" (null (static-p '(wrap 64 (undefined 64)))))
    (check "static-p rejects (undefined-behavior)" (null (static-p '(undefined-behavior))))

    ;; 2. expr-undef-to-zero materializes only transparent bit/control positions
    (check "expr-undef-to-zero in if branch"
           (equal (expr-undef-to-zero '(if (= (:reg a) 0) (undefined 64) (:reg b)))
                  '(if (= (:reg a) 0) 0 (:reg b))))
    (check "expr-undef-to-zero in logior/ash"
           (equal (expr-undef-to-zero '(logior (ash (undefined 32) 32) (:slot fpscr)))
                  '(logior (ash 0 32) (:slot fpscr))))
    (check "expr-undef-to-zero in dpb"
           (equal (expr-undef-to-zero '(dpb (undefined 1) (byte 1 3) (:reg a)))
                  '(dpb 0 (byte 1 3) (:reg a))))
    (check "expr-undef-to-zero leaves (undefined-behavior) intact"
           (equal (expr-undef-to-zero '(if (= (:reg a) 0) (undefined-behavior) (:reg b)))
                  '(if (= (:reg a) 0) (undefined-behavior) (:reg b))))
    (check "expr-undef-to-zero leaves non-transparent arithmetic intact"
           (equal (expr-undef-to-zero '(wrap 64 (- (undefined 64) (undefined 64))))
                  '(wrap 64 (- (undefined 64) (undefined 64)))))
    (check "expr-undef-to-zero leaves if test intact"
           (equal (expr-undef-to-zero '(if (= (undefined 32) 0) 1 2))
                  '(if (= (undefined 32) 0) 1 2)))

    ;; 3. Direct prove-same soundness: guest (undefined w) may be refined by any w-bit host value,
    ;;    while host (undefined w) never covers a defined guest value, and out-of-width or
    ;;    non-transparent forms remain refuted.
    (let ((cases
            (list
              (list "guest (undefined 64) covered by 0"
                    '(undefined 64) '0 :proved)
              (list "guest (undefined 64) covered by (:reg a)"
                    '(undefined 64) '(:reg a) :proved)
              (list "guest (undefined 32) rejects 33-bit host value"
                    '(undefined 32) '#x100000000 :refuted)
              (list "host (undefined 64) never covers defined 0"
                    '0 '(undefined 64) :refuted)
              (list "host (undefined 64) never covers partially defined guest"
                    '(if (= (:reg a) 0) (undefined 64) (:reg b)) '(undefined 64) :refuted)
              (list "guest conditional (undefined 64) covered by 0"
                    '(if (= (:reg a) 0) (undefined 64) (:reg b))
                    '(if (= (:reg a) 0) 0 (:reg b)) :proved)
              (list "guest conditional (undefined 64) refutes wrong defined arm"
                    '(if (= (:reg a) 0) (undefined 64) (:reg b))
                    '(if (= (:reg a) 0) 0 (wrap 64 (+ (:reg b) 1))) :refuted)
              (list "high-word (ash (undefined 32) 32) covered by 0 high word"
                    '(logior (ash (undefined 32) 32) (wrap 32 (:reg a)))
                    '(wrap 32 (:reg a)) :proved)
              (list "high-word (ash (undefined 32) 32) covered by arbitrary 32-bit high word"
                    '(logior (ash (undefined 32) 32) (wrap 32 (:reg a)))
                    '(logior (ash #xDEADBEEF 32) (wrap 32 (:reg a))) :proved)
              (list "high-word (ash (undefined 32) 32) refutes wrong low word"
                    '(logior (ash (undefined 32) 32) (wrap 32 (:reg a)))
                    '(wrap 32 (+ (:reg a) 1)) :refuted)
              (list "dpb (undefined 1) flags covered by arbitrary flag bits"
                    '(dpb (undefined 1) (byte 1 3) (dpb (undefined 1) (byte 1 1) (wrap 16 (:reg a))))
                    '(wrap 16 (:reg a)) :proved)
              (list "dpb (undefined 1) flags refutes wrong defined bit"
                    '(dpb (undefined 1) (byte 1 3) (dpb (undefined 1) (byte 1 1) (wrap 16 (:reg a))))
                    '(logxor (wrap 16 (:reg a)) 1) :refuted)
              (list "non-transparent (- (undefined 64) (undefined 64)) = 0 stays refuted"
                    '(wrap 64 (- (undefined 64) (undefined 64))) '0 :refuted))))
      (dolist (c cases)
        (destructuring-bind (label g h want) c
          (let ((got (car (prove-same g h))))
            (check label (eq got want) (list :want want :got got))))))

    ;; 4. End-to-end #2439: PPU divw/divwu/divd/divdu/mffs -> x86-64 plan, emit no
    ;;    undefined leaves, verify 8/8, and SAT-prove cleanly under both :cover and :best.
    (let* ((isa 'isa.ppc::ppu)
           (host (isel-host :x86))
           (*trap-guests* (adjoin isa *trap-guests*))
           (names '(isa.ppc::divw isa.ppc::divwu isa.ppc::divd isa.ppc::divdu isa.ppc::mffs))
           (res-cover (guest-search isa host :names names :strategy :cover))
           (res-best (guest-search isa host :names '(isa.ppc::divw) :strategy :best
                                   :narrow-scalar t :seeds (guest-seeds isa))))
      (dolist (pair (list (cons :cover res-cover) (cons :best res-best)))
        (let ((tag (car pair)) (entries (cdr pair)))
          (dolist (entry entries)
            (let ((name (car entry)) (variants (cdr entry)))
              (check (format nil "~A ~A has variants" tag name) (consp variants))
              (dolist (v variants)
                (let* ((writes (third v))
                       (ver (multiple-value-list (verify-guest-sampled isa host name v 8)))
                       (pr (prove-guest-variant isa host name v)))
                  (check (format nil "~A ~A no undefined leaf" tag name)
                         (not (tree-has-undef-p writes)) writes)
                  (check (format nil "~A ~A verify 8/8" tag name)
                         (and (= (first ver) 8) (= (second ver) 8)) ver)
                  (check (format nil "~A ~A SAT proved" tag name)
                         (eq (car pr) :proved) pr))))))))

    (format t "undef_refine: ~D passed, ~D failed~%" pass fail)
    (if (= fail 0)
        (format t "undef_refine: PASS~%")
        (error "undef_refine: ~D checks failed" fail))))
