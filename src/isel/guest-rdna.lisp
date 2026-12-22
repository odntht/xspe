;;;; guest-rdna.lisp - RDNA (gfx10) guest decoder, NGG, and scalar-walk semantics for core:grv.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; RDNA (gfx10, src/isa/rdna, the PS5's shader ISA) as amdgrv.lisp reads an
;;;; instruction where it differs from GCN ([RDNA1ISA] chapter 13, [RDNA2ISA],
;;;; Mesa's gfx10-rsrc.json [MESARSRC]).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)  ; amdgrv.lisp names them as a build without RDNA reads them too
  (import '(isa.rdna:*rdna-amd-families* isa.rdna:rdna-gfmt isa.rdna:rdna-sdwa-p isa.rdna:rdna-dpp-p isa.rdna:rdna-opsel-p
            isa.rdna:rdna-sdwa-src isa.rdna:rdna-sdwa-mods isa.rdna:rdna-sdwa-sdst isa.rdna:rdna-sdwa-ok
            isa.rdna:rdna-smem-op isa.rdna:rdna-smem-base isa.rdna:rdna-smem-dst isa.rdna:rdna-smem-offset isa.rdna:rdna-vop3-op
            isa.rdna:rdna-vop3-clamp isa.rdna:rdna-mtbuf-op isa.rdna:rdna-mtbuf-fmt isa.rdna:rdna-vsharp-fmt isa.rdna:rdna-tsharp-size)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *guest-rdna-loaded* t)
  (defun rdna-grv-sem-ops (fmts)
    "(index name width body) of every RDNA opcode with semantics in a family of FMTS (lower-case strings)"
    (loop for e in (isa.rdna::rdna-encodings) for i from 0
          for sem = (isa.rdna:find-rdna-sem (first e))
          when (and sem (member (string-downcase (string (second e))) fmts :test #'string=))
            collect (list i (first e) (isa.rdna::rdnas-width sem) (isa.rdna::rdnas-body sem))))
  (defun rdna-grv-clamp-body (name) (isa.rdna::rdna-clamp-body name))
  (defun rdna-grv-clamp-idle-p (name) (isa.rdna::rdna-clamp-idle-p name))
  (defun rdna-grv-mentions (form name)
    (cond ((symbolp form) (string= (symbol-name form) name))
          ((consp form) (or (rdna-grv-mentions (car form) name) (rdna-grv-mentions (cdr form) name)))
          (t nil))))

(defmacro define-rdna-afmt ()
  (let ((b (loop for e in (isa.rdna::rdna-encodings) for i from 0
                 when (or (string-equal (string (second e)) "vop3b")
                          (and (string-equal (string (second e)) "vop2") (search "_CO_CI_" (string-upcase (string (first e))))))
                   collect i)))
    `(progn
       (defun rdna-vop3b-p (op)
         "1 when the VOP3 form of opcode index OP is VOP3B (an SDST of carries)"
         (declare (type s32 op))
         (case op (,b 1) (otherwise 0)))
       (defun rdna-afmt (lo hi)
         "the shared family (GFMT) of the RDNA instruction LO HI, 255 for none"
         (declare (type u32 lo hi))
         (let ((f (case (isa.rdna::rdna-format-of lo)
                    ,@(loop for f in *rdna-amd-families* for i from 0
                            for r = (and (find (symbol-name f) (isa.rdna::rdna-formats) :key #'first :test #'string-equal)
                                         (isa.rdna::rdna-format-index (symbol-name f)))
                            when r collect `(,r ,i))
                    (otherwise 255))))
           (declare (type u32 f))
           (if (and (= f (rdna-gfmt vop3a)) (= (rdna-vop3b-p (isa.rdna:rdna-decode lo hi)) 1)) (rdna-gfmt vop3b) f))))))
(define-rdna-afmt)

(defun rdna-tail-word (at lo hi)
  "the dword after the family's own of the instruction at AT (LO HI): its literal, SDWA's or DPP's word; 0 for none"
  (declare (type u32 at lo hi))
  (let ((n (isa.rdna:rdna-insn-dwords lo hi)) (b (isa.rdna::rdna-format-dwords (isa.rdna::rdna-format-of lo))))
    (declare (type u32 n b))
    (if (> n b) (mem-read 32 (+ at (* 4 (- n 1))) :le) 0)))

