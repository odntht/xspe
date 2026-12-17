;; Allegrex (a PSP build's, its bus loads the machine's RAM map) -> x86-64 (x86v4's costs): the auto pair
;; (src/isel/mipsx86.lisp's "allegrexx86", autopair.lisp), every instruction searched, its variants sampled
;; and proved against the guest's semantics by SAT: its coverage with each refusal's reason, then each plan
;; with its price, and the fast-path RAM loads (guest-mips.lisp)
(in-package :isel)
(print-auto-pair "allegrex -> x86-64" 'isa.mips::allegrex (allegrexx86-plans) (allegrexx86-refusals))
(print-guest-tilings 'isa.mips::allegrex (isel-host :x86) (allegrexx86-plans))
(print-mips-rec-loads :x86 'isa.mips::allegrex)

;; a call whose declaration gives its result's width (DECLARED-CALL-WIDTH): a bus read, DEFBUS's :bus-read-bits on
;; its name, so the held-width scan bounds LL's value; an undeclared function, none. The Allegrex's GPRs then
;; held at 32 bits with the bus too
(format t "declared width of (mips-bus-read32 a): ~S; of (mips-bus-read8 a): ~S; of (list a): ~S~%"
        (declared-call-width '(isa.mips:mips-bus-read32 a)) (declared-call-width '(isa.mips:mips-bus-read8 a))
        (declared-call-width '(list a)))
(format t "the Allegrex's held GPR width: ~S~%" (guest-gpr-held-width 'isa.mips::allegrex))
