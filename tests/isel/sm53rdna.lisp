;;;; sm53rdna.lisp - SM53's integer instructions on the ROCm host's RDNA tiles (isel_sm53rdna).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; SM53's integer instructions on RDNA's VALU tiles through the generic
;;;; front (src/isel/front.lisp, the :rdna-scalar host of src/isel/rdna.lisp):
;;;; ctil solves each plan from the two descriptions, SM53's (src/isa/sm53)
;;;; and RDNA's (src/isa/rdna/sem.lisp, read from AMD's guide and checked on
;;;; the device by rdna_sem_gpu), with no pair code, as isel_sm53spv does onto
;;;; SPIR-V. Each plan is checked on samples and each write proved by SAT;
;;;; the instructions with no plan are counted by their reason.
(in-package :isel)

(defparameter *isa* 'isa.nvsass::sm53)
(defparameter *host* (isel-host :rdna-scalar))

;; 1. The tiles: RDNA's integer VALU opcodes, each with its lane body from its semantics.
(let ((tiles (rdna-tiles)) (*print-pretty* nil))
  (format t "rdna tiles: ~D (~D to a lane, ~D to a mask bit)~%" (length tiles)
          (count :u32 tiles :key (lambda (x) (getf x :rkind)))
          (count :bool tiles :key (lambda (x) (getf x :rkind))))
  (dolist (x tiles)
    (format t "~A ~(~S~) ~(~S~) [~D]: ~S~%" (getf x :op) (getf x :rkind) (getf x :okinds)
            (rdna-tile-cost (getf x :op) (getf x :rkind)) (getf x :body))))

;; 1b. The guest view is one for both GPU hosts (src/isel/host-gpu.lisp): the two tables name the same functions.
(format t "guest view shared with :spv-scalar:~{ ~(~A~)~}~%"
        (loop for k in '(:leaf-p :alternatives :write-kind :operand)
              collect (if (eq (host-entry *host* k) (host-entry (isel-host :spv-scalar) k)) k
                          (error "the ROCm and SPIR-V tables differ in ~S" k))))

;; 2. The plans of every integer encoding: 8 samples each, then each write proved.
(defparameter *names*
  '(isa.nvsass::iadd-r isa.nvsass::iadd-c isa.nvsass::iadd-i isa.nvsass::iadd32i
    isa.nvsass::iadd3-r isa.nvsass::iadd3-c isa.nvsass::iadd3-i
    isa.nvsass::lop-r isa.nvsass::lop-c isa.nvsass::lop-i isa.nvsass::lop32i
    isa.nvsass::lop3-r isa.nvsass::lop3-c isa.nvsass::lop3-i
    isa.nvsass::mov-r isa.nvsass::mov-c isa.nvsass::mov-i isa.nvsass::mov32i
    isa.nvsass::sel-r isa.nvsass::sel-c isa.nvsass::sel-i
    isa.nvsass::isetp-r isa.nvsass::isetp-c isa.nvsass::isetp-i isa.nvsass::iset-r isa.nvsass::iset-c isa.nvsass::iset-i
    isa.nvsass::imnmx-r isa.nvsass::imnmx-c isa.nvsass::imnmx-i
    isa.nvsass::shl-r isa.nvsass::shl-c isa.nvsass::shl-i isa.nvsass::shr-r isa.nvsass::shr-c isa.nvsass::shr-i
    isa.nvsass::bfe-r isa.nvsass::bfe-c isa.nvsass::bfe-i
    isa.nvsass::bfi-r isa.nvsass::bfi-rc isa.nvsass::bfi-cr isa.nvsass::bfi-i
    isa.nvsass::iscadd-r isa.nvsass::iscadd-c isa.nvsass::iscadd-i isa.nvsass::iscadd32i
    isa.nvsass::popc-r isa.nvsass::popc-c isa.nvsass::popc-i isa.nvsass::flo-r isa.nvsass::flo-c isa.nvsass::flo-i
    isa.nvsass::imul-r isa.nvsass::imul-c isa.nvsass::imul-i isa.nvsass::imul32i
    isa.nvsass::imad-r isa.nvsass::imad-rc isa.nvsass::imad-cr isa.nvsass::imad-i isa.nvsass::imad32i
    isa.nvsass::xmad-r isa.nvsass::xmad-rc isa.nvsass::xmad-cr isa.nvsass::xmad-i
    isa.nvsass::lea-lr isa.nvsass::lea-lc isa.nvsass::lea-li isa.nvsass::lea-hr isa.nvsass::lea-hc
    isa.nvsass::shf-lr isa.nvsass::shf-li isa.nvsass::shf-rr isa.nvsass::shf-ri
    isa.nvsass::prmt-r isa.nvsass::prmt-rc isa.nvsass::prmt-cr isa.nvsass::prmt-i
    isa.nvsass::icmp-r isa.nvsass::icmp-rc isa.nvsass::icmp-cr isa.nvsass::icmp-i
    isa.nvsass::i2i-r isa.nvsass::i2i-c isa.nvsass::i2i-i
    isa.nvsass::pset isa.nvsass::psetp isa.nvsass::cset isa.nvsass::csetp
    isa.nvsass::p2r-r isa.nvsass::p2r-c isa.nvsass::p2r-i isa.nvsass::r2p-r isa.nvsass::r2p-c isa.nvsass::r2p-i))

