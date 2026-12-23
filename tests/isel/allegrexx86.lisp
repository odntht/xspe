;; Allegrex (a PSP build's, its loads through a machine's bus) -> x86-64 (x86v4's costs): each instruction with one
;; GPR result, a guest register a host register's low half; the conditions of the branches a block holds and the
;; loads it runs from the machine's memory; every plan proved against the guest's semantics, and each load's address
;; error against the block's alignment test (src/isel/mipsx86.lisp, guest-mips.lisp)
(in-package :isel)
(print-mips-rec :x86 'isa.mips::allegrex)
(print-mips-rec-branches :x86 'isa.mips::allegrex)
(print-mips-rec-loads :x86 'isa.mips::allegrex)

;; a call whose declaration gives its result's width (DECLARED-CALL-WIDTH): a bus read, DEFBUS's :bus-read-bits on
;; its name, so the held-width scan bounds LL's value; an undeclared function, none. The Allegrex's GPRs then
;; held at 32 bits with the bus too
;; the derived pair's coverage of the whole CPU, what it leaves to the interpreter by its reason
(print-auto-pair "allegrex -> x86-64" 'isa.mips::allegrex
                 (auto-pair-plans-for 'isa.mips::allegrex :x86)
                 (auto-pair-refusals 'isa.mips::allegrex :x86))
(format t "declared width of (mips-bus-read32 a): ~S; of (mips-bus-read8 a): ~S; of (list a): ~S~%"
        (declared-call-width '(isa.mips:mips-bus-read32 a)) (declared-call-width '(isa.mips:mips-bus-read8 a))
        (declared-call-width '(list a)))
(format t "the Allegrex's held GPR width: ~S~%" (guest-gpr-held-width 'isa.mips::allegrex))
