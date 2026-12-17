;; R5900 (a PS2 build's, its loads and stores through a machine's bus) -> x86-64 (x86v4's costs): the auto pair
;; (src/isel/mipsx86.lisp's "r5900x86", autopair.lisp), every instruction searched, its variants sampled and
;; proved against the guest's semantics by SAT: its coverage with each refusal's reason, then each plan with
;; its price; and the loads and stores a block runs through the machine's memory, their values and address
;; errors proved.
(in-package :isel)
(print-auto-pair "r5900 -> x86-64" 'isa.mips::r5900 (r5900x86-plans) (r5900x86-refusals))
(print-guest-tilings 'isa.mips::r5900 (isel-host :x86) (r5900x86-plans))
(print-mips-rec-loads :x86 'isa.mips::r5900)
(print-mips-rec-stores :x86 'isa.mips::r5900)
