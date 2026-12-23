;;;; priv.lisp - AArch32's privileged instructions: LDM and STM of the User bank, LDM's exception return, SRS, RFE, CPS, SETEND (A32, T32, T16).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The instructions a privileged mode runs (mode.lisp), on a model with
;;;; :privileged; the Sail's roots leave them out (docs/a32-from-sail.md,
;;;; "The source"), so their encodings are here, from [ARMARM7] (A8.8.59
;;;; LDM (exception return), A8.8.60 LDM (User registers), A8.8.200 STM
;;;; (User registers), B9.3.13 RFE, B9.3.16 SRS, B9.3.2 CPS, A8.8.161
;;;; SETEND) and [ARMARM5] (A4.1.21-A4.1.23, A4.1.98 ...). In User and System
;;;; modes, which have no SPSR, LDM's exception return, the ^ forms and SRS
;;;; are UNPREDICTABLE (:unpredictable), as RFE is in User mode; CPS does
;;;; nothing in User mode. On the arm926ej STM with ^ works in System mode
;;;; (its file, :user-store-in-sys).
;;;; MRS and MSR of the CPSR and the SPSR are sys.lisp's, the exception
;;;; return of MOVS and SUBS pc int.lisp's (DP-WRITE) and thumb-int.lisp's
;;;; (SUB-I-T5).
;;;;
;;;; SETEND BE, and an MSR that sets CPSR.E, are refused (:unpredictable,
;;;; the machine says so): big-endian data has no form here (DEFMEM's
;;;; order is a constant of the build). SETEND LE does nothing.

(in-package :isa.a32)

(defa32enc ldm-e-a1 "cond:4 100 p:1 u:1 1 w:1 1 rn:4 1 register_list:15" :set a32 :sail nil)
(defa32enc ldm-u-a1 "cond:4 100 p:1 u:1 1 w:1 1 rn:4 0 register_list:15" :set a32 :sail nil)
(defa32enc stm-u-a1 "cond:4 100 p:1 u:1 1 w:1 0 rn:4 register_list:16" :set a32 :sail nil)
(defa32enc srs-a1 "1111100 p:1 u:1 1 w:1 0 110100000101000 mode:5" :set a32 :sail nil)
(defa32enc rfe-a1 "1111100 p:1 u:1 0 w:1 1 rn:4 0000101000000000" :set a32 :sail nil)
(defa32enc cps-a1 "111100010000 imod:2 m:1 0 0000000 a:1 i:1 f:1 0 mode:5" :set a32 :sail nil)
(defa32enc setend-a1 "1111000100000001000000 e:1 000000000" :set a32 :sail nil)
(defa32enc cps-t1 "10110110011 im:1 0 a:1 i:1 f:1" :set t16 :sail nil)
(defa32enc cps-t2-m "111100111010111110000001 a:1 i:1 f:1 mode:5" :set t32 :sail nil)
(defa32enc cps-t2-i "1111001110101111100001 e:1 m:1 a:1 i:1 f:1 mode:5" :set t32 :sail nil)
(defa32enc srs-t1 "1110100000 w:1 0110111000000000 mode:5" :set t32 :sail nil)
(defa32enc srs-t2 "1110100110 w:1 0110111000000000 mode:5" :set t32 :sail nil)
(defa32enc rfe-t1 "1110100000 w:1 1 rn:4 1100000000000000" :set t32 :sail nil)
(defa32enc rfe-t2 "1110100110 w:1 1 rn:4 1100000000000000" :set t32 :sail nil)
(defa32enc setend-t1 "101101100101 e:1 000" :set t16 :sail nil)
;; TST, TEQ, CMP, CMN with Rd 1111, their ARMv2 and ARMv3 P forms (op: 00 TST, 01 TEQ, 10 CMP, 11 CMN)
(defa32enc testp-i-a1 "cond:4 00110 op:2 1 rn:4 1111 imm12:12" :set a32 :sail nil)
(defa32enc testp-r-a1 "cond:4 00010 op:2 1 rn:4 1111 imm5:5 stype:2 0 rm:4" :set a32 :sail nil)
(defa32enc testp-rr-a1 "cond:4 00010 op:2 1 rn:4 1111 rs:4 0 stype:2 1 rm:4" :set a32 :sail nil)

