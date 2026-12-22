;;;; fkref.lisp - the judge of tests/grv/kernels.lisp's float kernels on the Adreno: each lane against the flushed meaning, a line per kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; ir3 flushes f32 denormals (Liz's (a), 09/12): a float primitive reads a subnormal operand as a zero of its sign
;;;; and writes a subnormal result as one. The flushed meaning of a kernel is its kind built the way grvadreno.lisp
;;;; builds it (a planned primitive, or grvexp.lisp's expansion over them), each primitive GRV-FOLD's with its
;;;; operands and result flushed. Every lane must be the flushed meaning, or for fdiv and frcp, which the chip makes
;;;; with its rcp, within that instruction's bound of it (rcpbound.lisp; such lanes are counted); the lanes unlike the
;;;; exact meaning are counted to show what the flush moves. grvfk.lisp prints the lines on the guest Adreno,
;;;; grvkdev.lisp on a device: the same lines are the hardware doing what alu.lisp's semantics say.

(in-package :present)

(declaim (type (simple-array u32 (1000)) *afk-got*))
(defvar *afk-got* (make-array 1000 :element-type 'u32 :initial-element 0) "the words a run of a float kernel left")

(defun afk-daz (x)
  "X read as ir3 reads an f32: a subnormal as a zero of its sign"
  (declare (type u32 x))
  (if (and (= (logand x #x7F800000) 0) (/= (logand x #x7FFFFF) 0)) (logand x #x80000000) x))

(defun afk-fold (kind a b c)
  "GRV-FOLD's word of KIND, FFFFFFFFh where it is undefined"
  (declare (type u32 kind a b c))
  (let ((v (isel::grv-fold kind a b c)))
    (declare (type u64 v))
    (if (= v 0) #xFFFFFFFF (wrap 32 v))))

(defun afk-flushed (k w)
  "lane W's word of float kernel K by the flushed meaning"
  (declare (type u32 k w))
  (let* ((a (aref *grvk-fops* (* 3 w))) (b (aref *grvk-fops* (+ (* 3 w) 1))) (c (aref *grvk-fops* (+ (* 3 w) 2)))
         (da (afk-daz a)) (db (afk-daz b)) (dc (afk-daz c)) (kind (grvk-fkind k)))
    (declare (type u32 a b c da db dc kind))
    (cond ((<= k 1) (afk-daz (afk-fold kind da db 0)))
          ((<= k 4) (afk-daz (afk-fold kind da 0 0)))
          ((or (<= k 7) (= k 14)) (afk-fold kind da db 0))
          ;; fmad: fadd(fmul a b, c)
          ((= k 8) (afk-daz (afk-fold (grvk-fkind 0) (afk-daz (afk-fold (grvk-fkind 1) da db 0)) dc 0)))
          ;; fdiv (ad-fdiv): mul.f(rcp(b), a) with flushed inputs/outputs
          ((= k 9) (afk-daz (afk-fold (grvk-fkind 1) (afk-daz (afk-fold (grvk-fkind 12) db 0 0)) da 0)))
          ;; frcp: SFU rcp(a) with flushed input/output
          ((= k 12) (afk-daz (afk-fold kind da 0 0)))
          ;; fmin2, fmax2: a select on flt, the operand's word as it is
          ((= k 10) (if (= (afk-fold (grvk-fkind 5) db da 0) 1) b a))
          ((= k 11) (if (= (afk-fold (grvk-fkind 5) da db 0) 1) b a))
          ;; ffract: fadd(a, -ffloor a)
          (t (afk-daz (afk-fold (grvk-fkind 0) da (afk-daz (logxor (afk-daz (afk-fold (grvk-fkind 2) da 0 0)) #x80000000))
                                0))))))

(defun afk-near-p (k w v)
  "1 when V, lane W's word of float kernel K, is a quotient within the reciprocal's bound"
  (declare (type u32 k w v))
  (let ((a (aref *grvk-fops* (* 3 w))) (b (aref *grvk-fops* (+ (* 3 w) 1))))
    (declare (type u32 a b))
    (cond ((= k 9) (rcpb-quotient-p v a b))
          ((= k 12) (rcpb-quotient-p v #x3F800000 a))
          (t 0))))

(defun afk-line (k)
  "float kernel K's line from *AFK-GOT*: the checksum of its words (each the last rotated left 5, xor the word), the
   lanes unlike the flushed meaning (and the first of them), the quotients within the reciprocal's bound of it, the
   lanes unlike the exact meaning -> 1 when every lane is the flushed meaning or such a quotient"
  (declare (type u32 k))
  (let ((sum 0) (unf 0) (near 0) (une 0) (first +grvk-flanes+))
    (declare (type u32 sum unf near une first))
    (dotimes (w +grvk-flanes+)
      (let ((v (aref *afk-got* w)) (f (afk-flushed k w)) (e (grvk-fexact k w)))
        (declare (type u32 v f e))
        (setq sum (logxor (wrap 32 (logior (ash sum 5) (ash sum -27))) v))
        (unless (= v f)
          (if (= (afk-near-p k w v) 1)
              (setq near (+ near 1))
              (progn (setq unf (+ unf 1))
                     (when (= first +grvk-flanes+) (setq first w)))))
        (unless (or (= e #xFFFFFFFF) (= v e)) (setq une (+ une 1)))))
    (grvk-fsay k)
    (host-write-string ": checksum ") (host-write-hex sum 8)
    (host-write-string ", unlike the flushed meaning ") (host-write-udec unf)
    (when (< first +grvk-flanes+)
      (host-write-string " (lane ") (host-write-udec first) (host-write-string ": ") (host-write-hex (aref *afk-got* first) 8)
      (host-write-string " against ") (host-write-hex (afk-flushed k first) 8) (host-write-string ")"))
    (when (> near 0)
      (host-write-string ", within the reciprocal's bound of it ") (host-write-udec near))
    (host-write-string ", unlike the exact meaning ") (host-write-udec une) (host-newline)
    (if (= unf 0) 1 0)))
