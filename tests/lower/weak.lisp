;;;; weak.lisp - a weak section: what runs without the lock, and where STRONGLY takes it
;; SPDX-License-Identifier: GPL-3.0-or-later
;; The lock here is two test host functions that count (lower/weak.h), so the
;; output says how often it was taken. wk-add is written once: a word of guest
;; memory is raised by compare-and-swap while it is under a limit, without the
;; lock; at the limit the overflow is counted in a global, which needs the
;; lock (STRONGLY). tests/CMakeLists.txt: lower_weak runs it with the lock
;; weakened (lower/weak-on.lisp before it), lower_weak_off without a build
;; model: there the section is its ELSE and the caller takes the lock itself.
(in-package :core)

(defhost host-wk-lock () nil nil)
(defhost host-wk-unlock () nil nil)
(defhost host-wk-taken () (unsigned-byte 32) 0)

(defvar *wk-held* (make-array 1 :element-type '(unsigned-byte 8) :initial-element 0))
(declaim (type (simple-array (unsigned-byte 8) (1)) *wk-held*))
(weak-globals :own *wk-held*)
(defvar *wk-limit* 3)
(declaim (type (unsigned-byte 32) *wk-limit*))
(weak-globals :frozen *wk-limit*)
(defvar *wk-over* 0)
(declaim (type (unsigned-byte 32) *wk-over*))

(defun wk-upgrade ()
  "the lock, for a section that runs without it"
  (when (= (aref *wk-held* 0) 0)
    (host-wk-lock)
    (setf (aref *wk-held* 0) 1))
  nil)

(defweakening wk-lock :what (:lock wk) :when :uncontended :checked-by :ctil :switch :weak-locks :page "a test")
(deflock wk :take host-wk-lock :release host-wk-unlock :upgrade wk-upgrade :weakening wk-lock)

(defun wk-add (ea)
  "the word at EA one higher, or at the limit one more overflow -> 1 when raised"
  (declare (type (unsigned-byte 32) ea))
  (let ((v (mem-read 32 ea)))
    (cond ((< v *wk-limit*) (host-mem-cas32 ea v (+ v 1)))
          (t (strongly (wk) (setq *wk-over* (+ *wk-over* 1))) 0))))

(defun wk-call (ea)
  "wk-add, without the lock where the build weakens it"
  (declare (type (unsigned-byte 32) ea))
  (let ((r (weak-section (wk) (wk-add ea) 2)))
    (when (= r 2)
      (host-wk-lock)
      (setf (aref *wk-held* 0) 1)
      (setq r (wk-add ea)))
    (when (= (aref *wk-held* 0) 1)
      (setf (aref *wk-held* 0) 0)
      (host-wk-unlock))
    r))

(define-entry main "main" ()
  (mem-write 32 #x1000 0)
  (dotimes (i 5)
    (host-write-string "raised ") (host-write-udec (wk-call #x1000))
    (host-write-string " lock taken ") (host-write-udec (host-wk-taken)) (host-newline))
  (host-write-string "word ") (host-write-udec (mem-read 32 #x1000))
  (host-write-string " over ") (host-write-udec *wk-over*) (host-newline)
  0)
