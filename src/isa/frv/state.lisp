;;;; state.lisp - Fujitsu FR-V VLIW architected state and helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [FRVARCH] Fujitsu FR-V Family Instruction Manual:
;;;;   - 64 x 32-bit general-purpose registers gr0..gr63 (gr0 hardwired 0)
;;;;   - 64 x 32-bit floating-point / media registers fr0..fr63
;;;;   - 64 x 32-bit coprocessor registers cpr0..cpr63
;;;;   - 8 x 40-bit media accumulators acc0..acc7 (bits 39:32 = accg0..accg7)
;;;;   - CCR (32-bit): icc0..icc3 (bits 31:16, 4 bits each: N Z V C) and
;;;;     fcc0..fcc3 (bits 15:0, 4 bits each: E L G U)
;;;;   - CCCR (32-bit): cr0..cr7 (bits 15:0, 2 bits each: 2=false, 3=true)
;;;;   - Special Purpose Registers: LR (#x110), LCR (#x111), PSR (#x000),
;;;;     TBR (#x001), BPSR (#x002), PCSR (#x004), HSR0 (#x010), CCR (#x100),
;;;;     CCCR (#x101), IACC0H (#x118), IACC0L (#x119), FSR0 (#x200),
;;;;     MSR0 (#x210), MSR1 (#x211), GNER0/1 (#x120/#x121), FNER0/1 (#x122/#x123).

(in-package :isa.frv)

(defisa frv :width 32 :endian :big :state frv
  :doc "Fujitsu FR-V 32-bit big-endian VLIW RISC / media architecture")

(defstruct (frv (:conc-name frv-))
  (gr (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (fr (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (cpr (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (acc (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (spr (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (ccr 0 :type (unsigned-byte 32))      ; icc0..3 [31:16], fcc0..3 [15:0]
  (cccr 0 :type (unsigned-byte 32))     ; cr0..7 [15:0] (2 bits each: 2=F, 3=T)
  (lr 0 :type (unsigned-byte 32))       ; Link Register (SPR #x110)
  (lcr 0 :type (unsigned-byte 32))      ; Loop Count Register (SPR #x111)
  (psr 0 :type (unsigned-byte 32))      ; Processor Status Register (SPR #x000)
  (tbr 0 :type (unsigned-byte 32))      ; Trap Base Register (SPR #x001)
  (bpsr 0 :type (unsigned-byte 32))     ; Backup PSR (SPR #x002)
  (pcsr 0 :type (unsigned-byte 32))     ; Program Counter Save Register (SPR #x004)
  (hsr0 0 :type (unsigned-byte 32))     ; Hardware Status Register 0 (SPR #x010)
  (iacc0h 0 :type (unsigned-byte 32))   ; Integer MAC accumulator high (SPR #x118)
  (iacc0l 0 :type (unsigned-byte 32))   ; Integer MAC accumulator low (SPR #x119)
  (fsr0 0 :type (unsigned-byte 32))     ; FP Status Register 0 (SPR #x200)
  (msr0 0 :type (unsigned-byte 32))     ; Media Status Register 0 (SPR #x210)
  (msr1 0 :type (unsigned-byte 32))     ; Media Status Register 1 (SPR #x211)
  (gner0 0 :type (unsigned-byte 32))    ; General non-excepting reg 0 (SPR #x120)
  (gner1 0 :type (unsigned-byte 32))    ; General non-excepting reg 1 (SPR #x121)
  (fner0 0 :type (unsigned-byte 32))    ; FP non-excepting reg 0 (SPR #x122)
  (fner1 0 :type (unsigned-byte 32))    ; FP non-excepting reg 1 (SPR #x123)
  (pc 0 :type (unsigned-byte 32))       ; Current instruction/packet address
  (npc 0 :type (unsigned-byte 32))      ; Next packet address (branch target if taken)
  (branch-taken 0 :type (unsigned-byte 8)) ; 1 if a branch in the current VLIW packet was taken
  (exc 0 :type (unsigned-byte 8))       ; Pending exception/trap
  (exc-arg 0 :type (unsigned-byte 32))) ; Trap vector / code

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-trap+ 2)
(defconstant +exc-div0+ 3)
(defconstant +exc-break+ 4)
(defconstant +exc-mtrap+ 5)

(defexceptions frv :place (frv-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:trap +exc-trap+)
          (:div0 +exc-div0+) (:break +exc-break+) (:mtrap +exc-mtrap+)))

(defregs frv
  (gr :count 64 :width 32 :role :gpr :slot frv-gr :zero 0)
  (fr :count 64 :width 32 :role :fpr :slot frv-fr)
  (cpr :count 64 :width 32 :slot frv-cpr)
  (acc :count 8 :width 64 :slot frv-acc)
  (ccr :width 32 :role :flags :codes t :slot frv-ccr)
  (cccr :width 32 :slot frv-cccr)
  (lr :width 32 :slot frv-lr)
  (lcr :width 32 :slot frv-lcr))

(defcontrol frv :pc (frv-pc cpu) :npc (frv-npc cpu)
  :addr-width 32 :storage 32 :insn-bytes 4 :rel-base :pc)

(defmem frv :order :be :addr-width 32)

;;; ---- GPR, FPR, ACC, SPR, ICC/FCC/CR accessors -----------------------------

(defun frv-gr-read (cpu r)
  (declare (type frv cpu) (type (unsigned-byte 8) r))
  (let ((idx (logand r 63)))
    (if (= idx 0) 0 (aref (frv-gr cpu) idx))))

(defun frv-gr-write (cpu r val)
  (declare (type frv cpu) (type (unsigned-byte 8) r) (type (unsigned-byte 32) val))
  (let ((idx (logand r 63)))
    (when (/= idx 0)
      (setf (aref (frv-gr cpu) idx) (wrap 32 val))))
  nil)

(defun frv-fr-read (cpu r)
  (declare (type frv cpu) (type (unsigned-byte 8) r))
  (aref (frv-fr cpu) (logand r 63)))

(defun frv-fr-write (cpu r val)
  (declare (type frv cpu) (type (unsigned-byte 8) r) (type (unsigned-byte 32) val))
  (setf (aref (frv-fr cpu) (logand r 63)) (wrap 32 val))
  nil)

(defun frv-f64-read (cpu r)
  (declare (type frv cpu) (type (unsigned-byte 8) r))
  (let ((k (logand r 62)))
    (logior (ash (the (unsigned-byte 64) (aref (frv-fr cpu) k)) 32)
            (aref (frv-fr cpu) (+ k 1)))))

(defun frv-f64-write (cpu r bits)
  (declare (type frv cpu) (type (unsigned-byte 8) r) (type (unsigned-byte 64) bits))
  (let ((k (logand r 62)))
    (setf (aref (frv-fr cpu) k) (wrap 32 (ash bits -32)))
    (setf (aref (frv-fr cpu) (+ k 1)) (wrap 32 bits)))
  nil)

(defun frv-sext32 (val bits)
  (declare (type (unsigned-byte 32) val) (type (unsigned-byte 8) bits))
  (let* ((sh (- bits 1))
         (sign (ash 1 sh))
         (mask (- (ash 1 bits) 1))
         (v (logand val mask)))
    (if (/= (logand v sign) 0) (- v (ash 1 bits)) v)))

(defun frv-acc-sext40 (u)
  (declare (type (unsigned-byte 64) u))
  (let ((v (logand u #xFFFFFFFFFF)))
    (if (/= (logand v #x8000000000) 0) (- v #x10000000000) v)))

(defun frv-acc-pack40 (s)
  (declare (type (signed-byte 64) s))
  (logand s #xFFFFFFFFFF))

(defun frv-sat16 (s)
  (declare (type (signed-byte 64) s))
  (cond ((> s 32767) 32767) ((< s -32768) -32768) (t s)))

(defun frv-sat16u (s)
  (declare (type (signed-byte 64) s))
  (cond ((> s 65535) 65535) ((< s 0) 0) (t s)))

(defun frv-sat32 (s)
  (declare (type (signed-byte 64) s))
  (cond ((> s #x7FFFFFFF) #x7FFFFFFF) ((< s (- #x80000000)) (- #x80000000)) (t s)))

(defun frv-sat40 (s)
  (declare (type (signed-byte 64) s))
  (cond ((> s #x7FFFFFFFFF) #x7FFFFFFFFF) ((< s (- #x8000000000)) (- #x8000000000)) (t s)))

;;; ---- ICC (4-bit N Z V C in CCR[31:16]), FCC (E L G U in CCR[15:0]), CR (CCCR)

(defun frv-icc-read (cpu idx)
  "Read 4-bit ICC[IDX] (0..3) = (N<<3 | Z<<2 | V<<1 | C)."
  (declare (type frv cpu) (type (unsigned-byte 8) idx))
  (logand (ash (frv-ccr cpu) (- (+ 16 (ash (logand idx 3) 2)))) #xF))

(defun frv-icc-write (cpu idx n z v c)
  "Write 4-bit ICC[IDX] (0..3) = (N<<3 | Z<<2 | V<<1 | C)."
  (declare (type frv cpu) (type (unsigned-byte 8) idx n z v c))
  (let* ((sh (+ 16 (ash (logand idx 3) 2)))
         (bits (logior (ash (logand n 1) 3) (ash (logand z 1) 2)
                       (ash (logand v 1) 1) (logand c 1)))
         (mask (ash #xF sh)))
    (setf (frv-ccr cpu) (logior (logand (frv-ccr cpu) (logxor #xFFFFFFFF mask))
                                (ash bits sh))))
  nil)

(defun frv-icc-set-add (cpu idx a b cin res)
  (declare (type frv cpu) (type (unsigned-byte 8) idx cin) (type (unsigned-byte 32) a b res))
  (let* ((sum (+ (the (unsigned-byte 64) a) (the (unsigned-byte 64) b) cin))
         (c (if (> sum #xFFFFFFFF) 1 0))
         (sa (logand (ash a -31) 1))
         (sb (logand (ash b -31) 1))
         (sr (logand (ash res -31) 1))
         (v (if (and (= sa sb) (/= sr sa)) 1 0))
         (z (if (= res 0) 1 0)))
    (frv-icc-write cpu idx sr z v c)))

(defun frv-icc-set-sub (cpu idx a b bin res)
  (declare (type frv cpu) (type (unsigned-byte 8) idx bin) (type (unsigned-byte 32) a b res))
  (let* ((c (if (< (the (unsigned-byte 64) a) (+ (the (unsigned-byte 64) b) bin)) 1 0))
         (sa (logand (ash a -31) 1))
         (sb (logand (ash b -31) 1))
         (sr (logand (ash res -31) 1))
         (v (if (and (/= sa sb) (/= sr sa)) 1 0))
         (z (if (= res 0) 1 0)))
    (frv-icc-write cpu idx sr z v c)))

(defun frv-icc-set-logic (cpu idx res)
  (declare (type frv cpu) (type (unsigned-byte 8) idx) (type (unsigned-byte 32) res))
  (frv-icc-write cpu idx (logand (ash res -31) 1) (if (= res 0) 1 0) 0 0))

(defun frv-icc-cond-p (cpu idx code)
  "Evaluate FR-V integer condition CODE (0..15) on ICC[IDX]."
  (declare (type frv cpu) (type (unsigned-byte 8) idx code))
  (let* ((f (frv-icc-read cpu idx))
         (n (logand (ash f -3) 1))
         (z (logand (ash f -2) 1))
         (v (logand (ash f -1) 1))
         (c (logand f 1)))
    (case code
      (0 nil)                           ; NO (never)
      (1 t)                             ; RA (always)
      (2 (= z 1))                       ; EQ
      (3 (= z 0))                       ; NE
      (4 (or (= z 1) (/= n v)))         ; LE
      (5 (and (= z 0) (= n v)))         ; GT
      (6 (/= n v))                      ; LT
      (7 (= n v))                       ; GE
      (8 (or (= c 1) (= z 1)))          ; LS
      (9 (and (= c 0) (= z 0)))         ; HI
      (10 (= c 1))                      ; C
      (11 (= c 0))                      ; NC
      (12 (= n 1))                      ; N
      (13 (= n 0))                      ; P
      (14 (= v 1))                      ; V
      (t (= v 0)))))                    ; NV

(defun frv-fcc-read (cpu idx)
  "Read 4-bit FCC[IDX] (0..3) = (E<<3 | L<<2 | G<<1 | U)."
  (declare (type frv cpu) (type (unsigned-byte 8) idx))
  (logand (ash (frv-ccr cpu) (- (ash (logand idx 3) 2))) #xF))

(defun frv-fcc-write (cpu idx e l g u)
  (declare (type frv cpu) (type (unsigned-byte 8) idx e l g u))
  (let* ((sh (ash (logand idx 3) 2))
         (bits (logior (ash (logand e 1) 3) (ash (logand l 1) 2)
                       (ash (logand g 1) 1) (logand u 1)))
         (mask (ash #xF sh)))
    (setf (frv-ccr cpu) (logior (logand (frv-ccr cpu) (logxor #xFFFFFFFF mask))
                                (ash bits sh))))
  nil)

(defun frv-fcc-cond-p (cpu idx code)
  "Evaluate FR-V FP condition CODE (0..15) on FCC[IDX] (E L G U)."
  (declare (type frv cpu) (type (unsigned-byte 8) idx code))
  (let* ((f (frv-fcc-read cpu idx))
         (e (logand (ash f -3) 1))
         (l (logand (ash f -2) 1))
         (g (logand (ash f -1) 1))
         (u (logand f 1)))
    (case code
      (0 nil)                           ; NO
      (1 t)                             ; RA
      (2 (= e 0))                       ; NE (L|G|U)
      (3 (= e 1))                       ; EQ
      (4 (or (= l 1) (= g 1)))          ; LG
      (5 (or (= u 1) (= e 1)))          ; UE
      (6 (or (= u 1) (= l 1)))          ; UL
      (7 (or (= g 1) (= e 1)))          ; GE
      (8 (= l 1))                       ; LT
      (9 (or (= u 1) (= g 1) (= e 1)))  ; UGE
      (10 (or (= u 1) (= g 1)))         ; UG
      (11 (or (= l 1) (= e 1)))         ; LE
      (12 (= g 1))                      ; GT
      (13 (or (= u 1) (= l 1) (= e 1))) ; ULE
      (14 (= u 1))                      ; U
      (t (= u 0)))))                    ; O

(defun frv-cr-read (cpu idx)
  "Read 2-bit CR[IDX] (0..7) from CCCR: 2=false, 3=true."
  (declare (type frv cpu) (type (unsigned-byte 8) idx))
  (logand (ash (frv-cccr cpu) (- (ash (logand idx 7) 1))) 3))

(defun frv-cr-write (cpu idx true-p)
  "Write CR[IDX] (0..7) in CCCR: 3 if TRUE-P else 2."
  (declare (type frv cpu) (type (unsigned-byte 8) idx))
  (let* ((sh (ash (logand idx 7) 1))
         (mask (ash 3 sh))
         (val (if true-p 3 2)))
    (setf (frv-cccr cpu) (logior (logand (frv-cccr cpu) (logxor #xFFFFFFFF mask))
                                 (ash val sh))))
  nil)

(defun frv-cond-ok-p (cpu cci cnd)
  "True if conditional instruction predicated on CR[CCI] with CND (0=false, 1=true) executes."
  (declare (type frv cpu) (type (unsigned-byte 8) cci cnd))
  (let ((cr (frv-cr-read cpu cci)))
    (if (= cnd 1) (= cr 3) (= cr 2))))

(defun frv-take-branch (cpu target)
  (declare (type frv cpu) (type (unsigned-byte 32) target))
  (setf (frv-npc cpu) (wrap 32 target)
        (frv-branch-taken cpu) 1)
  nil)

;;; ---- Special Purpose Registers (12-bit SPR index) -------------------------

(defun frv-spr-read (cpu spr)
  (declare (type frv cpu) (type (unsigned-byte 16) spr))
  (case spr
    (#x000 (frv-psr cpu))
    (#x001 (frv-tbr cpu))
    (#x002 (frv-bpsr cpu))
    (#x004 (frv-pcsr cpu))
    (#x010 (frv-hsr0 cpu))
    (#x100 (frv-ccr cpu))
    (#x101 (frv-cccr cpu))
    (#x110 (frv-lr cpu))
    (#x111 (frv-lcr cpu))
    (#x118 (frv-iacc0h cpu))
    (#x119 (frv-iacc0l cpu))
    (#x120 (frv-gner0 cpu))
    (#x121 (frv-gner1 cpu))
    (#x122 (frv-fner0 cpu))
    (#x123 (frv-fner1 cpu))
    (#x200 (frv-fsr0 cpu))
    (#x210 (frv-msr0 cpu))
    (#x211 (frv-msr1 cpu))
    (t (aref (frv-spr cpu) (logand spr 63)))))

(defun frv-spr-write (cpu spr val)
  (declare (type frv cpu) (type (unsigned-byte 16) spr) (type (unsigned-byte 32) val))
  (let ((v (wrap 32 val)))
    (case spr
      (#x000 (setf (frv-psr cpu) v))
      (#x001 (setf (frv-tbr cpu) v))
      (#x002 (setf (frv-bpsr cpu) v))
      (#x004 (setf (frv-pcsr cpu) v))
      (#x010 (setf (frv-hsr0 cpu) v))
      (#x100 (setf (frv-ccr cpu) v))
      (#x101 (setf (frv-cccr cpu) v))
      (#x110 (setf (frv-lr cpu) v))
      (#x111 (setf (frv-lcr cpu) v))
      (#x118 (setf (frv-iacc0h cpu) v))
      (#x119 (setf (frv-iacc0l cpu) v))
      (#x120 (setf (frv-gner0 cpu) v))
      (#x121 (setf (frv-gner1 cpu) v))
      (#x122 (setf (frv-fner0 cpu) v))
      (#x123 (setf (frv-fner1 cpu) v))
      (#x200 (setf (frv-fsr0 cpu) v))
      (#x210 (setf (frv-msr0 cpu) v))
      (#x211 (setf (frv-msr1 cpu) v))
      (t (setf (aref (frv-spr cpu) (logand spr 63)) v))))
  nil)

(defun frv-fp-rm (cpu)
  "Map FSR0.RM[17:16] (0=RNE, 1=RTZ, 2=RUP, 3=RDN) to core's rounding code (0, 2, 3, 4)."
  (declare (type frv cpu))
  (case (logand (ash (frv-fsr0 cpu) -16) 3)
    (0 0) (1 2) (2 3) (t 4)))
