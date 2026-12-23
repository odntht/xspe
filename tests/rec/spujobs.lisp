;;;; spujobs.lisp - the program that takes jobs on an SPU (src/rec/spujobs.lisp) in the SPU's own executor, this file its caller.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Main memory is guest memory. A job is written as src/sys/n64/rspspu.lisp writes it, the SPU runs until its mark is
;;;; there, and every byte of the local store and of main memory that the job does not name has to be as before. Our MFC
;;;; does each command at once, so what only another order would break is not seen here: the commands of a job are printed.

(in-package :rec)

(defconstant +jobs-line+ #x20000)
(defconstant +jobs-data+ #x21000)
(defconstant +jobs-state+ #x22000)
(defconstant +jobs-from+ #x30000)
(defvar *jobs-seed* 7)
(defun jobs-random () (setq *jobs-seed* (logand (+ (* *jobs-seed* 1103515245) 12345) #x7FFFFFFF)) (logand (ash *jobs-seed* -8) 255))

(defvar *jobs-number* 0)
(defvar *jobs-kind-bits* 2)
(defun jobs-ask (spu kind &optional (a 0) (b 0) (c 0) (steps 20000))
  "the next job, KIND with three words -> the SPU's instructions until its mark, nil when it gives none"
  (let ((word (logior (ash (incf *jobs-number*) *jobs-kind-bits*) kind)) (n 0))
    (loop for v in (list a b c) for i from 1 do (mem-write 32 (+ +jobs-line+ (* 4 i)) v))
    (mem-write 32 +jobs-line+ word)
    (loop (when (= (mem-read 32 (+ +jobs-line+ 128)) word) (return n))
          (when (or (> n steps) (= (isa.spu::spu-status spu) isa.spu::+spu-stopped+)) (return nil))
          (incf n (isa.spu::spu-run spu 50)))))

(defun jobs-bytes (n) (let ((v (make-array n))) (dotimes (i n v) (setf (aref v i) (jobs-random)))))
(defun jobs-to-main (at v) (dotimes (i (length v)) (mem-write 8 (+ at i) (aref v i))))
(defun jobs-main (at n) (let ((v (make-array n))) (dotimes (i n v) (setf (aref v i) (mem-read 8 (+ at i))))))

;; the jobs of an RSP: a program copied in, or run with its data and state at fixed places
(defparameter *jobs-rsp*
  '(:at #x3F000 :own #x3F800 :given (data state line) :wait :line :queue line :mark (line 128)
    :kinds ((copy (:get (:word 3) (:word 1) (:word 2)))
            (run (:get 0 data 4096) (:get #x2000 state 4096) (:enter #x4000) (:put 0 data 4096) (:put #x2000 state 4096))
            (end (:leave #x102)))))
;; another device's: one kind alone does all, where from and how much in the entry, two ranges of one address
(defparameter *jobs-other*
  '(:at #x10000 :own #x3FC00 :given (table line) :wait :line :queue line :mark (line 128)
    :kinds ((run (:get #x8000 (:word 1) (:word 2)) (:get #x100 (table #x40) 64) (:get #x200 (table #x4000) 16)
                 (:enter #x8000) (:put #x200 (table #x4000) 16) (:put #x300 (:word 3) 32)))))

(defun jobs-channels (spu n)
  "N instructions of SPU, one by one -> what they wrote to the command channel and read from one that waits, in order"
  (let ((log nil))
    (dotimes (i n (reverse log))
      (let* ((w (loop with s = 0 for b below 4 do (setq s (logior (ash s 8) (aref (isa.spu::spu-ls spu) (+ (isa.spu::spu-pc spu) b)))) finally (return s)))
             (insn (find-if (lambda (i) (= (logand w (insn-mask i)) (insn-match i))) (isa-insn-list 'isa.spu::spu))) (ch (ldb (byte 7 7) w)))
        (cond ((and insn (string= (insn-name insn) "WRCH") (= ch isa.spu::+mfc-cmd+))
               (push (format nil "~X" (ldb (byte 32 96) (aref (isa.spu::spu-gpr spu) (ldb (byte 7 0) w)))) log))
              ((and insn (string= (insn-name insn) "RDCH")) (push (if (= ch isa.spu::+mfc-rdtagstat+) "wait" "line") log))
              ((and insn (string= (insn-name insn) "SYNC")) (push "sync" log))
              ((and insn (string= (insn-name insn) "STOP")) (push "stop" log))))
      (isa.spu::spu-run spu 1))))
(defun jobs-start (jobs given)
  "an SPU with the program of JOBS and the addresses GIVEN, run until it waits"
  (let ((words (spu-jobs-words jobs)) (spu (isa.spu::make-spu)))
    (format t "~D words for ~D kinds~%" (length words) (length (getf jobs :kinds)))
    (setq *jobs-number* 0)
    (dotimes (i 64) (mem-write 32 (+ +jobs-line+ (* 4 i)) 0))
    (isa.spu::spu-load-words spu words (getf jobs :at))
    (loop for a in given for r from 3 do (setf (aref (isa.spu::spu-gpr spu) r) (ash a 64)))
    (isa.spu::spu-start spu (getf jobs :at))
    (isa.spu::spu-run spu 2000)
    (format t "with no job it waits: ~A~%" (if (and (= (mem-read 32 (+ +jobs-line+ 128)) 0) (/= (isa.spu::spu-status spu) isa.spu::+spu-stopped+)) "yes" "NO"))
    spu))
(defun jobs-program (body)
  "BODY, instructions, then every register but r1 changed, and back: its bytes, a multiple of 16"
  (let* ((words (isa.spu::spu-assemble `(,@body ,@(loop for r from 2 to 127 collect `(isa.spu::il ,r -1)) (isa.spu::bi 0))))
         (v (make-array (logand (+ (* 4 (length words)) 15) -16) :initial-element 0)))
    (loop for w in words for i from 0 do (dotimes (b 4) (setf (aref v (+ (* 4 i) b)) (ldb (byte 8 (* 8 (- 3 b))) w))))
    v))
(defun jobs-word-at (v at) (loop with s = 0 for b below 4 do (setq s (logior (ash s 8) (aref v (+ at b)))) finally (return s)))
(defun jobs-added (v from to add)
  "V with its quadword at FROM, ADD to each word, at TO"
  (let ((w (copy-seq v)))
    (dotimes (k 4 w)
      (let ((x (ldb (byte 32 0) (+ add (jobs-word-at v (+ from (* 4 k)))))))
        (dotimes (b 4) (setf (aref w (+ to (* 4 k) b)) (ldb (byte 8 (* 8 (- 3 b))) x)))))))

(let* ((spu (jobs-start *jobs-rsp* (list +jobs-data+ +jobs-state+ +jobs-line+))) (ls (isa.spu::spu-ls spu)))
  ;; copies: a small one, one of a whole piece, one of many pieces and a rest
  (dolist (c '((#x5000 16) (#x3000 #x4000) (#x2C000 73472) (#x3010 #xC350)))
    (destructuring-bind (to n) c
      (let* ((n (logand (+ n 15) -16)) (v (jobs-bytes n)) (before (copy-seq ls)) (wrong 0))
        (jobs-to-main +jobs-from+ v)
        (let ((steps (jobs-ask spu 0 +jobs-from+ n to)))
          (dotimes (i (getf *jobs-rsp* :at))
            (unless (= (aref ls i) (if (and (<= to i) (< i (+ to n))) (aref v (- i to)) (aref before i))) (incf wrong)))
          (format t "a copy of ~D bytes to ~X: ~:[NO MARK~;~:*~D instructions~], ~D bytes wrong~%" n to steps wrong)))))
  (let ((program (jobs-program '((isa.spu::ila 40 #x2000) (isa.spu::lqd 41 0 40) (isa.spu::ai 41 41 1) (isa.spu::stqd 41 16 40)
                                 (isa.spu::il 42 0) (isa.spu::lqd 43 32 42) (isa.spu::ai 43 43 2) (isa.spu::stqd 43 48 42))))
        (data (jobs-bytes 4096)) (state (jobs-bytes 4096)))
    (jobs-to-main +jobs-from+ program)
    (jobs-ask spu 0 +jobs-from+ (length program) #x4000)
    (dotimes (round 2)
      (jobs-to-main +jobs-data+ data) (jobs-to-main +jobs-state+ state)
      (let ((steps (jobs-ask spu 1)))
        (format t "a run: ~:[NO MARK~;~:*~D instructions~], data ~A, state ~A~%" steps
                (if (equalp (jobs-main +jobs-data+ 4096) (jobs-added data 32 48 2)) "right" "WRONG")
                (if (equalp (jobs-main +jobs-state+ 4096) (jobs-added state 0 16 1)) "right" "WRONG"))))
    (mem-write 32 +jobs-line+ (logior (ash (incf *jobs-number*) 2) 1))
    (format t "a run's commands: ~{~A~^ ~}~%" (remove "D0" (remove "line" (jobs-channels spu 400) :test #'string=) :test #'string=)))
  (format t "a kind that is none gets no mark: ~A~%" (if (jobs-ask spu 3 0 0 0 4000) "NO" "yes"))
  (format t "and the next job is taken: ~A~%" (if (jobs-ask spu 0 +jobs-from+ 16 #x5000) "yes" "NO"))
  (format t "the end: ~:[NO MARK~;~:*~D instructions~], " (jobs-ask spu 2))
  (isa.spu::spu-run spu 1000)
  (format t "stopped with ~X~%" (isa.spu::spu-stop-code spu)))

(let* ((spu (jobs-start *jobs-other* (list +jobs-data+ +jobs-line+))) (table (jobs-bytes #x4010))
       (program (jobs-program '((isa.spu::ila 40 #x100) (isa.spu::lqd 41 16 40) (isa.spu::ai 41 41 1) (isa.spu::stqd 41 512 40)
                                (isa.spu::lqd 43 256 40) (isa.spu::ai 43 43 3) (isa.spu::stqd 43 256 40) (isa.spu::stqd 43 528 40)))))
  (jobs-to-main +jobs-data+ table) (jobs-to-main +jobs-from+ program)
  (let* ((steps (progn (setq *jobs-kind-bits* 0) (jobs-ask spu 0 +jobs-from+ (length program) #x40000))) (out (jobs-main #x40000 32)))
    (format t "another device's job: ~:[NO MARK~;~:*~D instructions~], put ~A, its table ~A~%" steps
            (if (and (= (jobs-word-at out 0) (ldb (byte 32 0) (1+ (jobs-word-at table #x50)))) (= (jobs-word-at out 16) (ldb (byte 32 0) (+ 3 (jobs-word-at table #x4000))))) "right" "WRONG")
            (if (equalp (jobs-main +jobs-data+ #x4010) (jobs-added table #x4000 #x4000 3)) "right" "WRONG"))))
