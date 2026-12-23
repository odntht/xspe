;;;; window.lisp - VU1's registers as VU0's data memory has them: 64 quadwords from byte address 4000h.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Quadword N of the window [PCSX2] (VUops.cpp, GET_VU_MEM; VU.h, the registers' order):
;;;;   0-31   VF0 to VF31 (VF0 reads 0 0 0 1.0 and is not written)
;;;;   32-47  VI0 to VI15, in lane x's low 16 bits (VI0 reads 0 and is not written)
;;;;   48-63  the control registers by CFC2's numbers, in lane x: 16 status, 17 MAC, 18 clipping, 20 R, 21 I, 22 Q,
;;;;          23 P, 26 TPC (in pairs)
;;;; Not seen on a console yet, so taken as nothing: what lanes y, z and w of a VI or a control register give (0
;;;; here), and the registers of 48-63 not named above: a read gives 0 and a write is lost, each counted as unknown.
;;;; The machine binds the two functions to its VU1 (isa.mips's VU0-WINDOW-READ and VU0-WINDOW-WRITE,
;;;; src/sys/ps2/vu.lisp). VU1 is between two programs then: its program runs to its end when it is started.

(in-package :isa.vu)

(declaim (type (unsigned-byte 64) *vu-window-reads* *vu-window-writes* *vu-window-status* *vu-window-unknown*))
(defparameter *vu-window-reads* 0 "reads of the window")
(defparameter *vu-window-writes* 0 "writes of the window")
(defparameter *vu-window-status* 0 "reads of status among them")
(defparameter *vu-window-unknown* 0 "accesses of a register this file does not know")

;; An hle build's recompiler may leave status out (the weakening VU-STATUS, src/isa/vu/state.lisp). Its sticky bits are
;; then gone for good, so a read of it here has no right answer any more, and the machine stops the run
(declaim (type (unsigned-byte 8) *vu-status-gone*))
(defparameter *vu-status-gone* 0 "1: a program ran whose blocks left status out")

(defun vu-window-read (u n)
  "the quadword N (0-63) of the window on the unit U"
  (declare (type vu u) (type (unsigned-byte 8) n))
  (setq *vu-window-reads* (wrap 64 (+ *vu-window-reads* 1)))
  (when (= n 48) (setq *vu-window-status* (wrap 64 (+ *vu-window-status* 1))))
  (let ((v 0))
    (declare (type (unsigned-byte 128) v))
    (cond ((= n 0) (setq v #x3F800000000000000000000000000000))
          ((< n 32) (setq v (aref (vu-vf u) n)))
          ((= n 32) nil)
          ((< n 48) (setq v (aref (vu-vi u) (- n 32))))
          (t (case (- n 32)
               (16 (setq v (vu-status u)))
               (17 (setq v (vu-mac u)))
               (18 (setq v (vu-clip u)))
               (20 (setq v (vu-r u)))
               (21 (setq v (vu-i u)))
               (22 (setq v (vu-q u)))
               (23 (setq v (vu-preg u)))
               (26 (setq v (ash (vu-tpc u) -3)))
               (t (setq *vu-window-unknown* (wrap 64 (+ *vu-window-unknown* 1)))))))
    v))

(defun vu-window-write (u n dest v)
  "the lanes DEST (bit 3 x .. bit 0 w) of V into the quadword N (0-63) of the window on the unit U"
  (declare (type vu u) (type (unsigned-byte 8) n dest) (type (unsigned-byte 128) v))
  (setq *vu-window-writes* (wrap 64 (+ *vu-window-writes* 1)))
  (let ((x (ldb (byte 32 0) v)))
    (declare (type (unsigned-byte 32) x))
    (cond ((or (= n 0) (= n 32)) nil)
          ((< n 32)
           (let ((o (aref (vu-vf u) n)))
             (declare (type (unsigned-byte 128) o))
             (dotimes (l 4)
               (when (logbitp (- 3 l) dest)
                 (setq o (dpb (ldb (byte 32 (* 32 l)) v) (byte 32 (* 32 l)) o))))
             (setf (aref (vu-vf u) n) o)))
          ;; the rest is in lane x
          ((not (logbitp 3 dest)) nil)
          ((< n 48) (setf (aref (vu-vi u) (- n 32)) (ldb (byte 16 0) x)))
          (t (case (- n 32)
               (16 (setf (vu-status u) (ldb (byte 12 0) x)))
               (17 (setf (vu-mac u) (ldb (byte 16 0) x)))
               (18 (setf (vu-clip u) (ldb (byte 24 0) x)))
               (20 (setf (vu-r u) (logior #x3F800000 (ldb (byte 23 0) x))))
               (21 (setf (vu-i u) x))
               (22 (setf (vu-q u) x))
               (23 (setf (vu-preg u) x))
               (t (setq *vu-window-unknown* (wrap 64 (+ *vu-window-unknown* 1))))))))
  nil)
