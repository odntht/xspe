;;;; atomic.lisp - the C bitcode's atomics: ordered loads and stores, compare-and-swap, read-modify-write, fence.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The maintainer's choice on #214 (Q1 (a)): C11's atomics as instructions of their own, each with
;;;; its memory order declared (+CBC-ORDERS+), so a pair keeps what the order asks and no more. The
;;;; address is a register's value, with no offset. Each comes at the four widths (defcbcw): the
;;;; value read is zero-extended into rd, the value written is the low W bits.
;;;;
;;;;   ldaW rd, ra        rd = [ra]                                   acquire
;;;;   stlW rb, ra        [ra] = rb                                   release
;;;;   casW rd, ra, rb    old = [ra]; [ra] = rb when old = rd; rd = old   seq_cst
;;;;   amoaddW rd, ra, rb old = [ra]; [ra] = old + rb; rd = old         seq_cst
;;;;   amoandW, amoorW, amoxorW: AND, OR, XOR in its place              seq_cst
;;;;   amoxchgW rd, ra, rb old = [ra]; [ra] = rb; rd = old              seq_cst
;;;;   fence              a full barrier                               seq_cst
;;;;   fencear            loads before it, then all; all, then stores  acquire, release or both
;;;;   fenceld            loads before it are done before what follows starts (x86's LFENCE)
;;;;   fencesig           none for the machine: the compiler alone moves nothing over it (a signal's)
;;;; The four are one opcode, the kind in the place of the width.
;;;;
;;;; Here the steps are the values a run sees with one guest thread, which is what the interpreter
;;;; runs (src/sys/cbc has one); a pair makes them atomic and ordered as +CBC-ORDERS+ says (on
;;;; x86-64, a total store order: acquire and release are plain moves; seq_cst a lock prefix,
;;;; xchg, or a locked OR that changes nothing after a store).

(in-package :isa.cbc)

(defparameter +cbc-orders+
  '((lda . :acquire) (stl . :release) (cas . :seq-cst) (amoadd . :seq-cst) (amoand . :seq-cst)
    (amoor . :seq-cst) (amoxor . :seq-cst) (amoxchg . :seq-cst) (fence . :seq-cst) (fencear . :acq-rel)
    (fenceld . :load) (fencesig . :compiler))
  "each atomic instruction's memory order (C11's), by its name without the width")

;; (amo NAME OP DOC): the read-modify-write NAME at each width: rd the old W bits at [ra], [ra] the low W
;; bits of (OP old rb)
(defmacro defcbcamo (name op opcode doc)
  `(defcbcw ,name ,opcode :dab (:asm ,(string-downcase (symbol-name name)) rd ra rb) (:doc ,doc)
     (let* ((a (reg gpr ra)) (old (mem w a)))
       (set-mem w a (wrap w ,(if (eq op :xchg) '(src w rb) `(,op old (src w rb)))))
       (set-reg gpr rd old))))

(defcbcw lda #x22 :da (:asm "lda" rd ra) (:doc "Load W bits, zeros above: acquire") (:order () (:ll :ls))
  (set-reg gpr rd (mem w (reg gpr ra))))
(defcbcw stl #x23 :ab (:asm "stl" rb ra) (:doc "Store the low W bits: release") (:order (:ls :ss) ())
  (set-mem w (reg gpr ra) (src w rb)))
(defcbcw cas #x24 :dab (:asm "cas" rd ra rb)
    (:doc "Compare and swap: [ra] becomes rb's low W bits when it holds rd's; rd the old W bits")
  (let* ((a (reg gpr ra)) (old (mem w a)))
    (when (= old (src w rd)) (set-mem w a (src w rb)))
    (set-reg gpr rd old)))
(defcbcamo amoadd + #x25 "Add rb to [ra]; rd the old W bits")
(defcbcamo amoand logand #x26 "AND rb into [ra]; rd the old W bits")
(defcbcamo amoor logior #x27 "OR rb into [ra]; rd the old W bits")
(defcbcamo amoxor logxor #x28 "XOR rb into [ra]; rd the old W bits")
(defcbcamo amoxchg :xchg #x29 "Exchange [ra] and rb; rd the old W bits")
;; (defcbcfence NAME KIND DOC): the fence of KIND, 0 to 3; one guest thread sees nothing of any
(defmacro defcbcfence (name kind doc)
  `(definsn cbc ,name ,(cbc-shape :none #x2A kind) (:asm ,(string-downcase (symbol-name name))) (:doc ,doc)
     nil))
(defcbcfence fence 0 "A full barrier: every access before it before every one after")
(defcbcfence fencear 1 "Loads before it before every access after; every access before it before stores after")
(defcbcfence fenceld 2 "Loads before it are done before anything after it starts")
(defcbcfence fencesig 3 "A barrier for the compiler alone")
