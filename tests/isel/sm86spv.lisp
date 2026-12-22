;;;; sm86spv.lisp - SM86 integer, uniform and float instructions on SPIR-V's scalar tiles (isel_sm86spv).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each plan is solved automatically by the generic front (src/isel/front.lisp)
;;;; against SPIR-V's scalar tiles (src/isel/spv.lisp), verified on random samples,
;;;; and proved by SAT where supported.
(in-package :isel)

(defparameter *isa* 'isa.nvsass::sm86)
(defparameter *host* (isel-host :spv-scalar))

;; 1. Integer, predicate and uniform instructions on :spv-scalar (representative forms; sm86xl covers the rest)
(defparameter *int-names*
  '(isa.nvsass::iadd3-rr isa.nvsass::iadd3-ri isa.nvsass::iadd3-ur isa.nvsass::iadd3-ru
    isa.nvsass::uiadd3-rr
    isa.nvsass::imad-rr isa.nvsass::imad-ur isa.nvsass::imad-ru
    isa.nvsass::uimad-rr
    isa.nvsass::uimad-wide-rr isa.nvsass::imad-hi-rr isa.nvsass::uimad-hi-rr
    isa.nvsass::imnmx-rr isa.nvsass::imnmx-ur isa.nvsass::uimnmx-rr
    isa.nvsass::sel-rr isa.nvsass::sel-ur isa.nvsass::usel-rr isa.nvsass::usel-ri
    isa.nvsass::flo-rr isa.nvsass::uflo-rr
    isa.nvsass::popc-rr isa.nvsass::upopc-rr
    isa.nvsass::brev-rr isa.nvsass::ubrev-rr isa.nvsass::ubrev-ri
    isa.nvsass::iabs-rr isa.nvsass::iabs-ur
    isa.nvsass::sgxt-rr isa.nvsass::sgxt-ir isa.nvsass::usgxt-rr
    isa.nvsass::mov-rr isa.nvsass::mov-ir isa.nvsass::mov-ur isa.nvsass::umov-ir isa.nvsass::umov-ur
    isa.nvsass::lea-rr isa.nvsass::lea-ur isa.nvsass::ulea-rr
    isa.nvsass::lop3-rr isa.nvsass::lop3-ur isa.nvsass::ulop3-rr
    isa.nvsass::shf-rr isa.nvsass::shf-ri isa.nvsass::shf-ur isa.nvsass::ushf-rr
    isa.nvsass::prmt-rr isa.nvsass::prmt-ur isa.nvsass::uprmt-rr
    isa.nvsass::isetp-rr isa.nvsass::isetp-ur isa.nvsass::uisetp-rr
    isa.nvsass::plop3 isa.nvsass::uplop3 isa.nvsass::psetp
    isa.nvsass::p2r-ir isa.nvsass::r2p-ir
    isa.nvsass::cs2r isa.nvsass::r2ur isa.nvsass::s2r isa.nvsass::s2ur isa.nvsass::i2f64-rr))

(defparameter *tilings*
  (let ((*seed* *seed*))
    (pair-search "sm86spv int" (lambda () (guest-search *isa* *host* :names *int-names*)))))

(with-isel-host (*host*)
  (let ((*print-pretty* nil) (*prove-isa* *isa*))
    (dolist (x *tilings*)
      (let ((ok 0) (n 0))
        (dolist (v (cdr x))
          (multiple-value-bind (o m) (verify-guest-sampled *isa* *host* (first x) v 8)
            (incf ok o) (incf n m)))
        (format t "~(~A~): ~D plans, verified ~D/~D~%" (first x) (length (cdr x)) ok n)))))

