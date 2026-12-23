;;;; sm53rows.lisp - rows of the SM53 translator's cover on grv, each proved (isel_sm53rows).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; 1. Which uint operands grv's kinds read past their low 32 bits (LOW-BITS-ONLY-P on each kind's body): a cover
;;;;    gives those only a value of 32 bits. A sum's operand may be any whole number, a comparison's may not.
;;;; 2. The rows of instructions that compare, shift or take fields, each through PROVE-GUEST-TILINGS. VSET, VSETP and
;;;;    VMNMX compare a register without a sign with an immediate that may have one: -1 is no 4294967295 there.
(in-package :isel)

(defparameter *isa* 'isa.nvsass::sm53)
(defparameter *host* (isel-host :grv-gpu-spv))

(let ((*print-pretty* nil))
  (dolist (tl (funcall (getf *host* :tiles)))
    (when (and (member :u32 (getf tl :okinds)) (stringp (getf tl :op)))
      (format t "~A: ~:[none~;~:*~{~(~A~)~^ ~}~]~%" (getf tl :op)
              (loop for p in (getf tl :params) for k in (getf tl :okinds)
                    when (and (eq k :u32) (not (low-bits-only-p (getf tl :body) p 32 (eq (getf tl :rkind) :u32)))) collect p))))
  ;; the forms by themselves: what is asked of P, of 32 bits
  (dolist (x '((+ p 1) (wrap 32 (- p q)) (wrap 40 (+ p 1)) (sext 16 p) (sext 40 p) (ash p 3) (ash p -3) (ash q p) (ash p (- q))
               (logand p 255) (logand p -256) (if (= q 1) p 0) (if (= p 1) q 0) (floor p q)))
    (format t "~(~S~): low bits ~:[no~;yes~], whole ~:[no~;yes~]~%" x (low-bits-only-p x 'p 32) (low-bits-only-p x 'p 32 nil))))

(let ((*prove-isa* *isa*))
  (dolist (n '(isa.nvsass::vset isa.nvsass::vsetp isa.nvsass::vmnmx isa.nvsass::vadd isa.nvsass::shr-r isa.nvsass::shl-r
               isa.nvsass::isetp-i isa.nvsass::imnmx-i isa.nvsass::bfe-r isa.nvsass::iadd-i))
    (let ((rows (prove-guest-tilings *isa* *host* (guest-search *isa* *host* :names (list n) :combine isa.nvsass::*sm53-modifier-sets*)))
          (counts nil))
      (dolist (r rows) (incf (getf counts (car (second r)) 0)))
      (format t "~(~A~): ~D rows~{, ~(~A~) ~D~}~%" n (length rows) counts)
      (dolist (r rows) (when (eq (car (second r)) :refuted) (format t "  ~(~A~) is refuted~%" (first r)))))))
