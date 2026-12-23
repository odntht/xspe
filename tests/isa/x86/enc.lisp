;;;; enc.lisp - the x86-64 emitter's bytes, and the decoder against it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The expected bytes are the host assembler's (llvm-mc -x86-asm-syntax=intel
;;;; -show-encoding) for the instruction in each comment. Then every form is
;;;; emitted, decoded and emitted again from what the decoder read: the same
;;;; encoding data must take the bytes both ways.

(in-package :isa.x86)

(defvar *buf* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *checks* 0)
(defvar *failed* 0)

(defun bytes-of (end)
  (let ((l nil))
    (dotimes (i end) (push (aref *buf* i) l))
    (nreverse l)))

(defun check (what got want)
  (setq *checks* (+ *checks* 1))
  (unless (equal got want)
    (setq *failed* (+ *failed* 1))
    (format t "FAIL ~A: got ~{~2,'0X~^ ~}, want ~{~2,'0X~^ ~}~%" what got want)))

;; (emits "asm" form reg rm vvvv imm bytes...)
(defmacro emits (what form reg rm vvvv imm &rest bytes)
  `(let ((end (x86-emit *buf* 0 (x86-form-index ,form) ,reg ,rm ,vvvv ,imm)))
     (unless (= end (isa-insn-bytes 'x86 ',form :reg ,reg :rm ,rm))
       (error "encoded size mismatch: ~A" ,what))
     (check ,what (bytes-of end) ',bytes)))

;; (emits-mem "asm" form reg base index scale disp vvvv imm bytes...)
(defmacro emits-mem (what form reg base index scale disp vvvv imm &rest bytes)
  `(let ((end (x86-emit-mem *buf* 0 (x86-form-index ,form) ,reg ,base ,index ,scale ,disp ,vvvv ,imm)))
     (unless (= end (isa-insn-bytes 'x86 ',form :reg ,reg :base ,base :index ,index :disp ,disp))
       (error "encoded size mismatch: ~A" ,what))
     (check ,what (bytes-of end) ',bytes)))

(emits "add rax, rcx" add.r/m64.r64 1 0 0 0 #x48 #x01 #xC8)
(emits "add edx, r9d" add.r/m32.r32 9 2 0 0 #x44 #x01 #xCA)
(emits "add al, sil" add.r/m8.r8 6 0 0 0 #x40 #x00 #xF0)
(emits "add rbx, 0x7f" add.r/m64.imm8 0 3 0 #x7F #x48 #x83 #xC3 #x7F)
(emits "add rbx, 0x12345678" add.r/m64.imm32 0 3 0 #x12345678 #x48 #x81 #xC3 #x78 #x56 #x34 #x12)
(emits "crc32 ebx, si" crc32.r32.r/m16 3 6 0 0 #x66 #xF2 #x0F #x38 #xF1 #xDE)
(emits "sub ax, cx" sub.r/m16.r16 1 0 0 0 #x66 #x29 #xC8)
(emits "imul rax, rcx, 5" imul.r64.r/m64.imm8 0 1 0 5 #x48 #x6B #xC1 #x05)
(emits "shl rax, cl" shl.r/m64.cl 0 0 0 0 #x48 #xD3 #xE0)
(emits "shl rax, 1" shl.r/m64.1 0 0 0 0 #x48 #xD1 #xE0)
(emits "bswap r12" bswap.r64 0 12 0 0 #x49 #x0F #xCC)
(emits "mov r8, 0x1122334455667788" mov.r64.imm64 0 8 0 #x1122334455667788
       #x49 #xB8 #x88 #x77 #x66 #x55 #x44 #x33 #x22 #x11)
(emits "lzcnt rax, rcx" lzcnt.r64.r/m64 0 1 0 0 #xF3 #x48 #x0F #xBD #xC1)
(emits "popcnt eax, ecx" popcnt.r32.r/m32 0 1 0 0 #xF3 #x0F #xB8 #xC1)
(emits "andn rax, rcx, rdx" andn.r64a.r64b.r/m64 0 2 1 0 #xC4 #xE2 #xF0 #xF2 #xC2)
(emits "pdep r8, r9, r10" pdep.r64a.r64b.r/m64 8 10 9 0 #xC4 #x42 #xB3 #xF5 #xC2)
(emits "rorx eax, ecx, 3" rorx.r32.r/m32.imm8 0 1 0 3 #xC4 #xE3 #x7B #xF0 #xC1 #x03)
(emits "shlx r11, r12, r13" shlx.r64a.r/m64.r64b 11 12 13 0 #xC4 #x42 #x91 #xF7 #xDC)
(emits "paddb xmm1, xmm2" paddb.xmm.xmm/m128 1 2 0 0 #x66 #x0F #xFC #xCA)
(emits "paddb xmm9, xmm10" paddb.xmm.xmm/m128 9 10 0 0 #x66 #x45 #x0F #xFC #xCA)
(emits "vpaddd ymm0, ymm1, ymm2" vpaddd.ymm.ymm.ymm/m256 0 2 1 0 #xC5 #xF5 #xFE #xC2)
(emits "vpaddd xmm8, xmm9, xmm10" vpaddd.xmm.xmm.xmm/m128 8 10 9 0 #xC4 #x41 #x31 #xFE #xC2)
(emits "addps xmm0, xmm1" addps.xmm.xmm/m128 0 1 0 0 #x0F #x58 #xC1)
(emits "pshufhw xmm0, xmm1, 0x1b" pshufhw.xmm.xmm/m128.imm8 0 1 0 #x1B #xF3 #x0F #x70 #xC1 #x1B)
(emits "vpblendvb xmm0, xmm1, xmm2, xmm3" vpblendvb.xmm.xmm.xmm/m128.xmm 0 2 1 #x30
       #xC4 #xE3 #x71 #x4C #xC2 #x30)
(emits "sete al" sete.r/m8 0 0 0 0 #x0F #x94 #xC0)
(emits "cmova rax, rcx" cmova.r64.r/m64 0 1 0 0 #x48 #x0F #x47 #xC1)
(emits "bt rax, 5" bt.r/m64.imm8 0 0 0 5 #x48 #x0F #xBA #xE0 #x05)
(emits "movzx eax, dil" movzx.r32.r/m8 0 7 0 0 #x40 #x0F #xB6 #xC7)
(emits "cdq" cdq 0 0 0 0 #x99)
(emits "cqo" cqo 0 0 0 0 #x48 #x99)
(emits "cbw" cbw 0 0 0 0 #x66 #x98)
(emits "vzeroupper" vzeroupper 0 0 0 0 #xC5 #xF8 #x77)
;; EVEX with embedded rounding (the forms of gen/avx512.lisp: registers only)
(emits "vaddsd xmm1, xmm2, xmm3, {rn-sae}" vaddsd.xmm.xmm.xmm.rn-sae 1 3 2 0 #x62 #xF1 #xEF #x18 #x58 #xCB)
(emits "vaddsd xmm9, xmm10, xmm3, {rz-sae}" vaddsd.xmm.xmm.xmm.rz-sae 9 3 10 0 #x62 #x71 #xAF #x78 #x58 #xCB)
(emits "vfmadd231sd xmm1, xmm2, xmm11, {rd-sae}" vfmadd231sd.xmm.xmm.xmm.rd-sae 1 11 2 0
       #x62 #xD2 #xED #x38 #xB9 #xCB)
(emits "vsqrtss xmm0, xmm1, xmm2, {ru-sae}" vsqrtss.xmm.xmm.xmm.ru-sae 0 2 1 0 #x62 #xF1 #x76 #x58 #x51 #xC2)
;; EVEX.256 lane moves (EVEX.L'L 01), with registers from 16 up in each field: R' and X (ModRM.reg, .rm) and V'
(emits "vinserti32x4 ymm17, ymm18, xmm19, 1" vinserti32x4.ymm.ymm.xmm/m128.imm8 17 19 18 1
       #x62 #xA3 #x6D #x20 #x38 #xCB #x01)
(emits "vinserti64x2 ymm1, ymm2, xmm3, 0" vinserti64x2.ymm.ymm.xmm/m128.imm8 1 3 2 0 #x62 #xF3 #xED #x28 #x38 #xCB #x00)
(emits "vinserti32x4 ymm3, ymm30, xmm7, 1" vinserti32x4.ymm.ymm.xmm/m128.imm8 3 7 30 1
       #x62 #xF3 #x0D #x20 #x38 #xDF #x01)
(emits "vextracti32x4 xmm20, ymm21, 1" vextracti32x4.xmm/m128.ymm.imm8 21 20 0 1 #x62 #xA3 #x7D #x28 #x39 #xEC #x01)
(emits "vextracti64x2 xmm4, ymm25, 1" vextracti64x2.xmm/m128.ymm.imm8 25 4 0 1 #x62 #x63 #xFD #x28 #x39 #xCC #x01)
;; the EVEX.256 operations on lanes (the bytes are llvm-mc's), and a narrowing move, whose ymm is in ModRM.reg
(emits "vpternlogd ymm1, ymm2, ymm3, 0xca" vpternlogd.ymm.ymm.ymm/m256.imm8 1 3 2 #xCA #x62 #xF3 #x6D #x28 #x25 #xCB #xCA)
(emits "vpternlogq ymm17, ymm18, ymm19, 0x96" vpternlogq.ymm.ymm.ymm/m256.imm8 17 19 18 #x96
       #x62 #xA3 #xED #x20 #x25 #xCB #x96)
(emits "vpsraq ymm1, ymm2, xmm3" vpsraq.ymm.ymm.xmm/m128 1 3 2 0 #x62 #xF1 #xED #x28 #xE2 #xCB)
(emits "vpsraq ymm4, ymm21, 7" vpsraq.ymm.ymm/m256.imm8 0 21 4 7 #x62 #xB1 #xDD #x28 #x72 #xE5 #x07)
(emits "vpshldvq ymm5, ymm6, ymm30" vpshldvq.ymm.ymm.ymm/m256 5 30 6 0 #x62 #x92 #xCD #x28 #x71 #xEE)
(emits "vprolvd ymm7, ymm8, ymm9" vprolvd.ymm.ymm.ymm/m256 7 9 8 0 #x62 #xD2 #x3D #x28 #x15 #xF9)
(emits "vpmovqd xmm1, ymm2" vpmovqd.xmm/m128.ymm 2 1 0 0 #x62 #xF2 #x7E #x28 #x35 #xD1)
(emits "vpmovqd xmm20, ymm9" vpmovqd.xmm/m128.ymm 9 20 0 0 #x62 #x32 #x7E #x28 #x35 #xCC)
(emits "vpmovwb xmm3, ymm18" vpmovwb.xmm/m128.ymm 18 3 0 0 #x62 #xE2 #x7E #x28 #x30 #xD3)
;; EVEX.512 lane moves (EVEX.L'L 10)
(emits "vextracti32x4 xmm20, zmm21, 2" vextracti32x4.xmm/m128.zmm.imm8 21 20 0 2 #x62 #xA3 #x7D #x48 #x39 #xEC #x02)
(emits "vinserti32x4 zmm17, zmm18, xmm19, 2" vinserti32x4.zmm.zmm.xmm/m128.imm8 17 19 18 2
       #x62 #xA3 #x6D #x40 #x38 #xCB #x02)
(emits "vextractf32x4 xmm20, zmm21, 3" vextractf32x4.xmm/m128.zmm.imm8 21 20 0 3 #x62 #xA3 #x7D #x48 #x19 #xEC #x03)
(emits "vinsertf32x4 zmm17, zmm18, xmm19, 3" vinsertf32x4.zmm.zmm.xmm/m128.imm8 17 19 18 3
       #x62 #xA3 #x6D #x40 #x18 #xCB #x03)
(emits "vextracti64x4 ymm20, zmm21, 1" vextracti64x4.ymm/m256.zmm.imm8 21 20 0 1 #x62 #xA3 #xFD #x48 #x3B #xEC #x01)
(emits "vinserti64x4 zmm17, zmm18, ymm19, 1" vinserti64x4.zmm.zmm.ymm/m256.imm8 17 19 18 1
       #x62 #xA3 #xED #x40 #x3A #xCB #x01)
(emits "vcvtsd2si rax, xmm1, {rz-sae}" vcvtsd2si.r64.xmm.rz-sae 0 1 0 0 #x62 #xF1 #xFF #x78 #x2D #xC1)
(emits "vcvtsd2ss xmm1, xmm2, xmm3, {rd-sae}" vcvtsd2ss.xmm.xmm.xmm.rd-sae 1 3 2 0 #x62 #xF1 #xEF #x38 #x5A #xCB)
(emits "vcvtss2usi r10d, xmm9, {ru-sae}" vcvtss2usi.r32.xmm.ru-sae 10 9 0 0 #x62 #x51 #x7E #x58 #x79 #xD1)
(emits "vcvtsi2sd xmm1, xmm2, {rn-sae}, r9" vcvtsi2sd.xmm.xmm.r64.rn-sae 1 9 2 0 #x62 #xD1 #xEF #x18 #x2A #xC9)
(emits "vcvtsi2ss xmm1, xmm2, {rz-sae}, eax" vcvtsi2ss.xmm.xmm.r32.rz-sae 1 0 2 0 #x62 #xF1 #x6E #x78 #x2A #xC8)
(emits "vcvtusi2sd xmm1, xmm2, {ru-sae}, r9" vcvtusi2sd.xmm.xmm.r64.ru-sae 1 9 2 0 #x62 #xD1 #xEF #x58 #x7B #xC9)
;; an EVEX vector form with an immediate (gen/avx512.lisp)
(emits "vpternlogd xmm1, xmm2, xmm3, 0xca" vpternlogd.xmm.xmm.xmm/m128.imm8 1 3 2 #xCA #x62 #xF3 #x6D #x08 #x25 #xCB #xCA)
(emits "vpternlogd xmm9, xmm10, xmm3, 0x96" vpternlogd.xmm.xmm.xmm/m128.imm8 9 3 10 #x96 #x62 #x73 #x2D #x08 #x25 #xCB #x96)
(emits "vpermi2b xmm0, xmm1, xmm2" vpermi2b.xmm.xmm.xmm/m128 0 2 1 0 #x62 #xF2 #x75 #x08 #x75 #xC2)
(emits "vpermi2b xmm7, xmm8, xmm15" vpermi2b.xmm.xmm.xmm/m128 7 15 8 0 #x62 #xD2 #x3D #x08 #x75 #xFF)
;; opmask registers k0..k7 and EVEX byte-mask conversions (avx512mask.lisp)
(emits "vpmovb2m k1, xmm2" vpmovb2m.k.xmm 1 2 0 0 #x62 #xF2 #x7E #x08 #x29 #xCA)
(emits "vpmovb2m k1, xmm9" vpmovb2m.k.xmm 1 9 0 0 #x62 #xD2 #x7E #x08 #x29 #xC9)
(emits "vpmovm2b xmm1, k2" vpmovm2b.xmm.k 1 2 0 0 #x62 #xF2 #x7E #x08 #x28 #xCA)
(emits "vpmovm2b xmm9, k2" vpmovm2b.xmm.k 9 2 0 0 #x62 #x72 #x7E #x08 #x28 #xCA)
(emits "kmovw k1, r10d" kmovw.k.r32 1 10 0 0 #xC4 #xC1 #x78 #x92 #xCA)
(emits "kmovw r10d, k1" kmovw.r32.k 10 1 0 0 #xC5 #x78 #x93 #xD1)
(emits "kmovw k1, k2" kmovw.k.k/m16 1 2 0 0 #xC5 #xF8 #x90 #xCA)
(emits "kmovd k1, r10d" kmovd.k.r32 1 10 0 0 #xC4 #xC1 #x7B #x92 #xCA)
(emits "kmovq r10, k1" kmovq.r64.k 10 1 0 0 #xC4 #x61 #xFB #x93 #xD1)
(emits "kandw k1, k2, k3" kandw.k.k.k 1 3 2 0 #xC5 #xEC #x41 #xCB)
(emits "korw k1, k2, k3" korw.k.k.k 1 3 2 0 #xC5 #xEC #x45 #xCB)
(emits "kxorw k1, k2, k3" kxorw.k.k.k 1 3 2 0 #xC5 #xEC #x47 #xCB)
(emits "kandnw k1, k2, k3" kandnw.k.k.k 1 3 2 0 #xC5 #xEC #x42 #xCB)
(emits "knotw k1, k2" knotw.k.k 1 2 0 0 #xC5 #xF8 #x44 #xCA)
(emits "gf2p8affineqb xmm1, xmm2, 0xa5" gf2p8affineqb.xmm.xmm/m128.imm8 1 2 0 #xA5 #x66 #x0F #x3A #xCE #xCA #xA5)
(emits "vgf2p8affineqb xmm1, xmm2, xmm3, 0xa5" vgf2p8affineqb.xmm.xmm.xmm/m128.imm8 1 3 2 #xA5 #xC4 #xE3 #xE9 #xCE #xCB #xA5)
(emits-mem "gf2p8affineqb xmm9, [r12 + 32], 0x63" gf2p8affineqb.xmm.xmm/m128.imm8 9 12 16 1 32 0 #x63
           #x66 #x45 #x0F #x3A #xCE #x4C #x24 #x20 #x63)
(emits-mem "vgf2p8affineqb xmm1, xmm2, [rax + 16], 0xa5" vgf2p8affineqb.xmm.xmm.xmm/m128.imm8 1 0 16 1 16 2 #xA5
           #xC4 #xE3 #xE9 #xCE #x48 #x10 #xA5)
(emits-mem "add [rax], rcx" add.r/m64.r64 1 0 16 1 0 0 0 #x48 #x01 #x08)
(emits-mem "add [rsp + 8], rcx" add.r/m64.r64 1 4 16 1 8 0 0 #x48 #x01 #x4C #x24 #x08)
(emits-mem "add [rbp], rcx" add.r/m64.r64 1 5 16 1 0 0 0 #x48 #x01 #x4D #x00)
(emits-mem "add [r12 + 4*r13 + 0x1000], rcx" add.r/m64.r64 1 12 13 4 #x1000 0 0
           #x4B #x01 #x8C #xAC #x00 #x10 #x00 #x00)
(emits-mem "add [rip + 0x10], rcx" add.r/m64.r64 1 16 16 1 #x10 0 0 #x48 #x01 #x0D #x10 #x00 #x00 #x00)
(emits-mem "vpaddd ymm0, ymm1, [rax + 8*rbx - 8]" vpaddd.ymm.ymm.ymm/m256 0 0 3 8 -8 1 0
           #xC5 #xF5 #xFE #x44 #xD8 #xF8)
;; EVEX xmm16..xmm31 registers (R', V', X bits)
(emits "vpaddd xmm25, xmm18, xmm19" vpaddd.xmm.xmm.xmm/m128~2 25 19 18 0
       #x62 #x21 #x6D #x00 #xFE #xCB)
(emits-mem "vmovdqu32 xmm24, [r10 + 0x40]" vmovdqu32.xmm.xmm/m128 24 10 16 1 #x40 0 0
           #x62 #x41 #x7E #x08 #x6F #x82 #x40 #x00 #x00 #x00)
(emits-mem "movbe eax, [rcx]" movbe.r32.m32 0 1 16 1 0 0 0 #x0F #x38 #xF0 #x01)
(emits-mem "vpermi2b xmm9, xmm2, [r12 + 32]" vpermi2b.xmm.xmm.xmm/m128 9 12 16 1 32 2 0
           #x62 #x52 #x6D #x08 #x75 #x8C #x24 #x20 #x00 #x00 #x00)
(emits-mem "vpermi2b xmm15, xmm7, [rip + 0x1234]" vpermi2b.xmm.xmm.xmm/m128 15 16 16 1 #x1234 7 0
           #x62 #x72 #x45 #x08 #x75 #x3D #x34 #x12 #x00 #x00)

;;; the decoder accepts EVEX registers 16-31 (R', V', X), and takes no
;;; EVEX instruction a form does not model: an opmask, zeroing, a reserved
;;; bit set otherwise, no embedded rounding (EVEX.b clear): no form, where
;;; the bytes but that one bit are vaddsd xmm1, xmm2, xmm3, {rn-sae}'s
(let ((insn (make-x86-insn)))
  (dolist (c '(("R' (xmm17)" 17 3 2 #x62 #xE1 #xEF #x18 #x58 #xCB)
               ("V' (xmm18 the source)" 1 3 18 #x62 #xF1 #xEF #x10 #x58 #xCB)
               ("X (xmm19 the r/m)" 1 19 2 #x62 #xB1 #xEF #x18 #x58 #xCB)))
    (loop for b in (cddddr c) for k from 0 do (setf (aref *buf* k) b))
    (let ((form (x86-decode *buf* 0 insn)))
      (check (format nil "decode ~A" (first c))
             (list (if (< form 0) 'none (x86f-name (nth form (x86-form-list))))
                   (x86i-reg insn) (x86i-rm insn) (x86i-vvvv insn))
             (list 'vaddsd.xmm.xmm.xmm.rn-sae (second c) (third c) (fourth c)))))
  (dolist (c '(("an opmask k1" #x62 #xF1 #xEF #x19 #x58 #xCB) ("zeroing" #x62 #xF1 #xEF #x98 #x58 #xCB)
               ("P0[3] set" #x62 #xF9 #xEF #x18 #x58 #xCB) ("P1[2] clear" #x62 #xF1 #xEB #x18 #x58 #xCB)
               ("EVEX.b clear" #x62 #xF1 #xEF #x08 #x58 #xCB)))
    (loop for b in (cdr c) for k from 0 do (setf (aref *buf* k) b))
    (let ((form (x86-decode *buf* 0 insn)))
      (check (format nil "no form for ~A" (car c)) (list (if (< form 0) 'none (x86f-name (nth form (x86-form-list)))))
             '(none)))))

;;; every form: emitted (registers 9, 10, 3 where the operand's class has them, 1, 2, 3 for an
;;; opmask, MMX, x87 or segment register, 0 for a role the form has not; an immediate where it has one;
;;; memory for a memory-only r/m), decoded, emitted again from the decoder's fields (those of the
;;; roles the decoded form has: the decoder gives a /digit form's digit as its reg). For an
;;; EVEX form with a memory operand, x86-emit-mem emits uncompressed disp32
;;; (mod=2) rather than compressed disp8*N ([SDM] Vol. 2A, 2.7.5). Verify
;;; that memory round-trip as well.
(defun role-op (f role)
  "F's operand of ROLE (:reg, :rm, :vvvv; a +r opcode's register is the :rm), or nil"
  (or (find-if (lambda (o) (eq (second o) role)) (x86f-operands f))
      (and (eq role :rm) (find-if (lambda (o) (eq (second o) :opreg)) (x86f-operands f)))))

(defun reg-for (f role wide narrow)
  "a register for F's ROLE: WIDE for a GPR or a vector register, NARROW for the classes of 8 or fewer, 0 where F
   has no register there"
  (let ((o (role-op f role)))
    (cond ((null o) 0)
          ((member (third o) '(gpr vec)) wide)
          ((member (third o) '(kreg mm fpr sreg)) narrow)
          (t 0))))

(defun imm-for (f)
  (if (> (x86e imm (aref *x86-enc* (x86f-index f))) 0) #x7F 0))

(defun emit-decoded (insn)
  "the decoded instruction INSN emitted again, with the fields of the roles its form has"
  (let* ((form (x86i-form insn)) (f (nth form (x86-form-list))))
    (if (= (x86i-mem insn) 1)
        (x86-emit-mem *buf* 0 form (if (role-op f :reg) (x86i-reg insn) 0) (x86i-base insn) (x86i-index insn)
                      (x86i-scale insn) (x86i-disp insn) (if (role-op f :vvvv) (x86i-vvvv insn) 0) (x86i-imm insn))
        (x86-emit *buf* 0 form (if (role-op f :reg) (x86i-reg insn) 0) (if (role-op f :rm) (x86i-rm insn) 0)
                  (if (role-op f :vvvv) (x86i-vvvv insn) 0) (x86i-imm insn)))))

(let ((insn (make-x86-insn)) (round 0) (bad 0))
  (dolist (f (x86-form-list))
    (let* ((i (x86f-index f))
           (e (aref *x86-enc* i))
           (mem (= (x86e rmmem e) 1))
           (end (if mem
                    (x86-emit-mem *buf* 0 i (reg-for f :reg 9 1) 10 16 1 #x40 (reg-for f :vvvv 3 3) (imm-for f))
                    (x86-emit *buf* 0 i (reg-for f :reg 9 1) (reg-for f :rm 10 2) (reg-for f :vvvv 3 3) (imm-for f))))
           (want (bytes-of end))
           (form (x86-decode *buf* 0 insn)))
      (setq round (+ round 1))
      (if (< form 0)
          (progn (setq bad (+ bad 1)) (format t "FAIL decode ~A: ~{~2,'0X~^ ~}~%" (x86f-name f) want))
          (let ((end2 (emit-decoded insn)))
            (unless (and (= end2 end) (= (x86i-len insn) end) (equal (bytes-of end2) want))
              (setq bad (+ bad 1))
              (format t "FAIL round trip ~A as ~A: ~{~2,'0X~^ ~} -> ~{~2,'0X~^ ~}~%"
                      (x86f-name f) (x86f-name (nth form (x86-form-list))) want (bytes-of end2))))))
    (when (= (x86e evex (aref *x86-enc* (x86f-index f))) 1)
      ;; EVEX xmm16..xmm31 register round-trip for every EVEX form
      (let* ((i (x86f-index f))
             (e (aref *x86-enc* i))
             (ops (x86f-operands f))
             (reg-op (find-if (lambda (o) (eq (second o) :reg)) ops))
             (rm-op (find-if (lambda (o) (eq (second o) :rm)) ops))
             (vv-op (find-if (lambda (o) (eq (second o) :vvvv)) ops))
             (hreg (if (and reg-op (eq (third reg-op) 'vec)) 25 (reg-for f :reg 9 1)))
             (hrm (if (and rm-op (eq (third rm-op) 'vec)) 19 (reg-for f :rm 10 2)))
             (hvv (if (and vv-op (eq (third vv-op) 'vec)) 18 (reg-for f :vvvv 3 3)))
             (mem (= (x86e rmmem e) 1))
             (end (if mem
                      (x86-emit-mem *buf* 0 i hreg 10 16 1 #x40 hvv (imm-for f))
                      (x86-emit *buf* 0 i hreg hrm hvv (imm-for f))))
             (want (bytes-of end))
             (form (x86-decode *buf* 0 insn)))
        (setq round (+ round 1))
        (if (< form 0)
            (progn (setq bad (+ bad 1)) (format t "FAIL evex high decode ~A: ~{~2,'0X~^ ~}~%" (x86f-name f) want))
            (let ((end2 (emit-decoded insn)))
              (unless (and (= end2 end) (= (x86i-len insn) end) (equal (bytes-of end2) want))
                (setq bad (+ bad 1))
                (format t "FAIL evex high round trip ~A as ~A: ~{~2,'0X~^ ~} -> ~{~2,'0X~^ ~}~%"
                        (x86f-name f) (x86f-name (nth form (x86-form-list))) want (bytes-of end2)))))))
    (when (and (= (x86e evex (aref *x86-enc* (x86f-index f))) 1) (x86-mem-operand (x86f-operands f)))
      (let* ((i (x86f-index f))
             (end (x86-emit-mem *buf* 0 i (reg-for f :reg 9 1) 10 16 1 #x40 (reg-for f :vvvv 3 3) (imm-for f)))
             (want (bytes-of end))
             (form (x86-decode *buf* 0 insn)))
        (setq round (+ round 1))
        (cond ((< form 0)
               (setq bad (+ bad 1))
               (format t "FAIL evex mem decode ~A: ~{~2,'0X~^ ~}~%" (x86f-name f) want))
              ((not (and (= (x86i-mem insn) 1) (= (x86i-disp insn) #x40)))
               (setq bad (+ bad 1))
               (format t "FAIL evex mem fields ~A: mem=~D disp=~D~%"
                       (x86f-name f) (x86i-mem insn) (x86i-disp insn)))
              (t (let ((end2 (emit-decoded insn)))
                   (unless (and (= end2 end) (= (x86i-len insn) end) (equal (bytes-of end2) want))
                     (setq bad (+ bad 1))
                     (format t "FAIL evex mem round trip ~A as ~A: ~{~2,'0X~^ ~} -> ~{~2,'0X~^ ~}~%"
                             (x86f-name f) (x86f-name (nth form (x86-form-list))) want (bytes-of end2)))))))))
  (setq *checks* (+ *checks* round) *failed* (+ *failed* bad)))

(format t "~D checks, ~D failed~%" *checks* *failed*)
(unless (= *failed* 0) (error "~D x86 encoding checks failed" *failed*))