(defparameter *tilings* (guest-search *isa* *host* :names *names*))

(with-isel-host (*host*)
  (let ((*print-pretty* nil) (*prove-isa* *isa*))
    (dolist (x *tilings*)
      (dolist (v (cdr x))
        (destructuring-bind (cost guards writes assume) v
          (declare (ignore assume))
          (format t "~(~A~) [~D]" (first x) cost)
          (loop for w in writes for steps in (writes-ssa writes #'write-kind)
                do (format t " ~S: ~D steps" (car w) (length steps)))
          (when guards (format t " when ~D guards" (length guards)))
          (multiple-value-bind (ok n) (verify-guest-sampled *isa* *host* (first x) v 8)
            (format t " verified ~D/~D" ok n))
          (terpri))))))
;; each proof's status; an unsupported one's reason to its colon (the rest can hold a gensym)
(let ((rows (prove-guest-tilings *isa* *host* *tilings*)) (counts nil))
  (dolist (row rows)
    (destructuring-bind (name r us) row
      (declare (ignore us))
      (let ((why (and (eq (car r) :unsupported) (stringp (second r))
                      (subseq (second r) 0 (or (position #\: (second r)) (length (second r)))))))
        (format t "~(~A~): ~(~A~)~@[ (~A)~]~%" name (car r) why)
        (incf (getf counts (car r) 0)))))
  (format t "sm53 on rdna: ~D coverings~{, ~(~A~) ~D~}~%" (length rows) counts))

;; 3. The report: the encodings with a plan, and the others by their reason (isel_sm53spv's).
(let ((front (guest-front *isa* *host*)) (rows nil))
  (dolist (x *tilings*)
    (let* ((insn (find-insn *isa* (car x)))
           (variants (funcall front insn))
           (reason (cond ((some #'third (cdr x)) :covered)
                         ((cdr x) :no-write)
                         ((null variants) :front-fails)
                         (t :no-cover))))
      (push (cons reason (car x)) rows)))
  (dolist (r '(:covered :no-write :front-fails :no-cover))
    (let ((names (mapcar #'cdr (remove r rows :key #'car :test-not #'eq))))
      (format t "~(~A~): ~D~{ ~(~A~)~}~%" r (length names) (sort (copy-list names) #'string<)))))

;; 4. Mutants: one encoding's plan (its first that writes) against another's meaning must be refuted.
(dolist (m '((isa.nvsass::shf-li . isa.nvsass::shf-ri) (isa.nvsass::shl-i . isa.nvsass::shr-i)))
  (let ((v (find-if #'third (cdr (assoc (car m) *tilings*)))))
    (format t "~(~A~)'s plan as ~(~A~): ~(~A~)~%" (car m) (cdr m)
            (if v (car (prove-guest-variant *isa* *host* (cdr m) v)) :no-plan))))
