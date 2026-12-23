;;;; spukit.lisp - blocks of the N64's RSP written for the SPU by the kit's own recompiler, as one entry.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The writer is src/rec/rspspu.lisp. The blocks are straight ones of random instructions that it takes, chosen when
;;;; the file is read. The entry writes each block and prints its bytes' number and digest: lowered to C the same code
;;;; must come out as in the evaluator (lower_rec_spukit), where spukitrun.lisp runs it against the RSP's own step.

(in-package :rec)

(defvar *spu-kit-beside* 16 "the longest block that spukitrun.lisp compares with genspu.lisp's program, whose plans are searched word by word")

;;; ---- the blocks ---------------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *spu-kit-seed* 1)
  (defun spu-kit-random () (setq *spu-kit-seed* (ldb (byte 31 0) (+ (* *spu-kit-seed* 1103515245) 12345))) (ldb (byte 16 12) *spu-kit-seed*))
  (defun spu-kit-word (isa insn)
    "a random word of INSN's that its emitter takes, or nil after 200 tries: its fields small in a third, so that registers meet"
    (dotimes (k 200 nil)
      (let ((w (insn-match insn)))
        (loop for (nil pos width) in (insn-fields insn)
              do (setq w (logior w (ash (ldb (byte width 0) (if (= 0 (mod (spu-kit-random) 3)) (mod (spu-kit-random) 4) (logior (ash (spu-kit-random) 16) (spu-kit-random)))) pos))))
        (when (and (eq (word-insn isa w) insn) (progn (rsp-spu-start) (rsp-spu-native w nil))) (return w)))))
  (defun spu-kit-blocks (isa)
    "each instruction that has an emitter three times alone, then blocks of 4, 16 and 48 of them -> ((word ...) ...)"
    (let ((insns nil) (blocks nil))
      (dolist (i (isa-insn-list isa))
        (let ((ws (loop repeat 3 for w = (spu-kit-word isa i) while w collect w)))
          (when ws (push i insns) (dolist (w ws) (push (list w) blocks)))))
      (setq insns (reverse insns))
      (dolist (n '(4 4 4 4 16 16 16 16 48 48 48 48))
        (push (loop repeat n collect (loop for w = (spu-kit-word isa (nth (mod (spu-kit-random) (length insns)) insns)) until w finally (return w))) blocks))
      (reverse blocks))))

(defmacro define-spu-kit-blocks (isa)
  (let* ((blocks (spu-kit-blocks isa)) (sizes (mapcar #'length blocks)) (words (apply #'append blocks)))
    `(progn
       (declaim (type (simple-array u32 (,(length sizes))) *spu-kit-sizes*) (type (simple-array u32 (,(length words))) *spu-kit-words*))
       (defparameter *spu-kit-sizes* (make-array ,(length sizes) :element-type '(unsigned-byte 32) :initial-contents ',sizes))
       (defparameter *spu-kit-words* (make-array ,(length words) :element-type '(unsigned-byte 32) :initial-contents ',words)))))
(define-spu-kit-blocks isa.mips::rsp)

(defconstant +spu-kit-to+ #x00100000 "where in guest memory a block goes")

(defun spu-kit-write (at n behind)
  "IMEM = the N words of *SPU-KIT-WORDS* from AT on, then BREAK, then words made of BEHIND; the block at 0 -> its bytes"
  (declare (type u32 at n behind))
  (dotimes (i 1024)
    (mem-write 32 (+ isa.mips:+rsp-imem+ (* 4 i)) (cond ((< i n) (aref *spu-kit-words* (+ at i))) ((= i n) 13) (t (wrap 32 (* behind (+ i 1)))))))
  (multiple-value-bind (bytes entry) (rsp-spu-write 0 +spu-kit-to+ 65536)
    (declare (type u32 bytes entry))
    (when (/= entry +spu-program+) (host-write-string "no block, or it starts elsewhere") (host-newline))
    bytes))

(defun spu-kit-digest (n)
  "of the N bytes of code"
  (declare (type u32 n))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (dotimes (i (ash n -2) h) (setq h (wrap 64 (* (logxor h (mem-read 32 (+ +spu-kit-to+ (* 4 i)))) #x100000001B3))))))

(defun spu-kit-main ()
  (let ((at 0) (bytes 0) (all #xCBF29CE484222325) (instructions 0) (behind 0))
    (declare (type u32 at bytes instructions behind) (type u64 all))
    (dotimes (b (length *spu-kit-sizes*))
      (let* ((n (aref *spu-kit-sizes* b)) (size (spu-kit-write at n 0)) (digest (spu-kit-digest size)))
        (declare (type u32 n size) (type u64 digest))
        ;; what stands behind the block does not matter
        (let ((again (spu-kit-write at n #x9E3779B1)))
          (declare (type u32 again))
          (when (or (/= again size) (/= (spu-kit-digest again) digest)) (setq behind (+ behind 1))))
        (setq at (+ at n) bytes (+ bytes size) instructions (+ instructions n) all (wrap 64 (* (logxor all digest) #x100000001B3)))
        (when (> n 1)
          (host-write-udec n) (host-write-string " instructions: ") (host-write-udec size) (host-write-string " bytes, digest ") (host-write-hex digest 16) (host-newline))))
    (host-write-udec instructions) (host-write-string " instructions in ") (host-write-udec (length *spu-kit-sizes*))
    (host-write-string " blocks: ") (host-write-udec bytes) (host-write-string " bytes, digest ") (host-write-hex all 16)
    (host-write-string "; other words behind the block change ") (host-write-udec behind) (host-write-string " of them") (host-newline)
    0))

(define-entry spu-kit-entry "main" () (spu-kit-main))
