;;;; elfstandalone.lisp - zero-runtime pure-Lisp static ELF64 executable for Linux x86-64 and AArch64 (R3).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Emits a self-contained static ELF64 ET_EXEC with ZERO cbcaot_exe template binary,
;;;; ZERO PT_INTERP, ZERO CBCLINK1 table, and ZERO C runtime:
;;;;
;;;;   - PT_LOAD (RW, at image base): the bitcode image's initialized data and BSS mapped
;;;;     directly by the Linux kernel at its link address (skipping dead bitcode code pages
;;;;     when flags bit 1 separates code from data).
;;;;   - PT_LOAD (RX, at file offset 0): ELF header, program headers, pure-Lisp runtime stubs
;;;;     (_start, __cbc_sys_{arg,env,map,unmap,open,getauxval,stat}, __cbc_trap), and the
;;;;     compiled AOT blocks (cbc_aot_text).
;;;;   - PT_LOAD (RW): cbc_aot_table (dense indirect-call jump table), followed by zero-filled
;;;;     BSS holding saved argc/argv/envp/auxv, the cbc CPU state struct (2072 bytes), the
;;;;     thread's TLS block (initialized from tls_init in _start), and a 16 MiB bitcode stack.
;;;;   - PT_GNU_STACK (RW): non-executable stack.
;;;;
;;;; Paired with tools/cbcaot/syslin.lisp (P1), which lowers cbc sys K natively to Linux
;;;; SYSCALL (x86-64) or SVC #0 (AArch64) and calls the pure-Lisp helpers emitted here.

(in-package :elfout)

(defconstant +sa-stack-size+ #x1000000 "16 MiB demand-zero bitcode stack in PT_LOAD BSS")
(defconstant +sa-code-cap+ 4096 "capacity of pure-Lisp standalone stub buffer")
(defconstant +sa-max-patches+ 64)

(declaim (type (simple-array u8 (4096)) *sa-code*)
         (type (simple-array u32 (64)) *sa-patch-at*)
         (type (simple-array u8 (64)) *sa-patch-kind*)
         (type u32 *sa-pos* *sa-npatch*
               *sa-off-start* *sa-off-arg* *sa-off-env* *sa-off-map* *sa-off-unmap*
               *sa-off-open* *sa-off-auxv* *sa-off-stat* *sa-off-trap*))
(defparameter *sa-code* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *sa-patch-at* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "offset inside *sa-code* of each address patch site")
(defparameter *sa-patch-kind* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0)
  "0=rt-vaddr, 1=stack-top-vaddr, 2=tls-vaddr, 3=entry-vaddr, 4=text-vaddr (rel32 on x86-64, 3 there the entry's
   place in .text; ADRP+ADD or BL on A64)")
(defparameter *sa-pos* 0)
(defparameter *sa-npatch* 0)
(defparameter *sa-off-start* 0)
(defparameter *sa-off-arg* 0)
(defparameter *sa-off-env* 0)
(defparameter *sa-off-map* 0)
(defparameter *sa-off-unmap* 0)
(defparameter *sa-off-open* 0)
(defparameter *sa-off-auxv* 0)
(defparameter *sa-off-stat* 0)
(defparameter *sa-off-trap* 0)

(defun sa-say (what)
  (declare (type string what))
  (host-write-string "cbcaot: the standalone executable: ")
  (host-write-string what))

(defun sa-b (v)
  (declare (type u8 v))
  (when (< *sa-pos* +sa-code-cap+)
    (setf (aref *sa-code* *sa-pos*) v)
    (setq *sa-pos* (+ *sa-pos* 1)))
  nil)

(defun sa-u32 (v)
  (declare (type u64 v))
  (sa-b (ldb (byte 8 0) v))
  (sa-b (ldb (byte 8 8) v))
  (sa-b (ldb (byte 8 16) v))
  (sa-b (ldb (byte 8 24) v))
  nil)

(defun sa-u64 (v)
  (declare (type u64 v))
  (sa-u32 (ldb (byte 32 0) v))
  (sa-u32 (ldb (byte 32 32) v))
  nil)

