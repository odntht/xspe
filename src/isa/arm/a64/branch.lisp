;;;; branch.lisp - A64 branches and the pc-relative addresses, written by hand from the stubs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As int.lisp: the Sail of gen/stubs.lisp (a64.sail) in the normalized
;;;; vocabulary: BRANCH-TO, PC-REL (from the branch's own address,
;;;; DEFCONTROL's :rel-base :pc) and LINK-ADDRESS (pc + 4). A branch ends a
;;;; block. Pointer authentication's branches (BRAA, RETAA ...) are in
;;;; pauth.lisp (the a78c model); BTI is a hint, a NOP (nx.sail: Horizon maps
;;;; no guarded page).

(in-package :isa.a64)

;;; ---- B, BL ([a64.sail] execute_..._branch_unconditional_immediate) --------------
;; pc + imm26 * 4 (+-128 MiB); BL writes the return address to X30
(defa64 b-uncond (:doc "b") (branch-to (pc-rel (sext 28 (ash imm26 2)))))
(defa64 bl (:doc "bl")
  (set-reg gpr 30 (wrap 64 (link-address)))
  (branch-to (pc-rel (sext 28 (ash imm26 2)))))

;;; ---- BR, BLR, RET ([a64.sail] execute_..._branch_unconditional_register) --------
;; to Xn (31 the zero register), read before BLR writes X30 (BLR X30)
(defa64 br (:doc "br") (branch-to (xreg rn 64)))
(defa64 blr (:doc "blr")
  (let ((target (xreg rn 64)))
    (set-reg gpr 30 (wrap 64 (link-address)))
    (branch-to target)))
(defa64 ret (:doc "ret") (branch-to (xreg rn 64)))

;;; ---- B.cond, CBZ, CBNZ, TBZ, TBNZ ([a64.sail] execute_..._branch_conditional_*) --
;; pc + imm19 * 4 (+-1 MiB), pc + imm14 * 4 (+-32 KiB) where the test holds
(defa64 b-cond (:doc "b.cond")
  (when (= (condition-holds cond) 1) (branch-to (pc-rel (sext 21 (ash imm19 2))))))
;; BC.cond (FEAT_HBC, ARMv8.8): hinted conditional branch
(defa64 bc-cond (:doc "bc.cond") (:feature :hbc)
  (when (= (condition-holds cond) 1) (branch-to (pc-rel (sext 21 (ash imm19 2))))))
(defa64w cbz (w) (when (= (xreg rt w) 0) (branch-to (pc-rel (sext 21 (ash imm19 2))))))
(defa64w cbnz (w) (when (/= (xreg rt w) 0) (branch-to (pc-rel (sext 21 (ash imm19 2))))))
;; the bit b5:b40 of Xt (b5 picks the width, so the bit is in it)
(defa64 tbz (:doc "tbz")
  (when (= (bit-at (xreg rt 64) (logior (ash b5 5) b40)) 0) (branch-to (pc-rel (sext 16 (ash imm14 2))))))
(defa64 tbnz (:doc "tbnz")
  (when (= (bit-at (xreg rt 64) (logior (ash b5 5) b40)) 1) (branch-to (pc-rel (sext 16 (ash imm14 2))))))

;;; ---- ADR, ADRP ([a64.sail] execute_..._address_pc_rel) --------------------------
;; pc + immhi:immlo (+-1 MiB); ADRP: the pc's 4 KiB page + immhi:immlo pages (+-4 GiB)
(defa64 adr (:doc "adr")
  (set-x rd 64 (wrap 64 (pc-rel (sext 21 (logior (ash immhi 2) immlo))))))
(defa64 adrp (:doc "adrp")
  (set-x rd 64 (wrap 64 (+ (logand (insn-pc) (lognot #xFFF)) (sext 33 (ash (logior (ash immhi 2) immlo) 12))))))

;;; ---- ABI relocation facts (src/core/reloc.lisp) --------------------------------

(defabi-relocs aapcs64
  :isa a64
  :ref "[AAELF64] 5.7 (Relocations); [ARMARM] B2.2.5 (Concurrent modification and execution of instructions)"
  :elf (:machine 183 :abs64 257 :call-reloc 283 :call-addend 0
        :addr-reloc 275 :addr-addend 0 :addr-lo-reloc 277 :addr-lo-pcrel nil :pad-byte 0)
  :entries
  ((:name :b26 :role :jump :insns (b-uncond bl)
    :slices ((imm26 (2 26))) :live-patch :atomic-word
    :ref "[AAELF64] R_AARCH64_JUMP26/CALL26; [ARMARM] B2.2.5")
   (:name :b19-cond :role :cond-branch :insns (b-cond)
    :slices ((imm19 (2 19))) :live-patch :atomic-word
    :ref "[AAELF64] R_AARCH64_CONDBR19; [ARMARM] B2.2.5")
   (:name :b19-cbz :role :cond-branch :insns (cbz-32 cbnz-32 cbz-64 cbnz-64)
    :slices ((imm19 (2 19))) :live-patch :atomic-word
    :ref "[AAELF64] R_AARCH64_CONDBR19; [ARMARM] B2.2.5")
   (:name :ldr19 :role :literal :insns (ldr-lit-fpsimd)
    :slices ((imm19 (2 19))) :live-patch nil
    :ref "[AAELF64] R_AARCH64_LD_PREL_LO19")))
