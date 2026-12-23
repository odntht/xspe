;;;; micro.lisp - the vector units' micro mode: upper (FMAC) and lower (integer, load/store, FDIV, EFU, branch) instructions as two ISAs, and the pair's execution.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [VUUM] ch. 4-9; decode tables as PCSX2's [PCSX2] (pcsx2/VUops.cpp,
;;;; v2.2.0: _UPPER_OPCODE, the FD_00..FD_11 tables, _LOWER_OPCODE,
;;;; LowerOP and the T3_00..T3_11 tables), checked in tests/isa/vu.
;;;;
;;;; A micro instruction is 64 bits: the lower word at the lower address,
;;;; the upper word above it. The upper word's bits 31-27 are I (the lower
;;;; word is a float for the I register, not an instruction), E (the program
;;;; ends after the next pair), M, D, T; the rest an FMAC instruction:
;;;; dest 24-21 (x y z w from bit 24 down), ft 20-16, fs 15-11, fd 10-6, op
;;;; 5-0 (bc 1-0 for the broadcast forms; ops 60-63 take bits 10-6 as a
;;;; second opcode). The lower word is a 7-bit opcode and its fields.
;;;; ISA VU-UPPER and VU-LOWER, 32 bits each, state VU.
;;;;
;;;; Arithmetic is the EE's single precision (src/isa/mips/eefloat.lisp,
;;;; shared with the R5900's FPU and VU0 macro mode: ISA.MIPS's EE-SUM,
;;;; EE-FMUL ...; this ISA needs ISA.MIPS loaded), flags as VU0's macro
;;;; mode sets them. Sums and differences are the adder's (one guard bit:
;;;; EE-SUM, EE-DIFF), the square root of a zero is +0 (EE-FSQRT-POS);
;;;; DIV, SQRT and RSQRT truncate (src/isa/mips/vu0.lisp's header says
;;;; which of the FPU's rules the VUs have and on which source). The pair: both read their operands before either
;;;; writes; when both write the same register the upper's result stays
;;;; [VUUM] "Micro Instruction Execution".
;;;;
;;;; The latencies, in cycles ([VUUM] the micro mode's pipeline,
;;;; *unverified*: no copy at hand; as PCSX2's VU interpreter [PCSX2]
;;;; pcsx2/VUops.cpp has them: _vuTestPipes, _vuFMACflush, _vuFDIVflush,
;;;; _vuBackupVI, VU1microInterp.cpp's _vu1Exec). A pair issues a cycle
;;;; after the one before, or later when it waits (the pipeline's section
;;;; below): a pair that reads a VF lane an FMAC result has not yet reached
;;;; (4 cycles after its issue) waits for it, and an FDIV op (DIV SQRT RSQRT
;;;; WAITQ) waits for the FDIV result still on its way. An FMAC's MAC,
;;;; status and clip flags reach FMAND FMEQ FMOR, FSAND FSEQ FSOR and FCAND
;;;; FCEQ FCOR FCGET 4 cycles after its issue (a pair's lower reads them as
;;;; they were before its upper); DIV's and SQRT's result reaches Q 7
;;;; cycles after it, RSQRT's 13, and the program's end waits for it; a
;;;; branch a cycle after an integer op (IADD IADDI IADDIU IAND IOR ISUB
;;;; ISUBIU MTIR, LQI LQD SQI SQD's step) reads that VI as it was before
;;;; it, before a chain of them to it (a flag read or ILW written VI is
;;;; read new). A game's VU1 culling reads its cross product's sign so, and
;;;; projects with a Q a DIV left before. An EFU op's result reaches P
;;;; *VU-EFU-CYCLES* after its issue, and the program's end waits for it: a
;;;; game has two or more vertices' ERSQRT under way and reads each P with MFP
;;;; while the next is computed. MFP does not wait; in the very cycle the
;;;; result lands it reads the new P. An EFU op or WAITP issued while one is on
;;;; its way waits for the cycle before that one lands, and the pairs from
;;;; there on read it. All of this is [PCSX2]'s (_vuTestEFUStalls,
;;;; _vuEFUflush, the VUREGS_PFS cycles), not checked on a console. Not
;;;; modelled yet: status D and I reaching the flags with Q (they are set at
;;;; the FDIV's issue), and the EFU's own approximations (host floats, then
;;;; the EE's rules).

(in-package :isa.vu)

(defisa vu-upper :width 32 :endian :little :state vu
  :doc "the PS2 vector units' upper (FMAC) instructions [VUUM]")
(defisa vu-lower :width 32 :endian :little :state vu
  :doc "the PS2 vector units' lower instructions [VUUM]")
;; the lowers that reach data memory, as VU0 runs them: VU1's registers are in its data memory (DEFLOWER-MEM)
(defisa vu0-lower :width 32 :endian :little :state vu
  :doc "the lower instructions of VU0 that reach data memory [VUUM]")

;;; ---- registers, memory, flags ---------------------------------------------------------------

;; VF R as a 128-bit vector (lane L, x y z w for 0-3, is bits 32 L + 31 .. 32 L); vf0 reads 0 0 0 1.0
(defmacro vfv (r) `(if (= ,r 0) #x3F800000000000000000000000000000 (reg vf ,r)))
(defmacro set-vfv (r v) `(unless (= ,r 0) (set-reg vf ,r (wrap 128 ,v))))
(defmacro vf (r l) `(lane-le 32 (vfv ,r) ,l))
(defmacro set-vf (r l v)
  `(unless (= ,r 0) (set-reg vf ,r (set-lane-le 32 (reg vf ,r) ,l (wrap 32 ,v)))))
(defmacro vacc (l) `(lane-le 32 (reg acc) ,l))
(defmacro set-vacc (l v) `(set-reg acc (set-lane-le 32 (reg acc) ,l (wrap 32 ,v))))
(defmacro vi (n) `(reg vi ,n))
(defmacro set-vi (n v) `(set-reg vi ,n (wrap 16 ,v)))
;; an integer op's write: a branch in the next pair reads the VI as it was before it, and before a chain of
;; such writes to it (the header); VIB is a branch's read
(defmacro set-vib (n v)
  `(let ((r (logand ,n 15)))
     (unless (and (> (reg vi-bk-left) 0) (= (reg vi-bk-reg) r))
       (set-reg vi-bk-reg r)
       (set-reg vi-bk-old (reg vi ,n)))
     (set-reg vi-bk-left 2)
     (set-reg vi ,n (wrap 16 ,v))))
(defmacro vib (n)
  `(if (and (> (reg vi-bk-left) 0) (/= (reg vi-bk-reg) 0) (= (reg vi-bk-reg) ,n)) (reg vi-bk-old) (vi ,n)))
;; a store of dest's lanes of quadword Q, FORM a form of the lane L (one store for each lane dest names)
(defmacro vu-store-lanes (q form)
  `(progn ,@(loop for k below 4
                  collect `(when (dest-p ,k) (set-dmem ,q ,k (let ((l ,k)) (declare (ignorable l)) ,form))))))
;; ... of VF register R: all four lanes are one store of the quadword (DMEMQ)
(defmacro vu-store-vf (q r)
  `(if (= dest 15) (set-mem 128 (dmem-addr ,q 0) (vfv ,r)) (vu-store-lanes ,q (vf ,r l))))
(defmacro dest-p (l) `(= (ldb (byte 1 ,(- 3 l)) dest) 1))
(defmacro lane-of (sel) `(ldb (byte 2 0) ,sel))

;; data memory: word L of quadword Q
(defmacro dmem-addr (q l) `(+ (reg data-base) (logand (+ (* 16 ,q) (* 4 ,l)) (reg data-mask))))
(defmacro dmem (q l) `(mem 32 (dmem-addr ,q ,l)))
(defmacro set-dmem (q l v) `(set-mem 32 (dmem-addr ,q ,l) (wrap 32 ,v)))
;; quadword Q, its 4 words in one read: data memory's size is a multiple of 16 bytes, so the mask keeps a
;; quadword's 16 bytes together (DMEM-ADDR of its lane L is DMEM-ADDR of lane 0, plus 4 L)
(defmacro dmemq (q) `(mem 128 (dmem-addr ,q 0)))

;; VU0's own forms of the four above and of the stores: past quadword 400h they are VU1's registers
;; (isa.mips's VU0-WINDOW-READ and -WRITE, as macro mode reaches them)
(defmacro dmem-vu0 (q l)
  `(if (isa.mips::vu0-window-p ,q) (isa.mips::vu0-window-lane ,q ,l) (dmem ,q ,l)))
(defmacro dmemq-vu0 (q)
  `(if (isa.mips::vu0-window-p ,q) (isa.mips:vu0-window-read (logand ,q 63)) (dmemq ,q)))
(defmacro vu-store-vf-vu0 (q r)
  `(if (isa.mips::vu0-window-p ,q)
       (isa.mips:vu0-window-write (logand ,q 63) dest (vfv ,r))
       (vu-store-vf ,q ,r)))
(defmacro vu-store-lanes-vu0 (q form)
  "FORM is the same for each lane (ISW and ISWR: a VI)"
  `(if (isa.mips::vu0-window-p ,q)
       (isa.mips:vu0-window-write (logand ,q 63) dest (wrap 128 (* ,form #x1000000010000000100000001)))
       (vu-store-lanes ,q ,form)))

;; Z for a zero, and for an underflow whose result is the adder's nonzero remainder too (as VU0's, vu0.lisp)
(defmacro lane-mac (r l)
  (let ((sh (- 3 l)))
    `(logior (ash (b2i (or (= (ldb (byte 31 0) ,r) 0) (= (ldb (byte 1 33) ,r) 1))) ,sh) (ash (ldb (byte 1 31) ,r) ,(+ 4 sh))
             (ash (ldb (byte 1 33) ,r) ,(+ 8 sh)) (ash (ldb (byte 1 32) ,r) ,(+ 12 sh)))))

;; MAC <- MAC (16 bits); status Z S U O from it, and their sticky copies
(defmacro vu-set-mac (mac)
  (let ((m (gensym "MAC")) (z (gensym "Z")) (s (gensym "S")) (u (gensym "U")) (o (gensym "O")))
    `(let* ((,m ,mac)
            (,z (b2i (/= (ldb (byte 4 0) ,m) 0))) (,s (b2i (/= (ldb (byte 4 4) ,m) 0)))
            (,u (b2i (/= (ldb (byte 4 8) ,m) 0))) (,o (b2i (/= (ldb (byte 4 12) ,m) 0))))
       (set-reg mac ,m)
       (set-reg-fields status z ,z s ,s u ,u o ,o
                       zs (logior (reg-field status zs) ,z) ss (logior (reg-field status ss) ,s)
                       us (logior (reg-field status us) ,u) os (logior (reg-field status os) ,o)))))

;; MAC <- the groups G0-G3 (Z S U O, four lanes each); status Z S U O (bits 0-3) whether each group has a
;; lane, and the same or'ed into the sticky copies (bits 6-9): VU-SET-MAC's, each group read once
(defmacro vu-set-mac-groups (g0 g1 g2 g3)
  `(progn
     (set-reg mac (logior ,g0 (ash ,g1 4) (ash ,g2 8) (ash ,g3 12)))
     (let ((f (logior (b2i (/= ,g0 0)) (ash (b2i (/= ,g1 0)) 1) (ash (b2i (/= ,g2 0)) 2) (ash (b2i (/= ,g3 0)) 3))))
       (set-reg status (logior (logand (reg status) #xFFFFFFF0) f (ash f 6))))))

;; status I and D from eefloat FLAGS (its bits 3 and 2), and their sticky copies
(defmacro vu-set-fdiv (flags)
  (let ((f (gensym "FLAGS")) (i (gensym "I")) (d (gensym "D")))
    `(let* ((,f ,flags) (,i (ldb (byte 1 3) ,f)) (,d (ldb (byte 1 2) ,f)))
       (set-reg-fields status i ,i d ,d is (logior (reg-field status is) ,i) ds (logior (reg-field status ds) ,d)))))

;; ACC +- a * b, the product truncated first, the sum by the adder; the flags the sum's and the product's
(defmacro vu-madd (acc a b sub)
  `(let* ((p (isa.mips::ee-fmul-form ,a ,b))
          (r (isa.mips::ee-sum-form ,acc (wrap 32 ,(if sub '(fneg :f32 (wrap 32 p)) 'p)))))
     (logior r (logand p #xF00000000))))

;;; ---- upper: the FMAC families -------------------------------------------------------------
;;; An FMAC operation is a map of its operands' lanes (VMAP, as the SPU's), with the lanes dest names
;;; taken from it and the others kept: isel covers it as vector code (src/isel/vux86.lisp). The second
;;; operand is ft, or one value in each lane (I, Q, or ft's lane bc: one form for each bc, so that each
;;; is a fixed lane of ft).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-srcv (src)
    "the second operand of an FMAC as a vector"
    (case src
      (:ft '(vfv ft))
      (:i '(vsplat 32 (reg i)))
      (:q '(vsplat 32 (reg q)))
      (:bc (let ((x (gensym "X")))
             `(let ((,x (vf ft (lane-of bc))))
                (logior ,x (ash ,x 32) (ash ,x 64) (ash ,x 96)))))
      (t (error "vu-srcv ~S" src))))
  (defun vu-op-form (op a b c)
    "a lane of OP: A fs's, B the second operand's, C ACC's; the single with the flags EF-O and
     EF-U at bits 32 and 33"
    (ecase op
      (add `(isa.mips::ee-sum-form ,a ,b))
      (sub `(isa.mips::ee-diff-form ,a ,b))
      (mul `(isa.mips::ee-fmul-form ,a ,b))
      (madd `(vu-madd ,c ,a ,b nil))
      (msub `(vu-madd ,c ,a ,b t))))
  (defun vu-op-doubles (op a b c)
    "the exact double a lane of OP packs, and for MADD and MSUB the product's (or NIL): A fs's lane, B
     the second operand's, C ACC's. VU-OP-VALUE and VU-OP-FLAGS spell them alike, so that ctil binds
     each once in a lane for the value's map and the flags' (its LET* rewrite of lane maps)"
    (ecase op
      (add (values `(isa.mips::ee-sum-d-form ,a ,b) nil))
      (sub (values `(isa.mips::ee-diff-d-form ,a ,b) nil))
      (mul (values `(isa.mips::ee-fmul-d-form ,a ,b) nil))
      ((madd msub)
       (let* ((p `(isa.mips::ee-fmul-d-form ,a ,b))
              (pv `(isa.mips::ee-pack-value-form ,p nil)))
         (values `(isa.mips::ee-sum-d-form ,c ,(if (eq op 'msub) `(fneg :f32 ,pv) pv)) p)))))
  (defun vu-op-value (op a b c)
    "the single of a lane of OP (VU-OP-DOUBLES' operands), its flags left out"
    `(isa.mips::ee-pack-value-form ,(vu-op-doubles op a b c) ,(not (eq op 'mul))))
  (defun vu-op-flags (op a b c)
    "all 4 flags of a lane of OP (VU-OP-DOUBLES' operands) packed in bit 7 of bytes 0-3 (7 Z, 15 S,
     23 U, 31 O), a test of the exact double that EE-PACK or EE-PACK-SUM takes (and of the product's,
     for MADD and MSUB): Z is the result's low 31 bits zero, or U (as VU0's LANE-MAC); both packs give
     those bits zero exactly for a double below 2^-126 (its sign alone, or EE-PACK-SUM's fraction with
     U), and a nonzero exponent or +-MAX above. S is the double's sign, U and O EE-PACK's EF-U and
     EF-O"
    (multiple-value-bind (dform pform) (vu-op-doubles op a b c)
      (let ((e '(bit-field d 52 11)))
        (flet ((either (x y) (if pform `(or ,x ,y) x)))
          `(let* (,@(and pform `((p ,pform))) (d ,dform))
             (logior (ash (b2i ,(either `(< ,e 897) '(isa.mips::ee-u-form p))) 7)
                     (ash (b2i (= (bit-at d 63) 1)) 15)
                     (ash (b2i ,(either '(isa.mips::ee-u-form d) '(isa.mips::ee-u-form p))) 23)
                     (ash (b2i ,(either '(isa.mips::ee-o-form d) '(isa.mips::ee-o-form p))) 31))))))))

;; MAC's group for flag K (0 Z, 1 S, 2 U, 3 O) from F, packed flags in bit 7 of bytes 0-3 of each
;; 32-bit lane: lane l at bit 3 - l, dest's lanes alone (dest's bit 3 - l is lane l)
(defmacro vu-mac-group (f k)
  (let ((v (gensym "F")))
    `(let ((,v ,f))
       (logand dest
               (logior ,@(loop for l below 4
                               for bit = `(bit-at (lane-le 32 ,v ,l) ,(+ (* 8 k) 7))
                               for sh = (- 3 l)
                               collect (if (= sh 0) bit `(ash ,bit ,sh))))))))

;; dest's lanes of N, the others of O (dest's bit 3 - l is lane l)
(defmacro vu-dest-merge (n o &optional (mask 'dest))
  (let ((nv (gensym "N")) (ov (gensym "O")) (l (gensym "L")))
    `(let ((,nv ,n) (,ov ,o))
       (vlanes-le 32 4 (,l) (if (= (ldb (byte 1 (- 3 ,l)) ,mask) 1) (lane-le 32 ,nv ,l) (lane-le 32 ,ov ,l))))))

(defmacro vu-fmac (kind op src)
  (let ((to (if (eq kind :acc) '(reg acc) '(vfv fd)))
        (acc-p (member op '(madd msub)))
        (opm (eq src :opm))
        (mask (if (eq src :opm) 14 'dest)))
    (flet ((lanes (form)
             `(vmap 32 (lambda (a b ,@(and acc-p '(c))) ,form) fs-v src-v ,@(and acc-p '((reg acc)))))
           (swiz (v i0 i1 i2 i3)
             (let ((s (gensym "V")))
               `(let ((,s ,v))
                  (logior (lane-le 32 ,s ,i0) (ash (lane-le 32 ,s ,i1) 32)
                          (ash (lane-le 32 ,s ,i2) 64) (ash (lane-le 32 ,s ,i3) 96))))))
      ;; the value's map and the packed flags' map bound one after another over the same operands: ctil
      ;; lowers them lane by lane, the exact double they test bound once in each lane (its LET* rewrite
      ;; of lane maps)
      `(let ((fs-v ,(if opm (swiz '(vfv fs) 1 2 0 3) '(vfv fs)))
             (src-v ,(if opm (swiz '(vfv ft) 2 0 1 3) (vu-srcv src))))
         (let* ((v ,(lanes (vu-op-value op 'a 'b 'c)))
                (fl ,(lanes (vu-op-flags op 'a 'b 'c)))
                (m (logand (logior ,mask (ash ,mask 4) (ash ,mask 8) (ash ,mask 12))
                           (logior ,@(loop for k below 4
                                           append (loop for l below 4
                                                        for pos = (+ (* 4 k) (- 3 l))
                                                        for bit = `(bit-at (lane-le 32 fl ,l) ,(+ (* 8 k) 7))
                                                        collect (if (= pos 0) bit `(ash ,bit ,pos))))))))
           (let ((r (vu-dest-merge v ,to ,mask))
                 (g0 (logand m #x000F)) (g1 (logand m #x00F0))
                 (g2 (logand m #x0F00)) (g3 (logand m #xF000)))
             ,(if (eq kind :acc) '(set-reg acc r) '(set-vfv fd r))
             (set-reg mac m)
             (let ((f (logior (b2i (/= g0 0)) (ash (b2i (/= g1 0)) 1)
                              (ash (b2i (/= g2 0)) 2) (ash (b2i (/= g3 0)) 3))))
               (set-reg status (logior (logand (reg status) #xFFFFFFF0) f (ash f 6))))))))))

;; dest's lanes of TO <- VMAP of FN over VECS, the other lanes kept
(defmacro vu-vmap (to fn &rest vecs)
  (let ((o (gensym "O")) (v (gensym "V")))
    `(let ((,o (vfv ,to))
           (,v (vmap 32 ,fn ,@vecs)))
       (set-vfv ,to (vu-dest-merge ,v ,o)))))

;; dest's lanes of TO <- FORM, a form of the lane L, each lane's read before any is written
(defmacro vu-lanes (to form)
  (let ((o (gensym "O")) (v (gensym "V")))
    `(let ((,o (vfv ,to))
           (,v (vlanes-le 32 4 (l) ,form)))
       (set-vfv ,to (vu-dest-merge ,v ,o)))))

(defmacro vu-bc () (vu-srcv :bc))

;; (defupper name "op bits" kind op src): fd forms "..... dest ft fs fd op", ACC forms with fd 0-7 + 1111
(defmacro defupper (name enc &rest body)
  `(definsn vu-upper ,name ,(concatenate 'string "....... dest:4 ft:5 fs:5 " enc) ,@body))

(defupper addbc "fd:5 0000 bc:2" (:asm "add" dest fd fs ft bc) (vu-fmac :fd add :bc))
(defupper subbc "fd:5 0001 bc:2" (:asm "sub" dest fd fs ft bc) (vu-fmac :fd sub :bc))
(defupper maddbc "fd:5 0010 bc:2" (:asm "madd" dest fd fs ft bc) (vu-fmac :fd madd :bc))
(defupper msubbc "fd:5 0011 bc:2" (:asm "msub" dest fd fs ft bc) (vu-fmac :fd msub :bc))
(defupper maxbc "fd:5 0100 bc:2" (:asm "max" dest fd fs ft bc)
  (vu-vmap fd (lambda (a b) (isa.mips::ee-fmax-form a b)) (vfv fs) (vu-bc)))
(defupper minibc "fd:5 0101 bc:2" (:asm "mini" dest fd fs ft bc)
  (vu-vmap fd (lambda (a b) (isa.mips::ee-fmin-form a b)) (vfv fs) (vu-bc)))
(defupper mulbc "fd:5 0110 bc:2" (:asm "mul" dest fd fs ft bc) (vu-fmac :fd mul :bc))
(defupper mulq "fd:5 011100" (:asm "mulq" dest fd fs) (vu-fmac :fd mul :q))
(defupper maxi "fd:5 011101" (:asm "maxi" dest fd fs)
  (vu-vmap fd (lambda (a b) (isa.mips::ee-fmax-form a b)) (vfv fs) (vsplat 32 (reg i))))
(defupper muli "fd:5 011110" (:asm "muli" dest fd fs) (vu-fmac :fd mul :i))
(defupper minii "fd:5 011111" (:asm "minii" dest fd fs)
  (vu-vmap fd (lambda (a b) (isa.mips::ee-fmin-form a b)) (vfv fs) (vsplat 32 (reg i))))
(defupper addq "fd:5 100000" (:asm "addq" dest fd fs) (vu-fmac :fd add :q))
(defupper maddq "fd:5 100001" (:asm "maddq" dest fd fs) (vu-fmac :fd madd :q))
(defupper addi "fd:5 100010" (:asm "addi" dest fd fs) (vu-fmac :fd add :i))
(defupper maddi "fd:5 100011" (:asm "maddi" dest fd fs) (vu-fmac :fd madd :i))
(defupper subq "fd:5 100100" (:asm "subq" dest fd fs) (vu-fmac :fd sub :q))
(defupper msubq "fd:5 100101" (:asm "msubq" dest fd fs) (vu-fmac :fd msub :q))
(defupper subi "fd:5 100110" (:asm "subi" dest fd fs) (vu-fmac :fd sub :i))
(defupper msubi "fd:5 100111" (:asm "msubi" dest fd fs) (vu-fmac :fd msub :i))
(defupper add "fd:5 101000" (:asm "add" dest fd fs ft) (vu-fmac :fd add :ft))
(defupper madd "fd:5 101001" (:asm "madd" dest fd fs ft) (vu-fmac :fd madd :ft))
(defupper mul "fd:5 101010" (:asm "mul" dest fd fs ft) (vu-fmac :fd mul :ft))
(defupper max "fd:5 101011" (:asm "max" dest fd fs ft)
  (vu-vmap fd (lambda (a b) (isa.mips::ee-fmax-form a b)) (vfv fs) (vfv ft)))
(defupper sub "fd:5 101100" (:asm "sub" dest fd fs ft) (vu-fmac :fd sub :ft))
(defupper msub "fd:5 101101" (:asm "msub" dest fd fs ft) (vu-fmac :fd msub :ft))
;; fd.x <- ACC.x - fs.y ft.z, fd.y <- ACC.y - fs.z ft.x, fd.z <- ACC.z - fs.x ft.y
(defupper opmsub "fd:5 101110" (:asm "opmsub" fd fs ft) (vu-fmac :fd msub :opm))
(defupper mini "fd:5 101111" (:asm "mini" dest fd fs ft)
  (vu-vmap fd (lambda (a b) (isa.mips::ee-fmin-form a b)) (vfv fs) (vfv ft)))

;; the second table (op 1111xx, bits 10-6)
(defupper addabc "00000 1111 bc:2" (:asm "adda" dest fs ft bc) (vu-fmac :acc add :bc))
(defupper subabc "00001 1111 bc:2" (:asm "suba" dest fs ft bc) (vu-fmac :acc sub :bc))
(defupper maddabc "00010 1111 bc:2" (:asm "madda" dest fs ft bc) (vu-fmac :acc madd :bc))
(defupper msubabc "00011 1111 bc:2" (:asm "msuba" dest fs ft bc) (vu-fmac :acc msub :bc))
;; ITOF: fixed point with 0, 4, 12 or 15 fraction bits to float; FTOI: back, truncated, saturated
(defupper itof "00100 1111 n:2" (:asm "itof" dest ft fs n)
  (let ((s (case n (0 0) (1 4) (2 12) (t 15))))
    (vu-vmap ft (lambda (a) (isa.mips::ee-itof-form a s)) (vfv fs))))
(defupper ftoi "00101 1111 n:2" (:asm "ftoi" dest ft fs n)
  (let ((s (case n (0 0) (1 4) (2 12) (t 15))))
    (vu-vmap ft (lambda (a) (isa.mips::ee-ftoi-form a s)) (vfv fs))))
(defupper mulabc "00110 1111 bc:2" (:asm "mula" dest fs ft bc) (vu-fmac :acc mul :bc))
(defupper mulaq "00111 111100" (:asm "mulaq" dest fs) (vu-fmac :acc mul :q))
(defupper abs "00111 111101" (:asm "abs" dest ft fs) (vu-lanes ft (logand (vf fs l) #x7FFFFFFF)))
(defupper mulai "00111 111110" (:asm "mulai" dest fs) (vu-fmac :acc mul :i))
;; CLIP: the clip flags shift up 6; +x > |w.ft| bit 0, -x < -|w| bit 1, y 2-3, z 4-5.
;; In EE single precision (exponent 0 is +-0, exponents 1..255 strictly ordered by magnitude),
;; with we = max(|w|, #x007FFFFF): +x > |w| iff sext32(x) > we, and -x < -|w| iff sext32(x ^ #x80000000) > we.
(defupper clip "00111 111111" (:asm "clip" fs ft)
  (let* ((w0 (logand (vf ft 3) #x7FFFFFFF))
         (we (if (< w0 #x00800000) #x007FFFFF w0))
         (fl (vmap 32 (lambda (x b)
                        (logior (ash (b2i (> (sext 32 x) (sext 32 b))) 7)
                                (ash (b2i (> (sext 32 (logxor x #x80000000)) (sext 32 b))) 15)))
                   (vfv fs) (vsplat 32 we)))
         (flags (logior (bit-at (lane-le 32 fl 0) 7) (ash (bit-at (lane-le 32 fl 0) 15) 1)
                        (ash (bit-at (lane-le 32 fl 1) 7) 2) (ash (bit-at (lane-le 32 fl 1) 15) 3)
                        (ash (bit-at (lane-le 32 fl 2) 7) 4) (ash (bit-at (lane-le 32 fl 2) 15) 5))))
    (set-reg clip (logand (logior (ash (reg clip) 6) flags) #xFFFFFF))))
(defupper addaq "01000 111100" (:asm "addaq" dest fs) (vu-fmac :acc add :q))
(defupper maddaq "01000 111101" (:asm "maddaq" dest fs) (vu-fmac :acc madd :q))
(defupper addai "01000 111110" (:asm "addai" dest fs) (vu-fmac :acc add :i))
(defupper maddai "01000 111111" (:asm "maddai" dest fs) (vu-fmac :acc madd :i))
(defupper subaq "01001 111100" (:asm "subaq" dest fs) (vu-fmac :acc sub :q))
(defupper msubaq "01001 111101" (:asm "msubaq" dest fs) (vu-fmac :acc msub :q))
(defupper subai "01001 111110" (:asm "subai" dest fs) (vu-fmac :acc sub :i))
(defupper msubai "01001 111111" (:asm "msubai" dest fs) (vu-fmac :acc msub :i))
(defupper adda "01010 111100" (:asm "adda" dest fs ft) (vu-fmac :acc add :ft))
(defupper madda "01010 111101" (:asm "madda" dest fs ft) (vu-fmac :acc madd :ft))
(defupper mula "01010 111110" (:asm "mula" dest fs ft) (vu-fmac :acc mul :ft))
(defupper suba "01011 111100" (:asm "suba" dest fs ft) (vu-fmac :acc sub :ft))
(defupper msuba "01011 111101" (:asm "msuba" dest fs ft) (vu-fmac :acc msub :ft))
;; OPMULA: ACC.x <- fs.y ft.z, ACC.y <- fs.z ft.x, ACC.z <- fs.x ft.y
(defupper opmula "01011 111110" (:asm "opmula" fs ft) (vu-fmac :acc mul :opm))
(defupper nop "01011 111111" (:asm "nop"))

(defun vu-upper-illegal (cpu insn)
  (declare (type vu cpu) (type (unsigned-byte 32) insn) (ignore cpu insn))
  nil)
(define-index-executor vu-upper-run vu-upper :illegal vu-upper-illegal)
(define-decoder vu-decode-upper vu-upper)

;;; ---- the machine's hooks, as calls the lower instructions make ----------------------------------
;;; XGKICK and XTOP/XITOP leave the VU: the machine (src/sys/ps2/vu.lisp) redefines VU-XGKICK and VU-XTOP.
;;; The instructions reach them through DEFCALLs (src/core/call.lisp), whose declarations say what they
;;; touch, so that isel takes each as a call of its plan (front.lisp's (:call fn)) and not a value it cannot
;;; follow.

(declaim (notinline vu-xgkick vu-xtop))
(defun vu-xgkick (cpu addr)
  "XGKICK: the GIF packet at data memory quadword ADDR to PATH1 (the machine's)"
  (declare (type vu cpu) (type (unsigned-byte 16) addr) (ignore cpu addr))
  nil)
(defun vu-xtop (cpu which)
  "XTOP (WHICH 0) / XITOP (1): VIF1's TOP / ITOP (the machine's)"
  (declare (type vu cpu) (type (unsigned-byte 8) which) (ignore cpu which))
  0)

;; XGKICK sends nothing while *VU-KICK-QUIET* is 1: a recompiler's check runs a block's pairs a second time
;; (src/rec/vu.lisp's VU-REC-CHECK), and the packet went once
(declaim (type (unsigned-byte 8) *vu-kick-quiet*))
(defparameter *vu-kick-quiet* 0)
(defcall vu-kick (cpu vu) ((addr u16)) nil
  (:memory (:read (:mem) :write nil) :channels (:read (data-base) :write nil) :blocking nil :registers nil
   :flags nil :end-block nil
   :doc "XGKICK: the GIF packet at data memory quadword ADDR to PATH1, read from data memory [VUUM]")
  (when (= *vu-kick-quiet* 0) (vu-xgkick cpu addr)))
(defcall vu-top (cpu vu) ((which u8)) u16
  (:memory nil :channels nil :blocking nil :registers nil :flags nil :end-block nil
   :doc "XTOP (WHICH 0) / XITOP (1): VIF1's TOP / ITOP [VUUM]")
  (vu-xtop cpu which))

;;; ---- lower ----------------------------------------------------------------------------------

(defmacro deflower (name enc &rest body)
  `(definsn vu-lower ,name ,enc ,@body))

(defmacro deflower-mem (name enc asm &rest body)
  "a lower that reaches data memory, for both units from the one BODY: VU-LOWER's NAME, whose data memory is all
   memory (VU1's), and VU0-LOWER's, whose forms know VU1's registers at 400h (the -VU0 macros)"
  `(progn
     (deflower ,name ,enc ,asm ,@body)
     (definsn vu0-lower ,name ,enc ,asm
       ,@(sublis '((dmem . dmem-vu0) (dmemq . dmemq-vu0) (vu-store-vf . vu-store-vf-vu0)
                   (vu-store-lanes . vu-store-lanes-vu0))
                 body))))

(defmacro imm11 () '(sext 11 imm))
(defmacro branch-rel () '(pc-rel (* 8 (imm11))))

(deflower-mem lq "0000000 dest:4 ft:5 is:5 imm:11" (:asm "lq" dest ft imm is)
  (let* ((q (wrap 16 (+ (vi is) (imm11)))) (v (dmemq q))) (vu-lanes ft (lane-le 32 v l))))
(deflower-mem sq "0000001 dest:4 it:5 fs:5 imm:11" (:asm "sq" dest fs imm it)
  (let ((q (wrap 16 (+ (vi it) (imm11)))))
    (vu-store-vf q fs)))
(deflower-mem ilw "0000100 dest:4 it:5 is:5 imm:11" (:asm "ilw" dest it imm is)
  (let ((q (wrap 16 (+ (vi is) (imm11)))))
    (set-vi it (ldb (byte 16 0) (dmem q (cond ((dest-p 0) 0) ((dest-p 1) 1) ((dest-p 2) 2) (t 3)))))))
(deflower-mem isw "0000101 dest:4 it:5 is:5 imm:11" (:asm "isw" dest it imm is)
  (let ((q (wrap 16 (+ (vi is) (imm11)))))
    (vu-store-lanes q (vi it))))
(deflower iaddiu "0001000 ih:4 it:5 is:5 il:11" (:asm "iaddiu" it is il)
  (set-vib it (+ (vi is) (logior (ash ih 11) il))))
(deflower isubiu "0001001 ih:4 it:5 is:5 il:11" (:asm "isubiu" it is il)
  (set-vib it (- (vi is) (logior (ash ih 11) il))))
;; clip flags: vi1 <- CF = imm24, CF & imm24 /= 0, (CF | imm24) all ones; CF <- imm24
(deflower fceq "0010000 . imm:24" (:asm "fceq" imm) (set-vi 1 (b2i (= (logand (reg clip-seen) #xFFFFFF) imm))))
(deflower fcset "0010001 . imm:24" (:asm "fcset" imm) (set-reg clip imm))
(deflower fcand "0010010 . imm:24" (:asm "fcand" imm) (set-vi 1 (b2i (/= (logand (reg clip-seen) imm) 0))))
(deflower fcor "0010011 . imm:24" (:asm "fcor" imm)
  (set-vi 1 (b2i (= (logand (logior (reg clip-seen) imm) #xFFFFFF) #xFFFFFF))))
;; status flags: imm12 is bit 21 above bits 10-0
(deflower fseq "0010100 ... i1:1 it:5 ..... i0:11" (:asm "fseq" it i0)
  (set-vi it (b2i (= (logand (reg status-seen) #xFFF) (logior (ash i1 11) i0)))))
(deflower fsset "0010101 ... i1:1 ..... ..... i0:11" (:asm "fsset" i0)
  (set-reg status (logior (logand (reg status) #x3F) (logand (logior (ash i1 11) i0) #xFC0))))
(deflower fsand "0010110 ... i1:1 it:5 ..... i0:11" (:asm "fsand" it i0)
  (set-vi it (logand (reg status-seen) (logior (ash i1 11) i0))))
(deflower fsor "0010111 ... i1:1 it:5 ..... i0:11" (:asm "fsor" it i0)
  (set-vi it (logior (logand (reg status-seen) #xFFF) (logior (ash i1 11) i0))))
(deflower fmeq "0011000 .... it:5 is:5 ..........." (:asm "fmeq" it is)
  (set-vi it (b2i (= (logand (reg mac-seen) #xFFFF) (vi is)))))
(deflower fmand "0011010 .... it:5 is:5 ..........." (:asm "fmand" it is) (set-vi it (logand (reg mac-seen) (vi is))))
(deflower fmor "0011011 .... it:5 is:5 ..........." (:asm "fmor" it is) (set-vi it (logior (reg mac-seen) (vi is))))
(deflower fcget "0011100 .... it:5 ..... ..........." (:asm "fcget" it) (set-vi it (logand (reg clip-seen) #xFFF)))
;; branches: the target is the next pair + imm11 pairs; BAL/JALR link the pair after the delay slot
(deflower b "0100000 .... ..... ..... imm:11" (:asm "b" imm) (branch-to (branch-rel)))
(deflower bal "0100001 .... it:5 ..... imm:11" (:asm "bal" it imm)
  (set-vi it (ash (link-address) -3)) (branch-to (branch-rel)))
(deflower jr "0100100 .... ..... is:5 ..........." (:asm "jr" is) (branch-to (* 8 (vib is))))
(deflower jalr "0100101 .... it:5 is:5 ..........." (:asm "jalr" it is)
  (let ((target (* 8 (vib is)))) (set-vi it (ash (link-address) -3)) (branch-to target)))
(deflower ibeq "0101000 .... it:5 is:5 imm:11" (:asm "ibeq" it is imm) (when (= (vib it) (vib is)) (branch-to (branch-rel))))
(deflower ibne "0101001 .... it:5 is:5 imm:11" (:asm "ibne" it is imm) (when (/= (vib it) (vib is)) (branch-to (branch-rel))))
(deflower ibltz "0101100 .... ..... is:5 imm:11" (:asm "ibltz" is imm) (when (< (sext 16 (vib is)) 0) (branch-to (branch-rel))))
(deflower ibgtz "0101101 .... ..... is:5 imm:11" (:asm "ibgtz" is imm) (when (> (sext 16 (vib is)) 0) (branch-to (branch-rel))))
(deflower iblez "0101110 .... ..... is:5 imm:11" (:asm "iblez" is imm) (when (<= (sext 16 (vib is)) 0) (branch-to (branch-rel))))
(deflower ibgez "0101111 .... ..... is:5 imm:11" (:asm "ibgez" is imm) (when (>= (sext 16 (vib is)) 0) (branch-to (branch-rel))))
;; integer ALU (opcode #x40)
(deflower iadd "1000000 .... it:5 is:5 id:5 110000" (:asm "iadd" id is it) (set-vib id (+ (vi is) (vi it))))
(deflower isub "1000000 .... it:5 is:5 id:5 110001" (:asm "isub" id is it) (set-vib id (- (vi is) (vi it))))
(deflower iaddi "1000000 .... it:5 is:5 imm:5 110010" (:asm "iaddi" it is imm) (set-vib it (+ (vi is) (sext 5 imm))))
(deflower iand "1000000 .... it:5 is:5 id:5 110100" (:asm "iand" id is it) (set-vib id (logand (vi is) (vi it))))
(deflower ior "1000000 .... it:5 is:5 id:5 110101" (:asm "ior" id is it) (set-vib id (logior (vi is) (vi it))))
;; type 3 (bits 10-6 and 1-0)
(deflower move "1000000 dest:4 ft:5 fs:5 01100 111100" (:asm "move" dest ft fs) (vu-lanes ft (vf fs l)))
(deflower mr32 "1000000 dest:4 ft:5 fs:5 01100 111101" (:asm "mr32" dest ft fs)
  (vu-lanes ft (vf fs (logand (+ l 1) 3))))
(deflower-mem lqi "1000000 dest:4 ft:5 is:5 01101 111100" (:asm "lqi" dest ft is)
  (let* ((q (vi is)) (v (dmemq q))) (vu-lanes ft (lane-le 32 v l)) (set-vib is (+ q 1))))
(deflower-mem sqi "1000000 dest:4 it:5 fs:5 01101 111101" (:asm "sqi" dest fs it)
  (let ((q (vi it)))
    (vu-store-vf q fs)
    (set-vib it (+ q 1))))
(deflower-mem lqd "1000000 dest:4 ft:5 is:5 01101 111110" (:asm "lqd" dest ft is)
  (let* ((q (wrap 16 (- (vi is) 1))) (v (dmemq q))) (set-vib is q) (vu-lanes ft (lane-le 32 v l))))
(deflower-mem sqd "1000000 dest:4 it:5 fs:5 01101 111111" (:asm "sqd" dest fs it)
  (let ((q (wrap 16 (- (vi it) 1))))
    (set-vib it q)
    (vu-store-vf q fs)))
;; FDIV's result reaches Q CYCLES after its issue (its pair waited for the one before: the pipeline's header)
(defmacro vu-q-issue (value cycles)
  `(progn (set-reg q-next ,value) (set-reg q-ready (+ (reg cycle) ,cycles)) (set-reg q-pending 1)))
(defmacro vu-q-land ()
  `(when (= (vu-q-pending cpu) 1) (setf (vu-q cpu) (vu-q-next cpu) (vu-q-pending cpu) 0)))
;; a lane field: fsf (fs's lane) is bits 22-21, ftf (ft's) bits 24-23, in each lower op that has one
;; ([PCSX2] VUops.cpp's _Fsf_ and _Ftf_; MTIR, RINIT, RXOR and the EFU's read fs.fsf so)
;; FDIV: Q <- fs.fsf / ft.ftf, sqrt ft.ftf, fs.fsf / sqrt ft.ftf
(deflower div "1000000 ftf:2 fsf:2 ft:5 fs:5 01110 111100" (:asm "div" fs fsf ft ftf)
  (let ((r (isa.mips::ee-fdiv-form (vf fs fsf) (vf ft ftf))))
    (vu-q-issue (wrap 32 r) 7) (vu-set-fdiv (ldb (byte 4 32) r))))
(deflower sqrt "1000000 ftf:2 fsf:2 ft:5 fs:5 01110 111101" (:asm "sqrt" ft ftf)
  (let ((r (isa.mips::ee-fsqrt-form (vf ft ftf) t)))
    (vu-q-issue (wrap 32 r) 7) (vu-set-fdiv (ldb (byte 4 32) r))))
(deflower rsqrt "1000000 ftf:2 fsf:2 ft:5 fs:5 01110 111110" (:asm "rsqrt" fs fsf ft ftf)
  (let ((r (isa.mips::ee-frsqrt-form (vf fs fsf) (vf ft ftf))))
    (vu-q-issue (wrap 32 r) 13) (vu-set-fdiv (ldb (byte 4 32) r))))
(deflower waitq "1000000 .... ..... ..... 01110 111111" (:asm "waitq") (vu-q-land))
(deflower mtir "1000000 .. fsf:2 it:5 fs:5 01111 111100" (:asm "mtir" it fs fsf)
  (set-vib it (ldb (byte 16 0) (vf fs fsf))))
(deflower mfir "1000000 dest:4 ft:5 is:5 01111 111101" (:asm "mfir" dest ft is)
  (vu-lanes ft (wrap 32 (sext 16 (vi is)))))
(deflower-mem ilwr "1000000 dest:4 it:5 is:5 01111 111110" (:asm "ilwr" dest it is)
  (set-vi it (ldb (byte 16 0) (dmem (vi is) (cond ((dest-p 0) 0) ((dest-p 1) 1) ((dest-p 2) 2) (t 3))))))
(deflower-mem iswr "1000000 dest:4 it:5 is:5 01111 111111" (:asm "iswr" dest it is)
  (vu-store-lanes (vi is) (vi it)))
;; R: RNEXT steps the generator (PCSX2's AdvanceLFSR: x = R bit 4 xor bit 22), RINIT/RXOR seed it
(defmacro vu-rnext ()
  '(let* ((v (reg r)) (x (logxor (ldb (byte 1 4) v) (ldb (byte 1 22) v))))
     (set-reg r (logior #x3F800000 (logand (logior (ash v 1) x) #x7FFFFF)))))
(deflower rnext "1000000 dest:4 ft:5 ..... 10000 111100" (:asm "rnext" dest ft)
  (vu-rnext) (vu-lanes ft (reg r)))
(deflower rget "1000000 dest:4 ft:5 ..... 10000 111101" (:asm "rget" dest ft) (vu-lanes ft (reg r)))
(deflower rinit "1000000 .. fsf:2 ..... fs:5 10000 111110" (:asm "rinit" fs fsf)
  (set-reg r (logior #x3F800000 (logand (vf fs fsf) #x7FFFFF))))
(deflower rxor "1000000 .. fsf:2 ..... fs:5 10000 111111" (:asm "rxor" fs fsf)
  (set-reg r (logior #x3F800000 (logand (logxor (reg r) (vf fs fsf)) #x7FFFFF))))
(deflower mfp "1000000 dest:4 ft:5 ..... 11001 111100" (:asm "mfp" dest ft) (vu-lanes ft (reg p)))
(deflower xtop "1000000 .... it:5 ..... 11010 111100" (:asm "xtop" it) (set-vi it (vu-top cpu 0)))
(deflower xitop "1000000 .... it:5 ..... 11010 111101" (:asm "xitop" it) (set-vi it (vu-top cpu 1)))
(deflower xgkick "1000000 .... ..... is:5 11011 111100" (:asm "xgkick" is) (vu-kick cpu (vi is)))
;; EFU (VU1): P <- a function of fs. ESQRT, ERSQRT and ERCPR are the EE's operations on singles, each
;; truncated once (eefloat.lisp's -VALUE-FORMs: E/ ESQ below): no infinity, no NaN, a quotient by zero
;; +-MAX, a root of the magnitude, as [PCSX2]'s microVU_Lower.inl (mVU_ESQRT, mVU_ERSQRT, mVU_ERCPR) does.
;; The others are still IEEE single (the primitives, to nearest even) on the registers' bits, not the
;; EFU's own series: [VUUM] "EFU" gives each as a series *(unverified: from memory, no copy at hand)*, with
;; [PCSX2]'s coefficients (microVU_Misc.h, mVUglob's T1-T8, S2-S5, E1-E6, PI4). Written so, each takes
;; three or more truncated operations in a row, which the x86-64 cover does not finish yet (the search
;; fills the cons container: PR #2937, "For the maintainer")
(defmacro e/ (a b) `(isa.mips::ee-fdiv-value-form ,a ,b))
(defmacro esq (a) `(isa.mips::ee-fsqrt-value-form ,a))
(defconstant +vu-one+ #x3F800000)
(defmacro f+ (a b) `(fadd :f32 :rne ,a ,b))
(defmacro f* (a b) `(fmul :f32 :rne ,a ,b))
(defmacro f/ (a b) `(fdiv :f32 :rne ,a ,b))
(defun vu-atan (x)
  "arctangent: x / (1 + 0.28 x^2) within [-1, 1], pi/2 - atan(1/x) outside (the EFU's own
   series [VUUM] \"EATAN\" is an approximation too)"
  (declare (type (unsigned-byte 32) x))
  (if (= (fle :f32 (fabs :f32 x) (fconst :f32 1.0)) 1)
      (f/ x (f+ (fconst :f32 1.0) (f* (f* (fconst :f32 0.28) x) x)))
      (let ((r (f/ (fconst :f32 1.0) x)))
        (fsub :f32 :rne (if (= (flt :f32 0 x) 1) (fconst :f32 1.5707964) (fconst :f32 -1.5707964))
              (f/ r (f+ (fconst :f32 1.0) (f* (f* (fconst :f32 0.28) r) r)))))))
;; the cycles from each EFU op's issue to its result in P ([PCSX2] VUops.cpp's VUREGS_PFS lines)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *vu-efu-cycles*
    '((esadd 11) (ersadd 18) (eleng 18) (erleng 24) (eatanxy 54) (eatanxz 54) (esum 12)
      (esqrt 12) (ersqrt 18) (ercpr 12) (esin 29) (eatan 54) (eexp 44)))
  (defun vu-efu-cycles (name)
    "the cycles to P of the instruction NAME, or 0 when it is no EFU op with a result"
    (or (second (assoc (symbol-name name) *vu-efu-cycles* :key #'symbol-name :test #'string=)) 0)))
(defmacro vu-p-land ()
  `(when (= (vu-p-pending cpu) 1) (setf (vu-preg cpu) (vu-p-next cpu) (vu-p-pending cpu) 0)))
;; the EFU op OP's result FORM on its way to P (its pair waited for the one before: the pipeline's header).
;; x y z w: fs's lanes, e: its lane fsf
(defmacro efu (op form)
  (when (= (vu-efu-cycles op) 0) (error "efu: ~S has no cycles in *VU-EFU-CYCLES*" op))
  `(progn
     (set-reg p-next (let ((x (vf fs 0)) (y (vf fs 1)) (z (vf fs 2)) (w (vf fs 3)) (e (vf fs fsf)))
                       (declare (ignorable x y z w e))
                       ,form))
     (set-reg p-ready (+ (reg cycle) ,(vu-efu-cycles op)))
     (set-reg p-pending 1)))
;; x*x + y*y + z*z, in that order
(defmacro efu-sq3 () '(f+ (f+ (f* x x) (f* y y)) (f* z z)))
(deflower esadd "1000000 .. fsf:2 ..... fs:5 11100 111100" (:asm "esadd" fs) (efu esadd (efu-sq3)))
(deflower ersadd "1000000 .. fsf:2 ..... fs:5 11100 111101" (:asm "ersadd" fs)
  (efu ersadd (let ((s (efu-sq3))) (if (fzero-p :f32 s) 0 (f/ (fconst :f32 1.0) s)))))
(deflower eleng "1000000 .. fsf:2 ..... fs:5 11100 111110" (:asm "eleng" fs)
  (efu eleng (fsqrt :f32 :rne (fabs :f32 (efu-sq3)))))
(deflower erleng "1000000 .. fsf:2 ..... fs:5 11100 111111" (:asm "erleng" fs)
  (efu erleng (let ((s (fsqrt :f32 :rne (fabs :f32 (efu-sq3))))) (if (fzero-p :f32 s) 0 (f/ (fconst :f32 1.0) s)))))
(deflower eatanxy "1000000 .. fsf:2 ..... fs:5 11101 111100" (:asm "eatanxy" fs)
  (efu eatanxy (if (fzero-p :f32 x) 0 (vu-atan (f/ y x)))))
(deflower eatanxz "1000000 .. fsf:2 ..... fs:5 11101 111101" (:asm "eatanxz" fs)
  (efu eatanxz (if (fzero-p :f32 x) 0 (vu-atan (f/ z x)))))
(deflower esum "1000000 .. fsf:2 ..... fs:5 11101 111110" (:asm "esum" fs) (efu esum (f+ (f+ (f+ x y) z) w)))
(deflower esqrt "1000000 .. fsf:2 ..... fs:5 11110 111100" (:asm "esqrt" fs fsf) (efu esqrt (esq e)))
(deflower ersqrt "1000000 .. fsf:2 ..... fs:5 11110 111101" (:asm "ersqrt" fs fsf) (efu ersqrt (e/ +vu-one+ (esq e))))
(deflower ercpr "1000000 .. fsf:2 ..... fs:5 11110 111110" (:asm "ercpr" fs fsf) (efu ercpr (e/ +vu-one+ e)))
(deflower waitp "1000000 .... ..... ..... 11110 111111" (:asm "waitp") (vu-p-land))
(deflower esin "1000000 .. fsf:2 ..... fs:5 11111 111100" (:asm "esin" fs fsf) (efu esin (fsin :f32 e)))
(deflower eatan "1000000 .. fsf:2 ..... fs:5 11111 111101" (:asm "eatan" fs fsf) (efu eatan (vu-atan e)))
(deflower eexp "1000000 .. fsf:2 ..... fs:5 11111 111110" (:asm "eexp" fs fsf) (efu eexp (fexp :f32 (fneg :f32 e))))

(defun vu-lower-illegal (cpu insn)
  (declare (type vu cpu) (type (unsigned-byte 32) insn) (ignore cpu insn))
  nil)
(define-index-executor vu-lower-run vu-lower :illegal vu-lower-illegal)
(define-decoder vu-decode-lower vu-lower)
(define-index-executor vu0-lower-run vu0-lower :illegal vu-lower-illegal)
(define-decoder vu0-decode-lower vu0-lower)

;;; ---- the pipeline: what each instruction reads and writes, its unit (build-time tables) ------------
;;; An FMAC result (an upper op's, and LQ LQI LQD MOVE MR32 MFIR MFP RGET RNEXT's) is readable 4 cycles
;;; after its issue; a pair that reads one of its VF lanes earlier waits for it. An FDIV op (DIV SQRT RSQRT
;;; WAITQ) issued while an FDIV result is on its way waits for it to land in Q; an EFU op or WAITP for the
;;; cycle before the EFU's lands in P. [VUUM] (the micro mode's
;;; pipeline and its stalls; *unverified*, no copy at hand) as [PCSX2] VUops.cpp's _vuRegs* (VFread0,
;;; VFread1, VFwrite and their lanes, the pipe) and _vuTestFMACStalls, _vuTestFDIVStalls, _vuAddFMACStalls
;;; have it. VF0 is never waited on, nor ACC, I, Q, P or R.
;;;
;;; (names . facts): :fs and :ft the lanes read of that VF field (:dest the dest lanes, (:lane f) the one
;;; lane field f selects, (:lanes l ...) those lanes, 0 x .. 3 w, :mr32 the dest lanes rotated, each
;;; lane's next); :to (f lanes) the VF field written through the FMAC pipe; :unit :fdiv or :efu. An instruction
;;; not named reads and writes no VF through the pipe.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *vu-pipe-facts*
    '((vu-upper
       ((addbc subbc maddbc msubbc maxbc minibc mulbc) :fs :dest :ft (:lane bc) :to (fd :dest))
       ((addabc subabc maddabc msubabc mulabc) :fs :dest :ft (:lane bc))
       ((mulq maxi muli minii addq maddq addi maddi subq msubq subi msubi) :fs :dest :to (fd :dest))
       ((mulaq mulai addaq maddaq addai maddai subaq msubaq subai msubai) :fs :dest)
       ((add madd mul max sub msub mini) :fs :dest :ft :dest :to (fd :dest))
       ((adda madda mula suba msuba) :fs :dest :ft :dest)
       ((opmsub) :fs (:lanes 0 1 2) :ft (:lanes 0 1 2) :to (fd (:lanes 0 1 2)))
       ((opmula) :fs (:lanes 0 1 2) :ft (:lanes 0 1 2))
       ((itof ftoi abs) :fs :dest :to (ft :dest))
       ((clip) :fs (:lanes 0 1 2) :ft (:lanes 3)))
      (vu-lower
       ((lq lqi lqd mfir mfp rnext rget) :to (ft :dest))
       ((sq sqi sqd) :fs :dest)
       ((move) :fs :dest :to (ft :dest))
       ((mr32) :fs :mr32 :to (ft :dest))
       ((div rsqrt) :fs (:lane fsf) :ft (:lane ftf) :unit :fdiv)
       ((sqrt) :ft (:lane ftf) :unit :fdiv)
       ((waitq) :unit :fdiv)
       ((mtir rinit rxor) :fs (:lane fsf))
       ((esqrt ersqrt ercpr esin eatan eexp) :fs (:lane fsf) :unit :efu)
       ((esadd ersadd eleng erleng) :fs (:lanes 0 1 2) :unit :efu)
       ((eatanxy) :fs (:lanes 0 1) :unit :efu)
       ((eatanxz) :fs (:lanes 0 2) :unit :efu)
       ((esum) :fs (:lanes 0 1 2 3) :unit :efu)
       ((waitp) :unit :efu))))

  (defun vu-pipe-field (insn name width)
    "the position of INSN's field NAME, which must be WIDTH bits"
    (let ((f (find (symbol-name name) (insn-fields insn) :key (lambda (x) (symbol-name (first x))) :test #'string=)))
      (unless (and f (= (third f) width))
        (error "vu pipe: ~S has no ~D-bit field ~S" (insn-name insn) width name))
      (second f)))

  (defun vu-pipe-lanes (insn spec)
    "a read or write of SPEC as a byte: kind (bits 2-0: 1 dest, 2 one lane by a field, 3 fixed lanes, 4 dest
     rotated) and its argument (bits 7-3: the field's position, the lane mask)"
    (flet ((dest () (unless (= (vu-pipe-field insn 'dest 4) 21) (error "vu pipe: ~S's dest" (insn-name insn)))))
      (cond ((null spec) 0)
            ((eq spec :dest) (dest) 1)
            ((eq spec :mr32) (dest) 4)
            ((eq (first spec) :lane) (logior 2 (ash (vu-pipe-field insn (second spec) 2) 3)))
            ((eq (first spec) :lanes) (logior 3 (ash (reduce #'logior (mapcar (lambda (l) (ash 8 (- l))) (rest spec))) 3)))
            (t (error "vu pipe: ~S" spec)))))

  (defun vu-pipe-entry (insn facts)
    "INSN's word of FACTS: bits 7-0 the read of fs, 15-8 of ft, 23-16 the write, 25-24 the written field
     (1 fd, 2 ft), 26 the FDIV unit, 27 the EFU"
    (flet ((reg (name pos) (unless (= (vu-pipe-field insn name 5) pos) (error "vu pipe: ~S's ~S" (insn-name insn) name))))
      (when (getf facts :fs) (reg 'fs 11))
      (when (getf facts :ft) (reg 'ft 16))
      (let ((to (getf facts :to)))
        (when to (reg (first to) (if (string= (symbol-name (first to)) "FD") 6 16)))
        (logior (vu-pipe-lanes insn (getf facts :fs))
                (ash (vu-pipe-lanes insn (getf facts :ft)) 8)
                (if to (ash (vu-pipe-lanes insn (second to)) 16) 0)
                (if to (ash (if (string= (symbol-name (first to)) "FD") 1 2) 24) 0)
                (ecase (getf facts :unit) ((nil) 0) (:fdiv (ash 1 26)) (:efu (ash 1 27))))))))

(defmacro define-vu-pipe (var isa)
  "VAR: ISA's pipeline facts (*VU-PIPE-FACTS*), one word for each instruction by its decoder's index"
  (let* ((insns (isa-insn-list isa)) (v (make-list (length insns) :initial-element 0)))
    ;; the decode cache keeps an index + 1 in a byte (VU-DECODE-PAIR)
    (when (> (length insns) 254) (error "vu pipe: ~S has ~D instructions, the decode cache 254" isa (length insns)))
    (dolist (group (rest (assoc isa *vu-pipe-facts*)))
      (dolist (name (first group))
        (let ((insn (find-insn isa name)))
          (setf (nth (insn-index insn) v) (vu-pipe-entry insn (rest group))))))
    `(progn
       (declaim (type (simple-array (unsigned-byte 32) (,(length v))) ,var))
       (defparameter ,var (make-array ,(length v) :element-type '(unsigned-byte 32) :initial-contents ',v)))))
(define-vu-pipe *vu-upper-pipe* vu-upper)
(define-vu-pipe *vu-lower-pipe* vu-lower)

;; TABLE's word for the decoder's index I (-1, an illegal word: no facts)
(defmacro vu-pipe-of (table i)
  `(let ((j ,i)) (if (< j 0) 0 (aref ,table j))))

(defun vu-lane-mask (spec w)
  "the lanes (x at bit 3) of a read or write SPEC (a byte of a pipe word) in the word W"
  (declare (type (unsigned-byte 32) spec w))
  (let ((arg (ldb (byte 5 3) spec)) (d (ldb (byte 4 21) w)))
    (declare (type (unsigned-byte 32) arg d))
    (case (ldb (byte 3 0) spec)
      (1 d)
      (2 (case (logand (ash w (- arg)) 3) (0 8) (1 4) (2 2) (t 1)))
      (3 arg)
      (4 (logior (ash d -1) (logand (ash d 3) 8)))
      (t 0))))

;; a pair's stalls word, worked out when the decode cache takes the pair (VU-DECODE-PAIR) so that a run of it
;; needs no pipe word nor field: its VF reads and writes through the FMAC pipe, each 9 bits (the lanes, x at
;; bit 3, in bits 3-0, the VF in 8-4; 0 for none, VF0's or no lanes): bits 8-0 the upper's fs, 17-9 its
;; ft, 26-18 the lower's fs, 35-27 its ft; 44-36 the upper's write, 53-45 the lower's; bit 54 FDIV, 55 the
;; EFU (60-56 and 63 are the recompiler's, src/rec/vu.lisp)
(defun vu-access (r mask)
  "a read or write of VF R's lanes MASK, 9 bits of a stalls word"
  (declare (type (unsigned-byte 32) r mask))
  (if (or (= r 0) (= mask 0)) 0 (logior mask (ash r 4))))

(defun vu-word-written-access (e w)
  "word W's write through the FMAC pipe (pipe word E) as a VU-ACCESS"
  (declare (type (unsigned-byte 32) e w))
  (vu-access (case (ldb (byte 2 24) e) (1 (ldb (byte 5 6) w)) (2 (ldb (byte 5 16) w)) (t 0))
             (vu-lane-mask (ldb (byte 8 16) e) w)))

(defun vu-pair-stalls (ue le upper lower)
  "the stalls word of the pair UPPER, LOWER, of pipe words UE, LE"
  (declare (type (unsigned-byte 32) ue le upper lower))
  (logior (vu-access (ldb (byte 5 11) upper) (vu-lane-mask (ldb (byte 8 0) ue) upper))
          (ash (vu-access (ldb (byte 5 16) upper) (vu-lane-mask (ldb (byte 8 8) ue) upper)) 9)
          (ash (vu-access (ldb (byte 5 11) lower) (vu-lane-mask (ldb (byte 8 0) le) lower)) 18)
          (ash (vu-access (ldb (byte 5 16) lower) (vu-lane-mask (ldb (byte 8 8) le) lower)) 27)
          (ash (vu-word-written-access ue upper) 36)
          (ash (vu-word-written-access le lower) 45)
          (ash (b2i (or (logbitp 26 ue) (logbitp 26 le))) 54)
          (ash (b2i (logbitp 27 le)) 55)))

;; N <- the cycle the lanes of the access at bit POS of stalls word S are readable at, when later
(defmacro vu-read-ready (s pos n)
  `(let ((x (ldb (byte 9 ,pos) ,s)))
     (declare (type (unsigned-byte 32) x))
     (unless (= x 0)
       (let ((b (* 4 (ash x -4))))
         (declare (type (unsigned-byte 32) b))
         ,@(loop for l below 4
                 collect `(when (logbitp ,(- 3 l) x) (setq ,n (max ,n (aref (vu-vf-ready cpu) (+ b ,l))))))))))

;; the lanes of the write at bit POS of stalls word S readable from cycle AT
(defmacro vu-write-ready (s pos at)
  `(let ((x (ldb (byte 9 ,pos) ,s)))
     (declare (type (unsigned-byte 32) x))
     (unless (= x 0)
       (let ((b (* 4 (ash x -4))))
         (declare (type (unsigned-byte 32) b))
         ,@(loop for l below 4
                 collect `(when (logbitp ,(- 3 l) x) (setf (aref (vu-vf-ready cpu) (+ b ,l)) ,at)))))))

(defun vu-pair-ready (cpu s cyc)
  "CYC, or the cycle the pair of stalls word S can issue at when it waits"
  (declare (type vu cpu) (type (unsigned-byte 64) s cyc))
  (let ((n cyc))
    (declare (type (unsigned-byte 64) n))
    ;; no lane written later than CYC: none to wait for
    (when (and (> (vu-vf-ready-max cpu) cyc) (/= (ldb (byte 36 0) s) 0))
      (vu-read-ready s 0 n) (vu-read-ready s 9 n) (vu-read-ready s 18 n) (vu-read-ready s 27 n))
    (when (and (logbitp 54 s) (= (vu-q-pending cpu) 1)) (setq n (max n (vu-q-ready cpu))))
    ;; the EFU takes the next op a cycle before the last one's result lands
    (when (and (logbitp 55 s) (= (vu-p-pending cpu) 1)) (setq n (max n (- (vu-p-ready cpu) 1))))
    n))

(defun vu-pair-written (cpu s at)
  "the pair of stalls word S's VF writes through the FMAC pipe, readable from cycle AT"
  (declare (type vu cpu) (type (unsigned-byte 64) s at))
  (unless (= (ldb (byte 18 36) s) 0)
    (vu-write-ready s 36 at) (vu-write-ready s 45 at)
    (setf (vu-vf-ready-max cpu) (max (vu-vf-ready-max cpu) at)))
  nil)

;;; ---- the pair, the program --------------------------------------------------------------------

;; the decode cache: a pair's decoders' indices and stalls word, kept for its address with the words they
;; came from. A pair whose words are not the entry's is decoded again, so any write to micro memory (a
;; VIF's MPG, the EE's stores, a test's) is seen at the pair's next run, with no hook on the writes.
(defun vu-decode-pair (cpu k w)
  "the entry K of the decode cache for the pair W (lower | upper << 32), filled -> its indices word"
  (declare (type vu cpu) (type (unsigned-byte 32) k) (type (unsigned-byte 64) w))
  (let* ((upper (ldb (byte 32 32) w))
         (ui (vu-decode-upper upper))
         ;; an I bit's lower word is a value
         (li (if (logbitp 31 upper) -1 (vu-decode-lower (ldb (byte 32 0) w))))
         ;; VU0's data memory has VU1's registers (DEFLOWER-MEM): its lowers that reach it are its own, bits 31-24
         (mi (if (and (= (vu-id cpu) 0) (>= li 0)) (vu0-decode-lower (ldb (byte 32 0) w)) -1))
         (ix (logior (+ ui 1) (ash (+ li 1) 8) #x10000 (ash (+ mi 1) 24))))
    (declare (type (signed-byte 32) ui li mi) (type (unsigned-byte 32) ix))
    (setf (aref (vu-dc-words cpu) k) w (aref (vu-dc-ix cpu) k) ix
          (aref (vu-dc-stalls cpu) k) (vu-pair-stalls (vu-pipe-of *vu-upper-pipe* ui) (vu-pipe-of *vu-lower-pipe* li)
                                                       upper (ldb (byte 32 0) w))
          (vu-dc-misses cpu) (wrap 64 (+ (vu-dc-misses cpu) 1)))
    ix))

;; A pair's timing (the pipeline's header), in two halves around its upper and lower: the interpreter's VU-STEP
;; and the recompiler's blocks (src/rec/ps2x86.lisp) both run them, the stalls word S of the pair known.
(defmacro vu-pair-issue (s)
  "the pair of stalls word S issues: at the cycle after the last pair's, or later when it waits; the flags it
   reads, Q and P landed, the branch rule's window, the cycle and stalls counted; npc's step begun"
  `(let* ((cyc (vu-cycle cpu))
          ;; the pair issues at NOW, the cycle after the last pair's unless it waits (the pipeline's header)
          (now (vu-pair-ready cpu ,s cyc))
          (gone (+ (- now cyc) 1)))
     (declare (type (unsigned-byte 64) cyc now gone))
     ;; the flags ring holds the flags after each cycle, at its cycle's slot (mod 4): the cycles it waited
     ;; get the last pair's; this pair reads those of 4 cycles before
     (let ((c (if (> (- now cyc) 4) (- now 4) cyc)))
       (declare (type (unsigned-byte 64) c))
       (loop while (< c now) do
         (setf (aref (vu-mac-hist cpu) (logand c 3)) (vu-mac cpu) (aref (vu-status-hist cpu) (logand c 3)) (vu-status cpu)
               (aref (vu-clip-hist cpu) (logand c 3)) (vu-clip cpu))
         (setq c (+ c 1))))
     (let ((k (logand now 3)))
       (setf (vu-mac-seen cpu) (aref (vu-mac-hist cpu) k) (vu-status-seen cpu) (aref (vu-status-hist cpu) k)
             (vu-clip-seen cpu) (aref (vu-clip-hist cpu) k)))
     ;; FDIV's result if its cycles have gone by; the branch rule's window less the cycles since the last pair
     (when (and (= (vu-q-pending cpu) 1) (>= now (vu-q-ready cpu)))
       (setf (vu-q cpu) (vu-q-next cpu) (vu-q-pending cpu) 0))
     ;; the EFU's the same, and before a pair of the EFU's own, which waited for it
     (when (and (= (vu-p-pending cpu) 1) (or (logbitp 55 ,s) (>= now (vu-p-ready cpu))))
       (setf (vu-preg cpu) (vu-p-next cpu) (vu-p-pending cpu) 0))
     (setf (vu-vi-bk-left cpu) (if (> gone (vu-vi-bk-left cpu)) 0 (- (vu-vi-bk-left cpu) gone))
           (vu-stalls cpu) (wrap 64 (+ (vu-stalls cpu) (- now cyc))) (vu-cycle cpu) now)
     (with-isa (vu) (step-begin))
     nil))

(defmacro vu-pair-retire (s upper)
  "after the pair of stalls word S (UPPER its upper word) ran: this cycle's flags, its FMAC results readable 4
   cycles on, the next pair a cycle later at least, the pair counted; E: the next pair is the last; tpc and npc
   moved on -> 1 when the program has ended (the pair after one with E has run)"
  `(let ((now (vu-cycle cpu)) (end 0))
     (declare (type (unsigned-byte 64) now) (type (unsigned-byte 8) end))
     (let ((k (logand now 3)))
       (setf (aref (vu-mac-hist cpu) k) (vu-mac cpu) (aref (vu-status-hist cpu) k) (vu-status cpu)
             (aref (vu-clip-hist cpu) k) (vu-clip cpu)))
     (vu-pair-written cpu ,s (+ now 4))
     (setf (vu-cycle cpu) (+ now 1))
     (setf (vu-steps cpu) (wrap 64 (+ (vu-steps cpu) 1)))
     ;; E: the next pair is the last; a branch taken here jumps after the next pair
     (when (= (vu-running cpu) 2) (setq end 1))
     (when (logbitp 30 ,upper) (setf (vu-running cpu) 2))
     (with-isa (vu) (step-end))
     (setf (vu-tpc cpu) (logand (vu-tpc cpu) (vu-micro-mask cpu)))
     (when (= end 1) (setf (vu-running cpu) 0))
     end))

(defun vu-step (cpu)
  "the pair at TPC -> 1 when the program has ended (the pair after one with E has run)"
  (declare (type vu cpu))
  (let* ((pc (vu-tpc cpu))
         (a (+ (vu-micro-base cpu) (logand pc (vu-micro-mask cpu))))
         (lower (with-isa (vu) (mem 32 a)))
         (upper (with-isa (vu) (mem 32 (+ a 4))))
         (k (ash (logand pc (vu-micro-mask cpu)) -3))
         (w (logior lower (ash upper 32)))
         (ix (let ((e (aref (vu-dc-ix cpu) k)))
               (if (and (logbitp 16 e) (= (aref (vu-dc-words cpu) k) w)) e (vu-decode-pair cpu k w))))
         (s (aref (vu-dc-stalls cpu) k)))
    (declare (type (unsigned-byte 64) w s) (type (unsigned-byte 32) k ix))
    (vu-pair-issue s)
    ;; the upper's destination keeps its old value for the lower, and wins over it
    (let* ((special (= (ldb (byte 4 2) upper) 15))
           (d (if special (ldb (byte 5 16) upper) (ldb (byte 5 6) upper)))
           (o (aref (vu-vf cpu) d)))
      (declare (type (unsigned-byte 128) o))
      (vu-upper-run cpu (- (ldb (byte 8 0) ix) 1) upper)
      (if (logbitp 31 upper)
          (setf (vu-i cpu) lower)
          (let ((n (aref (vu-vf cpu) d)))
            (declare (type (unsigned-byte 128) n))
            (setf (aref (vu-vf cpu) d) o)
            (if (= (ldb (byte 8 24) ix) 0)
                (vu-lower-run cpu (- (ldb (byte 8 8) ix) 1) lower)
                (vu0-lower-run cpu (- (ldb (byte 8 24) ix) 1) lower))
            (setf (aref (vu-vf cpu) d) n))))
    (vu-pair-retire s upper)))

;; a program's start and end around its pairs (VU-RUN's, and the recompiler's run, src/rec/ps2x86.lisp)
(defmacro vu-program-begin (pc)
  "the program at PC (bytes) starts: the pipeline ran out between programs, so their flags are the registers',
   the branch rule's window gone; TPC, NPC, running, the programs counted"
  `(progn
     (dotimes (j 4)
       (setf (aref (vu-mac-hist cpu) j) (vu-mac cpu) (aref (vu-status-hist cpu) j) (vu-status cpu)
             (aref (vu-clip-hist cpu) j) (vu-clip cpu)))
     (setf (vu-vi-bk-left cpu) 0)
     (setf (vu-tpc cpu) (logand ,pc (vu-micro-mask cpu)) (vu-running cpu) 1
           (vu-npc cpu) (wrap 32 (+ (vu-tpc cpu) 8)) (vu-programs cpu) (wrap 64 (+ (vu-programs cpu) 1)))
     nil))

(defmacro vu-program-end ()
  "the program has run: its end waits for the pipes ([PCSX2] _vuFlushAll): the last FMAC results (the last
   pair's 4 cycles), an FDIV's and an EFU op's still on their way"
  `(progn
     (setf (vu-running cpu) 0)
     (setf (vu-cycle cpu) (+ (vu-cycle cpu) 3))
     (when (and (= (vu-q-pending cpu) 1) (> (vu-q-ready cpu) (vu-cycle cpu)))
       (setf (vu-cycle cpu) (vu-q-ready cpu)))
     (when (and (= (vu-p-pending cpu) 1) (> (vu-p-ready cpu) (vu-cycle cpu)))
       (setf (vu-cycle cpu) (vu-p-ready cpu)))
     (vu-q-land)
     (vu-p-land)
     nil))

;; the most pairs a program runs: VU-RUN stops after this many
(defconstant +vu-program-max+ #x1000000)

(defun vu-run (cpu pc)
  "run the micro program at PC (bytes) to its end (at most +vu-program-max+ pairs)"
  (declare (type vu cpu) (type (unsigned-byte 32) pc))
  (vu-program-begin pc)
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (or (= (vu-step cpu) 1) (>= n (- +vu-program-max+ 1))) (return))
      (setq n (+ n 1))))
  (vu-program-end))
