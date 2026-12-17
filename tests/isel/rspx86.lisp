;; The N64's RSP -> x86-64 (x86v4's costs): the auto pair (src/isel/mipsx86.lisp's "rspx86", autopair.lisp),
;; every instruction searched, its variants sampled and proved against the guest's semantics by SAT: its
;; coverage with each refusal's reason, then each plan with its price. A register is a host register's low
;; half; a load or store of DMEM is its bytes at 0400_0000h + ((A + k) AND FFFh), as the description gives them.
(in-package :isel)
(print-auto-pair "rsp -> x86-64" 'isa.mips::rsp (rspx86-plans) (rspx86-refusals))
(print-guest-tilings 'isa.mips::rsp (isel-host :x86) (rspx86-plans))
