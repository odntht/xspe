;;;; spurun.lisp - the Cell's SPU as a host of the kit's recompiler: what writes its instruction words at run time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of emit.lisp and vec.lisp (loaded between them) and, once gen.lisp is there, spurungen.lisp's half of
;;;; the generator. The code goes to *REC-CODE* as any host's; the SPU has a memory of its own, so what is committed is
;;;; the caller's to send there, and an address in the code is the local store's (*REC-SPU-AT*: where the block will be).
;;;;
;;;; The state is at +SPU-STATE+ of the local store, each slot at its own offset, and reached by its address. A number is
;;;; in the preferred word of its register, the other words anything; a slot narrower than a register that a vector plan
;;;; reads has 0 beside it (REC-VCTX-LOAD-WORD0). An access moves whole quadwords: a slot is turned into place, and put into its
;;;; quadword again. General and vector values share the 128 registers, each role with registers of its own (the map).

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun spu-host-insn (name) (find-insn 'isa.spu::spu (intern (symbol-name name) :isa.spu)))

  (defun spu-host-word (insn fields)
    "the form of INSN's 32-bit word with FIELDS ((name . form) ...), the names as INSN's"
    `(logior ,(insn-match insn)
             ,@(loop for (k . v) in fields
                     collect (let ((f (find (symbol-name k) (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test #'string=)))
                               (unless f (error "spurun: ~S has no field ~S (its fields: ~S)" (insn-name insn) k (mapcar #'first (insn-fields insn))))
                               `(ash (logand ,v ,(1- (ash 1 (third f)))) ,(second f)))))))

