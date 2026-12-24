;;;; sass128-host.lisp - Unified 128-bit NVSASS SPIR-V host helpers, bindless handle tracker, and SPH v4.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors ([SCARLETNX] sm86_translate.c, clc797sph.h)

(in-package :isa.nvsass)

;;; ---- Combined modifier sets for GUEST-FRONT :combine ----------------------------

(defparameter *sass128-modifier-sets*
  '((b-neg sat) (c-neg sat) (a-neg sat)
    (b-neg ftz) (c-neg ftz) (ftz sat)
    (b-abs b-neg) (b72 f75w2)
    (b78 b77) (b78 a-neg) (b78 b-neg) (b77 a-neg) (b77 b-neg)
    (signed x) (signed c-neg) (signed sh)
    (a-neg ftz) (a-abs ftz) (b80 pred-s-not) (hi right)
    ;; the flag sets of one game's shaders that no set above holds, up to three flags
    (c-neg ftz sat)
    (a-abs b-abs ftz) (a-neg b-neg ftz) (b-abs b-neg ftz) (a-abs c-neg ftz) (a-neg c-neg ftz)
    (c-abs c-neg ftz) (a-neg c-abs ftz) (a-abs c-abs ftz) (b-neg c-neg ftz)
    (b-neg b80 b90) (a-neg b-neg b80) (a-neg b-neg b90)
    (a-abs b80 pred-s-not) (b-neg b80 pred-s-not)
    (b-abs b60 b73) (b-neg b60 b73) (b60 b72)
    (pred-s-not signed) (hi w) (dc scr) (e ue)
    (a-abs b-neg ftz) (a-abs a-neg ftz) (a-neg b-abs ftz) (a-abs ftz sat) (a-neg ftz sat)
    (b-neg ftz sat) (b-abs ftz sat) (a-abs b-abs b80) (a-abs b80 b90) (b-abs b80 b90))
  "Field modifier pairs planned together by GUEST-FRONT (:combine).")

(defparameter *sm86-modifier-sets* *sass128-modifier-sets*
  "Compatibility alias for *SASS128-MODIFIER-SETS*.")

;;; ---- Bindless texture handle descriptor tags -----------------------------------

(defun sass128-btag-make (mode op bank1 off1 bank2 off2 imm)
  "Encode a bindless handle descriptor into u64: bit 63=1, 60..62 mode (1 cbuf,
   2 pair cbuf, 3 imm, 4 pair cbuf+imm), 59 op (0 OR, 1 ADD), 0..18 bank1:5|off1:14,
   20..51 bank2:5|off2:14 or imm32."
  (declare (type (unsigned-byte 8) mode op bank1 bank2)
           (type (unsigned-byte 32) off1 off2 imm))
  (logior (ash 1 63)
          (ash (logand mode 7) 60)
          (ash (logand op 1) 59)
          (logand bank1 31)
          (ash (logand off1 #x3FFF) 5)
          (if (or (= mode 3) (= mode 4))
              (ash (logand imm #xFFFFFFFF) 20)
              (logior (ash (logand bank2 31) 20) (ash (logand off2 #x3FFF) 25)))))

(defun sass128-btag-mode (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 3 60) tag))
(defun sass128-btag-op (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 1 59) tag))
(defun sass128-btag-bank1 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 5 0) tag))
(defun sass128-btag-off1 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 14 5) tag))
(defun sass128-btag-bank2 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 5 20) tag))
(defun sass128-btag-off2 (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 14 25) tag))
(defun sass128-btag-imm (tag) (declare (type (unsigned-byte 64) tag)) (ldb (byte 32 20) tag))

(defun sm86-btag-make (mode op bank1 off1 bank2 off2 imm)
  (declare (type (unsigned-byte 8) mode op bank1 bank2)
           (type (unsigned-byte 32) off1 off2 imm))
  (sass128-btag-make mode op bank1 off1 bank2 off2 imm))
(defun sm86-btag-mode (tag) (declare (type (unsigned-byte 64) tag)) (sass128-btag-mode tag))
(defun sm86-btag-op (tag) (declare (type (unsigned-byte 64) tag)) (sass128-btag-op tag))
(defun sm86-btag-bank1 (tag) (declare (type (unsigned-byte 64) tag)) (sass128-btag-bank1 tag))
(defun sm86-btag-off1 (tag) (declare (type (unsigned-byte 64) tag)) (sass128-btag-off1 tag))
(defun sm86-btag-bank2 (tag) (declare (type (unsigned-byte 64) tag)) (sass128-btag-bank2 tag))
(defun sm86-btag-off2 (tag) (declare (type (unsigned-byte 64) tag)) (sass128-btag-off2 tag))
(defun sm86-btag-imm (tag) (declare (type (unsigned-byte 64) tag)) (sass128-btag-imm tag))

