;;;; insn.lisp - the ISA ADRENO's ALU instructions (the DEFINSNs of src/isa/adreno/alu.lisp) against values worked out elsewhere.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; 1. every cat2, cat3, cat4 and mov leaf of the model is an instruction on its own word; those no source describes
;;;;    are UNSOURCED whole, and no other; 2. insnvec.lisp's rows (exact arithmetic, insnvec.py) through encoded words,
;;;;    in registers; 3. what the word adds, one line each with the value worked out by hand: the kinds of operand, the
;;;;    halves of a register, repeats, the other size's destination, predicates, the shared file, special values.

(in-package :isa.adreno)

(defvar *fails* 0)
(defvar *checks* 0)

(defun run-word (name word fiber)
  (funcall (insn-fn (find-insn 'adreno (ir3-insn-name name))) fiber word)
  fiber)

(defun nan-of-p (w v)
  (if (= w 32) (> (logand v #x7FFFFFFF) #x7F800000) (> (logand v #x7FFF) #x7C00)))

(defun expect (what w got want)
  (let ((want (if (consp want) (if (ir3-f16-flushes-p) (first want) (second want)) want)))
    (incf *checks*)
    (unless (if (eq want :nan) (nan-of-p w got) (eql got want))
      (incf *fails*)
      (format t "FAIL ~A: ~X, not ~X~%" what got want))))

(defun put-reg (g w n v)
  "V into component N of the registers G: a full one, or a half one, whose place is worked out here"
  (if (= w 32) (setf (aref g n) v) (setf (ldb (byte 16 (if (oddp n) 16 0)) (aref g (floor n 2))) v)))

(defun get-reg (g w n)
  (if (= w 32) (aref g n) (ldb (byte 16 (if (oddp n) 16 0)) (aref g (floor n 2)))))

(defun full-or-half (name w)
  (if (find "FULL" (ir3-leaf-fields (ir3-leaf name)) :key #'first :test #'string=) (list :full (if (= w 32) 1 0)) nil))

;;; ---- 1. the instructions ---------------------------------------------------------------------------------

(let ((n 0) (none nil))
  (dolist (l (ir3-leaves))
    (let* ((name (ir3-leaf-name l)) (i (find (ir3-insn-name name) (isa-insn-list (quote adreno)) :key (function insn-name))))
      (when i
        (incf n)
        (unless (and (= (insn-mask i) (logior (ir3-leaf-prop l :fixed)
                                              (loop for a in (ir3-leaf-prop l :asserts)
                                                    sum (ash (1- (ash 1 (1+ (- (second a) (first a))))) (first a)))))
                     (= (insn-match i) (logior (ir3-leaf-prop l :match) (ir3-assert-bits l))))
          (incf *fails*)
          (format t "FAIL ~A: its DEFINSN's bits are not the leaf's~%" name))
        (when (eq (car (first (insn-body i))) 'unsourced) (push name none))
        (unless (eq (and (ir3-no-source name) t) (eq (car (first (insn-body i))) 'unsourced))
          (incf *fails*)
          (format t "FAIL ~A: unsourced here and not in alu.lisp's list, or there and not here~%" name)))))
  (format t "model ~(~A~): ~D instructions, ~D of them with no source:~{ ~A~}~%" (adreno-model) n (length none) (reverse none)))

;;; ---- 2. the rows -----------------------------------------------------------------------------------------

(let ((names nil) (skipped nil))
  (dolist (row *insn-rows*)
    (destructuring-bind (name w ops cond sat codes want) row
      (cond ((not (ir3-leaf-exists-p name)) (pushnew name skipped :test #'string=))
            ;; (neg) on sel.b and the like is only given where the model takes it: insnvec.py gives none
            (t (let* ((f (make-ir3)) (g (fiber-gpr f)) (cat (ir3-leaf-category (ir3-leaf name)))
                      ;; full operands in r1.x r1.y r1.z; half ones in hr1.x hr1.y hr1.z
                      (regs '(4 5 6))
                      (fields (append (full-or-half name w) (list :dst 16)
                                      (when (find "COND" (ir3-leaf-fields (ir3-leaf name)) :key #'first :test #'string=) (list :cond cond))
                                      (when (= sat 1) (list :sat 1)))))
                 (pushnew name names :test #'string=)
                 (loop for v in ops for r in regs do (put-reg g w r v))
                 (loop for r in regs for c in codes for k from 1
                       do (setq fields
                                (append fields
                                        (if (eq cat :cat3)
                                            (append (list (intern (format nil "SRC~D" k) :keyword) r)
                                                    (when (/= c 0) (list (intern (format nil "SRC~D_NEG" k) :keyword) c)))
                                            (list (intern (format nil "SRC~D" k) :keyword) (logior (ash c 14) r))))))
                 (run-word name (apply #'ir3-encode-ct name fields) f)
                 (expect (format nil "~A at ~D bits of~{ ~X~} cond ~D sat ~D mods~{ ~D~}" name w ops cond sat codes) w
                         (get-reg g w 16) want))))))
  (format t "rows: ~D instructions~:[~;, not on this model:~:*~{ ~A~}~]~%" (length names) (reverse skipped)))

(dolist (row *cov-rows*)
  (destructuring-bind (st dt round x want) row
    (let* ((f (make-ir3)) (g (fiber-gpr f)) (types '("f16" "f32" "u16" "u32" "s16" "s32"))
           (s (position st types :test #'string=)) (d (position dt types :test #'string=))
           (sw (if (evenp s) 16 32)) (dw (if (evenp d) 16 32)))
      (put-reg g sw 4 x)
      (run-word "mov-gpr" (ir3-encode-ct "mov-gpr" :dst 16 :src 4 :src_type s :dst_type d :round round) f)
      (expect (format nil "cov ~A to ~A round ~D of ~X" st dt round x) dw (get-reg g dw 16) want))))

;;; ---- 3. what the word adds -------------------------------------------------------------------------------

(defmacro try (what name fields (&rest sets) &rest wants)
  "run NAME with FIELDS on a fiber whose registers SETS ((n v) ...) hold; WANTS ((n v) ...) are full registers after.
   A register is a number, or (:c n) a constant, or (:shared n) one of r48.x on"
  (flet ((place (n) (if (consp n) `(aref (,(ecase (first n) (:c 'fiber-konst) (:shared 'fiber-shared)) f) ,(second n))
                        `(aref (fiber-gpr f) ,n))))
    `(let ((f (make-ir3)))
       ,@(loop for (n v) in sets collect `(setf ,(place n) ,v))
       (run-word ,name (ir3-encode-ct ,name ,@fields) f)
       ,@(loop for (n v) in wants collect `(expect ,(format nil "~A, ~S" what n) 32 ,(place n) ,v)))))

(defun src (kind v &optional (code 0))
  "a #multisrc: :gpr n, :const n, :immed v, :rel n or :crel n (from a0.x), :flut or :hflut entry"
  (logior (ash code 14)
          (ecase kind (:gpr v) (:const (logior #x1000 v)) (:immed (logior #x2000 (logand v #x7FF)))
            (:rel (logior #x800 (logand v #x3FF))) (:crel (logior #xC00 (logand v #x3FF)))
            (:flut (logior #x2800 v)) (:hflut (logior #x2C00 v)))))

;; operands
(try "an immediate is signed" "add.s" (:dst 8 :src1 (src :gpr 4) :src2 (src :immed -1) :full 1) ((4 5)) (8 4))
(try "a constant" "add.u" (:dst 8 :src1 (src :const 1027) :src2 (src :gpr 4) :full 1) (((:c 1027) 7) (4 1)) (8 8))
(try "a constant's bit 13 is no part of it" "add.u" (:dst 8 :src1 (logior #x2000 (src :const 3)) :src2 (src :gpr 4) :full 1)
     (((:c 3) 7) (4 1)) (8 8))
(try "r<a0.x + 6> with a0.x -2" "or.b" (:dst 8 :src1 (src :rel 6) :src2 (src :gpr 5) :full 1) ((244 #xFFFE) (4 #xABCD)) (8 #xABCD))
(try "c<a0.x - 1> with a0.x 5" "or.b" (:dst 8 :src1 (src :crel -1) :src2 (src :gpr 5) :full 1) ((244 5) ((:c 4) 99)) (8 99))
(try "(pi) in a full instruction" "add.f" (:dst 8 :src1 (src :flut 5) :src2 (src :gpr 4) :full 1) () (8 #x40490FDB))
(try "(2.0) in a half one" "mul.f" (:dst 16 :src1 (src :hflut 3) :src2 (src :gpr 8)) ((4 #x3C00)) (8 #x4000))
(try "a half float instruction's constant is an f32" "mul.f" (:dst 16 :src1 (src :const 2) :src2 (src :gpr 8))
     (((:c 2) #x3FC00000) (4 #x4000)) (8 #x4200))            ; 1.5 * 2 = 3
(try "a half integer one's constant its low 16 bits" "add.u" (:dst 16 :src1 (src :const 2) :src2 (src :gpr 8))
     (((:c 2) #x12340005) (4 1)) (8 6))
(try "shrm's constants are immediates" "shrm" (:dst 8 :src1 #x1008 :src2 4 :src3 #x10FF :full 1) ((4 #x12345678)) (8 #x56))
(try "mad.f32's are constants" "mad.f32" (:dst 8 :src1 #x1008 :src2 4 :src3 5) (((:c 8) #x40000000) (4 #x40400000) (5 #x3F800000))
     (8 #x40E00000))                                          ; 2 * 3 + 1
(try "cat3's r<a0.x + 1>" "sel.b32" (:dst 8 :src1 #x801 :src2 5 :src3 6) ((244 3) (4 11) (5 1) (6 22)) (8 11))
(when (>= (ir3-gen) 800)
  (try "a8xx: a cat3 float constant" "mad.f32" (:dst 8 :src1 #x703 :src2 4 :src3 5) ((4 #x40400000)) (8 #x40C00000)) ; 2 * 3
  (try "a8xx: a cat3 immediate" "mad.s24" (:dst 8 :src1 #x6FE :src2 4 :src3 5) ((4 3) (5 10)) (8 4))      ; -2 * 3 + 10
  (try "a7xx on: (neg) on sel.b flips the sign alone" "sel.b32" (:dst 8 :src1 4 :src2 5 :src3 6 :src1_neg 1)
       ((4 1) (5 1)) (8 #x80000001)))
;; halves
(try "a high half keeps the low one" "add.u" (:dst 17 :src1 (src :gpr 9) :src2 (src :immed 1)) ((4 #x00050001) (8 #xAAAABBBB))
     (8 #x0006BBBB))
(try "a low half keeps the high one" "add.u" (:dst 16 :src1 (src :gpr 9) :src2 (src :immed 1)) ((4 #x00050001) (8 #xAAAABBBB))
     (8 #xAAAA0006))
;; repeats: with (rptN) the sources with (r) step; without, the (r) bits are nops
(try "(rpt2), the first source steps" "add.u" (:dst 8 :src1 (src :gpr 4) :src2 (src :gpr 0) :src1_r 1 :repeat 2 :full 1)
     ((0 100) (4 1) (5 2) (6 3) (7 4)) (8 101) (9 102) (10 103) (11 0))
(try "(nop3) steps nothing" "add.u" (:dst 8 :src1 (src :gpr 4) :src2 (src :gpr 0) :src1_r 1 :src2_r 1 :full 1)
     ((0 100) (1 7) (4 1) (5 2)) (8 101) (9 0))
(try "(rpt1) steps a constant, not an immediate" "add.u"
     (:dst 8 :src1 (src :const 3) :src2 (src :immed 2) :src1_r 1 :src2_r 1 :repeat 1 :full 1) (((:c 3) 10) ((:c 4) 20)) (8 12) (9 22))
(try "a repeat reads what it wrote" "add.u" (:dst 5 :src1 (src :gpr 4) :src2 (src :immed 1) :src1_r 1 :repeat 1 :full 1) ((4 1)) (5 2) (6 3))
;; a destination of the other size
(try "add.f to a half: toward zero" "add.f" (:dst 16 :src1 (src :gpr 4) :src2 (src :gpr 5) :full 1 :dst_conv 1)
     ((4 #x3F801FFF)) (8 #x3C00))
(try "add.s from halves: the sign" "add.s" (:dst 8 :src1 (src :gpr 8) :src2 (src :immed 0) :dst_conv 1) ((4 #x8000)) (8 #xFFFF8000))
(try "add.u from halves: zeros" "add.u" (:dst 8 :src1 (src :gpr 8) :src2 (src :immed 0) :dst_conv 1) ((4 #x8000)) (8 #x8000))
(try "mul.s24 of halves is 32 bits" "mul.s24" (:dst 8 :src1 (src :gpr 8) :src2 (src :gpr 9) :dst_conv 1) ((4 #x7FFFFFFF)) (8 #xFFFF8001))
(try "and its low half" "mul.s24" (:dst 16 :src1 (src :gpr 8) :src2 (src :gpr 9)) ((4 #x7FFFFFFF)) (8 #x8001))
(try "a compare of halves in a full register" "cmps.s" (:dst 8 :src1 (src :gpr 8) :src2 (src :gpr 9) :cond 0 :dst_conv 1) ((4 #x0001FFFF)) (8 1))
;; predicates and the shared file
(try "p0.y" "cmps.u" (:dst 249 :src1 (src :gpr 4) :src2 (src :immed 3) :cond 2 :full 1) ((4 4)) (249 1))
(try "a cat2 to a0.z is p0.z" "cmps.u" (:dst 246 :src1 (src :gpr 4) :src2 (src :immed 3) :cond 2 :full 1) ((4 4)) (250 1) (246 0))
(try "r48.x to r49.y" "shl.b" (:dst #xC5 :src1 (src :gpr #xC0) :src2 (src :immed 6) :full 1) (((:shared 0) 3)) ((:shared 5) 192) (#xC5 0))
(try "hr48.y is r48.x's high half" "add.u" (:dst 16 :src1 (src :gpr #xC1) :src2 (src :immed 0)) (((:shared 0) #x00070001)) (8 7))
;; the functions' special values and the ones that are exact
(try "rcp of +0" "rcp" (:dst 8 :src (src :gpr 4) :full 1) () (8 #x7F800000))
(try "rcp of (neg)0" "rcp" (:dst 8 :src (src :gpr 4 1) :full 1) () (8 #xFF800000))
(try "rcp of a denormal, flushed" "rcp" (:dst 8 :src (src :gpr 4) :full 1) ((4 1)) (8 #x7F800000))
(try "rcp of 4" "rcp" (:dst 8 :src (src :gpr 4) :full 1) ((4 #x40800000)) (8 #x3E800000))
(try "rsq of 4" "rsq" (:dst 8 :src (src :gpr 4) :full 1) ((4 #x40800000)) (8 #x3F000000))
(try "rsq of -1" "rsq" (:dst 8 :src (src :gpr 4) :full 1) ((4 #xBF800000)) (8 :nan))
(try "sqrt of (abs)-4" "sqrt" (:dst 8 :src (src :gpr 4 2) :full 1) ((4 #xC0800000)) (8 #x40000000))
(try "log2 of 8" "log2" (:dst 8 :src (src :gpr 4) :full 1) ((4 #x41000000)) (8 #x40400000))
(try "exp2 of 3" "exp2" (:dst 8 :src (src :gpr 4) :full 1) ((4 #x40400000)) (8 #x41000000))
;; the dot products: bytes 1 2 3 4 by 5 6 7 8 is 70; -1 in the first source's low byte is 255 unsigned
(try "dp4acc unsigned" "dp4acc" (:dst 8 :src1 4 :src2 5 :src3 6 :src_sign 0) ((4 #x04030201) (5 #x08070605) (6 1000)) (8 1070))
(try "dp4acc, the first source signed" "dp4acc" (:dst 8 :src1 4 :src2 5 :src3 6 :src_sign 1) ((4 #xFF) (5 2) (6 1)) (8 #xFFFFFFFF))
(when (ir3-leaf-exists-p "dp2acc")
  (try "dp2acc .high" "dp2acc" (:dst 8 :src1 4 :src2 5 :src3 6 :src_pack 1) ((4 #x04030201) (5 #x08070605) (6 1)) (8 54)))
;; mov: into r<a0.x + n>, of a repeat, of an immediate's half
(try "mov to r<a0.x + 2>" "mov-gpr" (:dst 2 :dst_rel 1 :src 4 :src_type 3 :dst_type 3) ((244 6) (4 9)) (8 9))
(try "(rpt1) mov of an immediate" "mov-immed" (:dst 8 :src #x80000001 :src_type 3 :dst_type 3 :repeat 1) () (8 #x80000001) (9 #x80000001))
(try "mov of a half immediate" "mov-immed" (:dst 17 :src #x3C00 :src_type 0 :dst_type 0) ((8 #x1111)) (8 #x3C001111))
(try "mov of a constant to a0.x" "mov-const" (:dst 244 :src 5 :src_type 4 :dst_type 4) (((:c 5) #x1FFFE)) (244 #xFFFE))
(try "mov of c<a0.x + 1>" "mov-relconst" (:dst 8 :src 1 :src_type 3 :dst_type 3) ((244 2) ((:c 3) 77)) (8 77))
(try "mov of r<a0.x - 1>" "mov-relgpr" (:dst 8 :src #x3FF :src_type 3 :dst_type 3) ((244 5) (4 66)) (8 66))

;;; ---- 4. flow and the wave ---------------------------------------------------------------------------------
;;; A fiber LANE of a wave whose fibers ACTIVE run the instruction, those of P0X with p0.x set, at counter 80. A branch
;;; of 5 goes to 120, no branch to 88.

(defun run-in-wave (name word lane active p0x &optional (f (make-ir3)))
  (setf (aref *ir3-wave* 0) active (aref *ir3-wave* 1) (logand active p0x) (fiber-lane f) lane
        (fiber-pc f) 80 (fiber-npc f) 88 (aref (fiber-gpr f) 248) (ldb (byte 1 lane) p0x))
  (run-word name word f))

(defmacro flow (what name fields lane active p0x want)
  `(expect ,what 32 (fiber-npc (run-in-wave ,name (ir3-encode-ct ,name :immed 5 ,@fields) ,lane ,active ,p0x)) ,want))

(flow "br taken" "br" () 1 #b11 #b10 120)
(flow "br not taken" "br" () 0 #b11 #b10 88)
(flow "br !p0.x" "br" (:inv1 1) 0 #b11 #b10 120)
(flow "brao, one of two" "brao" (:comp2 1) 1 #b11 #b10 120)
(flow "braa, one of two" "braa" (:comp2 1) 1 #b11 #b10 88)
(flow "braa p0.x && !p0.y" "braa" (:comp2 1 :inv2 1) 1 #b11 #b10 120)
(flow "bany: a fiber it is false for goes too" "bany" () 0 #b11 #b10 120)
(flow "bany: a fiber that does not run does not count" "bany" () 0 #b01 #b10 88)
(flow "bany !p0.x, all true" "bany" (:inv1 1) 0 #b11 #b11 88)
(flow "ball, one false" "ball" () 1 #b11 #b10 88)
(flow "ball, all that run" "ball" () 1 #b10 #b10 120)
(flow "ball !p0.x, none true" "ball" (:inv1 1) 0 #b11 0 120)
(flow "getone: the first falls through" "getone" () 2 #b1100 0 88)
(flow "getone: another branches" "getone" () 3 #b1100 0 120)
;; fibers 9, 11 and 17 run: the first cluster of 8 with one is 8 to 15, its last 11
(flow "getlast: not the last of the first cluster" "getlast" (:w 2) 9 #x20A00 0 120)
(flow "getlast: the last" "getlast" (:w 2) 11 #x20A00 0 88)
(flow "getlast: another cluster" "getlast" (:w 2) 17 #x20A00 0 88)
(flow "jump" "jump" () 0 1 0 120)
(expect "jump back" 32 (fiber-npc (run-in-wave "jump" (ir3-encode-ct "jump" :immed #xFFFFFFFD) 0 1 0)) 56)
(let ((f (make-ir3)))
  (run-in-wave "predf" (ir3-encode-ct "predf") 1 #b11 #b10 f)
  (expect "predf turns off where p0.x" 32 (fiber-on f) 0)
  (run-in-wave "predt" (ir3-encode-ct "predt") 1 #b11 #b10 f)
  (expect "predt turns on where p0.x" 32 (fiber-on f) 1)
  (run-in-wave "kill" (ir3-encode-ct "kill" :inv1 1) 1 #b11 #b10 f)
  (expect "kill !p0.x where p0.x" 32 (fiber-killed f) 0)
  (run-in-wave "end" (ir3-encode-ct "end") 1 #b11 0 f)
  (expect "end" 32 (fiber-done f) 1))
(let ((f (make-ir3)))
  (run-in-wave "movmsk" (ir3-encode-ct "movmsk" :dst 8 :repeat 1) 0 #x900000005 0 f)
  (expect "movmsk.w64, low" 32 (aref (fiber-gpr f) 8) 5)
  (expect "movmsk.w64, high" 32 (aref (fiber-gpr f) 9) 9))
;; fiber 3's r1.y is component 3 * 256 + 5
(setf (aref *ir3-peers* 773) #xFFFE4000)
(let ((f (make-ir3)))
  (run-in-wave "movs-immed" (ir3-encode-ct "movs-immed" :dst #xC0 :src 5 :invocation 3 :src_type 3 :dst_type 3) 0 1 0 f)
  (expect "movs of fiber 3's r1.y" 32 (aref (fiber-shared f) 0) #xFFFE4000)
  (setf (aref (fiber-gpr f) 244) 3)
  (run-in-wave "movs-a0" (ir3-encode-ct "movs-a0" :dst 8 :src 11 :src_type 4 :dst_type 5) 0 1 0 f)
  (expect "movs of its high half, s16 to s32, by a0.x" 32 (aref (fiber-gpr f) 8) #xFFFFFFFE))
(try "swz exchanges two" "swz" (:dst0 4 :dst1 5 :src0 5 :src1 4 :src_type 3 :dst_type 3) ((4 1) (5 2)) (4 2) (5 1))
(try "gat of four into halves" "gat" (:dst0 16 :src0 7 :src1 6 :src2 5 :src3 4 :src_type 3 :dst_type 2)
     ((4 1) (5 2) (6 3) (7 4)) (8 #x00030004) (9 #x00010002))
(try "sct of four" "sct" (:dst0 11 :dst1 10 :dst2 9 :dst3 8 :src0 4 :src_type 3 :dst_type 3) ((4 1) (5 2) (6 3) (7 4))
     (8 4) (9 3) (10 2) (11 1))

(format t "~D checks, ~D wrong~%insn: ~:[FAIL~;PASS~]~%" *checks* *fails* (= *fails* 0))
(unless (= *fails* 0) (error "insn: ~D wrong" *fails*))
