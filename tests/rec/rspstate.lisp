;;;; rspstate.lisp - the RSP's state as the bytes that a kit's C has for it, for the tests that run the RSP elsewhere.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The struct MIPS (src/isa/mips/state.lisp) up to the last field of the RSP's, each field at its natural alignment, its
;;;; bytes big-endian as on the PPU. What a run of the RSP reads or writes of it lies in two pieces (*RSP-STATE-SEEN*).

(in-package :isa.mips)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rsp-state-fields*
    '((gpr 8 32) (gprhi 8 32) (hi 8) (lo 8) (hi1 8) (lo1 8) (sa 4) (pc 4) (npc 4) (nnpc 4) (bd 1) (jmp 1) (ldr 1) (ldv 8)
      (cop0 4 32) (fpr 4 32) (fcr31 4) (facc 4) (cop2d 4 32) (cop2c 4 32) (vf 4 128) (exc 1) (lfr 1) (lfv 8) (bt 1)
      (cpcond0 1) (cop0x 4 16) (tlb 4 192) (vacc 4 4) (rspvr 16 32) (rspacch 16) (rspaccm 16) (rspaccl 16) (rspvco 2)
      (rspvcc 2) (rspvce 1) (rspdivin 2) (rspdivout 2) (rspdph 1))
    "(field bytes [elements]), in the struct's order")
  (defparameter *rsp-state-offsets*
    (let ((at 0))
      (loop for (name bytes n) in *rsp-state-fields*
            do (setq at (* bytes (ceiling at bytes)))
            collect (list name at bytes n)
            do (incf at (* bytes (or n 1)))))
    "(field offset bytes elements)")
  (defun rsp-state-offset (name) (second (assoc name *rsp-state-offsets*))))

(defparameter *rsp-state-seen* '((#x000 . #x240) (#x9B0 . #xBF0)) "the pieces of it that the RSP's instructions use")

(defun rsp-state-page (cpu)
  "4096 bytes: CPU's state from its first byte on, 0 behind it"
  (let ((page (make-array 4096 :initial-element 0)))
    (flet ((put (at bytes v) (dotimes (i bytes) (setf (aref page (+ at i)) (ldb (byte 8 (* 8 (- bytes 1 i))) v)))))
      (loop for (name at bytes n) in *rsp-state-offsets*
            for v = (funcall (symbol-function (intern (format nil "MIPS-~A" name) :isa.mips)) cpu)
            do (if n (dotimes (k n) (put (+ at (* k bytes)) bytes (aref v k))) (put at bytes v))))
    page))

(defun rsp-dmem-page ()
  "4096 bytes: DMEM"
  (let ((page (make-array 4096)))
    (dotimes (i 4096 page) (setf (aref page i) (mem-read 8 (+ +rsp-dmem+ i))))))
