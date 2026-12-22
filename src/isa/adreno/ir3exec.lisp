;;;; ir3exec.lisp - a guest Adreno's compute: an ir3 program run on a work group's fibers in lockstep, by the instructions' described meanings.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The reference the raw back end (src/isel/grvadreno.lisp) is checked against without a device, as
;;;; src/isa/i915/euexec.lisp is gen 9's. Evaluated only (tests load it after the model's files): each word is
;;;; decoded by ir3-decode; an ALU instruction or a mov is its DEFINSN (alu.lisp) run on the fiber, another one's
;;;; fields are read by name from the leaf (gen/ir3.lisp).
;;;;
;;;; The fibers of a work group run in lockstep: each step takes the lowest program counter among the fibers that
;;;; run, and every fiber there executes that instruction (lane order, for memory and atomics): a branch sends
;;;; each its own way, and they meet again where their counters do (Mesa's (jp) points), as the hardware's
;;;; branch stack has them. A fiber at bar waits until every fiber that has not ended is at one. Timing is not
;;;; modelled: nops, (sy), (ss) and (jp) do nothing here, so a program this passes may still need the
;;;; device for its latencies (tests/isa/adreno/grvkdev.lisp).
;;;;
;;;; A fiber's registers: 256 components (r0.x .. r63.w; r48..r55 are shared, the group's one file, which an ALU
;;;; instruction or a mov writes for the first fiber alone; a0.x is 244, a1.x is 245, p0.x is 248).
;;;; At the start r0.x is its id in the group, r48.x the group's id; everything else 0. The constants c[] are given;
;;;; UAV U of bindless base 0 is the words of MEM from BASES[U], element I its word I. atomic.b.*'s first source is a
;;;; tuple (Mesa's emit_intrinsic_atomic_ssbo, and the F8: .x gets old, .y is data or cmp, .z is data for cmpxchg).
;;;;
;;;;   (ir3-exec code n groups local consts mem bases &optional inputs) -> 1, or 0 after saying why (an instruction
;;;;                                                     it does not take, a counter out of the program, a step limit)
;;;;
;;;; A fragment program (INPUTS given: grvrun.lisp's frame layout, input component k of lane l at k * 8 + l, at most
;;;; 8 lanes): bary.f and flat.b of component k read the lane's input k (the interpolation is the caller's); the lanes
;;;; are 2x2 quads (lane 4q + i: i 0 at (x, y), 1 at (x + 1, y), 2 at (x, y + 1), 3 at (x + 1, y + 1)); dsxpp.1 (and
;;;; its .p half: Mesa's pair) the fine difference, the lane's row's right lane less its left, dsypp.1 its column's
;;;; bottom less its top; dsx and dsy the coarse one, lane 1 less lane 0 and lane 2 less lane 0 for the whole quad
;;;; (what the a610 gave); each an f32 difference as ir3 computes one (denormals flushed: alu.lisp's); kill marks the
;;;; lanes p0 holds for (their bits in *IX-KILLED*), which run on for their quad's derivatives and write no memory:
;;;; the hardware's kill is Mesa's demote too (ir3_compiler_nir.c emits both as OPC_KILL, instr-a3xx.h's OPC_DEMOTE
;;;; being a logical opcode). The lanes' registers at the end are *IX-REGS*'.
;;;; A sample (sam, samb, saml, samgq, samgp0..3, isam, isaml, isamm, gather4*, getlod, getsize, getbuf, getinfo,
;;;; rgetpos, img_bindless*) calls *IX-SAMPLER*: (funcall *ix-sampler* name tex samp sources second p lane) -> 4 words.

(in-package :isa.adreno)

(defvar *ix-fns*
  (let ((h (make-hash-table :test 'equal)))
    (dolist (i (isa-insn-list 'adreno) h) (setf (gethash (insn-doc i) h) (insn-fn i))))
  "an instruction's name -> its DEFINSN's function (fiber word): the ALU's and mov's")

(defun ix-field (leaf name word)
  "field NAME of WORD (LEAF's), or nil when the leaf has none"
  (let ((f (find name (ir3-leaf-fields leaf) :key #'first :test #'string=)))
    (and f (ldb (byte (1+ (- (third f) (second f))) (second f)) word))))

(defun ix-type-half-p (code) (member code '(0 2 4 6 7)))

(defun ix-type-bytes (code)
  (cond ((member code '(6 7)) 1)
        ((member code '(0 2 4)) 2)
        (t 4)))

(defun ix-type-shift (code)
  (cond ((>= code 6) 0)
        ((ix-type-half-p code) 1)
        (t 2)))

(defmacro ix-r (fiber n)
  "FIBER's full register component N, a place: r48.x to r55.w are the shared file's"
  `(aref (if (= (ash ,n -5) 6) (fiber-shared ,fiber) (fiber-gpr ,fiber)) (if (= (ash ,n -5) 6) (logand ,n 31) ,n)))

(defun ix-read-reg-typed (cpu reg type)
  (with-isa (adreno) (if (ix-type-half-p type) (ir3-reg 16 (logand reg 255)) (ir3-reg 32 (logand reg 255)))))

(defun ix-write-reg-typed (cpu reg type val)
  (with-isa (adreno)
    (if (ix-type-half-p type) (ir3-set-reg 16 (logand reg 255) (wrap 16 val)) (ir3-set-reg 32 (logand reg 255) (wrap 32 val)))))

(defun ix-multisrc (cpu v)
  "a #multisrc's value at 32 bits (bary.f's and flat.b's component)"
  (let ((k (ldb (byte 6 8) v)) (n (ldb (byte 8 0) v))) (with-isa (adreno) (ir3-multisrc 32 nil k n 0))))

(defvar *ix-killed* 0 "the lanes a fragment program killed (a bit a lane)")
(defvar *ix-sampler* nil "a fragment program's texture unit: (name tex samp sources second p lane) -> 4 words")
(defvar *ix-regs* nil "the lanes' registers when the last group ended")
(defvar *ix-bool-cf-mask* 0 "32-bit shader boolean control-flow mask for brac.N (SP_*_BOOLEAN_CF_MASK)")
(defvar *ix-local-mem* nil "optional workgroup local memory dword array (auto-allocated if nil)")
(defvar *ix-ubos* nil "optional vector of UBO dword arrays for ldc / ldc.k")
(defvar *ix-shared-consts* nil "optional shared constants array for stsc (HLSQ_SHARED_CONSTS_IMM)")
(defvar *ix-resinfo* nil "optional callback (uav dim) -> (w h d) for resinfo/resinfo.b")
(defvar *ix-resbase* nil "optional callback (uav) -> (lo hi) for resbase")
(defvar *ix-ray* nil "optional callback (bvh-lo bvh-hi idx ray flags lane) -> 5 words for ray_intersection")
(defvar *ix-sp-id* 0 "hardware SP ID returned by getspid")
(defvar *ix-aliases* nil "alias table entries recorded by alias instructions: ((scope dst src src-type size) ...)")

(defun ix-derivative (name vals l)
  "dsx, dsy (coarse), dsxpp.1 or dsypp.1 (fine: NAME) at lane L from the quad's values VALS (one a lane)"
  (let* ((q (* 4 (floor l 4))) (i (if (member name '("dsx" "dsy") :test #'string=) 0 (- l q)))
         (x (member name '("dsx" "dsxpp.1") :test #'string=))
         (hi (aref vals (+ q (if x (logior i 1) (logior i 2)))))
         (lo (aref vals (+ q (if x (logand i 2) (logand i 1))))))
    (fdaz :f32 (fsub :f32 :rne (fdaz :f32 hi) (fdaz :f32 lo)))))

(defun ix-atomic-op (op old val cmp type)
  "compute the new 32-bit value for an atomic RMW operation OP (signed/unsigned min/max by TYPE)"
  (let ((signed (= type 5)))
    (ecase op
      (:add (wrap 32 (+ old val)))
      (:xchg (wrap 32 val))
      (:cmpxchg (if (= old cmp) (wrap 32 val) old))
      (:min (if signed (wrap 32 (min (sext 32 old) (sext 32 val))) (min old val)))
      (:max (if signed (wrap 32 (max (sext 32 old) (sext 32 val))) (max old val)))
      (:and (logand old val))
      (:or (logior old val))
      (:xor (logxor old val)))))

(defun ix-atomic-kind (name)
  "extract (:family :op) from an atomic instruction name, or nil"
  (let ((families '(("atomic.b." . :bindless) ("atomic.g." . :global)
                    ("atomic.s." . :ssbo-legacy) ("atomic." . :local))))
    (dolist (fam families nil)
      (let ((pre (car fam)))
        (when (and (> (length name) (length pre))
                   (string= name pre :end1 (length pre)))
          (let ((tail (subseq name (length pre))))
            (return (cons (cdr fam)
                          (cond ((string= tail "add") :add)
                                ((string= tail "xchg") :xchg) ((string= tail "cmpxchg") :cmpxchg)
                                ((string= tail "min") :min) ((string= tail "max") :max)
                                ((string= tail "and") :and) ((string= tail "or") :or)
                                ((string= tail "xor") :xor) (t nil))))))))))

;;; Timing is not run, but one rule is checked: an ALU result (cat1, cat2, cat3) read by an instruction that is not
;;; the ALU's (cat4, cat5, cat6) waits 6 slots (Mesa's ir3_delayslots: the a6xx's non_alu; "worst case is cat1-3
;;; (alu) -> cat4/5 needing 6 cycles"); the M3's rcp read the old value 3 slots after a mov. A branch, or a jump's
;;; target, ends what the check knows of the writes.

(defun ix-reads (name f)
  "the registers instruction NAME (its fields F) reads, for the delay check: the non-ALU ones grvadreno writes"
  (flet ((gpr (v) (if (or (= (logand v #x3800) #x2000) (= (logand v #x1800) #x1000)) nil (list (logand v #xFF)))))
    (cond ((member name '("rcp" "rsq" "sqrt" "log2" "exp2" "sin" "cos") :test #'string=) (gpr (funcall f "SRC")))
          ((member name '("dsx" "dsy" "dsxpp.1" "dsypp.1") :test #'string=) (list (funcall f "SRC1")))
          ((member name '("sam" "samb" "saml" "samgq") :test #'string=)
           (append (loop for i below (if (string= name "samgq") 8 2) collect (+ (funcall f "SRC1") i))
                   (when (member name '("samb" "saml") :test #'string=) (list (funcall f "SRC2")))))
          ((string= name "ldib.b") (list (funcall f "SRC2")))
          ((string= name "stib.b") (list (funcall f "SRC1") (funcall f "SRC2")))
          ((member name '("atomic.b.add" "atomic.b.and" "atomic.b.or" "atomic.b.xor"
                          "atomic.b.min" "atomic.b.max" "atomic.b.xchg")
                   :test #'string=)
           (list (1+ (funcall f "SRC1")) (funcall f "SRC2"))))))

(defun ir3-check-delays (code n)
  "every non-ALU read of an ALU result fewer than 6 slots after it -> a list of (reader writer slots), nil when none"
  (let ((written (make-hash-table)) (targets (make-hash-table)) (cycle 0) (bad nil))
    (flet ((decode (pc)
             (let* ((word (aref code pc)) (i (ir3-decode (ldb (byte 32 0) word) (ldb (byte 32 32) word)))
                    (leaf (and (>= i 0) (nth i (ir3-leaves)))))
               (values leaf (and leaf (ir3-leaf-name leaf)) (lambda (fname) (ix-field leaf fname word))))))
      (dotimes (pc n)
        (multiple-value-bind (leaf name f) (decode pc)
          (when (and leaf (member name '("br" "jump") :test #'string=))
            (setf (gethash (+ pc (sext 32 (funcall f "IMMED"))) targets) t))))
      (dotimes (pc n (nreverse bad))
        (multiple-value-bind (leaf name f) (decode pc)
          (when (gethash pc targets) (clrhash written))
          (when leaf
            (let ((chain (ir3-leaf-prop leaf :chain)))
              (dolist (r (ix-reads name f))
                (let ((w (gethash r written)))
                  (when (and w (< (- cycle (cdr w)) 7)) (push (list pc (car w) (- cycle (cdr w) 1)) bad))))
              (when (and (intersection chain '("#instruction-cat1" "#instruction-cat2" "#instruction-cat3") :test #'string=)
                         (funcall f "DST") (< (funcall f "DST") 248))
                ;; a cov to a 16-bit type writes half register DST: full component DST / 2
                (setf (gethash (if (member (funcall f "DST_TYPE") '(0 2 4)) (ash (funcall f "DST") -1) (funcall f "DST"))
                               written)
                      (cons pc cycle)))
              (incf cycle (if (string= name "nop") (1+ (or (funcall f "REPEAT") 0)) 1))
              (when (member name '("br" "jump") :test #'string=) (clrhash written)))))))))

(defun ir3-exec (code n groups local consts mem bases &optional inputs)
  (setq *ix-killed* 0 *ix-aliases* nil)
  (let ((regs (make-array local)) (gprs (make-array local)) (privs (make-array local)) (steps 0))
    (setq *ix-regs* gprs)
    (dotimes (g groups 1)
      (let ((lmem (or *ix-local-mem* (make-array 1024 :initial-element 0)))
            (shared (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)))
        (setf (aref shared 0) g (aref *ir3-wave* 5) 0)
        (dotimes (l local)
          (let ((r (make-ir3 :shared shared :konst consts :lane l :cf-mask *ix-bool-cf-mask*)))
            (setf (ix-r r 0) l (aref regs l) r (aref gprs l) (fiber-gpr r)
                  (aref privs l) (make-array 256 :initial-element 0))))
        (loop
          ;; the lowest counter among the fibers that run: not ended, not at a barrier
          (let ((pc nil))
            (loop for r across regs
                  when (and (= (fiber-done r) 0) (= (fiber-waits r) 0))
                    do (setq pc (if pc (min pc (ash (fiber-pc r) -3)) (ash (fiber-pc r) -3))))
            (unless pc
              ;; none runs: all ended, or the rest at a barrier, which opens
              (if (some (lambda (r) (= (fiber-waits r) 1)) regs)
                  (loop for r across regs do (setf (fiber-waits r) 0))
                  (return (dotimes (l local) (dotimes (k 32) (setf (aref (aref gprs l) (+ 192 k)) (aref shared k)))))))
            (when pc
              (when (or (>= pc n) (> (incf steps) 50000000))
                (format t "ir3exec: group ~D: ~A~%" g (if (>= pc n) (format nil "counter ~D past the program's ~D" pc n)
                                                          "past 50000000 steps"))
                (return-from ir3-exec 0))
              (let* ((word (aref code pc)) (i (ir3-decode (ldb (byte 32 0) word) (ldb (byte 32 32) word)))
                     (leaf (or (and (>= i 0) (nth i (ir3-leaves)))
                               ;; a8xx erratum M-2: mova.r overlaps mov-immed/mov-gpr at DST=a0.x, DST_REL=1
                               (and (= i -2) (>= (ir3-gen) 800)
                                    (find-if (lambda (l)
                                               (and (member (ir3-leaf-name l) '("mova-r-immed" "mova-r-gpr") :test #'string=)
                                                    (= (logand word (ir3-leaf-prop l :fixed)) (ir3-leaf-prop l :match))))
                                             (ir3-leaves)))))
                     (name (and leaf (ir3-leaf-name leaf))))
                (unless leaf
                  (format t "ir3exec: word ~D ~16,'0X decodes to no instruction (~D)~%" pc word i)
                  (return-from ir3-exec 0))
                (when (ir3-no-source name)
                  (format t "ir3exec: word ~D: ~A is refused: ~A~%" pc name (ir3-no-source name))
                  (return-from ir3-exec 0))
                (let ((fields nil) (fn (gethash name *ix-fns*)))
                  (flet ((f (fname) (let ((c (assoc fname fields :test #'string=)))
                                      (if c (cdr c)
                                          (let ((v (ix-field leaf fname word))) (push (cons fname v) fields) v)))))
                    ;; the fibers here, and those of them the instruction has an effect for: all but the ones predt or
                    ;; predf turned off, which predt, predf and prede reach too
                    (let* ((at-pc (loop for r across regs for l from 0
                                        when (and (= (fiber-done r) 0) (= (fiber-waits r) 0) (= (fiber-pc r) (* 8 pc)))
                                          collect l))
                           (active (if (member name '("predt" "predf" "prede") :test #'string=)
                                       at-pc
                                       (remove-if (lambda (l) (= (fiber-on (aref regs l)) 0)) at-pc)))
                           (active-mask (let ((m 0)) (dolist (l active m) (setq m (logior m (ash 1 l))))))
                           (first-active (first active))
                           ;; snapshot lane values before any lane writes for cross-lane ops
                           (vals (and (member name '("dsx" "dsy" "dsxpp.1" "dsypp.1"
                                                     "brcst.active" "quad_shuffle.brcst" "quad_shuffle.horiz"
                                                     "quad_shuffle.vert" "quad_shuffle.diag" "shfl")
                                              :test #'string=)
                                      (let* ((sf "SRC1") (tp (or (f "TYPE") 3))
                                             (v (make-array local :initial-element 0)))
                                        (dotimes (l local v)
                                          (setf (aref v l) (ix-read-reg-typed (aref regs l) (f sf) tp))))))
                           ;; an ALU instruction or a mov that writes the shared file runs for the first lane alone
                           (dst (and fn (or (f "DST") (f "DST0"))))
                           (once (and dst (= (ash dst -5) 6) (not (eql (f "DST_REL") 1)))))
                      ;; what a DEFINSN reads of the other fibers
                      (when fn
                        (setf (aref *ir3-wave* 0) active-mask)
                        (when (member name '("bany" "ball") :test #'string=)
                          (dotimes (c 4)
                            (setf (aref *ir3-wave* (1+ c))
                                  (loop for l in active when (/= (ix-r (aref regs l) (+ 248 c)) 0) sum (ash 1 l)))))
                        (when (member name '("movs-immed" "movs-a0") :test #'string=)
                          (fill *ir3-peers* 0)
                          (dotimes (l local) (replace *ir3-peers* (aref gprs l) :start1 (* 256 l)))))
                      (dolist (l at-pc)
                        (let ((r (aref regs l)))
                          (setf (fiber-npc r) (+ (fiber-pc r) 8))
                          (when (member l active)
                                   (cond
                                     ;; ---- the ALU's, flow and the moves ----
                                     (fn (when (or (not once) (= l first-active)) (funcall fn r word))
                                         (when (= (fiber-killed r) 1) (setq *ix-killed* (logior *ix-killed* (ash 1 l)))))
                                     ;; ---- cat0 & cat7 ----
                                     ((member name '("fence" "sleep" "icinv" "dccln" "dcinv" "dcflu" "ccinv") :test #'string=))
                                     ((string= name "bar") (setf (fiber-waits r) 1))
                                     ((string= name "alias")
                                      (when (= l first-active)
                                        (push (list (logior (ash (f "SCOPE_HI") 1) (f "SCOPE_LO"))
                                                    (f "DST") (f "SRC") (f "SRC_REG_TYPE") (f "TYPE_SIZE"))
                                              *ix-aliases*)))
                                     ;; ---- cat2 interpolation ----
                                     ((member name '("bary.f" "flat.b") :test #'string=)
                                      (unless inputs
                                        (format t "ir3exec: word ~D: ~A in a program given no inputs~%" pc name)
                                        (return-from ir3-exec 0))
                                      (setf (ix-r r (f "DST"))
                                            (aref inputs (+ (* 8 (ix-multisrc r (f "SRC1"))) l))))
                                     ;; ---- cat3 wmm / wmm.accu ----
                                     ((member name '("wmm" "wmm.accu") :test #'string=)
                                      (let* ((accu (string= name "wmm.accu"))
                                             (s1 (logand (f "SRC1") #xFF)) (s2 (f "SRC2"))
                                             (s3 (logand (f "SRC3") #xFFF))
                                             (dst (f "DST"))
                                             (reps (ash 1 (floor s3 32)))
                                             (f32 (= (f "FULL") 1)) (df32 (= (f "DST_FULL") 1))
                                             (neg1 (= (f "SRC1_NEG") 1)) (neg2 (= (f "SRC2_NEG") 1))
                                             (stype (if f32 1 0)) (dtype (if df32 1 0))
                                             (ysum 0))
                                        (flet ((fin (isf32 v) (if isf32 (ir3-fin :f32 v) (ir3-fin :f16 v)))
                                               (fout (isf32 v) (if isf32 (ir3-fout :f32 v) (ir3-fout :f16 v)))
                                               (fa (isf32 a b) (if isf32 (fadd :f32 :rne a b) (fadd :f16 :rne a b)))
                                               (fm (isf32 a b) (if isf32 (fmul :f32 :rne a b) (fmul :f16 :rne a b))))
                                          (dotimes (k 4)
                                            (let* ((yv (ix-read-reg-typed r (+ s2 k) stype))
                                                   (yv (if neg2 (logxor yv (if f32 #x80000000 #x8000)) yv)))
                                              (setq ysum (if (= k 0) (fin f32 yv)
                                                             (fout f32 (fa f32 ysum (fin f32 yv)))))))
                                          (let ((res (make-array 4 :initial-element 0)))
                                            (dotimes (k 4)
                                              (let* ((xv (ix-read-reg-typed r (+ s1 k) stype))
                                                     (xv (if neg1 (logxor xv (if f32 #x80000000 #x8000)) xv))
                                                     (p (fout f32 (fm f32 (fin f32 xv) ysum))))
                                                (setf (aref res k)
                                                      (cond ((eq f32 df32) p)
                                                            (df32 (fcvt :f32 :f16 :rne p))
                                                            (t (fcvt :f16 :f32 :rne p))))))
                                            (dotimes (rep reps)
                                              (dotimes (k 4)
                                                (let* ((idx (+ dst (* rep 4) k))
                                                       (v (aref res k))
                                                       (out (if (and accu (not (and (= rep 0) (= k 0))))
                                                                (fout df32 (fa df32
                                                                               (fin df32 (ix-read-reg-typed r idx dtype))
                                                                               (fin df32 v)))
                                                                v)))
                                                  (ix-write-reg-typed r idx dtype out))))))))
                                     ;; ---- cat5 derivatives, shuffles, textures ----
                                     ((member name '("dsx" "dsy" "dsxpp.1" "dsypp.1") :test #'string=)
                                      (setf (ix-r r (f "DST")) (ix-derivative name vals l)))
                                     ((string= name "brcst.active")
                                      (let* ((cs (ash 2 (f "W"))) (half (ash cs -1))
                                             (c0 (* cs (floor l cs))) (pos (- l c0))
                                             (tp (f "TYPE")))
                                        (when (>= pos half)
                                          (let ((src-lane nil))
                                            (loop for k from (+ c0 half -1) downto c0
                                                  when (logbitp k active-mask)
                                                    do (setq src-lane k) (return))
                                            (when src-lane
                                              (ix-write-reg-typed r (f "DST") tp (aref vals src-lane)))))))
                                     ((member name '("quad_shuffle.brcst" "quad_shuffle.horiz"
                                                     "quad_shuffle.vert" "quad_shuffle.diag") :test #'string=)
                                      (let* ((q (* 4 (floor l 4))) (tp (f "TYPE"))
                                             (src-lane (cond ((string= name "quad_shuffle.horiz") (logxor l 1))
                                                             ((string= name "quad_shuffle.vert") (logxor l 2))
                                                             ((string= name "quad_shuffle.diag") (logxor l 3))
                                                             (t (+ q (logand (ix-r r (f "SRC2")) 3))))))
                                        (when (< src-lane local)
                                          (ix-write-reg-typed r (f "DST") tp (aref vals src-lane)))))
                                     ((member name '("sam" "samb" "saml" "samgq" "samgp0" "samgp1" "samgp2" "samgp3"
                                                     "isam" "isaml" "isamm" "gather4r" "gather4g" "gather4b" "gather4a"
                                                     "getlod" "getsize" "getbuf" "getinfo" "rgetpos"
                                                     "img_bindless" "img_bindless.hof" "img_bindless.pcmn")
                                              :test #'string=)
                                      (unless *ix-sampler*
                                        (format t "ir3exec: word ~D: ~A with no *ix-sampler* given~%" pc name)
                                        (return-from ir3-exec 0))
                                      (when (and (member name '("sam" "samb" "saml" "samgq") :test #'string=)
                                                 (not (and (= (f "S2EN_BINDLESS") 1) (= (ash (f "TEX") -4) 6))))
                                        (format t "ir3exec: word ~D: ~A with no sampler given or not by bindless immediate indices~%"
                                                pc name)
                                        (return-from ir3-exec 0))
                                      (let* ((p (or (f "P") 0)) (src (f "SRC1"))
                                             (m (cond ((member name '("samgq" "samgp0" "samgp1" "samgp2" "samgp3") :test #'string=) 8)
                                                      ((member name '("getbuf" "getinfo") :test #'string=) 0)
                                                      ((member name '("getsize" "rgetpos") :test #'string=) 1)
                                                      (t (+ 2 p))))
                                             (tex (if (= (or (f "S2EN_BINDLESS") 0) 1) (logand (f "TEX") 15) (f "TEX")))
                                             (samp (or (f "SAMP") (f "MATCH_MODE") 0))
                                             (second (if (member name '("samb" "saml" "isaml" "img_bindless" "img_bindless.pcmn")
                                                                 :test #'string=)
                                                         (ix-r r (f "SRC2")) 0))
                                             (res (funcall *ix-sampler* name tex samp
                                                           (loop for k below m collect (ix-r r (+ src k)))
                                                           second p l)))
                                        (dotimes (k 4)
                                          (when (logbitp k (f "WRMASK"))
                                            (ix-write-reg-typed r (+ (f "DST") k) (or (f "TYPE") 1) (nth k res))))))
                                     ;; ---- cat6 memory, constants, shfl, IDs, atomics ----
                                     ((member name '("ldib.b" "stib.b") :test #'string=)
                                      (let* ((off (if (= (f "HAS_OFFSET") 1)
                                                      (logior (ash (f "OFFSET_HI") 5) (f "OFFSET_LO")) 0))
                                             (at (+ (aref bases (f "UAV")) (ix-r r (f "SRC2")) off))
                                             (d (f "SRC1"))
                                             (cnt (1+ (f "TYPE_SIZE_MINUS_ONE")))
                                             (tp (f "TYPE")))
                                        (when (> (+ at cnt) (length mem))
                                          (format t "ir3exec: ~A at word ~D past the memory's ~D~%" name at (length mem))
                                          (return-from ir3-exec 0))
                                        (dotimes (k cnt)
                                          (cond ((string= name "ldib.b")
                                                 (ix-write-reg-typed r (+ d k) tp (aref mem (+ at k))))
                                                ((logbitp l *ix-killed*))
                                                (t (setf (aref mem (+ at k)) (ix-read-reg-typed r (+ d k) tp)))))))
                                     ((member name '("ldib" "ldgb" "stib" "stgb") :test #'string=)
                                      (let* ((uav (if (= (f "UAV_IM") 1) (f "UAV") (ix-r r (f "UAV"))))
                                             (idx (if (= (f "SRC2_IM") 1) (f "SRC2") (ix-r r (f "SRC2"))))
                                             (at (+ (aref bases uav) idx))
                                             (cnt (1+ (f "TYPE_SIZE_MINUS_ONE")))
                                             (tp (f "TYPE")))
                                        (when (> (+ at cnt) (length mem))
                                          (format t "ir3exec: ~A at word ~D past the memory's ~D~%" name at (length mem))
                                          (return-from ir3-exec 0))
                                        (dotimes (k cnt)
                                          (cond ((member name '("ldib" "ldgb") :test #'string=)
                                                 (ix-write-reg-typed r (+ (f "DST") k) tp (aref mem (+ at k))))
                                                ((logbitp l *ix-killed*))
                                                (t (setf (aref mem (+ at k)) (ix-read-reg-typed r (+ (f "SRC1") k) tp)))))))
                                     ((member name '("ldg" "ldg.a" "stg" "stg.a") :test #'string=)
                                      (let* ((tp (f "TYPE"))
                                             (s1 (f "SRC1"))
                                             (base-addr (if (= (or (f "SRC1_CONST") 0) 1)
                                                            (aref consts s1)
                                                            (ix-r r s1)))
                                             (byte-off
                                               (cond ((string= name "ldg") (sext 13 (f "OFF")))
                                                     ((string= name "stg")
                                                      (sext 13 (logior (ash (f "OFF_HI") 8) (f "OFF_LO"))))
                                                     ((f "SRC2_SHIFT") ; a6xx ldg.a / stg.a
                                                      (ash (+ (ash (ix-r r (f "SRC2")) (f "SRC2_SHIFT")) (f "OFF"))
                                                           (ix-type-shift tp)))
                                                     (t ; a7xx+ ldg.a / stg.a
                                                      (+ (ix-r r (f "SRC2")) (f "OFF")))))
                                             (word-idx (ash (+ base-addr byte-off) -2))
                                             (cnt (f "SIZE")))
                                        (when (or (< word-idx 0) (> (+ word-idx cnt) (length mem)))
                                          (format t "ir3exec: ~A at word ~D past the memory's ~D~%" name word-idx (length mem))
                                          (return-from ir3-exec 0))
                                        (dotimes (k cnt)
                                          (cond ((member name '("ldg" "ldg.a") :test #'string=)
                                                 (ix-write-reg-typed r (+ (f "DST") k) tp (aref mem (+ word-idx k))))
                                                ((logbitp l *ix-killed*))
                                                (t (setf (aref mem (+ word-idx k)) (ix-read-reg-typed r (+ (f "SRC3") k) tp)))))))
                                     ((string= name "ldg.k")
                                      (let* ((base-addr (ix-r r (f "SRC1")))
                                             (word-idx (ash (+ base-addr (sext 13 (f "OFF"))) -2))
                                             (cnt (* 4 (1+ (logand (f "LOAD_SIZE") #xFF))))
                                             (dst-f (f "DST"))
                                             (cdst (if (logbitp 8 dst-f)
                                                       (ix-read-reg-typed r #xf5 2)
                                                       (logand dst-f #xFF))))
                                        (dotimes (k cnt)
                                          (setf (aref consts (+ cdst k)) (aref mem (+ word-idx k))))))
                                     ((member name '("ldl" "ldlw" "stl" "stlw") :test #'string=)
                                      (let* ((loadp (member name '("ldl" "ldlw") :test #'string=))
                                             (tp (f "TYPE"))
                                             (addr-reg (if loadp (f "SRC") (f "DST")))
                                             (off (if loadp (sext 13 (f "OFF"))
                                                      (sext 13 (logior (ash (f "OFF_HI") 8) (f "OFF_LO")))))
                                             (word-idx (ash (+ (ix-r r addr-reg) off) -2))
                                             (cnt (f "SIZE")))
                                        (dotimes (k cnt)
                                          (cond (loadp (ix-write-reg-typed r (+ (f "DST") k) tp (aref lmem (+ word-idx k))))
                                                ((logbitp l *ix-killed*))
                                                (t (setf (aref lmem (+ word-idx k)) (ix-read-reg-typed r (+ (f "SRC") k) tp)))))))
                                     ((string= name "ldlv")
                                      (unless inputs
                                        (format t "ir3exec: word ~D: ldlv with no inputs~%" pc)
                                        (return-from ir3-exec 0))
                                      (dotimes (k (f "SIZE"))
                                        (ix-write-reg-typed r (+ (f "DST") k) (f "TYPE")
                                                            (aref inputs (+ (* 8 (+ (f "OFF") k)) l)))))
                                     ((member name '("ldp" "stp") :test #'string=)
                                      (let* ((loadp (string= name "ldp")) (pmem (aref privs l))
                                             (tp (f "TYPE"))
                                             (addr-reg (if loadp (f "SRC") (f "DST")))
                                             (off (if loadp (sext 13 (f "OFF"))
                                                      (sext 13 (logior (ash (f "OFF_HI") 8) (f "OFF_LO")))))
                                             (word-idx (ash (+ (ix-r r addr-reg) off) -2))
                                             (cnt (f "SIZE")))
                                        (dotimes (k cnt)
                                          (if loadp
                                              (ix-write-reg-typed r (+ (f "DST") k) tp (aref pmem (+ word-idx k)))
                                              (setf (aref pmem (+ word-idx k)) (ix-read-reg-typed r (+ (f "SRC") k) tp))))))
                                     ((string= name "stc")
                                      (let* ((dst-f (f "DST"))
                                             (cdst (if (logbitp 8 dst-f)
                                                       (+ (ix-read-reg-typed r #xf5 2) (logand dst-f #xFF))
                                                       (logand dst-f #xFF)))
                                             (tp (f "TYPE")))
                                        (dotimes (k (f "SIZE"))
                                          (setf (aref consts (+ cdst k)) (ix-read-reg-typed r (+ (f "SRC") k) tp)))))
                                     ((string= name "stsc")
                                      (let ((cdst (logior (ash (f "DST_HI") 8) (f "DST_LO")))
                                            (src (f "SRC")))
                                        (when *ix-shared-consts*
                                          (dotimes (k (f "SIZE"))
                                            (setf (aref consts (+ cdst k)) (aref *ix-shared-consts* (+ src k)))))))
                                     ((string= name "ldc")
                                      (let* ((ubo-idx (f "UBO"))
                                             (vec-off (if (= (f "SRC1_IM") 1) (f "SRC1") (ix-r r (f "SRC1"))))
                                             (base-dw (+ (* 4 vec-off) (f "OFFSET")))
                                             (cnt (1+ (f "TYPE_SIZE_MINUS_ONE")))
                                             (ubo (and *ix-ubos* (aref *ix-ubos* ubo-idx))))
                                        (dotimes (k cnt)
                                          (setf (ix-r r (+ (f "DST") k)) (if ubo (aref ubo (+ base-dw k)) 0)))))
                                     ((string= name "ldc.k")
                                      (let* ((ubo-idx (f "UBO"))
                                             (vec-off (if (= (f "SRC1_IM") 1) (f "SRC1") (ix-r r (f "SRC1"))))
                                             (cnt (* 4 (1+ (f "LOAD_SIZE_MINUS_ONE"))))
                                             (cdst (ix-read-reg-typed r #xf5 2))
                                             (ubo (and *ix-ubos* (aref *ix-ubos* ubo-idx))))
                                        (dotimes (k cnt)
                                          (setf (aref consts (+ cdst k)) (if ubo (aref ubo (+ (* 4 vec-off) k)) 0)))))
                                     ((member name '("resinfo" "resinfo.b") :test #'string=)
                                      (let* ((uav (f "UAV")) (d (1+ (f "D_MINUS_ONE")))
                                             (res (if *ix-resinfo* (funcall *ix-resinfo* uav d) '(0 0 0))))
                                        (dotimes (k 3) (setf (ix-r r (+ (f "DST") k)) (nth k res)))))
                                     ((string= name "resbase")
                                      (let ((res (if *ix-resbase* (funcall *ix-resbase* (f "UAV")) '(0 0))))
                                        (setf (ix-r r (f "DST")) (first res) (ix-r r (+ (f "DST") 1)) (second res))))
                                     ((string= name "shfl")
                                      (let* ((tp (f "TYPE"))
                                             (delta (if (= (f "SRC2_IM") 1) (f "SRC2") (ix-r r (f "SRC2"))))
                                             (mode (f "MODE"))
                                             (src-lane
                                               (case mode
                                                 (1 (logxor l delta))
                                                 (2 (- l delta))
                                                 (3 (+ l delta))
                                                 (6 (mod (- l delta) local))
                                                 (7 (mod (+ l delta) local))
                                                 (t -1))))
                                        (ix-write-reg-typed r (f "DST") tp
                                                            (if (and (>= src-lane 0) (< src-lane local))
                                                                (aref vals src-lane) 0))))
                                     ((string= name "getfiberid") (ix-write-reg-typed r (f "DST") (f "TYPE") l))
                                     ((string= name "getwid") (ix-write-reg-typed r (f "DST") (f "TYPE") g))
                                     ((string= name "getspid") (ix-write-reg-typed r (f "DST") (f "TYPE") *ix-sp-id*))
                                     ((string= name "ray_intersection")
                                      (let* ((s1 (f "SRC1"))
                                             (bvh-lo (if (= (f "SRC1_CONST") 1) (aref consts s1) (ix-r r s1)))
                                             (bvh-hi (if (= (f "SRC1_CONST") 1) (aref consts (+ s1 1)) (ix-r r (+ s1 1))))
                                             (ray (loop for k below 8 collect (ix-r r (+ (f "SRC3") k))))
                                             (res (if *ix-ray*
                                                      (funcall *ix-ray* bvh-lo bvh-hi (ix-r r (f "SRC2")) ray (ix-r r (f "SRC4")) l)
                                                      '(0 0 0 0 0))))
                                        (dotimes (k 5) (setf (ix-r r (+ (f "DST") k)) (nth k res)))))
                                     ;; ---- cat6 atomics (all 4 families: local, global, bindless, legacy ssbo) ----
                                     ((ix-atomic-kind name)
                                      (let* ((kind (ix-atomic-kind name)) (fam (car kind)) (op (cdr kind)) (tp (f "TYPE")))
                                        (case fam
                                          (:bindless
                                           (let* ((at (+ (aref bases (f "UAV")) (ix-r r (f "SRC2")))) (d (f "SRC1")))
                                             (when (>= at (length mem))
                                               (format t "ir3exec: ~A at word ~D past the memory's ~D~%" name at (length mem))
                                               (return-from ir3-exec 0))
                                             (unless (logbitp l *ix-killed*)
                                               (let* ((old (aref mem at))
                                                      (cmp (if (eq op :cmpxchg) (ix-r r (+ d 1)) 0))
                                                      (val (ix-r r (+ d (if (eq op :cmpxchg) 2 1)))))
                                                 (setf (aref mem at) (ix-atomic-op op old val cmp tp)
                                                       (ix-r r d) old)))))
                                          (:local
                                           (let* ((addr (if (= (f "SRC1_IM") 1) (f "SRC1") (ix-r r (f "SRC1"))))
                                                  (at (ash addr -2))
                                                  (s2 (f "SRC2"))
                                                  (cmp (if (eq op :cmpxchg) (ix-r r s2) 0))
                                                  (val (if (= (f "SRC2_IM") 1) s2 (ix-r r (if (eq op :cmpxchg) (+ s2 1) s2)))))
                                             (unless (logbitp l *ix-killed*)
                                               (let ((old (aref lmem at)))
                                                 (setf (aref lmem at) (ix-atomic-op op old val cmp tp)
                                                       (ix-r r (f "DST")) old)))))
                                          (:global
                                           (let* ((addr (if (= (f "SRC1_IM") 1) (f "SRC1") (ix-r r (f "SRC1"))))
                                                  (at (ash addr -2))
                                                  (s2 (f "SRC2"))
                                                  (cmp (if (eq op :cmpxchg) (ix-r r s2) 0))
                                                  (val (if (= (f "SRC2_IM") 1) s2 (ix-r r (if (eq op :cmpxchg) (+ s2 1) s2)))))
                                             (when (>= at (length mem))
                                               (format t "ir3exec: ~A at word ~D past the memory's ~D~%" name at (length mem))
                                               (return-from ir3-exec 0))
                                             (unless (logbitp l *ix-killed*)
                                               (let ((old (aref mem at)))
                                                 (setf (aref mem at) (ix-atomic-op op old val cmp tp)
                                                       (ix-r r (f "DST")) old)))))
                                          (:ssbo-legacy
                                           (let* ((uav (if (= (f "UAV_IM") 1) (f "UAV") (ix-r r (f "UAV"))))
                                                  (idx (if (= (f "SRC2_IM") 1) (f "SRC2") (ix-r r (f "SRC2"))))
                                                  (at (+ (aref bases uav) idx))
                                                  (s1 (f "SRC1"))
                                                  (val (if (= (f "SRC1_IM") 1) s1 (ix-r r s1)))
                                                  (cmp (if (eq op :cmpxchg) (ix-r r (+ s1 1)) 0)))
                                             (when (>= at (length mem))
                                               (format t "ir3exec: ~A at word ~D past the memory's ~D~%" name at (length mem))
                                               (return-from ir3-exec 0))
                                             (unless (logbitp l *ix-killed*)
                                               (let ((old (aref mem at)))
                                                 (setf (aref mem at) (ix-atomic-op op old val cmp tp)
                                                       (ix-r r (f "DST")) old))))))))
                                     (t (format t "ir3exec: word ~D: ~A is not taken here~%" pc name)
                                        (return-from ir3-exec 0))))
                          (setf (fiber-pc r) (fiber-npc r)))))))))))))))
