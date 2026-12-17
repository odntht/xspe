;; The N64's RSP -> x86-64 (x86v4's costs): each instruction with one GPR result, a guest register a host
;; register's low half; the conditions of the branches a block holds; the loads and stores of DMEM, a window a
;; block reads and writes natively where the bytes do not wrap; and the vector unit's auto plans and per-op
;; proofs (src/isel/mipsx86.lisp's :rsp, guest-mips.lisp)
(in-package :isel)
(print-mips-rec :x86 'isa.mips::rsp)
(print-mips-rec-branches :x86 'isa.mips::rsp)
(print-mips-rec-windows :x86 'isa.mips::rsp)

(defparameter *rsp-vu-names*
  (mapcar (lambda (n) (intern (symbol-name n) :isa.mips))
          '(vmulf vmulu vmudl vmudm vmudn vmudh vmacf vmacu vmadl vmadm vmadn vmadh
            vrndp vrndn vmulq vmacq
            vadd vsub vabs vaddc vsubc vsar
            vlt veq vne vge vmrg vch vcl vcr
            vand vnand vor vnor vxor vnxor
            vsut vaddb vsubb vaccb vsucb vsad vsac vsum v30 v31 v46 v47
            v70 v71 v72 v73 v74 v75 v76
            vnop vnull
            vrcp vrcpl vrcph vrsq vrsql vrsqh vmov
            mfc2 mtc2 cfc2 ctc2
            lbv lsv llv ldv lqv lrv lpv luv lhv lfv ltv
            sbv ssv slv sdv sqv srv spv suv shv sfv swv stv)))

(let ((vu-plans (remove-if-not (lambda (p) (member (first p) *rsp-vu-names*)) (rspx86-plans))))
  (print-auto-pair "rsp -> x86-64" 'isa.mips::rsp (rspx86-plans) (rspx86-refusals))
  (print-guest-tilings 'isa.mips::rsp (isel-host :x86) vu-plans :samples 8)
  (print-guest-proofs "rsp -> x86-64" 'isa.mips::rsp (isel-host :x86) vu-plans))
