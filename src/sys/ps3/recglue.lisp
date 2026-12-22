;;;; recglue.lisp - the PS3 entry's uses of the recompiler (src/rec), with norec.lisp in their place in a
;;;; build whose guests run in their interpreters only (XSPE_MACHINE_INTERP).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.ps3.rec
  (:use :cl :core :lib)
  (:export #:ps3-rec-built #:ps3-rec-options #:ps3-spu-rec-on #:ps3-spu-lockstep-on #:ps3-rec-reset
           #:ps3-rec-status #:ps3-rec-summary #:ps3-rec-lockstep-summary))

(in-package :sys.ps3.rec)

;; a build may recompile the PPU and interpret the SPUs: its host has the PPU's pair and not the SPU's (A64's)
(defmacro with-spu-rec (form &optional else)
  "FORM where the build recompiles the SPUs (the SPU has a register map onto the host, src/rec/spu<host>m.lisp,
   which loads before this), else ELSE"
  (if (assoc :spu rec::*rec-regmaps*) form else))

(defun ps3-rec-options (ppu spu lockstep)
  "the PPU recompiled when PPU is 1, the SPUs when SPU is 1, each SPU block checked when LOCKSTEP is 1"
  (declare (type u8 ppu spu lockstep))
  (setq rec:*rec-enabled* ppu)
  (with-spu-rec (progn (setq rec::*spu-rec-enabled* spu)
                       (rec::spu-rec-set-lockstep lockstep)))
  nil)

;; 1 when the build has the recompiler
(defun ps3-rec-built () 1)
(defun ps3-spu-rec-on () (with-spu-rec (if (= rec::*spu-rec-enabled* 0) 0 1) 0))
(defun ps3-spu-lockstep-on () (with-spu-rec (if (= rec::*spu-rec-lockstep* 0) 0 1) 0))
(defun ps3-rec-reset () (rec:rec-reset) nil)

(defun ps3-rec-status ()
  "the code cache's part of the control mode's status line: KiB in use (the PPU's blocks are found by address,
   the SPUs' by content), KiB made since the boot, blocks in the PPU's table, the SPUs' translations, resets,
   the SPUs' epochs"
  (say-on 0 " code KiB " (udec (floor (rec::host-code-used) 1024))
          " ppu " (udec (floor (aref rec::*rec-used-by* rec::+rec-by-address+) 1024))
          " spu " (udec (floor (aref rec::*rec-used-by* rec::+rec-by-content+) 1024))
          " made ppu " (udec (floor (aref rec::*rec-made-by* rec::+rec-by-address+) 1024))
          " spu " (udec (floor (aref rec::*rec-made-by* rec::+rec-by-content+) 1024))
          " ppu blocks " (udec rec::*rec-held*) " spu blocks " (udec (with-spu-rec rec::*lcode-blocks* 0))
          " resets " (udec rec:*rec-resets*) " spu epochs " (udec (rec::lcode-bumps))))

(defun ps3-rec-summary ()
  "the run summary's lines of the recompiler"
  (say-on 1 "run: blocks " (udec rec:*rec-blocks*) ", entered " (udec (rec:rec-entered))
          ", went on through links " (udec (rec:rec-linked))
          ", native " (udec rec:*rec-native*) ", interpreted " (udec rec:*rec-fallback*)
          ", code cache full " (udec rec:*rec-resets*))
  (when (> rec::*rec-devirt-exits* 0)
    (say-on 1 ", devirt " (udec rec::*rec-devirt-exits*)))
  (when (>= *fmt-verbose* 1) (host-newline))
  (say 1 "run: instructions in blocks " (udec (rec:rec-ran)) ", native " (udec (rec:rec-ran-native)))
  (when (>= *fmt-verbose* 1) (rec::rec-say-cache))
  (unless (= rec::*rec-overruns* 0)
    (say 0 "run: instructions interpreted for want of scratch registers " (udec rec::*rec-overruns*)))
  (unless (= rec:*rec-lock-waits* 0)
    (say 1 "run: translations that waited for another thread's " (udec rec:*rec-lock-waits*)))
  (with-spu-rec
    (unless (= (rec::lcode-entered) 0)
      (say 1 "run: spu blocks " (udec rec::*lcode-blocks*) ", found by content " (udec (rec::lcode-found))
           ", new epochs " (udec (rec::lcode-bumps)) ", entered " (udec (rec::lcode-entered))
           ", instructions in them " (udec (rec::lcode-ran)) ", natively " (udec (rec::lcode-ran-native)))))
  nil)

(defun ps3-rec-lockstep-summary ()
  "the SPU lockstep's line, when it ran"
  (with-spu-rec
    (unless (= rec::*spu-rec-lockstep* 0)
      (say 0 "run: spu lockstep: blocks checked " (udec rec::*spu-rec-checked*)
           " (" (udec rec::*spu-rec-calls*) " up to a call into the machine)"
           ", mismatches " (udec rec::*spu-rec-mismatches*) ", stale " (udec (rec::lcode-stale-count)))))
  nil)
