;;;; shortwords.lisp - an EVEX form written as its shorter VEX word (src/isa/x86/shortwords.lisp, REC-SHORT-FORM).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every pair of the description is written twice into one block and run on the CPU: by the encoder as the EVEX
;;;; word, and by the recompiler's emitters, which take the shorter one. Both start from the same registers, and all
;;;; three registers the forms name are compared after each: with a register r/m, with memory (the EVEX word reads
;;;; the state, the other one the block's pool, so the pool's displacement is counted from the word written, with and
;;;; without an immediate after it), and with memory written. Then a branch over such words, taken and not; and the
;;;; cases that must keep the EVEX word: a register from 16 on, and a host without the VEX words' features.
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.spu :rec))

(define-rec-space spu)

;; one plan by hand, so that the emitters and the block around them are a guest's own
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *sw-plans*
    (let ((tile (or (isel::x86-tile-of 'isa.x86::vpaddd.xmm.xmm.xmm/m128~2) (error "shortwords: no tile"))))
      (list (list 'isa.spu::a
                  (list 1 nil
                        (list (cons '(:gpr isa.spu::rt)
                                    (list :op 'isa.x86::vpaddd.xmm.xmm.xmm/m128~2 (getf tile :rkind) (getf tile :okinds)
                                          '(:leaf (:reg isa.spu::ra)) '(:leaf (:reg isa.spu::rb)))))
                        nil))))))

(define-entry sw-step "sw_step" (cpu insn)
  (declare (type spu cpu) (type u32 insn) (ignore cpu insn))
  0)

(defun rec-step-address (insn)
  (declare (type u32 insn) (ignore insn))
  (entry-address sw-step))

(define-rec-emitters :spu :isa spu :prefix rec :decode spu-decode :plans *sw-plans*)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun sw-rows ()
    "for each pair of 128-bit vectors alone: the EVEX form's index, the VEX one's, the immediate's bytes, whether the form
     names REG and VVVV, and what its r/m may be: 0 a register, 1 memory read, 2 memory written, 4 more where it
     is memory alone"
    (loop for (evex vex . operands) in (isel:x86-short-words)
          for f = (isa.x86::x86-form-named evex)
          for e = (x86f-enc f)
          for rm = (find :rm (x86f-operands f) :key #'second)
          when (and (<= (x86f-vlen f) 128)
                    (every (lambda (c) (member c '(0 2)))
                           (list (isa.x86::x86e isa.x86::regcls e) (isa.x86::x86e isa.x86::rmcls e)
                                 (isa.x86::x86e isa.x86::vvvvcls e))))
            collect (list (x86f-index f) (x86f-index (isa.x86::x86-form-named vex))
                          (isa.x86::x86e isa.x86::imm e)
                          (if (= (isa.x86::x86e isa.x86::modrm e) 9) 1 0)
                          (if (= (isa.x86::x86e isa.x86::vvvvcls e) 0) 0 1)
                          (+ (* 4 (isa.x86::x86e isa.x86::rmmem e))
                             (cond ((or (eq operands :registers) (not (or (member :mem rm) (eq (third rm) 'isa.x86::mem)))) 0)
                                   ((eq (fifth rm) :r) 1)
                                   (t 2)))))))

(defmacro define-sw-rows ()
  (let ((rows (sw-rows)))
    `(progn
       (defconstant +sw-rows+ ,(length rows))
       (defconstant +sw-pairs+ ,(length (isel:x86-short-words)))
       (declaim (type (simple-array (unsigned-byte 16) (,(* 6 (length rows)))) *sw-rows*))
       (defparameter *sw-rows* (make-array ,(* 6 (length rows)) :element-type '(unsigned-byte 16)
                                                               :initial-contents ',(apply #'append rows))))))
(define-sw-rows)

(defmacro sw-say-left ()
  "the EVEX forms that have no shorter word, counted by the reason"
  (let ((counts nil))
    (dolist (l (nth-value 1 (isel:x86-short-words)))
      (let ((c (assoc (cdr l) counts :test #'string=)))
        (if c (setf (cdr c) (1+ (cdr c))) (push (cons (cdr l) 1) counts))))
    `(progn ,@(loop for (why . n) in (sort counts (lambda (a b) (string< (car a) (car b))))
                    append `((host-write-string ,(format nil "  ~D left: ~A" n why)) (host-newline)))
            nil)))

(defhost host-code-run ((entry u32) (cpu spu)) u32
  (declare (ignore entry cpu))
  0)

(declaim (type u32 *fails* *long* *short*))
(defparameter *fails* 0)
(defparameter *long* 0 "the bytes of the EVEX words written")
(defparameter *short* 0 "the bytes of the words the recompiler wrote for them")
(defparameter *cpu* (make-spu))

(defun sw-fail (what row)
  (declare (type string what) (type u32 row))
  (setq *fails* (+ *fails* 1))
  (host-write-string "FAIL ") (host-write-string what) (host-write-string ": form ")
  (host-write-udec (aref *sw-rows* (* 6 row))) (host-newline)
  nil)

(defun sw-value (set k)
  "register K's value (1 to 3) in input set SET: whole numbers, floats of both widths, small and special values"
  (declare (type u32 set k))
  (let ((hi 0) (lo 0))
    (declare (type u64 hi lo))
    (case set
      (0 (setq hi (wrap 64 (* k #x0123456789ABCDEF)) lo (wrap 64 (* k #xFEDCBA9876543211))))
      (1 (setq hi (+ #x3FF0000000000000 (ash k 50)) lo (- #xC010000000000000 (ash k 49))))
      (2 (setq hi (logior (ash (+ #x3F800000 (ash k 21)) 32) (- #xC0400000 (ash k 20)))
               lo (logior (ash (+ #x00000001 k) 32) (+ #x7F800000 (- k 1)))))
      (t (setq hi (ash k 3) lo (+ k 61))))
    (logior (ash (the u128 hi) 64) lo)))

(defun sw-load ()
  (dotimes (i 3) (rec-x86-ctx (rec-vmove-form :load) (+ i 1) (rec-gpr-off (+ i 1))))
  nil)

(defun sw-store (g)
  (declare (type u32 g))
  (dotimes (i 3) (rec-x86-ctx (rec-vmove-form :store) (+ i 1) (rec-gpr-off (+ g i))))
  nil)

(defun sw-begin ()
  "a block begins: where its entry is"
  (rec-begin)
  (rec-vbegin-block)
  (dotimes (g *rec-gprs*) (setf (aref *rec-alias* g) 255 (aref *rec-uses* g) 0))
  (setq *rec-temps-max* 0)
  (rec-choose-vhot)
  (let ((e (rec-emit-prologue)))
    (rec-begin-insn)
    (setq *rec-insn-pc* #x100 *rec-insn-index* 0)
    e))

(defun sw-run (entry)
  "the block's end and its pool, then the block run on *CPU*"
  (declare (type u32 entry))
  (rec-emit-end-exit #x104 1 nil)
  (rec-flush-tcold)
  (rec-emit-end-tail)
  (host-code-run (+ (host-code-commit *rec-code* *rec-pos*) entry) *cpu*)
  nil)

(defun sw-pair (row set mem)
  "row ROW's form on input set SET in both words, its r/m a register (MEM 0) or memory (1)"
  (declare (type u32 row set mem))
  (let* ((form (aref *sw-rows* (* 6 row))) (vex (aref *sw-rows* (+ (* 6 row) 1))) (ib (aref *sw-rows* (+ (* 6 row) 2)))
         (reg (aref *sw-rows* (+ (* 6 row) 3))) (vvvv (* 3 (aref *sw-rows* (+ (* 6 row) 4))))
         (kind (logand (aref *sw-rows* (+ (* 6 row) 5)) 3))
         (imm (if (= ib 0) 0 (case set (0 5) (1 27) (2 63) (t 200))))
         (v2 (sw-value set 2)) (entry (sw-begin)) (at 0) (n 0))
    (declare (type u32 form vex ib reg vvvv kind imm entry at n) (type u128 v2))
    (dotimes (i 3) (setf (aref (spu-gpr *cpu*) (+ i 1)) (sw-value set (+ i 1))))
    (setf (aref (spu-gpr *cpu*) 10) 0 (aref (spu-gpr *cpu*) 11) 0)
    (sw-load)
    (setq at *rec-pos*)
    (setq *rec-pos* (if (= mem 0)
                        (x86-emit *rec-code* *rec-pos* form reg 2 vvvv imm)
                        (x86-emit-mem *rec-code* *rec-pos* form reg (rec-reg :context) 16 1
                                      (rec-gpr-off (if (= kind 2) 10 2)) vvvv imm)))
    (setq n (- *rec-pos* at) *long* (+ *long* n))
    (sw-store 4)
    (sw-load)
    (setq at *rec-pos*)
    (cond ((= mem 0) (rec-x86 form reg 2 vvvv imm))
          ((= kind 2) (rec-emit-m form reg (rec-reg :context) 16 1 (rec-gpr-off 11) vvvv imm))
          (t (rec-x86-pool form reg (ldb (byte 64 64) v2) (ldb (byte 64 0) v2) vvvv imm ib)))
    (let ((m (- *rec-pos* at)))
      (declare (type u32 m))
      (setq *short* (+ *short* m))
      (unless (< m n) (sw-fail "no shorter word" row))
      ;; the encoder's own bytes for the VEX form, beside it (the pool's displacement is written at the end)
      (if (= mem 0)
          (x86-emit *rec-code* *rec-pos* vex reg 2 vvvv imm)
          (x86-emit-mem *rec-code* *rec-pos* vex reg (if (= kind 2) (rec-reg :context) 16) 16 1
                        (if (= kind 2) (rec-gpr-off 11) 0) vvvv imm))
      (dotimes (i m)
        (unless (= (aref *rec-code* (+ at i)) (aref *rec-code* (+ at m i))) (sw-fail "not the VEX form" row))))
    (sw-store 7)
    (sw-run entry)
    (dotimes (i 3)
      (unless (= (aref (spu-gpr *cpu*) (+ i 4)) (aref (spu-gpr *cpu*) (+ i 7))) (sw-fail "another result" row)))
    (unless (= (aref (spu-gpr *cpu*) 10) (aref (spu-gpr *cpu*) 11)) (sw-fail "another store" row)))
  nil)

(defun sw-branch (taken)
  "a branch over three shorter words, one with an immediate and one with the pool: r4 is what they make of r1, or r1"
  (declare (type u32 taken))
  (let ((entry (sw-begin)) (at 0))
    (declare (type u32 entry at))
    (dotimes (i 3) (setf (aref (spu-gpr *cpu*) (+ i 1)) (sw-value 0 (+ i 1))))
    (setf (aref (spu-gpr *cpu*) 5) taken)
    (sw-load)
    (rec-x86-ctx (rec-glue :load 32) 0 (rec-gpr-off 5))
    (rec-x86 (rec-form test.r/m32.r32) 0 0 0 0)
    (rec-x86 (rec-form jne.rel32) 0 0 0 0)
    (setq at *rec-pos*)
    (rec-x86 (rec-vform vpsllq.xmm.xmm/m128.imm8) 0 1 1 8)
    (rec-x86-pool (rec-vform vpandq.xmm.xmm.xmm/m128) 1 #xFFFF 0 1 0 0)
    (rec-x86 (rec-vform vporq.xmm.xmm.xmm/m128) 1 2 1 0)
    (rec-patch-rel32 at)
    (sw-store 4)
    (sw-run entry)
    (let* ((v1 (sw-value 0 1)) (v2 (sw-value 0 2)) (got (aref (spu-gpr *cpu*) 4))
           (want (if (= taken 0)
                     (logior (ash (the u128 (logand (ash (ldb (byte 64 64) v1) 8) #xFFFF)) 64) v2)
                     v1)))
      (declare (type u128 v1 v2 got want))
      (host-write-string (if (= taken 0) "branch not taken: " "branch taken: "))
      (host-write-string (if (= got want) "right" "WRONG")) (host-newline)))
  nil)

(defmacro sw-feature (kw) "KW's bit in *REC-HOST-FEATURES*" (ash 1 (rec-x86-feature-bit kw)))

(defun sw-length (reg rm vvvv)
  "the bytes the recompiler writes for VPANDQ with these registers"
  (declare (type u8 reg rm vvvv))
  (setq *rec-pos* 0)
  (rec-x86 (rec-vform vpandq.xmm.xmm.xmm/m128) reg rm vvvv 0)
  *rec-pos*)

(define-entry main "main" ()
  (host-code-reset)
  (host-write-udec +sw-pairs+) (host-write-string " pairs, ") (host-write-udec +sw-rows+)
  (host-write-string " of 128-bit vectors alone") (host-newline)
  (sw-say-left)
  (let ((read 0) (written 0) (imm 0))
    (declare (type u32 read written imm))
    (dotimes (row +sw-rows+)
      (let* ((of (aref *sw-rows* (+ (* 6 row) 5))) (kind (logand of 3)))
        (declare (type u32 of kind))
        (when (/= (aref *sw-rows* (+ (* 6 row) 2)) 0) (setq imm (+ imm 1)))
        (when (= kind 1) (setq read (+ read 1)))
        (when (= kind 2) (setq written (+ written 1)))
        (dotimes (set 4)
          (when (< of 4) (sw-pair row set 0))
          (when (/= kind 0) (sw-pair row set 1)))))
    (host-write-udec imm) (host-write-string " with an immediate, ") (host-write-udec read)
    (host-write-string " that read memory, ") (host-write-udec written) (host-write-string " that write it")
    (host-newline))
  (host-write-string "EVEX words ") (host-write-udec *long*) (host-write-string " bytes, written ")
  (host-write-udec *short*) (host-newline)
  (sw-branch 0)
  (sw-branch 1)
  (host-write-string "VPANDQ in bytes: xmm1 to 3 ") (host-write-udec (sw-length 1 2 3))
  (host-write-string ", r/m xmm9 ") (host-write-udec (sw-length 1 9 3))
  (host-write-string ", xmm16 as each operand ") (host-write-udec (sw-length 16 2 3))
  (host-write-string " ") (host-write-udec (sw-length 1 16 3))
  (host-write-string " ") (host-write-udec (sw-length 1 2 16))
  (let ((all *rec-host-features*))
    (declare (type u64 all))
    (setq *rec-host-features* (logandc2 all (sw-feature :avx2)))
    (host-write-string ", without AVX2 ") (host-write-udec (sw-length 1 2 3)) (host-newline)
    (setq *rec-host-features* all))
  (host-write-string "failures ") (host-write-udec *fails*) (host-newline)
  *fails*)
#-ctil (main)
