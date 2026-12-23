;;;; gf2.lisp - affine holes over GF(2) (src/isel/gf2.lisp): elimination, sketches, x86-64's forms, A64 RBIT.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; 1. GF2-SOLVE: a unique solution, a contradiction, a free unknown, a random system of 64 unknowns.
;;;; 2. GF2-AFFINE-MAP: affine maps (bit reversal, the AES affine map, a 128-bit rotate) and two that are not.
;;;;    GF2-SPEC: one operand; a division by it, a shift by it, two operands and a field refused.
;;;; 3. GF2-FIT-HOLES on sketches written here (GF2P8AFFINEQB's meaning on one 64-bit word, XOR and select
;;;;    with constants): the holes found, a sketch not affine in its hole and a spec no hole value reaches
;;;;    refused.
;;;; 4. The x86-64 forms with affine holes (GF2-HOLE-FORMS) and those whose holes move and mix bits
;;;;    (GF2-MOVING-FORMS), read from the tiles of the znver4 cost model (GFNI): this test's build CPU is
;;;;    x86v4's, whose features have no GFNI.
;;;; 5. Lane maps covered by GF2-COVER on those tiles, each plan proved by PROVE-SAME; a nonlinear map, a
;;;;    map that needs two forms and the tiles without GFNI get none of it (the nibble lookups of
;;;;    x86vec.lisp's X86-VEC-NIBBLE-COVER, or no plan).
;;;; 6. The hole: A64's RBIT (vector) on x86-64 (GUEST-PLANS, src/isel/autopair.lisp), two nibble lookups
;;;;    with GF2-COVER off, and with it one VGF2P8AFFINEQB for each case, proved and cheaper.

(in-package :isel)
(setq *print-pretty* nil)
;; the tiles are made at their first use, with the forms the cost model prices: znver4's has GFNI
(setq *cost-cpu* 'isa.x86::znver4)

;; 1. elimination
(format t "solve unique: ~S~%" (multiple-value-list (gf2-solve '(#b1001 #b0011 #b1110) 3)))
(format t "solve contradiction: ~S~%" (multiple-value-list (gf2-solve '(#b111 #b011) 2)))
(format t "solve free unknown: ~S~%" (multiple-value-list (gf2-solve '(#b111) 2)))
(let* ((next (gf2-sampler 7)) (x (funcall next 64))
       (rows (loop repeat 80
                   collect (let ((a (funcall next 64)))
                             (if (oddp (logcount (logand a x))) (logior a (ash 1 64)) a)))))
  (multiple-value-bind (s rank) (gf2-solve rows 64)
    (format t "solve random 64: rank ~D, every row holds ~S, the drawn solution ~S~%" rank
            (and s (every (lambda (r) (eq (oddp (logcount (logand r s))) (logbitp 64 r))) rows))
            (eql s x))))

;; 2. affine maps
(flet ((rotl8 (x k) (logand (logior (ash x k) (ash x (- k 8))) 255)))
  (format t "map bitrev 8: ~S~%" (multiple-value-list (gf2-affine-map (lambda (x) (bitrev 8 x)) 8)))
  (format t "map aes affine: c0 #x~X~%"
          (nth-value 1 (gf2-affine-map (lambda (x) (logxor x (rotl8 x 1) (rotl8 x 2) (rotl8 x 3) (rotl8 x 4) #x63)) 8)))
  (format t "map x*x: ~S~%" (gf2-affine-map (lambda (x) (logand (* x x) 255)) 8))
  (format t "map rotl 128 by 13: ~S~%"
          (and (gf2-affine-map (lambda (x) (ldb (byte 128 0) (logior (ash x 13) (ash x -115)))) 128) t))
  (format t "map x + 1 (128 bits): ~S~%" (gf2-affine-map (lambda (x) (ldb (byte 128 0) (+ x 1))) 128)))

;; specs: one operand read; refused, not run, where an operand value has no value or one of any size (the
;; core's IGNORE-ERRORS catches no error, a division by the operand would stop the process)
(flet ((spec (name e) (format t "spec ~A: ~S~%" name (and (gf2-spec e) t))))
  (spec "rbit of the low 8 bytes" '(wrap 64 (vmap 8 (lambda (x) (bitrev 8 x)) (:reg a))))
  (spec "a lane map over the lane index" '(vmap 8 (lambda (e) (let* ((x (lane-le 8 (:reg a) e))) (wrap 8 (bitrev 8 x))))
                                          20011376718272490338853433276725592320))
  (spec "255 / each byte (a division by the operand)" '(vmap 8 (lambda (x) (wrap 8 (truncate 255 x))) (:reg a)))
  (spec "1 shifted by the operand" '(wrap 128 (ash 1 (:reg a))))
  (spec "two operands" '(logxor (:reg a) (:reg b)))
  (spec "a field" '(logxor (:reg a) imm)))

;; 3. sketches
(labels ((affine-byte (row-of x imm)
           (let ((out 0))
             (dotimes (i 8 (logxor out imm))
               (when (oddp (logcount (logand (funcall row-of i) x)))
                 (setq out (logior out (ash 1 i)))))))
         ;; GF2P8AFFINEQB's meaning on one 64-bit word [SDM]: bit i of an output byte is the parity of the
         ;; input byte and byte 7 - i of the matrix, XORed with bit i of IMM
         (gf2p8 (x mat imm)
           (let ((out 0))
             (dotimes (b 8 out)
               (setq out (logior out (ash (affine-byte (lambda (i) (ldb (byte 8 (* 8 (- 7 i))) mat))
                                                       (ldb (byte 8 (* 8 b)) x) imm)
                                          (* 8 b))))))))
  (flet ((bytes (f) (lambda (x) (let ((out 0)) (dotimes (b 8 out) (setq out (logior out (ash (funcall f (ldb (byte 8 (* 8 b)) x)) (* 8 b))))))))
         (rotl8 (x k) (logand (logior (ash x k) (ash x (- k 8))) 255))
         (show (name fit) (format t "fit ~A: ~:[NIL~;~:*~{#x~X~^ ~}~]~%" name fit)))
    (show "bitrev of each byte as GF2P8AFFINEQB"
          (gf2-fit-holes #'gf2p8 (bytes (lambda (x) (bitrev 8 x))) 64 '(64 8) 64))
    (show "aes affine as GF2P8AFFINEQB"
          (gf2-fit-holes #'gf2p8 (bytes (lambda (x) (logxor x (rotl8 x 1) (rotl8 x 2) (rotl8 x 3) (rotl8 x 4) #x63)))
                         64 '(64 8) 64))
    (show "x xor #x1234 as x xor h" (gf2-fit-holes (lambda (x h) (logxor x h)) (lambda (x) (logxor x #x1234)) 16 '(16) 16))
    (show "a select as (x and h1) or (not x and h2)"
          (gf2-fit-holes (lambda (x h1 h2) (logior (logand x h1) (logandc1 x h2)))
                         (lambda (x) (logior (logand x #xF0F0) (logandc1 x #x00FF))) 16 '(16 16) 16))
    (show "rotl 3 as a rotate by a hole (not affine in it)"
          (gf2-fit-holes (lambda (x h) (let ((k (logand h 15))) (ldb (byte 16 0) (logior (ash x k) (ash x (- k 16))))))
                         (lambda (x) (ldb (byte 16 0) (logior (ash x 3) (ash x -13)))) 16 '(4) 16))
    (show "bitrev of each byte as x xor h (no hole value)"
          (gf2-fit-holes (lambda (x h) (logxor x h)) (bytes (lambda (x) (bitrev 8 x))) 64 '(64) 64))))

(defun operand-texts (plan)
  "the operands of PLAN, a plan node (:op op kind okinds operand-plans...): a constant leaf in hex, a node as
   (op operands...), else as written"
  (mapcar (lambda (o)
            (cond ((and (eq (first o) :leaf) (integerp (second o))) (format nil "#x~X" (second o)))
                  ((eq (first o) :leaf) (format nil "~(~S~)" (second o)))
                  ((eq (first o) :op) (format nil "(~(~A~)~{ ~A~})" (second o) (operand-texts o)))
                  (t (format nil "~(~S~)" o))))
          (cddddr plan)))

;; 4, 5. x86-64 with GFNI
(with-isel-host ((isel-host :x86))
  (let* ((*static-p* #'static-p)
         (*uwidth-leaf* (lambda (x) (declare (ignore x)) 128))
         (*leaf-p* (lambda (e k l)
                     (declare (ignore l))
                     (cond ((and (eq k :v128) (consp e) (eq (car e) :reg)) t)
                           (t (x86-leaf-p e k nil)))))
         (*leaf-cost* #'x86-leaf-cost)
         (gfni '(isa.x86::vgf2p8affineqb.xmm.xmm.xmm/m128.imm8 isa.x86::gf2p8affineqb.xmm.xmm/m128.imm8)))
    (dolist (f (gf2-hole-forms (x86-tiles)))
      (when (member (getf (first f) :op) gfni)
        (format t "form ~(~A~): holes ~S of widths ~S, ~:[bilinear~;separable~]~%"
                (getf (first f) :op) (third f) (fourth f) (fifth f))))
    (format t "a bitwise form, vpand, has affine holes: ~S~%"
            (and (find 'isa.x86::vpand.xmm.xmm.xmm/m128 (gf2-hole-forms (x86-tiles)) :key (lambda (f) (getf (first f) :op))) t))
    (format t "forms whose holes move and mix bits:~{ ~(~A~)~}~%"
            (remove-duplicates (mapcar (lambda (fr) (getf (first (car fr)) :op)) (gf2-moving-forms (x86-tiles)))
                               :from-end t))
    (flet ((try (name e)
             (multiple-value-bind (c p) (cover (simp e) :v128 nil (make-hash-table :test 'equal))
               (if c
                   (format t "~A [~D]: ~(~A~)~{ ~A~}, ~(~A~)~%" name c (second p) (operand-texts p)
                           (car (prove-same e (host-plan-expr p *isel-host*)
                                            :fields '(((:reg a) . 128)))))
                   (format t "~A: no plan~%" name)))))
      (try "rbit" '(vmap 8 (lambda (x) (bitrev 8 x)) (:reg a)))
      (try "aes affine" '(vmap 8 (lambda (x) (logxor x (rotl 8 x 1) (rotl 8 x 2) (rotl 8 x 3) (rotl 8 x 4) #x63)) (:reg a)))
      (try "parity of each byte" '(vmap 8 (lambda (x) (logand (popcnt 8 x) 1)) (:reg a)))
      (try "byte shift left 3" '(vmap 8 (lambda (x) (wrap 8 (ash x 3))) (:reg a)))
      (try "byte arithmetic shift right 2" '(vmap 8 (lambda (x) (wrap 8 (ash (sext 8 x) -2))) (:reg a)))
      (try "rbit of the low 8 bytes" '(wrap 64 (vmap 8 (lambda (x) (bitrev 8 x)) (:reg a))))
      (try "x * x of each byte" '(vmap 8 (lambda (x) (wrap 8 (* x x))) (:reg a)))
      (try "rbit of each word (a byte permute and GF2P8AFFINEQB)" '(vmap 32 (lambda (x) (bitrev 32 x)) (:reg a)))
      (let ((*x86-tiles* (remove-if (lambda (tl) (member (getf tl :op) gfni)) (x86-tiles))))
        (try "rbit without GFNI" '(vmap 8 (lambda (x) (bitrev 8 x)) (:reg a)))))))

;; 6. A64 RBIT (vector) on x86-64
(flet ((show (title plans refusals)
         (format t "~A: ~D refused~{ ~S~}~%" title (length refusals) (mapcar #'second refusals))
         (dolist (e plans)
           (dolist (v (cdr e))
             (destructuring-bind (cost guards writes &rest more) v
               (declare (ignore more))
               (dolist (w writes)
                 (let ((p (cdr w)))
                   (format t "  ~(~A~) when ~(~S~) [~D]: ~(~A~)~{ ~A~}~%" (first e) guards cost (second p)
                           (operand-texts p)))))))))
  (let ((*gf2-cover-enabled* nil))
    (multiple-value-call #'show "rbit-advsimd, GF2-COVER off"
      (guest-plans 'isa.a64::a64 (isel-host :x86) :names '(isa.a64::rbit-advsimd))))
  (multiple-value-call #'show "rbit-advsimd, proved plans"
    (guest-plans 'isa.a64::a64 (isel-host :x86) :names '(isa.a64::rbit-advsimd))))
