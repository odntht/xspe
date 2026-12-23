;;;; main.lisp - TRS-80 Color Computer as an executable kit.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.coco.main
  (:use :cl :core :lib :isa.m6809 :dev.io.m6821 :sys.coco :run))

(in-package :sys.coco.main)

(declaim (type u64 *opt-hash*))
(defparameter *opt-hash* 0)

(define-machine-options "IMAGE: a CoCo .BIN chunked binary or Program Pak cartridge ROM"
  (:number "--frame-hash" *opt-hash* "N" "print a hash of the screen every N frames (default 0: never)"))

(define-state :packages (:dev.io.m6821 :sys.coco))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3)
        *hash-every* *opt-hash*)
  nil)

(defun virtual-usec () (coco-clock-usec))
(defun machine-size () (coco-size))
(define-machine-counters :frames *frames* :insns *insns* :clock (virtual-usec) :loaded ((apply-options) (coco-line 0)))

(defun machine-peek (address)
  "big-endian 32-bit peek at ADDRESS in 64 KiB Color Computer space"
  (declare (type u32 address))
  (let ((a (logand address #xFFFF)))
    (declare (type u16 a))
    (logior (ash (coco-peek8 a) 24)
            (ash (coco-peek8 (wrap 16 (+ a 1))) 16)
            (ash (coco-peek8 (wrap 16 (+ a 2))) 8)
            (coco-peek8 (wrap 16 (+ a 3))))))

(defun machine-boot ()
  (apply-options)
  (dotimes (i #x10000) (mem-write 8 (+ +ram+ i) 0))
  (let ((r (bin-load *opt-image*)))
    (when (= r 0) (coco-power-on 0))
    r))

(defun machine-open ()
  (present:present-video-mode 256 192 4 3)
  0)

(defun machine-run (until)
  (declare (type u64 until) (ignore until))
  (setq *frame-limit* (wrap 64 (+ *frames* 1)) *insn-limit* *opt-insns* *coco-stop* 0)
  (coco-run)
  (if (= *coco-stop* 2) +run-fault+ +run-go+))

(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*)
       " line " (udec *scanline*) " pc " (hex (m6809-pc *cpu*) 4))
  nil)

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (let ((virtual (virtual-usec)))
    (say 0 "run: instructions " (udec *insns*) ", cycles " (udec *cycles*)
         ", frames " (udec *frames*) ", pc " (hex (m6809-pc *cpu*) 4))
    (say-run-times virtual real-us *frames* *insns*))
  nil)

(define-machine-entry)
