;;;; bios7.lisp - the HLE BIOS7: the ARM7's interrupt entry and software interrupts, for an ARM7 that runs its program.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No BIOS7 image is read: as the ARM9's (bios.lisp), the BIOS is the
;;;; machine's. The ARM7 (arm7cpu.lisp) takes its exceptions to the vectors
;;;; at 0 and gives every pc below 4000h to BIOS7-CALL, while *CPU* is its
;;;; state and the board's interrupt controller its own (src/sys/gbads):
;;;;
;;;; - 18h, the IRQ vector: src/sys/gbads/bios.lisp's stub with the ARM7's
;;;;   places, the handler the game left at 0380FFFCh, R0 04000000h, the
;;;;   return 138h (GBATEK "DS BIOS Functions" *(unverified)*).
;;;; - 08h, the SWI vector: the call's number from the instruction, as the
;;;;   ARM9's. Halt (06h) and CustomHalt (1Fh, R2 HALTCNT's value) halt the
;;;;   ARM7 until IE AND IF; IntrWait (04h) and VBlankIntrWait (05h) wait as
;;;;   the ARM9's do, with the flags the handler keeps at 0380FFF8h, their
;;;;   loop at 348h, the return at 170h; WaitByLoop (03h) waits 4 bus cycles a
;;;;   loop *(unverified)*. Div (09h), CpuSet (0Bh), CpuFastSet (0Ch), Sqrt
;;;;   (0Dh), BitUnPack (10h), the decompressors (11h-15h) are the board's
;;;;   (src/sys/gbads/bios.lisp), GetCRC16 (0Eh) the ARM9's (BIOS-CRC16),
;;;;   IsDebugger (0Fh) 0, SoundBias (08h) SOUNDBIAS at once (0 or 200h).
;;;;   GetSineTable (1Ah), GetPitchTable (1Bh) and GetVolumeTable (1Ch), which
;;;;   the SDK's sound driver plays by, give the entry R0 of their table
;;;;   (bios7tab.lisp); past its end, where GBATEK says that the console
;;;;   "returns garbage", 0, and that is said once. SoftReset, Sleep,
;;;;   GetBootProcs and the numbers the BIOS7 does not have are said once each
;;;;   and return.

(in-package :sys.nds)

