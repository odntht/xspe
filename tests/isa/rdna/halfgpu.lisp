;;;; halfgpu.lisp - the exact opcodes with a 16-bit result on a card against the executor, both halves (rdna_half_gpu).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As semgpu.lisp does it (its header has the runner and the kernel's ABI): one kernel runs each opcode once an invocation
;;;; into a register that holds ABCD1234h, and the whole word is compared, so that a result that clears the upper half
;;;; shows. The reference is rdnaexec.lisp's, the numbers finite binary16s in the lower half and noise above. Left out: the
;;;; opcodes whose accuracy the guide gives as 0.51 ULP or worse (roots, reciprocals, exponent, logarithm, sine, cosine).
;;;;
;;;; What the card gave when it was asked by hand is in halfcard.lisp, which needs no card.

(in-package :isa.rdna)

(defvar *hg-dir* (symbol-value (find-symbol "*ROCMGPU-DIR*" :cl-user)))
(defconstant +hg-n+ 1024)
(defvar *hg-seed* 20261222)
(defun hg-rnd (n)
  (setq *hg-seed* (logand (+ (* *hg-seed* 6364136223846793005) 1442695040888963407) #xFFFFFFFFFFFFFFFF))
  (mod (ash *hg-seed* -33) n))
(defun hg-value ()
  "a finite binary16, half of them near 1, under 16 bits of noise that make no binary32 NaN (its payload is the card's own)"
  (logior (ash (logandc2 (hg-rnd 65536) #x80) 16)
          (ash (hg-rnd 2) 15) (ash (if (= (hg-rnd 2) 0) (hg-rnd 31) (+ 11 (hg-rnd 8))) 10) (hg-rnd 1024)))

(defparameter *hg-ops*
  (loop for (name fmt) in (rdna-encodings)
        for s = (rdna-exec-find-sem name)
        when (and s (lib.amdsrc:amd-dst16-p name) (member fmt '(vop1 vop2 vop3a) :test #'string=) (rdna-exec-body-safe-p (rdnas-body s))
                  (not (member name '(v_rcp_f16 v_rsq_f16 v_sqrt_f16 v_exp_f16 v_log_f16 v_sin_f16 v_cos_f16 v_fmaak_f16 v_fmamk_f16)
                               :test #'string=)))
          collect (list name (rdna-exec-src-uses (rdnas-body s)))))

(defun hg-word (name uses dst src)
  "NAME's VOP3 form, D in v[DST], S0 to S2 from v[SRC] on"
  (apply #'rdna-encode-vop3 name :vdst dst
         (loop for i below 3 for key in '(:src0 :src1 :src2) when (logbitp i uses) append (list key (rdna-vgpr-operand (+ src i))))))

(defun hg-kernel ()
  (let ((out nil))
    (macrolet ((e (form) `(multiple-value-bind (w n) ,form (dotimes (i n) (push (ldb (byte 32 (* 32 i)) w) out)))))
      (e (rdna-encode 's_load_dwordx2 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+))
      (e (rdna-encode 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6)))
      (e (rdna-encode 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0))
      (e (rdna-encode 'v_lshlrev_b32 :vdst 0 :src0 (rdna-inline-operand 10) :vsrc1 1))
      (e (rdna-encode 's_waitcnt :simm16 0))
      (dotimes (i 3) (e (rdna-encode 'global_load_dword :vdst (1+ i) :addr 0 :saddr 4 :offset (* 4 i))))
      (e (rdna-encode 's_waitcnt :simm16 0))
      (loop for (name uses) in *hg-ops* for k from 0
            do (e (rdna-encode 'v_mov_b32 :vdst 5 :src0 +src-literal+)) (push #xABCD1234 out)
               (e (hg-word name uses 5 1))
               (e (rdna-encode 'global_store_dword :addr 0 :data 5 :saddr 4 :offset (+ 512 (* 4 k)))))
      (e (rdna-encode 's_endpgm)))
    (reverse out)))

(defun hg-want (wave name uses in)
  (multiple-value-bind (w n) (hg-word name uses 5 1)
    (loop for i below n do (rdna-exec-prog-put i (ldb (byte 32 (* 32 i)) w)))
    (rdna-exec-set-nprog n)
    (setf (rdna-pc wave) 0)
    (loop for v in in for r from 1 do (rdna-vgpr-set32 wave r 0 v))
    (rdna-vgpr-set32 wave 5 0 #xABCD1234)
    (unless (= (rdna-exec-step wave) +rdna-exec-running+) (error "the executor refuses ~A" name))
    (rdna-vgpr-get32 wave 5 0)))

(defun hg-write (ext words)
  (with-open-file (f (format nil "~A/halfgpu.~A" *hg-dir* ext) :direction :output :element-type '(unsigned-byte 8)
                                                               :if-exists :supersede)
    (dolist (w words) (dotimes (b 4) (write-byte (ldb (byte 8 (* 8 b)) w) f)))))

(when (> (length *hg-ops*) 128) (error "~D opcodes: more than the 128 result words" (length *hg-ops*)))
(let ((in nil) (want nil) (wave (make-rdna)))
  (rdna-exec-init wave 1)
  (dotimes (g +hg-n+)
    (let* ((v (loop repeat 3 collect (hg-value))) (words (append v (make-list 125 :initial-element 0))))
      (push (append words (make-list 128 :initial-element 0)) in)
      (push (append words (loop for (name uses) in *hg-ops* collect (hg-want wave name uses v))
                    (make-list (- 128 (length *hg-ops*)) :initial-element 0))
            want)))
  (hg-write "in" (apply #'append (reverse in)))
  (hg-write "want" (apply #'append (reverse want))))
(with-open-file (f (format nil "~A/halfgpu.co" *hg-dir*) :direction :output :element-type '(unsigned-byte 8) :if-exists :supersede)
  (dolist (b (rdna-code-object (hg-kernel) :processor (symbol-value (find-symbol "*ROCMGPU-ISA*" :cl-user)) :vgprs 6 :sgprs 11))
    (write-byte b f)))
(with-open-file (f (format nil "~A/cases" *hg-dir*) :direction :output :if-exists :supersede)
  (format f "halfgpu ~D FFFFFFFF -1 0~%" +hg-n+))
(format t "~D opcodes with a 16-bit result on ~D invocations:~{ ~(~A~)~}~%" (length *hg-ops*) +hg-n+ (mapcar #'first *hg-ops*))
