;;;; a64lseemit.lisp - A64 FEAT_LSE derived atomics (rec-aot-emit-atomic on a78c) executed bit-exact on isa.a64.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors

(in-package :rec)

(host-wmem-reserve 39)

(defun a64lse-poke (addr bits val)
  (with-isa (isa.a64::a64)
    (dotimes (i (ash bits -3))
      (set-mem 8 (+ addr i) (ldb (byte 8 (* 8 i)) val)))))

(defun a64lse-peek (addr bits)
  (with-isa (isa.a64::a64)
    (let ((v 0))
      (dotimes (i (ash bits -3) v)
        (setq v (logior v (ash (mem 8 (+ addr i)) (* 8 i))))))))

(defun a64lse-exec (code-len ctx mem)
  (let ((a64 (isa.a64:make-a64))
        (code-at #x100000)
        (ret-pc  #x140000))
    (with-isa (isa.a64::a64)
      (dotimes (i code-len)
        (set-mem 8 (+ code-at i) (aref *rec-code* i)))
      ;; Append RET X30 so the emitted snippet returns cleanly to ret-pc
      (let ((retw (a64w ret :rn 30)))
        (dotimes (b 4)
          (set-mem 8 (+ code-at code-len b) (ldb (byte 8 (* 8 b)) retw)))))
    (setf (aref (isa.a64:a64-x a64) (rec-reg :context)) ctx
          (aref (isa.a64:a64-x a64) (rec-reg :membase)) mem
          (aref (isa.a64:a64-x a64) 30) ret-pc
          (aref (isa.a64:a64-x a64) 31) #x180000
          (isa.a64:a64-pc a64) code-at)
    (isa.a64:a64-run a64 ret-pc 1000)
    (unless (= (isa.a64:a64-pc a64) ret-pc)
      (error "a64lse-exec did not reach ret-pc: pc=~X exc=~D" (isa.a64:a64-pc a64) (isa.a64:a64-exc a64)))))

;; Confirm atomic-strategy selects :direct FEAT_LSE when :lse is requested, while default
;; *rec-host-features* stays 0 (baseline ARMv8.0 LL/SC) even when the guest A64 model is a78c.
(let ((st (atomic-strategy 'isa.a64::a64 :op :add :width 64 :order :seq-cst :features '(:lse))))
  (unless (and (eq (getf st :kind) :direct) (eq (insn-name (getf st :insn)) 'isa.a64::ldadd-64))
    (error "expected :direct ldadd-64 with :lse, got ~S" st)))

(let ((ctx #x200000) (mem #x300000) (off #x108))
  (setq *rec-gpr-base* 0 *rec-gpr-stride* 8 *rec-gpr-bytes* 8)

  ;; 0. Default host target (*rec-host-features* = 0) emits baseline ARMv8.0 LL/SC + DMB ISH
  ;;    (9 words for ADD) even though the guest A64 model loaded here is a78c.
  (unless (= *rec-host-features* 0)
    (error "expected default A64 *rec-host-features* = 0, got ~X" *rec-host-features*))
  (setq *rec-pos* 0)
  (rec-aot-emit-atomic #x25 3 2 0 1)
  (unless (= *rec-pos* 36)
    (error "expected 36 bytes (ARMv8.0 LL/SC) with default *rec-host-features*=0, got ~D" *rec-pos*))
  (format t "a64 default host baseline (a78c guest): 9 words (ARMv8.0 LL/SC, no LSE)~%")

  ;; Enable FEAT_LSE on the host target for the LSE tests below
  (setq *rec-host-features* +rec-a64-feat-lse+)

  ;; 1. Fence emits 1 word (DMB ISH) for memory fences, 0 words for compiler-only fence (wc=3)
  (setq *rec-pos* 0)
  (rec-aot-emit-atomic #x2A 0 0 0 0)
  (unless (= *rec-pos* 4) (error "expected 4 bytes for DMB ISH, got ~D" *rec-pos*))
  (setq *rec-pos* 0)
  (rec-aot-emit-atomic #x2A 3 0 0 0)
  (unless (= *rec-pos* 0) (error "expected 0 bytes for compiler fence, got ~D" *rec-pos*))
  (format t "lse fence: 1 word (memory), 0 words (compiler)~%")

  ;; 2. Verify all 6 RMW/CAS ops across all 4 widths (8, 16, 32, 64) emit compact single-instruction LSE
  ;;    (no LL/SC loop, no trailing DMB ISH) and execute bit-exact while preserving neighbouring bytes.
  (let ((cases 0))
    (dolist (wspec '((0 8  #xFF               #x5A               #x13               #xC7)
                     (1 16 #xFFFF             #x1234             #x00F5             #xBEEF)
                     (2 32 #xFFFFFFFF         #x11223344         #x00112233         #xCAFEBABE)
                     (3 64 #xFFFFFFFFFFFFFFFF #x0123456789ABCDEF #x0000111122223333 #xFEDCBA9876543210)))
      (destructuring-bind (wc bits mask init arg alt) wspec
        (labels ((run-one (op rd-init expect-words)
                   ;; Surround the target slot with guard bytes #xA5 so any over-wide store is caught
                   (dotimes (i 16) (a64lse-poke (+ mem off -4 i) 8 #xA5))
                   (a64lse-poke (+ mem off) bits init)
                   (a64lse-poke (+ ctx (* 8 0)) 64 off)
                   (a64lse-poke (+ ctx (* 8 1)) 64 arg)
                   (a64lse-poke (+ ctx (* 8 2)) 64 rd-init)
                   (setq *rec-pos* 0)
                   (rec-aot-emit-atomic op wc 2 0 1)
                   (unless (= *rec-pos* (* 4 expect-words))
                     (error "op ~X width ~D: expected ~D words, got ~D" op bits expect-words (floor *rec-pos* 4)))
                   (a64lse-exec *rec-pos* ctx mem)
                   ;; Guard bytes immediately before and after the slot must stay #xA5
                   (unless (= (a64lse-peek (+ mem off -1) 8) #xA5)
                     (error "op ~X width ~D clobbered byte before slot" op bits))
                   (unless (= (a64lse-peek (+ mem off (ash bits -3)) 8) #xA5)
                     (error "op ~X width ~D clobbered byte after slot" op bits))
                   (incf cases)
                   (values (a64lse-peek (+ ctx (* 8 2)) 64)
                           (a64lse-peek (+ mem off) bits))))
          ;; CAS hit (with dirty upper bits on sub-64 widths to confirm CASB/CASH/CAS ignores upper bits)
          (multiple-value-bind (old new) (run-one #x24 (if (< bits 64) (logior init (ash #xDEAD bits)) init) 6)
            (unless (and (= old init) (= new arg))
              (error "cas hit width ~D: got old=~X new=~X" bits old new)))
          ;; CAS miss (memory unchanged, returns old memory value)
          (multiple-value-bind (old new) (run-one #x24 alt 6)
            (unless (and (= old init) (= new init))
              (error "cas miss width ~D: got old=~X new=~X" bits old new)))
          ;; ADD
          (multiple-value-bind (old new) (run-one #x25 0 5)
            (unless (and (= old init) (= new (logand (+ init arg) mask)))
              (error "add width ~D: got old=~X new=~X" bits old new)))
          ;; AND (:direct-clr via ORN + LDCLRAL = 6 words)
          (multiple-value-bind (old new) (run-one #x26 0 6)
            (unless (and (= old init) (= new (logand init arg)))
              (error "and width ~D: got old=~X new=~X" bits old new)))
          ;; OR
          (multiple-value-bind (old new) (run-one #x27 0 5)
            (unless (and (= old init) (= new (logior init arg)))
              (error "or width ~D: got old=~X new=~X" bits old new)))
          ;; XOR
          (multiple-value-bind (old new) (run-one #x28 0 5)
            (unless (and (= old init) (= new (logxor init arg)))
              (error "xor width ~D: got old=~X new=~X" bits old new)))
          ;; SWAP
          (multiple-value-bind (old new) (run-one #x29 0 5)
            (unless (and (= old init) (= new arg))
              (error "swap width ~D: got old=~X new=~X" bits old new))))))
    (format t "lse atomics-exec (a78c): ~D cases across 8/16/32/64-bit (cas hit/miss, add, and, or, xor, swap) bit-exact~%" cases)))