(defun sa-align (n)
  (declare (type u32 n))
  (loop while (/= (logand *sa-pos* (- n 1)) 0)
        do (sa-b (if (= *elf-machine* +em-x86-64+) #xCC 0)))
  nil)

(defun sa-note (at kind)
  (declare (type u32 at) (type u8 kind))
  (when (< *sa-npatch* +sa-max-patches+)
    (setf (aref *sa-patch-at* *sa-npatch*) at
          (aref *sa-patch-kind* *sa-npatch*) kind)
    (setq *sa-npatch* (+ *sa-npatch* 1)))
  nil)

(defun sa-put-u32 (at v)
  (declare (type u32 at) (type u64 v))
  (setf (aref *sa-code* at) (ldb (byte 8 0) v)
        (aref *sa-code* (+ at 1)) (ldb (byte 8 8) v)
        (aref *sa-code* (+ at 2)) (ldb (byte 8 16) v)
        (aref *sa-code* (+ at 3)) (ldb (byte 8 24) v))
  nil)

(defun sa-get-u32 (at)
  (declare (type u32 at))
  (logior (aref *sa-code* at)
          (ash (aref *sa-code* (+ at 1)) 8)
          (ash (aref *sa-code* (+ at 2)) 16)
          (ash (aref *sa-code* (+ at 3)) 24)))

;;; ---- x86-64 mini stub emitter -------------------------------------------------------------------
;;; Reg numbers: 0=rax 1=rcx 2=rdx 3=rbx 4=rsp 5=rbp 6=rsi 7=rdi 8..15=r8..r15

(defun x-rex (w r x b)
  (declare (type u8 w r x b))
  (let ((v (logior #x40 (ash w 3) (ash (ldb (byte 1 3) r) 2)
                   (ash (ldb (byte 1 3) x) 1) (ldb (byte 1 3) b))))
    (declare (type u8 v))
    (when (/= v #x40) (sa-b v)))
  nil)

(defun x-modrm (mod reg rm)
  (declare (type u8 mod reg rm))
  (sa-b (logior (ash mod 6) (ash (logand reg 7) 3) (logand rm 7)))
  nil)

(defun x-sib (sc idx base)
  (declare (type u8 sc idx base))
  (sa-b (logior (ash sc 6) (ash (logand idx 7) 3) (logand base 7)))
  nil)

(defun x-mem-tail (reg base disp)
  "emit ModRM (+ SIB if rsp/r12) + disp8/disp32 for [base + disp]"
  (declare (type u8 reg base) (type s32 disp))
  (let ((b7 (logand base 7)))
    (declare (type u8 b7))
    (cond ((and (= disp 0) (/= b7 5))
           (x-modrm 0 reg base)
           (when (= b7 4) (x-sib 0 4 base)))
          ((and (>= disp -128) (<= disp 127))
           (x-modrm 1 reg base)
           (when (= b7 4) (x-sib 0 4 base))
           (sa-b (ldb (byte 8 0) disp)))
          (t
           (x-modrm 2 reg base)
           (when (= b7 4) (x-sib 0 4 base))
           (sa-u32 (wrap 32 disp)))))
  nil)

(defun x-sib-tail (reg base idx sc disp)
  "emit ModRM + SIB + disp8/disp32 for [base + idx*(1<<sc) + disp]"
  (declare (type u8 reg base idx sc) (type s32 disp))
  (let ((b7 (logand base 7)))
    (declare (type u8 b7))
    (cond ((and (= disp 0) (/= b7 5))
           (x-modrm 0 reg 4)
           (x-sib sc idx base))
          ((and (>= disp -128) (<= disp 127))
           (x-modrm 1 reg 4)
           (x-sib sc idx base)
           (sa-b (ldb (byte 8 0) disp)))
          (t
           (x-modrm 2 reg 4)
           (x-sib sc idx base)
           (sa-u32 (wrap 32 disp)))))
  nil)

(defun x-mov-rr (dst src)
  (declare (type u8 dst src))
  (x-rex 1 src 0 dst) (sa-b #x89) (x-modrm 3 src dst))

(defun x-mov-rm (dst base disp)
  (declare (type u8 dst base) (type s32 disp))
  (x-rex 1 dst 0 base) (sa-b #x8B) (x-mem-tail dst base disp))

(defun x-mov-mr (base disp src)
  (declare (type u8 base src) (type s32 disp))
  (x-rex 1 src 0 base) (sa-b #x89) (x-mem-tail src base disp))

(defun x-mov-rm-sib (dst base idx sc disp)
  (declare (type u8 dst base idx sc) (type s32 disp))
  (x-rex 1 dst idx base) (sa-b #x8B) (x-sib-tail dst base idx sc disp))

(defun x-mov-mr-sib (base idx sc disp src)
  (declare (type u8 base idx sc src) (type s32 disp))
  (x-rex 1 src idx base) (sa-b #x89) (x-sib-tail src base idx sc disp))

(defun x-lea-m (dst base disp)
  (declare (type u8 dst base) (type s32 disp))
  (x-rex 1 dst 0 base) (sa-b #x8D) (x-mem-tail dst base disp))

(defun x-lea-sib (dst base idx sc disp)
  (declare (type u8 dst base idx sc) (type s32 disp))
  (x-rex 1 dst idx base) (sa-b #x8D) (x-sib-tail dst base idx sc disp))

(defun x-lea-rip (dst kind)
  "lea dst, [rip + rel32] noted with patch KIND"
  (declare (type u8 dst kind))
  (x-rex 1 dst 0 0) (sa-b #x8D) (x-modrm 0 dst 5)
  (sa-note *sa-pos* kind)
  (sa-u32 0))

(defun x-mov-imm32 (dst imm)
  "mov r32, imm32 (zero-extends to 64 bits)"
  (declare (type u8 dst) (type u64 imm))
  (x-rex 0 0 0 dst) (sa-b (logior #xB8 (logand dst 7))) (sa-u32 imm))

(defun x-mov-simm32 (dst imm)
  "mov r64, sign-extended imm32"
  (declare (type u8 dst) (type u64 imm))
  (x-rex 1 0 0 dst) (sa-b #xC7) (x-modrm 3 0 dst) (sa-u32 imm))

(defun x-mov-imm64 (dst imm)
  "movabs r64, imm64"
  (declare (type u8 dst) (type u64 imm))
  (x-rex 1 0 0 dst) (sa-b (logior #xB8 (logand dst 7))) (sa-u64 imm))

(defun x-xor-rr32 (r)
  (declare (type u8 r))
  (x-rex 0 r 0 r) (sa-b #x31) (x-modrm 3 r r))

(defun x-alu-ri8 (ext dst imm8)
  "add(0)/or(1)/and(4)/sub(5)/cmp(7) r64, simm8"
  (declare (type u8 ext dst) (type s32 imm8))
  (x-rex 1 0 0 dst) (sa-b #x83) (x-modrm 3 ext dst) (sa-b (ldb (byte 8 0) imm8)))

(defun x-alu-ri32 (ext dst imm32)
  "add(0)/or(1)/and(4)/sub(5)/cmp(7) r64, simm32"
  (declare (type u8 ext dst) (type u64 imm32))
  (x-rex 1 0 0 dst) (sa-b #x81) (x-modrm 3 ext dst) (sa-u32 imm32))

(defun x-sub-rr (dst src)
  (declare (type u8 dst src))
  (x-rex 1 src 0 dst) (sa-b #x29) (x-modrm 3 src dst))

(defun x-cmp-rr (a b)
  (declare (type u8 a b))
  (x-rex 1 b 0 a) (sa-b #x39) (x-modrm 3 b a))

(defun x-test-rr (r)
  (declare (type u8 r))
  (x-rex 1 r 0 r) (sa-b #x85) (x-modrm 3 r r))

(defun x-push (r) (declare (type u8 r)) (x-rex 0 0 0 r) (sa-b (logior #x50 (logand r 7))))
(defun x-pop (r)  (declare (type u8 r)) (x-rex 0 0 0 r) (sa-b (logior #x58 (logand r 7))))
(defun x-ret ()   (sa-b #xC3))
(defun x-syscall () (sa-b #x0F) (sa-b #x05))

(defun x-jcc (cc)
  "emit Jcc rel32 (cc: #x84=je #x85=jne #x82=jb #x83=jae #x86=jbe #x87=ja) -> patch pos"
  (declare (type u8 cc))
  (sa-b #x0F) (sa-b cc) (let ((p *sa-pos*)) (declare (type u32 p)) (sa-u32 0) p))

(defun x-jmp ()
  "emit JMP rel32 -> patch pos"
  (sa-b #xE9) (let ((p *sa-pos*)) (declare (type u32 p)) (sa-u32 0) p))

(defun x-patch (p)
  "patch rel32 at P to jump to current *sa-pos*"
  (declare (type u32 p))
  (sa-put-u32 p (wrap 32 (- *sa-pos* (+ p 4)))))

(defun x-patch-to (p target)
  "patch rel32 at P to jump to TARGET inside *sa-code*"
  (declare (type u32 p target))
  (sa-put-u32 p (wrap 32 (- target (+ p 4)))))

(defun sa-emit-x86-stubs (entry tls-init tls-init-size)
  "emit all pure-Lisp x86-64 standalone runtime stubs into *sa-code*"
  (declare (type u64 entry tls-init tls-init-size))
  (setq *sa-pos* 0 *sa-npatch* 0)
  ;; ---- _start -----------------------------------------------------------------------
  (setq *sa-off-start* *sa-pos*)
  (x-mov-rm 0 4 0)                                     ; mov rax, [rsp]          (argc)
  (x-lea-m 2 4 8)                                      ; lea rdx, [rsp+8]        (argv)
  (x-lea-sib 1 2 0 3 8)                                ; lea rcx, [rdx+rax*8+8]  (envp)
  (x-mov-rr 8 1)                                       ; mov r8, rcx             (auxv scan)
  (let ((laux *sa-pos*))
    (declare (type u32 laux))
    ;; cmp qword [r8], 0
    (x-rex 1 0 0 8) (sa-b #x83) (x-mem-tail 7 8 0) (sa-b 0)
    (x-lea-m 8 8 8)                                    ; lea r8, [r8+8] (preserves flags)
    (let ((j (x-jcc #x85))) (declare (type u32 j)) (x-patch-to j laux)))
  (x-lea-rip 3 0)                                      ; lea rbx, [rip + rt_vaddr]
  (x-mov-mr 3 0 0)                                     ; rt_argc = argc
  (x-mov-mr 3 8 2)                                     ; rt_argv = argv
  (x-mov-mr 3 16 1)                                    ; rt_envp = envp
  (x-mov-mr 3 24 8)                                    ; rt_auxv = auxv
  (x-alu-ri8 4 4 -16)                                  ; and rsp, -16
  (x-lea-m 7 3 64)                                     ; lea rdi, [rbx+64] (&cpu)
  (x-lea-rip 0 1)                                      ; lea rax, [rip + stack_top]
  (x-mov-mr 7 #x7F8 0)                                 ; cpu.r[255] = stack_top
  (x-lea-rip 12 2)                                     ; lea r12, [rip + tls_vaddr]
  (x-mov-mr 7 #x7E0 12)                                ; cpu.r[252] = tls_vaddr
  (when (> tls-init-size 0)
    (x-mov-rr 7 12)                                    ; rdi = tls_vaddr
    (x-mov-imm64 6 tls-init)                           ; rsi = tls_init
    (x-mov-imm64 1 tls-init-size)                      ; rcx = tls_init_size
    (sa-b #xF3) (sa-b #xA4)                            ; rep movsb
    (x-lea-m 7 3 64))                                  ; restore rdi = &cpu
  (x-mov-imm64 0 entry)                                ; rax = entry
  (x-mov-mr 7 #x800 0)                                 ; cpu.pc = entry
  (x-xor-rr32 6)                                       ; xor esi, esi (membase = 0)
  (sa-b #xBA) (sa-note *sa-pos* 3) (sa-u32 0)          ; mov edx, entry_block's place in .text
  (sa-b #xE8) (sa-note *sa-pos* 4) (sa-u32 0)          ; call .text's first byte, the enter stub (emitx86.lisp)
  ;; On return: movzx eax, byte ptr [rbx + 64 + 0x810]
  (x-rex 0 0 0 3) (sa-b #x0F) (sa-b #xB6) (x-mem-tail 0 3 (+ 64 #x810))
  (x-alu-ri8 7 0 3)                                    ; cmp rax, 3 (+exc-halt+)
  (let ((ok1 (x-jcc #x84)) (ok2 0) (to-exit 0))
    (declare (type u32 ok1 ok2 to-exit))
    (x-test-rr 0)                                      ; test rax, rax
    (setq ok2 (x-jcc #x84))
    (x-mov-imm32 7 3)                                  ; edi = 3 (exception)
    (setq to-exit (x-jmp))
    (x-patch ok1) (x-patch ok2)
    ;; movzx edi, byte ptr [rbx + 64] (cpu.r[0] & 0xFF)
    (x-rex 0 7 0 3) (sa-b #x0F) (sa-b #xB6) (x-mem-tail 7 3 64)
    (x-patch to-exit)
    (x-mov-imm32 0 231)                                ; SYS_exit_group
    (x-syscall))

  ;; ---- __cbc_sys_arg (rdi = cpu -> rax = len or -ENOENT) ----------------------------
  (sa-align 16)
  (setq *sa-off-arg* *sa-pos*)
  (let ((lcopy 0) (lenoent 0))
    (declare (type u32 lcopy lenoent))
    (x-mov-rm 0 7 0)                                   ; rax = i
    (x-lea-rip 1 0)                                    ; rcx = rt_vaddr
    ;; cmp rax, [rcx]
    (x-rex 1 0 0 1) (sa-b #x3B) (x-mem-tail 0 1 0)
    (let ((bad (x-jcc #x83)))                          ; jae lenoent
      (declare (type u32 bad))
      (x-mov-rm 2 1 8)                                 ; rdx = rt_argv
      (x-mov-rm-sib 6 2 0 3 0)                         ; rsi = rt_argv[i]
      ;; shared copy tail: rsi = NUL-terminated string, rdi = cpu (buf=[rdi+8], max=[rdi+16])
      (setq lcopy *sa-pos*)
      (x-xor-rr32 0)                                   ; rax = 0 (len)
      (let ((llen *sa-pos*))
        (declare (type u32 llen))
        ;; cmp byte [rsi+rax], 0
        (sa-b #x80) (x-sib-tail 7 6 0 0 0) (sa-b 0)
        (let ((ldone (x-jcc #x84)))
          (declare (type u32 ldone))
          (x-alu-ri8 0 0 1)                            ; rax++
          (let ((jb (x-jmp))) (declare (type u32 jb)) (x-patch-to jb llen))
          (x-patch ldone)))
      (x-mov-rm 8 7 8)                                 ; r8 = buf
      (x-test-rr 8)
      (let ((nobuf (x-jcc #x84)))
        (declare (type u32 nobuf))
        ;; cmp [rdi+16], rax (max vs len)
        (x-rex 1 0 0 7) (sa-b #x39) (x-mem-tail 0 7 16)
        (let ((nomax (x-jcc #x86)))                    ; jbe ret (max <= len)
          (declare (type u32 nomax))
          (x-xor-rr32 1)                               ; rcx = 0
          (let ((lcp *sa-pos*))
            (declare (type u32 lcp))
            ;; mov dl, [rsi+rcx]
            (sa-b #x8A) (x-sib-tail 2 6 1 0 0)
            ;; mov [r8+rcx], dl
            (x-rex 0 2 1 8) (sa-b #x88) (x-sib-tail 2 8 1 0 0)
            (x-alu-ri8 0 1 1)                          ; rcx++
            (x-cmp-rr 1 0)                             ; cmp rcx, rax
            (let ((jb (x-jcc #x86))) (declare (type u32 jb)) (x-patch-to jb lcp))) ; jbe lcp
          (x-patch nomax))
        (x-patch nobuf))
      (x-ret)
      (setq lenoent *sa-pos*)
      (x-patch bad)
      (x-mov-simm32 0 #xFFFFFFFE)                      ; -2 (-ENOENT)
      (x-ret))

    ;; ---- __cbc_sys_env (rdi = cpu -> rax = len or -ENOENT) --------------------------
    (sa-align 16)
    (setq *sa-off-env* *sa-pos*)
    (x-mov-rm 9 7 0)                                   ; r9 = name
    (x-test-rr 9)
    (let ((b1 (x-jcc #x84))) (declare (type u32 b1)) (x-patch-to b1 lenoent))
    ;; cmp byte [r9], 0
    (x-rex 0 0 0 9) (sa-b #x80) (x-mem-tail 7 9 0) (sa-b 0)
    (let ((b2 (x-jcc #x84))) (declare (type u32 b2)) (x-patch-to b2 lenoent))
    (x-lea-rip 1 0)                                    ; rcx = rt_vaddr
    (x-mov-rm 10 1 16)                                 ; r10 = rt_envp
    (let ((lnext *sa-pos*))
      (declare (type u32 lnext))
      (x-mov-rm 6 10 0)                                ; rsi = *r10
      (x-test-rr 6)
      (let ((b3 (x-jcc #x84))) (declare (type u32 b3)) (x-patch-to b3 lenoent))
      (x-alu-ri8 0 10 8)                               ; r10 += 8
      (x-xor-rr32 1)                                   ; rcx = 0
      (let ((lcmp *sa-pos*))
        (declare (type u32 lcmp))
        ;; mov al, [r9+rcx]
        (x-rex 0 0 1 9) (sa-b #x8A) (x-sib-tail 0 9 1 0 0)
        ;; test al, al
        (sa-b #x84) (x-modrm 3 0 0)
        (let ((lend (x-jcc #x84)))
          (declare (type u32 lend))
          ;; cmp [rsi+rcx], al
          (sa-b #x38) (x-sib-tail 0 6 1 0 0)
          (let ((jne1 (x-jcc #x85))) (declare (type u32 jne1)) (x-patch-to jne1 lnext))
          (x-alu-ri8 0 1 1)
          (let ((jb (x-jmp))) (declare (type u32 jb)) (x-patch-to jb lcmp))
          (x-patch lend)))
      ;; cmp byte [rsi+rcx], '=' (61)
      (sa-b #x80) (x-sib-tail 7 6 1 0 0) (sa-b 61)
      (let ((jne2 (x-jcc #x85))) (declare (type u32 jne2)) (x-patch-to jne2 lnext))
      (x-lea-sib 6 6 1 0 1)                            ; rsi = rsi + rcx + 1 (value!)
      (let ((jcpy (x-jmp))) (declare (type u32 jcpy)) (x-patch-to jcpy lcopy))))

  ;; ---- __cbc_sys_getauxval (rdi = cpu -> rax = val or 0) ----------------------------
  (sa-align 16)
  (setq *sa-off-auxv* *sa-pos*)
  (x-mov-rm 2 7 0)                                     ; rdx = type
  (x-lea-rip 1 0)                                      ; rcx = rt_vaddr
  (x-mov-rm 6 1 24)                                    ; rsi = rt_auxv
  (let ((lloop *sa-pos*))
    (declare (type u32 lloop))
    (x-mov-rm 0 6 0)                                   ; rax = key
    (x-test-rr 0)
    (let ((lnone (x-jcc #x84)))
      (declare (type u32 lnone))
      (x-cmp-rr 0 2)
      (let ((lfound (x-jcc #x84)))
        (declare (type u32 lfound))
        (x-alu-ri8 0 6 16)
        (let ((jb (x-jmp))) (declare (type u32 jb)) (x-patch-to jb lloop))
        (x-patch lfound)
        (x-mov-rm 0 6 8)
        (x-ret))
      (x-patch lnone)
      (x-xor-rr32 0)
      (x-ret)))

  ;; ---- __cbc_sys_map (rdi = cpu -> rax = 64 KiB aligned zero pages or -ENOMEM) ------
  (sa-align 16)
  (setq *sa-off-map* *sa-pos*)
  (x-push 3) (x-push 12) (x-push 13)                   ; save rbx, r12, r13
  (x-mov-rm 3 7 0)                                     ; rbx = n
  (x-test-rr 3)
  (let ((lnz (x-jcc #x85)))
    (declare (type u32 lnz))
    (x-mov-imm32 3 #x10000)
    (x-patch lnz))
  (x-alu-ri32 0 3 #xFFFF)                              ; add rbx, 65535
  (x-alu-ri32 4 3 #xFFFF0000)                          ; and rbx, -65536
  (x-xor-rr32 7)                                       ; rdi = NULL
  (x-lea-m 6 3 #x10000)                                ; rsi = n + 65536
  (x-mov-imm32 2 3)                                    ; rdx = PROT_READ|PROT_WRITE
  (x-mov-imm32 10 #x22)                                ; r10 = MAP_PRIVATE|MAP_ANONYMOUS
  (x-mov-simm32 8 #xFFFFFFFF)                          ; r8  = -1
  (x-xor-rr32 9)                                       ; r9  = 0
  (x-mov-imm32 0 9)                                    ; SYS_mmap
  (x-syscall)
  (x-alu-ri32 7 0 #xFFFFF001)                          ; cmp rax, -4095
  (let ((lfail (x-jcc #x83)))                          ; jae lfail
    (declare (type u32 lfail))
    (x-mov-rr 12 0)                                    ; r12 = raw
    (x-lea-m 13 0 #xFFFF)                              ; r13 = raw + 65535
    (x-alu-ri32 4 13 #xFFFF0000)                       ; r13 = aligned
    ;; unmap leading sliver if aligned > raw
    (x-mov-rr 6 13)
    (x-sub-rr 6 12)                                    ; rsi = lead = aligned - raw
    (let ((nolead (x-jcc #x84)))
      (declare (type u32 nolead))
      (x-mov-rr 7 12)
      (x-mov-imm32 0 11)                               ; SYS_munmap
      (x-syscall)
      (x-patch nolead))
    ;; unmap trailing sliver: trail = raw + 65536 - aligned
    (x-lea-m 6 12 #x10000)
    (x-sub-rr 6 13)
    (let ((notrail (x-jcc #x84)))
      (declare (type u32 notrail))
      (x-lea-sib 7 13 3 0 0)                           ; rdi = aligned + n
      (x-mov-imm32 0 11)                               ; SYS_munmap
      (x-syscall)
      (x-patch notrail))
    (x-mov-rr 0 13)                                    ; rax = aligned
    (x-pop 13) (x-pop 12) (x-pop 3) (x-ret)
    (x-patch lfail)
    (x-mov-simm32 0 #xFFFFFFF4)                        ; -12 (-ENOMEM)
    (x-pop 13) (x-pop 12) (x-pop 3) (x-ret))

  ;; ---- __cbc_sys_unmap (rdi = cpu -> rax) -------------------------------------------
  (sa-align 16)
  (setq *sa-off-unmap* *sa-pos*)
  (x-mov-rm 6 7 8)                                     ; rsi = n
  (x-mov-rm 7 7 0)                                     ; rdi = addr
  (x-mov-imm32 0 11)                                   ; SYS_munmap
  (x-syscall)
  (x-ret)

  ;; ---- __cbc_sys_open (rdi = cpu -> rax = fd or -errno) -----------------------------
  (sa-align 16)
  (setq *sa-off-open* *sa-pos*)
  (x-mov-rm 2 7 8)                                     ; rdx = flags
  ;; test rdx, ~0x643 (0xFFFFF9BC sign-extended)
  (x-rex 1 0 0 2) (sa-b #xF7) (x-modrm 3 0 2) (sa-u32 #xFFFFF9BC)
  (let ((bad1 (x-jcc #x85)) (bad2 0))
    (declare (type u32 bad1 bad2))
    (x-mov-rr 0 2)
    (x-alu-ri8 4 0 3)                                  ; rax &= 3
    (x-alu-ri8 7 0 3)                                  ; cmp rax, 3
    (setq bad2 (x-jcc #x84))
    (x-alu-ri32 1 2 #x80000)                           ; rdx |= O_CLOEXEC
    (x-mov-rm 10 7 16)                                 ; r10 = mode
    (x-mov-rm 6 7 0)                                   ; rsi = path
    (x-mov-simm32 7 #xFFFFFF9C)                        ; rdi = AT_FDCWD (-100)
    (x-mov-imm32 0 257)                                ; SYS_openat
    (x-syscall)
    (x-ret)
    (x-patch bad1) (x-patch bad2)
    (x-mov-simm32 0 #xFFFFFFEA)                        ; -22 (-EINVAL)
    (x-ret))

  ;; ---- __cbc_trap (rdi = cpu, rsi = insn -> al: 1=leave, 0=continue) ----------------
  ;; Resolves aot_rec_step: handles halt (#x3F) and div/rem (#x04..#x07) div-by-zero / INT_MIN/-1 wrap
  (sa-align 16)
  (setq *sa-off-trap* *sa-pos*)
  (x-mov-rr 0 6)
  ;; shr rax, 56
  (x-rex 1 0 0 0) (sa-b #xC1) (x-modrm 3 5 0) (sa-b 56)
  (x-alu-ri8 7 0 #x3F)                                 ; cmp rax, #x3F (halt)
  (let ((lhalt (x-jcc #x84)) (lill1 0) (lill2 0) (ldiv0 0))
    (declare (type u32 lhalt lill1 lill2 ldiv0))
    (x-alu-ri8 7 0 4)
    (setq lill1 (x-jcc #x82))                          ; jb illegal
    (x-alu-ri8 7 0 7)
    (setq lill2 (x-jcc #x87))                          ; ja illegal
    ;; w = (rsi >> 52) & 3 in rcx
    (x-mov-rr 1 6)
    (x-rex 1 0 0 1) (sa-b #xC1) (x-modrm 3 5 1) (sa-b 52)
    (x-alu-ri8 4 1 3)
    ;; rb = rsi & 0xFF in r8; r9 = cpu->r[rb]
    (x-mov-rr 8 6)
    (x-alu-ri32 4 8 #xFF)
    (x-mov-rm-sib 9 7 8 3 0)
    ;; mask r9 by w (0->8, 1->16, 2->32, 3->64)
    (x-alu-ri8 7 1 0)
    (let ((m0 (x-jcc #x85)))
      (declare (type u32 m0))
      (x-alu-ri32 4 9 #xFF)
      (x-patch m0))
    (x-alu-ri8 7 1 1)
    (let ((m1 (x-jcc #x85)))
      (declare (type u32 m1))
      (x-alu-ri32 4 9 #xFFFF)
      (x-patch m1))
    (x-alu-ri8 7 1 2)
    (let ((m2 (x-jcc #x85)))
      (declare (type u32 m2))
      ;; mov r9d, r9d (zero-extends low 32 bits)
      (x-rex 0 9 0 9) (sa-b #x89) (x-modrm 3 9 9)
      (x-patch m2))
    (x-test-rr 9)
    (setq ldiv0 (x-jcc #x84))                          ; jz divide-by-zero
    ;; INT_MIN / -1 wrap: rd = (rsi >> 32) & 0xFF in r8
    (x-mov-rr 8 6)
    (x-rex 1 0 0 8) (sa-b #xC1) (x-modrm 3 5 8) (sa-b 32)
    (x-alu-ri32 4 8 #xFF)
    (x-xor-rr32 9)                                     ; r9 = 0 (for rems)
    (x-alu-ri8 7 0 5)                                  ; op == 5 (divs)?
    (let ((notdiv (x-jcc #x85)))
      (declare (type u32 notdiv))
      ;; ra = (rsi >> 16) & 0xFF in rdx; r9 = masked cpu->r[ra]
      (x-mov-rr 2 6)
      (x-rex 1 0 0 2) (sa-b #xC1) (x-modrm 3 5 2) (sa-b 16)
      (x-alu-ri32 4 2 #xFF)
      (x-mov-rm-sib 9 7 2 3 0)
      (x-alu-ri8 7 1 0)
      (let ((k0 (x-jcc #x85))) (declare (type u32 k0)) (x-alu-ri32 4 9 #xFF) (x-patch k0))
      (x-alu-ri8 7 1 1)
      (let ((k1 (x-jcc #x85))) (declare (type u32 k1)) (x-alu-ri32 4 9 #xFFFF) (x-patch k1))
      (x-alu-ri8 7 1 2)
      (let ((k2 (x-jcc #x85))) (declare (type u32 k2))
        (x-rex 0 9 0 9) (sa-b #x89) (x-modrm 3 9 9) (x-patch k2))
      (x-patch notdiv))
    (x-mov-mr-sib 7 8 3 0 9)                           ; cpu->r[rd] = r9
    (x-mov-rm 9 7 #x800)                               ; r9 = cpu->pc
    (x-alu-ri8 0 9 8)                                  ; r9 += 8
    (x-mov-mr 7 #x800 9)                               ; cpu->pc = r9
    (x-mov-mr 7 #x808 9)                               ; cpu->npc = r9
    (x-xor-rr32 0) (x-ret)                             ; return 0 (continue)
    ;; halt -> exc = 3, return 1
    (x-patch lhalt)
    (sa-b #xC6) (x-mem-tail 0 7 #x810) (sa-b 3)
    (x-mov-imm32 0 1) (x-ret)
    ;; divide-by-zero -> exc = 2, return 1
    (x-patch ldiv0)
    (sa-b #xC6) (x-mem-tail 0 7 #x810) (sa-b 2)
    (x-mov-imm32 0 1) (x-ret)
    ;; illegal -> exc = 1, return 1
    (x-patch lill1) (x-patch lill2)
    (sa-b #xC6) (x-mem-tail 0 7 #x810) (sa-b 1)
    (x-mov-imm32 0 1) (x-ret))
  nil)

;;; ---- AArch64 mini stub emitter ------------------------------------------------------------------

(defun a-w (w) (declare (type u64 w)) (sa-u32 w))
(defun a-mov-r (rd rm)
  "ORR Xd, XZR, Xm"
  (declare (type u8 rd rm))
  (a-w (logior #xAA0003E0 (ash rm 16) rd)))
(defun a-movz (rd imm16 shift)
  (declare (type u8 rd shift) (type u32 imm16))
  (a-w (logior #xD2800000 (ash shift 21) (ash (logand imm16 #xFFFF) 5) rd)))
(defun a-movk (rd imm16 shift)
  (declare (type u8 rd shift) (type u32 imm16))
  (a-w (logior #xF2800000 (ash shift 21) (ash (logand imm16 #xFFFF) 5) rd)))
(defun a-movn (rd imm16)
  (declare (type u8 rd) (type u32 imm16))
  (a-w (logior #x92800000 (ash (logand imm16 #xFFFF) 5) rd)))
(defun a-mov-imm64 (rd v)
  (declare (type u8 rd) (type u64 v))
  (a-movz rd (ldb (byte 16 0) v) 0)
  (when (/= (ldb (byte 16 16) v) 0) (a-movk rd (ldb (byte 16 16) v) 1))
  (when (/= (ldb (byte 16 32) v) 0) (a-movk rd (ldb (byte 16 32) v) 2))
  (when (/= (ldb (byte 16 48) v) 0) (a-movk rd (ldb (byte 16 48) v) 3))
  nil)
(defun a-ldr64 (rt rn imm)
  "LDR Xt, [Xn, #imm] (8-byte aligned imm < 32768)"
  (declare (type u8 rt rn) (type u32 imm))
  (a-w (logior #xF9400000 (ash (ash imm -3) 10) (ash rn 5) rt)))
(defun a-str64 (rt rn imm)
  "STR Xt, [Xn, #imm]"
  (declare (type u8 rt rn) (type u32 imm))
  (a-w (logior #xF9000000 (ash (ash imm -3) 10) (ash rn 5) rt)))
(defun a-ldr32 (rt rn imm)
  (declare (type u8 rt rn) (type u32 imm))
  (a-w (logior #xB9400000 (ash (ash imm -2) 10) (ash rn 5) rt)))
(defun a-str32 (rt rn imm)
  (declare (type u8 rt rn) (type u32 imm))
  (a-w (logior #xB9000000 (ash (ash imm -2) 10) (ash rn 5) rt)))
(defun a-ldrb (rt rn imm)
  (declare (type u8 rt rn) (type u32 imm))
  (a-w (logior #x39400000 (ash imm 10) (ash rn 5) rt)))
(defun a-strb (rt rn imm)
  (declare (type u8 rt rn) (type u32 imm))
  (a-w (logior #x39000000 (ash imm 10) (ash rn 5) rt)))
(defun a-ldrb-reg (rt rn rm)
  (declare (type u8 rt rn rm))
  (a-w (logior #x38606800 (ash rm 16) (ash rn 5) rt)))
(defun a-strb-reg (rt rn rm)
  (declare (type u8 rt rn rm))
  (a-w (logior #x38206800 (ash rm 16) (ash rn 5) rt)))
(defun a-ldr64-lsl3 (rt rn rm)
  "LDR Xt, [Xn, Xm, LSL #3]"
  (declare (type u8 rt rn rm))
  (a-w (logior #xF8607800 (ash rm 16) (ash rn 5) rt)))
(defun a-str64-lsl3 (rt rn rm)
  "STR Xt, [Xn, Xm, LSL #3]"
  (declare (type u8 rt rn rm))
  (a-w (logior #xF8207800 (ash rm 16) (ash rn 5) rt)))
(defun a-add-imm (rd rn imm12)
  (declare (type u8 rd rn) (type u32 imm12))
  (a-w (logior #x91000000 (ash (logand imm12 #xFFF) 10) (ash rn 5) rd)))
(defun a-add-reg (rd rn rm &optional (lsl 0))
  (declare (type u8 rd rn rm lsl))
  (a-w (logior #x8B000000 (ash rm 16) (ash lsl 10) (ash rn 5) rd)))
(defun a-sub-reg (rd rn rm)
  (declare (type u8 rd rn rm))
  (a-w (logior #xCB000000 (ash rm 16) (ash rn 5) rd)))
(defun a-cmp-reg (rn rm)
  (declare (type u8 rn rm))
  (a-w (logior #xEB00001F (ash rm 16) (ash rn 5))))
(defun a-cmp-imm (rn imm12)
  (declare (type u8 rn) (type u32 imm12))
  (a-w (logior #xF100001F (ash (logand imm12 #xFFF) 10) (ash rn 5))))
(defun a-adrp-add (rd kind)
  (declare (type u8 rd kind))
  (sa-note *sa-pos* kind)
  (a-w (logior #x90000000 rd))
  (a-w (logior #x91000000 (ash rd 5) rd)))
(defun a-b () (let ((p *sa-pos*)) (declare (type u32 p)) (a-w #x14000000) p))
(defun a-cbz (rt) (declare (type u8 rt)) (let ((p *sa-pos*)) (declare (type u32 p)) (a-w (logior #xB4000000 rt)) p))
(defun a-cbnz (rt) (declare (type u8 rt)) (let ((p *sa-pos*)) (declare (type u32 p)) (a-w (logior #xB5000000 rt)) p))
(defun a-bcond (cc) (declare (type u8 cc)) (let ((p *sa-pos*)) (declare (type u32 p)) (a-w (logior #x54000000 cc)) p))
(defun a-patch-to (p target)
  (declare (type u32 p target))
  (let ((w (sa-get-u32 p)) (d (wrap 64 (- target p))))
    (declare (type u64 w d))
    (if (= (ldb (byte 6 26) w) 5)
        (sa-put-u32 p (logior (logand w #xFC000000) (ldb (byte 26 2) d)))
        (sa-put-u32 p (logior (logand w #xFF00001F) (ash (ldb (byte 19 2) d) 5))))))
(defun a-patch (p) (declare (type u32 p)) (a-patch-to p *sa-pos*))
(defun a-svc () (a-w #xD4000001))
(defun a-by-reg (word rd rn rm)
  "WORD, an instruction of three registers, of RD, RN and RM"
  (declare (type u32 word) (type u8 rd rn rm))
  (a-w (logior word (ash rm 16) (ash rn 5) rd)))
(defun a-ret () (a-w #xD65F03C0))

(defun sa-emit-a64-stubs (entry tls-init tls-init-size)
  "emit all pure-Lisp AArch64 standalone runtime stubs into *sa-code*"
  (declare (type u64 entry tls-init tls-init-size))
  (setq *sa-pos* 0 *sa-npatch* 0)
  ;; ---- _start -----------------------------------------------------------------------
  (setq *sa-off-start* *sa-pos*)
  (a-ldr64 0 31 0)                                     ; ldr x0, [sp]          (argc)
  (a-add-imm 1 31 8)                                   ; add x1, sp, #8        (argv)
  (a-add-reg 2 1 0 3)                                  ; add x2, x1, x0, lsl #3
  (a-add-imm 2 2 8)                                    ; add x2, x2, #8        (envp)
  (a-mov-r 3 2)                                        ; x3 = auxv scan
  (let ((laux *sa-pos*))
    (declare (type u32 laux))
    (a-ldr64 4 3 0)
    (a-add-imm 3 3 8)
    (let ((j (a-cbnz 4))) (declare (type u32 j)) (a-patch-to j laux)))
  (a-adrp-add 19 0)                                    ; x19 = rt_vaddr
  (a-str64 0 19 0)                                     ; rt_argc
  (a-str64 1 19 8)                                     ; rt_argv
  (a-str64 2 19 16)                                    ; rt_envp
  (a-str64 3 19 24)                                    ; rt_auxv
  ;; align sp to 16 bytes: mov x4, sp; and x4, x4, #-16; mov sp, x4
  (a-add-imm 4 31 0)
  (a-w (logior #x927CEC00 (ash 4 5) 4))                 ; and x4, x4, #~15 (N=1,immr=60,imms=59)
  (a-add-imm 31 4 0)
  (a-add-imm 0 19 64)                                  ; x0 = &cpu
  (a-adrp-add 5 1)                                     ; x5 = stack_top
  (a-str64 5 0 #x7F8)                                  ; cpu.r[255] = stack_top
  (a-adrp-add 6 2)                                     ; x6 = tls_vaddr
  (a-str64 6 0 #x7E0)                                  ; cpu.r[252] = tls_vaddr
  (when (> tls-init-size 0)
    (a-mov-imm64 7 tls-init)
    (a-mov-imm64 8 tls-init-size)
    (a-movz 9 0 0)
    (let ((ltls *sa-pos*))
      (declare (type u32 ltls))
      (a-cmp-reg 9 8)
      (let ((done (a-bcond 2)))                        ; b.hs
        (declare (type u32 done))
        (a-ldrb-reg 10 7 9)
        (a-strb-reg 10 6 9)
        (a-add-imm 9 9 1)
        (let ((jb (a-b))) (declare (type u32 jb)) (a-patch-to jb ltls))
        (a-patch done))))
  (a-mov-imm64 5 entry)
  (a-str64 5 0 #x800)                                  ; cpu.pc = entry
  (a-movz 1 0 0)                                       ; x1 = membase (0)
  (sa-note *sa-pos* 3) (a-w #x94000000)                ; bl entry_block
  (a-add-imm 20 19 64)                                 ; x20 = &cpu
  (a-ldrb 0 20 #x810)                                  ; cpu.exc
  (a-cmp-imm 0 3)
  (let ((ok1 (a-bcond 0)) (ok2 0) (to-exit 0))
    (declare (type u32 ok1 ok2 to-exit))
    (setq ok2 (a-cbz 0))
    (a-movz 0 3 0)
    (setq to-exit (a-b))
    (a-patch ok1) (a-patch ok2)
    (a-ldrb 0 20 0)                                    ; cpu.r[0] & 0xFF
    (a-patch to-exit)
    (a-movz 8 94 0)                                    ; SYS_exit_group
    (a-svc))

  ;; ---- __cbc_sys_arg (x0 = cpu -> x0) -----------------------------------------------
  (setq *sa-off-arg* *sa-pos*)
  (let ((lcopy 0) (lenoent 0))
    (declare (type u32 lcopy lenoent))
    (a-ldr64 1 0 0)                                    ; x1 = i
    (a-adrp-add 2 0)                                   ; x2 = rt_vaddr
    (a-ldr64 3 2 0)                                    ; x3 = rt_argc
    (a-cmp-reg 1 3)
    (let ((bad (a-bcond 2)))                           ; b.hs lenoent
      (declare (type u32 bad))
      (a-ldr64 3 2 8)                                  ; x3 = rt_argv
      (a-ldr64-lsl3 4 3 1)                             ; x4 = s = rt_argv[i]
      ;; shared copy tail: x0 = cpu, x4 = s
      (setq lcopy *sa-pos*)
      (a-movz 5 0 0)                                   ; x5 = len = 0
      (let ((llen *sa-pos*))
        (declare (type u32 llen))
        (a-ldrb-reg 6 4 5)
        (let ((ldone (a-cbz 6)))
          (declare (type u32 ldone))
          (a-add-imm 5 5 1)
          (let ((jb (a-b))) (declare (type u32 jb)) (a-patch-to jb llen))
          (a-patch ldone)))
      (a-ldr64 6 0 8)                                  ; x6 = buf
      (let ((nobuf (a-cbz 6)))
        (declare (type u32 nobuf))
        (a-ldr64 7 0 16)                               ; x7 = max
        (a-cmp-reg 7 5)
        (let ((nomax (a-bcond 9)))                     ; b.ls (max <= len)
          (declare (type u32 nomax))
          (a-movz 9 0 0)
          (let ((lcp *sa-pos*))
            (declare (type u32 lcp))
            (a-ldrb-reg 10 4 9)
            (a-strb-reg 10 6 9)
            (a-add-imm 9 9 1)
            (a-cmp-reg 9 5)
            (let ((jb (a-bcond 9))) (declare (type u32 jb)) (a-patch-to jb lcp))) ; b.ls
          (a-patch nomax))
        (a-patch nobuf))
      (a-mov-r 0 5) (a-ret)
      (setq lenoent *sa-pos*)
      (a-patch bad)
      (a-movn 0 1) (a-ret))                            ; -2 (-ENOENT)

    ;; ---- __cbc_sys_env (x0 = cpu -> x0) ---------------------------------------------
    (setq *sa-off-env* *sa-pos*)
    (a-ldr64 1 0 0)                                    ; x1 = name
    (let ((b1 (a-cbz 1))) (declare (type u32 b1)) (a-patch-to b1 lenoent))
    (a-ldrb 2 1 0)
    (let ((b2 (a-cbz 2))) (declare (type u32 b2)) (a-patch-to b2 lenoent))
    (a-adrp-add 2 0)
    (a-ldr64 3 2 16)                                   ; x3 = rt_envp
    (let ((lnext *sa-pos*))
      (declare (type u32 lnext))
      (a-ldr64 4 3 0)                                  ; x4 = *x3
      (let ((b3 (a-cbz 4))) (declare (type u32 b3)) (a-patch-to b3 lenoent))
      (a-add-imm 3 3 8)
      (a-movz 5 0 0)
      (let ((lcmp *sa-pos*))
        (declare (type u32 lcmp))
        (a-ldrb-reg 6 1 5)
        (let ((lend (a-cbz 6)))
          (declare (type u32 lend))
          (a-ldrb-reg 7 4 5)
          (a-cmp-reg 6 7)
          (let ((jne1 (a-bcond 1))) (declare (type u32 jne1)) (a-patch-to jne1 lnext))
          (a-add-imm 5 5 1)
          (let ((jb (a-b))) (declare (type u32 jb)) (a-patch-to jb lcmp))
          (a-patch lend)))
      (a-ldrb-reg 7 4 5)
      (a-cmp-imm 7 61)                                 ; '='
      (let ((jne2 (a-bcond 1))) (declare (type u32 jne2)) (a-patch-to jne2 lnext))
      (a-add-reg 4 4 5 0)
      (a-add-imm 4 4 1)
      (let ((jcpy (a-b))) (declare (type u32 jcpy)) (a-patch-to jcpy lcopy))))

  ;; ---- __cbc_sys_getauxval (x0 = cpu -> x0) -----------------------------------------
  (setq *sa-off-auxv* *sa-pos*)
  (a-ldr64 1 0 0)
  (a-adrp-add 2 0)
  (a-ldr64 3 2 24)
  (let ((lloop *sa-pos*))
    (declare (type u32 lloop))
    (a-ldr64 4 3 0)
    (let ((lnone (a-cbz 4)))
      (declare (type u32 lnone))
      (a-cmp-reg 4 1)
      (let ((lf (a-bcond 0)))
        (declare (type u32 lf))
        (a-add-imm 3 3 16)
        (let ((jb (a-b))) (declare (type u32 jb)) (a-patch-to jb lloop))
        (a-patch lf)
        (a-ldr64 0 3 8) (a-ret))
      (a-patch lnone)
      (a-movz 0 0 0) (a-ret)))

  ;; ---- __cbc_sys_map (x0 = cpu -> x0) -----------------------------------------------
  (setq *sa-off-map* *sa-pos*)
  (a-ldr64 9 0 0)                                      ; x9 = n
  (let ((lnz (a-cbnz 9)))
    (declare (type u32 lnz))
    (a-movz 9 1 1)                                     ; 65536
    (a-patch lnz))
  (a-movz 10 #xFFFF 0)
  (a-add-reg 9 9 10 0)
  (a-w (logior #x9270BC00 (ash 9 5) 9))                ; and x9, x9, #~0xFFFF (N=1,immr=48,imms=47)
  (a-movz 0 0 0)                                       ; addr = NULL
  (a-movz 11 1 1)                                      ; x11 = 65536
  (a-add-reg 1 9 11 0)                                 ; len = n + 65536
  (a-movz 2 3 0)                                       ; PROT_READ|PROT_WRITE
  (a-movz 3 #x22 0)                                    ; MAP_PRIVATE|MAP_ANONYMOUS
  (a-movn 4 0)                                         ; fd = -1
  (a-movz 5 0 0)                                       ; off = 0
  (a-movz 8 222 0)                                     ; SYS_mmap
  (a-svc)
  (a-movn 12 #xFFE)                                    ; -4095
  (a-cmp-reg 0 12)
  (let ((lfail (a-bcond 2)))                           ; b.hs lfail
    (declare (type u32 lfail))
    (a-mov-r 12 0)                                     ; x12 = raw
    (a-add-reg 13 0 10 0)
    (a-w (logior #x9270BC00 (ash 13 5) 13))            ; x13 = aligned
    (a-sub-reg 1 13 12)                                ; lead
    (let ((nolead (a-cbz 1)))
      (declare (type u32 nolead))
      (a-mov-r 0 12) (a-movz 8 215 0) (a-svc)
      (a-patch nolead))
    (a-add-reg 1 12 11 0)
    (a-sub-reg 1 1 13)                                 ; trail
    (let ((notrail (a-cbz 1)))
      (declare (type u32 notrail))
      (a-add-reg 0 13 9 0) (a-movz 8 215 0) (a-svc)
      (a-patch notrail))
    (a-mov-r 0 13) (a-ret)
    (a-patch lfail)
    (a-movn 0 11) (a-ret))                             ; -12 (-ENOMEM)

  ;; ---- __cbc_sys_unmap (x0 = cpu -> x0) ---------------------------------------------
  (setq *sa-off-unmap* *sa-pos*)
  (a-ldr64 1 0 8)
  (a-ldr64 0 0 0)
  (a-movz 8 215 0)                                     ; SYS_munmap
  (a-svc) (a-ret)

  ;; ---- __cbc_sys_open (x0 = cpu -> x0) ----------------------------------------------
  (setq *sa-off-open* *sa-pos*)
  (a-ldr64 2 0 8)                                      ; x2 = flags
  (a-mov-imm64 9 #xFFFFFFFFFFFFF9BC)                   ; ~0x643
  (a-w (logior #xEA00001F (ash 9 16) (ash 2 5)))       ; tst x2, x9
  (let ((bad1 (a-bcond 1)) (bad2 0))                   ; b.ne bad
    (declare (type u32 bad1 bad2))
    (a-w (logior #x92400400 (ash 2 5) 9))              ; and x9, x2, #3
    (a-cmp-imm 9 3)
    (setq bad2 (a-bcond 0))
    (a-movz 9 8 1)                                     ; 0x80000 (O_CLOEXEC)
    (a-w (logior #xAA000000 (ash 9 16) (ash 2 5) 2))   ; orr x2, x2, x9
    (a-ldr64 3 0 16)                                   ; mode
    (a-ldr64 1 0 0)                                    ; path
    (a-movn 0 99)                                      ; AT_FDCWD (-100)
    (a-movz 8 56 0)                                    ; SYS_openat
    (a-svc) (a-ret)
    (a-patch bad1) (a-patch bad2)
    (a-movn 0 21) (a-ret))                             ; -22 (-EINVAL)

  ;; ---- __cbc_sys_stat (x0 = cpu, x1 = mode: 0=stat 1=fstat 2=lstat -> x0) -----------
  (setq *sa-off-stat* *sa-pos*)
  (a-ldr64 10 0 8)                                     ; x10 = user buf (144B xcc struct stat)
  (a-cmp-imm 1 1)
  (let ((is-fstat (a-bcond 0)) (done-sc 0))
    (declare (type u32 is-fstat done-sc))
    ;; stat (0) or lstat (2): newfstatat(AT_FDCWD, path, buf, mode==2 ? AT_SYMLINK_NOFOLLOW(0x100) : 0)
    (a-movz 3 0 0)
    (a-cmp-imm 1 2)
    (let ((not-l (a-bcond 1))) (declare (type u32 not-l)) (a-movz 3 #x100 0) (a-patch not-l))
    (a-ldr64 1 0 0)                                    ; path
    (a-mov-r 2 10)                                     ; buf
    (a-movn 0 99)                                      ; AT_FDCWD
    (a-movz 8 79 0)                                    ; SYS_newfstatat
    (a-svc)
    (setq done-sc (a-b))
    (a-patch is-fstat)
    (a-ldr64 0 0 0)                                    ; fd
    (a-mov-r 1 10)                                     ; buf
    (a-movz 8 80 0)                                    ; SYS_fstat
    (a-svc)
    (a-patch done-sc))
  ;; Convert AArch64 128B kernel struct stat in-place at x10 to xcc 144B layout when x0 == 0
  (let ((err (a-cbnz 0)))
    (declare (type u32 err))
    (a-ldr32 1 10 16)                                  ; st_mode
    (a-ldr32 2 10 20)                                  ; st_nlink
    (a-ldr32 3 10 24)                                  ; st_uid
    (a-ldr32 4 10 28)                                  ; st_gid
    (a-ldr64 5 10 32)                                  ; st_rdev
    (a-ldr32 6 10 56)                                  ; st_blksize
    (a-str64 2 10 16)                                  ; xcc st_nlink (u64 @ 16)
    (a-str32 1 10 24)                                  ; xcc st_mode  (u32 @ 24)
    (a-str32 3 10 28)                                  ; xcc st_uid   (u32 @ 28)
    (a-str32 4 10 32)                                  ; xcc st_gid   (u32 @ 32)
    (a-str32 31 10 36)                                 ; pad0 = 0
    (a-str64 5 10 40)                                  ; xcc st_rdev  (u64 @ 40)
    (a-str64 6 10 56)                                  ; xcc st_blksize (s64 @ 56)
    (a-patch err))
  (a-ret)

  ;; ---- __cbc_trap (x0 = cpu, x1 = insn -> w0: 1=leave, 0=continue) ------------------
  (setq *sa-off-trap* *sa-pos*)
  (a-w (logior #xD378FC00 (ash 1 5) 2))                ; lsr x2, x1, #56 (op)
  (a-cmp-imm 2 #x3F)
  (let ((lhalt (a-bcond 0)) (lill1 0) (lill2 0) (ldiv0 0))
    (declare (type u32 lhalt lill1 lill2 ldiv0))
    (a-cmp-imm 2 4)
    (setq lill1 (a-bcond 3))                           ; b.lo
    (a-cmp-imm 2 7)
    (setq lill2 (a-bcond 8))                           ; b.hi
    ;; a division: here a block has no native one, so its step divides; x86-64's comes only where its own would trap
    (a-w (logior #xD374D400 (ash 1 5) 3))              ; ubfx x3, x1, #52, #2 (w)
    (a-movz 7 8 0) (a-by-reg #x9AC02000 7 7 3)         ; x7 = 8 << w, lsl
    (a-movz 9 64 0) (a-sub-reg 7 9 7)                  ; x7 = 64 less the width
    (a-w (logior #x92401C00 (ash 1 5) 4))              ; and x4, x1, #0xFF (rb)
    (a-w (logior #xD3505C00 (ash 1 5) 6))              ; ubfx x6, x1, #16, #8 (ra)
    (a-ldr64-lsl3 5 0 4) (a-ldr64-lsl3 6 0 6)          ; x5 = the divisor, x6 = the dividend
    (a-by-reg #x9AC02000 5 5 7) (a-by-reg #x9AC02000 6 6 7)       ; their low bits at the top
    (setq ldiv0 (a-cbz 5))
    (a-w (logior #x92400000 (ash 2 5) 8))              ; and x8, x2, #1: divs, rems
    (let ((unsigned (a-cbz 8)) (divided 0))
      (declare (type u32 unsigned divided))
      (a-by-reg #x9AC02800 5 5 7) (a-by-reg #x9AC02800 6 6 7)     ; asr, and the smallest by -1 is itself
      (a-by-reg #x9AC00C00 9 6 5)                      ; sdiv x9, x6, x5
      (setq divided (a-b))
      (a-patch unsigned)
      (a-by-reg #x9AC02400 5 5 7) (a-by-reg #x9AC02400 6 6 7)     ; lsr
      (a-by-reg #x9AC00800 9 6 5)                      ; udiv x9, x6, x5
      (a-patch divided))
    (a-cmp-imm 2 6)
    (let ((quotient (a-bcond 3)))                      ; b.lo
      (declare (type u32 quotient))
      (a-w (logior #x9B008000 (ash 5 16) (ash 6 10) (ash 9 5) 9)) ; msub x9, x9, x5, x6: the dividend less it
      (a-patch quotient))
    (a-by-reg #x9AC02000 9 9 7) (a-by-reg #x9AC02400 5 9 7)       ; x5 = its low bits, zeros above
    (a-w (logior #xD3609C00 (ash 1 5) 4))              ; ubfx x4, x1, #32, #8 (rd)
    (a-str64-lsl3 5 0 4)                               ; cpu->r[rd] = x5
    (a-ldr64 5 0 #x800)
    (a-add-imm 5 5 8)
    (a-str64 5 0 #x800)
    (a-str64 5 0 #x808)
    (a-movz 0 0 0) (a-ret)
    (a-patch lhalt) (a-movz 5 3 0) (a-strb 5 0 #x810) (a-movz 0 1 0) (a-ret)
    (a-patch ldiv0) (a-movz 5 2 0) (a-strb 5 0 #x810) (a-movz 0 1 0) (a-ret)
    (a-patch lill1) (a-patch lill2) (a-movz 5 1 0) (a-strb 5 0 #x810) (a-movz 0 1 0) (a-ret))
  nil)

(defun sa-patch-stubs (stub-vaddr rt-vaddr stack-top-vaddr tls-vaddr entry-vaddr text-vaddr)
  "resolve all symbolic address patches inside *sa-code*"
  (declare (type u64 stub-vaddr rt-vaddr stack-top-vaddr tls-vaddr entry-vaddr text-vaddr))
  (dotimes (i *sa-npatch*)
    (let* ((at (aref *sa-patch-at* i))
           (kind (aref *sa-patch-kind* i))
           (place (+ stub-vaddr at))
           (target (case kind (0 rt-vaddr) (1 stack-top-vaddr) (2 tls-vaddr) (4 text-vaddr) (t entry-vaddr))))
      (declare (type u32 at) (type u8 kind) (type u64 place target))
      (if (= *elf-machine* +em-x86-64+)
          (sa-put-u32 at (wrap 32 (- target (if (= kind 3) text-vaddr (+ place 4)))))
          (if (= kind 3)
              ;; A64 BL imm26
              (let ((d (wrap 64 (- target place))))
                (declare (type u64 d))
                (sa-put-u32 at (logior #x94000000 (ldb (byte 26 2) d))))
              ;; A64 ADRP + ADD lo12
              (let ((v (wrap 64 (- (logand target (lognot #xFFF)) (logand place (lognot #xFFF))))))
                (declare (type u64 v))
                (sa-put-u32 at (logior (logand (sa-get-u32 at) #x9F00001F)
                                       (ash (ldb (byte 2 12) v) 29) (ash (ldb (byte 19 14) v) 5)))
                (sa-put-u32 (+ at 4) (logior (logand (sa-get-u32 (+ at 4)) #xFFC003FF)
                                             (ash (ldb (byte 12 0) target) 10))))))))
  nil)

;;; Dynamic ET_EXEC shares the fixed image, entry and syscall stubs with --standalone.
;;; Its RW prefix holds the loader tables. Only the GOT jump stubs live in RX.
(defconstant +dyn-libs+ 128)
(declaim (type u32 *dyn-nlib* *dyn-nsym* *dyn-strsz*)
         (type (simple-array u32 (128)) *dyn-arg*))
(defparameter *dyn-nlib* 0)
(defparameter *dyn-nsym* 0)
(defparameter *dyn-strsz* 1)
(defparameter *dyn-arg* (make-array +dyn-libs+ :element-type '(unsigned-byte 32) :initial-element 0))

(defun dyn-add (arg len)
  (declare (type u32 arg len))
  (when (or (>= *dyn-nlib* +dyn-libs+) (= len 0) (>= len 4096)) (return-from dyn-add 0))
  (setf (aref *dyn-arg* *dyn-nlib*) arg)
  (setq *dyn-nlib* (+ *dyn-nlib* 1) *dyn-strsz* (+ *dyn-strsz* len 1))
  1)

(defun dyn-import (k r name)
  (declare (type u32 k r) (type u64 name))
  (let ((j *dyn-nsym*) (len (so-cstr-len name)))
    (declare (type u32 j len))
    (when (or (>= j +so-max-ext+) (>= len 4096)) (return-from dyn-import 0))
    (setf (aref *so-ext-sym* j) k (aref *so-ext-str* j) *dyn-strsz*
          (aref *so-ext-is-fn* j) (if (= (aref *elf-rel-sec* r) +elf-text+) 1 0)
          (aref *so-ext-got* j) (if (= (aref *elf-rel-sec* r) +elf-text+) (+ j 1) r)
          (aref *exe-host* k) 1)
    (setq *dyn-nsym* (+ j 1) *dyn-strsz* (+ *dyn-strsz* len 1))
    1))

(defun dyn-size ()
  (if (= *dyn-nlib* 0) 0
      (elf-align (+ (* 16 (+ *dyn-nlib* 9)) (* 56 (+ *dyn-nsym* 1))
                    12 (* 4 (+ *dyn-nsym* 1)) *dyn-strsz*) 64)))

(defun dyn-write (d va plt pc image table-sz)
  (declare (type u64 d va plt pc image table-sz))
  (let* ((n *dyn-nsym*) (sym (* 16 (+ *dyn-nlib* 9))) (rela (+ sym (* 24 (+ n 1))))
         (got (+ rela (* 24 (+ n 1)))) (hash (+ got (* 8 (+ n 1))))
         (str (+ hash 12 (* 4 (+ n 1)))) (p 1) (a64 (= *elf-machine* +em-aarch64+)))
    (declare (type u32 n sym rela got hash str p))
    (dotimes (i *dyn-nlib*)
      (let ((len (lib::host-arg (aref *dyn-arg* i) (+ d str p) 4096)))
        (declare (type (signed-byte 64) len))
        (when (or (< len 1) (>= len 4096)) (return-from dyn-write 0))
        (so-dyn (+ d (* i 16)) +dt-needed+ p)
        (setq p (+ p len 1))))
    (let ((q (+ d (* 16 *dyn-nlib*))))
      (declare (type u64 q))
      (so-dyn q +dt-hash+ (+ va hash))
      (so-dyn (+ q 16) +dt-strtab+ (+ va str))
      (so-dyn (+ q 32) +dt-strsz+ *dyn-strsz*)
      (so-dyn (+ q 48) +dt-symtab+ (+ va sym))
      (so-dyn (+ q 64) +dt-syment+ 24)
      (so-dyn (+ q 80) +dt-rela+ (+ va rela))
      (so-dyn (+ q 96) +dt-relasz+ (* (+ n 1) 24))
      (so-dyn (+ q 112) +dt-relaent+ 24))
    ;; The reserved GOT word points at _DYNAMIC.
    (so-rela (+ d rela) (+ va got) 0 (if a64 +r-aarch64-relative+ 8) va)
    ;; One empty SysV bucket. All symbols here are undefined.
    (elf-put 4 (+ d hash) 1)
    (elf-put 4 (+ d hash 4) (+ n 1))
    (dotimes (j n)
      (let* ((k (aref *so-ext-sym* j)) (name (+ *elf-strtab* (aref *elf-sym-name* k)))
             (off (aref *so-ext-str* j)) (id (+ j 1)) (s (+ d sym (* id 24)))
             (stub (+ pc (* j 16))) (slot (+ va got (* id 8))))
        (declare (type u32 k off id) (type u64 name s stub slot))
        (dotimes (i (so-cstr-len name)) (mem-write 8 (+ d str off i) (mem-read 8 (+ name i))))
        (elf-put 4 s off)
        (mem-write 8 (+ s 4) 16)
        ;; For an object the image's host address word already serves as its GOT slot.
        (when (= (aref *so-ext-is-fn* j) 0)
          (setq slot (+ image (- (aref *elf-rel-offset* (aref *so-ext-got* j)) table-sz))))
        (so-rela (+ d rela (* id 24)) slot id (if a64 +r-aarch64-glob-dat+ 6) 0)
        (setf (aref *exe-host* k) (if (= (aref *so-ext-is-fn* j) 1) stub 0))
        (when (and (not a64) (= (aref *so-ext-is-fn* j) 1))
          (elf-put 2 (+ plt (* j 16)) #x25FF)
          (elf-put 4 (+ plt (* j 16) 2) (- slot (+ stub 6))))))
    (if a64 (so-emit-plt-island plt pc (+ va got) n) 1)))

(defun sa-resolve-syms (stub-vaddr first-data end-data)
  "resolve every undefined symbol referenced by a relocation to its pure-Lisp standalone stub -> 1 or 0"
  (declare (type u64 stub-vaddr first-data end-data))
  (dotimes (k *elf-nsyms*) (setf (aref *exe-host* k) 0))
  (let ((ok 1))
    (declare (type u8 ok))
    (dotimes (r *elf-nrel*)
      (unless (or (= (aref *elf-rel-sec* r) +elf-text+)
                  (and (> *dyn-nlib* 0) (= (aref *elf-rel-sec* r) +elf-data+)
                       (>= (aref *elf-rel-offset* r) first-data)
                       (<= (aref *elf-rel-offset* r) (- end-data 8))
                       (= (aref *elf-sym-sec* (aref *elf-rel-sym* r)) +elf-undef+)))
        (sa-say "unsupported external data relocation") (host-newline)
        (return-from sa-resolve-syms 0))
      (let ((k (aref *elf-rel-sym* r)))
        (declare (type u32 k))
        (when (and (= (aref *elf-sym-sec* k) +elf-undef+) (= (aref *exe-host* k) 0))
          (let* ((s (+ *elf-strtab* (aref *elf-sym-name* k)))
                 (addr (cond ((exe-name-is s "aot_rec_step") (+ stub-vaddr *sa-off-trap*))
                             ((exe-name-is s "__cbc_sys_arg") (+ stub-vaddr *sa-off-arg*))
                             ((exe-name-is s "__cbc_sys_env") (+ stub-vaddr *sa-off-env*))
                             ((exe-name-is s "__cbc_sys_map") (+ stub-vaddr *sa-off-map*))
                             ((exe-name-is s "__cbc_sys_unmap") (+ stub-vaddr *sa-off-unmap*))
                             ((exe-name-is s "__cbc_sys_open") (+ stub-vaddr *sa-off-open*))
                             ((exe-name-is s "__cbc_sys_getauxval") (+ stub-vaddr *sa-off-auxv*))
                             ((and (= *elf-machine* +em-aarch64+) (exe-name-is s "__cbc_sys_stat"))
                              (+ stub-vaddr *sa-off-stat*))
                             (t 0))))
            (declare (type u64 s addr))
            (cond ((/= addr 0) (setf (aref *exe-host* k) addr))
                  ((> *dyn-nlib* 0) (when (= (dyn-import k r s) 0) (return-from sa-resolve-syms 0)))
                  (t
                  (sa-say "the program references ")
                  (let ((i 0))
                    (declare (type u32 i))
                    (loop (let ((c (mem-read 8 (+ s i))))
                            (declare (type u8 c))
                            (when (or (= c 0) (>= i 200)) (return))
                            (host-write-char c)
                            (setq i (+ i 1)))))
                  (host-write-string ", which has no C runtime in --standalone mode")
                  (host-newline)
                  (setq ok 0)))))))
    ok))

(defun elf-standalone-write (ea room img-load base entry words ncode bss flags
                             tls-size tls-init tls-init-size entry-off)
  "write a zero-runtime static Linux ELF64 executable at EA (in ROOM bytes) -> size or 0"
  (declare (type u64 ea room img-load base entry words ncode bss flags
                 tls-size tls-init tls-init-size entry-off))
  (when (= *elf-failed* 1)
    (elf-full ".text's bytes" *elf-ntext* *elf-text-room*)
    (elf-full ".data's bytes" *elf-ndata* *elf-data-room*)
    (elf-full "the string table's bytes" *elf-nstrtab* *elf-strtab-room*)
    (elf-full "the symbols" *elf-nsyms* +elf-max-syms+)
    (elf-full "the relocations" *elf-nrel* +elf-max-relocs+)
    (return-from elf-standalone-write 0))
  (when (and (/= *elf-machine* +em-x86-64+) (/= *elf-machine* +em-aarch64+))
    (sa-say "--standalone is supported for x86-64 and AArch64 ELF executables only") (host-newline)
    (return-from elf-standalone-write 0))
  (when (or (= entry 0) (= entry-off 0))
    (sa-say "the image has no entry block (requires an executable image with __xcc_start)") (host-newline)
    (return-from elf-standalone-write 0))
  (if (= *elf-machine* +em-x86-64+)
      (sa-emit-x86-stubs entry tls-init tls-init-size)
      (sa-emit-a64-stubs entry tls-init tls-init-size))
  (let* ((align (if (and (= *elf-machine* +em-aarch64+) (= (logand base #x3FFF) 0)) #x4000 #x1000))
         (code-bytes (* 8 ncode))
         (img-bytes (* 8 words))
         (raw-skip (if (/= (logand flags 2) 0) (logand code-bytes (lognot (- align 1))) 0))
         (skip (if (and (> tls-init-size 0) (< tls-init (+ base raw-skip))) 0 raw-skip))
         (img-vaddr (+ base skip))
         (img-filesz (- img-bytes skip))
         (img-memsz (+ img-filesz bss))
         (has-img (if (> img-memsz 0) 1 0))
         (img-end (+ base img-bytes bss))
         (dyn (if (> *dyn-nlib* 0) 1 0))
         (nph (+ 3 has-img (* dyn 3)))
         (interp (+ 64 (* 56 nph)))
         (stub-off (elf-align (+ interp (* dyn 32)) 16))
         (text-seg-vaddr (elf-align (+ img-end #x10000) align))
         (stub-vaddr (+ text-seg-vaddr stub-off))
         (table-sz (* 4 ncode))
         (resolved (sa-resolve-syms stub-vaddr (+ table-sz skip) (+ table-sz img-bytes)))
         (prefix (dyn-size))
         (plt (elf-align (+ stub-off *sa-pos*) 16))
         (ftext (+ plt (* 16 *dyn-nsym*)))
         (text-vaddr (+ text-seg-vaddr ftext))
         (code-filesz (+ ftext *elf-ntext*))
         (fdyn (elf-align code-filesz align))
         (ftable (+ fdyn prefix))
         (rw (+ text-seg-vaddr fdyn))
         (data-seg-vaddr (+ rw prefix))
         (rt-off (elf-align table-sz 64))
         (rt-vaddr (+ data-seg-vaddr rt-off))
         (tls-off (elf-align (+ rt-off 64 2112) 64))
         (tls-vaddr (+ data-seg-vaddr tls-off))
         (tls-alloc (max 64 (elf-align tls-size 64)))
         (stack-base-off (elf-align (+ tls-off tls-alloc) 4096))
         (stack-top-off (+ stack-base-off +sa-stack-size+))
         (stack-top-vaddr (+ data-seg-vaddr stack-top-off))
         (entry-vaddr (+ text-vaddr (- entry-off 1)))
         (fimg (if (> img-filesz 0) (elf-align (+ ftable table-sz) align) 0))
         (size (if (> img-filesz 0) (+ fimg img-filesz) (+ ftable table-sz))))
    (declare (type u64 align code-bytes img-bytes raw-skip skip img-vaddr img-filesz img-memsz img-end
                   stub-off ftext text-seg-vaddr stub-vaddr text-vaddr code-filesz ftable data-seg-vaddr
                   table-sz rt-off rt-vaddr tls-off tls-vaddr tls-alloc stack-base-off stack-top-off
                   stack-top-vaddr entry-vaddr fimg size)
             (type u32 has-img nph interp dyn resolved) (type u64 prefix plt fdyn rw))
    (when (= resolved 0) (return-from elf-standalone-write 0))
    (when (or (> size room) (>= (+ data-seg-vaddr stack-top-off) #x100000000000))
      (elf-full "the standalone executable's bytes" size room)
      (return-from elf-standalone-write 0))
    (sa-patch-stubs stub-vaddr rt-vaddr stack-top-vaddr tls-vaddr entry-vaddr text-vaddr)
    (dotimes (i size) (mem-write 8 (+ ea i) 0))
    (dotimes (i *sa-pos*) (mem-write 8 (+ ea stub-off i) (aref *sa-code* i)))
    (dotimes (i *elf-ntext*) (mem-write 8 (+ ea ftext i) (mem-read 8 (+ *elf-text* i))))
    (dotimes (i table-sz) (mem-write 8 (+ ea ftable i) (mem-read 8 (+ *elf-data* i))))
    (when (> img-filesz 0)
      (dotimes (i img-filesz) (mem-write 8 (+ ea fimg i) (mem-read 8 (+ img-load skip i)))))
    (setf (aref *exe-sec-base* 1) text-vaddr (aref *exe-sec-base* 2) data-seg-vaddr (aref *exe-sec-base* 3) 0
          (aref *exe-sec-file* 1) (+ ea ftext) ;; .data relocations use the original table + image offsets, before the code-page skip.
          (aref *exe-sec-file* 2) (if (= dyn 1) (- (+ ea fimg) table-sz skip) (+ ea ftable)) (aref *exe-sec-file* 3) 0)
    (when (or (and (= dyn 1) (= (dyn-write (+ ea fdyn) rw (+ ea plt) (+ text-seg-vaddr plt) base table-sz) 0))
              (= (exe-relocate) 0))
      (return-from elf-standalone-write 0))
    ;; ELF64 header
    (mem-write 8 ea #x7F) (mem-write 8 (+ ea 1) 69) (mem-write 8 (+ ea 2) 76) (mem-write 8 (+ ea 3) 70)
    (mem-write 8 (+ ea 4) 2) (mem-write 8 (+ ea 5) 1) (mem-write 8 (+ ea 6) 1)
    (elf-put 2 (+ ea 16) 2) (elf-put 2 (+ ea 18) *elf-machine*) (elf-put 4 (+ ea 20) 1)
    (elf-put 8 (+ ea 24) (+ stub-vaddr *sa-off-start*))
    (elf-put 8 (+ ea 32) 64) (elf-put 8 (+ ea 40) 0) (elf-put 4 (+ ea 48) 0)
    (elf-put 2 (+ ea 52) 64) (elf-put 2 (+ ea 54) 56) (elf-put 2 (+ ea 56) nph)
    (elf-put 2 (+ ea 58) 64) (elf-put 2 (+ ea 60) 0) (elf-put 2 (+ ea 62) 0)
    ;; Program headers in ascending p_vaddr order
    (let ((ph (+ ea 64)))
      (declare (type u64 ph))
      (when (= dyn 1)
        (let ((len (if (= *elf-machine* +em-aarch64+)
                       (so-put-lit (+ ea interp) "/lib/ld-linux-aarch64.so.1")
                       (so-put-lit (+ ea interp) "/lib64/ld-linux-x86-64.so.2")))
              (sz (* 16 (+ *dyn-nlib* 9))))
          (declare (type u32 len sz))
          (exe-phdr ph +pt-phdr+ 4 64 (+ text-seg-vaddr 64) (* 56 nph) (* 56 nph) 8)
          (exe-phdr (+ ph 56) +pt-interp+ 4 interp (+ text-seg-vaddr interp) len len 1)
          (exe-phdr (+ ph 112) +pt-dynamic+ 6 fdyn rw sz sz 8)
          (setq ph (+ ph 168))))
      (when (= has-img 1)
        (exe-phdr ph +pt-load+ 6 fimg img-vaddr img-filesz img-memsz align)
        (setq ph (+ ph 56)))
      (exe-phdr ph +pt-load+ 5 0 text-seg-vaddr code-filesz code-filesz align)
      (exe-phdr (+ ph 56) +pt-load+ 6 fdyn rw (+ prefix table-sz) (+ prefix stack-top-off) align)
      (exe-phdr (+ ph 112) +pt-gnu-stack+ 6 0 0 0 0 16))
    (if (= (dwarf-active-p) 1)
        (dwarf-append-exe ea size room text-vaddr ftext *elf-ntext*)
        size)))
