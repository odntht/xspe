;;;; rdnaexec.lisp - RDNA wave32/wave64 compute executor, generated from the semantics and decoder tables.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Executes encoded RDNA instructions (wave32 or wave64) in the static subset (ctil lowers it to C),
;;;; with no hardware required:
;;;;   - SALU (SOP1, SOP2, SOPC, SOPK) and VALU (VOP1, VOP2, VOPC, VOP3A, VOP3B) generated directly from
;;;;     *RDNA-SEMS* (sem.lisp + gen/sem-*.lisp), supporting 32-bit and 64-bit operands, VOP3 source
;;;;     abs/neg and output clamp/omod modifiers, carry-out masks, VOPC/VOP3 compares, and V_CMPX -> EXEC;
;;;;   - SOPP control flow (s_endpgm*, s_branch, s_cbranch_{scc0,scc1,vccz,vccnz,execz,execnz}) and
;;;;     wait/sync no-ops (s_nop, s_waitcnt*, s_barrier, s_clause, s_code_end);
;;;;   - Lane transfers (v_readfirstlane_b32, v_readlane_b32, v_writelane_b32) and v_cndmask_b32;
;;;;   - SMEM scalar loads (s_load_dword, x2, x4, x8, x16);
;;;;   - GLOBAL and FLAT loads, stores, and 32/64-bit atomics (swap, cmpswap, add, sub, smin, umin,
;;;;     smax, umax, and, or, xor, inc, dec) with glc return-old support;
;;;;   - 64-bit VA region-mapped byte memory (*RDNA-MEM*) so real amdgpu kernels (deckrun, amframe
;;;;     fill/copy, grvrdna) execute directly at their GPU virtual addresses.

(in-package :isa.rdna)

(defconstant +rdna-exec-running+ 0)
(defconstant +rdna-exec-ended+ 1)
(defconstant +rdna-exec-refused+ 2)
(defconstant +rdna-exec-limit+ 3)
(defconstant +rdna-exec-fault+ 4)

(defconstant +rdna-prog-max+ 32768 "maximum instruction dwords")
(defconstant +rdna-mem-bytes+ 524288 "512 KiB flat VA-mapped device memory store")
(defconstant +rdna-regions-max+ 32)

(declaim (type (simple-array u32 (32768)) *rdna-prog*)
         (type (simple-array u8 (524288)) *rdna-mem*)
         (type (simple-array u64 (32)) *rdna-reg-va*)
         (type (simple-array u32 (32)) *rdna-reg-size* *rdna-reg-off*)
         (type (simple-array u32 (64)) *rdna-tmp-lo* *rdna-tmp-hi*)
         (type u32 *rdna-nprog* *rdna-nreg* *rdna-mem-used* *rdna-exec-faults*
                   *rdna-exec-status* *rdna-exec-steps*)
         (type (signed-byte 32) *rdna-exec-bad-op* *rdna-exec-bad-src*))

