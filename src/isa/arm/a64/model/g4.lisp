;;;; g4.lisp - the A64 model of Google's Tensor G4 (Pixel 9: Cortex-X4, A720, A520): ARMv9.2-A.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Facts read from the attached Pixel 9 (tokay), Android 17, kernel 6.1.194, on 2026-12-14:
;;;;
;;;;   AT_HWCAP  #xefffffff   fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp asimdhp cpuid
;;;;                          asimdrdm jscvt fcma lrcpc dcpop sha3 sm3 sm4 asimddp sha512 sve asimdfhm dit
;;;;                          uscat ilrcpc flagm ssbs paca pacg
;;;;   AT_HWCAP2 #x805ef3ff   dcpodp sve2 sveaes svepmull svebitperm svesha3 svesm4 flagm2 frint svei8mm
;;;;                          bf16 dgh bti mte afp mte3 wfxt
;;;;
;;;; The clusters (src/sys/android/arm64/sched.lisp): 0-3 Cortex-A520 at 1.95 GHz (capacity 191),
;;;; 4-6 Cortex-A720 at 2.6 GHz (741), 7 Cortex-X4 at 3.105 GHz (1024).
;;;;
;;;;   :fp16       FP16 and AdvSIMD half precision (FPHP, ASIMDHP)
;;;;   :lse        LSE atomics (ATOMICS)
;;;;   :rdm        SQRDMLAH/SQRDMLSH (ASIMDRDM)
;;;;   :jscvt      FJCVTZS (JSCVT)
;;;;   :rcpc       LDAPR (LRCPC)
;;;;   :rcpc2      LDAPUR, STLUR (ILRCPC)
;;;;   :dotprod    SDOT, UDOT (ASIMDDP)
;;;;   :flagm      CFINV, RMIF, SETF8, SETF16 (FLAGM)
;;;;   :frintts    FRINT32X/Z, FRINT64X/Z (HWCAP2 FRINT)
;;;;   :pauth      PAC*, AUT* (PACA and PACG)
;;;;   :bti        BTI landing pads (HWCAP2 BTI)
;;;;   :dgh        DC GVA/GZVA (HWCAP2 DGH)
;;;;   :bf16       BFCVT (HWCAP2 BF16)
;;;;   :sve        SVE (HWCAP SVE), :sve2 SVE2 (HWCAP2 SVE2)
;;;;   :i8mm       the 8-bit dot product (HWCAP2 I8MM): USDOT and SUDOT described
;;;;   :mte        memory tagging (HWCAP2 MTE), with tagged addresses enabled in the process
;;;;               (PR_GET_TAGGED_ADDR_CTRL = #x1: enabled, check mode none; GrapheneOS enables MTE).
;;;; The SVE policy, from the measured vector length and throughput: PR_SVE_GET_VL is 16 bytes (128 bits, 4 fp32
;;;; lanes), and SVE fp32 FMA on the X4 is about 55 GFLOP/s against NEON's 59.5 (about 1.0x). SVE here buys
;;;; predication and ISA coverage, not wider vectors: prefer NEON and i8mm for throughput, and use SVE where a
;;;; predicate, a gather/scatter or an instruction NEON lacks is what pays.

(in-package :isa.a64)

(defmodel g4 :family a64 :isa a64
  :doc "Tensor G4 (Pixel 9): ARMv9.2-A, FP16, LSE, RDM, DotProd, FlagM, PAuth, BTI, SVE2 at 128-bit VL, i8mm, BF16, MTE"
  ;; Model the prime Cortex-X4 (TRM 102484), not the other clusters.
  ;; Scheduling estimates in cycles, including one for a predicted redirect.
  ;; Conservative paired-round estimate from the A78 family, not measured.
  ;; Latency, reciprocal throughput and operations per instruction. Reserve
  ;; twelve vector registers for keys and scratch. Two extra XORs per lane.
  :aes-costs ((:key-first 2 0.5 1) (:mix 2 0.5 1))
  :sha-costs ((:sha256-h1 6 2 1) (:sha256-h2 6 2 1) (:sha256-msg0 2 0.5 1) (:sha256-su1 4 1 1)
              (:sha1-c 4 1 1) (:sha1-p 4 1 1) (:sha1-m 4 1 1) (:sha1-h 2 0.5 1) (:sha1-su0 2 0.5 1) (:sha1-su1 2 0.5 1))
  :crc-costs ((:clmul 2 0.5 1) (:crc32 2 0.5 1))
  :ctr-layout (:vector-budget 20 :gpr-budget 8 :branch-bytes 4 :pad-step 4 :lane-overhead 8)
  :cache-line 64 :l1i-size 65536 :l1i-ways 4 :l1d-size 65536 :l1d-ways 4
  :load-use-latency 4 :mispredict 10 :taken-branch-penalty 1
  :rob-entries 384 :int-prf 288 :vec-prf 288 :load-queue 128 :store-queue 96
  :bypass-domain-penalty 2 :store-forward-ok-lat 4 :store-forward-fail-lat 12
  :wide-pipe-mode :none :wide-freq-penalty 0.0
  :prefetch-streams 24 :prefetch-peak-lines 24 :prefetch-max-stride 4096
  :prefetch-patterns (:unit-stream :const-stride :spatial-region :indirect-table) :prefetch-page-stop-p t
  :dram-channels 4 :dram-subchannels 2 :dram-bank-groups 4 :dram-channel-stride 256 :dram-row-bytes 4096
  :dram-trefi-ns 3900 :dram-trfc-ns 280 :dram-trcd-rp-ns 28 :dram-tccd-s-cyc 4 :dram-tccd-l-cyc 8
  :dram-base-lat-cyc 280 :cpu-ghz-tenths 34 :tlb-l1-entries 96 :tlb-l2-entries 2048 :tlb-miss-walk-cyc 26
  ;; Cortex-X4 prime execution ports: 6 int ALU, 3 load, 2 store, 2 branch, 4 ASIMD (2 with crypto/permute).
  :ports ("B" "I" "M" "L" "S" "V0" "V1" "V2" "V3")
  :port-caps (("B" . 2) ("I" . 6) ("M" . 2) ("L" . 3) ("S" . 2)
              ("V0" . 1) ("V1" . 1) ("V2" . 1) ("V3" . 1))
  :pipe-width 8 :pipe-queue 32 :macro-fusion t :vector-regs 32 :gpr-regs 31
  :port-classes ((:alu 1 0.17 1 ("I"))
                 (:cmp 1 0.17 1 ("I") :fusible :branch)
                 (:load 4 0.33 1 ("L"))
                 (:store 1 0.5 1 ("S"))
                 (:vec-alu 2 0.25 1 ("V0" "V1" "V2" "V3"))
                 (:vec-shuffle 2 0.5 1 ("V0" "V1"))
                 (:crypto-round 2 0.5 1 ("V0" "V1"))
                 (:branch 1 0.5 1 ("B"))
                 (:serialize 20 20 8 ("I" "M") :serializing t))
  :features (:fp16 :lse :lse2 :rdm :jscvt :rcpc :rcpc2 :dotprod :flagm :frintts :pauth :bti :dgh :bf16
                  :sve :sve2 :i8mm :mte)
  :hwcap #xefffffff
  :hwcap2 #x805ef3ff
  :sve-vl 16
  :tagged-addr #x1
  ;; the EL1 state the HLE OS owns, which EL0 cannot see (mte.lisp): allocation tag access is
  ;; enabled (SCTLR/HCR/SCR and PSTATE.TCO allow it), no tag is excluded, and GCR_EL1.RRND is 1
  ;; (random tags; RGSR_EL1 is never read)
  :mte-access t
  :gcr-exclude 0
  :gcr-rrnd t)
