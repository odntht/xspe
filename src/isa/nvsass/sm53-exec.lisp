;;;; exec.lisp - SM53 as a guest: the executor, decoder, one lane's step and one warp's step with reconvergence.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after every file with DEFSM53s. A lane's step runs the 64-bit
;;;; word at its own pc where its guard holds: the predicate at 16-18
;;;; (pred), negated by bit 19 (pred-not) (ScarletNX forms.c), except for
;;;; the encodings that have no guard (*SM53-UNGUARDED*, flow.lisp).
;;;;
;;;; The scheduling words: the code starts with one, and every fourth word
;;;; from there is one (the 32 bytes from the lane's CODE hold a scheduling
;;;; word and three instructions; [MESAGM107] emitBRA moves a target that
;;;; falls on one to the word after it). They hold the hardware's issue
;;;; hints, which are not described: a lane whose next pc falls on one goes
;;;; to the word after it, whether it got there by falling through or by a
;;;; branch, a call or a pop.
;;;;
;;;; A warp step is the reconvergence (state.lisp): of the lanes launched
;;;; (the mask) that have not ended, the ones with the lowest pc run the
;;;; instruction there, each as its own lane step; the others wait. So the
;;;; lanes of a divergent branch run one side, then the other, and run
;;;; together again from the first pc where they meet (an SSY's target, a
;;;; loop's exit). This loop is where the warp width (+WARP+) enters. A
;;;; lane's exception stops the warp with the lane's pc at the instruction.

(in-package :isa.nvsass)

(defun sm53-illegal (cpu insn)
  (declare (type sm53 cpu) (type (unsigned-byte 64) insn) (ignore insn))
  (with-isa (sm53) (raise :illegal)))

(define-executor sm53-execute sm53 :illegal sm53-illegal)
(define-decoder sm53-decode sm53)

;; 1 when INSN is one of *SM53-UNGUARDED*, from their encodings' fixed bits
(defmacro sm53-unguarded-p (insn)
  `(if (or ,@(mapcar (lambda (name)
                       (let ((i (find name (isa-insn-list 'sm53) :key #'insn-name)))
                         (unless i (error "no SM53 instruction ~S" name))
                         `(= (logand ,insn ,(insn-mask i)) ,(insn-match i))))
                     *sm53-unguarded*))
       1 0))

;; the guard of INSN: 1 where it runs. The predicate at 16-18 negated by
;; bit 19; 1 for an encoding with no guard. A translator reads the same form
;; (src/isel/spvxl.lisp, :guard)
(defmacro sm53-guard (insn)
  `(if (= (sm53-unguarded-p ,insn) 1) 1 (pred-neg (bit-field ,insn 16 3) (bit-at ,insn 19))))

;; 1 when the word at PC is a scheduling word of the code at CODE
(defmacro sm53-sched-p (pc code) `(if (= (logand (wrap 64 (- ,pc ,code)) 31) 0) 1 0))

;; one lane's step at its pc: the fall-through, the instruction where the
;; guard holds, then the scheduling word skipped
(defun sm53-lane-step (cpu insn)
  (declare (type sm53 cpu) (type (unsigned-byte 64) insn))
  (with-isa (sm53)
    (setf (sm53-exc cpu) 0
          *shade-lane* (sm53-lane cpu))
    (step-begin)
    (when (= (sm53-guard insn) 1)
      (sm53-execute cpu insn))
    (when (= (sm53-exc cpu) 0)
      (step-end)
      (when (= (sm53-sched-p (sm53-pc cpu) (sm53-code cpu)) 1)
        (setf (sm53-pc cpu) (wrap 64 (+ (sm53-pc cpu) 8)))))))

;; the warp's lanes in MASK start at the first instruction of the code at
;; CODE (a scheduling word's address; the program's code, after its SPH),
;; with REGION the program region; their stacks empty
(defun sm53-warp-start (w mask code region)
  (declare (type sm53-warp w) (type (unsigned-byte 32) mask) (type (unsigned-byte 64) code region))
  (setf (sm53-warp-mask w) mask (sm53-warp-exc w) 0 (sm53-warp-pc w) (wrap 64 (+ code 8)))
  (dotimes (lane +warp+)
    (let ((cpu (aref (sm53-warp-lanes w) lane)))
      (setf (sm53-pc cpu) (wrap 64 (+ code 8)) (sm53-code cpu) code (sm53-region cpu) region
            (sm53-crs-depth cpu) 0 (sm53-done cpu) 0 (sm53-killed cpu) 0 (sm53-exc cpu) 0)))
  nil)

;; 1 when lane LANE of W was launched and has not ended
(defmacro sm53-live-p (w lane)
  `(and (= (bit-at (sm53-warp-mask ,w) ,lane) 1)
        (= (sm53-done (aref (sm53-warp-lanes ,w) ,lane)) 0)))

;; 1 when INSN is an SHFL
(defmacro sm53-shfl-p (insn)
  (let ((i (find 'shfl (isa-insn-list 'sm53) :key #'insn-name)))
    `(if (= (logand ,insn ,(insn-mask i)) ,(insn-match i)) 1 0)))

