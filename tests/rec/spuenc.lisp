;; The SPU emitters' bytes (spuglue.lisp), unit by unit, as rec_enc reads the
;; PowerPC's: each instruction is emitted for a sample word, its bytes
;; decoded with x86-decode, and the decoded forms compared with its plans':
;; the plans' forms in order, and between them only moves (a register read
;; from the state, a constant from the pool, a result stored). Then the
;; check itself on a mutant, the pool's bytes, and the store's hook call.
(in-package :rec)

(defvar *names* (let ((v (make-array isa.x86::+x86-forms+ :initial-element nil)))
                  (dolist (f (x86-form-list) v) (setf (aref v (x86f-index f)) (x86f-name f)))))
;; between the plans' forms: a GPR's load, store or constant, and a 128-bit register's load, store or copy,
;; the recompiler's moves on each kind of host (vec.lisp's *REC-VMOVE-FORMS*), named as X86-FORM-INDEX finds them
(defvar *moves* (append '(isa.x86::mov.r64.r/m64 isa.x86::mov.r/m64.r64 isa.x86::mov.r64.imm64
                          isa.x86::mov.r32.r/m32 isa.x86::mov.r/m32.r32 isa.x86::mov.r/m32.imm32
                          isa.x86::mov.r32.imm32 isa.x86::movzx.r32.r/m8 isa.x86::mov.r/m8.r8)
                        (loop for tier in *rec-vmove-forms*
                              append (loop for k in (cdr tier)
                                           collect (x86f-name (or (x86-form-named (cdr k))
                                                                  (error "rec_spuenc: the move ~S is no x86 form"
                                                                         (cdr k))))))))
;; after a store into the space: the write filter's inline mark and test (defmem spu: no call when
;; no code page was written), the write hook's call and the block left on a true result
(defvar *hook-call* '(isa.x86::shr.r/m32.imm8 isa.x86::xor.r/m32.r32 isa.x86::bts.r/m64.r64
                      isa.x86::or.r/m64.r64 isa.x86::test.r/m64.r64
                      isa.x86::cmp.r/m64.imm8 isa.x86::je.rel32
                      isa.x86::push.r64 isa.x86::pop.r64 isa.x86::call.r/m64 isa.x86::test.r/m8.r8 isa.x86::je.rel8
                      isa.x86::jmp.rel32))
;; around a defcall: saving membase/context/args, setting pc/npc, testing exit-mask, leaving early on stall/halt
(defvar *call-seq* '(isa.x86::push.r64 isa.x86::pop.r64 isa.x86::test.r/m32.imm32 isa.x86::je.rel32
                     isa.x86::jmp.rel32 isa.x86::sub.r/m64.imm8 isa.x86::add.r/m64.imm8
                     isa.x86::add.r/m32.imm32))
(defvar *fails* 0)

(defun decoded (start end)
  "the forms of the bytes of *rec-code* from START to END: ((name reg rm mem) ...)"
  (let ((x (make-x86-insn)) (p start) (out nil))
    (loop while (< p end)
          do (let ((f (x86-decode *rec-code* p x)))
               (when (< f 0) (push (list :bad (aref *rec-code* p)) out) (return))
               (push (list (aref *names* f) (x86i-reg x) (x86i-rm x) (x86i-mem x)) out)
               (setq p (+ p (x86i-len x)))))
    (nreverse out)))

(defun show (what forms)
  (format t "~A:~{ ~(~A~)~}~%" what
          (mapcar (lambda (d) (if (eq (car d) :bad) "BAD"
                                  (format nil "~A~:[(~D,~D)~;[mem]~]" (first d) (= (fourth d) 1) (second d) (third d))))
                  forms)))

