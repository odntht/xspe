;;;; state.lisp - the VAX state: registers, PSL, the stack pointers of each mode, processor registers, memory, control flow, exceptions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One state for every model [VAXARM], "Basic Architecture" and "Memory
;;;; Management" *(unverified: every fact of this file is from memory)*:
;;;;
;;;;   r            R0-R15 (32 bits): R12 AP, R13 FP, R14 SP, R15 PC. R14
;;;;                is the stack pointer of the current mode (or the
;;;;                interrupt stack's); R15 is not kept in r: the PC is pc
;;;;                and npc (below), and r[15] holds the instruction's
;;;;                address while it runs, for an observer
;;;;   psl          the processor status longword: C V Z N (bits 0-3, the
;;;;                condition codes, each a field), T (4), IV FU DV (5-7,
;;;;                the trap enables), IPL (20-16), PRV_MOD (23-22),
;;;;                CUR_MOD (25-24: 0 kernel, 1 executive, 2 supervisor,
;;;;                3 user), IS (26, on the interrupt stack), FPD (27, first
;;;;                part done), TP (30, trace pending), CM (31, compatibility
;;;;                mode)
;;;;   pc npc       the instruction's address, and the next byte of the
;;;;                instruction stream: the opcode and every operand
;;;;                specifier advance npc, so after the instruction it is the
;;;;                next instruction's address. A PC-relative specifier reads
;;;;                R15 as npc there [VAXARM], "PC addressing modes".
;;;;   ksp esp ssp usp isp   the stack pointer of each access mode and of
;;;;                the interrupt stack: the slot of the mode in use is
;;;;                stale (R14 is it) until a change of mode saves it (set-psl)
;;;;   p0br p0lr p1br p1lr sbr slr   the page table registers (mmu.lisp)
;;;;   pcbb scbb astlvl sisr mapen iccs nicr icr todr rxcs rxdb txcs txdb
;;;;                processor registers (sys.lisp)
;;;;   exc eparam eva   a pending exception: its code (below), its parameter
;;;;                and the virtual address of a memory management fault
;;;;   stop irq ivec    0 running, 1 halted (HALT in kernel mode), 2 refused;
;;;;                the highest hardware interrupt level the machine
;;;;                requests, and the SCB offset of its vector
;;;;   refused unpred   what was refused (+refused-...+), the UNPREDICTABLE
;;;;                case named (+unpred-...+)
;;;;
;;;; Memory is little-endian, bytes at any alignment [VAXARM], "Data
;;;; Types". A virtual address is translated when MAPEN is 1 (mmu.lisp),
;;;; then cut to the model's physical address width (:pa-bits).
;;;;
;;;; Exceptions (docs/norm.md, topic 3): a body raises by kind; the code
;;;; left in exc is the SCB offset of the vector (bits 9-0) with how the
;;;; step delivers it (exc.lisp): bit 12 a trap (the PC stacked is the next
;;;; instruction's; else a fault, the instruction's own, its registers put
;;;; back), bits 14-13 the parameters pushed after the PC (eva then eparam).
;;;; A raise leaves the body at once (:exit), so a fault writes nothing more.

(in-package :isa.vax)

(defstruct (vax (:conc-name vax-))
  (r (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (psl #x041F0000 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (ksp 0 :type (unsigned-byte 32))
  (esp 0 :type (unsigned-byte 32))
  (ssp 0 :type (unsigned-byte 32))
  (usp 0 :type (unsigned-byte 32))
  (isp 0 :type (unsigned-byte 32))
  (p0br 0 :type (unsigned-byte 32))
  (p0lr 0 :type (unsigned-byte 32))
  (p1br 0 :type (unsigned-byte 32))
  (p1lr 0 :type (unsigned-byte 32))
  (sbr 0 :type (unsigned-byte 32))
  (slr 0 :type (unsigned-byte 32))
  (pcbb 0 :type (unsigned-byte 32))
  (scbb 0 :type (unsigned-byte 32))
  (astlvl 4 :type (unsigned-byte 32))
  (sisr 0 :type (unsigned-byte 32))
  (mapen 0 :type (unsigned-byte 32))
  (iccs 0 :type (unsigned-byte 32))
  (nicr 0 :type (unsigned-byte 32))
  (icr 0 :type (unsigned-byte 32))
  (todr 0 :type (unsigned-byte 32))
  (rxcs 0 :type (unsigned-byte 32))
  (rxdb 0 :type (unsigned-byte 32))
  (txcs 0 :type (unsigned-byte 32))
  (txdb 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 16))
  (eparam 0 :type (unsigned-byte 32))
  (eva 0 :type (unsigned-byte 32))
  (stop 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (ivec 0 :type (unsigned-byte 16))
  (refused 0 :type (unsigned-byte 8))
  (unpred 0 :type (unsigned-byte 8))
  ;; the instruction as it runs: its opcode, and for the emulation
  ;; exception the operands its specifiers gave (exc.lisp)
  (opcode 0 :type (unsigned-byte 16))
  (emu (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (nemu 0 :type (unsigned-byte 8))
  ;; the registers as the instruction found them (exec.lisp: a fault puts them back)
  (sr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (spsl 0 :type (unsigned-byte 32))
  (halts 0 :type (unsigned-byte 32)))       ; HALT instructions executed (the machine's console takes over)

;;; pending exceptions (vax-exc): the SCB offset with the delivery's bits
(defconstant +exc-trap-bit+ #x1000)
(defconstant +exc-one-param+ #x2000)
(defconstant +exc-two-params+ #x4000)
(defconstant +exc-emulation+ #x8000)       ; the emulation frame (exc.lisp)
(defconstant +exc-machine-check+ #x04)
(defconstant +exc-ksnv+ #x08)              ; kernel stack not valid
(defconstant +exc-privileged+ #x10)        ; reserved or privileged instruction fault
(defconstant +exc-customer+ #x14)          ; customer reserved instruction (XFC)
(defconstant +exc-resopnd+ #x18)           ; reserved operand fault
(defconstant +exc-resaddr+ #x1C)           ; reserved addressing mode fault
(defconstant +exc-acv+ #x4020)             ; access control violation: VA and the fault parameter
(defconstant +exc-tnv+ #x4024)             ; translation not valid
(defconstant +exc-trace+ #x28)
(defconstant +exc-bpt+ #x2C)
(defconstant +exc-arith-trap+ #x3034)      ; an arithmetic trap: the type code (eparam)
(defconstant +exc-arith-fault+ #x2034)     ; an arithmetic fault: the type code
(defconstant +exc-chmk+ #x3040)            ; CHMx: the code (eparam), the vector by the new mode
(defconstant +exc-chme+ #x3044)
(defconstant +exc-chms+ #x3048)
(defconstant +exc-chmu+ #x304C)
(defconstant +exc-emulate+ #x80C8)         ; the emulation exception
(defconstant +exc-emulate-fpd+ #x80CC)     ; the same, PSL<FPD> set
(defconstant +exc-halt+ #xFFFE)            ; HALT in kernel mode: the CPU stops (stop 1)
(defconstant +exc-refused+ #xFFFF)         ; not described yet: the step stops (vax-refused says what)

;;; the arithmetic exception type codes [VAXARM], "Arithmetic Traps/Faults" *(unverified)*
(defconstant +arith-int-ovf+ 1)
(defconstant +arith-int-div+ 2)
(defconstant +arith-flt-ovf-trap+ 3)
(defconstant +arith-div-trap+ 4)           ; floating or decimal divide by zero, trap
(defconstant +arith-flt-und-trap+ 5)
(defconstant +arith-dec-ovf+ 6)
(defconstant +arith-subscript+ 7)
(defconstant +arith-flt-ovf+ 8)            ; the faults
(defconstant +arith-flt-div+ 9)
(defconstant +arith-flt-und+ 10)

;;; what a refusal names (vax-refused): each a thing the description does
;;; not describe yet, with the reason in the file that refuses it
(defconstant +refused-undescribed+ 1)      ; an opcode of the table without semantics (exec.lisp)
(defconstant +refused-unpredictable+ 2)    ; an UNPREDICTABLE case (vax-unpred names it)
(defconstant +refused-compat+ 3)           ; PSL<CM>: PDP-11 compatibility mode (exec.lisp)
(defconstant +refused-nested+ 4)           ; a fault while an exception is stacked (exc.lisp)
;; 5 was H_floating arithmetic, now described (fpu.lisp)
(defconstant +refused-vector+ 6)           ; a halt or WCS vector of the SCB (exc.lisp)
(defconstant +refused-bus+ 7)              ; a physical address past the model's (state.lisp)
(defconstant +refused-xfc+ 8)              ; XFC's operands are implementation-defined (sys.lisp)

;;; the UNPREDICTABLE cases named (vax-unpred) [VAXARM] *(unverified)*
(defconstant +unpred-pc-register+ 1)       ; PC in register, register deferred or autodecrement mode
(defconstant +unpred-reg-range+ 2)         ; a register operand past R14 (quad, octa, H)
(defconstant +unpred-index-base+ 3)        ; [Rx] with Rx the base's autoincrement/decrement register
(defconstant +unpred-imm-write+ 4)         ; immediate mode for a modify or write operand
(defconstant +unpred-field+ 5)             ; a register field past bit 31 of R14, or with PC
(defconstant +unpred-queue+ 6)             ; a queue whose links are not as the instruction needs
(defconstant +unpred-string-overlap+ 7)    ; MOVTC/MOVTUC with overlapping strings
(defconstant +unpred-chm-is+ 8)            ; CHMx on the interrupt stack
(defconstant +unpred-ret-frame+ 9)         ; RET of a frame with nonzero must-be-zero bits

;;; ---- registers -------------------------------------------------------------------
;;;
;;; docs/norm.md, topics 1 and 2: the condition codes are fields of PSL.

(defregs vax
  (r :count 16 :width 32 :role :gpr)
  (psl :width 32 :role :flags :codes (c v z n)
       :fields ((c 0) (v 1) (z 2) (n 3) (tbit 4) (iv 5) (fu 6) (dv 7) (ipl 16 5)
                (prv 22 2) (cur 24 2) (is 26) (fpd 27) (tp 30) (cm 31)))
  (ksp :width 32) (esp :width 32) (ssp :width 32) (usp :width 32) (isp :width 32)
  (p0br :width 32) (p0lr :width 32) (p1br :width 32) (p1lr :width 32) (sbr :width 32) (slr :width 32)
  (pcbb :width 32) (scbb :width 32) (astlvl :width 32) (sisr :width 32) (mapen :width 32)
  (iccs :width 32) (nicr :width 32) (icr :width 32) (todr :width 32)
  (rxcs :width 32) (rxdb :width 32) (txcs :width 32) (txdb :width 32))

;; kernel mode, the only mode of the privileged instructions [VAXARM]
(defmacro kernel-p () `(= (reg-field psl cur) 0))
(defmacro kernel-only (&body body)
  `(if (kernel-p) (progn ,@body) (raise :privileged)))

;;; ---- control flow ------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 4. Instructions have 1 to 37 bytes or more: the step
;;; sets npc past the opcode (step-begin 1 or 2), the specifiers advance it
;;; (next-byte ...), a branch writes it. A branch displacement is from the
;;; address after the displacement, which is npc when the body branches.

(defcontrol vax :pc (vax-pc cpu) :npc (vax-npc cpu) :addr-width 32 :insn-bytes :variable :rel-base :npc)

;;; ---- exceptions --------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 3, with the VAX's kinds beyond the standard ones:
;;; :reserved-operand, :reserved-addressing, :customer (XFC), :emulate and
;;; :emulate-fpd (the emulation exception), :float-fault and :arith-trap
;;; (the type code in eparam: arith-trap below), :chmk ... :chmu, :halt.

(defexceptions vax :place (vax-exc cpu)
  :record ((:address (vax-eva cpu) 32))
  :exit (return-from vax-sem 0)
  :kinds ((:privileged +exc-privileged+) (:illegal +exc-privileged+)
          (:customer +exc-customer+)
          (:reserved-operand +exc-resopnd+) (:reserved-addressing +exc-resaddr+)
          (:protection +exc-acv+) (:page-fault +exc-tnv+)
          (:breakpoint +exc-bpt+) (:debug +exc-trace+)
          (:arith-trap +exc-arith-trap+) (:float-fault +exc-arith-fault+)
          (:chmk +exc-chmk+) (:chme +exc-chme+) (:chms +exc-chms+) (:chmu +exc-chmu+)
          (:emulate +exc-emulate+) (:emulate-fpd +exc-emulate-fpd+)
          (:machine-check +exc-machine-check+)
          (:halt +exc-halt+)
          (:not-described +exc-refused+)))

;; an arithmetic trap or fault of type CODE (+arith-...+): the code is the
;; exception's parameter, pushed after the PC [VAXARM] *(unverified)*
;; these raise and so leave the body; their value, 0, is never seen but
;; lets them stand where a function's result is (raise's is NIL)
(defmacro arith-trap (code)
  `(progn (setf (vax-eparam cpu) ,code) (raise :arith-trap) 0))
(defmacro float-fault (code)
  `(progn (setf (vax-eparam cpu) ,code) (raise :float-fault) 0))

;; refuse what is not described yet: WHAT (a +refused-...+) recorded, the
;; step stops; never a silent wrong result (CLAUDE.md)
(defmacro refuse (what)
  `(progn (setf (vax-refused cpu) ,what) (raise :not-described) 0))

;; an UNPREDICTABLE case of the architecture: named and refused, not guessed
(defmacro unpredictable (what)
  `(progn (setf (vax-unpred cpu) ,what) (refuse +refused-unpredictable+)))

;; leave the body when a function it called raised
(defmacro exit-if-raised () `(when (/= (vax-exc cpu) 0) (return-from vax-sem 0)))

;;; ---- the PSL and the stacks ---------------------------------------------------------
;;;
;;; R14 is the stack pointer of the current mode, or ISP on the interrupt
;;; stack. Writing the PSL (an exception, REI, a change mode) saves R14 to
;;; the slot of the stack left and loads it from the slot of the stack
;;; entered [VAXARM], "Process Structure" *(unverified)*.

(defmacro sp-slot-of (is cur)
  `(if (= ,is 1) (vax-isp cpu)
       (case ,cur (0 (vax-ksp cpu)) (1 (vax-esp cpu)) (2 (vax-ssp cpu)) (t (vax-usp cpu)))))

(defmacro set-sp-slot (is cur v)
  `(if (= ,is 1) (setf (vax-isp cpu) ,v)
       (case ,cur (0 (setf (vax-ksp cpu) ,v)) (1 (setf (vax-esp cpu) ,v))
             (2 (setf (vax-ssp cpu) ,v)) (t (setf (vax-usp cpu) ,v)))))

(defvaxfn set-psl ((new (unsigned-byte 32)))
  (let ((old (reg psl)))
    (set-sp-slot (bit-at old 26) (bit-field old 24 2) (reg r 14))
    (set-reg psl new)
    (set-reg r 14 (sp-slot-of (bit-at new 26) (bit-field new 24 2)))
    0))

;; the stack pointer of mode M (0-3) or of the interrupt stack (4), wherever
;; it is: R14 when it is the one in use (MFPR, MTPR)
(defmacro mode-sp (m)
  `(let ((mm ,m))
     (if (if (= mm 4) (= (reg-field psl is) 1) (and (= (reg-field psl is) 0) (= (reg-field psl cur) mm)))
         (reg r 14)
         (if (= mm 4) (vax-isp cpu) (sp-slot-of 0 mm)))))

(defmacro set-mode-sp (m v)
  `(let ((mm ,m) (vv ,v))
     (if (if (= mm 4) (= (reg-field psl is) 1) (and (= (reg-field psl is) 0) (= (reg-field psl cur) mm)))
         (set-reg r 14 vv)
         (if (= mm 4) (setf (vax-isp cpu) vv) (set-sp-slot 0 mm vv)))))

;;; ---- memory ------------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 8: little-endian, the core's flat space. Accesses
;;; of a body name the virtual address and go through mmu.lisp's
;;; translation (M-READ8 ... M-WRITE128), which raises a fault.

(defmem vax :order :le :addr-width 32)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vax-fn-of (op n) (intern (format nil "~A~D" op n) :isa.vax)))

;; an N-bit (8 16 32 64 128) read or write of the current mode at A
(defmacro rd (n a)
  (let ((v (gensym "V")))
    `(let ((,v (mcall ,(vax-fn-of "READ" n) (wrap 32 ,a) (reg-field psl cur))))
       (exit-if-raised)
       ,v)))

(defmacro wr (n a v)
  `(progn (mcall ,(vax-fn-of "WRITE" n) (wrap 32 ,a) (wrap ,n ,v) (reg-field psl cur))
          (exit-if-raised)))

;; reads and writes of BYTES bytes (1 2 4 8 16)
(defmacro rd-bytes (bytes a)
  `(case ,bytes (1 (rd 8 ,a)) (2 (rd 16 ,a)) (4 (rd 32 ,a)) (8 (rd 64 ,a)) (t (rd 128 ,a))))
(defmacro wr-bytes (bytes a v)
  `(case ,bytes (1 (wr 8 ,a ,v)) (2 (wr 16 ,a ,v)) (4 (wr 32 ,a ,v)) (8 (wr 64 ,a ,v)) (t (wr 128 ,a ,v))))

;; the next byte (word, long ...) of the instruction stream, from npc
(defmacro next-n (n)
  `(let ((x (rd ,n (vax-npc cpu))))
     (setf (vax-npc cpu) (wrap 32 (+ (vax-npc cpu) ,(/ n 8))))
     x))
(defmacro next-byte () `(next-n 8))
(defmacro next-word () `(next-n 16))
(defmacro next-long () `(next-n 32))

;;; ---- the stack ----------------------------------------------------------------------

(defmacro push32 (v)
  `(let ((sp (wrap 32 (- (reg r 14) 4))))
     (wr 32 sp ,v)
     (set-reg r 14 sp)))

(defmacro pop32 ()
  `(let ((x (rd 32 (reg r 14))))
     (set-reg r 14 (wrap 32 (+ (reg r 14) 4)))
     x))
