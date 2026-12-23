;;;; spujobsrsp.lisp - blocks of the RSP through the program that takes jobs (src/rec/rspspu.lisp, RSP-SPU-JOBS).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As a kit does it: the shuffle tables and the program's bytes go to main memory, jobs copy them to the local store, and one
;;;; job runs the program on a page of state and one of DMEM. One SPU takes all the jobs, so what a job does not bring is the
;;;; job's before: a piece of the state that is missing from the ranges is seen, on the way in or on the way out. The judge is
;;;; the RSP's own step.

(in-package :rec)

(defconstant +jobs-line+ #x60000)
(defconstant +jobs-data+ #x61000)
(defconstant +jobs-state+ #x62000)
(defconstant +jobs-program+ #x00200000)
(defconstant +jobs-room+ #x00030000)

(defun jobs-page-out (at page) (dotimes (i 4096) (mem-write 8 (+ at i) (aref page i))))
(defun jobs-page (at) (let ((v (make-array 4096))) (dotimes (i 4096 v) (setf (aref v i) (mem-read 8 (+ at i))))))

(let* ((spu (isa.spu::make-spu)) (number 0) (at 0) (runs 0) (wrong nil) (outside 0) (*print-pretty* nil) (bytes (rsp-spu-jobs-code +spu-kit-to+)))
  (labels ((give (word)
             (mem-write 32 +jobs-line+ word)
             (dotimes (k 4000 (error "job ~X got no mark" word))
               (when (= (mem-read 32 (+ +jobs-line+ +rsp-spu-jobs-mark+)) word) (return))
               (isa.spu::spu-run spu 500))))
    (dotimes (i (floor bytes 4)) (isa.spu::spu-ls-store spu (+ +rsp-spu-jobs-at+ (* 4 i)) 4 (mem-read 32 (+ +spu-kit-to+ (* 4 i)))))
    (dotimes (i 64) (mem-write 32 (+ +jobs-line+ (* 4 i)) 0))
    (loop for a in (list +jobs-data+ +jobs-state+ +jobs-line+) for r from 3 do (setf (aref (isa.spu::spu-gpr spu) r) (ash a 64)))
    (isa.spu::spu-start spu +rsp-spu-jobs-at+)
    (loop for v in (list +spu-kit-to+ (rsp-spu-tables +spu-kit-to+) +rsp-spu-tables+) for k from 1 do (mem-write 32 (+ +jobs-line+ (* 4 k)) v))
    (give (rsp-spu-jobs-word (incf number) copy))
    (dotimes (b (length *spu-kit-sizes*))
      (let ((n (aref *spu-kit-sizes* b)))
        (when (= (mod b 7) 0)
          (let ((cpu (isa.mips::make-mips)))
            (spu-kit-fill cpu)
            (dotimes (i 1024) (mem-write 32 (+ isa.mips:+rsp-imem+ (* 4 i)) (if (< i n) (aref *spu-kit-words* (+ at i)) +rsp-break+)))
            (rsp-spu-program +jobs-program+ +jobs-room+)
            (rsp-spu-piece +jobs-program+ 0)
            (loop for v in (list (+ +jobs-program+ +rsp-spu-head+) (- (mem-read 32 (+ +jobs-program+ +rsp-spu-used+)) +spu-program+) +spu-program+) for k from 1
                  do (mem-write 32 (+ +jobs-line+ (* 4 k)) v))
            (give (rsp-spu-jobs-word (incf number) copy))
            (let ((state (spu-kit-cop0-in (copy-seq (isa.mips::rsp-state-page cpu)))))
              ;; how many may run, and marks where no job has anything to do
              (dotimes (k 4) (setf (aref state (+ (- +spu-line+ +spu-state+) k)) (ldb (byte 8 (* 8 (- 3 k))) n)))
              (loop for i from #x300 below #x340 do (setf (aref state i) (logand (+ i b) 255)))
              (jobs-page-out +jobs-state+ state) (jobs-page-out +jobs-data+ (isa.mips::rsp-dmem-page))
              (give (rsp-spu-jobs-word (incf number) run))
              (dotimes (i n) (isa.mips::rsp-step cpu))
              (let* ((s (jobs-page +jobs-state+)) (w (jobs-page +jobs-data+)) (f (append (spu-kit-fields s (isa.mips::rsp-state-page cpu)) (spu-kit-cop0-wrong s)))
                     (line (- +spu-line+ +spu-state+)) (why (aref s (+ line 7))) (ran (aref s (+ line 11))))
                (incf runs)
                (unless (loop for i from #x300 below #x340 always (= (aref s i) (aref state i))) (incf outside))
                (when (or f (spu-kit-window-p w (isa.mips::rsp-dmem-page)) (/= why +spu-stop-caller+) (/= ran n)) (push (list b n why ran f) wrong))))))
        (incf at n)))
    (format t "~D bytes for the jobs; ~D programs run as jobs: ~D wrong~{~%  ~S~}~%" bytes runs (length wrong) (reverse wrong))
    (format t "the state's pieces that go both ways: ~{~X to ~X~^, ~}~%" (loop for (from . to) in (spu-jobs-ranges (rsp-spu-reached)) append (list from to)))
    (format t "bytes between them changed: ~D times~%" outside)
    (give (rsp-spu-jobs-word (incf number) end))
    (isa.spu::spu-run spu 1000)
    (format t "the end: stopped with ~X~%" (isa.spu::spu-stop-code spu))))
