;;;; hostvar.lisp - DEFINE-HOST-VAR shared C/Lisp state, struct layout, TLS, volatile and DEFHOST-IF.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(defstruct (host-probe-rec (:conc-name host-probe-rec-))
  (count 3 :type u32)
  (flag  0 :type u8)
  (total 0 :type u64))

(declaim (type host-probe-rec *host-probe-rec*))
(defvar *host-probe-rec* (make-host-probe-rec))
(define-host-var *host-probe-rec* "probe_rec" :tls t)

(declaim (type s32 *host-probe-sig*))
(defvar *host-probe-sig* 0)
(define-host-var *host-probe-sig* "probe_sig" :volatile t)

(defhost host-probe-poke ((delta u32) (sig s32)) nil
  (setf (host-probe-rec-count *host-probe-rec*) (wrap 32 (+ (host-probe-rec-count *host-probe-rec*) delta))
        (host-probe-rec-flag *host-probe-rec*) 1
        (host-probe-rec-total *host-probe-rec*) (wrap 64 (+ (host-probe-rec-total *host-probe-rec*) (* delta 10)))
        *host-probe-sig* sig)
  nil)

(defhost host-probe-check-from-c () u32
  (host-probe-rec-count *host-probe-rec*))

(defhost host-probe-count () u32 999)
(defhost host-probe-total () u64 999)
(defhost host-probe-flag () u8 9)
(defhost host-probe-sig () s32 999)
(defhost host-probe-const () s32 999)

(defhost-body host-probe-count () (host-probe-rec-count *host-probe-rec*))
(defhost-body host-probe-total () (host-probe-rec-total *host-probe-rec*))
(defhost-body host-probe-flag () (host-probe-rec-flag *host-probe-rec*))
(defhost-if "CORE" "HOST-PROBE-SIG" () *host-probe-sig*)
(defhost-if "CORE" "HOST-PROBE-CONST" () -1)
(defhost-if "NO-SUCH-PKG" "HOST-MISSING" () 0)
(defhost-if "CORE" "HOST-NOT-A-DEFHOST" () 0)

(defun hostvar-main ()
  (format t "init: count=~D flag=~D sig=~D~%"
          (host-probe-count) (host-probe-flag) (host-probe-sig))
  (host-probe-poke 7 15)
  (format t "after-c: count=~D flag=~D total=~D sig=~D~%"
          (host-probe-count) (host-probe-flag) (host-probe-total) (host-probe-sig))
  (setf (host-probe-rec-count *host-probe-rec*) 42)
  (format t "c-sees-lisp: ~D~%" (host-probe-check-from-c))
  (if (< (host-probe-const) 0)
      (format t "const: folded~%")
      (format t "dead: unfolded~%"))
  nil)

(define-entry main "main" () (hostvar-main))
