;;;; guest-gcn.lisp - GCN (gfx7) guest decoder and scalar-walk semantics for core:grv lowering.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GCN 2 (gfx7, src/isa/gcn, the PS4's shader ISA) as amdgrv.lisp reads an
;;;; instruction: its families mapped onto the shared AMD families (GCN-AFMT),
;;;; its literal, and its semantics for the lane emitter and the scalar walk
;;;; (GCN-GRV-SEM-OPS), from AMD's Sea Islands guide [AMDCI] chapter 13. The
;;;; fields that differ from RDNA are its decoder's (src/isa/gcn/decode.lisp).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)  ; amdgrv.lisp names them as a build without GCN reads them too
  (import '(isa.gcn:gcn-smem-op isa.gcn:gcn-smem-base isa.gcn:gcn-smem-dst isa.gcn:gcn-smem-offset isa.gcn:gcn-vop3-op
            isa.gcn:gcn-vop3-clamp isa.gcn:gcn-mtbuf-op isa.gcn:gcn-mtbuf-fmt isa.gcn:gcn-vsharp-fmt isa.gcn:gcn-tsharp-size)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *guest-gcn-loaded* t)
  (defparameter *gcn-amd-families*
    '(sop2 sopk sop1 sopc sopp smem vop2 vop1 vopc vop3a vop3b vintrp exp mubuf mtbuf mimg ds))
  (defun gcn-grv-sem-ops (fmts)
    "(index name width body) of every GCN opcode with semantics in a family of FMTS (lower-case strings)"
    (loop for o in (isa.gcn::gcn-op-list)
          for sem = (isa.gcn:find-gcn-sem (isa.gcn:gcno-name o))
          when (and sem (member (string-downcase (symbol-name (isa.gcn:gcno-format o))) fmts :test #'string=))
            collect (list (isa.gcn:gcno-index o) (isa.gcn:gcno-name o) (isa.gcn:gcns-width sem) (isa.gcn:gcns-body sem))))
  (defun gcn-grv-format-index (name)
    "the GCN format index of the shared family NAME (SMEM is GCN's SMRD), or nil"
    (let* ((n (if (string= (symbol-name name) "SMEM") "SMRD" (symbol-name name)))
           (f (find n isa.gcn::*gcn-formats* :key (lambda (f) (symbol-name (isa.gcn::gcnf-name f))) :test #'string=)))
      (and f (isa.gcn::gcnf-index f)))))

(defmacro gcn-gfmt (name)
  (or (position (if (string= (symbol-name name) "SMRD") "SMEM" (symbol-name name)) *gcn-amd-families*
                :key #'symbol-name :test #'string=)
      (error "no AMD family ~A" name)))

(defmacro define-gcn-afmt ()
  `(defun gcn-afmt (lo)
     "the shared family (GFMT) of the GCN instruction whose first dword is LO, 255 for none"
     (declare (type u32 lo))
     (case (isa.gcn::gcn-format-of lo)
       ,@(loop for f in *gcn-amd-families* for i from 0
               for g = (gcn-grv-format-index f)
               when g collect `(,g ,i))
       (otherwise 255))))
(define-gcn-afmt)

(defun gcn-literal-of (lo)
  "1 when the instruction whose first dword is LO carries a 32-bit literal after it"
  (declare (type u32 lo))
  (let ((f (gcn-afmt lo)) (s0 (ldb (byte 8 0) lo)) (s1 (ldb (byte 8 8) lo)) (v0 (ldb (byte 9 0) lo)))
    (cond ((or (= f (gcn-gfmt vop2)) (= f (gcn-gfmt vop1)) (= f (gcn-gfmt vopc)))
           (if (or (= v0 255)
                   (and (= f (gcn-gfmt vop2)) (or (= (ldb (byte 6 25) lo) 32) (= (ldb (byte 6 25) lo) 33))))
               1 0))
          ((or (= f (gcn-gfmt sop2)) (= f (gcn-gfmt sopc))) (if (or (= s0 255) (= s1 255)) 1 0))
          ((= f (gcn-gfmt sop1)) (if (= s0 255) 1 0))
          ((= f (gcn-gfmt smrd)) (if (and (= (ldb (byte 1 8) lo) 0) (= (ldb (byte 8 0) lo) 255)) 1 0))
          (t 0))))

(defun gcn-insn-dwords (lo)
  (declare (type u32 lo))
  (+ (isa.gcn:gcn-insn-size lo) (gcn-literal-of lo)))

(defun gcn-literal (at lo)
  "the literal of the instruction at AT whose first dword is LO, 0 for none"
  (declare (type u32 at lo))
  (if (= (gcn-literal-of lo) 1) (mem-read 32 (+ at (* 4 (isa.gcn:gcn-insn-size lo))) :le) 0))

(defmacro define-gcn-walk-salu ()
  `(define-amd-walk gw-salu "GCN-" :isa.gcn gcn-grv-sem-ops isa.gcn:gcn-alu-sem-p 1))

(defun gcn-decode* (lo hi) (declare (type u32 lo hi)) (isa.gcn:gcn-decode lo hi))
