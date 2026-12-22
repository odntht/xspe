;;;; waitcode.lisp - a block that waits in the middle of an access, while other blocks run on its host thread.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The unix resolute's fault handler (guard_fault) runs the entry "mem_fault" for an access to a guarded page, and
;;;; the PS3's deterministic scheduler lets the other threads run in there (src/sys/ps3/lv2/pgfault.lisp). Two blocks
;;;; written by hand (x86-64) show what has to hold when it returns:
;;;;   - the record of the chain that made the access is the one it had, though another chain ran meanwhile;
;;;;   - with the word "drop" on the command line, the entry empties the code region: the run ends, named, and does not
;;;;     go back to where the block was.

(defpackage :waitcode (:use :cl :core))
(in-package :waitcode)

(declaim (type (simple-array (unsigned-byte 8) (65536)) *buf*) (type (simple-array (unsigned-byte 8) (64)) *state*)
         (type (unsigned-byte 32) *inner*) (type (unsigned-byte 8) *drop*))
(defparameter *buf* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *state* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *inner* 0)
(defparameter *drop* 0)

(defhost host-code-commit ((buf (simple-array (unsigned-byte 8) (65536))) (len (unsigned-byte 32))) (unsigned-byte 32)
  (declare (ignore buf len))
  0)
(defhost host-code-reset () nil nil)
(defhost host-code-run-chain ((entry (unsigned-byte 32)) (cpu (simple-array (unsigned-byte 8) (64)))
                              (left (unsigned-byte 32)))
    (unsigned-byte 32)
  (declare (ignore entry cpu left))
  0)
(defhost host-code-chain-native () (unsigned-byte 32) 0)

(defconstant +page+ #x28010000)

(defmacro code (&rest bytes)
  "a block of these BYTES -> its entry"
  `(progn ,@(loop for b in bytes for i from 0 collect `(setf (aref *buf* ,i) ,b))
          (host-code-commit *buf* ,(length bytes))))

(define-entry wait-fault "mem_fault" (ea)
  (declare (type (unsigned-byte 32) ea))
  (host-write-string "an access to ")
  (host-write-hex ea 8)
  (host-write-string (if (= *drop* 1) " waits, and the code is dropped" " waits, and another block runs: "))
  (if (= *drop* 1)
      (host-code-reset)
      (progn (host-write-udec (host-code-run-chain *inner* *state* 10))
             (host-write-string " instruction, native ")
             (host-write-udec (host-code-chain-native))))
  (host-newline)
  (host-mem-guard +page+ #x10000 0)
  1)

(define-entry main "main" ()
  (setq *drop* (if (= (host-arg-byte 0 0) 100) 1 0)) ; "drop"
  (let ((outer 0) (r 0))
    (declare (type (unsigned-byte 32) outer r))
    ;; rdi the state, rsi guest memory, rdx the chain's record: what ran at 0, of it natively at 16
    ;; mov dword [rdx], 1; mov dword [rdx + 16], 9; mov eax, 1; ret
    (setq *inner* (code #xC7 #x02 1 0 0 0  #xC7 #x42 16 9 0 0 0  #xB8 1 0 0 0  #xC3))
    ;; mov dword [rdx + 16], 7; mov eax, [rsi + 28010000h]; ret
    (setq outer (code #xC7 #x42 16 7 0 0 0  #x8B #x86 0 0 1 #x28  #xC3))
    (mem-write 32 +page+ #x2A2A2A2A)
    (host-mem-guard +page+ #x10000 1)
    (setq r (host-code-run-chain outer *state* 10))
    (host-write-string "the block goes on: read ")
    (host-write-hex r 8)
    (host-write-string ", native ")
    (host-write-udec (host-code-chain-native))
    (host-write-string (if (and (= r #x2A2A2A2A) (= (host-code-chain-native) 7)) " ok" " WRONG: native 7 awaited"))
    (host-newline)))
