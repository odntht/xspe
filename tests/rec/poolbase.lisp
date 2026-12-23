;;;; poolbase.lisp - the register that points into a block's constants (src/rec/emit.lisp, REC-CHOOSE-POOL-BASE).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A block that adds N constants to one register, two reads each, run on the CPU: its result against the sum, and
;;;; how long its code is with that register and without one. The constants past the sixteenth are out of a byte's
;;;; reach and stay [rip + d]. Then when a block takes the register: by the reads its first pass counted, and never
;;;; where an instruction may take every scratch register, nor ahead of time.
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.spu :rec))

(define-rec-space spu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *pb-plans*
    (let ((tile (or (isel::x86-tile-of 'isa.x86::vpaddd.xmm.xmm.xmm/m128) (error "poolbase: no tile"))))
      (list (list 'isa.spu::a
                  (list 1 nil
                        (list (cons '(:gpr isa.spu::rt)
                                    (list :op 'isa.x86::vpaddd.xmm.xmm.xmm/m128 (getf tile :rkind) (getf tile :okinds)
                                          '(:leaf (:reg isa.spu::ra)) '(:leaf (:reg isa.spu::rb)))))
                        nil))))))

(define-entry pb-step "pb_step" (cpu insn)
  (declare (type spu cpu) (type u32 insn) (ignore cpu insn))
  0)

(defun rec-step-address (insn)
  (declare (type u32 insn) (ignore insn))
  (entry-address pb-step))

(define-rec-emitters :spu :isa spu :prefix rec :decode spu-decode :plans *pb-plans*)

(defhost host-code-run ((entry u32) (cpu spu)) u32
  (declare (ignore entry cpu))
  0)

(declaim (type u32 *fails*))
(defparameter *fails* 0)
(defparameter *cpu* (make-spu))

(defun pb-lane (k)
  "constant K, the same in its four lanes"
  (declare (type u32 k))
  (wrap 32 (* (+ k 1) #x01010107)))

(defun pb-const (k)
  (declare (type u32 k))
  (let ((v (pb-lane k)))
    (declare (type u32 v))
    (logior v (ash (the u64 v) 32))))

(defun pb-choose (reads temps)
  "a block's register for its constants after a first pass that counted READS of them and TEMPS scratch registers"
  (declare (type u32 reads) (type u8 temps))
  (rec-begin)
  (rec-vbegin-block)
  (dotimes (g *rec-gprs*) (setf (aref *rec-alias* g) 255 (aref *rec-uses* g) 0))
  (setq *rec-temps-max* temps *rec-pool-reads* reads)
  (rec-choose-hot)
  *rec-pool-base*)

(defun pb-block (n reads)
  "N constants added twice each to r1, into r2, the block's first pass having counted READS -> the code's bytes, its
   pool left out"
  (declare (type u32 n reads))
  (pb-choose reads 2)
  (let ((entry (rec-emit-prologue)) (start 0) (bytes 0))
    (declare (type u32 entry start bytes))
    (rec-begin-insn)
    (setq *rec-insn-pc* #x100 *rec-insn-index* 0 start *rec-pos*)
    (rec-x86-ctx (rec-vmove-form :load) 1 (rec-gpr-off 1))
    (dotimes (k n)
      (rec-x86-pool (rec-vform vpaddd.xmm.xmm.xmm/m128) 1 (pb-const k) (pb-const k) 1 0 0)
      ;; one with an immediate after the address: the constant's lanes in another order are the same
      (rec-x86-pool (rec-vform vpshufd.xmm.xmm/m128.imm8) 2 (pb-const k) (pb-const k) 0 #x1B 1)
      (rec-x86 (rec-vform vpaddd.xmm.xmm.xmm/m128) 1 2 1 0))
    (rec-x86-ctx (rec-vmove-form :store) 1 (rec-gpr-off 2))
    (setq bytes (- *rec-pos* start))
    (rec-emit-end-exit #x104 1 nil)
    (rec-flush-tcold)
    (rec-emit-end-tail)
    (setf (aref (spu-gpr *cpu*) 1) #x00000001000000020000000300000004 (aref (spu-gpr *cpu*) 2) 0)
    (host-code-run (+ (host-code-commit *rec-code* *rec-pos*) entry) *cpu*)
    (let ((sum 0) (got (aref (spu-gpr *cpu*) 2)))
      (declare (type u32 sum) (type u128 got))
      (dotimes (k n) (setq sum (wrap 32 (+ sum (* 2 (pb-lane k))))))
      (dotimes (l 4)
        (unless (= (ldb (byte 32 (* 32 l)) got) (wrap 32 (+ sum (- 4 l))))
          (setq *fails* (+ *fails* 1))
          (host-write-string "FAIL ") (host-write-udec n) (host-write-string " constants, lane ") (host-write-udec l)
          (host-newline))))
    bytes))

(defun pb-say (n)
  (declare (type u32 n))
  (host-write-udec n) (host-write-string " constants read twice: ") (host-write-udec (pb-block n 0))
  (host-write-string " bytes, with the register ") (host-write-udec (pb-block n (* 2 n))) (host-newline)
  nil)

(defun pb-say-choice (what reg)
  (declare (type string what) (type u8 reg))
  (host-write-string what)
  (host-write-string (cond ((= reg +no-reg+) "none") ((= reg 5) "rbp") ((= reg 3) "rbx") (t "ANOTHER"))) (host-newline)
  nil)

(define-entry main "main" ()
  (host-code-reset)
  (pb-say 2)
  (pb-say 8)
  (pb-say 16)
  (pb-say 24)
  (pb-say-choice "3 reads: " (pb-choose 3 2))
  (pb-say-choice "4 reads: " (pb-choose 4 2))
  (pb-say-choice "4 reads, 7 scratch registers taken: " (pb-choose 4 7))
  (pb-say-choice "40 reads, all 8 taken: " (pb-choose 40 8))
  (setq *rec-aot* 1)
  (pb-say-choice "40 reads ahead of time: " (pb-choose 40 2))
  (setq *rec-aot* 0)
  (host-write-string "failures ") (host-write-udec *fails*) (host-newline)
  *fails*)
#-ctil (main)
