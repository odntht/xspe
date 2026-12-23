;;;; emitspu.lisp - writing a program of the Cell's SPU: the host layer of the recompiler on a machine that runs
;;;; code from its own memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program is made as a list of instructions and ends as words, the local store address they belong at, and an
;;;; entry; how they get there and how a run starts is not this file's.
;;;;
;;;; No instruction is named here:
;;;;   - a value (SPU-LET) is COVERed on the host :spu-vec (src/isel/cellvec.lisp) and the plan proved;
;;;;   - a load, a store, a branch (SPU-DO) is the cheapest instruction whose DEFINSN has that effect
;;;;     (SPU-INSN-EFFECT, from GUEST-WRITES);
;;;;   - an access of a guest's memory (SPU-WINDOW-LOAD, SPU-WINDOW-STORE) is made of those: aligned, one quadword
;;;;     turned or merged, proved to be the guest's access byte after byte; else out of line, two quadwords;
;;;;   - the words are the encodings' (ISA-ENCODE); a number that its field does not hold, a register past the last, a
;;;;     label that is none and a value that no instruction gives are refused by name (SPU-REFUSE).
;;;;
;;;; Still by hand, and the fact that would remove it:
;;;;   - the order of a program's instructions: the two pipes and in-order issue as facts of the cost model
;;;;     (src/isa/spu/cost.lisp), then core's list scheduler (portcost.lisp);
;;;;   - no branch is hinted: what a hint names (the branch, its target) and what it saves, facts beside HBR;
;;;;   - a register's number, in the order of first use: one file for scalars and vectors as a fact of the host's
;;;;     layer (regmap.lisp).

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  ;;; ---- instructions by their effect ------------------------------------------------------------------

  (defun spu-word-field (x)
    "is X the word in the preferred slot of a register field: -> the field"
    (and (consp x) (eq (car x) 'lane-le) (eql (second x) 32) (eql (fourth x) 3)
         (consp (third x)) (eq (car (third x)) :reg) (second (third x))))

  (defun spu-address-term (x)
    "the field of X, a term of an address: a register's preferred word -> the field; a signed immediate times 2^k
     -> (field . k); else nil"
    (or (spu-word-field x)
        (and (consp x) (eq (car x) 'ash) (consp (second x)) (eq (car (second x)) 'sext) (integerp (third x))
             (cons (third (second x)) (third x)))))

  (defun spu-sum-fields (address)
    "the two terms (SPU-ADDRESS-TERM) that ADDRESS adds, nil for any other address"
    (let ((sums nil))
      (labels ((walk (x)
                 (when (consp x)
                   (if (and (eq (car x) '+) (= (length x) 3) (spu-address-term (second x)) (spu-address-term (third x)))
                       (push (list (spu-address-term (second x)) (spu-address-term (third x))) sums)
                       (mapc #'walk (remove-if-not #'consp (cdr x)))))))
        (walk address))
      (and (= (length sums) 1) (first sums))))

  (defun spu-subform (form tree)
    "the first subtree of TREE whose operator is FORM"
    (and (consp tree)
         (if (eq (car tree) form) tree
             (some (lambda (x) (spu-subform form x)) (remove-if-not #'consp (cdr tree))))))

  (defun spu-npc-write (writes)
    "what WRITES put into the next instruction's address, nil when they leave it"
    (cdr (find-if (lambda (w) (equal (car w) '(:place (isa.spu::spu-npc cpu)))) writes)))

  (defun spu-access-effect (indexed at value terms)
    "the effect of a load or store of 16 bytes at TERMS: INDEXED for two registers, AT for one and a count of 16"
    (destructuring-bind (a b) terms
      (cond ((and (symbolp a) (symbolp b)) (list indexed value a b))
            ((and (symbolp a) (consp b) (eql (cdr b) 4)) (list at value a (car b))))))

  (defun spu-insn-effect (insn)
    "INSN's effect as one of (:load value a b) and (:store value a b), 16 bytes at the sum of two registers;
     (:load-at value a quads) and (:store-at value a quads), at a register and an immediate count of 16 bytes;
     (:branch-if-nonzero test target), (:branch target), (:jump target), the last to a register's address: with
     their fields; nil when it is none of them"
    (let* ((writes (guest-writes insn (guest-assumptions insn)))
           (store (cdr (assoc '(:effect smem-write) writes :test #'equal)))
           (npc (spu-npc-write writes)))
      (cond (store
             (let ((ab (spu-sum-fields (third store))) (v (spu-subform :reg (fourth store))))
               (and ab v (eql (second store) 128) (spu-access-effect :store :store-at (second v) ab))))
            (npc
             (cond ((and (eq (car npc) 'if) (eq (car (second npc)) '/=) (eql (third (second npc)) 0)
                         (spu-word-field (second (second npc))) (spu-subform 'sext (third npc)))
                    (list :branch-if-nonzero (spu-word-field (second (second npc))) (third (spu-subform 'sext (third npc)))))
                   ((and (not (eq (car npc) 'if)) (spu-subform 'lane-le npc))
                    (list :jump (spu-word-field (spu-subform 'lane-le npc))))
                   ((and (not (eq (car npc) 'if)) (= (length writes) 2) (spu-subform 'isa.spu::spu-pc npc))
                    (list :branch (third (spu-subform 'sext npc))))))
            ((and (= (length writes) 1) (eq (car (car (first writes))) :reg))
             (let* ((read (spu-subform 'smem-read (cdr (first writes)))) (ab (and read (spu-sum-fields (third read)))))
               (and ab (eql (second read) 128)
                    (spu-access-effect :load :load-at (second (car (first writes))) ab)))))))

  (defvar *spu-effects* nil "((effect insn field ...) ...): each effect of SPU-INSN-EFFECT, the cheapest instruction with it and its fields")

  (defun spu-effect-insn (effect)
    "-> the cheapest instruction with EFFECT, and its fields"
    (unless *spu-effects*
      (let ((costs nil))
        (dolist (insn (isa-insn-list 'isa.spu::spu))
          (let ((e (spu-insn-effect insn)))
            (when e
              (let ((cost (isa.spu:spu-insn-cost-units insn)) (old (assoc (car e) costs)))
                (when (or (null old) (< cost (cdr old)))
                  (setq costs (acons (car e) cost costs) *spu-effects* (acons (car e) (cons (insn-name insn) (cdr e)) *spu-effects*)))))))))
    (let ((e (cdr (assoc effect *spu-effects*))))
      (unless e (error "no SPU instruction does ~S" effect))
      (values (car e) (cdr e))))

  (defvar *spu-may-refuse* nil "T: what cannot be written is thrown to SPU-REFUSED, as text; else it is an error")

  (defun spu-refuse (&rest format)
    (let ((why (let ((*print-pretty* nil)) (apply #'format nil format))))
      (if *spu-may-refuse* (throw 'spu-refused why) (error "~A" why))))

  (defmacro spu-refused (&body body)
    "why BODY cannot be written, as text, or nil: it was"
    `(catch 'spu-refused (let ((*spu-may-refuse* t)) ,@body nil)))

  (defun spu-signed-fields (insn)
    "the fields of INSN that its body reads as signed numbers"
    (let ((out nil))
      (labels ((walk (x) (when (consp x)
                           (when (and (eq (car x) 'sext) (= (length x) 3) (assoc (third x) (insn-fields insn))) (pushnew (third x) out))
                           (walk (car x)) (walk (cdr x)))))
        (walk (guest-writes insn (guest-assumptions insn))))
      out))

  (defvar *spu-signed* (make-hash-table :test 'eq) "an instruction's name -> (t . SPU-SIGNED-FIELDS)")

  (defun spu-signed-p (name field)
    (member field (cdr (or (gethash name *spu-signed*)
                           (setf (gethash name *spu-signed*) (cons t (spu-signed-fields (find-insn 'isa.spu::spu name))))))))

  (defun spu-field-bits (name field v)
    "the bits of FIELD of the instruction NAME for the number V, which is refused when the field does not hold it"
    (let* ((width (third (assoc field (insn-fields (find-insn 'isa.spu::spu name))))) (signed (spu-signed-p name field))
           (least (if signed (- (ash 1 (1- width))) 0)) (most (1- (ash 1 (if signed (1- width) width)))))
      (unless (<= least v most) (spu-refuse "~A of ~A holds ~D to ~D, not ~D" field name least most v))
      (ldb (byte width 0) v)))

  ;;; ---- a program: (label) and (insn (field . value) ...), a value a register's name or an integer --------

  (defvar *spu-code* nil "the program, last instruction first")
  (defvar *spu-registers* nil "((name . number) ...)")

  (defun spu-register (name)
    (or (cdr (assoc name *spu-registers* :test #'equal))
        (let ((n (1+ (spu-program-top))) (most (1- (core::rf-count (core::regs-file 'isa.spu::spu 'isa.spu::gpr)))))
          (when (> n most) (spu-refuse "~S wants register ~D: the SPU's last is ~D" name n most))
          (push (cons name n) *spu-registers*)
          n)))

  (defun spu-program-top ()
    "the highest register the program names"
    (reduce #'max (mapcar #'cdr *spu-registers*)))

  (defun spu-do (effect &rest operands)
    "append the instruction with EFFECT, its fields OPERANDS"
    (multiple-value-bind (name fields) (spu-effect-insn effect)
      (push (cons name (mapcar #'cons fields operands)) *spu-code*)))

  (defun spu-constant (v)
    "the register that holds the 128 bits V for the whole run (SPU-PROGRAM-CONSTANTS)"
    (list :constant (ldb (byte 128 0) v)))

  (defun spu-program-constants ()
    "((register . 128 bits) ...): what the program finds in registers when it is entered"
    (loop for (name . n) in *spu-registers* when (and (consp name) (eq (car name) :constant)) collect (cons n (second name))))

  (defvar *spu-move* nil "SPU-MOVE-PLAN's")

  (defun spu-move-plan ()
    "one instruction of two registers that gives the first when both are one, as a plan of (:reg from), the one done
     soonest: found on samples, then proved"
    (or *spu-move*
        (let ((tiles (remove-if-not (lambda (tile)
                                      (and (equal (getf tile :okinds) '(:v128 :v128))
                                           (every (lambda (v) (eql (eval `(let ,(mapcar (lambda (p) (list p v)) (getf tile :params)) ,(getf tile :body))) v))
                                                  '(#x0123456789ABCDEFFEDCBA9876543210 #xF0E1D2C3B4A5968778695A4B3C2D1E0F))))
                                    (spu-vec-tiles))))
          (unless tiles (error "no SPU instruction copies a register"))
          (let ((op (getf (first (sort (copy-list tiles) #'< :key (lambda (x) (core::cost-lat (isa.spu:spu-insn-cost (getf x :op)))))) :op)))
            (setq *spu-move* (spu-prove '(:reg from) `(:op ,op :v128 (:v128 :v128) (:leaf (:reg from)) (:leaf (:reg from)))))))))

  (defun spu-move (to from)
    "TO: the register FROM"
    (spu-emit-plan (subst from 'from (spu-move-plan)) to))

  (defun spu-plan-operand (leaf okind)
    "the operand LEAF of a plan, of kind OKIND: an immediate's bits, or a register's name"
    (cond ((and (consp okind) (eq (car okind) :imm)) (ldb (byte (second okind) 0) (eval leaf)))
          ((integerp leaf) (spu-constant leaf))
          ((eq (car leaf) :reg) (second leaf))
          ((and (eq (car leaf) 'vsplat) (integerp (third leaf)))
           (spu-constant (loop for k below 128 by (second leaf) sum (ash (ldb (byte (second leaf) 0) (third leaf)) k))))
          (t (spu-refuse "no SPU operand for ~S" leaf))))

  (defun spu-emit-plan (plan to)
    "append PLAN's instructions, its value in the register TO -> TO"
    (destructuring-bind (op name kind okinds &rest args) plan
      (declare (ignore kind))
      (assert (eq op :op))
      (let* ((insn (or (find name (isa-insn-list 'isa.spu::spu) :key #'insn-name :test #'string=) (spu-refuse "~S is no SPU instruction" name)))
             (tile (or (find (insn-name insn) (spu-vec-tiles) :key (lambda (x) (getf x :op))) (spu-refuse "~S is no SPU tile" name)))
             (out (second (car (find :reg (guest-writes insn (guest-assumptions insn)) :key #'caar))))
             (vals (loop for a in args for okind in okinds for k from 0
                         collect (if (eq (car a) :leaf)
                                     (spu-plan-operand (second a) okind)
                                     (spu-emit-plan a (list to k))))))
        (let ((params (loop for p in (getf tile :params) for v in vals
                            ;; a signed field's bits as the number they are
                            collect (cons p (if (and (integerp v) (spu-signed-p (insn-name insn) p))
                                                (sext (third (assoc p (insn-fields insn))) v)
                                                v)))))
          ;; an instruction that reads the register it writes (IOHL, MPYHHA): the operand goes there first; not into TO
          ;; when another operand is still to be read from it
          (let* ((tied (assoc out params)) (others (remove tied params))
                 (at (if (and tied (not (equal (cdr tied) to)) (member to others :key #'cdr :test #'equal)) (list to 'tied) to)))
            (when (and tied (not (equal (cdr tied) at))) (spu-move at (cdr tied)))
            (push (list* (insn-name insn) (cons out at) others) *spu-code*)
            (unless (equal at to) (spu-move to at))))
        to)))

  (defun spu-registers-in (expr)
    "the names of EXPR's leaves (:reg name)"
    (let ((out nil))
      (labels ((walk (x) (when (consp x) (if (eq (car x) :reg) (pushnew (second x) out :test #'equal) (mapc #'walk (cdr x))))))
        (walk expr))
      (nreverse out)))

  (defmacro spu-with-prover ((host names) &body body)
    "BODY with HOST the SPU's tiles and each of NAMES a register of 128 bits, for a cover or a proof"
    `(let ((,host (isel::isel-host :spu-vec)))
       (isel::with-isel-host (,host)
         (let ((isel::*prove-isa* 'isa.spu::spu)
               (isel::*field-widths* (mapcar (lambda (n) (cons n 7)) ,names))
               (isel::*uwidth-leaf* (lambda (x) (and (consp x) (member (car x) '(:reg :rf :slot)) 128))))
           ,@body))))

  (defun spu-prove (expr plan &optional assume)
    "an error unless PLAN's 128 bits are EXPR's, where ASSUME holds -> PLAN"
    (let ((p (spu-with-prover (host (spu-registers-in expr))
               (prove-same expr (isel::host-plan-expr plan host) :reg-width 128 :assume assume))))
      (unless (eq (car p) :proved) (spu-refuse "~S is not proved ~S: ~S" plan expr p))
      plan))

  (defvar *spu-plans* (make-hash-table :test 'equal) "an expression, its registers by number -> its plan, proved")

  (defun spu-plan (expr)
    "the cheapest plan of EXPR, 128 bits over (:reg name), proved; each asked for once, whatever its registers' names"
    (let* ((names (spu-registers-in expr))
           (to (loop for n in names for k from 0 collect (cons (list :reg n) (list :reg (nth k '(ra1 rb1 rc1 rd1))))))
           (key (sublis to expr :test #'equal)))
      (sublis (mapcar (lambda (p) (cons (cdr p) (car p))) to)
              (or (gethash key *spu-plans*)
                  (setf (gethash key *spu-plans*)
                        (spu-prove key (or (spu-with-prover (host (spu-registers-in key))
                                             (declare (ignorable host))
                                             (nth-value 1 (isel::cover (isel::simp key) :v128 isel::*field-widths* (make-hash-table :test 'equal))))
                                           (spu-refuse "no SPU instructions for ~S" key)))))
              :test #'equal)))

  (defun spu-let (to expr)
    "append the cheapest instructions that leave EXPR, 128 bits over (:reg name), in the register TO"
    (spu-emit-plan (spu-plan expr) to))

  (defun spu-program-words (origin)
    "-> *SPU-CODE*'s words at local store address ORIGIN"
    (let ((labels nil) (here origin) (code (reverse *spu-code*)))
      (dolist (i code) (if (cdr i) (incf here 4) (push (cons (car i) here) labels)))
      (setq here origin)
      (loop for i in code
            when (cdr i)
              collect (prog1 (apply #'isa-encode 'isa.spu::spu (car i)
                                    (loop for (field . v) in (cdr i)
                                          append (list (intern (symbol-name field) :keyword)
                                                       (spu-field-bits (car i) field
                                                                       (cond ((integerp v) v)
                                                                             ;; a label: words from this instruction
                                                                             ((assoc v labels :test #'equal) (ash (- (cdr (assoc v labels :test #'equal)) here) -2))
                                                                             ((spu-signed-p (car i) field) (spu-refuse "~A goes to ~S, which is no label of the program" (car i) v))
                                                                             (t (spu-register v)))))))
                        (incf here 4)))))

  ;;; ---- a guest's memory of 4 KiB at local store address 0, big-endian, wrapping at its end ----------------
  ;;;
  ;;; The local store is read and written 16 aligned bytes at a time. An access of 1, 2, 4, 8 or 16 bytes at an
  ;;; address that is a multiple of its size lies in one such quadword; any other one may lie in two, and goes out
  ;;; of line. A value of 4 bytes or fewer is the preferred word, one of 8 the first doubleword, one of 16 the
  ;;; register.

  (defconstant +spu-window-mask+ #xFFF)

  (defun spu-word (name) `(lane-le 32 (:reg ,name) 3))

  (defun spu-aligned (bytes)
    "the test that the address (:reg a) is a multiple of BYTES"
    `(= (logand ,(spu-word 'a) ,(1- bytes)) 0))

  (defun spu-guest-load (bytes signed)
    "what the guest's load of BYTES at the address (:reg a) gives, byte after byte, in its place in a register, where
     they all lie in the quadword (:reg q)"
    (let ((v `(logior ,@(loop for i below bytes
                              collect `(ash (lane-le 8 (:reg q) (- 15 (bit-field (+ ,(spu-word 'a) ,i) 0 4))) ,(* 8 (- bytes 1 i)))))))
      (cond ((>= bytes 8) v)
            (signed `(wrap 32 (sext ,(* 8 bytes) ,v)))
            (t v))))

  (defun spu-guest-store (bytes)
    "the quadword (:reg q) after the guest's store of BYTES of (:reg v) at the address (:reg a), byte after byte"
    (let ((low (if (<= bytes 4) 96 (- 128 (* 8 bytes)))))
      `(logior ,@(loop for p below 16
                       collect (let ((x `(lane-le 8 (:reg q) ,(- 15 p))))
                                 (dotimes (i bytes) (setq x `(if (= (bit-field (+ ,(spu-word 'a) ,i) 0 4) ,p)
                                                                 (bit-field (:reg v) ,(+ low (* 8 (- bytes 1 i))) 8) ,x)))
                                 `(ash ,x ,(* 8 (- 15 p))))))))

  (defun spu-load-steps (bytes signed)
    "((register expression) ...), the last the value: the bytes at an aligned address (:reg a) of the quadword
     (:reg q) turned to the front, then down to the end of the word with its sign or with zeros"
    (let ((front `(rotl 128 (:reg q) (* 8 (bit-field ,(spu-word 'a) 0 4)))) (down (- (* 8 bytes) 32)))
      (cond ((= bytes 16) nil)
            ((>= bytes 4) (list (list 'value front)))
            (t (list (list 'front front)
                     (list 'value (if signed
                                      `(vmap 32 (lambda (x) (wrap 32 (ash (sext 32 x) ,down))) (:reg front))
                                      `(vmap 32 (lambda (x) (ash x ,down)) (:reg front)))))))))

  (defun spu-check-load (bytes signed)
    "an error unless SPU-LOAD-STEPS gives the guest's load at every aligned address"
    (let ((steps (spu-load-steps bytes signed)))
      (when steps
        (let* ((x (second (first steps))) (x (if (rest steps) (subst x '(:reg front) (second (second steps)) :test #'equal) x))
               (low (if (<= bytes 4) 96 (- 128 (* 8 bytes)))) (n (if (<= bytes 4) 32 (* 8 bytes)))
               (p (spu-with-prover (host '(q a))
                    (declare (ignorable host))
                    (prove-same (spu-guest-load bytes signed) `(bit-field ,x ,low ,n) :reg-width 128 :assume (spu-aligned bytes)))))
          (unless (eq (car p) :proved) (error "a load of ~D bytes~:[~; with its sign~]: ~S" bytes signed p))))
      t))

  (defun spu-control-makers ()
    "the instructions that make a register of one register's preferred word and an immediate alone"
    (loop for tile in (spu-vec-tiles)
          for body = (getf tile :body) for okinds = (getf tile :okinds)
          when (and (= (length okinds) 2) (eq (first okinds) :v128) (consp (second okinds))
                    (let ((r (first (getf tile :params))))
                      (labels ((whole-p (x) (cond ((eq x r) t) ((atom x) nil) ((member x `((lane-le 32 ,r 3) (ash ,r -96)) :test #'equal) nil) (t (some #'whole-p x)))))
                        (not (whole-p body)))))
            collect tile))

  (defun spu-store-plan (bytes)
    "the cheapest plan of two instructions of the quadword (:reg q) after an aligned store (SPU-GUEST-STORE), proved:
     one makes a control of the address, one of three registers merges by it. Found by trying each pair of the
     SPU's on samples, then proving"
    (let* ((want (spu-guest-store bytes)) (names '(v q a)) (best nil)
           (samples (loop for (a v q) in '((0 #x0123456789ABCDEF1122334455667788 #xF0E1D2C3B4A5968778695A4B3C2D1E0F)
                                           (8 #xA1B2C3D4E5F60718293A4B5C6D7E8F90 #x00112233445566778899AABBCCDDEEFF)
                                           (24 #xFFEEDDCCBBAA99887766554433221100 #x0F1E2D3C4B5A69788796A5B4C3D2E1F0))
                          collect (list v q (ash (+ a (if (= bytes 8) 0 (- 8 bytes))) 96)))))
      (flet ((value (expr) (let ((f (eval `(lambda ,names (declare (ignorable ,@names))
                                             ,(sublis (mapcar (lambda (n) (cons (list :reg n) n)) names) expr :test #'equal)))))
                             (lambda (s) (apply f s)))))
        (let ((wants (mapcar (value want) samples)))
          (spu-with-prover (host names)
            (dolist (maker (spu-control-makers))
              (dolist (merge (spu-vec-tiles))
                (when (equal (getf merge :okinds) '(:v128 :v128 :v128))
                  (let ((cost (+ (isa.spu:spu-insn-cost-units (getf maker :op)) (isa.spu:spu-insn-cost-units (getf merge :op)))))
                    (when (or (null best) (< cost (first best)))
                      (let ((c `(:op ,(getf maker :op) :v128 ,(getf maker :okinds) (:leaf (:reg a)) (:leaf 0)))
                            (v '(:leaf (:reg v))) (q '(:leaf (:reg q))))
                        (dolist (args (list (list v q c) (list q v c) (list v c q) (list q c v) (list c v q) (list c q v)))
                          (let* ((plan `(:op ,(getf merge :op) :v128 (:v128 :v128 :v128) ,@args)) (f (value (isel::host-plan-expr plan host))))
                            (when (every (lambda (s w) (eql (funcall f s) w)) samples wants)
                              (when (eq (car (prove-same want (isel::host-plan-expr plan host) :reg-width 128 :assume (spu-aligned bytes))) :proved)
                                (setq best (list cost plan))))))))))))))
        (or (second best) (error "no pair of SPU instructions stores ~D bytes" bytes)))))

  (defvar *spu-store-plans* nil "((bytes . plan) ...)")

  (defun spu-window-address (to base offset)
    "TO: the address BASE + OFFSET in the window"
    (spu-let to `(vmap 32 (lambda (b) (logand (wrap 32 (+ b ,(ldb (byte 32 0) offset))) ,+spu-window-mask+)) (:reg ,base))))

  (defvar *spu-cold* nil "what stands after the program: ((instruction ...) ...), each last first")
  (defvar *spu-labels* 0)

  (defun spu-label () (list :label (incf *spu-labels*)))

  (defmacro spu-unless-aligned ((bytes address) cold &body hot)
    "HOT, the instructions for an address that is a multiple of BYTES; COLD, out of line, for any other"
    `(let ((away (spu-label)) (back (spu-label)))
       (when (> ,bytes 1)
         (spu-let 'window-odd `(vmap 32 (lambda (x) (logand x ,(1- ,bytes))) (:reg ,,address)))
         (spu-do :branch-if-nonzero 'window-odd away))
       ,@hot
       (when (> ,bytes 1)
         (push (list back) *spu-code*)
         (push (let ((*spu-code* (list (list away)))) ,cold (spu-do :branch back) *spu-code*) *spu-cold*))))

  (defun spu-two-quads (address)
    "window-q and window-q2: the quadword of ADDRESS and the one its 15th next byte is in (the same for a multiple of
     16); window-in: the bytes of the first before ADDRESS; window-next: the second's address"
    (spu-window-address 'window-next address 15)
    (spu-do :load-at 'window-q address 0)
    (spu-do :load-at 'window-q2 'window-next 0)
    (spu-let 'window-in `(vmap 32 (lambda (x) (logand x 15)) (:reg ,address))))

  (defun spu-shift-up (x by) `(wrap 128 (ash (:reg ,x) (* 8 (bit-field ,(spu-word by) 0 5)))))
  (defun spu-shift-down (x by) `(ash (:reg ,x) (- (* 8 (wrap 5 (- ,(spu-word by)))))))

  (defun spu-window-load (to bytes signed address)
    "TO: the BYTES at ADDRESS, a register that holds an address in the window"
    (spu-check-load bytes signed)
    (flet ((down (from)
             (let ((down (- (* 8 bytes) 32)))
               (when (< bytes 4)
                 (spu-let to (if signed
                                 `(vmap 32 (lambda (x) (wrap 32 (ash (sext 32 x) ,down))) (:reg ,from))
                                 `(vmap 32 (lambda (x) (ash x ,down)) (:reg ,from))))))))
      (let ((front (if (< bytes 4) 'window-front to)))
        (spu-unless-aligned (bytes address)
            (progn (spu-two-quads address)
                   (spu-let 'window-q (spu-shift-up 'window-q 'window-in))
                   ;; the bytes from q2 come down by 16 less IN; SPU-SHIFT-DOWN takes a count's negative
                   (spu-let 'window-rest `(vmap 32 (lambda (x) (wrap 32 (+ x ,(ldb (byte 32 0) -16)))) (:reg window-in)))
                   (spu-let 'window-q2 (spu-shift-down 'window-q2 'window-rest))
                   (spu-let front '(logior (:reg window-q) (:reg window-q2)))
                   (down front))
          (if (= bytes 16)
              (spu-do :load-at to address 0)
              (progn (spu-do :load-at 'window-q address 0)
                     (spu-let front `(rotl 128 (:reg window-q) (* 8 (bit-field ,(spu-word address) 0 4))))
                     (down front)))))))

  (defun spu-window-store (value bytes address)
    "the BYTES of the register VALUE at ADDRESS, a register that holds an address in the window"
    (let ((ones (spu-constant (ash (1- (ash 1 (* 8 bytes))) (- 128 (* 8 bytes))))))
      (flet ((merge (q bits mask) `(logior (logand (:reg ,mask) (:reg ,bits)) (logand (:reg ,q) (wrap 128 (lognot (:reg ,mask)))))))
        (spu-unless-aligned (bytes address)
            (let ((front value))
              (when (< bytes 4)
                (spu-let (setq front 'window-front) `(vmap 32 (lambda (x) (wrap 32 (ash x ,(- 32 (* 8 bytes))))) (:reg ,value))))
              (spu-two-quads address)
              (spu-let 'window-over '(vmap 32 (lambda (x) (wrap 32 (- 16 x))) (:reg window-in)))
              (spu-let 'window-less '(vmap 32 (lambda (x) (wrap 32 (- 0 x))) (:reg window-in)))
              (spu-let 'window-bits (spu-shift-up front 'window-over))
              (spu-let 'window-mask (spu-shift-up ones 'window-over))
              (spu-let 'window-q2 (merge 'window-q2 'window-bits 'window-mask))
              ;; first the second quadword: at a multiple of 16 it is the first one, unchanged
              (spu-do :store-at 'window-q2 'window-next 0)
              (spu-let 'window-bits (spu-shift-down front 'window-less))
              (spu-let 'window-mask (spu-shift-down ones 'window-less))
              (spu-let 'window-q (merge 'window-q 'window-bits 'window-mask))
              (spu-do :store-at 'window-q address 0))
          (if (= bytes 16)
              (spu-do :store-at value address 0)
              (let ((plan (cdr (or (assoc bytes *spu-store-plans*)
                                   (car (push (cons bytes (spu-store-plan bytes)) *spu-store-plans*))))))
                (spu-do :load-at 'window-q address 0)
                (spu-emit-plan (sublis `(((:reg v) . (:reg ,value)) ((:reg q) . (:reg window-q)) ((:reg a) . (:reg ,address))) plan :test #'equal) 'window-merged)
                (spu-do :store-at 'window-merged address 0)))))))

  (defun spu-program-end ()
    "the parts out of line after the program"
    (dolist (c (reverse *spu-cold*)) (setq *spu-code* (append c *spu-code*)))
    (setq *spu-cold* nil)
    *spu-code*))
