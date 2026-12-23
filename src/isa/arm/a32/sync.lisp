;;;; sync.lisp - AArch32's exclusives, acquire and release accesses, barriers, and CP15's registers at EL0.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As int.lisp: an execute function of [instrs32] is a macro shared by A32
;;;; and T32, an encoding's body its decode function. The exclusive monitor
;;;; (state.lisp) is A64's, value based: LDREX arms it with the address, log2
;;;; of the size and the value read; STREX stores when it is armed at the
;;;; address for a size at least the store's and the memory still holds the
;;;; value (AArch32_ExclusiveMonitorsPass, IMPLEMENTATION DEFINED in what it
;;;; compares: Arm ARM A3.4.5), then clears it; Rd is 0 when it stored, else 1.
;;;; Every exclusive access is MemA's: an address not aligned to its size
;;;; raises :alignment, before the monitor is read (Arm ARM A3.4.3), LDREXD's
;;;; and STREXD's to 8. CLREX clears the monitor.
;;;;
;;;; The acquire and release forms (LDA, STL, LDAEX, STLEX ..., ARMv8: the
;;;; :armv8 feature) are the plain accesses with their order for the other
;;;; threads beside them (:order, core's order.lisp), as A64's ldst.lisp.
;;;; DMB, DSB and ISB, and CP15's three, order the accesses of threads that run
;;;; at once (core's order.lisp), and nothing in a build whose guest threads
;;;; never do; ISB, and CP15ISB, end a block (a context synchronization: code written before it runs
;;;; after it).
;;;;
;;;; The coprocessor transfers at EL0 (MRC, MCR, MRRC, MCRR to p14 or p15)
;;;; reach the registers the Arm ARM lets PL0 use, as the Vita's and the
;;;; Switch's systems configure them [ARMARM7] B4.1, [ARMARM-A] G8:
;;;;
;;;;   TPIDRURW   MRC/MCR p15, 0, c13, c0, 2   read and written
;;;;   TPIDRURO   MRC     p15, 0, c13, c0, 3   read only at PL0 (the system sets it)
;;;;   CP15ISB    MCR     p15, 0, c7, c5, 4    ISB
;;;;   CP15DSB    MCR     p15, 0, c7, c10, 4   DSB
;;;;   CP15DMB    MCR     p15, 0, c7, c10, 5   DMB
;;;;   CNTFRQ     MRC     p15, 0, c14, c0, 0   :generic-timer: the model's :cntfrq
;;;;   CNTPCT     MRRC    p15, 0, c14          :generic-timer: the counter
;;;;   CNTVCT     MRRC    p15, 1, c14          :generic-timer: the counter
;;;;
;;;; Any other is UNDEFINED at EL0 (:illegal): the Cortex-A9 has no generic
;;;; timer [A9TRM], so its CNT* are UNDEFINED, and the performance monitors
;;;; are when PMUSERENR is 0, as the systems leave it. The counter is a host
;;;; interface, HOST-A32-COUNTER, as A64's: a machine on a virtual clock
;;;; redefines A32-COUNTER.

(in-package :isa.a32)

;;; ---- the counter ---------------------------------------------------------------------

;; the reference counts one per read, so that tests give the same results everywhere
(defvar *reference-a32-counter* 0)
(defhost host-a32-counter () (unsigned-byte 64)
  (setq *reference-a32-counter* (wrap 64 (+ *reference-a32-counter* 1))))

(declaim (notinline a32-counter))
(defun a32-counter (cpu)
  "CNTVCT and CNTPCT for CPU: the host's counter; a machine may redefine it"
  (declare (type arm cpu) (ignore cpu))
  (host-a32-counter))

;;; ---- the execute functions ---------------------------------------------------------

;; LDREX, LDREXB, LDREXH, LDAEX ... ([instrs32] LDREX_Op_A ...): Rn + IMM32,
;; aligned to SIZE bytes; the monitor armed with the value read
(defmacro ldrex-op (size tt n imm32)
  `(let ((addr (wrap 32 (+ (r ,n) ,imm32))))
     (if (/= (logand addr ,(- size 1)) 0)
         (raise :alignment)
         (let ((data (mem ,(* 8 size) addr)))
           (setf (arm-excl-on cpu) 1 (arm-excl-addr cpu) addr
                 (arm-excl-size cpu) ,(- (integer-length size) 1) (arm-excl-value cpu) data)
           (set-r ,tt data)))))

;; LDREXD, LDAEXD ([instrs32] LDREXD_Op_A): Rt the word at the address, Rt2 the next
(defmacro ldrexd-op (tt t2 n)
  `(let ((addr (r ,n)))
     (if (/= (logand addr 7) 0)
         (raise :alignment)
         (let ((data (mem 64 addr)))
           (setf (arm-excl-on cpu) 1 (arm-excl-addr cpu) addr (arm-excl-size cpu) 3 (arm-excl-value cpu) data)
           (set-r ,tt (logand data #xFFFFFFFF))
           (set-r ,t2 (ash data -32))))))

;; STREX ... ([instrs32] STREX_Op_A): DATA (SIZE bytes) at Rn + IMM32 where
;; the monitor passes; Rd 0 when stored, else 1; the monitor cleared
(defmacro strex-op (size d n imm32 data)
  (if (and (build-has :threads-host) (getf (find-mem 'arm nil) :space))
      `(let ((addr (wrap 32 (+ (r ,n) ,imm32))))
         (if (/= (logand addr ,(- size 1)) 0)
             (raise :alignment)
             (let* ((v ,data)
                    (ok (and (= (arm-excl-on cpu) 1) (= (arm-excl-addr cpu) addr)
                             (<= ,(- (integer-length size) 1) (arm-excl-size cpu))
                             (= (cas-mem ,(* 8 size) addr (wrap ,(* 8 size) (arm-excl-value cpu)) v) 1))))
               (setf (arm-excl-on cpu) 0)
               (set-r ,d (if ok 0 1)))))
      `(let ((addr (wrap 32 (+ (r ,n) ,imm32))))
         (if (/= (logand addr ,(- size 1)) 0)
             (raise :alignment)
             (let* ((v ,data)
                    (ok (and (= (arm-excl-on cpu) 1) (= (arm-excl-addr cpu) addr)
                             (<= ,(- (integer-length size) 1) (arm-excl-size cpu))
                             (= (mem ,(* 8 size) addr) (wrap ,(* 8 size) (arm-excl-value cpu))))))
               (when ok (set-mem ,(* 8 size) addr v))
               (setf (arm-excl-on cpu) 0)
               (set-r ,d (if ok 0 1)))))))

;; LDA, LDAB, LDAH, STL, STLB, STLH ([instrs32] LDA_Op_A ...): MemO, an
;; ordered access, which must be aligned (as MemA); the plain access here
(defmacro lda-op (size tt n)
  `(let ((addr (r ,n)))
     (if (/= (logand addr ,(- size 1)) 0) (raise :alignment) (set-r ,tt (mem ,(* 8 size) addr)))))
(defmacro stl-op (size tt n)
  `(let ((addr (r ,n)))
     (if (/= (logand addr ,(- size 1)) 0)
         (raise :alignment)
         (set-mem ,(* 8 size) addr ,(if (= size 4) `(r ,tt) `(logand (r ,tt) ,(ones (* 8 size))))))))

;; a privileged model without CP15's description (:cp15) has no
;; coprocessor: MRC and MCR to p14 and p15 are UNDEFINED (the arm7tdmi).
;; With :cp15 they reach cp15.lisp's registers
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun no-coprocessors-p (env) (and (a32-has-in env :privileged) (not (a32-has-in env :cp15)))))

;; MRC ([instrs32] MRC_Op_A): CP15's registers at EL0 into Rt (Rt 15, the
;; APSR, is no such register's)
(defmacro mrc-op (cp opc1 crn crm opc2 tt &environment env)
  (cond ((no-coprocessors-p env) '(raise :illegal))
        ((a32-has-in env :cp15)
         `(if (/= ,cp 1)
              (raise :illegal)
              (let ((val (of-model arm-cp15-read cpu (logior (ash ,opc1 12) (ash ,crn 8) (ash ,crm 4) ,opc2))))
                (when (= (arm-exc cpu) 0)
                  (if (= ,tt 15)
                      (set-reg-fields cpsr n (bit-at val 31) z (bit-at val 30) c (bit-at val 29) v (bit-at val 28))
                      (set-r ,tt val))))))
        (t
  `(let ((key (logior (ash ,opc1 12) (ash ,crn 8) (ash ,crm 4) ,opc2)))
     (cond ((or (/= ,cp 1) (= ,tt 15)) (if (= ,tt 15) (raise :unpredictable) (raise :illegal)))
           ((= key #x0D02) (set-r ,tt (reg tpidrurw)))
           ((= key #x0D03) (set-r ,tt (reg tpidruro)))
           (t (feature-case
                (:generic-timer (if (= key #x0E00) (set-r ,tt (model-value :cntfrq)) (raise :illegal)))
                (t (raise :illegal)))))))))

;; what a barrier orders for the other threads, as A64's (a64/sys.lisp): the option's low two bits are the accesses, 2
;; stores before and stores after, 1 loads before and any after since ARMv8 (reserved before it, and a reserved option is
;; SY), else all. ISB after a branch that hangs on a load keeps a later load after it
(defmacro barrier-accesses (option &environment env)
  (when (build-has :threads-host)
    `(case (logand ,option 3)
       ,@(when (a32-has-in env :armv8) '((1 (order-accesses :ll :ls))))
       (2 (order-accesses :ss))
       (t (order-accesses :ll :ls :ss :sl)))))
(defmacro isb-accesses ()
  (when (build-has :threads-host) '(order-accesses :ll)))

;; MCR ([instrs32] MCR_Op_A): Rt into TPIDRURW; the CP15 barriers
(defmacro mcr-op (cp opc1 crn crm opc2 tt &environment env)
  (cond ((no-coprocessors-p env) '(raise :illegal))
        ((a32-has-in env :cp15)
         `(if (/= ,cp 1)
              (raise :illegal)
              (progn
                (of-model arm-cp15-write cpu (logior (ash ,opc1 12) (ash ,crn 8) (ash ,crm 4) ,opc2) (r ,tt))
                ;; a CP15 write can change the vectors, the map, the barriers' order: the block ends
                (end-block))))
        (t
  `(let ((key (logior (ash ,opc1 12) (ash ,crn 8) (ash ,crm 4) ,opc2)))
     (cond ((/= ,cp 1) (raise :illegal))
           ((= key #x0D02) (set-reg tpidrurw (r ,tt)))
           ((= key #x0754) (isb-accesses) (end-block))
           ((or (= key #x07A4) (= key #x07A5)) (barrier-accesses 15))
           (t (raise :illegal)))))))

;; MRRC ([instrs32] MRRC_Op_A): the counter, Rt its low word, Rt2 its high
(defmacro mrrc-op (cp opc1 crm tt t2)
  `(feature-case
     (:generic-timer
      (if (and (= ,cp 1) (= ,crm 14) (<= ,opc1 1))
          (let ((c (a32-counter cpu)))
            (set-r ,tt (logand c #xFFFFFFFF))
            (set-r ,t2 (ash c -32)))
          (raise :illegal)))
     (t (raise :illegal))))

;;; ---- A32 ------------------------------------------------------------------------------
;; the registers 15 are UNPREDICTABLE, and a status register that is the
;; base or a source
(defmacro unless-15 ((&rest regs) &body body)
  `(if (or ,@(mapcar (lambda (x) `(= ,x 15)) regs)) (raise :unpredictable) (progn ,@body)))
(defmacro strex-checks ((d n &rest ts) &body body)
  `(if (or (= ,d 15) (= ,n 15) ,@(mapcar (lambda (x) `(= ,x 15)) ts)
           (= ,d ,n) ,@(mapcar (lambda (x) `(= ,d ,x)) ts))
       (raise :unpredictable)
       (progn ,@body)))

(defa32 ldrex-a1 (unless-15 (rt rn) (ldrex-op 4 rt rn 0)))
(defa32 ldrexb-a1 (unless-15 (rt rn) (ldrex-op 1 rt rn 0)))
(defa32 ldrexh-a1 (unless-15 (rt rn) (ldrex-op 2 rt rn 0)))
;; Rt odd, and Rt2 (Rt + 1) the pc, are UNPREDICTABLE
(defa32 ldrexd-a1 (if (or (= (logand rt 1) 1) (= rt 14) (= rn 15)) (raise :unpredictable) (ldrexd-op rt (+ rt 1) rn)))
(defa32 strex-a1 (strex-checks (rd rn rt) (strex-op 4 rd rn 0 (r rt))))
(defa32 strexb-a1 (strex-checks (rd rn rt) (strex-op 1 rd rn 0 (logand (r rt) #xFF))))
(defa32 strexh-a1 (strex-checks (rd rn rt) (strex-op 2 rd rn 0 (logand (r rt) #xFFFF))))
(defa32 strexd-a1
  (if (or (= (logand rt 1) 1) (= rt 14)) (raise :unpredictable)
      (strex-checks (rd rn rt (+ rt 1)) (strex-op 8 rd rn 0 (logior (ash (r (+ rt 1)) 32) (r rt))))))
(defa32 clrex-a1 (setf (arm-excl-on cpu) 0))

(defa32 lda-a1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (lda-op 4 rt rn)))
(defa32 ldab-a1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (lda-op 1 rt rn)))
(defa32 ldah-a1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (lda-op 2 rt rn)))
(defa32 stl-a1 (:feature :armv8) (:order (:ls :ss) (:sl)) (unless-15 (rt rn) (stl-op 4 rt rn)))
(defa32 stlb-a1 (:feature :armv8) (:order (:ls :ss) (:sl)) (unless-15 (rt rn) (stl-op 1 rt rn)))
(defa32 stlh-a1 (:feature :armv8) (:order (:ls :ss) (:sl)) (unless-15 (rt rn) (stl-op 2 rt rn)))
(defa32 ldaex-a1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (ldrex-op 4 rt rn 0)))
(defa32 ldaexb-a1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (ldrex-op 1 rt rn 0)))
(defa32 ldaexh-a1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (ldrex-op 2 rt rn 0)))
(defa32 ldaexd-a1 (:feature :armv8) (:order () (:ll :ls))
  (if (or (= (logand rt 1) 1) (= rt 14) (= rn 15)) (raise :unpredictable) (ldrexd-op rt (+ rt 1) rn)))
(defa32 stlex-a1 (:feature :armv8) (:order (:ls :ss) (:sl)) (strex-checks (rd rn rt) (strex-op 4 rd rn 0 (r rt))))
(defa32 stlexb-a1 (:feature :armv8) (:order (:ls :ss) (:sl)) (strex-checks (rd rn rt) (strex-op 1 rd rn 0 (logand (r rt) #xFF))))
(defa32 stlexh-a1 (:feature :armv8) (:order (:ls :ss) (:sl)) (strex-checks (rd rn rt) (strex-op 2 rd rn 0 (logand (r rt) #xFFFF))))
(defa32 stlexd-a1 (:feature :armv8) (:order (:ls :ss) (:sl))
  (if (or (= (logand rt 1) 1) (= rt 14)) (raise :unpredictable)
      (strex-checks (rd rn rt (+ rt 1)) (strex-op 8 rd rn 0 (logior (ash (r (+ rt 1)) 32) (r rt))))))

;; DMB, DSB, ISB ([instrs32] DMB_Op_A ...)
(defa32 dmb-a1 (barrier-accesses option-name))
(defa32 dsb-a1 (barrier-accesses option-name))
(defa32 isb-a1 (isb-accesses) (end-block))

(defa32 mrc-a1 (mrc-op coproc opc1 crn crm opc2 rt))
(defa32 mcr-a1 (if (= rt 15) (raise :unpredictable) (mcr-op coproc opc1 crn crm opc2 rt)))
(defa32 mrrc-a1 (if (or (= rt 15) (= rt2 15) (= rt rt2)) (raise :unpredictable) (mrrc-op coproc opc1 crm rt rt2)))
(defa32 mcrr-a1 (if (or (= rt 15) (= rt2 15)) (raise :unpredictable) (raise :illegal)))

;;; ---- T32 ------------------------------------------------------------------------------
;; T32's exclusives: Rt and Rn 13 are allowed since ARMv8 (as the Sail)
(deft32 ldrex-t1 (unless-15 (rt rn) (ldrex-op 4 rt rn (ash imm8 2))))
(deft32 ldrexb-t1 (unless-15 (rt rn) (ldrex-op 1 rt rn 0)))
(deft32 ldrexh-t1 (unless-15 (rt rn) (ldrex-op 2 rt rn 0)))
(deft32 ldrexd-t1 (if (or (= rt 15) (= rt2 15) (= rt rt2) (= rn 15)) (raise :unpredictable) (ldrexd-op rt rt2 rn)))
(deft32 strex-t1 (strex-checks (rd rn rt) (strex-op 4 rd rn (ash imm8 2) (r rt))))
(deft32 strexb-t1 (strex-checks (rd rn rt) (strex-op 1 rd rn 0 (logand (r rt) #xFF))))
(deft32 strexh-t1 (strex-checks (rd rn rt) (strex-op 2 rd rn 0 (logand (r rt) #xFFFF))))
(deft32 strexd-t1 (strex-checks (rd rn rt rt2) (strex-op 8 rd rn 0 (logior (ash (r rt2) 32) (r rt)))))
(deft32 clrex-t1 (setf (arm-excl-on cpu) 0))

(deft32 lda-t1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (lda-op 4 rt rn)))
(deft32 ldab-t1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (lda-op 1 rt rn)))
(deft32 ldah-t1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (lda-op 2 rt rn)))
(deft32 stl-t1 (:feature :armv8) (:order (:ls :ss) (:sl)) (unless-15 (rt rn) (stl-op 4 rt rn)))
(deft32 stlb-t1 (:feature :armv8) (:order (:ls :ss) (:sl)) (unless-15 (rt rn) (stl-op 1 rt rn)))
(deft32 stlh-t1 (:feature :armv8) (:order (:ls :ss) (:sl)) (unless-15 (rt rn) (stl-op 2 rt rn)))
(deft32 ldaex-t1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (ldrex-op 4 rt rn 0)))
(deft32 ldaexb-t1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (ldrex-op 1 rt rn 0)))
(deft32 ldaexh-t1 (:feature :armv8) (:order () (:ll :ls)) (unless-15 (rt rn) (ldrex-op 2 rt rn 0)))
(deft32 ldaexd-t1 (:feature :armv8) (:order () (:ll :ls))
  (if (or (= rt 15) (= rt2 15) (= rt rt2) (= rn 15)) (raise :unpredictable) (ldrexd-op rt rt2 rn)))
(deft32 stlex-t1 (:feature :armv8) (:order (:ls :ss) (:sl)) (strex-checks (rd rn rt) (strex-op 4 rd rn 0 (r rt))))
(deft32 stlexb-t1 (:feature :armv8) (:order (:ls :ss) (:sl)) (strex-checks (rd rn rt) (strex-op 1 rd rn 0 (logand (r rt) #xFF))))
(deft32 stlexh-t1 (:feature :armv8) (:order (:ls :ss) (:sl)) (strex-checks (rd rn rt) (strex-op 2 rd rn 0 (logand (r rt) #xFFFF))))
(deft32 stlexd-t1 (:feature :armv8) (:order (:ls :ss) (:sl))
  (strex-checks (rd rn rt rt2) (strex-op 8 rd rn 0 (logior (ash (r rt2) 32) (r rt)))))

(deft32 dmb-t1 (barrier-accesses option-name))
(deft32 dsb-t1 (barrier-accesses option-name))
(deft32 isb-t1 (isb-accesses) (end-block))

(deft32 mrc-t1 (mrc-op coproc opc1 crn crm opc2 rt))
(deft32 mcr-t1 (if (= rt 15) (raise :unpredictable) (mcr-op coproc opc1 crn crm opc2 rt)))
(deft32 mrrc-t1 (if (or (= rt 15) (= rt2 15) (= rt rt2)) (raise :unpredictable) (mrrc-op coproc opc1 crm rt rt2)))
(deft32 mcrr-t1 (if (or (= rt 15) (= rt2 15)) (raise :unpredictable) (raise :illegal)))
