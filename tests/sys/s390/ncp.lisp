;;;; ncp.lisp - the System/370's 3705 statements, and a waiting CPU that ends its slice when the run says so.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A configuration with four 3705s: one with no lhost (its port is this host's alone, 127.0.0.1), one with an
;;;; address, one with lhost=* (every address), one with a keyword that is refused (not operational, as in
;;;; Hercules); and one with an lhost that is a name, refused too. Then a CPU in the wait state, its external
;;;; interruptions enabled, runs a slice of a million waits to a time 2 ms on: a paced run (src/run/pace.lisp) gives
;;;; such times, and sleeps off what a slice ran past them.

(in-package :sys.s390)

(declaim (type u32 *fails* *name* *text*))
(defparameter *fails* 0)
(defparameter *name* 0 "a file's name, flat")
(defparameter *text* 0 "a file's bytes, flat")

(defun chk (what got want)
  (declare (type u64 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 2)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 2)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defmacro write-conf (name &rest lines)
  "the literal LINES, each ended by LF, as the file NAME, its name at *NAME*"
  (let ((at 0))
    `(progn
       ,@(mapcar (lambda (l)
                   (prog1 `(progn (put-literal (+ *text* ,at) ,l) (mem-write 8 (+ *text* ,(+ at (length l))) 10))
                     (setq at (+ at (length l) 1))))
                 lines)
       (put-literal *name* ,name)
       (let ((h (host-file-create *name* ,(length name))))
         (declare (type s32 h))
         (host-file-write (wrap 32 h) 0 *text* ,at)
         (host-file-close (wrap 32 h))))))

(defun lhost (u) (declare (type u32 u)) (aref dev.net.c3705::*tn-lhost* u))
(defun lport (u) (declare (type u32 u)) (aref dev.net.c3705::*tn-lport* u))

(defun waiting (until)
  "a CPU in the wait state at 0, external interruptions enabled, runs a million waits to UNTIL -> its TOD clock, in
   microseconds"
  (declare (type u64 until))
  (let ((cpu *cpu*))
    (setf (s390-tod cpu) 0)
    (setq *stop-why* +stop-none+)
    (s370-set-psw cpu #x010A000000000000)           ; BC mode: external mask, wait
    (s390-run-slice 1000000 until)
    (ash (s390-tod cpu) -12)))

(define-entry main "main" ()
  (host-wmem-reserve 44)
  (setq *name* (stage-alloc 64) *text* (stage-alloc 1024))
  (write-conf "s390-ncp.cnf"
              "MAINSIZE 1"
              "0660 3705 lport=37051 locncpnm=N07 rmtncpnm=N08 unitsz=252 ackspeed=1000"
              "0661 3705 lport=37052 lhost=192.168.1.2 locsuba=10 rmtsuba=11"
              "0662 3705 lport=37053 lhost=*"
              "0663 3705 lport=37054 lhost=localhost"
              "0664 3705 lport=37055 emu3791=yes")
  (css-reset)
  (dev.net.c3705:c3705-reset)
  (chk "configured" (conf-load *name* 12) 1)
  (host-file-remove *name* 12)
  (chk "the controllers" (dev.net.c3705:c3705-count) 3)
  (chk "no lhost: this host alone" (lhost 0) #x7F000001) (chk "its port" (lport 0) 37051)
  (chk "lhost=192.168.1.2" (lhost 1) #xC0A80102)
  (chk "lhost=*: every address" (lhost 2) 0)
  (chk "lhost=localhost: refused, no controller" (css-tio #x663) 3)
  (chk "emu3791: refused, no controller" (css-tio #x664) 3)
  (s390-power-on 0)
  (chk "a wait to 2 ms" (waiting (* 2000 4096)) 2000)
  (host-write-string "failures: ") (host-write-udec *fails*) (host-newline))

#-ctil (main)
