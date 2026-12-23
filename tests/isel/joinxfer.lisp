;;;; joinxfer.lisp - Host-neutral :join split-register transfer costing and joined-vs-split choice.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Verifies that:
;;;;   1. CELL-PPU declares :lhs-stall-cycles (40) and :ppc exposes it via :join-xfer-cost,
;;;;      while :x86 defaults to 0.
;;;;   2. On a host with a non-zero :join-xfer-cost (Cell PPU), a trivial 128-bit :join op
;;;;      (R5900 POR) compares the joined :v128 plan (1 + 3*40 = 121) against the split
;;;;      2x64-bit scalar writes (cost 2) and picks the cheaper split scalar plan.
;;;;   3. On a host with :join-xfer-cost 0, the same R5900 POR picks the joined :v128 plan.
;;;;   4. On a host with :join-xfer-cost 40, a multi-lane :join op (R5900 PADDB) whose split
;;;;      form has no cheaper scalar plan still selects the joined :v128 plan with its full
;;;;      transfer cost (1 + 3*40 = 121).

(in-package :isel)

(defun jx-assert (what ok)
  (unless ok (error "FAIL joinxfer: ~A" what)))

;; 1. Declarative Cell PPU LHS stall property and host-table query
(jx-assert "cell-ppu declares :lhs-stall-cycles 40"
           (eql (cost-model-prop 'isa.ppc::cell-ppu :lhs-stall-cycles) 40))
(jx-assert ":ppc host reports 40 via host-join-xfer-cost"
           (eql (with-isel-host ((isel-host :ppc)) (host-join-xfer-cost)) 40))
(jx-assert ":x86 host reports 0 via host-join-xfer-cost"
           (eql (with-isel-host ((isel-host :x86)) (host-join-xfer-cost)) 0))

;; 2. Synthetic :v128 tiles on top of :ppc's derived scalar tiles (independent of VMX tile PRs)
(let* ((base-ppc (isel-host :ppc))
       (vmx-tiles
         (list
          (list :op :test-vor :params '(a b) :okinds '(:v128 :v128) :rkind :v128
                :body '(wrap 128 (logior a b)))
          (list :op :test-vaddubm :params '(a b) :okinds '(:v128 :v128) :rkind :v128
                :body '(wrap 128 (vmap 8 (lambda (%L0 %L1) (wrap 8 (+ %L0 %L1))) a b)))))
       (ppc-with-vmx
         (append (list :tiles (lambda () (append (funcall (host-entry base-ppc :tiles)) vmx-tiles))
                       :cost (lambda (op kind)
                               (if (member op '(:test-vor :test-vaddubm))
                                   1
                                   (funcall (host-entry base-ppc :cost) op kind)))
                       :leaf-p (lambda (x kind fields)
                                 (if (eq kind :v128)
                                     (or (and (consp x) (member (car x) '(:reg :rf :slot))) (static-p x))
                                     (funcall (host-entry base-ppc :leaf-p) x kind fields)))
                       :leaf-cost (lambda (x kind)
                                    (if (eq kind :v128) 0
                                        (funcall (host-entry base-ppc :leaf-cost) x kind))))
                 base-ppc))
       (cheap-host (append (list :join-xfer-cost (lambda () 0)) ppc-with-vmx))
       (por-insn (find-insn 'isa.mips::r5900 'isa.mips::por))
       (paddb-insn (find-insn 'isa.mips::r5900 'isa.mips::paddb)))

  (flet ((search-one (host insn)
           (let* ((rows (guest-search 'isa.mips::r5900 host
                                      :names (list (insn-name insn))
                                      :strategy :cover :no-stores t))
                  (variants (cdr (first rows))))
             ;; Pick the general non-r0 variant (writes the destination register)
             (find-if (lambda (v)
                        (some (lambda (w) (member (caar w) '(:gpr :rf))) (third v)))
                      variants))))

    ;; Case A1: POR on Cell PPU (:join-xfer-cost 40) -> split 2x64-bit scalar wins (cost 2 vs 121)
    (let ((v (search-one ppc-with-vmx por-insn)))
      (jx-assert "POR on PPU finds a variant" (not (null v)))
      (jx-assert (format nil "POR on PPU picks split scalar (got targets ~S cost ~S)"
                         (mapcar #'car (third v)) (first v))
                 (and (= (length (third v)) 2)
                      (assoc :gpr (third v) :key #'car)
                      (assoc :rf (third v) :key #'car)
                      (not (some (lambda (w)
                                   (and (eq (caar w) :rf)
                                        (core::same-name-p (second (car w)) 'isa.mips::gprq)))
                                 (third v)))
                      (<= (first v) 4))))

    ;; Case A2: POR with :join-xfer-cost 0 -> joined 128-bit :v128 wins (cost 1)
    (let ((v (search-one cheap-host por-insn)))
      (jx-assert "POR with 0 transfer cost finds a variant" (not (null v)))
      (jx-assert (format nil "POR with 0 transfer cost picks joined :v128 (got targets ~S cost ~S)"
                         (mapcar #'car (third v)) (first v))
                 (and (= (length (third v)) 1)
                      (eq (caar (first (third v))) :rf)
                      (core::same-name-p (second (car (first (third v)))) 'isa.mips::gprq)
                      (= (first v) 1))))

    ;; Case B: PADDB on Cell PPU (:join-xfer-cost 40) -> joined 128-bit VMX wins with 1 + 3*40 = 121
    (let ((v (search-one ppc-with-vmx paddb-insn)))
      (jx-assert "PADDB on PPU finds a variant" (not (null v)))
      (jx-assert (format nil "PADDB on PPU picks joined :v128 at cost 121 (got targets ~S cost ~S)"
                         (mapcar #'car (third v)) (first v))
                 (and (= (length (third v)) 1)
                      (eq (caar (first (third v))) :rf)
                      (core::same-name-p (second (car (first (third v)))) 'isa.mips::gprq)
                      (= (first v) 121))))))

(format t "joinxfer: PASS~%")
