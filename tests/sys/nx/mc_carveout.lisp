;;;; mc_carveout.lisp - tests of T210 MC security carveout registers and sticky REG_CTRL locks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Verifies sticky-1 bit 0 (WRITE_ACCESS_DISABLED) on VIDEO_PROTECT, IRAM,
;;;; SEC_CARVEOUT, and MTS_CARVEOUT REG_CTRL registers in src/dev/soc/tegra/mc.lisp
;;;; (UNVERIFIED against live Switch boot).

(in-package :sys.nx.soc)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+ #xFFFFFFFF)
(defconstant +mc+ #x70019000)

(defun w32 (off v) (soc-write32 (+ +mc+ off) v +all+))
(defun r32 (off) (soc-read32 (+ +mc+ off)))

(defun test-security-cfg ()
  (soc-reset)
  (w32 #x070 #x00001234)
  (w32 #x074 #x00005678)
  (w32 #x9BC #x00009ABC)
  (check "MC_SECURITY_CFG0/1/3 rw"
         (list (r32 #x070) (r32 #x074) (r32 #x9BC))
         '(#x00001234 #x00005678 #x00009ABC)))

(defun test-carveout-locks ()
  (soc-reset)
  ;; Initial unlocked configuration for all four carveouts
  (w32 #x648 #xF8000000)
  (w32 #x64C #x00000040)
  (w32 #x65C #x40000000)
  (w32 #x660 #x40040000)
  (w32 #x670 #xF0000000)
  (w32 #x674 #x00000008)
  (w32 #x9A0 #xFC000000)
  (w32 #x9A4 #x00000010)
  (w32 #x978 #x00000001)
  (w32 #x9D4 #x00000002)
  (w32 #x9A8 #x00000003)
  (check "initial carveout config"
         (list (r32 #x648) (r32 #x64C)
               (r32 #x65C) (r32 #x660)
               (r32 #x670) (r32 #x674)
               (r32 #x9A0) (r32 #x9A4))
         '(#xF8000000 #x00000040
           #x40000000 #x40040000
           #xF0000000 #x00000008
           #xFC000000 #x00000010))
  ;; Lock VIDEO_PROTECT; verify it blocks writes while siblings stay writable
  (w32 #x650 #x00000001)
  (w32 #x648 #x11111111)
  (w32 #x64C #x22222222)
  (w32 #x650 #x00000000)
  (w32 #x65C #x40010000)
  (check "VIDEO_PROTECT sticky lock isolates IRAM"
         (list (r32 #x648) (r32 #x64C) (r32 #x650) (r32 #x65C))
         '(#xF8000000 #x00000040 #x00000001 #x40010000))
  ;; Lock IRAM; verify it blocks writes while SEC_CARVEOUT stays writable
  (w32 #x664 #x00000001)                      ; EMEM_CFG_ACCESS_CTRL, as the loader leaves it: no lock of IRAM_BOM
  (w32 #x65C #x40018000)
  (check "EMEM_CFG_ACCESS_CTRL does not lock IRAM_BOM" (r32 #x65C) #x40018000)
  (w32 #x964 #x00000001)
  (w32 #x65C #x33333333)
  (w32 #x660 #x44444444)
  (w32 #x964 #x00000000)
  (w32 #x670 #xF1000000)
  (check "IRAM sticky lock isolates SEC_CARVEOUT"
         (list (r32 #x65C) (r32 #x660) (r32 #x964) (r32 #x670))
         '(#x40018000 #x40040000 #x00000001 #xF1000000))
  ;; Lock SEC_CARVEOUT; verify it blocks writes while MTS_CARVEOUT stays writable
  (w32 #x678 #x00000001)
  (w32 #x670 #x55555555)
  (w32 #x674 #x66666666)
  (w32 #x678 #x00000000)
  (w32 #x9A0 #xFD000000)
  (check "SEC_CARVEOUT sticky lock isolates MTS_CARVEOUT"
         (list (r32 #x670) (r32 #x674) (r32 #x678) (r32 #x9A0))
         '(#xF1000000 #x00000008 #x00000001 #xFD000000))
  ;; Lock MTS_CARVEOUT; verify it blocks writes
  (w32 #x9AC #x00000001)
  (w32 #x9A0 #x77777777)
  (w32 #x9A4 #x88888888)
  (w32 #x9AC #x00000000)
  (check "MTS_CARVEOUT sticky lock"
         (list (r32 #x9A0) (r32 #x9A4) (r32 #x9AC))
         '(#xFD000000 #x00000010 #x00000001))
  ;; Verify BOM_ADR_HI registers are also locked by their carveout REG_CTRL
  (w32 #x978 #x99999999)
  (w32 #x9D4 #xAAAAAAAA)
  (w32 #x9A8 #xBBBBBBBB)
  (check "BOM_ADR_HI registers locked by carveout REG_CTRL"
         (list (r32 #x978) (r32 #x9D4) (r32 #x9A8))
         '(#x00000001 #x00000002 #x00000003))
  ;; Verify soc-reset clears locks and restores writability
  (soc-reset)
  (check "soc-reset clears carveout locks"
         (list (r32 #x650) (r32 #x964) (r32 #x678) (r32 #x9AC))
         '(0 0 0 0))
  (w32 #x648 #xA0000000)
  (w32 #x65C #x40020000)
  (w32 #x670 #xB0000000)
  (w32 #x9A0 #xC0000000)
  (check "carveouts writable after soc-reset"
         (list (r32 #x648) (r32 #x65C) (r32 #x670) (r32 #x9A0))
         '(#xA0000000 #x40020000 #xB0000000 #xC0000000))
  (check "zero unmapped accesses" *soc-unmapped* 0))

(test-security-cfg)
(test-carveout-locks)
(format t "nx_mc_carveout: all passed~%")
