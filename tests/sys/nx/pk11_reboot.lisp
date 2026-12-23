;;;; pk11_reboot.lisp - T210 PMC SW_MAIN reboot, SEC_DISABLE read-locks, and TSEC PK11 handoff tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(defpackage :test-nx-pk11-reboot
  (:use :cl :core :lib :isa.a32 :dev.soc.tegra :sys.nx :sys.nx.soc :sys.nx.bpmp))
(in-package :test-nx-pk11-reboot)

(defconstant +all+ #xFFFFFFFF)
(defconstant +pmc-cntrl+ #x7000E400)
(defconstant +pmc-sec-disable2+ #x7000E6C4)
(defconstant +pmc-scratch0+ #x7000E450)
(defconstant +pmc-secure-scratch0+ #x7000E4B0)
(defconstant +pmc-secure-scratch8+ #x7000E700)
(defconstant +pmc-crypto-op+ #x7000E4F4)
(defconstant +pmc-rst-status+ #x7000E5B4)
(defconstant +fuse-base+ #x7000F800)
(defconstant +tsec+ #x54500000)

(defun w32 (pa v) (soc-write32 pa v +all+))
(defun r32 (pa) (soc-read32 pa))

(defun check (label got want)
  (if (equal got want)
      (progn (host-write-string "ok ") (host-write-string label) (host-newline))
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun load-nop-irom ()
  (stage-reset)
  (let ((buf (stage-alloc 16)))
    (mem-write 32 (+ buf #x00) #xE1A00000 :le) ; NOP
    (mem-write 32 (+ buf #x04) #xEAFFFFFE :le) ; B .
    (soc-load-irom buf 8)))

(defun test-pmc-reboot ()
  (soc-reset)
  ;; Put NOP at IRAM default reset vector 4001_0000h
  (w32 #x40010000 #xE1A00000)
  (w32 +pmc-scratch0+ #xA55A1234)
  (w32 +pmc-secure-scratch0+ #xCAFEBABE)
  (w32 +pmc-crypto-op+ 1)
  (soc-load-fuse-word #x1C8 #x11223344)
  (nx-cpu-direct-reset)
  (check "initial BPMP PC is 4001_0000h without iROM"
         (arm-pc *bpmp*)
         #x40010000)
  ;; Trigger PMC_CNTRL MAIN_RST (bit 4)
  (w32 +pmc-cntrl+ #x10)
  (check "PMC_CNTRL MAIN_RST sets *soc-pmc-reset-req*"
         *soc-pmc-reset-req*
         1)
  ;; Stepping BPMP services the reboot and resets PC to 4001_0000h
  (bpmp-run-frame 1)
  (check "BPMP reboot clears reset-req, sets RST_STATUS=3, preserves SCRATCH0/SECURE_SCRATCH0"
         (list *soc-pmc-reset-req*
               (r32 +pmc-rst-status+)
               (r32 +pmc-scratch0+)
               (r32 +pmc-secure-scratch0+)
               (arm-pc *bpmp*))
         (list 0 3 #xA55A1234 #xCAFEBABE #x40010000))
  (check "BPMP reboot preserves loaded fuses and clears PMC_CRYPTO_OP"
         (list (r32 (+ +fuse-base+ #x1C8))
               (r32 +pmc-crypto-op+))
         (list #x11223344 0))
  ;; With iROM loaded, PMC reboot preserves iROM and resets BPMP PC to +irom+
  (soc-reset)
  (check "load NOP iROM returns 1" (load-nop-irom) 1)
  (w32 +pmc-scratch0+ #x13572468)
  (nx-cpu-direct-reset)
  (w32 +pmc-cntrl+ #x10)
  (bpmp-run-frame 1)
  (check "PMC reboot with iROM resets BPMP PC to +irom+ and preserves SCRATCH0"
         (list *soc-pmc-reset-req*
               *soc-irom-loaded*
               (r32 +pmc-rst-status+)
               (r32 +pmc-scratch0+)
               (arm-pc *bpmp*))
         (list 0 1 3 #x13572468 +irom+))
  (check "PMC reboot test unmapped count is 0" *soc-unmapped* 0))

(defun test-pmc-read-locks ()
  (soc-reset)
  (w32 +pmc-secure-scratch8+ #xDEADBEEF)
  (check "SECURE_SCRATCH8 readable before read-lock"
         (r32 +pmc-secure-scratch8+)
         #xDEADBEEF)
  ;; Set write-disable (bit 0) only: register remains readable
  (w32 +pmc-sec-disable2+ 1)
  (check "SECURE_SCRATCH8 still readable with only write-disable bit 0"
         (r32 +pmc-secure-scratch8+)
         #xDEADBEEF)
  ;; Set read-disable (bit 1) in SEC_DISABLE2: sticky-1 and masks reads to 0
  (w32 +pmc-sec-disable2+ 2)
  (w32 +pmc-sec-disable2+ 0)
  (check "SEC_DISABLE2 bit 1 is sticky-1 and masks SECURE_SCRATCH8 reads to 0"
         (list (logand (r32 +pmc-sec-disable2+) 3)
               (r32 +pmc-secure-scratch8+))
         (list 3 0))
  (check "PMC read-lock test unmapped count is 0" *soc-unmapped* 0))

(defun test-tsec-pk11-handoff ()
  (soc-reset)
  ;; Populate mock TSEC key (words 0..3) and TSEC root key (words 4..7)
  (dotimes (i 4)
    (setf (aref *tsec-keys* i) (+ #x10000001 i)
          (aref *tsec-keys* (+ 4 i)) (+ #x20000001 i)))
  (setf (ttsec-answer *tsec*) 1)
  ;; Seed MAILBOX0 with non-zero to verify completion clears it to 0
  (w32 (+ +tsec+ #x1040) #x12345678)
  (w32 (+ +tsec+ #x1100) 2) ; STARTCPU
  (check "TSEC STARTCPU halts and reports MAILBOX0=0, MAILBOX1=B0B0B0B0h"
         (list (r32 (+ +tsec+ #x1040))
               (r32 (+ +tsec+ #x1044))
               (r32 (+ +tsec+ #x1100))
               (ttsec-answered *tsec*))
         (list 0 #xB0B0B0B0 #x10 1))
  (check "TSEC STARTCPU populates SE keyslots 12 and 13"
         (list (aref (tse-keys *se*) (+ (* 16 12) 0))
               (aref (tse-keys *se*) (+ (* 16 12) 3))
               (aref (tse-keys *se*) (+ (* 16 13) 0))
               (aref (tse-keys *se*) (+ (* 16 13) 3)))
         (list #x10000001 #x10000004 #x20000001 #x20000004))
  (check "TSEC PK11 handoff test unmapped count is 0" *soc-unmapped* 0))

(test-pmc-reboot)
(test-pmc-read-locks)
(test-tsec-pk11-handoff)
(host-write-string "nx_pk11_reboot: all passed")
(host-newline)
