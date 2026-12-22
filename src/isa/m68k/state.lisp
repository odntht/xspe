;;;; state.lisp - the 680x0 state: registers, status register, stacks, memory, control flow and exceptions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One state for every model [M68000PM] 1.1-1.3. The slots are the
;;;; programming model's; a model uses the ones it has (model.lisp):
;;;;
;;;;   d a          D0-D7, A0-A7 (32 bits). A7 is the active stack pointer:
;;;;                USP in user mode, ISP or (with SR.M, the 68020 to 68040)
;;;;                MSP in supervisor mode; usp isp msp hold the inactive ones
;;;;                (the active one's slot is stale until a mode change saves it)
;;;;   sr           the status register: T1 T0 S M I2-I0 and the CCR X N Z V C
;;;;   pc npc ir    the instruction's address, the next word to fetch (an
;;;;                instruction's extension words advance it, so after the
;;;;                instruction it is the next instruction), the opcode word
;;;;   vbr sfc dfc cacr caar   the control registers of MOVEC
;;;;   fp fpcr fpsr fpiar      the FPU (fpu.lisp): FP0-FP7 in the 80-bit
;;;;                extended format (sign and exponent in bits 79-64, the
;;;;                mantissa with its explicit integer bit in 63-0)
;;;;   tc crp srp drp tt0 tt1 mmusr urp itt0 itt1 dtt0 dtt1 pcr buscr
;;;;                the MMUs' registers (mmu.lisp)
;;;;   exc faddr fssw          a pending exception, its fault address and
;;;;                the access's status, for the step to deliver (exc.lisp)
;;;;   stop irq ivec           STOP's wait, the interrupt level the machine
;;;;                asserts and the vector it gives on acknowledge
;;;;
;;;; Memory is big-endian [M68000PM] 1.6; the core's guest memory is
;;;; big-endian too, so an access is a plain one. An address is cut to the
;;;; model's address bus (:addr-bits) before the bus sees it; a model with an
;;;; MMU translates it first (mmu.lisp). The accesses of a body:
;;;;
;;;;   (rd n a)  (wr n a v)    an n-bit data read or write at a (the data
;;;;                function code of the current mode); an odd word or long
;;;;                address is an address error on a model with :odd-fault
;;;;   (rd-fc n a fc)  (wr-fc n a v fc)   with an explicit function code (MOVES)
;;;;   (next-word) (next-long) an extension word (long) from the instruction
;;;;                stream at npc, which advances
;;;;
;;;; Exceptions (docs/norm.md, topic 3): a body raises by kind, and the
;;;; code is left in exc for the step (exc.lisp) to deliver: the code is the
;;;; vector number, plus the access (256 a write, 512 a fetch) for a bus or
;;;; address error. A raise leaves the body at once (:exit): a fault in the
;;;; middle of an instruction stops it there, and the step puts back the
;;;; registers it had written (exec.lisp), so that a faulting instruction
;;;; writes nothing, as the 68010 and later restart it and as the kit's
;;;; contract says.

(in-package :isa.m68k)

