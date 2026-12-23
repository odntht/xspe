;;;; cputopo_rt.lisp - runtime/build-time CPU cluster tiering (src/core/cputopo.lisp) and A64 HWCAP
;;;;                   feature decoding (src/isa/a64/state.lisp) against src/isa/a64/model/g4.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(let ((fails 0))
  (flet ((check (name ok detail)
           (if ok
               (format t "OK ~A~%" name)
               (progn
                 (incf fails)
                 (format t "FAIL ~A: ~A~%" name detail)))))
    ;; ---- 1. Build-time cluster tiering & heterogeneity ----
    (let ((three-tier '((0 :kind :a520 :cpus (0 1 2 3) :cores 4 :smt 1 :clock-mhz 1950 :l3-kib 0 :capacity 191)
                        (1 :kind :a720 :cpus (4 5 6)   :cores 3 :smt 1 :clock-mhz 2600 :l3-kib 0 :capacity 741)
                        (2 :kind :x4   :cpus (7)       :cores 1 :smt 1 :clock-mhz 3105 :l3-kib 0 :capacity 1024)))
          (two-tier   '((0 :kind :eff  :cpus (0 1 2 3) :cores 4 :smt 1 :clock-mhz 1800 :l3-kib 0 :capacity 400)
                        (1 :kind :big  :cpus (4 5 6 7) :cores 4 :smt 1 :clock-mhz 2800 :l3-kib 0 :capacity 1024)))
          (asym-l3    '((0 :kind :core :cpus (0 1 2 3) :cores 2 :smt 2 :clock-mhz 5700 :l3-kib 98304 :capacity 1024)
                        (1 :kind :core :cpus (4 5 6 7) :cores 2 :smt 2 :clock-mhz 5700 :l3-kib 32768 :capacity 1024)))
          (symmetric  '((0 :kind :core :cpus (0 1 2 3) :cores 4 :smt 1 :clock-mhz 3600 :l3-kib 16384 :capacity 1024))))
      (check "bt-3tier-hetero" (not (null (core::topo-heterogeneous-p three-tier))) three-tier)
      (check "bt-3tier-tiers"
             (equal (core::topo-cluster-tiers three-tier) '((0 . :eff) (1 . :perf) (2 . :prime)))
             (core::topo-cluster-tiers three-tier))
      (check "bt-3tier-max-hz"
             (= (core::topo-max-clock-hz three-tier) 3105000000)
             (core::topo-max-clock-hz three-tier))
      (check "bt-2tier-tiers"
             (equal (core::topo-cluster-tiers two-tier) '((0 . :eff) (1 . :prime)))
             (core::topo-cluster-tiers two-tier))
      (check "bt-asym-l3-hetero" (not (null (core::topo-heterogeneous-p asym-l3))) asym-l3)
      (check "bt-asym-l3-tiers"
             (equal (core::topo-cluster-tiers asym-l3) '((0 . :prime) (1 . :prime)))
             (core::topo-cluster-tiers asym-l3))
      (check "bt-sym-not-hetero" (null (core::topo-heterogeneous-p symmetric)) symmetric)
      (check "bt-sym-tiers"
             (equal (core::topo-cluster-tiers symmetric) '((0 . :prime)))
             (core::topo-cluster-tiers symmetric)))

    ;; ---- 2. Runtime static-subset CPU topology table ----
    ;; 2a. Empty table
    (core::cpu-rt-topo-reset)
    (check "rt-empty-count" (= (core::cpu-rt-topo-count) 0) (core::cpu-rt-topo-count))
    (check "rt-empty-hetero" (= (core::cpu-rt-topo-heterogeneous-p) 0) (core::cpu-rt-topo-heterogeneous-p))
    (check "rt-empty-max-hz" (= (core::cpu-rt-topo-max-hz) 0) (core::cpu-rt-topo-max-hz))
    (check "rt-empty-oob-mask" (= (core::cpu-rt-topo-mask-lo 0) 0) (core::cpu-rt-topo-mask-lo 0))

    ;; 2b. 3-tier big.LITTLE (A520 + A720 + X4)
    (core::cpu-rt-topo-reset)
    (core::cpu-rt-topo-add #x0f 0 4 1 1950 0 191  #x41d80)
    (core::cpu-rt-topo-add #x70 0 3 1 2600 0 741  #x41d81)
    (core::cpu-rt-topo-add #x80 0 1 1 3105 0 1024 #x41d82)
    (check "rt-3tier-count" (= (core::cpu-rt-topo-count) 3) (core::cpu-rt-topo-count))
    (check "rt-3tier-hetero" (= (core::cpu-rt-topo-heterogeneous-p) 1) (core::cpu-rt-topo-heterogeneous-p))
    (check "rt-3tier-fastest" (= (core::cpu-rt-topo-fastest) 2) (core::cpu-rt-topo-fastest))
    (check "rt-3tier-slowest" (= (core::cpu-rt-topo-slowest) 0) (core::cpu-rt-topo-slowest))
    (check "rt-3tier-pick-prime" (= (core::cpu-rt-topo-pick 0) 2) (core::cpu-rt-topo-pick 0))
    (check "rt-3tier-pick-perf"  (= (core::cpu-rt-topo-pick 1) 1) (core::cpu-rt-topo-pick 1))
    (check "rt-3tier-pick-eff"   (= (core::cpu-rt-topo-pick 2) 0) (core::cpu-rt-topo-pick 2))
    (check "rt-3tier-max-hz" (= (core::cpu-rt-topo-max-hz) 3105000000) (core::cpu-rt-topo-max-hz))
    (check "rt-3tier-masks"
           (and (= (core::cpu-rt-topo-mask-lo 0) #x0f)
                (= (core::cpu-rt-topo-mask-lo 1) #x70)
                (= (core::cpu-rt-topo-mask-lo 2) #x80)
                (= (core::cpu-rt-topo-mask-hi 2) 0))
           (list (core::cpu-rt-topo-mask-lo 0) (core::cpu-rt-topo-mask-lo 1) (core::cpu-rt-topo-mask-lo 2)))

    ;; 2c. 2-tier big.LITTLE (middle tier falls back to fastest)
    (core::cpu-rt-topo-reset)
    (core::cpu-rt-topo-add #x0f 0 4 1 1800 0 400  #x41d03)
    (core::cpu-rt-topo-add #xf0 0 4 1 2800 0 1024 #x41d07)
    (check "rt-2tier-pick-prime" (= (core::cpu-rt-topo-pick 0) 1) (core::cpu-rt-topo-pick 0))
    (check "rt-2tier-pick-perf"  (= (core::cpu-rt-topo-pick 1) 1) (core::cpu-rt-topo-pick 1))
    (check "rt-2tier-pick-eff"   (= (core::cpu-rt-topo-pick 2) 0) (core::cpu-rt-topo-pick 2))

    ;; 2d. Equal speed, asymmetric L3 tie-break (cluster 1 has larger L3)
    (core::cpu-rt-topo-reset)
    (core::cpu-rt-topo-add #x00ff 0 4 2 5700 32768 1024 0)
    (core::cpu-rt-topo-add #xff00 0 4 2 5700 98304 1024 0)
    (check "rt-l3-hetero" (= (core::cpu-rt-topo-heterogeneous-p) 1) (core::cpu-rt-topo-heterogeneous-p))
    (check "rt-l3-fastest" (= (core::cpu-rt-topo-fastest) 1) (core::cpu-rt-topo-fastest))

    ;; 2e. Symmetric single cluster
    (core::cpu-rt-topo-reset)
    (core::cpu-rt-topo-add #xff 0 4 2 4500 32768 1024 0)
    (check "rt-sym-not-hetero" (= (core::cpu-rt-topo-heterogeneous-p) 0) (core::cpu-rt-topo-heterogeneous-p))
    (check "rt-sym-all-tiers-0"
           (and (= (core::cpu-rt-topo-pick 0) 0)
                (= (core::cpu-rt-topo-pick 1) 0)
                (= (core::cpu-rt-topo-pick 2) 0))
           (list (core::cpu-rt-topo-pick 0) (core::cpu-rt-topo-pick 1) (core::cpu-rt-topo-pick 2)))

    ;; 2f. Capacity bound (16 clusters max)
    (core::cpu-rt-topo-reset)
    (dotimes (i 18) (core::cpu-rt-topo-add (ash 1 i) 0 1 1 (+ 1000 (* i 100)) 0 1024 0))
    (check "rt-cap-bound"
           (= (core::cpu-rt-topo-count) core::+cpu-rt-max-clusters+)
           (core::cpu-rt-topo-count))

    ;; ---- 3. A64 AT_HWCAP / AT_HWCAP2 feature decoding ----
    (let* ((g4-mask (isa.a64::a64-hwcap-feature-mask #xefffffff #x805ef3ff))
           (g4-feats (isa.a64::a64-hwcap-features #xefffffff #x805ef3ff))
           (model-feats (core::model-prop 'isa.a64::g4 :features))
           (same-set (and (= (length g4-feats) (length model-feats))
                          (every (lambda (f) (member f model-feats)) g4-feats)
                          (every (lambda (f) (member f g4-feats)) model-feats))))
      (check "a64-hwcap-g4-mask" (= g4-mask #x3ffff) g4-mask)
      (check "a64-hwcap-g4-model-parity" same-set (list g4-feats model-feats)))

    (check "a64-hwcap-v80"
           (and (= (isa.a64::a64-hwcap-feature-mask #x000000ff 0) 0)
                (null (isa.a64::a64-hwcap-features #x000000ff 0)))
           (isa.a64::a64-hwcap-features #x000000ff 0))
    (check "a64-hwcap-v82-dp"
           (and (= (isa.a64::a64-hwcap-feature-mask #x00100700 0) #x23)
                (equal (isa.a64::a64-hwcap-features #x00100700 0) '(:fp16 :lse :dotprod)))
           (isa.a64::a64-hwcap-features #x00100700 0))
    (check "a64-hwcap-partial-fp16-pauth"
           (and (= (isa.a64::a64-hwcap-feature-mask (logior (ash 1 9) (ash 1 30)) 0) 0)
                (= (isa.a64::a64-hwcap-feature-mask (logior (ash 1 10) (ash 1 31)) 0) 0))
           (list (isa.a64::a64-hwcap-feature-mask (logior (ash 1 9) (ash 1 30)) 0)
                 (isa.a64::a64-hwcap-feature-mask (logior (ash 1 10) (ash 1 31)) 0)))
    (check "a64-hwcap2-individual"
           (equal (isa.a64::a64-hwcap-features 0 (logior (ash 1 1) (ash 1 13) (ash 1 14) (ash 1 17)
                                                         (ash 1 18) (ash 1 8) (ash 1 15)))
                  '(:sve2 :i8mm :bf16 :bti :mte :frintts :dgh))
           (isa.a64::a64-hwcap-features 0 (logior (ash 1 1) (ash 1 13) (ash 1 14) (ash 1 17)
                                                  (ash 1 18) (ash 1 8) (ash 1 15))))
    (check "a64-hwcap-dit-not-flagm"
           (and (= (isa.a64::a64-hwcap-feature-mask (ash 1 24) 0) 0)
                (= (isa.a64::a64-hwcap-feature-mask (ash 1 27) 0) (ash 1 6))
                (equal (isa.a64::a64-hwcap-features (ash 1 27) 0) '(:flagm)))
           (list (isa.a64::a64-hwcap-feature-mask (ash 1 24) 0)
                 (isa.a64::a64-hwcap-feature-mask (ash 1 27) 0)))
    (check "a64-hwcap-lse2-uscat"
           (and (= (isa.a64::a64-hwcap-feature-mask (ash 1 25) 0) (ash 1 17))
                (equal (isa.a64::a64-hwcap-features (ash 1 25) 0) '(:lse2)))
           (list (isa.a64::a64-hwcap-feature-mask (ash 1 25) 0)
                 (isa.a64::a64-hwcap-features (ash 1 25) 0)))

    (format t "TOTAL fails=~D~%" fails)
    (when (> fails 0)
      (error "core_cputopo_rt: ~D check(s) failed" fails))))
