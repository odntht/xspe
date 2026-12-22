;; recompiled against interpreted: guest programs run by ppu-run and by
;; rec-run from the same state must end in the same state. Lowered to C
;; (lowcmp.cmake) the blocks are real x86-64 code; ECL runs the reference
;; (rec-reference-run, the interpreter), so both print "same" only when the
;; machine code computes what the PPU semantics say.
;;
;; The programs: five written out (a loop over the covered instructions,
;; one with memory, calls, floats, vectors and a system call, fcfid with
;; FPSCR[RN] switched around it, the double sum, difference, product and
;; quotient on NaNs, infinities and their invalid cases, and VMX floats under
;; VSCR[NJ] 1 and 0), and random
;; ones made at build time: the instructions of *DRAWN-NAMES* with random register
;; fields (r0, equal fields), rc and oe set at times (no plan then), other
;; integer instructions, forward conditional branches and sc. Memory
;; accesses stay in a window both runs start from alike (init): based on
;; r31 (+data+), r30 for the update forms (which move it), indexed by r29
;; (a small offset); random register fields leave r29..r31 alone. Last,
;; once: rec_bench's sum loop (lwzx and cmpw over 256 words).
(in-package :rec)

;; the HLE hooks, stubbed (src/sys/ps3/lv2 defines the real ones)
(defun lv2-syscall (cpu)
  (declare (type ppu cpu))
  (setf (aref (ppu-gpr cpu) 3) (wrap 64 (+ (aref (ppu-gpr cpu) 3) 1000))))
(defun hle-trap (cpu index)
  (declare (type ppu cpu) (ignore index))
  (setf (ppu-npc cpu) (ppu-lr cpu)))