(defstruct (m68k (:conc-name m68k-))
  (d (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (a (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (usp 0 :type (unsigned-byte 32))
  (isp 0 :type (unsigned-byte 32))
  (msp 0 :type (unsigned-byte 32))
  (sr #x2700 :type (unsigned-byte 16))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (ir 0 :type (unsigned-byte 16))
  (vbr 0 :type (unsigned-byte 32))
  (sfc 0 :type (unsigned-byte 32))
  (dfc 0 :type (unsigned-byte 32))
  (cacr 0 :type (unsigned-byte 32))
  (caar 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 16))
  (faddr 0 :type (unsigned-byte 32))
  (fssw 0 :type (unsigned-byte 32))
  (stop 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (ivec 0 :type (unsigned-byte 16))
  (ppc 0 :type (unsigned-byte 32))
  (irqlast 0 :type (unsigned-byte 8))      ; the level seen last (level 7 is taken on its edge)
  (resets 0 :type (unsigned-byte 32))      ; RESET instructions executed (the machine resets its devices)
  (refused 0 :type (unsigned-byte 8))      ; what was refused (+refused-...+), with the exception :not-described
  ;; the FPU's (fpu.lisp)
  (fp (make-array 8 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (8)))
  (fpcr 0 :type (unsigned-byte 32))
  (fpsr 0 :type (unsigned-byte 32))
  (fpiar 0 :type (unsigned-byte 32))
  (fpstate 0 :type (unsigned-byte 2))      ; 0 null (reset), 1 idle, 2 the 68040's unimplemented instruction
  (fpcmd 0 :type (unsigned-byte 16))       ; that instruction's command word, its destination and source
  (fpftemp 0 :type (unsigned-byte 128))
  (fpetemp 0 :type (unsigned-byte 128))
  ;; the MMUs' (mmu.lisp)
  (tc 0 :type (unsigned-byte 32))
  (crp 0 :type (unsigned-byte 64))
  (srp 0 :type (unsigned-byte 64))
  (drp 0 :type (unsigned-byte 64))
  (tt0 0 :type (unsigned-byte 32))
  (tt1 0 :type (unsigned-byte 32))
  (mmusr 0 :type (unsigned-byte 32))
  (pcsr 0 :type (unsigned-byte 16))        ; 68851: PMMU cache status (read-only)
  (cal 0 :type (unsigned-byte 8))          ; 68851: current access level (bits 7-5)
  (val 0 :type (unsigned-byte 8))          ; 68851: validate access level (bits 7-5)
  (scc 0 :type (unsigned-byte 8))          ; 68851: stack change control
  (ac 0 :type (unsigned-byte 16))          ; 68851: access control (MC 7, ALC 5-4, MDS 1-0)
  (bad (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (bac (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (pstate 0 :type (unsigned-byte 2))       ; 68851 PSAVE/PRESTORE: 0 null, 1 idle
  (urp 0 :type (unsigned-byte 32))
  (itt0 0 :type (unsigned-byte 32))
  (itt1 0 :type (unsigned-byte 32))
  (dtt0 0 :type (unsigned-byte 32))
  (dtt1 0 :type (unsigned-byte 32))
  (pcr 0 :type (unsigned-byte 32))
  (buscr 0 :type (unsigned-byte 32))
  ;; the registers as the instruction found them (exec.lisp: a fault puts them back)
  (sd (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (sa (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (ssr 0 :type (unsigned-byte 16)))

;;; pending exceptions (m68k-exc): the vector number [M68000PM] B.1, with
;;; the access of a bus or address error above it; 0 is none
(defconstant +exc-bus-read+ 2)
(defconstant +exc-bus-write+ #x102)
(defconstant +exc-bus-fetch+ #x202)
(defconstant +exc-addr-read+ 3)
(defconstant +exc-addr-write+ #x103)
(defconstant +exc-addr-fetch+ #x203)
(defconstant +exc-illegal+ 4)
(defconstant +exc-zero-divide+ 5)
(defconstant +exc-chk+ 6)
(defconstant +exc-trapv+ 7)
(defconstant +exc-privilege+ 8)
(defconstant +exc-trace+ 9)
(defconstant +exc-line-a+ 10)
(defconstant +exc-line-f+ 11)
(defconstant +exc-cop-protocol+ 13)
(defconstant +exc-format+ 14)
(defconstant +exc-trap+ 32)                ; TRAP #n: the vector is 32 + n (exc.lisp)
(defconstant +exc-fp+ 48)                  ; an enabled FP exception: 48-54 by priority (fpu.lisp)
(defconstant +exc-fp-unsupp+ 55)           ; 68040/060: unimplemented data type
(defconstant +exc-mmu-config+ 56)
(defconstant +exc-mmu-illegal+ 57)
(defconstant +exc-mmu-level+ 58)
(defconstant +exc-unimp-ea+ 60)            ; 68060
(defconstant +exc-unimp-int+ 61)           ; 68060
(defconstant +exc-fp-unimp+ #x40B)         ; 68040/060: an unimplemented FP instruction, vector 11
(defconstant +exc-fp-disabled+ #x80B)      ; no FPU (68LC040, 68EC040, 68LC060 ...): vector 11, format 4
(defconstant +exc-refused+ #x1000)         ; not described yet: the step stops (m68k-refused says what)

;;; what a refusal names (m68k-refused): each a thing the description
;;; does not describe yet, with the reason in the file that refuses it
(defconstant +refused-callm+ 1)            ; CALLM/RTM (flow.lisp)
(defconstant +refused-bdm+ 2)              ; BGND: the CPU32's background debug mode (flow.lisp)
(defconstant +refused-halt+ 3)             ; HALT: the 68060's halted state (flow.lisp)
(defconstant +refused-tbl+ 4)              ; TBL*: the CPU32's table lookups (sys.lisp)
(defconstant +refused-nested+ 5)           ; a fault while an exception is stacked (exc.lisp)
(defconstant +refused-t0+ 6)               ; trace on change of flow, T0 (exc.lisp)
(defconstant +refused-fpu+ 7)              ; an FPU instruction not described yet (fpu.lisp)
(defconstant +refused-mmu+ 8)              ; an MMU operation not described yet (mmu.lisp)
(defconstant +refused-cop+ 9)              ; a coprocessor other than the FPU and the MMU (exec.lisp)
;; 10 is exec.lisp's +refused-undescribed+
(defconstant +refused-fp-trap+ 11)         ; an enabled FP exception (fpu.lisp)
(defconstant +refused-fp-unsupp+ 12)       ; 68040/060: an unsupported data type, a forced OVFL/UNFL trap (fpu.lisp)
(defconstant +refused-fp-busy+ 13)         ; FRESTORE of a busy frame (fpu.lisp)

;;; ---- registers -------------------------------------------------------------------
;;;
;;; docs/norm.md, topics 1 and 2. The CCR is SR's low byte [M68000PM] 1.1.4,
;;; 1.3.2; T0 and M exist on the models that have them (:sr-mask).

(defregs m68k
  (d :count 8 :width 32 :role :gpr)
  (a :count 8 :width 32)
  (usp :width 32) (isp :width 32) (msp :width 32)
  (sr :width 16 :role :flags :codes (c v z n x)
      :fields ((c 0) (v 1) (z 2) (n 3) (x 4) (ipl 8 3) (m 12) (s 13) (t0 14) (t1 15)))
  (vbr :width 32) (sfc :width 32) (dfc :width 32) (cacr :width 32) (caar :width 32)
  (fp :count 8 :width 80 :storage 128)
  (fpcr :width 32 :fields ((rnd 4 2) (prec 6 2) (inex1 8) (inex2 9) (dz 10) (unfl 11)
                           (ovfl 12) (operr 13) (snan 14) (bsun 15)))
  (fpsr :width 32 :fields ((ainex 3) (adz 4) (aunfl 5) (aovfl 6) (aiop 7)
                           (inex1 8) (inex2 9) (dz 10) (unfl 11) (ovfl 12) (operr 13) (snan 14) (bsun 15)
                           (quot 16 8) (nan 24) (inf 25) (zero 26) (neg 27)))
  (fpiar :width 32))

;; the supervisor bit as a boolean
(defmacro supervisor-p () `(= (reg-field sr s) 1))

;; BODY in supervisor mode, else a privilege violation [M68000PM] 1.3.1
(defmacro supervisor-only (&body body)
  `(if (supervisor-p) (progn ,@body) (raise :privileged)))

;; the function codes [M68000PM] 1.1, [MC68030UM] 4.1: user data 1, user
;; program 2, supervisor data 5, supervisor program 6
(defmacro data-fc () `(if (supervisor-p) 5 1))
(defmacro prog-fc () `(if (supervisor-p) 6 2))

;;; ---- control flow ------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 4. Instructions have 1 to 11 words: the step sets
;;; npc past the opcode word (step-begin 2), the extension words advance it
;;; (next-word), and a branch writes it. A relative branch is from the
;;; address of the word after the opcode, pc + 2 [M68000PM] 4 "Bcc".

(defcontrol m68k :pc (m68k-pc cpu) :npc (m68k-npc cpu) :addr-width 32 :insn-bytes :variable :insn-align 2 :rel-base :pc)

;; a general operand's mode and register are two fields (gen/opcodes.lisp):
;; em and er, and MOVE's destination dm and dr. In mode 0 (Dn) and mode 1
;; (An) the register field is the register (ea.lisp, WITH-EA); MOVE's
;; destination has no An mode (MOVEA is its own instruction)
(defspecifiers m68k (em :mode-of er :modes (0 1)) (dm :mode-of dr :modes (0)))

;;; ---- exceptions --------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 3, with the kinds of the 680x0 beyond the standard
;;; ones: :line-a and :line-f (the A-line and F-line emulators),
;;; :cop-protocol, :format-error (RTE of a frame the model does not have),
;;; :fp-unimplemented (an FP instruction the 68040/060 leaves to software),
;;; :fp-disabled (an FP instruction on a model without FPU), :fp-unsupported
;;; (unimplemented data type), :mmu-config :mmu-illegal :mmu-level (the
;;; 68851's and the 68030's), :unimplemented-ea and :unimplemented-int (the
;;; 68060's).

(defexceptions m68k :place (m68k-exc cpu)
  :record ((:address (m68k-faddr cpu) 32))
  :exit (return-from m68k-sem 0)
  :kinds ((:bus-error (:fetch +exc-bus-fetch+) (:load +exc-bus-read+) (:store +exc-bus-write+))
          (:page-fault (:fetch +exc-bus-fetch+) (:load +exc-bus-read+) (:store +exc-bus-write+))
          (:address-error (:fetch +exc-addr-fetch+) (:load +exc-addr-read+) (:store +exc-addr-write+))
          (:illegal +exc-illegal+) (:breakpoint +exc-illegal+)
          (:divide-error +exc-zero-divide+) (:bound +exc-chk+) (:trap +exc-trapv+)
          (:privileged +exc-privilege+) (:debug +exc-trace+)
          (:line-a +exc-line-a+) (:line-f +exc-line-f+) (:cop-protocol +exc-cop-protocol+)
          (:format-error +exc-format+) (:syscall +exc-trap+) (:float +exc-fp+)
          (:fp-unsupported +exc-fp-unsupp+) (:fp-unimplemented +exc-fp-unimp+)
          (:fp-disabled +exc-fp-disabled+)
          (:mmu-config +exc-mmu-config+) (:mmu-illegal +exc-mmu-illegal+) (:mmu-level +exc-mmu-level+)
          (:unimplemented-ea +exc-unimp-ea+) (:unimplemented-int +exc-unimp-int+)
          (:not-described +exc-refused+)))

;; refuse what is not described yet: WHAT (a +refused-...+) recorded,
;; the step stops; never a silent wrong result (CLAUDE.md)
(defmacro refuse (what)
  `(progn (setf (m68k-refused cpu) ,what) (raise :not-described)))

;; leave the body when a function it called raised (an access through the MMU)
(defmacro exit-if-raised () `(when (/= (m68k-exc cpu) 0) (return-from m68k-sem 0)))

;;; ---- memory ------------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 8: big-endian, the core's flat space. The address
;;; bus (:addr-bits) is applied here, per access: an access whose bytes
;;; cross the top of a 24-bit space wraps to address 0 as the bus does
;;; (the 68000's long access is two word accesses).

(defmem m68k :order :be :addr-width 32)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun env-model-prop (env key)
    (static-value `(model-value ,key) env))
  (defun env-model-has (env feature)
    (static-value `(model-has ,feature) env)))

;; an N-bit access of the bus at the physical address PA (already
;; translated): cut to the address bus
(defmacro bus-rd (n pa &environment env)
  (let ((ab (env-model-prop env :addr-bits)))
    (if (or (= ab 32) (= n 8))
        `(mem ,n (wrap ,ab ,pa))
        (let ((p (gensym "PA")))
          `(let ((,p (wrap ,ab ,pa)))
             (if (> ,p ,(- (ash 1 ab) (/ n 8)))
                 ,(if (= n 16)
                      `(logior (ash (mem 8 ,p) 8) (mem 8 (wrap ,ab (+ ,p 1))))
                      `(logior (ash (bus-rd 16 ,p) 16) (bus-rd 16 (+ ,p 2))))
                 (mem ,n ,p)))))))

(defmacro bus-wr (n pa v &environment env)
  (let ((ab (env-model-prop env :addr-bits)))
    (if (or (= ab 32) (= n 8))
        `(set-mem ,n (wrap ,ab ,pa) ,v)
        (let ((p (gensym "PA")) (x (gensym "V")))
          `(let ((,p (wrap ,ab ,pa)) (,x ,v))
             (if (> ,p ,(- (ash 1 ab) (/ n 8)))
                 ,(if (= n 16)
                      `(progn (set-mem 8 ,p (bit-field ,x 8 8)) (set-mem 8 (wrap ,ab (+ ,p 1)) (wrap 8 ,x)))
                      `(progn (bus-wr 16 ,p (bit-field ,x 16 16)) (bus-wr 16 (+ ,p 2) (wrap 16 ,x))))
                 (set-mem ,n ,p ,x)))))))

;; the access check of the models with :odd-fault
(defmacro odd-check (n a access &environment env)
  (if (and (> n 8) (env-model-has env :odd-fault))
      `(when (= (bit-at ,a 0) 1) (raise :address-error :address ,a :access ,access))
      nil))

;; an N-bit read at the logical address A with function code FC: through
;; the MMU on a model with one (mmu.lisp's M-READ), else the bus
(defmacro rd-fc (n a fc &environment env)
  (let ((g (gensym "A")))
    `(let ((,g (wrap 32 ,a)))
       (odd-check ,n ,g :load)
       ,(if (null (env-model-prop env :mmu))
            (progn fc `(bus-rd ,n ,g))
            (let ((v (gensym "V")))
              `(let ((,v (mcall ,(intern (format nil "READ~D" n) :isa.m68k) ,g ,fc)))
                 (exit-if-raised)
                 ,v))))))

(defmacro wr-fc (n a v fc &environment env)
  (let ((g (gensym "A")))
    `(let ((,g (wrap 32 ,a)))
       (odd-check ,n ,g :store)
       ,(if (null (env-model-prop env :mmu))
            (progn fc `(bus-wr ,n ,g ,v))
            `(progn (mcall ,(intern (format nil "WRITE~D" n) :isa.m68k) ,g (wrap ,n ,v) ,fc)
                    (exit-if-raised))))))

(defmacro rd (n a) `(rd-fc ,n ,a (data-fc)))
(defmacro wr (n a v) `(wr-fc ,n ,a ,v (data-fc)))

;; the next extension word of the instruction stream, from npc (program space)
(defmacro next-word ()
  `(let ((w (rd-fc 16 (m68k-npc cpu) (prog-fc))))
     (setf (m68k-npc cpu) (wrap 32 (+ (m68k-npc cpu) 2)))
     w))

(defmacro next-long ()
  `(let ((hi (next-word)))
     (logior (ash hi 16) (next-word))))

;;; ---- the stack ------------------------------------------------------------------
;;;
;;; A7 is the active stack pointer. Pushes and pops of a body (BSR, LINK,
;;; RTS ...) go through it as data accesses of the current mode.

(defmacro push32 (v)
  `(let ((sp (wrap 32 (- (reg a 7) 4))))
     (wr 32 sp ,v)
     (set-reg a 7 sp)))
(defmacro push16 (v)
  `(let ((sp (wrap 32 (- (reg a 7) 2))))
     (wr 16 sp ,v)
     (set-reg a 7 sp)))

;;; ---- the status register --------------------------------------------------------
;;;
;;; Writing SR (MOVE to SR, RTE, ANDI/ORI/EORI to SR, exception entry)
;;; selects the stack: A7 is saved to the slot of the mode left and loaded
;;; from the slot of the mode entered [M68000PM] 1.3, [MC68020UM] 1.3.1.
;;; Only the model's bits are kept (:sr-mask).

(defm68kfn set-sr ((v (unsigned-byte 16)))
  (let ((old (reg sr)) (new (logand v (model-value :sr-mask))))
    (cond ((= (bit-at old 13) 0) (set-reg usp (reg a 7)))
          ((and (model-has :msp) (= (bit-at old 12) 1)) (set-reg msp (reg a 7)))
          (t (set-reg isp (reg a 7))))
    (set-reg sr new)
    (cond ((= (bit-at new 13) 0) (set-reg a 7 (reg usp)))
          ((and (model-has :msp) (= (bit-at new 12) 1)) (set-reg a 7 (reg msp)))
          (t (set-reg a 7 (reg isp))))
    0))

;; the stack pointer of a mode, wherever it is: A7 when it is the active
;; one, else its slot (MOVE USP, MOVEC)
(defmacro mode-sp (which)
  (ecase which
    (:usp `(if (supervisor-p) (reg usp) (reg a 7)))
    (:isp `(if (and (supervisor-p) (or (not (model-has :msp)) (= (reg-field sr m) 0)))
               (reg a 7) (reg isp)))
    (:msp `(if (and (supervisor-p) (model-has :msp) (= (reg-field sr m) 1)) (reg a 7) (reg msp)))))

(defmacro set-mode-sp (which v)
  (ecase which
    (:usp `(if (supervisor-p) (set-reg usp ,v) (set-reg a 7 ,v)))
    (:isp `(if (and (supervisor-p) (or (not (model-has :msp)) (= (reg-field sr m) 0)))
               (set-reg a 7 ,v) (set-reg isp ,v)))
    (:msp `(if (and (supervisor-p) (model-has :msp) (= (reg-field sr m) 1)) (set-reg a 7 ,v) (set-reg msp ,v)))))
