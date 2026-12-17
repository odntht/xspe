;; VR4300 (an HLE build's) -> x86-64 (x86v4's costs): the auto pair (src/isel/mipsx86.lisp's "vr4300x86",
;; autopair.lisp), every instruction searched, its variants sampled and proved against the guest's semantics by
;; SAT: its coverage with each refusal's reason, then each plan with its price. A guest register is a host
;; register, 64 bits.
(in-package :isel)
(print-auto-pair "vr4300 -> x86-64" 'isa.mips::vr4300 (vr4300x86-plans) (vr4300x86-refusals))
(print-guest-tilings 'isa.mips::vr4300 (isel-host :x86) (vr4300x86-plans))