(defconstant +org+ #x10000)
(defconstant +data+ #x40000)
(defconstant +window+ 16384 "doublewords around +data+ that init sets and data-hash reads (+- 64 KiB)")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261130)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
    (mod (ash *seed* -24) n))
  (defun lcg64 () (logior (ash (lcg (ash 1 32)) 32) (lcg (ash 1 32))))

  (defun ppu-name (s) (intern (symbol-name s) :isa.ppc))

  (defparameter *other-insns*
    (mapcar #'ppu-name '(addic subfic adde addze subfe rlwinm rlwimi rldicl srawi slw sraw cntlzw extsb extsh
                         cmp cmpi cmpl cmpli mulhw mulhdu cror)))

  (defparameter *mem-insns*
    (mapcar #'ppu-name '(lbz lhz lha lwz lwa ld stb sth stw std)))

  (defun memory-insn-p (insn)
    "does INSN access guest memory?"
    (isel::guest-accesses (isel::ppu-writes insn)))

  (defun update-insn-p (insn)
    "a memory access that writes its base register back"
    (and (memory-insn-p insn)
         (assoc (list :reg (find "RA" (mapcar #'first (insn-fields insn)) :key #'symbol-name :test #'string=))
                (isel::ppu-writes insn) :test #'equal)))

  (defun random-field (name width &optional mem update)
    "a field value; a memory access (MEM) is at r31 (+data+), or r30 for an
     update form (UPDATE), +- 1 KiB, indexed by r29"
    (let ((n (symbol-name name)))
      (cond ((and mem (string= n "RA")) (if update 30 31))
            ((and mem (string= n "RB")) 29)
            ((and mem (string= n "D")) (ldb (byte 16 0) (- (lcg 2048) 1024)))
            ((and mem (string= n "DS")) (ldb (byte 14 0) (- (lcg 512) 256)))
            ((member n '("RT" "RA" "RB" "RS") :test #'string=)
             (if (< (lcg 4) 3) (lcg 8) (lcg 29)))
            ((member n '("RC" "OE") :test #'string=) (if (= (lcg 5) 0) 1 0))
            (t (lcg (ash 1 width))))))

  (defparameter *drawn-names*
    '("ADD" "ADDC" "ADDE" "ADDI" "ADDIC" "ADDIC." "ADDIS" "ADDME" "ADDZE" "AND" "ANDC" "ANDI." "ANDIS." "B" "BC"
      "BCCTR" "BCLR" "CMP" "CMPI" "CMPL" "CMPLI" "CNTLZD" "CNTLZW" "CRAND" "CRANDC" "CREQV" "CRNAND" "CRNOR"
      "CROR" "CRORC" "CRXOR" "DCBF" "DCBST" "DCBT" "DCBTST" "DSS" "DST" "DSTST" "EIEIO" "EQV" "EXTSB" "EXTSH"
      "EXTSW" "FABS" "FADD" "FCFID" "FCTIDZ" "FDIV" "FMADD" "FMR" "FMSUB" "FMUL" "FNABS" "FNEG" "FNMADD"
      "FNMSUB" "FRSP" "FSEL" "FSQRT" "FSUB" "ICBI" "ISYNC" "LBZ" "LBZU" "LBZUX" "LBZX" "LD" "LDBRX" "LDU" "LDUX"
      "LDX" "LFD" "LFDU" "LFDUX" "LFDX" "LFS" "LFSU" "LFSUX" "LFSX" "LHA" "LHAU" "LHAUX" "LHAX" "LHBRX" "LHZ"
      "LHZU" "LHZUX" "LHZX" "LVLX" "LVLXL" "LVRX" "LVRXL" "LVSL" "LVSR" "LVX" "LVXL" "LWA" "LWAUX" "LWAX"
      "LWBRX" "LWZ" "LWZU" "LWZUX" "LWZX" "MCRF" "MFSPR" "MFVSCR" "MTOCRF" "MTSPR" "MTVSCR" "MULHD" "MULHDU"
      "MULHW" "MULHWU" "MULLD" "MULLI" "MULLW" "NAND" "NEG" "NOR" "OR" "ORC" "ORI" "ORIS" "RLDCL" "RLDCR"
      "RLDIC" "RLDICL" "RLDICR" "RLDIMI" "RLWIMI" "RLWINM" "RLWNM" "SLD" "SLW" "SRAD" "SRADI" "SRAW" "SRAWI"
      "SRD" "SRW" "STB" "STBU" "STBUX" "STBX" "STD" "STDBRX" "STDU" "STDUX" "STDX" "STFD" "STFDU" "STFDUX"
      "STFDX" "STFIWX" "STFS" "STFSU" "STFSUX" "STFSX" "STH" "STHBRX" "STHU" "STHUX" "STHX" "STVX" "STVXL" "STW"
      "STWBRX" "STWU" "STWUX" "STWX" "SUBF" "SUBFC" "SUBFE" "SUBFIC" "SUBFME" "SUBFZE" "SYNC" "VADDCUW" "VADDFP"
      "VADDSBS" "VADDSHS" "VADDUBM" "VADDUBS" "VADDUHM" "VADDUHS" "VADDUWM" "VAND" "VANDC" "VAVGSB" "VAVGSH"
      "VAVGSW" "VAVGUB" "VAVGUH" "VAVGUW" "VCMPEQFP" "VCMPEQUB" "VCMPEQUH" "VCMPEQUW" "VCMPGEFP" "VCMPGTFP"
      "VCMPGTSB" "VCMPGTSH" "VCMPGTSW" "VCMPGTUB" "VCMPGTUH" "VCMPGTUW" "VMADDFP" "VMAXSB" "VMAXSH" "VMAXSW"
      "VMAXUB" "VMAXUH" "VMAXUW" "VMINSB" "VMINSH" "VMINSW" "VMINUB" "VMINUH" "VMINUW" "VMLADDUHM" "VMRGHB"
      "VMRGHH" "VMRGHW" "VMRGLB" "VMRGLH" "VMRGLW" "VMSUMMBM" "VMSUMSHM" "VMSUMUBM" "VMSUMUHM" "VMULESB"
      "VMULESH" "VMULEUB" "VMULEUH" "VMULOSB" "VMULOSH" "VMULOUB" "VMULOUH" "VNOR" "VOR" "VPERM" "VPKUHUM"
      "VPKUWUM" "VREFP" "VSEL" "VSL" "VSLDOI" "VSLO" "VSLW" "VSPLTB" "VSPLTH" "VSPLTISB" "VSPLTISH" "VSPLTISW"
      "VSPLTW" "VSR" "VSRAW" "VSRO" "VSRW" "VSUBCUW" "VSUBFP" "VSUBSBS" "VSUBSHS" "VSUBUBM" "VSUBUBS" "VSUBUHM"
      "VSUBUHS" "VSUBUWM" "VUPKHSB" "VUPKHSH" "VUPKLSB" "VUPKLSH" "VXOR" "XOR" "XORI" "XORIS")
    "the instructions the random programs draw from: a fixed list of the description's names (those
     with plans on the all-features host, src/isa/x86/hostall.lisp, when it was written), so that the
     programs, and the golden file, are the same whatever plans a build's CPU and cost model give
     (REC-COVERED-NAMES differs between them); what has no plan in a build is interpreted in its blocks")

  (defun random-insn (i len)
    "a random instruction at index I of a program of LEN"
    (let ((k (lcg 20)))
      (cond ((and (= k 0) (< (+ i 2) len))     ; a forward conditional branch
             (isa-encode 'ppu 'isa.ppc::bc :bo (nth (lcg 5) '(4 12 20 16 18)) :bi (lcg 32)
                         :bd (+ 2 (lcg (min 3 (- len i 1))))))
            ((= k 1) (isa-encode 'ppu 'isa.ppc::sc))
            (t
             (let* ((pool (cond ((< k 11) (set-difference (mapcar (lambda (n) (intern n :isa.ppc)) *drawn-names*)
                                                           *mem-insns*))
                                ((< k 15) *mem-insns*)
                                (t *other-insns*)))
                    (insn (find-insn 'ppu (nth (lcg (length pool)) pool)))
                    (mem (memory-insn-p insn)) (update (and mem (update-insn-p insn))))
               (apply #'isa-encode 'ppu (insn-name insn)
                      (loop for (f pos w) in (insn-fields insn)
                            append (list (intern (symbol-name f) :keyword) (random-field f w mem update)))))))))

  (defun vr-words (vr off words)
    "VR set to the four 32-bit WORDS (big-endian element 0 first) through r3 and the data area at OFF, with
     r7 its offset (lvx vr, r31, r7): r31 the data area in every program, so a linked run that goes on
     past a shorter program into these words still writes and reads that area"
    (append (loop for w in words for k from 0
                  append (let ((hi (ldb (byte 16 16) w)) (lo (ldb (byte 16 0) w)))
                           `((lis 3 ,(if (>= hi #x8000) (- hi #x10000) hi)) (ori 3 3 ,lo) (stw 3 ,(+ off (* 4 k)) 31))))
            `((li 7 ,off) (lvx ,vr 31 7))))

  (defun fp-constants (values)
    "FPRs 1, 2... set to VALUES, each (hi << 48) | lo of 16-bit hi and lo, through r3 and the data area
     (r31, as VR-WORDS)"
    (loop for v in values for f from 1
          append (let ((hi (ldb (byte 16 48) v)) (lo (ldb (byte 16 0) v)))
                   (unless (= v (logior (ash hi 48) lo)) (error "fp-constants: ~X is no (hi << 48) | lo" v))
                   `((lis 3 ,(if (>= hi #x8000) (- hi #x10000) hi)) (sldi 3 3 32) (ori 3 3 ,lo)
                     (std 3 ,(+ 64 (* 8 f)) 31) (lfd ,f ,(+ 64 (* 8 f)) 31)))))

  (defparameter *fixed*
    (list
     ;; the covered instructions in a loop; bdnz ends each block
     '((li 3 0) (li 4 1) (li 5 3) (li 6 300) (mtctr 6)
       top (add 3 3 4) (mulld 7 3 5) (xor 8 7 3) (subf 9 8 7) (ori 10 9 #x55) (andc 11 10 4)
       (nor 12 11 3) (extsw 13 12) (addi 4 4 1) (mullw 14 4 5) (eqv 15 14 13) (neg 16 15)
       (addis 17 16 1) (xoris 18 17 #x8000) (oris 19 18 #x8001) (mulli 20 19 -7) (nand 21 20 19)
       (orc 22 21 0) (and 23 22 20) (or 24 23 21) (xori 25 24 #xFFFF) (add 0 25 3) (subf 3 0 3)
       (bdnz top))
     ;; memory, calls, floats, vectors, a system call
     '((li 3 0) (li 4 10) (mtctr 4)
       top (add 3 3 4) (addi 4 4 -1) (bdnz top)
       (li 5 7) (bl double) (bl double)
       (lis 6 4) (stw 3 0 6) (lwz 7 0 6)
       (rlwinm 8 3 4 0 27)
       (li 9 -1) (mulld 10 9 9) (divd 11 3 5)
       (lfd 1 16 6) (fadd 2 1 1) (stfd 2 24 6) (ld 12 24 6)
       (lvx 1 0 6) (vaddubm 2 1 1) (stvx 2 0 6) (ld 13 0 6)
       (sc 0)
       (b end)
       double (add 5 5 5) (blr)
       end)
     ;; a seeded instruction (isel's *ppu-seeds*, FPSCR[RN] = 0) both ways: fcfid of 2^53 + 3, a tie, is
     ;; 2^53 + 4 to nearest (the native code) and 2^53 + 2 toward zero (mtfsfi 7 1: the interpreter)
     '((lis 6 4) (li 3 1) (sldi 3 3 53) (addi 3 3 3) (std 3 32 6) (lfd 1 32 6)
       (fcfid 2 1) (mtfsfi 7 1) (fcfid 3 1) (mtfsfi 7 0) (fcfid 4 1)
       (stfd 2 40 6) (stfd 3 48 6) (stfd 4 56 6))
     ;; the double operations natively (FPSCR[RN] = 0) where the PowerPC's NaN rule and x86's differ or
     ;; may: an invalid case (x86's NaN is #xFFF8000000000000, the PowerPC's #x7FF8000000000000), that
     ;; NaN as an operand, a signaling one quieted, the first of two NaNs
     (append '((mtfsfi 7 0))
             (fp-constants '(#xFFF0000000000000 #x7FF0000000000000 #xFFF8000000000000 #x3FF0000000000000
                             #x7FF0000000000001 #xFFF8000000000123 #x7FF8000000000042 0
                             #x4002000000000000 #x3FF8000000000000))
             '((fadd 11 1 2) (fadd 12 3 4) (fadd 13 4 3) (fadd 14 5 4) (fadd 15 4 6) (fadd 16 7 6)
               (fsub 17 1 1) (fmul 18 8 2) (fdiv 19 8 8) (fdiv 20 2 2)
               (fadd 21 9 10) (fsub 22 9 10) (fmul 23 9 10) (fdiv 24 9 10)))
     ;; the VMX float operations natively (VSCR[NJ] = 1, the seed) and through the interpreter (NJ = 0): a
     ;; denormal's sum flushed in the one and kept in the other, an invalid case, NaNs (vmaddfp's vB and vC
     ;; both NaN: the PowerPC's vB), an infinity
     (append '()
             (vr-words 1 0 '(#x00000001 #xFF800000 #x7FC00001 #x3FC00000))
             (vr-words 2 16 '(#x00000002 #x7F800000 #xFFC00002 #x40000000))
             (vr-words 3 32 '(#x3F800000 #x00000000 #x7F800003 #x3F000000))
             (vr-words 4 48 '(0 0 0 #x00010000))
             '((mtvscr 4) (vaddfp 10 1 2) (vsubfp 11 1 2) (vmaddfp 12 1 3 2) (vcmpgtfp 16 2 1)
               (vxor 5 5 5) (mtvscr 5) (vaddfp 13 1 2) (vsubfp 14 1 2) (vmaddfp 15 1 3 2) (vcmpgtfp 17 2 1)))))

  (defconstant +nrandom+ 48)
  (defconstant +rlen+ 40)

  (defun all-programs ()
    (append (mapcar (lambda (p) (ppu-assemble p +org+)) *fixed*)
            (loop repeat +nrandom+
                  collect (loop for i below +rlen+ collect (random-insn i +rlen+)))))

  ;; run once at the end, so that nothing before it changes: rec_bench's sum loop (bench.lisp, a build
  ;; target), whose indexed load and compare no other program here is sure to have, over 256 words
  (defparameter *after*
    (list '((li 3 0) (li 4 0) (li 5 1024) (mr 6 31)
            top (lwzx 7 6 4) (add 3 3 7) (addi 4 4 4) (cmpw 4 5) (blt top))
          ;; the single-precision sum, difference, product and quotient natively (FPSCR[RN] = 0) on special
          ;; values: the invalid cases (the PowerPC's NaN #x7FF8000000000000, x86's #xFFF8000000000000), that
          ;; NaN as an operand, a negative signaling NaN whose payload a single does not hold (quieted and
          ;; cut it is x86's NaN, with no invalid case), a payload cut, the first of two NaNs, an exact zero
          ;; (+0 up, -0 down), a quotient by zero, an infinity's sum
          (append '((mtfsfi 7 0))
                  (fp-constants '(#xFFF0000000000000 #x7FF0000000000000 #xFFF8000000000000 #x3FF0000000000000
                                  #xFFF0000000000001 #xFFF8000000000123 0 #xBFF0000000000000))
                  '((fadds 11 1 2) (fadds 12 3 4) (fadds 13 5 4) (fadds 14 4 6) (fsubs 15 1 1) (fmuls 16 7 2)
                    (fdivs 17 7 7) (fdivs 18 2 2) (fadds 19 4 8) (fsubs 20 5 6) (fmuls 21 6 5) (fdivs 22 4 7)
                    (fdivs 23 8 7) (fadds 24 2 4)))
          ;; and their one rounding: 1 + 2^-24 (1 + 2^-52), just past a single's halfway point, is 1 + 2^-23
          ;; (rounded to double first it is the halfway point, and then 1); an overflow in binary64 and one
          ;; in binary32 only, an underflow, a result that is a single's denormal (a tie, and under half the
          ;; smallest one), exact results; 1 / 1.5 in each rounding mode: the seed's test sends all but
          ;; RN = 0 to the interpreter
          (append '((mtfsfi 7 0))
                  (fp-constants '(#x3FF0000000000000 #x3E70000000000001 #x7FE0000000000000 #x47F0000000000000
                                  #x3800000000000000 #x3FF8000000000000 #x4002000000000000 #x36A0000000000000))
                  '((fadds 11 1 2) (fadds 12 3 3) (fadds 13 4 1) (fmuls 14 5 5) (fdivs 15 1 6) (fadds 16 6 7)
                    (fsubs 17 6 7) (fmuls 18 8 6) (fdivs 19 8 7)
                    (mtfsfi 7 1) (fdivs 20 1 6) (mtfsfi 7 2) (fdivs 21 1 6) (mtfsfi 7 3) (fdivs 22 1 6)
                    (mtfsfi 7 0) (fdivs 23 1 6)))
          ;; the fused multiply-adds, the roots and frsp: infinity times zero (invalid, and with a NaN frB
          ;; that NaN), frB and frC both NaNs (the PowerPC's result is frB's, x86's its second factor's), a
          ;; sum only one rounding gets right ((1 + 2^-52)^2 - (1 + 2^-51) is 2^-104; with the product
          ;; rounded first, 0), a subtract form's NaN frB kept as it is, the negated forms (a NaN stays, an
          ;; exact zero's sign flips), the single forms (the negated ones through the spill area where
          ;; their plans pass the map), the root of a negative, of +infinity and of zero
          (append '((mtfsfi 7 0))
                  (fp-constants '(#x7FF0000000000000 0 #x7FF8000000000042 #xFFF8000000000123 #x3FF0000000000000
                                  #x3FF0000000000001 #xBFF0000000000002 #xC000000000000000))
                  '((fmadd 11 1 2 5) (fmadd 12 1 2 3) (fmadd 13 5 4 3) (fmadd 14 6 6 7) (fmsub 15 6 6 7)
                    (fmsub 16 5 5 3) (fnmadd 17 5 5 5) (fnmadd 18 5 5 3) (fnmsub 19 5 5 5) (fmadds 20 6 6 7)
                    (fnmsubs 21 5 5 5) (fmadds 22 5 4 3) (fsqrt 23 8) (fsqrt 24 1) (fsqrts 25 6) (frsp 26 6)
                    (frsp 27 4) (fsqrt 28 2) (fnmadds 29 6 6 7) (fnmsubs 30 6 6 7))))))

(defmacro define-programs ()
  (let* ((main (all-programs))
         (progs (append main (mapcar (lambda (p) (ppu-assemble p +org+)) *after*)))
         (words (apply #'append progs))
         (starts (let ((a 0)) (mapcar (lambda (p) (prog1 a (incf a (length p)))) progs))))
    `(progn
       ;; the programs every part runs; *AFTER*'s follow them in the tables
       (defconstant +nprogs+ ,(length main))
       (defconstant +nafter+ ,(length *after*))
       (declaim (type (simple-array u32 (,(length words))) *words*)
                (type (simple-array u32 (,(length progs))) *starts* *lens*)
                (type (simple-array u64 (,(* 36 (length progs)))) *init*))
       (defparameter *words* (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                         :initial-contents ',words))
       (defparameter *starts* (make-array ,(length progs) :element-type '(unsigned-byte 32)
                                                          :initial-contents ',starts))
       (defparameter *lens* (make-array ,(length progs) :element-type '(unsigned-byte 32)
                                                        :initial-contents ',(mapcar #'length progs)))
       ;; per program: 32 GPRs, cr, xer, ctr, lr
       (defparameter *init*
         (make-array ,(* 36 (length progs)) :element-type '(unsigned-byte 64)
                     :initial-contents ',(loop repeat (length progs)
                                               append (append (loop repeat 32 collect (lcg64))
                                                              (list (lcg (ash 1 32)) (ash (lcg 8) 29)
                                                                    (lcg 5) (lcg64)))))))))

(define-programs)

(declaim (type ppu *a* *b*))
(defvar *a* (make-ppu))
(defvar *b* (make-ppu))

(defun load-program (k)
  "program K at +org+; -> its end address"
  (declare (type u32 k))
  (let ((n (aref *lens* k)))
    (dotimes (i n)
      (mem-write 32 (+ +org+ (* 4 i)) (aref *words* (+ (aref *starts* k) i))))
    (+ +org+ (* 4 n))))

(defun init (cpu k)
  "the state program K starts from (every register the programs read), and its data"
  (declare (type ppu cpu) (type u32 k))
  (dotimes (i 32) (setf (aref (ppu-gpr cpu) i) (aref *init* (+ (* 36 k) i))))
  (setf (ppu-cr cpu) (ldb (byte 32 0) (aref *init* (+ (* 36 k) 32)))
        (ppu-xer cpu) (aref *init* (+ (* 36 k) 33))
        (ppu-ctr cpu) (aref *init* (+ (* 36 k) 34))
        (ppu-lr cpu) (aref *init* (+ (* 36 k) 35))
        (ppu-pc cpu) +org+ (ppu-npc cpu) 0 (ppu-exc cpu) 0)
  ;; the float and vector registers too: a linked pair runs the recompiled program twice, and the
  ;; second run must not start from the registers the first left
  (dotimes (i 32)
    (let ((x (wrap 64 (* (+ (* 64 k) (* 2 i) 1) #x9E3779B97F4A7C15)))
          (y (wrap 64 (* (+ (* 64 k) (* 2 i) 2) #x9E3779B97F4A7C15))))
      (setf (aref (ppu-fpr cpu) i) x (aref (ppu-vr cpu) i) (logior (ash x 64) y))))
  ;; FPSCR[RN] 0 in even programs, 1 (toward zero) in odd ones: a seeded instruction (FPSCR[RN] = 0, isel's
  ;; *ppu-seeds*) runs its native code in the one and the interpreter in the other
  (setf (ppu-fpscr cpu) (if (= (logand k 1) 1) 1 0) (ppu-vscr cpu) 0)
  (setf (aref (ppu-gpr cpu) 31) +data+ (aref (ppu-gpr cpu) 30) +data+ (aref (ppu-gpr cpu) 29) 24)
  (dotimes (i +window+) (mem-write 64 (+ (- +data+ (* 4 +window+)) (* 8 i)) (wrap 64 (* (+ i 1) #x9E3779B97F4A7C15))))
  (dotimes (i 8) (mem-write 64 (+ +data+ (* 8 i)) 0))
  (mem-write 64 (+ +data+ 16) #x4004000000000000))          ; 2.5

(defun data-hash ()
  "the data the programs load and store: the window around +data+"
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i +window+) (setq h (mix h (mem-read 64 (+ (- +data+ (* 4 +window+)) (* 8 i))))))
    h))

(defun mix (h x)
  (declare (type u64 h x))
  (wrap 64 (+ (* h 31) (logxor x (ash h -17)))))

(defun state-hash (cpu)
  (declare (type ppu cpu))
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i 32)
      (setq h (mix h (aref (ppu-gpr cpu) i)))
      (setq h (mix h (aref (ppu-fpr cpu) i)))
      (setq h (mix h (ldb (byte 64 0) (aref (ppu-vr cpu) i))))
      (setq h (mix h (ldb (byte 64 64) (aref (ppu-vr cpu) i)))))
    (setq h (mix h (ppu-cr cpu)))
    (setq h (mix h (ppu-xer cpu)))
    (setq h (mix h (ppu-ctr cpu)))
    (setq h (mix h (ppu-lr cpu)))
    (setq h (mix h (ppu-pc cpu)))
    (setq h (mix h (ppu-npc cpu)))
    (mix h (ppu-exc cpu))))

(defun same-p (a b)
  (declare (type ppu a b))
  (let ((ok t))
    (dotimes (i 32)
      (unless (= (aref (ppu-gpr a) i) (aref (ppu-gpr b) i))
        (setq ok nil)
        (host-write-string " r") (host-write-dec i) (host-write-string " ")
        (host-write-hex (aref (ppu-gpr a) i) 16) (host-write-string "/")
        (host-write-hex (aref (ppu-gpr b) i) 16)))
    (dotimes (i 32)
      (unless (and (= (aref (ppu-fpr a) i) (aref (ppu-fpr b) i)) (= (aref (ppu-vr a) i) (aref (ppu-vr b) i)))
        (setq ok nil)
        (host-write-string " fpr/vr ") (host-write-dec i)))
    (and ok (= (ppu-cr a) (ppu-cr b)) (= (ppu-xer a) (ppu-xer b)) (= (ppu-ctr a) (ppu-ctr b))
         (= (ppu-lr a) (ppu-lr b)) (= (ppu-pc a) (ppu-pc b)) (= (ppu-npc a) (ppu-npc b))
         (= (ppu-exc a) (ppu-exc b)) (= (ppu-fpscr a) (ppu-fpscr b)) (= (ppu-vscr a) (ppu-vscr b)))))

(defun run-one (k stop max)
  "program K interpreted and recompiled, to STOP (0: its end) or MAX steps"
  (declare (type u32 k max) (type u64 stop))
  (let* ((end (load-program k)) (stop (if (= stop 0) end stop)) (n1 0) (n2 0) (m1 0) (m2 0))
    (init *a* k)
    (setq n1 (ppu-run *a* stop max) m1 (data-hash))
    (init *b* k)
    (rec-reset)
    (setq n2 (rec-run *b* stop max) m2 (data-hash))
    (host-write-string "prog ") (host-write-dec k)
    (host-write-string " max ") (host-write-dec max)
    (host-write-string ": ") (host-write-dec n1) (host-write-string " steps, pc ")
    (host-write-hex (ppu-pc *a*) 8) (host-write-string " exc ") (host-write-dec (ppu-exc *a*))
    (host-write-string " state ") (host-write-hex (state-hash *a*) 16)
    (host-write-string " data ") (host-write-hex m1 16)
    (if (and (= n1 n2) (= m1 m2) (same-p *a* *b*))
        (host-write-string " same")
        (progn (host-write-string " DIFFER: rec ") (host-write-dec n2) (host-write-string " steps, pc ")
               (host-write-hex (ppu-pc *b*) 8) (host-write-string " state ")
               (host-write-hex (state-hash *b*) 16)))
    (host-newline)))

;; Two blocks a multiple of 256 KiB apart that run in turn: a loop at +org+
;; calls a function 512 KiB further on. Each block is translated once, so the
;; recompiled run translates 4 (the loop's entry, the call, the function, the
;; loop's back edge) however the table places them.
(defconstant +stride+ #x80000)
(defmacro define-stride ()
  (let ((near (ppu-assemble '((li 3 0) (li 4 500) (mtctr 4) top (bl #x80000) (bdnz top)) +org+))
        (far (ppu-assemble '((addi 3 3 1) (blr)) (+ +org+ 12 +stride+))))
    `(progn
       (declaim (type (simple-array u32 (,(length near))) *near*)
                (type (simple-array u32 (,(length far))) *far*))
       (defparameter *near* (make-array ,(length near) :element-type '(unsigned-byte 32) :initial-contents ',near))
       (defparameter *far* (make-array ,(length far) :element-type '(unsigned-byte 32) :initial-contents ',far)))))
(define-stride)

(defun run-stride ()
  (let ((end (+ +org+ (* 4 (length *near*)))) (n1 0) (n2 0) (b 0))
    (declare (type u32 n1 n2) (type u64 b))
    (dotimes (i (length *near*)) (mem-write 32 (+ +org+ (* 4 i)) (aref *near* i)))
    (dotimes (i (length *far*)) (mem-write 32 (+ +org+ 12 +stride+ (* 4 i)) (aref *far* i)))
    (init *a* 0)
    (setq n1 (ppu-run *a* end 100000))
    (init *b* 0)
    (rec-reset)
    (setq b *rec-blocks*)
    (setq n2 (rec-run *b* end 100000))
    (host-write-string "blocks 512 KiB apart in turn: ") (host-write-dec n1)
    (host-write-string " steps, r3 ") (host-write-udec (aref (ppu-gpr *a*) 3))
    (host-write-string ", translated ") (host-write-udec (- *rec-blocks* b))
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) " same" " DIFFER"))
    (host-newline)))

;; A block that would not fit: 64 of the largest plan (addic.), translated
;; under a code limit 4 KiB past an instruction's bound (20480 bytes), ends
;; before the instruction that might not fit with the block's end, and runs
;; the same; then under the full buffer.
(defmacro define-big ()
  (let ((w (ppu-assemble (loop repeat 64 collect '(addic. 3 3 1)) +org+)))
    `(progn
       (declaim (type (simple-array u32 (,(length w))) *big*))
       (defparameter *big* (make-array ,(length w) :element-type '(unsigned-byte 32) :initial-contents ',w)))))
(define-big)

(defun run-big (limit)
  (declare (type u32 limit))
  (let ((end (+ +org+ (* 4 (length *big*)))) (n1 0) (n2 0) (size 0) (len 0))
    (declare (type u32 n1 n2 size len))
    (dotimes (i (length *big*)) (mem-write 32 (+ +org+ (* 4 i)) (aref *big* i)))
    (rec-reset)
    (setq *rec-code-limit* limit)
    (rec-translate +org+)
    (setq size *rec-pos* len (aref *rec-len* (rec-slot +org+)))
    (init *a* 0)
    (setq n1 (ppu-run *a* end 100000))
    (init *b* 0)
    (setq n2 (rec-run *b* end 100000))
    (setq *rec-code-limit* (length *rec-code*))
    (host-write-string "64 addic. under a code limit of ") (host-write-udec limit)
    (host-write-string ": the first block ") (host-write-udec len)
    (host-write-string " instructions, ") (host-write-udec size)
    (host-write-string (if (<= size limit) " bytes, within it; " " bytes, PAST IT; "))
    (host-write-dec n1) (host-write-string " steps")
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) " same" " DIFFER"))
    (host-newline)))

;; A budget that ends inside a block: the run steps the interpreter through
;; it, translating the block at its start and no other.
(defun run-budget (k max)
  (declare (type u32 k max))
  (let ((end (load-program k)) (n1 0) (n2 0) (b 0))
    (declare (type u32 n1 n2) (type u64 b))
    (init *a* k)
    (setq n1 (ppu-run *a* end max))
    (init *b* k)
    (rec-reset)
    (setq b *rec-blocks*)
    (setq n2 (rec-run *b* end max))
    (host-write-string "prog ") (host-write-dec k) (host-write-string ", a budget of ") (host-write-dec max)
    (host-write-string " inside its first block of ") (host-write-udec (aref *rec-len* (rec-slot +org+)))
    (host-write-string ": ") (host-write-dec n1) (host-write-string " steps, translated ")
    (host-write-udec (- *rec-blocks* b))
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) " same" " DIFFER"))
    (host-newline)))

;; The seeded program (the third written out): how its block translates each instruction (n natively:
;; fcfid's behind its seed's test, and the mtfsfi, FPSCR a slot of the auto pair's; i an interpreter call),
;; and the three results, the middle one toward zero, the interpreter's
(defun run-seeded (k)
  (declare (type u32 k))
  (let ((end (load-program k)) (n1 0) (n2 0) (mask 0) (len 0))
    (declare (type u32 n1 n2 len) (type u64 mask))
    (init *a* k)
    (setq n1 (ppu-run *a* end 100000))
    (init *b* k)
    (rec-reset)
    (setq n2 (rec-run *b* end 100000))
    (setq len (aref *rec-len* (rec-slot +org+)) mask (aref *rec-mask* (rec-slot +org+)))
    (host-write-string "prog ") (host-write-dec k) (host-write-string ", fcfid under FPSCR[RN] 0, 1, 0: its block ")
    ;; the block goes on past the program's end, over what earlier programs left
    (dotimes (i (min len (aref *lens* k))) (host-write-string (if (logbitp i mask) "n" "i")))
    (host-write-string "; f2 ") (host-write-hex (aref (ppu-fpr *b*) 2) 16)
    (host-write-string " f3 ") (host-write-hex (aref (ppu-fpr *b*) 3) 16)
    (host-write-string " f4 ") (host-write-hex (aref (ppu-fpr *b*) 4) 16)
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) " same" " DIFFER"))
    (host-newline)))

;; The NaN program (the fourth written out) and the float programs after the main ones: their last float
;; operations natively (n) or not (i), block after block from the program's start (a block ends where its
;; code or its pool might not hold the next instruction), and their results, the interpreter's too when "same"
(defun run-nans (k &optional (first-fpr 11) (nops 14) (nfprs 14))
  (declare (type u32 k first-fpr nops nfprs))
  (let ((end (load-program k)) (n1 0) (n2 0) (pos 0) (pc +org+) (blocks 0) (first-op 0))
    (declare (type u32 n1 n2 pos blocks first-op) (type u64 pc))
    (init *a* k)
    (setq n1 (ppu-run *a* end 100000))
    (init *b* k)
    (rec-reset)
    (setq n2 (rec-run *b* end 100000))
    (setq first-op (- (aref *lens* k) nops))
    (host-write-string "prog ") (host-write-dec k) (host-write-string ", floats on special values: the last ")
    (host-write-dec nops) (host-write-string " instructions ")
    (loop while (< pos (+ first-op nops)) do
      (let* ((slot (rec-slot pc)) (len (aref *rec-len* slot)) (mask (aref *rec-mask* slot)))
        (declare (type u32 len) (type u64 mask))
        ;; a block not made: the rest of the program did not run recompiled
        (when (= len 0)
          (host-write-string " (no block at ") (host-write-hex pc 8) (host-write-string ")")
          (return))
        (dotimes (i len)
          (when (and (>= (+ pos i) first-op) (< (+ pos i) (+ first-op nops)))
            (host-write-string (if (logbitp i mask) "n" "i"))))
        (setq pos (+ pos len) pc (+ pc (* 4 len)) blocks (+ blocks 1))))
    (host-write-string " (the program's blocks: ") (host-write-dec blocks) (host-write-string ")")
    (host-newline)
    (dotimes (f nfprs)
      (host-write-string "  f") (host-write-dec (+ f first-fpr)) (host-write-string " ")
      (host-write-hex (aref (ppu-fpr *b*) (+ f first-fpr)) 16) (host-newline))
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) "  same" "  DIFFER"))
    (host-newline)))

;; The VMX program (the fifth written out): its float operations' results, VRs 10-12 and 16 natively
;; under VSCR[NJ] = 1, 13-15 and 17 through the interpreter under NJ = 0 (vcmpgtfp of a denormal over
;; another: 0 when both read as zeros), the interpreter's too when "same"
(defun run-vmx (k)
  (declare (type u32 k))
  (let ((end (load-program k)) (n1 0) (n2 0))
    (declare (type u32 n1 n2))
    (init *a* k)
    (setq n1 (ppu-run *a* end 100000))
    (init *b* k)
    (rec-reset)
    (setq n2 (rec-run *b* end 100000))
    (host-write-string "prog ") (host-write-dec k) (host-write-string ", VMX floats under NJ = 1, then 0:")
    (host-newline)
    (dotimes (v 8)
      (host-write-string "  v") (host-write-dec (+ v 10)) (host-write-string " ")
      (host-write-hex (ldb (byte 64 64) (aref (ppu-vr *b*) (+ v 10))) 16)
      (host-write-hex (ldb (byte 64 0) (aref (ppu-vr *b*) (+ v 10))) 16) (host-newline))
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) "  same" "  DIFFER"))
    (host-newline)))

;; Linked blocks (block.lisp, hosts.lisp). With no stop (all ones) a run goes on from a block's
;; normal end through its cell to the next block while the budget covers it. Each program is run
;; twice from the same state, the second time with the cells the first filled, against the
;; interpreter; "linked" counts the runs that went past their first block.
(defconstant +no-stop+ #xFFFFFFFFFFFFFFFF)
(declaim (type u32 *linked-steps*))
(defparameter *linked-steps* 0 "the steps the last interpreted run took")

(defun run-linked-pair (k max)
  "program K interpreted, and recompiled twice (the cells filled, then followed), MAX steps, no
   stop -> true when they end alike"
  (declare (type u32 k max))
  (load-program k)
  (init *a* k)
  (let ((n1 (ppu-run *a* +no-stop+ max)) (m1 (data-hash)) (n2 0))
    (setq *linked-steps* n1)
    (init *b* k)
    (rec-reset)
    (rec-run *b* +no-stop+ max)
    (init *b* k)
    (setq n2 (rec-run *b* +no-stop+ max))
    (and (= n1 n2) (= m1 (data-hash)) (same-p *a* *b*))))

(defun write-chains (e r)
  "the chains entered since E (rec-entered) and the instructions they ran since R (rec-ran), after a
   count of linked runs: longer chains are fewer runs past their first block, so that count alone
   falls when linking does more"
  (host-write-string ", chains entered ") (host-write-udec (- (rec-entered) e))
  (host-write-string ", instructions in them ") (host-write-udec (- (rec-ran) r)))

(defun run-linked (k)
  (declare (type u32 k))
  (let ((l (rec-linked)) (e (rec-entered)) (r (rec-ran)) (ok (run-linked-pair k 100000)))
    (host-write-string "linked prog ") (host-write-dec k) (host-write-string ": ")
    (host-write-dec *linked-steps*) (host-write-string " steps, linked runs ")
    (host-write-udec (- (rec-linked) l)) (write-chains e r) (host-write-string (if ok " same" " DIFFER")) (host-newline)))

;; every budget from 1 to MAX: an event that cuts the slice short at each instruction of a
;; chain of linked blocks (sched-slice's budget). The stride loop's blocks are two and three
;; instructions long, so its runs go through several links: the state after exactly that many
;; instructions, as the interpreter's
(defun load-stride ()
  (dotimes (i (length *near*)) (mem-write 32 (+ +org+ (* 4 i)) (aref *near* i)))
  (dotimes (i (length *far*)) (mem-write 32 (+ +org+ 12 +stride+ (* 4 i)) (aref *far* i))))

(defun run-linked-budgets (max)
  (declare (type u32 max))
  (let ((bad 0) (l (rec-linked)) (e (rec-entered)) (r (rec-ran)))
    (declare (type u32 bad))
    (load-stride)
    (init *b* 0)
    (rec-reset)
    (rec-run *b* +no-stop+ 3000)                 ; the cells filled
    (dotimes (i max)
      (init *a* 0)
      (let ((n1 (ppu-run *a* +no-stop+ (+ i 1))))
        (init *b* 0)
        (unless (and (= n1 (rec-run *b* +no-stop+ (+ i 1))) (same-p *a* *b*)) (setq bad (+ bad 1)))))
    (host-write-string "linked stride loop, every budget from 1 to ") (host-write-dec max)
    (host-write-string ": ") (host-write-dec (- max bad)) (host-write-string " same, ")
    (host-write-dec bad) (host-write-string " differ, linked runs ") (host-write-udec (- (rec-linked) l))
    (write-chains e r)
    (host-newline)))

;; Code rewritten after its blocks were linked: the stride program's called function adds 2 now,
;; and the drop (rec-reset, the only way a PPU block goes: block.lisp) takes the links with it, so
;; the linked run computes what the interpreter does with the new code
(defmacro add-2-word () (first (ppu-assemble '((addi 3 3 2)) 0)))

(defun run-linked-rewrite ()
  (let ((end (+ +org+ (* 4 (length *near*)))) (n1 0) (n2 0) (l (rec-linked)) (e (rec-entered)) (r (rec-ran)))
    (declare (type u32 n1 n2))
    (load-stride)
    (init *b* 0)
    (rec-reset)
    (rec-run *b* +no-stop+ 3000)
    (mem-write 32 (+ +org+ 12 +stride+) (add-2-word))
    (rec-reset)
    (init *a* 0)
    (setq n1 (ppu-run *a* end 100000))
    (init *b* 0)
    (rec-run *b* end 100000)                    ; the cells filled
    (init *b* 0)
    (setq n2 (rec-run-to *b* end))              ; then followed
    (host-write-string "rewritten and dropped, then linked: ") (host-write-dec n1)
    (host-write-string " steps, r3 ") (host-write-udec (aref (ppu-gpr *b*) 3))
    (host-write-string ", linked runs ") (host-write-udec (- (rec-linked) l)) (write-chains e r)
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) " same" " DIFFER"))
    (host-newline)
    (dotimes (i (length *far*)) (mem-write 32 (+ +org+ 12 +stride+ (* 4 i)) (aref *far* i)))))

(defun rec-run-to (cpu end)
  "rec-run with no stop up to END: linked runs, each to at most END (the stride loop falls through
   to it) -> the steps"
  (declare (type ppu cpu) (type u64 end))
  (let ((n 0))
    (declare (type u32 n))
    (loop
      (when (or (= (ppu-pc cpu) end) (/= (ppu-exc cpu) 0) (>= n 100000)) (return n))
      (setq n (+ n (rec-run-one cpu +no-stop+ (- 100000 n)))))))

;; A fault in the second block of a chain: the run comes back with pc on the instruction that
;; faulted, as the interpreter leaves it, so a fault report reads that instruction's word
;; (define-sched-step, ppcx86.lisp)
(defmacro define-fault-prog ()
  ;; the (li 0 0) is written over with 0, which is no instruction
  (let ((words (ppu-assemble '((li 3 1) (b next) next (li 4 2) (addi 4 4 3) (li 0 0) (li 5 9)) +org+)))
    `(progn
       (declaim (type (simple-array u32 (,(length words))) *fault-prog*))
       (defparameter *fault-prog* (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                              :initial-contents ',words)))))
(define-fault-prog)

(defun run-linked-fault ()
  (let ((n1 0) (n2 0) (l (rec-linked)) (e (rec-entered)) (r (rec-ran)))
    (declare (type u32 n1 n2))
    (dotimes (i (length *fault-prog*)) (mem-write 32 (+ +org+ (* 4 i)) (aref *fault-prog* i)))
    (mem-write 32 (+ +org+ 20) 0)
    (init *a* 0)
    (setq n1 (ppu-run *a* +no-stop+ 100))
    (init *b* 0)
    (rec-reset)
    (rec-run *b* +no-stop+ 100)
    (init *b* 0)
    (setq n2 (rec-run-one *b* +no-stop+ 100))
    (host-write-string "a fault in a chain's second block: ") (host-write-dec n2)
    (host-write-string " steps in one run, linked runs ") (host-write-udec (- (rec-linked) l)) (write-chains e r)
    (host-write-string ", pc ") (host-write-hex (ppu-pc *b*) 8) (host-write-string " word ")
    (host-write-hex (rec-fetch (ppu-pc *b*)) 8)
    (host-write-string (if (and (= n1 n2) (same-p *a* *b*)) " same" " DIFFER"))
    (host-newline)))

;; every PPU and SPU instruction's emitter within the registers its count says (needs.lisp)
(define-needs-check ppu-needs isa.ppc::ppu rec isa.ppc:ppu-decode isa.ppc::add)
(define-needs-check spu-needs isa.spu::spu spu-rec isa.spu:spu-decode isa.spu::fma)

(define-entry main "main" ()
  (dotimes (k +nprogs+) (run-one k 0 100000))
  ;; budgets that end inside blocks, and a stop inside one
  (run-one 0 0 7)
  (run-one 0 0 100)
  (run-one 1 0 30)
  (run-one 0 (+ +org+ 36) 100000)
  (dotimes (k 8) (run-one (+ k 2) 0 (+ 3 (* 4 k))))
  (run-stride)
  (run-big 20480)
  (run-big 65536)
  (run-budget 0 7)
  (host-write-string "blocks ") (host-write-udec *rec-blocks*)
  (host-write-string ", run ") (host-write-udec (rec-entered))
  (host-write-string "; instructions native ") (host-write-udec *rec-native*)
  (host-write-string ", interpreted ") (host-write-udec *rec-fallback*)
  (host-newline)
  (run-seeded 2)
  (run-nans 3)
  (run-vmx 4)
  ;; linked blocks: no stop, so a run follows its exits' cells
  (dotimes (k +nprogs+) (run-linked k))
  (run-linked-budgets 80)
  (run-linked-rewrite)
  (run-linked-fault)
  ;; a code region of 2 KiB (*rec-region-limit*), every block dropped first:
  ;; the blocks fill it again and again, each time a reset for the region, and
  ;; every program runs as the interpreter does
  (let ((r0 *rec-resets-region*) (t0 *rec-resets-table*))
    (rec-reset)
    (setq *rec-region-limit* 2048)
    (dotimes (k 4) (run-one k 0 100000))
    (rec-say-cache)
    (setq *rec-region-limit* +code-size+)
    (host-write-string "under a region of 2 KiB: resets for the region ") (host-write-udec (- *rec-resets-region* r0))
    (host-write-string ", for the table ") (host-write-udec (- *rec-resets-table* t0))
    (host-newline))
  (dotimes (k +nafter+) (run-one (+ +nprogs+ k) 0 100000))
  ;; the float programs after the main ones (*AFTER*'s second to fourth): which of their last instructions
  ;; ran natively, and their results
  (run-nans (+ +nprogs+ 1) 11 14 14)
  (run-nans (+ +nprogs+ 2) 11 17 13)
  (run-nans (+ +nprogs+ 3) 11 18 18)
  (needs-say-taken-back)
  (ppu-needs)
  (spu-needs))

#-ctil (main)
