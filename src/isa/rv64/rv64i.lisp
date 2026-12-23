;;;; rv64i.lisp - RISC-V base integer semantics (RV32I: 40, RV64I: 52, RV128I shared: 52).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each body is written from [RVUNPRIV] (chapters 2, 4 and 5: RV32I, RV64I and RV128I)
;;;; in the core vocabulary (docs/lisp.md), parameterised by *rv-xlen* (32, 64 or 128).
;;;; Encodings come from gen/*.lisp (DEFRV).

(in-package :isa.rv64)

;;; ---- upper immediates ([RVUNPRIV] 2.4.1, 4.2.1) ---------------------------

(defrv lui (:asm "lui" rd imm20) (:doc "Load Upper Immediate")
  (set-reg gpr rd (xwrap (u-imm))))

(defrv auipc (:asm "auipc" rd imm20) (:doc "Add Upper Immediate to PC")
  (set-reg gpr rd (xwrap (+ (rv64-pc cpu) (u-imm)))))

;;; ---- integer register-immediate ([RVUNPRIV] 2.4.1, 4.2.1) -----------------

(defrv addi (:asm "addi" rd rs1 (simm imm12)) (:doc "Add Immediate")
  (set-reg gpr rd (xwrap (+ (reg gpr rs1) (i-imm)))))

(defrv slti (:asm "slti" rd rs1 (simm imm12)) (:doc "Set Less Than Immediate")
  (set-reg gpr rd (b2i (< (xsext (reg gpr rs1)) (i-imm)))))

(defrv sltiu (:asm "sltiu" rd rs1 (simm imm12)) (:doc "Set Less Than Immediate Unsigned")
  (set-reg gpr rd (b2i (< (reg gpr rs1) (xwrap (i-imm))))))

(defrv xori (:asm "xori" rd rs1 (simm imm12)) (:doc "Exclusive OR Immediate")
  (set-reg gpr rd (logxor (reg gpr rs1) (xwrap (i-imm)))))

(defrv ori (:asm "ori" rd rs1 (simm imm12)) (:doc "OR Immediate")
  (set-reg gpr rd (logior (reg gpr rs1) (xwrap (i-imm)))))

(defrv andi (:asm "andi" rd rs1 (simm imm12)) (:doc "AND Immediate")
  (set-reg gpr rd (logand (reg gpr rs1) (xwrap (i-imm)))))

(defmacro define-rv-imm-shifts ()
  (let ((sh (ecase *rv-xlen* (32 'shamtw) (64 'shamtd) (128 'shamtq))))
    `(progn
       (defrv slli (:asm "slli" rd rs1 ,sh) (:doc "Shift Left Logical Immediate")
         (set-reg gpr rd (xwrap (ash (reg gpr rs1) ,sh))))
       (defrv srli (:asm "srli" rd rs1 ,sh) (:doc "Shift Right Logical Immediate")
         (set-reg gpr rd (ash (reg gpr rs1) (- ,sh))))
       (defrv srai (:asm "srai" rd rs1 ,sh) (:doc "Shift Right Arithmetic Immediate")
         (set-reg gpr rd (xwrap (ash (xsext (reg gpr rs1)) (- ,sh))))))))

(define-rv-imm-shifts)

(defrv addiw (:asm "addiw" rd rs1 (simm imm12)) (:doc "Add Word Immediate")
  (set-reg gpr rd (xwrap (sext 32 (+ (wrap 32 (reg gpr rs1)) (i-imm))))))

(defrv slliw (:asm "slliw" rd rs1 shamtw) (:doc "Shift Left Logical Word Immediate")
  (set-reg gpr rd (xwrap (sext 32 (ash (wrap 32 (reg gpr rs1)) shamtw)))))

(defrv srliw (:asm "srliw" rd rs1 shamtw) (:doc "Shift Right Logical Word Immediate")
  (set-reg gpr rd (xwrap (sext 32 (ash (wrap 32 (reg gpr rs1)) (- shamtw))))))

(defrv sraiw (:asm "sraiw" rd rs1 shamtw) (:doc "Shift Right Arithmetic Word Immediate")
  (set-reg gpr rd (xwrap (sext 32 (ash (sext 32 (reg gpr rs1)) (- shamtw))))))

;;; ---- integer register-register ([RVUNPRIV] 2.4.2, 4.2.2) ------------------

(defrv add (:asm "add" rd rs1 rs2) (:doc "Add")
  (set-reg gpr rd (xwrap (+ (reg gpr rs1) (reg gpr rs2)))))

(defrv sub (:asm "sub" rd rs1 rs2) (:doc "Subtract")
  (set-reg gpr rd (xwrap (- (reg gpr rs1) (reg gpr rs2)))))

(defrv sll (:asm "sll" rd rs1 rs2) (:doc "Shift Left Logical")
  (set-reg gpr rd (xwrap (ash (reg gpr rs1) (xshamt (reg gpr rs2))))))

(defrv slt (:asm "slt" rd rs1 rs2) (:doc "Set Less Than")
  (set-reg gpr rd (b2i (< (xsext (reg gpr rs1)) (xsext (reg gpr rs2))))))

(defrv sltu (:asm "sltu" rd rs1 rs2) (:doc "Set Less Than Unsigned")
  (set-reg gpr rd (b2i (< (reg gpr rs1) (reg gpr rs2)))))

(defrv xor (:asm "xor" rd rs1 rs2) (:doc "Exclusive OR")
  (set-reg gpr rd (logxor (reg gpr rs1) (reg gpr rs2))))

(defrv srl (:asm "srl" rd rs1 rs2) (:doc "Shift Right Logical")
  (set-reg gpr rd (ash (reg gpr rs1) (- (xshamt (reg gpr rs2))))))

(defrv sra (:asm "sra" rd rs1 rs2) (:doc "Shift Right Arithmetic")
  (set-reg gpr rd (xwrap (ash (xsext (reg gpr rs1)) (- (xshamt (reg gpr rs2)))))))

(defrv or (:asm "or" rd rs1 rs2) (:doc "OR")
  (set-reg gpr rd (logior (reg gpr rs1) (reg gpr rs2))))

(defrv and (:asm "and" rd rs1 rs2) (:doc "AND")
  (set-reg gpr rd (logand (reg gpr rs1) (reg gpr rs2))))

(defrv addw (:asm "addw" rd rs1 rs2) (:doc "Add Word")
  (set-reg gpr rd (xwrap (sext 32 (+ (wrap 32 (reg gpr rs1)) (wrap 32 (reg gpr rs2)))))))

(defrv subw (:asm "subw" rd rs1 rs2) (:doc "Subtract Word")
  (set-reg gpr rd (xwrap (sext 32 (- (wrap 32 (reg gpr rs1)) (wrap 32 (reg gpr rs2)))))))

(defrv sllw (:asm "sllw" rd rs1 rs2) (:doc "Shift Left Logical Word")
  (set-reg gpr rd (xwrap (sext 32 (ash (wrap 32 (reg gpr rs1)) (wrap 5 (reg gpr rs2)))))))

(defrv srlw (:asm "srlw" rd rs1 rs2) (:doc "Shift Right Logical Word")
  (set-reg gpr rd (xwrap (sext 32 (ash (wrap 32 (reg gpr rs1)) (- (wrap 5 (reg gpr rs2))))))))

(defrv sraw (:asm "sraw" rd rs1 rs2) (:doc "Shift Right Arithmetic Word")
  (set-reg gpr rd (xwrap (sext 32 (ash (sext 32 (reg gpr rs1)) (- (wrap 5 (reg gpr rs2))))))))

;;; ---- loads and stores ([RVUNPRIV] 2.6, 4.3, 5.2) --------------------------

(defrv lb (:asm "lb" rd (simm imm12) rs1) (:doc "Load Byte")
  (set-reg gpr rd (xwrap (sext 8 (mem 8 (xaddr (+ (reg gpr rs1) (i-imm))))))))

(defrv lh (:asm "lh" rd (simm imm12) rs1) (:doc "Load Halfword")
  (set-reg gpr rd (xwrap (sext 16 (mem 16 (xaddr (+ (reg gpr rs1) (i-imm))))))))

(defrv lw (:asm "lw" rd (simm imm12) rs1) (:doc "Load Word")
  (set-reg gpr rd (xsign32 (mem 32 (xaddr (+ (reg gpr rs1) (i-imm)))))))

(defrv lbu (:asm "lbu" rd (simm imm12) rs1) (:doc "Load Byte Unsigned")
  (:atomic :op :load :width 8 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-reg gpr rd (mem 8 (xaddr (+ (reg gpr rs1) (i-imm))))))

(defrv lhu (:asm "lhu" rd (simm imm12) rs1) (:doc "Load Halfword Unsigned")
  (:atomic :op :load :width 16 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-reg gpr rd (mem 16 (xaddr (+ (reg gpr rs1) (i-imm))))))

(defrv lwu (:asm "lwu" rd (simm imm12) rs1) (:doc "Load Word Unsigned")
  (:atomic :op :load :width 32 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-reg gpr rd (mem 32 (xaddr (+ (reg gpr rs1) (i-imm))))))

(defrv ld (:asm "ld" rd (simm imm12) rs1) (:doc "Load Doubleword")
  (:atomic :op :load :width 64 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-reg gpr rd (xsign64 (mem 64 (xaddr (+ (reg gpr rs1) (i-imm)))))))

(defrv sb (:asm "sb" rs2 (s-off imm12hi imm12lo) rs1) (:doc "Store Byte")
  (:atomic :op :store :width 8 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-mem 8 (xaddr (+ (reg gpr rs1) (s-imm))) (wrap 8 (reg gpr rs2))))

(defrv sh (:asm "sh" rs2 (s-off imm12hi imm12lo) rs1) (:doc "Store Halfword")
  (:atomic :op :store :width 16 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-mem 16 (xaddr (+ (reg gpr rs1) (s-imm))) (wrap 16 (reg gpr rs2))))

(defrv sw (:asm "sw" rs2 (s-off imm12hi imm12lo) rs1) (:doc "Store Word")
  (:atomic :op :store :width 32 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-mem 32 (xaddr (+ (reg gpr rs1) (s-imm))) (wrap 32 (reg gpr rs2))))

(defrv sd (:asm "sd" rs2 (s-off imm12hi imm12lo) rs1) (:doc "Store Doubleword")
  (:atomic :op :store :width 64 :order :relaxed :ref "[RVUNPRIV] 14.1")
  (set-mem 64 (xaddr (+ (reg gpr rs1) (s-imm))) (wrap 64 (reg gpr rs2))))

;;; ---- jumps and conditional branches ([RVUNPRIV] 2.5) ----------------------

(defrv jal (:asm "jal" rd (j-rel jimm20)) (:doc "Jump and Link")
  (let ((link (xwrap (+ (rv64-pc cpu) 4))))
    (set-reg gpr rd link)
    (branch-to (pc-rel (j-imm)))))

(defrv jalr (:asm "jalr" rd rs1 (simm imm12)) (:doc "Jump and Link Register")
  (let ((target (logandc2 (xaddr (xwrap (+ (reg gpr rs1) (i-imm)))) 1))
        (link (xwrap (+ (rv64-pc cpu) 4))))
    (set-reg gpr rd link)
    (branch-to target)))

(defrv beq (:asm "beq" rs1 rs2 (b-rel bimm12hi bimm12lo)) (:doc "Branch if Equal")
  (when (= (reg gpr rs1) (reg gpr rs2))
    (branch-to (pc-rel (b-imm)))))

(defrv bne (:asm "bne" rs1 rs2 (b-rel bimm12hi bimm12lo)) (:doc "Branch if Not Equal")
  (when (/= (reg gpr rs1) (reg gpr rs2))
    (branch-to (pc-rel (b-imm)))))

(defrv blt (:asm "blt" rs1 rs2 (b-rel bimm12hi bimm12lo)) (:doc "Branch if Less Than")
  (when (< (xsext (reg gpr rs1)) (xsext (reg gpr rs2)))
    (branch-to (pc-rel (b-imm)))))

(defrv bge (:asm "bge" rs1 rs2 (b-rel bimm12hi bimm12lo)) (:doc "Branch if Greater or Equal")
  (when (>= (xsext (reg gpr rs1)) (xsext (reg gpr rs2)))
    (branch-to (pc-rel (b-imm)))))

(defrv bltu (:asm "bltu" rs1 rs2 (b-rel bimm12hi bimm12lo)) (:doc "Branch if Less Than Unsigned")
  (when (< (reg gpr rs1) (reg gpr rs2))
    (branch-to (pc-rel (b-imm)))))

(defrv bgeu (:asm "bgeu" rs1 rs2 (b-rel bimm12hi bimm12lo)) (:doc "Branch if Greater or Equal Unsigned")
  (when (>= (reg gpr rs1) (reg gpr rs2))
    (branch-to (pc-rel (b-imm)))))

;;; ---- memory ordering and environment ([RVUNPRIV] 2.7, 2.8) ----------------

(defrv fence (:asm "fence" pred succ) (:doc "Memory Fence")
  (progn nil))

(defrv ecall (:asm "ecall") (:doc "Environment Call")
  (raise :ecall))

(defrv ebreak (:asm "ebreak") (:doc "Environment Breakpoint")
  (raise :ebreak))

;;; ---- ABI relocation facts (src/core/reloc.lisp) ---------------------------

(defabi-relocs lp64d
  :isa rv64
  :ref "[RVPSABI] Relocations; [RVUNPRIV] 2.3 (Immediate Encoding Variants)"
  :elf (:machine 243 :abs64 2 :call-reloc 19 :call-addend 0
        :addr-reloc 23 :addr-addend 0 :addr-lo-reloc 24 :addr-lo-pcrel t :pad-byte 0)
  :entries
  ((:name :auipc-hi20 :role :far-hi :insns (auipc)
    :slices ((imm20 (12 20))) :bias #x800 :reach (-2147483648 2147481599) :align 1 :live-patch nil
    :ref "[RVPSABI] R_RISCV_PCREL_HI20")
   (:name :jalr-lo12 :role :far-lo :insns (jalr)
    :slices ((imm12 (0 12))) :pc-delta -4 :reach (-2147483648 2147481599) :align 1 :live-patch nil
    :ref "[RVPSABI] R_RISCV_PCREL_LO12_I")
   (:name :jal :role :jump :insns (jal)
    :slices ((jimm20 (20 1) (1 10) (11 1) (12 8))) :live-patch :atomic-word
    :ref "[RVPSABI] R_RISCV_JAL; [RVUNPRIV] 2.3")
   (:name :branch :role :cond-branch :insns (beq bne blt bge bltu bgeu)
    :slices ((bimm12hi (12 1) (5 6)) (bimm12lo (1 4) (11 1))) :live-patch :atomic-word
    :ref "[RVPSABI] R_RISCV_BRANCH; [RVUNPRIV] 2.3")))
