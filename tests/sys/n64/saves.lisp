;;;; saves.lisp - the N64's save files at the boot: none, one that is there, and one the host cannot give (n64_saves).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host's files are this file's: each line is what the open and the read of every save answer, and what
;;;; N64-SAVES-OPEN makes of it (0 the run goes on, -2 nothing is run) with the first bytes in the save memory. -1 is
;;;; no such file; a negative read, or fewer bytes than the file has, is a save that is there and is not lost by
;;;; running on without it (src/lib/savefile.lisp). Then the game codes that can be in a file's name.

(in-package :sys.n64)

(defvar *t-open* -1)
(defvar *t-size* 0)
(defvar *t-read* 0)
(setf (symbol-function 'lib::host-fs-open) (lambda (p l f) (declare (ignore p l f)) *t-open*)
      (symbol-function 'lib::host-fs-size) (lambda (h) (declare (ignore h)) *t-size*)
      (symbol-function 'lib::host-fs-read)
      (lambda (h ea n) (declare (ignore h)) (when (> *t-read* 0) (mem-write 32 ea #x5AFE5AFE :be)) (min *t-read* n)))

(setq *fmt-verbose* 0 *eeprom-size* 512)
(loop for (what open size read) in '(("no file" -1 0 0) ("a file of 32768 bytes" 3 32768 32768) ("an empty file" 3 0 0)
                                     ("not to be opened" -5 0 0) ("a folder of its name" -3 0 0)
                                     ("opened, the read fails" 3 32768 -5) ("opened, half of it read" 3 32768 16384))
      do (setq *t-open* open *t-size* size *t-read* read)
         (mem-write 32 +save-base+ #xFFFFFFFF :be)
         (let ((r (n64-saves-open)))
           (format t "~A: ~D, ~8,'0X~%" what r (mem-read 32 +save-base+ :be))))

(dolist (c '("ABCD" "####" "    " "AB/D" "A.:D"))
  (dotimes (i 4) (mem-write 8 (+ +save-base+ i) (char-code (char c i))))
  (format t "~S in a file's name: ~A~%" c (if (save-code-p +save-base+ 0) "yes" "no")))
(mem-write 32 +save-base+ 0 :be)
(format t "zeros: ~A~%" (if (save-code-p +save-base+ 1) "yes" "no"))
