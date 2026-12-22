;; isel reading the normalized vocabulary (docs/norm.md, "How isel ... read
;; the forms"): the test ISA of tests/core/nisa.lisp, each instruction as
;; CANON gives it with its ISA in scope (INSN-CANON), and what it writes and
;; when it traps (SYMEXEC-TRAPS) with its register fields 1, 2, 3

(in-package :isel)

(defun tidy (x)
  "X with uninterned symbols named G1 G2 ... in order"
  (let ((seen nil))
    (labels ((walk (y)
               (cond ((and (symbolp y) y (null (symbol-package y)))
                      (or (cdr (assoc y seen))
                          (let ((g (make-symbol (format nil "G~D" (1+ (length seen))))))
                            (push (cons y g) seen) g)))
                     ((consp y) (cons (walk (car y)) (walk (cdr y))))
                     (t y))))
      (walk x))))

(dolist (name '(li add addz rvi mvi mac sxx adds incz scr rcr addo teq chka bnz bnzl jal sync
                undv mch ldw stw ldbe which))
  (let* ((insn (find-insn 'core::nrm (intern (symbol-name name) :core)))
         (body (insn-canon insn))
         (*assume* (loop for f in (insn-fields insn)
                         for v = (cdr (assoc (symbol-name (first f)) '(("RD" . 1) ("RA" . 2) ("RB" . 3))
                                             :test #'string=))
                         when v collect (cons (first f) v))))
    (format t "~(~A~): ~S~%" name (tidy body))
    (multiple-value-bind (writes traps) (symexec-traps body)
      (format t "  writes ~S~%" (tidy (reverse writes)))
      (when traps (format t "  traps ~S~%" (tidy traps))))))

;; The guest front (guest.lisp): the fields used as GPR numbers (rvi's ra
;; numbers a vi register, sxw's rd a wide one: not GPR fields) and the values
;; assumed for them, by the field's name among the ISA's (ra 1, rb 2, rd 3)
(dolist (name '(li add rvi sxw stw teq))
  (let ((insn (find-insn 'core::nrm (intern (symbol-name name) :core))))
    (format t "guest ~(~A~): registers ~(~S~), assumed ~(~S~)~%"
            name (guest-register-fields insn) (guest-assumptions insn))))

;; A field is its register's declared bits, and the field writes of one
;; register fold into one write of it (adds writes c z n v of flags)
(format t "guest flags.c at ~S, flags.crf[rb] at ~S~%"
        (multiple-value-list (field-position 'core::nrm '(:flag core::flags core::c)))
        (multiple-value-list (field-position 'core::nrm '(:flag core::flags core::crf core::rb))))
(let* ((insn (find-insn 'core::nrm 'core::adds)) (*assume* (guest-assumptions insn)))
  (format t "guest adds merged: ~S~%" (reverse (merge-field-writes 'core::nrm (symexec (insn-canon insn))))))

;; The test ISA as a host (host.lisp): its instructions that write one GPR
;; or memory and nothing else are tiles, register fields :i64 operands,
;; other fields immediates, bodies in the normal form of its 32-bit GPRs
(let ((*print-pretty* nil))
  (dolist (tl (insn-tiles 'core::nrm))
    (when (member (getf tl :op) '(core::add core::addi core::ldw core::stw core::teq))
      (format t "host ~(~A~): ~S ~S ~S traps ~S~%" (getf tl :op) (getf tl :params) (getf tl :okinds)
              (getf tl :body) (getf tl :traps)))))

;; A test on fields (static) whose one branch raises is left out, and the
;; test becomes a guard; under earlier static tests the guard says that the
;; way there was not taken: (= k 2) alone would leave out k = 1
(let ((*static-test-p* (lambda (x) (and (consp x) (eq (second x) 'k)))))
  (dolist (body '(((if (= k 3) (core::raise :trap) (setf (:reg 1) 5)))
                  ((cond ((= k 1) (setf (:reg 1) 10)) ((= k 2) (setf (:reg 1) 20)) (t (core::raise :trap))))))
    (let ((*static-guards* nil))
      (let ((w (symexec body)))
        (format t "static: writes ~S guards ~S~%" (reverse w) (reverse *static-guards*))))))

;; A raise under a test that reads nothing and is false (a qualifier the
;; encoding lacks: the EV6's plain CVTQL, (when (= 0 1) ...) under a test of
;; its operand) is no trap: no condition, and not the unknown a raise in one
;; branch of a data test would make; a live one beside it is kept
(dolist (body '(((when (/= (:reg 1) 0) (setf (:reg 2) 1) (when (= 0 1) (core::raise :overflow))) (setf (:reg 3) 4))
                ((if (= 0 1) (core::raise :trap) (setf (:reg 1) 5)))
                ((if (= 1 1) (core::raise :trap) (setf (:reg 1) 5)))
                ((when (= 0 1) (core::raise :trap)) (when (= (:reg 1) 0) (core::raise :trap)) (setf (:reg 2) 6))))
  (multiple-value-bind (w traps) (symexec-traps body)
    (format t "dead raise: writes ~S traps ~S~%" (reverse w) traps)))

;; A local variable named as a flag field (core::c here, a 6502 body's V) is
;; not read in the place (:flag F f): the flag written and the flag read stay c
(let ((*print-pretty* nil))
  (format t "flag name vs variable: ~S~%"
          (reverse (symexec '((let ((core::c 7))
                                (setf (:flag core::flags core::c) (logand core::c (:flag core::flags core::c)))))))))

;; The prover reads the normalized places (prove.lisp) from the test ISA's
;; declarations: a field is its register's bits, a file's registers are one
;; register when their numbers are equal, vi0 reads 0
(let ((*prove-isa* 'core::nrm) (*print-pretty* nil))
  (flet ((show (what r) (format t "~A: ~(~A~)~%" what (car r))))
    (show "flags.c is bit 0 of flags"
          (prove-same '(:flag core::flags core::c) '(ldb (byte 1 0) (:rf core::flags))))
    (show "flags.crf[i] is bits 28 - 4i of flags"
          (prove-same '(:flag core::flags core::crf (wrap 1 (:reg core::rb)))
                      '(ldb (byte 4 (- 28 (* 4 (wrap 1 (:reg core::rb))))) (:rf core::flags))))
    (show "flags.c is bit 1 of flags (false)"
          (prove-same '(:flag core::flags core::c) '(ldb (byte 1 1) (:rf core::flags))))
    (show "vi0 reads 0" (prove-same '(:rf core::vi 0) 0))
    (show "vi1 reads 0 (false)" (prove-same '(:rf core::vi 1) 0))
    (show "wide[a] = wide[b] when a = b"
          (prove-same '(:rf core::wide a) '(:rf core::wide b) :fields '((a . 2) (b . 2)) :assume '(= a b)))
    (show "wide[a] = vi[a] (false)"
          (prove-same '(:rf core::wide a) '(:rf core::vi a) :fields '((a . 2))))
    (show "a 16-bit vi register is below 2^16"
          (prove-same '(b2i (< (:rf core::vi a) 65536)) 1 :fields '((a . 2))))
    ;; CASE's test is EQL (AArch32's T32ExpandImm); unsupported before the fix
    (show "eql of integers is ="
          (prove-same '(if (eql (:rf core::vi a) '3) 1 0) '(b2i (= (:rf core::vi a) 3)) :fields '((a . 2))))
    (show "eql of integers is = (false)"
          (prove-same '(if (eql (:rf core::vi a) '3) 1 0) '(b2i (= (:rf core::vi a) 2)) :fields '((a . 2)))))
  (format t "no ISA in scope: ~(~A~)~%"
          (car (let ((*prove-isa* nil)) (prove-same '(:rf core::acc) '(:rf core::acc))))))

;; The sampling verifier (verify.lisp) reads the guest's state through the
;; declarations: a read of the pc (DEFCONTROL's :pc place) in an address is
;; the sample's pc, the variable PC, as for AArch32's literal loads; before
;; the fix it stayed (nrm-pc cpu), and the sample stopped on "unbound
;; variable: CPU"
(let ((*print-pretty* nil))
  (format t "verify pc read: ~S~%"
          (state-reads '(wrap 16 (+ (core::nrm-pc core::cpu) (:reg core::ra))) 'core::nrm)))

;; The cover's static split (tile.lisp, STATIC-SPLIT): under (= b 1) false,
;; a bit b is 0, but a wider b (k of 3 bits, a shift type of 0 to 4) is any
;; value but 1, so the test (= k 2) stays; before the fix k became 0 there,
;; and the split lost the choices of k 2 and more (AArch32's ASR and ROR of
;; mov-r-a1)
(let ((*print-pretty* nil) (*static-p* #'static-p) (*field-widths* '((k . 3) (b . 1))))
  (format t "split wide: ~S~%"
          (static-split '(if (= k 1) (:reg core::ra) (if (= k 2) (:reg core::rb) (+ k (:reg core::rd))))))
  (format t "split bit: ~S~%"
          (static-split '(if (= b 1) (:reg core::ra) (+ b (:reg core::rd)))))
  ;; a BIT-AT is a bit too (CONST-RANGE 0 to 1), as bc's BO bits
  (format t "split bit-at: ~S~%"
          (static-split '(if (= (bit-at k 1) 1) (:reg core::ra) (+ (bit-at k 1) (:reg core::rd))))))

;; A LOP3 table (core's lut3, the Switch 2 plan's H7): a table that a variant
;; assumes, or a constant, gives the plain logic operation; a table that is
;; not known stays a lut3
(let ((*print-pretty* nil))
  (dolist (k '(#xc0 #xfc #x96 #xf0 #x0f #xe8))
    (let ((*assume* (list (cons 'lut k))))
      (format t "lut3 table ~2,'0X: ~S~%" k (cdr (first (symexec '((setq v (lut3 32 lut a b c)))))))))
  (format t "lut3 table not known: ~S~%" (cdr (first (symexec '((setq v (lut3 32 lut a b c))))))))

;; Data-guarded raises (#900): an unconditional raise in one branch of a data
;; test (CVTQL/V's (when (= 1 1) ...)) leaves the other branch under that test,
;; and a conditional raise inside a data branch keeps its trap condition
;; guarded by the branch test instead of turning to :unknown
(let ((*print-pretty* nil))
  (dolist (body '(((setf (:reg 3) 4) (when (/= (:reg 1) 0) (setf (:reg 2) 1) (when (= 1 1) (core::raise :overflow))))
                  ((if (/= (:reg 1) 0) (setf (:reg 2) 1) (core::raise :trap)))
                  ((if (/= (:reg 1) 0) (progn (setf (:reg 2) 1) (when (= (:reg 3) 0) (core::raise :trap))) (setf (:reg 2) 2)))
                  ((when (= (:reg 4) 0) (core::raise :trap))
                   (when (/= (:reg 1) 0) (when (= (:reg 3) 0) (core::raise :overflow)))
                   (setf (:reg 2) 7))))
    (multiple-value-bind (w traps) (symexec-traps body)
      (format t "data raise: writes ~S traps ~S~%" (reverse w) traps))))

;; Multi-store preservation (#646): guest-effects preserves all stores in
;; execution order rather than dropping earlier stores on the shared (:effect
;; mem-write) key
(in-package :core)
(definsn nrm st2 "1100 ... ra:3 rb:3 111"
  (set-mem 32 (reg gpr ra) (reg gpr rb))
  (set-mem 32 (wrap 16 (+ (reg gpr ra) 4)) (wrap 32 (+ (reg gpr rb) 1))))
(in-package :isel)
(let* ((*print-pretty* nil)
       (insn (find-insn 'core::nrm 'core::st2))
       (effects (guest-effects 'core::nrm insn (guest-assumptions insn))))
  (format t "multi-store: ~S~%" effects))

;; SIMP computes no integer past ctil's 1023 bits (+SIMP-FOLD-BITS+): an overflow there ends the
;; run. A shift, an all-ones or a product past it stays as it is; one within it is its value
(let ((*print-pretty* nil))
  (dolist (x '((ash 1 100) (ash 1 1500) (ones 64 8) (ones 1500) (* 3 5) (+ 1 2 3)))
    (format t "simp ~S: ~S~%" x (simp x))))
;; the bound's edges: (ones 1023) is its value; a product of -1 and -2^1023, a shift by a count
;; outside ctil's int32 and a sext compare or mask past ctil's widths stay as they are
(let ((*print-pretty* nil))
  (dolist (x (list '(ones 1023) (list '* -1 (ash -1 1023)) '(ash 5 -3000000000) '(ash 0 -3000000000)
                   '(= (sext 600 r) 5) (list 'logand 'r (lognot (ash -1 1023)))))
    (format t "simp ~S: ~S~%" x (simp x))))
;; a sum of n operands is at most the longest plus integer-length (n - 1) bits (fnprove.lisp's
;; FN-FOLD-PAST, #2157): three of -2^1021 fold
(let ((*print-pretty* nil) (x (list '+ (ash -1 1021) (ash -1 1021) (ash -1 1021))))
  (format t "simp sum of three -2^1021: ~S bits~%" (integer-length (simp x))))
;; A lane that sets a sticky bit where its test holds (A64's FPSR.QC; match.lisp, LANE-STICKY-SPLIT): its
;; value without the write, a lane of 0 or 1 where it writes, and the one write. A write of a value that
;; depends on the lane, two writes of different values, and a value that reads the place, are not split
(let ((*print-pretty* nil)
      (qc '(let ((f 1)) (setf (bit-at (:slot fpsr) 27) f))))
  (dolist (b (list `(let ((s (+ (lane-le 8 (:rf vreg n) e) (lane-le 8 (:rf vreg m) e))))
                      (progn (when (= (satu-p 8 s) 1) ,qc) (satu 8 s)))
                   `(wrap 16 (let ((s (* 2 (lane-le 16 (:rf vreg n) e))))
                               (let ((u (+ (lane-le 16 (:rf vreg d) e) (progn (when (= (sats-p 16 s) 1) ,qc) (sats 16 s)))))
                                 (progn (when (= (sats-p 16 u) 1) ,qc) (sats 16 u)))))
                   `(let ((s (lane-le 8 (:rf vreg n) e))) (progn (when (= (satu-p 4 s) 1) (setf (bit-at (:slot fpsr) e) 1)) s))
                   `(let ((s (lane-le 8 (:rf vreg n) e)))
                      (progn (when (= (satu-p 4 s) 1) ,qc) (when (= s 0) (setf (bit-at (:slot fpsr) 27) 0)) s))
                   `(let ((s (lane-le 8 (:rf vreg n) e))) (progn (when (= (satu-p 4 s) 1) ,qc) (+ s (:slot fpsr))))))
    (format t "sticky split ~S~%  -> ~S~%" b (multiple-value-list (lane-sticky-split b 'e)))))
;; *CANON-EXPAND-CALLS* reads a call as the function's body: a DEFSEMANTICS' without its first argument, the machine,
;; a DEFUN-IN-PLACE's with all of them (the first one lost would be a wrong value and no error)
(in-package :core)
(defsemantics nrm nrm-less ((a (unsigned-byte 32)) (b (unsigned-byte 32))) "A - B" (- a b))
(defun-in-place plain-less (a b) "A - B" (declare (type (unsigned-byte 32) a b)) (- a b))
(in-package :isel)
(let ((*print-pretty* nil))
  (dolist (on '(nil t))
    (let ((*canon-expand-calls* on))
      (format t "calls ~:[kept~;read in place~]: ~S ~S~%" on (canon '(core::nrm-less cpu p q)) (canon '(core::plain-less p q))))))
;; the GS's four layouts so read, against the functions: 500 places each
(let ((seed 1))
  (flet ((bits (n) (setq seed (logand (+ (* seed 1103515245) 12345) #x7FFFFFFF)) (logand (ash seed -8) (1- (ash 1 n)))))
    (loop for (name . widths) in '((core:texfmt-gs-addr32 14 6 11 11 1) (core:texfmt-gs-addr16 14 6 11 11 1 1)
                                   (core:texfmt-gs-addr8 14 6 11 11) (core:texfmt-gs-addr4 14 6 11 11))
          do (let* ((ps (subseq '(p0 p1 p2 p3 p4 p5) 0 (length widths))) (body (let ((*canon-expand-calls* t)) (canon (cons name ps))))
                    (f (eval (list 'lambda ps body))) (wrong 0))
               (dotimes (k 500)
                 (let ((args (mapcar #'bits widths))) (unless (= (apply f args) (apply name args)) (incf wrong))))
               (format t "~(~A~) read in place: ~D of 500 places wrong~@[, still a call~]~%" name wrong (eq (car body) name))))))
