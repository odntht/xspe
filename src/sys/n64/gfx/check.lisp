;;;; check.lisp - the graphics HLE checked against the RSP: each task run both ways, the RDP commands, DMEM and the vector registers compared.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; In a build with the n64-gfx-check switch, a task the HLE takes runs
;;;; first on the RSP (the LLE reference): its RDP lists go to capture
;;;; buffer 1 and not to the RDP (dp.lisp *DP-CAPTURE* 1). Then the
;;;; machine's state goes back to where the task started (DMEM, IMEM, the
;;;; RSP's registers, the SP and DP registers, MI's interrupts) and the HLE
;;;; does the task, its lists to capture buffer 2 and to the RDP. Then:
;;;;  - the two lists of RDP command words: the same, or the first word
;;;;    that is not;
;;;;  - DMEM 0 to 0xFC0 after the task;
;;;;  - the 32 vector registers after the task (VCO, VCC, VCE too);
;;;;  - SP_STATUS and MI's SP interrupt; DPC_START, DPC_END and DPC_STATUS
;;;;    but its busy bits and the DP interrupt (the RSP's lists do not go
;;;;    to the RDP);
;;;;  - the SP DMAs' writes to RDRAM: their count and a hash of each
;;;;    address and word (sp.lisp SP-DMA-WRITTEN).
;;;; A task with a difference is counted (*GFX-CHECK-DIFF*); the first few
;;;; are named with the frame, the command count and the first difference.
;;;; A task the HLE gives to the RSP part way (GFX-HANDOFF) is not compared.
;;;;
;;;; The RSP's RDRAM writes (the RDP FIFO, the matrix stack, the yield
;;;; buffer) are not undone: the HLE writes the same places again.
;;;;
;;;; LLE only: nothing (an HLE area).

(in-package :sys.n64.gfx)

