;;;; spuchan.lisp - SPU channel call lowering in the recompiler:
;;;; block termination, native x86-64 emission + x86-decode checks, lockstep
;;;; hook verification, stall/resume, outbound mbox, MFC DMA, and MFC halt.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :rec)

(defvar *names* (let ((v (make-array isa.x86::+x86-forms+ :initial-element nil)))
                  (dolist (f (x86-form-list) v) (setf (aref v (x86f-index f)) (x86f-name f)))))

(defun decoded (start end)
  (let ((x (make-x86-insn)) (p start) (out nil))
    (loop while (< p end)
          do (let ((f (x86-decode *rec-code* p x)))
               (when (< f 0) (error "bad x86 decode at ~D" p))
               (push (aref *names* f) out)
               (setq p (+ p (x86i-len x)))))
    (nreverse out)))

(defun run-both (prog-fn limit)
  "Run PROG-FN setup on both interpreted SPU and lockstep spu-rec-run (instance 0);
   assert identical GPRs, PC, status, wait-ch, and zero lockstep mismatches."
  (let ((iref (isa.spu:make-spu))
        (irec (isa.spu:make-spu)))
    (funcall prog-fn iref)
    (funcall prog-fn irec)
    (setq *spu-rec-checked* 0 *spu-rec-mismatches* 0 *spu-rec-calls* 0 *spu-rec-pre-taken* 0)
    (spu-rec-set-lockstep 1)
    (lcode-reset)
    (let ((nref (isa.spu:spu-run iref limit))
          (nrec (spu-rec-run irec 0 limit)))
      (unless (= *spu-rec-mismatches* 0)
        (error "lockstep mismatch count ~D" *spu-rec-mismatches*))
      (unless (and (= nref nrec) (spu-mirror-same irec iref))
        (error "state mismatch: ref n=~D pc=~X status=~X vs rec n=~D pc=~X status=~X"
               nref (isa.spu:spu-pc iref) (isa.spu:spu-status iref)
               nrec (isa.spu:spu-pc irec) (isa.spu:spu-status irec)))
      (values iref irec nrec))))

