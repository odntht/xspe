;; save states and host threads (the unix resolute; statethreads.c): while a thread of the guest runs on a host thread
;; (host-sched-start) a state is neither saved nor loaded, by name, and the file there was stays; once it ended, both go
(defpackage :statethreads-test (:use :common-lisp :core))
(in-package :statethreads-test)
(declaim (type (unsigned-byte 32) *kept*))
(defvar *kept* 7)
(in-package :core)
(define-state :packages (:statethreads-test))
(defhost host-test-statethreads () nil nil)
(define-entry main "main" ()
  (setq statethreads-test::*kept* (+ statethreads-test::*kept* 1))
  (host-test-statethreads)
  nil)
