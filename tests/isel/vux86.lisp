;; The PS2 vector units' upper instructions on x86-64: the auto pair (src/isel/vux86.lisp,
;; autopair.lisp), every instruction searched, sampled and proved; VF and ACC as 128-bit registers,
;; an FMAC a lane map (src/isa/vu/micro.lisp's VU-FMAC) of the EE's exact double operations
;; (src/isa/mips/eefloat.lisp's -FORM macros). Each FMAC plan writes fd (or ACC), MAC and status;
;; a guard leaves out the cases the plan does not take (vf0 as an operand, whose lanes are constants):
;; the recompiler falls back to the interpreter there.
(in-package :isel)

(print-auto-pair "vu-upper -> x86-64" 'isa.vu::vu-upper (vux86-plans) (vux86-refusals))
(print-vu-x86 8)
(print-vu-x86-proofs)
