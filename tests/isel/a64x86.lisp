;; A64 on the x86-64 table through the generic front (src/isel/front.lisp,
;; a64x86.lisp): its accesses in the wide space (DEFMEM :space 39), register
;; 31 as variants, NZCV written lazily. A sample of the instructions the tiles
;; cover today, each checked on samples and proved by SAT.
(in-package :isel)

;; A fixed sample (the recompiler now takes every instruction: src/isel/autopair.lisp), by group: the
;; sample isel_a64x86 proved before the recompiler took it, then a group of each kind. The search of
;; every A64 instruction does not end: adds-addsub-ext-32's fills ctil's cons container
;; (CTIL_MAX_CONS). A group comes in once its search ends and its plans are proved
;; (isel_a64x86); an instruction of no group runs in the interpreter, called from its block.
(defparameter *a64-x86-sample*
  '((:sample isa.a64::ldr-64-uimm isa.a64::ldrb-uimm isa.a64::ldrsw-uimm isa.a64::ldr-64-post
     isa.a64::str-64-uimm isa.a64::str-32-uimm isa.a64::strb-uimm
     isa.a64::add-addsub-imm-64 isa.a64::orr-log-shift-64 isa.a64::movz-64 isa.a64::movk-64
     isa.a64::ands-log-shift-64 isa.a64::cbz-64 isa.a64::tbz isa.a64::b-uncond isa.a64::b-cond
     isa.a64::csel-64)
    ;; the integers whose every variant is proved (the 64-bit shifted-register sums at 20 times the
    ;; prover's budget: isel_a64x86) and holds on every sample: not yet the products (MADD ...
    ;; UMULH: unknown at the budget; MADD-64's and SMULH's proofs at 20 times it run out of
    ;; memory), the logical immediates (DecodeBitMasks: unsupported by the prover), UBFM, SBFM and
    ;; BFM but BFM-32 (no covering, or a variant the prover does not support), REV-32 (no covering),
    ;; SUBS and ADDS-32 of an extended register (their search fills ctil's cons container)
    (:integer isa.a64::add-addsub-imm-32 isa.a64::adds-addsub-imm-32 isa.a64::adds-addsub-imm-64
     isa.a64::sub-addsub-imm-32 isa.a64::sub-addsub-imm-64 isa.a64::subs-addsub-imm-32 isa.a64::subs-addsub-imm-64
     isa.a64::add-addsub-shift-32 isa.a64::adds-addsub-shift-32 isa.a64::sub-addsub-shift-32
     isa.a64::subs-addsub-shift-32 isa.a64::add-addsub-shift-64 isa.a64::adds-addsub-shift-64
     isa.a64::sub-addsub-shift-64 isa.a64::subs-addsub-shift-64
     isa.a64::add-addsub-ext-32 isa.a64::add-addsub-ext-64 isa.a64::sub-addsub-ext-32 isa.a64::sub-addsub-ext-64
     isa.a64::adds-addsub-ext-64
     isa.a64::and-log-shift-32 isa.a64::and-log-shift-64 isa.a64::ands-log-shift-32 isa.a64::orr-log-shift-32
     isa.a64::eor-log-shift-32 isa.a64::eor-log-shift-64 isa.a64::bic-log-shift-32 isa.a64::bic-log-shift-64
     isa.a64::orn-log-shift-32 isa.a64::orn-log-shift-64 isa.a64::eon-32 isa.a64::eon-64 isa.a64::bics-32
     isa.a64::bics-64
     isa.a64::movz-32 isa.a64::movn-32 isa.a64::movn-64 isa.a64::movk-32 isa.a64::bfm-32 isa.a64::extr-32
     isa.a64::extr-64
     isa.a64::sdiv-32 isa.a64::sdiv-64 isa.a64::udiv-32 isa.a64::udiv-64 isa.a64::lslv-32 isa.a64::lslv-64
     isa.a64::lsrv-32 isa.a64::lsrv-64 isa.a64::asrv-32 isa.a64::asrv-64 isa.a64::rorv-32 isa.a64::rorv-64
     isa.a64::adc-32 isa.a64::adc-64 isa.a64::adcs-32 isa.a64::adcs-64 isa.a64::sbc-32 isa.a64::sbc-64
     isa.a64::sbcs-32 isa.a64::sbcs-64
     isa.a64::cls-int-32 isa.a64::cls-int-64 isa.a64::clz-int-32 isa.a64::clz-int-64 isa.a64::rbit-int-32
     isa.a64::rbit-int-64 isa.a64::rev-64 isa.a64::rev16-int-32 isa.a64::rev16-int-64 isa.a64::rev32-int
     isa.a64::csel-32 isa.a64::csinc-32 isa.a64::csinc-64 isa.a64::csinv-32 isa.a64::csinv-64 isa.a64::csneg-32
     isa.a64::csneg-64 isa.a64::ccmp-reg-32 isa.a64::ccmp-reg-64 isa.a64::ccmn-reg-32 isa.a64::ccmn-reg-64
     isa.a64::ccmp-imm-32 isa.a64::ccmp-imm-64 isa.a64::ccmn-imm-32 isa.a64::ccmn-imm-64
     isa.a64::adr isa.a64::adrp)
    ;; the integer loads and stores: every size, sign and addressing form (unsigned and unscaled offsets,
    ;; pre and post-indexed, a register's offset, the literal), the loading pairs and the prefetches; not
    ;; yet the stores of a register's offset (no covering) and the storing pairs (two stores: the front
    ;; refuses them)
    (:loads-stores isa.a64::ldr-32-post isa.a64::ldr-32-pre isa.a64::ldr-32-uimm isa.a64::ldr-32-unscaled
     isa.a64::ldr-32-reg isa.a64::ldr-64-pre isa.a64::ldr-64-unscaled isa.a64::ldr-64-reg
     isa.a64::str-32-post isa.a64::str-32-pre isa.a64::str-32-unscaled isa.a64::str-64-post isa.a64::str-64-pre
     isa.a64::str-64-unscaled
     isa.a64::ldrb-post isa.a64::ldrb-pre isa.a64::ldrb-unscaled isa.a64::ldrb-reg isa.a64::ldrh-post
     isa.a64::ldrh-pre isa.a64::ldrh-uimm isa.a64::ldrh-unscaled isa.a64::ldrh-reg
     isa.a64::strb-post isa.a64::strb-pre isa.a64::strb-unscaled isa.a64::strh-post isa.a64::strh-pre
     isa.a64::strh-uimm isa.a64::strh-unscaled
     isa.a64::ldrsb-64-post isa.a64::ldrsb-64-pre isa.a64::ldrsb-64-uimm isa.a64::ldrsb-64-unscaled
     isa.a64::ldrsb-64-reg isa.a64::ldrsb-32-post isa.a64::ldrsb-32-pre isa.a64::ldrsb-32-uimm
     isa.a64::ldrsb-32-unscaled isa.a64::ldrsb-32-reg
     isa.a64::ldrsh-64-post isa.a64::ldrsh-64-pre isa.a64::ldrsh-64-uimm isa.a64::ldrsh-64-unscaled
     isa.a64::ldrsh-64-reg isa.a64::ldrsh-32-post isa.a64::ldrsh-32-pre isa.a64::ldrsh-32-uimm
     isa.a64::ldrsh-32-unscaled isa.a64::ldrsh-32-reg
     isa.a64::ldrsw-post isa.a64::ldrsw-pre isa.a64::ldrsw-unscaled isa.a64::ldrsw-reg
     isa.a64::ldr-lit-32 isa.a64::ldr-lit-64 isa.a64::ldrsw-lit
     isa.a64::ldp-32-post isa.a64::ldp-32-pre isa.a64::ldp-32-off isa.a64::ldp-64-post isa.a64::ldp-64-pre
     isa.a64::ldp-64-off isa.a64::ldpsw-post isa.a64::ldpsw-pre isa.a64::ldpsw-off isa.a64::ldnp-32 isa.a64::ldnp-64
     isa.a64::prfm-imm isa.a64::prfm-reg isa.a64::prfm-lit)
    ;; the branches: to a register (BR, BLR, RET), the call (BL), and the tests of a register the sample
    ;; has not (CBZ-32, CBNZ, TBNZ)
    (:branches isa.a64::br isa.a64::blr isa.a64::ret isa.a64::bl isa.a64::cbz-32 isa.a64::cbnz-32
     isa.a64::cbnz-64 isa.a64::tbnz)
    ;; Advanced SIMD's integer forms (src/isa/a64/vint.lisp), scalar and vector: the maps of whole
    ;; registers' elements (a64-vmap, simd.lisp), each a lane map the x86 lane tiles take, in both
    ;; arrangements (the 64-bit one is the whole map cut to its low half: match.lisp, VLANES-LE);
    ;; MAX, MIN, ABS, the negation of a sign-extended lane and the halving sums and differences
    ;; through their lane alternatives (x86vec.lisp); SABA and UABA proved at 20 times the prover's
    ;; budget (isel_a64x86). Then the vector shifts by an immediate (vshift.lisp: the amount's range
    ;; is the field's), DUP of a general register, TRN1 and TRN2 (vperm.lisp), FABS and FNEG of a
    ;; vector (vfp.lisp). Not yet, no covering: PMUL, CLS, RBIT, the scalar ABS, the pairwise forms
    ;; of a vector, the across-lanes forms but ADDV and UADDLV, the saturating forms (FPSR.QC is set
    ;; inside the lane), the rounding shifts and the shifts by a register; SMOV and UMOV only where
    ;; they write nothing (Rd 31), left out
    (:advsimd isa.a64::add-advsimd isa.a64::add-advsimd-single-simd isa.a64::sub-advsimd
     isa.a64::sub-advsimd-single-simd isa.a64::urhadd-advsimd isa.a64::smax-advsimd isa.a64::smin-advsimd
     isa.a64::umax-advsimd isa.a64::umin-advsimd isa.a64::sabd-advsimd isa.a64::uabd-advsimd
     isa.a64::saba-advsimd isa.a64::uaba-advsimd isa.a64::mla-advsimd-vec isa.a64::mls-advsimd-vec
     isa.a64::mul-advsimd-vec isa.a64::addp-advsimd-pair isa.a64::saddlp-advsimd isa.a64::uaddlp-advsimd
     isa.a64::sadalp-advsimd isa.a64::uadalp-advsimd isa.a64::addv-advsimd isa.a64::uaddlv-advsimd
     isa.a64::abs-advsimd-int-simd isa.a64::neg-advsimd isa.a64::neg-advsimd-int-simd isa.a64::clz-advsimd
     isa.a64::cnt-advsimd isa.a64::not-advsimd isa.a64::rev16-advsimd isa.a64::rev32-advsimd
     isa.a64::rev64-advsimd isa.a64::and-advsimd isa.a64::bic-advsimd-reg isa.a64::orr-advsimd-reg
     isa.a64::orn-advsimd isa.a64::eor-advsimd isa.a64::bsl-advsimd isa.a64::bit-advsimd isa.a64::bif-advsimd
     isa.a64::cmgt-advsimd-reg isa.a64::cmgt-advsimd-reg-int-simd isa.a64::cmge-advsimd-reg
     isa.a64::cmge-advsimd-reg-int-simd isa.a64::cmhi-advsimd isa.a64::cmhi-advsimd-int-simd
     isa.a64::cmhs-advsimd isa.a64::cmhs-advsimd-int-simd isa.a64::cmeq-advsimd-reg
     isa.a64::cmeq-advsimd-reg-bitwise-simd isa.a64::cmtst-advsimd isa.a64::cmtst-advsimd-bitwise-simd
     isa.a64::cmgt-advsimd-zero isa.a64::cmgt-advsimd-zero-bulk-simd isa.a64::cmge-advsimd-zero
     isa.a64::cmge-advsimd-zero-bulk-simd isa.a64::cmeq-advsimd-zero isa.a64::cmeq-advsimd-zero-bulk-simd
     isa.a64::cmle-advsimd isa.a64::cmle-advsimd-bulk-simd isa.a64::cmlt-advsimd
     isa.a64::cmlt-advsimd-lessthan-simd
     isa.a64::shadd-advsimd isa.a64::uhadd-advsimd isa.a64::srhadd-advsimd isa.a64::shsub-advsimd
     isa.a64::uhsub-advsimd
     isa.a64::shl-advsimd-left-simd isa.a64::sli-advsimd-insert-simd isa.a64::sri-advsimd-insert-simd
     isa.a64::sshr-advsimd-right-simd isa.a64::ushr-advsimd-right-simd isa.a64::ssra-advsimd-right-simd
     isa.a64::usra-advsimd-right-simd
     isa.a64::dup-advsimd-gen isa.a64::trn1-advsimd isa.a64::trn2-advsimd isa.a64::fabs-advsimd
     isa.a64::fneg-advsimd))
  "(group name ...) ...: this test's fixed sample, the groups the recompiler took before it took every instruction")


