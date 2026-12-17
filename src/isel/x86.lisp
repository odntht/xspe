;;;; x86.lisp - the x86-64 host layer: x86 forms as tiles, for every guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pair onto x86-64 (ppcx86.lisp) covers guest operations with these
;;;; tiles (tile.lisp), each built from one x86 form's semantics (or a
;;;; producer and a consumer of flags) by symbolic execution:
;;;;
;;;;   :op       the form's name; (:mem name) its memory variant (the r/m is
;;;;             [membase + addr], ADDR an extra operand: a load reads
;;;;             (le-mem w addr), a store is the effect (le-store w addr v));
;;;;             (:cc producer consumer) a flags pair: a form that only sets
;;;;             flags (CMP, TEST, BT) then SETcc (and MOVZX r32, r/m8) or
;;;;             CMOVcc, whose condition is read as the comparison of the
;;;;             producer's operands it equals
;;;;   :rkind    :i64 (a 64-bit GPR result; a 32-bit write zero extends) or
;;;;             :effect (a store)
;;;;   :params   the operands the body reads, :okinds their kinds (:i64 a
;;;;             GPR, (:imm w :sext/:zext) an immediate)
;;;;   :body     the result, an expression over the params in the core
;;;;             vocabulary; flags the guest does not read fall away
;;;;
;;;; Only forms the build CPU runs (src/isa/x86/hostcpu.lisp) and the cost
;;;; model prices (docs/cost.md) are tiles. Guest state the pair names
;;;; (registers (:reg r), slots (:slot s)) are leaves; values known when an
;;;; instruction is translated (static-p, tile.lisp) are immediates or
;;;; loaded constants. The unify hook reads an operand's view ((sext 32
;;;; imm), (wrap 5 imm)) as any constant that fits it. The other spellings
;;;; of a value the cover tries are the core's (tile.lisp's
;;;; VOCABULARY-ALTERNATIVES), true on any host.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun x86-operand-kind (o)
    "o = (name role class width access . options): :i64 for a GPR (an 8-, 16-
     or 32-bit one reads the low bits of its 64-bit register), :v128 for a
     128-bit XMM vector register, (:imm width :sext/:zext) for an immediate,
     nil for anything else"
    (destructuring-bind (name role class width access &rest opts) o
      (declare (ignore name access))
      (cond ((and (eq class 'isa.x86::gpr) (member width '(8 16 32 64)) (member role '(:reg :rm :vvvv :opreg))) :i64)
            ((and (eq class 'isa.x86::kreg) (= width 16) (member role '(:reg :rm :vvvv))) :k64)
            ((and (eq class 'isa.x86::vec) (= width 128) (member role '(:reg :rm :vvvv))) :v128)
            ((and (eq class 'isa.x86::imm) (<= width 32))
             (list :imm width (if (member :sext opts) :sext :zext)))
            (t nil))))

  (defvar *x86-tiles* nil
    "the tiles of every form, made once per process, or set by the build's file (<build>/gen/x86tiles.lisp,
     cmake/pairplans.cmake: making them samples every flag pair)")

  (defun x86-unaligned-memory-p (f)
    "may form F's 128-bit memory operand be at any address? A legacy SSE
     form faults (#GP) on one that is not 16-byte aligned, and so do the
     aligned and non-temporal moves in either encoding: only the unaligned
     moves and the other VEX forms take any address. The semantics do not
     model the fault, so such a form is no memory tile"
    (let ((m (string-downcase (isa.x86::x86-mnemonic f))))
      (or (member m '("movdqu" "movups" "movupd" "lddqu") :test #'string=)
          (and (char= (char m 0) #\v)
               (not (member m '("vmovdqa" "vmovdqa32" "vmovdqa64" "vmovaps" "vmovapd"
                                "vmovntdq" "vmovntdqa" "vmovntps" "vmovntpd")
                            :test #'string=))))))

  (defparameter *x86-tile-max-conses* 200000
    "the most conses a tile's value may unfold to (its shared parts counted where each occurs): a value past it
     (PCLMULQDQ's carry-less product, 64 XORs of shifted copies, each shared by the next) is no tile. The walks
     of a tile (SUBLIS, SIMP, the matcher's) visit it unfolded, so it would cost them that many steps and
     conses, and no guest instruction's value is that large")

  (defun x86-unfolds-past-p (e limit)
    "does E unfold to more than LIMIT conses? Counted once per shared cons (an EQ table), capped at LIMIT + 1"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((size (x)
                 (if (atom x)
                     0
                     (multiple-value-bind (n found) (gethash x memo)
                       (if found
                           n
                           (setf (gethash x memo) (min (+ limit 1) (+ 1 (size (car x)) (size (cdr x))))))))))
        (> (size e) limit))))

  (defun x86-tile-variant (f mem)
    "the tile of form F, its operand MEM (or nil) being memory: a load (MEM
     read: its value is (le-mem w addr)) or a store (MEM the destination:
     the tile's result is the effect (le-store w addr value)); the address
     is the extra operand ADDR"
    (let* ((ops (isa.x86:x86f-operands f))
           (outs (remove-if-not (lambda (o) (member (fifth o) '(:w :rw))) ops))
           (dest (car outs))
           (store (and mem (eq mem dest)))
           (dkind (and dest (x86-operand-kind dest)))
           (regs (remove mem ops)))
      (when (and (null (isa.x86:x86f-unread f)) (not (isa.x86:x86f-float f))
                 (isa.x86:x86f-body f) (= (length outs) 1) (not (x86-weakly-ordered-p f))
                 (not (and (null mem) (eq (isa.x86:x86f-name f) 'isa.x86::kmovw.k.k/m16)))
                 (or (null mem) (/= (x86-mem-width mem) 128) (x86-unaligned-memory-p f))
                 (if store
                     (member (fifth dest) '(:w :rw))
                     (or (and (eq dkind :i64) (member (fourth dest) '(32 64)))
                         (eq dkind :v128)
                         (eq dkind :k64)))
                 (every #'x86-operand-kind regs)
                 (or mem (notany (lambda (o) (eq (third o) 'isa.x86::mem)) ops))
                 (isa.x86:x86-form-host-p f)
                 (isa.x86::x86-form-cost-units (isa.x86:x86f-name f)))
        (multiple-value-bind (w env)
            (symexec (isa.x86:x86f-body f)
                     (append
                      (mapcar (lambda (o)
                                (cons (first o)
                                      (if (and (eq o mem) (not store)) `(le-mem ,(x86-mem-width o) addr) (first o))))
                              ops)
                      ;; the memory operand's address (LEA's EffectiveAddress, <name>-EA) is ADDR
                      (and mem (list (cons (isa.x86::x86-ea-name mem) 'addr)))))
          (let ((e (second (assoc (first dest) env))))
            ;; a destination the body leaves as it was is not a result (the
            ;; one-operand IMUL writes RDX:RAX, not its r/m), and a form that
            ;; writes a register it does not name would clobber it unseen
            (when (or (eq e (first dest)) (some (lambda (p) (x86-implicit-gpr-p (car p))) w))
              (setq e nil))
            (when (and e (not (eq e :unknown)) (x86-unfolds-past-p e *x86-tile-max-conses*))
              (setq e nil))
            ;; a narrower operand reads the low bits of its register; a
            ;; 32-bit result is zero-extended into the 64-bit register
            (when (and e (not (eq e :unknown)))
              (setq e (sublis (loop for o in regs
                                    when (and (member (third o) '(isa.x86::gpr isa.x86::kreg))
                                              (member (fourth o) '(8 16 32))
                                              (not (eq o dest)))
                                      collect (cons (first o) `(wrap ,(fourth o) ,(first o))))
                              e))
              (when (and (not store) (member dkind '(:i64 :k64)) (< (fourth dest) 64))
                (setq e (sublis (list (cons (first dest) `(wrap ,(fourth dest) ,(first dest)))) e))
                (setq e `(wrap ,(fourth dest) ,e)))
              (setq e (sublis '((isa.x86::x86-aes-shift-rows . core:aes-shift-rows)
                                (isa.x86::x86-aes-inv-shift-rows . core:aes-inv-shift-rows)
                                (isa.x86::x86-aes-sub-bytes . core:aes-sub-bytes)
                                (isa.x86::x86-aes-inv-sub-bytes . core:aes-inv-sub-bytes)
                                (isa.x86::x86-aes-mix-columns . core:aes-mix-columns)
                                (isa.x86::x86-aes-inv-mix-columns . core:aes-inv-mix-columns)
                                (isa.x86::x86-aes-sub-word . core:aes-sub-word)
                                (isa.x86::x86-aes-rot-word . core:aes-rot-word))
                              e))
              ;; a GPR or opmask holds its value modulo 2^64, a 128-bit XMM modulo 2^128
              (let ((*uwidth-leaf* (lambda (x)
                                     (let ((o (and (symbolp x) (find x ops :key #'first))))
                                       (cond ((and o (member (third o) '(isa.x86::gpr isa.x86::kreg))) 64)
                                             ((and o (eq (third o) 'isa.x86::vec)) (fourth o))
                                             (t nil))))))
                (setq e (cond (store
                               (let ((width (x86-mem-width mem)))
                                 `(le-store ,width addr ,(simp `(wrap ,width ,e)))))
                              ((eq dkind :v128) (simp `(wrap 128 ,e)))
                              (t (simp `(wrap 64 ,e)))))
                (setq e (simp (strip-operand-wraps
                               e (loop for o in ops
                                       unless (eq (third o) 'isa.x86::vec)
                                       collect (first o)))))))
            (when (and e (not (eq e :unknown)) (not (mentions-p e '(:unknown)))
                       (not (free-flags-p e))
                       ;; a store's old memory value must not matter
                       (not (and store (mentions-p e (list (first mem))))))
              (let ((params (remove-if-not (lambda (o) (mentions-p e (list (first o)))) regs)))
                (list* :op (if mem (list :mem (isa.x86:x86f-name f)) (isa.x86:x86f-name f))
                       :rkind (if store :effect dkind)
                       :params (append (mapcar #'first params) (and mem '(addr)))
                       :okinds (append (mapcar #'x86-operand-kind params) (and mem '(:i64)))
                       :mem (and mem (first mem))
                       :body e
                       ;; an xmm result's lane bodies (x86vec.lisp), for a
                       ;; guest's lane maps: the cover's :lane-cover
                       (and (eq dkind :v128) (not mem) (list :lanes (x86-form-lanes f)))))))))))

  (defun x86-tile (f)
    "the tiles of form F: with registers, with its flat memory operand, with a
     declared secondary space memory operand, and for a scalar form with the
     wide space's base plus a displacement (the C bitcode's native loads and
     stores; no vector guest addresses a 64-bit wide space)"
    (let* ((m (find-if #'x86-mem-operand-p (isa.x86:x86f-operands f)))
           (mt (and m (x86-tile-variant f m))))
      (remove nil (list (x86-tile-variant f nil) mt (x86-smem-tile mt)
                        (and (not (x86-vector-form-p f)) (x86-smem-disp-tile mt))))))

  ;; ---- flags as tile operands -------------------------------------------------
  ;; A form that only sets flags (CMP, TEST, BT: a producer) and one that
  ;; reads them (SETcc, CMOVcc: a consumer) make one tile: the producer's
  ;; flags put into the consumer's condition. The composed condition (say,
  ;; SF /= OF of a subtraction) is read as the comparison of the producer's
  ;; operands it equals (a signed a < b), found among a few canonical
  ;; comparisons by testing the two on edge and random values: the same
  ;; check the coverings get (verify-ppu), done once per pair. A SETcc tile
  ;; is (b2i condition), followed by MOVZX r32, r/m8 (SETcc keeps the upper
  ;; bits); a CMOVcc tile is (if condition src dest).

  (defun x86-only-flags-p (f)
    "does form F only set flags (no register or memory result)?"
    (and (null (isa.x86:x86f-unread f)) (isa.x86:x86f-body f) (not (isa.x86:x86f-float f))
         (notany (lambda (o) (member (fifth o) '(:w :rw))) (isa.x86:x86f-operands f))
         (= (length (isa.x86:x86f-operands f)) 2)
         (every (lambda (o) (let ((k (x86-operand-kind o))) (and k (not (eq k :v128)))))
                (isa.x86:x86f-operands f))
         (isa.x86:x86-form-host-p f)
         (isa.x86::x86-form-cost-units (isa.x86:x86f-name f))))

  (defun x86-cc-producer-tiles (p consumers)
    "the producer/consumer tiles of producer form P, one for each of CONSUMERS ((form . condition) ...) whose
     condition P's flags give, in CONSUMERS' order"
    (let* ((ops (isa.x86:x86f-operands p))
           (rename (list (cons (first (first ops)) 'pa) (cons (first (second ops)) 'pb)))
           (out nil))
      (dolist (c consumers (nreverse out))
        (let ((canon (let ((*seed* (x86-cc-seed p (car c)))) (x86-cc-canon p (cdr c)))))
          (when canon
            (let* ((cond (sublis rename canon))
                   (cops (isa.x86:x86f-operands (car c)))
                   (setcc (= (length cops) 1))
                   (*uwidth-leaf* (lambda (v) (and (member v '(pa pb src dest)) 64)))
                   (body (simp (if setcc `(b2i ,cond) `(wrap 64 (if ,cond src dest)))))
                   (pkinds (mapcar #'x86-operand-kind ops)))
              (push (list :op (list :cc (isa.x86:x86f-name p) (isa.x86:x86f-name (car c)))
                          :rkind :i64
                          :params (if setcc '(pa pb) '(pa pb src dest))
                          :okinds (if setcc pkinds (append pkinds '(:i64 :i64)))
                          :body body)
                    out)))))))

  (defun x86-cc-tiles ()
    "the producer/consumer tiles: each producer's in WORKER-COUNT workers at once (WORKER-MAP), every
     producer with every consumer being most of the time a kit spends making its tiles"
    (let ((producers (remove-if-not #'x86-only-flags-p (isa.x86:x86-form-list)))
          (consumers (loop for f in (isa.x86:x86-form-list)
                           for c = (x86-cc-condition f)
                           when c collect (cons f c)))
          (out nil))
      (loop for p in producers
            for tiles in (worker-map (lambda (p) (x86-cc-producer-tiles p consumers)) producers
                                     :what "the x86-64 flag pairs' tiles" :name #'isa.x86:x86f-name)
            do (dolist (tl tiles)
                 ;; one tile per meaning (SETE and SETZ are one form twice)
                 (unless (find-if (lambda (o) (and (eq (second (getf o :op)) (isa.x86:x86f-name p))
                                                   (equal (getf o :body) (getf tl :body))))
                                  out)
                   (push tl out))))
      (nreverse out)))

  (defun x86-vector-form-p (f)
    (some (lambda (o) (eq (third o) 'isa.x86::vec)) (isa.x86:x86f-operands f)))

  (defvar *x86-scalar-tiles* nil)

  (defun x86-scalar-tiles ()
    "the tiles of the forms with no vector operand, and the pairs: all a
     guest with no 128-bit leaf can use, made without running a vector
     form's semantics but the scalar float ones' (X86-SCALAR-GPR-TILES)"
    (or *x86-scalar-tiles*
        (setq *x86-scalar-tiles*
              (append (mapcan #'x86-tile (remove-if #'x86-vector-form-p (isa.x86:x86-form-list)))
                      (x86-cc-tiles) (x86-carry-tiles) (x86-flag-out-tiles)
                      (remove-if-not #'x86-out-placed-p (x86-out-tiles))
                      ;; the scalar float forms on general registers, and their comparisons (x86vec.lisp)
                      (x86-scalar-gpr-tiles) (x86-cmp-gpr-tiles)
                      ;; and MXCSR's flags after each (x86flags.lisp)
                      (x86-flag-tiles)))))

  (defun x86-tiles ()
    (or *x86-tiles*
        (setq *x86-tiles* (append (x86-scalar-tiles)
                                  ;; the vector forms' tiles, each form's in WORKER-COUNT workers at once
                                  ;; (WORKER-MAP), as the flag pairs' are
                                  (loop for ts in (worker-map #'x86-tile
                                                              (remove-if-not #'x86-vector-form-p (isa.x86:x86-form-list))
                                                              :what "the x86-64 vector forms' tiles"
                                                              :name #'isa.x86:x86f-name)
                                        append ts)
                                  ;; the float forms under MXCSR's reset value (x86vec.lisp)
                                  (x86-float-tiles)))))

  (defun dump-x86-tiles ()
    "print the tiles as a file that sets *x86-tiles* (every symbol with its package)"
    (let ((ts (x86-tiles)) (*print-pretty* nil))
      (format t ";;;; x86tiles.lisp - the x86-64 tiles of this build's forms (cmake/pairplans.cmake). GENERATED.~%")
      (format t "(in-package :isel)~%")
      (let ((*package* (find-package :keyword)))
        (format t "(setq isel::*x86-tiles* '")
        (prin1 ts)
        (format t ")~%"))))

  ;; ---- tiles for the search only ---------------------------------------------------
  ;; Forms whose meaning the search and the prover can use. The recompiler
  ;; emits the carry pairs and a one-operand MUL's or IMUL's RDX or RAX
  ;; (src/rec/gen.lisp; X86-TILES holds those), not yet the other results
  ;; in an implicit register:
  ;;
  ;;  - (:out form result): one result of a form with several, or with a
  ;;    result in an implicit register: MUL's and IMUL's RDX (the high half
  ;;    of the product of RAX and the operand), MULX's high half (of RDX
  ;;    and the operand). An implicit register the form reads is an operand
  ;;    named after it;
  ;;  - (:cf producer consumer): a form that reads CF (ADC, SBB, RCL ...)
  ;;    after one that only sets flags (CMP, TEST, BT): the consumer's
  ;;    result with the producer's CF put in;
  ;;  - (:cfout producer consumer), (:ofout producer consumer): that
  ;;    consumer's own carry out or overflow, as a 0/1 value (then SETB or
  ;;    SETO, and MOVZX r32, r/m8).
  ;;
  ;; X86-SEARCH-TILES lists the (:out ...) ones it does not emit, X86-ALL-TILES is every
  ;; tile: the search (ppcx86s.lisp) and the provers use those, the plans
  ;; the recompiler emits (PPU-X86-SEARCH's tree cover) only X86-TILES. They
  ;; are :COVER-ONLY: the covers try them, the enumeration of SYNTH-COVER
  ;; does not (a pair of four operands would multiply its work for every
  ;; spec).

  (defun mentions-name-p (x name)
    "does X mention a symbol named NAME (any package)?"
    (cond ((symbolp x) (string= (symbol-name x) name))
          ((consp x) (and (not (eq (car x) 'quote)) (some (lambda (y) (mentions-name-p y name)) x)))
          (t nil)))

  (defun x86-cf-p (x) (and (symbolp x) (string= (symbol-name x) "CF")))
  (defun x86-of-p (x) (and (symbolp x) (string= (symbol-name x) "OF")))

  (defun search-shape (x)
    "X in the shape guest expressions have: nested sums flattened ((+ (+ a b)
     c) is (+ a b c), as a guest's add-extended writes it), and the high
     part of a wrapped value, (ash (wrap v y) k) with k < 0, as (wrap (+ v
     k) (ash y k)) (IMUL's RDX as a guest's high product): both exact"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          (t (let ((x (cons (car x) (mapcar #'search-shape (cdr x)))))
               (cond ((eq (car x) '+) (cons '+ (flatten-args '+ (cdr x))))
                     ((and (eq (car x) 'ash) (integerp (third x)) (< (third x) 0)
                           (consp (second x)) (eq (car (second x)) 'wrap) (integerp (second (second x)))
                           (> (+ (second (second x)) (third x)) 0))
                      `(wrap ,(+ (second (second x)) (third x)) (ash ,(third (second x)) ,(third x))))
                     (t x))))))

  (defun x86-register-form-p (f)
    "can form F make scalar GPR register-only tiles: read, not float, every
     operand a GPR or immediate, run by the build CPU, priced by the model?"
    (let ((ops (isa.x86:x86f-operands f)))
      (and (null (isa.x86:x86f-unread f)) (not (isa.x86:x86f-float f)) (isa.x86:x86f-body f)
           (not (x86-weakly-ordered-p f))
           (every (lambda (o) (let ((k (x86-operand-kind o))) (and k (not (eq k :v128))))) ops)
           (notany (lambda (o) (eq (third o) 'isa.x86::mem)) ops)
           (isa.x86:x86-form-host-p f)
           (isa.x86::x86-form-cost-units (isa.x86:x86f-name f)))))

  (defun x86-results (f)
    "-> ((name expr width) ...): what register form F writes that a tile can
     give, as expressions over its operands, implicit registers and flags in
     the shape tiles have: each explicit 32- or 64-bit GPR output (a 32-bit
     one zero-extended), each implicit 64-bit register, and CF and OF (width
     1) unless undefined. Nil for a form with an effect"
    (let ((ops (isa.x86:x86f-operands f)))
      (multiple-value-bind (w env)
          (symexec (isa.x86:x86f-body f) (mapcar (lambda (o) (cons (first o) (first o))) ops))
        (unless (some (lambda (p) (or (eq (car p) :unsupported) (and (consp (car p)) (eq (car (car p)) :effect)))) w)
          (let ((narrow (loop for o in ops
                              when (and (eq (third o) 'isa.x86::gpr) (member (fourth o) '(8 16 32))
                                        (not (member (fifth o) '(:w :rw))))
                                collect (cons (first o) `(wrap ,(fourth o) ,(first o)))))
                (*uwidth-leaf* (lambda (x)
                                 (and (symbolp x) (or (find x ops :key #'first) (x86-implicit-gpr-p x)) 64)))
                (out nil))
            (flet ((tidy (e width)
                     (simp (search-shape (strip-operand-wraps (simp (if (= width 1) e `(wrap 64 ,e)))
                                                              (mapcar #'first ops)))))
                   (usable (e) (and e (not (eq e :unknown)) (not (mentions-p e '(:unknown)))
                                    (not (mentions-name-p e "UNDEFINED")))))
              (dolist (o ops)
                (when (and (member (fifth o) '(:w :rw)) (eq (third o) 'isa.x86::gpr) (member (fourth o) '(32 64)))
                  (let ((e (second (assoc (first o) env))))
                    ;; an output the body leaves as it was is not written
                    (when (and (usable e) (not (eq e (first o))))
                      (let ((e (sublis narrow e)))
                        (when (eql (fourth o) 32)
                          (setq e `(wrap 32 ,(sublis (list (cons (first o) `(wrap 32 ,(first o)))) e))))
                        (push (list (first o) (tidy e 64) 64) out))))))
              (loop for (k . v) in w
                    do (cond ((and (x86-implicit-gpr-p k) (usable v))
                              (push (list k (tidy (sublis narrow v) 64) 64) out))
                             ((and (or (x86-cf-p k) (x86-of-p k)) (usable v))
                              (push (list k (tidy (sublis narrow v) 1) 1) out))))
              (nreverse out)))))))

  (defun x86-implicit-reads (e)
    "the implicit registers expression E reads, in a fixed order"
    (remove-if-not (lambda (r) (mentions-p e (list r)))
                   (remove-duplicates (let ((out nil))
                                        (labels ((walk (y) (cond ((x86-implicit-gpr-p y) (pushnew y out))
                                                                 ((consp y) (mapc #'walk y)))))
                                          (walk e))
                                        (sort out #'string< :key #'symbol-name)))))

  (defun x86-out-tiles ()
    "(:out form result) tiles: an implicit register's value, or one of
     several GPR results"
    (let ((out nil))
      (dolist (f (isa.x86:x86-form-list) (nreverse out))
        (when (x86-register-form-p f)
          (let* ((rs (remove-if-not (lambda (r) (= (third r) 64)) (x86-results f)))
                 (ops (isa.x86:x86f-operands f)))
            (dolist (r rs)
              (when (and (or (x86-implicit-gpr-p (first r)) (> (length rs) 1))
                         (not (free-flags-p (second r))))
                (let ((params (remove-if-not (lambda (o) (mentions-p (second r) (list (first o)))) ops))
                      (implicit (x86-implicit-reads (second r))))
                  (push (list :op (list :out (isa.x86:x86f-name f) (first r))
                              :rkind :i64 :cover-only t
                              :params (append (mapcar #'first params) implicit)
                              :okinds (append (mapcar #'x86-operand-kind params) (mapcar (constantly :i64) implicit))
                              :body (second r))
                        out)))))))))

  ;; ---- divisions: tiles that trap ---------------------------------------------------
  ;; DIV and IDIV raise #DE for a zero divisor or a quotient past the result's width. Their tiles,
  ;; (:div form result), are the quotient (RAX) or the remainder (RDX) of the dividend in RAX by the
  ;; operand, RDX first 0 (an unsigned division) or RAX's sign (a signed one, CQO), with :traps the
  ;; conditions under which the form raises, each (b2i test), written with no division: a zero divisor,
  ;; and for the signed one the only quotient past 64 bits, -2^63 by -1 (|q| <= |RAX| otherwise), which
  ;; X86-DIV-TILES checks against the form's own conditions on samples. They are no tiles of X86-TILES: a
  ;; pair offers them only to a guest instruction with trap conditions of its own (front.lisp,
  ;; *TRAP-GUESTS*, the host's :trap-tiles), whose (:trap) plan holds theirs (X86-TRAP-EXTEND, the
  ;; prover). The divisions are the description's: each form of one 32- or 64-bit register operand that
  ;; reads and writes RDX:RAX and raises (X86-DIV-FORMS-OF), signed or not as its body reads the dividend
  ;; (X86-DIV-SIGNEDNESS), whose conditions are those written here: IDIV r/m32 is not, -2^31 by -1
  ;; raises there, where a guest's 32-bit division wraps (the C bitcode's), and IDIV r/m64 of the
  ;; operands sign-extended never overflows.

  (defun x86-div-forms-of ()
    "((form signedness) ...): the divisions of the forms the build CPU runs and the cost model prices
     (above), by name"
    (loop for f in (sort (copy-list (isa.x86:x86-form-list)) #'string< :key (lambda (f) (symbol-name (isa.x86:x86f-name f))))
          for ops = (isa.x86:x86f-operands f)
          when (and (null (isa.x86:x86f-unread f)) (isa.x86:x86f-body f) (not (isa.x86:x86f-float f))
                    (= (length ops) 1) (eq (second (first ops)) :rm) (eq (third (first ops)) 'isa.x86::gpr)
                    (member (fourth (first ops)) '(32 64))
                    (isa.x86:x86-form-host-p f) (isa.x86::x86-form-cost-units (isa.x86:x86f-name f))
                    (nth-value 1 (symexec-traps (isa.x86:x86f-body f)))
                    (x86-symexec-p f)
                    (let ((c (x86-constraints f)))
                      (and (equal (mapcar #'car (getf c :ins)) '(0 2)) (equal (getf c :outs) '(0 2)))))
            append (let ((signedness (x86-div-signedness f)))
                     (multiple-value-bind (q r traps) (x86-div-tile-results f signedness t)
                       (and q r (not (member :unknown traps))
                            (x86-div-traps-check f traps (x86-div-traps f signedness) t)
                            (list (list (isa.x86:x86f-name f) signedness)))))))

  (defvar *x86-div-tiles* nil "((form list . host features) . the tiles): X86-DIV-TILES' answer")

  (defun x86-div-high-form (op)
    "the name of the form that sets RDX (EDX) before division OP, (:div form result): its step's setup
     (X86-TILE-STEPS: CQO for a signed one, else a register less itself)"
    (isa.x86:x86f-name (cdr (first (getf (first (x86-tile-steps op (x86-tile-of op) #'isa.x86:find-x86-form)) :setup)))))

  (defun x86-div-traps (f signedness)
    "the trap conditions of division form F (above), each (b2i test), with no division: a zero divisor, and
     for a signed one -2^63 by -1"
    (let* ((op (first (isa.x86:x86f-operands f)))
           (w (fourth op))
           (rax (find-symbol "RAX" :isa.x86))
           (d (if (= w 64) (first op) `(wrap ,w ,(first op)))))
      (cons `(b2i (= ,d 0))
            (and (eq signedness :signed)
                 (list `(logand (b2i (= (wrap 64 ,rax) ,(ash 1 63))) (b2i (= (wrap 64 ,d) ,(1- (ash 1 64))))))))))

  (defun x86-div-traps-check (f traps written &optional quiet)
    "an error unless the form's TRAPS (symexec's, X86-DIV-TILE-RESULTS) and the conditions WRITTEN
     (X86-DIV-TRAPS) agree on every pair of *X86-DIV-CHECK-VALUES* as RAX and the operand -> t; QUIET:
     nil where they do not"
    (let* ((rax (find-symbol "RAX" :isa.x86)) (d (first (first (isa.x86:x86f-operands f))))
           (form (lambda (conds)
                   (eval `(function (lambda (,rax ,d) (declare (ignorable ,rax ,d))
                                      (if (or ,@(mapcar (lambda (c) `(/= ,c 0)) conds)) 1 0))))))
           (a (funcall form (mapcar (lambda (tr) `(b2i ,tr)) traps))) (b (funcall form written)))
      (dolist (x *x86-div-check-values*)
        (dolist (y *x86-div-check-values*)
          (let ((x (ldb (byte 64 0) x)) (y (ldb (byte 64 0) y)))
            (unless (= (funcall a x y) (funcall b x y))
              (when quiet (return-from x86-div-traps-check nil))
              (error "the division ~S: its trap conditions ~S give ~D for RAX ~X and operand ~X, the conditions written ~S give ~D"
                     (isa.x86:x86f-name f) traps (funcall a x y) x y written (funcall b x y))))))
      t))

  (defun x86-div-tiles ()
    "the division tiles (above) of the forms the build CPU runs and the cost model prices"
    (let ((key (cons isa.x86::*x86-form-list* (isa.x86:x86-host-features))))
      (unless (equal (car *x86-div-tiles*) key)
        (setq *x86-div-tiles*
              (cons key
                    (loop for (name signedness) in (x86-div-forms-of)
                          for f = (isa.x86:find-x86-form name)
                          append (multiple-value-bind (q r traps) (x86-div-tile-results f signedness)
                                     (when (or (null q) (null r) (member :unknown (list* q r traps))
                                               (mentions-p (list q r traps) '(:unknown)))
                                       (error "the division ~S: no quotient, remainder or trap condition symexec reads (~S ~S ~S)"
                                              name q r traps))
                                     (let ((params (list (find-symbol "RAX" :isa.x86) (first (first (isa.x86:x86f-operands f)))))
                                           (written (x86-div-traps f signedness)))
                                       (x86-div-traps-check f traps written)
                                       (loop for (result body) in (list (list :rax q) (list :rdx r))
                                             collect (list :op (list :div name result) :rkind :i64 :cover-only t
                                                           :params params :okinds '(:i64 :i64)
                                                           :body (simp `(wrap 64 ,body)) :traps written))))))))
      (cdr *x86-div-tiles*)))

  (defun x86-trap-extend (trap effects)
    "TRAP, an instruction's trap conditions or'ed (front.lisp, (:trap)), or'ed with x86's own where its
     EFFECTS ((target . expr) ...) divide a 64-bit signed value: -2^63 by -1, whose quotient IDIV r/m64
     cannot hold (above); the interpreter computes it there"
    (let ((conds nil))
      (labels ((walk (x)
                 (when (consp x)
                   (when (and (member (car x) '(truncate rem)) (= (length x) 3)
                              (consp (second x)) (eq (car (second x)) 'sext) (eql (second (second x)) 64)
                              (consp (third x)) (eq (car (third x)) 'sext) (eql (second (third x)) 64))
                     ;; a product of flags, as the cover reads one (SETE twice and AND)
                     (pushnew `(logand (b2i (= (wrap 64 ,(third (second x))) ,(ash 1 63)))
                                       (b2i (= (wrap 64 ,(third (third x))) ,(1- (ash 1 64)))))
                              conds :test #'equal))
                   (mapc #'walk (cdr x)))))
        (dolist (e effects) (walk (cdr e))))
      (if conds `(logior ,trap ,@(reverse conds)) trap)))

  (defun x86-out-placed-p (tile)
    "does the recompiler's allocator (src/rec/gen.lisp, GEN-STEPS) place TILE, (:out form result), at the
     cost of its form alone: the result in a register the form's encoding does not name, each register
     the form reads that way found in an operand's register instead (the two traded, the result the
     same: MUL's RAX and r/m, X86-STEP-SWAPS), that operand a whole general register (64 bits), nothing
     set up before it. Another :out tile is the search's only (X86-SEARCH-TILES)"
    (let* ((op (getf tile :op))
           (f (isa.x86:find-x86-form (second op)))
           (params (getf tile :params)))
      (and f (x86-symexec-p f)
           (every (lambda (i) (find (symbol-name (cdr i)) params :key #'symbol-name :test #'string=))
                  (getf (x86-constraints f) :ins))
           (let ((steps (x86-tile-steps op tile #'isa.x86:find-x86-form)))
             (and (= (length steps) 1)
                  (let ((s (first steps)))
                    (and (getf s :from) (getf s :ins) (null (getf s :setup))
                         (every (lambda (i)
                                  (let ((o (find (cdr (assoc (car i) (getf s :swap))) (isa.x86:x86f-operands f)
                                                 :key #'first)))
                                    (and o (eq (third o) 'isa.x86::gpr) (eql (fourth o) 64))))
                                (getf s :ins)))))))))

  (defun x86-carry-tiles ()
    "(:cf producer consumer), (:cfout producer consumer) and (:ofout
     producer consumer) tiles, one per meaning"
    (let ((producers nil) (consumers nil) (out nil))
      (dolist (p (remove-if-not #'x86-only-flags-p (isa.x86:x86-form-list)))
        (let ((cf (cdr (find-if #'x86-cf-p (x86-flag-values p) :key #'car))))
          (when (and cf (not (mentions-name-p cf "UNDEFINED")) (not (free-flags-p cf)))
            (push (cons p cf) producers))))
      (dolist (c (isa.x86:x86-form-list))
        (when (x86-register-form-p c)
          (let* ((rs (x86-results c))
                 (v (find-if (lambda (r) (and (= (third r) 64) (not (x86-implicit-gpr-p (first r))))) rs))
                 (cfo (find-if #'x86-cf-p rs :key #'first))
                 (ofo (find-if #'x86-of-p rs :key #'first)))
            (when (and v (= (count-if (lambda (r) (= (third r) 64)) rs) 1)
                       (mentions-name-p (second v) "CF")
                       (not (free-flags-p (subst 0 (find-if #'x86-cf-p (flatten-symbols (second v))) (second v))))
                       (null (x86-implicit-reads (second v))))
              (push (list c (second v) (and cfo (second cfo)) (and ofo (second ofo))) consumers)))))
      (dolist (p (reverse producers) (nreverse out))
        (let* ((pops (isa.x86:x86f-operands (car p)))
               (rename (list (cons (first (first pops)) 'pa) (cons (first (second pops)) 'pb)))
               (cfv (sublis rename (cdr p))))
          (dolist (c (reverse consumers))
            (destructuring-bind (cf ve co oo) c
              (let* ((cops (isa.x86:x86f-operands cf))
                     (put (lambda (e) (search-shape (simp (sublis (list (cons (find-if #'x86-cf-p (flatten-symbols e)) cfv)) e)))))
                     (pkinds (mapcar #'x86-operand-kind pops)))
                (flet ((add (kind e)
                         ;; one tile per meaning and operand kinds (BT with a
                         ;; register or an immediate index are two)
                         (let* ((cparams (remove-if-not (lambda (o) (mentions-p e (list (first o)))) cops))
                                (okinds (append pkinds (mapcar #'x86-operand-kind cparams))))
                           (unless (or (free-flags-p e)
                                       (find-if (lambda (tl) (and (eq (car (getf tl :op)) kind) (equal (getf tl :body) e)
                                                                  (equal (getf tl :okinds) okinds)))
                                                out))
                             (push (list :op (list kind (isa.x86:x86f-name (car p)) (isa.x86:x86f-name cf))
                                         :rkind :i64 :cover-only t
                                         :params (append '(pa pb) (mapcar #'first cparams))
                                         :okinds okinds
                                         :body e)
                                   out)))))
                  (add :cf (funcall put ve))
                  (when co (add :cfout (funcall put co)))
                  (when oo (add :ofout (funcall put oo)))))))))))

  (defun x86-flag-out-tiles ()
    "(:ofout1 form) and (:cfout1 form) tiles: a single flag-producing form
     (ADD, SUB, ...) followed by SETO or SETB and MOVZX r32, r/m8, when the
     flag depends on no input flags"
    (let ((out nil))
      (dolist (f (isa.x86:x86-form-list) (nreverse out))
        (when (x86-register-form-p f)
          (let ((ops (isa.x86:x86f-operands f)))
            (when (<= (length ops) 2)
              (let ((rs (x86-results f)))
                (dolist (pair (list (cons :ofout1 (find-if #'x86-of-p rs :key #'first))
                                    (cons :cfout1 (find-if #'x86-cf-p rs :key #'first))))
                  (let* ((kind (car pair)) (r (cdr pair)) (e (and r (second r))))
                    (when (and e (not (free-flags-p e)) (null (x86-implicit-reads e))
                               (consp e) (member (car e) '(add-overflow sub-overflow carry-out borrow-out)))
                      (let* ((params (remove-if-not (lambda (o) (mentions-p e (list (first o)))) ops))
                             (okinds (mapcar #'x86-operand-kind params))
                             (tile (list :op (list kind (isa.x86:x86f-name f))
                                         :rkind :i64 :cover-only t
                                         :params (mapcar #'first params)
                                         :okinds okinds
                                         :body e))
                             (same (find-if (lambda (tl) (and (eq (car (getf tl :op)) kind)
                                                              (equal (getf tl :body) e)
                                                              (equal (getf tl :okinds) okinds)))
                                            out)))
                        ;; one tile for each flag, body and operand kinds: the cheapest form's (ADD's
                        ;; overflow, not XADD's, which comes first and costs many times more)
                        (cond ((null same) (push tile out))
                              ((< (x86-cost (isa.x86:x86f-name f) nil) (x86-cost (second (getf same :op)) nil))
                               (setq out (substitute tile same out :test #'eq)))))))))))))))

  (defun x86-only-flags-gpr-p (f)
    (and (x86-only-flags-p f)
         (every (lambda (o) (not (eq (x86-operand-kind o) :v128))) (isa.x86:x86f-operands f))))

  (defvar *x86-search-tiles* nil)

  (defun x86-search-tiles ()
    "the tiles for the search only (above)"
    (or *x86-search-tiles* (setq *x86-search-tiles* (remove-if #'x86-out-placed-p (x86-out-tiles)))))

  (defvar *x86-all-tiles* nil
    "(tiles search all by-op): X86-ALL-TILES' list and its tiles by operation, the first of each, kept
     while X86-TILES and X86-SEARCH-TILES are TILES and SEARCH")

  (defun x86-all-tiles-memo ()
    (let ((a (x86-tiles)) (s (x86-search-tiles)) (m *x86-all-tiles*))
      (if (and m (eq (first m) a) (eq (second m) s))
          m
          (let* ((all (append a s)) (by-op (make-hash-table :test 'equal)))
            (dolist (tl (reverse all)) (setf (gethash (getf tl :op) by-op) tl))
            (setq *x86-all-tiles* (list a s all by-op))))))

  (defun x86-all-tiles ()
    "every tile: X86-TILES and X86-SEARCH-TILES, as one list while those are the same: the indices of
     TILES-FOR, EG-TILES-FOR and SYNTH-OP-TILE are kept for the list they last saw"
    (third (x86-all-tiles-memo)))

  (defun x86-tile-of-op (op)
    "the first tile of X86-ALL-TILES whose operation is OP (EQUAL), else the division tile (X86-DIV-TILES),
     nil when none"
    (or (values (gethash op (fourth (x86-all-tiles-memo))))
        (and (consp op) (eq (car op) :div) (find op (x86-div-tiles) :key (lambda (tl) (getf tl :op)) :test #'equal))))

  (defun x86-operand-value (kind x)
    "operand X as an x86 form sees it, for an operand of KIND (PLAN-EXPR's
     OPERAND): a GPR its 64 bits, an XMM its 128 bits, an immediate of w bits
     its low w bits, sign-extended for a :sext operand"
    (cond ((eq kind :i64) `(wrap 64 ,x))
          ((eq kind :k64) `(wrap 64 ,x))
          ((eq kind :v128) `(wrap 128 ,x))
          ((eq kind :space) x)
          ((and (consp kind) (eq (car kind) :imm))
           (if (eq (third kind) :sext)
               `(sext ,(second kind) (wrap ,(second kind) ,x))
               `(wrap ,(second kind) ,x)))
          (t x)))

  ;; The tiles a build's plans use, saved with the plans (the pair's dump,
  ;; cmake/isplans.cmake): the kit's emitters read a tile's operands from
  ;; here instead of making every tile again (the flag pairs' sampling).
  (defvar *x86-plan-tiles* nil "((op . tile) ...) of the plans of this build")

  (defvar *x86-scalar-tiles-by-op* nil
    "(tiles . table): the tiles of the list X86-SCALAR-TILES last gave X86-TILE-OF, by operation")
  (defvar *x86-tiles-by-op* nil
    "(tiles . table): the tiles of the list X86-TILES last gave X86-TILE-OF, by operation")

  (defun x86-tiles-by-op (tiles memo)
    "MEMO when it is the table of TILES, else TILES's table: (TILES . an EQUAL table of each operation's
     first tile), the tile a search of TILES finds"
    (if (and memo (eq (car memo) tiles))
        memo
        (let ((by-op (make-hash-table :test 'equal)))
          (dolist (tl (reverse tiles)) (setf (gethash (getf tl :op) by-op) tl))
          (cons tiles by-op))))

  (defun x86-tile-of (op)
    "the tile named OP (a form name, (:mem name), (:cc producer consumer)): the first of
     *X86-PLAN-TILES*, X86-SCALAR-TILES, then X86-TILES whose operation is OP (EQUAL), from a
     table per list (the search and the emitters ask it at every node)"
    (or (cdr (assoc op *x86-plan-tiles* :test #'equal))
        (values (gethash op (cdr (setq *x86-scalar-tiles-by-op*
                                       (x86-tiles-by-op (x86-scalar-tiles) *x86-scalar-tiles-by-op*)))))
        (values (gethash op (cdr (setq *x86-tiles-by-op* (x86-tiles-by-op (x86-tiles) *x86-tiles-by-op*)))))
        (and (consp op) (eq (car op) :div) (find op (x86-div-tiles) :key (lambda (tl) (getf tl :op)) :test #'equal))))

  (defun x86-plan-ops (plan)
    "the tile names a plan uses"
    (cond ((or (null plan) (member (car plan) '(:leaf :call))) nil)
          ((eq (car plan) :static) (append (x86-plan-ops (third plan)) (x86-plan-ops (fourth plan))))
          (t (cons (second plan) (mapcan #'x86-plan-ops (cddddr plan))))))

  (defun x86-plan-tiles (plans)
    "((op . tile) ...) for every tile PLANS use"
    (let ((ops (remove-duplicates (mapcan #'x86-plan-ops plans) :test #'equal)))
      (mapcar (lambda (op) (cons op (x86-tile-of op))) ops)))

  (defun x86-leaf-p (expr kind leaves)
    (declare (ignore leaves))
    (cond ((eq kind :space) (or (eq expr :wide) (integerp expr)))
          ((eq kind :v128)
           (or (and (consp expr) (member (car expr) '(:reg :slot :rf)) (eql (uwidth expr) 128))
               (static-p expr)))
          ((eq kind :i64)
           (or (and (consp expr) (member (car expr) '(:reg :slot :fpr :rf :call-result))
                    (let ((w (uwidth expr))) (or (null w) (<= w 64))))
               (and (static-p expr)
                    (let ((w (uwidth expr))) (or (null w) (<= w 64))))))
          ((consp kind)
           (and (static-p expr)
                (multiple-value-bind (lo hi) (const-range expr)
                  (and lo
                       (if (eq (third kind) :sext)
                           (and (>= lo (- (ash 1 (1- (second kind))))) (< hi (ash 1 (1- (second kind)))))
                           (and (>= lo 0) (< hi (ash 1 (second kind)))))))))
          (t nil)))

  (defun x86-bind-target (tile var kind sub)
    "a 64-bit GPR holds (wrap 64 SUB), a 128-bit XMM holds (wrap 128 SUB):
     sound when SUB fits or the tile only uses the operand modulo that width;
     a float tile (:finite) holds where its result is no NaN, which only a
     lane cover knows of its operands (X86-VEC-LANE-COVER), so a whole
     register is refused"
    (cond ((eq kind :space) sub)
          ((and (getf tile :finite) (eq kind :v128)) :reject)
          ;; a scalar float tile on general registers (:widths): a double operand only known
          ;; finite, a single never, as X86-FINITE-BIND binds a lane's
          ((and (getf tile :finite) (eq kind :i64) (getf tile :widths))
           (let ((w (nth (position var (getf tile :params)) (getf tile :widths))))
             (cond ((null w) sub)
                   ((and (= w 64) (x86-finite-p sub)) sub)
                   (t :reject))))
          ((eq kind :v128)
           (cond ((let ((w (uwidth sub))) (and w (<= w 128))) sub)
                 ((modular-only-p var (getf tile :body) 128) (simp `(wrap 128 ,sub)))
                 (t :reject)))
          ((consp kind)
           ;; an immediate the tile only uses modulo 2^w (w its width): any
           ;; value, as its low w bits
           (let ((m (modular-width var (getf tile :body))) (w (second kind)))
             (cond ((and m (<= m w) (not (x86-leaf-p sub kind nil)))
                    (simp (if (eq (third kind) :sext) `(sext ,m (wrap ,m ,sub)) `(wrap ,m ,sub))))
                   ;; a zero-extended immediate the tile reads only as (sext w
                   ;; imm) (CMP r/m32, imm32): a negative value is its low w bits
                   ((and (eq (third kind) :zext) (signed-only-p var w (getf tile :body))
                         (static-p sub) (not (x86-leaf-p sub kind nil))
                         (multiple-value-bind (lo hi) (const-range sub)
                           (and lo (>= lo (- (ash 1 (1- w)))) (< hi (ash 1 (1- w))))))
                    `(wrap ,w ,sub))
                   (t sub))))
          ((eq kind :k64)
           (cond ((let ((w (uwidth sub))) (and w (<= w 64))) sub)
                 ((modular-only-p var (getf tile :body) 64) (simp `(wrap 64 ,sub)))
                 ((modular-only-p var (getf tile :body) 16) (simp `(wrap 16 ,sub)))
                 (t :reject)))
          ((not (eq kind :i64)) sub)
          ;; a memory operand's address: 32-bit for flat :mem, up to 64-bit for secondary :smem
          ((eq var 'addr)
           (let ((w (uwidth sub))
                 (lim (if (and (consp (getf tile :op)) (eq (car (getf tile :op)) :smem)) 64 32)))
             (if (and w (<= w lim)) sub :reject)))
          ((let ((w (uwidth sub))) (and w (<= w 64))) sub)
          ((modular-only-p var (getf tile :body)) (simp `(wrap 64 ,sub)))
          ;; a value the tile reads as a signed 64-bit one: the register holds
          ;; its 64-bit pattern ((sext 64 (wrap 64 x)) is (sext 64 x))
          ((and (signed-64-only-p var (getf tile :body))
                (or (not (static-p sub))
                    (multiple-value-bind (lo hi) (const-range sub)
                      (and lo (>= lo (- (ash 1 63))) (< hi (ash 1 63))))))
           (simp `(wrap 64 ,sub)))
          (t :reject)))

  (defun x86-leaf-cost (expr kind)
    "a constant as a register operand is loaded first (MOV r64, imm64 or
     MOVDQU xmm, m128), a state slot or non-GPR register from the state;
     guest GPRs, immediates and memory-space tags are free"
    (cond ((eq kind :v128)
           (if (and (consp expr) (eq (car expr) :reg))
               0
               (x86-cost 'isa.x86::movdqu.xmm.xmm/m128 kind)))
          ((not (eq kind :i64)) 0)
          ((and (consp expr) (member (car expr) '(:reg :call-result))) 0)
          ((and (consp expr) (member (car expr) '(:slot :fpr :rf))) (x86-cost 'isa.x86::mov.r64.r/m64 kind))
          (t (x86-cost 'isa.x86::mov.r64.imm64 kind))))

  (defvar *x86-cost-answers* nil
    "X86-COST's answers, (tables model forms answers): ANSWERS an EQUAL table from an operation and the kind asked
     ((op . kind)) to its price, kept
     while X86-FORM-COST-UNITS' tables (X86-COST-MEMO), the model *COST-CPU* names and the forms (a form defined
     again is pushed on *X86-FORM-LIST*) are those it was computed with")

  (defun x86-cost-answers ()
    (let ((m *x86-cost-answers*) (tables (isa.x86::x86-cost-memo)))
      (if (and m (eq (first m) tables) (eq (second m) *cost-cpu*) (eq (third m) isa.x86::*x86-form-list*))
          (fourth m)
          (fourth (setq *x86-cost-answers*
                        (list tables *cost-cpu* isa.x86::*x86-form-list* (make-hash-table :test 'equal)))))))

  (defparameter *x86-domain-bypass-cycles* 1
    "the latency of moving an xmm value between the integer and the float
     execution domains (Intel's and AMD's optimization manuals: one cycle on
     the cores the cost models describe), which the models do not list")

  (defvar *x86-float-domain* nil "(form-list . table): X86-FLOAT-DOMAIN-P's answers for that form list")

  (defun x86-float-domain-p (op)
    "does OP (a form's name) execute in the float domain: an SSE/AVX form
     named, as the SDM names them, for packed or scalar single or double
     values (ANDPS, XORPD, MOVAPS, SHUFPS, EXTRACTPS ...), not an integer
     one (P...)"
    (and (symbolp op)
         (let ((memo *x86-float-domain*))
           (unless (and memo (eq (car memo) isa.x86::*x86-form-list*))
             (setq memo (setq *x86-float-domain* (cons isa.x86::*x86-form-list* (make-hash-table :test 'eq)))))
           (multiple-value-bind (hit found) (gethash op (cdr memo))
             (if found
                 hit
                 (setf (gethash op (cdr memo)) (x86-float-domain-form-p op)))))))

  (defun x86-float-domain-form-p (op)
    (and (symbolp op)
         (let* ((f (isa.x86:find-x86-form op))
                (m (and f (isa.x86::x86-mnemonic f)))
                (m (if (and m (> (length m) 1) (char= (char m 0) #\v)) (subseq m 1) m))
                (n (length m)))
           (and m (> n 2) (find 'isa.x86::vec (isa.x86:x86f-operands f) :key #'third)
                (char/= (char m 0) #\p)
                (member (subseq m (- n 2)) '("ps" "pd" "ss" "sd") :test #'string=)))))

  (defun x86-xmm-to-gpr-p (op)
    "does OP, (:xmm form), write a general register itself (a conversion to an integer, X86-SCALAR-FLOAT-TILE),
     not an XMM register the emitter copies out?"
    (let ((dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) (isa.x86:x86f-operands (isa.x86:find-x86-form (second op))))))
      (and dest (eq (third dest) 'isa.x86::gpr))))

  (defun x86-cost (op kind)
    "OP's price in the build's cost model (X86-COST-OF), kept (*X86-COST-ANSWERS*) by operation and KIND: the search
     asks it of the same operations over and over. A :out operation's is not kept, since it reads its tile, which
     X86-ALL-TILES makes (the prices it adds are)"
    (if (and (consp op) (eq (car op) :out))
        (x86-cost-of op kind)
        (let ((answers (x86-cost-answers)) (key (cons op kind)))
          (multiple-value-bind (price found) (gethash key answers)
            (if found price (setf (gethash key answers) (x86-cost-of op kind)))))))

  (defun x86-cost-of (op kind)
    "OP's price in the build's cost model, for a result of KIND; a form whose r/m is memory costs a
     load (MOV r64, m64) more, unless it only has a memory form (MOVBE); a
     producer/consumer pair both, and a SETcc its MOVZX; a float-domain form
     where the value is not a float's (KIND not :f32 or :f64), its operands
     and its result integer ones, a bypass cycle (in COST-UNITS, latency
     counts one unit per cycle)"
    (+ (if (and (not (member kind '(:f32 :f64))) (x86-float-domain-p op))
           (round *x86-domain-bypass-cycles*)
           0)
       (x86-cost-0 op)))

  (defun x86-call-cost (fn)
    "price of a call effect FN under the build's CPU cost model"
    (let* ((c (core:find-call fn))
           (nargs (if c (length (core:call-params c)) 0))
           (call-u (or (isa.x86::x86-form-cost-units 'isa.x86::call.r/m64) 1000))
           (push-u (or (isa.x86::x86-form-cost-units 'isa.x86::push.r64) 250))
           (pop-u (or (isa.x86::x86-form-cost-units 'isa.x86::pop.r64) 250))
           (mov-u (or (isa.x86::x86-form-cost-units 'isa.x86::mov.r64.r/m64) 250)))
      (+ call-u (* (+ 2 nargs) (+ push-u pop-u)) (* 2 mov-u)
         (if (and c (core:call-blocks-p c)) 500 0))))

  (defun x86-cost-0 (op)
    (cond
      ((and (consp op) (eq (car op) :call))
       (x86-call-cost (second op)))
      ((and (consp op) (eq (car op) :cc))
       (+ (x86-cost (second op) nil) (x86-cost (third op) nil)
          (let ((m (isa.x86::x86-mnemonic (isa.x86:find-x86-form (third op)))))
            (if (string= (subseq m 0 3) "set") (x86-cost 'isa.x86::movzx.r32.r/m8 nil) 0))))
      ;; a carry pair; its carry out or overflow then SETB or SETO, and MOVZX
      ((and (consp op) (member (car op) '(:cf :cfout :ofout)))
       (+ (x86-cost (second op) nil) (x86-cost (third op) nil)
          (case (car op)
            (:cfout (+ (x86-cost 'isa.x86::setb.r/m8 nil) (x86-cost 'isa.x86::movzx.r32.r/m8 nil)))
            (:ofout (+ (x86-cost 'isa.x86::seto.r/m8 nil) (x86-cost 'isa.x86::movzx.r32.r/m8 nil)))
            (t 0))))
      ;; a single flag-producing form followed by SETB/SETO and MOVZX
      ((and (consp op) (member (car op) '(:cfout1 :ofout1)))
       (+ (x86-cost (second op) nil)
          (x86-cost (if (eq (car op) :cfout1) 'isa.x86::setb.r/m8 'isa.x86::seto.r/m8) nil)
          (x86-cost 'isa.x86::movzx.r32.r/m8 nil)))
      ;; a scalar float form on general registers: a VMOVQ (VMOVD) of each float operand into an
      ;; XMM register and of the result out (x86vec.lisp, X86-SCALAR-GPR-TILES)
      ((and (consp op) (eq (car op) :xmm))
       (let ((tile (x86-tile-of-op op)))
         (+ (x86-cost (second op) nil)
            (loop for w in (getf tile :widths)
                  sum (case w (64 (x86-cost 'isa.x86::vmovq.xmm.r64/m64 nil)) (32 (x86-cost 'isa.x86::vmovd.xmm.r32/m32 nil))
                        (t 0)))
            ;; a conversion to an integer writes the general register itself
            (if (x86-xmm-to-gpr-p op)
                0
                (x86-cost (if (eql (getf tile :rwidth) 32) 'isa.x86::vmovd.r32/m32.xmm 'isa.x86::vmovq.r64/m64.xmm) nil)))))
      ;; MXCSR's flags after a scalar float form (x86flags.lisp)
      ((and (consp op) (eq (car op) :fpflags))
       (x86-fp-flags-cost op))
      ;; a division: the dividend's MOV into RAX, RDX's XOR or CQO, the form, and the result's MOV out
      ((and (consp op) (eq (car op) :div))
       (+ (x86-cost (second op) nil)
          (* 2 (x86-cost 'isa.x86::mov.r64.r/m64 nil))
          (x86-cost (x86-div-high-form op) nil)))
      ;; a result in an implicit register: a MOV into each implicit register
      ;; read and one out of the result's
      ((and (consp op) (eq (car op) :out))
       (let ((tile (x86-tile-of-op op)))
         (+ (x86-cost (second op) nil)
            (* (x86-cost 'isa.x86::mov.r64.r/m64 nil)
               (+ (count-if #'x86-implicit-gpr-p (getf tile :params))
                  (if (x86-implicit-gpr-p (third op)) 1 0))))))
      (t (x86-cost-1 op))))

  (defun x86-cost-1 (op)
    (if (consp op)
        (let* ((f (isa.x86:find-x86-form (second op)))
               (m (find-if #'x86-mem-operand-p (isa.x86:x86f-operands f))))
          (+ (x86-cost (second op) nil)
             (if (eq (third m) 'isa.x86::mem) 0 (x86-cost 'isa.x86::mov.r64.r/m64 nil))))
        (or (isa.x86::x86-form-cost-units op) 1000000)))

  ;; ---- block/DAG MCA plan pricing (src/isel/mca.lisp) ----

  (defvar *x86-mca-enabled* t
    "When nil, X86-PLAN-COST uses the old additive scalar cost (for A/B comparisons).")

  (defvar *x86-mca-memo* nil
    "Cached MCA parameters per cost model and per form, cleared whenever X86-COST-MEMO resets.")

  (defvar *x86-mca-fallback* (make-hash-table :test 'equal)
    "form-name -> count of times MCA could not price it and fell back to scalar cost.")

  (defvar *x86-mca-fallback-models* (make-hash-table :test 'equal)
    "model-name -> count of plans where the model itself lacked MCA parameters.")

  ;; a search in workers (WORKER-MAP) counts the fallbacks of each worker here too
  (pushnew '*x86-mca-fallback* *worker-counts*)
  (pushnew '*x86-mca-fallback-models* *worker-counts*)

  (defun x86-mca-reset-fallback ()
    (clrhash *x86-mca-fallback*)
    (clrhash *x86-mca-fallback-models*)
    t)

  (defvar *x86-mca-noting* nil
    "the notes (form-name . model-name) of each plan price X86-PLAN-COST is
     computing, innermost first: a price found again in its memo notes them again")

  (defun x86-mca-note-fallback (form-name &optional model-name (count 1))
    (when form-name
      (incf (gethash form-name *x86-mca-fallback* 0) count))
    (when model-name
      (incf (gethash model-name *x86-mca-fallback-models* 0) count))
    (dolist (cell *x86-mca-noting*)
      (push (list* form-name model-name count) (car cell))))

  (defun x86-mca-fallback-list ()
    "((form-name . count) ...) sorted by form name."
    (let ((out nil))
      (maphash (lambda (k v) (push (cons k v) out)) *x86-mca-fallback*)
      (sort out #'string< :key (lambda (p) (symbol-name (car p))))))

  (defun x86-mca-fallback-summary (&optional (model *cost-cpu*))
    "-> (values nforms ncalls text): summary of forms that fell back from MCA to scalar cost."
    (let* ((pairs (x86-mca-fallback-list))
           (nforms (length pairs))
           (ncalls (loop for p in pairs sum (cdr p)))
           (models nil))
      (maphash (lambda (k v) (push (cons k v) models)) *x86-mca-fallback-models*)
      (setq models (sort models #'string< :key #'car))
      (values nforms ncalls
              (cond
                ((and (= nforms 0) (null models))
                 (format nil "mca (~(~A~)): 0 forms fell back to scalar cost" model))
                ((null models)
                 (format nil "mca (~(~A~)): ~D form~A fell back to scalar cost (~D call~A): ~{~A~^, ~}"
                         model nforms (if (= nforms 1) "" "s") ncalls (if (= ncalls 1) "" "s")
                         (mapcar (lambda (p) (format nil "~(~A~) (~D)" (car p) (cdr p))) pairs)))
                (t
                 (format nil "mca (~(~A~)): model lacks MCA parameters (~{~A~^, ~}); ~D form~A fell back to scalar cost (~D call~A): ~{~A~^, ~}"
                         model
                         (mapcar (lambda (m) (format nil "~(~A~) (~D plans)" (car m) (cdr m))) models)
                         nforms (if (= nforms 1) "" "s") ncalls (if (= ncalls 1) "" "s")
                         (mapcar (lambda (p) (format nil "~(~A~) (~D)" (car p) (cdr p))) pairs)))))))

  (defun x86-mca-report-fallback (&optional (model *cost-cpu*))
    "Emit a warning whenever any form fell back from MCA to scalar cost (never silent)."
    (multiple-value-bind (nforms ncalls text) (x86-mca-fallback-summary model)
      (declare (ignore ncalls))
      (when (or (> nforms 0) (> (hash-table-count *x86-mca-fallback-models*) 0))
        (warn "~A" text))
      text))

  (defun x86-mca-memo ()
    "Per-cost-memo cache: (cost-memo model-table form-table class-table
     model -> X86-MCA-FORM-TABLE)."
    (let ((cm (isa.x86::x86-cost-memo)))
      (if (and *x86-mca-memo* (eq (first *x86-mca-memo*) cm))
          *x86-mca-memo*
          (setq *x86-mca-memo*
                (list cm (make-hash-table :test 'eq)
                      (make-hash-table :test 'equal) (make-hash-table :test 'equal)
                      (make-hash-table :test 'eq))))))

  (defun x86-model-mca (&optional (model *cost-cpu*))
    "-> (width rob sched nport port-names) for MODEL, or nil when MODEL lacks MCA data."
    (let* ((memo (x86-mca-memo))
           (m (find-cost-model model))
           (mtab (second memo)))
      (multiple-value-bind (hit found) (gethash m mtab)
        (if found
            (and (not (eq hit :none)) hit)
            (let* ((props (costm-props m))
                   (w (getf props :dispatch))
                   (rob (getf props :rob))
                   (sched (getf props :sched))
                   (ports (getf props :ports))
                   (val (and (integerp w) (> w 0)
                             (integerp rob) (> rob 0)
                             (integerp sched) (> sched 0)
                             (consp ports) (<= (length ports) +mca-maxport+)
                             (list w rob sched (length ports) ports))))
              (setf (gethash m mtab) (or val :none))
              val)))))

  (defun x86-mca-entry-from-cost (entry ports-names)
    (when (and entry (numberp (cost-lat entry)) (numberp (cost-rtp entry))
               (integerp (cost-uops entry)) (>= (cost-uops entry) 0))
      (let ((pmask (mca-ports-mask (cost-ports entry) ports-names)))
        (and pmask (list (cost-lat entry) (cost-rtp entry) (cost-uops entry) pmask)))))

  (defun x86-mca-form-entry (form-name &optional (model *cost-cpu*))
    "-> (lat rtp uops port-mask) for FORM-NAME under MODEL, or nil if MCA cannot price it."
    (let ((um (x86-model-mca model)))
      (when um
        (let* ((memo (x86-mca-memo))
               (m (find-cost-model model))
               (ftab (third memo))
               (key (cons form-name m)))
          (multiple-value-bind (hit found) (gethash key ftab)
            (if found
                (and (not (eq hit :none)) hit)
                (multiple-value-bind (entry class width) (isa.x86::x86-form-cost form-name m)
                  (declare (ignore width))
                  (let ((val (and class (x86-mca-entry-from-cost entry (fifth um)))))
                    (setf (gethash key ftab) (or val :none))
                    val))))))))

  (defun x86-mca-form-table (&optional (model *cost-cpu*))
    "MODEL's table of form name -> X86-MCA-FORM-ENTRY (nil included), kept with
     the memo, for a caller that looks up many forms of one model"
    (let* ((memo (x86-mca-memo)) (m (find-cost-model model)) (tabs (fifth memo)))
      (or (gethash m tabs) (setf (gethash m tabs) (make-hash-table :test 'eq)))))

  (defun x86-mca-class-entry (class width &optional (model *cost-cpu*))
    "-> (lat rtp uops port-mask) for CLASS/WIDTH under MODEL, or nil."
    (let ((um (x86-model-mca model)))
      (when um
        (let* ((memo (x86-mca-memo))
               (m (find-cost-model model))
               (ctab (fourth memo))
               (key (list class width m)))
          (multiple-value-bind (hit found) (gethash key ctab)
            (if found
                (and (not (eq hit :none)) hit)
                (let ((val (x86-mca-entry-from-cost (cost-class-entry m class width) (fifth um))))
                  (setf (gethash key ctab) (or val :none))
                  val)))))))

  (defvar *x86-vec-rw* nil "(form-list . table): X86-VEC-RW-P's answers for that form list")

  (defun x86-vec-rw-form-p (op)
    "the place, among the operands of a plan node of OP (its tile's parameters), of the vector register OP
     writes over after reading it (:rw); nil for any other form"
    (let* ((mem (and (consp op) (member (car op) '(:mem :smem))))
           (name (if mem (second op) (and (symbolp op) op)))
           (f (and name (isa.x86:find-x86-form name))))
      (when f
        (let* ((ops (isa.x86:x86f-operands f))
               (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops)))
          (and dest
               (eq (third dest) 'isa.x86::vec)
               (eq (fifth dest) :rw)
               (not (and mem (member :mem (cdddr dest))))
               (let ((tl (x86-tile-of op)))
                 (if tl
                     (position (first dest) (getf tl :params))
                     (and (mentions-p (isa.x86:x86f-body f) (list (first dest))) 0))))))))

  (defun x86-vec-rw-p (op)
    "the place of the vector register OP writes destructively (:rw, read as an input) among a node's operands
     (X86-VEC-RW-FORM-P), or nil"
    (let ((memo *x86-vec-rw*))
      (unless (and memo (eq (car memo) isa.x86::*x86-form-list*))
        (setq memo (setq *x86-vec-rw* (cons isa.x86::*x86-form-list* (make-hash-table :test 'equal)))))
      (multiple-value-bind (hit found) (gethash op (cdr memo))
        (if found
            hit
            (setf (gethash op (cdr memo)) (x86-vec-rw-form-p op))))))

  (defun x86-plan-reads (plans)
    "-> the times a walk of PLANS meets each of their subplans, an EQL table by the ids of PLAN-ID-TABLE (the
     second value: structurally equal subplans have one), a repeated subplan's operands not walked again: as
     the emitter counts the values it computes once and holds in their register (gen.lisp, PATH-USES), its
     static choices' paths not told apart"
    (let ((ids (plan-id-table plans)) (reads (make-hash-table :test 'eql)))
      (labels ((walk (p)
                 (when (consp p)
                   (when (and (= (incf (gethash (gethash p ids) reads 0)) 1)
                              (not (member (car p) '(:leaf :call))))
                     (dolist (c (if (eq (car p) :static) (cddr p) (cddddr p)))
                       (walk c))))))
        (dolist (p plans) (walk p)))
      (values reads ids)))

  (defun x86-vec-copy-p (p reads ids)
    "does form node P copy the operand it writes over before it (MOVDQA, a destructive vector form): only when
     the plan reads that operand again (READS and IDS, X86-PLAN-READS), which the emitter then holds in its
     register (REC-VDEST copies a pinned input). A value read once is a register of its own there, the form's
     destination already: a form's result, or a guest register read into a temporary (vec.lisp); a constant is
     loaded for each form that reads it (gen.lisp's POOL-LEAF-P)"
    (let ((i (x86-vec-rw-p (second p))))
      (and i
           (let ((c (nth i (cddddr p))))
             (and (consp c)
                  (not (and (eq (car c) :leaf) (not (and (consp (second c)) (keywordp (car (second c)))))))
                  (> (gethash (gethash c ids) reads 0) 1))))))

  (defvar *x86-vec-penalties* nil
    "((form-list avx evex) . table): X86-VEC-ENCODING-PENALTY's answers")

  (defun x86-vec-encoding-penalty (op)
    "Prefer EVEX when AVX-512VL is present (32 XMM registers) and VEX over
     legacy SSE when AVX is present (avoids SSE/AVX domain transitions)."
    (let* ((avx (isa.x86:model-has-all 'isa.x86::host '(:avx)))
           (evex (isa.x86:model-has-all 'isa.x86::host '(:avx512f :avx512vl)))
           (memo *x86-vec-penalties*))
      (unless avx
        (return-from x86-vec-encoding-penalty 0))
      (unless (and memo (eq (first (car memo)) isa.x86::*x86-form-list*)
                   (eq (second (car memo)) avx) (eq (third (car memo)) evex))
        (setq memo (setq *x86-vec-penalties*
                         (cons (list isa.x86::*x86-form-list* avx evex)
                               (make-hash-table :test 'equal)))))
      (multiple-value-bind (hit found) (gethash op (cdr memo))
        (if found
            hit
            (setf (gethash op (cdr memo))
                  (let* ((mem (and (consp op) (member (car op) '(:mem :smem))))
                         (name (if mem (second op) (and (symbolp op) op)))
                         (f (and name (isa.x86:find-x86-form name))))
                    (if (and f (x86-vector-form-p f))
                        (let ((e (isa.x86::x86f-enc f)))
                          (+ (if (and (= (isa.x86::x86e isa.x86::vex e) 0)
                                      (= (isa.x86::x86e isa.x86::evex e) 0))
                                 1 0)
                             (if (and evex (= (isa.x86::x86e isa.x86::evex e) 0))
                                 1 0)))
                        0)))))))

  (defun x86-plan-scalar-cost (plan &optional (kind :i64))
    "Additive scalar cost of PLAN using X86-COST and X86-LEAF-COST."
    (multiple-value-bind (reads ids) (x86-plan-reads (list plan))
      (let ((memo (make-hash-table :test 'eq)))
        (labels ((walk (p k)
                   (cond
                     ((null p) 0)
                     ((eq (car p) :leaf) (x86-leaf-cost (second p) k))
                     (t (let ((hit (assoc k (gethash p memo))))
                          (if hit
                              (cdr hit)
                              (let ((v (if (eq (car p) :static)
                                           (max (walk (third p) k) (walk (fourth p) k))
                                           (+ (x86-cost (second p) (third p))
                                              (if (x86-vec-copy-p p reads ids)
                                                  (x86-cost 'isa.x86::movdqa.xmm.xmm/m128 nil)
                                                  0)
                                              (x86-vec-encoding-penalty (second p))
                                              (loop for c in (cddddr p) for ck in (fourth p)
                                                    sum (walk c ck))))))
                                (push (cons k v) (gethash p memo))
                                v)))))))
          (walk plan kind)))))

  (defun x86-note-plan-forms-fallback (plan model-name)
    "Record every x86 form in PLAN as having fallen back because MODEL-NAME lacks MCA."
    (x86-mca-note-fallback nil model-name)
    (when (and plan (not (eq (car plan) :leaf)))
      (let ((seen (make-hash-table :test 'eq))
            (order nil)
            (mult (make-hash-table :test 'eq))
            (form-counts (make-hash-table :test 'eq)))
        (labels ((topo (p)
                   (when (and p (not (eq (car p) :leaf)) (not (gethash p seen)))
                     (setf (gethash p seen) t)
                     (if (eq (car p) :static)
                         (progn (topo (third p)) (topo (fourth p)))
                         (dolist (c (cddddr p)) (topo c)))
                     (push p order)))
                 (note-op (op n)
                   (cond
                     ((symbolp op) (incf (gethash op form-counts 0) n))
                     ((and (consp op) (member (car op) '(:cc :cf :cfout :ofout)))
                      (incf (gethash (second op) form-counts 0) n)
                      (incf (gethash (third op) form-counts 0) n))
                     ((and (consp op) (member (car op) '(:mem :out :xmm :fpflags :div)))
                      (incf (gethash (second op) form-counts 0) n)))))
          (topo plan)
          (setf (gethash plan mult) 1)
          ;; TOPO pushed children before parents, so ORDER already has parents before children
          (dolist (p order)
            (let ((n (gethash p mult 0)))
              (if (eq (car p) :static)
                  (progn (when (third p) (incf (gethash (third p) mult 0) n))
                         (when (fourth p) (incf (gethash (fourth p) mult 0) n)))
                  (progn (note-op (second p) n)
                         (dolist (c (cddddr p))
                           (when c (incf (gethash c mult 0) n)))))))
          (maphash (lambda (op n) (x86-mca-note-fallback op nil n)) form-counts)))))

  (defun x86-pack-deps (ds)
    "Up to 3 non-negative producer indices from DS, padded with -1."
    (let ((live nil))
      (dolist (d ds)
        (when (and (integerp d) (>= d 0))
          (push d live)))
      (setq live (nreverse live))
      (when (> (length live) 3)
        (setq live (nthcdr (- (length live) 3) live)))
      (values (or (first live) -1) (or (second live) -1) (or (third live) -1))))

  (defun x86-pool-leaf-p (p kind)
    "is plan node P of KIND a constant of the block's 128-bit pool: an integer of a lane kind (a lane
     cover's constant, which LANE-PLAN-V128 makes a splat), or a :v128 static leaf (src/rec/gen.lisp's
     POOL-LEAF-P)? The emitter loads each such value once per plan, or reads it where it lies: 16 bytes
     of the block and a load either way"
    (and (consp p) (eq (car p) :leaf)
         (let ((x (second p)))
           (or (and (lane-kind-width kind) (integerp x))
               (and (eq kind :v128)
                    (or (not (and (consp x) (keywordp (car x)))) (eq (car x) :pool)))))))

  (defun x86-plan-pool-leaves (plan kind)
    "the pool constants ((kind . leaf-plan) ...) PLAN of KIND loads, each once: what COVER-WHOLE holds
     (*HELD-LEAVES*) when it covers again"
    (let ((out nil))
      (labels ((walk (p k)
                 (cond ((or (null p) (eq (car p) :call)) nil)
                       ((eq (car p) :leaf) (when (x86-pool-leaf-p p k) (pushnew (cons k p) out :test #'equal)))
                       ((eq (car p) :static) (walk (third p) k) (walk (fourth p) k))
                       (t (loop for c in (cddddr p) for ck in (fourth p) do (walk c ck))))))
        (walk plan kind))
      (nreverse out)))

  (defun x86-plan-lower-mca (plan &optional (kind :i64) (model *cost-cpu*))
    "Lower PLAN to (values insns-list fallback-extra-units) for MCA under MODEL, as the recompiler
     emits it: a subplan it repeats computed once (gen.lisp's WALK-SHARED)"
    (if (null plan)
        (values nil 0)
        (x86-lower-mca (list (cons plan kind)) model t)))

  (defun x86-lower-mca (pairs model share)
    "Lower the plans of PAIRS ((plan . kind) ...), one after another, to
     (values insns-list fallback-extra-units) for MCA under MODEL; SHARE true:
     a form node of kind :i64 or :v128 lowered before on the path is not
     lowered again (gen.lisp computes a repeated subplan once); :EACH, the
     same in each plan of PAIRS, none shared from one plan to the next"
    (let ((*cost-cpu* model)
          (um (x86-model-mca model)))
      (unless um
        (dolist (pk pairs) (x86-note-plan-forms-fallback (car pk) (costm-name (find-cost-model model))))
        (return-from x86-lower-mca (values nil (loop for pk in pairs sum (x86-plan-scalar-cost (car pk) (cdr pk))))))
      (let* ((insns nil) (n 0) (extra 0) (seen (and share (make-hash-table :test 'equal))) (added nil)
             ;; the values the plans read again, which a destructive form copies before writing over one
             (copy-reads (multiple-value-list (x86-plan-reads (mapcar #'car pairs))))
             ;; unshared, a subplan the plan holds more than once is lowered each time it is reached, as a
             ;; tree. Such a subplan (REACH, from one walk of the plans) keeps where its instructions were
             ;; first put; reached again, they are put again with their producers moved and its fallbacks
             ;; noted again, which is what lowering it again gives
             (reach (and (not share)
                         (let ((r (make-hash-table :test 'eq)) (any nil))
                           (labels ((walk (p)
                                      (when (and (consp p) (not (member (car p) '(:leaf :call))))
                                        (if (gethash p r)
                                            (progn (setf (gethash p r) :shared) (setq any t))
                                            (progn (setf (gethash p r) :once)
                                                   (dolist (c (if (eq (car p) :static) (cddr p) (cddddr p)))
                                                     (walk c)))))))
                             (dolist (pk pairs) (walk (car pk))))
                           (and any r))))
             (segs (and reach (make-hash-table :test 'eq)))
             (forms (x86-mca-form-table model)))
        (labels
            ((lower (p k)
               (cond ((and seen (x86-pool-leaf-p p k))
                      ;; a pool constant is loaded once however many forms read it, as the emitter shares it
                      (let ((key (cons k p)))
                        (multiple-value-bind (hit found) (gethash key seen)
                          (if found
                              hit
                              (let ((idx (lower-1 p k)))
                                (push key added)
                                (setf (gethash key seen) idx))))))
                     ((or (null p) (eq (car p) :leaf))
                      (lower-1 p k))
                     ((null seen)
                      (if (and reach (eq (gethash p reach) :shared)) (lower-seg p k) (lower-1 p k)))
                     ;; a value one branch of a static choice computes is not known after the choice
                     ((eq (car p) :static)
                      (let ((mark added))
                        (prog1 (lower-1 p k)
                          (loop until (eq added mark) do (remhash (pop added) seen)))))
                     ((not (member k '(:i64 :v128 :k64))) (lower-1 p k))
                     (t (let ((key (cons k p)))
                          (multiple-value-bind (hit found) (gethash key seen)
                            (if found
                                hit
                                (let ((idx (lower-1 p k)))
                                  (push key added)
                                  (setf (gethash key seen) idx))))))))
             (lower-seg (p k)
               (let ((hit (assoc k (gethash p segs))))
                 (if hit
                     (destructuring-bind (from upto before result dextra . notes) (cdr hit)
                       ;; UPTO down to BEFORE: the subplan's instructions as INSNS held them, the last first
                       (let ((delta (- n from)) (entries nil))
                         (loop for c on upto until (eq c before) do (push (car c) entries))
                         (dolist (e entries)
                           (flet ((move (d)
                                    (cond ((< d 0) -1)
                                          ((< d from)
                                           (error "x86-lower-mca: a subplan's instruction reads instruction ~D, before its own first, ~D: it cannot be put again"
                                                  d from))
                                          (t (+ d delta)))))
                             (push (list (nth 0 e) (nth 1 e) (nth 2 e) (nth 3 e) (move (nth 4 e)) (move (nth 5 e))
                                         (move (nth 6 e)) 0 0 0 nil (nth 11 e))
                                   insns))
                           (incf n))
                         (incf extra dextra)
                         (dolist (note notes) (x86-mca-note-fallback (first note) (second note) (cddr note)))
                         (if (< result 0) result (+ result delta))))
                     (let* ((from n) (before insns) (extra0 extra) (cell (list nil))
                            (r (let ((*x86-mca-noting* (cons cell *x86-mca-noting*))) (lower-1 p k))))
                       (push (list* k from insns before r (- extra extra0) (reverse (car cell)))
                             (gethash p segs))
                       r))))
             (emit-entry (e dep-list &optional (cls 0))
               (multiple-value-bind (d0 d1 d2) (x86-pack-deps dep-list)
                 (push (list (first e) (second e) (third e) (fourth e) d0 d1 d2 0 0 0 nil cls) insns)
                 (prog1 n (incf n))))
             (emit-form (form-name dep-list)
               (let ((e (multiple-value-bind (hit found) (gethash form-name forms)
                          (if found
                              hit
                              (setf (gethash form-name forms) (x86-mca-form-entry form-name model))))))
                 (if e
                     (emit-entry e dep-list (x86-mca-result-class form-name))
                     (progn
                       (x86-mca-note-fallback form-name)
                       (incf extra (x86-cost-1 form-name))
                       -1))))
             (emit-class (class width dep-list fallback-form)
               (let ((e (x86-mca-class-entry class width model)))
                 (if e
                     (emit-entry e dep-list (if (eq class :load) 1 0))
                     (progn
                       (x86-mca-note-fallback fallback-form)
                       (incf extra (x86-cost-1 fallback-form))
                       -1))))
             (copy-dest (p op deps)
               "DEPS, the producers of form node P's operands, with the one OP writes over first copied (MOVDQA)
                where X86-VEC-COPY-P says the plan reads it again"
               (let ((i (and (x86-vec-copy-p p (first copy-reads) (second copy-reads)) (x86-vec-rw-p op))))
                 (if (and i (< i (length deps)))
                     (loop for d in deps for j from 0
                           collect (if (= j i) (emit-form 'isa.x86::movdqa.xmm.xmm/m128 (list d)) d))
                     deps)))
             (lower-1 (p k)
               (cond
                 ((null p) -1)
                 ((eq (car p) :call)
                  (incf extra (x86-call-cost (second p)))
                  -1)
                 ((eq (car p) :leaf)
                  (let ((x (second p)))
                    (cond
                      ;; a pool constant: 16 bytes of the block, which the emitter loads or reads where
                      ;; it lies, priced as that load beside the simulated block (the form that reads it
                      ;; folds it in, so it adds no instruction to the schedule); free where the rest of
                      ;; the plan loads it already (*HELD-LEAVES*, COVER-WHOLE)
                      ((x86-pool-leaf-p p k)
                       (unless (member (cons k p) *held-leaves* :test #'equal)
                         (incf extra (x86-cost-1 'isa.x86::movdqa.xmm.xmm/m128)))
                       -1)
                      ((not (eq k :i64)) -1)
                      ((and (consp x) (member (car x) '(:reg :call-result))) -1)
                      ((and (consp x) (member (car x) '(:slot :fpr)))
                       (emit-form 'isa.x86::mov.r64.r/m64 nil))
                      (t (emit-form 'isa.x86::mov.r64.imm64 nil)))))
                 ((eq (car p) :static)
                  (let ((pa (third p)) (pb (fourth p)))
                    (cond
                      ((null pa) (lower pb k))
                      ((null pb) (lower pa k))
                      ((>= (x86-plan-cost pa k model) (x86-plan-cost pb k model))
                       (lower pa k))
                      (t (lower pb k)))))
                 (t
                  (let* ((op (second p))
                         (rkind (third p))
                         (okinds (fourth p))
                         (children (cddddr p))
                         (cdeps (loop for c in children for ck in okinds collect (lower c ck))))
                    (cond
                      ((and (consp op) (eq (car op) :cc))
                       (let* ((prod (second op))
                              (cons-form (third op))
                              (pidx (emit-form prod (list (first cdeps) (second cdeps)))))
                         (if (= (length children) 2)
                             (let ((qidx (emit-form cons-form (list pidx))))
                               (emit-form 'isa.x86::movzx.r32.r/m8 (list qidx)))
                             (emit-form cons-form (list pidx (third cdeps) (fourth cdeps))))))
                      ;; one form whose carry or overflow is the value (the front's (:cfout1 form)):
                      ;; the form, then SETB or SETO and the MOVZX
                      ((and (consp op) (member (car op) '(:cfout1 :ofout1)))
                       (let* ((qidx (emit-form (second op) cdeps))
                              (sidx (emit-form (if (eq (car op) :cfout1) 'isa.x86::setb.r/m8 'isa.x86::seto.r/m8)
                                               (list qidx))))
                         (emit-form 'isa.x86::movzx.r32.r/m8 (list sidx))))
                      ((and (consp op) (member (car op) '(:cf :cfout :ofout)))
                       (let* ((prod (second op))
                              (cons-form (third op))
                              (pidx (emit-form prod (list (first cdeps) (second cdeps))))
                              (qidx (emit-form cons-form (cons pidx (cddr cdeps)))))
                         (case (car op)
                           (:cf qidx)
                           (:cfout
                            (let ((sidx (emit-form 'isa.x86::setb.r/m8 (list qidx))))
                              (emit-form 'isa.x86::movzx.r32.r/m8 (list sidx))))
                           (:ofout
                            (let ((sidx (emit-form 'isa.x86::seto.r/m8 (list qidx))))
                              (emit-form 'isa.x86::movzx.r32.r/m8 (list sidx)))))))
                      ;; a scalar float form on general registers: each float operand's VMOVQ (VMOVD)
                      ;; into an XMM register, the form, the result's out
                      ((and (consp op) (eq (car op) :xmm))
                       (let* ((tile (x86-tile-of-op op))
                              (mdeps (loop for w in (getf tile :widths) for d in cdeps
                                           collect (case w
                                                     (64 (emit-form 'isa.x86::vmovq.xmm.r64/m64 (list d)))
                                                     (32 (emit-form 'isa.x86::vmovd.xmm.r32/m32 (list d)))
                                                     (t d))))
                              (qidx (emit-form (second op) mdeps)))
                         (if (x86-xmm-to-gpr-p op)
                             qidx
                             (emit-form (if (eql (getf tile :rwidth) 32) 'isa.x86::vmovd.r32/m32.xmm 'isa.x86::vmovq.r64/m64.xmm)
                                        (list qidx)))))
                      ;; MXCSR's flags after a scalar float form (x86flags.lisp)
                      ((and (consp op) (eq (car op) :fpflags))
                       (x86-fp-flags-schedule op cdeps #'emit-form))
                      ;; a division: the dividend into RAX, RDX's XOR or CQO, the form, the result out
                      ((and (consp op) (eq (car op) :div))
                       (let* ((a (emit-form 'isa.x86::mov.r64.r/m64 (list (first cdeps))))
                              (h (emit-form (x86-div-high-form op) (list a)))
                              (q (emit-form (second op) (list a h (second cdeps)))))
                         (emit-form 'isa.x86::mov.r64.r/m64 (list q))))
                      ((and (consp op) (eq (car op) :out))
                       (let* ((form (second op))
                              (reg (third op))
                              (tile (or (x86-tile-of op)
                                        (find op (x86-all-tiles) :key (lambda (x) (getf x :op)) :test #'equal)))
                              (mdeps (loop for param in (getf tile :params)
                                           for d in cdeps
                                           collect (if (x86-implicit-gpr-p param)
                                                       (emit-form 'isa.x86::mov.r64.r/m64 (list d))
                                                       d)))
                              (qidx (emit-form form mdeps)))
                         (if (x86-implicit-gpr-p reg)
                             (emit-form 'isa.x86::mov.r64.r/m64 (list qidx))
                             qidx)))
                      ;; a memory operand, the flat memory's or a declared space's
                      ((and (consp op) (member (car op) '(:mem :smem)))
                       (let* ((form (second op))
                              (f (isa.x86:find-x86-form form))
                              (m (find-if #'x86-mem-operand-p (isa.x86:x86f-operands f)))
                              (nc (length cdeps))
                              (addr-dep (and (> nc 0) (nth (1- nc) cdeps)))
                              (other-deps (if (> nc 1) (subseq cdeps 0 (1- nc)) nil)))
                         (cond
                           ((eq (third m) 'isa.x86::mem)
                            (emit-form form cdeps))
                           ((eq rkind :effect)
                            (if (x86-mca-form-entry form model)
                                (emit-class :store :x cdeps form)
                                (progn
                                  (x86-mca-note-fallback form)
                                  (incf extra (x86-cost-1 op))
                                  -1)))
                           (t
                            (let ((ld (emit-class :load :x (list addr-dep) 'isa.x86::mov.r64.r/m64))
                                  (odeps (copy-dest p op other-deps)))
                              (emit-form form (append odeps (list ld))))))))
                      (t
                       (emit-form op (copy-dest p op cdeps)))))))))
          (dolist (pk pairs)
            (when (eq share :each) (clrhash seen))
            (lower (car pk) (cdr pk)))
          (values (nreverse insns) extra)))))

  (defvar *x86-plan-registers* '(1.0 8 16 7)
    "(spill gpr xmm k): the registers a plan's values get in the MCA price, and
     the cycles of a spill past them (MCA-DAG-COST's REGS). The counts are
     the scratch registers of the x86-64 maps (src/rec/*x86m.lisp: 8 general,
     16 XMM) and the opmask registers k1 to k7. Nil: no register price.")

  (defvar *x86-mca-result-classes* (make-hash-table :test 'eq)
    "X86-MCA-RESULT-CLASS's answers by form name")

  (defun x86-mca-result-class (form-name)
    "the register class of what FORM-NAME writes, for the MCA price of
     register pressure: 1 a general register, 2 an XMM register, 3 an opmask
     register, 0 none (a store, flags only, or an unknown form). The first
     explicit operand that the form writes decides."
    (multiple-value-bind (hit found) (gethash form-name *x86-mca-result-classes*)
      (if found
          hit
          (setf (gethash form-name *x86-mca-result-classes*)
                (let* ((f (isa.x86:find-x86-form form-name))
                       (o (and f (find-if (lambda (o) (member (fifth o) '(:w :rw))) (isa.x86:x86f-operands f)))))
                  (case (and o (third o))
                    (isa.x86::gpr 1)
                    (isa.x86::vec 2)
                    (isa.x86::kreg 3)
                    (t 0)))))))

  (defun x86-writes-block-cost (writes kind-of share &optional (model *cost-cpu*))
    "the simulated block of WRITES' plans ((target . plan) ...) one after
     another, in matcher units (KIND-OF gives a target's kind); SHARE: a
     subplan they repeat lowered once"
    (multiple-value-bind (insns extra)
        (x86-lower-mca (loop for w in writes collect (cons (cdr w) (funcall kind-of (car w)))) model share)
      (if insns
          (let* ((um (x86-model-mca model))
                 (r (mca-dag-cost (first um) (second um) (third um) (fourth um) insns *x86-plan-registers*)))
            (+ (mca-cost-units (first r) (second r) (fifth r)) extra))
          extra)))

  (defun x86-share-saving (writes kind-of)
    "what computing WRITES' repeated subplans once saves past what each write's price saves already
     (X86-PLAN-COST prices a plan with its own repeats once): the simulated block of their plans, each
     shared in itself, less the same block shared from one write to the next; the tile costs of the
     repeated work without a simulated block"
    (if (and *x86-mca-enabled* (x86-model-mca *cost-cpu*))
        (- (x86-writes-block-cost writes kind-of :each) (x86-writes-block-cost writes kind-of t))
        (- (writes-tree-cost writes kind-of) (writes-shared-cost writes kind-of))))

  (defvar *x86-plan-costs* nil
    "(form-list cost-memo table scope): X86-PLAN-COST's prices by (plan kind model
     bypass), each with the fallbacks it noted, for one *PLAN-COST-SCOPE*; the cover
     prices the same candidate plans many times (the SPU's lane covers: 31192 prices of
     6970 plans; fm's search: 18659 prices, 13579 of a plan priced before)")

  (defconstant +x86-plan-memo-entries+ 65536
    "the most entries a plan memo of one scope holds (*X86-PLAN-COSTS*, *X86-PLAN-BLOCKS*,
     *X86-PLAN-NODE-SUMS*): an instruction's search keeps all its candidates (fm's 5080 plans), and
     pricing outside any scope stays bounded")

  (defun x86-plan-cost (plan &optional (kind :i64) (model *cost-cpu*))
    "Whole-plan cost in matcher units under MODEL using block/DAG MCA.
     Falls back per unpriced form (or whole plan if MODEL lacks MCA) to scalar cost."
    (unless *x86-mca-enabled*
      (return-from x86-plan-cost (let ((*cost-cpu* model)) (x86-plan-scalar-cost plan kind))))
    (let ((memo *x86-plan-costs*) (cm (isa.x86::x86-cost-memo)))
      (unless (and memo (eq (first memo) isa.x86::*x86-form-list*) (eq (second memo) cm)
                   (eq (fourth memo) *plan-cost-scope*))
        (setq memo (setq *x86-plan-costs* (list isa.x86::*x86-form-list* cm (make-hash-table :test 'equal)
                                                *plan-cost-scope*))))
      (let ((tab (third memo))
            (key (list plan kind (find-cost-model model) *x86-domain-bypass-cycles* *x86-plan-registers*
                       *held-leaves*)))
        (multiple-value-bind (hit found) (gethash key tab)
          (if found
              (progn (dolist (note (cdr hit))
                       (x86-mca-note-fallback (first note) (second note) (cddr note)))
                     (car hit))
              (let* ((cell (list nil))
                     (price (let ((*x86-mca-noting* (cons cell *x86-mca-noting*)))
                              (x86-plan-cost-1 plan kind model))))
                ;; Bound retained candidate plan trees so single-process searches across
                ;; many instructions do not exhaust CTIL_MAX_CONS: a new scope (the next
                ;; instruction) starts the memo again, and so does a full one
                (when (>= (hash-table-count tab) +x86-plan-memo-entries+)
                  (setq tab (setf (car (cddr memo)) (make-hash-table :test 'equal))))
                (setf (gethash key tab) (cons price (reverse (car cell))))
                price))))))

  (defvar *x86-plan-node-sums* nil
    "(key penalties bypasses): X86-PLAN-EVEX-PENALTY's and X86-PLAN-BYPASS's sum of each plan node (EQ)
     they walked, kept from one plan to the next in one *PLAN-COST-SCOPE*: the cover prices candidates
     that share their operands' subplans, and a node's sum is its own and its operands'. KEY is what the
     sums were made under (the forms, the host's AVX and AVX-512VL, the bypass cycles, the scope)")

  (defun x86-plan-node-sums (which)
    "the table of *X86-PLAN-NODE-SUMS* WHICH (:penalty or :bypass) names, for the forms, the host, the
     bypass cycles and the scope in use"
    (let ((key (list isa.x86::*x86-form-list* (isa.x86:model-has-all 'isa.x86::host '(:avx))
                     (isa.x86:model-has-all 'isa.x86::host '(:avx512f :avx512vl)) *x86-domain-bypass-cycles*
                     *plan-cost-scope*))
          (m *x86-plan-node-sums*))
      (unless (and m (every #'eql key (first m)))
        (setq m (setq *x86-plan-node-sums*
                      (list key (make-hash-table :test 'eq) (make-hash-table :test 'eq)))))
      (let ((cell (if (eq which :penalty) (cdr m) (cddr m))))
        (when (>= (hash-table-count (car cell)) +x86-plan-memo-entries+)
          (setf (car cell) (make-hash-table :test 'eq)))
        (car cell))))

  (defun x86-plan-evex-penalty (plan)
    "Plan encoding tie-breaker: prefer EVEX when AVX-512VL is present and VEX
     over legacy SSE when AVX is present."
    (if (not (isa.x86:model-has-all 'isa.x86::host '(:avx)))
        0
        ;; a subplan the plan holds more than once counts each time, as a tree's walk counts it, but is
        ;; walked once, and once for all the plans that hold it (X86-PLAN-NODE-SUMS)
        (let ((memo (x86-plan-node-sums :penalty)))
          (labels ((walk (p)
                     (cond ((or (null p) (eq (car p) :leaf)) 0)
                           (t (multiple-value-bind (hit found) (gethash p memo)
                                (if found
                                    hit
                                    (setf (gethash p memo)
                                          (if (eq (car p) :static)
                                              (max (walk (third p)) (walk (fourth p)))
                                              (+ (x86-vec-encoding-penalty (second p))
                                                 (loop for c in (cddddr p) sum (walk c)))))))))))
            (walk plan)))))

  (defun x86-plan-cost-1 (plan kind model)
    (let ((*cost-cpu* model))
      (multiple-value-bind (units extra) (x86-plan-block-units plan kind model)
        (if (null units)
            extra
            (+ units extra (x86-plan-bypass plan) (x86-plan-evex-penalty plan))))))

  (defvar *x86-plan-blocks* nil
    "(form-list cost-memo table scope): X86-PLAN-BLOCK-UNITS' answers by X86-PLAN-BLOCK-KEY in one
     *PLAN-COST-SCOPE*, each with the fallbacks its lowering noted (fm's search: 18659 prices, 1978 blocks)")

  (defun x86-plan-block-key (plan)
    "PLAN as its lowering for MCA reads it: a form by what the simulated block takes of it (its MCA entry,
     the class of what it writes, whether a copy of what it writes over comes first: X86-VEC-COPY-P, which
     the plan's other reads decide), so that forms the model prices alike (an instruction's VEX and EVEX
     encodings, which the cover tries one after the other) give one key; a form MCA cannot price (its name
     is noted), a static choice (its branch is chosen by the whole price) and what is no form, as they are"
    (multiple-value-bind (reads ids) (x86-plan-reads (list plan))
      (let ((memo (make-hash-table :test 'eq)))
        (labels ((key (p)
                   (cond ((or (atom p) (member (car p) '(:leaf :call :static))) p)
                         (t (multiple-value-bind (hit found) (gethash p memo)
                              (if found
                                  hit
                                  (setf (gethash p memo)
                                        (let* ((op (second p))
                                               (e (and (symbolp op) (x86-mca-form-entry op))))
                                          (list* :op (if e
                                                         (list :block e (x86-mca-result-class op)
                                                               (and (x86-vec-copy-p p reads ids) t))
                                                         op)
                                                 (third p) (fourth p) (mapcar #'key (cddddr p)))))))))))
          (key plan)))))

  (defun x86-plan-block-units (plan kind model)
    "-> the MCA units of PLAN's simulated block, nil when it has no instruction, and the scalar cost of the
     forms MCA cannot price; the same for each plan of one X86-PLAN-BLOCK-KEY, its fallbacks noted again"
    (let ((memo *x86-plan-blocks*) (cm (isa.x86::x86-cost-memo)))
      (unless (and memo (eq (first memo) isa.x86::*x86-form-list*) (eq (second memo) cm)
                   (eq (fourth memo) *plan-cost-scope*))
        (setq memo (setq *x86-plan-blocks* (list isa.x86::*x86-form-list* cm (make-hash-table :test 'equal)
                                                 *plan-cost-scope*))))
      (let* ((tab (third memo))
             (key (list (x86-plan-block-key plan) kind (find-cost-model model) *x86-plan-registers*
                        *held-leaves*)))
        (multiple-value-bind (hit found) (gethash key tab)
          (if found
              (destructuring-bind (units extra . notes) hit
                (dolist (note notes) (x86-mca-note-fallback (first note) (second note) (cddr note)))
                (values units extra))
              (let ((cell (list nil)) (units nil) (extra 0))
                (let ((*x86-mca-noting* (cons cell *x86-mca-noting*)))
                  (multiple-value-bind (insns ex) (x86-plan-lower-mca plan kind model)
                    (setq extra ex)
                    (when insns
                      (let* ((um (x86-model-mca model))
                             (r (mca-dag-cost (first um) (second um) (third um) (fourth um) insns
                                              *x86-plan-registers*)))
                        (setq units (mca-cost-units (first r) (second r) (fifth r)))))))
                (when (>= (hash-table-count tab) +x86-plan-memo-entries+)
                  (setq tab (setf (car (cddr memo)) (make-hash-table :test 'equal))))
                (setf (gethash key tab) (list* units extra (reverse (car cell))))
                (values units extra)))))))

  (defun x86-plan-bypass (plan)
    "the bypass cycles X86-COST-OF charges PLAN's float-domain forms among
     integer values (a static choice: its dearer branch's), which the
     simulated block, with no execution domains, does not see"
    (let ((memo (x86-plan-node-sums :bypass)))
      (labels ((walk (p)
                 (cond ((or (null p) (member (car p) '(:leaf :call))) 0)
                       (t (multiple-value-bind (hit found) (gethash p memo)
                            (if found
                                hit
                                (setf (gethash p memo)
                                      (if (eq (car p) :static)
                                          (max (walk (third p)) (walk (fourth p)))
                                          (+ (if (and (not (member (third p) '(:f32 :f64)))
                                                      (x86-float-domain-p (second p)))
                                                 (round *x86-domain-bypass-cycles*)
                                                 0)
                                             (loop for c in (cddddr p) sum (walk c)))))))))))
        (walk plan))))

  (defun x86-plan-mca (plan &optional (kind :i64) (model *cost-cpu*))
    "Full cycle-level MCA simulation of PLAN under MODEL.
     -> (values mca-run-result fallback-extra ninsns)."
    (multiple-value-bind (insns extra) (x86-plan-lower-mca plan kind model)
      (let ((um (x86-model-mca model)))
        (values (and um (mca-run (first um) (second um) (third um) (fourth um) insns nil))
                extra (length insns)))))

  (defun x86-writes-mca (writes &optional (model *cost-cpu*))
    "Full cycle-level MCA simulation and DAG cost of a variant's WRITES ((target . plan) ...)
     as one host block. -> (values mca-run-result mca-dag-result fallback-extra ninsns)."
    (let ((um (x86-model-mca model)) (all-insns nil) (extra 0) (offset 0))
      (dolist (w writes)
        (let ((kind (cond ((member (caar w) '(:store :sstore)) :effect)
                          ((eq (caar w) :call) :call)
                          (t :i64))))
          (multiple-value-bind (insns ex) (x86-plan-lower-mca (cdr w) kind model)
            (incf extra ex)
            (dolist (in insns)
              (push (list (nth 0 in) (nth 1 in) (nth 2 in) (nth 3 in)
                          (if (>= (nth 4 in) 0) (+ (nth 4 in) offset) -1)
                          (if (>= (nth 5 in) 0) (+ (nth 5 in) offset) -1)
                          (if (>= (nth 6 in) 0) (+ (nth 6 in) offset) -1))
                    all-insns))
            (incf offset (length insns)))))
      (setq all-insns (nreverse all-insns))
      (if (and um all-insns)
          (values (mca-run (first um) (second um) (third um) (fourth um) all-insns nil)
                  (mca-dag-cost (first um) (second um) (third um) (fourth um) all-insns)
                  extra (length all-insns))
          (values nil nil extra (length all-insns)))))

  (export '(*x86-mca-enabled* x86-model-mca x86-mca-form-entry x86-mca-reset-fallback
            x86-mca-fallback-list x86-mca-fallback-summary x86-mca-report-fallback
            x86-plan-scalar-cost x86-plan-lower-mca x86-plan-cost x86-plan-mca x86-writes-mca))

  ;; the forms whose immediate picks the function they compute, which the cover cannot reach and the
  ;; superoptimizer solves as a hole (port.lisp, PORT-IMM-IMPROVE)
  (defun x86-imm-forms () '(isa.x86::vpternlogd.xmm.xmm.xmm/m128.imm8))

  ;; the host table (tile.lisp): what a pair onto x86-64 binds and emits with
  (define-isel-host :x86
    :tiles x86-tiles :narrow-tiles x86-scalar-tiles :search-tiles x86-all-tiles :leaf-p x86-leaf-p :cost x86-cost
    :alternatives x86-scalar-alternatives :trap-tiles x86-div-tiles :trap-extend x86-trap-extend
    :plan-cost x86-plan-cost :held-leaves x86-plan-pool-leaves :share-saving x86-share-saving :leaf-cost x86-leaf-cost :unify-hook x86-unify-hook :bind-target x86-bind-target
    :operand x86-operand-value :lane-cover x86-vec-lane-cover :imm-forms x86-imm-forms :lane-forms x86-lane-forms
    :lane-form-runs-p x86-lane-form-runs-p
    :memory (:order :le :read le-mem :write le-store :address-width 32 :space-read x86-smem :space-write x86-sstore)
    :emitter (:rec "GEN-EMITTER")))

;; the kit makes these ahead (pair.lisp, cmake/kit.cmake)
(define-host-tiles "x86" dump-x86-tiles)
