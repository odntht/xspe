;; SPU -> x86-64, the lane maps (src/isel/x86vec.lisp): the lane bodies the :v128 tiles carry,
;; read off the SDM; the SPU's lane maps covered through them by the generic front, each
;; covering proved by SAT against the instruction's semantics; the core identities the lane
;; cover tries; mutants the proofs must refute; the float/integer domain crossing priced.
(in-package :isel)

;; 1. the lane bodies of the :v128 tiles
(let ((*print-pretty* nil))
  (dolist (w '(8 16 32 64))
    (format t "lane tiles of ~D bits: ~D~%" w (length (x86-vec-width-tiles w))))
  (dolist (n '("PADDD.XMM.XMM/M128" "PCMPGTD.XMM.XMM/M128" "PMULLD.XMM.XMM/M128" "PMADDWD.XMM.XMM/M128"
               "PSRAD.XMM.IMM8" "PAVGB.XMM.XMM/M128" "PANDN.XMM.XMM/M128"))
    (let ((tl (find-if (lambda (x) (and (symbolp (getf x :op)) (string= (symbol-name (getf x :op)) n))) (x86-tiles))))
      (format t "~(~A~):~{ ~S~}~%" n (mapcar (lambda (l) (list (first l) (third l))) (getf tl :lanes)))))
  ;; a form whose lane k reads another lane is no lane map
  (dolist (n '(isa.x86::pshufd.xmm.xmm/m128.imm8 isa.x86::psrldq.xmm.imm8 isa.x86::pmovsxwd.xmm.xmm/m64))
    (format t "~(~A~) lanes:~{ ~D~}~%" n (mapcar #'first (x86-form-lanes (isa.x86:find-x86-form n))))))

;; 2. the float/integer domain crossing: a float-domain form costs a cycle more among integers
(let ((*print-pretty* nil))
  (dolist (p '((isa.x86::pand.xmm.xmm/m128 isa.x86::andps.xmm.xmm/m128)
               (isa.x86::pxor.xmm.xmm/m128 isa.x86::xorps.xmm.xmm/m128)
               (isa.x86::pextrd.r/m32.xmm.imm8 isa.x86::extractps.reg/m32.xmm.imm8)))
    (format t "~(~A~) ~D, ~(~A~) ~D (float domain ~A), as a float ~D~%" (first p) (x86-cost (first p) :v128)
            (second p) (x86-cost (second p) :v128) (and (x86-float-domain-p (second p)) t)
            (x86-cost (second p) :f32))))

;; 3. the SPU's lane maps and constants, covered through the :v128 tiles' lanes, and proved
(defparameter *lane-names*
  (mapcar (lambda (n) (intern (symbol-name n) :isa.spu))
          '(a ah ai ahi sf sfh sfi sfhi cg bg mpy mpyu mpyi mpyui mpya mpyh mpyhh mpyhha mpyhhu mpyhhau
            xsbh xshw avgb and or xor andc orc nand nor eqv andi andhi andbi ori orhi orbi xori xorhi xorbi
            il ilh ilhu ila iohl selb shli shlhi roti rothi rotmi rothmi rotmai rotmahi
            ceq ceqh ceqb ceqi ceqhi ceqbi cgt cgth cgtb cgti cgthi cgtbi clgt clgth clgtb clgti clgthi clgtbi)))
(defparameter *lane-tilings* (auto-pair-tilings-of 'isa.spu::spu :x86 *lane-names*))
(print-auto-pair-tilings 'isa.spu::spu :x86 :names *lane-names*)
(print-auto-pair-proofs "spu -> x86-64" 'isa.spu::spu :x86 :names *lane-names*)

;; 4. the identities X86-LANE-ALTERNATIVES uses, over 32-bit lanes, and a wrong one of several
(defun show-identity (what a b fields)
  (format t "~A: ~(~A~)~%" what (car (prove-same a b :fields fields))))
(let ((xy '((x . 32) (y . 32))) (xn '((x . 32) (n . 6))))
  (show-identity "unsigned > is signed > of the flipped operands"
                 '(if (> x y) 1 0) '(if (> (sext 32 (logxor x 2147483648)) (sext 32 (logxor y 2147483648))) 1 0) xy)
  (show-identity "  flipped by 2^30 (wrong)"
                 '(if (> x y) 1 0) '(if (> (sext 32 (logxor x 1073741824)) (sext 32 (logxor y 1073741824))) 1 0) xy)
  (show-identity "a shift left past the lane is 0"
                 '(wrap 32 (ash x n)) '(if (> n 31) 0 (wrap 32 (ash x n))) xn)
  (show-identity "an arithmetic shift past the lane is the sign"
                 '(wrap 32 (ash (sext 32 x) (- n))) '(wrap 32 (ash (sext 32 x) (- (if (> n 31) 32 n)))) xn)
  (show-identity "  clamped to 30 (wrong)"
                 '(wrap 32 (ash (sext 32 x) (- n))) '(wrap 32 (ash (sext 32 x) (- (if (> n 31) 30 n)))) xn)
  (show-identity "a narrow sign extension is two shifts"
                 '(wrap 32 (sext 16 x)) '(wrap 32 (ash (sext 32 (wrap 32 (ash x 16))) (- 16))) '((x . 32)))
  (show-identity "the top half's sign extension is one arithmetic shift"
                 '(wrap 32 (sext 16 (bit-field x 16 16))) '(wrap 32 (ash (sext 32 x) (- 16))) '((x . 32)))
  ;; (the count 32 - n of 1 to 32 written (wrap 6 ...): the prover bounds a variable shift count by its width)
  (show-identity "a rotate is two shifts"
                 '(rotl 32 x n) '(logior (wrap 32 (ash x n)) (ash x (- (wrap 6 (- 32 n))))) '((x . 32) (n . 5)))
  (show-identity "  with the right shift one short (wrong)"
                 '(rotl 32 x n) '(logior (wrap 32 (ash x n)) (ash x (- (wrap 6 (- 31 n))))) '((x . 32) (n . 5)))
  (show-identity "a 0/1 lane is the all-ones lane shifted down"
                 '(b2i (< x y)) '(wrap 32 (ash (if (< x y) 4294967295 0) (- 31))) xy)
  (show-identity "a complement is an exclusive or with all ones"
                 '(wrap 32 (lognot x)) '(logxor x 4294967295) '((x . 32)))
  (show-identity "a choice of a lane and 0 is the lane and-ed with the test's mask"
                 '(if (> x y) z 0) '(logand (if (> x y) 4294967295 0) z) '((x . 32) (y . 32) (z . 32)))
  (show-identity "a choice of 0 and a lane is the lane and-ed with the mask's complement"
                 '(if (> x y) 0 z) '(logand (logxor (if (> x y) 4294967295 0) 4294967295) z)
                 '((x . 32) (y . 32) (z . 32)))
  (show-identity "  with the mask not complemented (wrong)"
                 '(if (> x y) 0 z) '(logand (if (> x y) 4294967295 0) z) '((x . 32) (y . 32) (z . 32)))
  (show-identity "a bit field is a shift and a mask"
                 '(bit-field x 5 9) '(logand (wrap 32 (ash x (- 5))) 511) '((x . 32)))
  ;; a bit test whose index the index vectors give (fsm, fsmh, fsmb: X86-NARROW-BIT-TESTS)
  (show-identity "a bit index below the lane tests the lane's bits"
                 '(if (logbitp k x) 1 0) '(if (logbitp k (wrap 16 x)) 1 0) '((x . 32) (k . 4)))
  (show-identity "  an index up to 31 (wrong)"
                 '(if (logbitp k x) 1 0) '(if (logbitp k (wrap 16 x)) 1 0) '((x . 32) (k . 5)))
  (show-identity "a bit of a wider value is bit k mod 8 of its byte k div 8"
                 '(if (logbitp k x) 1 0) '(if (logbitp (logand k 7) (lane-le 8 x (ash k -3))) 1 0)
                 '((x . 16) (k . 4)))
  (show-identity "  its byte k div 4 (wrong)"
                 '(if (logbitp k x) 1 0) '(if (logbitp (logand k 7) (lane-le 8 x (ash k -2))) 1 0)
                 '((x . 16) (k . 4)))
  (show-identity "a bit tested at a variable index is the lane masked against 0"
                 '(if (logbitp k x) 255 0) '(if (= (logand x (wrap 8 (ash 1 k))) 0) 0 255) '((x . 8) (k . 3)))
  (show-identity "a two-table big-endian byte gather flips bits 0..3 of the index"
                 '(if (logbitp 4 c) (lane-le 8 b (- 15 (bit-field c 0 4))) (lane-le 8 a (- 15 (bit-field c 0 4))))
                 '(let ((k (logxor c 15)))
                    (if (= (logand k 16) 16) (lane-le 8 b (logand k 15)) (lane-le 8 a (logand k 15))))
                 '((c . 8) (a . 128) (b . 128)))
  (show-identity "  lower bits flipped by 14 (wrong)"
                 '(if (logbitp 4 c) (lane-le 8 b (- 15 (bit-field c 0 4))) (lane-le 8 a (- 15 (bit-field c 0 4))))
                 '(let ((k (logxor c 14)))
                    (if (= (logand k 16) 16) (lane-le 8 b (logand k 15)) (lane-le 8 a (logand k 15))))
                 '((c . 8) (a . 128) (b . 128))))

;; the clamp is put on a count once: the alternatives of a clamped shift clamp it no further (an if of
;; known values is known, so a clamp of the clamp would nest without end; ahi's search never ended)
(let ((*print-pretty* nil) (*lane-leaves* '(x)) (*field-widths* '((n . 4))))
  (format t "alternatives of a clamped arithmetic shift that clamp again: ~D~%"
          (count-if (lambda (e) (search "(IF (> (IF" (format nil "~S" e)))
                    (x86-lane-alternatives '(wrap 16 (ash (sext 16 x) (- (if (> n 15) 16 n)))) :lane16))))
;; 5. mutants: a covering proved with the body of one tile its plan uses changed must be refuted. The tile is
;; found in the plan, so the check follows the plans when they take other forms
(defun plan-names-p (op form)
  "whether the plan FORM applies the host form OP"
  (cond ((consp form) (or (plan-names-p op (car form)) (plan-names-p op (cdr form))))
        (t (eq op form))))
(defun mutant-proof (name from to)
  "NAME's plan proved again with FROM as TO in the body of the first tile it uses that has FROM"
  (let* ((n (intern (symbol-name name) :isa.spu))
         (v (second (assoc n *lane-tilings*)))
         (used (find-if (lambda (tl)
                          (and (getf tl :op) (symbolp (getf tl :op)) (plan-names-p (getf tl :op) (third v))
                               (not (equal (subst to from (getf tl :body)) (getf tl :body)))))
                        (x86-tiles)))
         (*x86-tiles* (mapcar (lambda (tl)
                                (if (and used (eq (getf tl :op) (getf used :op)))
                                    (list* :op (getf tl :op) :body (subst to from (getf tl :body))
                                           (loop for (k val) on tl by #'cddr
                                                 unless (member k '(:op :body)) append (list k val)))
                                    tl))
                              (x86-tiles))))
    (format t "~(~A~) with ~(~A~)'s ~(~S~) as ~(~S~): ~(~A~)~%" name (if used (getf used :op) "no tile of its plan") from to
            (cond ((null v) :not-covered)
                  ((null used) :nothing-changed)
                  (t (car (prove-guest-variant 'isa.spu::spu (isel-host :x86) n v)))))))
(mutant-proof 'ai '+ '-)
(mutant-proof 'clgt '> '>=)
(mutant-proof 'rotmai 'sext 'wrap)
;; (logand -> logior: selb's VPTERNLOGD has disjoint minterms, so a logior -> logxor mutant would still be the
;; same function)
(mutant-proof 'andc 'logand 'logior)
(mutant-proof 'selb 'logand 'logior)
(mutant-proof 'mpyhhu '- '+)

;; 6. a 128-bit byte gather by a constant control (permute.lisp's PERM-COVER): the local store's
;;    big-endian quadwords through PSHUFB, its control found from the SDM body; a byte rotate
;;    or shift by an immediate count through it too, the control a choice on the count; the
;;    insertion controls (cbd ... cdx) as a map over the lane index vector with the address's
;;    bits splatted (PEXTRD, ADD, AND, MOVQ, VPBROADCASTB, PCMPEQB, blends); shufb via VPERMI2B
;;    on ra and rb (or masked blends of PSHUFB's lane when AVX-512VBMI+VL is absent); and the
;;    store an ordinary one (VMOVNTDQ, a non-temporal store, is weakly ordered: never selected)
(let ((*print-pretty* nil) (names (list 'isa.spu::lqa 'isa.spu::stqa 'isa.spu::rotqbyi 'isa.spu::shlqbyi
                                      'isa.spu::cbd 'isa.spu::chd 'isa.spu::cwd 'isa.spu::cdd 'isa.spu::cbx 'isa.spu::chx 'isa.spu::cwx 'isa.spu::cdx
                                      'isa.spu::shufb)))
  (format t "gather tiles:~{ ~(~A~)~}~%"
          (mapcar (lambda (g) (getf (first g) :op))
                  (remove-if-not (lambda (g) (search "SHUFB" (symbol-name (getf (first g) :op)))) (perm-gather-forms (x86-tiles)))))
  (format t "weakly ordered: vmovntdq ~A, movntdq ~A, movdqa ~A~%"
          (and (x86-weakly-ordered-p (isa.x86:find-x86-form 'isa.x86::vmovntdq.m128.xmm)) t)
          (and (x86-weakly-ordered-p (isa.x86:find-x86-form 'isa.x86::movntdq.m128.xmm)) t)
          (and (x86-weakly-ordered-p (isa.x86:find-x86-form 'isa.x86::movdqa.xmm/m128.xmm)) t))
  (print-auto-pair-tilings 'isa.spu::spu :x86 :names names)
  (print-auto-pair-proofs "spu -> x86-64" 'isa.spu::spu :x86 :names names))

;; 7. a lane body CANON reads as a map over the lane index only when, canonical, it is in the
;; core vocabulary: an ISA's macro that spells core forms (the SPU's lane-mask) is put in, one
;; that reads state no leaf names (the local store's ls-byte, the R5900's (vf r l) of VU0) is not
(let ((*print-pretty* nil))
  (format t "canon of lanes from their index: ~S~%"
          (car (canon '(vlanes-be 8 (i) (let ((c (lane-be 8 (:reg isa.spu::rc) i)))
                                          (cond ((= (logand c 3) 0) (lane-be 8 (:reg isa.spu::ra) i)) (t 0)))))))
  (format t "  with an ISA's macro of core forms in the body: ~S~%"
          (car (canon '(vlanes-be 8 (i) (isa.spu::lane-mask 8 (logbitp i 5))))))
  (format t "  with an ISA's macro that reads state: ~S~%"
          (car (canon '(vlanes-be 8 (i) (isa.spu::ls-byte i))))))
;; 8. values known when the instruction is translated (STATIC-P), as a lane constant reads them: the
;; fields, a pure function of them and an if among them, not a register
(let ((*print-pretty* nil) (*field-widths* '((isa.spu::i16 . 16) (isa.spu::i7 . 7))))
  (dolist (x '((logbitp 3 isa.spu::i16) (if (logbitp 3 isa.spu::i16) 255 0)
               (logior 1 (if (= isa.spu::i7 0) isa.spu::i16 (+ isa.spu::i16 1)))
               (if (logbitp 3 isa.spu::i16) (:reg isa.spu::ra) 0)))
    (format t "known at translation ~S: ~S~%" x (and (static-p x) t))))

;; 6. the quadword bit shifts and rotates (#342): a 128-bit value moved by under 64 bits is one map of
;;    64-bit lanes (X86-FUNNEL-ALTERNATIVES); two lanes shifted together are VPSHLD's or VPSHRD's
;;    concatenation (X86-LANE-ALTERNATIVES); each with a wrong one. (64 - n, of 1 to 64, written
;;    (wrap 7 ...): the prover bounds a variable shift count by its width)
(let ((xn '((x . 128) (n . 6))) (abn '((a . 64) (b . 64) (n . 6))))
  (show-identity "a 128-bit rotate by under 64 is a map of 64-bit lanes and the lanes swapped"
                 '(rotl 128 x n)
                 '(vmap 64 (lambda (a b) (logior (wrap 64 (ash a n)) (ash b (- (wrap 7 (- 64 n)))))) x (rotl 128 x 64)) xn)
  (show-identity "  the lanes not swapped (wrong)"
                 '(rotl 128 x n)
                 '(vmap 64 (lambda (a b) (logior (wrap 64 (ash a n)) (ash b (- (wrap 7 (- 64 n)))))) x x) xn)
  (show-identity "a 128-bit left shift by under 64, the lanes moved up"
                 '(wrap 128 (ash x n))
                 '(vmap 64 (lambda (a b) (logior (wrap 64 (ash a n)) (ash b (- (wrap 7 (- 64 n)))))) x (wrap 128 (ash x 64))) xn)
  (show-identity "a 128-bit right shift by under 64, the lanes moved down"
                 '(ash x (- n))
                 '(vmap 64 (lambda (a b) (logior (ash a (- n)) (wrap 64 (ash b (wrap 7 (- 64 n)))))) x (ash x -64)) xn)
  (show-identity "two lanes shifted left together: their concatenation's high half"
                 '(logior (wrap 64 (ash a n)) (ash b (- (wrap 7 (- 64 n)))))
                 '(bit-field (ash (logior (ash a 64) b) (logand n 63)) 64 64) abn)
  (show-identity "two lanes shifted right together: their concatenation's low half"
                 '(logior (ash a (- n)) (wrap 64 (ash b (wrap 7 (- 64 n)))))
                 '(wrap 64 (ash (logior (ash b 64) a) (- (logand n 63)))) abn)
  (show-identity "  the halves the other way round (wrong)"
                 '(logior (ash a (- n)) (wrap 64 (ash b (wrap 7 (- 64 n)))))
                 '(wrap 64 (ash (logior (ash a 64) b) (- (logand n 63)))) abn))
;; a lane variable of a known width has that range where a lane cover gives it (*RANGE-LEAF*; a
;; lifted count of 3 bits: 0 to 7)
(let ((*range-leaf* (lambda (x) (and (eq x 's0) 3))))
  (format t "the range of a 3-bit lane variable: ~{~D~^ to ~}~%" (multiple-value-list (const-range 's0))))

;; 7. AVX-512BW+VL byte masks (#342): VPMOVB2M, VPMOVM2B and 16-bit opmask logic
;;    through :k64, proved by SAT, and falling back when opmask tiles are absent
(with-isel-host ((isel-host :x86))
  (let* ((*print-pretty* nil)
         (*static-p* #'static-p)
         (*uwidth-leaf* (lambda (x) (if (equal x '(:reg g)) 64 128)))
         (*leaf-p* (lambda (e k l)
                     (declare (ignore l))
                     (cond ((and (eq k :i64) (equal e '(:reg g))) t)
                           ((and (eq k :v128) (consp e) (eq (car e) :reg) (not (equal e '(:reg g)))) t)
                           (t (x86-leaf-p e k nil)))))
         (*leaf-cost* #'x86-leaf-cost)
         (b2m (lambda (r)
                `(logior ,@(loop for i from 15 downto 0
                                 collect `(ash (bit-at (lane-le 8 ,r ,i) 7) ,i)))))
         (e-b2m (funcall b2m '(:reg a)))
         (e-exp '(vmap 8 (lambda (idx) (if (logbitp idx (wrap 16 (:reg g))) 255 0))
                       #x0F0E0D0C0B0A09080706050403020100))
         (e-kand `(vmap 8 (lambda (idx)
                            (if (logbitp idx (logand ,e-b2m ,(funcall b2m '(:reg b)))) 255 0))
                        #x0F0E0D0C0B0A09080706050403020100))
         (e-wrong `(vmap 8 (lambda (idx)
                             (if (logbitp idx (logior ,e-b2m ,(funcall b2m '(:reg b)))) 255 0))
                         #x0F0E0D0C0B0A09080706050403020100)))
    (multiple-value-bind (c1 p1) (cover (simp e-b2m) :k64 nil (make-hash-table :test 'equal))
      (format t "vpmovb2m :k64 [~D]: ~S (~(~A~))~%" c1 p1
              (car (prove-same `(wrap 64 ,e-b2m) (plan-expr p1 (x86-tiles) #'x86-operand-value)
                               :fields '(((:reg a) . 128))))))
    (multiple-value-bind (c2 p2) (cover (simp e-exp) :v128 nil (make-hash-table :test 'equal))
      (format t "vpmovm2b [~D]: ~S (~(~A~))~%" c2 p2
              (car (prove-same e-exp (plan-expr p2 (x86-tiles) #'x86-operand-value)
                               :fields '(((:reg g) . 64))))))
    (multiple-value-bind (c3 p3) (cover (simp e-kand) :v128 nil (make-hash-table :test 'equal))
      (format t "b2m+kandw+m2b [~D]: ~S (~(~A~))~%" c3 p3
              (car (prove-same e-kand (plan-expr p3 (x86-tiles) #'x86-operand-value)
                               :fields '(((:reg a) . 128) ((:reg b) . 128)))))
      (format t "  against logior (wrong): ~(~A~)~%"
              (car (prove-same e-wrong (plan-expr p3 (x86-tiles) #'x86-operand-value)
                               :fields '(((:reg a) . 128) ((:reg b) . 128))))))
    (let ((*x86-tiles* (remove-if (lambda (tl) (or (eq (getf tl :rkind) :k64)
                                                    (member :k64 (getf tl :okinds))))
                                  (x86-tiles))))
      (format t "without :avx512bw, b2m=~S, exp=~S~%"
              (cover (simp e-b2m) :k64 nil (make-hash-table :test 'equal))
              (cover (simp e-exp) :v128 nil (make-hash-table :test 'equal))))))

;; 8. GFNI (#342): GF(2)-affine 8-bit lane maps synthesized via HOLES-GF2-AFFINE
;;    as VGF2P8AFFINEQB (:avx :gfni) or GF2P8AFFINEQB (:gfni), proved by SAT,
;;    with nonlinear rejection and fallback when GFNI tiles are absent
(with-isel-host ((isel-host :x86))
  (let* ((*print-pretty* nil)
         (*static-p* #'static-p)
         (*uwidth-leaf* (lambda (x) (declare (ignore x)) 128))
         (*leaf-p* (lambda (e k l)
                     (declare (ignore l))
                     (cond ((and (eq k :v128) (consp e) (eq (car e) :reg)) t)
                           (t (x86-leaf-p e k nil)))))
         (*leaf-cost* #'x86-leaf-cost)
         (e-rbit '(vmap 8 (lambda (x) (bitrev 8 x)) (:reg a)))
         (e-aes '(vmap 8 (lambda (x) (logxor x (rotl 8 x 1) (rotl 8 x 2) (rotl 8 x 3) (rotl 8 x 4) #x63))
                       (:reg a)))
         (e-aes-wrong '(vmap 8 (lambda (x) (logxor x (rotl 8 x 1) (rotl 8 x 2) (rotl 8 x 3) (rotl 8 x 4) #x62))
                             (:reg a)))
         (e-par '(vmap 8 (lambda (x) (logand (popcnt 8 x) 1)) (:reg a)))
         (e-nl '(vmap 8 (lambda (x) (logand (* x x) 255)) (:reg a))))
    (dolist (case (list (cons "rbit" e-rbit) (cons "aes" e-aes) (cons "parity" e-par)))
      (multiple-value-bind (c p) (cover (simp (cdr case)) :v128 nil (make-hash-table :test 'equal))
        (format t "gfni ~A [~D]: ~S (~(~A~))~%" (car case) c p
                (car (prove-same (cdr case) (plan-expr p (x86-tiles) #'x86-operand-value)
                                 :fields '(((:reg a) . 128)))))
        (when (string= (car case) "aes")
          (format t "  aes against wrong imm8 #x62: ~(~A~)~%"
                  (car (prove-same e-aes-wrong (plan-expr p (x86-tiles) #'x86-operand-value)
                                   :fields '(((:reg a) . 128))))))))
    (format t "gfni nonlinear x*x: ~S~%"
            (cover (simp e-nl) :v128 nil (make-hash-table :test 'equal)))
    (let ((*x86-tiles* (remove 'isa.x86::vgf2p8affineqb.xmm.xmm.xmm/m128.imm8
                               (x86-tiles) :key (lambda (tl) (getf tl :op)))))
      (multiple-value-bind (c p) (cover (simp e-rbit) :v128 nil (make-hash-table :test 'equal))
        (format t "gfni without :avx, rbit [~D]: ~S (~(~A~))~%" c p
                (car (prove-same e-rbit (plan-expr p (x86-tiles) #'x86-operand-value)
                                 :fields '(((:reg a) . 128)))))))
    (let ((*x86-tiles* (remove-if (lambda (tl)
                                    (member (getf tl :op)
                                            '(isa.x86::vgf2p8affineqb.xmm.xmm.xmm/m128.imm8
                                              isa.x86::gf2p8affineqb.xmm.xmm/m128.imm8)))
                                  (x86-tiles))))
      (format t "without :gfni, rbit=~S~%"
              (cover (simp e-rbit) :v128 nil (make-hash-table :test 'equal))))))

