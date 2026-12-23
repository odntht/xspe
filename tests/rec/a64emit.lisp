;;;; The A64 emitter's composite forms (src/rec/emita64.lisp), word by word: a linked exit and epilogue, a byte-swapped halfword store (REV16 into
;;;; X17, STRH) and the shifts by a 7-bit amount (LSLV or LSRV into X17, UBFX X16 of the amount's bit 6, SUB 1, AND).
;;;; The words were read back with llvm-mc -disassemble -triple=aarch64 when this golden was made.
(in-package :rec)
(defun a64emit-words (from)
  (loop for p from from below *rec-pos* by 4
        do (format t "~8,'0X~%" (logior (aref *rec-code* p) (ash (aref *rec-code* (+ p 1)) 8)
                                        (ash (aref *rec-code* (+ p 2)) 16) (ash (aref *rec-code* (+ p 3)) 24)))))
(rec-begin-insn)
(let ((p *rec-pos*))
  (format t "sth: REV16 W17, W9; STRH W17, [X19, W10, UXTW]~%")
  (rec-a64-rev16 17 9)
  (rec-a64-mem 0 16 17 10)
  (a64emit-words p))
(let ((p *rec-pos*))
  (format t "sld X11 = X9 << X10's low 7 bits~%")
  (rec-a64-shift7 1 11 9 10)
  (a64emit-words p))
(let ((p *rec-pos*))
  (format t "srd X9 = X9 >> X10's low 7 bits (the result over its source)~%")
  (rec-a64-shift7 0 9 9 10)
  (a64emit-words p))
(setq *rec-pc-bytes* 8 *rec-pc-at* 512 *rec-npc-at* 520 *rec-chain* 1 *rec-cell-now* 0 *rec-native-before* 3
      *rec-chain-guard* -1 *rec-cell-per-inst* 0 *rec-exit* 0)
(let ((p *rec-pos*))
  (format t "a linked block's exit, 5 instructions, 3 native: the record's sums, the cell, its tests, the jump on~%")
  (rec-emit-link 5 5)
  (a64emit-words p))
(let ((p *rec-pos*))
  (format t "the linked epilogue: W0 += the record's total~%")
  (rec-emit-epilogue)
  (a64emit-words p))

;; a guest's barrier (src/core/order.lisp), for each mask of pairs: DMB ISHLD, ISHST and ISH
(dotimes (m 15)
  (let ((p *rec-pos*))
    (format t "order ~D: " (+ m 1))
    (rec-emit-order (+ m 1))
    (a64emit-words p)))

;; Expected words checked with llvm-mc -triple=aarch64 -show-encoding (23.1.6).
;; Check the actual generator path too. Give the two leaves known aliases, so only CMP and CSET remain.
(defmacro a64emit-compare (name width)
  (let* ((tile (a64-comparison name width))
         (plan `(:op ,(getf tile :op) :i64 (:i64 :i64) (:leaf (:reg 0)) (:leaf (:reg 1)))))
    (multiple-value-bind (forms result vars) (gen-plan plan :i64 11)
      (declare (ignore result))
      `(let ,(loop for binding in vars collect (list (car binding) 0))
         ,@forms))))

(defun a64emit-check (from expected)
  (unless (= *rec-pos* (+ from (* 4 (length expected)))) (error "wrong A64 word count"))
  (loop for p from from by 4 for word in expected
        do (dotimes (j 4)
             (unless (= (aref *rec-code* (+ p j)) (ldb (byte 8 (* 8 j)) word))
               (error "expected A64 word ~X at ~D" word p)))))

;; A byte store, both senses of a word test, and a jump over the early exit's chain update.
(let ((p *rec-pos*))
  (rec-store-state-imm 3 8 1)
  (let* ((z (rec-emit-state-branch-zero 4 32 0))
         (nz (rec-emit-state-branch-zero 4 32 1))
         (skip (rec-emit-skip)))
    (rec-patch-rel32 z)
    (rec-emit-chain-add-native 3)
    (rec-patch-rel32 nz)
    (rec-patch-rel32 skip))
  (a64emit-check p '(#xd2800031 #x39000e91 #xb9400691 #x34000091 #xb9400691 #x350000d1
                     #x14000005 #xf94033ef #xb94011f1 #x11000e31 #xb90011f1)))

;; A direct branch, masked PC step and indirect jump. Use X21 as the optional stack host.
(let ((p *rec-pos*))
  (rec-emit-branch-select 9 4 20 12 0)
  (rec-emit-end-pc-step 9 4 255)
  (rec-emit-branch-select 10 8 0 0 1)
  (rec-emit-stack-init 21 20 0 4095)
  (rec-emit-stack-add 21 #xfffffff0)
  (rec-emit-stack-add 21 8)
  (rec-emit-stack-access 21 1 16 9 6)
  (rec-emit-stack-access 21 0 32 9 -4)
  (a64emit-check p '(#xb9400689 #x7100013f #xd2800290 #xd2800191 #x1a911209 #x11001129
                     #xd2801ff1 #x0a110129 #xb9400a8a #xf9400290 #xd281fff1 #x0a110210
                     #x8b304295 #xd10042b5 #x910022b5 #x79400ea9 #x92800070 #xb8306aa9)))

;; RAM-map guards, code-watch line checks, byte-swapped RAM reads/writes, and indexed window accesses.
(let ((p *rec-pos*))
  (let ((g1 (rec-emit-sext32-guard 9 10))
        (g2 (rec-emit-range-guard 10 9 #x1FFFFFFF #x100 #x200 0))
        (g3 (rec-emit-window-guard 10 9 #x100 #x200))
        (g4 (rec-emit-cmp-u32-branch 9 16 0))
        (g5 (rec-emit-cmp-u32-branch 9 16 2))
        (g6 (rec-emit-test-u32-nz 9 3))
        (g7 (rec-emit-code-line-check 10 0 8 #x1234 11 12))
        (g8 (rec-emit-stack-code-line-check 21 20 -4 8 #x1234 11 12)))
    (rec-emit-mask-u32 10 9 #x1FFFFF)
    (rec-emit-ram-read 16 9 10 0 1)
    (rec-emit-ram-read 32 9 10 0 1)
    (rec-emit-ram-read 64 9 10 0 1)
    (rec-emit-ram-write 32 9 10 0 0)
    (rec-emit-window-access 1 16 9 10 16 1)
    (rec-emit-window-access 0 32 9 10 16 1)
    (dolist (g (list g1 g2 g3 g4 g5 g6 g7 g8)) (rec-patch-rel32 g)))
  (a64emit-check p '(#x93407d2a #xeb0a013f #x54000581 #xd29ffff1 #xf2a3fff1 #x0a11012a
                     #x5104014a #x7108015f #x540004c2 #x5104012a #x7108015f #x54000463
                     #x7100413f #x54000423 #x7100413f #x540003e8 #xd2800071 #x6a11013f
                     #x54000381 #x2a0a03eb #x53087d6b #xd282468c #x386b4990 #x350002f0
                     #xcb1402ab #xd100116b #xd348fd6b #xd282468c #x386b6990 #x35000230
                     #xd29ffff1 #xf2a003f1 #x0a11012a #x786a4a69 #x5ac00529 #xb86a4a69
                     #x5ac00929 #xf86a4a69 #xdac00d29 #xb82a4a69 #x11004150 #x5ac00531
                     #x78304a71 #x11004150 #xb8704a69 #x5ac00929)))

;; Link-guard accumulator primitives and inline bulk-mem fill/copy loops.
(let ((p *rec-pos*))
  (rec-guard-begin-diff64 32 40)
  (rec-guard-or-slot8 48)
  (rec-guard-or-slot32-mask 52 #x10000)
  (rec-guard-or-gpr-sub-mask 29 #x80000000 #xFFE00003)
  (let ((g (rec-guard-finish)))
    (rec-emit-bulk-mem 1 (rec-bulk-dst-reg) (rec-bulk-src-reg) #x5A 64)
    (let ((ov (rec-emit-bulk-mem 2 (rec-bulk-dst-reg) (rec-bulk-src-reg) 0 32)))
      (rec-patch-rel32 ov)
      (rec-patch-rel32 g)))
  (a64emit-check p '(#xf940128a #xf940168b #xca0b014a #x3940c28b #xaa0b014a #xb940368b
                     #xd2a00031 #x0a11016b #xaa0b014a #xf940768b #xd2b00011 #x4b11016b
                     #xd2800071 #xf2bffc11 #x0a11016b #xaa0b014a #xb500022a #x8b2a426a
                     #xd280080d #xd2800b4e #x3800154e #xf10005ad #x54ffffc1 #x4b0b014c
                     #x7100819f #x54000103 #x8b2b426b #x8b2a426a #xd280040d #x3840156e
                     #x3800154e #xf10005ad #x54ffffa1)))

(let ((p *rec-pos*))
  (rec-mov 4 4)
  (rec-mov 4 3)
  (rec-mov-imm 4 0)
  (rec-mov-imm 4 #xffffffffffffffff)
  (rec-mov-imm 4 #xffff1234fffffffe)
  (a64emit-check p '(#xaa0303e4 #xd2e00004 #x92e00004 #x92800024 #xf2c24684)))

;; X16 holds the value. A far store cannot also use X16 for the offset; an unaligned near one has its own form (STURH).
(let ((p *rec-pos*))
  (rec-a64-ctx 8 0 16 65536)
  (rec-state-out 3 9 9)
  (a64emit-check p '(#xd2a00031 #xf8316a90 #xd3402130 #x78003290)))

(setf (aref *rec-alias* 0) 9 (aref *rec-alias* 1) 10)
(let ((p *rec-pos*))
  (a64emit-compare :lt 32)
  (a64emit-compare :ltu 64)
  (a64emit-compare :eq 64)
  (a64emit-check p '(#x6b0a013f #x9a9fa7eb #xeb0a013f #x9a9f27eb #xeb0a013f #x9a9f17eb)))

;; The length of a tile as the cover sees it (isel::a64-tile-bytes, the last rule of a tie: its forms times
;; A64's fixed length, the :insn-bytes of src/isa/a64's DEFCONTROL) is the length gen-plan writes for it: a form,
;; a comparison and its CSET, a load, a byte-swapped store (REV16, STRH) and a shift by 7 bits (4 forms).
(defmacro a64emit-tile-bytes ()
  `(progn
     ,@(loop for (op kind okinds) in `(("add-addsub-shift-64" :i64 (:i64 :i64))
                                       (,(getf (a64-comparison :ltu 64) :op) :i64 (:i64 :i64))
                                       ((:mem :load 32) :i64 (:i64))
                                       ((:mem :store-swap 16) :effect (:i64 :i64))
                                       ((:shift7 :left) :i64 (:i64 :i64)))
             collect (let ((plan `(:op ,op ,kind ,okinds ,@(loop for i below (length okinds) collect `(:leaf (:reg ,i)))))
                           (n (isel::a64-tile-bytes op)))
                       (multiple-value-bind (forms result vars) (gen-plan plan kind (if (eq kind :effect) 255 11))
                         (declare (ignore result))
                         `(let ((p *rec-pos*))
                            (rec-begin-insn)
                            (let ,(loop for b in vars collect (list (car b) 0)) ,@forms)
                            (unless (= (- *rec-pos* p) ,n)
                              (error ,(format nil "A64 tile ~S: gen-plan wrote ~~D bytes, its :tile-bytes ~D" op n)
                                     (- *rec-pos* p)))))))))
(setf (aref *rec-alias* 0) 9 (aref *rec-alias* 1) 10)
(a64emit-tile-bytes)

;; Vector and scalar-FP A64 glue & derived NEON/FP forms: verify exact encoding words and decode round-trip.
(let ((p *rec-pos*))
  (rec-vmov 3 3)                             ; no-op
  (rec-vmov 3 5)                             ; ORR V3.16B, V5.16B, V5.16B
  (rec-g2v 4 9)                              ; FMOV D4, X9 (proved :gpr-to-v128)
  (rec-f2g 32 10 2)                          ; FMOV W10, S2
  (rec-f2g 64 11 6)                          ; FMOV X11, D6
  (rec-a64-vctx 1 2 64)                      ; LDR Q2, [X20, #64]
  (rec-a64-vctx 0 7 80)                      ; STR Q7, [X20, #80]
  (rec-a64-vmem 1 1 12)                      ; LDR Q1, [X19, W12, UXTW]
  (rec-a64-vmem 0 1 12)                      ; STR Q1, [X19, W12, UXTW]
  (a64emit-check p '(#x4ea51ca3 #x9e670124 #x1e26004a #x9e6600cb
                     #x3dc01282 #x3d801687 #x3cec4a61 #x3cac4a61)))

;; A float value is in a V register, a constant on its way to a general one too (FMOV X, D of the wide space's mask):
;; the emitter of such a plan prepares them (rec-vec-begin), or the first one a thread runs finds none free
(let ((n 0) (bad 0))
  (dolist (tl (isel::a64-all-tiles))
    (let ((op (getf tl :op)) (kinds (getf tl :okinds)))
      (when (and (eq (getf tl :rkind) :i64) kinds (every (lambda (k) (member k '(:f32 :f64))) kinds))
        (incf n)
        (unless (variant-vec-p (list 0 nil (list (cons '(:gpr isa.ppc::rt)
                                                       (list* :op op :i64 kinds (mapcar (lambda (k) (declare (ignore k)) '(:leaf 5)) kinds))))))
          (incf bad) (format t "  ~S~%" op)))))
  (format t "forms from V registers to a general one: ~D, ~D whose emitter would not prepare them~%" n bad))
;; and a thread's first instruction with one, its set of free V registers still what a new thread has: the mask in an
;; address, as a load of the wide space takes it
(defmacro a64emit-first ()
  (let ((op (getf (or (find-if (lambda (tl) (and (stringp (getf tl :op)) (search "fmov" (getf tl :op))
                                                 (eq (getf tl :rkind) :i64) (equal (getf tl :okinds) '(:f64))))
                               (isel::a64-all-tiles))
                      (error "no FMOV from a D register among the A64 tiles"))
                  :op)))
    `(progn
       ,(gen-emitter 'a64emit-first-load (find-insn 'isa.ppc::ppu 'isa.ppc::lwz)
                     (list (list 0 nil (list (cons '(:gpr isa.ppc::rt) (list :op op :i64 '(:f64) '(:leaf #x7FFFFFFFFF)))))))
       (setq *rec-vfree* 0)
       (let ((p *rec-pos*))
         (rec-begin-insn)
         (format t "a new thread's first instruction, a constant through a V register~%")
         (a64emit-first-load ,(isa-encode 'isa.ppc::ppu 'isa.ppc::lwz :rt 3 :ra 4 :d 0) t)
         (a64emit-words p)))))
(a64emit-first)

;; Verify gen-plan on derived NEON 3-address, NEON tied (MLA), scalar FP, and scalar FP compare (:fcc).
(defmacro a64emit-vec-plans ()
  (let* ((p-add '(:op "add-advsimd-single-simd/q1-s2" :v128 (:v128 :v128)
                  (:leaf (:reg 0)) (:leaf (:reg 1))))
         (p-mla '(:op "mla-advsimd-vec/q1-s2" :v128 (:v128 :v128 :v128)
                  (:leaf (:reg 0)) (:leaf (:reg 1)) (:leaf (:reg 2))))
         (p-fadd '(:op "fadd-float/ft1" :f64 (:f64 :f64)
                   (:leaf (:fpr 0)) (:leaf (:fpr 1))))
         (p-fcmp '(:op (:fcc :f64 eq :cset) :i64 (:f64 :f64)
                   (:leaf (:fpr 0)) (:leaf (:fpr 1)))))
    (multiple-value-bind (f1 r1 v1) (gen-plan p-add :v128 24)
      (declare (ignore r1))
      (multiple-value-bind (f2 r2 v2) (gen-plan p-mla :v128 25)
        (declare (ignore r2))
        (multiple-value-bind (f3 r3 v3) (gen-plan p-fadd :f64 9)
          (declare (ignore r3))
          (multiple-value-bind (f4 r4 v4) (gen-plan p-fcmp :i64 10)
            (declare (ignore r4))
            `(progn
               (rec-begin-insn) (rec-vec-begin)
               (let ,(loop for b in v1 collect (list (car b) 0)) ,@f1)
               (rec-begin-insn) (rec-vec-begin)
               (let ,(loop for b in v2 collect (list (car b) 0)) ,@f2)
               (rec-begin-insn) (rec-vec-begin)
               (let ,(loop for b in v3 collect (list (car b) 0)) ,@f3)
               (rec-begin-insn) (rec-vec-begin)
               (let ,(loop for b in v4 collect (list (car b) 0)) ,@f4))))))))

;; Pin SPU-like 128-bit aliases V24=g0, V25=g1, V26=g2 and verify every emitted word decodes in isa.a64.
(setq *rec-gpr-bytes* 16 *rec-gpr-base* 0 *rec-fpr-base* 256)
(setf (aref *rec-valias* 0) 24 (aref *rec-valias* 1) 25 (aref *rec-valias* 2) 26
      *rec-valias-mask* (logior (ash 1 24) (ash 1 25) (ash 1 26)))
(let ((p *rec-pos*))
  (a64emit-vec-plans)
  (let ((n (floor (- *rec-pos* p) 4)) (bad 0))
    (loop for off from p below *rec-pos* by 4
          do (let ((w (logior (aref *rec-code* off) (ash (aref *rec-code* (+ off 1)) 8)
                              (ash (aref *rec-code* (+ off 2)) 16) (ash (aref *rec-code* (+ off 3)) 24))))
               (when (< (isa.a64::a64-decode w) 0) (incf bad))))
    (unless (and (> n 0) (= bad 0))
      (error "a64emit vec/fp plans: ~D words, ~D failed decode" n bad))))

;; Verify PC-relative 128-bit literal pool (LDR Qt, #imm19 + NOP alignment + pool flush) executes bit-exact in isa.a64.
(setq *rec-chain* 0 *rec-valias-n* 0 *rec-valias-slots* 0 *rec-valias-mask* 0)
(dotimes (g *rec-gprs-held*) (setf (aref *rec-alias* g) +no-reg+))
(let* ((entry (rec-emit-prologue))
       (r (progn (rec-begin-insn) (rec-vec-begin)
                 (rec-vconst-in #x1122334455667788 #x99AABBCCDDEEFF00))))
  (rec-a64-vctx 0 r 0)
  (rec-emit-end 0 1 t)
  (let* ((a64 (isa.a64:make-a64))
         (code-base #x10000) (ctx-base #x20000) (sp-base #x40000) (ret-pc #x80000))
    (host-wmem-reserve 39)
    (dotimes (i *rec-pos*)
      (with-isa (isa.a64::a64) (set-mem 8 (+ code-base i) (aref *rec-code* i))))
    (setf (aref (isa.a64:a64-x a64) 0) ctx-base
          (aref (isa.a64:a64-x a64) 30) ret-pc
          (aref (isa.a64:a64-x a64) 31) sp-base
          (isa.a64:a64-pc a64) (+ code-base entry))
    (isa.a64:a64-run a64 ret-pc 1000)
    (unless (= (isa.a64:a64-pc a64) ret-pc)
      (error "literal pool block did not return (pc=~X exc=~D)" (isa.a64:a64-pc a64) (isa.a64:a64-exc a64)))
    (let ((got (with-isa (isa.a64::a64) (mem 128 ctx-base))))
      (unless (= got (logior (ash #x1122334455667788 64) #x99AABBCCDDEEFF00))
        (error "literal pool mismatch: got ~32,'0X" got)))))

;; The price of each A64 tile as the cover sees it (isel::a64-cost) is the price of the words that gen-plan
;; writes for it: each word decoded, priced by A64's cost model (isel::a64-form-units). The length
;; (isel::a64-tile-bytes) is the length written. The operands are registers that hold their values (GPR and V
;; aliases, a tied V operand in a temporary) or an immediate, and the words count from the tile's first form, so a
;; copy or a load of an operand is not the tile's. Not checked: a call and an :smem access (no known length), the
;; carry-chain and EXTR search tiles (gen-plan writes no such node), and the V-hosted scalar FP tiles (their
;; operands are loaded from state; their :xmm forms are checked).
(defun a64emit-written-units (from)
  "the price of the A64 words written from FROM: each word decoded, priced by A64's cost model"
  (let ((sum 0) (insns (core::isa-insn-list 'isa.a64::a64)))
    (loop for p from from below *rec-pos* by 4
          do (let* ((w (logior (aref *rec-code* p) (ash (aref *rec-code* (+ p 1)) 8)
                               (ash (aref *rec-code* (+ p 2)) 16) (ash (aref *rec-code* (+ p 3)) 24)))
                    (i (isa.a64::a64-decode w)))
               (when (< i 0) (error "A64 word ~8,'0X does not decode" w))
               (incf sum (isel::a64-form-units (core::insn-name (nth i insns))))))
    sum))

(defun a64emit-checked-tile-p (tl)
  (let ((op (getf tl :op)))
    (and (not (and (consp op) (member (car op) '(:smem :call :cf-chain :dshift))))
         (not (member (getf tl :rkind) '(:f32 :f64 :space)))
         (notany (lambda (k) (member k '(:f32 :f64 :space))) (getf tl :okinds)))))

(defmacro a64emit-tile-prices ()
  (let ((n 0) (skip 0))
    `(progn
       ,@(loop for tl in (isel::a64-tiles)
               when (a64emit-checked-tile-p tl)
                 collect (let* ((op (getf tl :op)) (kind (getf tl :rkind)) (okinds (getf tl :okinds))
                                (plan `(:op ,op ,kind ,okinds
                                            ,@(loop for k in okinds for i from 0
                                                    collect (cond ((consp k) '(:leaf 1))
                                                                  ((and (= i 0) (getf tl :tied) (eq k :v128))
                                                                   '(:leaf (:reg 3)))
                                                                  (t `(:leaf (:reg ,i)))))))
                                (units (isel::a64-cost op kind))
                                (bytes (isel::a64-tile-bytes op)))
                           (incf n)
                           (multiple-value-bind (forms result vars) (gen-plan plan kind 255)
                             (declare (ignore result))
                             ;; each operand leaf is one form, and gen-plan writes the operands first
                             `(let ((p0 *rec-pos*) (p 0))
                                (rec-begin-insn) (rec-vec-begin)
                                (let ,(loop for b in vars collect (list (car b) 0))
                                  ,@(subseq forms 0 (length okinds))
                                  (setq p *rec-pos*)
                                  ,@(nthcdr (length okinds) forms))
                                (let ((u (a64emit-written-units p)) (b (- *rec-pos* p)))
                                  (unless (and (= u ,units) (= b ,bytes))
                                    (error ,(format nil "A64 tile ~S: gen-plan wrote ~~D bytes, ~~D units; the cover ~
                                                         counts ~D bytes, ~D units" op bytes units)
                                           b u)))
                                (setq *rec-pos* p0))))
               else do (incf skip))
       (format t "A64 tiles priced as written: ~D, not checked: ~D~%" ,n ,skip))))

(setq *rec-gpr-bytes* 16 *rec-gpr-base* 0 *rec-fpr-base* 256)
(setf (aref *rec-alias* 0) 9 (aref *rec-alias* 1) 10 (aref *rec-alias* 2) 12 (aref *rec-alias* 3) 13)
(setf (aref *rec-valias* 0) 24 (aref *rec-valias* 1) 25 (aref *rec-valias* 2) 26
      *rec-valias-mask* (logior (ash 1 24) (ash 1 25) (ash 1 26)))
(a64emit-tile-prices)

;; The copy of a tied operand is a price of where the operand lives (gen.lisp, "tied copies"), not of the tile.
;; Each tied V tile again, its tied operand now the alias of a guest register that lives on after it (guest
;; register 0, V24; the result in no alias): gen-plan copies the alias into the result's register before the
;; form, so what it writes is the tile's price and one copy at the host's price of it (COPY-UNITS), the
;; price that the placement uses.
(defmacro a64emit-tied-copies ()
  (let ((n 0) (copy (copy-units :v128)))
    `(progn
       ,@(loop for tl in (isel::a64-tiles)
               when (and (a64emit-checked-tile-p tl) (getf tl :tied) (eq (first (getf tl :okinds)) :v128))
                 collect (let* ((op (getf tl :op)) (kind (getf tl :rkind)) (okinds (getf tl :okinds))
                                (plan `(:op ,op ,kind ,okinds
                                            ,@(loop for k in okinds for i from 0
                                                    collect (if (consp k) '(:leaf 1) `(:leaf (:reg ,i))))))
                                (units (+ (isel::a64-cost op kind) copy))
                                (bytes (+ (isel::a64-tile-bytes op) 4)))
                           (unless (eql (tied-operand plan) 0)
                             (error "A64 tile ~S is :tied, and TIED-OPERAND does not name its first operand" op))
                           (incf n)
                           (multiple-value-bind (forms result vars) (gen-plan plan kind 255)
                             (declare (ignore result))
                             `(let ((p0 *rec-pos*) (p 0))
                                (rec-begin-insn) (rec-vec-begin)
                                (let ,(loop for b in vars collect (list (car b) 0))
                                  ,@(subseq forms 0 (length okinds))
                                  (setq p *rec-pos*)
                                  ,@(nthcdr (length okinds) forms))
                                (let ((u (a64emit-written-units p)) (b (- *rec-pos* p)))
                                  (unless (and (= u ,units) (= b ,bytes))
                                    (error ,(format nil "A64 tile ~S, tied operand in a live alias: gen-plan wrote ~~D ~
                                                         bytes, ~~D units; the tile and its copy count ~D bytes, ~D units"
                                                    op bytes units)
                                           b u)))
                                (setq *rec-pos* p0)))))
       (format t "A64 tied V tiles with the operand in a live alias, priced as written with one copy of ~D units: ~D~%"
               ,copy ,n))))

(a64emit-tied-copies)

;; Wave 2 (#1992): A64 block-level 128-bit :slot vector aliasing (read-first, write-first, banned)
(let ((slot-off #x400)
      (ban-off  #x410))
  (setq *rec-vgprs* 32 *rec-gpr-bytes* 16 *rec-counting* 1)
  ;; 1) Read-first slot touched 3 times + banned slot touched 3 times
  (rec-vbegin-block)
  (dotimes (i 3)
    (rec-vslot-count slot-off) (rec-vslot-read slot-off) (rec-vslot-write slot-off)
    (rec-vslot-count ban-off) (rec-vslot-read ban-off) (rec-vslot-ban ban-off))
  (rec-choose-vhot)
  (let ((a (rec-vslot-want slot-off))
        (b (rec-vslot-want ban-off)))
    (when (= a +no-reg+) (error "A64 vslot: expected read-first slot to be aliased"))
    (unless (= b +no-reg+) (error "A64 vslot: expected banned slot not to be aliased, got V~D" b))
    (setq *rec-pos* 0)
    (rec-vload-entry)
    (let ((p1 *rec-pos*))
      (unless (= p1 4) (error "A64 vslot read-first: expected 1 LDR (4 bytes), got ~D" p1))
      (let ((r (rec-vslot-in slot-off)))
        (unless (and (= r a) (= *rec-pos* p1))
          (error "A64 vslot-in: expected alias V~D with 0 bytes, got V~D (~D bytes)" a r (- *rec-pos* p1)))
        (rec-vslot-out slot-off r)
        (unless (= *rec-pos* p1)
          (error "A64 vslot-out in-place: expected 0 bytes, got ~D" (- *rec-pos* p1))))
      (rec-vflush-dirty)
      (unless (= (- *rec-pos* p1) 4)
        (error "A64 vslot flush: expected 1 STR (4 bytes), got ~D" (- *rec-pos* p1)))))
  ;; 2) Write-first slot touched 2 times -> skips entry load
  (rec-vbegin-block)
  (rec-vslot-count slot-off) (rec-vslot-write slot-off)
  (rec-vslot-count slot-off) (rec-vslot-read slot-off) (rec-vslot-write slot-off)
  (rec-choose-vhot)
  (let ((a (rec-vslot-want slot-off)))
    (when (= a +no-reg+) (error "A64 vslot write-first: expected slot to be aliased"))
    (setq *rec-pos* 0)
    (rec-vload-entry)
    (unless (= *rec-pos* 0) (error "A64 vslot write-first: expected 0 entry bytes, got ~D" *rec-pos*))
    (rec-vslot-out slot-off a)
    (rec-vflush-dirty)
    (unless (= *rec-pos* 4) (error "A64 vslot write-first flush: expected 4 bytes, got ~D" *rec-pos*)))
  (format t "A64 vslot aliasing: read-first, write-first, and banned checks ok~%"))

;; The table probe's stub (emita64.lisp, rec-probe-stub-write-at) run in isa.a64, on a table of 16 slots in its
;; memory, against a model of block.lisp's REC-SLOT and the run loop's tests (no hook, 0 < length <= the budget
;; left): a key at its home, keys past other keys, past a tombstone (tag 1) and around the end of the table, a key
;; with no block, a hook, a length of 0, a length one past the budget and one equal to it. Then an exit's call of the
;; stub (rec-emit-link-probe): on to its hit with the entry in X10, or on past the call where the stub said 0. The
;; words are printed for llvm-mc -disassemble -triple=aarch64 (LDAR X14, [X14] the tag's load).
(defconstant +probe-bits+ 4)
(defconstant +probe-shift+ 2)
(defun probe-home (key)
  (ash (ldb (byte 64 0) (* (ash key (- +probe-shift+)) #x9E3779B97F4A7C15)) (- +probe-bits+ 64)))

(let* ((a64 (isa.a64:make-a64)) (ctx (rec-reg :context))
       (stub-at #x100000) (exit-at #x101000) (ctx-base #x110000) (tags #x120000) (entries #x121000)
       (lens #x122000) (hooks #x123000) (rec #x124000) (sp-base #x140000) (ret-pc #x180000) (base #x200000)
       (n (ash 1 +probe-bits+)) (cases 0) (bad 0) (probed 0))
  (setq *rec-pc-bytes* 8 *rec-pc-at* 512)
  (host-wmem-reserve 39)
  (labels ((poke (addr width v)
             (with-isa (isa.a64::a64)
               (ecase width (8 (set-mem 8 addr v)) (32 (set-mem 32 addr v)) (64 (set-mem 64 addr v)))))
           (peek (addr width)
             (with-isa (isa.a64::a64) (ecase width (8 (mem 8 addr)) (32 (mem 32 addr)) (64 (mem 64 addr)))))
           (load-code (at) (dotimes (i *rec-pos*) (poke (+ at i) 8 (aref *rec-code* i))))
           (slot-of (key)
             ;; REC-SLOT: from the home, past other tags (tombstones too), to the key's tag or an empty slot
             (let ((s (probe-home key)))
               (loop (let ((tg (peek (+ tags (* 8 s)) 64)))
                       (when (or (= tg (+ key 1)) (= tg 0)) (return s)))
                     (setq s (logand (+ s 1) (- n 1))))))
           (fill-slot (s key len hook entry)
             (poke (+ tags (* 8 s)) 64 (if (= key 0) 1 (+ key 1)))
             (poke (+ lens s) 8 len) (poke (+ hooks s) 8 hook) (poke (+ entries (* 4 s)) 32 entry)
             nil)
           (model (key left)
             (let ((s (slot-of key)))
               (if (and (= (peek (+ tags (* 8 s)) 64) (+ key 1)) (= (peek (+ hooks s) 8) 0)
                        (> (peek (+ lens s) 8) 0) (<= (peek (+ lens s) 8) left))
                   (+ base (peek (+ entries (* 4 s)) 32))
                   0)))
           (key-at-home (h from)
             ;; the first 4-aligned key from FROM whose home is H
             (loop for k from from by 4 when (= (probe-home k) h) return k))
           (run-stub (key left)
             (poke (+ ctx-base 512) 64 key)
             (poke (+ rec 4) 32 left)
             (setf (aref (isa.a64:a64-x a64) ctx) ctx-base (aref (isa.a64:a64-x a64) 15) rec
                   (aref (isa.a64:a64-x a64) 9) #x5A5A (aref (isa.a64:a64-x a64) 10) #xDEAD
                   (aref (isa.a64:a64-x a64) 30) ret-pc (aref (isa.a64:a64-x a64) 31) sp-base
                   (isa.a64:a64-pc a64) stub-at)
             (isa.a64:a64-run a64 ret-pc 10000)
             (unless (and (= (isa.a64:a64-pc a64) ret-pc) (= (aref (isa.a64:a64-x a64) 9) #x5A5A)
                          (= (aref (isa.a64:a64-x a64) 15) rec) (= (aref (isa.a64:a64-x a64) ctx) ctx-base))
               (error "table probe stub: key ~X did not return with X9, X15 and the context kept (pc ~X exc ~D)"
                      key (isa.a64:a64-pc a64) (isa.a64:a64-exc a64)))
             (aref (isa.a64:a64-x a64) 10))
           (check (what key left)
             (let ((want (model key left)) (got (run-stub key left)))
               (incf cases)
               (unless (= want 0) (incf probed))
               (unless (= want got)
                 (incf bad)
                 (format t "table probe ~A: key ~X left ~D: the stub ~X, the model ~X~%" what key left got want))
               (unless (= (peek (+ rec 36) 32) probed)
                 (incf bad)
                 (format t "table probe ~A: the record counts ~D probed, ~D expected~%" what (peek (+ rec 36) 32)
                         probed)))))
    (dotimes (s n) (poke (+ tags (* 8 s)) 64 0))
    (poke (+ rec 36) 32 0)
    ;; the stub, and the exit's call of it
    (rec-probe-stub-write-at tags entries lens hooks base +probe-shift+ +probe-bits+)
    (load-code stub-at)
    (format t "the table probe's stub, ~D words:~%" (floor *rec-pos* 4))
    (a64emit-words 0)
    (let* ((k1 (key-at-home 5 #x1000)) (k2 (key-at-home 5 (+ k1 4))) (k3 (key-at-home 5 (+ k2 4)))
           (k4 (key-at-home 5 (+ k3 4))) (kw (key-at-home 15 #x1000)) (kw2 (key-at-home 15 (+ kw 4)))
           (kh (key-at-home 9 #x1000)) (kz (key-at-home 10 #x1000)) (kl (key-at-home 11 #x1000)))
      ;; home 5: k1, k2, a tombstone, k3 (k4 none, past them to slot 9's hook block, then 10's, 11's, 12 empty)
      (fill-slot 5 k1 4 0 #x40) (fill-slot 6 k2 4 0 #x80) (fill-slot 7 0 0 0 0) (fill-slot 8 k3 4 0 #xC0)
      (fill-slot 9 kh 4 1 #x100) (fill-slot 10 kz 0 0 #x140) (fill-slot 11 kl 6 0 #x180)
      ;; home 15: kw, then kw2 around the end at slot 0
      (fill-slot 15 kw 2 0 #x1C0) (fill-slot 0 kw2 2 0 #x200)
      (check "at its home" k1 10)
      (check "past a key" k2 10)
      (check "past a tombstone" k3 10)
      (check "with no block" k4 10)
      (check "around the end" kw2 10)
      (check "at a hook" kh 10)
      (check "of no instruction" kz 10)
      (check "past the budget" kl 5)
      (check "at the budget" kl 6)
      ;; an exit's call: X21 keeps the harness's return; the hit says 1 in X0 and the entry in X1, a miss 2
      (setq *rec-probe-stub* stub-at *rec-pos* 0)
      (rec-mov 21 30)
      (let ((skip (rec-emit-skip)) (hit *rec-pos*) (from 0))
        (rec-mov-imm 0 1)
        (rec-mov 1 10)
        (rec-a64 (a64w ret :rn 21))
        (rec-patch-rel32 skip)
        (setq from *rec-pos*)
        (rec-emit-link-probe hit)
        (format t "an exit's call of the stub at ~X, then on to its hit:~%" stub-at)
        (a64emit-words from)
        (rec-mov-imm 0 2)
        (rec-a64 (a64w ret :rn 21)))
      (load-code exit-at)
      (flet ((run-exit (key)
               (poke (+ ctx-base 512) 64 key)
               (poke (+ rec 4) 32 10)
               (setf (aref (isa.a64:a64-x a64) ctx) ctx-base (aref (isa.a64:a64-x a64) 15) rec
                     (aref (isa.a64:a64-x a64) 30) ret-pc (aref (isa.a64:a64-x a64) 31) sp-base
                     (isa.a64:a64-pc a64) exit-at)
               (isa.a64:a64-run a64 ret-pc 10000)
               (list (aref (isa.a64:a64-x a64) 0) (aref (isa.a64:a64-x a64) 1))))
        (unless (equal (run-exit k2) (list 1 (+ base #x80)))
          (incf bad) (format t "an exit's probe of a key the table holds: ~S~%" (run-exit k2)))
        (unless (= (first (run-exit k4)) 2)
          (incf bad) (format t "an exit's probe of a key the table does not hold: ~S~%" (run-exit k4))))))
  (format t "table probe stub in isa.a64: ~D cases, ~D probed, ~D differ from the table's rule~%" cases probed bad)
  (unless (= bad 0) (error "the A64 table probe's stub differs from block.lisp's rule")))

;; Default el0 A64 model (no :lse feature): rec-aot-emit-atomic must expand and emit ARMv8.0 LL/SC + DMB ISH
;; for every op and width without requiring FEAT_LSE encodings.
(let ((old-base *rec-gpr-base*) (old-stride *rec-gpr-stride*) (old-bytes *rec-gpr-bytes*)
      (old-feats *rec-host-features*) (checked 0))
  (setq *rec-gpr-base* 0 *rec-gpr-stride* 8 *rec-gpr-bytes* 8)
  (dolist (feats (list 0 +rec-a64-feat-lse+))
    (setq *rec-host-features* feats)
    (dolist (spec '((#x24 14 14 14 13) (#x25 9 9 9 9) (#x26 9 9 9 9)
                    (#x27 9 9 9 9) (#x28 9 9 9 9) (#x29 8 8 8 8)))
      (let ((op (first spec)))
        (loop for wc from 0 to 3
              for want-words in (rest spec)
              do (setq *rec-pos* 0)
                 (rec-aot-emit-atomic op wc 2 0 1)
                 (unless (= *rec-pos* (* 4 want-words))
                   (error "el0 atomic op=~X wc=~D feats=~X: got ~D bytes, want ~D"
                          op wc feats *rec-pos* (* 4 want-words)))
                 (incf checked)))))
  (setq *rec-pos* 0)
  (rec-aot-emit-atomic #x2A 0 0 0 0)
  (unless (= *rec-pos* 4) (error "el0 fence: got ~D bytes, want 4" *rec-pos*))
  (setq *rec-gpr-base* old-base *rec-gpr-stride* old-stride *rec-gpr-bytes* old-bytes
        *rec-host-features* old-feats)
  (format t "el0 aot atomics (no :lse): ~D op/width cases emit ARMv8.0 LL/SC + DMB ISH~%" checked))
