;;;; spukitmap.lisp - the register map of the RSP on the SPU for the tests of the kit's writer (spukit.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)
;; the SPU's registers and its programs' calls, as far as a register map asks: no row of src/core/abi.lisp yet
(defabi-isa-numbered spu "R" 128)
(defabi cell-spu :isa spu :host t :ref "[SPUABI] 3 (the registers)" :word-bits 32 :sp "R1" :grows :down :align 16 :red-zone 0 :fp nil :link "R0"
  :args (:int ("R3" "R4")) :results (:int ("R3")) :callee-saved ("R80" "R81") :reserved ())
(in-package :rec)
(define-regmap :rsp ((:context r2) (:scratch r3 r4 r5 r6 r7 r8 r9 r10)
                     (:gpr-alias r32 r33 r34 r35 r36 r37 r38 r39 r40 r41 r42 r43 r44 r45 r46 r47 r48 r49 r50 r51 r52 r53 r54 r55 r56 r57 r58 r59 r60 r61 r62 r63)
                     (:vec-scratch r11 r12 r13 r14 r15 r16 r17 r18 r19 r20 r21 r22 r23 r24 r25) (:vec-alias r26 r27 r28 r29 r30 r31) (:host :spu)))
(defvar *spu-kit-names* nil "the instructions to search a plan for, nil for all")
(defvar *spu-kit-beside* 16 "the longest block compared with genspu.lisp's program, whose plans are searched word by word")
