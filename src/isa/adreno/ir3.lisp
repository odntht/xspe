;;;; ir3.lisp - ir3's decoder and encoder for the model's generation, made from gen/ir3.lisp (load after it).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (ir3-decode lo hi)              the instruction (its index in (ir3-leaves)) whose 64-bit word is
;;;;                                   HI:LO (an instruction is two little-endian dwords, LO first), -1
;;;;                                   when no leaf's fixed bits match, -2 when two leaves' do (Mesa's XML
;;;;                                   has such words, README.md "Errata"; isaspec refuses them too)
;;;;   (ir3-decode-type "#multisrc" v) the same for a field's sub-encoding: an index in (ir3-type-leaves type)
;;;;   (ir3-say-op index)              prints the instruction's name
;;;;   (ir3-encode "add.f" :dst d :src1 s ...)   the word: the leaf's fixed bits and asserts, each field
;;;;                                   named its value (a constant is checked against the field's width at
;;;;                                   compile time, a run-time value gives its low bits), the others 0;
;;;;                                   a sub-encoding leaf ("#multisrc-gpr") gives that field's value
;;;;   (ir3-field "add.f" "DST" word)  a field of a word
;;;;
;;;; The decoder is core's decision tree (DECODE-TREE) over the leaves' fixed bits, a leaf with an
;;;; overlapping partner (IR3-OVERLAPS) checking the partner's bits before it answers. Everything is
;;;; resolved when it expands: the generated C holds the tree and the constants, nothing of the tables.

