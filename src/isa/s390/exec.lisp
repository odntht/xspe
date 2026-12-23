;;;; exec.lisp - S/390 and z/Architecture guest role: per-model decoders, executors, step and run.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each model M generates M-DECODE16/32/48, M-EXECUTE16/32/48, M-STEP, M-RUN
;;;; and M-START. An encoding present in the model's binutils table without
;;;; semantics yet is registered as a refusal (+refused-undescribed+, stop 3);
;;;; any bit pattern outside the table raises :illegal (+exc-operation+).

(in-package :isa.s390)

(defmacro s390-fetch16 (a)
  "the halfword of instructions at A: through the machine's storage when it has a bus (bus.lisp, an
   instruction fetch: translated, its key checked, the exception set and 0 when refused)"
  (if *s390-bus-on*
      `(wrap 16 (s370-vread cpu ,a 16 +acc-ifetch+))
      `(mem 16 ,a)))

(defmacro define-s390-cpu (m)
  (let* ((i16 (s390-model-isa m 2))
         (i32 (s390-model-isa m 4))
         (i48 (s390-model-isa m 6))
         (dec16 (s390-sym m 'decode16)) (dec32 (s390-sym m 'decode32)) (dec48 (s390-sym m 'decode48))
         (exe16 (s390-sym m 'execute16)) (exe32 (s390-sym m 'execute32)) (exe48 (s390-sym m 'execute48))
         (ill16 (s390-sym m 'illegal16)) (ill32 (s390-sym m 'illegal32)) (ill48 (s390-sym m 'illegal48))
         (step (s390-sym m 'step)) (run (s390-sym m 'run)) (start (s390-sym m 'start))
         (any (s390-sym m 'execute-any))
         (def-am (s390-model-prop m :addr-bits))
         (missing
           (loop for (len isa) in (list (list 2 i16) (list 4 i32) (list 6 i48))
                 for have = (mapcar #'insn-name (isa-insn-list isa))
                 append (loop for e in (s390-encodings m len)
                              unless (member (first e) have)
                                collect (list isa (first e) (second e))))))
    `(progn
       ;; The S/370 model is a CPU without the optional facilities that are not described (dual address space, branch and
       ;; save, move inverse ...), and the encodings of later architectures are no instructions of it or the S/360: an
       ;; operation exception ([S370POP] 6-23), by which a control program finds out what its CPU has.
       ,@(mapcar (lambda (x)
                   (if (member (s390-model-prop m :arch) '(:s360 :s370))
                       `(definsn ,(first x) ,(second x) ,(third x) (:doc "not on this CPU: an operation exception")
                          (block s390-sem (raise :illegal) 0))
                       `(definsn ,(first x) ,(second x) ,(third x) (:doc "not described yet: refused")
                          (block s390-sem (refuse +refused-undescribed+) 0))))
                 missing)
       (defun ,ill16 (cpu insn)
         (declare (type s390 cpu) (type (unsigned-byte 16) insn) (ignorable insn))
         (with-isa (,i16) (block s390-sem (raise :illegal) 0)))
       (defun ,ill32 (cpu insn)
         (declare (type s390 cpu) (type (unsigned-byte 32) insn) (ignorable insn))
         (with-isa (,i32) (block s390-sem (raise :illegal) 0)))
       (defun ,ill48 (cpu insn)
         (declare (type s390 cpu) (type (unsigned-byte 48) insn) (ignorable insn))
         (with-isa (,i48) (block s390-sem (raise :illegal) 0)))
       (define-decoder ,dec16 ,i16)
       (define-decoder ,dec32 ,i32)
       (define-decoder ,dec48 ,i48)
       (define-executor ,exe16 ,i16 :illegal ,ill16)
       (define-executor ,exe32 ,i32 :illegal ,ill32)
       (define-executor ,exe48 ,i48 :illegal ,ill48)
       (defun ,any (cpu insn len)
         "run instruction INSN of LEN bytes (2, 4, 6): EXECUTE's target (ctl370.lisp)"
         (declare (type s390 cpu) (type (unsigned-byte 48) insn) (type (unsigned-byte 8) len))
         (cond ((= len 2) (,exe16 cpu (wrap 16 insn)))
               ((= len 4) (,exe32 cpu (wrap 32 insn)))
               (t (,exe48 cpu insn)))
         0)
       (defun ,step (cpu)
         (declare (type s390 cpu))
         (with-isa (,i32)
           (when (and (= (s390-stop cpu) 0) (= (s390-exc cpu) 0))
             ;; an exception in the fetch: an ILC of 1, 2 or 3 as the CPU likes ([S370POP] 6-8); 0 is a wrong PSW's alone
             (setf (s390-ilc cpu) 1)
             (let* ((pc (s390-mask-addr cpu (s390-pc cpu)))
                    (odd (logand pc 1))                   ; not a halfword's address: specification (6-26)
                    (hw0 (if (= odd 0) (s390-fetch16 pc) 0))
                    (top2 (bit-field hw0 14 2)))
               (when (= odd 1) (setf (s390-exc cpu) +exc-specification+))
               (cond
                 ((/= (s390-exc cpu) 0) nil)
                 ((= top2 0)
                  (setf (s390-ilc cpu) 1)
                  (step-begin 2)
                  (,exe16 cpu hw0))
                 ((< top2 3)
                  (let ((hw1 (s390-fetch16 (s390-mask-addr cpu (wrap 64 (+ pc 2))))))
                    (when (= (s390-exc cpu) 0)
                      (setf (s390-ilc cpu) 2)
                      (step-begin 4)
                      (,exe32 cpu (logior (ash hw0 16) hw1)))))
                 (t
                  (let* ((hw1 (s390-fetch16 (s390-mask-addr cpu (wrap 64 (+ pc 2)))))
                         (hw2 (if (= (s390-exc cpu) 0) (s390-fetch16 (s390-mask-addr cpu (wrap 64 (+ pc 4)))) 0)))
                    (when (= (s390-exc cpu) 0)
                      (setf (s390-ilc cpu) 3)
                      (step-begin 6)
                      (,exe48 cpu (logior (ash hw0 32) (ash hw1 16) hw2)))))))
             (let ((code (s390-exc cpu)))
               (cond ((= code 0) (step-end))
                     ((= code +exc-refused+) (setf (s390-stop cpu) 3))
                     (t nil)))))
         0)
       (defun ,run (cpu n)
         "Run up to N steps until an exception is pending or CPU stops -> steps executed."
         (declare (type s390 cpu) (type (unsigned-byte 32) n))
         (let ((k 0))
           (declare (type (unsigned-byte 32) k))
           (loop while (and (< k n) (= (s390-stop cpu) 0) (= (s390-exc cpu) 0))
                 do (,step cpu) (setq k (+ k 1)))
           k))
       (defun ,start (cpu pc)
         "Reset pending exception/stop state and start CPU at PC in model's default AMODE."
         (declare (type s390 cpu) (type (unsigned-byte 64) pc))
         (setf (s390-exc cpu) 0 (s390-stop cpu) 0 (s390-refused cpu) 0 (s390-svc-code cpu) 0
               (s390-amode cpu) ,def-am
               (s390-pc cpu) (s390-mask-addr cpu pc)
               (s390-npc cpu) (s390-mask-addr cpu pc))
         0))))

(defmacro define-s390-cpus ()
  `(progn ,@(mapcar (lambda (m) `(define-s390-cpu ,m)) (s390-models))))
(define-s390-cpus)
