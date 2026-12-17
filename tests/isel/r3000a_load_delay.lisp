;;;; r3000a_load_delay.lisp - R3000A (:gpr-delayed rt) auto-pair, fail-closed checks, and 3 edge cases.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *print-pretty* nil)

  (defun assert-ld (cond msg &rest args)
    (unless cond
      (error "isel_r3000a_load_delay FAILED: ~?" msg args)))

  (defun has-delayed-target-p (writes)
    (some (lambda (w) (and (consp (car w)) (eq (caar w) :gpr-delayed))) writes))

  (defun has-gpr-target-p (writes)
    (some (lambda (w) (and (consp (car w)) (eq (caar w) :gpr))) writes))

  (defun test-load-delay-effects ()
    (let* ((isa 'isa.mips::r3000a)
           (host (isel-host :x86))
           (ld (guest-load-delay-spec isa))
           (readers (guest-readers isa))
           (slots (guest-slots isa)))
      (assert-ld ld "r3000a must declare an active :load-delay")
      (assert-ld (member 'isa.mips::mips-ldr readers) "guest-readers missing mips-ldr")
      (assert-ld (member 'isa.mips::mips-ldv readers) "guest-readers missing mips-ldv")
      (assert-ld (member 'isa.mips::mips-lfr readers) "guest-readers missing mips-lfr")
      (assert-ld (member 'isa.mips::mips-lfv readers) "guest-readers missing mips-lfv")
      (assert-ld (assoc 'lfr slots) "guest-slots missing lfr")
      (assert-ld (assoc 'lfv slots) "guest-slots missing lfv")

      ;; lw with rt /= 0 folds into (:gpr-delayed rt) and preserves (:trap)
      (let* ((lw (find-insn isa 'isa.mips::lw))
             (*trap-guests* (list isa))
             (*field-widths* (guest-field-widths isa lw)))
        (let ((e-nz (guest-effects isa lw '((isa.mips::rt . 2) (isa.mips::rs . 3)) :host host)))
          (assert-ld (and (listp e-nz) (has-delayed-target-p e-nz))
                     "lw rt/=0 must produce (:gpr-delayed rt), got ~S" e-nz)
          (assert-ld (not (has-gpr-target-p e-nz))
                     "lw rt/=0 must not write immediate (:gpr rt), got ~S" e-nz)
          (assert-ld (assoc *guest-trap-place* e-nz :test #'equal)
                     "lw rt/=0 must keep (:trap) effect, got ~S" e-nz))

        ;; lw with rt = 0 drops (:gpr-delayed 0) as a no-op while keeping traps
        (let ((e-z (guest-effects isa lw '((isa.mips::rt . 0) (isa.mips::rs . 3)) :host host)))
          (assert-ld (and (listp e-z) (not (has-delayed-target-p e-z)))
                     "lw rt=0 must drop (:gpr-delayed 0), got ~S" e-z)
          (assert-ld (assoc *guest-trap-place* e-z :test #'equal)
                     "lw rt=0 must still perform trap check, got ~S" e-z))

        ;; loose proof mode (rt unbound) still folds into (:gpr-delayed rt) with (/= rt 0)
        (multiple-value-bind (e-loose g-loose)
            (guest-effects isa lw nil :host host :memory-model #'identity)
          (assert-ld (and (listp e-loose) (has-delayed-target-p e-loose))
                     "lw loose proof mode must fold into (:gpr-delayed rt), got ~S" e-loose)
          (assert-ld (member '(/= isa.mips::rt 0) g-loose :test #'equal)
                     "lw loose proof mode must record (/= rt 0), got ~S" g-loose)))

      ;; mfc0 with rt /= 0 folds into (:gpr-delayed rt), and rt = 0 drops it
      (let* ((mfc0 (find-insn isa 'isa.mips::mfc0))
             (*trap-guests* (list isa))
             (*field-widths* (guest-field-widths isa mfc0)))
        (let ((e-nz (guest-effects isa mfc0 '((isa.mips::rt . 4) (isa.mips::rd . 12)) :host host)))
          (assert-ld (and (listp e-nz) (has-delayed-target-p e-nz))
                     "mfc0 rt/=0 must produce (:gpr-delayed rt), got ~S" e-nz))
        (let ((e-z (guest-effects isa mfc0 '((isa.mips::rt . 0) (isa.mips::rd . 12)) :host host)))
          (assert-ld (and (listp e-z) (not (has-delayed-target-p e-z)))
                     "mfc0 rt=0 must drop (:gpr-delayed 0), got ~S" e-z)))

      ;; edge case (a): lwl / lwr effects mention (:slot lfr) and (:slot lfv)
      (dolist (op '(isa.mips::lwl isa.mips::lwr))
        (let* ((insn (find-insn isa op))
               (*trap-guests* (list isa))
               (*field-widths* (guest-field-widths isa insn)))
          (let ((e (guest-effects isa insn '((isa.mips::rt . 2) (isa.mips::rs . 3)) :host host)))
            (assert-ld (and (listp e) (has-delayed-target-p e))
                       "~A must produce (:gpr-delayed rt), got ~S" op e)
            (assert-ld (and (mentions-slot-p e 'lfr) (mentions-slot-p e 'lfv))
                       "~A must read (:slot lfr) and (:slot lfv), got ~S" op e))))))

  (defun test-fail-closed-consumers ()
    (let* ((isa 'isa.mips::r3000a)
           (host (isel-host :x86))
           (lw (find-insn isa 'isa.mips::lw))
           (addu (find-insn isa 'isa.mips::addu))
           (slots (guest-slots isa)))
      ;; 1. wide front fails closed on :gpr-delayed
      (assert-ld (eq (guest-wide-writes isa lw
                                        '(((:gpr-delayed isa.mips::rt) . (:leaf (:reg isa.mips::rs))))
                                        32 2 4 slots)
                     :fail)
                 "guest-wide-writes must fail closed on :gpr-delayed")
      ;; 2. mips-rec-prove-writes fails closed on :gpr-delayed
      (let ((r (mips-rec-prove-writes :x86 isa lw
                                      '(((:gpr-delayed isa.mips::rt) . (:leaf (:reg isa.mips::rs))))
                                      (lambda (target) (declare (ignore target)) 0))))
        (assert-ld (eq (car r) :unsupported)
                   "mips-rec-prove-writes must fail closed on :gpr-delayed, got ~S" r))
      ;; 3. verify-plans fails closed if lw claims immediate (:gpr rt)
      (let ((bad-imm '(((:gpr isa.mips::rt) . (:leaf (:reg isa.mips::rs))))))
        (multiple-value-bind (ok n)
            (verify-plans lw bad-imm 4 :assume '((isa.mips::rt . 2) (isa.mips::rs . 3))
                          :guards '((/= isa.mips::rt 0)) :host host :slots slots :files (guest-files isa))
          (assert-ld (or (= n 0) (< ok n))
                     "verify-plans must fail closed when lw claims (:gpr rt): ok=~D n=~D" ok n)))
      ;; 4. verify-plans fails closed if addu claims (:gpr-delayed rd)
      (let ((bad-del '(((:gpr-delayed isa.mips::rd) . (:leaf (:reg isa.mips::rs))))))
        (multiple-value-bind (ok n)
            (verify-plans addu bad-del 4 :assume '((isa.mips::rd . 4) (isa.mips::rs . 2) (isa.mips::rt . 3))
                          :guards '((/= isa.mips::rd 0)) :host host :slots slots :files (guest-files isa))
          (assert-ld (or (= n 0) (< ok n))
                     "verify-plans must fail closed when addu claims (:gpr-delayed rd): ok=~D n=~D" ok n)))))

  (defun test-autopair-and-edge-cases ()
    (let* ((isa 'isa.mips::r3000a)
           (host (isel-host :x86))
           (names '(isa.mips::lb isa.mips::lbu isa.mips::lh isa.mips::lhu isa.mips::lw
                    isa.mips::lwl isa.mips::lwr isa.mips::mfc0 isa.mips::addu)))
      (multiple-value-bind (plans refusals)
          (guest-plans isa host :names names :limit 60)
        (dolist (op names)
          (let ((entry (assoc op plans)))
            (assert-ld (and entry (cdr entry))
                       "autopair must produce proved plans for ~A (refusals=~S)" op refusals)
            (when (member op '(isa.mips::lb isa.mips::lbu isa.mips::lh isa.mips::lhu
                               isa.mips::lw isa.mips::lwl isa.mips::lwr isa.mips::mfc0))
              ;; every non-r0 variant must target (:gpr-delayed rt) and prove unpinned
              (let ((delayed-vs (remove-if-not (lambda (v) (has-delayed-target-p (third v))) (cdr entry))))
                (assert-ld delayed-vs "~A must have a :gpr-delayed variant, got ~S" op (cdr entry))
                (dolist (v delayed-vs)
                  (multiple-value-bind (status pin) (prove-guest-variant isa host op v)
                    (assert-ld (and (eq (car status) :proved) (null pin))
                               "~A :gpr-delayed variant must SAT-prove unpinned, got ~S pin=~S"
                               op status pin))
                  (multiple-value-bind (ok n)
                      (let ((*seed* (guest-sample-seed op)))
                        (verify-guest-variant isa host op v 16))
                    (assert-ld (and (> n 0) (= ok n))
                               "~A :gpr-delayed variant must pass verify-guest-variant (ok=~D n=~D)"
                               op ok n)))))))

        ;; Edge case (a) adversarial check: a broken lwl plan that reads (:reg rt)
        ;; instead of inflight (:slot lfv) MUST fail verify-guest-variant when lfr=rt is sampled
        (let* ((lwl-entry (assoc 'isa.mips::lwl plans))
               (lwl-v (find-if (lambda (v) (has-delayed-target-p (third v))) (cdr lwl-entry))))
          (let ((bad-writes (labels ((drop-lfv (x)
                                       (cond ((atom x) x)
                                             ((equal x '(:slot lfv)) '(:reg isa.mips::rt))
                                             (t (cons (drop-lfv (car x)) (drop-lfv (cdr x)))))))
                              (drop-lfv (third lwl-v)))))
            (let ((bad-v (list (first lwl-v) (second lwl-v) bad-writes (fourth lwl-v))))
              (multiple-value-bind (ok n)
                  (let ((*seed* (guest-sample-seed 'isa.mips::lwl)))
                    (verify-guest-variant isa host 'isa.mips::lwl bad-v 8))
                (assert-ld (< ok n)
                           "broken lwl ignoring lfv must fail verify-guest-variant (ok=~D n=~D)" ok n))))))

      ;; Edge cases (b) & (c): guest step execution verification
      (let ((cpu (isa.mips::make-mips))
            (base #x10000)
            (data #x12000))
        ;; Reset and populate memory for edge case (b):
        ;; 0x10000: lw $t0, 0($s0)     ; loads 0xCAFEBABE into delayed $t0 (r8)
        ;; 0x10004: addiu $t0, $s1, 7  ; delay slot writes $t0 (r8) directly -> wins!
        ;; 0x10008: nop                ; $t0 must remain $s1 + 7, not 0xCAFEBABE
        (setf (isa.mips::mips-pc cpu) base
              (isa.mips::mips-npc cpu) (+ base 4)
              (isa.mips::mips-nnpc cpu) (+ base 8)
              (aref (isa.mips::mips-gpr cpu) 8) #x11111111
              (aref (isa.mips::mips-gpr cpu) 16) data
              (aref (isa.mips::mips-gpr cpu) 17) #x100)
        (core::with-isa (isa.mips::r3000a)
          (core::mem-write 32 data #xCAFEBABE)
          (core::mem-write 32 base (isa-encode 'isa.mips::r3000a 'isa.mips::lw :rt 8 :imm 0 :rs 16))
          (core::mem-write 32 (+ base 4) (isa-encode 'isa.mips::r3000a 'isa.mips::addiu :rt 8 :rs 17 :imm 7))
          (core::mem-write 32 (+ base 8) 0))
        (isa.mips::r3000a-step cpu)
        (assert-ld (and (= (isa.mips::mips-ldr cpu) 8)
                        (= (ldb (byte 32 0) (isa.mips::mips-ldv cpu)) #xCAFEBABE)
                        (= (aref (isa.mips::mips-gpr cpu) 8) #x11111111))
                   "edge (b) after lw: ldr=~D ldv=~X gpr[8]=~X"
                   (isa.mips::mips-ldr cpu) (isa.mips::mips-ldv cpu) (aref (isa.mips::mips-gpr cpu) 8))
        (isa.mips::r3000a-step cpu)
        (assert-ld (and (= (isa.mips::mips-ldr cpu) 0)
                        (= (isa.mips::mips-lfr cpu) 0)
                        (= (aref (isa.mips::mips-gpr cpu) 8) #x107))
                   "edge (b) after delay-slot write to rt: ldr=~D gpr[8]=~X"
                   (isa.mips::mips-ldr cpu) (aref (isa.mips::mips-gpr cpu) 8))

        ;; Edge case (c): load in a branch delay slot crossing block end:
        ;; 0x10100: beq $zero, $zero, +8  -> target 0x1010C
        ;; 0x10104: lw $t1, 0($s0)        -> delay slot load into r9
        ;; 0x1010C: nop                   -> target instruction lands $t1 = 0xCAFEBABE
        (let ((bpc #x10100))
          (setf (isa.mips::mips-pc cpu) bpc
                (isa.mips::mips-npc cpu) (+ bpc 4)
                (isa.mips::mips-nnpc cpu) (+ bpc 8)
                (isa.mips::mips-ldr cpu) 0
                (isa.mips::mips-lfr cpu) 0
                (aref (isa.mips::mips-gpr cpu) 9) #x22222222)
          (core::with-isa (isa.mips::r3000a)
            (core::mem-write 32 bpc (isa-encode 'isa.mips::r3000a 'isa.mips::beq :rs 0 :rt 0 :imm 2))
            (core::mem-write 32 (+ bpc 4) (isa-encode 'isa.mips::r3000a 'isa.mips::lw :rt 9 :imm 0 :rs 16))
            (core::mem-write 32 (+ bpc 12) 0))
          (isa.mips::r3000a-step cpu)
          (isa.mips::r3000a-step cpu)
          (assert-ld (and (= (isa.mips::mips-pc cpu) (+ bpc 12))
                          (= (isa.mips::mips-ldr cpu) 9)
                          (= (ldb (byte 32 0) (isa.mips::mips-ldv cpu)) #xCAFEBABE)
                          (= (aref (isa.mips::mips-gpr cpu) 9) #x22222222))
                     "edge (c) after branch + delay-slot lw: pc=~X ldr=~D gpr[9]=~X"
                     (isa.mips::mips-pc cpu) (isa.mips::mips-ldr cpu) (aref (isa.mips::mips-gpr cpu) 9))
          (isa.mips::r3000a-step cpu)
          (assert-ld (= (ldb (byte 32 0) (aref (isa.mips::mips-gpr cpu) 9)) #xCAFEBABE)
                     "edge (c) target block must commit pending load to r9, got ~X"
                     (aref (isa.mips::mips-gpr cpu) 9))))))

  (test-load-delay-effects)
  (test-fail-closed-consumers)
  (test-autopair-and-edge-cases)
  (format t "PASS~%"))
