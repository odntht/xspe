;;;; ppci386.lisp - the PPU (PowerPC, the Cell's) on IA-32: its coverings with a register as two halves, proved.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pair of the PowerPC guest (src/isa/ppc) with the IA-32 host
;;;; (i386.lisp), for the recompiler of src/rec/ppci386*.lisp. The guest
;;;; side is the generic DEFINSN front (front.lisp, GUEST-FRONT: what each
;;;; instruction writes under each of its variants' assumptions, its
;;;; accesses in the host's memory model), as the x86-64 pair
;;;; (ppcx86.lisp) takes it. What is this pair's own is the 32-bit host:
;;;;
;;;;  - a PPU GPR is 64 bits, a host register 32: guest register g is two
;;;;    places, (:reg g) its low half and (:reg (+ 32 g)) its high half (the
;;;;    recompiler's GPR numbers 0-63, the two words of the state's slot),
;;;;    as the VR4300's (mipsi386.lisp, "The VR4300: 64-bit registers in two
;;;;    halves"). What an instruction writes to a GPR, V, is two writes, the
;;;;    low half (wrap 32 V) and the high half (wrap 32 (ash V -32)), each
;;;;    covered on its own; where the prover shows the high half is the low
;;;;    one's sign, it is a (:gpr-then (+ 32 rt)) write, one SAR of the new
;;;;    low half (gen.lisp);
;;;;  - state slots of 64 bits: npc is 32-bit on Cell/PS3 (*ppu-addr-slots*,
;;;;    src/isa/ppc/util.lisp: its high word is 0); LR and CTR split as two
;;;;    32-bit limbs (:slot s and :slot s-HI, like GPRs); XER's bits used
;;;;    here are in its low word (xer-hi stays unchanged), else the
;;;;    instruction runs in the interpreter;
;;;;  - memory: the front's accesses, (le-mem n a) and (le-store n a v), at
;;;;    the 32-bit offset a (the PS3's flat map); the recompiler adds guest
;;;;    memory's host address as the displacement (src/rec/emit.lisp,
;;;;    REC-X86-MEM on IA-32).
;;;;
;;;; PPU-I386-SPLIT gives the two halves of a 64-bit expression by exact
;;;; identities of two's complement arithmetic on (hi * 2^32 + lo) [HD13]
;;;; (the carry of a sum is the unsigned compare of the low sum with an
;;;; addend, 2-16); a comparison of 64-bit values is one of their halves
;;;; (the high halves, then the low ones unsigned when they are equal). It
;;;; extends VR4300-SPLIT (mipsi386.lisp) with what the PPU's semantics hold
;;;; (bit fields, DPB, rotates of 32 bits, byte swaps, loads, boolean IFs);
;;;; a form it does not split leaves the instruction to the interpreter. The
;;;; prover checks every plan against the guest's own expression with its
;;;; registers as halves (PROVE-PPU-I386), so a wrong identity here is
;;;; refuted, not emitted.
;;;;
;;;; Covered: the branches (b, bc with 64-bit CTR's decrement, bclr, bcctr,
;;;; the link forms: npc is 32-bit, LR and CTR are 2x32 limbs), the record forms (CR0
;;;; from the result and XER[SO]), the carries of 32-bit sums (XER[CA]:
;;;; addc, adde, addic, addic., subfc, subfe, subfic, addze, addme, subfze,
;;;; subfme) and srawi's, mullw, mulhw and mulhwu (IMUL's and MUL's EDX:
;;;; i386.lisp's (:out form EDX)), slw and srw (a count of 0 to 63 in CL),
;;;; mfspr and mtspr of LR and CTR.
;;;;
;;;; Not covered (the interpreter runs them, called from the block): the
;;;; FPU and VMX (no FPR or VR file in the pair); 64-bit products,
;;;; quotients and shifts (mulld, mulhd, divw, sld, srd, srad, sradi), whose
;;;; high half no plan describes yet; sraw (its count and carry); mfspr and
;;;; mtspr of XER (XER's high word is no plan's); mfcr and mtcrf (mfocrf,
;;;; mtocrf: no variant splits); addic. needs 7 temporaries, the map has 6.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(ppu-i386-tilings dump-ppu-i386-tilings print-ppu-i386 prove-ppu-i386 ppu-i386-split
            ppu-i386-auto-plans))

  (defparameter *ppu-i386-slots*
    (guest-slots 'isa.ppc::ppu :exclude '(fpscr vscr))
    "the PPU state slots the pair's plans read and write: its DEFREGS and DEFCONTROL's (as the x86-64
     pair's, ppcx86.lisp), each a 32-bit word on this host")

  (defun ppu-i386-slot-width (s)
    (or (cdr (find s *ppu-i386-slots* :key #'car :test #'core::same-name-p)) 64))

  ;; THE PS3'S CODE ADDRESSES ARE 32 BITS. The PS3's effective addresses (its HLE's: lv2 maps a
  ;; process's memory below 4 GiB, src/sys/ps3) are 32 bits, so npc (*ppu-addr-slots*,
  ;; src/isa/ppc/util.lisp) has a high word of 0 on this pair: its plans write and read the low word
  ;; only, and the proofs verify the guest expression's high word is 0. LR and CTR are 64-bit 2x32
  ;; limbs like GPRs. A fact of the PS3 pair, not of the recompiler (the x86-64 pair, ppcx86.lisp,
  ;; keeps the 64 bits).
  (defparameter *ppu-i386-addr-slots* *ppu-addr-slots*
    "the 64-bit slots whose high word this pair takes as 0 (above)")

  (defun ppu-i386-addr-slot-p (s)
    (member (symbol-name s) *ppu-i386-addr-slots* :test #'string=))

  (defun ppu-i386-hi-slot (s)
    "the leaf of the high word of the 64-bit slot S: a place no emitter loads (the plans may not read it)"
    (list :slot-hi s))

  (defun ppu-i386-uwidth (insn)
    "the leaves' widths in the host's terms: a register half or a slot's word 32 bits, a field its own"
    (wide-uwidth insn 32))

  (defun ppu-i386-bits (x)
    (wide-bits x 32))

  (defun ppu-i386-wraps (x &optional outer)
    (wide-wraps x outer 32))

  (defun ppu-i386-normal (x insn)
    "X in 32-bit host normal form (split.lisp, WIDE-NORMAL)"
    (wide-normal x insn :limb-width 32))

  (defun ppu-i386-none-p (x)
    "does X need a half no plan can give (a 64-bit product's high half, a slot's high word)?"
    (wide-split-none-p x))

  (defun ppu-i386-slot-limbs ()
    (guest-wide-slot-limbs *ppu-i386-slots* :addr-slots *ppu-i386-addr-slots*))

  (defun ppu-i386-split (x)
    "-> the low and high halves (expressions of 32-bit values, not wrapped) of X, a value of the PPU's
     terms (at most 64 bits) whose registers are (:reg f) and slots (:slot s), or nil when X has a form
     this does not split (split.lisp, WIDE-SPLIT)"
    (wide-split x :limb-width 32 :limbs 2 :reg-stride 32
                  :slots *ppu-i386-slots* :addr-slots *ppu-i386-addr-slots*
                  :slot-limbs (ppu-i386-slot-limbs)))

  (defun ppu-i386-sext-p (insn e)
    "is the high half of E, a value PPU instruction INSN writes, its low half's sign, for every value of
     the registers and fields (proved)?"
    (wide-sext-p e :limb-width 32 :limbs 2
                   :fields (guest-field-widths 'isa.ppc::ppu insn)
                   :slots (ppu-i386-proof-slots) :isa 'isa.ppc::ppu))

  (defun ppu-i386-writes (insn effects)
    "-> EFFECTS ((target . expr) ..., the front's, in the host's memory model) of PPU instruction INSN as
     this host's writes, each register and wide non-addr slot (LR/CTR) a pair of halves; nil when one
     does not split"
    (let* ((fields (guest-field-widths 'isa.ppc::ppu insn))
           (slot-limbs (ppu-i386-slot-limbs))
           (proof-slots (ppu-i386-proof-slots))
           (norm (lambda (expr) (ppu-i386-normal expr insn)))
           (out nil))
      (dolist (ef effects (nreverse out))
        (let ((target (car ef)) (v (cdr ef)))
          (case (car target)
            (:gpr
             (let ((ws (wide-gpr-writes insn (second target) v
                                        :limb-width 32 :limbs 2 :reg-stride 32
                                        :slot-limbs slot-limbs :slots proof-slots
                                        :addr-slots *ppu-i386-addr-slots*
                                        :fields fields :isa 'isa.ppc::ppu
                                        :normalizer norm :allow-sext-then t)))
               (unless ws (return nil))
               (dolist (w ws) (push w out))))
            (:slot
             (let* ((s (second target)) (sw (third target))
                    (parts (ppu-i386-split v)))
               (cond ((or (<= sw 32) (ppu-i386-addr-slot-p s))
                      (unless (and parts (not (wide-split-none-p (first parts)))) (return nil))
                      (push (cons (list :slot s (min sw 32)) (funcall norm `(wrap 32 ,(first parts)))) out))
                     (t
                      (unless (and parts (not (wide-split-none-p parts))) (return nil))
                      (push (cons (list :slot s 32) (funcall norm `(wrap 32 ,(first parts)))) out)
                      (unless (equal (second parts) (list :slot (ppu-i386-hi-name s)))
                        (push (cons (list :slot (ppu-i386-hi-name s) 32)
                                    (funcall norm `(wrap 32 ,(second parts))))
                              out))))))
            (:store
             (let ((ws (wide-split-writes insn (list ef)
                                          :limb-width 32 :limbs 2 :reg-stride 32
                                          :slot-limbs slot-limbs :slots proof-slots
                                          :addr-slots *ppu-i386-addr-slots*
                                          :fields fields :isa 'isa.ppc::ppu
                                          :normalizer norm :allow-sext-then t)))
               (unless ws (return nil))
               (dolist (w ws) (push w out))))
            (t (return nil)))))))

  (defun ppu-i386-front ()
    "the front for SEARCH-VARIANTS: GUEST-FRONT's items (no FPR or VR file: the FPU and VMX are not this
     pair's), each write split into halves; an item with a write that does not split is left out"
    (let ((front (guest-front 'isa.ppc::ppu (isel-host :i386) :slots *ppu-i386-slots* :files nil
                              :extra-readers *ppu-extra-readers* :fpr-compat t)))
      (lambda (insn)
        (loop for (assume effects guards) in (ppu-i386-choices insn (funcall front insn))
              for writes = (ppu-i386-writes insn effects)
              when writes collect (list assume writes guards)))))

  (defun ppu-i386-fold (x)
    "X with its tests of constants decided and the choices they make taken"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (member (car x) '(1- 1+)) (= (length x) 2))
           (ppu-i386-fold `(,(if (eq (car x) '1-) '- '+) ,(second x) 1)))
          ;; a nonnegative static value shifted right past its bits: 0 (SRAWI's mask of the high word)
          ((and (eq (car x) 'ash) (integerp (third x)) (< (third x) 0) (static-p (second x))
                (multiple-value-bind (lo hi) (const-range (ppu-i386-fold (second x)))
                  (and lo (>= lo 0) (< hi (ash 1 (- (third x)))))))
           0)
          ;; a static value its range gives exactly
          ((and (static-p x) (not (eq (car x) 'quote))
                (multiple-value-bind (lo hi) (const-range x) (and lo (= lo hi))))
           (const-range x))
          (t (let ((x (cons (car x) (mapcar #'ppu-i386-fold (cdr x)))))
               (cond ((and (eq (car x) '=) (= (length x) 3) (integerp (second x)) (integerp (third x)))
                      (= (second x) (third x)))
                     ;; a comparison of a field with a constant its range decides (SRAWI's SH >= 64)
                     ((and (member (car x) '(< <= > >=)) (= (length x) 3) (static-p (second x)) (static-p (third x))
                           (const-range (second x)) (const-range (third x)))
                      (multiple-value-bind (l1 h1) (const-range (second x))
                        (multiple-value-bind (l2 h2) (const-range (third x))
                          (cond ((and (funcall (car x) l1 l2) (funcall (car x) l1 h2)
                                      (funcall (car x) h1 l2) (funcall (car x) h1 h2))
                                 t)
                                ((not (or (funcall (car x) l1 l2) (funcall (car x) l1 h2)
                                          (funcall (car x) h1 l2) (funcall (car x) h1 h2)))
                                 nil)
                                (t x)))))
                     ((and (eq (car x) 'if) (= (length x) 4) (member (second x) '(t nil)))
                      (if (second x) (third x) (fourth x)))
                     (t x))))))

  (defun ppu-i386-choices (insn items)
    "ITEMS (the front's: (assume effects guards) ...) with each one-bit field that a write tests and
     the assumption does not give (CMP's L: a 64-bit or a 32-bit compare) given, 0 and 1: an item each,
     its writes of one width (the pair's tiles have no choice of a field's value inside a write), the
     value in the assumption (the proof's) and in a guard (the emitter's test); and
     each bit of a wider field a write tests (BC's BO: decrement CTR, test it, test a CR bit) the same
     way, as a guard of the variant (its assumption is of whole fields)"
    (let ((widths (guest-field-widths 'isa.ppc::ppu insn)))
      (labels ((tested (x acc)
                 (cond ((atom x) acc)
                       ((and (eq (car x) '=) (= (length x) 3) (symbolp (second x))
                             (eql (cdr (assoc (second x) widths)) 1) (integerp (third x)))
                        (adjoin (second x) acc))
                       (t (tested (cdr x) (tested (car x) acc)))))
               (bit-tested (x)
                 ;; a (bit-at F k) of a field F wider than a bit, K a constant
                 (cond ((atom x) nil)
                       ((and (eq (car x) 'bit-at) (symbolp (second x))
                             (let ((w (cdr (assoc (second x) widths)))) (and w (> w 1)))
                             (integerp (simp (third x))))
                        x)
                       (t (or (bit-tested (car x)) (bit-tested (cdr x))))))
               (if-tested (x)
                 ;; the test of a static choice that names a field (MFSPR's SPR), not the pc
                 (cond ((atom x) nil)
                       ((and (eq (car x) 'if) (= (length x) 4) (consp (second x)) (static-p (second x))
                             (not (member 'pc (flatten-leaves (second x)) :test #'core::same-name-p))
                             (intersection (flatten-leaves (second x)) (mapcar #'car widths)))
                        (second x))
                       (t (or (if-tested (car x)) (if-tested (cdr x))))))
               (flatten-leaves (x)
                 (cond ((symbolp x) (list x)) ((atom x) nil)
                       (t (append (flatten-leaves (car x)) (flatten-leaves (cdr x))))))
               (given (effects test v)
                 (mapcar (lambda (e) (cons (car e) (ppu-i386-fold (subst v test (cdr e) :test #'equal))))
                         effects)))
        (loop for item0 in items
              for item = (list* (first item0)
                                (mapcar (lambda (e) (cons (car e) (ppu-i386-fold (cdr e)))) (second item0))
                                (cddr item0))
              append (destructuring-bind (assume effects &optional guards &rest more) item
                       (let* ((f (find-if-not (lambda (f) (assoc f assume)) (tested effects nil)))
                              (b (and (null f) (bit-tested effects)))
                              (q (and (null f) (null b) (if-tested effects))))
                         (cond
                           (f (ppu-i386-choices
                               insn
                               (loop for v in '(0 1)
                                     ;; the assumption is the proof's, the guard the emitter's test
                                     collect (let ((g `(= ,f ,v)) (old guards))
                                               (list* (cons (cons f v) assume) (given effects f v)
                                                      (if (functionp old)
                                                          (lambda () (append (funcall old) (list g)))
                                                          (append old (list g)))
                                                      more)))))
                           (b (ppu-i386-choices
                               insn
                               (loop for v in '(0 1)
                                     collect (let ((g `(= (logand (ash ,(second b) ,(- (simp (third b)))) 1) ,v))
                                                   (old guards))
                                               (list* assume (given effects b v)
                                                      (if (functionp old)
                                                          (lambda () (append (funcall old) (list g)))
                                                          (append old (list g)))
                                                      more)))))
                           (q (ppu-i386-choices
                               insn
                               (loop for v in '(t nil)
                                     collect (let ((g (if v q `(not ,q))) (old guards))
                                               (list* assume (given effects q v)
                                                      (if (functionp old)
                                                          (lambda () (append (funcall old) (list g)))
                                                          (append old (list g)))
                                                      more)))))
                           (t (list item)))))))))

  (defun ppu-i386-search (&optional names)
    "(name variant ...) of each PPU instruction (of NAMES, or all) with a variant the build model's
     tiles cover; the instructions searched in WORKER-COUNT workers at once"
    (let ((host (isel-host :i386)))
      (with-isel-host (host)
        (let* ((all (funcall (host-entry host :tiles)))
               (*tile-source* (lambda () (remove-if (lambda (tl) (getf tl :traps)) all)))
               (*static-p* #'static-p)
               (*pure-fns* (ppu-readers))
               (front (ppu-i386-front))
               (todo (remove-if-not (lambda (i) (or (null names) (member (insn-name i) names)))
                                    (isa-insn-list 'isa.ppc::ppu))))
          (remove-if-not
           #'cdr
           (worker-map (lambda (insn)
                         (let* ((*field-widths* (guest-field-widths 'isa.ppc::ppu insn))
                                (*uwidth-leaf* (ppu-i386-uwidth insn)))
                           (cons (insn-name insn)
                                 (search-variants insn front (normal-cover-strategy *field-widths*)))))
                       todo
                       :what "the ppu -> i386 plan search"
                       :name #'insn-name))))))

  (defun ppu-i386-auto-plans (&optional names)
    "PPU -> i386 auto-pair plans via autopair.lisp/frontwide.lisp with *PPU-I386-ADDR-SLOTS*
     (Step 1 transition toward retiring ppci386.lisp)"
    (guest-plans 'isa.ppc::ppu (isel-host :i386)
                 :names names :slots *ppu-i386-slots*
                 :extra-readers *ppu-extra-readers* :fpr-compat t
                 :addr-slots *ppu-i386-addr-slots*))

  (defvar *ppu-i386-tilings* nil
    "the plans, when a build computed them before (<build>/gen/ppci386pl.lisp, cmake/isplans.cmake:
     the kit's emitters do not search again)")

  (defun ppu-i386-tilings ()
    "PPU-I386-SEARCH's result, from the build's file when there is one; without the instructions the
     setting ppu-i386-skip names (ctil's --set ppu-i386-skip=..., lower case, spaces between: a bisect
     of the recompiled instructions)"
    (let ((ts (or *ppu-i386-tilings* (pair-search "PPU -> i386" #'ppu-i386-search)))
          (skip (%setting-safe "ppu-i386-skip")))
      (if (and skip (> (length skip) 0))
          (remove-if (lambda (e) (search (concatenate 'string " " (string-downcase (symbol-name (car e))) " ")
                                         (concatenate 'string " " skip " ")))
                     ts)
          ts)))

  (defun dump-ppu-i386-tilings ()
    "print the plans as a file that sets *ppu-i386-tilings* (every symbol with its package)"
    (let ((ts (ppu-i386-search)) (*print-pretty* nil))
      (format t ";;;; ppci386pl.lisp - the PPU -> i386 plans of this build (cmake/isplans.cmake). GENERATED.~%")
      (format t "(in-package :isel)~%")
      (let ((*package* (find-package :keyword)))
        (format t "(setq isel::*ppu-i386-tilings* '")
        (prin1 ts)
        (format t ")~%"))))

  ;; ---- the proof --------------------------------------------------------------------

  (defun ppu-i386-halves (insn)
    "((guest leaf) . its value from its halves) for each register field of INSN and each 64-bit slot:
     the proof's view of the guest's state (split.lisp, WIDE-REG-VIEW)"
    (wide-reg-view insn :limb-width 32 :limbs 2 :reg-stride 32
                   :slots *ppu-i386-slots* :addr-slots *ppu-i386-addr-slots*))

  (defun ppu-i386-hi-name (s) (wide-hi-name s 1))

  (defun ppu-i386-proof-slots ()
    (guest-wide-slots *ppu-i386-slots* 32 2 :addr-slots *ppu-i386-addr-slots*))

  (defun ppu-i386-effect-for (target effects)
    "-> (values expr high-p) from EFFECTS for host target TARGET (handling 32-bit slot halves)"
    (or (let ((hit (assoc target effects :test #'equal)))
          (when hit
            (values (cdr hit) (and (member (car target) '(:gpr :gpr-then)) (consp (second target))))))
        (case (car target)
          ((:gpr :gpr-then)
           (let ((hit (find-if (lambda (x)
                                 (and (eq (car (car x)) :gpr)
                                      (equal `(+ 32 ,(second (car x))) (second target))))
                               effects)))
             (when hit (values (cdr hit) t))))
          (:slot
           (let ((s (second target)))
             (or (let ((hit (find-if (lambda (x) (and (eq (car (car x)) :slot) (eq (second (car x)) s)))
                                     effects)))
                   (when hit (values (cdr hit) nil)))
                 (loop for (base . bw) in *ppu-i386-slots*
                       when (and (> bw 32) (not (ppu-i386-addr-slot-p base)) (eq s (ppu-i386-hi-name base)))
                         do (let ((hit (find-if (lambda (x) (and (eq (car (car x)) :slot) (eq (second (car x)) base)))
                                                effects)))
                              (when hit (return (values (cdr hit) t)))))))))))

  (defun prove-ppu-i386-variant (name variant)
    "-> (:proved) or the status of the first write of VARIANT (cost guards writes assume) of PPU
     instruction NAME not proved equal to its half of what the instruction writes (the front's
     expression, in the host's memory model, under the variant's assumptions), the registers and 64-bit
     slots as halves"
    (destructuring-bind (cost guards writes assume) variant
      (declare (ignore cost))
      (let* ((host (isel-host :i386))
             (insn (find-insn 'isa.ppc::ppu name))
             (fields (guest-field-widths 'isa.ppc::ppu insn))
             (*field-widths* fields)
             (*pure-fns* (ppu-readers))
             (slots (ppu-i386-proof-slots))
             (effects (guest-effects 'isa.ppc::ppu insn assume :host host :slots *ppu-i386-slots* :files nil
                                     :extra-readers *ppu-extra-readers* :fpr-compat t))
             ;; the variant's guards too: a bit of a field it was searched for (PPU-I386-CHOICES)
             (pin `(and ,@(mapcar (lambda (a) `(= ,(car a) ,(cdr a))) assume) ,@guards))
             (halves (ppu-i386-halves insn)))
        (if (eq effects :fail)
            (list :unsupported "symexec gives no writes")
            (or (loop for (target . plan) in writes
                      for (e high) = (multiple-value-list (ppu-i386-effect-for target effects))
                      for v = (sublis halves e :test #'equal)
                      for p = (catch 'unprovable (host-plan-expr plan host))
                      for r = (cond
                                ((null e) (list :unsupported (format nil "no write of ~S" target)))
                                ((and (consp p) (eq (car p) :unsupported)) p)
                                ((eq (car target) :store)
                                 (prove-store-same v (funcall (host-entry host :operand) :effect p)
                                                   :fields fields :slots slots :assume pin :isa 'isa.ppc::ppu
                                                   :reg-width 32))
                                (t
                                 (let* ((x (funcall (host-entry host :operand) :i64 p))
                                        (got (if (eq (car target) :gpr-then)
                                                 (subst `(wrap 32 ,v) (list :reg (second (car (find :gpr effects :key #'caar))))
                                                        x :test #'equal)
                                                 x))
                                        (want (if high `(wrap 32 (ash (wrap 64 ,v) -32)) `(wrap 32 ,v)))
                                        (res (prove-same want `(wrap 32 ,got) :fields fields :slots slots :assume pin
                                                         :isa 'isa.ppc::ppu)))
                                   (if (and (eq (car res) :proved)
                                            (not high)
                                            (eq (car target) :slot)
                                            (> (ppu-i386-slot-width (second target)) 32)
                                            (ppu-i386-addr-slot-p (second target)))
                                       (prove-same `(wrap 32 (ash (wrap 64 ,v) -32)) 0
                                                   :fields fields :slots slots :assume pin :isa 'isa.ppc::ppu)
                                       res))))
                      unless (eq (car r) :proved) return (append r (list target)))
                ;; a 64-bit slot written without an upper-limb write (XER): its high word stays
                (loop for (target) in writes
                      when (eq (car target) :slot)
                        do (let* ((s (second target))
                                  (sw (ppu-i386-slot-width s))
                                  (hi (ppu-i386-hi-name s)))
                             (when (and (> sw 32) (not (ppu-i386-addr-slot-p s))
                                        (not (assoc (list :slot hi 32) writes :test #'equal)))
                               (let* ((e (ppu-i386-effect-for target effects))
                                      (r (prove-same `(wrap 32 (ash (wrap 64 ,(sublis halves e :test #'equal)) -32))
                                                     `(wrap 32 (:slot ,hi))
                                                     :fields fields :slots slots :assume pin :isa 'isa.ppc::ppu)))
                                 (unless (eq (car r) :proved) (return (append r (list target :high))))))))
                (list :proved))))))

  (defun prove-ppu-i386 (&optional (tilings (ppu-i386-tilings)))
    "((name status) ...): every variant of TILINGS proved (PROVE-PPU-I386-VARIANT)"
    (with-isel-host ((isel-host :i386))
      (loop for (name . variants) in tilings
            append (loop for v in variants
                         collect (list name (prove-ppu-i386-variant name v))))))

  (defun print-ppu-i386 (&optional names)
    "the cheapest variant of every PPU instruction (of NAMES) the build model's tiles cover, its writes'
     plans, each variant proved; the counts"
    (let* ((ts (if names (ppu-i386-search names) (ppu-i386-tilings))) (*print-pretty* nil)
           (proved 0) (failed 0))
      (format t "ppu -> i386 (~(~A~), cost model ~(~A~)), registers as 32-bit halves~%"
              (isa.i386::i386-model) *cost-cpu*)
      (dolist (x ts)
        (let ((v (second x)))
          (format t "~(~A~) [~D] ~D variants~@[ when~{ ~(~A~)~}~]~%" (first x) (first v) (length (cdr x)) (second v))
          (dolist (w (third v))
            (format t "  ~(~S~):~{ ~(~A~)~}~%" (car w) (plan-ssa (cdr w))))))
      (dolist (r (prove-ppu-i386 ts))
        (if (eq (car (second r)) :proved)
            (incf proved)
            (progn (incf failed) (format t "not proved: ~(~A~) ~S~%" (first r) (second r)))))
      (format t "ppu -> i386: ~D instructions covered, ~D variants proved, ~D not~%" (length ts) proved failed))))

;; the kit makes these ahead (pair.lisp, cmake/kit.cmake)
(define-pair-plans "ppci386" dump-ppu-i386-tilings)
