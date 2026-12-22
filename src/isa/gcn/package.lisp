;;;; package.lisp - the ISA.GCN package: AMD's Graphics Core Next shader ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.gcn
  (:use :cl :core)
  (:export
    #:defgcnformat #:defgcnop #:gcn-format-list #:gcn-op-list #:gcnf-name #:gcnf-width #:gcnf-encoding
    #:gcnf-fields #:gcno-name #:gcno-format #:gcno-opcode #:gcno-desc #:gcno-index #:*gcn-unread*
    #:gcn-field #:gcn-decode #:gcn-insn-size #:gcn-say-op
    #:gcn-smem-op #:gcn-smem-base #:gcn-smem-dst #:gcn-smem-offset #:gcn-vop3-op #:gcn-vop3-clamp
    #:gcn-mtbuf-op #:gcn-mtbuf-fmt #:gcn-vsharp-fmt #:gcn-tsharp-size
    ;; semantics (sem.lisp, gen/sem.lisp)
    #:defgcnsem #:defgcnsem-hand #:find-gcn-sem #:gcn-sem-list #:gcns-name #:gcns-width #:gcns-body #:gcns-hand
    #:gcn-alu-sem-p
    #:find-gcn-op #:gcn-op-format-name))