;; P:U, the addressing mode of a list: 00 DA, 01 IA, 10 DB, 11 IB
(defmacro pu-mode-case (p u count base &rest forms)
  "FORMS with START and WBACK bound to the list's first address and Rn's write-back
   value for each of the four modes"
  `(let ((start (cond ((and (= ,p 0) (= ,u 0)) (list-start ,base ,count :da))
                      ((= ,p 0) (list-start ,base ,count :ia))
                      ((= ,u 0) (list-start ,base ,count :db))
                      (t (list-start ,base ,count :ib))))
         (wback (if (= ,u 1) (list-wback ,base ,count :ia) (list-wback ,base ,count :da))))
     ,@forms))

;; (each-listed (k list addr) form): FORM for each register K (0-14, a
;; constant in it) of LIST, lowest first, ADDR advanced a word after each
(defmacro each-listed ((k list addr) form)
  `(progn ,@(loop for n below 15
                  collect `(when (= (bit-at ,list ,n) 1)
                             ,(sublis (list (cons k n)) form)
                             (setq ,addr (wrap 32 (+ ,addr 4)))))))

(defmacro in-user-or-system () `(= (arm-bank-of (reg cpsr)) 0))
;; where STM with ^ is refused: User and System modes, or User mode alone (a model with :user-store-in-sys)
(defmacro no-user-store (&environment env)
  (if (a32-has-in env :user-store-in-sys) `(= (logand (reg cpsr) 31) +mode-usr+) `(in-user-or-system)))

;;; ---- LDM and STM of the User bank, LDM's exception return ([ARMARM5] A4.1.21-22, A4.1.98) ----
;; LDM (exception return): the list's registers of the current mode, the
;; write-back, then the pc with CPSR := SPSR
(defa32 ldm-e-a1 (:feature :privileged)
  (if (or (= rn 15) (and (= w 1) (= (bit-at register_list rn) 1)) (in-user-or-system))
      (raise :unpredictable)
      (let* ((base (r rn)) (count (+ 1 (popcnt 15 register_list))))
        (pu-mode-case p u count base
          (with-list-address (addr start)
            (each-listed (k register_list addr) (set-r k (mem 32 addr)))
            (when (= w 1) (set-r rn wback))
            (exception-return-to (mem 32 addr)))))))

;; LDM and STM (User registers) with write-back. [ARMARM5] A4.1.22 and
;; A4.1.98 make W 1 UNPREDICTABLE, and so does ARMv6 and later (the arm11
;; raises :unpredictable). The ARM7TDMI and the ARM946E-S (the models
;; without :armv6) transfer the User bank's registers and write the new
;; base into the CURRENT mode's Rn, after the transfer, as any LDM and
;; STM: [SCARLETNX]'s src/nds/cpu/cpu.c (block_transfer) and melonDS do so
;; *(unverified against a TRM)*; the DS SDK's context save (STMIB r0!,
;; {r2-r14}^) depends on it. An LDM ^ that loads its (unbanked) base
;; keeps the rule of an LDM (LEGACY-LDM-WBACK-P); an STM ^ stores the
;; base's value before the write-back.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun user-wback-p (env) (and (a32-has-in env :privileged) (not (a32-has-in env :armv6)))))
;; W 1 UNPREDICTABLE (ARMv6), or the write-back of the current mode's Rn
(defmacro user-w-unpredictable (&environment env) (if (user-wback-p env) nil '(= w 1)))
(defmacro user-ldm-wback (&environment env)
  (and (user-wback-p env) '(when (and (= w 1) (legacy-ldm-wback-p register_list rn)) (set-r rn wback))))
(defmacro user-stm-wback (&environment env) (and (user-wback-p env) '(when (= w 1) (set-r rn wback))))

;; LDM (User registers): R0-R14 of User mode
(defa32 ldm-u-a1 (:feature :privileged)
  (if (or (user-w-unpredictable) (= rn 15) (= register_list 0) (in-user-or-system))
      (raise :unpredictable)
      (let* ((base (r rn)) (count (popcnt 15 register_list)))
        (pu-mode-case p u count base
          (with-list-address (addr start)
            (each-listed (k register_list addr) (arm-set-user-r cpu k (mem 32 addr)))
            (user-ldm-wback))))))

;; STM (User registers): R0-R14 of User mode, and the pc
(defa32 stm-u-a1 (:feature :privileged)
  (if (or (user-w-unpredictable) (= rn 15) (= register_list 0) (no-user-store))
      (raise :unpredictable)
      (let* ((base (r rn)) (count (popcnt 16 register_list)))
        (pu-mode-case p u count base
          (with-list-address (addr start)
            (each-listed (k register_list addr) (set-mem 32 addr (arm-user-r cpu k)))
            (when (= (bit-at register_list 15) 1) (set-mem 32 addr (pc-store-value)))
            (user-stm-wback))))))

;;; ---- SRS, RFE (ARMv6: [ARMARM7] B9.3.16, B9.3.13) ----------------------------------------------
;; SRS: LR and SPSR of the current mode to the stack of MODE (its R13; System's is User mode's), two words.
;; An interrupt handler that runs in System mode begins so and ends with an RFE there ([FASTBOOT3DS]
;; source/arm11/hardware/exception.s, on a console)
(defmacro srs-op (p u w mode)
  `(if (or (in-user-or-system) (and (= (arm-bank-of ,mode) 0) (/= ,mode +mode-sys+)))
       (raise :unpredictable)
       (let ((base (arm-mode-r13 cpu ,mode)))
         (pu-mode-case ,p ,u 2 base
           (set-mem 32 start (r 14))
           (set-mem 32 (wrap 32 (+ start 4)) (arm-spsr-of cpu))
           (when (= ,w 1) (arm-set-mode-r13 cpu ,mode wback))))))
(defa32 srs-a1 (:feature :privileged :armv6) (srs-op p u w mode))
(deft32 srs-t1 (:feature :privileged :thumb2) (srs-op 1 0 w mode))
(deft32 srs-t2 (:feature :privileged :thumb2) (srs-op 0 1 w mode))

;; RFE: the pc and the CPSR from two words at Rn; Rn's write-back first (it is the current mode's)
(defmacro rfe-op (p u w rn)
  `(if (or (= ,rn 15) (= (logand (reg cpsr) 31) +mode-usr+)) ; UNPREDICTABLE in User mode, not in System mode
       (raise :unpredictable)
       (let ((base (r ,rn)))
         (pu-mode-case ,p ,u 2 base
           (let ((new-pc (mem 32 start)) (new-cpsr (mem 32 (wrap 32 (+ start 4)))))
             (when (= ,w 1) (set-r ,rn wback))
             (arm-write-cpsr cpu new-cpsr)
             (branch-to (logand new-pc (if (= (reg-field cpsr thumb) 1) #xFFFFFFFE #xFFFFFFFC))))))))
(defa32 rfe-a1 (:feature :privileged :armv6) (rfe-op p u w rn))
(deft32 rfe-t1 (:feature :privileged :thumb2) (rfe-op 1 0 w rn))
(deft32 rfe-t2 (:feature :privileged :thumb2) (rfe-op 0 1 w rn))

;;; ---- CPS, SETEND (ARMv6) ---------------------------------------------------------------------
;; CPS: IMOD 10 clears the A, I, F bits chosen, 11 sets them; M changes the
;; mode; nothing in User mode. IMOD 01, a mode without M, flags without an
;; IMOD and an empty change are UNPREDICTABLE
(defmacro cps-op (enable disable chg-mode a i f mode)
  `(unless (= (logand (reg cpsr) 31) +mode-usr+)
     (let* ((bits (logior (ash ,a 8) (ash ,i 7) (ash ,f 6)))
            (c (cond (,disable (logior (reg cpsr) bits))
                     (,enable (logand (reg cpsr) (logxor bits #xFFFFFFFF)))
                     (t (reg cpsr)))))
       (if ,chg-mode
           (arm-write-cpsr cpu (logior (logand c #xFFFFFFE0) ,mode))
           (set-reg cpsr c)))))
(defa32 cps-a1 (:feature :privileged :armv6)
  (if (or (= imod 1) (and (= imod 0) (= m 0)) (and (= m 0) (/= mode 0))
          (and (< imod 2) (/= (logior a i f) 0)))
      (raise :unpredictable)
      (cps-op (= imod 2) (= imod 3) (= m 1) a i f mode)))
(deft16 cps-t1 (:feature :privileged :armv6)
  (if (= (logior a i f) 0)
      (raise :unpredictable)
      (cps-op (= im 0) (= im 1) nil a i f 0)))
(deft32 cps-t2-m (:feature :privileged :thumb2)
  (if (/= (logior a i f) 0)
      (raise :unpredictable)
      (cps-op nil nil t 0 0 0 mode)))
(deft32 cps-t2-i (:feature :privileged :thumb2)
  (if (or (and (= m 0) (/= mode 0)) (= (logior a i f) 0))
      (raise :unpredictable)
      (cps-op (= e 0) (= e 1) (= m 1) a i f mode)))

;; SETEND: LE does nothing; BE refused (the header)
(defa32 setend-a1 (:feature :privileged :armv6) (when (= e 1) (raise :unpredictable)))
(deft16 setend-t1 (:feature :privileged :armv6) (when (= e 1) (raise :unpredictable)))

;;; ---- TST, TEQ, CMP, CMN with Rd 15 (the ARM7TDMI, :psr-tests) --------------------------------
;; The encodings whose Rd field the Arm ARM wants 0000 ([ARMARM5] A4.1.15, A4.1.16, A4.1.116, A4.1.117:
;; SBZ) were the P forms of ARMv2 and ARMv3, which wrote the PSR. With Rd 1111 the ARM7TDMI sets the flags
;; as the instruction does, then restores the CPSR from the mode's SPSR, as an exception return does; it
;; writes neither a result nor the pc: the next instruction runs. In User and System modes, which have no
;; SPSR, the flags stay set and the mode stays ([SCARLETNX-AGB] cpu.c, as mGBA has it; *(unverified)*
;; from GBATEK's "ARM Opcodes: Data Processing"; [GBATESTS] arm/data_processing.asm tests 234 and 235
;; check it on the console). The other models leave these words undefined.
(defmacro testp-op (a b c)
  `(progn
     (case op
       (0 (logic-op :tst 0 ,a ,b ,c nil))
       (1 (logic-op :teq 0 ,a ,b ,c nil))
       (2 (arith-op :cmp 0 ,a ,b nil))
       (t (arith-op :cmn 0 ,a ,b nil)))
     (unless (in-user-or-system) (arm-exception-return cpu))))
(defa32 testp-i-a1 (:feature :privileged :psr-tests) (testp-op (r rn) (imm-a32) (imm-a32-c)))
(defa32 testp-r-a1 (:feature :privileged :psr-tests) (testp-op (r rn) (shifted-imm rm) (shifted-imm-c rm)))
(defa32 testp-rr-a1 (:feature :privileged :psr-tests)
  (unless-pc (rs) (testp-op (r-rsr rn) (shifted-reg rm rs) (shifted-reg-c rm rs))))