;; the lanes of W that run the SHFL INSN at PC, with their Ra from before it
(defun sm53-shfl-view (w pc insn)
  (declare (type sm53-warp w) (type (unsigned-byte 64) pc insn))
  (setq *sm53-shfl-lanes* 0 *shade-warp-lanes* 0)
  (dotimes (lane +warp+)
    (let ((cpu (aref (sm53-warp-lanes w) lane)))
      (when (and (sm53-live-p w lane) (= (sm53-pc cpu) pc) (= (with-isa (sm53) (sm53-guard insn)) 1))
        (let ((v (with-isa (sm53) (reg gpr (bit-field insn 8 8)))))
          (declare (type (unsigned-byte 32) v))
          (setf (aref *sm53-shfl-ra* lane) v (aref *shade-warp-vals* lane) v
                *sm53-shfl-lanes* (logior *sm53-shfl-lanes* (ash 1 lane))
                *shade-warp-lanes* *sm53-shfl-lanes*)))))
  nil)

;; one step of the warp: the live lanes at the lowest pc run its
;; instruction. 1 when it ran, 0 when no lane is live or a lane's exception
;; stopped the warp before
(defun sm53-warp-step (w)
  (declare (type sm53-warp w))
  (let ((pc 0) (any 0))
    (declare (type (unsigned-byte 64) pc) (type (unsigned-byte 1) any))
    (dotimes (lane +warp+)
      (when (sm53-live-p w lane)
        (let ((p (sm53-pc (aref (sm53-warp-lanes w) lane))))
          (when (or (= any 0) (< p pc)) (setf pc p any 1)))))
    (if (or (= any 0) (/= (sm53-warp-exc w) 0))
        0
        (let ((insn (with-isa (sm53) (mem 64 pc))))
          (declare (type (unsigned-byte 64) insn))
          (setf (sm53-warp-pc w) pc)
          (when (= (sm53-shfl-p insn) 1) (sm53-shfl-view w pc insn))
          (dotimes (lane +warp+)
            (when (and (= (sm53-warp-exc w) 0) (sm53-live-p w lane))
              (let ((cpu (aref (sm53-warp-lanes w) lane)))
                (when (= (sm53-pc cpu) pc)
                  (sm53-lane-step cpu insn)
                  (setf (sm53-warp-exc w) (sm53-exc cpu))))))
          (setq *sm53-shfl-lanes* 0 *shade-warp-lanes* 0)
          1))))

;; steps until no lane is live, an exception, or LIMIT steps: the steps run
(defun sm53-warp-run (w limit)
  (declare (type sm53-warp w) (type (unsigned-byte 32) limit))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop while (and (< n limit) (= (sm53-warp-step w) 1)) do (setf n (+ n 1)))
    n))

