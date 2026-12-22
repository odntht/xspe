;;;; a64.lisp - the A64 host layer: src/isa/a64's forms as tiles, derived from its DEFINSN semantics (GUEST-WRITES), for every guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every scalar integer tile is derived automatically by walking (ISA-INSN-LIST 'ISA.A64::A64): for each
;;;; encoding whose fields are integer GPRs and immediates and whose single write is Rd (no other state read or
;;;; written, no :illegal trap), GUEST-WRITES extracts the body directly from src/isa/a64's canonical semantics,
;;;; reading Rn, Rm and Ra as the tile's sources S0, S1 and S2 (and Rd as a tied first source when the body reads
;;;; Rd, as MOVK does). Selector/mode fields (shift/imm6, sh/imm12, hw/imm16, bitfield n/immr/imms, extract n/imms)
;;;; and zero-register aliases (Ra=31, Rn=31 where XZR reads as 0) are specialised purely from each instruction's
;;;; field signature and semantics, never from a hand-written list of mnemonics.
;;;;
;;;; A register is W bits (HOST-GPR-WIDTH 'ISA.A64::A64 = 64), of kind :i64 (tile.lisp: "a GPR"); a 32-bit form
;;;; reads its registers' low halves and writes its result zero-extended, as its body says. The register fields
;;;; are given distinct values below 31 by GUEST-ASSUMPTIONS, so no tile accidentally reads XZR or SP unless
;;;; explicitly specialised to 31 (and SP-using forms like ADD imm are automatically rejected when Rn=31 because
;;;; (:reg 31) remains unbound in the body).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(a64-tiles a64-all-tiles a64-scalar-tiles a64-insn-tiles a64-tile-of))

  (defparameter *a64-source-fields* '(isa.a64::rn isa.a64::rm isa.a64::ra)
    "the register fields a form reads, in the order of the tile's sources")

  (defparameter *a64-int-fields*
    '(isa.a64::rd isa.a64::rn isa.a64::rm isa.a64::ra
      isa.a64::shift isa.a64::imm6 isa.a64::sh isa.a64::imm12
      isa.a64::option isa.a64::imm3 isa.a64::hw isa.a64::imm16
      isa.a64::n isa.a64::immr isa.a64::imms)
    "the encoding fields of A64's scalar integer instructions")

  (defun a64-sym-tree (e)
    "E with its symbols in isa.a64 but the core vocabulary's and CL's (a field expression of a spec)"
    (cond ((consp e) (cons (car e) (mapcar #'a64-sym-tree (cdr e))))
          ((and e (symbolp e) (not (keywordp e))) (intern (symbol-name e) :isa.a64))
          (t e)))

  (defun a64-field-width (insn field)
    (let ((f (find field (insn-fields insn) :key #'first)))
      (unless f (error "a64.lisp: ~S has no field ~S" (insn-name insn) field))
      (third f)))

  (defvar *a64-param-widths* nil "((param . bits) ...): the tile's immediates A64-FOLD knows the width of")

  (defvar *a64-fixed-bits* nil
    "(mask . match) of the encoding A64-FOLD works on: a bit of the word INSN that the encoding fixes is known")

  (defun a64-fold (x)
    "X with every part that reads no source or immediate computed (a fixed field's DecodeBitMasks, a shift's
     amount, a fixed bit of the word), and an IF whose test is then known replaced by its branch"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and *a64-fixed-bits* (eq (car x) 'bit-at) (symbolp (second x)) (string= (symbol-name (second x)) "INSN")
                (integerp (third x)) (logbitp (third x) (car *a64-fixed-bits*)))
           (if (logbitp (third x) (cdr *a64-fixed-bits*)) 1 0))
          ;; a bit past an immediate's width (*A64-PARAM-WIDTHS*), or past the modulus of a MOD by a power of 2
          ((and (eq (car x) 'bit-at) (integerp (third x))
                (let ((v (second x)))
                  (or (and (symbolp v) (let ((b (cdr (assoc v *a64-param-widths*)))) (and b (>= (third x) b))))
                      (and (consp v) (eq (car v) 'mod) (integerp (third v)) (= (logcount (third v)) 1)
                           (>= (third x) (1- (integer-length (third v))))))))
           0)
          ((eq (car x) 'if)
           (let ((test (a64-fold (second x))))
             (cond ((or (eq test t) (integerp test)) (a64-fold (third x)))
                   ((null test) (a64-fold (fourth x)))
                   (t (list 'if test (a64-fold (third x)) (a64-fold (fourth x)))))))
          (t (let ((y (cons (car x) (mapcar #'a64-fold (cdr x)))))
               (if (and (not (free-symbols-p y)) (plain-calls-p y))
                   (let ((v (eval y))) (if (or (integerp v) (eq v t) (null v)) v y))
                   y)))))

  ;; ---- the bodies in the shape the guests' semantics have ------------------------------------------------------
  ;; A form's body is what its encoding's semantics computes, and an alias's encoding computes it in the general
  ;; form's way: LSL #n is UBFM's rotate and mask, SXTW SBFM's mask and sign fill. The cover matches shapes (with
  ;; its rewrites), so these are put in the shapes a guest's semantics uses by exact identities of w-bit values.

  (defun a64-ones (w) (1- (ash 1 w)))

  (defun a64-clean (x)
    "X after one pass of the identities, bottom up"
    (if (or (atom x) (eq (car x) 'quote))
        x
        (let ((x (cons (car x) (mapcar #'a64-clean (cdr x)))))
          (case (car x)
            ;; x << 0 = x
            (ash (if (eql (third x) 0) (second x) x))
            ;; b + ~a + 1 = b - a modulo 2^w (the cover's COMPLEMENT-SECOND-ADD-IS-SUB, tile.lisp): A64's
            ;; AddWithCarry spells SUB so, and the x86-64 tiles and the cover's normal form have (- b a)
            (wrap
             (let ((w (second x)) (e (third x)))
               (or (and (integerp w) (consp e) (eq (car e) '+) (= (length e) 4) (eql (fourth e) 1)
                        (let ((c (third e)))
                          (when (and (consp c) (eq (car c) 'wrap) (integerp (second c)) (>= (second c) w))
                            (setq c (third c)))
                          (and (consp c) (eq (car c) 'lognot) `(wrap ,w (- ,(second e) ,(second c))))))
                   ;; 0 + ~a + 1 = -a modulo 2^w (NEG = SUB Rd, XZR, Rm)
                   (and (integerp w) (consp e) (eq (car e) '+) (= (length e) 3) (eql (third e) 1)
                        (let ((c (second e)))
                          (when (and (consp c) (eq (car c) 'wrap) (integerp (second c)) (>= (second c) w))
                            (setq c (third c)))
                          (and (consp c) (eq (car c) 'lognot) `(wrap ,w (- ,(second c))))))
                   ;; (wrap w (bit-field v 0 k)) = (wrap k v) for 0 < k <= w (unsigned ExtendReg)
                   (and (integerp w) (consp e) (eq (car e) 'bit-field) (= (length e) 4)
                        (eql (third e) 0) (integerp (fourth e)) (> (fourth e) 0) (<= (fourth e) w)
                        `(wrap ,(fourth e) ,(second e)))
                   x)))
            ;; EXTR's rotate: (x >> n) | (x's low n bits << (w - n)) is (rotr w x n), and EXTR's n = 0 case
            ;; (Rm whole) is its value too
            (if
             (let ((c (second x)) (a (third x)) (b (fourth x)))
               (or (and (consp c) (eq (car c) '=) (eql (third c) 0) (consp b) (eq (car b) 'rotr)
                        (equal (fourth b) (second c)) (equal (a64-unwrap a (second b)) (a64-unwrap (third b) (second b)))
                        b)
                   x)))
            (rotr
             ;; rotating right by (w - k) mod w is rotating left by k
             (let ((w (second x)) (n (fourth x)))
               (or (and (consp n) (eq (car n) 'mod) (eql (third n) w) (consp (second n)) (eq (car (second n)) '-)
                        (eql (second (second n)) w) (= (length (second n)) 3)
                        `(rotl ,w ,(third x) ,(third (second n))))
                   x)))
            ;; 0 - x = -x (MNEG = MSUB Rd, Rn, Rm, XZR);
            ;; x - (bit-at(x, k-1) << k) where x = (bit-field v 0 k) is (sext k (wrap k v)) (ExtendReg signed)
            (- (cond ((and (= (length x) 3) (eql (second x) 0)) `(- ,(third x)))
                     ((and (= (length x) 3)
                           (consp (second x)) (eq (car (second x)) 'bit-field)
                           (eql (third (second x)) 0) (integerp (fourth (second x))) (> (fourth (second x)) 0)
                           (consp (third x)) (eq (car (third x)) 'ash) (eql (third (third x)) (fourth (second x)))
                           (consp (second (third x))) (eq (car (second (third x))) 'bit-at)
                           (eql (third (second (third x))) (1- (fourth (second x))))
                           (equal (second (second (third x))) (second x)))
                      `(sext ,(fourth (second x)) (wrap ,(fourth (second x)) ,(second (second x)))))
                     ;; unsigned ExtendReg: (- a (bit-field v 0 k)) -> (- a (wrap k v))
                     ((and (= (length x) 3)
                           (consp (third x)) (eq (car (third x)) 'bit-field)
                           (eql (third (third x)) 0) (integerp (fourth (third x))) (> (fourth (third x)) 0))
                      `(- ,(second x) (wrap ,(fourth (third x)) ,(second (third x)))))
                     (t x)))
            ;; 0 is the unit of + and the ORs; unsigned ExtendReg: (+ a (bit-field v 0 k)) -> (+ a (wrap k v))
            (+ (let ((args (mapcar (lambda (a)
                                     (if (and (consp a) (eq (car a) 'bit-field)
                                              (eql (third a) 0) (integerp (fourth a)) (> (fourth a) 0))
                                         `(wrap ,(fourth a) ,(second a))
                                         a))
                                   (remove 0 (cdr x)))))
                 (cond ((null args) 0) ((null (cdr args)) (car args)) (t (cons '+ args)))))
            (logxor
             (let ((args (remove 0 (cdr x))))
               (cond ((null args) 0) ((null (cdr args)) (car args)) (t (cons 'logxor args)))))
            (logior
             (let ((args (remove 0 (cdr x))))
               (cond ((null args) 0) ((null (cdr args)) (car args))
                     ;; (x >> n) | (x's low n bits << (w - n)), x a w-bit value: rotate right by n
                     ((and (= (length args) 2) (a64-rotr-parts (first args) (second args))))
                     (t (cons (car x) args)))))
            (logand
             (let ((a (second x)) (m (third x)))
               (cond
                 ((member 0 (cdr x)) 0)
                 ((not (and (= (length x) 3) (integerp m))) x)
                 ;; a mask on a select is the select of the masked values
                 ((and (consp a) (eq (car a) 'if))
                  (a64-fold (list 'if (second a) (list 'logand (third a) m) (list 'logand (fourth a) m))))
                 ;; rotate right by r and mask: w = (rotr w x r)'s width
                 ((and (consp a) (eq (car a) 'rotr) (integerp (second a)) (integerp (fourth a)))
                  (let* ((w (second a)) (v (third a)) (r (fourth a)) (n (mod (- w r) w)))
                    (cond ((= m (a64-ones w)) (if (= r 0) `(wrap ,w ,v) a))
                          ;; the high w - n bits: x << n
                          ((and (> n 0) (= m (logand (a64-ones w) (ash (a64-ones w) n)))) `(wrap ,w (ash ,v ,n)))
                          ;; the low w - r bits: x >> r (logical)
                          ((and (> r 0) (= m (a64-ones (- w r)))) `(ash (wrap ,w ,v) ,(- r)))
                          ;; no rotate and the low j bits: x mod 2^j
                          ((and (= r 0) (= m (a64-ones (integer-length m)))) `(wrap ,(integer-length m) ,v))
                          (t x))))
                 ;; the low j bits: x mod 2^j
                 ((and (> m 0) (= m (a64-ones (integer-length m)))) `(wrap ,(integer-length m) ,a))
                 (t x))))
            (t x)))))

  (defun a64-rotr-parts (hi lo)
    "(rotr w x n) when HI is (ash (wrap w x) (- n)) and LO (ash (bit-field (wrap w x) 0 n) (- w n)), else nil"
    (and (consp hi) (eq (car hi) 'ash)
         (or (and (integerp (third hi)) (< (third hi) 0))
             (and (consp (third hi)) (eq (car (third hi)) '-) (= (length (third hi)) 2)))
         (consp (second hi)) (eq (car (second hi)) 'wrap) (integerp (second (second hi)))
         (let* ((w (second (second hi))) (x (third (second hi)))
                (n (if (integerp (third hi)) (- (third hi)) (second (third hi)))))
           (and (consp lo) (eq (car lo) 'ash) (consp (second lo)) (eq (car (second lo)) 'bit-field)
                (equal (a64-unwrap (second (second lo)) w) (a64-unwrap x w)) (eql (third (second lo)) 0)
                (equal (fourth (second lo)) n)
                (if (integerp n) (eql (third lo) (- w n)) (equal (third lo) `(- ,w ,n)))
                `(rotr ,w ,x ,n)))))

  (defun a64-unwrap (x k)
    "X without the wraps of K bits or more around it: their value's low K bits are X's"
    (loop while (and (consp x) (eq (car x) 'wrap) (integerp (second x)) (>= (second x) k)) do (setq x (third x)))
    x)

  (defun a64-sign-fill (x)
    "X with SBFM's sign fill in its guest shape: (logior (if (= (bit-at v b) 1) H 0) L), H the bits above L, is
     the sign extension of L's top bit, read from v: (sext k (wrap k v)) when L is (wrap k v), the arithmetic
     shift (ash (sext w v) -n) when L is (ash (wrap w v) -n), each wrapped to the register's W"
    (if (or (atom x) (eq (car x) 'quote))
        x
        (let ((x (cons (car x) (mapcar #'a64-sign-fill (cdr x)))))
          (or (and (eq (car x) 'logior) (= (length x) 3)
                   (let ((sel (second x)) (low (third x)))
                     (and (consp sel) (eq (car sel) 'if) (eql (fourth sel) 0) (integerp (third sel))
                          (consp (second sel)) (eq (car (second sel)) '=) (eql (third (second sel)) 1)
                          (consp (second (second sel))) (eq (car (second (second sel))) 'bit-at)
                          (let* ((bit (second (second sel))) (v (second bit)) (b (third bit)) (h (third sel))
                                 (w (integer-length h)))
                            (setq v (a64-unwrap v (1+ b)))
                            (cond
                              ;; (wrap k v), H the bits k .. w-1, b = k - 1
                              ((and (consp low) (eq (car low) 'wrap) (equal (a64-unwrap (third low) (second low)) v)
                                    (= b (1- (second low))) (= h (logand (a64-ones w) (ash (a64-ones w) (second low)))))
                               `(wrap ,w (sext ,(second low) (wrap ,(second low) ,v))))
                              ;; (ash (wrap w v) -n), H the top n bits, b = w - 1
                              ((and (consp low) (eq (car low) 'ash) (integerp (third low)) (< (third low) 0)
                                    (consp (second low)) (eq (car (second low)) 'wrap) (= (second (second low)) w)
                                    (equal (a64-unwrap (third (second low)) w) v) (= b (1- w))
                                    (= h (logand (a64-ones w) (ash (a64-ones w) (+ w (third low))))))
                               `(wrap ,w (ash (sext ,w (wrap ,w ,v)) ,(third low))))
                              (t nil))))))
              x))))

  (defun a64-normal (x)
    "X folded, cleaned until nothing changes, and its sign fills put in their guest shape"
    (let ((y (a64-fold x)))
      (loop for z = (a64-fold (a64-clean y)) until (equal z y) do (setq y z))
      (a64-sign-fill y)))

  (defun a64-amount-shape (x params)
    "X with a register shift amount in the guests' shape: (mod p 2^k) or (wrap 5/6 p) of a param is
     (bit-field p 0 k), as the fronts spell a shift by a register's low bits; and a param shifted right,
     already within 64 bits, loses LSRV's wrap"
    (cond ((atom x) x)
          ((or (and (eq (car x) 'mod) (member (second x) params) (integerp (third x)) (> (third x) 1)
                    (= (logcount (third x)) 1))
               (and (eq (car x) 'wrap) (= (length x) 3) (member (third x) params) (member (second x) '(5 6))))
           (let ((k (if (eq (car x) 'mod) (1- (integer-length (third x))) (second x)))
                 (p (if (eq (car x) 'mod) (second x) (third x))))
             `(bit-field ,p 0 ,k)))
          ((and (eq (car x) 'wrap) (eql (second x) 64) (consp (third x)) (eq (car (third x)) 'ash)
                (member (second (third x)) params) (consp (third (third x))) (eq (car (third (third x))) '-))
           (a64-amount-shape (third x) params))
          (t (cons (car x) (mapcar (lambda (y) (a64-amount-shape y params)) (cdr x))))))

  ;; ---- deriving scalar integer tiles directly from src/isa/a64 DEFINSNs ---------------------------------------

  (defun a64-body-closed-p (x)
    "T when X references no leftover guest state (:reg/:rf/:slot/:effect), :unknown, or ISA.A64 field symbol"
    (cond ((null x) t)
          ((eq x :unknown) nil)
          ((symbolp x) (not (eq (symbol-package x) (find-package :isa.a64))))
          ((atom x) t)
          ((eq (car x) 'quote) t)
          ((member (car x) '(:reg :rf :slot :effect raise mem-read mem-write wmem-read wmem-write)) nil)
          (t (every #'a64-body-closed-p (cdr x)))))

  (defun a64-build-tile (op insn fixed0 imms0 &key same bits widths exprs)
    "Derive one A64 tile from DEFINSN INSN with FIXED0 fixed fields and IMMS0 immediate fields, or nil when the
     specialisation raises a trap, does not write solely (:reg rd), or reads unmodelled state. Tied Rd (MOVK) is
     detected automatically whenever the body reads (:reg rd)."
    (flet ((a64-sym (f) (intern (symbol-name f) :isa.a64)))
      (let* ((fixed (loop for (f . v) in fixed0 collect (cons (a64-sym f) v)))
             (imms (mapcar #'a64-sym imms0))
             (widths (loop for (f . b) in widths collect (cons (a64-sym f) b)))
             (exprs (loop for (f . e) in exprs collect (cons (a64-sym f) (a64-sym-tree e))))
             (same (mapcar #'a64-sym same))
             (base0 (remove-if (lambda (a) (or (assoc (car a) fixed) (assoc (car a) exprs))) (guest-assumptions insn)))
             (base (if same
                       (let ((v (cdr (assoc (first same) base0))))
                         (loop for a in base0 collect (if (member (car a) (rest same)) (cons (car a) v) a)))
                       base0))
             (assume (append fixed base))
             (*a64-fixed-bits* (cons (logior (insn-mask insn) (loop for (b . v) in bits sum (ash 1 b)))
                                     (logior (logandc2 (insn-match insn) (loop for (b . v) in bits sum (ash 1 b)))
                                             (loop for (b . v) in bits sum (ash v b))))))
        (multiple-value-bind (w0 traps) (tile-writes insn assume)
          (let* ((writes (latest-writes w0))
                 (w (and (= (length writes) 1) (equal (caar writes) '(:reg isa.a64::rd)) (first writes))))
            (when (and w (not (eq (cdr w) :unknown))
                       (not (reads-other-state-p (cdr w) 'isa.a64::a64)))
              ;; check whether any trap survives folding under the fixed bits and parameter widths
              (let* ((rhs (cdr w))
                     (tied (tree-has '(:reg isa.a64::rd) rhs))
                     (regs (append (when tied '(isa.a64::rd))
                                   (loop for f in *a64-source-fields*
                                         when (and (assoc f base) (not (assoc f fixed)) (not (member f (rest same)))
                                                   (or (tree-has (list :reg f) rhs)
                                                       (some (lambda (sf) (tree-has (list :reg sf) rhs)) (rest same))))
                                           collect f)))
                     (params (loop for i below (+ (length regs) (length imms))
                                   collect (intern (format nil "S~D" i) :isel)))
                     (sub (append (loop for f in regs for p in params collect (cons (list :reg f) p))
                                  (loop for f in (rest same)
                                        collect (cons (list :reg f) (second (assoc (first same) (mapcar #'list regs params)))))
                                  (loop for f in imms for p in (nthcdr (length regs) params) collect (cons f p))))
                     (computed (loop for (f . e) in exprs collect (cons f (sublis sub e :test #'equal))))
                     (full-sub (append sub computed fixed))
                     (*a64-param-widths* (loop for f in imms for p in (nthcdr (length regs) params)
                                               collect (cons p (or (cdr (assoc f widths)) (a64-field-width insn f)))))
                     (live-traps (remove nil (mapcar (lambda (tr) (a64-fold (let-inline (sublis full-sub tr :test #'equal))))
                                                     traps))))
                (when (null live-traps)
                  (let* ((raw (let-inline (sublis full-sub rhs :test #'equal)))
                         (folded-raw (a64-fold raw))
                         (body (let ((*uwidth-leaf* (lambda (x) (and (member x params) 64))))
                                 (a64-amount-shape (simp (strip-operand-wraps (simp (a64-normal raw)) params)) params))))
                    (when (a64-body-closed-p body)
                      (list :op op :rkind :i64 :params params :tied (and tied 0)
                            :okinds (append (loop repeat (length regs) collect :i64)
                                            (loop for f in imms
                                                  collect (list :imm (or (cdr (assoc f widths)) (a64-field-width insn f)) :zext)))
                            :body body :raw folded-raw
                            :insn (insn-name insn) :fixed fixed :fields (append regs imms)
                            :same same :bits bits :exprs exprs)))))))))))

  (defun a64-free-bits (insn)
    "bit positions 0..31 of INSN that are neither fixed by INSN-MASK nor covered by any field"
    (loop for b below 32
          unless (or (logbitp b (insn-mask insn))
                     (some (lambda (f) (and (>= b (second f)) (< b (+ (second f) (third f)))))
                           (insn-fields insn)))
            collect b))

  (defun a64-bit-claimed-p (insn b v all-insns)
    "T when another DEFINSN in ALL-INSNS fixes bit B to V and is strictly more specific than INSN"
    (let ((m (insn-mask insn)) (k (insn-match insn)))
      (some (lambda (o)
              (and (not (eq o insn))
                   (logbitp b (insn-mask o))
                   (= (if (logbitp b (insn-match o)) 1 0) v)
                   (= (logand (insn-mask o) m) m)
                   (= (logand (insn-match o) m) k)))
            all-insns)))

  (defun a64-resolve-bits (insn all-insns)
    "list of valid ((bit . val) ...) assignments for INSN's unfixed encoding bits (usually '(nil))"
    (let ((fb (a64-free-bits insn)))
      (if (null fb)
          (list nil)
          (if (> (length fb) 2)
              nil
              (labels ((walk (rest acc)
                         (if (null rest)
                             (list (nreverse acc))
                             (let ((b (car rest)))
                               (append (unless (a64-bit-claimed-p insn b 0 all-insns)
                                         (walk (cdr rest) (cons (cons b 0) acc)))
                                       (unless (a64-bit-claimed-p insn b 1 all-insns)
                                         (walk (cdr rest) (cons (cons b 1) acc))))))))
                (walk fb nil))))))

  (defun a64-op-name (insn &optional suffix)
    (let ((base (string-downcase (symbol-name (insn-name insn)))))
      (if suffix (format nil "~A/~A" base suffix) base)))

  (defun a64-has-fields-p (fset want)
    (and (= (length fset) (length want))
         (every (lambda (f) (member f fset)) want)))

  (defun a64-clean-shift-body-p (body)
    "T when BODY is a pure shift without residual IF or BIT-AT (excludes SBFIZ from UBFM's LSL sweep)"
    (not (or (tree-has 'if body) (tree-has 'bit-at body))))

  (defun a64-trivial-unary-p (body params)
    "T when a zero-register unary specialisation collapses to a constant or an identity pass-through"
    (or (integerp body)
        (member body params)
        (and (consp body) (eq (car body) 'wrap) (member (third body) params))))

  (defun a64-derive-insn (insn all-insns)
    "Derive all scalar integer tiles for DEFINSN INSN from its field signature and GUEST-WRITES semantics"
    (let* ((fields (insn-fields insn))
           (fnames (mapcar #'first fields)))
      (when (and (insn-body insn)
                 (member 'isa.a64::rd fnames)
                 (every (lambda (f) (member f *a64-int-fields*)) fnames))
        (let* ((imm-fields (remove-if (lambda (f) (member f '(isa.a64::rd isa.a64::rn isa.a64::rm isa.a64::ra))) fnames))
               (bit-choices (a64-resolve-bits insn all-insns))
               (out nil))
          (flet ((emit (tl) (when tl (push tl out))))
            (dolist (bits bit-choices)
              (cond
                ;; Pure register-to-register forms: (rn rd), (rm rn rd), (rm ra rn rd)
                ((null imm-fields)
                 (emit (a64-build-tile (a64-op-name insn) insn nil nil :bits bits))
                 (when (member 'isa.a64::ra fnames)
                   (emit (a64-build-tile (a64-op-name insn "ra31") insn '((ra . 31)) nil :bits bits))))

                ;; Shifted-register ALU: (shift imm6) -> unshifted base + unary XZR (NEG, MVN)
                ((a64-has-fields-p imm-fields '(isa.a64::shift isa.a64::imm6))
                 (emit (a64-build-tile (a64-op-name insn) insn '((shift . 0) (imm6 . 0)) nil :bits bits))
                 (when (member 'isa.a64::rn fnames)
                   (let ((u (a64-build-tile (a64-op-name insn "rn31") insn '((shift . 0) (imm6 . 0) (rn . 31)) nil :bits bits)))
                     (when (and u (not (a64-trivial-unary-p (getf u :body) (getf u :params))))
                       (emit u)))))

                ;; Extended-register add/sub: (option imm3) -> imm3=0 across all 8 extend modes (UXTB..SXTX)
                ((a64-has-fields-p imm-fields '(isa.a64::option isa.a64::imm3))
                 (dotimes (opt 8)
                   (emit (a64-build-tile (a64-op-name insn (format nil "opt~D" opt)) insn
                                         `((option . ,opt) (imm3 . 0)) nil :bits bits))))

                ;; Immediate add/sub: (sh imm12) -> sh=0 with 12-bit unsigned immediate
                ((a64-has-fields-p imm-fields '(isa.a64::sh isa.a64::imm12))
                 (emit (a64-build-tile (a64-op-name insn) insn '((sh . 0)) '(imm12) :bits bits)))

                ;; Wide moves: (hw imm16) -> each legal halfword slot hw in 0..3 (MOVK auto-detects :tied)
                ((a64-has-fields-p imm-fields '(isa.a64::hw isa.a64::imm16))
                 (dotimes (hw 4)
                   (emit (a64-build-tile (a64-op-name insn (format nil "hw~D" hw)) insn `((hw . ,hw)) '(imm16) :bits bits))))

                ;; Bitfields: (n immr imms) -> probe legal N (0=32-bit, 1=64-bit); skip logical-imm and tied BFM
                ;; automatically via semantics (imms = w - 1 is :illegal for DecodeBitMasks logical immediates)
                ((a64-has-fields-p imm-fields '(isa.a64::n isa.a64::immr isa.a64::imms))
                 (dolist (nb '(1 0))
                   (let* ((w (if (= nb 1) 64 32))
                          (probe (a64-build-tile (a64-op-name insn "probe") insn `((n . ,nb) (immr . 1) (imms . ,(1- w))) nil :bits bits)))
                     (when (and probe (not (getf probe :tied)))
                       ;; Zero/sign extensions (immr = 0, imms = 7, 15, 31 below w - 1)
                       (dolist (imms '(7 15 31))
                         (when (< imms (1- w))
                           (emit (a64-build-tile (a64-op-name insn (format nil "ext~D" (1+ imms))) insn
                                                 `((n . ,nb) (immr . 0) (imms . ,imms)) nil :bits bits))))
                       ;; Immediate right shifts (imms = w - 1, immr = 1..w-1): LSR (UBFM), ASR (SBFM)
                       (loop for k from 1 below w
                             do (emit (a64-build-tile (a64-op-name insn (format nil "shr~D" k)) insn
                                                      `((n . ,nb) (immr . ,k) (imms . ,(1- w))) nil :bits bits)))
                       ;; Immediate left shifts (immr = -k mod w, imms = w - 1 - k): LSL (UBFM)
                       (loop for k from 1 below w
                             for tl = (a64-build-tile (a64-op-name insn (format nil "shl~D" k)) insn
                                                      `((n . ,nb) (immr . ,(mod (- k) w)) (imms . ,(- w 1 k))) nil :bits bits)
                             when (and tl (a64-clean-shift-body-p (getf tl :body)))
                               do (emit tl))))))

                ;; Extract: (n imms) with rn and rm -> aliased Rn=Rm yields ROR #imm and ROL #imm
                ((and (a64-has-fields-p imm-fields '(isa.a64::n isa.a64::imms))
                      (member 'isa.a64::rn fnames) (member 'isa.a64::rm fnames))
                 (dolist (nb '(1 0))
                   (let* ((w (if (= nb 1) 64 32))
                          (wb (if (= nb 1) 6 5))
                          (ror (a64-build-tile (a64-op-name insn "ror") insn `((n . ,nb)) '(imms)
                                               :same '(rn rm) :widths `((imms . ,wb)) :bits bits)))
                     (when ror
                       (emit ror)
                       (emit (a64-build-tile (a64-op-name insn "rol") insn `((n . ,nb)) '(k)
                                             :same '(rn rm) :widths `((k . ,wb))
                                             :exprs `((imms . (mod (- ,w k) ,w))) :bits bits)))))))))
          (nreverse out)))))

  (defun a64-insn-tiles (&optional (isa 'isa.a64::a64))
    "Every scalar integer tile derived from ISA's DEFINSN descriptions, deduplicated by (body . okinds)"
    (let* ((insns (isa-insn-list isa))
           (best (make-hash-table :test #'equal))
           (order nil))
      (dolist (i insns)
        (dolist (tl (a64-derive-insn i insns))
          (let* ((key (cons (getf tl :body) (getf tl :okinds)))
                 (old (gethash key best))
                 (c (a64-form-units (getf tl :insn))))
            (cond ((null old)
                   (setf (gethash key best) (cons c tl))
                   (push key order))
                  ((< c (car old))
                   (setf (gethash key best) (cons c tl)))))))
      (loop for key in (nreverse order) collect (cdr (gethash key best)))))

  ;; ---- comparisons: derived from NZCV-writing DEFINSNs + CSINC/CSEL semantics --------------------------------
  ;; Walk (ISA-INSN-LIST 'ISA.A64::A64) to discover flag-setting producers (SUBS/ANDS with Rd=31 writing only
  ;; NZCV) and conditional consumers (CSINC/CSEL reading NZCV via CONDITION-HOLDS), then match each (producer,
  ;; cond-code) against CC-CANDIDATES by evaluating their derived GUEST-WRITES semantics on edge/random values.

  (defparameter *a64-cond-names*
    #(eq ne hs lo mi pl vs vc hi ls ge lt gt le)
    "architectural A64 4-bit condition code mnemonics for cond 0..13 (for readable :op names)")

  (defparameter *a64-nzcv-flag-sub*
    '(((:flag isa.a64::nzcv isa.a64::n) . (bit-at nzcv 3))
      ((:flag isa.a64::nzcv isa.a64::z) . (bit-at nzcv 2))
      ((:flag isa.a64::nzcv isa.a64::c) . (bit-at nzcv 1))
      ((:flag isa.a64::nzcv isa.a64::v) . (bit-at nzcv 0))
      ((:rf isa.a64::nzcv) . nzcv))
    "map A64 NZCV flag/register reads to bit extracts of a 4-bit NZCV value (N=3 Z=2 C=1 V=0)")

  (defun a64-extract-nzcv-write (writes)
    "If WRITES writes only NZCV (either as whole (:rf nzcv) or as all 4 (:flag nzcv {n,z,c,v})),
     return a 4-bit expression (N<<3 | Z<<2 | C<<1 | V), else nil."
    (cond
      ((and (= (length writes) 1)
            (equal (caar writes) '(:place (:rf isa.a64::nzcv)))
            (not (eq (cdar writes) :unknown)))
       (cdar writes))
      ((= (length writes) 4)
       (let ((n (cdr (assoc '(:place (:flag isa.a64::nzcv isa.a64::n)) writes :test #'equal)))
             (z (cdr (assoc '(:place (:flag isa.a64::nzcv isa.a64::z)) writes :test #'equal)))
             (c (cdr (assoc '(:place (:flag isa.a64::nzcv isa.a64::c)) writes :test #'equal)))
             (v (cdr (assoc '(:place (:flag isa.a64::nzcv isa.a64::v)) writes :test #'equal))))
         (when (and n z c v (not (member :unknown (list n z c v))))
           `(logior (ash (wrap 1 ,n) 3) (ash (wrap 1 ,z) 2) (ash (wrap 1 ,c) 1) (wrap 1 ,v)))))))

  (defun a64-derive-cc-consumers (&optional (isa 'isa.a64::a64))
    "Derive (values cset-insn csel-insn cond-preds) from ISA's 64-bit conditional-select DEFINSNs,
     where COND-PREDS is ((code . pred-expr) ...) over NZCV for cond 0..13."
    (let ((cset-insn nil) (csel-insn nil) (cond-preds nil)
          (reg-sub (append '(((:reg isa.a64::rn) . s0) ((:reg isa.a64::rm) . s1)) *a64-nzcv-flag-sub*)))
      (dolist (i (isa-insn-list isa))
        (let ((fnames (mapcar #'first (insn-fields i))))
          (when (and (insn-body i)
                     (a64-has-fields-p fnames '(isa.a64::rd isa.a64::rn isa.a64::rm cond)))
            ;; Probe cond=0 with distinct regs to distinguish 64-bit CSEL vs CSINC
            (let* ((base (remove-if (lambda (a) (eq (car a) 'cond)) (guest-assumptions i)))
                   (writes (latest-writes (guest-writes i (cons '(cond . 0) base))))
                   (w (and (= (length writes) 1) (equal (caar writes) '(:reg isa.a64::rd)) (cdr (first writes)))))
              (when (and w (tree-has 'isa.a64::nzcv w))
                (let* ((rhs (a64-fold (let-inline (sublis reg-sub w :test #'equal))))
                       (fn (eval `(function (lambda (nzcv s0 s1) ,rhs))))
                       (hi #x123456789ABCDEF0) (lo #x0FEDCBA987654321))
                  ;; 64-bit CSEL: Z=1 (nzcv=4) selects s0, Z=0 (nzcv=0) selects s1
                  (when (and (null csel-insn)
                             (eql (funcall fn 4 hi lo) hi)
                             (eql (funcall fn 0 hi lo) lo))
                    (setq csel-insn i))
                  ;; 64-bit CSINC (CSET): Z=1 selects s0, Z=0 selects (s1 + 1)
                  (when (and (null cset-insn)
                             (eql (funcall fn 4 hi lo) hi)
                             (eql (funcall fn 0 hi lo) (wrap 64 (1+ lo))))
                    (setq cset-insn i))))))))
      (when csel-insn
        (let ((base (remove-if (lambda (a) (eq (car a) 'cond)) (guest-assumptions csel-insn))))
          (dotimes (code 14)
            (let* ((writes (latest-writes (guest-writes csel-insn (cons (cons 'cond code) base))))
                   (rhs (a64-fold (let-inline (sublis reg-sub (cdr (first writes)) :test #'equal)))))
              ;; CSEL body is (if pred s0 s1), possibly wrapped to 64 bits
              (let ((body (a64-unwrap rhs 64)))
                (when (and (consp body) (eq (car body) 'if) (= (length body) 4)
                           (eq (a64-unwrap (third body) 64) 's0)
                           (eq (a64-unwrap (fourth body) 64) 's1))
                  (push (cons code (second body)) cond-preds)))))))
      (values (and cset-insn (insn-name cset-insn))
              (and csel-insn (insn-name csel-insn))
              (nreverse cond-preds))))

  (defun a64-cc-samples (w imm-p)
    "Deterministic edge + pseudo-random (pa . pb) pairs at width W for matching CC-CANDIDATES"
    (let* ((mask (1- (ash 1 w)))
           (bmask (if imm-p #xFFF mask))
           (edge (list 0 1 2 3 7 15 #xFF #xFFF
                       (1- (ash 1 (1- w))) (ash 1 (1- w)) (1+ (ash 1 (1- w)))
                       (logand (- 2) mask) mask))
           (xs (remove-duplicates (mapcar (lambda (v) (logand v mask)) edge)))
           (ys (remove-duplicates (mapcar (lambda (v) (logand v bmask)) edge)))
           (pairs nil))
      (dolist (a xs) (dolist (b ys) (push (cons a b) pairs)))
      (let ((s 1))
        (dotimes (k 48)
          (setq s (logand (+ (* s 6364136223846793005) 1442695040888963407) #xFFFFFFFFFFFFFFFF))
          (let ((a (logand s mask)))
            (setq s (logand (+ (* s 6364136223846793005) 1442695040888963407) #xFFFFFFFFFFFFFFFF))
            (push (cons a (logand s bmask)) pairs))))
      pairs))

  (defvar *a64-cc-tiles* nil)

  (defun a64-cc-tiles (&optional (isa 'isa.a64::a64))
    "Derive comparison tiles directly from ISA's NZCV-writing DEFINSNs (SUBS, ANDS) composed with
     CSINC (CSET) and CSEL, matched against CC-CANDIDATES by evaluating their derived semantics."
    (or *a64-cc-tiles*
        (setq *a64-cc-tiles*
              (multiple-value-bind (cset-name csel-name cond-preds) (a64-derive-cc-consumers isa)
                (when (and cset-name csel-name cond-preds)
                  (let ((*uwidth-leaf* (lambda (v) (and (member v '(pa pb src dest)) 64)))
                        (pred-fns (mapcar (lambda (cp)
                                            (cons (car cp)
                                                  (eval `(function (lambda (nzcv) (if ,(cdr cp) 1 0))))))
                                          cond-preds))
                        (out nil)
                        (seen (make-hash-table :test #'equal)))
                    (dolist (i (isa-insn-list isa) (nreverse out))
                      (let* ((fnames (mapcar #'first (insn-fields i)))
                             (imm-fields (remove-if (lambda (f) (member f '(isa.a64::rd isa.a64::rn isa.a64::rm))) fnames))
                             (reg-p (and (member 'isa.a64::rd fnames) (member 'isa.a64::rn fnames) (member 'isa.a64::rm fnames)
                                         (a64-has-fields-p imm-fields '(isa.a64::shift isa.a64::imm6))))
                             (imm-p (and (member 'isa.a64::rd fnames) (member 'isa.a64::rn fnames)
                                         (a64-has-fields-p imm-fields '(isa.a64::sh isa.a64::imm12)))))
                        (when (and (insn-body i) (or reg-p imm-p))
                          (let* ((fixed (if imm-p '((isa.a64::rd . 31) (isa.a64::sh . 0))
                                            '((isa.a64::rd . 31) (isa.a64::shift . 0) (isa.a64::imm6 . 0))))
                                 (base (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions i)))
                                 (writes (latest-writes (guest-writes i (append fixed base)))))
                            ;; Producer writing only NZCV when Rd = 31 (XZR)
                            (let ((nzcv-raw (a64-extract-nzcv-write writes)))
                              (when nzcv-raw
                                (let* ((sub (append (if imm-p
                                                        '(((:reg isa.a64::rn) . pa) (isa.a64::imm12 . pb))
                                                        '(((:reg isa.a64::rn) . pa) ((:reg isa.a64::rm) . pb)))
                                                    '(((:rf isa.a64::nzcv) . old-nzcv))))
                                       (nzcv-with-old (a64-fold (let-inline (sublis (append sub fixed) nzcv-raw :test #'equal)))))
                                  (when (a64-body-closed-p nzcv-with-old)
                                    (let* ((nzcv-old-fn (eval `(function (lambda (pa pb old-nzcv) (wrap 4 ,nzcv-with-old)))))
                                           ;; Verify all 4 NZCV bits are overwritten (independent of old-nzcv)
                                           (overwrites-all (and (= (funcall nzcv-old-fn 0 0 0) (funcall nzcv-old-fn 0 0 15))
                                                                (= (funcall nzcv-old-fn 7 3 0) (funcall nzcv-old-fn 7 3 15)))))
                                      (when overwrites-all
                                        (let* ((nzcv-expr (subst 0 'old-nzcv nzcv-with-old))
                                               (nzcv-fn (eval `(function (lambda (pa pb) (wrap 4 ,nzcv-expr)))))
                                               ;; Infer operand width (64 vs 32) from whether bit 32 affects NZCV
                                               (w (if (or (/= (funcall nzcv-fn (ash 1 32) 0) (funcall nzcv-fn 0 0))
                                                          (/= (funcall nzcv-fn (ash 1 32) (ash 1 32)) (funcall nzcv-fn 0 0)))
                                                      64 32))
                                               (pairs (a64-cc-samples w imm-p))
                                               (nzcv-vals (mapcar (lambda (ab) (funcall nzcv-fn (car ab) (cdr ab))) pairs))
                                               (cands (cc-candidates 'pa 'pb w))
                                               (cand-fns (mapcar (lambda (c)
                                                                   (cons c (eval `(function (lambda (pa pb) (if ,c 1 0))))))
                                                                 cands))
                                               ;; Identify producer class (:cmp vs :tst) from whether it matches (= pa pb)
                                               (eq-c (nth 8 cands))
                                               (eq-fn (cdr (assoc eq-c cand-fns :test #'equal)))
                                               (eq-vals (mapcar (lambda (ab) (funcall eq-fn (car ab) (cdr ab))) pairs))
                                               (ptag (if (some (lambda (pf)
                                                                 (every #'= eq-vals (mapcar (cdr pf) nzcv-vals)))
                                                               pred-fns)
                                                         :cmp :tst))
                                               (pk (if imm-p '(:imm 12 :zext) :i64)))
                                          (dolist (cf cand-fns)
                                            (let* ((c (car cf))
                                                   (cvals (mapcar (lambda (ab) (funcall (cdr cf) (car ab) (cdr ab))) pairs))
                                                   (hit (find-if (lambda (pf)
                                                                   (every #'= cvals (mapcar (cdr pf) nzcv-vals)))
                                                                 pred-fns)))
                                              (when hit
                                                (let* ((code (car hit))
                                                       (cname (aref *a64-cond-names* code))
                                                       (cset-body (simp `(b2i ,c)))
                                                       (csel-body (simp `(wrap 64 (if ,c src dest))))
                                                       (key (list w imm-p cset-body)))
                                                  (unless (gethash key seen)
                                                    (setf (gethash key seen) t)
                                                    (let ((raw-pred (subst nzcv-expr 'nzcv (cdr (assoc code cond-preds)))))
                                                      (push (list :op (list :cc ptag w cname (and imm-p :imm) :cset)
                                                                  :rkind :i64 :params '(pa pb) :okinds (list :i64 pk)
                                                                  :body cset-body :raw (simp `(b2i ,raw-pred))
                                                                  :insn (insn-name i) :consumer cset-name
                                                                  :cond code :cmp-width w)
                                                            out)
                                                      (push (list :op (list :cc ptag w cname (and imm-p :imm) :csel)
                                                                  :rkind :i64 :params '(pa pb src dest) :okinds (list :i64 pk :i64 :i64)
                                                                  :body csel-body :raw (simp `(wrap 64 (if ,raw-pred src dest)))
                                                                  :insn (insn-name i) :consumer csel-name
                                                                  :cond code :cmp-width w)
                                                            out))))))))))))))))))))))))

  ;; ---- memory: derived from register-offset load/store DEFINSNs ----------------------------------------------
  ;; Walk (ISA-INSN-LIST 'ISA.A64::A64) for register-offset memory DEFINSNs ((rt rn rm option s) with option=2,
  ;; s=0) reading (mem-read w ...) into (:reg rt) without sign-extension, or writing (mem-write w ...).
  ;; *A64-MEMORY-FORMS* stays populated with the derived (w load store) list for src/rec/emita64.lisp.

  (defun a64-find-mem-op (expr syms)
    "find first (SYM w ...) form for any SYM in SYMS inside EXPR and return its width w, or nil"
    (cond ((atom expr) nil)
          ((eq (car expr) 'quote) nil)
          ((and (member (car expr) syms) (integerp (second expr))) (second expr))
          (t (some (lambda (y) (a64-find-mem-op y syms)) (cdr expr)))))

  (defun a64-derive-memory-forms (&optional (isa 'isa.a64::a64))
    "Derive ((width load-insn store-insn) ...) for 8/16/32/64-bit register-offset GPR loads & stores from ISA."
    (let ((loads nil) (stores nil))
      (dolist (i (isa-insn-list isa))
        (let ((fnames (mapcar #'first (insn-fields i))))
          (when (and (insn-body i)
                     (a64-has-fields-p fnames '(isa.a64::rt isa.a64::rn isa.a64::rm isa.a64::option isa.a64::s)))
            (let* ((fixed '((isa.a64::option . 2) (isa.a64::s . 0)))
                   (base (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions i)))
                   (writes (latest-writes (guest-writes i (append fixed base)))))
              (when (= (length writes) 1)
                (let ((place (caar writes)) (rhs (cdar writes)))
                  (cond
                    ;; Zero-extending GPR load: writes (:reg rt) with a memory read and no SEXT
                    ((and (equal place '(:reg isa.a64::rt)) (not (tree-has 'sext rhs)))
                     (let ((w (a64-find-mem-op rhs '(mem-read wmem-read smem-read))))
                       (when (and w (member w '(8 16 32 64)) (not (assoc w loads)))
                         (push (cons w (insn-name i)) loads))))
                    ;; GPR store: (:effect ...) or (:store ...) with a memory write
                    ((and (consp place) (member (car place) '(:effect :store)))
                     (let ((w (a64-find-mem-op rhs '(mem-write wmem-write smem-write))))
                       (when (and w (member w '(8 16 32 64)) (not (assoc w stores)))
                         (push (cons w (insn-name i)) stores)))))))))))
      (loop for w in '(8 16 32 64)
            for l = (cdr (assoc w loads))
            for s = (cdr (assoc w stores))
            when (and l s) collect (list w l s))))

  (defparameter *a64-memory-forms*
    (a64-derive-memory-forms)
    "(width load store): register-offset GPR load/store forms derived from src/isa/a64 DEFINSNs")

  (defun a64-memory-tiles ()
    (loop for (w load store) in *a64-memory-forms*
          collect (list :op (list :mem :load w) :rkind :i64 :params '(addr) :okinds '(:i64)
                        :body `(le-mem ,w addr) :insn load :mem-width w)
          collect (list :op (list :mem :store w) :rkind :effect :params '(v addr) :okinds '(:i64 :i64)
                        :body (let ((*uwidth-leaf* (lambda (x) (and (member x '(v addr)) 64))))
                                (simp (strip-operand-wraps `(le-store ,w addr (wrap ,w v)) '(v addr))))
                        :insn store :mem-width w)
          ;; the same store of a value already w bits wide in the guest's expression (a byte-swapped word: the
          ;; front writes (le-store 32 a (bswap 32 v)), no wrap around it)
          when (> w 8)
            collect (list :op (list :mem :store-whole w) :rkind :effect :params '(v addr) :okinds '(:i64 :i64)
                          :body `(le-store ,w addr v) :insn store :mem-width w)
          ;; a big-endian guest's halfword store, (le-store 16 a (bswap 16 v)): REV16 into the emitter's scratch,
          ;; then STRH, which stores only the low half REV16 swapped (rec-a64-rev16)
          when (= w 16)
            collect (list :op (list :mem :store-swap w) :rkind :effect :params '(v addr) :okinds '(:i64 :i64)
                          :body `(le-store ,w addr (bswap ,w v)) :insn store :mem-width w
                          :forms (list 'isa.a64::rev16-int-32 store))))

  ;; ---- shifts by a 7-bit amount: LSLV or LSRV, zero past 63 -------------------------------------------------
  ;; A 64-bit guest shift by a register's low 7 bits (the PowerPC's sld, srd) is 0 for an amount of 64 or more,
  ;; where LSLV and LSRV take the amount modulo 64; the emitter masks their result with bit 6 of the amount (UBFX,
  ;; SUB 1, AND: rec-a64-shift7), so the tile's body is the guest's whole shift.

  (defun a64-shift7-tiles ()
    (list (list :op '(:shift7 :left) :rkind :i64 :params '(s0 s1) :okinds '(:i64 :i64)
                :body '(wrap 64 (ash s0 (bit-field s1 0 7))) :insn 'isa.a64::lslv-64 :consumer 'isa.a64::and-log-shift-64
                :forms '(isa.a64::lslv-64 isa.a64::ubfm-64 isa.a64::sub-addsub-imm-64 isa.a64::and-log-shift-64))
          (list :op '(:shift7 :right) :rkind :i64 :params '(s0 s1) :okinds '(:i64 :i64)
                :body '(ash s0 (- (bit-field s1 0 7))) :insn 'isa.a64::lsrv-64 :consumer 'isa.a64::and-log-shift-64
                :forms '(isa.a64::lsrv-64 isa.a64::ubfm-64 isa.a64::sub-addsub-imm-64 isa.a64::and-log-shift-64))))

  (defvar *a64-scalar-tiles* nil)
  (defvar *a64-tiles* nil)
  (defvar *a64-tile-index* nil "the tiles by their :op (EQUAL)")

  (defun a64-scalar-tiles ()
    "scalar integer and GPR-hosted scalar FP A64 tiles: DEFINSN-derived integer forms, comparisons, flat and declared
     space's loads/stores, 7-bit shifts, and (:xmm OP) scalar FP tiles (a64vec.lisp)"
    (or *a64-scalar-tiles*
        (setq *a64-scalar-tiles*
              (append (a64-insn-tiles) (a64-cc-tiles) (a64-memory-tiles) (a64-shift7-tiles)
                      (when (fboundp 'a64-smem-tiles) (append (a64-smem-tiles nil) (a64-scalar-gpr-fp-tiles)))))))

  (defun a64-tiles ()
    "every A64 tile: scalar integer, derived scalar FP and 128-bit NEON (a64vec.lisp), comparisons, memory and shift7"
    (or *a64-tiles*
        (let ((ts (append (a64-scalar-tiles)
                          (when (fboundp 'a64-fp-tiles) (a64-fp-tiles))
                          (when (fboundp 'a64-neon-tiles) (a64-neon-tiles))
                          (when (fboundp 'a64-smem-tiles) (a64-smem-tiles t))))
              (h (make-hash-table :test #'equal)))
          (dolist (tl ts) (setf (gethash (getf tl :op) h) tl))
          (setq *a64-tile-index* h *a64-tiles* ts))))

  (defvar *a64-all-tiles* nil)

  (defun a64-all-tiles ()
    "every A64 tile including carry-chain and double-width extract (EXTR) search tiles (carrysh.lisp)"
    (or *a64-all-tiles*
        (setq *a64-all-tiles*
              (append (a64-tiles) (host-carry-tiles :a64) (host-dshift-tiles :a64)))))

  (defun a64-tile-of (op)
    (a64-tiles)
    (or (gethash op *a64-tile-index*)
        (find op (a64-all-tiles) :key (lambda (x) (getf x :op)) :test #'equal)
        (error "a64.lisp: no tile ~S" op)))

  ;; ---- the host table's functions (width facts derived from DEFREGS via HOST-GPR-WIDTH) -------------------

  (defun a64-gpr-width ()
    (or (host-gpr-width 'isa.a64::a64) 64))

  (defun a64-operand-value (kind x)
    "operand X as an A64 form sees it: a GPR its W bits, a NEON V reg its 128 bits, a scalar float its 32/64 bits,
     an immediate of w bits its low w bits"
    (cond ((eq kind :i64) `(wrap ,(a64-gpr-width) ,x))
          ((eq kind :v128) `(wrap 128 ,x))
          ((eq kind :f32) `(wrap 32 ,x))
          ((eq kind :f64) `(wrap 64 ,x))
          ((eq kind :space) x)
          ((and (consp kind) (eq (car kind) :imm))
           (if (eq (third kind) :sext)
               `(sext ,(second kind) (wrap ,(second kind) ,x))
               `(wrap ,(second kind) ,x)))
          (t x)))

  (defun a64-leaf-p (expr kind leaves)
    "a register operand: a guest register, state slot, or constant matching KIND (:i64, :v128, :f32, :f64, :space);
     an immediate: a constant that fits it"
    (declare (ignore leaves))
    (let ((w (a64-gpr-width)))
      (cond ((eq kind :space) (or (eq expr :wide) (integerp expr)))
            ((eq kind :v128)
             (or (and (consp expr) (member (car expr) '(:reg :slot :rf)) (eql (uwidth expr) 128))
                 (static-p expr)))
            ((member kind '(:f32 :f64))
             (let ((uw (uwidth expr)))
               (and (or (and (consp expr) (member (car expr) '(:fpr :rf :slot))) (static-p expr)) (or (null uw) (<= uw (if (eq kind :f32) 32 64))))))
            ((eq kind :i64)
             (or (and (consp expr) (member (car expr) '(:reg :slot :fpr :rf :call-result))
                      (let ((uw (uwidth expr))) (or (null uw) (<= uw w))))
                 (and (static-p expr)
                      (multiple-value-bind (lo hi) (const-range expr)
                        (and lo (>= lo (- (ash 1 (1- w)))) (< hi (ash 1 w)))))))
            ((consp kind)
             (and (static-p expr)
                  (multiple-value-bind (lo hi) (const-range expr)
                    (and lo
                         (if (eq (third kind) :sext)
                             (and (>= lo (- (ash 1 (1- (second kind))))) (< hi (ash 1 (1- (second kind)))))
                             (and (>= lo 0) (< hi (ash 1 (second kind)))))))))
            (t nil))))

  (defun a64-bind-target (tile var kind sub)
    "bind target SUB for operand VAR of KIND: enforces finite operands on :finite float tiles, 128-bit width on :v128,
     GPR width via WIDTH-BIND-TARGET on :i64, and modular width on immediates"
    (cond ((eq kind :space) sub)
          ((and (getf tile :finite) (eq kind :v128)) :reject)
          ((and (getf tile :finite) (eq kind :f64))
           (if (finite-double-p sub) sub :reject))
          ((and (getf tile :finite) (eq kind :f32)) :reject)
          ((member kind '(:f32 :f64 :v128))
           (let ((lim (if (eq kind :f32) 32 (if (eq kind :f64) 64 128))) (w (uwidth sub)))
             (cond ((if (eq kind :v128) (and w (<= w lim)) (or (null w) (<= w lim))) sub)
                   ((modular-only-p var (getf tile :body) lim) (simp `(wrap ,lim ,sub)))
                   (t :reject))))
          ((consp kind)
           (let ((m (modular-width var (getf tile :body))) (w (second kind)))
             (if (and m (<= m w) (not (a64-leaf-p sub kind nil)))
                 (simp (if (eq (third kind) :sext) `(sext ,m (wrap ,m ,sub)) `(wrap ,m ,sub)))
                 sub)))
          ((and (eq var 'addr) (consp (getf tile :op)) (eq (car (getf tile :op)) :smem))
           (let ((w (uwidth sub))) (if (and w (<= w 64)) sub :reject)))
          (t (funcall (width-bind-target (a64-gpr-width)) tile var kind sub))))

  (defun a64-units (insn)
    "the price of encoding INSN in A64's cost model (isa/a64/cost.lisp)"
    (or (isa.a64::a64-insn-cost-units insn) (error "a64.lisp: ~S has no price" insn)))

  (defparameter *a64-alu-forms* '("UBFM" "SBFM" "EXTR" "MOVZ" "MOVK" "MOVN" "SHL-ADVSIMD" "USHR-ADVSIMD" "SSHR-ADVSIMD")
    "the encodings priced as one ALU form (an ADD's): the cost model prices a form by what its semantics does, and
     these semantics are the general bitfield, wide-move and NEON immediate-shift procedures, which the hardware
     runs in one ALU step")

  (defun a64-form-units (insn)
    (if (some (lambda (p) (let ((n (symbol-name insn))) (and (>= (length n) (length p)) (string= p n :end2 (length p)))))
              *a64-alu-forms*)
        (a64-units 'isa.a64::add-addsub-shift-64)
        (a64-units insn)))

  (defun a64-call-cost (fn)
    "price of a call effect FN under A64's cost model"
    (let* ((c (core:find-call fn))
           (nargs (if c (length (core:call-params c)) 0))
           (call-u (or (isa.a64::a64-insn-cost-units 'isa.a64::blr) 1000))
           (st-u (a64-form-units 'isa.a64::str-64-reg))
           (ld-u (a64-form-units 'isa.a64::ldr-64-reg))
           (mov-u (a64-form-units 'isa.a64::add-addsub-shift-64)))
      (+ call-u (* (+ 2 nargs) (+ st-u ld-u)) (* 2 mov-u)
         (if (and c (core:call-blocks-p c)) 500 0))))

  (defun a64-tile-forms (tl)
    "-> the A64 forms that the recompiler writes for tile TL (src/rec/gena64.lisp's GEN-PLAN): the forms it names
     (:forms), else its :insn and, for a comparison, its :consumer (CSET or CSEL). A64-COST prices these forms and
     A64-TILE-FORM-COUNT counts them, so the price and the length come from one list"
    (or (getf tl :forms)
        (remove nil (list (getf tl :insn) (getf tl :consumer)))))

  (defun a64-cost (op kind)
    "OP's price: the sum of its forms' prices (A64-TILE-FORMS), a GPR-hosted FP form's plus FMOV transfers, a call's"
    (cond ((eq op :when) (a64-form-units 'isa.a64::cbz-32))
          ((and (consp op) (eq (car op) :call)) (a64-call-cost (second op)))
          ((and (consp op) (eq (car op) :xmm))
           (let* ((tl (a64-tile-of op))
                  (fmov (a64-form-units 'isa.a64::fmov-float-gen-x2d)))
             (+ (a64-cost (second op) kind)
                (* (+ (count-if #'identity (getf tl :widths)) (if (getf tl :rwidth) 1 0)) fmov))))
          (t (reduce #'+ (mapcar #'a64-form-units (a64-tile-forms (a64-tile-of op)))))))

  (defun a64-constant-moves (v)
    "how many forms put the 64-bit constant V in a register: a MOVZ and a MOVK per further nonzero halfword"
    (let ((v (ldb (byte 64 0) v)))
      (max 1 (loop for i below 4 count (/= 0 (ldb (byte 16 (* 16 i)) v))))))

  (defun a64-leaf-cost (expr kind)
    "a constant as a register operand is moved/loaded in first; guest registers, immediates and space tags are free"
    (cond ((eq kind :v128)
           (if (and (consp expr) (eq (car expr) :reg))
               0
               (a64-form-units 'isa.a64::ldr-v-q-reg)))
          ((member kind '(:f32 :f64))
           (if (and (consp expr) (member (car expr) '(:fpr :rf)))
               0
               (a64-form-units 'isa.a64::ldr-v-bhsd-reg)))
          ((not (eq kind :i64)) 0)
          ((and (consp expr) (member (car expr) '(:reg :slot :call-result))) 0)
          ((integerp expr) (* (a64-constant-moves expr) (a64-form-units 'isa.a64::movz-64)))
          (t (a64-form-units 'isa.a64::movz-64))))

  (defun a64-range-fits-6-p (n)
    "T when non-integer N is provably in [0, 63] (via CONST-RANGE or UWIDTH), so (bit-field n 0 6) == n."
    (and (not (integerp n))
         (not (and (consp n) (eq (car n) 'bit-field) (eql (third n) 0) (eql (fourth n) 6)))
         (multiple-value-bind (lo hi) (const-range n)
           (if (and lo hi) (and (>= lo 0) (<= hi 63)) (let ((un (uwidth n))) (and un (<= un 6)))))))

  (defun a64-divd-alt (expr)
    "Bridge signed 64-bit div-by-0 / INT64_MIN/-1 -> 0 (PPU DIVD) to A64 SDIV-64."
    (let ((tr (and (eql (third expr) 0) (consp (fourth expr)) (eq (car (fourth expr)) 'wrap)
                   (eql (second (fourth expr)) 64) (third (fourth expr)))))
      (when (and (consp tr) (eq (car tr) 'truncate) (= (length tr) 3)
                 (consp (second tr)) (eq (car (second tr)) 'sext) (eql (second (second tr)) 64)
                 (consp (third tr)) (eq (car (third tr)) 'sext) (eql (second (third tr)) 64))
        (let* ((a (third (second tr))) (b (third (third tr)))
               (want-s `(if (= (sext 64 ,b) 0) (= (sext 64 ,b) 0)
                            (if (= (sext 64 ,a) -9223372036854775808) (= (sext 64 ,b) -1) nil)))
               (want-u `(if (= ,b 0) (= ,b 0)
                            (if (= ,a 9223372036854775808) (= ,b 18446744073709551615) nil))))
          (when (or (equal (second expr) want-s) (equal (second expr) want-u))
            `(if (and (= ,a #x8000000000000000) (= ,b #xFFFFFFFFFFFFFFFF)) 0
                 (if (= ,b 0) 0
                     (if (= ,b 18446744073709551615) (wrap 64 (- ,a))
                         (wrap 64 (truncate (sext 64 ,a) (sext 64 ,b)))))))))))

  (defun a64-alternatives (expr kind)
    "Sound scalar A64 identities (plus VOCABULARY-ALTERNATIVES) mapping guest expressions onto derived A64
     scalar tiles."
    (let ((out (vocabulary-alternatives expr kind)))
      (when (consp expr)
        (case (car expr)
          (dpb
           (when (and (eq kind :v128) (= (length expr) 4)
                      (consp (third expr)) (eq (car (third expr)) 'byte))
             (let* ((v (second expr)) (bw (second (third expr))) (uv (uwidth v)))
               (when (and (integerp bw) (< bw 64) uv (<= uv bw)
                          (not (and (consp v) (eq (car v) 'wrap) (eql (second v) bw))))
                 (push `(dpb (wrap ,bw ,v) ,(third expr) ,(fourth expr)) out)))))
          (bit-at
           (when (and (eq kind :i64) (= (length expr) 3))
             (let ((x (second expr)) (k (third expr)))
               (push (cond ((eql k 0) `(logand ,x 1))
                           ((integerp k) `(logand (ash ,x ,(- k)) 1))
                           (t `(logand (ash ,x (- ,k)) 1)))
                     out))))
          (wrap
           (when (and (eql (second expr) 64) (= (length expr) 3) (consp (third expr)))
             (case (car (third expr))
               (+
                (when (> (length (third expr)) 3)
                  (let ((args (cdr (third expr))))
                    (push `(wrap 64 (+ (wrap 64 (+ ,(first args) ,(second args))) ,@(cddr args))) out))))
               (ash
                (when (= (length (third expr)) 3)
                  (let ((x (second (third expr))) (n (third (third expr))))
                    (when (a64-range-fits-6-p n)
                      (push `(wrap 64 (ash ,x (bit-field ,n 0 6))) out))
                    (when (and (consp n) (eq (car n) '-) (= (length n) 2) (a64-range-fits-6-p (second n))
                               (consp x) (eq (car x) 'sext) (= (length x) 3))
                      (case (second x)
                        (64 (push `(wrap 64 (ash ,x (- (bit-field ,(second n) 0 6)))) out))
                        (32 (push `(wrap 64 (ash (sext 64 (wrap 64 ,x)) (- (bit-field ,(second n) 0 6)))) out)))))))
               (fcvt-to-int
                (when (and (= (length (third expr)) 6) (eql (fifth (third expr)) -2147483648)
                           (eql (sixth (third expr)) 2147483647))
                  (push `(wrap 64 (sext 32 (wrap 32 ,(third expr)))) out))))))
          (ash
           (when (and (eq kind :i64) (= (length expr) 3))
             (let ((x (second expr)) (n (third expr)))
               (when (and (a64-range-fits-6-p n)
                          (let ((ux (uwidth x)))
                            (multiple-value-bind (lo hi) (const-range n)
                              (declare (ignore lo)) (and ux hi (<= (+ ux hi) 64)))))
                 (push `(wrap 64 (ash ,x (bit-field ,n 0 6))) out))
               (when (and (consp n) (eq (car n) '-) (= (length n) 2) (a64-range-fits-6-p (second n)))
                 (push `(ash ,x (- (bit-field ,(second n) 0 6))) out)))))
          (1-
           (when (and (eq kind :i64) (= (length expr) 2) (consp (second expr))
                      (eq (car (second expr)) 'ash) (= (length (second expr)) 3) (eql (second (second expr)) 1))
             (let ((n (third (second expr))))
               (when (or (a64-range-fits-6-p n)
                         (and (consp n) (eq (car n) 'bit-field) (eql (third n) 0) (eql (fourth n) 6)))
                 (push `(wrap 64 (- (wrap 64 (ash 1 ,n)) 1)) out)))))
          (logand
           (when (and (eq kind :i64) (= (length expr) 3))
             (let ((a (second expr)) (b (third expr)))
               (when (and (consp a) (eq (car a) 'sext) (integerp (second a)) (< (second a) 64)
                          (let ((ub (uwidth b))) (and ub (<= ub 64))))
                 (push `(logand (wrap 64 ,a) ,b) out))
               (when (and (consp b) (eq (car b) 'sext) (integerp (second b)) (< (second b) 64)
                          (let ((ua (uwidth a))) (and ua (<= ua 64))))
                 (push `(logand ,a (wrap 64 ,b)) out)))))
          (rotl
           (when (and (eq kind :i64) (eql (second expr) 32) (= (length expr) 4) (not (integerp (fourth expr))))
             (push `(rotr 32 ,(third expr) (bit-field (wrap 32 (- ,(fourth expr))) 0 5)) out)))
          (carry-out
           (when (and (eq kind :i64) (eql (second expr) 64))
             (case (length expr)
               (4 (push `(b2i (> ,(third expr) (wrap 64 (+ ,(third expr) ,(fourth expr))))) out))
               (5 (let ((a (third expr)) (b (fourth expr)) (c (fifth expr)))
                    (push `(logior (b2i (> ,a (wrap 64 (+ ,a ,b))))
                                   (b2i (> (wrap 64 (+ ,a ,b)) (wrap 64 (+ (wrap 64 (+ ,a ,b)) ,c)))))
                          out))))))
          (add-overflow
           (when (and (eq kind :i64) (eql (second expr) 64))
             (case (length expr)
               (4 (let* ((a (third expr)) (b (fourth expr)) (s `(wrap 64 (+ ,a ,b))))
                    (push `(b2i (< (sext 64 (logand (logxor ,a ,s) (logxor ,b ,s))) 0)) out)))
               (5 (let* ((a (third expr)) (b (fourth expr)) (c (fifth expr))
                         (s `(wrap 64 (+ (wrap 64 (+ ,a ,b)) ,c))))
                    (when (let ((uc (uwidth c))) (and uc (<= uc 1)))
                      (push `(b2i (< (sext 64 (logand (logxor ,a ,s) (logxor ,b ,s))) 0)) out)))))))
          (if
           (when (and (= (length expr) 4) (consp (second expr)))
             (when (and (eq (car (second expr)) '>=) (= (length (second expr)) 3) (eql (third (second expr)) 64)
                        (let ((n (second (second expr))))
                          (or (a64-range-fits-6-p n)
                              (and (consp n) (eq (car n) 'bit-field) (eql (third n) 0) (eql (fourth n) 6)))))
               (push (fourth expr) out))
             (when (and (member (car (second expr)) '(< <= > >=)) (= (length (second expr)) 3))
               (let ((op (car (second expr))) (a (second (second expr))) (b (third (second expr)))
                     (tb (third expr)) (fb (fourth expr)))
                 (when (and (consp a) (eq (car a) 'sext) (member (second a) '(32 64))
                            (consp b) (eq (car b) 'sext) (integerp (second b)) (< (second b) (second a)))
                   (push `(if (,op ,a (sext ,(second a) (wrap ,(second a) ,b))) ,tb ,fb) out))
                 (when (and (consp b) (eq (car b) 'sext) (member (second b) '(32 64))
                            (consp a) (eq (car a) 'sext) (integerp (second a)) (< (second a) (second b)))
                   (push `(if (,op (sext ,(second b) (wrap ,(second b) ,a)) ,b) ,tb ,fb) out))))
             (when (eq kind :i64)
               (let ((d (a64-divd-alt expr))) (when d (push d out))))))
          ((b2i)
           (when (and (= (length expr) 2) (consp (second expr)))
             (let ((c (second expr)))
               (cond
                 ((and (eq (car c) 'if) (= (length c) 4) (equal (second c) (third c)))
                  (push `(logior (b2i ,(second c)) (b2i ,(fourth c))) out))
                 ((and (eq (car c) 'if) (= (length c) 4) (null (fourth c)))
                  (push `(logand (b2i ,(second c)) (b2i ,(third c))) out))
                 ((and (eq (car c) 'not) (= (length c) 2) (consp (second c)) (eq (car (second c)) 'if))
                  (push `(logxor 1 (b2i ,(second c))) out))
                 ((= (length c) 3)
                  (let ((op (car c)) (a (second c)) (b (third c)))
                    (when (and (member op '(= /=)) (eql b 0) (consp a) (eq (car a) 'sext) (member (second a) '(32 64)))
                      (push `(b2i (,op (wrap ,(second a) ,(third a)) 0)) out))
                    (when (and (member op '(= /=)) (eql b 0) (consp a) (eq (car a) 'if) (= (length a) 4)
                               (consp (second a)) (eq (car (second a)) '>=) (= (length (second a)) 3)
                               (eql (third (second a)) 64)
                               (let ((n (second (second a))))
                                 (or (a64-range-fits-6-p n)
                                     (and (consp n) (eq (car n) 'bit-field) (eql (third n) 0) (eql (fourth n) 6)))))
                      (push `(b2i (,op ,(fourth a) 0)) out))
                    (when (member op '(< <= > >=))
                      (when (and (consp a) (eq (car a) 'sext) (member (second a) '(32 64))
                                 (consp b) (eq (car b) 'sext) (integerp (second b)) (< (second b) (second a)))
                        (push `(b2i (,op ,a (sext ,(second a) (wrap ,(second a) ,b)))) out))
                      (when (and (consp b) (eq (car b) 'sext) (member (second b) '(32 64))
                                 (consp a) (eq (car a) 'sext) (integerp (second a)) (< (second a) (second b)))
                        (push `(b2i (,op (sext ,(second b) (wrap ,(second b) ,a)) ,b)) out)))))))))))
      out))

  ;; ---- control forms (glue.lisp's control goals): each branch of the description as its effects -------
  ;; Under DEFCONTROL (*SX-STATE-VIEW*) a branch writes the slot NPC from PC, the branch's own address
  ;; (BRANCH-TO, PC-REL), and a call the link register (LINK-ADDRESS): the words of GLUE-CONTROL-EFFECTS.

  (defvar *a64-control-forms* :none "A64-CONTROL-FORMS' answer")

  (defun a64-control-form (i)
    "-> (name params effects) of A64 instruction I for glue.lisp's control goals, or nil"
    (let* ((*sx-state-view* t)
           (w (latest-writes (guest-writes i nil)))
           (params (mapcar #'first (insn-fields i))))
      (labels ((val (e)
                 (cond ((eq e 'pc) 'here)
                       ((atom e) e)
                       ;; the link address (DEFCONTROL's :insn-bytes past the branch) is the address after it
                       ((equal e `(+ pc ,(getf (find-control 'isa.a64::a64 nil) :insn-bytes))) 'next)
                       ((and (eq (car e) 'mem-read) (>= (length e) 3)) (list :mem (second e) (val (third e))))
                       (t (mapcar #'val e)))))
        (unless (or (null w) (some (lambda (x) (eq (cdr x) :unknown)) w))
          (list (insn-name i) params
                (loop for (k . v) in (reverse w)
                      collect (cons (cond ((equal k '(:place (:slot npc))) :npc)
                                          ((and (consp k) (eq (car k) :effect) (eq (second k) 'mem-write))
                                           (list :mem (second v) (val (third v))))
                                          (t k))
                                    (if (and (consp k) (eq (car k) :effect)) (val (fourth v)) (val v)))))))))

  (defun a64-control-forms ()
    "the A64 instructions that branch, as (name params effects) (A64-CONTROL-FORM)"
    (when (eq *a64-control-forms* :none)
      (setq *a64-control-forms*
            (remove nil (loop for i in (isa-insn-list 'isa.a64::a64)
                              when (mentions-p (insn-canon i) '(branch-to isa.a64:a64-npc))
                                collect (a64-control-form i)))))
    *a64-control-forms*)

  (defun a64-abi-host () :a64)

  (defun a64-tile-form-count (op)
    "-> how many A64 forms the recompiler writes for tile operation OP (src/rec/gena64.lisp's GEN-PLAN), or nil
     where that depends on more than OP: A64-TILE-FORMS, the list that A64-COST prices (a form, a comparison and its
     CSET or CSEL, a load or a store, or the forms the tile names); a GPR-hosted FP tile (:xmm inner) its inner tile's and an
     FMOV for each float operand and for a float result. A call and a store or load of a secondary space
     (:smem: its address from the space's offset in the state, spacea64.lisp) are of no known count"
    (cond ((and (consp op) (member (car op) '(:call :smem))) nil)
          ((and (consp op) (eq (car op) :xmm))
           (let ((tl (a64-tile-of op)) (inner (a64-tile-form-count (second op))))
             (and inner (+ inner (count-if #'identity (getf tl :widths)) (if (getf tl :rwidth) 1 0)))))
          (t (let ((forms (a64-tile-forms (a64-tile-of op))))
               (and forms (length forms))))))

  (defun a64-tile-bytes (op)
    (let ((n (a64-tile-form-count op)))
      (and n (* n (isa-insn-bytes 'isa.a64::a64)))))

  (register-host-bytes :a64 'isa.a64::a64 nil #'a64-tile-bytes)
  (define-isel-host-entry :a64 :control-forms 'a64-control-forms)
  (define-isel-host-entry :a64 :abi-host 'a64-abi-host)

  ;; the host table (tile.lisp): what a pair onto A64 binds with
  (define-isel-host :a64
    :tiles a64-tiles :search-tiles a64-all-tiles :narrow-tiles a64-scalar-tiles :leaf-p a64-leaf-p :cost a64-cost
    :leaf-cost a64-leaf-cost :unify-hook dshift-unify-hook
    :bind-target a64-bind-target :operand a64-operand-value :alternatives a64-alternatives :lane-cover a64-vec-lane-cover
    :memory (:order :le :read le-mem :write le-store :address-width 32 :space-read a64-smem :space-write a64-sstore)))
