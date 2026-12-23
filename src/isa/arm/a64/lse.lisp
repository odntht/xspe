;;;; lse.lisp - A64's atomics (FEAT_LSE): CAS, CASP, LDADD .. LDUMIN, SWP and their ordered forms, from the stubs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The execute functions of a64.sail ([SCARLETNX], from [SAILARM]):
;;;; execute_aarch64_instrs_memory_atomicops_ld, _swp, _cas_single and
;;;; _cas_pair. Each reads its operands (Xs, and Xt for a compare-and-swap),
;;;; then the address (Xn, or the SP for Rn 31), does MemAtomic on the word
;;;; there, and writes the word it held: LD<op> and SWP to Xt (none for Rt
;;;; 31: ST<op> is LD<op> with Rt XZR), CAS and CASP to Xs (and Xs+1),
;;;; zero-extended to the register size. nx.sail's MemAtomic is one host
;;;; atomic of the access size, sequentially consistent whatever the
;;;; acquire and release bits ask (A, R, L, o0: the ordered forms LDADDA,
;;;; LDADDL, LDADDAL, CASA, CASL, CASAL ... share one body); LDCLR is an
;;;; AND with the operand inverted. Core's RMW-MEM is that primitive: with
;;;; the a64-cas switch (XSPE_THREADS_HOST, guest threads on host threads)
;;;; a host atomic in the stripe of the address's 128-byte line, as the
;;;; store-exclusives are (ldst.lisp), else the plain read and write. As
;;;; ldst.lisp: no alignment fault, little-endian data.
;;;;
;;;; CASP: a pair of words is one 64-bit word, Xs (and Xt) the low word; a
;;;; pair of doublewords one of 128 bits. An odd Rs or Rt is UNDEFINED
;;;; (decode_casp_..._cas_pair). Rs or Rt 30 makes the pair's second
;;;; register XZR: it reads 0 and its write is lost, as the Sail's X_read
;;;; and X_set of 31 do.
;;;;
;;;; An instruction of the model feature :lse (ARMv8.1's FEAT_LSE): the
;;;; a78c model has it, the el0 and a57 models not (ARMv8.0), so there they
;;;; stay undefined.

(in-package :isa.a64)

;; the operation on the word at Xn or the SP, -> the word it held
(defmacro lse-rmw (n op v &optional (cmp 0))
  (let ((a (gensym "A")))
    (if (build-has :a64-cas)
        `(let ((,a (xreg-sp rn 64))) (line-locked ,a (rmw-mem ,n ,a ,op ,v :cmp ,cmp)))
        `(rmw-mem ,n (xreg-sp rn 64) ,op ,v :cmp ,cmp :atomic nil))))

;; LD<op> and SWP: Xs the operand, the old word to Xt
(defmacro lse-ld (regsize datasize op)
  (let ((old (gensym "OLD")))
    `(let ((,old ,(if (eq op :clr)
                      `(lse-rmw ,datasize :and (wrap ,datasize (lognot (xreg rs ,datasize))))
                      `(lse-rmw ,datasize ,op (xreg rs ,datasize)))))
       (set-x rt ,regsize ,old))))

;; (deflse-family base op): BASE-32, BASE-64 (size<0> at 30), BASEb and BASEh with :atomic facts ([ARMARM] C3.2.12)
(defmacro deflse-family (base op)
  (let ((n32 (intern (format nil "~A-32" (symbol-name base)) (symbol-package base)))
        (n64 (intern (format nil "~A-64" (symbol-name base)) (symbol-package base)))
        (nb  (intern (format nil "~AB"   (symbol-name base)) (symbol-package base)))
        (nh  (intern (format nil "~AH"   (symbol-name base)) (symbol-package base)))
        (s   (string-downcase (symbol-name base))))
    `(progn
       (defa64x ,n32 ,base ((30 0)) (:doc ,(concatenate 'string s " w")) (:feature :lse)
         (:atomic :op ,op :width 32 :fields ((:acquire a) (:release r)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
         (lse-ld 32 32 ,op))
       (defa64x ,n64 ,base ((30 1)) (:doc ,(concatenate 'string s " x")) (:feature :lse)
         (:atomic :op ,op :width 64 :fields ((:acquire a) (:release r)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
         (lse-ld 64 64 ,op))
       (defa64 ,nb (:doc ,(concatenate 'string s "b")) (:feature :lse)
         (:atomic :op ,op :width 8 :fields ((:acquire a) (:release r)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
         (lse-ld 32 8 ,op))
       (defa64 ,nh (:doc ,(concatenate 'string s "h")) (:feature :lse)
         (:atomic :op ,op :width 16 :fields ((:acquire a) (:release r)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
         (lse-ld 32 16 ,op)))))

(deflse-family ldadd :add)
(deflse-family ldclr :clr)
(deflse-family ldeor :xor)
(deflse-family ldset :or)
(deflse-family ldsmax :smax)
(deflse-family ldsmin :smin)
(deflse-family ldumax :umax)
(deflse-family ldumin :umin)
(deflse-family swp :swap)

;; CAS: Xs the compare value, Xt the new; the old word to Xs
(defmacro lse-cas (regsize datasize)
  (let ((old (gensym "OLD")))
    `(let ((,old (lse-rmw ,datasize :cas (xreg rt ,datasize) (xreg rs ,datasize))))
       (set-x rs ,regsize ,old))))

(defa64x cas-32 cas ((30 0)) (:doc "cas w") (:feature :lse)
  (:atomic :op :cas :width 32 :fields ((:acquire l) (:release o0)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
  (lse-cas 32 32))
(defa64x cas-64 cas ((30 1)) (:doc "cas x") (:feature :lse)
  (:atomic :op :cas :width 64 :fields ((:acquire l) (:release o0)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
  (lse-cas 64 64))
(defa64 casb (:doc "casb") (:feature :lse)
  (:atomic :op :cas :width 8 :fields ((:acquire l) (:release o0)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
  (lse-cas 32 8))
(defa64 cash (:doc "cash") (:feature :lse)
  (:atomic :op :cas :width 16 :fields ((:acquire l) (:release o0)) :rcsc t :when :lse :ref "[ARMARM] C3.2.12")
  (lse-cas 32 16))

;; CASP: Xs:Xs+1 the compare value, Xt:Xt+1 the new, the first register the low half; the old pair to Xs:Xs+1
(defmacro lse-casp (datasize)
  (let ((old (gensym "OLD")) (w (* 2 datasize)))
    `(if (or (= (bit-at rs 0) 1) (= (bit-at rt 0) 1))
         (raise :illegal)
         (let ((,old (lse-rmw ,w :cas
                              (logior (xreg rt ,datasize) (ash (xreg (+ rt 1) ,datasize) ,datasize))
                              (logior (xreg rs ,datasize) (ash (xreg (+ rs 1) ,datasize) ,datasize)))))
           (set-x rs ,datasize (wrap ,datasize ,old))
           (set-x (+ rs 1) ,datasize (ash ,old ,(- datasize)))))))

(defa64x casp-32 casp ((30 0)) (:doc "casp w") (:feature :lse)
  (:atomic :op :cas :width 64 :align 8 :fields ((:acquire l) (:release o0)) :rcsc t :when :lse :cost 3 :ref "[ARMARM] C3.2.12")
  (lse-casp 32))
(defa64x casp-64 casp ((30 1)) (:doc "casp x") (:feature :lse)
  (:atomic :op :cas :width 128 :align 16 :fields ((:acquire l) (:release o0)) :rcsc t :when :lse :cost 3 :ref "[ARMARM] C3.2.12")
  (lse-casp 64))
