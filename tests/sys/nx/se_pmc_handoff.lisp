;;;; se_pmc_handoff.lisp - BPMP/ARM7TDMI test of T210 SE keyslot lock/AES-CBC/SHA-256, PMC scratch lock, and CAR BootROM->PK11 handoff.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(defpackage :test-nx-se-pmc-handoff
  (:use :cl :core :lib :isa.a32 :dev.soc.tegra :sys.nx :sys.nx.soc :sys.nx.bpmp))
(in-package :test-nx-se-pmc-handoff)

(defconstant +all+ #xFFFFFFFF)
(defconstant +code+ #x40010000)
(defconstant +lit+  #x40010800)
(defconstant +out+  #x40010900)
(defconstant +car+  #x60006000)
(defconstant +pmc+  #x7000E400)
(defconstant +se+   #x70012000)

(defun w32 (pa v) (soc-write32 pa v +all+))
(defun r32 (pa) (soc-read32 pa))

(defun check (label got want)
  (if (equal got want)
      (progn (host-write-string "ok ") (host-write-string label) (host-newline))
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun arm-ldr (rd rn off) (logior #xE5900000 (ash rn 16) (ash rd 12) off))
(defun arm-str (rd rn off) (logior #xE5800000 (ash rn 16) (ash rd 12) off))

(defvar *emit-pc* 0)
(defvar *emit-n* 0)

(defun emit-begin ()
  (setq *emit-pc* +code+ *emit-n* 0)
  ;; Load R0 = #x40010800 (+lit+)
  (w32 *emit-pc* #xE3A00101) (setq *emit-pc* (+ *emit-pc* 4) *emit-n* (+ *emit-n* 1)) ; MOV R0, #0x40000000
  (w32 *emit-pc* #xE3800801) (setq *emit-pc* (+ *emit-pc* 4) *emit-n* (+ *emit-n* 1)) ; ORR R0, R0, #0x00010000
  (w32 *emit-pc* #xE3800C08) (setq *emit-pc* (+ *emit-pc* 4) *emit-n* (+ *emit-n* 1)) ; ORR R0, R0, #0x00000800
  nil)

(defun emit (insn)
  (w32 *emit-pc* insn)
  (setq *emit-pc* (+ *emit-pc* 4) *emit-n* (+ *emit-n* 1))
  nil)

(defun emit-store-lit (addr-idx val-idx)
  (emit (arm-ldr 1 0 (* 4 addr-idx)))
  (emit (arm-ldr 2 0 (* 4 val-idx)))
  (emit (arm-str 2 1 0)))

(defun emit-read-to-out (addr-idx out-idx)
  (emit (arm-ldr 1 0 (* 4 addr-idx)))
  (emit (arm-ldr 2 1 0))
  (emit (arm-str 2 0 (+ #x100 (* 4 out-idx)))))

(defun emit-run ()
  (emit #xEAFFFFFE) ; B .
  (nx-cpu-direct-reset)
  (bpmp-run-frame *emit-n*)
  nil)

(defun put-lits (vals)
  (loop for v in vals for i from 0 do (w32 (+ +lit+ (* 4 i)) v)))

(defun get-out (i) (r32 (+ +out+ (* 4 i))))

(defun test-bpmp-car-handoff ()
  (soc-reset)
  ;; Assert peripheral resets for TMR(L5), SDMMC4(L15), PMC(H6), FUSE(H7), SE(V31)
  (w32 (+ +car+ #x004) #x00008020)
  (w32 (+ +car+ #x008) #x000000C0)
  (w32 (+ +car+ #x358) #x80000000)
  (put-lits (list (+ +car+ #x320) #x00008020  ; 0,1: CLK_ENB_L_SET, TMR|SDMMC4
                  (+ +car+ #x328) #x000000C0  ; 2,3: CLK_ENB_H_SET, PMC|FUSE
                  (+ +car+ #x440) #x80000000  ; 4,5: CLK_ENB_V_SET, SE
                  (+ +car+ #x304)             ; 6: RST_DEV_L_CLR
                  (+ +car+ #x30C)             ; 7: RST_DEV_H_CLR
                  (+ +car+ #x434)             ; 8: RST_DEV_V_CLR
                  (+ +car+ #x010)             ; 9: CLK_OUT_ENB_L
                  (+ +car+ #x014)             ; 10: CLK_OUT_ENB_H
                  (+ +car+ #x360)             ; 11: CLK_OUT_ENB_V
                  (+ +car+ #x004)             ; 12: RST_DEVICES_L
                  (+ +car+ #x008)             ; 13: RST_DEVICES_H
                  (+ +car+ #x358)))           ; 14: RST_DEVICES_V
  (emit-begin)
  (emit-store-lit 0 1)
  (emit-store-lit 2 3)
  (emit-store-lit 4 5)
  (emit-store-lit 6 1)
  (emit-store-lit 7 3)
  (emit-store-lit 8 5)
  (emit-read-to-out 9 0)
  (emit-read-to-out 10 1)
  (emit-read-to-out 11 2)
  (emit-read-to-out 12 3)
  (emit-read-to-out 13 4)
  (emit-read-to-out 14 5)
  (emit-run)
  (check "BPMP CAR CLK_OUT_ENB_L/H/V read back SE/PMC/SDMMC4/TMR/FUSE enabled"
         (list (get-out 0) (get-out 1) (get-out 2))
         (list #x00008020 #x000000C0 #x80000000))
  (check "BPMP CAR RST_DEVICES_L/H/V read back SE/PMC/SDMMC4/TMR/FUSE out of reset"
         (list (get-out 3) (get-out 4) (get-out 5))
         (list 0 0 0)))

(defun test-bpmp-pmc-scratch-lock ()
  (soc-reset)
  (put-lits (list (+ +pmc+ #x0B0) #xB0071234  ; 0,1: SECURE_SCRATCH0, val1
                  (+ +pmc+ #x004) #x10        ; 2,3: SEC_DISABLE, wlock0
                  0                           ; 4: zero
                  #xDEADBEEF                  ; 5: bad overwrite
                  (+ +pmc+ #x300) #x5EC0CAFE  ; 6,7: SECURE_SCRATCH8, val2
                  (+ +pmc+ #x2C4) #xBAD00001  ; 8,9: SEC_DISABLE2, bad overwrite2
                  1))                         ; 10: wlock8
  (emit-begin)
  (emit-store-lit 0 1)      ; SECURE_SCRATCH0 = #xB0071234
  (emit-read-to-out 0 0)    ; out[0] = #xB0071234
  (emit-store-lit 2 3)      ; SEC_DISABLE = #x10
  (emit-store-lit 2 4)      ; SEC_DISABLE = 0 (sticky-1)
  (emit-store-lit 0 5)      ; SECURE_SCRATCH0 = #xDEADBEEF (ignored)
  (emit-read-to-out 0 1)    ; out[1] = #xB0071234
  (emit-read-to-out 2 2)    ; out[2] = #x10
  (emit-store-lit 6 7)      ; SECURE_SCRATCH8 = #x5EC0CAFE
  (emit-store-lit 8 10)     ; SEC_DISABLE2 = 1
  (emit-store-lit 8 4)      ; SEC_DISABLE2 = 0 (sticky-1)
  (emit-store-lit 6 9)      ; SECURE_SCRATCH8 = #xBAD00001 (ignored)
  (emit-read-to-out 6 3)    ; out[3] = #x5EC0CAFE
  (emit-read-to-out 8 4)    ; out[4] = 1
  (emit-run)
  (check "BPMP PMC_SECURE_SCRATCH0 write-lock via SEC_DISABLE is sticky and blocks overwrite"
         (list (get-out 0) (get-out 1) (get-out 2))
         (list #xB0071234 #xB0071234 #x10))
  (check "BPMP PMC_SECURE_SCRATCH8 write-lock via SEC_DISABLE2 is sticky and blocks overwrite"
         (list (get-out 3) (get-out 4))
         (list #x5EC0CAFE 1)))

(defun test-bpmp-se-keyslot-lock-and-sec ()
  (soc-reset)
  (put-lits (list (+ +se+ #x31C) (ash 14 4)   ; 0,1: KEYTABLE_ADDR, slot 14 word 0
                  (+ +se+ #x320) #x11223344   ; 2,3: KEYTABLE_DATA, SBK word
                  (+ +se+ #x2BC) #x7C         ; 4,5: KEYTABLE_ACCESS[14], lock R/W
                  #x7F                        ; 6: attempt re-set
                  #xCAFEBABE                  ; 7: bad overwrite
                  (+ +se+ #x000)              ; 8: SE_SECURITY
                  (+ +se+ #x004)              ; 9: SE_TZRAM_SECURITY
                  (+ +se+ #x800)              ; 10: SE_STATUS
                  0 1))                       ; 11,12: zero, one
  (emit-begin)
  (emit-store-lit 0 1)      ; select slot 14 word 0
  (emit-store-lit 2 3)      ; write #x11223344
  (emit-read-to-out 2 0)    ; out[0] = #x11223344
  (emit-store-lit 4 5)      ; KEYTABLE_ACCESS[14] = #x7C
  (emit-store-lit 4 6)      ; attempt #x7F (sticky)
  (emit-store-lit 2 7)      ; attempt overwrite (ignored)
  (emit-read-to-out 2 1)    ; out[1] = 0
  (emit-read-to-out 4 2)    ; out[2] = #x7C
  (emit-read-to-out 8 3)    ; out[3] = SE_SECURITY (#x10005)
  (emit-store-lit 9 11)     ; clear SE_TZRAM_SECURITY bit 0
  (emit-store-lit 9 12)     ; attempt re-set bit 0 (sticky)
  (emit-read-to-out 9 4)    ; out[4] = 0
  (emit-read-to-out 10 5)   ; out[5] = SE_STATUS (0 = idle)
  (emit-run)
  (check "BPMP SE keyslot 14 sticky lock blocks readback and re-enable"
         (list (get-out 0) (get-out 1) (get-out 2))
         (list #x11223344 0 #x7C))
  (check "BPMP SE_SECURITY/SE_TZRAM_SECURITY/SE_STATUS idle and sticky clear"
         (list (get-out 3) (get-out 4) (get-out 5))
         (list #x10005 0 0)))

(defun se-ll (ll buf size)
  (w32 ll 0)
  (w32 (+ ll 4) buf)
  (w32 (+ ll 8) size))

(defun test-bpmp-se-cbc-and-sha256 ()
  (soc-reset)
  (let ((key '(#x13121110 #x17161514 #x1B1A1918 #x1F1E1D1C))
        (iv  '(#x01020304 #x05060708 #x090A0B0C #x0D0E0F10))
        (pt  '(#x11111111 #x22222222 #x33333333 #x44444444
               #x55555555 #x66666666 #x77777777 #x88888888)))
    ;; Load key & original IV into keyslot 1
    (loop for w in key for i from 0 do
      (w32 (+ +se+ #x31C) (logior (ash 1 4) i))
      (w32 (+ +se+ #x320) w))
    (loop for w in iv for i from 0 do
      (w32 (+ +se+ #x31C) (logior (ash 1 4) (+ 8 i)))
      (w32 (+ +se+ #x320) w))
    ;; Buffers in IRAM: pt=#x40010300, ct=#x40010400, dec=#x40010500, abc=#x40010600
    (loop for w in pt for i from 0 do (w32 (+ #x40010300 (* 4 i)) w))
    (w32 #x40010600 #x00636261) ; "abc"
    (se-ll #x40010700 #x40010300 32)
    (se-ll #x40010710 #x40010400 32)
    (se-ll #x40010720 #x40010400 32)
    (se-ll #x40010730 #x40010500 32)
    (se-ll #x40010740 #x40010600 3)
    (put-lits (list (+ +se+ #x014) #x00001000   ; 0,1: CONFIG, enc AES-128 -> mem
                    (+ +se+ #x304) #x01000144   ; 2,3: CRYPTO_CONFIG, CBC enc slot 1
                    (+ +se+ #x318) 1            ; 4,5: LAST_BLOCK, 2 blocks
                    (+ +se+ #x018) #x40010700   ; 6,7: IN_LL, pt ll
                    (+ +se+ #x024) #x40010710   ; 8,9: OUT_LL, ct ll
                    (+ +se+ #x008) 1            ; 10,11: OPERATION, START
                    (+ +se+ #x010) #x1A         ; 12,13: INT_STATUS, W1C mask
                    (+ +se+ #x800)              ; 14: SE_STATUS
                    #x00000100 #x01000066       ; 15,16: dec cfg, CBC dec slot 1
                    #x40010720 #x40010730       ; 17,18: dec in ll, dec out ll
                    #x05003004 (+ +se+ #x200)   ; 19,20: SHA-256 cfg, SHA_CONFIG
                    (+ +se+ #x204) 24           ; 21,22: MSG_LENGTH_0, 24 bits
                    (+ +se+ #x214) #x40010740)) ; 23,24: MSG_LEFT_0, sha in ll
    (emit-begin)
    ;; AES-128-CBC encrypt
    (emit-store-lit 0 1)
    (emit-store-lit 2 3)
    (emit-store-lit 4 5)
    (emit-store-lit 6 7)
    (emit-store-lit 8 9)
    (emit-store-lit 10 11)
    (emit-read-to-out 12 0)   ; out[0] = INT_STATUS after enc
    (emit-read-to-out 14 1)   ; out[1] = SE_STATUS after enc
    (emit-store-lit 12 13)    ; W1C INT_STATUS
    ;; AES-128-CBC decrypt
    (emit-store-lit 0 15)
    (emit-store-lit 2 16)
    (emit-store-lit 4 5)
    (emit-store-lit 6 17)
    (emit-store-lit 8 18)
    (emit-store-lit 10 11)
    (emit-store-lit 12 13)    ; W1C INT_STATUS
    ;; SHA-256("abc")
    (emit-store-lit 0 19)
    (emit-store-lit 20 11)    ; SHA_CONFIG = INIT_HASH
    (emit-store-lit 21 22)    ; MSG_LENGTH_0 = 24
    (emit-store-lit 23 22)    ; MSG_LEFT_0 = 24
    (emit-store-lit 6 24)     ; IN_LL = sha in ll
    (emit-store-lit 10 11)    ; START
    (emit-read-to-out 12 2)   ; out[2] = INT_STATUS after sha
    (emit-run)
    (check "BPMP SE AES-128-CBC encrypt OP_DONE set and status idle"
           (list (ldb (byte 1 4) (get-out 0)) (get-out 1))
           '(1 0))
    (check "BPMP SE AES-128-CBC decrypt round-trips plaintext"
           (loop for i below 8 collect (r32 (+ #x40010500 (* 4 i))))
           pt)
    (check "BPMP SE SHA-256(\"abc\") matches FIPS 180-4 with OP_DONE"
           (list (ldb (byte 1 4) (get-out 2))
                 (loop for i below 8 collect (r32 (+ +se+ #x030 (* 4 i)))))
           (list 1 '(#xBA7816BF #x8F01CFEA #x414140DE #x5DAE2223
                     #xB00361A3 #x96177A9C #xB410FF61 #xF20015AD)))
    (check "SE/PMC/CAR handoff test unmapped count is 0" *soc-unmapped* 0)))

(test-bpmp-car-handoff)
(test-bpmp-pmc-scratch-lock)
(test-bpmp-se-keyslot-lock-and-sec)
(test-bpmp-se-cbc-and-sha256)
(host-write-string "nx_se_pmc_handoff: all passed")
(host-newline)