;;; ---- walk helpers and NGG start --------------------------------------------------------------------

(defun rdna-valu-sdst (f lo tail)
  "the SGPR (pair) the vector instruction F LO writes, 255 for none"
  (declare (type u32 f lo tail))
  (cond ((= f (rdna-gfmt vopc)) (if (= (rdna-sdwa-p f lo) 1) (rdna-sdwa-sdst f lo tail) 106))
        ((= f (rdna-gfmt vop2)) (let ((o (ldb (byte 6 25) lo))) (if (and (>= o 40) (<= o 42)) 106 255)))
        ((= f (rdna-gfmt vop1)) (if (= (ldb (byte 8 9) lo) 2) (ldb (byte 8 17) lo) 255))
        ((= f (rdna-gfmt vop3b)) (ldb (byte 7 8) lo))
        ((= f (rdna-gfmt vop3a)) (let ((o (rdna-vop3-op lo))) (if (or (< o 256) (= o 864) (= o #x182)) (ldb (byte 8 0) lo) 255)))
        (t 255)))

(defmacro define-rdna-salu-info ()
  (let ((cases nil))
    (dolist (o (rdna-grv-sem-ops '("sop2" "sop1" "sopk" "sopc")))
      (destructuring-bind (i name width body) o
        (declare (ignore name))
        (when (isa.rdna::rdna-alu-sem-p body)
          (push `(,i ,(logior 1 (if (= width 64) 2 0) (if (rdna-grv-mentions body "RDNA-SET-SCC") 4 0)
                              (if (rdna-grv-mentions body "RDNA-SCC") 8 0) (if (rdna-grv-mentions body "RDNA-EXEC") 16 0)
                              (if (rdna-grv-mentions body "RDNA-SET-EXEC") 32 0) (if (rdna-grv-mentions body "RDNA-VCC") 64 0)))
                cases))))
    `(defun rdna-salu-info (op)
       "the scalar opcode index OP's semantics bitmask: 1 has sem, 2 64-bit, 4 writes SCC, 8 reads SCC, 16 reads EXEC, 32 writes EXEC, 64 reads VCC"
       (declare (type s32 op))
       (case op ,@(nreverse cases) (otherwise 0)))))
(define-rdna-salu-info)

(defun rdna-ngg-walk-start (sgpr nuser)
  "the NGG vertex stage's SGPRs before the walk: NUSER user SGPRs move to s8 on, s3 merged wave info"
  (declare (type (simple-array (unsigned-byte 32) (128)) sgpr) (type u32 nuser))
  (let ((i nuser))
    (declare (type u32 i))
    (loop while (> i 0) do (setq i (- i 1)) (setf (aref sgpr (+ 8 i)) (aref sgpr i))))
  (dotimes (i 8) (setf (aref sgpr i) 0))
  (setf (aref sgpr 2) (ash 64 12) (aref sgpr 3) (logior 64 (ash 64 8) (ash 1 28)))
  nil)

(defmacro rdna-ngg-start (x index nuser)
  `(progn
     (dotimes (i ,nuser) (ag-write-sgpr ,x (+ 8 i) (ag-table ,x i)))
     (ag-write-sgpr ,x 2 (ag-c (ash 64 12)))
     (ag-write-sgpr ,x 3 (ag-c (logior 64 (ash 64 8) (ash 1 28))))
     (ag-write-sgpr ,x 126 (ag-c 1))
     (ag-write-vgpr ,x 5 ,index)
     (ag-write-vgpr ,x 8 (ag-c 0))
     nil))

(defmacro define-rdna-walk-salu ()
  `(define-amd-walk gw-salu-rdna "RDNA-" :isa.rdna rdna-grv-sem-ops isa.rdna::rdna-alu-sem-p 0))

(defun rdna-decode* (lo hi) (declare (type u32 lo hi)) (isa.rdna:rdna-decode lo hi))
(defun rdna-dwords* (lo hi) (declare (type u32 lo hi)) (isa.rdna:rdna-insn-dwords lo hi))
