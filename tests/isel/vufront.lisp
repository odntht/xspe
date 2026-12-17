;;;; vufront.lisp - front-equivalence proofs and sample checks for the VU upper front fix.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Verifies that the optimized VU front (src/isa/vu/micro.lisp, src/isel/permute.lisp) is bit-exact
;;;; equivalent to the old unoptimized semantics:
;;;;   1. PROVE-SAME bitvector/mask/flag/broadcast identities (old vs new):
;;;;      - vu-srcv :bc broadcast vs old 4-way (case bc ...)
;;;;      - vu-lanes dm blend (vlanes-le + vu-dest-merge) vs old 4-lane conditional (and abs/move)
;;;;      - dropping redundant (if (= m 0) 0 ...) under vu-dest-merge / vu-mac-group on VF/ACC, MAC, STATUS
;;;;      - packing f0..f3 (Z, S, U, O) into one vmap 32 + vu-mac-group + vu-set-mac-groups
;;;;   2. Front / static-split / x86vec structural checks:
;;;;      - static-split does NOT lift dest (16-way) or bc (4-way) above the write
;;;;      - vu-fmac uses 2 vmaps (value + packed flags) instead of 5
;;;;      - x86vec / perm-cover handles the bc broadcast leaf, vu-dest-merge, vu-op-flags, and vu-lanes
;;;;   3. Concrete bit-exact boundary & random sample evaluations across all FMAC ops (add, sub, mul,
;;;;      madd, msub with ft/bc/i/q and fd/acc) and vu-lanes ops (max, mini, abs, itof, ftoi, move, mr32)
;;;;      against the local unoptimized reference interpreter.

(in-package :isel)

(defun vuf-check (label ok &optional detail)
  (unless ok
    (error "vufront FAIL (~A)~@[: ~S~]" label detail)))

(defun vuf-prove (label a b &key fields (reg-width 64) assume (isa *prove-isa*))
  (let ((r (prove-same a b :fields fields :reg-width reg-width :assume assume :isa isa)))
    (vuf-check label (eq (car r) :proved) r)
    (format t "proved: ~A~%" label)))

