;;;; cost.lisp - declarative Cell Broadband Engine PPU (PPE) cost model.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Models the Cell PPE (64-bit PowerISA 2.02 + VMX at 3.2 GHz, dual-issue in-order,
;;;; two SMT threads, 32 KiB L1I + 32 KiB L1D + 512 KiB L2 + 256 MiB XDR main RAM).
;;;; Pipeline latencies and issue ports follow [CBEPH] (Cell Broadband Engine Programming
;;;; Handbook, PPE Execution Pipeline); interconnect latencies, streaming bandwidths, and
;;;; in-order effective IPC are calibrated against real 2006 Cell BE hardware measurements
;;;; captured via the 79.8 MHz PowerPC timebase (mftb).
;;;;
;;;; Registering CELL-PPU preserves the build's *COST-CPU* (so host-CPU builds targeting
;;;; x86-64/AArch64 keep their own host cost model) and records the Cell PPU model in
;;;; *PPC-COST*. Core's FIND-COST-MODEL and COST-KIND-UNITS query CELL-PPU directly.

(in-package :isa.ppc)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *ppc-cost* nil "the Cell PPU cost model symbol (CELL-PPU)")

  (defun register-ppc-cost (name unit doc props rows)
    "Register a PPC cost model in core without clobbering the build's *COST-CPU*."
    (let ((cpu *cost-cpu*))
      (core::register-cost-model name :ppc :cpu unit doc props rows)
      (setq *cost-cpu* cpu *ppc-cost* name)
      name))

  (register-ppc-cost
   'cell-ppu :cycle
   "Cell Broadband Engine PPE (64-bit PowerPC + VMX, 3.2 GHz, dual-issue in-order, 32 KiB L1 / 512 KiB L2 / 256 MiB XDR)"
   '(:clock-mhz 3200
     :cores 1
     :smt-threads 2
     :issue-width 2
     :in-order t
     :features ("ppc64" "vmx" "fsqrt")
     ;; Memory hierarchy capacities and access latencies ([CBEPH])
     :l1i-size 32768
     :l1d-size 32768
     :l2-size 524288
     :xdr-bytes 268435456
     :cache-line 128
     :l1-hit-cycles 2
     :l2-hit-cycles 24
     :xdr-miss-cycles 280
     :xdr-peak-mbps 25600
     ;; Real 79.8 MHz mftb silicon calibration: single-PPE VMX 2 MiB XDR stream = 1.18 GB/s
     :xdr-stream-mbps 1200
     ;; 23-stage in-order PPE effective IPC (milli-IPC) calibrated from W1 scalar (374.8 ns / 356 insns)
     ;; and W2 VMX (30,965 ns / 24,584 insns + L2 misses): ~0.30-0.33 IPC
     :in-order-ipc-milli 330
     ;; Control-flow and OS penalties (23-stage in-order pipeline)
     :branch-mispredict-cycles 23
     ;; Store-to-load forwarding (LHS) stall when 8-byte std feeds 16-byte lvx or stvx feeds ld
     ;; ([CBEPH], *(unverified: to be measured on console)*)
     :lhs-stall-cycles 40
     :syscall-cycles 1600
     :dispatch-overhead-ns 40
     ;; Cross-domain transfer & sync parameters (79.8 MHz mftb real-silicon calibrated)
     ;; PPU<->SPU mailbox kickoff+wait round-trip measured 1,568 ns (1,887.1 - 319.2 ns) -> 785 ns one-way
     :spu-mbox-kick-ns 785
     :spu-signal-ns 110
     :rsx-fifo-write-ns 80
     ;; Real-silicon 64 KiB uncached PPE GDDR3 readback measured 8,592.4 us (7.63 MB/s)
     :gddr3-read-mbps 8
     :gddr3-write-mbps 4000
     :gddr3-read-setup-ns 350
     ;; Domain descriptor for heterogeneous DAG solvers
     :domain :ppu
     :capabilities (:scalar :control :branch :syscall :vmx :dma-kick :fifo-write :coherent-xdr)
     :local-memory :l2
     :local-capacity-bytes 524288
     :backing-memory :xdr)
   '(;; Fixed-point unit (FXU) & branch unit (BRU)
     (:alu      (:x 2   1.0  1 "FXU"     :cbeph))
     (:setcc    (:x 2   1.0  1 "FXU"     :cbeph))
     (:shift    (:x 2   1.0  1 "FXU"     :cbeph))
     (:bitcnt   (:x 2   1.0  1 "FXU"     :cbeph))
     (:mul      (:x 9   2.0  1 "FXU"     :cbeph))
     (:mulh     (:x 11  4.0  1 "FXU"     :cbeph))
     (:div32    (:x 36  36.0 1 "FXU"     :cbeph))
     (:div64    (:x 68  68.0 1 "FXU"     :cbeph))
     (:branch   (:x 2   1.0  1 "BRU"     :cbeph))
     (:syscall  (:x 1600 1600.0 1 "BRU"  :est))
     ;; Load/store unit (LSU): L1 hit latency; L2/XDR misses priced separately
     (:load     (:x 2   1.0  1 "LSU"     :cbeph))
     (:store    (:x 1   1.0  1 "LSU"     :cbeph))
     (:atomic   (:x 30  24.0 1 "LSU"     :est))
     ;; Scalar floating-point unit (FPU: 10-cycle pipeline, unpipelined div/sqrt)
     (:fadd     (:x 10  1.0  1 "FPU"     :cbeph))
     (:fmul     (:x 10  1.0  1 "FPU"     :cbeph))
     (:fma      (:x 10  1.0  1 "FPU"     :cbeph))
     (:fcmp     (:x 10  1.0  1 "FPU"     :cbeph))
     (:fcvt     (:x 10  1.0  1 "FPU"     :cbeph))
     (:cvt-f2i  (:x 10  1.0  1 "FPU"     :cbeph))
     (:cvt-i2f  (:x 10  1.0  1 "FPU"     :cbeph))
     (:fminmax  (:x 10  1.0  1 "FPU"     :cbeph))
     (:fround   (:x 10  1.0  1 "FPU"     :cbeph))
     (:fdiv32   (:x 56  56.0 1 "FPU"     :cbeph))
     (:fdiv64   (:x 74  74.0 1 "FPU"     :cbeph))
     (:fsqrt32  (:x 56  56.0 1 "FPU"     :cbeph))
     (:fsqrt64  (:x 74  74.0 1 "FPU"     :cbeph))
     (:libm     (:x 48  32.0 1 "FPU"     :est))
     ;; VMX / AltiVec unit (VXU: 128-bit 4x32-bit, simple / complex / permute / FP)
     (:valu     (:x 2   1.0  1 "VSFX"    :cbeph))
     (:vcomplex (:x 7   1.0  1 "VCFX"    :cbeph))
     (:vperm    (:x 2   1.0  1 "VPERM"   :cbeph))
     (:vfadd    (:x 12  1.0  1 "VFP"     :cbeph))
     (:vfmul    (:x 12  1.0  1 "VFP"     :cbeph))
     (:vfma     (:x 12  1.0  1 "VFP"     :cbeph))
     (:vload    (:x 3   1.0  1 "LSU"     :cbeph))
     (:vstore   (:x 2   1.0  1 "LSU"     :cbeph))))

  ;; Core kind -> Cell PPU class mapping (128-bit VMX where vectorizable, else scalar)
  (defcostkinds :ppc
    :widths ((:x 128 "vmx"))
    :rows ((:alu :valu 32) (:setcc :valu 32) (:shift :valu 32)
           (:mul :vcomplex 32) (:mulh :mulh nil)
           (:div32 :div32 nil) (:div64 :div64 nil) (:bitcnt :bitcnt nil)
           (:load :vload 32) (:store :vstore 32) (:branch :branch nil)
           (:fadd :vfadd 32) (:fmul :vfmul 32) (:fma :vfma 32)
           (:fdiv32 :fdiv32 nil) (:fdiv64 :fdiv64 nil)
           (:fsqrt32 :fsqrt32 nil) (:fsqrt64 :fsqrt64 nil)
           (:fminmax :vfadd 32) (:fcmp :vfadd 32)
           (:fcvt :vfadd 32) (:cvt-f2i :vfadd 32) (:cvt-i2f :vfadd 32)
           (:fround :vfadd 32) (:libm :libm nil)))

  (defparameter *ppc-vmx-perm-stems*
    '("VPERM" "VPK" "VUPK" "VMRG" "VSPLT" "VSLDOI" "VSL" "VSR" "VSLO" "VSRO")
    "VMX mnemonic prefixes executing on the VPERM pipeline")

  (defparameter *ppc-vmx-fp-stems*
    '("VADDFP" "VSUBFP" "VMADDFP" "VNMSUBFP" "VMINFP" "VMAXFP" "VCMP" "VCF" "VCT"
      "VREFP" "VRSQRTEFP" "VEXPTEFP" "VLOGEFP" "VRFI")
    "VMX mnemonic prefixes executing on the 12-cycle VFP pipeline")

  (defparameter *ppc-vmx-complex-stems*
    '("VMUL" "VMSUM" "VMHRADDSHS" "VMLADDUHM" "VSUM")
    "VMX mnemonic prefixes executing on the 7-cycle VCFX pipeline")

  (defun ppc-starts-with-any (name prefixes)
    (some (lambda (p)
            (and (>= (length name) (length p))
                 (string= p name :end2 (length p))))
          prefixes))

  (defun ppc-insn-class (insn)
    "Classify a PPU instruction (symbol or insn-info) into a CELL-PPU cost class."
    (let* ((i (if (symbolp insn) (find-insn 'ppu insn) insn))
           (name (and i (string-upcase (symbol-name (insn-name i))))))
      (when name
        (cond
          ;; Atomics / reservations
          ((member name '("LWARX" "LDARX" "STWCX." "STDCX.") :test #'string=) :atomic)
          ;; System calls
          ((string= name "SC") :syscall)
          ;; VMX loads / stores
          ((or (ppc-starts-with-any name '("LVX" "LVE" "LVSL" "LVSR" "LVLX" "LVRX"))
               (string= name "LVXL"))
           :vload)
          ((ppc-starts-with-any name '("STVX" "STVE" "STVLX" "STVRX")) :vstore)
          ;; VMX compute pipes
          ((char= (char name 0) #\V)
           (cond
             ((ppc-starts-with-any name *ppc-vmx-fp-stems*) :vfma)
             ((ppc-starts-with-any name *ppc-vmx-complex-stems*) :vcomplex)
             ((ppc-starts-with-any name *ppc-vmx-perm-stems*) :vperm)
             (t :valu)))
          ;; Scalar divides / multiplies
          ((member name '("DIVD" "DIVDU") :test #'string=) :div64)
          ((member name '("DIVW" "DIVWU") :test #'string=) :div32)
          ((member name '("MULLD" "MULHD" "MULHDU") :test #'string=) :mulh)
          ((member name '("MULLI" "MULLW" "MULHW" "MULHWU") :test #'string=) :mul)
          ;; Scalar FP divides / sqrts / ops
          ((string= name "FDIVS") :fdiv32)
          ((string= name "FDIV") :fdiv64)
          ((string= name "FSQRTS") :fsqrt32)
          ((string= name "FSQRT") :fsqrt64)
          ((ppc-starts-with-any name '("FMADD" "FMSUB" "FNMADD" "FNMSUB")) :fma)
          ((ppc-starts-with-any name '("FMUL")) :fmul)
          ((ppc-starts-with-any name '("FCMP")) :fcmp)
          ((ppc-starts-with-any name '("FCTI")) :cvt-f2i)
          ((ppc-starts-with-any name '("FCFI")) :cvt-i2f)
          ((ppc-starts-with-any name '("FRSP" "FABS" "FNABS" "FNEG" "FMR" "FSEL")) :fcvt)
          ((ppc-starts-with-any name '("FADD" "FSUB" "FRES" "FRSQRTE")) :fadd)
          ;; Bit-count / shift / rotate
          ((ppc-starts-with-any name '("CNTLZ" "POPCNT")) :bitcnt)
          ((ppc-starts-with-any name '("SLW" "SLD" "SRW" "SRD" "SRAW" "SRAD" "RLW" "RLD")) :shift)
          ;; Branches
          ((or (string= name "B") (ppc-starts-with-any name '("BC" "BCLR" "BCCTR"))) :branch)
          ;; Scalar loads / stores (after VMX & atomics)
          ((ppc-starts-with-any name '("LBZ" "LHZ" "LHA" "LWZ" "LWA" "LD" "LFS" "LFD" "LMW" "LSW" "LHBR" "LWBR" "LDBR")) :load)
          ((ppc-starts-with-any name '("STB" "STH" "STW" "STD" "STFS" "STFD" "STMW" "STSW" "STHBR" "STWBR" "STDBR")) :store)
          ;; Fallback: inspect instruction semantics via core's COST-SEM-KINDS
          ;; (:setcc and :shift from CR0/XER flag packing are priced with :alu)
          ((insn-body i)
           (let* ((core::*isa-context* 'ppu)
                  (kinds (remove-if (lambda (k) (member k '(:alu :setcc :shift)))
                                    (cost-sem-kinds (insn-body i) 64 'ppu i))))
             (if kinds (first kinds) :alu)))
          (t :alu)))))

  (defun ppc-insn-cost (insn &optional (model 'cell-ppu))
    "-> (values cost-entry class) for PPU instruction INSN under MODEL (default CELL-PPU)."
    (let ((i (if (symbolp insn) (find-insn 'ppu insn) insn)))
      (when i
        (if (eq (costm-isa (find-cost-model model)) :ppc)
            (let ((cls (ppc-insn-class i)))
              (values (and cls (cost-class-entry model cls)) cls))
            (when (insn-body i)
              (let ((core::*isa-context* 'ppu))
                (cost-sem-entry (insn-body i) model 'ppu i)))))))

  (defun ppc-insn-cost-units (insn &optional (model 'cell-ppu))
    "INSN's integer matcher price (COST-UNITS) under MODEL (default CELL-PPU)."
    (cost-units (ppc-insn-cost insn model)))

  (defun ppc-working-set-latency-cycles (bytes &optional (model 'cell-ppu))
    "Effective PPU load latency in cycles for WORKING-SET BYTES (L1 <= 32 KiB, L2 <= 512 KiB, else XDR)."
    (let ((props (costm-props (find-cost-model model))))
      (cond ((<= bytes (getf props :l1d-size)) (getf props :l1-hit-cycles))
            ((<= bytes (getf props :l2-size)) (getf props :l2-hit-cycles))
            (t (getf props :xdr-miss-cycles)))))

  (defun ppc-gddr3-transfer-ns (bytes &key (direction :read) (model 'cell-ppu))
    "Nanoseconds for PPU direct access to RSX GDDR3 VRAM (readback measured 7.63 MB/s uncached on silicon)."
    (if (<= bytes 0)
        0
        (let* ((props (costm-props (find-cost-model model)))
               (mbps (if (eq direction :read)
                         (getf props :gddr3-read-mbps)
                         (getf props :gddr3-write-mbps)))
               (setup (if (eq direction :read) (getf props :gddr3-read-setup-ns) 80)))
          (+ setup (ceiling (* bytes 1000) mbps)))))

  (defun ppc-work-cost-ns (&key (ops '((:alu . 1))) (items 1) (working-set-bytes 0)
                                (vectorizable-p nil) (branch-mispredicts 0) (syscalls 0)
                                (mem-bytes 0) (gddr3-read-bytes 0) (gddr3-write-bytes 0)
                                (model 'cell-ppu))
    "Total estimated PPU execution time in nanoseconds from declarative CELL-PPU facts:
     compute (scalar or 4-lane VMX) + cache-tier miss penalty + branch mispredicts +
     syscalls + XDR streaming + RSX GDDR3 read/write penalties."
    (let* ((m (find-cost-model model))
           (props (costm-props m))
           (mhz (getf props :clock-mhz))
           (issue-w (getf props :issue-width))
           (cycles-per-item 0.0d0))
      (dolist (op ops)
        (let* ((kind (car op))
               (cnt (cdr op))
               (u (if vectorizable-p
                      (multiple-value-bind (v why) (cost-kind-units m kind)
                        (declare (ignore why))
                        (or v 1.0d0))
                      (let ((e (cost-class-entry m kind)))
                        (if e (float (cost-rtp e) 1d0) 1.0d0)))))
          ;; Dual-issue in-order scalar gets modest ILP (~1.35x); VMX is single-pipe per unit
          (let ((eff (if vectorizable-p u (/ u (min 1.35d0 (float issue-w 1d0))))))
            (incf cycles-per-item (* cnt eff)))))
      (let* ((compute-cycles (ceiling (* items cycles-per-item)))
             ;; Cache-line miss latency scaled by working-set tier above L1
             (lines (ceiling (max 0 mem-bytes) (getf props :cache-line)))
             (mem-lat (ppc-working-set-latency-cycles working-set-bytes m))
             (miss-cycles (if (> working-set-bytes (getf props :l1d-size))
                              (* lines (max 0 (- mem-lat (getf props :l1-hit-cycles))))
                              0))
             ;; Sustained XDR bandwidth floor when streaming past L2
             (xdr-stream-ns (if (and (> working-set-bytes (getf props :l2-size)) (> mem-bytes 0))
                                (ceiling (* mem-bytes 1000) (getf props :xdr-stream-mbps))
                                0))
             (br-cycles (* branch-mispredicts (getf props :branch-mispredict-cycles)))
             (sys-cycles (* syscalls (getf props :syscall-cycles)))
             (total-cycles (+ compute-cycles miss-cycles br-cycles sys-cycles))
             (cpu-ns (max xdr-stream-ns (ceiling (* total-cycles 1000) mhz)))
             (gddr3-ns (+ (ppc-gddr3-transfer-ns gddr3-read-bytes :direction :read :model m)
                          (ppc-gddr3-transfer-ns gddr3-write-bytes :direction :write :model m))))
        (+ (getf props :dispatch-overhead-ns) cpu-ns gddr3-ns)))))

;; the PPE's code: 128-byte lines from the L2, else from memory. It is in order, so the wait is felt in full: what it
;; prefetches of its code is not described here (:ahead nil), which makes the price an upper one
(core::defcodemap cell-ppu
  :of cell-ppu
  :levels ((:l1i :size :l1i-size :line :cache-line)
           (:l2 :size :l2-size :line :cache-line :latency :l2-hit-cycles)
           (:memory :size :xdr-bytes :line :cache-line :latency :xdr-miss-cycles))
  :source "[CBEPH], as the table above")
