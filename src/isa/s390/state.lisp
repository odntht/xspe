;;;; state.lisp - S/390 and z/Architecture architected state, addressing and condition-code helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One state struct serves every model from System/360 through z/Architecture:
;;;;   g       R0-R15 (64-bit; 32-bit instructions read/write bits 32..63 = LSB 0..31,
;;;;           leaving upper 32 bits unchanged in z/Architecture)
;;;;   f       F0-F15 (64-bit FPRs; S/360..S/370-XA use F0, F2, F4, F6)
;;;;   v       V0-V31 (128-bit vector registers; z13+)
;;;;   ar      AR0-AR15 (32-bit access registers; ESA/390+)
;;;;   cr      CR0-CR15 (64-bit control registers; S/370+)
;;;;   psw-hi  PSW bits 0..63 (mask, key, problem state, addressing mode)
;;;;   cc      2-bit condition code (0, 1, 2, 3)
;;;;   pm      4-bit program mask (fixed-point overflow, decimal overflow, HFP underflow, significance)
;;;;   fpc     32-bit floating-point control register (IEEE BFP masks, flags, rounding mode)
;;;;   amode   current addressing mode in bits: 24, 31 or 64
;;;;   pc/npc  instruction address and next instruction address
;;;;   ilc     instruction length code (1 = 2 B, 2 = 4 B, 3 = 6 B)
;;;;   exc     pending program/SVC interruption code (0 = none)
;;;;
;;;; The system state of the S/370 model ([S370POP] chapters 3, 4 and 6; psw.lisp, dat.lisp):
;;;;   tod     the TOD clock (bit 51 LSB-0 12 is one microsecond); ckc the clock comparator; cpt the CPU timer
;;;;   px      the prefix (a multiple of 4096); tea the translation-exception address of the last DAT fault
;;;;   keys    the storage keys, one a 2K block of the first 16 MiB: ACC (bits 7..4), F, R, C (bits 3..1)
;;;;   msize   the main storage's bytes (0: no limit, the flat memory of the ISA's tests)
;;;;   cpuid   the doubleword STORE CPU ID stores; cpuad the CPU address
;;;;   iopend  1 when the channels hold an I/O interruption (the machine sets it, io.lisp)
;;;;   extpend the external interruptions held pending: 1 the interrupt key, 2 the interval timer, 4 an emergency
;;;;           signal, 8 an external call
;;;;   chanset the channel set connected to the CPU, #xFFFF none ([S370POP] 4-43; io.lisp): the CPU's one
;;;;           channel set, address 0, after a reset

(in-package :isa.s390)

