;;;; cpu.lisp - the System/370's CPU, its storage, its identity and its clocks in the machine's time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One CPU of the S/370 model (src/isa/s390) over main storage of *mainsize* bytes
;;;; at absolute 0 (the flat guest memory; addresses past it are addressing
;;;; exceptions, src/isa/s390/dat.lisp), with its 2K storage keys.
;;;;
;;;; The power-on ([S370POP] 4-33 to 4-35): storage and keys zero, the control
;;;; registers at their initial values (4-10: CR0 bits 24-26 one, CR2 all ones, CR14
;;;; bits 0, 1 and 6 one, CR15 512), the PSW zero, the prefix zero. STORE CPU ID
;;;; (10-50) gives the version code, the serial number (six hex digits) and the model
;;;; number: Hercules' version code FD unless the configuration gives another
;;;; ([HYPERION] config.c, *unverified* against a 3033's own).
;;;;
;;;; Time is the machine's own: each instruction is *tod-per-insn* units of the TOD
;;;; clock (bit 51 is one microsecond, 4-23: 4096 units), 1024 by default, a quarter
;;;; of a microsecond, about a 3033's speed. S390-ADVANCE moves the TOD clock, the CPU
;;;; timer (decremented as the TOD clock moves, 4-26) and the interval timer at real
;;;; 80 (bit 23 one every 1/300 second, 4-28: 256 every 13653333 units; its
;;;; interruption when it goes from zero or more to less than zero).

(in-package :sys.s390)

(defconstant +itimer-period+ 13653333 "1/300 second in TOD units")

(declaim (type s390 *cpu*)
         (type u64 *insns* *tod-per-insn* *itimer-acc* *cpuver* *cpuserial* *cpumodel* *mainsize*))
(defvar *cpu* (make-s390))
(defparameter *insns* 0)
(defparameter *tod-per-insn* 1024)
(defparameter *itimer-acc* 0)
(defparameter *mainsize* #x1000000 "bytes of main storage (MAINSIZE)")
(defparameter *cpuver* #xFD)
(defparameter *cpuserial* #x000611)
(defparameter *cpumodel* #x3033)

(defun s390-power-on (tod)
  "the CPU powered on, its storage cleared, its TOD clock at TOD"
  (declare (type u64 tod))
  (let ((cpu *cpu*))
    (dotimes (i (ash *mainsize* -3)) (mem-write 64 (* i 8) 0 :be))
    (dotimes (i 8192) (setf (aref (s390-keys cpu) i) 0))
    (dotimes (i 16)
      (setf (aref (s390-g cpu) i) 0 (aref (s390-f cpu) i) 0 (aref (s390-cr cpu) i) 0))
    (setf (aref (s390-cr cpu) 0) #x000000E0
          (aref (s390-cr cpu) 2) #xFFFFFFFF
          (aref (s390-cr cpu) 14) #xC2000000
          (aref (s390-cr cpu) 15) 512)
    (setf (s390-psw-hi cpu) 0 (s390-cc cpu) 0 (s390-pm cpu) 0 (s390-pc cpu) 0 (s390-npc cpu) 0
          (s390-amode cpu) 24 (s390-exc cpu) 0 (s390-stop cpu) 0 (s390-refused cpu) 0
          (s390-px cpu) 0 (s390-tod cpu) tod (s390-ckc cpu) 0 (s390-cpt cpu) 0
          (s390-msize cpu) (wrap 32 *mainsize*)
          (s390-cpuid cpu) (logior (ash (logand *cpuver* #xFF) 56) (ash (logand *cpuserial* #xFFFFFF) 32)
                                   (ash (logand *cpumodel* #xFFFF) 16))
          (s390-cpuad cpu) 0 (s390-iopend cpu) 0 (s390-extpend cpu) 0
          (s390-chanset cpu) 0))
  (setq *itimer-acc* 0 *insns* 0)
  nil)

(defun s390-advance (dt)
  "DT units of the TOD clock pass"
  (declare (type u64 dt))
  (let ((cpu *cpu*))
    (setf (s390-tod cpu) (wrap 64 (+ (s390-tod cpu) dt))
          (s390-cpt cpu) (wrap 64 (- (s390-cpt cpu) dt)))
    (setq *itimer-acc* (+ *itimer-acc* dt))
    (loop while (>= *itimer-acc* +itimer-period+)
          do (setq *itimer-acc* (- *itimer-acc* +itimer-period+))
             (let* ((a (s370-absolute cpu 80))
                    (old (mem-read 32 a :be))
                    (new (wrap 32 (- old 256))))
               (declare (type u32 a old new))
               (mem-write 32 a new :be)
               (when (and (= (bit-at old 31) 0) (= (bit-at new 31) 1))
                 (setf (s390-extpend cpu) (logior (s390-extpend cpu) +extpend-itimer+))))))
  nil)

(defun s390-next-timer ()
  "the TOD units until the next timer event (the clock comparator, the CPU timer going negative, the interval
   timer's next step), for a wait"
  (let* ((cpu *cpu*)
         (tod (s390-tod cpu))
         (d (- +itimer-period+ *itimer-acc*)))
    (declare (type u64 tod d))
    (when (and (> (s390-ckc cpu) tod) (< (- (s390-ckc cpu) tod) d))
      (setq d (+ (- (s390-ckc cpu) tod) 1)))
    (when (and (= (bit-at (s390-cpt cpu) 63) 0) (< (s390-cpt cpu) d))
      (setq d (+ (s390-cpt cpu) 1)))
    (max d 1)))
