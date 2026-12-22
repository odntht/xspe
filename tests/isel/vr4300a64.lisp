;; VR4300 (an HLE build's) -> A64: each instruction with one GPR result, a guest register a host
;; register; the conditions of the branches a block holds and the loads it runs from RDRAM; every plan
;; proved against the guest's semantics (src/isel/guest-mips.lisp)
(in-package :isel)
(print-mips-rec :a64 'isa.mips::vr4300)
(print-mips-rec-branches :a64 'isa.mips::vr4300)
(print-mips-rec-loads :a64 'isa.mips::vr4300)
(print-mips-rec-stores :a64 'isa.mips::vr4300)
