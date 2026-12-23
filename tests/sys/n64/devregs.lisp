;;;; devregs.lisp - every register of the N64's MI, PI, SI, VI, AI, RI, SP and DP from its table (tests/core/devsweep.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The golden file was written by the functions that decoded these registers by hand, on the commit before DEFDEVREG.

(in-package :sys.n64)

(defun registers-fresh ()
  (setq *rdram-size* #x800000 *now* 0 *audio-on* 0)
  (mi-registers-reset) (ri-registers-reset) (si-registers-reset)
  (sp-registers-reset) (dpc-registers-reset)
  (pi-reset) (vi-reset) (ai-reset))

(core::sweep-device mi ((registers-fresh)))
(core::sweep-device pi ((registers-fresh)) :skip (rd-len wr-len))      ; a DMA of 16 MiB: n64_dev has the DMAs
(core::sweep-device si ((registers-fresh)))
(core::sweep-device vi ((registers-fresh)))
(core::sweep-device ai ((registers-fresh)))
(core::sweep-device ri ((registers-fresh)))
(core::sweep-device sp ((registers-fresh)) :skip (rd-len wr-len))
(core::sweep-device dpc ((registers-fresh)) :skip (end))              ; the RDP over all of RDRAM: n64_dev has the lists

;;; random words to random registers of all eight, interrupts pending and the machine's events running between them: after each
;;; write every register is read, and all that was read so far goes into one number

(defvar *seed* #x2545F491)
(defun next-random ()
  (setq *seed* (logxor *seed* (logand (ash *seed* 13) #xFFFFFFFF)))
  (setq *seed* (logxor *seed* (ash *seed* -17)))
  (setq *seed* (logxor *seed* (logand (ash *seed* 5) #xFFFFFFFF))))

(defun mix-registers (sum)
  (flet ((mix (v) (setq sum (logand (* (logxor sum v) 1099511628211) #xFFFFFFFFFFFFFFFF))))
    (dotimes (k 16)
      (let ((a (* 4 k)))
        (mix (pi-read a)) (mix (vi-read a))
        (when (< a #x20) (mix (si-read a)) (mix (ai-read a)) (mix (ri-read a)) (mix (dpc-read a))
          (unless (= a #x1C) (mix (sp-read a))))                      ; the semaphore: a read takes it
        (when (< a #x10) (mix (mi-read a)))))
    (mix (vr4300-cause-of-lines))
    sum))

(defun vr4300-cause-of-lines () (logand (aref (isa.mips::mips-cop0 *cpu*) 13) #xFF00))

(defun still-registers ()
  "((name read offset) ...): every offset whose value is not said to move, and whose read may be tried"
  (flet ((of (name read size)
           (loop for a below size by 4
                 unless (or (devreg-moves-p name a) (devreg-read-changes-p name a)) collect (list name read a))))
    (append (of 'mi #'mi-read 16) (of 'pi #'pi-read 64) (of 'si #'si-read 32) (of 'vi #'vi-read 64) (of 'ai #'ai-read 32)
            (of 'ri #'ri-read 32) (of 'sp #'sp-read 32) (of 'dpc #'dpc-read 32))))
(defvar *still* (still-registers))
(defvar *moved* nil "the registers that time alone moved though nothing says so")

(defun time-alone ()
  "PClocks pass and no event runs"
  (let ((before (mapcar (lambda (r) (funcall (second r) (third r))) *still*)) (now *now*))
    (setq *now* (+ now 700))
    (loop for r in *still* for b in before
          unless (= b (funcall (second r) (third r))) do (pushnew (list (first r) (third r)) *moved* :test #'equal))
    (setq *now* now)))

(defun random-run (steps)
  (registers-fresh)
  (let ((sum 14695981039346656037) (writes (make-array 8 :initial-element 0)))
    (dotimes (n steps)
      (when (= 0 (mod (next-random) 20)) (mi-raise (mod (next-random) 6)))     ; seldom: a line that is always up hides who raised it
      (let* ((k (mod (next-random) 8)) (a (logand (next-random) #x3C)) (v (next-random)) (mask (next-random)))
        ;; few bits as often as many, so that a bit that clears and one that sets are met alone
        (when (oddp (ash (next-random) -7)) (setq v (logand v (next-random) (next-random))))
        (when (and (= k 1) (oddp (ash (next-random) -9))) (setq a #x10))       ; the PI's status often: a DMA is on its way
        (incf (aref writes k))
        (case k
          (0 (mi-write a v))
          (1 (pi-write a (if (or (= a 8) (= a 12)) (logand v #x7F) v)))       ; a short DMA, which an abort may meet
          (2 (si-write a v))
          (3 (vi-write a v mask))
          (4 (ai-write a v))
          (5 (ri-write a v mask))
          (6 (if (oddp (next-random)) (setq sum (logxor sum (sp-read #x1C))) nil)       ; seldom: who takes the semaphore
             (sp-write a (case a (8 (logand v #x7F)) (12 (logand v #x7F)) (t v))))
          (t (unless (= (logand a #x1F) 4) (dpc-write a v)))))
      (when (= 0 (mod n 11)) (setq *sp-status* (logior *sp-status* sp-broke)))        ; the RSP's BREAK
      (setq *now* (+ *now* (mod (next-random) 5000)))
      (when (= 0 (mod n 7)) (run-events))
      (when (= 0 (mod n 5)) (time-alone))
      (setq sum (mix-registers sum))
      (when (= 0 (mod (+ n 1) 500)) (format t "~D writes ~S: ~16,'0X~%" (+ n 1) writes sum)))))

(random-run 5000)
(format t "~D offsets stand still while no event runs; moved: ~S~%" (length *still*) *moved*)
