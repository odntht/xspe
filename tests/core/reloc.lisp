;;;; reloc.lisp - ABI relocation facts and DEFINSN-derived patchers across A64, RV64, PPC64 (src/core/reloc.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors

(in-package :core)

;; 1. Dump every resolved relocation's derived mask, match, clear-mask, reach, alignment and live-patchability
(dolist (spec '((aapcs64 isa.a64::a64)
                (lp64d isa.rv64::rv64)
                (ppc64-elf isa.ppc::ppu)
                (ppc64-elfv2 isa.ppc::ppu)))
  (let ((abi-nm (first spec)) (isa-sym (second spec)))
    (format t "~(~A~) (elf machine=~D abs64=~D call=~D addr=~D~@[ addr-lo=~D~] pad=#x~X):~%"
            abi-nm
            (abi-reloc-elf abi-nm :machine)
            (abi-reloc-elf abi-nm :abs64)
            (abi-reloc-elf abi-nm :call-reloc)
            (abi-reloc-elf abi-nm :addr-reloc)
            (abi-reloc-elf abi-nm :addr-lo-reloc)
            (abi-reloc-elf abi-nm :pad-byte))
    (dolist (e (abi-relocs abi-nm))
      (let ((r (reloc-resolve e isa-sym)))
        (unless (stringp (getf r :ref))
          (error "reloc ~S on ~S lacks :ref" (getf r :name) abi-nm))
        (format t "  ~(~A~) (~(~A~)): mask=#x~8,'0X match=#x~8,'0X clear=#x~8,'0X reach=[~D,~D] align=~D live=~(~A~)~%"
                (getf r :name) (getf r :role)
                (getf r :mask) (getf r :match) (getf r :clear-mask)
                (getf r :min) (getf r :max) (getf r :align)
                (if (abi-live-patchable-p abi-nm (getf r :name)) (getf r :live-patch) :no))))))