(defvar *rdna-prog* (make-array 32768 :element-type 'u32 :initial-element 0))
(defvar *rdna-mem* (make-array 524288 :element-type 'u8 :initial-element 0))
(defvar *rdna-reg-va* (make-array 32 :element-type 'u64 :initial-element 0))
(defvar *rdna-reg-size* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *rdna-reg-off* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *rdna-tmp-lo* (make-array 64 :element-type 'u32 :initial-element 0))
(defvar *rdna-tmp-hi* (make-array 64 :element-type 'u32 :initial-element 0))
(defvar *rdna-nprog* 0)
(defvar *rdna-nreg* 0)
(defvar *rdna-mem-used* 0)
(defvar *rdna-exec-faults* 0)
(defvar *rdna-exec-status* 0)
(defvar *rdna-exec-steps* 0)
(defvar *rdna-exec-bad-op* -1)
(defvar *rdna-exec-bad-src* -1 "the source operand's code for which the last step was refused (AMD-SRC-NAME), or -1")

;;; ---- VA-mapped device memory ---------------------------------------------------------------------

(defun rdna-exec-reset-mem ()
  "Clear all VA regions and zero the backing store."
  (dotimes (i *rdna-mem-used*) (setf (aref *rdna-mem* i) 0))
  (setq *rdna-nreg* 0 *rdna-mem-used* 0 *rdna-exec-faults* 0)
  nil)

(defun rdna-exec-map-va (va bytes)
  "Map BYTES of backing memory at 64-bit GPU virtual address VA; -> backing offset, or -1 if full."
  (declare (type u64 va) (type u32 bytes))
  (if (or (>= *rdna-nreg* +rdna-regions-max+)
          (> (+ *rdna-mem-used* bytes) +rdna-mem-bytes+))
      -1
      (let ((idx *rdna-nreg*) (off *rdna-mem-used*))
        (setf (aref *rdna-reg-va* idx) va
              (aref *rdna-reg-size* idx) bytes
              (aref *rdna-reg-off* idx) off)
        (dotimes (i bytes) (setf (aref *rdna-mem* (+ off i)) 0))
        (setq *rdna-nreg* (+ idx 1) *rdna-mem-used* (+ off bytes))
        off)))

(defun rdna-exec-va-resolve (va width)
  "Resolve [VA, VA + WIDTH) into *RDNA-MEM* byte offset, or -1 on fault."
  (declare (type u64 va) (type u32 width))
  (dotimes (i *rdna-nreg* (progn (setq *rdna-exec-faults* (+ *rdna-exec-faults* 1)) -1))
    (let ((base (aref *rdna-reg-va* i))
          (sz (aref *rdna-reg-size* i)))
      (when (and (>= va base) (<= (+ (- va base) width) sz))
        (return (+ (aref *rdna-reg-off* i) (wrap 32 (- va base))))))))

(defun rdna-exec-mem-read8 (va)
  (declare (type u64 va))
  (let ((off (rdna-exec-va-resolve va 1)))
    (if (< off 0) 0 (aref *rdna-mem* off))))

(defun rdna-exec-mem-write8 (va v)
  (declare (type u64 va) (type u32 v))
  (let ((off (rdna-exec-va-resolve va 1)))
    (when (>= off 0) (setf (aref *rdna-mem* off) (wrap 8 v))))
  nil)

(defun rdna-exec-mem-read16 (va)
  (declare (type u64 va))
  (let ((off (rdna-exec-va-resolve va 2)))
    (if (< off 0) 0
        (logior (aref *rdna-mem* off) (ash (aref *rdna-mem* (+ off 1)) 8)))))

(defun rdna-exec-mem-write16 (va v)
  (declare (type u64 va) (type u32 v))
  (let ((off (rdna-exec-va-resolve va 2)))
    (when (>= off 0)
      (setf (aref *rdna-mem* off) (wrap 8 v)
            (aref *rdna-mem* (+ off 1)) (bit-field v 8 8))))
  nil)

;; a test whose kernel reads memory that is not here defines the two dword accesses again (tests/grv/onrdna.lisp)
(declaim (notinline rdna-exec-mem-read32 rdna-exec-mem-write32))
(defun rdna-exec-mem-read32 (va)
  (declare (type u64 va))
  (let ((off (rdna-exec-va-resolve va 4)))
    (if (< off 0) 0
        (logior (aref *rdna-mem* off)
                (ash (aref *rdna-mem* (+ off 1)) 8)
                (ash (aref *rdna-mem* (+ off 2)) 16)
                (ash (aref *rdna-mem* (+ off 3)) 24)))))

(defun rdna-exec-mem-write32 (va v)
  (declare (type u64 va) (type u32 v))
  (let ((off (rdna-exec-va-resolve va 4)))
    (when (>= off 0)
      (setf (aref *rdna-mem* off) (wrap 8 v)
            (aref *rdna-mem* (+ off 1)) (bit-field v 8 8)
            (aref *rdna-mem* (+ off 2)) (bit-field v 16 8)
            (aref *rdna-mem* (+ off 3)) (bit-field v 24 8))))
  nil)

(defun rdna-exec-mem-read64 (va)
  (declare (type u64 va))
  (logior (rdna-exec-mem-read32 va) (ash (rdna-exec-mem-read32 (+ va 4)) 32)))

(defun rdna-exec-mem-write64 (va v)
  (declare (type u64 va) (type u64 v))
  (rdna-exec-mem-write32 va (wrap 32 v))
  (rdna-exec-mem-write32 (+ va 4) (bit-field v 32 32))
  nil)

;;; ---- program buffer and wave state helpers -------------------------------------------------------

(defun rdna-exec-prog-put (idx word)
  (declare (type u32 idx word))
  (when (< idx +rdna-prog-max+) (setf (aref *rdna-prog* idx) word))
  nil)

(defun rdna-exec-set-nprog (n)
  (declare (type u32 n))
  (setq *rdna-nprog* (if (> n +rdna-prog-max+) +rdna-prog-max+ n))
  nil)

(defun rdna-exec-init (wave active-mask &optional (wave64 0))
  "Reset WAVE registers, set EXEC to ACTIVE-MASK, and initialize v0[lane] = lane."
  (declare (type rdna wave) (type u64 active-mask) (type u8 wave64))
  (let ((s (rdna-sgpr wave)) (v (rdna-vgpr wave)))
    (dotimes (i 128) (setf (aref s i) 0))
    (dotimes (i 16384) (setf (aref v i) 0))
    (setf (rdna-scc wave) 0
          (rdna-wave64 wave) (wrap 1 wave64)
          (rdna-mode wave) 0
          (rdna-pc wave) 0
          (rdna-npc wave) 0
          (rdna-exc wave) 0)
    (setf (aref s +src-exec-lo+) (wrap 32 active-mask)
          (aref s +src-exec-hi+) (if (= wave64 1) (bit-field active-mask 32 32) 0))
    (let ((lanes (if (= wave64 1) 64 32)))
      (dotimes (l lanes) (setf (aref v l) l))))
  nil)

(defun rdna-sgpr-get32 (wave n)
  (declare (type rdna wave) (type u32 n))
  (cond ((= n +src-null+) 0)
        ((< n 128) (aref (rdna-sgpr wave) n))
        (t 0)))

(defun rdna-sgpr-set32 (wave n v)
  (declare (type rdna wave) (type u32 n v))
  (when (and (< n 128) (/= n +src-null+))
    (setf (aref (rdna-sgpr wave) n) (wrap 32 v)))
  nil)

(defun rdna-sgpr-get64 (wave n)
  (declare (type rdna wave) (type u32 n))
  (cond ((= n +src-null+) 0)
        ((= n +src-exec-lo+)
         (logior (aref (rdna-sgpr wave) +src-exec-lo+)
                 (if (= (rdna-wave64 wave) 1) (ash (aref (rdna-sgpr wave) +src-exec-hi+) 32) 0)))
        ((= n +src-vcc-lo+)
         (logior (aref (rdna-sgpr wave) +src-vcc-lo+)
                 (if (= (rdna-wave64 wave) 1) (ash (aref (rdna-sgpr wave) +src-vcc-hi+) 32) 0)))
        ((< (+ n 1) 128)
         (logior (rdna-sgpr-get32 wave n) (ash (rdna-sgpr-get32 wave (+ n 1)) 32)))
        (t 0)))

(defun rdna-sgpr-set64 (wave n v)
  (declare (type rdna wave) (type u32 n) (type u64 v))
  (when (/= n +src-null+)
    (rdna-sgpr-set32 wave n (wrap 32 v))
    (when (or (= (rdna-wave64 wave) 1) (and (/= n +src-exec-lo+) (/= n +src-vcc-lo+)))
      (rdna-sgpr-set32 wave (+ n 1) (bit-field v 32 32))))
  nil)

(defun rdna-vgpr-get32 (wave n lane)
  (declare (type rdna wave) (type u32 n lane))
  (aref (rdna-vgpr wave) (rdna-vgpr-index n lane)))

(defun rdna-vgpr-set32 (wave n lane v)
  (declare (type rdna wave) (type u32 n lane v))
  (setf (aref (rdna-vgpr wave) (rdna-vgpr-index n lane)) (wrap 32 v))
  nil)

(defun rdna-vgpr-get64 (wave n lane)
  (declare (type rdna wave) (type u32 n lane))
  (logior (rdna-vgpr-get32 wave n lane)
          (ash (rdna-vgpr-get32 wave (wrap 8 (+ n 1)) lane) 32)))

(defun rdna-vgpr-set64 (wave n lane v)
  (declare (type rdna wave) (type u32 n lane) (type u64 v))
  (rdna-vgpr-set32 wave n lane (wrap 32 v))
  (rdna-vgpr-set32 wave (wrap 8 (+ n 1)) lane (bit-field v 32 32))
  nil)

(defun rdna-exec-mask (wave)
  (declare (type rdna wave))
  (if (= (rdna-wave64 wave) 1)
      (logior (aref (rdna-sgpr wave) +src-exec-lo+) (ash (aref (rdna-sgpr wave) +src-exec-hi+) 32))
      (aref (rdna-sgpr wave) +src-exec-lo+)))

(defun rdna-vcc-mask (wave)
  (declare (type rdna wave))
  (if (= (rdna-wave64 wave) 1)
      (logior (aref (rdna-sgpr wave) +src-vcc-lo+) (ash (aref (rdna-sgpr wave) +src-vcc-hi+) 32))
      (aref (rdna-sgpr wave) +src-vcc-lo+)))

(defun rdna-set-exec-mask (wave m)
  (declare (type rdna wave) (type u64 m))
  (setf (aref (rdna-sgpr wave) +src-exec-lo+) (wrap 32 m))
  (when (= (rdna-wave64 wave) 1)
    (setf (aref (rdna-sgpr wave) +src-exec-hi+) (bit-field m 32 32)))
  nil)

(defun rdna-set-vcc-mask (wave m)
  (declare (type rdna wave) (type u64 m))
  (setf (aref (rdna-sgpr wave) +src-vcc-lo+) (wrap 32 m))
  (when (= (rdna-wave64 wave) 1)
    (setf (aref (rdna-sgpr wave) +src-vcc-hi+) (bit-field m 32 32)))
  nil)

;;; ---- 9-bit / 8-bit operand decoding ([RDNA2ISA] Table 63 & Table 75) -----------------------------

(defun rdna-exec-srcs-ok (uses c0 c1 c2)
  "1 when each of the source operands C0, C1, C2 whose bit USES has set has a value; else 0, with the first that has
   none in *RDNA-EXEC-BAD-SRC*"
  (declare (type u32 uses c0 c1 c2))
  (cond ((and (= (bit-at uses 0) 1) (= (lib.amdsrc:amd-src-known-p c0 0) 0)) (setq *rdna-exec-bad-src* c0) 0)
        ((and (= (bit-at uses 1) 1) (= (lib.amdsrc:amd-src-known-p c1 0) 0)) (setq *rdna-exec-bad-src* c1) 0)
        ((and (= (bit-at uses 2) 1) (= (lib.amdsrc:amd-src-known-p c2 0) 0)) (setq *rdna-exec-bad-src* c2) 0)
        (t 1)))

(defun rdna-read-src32 (wave code lane lit flt16)
  "Read a 32-bit RDNA operand CODE (0..511) for LANE, using trailing literal LIT; FLT16 1: a binary16's."
  (declare (type rdna wave) (type u32 code lane lit) (type u8 flt16))
  (cond ((>= code +src-vgpr0+) (rdna-vgpr-get32 wave (- code +src-vgpr0+) lane))
        ((< code 128) (rdna-sgpr-get32 wave code))
        ((= (lib.amdsrc:amd-src-const-p code) 1) (wrap 32 (lib.amdsrc:amd-src-const code lit (if (= flt16 1) lib.amdsrc:+amd-src-16+ lib.amdsrc:+amd-src-32+))))
        ((= code +src-vccz+) (b2i (= (rdna-vcc-mask wave) 0)))
        ((= code +src-execz+) (b2i (= (rdna-exec-mask wave) 0)))
        ((= code +src-scc+) (rdna-scc wave))
        (t 0)))

(defun rdna-read-src64 (wave code lane lit kind)
  "Read a 64-bit RDNA operand CODE (0..511) of KIND (src/lib/amdsrc.lisp) for LANE, using trailing literal LIT."
  (declare (type rdna wave) (type u32 code lane lit) (type u8 kind))
  (cond ((>= code +src-vgpr0+) (rdna-vgpr-get64 wave (- code +src-vgpr0+) lane))
        ((< code 128) (rdna-sgpr-get64 wave code))
        ((= (lib.amdsrc:amd-src-const-p code) 1) (lib.amdsrc:amd-src-const code lit kind))
        ((= code +src-vccz+) (b2i (= (rdna-vcc-mask wave) 0)))
        ((= code +src-execz+) (b2i (= (rdna-exec-mask wave) 0)))
        ((= code +src-scc+) (rdna-scc wave))
        (t 0)))

(defun rdna-apply-src-mod (val fwidth abs-bit neg-bit)
  (declare (type u64 val) (type u8 fwidth abs-bit neg-bit))
  (let ((x val))
    (when (/= abs-bit 0)
      (setq x (case fwidth
                (32 (fabs :f32 (wrap 32 x)))
                (64 (fabs :f64 x))
                (16 (fabs :f16 (wrap 16 x)))
                (t x))))
    (when (/= neg-bit 0)
      (setq x (case fwidth
                (32 (fneg :f32 (wrap 32 x)))
                (64 (fneg :f64 x))
                (16 (fneg :f16 (wrap 16 x)))
                (t x))))
    x))

(defun rdna-apply-dst-mod (val fwidth omod clmp)
  (declare (type u64 val) (type u8 fwidth omod clmp))
  (let ((x val))
    (when (/= omod 0)
      (setq x (case fwidth
                (32 (let ((m (case omod (1 #x40000000) (2 #x40800000) (3 #x3F000000) (t #x3F800000))))
                      (fmul :f32 :rne (wrap 32 x) m)))
                (64 (let ((m (case omod
                               (1 #x4000000000000000) (2 #x4010000000000000)
                               (3 #x3FE0000000000000) (t #x3FF0000000000000))))
                      (fmul :f64 :rne x m)))
                (16 (fmul :f16 :rne (wrap 16 x) (case omod (1 #x4000) (2 #x4400) (3 #x3800) (t #x3C00))))
                (t x))))
    (when (/= clmp 0)
      (setq x (case fwidth
                (32 (let ((u (wrap 32 x)))
                      (cond ((fnan-p :f32 u) 0)
                            ((= (flt :f32 u 0) 1) 0)
                            ((= (flt :f32 #x3F800000 u) 1) #x3F800000)
                            (t u))))
                (64 (cond ((fnan-p :f64 x) 0)
                          ((= (flt :f64 x 0) 1) 0)
                          ((= (flt :f64 #x3FF0000000000000 x) 1) #x3FF0000000000000)
                          (t x)))
                (16 (let ((h (wrap 16 x)))
                      (cond ((fnan-p :f16 h) 0)
                            ((= (flt :f16 h 0) 1) 0)
                            ((= (flt :f16 #x3C00 h) 1) #x3C00)
                            (t h))))
                (t x))))
    x))

;;; ---- compile-time semantics metadata helpers -----------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rdna-str-suffix-p (s suf)
    (let ((ls (length s)) (lu (length suf)))
      (and (>= ls lu) (string= s suf :start1 (- ls lu)))))

  (defun rdna-str-prefix-p (s pre)
    (let ((ls (length s)) (lp (length pre)))
      (and (>= ls lp) (string= s pre :end1 lp))))

  (defun rdna-exec-fmt-index (fmt)
    (let ((f (assoc fmt (rdna-formats) :test #'string=)))
      (and f (rdna-format-index (first f)))))

  (defun rdna-exec-enc-index (name)
    (position (string-downcase (string name)) (rdna-encodings)
              :key (lambda (e) (string-downcase (symbol-name (first e))))
              :test #'string=))

  (defun rdna-exec-float-width (name)
    (let ((s (string-downcase (symbol-name name))))
      (cond ((or (rdna-str-suffix-p s "_f64") (search "_f64_" s)) 64)
            ((or (rdna-str-suffix-p s "_f16") (search "_f16_" s)) 16)
            ((or (rdna-str-suffix-p s "_f32") (search "_f32_" s)) 32)
            (t 0))))

  (defun rdna-exec-vop3b-p (name)
    (let ((e (assoc name (rdna-encodings) :test #'string=)))
      (and e (string= (second e) 'vop3b))))

  (defun rdna-exec-cmp-p (name)
    (let ((s (string-downcase (symbol-name name))))
      (or (rdna-str-prefix-p s "v_cmp_") (rdna-str-prefix-p s "v_cmpx_"))))

  (defun rdna-exec-cmpx-p (name)
    (rdna-str-prefix-p (string-downcase (symbol-name name)) "v_cmpx_"))

  (defun rdna-exec-salu-dst64-p (name width)
    (let ((s (string-downcase (symbol-name name))))
      (and (= width 64)
           (not (rdna-str-prefix-p s "s_cmp_"))
           (not (rdna-str-prefix-p s "s_bitcmp"))
           (not (search "_i32_" s))
           (not (search "_u32_" s)))))

  (defun rdna-exec-valu-dst64-p (name width)
    (let ((s (string-downcase (symbol-name name))))
      (and (= width 64)
           (not (rdna-exec-cmp-p name))
           (not (rdna-str-prefix-p s "v_cvt_i32_"))
           (not (rdna-str-prefix-p s "v_cvt_u32_"))
           (not (rdna-str-prefix-p s "v_cvt_f32_"))
           (not (rdna-str-prefix-p s "v_frexp_exp_")))))

  (defun rdna-exec-uses-vcc-p (name)
    "does VALU instruction NAME read a mask, VCC or in VOP3 its source 2?"
    (or (string-equal (symbol-name name) "v_cndmask_b32")
        (string-equal (symbol-name name) "v_addc_co_u32")
        (string-equal (symbol-name name) "v_subb_co_u32")
        (string-equal (symbol-name name) "v_subbrev_co_u32")
        (search "_co_ci_" (string-downcase (symbol-name name)))))

  (defun rdna-exec-writes-vcc-p (name)
    "True when VALU instruction NAME writes a per-lane carry/scale bitmask to SDST (VOP3B) or VCC."
    (or (rdna-exec-vop3b-p name)
        (search "_co_" (string-downcase (symbol-name name)))
        (string-equal (symbol-name name) "v_div_scale_f32")
        (string-equal (symbol-name name) "v_div_scale_f64")))

  (defun rdna-exec-src-form (name width i code lane &optional (wave 'wave) (lit 'lit))
    "the form reading source I of instruction NAME, whose operation is WIDTH bits wide, from the operand CODE for LANE"
    (let ((kind (lib.amdsrc:amd-src-kind name width i 0)))
      (if (< kind lib.amdsrc:+amd-src-32+)
          `(rdna-read-src64 ,wave ,code ,lane ,lit ,kind)
          `(rdna-read-src32 ,wave ,code ,lane ,lit ,(if (= kind lib.amdsrc:+amd-src-16+) 1 0)))))

  (defun rdna-exec-low-form (name r old)
    "the low dword that instruction NAME writes, its result being R and the register's value OLD: a 16-bit result keeps
     the upper half on RDNA (AMD-DST16-P)"
    (if (and (>= (rdna-gfx) 10) (lib.amdsrc:amd-dst16-p name))
        `(logior (logand ,old #xFFFF0000) (logand ,r #xFFFF))
        `(wrap 32 ,r)))

  (defun rdna-exec-src-uses (body)
    "a bit for each source I that BODY reads, (rdna-s I)"
    (cond ((not (consp body)) 0)
          ((and (symbolp (car body)) (string= (symbol-name (car body)) "RDNA-S")) (ash 1 (second body)))
          (t (logior (rdna-exec-src-uses (car body)) (rdna-exec-src-uses (cdr body))))))

  (defun rdna-exec-body-safe-p (body)
    "Verify BODY contains only forms supported by the static lane evaluator."
    (rdna-alu-sem-p body))

  (defun rdna-exec-wrap-sem (name width body s0 s1 s2 d-in scc-in vcc-in exec-in simm16 k
                             nd-var nscc-var nvcc-var nexec-var)
    (let ((ffmt (case (rdna-exec-float-width name) (64 :f64) (16 :f16) (t :f32))))
      `(macrolet ((rdna-s (i) (nth i '(,s0 ,s1 ,s2)))
                  (rdna-scc () ',scc-in)
                  (rdna-vcc () ',vcc-in)
                  (rdna-exec () ',exec-in)
                  (rdna-simm16 () ',simm16)
                  (rdna-k () ',k)
                  (rdna-d (&optional (v nil vp)) (if vp `(setq ,',nd-var ,v) ',d-in))
                  (rdna-set-scc (v) `(setq ,',nscc-var (wrap 1 ,v)))
                  (rdna-set-vcc (v) `(setq ,',nvcc-var (wrap 1 ,v)))
                  (rdna-set-exec (v) `(setq ,',nexec-var ,v))
                  (rdna-exp2 (x) (if (eq ',ffmt :f16)
                                     `(fcvt :f16 :f32 :rne (fexp2 :f32 (fcvt :f32 :f16 :rne (wrap 16 ,x))))
                                     `(fexp2 ,',ffmt ,x)))
                  (rdna-log2 (x) (if (eq ',ffmt :f16)
                                     `(fcvt :f16 :f32 :rne (flog2 :f32 (fcvt :f32 :f16 :rne (wrap 16 ,x))))
                                     `(flog2 ,',ffmt ,x)))
                  (rdna-ldexp (x e) (if (eq ',ffmt :f16)
                                        `(fcvt :f16 :f32 :rne
                                               (ffma-scale :f32 :rne (fcvt :f32 :f16 :rne (wrap 16 ,x))
                                                           (fconst :f32 1.0) (fneg :f32 (fconst :f32 0.0)) ,e))
                                        `(ffma-scale ,',ffmt :rne ,x (fconst ,',ffmt 1.0) (fneg ,',ffmt (fconst ,',ffmt 0.0)) ,e)))) ; -0 stays -0
         ,@body))))

;;; ---- generated SALU and VALU executors from *RDNA-SEMS* ------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rdna-exec-find-sem (name)
    "find semantics for NAME, falling back on GFX11/GFX12 renamed ALU opcodes to their RDNA 2 semantic names"
    (or (find-rdna-sem name)
        (when (>= (rdna-gfx) 11)
          (let ((alias (case name
                         (s_add_co_u32 's_add_u32) (s_sub_co_u32 's_sub_u32)
                         (s_add_co_i32 's_add_i32) (s_sub_co_i32 's_sub_i32)
                         (s_add_co_ci_u32 's_addc_u32) (s_sub_co_ci_u32 's_subb_u32)
                         (s_and_not1_b32 's_andn2_b32) (s_and_not1_b64 's_andn2_b64)
                         (s_or_not1_b32 's_orn2_b32) (s_or_not1_b64 's_orn2_b64)
                         (v_clz_i32_u32 'v_ffbh_u32) (v_ctz_i32_b32 'v_ffbl_b32)
                         (v_cvt_pk_rtz_f16_f32 'v_cvt_pkrtz_f16_f32)
                         (v_min_num_f32 'v_min_f32) (v_max_num_f32 'v_max_f32)
                         (v_min_num_f64 'v_min_f64) (v_max_num_f64 'v_max_f64)
                         (t nil))))
            (when alias (find-rdna-sem alias))))))

  (defun rdna-exec-case-chunks (cases &optional (size 32))
    "split ascending CASE clauses into chunks of at most SIZE arms"
    (loop while cases
          collect (loop repeat size while cases collect (pop cases))))

  (defun rdna-exec-chunk-dispatch (entries args)
    "emit a balanced binary search over sorted (lo hi fn) chunk entries"
    (cond
      ((null entries) 0)
      ((null (cdr entries))
       `(,(third (car entries)) ,@args))
      (t
       (let* ((mid (floor (length entries) 2))
              (left (subseq entries 0 mid))
              (right (subseq entries mid))
              (split (second (car (last left)))))
         `(if (<= op-idx ,split)
              ,(rdna-exec-chunk-dispatch left args)
              ,(rdna-exec-chunk-dispatch right args))))))

  (defun rdna-exec-emit-chunked (base-name params decls cases guard)
    "emit helper defuns of at most 32 CASE arms and a balanced dispatcher, which answers 0 where the form GUARD is 0"
    (let* ((chunks (rdna-exec-case-chunks cases 32))
           (args (mapcar #'car params))
           (defs nil)
           (entries nil))
      (loop for chunk in chunks for k from 0
            for fn = (intern (format nil "~A-~D" base-name k) :isa.rdna)
            for lo = (caar chunk)
            for hi = (caar (last chunk))
            do (push `(defun ,fn ,args
                        ,@decls
                        (case op-idx
                          ,@chunk
                          (otherwise 0)))
                     defs)
               (push (list lo hi fn) entries))
      (setq entries (nreverse entries))
      `(progn
         ,@(nreverse defs)
         (defun ,base-name ,args
           ,@decls
           (if (= ,guard 0) 0 ,(rdna-exec-chunk-dispatch entries args)))))))

(defmacro define-rdna-exec-uses ()
  "*RDNA-EXEC-USES*: of each encoding, a bit for each source its body reads, S2's also where VOP3 names a mask there;
   8 where its result is refused with CLAMP and 16 with OMOD (AMD-DST-MODS)"
  (let ((uses (loop for (name) in (rdna-encodings)
                    for sem = (rdna-exec-find-sem name)
                    collect (logior (if sem (rdna-exec-src-uses (rdnas-body sem)) 0)
                                    (if (rdna-exec-uses-vcc-p name) 4 0)
                                    (ash (or (third (lib.amdsrc:amd-dst-mods name 0 (and (rdna-clamp-body name) t))) 0) 3)))))
    `(progn (declaim (type (simple-array (unsigned-byte 8) (,(length uses))) *rdna-exec-uses*))
            (defvar *rdna-exec-uses*
              (make-array ,(length uses) :element-type '(unsigned-byte 8) :initial-contents ',uses)))))

(define-rdna-exec-uses)

(defmacro define-rdna-alu-executors ()
  (let ((encs (rdna-encodings))
        (salu-cases nil)
        (valu-cases nil))
    (loop for e in encs for idx from 0
          for name = (first e)
          for fmt = (second e)
          for sem = (rdna-exec-find-sem name)
          when (and sem (rdna-exec-body-safe-p (rdnas-body sem)))
            do (let ((w (rdnas-width sem))
                     (body (rdnas-body sem))
                     (fw (rdna-exec-float-width name)))
                 (cond
                   ((member fmt '(sop1 sop2 sopc sopk) :test #'string=)
                    (let ((d64 (rdna-exec-salu-dst64-p name w))
                          (writes-d (not (string= fmt 'sopc)))
                          (writes-exec (search "exec" (string-downcase (symbol-name name)))))
                      (push
                       `(,idx
                         (let* ((s0 ,(rdna-exec-src-form name w 0 'c0 0))
                                (s1 ,(rdna-exec-src-form name w 1 'c1 0))
                                (s2 0)
                                (d-in ,(if writes-d (if d64 `(rdna-sgpr-get64 wave sdst)
                                                            `(rdna-sgpr-get32 wave sdst))
                                           0))
                                (scc-in (rdna-scc wave))
                                (vcc-in 0)
                                (exec-in (rdna-exec-mask wave))
                                (nd d-in)
                                (nscc scc-in)
                                (nvcc 0)
                                (nexec exec-in))
                           (declare (type u64 s0 s1 s2 d-in exec-in nd nexec)
                                    (type u8 scc-in vcc-in nscc nvcc)
                                    (ignorable s0 s1 s2 d-in scc-in vcc-in exec-in nd nscc nvcc nexec))
                           ,(rdna-exec-wrap-sem name w body 's0 's1 's2 'd-in 'scc-in 'vcc-in 'exec-in
                                                'simm16 'lit 'nd 'nscc 'nvcc 'nexec)
                           ,@(when writes-d
                               (list (if d64 `(rdna-sgpr-set64 wave sdst nd)
                                             `(rdna-sgpr-set32 wave sdst (wrap 32 nd)))))
                           (setf (rdna-scc wave) nscc)
                           ,@(when writes-exec
                               (list `(rdna-set-exec-mask wave nexec)))
                           1))
                       salu-cases)))
                   ((member fmt '(vop1 vop2 vopc vop3a vop3b) :test #'string=)
                    (let* ((d64 (rdna-exec-valu-dst64-p name w))
                           (is-cmp (rdna-exec-cmp-p name))
                           (is-cmpx (rdna-exec-cmpx-p name))
                           (uses-vcc (rdna-exec-uses-vcc-p name))
                           (writes-vcc (rdna-exec-writes-vcc-p name))
                           ;; ABS and NEG of a source that is a float. VOP3B has no ABS: SDST has those bits
                           ;; ([RDNA2ISA] 13.3.5)
                           (mods (loop for i below 3 for raw in '(raw0 raw1 raw2)
                                       for f = (lib.amdsrc:amd-src-fwidth name i)
                                       collect (if (= f 0)
                                                   raw
                                                   `(rdna-apply-src-mod ,raw ,f ,(if (string= fmt 'vop3b) 0 `(bit-at abs-m ,i))
                                                                        (bit-at neg-m ,i)))))
                           (dw (lib.amdsrc:amd-dst-fwidth name)))
                      (push
                       `(,idx
                         (let ((lanes (if (= (rdna-wave64 wave) 1) 64 32))
                               (emask (rdna-exec-mask wave))
                               (vmask ,(if uses-vcc
                                           `(if (= is-vop3 1)
                                                (if (= (rdna-wave64 wave) 1)
                                                    (rdna-read-src64 wave c2 0 lit 0)
                                                    (rdna-read-src32 wave c2 0 lit 0))
                                                (rdna-vcc-mask wave))
                                           `(rdna-vcc-mask wave)))
                               (out-mask 0)
                               (out-vcc 0)
                               (out-exec 0)
                               (scc-in (rdna-scc wave)))
                           (declare (type u32 lanes) (type u64 emask vmask out-mask out-vcc out-exec)
                                    (type u8 scc-in) (ignorable vmask out-mask out-vcc out-exec scc-in))
                           (dotimes (l lanes)
                             (when (/= (bit-at emask l) 0)
                               (let* ((raw0 ,(rdna-exec-src-form name w 0 'c0 'l))
                                      (raw1 ,(rdna-exec-src-form name w 1 'c1 'l))
                                      (raw2 ,(rdna-exec-src-form name w 2 'c2 'l))
                                      (s0 ,(nth 0 mods))
                                      (s1 ,(nth 1 mods))
                                      (s2 ,(nth 2 mods))
                                      (d-in ,(if is-cmp 0
                                                 (if d64 `(rdna-vgpr-get64 wave vdst l)
                                                         `(rdna-vgpr-get32 wave vdst l))))
                                      (vcc-in (bit-at vmask l))
                                      (exec-in 1)
                                      (nd d-in)
                                      (nscc scc-in)
                                      (nvcc vcc-in)
                                      (nexec 1))
                                 (declare (type u64 raw0 raw1 raw2 s0 s1 s2 d-in exec-in nd nexec)
                                          (type u8 vcc-in nscc nvcc)
                                          (ignorable raw0 raw1 raw2 s0 s1 s2 d-in vcc-in exec-in nd nscc nvcc nexec))
                                 ,(let ((plain (rdna-exec-wrap-sem name w body 's0 's1 's2 'd-in 'scc-in 'vcc-in 'exec-in
                                                                   0 'lit 'nd 'nscc 'nvcc 'nexec))
                                        (clamped (rdna-clamp-body name)))
                                    (if clamped
                                        `(if (= clmp 1)
                                             ,(rdna-exec-wrap-sem name w clamped 's0 's1 's2 'd-in 'scc-in 'vcc-in 'exec-in
                                                                  0 'lit 'nd 'nscc 'nvcc 'nexec)
                                             ,plain)
                                        plain))
                                 ,@(cond
                                     (is-cmpx
                                      `((when (/= nexec 0) (setq out-exec (logior out-exec (ash 1 l))))))
                                     (is-cmp
                                      `((when (/= nd 0) (setq out-mask (logior out-mask (ash 1 l))))))
                                     (t
                                      (let ((res (if (> dw 0) `(rdna-apply-dst-mod nd ,dw omod clmp) 'nd)))
                                        `((let ((r ,res))
                                            (setf (aref *rdna-tmp-lo* l) ,(rdna-exec-low-form name 'r 'd-in)
                                                  (aref *rdna-tmp-hi* l) (bit-field r 32 32)))
                                          ,@(when writes-vcc
                                              `((when (/= nvcc 0) (setq out-vcc (logior out-vcc (ash 1 l)))))))))))))
                           ,@(cond
                               (is-cmpx
                                `((rdna-set-exec-mask wave out-exec)))
                               (is-cmp
                                `((if (= is-vop3 1)
                                      (if (= (rdna-wave64 wave) 1)
                                          (rdna-sgpr-set64 wave vdst out-mask)
                                          (rdna-sgpr-set32 wave vdst (wrap 32 out-mask)))
                                      (rdna-set-vcc-mask wave out-mask))))
                               (t
                                `((dotimes (l lanes)
                                    (when (/= (bit-at emask l) 0)
                                      ,(if d64
                                           `(rdna-vgpr-set64 wave vdst l
                                                             (logior (aref *rdna-tmp-lo* l)
                                                                     (ash (aref *rdna-tmp-hi* l) 32)))
                                           `(rdna-vgpr-set32 wave vdst l (aref *rdna-tmp-lo* l)))))
                                  ,@(when writes-vcc
                                      `((if (= is-vop3 1)
                                            (if (= (rdna-wave64 wave) 1)
                                                (rdna-sgpr-set64 wave sdst out-vcc)
                                                (rdna-sgpr-set32 wave sdst (wrap 32 out-vcc)))
                                            (rdna-set-vcc-mask wave out-vcc)))))))
                           1))
                       valu-cases))))))
    `(progn
       ,(rdna-exec-emit-chunked
         'rdna-exec-salu
         '((wave rdna) (op-idx (signed-byte 32)) (sdst u32) (c0 u32) (c1 u32) (simm16 u32) (lit u32))
         '((declare (type rdna wave) (type (signed-byte 32) op-idx)
                    (type u32 sdst c0 c1 simm16 lit)
                    (ignorable wave sdst c0 c1 simm16 lit)))
         (nreverse salu-cases)
         '(rdna-exec-srcs-ok (aref *rdna-exec-uses* op-idx) c0 c1 0))
       ,(rdna-exec-emit-chunked
         'rdna-exec-valu
         '((wave rdna) (op-idx (signed-byte 32)) (vdst u32) (sdst u32) (c0 u32) (c1 u32) (c2 u32)
           (lit u32) (is-vop3 u8) (abs-m u8) (neg-m u8) (omod u8) (clmp u8))
         '((declare (type rdna wave) (type (signed-byte 32) op-idx)
                    (type u32 vdst sdst c0 c1 c2 lit)
                    (type u8 is-vop3 abs-m neg-m omod clmp)
                    (ignorable wave vdst sdst c0 c1 c2 lit is-vop3 abs-m neg-m omod clmp)))
         (nreverse valu-cases)
         '(if (or (and (/= clmp 0) (= (bit-at (aref *rdna-exec-uses* op-idx) 3) 1))
                  (and (/= omod 0) (= (bit-at (aref *rdna-exec-uses* op-idx) 4) 1)))
              0
              (rdna-exec-srcs-ok (aref *rdna-exec-uses* op-idx) c0 c1 c2))))))

(define-rdna-alu-executors)

;;; ---- SMEM, GLOBAL/FLAT, SOPP, and lane transfers -------------------------------------------------

(defun rdna-exec-global-atomic32 (op va data)
  (declare (type u32 op data) (type u64 va))
  (let* ((old (rdna-exec-mem-read32 va))
         (nv (case op
               (48 data)                                                    ; swap
               (50 (wrap 32 (+ old data)))                                  ; add
               (51 (wrap 32 (- old data)))                                  ; sub
               (53 (if (< (sext 32 old) (sext 32 data)) old data))          ; smin
               (54 (if (< old data) old data))                              ; umin
               (55 (if (> (sext 32 old) (sext 32 data)) old data))          ; smax
               (56 (if (> old data) old data))                              ; umax
               (57 (logand old data))                                       ; and
               (58 (logior old data))                                       ; or
               (59 (logxor old data))                                       ; xor
               (60 (if (>= old data) 0 (wrap 32 (+ old 1))))                ; inc
               (61 (if (or (= old 0) (> old data)) data (wrap 32 (- old 1)))) ; dec
               (t old))))
    (rdna-exec-mem-write32 va nv)
    old))

(defun rdna-exec-global-atomic64 (op va data)
  (declare (type u32 op) (type u64 va data))
  (let* ((old (rdna-exec-mem-read64 va))
         (nv (case op
               (80 data)                                                    ; swap_x2
               (82 (wrap 64 (+ old data)))                                  ; add_x2
               (83 (wrap 64 (- old data)))                                  ; sub_x2
               (85 (if (< (sext 64 old) (sext 64 data)) old data))          ; smin_x2
               (86 (if (< old data) old data))                              ; umin_x2
               (87 (if (> (sext 64 old) (sext 64 data)) old data))          ; smax_x2
               (88 (if (> old data) old data))                              ; umax_x2
               (89 (logand old data))                                       ; and_x2
               (90 (logior old data))                                       ; or_x2
               (91 (logxor old data))                                       ; xor_x2
               (92 (if (>= old data) 0 (wrap 64 (+ old 1))))                ; inc_x2
               (93 (if (or (= old 0) (> old data)) data (wrap 64 (- old 1)))) ; dec_x2
               (t old))))
    (rdna-exec-mem-write64 va nv)
    old))

(defun rdna-exec-gfx9-global-map-op (op)
  "map GFX9 GLOBAL/FLAT opcode to canonical RDNA 2 GLOBAL opcode for RDNA-EXEC-GLOBAL-OP, or #xFFFF"
  (declare (type u32 op))
  (case op
    (16 8)  (17 9)  (18 10) (19 11) (20 12) (21 13) (22 15) (23 14) ; loads u8..b128 (x3/x4 swapped vs RDNA2)
    (24 24) (26 26) (28 28) (29 29) (30 31) (31 30)                 ; stores b8..b128 (x3/x4 swapped vs RDNA2)
    (64 48) (65 49) (66 50) (67 51) (68 53) (69 54) (70 55) (71 56) ; 32-bit atomics
    (72 57) (73 58) (74 59) (75 60) (76 61)
    (96 80) (97 81) (98 82) (99 83) (100 85) (101 86) (102 87) (103 88) ; 64-bit atomics
    (104 89) (105 90) (106 91) (107 92) (108 93)
    (otherwise #xFFFF)))

(defun rdna-exec-vglobal-map-op (op)
  "map GFX12 VGLOBAL/VFLAT opcode to RDNA 2 canonical GLOBAL opcode for RDNA-EXEC-GLOBAL-OP, or #xFFFF"
  (declare (type u32 op))
  (case op
    (16 8)  (17 9)  (18 10) (19 11) (20 12) (21 13) (22 15) (23 14) ; loads u8..b128
    (24 24) (25 26) (26 28) (27 29) (28 31) (29 30)                 ; stores b8..b128
    (51 48) (52 49) (53 50) (54 51) (56 53) (57 54) (58 55) (59 56) ; 32-bit atomics
    (60 57) (61 58) (62 59) (63 60) (64 61)
    (65 80) (66 81) (67 82) (68 83) (69 85) (70 86) (71 87) (72 88) ; 64-bit atomics
    (73 89) (74 90) (75 91) (76 92) (77 93)
    (otherwise #xFFFF)))

(defun rdna-exec-global-op (wave is-global op vdst addr data saddr soff glc)
  "Execute one GLOBAL/FLAT/VGLOBAL/VFLAT memory instruction across active lanes -> 1 ok, 0 unsupported."
  (declare (type rdna wave) (type u8 is-global glc) (type u32 op vdst addr data saddr)
           (type (signed-byte 32) soff))
  (let ((lanes (if (= (rdna-wave64 wave) 1) 64 32))
        (emask (rdna-exec-mask wave))
        (use-saddr (and (= is-global 1) (< saddr 106)))
        (ok 1))
    (declare (type u32 lanes) (type u64 emask) (type u8 ok))
    (dotimes (l lanes)
      (when (/= (bit-at emask l) 0)
        (let ((va (wrap 64 (+ (if use-saddr
                                  (+ (rdna-sgpr-get64 wave saddr) (rdna-vgpr-get32 wave addr l))
                                  (rdna-vgpr-get64 wave addr l))
                              soff))))
          (declare (type u64 va))
          (case op
            (8  (rdna-vgpr-set32 wave vdst l (rdna-exec-mem-read8 va)))                         ; load_ubyte
            (9  (rdna-vgpr-set32 wave vdst l (wrap 32 (sext 8 (rdna-exec-mem-read8 va)))))      ; load_sbyte
            (10 (rdna-vgpr-set32 wave vdst l (rdna-exec-mem-read16 va)))                        ; load_ushort
            (11 (rdna-vgpr-set32 wave vdst l (wrap 32 (sext 16 (rdna-exec-mem-read16 va)))))    ; load_sshort
            (12 (rdna-vgpr-set32 wave vdst l (rdna-exec-mem-read32 va)))                        ; load_dword
            (13 (rdna-vgpr-set64 wave vdst l (rdna-exec-mem-read64 va)))                        ; load_dwordx2
            (14 (dotimes (k 4)                                                                   ; load_dwordx4
                  (rdna-vgpr-set32 wave (wrap 8 (+ vdst k)) l (rdna-exec-mem-read32 (+ va (* k 4))))))
            (15 (dotimes (k 3)                                                                   ; load_dwordx3
                  (rdna-vgpr-set32 wave (wrap 8 (+ vdst k)) l (rdna-exec-mem-read32 (+ va (* k 4))))))
            (24 (rdna-exec-mem-write8 va (rdna-vgpr-get32 wave data l)))                        ; store_byte
            (26 (rdna-exec-mem-write16 va (rdna-vgpr-get32 wave data l)))                       ; store_short
            (28 (rdna-exec-mem-write32 va (rdna-vgpr-get32 wave data l)))                       ; store_dword
            (29 (rdna-exec-mem-write64 va (rdna-vgpr-get64 wave data l)))                       ; store_dwordx2
            (30 (dotimes (k 4)                                                                   ; store_dwordx4
                  (rdna-exec-mem-write32 (+ va (* k 4)) (rdna-vgpr-get32 wave (wrap 8 (+ data k)) l))))
            (31 (dotimes (k 3)                                                                   ; store_dwordx3
                  (rdna-exec-mem-write32 (+ va (* k 4)) (rdna-vgpr-get32 wave (wrap 8 (+ data k)) l))))
            (49 (let ((src (rdna-vgpr-get32 wave data l))                                        ; atomic_cmpswap
                      (cmp (rdna-vgpr-get32 wave (wrap 8 (+ data 1)) l))
                      (old (rdna-exec-mem-read32 va)))
                  (when (= old cmp) (rdna-exec-mem-write32 va src))
                  (when (/= glc 0) (rdna-vgpr-set32 wave vdst l old))))
            ((48 50 51 53 54 55 56 57 58 59 60 61)
             (let ((old (rdna-exec-global-atomic32 op va (rdna-vgpr-get32 wave data l))))
               (when (/= glc 0) (rdna-vgpr-set32 wave vdst l old))))
            (81 (let ((src (rdna-vgpr-get64 wave data l))                                        ; atomic_cmpswap_x2
                      (cmp (rdna-vgpr-get64 wave (wrap 8 (+ data 2)) l))
                      (old (rdna-exec-mem-read64 va)))
                  (when (= old cmp) (rdna-exec-mem-write64 va src))
                  (when (/= glc 0) (rdna-vgpr-set64 wave vdst l old))))
            ((80 82 83 85 86 87 88 89 90 91 92 93)
             (let ((old (rdna-exec-global-atomic64 op va (rdna-vgpr-get64 wave data l))))
               (when (/= glc 0) (rdna-vgpr-set64 wave vdst l old))))
            (otherwise (setq ok 0))))))
    ok))

;;; ---- single-instruction step & run loop ----------------------------------------------------------

(defmacro define-rdna-step ()
  (flet ((fi (fmt) (rdna-exec-fmt-index fmt))
         (ei (name) (rdna-exec-enc-index name))
         (fld (fmt field w)
           (let ((s (rdna-field-spec fmt field)))
             `(bit-field ,w ,(second s) ,(third s)))))
    (let ((sop2-i (fi 'sop2)) (sopk-i (fi 'sopk)) (sop1-i (fi 'sop1))
          (sopc-i (fi 'sopc)) (sopp-i (fi 'sopp)) (smem-i (fi 'smem))
          (vop2-i (fi 'vop2)) (vop1-i (fi 'vop1)) (vopc-i (fi 'vopc))
          (vop3a-i (fi 'vop3a)) (flat-i (fi 'flat)) (global-i (fi 'global))
          (vflat-i (fi 'vflat)) (vglobal-i (fi 'vglobal))
          (wait-vscnt (ei 's_waitcnt_vscnt)) (wait-vmcnt (ei 's_waitcnt_vmcnt))
          (wait-expcnt (ei 's_waitcnt_expcnt)) (wait-lgkmcnt (ei 's_waitcnt_lgkmcnt))
          (rfl (ei 'v_readfirstlane_b32)) (rl (ei 'v_readlane_b32)) (wl (ei 'v_writelane_b32))
          (endpgm (ei 's_endpgm)) (endpgm-s (ei 's_endpgm_saved))
          (endpgm-o (ei 's_endpgm_ordered_ps_done)) (code-end (ei 's_code_end))
          (nop (ei 's_nop)) (waitcnt (ei 's_waitcnt)) (waitcnt-dep (ei 's_waitcnt_depctr))
          (barrier (ei 's_barrier)) (bar-sig (ei 's_barrier_signal)) (bar-wait (ei 's_barrier_wait))
          (w-load (ei 's_wait_loadcnt)) (w-store (ei 's_wait_storecnt))
          (w-samp (ei 's_wait_samplecnt)) (w-bvh (ei 's_wait_bvhcnt))
          (w-exp (ei 's_wait_expcnt)) (w-ds (ei 's_wait_dscnt)) (w-km (ei 's_wait_kmcnt))
          (w-ld-ds (ei 's_wait_loadcnt_dscnt)) (w-st-ds (ei 's_wait_storecnt_dscnt))
          (w-alu (ei 's_wait_alu)) (w-idle (ei 's_wait_idle)) (w-ev (ei 's_wait_event))
          (delay-alu (ei 's_delay_alu))
          (clause (ei 's_clause))
          (rmode (ei 's_round_mode)) (dmode (ei 's_denorm_mode))
          (br (ei 's_branch)) (br-scc0 (ei 's_cbranch_scc0)) (br-scc1 (ei 's_cbranch_scc1))
          (br-vccz (ei 's_cbranch_vccz)) (br-vccnz (ei 's_cbranch_vccnz))
          (br-execz (ei 's_cbranch_execz)) (br-execnz (ei 's_cbranch_execnz))
          (sld1 (or (ei 's_load_dword) (ei 's_load_b32)))
          (sld2 (or (ei 's_load_dwordx2) (ei 's_load_b64)))
          (sld4 (or (ei 's_load_dwordx4) (ei 's_load_b128)))
          (sld8 (or (ei 's_load_dwordx8) (ei 's_load_b256)))
          (sld16 (or (ei 's_load_dwordx16) (ei 's_load_b512)))
          (sgl1 (ei 's_gl1_inv)) (sdinv (ei 's_dcache_inv))
          (refuse '(setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))
      `(defun rdna-exec-step (wave)
         "Execute one RDNA instruction at (rdna-pc wave) -> +RDNA-EXEC-RUNNING+, ENDED, or REFUSED."
         (declare (type rdna wave))
         (let ((widx (wrap 32 (ash (rdna-pc wave) -2))))
           (if (>= widx *rdna-nprog*)
               (progn (setq *rdna-exec-status* +rdna-exec-refused+ *rdna-exec-bad-op* -1)
                      +rdna-exec-refused+)
               (let* ((lo (aref *rdna-prog* widx))
                      (hi (if (< (+ widx 1) *rdna-nprog*) (aref *rdna-prog* (+ widx 1)) 0))
                      (w (logior lo (ash hi 32)))
                      (fmt (rdna-format-of lo))
                      (ndw (rdna-insn-dwords lo hi))
                      (op-idx (rdna-decode lo hi))
                      (lit (if (and (> ndw 1) (< (+ widx (- ndw 1)) *rdna-nprog*))
                               (aref *rdna-prog* (+ widx (- ndw 1))) 0))
                      (next-pc (wrap 64 (+ (rdna-pc wave) (ash ndw 2))))
                      (st +rdna-exec-running+)
                      (ok 0))
                 (declare (type u32 lo hi ndw lit) (type u64 w next-pc)
                          (type (signed-byte 32) fmt op-idx) (type u8 st ok)
                          (ignorable w lit ok))
                 (setf (rdna-npc wave) next-pc)
                 (setq *rdna-exec-bad-src* -1)
                 (cond
                   ((< op-idx 0)
                    (setq st +rdna-exec-refused+ *rdna-exec-bad-op* -1))
                   ,@(when sop2-i
                       `(((= fmt ,sop2-i)
                          (setq ok (rdna-exec-salu wave op-idx
                                                   ,(fld 'sop2 'sdst 'w)
                                                   ,(fld 'sop2 'ssrc0 'w)
                                                   ,(fld 'sop2 'ssrc1 'w) 0 lit))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when sop1-i
                       `(((= fmt ,sop1-i)
                          ,(if bar-sig
                               `(if (= op-idx ,bar-sig)
                                    (setq ok 1)
                                    (setq ok (rdna-exec-salu wave op-idx
                                                             ,(fld 'sop1 'sdst 'w)
                                                             ,(fld 'sop1 'ssrc0 'w) 0 0 lit)))
                               `(setq ok (rdna-exec-salu wave op-idx
                                                         ,(fld 'sop1 'sdst 'w)
                                                         ,(fld 'sop1 'ssrc0 'w) 0 0 lit)))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when sopc-i
                       `(((= fmt ,sopc-i)
                          (setq ok (rdna-exec-salu wave op-idx 0
                                                   ,(fld 'sopc 'ssrc0 'w)
                                                   ,(fld 'sopc 'ssrc1 'w) 0 lit))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when sopk-i
                       `(((= fmt ,sopk-i)
                          (if (or ,@(loop for x in (list wait-vscnt wait-vmcnt wait-expcnt wait-lgkmcnt)
                                          when x collect `(= op-idx ,x)))
                              (setq ok 1)
                              ;; S_CMPK's S0 is the register that SDST names
                              (setq ok (rdna-exec-salu wave op-idx
                                                       ,(fld 'sopk 'sdst 'w) ,(fld 'sopk 'sdst 'w) 0
                                                       ,(fld 'sopk 'simm16 'w) lit)))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when sopp-i
                       `(((= fmt ,sopp-i)
                          (let ((imm (sext 16 ,(fld 'sopp 'simm16 'w))))
                            (declare (type (signed-byte 32) imm) (ignorable imm))
                            (cond
                              ((or ,@(loop for x in (list endpgm endpgm-s endpgm-o code-end)
                                           when x collect `(= op-idx ,x)))
                               (setq st +rdna-exec-ended+))
                              ((or ,@(loop for x in (list nop waitcnt waitcnt-dep barrier bar-wait
                                                          w-load w-store w-samp w-bvh w-exp w-ds w-km
                                                          w-ld-ds w-st-ds w-alu w-idle w-ev delay-alu
                                                          clause rmode dmode)
                                           when x collect `(= op-idx ,x)))
                               nil)
                              ,@(when br `(((= op-idx ,br)
                                            (setf (rdna-npc wave) (wrap 64 (+ next-pc (ash imm 2)))))))
                              ,@(when br-scc0 `(((= op-idx ,br-scc0)
                                                 (when (= (rdna-scc wave) 0)
                                                   (setf (rdna-npc wave) (wrap 64 (+ next-pc (ash imm 2))))))))
                              ,@(when br-scc1 `(((= op-idx ,br-scc1)
                                                 (when (/= (rdna-scc wave) 0)
                                                   (setf (rdna-npc wave) (wrap 64 (+ next-pc (ash imm 2))))))))
                              ,@(when br-vccz `(((= op-idx ,br-vccz)
                                                 (when (= (rdna-vcc-mask wave) 0)
                                                   (setf (rdna-npc wave) (wrap 64 (+ next-pc (ash imm 2))))))))
                              ,@(when br-vccnz `(((= op-idx ,br-vccnz)
                                                  (when (/= (rdna-vcc-mask wave) 0)
                                                    (setf (rdna-npc wave) (wrap 64 (+ next-pc (ash imm 2))))))))
                              ,@(when br-execz `(((= op-idx ,br-execz)
                                                  (when (= (rdna-exec-mask wave) 0)
                                                    (setf (rdna-npc wave) (wrap 64 (+ next-pc (ash imm 2))))))))
                              ,@(when br-execnz `(((= op-idx ,br-execnz)
                                                   (when (/= (rdna-exec-mask wave) 0)
                                                     (setf (rdna-npc wave) (wrap 64 (+ next-pc (ash imm 2))))))))
                              (t (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))))
                   ,@(when (and smem-i (assoc 'sbase (rdna-format-fields 'smem) :test #'string=)
                                (assoc 'soffset (rdna-format-fields 'smem) :test #'string=))
                       (let* ((has-ioff (assoc 'ioffset (rdna-format-fields 'smem) :test #'string=))
                              (has-imm (assoc 'imm (rdna-format-fields 'smem) :test #'string=))
                              (off-form (cond (has-ioff `(sext 24 ,(fld 'smem 'ioffset 'w)))
                                              (has-imm `(if (= ,(fld 'smem 'imm 'w) 1)
                                                            (sext 21 ,(fld 'smem 'offset 'w))
                                                            (rdna-read-src32 wave (logand ,(fld 'smem 'offset 'w) #x7F) 0 0 0)))
                                              (t `(sext 21 ,(fld 'smem 'offset 'w)))))
                              (soff-form (if has-imm
                                             `(if (= ,(fld 'smem 'soe 'w) 1)
                                                  (rdna-read-src32 wave soff-code 0 0 0)
                                                  0)
                                             `(if (= soff-code +src-null+) 0 (rdna-read-src32 wave soff-code 0 0 0)))))
                         `(((= fmt ,smem-i)
                            (let* ((sbase (* 2 ,(fld 'smem 'sbase 'w)))
                                   (sdata ,(fld 'smem 'sdata 'w))
                                   (soff-code ,(fld 'smem 'soffset 'w))
                                   (off ,off-form)
                                   (base (logand (rdna-sgpr-get64 wave sbase) #xFFFFFFFFFFFFFFFC))
                                   (soff ,soff-form)
                                   (va (wrap 64 (+ base off soff))))
                              (declare (type u32 sbase sdata soff-code soff) (type (signed-byte 32) off)
                                       (type u64 base va))
                              (cond
                                ,@(when sld1 `(((= op-idx ,sld1) (rdna-sgpr-set32 wave sdata (rdna-exec-mem-read32 va)))))
                                ,@(when sld2 `(((= op-idx ,sld2)
                                                (dotimes (k 2) (rdna-sgpr-set32 wave (+ sdata k) (rdna-exec-mem-read32 (+ va (* k 4))))))))
                                ,@(when sld4 `(((= op-idx ,sld4)
                                                (dotimes (k 4) (rdna-sgpr-set32 wave (+ sdata k) (rdna-exec-mem-read32 (+ va (* k 4))))))))
                                ,@(when sld8 `(((= op-idx ,sld8)
                                                (dotimes (k 8) (rdna-sgpr-set32 wave (+ sdata k) (rdna-exec-mem-read32 (+ va (* k 4))))))))
                                ,@(when sld16 `(((= op-idx ,sld16)
                                                 (dotimes (k 16) (rdna-sgpr-set32 wave (+ sdata k) (rdna-exec-mem-read32 (+ va (* k 4))))))))
                                ,@(when (or sgl1 sdinv)
                                    `(((or ,@(loop for x in (list sgl1 sdinv) when x collect `(= op-idx ,x))) nil)))
                                (t (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx))))))))
                   ,@(when vop1-i
                       `(((= fmt ,vop1-i)
                          (let ((vdst ,(fld 'vop1 'vdst 'w)) (c0 ,(fld 'vop1 'src0 'w)))
                            (cond
                              ,@(when rfl
                                  `(((and (= op-idx ,rfl) (= (rdna-exec-srcs-ok 1 c0 0 0) 0)) ,refuse)
                                    ((= op-idx ,rfl)
                                     (let ((emask (rdna-exec-mask wave)) (lanes (if (= (rdna-wave64 wave) 1) 64 32))
                                           (found 0) (val 0))
                                       (dotimes (l lanes)
                                         (when (and (= found 0) (/= (bit-at emask l) 0))
                                           (setq val (rdna-read-src32 wave c0 l lit 0) found 1)))
                                       (rdna-sgpr-set32 wave (logand vdst #x7F) val)))))
                              (t (setq ok (rdna-exec-valu wave op-idx vdst +src-vcc-lo+ c0 0 0 lit 0 0 0 0 0))
                                 (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx))))))))
                   ,@(when vop2-i
                       `(((= fmt ,vop2-i)
                          (setq ok (rdna-exec-valu wave op-idx
                                                   ,(fld 'vop2 'vdst 'w) +src-vcc-lo+
                                                   ,(fld 'vop2 'src0 'w)
                                                   (+ +src-vgpr0+ ,(fld 'vop2 'vsrc1 'w))
                                                   0 lit 0 0 0 0 0))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when vopc-i
                       `(((= fmt ,vopc-i)
                          (setq ok (rdna-exec-valu wave op-idx +src-vcc-lo+ +src-vcc-lo+
                                                   ,(fld 'vopc 'src0 'w)
                                                   (+ +src-vgpr0+ ,(fld 'vopc 'vsrc1 'w))
                                                   0 lit 0 0 0 0 0))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when vop3a-i
                       `(((= fmt ,vop3a-i)
                          (let ((vdst ,(fld 'vop3a 'vdst 'w))
                                (sdst ,(if (assoc 'vop3b (rdna-formats) :test #'string=)
                                           (fld 'vop3b 'sdst 'w) 0))
                                (c0 ,(fld 'vop3a 'src0 'w))
                                (c1 ,(fld 'vop3a 'src1 'w))
                                (c2 ,(fld 'vop3a 'src2 'w))
                                (abs-m ,(fld 'vop3a 'abs 'w))
                                (neg-m ,(fld 'vop3a 'neg 'w))
                                (omod ,(fld 'vop3a 'omod 'w))
                                (clmp ,(fld 'vop3a 'clmp 'w)))
                            (cond
                              ,@(when rfl
                                  `(((and (= op-idx ,rfl) (= (rdna-exec-srcs-ok 1 c0 0 0) 0)) ,refuse)
                                    ((= op-idx ,rfl)
                                     (let ((emask (rdna-exec-mask wave)) (lanes (if (= (rdna-wave64 wave) 1) 64 32))
                                           (found 0) (val 0))
                                       (dotimes (l lanes)
                                         (when (and (= found 0) (/= (bit-at emask l) 0))
                                           (setq val (rdna-read-src32 wave c0 l lit 0) found 1)))
                                       (rdna-sgpr-set32 wave (logand vdst #x7F) val)))))
                              ,@(when rl
                                  `(((and (= op-idx ,rl) (= (rdna-exec-srcs-ok 3 c0 c1 0) 0)) ,refuse)
                                    ((= op-idx ,rl)
                                     (let ((lane (logand (rdna-read-src32 wave c1 0 lit 0) 63)))
                                       (rdna-sgpr-set32 wave (logand vdst #x7F)
                                                        (rdna-read-src32 wave c0 lane lit 0))))))
                              ,@(when wl
                                  `(((and (= op-idx ,wl) (= (rdna-exec-srcs-ok 3 c0 c1 0) 0)) ,refuse)
                                    ((= op-idx ,wl)
                                     (let ((val (rdna-read-src32 wave c0 0 lit 0))
                                           (lane (logand (rdna-read-src32 wave c1 0 lit 0) 63)))
                                       (rdna-vgpr-set32 wave vdst lane val)))))
                              (t (setq ok (rdna-exec-valu wave op-idx vdst sdst c0 c1 c2 lit 1
                                                          abs-m neg-m omod clmp))
                                 (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx))))))))
                   ,@(when (and global-i (assoc 'saddr (rdna-format-fields 'global) :test #'string=))
                       `(((= fmt ,global-i)
                          (setq ok (rdna-exec-global-op wave 1
                                                        ,(cond ((< (rdna-gfx) 10)
                                                                `(rdna-exec-gfx9-global-map-op ,(fld 'global 'op 'w)))
                                                               ((= (rdna-gfx) 11)
                                                                `(rdna-exec-vglobal-map-op ,(fld 'global 'op 'w)))
                                                               (t (fld 'global 'op 'w)))
                                                        ,(fld 'global 'vdst 'w)
                                                        ,(fld 'global 'addr 'w)
                                                        ,(fld 'global 'data 'w)
                                                        ,(fld 'global 'saddr 'w)
                                                        (sext ,(if (or (< (rdna-gfx) 10) (= (rdna-gfx) 11)) 13 12) ,(fld 'global 'offset 'w))
                                                        ,(fld 'global 'glc 'w)))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when (and flat-i (assoc 'saddr (rdna-format-fields 'flat) :test #'string=))
                       `(((= fmt ,flat-i)
                          (setq ok (rdna-exec-global-op wave 0
                                                        ,(cond ((< (rdna-gfx) 10)
                                                                `(rdna-exec-gfx9-global-map-op ,(fld 'flat 'op 'w)))
                                                               ((= (rdna-gfx) 11)
                                                                `(rdna-exec-vglobal-map-op ,(fld 'flat 'op 'w)))
                                                               (t (fld 'flat 'op 'w)))
                                                        ,(fld 'flat 'vdst 'w)
                                                        ,(fld 'flat 'addr 'w)
                                                        ,(fld 'flat 'data 'w)
                                                        ,(fld 'flat 'saddr 'w)
                                                        ,(if (< (rdna-gfx) 10)
                                                             `(logand ,(fld 'flat 'offset 'w) #xFFF)
                                                             `(sext ,(if (= (rdna-gfx) 11) 13 12) ,(fld 'flat 'offset 'w)))
                                                        ,(fld 'flat 'glc 'w)))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when (and vglobal-i (assoc 'saddr (rdna-format-fields 'vglobal) :test #'string=))
                       `(((= fmt ,vglobal-i)
                          (let ((w2 (if (< (+ widx 2) *rdna-nprog*) (aref *rdna-prog* (+ widx 2)) 0)))
                            (declare (type u32 w2))
                            (setq ok (rdna-exec-global-op wave 1
                                                          (rdna-exec-vglobal-map-op ,(fld 'vglobal 'op 'w))
                                                          ,(fld 'vglobal 'vdst 'w)
                                                          (bit-field w2 0 8)
                                                          ,(fld 'vglobal 'vsrc 'w)
                                                          ,(fld 'vglobal 'saddr 'w)
                                                          (sext 24 (bit-field w2 8 24))
                                                          (logand ,(fld 'vglobal 'th 'w) 1))))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   ,@(when (and vflat-i (assoc 'saddr (rdna-format-fields 'vflat) :test #'string=))
                       `(((= fmt ,vflat-i)
                          (let ((w2 (if (< (+ widx 2) *rdna-nprog*) (aref *rdna-prog* (+ widx 2)) 0)))
                            (declare (type u32 w2))
                            (setq ok (rdna-exec-global-op wave 0
                                                          (rdna-exec-vglobal-map-op ,(fld 'vflat 'op 'w))
                                                          ,(fld 'vflat 'vdst 'w)
                                                          (bit-field w2 0 8)
                                                          ,(fld 'vflat 'vsrc 'w)
                                                          ,(fld 'vflat 'saddr 'w)
                                                          (sext 24 (bit-field w2 8 24))
                                                          (logand ,(fld 'vflat 'th 'w) 1))))
                          (when (= ok 0) (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))))
                   (t (setq st +rdna-exec-refused+ *rdna-exec-bad-op* op-idx)))
                 (when (= st +rdna-exec-running+)
                   (setf (rdna-pc wave) (rdna-npc wave)))
                 (setq *rdna-exec-status* st)
                 st)))))))

(define-rdna-step)

(defun rdna-exec-run (wave &optional (limit 100000))
  "Step WAVE until s_endpgm, refusal, or LIMIT steps; returns final status (+RDNA-EXEC-*+)."
  (declare (type rdna wave) (type u32 limit))
  (setq *rdna-exec-steps* 0 *rdna-exec-status* +rdna-exec-running+ *rdna-exec-bad-op* -1)
  (let ((st +rdna-exec-running+))
    (declare (type u8 st))
    (dotimes (i limit (progn (setq *rdna-exec-status* +rdna-exec-limit+) +rdna-exec-limit+))
      (setq st (rdna-exec-step wave)
            *rdna-exec-steps* (+ i 1))
      (when (/= st +rdna-exec-running+)
        (return st)))))

(defun rdna-exec-dispatch-w64 (wave wg-x group-size kernarg-va &optional (limit 100000))
  "Run one workgroup WG-X of GROUP-SIZE lanes as wave64 waves in the pm4.lisp ABI:
   s[0:1] = KERNARG-VA, s2 = WG-X, v0[L] = wave_base + L, EXEC[63:0] = active mask.
   Returns +RDNA-EXEC-ENDED+ if all waves finished cleanly, else the failing status."
  (declare (type rdna wave) (type u32 wg-x group-size limit) (type u64 kernarg-va))
  (let ((base 0) (st +rdna-exec-ended+))
    (declare (type u32 base) (type u8 st))
    (loop while (< base group-size)
          do (let* ((rem (- group-size base))
                    (n (if (> rem 64) 64 rem))
                    (mask (if (= n 64) #xFFFFFFFFFFFFFFFF (- (ash 1 n) 1))))
               (rdna-exec-init wave mask 1)
               (rdna-sgpr-set64 wave 0 kernarg-va)
               (rdna-sgpr-set32 wave 2 wg-x)
               (dotimes (l n) (rdna-vgpr-set32 wave 0 l (+ base l)))
               (setq st (rdna-exec-run wave limit))
               (when (/= st +rdna-exec-ended+) (return st))
               (setq base (+ base 64))))
    st))

(defun rdna-exec-dispatch-w32 (wave wg-x group-size kernarg-va &optional (limit 100000))
  "Run one workgroup WG-X of GROUP-SIZE lanes as wave32 waves in the pm4.lisp ABI:
   s[0:1] = KERNARG-VA, s2 = WG-X, v0[L] = wave_base + L, EXEC_LO = active mask.
   Returns +RDNA-EXEC-ENDED+ if all waves finished cleanly, else the failing status."
  (declare (type rdna wave) (type u32 wg-x group-size limit) (type u64 kernarg-va))
  (let ((base 0) (st +rdna-exec-ended+))
    (declare (type u32 base) (type u8 st))
    (loop while (< base group-size)
          do (let* ((rem (- group-size base))
                    (n (if (> rem 32) 32 rem))
                    (mask (if (= n 32) #xFFFFFFFF (- (ash 1 n) 1))))
               (rdna-exec-init wave mask 0)
               (rdna-sgpr-set64 wave 0 kernarg-va)
               (rdna-sgpr-set32 wave 2 wg-x)
               (dotimes (l n) (rdna-vgpr-set32 wave 0 l (+ base l)))
               (setq st (rdna-exec-run wave limit))
               (when (/= st +rdna-exec-ended+) (return st))
               (setq base (+ base 32))))
    st))
