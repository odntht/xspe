;;;; sm53quad.lisp - SM53 quad SHFL and FSWZADD warp semantics and SPIR-V 1.3 lowering (isel_sm53quad).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(let ((fails 0))
  (flet ((check (what ok)
           (format t "~A: ~:[FAIL~;ok~]~%" what ok)
           (unless ok (incf fails))))

    ;; 1. Warp semantics: 4-lane quad dFdx (SHFL.BFLY 1 + FSWZADD 0x99),
    ;;    dFdy (SHFL.BFLY 2 + FSWZADD 0xA5), and quad broadcast (SHFL.IDX 2).
    ;;    Quad values: lane 0 = 1.0, lane 1 = 3.0, lane 2 = 6.0, lane 3 = 10.0.
    ;;    dFdx: lanes 0,1 = 3-1 = 2.0 (#x40000000); lanes 2,3 = 10-6 = 4.0 (#x40800000).
    ;;    dFdy: lanes 0,2 = 6-1 = 5.0 (#x40A00000); lanes 1,3 = 10-3 = 7.0 (#x40E00000).
    ;;    bcast 2: all 4 lanes = 6.0 (#x40C00000).
    (let* ((w (isa.nvsass::make-sm53-warp))
           (code #x20000)
           (vals '(#x3F800000 #x40400000 #x40C00000 #x41200000))
           (prog (isa.nvsass::sm53-program
                  '((isa.nvsass::shfl :rd 1 :ra 0 :rb 1 :b28 1 :b29 1 :f30w2 3 :f34w13 #x1C03 :f48w3 7)
                    (isa.nvsass::fswzadd :rd 2 :ra 1 :rb 0 :f28w8 #x99 :b44 0)
                    (isa.nvsass::shfl :rd 3 :ra 0 :rb 2 :b28 1 :b29 1 :f30w2 3 :f34w13 #x1C03 :f48w3 7)
                    (isa.nvsass::fswzadd :rd 4 :ra 3 :rb 0 :f28w8 #xA5 :b44 1)
                    (isa.nvsass::shfl :rd 5 :ra 0 :rb 2 :b28 1 :b29 1 :f30w2 0 :f34w13 #x1C03 :f48w3 0)
                    (isa.nvsass::exit)))))
      (dotimes (i (length prog))
        (with-isa (isa.nvsass::sm53) (set-mem 64 (+ code (* 8 i)) (aref prog i))))
      (dotimes (l 4)
        (let ((cpu (aref (isa.nvsass::sm53-warp-lanes w) l)))
          (setf (aref (isa.nvsass::sm53-r cpu) 0) (nth l vals)
                (isa.nvsass::sm53-pr cpu) #x80)))
      (isa.nvsass::sm53-warp-start w #x0000000F code 0)
      (isa.nvsass::sm53-warp-run w 100)
      (check "warp exc" (= (isa.nvsass::sm53-warp-exc w) 0))
      (flet ((lr (l r) (aref (isa.nvsass::sm53-r (aref (isa.nvsass::sm53-warp-lanes w) l)) r))
             (lp (l p) (bit-at (isa.nvsass::sm53-pr (aref (isa.nvsass::sm53-warp-lanes w) l)) p)))
        (check "warp dFdx" (and (= (lr 0 2) #x40000000) (= (lr 1 2) #x40000000)
                                (= (lr 2 2) #x40800000) (= (lr 3 2) #x40800000)))
        (check "warp dFdy" (and (= (lr 0 4) #x40A00000) (= (lr 1 4) #x40E00000)
                                (= (lr 2 4) #x40A00000) (= (lr 3 4) #x40E00000)))
        (check "warp bcast" (and (= (lr 0 5) #x40C00000) (= (lr 1 5) #x40C00000)
                                 (= (lr 2 5) #x40C00000) (= (lr 3 5) #x40C00000)))
        (check "warp valid pred" (and (= (lp 0 0) 1) (= (lp 1 0) 1) (= (lp 2 0) 1) (= (lp 3 0) 1)))))

    ;; 2. SPIR-V 1.3 lowering of fragment shader with KIL + quad SHFL + FSWZADD (both b44=0 and b44=1)
    (define-spv-translator sm53q :isa isa.nvsass::sm53
      :hosts (:spv-float-flush-fma :spv-float-fma)
      :device-modes (:nan-preserve :denorm-preserve :denorm-flush :fma)
      :decode isa.nvsass::sm53-decode :guard isa.nvsass::sm53-guard :skip isa.nvsass::sm53-sched-p
      :combine isa.nvsass::*sm53-modifier-sets*
      :io (:in isa.nvsass::ain :out isa.nvsass::aout :handles isa.nvsass::th)
      :arrays ((isa.nvsass::*sm53-cb* :bank-words 16384 :set 1 :storage 2 :banks 18))
      :names (isa.nvsass::exit isa.nvsass::kil isa.nvsass::ipa isa.nvsass::shfl isa.nvsass::fswzadd))

    (flet ((scan-spv (words n)
             (let ((cap-sg 0) (cap-q 0) (cap-dem 0) (op-dem 0) (op-kill 0) (op-swap 0) (op-bcast 0) (bi-sglid 0))
               (loop with at = 5 while (< at n) do
                 (let* ((w0 (aref words at)) (wc (ash w0 -16)) (op (logand w0 #xFFFF)))
                   (cond ((= op (isa.spirv::spv-opcode OpCapability))
                          (let ((c (aref words (+ at 1))))
                            (cond ((= c (isa.spirv::spv-enum Capability GroupNonUniform)) (incf cap-sg))
                                  ((= c (isa.spirv::spv-enum Capability GroupNonUniformQuad)) (incf cap-q))
                                  ((= c (isa.spirv::spv-enum Capability DemoteToHelperInvocation)) (incf cap-dem)))))
                         ((= op (isa.spirv::spv-opcode OpDecorate))
                          (when (and (>= wc 4)
                                     (= (aref words (+ at 2)) (isa.spirv::spv-enum Decoration BuiltIn))
                                     (= (aref words (+ at 3)) (isa.spirv::spv-enum BuiltIn SubgroupLocalInvocationId)))
                            (incf bi-sglid)))
                         ((= op (isa.spirv::spv-opcode OpDemoteToHelperInvocation)) (incf op-dem))
                         ((= op (isa.spirv::spv-opcode OpKill)) (incf op-kill))
                         ((= op (isa.spirv::spv-opcode OpGroupNonUniformQuadSwap)) (incf op-swap))
                         ((= op (isa.spirv::spv-opcode OpGroupNonUniformQuadBroadcast)) (incf op-bcast)))
                   (incf at (max 1 wc))))
               (list cap-sg cap-q cap-dem op-dem op-kill op-swap op-bcast bi-sglid))))
      (dolist (case-spec '(("frag-ftz" 1 0) ("frag-preserve" 0 1)))
        (destructuring-bind (label ftz want-env) case-spec
          (let* ((x (make-sm53q-xl))
                 (f (sm53q-iface x))
                 (prog (isa.nvsass::sm53-program
                        `((isa.nvsass::ipa :rd 0 :ra 255 :attr #x80 :mode 0 :pred-d 7)
                          (isa.nvsass::kil :pred 0)
                          (isa.nvsass::shfl :rd 1 :ra 0 :rb 1 :b28 1 :b29 1 :f30w2 3 :f34w13 #x1C03 :f48w3 7)
                          (isa.nvsass::fswzadd :rd 2 :ra 1 :rb 0 :f28w8 #x99 :b44 ,ftz)
                          (isa.nvsass::shfl :rd 3 :ra 0 :rb 2 :b28 1 :b29 1 :f30w2 3 :f34w13 #x1C1F :f48w3 7)
                          (isa.nvsass::fswzadd :rd 4 :ra 3 :rb 0 :f28w8 #xA5 :b44 ,ftz)
                          (isa.nvsass::shfl :rd 5 :ra 0 :rb 3 :b28 1 :b29 1 :f30w2 0 :f34w13 #x1C03 :f48w3 7)
                          (isa.nvsass::exit)))))
            (shade-iface-reset f (gfx-code shade-stage fragment))
            (shade-iface-input f 0 (gfx-code shade-slot varying) 0 (gfx-code shade-interp smooth))
            (shade-iface-output f 0 (gfx-code shade-slot color) 0)
            (setf (sm53q-stage x) (gfx-code shade-stage fragment)
                  (aref (sm53q-in-map x) 32) 1
                  (aref (sm53q-out-reg x) 0) 3
                  (aref (sm53q-out-reg x) 1) 5
                  (aref (sm53q-out-reg x) 2) 6
                  (aref (sm53q-out-reg x) 3) 1)
            (dotimes (i (length prog)) (setf (aref (sm53q-code x) i) (aref prog i)))
            (let* ((n (sm53q-translate x (length prog) 0 0))
                   (st (and (> n 0) (scan-spv (sm53q-words x) n))))
              (check (format nil "~A ok" label)
                     (and (> n 0) (= (sm53q-why x) 0) (= (sm53q-env x) want-env)))
              (check (format nil "~A spv1.3" label)
                     (and (> n 1) (= (aref (sm53q-words x) 1) #x00010300)))
              (check (format nil "~A ops" label)
                     (equal st '(1 1 0 0 1 2 1 1)))
              (check (format nil "~A deriv flag" label)
                     (= (sif-derivatives (isa.spirv::sps-iface (sm53q-sh x))) 1))))))

      ;; 2b. Direct grv graph with kill BEFORE quad-swap must demote to helper invocation
      (grv-reset)
      (let* ((st (grv "state0" :imm 0))
             (x (grv "input" :imm 0))
             (st1 (grv "kill" st (grv "eq" x (grv "const" :imm 0))))
             (sw (grv "quad-swap" x :imm 0))
             (st2 (grv "output" st1 sw :imm 0)))
        (grv-root st2)
        (let* ((n (grvspv-compile-fs))
               (st-ops (and (> n 0) (scan-spv *gs-words* n))))
          (check "grv kill-before-quad demotes" (and (> n 0) (equal st-ops '(0 1 1 1 0 1 0 0))))))

      ;; 3. Non-quad SHFL (seg=0, full 32-lane warp) must be refused cleanly with why=2 (no silent wrong code)
      (let* ((x (make-sm53q-xl))
             (f (sm53q-iface x))
             (prog (isa.nvsass::sm53-program
                    '((isa.nvsass::shfl :rd 1 :ra 0 :rb 1 :b28 1 :b29 1 :f30w2 3 :f34w13 #x001F :f48w3 7)
                      (isa.nvsass::exit)))))
        (shade-iface-reset f (gfx-code shade-stage fragment))
        (shade-iface-output f 0 (gfx-code shade-slot color) 0)
        (setf (sm53q-stage x) (gfx-code shade-stage fragment) (aref (sm53q-out-reg x) 0) 2)
        (dotimes (i (length prog)) (setf (aref (sm53q-code x) i) (aref prog i)))
        (let ((n (sm53q-translate x (length prog) 0 0)))
          (check "non-quad shfl refused" (and (= n 0) (= (sm53q-why x) +gpuxl-why-plan+)))))))

  (format t "sm53quad: ~:[FAIL (~D)~;ok~]~%" (= fails 0) fails)
  (unless (= fails 0) (error "sm53quad failed: ~D" fails)))
