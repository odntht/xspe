;;;; halfgpu.lisp - the exact float opcodes, 16-bit results and saturating sums on a card against the executor (rdna_half_gpu).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As semgpu.lisp does it (its header has the runner and the kernel's ABI): one kernel runs each opcode once an invocation
;;;; into a register that holds ABCD1234h, and the whole word is compared, so that a result that clears the upper half
;;;; shows. The reference is rdnaexec.lisp's. An opcode reads three finite binary16s under noise, three finite binary32s or
;;;; three integers, by its name. Left out: the opcodes whose accuracy the guide gives as 0.51 ULP or worse (roots,
;;;; reciprocals, exponent, logarithm, sine, cosine), V_DOT2C_F32_F16, whose last bit differs, subnormal binary32s, which
;;;; this kernel's mode flushes, and NaNs, whose payload is the card's own.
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

(defun hg-single ()
  "a finite binary32 whose products with another two stay normal: one in four a value where rounding shows"
  (if (= (hg-rnd 4) 0)
      (nth (hg-rnd 24) '(#x00000000 #x80000000 #x3F800000 #xBF800000 #x3F000000 #xBF000000 #x3EFFFFFF #x3FC00000 #xBFC00000 #x40200000
                         #x3F7FFFFF #xBF7FFFFF #x4F000000 #xCF000000 #x4EFFFFFF #x4F800000 #x4B000001 #xCB000001 #x4AFFFFFF #xB2000000
                         #x3E99999A #x42FF0000 #x477FE000 #xFF7FFFFF))
      (logior (ash (hg-rnd 2) 31) (ash (+ 97 (hg-rnd 61)) 23) (hg-rnd (ash 1 23)))))
(defun hg-integer ()
  "a dword, half of them near an end of a range"
  (if (= (hg-rnd 2) 0)
      (logior (ash (hg-rnd 65536) 16) (hg-rnd 65536))
      (wrap 32 (+ (nth (hg-rnd 6) '(0 #xFFFFFFFF #x7FFFFFFF #x80000000 #x7FFF #x8000)) (- (hg-rnd 64) 32)))))

(defparameter *hg-inexact*
  '(v_rcp_f16 v_rsq_f16 v_sqrt_f16 v_exp_f16 v_log_f16 v_sin_f16 v_cos_f16 v_rcp_f32 v_rcp_iflag_f32 v_rcp_legacy_f32 v_rsq_f32 v_rsq_legacy_f32
    v_sqrt_f32 v_exp_f32 v_log_f32 v_sin_f32 v_cos_f32 v_dot2c_f32_f16))
;; (name sources first clamp): the bits of the sources it reads, the VGPR of S0, VOP3's CLAMP
(defparameter *hg-ops*
  (append
   (loop for (name fmt) in (rdna-encodings)
         for s = (rdna-exec-find-sem name) for n = (string-downcase (string name))
         when (and s (member fmt '(vop1 vop2 vop3a) :test #'string=) (rdna-exec-body-safe-p (rdnas-body s)) (eql 0 (search "v_" n))
                   (or (lib.amdsrc:amd-dst16-p name) (search "_f32" n) (search "_f16" n)) (= (rdnas-width s) (if (lib.amdsrc:amd-dst16-p name) 16 32))
                   (not (member name *hg-inexact* :test #'string=))
                   (notany (lambda (x) (search x n)) '("v_cmp" "f64" "madak" "madmk" "fmaak" "fmamk" "interp" "div_fmas" "div_scale" "v_fma_mix" "v_pk_")))
           collect (list name (rdna-exec-src-uses (rdnas-body s))
                         (case (lib.amdsrc:amd-src-fwidth name 0) (16 1) (32 4) (t (if (lib.amdsrc:amd-dst16-p name) 1 7))) 0))
   ;; and with CLAMP what saturates, and V_MUL_LO_U16, which does not
   (loop for name in (cons 'v_mul_lo_u16 (mapcar #'first *rdna-clamps*))
         when (find name (rdna-encodings) :key #'first :test #'string=)
           collect (list name (rdna-exec-src-uses (or (rdna-clamp-body name) (rdnas-body (rdna-exec-find-sem name)))) 7 1))))

(defun hg-word (name uses dst src clamp)
  "NAME's VOP3 form, D in v[DST], S0 to S2 from v[SRC] on"
  (apply #'rdna-encode-vop3 name :vdst dst
         (append (when (= clamp 1) '(:clmp 1))
                 (loop for i below 3 for key in '(:src0 :src1 :src2) when (logbitp i uses) append (list key (rdna-vgpr-operand (+ src i)))))))

(defun hg-kernel ()
  (let ((out nil))
    (macrolet ((e (form) `(multiple-value-bind (w n) ,form (dotimes (i n) (push (ldb (byte 32 (* 32 i)) w) out)))))
      (e (rdna-encode 's_load_dwordx2 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+))
      (e (rdna-encode 's_lshl_b32 :sdst 10 :ssrc0 2 :ssrc1 (rdna-inline-operand 6)))
      (e (rdna-encode 'v_add_nc_u32 :vdst 1 :src0 10 :vsrc1 0))
      (e (rdna-encode 'v_lshlrev_b32 :vdst 0 :src0 (rdna-inline-operand 10) :vsrc1 1))
      (e (rdna-encode 's_waitcnt :simm16 0))
      (dotimes (i 9) (e (rdna-encode 'global_load_dword :vdst (1+ i) :addr 0 :saddr 4 :offset (* 4 i))))
      (e (rdna-encode 's_waitcnt :simm16 0))
      (loop for (name uses first clamp) in *hg-ops* for k from 0
            do (e (rdna-encode 'v_mov_b32 :vdst 10 :src0 +src-literal+)) (push #xABCD1234 out)
               (e (hg-word name uses 10 first clamp))
               (e (rdna-encode 'global_store_dword :addr 0 :data 10 :saddr 4 :offset (+ 512 (* 4 k)))))
      (e (rdna-encode 's_endpgm)))
    (reverse out)))

(defun hg-want (wave name uses first clamp in)
  (multiple-value-bind (w n) (hg-word name uses 10 first clamp)
    (loop for i below n do (rdna-exec-prog-put i (ldb (byte 32 (* 32 i)) w)))
    (rdna-exec-set-nprog n)
    (setf (rdna-pc wave) 0)
    (loop for v in in for r from 1 do (rdna-vgpr-set32 wave r 0 v))
    (rdna-vgpr-set32 wave 10 0 #xABCD1234)
    (unless (= (rdna-exec-step wave) +rdna-exec-running+) (error "the executor refuses ~A" name))
    (rdna-vgpr-get32 wave 10 0)))

(defun hg-write (ext words)
  (with-open-file (f (format nil "~A/halfgpu.~A" *hg-dir* ext) :direction :output :element-type '(unsigned-byte 8)
                                                               :if-exists :supersede)
    (dolist (w words) (dotimes (b 4) (write-byte (ldb (byte 8 (* 8 b)) w) f)))))

(when (> (length *hg-ops*) 128) (error "~D opcodes: more than the 128 result words" (length *hg-ops*)))
(let ((in nil) (want nil) (wave (make-rdna)))
  (rdna-exec-init wave 1)
  (dotimes (g +hg-n+)
    (let* ((v (append (loop repeat 3 collect (hg-value)) (loop repeat 3 collect (hg-single)) (loop repeat 3 collect (hg-integer))))
           (words (append v (make-list 119 :initial-element 0))))
      (push (append words (make-list 128 :initial-element 0)) in)
      (push (append words (loop for (name uses first clamp) in *hg-ops* collect (hg-want wave name uses first clamp v))
                    (make-list (- 128 (length *hg-ops*)) :initial-element 0))
            want)))
  (hg-write "in" (apply #'append (reverse in)))
  (hg-write "want" (apply #'append (reverse want))))
(with-open-file (f (format nil "~A/halfgpu.co" *hg-dir*) :direction :output :element-type '(unsigned-byte 8) :if-exists :supersede)
  (dolist (b (rdna-code-object (hg-kernel) :processor (symbol-value (find-symbol "*ROCMGPU-ISA*" :cl-user)) :vgprs 11 :sgprs 11))
    (write-byte b f)))
(with-open-file (f (format nil "~A/cases" *hg-dir*) :direction :output :if-exists :supersede)
  (format f "halfgpu ~D FFFFFFFF -1 0~%" +hg-n+))
(format t "~D opcodes on ~D invocations:~{ ~(~A~)~}~%" (length *hg-ops*) +hg-n+ (mapcar #'first *hg-ops*))
