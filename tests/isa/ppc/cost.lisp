;;;; cost.lisp - declarative Cell PPU (PPE) cost model tests (ppu_cost).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.ppc)

(defun check (what ok)
  (unless ok (error "FAILED: ~A" what)))

;; 1. CELL-PPU is registered without clobbering *COST-CPU*
(check "cell-ppu registered" (not (null (find-cost-model 'cell-ppu nil))))
(check "*ppc-cost* is cell-ppu" (eq *ppc-cost* 'cell-ppu))
(check "*cost-cpu* preserved as generic-cpu" (eq *cost-cpu* 'generic-cpu))
(check "cell-ppu :lhs-stall-cycles is 40" (eql (cost-model-prop 'cell-ppu :lhs-stall-cycles) 40))

;; 2. Per-instruction classes and Cell PPE cycle timings
(dolist (spec '((add      :alu      2   1.0)
                (addi     :alu      2   1.0)
                (mullw    :mul      9   2.0)
                (mulld    :mulh     11  4.0)
                (divw     :div32    36  36.0)
                (divd     :div64    68  68.0)
                (lwz      :load     2   1.0)
                (stw      :store    1   1.0)
                (lwarx    :atomic   30  24.0)
                (fadd     :fadd     10  1.0)
                (fdivs    :fdiv32   56  56.0)
                (fdiv     :fdiv64   74  74.0)
                (vmaddfp  :vfma     12  1.0)
                (vperm    :vperm    2   1.0)
                (vmulosh  :vcomplex 7   1.0)
                (lvx      :vload    3   1.0)
                (stvx     :vstore   2   1.0)
                (sc       :syscall  1600 1600.0)))
  (destructuring-bind (mnem want-cls want-lat want-rtp) spec
    (multiple-value-bind (e cls) (ppc-insn-cost mnem)
      (check (format nil "~A class" mnem) (eq cls want-cls))
      (check (format nil "~A lat" mnem) (= (cost-lat e) want-lat))
      (check (format nil "~A rtp" mnem) (= (cost-rtp e) want-rtp))
      (format t "~8A class ~8A lat ~4D rtp ~6,1F units ~D~%"
              mnem cls (cost-lat e) (cost-rtp e) (ppc-insn-cost-units mnem)))))

;; 3. Core DEFCOSTKINDS integration (4x32-bit VMX vs scalar)
(let ((fma-u (cost-kind-units 'cell-ppu :fma))
      (div-u (cost-kind-units 'cell-ppu :div64)))
  (check "VMX FMA is 0.25 cyc/lane" (< (abs (- fma-u 0.25d0)) 1d-6))
  (check "scalar div64 is 68 cyc" (< (abs (- div-u 68.0d0)) 1d-6))
  (format t "kind units: :fma ~,3F :div64 ~,1F~%" fma-u div-u))

;; 4. Cache hierarchy working-set latency tiers: L1 (32 KiB) < L2 (512 KiB) < XDR (>512 KiB)
(let ((l1 (ppc-working-set-latency-cycles 16384))
      (l2 (ppc-working-set-latency-cycles 262144))
      (xdr (ppc-working-set-latency-cycles 2097152)))
  (check "L1 < L2 < XDR" (< l1 l2 xdr))
  (format t "working-set latency (cycles): L1=~D L2=~D XDR=~D~%" l1 l2 xdr))

;; 5. Asymmetric PPU GDDR3 access penalty (read ~8 MB/s [7.63 MB/s silicon-measured] vs write ~4000 MB/s)
(let ((rd64k (ppc-gddr3-transfer-ns 65536 :direction :read))
      (wr64k (ppc-gddr3-transfer-ns 65536 :direction :write)))
  (check "PPU GDDR3 readback > 200x slower than write" (> rd64k (* 200 wr64k)))
  (format t "PPU 64 KiB GDDR3: read ~D ns vs write ~D ns (~Dx slower)~%"
          rd64k wr64k (floor rd64k wr64k)))

;; 6. Workload pricing monotonicity (L1 vs XDR, clean vs branch-heavy, scalar vs VMX)
(let ((t-l1   (ppc-work-cost-ns :ops '((:alu . 4)) :items 1024 :working-set-bytes 8192 :mem-bytes 4096))
      (t-xdr  (ppc-work-cost-ns :ops '((:alu . 4)) :items 1024 :working-set-bytes 2097152 :mem-bytes 4096))
      (t-br   (ppc-work-cost-ns :ops '((:alu . 4)) :items 1024 :working-set-bytes 8192 :branch-mispredicts 100))
      (t-vmx  (ppc-work-cost-ns :ops '((:fma . 8)) :items 16384 :working-set-bytes 65536 :vectorizable-p t))
      (t-scal (ppc-work-cost-ns :ops '((:fma . 8)) :items 16384 :working-set-bytes 65536 :vectorizable-p nil)))
  (check "XDR tier slower than L1" (> t-xdr t-l1))
  (check "branch mispredicts add penalty" (> t-br t-l1))
  (check "VMX faster than scalar FPU" (< t-vmx t-scal))
  (format t "work (ns): L1=~D XDR=~D br-miss=~D vmx=~D scalar=~D~%" t-l1 t-xdr t-br t-vmx t-scal))

(format t "ppu_cost: ok~%")
