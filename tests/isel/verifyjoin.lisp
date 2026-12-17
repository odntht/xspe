;;;; verifyjoin.lisp - verify-plans :join view unfolding, split output coherence, and hi[zero]=0 sampling.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(defstruct (vj (:conc-name vj-))
  (gpr (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (4)))
  (hi (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (4)))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16)))

(defisa vj :width 16 :endian :little :state vj)
(defregs vj
  (gpr :count 4 :width 64 :zero 0 :role :gpr)
  (hi :count 4 :width 64)
  (v :count 4 :width 128 :join (gpr hi)))
(defcontrol vj :pc (vj-pc cpu) :npc (vj-npc cpu) :addr-width 16 :insn-bytes 2)

(definsn vj vaddq "0001 rd:2 rs:2 rt:2 000000"
  (unless (= rd 0)
    (let ((x (wrap 128 (+ (reg v rs) (reg v rt)))))
      (set-reg gpr rd (wrap 64 x))
      (set-reg hi rd (wrap 64 (ash x -64))))))

(definsn vj vaddq0 "0010 rd:2 rs:2 rt:2 000000"
  (unless (= rd 0)
    (let ((a (if (= rs 0) 0 (reg v rs)))
          (b (if (= rt 0) 0 (reg v rt))))
      (let ((x (wrap 128 (+ a b))))
        (set-reg gpr rd (wrap 64 x))
        (set-reg hi rd (wrap 64 (ash x -64)))))))

(definsn vj vaddq1 "0011 rd:2 rs:2 rt:2 000000"
  (let ((d (logand (+ rd 1) 3)))
    (unless (= d 0)
      (let ((x (wrap 128 (+ (reg v rs) (reg v rt)))))
        (set-reg gpr d (wrap 64 x))
        (set-reg hi d (wrap 64 (ash x -64)))))))

(in-package :isel)

(let* ((*seed* 12345)
       (isa 'core::vj)
       (vaddq (find-insn isa 'core::vaddq))
       (vaddq0 (find-insn isa 'core::vaddq0))
       (vaddq1 (find-insn isa 'core::vaddq1))
       (host (list :tiles (lambda () nil)
                   :projections (lambda () nil)
                   :operand (lambda (k e) (declare (ignore k)) e)))
       (fl (guest-files isa))
       (keep-plans
         (list (cons '(:rf core::v core::rd)
                     '(:leaf (wrap 128 (+ (:rf core::v core::rs) (:rf core::v core::rt)))))))
       (idx-plans
         (list (cons '(:rf core::v (logand (+ core::rd 1) 3))
                     '(:leaf (wrap 128 (+ (:rf core::v core::rs) (:rf core::v core::rt)))))))
       (swap-plans
         (list (cons '(:rf core::v core::rd)
                     '(:leaf (let ((x (wrap 128 (+ (:rf core::v core::rs) (:rf core::v core::rt)))))
                               (logior (ash (wrap 64 x) 64) (ash x -64)))))))
       (drop-hi-plans
         (list (cons '(:gpr core::rd)
                     '(:leaf (wrap 64 (+ (:rf core::v core::rs) (:rf core::v core::rt)))))))
       (corrupt-lo-plans
         (list (cons '(:rf core::v core::rd)
                     '(:leaf (logxor (wrap 128 (+ (:rf core::v core::rs) (:rf core::v core::rt))) 1)))))
       (corrupt-hi-plans
         (list (cons '(:rf core::v core::rd)
                     '(:leaf (logxor (wrap 128 (+ (:rf core::v core::rs) (:rf core::v core::rt)))
                                     #x10000000000000000))))))
  (flet ((check (label insn plans want-ok &key (guards '((/= core::rd 0))) assume (samples 16))
           (multiple-value-bind (ok applied)
               (verify-plans insn plans samples :guards guards :assume assume :host host :files fl)
             (unless (and (= applied samples)
                          (if want-ok (= ok applied) (< ok applied)))
               (error "verifyjoin ~A failed: ok=~D applied=~D (expected ~:[fail~;~D/~D~])"
                      label ok applied want-ok samples samples))
             (format t "~A: ~D/~D~%" label ok applied))))
    ;; Keep tests: guarded, unguarded (rd=0 keeps gpr[0]=0 & hi[0]=0), rs=0 forcing hi[0]=0, and index expr
    (check "keep-guarded" vaddq keep-plans t)
    (check "keep-zero-reg" vaddq keep-plans t :guards nil)
    (check "keep-hi0-zero" vaddq0 keep-plans t :assume '((core::rs . 0)))
    (check "keep-index-expr" vaddq1 idx-plans t :guards '((/= (logand (+ core::rd 1) 3) 0)))
    ;; Corrupt tests: swap halves, drop high-half write, corrupt low bit, corrupt high bit
    (check "corrupt-swap-halves" vaddq swap-plans nil)
    (check "corrupt-drop-hi" vaddq drop-hi-plans nil)
    (check "corrupt-lo" vaddq corrupt-lo-plans nil)
    (check "corrupt-hi" vaddq corrupt-hi-plans nil)))

(defun verify-r5900-join-variants (&optional (samples 8))
  "Verify every covered R5900 -> x86-64 :join variant ((:rf gprq ...)) against the R5900 interpreter."
  (let* ((isa 'isa.mips::r5900)
         (host (isel-host :x86))
         (jviews (join-views isa))
         (tested 0))
    (dolist (row (auto-pair-plans-for isa :x86) tested)
      (destructuring-bind (name . variants) row
        (dolist (v variants)
          (when (and (not (auto-pair-trivial-p v))
                     (some (lambda (w)
                             (and (consp (car w)) (eq (caar w) :rf)
                                  (find (second (car w)) jviews :key #'first :test #'core::same-name-p)))
                           (third v)))
            (multiple-value-bind (ok applied)
                (verify-guest-variant isa host name v samples :files '(isa.mips::gprhi))
              (unless (and (> applied 0) (= ok applied))
                (error "R5900 :join verify-plans failed for ~(~A~): ~D/~D" name ok applied))
              (incf tested))))))))

(let ((*seed* 12345))
  (let ((n (verify-r5900-join-variants 8)))
    (unless (> n 0)
      (error "verify-r5900-join-variants found 0 :join variants"))
    (format t "r5900-join-variants: ~D checked~%" n)
    (format t "PASS~%")))
