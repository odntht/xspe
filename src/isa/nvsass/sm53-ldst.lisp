;;;; ldst.lisp - SM53 loads and stores: global, shared, local and constant memory, written by hand from the stubs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; ScarletNX's Sail (sm53_memory.sail) describes its translator's buffers
;;;; (global buffer slots, the shared and local arrays), not the address the
;;;; hardware forms, so these bodies are written from the encoding and the
;;;; Sail's comments. The size at 48-50 (size): 0 u8, 1 s8, 2 u16, 3 s16,
;;;; 4 32 bits, 5 64 bits (Rd, Rd + 1), 6 and 7 128 bits (Rd .. Rd + 3). A
;;;; byte or halfword is the part of its word that the address picks.
;;;; Atomics (ATOM, ATOMS, RED and their CAS forms) are not written yet.

(in-package :isa.nvsass)

;; the words of a size
(defmacro size-words (size) `(case ,size (5 2) ((6 7) 4) (t 1)))

;; a byte (size 0, 1) or halfword (2, 3) of word at the byte address a, zero
;; or sign extended (Sail SubwordExtract, SubwordOffset)
(defmacro subword-get (word a size)
  `(let* ((w ,word)
          (a32 (wrap 32 ,a))
          (b16 (bit-at ,size 1))
          (sgn (bit-at ,size 0))
          (sh (ash (logand a32 (- 3 b16)) 3))
          (mask (+ #xFF (* #xFF00 b16)))
          (uval (logand (ash w (- sh)) mask))
          (sb (* sgn (ash #x80 (ash b16 3)))))
     (declare (type (unsigned-byte 32) w a32 b16 sgn sh mask uval sb))
     (wrap 32 (- (logxor uval sb) sb))))

;; word with the byte or halfword at the byte address a made v's low bits
(defmacro subword-put (word a size v)
  `(let* ((w ,word)
          (b16 (bit-at ,size 1))
          (sh (ash (logand (wrap 32 ,a) (- 3 b16)) 3))
          (mask (ash (+ #xFF (* #xFF00 b16)) sh)))
     (declare (type (unsigned-byte 32) w b16 sh mask))
     (logior (logand w (lognot mask)) (logand (ash ,v sh) mask))))

;;; ---- LDG, STG: global memory ([sm53_memory.sail] execute_LDG) ---------------
;; the address is Ra plus the signed 24-bit offset; e (.E, bit 45, which the
;; Sail does not read and emit_memory.c does) makes Ra a pair, Ra + 1 the
;; high word; MEM takes it at 64 bits, and the core's memory the low 32
;; (state.lisp)
(defmacro reg+ (r k) `(if (= ,k 0) ,r (if (= ,r 255) 255 (min 255 (+ ,r ,k)))))
(defmacro next-reg (r) `(reg+ ,r 1))

(defmacro ldg-address ()
  `(+ (logior (reg gpr ra) (if (= e 1) (ash (reg gpr (next-reg ra)) 32) 0)) (sext 24 offset)))

;; the low bits of an address that an access of SIZE must have clear: 0 for a
;; byte, 1 for a halfword, 3, 7 and 15 for 32, 64 and 128 bits
(defmacro size-align-mask (size) `(case ,size ((0 1) 0) ((2 3) 1) (5 7) ((6 7) 15) (t 3)))

;; BODY where the global address EA suits SIZE. The hardware faults on a
;; misaligned global access (Maty's answer 6 to PR 9b): the lle build, which
;; models the hardware (the switch devices), raises :misaligned there; the
;; mle and hle builds read the bytes at EA as they are
(defmacro global-aligned ((ea size) &body body)
  (if (build-has :devices)
      `(if (= (logand ,ea (size-align-mask ,size)) 0) (progn ,@body) (raise :misaligned))
      `(progn ,@body)))

(defsm53 ldg (:doc "LDG")
  (let ((ea (ldg-address)))
    (global-aligned (ea size)
      (if (< size 4)
          (set-reg gpr rd (subword-get (mem 32 (logand ea (lognot 3))) (+ (reg gpr ra) (sext 24 offset)) size))
          ;; UNVERIFIED: derived from ScarletNX sm53_memory.sail (word-aligned base for size >= 4)
          (let ((base (logand ea (lognot 3))))
            (dotimes (k (size-words size))
              (set-reg gpr (reg+ rd k) (mem 32 (+ base (* k 4))))))))))

(defsm53 stg (:doc "STG")
  (let ((ea (ldg-address)))
    (case size
      ((0 1) (set-mem 8 ea (wrap 8 (reg gpr rd))))
      ((2 3) (set-mem 16 ea (wrap 16 (reg gpr rd))))
      ;; UNVERIFIED: derived from ScarletNX sm53_memory.sail (word-aligned base for size >= 4)
      (t (let ((base (logand ea (lognot 3))))
           (dotimes (k (size-words size))
             (set-mem 32 (+ base (* k 4)) (reg gpr (reg+ rd k)))))))))

;;; ---- LDS, STS: shared memory ([sm53_memory.sail] execute_LDS) ---------------
;; Ra plus the signed 24-bit offset (RZ: the offset alone, as RZ reads 0),
;; in words of the block's shared memory
(defmacro shared-address () `(wrap 32 (+ (reg gpr ra) (sext 24 offset))))

(defsm53 lds (:doc "LDS")
  (let ((a (shared-address)))
    (if (< size 4)
        (set-reg gpr rd (subword-get (shared-word (ash a -2)) a size))
        (dotimes (k (size-words size))
          (set-reg gpr (reg+ rd k) (shared-word (+ (ash a -2) k)))))))

(defsm53 sts (:doc "STS")
  (let ((a (shared-address)))
    (if (< size 4)
        (setf (shared-word (ash a -2)) (subword-put (shared-word (ash a -2)) a size (reg gpr rd)))
        (dotimes (k (size-words size))
          (setf (shared-word (+ (ash a -2) k)) (reg gpr (reg+ rd k)))))))

;;; ---- LDL, STL: the lane's local memory ([sm53_memory.sail] execute_LDL) -----
(defmacro stl-words (n base)
  `(progn ,@(loop for k below n collect `(smem-write sm53-local 14 32 (wrap 32 (+ ,base ,(* k 4))) (reg gpr (reg+ rd ,k)) :le))))

(defsm53 ldl (:doc "LDL")
  (let ((a (shared-address)))
    (if (< size 4)
        (set-reg gpr rd (subword-get (smem-read sm53-local 14 32 (logand a (lognot 3)) :le) a size))
        (let ((base (logand a (lognot 3))))
          (dotimes (k (size-words size))
            (set-reg gpr (reg+ rd k) (smem-read sm53-local 14 32 (wrap 32 (+ base (* k 4))) :le)))))))

(defsm53 stl (:doc "STL")
  (let ((a (shared-address)))
    (cond
      ((< size 2) (smem-write sm53-local 14 8 a (wrap 8 (reg gpr rd)) :le))
      ((< size 4) (smem-write sm53-local 14 16 a (wrap 16 (reg gpr rd)) :le))
      ((= size 4) (smem-write sm53-local 14 32 (wrap 32 (logand a #xFFFFFFFC)) (reg gpr rd) :le))
      ((= size 5) (let ((base (logand a (lognot 3)))) (stl-words 2 base)))
      (t (let ((base (logand a (lognot 3)))) (stl-words 4 base))))))

;;; ---- LDC: constant memory ([sm53_memory.sail] execute_LDC) ------------------
;; the word of c[bank] at Ra plus the signed 16-bit offset; with dyn (bit
;; 44) Ra's high half is added to the bank and its low half is the address;
;; a byte or halfword of it, or a pair (size 5)
;; HYPOTHESIS: a bank past 31 wraps to 5 bits; the Sail leaves it to the
;; translator's CbufReadBank.
(defsm53 ldc (:doc "LDC")
  (let* ((r (reg gpr ra))
         (b (if (= dyn 1) (wrap 5 (+ bank (ash r -16))) bank))
         (a (wrap 32 (+ (if (= dyn 1) (logand r #xFFFF) r) (sext 16 offset))))
         (word (cbuf b a)))
    (if (< size 4)
        (set-reg gpr rd (subword-get word a size))
        (set-reg gpr rd word))
    (when (= size 5)
      (set-reg gpr (next-reg rd) (cbuf b (wrap 32 (+ a 4)))))))

;;; ---- CCTL, CCTLL ([SCARLETNX] sm53_flow.sail execute_HINT) -----------------
;; Cache control hints have no shader-visible effect ([SCARLETNX] forms.c)
(defsm53 cctl (:doc "CCTL: cache control hint") nil)
(defsm53 cctll (:doc "CCTLL: cache control line hint") nil)

;;; ---- AL2P ([SCARLETNX] sm53_io.sail execute_AL2P) --------------------------
;; Attribute byte address: Ra + zero-extended 11-bit offset. The range predicate
;; pred-d (44-46) is not described when written ([SCARLETNX] forms.c)
(defsm53 al2p (:doc "AL2P: attribute address")
  (if (/= pred-d 7)
      (raise :not-described)
      (set-reg gpr rd (wrap 32 (+ (reg gpr ra) f20w11)))))

;;; ---- shared and global atomics ([SCARLETNX] sm53_memory.sail) --------------

;; atomic INC (decrement 0) and DEC (decrement 1) wrap step ([SCARLETNX]
;; emit_memory.c shader_wrap_step)
(defmacro atomic-wrap-step (old v decrement)
  `(if (= ,decrement 0)
       (if (< ,old ,v) (wrap 32 (+ ,old 1)) 0)
       (if (or (= ,old 0) (> ,old ,v)) ,v (wrap 32 (- ,old 1)))))

;; 32-bit shared atomic word index: Ra + sign-extended 22-bit word offset * 4
(defmacro shared-atomic-word-index ()
  `(ash (wrap 32 (+ (reg gpr ra) (wrap 32 (ash (sext 22 offset) 2)))) -2))

;; 64-bit effective global atomic address: Ra (or pair Ra, Ra+1 when .E = 1)
;; plus sign-extended 20-bit byte offset ([SCARLETNX] emit_memory.c)
(defmacro atom-address ()
  `(wrap 64 (+ (logior (reg gpr ra)
                       (if (= e 1) (ash (reg gpr (next-reg ra)) 32) 0))
               (sext 20 offset))))

;; 64-bit register pair indexing helper (next-reg / reg+) is defined above.

;; integer atomic RMW operation OP (0 ADD, 1 MIN, 2 MAX, 3 INC, 4 DEC, 5 AND,
;; 6 OR, 7 XOR, 8 EXCH) for SIZE (0 unsigned, 1 signed) on 32-bit word OLD and V
(defun atomic-int-step (op size old v)
  (declare (type (unsigned-byte 8) op size) (type (unsigned-byte 32) old v))
  (case op
    (0 (rmw-op :add 32 old v))
    (1 (if (= size 1) (rmw-op :smin 32 old v) (rmw-op :umin 32 old v)))
    (2 (if (= size 1) (rmw-op :smax 32 old v) (rmw-op :umax 32 old v)))
    (3 (atomic-wrap-step old v 0))
    (4 (atomic-wrap-step old v 1))
    (5 (rmw-op :and 32 old v))
    (6 (rmw-op :or 32 old v))
    (7 (rmw-op :xor 32 old v))
    (8 v)
    (t old)))

;; ATOMS: shared memory atomic; size 0 U32, 1 S32, 2 U64 (EXCH only, op 8).
;; HYPOTHESIS: single-lane sequential access on *sm53-shared*
(defsm53 atoms (:doc "ATOMS: atomic operation on shared memory")
  (cond ((and (= size 2) (= f52w4 8))
         (let* ((idx (shared-atomic-word-index))
                (next-idx (wrap 32 (+ idx 1)))
                (old-lo (shared-word idx))
                (old-hi (shared-word next-idx))
                (new-lo (reg gpr rb))
                (new-hi (reg gpr (next-reg rb))))
           (setf (shared-word idx) new-lo
                 (shared-word next-idx) new-hi)
           (set-reg gpr rd old-lo)
           (set-reg gpr (next-reg rd) old-hi)))
        ((or (> size 1) (> f52w4 8)) (raise :not-described))
        (t
         (let* ((idx (shared-atomic-word-index))
                (old (shared-word idx))
                (new (atomic-int-step f52w4 size old (reg gpr rb))))
           (setf (shared-word idx) new)
           (set-reg gpr rd old)))))

;; ATOM.CAS: 32-bit global compare-and-swap (cmp in Rb, new in Rb + 1);
;; 64-bit (size = 1) and unpacked layouts (layout /= 0) are not described
;; ([SCARLETNX] forms.c). HYPOTHESIS: single-lane sequential rmw-mem
(defsm53 atom-cas (:doc "ATOM.CAS: global atomic compare-and-swap")
  (if (or (/= size 0) (/= layout 0))
      (raise :not-described)
      (let ((ea (atom-address))
            (cmp (reg gpr rb))
            (val (reg gpr (next-reg rb))))
        (global-aligned (ea 4)
          (set-reg gpr rd (rmw-mem 32 ea :cas val :cmp cmp :atomic nil))))))

;; ATOMS.CAS: 32-bit shared compare-and-swap (op = 4, size = 0; cmp in Rb,
;; new in Rb + 1) ([SCARLETNX] forms.c). HYPOTHESIS: single-lane sequential
(defsm53 atoms-cas (:doc "ATOMS.CAS: shared atomic compare-and-swap")
  (if (or (/= op 4) (/= size 0))
      (raise :not-described)
      (let* ((idx (shared-atomic-word-index))
             (old (shared-word idx))
             (cmp (reg gpr rb))
             (val (reg gpr (next-reg rb))))
        (when (= old cmp) (setf (shared-word idx) val))
        (set-reg gpr rd old))))

;; RED and ATOM: 32-bit global reduction/atomic; size 0 U32, 1 S32, 3 F32
;; (ADD or EXCH only; HYPOTHESIS: IEEE F32 add with :rne as SPIR-V OpFAdd,
;; no FTZ); op 10 on ATOM is SAFEADD (treated as ADD). Other sizes/ops raise
;; :not-described ([SCARLETNX] forms.c). HYPOTHESIS: single-lane sequential
(defmacro global-atomic-body (op-form size-form val-form write-old-p)
  `(let ((op-v ,op-form)
         (sz ,size-form))
     (when (= op-v 10) (setq op-v 0))
     (if (or (and (/= sz 0) (/= sz 1) (/= sz 3))
             (if (= sz 3) (and (/= op-v 0) (/= op-v 8)) (> op-v 8)))
         (raise :not-described)
         (let ((ea (atom-address))
               (v ,val-form))
           (global-aligned (ea 4)
             (let* ((old (mem 32 ea))
                    (new (if (= sz 3)
                             (if (= op-v 0)
                                 (let ((sum (fadd :f32 :rne old v)))
                                   (if (fnan-p :f32 sum) #x7FFFFFFF sum))
                                 v)
                             (atomic-int-step op-v sz old v))))
               (set-mem 32 ea new)
               ,@(when write-old-p `((set-reg gpr rd old)))))))))

(defsm53 red (:doc "RED: global atomic reduction")
  (global-atomic-body f23w3 f20w3 (reg gpr rd) nil))

(defsm53 atom (:doc "ATOM: global atomic operation")
  (global-atomic-body f52w4 f49w3 (reg gpr rb) t))
