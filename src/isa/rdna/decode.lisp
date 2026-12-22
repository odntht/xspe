;;;; decode.lisp - the RDNA decoder: an instruction's opcode and its length, from the tables (load after gen/).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (rdna-decode lo hi)        the instruction (its index in RDNA-ENCODINGS) whose first two
;;;;                              dwords are LO and HI (HI is read only by a two-dword family), or -1
;;;;   (rdna-insn-dwords lo hi)   its length in dwords, with the literal, DPP/SDWA and NSA dwords
;;;;   (rdna-say-op index)        prints its name
;;;;   (rdna-sdwa-p family lo)    and its neighbours: SDWA, DPP and OP_SEL, for the shader translator
;;;;
;;;; All three are made from the descriptions: the families' fixed bits and
;;;; fields (gen/fmt-<table>.lisp), the opcode table of the build's model (gen/), the
;;;; VOP3 forms (DEFRDNAVOP3) and what follows a family's dwords
;;;; (DEFRDNATAIL). VOP3A and VOP3B share one encoding and one opcode space,
;;;; with the VOP3 forms of VOPC, VOP2, VOP1 and VINTRP in it: such a form
;;;; decodes to the instruction itself (v_add_f32's VOP3 form is v_add_f32;
;;;; RDNA-FORMAT-OF says which form it is). gfx11's VOPD word holds two:
;;;; RDNA-DECODE gives its Y half, (rdna-vopd-x lo hi) its X half.

