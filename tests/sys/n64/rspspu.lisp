;;;; rspspu.lisp - the RSP on an SPU as the machine of the N64 uses it (src/sys/n64/rspspu.lisp), against the RSP's own steps.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; LV2 is here: seven of its calls, an SPU's thread being this repository's executor of the SPU, which runs while the PPU
;;;; asks for the time. The RSP's program fetches one of two overlays by DMA in each turn, reads the DMA registers back, calls
;;;; the overlay, which works on vectors, two of its instructions the PPU's, and stores DMEM's results to RDRAM. It runs in windows of odd lengths: after each
;;;; one the registers, DMEM, COP0 and the count are what they are with the RSP's own steps, or the window is named.
;;;;
;;;; Then the same with --rsp-spu-check; and what a user sees where LV2 gives no SPU, at the first call and at a later one.
;;;;
;;;; And a program that only waits, in a small loop, while the CPU asks for its state every few instructions: hardly a job may
;;;; go out for it, none in which nothing runs, and the SPU has to be back when a program works again.
;;;;
;;;; And where an SPU no longer answers. LV2 may only have held it back, so it wakes later and goes on with the job it has:
;;;; the PPU, which runs the RSP by then, must have ended it before. What its end finds: nothing of the job written, all
;;;; of it, or a part, where nobody can say what the RSP's memory is and the run ends.

(in-package :sys.n64)

