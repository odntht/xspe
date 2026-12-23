;;;; ldst.lisp - A64 integer loads and stores, the exclusives, the ordered accesses, SVC, written by hand from the stubs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As int.lisp: the Sail of gen/stubs.lisp ([SCARLETNX]'s a64.sail, from
;;;; [SAILARM]) in the normalized vocabulary (docs/norm.md). The execute
;;;; functions of a64.sail's loads and stores
;;;; (execute_aarch64_instrs_memory_single_general_*, _pair_general_*,
;;;; _literal_general, _exclusive_*, _ordered*) all do the same steps, which
;;;; the macros below write once:
;;;;
;;;;   address = X[n] or the SP for Rn 31; + offset unless post-indexed
;;;;   a load: X[t] = the data, zero- or sign-extended to regsize (Rt 31 is XZR)
;;;;   a store: the data is X[t] (XZR for Rt 31), read before the write-back
;;;;   the write-back: Xn or the SP = address (+ offset when post-indexed)
;;;;
;;;; nx.sail's fixups: little-endian data, no alignment fault (of the SP's
;;;; or of an access), no tag check; a CONSTRAINED UNPREDICTABLE encoding (a
;;;; load's write-back register its destination, a pair's two destinations
;;;; one, a store-exclusive's status register one it reads) runs as it is
;;;; written, in the order the Sail writes. A prefetch does nothing. The
;;;; acquire and release forms (LDAR, STLR, LDAXR, STLXR, LDAPR, LDAPUR, STLUR,
;;;; LDLAR, STLLR) are the plain accesses, each with the order it keeps for
;;;; threads that run at once beside it (:order, core's order.lisp).
;;;;
;;;; A field a decode clause fixes in part (size<0> at 30 of a W or X load,
;;;; opc<0> at 22 of a signed byte or halfword load, opc<1> at 31 of a pair)
;;;; is unnamed in gen/enc.lisp: each of its values is an instruction here,
;;;; -32 or -64 by the register size (DEFA64X fixes the bit).

(in-package :isa.a64)

;;; ---- the steps -------------------------------------------------------------------------

;; a57 (mmu.lisp): with Rn the SP, a stack pointer not 16-byte aligned is an SP
;; alignment fault (EC #x26) when SCTLR_ELx.SA (SA0 at EL0) is set
;; (CheckSPAlignment); nothing in el0
(defmacro sp-align-check ()
  (if (a64-has :el3)
      '(when (and (= rn 31) (/= (logand (aref (a64-x cpu) 31) 15) 0)
                  (= (bit-at (let ((el (a64-el cpu)))
                               (case el (0 (ash (sreg sctlr-el1) -1)) (1 (sreg sctlr-el1)) (2 (sreg sctlr-el2))
                                     (t (sreg sctlr-el3))))
                             3)
                     1))
        (raise-sync +ec-sp-align+ 0))
      nil))

;; a57: an access that must be aligned to BYTES (an exclusive, an acquire, a
;; release: ARMv8.0's AArch64.UnalignedAccessFaults), unaligned, is an
;; Alignment fault; ACC +acc-write+ for a store; nothing in el0
(defmacro aligned-check (addr bytes acc)
  (if (a64-has :el3)
      `(when (= (a64-check-aligned cpu ,addr ,bytes ,acc) 1) (return-from a64-sem 0))
      nil))

;; one register: OP :load, :store or :prefetch, of DATASIZE bits, a load
;; into REGSIZE bits (SIGNED: sign-extended), at Xn|SP + OFFSET; MODE
;; :offset, :pre (written back) or :post (the address is Xn|SP, Xn|SP +
;; OFFSET written back)
(defmacro ldst1 (op regsize datasize signed offset mode &optional aligned)
  `(let* ((base (progn (sp-align-check) (xreg-sp rn 64)))
          (off ,offset)
          (addr ,(if (eq mode :post) 'base '(wrap 64 (+ base off)))))
     ,@(when aligned `((aligned-check addr ,(floor datasize 8) ,(if (eq op :store) '+acc-write+ 0))))
     ,(ecase op
        (:load `(let ((data (mem ,datasize addr)))
                  (set-x rt ,regsize ,(if signed `(wrap ,regsize (sext ,datasize data)) 'data))))
        (:store `(set-mem ,datasize addr (xreg rt ,datasize)))
        (:prefetch nil))
     ,@(ecase mode
         (:offset nil)
         (:pre '((set-x-sp rn 64 addr)))
         (:post '((set-x-sp rn 64 (wrap 64 (+ addr off))))))))

;; a pair: Rt at the address, Rt2 at the next DATASIZE bits; a load of
;; words SIGNED (LDPSW) into 64 bits
(defmacro ldst2 (op datasize signed offset mode)
  (let ((regsize (if signed 64 datasize)) (bytes (floor datasize 8)))
    `(let* ((base (progn (sp-align-check) (xreg-sp rn 64)))
            (off ,offset)
            (addr ,(if (eq mode :post) 'base '(wrap 64 (+ base off)))))
       ,(ecase op
          (:load `(let ((data1 (mem ,datasize addr)) (data2 (mem ,datasize (wrap 64 (+ addr ,bytes)))))
                    (set-x rt ,regsize ,(if signed `(wrap 64 (sext 32 data1)) 'data1))
                    (set-x rt2 ,regsize ,(if signed `(wrap 64 (sext 32 data2)) 'data2))))
          (:store `(let ((data1 (xreg rt ,datasize)) (data2 (xreg rt2 ,datasize)))
                     (set-mem ,datasize addr data1)
                     (set-mem ,datasize (wrap 64 (+ addr ,bytes)) data2))))
       ,@(ecase mode
           (:offset nil)
           (:pre '((set-x-sp rn 64 addr)))
           (:post '((set-x-sp rn 64 (wrap 64 (+ addr off)))))))))

;; the register offset: ExtendReg(m, option, S ? scale : 0); an option with
;; bit 1 clear (UXTB, UXTH, SXTB, SXTH) is undefined
(defmacro reg-offset (scale) `(extend-reg 64 rm option (* s ,scale)))
(defmacro unless-reg-option (&body body)
  `(if (= (bit-at option 1) 0) (raise :illegal) (progn ,@body)))

;;; ---- the single register forms ---------------------------------------------------------
;;; (defldst name base fixes op regsize datasize signed scale) defines NAME's
;;; post-indexed, pre-indexed and unsigned offset forms (BASE,
;;; BASE-pre-idx, BASE-immediate-unsigned), its unscaled form (UNSCALED),
;;; its unprivileged one (UNPRIV, EL0's as any other: nx.sail) and its
;;; register offset (REG), each on its encoding with FIXES fixed.

(defmacro ldst1-unpriv (op regsize datasize signed)
  `(progn ,@(when (a64-has :el3) '((setf (a64-unpriv cpu) 1)))
          (ldst1 ,op ,regsize ,datasize ,signed (sext 9 imm9) :offset)))

;; [a64.sail] execute_aarch64_instrs_memory_single_general_immediate_signed_post_idx,
;; _pre_idx, _immediate_unsigned, _immediate_signed_offset_normal and _unpriv, _register
(defa64x ldr-32-post ldr-imm-gen ((30 0)) (:doc "ldr-32, post-indexed") (ldst1 :load 32 32 nil (sext 9 imm9) :post))
(defa64x ldr-32-pre ldr-imm-gen-pre-idx ((30 0)) (:doc "ldr-32, pre-indexed") (ldst1 :load 32 32 nil (sext 9 imm9) :pre))
(defa64x ldr-32-uimm ldr-imm-gen-immediate-unsigned ((30 0)) (:doc "ldr-32, unsigned offset")
  (:atomic :op :load :width 32 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :load 32 32 nil (ash imm12 2) :offset))
(defa64x ldr-32-unscaled ldur-gen ((30 0)) (:doc "ldr-32, unscaled (ldur, stur)") (ldst1 :load 32 32 nil (sext 9 imm9) :offset))
(defa64x ldr-32-unpriv ldtr ((30 0)) (:doc "ldr-32, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 32 32 nil))
(defa64x ldr-32-reg ldr-reg-gen ((30 0)) (:doc "ldr-32, register offset") (unless-reg-option (ldst1 :load 32 32 nil (reg-offset 2) :offset)))
(defa64x ldr-64-post ldr-imm-gen ((30 1)) (:doc "ldr-64, post-indexed") (ldst1 :load 64 64 nil (sext 9 imm9) :post))
(defa64x ldr-64-pre ldr-imm-gen-pre-idx ((30 1)) (:doc "ldr-64, pre-indexed") (ldst1 :load 64 64 nil (sext 9 imm9) :pre))
(defa64x ldr-64-uimm ldr-imm-gen-immediate-unsigned ((30 1)) (:doc "ldr-64, unsigned offset")
  (:atomic :op :load :width 64 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :load 64 64 nil (ash imm12 3) :offset))
(defa64x ldr-64-unscaled ldur-gen ((30 1)) (:doc "ldr-64, unscaled (ldur, stur)") (ldst1 :load 64 64 nil (sext 9 imm9) :offset))
(defa64x ldr-64-unpriv ldtr ((30 1)) (:doc "ldr-64, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 64 64 nil))
(defa64x ldr-64-reg ldr-reg-gen ((30 1)) (:doc "ldr-64, register offset") (unless-reg-option (ldst1 :load 64 64 nil (reg-offset 3) :offset)))
(defa64x str-32-post str-imm-gen ((30 0)) (:doc "str-32, post-indexed") (ldst1 :store 32 32 nil (sext 9 imm9) :post))
(defa64x str-32-pre str-imm-gen-pre-idx ((30 0)) (:doc "str-32, pre-indexed") (ldst1 :store 32 32 nil (sext 9 imm9) :pre))
(defa64x str-32-uimm str-imm-gen-immediate-unsigned ((30 0)) (:doc "str-32, unsigned offset")
  (:atomic :op :store :width 32 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :store 32 32 nil (ash imm12 2) :offset))
(defa64x str-32-unscaled stur-gen ((30 0)) (:doc "str-32, unscaled (ldur, stur)") (ldst1 :store 32 32 nil (sext 9 imm9) :offset))
(defa64x str-32-unpriv sttr ((30 0)) (:doc "str-32, unprivileged (ldtr, sttr)") (ldst1-unpriv :store 32 32 nil))
(defa64x str-32-reg str-reg-gen ((30 0)) (:doc "str-32, register offset") (unless-reg-option (ldst1 :store 32 32 nil (reg-offset 2) :offset)))
(defa64x str-64-post str-imm-gen ((30 1)) (:doc "str-64, post-indexed") (ldst1 :store 64 64 nil (sext 9 imm9) :post))
(defa64x str-64-pre str-imm-gen-pre-idx ((30 1)) (:doc "str-64, pre-indexed") (ldst1 :store 64 64 nil (sext 9 imm9) :pre))
(defa64x str-64-uimm str-imm-gen-immediate-unsigned ((30 1)) (:doc "str-64, unsigned offset")
  (:atomic :op :store :width 64 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :store 64 64 nil (ash imm12 3) :offset))
(defa64x str-64-unscaled stur-gen ((30 1)) (:doc "str-64, unscaled (ldur, stur)") (ldst1 :store 64 64 nil (sext 9 imm9) :offset))
(defa64x str-64-unpriv sttr ((30 1)) (:doc "str-64, unprivileged (ldtr, sttr)") (ldst1-unpriv :store 64 64 nil))
(defa64x str-64-reg str-reg-gen ((30 1)) (:doc "str-64, register offset") (unless-reg-option (ldst1 :store 64 64 nil (reg-offset 3) :offset)))
(defa64x ldrb-post ldrb-imm nil (:doc "ldrb, post-indexed") (ldst1 :load 32 8 nil (sext 9 imm9) :post))
(defa64x ldrb-pre ldrb-imm-pre-idx nil (:doc "ldrb, pre-indexed") (ldst1 :load 32 8 nil (sext 9 imm9) :pre))
(defa64x ldrb-uimm ldrb-imm-immediate-unsigned nil (:doc "ldrb, unsigned offset")
  (:atomic :op :load :width 8 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :load 32 8 nil (ash imm12 0) :offset))
(defa64x ldrb-unscaled ldurb nil (:doc "ldrb, unscaled (ldur, stur)") (ldst1 :load 32 8 nil (sext 9 imm9) :offset))
(defa64x ldrb-unpriv ldtrb nil (:doc "ldrb, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 32 8 nil))
(defa64x ldrb-reg ldrb-reg nil (:doc "ldrb, register offset") (unless-reg-option (ldst1 :load 32 8 nil (reg-offset 0) :offset)))
(defa64x ldrh-post ldrh-imm nil (:doc "ldrh, post-indexed") (ldst1 :load 32 16 nil (sext 9 imm9) :post))
(defa64x ldrh-pre ldrh-imm-pre-idx nil (:doc "ldrh, pre-indexed") (ldst1 :load 32 16 nil (sext 9 imm9) :pre))
(defa64x ldrh-uimm ldrh-imm-immediate-unsigned nil (:doc "ldrh, unsigned offset")
  (:atomic :op :load :width 16 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :load 32 16 nil (ash imm12 1) :offset))
(defa64x ldrh-unscaled ldurh nil (:doc "ldrh, unscaled (ldur, stur)") (ldst1 :load 32 16 nil (sext 9 imm9) :offset))
(defa64x ldrh-unpriv ldtrh nil (:doc "ldrh, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 32 16 nil))
(defa64x ldrh-reg ldrh-reg nil (:doc "ldrh, register offset") (unless-reg-option (ldst1 :load 32 16 nil (reg-offset 1) :offset)))
(defa64x strb-post strb-imm nil (:doc "strb, post-indexed") (ldst1 :store 32 8 nil (sext 9 imm9) :post))
(defa64x strb-pre strb-imm-pre-idx nil (:doc "strb, pre-indexed") (ldst1 :store 32 8 nil (sext 9 imm9) :pre))
(defa64x strb-uimm strb-imm-immediate-unsigned nil (:doc "strb, unsigned offset")
  (:atomic :op :store :width 8 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :store 32 8 nil (ash imm12 0) :offset))
(defa64x strb-unscaled sturb nil (:doc "strb, unscaled (ldur, stur)") (ldst1 :store 32 8 nil (sext 9 imm9) :offset))
(defa64x strb-unpriv sttrb nil (:doc "strb, unprivileged (ldtr, sttr)") (ldst1-unpriv :store 32 8 nil))
(defa64x strb-reg strb-reg nil (:doc "strb, register offset") (unless-reg-option (ldst1 :store 32 8 nil (reg-offset 0) :offset)))
(defa64x strh-post strh-imm nil (:doc "strh, post-indexed") (ldst1 :store 32 16 nil (sext 9 imm9) :post))
(defa64x strh-pre strh-imm-pre-idx nil (:doc "strh, pre-indexed") (ldst1 :store 32 16 nil (sext 9 imm9) :pre))
(defa64x strh-uimm strh-imm-immediate-unsigned nil (:doc "strh, unsigned offset")
  (:atomic :op :store :width 16 :order :relaxed :ref "[ARMARM] B2.2.1")
  (ldst1 :store 32 16 nil (ash imm12 1) :offset))
(defa64x strh-unscaled sturh nil (:doc "strh, unscaled (ldur, stur)") (ldst1 :store 32 16 nil (sext 9 imm9) :offset))
(defa64x strh-unpriv sttrh nil (:doc "strh, unprivileged (ldtr, sttr)") (ldst1-unpriv :store 32 16 nil))
(defa64x strh-reg strh-reg nil (:doc "strh, register offset") (unless-reg-option (ldst1 :store 32 16 nil (reg-offset 1) :offset)))
(defa64x ldrsb-64-post ldrsb-imm ((22 0)) (:doc "ldrsb-64, post-indexed") (ldst1 :load 64 8 t (sext 9 imm9) :post))
(defa64x ldrsb-64-pre ldrsb-imm-pre-idx ((22 0)) (:doc "ldrsb-64, pre-indexed") (ldst1 :load 64 8 t (sext 9 imm9) :pre))
(defa64x ldrsb-64-uimm ldrsb-imm-immediate-unsigned ((22 0)) (:doc "ldrsb-64, unsigned offset") (ldst1 :load 64 8 t (ash imm12 0) :offset))
(defa64x ldrsb-64-unscaled ldursb ((22 0)) (:doc "ldrsb-64, unscaled (ldur, stur)") (ldst1 :load 64 8 t (sext 9 imm9) :offset))
(defa64x ldrsb-64-unpriv ldtrsb ((22 0)) (:doc "ldrsb-64, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 64 8 t))
(defa64x ldrsb-64-reg ldrsb-reg ((22 0)) (:doc "ldrsb-64, register offset") (unless-reg-option (ldst1 :load 64 8 t (reg-offset 0) :offset)))
(defa64x ldrsb-32-post ldrsb-imm ((22 1)) (:doc "ldrsb-32, post-indexed") (ldst1 :load 32 8 t (sext 9 imm9) :post))
(defa64x ldrsb-32-pre ldrsb-imm-pre-idx ((22 1)) (:doc "ldrsb-32, pre-indexed") (ldst1 :load 32 8 t (sext 9 imm9) :pre))
(defa64x ldrsb-32-uimm ldrsb-imm-immediate-unsigned ((22 1)) (:doc "ldrsb-32, unsigned offset") (ldst1 :load 32 8 t (ash imm12 0) :offset))
(defa64x ldrsb-32-unscaled ldursb ((22 1)) (:doc "ldrsb-32, unscaled (ldur, stur)") (ldst1 :load 32 8 t (sext 9 imm9) :offset))
(defa64x ldrsb-32-unpriv ldtrsb ((22 1)) (:doc "ldrsb-32, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 32 8 t))
(defa64x ldrsb-32-reg ldrsb-reg ((22 1)) (:doc "ldrsb-32, register offset") (unless-reg-option (ldst1 :load 32 8 t (reg-offset 0) :offset)))
(defa64x ldrsh-64-post ldrsh-imm ((22 0)) (:doc "ldrsh-64, post-indexed") (ldst1 :load 64 16 t (sext 9 imm9) :post))
(defa64x ldrsh-64-pre ldrsh-imm-pre-idx ((22 0)) (:doc "ldrsh-64, pre-indexed") (ldst1 :load 64 16 t (sext 9 imm9) :pre))
(defa64x ldrsh-64-uimm ldrsh-imm-immediate-unsigned ((22 0)) (:doc "ldrsh-64, unsigned offset") (ldst1 :load 64 16 t (ash imm12 1) :offset))
(defa64x ldrsh-64-unscaled ldursh ((22 0)) (:doc "ldrsh-64, unscaled (ldur, stur)") (ldst1 :load 64 16 t (sext 9 imm9) :offset))
(defa64x ldrsh-64-unpriv ldtrsh ((22 0)) (:doc "ldrsh-64, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 64 16 t))
(defa64x ldrsh-64-reg ldrsh-reg ((22 0)) (:doc "ldrsh-64, register offset") (unless-reg-option (ldst1 :load 64 16 t (reg-offset 1) :offset)))
(defa64x ldrsh-32-post ldrsh-imm ((22 1)) (:doc "ldrsh-32, post-indexed") (ldst1 :load 32 16 t (sext 9 imm9) :post))
(defa64x ldrsh-32-pre ldrsh-imm-pre-idx ((22 1)) (:doc "ldrsh-32, pre-indexed") (ldst1 :load 32 16 t (sext 9 imm9) :pre))
(defa64x ldrsh-32-uimm ldrsh-imm-immediate-unsigned ((22 1)) (:doc "ldrsh-32, unsigned offset") (ldst1 :load 32 16 t (ash imm12 1) :offset))
(defa64x ldrsh-32-unscaled ldursh ((22 1)) (:doc "ldrsh-32, unscaled (ldur, stur)") (ldst1 :load 32 16 t (sext 9 imm9) :offset))
(defa64x ldrsh-32-unpriv ldtrsh ((22 1)) (:doc "ldrsh-32, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 32 16 t))
(defa64x ldrsh-32-reg ldrsh-reg ((22 1)) (:doc "ldrsh-32, register offset") (unless-reg-option (ldst1 :load 32 16 t (reg-offset 1) :offset)))
(defa64x ldrsw-post ldrsw-imm nil (:doc "ldrsw, post-indexed") (ldst1 :load 64 32 t (sext 9 imm9) :post))
(defa64x ldrsw-pre ldrsw-imm-pre-idx nil (:doc "ldrsw, pre-indexed") (ldst1 :load 64 32 t (sext 9 imm9) :pre))
(defa64x ldrsw-uimm ldrsw-imm-immediate-unsigned nil (:doc "ldrsw, unsigned offset") (ldst1 :load 64 32 t (ash imm12 2) :offset))
(defa64x ldrsw-unscaled ldursw nil (:doc "ldrsw, unscaled (ldur, stur)") (ldst1 :load 64 32 t (sext 9 imm9) :offset))
(defa64x ldrsw-unpriv ldtrsw nil (:doc "ldrsw, unprivileged (ldtr, sttr)") (ldst1-unpriv :load 64 32 t))
(defa64x ldrsw-reg ldrsw-reg nil (:doc "ldrsw, register offset") (unless-reg-option (ldst1 :load 64 32 t (reg-offset 2) :offset)))

;; PRFM (immediate, register, literal) and PRFUM: hints that do nothing
;; (nx.sail's Prefetch).
(defa64 prfm-imm (:doc "prfm, unsigned offset") nil)
(defa64 prfm-reg (:doc "prfm, register offset") nil)
(defa64 prfm-lit (:doc "prfm, literal") nil)
(defa64 prfum (:doc "prfum") nil)

;;; ---- the literal loads ([a64.sail] execute_..._memory_literal_general) -------------------
;; pc + imm19 * 4 (+-1 MiB)
(defa64x ldr-lit-32 ldr-lit-gen ((30 0)) (:doc "ldr w, literal")
  (set-x rt 32 (mem 32 (pc-rel (sext 21 (ash imm19 2))))))
(defa64x ldr-lit-64 ldr-lit-gen ((30 1)) (:doc "ldr x, literal")
  (set-x rt 64 (mem 64 (pc-rel (sext 21 (ash imm19 2))))))
(defa64 ldrsw-lit (:doc "ldrsw, literal")
  (set-x rt 64 (wrap 64 (sext 32 (mem 32 (pc-rel (sext 21 (ash imm19 2))))))))

;;; ---- the pairs ([a64.sail] execute_..._memory_pair_general_*) ---------------------------
;; imm7 scaled by the register's bytes; opc<1> at 31: 0 words, 1 doublewords
(defa64x ldp-32-post ldp-gen ((31 0)) (:doc "ldp-32, post-indexed") (ldst2 :load 32 nil (ash (sext 7 imm7) 2) :post))
(defa64x ldp-32-pre ldp-gen-pre-idx ((31 0)) (:doc "ldp-32, pre-indexed") (ldst2 :load 32 nil (ash (sext 7 imm7) 2) :pre))
(defa64x ldp-32-off ldp-gen-general-offset ((31 0)) (:doc "ldp-32, signed offset") (ldst2 :load 32 nil (ash (sext 7 imm7) 2) :offset))
(defa64x ldp-64-post ldp-gen ((31 1)) (:doc "ldp-64, post-indexed") (ldst2 :load 64 nil (ash (sext 7 imm7) 3) :post))
(defa64x ldp-64-pre ldp-gen-pre-idx ((31 1)) (:doc "ldp-64, pre-indexed") (ldst2 :load 64 nil (ash (sext 7 imm7) 3) :pre))
(defa64x ldp-64-off ldp-gen-general-offset ((31 1)) (:doc "ldp-64, signed offset")
  (:atomic :op :load :width 128 :align 16 :order :relaxed :when :lse2 :ref "[ARMARM] B2.2.1")
  (ldst2 :load 64 nil (ash (sext 7 imm7) 3) :offset))
(defa64x stp-32-post stp-gen ((31 0)) (:doc "stp-32, post-indexed") (ldst2 :store 32 nil (ash (sext 7 imm7) 2) :post))
(defa64x stp-32-pre stp-gen-pre-idx ((31 0)) (:doc "stp-32, pre-indexed") (ldst2 :store 32 nil (ash (sext 7 imm7) 2) :pre))
(defa64x stp-32-off stp-gen-general-offset ((31 0)) (:doc "stp-32, signed offset") (ldst2 :store 32 nil (ash (sext 7 imm7) 2) :offset))
(defa64x stp-64-post stp-gen ((31 1)) (:doc "stp-64, post-indexed") (ldst2 :store 64 nil (ash (sext 7 imm7) 3) :post))
(defa64x stp-64-pre stp-gen-pre-idx ((31 1)) (:doc "stp-64, pre-indexed") (ldst2 :store 64 nil (ash (sext 7 imm7) 3) :pre))
(defa64x stp-64-off stp-gen-general-offset ((31 1)) (:doc "stp-64, signed offset")
  (:atomic :op :store :width 128 :align 16 :order :relaxed :when :lse2 :ref "[ARMARM] B2.2.1")
  (ldst2 :store 64 nil (ash (sext 7 imm7) 3) :offset))
(defa64x ldpsw-post ldpsw nil (:doc "ldpsw, post-indexed") (ldst2 :load 32 t (ash (sext 7 imm7) 2) :post))
(defa64x ldpsw-pre ldpsw-pre-idx nil (:doc "ldpsw, pre-indexed") (ldst2 :load 32 t (ash (sext 7 imm7) 2) :pre))
(defa64x ldpsw-off ldpsw-general-offset nil (:doc "ldpsw, signed offset") (ldst2 :load 32 t (ash (sext 7 imm7) 2) :offset))
;; LDNP and STNP: a pair with a hint not to cache it
(defa64x ldnp-32 ldnp-gen ((31 0)) (:doc "ldnp w") (ldst2 :load 32 nil (ash (sext 7 imm7) 2) :offset))
(defa64x ldnp-64 ldnp-gen ((31 1)) (:doc "ldnp x") (ldst2 :load 64 nil (ash (sext 7 imm7) 3) :offset))
(defa64x stnp-32 stnp-gen ((31 0)) (:doc "stnp w") (ldst2 :store 32 nil (ash (sext 7 imm7) 2) :offset))
(defa64x stnp-64 stnp-gen ((31 1)) (:doc "stnp x") (ldst2 :store 64 nil (ash (sext 7 imm7) 3) :offset))

;;; ---- the ordered accesses ([a64.sail] execute_..._memory_ordered, _ordered_rcpc,
;;; ---- _immediate_signed_offset_lda_stl) ---------
;; Each is the plain access with its order beside it (:order, core's order.lisp; [ARMARM] B2.3). An acquire keeps every
;; later access after the load. A release keeps every earlier one before the store, and an LDAR may not pass an STLR
;; before it either, so a release keeps the store before the later loads: before every one, where the architecture asks it
;; for a later acquire that is no LDAPR alone. LDAXR and STLXR below have the same. The atomics of lse.lisp are one host
;; atomic, sequentially consistent
;; LDLAR, STLLR are ARMv8.1's (FEAT_LOR), LDAPR ARMv8.3's (FEAT_LRCPC), LDAPUR
;; and STLUR ARMv8.4's (FEAT_LRCPC2) [SAILARM]: an instruction of the model
;; features :lor, :rcpc, :rcpc2 (a78c has them, el0 and a57 not: ARMv8.0)
(defa64x ldar-32 ldar ((30 0)) (:doc "ldar-32") (:order () (:ll :ls))
  (:atomic :op :load :width 32 :order :acquire :ref "[ARMARM] B2.3") (ldst1 :load 32 32 nil 0 :offset t))
(defa64x ldar-64 ldar ((30 1)) (:doc "ldar-64") (:order () (:ll :ls))
  (:atomic :op :load :width 64 :order :acquire :ref "[ARMARM] B2.3") (ldst1 :load 64 64 nil 0 :offset t))
(defa64x ldarb ldarb nil (:doc "ldarb") (:order () (:ll :ls))
  (:atomic :op :load :width 8 :order :acquire :ref "[ARMARM] B2.3") (ldst1 :load 32 8 nil 0 :offset t))
(defa64x ldarh ldarh nil (:doc "ldarh") (:order () (:ll :ls))
  (:atomic :op :load :width 16 :order :acquire :ref "[ARMARM] B2.3") (ldst1 :load 32 16 nil 0 :offset t))
(defa64x ldlar-32 ldlar ((30 0)) (:doc "ldlar-32") (:feature :lor) (:order () (:ll :ls)) (ldst1 :load 32 32 nil 0 :offset t))
(defa64x ldlar-64 ldlar ((30 1)) (:doc "ldlar-64") (:feature :lor) (:order () (:ll :ls)) (ldst1 :load 64 64 nil 0 :offset t))
(defa64x ldlarb ldlarb nil (:doc "ldlarb") (:feature :lor) (:order () (:ll :ls)) (ldst1 :load 32 8 nil 0 :offset t))
(defa64x ldlarh ldlarh nil (:doc "ldlarh") (:feature :lor) (:order () (:ll :ls)) (ldst1 :load 32 16 nil 0 :offset t))
(defa64x stlr-32 stlr ((30 0)) (:doc "stlr-32") (:order (:ls :ss) (:sl))
  (:atomic :op :store :width 32 :order :release :ref "[ARMARM] B2.3") (ldst1 :store 32 32 nil 0 :offset t))
(defa64x stlr-64 stlr ((30 1)) (:doc "stlr-64") (:order (:ls :ss) (:sl))
  (:atomic :op :store :width 64 :order :release :ref "[ARMARM] B2.3") (ldst1 :store 64 64 nil 0 :offset t))
(defa64x stlrb stlrb nil (:doc "stlrb") (:order (:ls :ss) (:sl))
  (:atomic :op :store :width 8 :order :release :ref "[ARMARM] B2.3") (ldst1 :store 32 8 nil 0 :offset t))
(defa64x stlrh stlrh nil (:doc "stlrh") (:order (:ls :ss) (:sl))
  (:atomic :op :store :width 16 :order :release :ref "[ARMARM] B2.3") (ldst1 :store 32 16 nil 0 :offset t))
(defa64x stllr-32 stllr ((30 0)) (:doc "stllr-32") (:feature :lor) (:order (:ls :ss) (:sl)) (ldst1 :store 32 32 nil 0 :offset t))
(defa64x stllr-64 stllr ((30 1)) (:doc "stllr-64") (:feature :lor) (:order (:ls :ss) (:sl)) (ldst1 :store 64 64 nil 0 :offset t))
(defa64x stllrb stllrb nil (:doc "stllrb") (:feature :lor) (:order (:ls :ss) (:sl)) (ldst1 :store 32 8 nil 0 :offset t))
(defa64x stllrh stllrh nil (:doc "stllrh") (:feature :lor) (:order (:ls :ss) (:sl)) (ldst1 :store 32 16 nil 0 :offset t))
(defa64x ldapr-32 ldapr ((30 0)) (:doc "ldapr-32") (:feature :rcpc) (:order () (:ll :ls)) (ldst1 :load 32 32 nil 0 :offset t))
(defa64x ldapr-64 ldapr ((30 1)) (:doc "ldapr-64") (:feature :rcpc) (:order () (:ll :ls)) (ldst1 :load 64 64 nil 0 :offset t))
(defa64x ldaprb ldaprb nil (:doc "ldaprb") (:feature :rcpc) (:order () (:ll :ls)) (ldst1 :load 32 8 nil 0 :offset t))
(defa64x ldaprh ldaprh nil (:doc "ldaprh") (:feature :rcpc) (:order () (:ll :ls)) (ldst1 :load 32 16 nil 0 :offset t))
(defa64x ldapur-32 ldapur-gen ((30 0)) (:doc "ldapur-32") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 32 32 nil (sext 9 imm9) :offset t))
(defa64x ldapur-64 ldapur-gen ((30 1)) (:doc "ldapur-64") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 64 64 nil (sext 9 imm9) :offset t))
(defa64x ldapurb ldapurb nil (:doc "ldapurb") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 32 8 nil (sext 9 imm9) :offset t))
(defa64x ldapurh ldapurh nil (:doc "ldapurh") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 32 16 nil (sext 9 imm9) :offset t))
(defa64x ldapursb-64 ldapursb ((22 0)) (:doc "ldapursb-64") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 64 8 t (sext 9 imm9) :offset t))
(defa64x ldapursb-32 ldapursb ((22 1)) (:doc "ldapursb-32") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 32 8 t (sext 9 imm9) :offset t))
(defa64x ldapursh-64 ldapursh ((22 0)) (:doc "ldapursh-64") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 64 16 t (sext 9 imm9) :offset t))
(defa64x ldapursh-32 ldapursh ((22 1)) (:doc "ldapursh-32") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 32 16 t (sext 9 imm9) :offset t))
(defa64x ldapursw ldapursw nil (:doc "ldapursw") (:feature :rcpc2) (:order () (:ll :ls)) (ldst1 :load 64 32 t (sext 9 imm9) :offset t))
(defa64x stlur-32 stlur-gen ((30 0)) (:doc "stlur-32") (:feature :rcpc2) (:order (:ls :ss) (:sl)) (ldst1 :store 32 32 nil (sext 9 imm9) :offset t))
(defa64x stlur-64 stlur-gen ((30 1)) (:doc "stlur-64") (:feature :rcpc2) (:order (:ls :ss) (:sl)) (ldst1 :store 64 64 nil (sext 9 imm9) :offset t))
(defa64x stlurb stlurb nil (:doc "stlurb") (:feature :rcpc2) (:order (:ls :ss) (:sl)) (ldst1 :store 32 8 nil (sext 9 imm9) :offset t))
(defa64x stlurh stlurh nil (:doc "stlurh") (:feature :rcpc2) (:order (:ls :ss) (:sl)) (ldst1 :store 32 16 nil (sext 9 imm9) :offset t))

;;; ---- the exclusives ([a64.sail] execute_..._memory_exclusive_single, _pair) ---------
;;; The monitor (state.lisp) as nx.sail and cpu.h make it: LDXR arms it with
;;; the address, log2 of the size and the value; STXR stores when it is
;;; armed at the address for a size at least the store's (a narrow store
;;; into a wide load's value: cpu.h's stx) and the memory still holds the
;;; value, then clears it. Rs gets 0 when stored, else 1. With the a64-cas
;;; switch (XSPE_THREADS_HOST: guest threads on host threads, src/core/sched) the
;;; compare and the store are one host compare-and-swap (core's cas-mem), so
;;; that no other thread's store comes between them. It runs in the stripe of
;;; the address's 128-byte line (core's line-locked), atomic with the other
;;; reservation stores of that line (another ISA's: the PS3's SPU putllc).

;;; In a57 the monitor is the architecture's, on physical addresses
;;; (AArch64.SetExclusiveMonitors, ExclusiveMonitorsPass): the access must be
;;; aligned to its whole size; LDXR marks the PA (with NS at bit 48) and the
;;; size in the local monitor and in the machine's global one
;;; (A64-EXCL-GLOBAL, bus.lisp); STXR translates its address as a store
;;; (a fault is taken whether or not it would store), then stores when the
;;; local monitor holds that PA for a size at least the store's and the
;;; global one agrees; every STXR clears the local monitor.

(defmacro a57-ldx (regsize datasize pair)
  (let ((bytes (* (floor datasize 8) (if pair 2 1))))
    `(let ((addr (progn (sp-align-check) (xreg-sp rn 64))))
       (aligned-check addr ,bytes 0)
       ,(if pair
            `(let* ((lo (mem ,datasize addr)) (hi (mem ,datasize (wrap 64 (+ addr ,(floor datasize 8)))))
                    (pa (a64-pa-of cpu addr 0)))
               (setf (a64-excl-on cpu) 1 (a64-excl-addr cpu) pa (a64-excl-size cpu) ,(+ 16 (- (integer-length datasize) 4)))
               (a64-excl-global cpu (logand pa #xFFFFFFFFFFFF) (bit-at pa 48) ,bytes 0)
               (set-x rt ,regsize lo)
               (set-x rt2 ,regsize hi))
            `(let* ((data (mem ,datasize addr)) (pa (a64-pa-of cpu addr 0)))
               (setf (a64-excl-on cpu) 1 (a64-excl-addr cpu) pa (a64-excl-size cpu) ,(- (integer-length datasize) 4))
               (a64-excl-global cpu (logand pa #xFFFFFFFFFFFF) (bit-at pa 48) ,bytes 0)
               (set-x rt ,regsize data))))))

(defmacro a57-stx (datasize pair)
  (let ((bytes (* (floor datasize 8) (if pair 2 1))))
    `(let ((addr (progn (sp-align-check) (xreg-sp rn 64))))
       (aligned-check addr ,bytes +acc-write+)
       (let* ((pa (a64-pa-of cpu addr +acc-write+)))
         (when (/= (a64-exc cpu) 0) (return-from a64-sem 0))
         (let ((ok (and (= (a64-excl-on cpu) 1) (= (a64-excl-addr cpu) pa)
                        ,(if pair
                             `(= (a64-excl-size cpu) ,(+ 16 (- (integer-length datasize) 4)))
                             `(<= ,(- (integer-length datasize) 4) (logand (a64-excl-size cpu) 3)))
                        (= (a64-excl-global cpu (logand pa #xFFFFFFFFFFFF) (bit-at pa 48) ,bytes 1) 1))))
           (setf (a64-excl-on cpu) 0)
           (when ok
             ,@(if pair
                   `((let ((d1 (xreg rt ,datasize)) (d2 (xreg rt2 ,datasize)))
                       (set-mem ,datasize addr d1)
                       (set-mem ,datasize (wrap 64 (+ addr ,(floor datasize 8))) d2)))
                   `((set-mem ,datasize addr (xreg rt ,datasize)))))
           (set-x rs 32 (if ok 0 1)))))))

(defmacro ldx1 (regsize datasize)
  (if (a64-has :el3) `(a57-ldx ,regsize ,datasize nil) `(ldx1-el0 ,regsize ,datasize)))
(defmacro stx1 (datasize)
  (if (a64-has :el3) `(a57-stx ,datasize nil) `(stx1-el0 ,datasize)))

(defmacro ldx1-el0 (regsize datasize)
  `(let* ((addr (xreg-sp rn 64)) (data (mem ,datasize addr)))
     (setf (a64-excl-on cpu) 1 (a64-excl-addr cpu) addr
           (a64-excl-size cpu) ,(- (integer-length datasize) 4)
           (a64-excl-lo cpu) data (a64-excl-hi cpu) 0)
     (set-x rt ,regsize data)))

(defmacro stx1-el0 (datasize)
  (if (build-has :a64-cas)
      `(let* ((addr (xreg-sp rn 64))
              (data (xreg rt ,datasize))
              (ok (and (= (a64-excl-on cpu) 1) (= (a64-excl-addr cpu) addr)
                       (<= ,(- (integer-length datasize) 4) (logand (a64-excl-size cpu) 3))
                       (= (line-locked addr (cas-mem ,datasize addr (wrap ,datasize (a64-excl-lo cpu)) data)) 1))))
         (setf (a64-excl-on cpu) 0)
         (set-x rs 32 (if ok 0 1)))
      `(let* ((addr (xreg-sp rn 64))
              (data (xreg rt ,datasize))
              (ok (and (= (a64-excl-on cpu) 1) (= (a64-excl-addr cpu) addr)
                       (<= ,(- (integer-length datasize) 4) (logand (a64-excl-size cpu) 3))
                       (= (mem ,datasize addr) (wrap ,datasize (a64-excl-lo cpu))))))
         (when ok (set-mem ,datasize addr data))
         (setf (a64-excl-on cpu) 0)
         (set-x rs 32 (if ok 0 1)))))

(defa64x ldxr-32 ldxr ((30 0)) (:doc "ldxr w")
  (:atomic :op :ll :width 32 :order :relaxed :ref "[ARMARM] B2.9.1") (ldx1 32 32))
(defa64x ldxr-64 ldxr ((30 1)) (:doc "ldxr x")
  (:atomic :op :ll :width 64 :order :relaxed :ref "[ARMARM] B2.9.1") (ldx1 64 64))
(defa64 ldxrb (:doc "ldxrb")
  (:atomic :op :ll :width 8 :order :relaxed :ref "[ARMARM] B2.9.1") (ldx1 32 8))
(defa64 ldxrh (:doc "ldxrh")
  (:atomic :op :ll :width 16 :order :relaxed :ref "[ARMARM] B2.9.1") (ldx1 32 16))
(defa64x ldaxr-32 ldaxr ((30 0)) (:doc "ldaxr w") (:order () (:ll :ls))
  (:atomic :op :ll :width 32 :order :acquire :ref "[ARMARM] B2.9.1") (ldx1 32 32))
(defa64x ldaxr-64 ldaxr ((30 1)) (:doc "ldaxr x") (:order () (:ll :ls))
  (:atomic :op :ll :width 64 :order :acquire :ref "[ARMARM] B2.9.1") (ldx1 64 64))
(defa64 ldaxrb (:doc "ldaxrb") (:order () (:ll :ls))
  (:atomic :op :ll :width 8 :order :acquire :ref "[ARMARM] B2.9.1") (ldx1 32 8))
(defa64 ldaxrh (:doc "ldaxrh") (:order () (:ll :ls))
  (:atomic :op :ll :width 16 :order :acquire :ref "[ARMARM] B2.9.1") (ldx1 32 16))
(defa64x stxr-32 stxr ((30 0)) (:doc "stxr w")
  (:atomic :op :sc :width 32 :order :relaxed :ref "[ARMARM] B2.9.1") (stx1 32))
(defa64x stxr-64 stxr ((30 1)) (:doc "stxr x")
  (:atomic :op :sc :width 64 :order :relaxed :ref "[ARMARM] B2.9.1") (stx1 64))
(defa64 stxrb (:doc "stxrb")
  (:atomic :op :sc :width 8 :order :relaxed :ref "[ARMARM] B2.9.1") (stx1 8))
(defa64 stxrh (:doc "stxrh")
  (:atomic :op :sc :width 16 :order :relaxed :ref "[ARMARM] B2.9.1") (stx1 16))
(defa64x stlxr-32 stlxr ((30 0)) (:doc "stlxr w") (:order (:ls :ss) (:sl))
  (:atomic :op :sc :width 32 :order :release :ref "[ARMARM] B2.9.1") (stx1 32))
(defa64x stlxr-64 stlxr ((30 1)) (:doc "stlxr x") (:order (:ls :ss) (:sl))
  (:atomic :op :sc :width 64 :order :release :ref "[ARMARM] B2.9.1") (stx1 64))
(defa64 stlxrb (:doc "stlxrb") (:order (:ls :ss) (:sl))
  (:atomic :op :sc :width 8 :order :release :ref "[ARMARM] B2.9.1") (stx1 8))
(defa64 stlxrh (:doc "stlxrh") (:order (:ls :ss) (:sl))
  (:atomic :op :sc :width 16 :order :release :ref "[ARMARM] B2.9.1") (stx1 16))

;; a pair of words is one 64-bit access, Rt the low word; a pair of
;; doublewords two (nx.sail's pair path, cpu.h's ldxp and stxp). A pair's
;; store needs the monitor of a pair of its size
(defmacro ldxp (datasize)
  (if (a64-has :el3) `(a57-ldx ,datasize ,datasize t) `(ldxp-el0 ,datasize)))
(defmacro ldxp-el0 (datasize)
  (if (= datasize 32)
      `(let* ((addr (xreg-sp rn 64)) (both (mem 64 addr)))
         (setf (a64-excl-on cpu) 1 (a64-excl-addr cpu) addr (a64-excl-size cpu) 18
               (a64-excl-lo cpu) both (a64-excl-hi cpu) 0)
         (set-x rt 32 (wrap 32 both))
         (set-x rt2 32 (ash both -32)))
      `(let* ((addr (xreg-sp rn 64)) (lo (mem 64 addr)) (hi (mem 64 (wrap 64 (+ addr 8)))))
         (setf (a64-excl-on cpu) 1 (a64-excl-addr cpu) addr (a64-excl-size cpu) 19
               (a64-excl-lo cpu) lo (a64-excl-hi cpu) hi)
         (set-x rt 64 lo)
         (set-x rt2 64 hi))))

(defmacro stxp (datasize)
  (cond ((a64-has :el3) `(a57-stx ,datasize t))
        ((build-has :a64-cas) `(stxp-cas ,datasize))
        (t `(stxp-plain ,datasize))))

;; the pair's store as one compare-and-swap (the a64-cas switch): a pair of
;; words is one 64-bit word, a pair of doublewords one of 128 bits
(defmacro stxp-cas (datasize)
  (if (= datasize 32)
      `(let* ((addr (xreg-sp rn 64))
              (data (logior (xreg rt 32) (ash (xreg rt2 32) 32)))
              (ok (and (= (a64-excl-on cpu) 1) (= (a64-excl-addr cpu) addr) (= (a64-excl-size cpu) 18)
                       (= (line-locked addr (cas-mem 64 addr (a64-excl-lo cpu) data)) 1))))
         (setf (a64-excl-on cpu) 0)
         (set-x rs 32 (if ok 0 1)))
      `(let* ((addr (xreg-sp rn 64))
              (ok (and (= (a64-excl-on cpu) 1) (= (a64-excl-addr cpu) addr) (= (a64-excl-size cpu) 19)
                       (= (line-locked addr (cas-mem128 addr (a64-excl-lo cpu) (a64-excl-hi cpu) (xreg rt 64) (xreg rt2 64))) 1))))
         (setf (a64-excl-on cpu) 0)
         (set-x rs 32 (if ok 0 1)))))

(defmacro stxp-plain (datasize)
  (if (= datasize 32)
      `(let* ((addr (xreg-sp rn 64))
              (data (logior (xreg rt 32) (ash (xreg rt2 32) 32)))
              (ok (and (= (a64-excl-on cpu) 1) (= (a64-excl-addr cpu) addr) (= (a64-excl-size cpu) 18)
                       (= (mem 64 addr) (a64-excl-lo cpu)))))
         (when ok (set-mem 64 addr data))
         (setf (a64-excl-on cpu) 0)
         (set-x rs 32 (if ok 0 1)))
      `(let* ((addr (xreg-sp rn 64))
              (lo (xreg rt 64))
              (hi (xreg rt2 64))
              (ok (and (= (a64-excl-on cpu) 1) (= (a64-excl-addr cpu) addr) (= (a64-excl-size cpu) 19)
                       (= (mem 64 addr) (a64-excl-lo cpu))
                       (= (mem 64 (wrap 64 (+ addr 8))) (a64-excl-hi cpu)))))
         (when ok
           (set-mem 64 addr lo)
           (set-mem 64 (wrap 64 (+ addr 8)) hi))
         (setf (a64-excl-on cpu) 0)
         (set-x rs 32 (if ok 0 1)))))

(defa64x ldxp-32 ldxp ((30 0)) (:doc "ldxp w")
  (:atomic :op :ll :width 64 :align 8 :order :relaxed :ref "[ARMARM] B2.9.1") (ldxp 32))
(defa64x ldxp-64 ldxp ((30 1)) (:doc "ldxp x")
  (:atomic :op :ll :width 128 :align 16 :order :relaxed :ref "[ARMARM] B2.9.1") (ldxp 64))
(defa64x ldaxp-32 ldaxp ((30 0)) (:doc "ldaxp w") (:order () (:ll :ls))
  (:atomic :op :ll :width 64 :align 8 :order :acquire :ref "[ARMARM] B2.9.1") (ldxp 32))
(defa64x ldaxp-64 ldaxp ((30 1)) (:doc "ldaxp x") (:order () (:ll :ls))
  (:atomic :op :ll :width 128 :align 16 :order :acquire :ref "[ARMARM] B2.9.1") (ldxp 64))
(defa64x stxp-32 stxp ((30 0)) (:doc "stxp w")
  (:atomic :op :sc :width 64 :align 8 :order :relaxed :ref "[ARMARM] B2.9.1") (stxp 32))
(defa64x stxp-64 stxp ((30 1)) (:doc "stxp x")
  (:atomic :op :sc :width 128 :align 16 :order :relaxed :ref "[ARMARM] B2.9.1") (stxp 64))
(defa64x stlxp-32 stlxp ((30 0)) (:doc "stlxp w") (:order (:ls :ss) (:sl))
  (:atomic :op :sc :width 64 :align 8 :order :release :ref "[ARMARM] B2.9.1") (stxp 32))
(defa64x stlxp-64 stlxp ((30 1)) (:doc "stlxp x") (:order (:ls :ss) (:sl))
  (:atomic :op :sc :width 128 :align 16 :order :release :ref "[ARMARM] B2.9.1") (stxp 64))

;; CLREX ([a64.sail] execute_..._system_monitors): the monitor is clear
(defa64 clrex (:doc "clrex") (setf (a64-excl-on cpu) 0))

;;; ---- SVC, BRK, HLT ([a64.sail] decode clauses __DecodeA64_BranchExcSys) -------------
;; SVC #imm16: a supervisor call; the machine reads imm16 from the word at the
;; pc, which stays on the SVC (docs/norm.md, topic 3), and goes on past it.
;; BRK: a breakpoint. HLT: undefined at EL0 with no halting debug (Arm ARM
;; C6.2.112: HaltingAllowed() is false)
(defa64 svc (:doc "svc") (raise :syscall))
(defa64 brk (:doc "brk") (raise :breakpoint))
(defa64 hlt (:doc "hlt") (raise :illegal))
