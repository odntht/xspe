;;;; branch.lisp - branch odds, model :branch facts, DEFINSN :branch-hint and cost chooser (src/core/branch.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors

(in-package :core)

(defun fmt-f (x)
  (if x (format nil "~,4F" x) "unknown"))

;; 1. Branch odds priority order and provenance (guest-hint is :guessed, not :documented)
(dolist (spec '(("measured 90/100" (:taken 90 :total 100 :turns 4 :guard t :guest-hint :not-taken :direction :forward))
                ("counted 64 turns" (:turns 64 :guard t :guest-hint :not-taken :direction :forward))
                ("known guard" (:guard t :guest-hint :taken :direction :backward))
                ("guest hint taken" (:guest-hint :taken :direction :forward))
                ("guest hint not-taken" (:guest-hint :not-taken :direction :backward))
                ("direction backward" (:direction :backward))
                ("direction forward" (:direction :forward))
                ("unknown" ())))
  (let ((o (apply #'branch-odds (second spec))))
    (format t "odds ~A: p=~A source=~(~A~) reason=~(~A~)~%"
            (first spec) (fmt-f (getf o :p)) (getf o :source) (getf o :reason))))

;; 2. Model :branch facts (SPU, PPU, A64 Amberlith-measured via legacy synthesis, generic-cpu unknown)
(dolist (m '(isa.spu::cell-spu isa.ppc::cell-ppu isa.a64::a64-a53 isa.a64::a64-a73))
  (let ((bi (model-branch-info m)))
    (format t "model ~(~A~): miss=~A(~(~A~)) taken=~A(~(~A~)) expects=~(~A~) hint=~(~S~)~%"
            m (fmt-f (getf bi :miss)) (getf bi :miss-source)
            (fmt-f (getf bi :taken)) (getf bi :taken-source)
            (getf bi :expects) (getf bi :hint))))
(let ((unk (model-branch-info 'generic-cpu :errorp nil)))
  (unless (and (null (getf unk :miss)) (eq (getf unk :miss-source) :unknown)
               (eq (getf unk :expects) :unknown))
    (error "expected unknown branch info for generic-cpu with :errorp nil, got ~S" unk))
  (format t "model generic-cpu(:errorp nil): miss=~A(~(~A~)) expects=~(~A~)~%"
          (fmt-f (getf unk :miss)) (getf unk :miss-source) (getf unk :expects)))

;; 3. DEFINSN :branch-hint discovery across PPC (bc, bclr, bcctr with cond/ctr forms) and SPU
(dolist (isa '(isa.ppc::ppu isa.spu::spu))
  (let ((hints (isa-branch-hint-insns isa)))
    (format t "hints ~(~A~):~{ ~(~A~)(~(~A~))~}~%"
            isa
            (loop for (insn . h) in hints
                  collect (insn-name insn)
                  collect (getf h :kind)))))

;; 3b. Verify PPC bc BO forms: cond (mask 3, 2/3) vs ctr (mask 9, 8/9; bdz=18 is no hint, bdnz+=25)
(let* ((bc (find-if (lambda (i) (string-equal (symbol-name (insn-name i)) "BC"))
                    (isa-insn-list 'isa.ppc::ppu)))
       (forms (getf (insn-branch-hint bc) :forms))
       (cond-f (find :cond forms :key (lambda (f) (getf f :kind))))
       (ctr-f (find :ctr forms :key (lambda (f) (getf f :kind)))))
  (unless (and cond-f ctr-f
               (= (logand 18 (getf ctr-f :mask)) (getf ctr-f :none))
               (= (logior 16 (getf ctr-f :taken)) 25)
               (= (logior 16 (getf ctr-f :not-taken)) 24)
               (= (logior 12 (getf cond-f :taken)) 15)
               (= (logior 12 (getf cond-f :not-taken)) 14))
    (error "PPC bc BO forms mismatch: ~S" forms))
  (format t "ppc bo-forms: cond-mask=~D ctr-mask=~D bdnz+=~D bdz-hint=~D~%"
          (getf cond-f :mask) (getf ctr-f :mask)
          (logior 16 (getf ctr-f :taken)) (logand 18 (getf ctr-f :mask))))

;; 4. Branch cost & 4-form chooser across :falls (SPU), :back (static), and :learns (PPU / A64)
;; 4a. SPU 64-turn backward loop with :allow-invert t: MUST NOT invert backward loop; picks :hinted (~1.30)
(let* ((loop64 (branch-odds :turns 64))
       (asis (branch-cost 'isa.spu::cell-spu loop64 :issue 1 :direction :backward))
       (hint (branch-cost 'isa.spu::cell-spu loop64 :issue 1 :direction :backward :hinted :taken :hint-issue 1 :turns 64))
       (pick (choose-branch-form 'isa.spu::cell-spu loop64 :issue 1 :direction :backward
                                 :hint-issue 1 :turns 64 :allow-invert t)))
  (unless (eq (getf pick :form) :hinted)
    (error "expected :hinted on SPU 64-turn backward loop (must not invert), got ~S" pick))
  (format t "spu loop-64: as-is=~A hinted=~A pick=~(~A~) (~(~A~))~%"
          (fmt-f (getf asis :cost)) (fmt-f (getf hint :cost)) (getf pick :form) (getf pick :bound)))

;; 4b. SPU 64-turn loop where hint cannot stand 8 insns ahead or is past +255 reach: rejects :hinted
(let* ((loop64 (branch-odds :turns 64))
       (too-close (choose-branch-form 'isa.spu::cell-spu loop64 :issue 1 :direction :backward
                                      :hint-issue 1 :turns 64 :hint-insns 4))
       (too-far (choose-branch-form 'isa.spu::cell-spu loop64 :issue 1 :direction :backward
                                    :hint-issue 1 :turns 64 :hint-dist 256))
       (at-edge (choose-branch-form 'isa.spu::cell-spu loop64 :issue 1 :direction :backward
                                    :hint-issue 1 :turns 64 :hint-insns 8 :hint-cycles 11 :hint-dist 255)))
  (unless (and (eq (getf too-close :form) :as-is)
               (eq (getf too-far :form) :as-is)
               (eq (getf at-edge :form) :hinted))
    (error "SPU :ahead constraint check failed: close=~S far=~S edge=~S" too-close too-far at-edge))
  (format t "spu ahead-check: close=~(~A~) far=~(~A~) edge=~(~A~)~%"
          (getf too-close :form) (getf too-far :form) (getf at-edge :form)))

;; 4c. SPU 1-turn loop (p = 0, always falls through): keeps :as-is (no wasted hint)
(let* ((loop1 (branch-odds :turns 1))
       (pick (choose-branch-form 'isa.spu::cell-spu loop1 :issue 1 :direction :backward :hint-issue 1 :turns 1)))
  (unless (eq (getf pick :form) :as-is)
    (error "expected :as-is on SPU 1-turn loop, got ~S" pick))
  (format t "spu loop-1: pick=~(~A~) cost=~A~%" (getf pick :form) (fmt-f (getf pick :cost))))

;; 4d. SPU 50/50 branch with select-cost 2.0: picks :select over 10.0-cycle branch
(let* ((even (branch-odds :direction :forward))
       (pick (choose-branch-form 'isa.spu::cell-spu even :issue 1 :select-cost 2.0)))
  (unless (eq (getf pick :form) :select)
    (error "expected :select on SPU 50/50 branch, got ~S" pick))
  (format t "spu 50/50 select: pick=~(~A~) cost=~A~%" (getf pick :form) (fmt-f (getf pick :cost))))

;; 4e. SPU inverted guard (taken 255/256, forward) with allow-invert: flips to :inverted so hot path falls through
(let* ((inv-guard (branch-invert-odds (branch-odds :guard t)))
       (pick (choose-branch-form 'isa.spu::cell-spu inv-guard :issue 1 :direction :forward :allow-invert t :turns 1)))
  (unless (eq (getf pick :form) :inverted)
    (error "expected :inverted for hot-taken forward guard on SPU, got ~S" pick))
  (format t "spu hot-taken guard: pick=~(~A~) cost=~A~%" (getf pick :form) (fmt-f (getf pick :cost))))

;; 4f. Static :back core: backward loop pays no mispredict; forward 7/8 branch prefers :inverted
(let* ((static-core '(:miss 12 :taken 1 :expects :back :hint nil :miss-source :documented :taken-source :documented))
       (bwd (branch-odds :direction :backward))
       (p-bwd (choose-branch-form static-core bwd :issue 1 :direction :backward :allow-invert t))
       (p-fwd (choose-branch-form static-core bwd :issue 1 :direction :forward :allow-invert t)))
  (unless (and (eq (getf p-bwd :form) :as-is) (eq (getf p-fwd :form) :inverted))
    (error "static :back mismatch: bwd=~S fwd=~S" p-bwd p-fwd))
  (format t "static-back: bwd=~(~A~)(~A) fwd=~(~A~)(~A)~%"
          (getf p-bwd :form) (fmt-f (getf p-bwd :cost))
          (getf p-fwd :form) (fmt-f (getf p-fwd :cost))))

;; 4g. Learning core (PPU / A64): surprise is :upper bound and :select is NOT weighed against a branch yet
(let* ((even (branch-odds :direction :forward))
       (pick (choose-branch-form 'isa.ppc::cell-ppu even :issue 1 :select-cost 2.0)))
  (unless (and (eq (getf pick :form) :as-is) (eq (getf pick :bound) :upper))
    (error "learning core must not weigh :select yet and must tag :upper bound: ~S" pick))
  (format t "ppu learning 50/50: pick=~(~A~) bound=~(~A~) cost=~A~%"
          (getf pick :form) (getf pick :bound) (fmt-f (getf pick :cost))))
