;;;; ctl.lisp - SPU branches, hints, stop, halt and the other control insns.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; SPU-STEP sets npc to pc + 4 before an instruction runs; a branch writes
;;;; npc (core's branch-to, defcontrol spu in state.lisp: targets masked
;;;; with 0x3FFFC; relative ones pc-rel). Link registers receive pc + 4 in
;;;; the preferred slot, 0 elsewhere. Conditional branches test the word (or
;;;; halfword: bytes 2-3) preferred slot of rt. Branch hints have no effect.
;;;; An indirect branch that is taken, and iret, change the interrupt enable
;;;; before the target runs: its D bit (instruction bit 12) disables the
;;;; interrupts, its E bit (13) enables them (exec.lisp). Both set is
;;;; undefined in the ISA: here D wins.
;;;;
;;;; stop / stopd end execution: the running flag is cleared, the stopped
;;;; flag set and the 14-bit code recorded; npc points after the stop (as the
;;;; SPU's NPC register does), so a resumed SPU continues there. A halt
;;;; (heq, hgt, hlgt and immediates) sets the halted flag instead.

(in-package :isa.spu)

(defconstant +spu-bmask+ #x3FFFC)

(defmacro rel-target () `(pc-rel (ash (sext 16 i16) 2)))
(defmacro abs-target () `(ash (sext 16 i16) 2))
(defmacro link-value () `(pref32 (wrap 18 (link-address))))

;; branch to TARGET through an indirect branch: its D and E bits (bits 5 and 4 of RB) first,
;; written directly on the state so isel covers the indirect branches from DEFINSN
(defmacro branch-ind (target)
  `(progn (cond ((logbitp 5 rb) (setf (spu-ie cpu) 0))
                ((logbitp 4 rb) (setf (spu-ie cpu) 1)))
          (branch-to ,target)))

;; what a stop and a halt write, on the state itself (a body's writes, which isel covers: its slots), the flags'
;; values in place
(defmacro spu-stop (cpu code)
  `(progn (setf (spu-stop-code ,cpu) ,code
                (spu-status ,cpu) (logior (logandc2 (spu-status ,cpu) ,+spu-running+) ,+spu-stopped+))
          nil))

(defmacro spu-halt (cpu)
  `(progn (setf (spu-status ,cpu) (logior (logandc2 (spu-status ,cpu) ,+spu-running+) ,+spu-halted+))
          nil))

;;; ---- relative and absolute branches --------------------------------------------

(defspu br :ri16 #x064 ((rel i16)) (branch-to (rel-target)))
(defspu bra :ri16 #x060 ((abs i16)) (branch-to (abs-target)))
(defspu brsl :ri16 #x066 (rt (rel i16))
  (set-reg gpr rt (link-value))
  (branch-to (rel-target)))
(defspu brasl :ri16 #x062 (rt (abs i16))
  (set-reg gpr rt (link-value))
  (branch-to (abs-target)))
(defspu brz :ri16 #x040 (rt (rel i16))
  (when (= (slot32 rt) 0) (branch-to (rel-target))))
(defspu brnz :ri16 #x042 (rt (rel i16))
  (when (/= (slot32 rt) 0) (branch-to (rel-target))))
(defspu brhz :ri16 #x044 (rt (rel i16))
  (when (= (lane-be 16 (reg gpr rt) 1) 0) (branch-to (rel-target))))
(defspu brhnz :ri16 #x046 (rt (rel i16))
  (when (/= (lane-be 16 (reg gpr rt) 1) 0) (branch-to (rel-target))))

;;; ---- indirect branches (target in the preferred slot of ra) ---------------------

(defspu bi :rr #x1a8 (ra) (branch-ind (slot32 ra)))
(defspu bisl :rr #x1a9 (rt ra)
  (let ((target (slot32 ra)))
    (set-reg gpr rt (link-value))
    (branch-ind target)))
(defspu iret :rr #x1aa () (branch-ind (reg srr0)))
;; branch indirect and set link if an (unmasked) event is pending: SPU-EVENT-PENDING, a call declared in
;; chan.lisp after the functions it calls (a DEFCALL's body is checked against its declaration there)
(defspu bisled :rr #x1ab (rt ra)
  (let ((target (slot32 ra))
        (events (spu-event-pending cpu)))
    (set-reg gpr rt (link-value))
    (when (/= events 0)
      (branch-ind target))))
(defspu biz :rr #x128 (rt ra)
  (when (= (slot32 rt) 0) (branch-ind (slot32 ra))))
(defspu binz :rr #x129 (rt ra)
  (when (/= (slot32 rt) 0) (branch-ind (slot32 ra))))
(defspu bihz :rr #x12a (rt ra)
  (when (= (lane-be 16 (reg gpr rt) 1) 0) (branch-ind (slot32 ra))))
(defspu bihnz :rr #x12b (rt ra)
  (when (/= (lane-be 16 (reg gpr rt) 1) 0) (branch-ind (slot32 ra))))

;;; ---- branch hints: no architectural effect ------------------------------------------
;;;
;;; What a hint names is a fact of its encoding (:props :hint): the branch, a distance from the hint, and the
;;; address it goes to, a distance too, an address, or a register's word. A number of words is given by its pieces,
;;; (field width low-bit), the lowest first; the highest bit is its sign ([SPUISA], "Hint for Branch"; [CBEPH] 1.11,
;;; Table 24-3). What a hint costs and saves is the cost model's (cost.lisp, :hint-...).

(defspu hbr :rr #x1ac (rb ra)
  (:props :branch-hint (:kind :ahead :branch-field (rb rt) :target-reg ra
                        :insns 8 :cycles 11 :reach-fwd 255 :reach-bwd 256
                        :ref "[SPUISA] / [CBEPH] 20.3")
          :hint (:branch ((rt 7 0) (rb 2 0)) :register ra))
  nil)
(defspu hbra :ri18 #x08 (rt i18)
  (:props :branch-hint (:kind :ahead :branch-field (i18 rt) :target-field i18 :absolute t
                        :insns 8 :cycles 11 :reach-fwd 255 :reach-bwd 256
                        :ref "[SPUISA] / [CBEPH] 20.3")
          :hint (:branch ((rt 7 0) (i18 2 16)) :address ((i18 16 0))))
  nil)
(defspu hbrr :ri18 #x09 (rt i18)
  (:props :branch-hint (:kind :ahead :branch-field (i18 rt) :target-field i18 :relative t
                        :insns 8 :cycles 11 :reach-fwd 255 :reach-bwd 256
                        :ref "[SPUISA] / [CBEPH] 20.3")
          :hint (:branch ((rt 7 0) (i18 2 16)) :distance ((i18 16 0))))
  nil)

;;; ---- stop, halt, no-ops, SPRs ---------------------------------------------------

(definsn spu stop "00000000000 ------- code:14"
  (:asm "stop" code)
  (spu-stop cpu code))
;; stop and signal with dependencies: the debugger stop, code 0x3FFF
(defspu stopd :rr #x140 (rt ra rb)
  (spu-stop cpu #x3FFF))

(defspu heq :rr #x3d8 (ra rb)
  (when (= (slot32 ra) (slot32 rb)) (spu-halt cpu)))
(defspu hgt :rr #x258 (ra rb)
  (when (> (sext 32 (slot32 ra)) (sext 32 (slot32 rb))) (spu-halt cpu)))
(defspu hlgt :rr #x2d8 (ra rb)
  (when (> (slot32 ra) (slot32 rb)) (spu-halt cpu)))
(defspu heqi :ri10 #x7f (ra i10)
  (when (= (slot32 ra) (wrap 32 (sext 10 i10))) (spu-halt cpu)))
(defspu hgti :ri10 #x4f (ra i10)
  (when (> (sext 32 (slot32 ra)) (sext 10 i10)) (spu-halt cpu)))
(defspu hlgti :ri10 #x5f (ra i10)
  (when (> (slot32 ra) (wrap 32 (sext 10 i10))) (spu-halt cpu)))

;; the two that only fill a place in an aligned pair, one for each pipe (:props :fills; SYNC and DSYNC do no more to the
;; state, but wait)
(definsn spu lnop "00000000001 ---------------------" (:asm "lnop") (:props :fills :odd) nil)
(defspu nop :rr #x201 () (:props :fills :even) nil)
;; SYNC and DSYNC end every load, store and channel access before any after them ([CBEHB] 20.1.3.1, 20.1.3.2): an order
;; for who else reads or writes this local store. SYNC's C bit (channels) and its fetch are no-ops; where the guest's
;; threads never run at once both are. :props :ends says what they end, as a fact: SYNC the instructions fetched before,
;; too, so it stands before code that a store or a transfer brought ([SPUISA] p. 242, Table 13-3 p. 256)
(defmacro def-spu-barrier (name op &rest ends)
  `(defspu ,name :rr ,op () (:props :ends ,ends) ,(and (build-has :threads-host) '(order-accesses :ll :ls :ss :sl))))
(def-spu-barrier sync #x002 :fetch :local :channels)
(def-spu-barrier dsync #x003 :local :channels)
;; the SPU has no readable SPRs in this model: mfspr reads 0, mtspr is ignored
(defspu mfspr :rr #x00c (rt ra) (set-reg gpr rt 0))
(defspu mtspr :rr #x10c (ra rt) nil)
