;;;; a32pc.lisp - A32/T32/T16 PC-as-source, PC-as-destination, per-bit CPSR, and static block-end tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(defvar *a32pc-fail* 0)

(defun a32pc-assert (msg cond)
  (unless cond
    (incf *a32pc-fail*)
    (format t "FAIL: ~A~%" msg)))

(defun a32pc-tree-has-p (sym tree)
  (cond ((eq tree sym) t)
        ((consp tree) (or (a32pc-tree-has-p sym (car tree))
                          (a32pc-tree-has-p sym (cdr tree))))
        (t nil)))

(defun a32pc-write-target-p (target effects)
  (and (not (eq effects :fail))
       (assoc target effects :test #'equal)))

(defun a32pc-check-search (label isa names checks)
  (let* ((host (isel-host :x86))
         (results (guest-search isa host :names names :fresh t))
         (total-variants 0)
         (proved 0)
         (verified 0))
    (dolist (name names)
      (let ((entry (assoc name results)))
        (a32pc-assert (format nil "~A ~(~A~): present in guest-search" label name)
                      (and entry (not (eq (second entry) :refused))))
        (when (and entry (not (eq (second entry) :refused)))
          (let ((variants (cdr entry)))
            (a32pc-assert (format nil "~A ~(~A~): at least 1 variant" label name)
                          (consp variants))
            (dolist (v variants)
              (incf total-variants)
              (multiple-value-bind (ok n) (verify-guest-sampled isa host name v 16)
                (when (and (> n 0) (= ok n))
                  (incf verified))
                (a32pc-assert (format nil "~A ~(~A~) sample verify (~D/~D) ~S" label name ok n (fourth v))
                              (and (> n 0) (= ok n))))
              (multiple-value-bind (status pinned) (prove-guest-variant isa host name v)
                (declare (ignore pinned))
                (when (eq (car status) :proved)
                  (incf proved))
                (a32pc-assert (format nil "~A ~(~A~) prove (~S) ~S" label name status (fourth v))
                              (eq (car status) :proved))))))))
    (dolist (chk checks)
      (let* ((name (first chk))
             (desc (second chk))
             (pred (third chk))
             (entry (assoc name results))
             (variants (and entry (not (eq (second entry) :refused)) (cdr entry))))
        (a32pc-assert (format nil "~A ~(~A~): ~A" label name desc)
                      (and variants (some pred variants)))))
    (format t "~A: ~D variants, ~D verified, ~D proved~%" label total-variants verified proved)
    results))

;;; 1. Per-bit CPSR, write-contract, split high registers, static PC, and trap promotion

(a32pc-assert "guest-per-field-writes-p a32" (guest-per-field-writes-p 'isa.a32::a32))
(a32pc-assert "guest-per-field-writes-p t32" (guest-per-field-writes-p 'isa.a32::t32))
(a32pc-assert "guest-per-field-writes-p t16" (guest-per-field-writes-p 'isa.a32::t16))
(a32pc-assert "guest-write-contract a32 non-nil" (not (null (guest-write-contract 'isa.a32::a32))))

;; Split high-register recognition in T16
(let ((mov-t1 (find-insn 'isa.a32::t16 'isa.a32::mov-r-t1))
      (add-t2 (find-insn 'isa.a32::t16 'isa.a32::add-r-t2))
      (addsp  (find-insn 'isa.a32::t16 'isa.a32::add-sp-r-t1))
      (cmp-t2 (find-insn 'isa.a32::t16 'isa.a32::cmp-r-t2)))
  (a32pc-assert "mov-r-t1 split reg d:3:rd"
                (equal (guest-split-registers mov-t1) '(((isa.a32::d 3 isa.a32::rd) 15))))
  (a32pc-assert "add-r-t2 split reg dn:3:rdn"
                (equal (guest-split-registers add-t2) '(((isa.a32::dn 3 isa.a32::rdn) 15))))
  (a32pc-assert "add-sp-r-t1 split reg dm:3:rdm"
                (equal (guest-split-registers addsp) '(((isa.a32::dm 3 isa.a32::rdm) 15))))
  (a32pc-assert "cmp-r-t2 split reg n:3:rn"
                (equal (guest-split-registers cmp-t2) '(((isa.a32::n 3 isa.a32::rn) 15))))
  (a32pc-assert "mov-r-t1 register-fields includes d and rd"
                (and (member 'isa.a32::d (guest-register-fields mov-t1))
                     (member 'isa.a32::rd (guest-register-fields mov-t1))))
  (a32pc-assert "mov-r-t1 assumptions init d=0"
                (eql (cdr (assoc 'isa.a32::d (guest-assumptions mov-t1))) 0)))

;; PC-as-source & static trap promotion on ldr-l-a1 (p=1, u=1, w=0, [pc, #+imm])
(let ((host (isel-host :x86))
      (ldr-l (find-insn 'isa.a32::a32 'isa.a32::ldr-l-a1))
      (add-i (find-insn 'isa.a32::a32 'isa.a32::add-i-a1))
      (bx-a1 (find-insn 'isa.a32::a32 'isa.a32::bx-a1))
      (bx-t1 (find-insn 'isa.a32::t16 'isa.a32::bx-t1)))
  (let ((*trap-guests* (adjoin 'isa.a32::t32 *trap-guests*))
        (vldr (find-insn 'isa.a32::t32 'isa.a32::vldr-t1)))
    (multiple-value-bind (effs static)
        (guest-effects 'isa.a32::t32 vldr
                       '((isa.a32::u . 0) (isa.a32::rn . 15) (isa.a32::size . 2))
                       :host host :static-pc t)
      (a32pc-assert "vldr-t1 literal effects succeed" (not (eq effs :fail)))
      (a32pc-assert "vldr-t1 static alignment trap promoted out of (:trap)"
                    (and (not (assoc *guest-trap-place* effs :test #'equal))
                         (consp static)))))
  (multiple-value-bind (effs static)
      (guest-effects 'isa.a32::a32 ldr-l
                     '((isa.a32::cond . 0) (isa.a32::p . 1) (isa.a32::u . 1) (isa.a32::w . 0) (isa.a32::rt . 2))
                     :host host :static-pc t)
    (declare (ignore static))
    (a32pc-assert "ldr-l-a1 effects succeed" (not (eq effs :fail)))
    (a32pc-assert "ldr-l-a1 folds arm-pc to static pc"
                  (and (not (a32pc-tree-has-p 'isa.a32::arm-pc effs))
                       (a32pc-tree-has-p 'pc effs))))
  ;; R15 + S=1 on add-i-a1 writes per-bit CPSR N/Z/C/V and static pc
  (multiple-value-bind (effs static)
      (guest-effects 'isa.a32::a32 add-i
                     '((isa.a32::cond . 0) (isa.a32::s . 1) (isa.a32::rn . 15) (isa.a32::rd . 2))
                     :host host :static-pc t)
    (declare (ignore static))
    (a32pc-assert "adds r2, pc, #imm succeeds" (not (eq effs :fail)))
    (a32pc-assert "adds r2, pc, #imm folds arm-pc to static pc"
                  (and (not (a32pc-tree-has-p 'isa.a32::arm-pc effs))
                       (a32pc-tree-has-p 'pc effs)))
    (dolist (pos '(31 30 29 28))
      (a32pc-assert (format nil "adds writes (:field cpsr ~D 1)" pos)
                    (a32pc-write-target-p `(:field cpsr ,pos 1) effs)))
    (a32pc-assert "adds does not merge flags into whole cpsr"
                  (not (a32pc-write-target-p '(:slot cpsr 32) effs))))
  ;; bx-a1 & bx-t1 keep CPSR.T (:field cpsr 5 1) as per-bit field
  (let ((eff-a1 (guest-effects 'isa.a32::a32 bx-a1 '((isa.a32::cond . 0) (isa.a32::rm . 14))
                               :host host :static-pc t))
        (eff-t1 (guest-effects 'isa.a32::t16 bx-t1 '((isa.a32::rm . 14))
                               :host host :static-pc t)))
    (a32pc-assert "bx-a1 writes (:field cpsr 5 1)"
                  (a32pc-write-target-p '(:field cpsr 5 1) eff-a1))
    (a32pc-assert "bx-a1 does not write whole cpsr"
                  (not (a32pc-write-target-p '(:slot cpsr 32) eff-a1)))
    (a32pc-assert "bx-t1 writes (:field cpsr 5 1)"
                  (a32pc-write-target-p '(:field cpsr 5 1) eff-t1))))

;;; 2. Scoped guest-search + 16-sample verification + SAT proof for widened A32/T16/T32 instructions

(a32pc-check-search
 "a32" 'isa.a32::a32
 '(isa.a32::add-i-a1 isa.a32::adr-a1 isa.a32::ldr-i-a1 isa.a32::ldr-l-a1 isa.a32::bx-a1)
 (list
  (list 'isa.a32::add-i-a1 "rn=15, s=0 (pc as source)"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::rn (fourth v))) 15)
                         (eql (cdr (assoc 'isa.a32::s (fourth v))) 0))))
  (list 'isa.a32::add-i-a1 "rn=15, s=1 (pc as source + flags)"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::rn (fourth v))) 15)
                         (eql (cdr (assoc 'isa.a32::s (fourth v))) 1))))
  (list 'isa.a32::add-i-a1 "rd=15, s=0 (pc as destination)"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::rd (fourth v))) 15)
                         (assoc '(:slot npc 32) (third v) :test #'equal))))
  (list 'isa.a32::add-i-a1 "dead-flag contract variant drops C/V"
        (lambda (v) (and (some (lambda (g) (and (consp g) (eq (car g) 'dead-fields))) (second v))
                         (not (assoc '(:field cpsr 29 1) (third v) :test #'equal))
                         (not (assoc '(:field cpsr 28 1) (third v) :test #'equal)))))
  (list 'isa.a32::adr-a1 "rd=15 (pc as destination)"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::rd (fourth v))) 15)
                         (assoc '(:slot npc 32) (third v) :test #'equal))))
  (list 'isa.a32::ldr-l-a1 "p=1, u=1, w=0 [pc, #+imm] GPR load"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::p (fourth v))) 1)
                         (eql (cdr (assoc 'isa.a32::u (fourth v))) 1)
                         (eql (cdr (assoc 'isa.a32::w (fourth v))) 0)
                         (not (eql (cdr (assoc 'isa.a32::rt (fourth v))) 15)))))
  (list 'isa.a32::ldr-l-a1 "p=1, u=1, w=0, rt=15 [pc, #+imm] -> npc"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::p (fourth v))) 1)
                         (eql (cdr (assoc 'isa.a32::u (fourth v))) 1)
                         (eql (cdr (assoc 'isa.a32::w (fourth v))) 0)
                         (eql (cdr (assoc 'isa.a32::rt (fourth v))) 15)
                         (assoc '(:slot npc 32) (third v) :test #'equal))))
  (list 'isa.a32::bx-a1 "keeps (:field cpsr 5 1) CPSR.T"
        (lambda (v) (assoc '(:field cpsr 5 1) (third v) :test #'equal)))))

(a32pc-check-search
 "t16" 'isa.a32::t16
 '(isa.a32::adr-t1 isa.a32::ldr-l-t1 isa.a32::bx-t1
   isa.a32::mov-r-t1 isa.a32::add-r-t2 isa.a32::add-sp-r-t1 isa.a32::cmp-r-t2)
 (list
  (list 'isa.a32::mov-r-t1 "d=1, rd=7 (PC dest -> npc)"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::d (fourth v))) 1)
                         (eql (cdr (assoc 'isa.a32::rd (fourth v))) 7)
                         (assoc '(:slot npc 32) (third v) :test #'equal))))
  (list 'isa.a32::mov-r-t1 "rm=15 (PC source)"
        (lambda (v) (eql (cdr (assoc 'isa.a32::rm (fourth v))) 15)))
  (list 'isa.a32::add-r-t2 "dn=1, rdn=7 (PC dest -> npc)"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::dn (fourth v))) 1)
                         (eql (cdr (assoc 'isa.a32::rdn (fourth v))) 7)
                         (assoc '(:slot npc 32) (third v) :test #'equal))))
  (list 'isa.a32::add-r-t2 "rm=15 (PC source)"
        (lambda (v) (eql (cdr (assoc 'isa.a32::rm (fourth v))) 15)))
  (list 'isa.a32::bx-t1 "keeps (:field cpsr 5 1) CPSR.T"
        (lambda (v) (assoc '(:field cpsr 5 1) (third v) :test #'equal)))))

(a32pc-check-search
 "t32" 'isa.a32::t32
 '(isa.a32::adr-t2 isa.a32::ldr-l-t2)
 (list
  (list 'isa.a32::ldr-l-t2 "u=1, rt=15 -> npc"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::u (fourth v))) 1)
                         (eql (cdr (assoc 'isa.a32::rt (fourth v))) 15)
                         (assoc '(:slot npc 32) (third v) :test #'equal))))
  (list 'isa.a32::ldr-l-t2 "u=0, rt/=15 -> GPR"
        (lambda (v) (and (eql (cdr (assoc 'isa.a32::u (fourth v))) 0)
                         (not (eql (cdr (assoc 'isa.a32::rt (fourth v))) 15)))))))

;;; 3. Translation-time static block-end guards (Phee constraint: NO runtime *rec-writes-npc* test)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a32pc-make-ends-fn (fn-name isa name)
    (let* ((insn (find-insn isa name))
           (guard (rec::rec-auto-ends-guard insn 'isa.a32::arm)))
      `(defun ,fn-name (rec::insn)
         (declare (ignorable rec::insn))
         ,(rec::rec-ends-guard-form insn guard)))))

(defmacro a32pc-def-ends (fn-name isa name)
  (a32pc-make-ends-fn fn-name isa name))

(a32pc-def-ends a32pc-add-i-a1-ends-p isa.a32::a32 isa.a32::add-i-a1)
(a32pc-def-ends a32pc-ldr-l-a1-ends-p isa.a32::a32 isa.a32::ldr-l-a1)
(a32pc-def-ends a32pc-ldr-i-a1-ends-p isa.a32::a32 isa.a32::ldr-i-a1)
(a32pc-def-ends a32pc-ldm-a1-ends-p   isa.a32::a32 isa.a32::ldm-a1)
(a32pc-def-ends a32pc-bx-a1-ends-p    isa.a32::a32 isa.a32::bx-a1)

(a32pc-def-ends a32pc-mov-r-t1-ends-p isa.a32::t16 isa.a32::mov-r-t1)
(a32pc-def-ends a32pc-add-r-t2-ends-p isa.a32::t16 isa.a32::add-r-t2)
(a32pc-def-ends a32pc-pop-t1-ends-p   isa.a32::t16 isa.a32::pop-t1)
(a32pc-def-ends a32pc-ldm-t1-ends-p   isa.a32::t16 isa.a32::ldm-t1)
(a32pc-def-ends a32pc-bx-t1-ends-p    isa.a32::t16 isa.a32::bx-t1)

(a32pc-def-ends a32pc-ldr-l-t2-ends-p isa.a32::t32 isa.a32::ldr-l-t2)

;; Static guard forms themselves & translator body must not reference runtime *rec-writes-npc*
(a32pc-assert "add-i-a1 ends-guard is static field comparison"
              (let ((g (rec::rec-auto-ends-guard (find-insn 'isa.a32::a32 'isa.a32::add-i-a1) 'isa.a32::arm)))
                (and (consp g) (not (a32pc-tree-has-p 'rec::*rec-writes-npc* g)))))
(a32pc-assert "ldm-a1 ends-guard tests bit 15 of register-list"
              (let ((g (rec::rec-auto-ends-guard (find-insn 'isa.a32::a32 'isa.a32::ldm-a1) 'isa.a32::arm)))
                (and (consp g) (a32pc-tree-has-p 'isa.a32::register-list g))))
(a32pc-assert "bx-a1 ends-guard is unconditional T"
              (eq (rec::rec-auto-ends-guard (find-insn 'isa.a32::a32 'isa.a32::bx-a1) 'isa.a32::arm) t))
(a32pc-assert "rec-guest-translator uses static ends predicate with zero runtime *rec-writes-npc*"
              (let ((tr (rec::rec-guest-translator :address nil 'b 'tr 'lk 'f 'h 'n 'my-ends 'sa 4)))
                (and (a32pc-tree-has-p 'my-ends tr)
                     (not (a32pc-tree-has-p 'rec::*rec-writes-npc* tr)))))

;; Encoded A32 block-end tests
(a32pc-assert "add r2, r1, #3 does not end block"
              (not (a32pc-add-i-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::add-i-a1 :cond 14 :s 0 :rn 1 :rd 2 :imm12 3))))
(a32pc-assert "add pc, r1, #4 ends block"
              (a32pc-add-i-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::add-i-a1 :cond 14 :s 0 :rn 1 :rd 15 :imm12 4)))
(a32pc-assert "ldr r2, [pc, #8] does not end block"
              (not (a32pc-ldr-l-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::ldr-l-a1 :cond 14 :p 1 :u 1 :w 0 :rt 2 :imm12 8))))
(a32pc-assert "ldr pc, [pc, #8] ends block"
              (a32pc-ldr-l-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::ldr-l-a1 :cond 14 :p 1 :u 1 :w 0 :rt 15 :imm12 8)))
(a32pc-assert "ldr r2, [r1, #4] does not end block"
              (not (a32pc-ldr-i-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::ldr-i-a1 :cond 14 :p 1 :u 1 :w 0 :rn 1 :rt 2 :imm12 4))))
(a32pc-assert "ldr pc, [sp, #4] ends block"
              (a32pc-ldr-i-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::ldr-i-a1 :cond 14 :p 1 :u 1 :w 0 :rn 13 :rt 15 :imm12 4)))
(a32pc-assert "ldm sp, {r0-r7} does not end block"
              (not (a32pc-ldm-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::ldm-a1 :cond 14 :w 0 :rn 13 :register-list #x00ff))))
(a32pc-assert "ldm sp!, {r0-r7, pc} ends block"
              (a32pc-ldm-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::ldm-a1 :cond 14 :w 1 :rn 13 :register-list #x80ff)))
(a32pc-assert "bx lr ends block"
              (a32pc-bx-a1-ends-p (isa-encode 'isa.a32::a32 'isa.a32::bx-a1 :cond 14 :rm 14)))

;; Encoded T16 block-end tests
(a32pc-assert "mov r2, r1 (T1) does not end block"
              (not (a32pc-mov-r-t1-ends-p (isa-encode 'isa.a32::t16 'isa.a32::mov-r-t1 :d 0 :rm 1 :rd 2))))
(a32pc-assert "mov pc, lr (T1) ends block"
              (a32pc-mov-r-t1-ends-p (isa-encode 'isa.a32::t16 'isa.a32::mov-r-t1 :d 1 :rm 14 :rd 7)))
(a32pc-assert "add r8, r1 (T2) does not end block"
              (not (a32pc-add-r-t2-ends-p (isa-encode 'isa.a32::t16 'isa.a32::add-r-t2 :dn 1 :rm 1 :rdn 0))))
(a32pc-assert "add pc, r1 (T2) ends block"
              (a32pc-add-r-t2-ends-p (isa-encode 'isa.a32::t16 'isa.a32::add-r-t2 :dn 1 :rm 1 :rdn 7)))
(a32pc-assert "pop {r0-r3} does not end block"
              (not (a32pc-pop-t1-ends-p (isa-encode 'isa.a32::t16 'isa.a32::pop-t1 :p 0 :register-list #x0f))))
(a32pc-assert "pop {r0-r3, pc} ends block"
              (a32pc-pop-t1-ends-p (isa-encode 'isa.a32::t16 'isa.a32::pop-t1 :p 1 :register-list #x0f)))
(a32pc-assert "ldm r0!, {r1-r3} (T1) does not end block"
              (not (a32pc-ldm-t1-ends-p (isa-encode 'isa.a32::t16 'isa.a32::ldm-t1 :rn 0 :register-list #x0e))))
(a32pc-assert "bx lr (T1) ends block"
              (a32pc-bx-t1-ends-p (isa-encode 'isa.a32::t16 'isa.a32::bx-t1 :rm 14)))

;; Encoded T32 block-end tests
(a32pc-assert "ldr.w r2, [pc, #8] does not end block"
              (not (a32pc-ldr-l-t2-ends-p (isa-encode 'isa.a32::t32 'isa.a32::ldr-l-t2 :u 1 :rt 2 :imm12 8))))
(a32pc-assert "ldr.w pc, [pc, #8] ends block"
              (a32pc-ldr-l-t2-ends-p (isa-encode 'isa.a32::t32 'isa.a32::ldr-l-t2 :u 1 :rt 15 :imm12 8)))

(when (> *a32pc-fail* 0)
  (error "a32pc: ~D assertions failed" *a32pc-fail*))

(format t "a32pc: PASS~%")