(in-package :isa.rdna)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rdna-op-form (fmt w)
    "a form of family FMT's opcode in the instruction W: OP, with OP-HI above it where the family has one"
    (let* ((fields (rdna-format-fields fmt))
           (op (assoc 'op fields :test #'string=))
           (hi (assoc 'op-hi fields :test #'string=)))
      (cond ((null op) 0)
            (hi `(logior (bit-field ,w ,(second op) ,(third op))
                         (ash (bit-field ,w ,(second hi) ,(third hi)) ,(third op))))
            (t `(bit-field ,w ,(second op) ,(third op))))))

  (defun rdna-opcode-space (fmt)
    "((opcode index) ...): the instructions family FMT's opcode field selects; VOP3A's holds VOP3B's and
     the VOP3 forms"
    (let* ((encs (rdna-encodings))
           (own (loop for e in encs for i from 0
                      when (or (string= (second e) fmt)
                               (and (string= fmt 'vop3a) (string= (second e) 'vop3b)))
                        collect (list (third e) i)))
           (forms (when (string= fmt 'vop3a)
                    (loop for (f off) in (rdna-vop3-forms)
                          append (loop for e in encs for i from 0
                                       when (string= (second e) f) collect (list (+ off (third e)) i)))))
           (all (append own forms)))
      (loop for (c . rest) on all
            for twice = (assoc (first c) rest)
            when twice
              do (error "RDNA ~A opcode ~D is ~A and ~A" fmt (first c) (first (nth (second c) encs))
                        (first (nth (second twice) encs))))
      all))

  (defun rdna-decoded-formats ()
    "the families an instruction starts with: not the dwords that follow one (:ext), not VOP3B (VOP3A's encoding)"
    (remove-if (lambda (f) (or (seventh f) (string= (first f) 'vop3b))) (rdna-formats)))

  (defun rdna-tail-form (fmt w)
    "a form of the dwords that follow family FMT's own in W (DEFRDNATAIL), 0 when none"
    (flet ((field (name) (let ((s (rdna-field-spec fmt name))) `(bit-field ,w ,(second s) ,(third s)))))
      (let* ((lit (mapcar (lambda (f) `(= ,(field f) +src-literal+)) (rdna-tail fmt :literal)))
             (ops (loop for name in (rdna-tail fmt :literal-ops)
                        for e = (assoc name (rdna-encodings) :test #'string=)
                        when (and e (string= (second e) fmt)) collect (third e)))
             ;; the opcode fields the literal-ops are read in: OP, and VOPD's OPX too (:op-fields)
             (opt (when ops
                    (loop for of in (or (rdna-tail fmt :op-fields) '(op))
                          for op = (if (string= of 'op) (rdna-op-form fmt w) (field of))
                          append (mapcar (lambda (o) `(= ,op ,o)) ops))))
             (ext (rdna-tail fmt :ext))
             (count (rdna-tail fmt :count))
             (terms (append (when (or lit opt) (list `(b2i (or ,@lit ,@opt))))
                            (when ext
                              ;; SRC0 249 is SDWA's only where the table has SDWA (gfx9/gfx10);
                              ;; SRC0 233/234 is DPP8's only where the table has DPP8 (gfx10+).
                              (let ((s (field ext)))
                                (list `(b2i (or (= ,s +src-dpp16+)
                                                ,@(when (assoc 'dpp8 *rdna-formats* :test #'string=)
                                                    `((= ,s +src-dpp8+) (= ,s +src-dpp8fi+)))
                                                ,@(when (assoc 'sdwa *rdna-formats* :test #'string=)
                                                    `((= ,s +src-sdwa+))))))))
                            (when count (list (field count))))))
        (cond ((null terms) 0) ((null (cdr terms)) (first terms)) (t `(+ ,@terms)))))))

(defmacro define-rdna-decoder ()
  (let ((fmts (rdna-decoded-formats)))
    `(progn
       (defun rdna-decode (lo hi)
         (declare (type u32 lo hi))
         (let ((w (logior lo (ash hi 32))))
           (declare (type u64 w) (ignorable w))
           (case (rdna-format-of lo)
             ,@(loop for f in fmts for name = (first f)
                     collect `(,(rdna-format-index name)
                               (case ,(rdna-op-form name 'w)
                                 ,@(mapcar (lambda (c) `(,(first c) ,(second c))) (rdna-opcode-space name))
                                 (otherwise -1))))
             (otherwise -1))))
       (defun rdna-insn-dwords (lo hi)
         (declare (type u32 lo hi))
         (let ((w (logior lo (ash hi 32))))
           (declare (type u64 w) (ignorable w))
           (case (rdna-format-of lo)
             ,@(loop for f in fmts for name = (first f)
                     collect `(,(rdna-format-index name)
                               (+ ,(floor (second f) 32) ,(rdna-tail-form name 'w))))
             (otherwise 1))))
       ;; gfx11's VOPD is two instructions in one: RDNA-DECODE names the Y half's (OPY, the family's op, selects
       ;; all 17), RDNA-VOPD-X the X half's (OPX: the first 14, the same opcodes), -1 for another family
       ,@(when (assoc 'vopd *rdna-formats* :test #'string=)
           (let ((opx (rdna-field-spec 'vopd 'opx)))
             `((defun rdna-vopd-x (lo hi)
                 (declare (type u32 lo hi))
                 (let ((w (logior lo (ash hi 32))))
                   (declare (type u64 w))
                   (if (= (rdna-format-of lo) ,(rdna-format-index 'vopd))
                       (case (bit-field w ,(second opx) ,(third opx))
                         ,@(loop for e in (rdna-encodings) for i from 0
                                 when (and (string= (second e) 'vopd) (< (third e) (ash 1 (third opx))))
                                   collect `(,(third e) ,i))
                         (otherwise -1))
                       -1))))))
       ;; the instruction's name (one string for each, as gcn-say-op)
       (defun rdna-say-op (index)
         (declare (type (signed-byte 32) index))
         (case index
           ,@(loop for e in (rdna-encodings) for i from 0
                   collect `(,i (host-write-string ,(string-downcase (symbol-name (first e))))))
           (otherwise (host-write-string "?")))
         nil))))

(declaim (notinline rdna-say-op))
(define-rdna-decoder)

;;; ---- the family GCN and RDNA share, and the operand forms of its instructions -----------------------
;;; For the shader translator (src/isel/guest-rdna.lisp, amdgrv.lisp), whose family numbers are these places in the list.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rdna-amd-families*
    '(sop2 sopk sop1 sopc sopp smem vop2 vop1 vopc vop3a vop3b vintrp exp mubuf mtbuf mimg ds)))

(defmacro rdna-gfmt (name)
  (or (position (if (string= (symbol-name name) "SMRD") "SMEM" (symbol-name name)) *rdna-amd-families*
                :key #'symbol-name :test #'string=)
      (error "no AMD family ~A" name)))

(defun rdna-sdwa-p (f lo)
  "1 when the instruction (family F, first dword LO) is VOP1/VOP2/VOPC with SDWA's word"
  (declare (type u32 f lo))
  (if (and (or (= f (rdna-gfmt vop1)) (= f (rdna-gfmt vop2)) (= f (rdna-gfmt vopc))) (= (ldb (byte 9 0) lo) +src-sdwa+)) 1 0))

(defun rdna-dpp-p (f lo)
  "1 when the instruction is VOP1/VOP2/VOPC with a DPP word (not translated)"
  (declare (type u32 f lo))
  (let ((s (ldb (byte 9 0) lo)))
    (if (and (or (= f (rdna-gfmt vop1)) (= f (rdna-gfmt vop2)) (= f (rdna-gfmt vopc)))
             (or (= s +src-dpp16+) (= s +src-dpp8+) (= s +src-dpp8fi+)))
        1 0)))

(defun rdna-opsel-p (f lo)
  "1 when a VOP3A instruction selects the high half of a 16-bit operand, OP_SEL (not translated)"
  (declare (type u32 f lo))
  (if (and (= f (rdna-gfmt vop3a)) (/= (ldb (byte 4 11) lo) 0)) 1 0))

(defun rdna-sdwa-src (f lo sd i)
  "source I's operand number (9 bits, 256 + a VGPR) of the instruction whose SDWA word is SD, #xFFFF for none"
  (declare (type u32 f lo sd i))
  (cond ((= (rdna-sdwa-p f lo) 0) #xFFFF)
        ((= i 0) (if (logbitp 23 sd) (ldb (byte 8 0) sd) (+ 256 (ldb (byte 8 0) sd))))
        ((= i 1) (if (logbitp 31 sd) (ldb (byte 8 9) lo) (+ 256 (ldb (byte 8 9) lo))))
        (t #xFFFF)))

(defun rdna-sdwa-mods (f lo sd i)
  "source I's modifiers in SDWA's word SD: 1 ABS, 2 NEG; #xFFFF without SDWA"
  (declare (type u32 f lo sd i))
  (cond ((= (rdna-sdwa-p f lo) 0) #xFFFF)
        ((= i 0) (logior (ldb (byte 1 21) sd) (ash (ldb (byte 1 20) sd) 1)))
        (t (logior (ldb (byte 1 29) sd) (ash (ldb (byte 1 28) sd) 1)))))

(defun rdna-sdwa-sdst (f lo sd)
  "VOPC's destination pair with SDWA (SDST with SD, else VCC, 106); #xFFFF without SDWA"
  (declare (type u32 f lo sd))
  (if (= (rdna-sdwa-p f lo) 0) #xFFFF (if (logbitp 15 sd) (ldb (byte 7 8) sd) 106)))

(defun rdna-sdwa-ok (f lo sd)
  "1 when the SDWA word SD selects whole dwords only, or there is none"
  (declare (type u32 f lo sd))
  (cond ((= (rdna-sdwa-p f lo) 0) 1)
        ((or (/= (ldb (byte 3 16) sd) 6) (logbitp 19 sd)) 0)
        ((and (/= f (rdna-gfmt vop1)) (or (/= (ldb (byte 3 24) sd) 6) (logbitp 27 sd))) 0)
        ((and (/= f (rdna-gfmt vopc)) (or (/= (ldb (byte 3 8) sd) 6) (/= (ldb (byte 3 13) sd) 0))) 0)
        (t 1)))

;;; ---- the fields it reads of the other families and of a descriptor -----------------------------------

;; SMEM [RDNA1ISA] 13.2.1
(defmacro rdna-smem-op (lo) `(ldb (byte 8 18) ,lo))
(defmacro rdna-smem-base (lo) `(* 2 (ldb (byte 6 0) ,lo)))
(defmacro rdna-smem-dst (lo) `(ldb (byte 7 6) ,lo))
(defun rdna-smem-offset (hi sgpr)
  "the byte offset of the SMEM whose second dword is HI: OFFSET plus the SGPR SOFFSET (SGPR_NULL none)"
  (declare (type u32 hi) (type (simple-array (unsigned-byte 32) (128)) sgpr))
  (let ((so (ldb (byte 7 25) hi)))
    (wrap 32 (+ (sext 21 (ldb (byte 21 0) hi)) (if (= so 125) 0 (aref sgpr so))))))

;; VOP3 [RDNA1ISA] 13.3.4
(defmacro rdna-vop3-op (lo) `(ldb (byte 10 16) ,lo))
(defmacro rdna-vop3-clamp (lo) `(ldb (byte 1 15) ,lo))

;; MTBUF [RDNA1ISA] 13.6.1: OP [18:16] and HI OP_HI [21], FORMAT [25:19]
(defmacro rdna-mtbuf-op (lo hi) `(logior (ldb (byte 3 16) ,lo) (ash (ldb (byte 1 21) ,hi) 3)))
(defmacro rdna-mtbuf-fmt (lo) `(rdna-buf-fmt (ldb (byte 7 19) ,lo)))
(defmacro rdna-vsharp-fmt (v3) `(rdna-buf-fmt (ldb (byte 7 12) ,v3)))

;; GCN's buffer pair (DATA_FORMAT [3:0], NUM_FORMAT [6:4]) of a FORMAT (src/isa/rdna/desc.lisp)
(defmacro rdna-buf-fmt (f)
  `(let ((d (rdna-desc-format ,f)))
     (logior (ldb (byte 4 0) d) (ash (ldb (byte 3 8) d) 4))))

(defun rdna-tsharp-size (sgpr r i)
  "the T# in SGPRs R..R+7's level 0 size I (0 width, 1 height, 2 depth or slices, 3 levels)"
  (declare (type (simple-array (unsigned-byte 32) (128)) sgpr) (type u32 r i))
  (let ((t1 (aref sgpr (+ r 1))) (t2 (aref sgpr (+ r 2))) (t3 (aref sgpr (+ r 3))) (t4 (aref sgpr (+ r 4))))
    (declare (type u32 t1 t2 t3 t4))
    (let ((ty (ldb (byte 4 28) t3)))
      (case i
        (0 (+ 1 (logior (ldb (byte 2 30) t1) (ash (ldb (byte 12 0) t2) 2))))
        (1 (if (or (= ty 8) (= ty 12)) 1 (+ 1 (ldb (byte 14 14) t2))))
        (2 (if (or (= ty 10) (= ty 12) (= ty 13))
               (+ 1 (- (ldb (byte 13 0) t4) (if (= ty 10) 0 (min (ldb (byte 13 0) t4) (ldb (byte 13 16) t4)))))
               1))
        (otherwise (+ 1 (- (ldb (byte 4 16) t3) (min (ldb (byte 4 16) t3) (ldb (byte 4 12) t3)))))))))
