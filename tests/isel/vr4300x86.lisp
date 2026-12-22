;; VR4300 (an HLE build's) -> x86-64 (x86v4's costs): each instruction with one GPR result, a guest register a
;; host register; the conditions of the branches a block holds and the loads it runs from RDRAM; every plan
;; proved against the guest's semantics (src/isel/mipsx86.lisp, guest-mips.lisp)
(in-package :isel)
(print-mips-rec :x86 'isa.mips::vr4300 :auto t)
(print-mips-rec-branches :x86 'isa.mips::vr4300)
(print-mips-rec-loads :x86 'isa.mips::vr4300)
(print-mips-rec-stores :x86 'isa.mips::vr4300)
(print-auto-pair "vr4300 -> x86-64" 'isa.mips::vr4300
                 (auto-pair-plans-for 'isa.mips::vr4300 :x86)
                 (auto-pair-refusals 'isa.mips::vr4300 :x86))
