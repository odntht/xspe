;;;; rv64a.lisp - RISC-V atomic instructions semantics (RV32A: 11, RV64A/RV128A: 22).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [RVUNPRIV] chapter 8 (RV32A / RV64A: LR/SC and AMO word/doubleword).

(in-package :isa.rv64)

;;; ---- 32-bit Load-Reserved / Store-Conditional ([RVUNPRIV] 8.2) ------------

(defrv lr.w (:asm "lr.w" rd rs1 aq rl) (:doc "Load-Reserved Word")
  (:atomic :op :ll :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.2")
  (let ((addr (xaddr (reg gpr rs1))))
    (setf (rv64-lr-valid cpu) 1 (rv64-lr-addr cpu) addr)
    (set-reg gpr rd (xsign32 (mem 32 addr)))))

(defrv sc.w (:asm "sc.w" rd rs2 rs1 aq rl) (:doc "Store-Conditional Word")
  (:atomic :op :sc :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.2")
  (let ((addr (xaddr (reg gpr rs1)))
        (val (wrap 32 (reg gpr rs2))))
    (if (and (= (rv64-lr-valid cpu) 1) (= (rv64-lr-addr cpu) addr))
        (progn
          (setf (rv64-lr-valid cpu) 0)
          (set-mem 32 addr val)
          (set-reg gpr rd 0))
        (progn
          (setf (rv64-lr-valid cpu) 0)
          (set-reg gpr rd 1)))))

;;; ---- 32-bit Atomic Memory Operations ([RVUNPRIV] 8.4) ---------------------

(defrv amoswap.w (:asm "amoswap.w" rd rs2 rs1 aq rl) (:doc "Atomic Swap Word")
  (:atomic :op :swap :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr src)
    (set-reg gpr rd (xsign32 old))))

(defrv amoadd.w (:asm "amoadd.w" rd rs2 rs1 aq rl) (:doc "Atomic Add Word")
  (:atomic :op :add :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (wrap 32 (+ old src)))
    (set-reg gpr rd (xsign32 old))))

(defrv amoxor.w (:asm "amoxor.w" rd rs2 rs1 aq rl) (:doc "Atomic XOR Word")
  (:atomic :op :xor :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (logxor old src))
    (set-reg gpr rd (xsign32 old))))

(defrv amoand.w (:asm "amoand.w" rd rs2 rs1 aq rl) (:doc "Atomic AND Word")
  (:atomic :op :and :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (logand old src))
    (set-reg gpr rd (xsign32 old))))

(defrv amoor.w (:asm "amoor.w" rd rs2 rs1 aq rl) (:doc "Atomic OR Word")
  (:atomic :op :or :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (logior old src))
    (set-reg gpr rd (xsign32 old))))

(defrv amomin.w (:asm "amomin.w" rd rs2 rs1 aq rl) (:doc "Atomic Min Signed Word")
  (:atomic :op :smin :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (if (< (sext 32 old) (sext 32 src)) old src))
    (set-reg gpr rd (xsign32 old))))

(defrv amomax.w (:asm "amomax.w" rd rs2 rs1 aq rl) (:doc "Atomic Max Signed Word")
  (:atomic :op :smax :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (if (> (sext 32 old) (sext 32 src)) old src))
    (set-reg gpr rd (xsign32 old))))

(defrv amominu.w (:asm "amominu.w" rd rs2 rs1 aq rl) (:doc "Atomic Min Unsigned Word")
  (:atomic :op :umin :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (if (< old src) old src))
    (set-reg gpr rd (xsign32 old))))

(defrv amomaxu.w (:asm "amomaxu.w" rd rs2 rs1 aq rl) (:doc "Atomic Max Unsigned Word")
  (:atomic :op :umax :width 32 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 32 (reg gpr rs2)))
         (old (mem 32 addr)))
    (set-mem 32 addr (if (> old src) old src))
    (set-reg gpr rd (xsign32 old))))