(defun vuf-canon-vu (form &optional (isa-name 'isa.vu::vu-upper))
  (let ((*isa-context* (find-isa isa-name)))
    (canon form)))

;;; ---- 1. PROVE-SAME equivalence proofs (old unoptimized form vs new optimized form) -----------

;; 1a. vu-srcv :bc broadcast vs old 4-way case on bc
(let* ((old-bc (vuf-canon-vu
                '(let ((v (isa.vu::vfv isa.vu::ft)))
                   (if (= isa.vu::bc 0)
                       (vsplat 32 (lane-le 32 v 0))
                       (if (= isa.vu::bc 1)
                           (vsplat 32 (lane-le 32 v 1))
                           (if (= isa.vu::bc 2)
                               (vsplat 32 (lane-le 32 v 2))
                               (vsplat 32 (lane-le 32 v 3))))))))
       (new-bc (vuf-canon-vu (isa.vu::vu-srcv :bc))))
  (vuf-prove "vu-srcv :bc vs 4-way case"
             `(wrap 128 ,old-bc) `(wrap 128 ,new-bc)
             :isa 'isa.vu::vu-upper
             :fields '((isa.vu::ft . 5) (isa.vu::bc . 2))))

;; 1b. vu-lanes dm blend (vlanes-le + vu-dest-merge) vs old 4-lane conditional
(let* ((old-lanes '(wrap 128
                     (logior
                      (ash (if (= (ldb (byte 1 3) isa.vu::dest) 1)
                               (ldb (byte 32 0) (lane-le 32 (:reg v) 0))
                               (lane-le 32 (:reg o) 0))
                           0)
                      (ash (if (= (ldb (byte 1 2) isa.vu::dest) 1)
                               (ldb (byte 32 0) (lane-le 32 (:reg v) 1))
                               (lane-le 32 (:reg o) 1))
                           32)
                      (ash (if (= (ldb (byte 1 1) isa.vu::dest) 1)
                               (ldb (byte 32 0) (lane-le 32 (:reg v) 2))
                               (lane-le 32 (:reg o) 2))
                           64)
                      (ash (if (= (ldb (byte 1 0) isa.vu::dest) 1)
                               (ldb (byte 32 0) (lane-le 32 (:reg v) 3))
                               (lane-le 32 (:reg o) 3))
                           96))))
       (new-lanes `(wrap 128
                     ,(vuf-canon-vu
                       '(let ((nv (vlanes-le 32 4 (l) (lane-le 32 (:reg v) l))))
                          (isa.vu::vu-dest-merge nv (:reg o)))))))
  (vuf-prove "vu-lanes dm blend vs 4-way conditional"
             old-lanes new-lanes
             :fields '((isa.vu::dest . 4))
             :reg-width 128))

;; End-to-end guest-effects equivalence for abs (vu-upper) and move (vu-lower)
(let* ((abs-insn (find-insn 'isa.vu::vu-upper 'isa.vu::abs))
       (abs-eff (guest-effects 'isa.vu::vu-upper abs-insn nil :memory-model #'identity))
       (abs-new (cdr (assoc '(:rf vf isa.vu::ft) abs-eff :test #'equal)))
       (abs-old (vuf-canon-vu
                 '(let ((o (isa.vu::vfv isa.vu::ft)))
                    (wrap 128
                          (logior
                           (ash (if (isa.vu::dest-p 0) (ldb (byte 32 0) (logand (isa.vu::vf isa.vu::fs 0) #x7FFFFFFF)) (lane-le 32 o 0)) 0)
                           (ash (if (isa.vu::dest-p 1) (ldb (byte 32 0) (logand (isa.vu::vf isa.vu::fs 1) #x7FFFFFFF)) (lane-le 32 o 1)) 32)
                           (ash (if (isa.vu::dest-p 2) (ldb (byte 32 0) (logand (isa.vu::vf isa.vu::fs 2) #x7FFFFFFF)) (lane-le 32 o 2)) 64)
                           (ash (if (isa.vu::dest-p 3) (ldb (byte 32 0) (logand (isa.vu::vf isa.vu::fs 3) #x7FFFFFFF)) (lane-le 32 o 3)) 96)))))))
  (vuf-prove "abs guest-effects vs old 4-way vu-lanes"
             `(wrap 128 ,abs-old) `(wrap 128 ,abs-new)
             :isa 'isa.vu::vu-upper
             :fields '((isa.vu::dest . 4) (isa.vu::fs . 5) (isa.vu::ft . 5))
             :assume '(not (= isa.vu::ft 0))))

(let* ((mv-insn (find-insn 'isa.vu::vu-lower 'isa.vu::move))
       (mv-eff (guest-effects 'isa.vu::vu-lower mv-insn nil :memory-model #'identity))
       (mv-new (cdr (assoc '(:rf vf isa.vu::ft) mv-eff :test #'equal)))
       (mv-old (vuf-canon-vu
                '(let ((o (isa.vu::vfv isa.vu::ft)))
                   (wrap 128
                         (logior
                          (ash (if (isa.vu::dest-p 0) (ldb (byte 32 0) (isa.vu::vf isa.vu::fs 0)) (lane-le 32 o 0)) 0)
                          (ash (if (isa.vu::dest-p 1) (ldb (byte 32 0) (isa.vu::vf isa.vu::fs 1)) (lane-le 32 o 1)) 32)
                          (ash (if (isa.vu::dest-p 2) (ldb (byte 32 0) (isa.vu::vf isa.vu::fs 2)) (lane-le 32 o 2)) 64)
                          (ash (if (isa.vu::dest-p 3) (ldb (byte 32 0) (isa.vu::vf isa.vu::fs 3)) (lane-le 32 o 3)) 96)))
                'isa.vu::vu-lower)))
  (vuf-prove "move guest-effects vs old 4-way vu-lanes"
             `(wrap 128 ,mv-old) `(wrap 128 ,mv-new)
             :isa 'isa.vu::vu-lower
             :fields '((isa.vu::dest . 4) (isa.vu::fs . 5) (isa.vu::ft . 5))
             :assume '(not (= isa.vu::ft 0))))

;; 1c. Dropping redundant (if (= m 0) 0 ...) under vu-dest-merge / vu-mac-group on VF/ACC, MAC, STATUS
(flet ((old-mac-group-form (f)
         `(logand isa.vu::dest
                  (logior (ash (lane-le 32 ,f 0) 3)
                          (ash (lane-le 32 ,f 1) 2)
                          (ash (lane-le 32 ,f 2) 1)
                          (lane-le 32 ,f 3))))
       (status-from-groups (g0 g1 g2 g3 st)
         `(let ((f (logior (b2i (/= ,g0 0))
                           (ash (b2i (/= ,g1 0)) 1)
                           (ash (b2i (/= ,g2 0)) 2)
                           (ash (b2i (/= ,g3 0)) 3))))
            (logior (logand (wrap 32 ,st) #xFFFFFFF0) f (ash f 6)))))
  (let* ((dm '(vlanes-le 32 4 (l) (ldb (byte 1 (- 3 l)) isa.vu::dest)))
         (v-old `(vmap 32 (lambda (v m) (if (= m 0) 0 v)) (:reg val) ,dm))
         (v-new '(:reg val))
         (v-arb `(vmap 32 (lambda (v j m) (if (= m 0) j v)) (:reg val) (:reg junk) ,dm))
         (vf-old (vuf-canon-vu `(isa.vu::vu-dest-merge ,v-old (:reg to))))
         (vf-new (vuf-canon-vu `(isa.vu::vu-dest-merge ,v-new (:reg to))))
         (vf-arb (vuf-canon-vu `(isa.vu::vu-dest-merge ,v-arb (:reg to)))))
    (vuf-prove "drop (= m 0) guard on VF/ACC (unguarded == guarded)"
               `(wrap 128 ,vf-old) `(wrap 128 ,vf-new)
               :fields '((isa.vu::dest . 4)) :reg-width 128)
    (vuf-prove "drop (= m 0) guard on VF/ACC (m=0 lane invariance)"
               `(wrap 128 ,vf-old) `(wrap 128 ,vf-arb)
               :fields '((isa.vu::dest . 4)) :reg-width 128))
  (let* ((dm '(vlanes-le 32 4 (l) (ldb (byte 1 (- 3 l)) isa.vu::dest)))
         (zvec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg zbits))))
         (svec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg sbits))))
         (uvec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg ubits))))
         (ovec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg obits))))
         (old-fs (loop for fv in (list zvec svec uvec ovec)
                       collect `(vmap 32 (lambda (x m) (if (= m 0) 0 x)) ,fv ,dm)))
         (arb-fs (loop for fv in (list zvec svec uvec ovec)
                       for jv in '((:reg jz) (:reg js) (:reg ju) (:reg jo))
                       collect `(vmap 32 (lambda (x j m) (if (= m 0) (logand j 1) x)) ,fv ,jv ,dm)))
         (old-gs (mapcar #'old-mac-group-form old-fs))
         (new-gs (mapcar #'old-mac-group-form (list zvec svec uvec ovec)))
         (arb-gs (mapcar #'old-mac-group-form arb-fs))
         (mac-old `(logior ,(first old-gs) (ash ,(second old-gs) 4) (ash ,(third old-gs) 8) (ash ,(fourth old-gs) 12)))
         (mac-new `(logior ,(first new-gs) (ash ,(second new-gs) 4) (ash ,(third new-gs) 8) (ash ,(fourth new-gs) 12)))
         (mac-arb `(logior ,(first arb-gs) (ash ,(second arb-gs) 4) (ash ,(third arb-gs) 8) (ash ,(fourth arb-gs) 12)))
         (st-old (status-from-groups (first old-gs) (second old-gs) (third old-gs) (fourth old-gs) '(:reg st)))
         (st-new (status-from-groups (first new-gs) (second new-gs) (third new-gs) (fourth new-gs) '(:reg st)))
         (st-arb (status-from-groups (first arb-gs) (second arb-gs) (third arb-gs) (fourth arb-gs) '(:reg st))))
    (vuf-prove "drop (= m 0) guard on MAC"
               `(wrap 32 ,mac-old) `(wrap 32 ,mac-new)
               :fields '((isa.vu::dest . 4)) :reg-width 128)
    (vuf-prove "drop (= m 0) guard on MAC (m=0 lane invariance)"
               `(wrap 32 ,mac-old) `(wrap 32 ,mac-arb)
               :fields '((isa.vu::dest . 4)) :reg-width 128)
    (vuf-prove "drop (= m 0) guard on STATUS"
               `(wrap 32 ,st-old) `(wrap 32 ,st-new)
               :fields '((isa.vu::dest . 4)) :reg-width 128)
    (vuf-prove "drop (= m 0) guard on STATUS (m=0 lane invariance)"
               `(wrap 32 ,st-old) `(wrap 32 ,st-arb)
               :fields '((isa.vu::dest . 4)) :reg-width 128))

  ;; 1d. Packing f0..f3 (Z, S, U, O) into ONE vmap 32 + vu-mac-group + vu-set-mac-groups
  (let* ((zvec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg zbits))))
         (svec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg sbits))))
         (uvec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg ubits))))
         (ovec '(vlanes-le 32 4 (l) (ldb (byte 1 l) (:reg obits))))
         (fl `(vmap 32 (lambda (z s u o) (logior (ash z 7) (ash s 15) (ash u 23) (ash o 31)))
                    ,zvec ,svec ,uvec ,ovec))
         (old-gs (mapcar #'old-mac-group-form (list zvec svec uvec ovec)))
         (new-gs (loop for k below 4 collect (vuf-canon-vu `(isa.vu::vu-mac-group ,fl ,k))))
         (mac-old `(logior ,(first old-gs) (ash ,(second old-gs) 4) (ash ,(third old-gs) 8) (ash ,(fourth old-gs) 12)))
         (mac-new `(logior ,(first new-gs) (ash ,(second new-gs) 4) (ash ,(third new-gs) 8) (ash ,(fourth new-gs) 12)))
         (mac-gather `(logand (logior isa.vu::dest (ash isa.vu::dest 4) (ash isa.vu::dest 8) (ash isa.vu::dest 12))
                              (logior ,@(loop for k below 4
                                              append (loop for l below 4
                                                           for pos = (+ (* 4 k) (- 3 l))
                                                           for bit = `(bit-at (lane-le 32 ,fl ,l) ,(+ (* 8 k) 7))
                                                           collect (if (= pos 0) bit `(ash ,bit ,pos)))))))
         (st-old (status-from-groups (first old-gs) (second old-gs) (third old-gs) (fourth old-gs) '(:reg st)))
         (st-new (status-from-groups (first new-gs) (second new-gs) (third new-gs) (fourth new-gs) '(:reg st)))
         (st-gather (status-from-groups `(logand ,mac-gather #x000F) `(logand ,mac-gather #x00F0)
                                        `(logand ,mac-gather #x0F00) `(logand ,mac-gather #xF000) '(:reg st))))
    (loop for k below 4 do
      (vuf-prove (format nil "packed flags group g~D vs old f~D" k k)
                 `(wrap 32 ,(nth k old-gs)) `(wrap 32 ,(nth k new-gs))
                 :fields '((isa.vu::dest . 4)) :reg-width 128))
    (vuf-prove "packed flags MAC vs 4 separate vmaps"
               `(wrap 32 ,mac-old) `(wrap 32 ,mac-new)
               :fields '((isa.vu::dest . 4)) :reg-width 128)
    (vuf-prove "packed flags STATUS vs 4 separate vmaps"
               `(wrap 32 ,st-old) `(wrap 32 ,st-new)
               :fields '((isa.vu::dest . 4)) :reg-width 128)
    (vuf-prove "transposed bitgather MAC vs 4 separate vmaps"
               `(wrap 32 ,mac-old) `(wrap 32 ,mac-gather)
               :fields '((isa.vu::dest . 4)) :reg-width 128)
    (vuf-prove "transposed bitgather STATUS vs 4 separate vmaps"
               `(wrap 32 ,st-old) `(wrap 32 ,st-gather)
               :fields '((isa.vu::dest . 4)) :reg-width 128)))

;;; ---- 2. Front / static-split / x86vec structural checks --------------------------------------

(defun vuf-static-tests (x)
  (let ((out nil) (seen (make-hash-table :test 'eq)))
    (labels ((walk (y)
               (when (and (consp y) (not (member (car y) '(quote lambda))) (not (gethash y seen)))
                 (setf (gethash y seen) t)
                 (when (and (eq (car y) 'if) (= (length y) 4) (static-p (second y)))
                   (push (second y) out))
                 (when (listp (cdr y)) (mapc #'walk (cdr y))))))
      (walk x))
    out))

(defun vuf-count-op (x head)
  (let ((n 0) (seen (make-hash-table :test 'equal)))
    (labels ((walk (y)
               (when (and (consp y) (not (eq (car y) 'quote)) (not (gethash y seen)))
                 (setf (gethash y seen) t)
                 (when (eq (car y) head) (incf n))
                 (when (listp (cdr y)) (mapc #'walk (cdr y))))))
      (walk x))
    n))

(dolist (name '(isa.vu::addbc isa.vu::mulbc isa.vu::maddbc isa.vu::maxbc isa.vu::abs))
  (let* ((insn (find-insn 'isa.vu::vu-upper name))
         (*field-widths* (guest-field-widths 'isa.vu::vu-upper insn))
         (*uwidth-leaf* (guest-uwidth-leaf-for 'isa.vu::vu-upper))
         (*pure-fns* (guest-readers 'isa.vu::vu-upper :extra '(isa.mips::ee-fmax)))
         (*static-p* #'static-p)
         (assume (append (and (assoc 'isa.vu::fd *field-widths*) '((isa.vu::fd . 1)))
                         (and (assoc 'isa.vu::fs *field-widths*) '((isa.vu::fs . 2)))
                         (and (assoc 'isa.vu::ft *field-widths*) '((isa.vu::ft . 3)))))
         (eff (guest-effects 'isa.vu::vu-upper insn assume :extra-readers '(isa.mips::ee-fmax))))
    (vuf-check (format nil "~(~A~) guest-effects" name) (listp eff) eff)
    (dolist (w eff)
      (let* ((kind (if (and (consp (car w)) (eq (caar w) :rf)) :v128 :i64))
             (expr (static-split (simp `(wrap ,(if (eq kind :v128) 128 64) ,(cdr w)))))
             (tests (vuf-static-tests expr)))
        (vuf-check (format nil "~(~A~) ~S: no dest static-split" name (car w))
                   (not (mentions-p tests '(isa.vu::dest))) tests)
        (vuf-check (format nil "~(~A~) ~S: no bc static-split" name (car w))
                   (not (mentions-p tests '(isa.vu::bc))) tests)
        (when (equal (car w) '(:slot mac 32))
          (vuf-check (format nil "~(~A~) MAC: exactly 1 vmap" name)
                     (= (vuf-count-op expr 'vmap) 1)
                     (vuf-count-op expr 'vmap)))
        (when (and (member name '(isa.vu::addbc isa.vu::mulbc isa.vu::maddbc))
                   (consp (car w)) (eq (caar w) :rf))
          (vuf-check (format nil "~(~A~) VF: at most 2 vmaps" name)
                     (<= (vuf-count-op expr 'vmap) 2)
                     (vuf-count-op expr 'vmap)))))))

;; Verify x86vec / perm-cover covers the new leaves and packed flags
(with-isel-host ((isel-host :x86))
  (let* ((mulbc-insn (find-insn 'isa.vu::vu-upper 'isa.vu::mulbc))
         (*field-widths* (guest-field-widths 'isa.vu::vu-upper mulbc-insn))
         (*uwidth-leaf* (guest-uwidth-leaf-for 'isa.vu::vu-upper))
         (*pure-fns* (guest-readers 'isa.vu::vu-upper))
         (*static-p* #'static-p)
         (memo (make-hash-table :test 'equal))
         (bc-leaf (simp '(logior (lane-le 32 (:rf vf isa.vu::ft) isa.vu::bc)
                                 (ash (lane-le 32 (:rf vf isa.vu::ft) isa.vu::bc) 32)
                                 (ash (lane-le 32 (:rf vf isa.vu::ft) isa.vu::bc) 64)
                                 (ash (lane-le 32 (:rf vf isa.vu::ft) isa.vu::bc) 96)))))
    (multiple-value-bind (c p) (cover bc-leaf :v128 nil memo)
      (vuf-check "x86vec covers vu-srcv :bc leaf" (and c p) (list c p))
      (format t "covered bc-leaf: cost=~D op=~S~%" c (and (consp p) (second p))))
    (let* ((fl-expr (simp (vuf-canon-vu `(vmap 32 (lambda (a b) ,(isa.vu::vu-op-flags 'isa.vu::mul 'a 'b nil))
                                                (:rf vf isa.vu::fs)
                                                (:rf vf isa.vu::ft))))))
      (multiple-value-bind (c p) (cover fl-expr :v128 nil memo)
        (vuf-check "x86vec covers packed vu-op-flags vmap" (and c p) (list c p))
        (format t "covered packed flags: cost=~D~%" c)
        (let ((mac-gather (simp `(logior ,@(loop for k below 4
                                                 append (loop for l below 4
                                                              for pos = (+ (* 4 k) (- 3 l))
                                                              for bit = `(bit-at (lane-le 32 ,fl-expr ,l) ,(+ (* 8 k) 7))
                                                              collect (if (= pos 0) bit `(ash ,bit ,pos))))))))
          (multiple-value-bind (cg pg) (cover mac-gather :i64 nil memo)
            (vuf-check "x86vec covers transposed VU MAC bitgather" (and cg pg (< cg (+ c 5000))) (list cg pg))
            (format t "covered vu mac bitgather: cost=~D op=~S~%" cg (and (consp pg) (second pg)))))))
    (let* ((abs-insn (find-insn 'isa.vu::vu-upper 'isa.vu::abs))
           (*field-widths* (guest-field-widths 'isa.vu::vu-upper abs-insn))
           (abs-eff (guest-effects 'isa.vu::vu-upper abs-insn '((isa.vu::fs . 1) (isa.vu::ft . 2))))
           (abs-val (simp `(wrap 128 ,(cdr (first abs-eff))))))
      (multiple-value-bind (c p) (cover abs-val :v128 nil (make-hash-table :test 'equal))
        (vuf-check "x86vec covers abs vu-lanes dm blend" (and c p) (list c p))
        (format t "covered abs vu-lanes: cost=~D~%" c)))))

;;; ---- 3. Concrete bit-exact boundary & random sample checks (float + edge cases) ----------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; Reference copy of the old unoptimized VU helpers (with (if (= m 0) 0 ...), 4 flag maps,
  ;; (case bc ...), and 4-way conditional vu-lanes) to compare bit-exact against isa.vu.
  (defun old-ref-doubles (op a b c m)
    (flet ((g (x) (if (= m 0) 0 x)))
      (ecase op
        (add (values (g (isa.mips::ee-sum-d-form a b)) nil))
        (sub (values (g (isa.mips::ee-diff-d-form a b)) nil))
        (mul (values (g (isa.mips::ee-fmul-d-form a b)) nil))
        ((madd msub)
         (let* ((p (g (isa.mips::ee-fmul-d-form a b)))
                (pv (isa.mips::ee-pack-value-form p nil)))
           (values (g (isa.mips::ee-sum-d-form c (if (eq op 'msub) (fneg :f32 pv) pv))) p))))))

  (defun old-ref-value (op a b c m)
    (let ((d (old-ref-doubles op a b c m)))
      (if (eq op 'mul)
          (isa.mips::ee-pack-value-form d nil)
          (isa.mips::ee-pack-value-form d t))))

  (defun old-ref-flag (op k a b c m)
    (multiple-value-bind (d p) (old-ref-doubles op a b c m)
      (let ((e (bit-field d 52 11)))
        (macrolet ((either (x y) `(or ,x (and p ,y))))
          (b2i (ecase k
                 (0 (or (< e 897) (and p (isa.mips::ee-u-form p))))
                 (1 (= (bit-at d 63) 1))
                 (2 (either (isa.mips::ee-u-form d) (isa.mips::ee-u-form p)))
                 (3 (either (isa.mips::ee-o-form d) (isa.mips::ee-o-form p)))))))))

  (defun old-ref-vfv (u r)
    (if (= r 0) #x3F800000000000000000000000000000 (aref (isa.vu:vu-vf u) r)))

  (defun old-ref-srcv (u src ft bc)
    (flet ((splat (x) (logior x (ash x 32) (ash x 64) (ash x 96))))
      (case src
        (:ft (old-ref-vfv u ft))
        (:i (splat (isa.vu:vu-i u)))
        (:q (splat (isa.vu:vu-q u)))
        (:bc (let ((v (old-ref-vfv u ft)))
               (case bc
                 (0 (splat (lane-le 32 v 0)))
                 (1 (splat (lane-le 32 v 1)))
                 (2 (splat (lane-le 32 v 2)))
                 (t (splat (lane-le 32 v 3)))))))))

  (defun old-ref-dest-merge (dest nv ov)
    (vlanes-le 32 4 (l) (if (= (ldb (byte 1 (- 3 l)) dest) 1) (lane-le 32 nv l) (lane-le 32 ov l))))

  (defun old-ref-fmac (u kind op src dest fd fs ft bc)
    (let* ((fs-v (old-ref-vfv u fs))
           (src-v (old-ref-srcv u src ft bc))
           (acc-v (isa.vu:vu-acc u))
           (to (if (eq kind :acc) acc-v (old-ref-vfv u fd)))
           (dm (vlanes-le 32 4 (l) (ldb (byte 1 (- 3 l)) dest)))
           (v (vmap 32 (lambda (a b c m) (old-ref-value op a b c m)) fs-v src-v acc-v dm))
           (f0 (vmap 32 (lambda (a b c m) (old-ref-flag op 0 a b c m)) fs-v src-v acc-v dm))
           (f1 (vmap 32 (lambda (a b c m) (old-ref-flag op 1 a b c m)) fs-v src-v acc-v dm))
           (f2 (vmap 32 (lambda (a b c m) (old-ref-flag op 2 a b c m)) fs-v src-v acc-v dm))
           (f3 (vmap 32 (lambda (a b c m) (old-ref-flag op 3 a b c m)) fs-v src-v acc-v dm))
           (r (old-ref-dest-merge dest v to)))
      (flet ((grp (f)
               (logand dest (logior (ash (lane-le 32 f 0) 3) (ash (lane-le 32 f 1) 2)
                                    (ash (lane-le 32 f 2) 1) (lane-le 32 f 3)))))
        (let* ((g0 (grp f0)) (g1 (grp f1)) (g2 (grp f2)) (g3 (grp f3))
               (mac (logior g0 (ash g1 4) (ash g2 8) (ash g3 12)))
               (fl (logior (b2i (/= g0 0)) (ash (b2i (/= g1 0)) 1)
                           (ash (b2i (/= g2 0)) 2) (ash (b2i (/= g3 0)) 3)))
               (st (logior (logand (isa.vu:vu-status u) #xFFFFFFF0) fl (ash fl 6))))
          (if (eq kind :acc)
              (setf (isa.vu:vu-acc u) (wrap 128 r))
              (unless (= fd 0) (setf (aref (isa.vu:vu-vf u) fd) (wrap 128 r))))
          (setf (isa.vu:vu-mac u) mac (isa.vu:vu-status u) st)))))

  (defun old-ref-lanes (u dest to lane-fn)
    (let ((o (old-ref-vfv u to)))
      (unless (= to 0)
        (setf (aref (isa.vu:vu-vf u) to)
              (logior (ash (if (= (ldb (byte 1 3) dest) 1) (ldb (byte 32 0) (funcall lane-fn 0)) (lane-le 32 o 0)) 0)
                      (ash (if (= (ldb (byte 1 2) dest) 1) (ldb (byte 32 0) (funcall lane-fn 1)) (lane-le 32 o 1)) 32)
                      (ash (if (= (ldb (byte 1 1) dest) 1) (ldb (byte 32 0) (funcall lane-fn 2)) (lane-le 32 o 2)) 64)
                      (ash (if (= (ldb (byte 1 0) dest) 1) (ldb (byte 32 0) (funcall lane-fn 3)) (lane-le 32 o 3)) 96))))))))

(defun vuf-uw (dest ft fs fd op)
  (logior (ash dest 21) (ash ft 16) (ash fs 11) (ash fd 6) op))

(defun vuf-lw-t3 (dest ft fs sub fn)
  (logior (ash #x40 25) (ash dest 21) (ash ft 16) (ash fs 11) (ash sub 6) fn))

(defparameter *vuf-boundary-f32*
  (vector #x00000000 #x80000000 #x00000001 #x80400000 #x00800000 #x80800000
          #x3F800000 #xBF800000 #x40000000 #xC0000000 #x3F000000 #xBF000000
          #x7F7FFFFF #xFF7FFFFF #x7F800000 #xFF800000 #x7FC00000 #x7E800000
          #x42000000 #x0080008B #x008000EA #x80C1AA65 #x01200000 #x4B000000))

(let ((seed #x5A17C0DE)
      (u-new (isa.vu:make-vu :id 0))
      (u-old (isa.vu:make-vu :id 0))
      (fmac-cases
        '((:fd add :bc #x00) (:fd sub :bc #x04) (:fd madd :bc #x08) (:fd msub :bc #x0C) (:fd mul :bc #x18)
          (:fd mul :q #x1C) (:fd mul :i #x1E) (:fd add :q #x20) (:fd madd :q #x21)
          (:fd add :i #x22) (:fd madd :i #x23) (:fd sub :q #x24) (:fd msub :q #x25)
          (:fd sub :i #x26) (:fd msub :i #x27) (:fd add :ft #x28) (:fd madd :ft #x29)
          (:fd mul :ft #x2A) (:fd sub :ft #x2C) (:fd msub :ft #x2D)
          (:acc add :bc #x3C 0) (:acc sub :bc #x3C 1) (:acc madd :bc #x3C 2) (:acc msub :bc #x3C 3)
          (:acc mul :bc #x3C 6)
          (:acc mul :q #x3C 7) (:acc mul :i #x3E 7)
          (:acc add :q #x3C 8) (:acc madd :q #x3D 8) (:acc add :i #x3E 8) (:acc madd :i #x3F 8)
          (:acc sub :q #x3C 9) (:acc msub :q #x3D 9) (:acc sub :i #x3E 9) (:acc msub :i #x3F 9)
          (:acc add :ft #x3C 10) (:acc madd :ft #x3D 10) (:acc mul :ft #x3E 10)
          (:acc sub :ft #x3C 11) (:acc msub :ft #x3D 11)))
      (checked 0))
  (labels ((next-rnd ()
             (setq seed (logand (+ (* seed 1664525) 1013904223) #xFFFFFFFF))
             seed)
           (pick-f32 (idx)
             (if (< idx (length *vuf-boundary-f32*))
                 (aref *vuf-boundary-f32* idx)
                 (next-rnd)))
           (make-vec (base)
             (logior (pick-f32 base)
                     (ash (pick-f32 (1+ base)) 32)
                     (ash (pick-f32 (+ base 2)) 64)
                     (ash (pick-f32 (+ base 3)) 96)))
           (sync-state (sample-idx)
             (isa.vu:vu-reset u-new)
             (isa.vu:vu-reset u-old)
             (dotimes (r 32)
               (let ((v (make-vec (+ sample-idx r))))
                 (setf (aref (isa.vu:vu-vf u-new) r) v
                       (aref (isa.vu:vu-vf u-old) r) v)))
             (let ((acc (make-vec (+ sample-idx 5)))
                   (q (pick-f32 (+ sample-idx 2)))
                   (i (pick-f32 (+ sample-idx 7)))
                   (mac (logand (next-rnd) #xFFFF))
                   (st (logand (next-rnd) #xFFF)))
               (setf (isa.vu:vu-acc u-new) acc (isa.vu:vu-acc u-old) acc
                     (isa.vu:vu-q u-new) q (isa.vu:vu-q u-old) q
                     (isa.vu:vu-i u-new) i (isa.vu:vu-i u-old) i
                     (isa.vu:vu-mac u-new) mac (isa.vu:vu-mac u-old) mac
                     (isa.vu:vu-status u-new) st (isa.vu:vu-status u-old) st)))
           (assert-eq (label)
             (vuf-check (format nil "~A vf" label) (equalp (isa.vu:vu-vf u-new) (isa.vu:vu-vf u-old)))
             (vuf-check (format nil "~A acc" label) (= (isa.vu:vu-acc u-new) (isa.vu:vu-acc u-old)))
             (vuf-check (format nil "~A mac" label) (= (isa.vu:vu-mac u-new) (isa.vu:vu-mac u-old)))
             (vuf-check (format nil "~A status" label) (= (isa.vu:vu-status u-new) (isa.vu:vu-status u-old)))
             (incf checked)))
    ;; FMAC cases: all 16 dest masks, all 4 bc lanes, boundary + random patterns, vf0 dest/src
    (loop for s from 0 below 48 do
      (dolist (spec fmac-cases)
        (destructuring-bind (kind op src base &optional fixed-fd) spec
          (let* ((dest (mod (+ s base) 16))
                 (bc (if (eq src :bc) (mod s 4) 0))
                 (fs (if (= (mod s 17) 0) 0 (1+ (mod s 5))))
                 (ft (if (= (mod s 19) 0) 0 (1+ (mod (+ s 2) 5))))
                 (fd (or fixed-fd (if (= (mod s 23) 0) 0 (1+ (mod (+ s 3) 5)))))
                 (word (vuf-uw dest ft fs fd (+ base bc))))
            (sync-state s)
            (isa.vu::vu-upper-run u-new (isa.vu:vu-decode-upper word) word)
            (old-ref-fmac u-old kind op src dest (if (eq kind :acc) 0 fd) fs ft bc)
            (assert-eq (format nil "~(~A~)~(~A~) s=~D dest=~D bc=~D" op src s dest bc))))))
    ;; vu-lanes upper + lower ops: maxbc, minibc, maxi, minii, max, mini, abs, itof, ftoi, move, mr32
    (dotimes (dest 16)
      (dotimes (bc 4)
        (let ((fs (1+ (mod (+ dest bc) 4)))
              (ft (1+ (mod (+ dest bc 1) 4)))
              (fd (if (and (= dest 0) (= bc 0)) 0 (1+ (mod (+ dest bc 2) 4)))))
          (dolist (pair (list (list "maxbc" (vuf-uw dest ft fs fd (+ #x10 bc))
                                    (lambda (u) (old-ref-lanes u dest fd
                                                  (lambda (l) (isa.mips::ee-fmax (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (lane-le 32 (old-ref-vfv u ft) bc))))))
                              (list "minibc" (vuf-uw dest ft fs fd (+ #x14 bc))
                                    (lambda (u) (old-ref-lanes u dest fd
                                                  (lambda (l) (isa.mips::ee-fmin (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (lane-le 32 (old-ref-vfv u ft) bc))))))
                              (list "maxi" (vuf-uw dest ft fs fd #x1D)
                                    (lambda (u) (old-ref-lanes u dest fd
                                                  (lambda (l) (isa.mips::ee-fmax (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (isa.vu:vu-i u))))))
                              (list "minii" (vuf-uw dest ft fs fd #x1F)
                                    (lambda (u) (old-ref-lanes u dest fd
                                                  (lambda (l) (isa.mips::ee-fmin (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (isa.vu:vu-i u))))))
                              (list "max" (vuf-uw dest ft fs fd #x2B)
                                    (lambda (u) (old-ref-lanes u dest fd
                                                  (lambda (l) (isa.mips::ee-fmax (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (lane-le 32 (old-ref-vfv u ft) l))))))
                              (list "mini" (vuf-uw dest ft fs fd #x2F)
                                    (lambda (u) (old-ref-lanes u dest fd
                                                  (lambda (l) (isa.mips::ee-fmin (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (lane-le 32 (old-ref-vfv u ft) l))))))
                              (list "abs" (vuf-uw dest ft fs 7 #x3D)
                                    (lambda (u) (old-ref-lanes u dest ft
                                                  (lambda (l) (logand (lane-le 32 (old-ref-vfv u fs) l) #x7FFFFFFF)))))
                              (list "itof" (vuf-uw dest ft fs 4 (+ #x3C bc))
                                    (lambda (u) (old-ref-lanes u dest ft
                                                  (lambda (l) (isa.mips::ee-itof (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (case bc (0 0) (1 4) (2 12) (t 15)))))))
                              (list "ftoi" (vuf-uw dest ft fs 5 (+ #x3C bc))
                                    (lambda (u) (old-ref-lanes u dest ft
                                                  (lambda (l) (isa.mips::ee-ftoi (lane-le 32 (old-ref-vfv u fs) l)
                                                                                 (case bc (0 0) (1 4) (2 12) (t 15)))))))))
            (destructuring-bind (lbl word ref-fn) pair
              (sync-state (+ dest (* 16 bc)))
              (isa.vu::vu-upper-run u-new (isa.vu:vu-decode-upper word) word)
              (funcall ref-fn u-old)
              (assert-eq (format nil "~A dest=~D bc=~D" lbl dest bc))))
          (dolist (pair (list (list "move" (vuf-lw-t3 dest ft fs 12 #x3C)
                                    (lambda (u) (old-ref-lanes u dest ft
                                                  (lambda (l) (lane-le 32 (old-ref-vfv u fs) l)))))
                              (list "mr32" (vuf-lw-t3 dest ft fs 12 #x3D)
                                    (lambda (u) (old-ref-lanes u dest ft
                                                  (lambda (l) (lane-le 32 (old-ref-vfv u fs) (logand (+ l 1) 3))))))))
            (destructuring-bind (lbl word ref-fn) pair
              (sync-state (+ 100 dest (* 16 bc)))
              (isa.vu::vu-lower-run u-new (isa.vu:vu-decode-lower word) word)
              (funcall ref-fn u-old)
              (assert-eq (format nil "~A dest=~D bc=~D" lbl dest bc)))))))
    (format t "PASS: vufront (~D sample checks)~%" checked)))
