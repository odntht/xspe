;;;; verifyseed.lisp - VERIFY-GUEST-VARIANT with its samples seeded from the instruction's name, for
;;;; the tests that print what was verified: the samples then do not depend on what drew from RND
;;;; before (the instructions checked earlier, or a machine's own search), and a count is the same
;;;; on every machine
(in-package :isel)

(defun verify-guest-sampled (isa host name v samples &rest keys)
  (let ((*seed* (guest-sample-seed name)))
    (apply #'verify-guest-variant isa host name v samples keys)))

(defun verify-guest-wide-sampled (isa host name v samples wide pairs tries &rest keys)
  (let ((*seed* (guest-sample-seed name)))
    (apply #'verify-guest-wide-variant isa host name v samples wide pairs tries keys)))
