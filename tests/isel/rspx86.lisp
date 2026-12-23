;; The N64's RSP -> x86-64 (x86v4's costs): each instruction with one GPR result, a guest register a host
;; register's low half; the conditions of the branches a block holds; the loads and stores of DMEM, a window a
;; block reads and writes natively where the bytes do not wrap; every plan proved against the guest's semantics
;; (src/isel/mipsx86.lisp's :rsp, guest-mips.lisp)
(in-package :isel)
(print-mips-rec :x86 'isa.mips::rsp)
(print-mips-rec-branches :x86 'isa.mips::rsp)
(print-mips-rec-windows :x86 'isa.mips::rsp)
(print-auto-pair "rsp -> x86-64" 'isa.mips::rsp
                 (auto-pair-plans-for 'isa.mips::rsp :x86)
                 (auto-pair-refusals 'isa.mips::rsp :x86))