(defconstant +gfx-check-steps+ 20000000)   ; RSP instructions a task may take before the check names it
(defconstant +capture-words+ #x40000)

(declaim (type (simple-array (unsigned-byte 64) (#x80000)) *captured*)
         (type (simple-array (unsigned-byte 32) (2)) *captured-n*)
         (type (simple-array (unsigned-byte 64) (1024)) *check-mem* *check-lle-dmem*)
         (type (simple-array (unsigned-byte 64) (32)) *check-gpr*)
         (type (simple-array (unsigned-byte 16) (259)) *check-lle-vu*)
         (type u64 *gfx-check-same* *gfx-check-diff* *gfx-check-said*))
(defvar *captured* (make-array #x80000 :element-type '(unsigned-byte 64) :initial-element 0))
(defvar *captured-n* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *check-mem* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0))
(defvar *check-lle-dmem* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0))
(defvar *check-gpr* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0))
(defvar *check-lle-vu* (make-array 259 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *gfx-check-same* 0)
(defparameter *gfx-check-diff* 0)
(defparameter *gfx-check-said* 0)
;; the DMAs' writes to RDRAM of a run: their count and an FNV-1a hash of (address, word)
(declaim (type u64 *dma-writes* *dma-hash*) (type u32 *gfx-check-last-bad*))
(defparameter *gfx-check-last-bad* 0)
(declaim (type u64 *lle-steps* *check-steps-sum* *check-model-sum*))
(defparameter *lle-steps* 0)
;; the RSP's instructions of the compared tasks, and the time model's (task.lisp GFX-TASK-TIME)
(defparameter *check-steps-sum* 0)
(defparameter *check-model-sum* 0)
;; the registers after the RSP's run
(declaim (type u32 *lle-sp* *lle-mi* *lle-dpc-status* *lle-dpc-start* *lle-dpc-end*))
(defparameter *lle-sp* 0)
(defparameter *lle-mi* 0)
(defparameter *lle-dpc-status* 0)
(defparameter *lle-dpc-start* 0)
(defparameter *lle-dpc-end* 0)
(defparameter *dma-writes* 0)
(defparameter *dma-hash* +gfx-fnv-offset+)

(defun sp-dma-written (a v)
  (declare (type u32 a) (type u64 v))
  (setq *dma-writes* (+ *dma-writes* 1)
        *dma-hash* (gfx-mix *dma-hash* a)
        *dma-hash* (gfx-mix *dma-hash* v))
  nil)
(declaim (type u64 *gfx-check-words*))
(defparameter *gfx-check-words* 0)       ; RDP command words compared

;; dp.lisp's capture: the list from CURRENT to END into buffer *DP-CAPTURE* (1
;; or 2); with 2 the RDP also takes it
(defun dp-capture ()
  (let ((b (- *dp-capture* 1)) (xbus (logand *dpc-status* 1)))
    (loop for a of-type u32 from *dpc-current* below *dpc-end* by 8 do
      (let ((n (aref *captured-n* b)))
        (when (< n +capture-words+)
          (setf (aref *captured* (+ (* b +capture-words+) n))
                (if (= xbus 1)
                    (mem-read 64 (+ +dmem+ (logand a #xFF8)))
                    (let ((p (logand a #xFFFFF8))) (if (< p *rdram-size*) (mem-read 64 p) 0)))))
        (setf (aref *captured-n* b) (+ n 1))))
    (if (= *dp-capture* 2)
        (setq *dpc-current* (rdp-process *rdp* *dpc-current* *dpc-end* xbus))
        (setq *dpc-current* *dpc-end*)))
  nil)

(defmacro gfx-check-say (what a b)
  `(when (< *gfx-check-said* 40)
     (setq *gfx-check-said* (+ *gfx-check-said* 1))
     (say 0 "n64 gfx check: frame " (udec *frames*) " task " (udec *gfx-tasks*) " cmds " (udec *gfx-cmds*)
          ": " ,what " rsp " (hex ,a 16) " hle " (hex ,b 16))))

(defun gfx-check-task (uc)
  (declare (type u32 uc))
  ;; the state at the start: the HLE's vector unit takes it here
  (dotimes (i 1024) (setf (aref *check-mem* i) (mem-read 64 (+ +dmem+ (* 8 i)))))
  (dotimes (n 32) (setf (aref *check-gpr* n) (aref (mips-gpr *rsp*) n)))
  (vu-from-rsp *rsp*)
  (let ((pc (mips-pc *rsp*))
        (sp-status *sp-status*) (sp-mem *sp-mem-addr*) (sp-dram *sp-dram-addr*)
        (sp-rd *sp-rd-len*) (sp-wr *sp-wr-len*)
        (dpc-start *dpc-start*) (dpc-end *dpc-end*) (dpc-current *dpc-current*) (dpc-status *dpc-status*)
        (mi *mi-intr*) (steps 0))
    (declare (type u32 pc sp-status sp-mem sp-dram sp-rd sp-wr dpc-start dpc-end dpc-current dpc-status mi)
             (type u64 steps))
    ;; the RSP's run
    (setf (aref *captured-n* 0) 0 (aref *captured-n* 1) 0)
    (setq *dma-writes* 0 *dma-hash* +gfx-fnv-offset+)
    (setq *dp-capture* 1)
    (loop while (and (= (logand *sp-status* 1) 0) (< steps +gfx-check-steps+)) do
      (setq steps (+ steps 1))
      (rsp-step *rsp*)
      (let ((e (mips-exc *rsp*)))
        (when (/= e 0)
          (setf (mips-exc *rsp*) 0)
          (when (= e +exc-break+) (rsp-break)))))
    (when (>= steps +gfx-check-steps+) (gfx-check-say "the RSP did not halt" steps 0))
    (setq *lle-steps* steps)
    (dotimes (i 1024) (setf (aref *check-lle-dmem* i) (mem-read 64 (+ +dmem+ (* 8 i)))))
    (setq *lle-sp* *sp-status* *lle-mi* *mi-intr* *lle-dpc-status* *dpc-status*
          *lle-dpc-start* *dpc-start* *lle-dpc-end* *dpc-end*)
    (vu-to-rsp-save)
    (vu-to-rsp *rsp*)
    ;; back to the start
    (dotimes (i 1024) (mem-write 64 (+ +dmem+ (* 8 i)) (aref *check-mem* i)))
    (dotimes (n 32) (setf (aref (mips-gpr *rsp*) n) (aref *check-gpr* n)))
    (rsp-set-pc *rsp* pc)
    (setq *sp-status* sp-status *sp-mem-addr* sp-mem *sp-dram-addr* sp-dram *sp-rd-len* sp-rd *sp-wr-len* sp-wr
          *dpc-start* dpc-start *dpc-end* dpc-end *dpc-current* dpc-current *dpc-status* dpc-status
          *mi-intr* mi)
    (mi-update))
  ;; IMEM: the overlays write it again; the HLE's run
  (setq *dp-capture* 2)
  (let ((handoffs *gfx-handoffs*) (lle-writes *dma-writes*) (lle-hash *dma-hash*) (c0 *gfx-cmds*))
    (setq *dma-writes* 0 *dma-hash* +gfx-fnv-offset+)
    (gfx-task-vu uc)
    (setq *dp-capture* 0)
    (if (/= handoffs *gfx-handoffs*)
        nil                                         ; part of it on the RSP: not compared
        (progn
          (setq *check-steps-sum* (+ *check-steps-sum* *lle-steps*)
                *check-model-sum* (+ *check-model-sum* (floor (* 2 (gfx-task-time (wrap 32 (- *gfx-cmds* c0)))) 3)))
          (gfx-check-compare)
          (when (or (/= lle-writes *dma-writes*) (/= lle-hash *dma-hash*))
            (when (= *gfx-check-last-bad* 0)
              (setq *gfx-check-same* (- *gfx-check-same* 1) *gfx-check-diff* (+ *gfx-check-diff* 1)))
            (gfx-check-say "RDRAM writes (count)" lle-writes *dma-writes*)
            (gfx-check-say "  (hash)" lle-hash *dma-hash*)))))
  nil)

;; the RSP's vector unit after its run, kept for the comparison
(defun vu-to-rsp-save ()
  (dotimes (r 32)
    (let ((v (aref (mips-rspvr *rsp*) r)))
      (dotimes (k 8) (setf (aref *check-lle-vu* (+ (* 8 r) k)) (lane-be 16 v k)))))
  (setf (aref *check-lle-vu* 256) (mips-rspvco *rsp*)
        (aref *check-lle-vu* 257) (mips-rspvcc *rsp*)
        (aref *check-lle-vu* 258) (mips-rspvce *rsp*))
  nil)

;; the HLE's task with the vector unit already taken (GFX-TASK does that itself)
(defun gfx-task-vu (uc)
  (declare (type u32 uc))
  (gfx-task uc)
  nil)

(defun gfx-check-compare ()
  (let ((n1 (aref *captured-n* 0)) (n2 (aref *captured-n* 1)) (bad 0))
    (declare (type u32 n1 n2 bad))
    (setq *gfx-check-words* (+ *gfx-check-words* (min n1 n2)))
    (when (/= n1 n2)
      (setq bad 1)
      (gfx-check-say "RDP words" n1 n2))
    (dotimes (i (min n1 n2 +capture-words+))
      (when (/= (aref *captured* i) (aref *captured* (+ +capture-words+ i)))
        (setq bad 1)
        (gfx-check-say "RDP word" (aref *captured* i) (aref *captured* (+ +capture-words+ i)))
        (gfx-check-say "  at word" i (aref *captured* (+ +capture-words+ (max i 1) -1)))
        (return)))
    (dotimes (i (ash #xFC0 -3))
      (let ((h (mem-read 64 (+ +dmem+ (* 8 i)))))
        (when (/= h (aref *check-lle-dmem* i))
          (setq bad 1)
          (gfx-check-say "DMEM at" (* 8 i) 0)
          (gfx-check-say "  words" (aref *check-lle-dmem* i) h)
          (return))))
    (vu-from-rsp *rsp*)
    (dotimes (i 256)
      (when (/= (aref *v* i) (aref *check-lle-vu* i))
        (setq bad 1)
        (gfx-check-say "vector lane" i 0)
        (gfx-check-say "  lanes" (aref *check-lle-vu* i) (aref *v* i))
        (return)))
    (when (or (/= *vco* (aref *check-lle-vu* 256)) (/= *vcc* (aref *check-lle-vu* 257))
              (/= *vce* (aref *check-lle-vu* 258)))
      (setq bad 1)
      (gfx-check-say "VCO VCC" (logior (ash (aref *check-lle-vu* 256) 16) (aref *check-lle-vu* 257))
                     (logior (ash *vco* 16) *vcc*)))
;; the RDP does not run the RSP's lists (capture 1): its DP interrupt and
    ;; DPC_STATUS's busy bits are not compared
    (when (or (/= *lle-sp* *sp-status*) (/= (logand *lle-mi* #x1F) (logand *mi-intr* #x1F)))
      (setq bad 1)
      (gfx-check-say "SP_STATUS MI_INTR" (logior (ash *lle-sp* 16) *lle-mi*) (logior (ash *sp-status* 16) *mi-intr*)))
    (when (or (/= (logand *lle-dpc-status* #xFFD7) (logand *dpc-status* #xFFD7)) (/= *lle-dpc-start* *dpc-start*) (/= *lle-dpc-end* *dpc-end*))
      (setq bad 1)
      (gfx-check-say "DPC_STATUS END" (logior (ash *lle-dpc-status* 32) *lle-dpc-end*) (logior (ash *dpc-status* 32) *dpc-end*))
      (gfx-check-say "  DPC_START" *lle-dpc-start* *dpc-start*))
    (setq *gfx-check-last-bad* bad)
    (if (= bad 0)
        (setq *gfx-check-same* (+ *gfx-check-same* 1))
        (setq *gfx-check-diff* (+ *gfx-check-diff* 1))))
  nil)

(defun gfx-check-summary ()
  (say 0 "gfx check: tasks the same " (udec *gfx-check-same*) ", different " (udec *gfx-check-diff*)
       ", RDP words compared " (udec *gfx-check-words*))
  (say 0 "gfx check: their RSP instructions " (udec *check-steps-sum*) ", the time model's " (udec *check-model-sum*))
  nil)
