;;;; openrom.lisp - our stand-in for the open half of the 3DS's boot ROMs, and the state in which they leave a FIRM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A FIRM given with no boot ROM (--boot9, --boot11) still needs what the
;;;; ROMs' lower halves, which stay readable, do for it: both CPUs' vectors
;;;; are there, core 1 waits there, and programs call functions there. This
;;;; is our own code for them, written from what open programs say they do;
;;;; no byte of a ROM was read or compared. A cold start needs the ROMs.
;;;;
;;;;   boot9 (FFFF0000h)
;;;;   04h-1Ch  the vectors, to the ARM9's memory: IRQ 08000000h, FIQ +8,
;;;;            SWI +10h, undefined +18h, prefetch abort +20h, data abort
;;;;            +28h ([FASTBOOT3DS] source/arm9/start.s)
;;;;   198h     wait R0 cycles; 374h copy R2 bytes from R0 to R1; 6ECh the
;;;;            interrupts off -> the old I bit; 700h the I bit back; 798h,
;;;;            7B0h, 7C8h the data cache on, off, as R0 says -> its old
;;;;            bit; A5Ch, A74h, A8Ch the instruction cache; 7F0h ... AC0h
;;;;            the caches cleaned or invalidated; C38h, C48h the
;;;;            protection unit on, off; C58h CP15 as at reset, the TCMs on
;;;;            ([GODMODE9] common/bfn.h; 374h arm9/source/system/bootfirm.s)
;;;;   boot11 (0, 10000h, FFFF0000h)
;;;;   04Ch     cores 1-3: wait for the software interrupt with the core's
;;;;            number, then go to the address at 1FFFFFDCh ([GODMODE9]
;;;;            arm11/source/system/sys.c, [FASTBOOT3DS]
;;;;            source/arm11/system.c)
;;;;   1288h ...  the functions above at other addresses (bfn.h)
;;;;   04h-1Ch  the vectors, to 1FFFFFA0h in the ARM9's order
;;;;            *(unverified: the order; every program here sets its own)*
;;;;
;;;; There is no cache here, so what cleans one only returns. The rest of
;;;; each half is an undefined instruction, and the loop (loop.lisp) names
;;;; the address that a program called and stops: bfn.h's cpuSet and cpuCpy
;;;; are left out so, since it does not say what they count.

(in-package :sys.ctr.lle)

