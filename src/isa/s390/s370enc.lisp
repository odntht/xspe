;;;; s370enc.lisp - the S/370 instructions S/370-XA took away, whose encodings binutils does not have.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GNU binutils' table (gen/opcodes.lisp) starts at ESA/390, so the System/370's
;;;; channel I/O and 2K-block storage-key instructions are not in it. Their
;;;; encodings are written here from the S/370 manual's list of instructions
;;;; ([S370POP] appendix B, "Instructions Arranged by Name", pages B-1 to B-8,
;;;; and each instruction's page), in the generated file's form. :archs keeps
;;;; each to the System/360 and System/370 models (DEFS390ENC); the S/360 had
;;;; SIO, TIO, HIO, TCH, SSK and ISK, the S/370 added the others, and S/370-XA
;;;; replaced them all with the channel subsystem's instructions and ISKE/SSKE.

(in-package :isa.s390)

(defs390enc ssk "00001000 r1:4 r2:4" :len 2 :fmt :rr-rr :cpu :g5 :modes (:esa) :archs (:s360 :s370)
  :doc "set storage key ([S370POP] 10-45)")
(defs390enc isk "00001001 r1:4 r2:4" :len 2 :fmt :rr-rr :cpu :g5 :modes (:esa) :archs (:s360 :s370)
  :doc "insert storage key ([S370POP] 10-8)")
(defs390enc concs "1011001000000000 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "connect channel set ([S370POP] 10-4)")
(defs390enc discs "1011001000000001 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "disconnect channel set ([S370POP] 10-6)")
(defs390enc sio "1001110000000000 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s360 :s370)
  :doc "start I/O ([S370POP] 13-27)")
(defs390enc siof "1001110000000001 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "start I/O fast release ([S370POP] 13-27)")
(defs390enc tio "1001110100000000 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s360 :s370)
  :doc "test I/O ([S370POP] 13-34)")
(defs390enc clrio "1001110100000001 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "clear I/O ([S370POP] 13-17)")
(defs390enc hio "1001111000000000 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s360 :s370)
  :doc "halt I/O ([S370POP] 13-23)")
(defs390enc hdv "1001111000000001 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "halt device ([S370POP] 13-19)")
(defs390enc tch "1001111100000000 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s360 :s370)
  :doc "test channel ([S370POP] 13-33)")
(defs390enc clrch "1001111100000001 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "clear channel ([S370POP] 13-16)")
(defs390enc stidc "1011001000000011 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "store channel ID ([S370POP] 13-32)")
(defs390enc rrb "1011001000010011 b1:4 d1:12" :len 4 :fmt :s-rd :cpu :g5 :modes (:esa) :archs (:s370)
  :doc "reset reference bit ([S370POP] 10-36)")
