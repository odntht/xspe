;;;; state.lisp - the SuperH state: registers and banks, SR, control flow with its delay slot, exceptions, memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One state for every model [SH1SH2PM] 2, [SH4SM] 2. The slots are the
;;;; programming model's; a model uses the ones it has (model.lisp):
;;;;
;;;;   r            R0-R15 as the program sees them now. On level 3 and 4
;;;;                R0-R7 are banked: r holds the bank in use (bank 1 when
;;;;                SR.MD = 1 and SR.RB = 1, else bank 0) and rbank the other
;;;;                one, so that R0-R15 are one plain register file; a write
;;;;                of SR that changes the bank in use exchanges them
;;;;                [SH4SM] 2.2 *(unverified)*, as [MAME] sh4comn.cpp does
;;;;   sr           T S IMASK Q M, and on level 3 and 4 MD RB BL (and FD on
;;;;                the SH-4)
;;;;   gbr vbr mach macl pr      the SH-1's registers
;;;;   ssr spc sgr dbr           saved SR, saved PC, saved R15 and the debug
;;;;                base (level 3: SSR SPC; the SH-4 adds SGR and DBR)
;;;;   pc npc nnpc taken slot    the control flow (below)
;;;;   fr xf fpscr fpul          the SH-4's FPU (fpu.lisp): fr is the bank of
;;;;                FPSCR.FR in use, xf the other one, exchanged as r and rbank
;;;;   pteh ptel ptea ttb tea mmucr ccr tra expevt intevt qacr0 qacr1
;;;;                the CPU core's control registers of level 3 and 4,
;;;;                which the program reaches at their addresses (mmu.lisp)
;;;;   sq           the SH-4's two store queues, 8 longwords each (mmu.lisp)
;;;;   utlbh utlbl utlba         the TLB entries: 64 on SH-4 (with utlba),
;;;;                128 (32 sets x 4 ways) on SH-3 (mmu.lisp)
;;;;   ocram        the SH-4's operand cache as RAM, CCR.ORA (mmu.lisp)
;;;;   exc faddr    a pending exception and its address, for the step
;;;;   stop refused SLEEP's wait and a refusal (exec.lisp)
;;;;   irq ivec nmi the interrupt level the machine asserts, the vector
;;;;                (level 1, 2) or INTEVT code (level 3, 4) it gives on
;;;;                acceptance, and an NMI edge (exc.lisp)
;;;;
;;;; Control flow (docs/norm.md topic 4): one delay slot. A delayed branch
;;;; (BRA BSR BRAF BSRF JMP JSR RTS RTE BT/S BF/S) writes nnpc, and the next
;;;; instruction runs in its delay slot; BT and BF have no delay slot
;;;; (core's branch-now). The PC of an operand, "PC" in the manuals, is
;;;; the instruction's address plus 4, and in a delay slot the branch
;;;; target plus 2 [SH4SM] "MOVA" *(unverified)*, [MAME] sh2.cpp's
;;;; execute_run (pc is the target while the slot runs): both are npc + 2,
;;;; so pc-rel is from npc (:rel-base :npc), and the link of BSR is
;;;; npc + 2. slot is 1 while an instruction runs in a delay slot: a
;;;; branch there is a slot illegal instruction, and an exception there
;;;; returns to the branch.
;;;;
;;;; Exceptions (docs/norm.md, topic 3): a body raises by kind, the code is
;;;; left in exc for the step (exc.lisp) to deliver. A raise leaves the
;;;; body at once (:exit). The bodies read every operand before they
;;;; write a register, so that an instruction that raises writes nothing.
;;;;
;;;; Memory (topic 8): the model's byte order. Level 1 and 2 cut an
;;;; address below #x40000000 to :addr-mask (the cache-through area mirrors
;;;; the cache area) and pass every other address to the bus as it is.
;;;; Level 3 and 4 have the areas P0-P4 and the MMU (mmu.lisp).

(in-package :isa.sh)

