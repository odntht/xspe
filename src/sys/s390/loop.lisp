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
;;;; timer event, I/O ending or poll of a 3705 (chan.lisp, ncp-tick), and not past
;;;; the time to which the run lets it go (src/run/pace.lisp). A wait with the
;;;; external and I/O interruptions disabled ends the run: it is how MVS stops (its
;;;; wait code is in the PSW's address). An instruction the model refuses ends it
;;;; too, said.

(in-package :sys.s390)

(defconstant +stop-none+ 0)
(defconstant +stop-wait+ 1)
(defconstant +stop-refused+ 2)
(defconstant +stop-check+ 3)

(defconstant +ring+ 64)

(declaim (type u8 *stop-why*) (type u64 *waits*) (type u32 *ring-at*)
         (type (simple-array u32 (64)) *ring-pc*) (type (simple-array u64 (64)) *ring-psw*))
(defparameter *stop-why* +stop-none+)
(defparameter *waits* 0 "TOD units spent in the wait state")
(defvar *ring-pc* (make-array 64 :element-type 'u32 :initial-element 0) "the last instructions' addresses")
(defvar *ring-psw* (make-array 64 :element-type 'u64 :initial-element 0) "and the PSW's first word then")
(defparameter *ring-at* 0)

(defun s390-say-ring ()
  "the last instructions' addresses, the oldest first (log level 2: a stop's cause)"
  (dotimes (i +ring+)
    (let ((k (logand (+ *ring-at* i) (- +ring+ 1))))
      (declare (type u32 k))
      (say 2 "  at " (hex (aref *ring-pc* k) 6) " PSW " (hex (aref *ring-psw* k) 8))))
  (dotimes (r 4)
    (say 2 "  GR" (dec (* r 4)) "-" (dec (+ (* r 4) 3)) " " (hex (aref (s390-g *cpu*) (* r 4)) 8) " "
         (hex (aref (s390-g *cpu*) (+ (* r 4) 1)) 8) " " (hex (aref (s390-g *cpu*) (+ (* r 4) 2)) 8) " "
         (hex (aref (s390-g *cpu*) (+ (* r 4) 3)) 8)))
  nil)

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

(defun s390-wait (until)
  "the CPU waits: an interruption taken, else the time to the next event, to UNTIL at most (the TOD clock)
   -> nil, or t for a disabled wait"
  (declare (type u64 until))
  (let ((cpu *cpu*))
    (io-pending)
    (cond ((= (s370-interrupts cpu) 1) nil)
          ((disabled-p) t)
          (t
           (let ((dt (s390-next-timer)))
             (declare (type u64 dt))
             (when (and (css-pending-p) (> dt *css-latency*)) (setq dt *css-latency*))
             ;; a 3705's next poll, and the end of the slice
             (let ((now (s390-tod cpu)) (e (min *ncp-due* until)))
               (declare (type u64 now e))
               (when (< e #xFFFFFFFFFFFFFFFF)
                 (setq dt (min dt (if (> e now) (- e now) 0)))))
             (s390-advance dt)
             (setq *waits* (+ *waits* dt))
             (s370-interrupts cpu)
             nil)))))

(defun s390-run-slice (n until)
  "at most N instructions and waits, to UNTIL on the TOD clock (all ones: no end) -> those run; *stop-why*
   says why the run ended early. A waiting CPU passes no host time: without UNTIL one slice of an idle system
   is a million waits of up to 1/300 s, which a paced run would then sleep off with nobody served"
  (declare (type u32 n) (type u64 until))
  (let ((cpu *cpu*) (k 0))
    (declare (type u32 k))
    (con-poll)
    (css-go-on)
    (io-pending)
    (loop while (and (< k n) (= *stop-why* +stop-none+) (< (s390-tod cpu) until))
          do (when (>= (s390-tod cpu) *ncp-due*) (ncp-tick))
             (if (s370-wait-p cpu)
                 (progn
                   (when (s390-wait until) (setq *stop-why* +stop-wait+))
                   (setq k (+ k 1)))
                 (progn
                   (setf (aref *ring-pc* *ring-at*) (wrap 32 (s390-pc cpu))
                         (aref *ring-psw* *ring-at*) (ash (s390-psw-hi cpu) -32))
                   (setq *ring-at* (logand (+ *ring-at* 1) (- +ring+ 1)))
                   (s370-step cpu)
                   (setq k (+ k 1) *insns* (+ *insns* 1))
                   (s390-advance *tod-per-insn*)
                   (cond ((/= (s390-stop cpu) 0) (setq *stop-why* +stop-refused+))
                         ((/= (s390-exc cpu) 0) (s370-program-interrupt cpu)))
                   (when (or (/= (s390-iopend cpu) 0) (/= (s390-extpend cpu) 0)
                             (= (bit-at (s390-psw-hi cpu) (- 63 7)) 1))
                     (s370-interrupts cpu)))))
    k))
