;;;; spuguest.lisp - what a word of the RSP writes as registers of an SPU, against the RSP's own executor (rec_spuguest).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every computing instruction of the N64 RSP's vector unit, with elements of each kind, on edge values and random
;;;; ones: the values SPU-GUEST-VECTOR-WRITES gives for its word, its steps first, are what RSP-EXECUTE leaves in the
;;;; registers it names, and it names every register that changes. The narrow registers hold other bits beside the
;;;; preferred word, as a program may leave them.

(in-package :rec)

(defvar *sg-seed* 20261222)
(defun sg-rand (n)
  (setq *sg-seed* (ldb (byte 64 0) (+ (* *sg-seed* 6364136223846793005) 1442695040888963407)))
  (mod (ash *sg-seed* -33) n))
(defparameter *sg-edges* '(0 1 2 #xFFFF #xFFFE #x7FFF #x7FFE #x8000 #x8001 #x4000 #xC000 #x00FF #xFF00))
(defun sg-lane () (if (< (sg-rand 3) 2) (nth (sg-rand (length *sg-edges*)) *sg-edges*) (sg-rand 65536)))
(defun sg-vector () (let ((v 0)) (dotimes (i 8 v) (setq v (logior (ash v 16) (sg-lane))))))

(defparameter *sg-narrow* '((isa.mips::rspvco isa.mips:mips-rspvco 16) (isa.mips::rspvcc isa.mips:mips-rspvcc 16) (isa.mips::rspvce isa.mips:mips-rspvce 8)
                            (isa.mips::rspdivin isa.mips:mips-rspdivin 16) (isa.mips::rspdivout isa.mips:mips-rspdivout 16) (isa.mips::rspdph isa.mips:mips-rspdph 1)))
(defparameter *sg-wide* '((isa.mips::rspacch isa.mips:mips-rspacch) (isa.mips::rspaccm isa.mips:mips-rspaccm) (isa.mips::rspaccl isa.mips:mips-rspaccl)))

(defun sg-state (cpu)
  "every register of the vector unit: ((name) . value), a vector register's name with its number"
  (append (loop for n below 32 collect (cons (list 'isa.mips::rspvr n) (aref (isa.mips:mips-rspvr cpu) n)))
          (loop for (name reader) in (append *sg-wide* *sg-narrow*) collect (cons (list name) (funcall reader cpu)))))

(defun sg-fill (cpu)
  (dotimes (n 32) (setf (aref (isa.mips:mips-rspvr cpu) n) (sg-vector)))
  (setf (isa.mips:mips-rspacch cpu) (sg-vector) (isa.mips:mips-rspaccm cpu) (sg-vector) (isa.mips:mips-rspaccl cpu) (sg-vector)
        (isa.mips:mips-rspvco cpu) (sg-rand 65536) (isa.mips:mips-rspvcc cpu) (sg-rand 65536) (isa.mips:mips-rspvce cpu) (sg-rand 256)
        (isa.mips:mips-rspdivin cpu) (sg-lane) (isa.mips:mips-rspdivout cpu) (sg-lane) (isa.mips:mips-rspdph cpu) (sg-rand 2)))

(defun sg-registers (x)
  (let ((out nil))
    (labels ((walk (y) (when (consp y) (if (eq (car y) :reg) (pushnew (second y) out :test #'equal) (progn (walk (car y)) (walk (cdr y)))))))
      (walk x) out)))

(defun sg-functions (list)
  "each value of LIST as (name registers . function of them), a table's quadword as (name :table ...)"
  (loop for (name . v) in list
        collect (if (and (consp v) (eq (car v) :table)) (list* name :table (cdr v))
                    (let* ((regs (sg-registers v)) (vars (loop for r in regs for k from 0 collect (intern (format nil "R~D" k) :rec))))
                      (list* name regs (eval `(lambda ,vars (declare (ignorable ,@vars))
                                                ,(sublis (mapcar (lambda (r s) (cons (list :reg r) s)) regs vars) v :test #'equal))))))))

(defun sg-quadword (table bits offset)
  "the aligned quadword of TABLE, numbers of BITS each big-endian, at byte OFFSET"
  (let ((v 0) (n (floor 128 bits)) (first (* (floor offset 16) (floor 128 bits))))
    (dotimes (i n v) (setq v (logior (ash v bits) (aref (symbol-value table) (+ first i)))))))

(defun sg-check (cpu word rounds)
  "how many of ROUNDS states WORD's list gives another end state for than the RSP; nil with no list"
  (let ((fns (sg-functions (spu-guest-vector-writes word))) (bad 0))
    (when fns
      (dotimes (r rounds bad)
        (sg-fill cpu)
        (let* ((old (sg-state cpu)) (got (copy-list old)) (steps nil)
               ;; a narrow register as a program holds it: its number in the preferred word, anything beside it
               (held (loop for (n . v) in old collect (cons n (if (assoc (car n) *sg-narrow*) (logior (ash v 96) (ash (sg-vector) -32)) v)))))
          (flet ((value (f) (if (eq (second f) :table)
                                (destructuring-bind (table bits at) (cddr f) (sg-quadword table bits (ldb (byte 32 96) (cdr (assoc at steps :test #'equal)))))
                                (apply (cddr f) (mapcar (lambda (n) (cdr (or (assoc n steps :test #'equal) (assoc n held :test #'equal)))) (second f))))))
            (dolist (f fns)
              (let ((v (value f)) (narrow (third (assoc (car (first f)) *sg-narrow*))))
                (if (eq (car (first f)) :step)
                    (push (cons (first f) v) steps)
                    (setq got (cons (cons (first f) (if narrow (ldb (byte 32 96) v) v)) (remove (first f) got :key #'car :test #'equal)))))))
          (isa.mips::rsp-execute cpu word)
          (unless (loop for (n . v) in (sg-state cpu) always (= v (cdr (assoc n got :test #'equal)))) (incf bad)))))))

(let ((cpu (isa.mips:make-mips)) (done 0) (runs 0) (none nil) (*print-pretty* nil))
  (dolist (n '(vmulf vmulu vmudl vmudm vmudn vmudh vmacf vmacu vmadl vmadm vmadn vmadh vadd vsub vabs vaddc vsubc vsar vlt veq vne vge vmrg vch vcl vcr
               vand vnand vor vnor vxor vnxor vmov vrcph vrsqh vrcp vrcpl vrsq vrsql vrndp vrndn vmulq vmacq))
    (let ((bad 0) (name (intern (symbol-name n) :isa.mips)) (some nil))
      (dolist (e '(0 3 6 8 9 10 15))
        (let* ((word (isa-encode 'isa.mips::rsp name :vd (if (= e 6) 2 5) :vs 2 :vt 3 :e e)) (b (sg-check cpu word 12)))
          (when b (setq some t) (incf bad b) (incf runs 12))))
      (cond ((not some) (push n none))
            (t (incf done) (unless (= bad 0) (format t "~(~A~): ~D wrong~%" n bad))))))
  (format t "~D instructions, ~D end states compared~%no values: ~(~{~A~^ ~}~)~%" done runs (reverse none)))
