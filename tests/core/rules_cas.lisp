;;;; rules_cas.lisp - live integration tests for core:dioph wired into core:rules:
;;;;   1. Live identity-rewrite hook (:dioph exact float/XOR/add/vanishing-poly)
;;;;   2. Bounded dioph-try-rewrite & dioph-float-bithack-alternatives (domain gating, poly, BCn/ASTC/255 IR)
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(let ((failures 0))
  (labels
    ((check (label ok &optional detail)
       (unless ok
         (incf failures)
         (format t "FAIL ~A~@[ (~S)~]~%" label detail))))

    ;; ========================================================================
    ;; 1. Live IDENTITY-REWRITE :dioph hook (strictly :exact, zero formal holes)
    ;; ========================================================================
    (check "hook-fneg-fneg"
           (equal (identity-rewrite '(fneg :f32 (fneg :f32 x))) 'x))
    (check "hook-fabs-fabs"
           (equal (identity-rewrite '(fabs :f32 (fabs :f32 x))) '(fabs :f32 x)))
    (check "hook-fabs-fneg"
           (equal (identity-rewrite '(fabs :f64 (fneg :f64 x))) '(fabs :f64 x)))
    (check "hook-fcopysign-self"
           (equal (identity-rewrite '(fcopysign :f32 x x)) 'x))
    (check "hook-fcopysign-fabs-l"
           (equal (identity-rewrite '(fcopysign :f32 (fabs :f32 x) y)) '(fcopysign :f32 x y)))
    (check "hook-fcopysign-fneg-l"
           (equal (identity-rewrite '(fcopysign :f64 (fneg :f64 x) y)) '(fcopysign :f64 x y)))
    (check "hook-fcopysign-fabs-r"
           (equal (identity-rewrite '(fcopysign :f32 x (fabs :f32 y))) '(fabs :f32 x)))
    ;; Single (fneg :f32 x) is NOT lowered unconditionally inside identity-rewrite
    (check "hook-fneg-single-preserved"
           (null (identity-rewrite '(fneg :f32 x))))

    ;; Bitvector LOGXOR cancellation (exact across arbitrary bitwidths, preserving non-zero constants!)
    (check "hook-xor-self"
           (eql (identity-rewrite '(logxor x x)) 0))
    (check "hook-xor-cancel-3"
           (equal (identity-rewrite '(logxor a b a)) 'b))
    (check "hook-xor-cancel-nested"
           (equal (identity-rewrite '(logxor (logxor a b) b)) 'a))
    (check "hook-xor-const-pair"
           (equal (identity-rewrite '(logxor (logxor x #x55) #x55)) 'x))
    (check "hook-xor-const-fold"
           (equal (identity-rewrite '(logxor (logxor x 5) 3)) '(logxor x 6)))
    (check "hook-xor-even-const-safe"
           (null (identity-rewrite '(logxor x 4))))
    ;; a nest where nothing cancels stays: a host's form takes two operands
    (check "hook-xor-nest-kept"
           (null (identity-rewrite '(logxor (logxor a b) 1))))

    ;; Exact integer additive inverse cancellation
    (check "hook-add-neg-self"
           (eql (identity-rewrite '(+ x (- x))) 0))
    (check "hook-sub-self"
           (eql (identity-rewrite '(- x x)) 0))
    (check "hook-sub-add-cancel"
           (equal (identity-rewrite '(- (+ a b) a)) 'b))
    (check "hook-add-sub-cancel"
           (equal (identity-rewrite '(+ (- a b) b)) 'a))

    ;; Exact Z/2^w Z vanishing polynomial collapse via Newton-box theorem
    (check "hook-wrap64-vanish-even-pair"
           (eql (identity-rewrite '(wrap 64 (* (ash 1 63) (* x (- x 1))))) 0))
    (check "hook-wrap32-vanish-4consec"
           (eql (identity-rewrite '(wrap 32 (* (ash 1 30) (* x (- x 1) (- x 2) (- x 3))))) 0))
    (check "hook-wrap64-nonvanish-safe"
           (null (identity-rewrite '(wrap 64 (* (ash 1 62) (* x (- x 1)))))))
    (format t "rules-dioph-hook: ok~%")

    ;; ========================================================================
    ;; 2. DIOPH-TRY-REWRITE & DIOPH-FLOAT-BITHACK-ALTERNATIVES
    ;; ========================================================================
    ;; :exact IEEE 754 float bit-hacks (valid across all 2^w patterns incl. -0.0, Inf, NaN)
    (check "bithack-fneg-exact"
           (equal (dioph-try-rewrite '(fneg :f32 x) :bit-lower t)
                  '(logxor x #x80000000)))
    (check "bithack-fabs-exact"
           (equal (dioph-try-rewrite '(fabs :f64 x) :bit-lower t)
                  '(logand x #x7FFFFFFFFFFFFFFF)))
    (check "bithack-fcopysign-exact"
           (equal (dioph-try-rewrite '(fcopysign :f32 x y) :bit-lower t)
                  '(logior (logand x #x7FFFFFFF) (logand y #x80000000))))
    (check "bithack-fzero-exact"
           (equal (dioph-try-rewrite '(fzero-p :f32 x) :bit-lower t)
                  '(= (logand x #x7FFFFFFF) 0)))
    (check "bithack-feq0-exact"
           (equal (dioph-try-rewrite '(feq :f32 x 0) :bit-lower t)
                  '(b2i (= (logand x #x7FFFFFFF) 0))))
    (check "bithack-flt0-exact"
           (equal (dioph-try-rewrite '(flt :f32 x 0) :bit-lower t)
                  '(b2i (< (wrap 32 (- x #x80000001)) #x7F800000))))
    ;; Domain soundness: :no-nan and :normal rules are strictly gated off under :exact!
    (check "bithack-nonan-gated-exact"
           (and (null (dioph-try-rewrite '(fle :f32 0 x) :domain :exact :bit-lower t))
                (null (dioph-try-rewrite '(fsign :f32 (fmul :f32 :rne a b)) :domain :exact :bit-lower t))
                (null (dioph-try-rewrite '(fmul :f32 :rne x #x41000000) :domain :exact :bit-lower t))))
    (check "bithack-nonan-enabled"
           (and (equal (dioph-try-rewrite '(fle :f32 0 x) :domain :no-nan :bit-lower t)
                       '(b2i (<= x #x80000000)))
                (equal (dioph-try-rewrite '(fsign :f32 (fmul :f32 :rne a b)) :domain :no-nan)
                       '(logxor (fsign :f32 a) (fsign :f32 b)))))
    (check "bithack-normal-ldexp"
           (equal (dioph-try-rewrite '(fmul :f32 :rne x #x41000000) :domain :normal :bit-lower t)
                  '(wrap 32 (+ x #x01800000))))
    (check "bithack-alternatives-list"
           (and (member '(logxor x #x80000000) (dioph-float-bithack-alternatives '(fneg :f32 x)) :test #'equal)
                (member 'x (dioph-float-bithack-alternatives '(fneg :f32 (fneg :f32 x))) :test #'equal)))

    ;; Explicit ring polynomial simplification via dioph-try-rewrite
    (check "dioph-try-gf2-bool-mux"
           (dioph-poly-equiv-p
            (dioph-try-rewrite '(logior a (logand a b)) :ring :gf2-bool)
            'a :ring :gf2-bool))
    (check "dioph-try-mod8-cancel"
           (eql (dioph-try-rewrite '(+ (* 255 x) x) :ring '(:mod 8)) 0))

    ;; Live Diophantine rational/weighted division synthesis & bit-exact verification
    (let* ((bc1-src '(floor (+ c1 c0 c0) 3))
           (bc1-opt (dioph-try-rewrite bc1-src :dioph-domain '((c0 0 255) (c1 0 255))))
           (bc3-src '(floor (+ (* 6 a0) a1) 7))
           (bc3-opt (dioph-try-rewrite bc3-src :dioph-domain '((a0 0 255) (a1 0 255))))
           (bc4-src '(floor (+ (* 4 a0) a1) 5))
           (bc4-opt (dioph-try-rewrite bc4-src :dioph-domain '((a0 0 255) (a1 0 255))))
           (astc-src '(floor (+ (* c 255) 32768) 65535))
           (astc-opt (dioph-try-rewrite astc-src :dioph-domain '((c 0 65535))))
           (d255-src '(floor x 255))
           (d255-opt (dioph-try-rewrite d255-src :dioph-domain '((x 0 65535))))
           (d255r-src '(floor (+ x 127) 255))
           (d255r-opt (dioph-try-rewrite d255r-src :dioph-domain '((x 0 65025)))))
      (check "dioph-ir-bc1-synth"
             (and bc1-opt (dioph-domain-equiv-p bc1-src bc1-opt '((c0 0 31) (c1 0 31)))) bc1-opt)
      (check "dioph-ir-bc3-synth"
             (and bc3-opt (dioph-domain-equiv-p bc3-src bc3-opt '((a0 0 31) (a1 0 31)))) bc3-opt)
      (check "dioph-ir-bc4-synth"
             (and bc4-opt (dioph-domain-equiv-p bc4-src bc4-opt '((a0 0 31) (a1 0 31)))) bc4-opt)
      (check "dioph-ir-astc-u16-u8"
             (equal astc-opt '(ash (+ (* c 255) 32895) -16)) astc-opt)
      (check "dioph-ir-div255"
             (equal d255-opt '(ash (+ (+ x 1) (ash (+ x 1) -8)) -8)) d255-opt)
      (check "dioph-ir-div255-round"
             (equal d255r-opt '(ash (+ (+ x 128) (ash (+ x 128) -8)) -8)) d255r-opt))
    (format t "dioph-try-rewrite: ok~%")

    (format t "core_rules_cas failures: ~D~%" failures)
    (unless (= failures 0)
      (error "core_rules_cas failed with ~D failures" failures))))
