;; SPDX-License-Identifier: GPL-3.0-or-later
;; a weak section that calls a host function no LOCK-FREE-HOSTS lists
(in-package :core)
(defmodel build :family build :role :build :machine :test :mode :hle :features (:hle :weak-locks))
(defhost host-wt-lock () nil nil)
(defhost host-wt-unlock () nil nil)
(defun wt-upgrade () (host-wt-lock))
(defweakening wt-lock :what (:lock wt) :when :uncontended :checked-by :ctil :switch :weak-locks :page "a test")
(deflock wt :take host-wt-lock :release host-wt-unlock :upgrade wt-upgrade :weakening wt-lock)
(defun wt-say (ea) (declare (type (unsigned-byte 32) ea)) (host-write-udec (mem-read 32 ea)) ea)
(define-entry main "main" ()
  (host-write-udec (weak-section (wt) (wt-say #x1000) 0))
  (host-newline))
