;;;; mmu.lisp - Starlet (ARM926EJ-S) ARMv5TEJ 2-level MMU & 64-entry direct-mapped TLB.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Implements ARMv5TEJ / ARM926EJ-S short-descriptor 2-level page table walk when
;;;; CP15 SCTLR bit 0 (M, MMU enable) is set (UNVERIFIED live):
;;;;   - L1 table at (TTBR0 & FFFFC000h) | ((VA >> 20) << 2):
;;;;       type 2: 1 MiB Section         -> (L1 & FFF00000h) | (VA & 000FFFFFh)
;;;;       type 1: Coarse L2 table at (L1 & FFFFFC00h) | (((VA >> 12) & FFh) << 2):
;;;;                 type 1: 64 KiB Large page -> (L2 & FFFF0000h) | (VA & 0000FFFFh)
;;;;                 type 2/3: 4 KiB Small / Extended Small page -> (L2 & FFFFF000h) | (VA & 00000FFFh)
;;;;       type 0 or domain 00/10 (no-access): record DFSR/IFSR & FAR and raise Data/Prefetch abort.
;;;;   - 64-entry direct-mapped 4 KiB software TLB flushed on CP15 c8 / TTBR0 / DACR / SCTLR write.
;;;;   - Zero overhead when SCTLR.M = 0 (identity VA -> PA).

(in-package :sys.wii.lle)

(defconstant +starlet-tlb-size+ 64)
(defconstant +starlet-tlb-mask+ 63)

(declaim (type u64 *starlet-mmu-faults*)
         (type (simple-array u8 (64)) *starlet-tlb-valid*)
         (type (simple-array u32 (64)) *starlet-tlb-vpage* *starlet-tlb-ppage*))

