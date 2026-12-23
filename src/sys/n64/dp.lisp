;;;; dp.lisp - the RDP's command registers (DPC); its span registers (DPS) passed on; a command list handed to the RDP.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/rdp/rdp.c, its register interface ([N64BREW]
;;;; "Reality Display Processor/Interface"). At 0410_0000h:
;;;;
;;;;   00h DPC_START     the list's start (sets START_VALID; while that is
;;;;                     set a second write is ignored)
;;;;   04h DPC_END       the list's end; writing it starts the RDP: CURRENT
;;;;                     goes to START if START_VALID was set
;;;;   08h DPC_CURRENT   where the RDP reads
;;;;   0Ch DPC_STATUS    read: XBUS (0), FREEZE (1), FLUSH (2), START_GCLK
;;;;                     (3), TMEM busy (4), PIPE_BUSY (5), CMD busy (6),
;;;;                     CBUF_READY (7), DMA busy (8), END_VALID (9),
;;;;                     START_VALID (10); written: clear/set bits for XBUS,
;;;;                     FREEZE, FLUSH, and clears of TMEM, PIPEBUSY,
;;;;                     BUFBUSY and the clock
;;;;   10h DPC_CLOCK     the RCP's clock (2/3 of PClock) in 24 bits, from
;;;;                     its last clear
;;;;   14h DPC_BUFBUSY, 18h DPC_PIPEBUSY, 1Ch DPC_TMEM
;;;;
;;;; The RDP (src/isa/rdp, the contract in README.md) reads the list from
;;;; RDRAM, or from DMEM with XBUS, as soon as END is written (not while
;;;; FREEZE is set; unfreezing resumes), and runs it to the end: it always
;;;; looks idle. CURRENT only moves forward: an END below it (Ocarina of
;;;; Time writes 0) leaves the RDP nothing to do. Writing END starts the
;;;; pipeline's clock: PIPE_BUSY and START_GCLK stay set until a SYNC_FULL,
;;;; which also raises the DP interrupt (RDP-SYNC-FULL).
;;;;
;;;; The span registers at 0420_0000h (DPS_TBIST, TEST_MODE, BUFTEST_ADDR,
;;;; BUFTEST_DATA: the rasterizer's own buffer, for test programs) go to the
;;;; RDP (rdp-span-read, rdp-span-write), which does not describe them: it
;;;; refuses them, reads 0, and counts and names the gap ('rdp: ...').
;;;;
;;;; The graphics HLE's check (the n64-gfx-check switch, src/sys/n64/gfx):
;;;; while *DP-CAPTURE* is 1 or 2, a list goes to the capture buffer of
;;;; that number instead of the RDP (DP-CAPTURE, which also moves CURRENT
;;;; to END: the RDP looks done with it).
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defconstant dpc-xbus #x1)
(defconstant dpc-freeze #x2)
(defconstant dpc-flush #x4)
(defconstant dpc-start-gclk #x8)
(defconstant dpc-pipe-busy #x20)
(defconstant dpc-cbuf-ready #x80)
(defconstant dpc-start-valid #x400)

;; the CPU has them at 0410_0000h, the RSP by number (MFC0, MTC0 of 8 to 15)
(defdevice dpc :size #x20)
(defdevreg dpc start #x00 :access :ro
  :write ((when (= 0 (devfield dpc status start-valid)) (setf (devreg dpc start) (logand v #x00FFFFF8)))
          (set-devfield dpc status start-valid 1)))
(defdevreg dpc end #x04 :keep #x00FFFFF8
  :write ((when (= 1 (devfield dpc status start-valid))
            (setf (devreg dpc current) (devreg dpc start))
            (set-devfield dpc status start-valid 0))
          (setf (devreg dpc status) (logior (devreg dpc status) dpc-pipe-busy dpc-start-gclk))
          (dp-process)))
(defdevreg dpc current #x08 :access :ro)
(defdevreg dpc status #x0C :reset dpc-cbuf-ready
  :fields ((xbus 0 1 :clear-set 0) (freeze 1 1 :clear-set 2) (flush 2 1 :clear-set 4) (start-gclk 3 1 :ro) (tmem-busy 4 1 :ro)
           (pipe-busy 5 1 :ro) (command-busy 6 1 :ro) (cbuf-ready 7 1 :ro) (dma-busy 8 1 :ro) (end-valid 9 1 :ro) (start-valid 10 1 :ro)
           (clear-tmem 6 1 :act ((setf (devreg dpc tmem) 0))) (clear-pipebusy 7 1 :act ((setf (devreg dpc pipebusy) 0)))
           (clear-bufbusy 8 1 :act ((setf (devreg dpc bufbusy) 0))) (clear-clock 9 1 :act ((setq *dpc-clock-zero* (rcp-cycles)))))
  :write ((when (logbitp 2 v) (dp-process))))                    ; unfreezing resumes a list
(defdevreg dpc clock #x10 :access :ro :read (logand (- (rcp-cycles) *dpc-clock-zero*) #xFFFFFF) :moves t)
(defdevreg dpc bufbusy #x14 :access :ro)
(defdevreg dpc pipebusy #x18 :access :ro)
(defdevreg dpc tmem #x1C :access :ro)
(define-device-access dpc)

(declaim (type u64 *dpc-clock-zero*))
(defparameter *dpc-clock-zero* 0)

(defun dp-reset ()
  (dpc-registers-reset)
  (setq *dpc-clock-zero* 0)
  nil)

;; the RDP's SYNC_FULL (src/isa/rdp declares it notinline; this is the machine's)
(defun rdp-sync-full ()
  "everything drawn: the pipeline idle, the DP interrupt"
  (setq *dpc-status* (logand *dpc-status* (lognot (logior dpc-pipe-busy dpc-start-gclk))))
  (mi-raise +mi-dp+))

;; The lists recorded for a replay (--rdp-record FILE, --rdp-frames A-B, the unix
;; resolute; tests/sys/n64/rdpreplay.lisp): (host-n64-rdp-recorded FRAME) is 1 for a frame
;; recorded; (host-n64-rdp-record KIND A B), KIND 1 RDRAM's word at A is B; 2 the hidden bytes
;; of 16-bit words A..A+3 are B; 3 a list from A to B ran (B's bit 31: from DMEM); 4 DMEM's
;; word at A is B; 5 frame A ended. What changed since the last list is found against a copy at +DP-SHADOW+
;; (RDRAM's words, then their hidden bytes), touched only while recording.
(defhost host-n64-rdp-recorded ((frame u32)) u32 0)
(defhost host-n64-rdp-record ((kind u32) (a u32) (b u32)) nil nil)
(defconstant +dp-shadow+ #x30000000)
(declaim (type u32 *dp-record-frame*))
(defparameter *dp-record-frame* #xFFFFFFFF)

(defun dp-record-changes (out)
  "RDRAM's words and hidden bytes that differ from the copy: the copy updated, each recorded
   when OUT is 1"
  (declare (type u8 out))
  (let ((size (rdp-rdram-size *rdp*)))
    (declare (type u32 size))
    (loop for a of-type u32 from 0 below size by 4 do
      (let ((w (mem-read 32 a)))
        (unless (= w (mem-read 32 (+ +dp-shadow+ a)))
          (mem-write 32 (+ +dp-shadow+ a) w)
          (when (= out 1) (host-n64-rdp-record 1 a w)))))
    (loop for i of-type u32 from 0 below (ash size -1) by 4 do
      (let ((w (mem-read 32 (+ +rdp-hidden-base+ i))))
        (unless (= w (mem-read 32 (+ +dp-shadow+ size i)))
          (mem-write 32 (+ +dp-shadow+ size i) w)
          (when (= out 1) (host-n64-rdp-record 2 i w))))))
  nil)

;; the check's capture (src/sys/n64/gfx/check.lisp defines DP-CAPTURE again)
(declaim (type u8 *dp-capture*))
(defparameter *dp-capture* 0)
(declaim (notinline dp-capture))
(defun dp-capture () nil)

(defun dp-process ()
  "the list from CURRENT to END to the RDP, unless frozen"
  (when (and (= (logand *dpc-status* dpc-freeze) 0) (< *dpc-current* *dpc-end*))
    (if (build-case (:n64-gfx-check (/= *dp-capture* 0)) (t nil))
        (dp-capture)
        (let ((xbus (logand *dpc-status* dpc-xbus)) (rec (host-n64-rdp-recorded *frames*)))
          (declare (type u32 xbus rec))
          (when (= rec 1)
            (unless (= *dp-record-frame* *frames*)
              (unless (= *dp-record-frame* #xFFFFFFFF) (host-n64-rdp-record 5 *dp-record-frame* 0))
              (setq *dp-record-frame* *frames*))
            (dp-record-changes 1)
            (when (= xbus 1)
              (loop for a of-type u32 from (logand *dpc-current* #xFF8) below #x1000 by 4 do
                (host-n64-rdp-record 4 a (mem-read 32 (+ #x04000000 a)))))
            (host-n64-rdp-record 3 *dpc-current* (logior *dpc-end* (ash xbus 31))))
          (setq *dpc-current* (rdp-process *rdp* *dpc-current* *dpc-end* xbus))
          ;; what the RDP wrote is the replay's own
          (when (= rec 1) (dp-record-changes 0)))))
  nil)

;; on the RSP's thread (rspthr.lisp) the time is its window's start, not the CPU's
(defun rcp-cycles () (floor (* (if (rsp-side-p) *rsp-from* *now*) 2) 3))

(defun dp-span-read (p)
  "a span register: the RDP's (refused there, a named gap)"
  (declare (type u32 p))
  (rdp-span-read *rdp* (logand (ash p -2) 3)))

(defun dp-span-write (p v)
  (declare (type u32 p v))
  (rdp-span-write *rdp* (logand (ash p -2) 3) v)
  nil)
