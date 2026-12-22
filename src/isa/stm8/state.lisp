;;;; state.lisp - STM8 CPU state, CC flags, 24-bit big-endian memory, stack, and fetch helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.stm8)

(defconstant +exc-none+    0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-trap+    2)
(defconstant +exc-break+   3)
(defconstant +exc-halt+    4)
(defconstant +exc-wfi+     5)

(defconstant +cc-c+  #x01)
(defconstant +cc-z+  #x02)
(defconstant +cc-n+  #x04)
(defconstant +cc-i0+ #x08)
(defconstant +cc-h+  #x10)
(defconstant +cc-i1+ #x20)
(defconstant +cc-v+  #x40)

(defstruct (stm8-cpu (:conc-name stm8-cpu-))
  (a          0 :type u8)
  (x          0 :type u16)
  (y          0 :type u16)
  (sp    #xFFFF :type u16)
  (cc      #x28 :type u8)
  (pc         0 :type u32)
  (npc        0 :type u32)
  (cycles     0 :type u64)
  (exc        0 :type u8)
  (stop       0 :type u8)
  (illegal-op 0 :type u16))

(defregs stm8-cpu
  (a  :width 8)
  (cc :width 8 :role :flags :codes (cf zf nf hf vf)
      :fields ((cf 0) (zf 1) (nf 2) (i0f 3) (hf 4) (i1f 5) (vf 6)))
  (x  :width 16)
  (y  :width 16)
  (sp :width 16))

(defexceptions stm8-cpu
  :place (stm8-cpu-exc cpu)
  :exit (return-from stm8-sem 0)
  :kinds ((:illegal +exc-illegal+)
          (:trap +exc-trap+)
          (:break +exc-break+)
          (:halt +exc-halt+)
          (:wfi +exc-wfi+)))

(defcontrol stm8-cpu
  :pc (stm8-cpu-pc cpu)
  :npc (stm8-cpu-npc cpu)
  :addr-width 24
  :insn-bytes :variable
  :rel-base :pc)

(defmem stm8-cpu :order :be :addr-width 24)

;;; ---- 24-bit Big-Endian Memory & PC Fetch Helpers ----

(defun stm8-rd8 (addr)
  "Read unsigned byte at 24-bit ADDR."
  (declare (type u32 addr))
  (with-isa (stm8)
    (mem 8 (logand addr #xFFFFFF))))

(defun stm8-rd16 (addr)
  "Read big-endian 16-bit word at 24-bit ADDR."
  (declare (type u32 addr))
  (with-isa (stm8)
    (let ((hi (mem 8 (logand addr #xFFFFFF)))
          (lo (mem 8 (logand (1+ addr) #xFFFFFF))))
      (declare (type u8 hi lo))
      (logior (ash (the u16 hi) 8) (the u16 lo)))))

(defun stm8-rd24 (addr)
  "Read big-endian 24-bit extended address at ADDR."
  (declare (type u32 addr))
  (with-isa (stm8)
    (let ((b2 (mem 8 (logand addr #xFFFFFF)))
          (b1 (mem 8 (logand (+ addr 1) #xFFFFFF)))
          (b0 (mem 8 (logand (+ addr 2) #xFFFFFF))))
      (declare (type u8 b2 b1 b0))
      (logior (ash (the u32 b2) 16) (ash (the u32 b1) 8) (the u32 b0)))))

(defun stm8-wr8 (addr val)
  "Write low 8 bits of VAL to 24-bit ADDR."
  (declare (type u32 addr) (type u8 val))
  (with-isa (stm8)
    (set-mem 8 (logand addr #xFFFFFF) val))
  0)

(defun stm8-wr16 (addr val)
  "Write big-endian 16-bit VAL at 24-bit ADDR."
  (declare (type u32 addr) (type u16 val))
  (with-isa (stm8)
    (set-mem 8 (logand addr #xFFFFFF) (logand (ash val -8) #xFF))
    (set-mem 8 (logand (1+ addr) #xFFFFFF) (logand val #xFF)))
  0)

(defun stm8-fetch8 (cpu)
  "Fetch next instruction byte at PC and advance PC by 1."
  (declare (type stm8-cpu cpu))
  (let* ((pc (stm8-cpu-pc cpu))
         (v (stm8-rd8 pc)))
    (declare (type u32 pc) (type u8 v))
    (setf (stm8-cpu-pc cpu) (logand (1+ pc) #xFFFFFF))
    v))

(defun stm8-fetch16 (cpu)
  "Fetch next big-endian 16-bit word at PC and advance PC by 2."
  (declare (type stm8-cpu cpu))
  (let* ((pc (stm8-cpu-pc cpu))
         (v (stm8-rd16 pc)))
    (declare (type u32 pc) (type u16 v))
    (setf (stm8-cpu-pc cpu) (logand (+ pc 2) #xFFFFFF))
    v))

(defun stm8-fetch24 (cpu)
  "Fetch next big-endian 24-bit address at PC and advance PC by 3."
  (declare (type stm8-cpu cpu))
  (let* ((pc (stm8-cpu-pc cpu))
         (v (stm8-rd24 pc)))
    (declare (type u32 pc v))
    (setf (stm8-cpu-pc cpu) (logand (+ pc 3) #xFFFFFF))
    v))

;;; ---- Stack Helpers (post-decrement push, pre-increment pop) ----

(defun stm8-push8 (cpu v)
  (declare (type stm8-cpu cpu) (type u8 v))
  (let ((sp (stm8-cpu-sp cpu)))
    (declare (type u16 sp))
    (stm8-wr8 sp v)
    (setf (stm8-cpu-sp cpu) (logand (1- sp) #xFFFF)))
  0)

(defun stm8-pop8 (cpu)
  (declare (type stm8-cpu cpu))
  (let ((sp (logand (1+ (stm8-cpu-sp cpu)) #xFFFF)))
    (declare (type u16 sp))
    (setf (stm8-cpu-sp cpu) sp)
    (stm8-rd8 sp)))

(defun stm8-push16 (cpu v)
  (declare (type stm8-cpu cpu) (type u16 v))
  (stm8-push8 cpu (logand v #xFF))
  (stm8-push8 cpu (logand (ash v -8) #xFF))
  0)

(defun stm8-pop16 (cpu)
  (declare (type stm8-cpu cpu))
  (let* ((hi (stm8-pop8 cpu))
         (lo (stm8-pop8 cpu)))
    (declare (type u8 hi lo))
    (logior (ash (the u16 hi) 8) (the u16 lo))))

(defun stm8-push24 (cpu v)
  (declare (type stm8-cpu cpu) (type u32 v))
  (stm8-push8 cpu (logand v #xFF))
  (stm8-push8 cpu (logand (ash v -8) #xFF))
  (stm8-push8 cpu (logand (ash v -16) #xFF))
  0)

(defun stm8-pop24 (cpu)
  (declare (type stm8-cpu cpu))
  (let* ((b2 (stm8-pop8 cpu))
         (b1 (stm8-pop8 cpu))
         (b0 (stm8-pop8 cpu)))
    (declare (type u8 b2 b1 b0))
    (logior (ash (the u32 b2) 16) (ash (the u32 b1) 8) (the u32 b0))))

(defun stm8-sign8 (b)
  "Sign-extend unsigned byte B to signed 64-bit integer."
  (declare (type u8 b))
  (if (/= (logand b #x80) 0)
      (- (the (signed-byte 64) b) 256)
      (the (signed-byte 64) b)))

(defun stm8-set-cc-nz (cpu val is16)
  "Update N and Z bits in CC for VAL (8-bit or 16-bit)."
  (declare (type stm8-cpu cpu) (type u16 val) (type u8 is16))
  (let* ((mask (if (/= is16 0) #xFFFF #xFF))
         (sign (if (/= is16 0) #x8000 #x80))
         (v (logand val mask))
         (nz (logior (if (= v 0) +cc-z+ 0)
                     (if (/= (logand v sign) 0) +cc-n+ 0)))
         (clr (logxor #xFF (logior +cc-z+ +cc-n+))))
    (declare (type u16 mask sign v) (type u8 nz clr))
    (setf (stm8-cpu-cc cpu) (logior (logand (stm8-cpu-cc cpu) clr) nz)))
  0)

(defun stm8-set-cc-flag (cpu bit val)
  "Set or clear single CC bit mask BIT according to nonzero VAL."
  (declare (type stm8-cpu cpu) (type u8 bit val))
  (if (/= val 0)
      (setf (stm8-cpu-cc cpu) (logior (stm8-cpu-cc cpu) bit))
      (setf (stm8-cpu-cc cpu) (logand (stm8-cpu-cc cpu) (logxor #xFF bit))))
  0)