(defun sass128-combine-tags (op t1 t2)
  "Combine two tracked bindless tags T1 and T2 by OP (0 OR, 1 ADD), 0 when unrepresentable."
  (declare (type (unsigned-byte 8) op) (type (unsigned-byte 64) t1 t2))
  (when (or (= t1 0) (= t2 0)) (return-from sass128-combine-tags 0))
  (let ((m1 (sass128-btag-mode t1)) (m2 (sass128-btag-mode t2)))
    (declare (type (unsigned-byte 8) m1 m2))
    (when (and (= m1 3) (= m2 3))
      (let* ((a (sass128-btag-imm t1)) (b (sass128-btag-imm t2))
             (v (logand (if (= op 0) (logior a b) (+ a b)) #xFFFFFFFF)))
        (declare (type (unsigned-byte 32) a b v))
        (return-from sass128-combine-tags (sass128-btag-make 3 0 0 0 0 0 v))))
    (when (and (= m2 3) (= (sass128-btag-imm t2) 0)) (return-from sass128-combine-tags t1))
    (when (and (= m1 3) (= (sass128-btag-imm t1) 0)) (return-from sass128-combine-tags t2))
    (when (and (= m1 3) (/= m2 3))
      (let ((tmp t1)) (setq t1 t2 t2 tmp m1 m2 m2 3)))
    (cond ((and (= m1 1) (= m2 1))
           (sass128-btag-make 2 op (sass128-btag-bank1 t1) (sass128-btag-off1 t1)
                              (sass128-btag-bank1 t2) (sass128-btag-off1 t2) 0))
          ((and (= m1 1) (= m2 3))
           (sass128-btag-make 4 op (sass128-btag-bank1 t1) (sass128-btag-off1 t1) 0 0 (sass128-btag-imm t2)))
          ((and (= m1 4) (= m2 3) (= (sass128-btag-op t1) op))
           (let* ((a (sass128-btag-imm t1)) (b (sass128-btag-imm t2))
                  (v (logand (if (= op 0) (logior a b) (+ a b)) #xFFFFFFFF)))
             (declare (type (unsigned-byte 32) a b v))
             (sass128-btag-make 4 op (sass128-btag-bank1 t1) (sass128-btag-off1 t1) 0 0 v)))
          (t 0))))

;;; ---- Bindless texture handle tracker --------------------------------------------

(defmacro define-sass128-handle-tracker (isa)
  "Define <ISA>-WRITES-REG-P, <ISA>-TRACK-WALK, and <ISA>-TRACK-HANDLE."
  (let* ((isa-sym (%sass128-sym isa))
         (insns (and (gethash isa-sym core::*isas*) (isa-insn-list isa-sym)))
         (op-id-fn (%sass128-sym isa-sym "-OP-ID"))
         (decode-fn (%sass128-sym isa-sym "-DECODE"))
         (writes-fn (%sass128-sym isa-sym "-WRITES-REG-P"))
         (walk-fn (%sass128-sym isa-sym "-TRACK-WALK"))
         (track-fn (%sass128-sym isa-sym "-TRACK-HANDLE")))
    (if (null insns)
        `(progn
           (eval-when (:compile-toplevel :load-toplevel :execute)
             (defun ,op-id-fn (name)
               (let ((i (find name (isa-insn-list ',isa-sym) :key #'insn-name)))
                 (and i (core::insn-index i)))))
           (defun ,track-fn (code i-block b-start b-end i-term i-a exitb pc reg)
             (declare (type (simple-array (unsigned-byte 128) (4096)) code)
                      (type (simple-array (unsigned-byte 32) (4096)) i-block i-a)
                      (type (simple-array (unsigned-byte 8) (4096)) i-term)
                      (type (simple-array (unsigned-byte 32) (1024)) b-start b-end)
                      (type (unsigned-byte 32) exitb pc reg)
                      (ignore code i-block b-start b-end i-term i-a exitb pc reg))
             0))
        (labels ((op (n)
                   (let ((i (find n insns :key #'insn-name)))
                     (and i (core::insn-index i))))
                 (ops-list (names)
                   (remove-duplicates (remove nil (mapcar #'op names))))
                 (op= (n) (let ((k (op n))) (and k `(= idx ,k))))
                 (op-or-list (names)
                   (let ((ks (ops-list names)))
                     (cond ((null ks) nil)
                           ((null (cdr ks)) `(= idx ,(car ks)))
                           (t `(or ,@(mapcar (lambda (k) `(= idx ,k)) ks))))))
                 (op-or (&rest names) (op-or-list names))
                 (case-if (names body)
                   (let ((ks (ops-list names)))
                     (when ks `((,ks ,body)))))
                 (walk-reg (u reg-form)
                   `(,walk-fn code i-block b-start b-end i-term i-a exitb
                              b prev ,u ,reg-form (+ depth 1) visited))
                 (src-tag (ir-ops cr-op cr-zero-op ur-op ri-ops r-or-u-fn)
                   `(cond
                      ,@(let ((c (op-or-list ir-ops)))
                          (when c `((,c (sass128-btag-make 3 0 0 0 0 0 (ldb (byte 32 32) w))))))
                      ,@(let ((c (and cr-op (op= cr-op))))
                          (when c `((,c (sass128-btag-make 1 0 (ldb (byte 5 54) w) (ldb (byte 14 40) w) 0 0 0)))))
                      ,@(let ((c (and cr-zero-op (op= cr-zero-op))))
                          (when c `((,c 0))))
                      ,@(let ((c (op= ur-op)))
                          (when c `((,c ,(walk-reg 1 '(ldb (byte 6 32) w))))))
                      ,@(let ((c (op-or-list ri-ops)))
                          (when c `((,c ,(funcall r-or-u-fn 64)))))
                      (t ,(funcall r-or-u-fn 32)))))
          `(progn
             (eval-when (:compile-toplevel :load-toplevel :execute)
               (defun ,op-id-fn (name)
                 (core::insn-index (or (find name (isa-insn-list ',isa-sym) :key #'insn-name)
                                       (error "sass128-host: unknown instruction ~S for ~S" name ',isa-sym)))))

             (defun ,writes-fn (idx w kind reg)
               "True when instruction IDX (word W) may write KIND (0 GPR, 1 UGPR) REG."
               (declare (type (unsigned-byte 32) idx kind reg) (type (unsigned-byte 128) w))
               (let ((rd (ldb (byte 8 16) w)))
                 (declare (type (unsigned-byte 32) rd))
                 (if (= kind 1)
                     (let ((urd (logand rd 63)))
                       (declare (type (unsigned-byte 32) urd))
                       (case idx
                         ,@(case-if '(umov-ir umov-ur
                                      uiadd3-rr uiadd3-ri uiadd3-ir
                                      uimad-rr uimad-ri uimad-ir
                                      uimnmx-rr uimnmx-ri uimnmx-ir
                                      usel-rr usel-ri usel-ir
                                      uflo-rr uflo-ri uflo-ir
                                      upopc-rr upopc-ri upopc-ir
                                      ubrev-rr ubrev-ri ubrev-ir
                                      usgxt-rr usgxt-ri usgxt-ir
                                      ulea-rr ulea-ri ulea-ir
                                      ulop3-rr ulop3-ri ulop3-ir
                                      ushf-rr ushf-ri ushf-ir
                                      uprmt-rr uprmt-ri uprmt-ir
                                      up2ur-rr up2ur-ri up2ur-ir
                                      s2ur r2ur uvote redux)
                                    '(= urd reg))
                         ,@(case-if '(uimad-wide-rr uimad-wide-ri uimad-wide-ir)
                                    '(< (logand (- reg urd) 63) 2))
                         ,@(case-if '(uldc uldc-idx)
                                    '(let ((ty (ldb (byte 3 73) w)))
                                       (or (= urd reg) (and (= ty 5) (= (logand (+ urd 1) 63) reg)))))
                         (otherwise nil)))
                     (case idx
                       ,@(case-if '(nop depbar bssy bsync break errbar
                                    warpsync-rr warpsync-ir warpsync-cr warpsync-ur
                                    bra exit kill stub-set stub-end bmov-r bmov-bi bmov-bl
                                    isetp-rr isetp-ir isetp-cr isetp-ur
                                    uisetp-rr uisetp-ri uisetp-ir
                                    plop3 uplop3 psetp r2p-rr r2p-ir r2p-cr r2p-ur
                                    fsetp-rr fsetp-ir fsetp-cr fsetp-ur dsetp-rr
                                    hsetp2-rr hsetp2-ri hsetp2-rc
                                    ast stg stg-nou sts sts-nou stl stl-nou isbewr
                                    bar membar red atoms-popc-inc sust-p sured
                                    umov-ir umov-ur uldc uldc-idx
                                    uiadd3-rr uiadd3-ri uiadd3-ir
                                    uimad-rr uimad-ri uimad-ir
                                    uimad-wide-rr uimad-wide-ri uimad-wide-ir
                                    uimnmx-rr uimnmx-ri uimnmx-ir
                                    usel-rr usel-ri usel-ir
                                    uflo-rr uflo-ri uflo-ir
                                    upopc-rr upopc-ri upopc-ir
                                    ubrev-rr ubrev-ri ubrev-ir
                                    usgxt-rr usgxt-ri usgxt-ir
                                    ulea-rr ulea-ri ulea-ir
                                    ulop3-rr ulop3-ri ulop3-ir
                                    ushf-rr ushf-ri ushf-ir
                                    uprmt-rr uprmt-ri uprmt-ir
                                    up2ur-rr up2ur-ri up2ur-ir
                                    s2ur r2ur uvote redux)
                                  'nil)
                       ,@(case-if '(ldc)
                                  '(let ((sz (ldb (byte 3 73) w)))
                                     (or (= rd reg) (and (= sz 5) (= (logand (+ rd 1) 255) reg)))))
                       ,@(case-if '(imad-wide-rr imad-wide-ri imad-wide-rc imad-wide-ir
                                    imad-wide-cr imad-wide-ur imad-wide-ru
                                    cs2r lepc
                                    dadd-rr dadd-ri dadd-rc dadd-ir dadd-cr dadd-ur dadd-ru
                                    dmul-rr dmul-ir dmul-cr dmul-ur
                                    dfma-rr dfma-ri dfma-rc dfma-ir dfma-cr dfma-ur dfma-ru
                                    f2f64-rr f2f64-ir f2f64-cr f2f64-ur
                                    f2i64-rr f2i64-ir f2i64-cr f2i64-ur
                                    i2f64-rr i2f64-ir i2f64-cr i2f64-ur)
                                  '(< (logand (- reg rd) 255) 2))
                       ,@(case-if '(ldg ldg-nou lds ldl)
                                  '(let* ((sz (ldb (byte 3 73) w))
                                          (cnt (cond ((<= sz 4) 1) ((= sz 5) 2) (t 4))))
                                     (declare (type (unsigned-byte 32) sz cnt))
                                     (< (logand (- reg rd) 255) cnt)))
                       ,@(case-if '(ald)
                                  '(< (logand (- reg rd) 255) (+ (ldb (byte 2 74) w) 1)))
                       ,@(case-if '(tex tex-b tex-u tld tld-u tld4 tld4-b tld4-u
                                    txq txq-b txq-u tmml txd txd-u)
                                  '(let ((rd2 (ldb (byte 8 64) w))
                                         (n (logcount (ldb (byte 4 72) w))))
                                     (declare (type (unsigned-byte 32) rd2 n))
                                     (if (< rd2 255)
                                         (or (< (logand (- reg rd) 255) (min n 2))
                                             (and (> n 2) (< (logand (- reg rd2) 255) (- n 2))))
                                         (< (logand (- reg rd) 255) n))))
                       ,@(case-if '(suld-p ldsm hmma)
                                  '(< (logand (- reg rd) 255) 4))
                       (otherwise (= rd reg))))))

             (defun ,walk-fn (code i-block b-start b-end i-term i-a exitb b end-pc kind reg depth visited)
               "Resolve KIND (0 GPR, 1 UGPR) REG backwards from word END-PC (#xFFFFFFFF: preds only) in block B."
               (declare (type (simple-array (unsigned-byte 128) (4096)) code)
                        (type (simple-array (unsigned-byte 32) (4096)) i-block i-a)
                        (type (simple-array (unsigned-byte 8) (4096)) i-term)
                        (type (simple-array (unsigned-byte 32) (1024)) b-start b-end)
                        (type (unsigned-byte 32) exitb b end-pc kind reg depth)
                        (type (unsigned-byte 64) visited))
               (when (if (= kind 1) (= reg 63) (= reg 255))
                 (return-from ,walk-fn (sass128-btag-make 3 0 0 0 0 0 0)))
               (when (> depth 12) (return-from ,walk-fn 0))
               (let ((start (aref b-start b)) (i end-pc))
                 (declare (type (unsigned-byte 32) start i))
                 (unless (= end-pc #xFFFFFFFF)
                   (loop
                     (when (<= i end-pc)
                       (let* ((w (aref code i)) (idx (,decode-fn w)))
                         (declare (type (unsigned-byte 128) w) (type (unsigned-byte 32) idx))
                         (when (,writes-fn idx w kind reg)
                           (unless (and (= (ldb (byte 1 15) w) 0) (= (ldb (byte 3 12) w) 7))
                             (return-from ,walk-fn 0))
                           (let ((rd (if (= kind 1) (ldb (byte 6 16) w) (ldb (byte 8 16) w)))
                                 (prev (if (> i start) (- i 1) #xFFFFFFFF)))
                             (declare (type (unsigned-byte 32) rd prev))
                             (unless (= rd reg)
                               (unless ,(or (op-or 'ldc 'uldc 'uldc-idx 'cs2r) 'nil)
                                 (return-from ,walk-fn 0)))
                             (return-from ,walk-fn
                               (case idx
                                 ,@(case-if '(cs2r)
                                            '(if (= (ldb (byte 8 72) w) 255)
                                                 (sass128-btag-make 3 0 0 0 0 0 0)
                                                 0))
                                 ,@(case-if '(mov-ir)
                                            '(if (= (ldb (byte 4 72) w) 15)
                                                 (sass128-btag-make 3 0 0 0 0 0 (ldb (byte 32 32) w))
                                                 0))
                                 ,@(case-if '(mov-cr)
                                            '(if (and (= (ldb (byte 4 72) w) 15) (= (ldb (byte 1 91) w) 0))
                                                 (sass128-btag-make 1 0 (ldb (byte 5 54) w) (ldb (byte 14 40) w) 0 0 0)
                                                 0))
                                 ,@(case-if '(mov-rr)
                                            `(if (= (ldb (byte 4 72) w) 15)
                                                 ,(walk-reg 0 '(ldb (byte 8 32) w))
                                                 0))
                                 ,@(case-if '(mov-ur)
                                            `(if (= (ldb (byte 4 72) w) 15)
                                                 ,(walk-reg 1 '(ldb (byte 6 32) w))
                                                 0))
                                 ,@(case-if '(umov-ir)
                                            '(sass128-btag-make 3 0 0 0 0 0 (ldb (byte 32 32) w)))
                                 ,@(case-if '(umov-ur)
                                            (walk-reg 1 '(ldb (byte 6 32) w)))
                                 ,@(case-if '(r2ur)
                                            (walk-reg 0 '(ldb (byte 8 24) w)))
                                 ,@(case-if '(uldc)
                                            '(let ((ty (ldb (byte 3 73) w))
                                                   (bindless (ldb (byte 1 91) w))
                                                   (off (ldb (byte 16 38) w))
                                                   (hi (if (/= rd reg) 4 0)))
                                               (declare (type (unsigned-byte 32) ty bindless off hi))
                                               (let* ((ba (logand (+ off hi) #xFFFFFFFF))
                                                      (wo (ash ba -2)))
                                                 (declare (type (unsigned-byte 32) ba wo))
                                                 (if (and (= bindless 0) (or (= ty 4) (= ty 5)) (= (logand ba 3) 0) (< wo 16384))
                                                     (sass128-btag-make 1 0 (ldb (byte 5 54) w) wo 0 0 0)
                                                     0))))
                                 ,@(case-if '(uldc-idx)
                                            `(let* ((ty (ldb (byte 3 73) w))
                                                    (bank (ldb (byte 5 54) w))
                                                    (raw (ldb (byte 16 38) w))
                                                    (sext (if (logbitp 15 raw) (logior raw #xFFFF0000) raw))
                                                    (ua (ldb (byte 6 24) w))
                                                    (hi (if (/= rd reg) 4 0))
                                                    (rtag ,(walk-reg 1 'ua)))
                                               (declare (type (unsigned-byte 32) ty bank raw sext ua hi)
                                                        (type (unsigned-byte 64) rtag))
                                               (if (and (/= rtag 0) (= (sass128-btag-mode rtag) 3) (or (= ty 4) (= ty 5)))
                                                   (let* ((rv (sass128-btag-imm rtag))
                                                          (ba (logand (+ rv sext hi) #xFFFFFFFF))
                                                          (wo (ash ba -2)))
                                                     (declare (type (unsigned-byte 32) rv ba wo))
                                                     (if (and (= (logand ba 3) 0) (< wo 16384))
                                                         (sass128-btag-make 1 0 bank wo 0 0 0)
                                                         0))
                                                   0)))
                                 ,@(case-if '(ldc)
                                            `(let* ((mode (ldb (byte 2 78) w))
                                                    (sz (ldb (byte 3 73) w))
                                                    (bank (ldb (byte 5 54) w))
                                                    (raw (ldb (byte 16 38) w))
                                                    (sext (if (logbitp 15 raw) (logior raw #xFFFF0000) raw))
                                                    (ra (ldb (byte 8 24) w))
                                                    (hi (if (/= rd reg) 4 0))
                                                    (rtag (if (= ra 255)
                                                              (sass128-btag-make 3 0 0 0 0 0 0)
                                                              ,(walk-reg 0 'ra))))
                                               (declare (type (unsigned-byte 32) mode sz bank raw sext ra hi)
                                                        (type (unsigned-byte 64) rtag))
                                               (if (and (/= rtag 0) (= (sass128-btag-mode rtag) 3) (or (= sz 4) (= sz 5))
                                                        (or (= mode 0) (= mode 2)))
                                                   (let* ((rv (sass128-btag-imm rtag))
                                                          (eb (if (= mode 2) (logand (+ bank (ash rv -16)) 31) bank))
                                                          (ro (if (= mode 2) (logand rv #xFFFF) rv))
                                                          (ba (logand (+ ro sext hi) #xFFFFFFFF))
                                                          (wo (ash ba -2)))
                                                     (declare (type (unsigned-byte 32) rv eb ro ba wo))
                                                     (if (and (= (logand ba 3) 0) (< wo 16384))
                                                         (sass128-btag-make 1 0 eb wo 0 0 0)
                                                         0))
                                                   0)))
                                 ,@(case-if '(lop3-rr lop3-ri lop3-rc lop3-ir lop3-cr lop3-ur lop3-ru
                                              ulop3-rr ulop3-ri ulop3-ir)
                                            `(let* ((uform (if ,(or (op-or 'ulop3-rr 'ulop3-ri 'ulop3-ir) 'nil) 1 0))
                                                    (cx (if ,(or (op-or 'lop3-rc 'lop3-cr) 'nil) (ldb (byte 1 91) w) 0))
                                                    (pand (ldb (byte 1 80) w))
                                                    (psall (ldb (byte 4 87) w))
                                                    (lut (ldb (byte 8 72) w))
                                                    (ra (if (= uform 1) (ldb (byte 6 24) w) (ldb (byte 8 24) w))))
                                               (declare (type (unsigned-byte 32) uform cx pand psall lut ra))
                                               (if (or (/= cx 0) (/= pand 0) (/= psall 15))
                                                   0
                                                   (let* ((ta ,(walk-reg 'uform 'ra))
                                                          (tb ,(src-tag '(lop3-ir ulop3-ir) 'lop3-cr nil 'lop3-ur
                                                                        '(lop3-ri lop3-rc lop3-ru ulop3-ri)
                                                                        (lambda (pos) (walk-reg 'uform `(if (= uform 1) (ldb (byte 6 ,pos) w) (ldb (byte 8 ,pos) w))))))
                                                          (tc ,(src-tag '(lop3-ri ulop3-ri) 'lop3-rc nil 'lop3-ru nil
                                                                        (lambda (pos)
                                                                          (declare (ignore pos))
                                                                          (walk-reg 'uform '(if (= uform 1) (ldb (byte 6 64) w) (ldb (byte 8 64) w)))))))
                                                     (declare (type (unsigned-byte 64) ta tb tc))
                                                     (case lut
                                                       (#xF0 ta) (#xCC tb) (#xAA tc)
                                                       (#xFC (sass128-combine-tags 0 ta tb))
                                                       (#xFA (sass128-combine-tags 0 ta tc))
                                                       (#xEE (sass128-combine-tags 0 tb tc))
                                                       (#xFE (sass128-combine-tags 0 (sass128-combine-tags 0 ta tb) tc))
                                                       ((#xC0 #xA0 #x88 #x3C #x5A #x66)
                                                        (let* ((x (if (or (= lut #xC0) (= lut #xA0) (= lut #x3C) (= lut #x5A)) ta tb))
                                                               (y (if (or (= lut #xC0) (= lut #x3C)) tb tc)))
                                                          (declare (type (unsigned-byte 64) x y))
                                                          (if (and (/= x 0) (/= y 0)
                                                                   (= (sass128-btag-mode x) 3) (= (sass128-btag-mode y) 3))
                                                              (let* ((xv (sass128-btag-imm x)) (yv (sass128-btag-imm y))
                                                                     (v (if (or (= lut #xC0) (= lut #xA0) (= lut #x88))
                                                                            (logand xv yv) (logxor xv yv))))
                                                                (declare (type (unsigned-byte 32) xv yv v))
                                                                (sass128-btag-make 3 0 0 0 0 0 v))
                                                              0)))
                                                       (otherwise 0))))))
                                 ,@(case-if '(iadd3-rr iadd3-ri iadd3-rc iadd3-ir iadd3-cr iadd3-ur iadd3-ru
                                              uiadd3-rr uiadd3-ri uiadd3-ir)
                                            `(let* ((uform (if ,(or (op-or 'uiadd3-rr 'uiadd3-ri 'uiadd3-ir) 'nil) 1 0))
                                                    (cx (if ,(or (op-or 'iadd3-rc 'iadd3-cr) 'nil) (ldb (byte 1 91) w) 0))
                                                    (xbit (ldb (byte 1 74) w))
                                                    (aneg (ldb (byte 1 72) w))
                                                    (sform (if ,(or (op-or 'iadd3-ri 'iadd3-rc 'iadd3-ru 'uiadd3-ri) 'nil) 1 0))
                                                    (bneg (ldb (byte 1 (if (= sform 1) 75 63)) w))
                                                    (cneg (ldb (byte 1 (if (= sform 1) 63 75)) w))
                                                    (ra (if (= uform 1) (ldb (byte 6 24) w) (ldb (byte 8 24) w))))
                                               (declare (type (unsigned-byte 32) uform cx xbit aneg sform bneg cneg ra))
                                               (if (or (/= cx 0) (/= xbit 0) (/= aneg 0) (/= bneg 0) (/= cneg 0))
                                                   0
                                                   (let* ((ta ,(walk-reg 'uform 'ra))
                                                          (tb ,(src-tag '(iadd3-ir uiadd3-ir) 'iadd3-cr nil 'iadd3-ur
                                                                        '(iadd3-ri iadd3-rc iadd3-ru uiadd3-ri)
                                                                        (lambda (pos) (walk-reg 'uform `(if (= uform 1) (ldb (byte 6 ,pos) w) (ldb (byte 8 ,pos) w))))))
                                                          (tc ,(src-tag '(iadd3-ri uiadd3-ri) 'iadd3-rc nil 'iadd3-ru nil
                                                                        (lambda (pos)
                                                                          (declare (ignore pos))
                                                                          (walk-reg 'uform '(if (= uform 1) (ldb (byte 6 64) w) (ldb (byte 8 64) w)))))))
                                                     (declare (type (unsigned-byte 64) ta tb tc))
                                                     (sass128-combine-tags 1 (sass128-combine-tags 1 ta tb) tc)))))
                                 ,@(case-if '(lea-rr lea-ri lea-rc lea-ir lea-cr lea-ur lea-ru ulea-rr ulea-ri ulea-ir)
                                            `(let* ((uform (if ,(or (op-or 'ulea-rr 'ulea-ri 'ulea-ir) 'nil) 1 0))
                                                    (cx (if ,(or (op-or 'lea-rc 'lea-cr) 'nil) (ldb (byte 1 91) w) 0))
                                                    (neg (ldb (byte 1 72) w))
                                                    (xbit (ldb (byte 1 74) w))
                                                    (shift (ldb (byte 5 75) w))
                                                    (hi (ldb (byte 1 80) w))
                                                    (bneg (if ,(or (op-or 'lea-rr 'lea-cr 'lea-ur 'ulea-rr) 'nil)
                                                              (ldb (byte 1 63) w) 0))
                                                    (ra (if (= uform 1) (ldb (byte 6 24) w) (ldb (byte 8 24) w))))
                                               (declare (type (unsigned-byte 32) uform cx neg xbit shift hi bneg ra))
                                               (if (or (/= cx 0) (/= neg 0) (/= xbit 0) (/= hi 0) (/= bneg 0))
                                                   0
                                                   (let* ((ta ,(walk-reg 'uform 'ra))
                                                          (tb ,(src-tag '(lea-ir ulea-ir) 'lea-cr nil 'lea-ur
                                                                        '(lea-ri lea-rc lea-ru ulea-ri)
                                                                        (lambda (pos) (walk-reg 'uform `(if (= uform 1) (ldb (byte 6 ,pos) w) (ldb (byte 8 ,pos) w)))))))
                                                     (declare (type (unsigned-byte 64) ta tb))
                                                     (cond ((= shift 0) (sass128-combine-tags 1 ta tb))
                                                           ((and (/= ta 0) (= (sass128-btag-mode ta) 3))
                                                            (let ((sa (sass128-btag-make 3 0 0 0 0 0
                                                                                         (logand (ash (sass128-btag-imm ta) shift) #xFFFFFFFF))))
                                                              (declare (type (unsigned-byte 64) sa))
                                                              (sass128-combine-tags 1 sa tb)))
                                                           (t 0))))))
                                 ,@(case-if '(shf-rr shf-ri shf-rc shf-ir shf-cr shf-ur shf-ru ushf-rr ushf-ri ushf-ir)
                                            `(let* ((uform (if ,(or (op-or 'ushf-rr 'ushf-ri 'ushf-ir) 'nil) 1 0))
                                                    (cx (if ,(or (op-or 'shf-rc 'shf-cr) 'nil) (ldb (byte 1 91) w) 0))
                                                    (dtype (ldb (byte 2 73) w))
                                                    (wrap5 (ldb (byte 1 75) w))
                                                    (right (ldb (byte 1 76) w))
                                                    (hi (ldb (byte 1 80) w))
                                                    (ra (if (= uform 1) (ldb (byte 6 24) w) (ldb (byte 8 24) w))))
                                               (declare (type (unsigned-byte 32) uform cx dtype wrap5 right hi ra))
                                               (if (and (= cx 0) (= hi 0) (>= dtype 2))
                                                   (let ((tsh ,(src-tag '(shf-ir ushf-ir) nil 'shf-cr 'shf-ur
                                                                        '(shf-ri shf-rc shf-ru ushf-ri)
                                                                        (lambda (pos) (walk-reg 'uform `(if (= uform 1) (ldb (byte 6 ,pos) w) (ldb (byte 8 ,pos) w))))))
                                                         (ta ,(walk-reg 'uform 'ra)))
                                                     (declare (type (unsigned-byte 64) tsh ta))
                                                     (if (and (/= tsh 0) (= (sass128-btag-mode tsh) 3)
                                                              (/= ta 0) (= (sass128-btag-mode ta) 3))
                                                         (let* ((sh (sass128-btag-imm tsh))
                                                                (iv (sass128-btag-imm ta))
                                                                (n (if (= wrap5 1) (logand sh 31) (if (< sh 32) sh 32))))
                                                           (declare (type (unsigned-byte 32) sh iv n))
                                                           (if (= right 0)
                                                               (let ((v (if (< n 32) (logand (ash iv n) #xFFFFFFFF) 0)))
                                                                 (declare (type (unsigned-byte 32) v))
                                                                 (sass128-btag-make 3 0 0 0 0 0 v))
                                                               (let* ((rc-field (if (= uform 1) (ldb (byte 6 64) w) (ldb (byte 8 64) w)))
                                                                      (rc-zero (cond ,@(let ((c (op-or 'shf-ri 'ushf-ri 'shf-rc))) (when c `((,c nil))))
                                                                                     ,@(let ((c (op= 'shf-ru))) (when c `((,c (= (ldb (byte 6 32) w) 63)))))
                                                                                     (t (= rc-field (if (= uform 1) 63 255))))))
                                                                 (declare (type (unsigned-byte 32) rc-field))
                                                                 (if rc-zero
                                                                     (let* ((sv (if (and (= dtype 2) (logbitp 31 iv))
                                                                                    (logior iv (ash -1 32))
                                                                                    iv))
                                                                            (v (if (< n 32)
                                                                                   (logand (ash sv (- n)) #xFFFFFFFF)
                                                                                   (if (and (= dtype 2) (logbitp 31 iv)) #xFFFFFFFF 0))))
                                                                       (declare (type (signed-byte 33) sv) (type (unsigned-byte 32) v))
                                                                       (sass128-btag-make 3 0 0 0 0 0 v))
                                                                     (let ((tc (cond ,@(let ((c (op-or 'shf-ri 'ushf-ri)))
                                                                                         (when c `((,c (sass128-btag-make 3 0 0 0 0 0 (ldb (byte 32 32) w))))))
                                                                                     ,@(let ((c (op= 'shf-rc))) (when c `((,c 0))))
                                                                                     ,@(let ((c (op= 'shf-ru))) (when c `((,c ,(walk-reg 1 '(ldb (byte 6 32) w))))))
                                                                                     (t ,(walk-reg 'uform 'rc-field)))))
                                                                       (declare (type (unsigned-byte 64) tc))
                                                                       (if (and (/= tc 0) (= (sass128-btag-mode tc) 3))
                                                                           (let* ((hiw (sass128-btag-imm tc))
                                                                                  (v (cond ((= n 0) iv)
                                                                                           ((< n 32)
                                                                                            (logand (logior (ash iv (- n))
                                                                                                            (ash hiw (- 32 n)))
                                                                                                    #xFFFFFFFF))
                                                                                           ((= n 32) hiw)
                                                                                           (t 0))))
                                                                             (declare (type (unsigned-byte 32) hiw v))
                                                                             (sass128-btag-make 3 0 0 0 0 0 v))
                                                                           0))))))
                                                         0))
                                                   0)))
                                 ,@(case-if '(sel-rr sel-ir sel-cr sel-ur usel-rr usel-ri usel-ir)
                                            `(let* ((uform (if ,(or (op-or 'usel-rr 'usel-ri 'usel-ir) 'nil) 1 0))
                                                    (cx (if ,(or (op= 'sel-cr) 'nil) (ldb (byte 1 91) w) 0))
                                                    (ra (if (= uform 1) (ldb (byte 6 24) w) (ldb (byte 8 24) w))))
                                               (declare (type (unsigned-byte 32) uform cx ra))
                                               (if (/= cx 0)
                                                   0
                                                   (let* ((ta ,(walk-reg 'uform 'ra))
                                                          (tb ,(src-tag '(sel-ir usel-ir) 'sel-cr nil 'sel-ur '(usel-ri)
                                                                        (lambda (pos) (walk-reg 'uform `(if (= uform 1) (ldb (byte 6 ,pos) w) (ldb (byte 8 ,pos) w)))))))
                                                     (declare (type (unsigned-byte 64) ta tb))
                                                     (if (and (/= ta 0) (= ta tb)) ta 0)))))
                                 (otherwise 0)))))))
                     (when (<= i start) (return))
                     (setq i (- i 1))))
                 (when (or (= b 0) (>= b 64) (logbitp b visited))
                   (return-from ,walk-fn 0))
                 (let ((next-vis (logior visited (ash 1 b)))
                       (agreed 0)
                       (npreds 0))
                   (declare (type (unsigned-byte 32) npreds)
                            (type (unsigned-byte 64) next-vis agreed))
                   (dotimes (pb exitb)
                     (let* ((pe (aref b-end pb)) (ptm (aref i-term pe))
                            (edge (or (and (or (= ptm 0) (= ptm 2) (= ptm 5)) (= (+ pe 1) start))
                                      (and (or (= ptm 1) (= ptm 2)) (= (aref i-block (aref i-a pe)) b)))))
                       (declare (type (unsigned-byte 32) pe) (type (unsigned-byte 8) ptm))
                       (when edge
                         (setq npreds (+ npreds 1))
                         (let ((tpred (,walk-fn code i-block b-start b-end i-term i-a exitb
                                                pb pe kind reg (+ depth 1) next-vis)))
                           (declare (type (unsigned-byte 64) tpred))
                           (when (= tpred 0) (return-from ,walk-fn 0))
                           (if (= agreed 0)
                               (setq agreed tpred)
                               (unless (= agreed tpred) (return-from ,walk-fn 0)))))))
                   (if (> npreds 0) agreed 0))))

             (defun ,track-fn (code i-block b-start b-end i-term i-a exitb pc reg)
               "Trace bindless handle GPR REG at word PC -> descriptor tag (bit 63=1), 0 when unresolved."
               (declare (type (simple-array (unsigned-byte 128) (4096)) code)
                        (type (simple-array (unsigned-byte 32) (4096)) i-block i-a)
                        (type (simple-array (unsigned-byte 8) (4096)) i-term)
                        (type (simple-array (unsigned-byte 32) (1024)) b-start b-end)
                        (type (unsigned-byte 32) exitb pc reg))
               (when (or (= pc 0) (= reg 255)) (return-from ,track-fn 0))
               (let* ((b (aref i-block pc)) (start (aref b-start b)))
                 (declare (type (unsigned-byte 32) b start))
                 (,walk-fn code i-block b-start b-end i-term i-a exitb
                           b (if (> pc start) (- pc 1) #xFFFFFFFF) 0 reg 0 0))))))))

(defmacro define-sass128-handle-tracker-for-model ()
  `(define-sass128-handle-tracker ,(%sass128-sym (nvsass-sem-isa))))

(define-sass128-handle-tracker-for-model)

;;; ---- Shader Program Header v4 (32 words, clc797sph.h) ---------------------------

(defconstant +sph4-words+ 32)
(defconstant +sph-type-vtg+ 1)
(defconstant +sph-type-ps+ 2)
(defconstant +sph4-imap-bit+ (- 192 (/ #x80 4)))
(defconstant +sph4-omap-bit+ (- 432 (/ #x80 4)))
(defconstant +sph4-refused-output+ 1)
(defconstant +sph4-refused-input+ 2)
(defconstant +sph4-refused-interp+ 3)
(defconstant +sph4-refused-type+ 4)
(defconstant +sph4-refused-room+ 5)

(declaim (type (unsigned-byte 32) *sass128-sph4-refused* *sm86-sph4-refused*))
(defparameter *sass128-sph4-refused* 0)
(defparameter *sm86-sph4-refused* 0)

(defmacro sass128-sph4-bits (words b w)
  `(logand (ash (aref ,words (ash ,b -5)) (- (logand ,b 31))) ,(- (ash 1 w) 1)))

(defmacro sass128-sph4-refuse (kind a)
  `(let ((code (+ (ash ,kind 12) ,a)))
     (setq *sass128-sph4-refused* code
           *sm86-sph4-refused* code)
     (return-from sass128-sph4-iface 0)))

(defun sass128-sph4-input (words a)
  "What the 32-word SPH v4 WORDS says of the input attribute word at byte address A."
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type (unsigned-byte 32) a))
  (let ((n (ash a -2))
        (ty (logand (aref words 0) #x1F)))
    (declare (type (unsigned-byte 32) n ty))
    (cond ((>= a #x400) 0)
          ((/= ty +sph-type-ps+) (sass128-sph4-bits words (+ +sph4-imap-bit+ n) 1))
          ((< a #x80) (sass128-sph4-bits words (+ +sph4-imap-bit+ n) 1))
          ((< a #x280) (sass128-sph4-bits words (+ 192 (* 2 (- n #x20))) 2))
          ((< a #x2A0) (sass128-sph4-bits words (+ 448 (* 2 (- n #xA0))) 2))
          ((< a #x2C0) 0)
          ((< a #x300) (sass128-sph4-bits words (+ 464 (- n #xB0)) 1))
          ((< a #x3A0) (sass128-sph4-bits words (+ 480 (* 2 (- n #xC0))) 2))
          (t 0))))

(defun sass128-sph4-output (words a)
  "1 if the type 1 SPH v4 WORDS says its program writes the output attribute word at byte address A."
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type (unsigned-byte 32) a))
  (let ((ty (logand (aref words 0) #x1F)))
    (declare (type (unsigned-byte 32) ty))
    (if (or (>= a #x400) (>= (+ +sph4-omap-bit+ (ash a -2)) (* 32 +sph4-words+))
            (/= ty +sph-type-vtg+))
        0
        (sass128-sph4-bits words (+ +sph4-omap-bit+ (ash a -2)) 1))))

(defun sass128-sph4-dual (a b out)
  "OUT: 32-word header of dual vertex program A and B (B's control word, union of IMAP/OMAP maps)."
  (declare (type (simple-array (unsigned-byte 32) (32)) a b out))
  (dotimes (i +sph4-words+)
    (setf (aref out i)
          (if (< (* 32 i) +sph4-imap-bit+) (aref b i) (logior (aref a i) (aref b i)))))
  out)

(defun sass128-sph4-first (words lo hi)
  "First bit in [LO, HI) set in WORDS, or HI."
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type (unsigned-byte 32) lo hi))
  (let ((k lo))
    (declare (type (unsigned-byte 32) k))
    (loop while (and (< k hi) (= (logand (ash (aref words (ash k -5)) (- (logand k 31))) 1) 0))
          do (setq k (+ k 1)))
    k))

(defun sass128-sph4-omap-gap (words lo-addr hi-addr)
  "First attribute byte address in [LO-ADDR, HI-ADDR) set in WORDS's OMAP, or #x400."
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type (unsigned-byte 32) lo-addr hi-addr))
  (let* ((lo (+ +sph4-omap-bit+ (ash lo-addr -2)))
         (hi (min (* 32 +sph4-words+) (+ +sph4-omap-bit+ (ash hi-addr -2))))
         (k (sass128-sph4-first words lo hi)))
    (declare (type (unsigned-byte 32) lo hi k))
    (if (< k hi) (* 4 (- k +sph4-omap-bit+)) #x400)))

(defun sass128-sph4-legacy-base (g)
  "First attribute byte address of legacy varying group G (0..3 colors, 4 fog, 5..14 texcoords)."
  (declare (type (unsigned-byte 32) g))
  (cond ((< g 4) (+ #x280 (* 16 g)))
        ((= g 4) #x2E8)
        (t (+ #x300 (* 16 (- g 5))))))

(defun sass128-sph4-in (in-map in-scale a slot c scale)
  (declare (type (simple-array (unsigned-byte 16) (256)) in-map in-scale)
           (type (unsigned-byte 32) a slot c scale))
  (setf (aref in-map (ash a -2)) (+ 1 (* 4 slot) c)
        (aref in-scale (ash a -2)) (if (= scale 0) 0 (+ 1 (ash scale -2))))
  nil)

(defun sass128-sph4-vs-varying (words f out-word outs used-var a nwords loc)
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type shade-iface f)
           (type (simple-array (unsigned-byte 16) (128)) out-word)
           (type (unsigned-byte 32) outs used-var a nwords loc))
  (let ((any 0))
    (declare (type (unsigned-byte 32) any))
    (dotimes (c nwords) (setq any (logior any (sass128-sph4-output words (+ a (* 4 c))))))
    (when (= any 0) (return-from sass128-sph4-vs-varying outs))
    (when (logbitp loc used-var) (return-from sass128-sph4-vs-varying #xFFFFFFFE))
    (when (>= outs 32) (return-from sass128-sph4-vs-varying #xFFFFFFFF))
    (shade-iface-output f outs (gfx-code shade-slot varying) loc)
    (dotimes (c nwords) (setf (aref out-word (+ (* 4 outs) c)) (+ 1 (ash a -2) c)))
    (+ outs 1)))

(defun sass128-sph4-ps-varying (words f in-map in-scale ins used-var a nwords loc fixed-mode)
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type shade-iface f)
           (type (simple-array (unsigned-byte 16) (256)) in-map in-scale)
           (type (unsigned-byte 32) ins used-var a nwords loc fixed-mode))
  (let ((mode 0))
    (declare (type (unsigned-byte 32) mode))
    (if (/= fixed-mode 0)
        (unless (= (sass128-sph4-input words a) 0) (setq mode fixed-mode))
        (dotimes (c nwords)
          (let ((m (sass128-sph4-input words (+ a (* 4 c)))))
            (declare (type (unsigned-byte 32) m))
            (unless (= m 0)
              (when (and (/= mode 0) (/= mode m)) (return-from sass128-sph4-ps-varying #xFFFFFFFD))
              (setq mode m)))))
    (when (= mode 0) (return-from sass128-sph4-ps-varying ins))
    (when (logbitp loc used-var) (return-from sass128-sph4-ps-varying #xFFFFFFFE))
    (when (>= ins 32) (return-from sass128-sph4-ps-varying #xFFFFFFFF))
    (shade-iface-input f ins (gfx-code shade-slot varying) loc
                       (case mode (1 (gfx-code shade-interp flat)) (2 (gfx-code shade-interp smooth))
                         (otherwise (gfx-code shade-interp noperspective))))
    (dotimes (c nwords) (sass128-sph4-in in-map in-scale (+ a (* 4 c)) ins c (if (= mode 2) #x7C 0)))
    (+ ins 1)))

(defun sass128-sph4-iface (words stage f in-map in-scale out-word out-reg)
  "Map 32-word SPH v4 WORDS for STAGE into SHADE-IFACE F and AIN/AOUT maps -> 1, or 0 when refused."
  (declare (type (simple-array (unsigned-byte 32) (32)) words)
           (type (unsigned-byte 8) stage) (type shade-iface f)
           (type (simple-array (unsigned-byte 16) (256)) in-map in-scale)
           (type (simple-array (unsigned-byte 16) (128)) out-word out-reg))
  (shade-iface-reset f stage)
  (dotimes (i 256) (setf (aref in-map i) 0 (aref in-scale i) 0))
  (dotimes (i 128) (setf (aref out-word i) 0 (aref out-reg i) 0))
  (let ((ins 0) (outs 0) (used-var 0) (ps (= (logand (aref words 0) #x1F) +sph-type-ps+)))
    (declare (type (unsigned-byte 32) ins outs used-var))
    (cond
      ((= stage (gfx-code shade-stage vertex))
       (when ps (sass128-sph4-refuse +sph4-refused-type+ 0))
       (dotimes (v 16)
         (let ((a (+ #x80 (* 16 v))))
           (declare (type (unsigned-byte 32) a))
           (when (/= (logior (sass128-sph4-input words a) (sass128-sph4-input words (+ a 4))
                             (sass128-sph4-input words (+ a 8)) (sass128-sph4-input words (+ a 12)))
                     0)
             (shade-iface-input f ins (gfx-code shade-slot attribute) v 0)
             (dotimes (c 4) (sass128-sph4-in in-map in-scale (+ a (* 4 c)) ins c 0))
             (setq ins (+ ins 1)))))
       (when (= (sass128-sph4-input words #x2F8) 1)
         (shade-iface-input f ins (gfx-code shade-slot instance-id) 0 0)
         (sass128-sph4-in in-map in-scale #x2F8 ins 0 0)
         (setq ins (+ ins 1)))
       (when (= (sass128-sph4-input words #x2FC) 1)
         (shade-iface-input f ins (gfx-code shade-slot vertex-id) 0 0)
         (sass128-sph4-in in-map in-scale #x2FC ins 0 0)
         (setq ins (+ ins 1)))
       (let ((gap (min (sass128-sph4-omap-gap words 0 #x6C)
                       (sass128-sph4-omap-gap words #x2E0 #x2E8)
                       (sass128-sph4-omap-gap words #x2EC #x300)
                       (sass128-sph4-omap-gap words #x3A0 #x400))))
         (declare (type (unsigned-byte 32) gap))
         (when (< gap #x400) (sass128-sph4-refuse +sph4-refused-output+ gap)))
       (when (= (sass128-sph4-output words #x6C) 1)
         (shade-iface-output f outs (gfx-code shade-slot point-size) 0)
         (setf (aref out-word (* 4 outs)) (+ 1 (ash #x6C -2)))
         (setq outs (+ outs 1)))
       (when (/= (logior (sass128-sph4-output words #x70) (sass128-sph4-output words #x74)
                         (sass128-sph4-output words #x78) (sass128-sph4-output words #x7C))
                 0)
         (shade-iface-output f outs (gfx-code shade-slot position) 0)
         (dotimes (c 4) (setf (aref out-word (+ (* 4 outs) c)) (+ 1 (ash #x70 -2) c)))
         (setq outs (+ outs 1)))
       (dotimes (v 32)
         (let ((next (sass128-sph4-vs-varying words f out-word outs used-var (+ #x80 (* 16 v)) 4 v)))
           (declare (type (unsigned-byte 32) next))
           (when (= next #xFFFFFFFF) (sass128-sph4-refuse +sph4-refused-room+ 0))
           (when (/= next outs)
             (setq outs next used-var (logior used-var (ash 1 v))))))
       (dotimes (g 15)
         (let* ((a (sass128-sph4-legacy-base g))
                (loc (+ 17 g))
                (next (sass128-sph4-vs-varying words f out-word outs used-var a (if (= g 4) 1 4) loc)))
           (declare (type (unsigned-byte 32) a loc next))
           (when (= next #xFFFFFFFE) (sass128-sph4-refuse +sph4-refused-output+ a))
           (when (= next #xFFFFFFFF) (sass128-sph4-refuse +sph4-refused-room+ 0))
           (when (/= next outs)
             (setq outs next used-var (logior used-var (ash 1 loc))))))
       (dotimes (c 8)
         (let ((a (+ #x2C0 (* 4 c))))
           (declare (type (unsigned-byte 32) a))
           (unless (= (sass128-sph4-output words a) 0)
             (when (>= outs 32) (sass128-sph4-refuse +sph4-refused-room+ 0))
             (shade-iface-output f outs (gfx-code shade-slot clip-distance) c)
             (setf (aref out-word (* 4 outs)) (+ 1 (ash a -2)))
             (setq outs (+ outs 1)))))
       1)
      ((= stage (gfx-code shade-stage fragment))
       (unless ps (sass128-sph4-refuse +sph4-refused-type+ 0))
       (shade-iface-input f 0 (gfx-code shade-slot frag-coord) 0 0)
       (dotimes (c 4) (sass128-sph4-in in-map in-scale (+ #x70 (* 4 c)) 0 c 0))
       (setq ins 1)
       (dotimes (v 32)
         (let* ((a (+ #x80 (* 16 v)))
                (next (sass128-sph4-ps-varying words f in-map in-scale ins used-var a 4 v 0)))
           (declare (type (unsigned-byte 32) a next))
           (when (= next #xFFFFFFFD) (sass128-sph4-refuse +sph4-refused-interp+ a))
           (when (= next #xFFFFFFFF) (sass128-sph4-refuse +sph4-refused-room+ 0))
           (when (/= next ins)
             (setq ins next used-var (logior used-var (ash 1 v))))))
       (dotimes (g 15)
         (let* ((a (sass128-sph4-legacy-base g))
                (loc (+ 17 g))
                (next (sass128-sph4-ps-varying words f in-map in-scale ins used-var a (if (= g 4) 1 4) loc
                                               (if (= g 4) 2 0))))
           (declare (type (unsigned-byte 32) a loc next))
           (when (= next #xFFFFFFFD) (sass128-sph4-refuse +sph4-refused-interp+ a))
           (when (= next #xFFFFFFFE) (sass128-sph4-refuse +sph4-refused-input+ a))
           (when (= next #xFFFFFFFF) (sass128-sph4-refuse +sph4-refused-room+ 0))
           (when (/= next ins)
             (setq ins next used-var (logior used-var (ash 1 loc))))))
       (when (or (/= (sass128-sph4-input words #x2E0) 0) (/= (sass128-sph4-input words #x2E4) 0))
         (when (>= ins 32) (sass128-sph4-refuse +sph4-refused-room+ 0))
         (shade-iface-input f ins (gfx-code shade-slot point-coord) 0 0)
         (sass128-sph4-in in-map in-scale #x2E0 ins 0 0)
         (sass128-sph4-in in-map in-scale #x2E4 ins 1 0)
         (setq ins (+ ins 1)))
       (let ((a #x2C0))
         (declare (type (unsigned-byte 32) a))
         (loop while (< a #x300)
               do (when (and (/= a #x2E0) (/= a #x2E4) (/= a #x2E8) (/= (sass128-sph4-input words a) 0))
                    (sass128-sph4-refuse +sph4-refused-input+ a))
                  (setq a (+ a 4))))
       (let ((target (aref words 18)) (reg 0))
         (declare (type (unsigned-byte 32) target reg))
         (dotimes (rt 8)
           (unless (= (logand (ash target (- (* 4 rt))) 15) 0)
             (shade-iface-output f outs (gfx-code shade-slot color) rt)
             (dotimes (k 4) (setf (aref out-reg (+ (* 4 outs) k)) (+ 1 reg k)))
             (setq outs (+ outs 1) reg (+ reg 4))))
         (unless (= (logand (aref words 19) 2) 0)
           (shade-iface-output f outs (gfx-code shade-slot depth) 0)
           (setf (aref out-reg (* 4 outs)) (+ 1 reg 1))))
       1)
      (t (sass128-sph4-refuse +sph4-refused-type+ 0)))))

(defun sm86-sph4-input (words a)
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type (unsigned-byte 32) a))
  (sass128-sph4-input words a))

(defun sm86-sph4-output (words a)
  (declare (type (simple-array (unsigned-byte 32) (32)) words) (type (unsigned-byte 32) a))
  (sass128-sph4-output words a))

(defun sm86-sph4-dual (a b out)
  (declare (type (simple-array (unsigned-byte 32) (32)) a b out))
  (sass128-sph4-dual a b out))

(defun sm86-sph4-iface (words stage f in-map in-scale out-word out-reg)
  (declare (type (simple-array (unsigned-byte 32) (32)) words)
           (type (unsigned-byte 8) stage) (type shade-iface f)
           (type (simple-array (unsigned-byte 16) (256)) in-map in-scale)
           (type (simple-array (unsigned-byte 16) (128)) out-word out-reg))
  (sass128-sph4-iface words stage f in-map in-scale out-word out-reg))

;;; ---- host-neutral SM86 shader instruction list for runtime translators ----

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *sm86-xl-names*
    '(;; control flow and convergence / barriers
      exit bra kill nop depbar bssy bsync break errbar
      warpsync-rr warpsync-ir warpsync-cr warpsync-ur lepc
      ;; UNVERIFIED: derived from ScarletNX sm86.sail execute_BMOV_* (barrier clears into RZ / B0..B15).
      bmov-r bmov-bi bmov-bl
      ;; moves
      mov-rr mov-ir mov-cr mov-ur umov-ir umov-ur
      ;; integer and uniform arithmetic / logic
      iadd3-rr iadd3-ri iadd3-rc iadd3-ir iadd3-cr iadd3-ur iadd3-ru
      uiadd3-rr uiadd3-ri uiadd3-ir
      imad-rr imad-ri imad-rc imad-ir imad-cr imad-ur imad-ru
      uimad-rr uimad-ri uimad-ir
      imad-wide-rr imad-wide-rc imad-wide-ir imad-wide-cr imad-wide-ur imad-wide-ru
      uimad-wide-rr uimad-wide-ir
      imad-hi-rr imad-hi-ri imad-hi-rc imad-hi-ir imad-hi-cr imad-hi-ur imad-hi-ru
      imnmx-rr imnmx-ir imnmx-cr imnmx-ur uimnmx-rr uimnmx-ri uimnmx-ir
      sel-rr sel-ir sel-cr sel-ur usel-rr usel-ri usel-ir
      flo-rr flo-cr flo-ur uflo-rr uflo-ri
      popc-rr popc-cr popc-ur upopc-rr upopc-ri
      brev-rr brev-ir brev-cr brev-ur ubrev-rr ubrev-ri ubrev-ir
      iabs-rr iabs-ir iabs-cr iabs-ur
      sgxt-rr sgxt-ir sgxt-cr sgxt-ur usgxt-rr usgxt-ri usgxt-ir
      lea-rr lea-ri lea-rc lea-ir lea-cr lea-ur lea-ru ulea-rr ulea-ri ulea-ir
      lop3-rr lop3-ri lop3-rc lop3-ir lop3-cr lop3-ur lop3-ru ulop3-rr ulop3-ri ulop3-ir
      shf-rr shf-ri shf-rc shf-ir shf-cr shf-ur shf-ru ushf-rr ushf-ri ushf-ir
      prmt-rr prmt-ri prmt-rc prmt-ir prmt-cr prmt-ur prmt-ru uprmt-rr uprmt-ri uprmt-ir
      ;; predicates and system register transfers
      isetp-rr isetp-ir isetp-cr isetp-ur uisetp-rr uisetp-ir plop3 uplop3
      ;; UNVERIFIED: derived from ScarletNX sm86.sail execute_PSETP (predicate combine inferred).
      psetp p2r-ir up2ur-rr up2ur-ri up2ur-ir r2p-ir
      ;; UNVERIFIED: S2R/S2UR SRZ (#xFF) reads 0 per Ampere SASS; non-SRZ system registers refuse.
      cs2r r2ur s2r s2ur
      ;; single-precision floating point
      fadd-rr fadd-ri fadd-rc fadd-ir fadd-cr fadd-ur fadd-ru
      fmul-rr fmul-ir fmul-cr fmul-ur
      ffma-rr ffma-ri ffma-rc ffma-ir ffma-cr ffma-ur ffma-ru
      fmnmx-rr fmnmx-ir fmnmx-cr fmnmx-ur
      fset-rr fset-ir fset-cr fset-ur fsetp-rr fsetp-ir fsetp-cr fsetp-ur
      fsel-rr fsel-ir fsel-cr fsel-ur mufu-rr mufu-cr mufu-ur
      f2f-rr f2f-ir f2f-cr f2f-ur f2i-rr f2i-cr f2i-ur i2f-rr i2f-cr i2f-ur i2fp-rr i2fp-cr i2fp-ur
      frnd-rr frnd-ir frnd-cr frnd-ur
      ;; packed FP16x2 (exact F32 widening), HADD2 / HADD2.F32, HFMA2.MMA, and F32 -> F16x2 packing
      hadd2-rr hadd2-rc hadd2-cr hadd2-ur hadd2-ru
      hmul2-rr hmul2-cr hmul2-ur hmnmx2-rr hmnmx2-cr hmnmx2-ur hsetp2-rr hsetp2-rc
      ;; UNVERIFIED: HFMA2 (non-MMA) lowered via exact F32 widening + TwoSum tie-break; untested on retail hardware.
      hfma2-rr hfma2-rc hfma2-cr hfma2-ur hfma2-ru
      ;; UNVERIFIED: HFMA2.MMA (RZ product + C) lowered via F32 widening; untested on retail hardware.
      hfma2-mma-rr hfma2-mma-ri
      f2fp-rr f2fp-ri f2fp-rc f2fp-ir f2fp-cr f2fp-ur f2fp-ru
      ;; UNVERIFIED: F2IP packed 2x float->int8 conversion; untested on retail hardware.
      f2ip
      ;; double-precision floating point (binary64)
      dadd-rr dadd-rc dadd-ir dadd-cr dadd-ur dadd-ru
      dmul-rr dmul-cr dmul-ur dfma-rr dfma-rc dfma-cr dfma-ur dfma-ru
      dsetp-rr
      f2f64-rr f2f64-cr f2f64-ur
      ;; UNVERIFIED: F2I.U64.F32 & I2F.F32.U64 decomposed into 32-bit limbs/MSB; untested on retail hardware.
      f2i64-rr f2i64-ir f2i64-cr f2i64-ur i2f64-rr
      ;; constant buffers and stage I/O
      ldc uldc uldc-idx ald ast ipa ipa-u isberd
      ;; barriers and memory
      bar membar ldg ldg-nou stg stg-nou lds sts sts-nou
      ;; textures (bound, bindless via sm86-track-handle, uniform queries and uniform handles)
      txq txq-b txq-u tmml tex tex-b tex-u tld tld-u tld4 tld4-b tld4-u txd txd-u)
    "Host-neutral list of SM86 instructions lowered by runtime shader translators."))
