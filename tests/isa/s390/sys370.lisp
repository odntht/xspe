;;;; sys370.lisp - the S/370 system architecture: keys, the PSW, interruptions, DAT, control and I/O instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The ISA's own memory (no machine bus): the instructions' accesses are flat,
;;;; and the translation, key protection and interruptions are called directly.
;;;; Each expected value is worked from [S370POP] (the page in the comment).

(in-package :isa.s390)

(defun s3-check (label got want)
  (unless (equal got want)
    (error "FAIL ~A: got ~X want ~X" label got want)))

(defun s3-run (cpu forms &key (org #x1000) (steps 100))
  (s390-write-code org (s390-assemble forms org))
  (s370-start cpu org)
  (s370-run cpu steps))

(defun s3-cpu ()
  (let ((cpu (make-s390)))
    (dotimes (a #x200) (s390-store 64 (* a 8) 0))
    (setf (aref (s390-g cpu) 12) #x3000)            ; the base of the operands at 3000 and up
    cpu))

;; ---- SSK, ISK, RRB (10-45, 10-8, 10-36) ----
(let ((cpu (s3-cpu)))
  (setf (aref (s390-g cpu) 1) #x5E            ; key 5, F, R, C
        (aref (s390-g cpu) 2) #x00002000)     ; the 2K block 4
  (s3-run cpu '((ssk :r1 1 :r2 2) (isk :r1 3 :r2 2) (svc :i2 0)))
  (s3-check 'ssk (aref (s390-keys cpu) 4) #x5E)
  (s3-check 'isk-bc (logand (aref (s390-g cpu) 3) #xFF) #x58)    ; BC: ACC and F only
  (setf (s390-psw-hi cpu) (ash 1 51))                            ; the EC mode
  (s3-run cpu '((isk :r1 3 :r2 2) (rrb :b1 2 :d1 0) (isk :r1 4 :r2 2) (svc :i2 0)))
  (s3-check 'isk-ec (logand (aref (s390-g cpu) 3) #xFF) #x5E)
  (s3-check 'rrb-cc (s390-cc cpu) 3)
  (s3-check 'rrb-reset (logand (aref (s390-g cpu) 4) #xFF) #x5A))

;; SSK with bits 28-31 of R2 not zero: specification (10-45)
(let ((cpu (s3-cpu)))
  (setf (aref (s390-g cpu) 2) #x00002001)
  (s3-run cpu '((ssk :r1 1 :r2 2)))
  (s3-check 'ssk-spec (s390-exc cpu) +exc-specification+))

;; ---- the problem state refuses a privileged instruction (6-17) ----
(let ((cpu (s3-cpu)))
  (setf (s390-psw-hi cpu) (ash 1 48))                            ; P, bit 15
  (s3-run cpu '((ssk :r1 1 :r2 2)))
  (s3-check 'privileged (s390-exc cpu) +exc-privileged+))

;; ---- INSERT PSW KEY (10-8), and an operation code that this CPU does not have (6-23) ----
(let ((cpu (s3-cpu)))
  (setf (s390-psw-hi cpu) (ash 9 52) (aref (s390-g cpu) 2) #x123456FF)
  (s3-run cpu '((ipk)) :steps 1)
  (s3-check 'ipk (logand (aref (s390-g cpu) 2) #xFFFFFFFF) #x12345690)
  (setf (s390-psw-hi cpu) (logior (ash 9 52) (ash 1 48)))        ; the problem state, no extraction authority
  (s3-run cpu '((ipk)) :steps 1)
  (s3-check 'ipk-problem (s390-exc cpu) +exc-privileged+)
  (setf (s390-exc cpu) 0 (aref (s390-cr cpu) 0) #x08000000 (aref (s390-g cpu) 2) 0)     ; with it
  (s3-run cpu '((ipk)) :steps 1)
  (s3-check 'ipk-authorised (aref (s390-g cpu) 2) #x90)
  (setf (s390-exc cpu) 0 (s390-psw-hi cpu) 0)
  (s390-store 32 #x1000 #xB22C0012)                             ; TEST BLOCK: a facility this CPU has not
  (s370-start cpu #x1000)
  (s370-step cpu)
  (s3-check 'not-installed (s390-exc cpu) +exc-operation+)
  (s3-check 'not-installed-stop (s390-stop cpu) 0))

;; ---- LPSW in the BC and EC modes (4-6, 4-8, 10-20) ----
(let ((cpu (s3-cpu)))
  ;; BC: ILC 0, CC 2, program mask A, address 001234
  (s390-store 64 #x3000 #x000000002A001234)
  (s3-run cpu '((lpsw :b1 12 :d1 0)) :steps 1)
  (s3-check 'lpsw-bc-pc (s390-pc cpu) #x1234)
  (s3-check 'lpsw-bc-cc (s390-cc cpu) 2)
  (s3-check 'lpsw-bc-pm (s390-pm cpu) #xA)
  ;; EC: bit 12, CC 1 (bits 18-19), program mask 5, address 002000
  (s390-store 64 #x3008 #x0008150000002000)
  (s3-run cpu '((lpsw :b1 12 :d1 8)) :steps 1)
  (s3-check 'lpsw-ec-pc (s390-pc cpu) #x2000)
  (s3-check 'lpsw-ec-cc (s390-cc cpu) 1)
  (s3-check 'lpsw-ec-pm (s390-pm cpu) 5)
  (s3-check 'lpsw-ec-mode (s370-ec-p cpu) t)
  ;; an EC-mode PSW with bit 0 one, and an operand not on a doubleword
  (s390-store 64 #x3010 #x8008000000002000)
  (setf (s390-psw-hi cpu) 0)
  (s3-run cpu '((lpsw :b1 12 :d1 #x10)) :steps 1)
  (s3-check 'lpsw-invalid (s390-exc cpu) +exc-specification+)
  (setf (s390-exc cpu) 0)
  (s3-run cpu '((lpsw :b1 12 :d1 4)) :steps 1)
  (s3-check 'lpsw-align (s390-exc cpu) +exc-specification+))

;; ---- a program interruption: BC and EC (6-15, 3-46) ----
(let ((cpu (s3-cpu)))
  (s390-store 64 104 #x0000000000004000)                      ; program new PSW: BC, 004000
  (s390-store 16 #x1000 #x0000)                               ; an operation exception
  (s370-start cpu #x1000)
  (setf (s390-cc cpu) 1)
  (s370-step cpu)
  (s3-check 'op-exc (s390-exc cpu) +exc-operation+)
  (s370-program-interrupt cpu)
  ;; old PSW at 40: code 0001, ILC 1, CC 1, address 001002 (suppression: the next instruction)
  (s3-check 'prog-old-bc (s390-load 64 40) #x0000000150001002)
  (s3-check 'prog-new (s390-pc cpu) #x4000)
  (s3-check 'prog-cleared (s390-exc cpu) 0)
  ;; in the EC mode the code and the ILC go to 140-143
  (setf (s390-psw-hi cpu) (ash 1 51))
  (s390-store 16 #x1000 #x0000)
  (s370-start cpu #x1000)
  (s370-step cpu)
  (s370-program-interrupt cpu)
  (s3-check 'prog-ilc-ec (s390-load 16 140) 2)
  (s3-check 'prog-code-ec (s390-load 16 142) 1)
  (s3-check 'prog-old-ec (s390-load 64 40) #x0008000000001002))

;; an SVC interruption in the BC mode: code 0005, ILC 1 (6-31)
(let ((cpu (s3-cpu)))
  (s390-store 64 96 #x0000000000005000)
  (s3-run cpu '((svc :i2 5)) :steps 1)
  (s370-program-interrupt cpu)
  (s3-check 'svc-old (s390-load 64 32) #x0000000540001002)
  (s3-check 'svc-new (s390-pc cpu) #x5000))

;; a page-translation exception nullifies: the old PSW has the instruction's own address (6-11)
(let ((cpu (s3-cpu)))
  (setf (s390-psw-hi cpu) (ash 1 51)
        (s390-pc cpu) #x1000 (s390-ilc cpu) 2 (s390-exc cpu) +exc-page+ (s390-tea cpu) #x012345)
  (s370-program-interrupt cpu)
  (s3-check 'page-old (s390-load 64 40) #x0008000000001000)
  (s3-check 'page-tea (s390-load 32 144) #x012345)
  (s3-check 'page-code (s390-load 16 142) #x11))

;; ---- DAT: 4K pages, 64K segments; LOAD REAL ADDRESS (3-21 to 3-27, 10-21) ----
(let ((cpu (s3-cpu)))
  (setf (aref (s390-cr cpu) 0) #x00800000                        ; translation format 10000
        (aref (s390-cr cpu) 1) #x00005000)                       ; PSTL 0, PSTO 005000
  (s390-store 32 #x5000 #xF0006000)                              ; segment 0: PTL 15, page table 006000
  (s390-store 32 #x5004 #x00000001)                              ; segment 1 invalid
  (s390-store 16 #x6000 #x1230)                                  ; page 0: frame 123000
  (s390-store 16 #x6002 #x0008)                                  ; page 1 invalid
  (s3-run cpu '((lra :r1 1 :x2 0 :b1 0 :d1 #xABC)) :steps 1)
  (s3-check 'lra-ok (aref (s390-g cpu) 1) #x123ABC)
  (s3-check 'lra-ok-cc (s390-cc cpu) 0)
  (setf (aref (s390-g cpu) 5) #x1000)
  (s3-run cpu '((lra :r1 1 :x2 0 :b1 5 :d1 0)) :steps 1)
  (s3-check 'lra-page (aref (s390-g cpu) 1) #x6002)
  (s3-check 'lra-page-cc (s390-cc cpu) 2)
  (setf (aref (s390-g cpu) 5) #x10000)
  (s3-run cpu '((lra :r1 1 :x2 0 :b1 5 :d1 0)) :steps 1)
  (s3-check 'lra-seg (aref (s390-g cpu) 1) #x5004)
  (s3-check 'lra-seg-cc (s390-cc cpu) 1)
  (setf (aref (s390-g cpu) 5) #x100000)                          ; segment 16 past a 16-entry table
  (s3-run cpu '((lra :r1 1 :x2 0 :b1 5 :d1 0)) :steps 1)
  (s3-check 'lra-len (aref (s390-g cpu) 1) #x5040)
  (s3-check 'lra-len-cc (s390-cc cpu) 3)
  ;; the access path with DAT on: translated, and a fault sets the code and TEA
  (setf (s390-psw-hi cpu) (logior (ash 1 51) (ash 1 58)))
  (s3-check 'xlate (s370-access cpu #x000ABC +acc-fetch+) #x123ABC)
  (s3-check 'xlate-fault (s370-access cpu #x001010 +acc-fetch+) +no-addr+)
  (s3-check 'xlate-fault-code (s390-exc cpu) +exc-page+)
  (s3-check 'xlate-fault-tea (s390-tea cpu) #x001010)
  ;; a bad translation format (3-23)
  (setf (s390-exc cpu) 0 (aref (s390-cr cpu) 0) #x00F80000)
  (s370-access cpu #x000ABC +acc-fetch+)
  (s3-check 'xlate-spec (s390-exc cpu) +exc-xlate-spec+))

;; ---- key-controlled protection, the R and C bits, prefixing, the storage size (3-6 to 3-13) ----
(let ((cpu (s3-cpu)))
  (setf (aref (s390-keys cpu) 4) #x50                            ; block 4: key 5, fetch allowed
        (s390-psw-hi cpu) (ash 3 52))                            ; PSW key 3
  (s3-check 'key-fetch (s370-access cpu #x2010 +acc-fetch+) #x2010)
  (s3-check 'key-r (aref (s390-keys cpu) 4) #x54)
  (s3-check 'key-store (s370-access cpu #x2010 +acc-store+) +no-addr+)
  (s3-check 'key-store-code (s390-exc cpu) +exc-protection+)
  (setf (s390-exc cpu) 0 (aref (s390-keys cpu) 4) #x58)         ; fetch protection on
  (s370-access cpu #x2010 +acc-fetch+)
  (s3-check 'key-fetch-prot (s390-exc cpu) +exc-protection+)
  (setf (s390-exc cpu) 0 (s390-psw-hi cpu) (ash 5 52))          ; the matching key stores, C set
  (s370-access cpu #x2010 +acc-store+)
  (s3-check 'key-c (aref (s390-keys cpu) 4) #x5E)
  ;; prefix 10000: real 0-FFF and 10000-10FFF swap
  (setf (s390-px cpu) #x10000)
  (s3-check 'prefix-low (s370-absolute cpu #x0080) #x10080)
  (s3-check 'prefix-high (s370-absolute cpu #x10080) #x0080)
  (s3-check 'prefix-other (s370-absolute cpu #x20080) #x20080)
  (setf (s390-px cpu) 0 (s390-msize cpu) #x100000 (s390-psw-hi cpu) 0)
  (s370-access cpu #x100000 +acc-fetch+)
  (s3-check 'addressing (s390-exc cpu) +exc-addressing+))

;; ---- TEST AND SET (7-38), EXECUTE (7-19), SIO without channels (13-6) ----
(let ((cpu (s3-cpu)))
  (s390-store 8 #x3100 0)
  (setf (aref (s390-g cpu) 2) 3                                  ; EX: length 3, four bytes
        (aref (s390-g cpu) 6) #x3300 (aref (s390-g cpu) 7) #x3400)
  (s390-store 32 #x3400 #xC1C2C3C4)
  (s390-write-code #x3200 (s390-assemble '((mvc :l 0 :b1 6 :d1 0 :b2 7 :d2 0)) #x3200))
  (s3-run cpu '((ts :b1 12 :d1 #x100) (ts :b1 12 :d1 #x100)
                (ex :r1 2 :x2 0 :b1 12 :d1 #x200) (sio :b1 0 :d1 #x0148) (svc :i2 0)))
  (s3-check 'ts-byte (s390-load 8 #x3100) #xFF)
  (s3-check 'ex-mvc (s390-load 32 #x3300) #xC1C2C3C4)
  (s3-check 'sio-cc3 (s390-cc cpu) 3))

;; EXECUTE of an EXECUTE: execute exception (7-19)
(let ((cpu (s3-cpu)))
  (s390-write-code #x3200 (s390-assemble '((ex :r1 0 :x2 0 :b1 12 :d1 #x200)) #x3200))
  (s3-run cpu '((ex :r1 0 :x2 0 :b1 12 :d1 #x200)))
  (s3-check 'ex-ex (s390-exc cpu) +exc-execute+))

;; ---- the system mask (10-46, 10-50) and the clocks (7-35, 10-39 to 10-49) ----
(let ((cpu (s3-cpu)))
  (s390-store 8 #x3500 #xFF)
  (setf (s390-tod cpu) #x123456789A)
  (s3-run cpu '((ssm :b1 12 :d1 #x500) (stnsm :i2 #x0F :b1 12 :d1 #x508) (stck :b1 12 :d1 #x510)
                (svc :i2 0)))
  (s3-check 'stnsm-stored (s390-load 8 #x3508) #xFF)
  (s3-check 'stnsm-mask (bit-field (s390-psw-hi cpu) 56 8) #x0F)
  (s3-check 'stck (s390-load 64 #x3510) #x123456789A))

;; ---- CONNECT and DISCONNECT CHANNEL SET (10-4, 10-6): one channel set, address 0, connected after
;; reset; another address is not operational (cc 3) and CONCS to it still disconnects the set ----
(let ((cpu (s3-cpu)))
  (setf (aref (s390-g cpu) 15) #xFFFFFFFF)
  (s3-run cpu '((concs :b1 15 :d1 0) (svc :i2 0)))
  (s3-check 'concs-ffff-cc (s390-cc cpu) 3)
  (s3-check 'concs-ffff-disconnected (s390-chanset cpu) #xFFFF)
  (s3-run cpu '((concs :b1 0 :d1 0) (svc :i2 0)))
  (s3-check 'concs-0-cc (s390-cc cpu) 0)
  (s3-check 'concs-0-connected (s390-chanset cpu) 0)
  (s3-run cpu '((concs :b1 0 :d1 0) (svc :i2 0)))
  (s3-check 'concs-again-cc (s390-cc cpu) 0)
  (s3-run cpu '((discs :b1 0 :d1 5) (svc :i2 0)))
  (s3-check 'discs-5-cc (s390-cc cpu) 3)
  (s3-check 'discs-5-kept (s390-chanset cpu) 0)
  (s3-run cpu '((discs :b1 0 :d1 0) (svc :i2 0)))
  (s3-check 'discs-0-cc (s390-cc cpu) 0)
  (s3-check 'discs-0-disconnected (s390-chanset cpu) #xFFFF)
  (s3-run cpu '((discs :b1 0 :d1 0) (svc :i2 0)))
  (s3-check 'discs-none-cc (s390-cc cpu) 0))

;; ---- an external interruption: the clock comparator in the EC mode (6-12, 4-25) ----
(let ((cpu (s3-cpu)))
  (s390-store 64 88 #x0008000000006000)                       ; external new PSW
  (setf (s390-psw-hi cpu) (logior (ash 1 51) (ash 1 56))      ; EC, external mask (bit 7)
        (aref (s390-cr cpu) 0) #x800                          ; the clock-comparator subclass mask
        (s390-tod cpu) 100 (s390-ckc cpu) 50 (s390-pc cpu) #x1000)
  (s3-check 'ext-taken (s370-interrupts cpu) 1)
  (s3-check 'ext-code (s390-load 16 134) #x1004)
  (s3-check 'ext-old (s390-load 64 24) #x0108000000001000)
  (s3-check 'ext-new (s390-pc cpu) #x6000)
  ;; disabled now (the new PSW has no external mask)
  (s3-check 'ext-masked (s370-interrupts cpu) 0))

;; ---- SIGNAL PROCESSOR to itself (4-38 to 4-42), and the priority of the external interruptions (6-10, 6-11) ----
(let ((cpu (s3-cpu)))
  (s390-store 64 88 #x0008000000006000)
  (setf (aref (s390-g cpu) 2) 0 (aref (s390-g cpu) 1) #x5555)
  (s3-run cpu '((sigp :r1 1 :r2 2 :b1 0 :d1 2)) :steps 1)
  (s3-check 'sigp-call (list (s390-cc cpu) (s390-extpend cpu) (aref (s390-g cpu) 1)) '(0 8 #x5555))
  (s3-run cpu '((sigp :r1 1 :r2 2 :b1 0 :d1 2)) :steps 1)        ; one external call at a time
  (s3-check 'sigp-call-pending (list (s390-cc cpu) (aref (s390-g cpu) 1)) '(1 #x80))
  (s3-run cpu '((sigp :r1 1 :r2 2 :b1 0 :d1 3)) :steps 1)
  (s3-check 'sigp-emergency (list (s390-cc cpu) (s390-extpend cpu)) '(0 12))
  (s3-run cpu '((sigp :r1 1 :r2 2 :b1 0 :d1 0)) :steps 1)
  (s3-check 'sigp-invalid (list (s390-cc cpu) (aref (s390-g cpu) 1)) '(1 2))
  (s3-run cpu '((sigp :r1 1 :r2 2 :b1 0 :d1 4)) :steps 1)        ; start: it operates already
  (s3-check 'sigp-start (list (s390-cc cpu) (s390-extpend cpu)) '(0 12))
  (setf (aref (s390-g cpu) 2) 1)
  (s3-run cpu '((sigp :r1 1 :r2 2 :b1 0 :d1 3)) :steps 1)
  (s3-check 'sigp-other (s390-cc cpu) 3)
  ;; the timer and the key pending too, and the clock comparator: in the manual's order, the CPU's address with two
  (setf (s390-extpend cpu) 15 (aref (s390-cr cpu) 0) #x68E0 (s390-tod cpu) 100 (s390-ckc cpu) 50 (s390-cpuad cpu) 7)
  (dolist (want '((#x00C0 0) (#x1201 7) (#x1202 7) (#x1004 0)))
    (setf (s390-psw-hi cpu) (logior (ash 1 51) (ash 1 56)))
    (s3-check 'ext-order (s370-interrupts cpu) 1)
    (s3-check 'ext-order-code (list (s390-load 16 134) (s390-load 16 132)) want))
  (s3-check 'ext-order-left (s390-extpend cpu) 0))

;; ---- BRANCH AND SAVE (7-9): the updated address with eight zeros on the left; BASR 0 does not branch ----
(let ((cpu (s3-cpu)))
  (setf (aref (s390-g cpu) 3) #xFF000000)
  (s3-run cpu '((basr :r1 3 :r2 0) (bas :r1 4 :x2 0 :b1 0 :d1 #x100A) (svc :i2 0) (svc :i2 0) (svc :i2 0)))
  (s3-check 'basr-link (aref (s390-g cpu) 3) #x1002)
  (s3-check 'bas-link (aref (s390-g cpu) 4) #x1006))

(format t "PASS s390_sys370~%")
