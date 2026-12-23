;;;; ctl370.lisp - the S/370 control instructions: PSW, keys, translation, prefix, clocks, CPU signals, EXECUTE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The System/370's forms ([S370POP] chapter 10, "Control Instructions", and
;;;; chapter 7 for TEST AND SET, MONITOR CALL, STORE CLOCK and EXECUTE). Those that
;;;; S/370-XA and later changed (their PSW, their 4K keys, their I/O) are kept to
;;;; the S/360 and S/370 models with :until; the later forms are not written yet
;;;; (refused when met, as before). Keys, translation and prefixing are dat.lisp's,
;;;; the PSW and the interruptions psw.lisp's.
;;;;
;;;; This model is one CPU (no multiprocessing facility beyond its own address for
;;;; SIGNAL PROCESSOR), without dual-address space, extended real addressing, the
;;;; storage-key 4K-byte-block facility or a TLB.

(in-package :isa.s390)

(defmacro align-or-spec (a mask)
  `(unless (= (logand ,a ,mask) 0) (raise :specification)))

;;; ---- the PSW ---------------------------------------------------------------------------------

(defs390 lpsw (:since :s360) (:until :s370) (:doc "Load PSW ([S370POP] 10-20)")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 7)
    (let ((v (mem 64 a)))
      ;; an EC-mode PSW with ones in its unassigned bits is refused before it is loaded; the manual
      ;; loads it and recognises the exception early in the next instruction (6-9), with ILC 0 and
      ;; that PSW as the old one. Not described yet: here the LPSW is suppressed instead.
      (unless (s370-psw-valid-p v) (raise :specification))
      (s370-set-psw cpu v))))

(defs390 ssm (:since :s360) (:until :s370) (:doc "Set System Mask ([S370POP] 10-46)")
  (privileged)
  ;; CR0 bit 1, the SSM-suppression control, makes SSM a special-operation exception
  (when (= (cr32-bit 0 1) 1) (raise :special-operation))
  (let ((m (mem 8 (ea-bd b1 d1))))
    ;; in the EC mode bits 0 and 2-4 of the mask must be zero
    (when (and (s370-ec-p cpu) (/= (logand m #xB8) 0)) (raise :specification))
    (setf (s390-psw-hi cpu) (logior (logand (s390-psw-hi cpu) #x00FFFFFFFFFFFFFF) (ash m 56)))))

(defs390 stnsm (:since :s370) (:until :s370) (:doc "Store Then AND System Mask ([S370POP] 10-50)")
  (privileged)
  (let ((m (bit-field (s390-psw-hi cpu) 56 8)))
    (set-mem 8 (ea-bd b1 d1) m)
    (setf (s390-psw-hi cpu) (logior (logand (s390-psw-hi cpu) #x00FFFFFFFFFFFFFF) (ash (logand m i2) 56)))))

(defs390 stosm (:since :s370) (:until :s370) (:doc "Store Then OR System Mask ([S370POP] 10-50)")
  (privileged)
  (let* ((m (bit-field (s390-psw-hi cpu) 56 8)) (n (logior m i2)))
    (set-mem 8 (ea-bd b1 d1) m)
    (when (and (s370-ec-p cpu) (/= (logand n #xB8) 0)) (raise :specification))
    (setf (s390-psw-hi cpu) (logior (logand (s390-psw-hi cpu) #x00FFFFFFFFFFFFFF) (ash n 56)))))

(defs390 spka (:since :s370) (:until :s370) (:doc "Set PSW Key From Address ([S370POP] 10-41)")
  (let ((k (bit-field (ea-bd b1 d1) 4 4)))
    ;; in the problem state the key's bit in the PSW-key mask (CR3 bits 0-15) must be one
    (when (and (= (psw-bit 15) 1) (= (bit-at (aref (s390-cr cpu) 3) (- 31 k)) 0)) (raise :privileged))
    (setf (s390-psw-hi cpu) (logior (logand (s390-psw-hi cpu) (lognot (ash 15 52))) (ash k 52)))))

(defs390 ipk (:since :s370) (:until :s370) (:doc "Insert PSW Key ([S370POP] 10-8)")
  ;; in the problem state it needs the extraction authority, CR0 bit 4 (5-17)
  (when (and (= (psw-bit 15) 1) (= (cr32-bit 0 4) 0)) (raise :privileged))
  (set-g32 2 (logior (logand (g32 2) #xFFFFFF00) (ash (s370-psw-key cpu) 4))))

;;; ---- storage keys ([S370POP] 3-5, 10-8, 10-36, 10-45) ----------------------------------------

(defmacro key-block (r)
  "the index of the 2K block whose key general register R's bits 8-20 name (a real address), after
   the specification check of bits 28-31 and the addressing check"
  (let ((v (gensym "V")) (aa (gensym "AA")))
    `(let ((,v (g32 ,r)))
       (unless (= (logand ,v 15) 0) (raise :specification))
       (let ((,aa (s370-absolute cpu (logand ,v #x00FFF800))))
         (unless (s370-in-storage-p cpu ,aa) (raise :address-error))
         (logand (ash ,aa -11) 8191)))))

(defs390 ssk (:since :s360) (:until :s370) (:doc "Set Storage Key ([S370POP] 10-45)")
  (privileged)
  ;; the seven-bit key from bits 24-30 of R1: ACC, F, R, C
  (setf (aref (s390-keys cpu) (key-block r2)) (logand (g32 r1) #xFE)))

(defs390 isk (:since :s360) (:until :s370) (:doc "Insert Storage Key ([S370POP] 10-8)")
  (privileged)
  (let ((k (aref (s390-keys cpu) (key-block r2))))
    ;; the EC mode inserts the seven bits in 24-30, bit 31 zero; the BC mode bits 0-4 of the key
    ;; (ACC and F) in 24-28, bits 29-31 zero
    (set-g32 r1 (logior (logand (g32 r1) #xFFFFFF00) (logand k (if (s370-ec-p cpu) #xFE #xF8))))))

(defs390 rrb (:since :s370) (:until :s370) (:doc "Reset Reference Bit ([S370POP] 10-36)")
  (privileged)
  (let ((aa (s370-absolute cpu (logand (ea-bd b1 d1) #x00FFF800))))
    (unless (s370-in-storage-p cpu aa) (raise :address-error))
    (let* ((i (logand (ash aa -11) 8191)) (k (aref (s390-keys cpu) i)))
      ;; CC: 0 R and C zero, 1 R zero C one, 2 R one C zero, 3 both one
      (set-cc (logand (ash k -1) 3))
      (setf (aref (s390-keys cpu) i) (logand k (lognot +key-r+))))))

(defs390 tprot (:since :s370) (:until :s370) (:doc "Test Protection ([S370POP] 10-52)")
  (privileged)
  (let* ((la (logand (ea-bd b1 d1) #xFFFFFF))
         (key (bit-field (ea-bd b2 d2) 4 4))
         (ra la))
    (when (s370-dat-p cpu)
      (let* ((w (s370-walk cpu la)) (code (ash w -32)))
        (cond ((= code +walk-spec+) (raise :translation-spec))
              ((= code +walk-addressing+) (raise :address-error))
              ((/= code +walk-ok+) (set-cc 3) (return-from s390-sem 0)))
        (setq ra (logand w #xFFFFFF))))
    (let ((aa (s370-absolute cpu ra)))
      (unless (s370-in-storage-p cpu aa) (raise :address-error))
      (let* ((k (aref (s390-keys cpu) (logand (ash aa -11) 8191)))
             (match (or (= key 0) (= key (ash k -4))))
             (store (and match (not (and (< la 512) (= (cr32-bit 0 3) 1)))))
             (fetch (or match (= (logand k +key-f+) 0))))
        (set-cc (cond (store 0) (fetch 1) (t 2)))))))

;;; ---- translation ([S370POP] 10-21, 10-36) ----------------------------------------------------

(defs390 lra (:since :s370) (:until :s370) (:doc "Load Real Address ([S370POP] 10-21)")
  (privileged)
  (let* ((w (s370-walk cpu (logand (ea-xbd x2 b1 d1) #xFFFFFF)))
         (code (ash w -32))
         (a (logand w #xFFFFFFFF)))
    (cond ((= code +walk-spec+) (raise :translation-spec))
          ((= code +walk-addressing+) (raise :address-error))
          (t (set-g32 r1 a)
             (set-cc (cond ((= code +walk-ok+) 0)
                           ((= code +walk-seg-invalid+) 1)
                           ((= code +walk-page-invalid+) 2)
                           (t 3)))))))

(defs390 ptlb (:since :s370) (:until :s370) (:doc "Purge TLB ([S370POP] 10-36): this model has no TLB")
  (privileged))

;;; ---- the prefix ([S370POP] 10-40, 10-49) -----------------------------------------------------

(defs390 spx (:since :s370) (:until :s370) (:doc "Set Prefix")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 3)
    (let ((p (logand (mem 32 a) #x00FFF000)))
      (unless (s370-in-storage-p cpu p) (raise :address-error))
      (setf (s390-px cpu) p))))

(defs390 stpx (:since :s370) (:until :s370) (:doc "Store Prefix")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 3)
    (set-mem 32 a (s390-px cpu))))

;;; ---- the CPU's identity and signals ([S370POP] 10-46 to 10-48) ------------------------------

(defs390 stidp (:since :s370) (:until :s370) (:doc "Store CPU ID")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 7)
    (set-mem 64 a (s390-cpuid cpu))))

(defs390 stap (:since :s370) (:until :s370) (:doc "Store CPU Address")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 1)
    (set-mem 16 a (s390-cpuad cpu))))

(defs390 sigp (:since :s370) (:until :s370) (:doc "Signal Processor")
  (privileged)
  ;; one CPU: any other address is not operational (CC 3, 10-46). To itself ([S370POP] 4-38 to 4-42): sense (1),
  ;; external call (2) and emergency signal (3), an external interruption each; start (4), which has no effect on a
  ;; CPU that operates; an order that is not assigned, or whose function this CPU has not, is invalid (status bit
  ;; 30). The orders that stop, restart or reset a CPU (5 to 9) are not described. The status is stored, with CC 1, only when it is not zero
  (let* ((order (logand (ea-bd b1 d1) #xFF)) (p (s390-extpend cpu)) (status 0))
    (declare (type (unsigned-byte 8) order p) (type (unsigned-byte 32) status))
    (cond ((/= (logand (g32 r2) #xFFFF) (s390-cpuad cpu)) (set-cc 3))
          ((and (>= order 5) (<= order 9)) (refuse +refused-undescribed+))
          (t
           (cond ((or (= order 1) (= order 2))
                  (when (/= (logand p +extpend-call+) 0) (setq status #x80)))      ; bit 24: an external call pending
                 ((and (/= order 3) (/= order 4)) (setq status 2)))
           (cond ((/= status 0) (set-g32 r1 status) (set-cc 1))
                 (t
                  (when (= order 2) (setf (s390-extpend cpu) (logior p +extpend-call+)))
                  (when (= order 3) (setf (s390-extpend cpu) (logior p +extpend-emergency+)))
                  (set-cc 0)))))))

;;; ---- the clocks ([S370POP] 4-21 to 4-29, 7-35, 10-39, 10-40, 10-47, 10-49) ----------------

(defs390 stck (:since :s370) (:until :s370) (:doc "Store Clock: the TOD clock is set and running, CC 0")
  (set-mem 64 (ea-bd b1 d1) (s390-tod cpu))
  (set-cc 0))

(defs390 sck (:since :s370) (:until :s370) (:doc "Set Clock: the TOD-clock sync control is not installed, CC 0")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 7)
    (setf (s390-tod cpu) (mem 64 a))
    (set-cc 0)))

(defs390 sckc (:since :s370) (:until :s370) (:doc "Set Clock Comparator")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 7)
    (setf (s390-ckc cpu) (mem 64 a))))

(defs390 stckc (:since :s370) (:until :s370) (:doc "Store Clock Comparator")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 7)
    (set-mem 64 a (s390-ckc cpu))))

(defs390 spt (:since :s370) (:until :s370) (:doc "Set CPU Timer")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 7)
    (setf (s390-cpt cpu) (mem 64 a))))

(defs390 stpt (:since :s370) (:until :s370) (:doc "Store CPU Timer")
  (privileged)
  (let ((a (ea-bd b1 d1)))
    (align-or-spec a 7)
    (set-mem 64 a (s390-cpt cpu))))

;;; ---- general instructions of chapter 7 that the I/O and control code uses ------------------

(defs390 ts (:since :s360) (:doc "Test and Set ([S370POP] 7-38)")
  (let* ((a (ea-bd b1 d1)) (v (mem 8 a)))
    (set-cc (bit-at v 7))
    (set-mem 8 a #xFF)))

(defs390 mc (:since :s370) (:until :s370) (:doc "Monitor Call ([S370POP] 7-23)")
  (unless (= (logand i2 #xF0) 0) (raise :specification))
  (let ((class (logand i2 15)))
    ;; the class's mask is CR8 bit 16 + class; when one, a monitor event: the class at real 149,
    ;; the monitor code (the operand address) at real 156
    (when (= (bit-at (aref (s390-cr cpu) 8) (- 15 class)) 1)
      (s370-real-write cpu 148 16 class)
      (s370-real-write cpu 156 32 (logand (ea-bd b1 d1) #xFFFFFF))
      (raise :monitor))))

(defs390 diag (:since :s370) (:until :s370) (:doc "Diagnose ([S370POP] 10-5)")
  ;; its functions are the model's; this model has none, and refuses each as a specification
  ;; exception, as a model without the function does
  (privileged)
  (raise :specification))

;;; ---- EXECUTE ([S370POP] 7-19) -----------------------------------------------------------------

(defmacro s390-ex-target (insn len &environment env)
  "run instruction INSN of LEN bytes (2, 4, 6) with the executor of the model whose body this is"
  (let* ((isa (symbol-name (core::isa-in-scope env '(ex))))
         (m (intern (subseq isa 0 (position #\- isa :from-end t)) :keyword)))
    `(,(s390-sym m 'execute-any) cpu ,insn ,len)))

(defs390 ex (:since :s360) (:doc "Execute")
  (let ((a (ea-xbd x2 b1 d1)))
    (align-or-spec a 1)
    (let* ((hw0 (mem 16 a)) (top2 (bit-field hw0 14 2)))
      ;; the target's second byte ORed with bits 24-31 of R1 (not with R0)
      (when (/= r1 0)
        (setq hw0 (logior hw0 (logand (g32 r1) #xFF))))
      (when (= (bit-field hw0 8 8) #x44) (raise :execute))
      (cond ((= top2 0) (s390-ex-target hw0 2))
            ((< top2 3)
             (s390-ex-target (logior (ash hw0 16) (mem 16 (wrap 64 (+ a 2)))) 4))
            (t
             (s390-ex-target (logior (ash hw0 32) (ash (mem 16 (wrap 64 (+ a 2))) 16)
                                     (mem 16 (wrap 64 (+ a 4))))
                             6))))))