(defstruct (s390 (:conc-name s390-))
  (g (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (f (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (v (make-array 32 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (32)))
  (ar (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (cr (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (psw-hi 0 :type (unsigned-byte 64))
  (cc 0 :type (unsigned-byte 2))
  (pm 0 :type (unsigned-byte 4))
  (fpc 0 :type (unsigned-byte 32))
  (amode 64 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 64))
  (npc 0 :type (unsigned-byte 64))
  (ilc 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 16))
  (svc-code 0 :type (unsigned-byte 8))
  (stop 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8))
  (tod 0 :type (unsigned-byte 64))
  (ckc 0 :type (unsigned-byte 64))
  (cpt 0 :type (unsigned-byte 64))
  (px 0 :type (unsigned-byte 32))
  (tea 0 :type (unsigned-byte 32))
  (keys (make-array 8192 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8192)))
  (msize 0 :type (unsigned-byte 32))
  (cpuid 0 :type (unsigned-byte 64))
  (cpuad 0 :type (unsigned-byte 16))
  (iopend 0 :type (unsigned-byte 8))
  (extpend 0 :type (unsigned-byte 8))
  (chanset 0 :type (unsigned-byte 16)))

;;; Program interruption codes (Principles of Operation, ch. 6) and control codes
(defconstant +exc-none+ 0)
(defconstant +exc-operation+ 1)
(defconstant +exc-privileged+ 2)
(defconstant +exc-execute+ 3)
(defconstant +exc-protection+ 4)
(defconstant +exc-addressing+ 5)
(defconstant +exc-specification+ 6)
(defconstant +exc-data+ 7)
(defconstant +exc-fixed-overflow+ 8)
(defconstant +exc-fixed-divide+ 9)
(defconstant +exc-decimal-overflow+ #x0A)
(defconstant +exc-decimal-divide+ #x0B)
;; HFP exceptions, [S370POP] 6-19, 6-20 and 6-25 (hfp.lisp)
(defconstant +exc-exponent-overflow+ #x0C)
(defconstant +exc-exponent-underflow+ #x0D)
(defconstant +exc-significance+ #x0E)
(defconstant +exc-fp-divide+ #x0F)
(defconstant +exc-segment+ #x10)               ; segment translation ([S370POP] 6-17)
(defconstant +exc-page+ #x11)                  ; page translation
(defconstant +exc-xlate-spec+ #x12)            ; translation specification
(defconstant +exc-special-op+ #x13)            ; special operation
(defconstant +exc-monitor+ #x40)               ; monitor event (MONITOR CALL)
(defconstant +exc-svc+ #x100)
(defconstant +exc-refused+ #x200)
(defconstant +refused-undescribed+ 1)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *s390-bus-on* nil "true when a machine's bus is loaded (bus.lisp, XSPE_S390_BUS)"))

(defregs s390
  (gpr :count 16 :width 64 :role :gpr :slot s390-g)
  (fpr :count 16 :width 64 :role :fpr :slot s390-f)
  (ar :count 16 :width 32 :slot s390-ar)
  (cr :count 16 :width 64 :slot s390-cr)
  (cc :width 2 :role :flags :codes t :slot s390-cc)
  (fpc :width 32 :slot s390-fpc))

(defcontrol s390 :pc (s390-pc cpu) :npc (s390-npc cpu) :addr-width 64 :insn-bytes :variable :rel-base :pc)
(defmem s390 :order :be :addr-width 64)

(defexceptions s390 :place (s390-exc cpu)
  :exit (return-from s390-sem 0)
  :kinds ((:illegal +exc-operation+)
          (:privileged +exc-privileged+)
          (:execute +exc-execute+)
          (:protection +exc-protection+)
          (:address-error +exc-addressing+)
          (:specification +exc-specification+)
          (:data +exc-data+)
          (:overflow +exc-fixed-overflow+)
          (:divide-error +exc-fixed-divide+)
          (:decimal-overflow +exc-decimal-overflow+)
          (:decimal-divide +exc-decimal-divide+)
          (:exponent-overflow +exc-exponent-overflow+)
          (:exponent-underflow +exc-exponent-underflow+)
          (:significance +exc-significance+)
          (:fp-divide +exc-fp-divide+)
          (:segment-fault +exc-segment+)
          (:page-fault +exc-page+)
          (:translation-spec +exc-xlate-spec+)
          (:special-operation +exc-special-op+)
          (:monitor +exc-monitor+)
          (:syscall +exc-svc+)
          (:not-described +exc-refused+)))

(defmacro refuse (what)
  `(progn (setf (s390-refused cpu) ,what) (raise :not-described)))

;; Big-endian memory helpers for loaders and tests: the flat memory at absolute address A, never
;; through a machine's bus (bus.lisp), which translates and checks keys for the instructions only
(defmacro s390-load (n a) `(mem-read ,n (wrap 32 ,a) :be))
(defmacro s390-store (n a v) `(mem-write ,n (wrap 32 ,a) ,v :be))

;;; ---- Register accessors ----------------------------------------------------

;; Low 32 bits of GPR r (bits 32..63 in IBM MSB-0 numbering); writes preserve upper 32 bits
(defmacro g32 (r) `(wrap 32 (reg gpr ,r)))
(defmacro g32s (r) `(sext 32 (reg gpr ,r)))
(defmacro set-g32 (r v)
  (let ((rv (gensym "R")) (vv (gensym "V")))
    `(let ((,rv ,r) (,vv (wrap 32 ,v)))
       (set-reg gpr ,rv (logior (logand (reg gpr ,rv) #xFFFFFFFF00000000) ,vv)))))

;; Upper 32 bits of GPR r (bits 0..31 in IBM MSB-0 numbering)
(defmacro g32h (r) `(bit-field (reg gpr ,r) 32 32))
(defmacro set-g32h (r v)
  (let ((rv (gensym "R")) (vv (gensym "V")))
    `(let ((,rv ,r) (,vv (wrap 32 ,v)))
       (set-reg gpr ,rv (logior (ash ,vv 32) (wrap 32 (reg gpr ,rv)))))))

(defmacro g64 (r) `(reg gpr ,r))
(defmacro set-g64 (r v) `(set-reg gpr ,r (wrap 64 ,v)))

;; Base or index register value: register 0 contributes 0, never R0
(defmacro reg-or-0 (r)
  (let ((rv (gensym "R")))
    `(let ((,rv ,r))
       (if (= ,rv 0) 0 (reg gpr ,rv)))))

;;; ---- Addressing (24-bit, 31-bit, 64-bit) -----------------------------------

(defun s390-mask-addr (cpu a)
  "Mask effective address A according to CPU's current addressing mode (24, 31 or 64)."
  (declare (type s390 cpu) (type (unsigned-byte 64) a))
  (let ((am (s390-amode cpu)))
    (cond ((= am 24) (logand a #x00FFFFFF))
          ((= am 31) (logand a #x7FFFFFFF))
          (t (wrap 64 a)))))

(defmacro disp20 (dl dh)
  `(sext 20 (logior (ash ,dh 12) ,dl)))

(defmacro ea-bd (b d)
  `(s390-mask-addr cpu (wrap 64 (+ (reg-or-0 ,b) ,d))))

(defmacro ea-xbd (x b d)
  `(s390-mask-addr cpu (wrap 64 (+ (reg-or-0 ,x) (reg-or-0 ,b) ,d))))

(defmacro ea-by (b dl dh)
  `(s390-mask-addr cpu (wrap 64 (+ (reg-or-0 ,b) (disp20 ,dl ,dh)))))

(defmacro ea-xby (x b dl dh)
  `(s390-mask-addr cpu (wrap 64 (+ (reg-or-0 ,x) (reg-or-0 ,b) (disp20 ,dl ,dh)))))

(defmacro rel-target (ri-bits ri)
  `(s390-mask-addr cpu (wrap 64 (+ (insn-pc) (ash (sext ,ri-bits ,ri) 1)))))

;;; ---- Condition Code helpers ------------------------------------------------

(defmacro set-cc (v) `(setf (s390-cc cpu) (wrap 2 ,v)))

(defun s390-cc-signed32 (a b res sub-p)
  "S/390 CC for 32-bit signed add (SUB-P=0) or sub (SUB-P=1): 0=zero, 1=neg, 2=pos, 3=overflow."
  (declare (type (unsigned-byte 32) a b res) (type (unsigned-byte 1) sub-p))
  (let* ((sa (bit-at a 31))
         (sb (if (= sub-p 1) (logxor (bit-at b 31) 1) (bit-at b 31)))
         (sr (bit-at res 31))
         (ovf (and (= sa sb) (/= sa sr))))
    (cond (ovf 3)
          ((= res 0) 0)
          ((= sr 1) 1)
          (t 2))))

(defun s390-cc-signed64 (a b res sub-p)
  "S/390 CC for 64-bit signed add (SUB-P=0) or sub (SUB-P=1): 0=zero, 1=neg, 2=pos, 3=overflow."
  (declare (type (unsigned-byte 64) a b res) (type (unsigned-byte 1) sub-p))
  (let* ((sa (bit-at a 63))
         (sb (if (= sub-p 1) (logxor (bit-at b 63) 1) (bit-at b 63)))
         (sr (bit-at res 63))
         (ovf (and (= sa sb) (/= sa sr))))
    (cond (ovf 3)
          ((= res 0) 0)
          ((= sr 1) 1)
          (t 2))))

(defun s390-cc-logical-add32 (a b)
  "S/390 CC for 32-bit logical add: bit1=carry, bit0=nonzero."
  (declare (type (unsigned-byte 32) a b))
  (let* ((sum (+ a b))
         (carry (if (>= sum #x100000000) 2 0))
         (nz (if (/= (wrap 32 sum) 0) 1 0)))
    (logior carry nz)))

(defun s390-cc-logical-add64 (a b res)
  "S/390 CC for 64-bit logical add: bit1=carry, bit0=nonzero."
  (declare (type (unsigned-byte 64) a b res))
  (let* ((carry (if (< res a) 2 0))
         (nz (if (/= res 0) 1 0)))
    (logior carry nz)))

(defun s390-cc-logical-sub32 (a b)
  "S/390 CC for 32-bit logical subtract (A + ~B + 1): 1=nz/borrow, 2=zero/no-borrow, 3=nz/no-borrow."
  (declare (type (unsigned-byte 32) a b))
  (let* ((res (wrap 32 (- a b)))
         (no-borrow (if (>= a b) 2 0))
         (nz (if (/= res 0) 1 0)))
    (logior no-borrow nz)))

(defun s390-cc-logical-sub64 (a b)
  "S/390 CC for 64-bit logical subtract (A + ~B + 1): 1=nz/borrow, 2=zero/no-borrow, 3=nz/no-borrow."
  (declare (type (unsigned-byte 64) a b))
  (let* ((res (wrap 64 (- a b)))
         (no-borrow (if (>= a b) 2 0))
         (nz (if (/= res 0) 1 0)))
    (logior no-borrow nz)))

(defun s390-cc-cmp-s32 (a b)
  (declare (type (unsigned-byte 32) a b))
  (let ((sa (sext 32 a)) (sb (sext 32 b)))
    (cond ((= sa sb) 0) ((< sa sb) 1) (t 2))))

(defun s390-cc-cmp-s64 (a b)
  (declare (type (unsigned-byte 64) a b))
  (let ((sa (sext 64 a)) (sb (sext 64 b)))
    (cond ((= sa sb) 0) ((< sa sb) 1) (t 2))))

(defun s390-cc-cmp-u32 (a b)
  (declare (type (unsigned-byte 32) a b))
  (cond ((= a b) 0) ((< a b) 1) (t 2)))

(defun s390-cc-cmp-u64 (a b)
  (declare (type (unsigned-byte 64) a b))
  (cond ((= a b) 0) ((< a b) 1) (t 2)))

(defun s390-cc-test-mask (mask cc)
  "Test 4-bit branch mask MASK against 2-bit condition code CC (IBM MSB-0: bit 3 = CC 0 .. bit 0 = CC 3)."
  (declare (type (unsigned-byte 4) mask) (type (unsigned-byte 2) cc))
  (/= (logand mask (ash 8 (- cc))) 0))

;; Program mask bit 3 (MSB of 4-bit pm) enables fixed-point overflow interruption
(defmacro maybe-fixovf (ccval)
  `(let ((c ,ccval))
     (set-cc c)
     (when (and (= c 3) (/= (logand (s390-pm cpu) 8) 0))
       (raise :overflow))))

;;; ---- IEEE BFP rounding-mode helper ----------------------------------------

(defun s390-bfp-rm (cpu m3)
  "Map S/390 BFP rounding modifier M3 (0=FPC, 1=RNA, 4=RNE, 5=RTZ, 6=RUP, 7=RDN) to core's code."
  (declare (type s390 cpu) (type (unsigned-byte 4) m3))
  (let ((eff (if (= m3 0)
                 (case (logand (s390-fpc cpu) 7)
                   (0 4) (1 5) (2 6) (3 7) (t 4))
                 m3)))
    (case eff
      (4 0) ; RNE
      (1 1) ; RNA
      (5 2) ; RTZ
      (6 3) ; RUP
      (7 4) ; RDN
      (t 0))))

(defun s390-bfp-cc32 (bits)
  (declare (type (unsigned-byte 32) bits))
  (let ((exp (bit-field bits 23 8)) (frac (bit-field bits 0 23)) (sgn (bit-at bits 31)))
    (cond ((and (= exp #xFF) (/= frac 0)) 3) ; NaN
          ((and (= exp 0) (= frac 0)) 0)     ; zero
          ((= sgn 1) 1)
          (t 2))))

(defun s390-bfp-cc64 (bits)
  (declare (type (unsigned-byte 64) bits))
  (let ((exp (bit-field bits 52 11)) (frac (bit-field bits 0 52)) (sgn (bit-at bits 63)))
    (cond ((and (= exp #x7FF) (/= frac 0)) 3)
          ((and (= exp 0) (= frac 0)) 0)
          ((= sgn 1) 1)
          (t 2))))
