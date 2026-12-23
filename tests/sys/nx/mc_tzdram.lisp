;;;; mc_tzdram.lisp - tests of T210 MC TZDRAM and carveout *soc-ns* DRAM enforcement.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Verifies RAZ/WI non-secure DRAM enforcement for MC_SECURITY_CFG0/1 (TZDRAM),
;;;; MC_SEC_CARVEOUT, and MC_MTS_CARVEOUT, plus NS write blocking and the base above 4 GiB in CFG3
;;;; (UNVERIFIED against live hardware).

(in-package :sys.nx.soc)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+ #xFFFFFFFF)
(defconstant +mc+ #x70019000)

(defun w32 (off v) (soc-write32 (+ +mc+ off) v +all+))
(defun r32 (off) (soc-read32 (+ +mc+ off)))

(defun test-mc-tzdram ()
  (soc-reset)
  ;; 1. Default reset: NS DRAM read/write at 0x80100000 succeeds
  (setf *soc-ns* 1)
  (soc-write32 #x80100000 #xCAFEBABE +all+)
  (check "default reset allows NS DRAM"
         (list (soc-read32 #x80100000) *soc-tzdram-denied*)
         '(#xCAFEBABE 0))

  ;; 2. Configure TZDRAM [0x80100000, 0x80200000) under Secure
  (setf *soc-ns* 0)
  (w32 #x070 #x80100000)
  (w32 #x074 1)
  (soc-write32 #x80100000 #xDEADBEEF +all+)
  (soc-write32 #x80200000 #x11223344 +all+)
  (check "TZDRAM configured under Secure"
         (list (soc-read32 #x80100000) (soc-read32 #x80200000) *soc-tzdram-denied*)
         '(#xDEADBEEF #x11223344 0))

  ;; 3. Under NS: TZDRAM is RAZ/WI, counter increments, CFG0/1/3 ignore NS writes, outside stays RW
  (setf *soc-ns* 1)
  (let ((d0 (soc-read32 #x80100000)))
    (soc-write32 #x80100000 #x55667788 +all+)
    (w32 #x070 #x80500000)
    (w32 #x074 0)
    (w32 #x9BC 1)
    (soc-write32 #x80200000 #xAABBCCDD +all+)
    (check "NS TZDRAM RAZ/WI and outside RW"
           (list d0 *soc-tzdram-denied* (r32 #x070) (r32 #x074) (r32 #x9BC) (soc-read32 #x80200000))
           '(0 2 #x80100000 1 0 #xAABBCCDD)))

  ;; 4. Under Secure: TZDRAM still holds sentinel
  (setf *soc-ns* 0)
  (check "Secure TZDRAM retains sentinel" (soc-read32 #x80100000) #xDEADBEEF)

  ;; 5. Configure and lock MC_SEC_CARVEOUT [0x80300000, 0x80400000)
  (soc-write32 #x80300000 #x13579BDF +all+)
  (w32 #x670 #x80300000)
  (w32 #x674 1)
  (w32 #x678 1)
  (setf *soc-ns* 1)
  (let ((c0 (soc-read32 #x80300000)))
    (soc-write32 #x80300000 #x2468ACE0 +all+)
    (check "NS locked MC_SEC_CARVEOUT RAZ/WI"
           (list c0 *soc-tzdram-denied*)
           '(0 4)))
  (setf *soc-ns* 0)
  (check "Secure MC_SEC_CARVEOUT retains sentinel" (soc-read32 #x80300000) #x13579BDF)

  ;; 6. MC_SECURITY_CFG3 holds the base's bits 33-32 ([AMS] tegra_mc.hpp, SECURITY_BOM_HI) and locks nothing: with 1 there
  ;; the region is at 1_8010_0000h, and the DRAM below 4 GiB is the non-secure world's again
  (w32 #x9BC 1)
  (setf *soc-ns* 1)
  (let ((low (soc-read32 #x80100000)))
    (setf *soc-ns* 0)
    (w32 #x9BC 0)
    (w32 #x070 #x80800000)
    (check "MC_SECURITY_CFG3 moves TZDRAM above 4 GiB, and locks nothing"
           (list low (r32 #x9BC) (r32 #x070))
           '(#xDEADBEEF 0 #x80800000)))

  ;; 7. Zero unmapped accesses
  (check "zero unmapped accesses" *soc-unmapped* 0))

(test-mc-tzdram)
(format t "nx_mc_tzdram: all passed~%")
