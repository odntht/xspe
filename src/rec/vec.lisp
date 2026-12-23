;;;; vec.lisp - 128-bit vector registers, block aliases, spill slots and literal pool (host-neutral).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Run-time code (the static subset), beside emit.lisp: what gen.lisp and the host gen layers call for
;;;; 128-bit and scalar-FP operands (isel's :v128, :f32, :f64) on hosts with a 128-bit vector file (x86, A64).
;;;;
;;;;   - A 128-bit guest register or state slot lives in the guest state; a form reads it into a host vector
;;;;     temporary (rec-vec-in / rec-vslot-in) and stores the result back (rec-vec-out / rec-vslot-out). Hot
;;;;     128-bit guest GPRs and non-banned 128-bit state slots touched >= 2 times in a block are kept in vector
;;;;     aliases across the block (flushed on exit/call/fallback via rec-vflush-dirty and reloaded via
;;;;     rec-vload-hot).
;;;;   - Static 128-bit constants live in the block's 16-byte-aligned literal pool after the block's exit,
;;;;     deduplicated per block and patched by rec-pool-flush.
;;;;   - Every host-specific encoding and register-table rule lives in the host layer (emitx86.lisp,
;;;;     emita64.lisp):
;;;;       * Compile-time hooks: rec-vec-host-tables, rec-vec-pool-insn-loads, rec-vec-prefer-extra-p,
;;;;         rec-vec-host-extra-forms.
;;;;       * Run-time hooks: rec-vctx-load, rec-vctx-store, rec-vmov, rec-vconst-emit, rec-pool-pad,
;;;;         rec-pool-patch, rec-spill-gpr-load, rec-spill-gpr-store.

(in-package :rec)

(defmacro define-vec-tables ()
  ;; A host with no vector scratch or no extra vector aliases still gets a 1-element array holding 255 (never
  ;; read), because C has no zero-length arrays.
  (multiple-value-bind (scratch aliases) (rec-vec-host-tables)
    (let* ((slots (or scratch '(255)))
           (alias-slots (or aliases '(255)))
           (insn-loads (rec-vec-pool-insn-loads))
           (pool-loads (* 64 insn-loads)))
      `(progn
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (defconstant +rec-nvscratch+ ,(length scratch) "host vector temporaries per instruction")
           (defconstant +rec-nvalias-extra+ ,(length aliases) "extra host vector registers for block-hot aliases")
           (defconstant +rec-pool-insn+ 32
             "the static 128-bit values one guest instruction's plans may read (gen.lisp's variant-fits-p)")
           (defconstant +rec-pool-insn-loads+ ,insn-loads
             "the reads of them one guest instruction's code may hold")
           (defconstant +rec-pool-max+ 512
             "the pool's values (it keeps a value once): a block ends before an instruction that might pass it")
           (defconstant +rec-pool-loads+ ,pool-loads
             "the reads of them in a block: +rec-pool-insn-loads+ for each of its 64 instructions"))
         (declaim (type (simple-array u8 (,(length slots))) *rec-vscratch*)
                  (type (simple-array u8 (,(length alias-slots))) *rec-valias-extra*)
                  (type (simple-array u32 (,(* 2 pool-loads))) *rec-pool-fix*))
         (defparameter *rec-vscratch*
           (make-array ,(length slots) :element-type '(unsigned-byte 8) :initial-contents ',slots)
           "the vector temporaries, in the order they are taken")
         (defparameter *rec-valias-extra*
           (make-array ,(length alias-slots) :element-type '(unsigned-byte 8) :initial-contents ',alias-slots)
           "extra vector registers reserved for block-hot 128-bit vector aliases")
         (define-tls *rec-pool-fix*)
         (defparameter *rec-pool-fix*
           (make-array ,(* 2 pool-loads) :element-type '(unsigned-byte 32) :initial-element 0)
           "each pool load: where its fixup is in the block, and its constant index + metadata")))))

(define-vec-tables)

;;; ---- per-block vector alias allocator and literal pool state -----------------------------------------

(defconstant +rec-vslot-max+ 16 "max distinct vector-aliased non-GPR state slots tracked per block")
(defconstant +rec-vban-max+ 32 "max distinct state slot offsets banned from vector aliasing per block")
(defconstant +rec-vconst-max+ 32 "max distinct 128-bit constants tracked per block for constant aliasing")

(declaim (type u32 *rec-vfree* *rec-npool* *rec-nfix* *rec-insn-index*
               *rec-valias-slots* *rec-valias-mask* *rec-vdirty*)
         (type u8 *rec-vtemps-max* *rec-valias-n* *rec-kfree* *rec-kpinned* *rec-vrp-n*
               *rec-vslot-n* *rec-vban-n* *rec-vconst-n*)
         (type u16 *rec-vloop-scale* *rec-vcalls*)
         (type (simple-array u8 (128)) *rec-vuses* *rec-vfirst* *rec-valias* *rec-valias-slot*)
         (type (simple-array u16 (128)) *rec-vreads* *rec-vwrites*)
         (type (simple-array u8 (64)) *rec-vrp-gpr*)
         (type (simple-array u8 (32)) *rec-valias-gpr* *rec-valias-xmm* *rec-valias-first* *rec-valias-width*
               *rec-vconst-uses* *rec-vconst-reg*)
         (type (simple-array u32 (32)) *rec-valias-off* *rec-vban-off*)
         (type (simple-array u64 (32)) *rec-vconst-hi* *rec-vconst-lo*)
         (type (simple-array u32 (16)) *rec-vslot-off*)
         (type (simple-array u8 (16)) *rec-vslot-uses* *rec-vslot-first* *rec-vslot-ban* *rec-vslot-reg*
               *rec-vslot-slot* *rec-vslot-width*)
         (type (simple-array u64 (1024)) *rec-pool*))
(define-tls *rec-vfree* *rec-kfree* *rec-kpinned* *rec-vtemps-max*
            *rec-vuses* *rec-vfirst* *rec-vreads* *rec-vwrites*
            *rec-vloop-scale* *rec-vcalls* *rec-vrp-gpr* *rec-vrp-n*
            *rec-valias* *rec-valias-slot* *rec-valias-gpr* *rec-valias-xmm*
            *rec-valias-off* *rec-valias-first* *rec-valias-width*
            *rec-vslot-n* *rec-vslot-off* *rec-vslot-uses* *rec-vslot-first*
            *rec-vslot-ban* *rec-vslot-reg* *rec-vslot-slot* *rec-vslot-width*
            *rec-vban-n* *rec-vban-off*
            *rec-vconst-n* *rec-vconst-hi* *rec-vconst-lo* *rec-vconst-uses* *rec-vconst-reg*
            *rec-valias-n* *rec-valias-slots* *rec-valias-mask* *rec-vdirty*
            *rec-pool* *rec-npool* *rec-nfix* *rec-insn-index*)
(defparameter *rec-vfree* 0 "bitmask of free *rec-vscratch* indices for the current instruction")
(defparameter *rec-kfree* #xFE "bitmask of predicate/mask registers k1..k7 that are free (unused on hosts without them)")
(defparameter *rec-kpinned* 0 "bitmask of predicate/mask registers k1..k7 pinned by shared values")
(defparameter *rec-vtemps-max* 0 "peak vector scratch count for the current block")
(defparameter *rec-vuses* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
  "guest 128-bit GPR -> uses by the block's native instructions")
(defparameter *rec-vfirst* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
  "guest 128-bit GPR -> first native access in pass 1: 0 unseen, 1 read first, 2 unconditionally written first")
(defparameter *rec-vreads* (make-array 128 :element-type '(unsigned-byte 16) :initial-element 0)
  "guest 128-bit GPR -> weighted pass-1 read count for RP-RT-CHOOSE")
(defparameter *rec-vwrites* (make-array 128 :element-type '(unsigned-byte 16) :initial-element 0)
  "guest 128-bit GPR -> weighted pass-1 write count for RP-RT-CHOOSE")
(defparameter *rec-vloop-scale* 1 "execution weight multiplier for pass-1 vector counts (RP-WT-LOOP-SCALE)")
(defparameter *rec-vcalls* 0 "weighted call/fallback barriers seen in this block")
(defparameter *rec-vrp-gpr* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0)
  "active placement slot -> guest 128-bit GPR")
(defparameter *rec-vrp-n* 0 "active guest 128-bit GPRs packed for RP-RT-CHOOSE")
(defparameter *rec-valias* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 255)
  "guest 128-bit GPR -> its host vector alias in this block, or 255")
(defparameter *rec-valias-slot* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
  "guest 128-bit GPR -> its slot index in *rec-valias-gpr* / *rec-vdirty*")
(defparameter *rec-valias-gpr* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
  "active vector alias slot -> guest 128-bit GPR (0..127) or 128+slot-idx")
(defparameter *rec-valias-xmm* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
  "active vector alias slot -> host vector register")
(defparameter *rec-valias-off* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
  "active vector alias slot -> byte offset in guest context struct")
(defparameter *rec-valias-first* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
  "active vector alias slot -> first access kind (1 read-first, 2 unconditional write-first)")
(defparameter *rec-valias-width* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 128)
  "active vector alias slot -> state slot width in bits (128 full vector, 8/16/32 word-0 scalar)")
(defparameter *rec-vslot-n* 0 "distinct vector-aliased non-GPR state slots seen in pass 1")
(defparameter *rec-vslot-off* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
  "tracked vector state slot -> byte offset in guest context struct")
(defparameter *rec-vslot-uses* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "tracked vector state slot -> pass-1 instruction touch count")
(defparameter *rec-vslot-first* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "tracked vector state slot -> first access in pass 1 (0 unseen, 1 read first, 2 unconditional write first)")
(defparameter *rec-vslot-ban* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "tracked vector state slot -> 1 if also accessed as non-:v128 in this block")
(defparameter *rec-vslot-reg* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 255)
  "tracked vector state slot -> assigned host vector alias, or 255")
(defparameter *rec-vslot-slot* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "tracked vector state slot -> active alias slot index in *rec-vdirty*")
(defparameter *rec-vslot-width* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 128)
  "tracked vector state slot -> state slot width in bits (128 full vector, 8/16/32 word-0 scalar)")
(defparameter *rec-vban-n* 0 "distinct state slot offsets banned from vector aliasing in pass 1")
(defparameter *rec-vban-off* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
  "state slot offsets accessed as non-vector in this block (never consume *rec-vslot-off* entries)")
(defparameter *rec-vconst-n* 0 "distinct 128-bit constants seen in pass 1 for constant aliasing")
(defparameter *rec-vconst-hi* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
  "tracked 128-bit constant -> high 64 bits")
(defparameter *rec-vconst-lo* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
  "tracked 128-bit constant -> low 64 bits")
(defparameter *rec-vconst-uses* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
  "tracked 128-bit constant -> pass-1 use count")
(defparameter *rec-vconst-reg* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 255)
  "tracked 128-bit constant -> assigned host vector alias, or 255")
(defparameter *rec-valias-n* 0 "active vector aliases in this block")
(defparameter *rec-valias-slots* 0 "bitmask of *rec-vscratch* indices reserved for vector aliases")
(defparameter *rec-valias-mask* 0 "bitmask of host vector register numbers reserved for vector aliases")
(defparameter *rec-vdirty* 0 "bitmask of active vector alias slots written since last flush")
(defparameter *rec-pool* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
  "the block's 128-bit constants: low u64, high u64")
(defparameter *rec-npool* 0)
(defparameter *rec-nfix* 0)
(defparameter *rec-insn-index* 0 "index of the instruction being translated in its block")

(defun rec-vbegin-block ()
  "reset per-block 128-bit register, state-slot, and constant use counts and vector scratch peak"
  (setq *rec-vtemps-max* 0 *rec-wide* 0 *rec-vcalls* 0 *rec-vloop-scale* 1 *rec-vrp-n* 0
        *rec-vslot-n* 0 *rec-vban-n* 0 *rec-vconst-n* 0)
  (when (= *rec-gpr-bytes* 16)
    (dotimes (g (min *rec-vgprs* 128))
      (setf (aref *rec-vuses* g) 0
            (aref *rec-vfirst* g) 0
            (aref *rec-vreads* g) 0
            (aref *rec-vwrites* g) 0)))
  nil)

(defun rec-vslot-find (off)
  "index of tracked vector state slot at context byte offset OFF, or 255 if absent"
  (declare (type u32 off))
  (let ((n *rec-vslot-n*))
    (declare (type u8 n))
    (dotimes (s n 255)
      (when (= (aref *rec-vslot-off* s) off)
        (return-from rec-vslot-find s)))))

(defun rec-vban-p (off)
  "is context byte offset OFF banned from vector aliasing in this block?"
  (declare (type u32 off))
  (let ((n *rec-vban-n*))
    (declare (type u8 n))
    (dotimes (i n nil)
      (when (= (aref *rec-vban-off* i) off)
        (return-from rec-vban-p t)))))

(defun rec-vslot-intern-w (off width)
  "find or insert tracked vector state slot OFF of WIDTH bits in pass 1 -> index, or 255 if full"
  (declare (type u32 off) (type u8 width))
  (let ((s (rec-vslot-find off)))
    (declare (type u8 s))
    (cond ((< s +rec-vslot-max+)
           (unless (= (aref *rec-vslot-width* s) width)
             (setf (aref *rec-vslot-ban* s) 1))
           s)
          ((< *rec-vslot-n* +rec-vslot-max+)
           (let ((ns *rec-vslot-n*))
             (declare (type u8 ns))
             (setf (aref *rec-vslot-off* ns) off
                   (aref *rec-vslot-uses* ns) 0
                   (aref *rec-vslot-first* ns) 0
                   (aref *rec-vslot-ban* ns) 0
                   (aref *rec-vslot-reg* ns) +no-reg+
                   (aref *rec-vslot-slot* ns) 0
                   (aref *rec-vslot-width* ns) width
                   *rec-vslot-n* (+ ns 1))
             ns))
          (t 255))))

(defun rec-vslot-intern (off)
  "find or insert tracked 128-bit state slot OFF in pass 1 -> index, or 255 if full"
  (declare (type u32 off))
  (rec-vslot-intern-w off 128))

(defun rec-vslot-count (off)
  "record a pass-1 instruction use of 128-bit state slot OFF"
  (declare (type u32 off))
  (when (= *rec-counting* 1)
    (let ((s (rec-vslot-intern off)))
      (declare (type u8 s))
      (when (and (< s +rec-vslot-max+) (< (aref *rec-vslot-uses* s) 255))
        (setf (aref *rec-vslot-uses* s) (+ (aref *rec-vslot-uses* s) 1)))))
  nil)

(defun rec-vslot-read (off)
  "record a pass-1 read of 128-bit state slot OFF"
  (declare (type u32 off))
  (when (= *rec-counting* 1)
    (let ((s (rec-vslot-intern off)))
      (declare (type u8 s))
      (when (and (< s +rec-vslot-max+) (= (aref *rec-vslot-first* s) 0))
        (setf (aref *rec-vslot-first* s) 1))))
  nil)

(defun rec-vslot-write (off)
  "record an unconditional pass-1 full write of 128-bit state slot OFF"
  (declare (type u32 off))
  (when (= *rec-counting* 1)
    (let ((s (rec-vslot-intern off)))
      (declare (type u8 s))
      (when (and (< s +rec-vslot-max+) (= (aref *rec-vslot-first* s) 0))
        (setf (aref *rec-vslot-first* s) 2))))
  nil)

(defun rec-vslot-word0-count (off width)
  "record a pass-1 instruction use of narrow WIDTH-bit state slot OFF held in vector word 0"
  (declare (type u32 off) (type u8 width))
  (when (= *rec-counting* 1)
    (let ((s (rec-vslot-intern-w off width)))
      (declare (type u8 s))
      (when (and (< s +rec-vslot-max+) (< (aref *rec-vslot-uses* s) 255))
        (setf (aref *rec-vslot-uses* s) (+ (aref *rec-vslot-uses* s) 1)))))
  nil)

(defun rec-vslot-word0-read (off width)
  "record a pass-1 read of narrow WIDTH-bit state slot OFF held in vector word 0"
  (declare (type u32 off) (type u8 width))
  (when (= *rec-counting* 1)
    (let ((s (rec-vslot-intern-w off width)))
      (declare (type u8 s))
      (when (and (< s +rec-vslot-max+) (= (aref *rec-vslot-first* s) 0))
        (setf (aref *rec-vslot-first* s) 1))))
  nil)

(defun rec-vslot-word0-write (off width)
  "record an unconditional pass-1 write of narrow WIDTH-bit state slot OFF held in vector word 0"
  (declare (type u32 off) (type u8 width))
  (when (= *rec-counting* 1)
    (let ((s (rec-vslot-intern-w off width)))
      (declare (type u8 s))
      (when (and (< s +rec-vslot-max+) (= (aref *rec-vslot-first* s) 0))
        (setf (aref *rec-vslot-first* s) 2))))
  nil)

(defun rec-vslot-ban (off)
  "mark state slot OFF ineligible for vector aliasing in this block (accessed as non-vector)"
  (declare (type u32 off))
  (when (= *rec-counting* 1)
    (let ((s (rec-vslot-find off)))
      (declare (type u8 s))
      (when (< s +rec-vslot-max+)
        (setf (aref *rec-vslot-ban* s) 1)))
    (when (and (not (rec-vban-p off)) (< *rec-vban-n* +rec-vban-max+))
      (setf (aref *rec-vban-off* *rec-vban-n*) off
            *rec-vban-n* (+ *rec-vban-n* 1))))
  nil)

(defun rec-vcount (g)
  "record a use of 128-bit guest GPR G during pass 1"
  (declare (type u8 g))
  (when (and (= *rec-counting* 1) (< g 128) (< (aref *rec-vuses* g) 255))
    (setf (aref *rec-vuses* g) (+ (aref *rec-vuses* g) 1)))
  nil)

(defun rec-vread (g)
  "record a read of 128-bit guest GPR G during pass 1"
  (declare (type u8 g))
  (when (and (= *rec-counting* 1) (< g 128))
    (setf (aref *rec-vreads* g) (rp-wt-add-sat (aref *rec-vreads* g) *rec-vloop-scale*))
    (when (= (aref *rec-vfirst* g) 0)
      (setf (aref *rec-vfirst* g) 1)))
  nil)

(defun rec-vwrite (g)
  "record an unconditional full write of 128-bit guest GPR G during pass 1"
  (declare (type u8 g))
  (when (and (= *rec-counting* 1) (< g 128))
    (setf (aref *rec-vwrites* g) (rp-wt-add-sat (aref *rec-vwrites* g) *rec-vloop-scale*))
    (when (= (aref *rec-vfirst* g) 0)
      (setf (aref *rec-vfirst* g) 2)))
  nil)

(defun rec-vweights-to-rp (read-role write-role call-role uclob-role)
  "Pack pass-1 weighted vector counts into RP-WT-* and emit them into RP-RT-CHOOSE."
  (declare (type u8 read-role write-role call-role uclob-role))
  (let ((ng (min *rec-vgprs* 128)) (n 0))
    (declare (type u8 ng n))
    (dotimes (g ng)
      (when (and (< n +rp-max-regs+)
                 (or (> (aref *rec-vreads* g) 0) (> (aref *rec-vwrites* g) 0)))
        (setf (aref *rec-vrp-gpr* n) g)
        (setq n (+ n 1))))
    (setq *rec-vrp-n* n)
    (rp-wt-begin n *rec-vloop-scale*)
    (let ((live 0))
      (declare (type u64 live))
      (dotimes (i n)
        (let ((g (aref *rec-vrp-gpr* i)))
          (declare (type u8 g))
          (setq live (logior live (ash 1 i)))
          (rp-wt-read i (aref *rec-vreads* g))
          (rp-wt-write i (aref *rec-vwrites* g))))
      (when (> *rec-vcalls* 0) (rp-wt-call live *rec-vcalls*)))
    (rp-wt-emit-to-chooser read-role write-role call-role uclob-role)
    n))

(defun rec-need-vtemps (n)
  "an instruction of the block may take N vector scratch registers at once"
  (declare (type u8 n))
  (when (and (= *rec-counting* 1) (> n *rec-vtemps-max*)) (setq *rec-vtemps-max* (min n +rec-nvscratch+)))
  nil)

(defmacro with-rec-vec-alias-pick ((extra idx vreg) k savail &body body)
  "bind EXTRA, IDX and VREG for alias slot K given SAVAIL unused scratch slots, according to the host's
   REC-VEC-PREFER-EXTRA-P rule (extra aliases first on uniform register files; free low scratch first where
   extra registers require wider prefixes)"
  (if (rec-vec-prefer-extra-p)
      `(let* ((,extra (< ,k +rec-nvalias-extra+))
              (,idx (if ,extra ,k (- (- +rec-nvscratch+ 1) (- ,k +rec-nvalias-extra+))))
              (,vreg (if ,extra (aref *rec-valias-extra* ,idx) (aref *rec-vscratch* ,idx))))
         (declare (type u8 ,idx ,vreg))
         ,@body)
      `(let* ((,extra (>= ,k ,savail))
              (,idx (if ,extra (- ,k ,savail) (- (- +rec-nvscratch+ 1) ,k)))
              (,vreg (if ,extra (aref *rec-valias-extra* ,idx) (aref *rec-vscratch* ,idx))))
         (declare (type u8 ,idx ,vreg))
         ,@body)))

(defun rec-choose-vhot ()
  "assign extra vector alias registers and vector scratch left free by this block's scratch peak to the hottest
   128-bit guest GPRs and non-banned state slots (touched >= 2 times), then any remaining free aliases to hot
   128-bit constants (used >= 2 times, never evicting guest registers or state slots)"
  (dotimes (k *rec-valias-n*)
    (let ((g (aref *rec-valias-gpr* k)))
      (declare (type u8 g))
      (when (< g 128)
        (setf (aref *rec-valias* g) +no-reg+))))
  (dotimes (s *rec-vslot-n*)
    (setf (aref *rec-vslot-reg* s) +no-reg+))
  (dotimes (c *rec-vconst-n*)
    (setf (aref *rec-vconst-reg* c) +no-reg+))
  (setq *rec-valias-n* 0 *rec-valias-slots* 0 *rec-valias-mask* 0 *rec-vdirty* 0)
  (when (or (= *rec-gpr-bytes* 16) (> *rec-vslot-n* 0) (> *rec-vconst-n* 0))
    (let* ((savail (if (< *rec-vtemps-max* +rec-nvscratch+) (- +rec-nvscratch+ *rec-vtemps-max*) 0))
           (avail (min 32 (+ +rec-nvalias-extra+ savail)))
           (ng (if (= *rec-gpr-bytes* 16) (min *rec-vgprs* 128) 0))
           (ns *rec-vslot-n*)
           (nc *rec-vconst-n*))
      (declare (type u8 savail avail ng ns nc))
      (dotimes (k avail)
        (let ((best 255) (best-slot 0) (most 1))
          (declare (type u8 best best-slot most))
          (dotimes (g ng)
            (when (and (> (aref *rec-vuses* g) most) (= (aref *rec-valias* g) +no-reg+))
              (setq best g best-slot 0 most (aref *rec-vuses* g))))
          (dotimes (s ns)
            (when (and (= (aref *rec-vslot-ban* s) 0)
                       (not (rec-vban-p (aref *rec-vslot-off* s)))
                       (> (aref *rec-vslot-uses* s) most)
                       (= (aref *rec-vslot-reg* s) +no-reg+))
              (setq best s best-slot 1 most (aref *rec-vslot-uses* s))))
          ;; only allocate remaining unused aliases to repeated 128-bit constants after all hot regs/slots
          (when (= best 255)
            (dotimes (c nc)
              (when (and (> (aref *rec-vconst-uses* c) most) (= (aref *rec-vconst-reg* c) +no-reg+))
                (setq best c best-slot 2 most (aref *rec-vconst-uses* c)))))
          (when (/= best 255)
            (with-rec-vec-alias-pick (extra idx vreg) k savail
              (let ((slot *rec-valias-n*))
                (declare (type u8 slot))
                (cond
                  ((= best-slot 0)
                   (setf (aref *rec-valias* best) vreg
                         (aref *rec-valias-slot* best) slot
                         (aref *rec-valias-gpr* slot) best
                         (aref *rec-valias-off* slot) (rec-gpr-off best)
                         (aref *rec-valias-first* slot) (aref *rec-vfirst* best)
                         (aref *rec-valias-width* slot) 128))
                  ((= best-slot 1)
                   (setf (aref *rec-vslot-reg* best) vreg
                         (aref *rec-vslot-slot* best) slot
                         (aref *rec-valias-gpr* slot) (+ 128 best)
                         (aref *rec-valias-off* slot) (aref *rec-vslot-off* best)
                         (aref *rec-valias-first* slot) (aref *rec-vslot-first* best)
                         (aref *rec-valias-width* slot) (aref *rec-vslot-width* best)))
                  (t
                   (setf (aref *rec-vconst-reg* best) vreg
                         (aref *rec-valias-gpr* slot) 255
                         (aref *rec-valias-off* slot) best
                         (aref *rec-valias-first* slot) 1
                         (aref *rec-valias-width* slot) 0)))
                (setf (aref *rec-valias-xmm* slot) vreg)
                (unless extra
                  (setq *rec-valias-slots* (logior *rec-valias-slots* (ash 1 idx))))
                (setq *rec-valias-mask* (logior *rec-valias-mask* (ash 1 vreg))
                      *rec-valias-n* (+ slot 1)))))))))
  nil)

(defmacro define-rec-vctx-word0-defaults ()
  (unless (fboundp 'rec-vctx-load-word0)
    '(progn
       (defun rec-vctx-load-word0 (r off width)
         (declare (type u8 r width) (type u32 off) (ignore width))
         (rec-vctx-load r off))
       (defun rec-vctx-store-word0 (r off width)
         (declare (type u8 r width) (type u32 off) (ignore width))
         (rec-vctx-store r off)))))

(define-rec-vctx-word0-defaults)

(defun rec-vflush-dirty ()
  "store dirty vector aliases back to the guest state (skipping read-only constant aliases with width 0)"
  (dotimes (k *rec-valias-n*)
    (when (logbitp k *rec-vdirty*)
      (let ((w (aref *rec-valias-width* k)))
        (declare (type u8 w))
        (cond ((= w 0) nil)
              ((= w 128) (rec-vctx-store (aref *rec-valias-xmm* k) (aref *rec-valias-off* k)))
              (t (rec-vctx-store-word0 (aref *rec-valias-xmm* k) (aref *rec-valias-off* k) w))))))
  (setq *rec-vdirty* 0)
  nil)

(defun rec-vflush-dirty-mask (vdmask)
  "store only the dirty vector aliases whose bits are set in VDMASK and clear those bits"
  (declare (type u32 vdmask))
  (dotimes (k *rec-valias-n*)
    (when (logbitp k vdmask)
      (let ((w (aref *rec-valias-width* k)))
        (declare (type u8 w))
        (cond ((= w 0) nil)
              ((= w 128) (rec-vctx-store (aref *rec-valias-xmm* k) (aref *rec-valias-off* k)))
              (t (rec-vctx-store-word0 (aref *rec-valias-xmm* k) (aref *rec-valias-off* k) w))))))
  (setq *rec-vdirty* (logand *rec-vdirty* (lognot vdmask)))
  nil)

(defun rec-vtemp-p (r)
  "is vector register R a temporary (not a vector alias of this block)?"
  (declare (type u8 r))
  (and (< r 32) (not (logbitp r *rec-valias-mask*))))

(defun rec-vec-want (g)
  "where a 128-bit result for guest GPR G is best computed: its vector alias, or +no-reg+"
  (declare (type u8 g))
  (if (< g 128) (aref *rec-valias* g) +no-reg+))

(defun rec-vtemp ()
  "a vector temporary for the current guest instruction: the first free one
   (gen.lisp's variant-fits-p keeps an instruction within them)"
  (let ((i 0))
    (declare (type u8 i))
    (loop (when (or (logbitp i *rec-vfree*) (>= i +rec-nvscratch+)) (return)) (setq i (+ i 1)))
    (when (>= i +rec-nvscratch+) (rec-scratch-exhausted 1) (setq i 0))
    (setq *rec-vfree* (logand *rec-vfree* (lognot (ash 1 i))))
    (when (>= i *rec-nvtemp*) (setq *rec-nvtemp* (+ i 1)))
    (aref *rec-vscratch* i)))

(defun rec-vtemp-free (r keep)
  "release vector temporary R unless it is KEEP, pinned, or a block alias"
  (declare (type u8 r keep))
  (when (and (/= r keep) (not (rec-vpinned-p r)) (rec-vtemp-p r))
    (dotimes (i +rec-nvscratch+)
      (when (and (= (aref *rec-vscratch* i) r) (not (logbitp i *rec-valias-slots*)))
        (setq *rec-vfree* (logior *rec-vfree* (ash 1 i))))))
  nil)

(defun rec-vpin (r)
  "as REC-PIN for a vector register"
  (declare (type u8 r))
  (when (< r 32) (setq *rec-vpinned* (logior *rec-vpinned* (ash 1 r))))
  nil)

(defun rec-vunpin (r)
  "as REC-UNPIN for a vector register"
  (declare (type u8 r))
  (when (< r 32) (setq *rec-vpinned* (logand *rec-vpinned* (lognot (ash 1 r)))))
  nil)

(defun rec-vpinned-p (r)
  (declare (type u8 r))
  (and (< r 32) (logbitp r *rec-vpinned*)))

(defun rec-vstate-in (off)
  "a vector temporary loaded with the 128 bits of the state at OFF"
  (declare (type u32 off))
  (let ((r (rec-vtemp)))
    (rec-vctx-load r off)
    r))

(defun rec-vstate-out (off r)
  "store 128-bit vector register R to state at OFF"
  (declare (type u32 off) (type u8 r))
  (rec-vctx-store r off)
  nil)

(defun rec-vslot-want (off)
  "preferred vector destination for 128-bit state slot OFF: its alias, or +no-reg+"
  (declare (type u32 off))
  (let ((s (rec-vslot-find off)))
    (declare (type u8 s))
    (if (< s +rec-vslot-max+) (aref *rec-vslot-reg* s) +no-reg+)))

(defun rec-vslot-in (off)
  "a vector register holding 128-bit state slot OFF: its alias, or a temporary loaded from state"
  (declare (type u32 off))
  (let ((s (rec-vslot-find off)))
    (declare (type u8 s))
    (if (and (< s +rec-vslot-max+) (/= (aref *rec-vslot-reg* s) +no-reg+))
        (aref *rec-vslot-reg* s)
        (rec-vstate-in off))))

(defun rec-vslot-out (off r)
  "128-bit state slot OFF = vector register R (in-register if aliased, else store to state)"
  (declare (type u32 off) (type u8 r))
  (let ((s (rec-vslot-find off)))
    (declare (type u8 s))
    (if (and (< s +rec-vslot-max+) (/= (aref *rec-vslot-reg* s) +no-reg+))
        (progn (rec-vmov (aref *rec-vslot-reg* s) r)
               (setq *rec-vdirty* (logior *rec-vdirty* (ash 1 (aref *rec-vslot-slot* s)))))
        (rec-vstate-out off r)))
  nil)

(defun rec-vslot-word0-in (off width)
  "a vector register holding narrow WIDTH-bit state slot OFF in word 0 (bits 96..127, other words 0):
   its block alias if assigned, else a vector temporary loaded from state"
  (declare (type u32 off) (type u8 width))
  (let ((s (rec-vslot-find off)))
    (declare (type u8 s))
    (if (and (< s +rec-vslot-max+) (/= (aref *rec-vslot-reg* s) +no-reg+))
        (aref *rec-vslot-reg* s)
        (let ((r (rec-vtemp)))
          (rec-vctx-load-word0 r off width)
          r))))

(defun rec-vslot-word0-out (off width r)
  "narrow WIDTH-bit state slot OFF = word 0 of vector register R (in-register if aliased, else store to state)"
  (declare (type u32 off) (type u8 width r))
  (let ((s (rec-vslot-find off)))
    (declare (type u8 s))
    (if (and (< s +rec-vslot-max+) (/= (aref *rec-vslot-reg* s) +no-reg+))
        (progn (rec-vmov (aref *rec-vslot-reg* s) r)
               (setq *rec-vdirty* (logior *rec-vdirty* (ash 1 (aref *rec-vslot-slot* s)))))
        (rec-vctx-store-word0 r off width)))
  nil)

(defun rec-vec-in (g)
  "a vector register holding 128-bit guest GPR G: its alias, or a temporary loaded from state"
  (declare (type u8 g))
  (let ((a (if (< g 128) (aref *rec-valias* g) +no-reg+)))
    (declare (type u8 a))
    (if (/= a +no-reg+) a (rec-vstate-in (rec-gpr-off g)))))

(defun rec-vec-out (g r)
  "128-bit guest GPR G = vector register R"
  (declare (type u8 g r))
  (let ((a (if (< g 128) (aref *rec-valias* g) +no-reg+)))
    (declare (type u8 a))
    (if (/= a +no-reg+)
        (progn (rec-vmov a r)
               (setq *rec-vdirty* (logior *rec-vdirty* (ash 1 (aref *rec-valias-slot* g)))))
        (rec-vstate-out (rec-gpr-off g) r)))
  nil)

(defun rec-vdest (want rwin o1 o2)
  "the vector register a form writes its result to, as REC-DEST: WANT preferred when it does not clobber
   another input, else RWIN when it is a free temporary, else a fresh temporary"
  (declare (type u8 want rwin o1 o2))
  (let ((r (cond ((and (/= want +no-reg+)
                       (or (= rwin +no-reg+) (= rwin want) (and (/= o1 want) (/= o2 want))))
                  want)
                 ((and (/= rwin +no-reg+) (rec-vtemp-p rwin) (not (rec-vpinned-p rwin)) (/= rwin o1) (/= rwin o2)) rwin)
                 (t (rec-vtemp)))))
    (when (/= rwin +no-reg+) (rec-vmov r rwin))
    r))

;;; ---- 128-bit literal pool ----------------------------------------------------------------------------

(defun rec-pool-full ()
  "say that the block's pool is full, with its counts, and stop the run (an
   index past the pool's end: lowered code has no other error)"
  (host-write-string "rec: the block's constant pool is full: ")
  (host-write-udec *rec-npool*) (host-write-string " values of ")
  (host-write-udec +rec-pool-max+) (host-write-string " and ")
  (host-write-udec *rec-nfix*) (host-write-string " reads of ")
  (host-write-udec +rec-pool-loads+) (host-write-string "; an instruction may add ")
  (host-write-udec +rec-pool-insn+) (host-write-string " and ")
  (host-write-udec +rec-pool-insn-loads+)
  (host-newline)
  (setf (aref *rec-pool* (+ (* 2 +rec-pool-max+) *rec-npool*)) 0)
  nil)

(defun rec-pool-fix (k imm-bytes)
  "record a pool fixup located IMM-BYTES before the end of the 4-byte field just emitted at *REC-POS*,
   pointing to entry K of the block's pool, patched by REC-POOL-FLUSH"
  (declare (type u32 k) (type u8 imm-bytes))
  (setf (aref *rec-pool-fix* (* 2 *rec-nfix*)) (- *rec-pos* (+ 4 imm-bytes))
        (aref *rec-pool-fix* (+ (* 2 *rec-nfix*) 1)) (logior k (ash (the u32 imm-bytes) 16)))
  (setq *rec-nfix* (+ *rec-nfix* 1))
  nil)

(defun rec-pool-entry-p (k hi lo)
  "is entry K of the block's pool, one it has, the 128-bit constant HI:LO?"
  (declare (type u32 k) (type u64 hi lo))
  (and (< k *rec-npool*) (= (aref *rec-pool* (* 2 k)) lo) (= (aref *rec-pool* (+ (* 2 k) 1)) hi)))

(defun rec-pool-add (hi lo)
  "the 128-bit constant HI:LO as the pool's next entry"
  (declare (type u64 hi lo))
  (when (or (>= *rec-npool* +rec-pool-max+) (>= *rec-nfix* +rec-pool-loads+)) (rec-pool-full))
  (setf (aref *rec-pool* (* 2 *rec-npool*)) lo
        (aref *rec-pool* (+ (* 2 *rec-npool*) 1)) hi)
  (setq *rec-npool* (+ *rec-npool* 1))
  nil)

(defun rec-pool-read (hi lo imm-bytes)
  "a pool fixup (REC-POOL-FIX) of the 128-bit constant HI:LO, one entry for each value"
  (declare (type u64 hi lo) (type u8 imm-bytes))
  (let ((k 0))
    (declare (type u32 k))
    (loop (when (or (>= k *rec-npool*) (rec-pool-entry-p k hi lo)) (return)) (setq k (+ k 1)))
    (when (>= *rec-nfix* +rec-pool-loads+) (rec-pool-full))
    (when (= k *rec-npool*) (rec-pool-add hi lo))
    (rec-pool-fix k imm-bytes)))

(defun rec-pool-read-twice (hi lo imm-bytes)
  "a pool fixup of 256 bits whose halves are both the constant HI:LO: two entries one after the other"
  (declare (type u64 hi lo) (type u8 imm-bytes))
  (let ((k 0))
    (declare (type u32 k))
    (loop
      (when (or (>= k *rec-npool*) (and (rec-pool-entry-p k hi lo) (rec-pool-entry-p (+ k 1) hi lo))) (return))
      (setq k (+ k 1)))
    (when (>= *rec-nfix* +rec-pool-loads+) (rec-pool-full))
    (when (= k *rec-npool*)
      ;; the last entry may be the value already
      (if (and (> k 0) (rec-pool-entry-p (- k 1) hi lo)) (setq k (- k 1)) (rec-pool-add hi lo))
      (rec-pool-add hi lo))
    (rec-pool-fix k imm-bytes)))

(defmacro rec-pool-write-entry (base k)
  "write 128-bit pool constant K at byte offset BASE + 16*K in host byte order"
  (if (host-layer (rec-host-key) :big-endian)
      `(let ((hi (aref *rec-pool* (+ (* 2 ,k) 1)))
             (lo (aref *rec-pool* (* 2 ,k)))
             (dst (+ ,base (* 16 ,k))))
         (declare (type u64 hi lo) (type u32 dst))
         (dotimes (b 8)
           (setf (aref *rec-code* (+ dst b))       (ldb (byte 8 (* 8 (- 7 b))) hi)
                 (aref *rec-code* (+ dst 8 b))     (ldb (byte 8 (* 8 (- 7 b))) lo))))
      `(let ((lo (aref *rec-pool* (* 2 ,k)))
             (hi (aref *rec-pool* (+ (* 2 ,k) 1)))
             (dst (+ ,base (* 16 ,k))))
         (declare (type u64 lo hi) (type u32 dst))
         (dotimes (b 8)
           (setf (aref *rec-code* (+ dst b))       (ldb (byte 8 (* 8 b)) lo)
                 (aref *rec-code* (+ dst 8 b))     (ldb (byte 8 (* 8 b)) hi))))))

(defun rec-pool-flush ()
  "append the block's 16-byte-aligned 128-bit literal pool after its exit and patch every recorded load"
  (when (> *rec-nfix* 0)
    (rec-pool-pad)
    (let ((base *rec-pos*))
      (declare (type u32 base))
      (dotimes (k *rec-npool*)
        (rec-pool-write-entry base k))
      (setq *rec-pos* (+ base (* 16 *rec-npool*)))
      (dotimes (f *rec-nfix*)
        (let* ((at (aref *rec-pool-fix* (* 2 f)))
               (meta (aref *rec-pool-fix* (+ (* 2 f) 1)))
               (k (logand meta #xFFFF))
               (ib (ash meta -16))
               (target (+ base (* 16 k))))
          (declare (type u32 at meta k ib target))
          (rec-pool-patch at target ib)))))
  (setq *rec-npool* 0 *rec-nfix* 0)
  nil)

;;; ---- the spill area ----------------------------------------------------------------------------------
;;;
;;; A variant whose plans hold more values at once than the map's scratch registers, or read the pool more often
;;; than an instruction's share, keeps values in its state's spill area instead (gen.lisp, VARIANT-SPILL):
;;; 16-byte slots from *REC-SPILL-BASE*, dead at the end of the instruction. KIND is 0 for a general register's
;;; 64 bits, 1 for a vector register's 128.

(defun rec-spill-off (slot)
  "the offset in the state of spill slot SLOT"
  (declare (type u32 slot))
  (+ *rec-spill-base* (* 16 slot)))

(defun rec-spill-out (slot kind r)
  "spill slot SLOT = register R, a value of KIND"
  (declare (type u32 slot) (type u8 kind r))
  (if (= kind 1)
      (rec-vstate-out (rec-spill-off slot) r)
      (rec-spill-gpr-store r (rec-spill-off slot)))
  nil)

(defun rec-spill-in (slot kind)
  "a temporary loaded with spill slot SLOT, a value of KIND"
  (declare (type u32 slot) (type u8 kind))
  (if (= kind 1)
      (rec-vstate-in (rec-spill-off slot))
      (let ((r (rec-temp)))
        (declare (type u8 r))
        (rec-spill-gpr-load r (rec-spill-off slot))
        r)))

;;; ---- host-specific helpers and literal-pool loads ----------------------------------------------------

(defmacro define-rec-vec-host-extras ()
  `(progn ,@(rec-vec-host-extra-forms)))

(define-rec-vec-host-extras)

(defmacro define-rec-vconst-cheap-default ()
  (unless (fboundp 'rec-vconst-cheap-p)
    '(defun rec-vconst-cheap-p (hi lo)
       (declare (type u64 hi lo) (ignore hi lo))
       nil)))

(define-rec-vconst-cheap-default)

(defun rec-vconst-count (hi lo n)
  "record N pass-1 uses of 128-bit constant HI:LO for per-block constant aliasing (skipping 1-insn cheap constants)"
  (declare (type u64 hi lo) (type u8 n))
  (when (and (= *rec-counting* 1) (> n 0) (not (rec-vconst-cheap-p hi lo)))
    (let ((count *rec-vconst-n*))
      (declare (type u8 count))
      (dotimes (i count)
        (when (and (= (aref *rec-vconst-hi* i) hi) (= (aref *rec-vconst-lo* i) lo))
          (let ((u (aref *rec-vconst-uses* i)))
            (declare (type u8 u))
            (setf (aref *rec-vconst-uses* i) (if (> n (- 255 u)) 255 (+ u n))))
          (return-from rec-vconst-count nil)))
      (when (< count +rec-vconst-max+)
        (setf (aref *rec-vconst-hi* count) hi
              (aref *rec-vconst-lo* count) lo
              (aref *rec-vconst-uses* count) n
              (aref *rec-vconst-reg* count) +no-reg+
              *rec-vconst-n* (+ count 1)))))
  nil)

(defun rec-vload-hot ()
  "load active vector aliases (guest state and read-only constant aliases) after a call/fallback"
  (dotimes (k *rec-valias-n*)
    (let ((w (aref *rec-valias-width* k)))
      (declare (type u8 w))
      (cond ((= w 0)
             (let ((ci (aref *rec-valias-off* k)))
               (declare (type u32 ci))
               (rec-vconst-emit (aref *rec-valias-xmm* k) (aref *rec-vconst-hi* ci) (aref *rec-vconst-lo* ci))))
            ((= w 128) (rec-vctx-load (aref *rec-valias-xmm* k) (aref *rec-valias-off* k)))
            (t (rec-vctx-load-word0 (aref *rec-valias-xmm* k) (aref *rec-valias-off* k) w)))))
  (setq *rec-vdirty* 0)
  nil)

(defun rec-vload-entry ()
  "load active vector aliases at block entry, skipping guest slots unconditionally written before any read"
  (dotimes (k *rec-valias-n*)
    (unless (= (aref *rec-valias-first* k) 2)
      (let ((w (aref *rec-valias-width* k)))
        (declare (type u8 w))
        (cond ((= w 0)
               (let ((ci (aref *rec-valias-off* k)))
                 (declare (type u32 ci))
                 (rec-vconst-emit (aref *rec-valias-xmm* k) (aref *rec-vconst-hi* ci) (aref *rec-vconst-lo* ci))))
              ((= w 128) (rec-vctx-load (aref *rec-valias-xmm* k) (aref *rec-valias-off* k)))
              (t (rec-vctx-load-word0 (aref *rec-valias-xmm* k) (aref *rec-valias-off* k) w))))))
  (setq *rec-vdirty* 0)
  nil)

(defun rec-vconst-in (hi lo)
  "a vector register holding the 128-bit constant HI:LO: its block alias (0 instructions), or a temp from the pool"
  (declare (type u64 hi lo))
  (let ((n *rec-vconst-n*))
    (declare (type u8 n))
    (dotimes (i n)
      (when (and (= (aref *rec-vconst-hi* i) hi) (= (aref *rec-vconst-lo* i) lo))
        (let ((a (aref *rec-vconst-reg* i)))
          (declare (type u8 a))
          (when (/= a +no-reg+)
            (return-from rec-vconst-in a))))))
  (let ((r (rec-vtemp)))
    (rec-vconst-emit r hi lo)
    r))

(defun rec-spill-const (slot hi lo)
  "spill slot SLOT = the 128-bit constant HI:LO, read once from the block's pool through a vector temporary"
  (declare (type u32 slot) (type u64 hi lo))
  (let ((r (rec-vconst-in hi lo)))
    (declare (type u8 r))
    (rec-vstate-out (rec-spill-off slot) r)
    (rec-vtemp-free r +no-reg+))
  nil)
