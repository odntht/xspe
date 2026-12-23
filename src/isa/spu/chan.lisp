;;;; chan.lisp - SPU channels: rdch, wrch, rchcnt and the channel logic.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every channel has a count (rchcnt). A read from a channel whose count
;;;; is 0, or a write to one whose count is 0, blocks: the SPU stalls with
;;;; +spu-waiting+ set, wait-ch naming the channel and npc = pc, so the
;;;; instruction runs again when SPU-RUN resumes it (it resumes by itself once
;;;; the channel's count is nonzero, e.g. after the PPU side wrote the inbound
;;;; mailbox). Channels not modelled have count 1, read 0 and ignore writes.
;;;;
;;;; The decrementer (SPU_WrDec, SPU_RdDec) counts down by the time base
;;;; (spu-timebase) from the value last written; when it passes 0 the
;;;; event SPU_EVENT_TM becomes pending, and again every 2^32 ticks. The
;;;; underflow is looked for when the events are read and TM is in the mask
;;;; (spu-events), when the decrementer is written and when TM is
;;;; acknowledged. Acknowledging TM while the mask leaves it out stops the
;;;; decrementer at its value until it is written again. RPCS3's
;;;; SPUThread.cpp [RPCS3] (facts only).

(in-package :isa.spu)

;;; ---- the channels, as facts -------------------------------------------------------------------------
;;;
;;; [CBEARCH] 1.02, Table 9-2 (p. 114, 115), and each channel's own page, the row's last number. A row is
;;; (NAME NUMBER ACCESS PAGE . facts); +NAME+ is its number. ACCESS :read or :write never waits, and its count is always
;;; 1; :read-blocks and :write-blocks wait while the count is 0 (p. 113). The facts:
;;;   :counts    what the count of one that blocks says
;;;   :most      its highest count, where the architecture gives one
;;;   :carries   what a command (mfc.lisp) or a wait takes there. A command's own are invalid once it is queued and are
;;;              written again for the next, in any order, the command last (9.2, p. 125)
;;;   :else      the value of one that is not written for a command (p. 125, note 1)
;;;   :kept      it stays as written until it is written again (SRR0 does not: an interrupt writes it, too)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *spu-channels* nil "DEFINE-SPU-CHANNELS's rows")
  (defun spu-channel (name)
    "the row of the channel NAME"
    (or (find (symbol-name name) *spu-channels* :key (lambda (r) (symbol-name (first r))) :test #'string=)
        (error "the SPU has no channel ~A" name)))
  (defun spu-channel-for (what)
    "the row of the channel that carries WHAT"
    (or (find what *spu-channels* :key (lambda (r) (getf (cddddr r) :carries)))
        (error "no channel of the SPU carries ~S" what))))

(defmacro define-spu-channels (&rest rows)
  `(progn (eval-when (:compile-toplevel :load-toplevel :execute) (setq *spu-channels* ',rows))
          ,@(loop for (name number) in rows collect `(defconstant ,(intern (format nil "+~A+" name)) ,number))))

(define-spu-channels
  (spu-rdeventstat       0 :read-blocks  153 :counts (:event :pending) :most 1)
  (spu-wreventmask       1 :write        157 :kept t)
  (spu-wreventack        2 :write        161)
  (spu-rdsignotify1      3 :read-blocks  143 :counts (:signal :unread) :most 1)
  (spu-rdsignotify2      4 :read-blocks  144 :counts (:signal :unread) :most 1)
  (spu-wrdec             7 :write        145)
  (spu-rddec             8 :read         146)
  (mfc-wrmssyncreq       9 :write-blocks 149 :counts (:request :free) :most 1)
  (spu-rdeventmask      11 :read         159)
  (mfc-rdtagmask        12 :read         131)
  (spu-rdmachstat       13 :read         147)
  (spu-wrsrr0           14 :write        148)
  (spu-rdsrr0           15 :read         148)
  (mfc-lsa              16 :write        121 :carries :local)
  (mfc-eah              17 :write        124 :carries :main-high :else 0)
  (mfc-eal              18 :write        122 :carries :main)
  (mfc-size             19 :write        120 :carries :bytes)
  (mfc-tagid            20 :write        119 :carries :tag)
  (mfc-cmd              21 :write-blocks 117 :carries :command :counts (:command :free))
  (mfc-wrtagmask        22 :write        129 :carries :tags :kept t)
  (mfc-wrtagupdate      23 :write-blocks 132 :carries :tags-when :counts (:request :free) :most 1)
  (mfc-rdtagstat        24 :read-blocks  133 :counts (:tags :known) :most 1)
  (mfc-rdliststallstat  25 :read-blocks  135 :counts (:list :stalled) :most 1)
  (mfc-wrliststallack   26 :write        136)
  (mfc-rdatomicstat     27 :read-blocks  137 :counts (:atomic :known) :most 1)
  (spu-wroutmbox        28 :write-blocks 139 :counts (:mailbox :free))
  (spu-rdinmbox         29 :read-blocks  141 :counts (:mailbox :unread))
  (spu-wroutintrmbox    30 :write-blocks 140 :counts (:mailbox :free)))

