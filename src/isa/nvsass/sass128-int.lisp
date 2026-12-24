;;;; sass128-int.lisp - Unified 128-bit NVSASS integer ALU and uniform datapath instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Replaces duplicate sm86-int.lisp and sm89-int.lisp. Preserves SM86's 32-bit
;;;; limb carry/product forms (needed where SPIR-V spvxl lacks 64-bit integers)
;;;; alongside SM89's 64-bit forms verified against [DOCUMENTSASS] sm_89_instructions.txt.

(in-package :isa.nvsass)

;;; ---- Shared arithmetic / byte-permute helpers ------------------------------

;;; An operand with its negation (the Sail's SrcInt): 0 - v
(defmacro int-neg (v n) `(if (= ,n 1) (wrap 32 (- 0 ,v)) ,v))

;;; SM86 two's/one's complement 33-bit limb helpers
(defmacro term33-lo (v n x)
  `(if (= ,n 1) (if (= ,x 1) (logxor ,v #xFFFFFFFF) (wrap 32 (- 0 ,v))) ,v))
(defmacro term33-hi (v n x)
  `(if (= ,n 1) (if (= ,x 1) 0 (b2i (= ,v 0))) 0))

;;; 64-bit product split into 32-bit limbs (SPIR-V has no 64-bit integer path in spvxl)
(defmacro product32 (a na b nb)
  `(let* ((x (int-neg ,a ,na)) (y (int-neg ,b ,nb))
          (lo (wrap 32 (* x y)))
          (hi (if (= signed 1)
                  (bit-field (* (sext 32 x) (sext 32 y)) 32 32)
                  (bit-field (* x y) 32 32))))
     (values lo hi)))

;;; SM89 33/64-bit integer helpers
(defmacro term33 (v n x) `(if (= ,n 1) (+ (logxor ,v #xFFFFFFFF) (- 1 ,x)) ,v))
(defmacro product64 (a na b nb)
  `(let ((x (int-neg ,a ,na)) (y (int-neg ,b ,nb)))
     (if (= signed 1) (wrap 64 (* (sext 32 x) (sext 32 y))) (* x y))))

(defmacro sm86-prmt-byte (a c sel k)
  `(let* ((src (if (= (bit-at ,sel ,(+ (* 4 k) 2)) 1) ,c ,a))
          (v (bit-field src (ash (bit-field ,sel ,(* 4 k) 2) 3) 8)))
     (if (= (bit-at ,sel ,(+ (* 4 k) 3)) 1) (if (= (bit-at v 7) 1) #xFF 0) v)))

(defmacro sm89-prmt-byte (a c sel k)
  `(let* ((nib (bit-field ,sel ,(* 4 k) 4))
          (v (bit-field (if (= (bit-at nib 2) 1) ,c ,a) (* 8 (bit-field nib 0 2)) 8)))
     (if (= (bit-at nib 3) 1) (* 255 (bit-at v 7)) v)))

(defmacro up2ur-body (mask-expr)
  `(let* ((m (wrap 8 ,mask-expr)) (sh (* 8 byte-sel))
          (prs (logand m (logior #x80 (reg upr)))))
     (set-dst 1 (wrap 32 (logior (logand (reg ugpr (wrap 6 ra)) (lognot (ash m sh))) (ash prs sh))))))

;;; ---- Unified Integer ALU Definition Macro --------------------------------

(defmacro define-sass128-int (isa)
  "Define integer ALU and uniform datapath semantics for 128-bit NVSASS ISA."
  (let* ((isa-sym (%sass128-sym isa))
         (is-sm89 (eq isa-sym 'sm89))
         (def-mac (%sass128-sym "DEF" isa-sym))
         (defalu-mac (%sass128-sym "DEF" isa-sym "-ALU"))
         (uguard-mac (%sass128-sym isa-sym "-UNIFORM-GUARD"))
         (ualu-var (%sass128-gvar isa-sym "-UALU")))
    `(progn
       ;; ---- Shared instructions (identical across SM86 and SM89) ------------
       (,defalu-mac sel (:doc "SEL: a where the predicate at 87 holds, else b")
         (set-dst uni (if (= (pred-at uni pred-s pred-s-not) 1) op-a op-b)))

       (,defalu-mac popc (:doc "POPC: the bits set of b, inverted first with inv")
         (set-dst uni (popcnt 32 (if (= inv 1) (wrap 32 (lognot op-b)) op-b))))

       (,defalu-mac brev (:doc "BREV: b's bits reversed")
         (set-dst uni (bitrev 32 op-b)))

       (,defalu-mac iabs (:doc "IABS: the absolute value of b (of -2^31: itself)")
         (set-dst uni (if (= (bit-at op-b 31) 1) (wrap 32 (- 0 op-b)) op-b)))

       (,defalu-mac mov (:doc "MOV: b")
         (if (/= lanes 15) (raise :not-described) (set-dst uni op-b)))

       (,defalu-mac p2r (:doc "P2R: the predicates under a mask into a byte of a"
                         :refused (p2r-rr p2r-cr p2r-ur))
         (let* ((m (wrap 8 op-b)) (sh (* 8 byte-sel))
                (prs (logand m (logior #x80 (if (= uni 1) (reg upr) (reg pr))))))
           (set-dst uni (wrap 32 (logior (logand op-a (lognot (ash m sh))) (ash prs sh))))))

       ;; UP2UR uses encoding form 1 of execute_P2R (not prefixed U<BASE>, so declared directly).
       (,uguard-mac up2ur-rr up2ur-ri up2ur-ir)
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq ,ualu-var (union '(up2ur-rr up2ur-ri up2ur-ir) ,ualu-var)))

       (,def-mac up2ur-rr (:doc "UP2UR: uniform predicates under a uniform register mask into a byte of a")
         (up2ur-body (reg ugpr (wrap 6 rb))))
       (,def-mac up2ur-ri (:doc "UP2UR: uniform predicates under a uniform register mask (ri form) into a byte of a")
         (up2ur-body (reg ugpr (wrap 6 rb))))
       (,def-mac up2ur-ir (:doc "UP2UR: uniform predicates under an immediate mask into a byte of a")
         (up2ur-body imm))

       ;; HYPOTHESIS: a program gives R2UR a register equal across active lanes;
       ;; where lanes differ, warp step leaves the last active lane's value.
       (,def-mac r2ur (:doc "R2UR: a register into a uniform register")
         (set-reg ugpr urd (reg gpr ra)))

       ;; ---- ISA-specific width / SPIR-V limb implementations ----------------
       ,@(if is-sm89
             `((,defalu-mac iadd3 (:doc "IADD3: a + b + c, the carries out in p and q, two carries in with .X")
                 (let ((s (+ (term33 op-a neg-a x) (term33 op-b neg-b x) (term33 op-c neg-c x)
                             (* x (+ (pred-at uni carry-1 carry-1-not) (pred-at uni carry-0 carry-0-not))))))
                   (set-dst uni (wrap 32 s))
                   (set-pred-at uni p (b2i (>= s #x100000000)))
                   (set-pred-at uni q (b2i (>= s #x200000000)))))

               (,defalu-mac imad (:doc "IMAD: a * b + c, the carry in at 87 with .X")
                 (if (/= p 7)
                     (raise :not-described)
                     (set-dst uni (wrap 32 (+ (wrap 32 (* (int-neg op-a neg-a) (int-neg op-b neg-b)))
                                              (if (and (= x 1) (= neg-c 1)) (logxor op-c #xFFFFFFFF) (int-neg op-c neg-c))
                                              (* x (pred-at uni carry-1 carry-1-not)))))))

               (,defalu-mac imad-wide (:doc "IMAD.WIDE: a * b + the pair at c into a pair, the carry out in p"
                                       :refused (imad-wide-ri uimad-wide-ri))
                 (let* ((m (product64 op-a neg-a op-b neg-b))
                        (c (logior (ash op-c-next 32) op-c))
                        (cin (* x (pred-at uni carry-1 carry-1-not)))
                        (s (wrap 64 (+ m c cin))))
                   (set-pred-at uni p (carry-out 64 m c cin))
                   (set-dst uni (wrap 32 s))
                   (set-dst-next uni (bit-field s 32 32))))

               (,defalu-mac imad-hi (:doc "IMAD.HI: the high word of a * b + c (c in the 64-bit sum), the carry out in p")
                 (let* ((m (product64 op-a neg-a op-b neg-b))
                        (c0 (int-neg op-c neg-c))
                        (c (if (= signed 1) (wrap 64 (sext 32 c0)) c0))
                        (cin (* x (pred-at uni carry-1 carry-1-not))))
                   (set-pred-at uni p (carry-out 64 m c cin))
                   (set-dst uni (bit-field (+ m c cin) 32 32))))

               (,defalu-mac imnmx (:doc "IMNMX: the minimum of a and b where the predicate at 87 holds, else the maximum")
                 (if (or (/= x 0) (/= pred-x 7) (/= pred-x-not 1) (/= p 7) (/= q 7))
                     (raise :not-described)
                     (let ((a op-a) (b op-b) (m (pred-at uni pred-s pred-s-not)))
                       (set-dst uni (if (= signed 1)
                                        (wrap 32 (if (= m 1) (min (sext 32 a) (sext 32 b)) (max (sext 32 a) (sext 32 b))))
                                        (if (= m 1) (min a b) (max a b)))))))

               (,defalu-mac flo (:doc "FLO: the highest bit set, or that differs from the sign")
                 (let* ((v (if (= inv 1) (wrap 32 (lognot op-b)) op-b))
                        (z (clz 32 (if (and (= signed 1) (= (bit-at v 31) 1)) (wrap 32 (lognot v)) v))))
                   (set-dst uni (cond ((= z 32) #xFFFFFFFF) ((= sh 1) z) (t (- 31 z))))))

               (,defalu-mac sgxt (:doc "SGXT: the low b bits of a, extended")
                 (let* ((n (min op-b 32)) (v (wrap n op-a)))
                   (set-dst uni (if (and (= signed 1) (> n 0) (= (bit-at v (- n 1)) 1))
                                    (wrap 32 (logior v (ash #xFFFFFFFF n)))
                                    v))))

               (,defalu-mac lea (:doc "LEA: (a << shift) + b, the carry out in p, the carry in at 87 with .X")
                 (let* ((a op-a)
                        (s0 (if (= hi 1)
                                (if (= shift 0) op-c (wrap 32 (logior (ash op-c shift) (ash a (- shift 32)))))
                                (wrap 32 (ash a shift))))
                        (s1 (if (= neg 1) (wrap 32 (- s0)) s0))
                        (s (+ s1 (int-neg op-b neg-b) (* x (pred-at uni carry-1 carry-1-not)))))
                   (set-dst uni (wrap 32 s))
                   (set-pred-at uni p (b2i (>= s #x100000000)))))

               (,defalu-mac lop3 (:doc "LOP3: the truth table of a, b and c")
                 (if (or (= pand 1) (/= pred-s-all 15))
                     (raise :not-described)
                     (let ((v (lut3 32 lut op-a op-b op-c)))
                       (set-dst uni v)
                       (set-pred-at uni pred-d (b2i (/= v 0))))))

               (,defalu-mac shf (:doc "SHF: the funnel shift of (c:a) by b")
                 (let* ((width (if (< dtype 2) 64 32))
                        (n (if (= w 1) (logand op-b (- width 1)) (min op-b width)))
                        (v (logior (ash op-c 32) op-a))
                        (r (cond ((= n 64) (if (and (= right 1) (= dtype 0) (= (bit-at op-c 31) 1)) #xFFFFFFFFFFFFFFFF 0))
                                 ((= right 0) (wrap 64 (ash v n)))
                                 ((or (= dtype 0) (= dtype 2)) (wrap 64 (ash (sext 64 v) (- n))))
                                 (t (ash v (- n))))))
                   (set-dst uni (if (= hi 1) (bit-field r 32 32) (wrap 32 r)))))

               (,defalu-mac prmt (:doc "PRMT: the bytes of (c:a) that the selector b picks")
                 (if (/= mode 0)
                     (raise :not-described)
                     (let ((a op-a) (sel op-b) (c op-c))
                       (set-dst uni (logior (sm89-prmt-byte a c sel 0) (ash (sm89-prmt-byte a c sel 1) 8)
                                            (ash (sm89-prmt-byte a c sel 2) 16) (ash (sm89-prmt-byte a c sel 3) 24))))))

               (,defalu-mac r2p (:doc "R2P: the bits of a byte of a under a mask into P0-P6"
                                 :refused (r2p-rr r2p-cr r2p-ur))
                 (let ((m op-b) (v (bit-field op-a (* 8 byte-sel) 8)))
                   (dotimes (i 7)
                     (when (= (bit-at m i) 1) (set-pred i (bit-at v i))))))

               (,def-mac cs2r (:doc "CS2R: SRZ, zero, into a register or a pair (wide)")
                 (if (/= sr 255)
                     (raise :not-described)
                     (progn (set-reg gpr rd 0)
                            (when (and (= wide 1) (/= rd 255)) (set-reg gpr (wrap 8 (+ rd 1)) 0))))))

             `((,defalu-mac iadd3 (:doc "IADD3: a + b + c, the carries out in p and q, two carries in with .X")
                 (let* ((a0 (term33-lo op-a neg-a x))
                        (b0 (term33-lo op-b neg-b x))
                        (c0 (term33-lo op-c neg-c x))
                        (s0 (wrap 32 (+ a0 b0)))
                        (k0 (carry-out 32 a0 b0))
                        (s1 (wrap 32 (+ s0 c0)))
                        (k1 (carry-out 32 s0 c0))
                        (cin0 (if (= x 1) (pred-at uni carry-1 carry-1-not) 0))
                        (cin1 (if (= x 1) (pred-at uni carry-0 carry-0-not) 0))
                        (s2 (if (= x 1) (wrap 32 (+ s1 cin0)) s1))
                        (k2 (if (= x 1) (carry-out 32 s1 cin0) 0))
                        (s3 (if (= x 1) (wrap 32 (+ s2 cin1)) s2))
                        (k3 (if (= x 1) (carry-out 32 s2 cin1) 0))
                        (hi (+ (term33-hi op-a neg-a x) (term33-hi op-b neg-b x) (term33-hi op-c neg-c x)))
                        (csum (+ (+ k0 k1) (+ k2 k3) hi)))
                   (set-dst uni s3)
                   (set-pred-at uni p (b2i (/= csum 0)))
                   (set-pred-at uni q (b2i (>= csum 2)))))

               (,defalu-mac imad (:doc "IMAD: a * b + c, the carry in at 87 with .X")
                 (if (/= p 7)
                     (raise :not-described)
                     (let* ((prod (wrap 32 (* (int-neg op-a neg-a) (int-neg op-b neg-b))))
                            (c0 (if (= x 1)
                                    (if (= neg-c 1) (logxor op-c #xFFFFFFFF) op-c)
                                    (int-neg op-c neg-c)))
                            (s0 (wrap 32 (+ prod c0))))
                       (set-dst uni (if (= x 1) (wrap 32 (+ s0 (pred-at uni carry-1 carry-1-not))) s0)))))

               (,defalu-mac imad-wide (:doc "IMAD.WIDE: a * b + the pair at c into a pair, the carry out in p"
                                       :refused (imad-wide-ri uimad-wide-ri))
                 (multiple-value-bind (mlo mhi) (product32 op-a neg-a op-b neg-b)
                   (let* ((cin (if (= x 1) (pred-at uni carry-1 carry-1-not) 0))
                          (s0 (wrap 32 (+ mlo op-c)))
                          (k0 (carry-out 32 mlo op-c))
                          (slo (if (= x 1) (wrap 32 (+ s0 cin)) s0))
                          (k1 (if (= x 1) (carry-out 32 s0 cin) 0))
                          (cmid (logior k0 k1))
                          (h0 (wrap 32 (+ mhi op-c-next)))
                          (hk0 (carry-out 32 mhi op-c-next))
                          (shi (wrap 32 (+ h0 cmid)))
                          (hk1 (carry-out 32 h0 cmid)))
                     (set-pred-at uni p (logior hk0 hk1))
                     (set-dst uni slo)
                     (set-dst-next uni shi))))

               (,defalu-mac imad-hi (:doc "IMAD.HI: the high word of a * b + c (c in the 64-bit sum), the carry out in p")
                 (multiple-value-bind (mlo mhi) (product32 op-a neg-a op-b neg-b)
                   (let* ((c0 (int-neg op-c neg-c))
                          (chi (if (and (= signed 1) (= (bit-at c0 31) 1)) #xFFFFFFFF 0))
                          (cin (if (= x 1) (pred-at uni carry-1 carry-1-not) 0))
                          (s0 (wrap 32 (+ mlo c0)))
                          (k0 (carry-out 32 mlo c0))
                          (k1 (if (= x 1) (carry-out 32 s0 cin) 0))
                          (cmid (logior k0 k1))
                          (h0 (wrap 32 (+ mhi chi)))
                          (hk0 (carry-out 32 mhi chi))
                          (shi (wrap 32 (+ h0 cmid)))
                          (hk1 (carry-out 32 h0 cmid)))
                     (set-pred-at uni p (logior hk0 hk1))
                     (set-dst uni shi))))

               (,defalu-mac imnmx (:doc "IMNMX: the minimum of a and b where the predicate at 87 holds, else the maximum")
                 ;; GA10F compiler output leaves PRED-X, P and Q all zero (unused fields), as well as all PT
                 (if (or (/= x 0) (not (or (and (= pred-x 7) (= p 7) (= q 7)) (and (= pred-x 0) (= p 0) (= q 0)))))
                     (raise :not-described)
                     (let* ((a op-a) (b op-b)
                            (less (if (= signed 1) (b2i (< (sext 32 a) (sext 32 b))) (b2i (< a b)))))
                       (set-dst uni (if (= (pred-at uni pred-s pred-s-not) 1)
                                        (if (= less 1) a b)
                                        (if (= less 1) b a))))))

               (,defalu-mac flo (:doc "FLO: the highest bit set, or that differs from the sign")
                 (let* ((v0 (if (= inv 1) (wrap 32 (lognot op-b)) op-b))
                        (v (if (and (= signed 1) (= (bit-at v0 31) 1)) (wrap 32 (lognot v0)) v0))
                        (index (wrap 32 (- 31 (clz 32 v)))))
                   (set-dst uni (if (and (= sh 1) (/= v 0)) (wrap 32 (- 31 index)) index))))

               (,defalu-mac sgxt (:doc "SGXT: the low b bits of a, extended")
                 (let* ((n (if (< op-b 32) op-b 32))
                        (v (bit-field op-a 0 n)))
                   (set-dst uni (if (= signed 1)
                                    (if (= n 0) 0 (wrap 32 (sext n v)))
                                    v))))

               (,defalu-mac lea (:doc "LEA: (a << shift) + b, the carry out in p, the carry in at 87 with .X")
                 (let* ((a op-a)
                        (s0 (if (= hi 1)
                                (if (= shift 0) op-c (wrap 32 (logior (ash op-c shift) (ash a (- shift 32)))))
                                (wrap 32 (ash a shift))))
                        (s1 (if (= neg 1) (wrap 32 (- 0 s0)) s0))
                        (b0 (int-neg op-b neg-b))
                        (sum0 (wrap 32 (+ s1 b0)))
                        (k0 (carry-out 32 s1 b0))
                        (cin (if (= x 1) (pred-at uni carry-1 carry-1-not) 0))
                        (sum1 (if (= x 1) (wrap 32 (+ sum0 cin)) sum0))
                        (k1 (if (= x 1) (carry-out 32 sum0 cin) 0)))
                   (set-dst uni sum1)
                   (set-pred-at uni p (logior k0 k1))))

               (,defalu-mac lop3 (:doc "LOP3: the truth table of a, b and c")
                 (if (or (= pand 1) (/= pred-s-all 15))
                     (raise :not-described)
                     (let ((v (lut3-bits 32 lut op-a op-b op-c)))
                       (set-dst uni v)
                       (set-pred-at uni pred-d (b2i (/= v 0))))))

               (,defalu-mac shf (:doc "SHF: the funnel shift of (c:a) by b")
                 (let* ((width (if (< dtype 2) 64 32))
                        (n (if (= w 1) (logand op-b (- width 1)) (if (< op-b width) op-b width)))
                        (s5 (logand n 31))
                        (r5 (logand (wrap 32 (- 32 n)) 31))
                        (e5 (logand (wrap 32 (- n 32)) 31))
                        (sign (or (= dtype 0) (= dtype 2)))
                        (fill (if (and sign (= (bit-at op-c 31) 1)) #xFFFFFFFF 0))
                        (lo op-a)
                        (hiw op-c))
                   (set-dst uni
                            (if (= right 0)
                                (if (= hi 1)
                                    (cond ((= n 0) hiw)
                                          ((< n 32) (wrap 32 (logior (wrap 32 (ash hiw s5)) (ash lo (- r5)))))
                                          ((< n 64) (wrap 32 (ash lo e5)))
                                          (t 0))
                                    (cond ((= n 0) lo)
                                          ((< n 32) (wrap 32 (ash lo s5)))
                                          (t 0)))
                                (if (= hi 1)
                                    (cond ((= n 0) hiw)
                                          ((< n 32) (if sign (wrap 32 (ash (sext 32 hiw) (- s5))) (ash hiw (- s5))))
                                          (t fill))
                                    (cond ((= n 0) lo)
                                          ((< n 32) (wrap 32 (logior (ash lo (- s5)) (wrap 32 (ash hiw r5)))))
                                          ((< n 64) (if sign (wrap 32 (ash (sext 32 hiw) (- e5))) (ash hiw (- e5))))
                                          (t fill)))))))

               (,defalu-mac prmt (:doc "PRMT: the bytes of (c:a) that the selector b picks")
                 (if (/= mode 0)
                     (raise :not-described)
                     (let ((a op-a) (sel op-b) (c op-c))
                       (set-dst uni (logior (logior (sm86-prmt-byte a c sel 0) (ash (sm86-prmt-byte a c sel 1) 8))
                                            (logior (ash (sm86-prmt-byte a c sel 2) 16) (ash (sm86-prmt-byte a c sel 3) 24)))))))

               (,defalu-mac r2p (:doc "R2P: the bits of a byte of a under a mask into P0-P6"
                                 :refused (r2p-rr r2p-cr r2p-ur))
                 (let ((m (logand op-b #x7F))
                       (v (bit-field op-a (* 8 byte-sel) 8)))
                   (set-reg pr (logior (logand (reg pr) (- #xFF m)) (logand v m)))))

               (,def-mac cs2r (:doc "CS2R: SRZ, zero, into a register or a pair (wide)")
                 (if (/= sr 255)
                     (raise :not-described)
                     (progn (set-reg gpr rd 0)
                            (when (and (= wide 1) (/= rd 255) (/= rd 254)) (set-reg gpr (wrap 8 (+ rd 1)) 0))))))))))

(defmacro define-sass128-int-for-model ()
  `(define-sass128-int ,(%sass128-sym (nvsass-sem-isa))))

(define-sass128-int-for-model)
