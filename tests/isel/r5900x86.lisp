;; R5900 (a PS2 build's, its loads and stores through a machine's bus) -> x86-64 (x86v4's costs): each instruction
;; with one GPR result, a guest register's low 64 bits a host register; the conditions of the branches a block holds
;; and the loads and stores it runs to and from the machine's memory; every plan proved against the guest's
;; semantics, and each load's and store's address error against the block's alignment test
;; (src/isel/guest-mips.lisp); the multimedia instructions' whole 128-bit results are the auto pair's
;; (cmake/pairplans.cmake: XSPE_AUTO_PAIR_mipsx86, tests/rec/eeplans.lisp), as the recompiler takes them
;; (MIPS-REC-ROWS), and its coverage of the rest of the R5900 follows
(in-package :isel)
(print-mips-rec :x86 'isa.mips::r5900)
(print-mips-rec-branches :x86 'isa.mips::r5900)
(print-mips-rec-loads :x86 'isa.mips::r5900)
(print-mips-rec-stores :x86 'isa.mips::r5900)
(print-auto-pair "r5900 -> x86-64" 'isa.mips::r5900
                 (auto-pair-plans-for 'isa.mips::r5900 :x86)
                 (auto-pair-refusals 'isa.mips::r5900 :x86))
