;;;; rspspum.lisp - the register map of the N64's RSP on the Cell's SPU (rspspu.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded before emit.lisp, in the package that this second host of a kit has (ctil's --package-alias rec=rec-spu where
;;;; the kit's own host is there too).

(in-package :core)

;; the SPU's registers and calls, as far as a register map asks: this belongs with the others in src/core/abi.lisp
(defabi-isa-numbered spu "R" 128)
(defabi cell-spu :isa spu :host t :ref "*(unverified: from memory)*"
  :word-bits 32 :sp "R1" :grows :down :align 16 :red-zone 0 :fp nil :link "R0"
  :args (:int ("R3" "R4" "R5" "R6")) :results (:int ("R3"))
  :callee-saved ("R80" "R81" "R82" "R83" "R84" "R85" "R86" "R87" "R88" "R89" "R90" "R91" "R92" "R93" "R94" "R95"
                 "R96" "R97" "R98" "R99" "R100" "R101" "R102" "R103" "R104" "R105" "R106" "R107"
                 "R108" "R109" "R110" "R111" "R112" "R113" "R114" "R115" "R116" "R117" "R118" "R119"
                 "R120" "R121" "R122" "R123" "R124" "R125" "R126" "R127")
  :reserved ())

(in-package :rec)

;; all 32 GPRs have an alias; a plan's temporaries and the vectors' aliases are below 32, where vec.lisp's masks end
(define-regmap :rsp ((:context r2) (:scratch r3 r4 r5 r6 r7 r8 r9 r10)
                     (:gpr-alias r32 r33 r34 r35 r36 r37 r38 r39 r40 r41 r42 r43 r44 r45 r46 r47 r48 r49 r50 r51 r52 r53 r54 r55 r56 r57
                      r58 r59 r60 r61 r62 r63)
                     (:vec-scratch r11 r12 r13 r14 r15 r16 r17 r18 r19 r20 r21 r22 r23 r24 r25) (:vec-alias r26 r27 r28 r29 r30 r31) (:host :spu)))

(defvar *rsp-spu-names* nil "the instructions to search a plan for, nil for all: a test's")
(defvar *rsp-spu-prove* t "T: only plans that are proved. A test that runs every block may do without")