;; The modifiers a translator plans together (GUEST-FRONT's COMBINE), on top of each one alone: the sets a
;; Switch game's 8248 programs set at once, found there as first refusals (an FFMA negated and saturated, an
;; FADD or F2F negated or rounded to an integer under FTZ, a TEXS of floats with no second destination).
;; Every pair of changes would be every field's: an IADD3's searched past ctil's cons container.
(defparameter *sm53-modifier-sets*
  '((neg-b sat) (neg-c sat) (neg-a sat) (abs-a sat) (abs-b sat)
    (neg-b ftz) (neg-a ftz) (abs-a ftz) (abs-b ftz) (ftz half)
    (abs-a neg-a) (abs-b neg-b) (neg-a neg-b) (abs-a abs-b) (neg-a abs-b)
    (ftz abs-a neg-a) (ftz abs-b neg-b) (sat ftz)
    (neg-a sat ftz) (neg-b sat ftz) (abs-a sat ftz) (abs-b sat ftz) (neg-c ftz) (neg-c sat ftz)
    (abs-a neg-a sat) (abs-b neg-b sat) (abs-a neg-a sat ftz) (abs-b neg-b sat ftz)
    (neg-a neg-b ftz) (neg-a neg-b sat) (neg-a neg-b sat ftz)
    (abs-a abs-b ftz) (abs-a abs-b sat) (abs-a abs-b sat ftz)
    (abs-a neg-b ftz) (abs-a neg-b sat) (abs-a neg-b sat ftz)
    (neg-a abs-b ftz) (neg-a abs-b sat) (neg-a abs-b sat ftz)
    (abs-a neg-a neg-b ftz) (abs-a neg-a abs-b ftz) (abs-a neg-a abs-b neg-b ftz)
    (ftz int-rnd) (int-rnd sat) (neg-b int-rnd) (abs-b int-rnd)
    (ftz neg-b int-rnd) (ftz abs-b int-rnd) (ftz sat int-rnd)
    (fmz sat) (fmz neg-b) (fmz neg-c) (abs-a neg-b) (neg-b neg-c)
    (neg-b neg-c sat) (neg-b neg-c ftz) (neg-b neg-c sat ftz)
    (fmz neg-b sat) (fmz neg-c sat) (fmz neg-b neg-c) (fmz neg-b neg-c sat)
    (ftz bf) (ftz bf neg-a) (ftz bf neg-b) (ftz bf abs-a) (ftz bf abs-b)
    (ftz bf abs-a neg-a) (ftz bf abs-b neg-b) (ftz bf neg-a neg-b) (ftz bf abs-a abs-b)
    (ftz bf abs-a neg-b) (ftz bf neg-a abs-b)
    (ftz bf abs-a neg-a neg-b) (ftz bf abs-a neg-a abs-b) (ftz bf abs-a neg-a abs-b neg-b)
    (bf abs-a) (bf abs-b) (bf neg-a) (bf neg-b)
    (bf abs-a neg-a) (bf abs-b neg-b) (bf neg-a neg-b) (bf abs-a abs-b) (bf abs-a neg-b) (bf neg-a abs-b)
    (ftz cc) (rd cc) (rd ftz cc) (rd ftz abs-a cc)
    (signed cc rd) (cc src-signed dst-signed) (rd cc src-signed dst-signed) (bop pred-s-not)
    (fp32 rd2) (mode sat) (idx sat) (idx mode) (idx mode sat) (output size) (dyn size)
    (aoffi ms) (lod aoffi) (lod array) (aoffi dc) (lod aoffi dc) (array dc) (lod array dc) (lod array aoffi dc)
    (array aoffi) (array aoffi dc) (array ms) (lod ms) (lod array ms) (lod aoffi ms) (lod array aoffi ms)
    (inv-a inv-b) (inv-a rd) (inv-b rd) (inv-a inv-b rd) (bf signed)
    (abs-b signed) (neg-b signed) (abs-b neg-b signed) (half signed)
    (ftz neg-b signed) (ftz abs-b signed) (ftz abs-b neg-b signed)
    (abs-b src-signed) (neg-b src-signed) (abs-b neg-b src-signed) (w signed)
    (hi a-signed b-signed) (imm-sign b50)
    (b28 b29 f34w13) (b28 b29 f34w13 f30w2)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *sm53-xl-names*
    '(exit nop depbar vote-vtg mov-r mov-c mov-i mov32i iadd-r iadd-c iadd-i iadd32i iadd3-r iadd3-c iadd3-i
      iscadd-r iscadd-c iscadd-i iscadd32i lop-r lop-c lop-i lop32i lop3-r lop3-c lop3-i sel-r sel-c sel-i
      iset-r iset-c iset-i isetp-r isetp-c isetp-i imnmx-r imnmx-c imnmx-i shl-r shl-c shl-i shr-r shr-c shr-i
      shf-lr shf-li shf-rr shf-ri popc-r popc-c popc-i flo-r flo-c flo-i
      bfe-r bfe-c bfe-i bfi-r bfi-rc bfi-cr bfi-i prmt-r prmt-rc prmt-cr prmt-i
      imul-r imul-c imul-i imul32i imad-r imad-rc imad-cr imad-i imad32i xmad-r xmad-rc xmad-cr xmad-i
      lea-lr lea-lc lea-li lea-hr lea-hc
      icmp-r icmp-rc icmp-cr icmp-i i2i-r i2i-c i2i-i i2f-r i2f-c i2f-i pset psetp cset csetp
      p2r-r p2r-c p2r-i r2p-r r2p-c r2p-i s2r cs2r shfl
      bra brx jmp jmx ssy sync pbk brk cal jcal pret ret pcnt pexit cont kil
      bar membar cctl cctll bpt ide
      fadd-r fadd-c fadd-i fadd32i fmul-r fmul-c fmul-i fmul32i
      ffma-r ffma-rc ffma-cr ffma-i ffma32i fmnmx-r fmnmx-c fmnmx-i fset-r fset-c fset-i fsetp-r fsetp-c fsetp-i
      fcmp-r fcmp-rc fcmp-cr fcmp-i fchk-r fchk-c fchk-i rro-r rro-c rro-i mufu fswzadd
      f2f-r f2f-c f2f-i f2i-r f2i-c f2i-i
      dadd-r dadd-c dadd-i dmul-r dmul-c dmul-i dfma-r dfma-rc dfma-cr dfma-i
      dmnmx-r dmnmx-c dmnmx-i dset-r dset-c dset-i dsetp-r dsetp-c dsetp-i
      hadd2-r hadd2-c hadd2-i hadd2-32i hmul2-r hmul2-c hmul2-i hmul2-32i
      hfma2-r hfma2-cr hfma2-rc hfma2-i hfma2-32i
      hset2-r hset2-c hset2-i hsetp2-r hsetp2-c hsetp2-i
      vadd vmnmx vabsdiff vmad vset vsetp vshl vshr
      ldc ldg stg ldl stl al2p ald ast ipa isberd
      texs tlds tld4s tex tld tld4 txq txd tmml tex-b tld-b tld4-b txq-b txd-b tmml-b)
    "Host-neutral SM53 instruction list lowered by runtime shader translators (shared by SPIR-V and DXIL)."))
