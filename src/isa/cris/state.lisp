;;;; state.lisp - Axis CRIS v10 / v32 architected state, flags, special registers and helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Axis CRIS architecture [CRISV32PRM] [BINUTILS]:
;;;; - 16 32-bit GPRs r0..r15 (r14 = sp; r15 = PC on v10, ACR on v32).
;;;; - 16 special registers p0..p15 (p0=bz, p1=vr, p4=wz, p7=mof, p8=dz, p11=srp;
;;;;   v10: p5=ccr, p9=ibr, p10=irp, p12=bar, p13=dccr, p14=brp, p15=usp;
;;;;   v32: p2=pid, p3=srs, p5=exs, p6=eda, p9=ebp, p10=erp, p12=nrp, p13=ccs, p14=usp, p15=spc).
;;;; - 16 32-bit support registers s0..s15 (v32).
;;;; - Condition-code / status flags in CCS (v32) / CCR (v10):
;;;;     [0] C  [1] V  [2] Z  [3] N  [4] X  [5] I  [6] U  [7] P(SB/WF)
;;;;     [8] R  [9] S  [30] M  [31] Q  (v32 3-level 10-bit stack in bits [29:0]).
;;;; - Little-endian flat 32-bit memory; 16-bit base opcodes with inline 16/32-bit
;;;;   immediates, 1-instruction delay slots, and v10 BDAP/BIAP/DIP prefixes.

(in-package :isa.cris)

(defisa cris :width 16 :endian :little :state cris
  :doc "Axis Communications 32-bit CRIS v10 / v32 RISC architecture")