(let ((rows (prove-guest-tilings *isa* *host* *tilings*)) (counts nil))
  (dolist (row rows)
    (destructuring-bind (name r us) row
      (declare (ignore us))
      (let ((why (and (eq (car r) :unsupported) (stringp (second r))
                      (subseq (second r) 0 (or (position #\: (second r)) (length (second r)))))))
        (format t "~(~A~): ~(~A~)~@[ (~A)~]~%" name (car r) why)
        (incf (getf counts (car r) 0)))))
  (format t "sm86 int on spv: ~D coverings~{, ~(~A~) ~D~}~%" (length rows) counts))

;; 2. Float instructions across SPIR-V float hosts (representative forms; sm86xl covers the rest)
(dolist (spec '((:spv-float
                 (isa.nvsass::fadd-rr isa.nvsass::fadd-ur isa.nvsass::fmul-rr
                  isa.nvsass::fmnmx-rr isa.nvsass::fset-rr isa.nvsass::fsetp-rr isa.nvsass::fsel-rr
                  isa.nvsass::hsetp2-rr
                  isa.nvsass::f2i-rr isa.nvsass::f2ip isa.nvsass::i2f-rr isa.nvsass::i2fp-rr isa.nvsass::frnd-rr
                  isa.nvsass::f2i64-rr isa.nvsass::f2i64-ir isa.nvsass::f2i64-cr isa.nvsass::f2i64-ur))
                (:spv-float-flush
                 (isa.nvsass::fadd-rr isa.nvsass::fmul-rr))
                (:spv-float-any
                 (isa.nvsass::ffma-rr isa.nvsass::fmnmx-rr isa.nvsass::mufu-rr
                  isa.nvsass::f2f-ir isa.nvsass::f2fp-rr
                  isa.nvsass::hadd2-rr isa.nvsass::hmul2-rr isa.nvsass::hmnmx2-rr
                  isa.nvsass::hfma2-mma-rr isa.nvsass::hfma2-mma-ri isa.nvsass::hfma2-rr))))
  (destructuring-bind (h names) spec
    (let* ((host (isel-host h))
           (tilings (let ((*seed* *seed*))
                      (pair-search (format nil "sm86spv ~(~A~)" h)
                                   (lambda () (guest-search *isa* host :names names)))))
           (*prove-fdir32* t))
      (format t "== ~(~S~)~%" h)
      (with-isel-host (host)
        (let ((*print-pretty* nil) (*prove-isa* *isa*))
          (dolist (x tilings)
            (let ((ok 0) (n 0))
              (dolist (v (cdr x))
                (multiple-value-bind (o m) (verify-guest-sampled *isa* host (first x) v 8)
                  (incf ok o) (incf n m)))
              (format t "~(~A~): ~D plans, verified ~D/~D~%" (first x) (length (cdr x)) ok n)))))
      (let ((proved 0) (unsupported 0) (other 0))
        (dolist (row (prove-guest-tilings *isa* host tilings))
          (case (car (second row))
            (:proved (incf proved))
            (:unsupported (incf unsupported))
            (t (incf other))))
        (format t "~(~S~) proofs: proved ~D, unsupported ~D, not proved ~D~%" h proved unsupported other))
      (format t "~(~S~) no plan:~{ ~(~A~)~}~%" h
              (sort (mapcar #'car (remove-if (lambda (x) (some #'third (cdr x))) tilings)) #'string<)))))

;; 3. Wave 2: barriers, global memory and bound/bindless/uniform texture instructions
(let* ((names '(isa.nvsass::bar isa.nvsass::membar isa.nvsass::ldg-nou isa.nvsass::stg-nou))
       (tilings (let ((*seed* *seed*))
                  (pair-search "sm86spv wave2-mem" (lambda () (guest-search *isa* *host* :names names)))))
       (total 0) (proved 0))
  (format t "== wave2 memory and barriers~%")
  (dolist (x tilings)
    (let ((*print-pretty* nil) (*prove-isa* *isa*) (ok 0) (n 0))
      (dolist (v (cdr x))
        (multiple-value-bind (o m) (verify-guest-sampled *isa* *host* (first x) v 8)
          (incf ok o) (incf n m)))
      (format t "~(~A~): ~D plans, verified ~D/~D~%" (first x) (length (cdr x)) ok n)))
  (dolist (row (let ((*prove-isa* *isa*)) (prove-guest-tilings *isa* *host* tilings)))
    (incf total)
    (when (eq (first (second row)) :proved) (incf proved))
    (format t "~(~A~): ~(~A~)~%" (first row) (first (second row))))
  (format t "wave2 memory and barriers: ~D coverings, proved ~D~%" total proved))

(let* ((host (gpuxl-array-host (isel-host :spv-float)
                               '((isa.nvsass::*sm86-cb* :storage t :banks 18))
                               (lambda (a) (declare (ignore a)) 500)))
       (names '(isa.nvsass::txq isa.nvsass::txq-b isa.nvsass::txq-u))
       (tilings (let ((*seed* *seed*))
                  (pair-search "sm86spv wave2-tex" (lambda () (guest-search *isa* host :names names))))))
  (format t "== wave2 textures~%")
  (dolist (x tilings)
    (let ((covered (remove-if-not #'third (cdr x))))
      (format t "~(~A~): ~D plans, verified ~D/~D~%" (car x) (length covered)
              (count-if (lambda (v)
                          (let ((*print-pretty* nil) (*prove-isa* *isa*))
                            (multiple-value-bind (o m) (verify-guest-sampled *isa* host (first x) v 8) (= o m))))
                        (cdr x))
              (length (cdr x)))))
  (let ((proved 0) (unsupported 0) (other 0))
    (dolist (row (let ((*prove-isa* *isa*)) (prove-guest-tilings *isa* host tilings)))
      (case (first (second row))
        (:proved (incf proved))
        (:unsupported (incf unsupported))
        (t (incf other))))
    (format t "wave2 textures proofs: proved ~D, unsupported ~D, not proved ~D~%" proved unsupported other))
  (format t "wave2 textures no plan:~{ ~(~A~)~}~%"
          (sort (mapcar #'car (remove-if (lambda (x) (some #'third (cdr x))) tilings)) #'string<)))

;; 64-bit destination pair writes (rd, rd+1) verified by random sampling (like FP64 pairs in sm86spvf64):
;; prove-guest-tilings leaves rd unconstrained and hits the hardware-unused rd=254 (rd+1=RZ) edge.
(let* ((names '(isa.nvsass::imad-wide-rr isa.nvsass::imad-wide-rc
                isa.nvsass::imad-wide-ir isa.nvsass::imad-wide-cr
                isa.nvsass::imad-wide-ur isa.nvsass::imad-wide-ru))
       (tilings (let ((*seed* *seed*))
                  (pair-search "sm86spv wide-int" (lambda () (guest-search *isa* *host* :names names))))))
  (format t "== wide int pairs~%")
  (with-isel-host (*host*)
    (let ((*print-pretty* nil) (*prove-isa* *isa*))
      (dolist (x tilings)
        (let ((ok 0) (n 0))
          (dolist (v (cdr x))
            (multiple-value-bind (o m) (verify-guest-sampled *isa* *host* (first x) v 8)
              (incf ok o) (incf n m)))
          (format t "~(~A~): ~D plans, verified ~D/~D~%" (first x) (length (cdr x)) ok n))))))
