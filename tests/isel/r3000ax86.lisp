;; R3000A (a PS1 build's, its loads through a machine's bus) -> x86-64 (x86v4's costs): each instruction with
;; one GPR result, a guest register a host register's low half; the conditions of the branches a block holds and
;; the loads it runs from the machine's memory, their values in flight; every plan proved against the guest's
;; semantics, and each load's address error against the block's alignment test (src/isel/mipsx86.lisp,
;; guest-mips.lisp)
(in-package :isel)
(print-mips-rec :x86 'isa.mips::r3000a :auto t)
(print-mips-rec-branches :x86 'isa.mips::r3000a)
(print-mips-rec-loads :x86 'isa.mips::r3000a)
(print-mips-rec-stores :x86 'isa.mips::r3000a)
(print-auto-pair "r3000a -> x86-64" 'isa.mips::r3000a
                 (auto-pair-plans-for 'isa.mips::r3000a :x86)
                 (auto-pair-refusals 'isa.mips::r3000a :x86))
