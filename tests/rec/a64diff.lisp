;; A64 recompiled (src/rec/a64x86.lisp) against its interpreter: random
;; programs of straight code run by a64-run and by rec-run from the same
;; state must end in the same state, with the same instructions counted.
;; Lowered to C (tests/rec/tests.cmake) the blocks are real x86-64 code,
;; reading and writing the wide space at its base.
;;
;; The programs: the instructions of *DRAWN-NAMES* (a fixed list, not the plans a build has), forward
;; branches of 1 to 4 words (B, B.cond, BL, CBZ, CBNZ, TBZ, TBNZ), and others
;; the blocks call the interpreter for; the loads and stores at X28 (unsigned,
;; unscaled, signed offsets; X25, a small index no instruction writes, as a
;; register's offset) or X27 (pre and post-indexed, by small amounts upward),
;; which hold the data's address and which no instruction writes but those
;; that write X27 back, so every store stays in the data; the literal loads
;; read the code around the program; random register fields (31,
;; the zero register or the SP, among them, and equal fields), random
;; immediates, random flags. An Advanced SIMD form's fields are drawn until
;; a variant of its plan takes them (the plans' guards fixed in *DRAWN-GUARDS*) (an arrangement the instruction has not
;; is undefined, and would end the program there); V0-V31 start with random
;; halves and are part of the state compared, as FPSR is. Each program ends
;; with a BRK, which stops both runs with the pc on it. Each runs whole,
;; again through the cells its first run filled (linked blocks), and with a
;; budget that cuts blocks.
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +org+ #x8000000 "the code's address"))
(defconstant +data+ #x9000000 "the data's address (X28, X27)")
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +index+ 25 "the register a register's offset is in: a small one no instruction writes"))
(defconstant +data-words+ 4096 "the data's words: 16 KiB, past the most X27 moves up in a program")
(defconstant +nrandom+ 40)
(defconstant +rlen+ 48)
(defconstant +none+ #xFFFFFFFFFFFFFFFF "no stop address")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261207)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
    (mod (ash *seed* -24) n))
  (defun lcg64 () (logior (ash (lcg (ash 1 32)) 32) (lcg (ash 1 32))))

  ;; the instructions the programs draw, and those the blocks call the interpreter for: a64plans.lisp,
  ;; whose plans of them (every one searched, sampled and proved) the recompiler under test takes
  (defparameter *other-names* isel::*a64diff-other*)
  (defparameter *drawn-names* isel::*a64diff-drawn*)

  (defvar *a64-names* nil "A64-NAMES, once made")
  (defun a64-names ()
    "the instructions of straight code: those that branch or raise (A64-ENDS-BLOCK-P) only as the
     program's branches (RANDOM-BRANCH) and its end; made once (each A64-ENDS-BLOCK-P reads an
     instruction's semantics whole, and every random instruction asks for the list)"
    (or *a64-names*
        (setq *a64-names*
              (remove-if (lambda (n) (a64-ends-block-p (find-insn 'isa.a64::a64 (intern n :isa.a64))))
                         (append *drawn-names* *other-names*)))))

  (defparameter *dest-regs* '(0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 26 29 30 31)
    "the registers an instruction may write: all but X27 and X28, the data's bases, and X25, an index")

  (defun field-value (insn n w)
    "a random value of field N (W bits) of INSN"
    (let* ((name (symbol-name (insn-name insn)))
           (back (or (search "-POST" name) (search "-PRE" name)))
           ;; (an Advanced SIMD name's -REG is its form of two registers, not a register's offset)
           (mem (and (not (search "ADVSIMD" name))
                     (or back (search "-UIMM" name) (search "-UNSCALED" name) (search "-REG" name)
                         (search "-OFF" name) (search "LDNP" name) (search "STNP" name)))))
      (cond ((and mem (string= n "RN")) (if back 27 28))
            ((and mem (string= n "RM")) +index+)
            ((and mem (string= n "OPTION")) (nth (lcg 4) '(2 3 6 7)))
            ((and mem (string= n "IMM12")) (lcg 64))
            ((and mem (string= n "IMM9")) (lcg 32))
            ((and mem (string= n "IMM7")) (lcg 16))
            ((member n '("RD" "RT" "RT2") :test #'string=) (nth (lcg (length *dest-regs*)) *dest-regs*))
            ((member n '("RN" "RM" "RA") :test #'string=) (if (= (lcg 6) 0) 31 (lcg 31)))
            ;; no encoding a decode makes undefined (int.lisp, move.lisp): no ROR of an arithmetic
            ;; shift, no shift of 32 or more in a 32-bit form, no bitfield of the other width, no
            ;; MOVZ/MOVN/MOVK of a halfword past a 32-bit form's
            ((string= n "SHIFT") (if (search "-LOG-" name) (lcg 4) (lcg 3)))
            ((member n '("IMM6" "IMMR" "IMMS") :test #'string=) (lcg (if (search "-64" name) 64 32)))
            ((string= n "N") (if (search "-64" name) 1 0))
            ((string= n "HW") (lcg (if (search "-64" name) 4 2)))
            ((string= n "IMM3") (lcg 5))
            (t (lcg (ash 1 w))))))

  (defparameter *drawn-guards*
    '(
     ("ABS-ADVSIMD-INT-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("ADD-ADVSIMD" . (((eql isa.a64::size '3))))
     ("ADD-ADVSIMD-SINGLE-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("ADDP-ADVSIMD-PAIR" . (((= isa.a64::size 3))))
     ("ADDV-ADVSIMD" . (((= isa.a64::q 0) (not (if (= isa.a64::size 2) (= isa.a64::q 0) nil)) (or (if (= isa.a64::size 2) (= isa.a64::q 0) nil) (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (not (if (= isa.a64::size 2) (= isa.a64::q 0) nil)) (or (if (= isa.a64::size 2) (= isa.a64::q 0) nil) (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("AND-ADVSIMD" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("BIC-ADVSIMD-REG" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("BIF-ADVSIMD" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("BIT-ADVSIMD" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("BSL-ADVSIMD" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("CLZ-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)) (or (not (and (not (eql isa.a64::size '0)))) (not (eql isa.a64::size '1)))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)) (or (not (and (not (eql isa.a64::size '0)))) (not (eql isa.a64::size '1))))))
     ("CMEQ-ADVSIMD-REG" . (((eql isa.a64::size '3))))
     ("CMEQ-ADVSIMD-REG-BITWISE-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMEQ-ADVSIMD-ZERO" . (((eql isa.a64::size '3))))
     ("CMEQ-ADVSIMD-ZERO-BULK-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMGE-ADVSIMD-REG" . (((eql isa.a64::size '3))))
     ("CMGE-ADVSIMD-REG-INT-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMGE-ADVSIMD-ZERO" . (((eql isa.a64::size '3))))
     ("CMGE-ADVSIMD-ZERO-BULK-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMGT-ADVSIMD-REG" . (((eql isa.a64::size '3))))
     ("CMGT-ADVSIMD-REG-INT-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMGT-ADVSIMD-ZERO" . (((eql isa.a64::size '3))))
     ("CMGT-ADVSIMD-ZERO-BULK-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMHI-ADVSIMD" . (((eql isa.a64::size '3))))
     ("CMHI-ADVSIMD-INT-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMHS-ADVSIMD" . (((eql isa.a64::size '3))))
     ("CMHS-ADVSIMD-INT-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMLE-ADVSIMD" . (((eql isa.a64::size '3))))
     ("CMLE-ADVSIMD-BULK-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMLT-ADVSIMD" . (((eql isa.a64::size '3))))
     ("CMLT-ADVSIMD-LESSTHAN-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CMTST-ADVSIMD" . (((eql isa.a64::size '3))))
     ("CMTST-ADVSIMD-BITWISE-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("CNT-ADVSIMD" . (((= isa.a64::q 0) (eql isa.a64::size '0)) ((= isa.a64::q 1) (eql isa.a64::size '0))))
     ("DUP-ADVSIMD-GEN" . (((= isa.a64::q 0) (/= isa.a64::rn 31) (or (= (bit-field isa.a64::imm5 0 1) 1) (= (bit-field isa.a64::imm5 0 2) 2) (= (bit-field isa.a64::imm5 0 3) 4))) ((= isa.a64::q 1) (/= isa.a64::rn 31) (or (= (bit-field isa.a64::imm5 0 1) 1) (= (bit-field isa.a64::imm5 0 2) 2) (= (bit-field isa.a64::imm5 0 3) 4) (= (bit-field isa.a64::imm5 0 4) 8))) ((= isa.a64::rn 31) (= isa.a64::q 0) (or (= (bit-field isa.a64::imm5 0 1) 1) (= (bit-field isa.a64::imm5 0 2) 2) (= (bit-field isa.a64::imm5 0 3) 4)))))
     ("EOR-ADVSIMD" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("FABS-ADVSIMD" . (((= isa.a64::q 0) (= isa.a64::sz 0)) ((= isa.a64::q 1) (= isa.a64::sz 0))))
     ("FNEG-ADVSIMD" . (((= isa.a64::q 0) (= isa.a64::sz 0)) ((= isa.a64::q 1) (= isa.a64::sz 0))))
     ("MLA-ADVSIMD-VEC" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("MLS-ADVSIMD-VEC" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("MUL-ADVSIMD-VEC" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("NEG-ADVSIMD" . (((eql isa.a64::size '3))))
     ("NEG-ADVSIMD-INT-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("NOT-ADVSIMD" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("ORN-ADVSIMD" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("ORR-ADVSIMD-REG" . (((= isa.a64::q 0)) ((= isa.a64::q 1))))
     ("REV16-ADVSIMD" . (((= isa.a64::q 0) (eql isa.a64::size '0)) ((= isa.a64::q 1) (eql isa.a64::size '0))))
     ("REV32-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1)) (eql isa.a64::size '0)) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1)) (eql isa.a64::size '0))))
     ("REV64-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (eql isa.a64::size '0)) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (eql isa.a64::size '0))))
     ("SABA-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("SABD-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("SADALP-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("SADDLP-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("SHADD-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("SHL-ADVSIMD-LEFT-SIMD" . (((= isa.a64::q 0) (not (= (bit-at isa.a64::immh 3) 1)) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)))) (= (bit-at isa.a64::immh 1) 1))) ((= isa.a64::q 1) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)) (not (= (bit-at isa.a64::immh 3) 1)))) (= (bit-at isa.a64::immh 1) 1)))))
     ("SHSUB-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("SLI-ADVSIMD-INSERT-SIMD" . (((= isa.a64::q 0) (not (= (bit-at isa.a64::immh 3) 1)) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)))) (= (bit-at isa.a64::immh 1) 1))) ((= isa.a64::q 1) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)) (not (= (bit-at isa.a64::immh 3) 1)))) (= (bit-at isa.a64::immh 1) 1)))))
     ("SMAX-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("SMIN-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("SRHADD-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("SRI-ADVSIMD-INSERT-SIMD" . (((= isa.a64::q 0) (not (= (bit-at isa.a64::immh 3) 1)) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)))) (= (bit-at isa.a64::immh 1) 1))) ((= isa.a64::q 1) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)) (not (= (bit-at isa.a64::immh 3) 1)))) (= (bit-at isa.a64::immh 1) 1)))))
     ("SSHR-ADVSIMD-RIGHT-SIMD" . (((= isa.a64::q 0) (not (= (bit-at isa.a64::immh 3) 1)) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)))) (= (bit-at isa.a64::immh 1) 1))) ((= isa.a64::q 1) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)) (not (= (bit-at isa.a64::immh 3) 1)))) (= (bit-at isa.a64::immh 1) 1)))))
     ("SSRA-ADVSIMD-RIGHT-SIMD" . (((= isa.a64::q 0) (not (= (bit-at isa.a64::immh 3) 1)) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)))) (= (bit-at isa.a64::immh 1) 1))) ((= isa.a64::q 1) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)) (not (= (bit-at isa.a64::immh 3) 1)))) (= (bit-at isa.a64::immh 1) 1)))))
     ("SUB-ADVSIMD" . (((eql isa.a64::size '3))))
     ("SUB-ADVSIMD-SINGLE-SIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)))))
     ("TRN1-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (eql isa.a64::size '0)) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)) (eql isa.a64::size '0))))
     ("TRN2-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (eql isa.a64::size '0)) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2) (eql isa.a64::size '3)) (eql isa.a64::size '0))))
     ("UABA-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("UABD-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("UADALP-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("UADDLP-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("UADDLV-ADVSIMD" . (((= isa.a64::q 0) (not (if (= isa.a64::size 2) (= isa.a64::q 0) nil)) (or (if (= isa.a64::size 2) (= isa.a64::q 0) nil) (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (not (if (= isa.a64::size 2) (= isa.a64::q 0) nil)) (or (if (= isa.a64::size 2) (= isa.a64::q 0) nil) (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("UHADD-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("UHSUB-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (not (eql isa.a64::size '0)))))
     ("UMAX-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("UMIN-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)))))
     ("URHADD-ADVSIMD" . (((= isa.a64::q 0) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (or (not (and (not (eql isa.a64::size '0)))) (eql isa.a64::size '1))) ((= isa.a64::q 1) (or (eql isa.a64::size '0) (eql isa.a64::size '1) (eql isa.a64::size '2)) (or (not (and (not (eql isa.a64::size '0)))) (eql isa.a64::size '1)))))
     ("USHR-ADVSIMD-RIGHT-SIMD" . (((= isa.a64::q 0) (not (= (bit-at isa.a64::immh 3) 1)) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)))) (= (bit-at isa.a64::immh 1) 1))) ((= isa.a64::q 1) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)) (not (= (bit-at isa.a64::immh 3) 1)))) (= (bit-at isa.a64::immh 1) 1)))))
     ("USRA-ADVSIMD-RIGHT-SIMD" . (((= isa.a64::q 0) (not (= (bit-at isa.a64::immh 3) 1)) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)))) (= (bit-at isa.a64::immh 1) 1))) ((= isa.a64::q 1) (or (= (bit-at isa.a64::immh 3) 1) (= (bit-at isa.a64::immh 2) 1) (= (bit-at isa.a64::immh 1) 1) (= isa.a64::immh 1)) (or (not (and (not (= (bit-at isa.a64::immh 2) 1)) (not (= (bit-at isa.a64::immh 3) 1)))) (= (bit-at isa.a64::immh 1) 1))))))
    "for each Advanced SIMD instruction of *DRAWN-NAMES*, the guards of its plan's variants, ((guard ...)
     ...), over its fields, as the all-features host's plans had them when this was written: its arrangements
     (size, Q) that a variant takes, fixed here so that the programs do not follow a build's plans")

  (defun plan-guards (insn)
    "the guards an Advanced SIMD instruction's fields are drawn under (*DRAWN-GUARDS*), nil for any other"
    (cdr (assoc (symbol-name (insn-name insn)) *drawn-guards* :test #'string=)))

  (defun guards-hold-p (guards fields)
    "do GUARDS, a variant's forms over its instruction's fields, hold for FIELDS, (:field value ...)?"
    (let ((vars (loop for (k v) on fields by #'cddr collect (list (intern (symbol-name k) :isa.a64) v))))
      (eval `(let ,vars (declare (ignorable ,@(mapcar #'first vars))) (and ,@guards)))))

  (defun random-fields (insn)
    (loop for (f nil w) in (insn-fields insn)
          append (list (intern (symbol-name f) :keyword) (field-value insn (symbol-name f) w))))

  (defun random-insn ()
    (let* ((names (a64-names))
           (insn (find-insn 'isa.a64::a64 (intern (nth (lcg (length names)) names) :isa.a64)))
           ;; an Advanced SIMD form's arrangement (size, Q) is drawn until a variant takes it
           (guards (and (search "ADVSIMD" (symbol-name (insn-name insn))) (plan-guards insn))))
      (apply #'isa-encode 'isa.a64::a64 (insn-name insn)
             (dotimes (k 1024 (error "a64diff: none of 1024 draws of ~(~A~)'s fields holds a variant's guards"
                                     (insn-name insn)))
               (declare (ignorable k))
               (let ((fields (random-fields insn)))
                 (when (or (null guards) (some (lambda (g) (guards-hold-p g fields)) guards))
                   (return fields)))))))

  (defparameter *branch-names* '("B-UNCOND" "B-COND" "BL" "CBZ-64" "CBZ-32" "CBNZ-64" "CBNZ-32" "TBZ" "TBNZ"))

  (defun random-branch ()
    "a forward branch 1 to 4 words past the next one"
    (let* ((insn (find-insn 'isa.a64::a64 (intern (nth (lcg (length *branch-names*)) *branch-names*) :isa.a64)))
           (words (+ 2 (lcg 4))))
      (apply #'isa-encode 'isa.a64::a64 (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (if (member n '("IMM26" "IMM19" "IMM14") :test #'string=)
                                    words
                                    (field-value insn n w)))))))

  (defun all-programs ()
    "straight code with a branch at times, every target in the program or its BRK"
    (loop repeat +nrandom+
          collect (append (loop for i below +rlen+
                                collect (if (and (<= i (- +rlen+ 5)) (= (lcg 5) 0))
                                            (random-branch)
                                            (random-insn)))
                          (list (isa-encode 'isa.a64::a64 'isa.a64::brk :imm16 0))))))

(defmacro define-programs ()
  (let* ((progs (all-programs)) (words (apply #'append progs)))
    `(progn
       (defconstant +nprogs+ ,(length progs))
       (defconstant +plen+ ,(+ +rlen+ 1))
       (declaim (type (simple-array u32 (,(length words))) *words*)
                (type (simple-array u64 (,(* 33 (length progs)))) *init*))
       (defparameter *words* (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                         :initial-contents ',words))
       ;; per program: X0-X31, then NZCV in the low 4 bits
       (defparameter *init*
         (make-array ,(* 33 (length progs)) :element-type '(unsigned-byte 64)
                     :initial-contents ',(loop repeat (* 33 (length progs))
                                               collect (let ((v (lcg64)))
                                                         (case (lcg 4)
                                                           (0 (logand v #xFFFFFFFF))
                                                           (1 (logand v #xFF))
                                                           (t v))))))
       ;; per program: V0-V31, each its low half then its high half; a half is at times small, zero,
       ;; all ones or sign bits alone, so that lanes compare equal and sums carry
       (declaim (type (simple-array u64 (,(* 64 (length progs)))) *vinit*))
       (defparameter *vinit*
         (make-array ,(* 64 (length progs)) :element-type '(unsigned-byte 64)
                     :initial-contents ',(loop repeat (* 64 (length progs))
                                               collect (let ((v (lcg64)))
                                                         (case (lcg 8)
                                                           (0 (logand v #xFFFFFFFF))
                                                           (1 (logand v #xFF))
                                                           (2 0)
                                                           (3 #xFFFFFFFFFFFFFFFF)
                                                           (4 (logand v #x8080808080808080))
                                                           (t v)))))))))

(define-programs)

(declaim (type isa.a64::a64 *a* *b*))
(defvar *a* (isa.a64::make-a64))
(defvar *b* (isa.a64::make-a64))

(defun load-program (k)
  (declare (type u32 k))
  (dotimes (i +plen+)
    (host-wmem-write32 (+ +org+ (* 4 i)) (aref *words* (+ (* k +plen+) i)))))

(defun init (cpu k)
  "the state program K starts from, and its data"
  (declare (type isa.a64::a64 cpu) (type u32 k))
  (dotimes (i 32) (setf (aref (isa.a64::a64-x cpu) i) (aref *init* (+ (* 33 k) i))))
  (setf (aref (isa.a64::a64-x cpu) +index+) (* 8 (logand (aref *init* (+ (* 33 k) +index+)) 31)))
  (dotimes (i 32)
    (setf (aref (isa.a64::a64-v cpu) i)
          (logior (ash (aref *vinit* (+ (* 64 k) (* 2 i) 1)) 64) (aref *vinit* (+ (* 64 k) (* 2 i))))))
  (setf (aref (isa.a64::a64-x cpu) 27) +data+ (aref (isa.a64::a64-x cpu) 28) +data+
        (isa.a64::a64-nzcv cpu) (logand (aref *init* (+ (* 33 k) 32)) 15)
        (isa.a64::a64-fpcr cpu) 0 (isa.a64::a64-fpsr cpu) 0
        (isa.a64::a64-pc cpu) +org+ (isa.a64::a64-npc cpu) +org+ (isa.a64::a64-exc cpu) 0
        (isa.a64::a64-excl-on cpu) 0)
  (dotimes (i +data-words+) (host-wmem-write32 (+ +data+ (* 4 i)) (wrap 32 (* (+ i 1) #x9E3779B9)))))

(defun mix (h x)
  (declare (type u64 h x))
  (wrap 64 (+ (* h 31) (logxor x (ash h -17)))))

(defun state-hash (cpu)
  (declare (type isa.a64::a64 cpu))
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i 32) (setq h (mix h (aref (isa.a64::a64-x cpu) i))))
    (dotimes (i 32)
      (setq h (mix h (ldb (byte 64 0) (aref (isa.a64::a64-v cpu) i))))
      (setq h (mix h (ldb (byte 64 64) (aref (isa.a64::a64-v cpu) i)))))
    (setq h (mix h (isa.a64::a64-fpsr cpu)))
    (setq h (mix h (isa.a64::a64-nzcv cpu)))
    (setq h (mix h (isa.a64::a64-pc cpu)))
    (setq h (mix h (isa.a64::a64-npc cpu)))
    (setq h (mix h (isa.a64::a64-exc cpu)))
    (setq h (mix h (isa.a64::a64-excl-on cpu)))
    (dotimes (i +data-words+) (setq h (mix h (host-wmem-read32 (+ +data+ (* 4 i))))))
    h))

(defun same-p (a b)
  "A and B alike (the data is compared by its hash), each register that differs said"
  (declare (type isa.a64::a64 a b))
  (let ((ok t))
    (dotimes (i 32)
      (unless (= (aref (isa.a64::a64-x a) i) (aref (isa.a64::a64-x b) i))
        (setq ok nil)
        (host-write-string " x") (host-write-dec i) (host-write-string " ")
        (host-write-hex (aref (isa.a64::a64-x a) i) 16) (host-write-string "/")
        (host-write-hex (aref (isa.a64::a64-x b) i) 16)))
    (dotimes (i 32)
      (unless (= (aref (isa.a64::a64-v a) i) (aref (isa.a64::a64-v b) i))
        (setq ok nil)
        (host-write-string " v") (host-write-dec i) (host-write-string " ")
        (host-write-hex (ldb (byte 64 64) (aref (isa.a64::a64-v a) i)) 16)
        (host-write-hex (ldb (byte 64 0) (aref (isa.a64::a64-v a) i)) 16) (host-write-string "/")
        (host-write-hex (ldb (byte 64 64) (aref (isa.a64::a64-v b) i)) 16)
        (host-write-hex (ldb (byte 64 0) (aref (isa.a64::a64-v b) i)) 16)))
    (unless (= (isa.a64::a64-nzcv a) (isa.a64::a64-nzcv b))
      (setq ok nil)
      (host-write-string " nzcv ") (host-write-hex (isa.a64::a64-nzcv a) 1) (host-write-string "/")
      (host-write-hex (isa.a64::a64-nzcv b) 1))
    (unless (= (isa.a64::a64-fpsr a) (isa.a64::a64-fpsr b))
      (setq ok nil)
      (host-write-string " fpsr ") (host-write-hex (isa.a64::a64-fpsr a) 8) (host-write-string "/")
      (host-write-hex (isa.a64::a64-fpsr b) 8))
    (unless (and (= (isa.a64::a64-pc a) (isa.a64::a64-pc b)) (= (isa.a64::a64-npc a) (isa.a64::a64-npc b)))
      (setq ok nil)
      (host-write-string " pc ") (host-write-hex (isa.a64::a64-pc a) 10) (host-write-string "/")
      (host-write-hex (isa.a64::a64-pc b) 10))
    (and ok (= (isa.a64::a64-exc a) (isa.a64::a64-exc b)) (= (isa.a64::a64-excl-on a) (isa.a64::a64-excl-on b)))))

(defun run-one (k budget)
  "program K interpreted, then recompiled in runs of at most BUDGET instructions"
  (declare (type u32 k budget))
  (let ((na 0) (nb 0) (ha 0) (hb 0) (ran (rec-ran)))
    (declare (type u32 na nb) (type u64 ha hb ran))
    (init *a* k)
    (setq na (a64-run *a* +none+ 10000))
    (setq ha (state-hash *a*))
    (init *b* k)
    (loop
      (when (or (/= (isa.a64::a64-exc *b*) 0) (>= nb 10000)) (return))
      (setq nb (+ nb (rec-run *b* +none+ budget))))
    (setq hb (state-hash *b*) ran (- (rec-ran) ran))
    (host-write-string "prog ") (host-write-dec k) (host-write-string " budget ") (host-write-dec budget)
    (host-write-string ": ") (host-write-dec na) (host-write-string " steps to word ")
    (host-write-dec (floor (- (isa.a64::a64-pc *a*) +org+) 4)) (host-write-string " exception ")
    (host-write-dec (isa.a64::a64-exc *a*)) (host-write-string ", state ") (host-write-hex ha 16)
    ;; a whole run's blocks hold every instruction it ran: none is stepped, as every block fits
    (if (and (= na nb) (= ha hb) (same-p *a* *b*) (or (< budget 10000) (= ran nb)))
        (host-write-string " same")
        (progn (host-write-string " DIFFER: rec ") (host-write-dec nb) (host-write-string " steps (")
               (host-write-dec ran) (host-write-string " counted in blocks), state ") (host-write-hex hb 16)))
    (host-newline)))

;; A thread's return to 0 (Horizon's OS-RUN, src/os/horizon/kernel/thread.lisp): MOVZ X0, #5 and
;; RET with X30 0 run 2 instructions and stop with pc 0 and no exception, interpreted, recompiled
;; (OS-RUN redefined by the recompiler) and with the recompiler off (--interp, *REC-ENABLED* 0)
(defmacro a64-word (name &rest fields)
  "the word of A64 instruction NAME with FIELDS, made when the test is built"
  (apply #'isa-encode 'isa.a64::a64 name fields))

(defun ret0-one (on)
  (declare (type u8 on))
  (rec-reset)
  (host-wmem-write32 +org+ (a64-word isa.a64::movz-64 :rd 0 :imm16 5 :hw 0))
  (host-wmem-write32 (+ +org+ 4) (a64-word isa.a64::ret :rn 30))
  (init *b* 0)
  (setf (aref (isa.a64::a64-x *b*) 30) 0)
  (setq *rec-enabled* on)
  (let ((n (os.horizon.kernel::os-run *b* 100)))
    (setq *rec-enabled* 1)
    (host-write-string "return to 0, recompiler ") (host-write-dec on) (host-write-string ": ")
    (host-write-dec n) (host-write-string " run, pc ") (host-write-hex (isa.a64::a64-pc *b*) 10)
    (host-write-string ", exception ") (host-write-dec (isa.a64::a64-exc *b*))
    (host-write-string ", x0 ") (host-write-dec (aref (isa.a64::a64-x *b*) 0))
    (host-newline)))

;; Code that goes (ldr:ro's unload of an NRO: Horizon's OS-CODE-GONE) and other code at its address, as an NRO
;; loaded after it there: the next run (OS-RUN) runs the new code, MOVZ X0, #7, not the block of the old, MOVZ
;; X0, #5
(defun code-gone-one (gone)
  (declare (type u8 gone))
  (rec-reset)
  (host-wmem-write32 +org+ (a64-word isa.a64::movz-64 :rd 0 :imm16 5 :hw 0))
  (host-wmem-write32 (+ +org+ 4) (a64-word isa.a64::ret :rn 30))
  (init *b* 0)
  (setf (aref (isa.a64::a64-x *b*) 30) 0)
  (os.horizon.kernel::os-run *b* 100)
  (let ((first (aref (isa.a64::a64-x *b*) 0)))
    (declare (type u64 first))
    (host-wmem-write32 +org+ (a64-word isa.a64::movz-64 :rd 0 :imm16 7 :hw 0))
    (when (= gone 1) (os.horizon.kernel::os-code-gone +org+ #x1000))
    (init *b* 0)
    (setf (aref (isa.a64::a64-x *b*) 30) 0)
    (os.horizon.kernel::os-run *b* 100)
    (host-write-string "other code at the address, the old said gone ") (host-write-dec gone)
    (host-write-string ": x0 ") (host-write-dec first) (host-write-string " then ")
    (host-write-dec (aref (isa.a64::a64-x *b*) 0))
    (host-newline)))

;; A block ends at a branch or at an instruction that always raises (A64-ENDS-BLOCK-P), not at one that
;; raises for some of its fields: eight ADD (shifted register, 32-bit, whose shift 3 and amounts of 32 or
;; more are undefined) and a BRK are one block of nine instructions
(defun one-block ()
  (let ((blocks *rec-blocks*) (entered (rec-entered)) (n 0))
    (declare (type u64 blocks entered) (type u32 n))
    (rec-reset)
    (dotimes (i 8)
      (host-wmem-write32 (+ +org+ (* 4 i)) (a64-word isa.a64::add-addsub-shift-32 :rd 1 :rn 1 :rm 2 :shift 0 :imm6 1)))
    (host-wmem-write32 (+ +org+ 32) (a64-word isa.a64::brk :imm16 0))
    (init *b* 0)
    (setq n (rec-run *b* +none+ 100))
    (host-write-string "eight shifted sums and a BRK: ") (host-write-dec n) (host-write-string " run in ")
    (host-write-udec (- *rec-blocks* blocks)) (host-write-string " block(s), entered ")
    (host-write-udec (- (rec-entered) entered)) (host-write-string " time(s)")
    (host-newline)))

;; Calls and returns through registers: BLR to a routine that sets X2 and returns, BL to one that adds 1
;; and returns, BR to the end's BRK; twelve instructions with X2 8 at the end, interpreted and recompiled
;; (whole, again through linked blocks, and one instruction at a time)
(defmacro define-calls ()
  (let ((org +org+))
    (flet ((w (name &rest fields) (apply #'isa-encode 'isa.a64::a64 name fields)))
      `(progn
         (declaim (type (simple-array u32 (14)) *call-words*))
         (defparameter *call-words*
           (make-array 14 :element-type '(unsigned-byte 32)
                       :initial-contents
                       ',(list (w 'isa.a64::movz-64 :rd 1 :imm16 (ldb (byte 16 0) (+ org #x24)) :hw 0)
                               (w 'isa.a64::movk-64 :rd 1 :imm16 (ldb (byte 16 16) (+ org #x24)) :hw 1)
                               (w 'isa.a64::blr :rn 1)
                               (w 'isa.a64::bl :imm26 8)
                               (w 'isa.a64::movz-64 :rd 3 :imm16 (ldb (byte 16 0) (+ org #x34)) :hw 0)
                               (w 'isa.a64::movk-64 :rd 3 :imm16 (ldb (byte 16 16) (+ org #x34)) :hw 1)
                               (w 'isa.a64::br :rn 3)
                               (w 'isa.a64::brk :imm16 1)
                               (w 'isa.a64::brk :imm16 2)
                               (w 'isa.a64::movz-64 :rd 2 :imm16 7 :hw 0)
                               (w 'isa.a64::ret :rn 30)
                               (w 'isa.a64::add-addsub-imm-64 :rd 2 :rn 2 :imm12 1 :sh 0)
                               (w 'isa.a64::ret :rn 30)
                               (w 'isa.a64::brk :imm16 0))))))))

(define-calls)

(defun calls-one (budget)
  (declare (type u32 budget))
  (let ((na 0) (nb 0))
    (declare (type u32 na nb))
    (init *a* 0)
    (setq na (a64-run *a* +none+ 100))
    (init *b* 0)
    (loop
      (when (or (/= (isa.a64::a64-exc *b*) 0) (>= nb 100)) (return))
      (setq nb (+ nb (rec-run *b* +none+ budget))))
    (host-write-string "calls and returns, budget ") (host-write-dec budget) (host-write-string ": ")
    (host-write-dec na) (host-write-string " run, x2 ") (host-write-dec (aref (isa.a64::a64-x *a*) 2))
    (host-write-string ", stops at word ") (host-write-dec (floor (- (isa.a64::a64-pc *a*) +org+) 4))
    (if (and (= na nb) (same-p *a* *b*))
        (host-write-string " same")
        (progn (host-write-string " DIFFER: rec ") (host-write-dec nb) (host-write-string " run")))
    (host-newline)))

(defun calls ()
  (rec-reset)
  (dotimes (i 14) (host-wmem-write32 (+ +org+ (* 4 i)) (aref *call-words* i)))
  (calls-one 100)
  (calls-one 100)
  (calls-one 1))

(define-entry main "main" ()
  (host-wmem-reserve 39)
  (ret0-one 0)
  (ret0-one 1)
  (code-gone-one 0)
  (code-gone-one 1)
  (one-block)
  (calls)
  (dotimes (k +nprogs+)
    (rec-reset)
    (load-program k)
    (run-one k 10000)
    (run-one k 10000)
    (run-one k (+ 1 (mod k 7))))
  (host-write-string "blocks ") (host-write-udec *rec-blocks*)
  (host-write-string ", run ") (host-write-udec (rec-entered))
  (host-write-string ", went on through a link ") (host-write-udec (rec-linked))
  (host-write-string "; translated native ") (host-write-udec *rec-native*)
  (host-write-string ", interpreted ") (host-write-udec *rec-fallback*)
  (host-write-string "; run in blocks ") (host-write-udec (rec-ran))
  (host-write-string ", native ") (host-write-udec (rec-ran-native))
  (host-newline)
  (when (or (< *rec-native* isel::*a64diff-min-native*) (> *rec-fallback* isel::*a64diff-max-fallback*)
            (< (rec-ran-native) isel::*a64diff-min-ran*))
    (host-write-string "FAIL: cost regression vs legacy baseline")
    (host-newline)
    (return-from main 1))
  0)

#-ctil (main)
