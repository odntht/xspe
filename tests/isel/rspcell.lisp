;;;; rspcell.lisp - the vector instructions of the N64's RSP on the Cell's vector hosts (isel_rspcell).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each is covered on the SPU, on VMX, and on PowerPC with VMX beside its scalar tiles, where the RSP's flags stay in
;;;; vector registers (DEFREGS :role :vector) and a plan has to be the one VMX alone gives. A line is the instructions
;;;; of a plan and the constants it holds in registers, a value used twice counted once, both arms of a choice by a field
;;;; counted. Some are proved as well.

(in-package :isel)

(defun rc-count (writes)
  "-> the instructions and the constants of a variant's WRITES"
  (let ((seen (make-hash-table :test 'equal)) (ops 0) (consts 0))
    (labels ((state-p (x) (and (consp x) (or (member (car x) '(:reg :rf :slot)) (state-p (second x)))))
             (walk (p)
               (unless (or (null p) (gethash p seen))
                 (setf (gethash p seen) t)
                 (case (car p)
                   (:static (walk (third p)) (walk (fourth p)))
                   (:leaf (unless (state-p (second p)) (incf consts)))
                   (t (loop for c in (cddddr p) for k in (fourth p) when (atom k) do (walk c))
                      (unless (eq (second p) :word) (incf ops)))))))
      (dolist (w writes (list ops consts)) (walk (cdr w))))))

(defun rc-plan (host name)
  (let ((v (second (first (guest-search 'isa.mips::rsp (isel-host host) :names (list name) :why t :seeds (guest-seeds 'isa.mips::rsp))))))
    (and (consp v) (rc-count (third v)))))

(let ((differ 0) (*print-pretty* nil))
  (dolist (n '(isa.mips::vmulf isa.mips::vmacf isa.mips::vmudl isa.mips::vmudm isa.mips::vmudn isa.mips::vmudh isa.mips::vmadl isa.mips::vmadm
               isa.mips::vmadn isa.mips::vmadh isa.mips::vadd isa.mips::vsub isa.mips::vaddc isa.mips::vsubc isa.mips::vabs isa.mips::vlt
               isa.mips::veq isa.mips::vge isa.mips::vcl isa.mips::vch isa.mips::vmrg isa.mips::vxor isa.mips::vmov isa.mips::vrcph))
    (let ((spu (rc-plan :spu-vec n)) (vmx (rc-plan :vmx n)) (ppc (rc-plan :ppc n)))
      (unless (equal vmx ppc) (incf differ))
      (format t "~(~A~): SPU ~:[none~;~:*~{~D + ~D~}~], VMX ~:[none~;~:*~{~D + ~D~}~]~%" n spu vmx)))
  (format t "PowerPC with VMX: ~D otherwise than VMX alone~%" differ)
  (format t "its scalar tiles: ~{~{~(~A~) ~:[none~;~:*~{~D + ~D~}~]~}~^, ~}~%"
          (loop for n in '(isa.mips::addu isa.mips::sll isa.mips::sltu isa.mips::ori) collect (list n (rc-plan :ppc n)))))

(let ((names '(isa.mips::vmudl isa.mips::vmrg isa.mips::vadd isa.mips::vlt)))
  (dolist (host '(:ppc :spu-vec))
    (let ((plans (guest-plans 'isa.mips::rsp (isel-host host) :names names)))
      (format t "proved on ~(~A~): ~{~(~A~)~^ ~}~%" host (loop for n in names when (cdr (assoc n plans)) collect n)))))