(defvar *link-spu* nil "the SPU's executor while its thread runs")
(defvar *link-image* 0)
(defvar *link-arguments* 0)
(defvar *link-refused* 0 "the call that LV2 refuses, 0: none")
(defvar *link-why* #x8001000A "and how: CELL_EBUSY")
(defvar *link-calls* nil)
(defvar *link-us* 0)
(defvar *link-tick* 1 "what the clock goes on by when it is read")
(defvar *link-asleep* nil "LV2 holds the thread back: T; or in the middle of the next run of the RSP, :run, or at the
 next piece of a program, :piece, which a second copy follows at once")
(defvar *link-last* nil "what it still does while LV2 ends it: nil, :all its job, :part of what it writes")

(defun link-at (p) "guest memory's address of a pointer that LV2 is given" (ldb (byte 32 0) p))

(defun link-word (at) "the job's word at AT behind the line" (mem-read 32 (+ +spu-line+ at)))
(defun link-ends ()
  "the thread's last steps, and it is gone"
  (when *link-last*
    (dotimes (i 100000) (when (= (link-word (if (eq *link-last* :all) 128 256)) (link-word 0)) (return)) (isa.spu::spu-run *link-spu* 1)))
  (setq *link-spu* nil))

(os.lv2::defhost-body os.lv2::host-lv2-sc (nr a b c d e f g h)
  (push nr *link-calls*)
  (if (= nr *link-refused*)
      (- *link-why* #x100000000)
      (progn
        (case nr
          (170 (mem-write 32 (link-at a) 77))
          (172 (setq *link-image* (link-at d) *link-arguments* (link-at f)) (mem-write 32 (link-at a) 78))
          (173 (let ((spu (isa.spu::make-spu)) (seg (link-at (mem-read 32 (+ *link-image* 8)))))
                 (dotimes (i (ash (mem-read 32 (+ seg 8)) -2))
                   (isa.spu::spu-ls-store spu (+ (mem-read 32 (+ seg 4)) (* 4 i)) 4 (mem-read 32 (+ (link-at (mem-read 32 (+ seg 16))) (* 4 i)))))
                 (dotimes (i 4) (setf (aref (isa.spu::spu-gpr spu) (+ 3 i)) (ash (mem-read 64 (+ *link-arguments* (* 8 i))) 64)))
                 (isa.spu::spu-start spu (mem-read 32 (+ *link-image* 4)))
                 (setq *link-spu* spu)))
          (178 (link-ends)))
        0)))

(os.lv2::defhost-body run:host-real-usec ()
  (when (and (/= (link-word 0) (link-word 128))
             (case *link-asleep* (:run (= (logand (link-word 0) 3) 1)) (:piece (and (= (logand (link-word 0) 3) 0) (< #x4000 (link-word 12) #x2C000)))))
    ;; a run is held back in the middle: it has DMEM as it was, and what it puts back later is old
    (when (eq *link-asleep* :run)
      (dotimes (i 10000) (when (<= #x4000 (isa.spu::spu-pc *link-spu*) #x2BFFF) (return)) (isa.spu::spu-run *link-spu* 1)))
    (setq *link-asleep* t *link-tick* 500000))
  (when (and *link-spu* (not (eq *link-asleep* t))) (isa.spu::spu-run *link-spu* 300))
  (incf *link-us* *link-tick*))

(defparameter *link-main*
  (isa.mips::mips-assemble :rsp
    ;; to TOP through a register: no scan finds it, so it is a piece of its own
    '((ori 3 0 #x400) (addi 10 0 60) (ori 13 0 0) (lqv 8 0 0 0) (ori 28 0 #x20) (jr 28) (addi 13 13 1) (break 0 0)
      top
      (ori 5 0 #x1200) (mtc0 5 0)
      (andi 6 10 1) (sll 6 6 8) (ori 6 6 #x2000) (mtc0 6 1)
      (mfc0 11 0) (mfc0 12 1) (addu 13 13 11) (addu 13 13 12)
      (ori 7 0 #x3F) (mtc0 7 2)
      wait
      (mfc0 8 6) (bne 8 0 wait) (addu 13 13 8)
      (mfc0 9 0) (addu 13 13 9) (sw 13 #x7F0 0)
      (addi 4 0 5)
      again
      (jal #x200) (addi 4 4 -1)
      (bne 4 0 again) (addi 3 3 16)
      (addi 10 10 -1) (bne 10 0 top) (sqv 8 0 0 3)
      (ori 5 0 #x400) (mtc0 5 0) (ori 6 0 #x3000) (mtc0 6 1) (ori 7 0 #x3FF) (mtc0 7 3)
      (break 0 0))
    0))
(defparameter *link-overlays*
  (list (isa.mips::mips-assemble :rsp '((lqv 1 0 1 0) (vmudh 4 1 8 8) (vmadh 4 1 1 9) (vaddc 8 8 4 0) (vrcpl 7 2 4 3) (vrcph 7 5 4 1) (vadd 8 8 7 0) (sqv 4 0 0 3) (jr 31) (vadd 9 8 1 0)) #x200)
        (isa.mips::mips-assemble :rsp '((lqv 2 0 2 0) (vsubc 5 2 8 0) (vge 6 5 9 0) (vmrg 7 5 6 0) (sqv 7 0 0 3) (vxor 8 8 7 0) (jr 31) (addi 13 13 3)) #x200)))
(defparameter *link-windows* '(50 7 700 33 1 2 3 250 1000 90 4000 11 600 5000 20000))

(defun link-start ()
  (n64-reset)
  (setq sched:*sched-host* 0 *link-us* 0)
  (let ((seed 11))
    (flet ((next () (setq seed (ldb (byte 31 0) (+ (* seed 1103515245) 12345))) (ldb (byte 16 12) seed)))
      (dotimes (i 2048) (mem-write 16 (+ +dmem+ (* 2 i)) (next)))
      (dotimes (r 32)
        (setf (aref (mips-gpr *rsp*) r) (if (= r 0) 0 (logior (ash (next) 16) (next)))
              (aref (mips-rspvr *rsp*) r) (let ((v 0)) (dotimes (k 8 v) (setq v (logior (ash v 16) (next)))))))
      (setf (mips-rspacch *rsp*) (next) (mips-rspaccm *rsp*) (next) (mips-rspaccl *rsp*) (next) (mips-rspvco *rsp*) (next) (mips-rspvcc *rsp*) (next)
            (mips-rspvce *rsp*) 5 (mips-rspdivin *rsp*) (next) (mips-rspdivout *rsp*) (next) (mips-rspdph *rsp*) 0 (mips-nnpc *rsp*) 0)))
  (dotimes (i 256) (mem-write 32 (+ #x3000 (* 4 i)) 0))
  (dotimes (i 1024) (mem-write 32 (+ +imem+ (* 4 i)) 0))
  (loop for w in *link-main* for i from 0 do (mem-write 32 (+ +imem+ (* 4 i)) w))
  (loop for o in *link-overlays* for at in '(#x2000 #x2100)
        do (dotimes (i 16) (mem-write 32 (+ at (* 4 i)) 0))
           (loop for w in o for i from 0 do (mem-write 32 (+ at (* 4 i)) w)))
  (rsp-imem-changed 0 4096)
  (rsp-set-pc *rsp* 0)
  (sp-reg-write #x10 1)                               ; SP_STATUS: run
  nil)

(defparameter *link-wait*
  (isa.mips::mips-assemble :rsp
    '(top (lw 2 #x100 0) (addi 3 3 1) (andi 4 3 7) (addu 6 6 4) (sll 7 6 2) (xor 6 6 7) (beq 2 0 top) (addi 5 5 1) (sw 6 #x104 0) (break 0 0))
    0))
(defparameter *link-wait-turns* 3000)

(defun link-wait-run ()
  "the program that waits, 4 PClocks a turn, then what it waits for -> what is seen every 500 turns and at the end"
  (link-start)
  (loop for w in *link-wait* for i from 0 do (mem-write 32 (+ +imem+ (* 4 i)) w))
  (rsp-imem-changed 0 4096)
  (mem-write 32 (+ +dmem+ #x100) 0)
  (append (loop for i below *link-wait-turns* do (rsp-run-cycles 4) when (= (mod i 500) 499) collect (link-look))
          (progn (mem-write 32 (+ +dmem+ #x100) 1) (loop repeat 20 do (rsp-run-cycles 4)) (list (link-look)))))

(defun link-digest (v) (let ((h 7)) (dotimes (i (length v) h) (setq h (ldb (byte 60 0) (+ (* h 1000003) (aref v i)))))))
(defun link-look ()
  "what anybody may see of the RSP between two of its runs"
  (list (link-digest (isa.mips::rsp-state-page *rsp*)) (link-digest (isa.mips::rsp-dmem-page))
        (loop for r below 7 collect (sp-reg-read (* 4 r))) *rsp-insns* *rsp-budget*
        (let ((h 0)) (dotimes (i 256 h) (setq h (logxor (* 3 h) (mem-read 32 (+ #x3000 (* 4 i)))) h (ldb (byte 60 0) h))))))
(defun link-run () (loop for w in *link-windows* collect (progn (rsp-run-cycles w) (link-look))))

(defun link-say (what steps on)
  (format t "~A: ~:[the PPU~;an SPU~], ~A of ~D instructions the SPU's; ~D windows, ~:[STILL RUNNING~;halted~]; ~A~%"
          what (= *rsp-runner* 1) (cond ((= *spu-ran* 0) "none") ((> (* 100 *spu-ran*) (* 80 *rsp-insns*)) "more than 80 %") (t "some")) *rsp-insns*
          (length on) (/= (logand *sp-status* sp-halt) 0)
          (let ((bad (loop for a in steps for b in on for i from 0 unless (equal a b) collect i)))
            (if bad (format nil "WINDOWS THAT DIFFER ~A, the first ~S for ~S" bad (nth (first bad) on) (nth (first bad) steps)) "as the RSP's own steps"))))

(defun link-close ()
  (setq *link-tick* 1)
  (rsp-spu-close)
  (when *link-spu*
    (isa.spu::spu-run *link-spu* 2000)
    (format t "the thread ended with ~X~%" (isa.spu::spu-stop-code *link-spu*)))
  (setq *spu-no-run* 0 *spu-whiles* 0 *link-spu* nil *link-asleep* nil *link-last* nil *n64-stop* 0 *rsp-runner* 0 *spu-seq* 0 *spu-ran* 0 *spu-runs* 0))

(setq *fmt-verbose* 0)                                ; what a user sees without asking for more
(let ((waits (link-wait-run)) (steps (progn (link-start) (link-run))) (*print-pretty* nil))
  (link-start)
  (format t "open: ~D~%" (rsp-spu-open 0))
  (link-say "by itself" steps (link-run))
  (link-close)
  (link-start)
  (format t "open with a comparison: ~D~%" (rsp-spu-open 5))
  (link-say "compared" steps (link-run))
  (format t "~:[SOME~;all~] of them compared, ~D jobs differ~%" (= *spu-checked* *spu-ran*) *spu-bad*)
  (link-close)
  (link-start)
  (rsp-spu-open 0)
  (link-say "a program that waits" waits (link-wait-run))
  (format t "~:[MORE THAN 20~;at most 20~] jobs for it, ~D in which nothing ran; the PPU ran it by itself ~:[NEVER~;for a while~]~%" (<= *spu-runs* 20) *spu-no-run* (> *spu-whiles* 0))
  (link-start)
  (setq *spu-ran* 0)
  (link-say "and one that works after it" steps (link-run))
  (link-close)
  (dolist (refused '(169 170 172))
    (link-start)
    (setq *link-refused* refused *link-calls* nil)
    (format t "LV2 refuses ~D: open ~D, its calls ~A~%" refused (rsp-spu-open 0) (reverse *link-calls*))
    (link-say "and then" steps (link-run))
    (link-close))
  (format t "with a comparison asked for: open ~D~%" (rsp-spu-open 5))
  (setq *link-refused* 0)
  (link-close)
  ;; the thread's end: LV2 ends it, with nothing, all or a part of its job written; it had ended by itself; and LV2
  ;; does not end it, where nobody may wait for its end. And a copy that is done while LV2 ends it
  (dolist (last '(nil :all :part :gone :stays :copy))
    (link-start)
    (rsp-spu-open 0)
    (case last
      (:gone (setq *link-refused* 177 *link-why* #x8001000F))
      (:stays (setq *link-refused* 177))
      (:copy (setq *link-last* :all))
      (t (setq *link-last* last)))
    (let ((on (loop for w in *link-windows* for i from 0
                    collect (progn (when (= i (if (eq last :copy) 0 6)) (setq *link-asleep* (if (eq last :copy) :piece :run) *link-calls* nil))
                                   ;; three windows later LV2 lets it go on, if it is there
                                   (when (= i 9) (setq *link-asleep* nil) (when *link-spu* (isa.spu::spu-run *link-spu* 5000)))
                                   (rsp-run-cycles w) (link-look)))))
      (format t "its calls ~A, the run ~:[goes on~;ends~]~%" (reverse *link-calls*) (= *n64-stop* 4))
      (when (= *n64-stop* 0) (link-say (if (eq last :copy) "an SPU that LV2 holds back in a copy" "an SPU that LV2 holds back from the seventh window to the tenth") steps on)))
    (setq *link-refused* 0 *link-why* #x8001000A)
    (link-close)))