(declaim (type u8 *openrom-9* *openrom-11*))
(defparameter *openrom-9* 0)            ; 1: the memory at +BOOT9+ is our stand-in
(defparameter *openrom-11* 0)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ro (name &rest fields)
    "the word of A32 instruction NAME, always (cond 1110) unless FIELDS say"
    (apply #'isa-encode 'isa.a32::a32 (intern (symbol-name name) :isa.a32) (append fields '(:cond 14))))

  ;; the short words of this file: registers and immediates as numbers (an immediate is A32's: rotation << 8 | byte)
  (defun ro-ret () (ro 'bx-a1 :rm 14))
  (defun ro-mov (rd imm) (ro 'mov-i-a1 :rd rd :imm12 imm))
  (defun ro-ldr (rt rn off) (ro 'ldr-i-a1 :p 1 :u 1 :rn rn :rt rt :imm12 off))
  (defun ro-str (rt rn off) (ro 'str-i-a1 :p 1 :u 1 :rn rn :rt rt :imm12 off))
  (defun ro-b (cond words) (ro 'b-a1 :cond cond :imm24 (- words 2)))        ; to this word + WORDS
  (defun ro-control (rt) (ro 'mrc-a1 :crn 1 :rt rt :coproc 1))              ; mrc p15, 0, rt, c1, c0, 0
  (defun ro-set-control (rt) (ro 'mcr-a1 :crn 1 :rt rt :coproc 1))

  (defun ro-bit (how bit)
    "a bit of the control register set (:on), cleared (:off) or as R0 says (:as); R0 := its old value"
    `(,(ro-control 1)
      ,@(ecase how
          (:on (list (ro 'orr-i-a1 :rn 1 :rd 2 :imm12 bit)))
          (:off (list (ro 'bic-i-a1 :rn 1 :rd 2 :imm12 bit)))
          (:as (list (ro 'cmp-i-a1 :rn 0)
                     (ro 'bic-i-a1 :cond 0 :rn 1 :rd 2 :imm12 bit)
                     (ro 'orr-i-a1 :cond 1 :rn 1 :rd 2 :imm12 bit))))
      ,(ro-set-control 2)
      ,(ro 'and-i-a1 :rn 1 :rd 0 :imm12 bit)
      ,(ro-ret)))

  (defun ro-vectors (irq)
    "ldr pc, [pc, #..] for the six vectors at 04h-1Ch, their targets after them at 20h; the reset is not ours"
    (let ((to '((#x04 #x18) (#x08 #x10) (#x0C #x20) (#x10 #x28) (#x18 #x00) (#x1C #x08))))
      `((#x04 ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 15 :imm12 (- #x20 #x0C)) ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 15 :imm12 (- #x24 #x10))
              ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 15 :imm12 (- #x28 #x14)) ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 15 :imm12 (- #x2C #x18)))
        (#x18 ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 15 :imm12 (- #x30 #x20)) ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 15 :imm12 (- #x34 #x24)))
        (#x20 ,@(mapcar (lambda (v) (+ irq (second v))) to)))))

  (defun ro-common (wait off-i back-i cache maintenance)
    "what both ROMs have, at each one's addresses: CACHE the data and the instruction cache's three functions"
    `((,wait ,(ro 'sub-i-a1 :s 1 :rn 0 :rd 0 :imm12 4) ,(ro-b 12 -1) ,(ro-ret))       ; subs r0, #4; bgt
      (,off-i ,(ro 'mrs-a1 :rd 1) ,(ro 'and-i-a1 :rn 1 :rd 0 :imm12 #x80)
              ,(ro 'orr-i-a1 :rn 1 :rd 1 :imm12 #x80) ,(ro 'msr-r-a1 :mask 1 :rn 1) ,(ro-ret))
      (,back-i ,(ro 'mrs-a1 :rd 1) ,(ro 'bic-i-a1 :rn 1 :rd 1 :imm12 #x80)
               ,(ro 'orr-r-a1 :rn 1 :rd 1 :rm 0) ,(ro 'msr-r-a1 :mask 1 :rn 1) ,(ro-ret))
      ,@(loop for (on off as) in cache for bit in '(#x004 #xA01)                      ; bits 2 and 12
              collect `(,on ,@(ro-bit :on bit)) collect `(,off ,@(ro-bit :off bit)) collect `(,as ,@(ro-bit :as bit)))
      ,@(loop for at in maintenance collect `(,at ,(ro-ret)))))

  (defparameter *ro-boot9*
    `(,@(ro-vectors #x08000000)
      ,@(ro-common #x198 #x6EC #x700 '((#x798 #x7B0 #x7C8) (#xA5C #xA74 #xA8C))
                   '(#x7F0 #x7FC #x830 #x868 #x884 #x8A8 #x96C #xAB4 #xAC0))
      (#x374 ,(ro 'sub-i-a1 :s 1 :rn 2 :rd 2 :imm12 4)                                ; subs r2, #4
             ,(ro 'ldr-i-a1 :cond 5 :u 1 :rn 0 :rt 3 :imm12 4)                        ; ldrpl r3, [r0], #4
             ,(ro 'str-i-a1 :cond 5 :u 1 :rn 1 :rt 3 :imm12 4)                        ; strpl r3, [r1], #4
             ,(ro-b 5 -3) ,(ro-ret))
      (#xC38 ,(ro-control 1) ,(ro 'orr-i-a1 :rn 1 :rd 1 :imm12 1) ,(ro-set-control 1) ,(ro-ret))
      (#xC48 ,(ro-control 1) ,(ro 'bic-i-a1 :rn 1 :rd 1 :imm12 1) ,(ro-set-control 1) ,(ro-ret))
      (#xC58 ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 1 :imm12 4) ,(ro-set-control 1) ,(ro-ret) #x00052078)))

  (defparameter *ro-boot11*
    `(,@(ro-vectors #x1FFFFFA0)
      ,@(ro-common #x1A38 #x1AC4 #x1AD8 '((#x1288 #x12A0 #x12B8) (#x13F4 #x140C #x1424))
                   '(#x12E0 #x12EC #x1320 #x1358 #x1374 #x1398 #x13C0 #x13E8 #x144C #x1458 #x1490 #x14F4))
      (#x4C ,(ro 'cps-a1 :imod 3 :m 1 :a 1 :i 1 :f 1 :mode #x13)
            ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 1 :imm12 (- #x90 #x58))
            ,(ro-mov 0 1) ,(ro-str 0 1 0) ,(ro-mov 0 #xF0) ,(ro-str 0 1 4)            ; its interface on, no priority masked
            ,(ro 'mrc-a1 :rt 2 :coproc 1 :opc2 5) ,(ro 'and-i-a1 :rn 2 :rd 2 :imm12 3) ; its number
            ,(ro 'wfi-a1) ,(ro-ldr 0 1 #xC) ,(ro-str 0 1 #x10)                        ; acknowledged, ended
            ,(ro 'bic-i-a1 :rn 0 :rd 0 :imm12 #xB07)                                  ; less the sender, bits 10-12
            ,(ro 'cmp-r-a1 :rn 0 :rm 2) ,(ro-b 1 -5)
            ,(ro 'ldr-l-a1 :p 1 :u 1 :rt 3 :imm12 (- #x94 #x8C)) ,(ro-ldr 15 3 0)
            )
      (#x90 #x17E00100 #x1FFFFFDC))))

(defmacro ro-write (base clauses)
  "CLAUSES' words at BASE, udf #0 in every other word of its open half"
  `(progn
     (dotimes (i #x2000) (mem-write 32 (+ ,base (* i 4)) ,(ro 'udf-a1) :le))
     ,@(loop for (at . words) in (symbol-value clauses)
             append (loop for w in words for a from at by 4
                          collect `(mem-write 32 (+ ,base ,a) ,(ldb (byte 32 0) w) :le)))))

(defun openrom-9 ()
  (ro-write +boot9+ *ro-boot9*)
  (setq *openrom-9* 1)
  nil)
(defun openrom-11 ()
  (ro-write +boot11+ *ro-boot11*)
  (setq *openrom-11* 1)
  nil)

(defun openrom-gap-p (arm9-p pc)
  "is PC in the part of our stand-in that has no function of ours? (asked where an undefined instruction stopped a CPU)"
  (declare (type u8 arm9-p) (type u32 pc))
  (if (= arm9-p 1)
      (and (= *openrom-9* 1) (>= pc #xFFFF0000))
      (and (= *openrom-11* 1) (or (>= pc #xFFFF0000) (< pc #x20000)))))

;;;; ---- a FIRM's start ------------------------------------------------------------------------------------------
;;;; As a boot manager starts one ([GODMODE9] arm9/source/system/bootfirm.s, "Boot state"; [FASTBOOT3DS]
;;;; source/arm9/firm.c passes the same three registers): both CPUs in Supervisor mode, A32, IRQ and FIQ masked; the
;;;; ARM9's protection unit and caches off, its TCMs on, its vectors high; R0 1, R1 27FFFE00h (argv: one path, at
;;;; 27FFFF00h), R2 3BEEFh. The path is what a FIRM on the SD card would be told; the file itself is the host's.
;;;; Core 1 is in boot11's wait. Of the interrupt controller, programs rely on what boot11 left: the distributor on
;;;; and no priority masked (fastboot3DS and libn3ds wait for interrupt 88 having set neither). The OTP and the ROMs'
;;;; upper halves are locked: fastboot3DS (start.s, checkSuperhax) takes a SYSPROT9 of 0 for a console whose start was
;;;; taken over.

(defconstant +firm-argv+ #x27FFFE00)
(defconstant +firm-path+ #x27FFFF00)

(defmacro firm-path (at string)
  `(progn ,@(loop for c across string for i from 0
                  collect `(mem-write 8 (+ ,at ,i) ,(char-code c)))
          (mem-write 8 (+ ,at ,(length string)) 0)))

(defun firm-start (entry11 entry9)
  (declare (type u32 entry11 entry9))
  (firm-path +firm-path+ "sdmc:/boot.firm")
  (mem-write 32 +firm-argv+ +firm-path+ :le)
  (setf (arm-pc *arm11-0*) entry11 (arm-cpsr *arm11-0*) #xD3 (arm-halted *arm11-0*) 0
        (arm-pc *arm11-1*) #x1004C (arm-cpsr *arm11-1*) #xD3 (arm-halted *arm11-1*) 0
        (arm-pc *arm9*) entry9 (arm-cpsr *arm9*) #xD3 (arm-halted *arm9*) 0
        (aref (arm-cp15 *arm9*) +cp15-control+) #x00052078 (arm-vbase *arm9*) #xFFFF0000
        (aref (arm-r *arm9*) 0) 1 (aref (arm-r *arm9*) 1) +firm-argv+ (aref (arm-r *arm9*) 2) #x3BEEF)
  (gic-dist-write *gic* 0 0 0 1 #xFFFFFFFF)
  (gic-cpu-write *gic* 0 0 4 #xF0 #xFFFFFFFF)
  (setq *cfg9-sysprot9* 3 *cfg9-sysprot11* 1 *bus-master* 0)
  nil)
