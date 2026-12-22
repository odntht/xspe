;;;; rcpbound.lisp - the judge of a quotient the Adreno makes with its reciprocal: any within the bound that instruction has.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; grvadreno.lisp lowers fdiv to mul.f(rcp(b), a) and frcp to rcp. rcp is within 2.5 ULP of 1 / b
;;;; (src/isa/adreno/alu.lisp, fapprox; [VKSPEC]), so two chips may give two words, both right. The exact quotient is
;;;; what the guest Adreno gives (its rcp is the correctly rounded one); a device's word is right when some reciprocal
;;;; within the bound makes it: the correctly rounded one is within 1/2 ULP, so those at most 2 words from it.

(in-package :present)

(defun rcpb-daz (x)
  "X as ir3 reads and writes an f32: a subnormal is a zero of its sign"
  (declare (type u32 x))
  (if (and (= (logand x #x7F800000) 0) (/= (logand x #x7FFFFF) 0)) (logand x #x80000000) x))

(defun rcpb-quotient-p (v a b)
  "1 when V is A times a reciprocal of B within rcp's bound, as mul.f rounds it, else 0"
  (declare (type u32 v a b))
  (let ((r (rcpb-daz (wrap 32 (isel::grv-fold (isel::grv-kind "frcp") (rcpb-daz b) 0 0)))) (ok 0))
    (declare (type u32 r ok))
    (dotimes (i 5)
      ;; a zero or an infinity has no neighbour within the bound
      (when (or (= i 2) (and (/= (logand r #x7F800000) 0) (/= (logand r #x7F800000) #x7F800000)))
        (let ((p (isel::grv-fold (isel::grv-kind "fmul") (rcpb-daz (wrap 32 (- (+ r i) 2))) (rcpb-daz a) 0)))
          (declare (type u64 p))
          (when (and (/= p 0) (= v (rcpb-daz (wrap 32 p)))) (setq ok 1)))))
    ok))