(in-package :isa.adreno)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ir3-decode-form (type var)
    "the decision form over VAR (bound to the word) choosing among TYPE's leaves on the model's generation"
    (let* ((leaves (ir3-type-leaves type))
           (infos (loop for l in leaves for i from 0
                        collect (make-insn-info :name (ir3-leaf-name l) :mask (ir3-leaf-prop l :fixed)
                                                :match (ir3-leaf-prop l :match) :index i)))
           (partners (make-hash-table)))
      (dolist (p (ir3-overlaps type))
        (push (second p) (gethash (position (first p) leaves) partners))
        (push (first p) (gethash (position (second p) leaves) partners)))
      `(let ((insn ,var))
         (declare (type u64 insn))
         ,(decode-tree infos 0
                       (lambda (i)
                         (let ((ps (gethash (insn-index i) partners)))
                           (if ps
                               `(if (or ,@(mapcar (lambda (p) `(= (logand insn ,(ir3-leaf-prop p :fixed))
                                                                  ,(ir3-leaf-prop p :match)))
                                                  ps))
                                    -2
                                    ,(insn-index i))
                               (insn-index i))))
                       -1)))))

(defmacro ir3-decode-type (type value)
  "the leaf of TYPE (a constant) that VALUE is: its index in (ir3-type-leaves TYPE), -1 none, -2 two"
  (ir3-decode-form type value))

(defun ir3-decode (lo hi)
  (declare (type u32 lo hi))
  (ir3-decode-type "#instruction" (logior lo (ash hi 32))))

(defmacro define-ir3-say-op ()
  `(defun ir3-say-op (index)
     (declare (type (signed-byte 32) index))
     (case index
       ,@(loop for l in (ir3-leaves) for i from 0 collect `(,i (host-write-string ,(ir3-leaf-name l))))
       (-2 (host-write-string "(two leaves)"))
       (otherwise (host-write-string "?")))
     nil))

(declaim (notinline ir3-say-op))
(define-ir3-say-op)

(defmacro ir3-encode (name &rest fields)
  "the word of leaf NAME (an instruction, or a sub-encoding leaf named with its # prefix) with FIELDS"
  (let* ((leaf (if (char= (char name 0) #\#)
                   (or (find-if (lambda (l) (and (string= (ir3-leaf-name l) name) (ir3-on-gen-p l (ir3-gen))))
                                *ir3-all-leaves*)
                       (error "no ir3 leaf ~A on generation ~D (gen/ir3.lisp)" name (ir3-gen)))
                   (ir3-leaf name)))
         (const (logior (ir3-leaf-prop leaf :match) (ir3-assert-bits leaf)))
         (terms nil))
    (loop for (k v) on fields by #'cddr
          do (let* ((f (ir3-field-of leaf (symbol-name k))) (low (second f)) (w (1+ (- (third f) low))))
               (if (integerp v)
                   (progn (unless (< -1 v (ash 1 w))
                            (error "~A.~A is ~D bits: ~D does not fit (0 to ~D)" name (first f) w v (1- (ash 1 w))))
                          (setq const (logior const (ash v low))))
                   (push `(ash (ldb (byte ,w 0) ,v) ,low) terms))))
    (if terms `(logior ,const ,@(reverse terms)) const)))

(defmacro ir3-field (name field word)
  "field FIELD of instruction NAME's WORD"
  (let ((f (ir3-field-of (ir3-leaf name) field)))
    `(bit-field ,word ,(second f) ,(1+ (- (third f) (second f))))))

;;; ---- the ISA for the core ----------------------------------------------------------------------------------
;;; One fiber is the state (IR3) an instruction's semantics sees. alu.lisp makes the DEFINSNs, one a leaf of
;;; gen/ir3.lisp, from the leaf's bits (IR3-ENCODING) and the one body DEFIR3SEM gives its value.
;;;
;;; Registers, as ir3.h's ir3_reg_file_offset has them with merged registers: full component n (r0.x is 0) is gpr
;;; n; half component n is the low (n even) or the high half of full component n / 2; r48.x to r55.w (192 to 223,
;;; full or half) are the shared file, one for the fibers that run together, so an instruction that writes it runs
;;; for the first of them alone (ir3exec.lisp). a0.x is 244, a1.x 245 (16 bits each), p0.x to p0.w 248 to 251.
;;; The delay slots an ALU result needs are the program's to keep (ir3_delay.c, IR3-CHECK-DELAYS): a body reads
;;; what is written, and a repeat reads what its earlier steps wrote.

(defisa adreno :width 64 :endian :little :state ir3
  :doc "Qualcomm Adreno a6xx to a8xx shaders (ir3), from Mesa's description and compiler [MESAFD]")

(defstruct (ir3 (:conc-name fiber-))
  (gpr (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (shared (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (konst (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2048)))
  (cf-mask 0 :type (unsigned-byte 32))
  (lane 0 :type (unsigned-byte 8))      ; its number in the group
  (pc 0 :type (unsigned-byte 32))       ; in bytes, 8 an instruction
  (npc 0 :type (unsigned-byte 32))
  (on 1 :type (unsigned-byte 1))
  (waits 0 :type (unsigned-byte 1))
  (killed 0 :type (unsigned-byte 1))
  (done 0 :type (unsigned-byte 1)))

;;; What the fibers that run together show each other, which the scheduler (ir3exec.lisp) sets before the instruction:
;;; the wave's masks, a bit a fiber (0 the fibers that run it, 1 to 4 those of them whose p0.x to p0.w hold; 5 is 1
;;; once the preamble has run), and every fiber's registers as they were (component n of fiber f at 256 f + n)
(declaim (type (simple-array (unsigned-byte 128) (6)) *ir3-wave*) (type (simple-array (unsigned-byte 32) (32768)) *ir3-peers*))
(defvar *ir3-wave* (make-array 6 :element-type '(unsigned-byte 128) :initial-element 0))
(defvar *ir3-peers* (make-array 32768 :element-type '(unsigned-byte 32) :initial-element 0))
(defun ir3-wave-of (cpu) (declare (type ir3 cpu) (ignore cpu)) *ir3-wave*)
(defun ir3-peers-of (cpu) (declare (type ir3 cpu) (ignore cpu)) *ir3-peers*)

(defregs ir3
  (gpr :count 256 :width 32 :role :gpr :slot fiber-gpr)
  (shared :count 32 :width 32 :uniform t :slot fiber-shared)
  (konst :count 2048 :width 32 :uniform t :slot fiber-konst)
  (wave :count 6 :width 128 :uniform t :slot ir3-wave-of)
  (peers :count 32768 :width 32 :uniform t :slot ir3-peers-of)
  (cf-mask :width 32 :uniform t :slot fiber-cf-mask)   ; SP_*_BOOLEAN_CF_MASK (a6xx.xml)
  (lane :width 8 :slot fiber-lane)
  (on :width 1 :slot fiber-on)          ; 0 between predt or predf and prede where the fiber's instructions have no effect
  (waits :width 1 :slot fiber-waits)    ; 1 at a barrier until the group's others are at one
  (killed :width 1 :role :discard :slot fiber-killed)
  (done :width 1 :role :end :slot fiber-done))

(defcontrol ir3 :pc (fiber-pc cpu) :npc (fiber-npc cpu) :addr-width 32 :insn-bytes 8 :rel-base :pc)

(defmacro ir3-branch ()
  "to the instruction IMMED (signed, in instructions) from this one"
  `(branch-to (pc-rel (* 8 (sext 32 immed)))))

(defmacro ir3-pred (c inv)
  "p0's component C, 0 or 1, exclusive or INV"
  `(logxor (if (= (reg gpr (logior 248 ,c)) 0) 0 1) ,inv))

(defmacro ir3-on (n step size)
  "component N of a file of SIZE, STEP components on; a field of the word is one as it is, which isel reads as the
   operand"
  (if (and (eql step 0) (symbolp n)) n `(logand ,(if (eql step 0) n `(+ ,n ,step)) ,(1- size))))

(defmacro ir3-reg (w n)
  "register component N (an 8-bit number) at W bits: a full one, or a half one of the merged file"
  (let ((k (gensym "N")))
    `(let ((,k ,n))
       ,(if (= w 32)
            `(if (= (ash ,k -5) 6) (reg shared (logand ,k 31)) (reg gpr ,k))
            `(cond ((= (ash ,k -5) 6) (wrap 16 (ash (reg shared (ash (logand ,k 31) -1)) (- (* 16 (logand ,k 1))))))
                   ((>= ,k 244) (wrap 16 (reg gpr ,k)))
                   (t (wrap 16 (ash (reg gpr (ash ,k -1)) (- (* 16 (logand ,k 1)))))))))))

(defmacro ir3-set-reg (w n v)
  "V, a pattern of W bits, into register component N; a half one keeps the other half of its full one"
  (let ((k (gensym "N")) (x (gensym "V")))
    (flet ((half (file i) `(set-reg ,file ,i (if (= (logand ,k 1) 0)
                                                 (logior (logand (reg ,file ,i) #xFFFF0000) ,x)
                                                 (logior (logand (reg ,file ,i) #xFFFF) (ash ,x 16))))))
      `(let ((,k ,n) (,x ,v))
         (cond ((= (ash ,k -5) 6) ,(if (= w 32) `(set-reg shared (logand ,k 31) ,x) (half 'shared `(ash (logand ,k 31) -1))))
               ,@(if (= w 32)
                     `((t (set-reg gpr ,k ,x)))
                     `(((>= ,k 244) (set-reg gpr ,k ,x)) (t ,(half 'gpr `(ash ,k -1))))))))))

(defmacro ir3-rel (offset)
  "a relative operand's component: a0.x, signed, plus the word's signed 10-bit OFFSET (ir3-common.xml)"
  `(+ (sext 16 (wrap 16 (reg gpr 244))) (sext 10 (logand ,offset 1023))))

;; a constant in a half instruction: a float one reads its 32 bits as an f32 and narrows it ("half constant
;; registers seems to handle only 32-bit values within floating-point opcodes", ir3_cp.c's lower_immed; the rounding
;; of a value f16 has not is not said: within an ULP), another its low 16 bits
(defmacro ir3-const (w float n)
  "constant component N as an instruction of W bits reads it"
  (let ((c `(reg konst ,n)))
    (cond ((= w 32) c)
          (float `(fapprox :f16 :ulp 10 (fcvt :f16 :f32 :rne ,c)))
          (t `(wrap 16 ,c)))))

(defmacro ir3-flut (w i)
  "entry I of the float constants an operand can name, at W bits (ir3.c's ir3_flut)"
  `(case ,i
     ,@(loop for (f32 f16) in '((0 0) (#x3F000000 #x3800) (#x3F800000 #x3C00) (#x40000000 #x4000) (#x402DF854 #x4170)
                                (#x40490FDB #x4248) (#x3EA2F983 #x3518) (#x3F317218 #x398C) (#x3FB8AA3B #x3DC5)
                                (#x3E9A209B #x34D1) (#x40549A78 #x42A5) (#x40800000 #x4400))
             for k from 0 collect `(,k ,(if (= w 32) f32 f16)))
     (t (unsourced "[MESAFD]: the table of float constants has 12 entries"))))

(defmacro ir3-multisrc (w float k n step)
  "the operand of #multisrc (cat2, cat4) at W bits, STEP registers on (a repeat's): its bits 13 to 8 K and 7 to 0 N"
  (let ((low `(logior (ash (logand ,k 7) 8) ,n)))
    `(cond ((= (logand ,k #x3B) 0) (ir3-reg ,w (ir3-on ,n ,step 256)))
           ((= (ash ,k -2) 2) (ir3-reg ,w (ir3-on (ir3-rel ,low) ,step 256)))
           ((= (ash ,k -2) 3) (ir3-const ,w ,float (ir3-on (ir3-rel ,low) ,step 2048)))
           ((= (logand ,k #x18) #x10) (ir3-const ,w ,float (ir3-on ,low ,step 2048)))
           ((= (ash ,k -3) 4) (wrap ,w (sext 11 ,low)))
           ((= (ash ,k -2) ,(if (= w 32) 10 11)) (ir3-flut ,w (logand ,low 1023)))
           (t (unsourced "[MESAFD]: no operand has this encoding at this width")))))

(defmacro ir3-cat3src (w float immed k n step)
  "the operand of #cat3-src at W bits, STEP registers on: its bits 12 to 8 K and 7 to 0 N; IMMED: its constants are
   12-bit immediates (the shift and logic group's). The a8xx adds the float constants and a signed 8-bit immediate"
  (let ((low `(logior (ash (logand ,k 7) 8) ,n)))
    `(cond ((= (logand ,k 27) 0) (ir3-reg ,w (ir3-on ,n ,step 256)))
           ((>= ,k 16) ,(if immed `(wrap ,w (logior (ash (logand ,k 15) 8) ,n)) `(ir3-const ,w ,float (ir3-on ,low ,step 2048))))
           ((= (ash ,k -2) 2) (ir3-reg ,w (ir3-on (ir3-rel ,low) ,step 256)))
           ((= (ash ,k -2) 3) (ir3-const ,w ,float (ir3-on (ir3-rel ,low) ,step 2048)))
           ,@(when (>= (ir3-gen) 800)
               `(((= ,k 6) (wrap ,w (sext 8 ,n)))
                 ((and (= ,k 7) (= (ash ,n -7) ,(if (= w 32) 0 1))) (ir3-flut ,w (logand ,n 15)))))
           (t (unsourced "[MESAFD]: no operand has this encoding at this width")))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ir3-encoding (leaf)
    "LEAF's bits as DEFINSN's encoding: its fixed and asserted bits, its fields by name, . for the others. An operand
     that says its kind is split, so that a register is a field of its own (isel's operand): SRC1 is SRC1_M, a
     #multisrc's modifiers, SRC1_K, the kind, and SRC1_N, the low 8 bits"
    (let ((asserts (ir3-leaf-prop leaf :asserts)) (bit 63) (out nil))
      (loop while (>= bit 0)
            do (let ((f (find bit (ir3-leaf-fields leaf) :key #'third)) (a (find bit asserts :key #'second)))
                 (cond (f (push (cond ((equal (fourth f) "#multisrc") (format nil " ~A_M:2 ~:*~A_K:6 ~:*~A_N:8 " (first f)))
                                      ((equal (fourth f) "#cat3-src") (format nil " ~A_K:5 ~:*~A_N:8 " (first f)))
                                      (t (format nil " ~A:~D " (first f) (1+ (- bit (second f))))))
                                out)
                          (setq bit (1- (second f))))
                       (a (push (format nil "~v,'0B" (1+ (- bit (first a))) (third a)) out)
                          (setq bit (1- (first a))))
                       (t (push (cond ((not (logbitp bit (ir3-leaf-prop leaf :fixed))) ".")
                                      ((logbitp bit (ir3-leaf-prop leaf :match)) "1")
                                      (t "0"))
                                out)
                          (decf bit)))))
      (format nil "~{~A~}" (nreverse out))))

  (defun ir3-insn-name (name)
    "the DEFINSN of ir3 instruction NAME (\"add.f\": ADD.F)"
    (intern (string-upcase name) :isa.adreno)))
