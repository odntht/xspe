;; the recompiler's emitters, unit by unit: each covered PPU instruction is
;; emitted for a sample, its bytes decoded with x86-decode, and the decoded
;; forms compared with the isel plans of its first variant (the plans'
;; forms in order, a static choice's forms those of one branch, plus only
;; moves between registers and the state, a seed's or a trap's test and the
;; interpreter's way, a host division's setup); then the guards (an instruction
;; outside its plan's assumptions is not native) and the trampolines
(in-package :rec)

(defvar *names* (let ((v (make-array isa.x86::+x86-forms+ :initial-element nil)))
                  (dolist (f (x86-form-list) v) (setf (aref v (x86f-index f)) (x86f-name f)))))
;; between the plans' forms: a GPR's load, store or constant, and a 128-bit register's (a VR, a constant from
;; the block's pool) load, store or copy before a two-address form, the recompiler's moves on each kind of host
;; (vec.lisp's *REC-VMOVE-FORMS*), named as X86-FORM-INDEX finds them
(defvar *moves* (append '(isa.x86::mov.r64.r/m64 isa.x86::mov.r/m64.r64 isa.x86::mov.r64.imm64
                          isa.x86::mov.r32.r/m32 isa.x86::mov.r/m32.r32)
                        (loop for tier in *rec-vmove-forms*
                              append (loop for k in (cdr tier)
                                           collect (x86f-name (or (x86-form-named (cdr k))
                                                                  (error "rec_enc: the move ~S is no x86 form"
                                                                         (cdr k))))))))
;; an EVEX form is written as its VEX word where its registers allow (REC-SHORT-FORM): both sides of a comparison take
;; the VEX form's name, that of the first form with its encoding, which is what the decoder finds
(defvar *words* (let ((first-of (make-hash-table :test 'eql)) (words (make-hash-table :test 'eq)))
                  (dolist (f (x86-form-list))
                    (unless (gethash (x86f-enc f) first-of) (setf (gethash (x86f-enc f) first-of) (x86f-name f))))
                  (dolist (p (isel:x86-short-words) words)
                    (setf (gethash (first p) words)
                          (gethash (x86f-enc (x86-form-named (second p))) first-of)))))

(defun word-name (name) (gethash name *words* name))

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

(defvar *tilings* (isel:auto-pair-plans-for 'isa.ppc::ppu :x86))

(defun variant-plans (name)
  "the plans of NAME's first variant, in the order they are emitted (stores last)"
  (let ((writes (third (second (find name *tilings* :key #'first)))))
    (mapcar #'cdr (append (remove :store writes :key #'caar)
                          (remove-if-not (lambda (w) (eq (caar w) :store)) writes)))))

(defun plan-forms (name)
  (mapcan (lambda (op)
            (cond ((and (consp op) (eq (car op) :cc))
                   ;; a flags pair: the producer, the consumer, a SETcc's MOVZX
                   (if (string= (subseq (isa.x86::x86-mnemonic (find-x86-form (third op))) 0 3) "set")
                       (list (second op) (third op) 'isa.x86::movzx.r32.r/m8)
                       (list (second op) (third op))))
                  ;; a carry pair: the producer, the consumer, a carry out's SETB or SETO and MOVZX
                  ((and (consp op) (eq (car op) :cf)) (list (second op) (third op)))
                  ((and (consp op) (eq (car op) :cfout))
                   (list (second op) (third op) 'isa.x86::setb.r/m8 'isa.x86::movzx.r32.r/m8))
                  ((and (consp op) (eq (car op) :ofout))
                   (list (second op) (third op) 'isa.x86::seto.r/m8 'isa.x86::movzx.r32.r/m8))
                  ;; a result in an implicit register: its form (RAX and RDX moved around it)
                  ;; in two (RDTSC's EDX:EAX): its form, then SHL and OR, which join them
                  ((and (consp op) (eq (car op) :out) (consp (third op)))
                   (list (second op) 'isa.x86::sal.r/m64.imm8 'isa.x86::or.r/m64.r64))
                  ((and (consp op) (eq (car op) :out)) (list (second op)))
                  ;; a host division (isel's :traps tiles: DIV, IDIV): its form, its dividend's high half set
                  ;; up and the fixed registers kept around it (*DIV-FORMS*)
                  ((and (consp op) (eq (car op) :div)) (list (second op)))
                  ;; one form's carry or overflow: the form, SETB or SETO, MOVZX
                  ((and (consp op) (eq (car op) :cfout1))
                   (list (second op) 'isa.x86::setb.r/m8 'isa.x86::movzx.r32.r/m8))
                  ((and (consp op) (eq (car op) :ofout1))
                   (list (second op) 'isa.x86::seto.r/m8 'isa.x86::movzx.r32.r/m8))
                  ((and (consp op) (eq (car op) :mem)) (list (second op)))
                  ;; a scalar float form on general registers: each float operand's move into an XMM
                  ;; register, the form, the result's move out
                  ((and (consp op) (eq (car op) :xmm))
                   (let ((tile (isel::x86-tile-of op)))
                     (append (loop for w in (getf tile :widths)
                                   when w collect (if (= w 64) 'isa.x86::vmovq.xmm.r64/m64 'isa.x86::vmovd.xmm.r32/m32))
                             (list (second op)
                                   (if (eql (getf tile :rwidth) 32) 'isa.x86::vmovd.r32/m32.xmm 'isa.x86::vmovq.r64/m64.xmm)))))
                  ;; a conditional effect (:when cond store): REC-COND-SKIP's TEST and JE between cond and store
                  ((eq op :when) (list 'isa.x86::test.r/m32.r32 'isa.x86::je.rel32))
                  ((consp op) (error "plan-forms: a node kind this test does not know: ~S" op))
                  (t (list op))))
          ;; a write's kind is its guest's to say (gen.lisp, PLAN-KIND)
          (let ((isel::*prove-isa* 'isa.ppc::ppu)) (variant-ops (third (second (find name *tilings* :key #'first)))))))

(defun static-plans-p (name)
  (some (lambda (p) (isel::mentions-p p '(:static))) (variant-plans name)))

;; a seeded variant's (front.lisp's seeds, VSCR[NJ]'s): its seed's TEST and jump before the plan, then a
;; JMP past the interpreter's way (REC-EMIT-FALLBACK's call and exit) after it (emit.lisp, REC-SEED-CHECK
;; and REC-SEED-JOIN)
(defvar *seed-forms* '(isa.x86::jmp.rel32 isa.x86::push.r64 isa.x86::pop.r64 isa.x86::mov.r64.imm64
                       isa.x86::mov.r32.imm32 isa.x86::call.r/m64 isa.x86::test.r/m8.r8 isa.x86::je.rel8
                       isa.x86::add.r/m32.imm32 isa.x86::mov.r/m64.r64 isa.x86::mov.r/m32.imm32 isa.x86::jmp.rel8))

(defun seeded-p (name)
  (some #'isel::seed-guard-p (second (second (find name *tilings* :key #'first)))))

;; a variant with trap conditions (isel's (:trap) write: the PowerPC's tw, twi, td, tdi, an auto pair's guest
;; being a trap guest): their TEST and JNE to the interpreter's way once computed (gen.lisp, REC-TRAP-CHECK),
;; and that way (a static choice of the TO field may fold the conditions to a constant); a host division's
;; setup around its form (gen.lisp: CQO or the high half cleared, a fixed register kept on the stack)
(defvar *trap-forms* '(isa.x86::test.r/m32.r32 isa.x86::jne.rel32))
(defvar *div-forms* '(isa.x86::cqo isa.x86::xor.r32.r/m32 isa.x86::xor.r/m32.r32 isa.x86::push.r64 isa.x86::pop.r64))

(defun trap-p (name)
  (and (find :trap (third (second (find name *tilings* :key #'first))) :key #'caar) t))

(defun div-p (name)
  (some (lambda (p) (isel::mentions-p p '(:div))) (variant-plans name)))

;; a variant that calls the machine's code (a (:call ...) write: icbi's): the host's registers kept around the call, its
;; arguments and the address, then the test for a block that has to end there (rec/ppc.lisp) and that end
(defvar *call-forms* '(isa.x86::push.r64 isa.x86::pop.r64 isa.x86::mov.r64.imm64 isa.x86::call.r/m64
                       isa.x86::test.r/m32.imm32 isa.x86::je.rel32 isa.x86::mov.r32.imm32 isa.x86::jmp.rel32))

(defun call-p (name)
  (and (find :call (third (second (find name *tilings* :key #'first))) :key #'caar) t))

(defun check-plan (name forms)
  "are FORMS the plans' forms in order, with only moves between? (with a
   static choice: some of them in order, those of the branches taken; a
   seeded variant: its seed's test and jump first, its interpreter's way
   after)"
  (let ((want (mapcar #'word-name (plan-forms name))) (got (mapcar (lambda (f) (word-name (first f))) forms)) (static (static-plans-p name)) (seeded (seeded-p name))
        (trap (trap-p name)) (div (div-p name)) (call (call-p name)))
    (when (and call (/= (count 'isa.x86::call.r/m64 got) 1)) (return-from check-plan nil))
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
                   ((and static (member g want)) (setq want (cdr (member g want))))
                   ;; the interpreter's way; with a static choice what is left is the branch not taken
                   ((and seeded (or (null want) static) (member g *seed-forms*)))
                   ((and trap (member g *trap-forms*)))
                   ;; the interpreter's way of a trap follows its test, the plan's other writes after it
                   ((and trap (member g *seed-forms*)))
                   ((and div (member g *div-forms*)))
                   ((and call (member g *call-forms*)))
                   (t (return-from check-plan nil))))
    (or static (every #'imm0-identity-i64-width want))))

(defun enc (name &rest fields)
  "a PPU instruction word; NAME read in any package"
  (apply #'isa-encode 'ppu (intern (symbol-name name) :isa.ppc) fields))

(defun sample (name &rest overrides)
  (apply #'isa-encode 'ppu name
         ;; bo 20: branch always (bc, bclr: plans need BO's bit 2, no CTR decrement); tbr 392: TB, 268 with its
         ;; halves swapped (mftb reads no other but TBU)
         (append overrides '(:rt 3 :ra 4 :rb 5 :rs 6 :si #xFFFB :ui #x1234 :spr #x100 :tbr 392 :bo 20 :bi 6 :bf 2))))

(defun hot (&rest pairs)
  "guest GPR, host register, ...: the block's aliases"
  (dotimes (g 32) (setf (aref *rec-alias* g) 255))
  (loop for (g r) on pairs by #'cddr do (setf (aref *rec-alias* g) r))
  (setq *rec-dirty* 0))

(defun emit-one (insn)
  ;; a block of its own: no constant from the one before in the pool
  (setq *rec-pos* 0 *rec-npool* 0 *rec-nfix* 0)
  (rec-begin)
  (rec-begin-insn)
  (rec-native insn t))

(defvar *largest* 0 "the most bytes an emitter wrote")

;; every covered instruction: all in the state, then with hot registers
(dolist (name (rec-covered-names))
  (dolist (aliases (list nil (list 4 11 3 12) (list 3 13 5 14 6 15)))
    (apply #'hot aliases)
    (let* ((ok (emit-one (sample name))) (forms (decoded 0 *rec-pos*))
           (good (and ok (check-plan name forms))))
      (setq *largest* (max *largest* *rec-pos*))
      (unless good (incf *fails*))
      (show (format nil "~(~A~)~@[ hot ~{r~D->~D~^ ~}~]~:[ MISMATCH~;~]" name aliases good) forms))))

;; destination = source, in aliases: the two-address copy must not clobber
(hot 3 11 4 12)
(emit-one (enc 'subf :rt 4 :ra 3 :rb 4))
(show "subf r4,r3,r4" (decoded 0 *rec-pos*))
(emit-one (enc 'add :rt 3 :ra 3 :rb 3))
(show "add r3,r3,r3" (decoded 0 *rec-pos*))
(emit-one (enc 'mullw :rt 3 :ra 4 :rb 3))
(show "mullw r3,r4,r3" (decoded 0 *rec-pos*))

;; guards: outside the plan's assumptions there is no native code
(hot)
(dolist (c (list (list "addi r3,0,5" (enc 'addi :rt 3 :ra 0 :si 5))
                 (list "addi r3,r4,5" (enc 'addi :rt 3 :ra 4 :si 5))
                 (list "add. r3,r4,r5" (enc 'add :rt 3 :ra 4 :rb 5 :rc 1))
                 (list "addo r3,r4,r5" (enc 'add :rt 3 :ra 4 :rb 5 :oe 1))
                 (list "and. r3,r4,r5" (enc 'and :ra 3 :rs 4 :rb 5 :rc 1))
                 (list "b +8" (enc 'b :li 2))
                 (list "lwz r3,0(r4)" (enc 'lwz :rt 3 :ra 4))))
  (format t "~A: native ~:[no~;yes~], ends block ~:[no~;yes~]~%"
          (first c) (emit-one (second c)) (rec-ends-block-p (second c))))

;; the trampolines: entry, an interpreter call, the end
(rec-begin)
(dotimes (g 32) (setf (aref *rec-uses* g) 0))
(rec-count 3) (rec-count 3) (rec-count 4) (rec-count 4) (rec-count 4) (rec-count 5)
(rec-choose-hot)
(format t "hot:~{ ~A~}~%" (loop for g below 32 unless (= (aref *rec-alias* g) 255)
                                 collect (format nil "r~D->~D" g (aref *rec-alias* g))))
(let ((entry (rec-emit-prologue)))
  (show "exit" (decoded 0 entry))
  (let ((p *rec-pos*))
    (show "entry" (decoded entry p))
    (rec-native (enc 'add :rt 3 :ra 4 :rb 5) t)
    (setq p *rec-pos*)
    (let ((w (enc 'subf :rt 3 :ra 4 :rb 5)))
      (rec-emit-fallback #x10004 1 w (rec-step-address w)))
    (show "fallback" (decoded p *rec-pos*))
    (setq *largest* (max *largest* (- *rec-pos* p)))
    (setq p *rec-pos*)
    (rec-emit-end #x10008 2 nil)
    (show "end" (decoded p *rec-pos*))))

;; a seed's test (emit.lisp, REC-SEED-CHECK): FPSCR[RN] = 0 leaves for the interpreter where the field is
;; not zero, VSCR[NJ] = 1 where it is
(dolist (c (list (list "seed FPSCR[RN] = 0" (slot-offset isa.ppc::ppu isa.ppc::fpscr) 3 0)
                 (list "seed VSCR[NJ] = 1" (slot-offset isa.ppc::ppu isa.ppc::vscr) #x10000 1)))
  (setq *rec-pos* 0)
  (rec-begin)
  (rec-seed-check (second c) (third c) (fourth c))
  (show (first c) (decoded 0 *rec-pos*)))

(format t "~D emitters, ~D mismatches~%" (length (rec-covered-names)) *fails*)
;; a translator ends a block before an instruction that might not fit, sized by this bound
(format t "the largest instruction's code: ~D bytes, ~:[OVER~;under~] the bound of ~D~%"
        *largest* (<= *largest* +rec-insn-max-bytes+) +rec-insn-max-bytes+)
