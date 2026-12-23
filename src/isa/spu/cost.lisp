;;;; cost.lisp - declarative Cell Broadband Engine SPU (SPE) and MFC DMA cost model.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Models the Cell SPE (6 usable 128-bit SIMD cores at 3.2 GHz, dual-issue in-order
;;;; even/odd pipeline, strict 256 KiB Local Store, MFC DMA up to 16 KiB per command
;;;; over the 25.6 GB/s-per-port EIB ring). Instruction pipe assignments and latencies
;;;; follow [SPUISA] and [CBEPH] (Cell Broadband Engine Programming Handbook, SPU
;;;; Instruction Latencies); MFC DMA setup/wait, sustained XDR streaming bandwidth,
;;;; PPU<->SPU mailbox round-trip, and effective in-order loop IPC are calibrated against
;;;; real 2006 Cell BE hardware measurements captured via the 79.8 MHz timebase (mftb) and
;;;; SPU decrementer.
;;;;
;;;; Registering CELL-SPU preserves the build's *COST-CPU* and records the Cell SPU
;;;; model in *SPU-COST*. Core's FIND-COST-MODEL and COST-KIND-UNITS query CELL-SPU.

(in-package :isa.spu)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *spu-cost* nil "the Cell SPU cost model symbol (CELL-SPU)")

  (defun register-spu-cost (name unit doc props rows)
    "Register an SPU cost model in core without clobbering the build's *COST-CPU*."
    (let ((cpu *cost-cpu*))
      (core::register-cost-model name :spu :cpu unit doc props rows)
      (setq *cost-cpu* cpu *spu-cost* name)
      name))

  (register-spu-cost
   'cell-spu :cycle
   "Cell Broadband Engine SPE (6 usable 128-bit SIMD cores at 3.2 GHz, even/odd dual-issue, 256 KiB Local Store, MFC DMA)"
   '(:clock-mhz 3200
     :cores 6
     :issue-width 2
     :dual-pipe (:even :odd)
     :in-order t
     :features ("spu-1.2" "mfc-dma" "simd-128")
     ;; Strict Local Store residency limit (256 KiB per SPE)
     :local-store-bytes 262144
     :default-code-bytes 32768
     :ls-load-cycles 6
     ;; MFC DMA parameters ([CBEPH] limits; setup/wait calibrated from 319.2 ns 128 B SPU dec)
     :mfc-max-dma-bytes 16384
     :mfc-max-list-elements 2048
     :mfc-queue-depth 16
     :mfc-setup-ns 75
     :mfc-list-elem-ns 12
     :mfc-tag-wait-ns 70
     ;; Interconnect bandwidths (MB/s) & sync latencies (ns), calibrated from 79.8 MHz mftb silicon runs:
     ;;   - 6x SPE ping-pong 2 MiB XDR stream measured 11.61-11.65 GB/s (361.4 us)
     ;;   - PPU<->SPU mailbox kickoff+wait round-trip measured 1,568 ns (1,887.1 - 319.2 ns)
     ;;   - Uncached 64 KiB GDDR3 readback measured 7.63 MB/s (8,592.4 us)
     ;;   - In-order 1x SPE SAXPY loop effective IPC ~0.55 (6-cyc lqd/fma RAW + unhinted brnz)
     :eib-port-mbps 25600
     :xdr-peak-mbps 25600
     :xdr-effective-mbps 11600
     :spu-ls-mbps 25600
     :gddr3-read-mbps 8
     :gddr3-write-mbps 4000
     :dispatch-overhead-ns 1570
     :in-order-ipc-milli 550
     :spu-signal-ns 80
     :mfc-atomic-ns 95
     ;; SPU branch mispredict penalty and hbr/hbra/hbrr hint window ([CBEPH] 20.3, unverified;
     ;; RO is a 9-bit signed word offset -> -256..+255 instructions)
     :branch-mispredict-cycles 18
     :branch (:miss 18 :taken nil :expects :falls
              :hint (:ahead :insns 8 :cycles 11 :reach-fwd 255 :reach-bwd 256)
              :miss-source :documented :taken-source :unknown
              :ref "[CBEPH] 20.3 (unverified)")
     ;; a hinted branch costs its issue alone when the hint stands at least this many instructions (four pairs)
     ;; and then this many cycles before it; nearer than the instructions it has no effect, between the two the
     ;; branch waits. It holds until the next hint, so before a loop it serves every turn ([CBEPH] 1.11, 24.3.3.3
     ;; to 24.3.3.5, p. 702-705)
     :hint-lead-insns 8
     :hint-lead-cycles 11
     ;; Domain descriptor for heterogeneous DAG solvers
     :domain :spu
     :capabilities (:simd :branchless :dma-stream :mfc-atomic :spu-signal :fp32-vec :int-vec)
     :local-memory :ls
     :local-capacity-bytes 262144
     :backing-memory :xdr)
   '(;; Even pipe (Pipe 0: compute)
     (:fx2      (:x 2   1.0 1 "EVEN-FX2" :cbeph))
     (:fx3      (:x 4   1.0 1 "EVEN-FX3" :cbeph))
     (:sp       (:x 6   1.0 1 "EVEN-SP"  :cbeph))
     (:fint     (:x 7   1.0 1 "EVEN-SP"  :cbeph))
     (:dp       (:x 13  7.0 1 "EVEN-DP"  :cbeph))
     (:est-fdiv (:x 28  8.0 1 "EVEN-SP"  :est))
     (:est-fsqt (:x 24  6.0 1 "EVEN-SP"  :est))
     (:est-idiv (:x 36 12.0 1 "EVEN-FX2" :est))
     ;; Odd pipe (Pipe 1: permute, Local Store, branch, channel/MFC)
     (:perm     (:x 4   1.0 1 "ODD-PERM" :cbeph))
     (:ls       (:x 6   1.0 1 "ODD-LS"   :cbeph))
     (:br       (:x 4   1.0 1 "ODD-BR"   :cbeph))
     (:chan     (:x 6   1.0 1 "ODD-CH"   :cbeph))
     (:nop      (:x 0   1.0 1 "EVEN-ODD" :cbeph))))

  ;; Core kind -> Cell SPU 128-bit SIMD lane mapping (4x32-bit, 2x64-bit)
  (defcostkinds :spu
    :widths ((:x 128 "simd-128"))
    :rows ((:alu :fx2 32) (:setcc :fx2 32) (:shift :fx3 32)
           (:mul :fint 32) (:mulh :fint 32)
           (:div32 :est-idiv 32) (:div64 :est-idiv 64) (:bitcnt :fx2 32)
           (:load :ls 32) (:store :ls 32) (:branch :br nil)
           (:fadd :sp 32) (:fmul :sp 32) (:fma :sp 32)
           (:fdiv32 :est-fdiv 32) (:fdiv64 :dp 64)
           (:fsqrt32 :est-fsqt 32) (:fsqrt64 :dp 64)
           (:fminmax :sp 32) (:fcmp :fx2 32)
           (:fcvt :sp 32) (:cvt-f2i :sp 32) (:cvt-i2f :sp 32)
           (:fround :sp 32) (:libm :est-fdiv 32)))

  (defparameter *spu-odd-ls-ops*
    '("LQD" "LQX" "LQA" "LQR" "STQD" "STQX" "STQA" "STQR"))

  (defparameter *spu-odd-br-ops*
    '("BR" "BRA" "BRSL" "BRASL" "BI" "BISL" "BISLED" "BIZ" "BINZ" "BIHZ" "BIHNZ"
      "BRZ" "BRNZ" "BRHZ" "BRHNZ" "HBR" "HBRA" "HBRR" "IRET"
      "HEQ" "HGT" "HLGT" "HEQI" "HGTI" "HLGTI"))

  (defparameter *spu-odd-chan-ops*
    '("RDCH" "WRCH" "RCHCNT" "MFSPR" "MTSPR" "STOP" "STOPD" "SYNC" "DSYNC" "LNOP"))

  (defparameter *spu-odd-perm-ops*
    '("SHUFB" "ROTQBY" "ROTQBYI" "ROTQBYBI" "ROTQBI" "ROTQBII"
      "ROTQMBY" "ROTQMBYI" "ROTQMBYBI" "ROTQMBI" "ROTQMBII"
      "SHLQBY" "SHLQBYI" "SHLQBYBI" "SHLQBI" "SHLQBII"
      "GB" "GBH" "GBB" "FSM" "FSMH" "FSMB"
      "CBD" "CHD" "CWD" "CDD" "CBX" "CHX" "CWX" "CDX"
      "FREST" "FRSQEST"))

  (defparameter *spu-even-fx3-ops*
    '("SHL" "SHLH" "SHLI" "SHLHI" "ROT" "ROTH" "ROTI" "ROTHI"
      "ROTM" "ROTHM" "ROTMI" "ROTHMI" "ROTMA" "ROTMAH" "ROTMAI" "ROTMAHI"
      "ABSDB" "AVGB" "SUMB"))

  (defparameter *spu-even-fint-ops*
    '("MPY" "MPYU" "MPYI" "MPYUI" "MPYA" "MPYH" "MPYS"
      "MPYHH" "MPYHHA" "MPYHHU" "MPYHHAU"))

  (defparameter *spu-even-sp-ops*
    '("FA" "FS" "FM" "FMA" "FMS" "FNMS" "CFLTS" "CFLTU" "CSFLT" "CUFLT"
      "FESD" "FRDS" "FI" "FSCRRD" "FSCRWR"))

  (defparameter *spu-even-dp-ops*
    '("DFA" "DFS" "DFM" "DFMA" "DFMS" "DFNMS"
      "DFCEQ" "DFCGT" "DFCMEQ" "DFCMGT" "DFTSV"))

  (defun spu-insn-class (insn)
    "Classify an SPU instruction (symbol or insn-info) into a CELL-SPU cost class."
    (let* ((i (if (symbolp insn) (find-insn 'spu insn) insn))
           (name (and i (string-upcase (symbol-name (insn-name i))))))
      (when name
        (cond
          ((string= name "NOP") :nop)
          ((member name *spu-odd-ls-ops* :test #'string=) :ls)
          ((member name *spu-odd-br-ops* :test #'string=) :br)
          ((member name *spu-odd-chan-ops* :test #'string=) :chan)
          ((member name *spu-odd-perm-ops* :test #'string=) :perm)
          ((member name *spu-even-dp-ops* :test #'string=) :dp)
          ((member name *spu-even-sp-ops* :test #'string=) :sp)
          ((member name *spu-even-fint-ops* :test #'string=) :fint)
          ((member name *spu-even-fx3-ops* :test #'string=) :fx3)
          (t :fx2)))))

  (defun spu-insn-pipe (insn)
    "Execution pipeline (:even or :odd) of SPU instruction INSN."
    (let ((cls (spu-insn-class insn)))
      (if (member cls '(:perm :ls :br :chan)) :odd :even)))

  (defun spu-insn-cost (insn &optional (model 'cell-spu))
    "-> (values cost-entry class) for SPU instruction INSN under MODEL (default CELL-SPU)."
    (let ((i (if (symbolp insn) (find-insn 'spu insn) insn)))
      (when i
        (if (eq (costm-isa (find-cost-model model)) :spu)
            (let ((cls (spu-insn-class i)))
              (values (and cls (cost-class-entry model cls)) cls))
            (when (insn-body i)
              (cost-sem-entry (insn-body i) model 'spu i))))))

  (defun spu-insn-cost-units (insn &optional (model 'cell-spu))
    "INSN's integer matcher price (COST-UNITS) under MODEL (default CELL-SPU)."
    (cost-units (spu-insn-cost insn model)))

  (defun spu-usable-ls-bytes (&key (code-bytes nil) (model 'cell-spu))
    "Usable data bytes inside one SPU's strict 256 KiB Local Store after CODE-BYTES."
    (let* ((props (costm-props (find-cost-model model)))
           (ls (getf props :local-store-bytes))
           (cb (or code-bytes (getf props :default-code-bytes))))
      (max 0 (- ls cb))))

  (defun spu-ls-fits-p (working-set-bytes &key (code-bytes nil) (model 'cell-spu))
    "T when WORKING-SET-BYTES fits inside one SPU's 256 KiB Local Store without streaming/tiling."
    (<= working-set-bytes (spu-usable-ls-bytes :code-bytes code-bytes :model model)))

  (defun spu-dma-chunks (bytes &optional (model 'cell-spu))
    "-> (values num-chunks needs-dma-list-p) for an MFC DMA transfer of BYTES (max 16 KiB/chunk)."
    (if (<= bytes 0)
        (values 0 nil)
        (let* ((max-chunk (getf (costm-props (find-cost-model model)) :mfc-max-dma-bytes))
               (n (ceiling bytes max-chunk)))
          (values n (> n 1)))))

  (defun spu-dma-time-ns (bytes &key (space :xdr) (direction :get) (wait-p t) (model 'cell-spu))
    "Nanoseconds for an SPU MFC DMA transfer of BYTES between Local Store and SPACE (:xdr, :ls, :gddr3).
     DIRECTION is :get (SPACE -> LS) or :put (LS -> SPACE). Accounts for 16 KiB max chunk / DMA list
     overhead and the asymmetric ~8 MB/s (7.63 MB/s silicon-measured) GDDR3 readback penalty."
    (if (<= bytes 0)
        0
        (let* ((m (find-cost-model model))
               (props (costm-props m))
               (mbps (ecase space
                       (:xdr (getf props :xdr-effective-mbps))
                       (:ls (getf props :spu-ls-mbps))
                       (:gddr3 (if (eq direction :get)
                                   (getf props :gddr3-read-mbps)
                                   (getf props :gddr3-write-mbps))))))
          (multiple-value-bind (chunks list-p) (spu-dma-chunks bytes m)
            (+ (getf props :mfc-setup-ns)
               (if list-p (* chunks (getf props :mfc-list-elem-ns)) 0)
               (ceiling (* bytes 1000) mbps)
               (if wait-p (getf props :mfc-tag-wait-ns) 0))))))

  (defun spu-work-cost-ns (&key (ops '((:fma . 1))) (items 1) (input-bytes 0) (output-bytes 0)
                                (working-set-bytes nil) (spu-count 1) (double-buffer-p t)
                                (code-bytes nil) (src-space :xdr) (dst-space :xdr)
                                (model 'cell-spu))
    "Total estimated SPU execution time in nanoseconds from declarative CELL-SPU facts:
     PPU->SPU dispatch + even/odd dual-pipe SIMD compute across SPU-COUNT cores (1..6) +
     MFC DMA ingress/egress + strict 256 KiB Local Store tiling/streaming when working set
     exceeds usable LS capacity.
     -> (values total-ns plist-breakdown)."
    (let* ((m (find-cost-model model))
           (props (costm-props m))
           (mhz (getf props :clock-mhz))
           (max-spus (getf props :cores))
           (nspus (max 1 (min max-spus spu-count)))
           (usable-ls (spu-usable-ls-bytes :code-bytes code-bytes :model m))
           (ws (or working-set-bytes (+ input-bytes output-bytes)))
           (ws-per-spu (ceiling ws nspus))
           (fits-p (<= ws-per-spu usable-ls))
           (even-cycles 0.0d0)
           (odd-cycles 0.0d0))
      ;; Dual-issue even/odd pipe balance: compute ops run on even pipe, loads/stores/permutes on odd pipe
      (dolist (op ops)
        (let* ((kind (car op))
               (cnt (cdr op)))
          (multiple-value-bind (u why) (cost-kind-units m kind)
            (declare (ignore why))
            (let ((c (* cnt (or u 0.25d0))))
              (if (member kind '(:load :store :branch))
                  (incf odd-cycles c)
                  (incf even-cycles c))))))
      (let* ((cycles-per-item (max even-cycles odd-cycles))
             (items-per-spu (ceiling items nspus))
             (compute-cycles (ceiling (* items-per-spu cycles-per-item)))
             (compute-ns (ceiling (* compute-cycles 1000) mhz))
             ;; Aggregate XDR/EIB bandwidth contention across N active SPUs
             (in-per-spu (ceiling input-bytes nspus))
             (out-per-spu (ceiling output-bytes nspus))
             (dispatch-ns (getf props :dispatch-overhead-ns))
             ;; Streaming / tiling when per-SPU working set exceeds 256 KiB Local Store
             (tile-cap (if double-buffer-p (max 16384 (floor usable-ls 2)) (max 16384 usable-ls)))
             (tiles (if fits-p 1 (max 2 (ceiling ws-per-spu tile-cap))))
             ;; Per-tile DMA & compute
             (in-tile (ceiling in-per-spu tiles))
             (out-tile (ceiling out-per-spu tiles))
             (dma-in-tile (spu-dma-time-ns in-tile :space src-space :direction :get :wait-p t :model m))
             (dma-out-tile (spu-dma-time-ns out-tile :space dst-space :direction :put :wait-p t :model m))
             (comp-tile (ceiling compute-ns tiles))
             ;; Shared XDR bus floor when multiple SPUs stream simultaneously
             (xdr-total-bytes (+ (if (eq src-space :xdr) input-bytes 0)
                                 (if (eq dst-space :xdr) output-bytes 0)))
             (xdr-bus-floor-ns (if (> xdr-total-bytes 0)
                                   (ceiling (* xdr-total-bytes 1000) (getf props :xdr-effective-mbps))
                                   0))
             ;; Double-buffered pipeline overlaps interior tile DMA with compute; single-buffered serializes
             (exec-ns
               (cond
                 (fits-p
                  (max xdr-bus-floor-ns (+ dma-in-tile compute-ns dma-out-tile)))
                 (double-buffer-p
                  (let* ((tile-step (max comp-tile (+ dma-in-tile dma-out-tile)))
                         ;; Extra tiling boundary sync & DMA list setup per tile
                         (tiling-overhead (* tiles (getf props :mfc-tag-wait-ns))))
                    (max xdr-bus-floor-ns
                         (+ dma-in-tile (* tiles tile-step) dma-out-tile tiling-overhead))))
                 (t
                  (max xdr-bus-floor-ns
                       (* tiles (+ dma-in-tile comp-tile dma-out-tile (getf props :mfc-tag-wait-ns)))))))
             (total-ns (+ dispatch-ns exec-ns)))
        (values total-ns
                (list :total-ns total-ns
                      :dispatch-ns dispatch-ns
                      :compute-ns compute-ns
                      :dma-in-ns (* tiles dma-in-tile)
                      :dma-out-ns (* tiles dma-out-tile)
                      :spu-count nspus
                      :ls-fits-p fits-p
                      :tiles tiles
                      :usable-ls-bytes usable-ls))))))
