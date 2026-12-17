;;;; mipsi386.lisp - 32-bit MIPS (the R3000A) and the VR4300 on IA-32: each model's coverings, verified and proved.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pair of a 32-bit MIPS guest with the IA-32 host (i386.lisp): for
;;;; each guest instruction with one GPR result, or a store and nothing
;;;; else (guest-mips.lisp), the guest side gives the expression to cover in
;;;; the host's terms, the generic matcher covers it with the tiles of the
;;;; build's i386 model, priced by its cost model, and
;;;;
;;;;  - VERIFY-MIPS-I386 runs the guest instruction (its interpreter
;;;;    function) and the plan (the tiles' bodies) on random registers,
;;;;    fields and memory, and compares, the trap conditions too;
;;;;  - PROVE-MIPS-I386 proves the plan equal to what the instruction writes
;;;;    as symexec finds it (prove.lisp: SAT), for every value of its
;;;;    registers, fields and memory.
;;;;
;;;; The host's terms. A guest register is a host register holding its low
;;;; 32 bits: the R3000A's registers are 32 bits [R3000A] (its state's slot
;;;; is wider, the R5900 sharing the struct). A guest read of register r is
;;;; (wrap 32 (:reg r)), (:reg r) then a 32-bit leaf; a result is written as
;;;; (wrap 32 v). The proof checks this view: it compares the plan, its
;;;; registers read as (wrap 32 x), with the guest's own expression, which
;;;; reads the whole slot. Memory: the guest's accesses as the host's
;;;; (HOST-MEMORY-MODEL), at the offsets of the build's host map, which the
;;;; guest's semantics already hold (i386.lisp's header).
;;;;
;;;; Loads, the load delay and traps are as on the R5900 host
;;;; (mipsmips.lisp's header): the plan is the value the load delivers, a
;;;; translator places it after the next instruction; a trap condition is
;;;; part of the plan, tested before it.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(mips-i386-tilings verify-mips-i386 prove-mips-i386 print-mips-i386))

  (defun mips-i386-32-view (insn &optional loaded)
    "((guest (:reg f)) . (wrap 32 (:reg f))) for each register field of INSN"
    (declare (ignore loaded))
    (loop for f in (insn-fields insn)
          collect (cons (list :reg (first f)) `(wrap 32 (:reg ,(first f))))))

  (defun mips-i386-result (insn)
    "-> the register field written (nil for a store), the value and the trap
     conditions in the host's terms; nil when INSN has no such result"
    (multiple-value-bind (dest e traps ok) (mips-guest-raw insn)
      (when ok
        (let* ((view (mips-i386-32-view insn))
               (x (host-memory-model (sublis view e :test #'equal) (isel-host :i386) (insn-isa insn))))
          (values dest
                  (if (and (consp x) (eq (car x) 'le-store))
                      (list (first x) (second x) (mips-normal (third x) insn 32)
                            (mips-normal `(wrap ,(second x) ,(fourth x)) insn 32))
                      (mips-normal `(wrap 32 ,x) insn 32))
                  (mapcar (lambda (tr) (mips-normal `(b2i ,(sublis view tr :test #'equal)) insn 32))
                          traps))))))

  (defun mips-i386-tilings (guest)
    "for each instruction of the 32-bit MIPS model GUEST with one GPR result,
     or a store and nothing else: (name cost plan dest guards traps), cost
     and plan nil when the build model's tiles cover none"
    (insn-pair-tilings guest (isel-host :i386) :result #'mips-i386-result
                       :uwidth (lambda (insn) (mips-uwidth insn 32)) :static-fields t))

  (defun verify-mips-i386 (guest name plan dest traps samples)
    "VERIFY-INSN-PAIR of GUEST instruction NAME's PLAN, a guest register held
     as its low 32 bits"
    (verify-insn-pair guest (isel-host :i386) name plan dest traps samples
                      :image (lambda (v) (ldb (byte 32 0) v))))

  (defun prove-mips-i386 (guest tilings)
    "((name status microseconds) ...): each plan of TILINGS proved equal to
     the value GUEST's instruction writes (its load's value in flight; the
     trap conditions apart) as symexec finds it"
    (prove-insn-pair guest (isel-host :i386) tilings :raw-fn #'mips-guest-raw))

  (defun print-mips-i386 (guest &optional (samples 0))
    "every plan of GUEST on the build's i386 model, verified on SAMPLES random
     inputs, then proved; the forms the plans hold, each checked against the
     model"
    (let ((ts (mips-i386-tilings guest)) (*print-pretty* nil) (forms nil))
      (format t "~(~A~) -> i386 (~(~A~), cost model ~(~A~)): ~D tiles~%"
              guest (isa.i386::i386-model) *cost-cpu* (length (i386-tiles)))
      (dolist (x ts)
        (when (second x)
          (dolist (f (i386-plan-forms (third x))) (pushnew f forms))
          (format t "~(~A~) [~D]~{ ~(~A~)~}~@[ unless~{ ~(~A~)~}~]~@[ verified ~A~]~%"
                  (first x) (second x) (plan-ssa (third x))
                  (mapcar (lambda (tr) (if (and (consp tr) (eq (car tr) 'b2i)) (second tr) tr)) (sixth x))
                  (and (> samples 0)
                       (format nil "~D/~D" (verify-mips-i386 guest (first x) (third x) (fourth x) (sixth x) samples)
                               samples)))))
      (format t "~(~A~): ~D instructions with one GPR result or a store, ~D covered~%"
              guest (length ts) (count-if #'second ts))
      (format t "not covered:~{ ~(~A~)~}~%" (mapcar #'first (remove-if #'second ts)))
      (prove-report (format nil "~(~A~) -> i386 (~(~A~))" guest (isa.i386::i386-model)) (prove-mips-i386 guest ts))
      (setq forms (sort forms #'string< :key #'symbol-name))
      (format t "forms of the plans:~{ ~(~A~)~}~%" forms)
      (format t "forms the model ~(~A~) has not:~{ ~(~A~)~}~%" (isa.i386::i386-model)
              (remove-if (lambda (f) (isa.i386::i386-form-in-model-p (isa.i386::i386-form f))) forms))))

  ;; ---- a 32-bit model: a register in a host register --------------------------------------
  ;; A model of :xlen 32 (the R3000A) has registers as wide as the host's: guest register g is
  ;; host place g, its 32 bits (the state's slot holds it zero-extended: src/isa/mips/state.lisp, so
  ;; its low word is the whole value). The terms are MIPS-I386-RESULT's (above): a register read as
  ;; (wrap 32 (:reg f)), a value written as (wrap 32 v), a load's value in flight to the load-delay
  ;; slot's low word ((:slot ldv 32): the slot's high word stays 0, as the interpreter leaves it), a
  ;; load's address as its 32 bits. One declaration for each such model of the build: nothing in it
  ;; is the model's own.
  (defun mips-i386-32-value (insn e)
    (mips-normal `(wrap 32 ,(sublis (mips-i386-32-view insn) e :test #'equal)) insn 32))

  (defmacro define-mips-i386-32-pairs ()
    `(progn
       ,@(loop for m in (isa.mips:mips-models)
               when (eql (isa.mips:mips-model-prop :xlen m) 32)
                 collect `(define-mips-rec-host :i386 ,m
                            :title (lambda () (format nil "i386 (~(~A~))" (isa.i386::i386-model)))
                            :note "a register in a host register"
                            :bits 32
                            :value (lambda (insn dest e) (list (cons (list :gpr dest) (mips-i386-32-value insn e))))
                            :inflight (lambda (insn e) (list (cons (list :slot 'ldv 32) (mips-i386-32-value insn e))))
                            :cond (lambda (insn c)
                                    (mips-normal `(b2i ,(sublis (mips-i386-32-view insn) c :test #'equal)) insn 32))
                            :address (lambda (insn va base)
                                       (declare (ignore base))
                                       (list (cons '(:keep 0) (mips-i386-32-value insn va))))
                            :view #'mips-i386-32-view))))
  (define-mips-i386-32-pairs)

  ;; ---- the VR4300: 64-bit registers in two halves ------------------------------------
  ;; A VR4300 GPR is 64 bits [VR4300] and the host's registers 32: guest
  ;; register g is two places of 32 bits, (:reg g) its low half and (:reg
  ;; (+ 32 g)) its high half (the recompiler's GPR numbers 0-63, its state's
  ;; two words of the slot). The guest's (:reg f) is, in the host's terms,
  ;;
  ;;   (logior (wrap 32 (:reg f)) (ash (wrap 32 (:reg (+ 32 f))) 32))
  ;;
  ;; and what an instruction writes, V (64 bits), is two writes: the low
  ;; half (wrap 32 V) to (:gpr rd), the high half (wrap 32 (ash V -32)) to
  ;; (:gpr (+ 32 rd)). Every plan runs before any write (src/rec/gen.lisp),
  ;; so the two halves read the registers as the instruction found them.
  ;;
  ;; The fact "high = the sign of low". Most VR4300 instructions are 32-bit
  ;; ones, which write (sext 32 x): their high half is the low half's bit 31
  ;; repeated. Where the prover shows that (for every value of the
  ;; registers and fields, WIDE-SEXT-P), the high half is written after
  ;; the low one, from it: a write to (:gpr-then (+ 32 rd)), its plan the
  ;; cover of (wrap 32 (ash (sext 32 (wrap 32 (:reg rd))) -31)), one SAR
  ;; r32, 31 of the new low half. The proof of that plan puts the guest's
  ;; low half in place of (:reg rd).
  ;;
  ;; The VR4300's terms on IA-32 (DEFINE-MIPS-REC-HOST, guest-mips.lisp):
  ;; guest registers as halves via WIDE-REG-VIEW / WIDE-SPLIT /
  ;; WIDE-GPR-WRITES (split.lisp), a branch's or trap's condition as the
  ;; low half's, a load's address as its low half and base guard, and the
  ;; loaded word as (:reg +LOADED-REG+) / (:reg +LOADED-HIGH-REG+).

  (defun vr4300-base-guard (f)
    "1 when register F is a negative sign-extended 32-bit value (its high
     half all ones, its low half's bit 31 set): then an address F + a
     16-bit offset whose low half has bit 31 set (a KSEG0 or KSEG1 one) has
     the high half all ones, a sign-extended 32-bit address (the :check
     below proves it); 0 sends the access the interpreter's way"
    `(b2i (= (wrap 32 (logand (:reg (+ 32 ,f)) (wrap 32 (ash (sext 32 (wrap 32 (:reg ,f))) -31)))) #xFFFFFFFF)))

  (define-mips-rec-host :i386 :vr4300
    :title (lambda () (format nil "i386 (~(~A~))" (isa.i386::i386-model)))
    :note "registers as 32-bit halves"
    :bits 32
    :value (lambda (insn dest e)
             (wide-gpr-writes insn dest e
                              :fields (mips-field-widths insn) :isa (insn-isa insn)
                              :normalizer (lambda (x) (mips-normal x insn 32))))
    :cond (lambda (insn c)
            (let ((s (wide-split `(b2i ,c))))
              (and s (mips-normal `(wrap 32 ,(first s)) insn 32))))
    :address (lambda (insn va base)
               (let ((s (wide-split va)))
                 (when s
                   (list (cons '(:keep 0) (mips-normal `(wrap 32 ,(first s)) insn 32))
                         (cons '(:keep 1) (mips-normal (vr4300-base-guard base) insn 32))))))
    :view (lambda (insn loaded)
            (append (wide-reg-view insn)
                    (and loaded `(((:reg ,+loaded-reg+)
                                   . (logior (wrap 32 (:reg ,+loaded-reg+)) (ash (wrap 32 (:reg ,+loaded-high-reg+)) 32)))))))
    ;; (:keep 1), the guard as it is; the check, what it gives
    :want (lambda (target base view)
            (if (equal target '(:keep 1))
                (sublis view (vr4300-base-guard base) :test #'equal)
                (error "the VR4300's loads on IA-32 write no address ~S" target)))
    ;; the guard and a KSEG address give a sign-extended one
    :check (lambda (insn va base view)
             (let ((r (prove-same `(logand ,(sublis view (vr4300-base-guard base) :test #'equal)
                                           (b2i (>= (wrap 32 ,va) #x80000000))
                                           (b2i (/= (wrap 32 (ash (wrap 64 ,va) -32)) #xFFFFFFFF)))
                                  0 :fields (mips-field-widths insn) :isa (insn-isa insn))))
               (and (not (eq (car r) :proved)) r)))))

;; ---- the VR4300 with no list: the auto pair ------------------------------------------
;; Every VR4300 instruction searched, sampled and proved by the generic front (autopair.lisp; its 64-bit
;; registers as 32-bit words by frontwide.lisp, its traps planned as guards, its branches' conditions as
;; goals), in a build that has the model: src/rec/mips.lisp takes these plans before the hand pair's above
;; (MIPS-EMITTER-ROWS), which stay for what the auto pair does not plan yet.
(define-auto-pair "mipsi386" :guest isa.mips::vr4300 :host :i386 :var *mipsi386-auto*)
