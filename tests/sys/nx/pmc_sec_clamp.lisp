;;;; pmc_sec_clamp.lisp - tests of T210 PMC SEC_DISABLE2..8, powergate clamps, IO DPD, and PMC_CRYPTO_OP SE gate.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(in-package :sys.nx.soc)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+ #xFFFFFFFF)
(defconstant +pmc+ #x7000E400)
(defconstant +se+  #x70012000)

(defun w32 (pa v) (soc-write32 pa v +all+))
(defun r32 (pa) (soc-read32 pa))
(defun pmc-w (off v) (w32 (+ +pmc+ off) v))
(defun pmc-r (off) (r32 (+ +pmc+ off)))

(defun test-one-sec-scratch (label off sib dis k)
  (let ((wbit (ash 1 (ash k 1)))
        (rbit (ash 1 (logior (ash k 1) 1))))
    (pmc-w off #xA5A51234)
    (pmc-w sib #x5A5A5678)
    (check (format nil "~A R/W before lock" label)
           (list (pmc-r off) (pmc-r sib))
           '(#xA5A51234 #x5A5A5678))
    ;; Write-lock via even bit (2*k), verify sticky-1
    (pmc-w dis wbit)
    (pmc-w dis 0)
    (check (format nil "~A write-lock sticky-1" label)
           (logand (pmc-r dis) wbit)
           wbit)
    ;; Target ignores writes while still readable; sibling updates freely
    (pmc-w off #xDEAD0001)
    (pmc-w sib #x12345678)
    (check (format nil "~A write-locked and sibling independent" label)
           (list (pmc-r off) (pmc-r sib))
           '(#xA5A51234 #x12345678))
    ;; Read-lock via odd bit (2*k+1), verify sticky-1
    (pmc-w dis rbit)
    (pmc-w dis 0)
    (check (format nil "~A read-lock sticky-1" label)
           (logand (pmc-r dis) (logior wbit rbit))
           (logior wbit rbit))
    ;; Target reads 0 while sibling remains readable
    (check (format nil "~A read-locked returns 0, sibling intact" label)
           (list (pmc-r off) (pmc-r sib))
           '(0 #x12345678))))

(defun test-pmc-sec-disable-all ()
  (soc-reset)
  ;; a register of each SEC_DISABLE, and both ends of each window of offsets ([HEKATE] pmc_t210.h; the bits:
  ;; [AMS] libexosphere pmc_api.cpp, DisableRegisterIndex)
  (test-one-sec-scratch "SS0 (SEC_DISABLE)" #x0B0 #x0B4 #x004 2)
  (test-one-sec-scratch "SS5 (SEC_DISABLE)" #x0C4 #x0C0 #x004 7)
  (test-one-sec-scratch "SS6 (SEC_DISABLE)" #x224 #x228 #x004 8)
  (test-one-sec-scratch "SS7 (SEC_DISABLE)" #x228 #x0BC #x004 9)
  (test-one-sec-scratch "SS8 (SEC_DISABLE2)" #x300 #x304 #x2C4 0)
  (test-one-sec-scratch "SS23 (SEC_DISABLE2)" #x33C #x338 #x2C4 15)
  (test-one-sec-scratch "SS24 (SEC_DISABLE3)" #x340 #x344 #x2D8 0)
  (test-one-sec-scratch "SS40 (SEC_DISABLE4)" #x380 #x384 #x5B0 0)
  (test-one-sec-scratch "SS56 (SEC_DISABLE5)" #x3C0 #x3C4 #x5B4 0)
  (test-one-sec-scratch "SS72 (SEC_DISABLE6)" #x400 #x404 #x5B8 0)
  (test-one-sec-scratch "SS79 (SEC_DISABLE6)" #x41C #x418 #x5B8 7)
  (test-one-sec-scratch "SS80 (SEC_DISABLE6)" #xA98 #xA9C #x5B8 8)
  (test-one-sec-scratch "SS103 (SEC_DISABLE7)" #xAF4 #xAF0 #x5BC 15)
  (test-one-sec-scratch "SS104 (SEC_DISABLE8)" #xAF8 #xAFC #x5C0 0)
  (test-one-sec-scratch "SS119 (SEC_DISABLE8)" #xB34 #xB30 #x5C0 15)
  (check "sec_disable test unmapped count is 0" *soc-unmapped* 0))

(defun test-pmc-clamp-lifecycle ()
  (soc-reset)
  (check "PMC_CLAMP_STATUS zero at reset" (pmc-r #x2C) 0)
  ;; Direct write to PMC_CLAMP_STATUS is ignored (RO)
  (pmc-w #x2C #xFFFFFFFF)
  (check "PMC_CLAMP_STATUS is RO" (pmc-r #x2C) 0)
  ;; Toggle PARTID 14 (CE0) ON -> status bit 14 set, clamp remains 0
  (pmc-w #x30 (logior #x100 14))
  (check "PWRGATE_TOGGLE ON sets status, leaves clamp 0"
         (list (pmc-r #x38) (pmc-r #x2C) (logand (pmc-r #x30) #x100))
         (list (ash 1 14) 0 0))
  ;; Toggle PARTID 14 OFF -> status bit 14 cleared, clamp bit 14 asserted
  (pmc-w #x30 (logior #x100 14))
  (check "PWRGATE_TOGGLE OFF clears status and asserts clamp"
         (list (pmc-r #x38) (pmc-r #x2C) (logand (pmc-r #x30) #x100))
         (list 0 (ash 1 14) 0))
  ;; Toggle PARTID 14 ON again -> status bit 14 set, clamp stays asserted until REMOVE_CLAMPING_CMD
  (pmc-w #x30 (logior #x100 14))
  (check "PWRGATE_TOGGLE ON keeps clamp until REMOVE_CLAMPING_CMD"
         (list (pmc-r #x38) (pmc-r #x2C))
         (list (ash 1 14) (ash 1 14)))
  ;; Also toggle PARTID 0 ON then OFF so two clamp bits are active
  (pmc-w #x30 (logior #x100 0))
  (pmc-w #x30 (logior #x100 0))
  (check "both PARTID 0 and 14 clamped"
         (pmc-r #x2C)
         (logior 1 (ash 1 14)))
  ;; REMOVE_CLAMPING_CMD clears only written mask bits and self-clears to 0
  (pmc-w #x34 (ash 1 14))
  (check "REMOVE_CLAMPING_CMD clears only PARTID 14 clamp and self-clears"
         (list (pmc-r #x2C) (pmc-r #x34))
         '(1 0))
  (pmc-w #x34 1)
  (check "REMOVE_CLAMPING_CMD clears PARTID 0 clamp"
         (list (pmc-r #x2C) (pmc-r #x34))
         '(0 0))
  (check "clamp test unmapped count is 0" *soc-unmapped* 0))

(defun test-pmc-io-dpd ()
  (soc-reset)
  (check "IO_DPD_STATUS and IO_DPD2_STATUS zero at reset"
         (list (pmc-r #x1BC) (pmc-r #x1C4))
         '(0 0))
  ;; Direct writes to STATUS registers are ignored (RO)
  (pmc-w #x1BC #x3FFFFFFF)
  (pmc-w #x1C4 #x3FFFFFFF)
  (check "IO_DPD_STATUS and IO_DPD2_STATUS are RO"
         (list (pmc-r #x1BC) (pmc-r #x1C4))
         '(0 0))
  ;; IO_DPD_REQ: DPD_ON (code=2) sets pads, clears bits 31:30 in REQ
  (pmc-w #x1B8 (logior #x80000000 #x00050003))
  (check "IO_DPD_REQ DPD_ON sets pads and clears DPD_CODE"
         (list (pmc-r #x1BC) (pmc-r #x1B8))
         '(#x00050003 #x00050003))
  ;; Code 0 and code 3 leave status unchanged and clear DPD_CODE
  (pmc-w #x1B8 (logior #xC0000000 #x00000001))
  (check "IO_DPD_REQ code=3 leaves status unchanged"
         (list (pmc-r #x1BC) (pmc-r #x1B8))
         '(#x00050003 #x00000001))
  ;; IO_DPD_REQ: DPD_OFF (code=1) clears only specified pads
  (pmc-w #x1B8 (logior #x40000000 #x00010002))
  (check "IO_DPD_REQ DPD_OFF clears masked pads and clears DPD_CODE"
         (list (pmc-r #x1BC) (pmc-r #x1B8))
         '(#x00040001 #x00010002))
  ;; IO_DPD2_REQ: DPD_ON (code=2) and DPD_OFF (code=1)
  (pmc-w #x1C0 (logior #x80000000 #x200000F0))
  (check "IO_DPD2_REQ DPD_ON sets pads and clears DPD_CODE"
         (list (pmc-r #x1C4) (pmc-r #x1C0))
         '(#x200000F0 #x200000F0))
  (pmc-w #x1C0 (logior #x40000000 #x000000A0))
  (check "IO_DPD2_REQ DPD_OFF clears masked pads and clears DPD_CODE"
         (list (pmc-r #x1C4) (pmc-r #x1C0))
         '(#x20000050 #x000000A0))
  (check "io_dpd test unmapped count is 0" *soc-unmapped* 0))

(defun test-pmc-crypto-op-se-gate ()
  (soc-reset)
  (setq *soc-ns* 0)
  ;; Clear SE status and configure RNG -> SRK op
  (w32 (+ +se+ #x010) #xFFFFFFFF)
  (w32 (+ +se+ #x014) #x200C)
  (w32 (+ +se+ #x318) 0)
  ;; Enable PMC_CRYPTO_OP SE_DISABLE (bit 0)
  (pmc-w #x0F4 1)
  (check "PMC_CRYPTO_OP SE_DISABLE set" (logand (pmc-r #x0F4) 1) 1)
  ;; Attempt SE_OPERATION START while gated -> OP_DONE (bit 4) stays 0
  (w32 (+ +se+ #x008) 1)
  (check "SE_OPERATION ignored while PMC_CRYPTO_OP SE_DISABLE=1"
         (logand (r32 (+ +se+ #x010)) #x10)
         0)
  ;; Clear PMC_CRYPTO_OP SE_DISABLE -> SE_OPERATION executes and sets OP_DONE=1
  (pmc-w #x0F4 0)
  (w32 (+ +se+ #x008) 1)
  (check "SE_OPERATION succeeds with OP_DONE=1 after clearing SE_DISABLE"
         (logand (r32 (+ +se+ #x010)) #x10)
         #x10)
  (check "crypto_op test unmapped count is 0" *soc-unmapped* 0))

(test-pmc-sec-disable-all)
(test-pmc-clamp-lifecycle)
(test-pmc-io-dpd)
(test-pmc-crypto-op-se-gate)
(format t "nx_pmc_sec_clamp: all passed~%")
