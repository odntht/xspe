;;;; state.lisp - National Semiconductor NS32000 architectural state, memory, stream and flags.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.ns32k)

(defmacro n32 (x) `(logand ,x #xFFFFFFFF))

;;; ---- PSR bit constants (16-bit Processor Status Register) ----
(defconstant +psr-c+ #x0001)  ; Carry
(defconstant +psr-t+ #x0002)  ; Trace
(defconstant +psr-l+ #x0004)  ; Low (unsigned less-than)
(defconstant +psr-f+ #x0020)  ; Flag (signed overflow, bit test, bounds check, string match)
(defconstant +psr-z+ #x0040)  ; Zero
(defconstant +psr-n+ #x0080)  ; Negative (signed less-than)
(defconstant +psr-u+ #x0100)  ; User mode (0=supervisor, 1=user)
(defconstant +psr-s+ #x0200)  ; Stack select (0=SP0, 1=SP1)
(defconstant +psr-p+ #x0400)  ; Trace pending
(defconstant +psr-i+ #x0800)  ; Interrupt enable

;;; ---- Exception codes ----
(defconstant +exc-none+    0)
(defconstant +exc-illegal+ 1)  ; UND (undefined instruction)
(defconstant +exc-dvz+     2)  ; DVZ (integer divide by zero)
(defconstant +exc-flg+     3)  ; FLG (flag trap)
(defconstant +exc-svc+     4)  ; SVC (supervisor call)
(defconstant +exc-bpt+     5)  ; BPT (breakpoint trap)
(defconstant +exc-priv+    6)  ; ILL (privileged instruction in user mode)
(defconstant +exc-fpu+     7)  ; FPU trap
(defconstant +exc-refused+ 8)  ; Refused (unimplemented / reserved addressing mode)

;;; ---- Operand descriptor kinds (stored inline on NS32K-CPU to avoid consing) ----
(defconstant +opk-gpr+ 0)
(defconstant +opk-fpr+ 1)
(defconstant +opk-mem+ 2)
(defconstant +opk-imm+ 3)
(defconstant +opk-tos+ 4)

;;; ---- Architectural state ----

(defstruct (ns32k-cpu (:conc-name ns32k-))
  (r       (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (f       (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (pc      0 :type (unsigned-byte 32))
  (npc     0 :type (unsigned-byte 32))
  (fp      0 :type (unsigned-byte 32))
  (sp0     0 :type (unsigned-byte 32))
  (sp1     0 :type (unsigned-byte 32))
  (sb      0 :type (unsigned-byte 32))
  (intbase 0 :type (unsigned-byte 32))
  (mod     0 :type (unsigned-byte 16))
  (psr     0 :type (unsigned-byte 16))
  (cfg     #x0000000F :type (unsigned-byte 32))
  (fsr     0 :type (unsigned-byte 32))
  (dbg     (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (5)))
  (mmu     (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (mem     (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4096)))
  (opk     (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (2)))
  (opl     (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2)))
  (opi     (make-array 2 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (2)))
  (idxb    (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (2)))
  (stop    0 :type (unsigned-byte 8))
  (exc     0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defregs ns32k-cpu
  (r       :count 8 :width 32 :role :gpr :slot ns32k-r)
  (f       :count 8 :width 64 :role :fpr :slot ns32k-f)
  (psr     :width 16 :role :flags :codes (c l f z n) :slot ns32k-psr
           :fields ((c 0) (tr 1) (l 2) (f 5) (z 6) (n 7) (u 8) (s 9) (p 10) (i 11)))
  (fp      :width 32 :slot ns32k-fp)
  (sp0     :width 32 :slot ns32k-sp0)
  (sp1     :width 32 :slot ns32k-sp1)
  (sb      :width 32 :slot ns32k-sb)
  (intbase :width 32 :slot ns32k-intbase)
  (mod     :width 16 :slot ns32k-mod)
  (cfg     :width 32 :slot ns32k-cfg)
  (fsr     :width 32 :slot ns32k-fsr))

(defcontrol ns32k-cpu :pc (ns32k-pc cpu) :npc (ns32k-npc cpu) :addr-width 32 :insn-bytes :variable :rel-base :pc)

;;; ---- Active stack pointer (SP0 when PSR.S=0, SP1 when PSR.S=1) ----

(defun ns32k-sp (cpu)
  (declare (type ns32k-cpu cpu))
  (if (not (zerop (logand (ns32k-psr cpu) +psr-s+)))
      (ns32k-sp1 cpu)
      (ns32k-sp0 cpu)))

(defun ns32k-set-sp (cpu v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) v))
  (let ((w (n32 v)))
    (if (not (zerop (logand (ns32k-psr cpu) +psr-s+)))
        (setf (ns32k-sp1 cpu) w)
        (setf (ns32k-sp0 cpu) w))
    w))

;;; ---- Little-endian data memory (wrapped to 4 KiB RAM) ----

(defun ns32k-r8 (cpu addr)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr))
  (aref (ns32k-mem cpu) (logand addr #xFFF)))

(defun ns32k-w8 (cpu addr v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr) (type (unsigned-byte 8) v))
  (setf (aref (ns32k-mem cpu) (logand addr #xFFF)) (logand v #xFF)))

(defun ns32k-r16 (cpu addr)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr))
  (logior (ns32k-r8 cpu addr)
          (ash (the (unsigned-byte 16) (ns32k-r8 cpu (n32 (+ addr 1)))) 8)))

(defun ns32k-w16 (cpu addr v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr) (type (unsigned-byte 16) v))
  (ns32k-w8 cpu addr (logand v #xFF))
  (ns32k-w8 cpu (n32 (+ addr 1)) (logand (ash v -8) #xFF))
  v)

(defun ns32k-r32 (cpu addr)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr))
  (logior (ns32k-r16 cpu addr)
          (ash (the (unsigned-byte 32) (ns32k-r16 cpu (n32 (+ addr 2)))) 16)))

(defun ns32k-w32 (cpu addr v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr) (type (unsigned-byte 32) v))
  (ns32k-w16 cpu addr (logand v #xFFFF))
  (ns32k-w16 cpu (n32 (+ addr 2)) (logand (ash v -16) #xFFFF))
  v)

(defun ns32k-r64 (cpu addr)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr))
  (logior (the (unsigned-byte 64) (ns32k-r32 cpu addr))
          (ash (the (unsigned-byte 64) (ns32k-r32 cpu (n32 (+ addr 4)))) 32)))

(defun ns32k-w64 (cpu addr v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr) (type (unsigned-byte 64) v))
  (ns32k-w32 cpu addr (logand v #xFFFFFFFF))
  (ns32k-w32 cpu (n32 (+ addr 4)) (logand (ash v -32) #xFFFFFFFF))
  v)

(defun ns32k-rmem (cpu addr bytes)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr) (type (unsigned-byte 8) bytes))
  (cond ((= bytes 1) (the (unsigned-byte 64) (ns32k-r8 cpu addr)))
        ((= bytes 2) (the (unsigned-byte 64) (ns32k-r16 cpu addr)))
        ((= bytes 4) (the (unsigned-byte 64) (ns32k-r32 cpu addr)))
        (t           (ns32k-r64 cpu addr))))

(defun ns32k-wmem (cpu addr bytes v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) addr)
           (type (unsigned-byte 8) bytes) (type (unsigned-byte 64) v))
  (cond ((= bytes 1) (ns32k-w8 cpu addr (logand v #xFF)))
        ((= bytes 2) (ns32k-w16 cpu addr (logand v #xFFFF)))
        ((= bytes 4) (ns32k-w32 cpu addr (logand v #xFFFFFFFF)))
        (t           (ns32k-w64 cpu addr v)))
  0)

;;; ---- Stack helpers (downward-growing stack) ----

(defun ns32k-push32 (cpu v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) v))
  (let ((sp (n32 (- (ns32k-sp cpu) 4))))
    (ns32k-set-sp cpu sp)
    (ns32k-w32 cpu sp v)
    sp))

(defun ns32k-pop32 (cpu)
  (declare (type ns32k-cpu cpu))
  (let* ((sp (ns32k-sp cpu))
         (v (ns32k-r32 cpu sp)))
    (ns32k-set-sp cpu (n32 (+ sp 4)))
    v))

(defun ns32k-push16 (cpu v)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 16) v))
  (let ((sp (n32 (- (ns32k-sp cpu) 2))))
    (ns32k-set-sp cpu sp)
    (ns32k-w16 cpu sp v)
    sp))

(defun ns32k-pop16 (cpu)
  (declare (type ns32k-cpu cpu))
  (let* ((sp (ns32k-sp cpu))
         (v (ns32k-r16 cpu sp)))
    (ns32k-set-sp cpu (n32 (+ sp 2)))
    v))

;;; ---- Big-endian instruction stream readers (advance NPC) ----

(defun ns32k-stream-u8 (cpu)
  (declare (type ns32k-cpu cpu))
  (let* ((p (ns32k-npc cpu))
         (b (ns32k-r8 cpu p)))
    (setf (ns32k-npc cpu) (n32 (+ p 1)))
    b))

(defun ns32k-stream-be16 (cpu)
  (declare (type ns32k-cpu cpu))
  (let* ((b0 (ns32k-stream-u8 cpu))
         (b1 (ns32k-stream-u8 cpu)))
    (logior (ash (the (unsigned-byte 16) b0) 8) b1)))

(defun ns32k-stream-be32 (cpu)
  (declare (type ns32k-cpu cpu))
  (let* ((w0 (ns32k-stream-be16 cpu))
         (w1 (ns32k-stream-be16 cpu)))
    (logior (ash (the (unsigned-byte 32) w0) 16) w1)))

(defun ns32k-stream-be64 (cpu)
  (declare (type ns32k-cpu cpu))
  (let* ((d0 (ns32k-stream-be32 cpu))
         (d1 (ns32k-stream-be32 cpu)))
    (logior (ash (the (unsigned-byte 64) d0) 32) d1)))

(defun ns32k-sext32 (v bits)
  (declare (type (unsigned-byte 32) v) (type (unsigned-byte 8) bits))
  (let* ((mask (if (>= bits 32) #xFFFFFFFF (n32 (- (ash 1 bits) 1))))
         (sign (ash 1 (- bits 1)))
         (x (logand v mask)))
    (if (not (zerop (logand x sign)))
        (n32 (logior x (logand #xFFFFFFFF (lognot mask))))
        x)))

(defun ns32k-stream-disp (cpu)
  "read a Series 32000 variable-length signed displacement as a 32-bit two's complement value"
  (declare (type ns32k-cpu cpu))
  (let* ((b0 (ns32k-stream-u8 cpu))
         (top (logand b0 #xC0)))
    (cond ((< top #x80)
           ;; 7-bit signed displacement: 0xxxxxxx
           (ns32k-sext32 (the (unsigned-byte 32) b0) 7))
          ((= top #x80)
           ;; 14-bit big-endian signed displacement: 10xxxxxx xxxxxxxx
           (let* ((b1 (ns32k-stream-u8 cpu))
                  (raw (logior (ash (the (unsigned-byte 32) (logand b0 #x3F)) 8) b1)))
             (ns32k-sext32 raw 14)))
          (t
           ;; 30-bit big-endian signed displacement: 11xxxxxx b1 b2 b3
           (let* ((b1 (ns32k-stream-u8 cpu))
                  (b2 (ns32k-stream-u8 cpu))
                  (b3 (ns32k-stream-u8 cpu))
                  (raw (logior (ash (the (unsigned-byte 32) (logand b0 #x3F)) 24)
                               (ash (the (unsigned-byte 32) b1) 16)
                               (ash (the (unsigned-byte 32) b2) 8)
                               b3)))
             (ns32k-sext32 raw 30))))))

;;; ---- Width / signedness / PSR flag helpers ----

(defun ns32k-size-mask (bytes)
  (declare (type (unsigned-byte 8) bytes))
  (cond ((= bytes 1) #xFF)
        ((= bytes 2) #xFFFF)
        (t           #xFFFFFFFF)))

(defun ns32k-size-bits (bytes)
  (declare (type (unsigned-byte 8) bytes))
  (cond ((= bytes 1) 8)
        ((= bytes 2) 16)
        (t           32)))

(defun ns32k-to-signed (v bytes)
  (declare (type (unsigned-byte 32) v) (type (unsigned-byte 8) bytes))
  (let* ((bits (ns32k-size-bits bytes))
         (mask (ns32k-size-mask bytes))
         (sign (ash 1 (- bits 1)))
         (x (logand v mask)))
    (if (not (zerop (logand x sign)))
        (- (the (signed-byte 64) x) (the (signed-byte 64) (ash 1 bits)))
        (the (signed-byte 64) x))))

(defun ns32k-set-flag (cpu bit val)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 16) bit) (type (unsigned-byte 8) val))
  (if (not (zerop val))
      (setf (ns32k-psr cpu) (logior (ns32k-psr cpu) bit))
      (setf (ns32k-psr cpu) (logand (ns32k-psr cpu) (logand #xFFFF (lognot bit)))))
  0)

(defun ns32k-flag-p (cpu bit)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 16) bit))
  (not (zerop (logand (ns32k-psr cpu) bit))))

(defun ns32k-set-cf (cpu c f)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 8) c f))
  (ns32k-set-flag cpu +psr-c+ c)
  (ns32k-set-flag cpu +psr-f+ f))

(defun ns32k-set-cmp (cpu s1 s2 bytes)
  "set PSR N, Z, L for CMP src1, src2 (Z: s1==s2, N: s1<s2 signed, L: s1<s2 unsigned)"
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) s1 s2) (type (unsigned-byte 8) bytes))
  (let* ((mask (ns32k-size-mask bytes))
         (u1 (logand s1 mask))
         (u2 (logand s2 mask))
         (i1 (ns32k-to-signed u1 bytes))
         (i2 (ns32k-to-signed u2 bytes)))
    (ns32k-set-flag cpu +psr-z+ (if (= u1 u2) 1 0))
    (ns32k-set-flag cpu +psr-n+ (if (< i1 i2) 1 0))
    (ns32k-set-flag cpu +psr-l+ (if (< u1 u2) 1 0))))

(defun ns32k-cond-p (cpu cc)
  "evaluate Series 32000 condition code CC (0..15) against PSR"
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 8) cc))
  (let ((c (ns32k-flag-p cpu +psr-c+))
        (l (ns32k-flag-p cpu +psr-l+))
        (f (ns32k-flag-p cpu +psr-f+))
        (z (ns32k-flag-p cpu +psr-z+))
        (n (ns32k-flag-p cpu +psr-n+)))
    (cond ((= cc 0)  z)                          ; EQ
          ((= cc 1)  (not z))                    ; NE
          ((= cc 2)  c)                          ; CS
          ((= cc 3)  (not c))                    ; CC
          ((= cc 4)  (and (not l) (not z)))      ; HI (unsigned >)
          ((= cc 5)  (or l z))                   ; LS (unsigned <=)
          ((= cc 6)  (and (not n) (not z)))      ; GT (signed >)
          ((= cc 7)  (or n z))                   ; LE (signed <=)
          ((= cc 8)  f)                          ; FS
          ((= cc 9)  (not f))                    ; FC
          ((= cc 10) l)                          ; LO (unsigned <)
          ((= cc 11) (not l))                    ; HS (unsigned >=)
          ((= cc 12) n)                          ; LT (signed <)
          ((= cc 13) (not n))                    ; GE (signed >=)
          ((= cc 14) t)                          ; UT / BR
          (t         nil))))                     ; UF

(defun ns32k-raise (cpu code)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 8) code))
  (setf (ns32k-exc cpu) code)
  0)

(defun ns32k-reset (cpu &optional (pc 0) (sp #xF00))
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) pc sp))
  (dotimes (i 8)
    (setf (aref (ns32k-r cpu) i) 0
          (aref (ns32k-f cpu) i) 0))
  (dotimes (i 5) (setf (aref (ns32k-dbg cpu) i) 0))
  (dotimes (i 16) (setf (aref (ns32k-mmu cpu) i) 0))
  (setf (ns32k-pc cpu) (n32 pc)
        (ns32k-npc cpu) (n32 pc)
        (ns32k-fp cpu) (n32 sp)
        (ns32k-sp0 cpu) (n32 sp)
        (ns32k-sp1 cpu) (n32 sp)
        (ns32k-sb cpu) 0
        (ns32k-intbase cpu) 0
        (ns32k-mod cpu) 0
        (ns32k-psr cpu) 0
        (ns32k-cfg cpu) #x0000000F
        (ns32k-fsr cpu) 0
        (ns32k-stop cpu) 0
        (ns32k-exc cpu) 0
        (ns32k-refused cpu) 0)
  0)

(defun ns32k-start (cpu pc sp)
  (declare (type ns32k-cpu cpu) (type (unsigned-byte 32) pc sp))
  (ns32k-reset cpu pc sp))
