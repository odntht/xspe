;;;; loop.lisp - the System/370's IPL and run: instructions, interruptions, timers, the wait state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The IPL ([S370POP] 4-35): the channels run the IPL program of the device
;;;; (css-ipl); when it ends with no status but channel end, device end and status
;;;; modifier, the PSW at absolute 0 is loaded and the device's address is stored, at
;;;; 186-187 (and zero at 185) in the EC mode, at 2-3 in the BC mode.
;;;;
;;;; The run: an instruction (src/isa/s390, s370-step) and its time; its program or
;;;; SVC interruption; then an enabled external or I/O interruption that is pending
;;;; (s370-interrupts). In the wait state (PSW bit 14) the time moves on to the next
;;;; timer event or I/O ending. A wait with the external and I/O interruptions
;;;; disabled ends the run: it is how MVS stops (its wait code is in the PSW's
;;;; address). An instruction the model refuses ends it too, said.

(in-package :sys.s390)

(defconstant +stop-none+ 0)
(defconstant +stop-wait+ 1)
(defconstant +stop-refused+ 2)
(defconstant +stop-check+ 3)

(declaim (type u8 *stop-why*) (type u64 *waits*))
(defparameter *stop-why* +stop-none+)
(defparameter *waits* 0 "TOD units spent in the wait state")

(defun s390-say-psw (what)
  "the current PSW, after WHAT"
  (declare (type u32 what))
  (let ((cpu *cpu*))
    (host-write-string (case what (1 "s390: disabled wait, PSW ") (2 "s390: stopped, PSW ") (t "s390: PSW ")))
    (host-write-hex (s370-psw-image cpu 0 0) 16)
    (host-write-string (if (s370-ec-p cpu) " (EC)" " (BC)"))
    (host-newline))
  nil)

(defun s390-ipl (addr)
  "IPL from the device at ADDR -> 1, or 0 (said; the CPU stays in the load state)"
  (declare (type u16 addr))
  (let ((cpu *cpu*) (csw (css-ipl addr)))
    (declare (type u64 csw))
    (cond
      ((= csw #xFFFFFFFFFFFFFFFF)
       (say 0 "s390: IPL: the device " (hex addr 4) " is not operational")
       (setq *stop-why* +stop-check+)
       0)
      ((or (/= (logand (bit-field csw 24 8) (lognot #x4C)) 0) (/= (bit-field csw 16 8) 0))
       (say 0 "s390: IPL from " (hex addr 4) " ended with the CSW " (hex csw 16))
       (setq *stop-why* +stop-check+)
       0)
      (t
       (let ((psw (mem-read 64 0 :be)))
         (declare (type u64 psw))
         (if (not (s370-psw-valid-p psw))
             (progn (say 0 "s390: IPL: the PSW at 0, " (hex psw 16) ", is not valid")
                    (setq *stop-why* +stop-check+)
                    0)
             (progn
               (s370-set-psw cpu psw)
               (if (s370-ec-p cpu)
                   (progn (mem-write 8 185 0) (mem-write 16 186 addr :be))
                   (mem-write 16 2 addr :be))
               (setq *stop-why* +stop-none+)
               (say 1 "s390: IPL from " (hex addr 4) ", PSW " (hex psw 16))
               1)))))))

(defun disabled-p ()
  "the CPU takes no external or I/O interruption"
  (let ((cpu *cpu*))
    (and (= (bit-at (s390-psw-hi cpu) (- 63 7)) 0) (= (s370-io-mask cpu) 0))))

(defun s390-wait ()
  "the CPU waits: an interruption taken, else the time to the next event -> nil, or t for a disabled wait"
  (let ((cpu *cpu*))
    (io-pending)
    (cond ((= (s370-interrupts cpu) 1) nil)
          ((disabled-p) t)
          (t
           (let ((dt (s390-next-timer)))
             (declare (type u64 dt))
             (when (and (css-pending-p) (> dt *css-latency*)) (setq dt *css-latency*))
             (s390-advance dt)
             (setq *waits* (+ *waits* dt))
             (s370-interrupts cpu)
             nil)))))

(defun s390-run-slice (n)
  "at most N instructions -> the instructions run; *stop-why* says why the run ended early"
  (declare (type u32 n))
  (let ((cpu *cpu*) (k 0))
    (declare (type u32 k))
    (con-poll)
    (css-go-on)
    (io-pending)
    (loop while (and (< k n) (= *stop-why* +stop-none+))
          do (if (s370-wait-p cpu)
                 (progn
                   (when (s390-wait) (setq *stop-why* +stop-wait+))
                   (setq k (+ k 1)))
                 (progn
                   (s370-step cpu)
                   (setq k (+ k 1) *insns* (+ *insns* 1))
                   (s390-advance *tod-per-insn*)
                   (cond ((/= (s390-stop cpu) 0) (setq *stop-why* +stop-refused+))
                         ((/= (s390-exc cpu) 0) (s370-program-interrupt cpu)))
                   (when (or (/= (s390-iopend cpu) 0) (/= (s390-extpend cpu) 0)
                             (= (bit-at (s390-psw-hi cpu) (- 63 7)) 1))
                     (s370-interrupts cpu)))))
    k))
