;; R3000A (a PS1 build's, its loads through a machine's bus) -> x86-64 (x86v4's costs): the auto pair
;; (src/isel/mipsx86.lisp's "r3000ax86", autopair.lisp), every instruction searched, its variants sampled and
;; proved against the guest's semantics by SAT: its coverage with each refusal's reason, then each plan with
;; its price; and the loads a block runs from the machine's memory, their values in flight, proved.
(in-package :isel)
(print-auto-pair "r3000a -> x86-64" 'isa.mips::r3000a (r3000ax86-plans) (r3000ax86-refusals))
(print-guest-tilings 'isa.mips::r3000a (isel-host :x86) (r3000ax86-plans))
(print-mips-rec-loads :x86 'isa.mips::r3000a)