;;; ---- 64-bit Load-Reserved / Store-Conditional ([RVUNPRIV] 8.2) ------------

(defrv lr.d (:asm "lr.d" rd rs1 aq rl) (:doc "Load-Reserved Doubleword")
  (:atomic :op :ll :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.2")
  (let ((addr (xaddr (reg gpr rs1))))
    (setf (rv64-lr-valid cpu) 1 (rv64-lr-addr cpu) addr)
    (set-reg gpr rd (xsign64 (mem 64 addr)))))

(defrv sc.d (:asm "sc.d" rd rs2 rs1 aq rl) (:doc "Store-Conditional Doubleword")
  (:atomic :op :sc :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.2")
  (let ((addr (xaddr (reg gpr rs1)))
        (val (wrap 64 (reg gpr rs2))))
    (if (and (= (rv64-lr-valid cpu) 1) (= (rv64-lr-addr cpu) addr))
        (progn
          (setf (rv64-lr-valid cpu) 0)
          (set-mem 64 addr val)
          (set-reg gpr rd 0))
        (progn
          (setf (rv64-lr-valid cpu) 0)
          (set-reg gpr rd 1)))))

;;; ---- 64-bit Atomic Memory Operations ([RVUNPRIV] 8.4) ---------------------

(defrv amoswap.d (:asm "amoswap.d" rd rs2 rs1 aq rl) (:doc "Atomic Swap Doubleword")
  (:atomic :op :swap :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr src)
    (set-reg gpr rd (xsign64 old))))

(defrv amoadd.d (:asm "amoadd.d" rd rs2 rs1 aq rl) (:doc "Atomic Add Doubleword")
  (:atomic :op :add :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (wrap 64 (+ old src)))
    (set-reg gpr rd (xsign64 old))))

(defrv amoxor.d (:asm "amoxor.d" rd rs2 rs1 aq rl) (:doc "Atomic XOR Doubleword")
  (:atomic :op :xor :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (logxor old src))
    (set-reg gpr rd (xsign64 old))))

(defrv amoand.d (:asm "amoand.d" rd rs2 rs1 aq rl) (:doc "Atomic AND Doubleword")
  (:atomic :op :and :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (logand old src))
    (set-reg gpr rd (xsign64 old))))

(defrv amoor.d (:asm "amoor.d" rd rs2 rs1 aq rl) (:doc "Atomic OR Doubleword")
  (:atomic :op :or :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (logior old src))
    (set-reg gpr rd (xsign64 old))))

(defrv amomin.d (:asm "amomin.d" rd rs2 rs1 aq rl) (:doc "Atomic Min Signed Doubleword")
  (:atomic :op :smin :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (if (< (sext 64 old) (sext 64 src)) old src))
    (set-reg gpr rd (xsign64 old))))

(defrv amomax.d (:asm "amomax.d" rd rs2 rs1 aq rl) (:doc "Atomic Max Signed Doubleword")
  (:atomic :op :smax :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (if (> (sext 64 old) (sext 64 src)) old src))
    (set-reg gpr rd (xsign64 old))))

(defrv amominu.d (:asm "amominu.d" rd rs2 rs1 aq rl) (:doc "Atomic Min Unsigned Doubleword")
  (:atomic :op :umin :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (if (< old src) old src))
    (set-reg gpr rd (xsign64 old))))

(defrv amomaxu.d (:asm "amomaxu.d" rd rs2 rs1 aq rl) (:doc "Atomic Max Unsigned Doubleword")
  (:atomic :op :umax :width 64 :fields ((:acquire aq) (:release rl)) :rcsc t :when :a :ref "[RVUNPRIV] 8.4")
  (let* ((addr (xaddr (reg gpr rs1)))
         (src (wrap 64 (reg gpr rs2)))
         (old (mem 64 addr)))
    (set-mem 64 addr (if (> old src) old src))
    (set-reg gpr rd (xsign64 old))))
