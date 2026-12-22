;;;; host.lisp - an ISA written with definsn as a host: its instructions as tiles, one normal form by register width.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A host whose instructions are DEFINSNs (MIPS, RV64 ...) needs no table of
;;;; its own: an instruction that writes one register field, or memory and
;;;; nothing else (INSN-RESULT, from the guest front's writes), is a tile
;;;; whose operands are its register fields (:i64) and its other fields
;;;; (immediates, (:field w)), and whose body is that write's value in the
;;;; normal form below. Its trap conditions come with it (a tile that can trap
;;;; costs 2, the others 1, until the host has a cost model).
;;;;
;;;; A second register class: an ISA's file declared :role :fpr (DEFREGS; the
;;;; Alpha's F0-F31) is read and written as (:rf F n). Its registers are
;;;; operands too: a field read or written as (:rf F f) is a register field
;;;; (guest.lisp), a tile's operand or result of kind :fpr, a leaf (:rf F f)
;;;; of the guest. An ISA without such a file sees no change.
;;;;
;;;; The normal form: a register value is (wrap W x), W the width of the GPR
;;;; file's slot (guest-uwidth-leaf); wraps and sign extensions that cannot
;;;; change what is read are dropped (WIDTH-TIDY), as SIMP does, until neither
;;;; changes it. Guest values compared with these tiles are put in the same
;;;; form.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(host-gpr-width host-gpr-storage fpr-file-name fpr-place-p operand-file operand-files file-place-p file-kind
            insn-results insn-projection-tiles insn-projections insn-field-regimes insn-multi-result-writes
            insn-multi-result-tiles derive-word-memory-tiles
            tree-has reads-other-state-p width-normal width-tidy insn-result insn-tile insn-tiles
            insn-result-under host-insn-result insn-tile-of insn-unit-cost code-reader
            insn-leaf-p insn-tile-cost insn-operand-value insn-host le-mem le-store
            word-mem word-store word-mem-bytes word-memory-tiles word-host-alternatives narrow-masks cc-candidates))

  ;; ---- an x86 host's accesses to guest memory ------------------------------------
  ;; x86-64 (x86.lisp) and IA-32 (i386.lisp) read and write guest memory the
  ;; same way: little-endian, at membase + the 32-bit offset the core's host
  ;; map gives (src/core/mem.lisp, HOST-EA). (le-mem w a) is the w-bit
  ;; little-endian value at offset A, (le-store w a v) writes one; the
  ;; prover, the e-graph and the synthesis know them by these names. The
  ;; host's memory read is an N-bit value (UWIDTH).

  (pushnew 'le-mem *sized-forms*)

  (defun le-mem (w a)
    "the W-bit little-endian value at guest address A (verification)"
    (let ((v 0))
      (dotimes (i (floor w 8) v)
        (setq v (logior v (ash (mem-read 8 (+ a i)) (* 8 i)))))))

  (defun le-store (w a v)
    "write V's low W bits little-endian at guest address A (verification)"
    (dotimes (i (floor w 8) nil)
      (mem-write 8 (+ a i) (ldb (byte 8 (* 8 i)) v))))

  ;; ---- a word-addressed host's accesses to guest memory ----------------------------
  ;; A word-addressed host (CDC 6600 60-bit words, CDC 1604 48-bit words, PDP-10 36-bit
  ;; words ...) packs K guest bytes into the low 8*K bits of each W-bit host word in byte
  ;; order ORDER (:le or :be). (word-mem w k order wa) reads the W-bit word at word index
  ;; WA and (word-store w k order wa v) writes its low 8*K bits back. Sub-word guest loads
  ;; and stores lower to shift/mask reads and read-modify-write stores in HOST-MEMORY-MODEL
  ;; (tile.lisp), covered by the host's own DEFINSN tiles and proved against guest byte
  ;; memory in prove.lisp.

  (pushnew 'word-mem *sized-forms*)

  (defun word-mem-bytes (w)
    "default guest bytes packed per W-bit host word: the largest power of 2 at most floor(W / 8)"
    (let ((b (floor w 8)))
      (if (<= b 1) 1 (ash 1 (1- (integer-length b))))))

  (defun word-mem (w k order wa)
    "read the W-bit host word at word index WA, packing K guest bytes in ORDER (:le or :be) (verification)"
    (declare (ignore w))
    (let ((v 0) (base (* wa k)))
      (dotimes (j k v)
        (let ((pos (if (eq order :be) (- k 1 j) j)))
          (setq v (logior v (ash (mem-read 8 (ldb (byte 32 0) (+ base j))) (* 8 pos))))))))

  (defun word-store (w k order wa val)
    "write the low 8*K bits of W-bit host word VAL to word index WA in ORDER (verification)"
    (declare (ignore w))
    (let ((base (* wa k)))
      (dotimes (j k nil)
        (let ((pos (if (eq order :be) (- k 1 j) j)))
          (mem-write 8 (ldb (byte 32 0) (+ base j)) (ldb (byte 8 (* 8 pos)) val))))))

  (defun word-memory-tiles (memory load-op store-op)
    "word-load and word-store tiles for a host table whose :memory plist MEMORY declares :word-bits,
     backed by host instructions LOAD-OP and STORE-OP"
    (destructuring-bind (&key ((:order horder) :le) (read 'word-mem) (write 'word-store)
                              word-bits word-bytes &allow-other-keys)
        memory
      (let ((k (or word-bytes (word-mem-bytes word-bits))))
        (list (list :op (list :word-load load-op) :rkind :i64
                    :params '(addr) :okinds '(:i64)
                    :body `(,read ,word-bits ,k ,horder addr))
              (list :op (list :word-store store-op) :rkind :effect
                    :params '(addr val) :okinds '(:i64 :i64)
                    :body `(,write ,word-bits ,k ,horder addr val))))))

  (defun word-host-alternatives (w)
    "host-neutral algebraic alternatives connecting core byte/halfword/word shifts, masks and sign
     extensions to a W-bit host's circular shifts, arithmetic right shifts, top-bit masks and ANDN"
    (let ((all-ones (1- (ash 1 w))))
      (lambda (expr kind)
        (let ((out nil))
          ;; Secondary register file move (e.g. X -> B on CDC 6600): wrap to the file's width
          (when (and (consp kind) (eq (car kind) :rf) (integerp (third kind))
                     (not (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) (third kind)))))
            (let ((u (uwidth expr)))
              (when (and u (<= u (third kind)))
                (push `(wrap ,(third kind) ,expr) out))))
          (when (integerp expr)
            ;; Low-n-bit constant mask (2^n - 1, 0 < n < W) as complement of a top-(W-n)-bit mask
            (when (and (> expr 0) (< expr all-ones) (= (logand expr (1+ expr)) 0))
              (let* ((n (integer-length expr))
                     (top (wrap w (ash (1- (ash 1 (- w n))) n))))
                (when (< n w)
                  (push `(wrap ,w (logxor ,top ,all-ones)) out)))))
          ;; a value known to fit W bits is its own W-bit wrap, the form of the host's tiles' bodies
          ;; (VOCABULARY-ALTERNATIVES' (wrap 64 x), at the host's width): an operand that SIMP left
          ;; unwrapped, a logic form of small values, then matches the 6600's BX forms
          (when (and (eq kind :i64) (consp expr) (not (member (car expr) '(wrap :reg :rf :slot :fpr)))
                     (let ((u (uwidth expr))) (and u (<= u w))))
            (push `(wrap ,w ,expr) out))
          (when (consp expr)
            (case (car expr)
              ;; one bit as 0 or 1 (bit-at x n): shifted down and masked; shifted down alone when it is
              ;; the top bit of x (UWIDTH n + 1)
              (bit-at
               (let ((x (second expr)) (n (third expr)))
                 (when (and (integerp n) (>= n 0) (< n w))
                   (push (if (eql n 0) `(wrap ,w (logand ,x 1)) `(wrap ,w (logand (ash ,x ,(- n)) 1))) out)
                   (when (and (> n 0) (eql (uwidth x) (1+ n)))
                     (push `(ash ,x ,(- n)) out)))))
              (wrap
               (let ((n (second expr)) (x (third expr)))
                 ;; not for a result of a file of n bits (the 6600's B registers): the move above wraps it
                 ;; already, and its mask's move would be masked again, a form that grows without end
                 (when (and (integerp n) (> n 0) (< n w)
                            (not (and (consp kind) (eq (car kind) :rf) (eql (third kind) n))))
                   ;; Low-n-bit wrap via ANDN with a top-(W-n)-bit mask, or via AND with (2^n - 1)
                   (let ((top (wrap w (ash (1- (ash 1 (- w n))) n))))
                     (push `(wrap ,w (logand ,x (logxor ,top ,all-ones))) out))
                   (push `(wrap ,w (logand ,x ,(1- (ash 1 n)))) out)
                   ;; Masked right shift (wrap n (ash y (- s))): arithmetic right shift of W-bit y
                   ;; gives the same low n bits whenever 0 <= s and s + n <= W
                   (when (and (consp x) (eq (car x) 'ash) (= (length x) 3))
                     (let* ((y (second x)) (c (third x))
                            (s (cond ((and (integerp c) (< c 0)) (- c))
                                     ((and (consp c) (eq (car c) '-) (= (length c) 2)) (second c))
                                     (t nil))))
                       (when s
                         (multiple-value-bind (lo hi) (const-range s)
                           (when (and lo (>= lo 0) hi (<= (+ n hi) w))
                             (push `(wrap ,n (wrap ,w (ash (sext ,w ,y) (- ,s)))) out)))))))
                 ;; (wrap W (lognot x)) -> (wrap W (logxor x all-ones))
                 (when (and (eql n w) (consp x) (eq (car x) 'lognot) (= (length x) 2))
                   (push `(wrap ,w (logxor ,(second x) ,all-ones)) out))
                 ;; (wrap W (ash y c)) -> (rotl W y c) when 0 <= c and uwidth(y) + hi(c) <= W
                 (when (and (eql n w) (consp x) (eq (car x) 'ash) (= (length x) 3))
                   (let ((y (second x)) (c (third x)))
                     (multiple-value-bind (lo hi) (const-range c)
                       (let ((uy (uwidth y)))
                         (when (and uy lo (>= lo 0) hi (<= (+ uy hi) w))
                           (push `(rotl ,w ,y ,c) out))))))
                 ;; (wrap W (sext m y)) -> rotate-left (W - m) then arithmetic right shift (W - m)
                 (when (and (eql n w) (consp x) (eq (car x) 'sext) (= (length x) 3)
                            (integerp (second x)) (> (second x) 0) (< (second x) w))
                   (let* ((m (second x)) (y (third x)) (sh (- w m)))
                     (when (and (consp y) (eq (car y) 'wrap) (eql (second y) m))
                       (push `(wrap ,w (sext ,m ,(third y))) out))
                     (when (and (consp y) (eq (car y) 'ash) (= (length y) 3))
                       (let* ((ay (second y)) (ac (third y))
                              (s (cond ((and (integerp ac) (< ac 0)) (- ac))
                                       ((and (consp ac) (eq (car ac) '-) (= (length ac) 2)) (second ac))
                                       (t nil))))
                         (when s
                           (multiple-value-bind (lo hi) (const-range s)
                             (when (and lo (>= lo 0) hi (<= (+ m hi) w))
                               (push `(wrap ,w (sext ,m (wrap ,w (ash (sext ,w ,ay) (- ,s))))) out))))))
                     (push `(wrap ,w (ash (sext ,w (rotl ,w ,y ,sh)) (- ,sh))) out)))
                 ;; (wrap W (logand a (wrap W (lognot b)))) -> (wrap W (logand a (logxor b all-ones)))
                 (when (and (eql n w) (consp x) (eq (car x) 'logand) (= (length x) 3))
                   (let ((a (second x)) (b (third x)))
                     (when (and (consp b) (eq (car b) 'wrap) (eql (second b) w)
                                (consp (third b)) (eq (car (third b)) 'lognot) (= (length (third b)) 2))
                       (push `(wrap ,w (logand ,a (logxor ,(second (third b)) ,all-ones))) out))
                     (when (and (consp a) (eq (car a) 'wrap) (eql (second a) w)
                                (consp (third a)) (eq (car (third a)) 'lognot) (= (length (third a)) 2))
                       (push `(wrap ,w (logand ,b (logxor ,(second (third a)) ,all-ones))) out))))))
              (logand
               (when (= (length expr) 3)
                 (let ((a (second expr)) (b (third expr)))
                   (when (and (consp b) (eq (car b) 'wrap) (eql (second b) w)
                              (consp (third b)) (eq (car (third b)) 'lognot) (= (length (third b)) 2))
                     (push `(wrap ,w (logand ,a (logxor ,(second (third b)) ,all-ones))) out))
                   (when (and (consp a) (eq (car a) 'wrap) (eql (second a) w)
                              (consp (third a)) (eq (car (third a)) 'lognot) (= (length (third a)) 2))
                     (push `(wrap ,w (logand ,b (logxor ,(second (third a)) ,all-ones))) out)))))
              (ash
               (when (= (length expr) 3)
                 (let ((x (second expr)) (c (third expr)))
                   ;; Left shift without overflow past W bits -> circular left shift (rotl W x c)
                   (multiple-value-bind (lo hi) (const-range c)
                     (let ((ux (uwidth x)))
                       (when (and ux lo (>= lo 0) hi (<= (+ ux hi) w))
                         (push `(rotl ,w ,x ,c) out))))
                   ;; Logical right shift of an unsigned (< W)-bit value -> W-bit arithmetic right shift
                   (let ((s (cond ((and (integerp c) (< c 0)) (- c))
                                  ((and (consp c) (eq (car c) '-) (= (length c) 2)) (second c))
                                  (t nil))))
                     (when s
                       (let ((ux (uwidth x)))
                         (multiple-value-bind (lo hi) (const-range s)
                           (when (and ux (< ux w) lo (>= lo 0) hi (< hi w))
                             (push `(wrap ,w (ash (sext ,w ,x) (- ,s))) out)))))))))
              (sext
               (let ((n (second expr)) (x (third expr)))
                 (when (and (integerp n) (> n 0) (< n w))
                   ;; Drop redundant inner (wrap n ...) before sign extension
                   (when (and (consp x) (eq (car x) 'wrap) (eql (second x) n))
                     (push `(sext ,n ,(third x)) out))
                   ;; Sign-extended right shift (sext n (ash y (- s))) where 0 <= s and s + n <= W:
                   ;; arithmetic right shift of W-bit y gives the same low n bits
                   (when (and (consp x) (eq (car x) 'ash) (= (length x) 3))
                     (let* ((y (second x)) (c (third x))
                            (s (cond ((and (integerp c) (< c 0)) (- c))
                                     ((and (consp c) (eq (car c) '-) (= (length c) 2)) (second c))
                                     (t nil))))
                       (when s
                         (multiple-value-bind (lo hi) (const-range s)
                           (when (and lo (>= lo 0) hi (<= (+ n hi) w))
                             (push `(sext ,n (wrap ,w (ash (sext ,w ,y) (- ,s)))) out))))))
                   ;; Sign-extend n bits via rotate-left (W - n) then arithmetic right shift (W - n)
                   (let ((sh (- w n)))
                     (push `(wrap ,w (ash (sext ,w (rotl ,w ,x ,sh)) (- ,sh))) out)))))))
          (nreverse out)))))


  ;; what every host layer reads of a tile's body: the operand wraps it may leave out, the widths an operand
  ;; is read at, and the canonical comparisons of two operands (host-x86.lisp's flag pairs, a64.lisp's)

  (defun strip-operand-wraps (e ops)
    "drop (wrap w o) of an operand O where only its low w bits are used
     anyway (under a (wrap v ...), v <= w, through modular operations, or
     masked by a non-negative integer constant)"
    (labels ((walk (x m)
               (cond ((atom x) x)
                     ((and (eq (car x) 'wrap) (integerp (second x)) (symbolp (third x))
                           (member (third x) ops) m (<= m (second x)))
                      (third x))
                     ((and (eq (car x) 'wrap) (integerp (second x)))
                      (list 'wrap (second x) (walk (third x) (if m (min m (second x)) (second x)))))
                     ((eq (car x) 'logand)
                      (let ((mw m))
                        (dolist (y (cdr x))
                          (when (and (integerp y) (>= y 0))
                            (let ((uw (integer-length y)))
                              (setq mw (if mw (min mw uw) uw)))))
                        (cons 'logand (mapcar (lambda (y) (walk y mw)) (cdr x)))))
                     ((member (car x) '(+ - * logior logxor lognot))
                      (cons (car x) (mapcar (lambda (y) (walk y m)) (cdr x))))
                     ((and (eq (car x) 'ash) (= (length x) 3)
                           (let ((lo (const-range (third x)))) (and lo (>= lo 0))))
                      (list 'ash (walk (second x) m) (walk (third x) nil)))
                     ((and (eq (car x) 'mod) (= (length x) 3) (integerp (third x)) (> (third x) 1)
                           (= (logcount (third x)) 1))
                      (let ((k (1- (integer-length (third x)))))
                        (list 'mod (walk (second x) (if m (min m k) k)) (third x))))
                     (t (cons (car x) (mapcar (lambda (y) (walk y nil)) (cdr x)))))))
      (walk e nil)))

  (defun cc-candidates (x y w)
    "canonical comparisons of operands X and Y read at width W"
    (let* ((a `(wrap ,w ,x)) (b `(wrap ,w ,y)) (sa `(sext ,w ,a)) (sb `(sext ,w ,b)) (ab `(logand ,a ,b)))
      (list `(< ,sa ,sb) `(<= ,sa ,sb) `(> ,sa ,sb) `(>= ,sa ,sb)
            `(< ,a ,b) `(<= ,a ,b) `(> ,a ,b) `(>= ,a ,b) `(= ,a ,b) `(/= ,a ,b)
            `(= ,ab 0) `(/= ,ab 0) `(< (sext ,w ,ab) 0) `(>= (sext ,w ,ab) 0)
            `(= (bit-at ,a (logand ,y ,(1- w))) 1) `(= (bit-at ,a (logand ,y ,(1- w))) 0))))

  (defun modular-only-p (var form &optional (max-width 64))
    "is every use of VAR in FORM under (wrap w ...), (sext w ...), or
     carry-out/borrow-out/add-overflow/sub-overflow at width w (w <=
     MAX-WIDTH) through + - *, the logic operations and left shifts only?
     A sign extension from bit w reads the low w bits alone, as a wrap
     does (MOVSXD's (sext 32 v))"
    (labels ((walk (x modular)
               (cond ((equal x var) modular)
                     ((atom x) t)
                     ((eq (car x) 'quote) t)
                     ((and (member (car x) '(wrap sext)) (integerp (second x)) (<= (second x) max-width))
                      (walk (third x) t))
                     ((and (member (car x) '(carry-out borrow-out add-overflow sub-overflow))
                           (integerp (second x)) (<= (second x) max-width) (<= 4 (length x) 5))
                      (and (walk (third x) t) (walk (fourth x) t)
                           (or (null (fifth x)) (walk (fifth x) nil))))
                     ((and (eq (car x) 'bit-field) (integerp (third x)) (integerp (fourth x))
                           (>= (third x) 0) (>= (fourth x) 0) (<= (+ (third x) (fourth x)) max-width))
                      (walk (second x) t))
                     ((and (eq (car x) 'bit-at) (integerp (third x)) (>= (third x) 0) (< (third x) max-width))
                      (walk (second x) t))
                     ((and (eq (car x) 'logand) (= (length x) 3)
                           (or (and (integerp (second x)) (<= 0 (second x) (1- (ash 1 max-width))))
                               (and (integerp (third x)) (<= 0 (third x) (1- (ash 1 max-width))))))
                      (every (lambda (y) (walk y t)) (cdr x)))
                     ((member (car x) '(+ - * logand logior logxor lognot))
                      (every (lambda (y) (walk y modular)) (cdr x)))
                     ((and (eq (car x) 'ash) (integerp (third x)) (>= (third x) 0))
                      (walk (second x) modular))
                     (t (every (lambda (y) (walk y nil)) (cdr x))))))
      (walk form nil)))

  (defun modular-width (var form)
    "w when every use of VAR in FORM is under a (wrap v ...), (sext v ...),
     carry-out/borrow-out/add-overflow/sub-overflow at width v (v <= w), or
     masked by a non-negative integer of v bits, through + - *, the logic
     operations and left shifts only (the largest such v); else nil. The mask
     is STRIP-OPERAND-WRAPS's: x86's SHR r/m32, CL reads (logand cl 31) once
     CL's own wrap is gone, a count used modulo 2^5"
    (let ((most 0))
      (labels ((walk (x m)
                 (cond ((equal x var) (if m (progn (setq most (max most m)) t) nil))
                       ((atom x) t)
                       ((eq (car x) 'quote) t)
                       ((and (member (car x) '(wrap sext)) (integerp (second x)))
                        (walk (third x) (if m (min m (second x)) (second x))))
                       ((and (member (car x) '(carry-out borrow-out add-overflow sub-overflow))
                             (integerp (second x)) (> (second x) 0) (<= 4 (length x) 5))
                        (and (walk (third x) (second x))
                             (walk (fourth x) (second x))
                             (or (null (fifth x)) (walk (fifth x) nil))))
                       ((and (eq (car x) 'bit-field) (integerp (third x)) (integerp (fourth x))
                             (>= (third x) 0) (>= (fourth x) 0))
                        (walk (second x) (max 1 (+ (third x) (fourth x)))))
                       ((and (eq (car x) 'bit-at) (integerp (third x)) (>= (third x) 0))
                        (walk (second x) (1+ (third x))))
                       ((eq (car x) 'logand)
                        (let ((mw m))
                          (dolist (y (cdr x))
                            (when (and (integerp y) (>= y 0))
                              (let ((uw (integer-length y)))
                                (setq mw (if mw (min mw uw) uw)))))
                          (every (lambda (y) (walk y mw)) (cdr x))))
                       ((member (car x) '(+ - * logior logxor lognot))
                        (every (lambda (y) (walk y m)) (cdr x)))
                       ((and (eq (car x) 'ash) (integerp (third x)) (>= (third x) 0))
                        (walk (second x) m))
                       (t (every (lambda (y) (walk y nil)) (cdr x))))))
        (and (walk form nil) (> most 0) most))))

  (defun modular-wrap-fit-p (subject w)
    "true when non-static SUBJECT is read only modulo 2^W in *UNIFY-EXPR*
     (MODULAR-WIDTH <= W)"
    (and *unify-expr* (not (static-p subject))
         (let ((m (modular-width subject *unify-expr*)))
           (and m (<= m w)))))

  (defun signed-only-p (var w form)
    "is every use of VAR in FORM as (sext W VAR)?"
    (cond ((eq form var) nil)
          ((atom form) t)
          ((and (eq (car form) 'sext) (eql (second form) w) (eq (third form) var)) t)
          (t (every (lambda (y) (signed-only-p var w y)) (cdr form)))))

  (defun tree-has (x tree)
    "does TREE contain X (EQUAL)?"
    (or (equal x tree) (and (consp tree) (some (lambda (y) (tree-has x y)) tree))))

  (defun fpr-file-name (isa)
    "the name of ISA's second register class, its DEFREGS file :role :fpr, or nil"
    (let ((f (and isa (find :fpr (core::find-regs isa) :key #'core::rf-role))))
      (and f (core::rf-name f))))

  (defun fpr-place-p (x isa)
    "is X a register of ISA's :fpr file numbered by a field, (:rf F f)?"
    (let ((name (fpr-file-name isa)))
      (and name (consp x) (eq (car x) :rf) (eq (second x) name) (consp (cddr x))
           (symbolp (third x)) (third x) (null (cdddr x)))))

  (defun operand-file (name isa)
    "ISA's register file NAME when it is a class of operands besides the GPRs: a file with storage of its own,
     not the :gpr file (the :fpr file; under *SX-STATE-VIEW* also one of no role: the CDC 6600's A and B),
     else nil"
    (let ((f (and isa (core::find-regs isa nil)
                  (find name (core::find-regs isa nil) :key #'core::rf-name))))
      (and f (not (eq (core::rf-role f) :gpr)) (not (core::rf-view-p f))
           (or *sx-state-view* (eq (core::rf-role f) :fpr))
           f)))

  (defun operand-files (isa)
    "the names of ISA's operand files besides the GPRs (OPERAND-FILE), in DEFREGS order"
    (loop for f in (core::find-regs isa nil)
          when (operand-file (core::rf-name f) isa) collect (core::rf-name f)))

  (defun file-place-p (x isa)
    "is X a register of one of ISA's operand files (OPERAND-FILE) numbered by a field, (:rf F f)?"
    (and (consp x) (eq (car x) :rf) (consp (cdr x)) (symbolp (second x)) (consp (cddr x))
         (symbolp (third x)) (third x) (null (cdddr x)) (operand-file (second x) isa) t))

  (defun file-kind (name isa)
    "the operand kind of a register of ISA's operand file NAME: :fpr for its :fpr file (64 bits, as before),
     (:rf NAME width) for another, its registers WIDTH bits wide"
    (let ((f (operand-file name isa)))
      (if (eq (core::rf-role f) :fpr)
          :fpr
          (list :rf name (let ((core::*isa-context* isa)) (core::static-value (core::rf-width f) nil))))))

  (defun reads-other-state-p (x &optional isa)
    "does X read a register other than a GPR ((:rf F ...), (:flag F ...)),
     which tiles do not carry as operands? With ISA, a register of one of its
     operand files numbered by a field (FILE-PLACE-P) is an operand, not other state"
    (and (consp x) (not (eq (car x) 'quote))
         (not (file-place-p x isa))
         (or (member (car x) '(:rf :flag)) (some (lambda (y) (reads-other-state-p y isa)) x))))

  (defun strip-low (x n)
    "X with the wraps and sign extensions of width >= N removed where only
     X's low N bits are read: through + - * and the logic operations and
     left shifts by a count that is never negative (a constant, or one whose
     range CONST-RANGE knows: MIPS's SWR shifts by 8 times a byte lane)"
    (cond ((atom x) x)
          ((and (member (car x) '(wrap sext)) (integerp (second x)) (>= (second x) n))
           (strip-low (third x) n))
          ((member (car x) '(+ - * logand logior logxor lognot))
           (cons (car x) (mapcar (lambda (y) (strip-low y n)) (cdr x))))
          ((and (eq (car x) 'ash) (let ((lo (const-range (third x)))) (and lo (>= lo 0))))
           (list 'ash (strip-low (second x) n) (third x)))
          (t x)))

  (defun width-tidy (x)
    "X with the wraps and sign extensions that cannot change their value
     dropped, bottom up (under *UWIDTH-LEAF*)"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          (t (let ((x (cons (car x) (mapcar #'width-tidy (cdr x)))))
               (cond ((and (member (car x) '(wrap sext)) (integerp (second x)))
                      (let* ((n (second x)) (y (strip-low (third x) n)) (w (uwidth y)))
                        (cond ((and (eq (car x) 'sext) w (< w n)) y)
                              ((and (eq (car x) 'wrap) w (<= w n)) y)
                              (t (list (car x) n y)))))
                     (t x))))))

  (defun narrow-masks (x)
    "X with every (logand (wrap w v) m), m = 2^k - 1, written (wrap (min w k)
     v): the same value (the vocabulary's identity), in the spelling a
     guest's field of k bits has ((wrap 5 rs), a MIPS shift count), so that
     a tile reading a count as x86's SHL r/m32, CL does ((logand (wrap 8
     cl) 31)) matches it"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          (t (let ((x (cons (car x) (mapcar #'narrow-masks (cdr x)))))
               (if (and (eq (car x) 'logand) (= (length x) 3) (integerp (third x)) (> (third x) 0)
                        (= (logand (third x) (1+ (third x))) 0)
                        (consp (second x)) (eq (car (second x)) 'wrap) (integerp (second (second x))))
                   (list 'wrap (min (second (second x)) (integer-length (third x))) (third (second x)))
                   x)))))

  (defun gpr-slot-width (insn)
    (funcall (guest-uwidth-leaf insn) '(:reg 0)))

  (defun result-key (w isa)
    "the key of the write W as a result reads it: (:rf F f) for a write of
     one of ISA's operand files ((:place (:rf F f)), FILE-PLACE-P), else W's own key"
    (let ((k (car w)))
      (if (and (consp k) (eq (car k) :place)
               (or (file-place-p (second k) isa)
                   ;; a slot (a scalar field of the state, the next pc: symexec's (:slot s))
                   (and (consp (second k)) (eq (car (second k)) :slot))))
          (second k)
          k)))

  (defun result-key-p (key e)
    "is KEY, with value E, a result a tile can be: a GPR, a register of
     another operand file (RESULT-KEY), a slot (the next pc, a scalar field), or a store"
    (or (and (eq (car key) :reg) (symbolp (second key)))
        (eq (car key) :rf)
        (eq (car key) :slot)
        (and (eq (car key) :effect) (eq (second key) 'mem-write) (consp e))))

  (defun width-normal (e insn &optional key)
    "E, a register value or a store (mem-write n a v) of INSN, in normal form:
     a GPR is its slot's width (and so the :fpr file's), a register of another operand file KEY ((:rf F f))
     its file's width, a field of INSN as wide as it is"
    (let ((*uwidth-leaf* (guest-uwidth-leaf insn)))
      (flet ((norm (x) (let ((y (simp (width-tidy (simp x)))))
                         (loop for z = (simp (width-tidy y)) until (equal z y) do (setq y z))
                         y)))
        (let ((k (and (consp key) (eq (car key) :rf) (file-kind (second key) (insn-isa insn))))
              (sw (and (consp key) (eq (car key) :slot) (cdr (assoc (second key) (guest-slots (insn-isa insn)))))))
          (cond ((and (consp e) (eq (car e) 'mem-write))
                 (list (first e) (second e) (norm (third e)) (norm `(wrap ,(second e) ,(fourth e)))))
                ((consp k) (norm `(wrap ,(third k) ,e)))
                (sw (norm `(wrap ,sw ,e)))
                (t (norm `(wrap ,(gpr-slot-width insn) ,e))))))))

  (defun latest-writes (w)
    "W (symexec's writes, latest first) with each place's latest write only: what the place holds after the
     instruction (a later write's value already reads an earlier one's)"
    (let ((seen nil))
      (loop for x in w
            unless (member (car x) seen :test #'equal)
              collect (progn (push (car x) seen) x))))

  (defun always-traps-p (traps &optional assume)
    "does one of TRAPS, an instruction's trap conditions, hold whatever its operands are: true once
     simplified (SIMP, then FOLD-TEST with the field values ASSUME, none by default), as (= 0 0) is? The form
     never completes (A32 T32's LDR (immediate) with P 0 and W 0, UNDEFINED; the PDP-11's WRTLCK where its
     specifier names a register), so it is no tile, however symexec spelled it"
    (some (lambda (tr)
            (and (not (eq tr :unknown))
                 (let ((v (simp tr)))
                   (cond ((eq v t) t)
                         ((integerp v) (/= v 0))
                         ((consp v) (let ((*assume* assume)) (eq (fold-test v) :true)))))))
          traps))

  (defun tile-writes (insn assume)
    "what the host instruction INSN writes under the field values ASSUME, latest first, and its trap
     conditions (GUEST-WRITES with :traps). When one condition always holds (ALWAYS-TRAPS-P) it writes
     nothing: the form can only raise, so it is no tile. Each tile builder reads a host instruction
     through this function, and none through GUEST-WRITES, so that none of them can make such a tile. A lane
     map's writes are read as its body wrote them (symexec.lisp's *SX-FOLD-LANE-WRITES*): the builders count
     an instruction's writes, and a lane's flags folded after the map are one more (A64's NEON tiles, QC)"
    (multiple-value-bind (w traps) (let ((*sx-fold-lane-writes* nil)) (guest-writes insn assume :traps t))
      (values (if (always-traps-p traps) nil w) traps)))

  (defun insn-result (insn)
    "-> the key of INSN's one write ((:reg f), (:rf F f) of the :fpr file, or
     (:effect mem-write)), its value, and the trap conditions (GUEST-WRITES
     with the traps apart); nil when it writes anything else, or reads a
     register other than a GPR or the :fpr file's"
    (insn-result-under insn (guest-assumptions insn)))

  ;; ---- condition codes a host instruction writes beside its result --------------------------
  ;; Almost every register instruction of the 680x0 and the PDP-11, and some of the SuperH's, write condition
  ;; codes too. As a tile such an instruction is its result alone: the writes of the fields that DEFREGS names
  ;; in :codes fall away, and the tile names their register (:clobbers). A guest's stay: they are results.
  ;;
  ;; What makes that safe. A plan is a value of guest state, and its tiles hand values to each other in
  ;; operands alone. No tile reads a code: INSN-RESULT-UNDER gives none for an instruction that does (ADDC,
  ;; ADDX, ADC), and INSN-HOST refuses a table that holds one, whoever wrote it (CODE-READER). So no plan's
  ;; value depends on a code, and none can be lost between two tiles. A plan that kept a code alive across a
  ;; tile would have to say so: the tile that reads it would name the tile that makes it, and the cover would
  ;; let no tile with that register in :clobbers between them. No table says that today. A translator that
  ;; keeps a guest's live flag in the host's register saves it across a tile that clobbers it.
  ;;
  ;; :role :flags does not say which they are, for the register may hold control bits too (the call increment
  ;; in Xtensa's PS, the interrupt level in the SuperH's SR): a write of one beside a result makes no tile, or
  ;; a call could be taken for an add. Nor does a write of the whole register, unless it is all codes.

  (defun code-write-file (w isa)
    "the name of the register whose condition code (DEFREGS :codes) W, a symexec write, writes; else nil"
    (let* ((p (and (consp (car w)) (eq (caar w) :place) (second (car w))))
           (f (and (consp p) (member (car p) '(:flag :rf)) (core::regs-file isa (second p) nil)))
           (codes (and f (core::rf-codes f))))
      (and (or (eq codes t) (and (eq (car p) :flag) (member (third p) codes :test #'core::same-name-p)))
           (intern (symbol-name (core::rf-name f)) :keyword))))

  (defun insn-result-under (insn assume &optional codes-fall)
    "INSN-RESULT of INSN with its fields' values ASSUME. With CODES-FALL (a host's instruction, never a
     guest's), its writes of condition codes fall away (above): the fourth value is the registers they were
     to, the tile's :clobbers"
    (multiple-value-bind (w0 traps) (tile-writes insn assume)
      (let* ((isa (insn-isa insn)) (w1 (latest-writes w0))
             (codes-fall (and codes-fall (core:regs-codes-p isa)))
             (w (if codes-fall (remove-if (lambda (x) (code-write-file x isa)) w1) w1))
             (key (and w (result-key (first w) isa))) (e (cdr (first w))))
        (when (and (= (length w) 1) (not (eq e :unknown)) (consp key) (not (member :unknown traps))
                   (not (and codes-fall (always-traps-p traps assume)))
                   (not (reads-other-state-p e isa)) (notany (lambda (tr) (reads-other-state-p tr isa)) traps)
                   (result-key-p key e))
          (values key e traps
                  (and codes-fall
                       (remove-duplicates (remove nil (mapcar (lambda (x) (code-write-file x isa)) w1)))))))))

  (defun host-insn-result (insn)
    "INSN-RESULT of INSN, a host's instruction, its condition codes apart: the fourth value is their registers"
    (insn-result-under insn (guest-assumptions insn) t))

  (defun insn-field-regimes (insn)
    "representative assumption alists for INSN partitioned by integer threshold comparisons
     (= /= < <= > >=) on its register fields in INSN-CANON (including COND clause tests).
     Always includes the base GUEST-ASSUMPTIONS first; adds one representative per distinct
     interval of any register field whose value selects different behaviours (e.g. CDC 6600
     SAi where i=0 is no-op, i=1..5 loads Xi, i=6..7 stores Xi)"
    (let* ((base (guest-assumptions insn))
           (rfields (guest-register-fields insn))
           (splits (mapcar (lambda (f) (cons f (list 0))) rfields)))
      (labels ((add-splits (f op k)
                 (let ((entry (assoc f splits)))
                   (when entry
                     (case op
                       ((= /=) (pushnew k (cdr entry)) (pushnew (1+ k) (cdr entry)))
                       ((<= >) (pushnew (1+ k) (cdr entry)))
                       ((< >=) (pushnew k (cdr entry)))))))
               (walk (x aliases)
                 (when (and (consp x) (not (eq (car x) 'quote)))
                   (cond
                     ((and (member (car x) '(let let*)) (listp (second x)))
                      (let ((next aliases))
                        (dolist (b (second x))
                          (when (consp b)
                            (let ((init (second b)) (env (if (eq (car x) 'let*) next aliases)))
                              (walk init env)
                              (let ((f (resolve-field-alias init env rfields)))
                                (push (cons (first b) f) next)))))
                        (dolist (form (cddr x)) (walk form next))))
                     ((eq (car x) 'cond)
                      (dolist (clause (cdr x))
                        (when (consp clause)
                          (dolist (form clause) (walk form aliases)))))
                     (t
                      (when (and (member (car x) '(= /= < <= > >=)) (= (length x) 3))
                        (let ((op (car x))
                              (f1 (resolve-field-alias (second x) aliases rfields))
                              (f2 (resolve-field-alias (third x) aliases rfields)))
                          (cond ((and f1 (integerp (third x))) (add-splits f1 op (third x)))
                                ((and f2 (integerp (second x)))
                                 (add-splits f2 (case op (< '>) (<= '>=) (> '<) (>= '<=) (t op)) (second x))))))
                      (when (null (cdr (last x)))
                        (dolist (sub (cdr x)) (walk sub aliases))))))))
        (dolist (form (insn-canon insn)) (walk form nil)))
      (let ((out (list base)))
        (dolist (sp splits (nreverse out))
          (let* ((f (car sp))
                 (fspec (find f (insn-fields insn) :key #'first))
                 (w (and fspec (third fspec)))
                 (lim (and (integerp w) (ash 1 w)))
                 (pts (and lim
                           (sort (remove-duplicates
                                  (remove-if-not (lambda (k) (and (<= 0 k) (< k lim))) (cdr sp)))
                                 #'<))))
            (when (> (length pts) 1)
              (dolist (k pts)
                (let ((asm (cons (cons f k) (remove f base :key #'car))))
                  (unless (member asm out :test #'equal)
                    (push asm out))))))))))

  (defun insn-multi-result-writes (insn &key assume)
    "-> (values ((key . expr) ...) traps) of INSN's latest non-scratch writes under
     ASSUME (default GUEST-ASSUMPTIONS), each KEY normalized via RESULT-KEY"
    (let* ((isa (insn-isa insn))
           (scratch (guest-scratch-registers isa))
           (asm (or assume (guest-assumptions insn))))
      (multiple-value-bind (w0 traps) (tile-writes insn asm)
        (let* ((w (remove-if (lambda (x)
                               (let ((k (car x)))
                                 (and (consp k) (eq (car k) :place) (consp (second k))
                                      (member (car (second k)) '(:rf :flag))
                                      (member (second (second k)) scratch :test #'core::same-name-p))))
                             (latest-writes w0)))
               (out (mapcar (lambda (x) (cons (result-key x isa) (cdr x))) w)))
          (values out traps)))))

  (defun discardable-side-effect-p (key)
    "true when write KEY is a discardable secondary register/flag/slot clobber
     (never a memory store :effect or :unsupported)"
    (and (consp key)
         (not (eq (car key) :effect))
         (or (member (car key) '(:reg :rf :flag :slot))
             (and (eq (car key) :place) (consp (second key))
                  (member (car (second key)) '(:rf :flag :slot))))))

  (defun build-insn-tile (insn key e traps &key op clobbers fixed encode)
    "construct a standard tile plist for INSN's write KEY => E (normalized via WIDTH-NORMAL)
     with optional custom OP name and discarded secondary write list CLOBBERS. With FIXED
     ((field . n) ...), the fields are no operands, and a register they fix at its file's zero
     register reads 0 (ZERO-ALIAS-TILES): the tile is INSN's (:insn). With ENCODE, also what an encoder
     needs: the operands' fields (:fields), the result's (:dest), the operand that shares it (:tied), and
     the value before the normal form (:raw)"
    (let* ((store (eq (car key) :effect))
           (isa (insn-isa insn))
           (files (operand-files isa))
           (zero (and fixed (nth-value 1 (zero-fold e fixed isa))))
           (e (if zero (zero-fold e fixed isa) e))
           (traps (if zero (mapcar (lambda (tr) (zero-fold tr fixed isa)) traps) traps))
           (body (let ((b (width-normal e insn key))) (if zero (zero-clean b) b)))
           (tr (mapcar (lambda (x) (width-normal `(b2i ,x) insn)) traps))
           (fields (remove-if (lambda (f) (assoc (first f) fixed)) (insn-fields insn)))
           (regs (loop for f in fields
                       when (or (tree-has (list :reg (first f)) body) (tree-has (list :reg (first f)) tr))
                         collect (first f)))
           (fregs (loop for f in fields
                        for file = (and (not (member (first f) regs))
                                        (find-if (lambda (fl) (or (tree-has (list :rf fl (first f)) body)
                                                                  (tree-has (list :rf fl (first f)) tr)))
                                                 files))
                        when file collect (cons (first f) file)))
           (imms (loop for f in fields
                       when (and (not (member (first f) regs)) (not (assoc (first f) fregs))
                                 (or (tree-has (first f) body) (tree-has (first f) tr)))
                         collect f))
           (vars (append (mapcar (lambda (r) (cons (list :reg r) r)) regs)
                         (mapcar (lambda (r) (cons (list :rf (cdr r) (car r)) (car r))) fregs)))
           (tl (list :op (or op (insn-name insn))
                     :rkind (cond (store :effect) ((eq (car key) :rf) (file-kind (second key) isa)) (t :i64))
                     :params (append regs (mapcar #'car fregs) (mapcar #'first imms))
                     :okinds (append (mapcar (lambda (r) (declare (ignore r)) :i64) regs)
                                     (mapcar (lambda (r) (file-kind (cdr r) isa)) fregs)
                                     (mapcar (lambda (f) (list :field (third f))) imms))
                     :body (sublis vars body :test #'equal)
                     :traps (sublis vars tr :test #'equal))))
      (append tl (and clobbers (list :clobbers clobbers))
              (and (or fixed encode) (list :insn (insn-name insn) :fixed fixed))
              (and encode
                   (let ((dest (and (eq (car key) :reg) (second key))))
                     (list :fields (getf tl :params) :dest dest :tied (and dest (position dest regs))
                           :raw (sublis vars e :test #'equal)))))))


  (defun insn-multi-result-tiles (insn &key assume (primary-p #'result-key-p)
                                            (discardable-p #'discardable-side-effect-p)
                                            op-fn)
    "derive single-result tiles from a multi-write DEFINSN instruction INSN (such as
     CDC 6600 SAi writing Ai+Xi or PPU add./addc. writing GPR+CR0/XER) whose secondary
     writes are discardable side-effects (DISCARDABLE-P). Records the discarded secondary
     writes under :clobbers. Returns a list of tiles (nil if INSN has < 2 writes or has
     non-discardable secondary effects such as a second memory store)"
    (let ((isa (insn-isa insn)))
      (multiple-value-bind (ws traps) (insn-multi-result-writes insn :assume assume)
        (when (and (>= (length ws) 2)
                   (not (member :unknown traps))
                   (notany (lambda (tr) (reads-other-state-p tr isa)) traps))
          (loop for w in ws
                for key = (car w)
                for e = (cdr w)
                for others = (remove w ws :test #'eq)
                when (and (consp key) (not (eq e :unknown))
                          (not (reads-other-state-p e isa))
                          (funcall primary-p key e)
                          (every (lambda (ow) (funcall discardable-p (car ow))) others))
                  collect (build-insn-tile insn key e traps
                                           :op (and op-fn (funcall op-fn insn key))
                                           :clobbers (mapcar #'car others)))))))

  (defun strip-redundant-wrap (n expr)
    "unwrap nested (wrap N ...) wrappers around EXPR"
    (loop while (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) n))
          do (setq expr (third expr)))
    expr)

  (defun oc-ones-p (n x)
    "true when X is the N-bit all-ones mask (ones N) or (2^N - 1)"
    (or (eql x (1- (ash 1 n)))
        (and (consp x) (eq (car x) 'ones) (= (length x) 2) (eql (second x) n))))

  (defun oc-complement-arg (n x)
    "if X is (logxor Y (ones N)) or (logxor (ones N) Y), return Y; else nil"
    (when (and (consp x) (eq (car x) 'logxor) (= (length x) 3))
      (cond ((oc-ones-p n (third x)) (second x))
            ((oc-ones-p n (second x)) (third x))
            (t nil))))

  (defun oc-arith-parts (expr)
    "recognize an N-bit one's-complement subtractive add or subtract expression:
       (wrap N (- a (logxor b (ones N)) (b2i (< a (logxor b (ones N)))))) -> (values :add N a b)
       (wrap N (- a b (b2i (< a b))))                                     -> (values :sub N a b)
     Returns nil when EXPR is neither"
    (when (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)))
      (let* ((n (second expr))
             (inner (strip-redundant-wrap n (third expr))))
        (when (and (consp inner) (eq (car inner) '-) (= (length inner) 4))
          (let ((a (second inner))
                (b (third inner))
                (brw (fourth inner)))
            (when (and (consp brw) (eq (car brw) 'b2i) (= (length brw) 2)
                       (consp (second brw)) (eq (car (second brw)) '<) (= (length (second brw)) 3)
                       (equal (strip-redundant-wrap n (second (second brw)))
                              (strip-redundant-wrap n a))
                       (equal (strip-redundant-wrap n (third (second brw)))
                              (strip-redundant-wrap n b)))
              (let ((c (oc-complement-arg n b)))
                (if c
                    (values :add n a c)
                    (values :sub n a b)))))))))

  (defun collect-addr-operands (insn addr-expr allow-files)
    "extract the operands of ADDR-EXPR for INSN: returns (values ok params okinds vars zero-regs)
     where OK is nil if ADDR-EXPR reads any state outside GPRs, ALLOW-FILES, and INSN's fields;
     ZERO-REGS is the list of (param . zero-val) for file operands whose DEFREGS declares :zero"
    (let* ((isa (insn-isa insn))
           (regs nil) (fregs nil) (imms nil) (zero-regs nil) (ok t))
      (labels ((walk (x)
                 (cond ((atom x)
                        (when (and (symbolp x) (find x (insn-fields insn) :key #'first))
                          (pushnew x imms)))
                       ((eq (car x) 'quote) nil)
                       ((eq (car x) :reg)
                        (if (and (symbolp (second x)) (find (second x) (insn-fields insn) :key #'first))
                            (pushnew (second x) regs)
                            (setq ok nil)))
                       ((eq (car x) :rf)
                        (if (and (cddr x) (symbolp (second x)) (symbolp (third x))
                                 (member (second x) allow-files :test #'core::same-name-p)
                                 (find (third x) (insn-fields insn) :key #'first))
                            (unless (assoc (third x) fregs)
                              (push (cons (third x) (second x)) fregs))
                            (setq ok nil)))
                       ((member (car x) '(:flag :slot)) (setq ok nil))
                       (t (dolist (sub (cdr x)) (walk sub))))))
        (walk addr-expr)
        (when ok
          (setq regs (nreverse regs)
                fregs (nreverse fregs)
                imms (remove-if (lambda (f) (or (member f regs) (assoc f fregs))) (nreverse imms)))
          (dolist (fr fregs)
            (let ((rf (core::regs-file isa (cdr fr) nil)))
              (when (and rf (or (core::rf-zero rf) (core::rf-zero-reads rf)))
                (push (cons (car fr) (or (core::rf-zero rf) (core::rf-zero-reads rf))) zero-regs))))
          (let* ((vars (append (mapcar (lambda (r) (cons (list :reg r) r)) regs)
                               (mapcar (lambda (r) (cons (list :rf (cdr r) (car r)) (car r))) fregs)))
                 (params (append regs (mapcar #'car fregs) imms))
                 (okinds (append (mapcar (lambda (r) (declare (ignore r)) :i64) regs)
                                 (mapcar (lambda (r) (file-kind (cdr r) isa)) fregs)
                                 (mapcar (lambda (f) (list :field (third (find f (insn-fields insn) :key #'first))))
                                         imms))))
            (values t params okinds vars (nreverse zero-regs)))))))

  (defun derive-word-memory-tiles (isa memory &key allow-files)
    "derive cross-ISA word-load and word-store tiles directly from ISA's multi-result
     DEFINSN load/store semantics (e.g. CDC 6600 SAi instructions writing address register
     Ai as a discardable side-effect while loading or storing Xi), for word-memory plist
     MEMORY. Automatically derives:
       - multi-operand address forms (canonical one's-complement body first for SAT
         proofs, plus guarded two's-complement matching variant);
       - zero-register specializations from DEFREGS :zero (e.g. SAi B0+K);
       - zero-immediate specializations (e.g. SAi Xj+0, SAi Bj+0).
     Every derived tile records its discarded address-register write in :clobbers."
    (destructuring-bind (&key ((:order horder) :le) (read 'word-mem) (write 'word-store)
                              word-bits word-bytes address-width &allow-other-keys)
        memory
      (let* ((k (or word-bytes (word-mem-bytes word-bits)))
             (val-sym (intern "VAL" :isel))
             (out nil)
             (seen (make-hash-table :test 'equal))
             (*sx-state-view* t))
        (flet ((wrap-mem (store-p addr)
                 (if store-p
                     `(,write ,word-bits ,k ,horder ,addr ,val-sym)
                     `(,read ,word-bits ,k ,horder ,addr)))
               (make-tile (op store-p params okinds body clobbers)
                 (list :op op
                       :rkind (if store-p :effect :i64)
                       :params (if store-p (append params (list val-sym)) params)
                       :okinds (if store-p (append okinds (list :i64)) okinds)
                       :body body
                       :clobbers clobbers)))
          (dolist (insn (isa-insn-list isa) (nreverse out))
            (let ((name (insn-name insn)))
              (dolist (asm (insn-field-regimes insn))
                (multiple-value-bind (ws traps) (insn-multi-result-writes insn :assume asm)
                  (declare (ignore traps))
                  (when (>= (length ws) 2)
                    (let* ((load-w (find-if (lambda (w)
                                              (and (consp (car w)) (eq (caar w) :reg)
                                                   (mentions-p (cdr w) '(mem-read))))
                                            ws))
                           (store-w (find-if (lambda (w)
                                               (and (consp (car w)) (eq (caar w) :effect)
                                                    (eq (second (car w)) 'mem-write)
                                                    (consp (cdr w))))
                                             ws))
                           (primary (or load-w store-w))
                           (store-p (and store-w (not load-w)))
                           (others (and primary (remove primary ws :test #'eq))))
                      (when (and primary others
                                 (every (lambda (ow) (discardable-side-effect-p (car ow))) others))
                        ;; find the secondary address-register write whose expression drives the access
                        (let* ((addr-w (find-if (lambda (ow)
                                                  (and (consp (car ow)) (eq (caar ow) :rf)
                                                       (tree-has (cdr ow) (cdr primary))))
                                                others))
                               (mode-key (list name store-p)))
                          (when (and addr-w (not (gethash mode-key seen)))
                            (setf (gethash mode-key seen) t)
                            (let* ((raw-addr (width-normal (cdr addr-w) insn (car addr-w)))
                                   (clobbers (mapcar #'car others)))
                              (multiple-value-bind (ok params okinds vars zero-regs)
                                  (collect-addr-operands insn raw-addr allow-files)
                                (when ok
                                  (let ((caddr (sublis vars raw-addr :test #'equal)))
                                    (multiple-value-bind (arith-kind n a b) (oc-arith-parts caddr)
                                      (let* ((a-unw (if (and n (consp a) (eq (car a) 'wrap) (eql (second a) n))
                                                        (third a) a))
                                             (b-unw (if (and n (consp b) (eq (car b) 'wrap) (eql (second b) n))
                                                        (third b) b))
                                             (lim (and n (1- (ash 1 n)))))
                                        ;; 1. Base multi-operand tile (canonical DEFC60 body first, guarded variant second)
                                        (let ((op (list (if store-p :word-store-addr :word-load-addr) name)))
                                          (push (make-tile op store-p params okinds
                                                           (wrap-mem store-p caddr) clobbers)
                                                out)
                                          (when (eq arith-kind :add)
                                            (push (make-tile op store-p params okinds
                                                             `(if (or (< ,a-unw 0) (< ,b-unw 0)
                                                                      (>= (+ ,a-unw ,b-unw) ,lim))
                                                                  (undefined ,word-bits)
                                                                  ,(wrap-mem store-p `(+ ,a-unw ,b-unw)))
                                                             clobbers)
                                                  out)
                                            (unless (equal a-unw b-unw)
                                              (push (make-tile op store-p params okinds
                                                               `(if (or (< ,a-unw 0) (< ,b-unw 0)
                                                                        (>= (+ ,a-unw ,b-unw) ,lim))
                                                                    (undefined ,word-bits)
                                                                    ,(wrap-mem store-p `(+ ,b-unw ,a-unw)))
                                                               clobbers)
                                                    out)))
                                          (when (eq arith-kind :sub)
                                            (push (make-tile op store-p params okinds
                                                             `(if (or (< ,a-unw 0) (< ,b-unw 0)
                                                                      (< ,a-unw ,b-unw) (>= ,a-unw ,lim))
                                                                  (undefined ,word-bits)
                                                                  ,(wrap-mem store-p `(- ,a-unw ,b-unw)))
                                                             clobbers)
                                                  out)))
                                        ;; 2. Zero-register specialization from DEFREGS :zero (e.g. SAi B0+K)
                                        (let ((seen-zk nil))
                                          (dolist (zr zero-regs)
                                            (let* ((zparam (car zr))
                                                   (pos (position zparam params))
                                                   (p2 (remove zparam params))
                                                   (k2 (loop for okind in okinds for idx from 0
                                                             unless (= idx pos) collect okind))
                                                   (zaddr (subst 0 zparam caddr))
                                                   (op (list (if store-p :word-store-zero :word-load-zero) name)))
                                              (when (and (= (length p2) 1) (eq arith-kind :add)
                                                         (not (member (first k2) seen-zk :test #'equal)))
                                                (push (first k2) seen-zk)
                                                (let ((other (first p2)))
                                                  (push (make-tile op store-p p2 k2
                                                                   (wrap-mem store-p zaddr) clobbers)
                                                        out)
                                                  (push (make-tile op store-p p2 k2
                                                                   `(if (or (< ,other 0) (>= ,other ,lim))
                                                                        (undefined ,word-bits)
                                                                        ,(wrap-mem store-p other))
                                                                   clobbers)
                                                        out))))))
                                        ;; 3. Zero-immediate specialization (q = 0: e.g. SAi Xj+0, SAi Bj+0)
                                        (when (and (= (length params) 2)
                                                   (consp (second okinds)) (eq (car (second okinds)) :field)
                                                   (eq arith-kind :add))
                                          (let* ((rparam (first params))
                                                 (rkind (first okinds))
                                                 (fparam (second params))
                                                 (zaddr (subst 0 fparam caddr))
                                                 (is-gpr (eq rkind :i64))
                                                 (op (list (cond ((and is-gpr store-p) :word-store)
                                                                 (is-gpr :word-load)
                                                                 (store-p :word-store-reg)
                                                                 (t :word-load-reg))
                                                           name)))
                                            (if (and is-gpr address-width n (> address-width n))
                                                ;; abstract wider guest address model (e.g. 32-bit R3000A on 60-bit word memory)
                                                (push (make-tile op store-p (list rparam) (list rkind)
                                                                 (wrap-mem store-p rparam) clobbers)
                                                      out)
                                                (progn
                                                  (push (make-tile op store-p (list rparam) (list rkind)
                                                                   (wrap-mem store-p zaddr) clobbers)
                                                        out)
                                                  (push (make-tile op store-p (list rparam) (list rkind)
                                                                   `(if (or (< ,rparam 0) (>= ,rparam ,lim))
                                                                        (undefined ,word-bits)
                                                                        ,(wrap-mem store-p rparam))
                                                                   clobbers)
                                                        out))))))))))))))))))))))))

  (defun insn-tile (insn &optional (result #'insn-result))
    "the tile of INSN (a DEFINSN instruction of a host), or nil; RESULT
     gives its one write (INSN-RESULT, or a host layer's own). A form that always traps
     has none: RESULT reads INSN through TILE-WRITES"
    (multiple-value-bind (key e traps) (funcall result insn)
      (when key
        (build-insn-tile insn key e traps))))

  (defun insn-results (insn &optional (writes #'tile-writes))
    "-> ((key . value) ...) of INSN's writes when it has two or more and each is a result (RESULT-KEY-P: a
     register of an operand class, or a store), in the order it makes them, each value in normal form, and its
     trap conditions; nil otherwise (one write is INSN-RESULT's). WRITES (insn assume) -> its writes and trap
     conditions: TILE-WRITES for a host instruction, GUEST-WRITES with :traps for a guest's (PAIR.LISP)"
    (multiple-value-bind (w0 traps) (funcall writes insn (guest-assumptions insn))
      (let ((isa (insn-isa insn)) (w (latest-writes w0)))
        (when (and (>= (length w) 2) (not (member :unknown traps))
                   (notany (lambda (tr) (reads-other-state-p tr isa)) traps)
                   (every (lambda (x)
                            (let ((key (result-key x isa)) (e (cdr x)))
                              (and (consp key) (not (eq e :unknown)) (not (reads-other-state-p e isa))
                                   (result-key-p key e))))
                          w))
          (values (mapcar (lambda (x) (let ((key (result-key x isa))) (cons key (width-normal (cdr x) insn key))))
                          (reverse w))
                  traps)))))

  (defun insn-projection-tiles (insn)
    "the tiles of INSN, a host instruction of two or more results (INSN-RESULTS): one per result, its :op
     (name . k), all of them with the same parameters (what any result reads), :projection the results'
     count. A plan takes them together or not at all (PAIR.LISP's JOINT-COVER): the instruction writes
     every one"
    (multiple-value-bind (ws traps) (insn-results insn)
      (when ws
        (let* ((isa (insn-isa insn)) (files (operand-files isa))
               (bodies (mapcar #'cdr ws))
               (tr (mapcar (lambda (x) (width-normal `(b2i ,x) insn)) traps))
               (all (append bodies tr))
               (regs (loop for f in (insn-fields insn)
                           when (some (lambda (b) (tree-has (list :reg (first f)) b)) all) collect (first f)))
               (fregs (loop for f in (insn-fields insn)
                            for file = (and (not (member (first f) regs))
                                            (find-if (lambda (fl) (some (lambda (b) (tree-has (list :rf fl (first f)) b)) all))
                                                     files))
                            when file collect (cons (first f) file)))
               (imms (loop for f in (insn-fields insn)
                           when (and (not (member (first f) regs)) (not (assoc (first f) fregs))
                                     (some (lambda (b) (tree-has (first f) b)) all))
                             collect f))
               (vars (append (mapcar (lambda (r) (cons (list :reg r) r)) regs)
                             (mapcar (lambda (r) (cons (list :rf (cdr r) (car r)) (car r))) fregs)))
               (params (append regs (mapcar #'car fregs) (mapcar #'first imms)))
               (okinds (append (mapcar (lambda (r) (declare (ignore r)) :i64) regs)
                               (mapcar (lambda (r) (file-kind (cdr r) isa)) fregs)
                               (mapcar (lambda (f) (list :field (third f))) imms))))
          (loop for (key . body) in ws for k from 0
                collect (list :op (cons (insn-name insn) k)
                              :rkind (cond ((eq (car key) :effect) :effect)
                                           ((eq (car key) :rf) (file-kind (second key) isa))
                                           (t :i64))
                              :key key :projection (length ws)
                              :params params :okinds okinds
                              :body (sublis vars body :test #'equal)
                              :traps (sublis vars tr :test #'equal)))))))

  (defvar *insn-tiles* (make-hash-table :test 'eq) "an ISA -> its tiles")

  (defun host-insn-tile (insn)
    "the tile of INSN by HOST-INSN-RESULT, or nil. On a host that declares condition codes it also has what an
     encoder needs, and the modes its operand specifiers were read in (DEFSPECIFIERS) are no operands"
    (multiple-value-bind (key e traps clobbers) (host-insn-result insn)
      (when key
        (let ((codes (core:regs-codes-p (insn-isa insn))))
          (build-insn-tile insn key e traps :clobbers clobbers :encode codes
                           :fixed (and codes
                                       (loop for f in (mapcar #'first (insn-fields insn))
                                             when (guest-mode-field-p insn f)
                                               collect (cons f (first (guest-mode-field-modes insn f))))))))))

  (defun insn-tiles (isa &optional result)
    "the tiles of the DEFINSN ISA ISA (a MIPS model, RV64 ...), each
     instruction's write as RESULT gives it (INSN-TILE); without RESULT, as HOST-INSN-RESULT does, then the
     aliases of its zero registers (INSN-ZERO-ALIASES, DEFREGS :zero)"
    (or (gethash isa *insn-tiles*)
        (setf (gethash isa *insn-tiles*)
              (if result
                  (remove nil (mapcar (lambda (i) (insn-tile i result)) (isa-insn-list isa)))
                  (let ((base (remove nil (mapcar #'host-insn-tile (isa-insn-list isa)))))
                    (append base (insn-zero-aliases isa base)))))))

  (defvar *insn-tile-index* (make-hash-table :test 'eq) "an ISA -> a table of its tiles, :op -> tile")

  (defun insn-tile-of (isa op)
    "ISA's tile OP of INSN-TILES"
    (gethash op (or (gethash isa *insn-tile-index*)
                    (let ((h (make-hash-table :test #'equal)))
                      (dolist (tl (insn-tiles isa) (setf (gethash isa *insn-tile-index*) h))
                        (setf (gethash (getf tl :op) h) tl))))))

  (defun code-reader (tiles)
    "-> a tile of TILES whose value or traps read a register that a tile of TILES clobbers, and the
     register's name; nil when there is none"
    (let ((names (remove-duplicates (loop for tl in tiles append (remove-if-not #'symbolp (getf tl :clobbers))))))
      (labels ((read-of (x)
                 (and (consp x) (not (eq (car x) 'quote))
                      (or (and (member (car x) '(:flag :rf)) (consp (cdr x))
                               (find (second x) names :test #'core::same-name-p))
                          (some #'read-of x)))))
        (dolist (tl tiles nil)
          (let ((name (or (read-of (getf tl :body)) (read-of (getf tl :traps)))))
            (when name (return (values tl name))))))))

  (defun code-checked-tiles (isa tiles)
    "TILES, a function that gives the tiles of ISA's table, with each table it gives held to CODE-READER"
    (let ((checked nil))
      (lambda ()
        (let ((ts (funcall tiles)))
          (unless (eq ts checked)
            (multiple-value-bind (tl name) (code-reader ts)
              (when tl
                (error "~S: tile ~S reads ~A, which a tile of the same table clobbers (~S)" isa (getf tl :op) name
                       (getf (find-if (lambda (x) (member name (getf x :clobbers))) ts) :op))))
            (setq checked ts))
          ts))))

  (defvar *insn-projections* (make-hash-table :test 'eq) "an ISA -> its INSN-PROJECTION-TILES, all instructions'")

  (defun insn-projections (isa)
    "the projection tiles of every instruction of ISA with two or more results (INSN-PROJECTION-TILES), apart
     from its tiles: no cover takes one alone"
    (or (gethash isa *insn-projections*)
        (setf (gethash isa *insn-projections*)
              (loop for i in (isa-insn-list isa) append (insn-projection-tiles i)))))

  (defun static-field-expr-p (expr fields)
    "true when EXPR is a pure core arithmetic/bitwise expression built solely from
     integer constants and field symbols in FIELDS (including PC when present)"
    (cond ((integerp expr) t)
          ((symbolp expr) (and (assoc expr fields) t))
          ((consp expr)
           (and (member (car expr)
                        '(+ - * ash wrap sext logand logior logxor lognot
                          bit-at bit-field ldb dpb byte min max mod floor truncate rem))
                (every (lambda (sub) (static-field-expr-p sub fields)) (cdr expr))))
          (t nil)))

  (defun insn-leaf-p (expr kind fields)
    "is EXPR a free operand of KIND: a register for :i64; for (:field w) a
     guest field of at most w bits (FIELDS: ((name . width) ...)), a constant
     in [0, 2^w), or (when *FIELD-WIDTHS* is bound) a pure static field
     expression whose CONST-RANGE fits [0, 2^w)"
    (cond ((eq kind :i64) (and (consp expr) (or (eq (car expr) :reg)
                                                ;; a register of the guest's own (a slot: the 6502's S, a flag
                                                ;; as a register, front.lisp), held in a host register as a
                                                ;; GPR is (the bind target keeps it to the host's width)
                                                (and (eq (car expr) :slot) (uwidth expr) t))))
          ;; the :fpr file's register numbered by a field (header)
          ((eq kind :fpr) (and (consp expr) (eq (car expr) :rf) (consp (cddr expr)) (symbolp (third expr))))
          ;; another operand file's register numbered by a field (FILE-KIND: (:rf F width))
          ((and (consp kind) (eq (car kind) :rf))
           (and (consp expr) (eq (car expr) :rf) (eq (second expr) (second kind)) (consp (cddr expr))
                (symbolp (third expr))))
          ((and (consp kind) (eq (car kind) :field))
           (or (and (integerp expr) (<= 0 expr) (< expr (ash 1 (second kind))))
               (and (symbolp expr) (let ((w (cdr (assoc expr fields)))) (and w (<= w (second kind)))))
               (and *field-widths* (static-field-expr-p expr *field-widths*)
                    (multiple-value-bind (lo hi) (const-range expr)
                      (and lo (>= lo 0) hi (< hi (ash 1 (second kind))))))))
          (t nil)))

  (defun insn-operand-value (kind x)
    "operand X as a DEFINSN host's tile sees it, for an operand of KIND
     (PLAN-EXPR's OPERAND): a register its 64 bits, a field of w bits its
     low w bits"
    (cond ((member kind '(:i64 :fpr)) `(wrap 64 ,x))
          ((and (consp kind) (eq (car kind) :rf)) `(wrap ,(third kind) ,x))
          ((and (consp kind) (eq (car kind) :field)) `(wrap ,(second kind) ,x))
          (t x)))

  (defun insn-tile-cost (isa)
    "the cost of a tile of ISA while it has no cost model: 1, 2 for one that
     can trap"
    (lambda (op kind)
      (declare (ignore kind))
      (let ((tl (find op (insn-tiles isa) :key (lambda (x) (getf x :op)))))
        (if (and tl (getf tl :traps)) 2 1))))

  (defun insn-unit-cost (isa units)
    "the cost of a tile of ISA by its cost model: its instruction's UNITS (of the model, a keyword, and the
     name), 1 where the model has none, 2 more for one that can trap"
    (let ((model (intern (symbol-name isa) :keyword)))
      (lambda (op kind)
        (declare (ignore kind))
        (+ (or (funcall units model op) 1) (if (getf (insn-tile-of isa op) :traps) 2 0)))))

  ;; ---- a DEFINSN host's width facts -------------------------------------------------
  ;; What a host table states about its registers' width (x86.lisp and a64.lisp by hand, for 64 bits) comes
  ;; here from the ISA's own DEFREGS: an operand of kind :i64 is a register of the :gpr file, which holds W bits
  ;; (FILE-VALUE-WIDTH: 64 on RV64, 60 on the CDC 6600, 16 on the PDP-11). Its tiles' bodies are already in
  ;; those terms (WIDTH-NORMAL reads the same width). A guest value bound to such an operand must fit in W bits,
  ;; or the tile must read it only modulo 2^m, m <= W, or only as a signed W-bit value: the register then holds
  ;; (wrap W value). Anything wider is refused.

  (defun host-gpr-width (isa)
    "the bits a :gpr register of the DEFINSN ISA ISA holds, nil when it has no such file"
    (let ((f (find :gpr (core::find-regs isa) :key #'core::rf-role)))
      (and f (file-value-width isa f))))

  (defun host-gpr-storage (isa)
    "the storage bits of ISA's :gpr file, nil when it has no such file"
    (let ((f (find :gpr (core::find-regs isa) :key #'core::rf-role)))
      (and f (or (core::rf-storage f) (file-value-width isa f)))))

  (defun width-bind-target (w &optional (storage w))
    "the bind target (tile.lisp) of a host whose :i64 registers hold W bits (storage STORAGE when
     *GUEST-VALUE-WIDTHS* is nil)"
    (lambda (tile var kind sub)
      (let ((hw (if *guest-value-widths* w storage)))
        (cond ((not (eq kind :i64)) sub)
              ;; a register whose width the pair does not give (or a non-value-width pair whose guest
              ;; GPR value width fits HW, e.g. CDC 6600's 60-bit X registers in 64-bit storage): as it is
              ((and (consp sub) (eq (car sub) :reg)
                    (or (null (uwidth sub))
                        (and (not *guest-value-widths*) *prove-isa*
                             (let ((gw (host-gpr-width *prove-isa*))) (and gw (<= gw hw))))))
               sub)
              ((let ((u (uwidth sub))) (and u (<= u hw))) sub)
              ((let ((m (modular-width var (getf tile :body)))) (and m (<= m hw))) (simp `(wrap ,hw ,sub)))
              ((and (signed-only-p var hw (getf tile :body))
                    (or (not (static-p sub))
                        (multiple-value-bind (lo hi) (const-range sub)
                          (and lo (>= lo (- (ash 1 (1- hw)))) (< hi (ash 1 (1- hw)))))))
               (simp `(wrap ,hw ,sub)))
              (t :reject)))))

  (defun insn-unify-bind-val (var val bindings)
    (let ((b (assoc var bindings)))
      (cond ((null b) (acons var val bindings))
            ((equal (cdr b) val) bindings)
            (t :none))))

  (defun insn-unify-hook-apply (w pattern subject vars bindings)
    "apply DEFINSN host unify hook for register width W without escaping LABELS closures"
    (cond
      ;; (- pat) against a negative integer constant (e.g. SRLI/SRAI's (- shamt) vs -32)
      ((and (consp pattern) (eq (car pattern) '-) (= (length pattern) 2)
            (integerp subject) (< subject 0))
       (let ((pos (- subject)))
         (if (member (second pattern) vars)
             (insn-unify-bind-val (second pattern) pos bindings)
             (insn-unify-hook-apply w (second pattern) pos vars bindings))))
      ;; (sext k var) against a signed k-bit integer constant -> unsigned k-bit field value
      ((and (consp pattern) (eq (car pattern) 'sext) (= (length pattern) 3)
            (integerp (second pattern)) (member (third pattern) vars)
            (integerp subject)
            (let* ((k (second pattern)) (lim (ash 1 (1- k))))
              (and (>= subject (- lim)) (< subject lim))))
       (insn-unify-bind-val (third pattern) (ldb (byte (second pattern) 0) subject) bindings))
      ;; (wrap vw (sext k var)) against an integer constant representable as a k-bit signed immediate
      ((and (consp pattern) (eq (car pattern) 'wrap) (= (length pattern) 3)
            (integerp (second pattern)) (consp (third pattern))
            (eq (car (third pattern)) 'sext) (= (length (third pattern)) 3)
            (integerp (second (third pattern))) (member (third (third pattern)) vars)
            (integerp subject))
       (let* ((vw (second pattern)) (k (second (third pattern)))
              (imm (ldb (byte k 0) subject))
              (sv (if (logbitp (1- k) imm) (- imm (ash 1 k)) imm)))
         (if (eql (ldb (byte vw 0) sv) subject)
             (insn-unify-bind-val (third (third pattern)) imm bindings)
             :none)))
      ;; (wrap k var) against a value known <= k bits, or (logand sub (2^k - 1))
      ((and (consp pattern) (eq (car pattern) 'wrap) (= (length pattern) 3)
            (integerp (second pattern)) (member (third pattern) vars))
       (let ((k (second pattern)) (var (third pattern)))
         (cond ((and (integerp subject) (<= 0 subject) (< subject (ash 1 k)))
                (insn-unify-bind-val var subject bindings))
               ((and (consp subject) (eq (car subject) 'logand) (= (length subject) 3)
                     (eql (third subject) (1- (ash 1 k)))
                     (let ((u (uwidth (second subject)))) (and u (<= u w))))
                (insn-unify-bind-val var (second subject) bindings))
               ((and (not (integerp subject))
                     (or (let ((u (uwidth subject))) (and u (<= u k)))
                         (modular-wrap-fit-p subject k)))
                (insn-unify-bind-val var subject bindings))
               (t :none))))
      ;; (logand var (2^k - 1)) against (wrap k sub), an integer in [0, 2^k), or a value <= k bits
      ((and (consp pattern) (eq (car pattern) 'logand) (= (length pattern) 3)
            (member (second pattern) vars)
            (integerp (third pattern)) (> (third pattern) 0)
            (= (logand (third pattern) (1+ (third pattern))) 0))
       (let ((var (second pattern)) (m (third pattern)) (k (integer-length (third pattern))))
         (cond ((and (integerp subject) (<= 0 subject) (<= subject m))
                (insn-unify-bind-val var subject bindings))
               ((and (consp subject) (eq (car subject) 'wrap) (= (length subject) 3)
                     (eql (second subject) k)
                     (let ((u (uwidth (third subject)))) (and u (<= u w))))
                (insn-unify-bind-val var (third subject) bindings))
               ((and (not (integerp subject))
                     (or (let ((u (uwidth subject))) (and u (<= u k)))
                         (modular-wrap-fit-p subject k)))
                (insn-unify-bind-val var subject bindings))
               (t :none))))
      (t :none)))

  (defun insn-unify-hook (w)
    "unify hook for a DEFINSN host whose :i64 registers hold W bits: matches
     negated immediate fields ((- imm) vs -n), sign-extended immediate fields
     ((sext k imm) and (wrap vw (sext k imm)) vs integer constants), and narrow
     wraps/masks ((wrap k v) and (logand v (2^k - 1)))"
    (lambda (pattern subject vars bindings)
      (insn-unify-hook-apply w pattern subject vars bindings)))

  (defun insn-alternatives (w)
    "host-width-parameterized alternatives for a DEFINSN host whose :i64
     registers hold W bits, extending VOCABULARY-ALTERNATIVES with terminating
     width narrowing/sign-extension, bitwise complement and comparison identities"
    (let ((all-ones (1- (ash 1 w))))
      (lambda (expr kind)
        (let ((out (vocabulary-alternatives expr kind)))
          (when (and (eq kind :i64) (consp expr))
            ;; (wrap k x) on a wider W-bit host: logical shift-left then shift-right,
            ;; or via W-bit sign-extended k-bit op (matches RV64/LoongArch *W tiles);
            ;; skip when X already fits in k bits, is a nested wrap/logand, or is already a shift-truncate
            (when (and (eq (car expr) 'wrap) (= (length expr) 3)
                       (integerp (second expr)) (< 0 (second expr) w)
                       (not (static-p (third expr)))
                       (let ((x (third expr)))
                         (and (not (and (uwidth x) (<= (uwidth x) (second expr))))
                              (not (and (consp x) (member (car x) '(wrap logand))))
                              (not (and (consp x) (eq (car x) 'ash) (integerp (third x)) (< (third x) 0)
                                        (consp (second x)) (eq (car (second x)) 'wrap))))))
              (let* ((k (second expr)) (x (third expr)) (s (- w k))
                     (xw (if (let ((u (uwidth x))) (and u (<= u w))) x `(wrap ,w ,x))))
                (push `(ash (wrap ,w (ash ,xw ,s)) ,(- s)) out)
                (unless (and (consp x) (member (car x) '(sext wrap lognot)))
                  (push `(ash (wrap ,w (ash (wrap ,w (sext ,k ,x)) ,s)) ,(- s)) out))
                ;; narrow arithmetic right shift on a W-bit host without k-bit SRA:
                ;; sign-extend to W, shift right at W, then truncate back to k via shifts
                (when (and (consp x) (eq (car x) 'ash) (= (length x) 3)
                           (consp (second x)) (eq (car (second x)) 'sext) (eql (second (second x)) k))
                  (push `(ash (wrap ,w (ash (wrap ,w (ash (sext ,w (wrap ,w (sext ,k ,(third (second x)))))
                                                          ,(third x)))
                                            ,s))
                              ,(- s))
                        out))
                ;; narrow complement: XOR with all-ones, or NOR(y, y) once
                (when (and (consp x) (eq (car x) 'lognot) (= (length x) 2))
                  (let ((y (second x)))
                    (push `(wrap ,k (logxor ,y ,(1- (ash 1 k)))) out)
                    (push `(ash (wrap ,w (ash (logxor ,(if (let ((u (uwidth y))) (and u (<= u w))) y `(wrap ,w ,y))
                                                      ,all-ones)
                                              ,s))
                                ,(- s))
                          out)
                    (unless (and (consp y) (eq (car y) 'logior))
                      (push `(wrap ,k (lognot (logior ,y ,y))) out))))))
            ;; full-width complement: XOR with all-ones, or NOR(y, y) once
            (when (and (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) w)
                       (consp (third expr)) (eq (car (third expr)) 'lognot) (= (length (third expr)) 2))
              (let ((y (second (third expr))))
                (push `(logxor ,y ,all-ones) out)
                (unless (and (consp y) (eq (car y) 'logior))
                  (push `(wrap ,w (lognot (logior ,y ,y))) out))))
            ;; (wrap w (sext k x)) for 0 < k < w: shift-left then arithmetic shift-right, or (+ x 0) once
            (when (and (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) w)
                       (consp (third expr)) (eq (car (third expr)) 'sext) (= (length (third expr)) 3)
                       (integerp (second (third expr))) (< 0 (second (third expr)) w)
                       (not (static-p (third (third expr)))))
              (let* ((k (second (third expr))) (x (third (third expr))) (s (- w k)))
                (unless (and (consp x) (eq (car x) 'ash))
                  (push `(wrap ,w (ash (sext ,w (wrap ,w (ash ,x ,s))) ,(- s))) out))
                (unless (and (consp x) (eq (car x) '+))
                  (push `(wrap ,w (sext ,k (+ ,x 0))) out))))
            ;; (logand a (lognot b)) where a fits W bits -> (logand a (wrap W (lognot b)))
            (when (and (eq (car expr) 'logand) (= (length expr) 3)
                       (consp (third expr)) (eq (car (third expr)) 'lognot) (= (length (third expr)) 2)
                       (let ((u (uwidth (second expr)))) (and u (<= u w))))
              (push `(logand ,(second expr) (wrap ,w ,(third expr))) out))
            ;; (wrap k (logandc2 a b)) / (wrap k (logandc1 a b)) where the un-inverted operand fits k <= w bits
            (when (and (eq (car expr) 'wrap) (= (length expr) 3)
                       (integerp (second expr)) (<= (second expr) w)
                       (consp (third expr)) (= (length (third expr)) 3))
              (let ((k (second expr)) (op (car (third expr))) (a (second (third expr))) (b (third (third expr))))
                (cond ((and (eq op 'logandc2) (let ((ua (uwidth a))) (and ua (<= ua k))))
                       (push `(logand ,a (wrap ,w (lognot ,b))) out)
                       (push `(logand ,a (lognot ,b)) out))
                      ((and (eq op 'logandc1) (let ((ub (uwidth b))) (and ub (<= ub k))))
                       (push `(logand (wrap ,w (lognot ,a)) ,b) out)
                       (push `(logand (lognot ,a) ,b) out)))))
            ;; (logandc2 a b) == (logand a (lognot b)), (logandc1 a b) == (logand (lognot a) b)
            (when (and (eq (car expr) 'logandc2) (= (length expr) 3))
              (push `(logand ,(second expr) (wrap ,w (lognot ,(third expr)))) out))
            (when (and (eq (car expr) 'logandc1) (= (length expr) 3))
              (push `(logand (wrap ,w (lognot ,(second expr))) ,(third expr)) out))
            ;; constant-amount rotate: rotr <-> rotl, and shift-or-shift expansion
            (when (and (member (car expr) '(rotr rotl)) (= (length expr) 4)
                       (integerp (second expr)) (<= (second expr) w)
                       (integerp (fourth expr)) (< 0 (fourth expr) (second expr)))
              (let* ((n (second expr)) (x (third expr)) (c (fourth expr))
                     (v (if (let ((u (uwidth x))) (and u (<= u n))) x `(wrap ,n ,x))))
                (if (eq (car expr) 'rotr)
                    (progn
                      (push `(rotl ,n ,x ,(- n c)) out)
                      (push `(logior (ash ,v ,(- c)) (wrap ,n (ash ,v ,(- n c)))) out))
                    (progn
                      (push `(rotr ,n ,x ,(- n c)) out)
                      (push `(logior (wrap ,n (ash ,v ,c)) (ash ,v ,(- (- n c)))) out)))))
            ;; comparisons: lift narrower signed operands to W-bit signed; normalize > / <= / >= / = / /=
            (when (and (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr))
                       (= (length (second expr)) 3))
              (let ((cmp (car (second expr))) (a (second (second expr))) (b (third (second expr))))
                (when (member cmp '(< <= > >=))
                  (let ((a-s (and (consp a) (eq (car a) 'sext) (integerp (second a)) (< (second a) w)))
                        (b-s (and (consp b) (eq (car b) 'sext) (integerp (second b)) (< (second b) w))))
                    (when (or a-s b-s)
                      (push `(b2i (,cmp ,(if a-s `(sext ,w (wrap ,w ,a)) a)
                                        ,(if b-s `(sext ,w (wrap ,w ,b)) b)))
                            out))))
                (case cmp
                  (>  (push `(b2i (< ,b ,a)) out))
                  (<= (push `(logxor (b2i (< ,b ,a)) 1) out))
                  (>= (push `(logxor (b2i (< ,a ,b)) 1) out))
                  (=  (when (and (let ((ua (uwidth a))) (and ua (<= ua w)))
                                 (let ((ub (uwidth b))) (and ub (<= ub w))))
                        (push `(b2i (< (logxor ,a ,b) 1)) out)))
                  (/= (when (and (let ((ua (uwidth a))) (and ua (<= ua w)))
                                 (let ((ub (uwidth b))) (and ub (<= ub w))))
                        (push `(logxor (b2i (< (logxor ,a ,b) 1)) 1) out)))))))
          out))))

  (defun host-byte-entries (isa &optional forms measure)
    "Lengths for a DEFINSN host. Compound operations name their forms among tags and operands.
     MEASURE handles expansions whose emitted forms are not explicit in the operation."
    (unless isa (return-from host-byte-entries nil))
    (let ((cache (make-hash-table :test 'equal)))
      (labels ((size (name) (isa-insn-bytes isa name))
               (sum-forms (op)
                 (unless forms
                   (setq forms (make-hash-table :test 'eq))
                   (dolist (i (isa-insn-list isa)) (setf (gethash (insn-name i) forms) t)))
                 (let ((n nil))
                   (labels ((walk (x)
                              (cond ((consp x) (walk (car x)) (walk (cdr x)))
                                    ((and (symbolp x) (gethash x forms))
                                     (let ((b (size x)))
                                       (unless b (return-from sum-forms nil))
                                       (setq n (+ (or n 0) b)))))))
                     (walk op) n)))
               (bytes (op)
                 (multiple-value-bind (v hit) (gethash op cache)
                   (if hit v (setf (gethash op cache) (funcall (or measure #'sum-forms) op))))))
        (list :form-bytes #'size :tile-bytes #'bytes))))

  (defun register-host-bytes (key isa &optional forms measure)
    (loop for (k v) on (host-byte-entries isa forms measure) by #'cddr do (define-isel-host-entry key k v)))

  (defun insn-host (isa &rest entries)
    "the host table (tile.lisp) of the DEFINSN ISA ISA: its tiles, leaf
     kinds, cost, and its width facts from its :gpr file (HOST-GPR-WIDTH: the
     bind target, unify hook, and width alternatives) and operand view; ENTRIES,
     a table's keys, add to them or replace them (an ISA's own layer: MIPS's
     bind target). Its memory is the guest's unless ENTRIES declares :memory. Where ISA declares condition
     codes, a table with a tile that reads one another clobbers is an error"
    (let* ((w (or (host-gpr-width isa) 64))
           (s (or (host-gpr-storage isa) 64))
           (tiles (or (getf entries :tiles) (lambda () (insn-tiles isa)))))
      (append (list :tiles (if (core:regs-codes-p isa) (code-checked-tiles isa tiles) tiles))
              entries (host-byte-entries isa)
              (list :projections (lambda () (insn-projections isa))
                    :gpr-width w
                    :leaf-p #'insn-leaf-p :cost (insn-tile-cost isa)
                    :bind-target (width-bind-target w s)
                    :unify-hook (insn-unify-hook w)
                    :alternatives (insn-alternatives w)
                    :operand #'insn-operand-value)))))
