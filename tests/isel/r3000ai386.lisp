;; R3000A (its loads through a machine's bus, flat here) -> IA-32 (i486): a guest register a host register; each
;; instruction with one GPR result, the conditions of the branches and the loads a block holds, their values in
;; flight; every plan proved, then the derived pair's coverage of the whole CPU, what it leaves to the interpreter
;; by its reason (cmake/pairplans.cmake: XSPE_AUTO_PAIR_mipsi386)
(in-package :isel)
(print-mips-rec :i386 'isa.mips::r3000a)
(print-mips-rec-branches :i386 'isa.mips::r3000a)
(print-mips-rec-loads :i386 'isa.mips::r3000a)
(print-auto-pair "r3000a -> i386" 'isa.mips::r3000a
                 (auto-pair-plans-for 'isa.mips::r3000a :i386)
                 (auto-pair-refusals 'isa.mips::r3000a :i386))