(defstruct (sh (:conc-name sh-))
  (r (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (rbank (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (sr #xF0 :type (unsigned-byte 32))
  (gbr 0 :type (unsigned-byte 32))
  (vbr 0 :type (unsigned-byte 32))
  (ssr 0 :type (unsigned-byte 32))
  (spc 0 :type (unsigned-byte 32))
  (sgr 0 :type (unsigned-byte 32))
  (dbr 0 :type (unsigned-byte 32))
  (mach 0 :type (unsigned-byte 32))
  (macl 0 :type (unsigned-byte 32))
  (pr 0 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (nnpc 0 :type (unsigned-byte 32))
  (taken 0 :type (unsigned-byte 8))
  (slot 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 16))
  (faddr 0 :type (unsigned-byte 32))
  (stop 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (ivec 0 :type (unsigned-byte 32))
  (nmi 0 :type (unsigned-byte 8))
  ;; the FPU's (fpu.lisp)
  (fr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (xf (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (fpscr #x00040001 :type (unsigned-byte 32))
  (fpul 0 :type (unsigned-byte 32))
  ;; the CPU core's control registers (mmu.lisp)
  (pteh 0 :type (unsigned-byte 32))
  (ptel 0 :type (unsigned-byte 32))
  (ptea 0 :type (unsigned-byte 32))
  (ttb 0 :type (unsigned-byte 32))
  (tea 0 :type (unsigned-byte 32))
  (mmucr 0 :type (unsigned-byte 32))
  (ccr 0 :type (unsigned-byte 32))
  (tra 0 :type (unsigned-byte 32))
  (expevt 0 :type (unsigned-byte 32))
  (intevt 0 :type (unsigned-byte 32))
  (qacr0 0 :type (unsigned-byte 32))
  (qacr1 0 :type (unsigned-byte 32))
  (sq (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (utlbh (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (utlbl (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (utlba (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (ocram (make-array 8192 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8192))))

;;; pending exceptions (sh-exc): the description's own numbers; exc.lisp
;;; gives each its vector (level 1, 2) or EXPEVT code (level 3, 4)
(defconstant +exc-illegal+ 1)             ; a general illegal instruction
(defconstant +exc-slot-illegal+ 2)        ; an illegal instruction in a delay slot
(defconstant +exc-addr-load+ 3)           ; an address error: a data read
(defconstant +exc-addr-store+ 4)          ; a data write
(defconstant +exc-addr-fetch+ 5)          ; an instruction fetch
(defconstant +exc-trapa+ 6)               ; TRAPA #imm (the number in tra)
(defconstant +exc-tlb-load+ 7)            ; a TLB miss: data read
(defconstant +exc-tlb-store+ 8)           ; data write
(defconstant +exc-tlb-fetch+ 9)           ; instruction fetch
(defconstant +exc-prot-load+ 10)          ; a TLB protection violation: data read
(defconstant +exc-prot-store+ 11)         ; data write
(defconstant +exc-prot-fetch+ 12)         ; instruction fetch
(defconstant +exc-initial-write+ 13)      ; the first write of a clean page
(defconstant +exc-fpu-disable+ 14)        ; an FPU instruction with SR.FD = 1
(defconstant +exc-slot-fpu-disable+ 15)   ; the same in a delay slot
(defconstant +exc-fpu+ 16)                ; an enabled FPU exception
(defconstant +exc-tlb-multi+ 17)          ; two UTLB entries match: a reset
(defconstant +exc-refused+ #x100)         ; not described yet: the step stops (sh-refused says what)

;;; what a refusal names (sh-refused): each a boundary the description
;;; refuses rather than silently guessing, with the reason in its file
(defconstant +refused-undescribed+ 1)     ; an encoding of the table without semantics (exec.lisp)
(defconstant +refused-blocked+ 4)         ; an exception while SR.BL = 1, or TLB multi-hit, in HLE (exc.lisp)

;;; ---- registers -------------------------------------------------------------------
;;;
;;; docs/norm.md, topics 1 and 2. SR's bits [SH4SM] 2.2.4, [MAME] sh.h and
;;; sh4comn.h: T 0, S 1, IMASK 7-4, Q 8, M 9, FD 15, BL 28, RB 29, MD 30.
;;; FPSCR's [SH4SM] 6.2? *(unverified)*, [MAME] sh4comn.h: RM 1-0, the
;;; flag field 6-2, the enable field 11-7, the cause field 17-12, DN 18,
;;; PR 19, SZ 20, FR 21. The fields are named for their bits, with -BIT
;;; where the name alone is one letter.

(defregs sh
  (r :count 16 :width 32 :role :gpr)
  (rbank :count 8 :width 32)
  (sr :width 32 :role :flags :codes (tbit qbit mbit)
      :fields ((tbit 0) (sbit 1) (imask 4 4) (qbit 8) (mbit 9) (fd 15) (bl 28) (rb 29) (md 30)))
  (gbr :width 32) (vbr :width 32) (ssr :width 32) (spc :width 32) (sgr :width 32) (dbr :width 32)
  (mach :width 32) (macl :width 32) (pr :width 32)
  (fr :count 16 :width 32) (xf :count 16 :width 32)
  (fpscr :width 32 :fields ((rm 0 2) (flags 2 5) (enables 7 5) (cause 12 6) (dn 18) (prbit 19)
                            (szbit 20) (frbit 21)))
  (fpul :width 32))

;; T as a value 0 or 1, and its write
(defmacro tbit () `(reg-field sr tbit))
(defmacro set-tbit (v) `(set-reg-field sr tbit ,v))

;; privileged mode: level 3 and 4 have SR.MD; level 1 and 2 have no user mode
(defmacro privileged-p (&environment env)
  (if (>= (static-value '(model-value :level) env) 3) `(= (reg-field sr md) 1) t))

;; BODY in privileged mode, else a general illegal instruction [SH4SM] 5.?
;; "Illegal instruction": a privileged instruction in user mode *(unverified)*
(defmacro privileged-only (&body body)
  `(if (privileged-p) (progn ,@body) (raise :illegal)))

;;; ---- control flow ------------------------------------------------------------------

(defcontrol sh :pc (sh-pc cpu) :npc (sh-npc cpu) :nnpc (sh-nnpc cpu) :taken (sh-taken cpu)
  :delay 1 :addr-width 32 :insn-bytes 2 :rel-base :npc)

;; the operand PC of the manuals: the instruction's address + 4 (header)
(defmacro op-pc () `(pc-rel 2))

;;; ---- exceptions --------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 3, with the kinds of the SuperH beyond the standard
;;; ones: :slot-illegal (an illegal instruction in a delay slot),
;;; :initial-write (the first write of a page whose D bit is 0),
;;; :fpu-disable (an FPU instruction with SR.FD = 1), :tlb-multi (two TLB
;;; entries match), :not-described.

(defexceptions sh :place (sh-exc cpu)
  :record ((:address (sh-faddr cpu) 32))
  :exit (return-from sh-sem 0)
  :kinds ((:illegal +exc-illegal+) (:slot-illegal +exc-slot-illegal+)
          (:address-error (:fetch +exc-addr-fetch+) (:load +exc-addr-load+) (:store +exc-addr-store+))
          (:syscall +exc-trapa+)
          (:page-fault (:fetch +exc-tlb-fetch+) (:load +exc-tlb-load+) (:store +exc-tlb-store+))
          (:protection (:fetch +exc-prot-fetch+) (:load +exc-prot-load+) (:store +exc-prot-store+))
          (:initial-write +exc-initial-write+)
          (:fpu-disable +exc-fpu-disable+) (:slot-fpu-disable +exc-slot-fpu-disable+)
          (:float +exc-fpu+) (:tlb-multi +exc-tlb-multi+)
          (:not-described +exc-refused+)))

;; refuse what is not described yet: WHAT (a +refused-...+) recorded,
;; the step stops; never a silent wrong result (CLAUDE.md)
(defmacro refuse (what)
  `(progn (setf (sh-refused cpu) ,what) (raise :not-described)))

;; leave the body when a function it called raised (an access through the MMU)
(defmacro exit-if-raised () `(when (/= (sh-exc cpu) 0) (return-from sh-sem 0)))

;;; ---- memory ------------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 8: the model's byte order on the core's flat
;;; space. The accesses of a body:
;;;
;;;   (rd n a)  (wr n a v)   an n-bit data read or write (n 8 16 32) at the
;;;                logical address a
;;;
;;; An address error is raised for a word access at an odd address and a
;;; longword access at an address not a multiple of 4 [SH1SH2PM] 5.? "CPU
;;; address errors", [SH4SM] 5.? "Data address error" *(unverified)*.
;;; LLE: the check is in the LLE build only; a commercial game does not
;;; make such an access, and in the HLE build it reads the unaligned bytes.

(defmem sh :order (model-value :endian) :addr-width 32)

(defmacro align-check (n a access)
  (if (= n 8)
      nil
      `(build-case
        (:hle nil)
        (t (when (/= (logand ,a ,(1- (/ n 8))) 0)
             (raise :address-error :address ,a :access ,access))))))

;; level 1 and 2: the address the bus sees (header)
(defmacro bus-address (a &environment env)
  (let ((mask (static-value '(model-value :addr-mask) env)))
    (if (= mask #xFFFFFFFF)
        a
        `(if (< ,a #x40000000) (logand ,a ,mask) ,a))))

(defmacro rd (n a &environment env)
  (let ((g (gensym "A")))
    (if (<= (static-value '(model-value :level) env) 2)
        `(let ((,g (wrap 32 ,a)))
           (align-check ,n ,g :load)
           (mem ,n (bus-address ,g)))
        (let ((v (gensym "V")))
          `(let ((,v (mcall ,(intern (format nil "READ~D" n) :isa.sh) (wrap 32 ,a))))
             (exit-if-raised)
             ,v)))))

(defmacro wr (n a v &environment env)
  (let ((g (gensym "A")))
    (if (<= (static-value '(model-value :level) env) 2)
        `(let ((,g (wrap 32 ,a)))
           (align-check ,n ,g :store)
           (set-mem ,n (bus-address ,g) (wrap ,n ,v)))
        `(progn (mcall ,(intern (format nil "WRITE~D" n) :isa.sh) (wrap 32 ,a) (wrap ,n ,v))
                (exit-if-raised)))))

;;; ---- the status register --------------------------------------------------------
;;;
;;; A write of SR keeps the model's bits (:sr-mask) and, on level 3 and 4,
;;; exchanges r and rbank when the bank in use changes (header).

(defmacro bank-of (sr) `(logand (bit-field ,sr 30 1) (bit-field ,sr 29 1)))

(defshfn set-sr (v)
  (let ((new (logand v (model-value :sr-mask))))
    (when (and (>= (model-value :level) 3) (/= (bank-of new) (bank-of (reg sr))))
      (dotimes (i 8)
        (let ((x (reg r i)))
          (set-reg r i (reg rbank i))
          (set-reg rbank i x))))
    (set-reg sr new)
    0))
