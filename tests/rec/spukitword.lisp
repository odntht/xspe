;;;; spukitword.lisp - random words of the RSP's that the kit's writer for the SPU takes (spukit.lisp, spuprog.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *spu-kit-seed* 1)
  (defun spu-kit-random () (setq *spu-kit-seed* (ldb (byte 31 0) (+ (* *spu-kit-seed* 1103515245) 12345))) (ldb (byte 16 12) *spu-kit-seed*))
  (defun spu-kit-word (isa insn &optional (tries 200))
    "a random word of INSN's that its emitter takes, or nil after TRIES: its fields small in a third, so that registers meet"
    (dotimes (k tries nil)
      (let ((w (insn-match insn)))
        (loop for (nil pos width) in (insn-fields insn)
              do (setq w (logior w (ash (ldb (byte width 0) (if (= 0 (mod (spu-kit-random) 3)) (mod (spu-kit-random) 4) (logior (ash (spu-kit-random) 16) (spu-kit-random)))) pos))))
        (when (and (eq (word-insn isa w) insn) (progn (rsp-spu-start) (rsp-spu-native w nil))) (return w))))))
