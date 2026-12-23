;;;; cpu.lisp - the ARM9's CP15, the DS's events run by the board's loop, its summary and --watch.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The ARM9 (src/isa/a32, the model arm946e), its exceptions and the run
;;;; loop are src/sys/gbads/cpu.lisp's: the vectors are at FFFF0000h with
;;;; CP15's control bit 13, as the DS's ARM9 runs, and a pc from FFFF0000h on
;;;; is the BIOS's (base.lisp). CP15's wait for an interrupt (c7,c0,4 and
;;;; c7,c8,2) and the BIOS's Halt stop the ARM9 until IE AND IF is not zero,
;;;; whatever IME says.
;;;;
;;;; CP15 is the model's (src/isa/a32/cp15.lisp); its hook ARM-CP15-WRITTEN,
;;;; defined again here, keeps the bus's copies of the control register and the
;;;; TCMs' regions (bus.lisp), the vector base, and halts the ARM9 at a wait for
;;;; an interrupt. The protection unit's regions are kept, not checked. This
;;;; file also runs the DS's events (sched.lisp's slots), says the run's
;;;; counts, and says the ARM9's writes --watch asks for.

(in-package :sys.nds)

;;; ---- CP15 ------------------------------------------------------------------------------------------------
;;; The arm946e model's (src/isa/a32/cp15.lisp): the bus reads the control register and the TCMs' regions
;;; from the copies here (bus.lisp), which its hook keeps, as each MCR writes them.

(defun cp15-sync ()
  "the bus's copies of CP15's control register and TCM regions, and the vector base, from the CPU's; a change of
   the TCMs (on or off, a region) changes what an address fetches: the recompiler's blocks dropped"
  (let ((r (arm-cp15 *cpu*)))
    (build-case (:interp nil)
                (t (unless (and (= (logand (logxor *cp15-control* (aref r +cp15-control+)) #x50000) 0)
                                (= *cp15-dtcm* (aref r +cp15-dtcm+)) (= *cp15-itcm* (aref r +cp15-itcm+)))
                     (code-all-changed))))
    (setq *cp15-control* (aref r +cp15-control+) *cp15-dtcm* (aref r +cp15-dtcm+) *cp15-itcm* (aref r +cp15-itcm+)))
  (setf (arm-vbase *cpu*) (if (logbitp 13 *cp15-control*) +bios-base+ 0))
  nil)

(defun arm-cp15-written (cpu key value)
  "the CPU model's hook: a CP15 register written, or a wait for interrupt (#x0704, #x0782), which halts the
   ARM9 until IE AND IF is not zero, whatever IME says (the machine's halt, not the model's)"
  (declare (type arm cpu) (type (unsigned-byte 16) key) (type (unsigned-byte 32) value) (ignore value))
  (if (or (= key #x0704) (= key #x0782))
      (setf (arm-halted cpu) 0 *halted* 1)
      (cp15-sync))
  nil)

;;; ---- the events, the summary, --watch -------------------------------------------------------------------

(defun board-event (slot at)
  "the event of SLOT, due at cycle AT, run"
  (declare (type u8 slot) (type u64 at))
  (case slot
    (0 (lcd-event))
    ((1 2 3 4) (timer-event (- slot 1) at))
    (5 (arm7-tick))
    (6 (arm7-alarm))
    (7 (ipc-event))
    (12 (rtc-event))
    (13 (wifi-event))
    (t (timer-event (- slot 4) at)))         ; 8-11: the ARM7's timers, 4-7
  nil)

(defun board-say-summary ()
  (save-files-last (saves-flush))
  (bios-say-summary)
  (when (= *arm7-lle* 1)
    (say 0 "run: ARM7 instructions " (udec *arm7-insns*) ", its registers not described " (udec *io7-unknown*)
         ", pc " (hex (arm-pc *arm7*) 8) ", halted " (udec *arm7-halted*) ", DMA units " (udec *dma7-units*)))
  (arm7-say-summary)
  (gpu-say-summary)
  (bands-say)
  (say 0 "run: ARM9 instructions " (udec *insns*) ", frames " (udec *frames*) ", bus cycles " (udec *cycles*)
       ", SWIs " (udec *swi-count*) ", IRQs " (udec *irq-count*) ", pc " (hex (arm-pc *cpu*) 8))
  (say 1 "run: IPC words sent " (udec *ipc-sent*) ", answered " (udec *ipc-replied*) ", unanswered "
       (udec *arm7-unanswered*) "; card commands " (udec *card-commands*) "; DMA units " (udec *dma-units*)
       "; unknown registers " (udec *io-unknown*))
  (say 1 "run: IME " (hex *ime* 1) ", IE " (hex *ie* 8) ", IF " (hex *if* 8) ", halted " (udec *halted*)
       ", cpsr " (hex (arm-cpsr *cpu*) 8) ", lr " (hex (gr 14) 8))
  nil)

(defun watch-say (width a v)
  "--watch: a write of the ARM9 to the word watched, with its pc and lr"
  (declare (type u8 width) (type u32 a v))
  (say 0 "watch: " (udec width) " bits " (hex v 8) " at " (hex a 8) ", frame " (udec *frames*) ", pc "
       (hex (arm-pc *cpu*) 8) ", lr " (hex (aref (arm-r *cpu*) 14) 8))
  nil)
