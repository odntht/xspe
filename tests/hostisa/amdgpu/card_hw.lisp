;;;; card_hw.lisp - steps.lisp on this machine's AMD card, opened twice.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :gpucard)
(define-entry main "main" ()
  (when (or (= (card-up 0 +any-place+) 0) (= (card-up 1 +any-place+) 0)) (return-from main nil))
  (when (= *bad* 0) (all-steps))
  (card-close 0) (card-close 1)
  (host-write-string (if (= *bad* 0) "amdgpu_card_hw: PASS" "amdgpu_card_hw: FAIL")) (host-newline)
  nil)
