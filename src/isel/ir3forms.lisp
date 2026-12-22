;;;; ir3forms.lisp - the ir3 forms grv's Adreno plans name: each form's instruction and condition (ir3.lisp's tiles, grvadreno.lisp's emission).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Data alone, so the run time (grvadreno.lisp, its plans file) reads it without isel's core; ir3.lisp makes
;;;; the tiles from it at build time.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(ir3-tile ir3-tiles ir3-tile-cost ir3-tile-emit))

  (defparameter *ir3-conds* '(("lt" . 0) ("le" . 1) ("gt" . 2) ("ge" . 3) ("eq" . 4) ("ne" . 5))
    "the #cond enum's values (alu.lisp's IR3-COND-VALUE)")

  ;; the tiles: (op ir3-name cond rkind okinds &key cost float mods approx); the sources named s0 s1 s2 in the
  ;; semantics' order
  (defparameter *ir3-tile-specs*
    (append
     '(("add.u" "add.u" nil :u32 (:u32 :u32)) ("sub.u" "sub.u" nil :u32 (:u32 :u32))
       ("min.u" "min.u" nil :u32 (:u32 :u32)) ("max.u" "max.u" nil :u32 (:u32 :u32))
       ("min.s" "min.s" nil :u32 (:u32 :u32)) ("max.s" "max.s" nil :u32 (:u32 :u32))
       ("and.b" "and.b" nil :u32 (:u32 :u32)) ("or.b" "or.b" nil :u32 (:u32 :u32))
       ("xor.b" "xor.b" nil :u32 (:u32 :u32)) ("not.b" "not.b" nil :u32 (:u32))
       ("shl.b" "shl.b" nil :u32 (:u32 :u32)) ("shr.b" "shr.b" nil :u32 (:u32 :u32))
       ("ashr.b" "ashr.b" nil :u32 (:u32 :u32)) ("bfrev.b" "bfrev.b" nil :u32 (:u32))
       ("clz.b" "clz.b" nil :u32 (:u32))
       ("mull.u" "mull.u" nil :u32 (:u32 :u32) :cost 2)
       ("madsh.m16" "madsh.m16" nil :u32 (:u32 :u32 :u32) :cost 2)
       ("sel.b32" "sel.b32" nil :u32 (:u32 :bool :u32))
       ("and.bool" "and.b" nil :bool (:bool :bool)) ("or.bool" "or.b" nil :bool (:bool :bool))
       ("xor.bool" "xor.b" nil :bool (:bool :bool)))
     (loop for (c . k) in *ir3-conds*
           collect (list (format nil "cmps.u.~A" c) "cmps.u" k :bool '(:u32 :u32))
           collect (list (format nil "cmps.s.~A" c) "cmps.s" k :bool '(:u32 :u32)))
     ;; floats (f32 patterns in 32-bit lanes; a :float form takes no immediate: ir3 reads one as no f32)
     '(("add.f" "add.f" nil :u32 (:u32 :u32) :float t) ("sub.f" "add.f" nil :u32 (:u32 :u32) :float t :mods (nil (:fneg)))
       ("mul.f" "mul.f" nil :u32 (:u32 :u32) :float t) ("min.f" "min.f" nil :u32 (:u32 :u32) :float t)
       ("max.f" "max.f" nil :u32 (:u32 :u32) :float t) ("mad.f32" "mad.f32" nil :u32 (:u32 :u32 :u32) :float t)
       ("floor.f" "floor.f" nil :u32 (:u32) :float t) ("ceil.f" "ceil.f" nil :u32 (:u32) :float t)
       ("rndne.f" "rndne.f" nil :u32 (:u32) :float t) ("trunc.f" "trunc.f" nil :u32 (:u32) :float t))
     ;; the SFU's functions (cat4), approximate: each is the grv kind it computes near (:approx), a plan only for a kind
     ;; of :approx-ok under the unsafe float model, the Adreno's own (DraVee, 09/12: "Tudo nativo, de preferencia pra
     ;; GPU"); the CPU's draws keep the exact ones
     '(("rcp" "rcp" nil :u32 (:u32) :float t :approx "frcp" :cost 4) ("rsq" "rsq" nil :u32 (:u32) :float t :approx "frsq" :cost 4)
       ("sqrt" "sqrt" nil :u32 (:u32) :float t :approx "fsqrt" :cost 4) ("log2" "log2" nil :u32 (:u32) :float t :approx "flg2" :cost 4)
       ("exp2" "exp2" nil :u32 (:u32) :float t :approx "fex2" :cost 4) ("sin" "sin" nil :u32 (:u32) :float t :approx "fsin" :cost 4)
       ("cos" "cos" nil :u32 (:u32) :float t :approx "fcos" :cost 4))
     (loop for (c . k) in *ir3-conds*
           collect (list (format nil "cmps.f.~A" c) "cmps.f" k :bool '(:u32 :u32) :float t))))

  (defun ir3-tile-emit (op)
    "(ir3-name cond float negs) of form OP: the instruction grvadreno.lisp writes, its #cond (nil: none), 1 when it
     is a float form (no immediate), its sources' (neg) as bits (1 the first, 2 the second, 4 the third)"
    (let* ((s (or (assoc op *ir3-tile-specs* :test #'string=) (error "ir3.lisp: no form ~A" op)))
           (k (nthcdr 5 s)))
      (list (second s) (third s) (if (getf k :float) 1 0)
            (loop for m in (getf k :mods) for i from 0 sum (if (member :fneg m) (ash 1 i) 0))))))