;; SPU_RdEventStat's decrementer bit (the other bits: mfc.lisp)
(defconstant +spu-event-tm+ #x20)

;; The time base the decrementer counts by. An SPU alone has no clock: this
;; is the count of the instructions it ran, so that a run reads the same
;; values every time (in recompiled code the count moves at a block's end:
;; an instruction reads the time of its block's start). A system defines it
;; again from its own clock (src/sys/ps3/lv2/spu.lisp).
(declaim (notinline spu-timebase))
(defun spu-timebase (cpu)
  (declare (type spu cpu))
  (spu-insn-count cpu))

(defun spu-dec-collect (cpu)
  "the decrementer passed 0 since it was last looked at: SPU_EVENT_TM is
   pending, and its next underflow is 2^32 ticks after that one"
  (declare (type spu cpu))
  (when (= (spu-dec-frozen cpu) 0)
    ;; the count as 64 bits: its high half is not 0 once it went below 0,
    ;; and is 2^32 less the number of times it did
    (let ((high (ash (wrap 64 (- (spu-dec cpu) (wrap 64 (- (spu-timebase cpu) (spu-dec-tb cpu))))) -32)))
      (declare (type (unsigned-byte 32) high))
      (when (/= high 0)
        (setf (spu-event-stat cpu) (logior (spu-event-stat cpu) +spu-event-tm+)
              (spu-dec-tb cpu) (wrap 64 (- (spu-dec-tb cpu) (ash high 32)))))))
  nil)

(defun spu-dec-value (cpu)
  "what SPU_RdDec reads"
  (declare (type spu cpu))
  (if (= (spu-dec-frozen cpu) 0)
      (wrap 32 (- (spu-dec cpu) (wrap 64 (- (spu-timebase cpu) (spu-dec-tb cpu)))))
      (spu-dec cpu)))

(defun spu-events (cpu)
  "the pending events that the mask lets through (what SPU_RdEventStat
   reads), the decrementer's underflow looked for first when TM is one"
  (declare (type spu cpu))
  (when (logtest (spu-event-mask cpu) +spu-event-tm+) (spu-dec-collect cpu))
  (logand (spu-event-stat cpu) (spu-event-mask cpu)))

(defun spu-tag-stat-ready (cpu)
  "a pending tag status update request is satisfied"
  (let* ((mask (spu-mfc-tag-mask cpu))
         (done (logand mask (lognot (spu-mfc-tag-busy cpu)))))
    (and (= (spu-mfc-tag-req cpu) 1)
         (case (spu-mfc-tag-update cpu)
           (1 (or (/= done 0) (= mask 0)))       ; any
           (2 (= done mask))                     ; all
           (t t)))))                             ; immediate

(defun spu-chcnt (cpu ch)
  "the count of channel CH"
  (declare (type spu cpu) (type (unsigned-byte 7) ch))
  (cond ((= ch +spu-rdeventstat+) (b2i (/= (spu-events cpu) 0)))
        ((= ch +spu-rdsignotify1+) (spu-sig1-count cpu))
        ((= ch +spu-rdsignotify2+) (spu-sig2-count cpu))
        ((= ch +mfc-cmd+) (- 16 (spu-mfc-qcount cpu)))
        ((= ch +mfc-rdtagstat+) (b2i (spu-tag-stat-ready cpu)))
        ((= ch +mfc-rdliststallstat+) (b2i (/= (spu-mfc-stall-stat cpu) 0)))
        ((= ch +mfc-rdatomicstat+) (spu-mfc-atomic-count cpu))
        ((= ch +spu-wroutmbox+) (- 1 (spu-out-mbox-count cpu)))
        ((= ch +spu-rdinmbox+) (spu-in-mbox-count cpu))
        ((= ch +spu-wroutintrmbox+) (- 1 (spu-out-intr-mbox-count cpu)))
        (t 1)))

(defun spu-rdch (cpu ch)
  "read channel CH (its count is nonzero)"
  (declare (type spu cpu) (type (unsigned-byte 7) ch))
  (cond ((= ch +spu-rdeventstat+) (spu-events cpu))
        ((= ch +spu-rdsignotify1+)
         (prog1 (spu-sig1 cpu) (setf (spu-sig1 cpu) 0 (spu-sig1-count cpu) 0)))
        ((= ch +spu-rdsignotify2+)
         (prog1 (spu-sig2 cpu) (setf (spu-sig2 cpu) 0 (spu-sig2-count cpu) 0)))
        ((= ch +spu-rddec+) (spu-dec-value cpu))
        ((= ch +spu-rdeventmask+) (spu-event-mask cpu))
        ((= ch +spu-rdmachstat+) (spu-ie cpu))     ; bit 0: interrupts enabled
        ((= ch +mfc-rdtagmask+) (spu-mfc-tag-mask cpu))
        ((= ch +spu-rdsrr0+) (spu-srr0 cpu))
        ((= ch +mfc-rdtagstat+)
         ;; what a finished GET read comes before what follows; no PUT is ordered by it (mfc.lisp)
         (order-accesses :ll :ls)
         (setf (spu-mfc-tag-req cpu) 0)
         (logand (spu-mfc-tag-mask cpu) (lognot (spu-mfc-tag-busy cpu))))
        ((= ch +mfc-rdliststallstat+)
         (prog1 (spu-mfc-stall-stat cpu) (setf (spu-mfc-stall-stat cpu) 0)))
        ((= ch +mfc-rdatomicstat+)
         (setf (spu-mfc-atomic-count cpu) 0)
         (spu-mfc-atomic-stat cpu))
        ((= ch +spu-rdinmbox+)
         (let ((v (aref (spu-in-mbox cpu) 0)) (box (spu-in-mbox cpu)))
           (setf (aref box 0) (aref box 1) (aref box 1) (aref box 2) (aref box 2) (aref box 3)
                 (aref box 3) 0
                 (spu-in-mbox-count cpu) (1- (spu-in-mbox-count cpu)))
           v))
        (t 0)))

(defun spu-stall (cpu ch)
  "block on channel CH: the instruction is retried when the SPU resumes"
  (declare (type spu cpu) (type (unsigned-byte 7) ch))
  (setf (spu-npc cpu) (spu-pc cpu)
        (spu-wait-ch cpu) ch
        (spu-status cpu) (logior (logandc2 (spu-status cpu) +spu-running+) +spu-waiting+))
  nil)

;; Only the command queue and the two outbound mailboxes can block
;; a valid write [SPUISA]. Test their counts in the selected arm.
(defmacro when-writable (cpu ch &body body)
  `(if (= (spu-chcnt ,cpu ,ch) 0)
       (spu-stall ,cpu ,ch)
       (progn ,@body)))

(defun spu-wrch (cpu ch v)
  "write V to channel CH or stall until it has space"
  (declare (type spu cpu) (type (unsigned-byte 7) ch) (type (unsigned-byte 32) v))
  (cond ((= ch +spu-wreventmask+) (setf (spu-event-mask cpu) v))
        ((= ch +spu-wreventack+)
         ;; an underflow up to now is one of the events acknowledged
         (when (logtest (logior v (spu-event-mask cpu)) +spu-event-tm+) (spu-dec-collect cpu))
         (setf (spu-event-stat cpu) (logand (spu-event-stat cpu) (lognot v)))
         (when (and (logtest v +spu-event-tm+) (not (logtest (spu-event-mask cpu) +spu-event-tm+))
                    (= (spu-dec-frozen cpu) 0))
           (setf (spu-dec cpu) (spu-dec-value cpu) (spu-dec-frozen cpu) 1)))
        ((= ch +spu-wrdec+)
         (spu-dec-collect cpu)          ; an underflow of the old count is not lost
         (setf (spu-dec cpu) v (spu-dec-tb cpu) (spu-timebase cpu) (spu-dec-frozen cpu) 0))
        ((= ch +spu-wrsrr0+) (setf (spu-srr0 cpu) (logand v +spu-bmask+)))
        ((= ch +mfc-lsa+) (setf (spu-mfc-lsa cpu) v))
        ((= ch +mfc-eah+) (setf (spu-mfc-eah cpu) v))
        ((= ch +mfc-eal+) (setf (spu-mfc-eal cpu) v))
        ((= ch +mfc-size+) (setf (spu-mfc-size cpu) (bit-field v 0 16)))
        ((= ch +mfc-tagid+) (setf (spu-mfc-tag cpu) (bit-field v 0 5)))
        ((= ch +mfc-cmd+)
         ;; a command the system wants made again later stalls before it is queued: nothing of it happened
         (if (mfc-later-p cpu v)
             (spu-stall cpu ch)
             (when-writable cpu +mfc-cmd+
               (mfc-enqueue cpu v) (mfc-drain cpu)
               (when (/= (spu-ie cpu) 0) (setf (spu-chain-leave cpu) 1)))))
        ((= ch +mfc-wrtagmask+) (setf (spu-mfc-tag-mask cpu) v))
        ((= ch +mfc-wrtagupdate+) (setf (spu-mfc-tag-update cpu) (bit-field v 0 2) (spu-mfc-tag-req cpu) 1))
        ((= ch +mfc-wrliststallack+)
         (mfc-stall-ack cpu (bit-field v 0 5))
         (when (/= (spu-ie cpu) 0) (setf (spu-chain-leave cpu) 1)))
        ((= ch +spu-wroutmbox+)
         (when-writable cpu +spu-wroutmbox+
           (setf (spu-out-mbox cpu) v (spu-out-mbox-count cpu) 1)))
        ((= ch +spu-wroutintrmbox+)
         (when-writable cpu +spu-wroutintrmbox+
           (setf (spu-out-intr-mbox cpu) v (spu-out-intr-mbox-count cpu) 1)))
        ;; Preserve count and stall effects for writes to read channels.
        (t (when-writable cpu ch nil)))
  nil)

;;; Declared call effects for SPU channel instructions ([SPUISA] section 10,
;;; [CBEPH]). Every side effect (memory/LS accesses and write-hook, channel
;;; state slots, stall/halt blocking, registers, flags) is declared explicitly
;;; so static analysis and the recompiler derive lowering cleanly.

(defcall spu-chan-count (cpu spu) ((ch u7)) u32
  (:memory nil
   :channels (:read (event-stat event-mask dec dec-tb dec-frozen insn-count
                     sig1-count sig2-count mfc-qcount mfc-tag-mask mfc-tag-busy
                     mfc-tag-req mfc-tag-update mfc-stall-stat mfc-atomic-count
                     in-mbox-count out-mbox-count out-intr-mbox-count)
              :write (event-stat dec dec-tb))
   :blocking nil
   :registers nil
   :flags nil
   :end-block t
   :doc "Read SPU channel count for CH [SPUISA].")
  (spu-chcnt cpu ch))

(defcall spu-chan-read (cpu spu) ((ch u7)) u32
  (:memory nil
   :channels (:read (event-stat event-mask dec dec-tb dec-frozen insn-count ie srr0
                     sig1 sig1-count sig2 sig2-count mfc-tag-mask mfc-tag-busy
                     mfc-tag-req mfc-tag-update mfc-stall-stat mfc-atomic-stat
                     mfc-atomic-count in-mbox in-mbox-count pc)
              :write (sig1 sig1-count sig2 sig2-count mfc-tag-req mfc-stall-stat
                      mfc-atomic-count in-mbox in-mbox-count event-stat dec dec-tb))
   :blocking (:stall t :halt nil :yield nil :slots (npc wait-ch status)
              :exit-mask (status +spu-waiting+))
   :registers nil
   :flags nil
   :end-block t
   :doc "Read SPU channel CH; stalls when count is zero [SPUISA].")
  (if (= (spu-chcnt cpu ch) 0)
      (progn (spu-stall cpu ch) 0)
      (spu-rdch cpu ch)))

(defcall spu-chan-write (cpu spu) ((ch u7) (val u32)) nil
  (:memory (:read (:mem 18) :write (:mem 18) :space-hook t)
   :channels (:read (event-mask event-stat dec dec-tb dec-frozen insn-count
                     mfc-lsa mfc-eah mfc-eal mfc-size mfc-tag mfc-tag-mask
                     mfc-tag-update mfc-tag-req mfc-tag-busy mfc-stall-stat
                     mfc-atomic-stat mfc-atomic-count mfc-error mfc-qcmd mfc-qtag
                     mfc-qsize mfc-qlsa mfc-qea mfc-qcount llr-ea llr-valid llr-monitor
                     llr-data out-mbox-count out-intr-mbox-count pc
                     code-pages written-pages wanted-pages)
              :write (event-mask event-stat dec dec-tb dec-frozen srr0
                      mfc-lsa mfc-eah mfc-eal mfc-size mfc-tag mfc-tag-mask
                      mfc-tag-update mfc-tag-req mfc-tag-busy mfc-stall-stat
                      mfc-atomic-stat mfc-atomic-count mfc-error mfc-fail-lsa
                      mfc-fail-ea mfc-fail-size mfc-fail-why
                      mfc-qcmd mfc-qtag mfc-qsize mfc-qlsa mfc-qea mfc-qcount
                      llr-ea llr-valid llr-monitor llr-data out-mbox out-mbox-count
                      out-intr-mbox out-intr-mbox-count written-pages chain-leave))
   :blocking (:stall t :halt t :yield nil :slots (npc wait-ch status mfc-error)
              :exit-mask (status (logior +spu-waiting+ +spu-halted+)))
   :registers nil
   :flags nil
   :end-block t
   :doc "Write VAL to SPU channel CH; stalls when count is zero, halts on MFC error [SPUISA].")
  (spu-wrch cpu ch val))

;; The pending events the mask lets through, as ctl.lisp's bisled reads them: a call into the machine, since
;; looking for the decrementer's underflow (SPU-EVENTS) reads the time base and may record SPU_EVENT_TM.
;; Its declaration is everything the call does to the state: no memory, no register, no stall
(defcall spu-event-pending (cpu spu) () u32
  (:memory nil
   :channels (:read (event-stat event-mask dec dec-tb dec-frozen insn-count)
              :write (event-stat dec-tb))
   :blocking nil
   :registers nil
   :flags nil
   :end-block t
   :doc "The pending SPU events the event mask lets through (SPU_RdEventStat's value) [SPUISA].")
  (spu-events cpu))

;; the channel number sits in the ra field [SPUISA]
(defspu rdch :rr #x00d (rt (ch ra))
  (let ((v (spu-chan-read cpu ra)))
    (unless (logtest (spu-status cpu) +spu-waiting+)
      (set-reg gpr rt (pref32 v)))))
(defspu wrch :rr #x10d ((ch ra) rt)
  (spu-chan-write cpu ra (slot32 rt)))
(defspu rchcnt :rr #x00f (rt (ch ra))
  (set-reg gpr rt (pref32 (spu-chan-count cpu ra))))

;;; ---- the other side: what the PPU (or HLE) does through the problem state -----

(defun spu-write-in-mbox (cpu v)
  "push V into the inbound mailbox; T if there was room"
  (declare (type spu cpu) (type (unsigned-byte 32) v))
  (let ((n (spu-in-mbox-count cpu)))
    (when (< n 4)
      (setf (aref (spu-in-mbox cpu) n) v
            (spu-in-mbox-count cpu) (1+ n)
            (spu-event-stat cpu) (logior (spu-event-stat cpu) +spu-event-mb+))
      t)))

(defun spu-read-out-mbox (cpu)
  "pop the outbound mailbox (its count must be 1)"
  (declare (type spu cpu))
  (setf (spu-out-mbox-count cpu) 0
        (spu-event-stat cpu) (logior (spu-event-stat cpu) +spu-event-le+))
  (spu-out-mbox cpu))

(defun spu-write-signal (cpu which v)
  "signal notification register WHICH (1 or 2), overwrite mode"
  (declare (type spu cpu) (type (unsigned-byte 2) which) (type (unsigned-byte 32) v))
  (if (= which 1)
      (setf (spu-sig1 cpu) v (spu-sig1-count cpu) 1
            (spu-event-stat cpu) (logior (spu-event-stat cpu) +spu-event-s1+))
      (setf (spu-sig2 cpu) v (spu-sig2-count cpu) 1
            (spu-event-stat cpu) (logior (spu-event-stat cpu) +spu-event-s2+)))
  nil)

(defun spu-or-signal (cpu which v)
  "signal notification register WHICH (1 or 2) in OR mode: V or'd into what it holds unread"
  (declare (type spu cpu) (type (unsigned-byte 2) which) (type (unsigned-byte 32) v))
  (spu-write-signal cpu which (logior v (if (= which 1) (spu-sig1 cpu) (spu-sig2 cpu)))))
