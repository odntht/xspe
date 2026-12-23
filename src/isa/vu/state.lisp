;;;; state.lisp - a vector unit's state in micro mode, and a VIF's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [VUUM] (VU User's Manual) ch. 2-3: a VU has 32 floating-point vector
;;;; registers vf0-vf31 (x y z w, 32 bits each; vf0 reads 0 0 0 1.0), 16
;;;; integer registers vi0-vi15 (16 bits; vi0 reads 0), the accumulator
;;;; ACC, the special registers Q (FDIV results), P (EFU results, VU1), I
;;;; (an immediate from the lower word), R (the random number), the MAC,
;;;; status and clipping flags, and TPC. Its memories are the machine's:
;;;; the micro (instruction) memory and the data memory live in the core's
;;;; guest memory at MICRO-BASE and DATA-BASE (4 KiB each for VU0, 16 KiB
;;;; for VU1), little-endian, a quadword's x at its lowest address; MASK
;;;; is the size less one (addresses wrap).
;;;;
;;;; A VIF [VUUM] ch. 6 "VIF" decodes the VIF codes a DMA channel sends
;;;; into the VU's memories and registers (vif.lisp): its registers (STAT,
;;;; FBRST, ERR, MARK, CYCLE, MODE, NUM, MASK, CODE, ITOPS, BASE, OFST,
;;;; TOPS, ITOP, TOP, R0-R3, C0-C3) are indexed as their addresses / 16
;;;; (#x10003800 + 16 i for VIF0, #x10003C00 + 16 i for VIF1).

(in-package :isa.vu)

(defstruct (vu (:conc-name vu-))
  (id 0 :type (unsigned-byte 8))
  (vf (make-array 32 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (32)))
  (vi (make-array 16 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (16)))
  (acc 0 :type (unsigned-byte 128))
  (q 0 :type (unsigned-byte 32))
  (preg 0 :type (unsigned-byte 32))   ; P (EFU results); not VU-P, the type predicate
  (i 0 :type (unsigned-byte 32))
  (r #x3F800000 :type (unsigned-byte 32))
  (mac 0 :type (unsigned-byte 32))
  (status 0 :type (unsigned-byte 32))
  (clip 0 :type (unsigned-byte 32))
  (tpc 0 :type (unsigned-byte 32))
  (running 0 :type (unsigned-byte 8))
  ;; the next pair's address and the one after it (a branch's target, past its delay slot)
  (npc 0 :type (unsigned-byte 32))
  (nnpc 0 :type (unsigned-byte 32))
  (micro-base 0 :type (unsigned-byte 32))
  (micro-mask #xFFF :type (unsigned-byte 32))
  (data-base 0 :type (unsigned-byte 32))
  (data-mask #xFFF :type (unsigned-byte 32))
  (steps 0 :type (unsigned-byte 64))
  (programs 0 :type (unsigned-byte 64))
  ;; the latencies and stalls (micro.lisp's header), in cycles: the cycle the next pair issues at, unless it
  ;; waits; the cycle each VF lane's last FMAC result is readable at
  (cycle 0 :type (unsigned-byte 64))
  (vf-ready (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  ;; the latest of VF-READY (the last FMAC write's): a pair issuing at it or after reads every lane ready
  (vf-ready-max 0 :type (unsigned-byte 64))
  ;; the MAC, status and clip flags after each of the last 4 cycles (at the cycle's slot, mod 4), and those
  ;; of 4 cycles back, which FM*, FS* and FC* read
  (mac-hist (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (status-hist (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (clip-hist (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (mac-seen 0 :type (unsigned-byte 32)) (status-seen 0 :type (unsigned-byte 32)) (clip-seen 0 :type (unsigned-byte 32))
  ;; FDIV's result on its way to Q, and the cycle it lands at
  (q-next 0 :type (unsigned-byte 32)) (q-ready 0 :type (unsigned-byte 64)) (q-pending 0 :type (unsigned-byte 8))
  ;; the EFU's result on its way to P, and the cycle it lands at
  (p-next 0 :type (unsigned-byte 32)) (p-ready 0 :type (unsigned-byte 64)) (p-pending 0 :type (unsigned-byte 8))
  ;; the VI an integer op wrote, its value before, and the cycles a branch still reads that value
  (vi-bk-reg 0 :type (unsigned-byte 8)) (vi-bk-old 0 :type (unsigned-byte 32)) (vi-bk-left 0 :type (unsigned-byte 8))
  (stalls 0 :type (unsigned-byte 64))   ; the cycles pairs waited, all programs
  ;; the decode cache (micro.lisp's VU-STEP), one entry for each pair of micro memory (16 KiB at most): the
  ;; words it was decoded from (lower | upper << 32), the decoders' indices (bits 7-0 the upper's + 1, 15-8
  ;; the lower's + 1, bit 16 the entry filled, 31-24 on VU0 its own lower's + 1, DEFLOWER-MEM) and the pair's stalls word (micro.lisp's VU-PAIR-STALLS)
  (dc-words (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (2048)))
  (dc-ix (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2048)))
  (dc-stalls (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (2048)))
  (dc-misses 0 :type (unsigned-byte 64))   ; the pairs decoded: entries filled or changed
  ;; the recompiler's spill area (rec/vec.lisp): what an upper's plans hold past the scratch registers, dead at
  ;; the instruction's end; the interpreter never reads it
  (rec-spill (make-array 128 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (128))))

;;; registers (docs/norm.md, topic 1): vf r and ACC are 128-bit vectors, lanes x y z w from bit 0 (32 bits each)
;;; (vf0 reads 0 0 0 1.0: micro.lisp's VF); vi0 reads 0 and drops writes; MAC
;;; holds Z S U O for the lanes w z y x from bit 0 of each group of four,
;;; status the summary and its sticky copy, clip the last four CLIPs' six bits
(defregs vu
  (vf :count 32 :width 128)
  (vi :count 16 :width 16 :zero 0 :zero-reads 0 :role :gpr)
  (acc :width 128)
  (q :width 32) (p :width 32 :slot vu-preg) (i :width 32) (r :width 32)
  (mac :width 32 :fields ((z 0 4) (s 4 4) (u 8 4) (o 12 4)) :whole t)
  (status :width 32 :fields ((z 0) (s 1) (u 2) (o 3) (i 4) (d 5) (zs 6) (ss 7) (us 8) (os 9) (is 10) (ds 11)))
  (clip :width 32)
  ;; the branch rule's window (micro.lisp's SET-VIB): the VI an integer op wrote, its value before, the
  ;; cycles a branch still reads that value
  (vi-bk-reg :width 8) (vi-bk-old :width 32) (vi-bk-left :width 8)
  ;; FDIV's result on its way to Q, the cycle it lands at, and whether one is on its way
  (q-next :width 32) (q-ready :width 64) (q-pending :width 8)
  ;; the EFU's on its way to P, the same
  (p-next :width 32) (p-ready :width 64) (p-pending :width 8)
  ;; the cycle the next pair issues at; where data memory is in the guest's memory, and its size less 1
  (cycle :width 64) (data-base :width 32) (data-mask :width 32)
  ;; the MAC, status and clip flags a pair's lower reads (those of 4 cycles before: micro.lisp's VU-PAIR-ISSUE)
  (mac-seen :width 32) (status-seen :width 32) (clip-seen :width 32))

;; status keeps sticky copies of every FMAC's flags, so no write of it is ever dead by what follows. An hle build may
;; leave them out while no program in VU1's micro memory reads status (#4119)
(defweakening vu-status
  :what (:field vu status)
  :when :unless-read-by-program
  :checked-by :rec-vu1
  :page "The VU's status flags")

;;; control flow (topic 4): one delay slot; TPC is the pair executing, NPC
;;; the next, NNPC the one after; a relative target counts from the delay slot
(defcontrol vu :pc (vu-tpc cpu) :npc (vu-npc cpu) :nnpc (vu-nnpc cpu) :delay 1 :addr-width 32 :insn-bytes 8
  :rel-base :next)

;;; memory (topic 8): the data memory's words are little-endian in the core's memory
(defmem vu :order :le :addr-width 32)

(defun vu-reset (u)
  (declare (type vu u))
  (let ((a (vu-vf u))) (dotimes (i (length a)) (setf (aref a i) 0))) (let ((a (vu-vi u))) (dotimes (i (length a)) (setf (aref a i) 0))) (setf (vu-acc u) 0)
  (setf (vu-q u) 0 (vu-i u) 0 (vu-r u) #x3F800000 (vu-mac u) 0 (vu-status u) 0 (vu-clip u) 0
        (vu-tpc u) 0 (vu-running u) 0 (vu-q-pending u) 0 (vu-p-pending u) 0 (vu-vi-bk-left u) 0)
  nil)

(defstruct (vif (:conc-name vif-))
  (id 0 :type (unsigned-byte 8))
  (regs (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (cmd 0 :type (unsigned-byte 32))          ; the code whose data are being received
  (left 0 :type (unsigned-byte 32))         ; its data words still to come
  (pos 0 :type (unsigned-byte 32))          ; data words received
  (addr 0 :type (unsigned-byte 32))         ; MPG: the next byte of micro memory
  (qacc (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))  ; DIRECT: a quadword being assembled
  (buf (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1024)))  ; UNPACK's data
  (stall 0 :type (unsigned-byte 8))         ; 1: stalled after a code with the interrupt bit, until FBRST's STC
  (held (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))  ; the words that came while stalled, in order
  (nheld 0 :type (unsigned-byte 32))
  (lost 0 :type (unsigned-byte 32))         ; words that came while stalled with HELD full
  (codes 0 :type (unsigned-byte 64))
  (unpacks 0 :type (unsigned-byte 64))
  (unknown 0 :type (unsigned-byte 32)))

(defun vif-reset (v)
  (declare (type vif v))
  (let ((a (vif-regs v))) (dotimes (i (length a)) (setf (aref a i) 0)))
  (setf (vif-left v) 0 (vif-pos v) 0 (vif-cmd v) 0 (vif-stall v) 0 (vif-nheld v) 0)
  nil)