(defun check-true (ok msg &rest args)
  (unless ok (error "~A" (apply #'format nil msg args))))

;; 1. Block termination & machine-call classification
(dolist (name '(isa.spu::rdch isa.spu::wrch isa.spu::rchcnt))
  (let ((insn (find-insn 'isa.spu::spu name))
        (word (isa-encode 'isa.spu::spu name :rt 3 :ra 29)))
    (check-true (spu-machine-call-p insn) "~A not spu-machine-call-p" name)
    (check-true (spu-ends-block-p insn) "~A not spu-ends-block-p" name)
    (check-true (spu-rec-ends-block-p word) "~A word not spu-rec-ends-block-p" name)))
(check-true (not (spu-machine-call-p (find-insn 'isa.spu::spu 'isa.spu::a))) "a was spu-machine-call-p")
(check-true (not (spu-ends-block-p (find-insn 'isa.spu::spu 'isa.spu::ai))) "ai was spu-ends-block-p")
(format t "1. block termination & machine-call checks: ok~%")

;; 2. Native x86-64 emission + x86-decode checks (with call-hook off and on)
;; the channel's word into a vector register: its 32 bits alone, or the 64 of the register it is in
(defparameter +gpr-to-xmm+ '(isa.x86::movd.xmm.r/m32 isa.x86::vmovd.xmm.r32/m32 isa.x86::movq.xmm.r/m64 isa.x86::vmovq.xmm.r64/m64))
(defparameter +xmm-to-gpr+ '(isa.x86::movq.r/m64.xmm isa.x86::vmovq.r64/m64.xmm))
(defparameter +slot-to-gpr+ (append +xmm-to-gpr+ '(isa.x86::pextrd.r/m32.xmm.imm8 isa.x86::vpextrd.r32/m32.xmm.imm8)))
(defparameter +place+ '(isa.x86::pshufb.xmm.xmm/m128 isa.x86::vpshufb.xmm.xmm.xmm/m128 isa.x86::vpshufb.xmm.xmm.xmm/m128~2
                        isa.x86::pslldq.xmm.imm8 isa.x86::vpslldq.xmm.xmm/m128.imm8 isa.x86::vpslldq.xmm.xmm.imm8
                        isa.x86::psrldq.xmm.imm8 isa.x86::vpsrldq.xmm.xmm/m128.imm8 isa.x86::vpsrldq.xmm.xmm.imm8))
(dolist (hook '(0 1))
  (spu-rec-set-lockstep hook)
  ;; a step of a sequence is a form or a list of forms that each do it: the cost model the tests pin picks between
  ;; the legacy and the VEX encodings, and between a byte shuffle and a byte shift to place the slot (steps 4 to 8
  ;; run the code and compare it with the interpreter)
  (dolist (spec `((isa.spu::rdch t t (isa.x86::call.r/m64 isa.x86::test.r/m32.imm32 isa.x86::je.rel32 ,+gpr-to-xmm+ ,+place+))
                  ;; WRCH's slot: placed then moved (pshufb, movq), or extracted by one form (vpextrd)
                  (isa.spu::wrch t nil (,+slot-to-gpr+ isa.x86::call.r/m64 isa.x86::test.r/m32.imm32 isa.x86::je.rel32))
                  (isa.spu::rchcnt nil t (isa.x86::call.r/m64 ,+gpr-to-xmm+ ,+place+))))
    (destructuring-bind (name has-exit has-ret seq) spec
      (declare (ignore has-ret))
      (let ((word (isa-encode 'isa.spu::spu name :rt 3 :ra 29)))
        (setq *rec-pos* 0 *rec-insn-pc* #x100 *rec-insn-index* 0 *rec-insn-word* word)
        (spu-rec-begin)
        (setq *rec-call-hook-on* hook
              *rec-call-hook* (if (= hook 1) (entry-address spu-rec-pre-call) 0))
        (rec-begin-insn)
        (check-true (spu-rec-native word t) "~A not native" name)
        (let ((ops (decoded 0 *rec-pos*))
              (rem seq))
          (dolist (op ops) (when (and rem (if (consp (car rem)) (member op (car rem)) (eq op (car rem)))) (pop rem)))
          (check-true (null rem) "~A decoded missing sequence ~S in ~S" name rem ops)
          (if has-exit
              (check-true (member 'isa.x86::test.r/m32.imm32 ops) "~A missing exit check" name)
              (check-true (not (member 'isa.x86::test.r/m32.imm32 ops)) "~A unexpected exit check" name))
          (when (= hook 0)
            (check-true (= (count 'isa.x86::call.r/m64 ops) 1) "~A expected 1 call when lockstep=0, got ~D"
                        name (count 'isa.x86::call.r/m64 ops)))
          (when (= hook 1)
            (check-true (= (count 'isa.x86::call.r/m64 ops) 2) "~A expected 2 calls (hook + call) when lockstep=1, got ~D"
                        name (count 'isa.x86::call.r/m64 ops)))))))
  (format t "2. native x86-64 decode (lockstep=~D): rdch/wrch/rchcnt ok~%" hook))

;; 3. Block boundaries via spu-rec-translate
(let ((cpu (isa.spu:make-spu)))
  (spu-rec-set-lockstep 0)
  (lcode-reset)
  (isa.spu:spu-load-program cpu '((isa.spu::ai 1 1 5) (isa.spu::rdch 2 29) (isa.spu::ai 3 3 7) (isa.spu::stop 0)) 0)
  (let ((slot (spu-rec-lookup 1 (isa.spu:spu-ls cpu) 0)))
    (check-true (= (aref *lcode-len* slot) 2) "rdch block len expected 2, got ~D" (aref *lcode-len* slot))
    (check-true (= (aref *lcode-mask* slot) #b11) "rdch block mask expected 3, got ~B" (aref *lcode-mask* slot)))
  (isa.spu:spu-load-program cpu '((isa.spu::il 4 42) (isa.spu::wrch 28 4) (isa.spu::ai 5 5 1) (isa.spu::stop 0)) #x100)
  (let ((slot (spu-rec-lookup 1 (isa.spu:spu-ls cpu) #x100)))
    (check-true (= (aref *lcode-len* slot) 2) "wrch block len expected 2, got ~D" (aref *lcode-len* slot))
    (check-true (= (aref *lcode-mask* slot) #b11) "wrch block mask expected 3, got ~B" (aref *lcode-mask* slot)))
  (isa.spu:spu-load-program cpu '((isa.spu::rchcnt 6 29) (isa.spu::ai 7 7 1) (isa.spu::stop 0)) #x200)
  (let ((slot (spu-rec-lookup 1 (isa.spu:spu-ls cpu) #x200)))
    (check-true (= (aref *lcode-len* slot) 1) "rchcnt block len expected 1, got ~D" (aref *lcode-len* slot))
    (check-true (= (aref *lcode-mask* slot) #b1) "rchcnt block mask expected 1, got ~B" (aref *lcode-mask* slot)))
  (format t "3. block formation & native masks: ok~%"))

;; 4. rchcnt + rdch inbound mailbox (ready) with lockstep verification
(multiple-value-bind (iref irec n)
    (run-both (lambda (cpu)
                (isa.spu:spu-write-in-mbox cpu #xCAFE1234)
                (isa.spu:spu-load-program cpu
                  '((isa.spu::rchcnt 3 29)
                    (isa.spu::rdch 4 29)
                    (isa.spu::rchcnt 5 29)
                    (isa.spu::ai 6 4 1)
                    (isa.spu::stop 0))
                  0)
                (isa.spu:spu-start cpu 0))
              100)
  (declare (ignore iref))
  (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 3)) 1) "rchcnt before != 1")
  (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 4)) #xCAFE1234) "rdch value mismatch")
  (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 5)) 0) "rchcnt after != 0")
  (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 6)) #xCAFE1235) "ai post-rdch mismatch")
  (check-true (logtest (isa.spu:spu-status irec) isa.spu::+spu-stopped+) "expected stopped")
  (check-true (> *spu-rec-checked* 0) "expected lockstep blocks checked > 0")
  ;; Verify spu-rec-pre-call + spu-rec-check lockstep path for channel calls
  (let ((c1 (isa.spu:make-spu)))
    (isa.spu:spu-write-in-mbox c1 #xABCDEF01)
    (isa.spu:spu-load-program c1 '((isa.spu::rdch 4 29) (isa.spu::stop 0)) 0)
    (isa.spu:spu-start c1 0)
    (spu-mirror-copy *spu-rec-ref* c1)
    (setq *spu-rec-checked* 0 *spu-rec-mismatches* 0 *spu-rec-calls* 0 *spu-rec-pre-taken* 0)
    (spu-rec-pre-call c1 (isa-encode 'isa.spu::spu 'isa.spu::rdch :rt 4 :ra 29))
    (check-true (= *spu-rec-pre-taken* 1) "spu-rec-pre-call did not latch *spu-rec-pre-taken*")
    (isa.spu:spu-chan-read c1 29)
    (spu-rec-check c1 1)
    (check-true (= *spu-rec-calls* 1) "expected 1 lockstep call, got ~D" *spu-rec-calls*)
    (check-true (= *spu-rec-mismatches* 0) "lockstep call mismatch ~D" *spu-rec-mismatches*))
  (format t "4. rchcnt + rdch ready (n=~D, checked=~D, calls=~D, mismatches=~D): ok~%"
          n *spu-rec-checked* *spu-rec-calls* *spu-rec-mismatches*))

;; 5. rdch stall (preserves rt, sets waiting + wait-ch + pc=rdch) & resume
(let ((iref (isa.spu:make-spu))
      (irec (isa.spu:make-spu)))
  (dolist (cpu (list iref irec))
    (setf (aref (isa.spu:spu-gpr cpu) 7) (ash #x11223344 96))
    (isa.spu:spu-load-program cpu
      '((isa.spu::ai 8 0 9)
        (isa.spu::rdch 7 29)
        (isa.spu::ai 9 7 1)
        (isa.spu::stop 0))
      0)
    (isa.spu:spu-start cpu 0))
  (spu-rec-set-lockstep 1)
  (setq *spu-rec-checked* 0 *spu-rec-mismatches* 0 *spu-rec-calls* 0)
  (lcode-reset)
  (let ((n1 (isa.spu:spu-run iref 100))
        (n2 (spu-rec-run irec 0 100)))
    (check-true (= *spu-rec-mismatches* 0) "stall lockstep mismatch")
    (check-true (and (= n1 n2) (spu-mirror-same irec iref)) "stall state mismatch")
    (check-true (logtest (isa.spu:spu-status irec) isa.spu::+spu-waiting+) "expected waiting")
    (check-true (= (isa.spu:spu-wait-ch irec) 29) "expected wait-ch=29")
    (check-true (= (isa.spu:spu-pc irec) 4) "expected pc=4 on stall, got ~D" (isa.spu:spu-pc irec))
    (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 7)) #x11223344) "stalled rdch clobbered rt")
    ;; Now supply inbound mailbox word and resume both
    (isa.spu:spu-write-in-mbox iref #x55667700)
    (isa.spu:spu-write-in-mbox irec #x55667700)
    (let ((r1 (isa.spu:spu-run iref 100))
          (r2 (spu-rec-run irec 0 100)))
      (check-true (= *spu-rec-mismatches* 0) "resume lockstep mismatch")
      (check-true (and (= r1 r2) (spu-mirror-same irec iref)) "resume state mismatch")
      (check-true (logtest (isa.spu:spu-status irec) isa.spu::+spu-stopped+) "expected stopped after resume")
      (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 7)) #x55667700) "resumed rdch rt mismatch")
      (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 9)) #x55667701) "post-resume ai mismatch")
      (format t "5. rdch stall & resume (n1=~D, n2=~D, mismatches=~D): ok~%" n2 r2 *spu-rec-mismatches*))))

;; 6. wrch outbound mailbox + stall + resume
(let ((iref (isa.spu:make-spu))
      (irec (isa.spu:make-spu)))
  (dolist (cpu (list iref irec))
    (isa.spu:spu-load-program cpu
      '((isa.spu::ilhu 1 #x1234)
        (isa.spu::iohl 1 #x5678)
        (isa.spu::wrch 28 1)
        (isa.spu::il 2 #x99)
        (isa.spu::wrch 28 2)
        (isa.spu::stop 0))
      0)
    (isa.spu:spu-start cpu 0))
  (spu-rec-set-lockstep 1)
  (setq *spu-rec-checked* 0 *spu-rec-mismatches* 0 *spu-rec-calls* 0)
  (lcode-reset)
  (let ((n1 (isa.spu:spu-run iref 100))
        (n2 (spu-rec-run irec 0 100)))
    (check-true (= *spu-rec-mismatches* 0) "wrch stall lockstep mismatch")
    (check-true (and (= n1 n2) (spu-mirror-same irec iref)) "wrch stall state mismatch")
    (check-true (logtest (isa.spu:spu-status irec) isa.spu::+spu-waiting+) "expected wrch waiting")
    (check-true (= (isa.spu:spu-wait-ch irec) 28) "expected wait-ch=28")
    (let ((v1 (isa.spu:spu-out-mbox iref))
          (v2 (isa.spu:spu-out-mbox irec)))
      (check-true (= (isa.spu:spu-out-mbox-count iref) 1) "out-mbox-count ref != 1")
      (check-true (= (isa.spu:spu-out-mbox-count irec) 1) "out-mbox-count rec != 1")
      (check-true (= v1 #x12345678) "out-mbox ref mismatch")
      (check-true (= v2 #x12345678) "out-mbox rec mismatch")
      (setf (isa.spu:spu-out-mbox-count iref) 0
            (isa.spu:spu-out-mbox-count irec) 0))
    (let ((r1 (isa.spu:spu-run iref 100))
          (r2 (spu-rec-run irec 0 100)))
      (check-true (= *spu-rec-mismatches* 0) "wrch resume lockstep mismatch")
      (check-true (and (= r1 r2) (spu-mirror-same irec iref)) "wrch resume state mismatch")
      (check-true (= (isa.spu:spu-out-mbox iref) #x99) "2nd out-mbox ref mismatch")
      (check-true (= (isa.spu:spu-out-mbox irec) #x99) "2nd out-mbox rec mismatch")
      (format t "6. wrch mbox stall & resume (n1=~D, n2=~D, mismatches=~D): ok~%" n2 r2 *spu-rec-mismatches*))))

;; 7. wrch halt on invalid MFC command
(multiple-value-bind (iref irec n)
    (run-both (lambda (cpu)
                (isa.spu:spu-load-program cpu
                  '((isa.spu::il 1 #xFF)
                    (isa.spu::wrch 21 1)
                    (isa.spu::stop 0))
                  0)
                (isa.spu:spu-start cpu 0))
              100)
  (declare (ignore iref))
  (check-true (logtest (isa.spu:spu-status irec) isa.spu::+spu-halted+) "expected halted")
  (check-true (= (isa.spu:spu-pc irec) 8) "expected pc=8 after halt")
  (format t "7. wrch MFC halt (n=~D, status=~X, mismatches=~D): ok~%" n (isa.spu:spu-status irec) *spu-rec-mismatches*))

;; 8. wrch MFC DMA GET from main memory + tag mask/update/read
(let ((ea #x20000))
  (mem-write 32 ea #xDEADBEEF)
  (mem-write 32 (+ ea 4) #xCAFEBABE)
  (mem-write 32 (+ ea 8) #x01020304)
  (mem-write 32 (+ ea 12) #x05060708)
  (multiple-value-bind (iref irec n)
      (run-both (lambda (cpu)
                  (isa.spu:spu-load-program cpu
                    `((isa.spu::il 1 #x400)         ; LSA = 0x400
                      (isa.spu::ilhu 2 ,(ash ea -16))
                      (isa.spu::iohl 2 ,(logand ea #xFFFF)) ; EAL = ea
                      (isa.spu::il 3 16)            ; size = 16
                      (isa.spu::il 4 0)             ; tag = 0
                      (isa.spu::il 5 #x40)          ; MFC_GET_CMD = 0x40
                      (isa.spu::wrch 16 1)          ; MFC_LSA
                      (isa.spu::wrch 18 2)          ; MFC_EAL
                      (isa.spu::wrch 19 3)          ; MFC_Size
                      (isa.spu::wrch 20 4)          ; MFC_TagID
                      (isa.spu::wrch 21 5)          ; MFC_Cmd
                      (isa.spu::il 6 1)             ; tag mask = 1
                      (isa.spu::wrch 22 6)          ; MFC_WrTagMask
                      (isa.spu::il 7 2)             ; update = ALL
                      (isa.spu::wrch 23 7)          ; MFC_WrTagUpdate
                      (isa.spu::rdch 8 24)          ; MFC_RdTagStat -> r8
                      (isa.spu::stop 0))
                    0)
                  (isa.spu:spu-start cpu 0))
                100)
    (declare (ignore iref))
    (let ((ls (isa.spu:spu-ls irec)))
      (check-true (= (ldb (byte 32 96) (aref (isa.spu:spu-gpr irec) 8)) 1) "tag stat != 1")
      (check-true (= (aref ls #x400) #xDE) "DMA byte 0 mismatch")
      (check-true (= (aref ls #x403) #xEF) "DMA byte 3 mismatch")
      (check-true (= (aref ls #x404) #xCA) "DMA byte 4 mismatch")
      (check-true (= (aref ls #x40F) #x08) "DMA byte 15 mismatch"))
    (format t "8. wrch MFC DMA GET + tag wait (n=~D, checked=~D, mismatches=~D): ok~%"
            n *spu-rec-checked* *spu-rec-mismatches*)))
