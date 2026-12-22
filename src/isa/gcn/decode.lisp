;;;; decode.lisp - the GCN decoder, from the formats' encodings and the opcodes (load after gen/).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.gcn)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun gcn-formats-by-encoding ()
    "the formats, the widest ENCODING first (SOPK's 4 bits before SOP2's 2: a word matches the most
     specific)"
    (stable-sort (copy-list (gcn-format-list)) #'> :key (lambda (f) (second (gcnf-encoding f))))))

(defmacro define-gcn-decoder ()
  (let ((fmts (gcn-formats-by-encoding)))
    `(progn
       (defun gcn-format-of (lo)
         "the index of the format of the instruction whose first dword is LO, or -1"
         (declare (type u32 lo))
         (cond ,@(mapcar (lambda (f)
                           (destructuring-bind (pos w v) (gcnf-encoding f)
                             `((= (ldb (byte ,w ,pos) lo) ,v) ,(gcnf-index f))))
                         fmts)
               (t -1)))
       (defun gcn-insn-size (lo)
         (declare (type u32 lo))
         (case (gcn-format-of lo)
           ,@(mapcar (lambda (f) `(,(gcnf-index f) ,(floor (gcnf-width f) 32))) fmts)
           (otherwise 1)))
       (defun gcn-decode (lo hi)
         (declare (type u32 lo hi) (ignorable hi))
         (let ((w (logior lo (ash hi 32))))
           (declare (type u64 w))
           (case (gcn-format-of lo)
             ,@(mapcar
                (lambda (f)
                  (let ((op (assoc "OP" (gcnf-fields f) :key #'symbol-name :test #'string=))
                        ;; the formats of the same ENCODING (VOP3a and VOP3b) share one opcode space
                        (ops (remove-if-not (lambda (o)
                                              (equal (gcnf-encoding (find-gcn-format (gcno-format o))) (gcnf-encoding f)))
                                            (gcn-op-list))))
                    `(,(gcnf-index f)
                      (case ,(if op `(ldb (byte ,(third op) ,(second op)) w) 0)
                        ,@(mapcar (lambda (o) `(,(gcno-opcode o) ,(gcno-index o)))
                                  (remove-duplicates ops :key #'gcno-opcode :from-end t))
                        (otherwise -1)))))
                fmts)
             (otherwise -1))))
       ;; the opcode's name (one string per opcode: 1182 of them, which ctil's lowering of the PS4
       ;; machine takes since its GC fix, 2bd14e9)
       (defun gcn-say-op (index)
         (declare (type (signed-byte 32) index))
         (case index
           ,@(mapcar (lambda (o) `(,(gcno-index o) (host-write-string ,(string-downcase (symbol-name (gcno-name o))))))
                     (gcn-op-list))
           (otherwise (host-write-string "?")))
         nil))))

(declaim (notinline gcn-say-op))
(define-gcn-decoder)

;;; ---- fields of the families and of a descriptor, for the shader translator (src/isel/amdgrv.lisp) -----

;; SMRD [AMDCI] 13.4: OFFSET [7:0], IMM [8], SBASE [14:9] (even SGPR / 2), SDST [21:15], OP [26:22]
(defmacro gcn-smem-op (lo) `(ldb (byte 5 22) ,lo))
(defmacro gcn-smem-base (lo) `(* 2 (ldb (byte 6 9) ,lo)))
(defmacro gcn-smem-dst (lo) `(ldb (byte 7 15) ,lo))
(defun gcn-smem-offset (lo literal sgpr)
  "the byte offset of the SMRD LO: IMM's dwords, the literal (OFFSET 255), or the SGPR OFFSET names"
  (declare (type u32 lo literal) (type (simple-array (unsigned-byte 32) (128)) sgpr))
  (if (= (ldb (byte 1 8) lo) 1) (* 4 (ldb (byte 8 0) lo))
      (if (= (ldb (byte 8 0) lo) 255) literal (aref sgpr (ldb (byte 8 0) lo)))))

;; VOP3a/b [AMDCI] 13.3.3: VDST [7:0], ABS [10:8] (VOP3b: SDST [14:8]), CLAMP [11], OP [25:17]
(defmacro gcn-vop3-op (lo) `(ldb (byte 9 17) ,lo))
(defmacro gcn-vop3-clamp (lo) `(ldb (byte 1 11) ,lo))

;; MTBUF [AMDCI] 13.6: OP [18:16], DFMT [22:19], NFMT [25:23]; V# word 3 (8.1.5): NUM_FORMAT [14:12], DATA_FORMAT [18:15]
(defmacro gcn-mtbuf-op (lo hi) (declare (ignore hi)) `(ldb (byte 3 16) ,lo))
(defmacro gcn-mtbuf-fmt (lo) `(logior (ldb (byte 4 19) ,lo) (ash (ldb (byte 3 23) ,lo) 4)))
(defmacro gcn-vsharp-fmt (v3) `(logior (ldb (byte 4 15) ,v3) (ash (ldb (byte 3 12) ,v3) 4)))

(defun gcn-tsharp-size (sgpr r i)
  "the T# in SGPRs R..R+7's level 0 size I (0 width, 1 height, 2 depth or slices, 3 levels) [AMDCI] 8.2.5"
  (declare (type (simple-array (unsigned-byte 32) (128)) sgpr) (type u32 r i))
  (let ((t2 (aref sgpr (+ r 2))) (t3 (aref sgpr (+ r 3))) (t4 (aref sgpr (+ r 4))) (t5 (aref sgpr (+ r 5))))
    (declare (type u32 t2 t3 t4 t5))
    (let ((ty (ldb (byte 4 28) t3)))
      (case i
        (0 (+ 1 (ldb (byte 14 0) t2)))
        (1 (if (or (= ty 8) (= ty 12)) 1 (+ 1 (ldb (byte 14 14) t2))))
        (2 (cond ((= ty 10) (+ 1 (ldb (byte 13 0) t4)))
                 ((or (= ty 12) (= ty 13))
                  (+ 1 (- (ldb (byte 13 13) t5) (min (ldb (byte 13 13) t5) (ldb (byte 13 0) t5)))))
                 (t 1)))
        (otherwise (+ 1 (- (ldb (byte 4 16) t3) (min (ldb (byte 4 16) t3) (ldb (byte 4 12) t3)))))))))