(defstruct (cris (:conc-name cris-))
  (r (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (sr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (supr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (ccs 0 :type (unsigned-byte 32))      ; CCS (v32) / CCR (v10) flags
  (ksp 0 :type (unsigned-byte 32))      ; saved kernel SP during user mode (v32)
  (pc 0 :type (unsigned-byte 32))       ; current instruction byte address
  (npc 0 :type (unsigned-byte 32))      ; next instruction byte address (after inline immediates)
  (delay-active 0 :type (unsigned-byte 8)) ; 1 when next instruction is a delay slot
  (delay-pc 0 :type (unsigned-byte 32)) ; target PC after delay slot completes
  (prefix-active 0 :type (unsigned-byte 8)) ; 1 when v10 BDAP/BIAP/DIP prefix is active
  (prefix-ea 0 :type (unsigned-byte 32)) ; v10 effective address computed by prefix
  (exc 0 :type (unsigned-byte 8))       ; pending exception/trap
  (break-vec 0 :type (unsigned-byte 8)) ; last BREAK #uimm4 vector
  (flush-count 0 :type (unsigned-byte 32))) ; cache flush counter (fidxd/fidxi/ftagd/ftagi/rbf/sbfs)

;;; pending exceptions (cris-exc)
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-break+ 2)
(defconstant +exc-halt+ 3)

(defexceptions cris :place (cris-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:break +exc-break+) (:halt +exc-halt+)))

(defregs cris
  (gpr :count 16 :width 32 :role :gpr :slot cris-r)
  (preg :count 16 :width 32 :slot cris-sr)
  (sreg :count 16 :width 32 :slot cris-supr)
  (ccs :width 32 :role :flags :codes (c v z n) :slot cris-ccs
       :fields ((c 0) (v 1) (z 2) (n 3) (x 4) (i 5) (u 6) (p 7) (r 8) (s 9) (m 30) (q 31)))
  (ksp :width 32 :slot cris-ksp))

(defcontrol cris :pc (cris-pc cpu) :npc (cris-npc cpu)
  :addr-width 32 :storage 32 :insn-bytes 2 :rel-base :current)

(defmem cris :order :le :addr-width 32)

;;; ---- flag bit helpers -----------------------------------------------------

(defconstant +cc-c+ #x0001)
(defconstant +cc-v+ #x0002)
(defconstant +cc-z+ #x0004)
(defconstant +cc-n+ #x0008)
(defconstant +cc-x+ #x0010)
(defconstant +cc-i+ #x0020)
(defconstant +cc-u+ #x0040)
(defconstant +cc-p+ #x0080)
(defconstant +cc-r+ #x0100)
(defconstant +cc-s+ #x0200)
(defconstant +cc-m+ #x40000000)
(defconstant +cc-q+ #x80000000)

(defun cris-flag (cpu bit)
  (declare (type cris cpu) (type (unsigned-byte 8) bit))
  (logand (ash (cris-ccs cpu) (- bit)) 1))

(defun cris-set-flag (cpu bit val)
  (declare (type cris cpu) (type (unsigned-byte 8) bit val))
  (let ((mask (ash 1 bit)))
    (setf (cris-ccs cpu)
          (if (/= (logand val 1) 0)
              (logior (cris-ccs cpu) mask)
              (logand (cris-ccs cpu) (wrap 32 (lognot mask))))))
  nil)

(defun cris-reset-xp (cpu)
  "Clear X flag (and v10 prefix state) at the end of a non-prefix instruction."
  (declare (type cris cpu))
  (setf (cris-ccs cpu) (logand (cris-ccs cpu) (wrap 32 (lognot +cc-x+)))
        (cris-prefix-active cpu) 0)
  nil)

(defun cris-cond-p (cpu cc)
  "Evaluate 4-bit CRIS condition code CC against CCS/CCR flags -> 1 or 0."
  (declare (type cris cpu) (type (unsigned-byte 8) cc))
  (let ((c (cris-flag cpu 0))
        (v (cris-flag cpu 1))
        (z (cris-flag cpu 2))
        (n (cris-flag cpu 3))
        (p (cris-flag cpu 7)))
    (case (logand cc #xF)
      (0  (b2i (= c 0)))                           ; cc / hs
      (1  (b2i (/= c 0)))                          ; cs / lo
      (2  (b2i (= z 0)))                           ; ne
      (3  (b2i (/= z 0)))                          ; eq
      (4  (b2i (= v 0)))                           ; vc
      (5  (b2i (/= v 0)))                          ; vs
      (6  (b2i (= n 0)))                           ; pl
      (7  (b2i (/= n 0)))                          ; mi
      (8  (b2i (or (/= c 0) (/= z 0))))            ; ls
      (9  (b2i (and (= c 0) (= z 0))))             ; hi
      (10 (b2i (= n v)))                           ; ge
      (11 (b2i (/= n v)))                          ; lt
      (12 (b2i (and (= z 0) (= n v))))             ; gt
      (13 (b2i (or (/= z 0) (/= n v))))            ; le
      (14 1)                                       ; a (always)
      (t  (b2i (/= p 0))))))                       ; wf (v10) / sb (v32)

;;; ---- GPR and special register accessors -----------------------------------

(defun cris-gpr-read (cpu idx)
  "Read GPR IDX (0..15); on v10 r15 reads current NPC."
  (declare (type cris cpu) (type (unsigned-byte 8) idx))
  (let ((i (logand idx #xF)))
    (with-isa (cris)
      (feature-case
        (:crisv10 (if (= i 15) (cris-npc cpu) (aref (cris-r cpu) i)))
        (t (aref (cris-r cpu) i))))))

(defun cris-gpr-write (cpu idx val)
  "Write 32-bit VAL to GPR IDX; on v10 writing r15 updates NPC (branch)."
  (declare (type cris cpu) (type (unsigned-byte 8) idx) (type (unsigned-byte 32) val))
  (let ((i (logand idx #xF)))
    (with-isa (cris)
      (feature-case
        (:crisv10
         (if (= i 15)
             (setf (cris-npc cpu) val (aref (cris-r cpu) 15) val)
             (setf (aref (cris-r cpu) i) val)))
        (t (setf (aref (cris-r cpu) i) val)))))
  nil)

(defun cris-gpr-write-sized (cpu idx m val)
  "Write byte (m=0), word (m=1) or dword (m=2) VAL into low bits of GPR IDX."
  (declare (type cris cpu) (type (unsigned-byte 8) idx m) (type (unsigned-byte 32) val))
  (let ((cur (cris-gpr-read cpu idx)))
    (cris-gpr-write cpu idx
      (case m
        (0 (logior (logand cur #xFFFFFF00) (logand val #xFF)))
        (1 (logior (logand cur #xFFFF0000) (logand val #xFFFF)))
        (t val)))))

(defun cris-preg-bytes (p)
  "Byte width (1, 2 or 4) of special register P."
  (declare (type (unsigned-byte 8) p))
  (with-isa (cris)
    (case (logand p #xF)
      ((0 1 3) 1)
      (4 2)
      (5 (feature-case (:crisv10 2) (t 4)))
      (t 4))))

(defun cris-preg-read (cpu p)
  "Read special register P[0..15] respecting zero regs, VR, CCS/CCR and USP."
  (declare (type cris cpu) (type (unsigned-byte 8) p))
  (let ((idx (logand p #xF)))
    (with-isa (cris)
      (case idx
        ((0 4 8) 0)                                ; bz, wz, dz
        (1 (feature-case (:crisv32 32) (t 10)))    ; vr
        (5 (feature-case (:crisv10 (logand (cris-ccs cpu) #xFFFF))
                         (t (aref (cris-sr cpu) 5))))
        (13 (feature-case (:crisv32 (cris-ccs cpu))
                          (t (aref (cris-sr cpu) 13))))
        (14 (feature-case (:crisv32 (if (/= (cris-flag cpu 6) 0)
                                        (aref (cris-r cpu) 14)
                                        (aref (cris-sr cpu) 14)))
                          (t (aref (cris-sr cpu) 14))))
        (t (aref (cris-sr cpu) idx))))))

(defun cris-preg-write (cpu p val)
  "Write VAL to special register P[0..15] (read-only bz/wz/dz/vr ignored)."
  (declare (type cris cpu) (type (unsigned-byte 8) p) (type (unsigned-byte 32) val))
  (let ((idx (logand p #xF)))
    (with-isa (cris)
      (case idx
        ((0 1 4 8) nil)
        (5 (feature-case (:crisv10 (setf (cris-ccs cpu) (logand val #xFFFF)))
                         (t (setf (aref (cris-sr cpu) 5) val))))
        (13 (feature-case
              (:crisv32
               (let ((old-u (cris-flag cpu 6))
                     (new-u (logand (ash val -6) 1)))
                 (when (and (= old-u 0) (/= new-u 0))
                   (setf (cris-ksp cpu) (aref (cris-r cpu) 14)
                         (aref (cris-r cpu) 14) (aref (cris-sr cpu) 14)))
                 (setf (cris-ccs cpu) val
                       (aref (cris-sr cpu) 13) val)))
              (t (setf (aref (cris-sr cpu) 13) val))))
        (14 (feature-case
              (:crisv32
               (when (/= (cris-flag cpu 6) 0)
                 (setf (aref (cris-r cpu) 14) val))
               (setf (aref (cris-sr cpu) 14) val))
              (t (setf (aref (cris-sr cpu) 14) val))))
        (t (setf (aref (cris-sr cpu) idx) val)))))
  nil)

;;; ---- instruction stream immediates and memory operand resolution ----------

(defun cris-next16 (cpu)
  "Consume next 16-bit little-endian word from instruction stream at NPC."
  (declare (type cris cpu))
  (let ((addr (cris-npc cpu)))
    (setf (cris-npc cpu) (wrap 32 (+ addr 2)))
    (with-isa (cris) (mem 16 addr))))

(defun cris-next32 (cpu)
  "Consume next 32-bit little-endian dword from instruction stream at NPC."
  (declare (type cris cpu))
  (let ((addr (cris-npc cpu)))
    (setf (cris-npc cpu) (wrap 32 (+ addr 4)))
    (with-isa (cris) (mem 32 addr))))

(defun cris-mem-read (nbytes addr)
  (declare (type (unsigned-byte 8) nbytes) (type (unsigned-byte 32) addr))
  (with-isa (cris)
    (case nbytes
      (1 (mem 8 addr))
      (2 (mem 16 addr))
      (t (mem 32 addr)))))

(defun cris-mem-write (nbytes addr val)
  (declare (type (unsigned-byte 8) nbytes) (type (unsigned-byte 32) addr val))
  (with-isa (cris)
    (case nbytes
      (1 (set-mem 8 addr (wrap 8 val)))
      (2 (set-mem 16 addr (wrap 16 val)))
      (t (set-mem 32 addr val))))
  nil)

(defun cris-size-bytes (m)
  (declare (type (unsigned-byte 8) m))
  (case m (0 1) (1 2) (t 4)))

(defun cris-read-src-op (cpu r1 inc nbytes)
  "Read NBYTES (1/2/4) from source operand [r1], [r1+], [PC+] immediate, or v10 prefix EA."
  (declare (type cris cpu) (type (unsigned-byte 8) r1 inc nbytes))
  (cond
    ;; v10 prefixed memory operand (BDAP/BIAP/DIP)
    ((/= (cris-prefix-active cpu) 0)
     (let ((ea (cris-prefix-ea cpu)))
       (when (/= inc 0) (cris-gpr-write cpu r1 ea))
       (cris-mem-read nbytes ea)))
    ;; inline immediate [PC+] (inc=1, r1=15): byte/word take 2 bytes, dword takes 4 bytes
    ((and (/= inc 0) (= r1 15))
     (case nbytes
       (1 (logand (cris-next16 cpu) #xFF))
       (2 (cris-next16 cpu))
       (t (cris-next32 cpu))))
    ;; register indirect [r1] or post-increment [r1+]
    (t
     (let* ((ea (cris-gpr-read cpu r1))
            (val (cris-mem-read nbytes ea)))
       (when (/= inc 0)
         (cris-gpr-write cpu r1 (wrap 32 (+ ea nbytes))))
       val))))

(defun cris-write-dst-op (cpu r1 inc nbytes val)
  "Write NBYTES (1/2/4) of VAL to destination operand [r1], [r1+], or v10 prefix EA."
  (declare (type cris cpu) (type (unsigned-byte 8) r1 inc nbytes) (type (unsigned-byte 32) val))
  (cond
    ((/= (cris-prefix-active cpu) 0)
     (let ((ea (cris-prefix-ea cpu)))
       (cris-mem-write nbytes ea val)
       (when (/= inc 0) (cris-gpr-write cpu r1 ea))))
    (t
     (let ((ea (cris-gpr-read cpu r1)))
       (cris-mem-write nbytes ea val)
       (when (/= inc 0)
         (cris-gpr-write cpu r1 (wrap 32 (+ ea nbytes)))))))
  nil)

;;; ---- arithmetic & move flag helpers ---------------------------------------

(defun cris-set-nzvc (cpu n z v c)
  (declare (type cris cpu) (type (unsigned-byte 8) n z v c))
  (let ((keep (logand (cris-ccs cpu) (wrap 32 (lognot #x1F))))) ; clears X,N,Z,V,C
    (setf (cris-ccs cpu)
          (logior keep
                  (logand c 1)
                  (ash (logand v 1) 1)
                  (ash (logand z 1) 2)
                  (ash (logand n 1) 3)))
    (setf (cris-prefix-active cpu) 0))
  nil)

(defun cris-set-move-flags (cpu m val)
  "Set N, Z (and on v10 clear V, C; on v32 preserve V, C), and clear X."
  (declare (type cris cpu) (type (unsigned-byte 8) m) (type (unsigned-byte 32) val))
  (let* ((nbits (case m (0 8) (1 16) (t 32)))
         (masked (ldb (byte nbits 0) val))
         (n (ldb (byte 1 (- nbits 1)) masked))
         (z (b2i (= masked 0))))
    (with-isa (cris)
      (feature-case
        (:crisv32
         (let ((keep (logand (cris-ccs cpu) (wrap 32 (lognot #x1C))))) ; clear X,N,Z; keep V,C
           (setf (cris-ccs cpu) (logior keep (ash z 2) (ash n 3))
                 (cris-prefix-active cpu) 0)))
        (t
         (cris-set-nzvc cpu n z 0 0)))))
  nil)

(defun cris-do-add (cpu m a b)
  "Add A + B (+ C if X=1) at width m (0=8, 1=16, 2=32), updating NZVC and clearing X."
  (declare (type cris cpu) (type (unsigned-byte 8) m) (type (unsigned-byte 32) a b))
  (let* ((x (cris-flag cpu 4))
         (cin (if (/= x 0) (cris-flag cpu 0) 0))
         (old-z (cris-flag cpu 2)))
    (case m
      (0 (let* ((r (wrap 8 (+ a b cin)))
                (c (carry-out 8 a b cin))
                (v (add-overflow 8 a b cin))
                (n (bit-at r 7))
                (z (if (/= x 0) (logand old-z (b2i (= r 0))) (b2i (= r 0)))))
           (cris-set-nzvc cpu n z v c)
           r))
      (1 (let* ((r (wrap 16 (+ a b cin)))
                (c (carry-out 16 a b cin))
                (v (add-overflow 16 a b cin))
                (n (bit-at r 15))
                (z (if (/= x 0) (logand old-z (b2i (= r 0))) (b2i (= r 0)))))
           (cris-set-nzvc cpu n z v c)
           r))
      (t (let* ((r (wrap 32 (+ a b cin)))
                (c (carry-out 32 a b cin))
                (v (add-overflow 32 a b cin))
                (n (bit-at r 31))
                (z (if (/= x 0) (logand old-z (b2i (= r 0))) (b2i (= r 0)))))
           (cris-set-nzvc cpu n z v c)
           r)))))

(defun cris-do-sub (cpu m a b)
  "Subtract A - B (- C if X=1) at width m (0=8, 1=16, 2=32), setting C=borrow and clearing X."
  (declare (type cris cpu) (type (unsigned-byte 8) m) (type (unsigned-byte 32) a b))
  (let* ((x (cris-flag cpu 4))
         (bin (if (/= x 0) (cris-flag cpu 0) 0))
         (old-z (cris-flag cpu 2)))
    (case m
      (0 (let* ((r (wrap 8 (- a b bin)))
                (c (borrow-out 8 a b bin))
                (v (sub-overflow 8 a b bin))
                (n (bit-at r 7))
                (z (if (/= x 0) (logand old-z (b2i (= r 0))) (b2i (= r 0)))))
           (cris-set-nzvc cpu n z v c)
           r))
      (1 (let* ((r (wrap 16 (- a b bin)))
                (c (borrow-out 16 a b bin))
                (v (sub-overflow 16 a b bin))
                (n (bit-at r 15))
                (z (if (/= x 0) (logand old-z (b2i (= r 0))) (b2i (= r 0)))))
           (cris-set-nzvc cpu n z v c)
           r))
      (t (let* ((r (wrap 32 (- a b bin)))
                (c (borrow-out 32 a b bin))
                (v (sub-overflow 32 a b bin))
                (n (bit-at r 31))
                (z (if (/= x 0) (logand old-z (b2i (= r 0))) (b2i (= r 0)))))
           (cris-set-nzvc cpu n z v c)
           r)))))

(defun cris-delay-branch (cpu target)
  "Schedule a 1-instruction delay-slot branch to TARGET."
  (declare (type cris cpu) (type (unsigned-byte 32) target))
  (setf (cris-delay-active cpu) 1
        (cris-delay-pc cpu) target)
  nil)
