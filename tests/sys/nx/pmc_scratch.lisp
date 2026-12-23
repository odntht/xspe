;;;; pmc_scratch.lisp - tests of T210 PMC powergate toggle/RO status and SEC_DISABLE sticky scratch locks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(in-package :sys.nx.soc)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+ #xFFFFFFFF)
(defun w32 (pa v) (soc-write32 pa v +all+))

(defun test-pmc-pwrgate ()
  (soc-reset)
  (check "PWRGATE_STATUS zero at reset" (soc-read32 #x7000E438) 0)
  ;; Toggle PARTID 0 (CRAIL) ON via PWRGATE_TOGGLE with START (bit 8)
  (w32 #x7000E430 (logior #x100 0))
  (check "PWRGATE_TOGGLE START auto-clears" (logand (soc-read32 #x7000E430) #x100) 0)
  (check "PWRGATE_STATUS bit 0 set after toggle ON" (soc-read32 #x7000E438) 1)
  ;; Toggle PARTID 14 (CE0) ON
  (w32 #x7000E430 (logior #x100 14))
  (check "PWRGATE_STATUS bits 0 and 14 set" (soc-read32 #x7000E438) (logior 1 (ash 1 14)))
  ;; Direct write to PWRGATE_STATUS (RO) is ignored
  (w32 #x7000E438 #xDEADBEEF)
  (check "PWRGATE_STATUS is RO (direct write ignored)" (soc-read32 #x7000E438) (logior 1 (ash 1 14)))
  ;; Toggle without START does not change status
  (w32 #x7000E430 14)
  (check "PWRGATE_TOGGLE without START leaves status unchanged" (soc-read32 #x7000E438) (logior 1 (ash 1 14)))
  ;; Toggle PARTID 0 OFF
  (w32 #x7000E430 (logior #x100 0))
  (check "PWRGATE_STATUS bit 0 cleared after second toggle" (soc-read32 #x7000E438) (ash 1 14))
  ;; REMOVE_CLAMPING_CMD self-clears
  (w32 #x7000E434 #x100)
  (check "REMOVE_CLAMPING_CMD self-clears" (soc-read32 #x7000E434) 0)
  (check "pwrgate test unmapped count is 0" *soc-unmapped* 0))

(defun test-pmc-scratch-locks ()
  (soc-reset)
  ;; SECURE_SCRATCH0 (B0h) and 1 (B4h) are R/W before locking
  (w32 #x7000E4B0 #x11223344)
  (w32 #x7000E4B4 #x55667788)
  (check "SECURE_SCRATCH0/1 read/write before lock"
         (list (soc-read32 #x7000E4B0) (soc-read32 #x7000E4B4))
         '(#x11223344 #x55667788))
  ;; SEC_DISABLE (04h) bit 4 locks SECURE_SCRATCH0 against writes, and stays set
  (w32 #x7000E404 #x10)
  (w32 #x7000E404 0)
  (check "SEC_DISABLE bit 4 is sticky-1" (soc-read32 #x7000E404) #x10)
  (w32 #x7000E4B0 #xAABBCCDD)
  (w32 #x7000E4B4 #x99AABBCC)
  (check "locked SECURE_SCRATCH0 preserves value, unlocked SECURE_SCRATCH1 updates"
         (list (soc-read32 #x7000E4B0) (soc-read32 #x7000E4B4))
         '(#x11223344 #x99AABBCC))
  ;; every lock set, the plain SCRATCH registers still take a write
  (dolist (off '(#x004 #x2C4 #x2D8 #x5B0 #x5B4 #x5B8 #x5BC #x5C0)) (w32 (+ #x7000E400 off) +all+))
  (dolist (off '(#x050 #x0AC #x0FC #x144 #x22C #x25C #x600 #x840 #x9CC)) (w32 (+ #x7000E400 off) (+ #x5C000000 off)))
  (check "no lock reaches a plain SCRATCH register"
         (loop for off in '(#x050 #x0AC #x0FC #x144 #x22C #x25C #x600 #x840 #x9CC)
               always (= (soc-read32 (+ #x7000E400 off)) (+ #x5C000000 off)))
         t)
  ;; the secure monitor's cold boot: SECURE_SCRATCH4 to 7 take a random word and give it back, then are locked;
  ;; 112 to 115 and 24 to 27 after them ([AMS] libexosphere pmc_api.cpp, InitializeRandomScratch)
  (soc-reset)
  (flet ((kept (off v) (w32 (+ #x7000E400 off) v) (= (soc-read32 (+ #x7000E400 off)) v)))
    (check "SECURE_SCRATCH4 to 7 are written and read back"
           (list (kept #x0C0 #x01020304) (kept #x0C4 #x11121314) (kept #x224 #x21222324) (kept #x228 #x31323334)) '(t t t t))
    (w32 #x7000E404 #x000FF000)
    (check "locked, they read 0" (loop for off in '(#x0C0 #x0C4 #x224 #x228) collect (soc-read32 (+ #x7000E400 off))) '(0 0 0 0))
    (check "SECURE_SCRATCH112 to 115 and 24 to 27 still take theirs"
           (loop for off in '(#xB18 #xB1C #xB20 #xB24 #x340 #x344 #x348 #x34C) always (kept off (+ #x77000000 off))) t))
  ;; SECURE_SCRATCH8 (300h) locked via SEC_DISABLE2 (2C4h) bit 0 (sticky-1)
  (w32 #x7000E700 #xCAFEBABE)
  (check "SECURE_SCRATCH8 read/write before lock" (soc-read32 #x7000E700) #xCAFEBABE)
  (w32 #x7000E6C4 1)
  (w32 #x7000E6C4 0)
  (check "SEC_DISABLE2 bit 0 is sticky-1" (soc-read32 #x7000E6C4) 1)
  (w32 #x7000E700 #xDEADC0DE)
  (check "locked SECURE_SCRATCH8 preserves value" (soc-read32 #x7000E700) #xCAFEBABE)
  ;; Reset clears sticky locks
  (soc-reset)
  (check "reset clears SEC_DISABLE and SEC_DISABLE2"
         (list (soc-read32 #x7000E404) (soc-read32 #x7000E6C4))
         '(0 0))
  (w32 #x7000E4B0 #x12345678)
  (check "SECURE_SCRATCH0 writable again after reset" (soc-read32 #x7000E4B0) #x12345678)
  (check "scratch test unmapped count is 0" *soc-unmapped* 0))

(test-pmc-pwrgate)
(test-pmc-scratch-locks)
(format t "nx_pmc_scratch: all passed~%")