(defparameter *starlet-mmu-faults* 0)
(defparameter *starlet-tlb-valid* (make-array 64 :element-type 'u8 :initial-element 0))
(defparameter *starlet-tlb-vpage* (make-array 64 :element-type 'u32 :initial-element 0))
(defparameter *starlet-tlb-ppage* (make-array 64 :element-type 'u32 :initial-element 0))

(defun starlet-tlb-flush ()
  "Invalidate all entries in Starlet's software TLB."
  (dotimes (i +starlet-tlb-size+)
    (setf (aref *starlet-tlb-valid* i) 0))
  nil)

(defun starlet-mmu-ptw-read32 (pa sram)
  "Read a 32-bit little-endian page-table descriptor from physical address PA (MEM1, MEM2, or Starlet SRAM)."
  (declare (type u32 pa)
           (type (simple-array u8 (#x18000)) sram))
  (let ((a (logand pa #xFFFFFFFC)))
    (declare (type u32 a))
    (cond
      ((or (and (< a +mem1-size+) (<= (+ a 4) +mem1-size+))
           (and (>= a +mem2-base+) (<= (+ a 4) (+ +mem2-base+ +mem2-size+))))
       (logior (sys.gc::gc-read8 a)
               (ash (sys.gc::gc-read8 (wrap 32 (+ a 1))) 8)
               (ash (sys.gc::gc-read8 (wrap 32 (+ a 2))) 16)
               (ash (sys.gc::gc-read8 (wrap 32 (+ a 3))) 24)))
      ((and (>= a #x0D400000) (<= (+ a 4) #x0D418000))
       (let ((o (- a #x0D400000)))
         (declare (type u32 o))
         (logior (aref sram o)
                 (ash (aref sram (+ o 1)) 8)
                 (ash (aref sram (+ o 2)) 16)
                 (ash (aref sram (+ o 3)) 24))))
      ((and (>= a #xFFFE0000) (< (logand (if (/= (logand sys.gc::*hw-srnprot* #x20) 0) (logxor a #x10000) a) #x1FFFF) #x18000))
       (let* ((off a) (o (logand (if (/= (logand sys.gc::*hw-srnprot* #x20) 0) (logxor a #x10000) a) #x1FFFF)))
         (declare (type u32 off o))
         (logior (aref sram o)
                 (ash (aref sram (+ o 1)) 8)
                 (ash (aref sram (+ o 2)) 16)
                 (ash (aref sram (+ o 3)) 24))))
      (t 0))))

(defun x-desc (cpu w)
  (declare (type arm cpu) (type u32 w))
  (if (/= (logand (aref (arm-cp15 cpu) +cp15-control+) #x80) 0)
      (logior (ash (logand w #xFF) 24) (ash (logand (ash w -8) #xFF) 16) (ash (logand (ash w -16) #xFF) 8) (logand (ash w -24) #xFF))
      w))
(defun starlet-mmu-fault (cpu va fsr fetch-p)
  "Record ARM926EJ-S MMU fault in CP15 DFSR/IFSR & FAR and raise Data/Prefetch abort; -> -1."
  (declare (type arm cpu) (type u32 va fsr) (type u8 fetch-p))
  (setf (aref (arm-cp15 cpu) +cp15-far+) va)
  (if (= fetch-p 1)
      (progn
        (setf (aref (arm-cp15 cpu) +cp15-ifsr+) fsr)
        (setf (arm-exc cpu) +exc-breakpoint+))
      (progn
        (setf (aref (arm-cp15 cpu) +cp15-dfsr+) fsr)
        (setf (arm-exc cpu) +exc-alignment+)))
  (setq *starlet-mmu-faults* (+ *starlet-mmu-faults* 1))
  -1)

(defun starlet-mmu-translate (cpu sram va fetch-p)
  "Translate Starlet virtual address VA using ARM926EJ-S 2-level MMU.
Returns translated 32-bit PA as s64 (>= 0), or -1 on translation/domain fault."
  (declare (type arm cpu)
           (type (simple-array u8 (#x18000)) sram)
           (type u32 va)
           (type u8 fetch-p))
  (let ((sctlr (aref (arm-cp15 cpu) +cp15-control+)))
    (declare (type u32 sctlr))
    (if (= (logand sctlr 1) 0)
        va
        (let* ((vpn (ash va -12))
               (idx (logand vpn +starlet-tlb-mask+)))
          (declare (type u32 vpn idx))
          (if (and (= (aref *starlet-tlb-valid* idx) 1)
                   (= (aref *starlet-tlb-vpage* idx) vpn))
              (logior (ash (aref *starlet-tlb-ppage* idx) 12) (logand va #xFFF))
              (let* ((ttbr0 (logand (aref (arm-cp15 cpu) +cp15-ttbr0+) #xFFFFC000))
                     (l1-pa (logior ttbr0 (ash (ash va -20) 2)))
                     (l1 (x-desc cpu (starlet-mmu-ptw-read32 l1-pa sram)))
                     (l1-type (logand l1 3))
                     (domain (logand (ash l1 -5) #xF))
                     (dacr (aref (arm-cp15 cpu) +cp15-dacr+))
                     (dom-acc (logand (ash dacr (- (ash domain 1))) 3)))
                (declare (type u32 ttbr0 l1-pa l1 l1-type domain dacr dom-acc))
                (cond
                  ;; Type 2: 1 MiB Section
                  ((= l1-type 2)
                   (if (or (= dom-acc 0) (= dom-acc 2))
                       (starlet-mmu-fault cpu va (logior (ash domain 4) #x09) fetch-p)
                       (let ((pa (logior (logand l1 #xFFF00000) (logand va #x000FFFFF))))
                         (declare (type u32 pa))
                         (setf (aref *starlet-tlb-valid* idx) 1
                               (aref *starlet-tlb-vpage* idx) vpn
                               (aref *starlet-tlb-ppage* idx) (ash pa -12))
                         pa)))
                  ;; Type 1: Coarse L2 page table (256 x 4B entries)
                  ((= l1-type 1)
                   (let* ((l2-pa (logior (logand l1 #xFFFFFC00)
                                         (ash (logand (ash va -12) #xFF) 2)))
                          (l2 (x-desc cpu (starlet-mmu-ptw-read32 l2-pa sram)))
                          (l2-type (logand l2 3)))
                     (declare (type u32 l2-pa l2 l2-type))
                     (cond
                       ((= l2-type 0)
                        (starlet-mmu-fault cpu va (logior (ash domain 4) #x07) fetch-p))
                       ((or (= dom-acc 0) (= dom-acc 2))
                        (starlet-mmu-fault cpu va (logior (ash domain 4) #x0B) fetch-p))
                       ((= l2-type 1)
                        ;; 64 KiB Large page
                        (let ((pa (logior (logand l2 #xFFFF0000) (logand va #x0000FFFF))))
                          (declare (type u32 pa))
                          (setf (aref *starlet-tlb-valid* idx) 1
                                (aref *starlet-tlb-vpage* idx) vpn
                                (aref *starlet-tlb-ppage* idx) (ash pa -12))
                          pa))
                       (t
                        ;; Type 2 (4 KiB Small page) or Type 3 (Extended Small page)
                        (let ((pa (logior (logand l2 #xFFFFF000) (logand va #x00000FFF))))
                          (declare (type u32 pa))
                          (setf (aref *starlet-tlb-valid* idx) 1
                                (aref *starlet-tlb-vpage* idx) vpn
                                (aref *starlet-tlb-ppage* idx) (ash pa -12))
                          pa)))))
                  ;; Type 0 (or unsupported Type 3): Section Translation Fault
                  (t
                   (starlet-mmu-fault cpu va #x05 fetch-p)))))))))