(defun sample-names () (loop for g in *a64-x86-sample* append (cdr g)))

(defun show (what r)
  (let ((*print-pretty* nil))
    (format t "~A: ~(~A~)~%" what (car r))))

;; 1. The wide space: the guest's address taken to the space's 39 bits, the
;;    host's access at the space's base; its bytes are not the flat memory's.
(show "a load in the wide space is the host's at the masked address"
      (prove-same '(wmem-read 64 (ldb (byte 39 0) (+ (:reg a) 8)))
                  '(x86-smem 64 (logand (wrap 64 (+ (:reg a) 8)) #x7FFFFFFFFF) :wide)))
(show "the same without the mask (false)"
      (prove-same '(wmem-read 64 (ldb (byte 39 0) (:reg a))) '(x86-smem 64 (wrap 64 (:reg a)) :wide)))
(show "the wide space is not the flat memory (false)"
      (prove-same '(wmem-read 8 (wrap 32 (:reg a))) '(le-mem 8 (wrap 32 (:reg a)))))
(show "a store in the wide space"
      (prove-store-same '(wmem-write 32 (ldb (byte 39 0) (:reg a)) (:reg b))
                        '(x86-sstore 32 (wrap 39 (:reg a)) (wrap 32 (:reg b)) :wide)))

;; 2. The plans the recompiler takes (*A64-X86-GROUPS*, src/rec/a64x86.lisp):
;;    loads and stores through the space, register 31 as its own variants (the
;;    zero register: no write, or a zero operand), branches as writes of npc; 8
;;    samples each, then every write proved. The search is kept in the build's
;;    search cache (PAIR-SEARCH).
(defparameter *a64-x86-tilings*
  (pair-search "A64 -> x86-64, isel_a64x86's instructions"
               (lambda () (auto-pair-search 'isa.a64::a64 :x86 :names (sample-names)))))
(print-guest-tilings 'isa.a64::a64 (isel-host :x86) *a64-x86-tilings* :samples 8)
;; the 64-bit shifted-register sums' general variant (a static choice of the shift over a shift amount
;; that is a field) is unknown at the prover's budget and proved at 20 times it
(let ((*prove-budget* (* 20 *prove-budget*)))
  (print-guest-proofs "a64 -> x86-64" 'isa.a64::a64 (isel-host :x86) *a64-x86-tilings*))
;; a plan proved against effects that are not the instruction's fails its samples, which run the
;; semantics: every variant the recompiler takes holds on each of 32
(let ((n 0) (bad 0))
  (dolist (x *a64-x86-tilings*)
    (dolist (v (cdr x))
      (incf n)
      (multiple-value-bind (ok k) (verify-guest-sampled 'isa.a64::a64 (isel-host :x86) (car x) v 32)
        (unless (= ok k)
          (incf bad)
          (format t "~(~A~) fails ~D of ~D samples~%" (car x) (- k ok) k)))))
  (format t "a64 -> x86-64: ~D variants, ~D fail a sample~%" n bad))

;; 3. NZCV stays lazy: a variant with its flags dead keeps only its other
;;    writes, and a block's liveness says where they are dead.
(let ((isa 'isa.a64::a64) (host (isel-host :x86)) (*print-pretty* nil))
  (dolist (v (cdr (assoc 'isa.a64::ands-log-shift-64 *a64-x86-tilings*)))
    (let ((dead (variant-for-live-flags isa host v nil)))
      (format t "ands when~{ ~S~}: cost ~D with NZCV live, ~D dead (writes left:~{ ~S~})~%"
              (subseq (second v) 0 (min 3 (length (second v)))) (first v) (first dead) (mapcar #'car (third dead)))))
  (let ((block (mapcar (lambda (n) (find-insn isa n))
                       '(isa.a64::ands-log-shift-64 isa.a64::orr-log-shift-64 isa.a64::ands-log-shift-64 isa.a64::b-cond))))
    (multiple-value-bind (reads writes clobbers) (guest-insn-flag-info isa (first block))
      (format t "ands: reads ~S, writes ~S, overwrites ~S~%" reads writes clobbers))
    (multiple-value-bind (reads writes clobbers) (guest-insn-flag-info isa (fourth block))
      (format t "b.cond: reads ~S, writes ~S, overwrites ~S~%" reads writes clobbers))
    (format t "ands orr ands b.cond, flags live after each: ~S~%" (block-live-flags isa block :exit-live nil))))

;; 4. Mutants: one instruction's plan against another's meaning must be refuted.
(dolist (m '((isa.a64::ldr-64-uimm . isa.a64::ldrsw-uimm) (isa.a64::str-64-uimm . isa.a64::str-32-uimm)
             (isa.a64::cbz-64 . isa.a64::cbnz-64) (isa.a64::movz-64 . isa.a64::movk-64)
             (isa.a64::add-advsimd-single-simd . isa.a64::sub-advsimd-single-simd)
             (isa.a64::cmgt-advsimd-reg-int-simd . isa.a64::cmhi-advsimd-int-simd)
             (isa.a64::shadd-advsimd . isa.a64::uhadd-advsimd)
             (isa.a64::sshr-advsimd-right-simd . isa.a64::ushr-advsimd-right-simd)
             (isa.a64::trn1-advsimd . isa.a64::trn2-advsimd)))
  (let ((v (second (assoc (car m) *a64-x86-tilings*))))
    (format t "~(~A~)'s plan as ~(~A~): ~(~A~)~%" (car m) (cdr m)
            (car (prove-guest-variant 'isa.a64::a64 (isel-host :x86) (cdr m) v)))))

;; 5. Two stores (STP): one store's place hid the other's, so a plan of the second store alone was proved;
;;    the front refuses such an instruction, and it runs in the interpreter
(format t "stp-64-off: ~D variants~%"
        (length (cdr (first (auto-pair-search 'isa.a64::a64 :x86 :names '(isa.a64::stp-64-off))))))

;; 6. The 64-bit arrangements (src/isel/match.lisp, VLANES-LE): a map of fewer lanes than the 128-bit
;;    register it is written to holds is the low bits of the whole register's map, which the lane tiles
;;    take; one written to a 64-bit register stays as written, and so does one whose body writes.
(let ((*isa-context* 'isa.a64::a64) (*print-pretty* nil)
      (lanes '(vlanes-le 16 4 (i) (logxor (lane-le 16 (reg isa.a64::vreg isa.a64::rn) i) 1))))
  (format t "four halfwords into a V register: ~S~%" (canon `(set-reg isa.a64::vreg isa.a64::rd ,lanes)))
  (format t "the same into an X register: ~S~%" (canon `(set-reg isa.a64::gpr isa.a64::rd ,lanes)))
  ;; (its operator alone: the write of QC binds a variable CANON names anew at each reading)
  (format t "four that set FPSR.QC, into a V register: ~S~%"
          (first (third (canon '(set-reg isa.a64::vreg isa.a64::rd
                                 (vlanes-le 16 4 (i) (progn (set-reg-field isa.a64::fpsr isa.a64::qc 1) i))))))))

;; 7. The lane alternatives of MAX, MIN, ABS and the negation (src/isel/x86vec.lisp, X86-LANE-ALTERNATIVES),
;;    each an identity of a lane's bits, here at 8 bits; and one that is not.
(show "a lane's signed maximum is the operand its comparison takes"
      (prove-same '(wrap 8 (max (sext 8 (:reg a)) (sext 8 (:reg b))))
                  '(wrap 8 (if (> (sext 8 (:reg a)) (sext 8 (:reg b))) (:reg a) (:reg b)))))
(show "an unsigned minimum likewise"
      (prove-same '(wrap 8 (min (wrap 8 (:reg a)) (wrap 8 (:reg b))))
                  '(wrap 8 (if (< (wrap 8 (:reg a)) (wrap 8 (:reg b))) (:reg a) (:reg b)))))
(show "a lane's absolute value is the greater of the lane and its negation, compared as lanes"
      (prove-same '(wrap 8 (abs (sext 8 (:reg a))))
                  '(wrap 8 (if (> (sext 8 (:reg a)) (sext 8 (wrap 8 (- 0 (:reg a))))) (:reg a) (- 0 (:reg a))))))
(show "a signed absolute difference is the maximum less the minimum"
      (prove-same '(wrap 8 (abs (- (sext 8 (:reg a)) (sext 8 (:reg b)))))
                  '(wrap 8 (- (if (> (sext 8 (:reg a)) (sext 8 (:reg b))) (:reg a) (:reg b))
                              (if (< (sext 8 (:reg a)) (sext 8 (:reg b))) (:reg a) (:reg b))))))
(show "the negation of a sign-extended lane is 0 less the lane"
      (prove-same '(wrap 8 (- (sext 8 (:reg a)))) '(wrap 8 (- 0 (:reg a)))))
(show "the absolute value is not the lane where it is negative (false)"
      (prove-same '(wrap 8 (abs (sext 8 (:reg a)))) '(wrap 8 (:reg a))))

;; Compare the two descriptions on an exact intermediate wide enough for
;; a full-width left shift. Include both possible incoming values of QC.
(dolist (w '(8 16 32 64))
  (dolist (u '(0 1))
    (dolist (flag '(nil t))
      (let* ((bits (1+ (* 2 w)))
             (v `(sext ,bits x))
             (old (if flag `(logior qc (,(if (= u 1) 'satu-p 'sats-p) ,w ,v))
                      `(wrap ,w (,(if (= u 1) 'satu 'sats) ,w ,v))))
             (lane (macroexpand-1 `(isa.a64::satq-lane ,w ,v ,u t ,flag)))
             (new (if flag `(if ,lane 1 qc) lane))
             (proof (prove-same old new :fields `((x . ,bits) (qc . 1)))))
        (unless (eq (car proof) :proved)
          (error "SatQ width ~D unsigned ~D flag ~S: ~S" w u flag proof))))))

;; 8. The shift amounts of the shifts by an immediate (src/isa/a64/vshift.lisp), written as immh's bits below its
;;    highest set bit, then immb, so that their range shows: the Sail's immh:immb - ESIZE (left) and
;;    2 ESIZE - immh:immb (right) for every encoding of each element size, immh's highest set bit ESIZE / 8.
(labels ((expand (x)
           (cond ((atom x) x)
                 ((member (car x) '(isa.a64::lshift isa.a64::rshift isa.a64::immhb)) (expand (macroexpand-1 x)))
                 (t (mapcar #'expand x)))))
  (let ((fields '((isa.a64::immh . 4) (isa.a64::immb . 3)))
        (hb '(logior (ash isa.a64::immh 3) isa.a64::immb)))
    (dolist (esize '(8 16 32 64))
      (let ((size `(= (ash isa.a64::immh ,(- 1 (integer-length (floor esize 8)))) 1)))
        (format t "~D-bit elements: the left shift's amount ~(~A~), the right shift's ~(~A~)~%" esize
                (car (prove-same `(- ,hb ,esize) (expand `(isa.a64::lshift ,esize)) :fields fields :assume size))
                (car (prove-same `(- ,(* 2 esize) ,hb) (expand `(isa.a64::rshift ,esize)) :fields fields
                                 :assume size)))))
    (format t "the left shift's amount of 16-bit elements read as 8-bit ones' (false): ~(~A~)~%"
            (car (prove-same `(- ,hb 16) (expand '(isa.a64::lshift 8)) :fields fields
                             :assume '(= (ash isa.a64::immh -1) 1))))))

;; 9. The lane alternatives themselves (X86-LANE-ALTERNATIVES) on the lanes A64's maps write (a64-vmap cuts each to
;;    the element), at 8 bits: every spelling given for one holds the same lane bits. The halving sums and differences
;;    (SHADD ... UHSUB) are given the and plus, or less, a halved exclusive or, which carries nothing out of the
;;    lane; MAX, MIN, ABS, SABD and UABD the branches of a comparison, each the lane as it is and cut to the
;;    lane, the two ways the x86 forms' lane bodies write theirs. Halving the sum of two lanes after the sum is
;;    cut to the lane is not the halved sum.
(let ((*lane-leaves* '(x y)) (xy '((x . 8) (y . 8))) (*print-pretty* nil))
  (dolist (c '(("SHADD" (wrap 8 (ash (+ (sext 8 x) (sext 8 y)) -1)))
               ("UHADD" (wrap 8 (ash (+ x y) -1)))
               ("SRHADD" (wrap 8 (ash (+ (sext 8 x) (sext 8 y) 1) -1)))
               ("SHSUB" (wrap 8 (ash (- (sext 8 x) (sext 8 y)) -1)))
               ("UHSUB" (wrap 8 (ash (- x y) -1)))
               ("SMAX" (wrap 8 (max (sext 8 x) (sext 8 y))))
               ("UMIN" (wrap 8 (min x y)))
               ("ABS" (wrap 8 (abs (sext 8 x))))
               ("SABD" (wrap 8 (abs (- (sext 8 x) (sext 8 y)))))
               ("UABD" (wrap 8 (abs (- x y))))))
    (let* ((alts (x86-lane-alternatives (second c) :lane8))
           (bad (remove-if (lambda (a) (eq (car (prove-same (second c) `(wrap 8 ,a) :fields xy)) :proved)) alts)))
      (format t "~A's lane: ~D spellings, ~D not the same lane~{ ~(~S~)~}~%~{  ~(~S~)~%~}"
              (first c) (length alts) (length bad) bad alts)))
  (show "an unsigned halved sum is not the lane's sum cut, then halved (false)"
        (prove-same '(wrap 8 (ash (+ x y) -1)) '(wrap 8 (ash (wrap 8 (+ x y)) -1)) :fields xy)))