(defun plan-forms (name)
  "the forms NAME's first variant's plans emit, in order (stores last)"
  (let* ((writes (third (second (assoc name *tilings*))))
         (isel::*prove-isa* 'isa.spu::spu)
         (ops (if (find :call writes :key #'caar)
                  (append (mapcan (lambda (w) (when (eq (caar w) :call-arg) (isel::plan-ops (cdr w))))
                                  writes)
                          (list 'isa.x86::call.r/m64)
                          (mapcan (lambda (w) (unless (member (caar w) '(:call :call-arg)) (isel::plan-ops (cdr w))))
                                  writes))
                  (variant-ops writes))))
    (mapcan (lambda (op)
              (cond ((and (consp op) (eq (car op) :cc))
                     (if (string= (subseq (isa.x86::x86-mnemonic (find-x86-form (third op))) 0 3) "set")
                         (list (second op) (third op) 'isa.x86::movzx.r32.r/m8)
                         (list (second op) (third op))))
                    ((and (consp op) (member (car op) '(:mem :smem))) (list (second op)))
                    ;; a result in an implicit register: its form (RAX and RDX moved around it)
                    ((and (consp op) (eq (car op) :out)) (list (second op)))
                    ;; one form's carry or overflow: the form, SETB or SETO, MOVZX
                    ((and (consp op) (eq (car op) :cfout1))
                     (list (second op) 'isa.x86::setb.r/m8 'isa.x86::movzx.r32.r/m8))
                    ((and (consp op) (eq (car op) :ofout1))
                     (list (second op) 'isa.x86::seto.r/m8 'isa.x86::movzx.r32.r/m8))
                    ;; a scalar float form on general registers (the doubles' directed roundings): each float
                    ;; operand's move into an XMM register, the form, the result's move out
                    ((and (consp op) (eq (car op) :xmm))
                     (let ((tile (isel::x86-tile-of op)))
                       (append (loop for w in (getf tile :widths)
                                     when w collect (if (= w 64) 'isa.x86::vmovq.xmm.r64/m64 'isa.x86::vmovd.xmm.r32/m32))
                               (list (second op)
                                     (if (eql (getf tile :rwidth) 32) 'isa.x86::vmovd.r32/m32.xmm 'isa.x86::vmovq.r64/m64.xmm)))))
                    ((and (consp op) (eq (car op) :fpflags))
                     (let ((tile (isel::x86-tile-of op)))
                       (append (loop for w in (getf tile :widths)
                                     when w collect (if (= w 64) 'isa.x86::vmovq.xmm.r64/m64 'isa.x86::vmovd.xmm.r32/m32))
                               (list (rec-glue-form-name :status-load nil) (second op) (rec-glue-form-name :status-store nil)))))
                    ((consp op) (error "plan-forms: a node kind this test does not know: ~S" op))
                    (t (list op))))
            ops)))

;; a seeded variant's way to the interpreter when its seed does not hold (the doubles' rounding modes: gen.lisp,
;; SEEDED-EMIT), after its plans
(defvar *seed-forms* '(isa.x86::jmp.rel32 isa.x86::push.r64 isa.x86::pop.r64 isa.x86::mov.r64.imm64
                       isa.x86::mov.r32.imm32 isa.x86::call.r/m64 isa.x86::test.r/m8.r8 isa.x86::je.rel8
                       isa.x86::add.r/m32.imm32 isa.x86::mov.r/m64.r64 isa.x86::mov.r/m32.imm32 isa.x86::jmp.rel8))

(defun check-plan (name forms)
  "are FORMS NAME's plans' forms in order, with only moves between (some of
   them, with a static choice; a seeded variant: its seed's test and jump
   first, its interpreter's way after)?"
  (let* ((want (mapcar #'word-name (plan-forms name))) (got (mapcar (lambda (f) (word-name (first f))) forms))
         (has-call (find :call (third (second (assoc name *tilings*))) :key #'caar))
         (static (some (lambda (w) (isel::mentions-p (cdr w) '(:static))) (third (second (assoc name *tilings*)))))
         (seeded (some #'isel::seed-guard-p (second (second (assoc name *tilings*))))))
    (when seeded
      (unless (and (eq (first got) 'isa.x86::test.r/m32.imm32)
                   (member (second got) '(isa.x86::jne.rel32 isa.x86::je.rel32)))
        (return-from check-plan nil))
      (setq got (cddr got)))
    (loop for g in got
          do (cond ((and want (eq g (car want))) (pop want))
                   ((member g *moves*))
                   ((and want (imm0-identity-i64-width (car want))
                         (let ((rest (member g want)))
                           (and rest (loop for x on want until (eq x rest)
                                           always (imm0-identity-i64-width (car x))))))
                    (setq want (cdr (member g want))))
                   ((and has-call (member g *call-seq*)))
                   ((and (null want) (member g *hook-call*)))
                   ((and static (member g want)) (setq want (cdr (member g want))))
                   ((and seeded (null want) (member g *seed-forms*)))
                   (t (return-from check-plan nil))))
    (or static (every #'imm0-identity-i64-width want))))

(defun sample (name)
  ;; i8: a scale the manual defines for each conversion (cflts, cfltu: 173 - i8, up to 126; csflt, cuflt: 155 - i8)
  (isa-encode 'spu name :rt 3 :ra 4 :rb 5 :rc 6 :i7 5 :i8 150 :i10 7 :i16 #x1234 :i18 #x2345 :ca 1 :sa 2))

(defun emit-one (insn)
  "INSN's code alone, then the pool -> where the code ends"
  (setq *rec-pos* 0 *rec-insn-pc* #x100 *rec-insn-index* 0)
  (rec-begin)
  (rec-begin-insn)
  (unless (rec-native insn t) (error "~X is not native" insn))
  (let ((end *rec-pos*))
    (rec-pool-flush)
    end))

;; an EVEX form is written as its VEX word where its registers allow (REC-SHORT-FORM): both sides of a comparison take
;; the VEX form's name, that of the first form with its encoding, which is what the decoder finds
(defvar *words* (let ((first-of (make-hash-table :test 'eql)) (words (make-hash-table :test 'eq)))
                  (dolist (f (x86-form-list))
                    (unless (gethash (x86f-enc f) first-of) (setf (gethash (x86f-enc f) first-of) (x86f-name f))))
                  (dolist (p (isel:x86-short-words) words)
                    (setf (gethash (first p) words)
                          (gethash (x86f-enc (x86-form-named (second p))) first-of)))))

(defun word-name (name) (gethash name *words* name))

(defvar *largest* 0 "the most bytes an emitter wrote (its code; the pool is counted apart)")

(dolist (x (remove 'isa.spu::stqd *tilings* :key #'car))
  (let* ((name (car x)) (end (emit-one (sample name))) (forms (decoded 0 end))
         (good (check-plan name forms)))
    (setq *largest* (max *largest* end))
    (unless good (incf *fails*))
    (show (format nil "~(~A~)~:[ MISMATCH~;~]~@[ pool ~D~]" name good (and (> *rec-pos* end) (- *rec-pos* end))) forms)))

;; a translator ends a block before an instruction that might not fit, sized by this bound
(format t "the largest instruction's code: ~D bytes, ~:[OVER~;under~] the bound of ~D~%"
        *largest* (<= *largest* +rec-insn-max-bytes+) +rec-insn-max-bytes+)

;; the check on a mutant: one instruction's code is not another's plan
(dolist (m '((isa.spu::a . isa.spu::sf) (isa.spu::and . isa.spu::or) (isa.spu::ai . isa.spu::andi)))
  (let ((forms (decoded 0 (emit-one (sample (car m))))))
    (format t "~(~A~)'s code against ~(~A~)'s plan: ~:[rejected~;ACCEPTED~]~%" (car m) (cdr m)
            (check-plan (cdr m) forms))))

;; the pool: il r3, 0x1234 loads the splatted word rip-relative; its 16
;; bytes follow the code at a 16-byte boundary, where the displacement points
(let* ((end (emit-one (isa-encode 'spu 'isa.spu::il :rt 3 :i16 #x1234)))
       (base (* 16 (ceiling end 16)))
       (x (make-x86-insn))
       (f (x86-decode *rec-code* 0 x))
       (after (and (>= f 0) (x86i-len x)))
       (disp (and after (isa.x86::x86-read *rec-code* (- after 4) 4))))
  (show "il r3,0x1234" (decoded 0 end))
  (format t "pool at ~D (code ends at ~D), the load's displacement ~D from ~D, bytes~{ ~2,'0X~}~%"
          base end disp after (loop for i below 16 collect (aref *rec-code* (+ base i)))))

;; cbd reads a mask where it lies: PANDN/VPANDN/VPANDND (or VPCMPEQB when VPTERNLOGD
;; folds the bitwise tail on AVX-512VL)'s r/m is the pool, 16-aligned after the code,
;; and the displacement before the next form points at it
(let* ((end (emit-one (isa-encode 'spu 'isa.spu::cbd :rt 3 :ra 4 :i7 5)))
       (base (* 16 (ceiling end 16)))
       (x (make-x86-insn))
       (at (loop with pos = 0
                 while (< pos end)
                 do (let ((f (x86-decode *rec-code* pos x)))
                      (when (< f 0) (return nil))
                      (setq pos (+ pos (x86i-len x)))
                      (when (and (member (aref *names* f)
                                         '(isa.x86::pandn.xmm.xmm/m128
                                           isa.x86::vpandn.xmm.xmm.xmm/m128
                                           isa.x86::vpandnd.xmm.xmm.xmm/m128
                                           isa.x86::vpcmpeqb.xmm.xmm.xmm/m128))
                                 (= (x86i-mem x) 1))
                        (return pos))))))
  (format t "cbd: pandn's operand ~:[NOT IN THE POOL~;in the pool, at a 16-byte boundary~]~%"
          (and at (let ((target (+ at (isa.x86::x86-read *rec-code* (- at 4) 4))))
                    (and (>= target base) (< target *rec-pos*) (= (mod (- target base) 16) 0))))))

;; the store written for the test: the address computed, the filter's pages marked, the store through
;; the space, then the write hook's call, skipped when the filter wants none, and the block left on a
;; true result
(let ((end (emit-one (isa-encode 'spu 'isa.spu::stqd :rt 5 :ra 6 :i10 0))))
  (show "store rt 5 at ra 6" (decoded 0 end)))

;; a block with >20 hot vector GPRs exercises xmm16..xmm31 via EVEX when
;; AVX-512VL is present, a form without EVEX (ceq's VPCMPEQD) whose operands
;; and result are such aliases (rec-vlow, rec-vlow-want), and falls back to
;; <=16 aliases without AVX-512VL. A form without EVEX given xmm16 and up is
;; x86-emit's refusal, which stops the run (src/isa/x86/enc.lisp): its bytes
;; could not show it, as VEX keeps the low four bits of a register's number
(let ((blk (nconc (loop for g from 1 to 22
                        collect (isa-encode 'spu 'isa.spu::a :rt g :ra g :rb g))
                  (loop for g from 1 to 22
                        collect (isa-encode 'spu 'isa.spu::or :rt g :ra g :rb g))
                  (list (isa-encode 'spu 'isa.spu::and :rt 22 :ra 1 :rb 2)
                        (isa-encode 'spu 'isa.spu::ceq :rt 21 :ra 18 :rb 19)
                        (isa-encode 'spu 'isa.spu::a :rt 22 :ra 21 :rb 20)))))
  (setq *rec-pos* 0 *rec-npool* 0 *rec-nfix* 0 *rec-insn-pc* #x200 *rec-insn-index* 0)
  (rec-begin)
  (rec-vbegin-block)
  (dolist (w blk) (rec-native w nil))
  (rec-choose-vhot)
  (rec-vload-hot)
  (dolist (w blk)
    (rec-begin-insn)
    (unless (rec-native w t) (error "~X is not native" w)))
  (rec-vflush-dirty)
  (let* ((end *rec-pos*)
         (x (make-x86-insn))
         (p 0)
         (bad 0)
         (high-evex 0))
    (loop while (< p end)
          do (let ((f (x86-decode *rec-code* p x)))
               (if (< f 0)
                   (progn (incf bad) (return))
                   (progn
                     (when (or (>= (x86i-reg x) 16)
                               (and (= (x86i-mem x) 0) (>= (x86i-rm x) 16))
                               (>= (x86i-vvvv x) 16))
                       (incf high-evex))
                     (setq p (+ p (x86i-len x)))))))
    (unless (= bad 0)
      (error "32-reg block failed: bad=~D" bad))
    (if (> +rec-nvalias-extra+ 0)
        (unless (and (>= *rec-valias-n* 20) (> high-evex 0))
          (error "expected >=20 EVEX aliases and high-reg encodings, got aliases=~D high-evex=~D"
                 *rec-valias-n* high-evex))
        (unless (and (<= *rec-valias-n* 16) (= high-evex 0))
          (error "expected <=16 aliases without EVEX, got aliases=~D high-evex=~D"
                 *rec-valias-n* high-evex)))
    (format t "hot 22-reg block: aliases ~D, high-evex ~D, bad ~D~%" *rec-valias-n* high-evex bad)))

;; Wave 2 (#1992): multi-insn SPU float block verifies both:
;;   1) block-level 128-bit :slot aliasing of fpscr (loaded once on entry, 0 body loads/stores,
;;      flushed once on exit; 0 entry loads when write-first via fscrwr);
;;   2) every VPTERNLOGD [rip+pool], imm8 has exact disp32 at (- after 5) targeting a 16-byte
;;      aligned constant in the flushed pool.
(let* ((fpscr-off (slot-offset spu fpscr))
       (ctx-reg (rec-reg :context))
       (run-float-blk
         (lambda (label blk expect-entry-load)
           (setq *rec-pos* 0 *rec-npool* 0 *rec-nfix* 0 *rec-insn-pc* #x300 *rec-insn-index* 0)
           (rec-begin)
           (rec-vbegin-block)
           (dolist (w blk) (rec-native w nil))
           (rec-choose-vhot)
           (let ((fpscr-reg (rec-vslot-want fpscr-off)))
             (when (= fpscr-reg +no-reg+)
               (error "~A: expected fpscr (off ~D) to be vector-aliased" label fpscr-off))
             (let ((p0 *rec-pos*))
               (rec-vload-entry)
               (let ((p1 *rec-pos*))
                 (dolist (w blk)
                   (rec-begin-insn)
                   (unless (rec-native w t) (error "~A: ~X is not native" label w)))
                 (let ((p2 *rec-pos*))
                   (rec-vflush-dirty)
                   (let* ((p3 *rec-pos*)
                          (base (* 16 (ceiling p3 16))))
                     (rec-pool-flush)
                     (let ((x (make-x86-insn))
                           (entry-fpscr 0) (body-fpscr 0) (exit-fpscr 0)
                           (ternlog-mem 0) (ternlog-bad 0))
                       (flet ((scan (start stop on-insn)
                                (let ((p start))
                                  (loop while (< p stop)
                                        do (let ((f (x86-decode *rec-code* p x)))
                                             (when (< f 0) (error "~A: bad x86 byte at ~D" label p))
                                             (let ((after (+ p (x86i-len x))))
                                               (funcall on-insn (aref *names* f) p after)
                                               (setq p after)))))))
                         (scan p0 p1 (lambda (nm p after)
                                       (declare (ignore nm p after))
                                       (when (and (= (x86i-mem x) 1) (= (x86i-base x) ctx-reg)
                                                  (= (x86i-disp x) fpscr-off))
                                         (incf entry-fpscr))))
                         (scan p1 p2 (lambda (nm p after)
                                       (declare (ignore p))
                                       (when (and (= (x86i-mem x) 1) (= (x86i-base x) ctx-reg)
                                                  (= (x86i-disp x) fpscr-off))
                                         (incf body-fpscr))
                                       (when (and (eq nm 'isa.x86::vpternlogd.xmm.xmm.xmm/m128.imm8)
                                                  (= (x86i-mem x) 1))
                                         (incf ternlog-mem)
                                         (let* ((raw (isa.x86::x86-read *rec-code* (- after 5) 4))
                                                (disp (if (logbitp 31 raw) (- raw (ash 1 32)) raw))
                                                (target (+ after disp)))
                                           (unless (and (>= target base) (< target *rec-pos*)
                                                        (= (mod (- target base) 16) 0))
                                             (incf ternlog-bad))))))
                         (scan p2 p3 (lambda (nm p after)
                                       (declare (ignore nm p after))
                                       (when (and (= (x86i-mem x) 1) (= (x86i-base x) ctx-reg)
                                                  (= (x86i-disp x) fpscr-off))
                                         (incf exit-fpscr)))))
                       (unless (and (= entry-fpscr expect-entry-load) (= body-fpscr 0) (= exit-fpscr 1)
                                    (> ternlog-mem 0) (= ternlog-bad 0))
                         (error "~A: fpscr entry=~D (want ~D) body=~D exit=~D ternlog-mem=~D bad=~D"
                                label entry-fpscr expect-entry-load body-fpscr exit-fpscr ternlog-mem ternlog-bad))
                       (format t "~A: fpscr aliased (entry ~D, body ~D, exit ~D), vpternlogd[pool] ~D ok~%"
                               label entry-fpscr body-fpscr exit-fpscr ternlog-mem))))))))))
  (funcall run-float-blk "float block (fm+fa+fs+fma)"
           (list (isa-encode 'spu 'isa.spu::fm :rt 3 :ra 1 :rb 2)
                 (isa-encode 'spu 'isa.spu::fa :rt 4 :ra 3 :rb 1)
                 (isa-encode 'spu 'isa.spu::fs :rt 5 :ra 4 :rb 2)
                 (isa-encode 'spu 'isa.spu::fma :rt 6 :ra 5 :rb 1 :rc 2))
           1)
  (funcall run-float-blk "float block write-first (fscrwr+fm+fa)"
           (list (isa-encode 'spu 'isa.spu::fscrwr :ra 1)
                 (isa-encode 'spu 'isa.spu::fm :rt 3 :ra 1 :rb 2)
                 (isa-encode 'spu 'isa.spu::fa :rt 4 :ra 3 :rb 2))
           0))

(format t "~D emitters, ~D mismatches~%" (1- (length *tilings*)) *fails*)
