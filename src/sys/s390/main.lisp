;;;; main.lisp - an IBM System/370 as a program: a Hercules configuration, an IPL, the console on the terminal.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The entry of the binary of XSPE_MACHINE=s390 (docs/run.md): kit [options] CONF.
;;;; CONF is a Hercules configuration file (conf.lisp: storage, CPU ID, the devices
;;;; and their files, relative to the current directory as Hercules opens them).
;;;; The machine powers on and IPLs from --ipl's device (loop.lisp). The console's
;;;; lines go to the terminal; --reply TEXT=REPLY types REPLY on the console each
;;;; time the console writes a line that holds TEXT (rules split by ;), as TK4-'s
;;;; IPL script replies to IEA101A. For TK4- (from its directory):
;;;;
;;;;   kit --ipl 0x148 --reply 'IEA101A=' conf/tk4-.cnf
;;;;
;;;; The TOD clock starts at the host's time in UTC, or with --deterministic at
;;;; 2026-01-01 00:00:00; each instruction is --insn-time units of it (cpu.lisp).
;;;; The DASDs' writes go to their overlays (IMAGE.xov beside each image, docs/run.md
;;;; "Disks"); the images are not written.

(defpackage :sys.s390.main
  (:use :cl :core :lib :isa.s390 :dev.bus.css :sys.s390 :run))

(in-package :sys.s390.main)

(defhost host-time-usec ((clock u32)) u64 0)

(defconstant +slice+ 1000000)
(defconstant +tod-1970+ (* 2208988800 1000000 4096) "the TOD clock at 1970-01-01 (its epoch is 1900)")
(defconstant +date-2026+ 1767225600 "2026-01-01 00:00:00 UTC, in seconds since 1970")