(defmacro spuw (name &rest fields)
  "the word of the SPU's instruction NAME with FIELDS (:field value ...)"
  (spu-host-word (spu-host-insn name) (loop for (k v) on fields by #'cddr collect (cons k v))))

(defun rec-spu (w)
  "append the word W, big-endian"
  (declare (type u64 w))
  (dotimes (k 4) (setf (aref *rec-code* (+ *rec-pos* k)) (ldb (byte 8 (- 24 (* 8 k))) w)))
  (setq *rec-pos* (+ *rec-pos* 4))
  nil)

(declaim (type u32 *rec-spu-at*))
(define-tls *rec-spu-at*)
(defparameter *rec-spu-at* 0 "the local store address at which the block being written will stand, a multiple of 16")

;; two registers that the layer keeps for itself (the map's :own)
(defconstant +spu-own0+ 124)
(defconstant +spu-own1+ 125)

(defun rec-mov (dst src)
  (declare (type u8 dst src))
  (unless (= dst src) (rec-spu (spuw ori :rt dst :ra src :i10 0)))
  nil)

(defun rec-vmov (dst src)
  (declare (type u8 dst src))
  (rec-mov dst src))

(defun rec-mov-imm (r v)
  "every word of R = the low 32 bits of V"
  (declare (type u8 r) (type u64 v))
  (let ((w (wrap 32 v)))
    (declare (type u32 w))
    (cond ((= w (wrap 32 (sext 16 w))) (rec-spu (spuw il :rt r :i16 w)))
          ((< w #x40000) (rec-spu (spuw ila :rt r :i18 w)))
          (t (rec-spu (spuw ilhu :rt r :i16 (ash w -16)))
             (when (/= (logand w #xFFFF) 0) (rec-spu (spuw iohl :rt r :i16 w))))))
  nil)

;;; ---- the state --------------------------------------------------------------------------------------------

;; what a block does to the state in the store, for who decides which registers stay (rspspu.lisp's programs): how many
;; quadwords it loads and stores, and a bit for each 8 bytes of the state that it reaches
(declaim (type u32 *rec-spu-loads* *rec-spu-stores*) (type (simple-array u64 (8)) *rec-spu-reached*))
(define-tls *rec-spu-loads* *rec-spu-stores* *rec-spu-reached*)
(defparameter *rec-spu-loads* 0)
(defparameter *rec-spu-stores* 0)
(defparameter *rec-spu-reached* (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0))

(defun rec-spu-quad (load r at)
  "load (LOAD 1) or store R, the quadword that the local store's address AT is in"
  (declare (type u8 load r) (type u32 at))
  (if (= load 1) (setq *rec-spu-loads* (+ *rec-spu-loads* 1)) (setq *rec-spu-stores* (+ *rec-spu-stores* 1)))
  (let ((k (ash (- at +spu-state+) -3)))
    (declare (type u32 k))
    (when (< k 512) (setf (aref *rec-spu-reached* (ash k -6)) (logior (aref *rec-spu-reached* (ash k -6)) (wrap 64 (ash 1 (logand k 63)))))))
  (rec-spu (if (= load 1) (spuw lqa :rt r :i16 (ash (logandc2 at 15) -2)) (spuw stqa :rt r :i16 (ash (logandc2 at 15) -2))))
  nil)

(defun rec-spu-ctx (size load r off)
  "load (LOAD 1), 0 above it, or store the number of SIZE bytes (1, 2, 4, 8) in R at the state's OFF. Of 8 bytes a
   register holds the low 4: the others are not looked at, and stored as 0"
  (declare (type u8 size load r) (type u32 off))
  (let* ((n (min size 4)) (at (+ +spu-state+ off (- size n))) (place (logand at 15)))
    (declare (type u32 n at place))
    (if (= load 1)
        (progn
          (rec-spu-quad 1 r at)
          ;; the number to the top of the register, then down to its place in the word
          (when (/= place 0) (rec-spu (spuw rotqbyi :rt r :ra r :i7 place)))
          (when (< n 4) (rec-spu (spuw rotmi :rt r :ra r :i7 (- 128 (- 32 (* 8 n)))))))
        (progn
          ;; r1, the stack's pointer, is a multiple of 16: it gives the control that puts the number in its place
          (rec-spu (case size (1 (spuw cbd :rt +spu-own1+ :ra 1 :i7 place))
                              (2 (spuw chd :rt +spu-own1+ :ra 1 :i7 place))
                              (4 (spuw cwd :rt +spu-own1+ :ra 1 :i7 place))
                              (t (spuw cdd :rt +spu-own1+ :ra 1 :i7 (- place 4)))))
          (when (= size 8) (rec-spu (spuw rotqmbyi :rt +spu-own0+ :ra r :i7 (- 128 4))))
          (let ((v (if (= size 8) +spu-own0+ r)) (q (if (= size 8) (+ +spu-own1+ 1) +spu-own0+)))
            (declare (type u8 v q))
            (rec-spu-quad 1 q at)
            (rec-spu (spuw shufb :rt q :ra v :rb q :rc +spu-own1+))
            (rec-spu-quad 0 q at)))))
  nil)

(defmacro spu-narrow-word (dst src width)
  "DST = the low WIDTH bits of SRC, 0 above them"
  `(let ((d ,dst) (s ,src) (w ,width))
     (declare (type u8 d s w))
     (if (>= w 32)
         (rec-mov d s)
         (progn (rec-spu (spuw shli :rt d :ra s :i7 (- 32 w)))
                (rec-spu (spuw rotmi :rt d :ra d :i7 (- 128 (- 32 w))))))))

(defmacro spu-insert-bits (dst src pos width)
  "the low WIDTH bits of SRC at bit POS of DST"
  `(let* ((d ,dst) (s ,src) (p ,pos) (mask (wrap 32 (ash (1- (ash 1 ,width)) p))))
     (declare (type u8 d s p) (type u32 mask))
     (rec-mov-imm +spu-own0+ mask)
     (rec-spu (spuw shli :rt +spu-own1+ :ra s :i7 p))
     (rec-spu (spuw selb :rt d :ra d :rb +spu-own1+ :rc +spu-own0+))))

(define-rec-state rec-spu-ctx spu-narrow-word spu-insert-bits +spu-own0+ +spu-own1+)

(defun rec-vctx-load (r off) (declare (type u8 r) (type u32 off)) (rec-spu-quad 1 r (+ +spu-state+ off)))
(defun rec-vctx-store (r off) (declare (type u8 r) (type u32 off)) (rec-spu-quad 0 r (+ +spu-state+ off)))
(defun rec-vctx-load-word0 (r off width)
  "R's first word, the preferred one: the state's number of WIDTH bits at OFF; 0 in the other words"
  (declare (type u8 r width) (type u32 off))
  (rec-spu-ctx (rec-slot-bytes width) 1 r off)
  ;; the word to the end, 0 before it, and back
  (rec-spu (spuw rotqmbyi :rt r :ra r :i7 (- 128 12)))
  (rec-spu (spuw rotqbyi :rt r :ra r :i7 12))
  nil)
(defun rec-vctx-store-word0 (r off width)
  "the state's number of WIDTH bits at OFF: the low ones of R's first word"
  (declare (type u8 r width) (type u32 off))
  (rec-spu-ctx (rec-slot-bytes width) 0 r off))

;; the float mode of a block (emit.lisp): the SPU's stays as it is after reset, as no guest here has another
(defun rec-fp-reset-word () 0)
(defun rec-fp-mode-load (word)
  (declare (type u32 word))
  (when (/= word 0) (host-write-string "rec: a block for the SPU asks for the float mode ") (host-write-hex word 8) (host-write-string ", which it has none for") (host-newline))
  nil)

;;; ---- vec.lisp's hooks --------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-vec-host-tables () (values (regmap-numbers :vec-scratch) (regmap-numbers :vec-alias)))
  (defun rec-vec-pool-insn-loads () 96)
  (defun rec-vec-prefer-extra-p () t)
  (defun rec-vec-host-extra-forms ()
    '((defun rec-vconst-emit (r hi lo)
        "R = the 128 bits HI:LO, by one instruction when its words or halfwords are one small number, else from the pool"
        (declare (type u8 r) (type u64 hi lo))
        (let ((w (wrap 32 lo)))
          (declare (type u32 w))
          (cond ((and (= hi lo) (= w (ldb (byte 32 32) lo)) (or (= w (wrap 32 (sext 16 w))) (< w #x40000))) (rec-mov-imm r w))
                ((and (= hi lo) (= w (ldb (byte 32 32) lo)) (= (ash w -16) (logand w #xFFFF))) (rec-spu (spuw ilh :rt r :i16 w)))
                (t (rec-spu (spuw lqr :rt r :i16 0))
                   (rec-pool-read hi lo 0))))
        nil))))

(defun rec-pool-pad ()
  (loop (when (= (logand *rec-pos* 15) 0) (return)) (rec-spu (spuw lnop)))
  nil)

(defun rec-pool-patch (at target ib)
  "let the load at AT read TARGET: its field counts words from itself"
  (declare (type u32 at target ib) (ignore ib))
  (let ((d (logand (ash (- target at) -2) #xFFFF)) (w 0))
    (declare (type u32 d w))
    (dotimes (k 4) (setq w (logior (wrap 32 (ash w 8)) (aref *rec-code* (+ at k)))))
    (setq w (logior w (ash d 7)))
    (dotimes (k 4) (setf (aref *rec-code* (+ at k)) (ldb (byte 8 (- 24 (* 8 k))) w))))
  nil)

;;; ---- steps -------------------------------------------------------------------------------------------------
;;;
;;; What an access to the window or a move of bytes between registers is made of does not hang on the registers' numbers,
;;; only on the instruction and its element: a form. The build has each as a list of steps (spurungen.lisp,
;;; DEFINE-REC-SPU-STEPS), one instruction word each and the registers that go into it, by their place in *REC-SPU-REG*:
;;; from 0 on the steps' own, from 32 on what the instruction reads, from 64 on constants, from 96 on addresses of tables.

(declaim (type (simple-array u8 (128)) *rec-spu-reg*) (type (simple-array u32 (256)) *rec-spu-table-fix*)
         (type (simple-array u32 (128)) *rec-spu-table-at*) (type u32 *rec-spu-ntable*))
(define-tls *rec-spu-reg* *rec-spu-table-fix* *rec-spu-table-at* *rec-spu-ntable*)
(defparameter *rec-spu-reg* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0) "the registers of the form being written")
(defparameter *rec-spu-table-fix* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
  "the block's instructions that name a table's address: where each is, and which table; two for each of its 64 instructions")
(defparameter *rec-spu-table-at* (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0) "where in the block each one's table is")
(defparameter *rec-spu-ntable* 0)

(defun rec-spu-addi (r v)
  "a register with the number in R + V, R itself for a multiple of the window's size"
  (declare (type u8 r) (type u32 v))
  (if (= (logand v +spu-window-mask+) 0)
      r
      (let ((d (rec-temp)))
        (declare (type u8 d))
        (if (= v (wrap 32 (sext 10 v)))
            (rec-spu (spuw ai :rt d :ra r :i10 v))
            (progn (rec-mov-imm d v) (rec-spu (spuw a :rt d :ra r :rb d))))
        (rec-temp-free r d)
        d)))

(declaim (type u32 *rec-spu-tables-at*))
(define-tls *rec-spu-tables-at*)
(defparameter *rec-spu-tables-at* 0 "the local store address of all the tables, which stay there; 0: each block has those it names")

(defun rec-spu-table-in (table)
  "a vector temporary with the address of TABLE, or for a block with tables of its own the place for it (REC-SPU-TABLES-FLUSH)"
  (declare (type u32 table))
  (let ((r (rec-vtemp)))
    (declare (type u8 r))
    (when (/= *rec-spu-tables-at* 0)
      (rec-spu (spuw ila :rt r :i18 (+ *rec-spu-tables-at* (* 256 table))))
      (return-from rec-spu-table-in r))
    (setf (aref *rec-spu-table-fix* (* 2 *rec-spu-ntable*)) *rec-pos*
          (aref *rec-spu-table-fix* (+ (* 2 *rec-spu-ntable*) 1)) table)
    (setq *rec-spu-ntable* (+ *rec-spu-ntable* 1))
    (rec-spu (spuw ila :rt r :i18 0))
    r))

;;; ---- a block ----------------------------------------------------------------------------------------------

(defun rec-spu-block-enter ()
  "a block's begin, once its instructions are counted: its registers chosen and read"
  (setq *rec-pos* 0 *rec-dirty* 0 *rec-npool* 0 *rec-nfix* 0 *rec-spu-ntable* 0)
  (rec-choose-hot)
  (rec-load-hot-entry)
  nil)

(defun rec-spu-block-leave ()
  "its end: what it wrote goes to the state, and back to r0's address; then its constants -> its bytes"
  (rec-flush-dirty)
  (rec-spu (spuw bi :ra 0))
  (rec-pool-flush)
  (rec-spu-tables-flush)
  *rec-pos*)