;; 2. Check x86-64 ELF facts (both sysv-x86-64 and win64)
(dolist (abi-nm '(sysv-x86-64 win64))
  (format t "~(~A~) (elf machine=~D abs64=~D call=~D/~D addr=~D/~D pad=#x~X)~%"
          abi-nm
          (abi-reloc-elf abi-nm :machine)
          (abi-reloc-elf abi-nm :abs64)
          (abi-reloc-elf abi-nm :call-reloc)
          (abi-reloc-elf abi-nm :call-addend)
          (abi-reloc-elf abi-nm :addr-reloc)
          (abi-reloc-elf abi-nm :addr-addend)
          (abi-reloc-elf abi-nm :pad-byte)))

;; 3. Compile derived dispatchers for A64, RV64 and PPC64 and verify exact bit-level patching + overflow refusal
(defmacro def-reloc-tester (fn-name abi-nm isa-sym roles)
  `(defun ,fn-name (w at target)
     (declare (type u64 w) (type u32 at target))
     ,(reloc-dispatch-form abi-nm isa-sym 'w 'at 'target :roles roles)))

(def-reloc-tester test-patch-a64 aapcs64 isa.a64::a64 (:jump :cond-branch :literal))
(def-reloc-tester test-patch-rv64 lp64d isa.rv64::rv64 (:jump :cond-branch :far-hi :far-lo))
(def-reloc-tester test-patch-ppc ppc64-elf isa.ppc::ppu (:jump :cond-branch))

;; A64: B (#x14000000), B.EQ (#x54000000), CBZ X3 (#xB4000003), LDR Q2 lit (#x9C000002)
(let ((b-fwd  (test-patch-a64 #x14000000 #x1000 #x1010))         ; +16 -> imm26=4 -> #x14000004
      (b-bwd  (test-patch-a64 #x14000000 #x1000 #x0FF8))         ; -8  -> imm26=#x3FFFFFE -> #x17FFFFFE
      (b-ov   (test-patch-a64 #x14000000 #x1000 #x8001000))      ; +128 MiB -> overflow
      (beq-ok (test-patch-a64 #x54000000 #x1000 #x100000))       ; +1 MiB - 4096 -> ok
      (beq-ov (test-patch-a64 #x54000000 #x1000 #x101000))       ; +1 MiB -> overflow
      (cbz-ok (test-patch-a64 #xB4000003 #x1000 #x0FFC))         ; -4 -> imm19=#x7FFFF -> #xB4FFFFE3
      (ldr-ok (test-patch-a64 #x9C000002 #x1000 #x1020))         ; +32 -> imm19=8 -> #x9C000102
      (bad-op (test-patch-a64 #xD503201F #x1000 #x1010)))        ; NOP -> refused
  (unless (and (= b-fwd #x14000004) (= b-bwd #x17FFFFFE) (/= (ash b-ov -32) 0)
               (= (ash beq-ok -32) 0) (/= (ash beq-ov -32) 0)
               (= cbz-ok #xB4FFFFE3) (= ldr-ok #x9C000102) (/= (ash bad-op -32) 0))
    (error "A64 reloc patch mismatch: ~X ~X ~X ~X ~X ~X ~X ~X"
           b-fwd b-bwd b-ov beq-ok beq-ov cbz-ok ldr-ok bad-op))
  (format t "a64 patcher: B(+16,-8,ov) B.EQ(ok,ov) CBZ(-4) LDR-lit(+32) NOP(refused) ok~%"))

;; RV64: JAL x0 (#x0000006F), BNE x1,x2 (#x00209063), AUIPC x5 (#x00000297), JALR x0,x5 (#x00028067)
(let ((j-fwd   (test-patch-rv64 #x0000006F #x1000 #x1010))       ; +16 -> bit24=1 -> #x0100006F
      (j-bwd   (test-patch-rv64 #x0000006F #x1000 #x0FFC))       ; -4  -> imm[1]=0 (bit 21=0) -> #xFFDFF06F
      (j-bwd2  (test-patch-rv64 #x0000006F #x1000 #x0FFE))       ; -2  -> all 20 imm bits 1 -> #xFFFFF06F
      (j-ov    (test-patch-rv64 #x0000006F #x1000 #x101000))     ; +1 MiB -> overflow
      (bne-bwd (test-patch-rv64 #x00209063 #x1000 #x0FFC))       ; -4 -> imm12hi=#x7F, imm12lo=#x1D -> #xFE209EE3
      (bne-ov  (test-patch-rv64 #x00209063 #x1000 #x2000))       ; +4 KiB -> overflow
      (au-ok   (test-patch-rv64 #x00000297 #x1000 #x2F00))       ; +0x1F00 (+0x800 = 0x2700 -> hi20=2) -> #x00002297
      (jr-ok   (test-patch-rv64 #x00028067 #x1004 #x2F00))       ; pc-delta -4 -> d=+0x1F00 -> lo12=#xF00 -> #xF0028067
      (au-ov   (test-patch-rv64 #x00000297 #x1000 #x80000800)))  ; +0x7FFFF800 -> overflow
  (unless (and (= j-fwd #x0100006F) (= j-bwd #xFFDFF06F) (= j-bwd2 #xFFFFF06F) (/= (ash j-ov -32) 0)
               (= bne-bwd #xFE209EE3) (/= (ash bne-ov -32) 0)
               (= au-ok #x00002297) (= jr-ok #xF0028067) (/= (ash au-ov -32) 0))
    (error "RV64 reloc patch mismatch: ~X ~X ~X ~X ~X ~X ~X ~X ~X"
           j-fwd j-bwd j-bwd2 j-ov bne-bwd bne-ov au-ok jr-ok au-ov))
  (format t "rv64 patcher: JAL(+16,-4,-2,ov) BNE(-4,ov) AUIPC+JALR(+0x1F00,ov) ok~%"))

;; PPC64: B (#x48000000), BC (#x41820000)
(let ((b-fwd  (test-patch-ppc #x48000000 #x1000 #x1020))         ; +32 -> #x48000020
      (b-bwd  (test-patch-ppc #x48000000 #x1000 #x0FFC))         ; -4  -> #x4BFFFFFC
      (b-ov   (test-patch-ppc #x48000000 #x4000000 #x6000000))   ; +32 MiB -> overflow
      (bc-fwd (test-patch-ppc #x41820000 #x10000 #x17FFC))       ; +32 KiB - 4 -> #x41827FFC
      (bc-bwd (test-patch-ppc #x41820000 #x10000 #x8000))        ; -32 KiB -> #x41828000
      (bc-ov  (test-patch-ppc #x41820000 #x10000 #x18000))       ; +32 KiB -> overflow
      (bc-mis (test-patch-ppc #x41820000 #x10000 #x10002)))      ; misaligned -> overflow
  (unless (and (= b-fwd #x48000020) (= b-bwd #x4BFFFFFC) (/= (ash b-ov -32) 0)
               (= bc-fwd #x41827FFC) (= bc-bwd #x41828000)
               (/= (ash bc-ov -32) 0) (/= (ash bc-mis -32) 0))
    (error "PPC64 reloc patch mismatch: ~X ~X ~X ~X ~X ~X ~X"
           b-fwd b-bwd b-ov bc-fwd bc-bwd bc-ov bc-mis))
  (format t "ppc64 patcher: B(+32,-4,ov) BC(+32K-4,-32K,ov,misaligned) ok~%"))