(declaim (type u64 *opt-ipl* *opt-reply* *opt-insn-time* *slices* *tod0*))
(defparameter *opt-ipl* #xFFFFFFFF)
(defparameter *opt-reply* arg-none)
(defparameter *opt-insn-time* 1024)
(defparameter *slices* 0)
(defparameter *tod0* 0)

(define-machine-options "CONF: a Hercules configuration file (MAINSIZE, CPUSERIAL, CPUMODEL, the devices; src/sys/s390/conf.lisp)"
  (:number "--ipl" *opt-ipl* "ADDR" "the device to IPL from, a channel address (for example 0x148)" :range (0 #xFFFF))
  (:path "--reply" *opt-reply* "RULES" "TEXT=REPLY rules split by ;: type REPLY on the console when a line it writes holds TEXT")
  (:number "--insn-time" *opt-insn-time* "UNITS" "TOD clock units per instruction (4096 a microsecond; default 1024)" :range (1 #x100000)))

;; the unit-record devices' host files are the run's
(define-state :packages (:sys.s390 :sys.s390.main :dev.bus.css :dev.storage.ckd :dev.net.c3705)
              :variables (dev.storage.blk:*blk-disks*) :except (sys.s390::*ur-file* dev.net.c3705::*tn-lsock* dev.net.c3705::*tn-sock*))

;; the disks' files are the run's and not the state's: a state made with others is refused (src/dev/storage/blk)
(defun machine-before-save () (dev.storage.blk:blk-state-note) nil)
(defun machine-before-load () (dev.storage.blk:blk-state-forget) nil)
(defun machine-state-check (r) (declare (type (signed-byte 32) r)) (dev.storage.blk:blk-state-check r))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3)
        *opt-no-gpu* 1
        *tod-per-insn* *opt-insn-time*)
  nil)

(defun virtual-usec () (ash (- (s390-tod *cpu*) *tod0*) -12))
(define-machine-counters :frames *slices* :insns *insns* :clock (virtual-usec) :loaded ((apply-options) (dev.storage.ckd:ckd-forget)))

(defun machine-peek (address)
  "the word of main storage at ADDRESS, for --peek"
  (declare (type u32 address))
  (if (<= (+ address 4) *mainsize*) (mem-read 32 address :be) 0))

(defun add-rules ()
  "--reply's rules, split by ;"
  (unless (= *opt-reply* arg-none)
    (let* ((p (stage-alloc 4096)) (n (host-arg *opt-reply* p 4000)))
      (declare (type u32 p) (type s32 n))
      (when (> n 0)
        (let ((s 0))
          (declare (type u32 s))
          (dotimes (i (+ n 1))
            (when (or (= i n) (= (mem-read 8 (+ p i)) 59))
              (when (and (> i s) (= (con-add-reply (+ p s) (- i s)) 0))
                (say 0 "s390: the rule " (text (+ p s) (- i s)) " is refused (TEXT=REPLY, at most 16)"))
              (setq s (+ i 1))))))))
  nil)

(defun machine-boot ()
  (apply-options)
  (cond
    ((= *opt-ipl* #xFFFFFFFF) (say 0 "s390: --ipl names no device to IPL from") fmt-e-io)
    (t
     (host-wmem-reserve 44)
     (css-reset)
     (dev.net.c3705:c3705-reset)
     (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4000)))
       (declare (type u32 p) (type s32 n))
       (if (or (<= n 0) (= (conf-load p (wrap 32 n)) 0))
           fmt-e-io
           (let ((tod (+ +tod-1970+ (* (if (= *opt-deterministic* 1) (* +date-2026+ 1000000) (host-time-usec 1))
                                        4096))))
             (declare (type u64 tod))
             (s390-power-on tod)
             (setq *tod0* tod)
             (add-rules)
             (say 1 "s390: " (udec (ash *mainsize* -20)) " MiB, CPU ID " (hex (s390-cpuid *cpu*) 16) ", "
                  (udec *dasd-count*) " DASDs")
             (if (= (s390-ipl (wrap 16 *opt-ipl*)) 1) fmt-ok fmt-e-io)))))))

(defun machine-run (until)
  (declare (type u64 until))
  ;; UNTIL is virtual microseconds (src/run/pace.lisp), all ones in a run that is not paced
  (s390-run-slice +slice+ (if (< until (ash 1 51)) (wrap 64 (+ *tod0* (ash until 12))) #xFFFFFFFFFFFFFFFF))
  (setq *slices* (+ *slices* 1))
  (cond ((= *stop-why* +stop-none+) +run-go+)
        ((= *stop-why* +stop-wait+) (s390-say-psw 1) (s390-say-ring) +run-exit+)
        ((= *stop-why* +stop-refused+)
         (let* ((va (logand (s390-pc *cpu*) #xFFFFFF)) (a (s370-real-of *cpu* va)))
           (declare (type u32 va a))
           ;; the instruction's bytes, at the PC translated to its real address
           (say 0 "s390: an instruction the model refuses, refusal " (udec (s390-refused *cpu*)) ", at "
                (hex va 6) " (real " (hex a 6) "): "
                (hex (if (< (+ a 6) *mainsize*) (mem-read 32 (s370-absolute *cpu* a) :be) 0) 8)
                " " (hex (if (< (+ a 6) *mainsize*) (mem-read 16 (s370-absolute *cpu* (+ a 4)) :be) 0) 4)))
         (s390-say-psw 2) (s390-say-ring)
         +run-fault+)
        (t +run-fault+)))

(defun machine-exit-status () 0)

(defun machine-status ()
  (say 0 "ok slice " (udec *slices*) " insns " (udec *insns*))
  (s390-say-psw 0))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (say 0 "run: instructions " (udec *insns*) ", channel programs " (udec *css-programs*) ", commands "
       (udec *css-ccws*) ", channel checks " (udec *css-checks*) ", console lines " (udec *con-lines*))
  (when (> (dev.net.c3705:c3705-count) 0)
    (say 0 "run: 3705 reads " (udec dev.net.c3705:*c3705-reads*) ", writes " (udec dev.net.c3705:*c3705-writes*)
         ", rejected " (udec dev.net.c3705:*c3705-rejects*) ", lost " (udec dev.net.c3705:*c3705-lost*)
         ", load writes " (udec dev.net.c3705:*c3705-load-writes*)))
  (s390-say-psw 0)
  (say-run-times (virtual-usec) real-us *slices* *insns*)
  nil)

(define-machine-entry)
