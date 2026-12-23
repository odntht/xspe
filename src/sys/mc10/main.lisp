;;;; main.lisp - TRS-80 MC-10 Micro Color Computer as an executable kit.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.mc10.main
  (:use :cl :core :lib :isa.m6800 :sys.mc10 :run))

(in-package :sys.mc10.main)

(declaim (type u64 *opt-hash*))
(defparameter *opt-hash* 0)

(define-machine-options "IMAGE: an MC10 binary (magic MC10 + load addr) or raw 8 KiB System ROM"
  (:number "--frame-hash" *opt-hash* "N" "print a hash of the screen every N frames (default 0: never)"))

(define-state :packages (:sys.mc10))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3)
        *hash-every* *opt-hash*)
  nil)

(defun virtual-usec () (mc10-clock-usec))
(defun machine-size () (mc10-size))
(define-machine-counters :frames *frames* :insns *insns* :clock (virtual-usec) :loaded ((apply-options) (mc10-line 0)))

(defun machine-peek (address)
  "big-endian 32-bit peek at ADDRESS in MC-10 64 KiB space"
  (declare (type u32 address))
  (let ((a (logand address #xFFFF)))
    (declare (type u16 a))
    (logior (ash (mc10-read8 a) 24)
            (ash (mc10-read8 (wrap 16 (+ a 1))) 16)
            (ash (mc10-read8 (wrap 16 (+ a 2))) 8)
            (mc10-read8 (wrap 16 (+ a 3))))))

(defun machine-boot ()
  (apply-options)
  (let ((r (mc10-load *opt-image*)))
    (when (= r 0) (mc10-power-on 0))
    r))

(defun machine-open ()
  (present:present-video-mode 256 192 4 3)
  0)

(defun machine-run (until)
  (declare (type u64 until) (ignore until))
  (setq *frame-limit* (wrap 64 (+ *frames* 1)) *insn-limit* *opt-insns* *mc10-stop* 0)
  (mc10-run)
  (if (= *mc10-stop* 2) +run-fault+ +run-go+))

(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*)
       " line " (udec *scanline*) " pc " (hex (m6800-pc *cpu*) 4))
  nil)

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (let ((virtual (virtual-usec)))
    (say 0 "run: instructions " (udec *insns*) ", cycles " (udec *cycles*)
         ", frames " (udec *frames*) ", pc " (hex (m6800-pc *cpu*) 4))
    (say-run-times virtual real-us *frames* *insns*))
  nil)

(define-machine-entry)
