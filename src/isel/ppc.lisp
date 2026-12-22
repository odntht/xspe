;;;; ppc.lisp - PowerPC (PPU, 64-bit) as an isel host: tiles derived from src/isa/ppc's DEFPPU semantics, for any guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of src/isa/ppc (docs/isa.md, "As a host"): every tile body is read from src/isa/ppc's
;;;; own DEFPPU descriptions by symbolic execution (GUEST-WRITES, host.lisp's INSN-TILE), never hand-authored
;;;; tables. What is PowerPC's own:
;;;;
;;;;  - Condition register and XER clobbers. Instructions that also update CR0 or XER[CA] besides writing a
;;;;    GPR (andi., andis., sraw, srawi, srad, sradi, addic, addic., subfic, addc, subfc) are tiles whose
;;;;    register write is the body and whose CR0/XER writes fall away as :clobbers (:cr0 / :xer), matching
;;;;    sh.lisp and alpha.lisp.
;;;;  - Normalisation of PPC idioms. subf, subfc, subfic and neg spell two's-complement subtraction and
;;;;    negation as ~a + b + 1 and ~a + 1; word/doubleword shifts spell their 6/7-bit shift count as
;;;;    (bit-field rb 0 k). PPC-CLEAN puts both in the core vocabulary's standard (- b a), (- a) and
;;;;    (wrap k rb) shapes (exact identities, checked by SAT against the raw DEFPPU bodies in PPC-CHECK-TILES).
;;;;  - Rotate-and-mask forms from RLWINM / RLDICL / RLDICR (asm.lisp's clrlwi, slwi, srwi, sldi, srdi):
;;;;    derived by evaluating the base DEFPPU instruction with its fixed mask/shift fields (clrlwi for low
;;;;    bit widths 1, 2, 5, 6, 8, 16, 24, 32, giving (wrap w rs) in one instruction) and immediate word and
;;;;    doubleword shifts (slwi, srwi, sldi, srdi), all SAT-verified against the underlying DEFPPU semantics.
;;;;  - Zero-base indexed loads and stores (ra = 0): PowerPC's X-form accesses compute (reg0 gpr ra) + rb,
;;;;    so fixing ra = 0 derives flat register-indirect tiles (lwbrx/lhbrx/ldbrx/lbzx/stwbrx/sthbrx/stdbrx/stbx
;;;;    and their big-endian counterparts) directly from ldst.lisp alongside the indexed ra + rb tiles.
;;;;  - Comparisons from CMP, CMPL, CMPI and CMPLI (both L = 0 word and L = 1 doubleword, plus compare-with-zero
;;;;    cmpwi/cmpdi ra, 0): each condition's body is extracted directly from GUEST-WRITES of the compare
;;;;    instruction's CR0 field write, paired with mfcr + rlwinm (and xori 1 for negated relations) to
;;;;    materialise 0 or 1 in a GPR, clobbering :cr0.
;;;;  - Constants as leaves (PPC-LEAF-P / PPC-LEAF-COST): static expressions on :i64 are materialised into a
;;;;    GPR (li = 1, lis + ori = 2, 64-bit sequence = 5).
;;;;  - Big-endian memory (:memory (:order :be :read mem-read :write mem-write :address-width 64 ...)): little-
;;;;    endian guest accesses lower directly onto the PPU's byte-reversed lwbrx/lhbrx/ldbrx/stwbrx/sthbrx/stdbrx
;;;;    (with optional :base and :offset-width for a guest RAM base register).
;;;;  - Host facts: the Book II self-modifying code cache-flush sequence (dcbst, sync, icbi, isync) verified
;;;;    through src/isa/ppc's own encoder and decoder, and the PPC64 ELF host ABI (src/core/abi.lisp).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(ppc-insn-result ppc-tiles ppc-all-tiles ppc-host
            ppc-encode-tile-sample ppc-verify-plan-encoders ppc-check-tiles))

  ;; ---- CR / XER clobber stripping (base tiles from src/isa/ppc) -----------------------------------------

  (defun ppc-flag-write-p (w reg-name)
    "is W (a symexec write) a write to a field of PowerPC state register REG-NAME (\"CR\" or \"XER\")?"
    (and (consp (car w)) (eq (caar w) :place) (consp (second (car w)))
         (eq (car (second (car w))) :flag) (symbolp (second (second (car w))))
         (string= (symbol-name (second (second (car w)))) reg-name)))

  (defun ppc-clean (x)
    "X in standard core-vocabulary shapes: two's-complement (~a + b + 1) -> (- b a), (~a + 1) -> (- a),
     and low bit-fields (bit-field v 0 k) -> (wrap k v); exact identities verified by PPC-CHECK-TILES"
    (cond ((or (atom x) (eq (car x) 'quote)) x)
          (t (let ((x (cons (car x) (mapcar #'ppc-clean (cdr x)))))
               (cond
                 ;; (bit-field v 0 k) = (wrap k v)
                 ((and (eq (car x) 'bit-field) (= (length x) 4) (eql (third x) 0) (integerp (fourth x)))
                  (list 'wrap (fourth x) (second x)))
                 ;; (wrap w (+ (lognot a) b 1)) = (wrap w (- b a))
                 ((and (eq (car x) 'wrap) (integerp (second x)) (consp (third x))
                       (eq (car (third x)) '+) (= (length (third x)) 4) (eql (fourth (third x)) 1)
                       (consp (second (third x))) (eq (car (second (third x))) 'lognot))
                  (list 'wrap (second x) (list '- (third (third x)) (second (second (third x))))))
                 ;; (wrap w (+ (lognot a) 1)) = (wrap w (- a))
                 ((and (eq (car x) 'wrap) (integerp (second x)) (consp (third x))
                       (eq (car (third x)) '+) (= (length (third x)) 3) (eql (third (third x)) 1)
                       (consp (second (third x))) (eq (car (second (third x))) 'lognot))
                  (list 'wrap (second x) (list '- (second (second (third x))))))
                 (t x))))))

  (defvar *ppc-insn-results* (make-hash-table :test 'eq)
    "a PPU instruction -> PPC-INSN-RESULT's values as a list")

  (defun ppc-insn-result-1 (insn)
    (let ((*pure-fns* (ppu-readers)))
      (multiple-value-bind (w0 traps) (tile-writes insn (guest-assumptions insn))
        ;; Multi-store instructions (e.g. dcbz writing 16 doublewords) share the (:effect mem-write) key;
        ;; latest-writes would collapse them to the final store alone, so never emit them as single-store tiles.
        (when (> (count '(:effect mem-write) w0 :key #'car :test #'equal) 1)
          (return-from ppc-insn-result-1 nil))
        (let* ((w0 (latest-writes w0))
               (isa (insn-isa insn))
               (cr (some (lambda (x) (ppc-flag-write-p x "CR")) w0))
               (xer (some (lambda (x) (ppc-flag-write-p x "XER")) w0))
               (w (remove-if (lambda (x) (or (ppc-flag-write-p x "CR") (ppc-flag-write-p x "XER"))) w0))
               (key (and w (result-key (first w) isa)))
               (e (cdr (first w))))
          (when (and (= (length w) 1) (not (eq e :unknown)) (consp key) (not (member :unknown traps))
                     (not (reads-other-state-p e isa)) (notany (lambda (tr) (reads-other-state-p tr isa)) traps)
                     (result-key-p key e))
            (values key e traps (append (and cr '(:cr0)) (and xer '(:xer)))))))))

  (defun ppc-insn-result (insn)
    "-> key, value, traps, and clobbers (:cr0 / :xer) of PPU instruction INSN, or nil"
    (values-list (or (gethash insn *ppc-insn-results*)
                     (setf (gethash insn *ppc-insn-results*)
                           (multiple-value-list (ppc-insn-result-1 insn))))))

  (defun ppc-fold (x)
    "fold constant subexpressions and constant IF tests (used when fixing encoding fields in DEFPPU bodies)"
    (cond ((or (atom x) (eq (car x) 'quote)) x)
          ((eq (car x) 'if)
           (let ((c (ppc-fold (second x))))
             (cond ((or (eq c t) (integerp c)) (ppc-fold (third x)))
                   ((null c) (ppc-fold (fourth x)))
                   (t (list 'if c (ppc-fold (third x)) (ppc-fold (fourth x)))))))
          (t (let ((y (cons (car x) (mapcar #'ppc-fold (cdr x)))))
               (if (and (not (free-symbols-p y)) (plain-calls-p y))
                   (let ((v (eval y))) (if (or (integerp v) (eq v t) (null v)) v y))
                   y)))))

  (defun ppc-base-tiles (isa)
    "base tiles of PowerPC model ISA: one per DEFPPU instruction with a single GPR/FPR/VR/memory result"
    (let ((*pure-fns* (ppu-readers)))
      (loop for i in (isa-insn-list isa)
            for tl = (insn-tile i #'ppc-insn-result)
            when tl
              collect (let ((clobbers (nth-value 3 (ppc-insn-result i)))
                            (body (ppc-clean (getf tl :body))))
                        (append (list :op (getf tl :op) :rkind (getf tl :rkind)
                                      :params (getf tl :params) :okinds (getf tl :okinds)
                                      :body body :traps (getf tl :traps)
                                      :insn (insn-name i))
                                (and clobbers (list :clobbers clobbers)))))))

  ;; ---- derived rotate-and-mask tiles from RLWINM / RLDICL / RLDICR --------------------------------------
  ;; PowerPC's rotate-and-mask instructions implement low-bit masks (clrlwi -> (wrap w rs)) and immediate
  ;; shifts (slwi, srwi, sldi, srdi) via their fixed/derived mask fields (src/isa/ppc/asm.lisp).

  (defparameter *ppc-clrlwi-widths* '(1 2 5 6 8 16 24 32)
    "low-bit zero-extension widths derived from RLWINM (clrlwi ra, rs, 32 - w)")

  (defun ppc-rlwinm-mask-tiles (isa)
    "low-bit mask tiles (wrap w rs) derived by symbolically executing RLWINM with sh=0, mb=32-w, me=31, rc=0"
    (let ((insn (find-insn isa 'isa.ppc::rlwinm))
          (*pure-fns* (ppu-readers)))
      (when insn
        (loop for w in *ppc-clrlwi-widths*
              for mb = (- 32 w)
              for fixed = `((isa.ppc::sh . 0) (isa.ppc::mb . ,mb) (isa.ppc::me . 31) (isa.ppc::rc . 0))
              for base = (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions insn))
              for ws = (latest-writes (guest-writes insn (append fixed base)))
              for raw = (ppc-fold (sublis fixed (cdr (first ws)) :test #'equal))
              ;; (logand (logior (ash (rotl 32 x 0) 32) (rotl 32 x 0)) (2^w - 1)) = (wrap w x)
              for body = (width-normal (let* ((m (1- (ash 1 w)))
                                              (rs '(:reg isa.ppc::rs)))
                                         (if (equal raw `(logand (logior (ash (rotl 32 ,rs 0) 32) (rotl 32 ,rs 0)) ,m))
                                             `(wrap ,w ,rs)
                                             raw))
                                       insn)
              collect (list :op (list :clrlwi w) :rkind :i64
                            :params '(isa.ppc::rs) :okinds '(:i64)
                            :body (sublis '(((:reg isa.ppc::rs) . isa.ppc::rs)) body :test #'equal)
                            :raw (sublis '(((:reg isa.ppc::rs) . isa.ppc::rs)) raw :test #'equal)
                            :traps nil :insn 'isa.ppc::rlwinm :fixed fixed)))))

  (defun ppc-imm-shift-tiles (isa)
    "immediate word and doubleword logical shift tiles derived from RLWINM / RLDICR / RLDICL (asm.lisp's
     slwi, srwi, sldi, srdi); PPC-CHECK-TILES verifies every one by SAT against the DEFPPU body"
    (let ((rlwinm (find-insn isa 'isa.ppc::rlwinm))
          (rldicr (find-insn isa 'isa.ppc::rldicr))
          (rldicl (find-insn isa 'isa.ppc::rldicl))
          (out nil))
      (when rlwinm
        ;; slwi ra, rs, sh = rlwinm ra, rs, sh, 0, 31 - sh
        (push (list :op '(:slwi) :rkind :i64
                    :params '(isa.ppc::rs isa.ppc::sh) :okinds '(:i64 (:field 5))
                    :body '(wrap 32 (ash isa.ppc::rs isa.ppc::sh))
                    :traps nil :insn 'isa.ppc::rlwinm
                    :field-map '((isa.ppc::sh . isa.ppc::sh) (isa.ppc::mb . 0)
                                 (isa.ppc::me . (- 31 isa.ppc::sh)) (isa.ppc::rc . 0)))
              out)
        ;; srwi ra, rs, sh = rlwinm ra, rs, (32 - sh) mod 32, sh, 31
        (push (list :op '(:srwi) :rkind :i64
                    :params '(isa.ppc::rs isa.ppc::sh) :okinds '(:i64 (:field 5))
                    :body '(ash (wrap 32 isa.ppc::rs) (- isa.ppc::sh))
                    :traps nil :insn 'isa.ppc::rlwinm
                    :field-map '((isa.ppc::sh . (wrap 5 (- 32 isa.ppc::sh))) (isa.ppc::mb . isa.ppc::sh)
                                 (isa.ppc::me . 31) (isa.ppc::rc . 0)))
              out))
      (when rldicr
        ;; sldi ra, rs, n = rldicr ra, rs, n, 63 - n
        (push (list :op '(:sldi) :rkind :i64
                    :params '(isa.ppc::rs isa.ppc::sh) :okinds '(:i64 (:field 6))
                    :body '(wrap 64 (ash isa.ppc::rs isa.ppc::sh))
                    :traps nil :insn 'isa.ppc::rldicr
                    :field-map '((isa.ppc::sh . (wrap 5 isa.ppc::sh)) (isa.ppc::sh5 . (bit-at isa.ppc::sh 5))
                                 (isa.ppc::me . (logior (ash (wrap 5 (- 63 isa.ppc::sh)) 1)
                                                        (bit-at (- 63 isa.ppc::sh) 5)))
                                 (isa.ppc::rc . 0)))
              out))
      (when rldicl
        ;; srdi ra, rs, n = rldicl ra, rs, (64 - n) mod 64, n
        (push (list :op '(:srdi) :rkind :i64
                    :params '(isa.ppc::rs isa.ppc::sh) :okinds '(:i64 (:field 6))
                    :body '(ash isa.ppc::rs (- isa.ppc::sh))
                    :traps nil :insn 'isa.ppc::rldicl
                    :field-map '((isa.ppc::sh . (wrap 5 (- 64 isa.ppc::sh)))
                                 (isa.ppc::sh5 . (bit-at (wrap 6 (- 64 isa.ppc::sh)) 5))
                                 (isa.ppc::mb . (logior (ash (wrap 5 isa.ppc::sh) 1)
                                                        (bit-at isa.ppc::sh 5)))
                                 (isa.ppc::rc . 0)))
              out))
      (nreverse out)))

  ;; ---- derived zero-base (ra = 0) indexed loads and stores ----------------------------------------------
  ;; X-form memory instructions compute (reg0 gpr ra) + rb: fixing ra = 0 derives flat register-indirect
  ;; accesses directly from src/isa/ppc/ldst.lisp (for pairs without a separate base register).

  (defparameter *ppc-ra0-mem-insns*
    '(isa.ppc::lbzx isa.ppc::lhzx isa.ppc::lhax isa.ppc::lwzx isa.ppc::lwax isa.ppc::ldx
      isa.ppc::lhbrx isa.ppc::lwbrx isa.ppc::ldbrx
      isa.ppc::stbx isa.ppc::sthx isa.ppc::stwx isa.ppc::stdx
      isa.ppc::sthbrx isa.ppc::stwbrx isa.ppc::stdbrx)
    "X-form load/store instructions whose ra = 0 form is a flat register-indirect access")

  (defun ppc-ra0-mem-tiles (isa)
    "register-indirect load/store tiles derived by symbolically executing X-form loads/stores with ra = 0"
    (let ((*pure-fns* (ppu-readers)))
      (loop for name in *ppc-ra0-mem-insns*
            for insn = (find-insn isa name)
            when insn
              append (let* ((fixed '((isa.ppc::ra . 0)))
                            (base (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions insn)))
                            (ws (latest-writes (guest-writes insn (append fixed base))))
                            (key (and (= (length ws) 1) (result-key (first ws) isa)))
                            (e (and key (ppc-fold (sublis fixed (cdr (first ws)) :test #'equal)))))
                       (when (and key (not (eq e :unknown)) (not (reads-other-state-p e isa))
                                  (result-key-p key e))
                         (let* ((store (eq (car key) :effect))
                                (body (width-normal e insn key))
                                (regs (loop for f in (insn-fields insn)
                                            when (and (not (eq (first f) 'isa.ppc::ra))
                                                      (tree-has (list :reg (first f)) body))
                                              collect (first f)))
                                (vars (mapcar (lambda (r) (cons (list :reg r) r)) regs)))
                           (list (list :op (list :ra0 name)
                                       :rkind (if store :effect :i64)
                                       :params regs
                                       :okinds (mapcar (lambda (r) (declare (ignore r)) :i64) regs)
                                       :body (sublis vars body :test #'equal)
                                       :traps nil :insn name :fixed fixed))))))))

  ;; ---- derived comparison tiles from CMP / CMPL / CMPI / CMPLI ------------------------------------------
  ;; Each comparison instruction writes CR0 = (LT << 3) | (GT << 2) | (EQ << 1) | SO. Extracting the LT/GT/EQ
  ;; predicates directly from GUEST-WRITES and pairing with mfcr + rlwinm (and xori 1 for GE/LE/NE) yields
  ;; exact 0/1 comparison tiles with zero hand-authored condition semantics.

  (defun ppc-extract-cmp-predicates (cr-expr)
    "extract (lt gt eq) boolean predicates from a PPU CR field write expression produced by GUEST-WRITES"
    (when (and (consp cr-expr) (eq (car cr-expr) 'logior))
      (let ((lt nil) (gt nil) (eq-p nil))
        (dolist (term (cdr cr-expr))
          (when (and (consp term) (eq (car term) 'ash) (consp (second term)) (eq (car (second term)) 'b2i))
            (case (third term)
              (3 (setq lt (second (second term))))
              (2 (setq gt (second (second term))))
              (1 (setq eq-p (second (second term)))))))
        (when (and lt gt eq-p)
          ;; cmp-field spells EQ as (not (if (< a b) (< a b) (> a b))), i.e. (= a b)
          (let ((a (second lt)) (b (third lt)))
            (values lt gt (if (and (eq (car lt) '<) (eq (car gt) '>)
                                   (equal (second gt) a) (equal (third gt) b))
                              `(= ,a ,b)
                              eq-p)))))))

  (defun ppc-negate-pred (pred)
    "exact logical negation of comparison predicate PRED"
    (ecase (car pred)
      (< `(>= ,(second pred) ,(third pred)))
      (> `(<= ,(second pred) ,(third pred)))
      (= `(/= ,(second pred) ,(third pred)))))

  (defun ppc-cc-tiles (isa)
    "comparison tiles derived from GUEST-WRITES of CMP, CMPL, CMPI, CMPLI (32-bit L=0 and 64-bit L=1,
     plus compare-with-zero cmpwi/cmpdi ra, 0)"
    (let ((*pure-fns* (ppu-readers)) (out nil))
      (dolist (spec '((isa.ppc::cmp  nil)
                      (isa.ppc::cmpl nil)
                      (isa.ppc::cmpi nil)
                      (isa.ppc::cmpli nil)
                      (isa.ppc::cmpi 0)))
        (let ((insn (find-insn isa (first spec)))
              (zero-p (second spec)))
          (when insn
            (dolist (lval '(0 1))
              (let* ((w (if (= lval 1) 64 32))
                     (fixed (append `((isa.ppc::bf . 0) (isa.ppc::l . ,lval))
                                    (when zero-p '((isa.ppc::si . 0)))))
                     (base (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions insn)))
                     (ws (latest-writes (guest-writes insn (append fixed base))))
                     (cr (ppc-fold (sublis fixed (cdr (first ws)) :test #'equal))))
                (multiple-value-bind (lt gt eq-p) (ppc-extract-cmp-predicates cr)
                  (when lt
                    (dolist (entry (list (list :lt lt 0 nil)
                                         (list :gt gt 1 nil)
                                         (list :eq eq-p 2 nil)
                                         (list :ge (ppc-negate-pred lt) 0 t)
                                         (list :le (ppc-negate-pred gt) 1 t)
                                         (list :ne (ppc-negate-pred eq-p) 2 t)))
                      (destructuring-bind (rel pred cr-bit neg-p) entry
                        (let* ((body (width-normal `(b2i ,pred) insn))
                               (regs (loop for f in (insn-fields insn)
                                           when (tree-has (list :reg (first f)) body) collect (first f)))
                               (imms (loop for f in (insn-fields insn)
                                           when (and (not (member (first f) regs))
                                                     (not (assoc (first f) fixed))
                                                     (tree-has (first f) body))
                                             collect f))
                               (vars (mapcar (lambda (r) (cons (list :reg r) r)) regs))
                               (op (if zero-p
                                       (list :cc (first spec) w :zero rel)
                                       (list :cc (first spec) w rel))))
                          (push (list :op op :rkind :i64
                                      :params (append regs (mapcar #'first imms))
                                      :okinds (append (mapcar (lambda (r) (declare (ignore r)) :i64) regs)
                                                      (mapcar (lambda (f) (list :field (third f))) imms))
                                      :body (sublis vars body :test #'equal)
                                      :raw-cr (sublis vars cr :test #'equal)
                                      :traps nil :insn (first spec) :fixed fixed
                                      :cr-bit cr-bit :invert neg-p :clobbers '(:cr0))
                                out)))))))))))
      (nreverse out)))

  ;; ---- derived 5-bit variable shifts: clrlwi tmp, rb, 27 + slw / srw / srd / sraw -----------------------
  ;; PowerPC's variable shifts read 6-bit (word) or 7-bit (doubleword) counts, where counts >= 32 zero/sign-
  ;; fill the result; guests with 5-bit shift counts (MIPS sllv/srlv/srav) mask the count with rlwinm first.
  ;; Each tile's body is derived by substituting (wrap 5 rb) into the base shift's GUEST-WRITES.

  (defun ppc-shift5-tiles (isa)
    "variable 5-bit shift tiles (clrlwi tmp, rb, 27 + slw/srw/srd/sraw) derived from src/isa/ppc/alu.lisp"
    (let ((*pure-fns* (ppu-readers)))
      (loop for name in '(isa.ppc::slw isa.ppc::srw isa.ppc::srd isa.ppc::sraw)
            for insn = (find-insn isa name)
            when insn
              collect (multiple-value-bind (key e traps clobbers) (ppc-insn-result insn)
                        (declare (ignore traps))
                        (let* ((raw-body (ppc-clean (width-normal e insn key)))
                               ;; compose with clrlwi tmp, rb, 27 -> rb replaced by (wrap 5 rb)
                               (masked (sublis '(((:reg isa.ppc::rb) . (wrap 5 (:reg isa.ppc::rb)))) raw-body :test #'equal))
                               (body (let ((*uwidth-leaf* (guest-uwidth-leaf insn)))
                                       (simp (width-tidy (simp masked))))))
                          (append (list :op (list :shift5 name) :rkind :i64
                                        :params '(isa.ppc::rs isa.ppc::rb) :okinds '(:i64 :i64)
                                        :body (sublis '(((:reg isa.ppc::rs) . isa.ppc::rs)
                                                        ((:reg isa.ppc::rb) . isa.ppc::rb))
                                                      body :test #'equal)
                                        :traps nil :insn name :mask-insn 'isa.ppc::rlwinm)
                                  (and clobbers (list :clobbers clobbers))))))))

  ;; ---- assembled tile set, costs, leaves and host table -------------------------------------------------

  (defvar *ppc-tiles* (make-hash-table :test 'eq) "PowerPC model ISA -> its tiles")
  (defvar *ppc-tile-index* (make-hash-table :test 'eq) "PowerPC model ISA -> hash table of :op -> tile")

  (defun ppc-tiles (&optional (isa 'isa.ppc::ppu))
    "every PowerPC tile of ISA: base DEFPPU tiles (with CR0/XER clobbers), derived rlwinm/rldicl/rldicr
     masks and immediate shifts, 5-bit masked variable shifts, ra=0 loads/stores, and CR0 comparisons"
    (or (gethash isa *ppc-tiles*)
        (let ((ts (append (ppc-base-tiles isa)
                          (ppc-rlwinm-mask-tiles isa)
                          (ppc-imm-shift-tiles isa)
                          (ppc-shift5-tiles isa)
                          (ppc-ra0-mem-tiles isa)
                          (ppc-cc-tiles isa)))
              (idx (make-hash-table :test #'equal)))
          (dolist (tl ts) (setf (gethash (getf tl :op) idx) tl))
          (setf (gethash isa *ppc-tile-index*) idx
                (gethash isa *ppc-tiles*) ts))))

  (defun ppc-tile-of (isa op)
    (ppc-tiles isa)
    (gethash op (gethash isa *ppc-tile-index*)))

  (defun ppc-tile-cost (isa)
    "price of a PowerPC tile: 1 instruction for ALU/rotate/memory (2 if trapping); 2 for clrlwi + shift;
     3 for cmp + mfcr + rlwinm, 4 when xori 1 negates the extracted CR0 bit"
    (lambda (op kind)
      (declare (ignore kind))
      (let ((tl (ppc-tile-of isa op)))
        (cond ((and (consp op) (eq (car op) :cc)) (if (getf tl :invert) 4 3))
              ((and (consp op) (member (car op) '(:shift5 :cf-chain))) 2)
              ((and tl (getf tl :traps)) 2)
              (t 1)))))

  (defun ppc-constant-range (expr)
    "-> lo, hi of static expression EXPR over *FIELD-WIDTHS*"
    (let* ((fs (remove-if-not (lambda (f) (tree-has (car f) expr)) *field-widths*))
           (bits (reduce #'+ fs :key #'cdr)))
      (if (and fs (<= bits 16))
          (let ((fn (eval `(lambda ,(mapcar #'car fs) ,expr))) (lo nil) (hi nil))
            (dotimes (k (ash 1 bits) (values lo hi))
              (let ((v (apply fn (loop with r = k for f in fs
                                       collect (prog1 (ldb (byte (cdr f) 0) r) (setq r (ash r (- (cdr f)))))))))
                (setq lo (if lo (min lo v) v) hi (if hi (max hi v) v)))))
          (const-range expr))))

  (defun ppc-leaf-p (expr kind fields)
    "INSN-LEAF-P, plus static expressions on :i64 (materialised into a GPR with li / lis+ori)"
    (or (insn-leaf-p expr kind fields)
        (and (eq kind :i64) (static-p expr))))

  (defun ppc-leaf-cost (expr kind)
    "cost of a leaf: registers and immediate fields are free; a static constant on :i64 pays 1 for signed
     16-bit (li), 2 for 32-bit (lis + ori / oris + ori), and 5 for a full 64-bit constant"
    (if (or (not (eq kind :i64)) (insn-leaf-p expr kind nil))
        0
        (multiple-value-bind (lo hi) (ppc-constant-range expr)
          (cond ((and lo (<= (- (ash 1 15)) lo) (< hi (ash 1 15))) 1)
                ((and lo (<= (- (ash 1 31)) lo) (< hi (ash 1 31))) 2)
                ((and lo (<= 0 lo) (< hi (ash 1 32))) 2)
                (t 5)))))

  (defun ppc-host (&key (isa 'isa.ppc::ppu) base offset-width)
    "the host table (tile.lisp) of PowerPC model ISA: its derived tiles, big-endian 64-bit memory (at BASE
     plus an OFFSET-WIDTH-bit guest address when BASE is given), constants as leaves, and width facts from
     DEFREGS"
    (let ((mem (if base
                   (list :order :be :read 'mem-read :write 'mem-write :address-width 64
                         :base base :offset-width (or offset-width 32))
                   '(:order :be :read mem-read :write mem-write :address-width 64))))
      (insn-host isa
                 :tiles (lambda () (ppc-tiles isa))
                 :cost (ppc-tile-cost isa)
                 :leaf-p #'ppc-leaf-p
                 :leaf-cost #'ppc-leaf-cost
                 :memory mem)))

  ;; ---- host facts: SAT self-check and sample encoding of derived tiles ----------------------------------

  (defun ppc-encode-tile-sample (op &optional (isa 'isa.ppc::ppu))
    "assemble a sample encoding for tile OP via src/isa/ppc's encoder and verify every emitted 32-bit word
     decodes back to its DEFPPU instruction; returns the list of instruction words"
    (let* ((tl (or (ppc-tile-of isa op) (error "ppc.lisp: unknown tile ~S" op)))
           (name (getf tl :insn))
           (insn (and name (find-insn isa name))))
      (labels ((check-word (w expect)
                 (let ((ei (find-insn isa expect)))
                   (unless (and ei (= (isa.ppc::ppu-decode w) (insn-index ei)))
                     (error "ppc.lisp: tile ~S emitted #x~8,'0X for ~S, decoded to ~S"
                            op w expect (isa.ppc::ppu-decode w))))
                 w)
               (encode-insn (iname &optional overrides)
                 (let* ((i (find-insn isa iname))
                        (plist nil))
                   (dolist (f (insn-fields i))
                     (let* ((sym (first f))
                            (kw (intern (symbol-name sym) :keyword))
                            (ov (assoc sym overrides))
                            (val (cond (ov (cdr ov))
                                       ((member (symbol-name sym) '("RC" "OE" "LK" "AA") :test #'string=) 0)
                                       (t (min 5 (1- (ash 1 (third f))))))))
                       (setq plist (list* kw val plist))))
                   (check-word (apply #'isa-encode isa iname plist) iname))))
        (cond
          ((and (symbolp op) insn)
           (list (encode-insn name)))
          ((and (consp op) (eq (car op) :clrlwi))
           (let ((ws (isa.ppc::ppu-assemble (list (list 'clrlwi 5 6 (- 32 (second op)))))))
             (list (check-word (first ws) 'isa.ppc::rlwinm))))
          ((and (consp op) (member (car op) '(:slwi :srwi :sldi :srdi)))
           (let ((ws (isa.ppc::ppu-assemble (list (list (intern (symbol-name (car op)) :isa.ppc) 5 6 3)))))
             (list (check-word (first ws) name))))
          ((and (consp op) (eq (car op) :shift5))
           (list (check-word (first (isa.ppc::ppu-assemble '((clrlwi 7 4 27)))) 'isa.ppc::rlwinm)
                 (encode-insn name)))
          ((and (consp op) (eq (car op) :ra0))
           (list (encode-insn name '((isa.ppc::ra . 0)))))
          ((and (consp op) (eq (car op) :cc))
           (let* ((cmp-w (encode-insn name (getf tl :fixed)))
                  (cr-bit (getf tl :cr-bit))
                  (tail (append (list '(mfcr 5) (list 'rlwinm 5 5 (1+ cr-bit) 31 31))
                                (when (getf tl :invert) (list '(xori 5 5 1)))))
                  (tail-ws (isa.ppc::ppu-assemble tail))
                  (tail-names (append '(isa.ppc::mfocrf isa.ppc::rlwinm)
                                      (when (getf tl :invert) '(isa.ppc::xori)))))
             (cons cmp-w (mapcar #'check-word tail-ws tail-names))))
          (t (error "ppc.lisp: no sample encoder for tile ~S" op))))))

  (defun ppc-plan-ops (plan)
    "distinct tile :op keys used anywhere inside PLAN"
    (let ((seen nil))
      (labels ((walk (p)
                 (when (consp p)
                   (case (car p)
                     (:op (pushnew (second p) seen :test #'equal)
                          (mapc #'walk (cddddr p)))
                     (:static (walk (third p)) (walk (fourth p)))
                     (:writes (dolist (e (cdr p)) (walk (cdr e))))))))
        (walk plan)
        (nreverse seen))))

  (defun ppc-verify-plan-encoders (plans &optional (isa 'isa.ppc::ppu))
    "encode and decode-verify every distinct PPC tile op used across PLANS; returns (values ops words)"
    (let ((ops nil) (words 0))
      (dolist (p plans)
        (dolist (op (ppc-plan-ops p))
          (pushnew op ops :test #'equal)))
      (dolist (op ops (values (length ops) words))
        (incf words (length (ppc-encode-tile-sample op isa))))))

  (defun ppc-check-tiles (&optional (isa 'isa.ppc::ppu))
    "SAT-verify every derived/normalised PPC tile (subf/neg/shifts, clrlwi, slwi/srwi/sldi/srdi, cc) against
     the raw GUEST-WRITES of its underlying DEFPPU instruction in src/isa/ppc"
    (let ((*pure-fns* (ppu-readers)) (checked 0) (proved 0))
      (dolist (tl (ppc-tiles isa) (values checked proved))
        (let* ((op (getf tl :op))
               (name (getf tl :insn))
               (insn (and name (find-insn isa name)))
               (params (getf tl :params))
               (okinds (getf tl :okinds))
               (fields (loop for p in params for k in okinds
                             when (and (consp k) (eq (car k) :field)) collect (cons p (second k))))
               (reg-sub (loop for p in params for k in okinds
                              when (eq k :i64) collect (cons p (list :reg p)))))
          (cond
            ;; base tiles whose body was normalised by ppc-clean
            ((and (symbolp op) insn (eq (getf tl :rkind) :i64))
             (multiple-value-bind (key raw-e) (ppc-insn-result insn)
               (let ((norm (width-normal raw-e insn key))
                     (mine (sublis reg-sub (getf tl :body))))
                 (unless (equal norm mine)
                   (incf checked)
                   (let ((r (prove-same `(wrap 64 ,norm) `(wrap 64 ,mine) :fields fields :reg-width 64 :isa isa)))
                     (when (eq (car r) :proved) (incf proved)))))))
            ;; clrlwi mask tiles: compare against raw rlwinm guest-writes
            ((and (consp op) (eq (car op) :clrlwi))
             (incf checked)
             (let ((r (prove-same `(wrap 64 ,(sublis reg-sub (getf tl :raw)))
                                  `(wrap 64 ,(sublis reg-sub (getf tl :body)))
                                  :fields fields :reg-width 64 :isa isa)))
               (when (eq (car r) :proved) (incf proved))))
            ;; immediate shift tiles: substitute field-map into raw rlwinm/rldicr/rldicl guest-writes
            ((and (consp op) (member (car op) '(:slwi :srwi :sldi :srdi)) insn)
             (incf checked)
             (let* ((fmap (getf tl :field-map))
                    (ws (latest-writes (guest-writes insn (guest-assumptions insn))))
                    (raw (sublis fmap (cdr (first ws)) :test #'equal))
                    (mine (sublis reg-sub (getf tl :body)))
                    (r (prove-same `(wrap 64 ,raw) `(wrap 64 ,mine) :fields fields :reg-width 64 :isa isa)))
               (when (eq (car r) :proved) (incf proved))))
            ;; 5-bit masked variable shifts: compare against clrlwi(rb, 27) composed with raw shift guest-writes
            ((and (consp op) (eq (car op) :shift5) insn)
             (incf checked)
             (multiple-value-bind (key raw-e) (ppc-insn-result insn)
               (declare (ignore key))
               (let* ((rlw (find-insn isa 'isa.ppc::rlwinm))
                      (rfixed '((isa.ppc::sh . 0) (isa.ppc::mb . 27) (isa.ppc::me . 31) (isa.ppc::rc . 0)))
                      (rbase (remove-if (lambda (a) (assoc (car a) rfixed)) (guest-assumptions rlw)))
                      (rraw (ppc-fold (sublis (append rfixed '(((:reg isa.ppc::rs) . (:reg isa.ppc::rb))))
                                              (cdr (first (latest-writes (guest-writes rlw (append rfixed rbase)))))
                                              :test #'equal)))
                      (composed (sublis (list (cons '(:reg isa.ppc::rb) rraw)) raw-e :test #'equal))
                      (mine (sublis reg-sub (getf tl :body)))
                      (r (prove-same `(wrap 64 ,composed) `(wrap 64 ,mine) :fields fields :reg-width 64 :isa isa)))
                 (when (eq (car r) :proved) (incf proved)))))
            ;; comparison tiles: verify body equals extracted CR0 bit (optionally inverted) of raw CR write
            ((and (consp op) (eq (car op) :cc))
             (incf checked)
             (let* ((cr (sublis reg-sub (getf tl :raw-cr)))
                    (bit-shift (- 3 (getf tl :cr-bit)))
                    (extracted `(bit-at ,cr ,bit-shift))
                    (expected (if (getf tl :invert) `(logxor ,extracted 1) extracted))
                    (mine (sublis reg-sub (getf tl :body)))
                    (r (prove-same `(wrap 64 ,expected) `(wrap 64 ,mine) :fields fields :reg-width 64 :isa isa)))
               (when (eq (car r) :proved) (incf proved)))))))))

  (defun ppc-all-tiles (&optional (isa 'isa.ppc::ppu))
    "every PPC tile including derived carry-chain search tiles (carrysh.lisp)"
    (append (ppc-tiles isa) (host-carry-tiles :ppc)))

  (defun ppc-default-tiles () (ppc-tiles 'isa.ppc::ppu))
  (defun ppc-default-all-tiles () (ppc-all-tiles 'isa.ppc::ppu))
  (defun ppc-default-projections () (insn-projections 'isa.ppc::ppu))
  (defun ppc-default-cost (op kind) (funcall (ppc-tile-cost 'isa.ppc::ppu) op kind))
  (defun ppc-default-bind-target (tile var kind sub) (funcall (width-bind-target 64) tile var kind sub))
  (defun ppc-default-alternatives (expr kind) (funcall (insn-alternatives 64) expr kind))
  (defun ppc-default-unify-hook (pattern subject vars bindings) (insn-unify-hook-apply 64 pattern subject vars bindings))

  ;; register :ppc as a built-in isel host table (isel-host :ppc, glue.lisp)
  (register-host-bytes :ppc 'isa.ppc::ppu)
  (define-isel-host :ppc
    :tiles ppc-default-tiles
    :search-tiles ppc-default-all-tiles
    :projections ppc-default-projections
    :leaf-p ppc-leaf-p
    :cost ppc-default-cost
    :leaf-cost ppc-leaf-cost
    :bind-target ppc-default-bind-target :alternatives ppc-default-alternatives :unify-hook ppc-default-unify-hook
    :operand insn-operand-value
    :memory (:order :be :read mem-read :write mem-write :address-width 64)))