(defconstant +bios7-swi-entry+ #x0008)
(defconstant +bios7-irq-return+ #x0138)
(defconstant +bios7-swi-return+ #x0170)
(defconstant +bios7-intr-wait+ #x0348)

(defun bios-crc16 (crc at n)
  "GetCRC16: the CRC-16 (polynomial A001h, reflected) from CRC over the N bytes at AT"
  (declare (type u32 crc at n))
  (let ((c (logand crc #xFFFF)))
    (declare (type u32 c))
    (dotimes (i n)
      (setq c (logxor c (cr8 (wrap 32 (+ at i)))))
      (dotimes (b 8) (setq c (if (logbitp 0 c) (logxor (ash c -1) #xA001) (ash c -1)))))
    c))

(define-swi-hook-macro defnds7-swi
  :abi :aapcs32
  :at +bios7-swi-entry+
  :selector :imm
  :selector-mask #xFF
  :prefix "NDS7/SWI-"
  :package :sys.nds
  :outcomes (:go :wait)
  :cpu-sym nil
  :arg-type u32
  :return-value t
  :reg-form (lambda (idx) `(gr ,idx))
  :stack-form (lambda (off) `(cr32 (wrap 32 (+ (gr 13) ,off)))))

(defnds7-swi #x03 "BIOS7::WaitByLoop" :ret :void :args ((count :u32))
  (setq *arm7-cycles* (+ *arm7-cycles* (* 4 count))) 0)

(defnds7-swi #x04 "BIOS7::IntrWait" :ret :void :args ((discard :u32) (flags :u32)) :outcomes (:wait)
  (bios-wait-enter)
  (setf (arm-pc *arm7*) +bios7-intr-wait+)
  (setq *arm7-halted* 1)
  (when (/= discard 0) (intr-check))
  (setq *ime* 1)
  1)

(defnds7-swi #x05 "BIOS7::VBlankIntrWait" :ret :void :args () :outcomes (:wait)
  (setf (gr 0) 1 (gr 1) 1)
  (bios-wait-enter)
  (setf (arm-pc *arm7*) +bios7-intr-wait+)
  (setq *arm7-halted* 1)
  (intr-check)
  (setq *ime* 1)
  1)

(defnds7-swi #x06 "BIOS7::Halt" :ret :void :args ()
  (setq *arm7-halted* 1) 0)

(defnds7-swi #x08 "BIOS7::SoundBias" :ret :void :args ((level :u32))
  (spu-write 16 #x04000504 (if (= level 0) 0 #x200)) 0)

(defnds7-swi #x09 "BIOS7::Div" :ret :i32 :args ((num :i32) (den :i32)) :clobbers ("R0" "R1" "R3")
  (bios-div (sext 32 num) (sext 32 den)) 0)

(defnds7-swi #x0B "BIOS7::CpuSet" :ret :void :args ((src :addr) (dst :addr) (cnt :u32))
  (bios-cpu-set src dst cnt 0) 0)

(defnds7-swi #x0C "BIOS7::CpuFastSet" :ret :void :args ((src :addr) (dst :addr) (cnt :u32))
  (bios-cpu-set src dst cnt 1) 0)

(defnds7-swi #x0D "BIOS7::Sqrt" :ret :u32 :args ((x :u32))
  (setf (gr 0) (bios-sqrt x)) 0)

(defnds7-swi #x0E "BIOS7::GetCRC16" :ret :u32 :args ((crc :u32) (at :addr) (n :u32))
  (setf (gr 0) (bios-crc16 crc at n)) 0)

(defnds7-swi #x0F "BIOS7::IsDebugger" :ret :u32 :args ()
  (setf (gr 0) 0) 0)

(defnds7-swi #x10 "BIOS7::BitUnPack" :ret :void :args ((src :addr) (dst :addr) (info :addr))
  (bios-bit-unpack src dst info) 0)

(defnds7-swi #x11 "BIOS7::LZ77UnCompWram" :ret :void :args ((src :addr) (dst :addr))
  (bios-lz77 src dst 0) 0)

(defnds7-swi #x12 "BIOS7::LZ77UnCompVram" :ret :u32 :args ((src :addr) (dst :addr))
  (bios-lz77 src dst 1) (setf (gr 0) (ash (cr32 src) -8)) 0)

(defnds7-swi #x13 "BIOS7::HuffUnComp" :ret :u32 :args ((src :addr) (dst :addr))
  (bios-huffman src dst) (setf (gr 0) (ash (cr32 src) -8)) 0)

(defnds7-swi #x14 "BIOS7::RLUnCompWram" :ret :void :args ((src :addr) (dst :addr))
  (bios-run-length src dst 0) 0)

(defnds7-swi #x15 "BIOS7::RLUnCompVram" :ret :u32 :args ((src :addr) (dst :addr))
  (bios-run-length src dst 1) (setf (gr 0) (ash (cr32 src) -8)) 0)

(defun bios7-past-table (number index n)
  "sound call NUMBER with an INDEX past the N entries of its table -> 0"
  (declare (type u32 number index n))
  (when (once 59)
    (say 0 "bios7: SWI " (hex number 2) " asks for entry " (udec index) " of " (udec n)
         ": 0 given, where the console gives garbage"))
  0)

(defnds7-swi #x1A "BIOS7::GetSineTable" :ret :u32 :args ((index :u32))
  (setf (gr 0) (if (< index 64) (aref *bios7-sine-table* index) (bios7-past-table #x1A index 64))) 0)

(defnds7-swi #x1B "BIOS7::GetPitchTable" :ret :u32 :args ((index :u32))
  (setf (gr 0) (if (< index 768) (aref *bios7-pitch-table* index) (bios7-past-table #x1B index 768))) 0)

(defnds7-swi #x1C "BIOS7::GetVolumeTable" :ret :u32 :args ((index :u32))
  (setf (gr 0) (if (< index 724) (aref *bios7-volume-table* index) (bios7-past-table #x1C index 724))) 0)

(defnds7-swi #x1F "BIOS7::CustomHalt" :ret :void :args ((r0 :u32) (r1 :u32) (haltcnt :u32))
  (haltcnt-write (ldb (byte 2 6) haltcnt)) 0)

(define-swi-dispatch bios7-swi
  :abi :aapcs32
  :at +bios7-swi-entry+
  :mask #xFF
  :cpu-sym nil
  :num-sym number
  :return-value t
  :doc "the ARM7's call NUMBER, on its registers -> 1 when it waits (its frames made), else 0"
  :prologue ((setq *bios-calls* (+ *bios-calls* 1)))
  :otherwise ((setq *bios-unknown* (+ *bios-unknown* 1) *bios-unknown-last* number)
              (when (once (+ 24 (logand number 15)))
                (say 0 "bios7: SWI " (hex number 2) " is not described: it returns at once, the registers as they were"))
              0))

(defun bios7-call (pc)
  (declare (type u32 pc))
  (case pc
    (#x18 (bios-irq-enter) t)
    (#x138 (bios-irq-return) t)                ; +BIOS7-IRQ-RETURN+
    (#x08
     (let* ((back (gr 14)) (thumb (logbitp 5 (cpu-spsr)))
            (number (if thumb (logand (cr16 (- back 2)) #xFF) (ldb (byte 8 16) (cr32 (- back 4))))))
       (declare (type u32 back number))
       (when (= (bios7-swi number) 0)
         (cpu-cpsr-set (cpu-spsr))
         (setf (arm-pc *arm7*) back)))
     t)
    (#x348                                     ; +BIOS7-INTR-WAIT+
     (if (/= (intr-check) 0) (bios-wait-return) (setq *arm7-halted* 1))
     t)
    (#x170 (bios-wait-return) t)               ; +BIOS7-SWI-RETURN+
    (t nil)))
