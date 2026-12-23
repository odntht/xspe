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
;;;;   - the words are the encodings' (ISA-ENCODE).
;;;;
;;;; Still by hand, and the fact that would remove it:
;;;;   - the rule by which two instructions are issued at once, in SPU-ORDERED: a fact of the cost model beside the pipes
;;;;     (src/isa/spu/cost.lisp), which core's list scheduler (portcost.lisp) would have to know: it takes any two ready
;;;;     operations of different ports, wherever they stand;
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

  (defun spu-access-effect (kinds value address)
    "the effect of a load or store of 16 bytes at ADDRESS: of KINDS the first for the sum of two registers, the
     second for a register and a count of 16 bytes, the third for an address in the instruction, the fourth for one
     at a distance from it"
    (destructuring-bind (indexed at absolute relative) kinds
      (destructuring-bind (&optional a b) (spu-sum-fields address)
        (let ((words (spu-subform 'sext address)))
          (cond ((and a (symbolp a) (symbolp b)) (list indexed value a b))
                ((and a (symbolp a) (consp b) (eql (cdr b) 4)) (list at value a (car b)))
                ((or a (null words) (spu-subform 'lane-le address)) nil)
                ((spu-subform 'isa.spu::spu-pc address) (and relative (list relative value (third words))))
                (t (list absolute value (third words))))))))

  (defun spu-insn-effect (insn)
    "INSN's effect as one of (:load value a b) and (:store value a b), 16 bytes at the sum of two registers;
     (:load-at value a quads) and (:store-at value a quads), at a register and an immediate count of 16 bytes;
     (:load-abs value words) and (:store-abs value words), at an address in the instruction; (:load-rel value words),
     at a distance from it; (:branch-if-nonzero test target), (:branch-if-zero test target), (:branch target),
     (:jump target), the last to a register's address: with their fields; nil when it is none of them"
    (let* ((writes (remove-if (lambda (w) (equal (cdr w) (list (second (car w)) 'cpu))) ; a read of the state, no write
                              (guest-writes insn (guest-assumptions insn))))
           (store (cdr (assoc '(:effect smem-write) writes :test #'equal)))
           (npc (spu-npc-write writes)))
      (cond (store
             (let ((v (spu-subform :reg (fourth store))))
               (and v (eql (second store) 128) (spu-access-effect '(:store :store-at :store-abs nil) (second v) (third store)))))
            (npc
             (cond ((and (eq (car npc) 'if) (member (car (second npc)) '(/= =)) (eql (third (second npc)) 0)
                         (spu-word-field (second (second npc))) (spu-subform 'sext (third npc)))
                    (list (if (eq (car (second npc)) '=) :branch-if-zero :branch-if-nonzero) (spu-word-field (second (second npc))) (third (spu-subform 'sext (third npc)))))
                   ((and (not (eq (car npc) 'if)) (spu-subform 'lane-le npc))
                    (list :jump (spu-word-field (spu-subform 'lane-le npc))))
                   ((and (not (eq (car npc) 'if)) (= (length writes) 1) (spu-subform 'isa.spu::spu-pc npc))
                    (list :branch (third (spu-subform 'sext npc))))))
            ((and (= (length writes) 1) (eq (car (car (first writes))) :reg))
             (let ((read (spu-subform 'smem-read (cdr (first writes)))))
               (and read (eql (second read) 128)
                    (spu-access-effect '(:load :load-at :load-abs :load-rel) (second (car (first writes))) (third read))))))))

  (defun spu-effect-insn (effect)
    "-> the cheapest instruction with EFFECT, and its fields"
    (let ((best nil))
      (dolist (insn (isa-insn-list 'isa.spu::spu) (if best (values (second best) (third best)) (error "no SPU instruction does ~S" effect)))
        (let ((e (spu-insn-effect insn)))
          (when (eq (car e) effect)
            (let ((cost (isa.spu:spu-insn-cost-units insn)))
              (when (or (null best) (< cost (first best))) (setq best (list cost (insn-name insn) (cdr e))))))))))

  (defvar *spu-may-refuse* nil "T: a value that no SPU instruction gives is thrown to SPU-REFUSED, as text; else an error")

  (defun spu-refuse (&rest format)
    (let ((why (let ((*print-pretty* nil)) (apply #'format nil format))))
      (if *spu-may-refuse* (throw 'spu-refused why) (error "~A" why))))

  (defmacro spu-refused (&body body)
    "why BODY cannot be written, or nil: it was"
    `(catch 'spu-refused (let ((*spu-may-refuse* t)) ,@body nil)))

  ;;; ---- a program: (label) and (insn (field . value) ...), a value a register's name or an integer --------

  (defvar *spu-code* nil "the program, last instruction first")
  (defvar *spu-registers* nil "((name . number) ...)")

  (defun spu-register (name)
    (or (cdr (assoc name *spu-registers* :test #'equal))
        (let ((n (1+ (spu-program-top))))
          (push (cons name n) *spu-registers*)
          n)))

  (defun spu-label-p (x)
    "is X, an operand, a label: a keyword, or a list that begins with one, but for the registers of a constant, of an old
     value, of a plan's temporary, of a step and of a label's address"
    (or (keywordp x) (and (consp x) (keywordp (car x)) (not (member (car x) '(:constant :old :temp :step :place-of :spare))))))

  (defun spu-number-registers ()
    "give each register that *SPU-CODE* names its number"
    (dolist (item (reverse *spu-code*))
      (unless (member (car item) '(:align :even :idle :data :hint))
        (loop for (nil . v) in (cdr item) unless (or (integerp v) (spu-label-p v)) do (spu-register v)))))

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

  (defvar *spu-resident* :all
    "the constants (:constant bits) and addresses (:place-of label) that a register holds for the whole run: :ALL, or a
     table of them; every other one is loaded from the program's pool, at (:pool name), where it is used")

  (defun spu-pooled-p (name)
    "is NAME a constant or an address that no register holds"
    (and (consp name) (member (car name) '(:constant :place-of)) (not (eq *spu-resident* :all)) (not (gethash name *spu-resident*))))

  (defun spu-pool-load (name)
    "the instruction, less its destination, that loads NAME from the pool: (insn (field . label)); and the destination's
     field"
    (multiple-value-bind (insn fields) (spu-effect-insn :load-rel)
      (values (list insn (cons (second fields) (list :pool name))) (first fields))))

  (defun spu-pooled (item)
    "the name that ITEM, a value of SPU-TIDY's, loads from the pool, or nil"
    (let ((o (cdr (second item)))) (and (consp o) (eq (car o) :pool) (second o))))

  (defun spu-with-pool (code)
    "CODE, last first, with a load before each instruction that reads a constant which no register holds"
    (let ((out nil))
      (dolist (item (reverse code) out)
        (let ((k 0) (item (copy-list item)))
          (when (and (cdr item) (not (member (car item) '(:align :even :idle :data :hint))))
            (setf (cdr item)
                  (loop for (f . v) in (cdr item)
                        collect (cons f (if (spu-pooled-p v)
                                            (let ((r (list :spare (incf k))))
                                              (multiple-value-bind (load to) (spu-pool-load v) (push (list* (first load) (cons to r) (rest load)) out))
                                              r)
                                            v)))))
          (push item out)))))

  (defun spu-program-constants ()
    "((register . 128 bits) ...): what the program finds in registers when it is entered"
    (spu-number-registers)
    (loop for (name . n) in *spu-registers* when (and (consp name) (eq (car name) :constant)) collect (cons n (second name))))

  (defun spu-plan-operand (leaf okind)
    "the operand LEAF of a plan, of kind OKIND: an immediate's bits, or a register's name"
    (cond ((and (consp okind) (eq (car okind) :imm)) (ldb (byte (second okind) 0) (eval leaf)))
          ((integerp leaf) (spu-constant leaf))
          ((eq (car leaf) :reg) (second leaf))
          ((and (eq (car leaf) 'vsplat) (integerp (third leaf)))
           (spu-constant (loop for k below 128 by (second leaf) sum (ash (ldb (byte (second leaf) 0) (third leaf)) k))))
          (t (spu-refuse "no SPU operand for ~S" leaf))))

  (defun spu-emit-plan (plan to &optional (temp 0))
    "append PLAN's instructions, its value in the register TO -> TO; what its operands need stands in the temporaries
     from number TEMP on, which are free again after it"
    (destructuring-bind (op name kind okinds &rest args) plan
      (declare (ignore kind))
      (assert (eq op :op))
      (let* ((insn (or (find name (isa-insn-list 'isa.spu::spu) :key #'insn-name :test #'string=) (error "~S is no SPU instruction" name)))
             (tile (or (find (insn-name insn) (spu-vec-tiles) :key (lambda (x) (getf x :op))) (spu-refuse "~S is no SPU tile" name)))
             (out (second (car (find :reg (guest-writes insn (guest-assumptions insn)) :key #'caar))))
             (vals (loop for a in args for okind in okinds
                         collect (if (eq (car a) :leaf)
                                     (spu-plan-operand (second a) okind)
                                     (prog1 (spu-emit-plan a (list :temp temp) temp) (incf temp))))))
        ;; one that reads the register it writes (IOHL): the operand is (:tied . register), and stands there already
        (let ((tied (cdr (assoc out (mapcar #'cons (getf tile :params) vals)))))
          (when (and tied (not (equal tied to))) (spu-move to tied) (setq tied to))
          (push (list* (insn-name insn) (cons out to)
                       (loop for p in (getf tile :params) for v in vals collect (if (eq p out) (cons :tied tied) (cons p v))))
                *spu-code*))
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

  (defvar *spu-kept*
    #+ctil (let ((dir (core::%setting "search-cache")))
             (and dir (string/= dir "") (format nil "~A/~A" dir (subseq (core::%input-digest "values of the SPU, 1") 0 48))))
    #-ctil nil
    "where the build's search cache keeps what this file finds (KEPT-SEARCH), the name's begin: the digest of all that was
     read before it (the SPU's description, the tiles, the cover, the prover), which is what a plan follows from. The
     number is this file's own way to ask them")

  (defun spu-kept (key find)
    "FIND's value for KEY, a form, from the build's search cache when it has it"
    (let ((text (let ((*print-pretty* nil) (*package* (find-package :rec))) (format nil "~S" key))) (h #xCBF29CE484222325))
      (loop for c across text do (setq h (ldb (byte 64 0) (* (logxor h (char-code c)) #x100000001B3))))
      (let ((kept (kept-search "SPU" (and *spu-kept* (format nil "~A~(~16,'0X~).lisp" *spu-kept* h)) (lambda () (list key (funcall find))))))
        ;; two keys of one name: the other one's is not this one's
        (if (equal (first kept) key) (second kept) (funcall find)))))

  (defvar *spu-plans* (make-hash-table :test 'equal) "an expression, its registers by number -> its plan, proved, or why it has none")

  (defun spu-find-plan (expr)
    "the cheapest plan of EXPR, proved, or, as text, why there is none"
    (let ((plan nil))
      (or (spu-refused
            (setq plan (spu-prove expr (or (spu-with-prover (host (spu-registers-in expr))
                                             (declare (ignorable host))
                                             (nth-value 1 (isel::cover (isel::simp expr) :v128 isel::*field-widths* (make-hash-table :test 'equal))))
                                           (spu-refuse "no SPU instructions for ~S" expr)))))
          plan)))

  (defun spu-with-names (x)
    "X with a name for each symbol without a package, the variables of a macro's LAMBDA, by the order they come in: a form
     that reads back as it prints, and is EQUAL to every other that differs in them alone"
    (let ((names nil))
      (labels ((walk (x)
                 (cond ((consp x) (cons (walk (car x)) (walk (cdr x))))
                       ((and x (symbolp x) (null (symbol-package x)))
                        (or (cdr (assoc x names)) (let ((n (intern (format nil "%V~D" (length names)) :rec))) (push (cons x n) names) n)))
                       (t x))))
        (walk x))))

  (defun spu-plan (expr)
    "the cheapest plan of EXPR, 128 bits over (:reg name), proved; each asked for once, whatever its registers' names"
    (let* ((names (spu-registers-in expr))
           (to (loop for n in names for k from 0
                      collect (cons (list :reg n) (list :reg (or (nth k '(ra1 rb1 rc1 rd1 re1 rf1 rg1 rh1)) (spu-refuse "~S reads more than 8 registers" expr))))))
           (key (spu-with-names (sublis to expr :test #'equal))))
      (sublis (mapcar (lambda (p) (cons (cdr p) (car p))) to)
              (let ((plan (or (gethash key *spu-plans*) (setf (gethash key *spu-plans*) (spu-kept key (lambda () (spu-find-plan key)))))))
                (if (stringp plan) (spu-refuse "~A" plan) plan))
              :test #'equal)))

  (defun spu-tile-value (tile values)
    "the 128 bits TILE gives for VALUES, one for each of its operands"
    (eval `(let ,(mapcar #'list (getf tile :params) values) (declare (ignorable ,@(getf tile :params))) ,(getf tile :body))))

  (defvar *spu-move* nil "the plan that copies the register (:reg from)")

  (defun spu-latency (op) (core::cost-lat (isa.spu:spu-insn-cost op)))

  (defun spu-move-plan ()
    "one instruction of two registers that gives the first when both are one, the one done soonest: found on samples,
     then proved"
    (or *spu-move*
        (let ((tiles (remove-if-not (lambda (tile)
                                      (and (equal (getf tile :okinds) '(:v128 :v128))
                                           (every (lambda (v) (eql (spu-tile-value tile (list v v)) v))
                                                  '(#x0123456789ABCDEFFEDCBA9876543210 #xF0E1D2C3B4A5968778695A4B3C2D1E0F))))
                                    (spu-vec-tiles))))
          (unless tiles (error "no SPU instruction copies a register"))
          (let ((op (getf (first (sort (copy-list tiles) #'< :key (lambda (x) (spu-latency (getf x :op))))) :op)))
            (setq *spu-move* (spu-prove '(:reg from) `(:op ,op :v128 (:v128 :v128) (:leaf (:reg from)) (:leaf (:reg from)))))))))

  (defun spu-move (to from)
    "TO: the register FROM"
    (spu-emit-plan (subst from 'from (spu-move-plan)) to))

  (defvar *spu-turns* nil "((bits . plan) ...): (:reg from) turned left by BITS")

  (defun spu-turn (to from bits)
    "TO: the register FROM turned left by BITS, by one instruction with an immediate, found on a sample, then proved"
    (let ((plan (or (cdr (assoc bits *spu-turns*))
                    (let ((v #x0123456789ABCDEFFEDCBA9876543210) (want `(rotl 128 (:reg from) ,bits)))
                      (dolist (tile (spu-vec-tiles) (spu-refuse "no SPU instruction turns a register by ~D bits" bits))
                        (let ((okinds (getf tile :okinds)))
                          (when (and (= (length okinds) 2) (eq (first okinds) :v128) (consp (second okinds)))
                            ;; the immediate counts bytes or bits
                            (let ((i (find-if (lambda (i) (eql (spu-tile-value tile (list v i)) (rotl 128 v bits)))
                                              (if (= (mod bits 8) 0) (list (ash bits -3) bits) (list bits)))))
                              (when i
                                (let ((plan (spu-prove want `(:op ,(getf tile :op) :v128 ,okinds (:leaf (:reg from)) (:leaf ,i)))))
                                  (push (cons bits plan) *spu-turns*)
                                  (return plan)))))))))))
      (spu-emit-plan (subst from 'from plan) to)))

  (defvar *spu-gather* nil "SPU-GATHER-PLAN's")

  (defun spu-gather-plan ()
    "one instruction that makes each byte of a register one of the 32 of (:reg a) and (:reg b), the one whose number,
     from A's highest byte on, the same byte of (:reg c) gives: found on samples, then proved"
    (or *spu-gather*
        (flet ((lane (x k) `(lane-le 8 ,x ,k)))
          (let* ((want `(logior ,@(loop for p below 16
                                        for c = (lane '(:reg c) (- 15 p)) for i = `(- 15 (bit-field ,c 0 4))
                                        collect `(ash (if (logbitp 4 ,c) ,(lane '(:reg b) i) ,(lane '(:reg a) i)) ,(* 8 (- 15 p))))))
                 (a #x000102030405060708090A0B0C0D0E0F) (b #x101112131415161718191A1B1C1D1E1F))
            (dolist (tile (spu-vec-tiles) (error "no SPU instruction gathers bytes of two registers"))
              (when (equal (getf tile :okinds) '(:v128 :v128 :v128))
                (dolist (order '((a b c) (b a c) (a c b) (b c a) (c a b) (c b a)))
                  (when (every (lambda (c) (eql (spu-tile-value tile (sublis (list (cons 'a a) (cons 'b b) (cons 'c c)) order)) c))
                               '(#x1F000E11021D0C130415061708190A1B #x05161718191A1B1C0D0E0F1001020304))
                    (return-from spu-gather-plan
                      (setq *spu-gather*
                            (spu-prove want `(:op ,(getf tile :op) :v128 (:v128 :v128 :v128) ,@(mapcar (lambda (n) `(:leaf (:reg ,n))) order))
                                       `(= (logand (:reg c) #xE0E0E0E0E0E0E0E0E0E0E0E0E0E0E0E0) 0))))))))))))

  (defun spu-gather (to a b control)
    "TO: bytes of the registers A and B as the register CONTROL says (SPU-GATHER-PLAN)"
    (spu-emit-plan (sublis `(((:reg a) . (:reg ,a)) ((:reg b) . (:reg ,b)) ((:reg c) . (:reg ,control))) (spu-gather-plan) :test #'equal) to))

  (defun spu-immediate-plan (v)
    "the plan of one instruction that makes the 128 bits V of an immediate alone, or nil"
    (dolist (tile (spu-vec-tiles))
      (let ((okinds (getf tile :okinds)))
        (when (and (= (length okinds) 1) (consp (first okinds)))
          (dolist (i (list (ldb (byte (second (first okinds)) 0) v) (ldb (byte (second (first okinds)) 16) v)))
            (when (eql (spu-tile-value tile (list i)) v)
              (return-from spu-immediate-plan `(:op ,(getf tile :op) :v128 ,okinds (:leaf ,i)))))))))

  (defun spu-let (to expr)
    "append the cheapest instructions that leave EXPR, 128 bits over (:reg name), in the register TO"
    (let ((plan (spu-plan expr)))
      (cond ((eq (car plan) :op) (spu-emit-plan plan to))
            ((and (consp (second plan)) (eq (car (second plan)) :reg))
             (unless (equal (second (second plan)) to) (spu-move to (second (second plan)))))
            (t (let* ((c (spu-plan-operand (second plan) :v128)) (i (spu-immediate-plan (second c))))
                 (if i (spu-emit-plan i to) (spu-move to c)))))))

  (defun spu-let-word (to v)
    "TO: the 32 bits V in each word"
    (spu-let to `(vsplat 32 ,(ldb (byte 32 0) v))))

  (defun spu-let-all (writes)
    "WRITES ((register . expression) ...): every expression from the registers' old values, then all of them change"
    (let ((writes (mapcar (lambda (w) (cons (car w) (cdr w))) writes)) (n 0))
      (flet ((read-later-p (w) (some (lambda (o) (and (not (eq o w)) (member (car w) (spu-registers-in (cdr o)) :test #'equal))) writes)))
        (loop while writes
              do (let ((w (find-if-not #'read-later-p writes)))
                   (unless w
                     ;; each one's register is read by another: the first one's old value stands aside
                     (setq w (first writes))
                     (let ((old (list :old (incf n))))
                       (spu-move old (car w))
                       (dolist (o writes) (setf (cdr o) (subst (list :reg old) (list :reg (car w)) (cdr o) :test #'equal)))))
                   (spu-let (car w) (cdr w))
                   (setq writes (remove w writes :test #'eq)))))))

  (defun spu-hint-insn ()
    "-> the instruction that names a branch and what it goes to by their distances from itself, and its fact :hint"
    (dolist (i (isa-insn-list 'isa.spu::spu) (error "no SPU instruction hints a branch"))
      (let ((hint (getf (core::insn-props i) :hint)))
        (when (getf hint :distance) (return (values (insn-name i) hint))))))

  (defun spu-pieces (v pieces)
    "((field value low-bit) ...): the signed number V in PIECES, (field width low-bit), the lowest first"
    (let ((bits (reduce #'+ (mapcar #'second pieces))))
      (unless (<= (- (ash 1 (1- bits))) v (1- (ash 1 (1- bits)))) (error "a hint reaches ~D bits of instructions, not ~D" bits v))
      (loop for (field width low) in pieces
            collect (list field (ldb (byte width 0) v) low)
            do (setq v (ash v (- width))))))

  (defun spu-hint-fields (branch target)
    "the fields ((field . value) ...) of the hint for the branch BRANCH instructions after it, which goes to TARGET
     instructions after it"
    (let* ((hint (nth-value 1 (spu-hint-insn))) (fields nil))
      (loop for (f v low) in (append (spu-pieces branch (getf hint :branch)) (spu-pieces target (getf hint :distance)))
            do (let ((e (or (assoc f fields) (car (push (cons f 0) fields))))) (setf (cdr e) (logior (cdr e) (ash v low)))))
      fields))

  (defun spu-hint-lead ()
    "the instructions between a hint and its branch after which the branch waits for nothing, whatever they are: those a
     hint needs at least, and two for each cycle it needs after them"
    (let ((m (core::costm-props (core::find-cost-model 'isa.spu:cell-spu))))
      (+ (getf m :hint-lead-insns) (* 2 (getf m :hint-lead-cycles)))))

  (defun spu-idle-insn (pipe)
    "the instruction that does nothing but fill a place of PIPE"
    (insn-name (or (find pipe (isa-insn-list 'isa.spu::spu) :key (lambda (i) (getf (core::insn-props i) :fills)))
                   (error "no SPU instruction fills a place of the ~(~A~) pipe" pipe))))

  (defun spu-item-bytes (item here)
    "the bytes of ITEM of a program at the address HERE: a label none, (:align n) and, where code runs through it,
     (:even n) up to a multiple of n, (:data word-or-label ...), an instruction; (:idle pipe) is one that fills a place"
    (cond ((null (cdr item)) 0)
          ((member (car item) '(:align :even)) (mod (- here) (second item)))
          (t (* 4 (if (eq (car item) :data) (length (cdr item)) 1)))))

  (defun spu-program-labels (origin)
    "((label . address) ...) of *SPU-CODE* at local store address ORIGIN"
    (let ((labels nil) (here origin))
      (dolist (i (reverse *spu-code*) labels)
        (unless (cdr i) (push (cons (car i) here) labels))
        (incf here (spu-item-bytes i here)))))

  (defun spu-program-words (origin)
    "-> *SPU-CODE*'s words at local store address ORIGIN"
    (let ((labels (make-hash-table :test 'equal)) (here origin) (words nil))
      (dolist (l (spu-program-labels origin)) (setf (gethash (car l) labels) (cdr l)))
      (dolist (item (reverse *spu-code*) (nreverse words))
        (case (car item)
          (:align (dotimes (k (floor (spu-item-bytes item here) 4)) (push 0 words)))
          (:data (dolist (w (cdr item)) (push (if (integerp w) w (gethash w labels 0)) words)))
          (:even (unless (= (spu-item-bytes item here) 0) (push (isa-encode 'isa.spu::spu (spu-idle-insn :odd)) words)))
          (:idle (push (isa-encode 'isa.spu::spu (spu-idle-insn (second item))) words))
          ;; (:hint branch target): two labels
          (:hint (flet ((words-to (label) (ash (- (or (gethash label labels) (error "no label ~S" label)) here) -2)))
                   (push (apply #'isa-encode 'isa.spu::spu (spu-hint-insn)
                                (loop for (f . v) in (spu-hint-fields (words-to (second item)) (words-to (third item)))
                                      append (list (intern (symbol-name f) :keyword) v)))
                         words)))
          (t (when (cdr item)
               (let ((insn (find-insn 'isa.spu::spu (car item))))
                 (push (apply #'isa-encode 'isa.spu::spu (car item)
                              (loop for (field . v) in (remove :tied (cdr item) :key #'car)
                                    for width = (third (assoc field (insn-fields insn)))
                                    append (list (intern (symbol-name field) :keyword)
                                                 (ldb (byte width 0)
                                                      (cond ((integerp v) v)
                                                            ;; a label: words from this instruction
                                                            ((gethash v labels) (ash (- (gethash v labels) here) -2))
                                                            (t (let ((n (spu-register v)))
                                                                 (if (< n (ash 1 width)) n
                                                                     (error "the program wants a register ~D: the SPU has ~D" n (ash 1 width))))))))))
                       words)))))
        (incf here (spu-item-bytes item here)))))

  ;;; ---- a word or halfword at a fixed address -----------------------------------------------------------------

  (defun spu-fixed-load (to bytes address)
    "TO: the 4, 2 or 1 BYTES at the local store's ADDRESS, a multiple of BYTES, with zeros before them"
    (let ((turn (logand address 15)) (down (- (* 8 bytes) 32)) (front (if (< bytes 4) 'front to)))
      (spu-do :load-abs (if (= turn 0) front 'q) (ash (logandc2 address 15) -2))
      (unless (= turn 0) (spu-turn front 'q (* 8 turn)))
      (when (< bytes 4) (spu-let to `(vmap 32 (lambda (x) (ash x ,down)) (:reg front))))))

  (defun spu-fixed-store (value bytes address)
    "the 4, 2 or 1 low BYTES of VALUE's preferred word at the local store's ADDRESS, a multiple of BYTES"
    (spu-let-word 'at address)
    (spu-do :load-abs 'q (ash (logandc2 address 15) -2))
    (spu-emit-plan (sublis `(((:reg v) . (:reg ,value)) ((:reg a) . (:reg at))) (spu-store-plan bytes) :test #'equal) 'merged)
    (spu-do :store-abs 'merged (ash (logandc2 address 15) -2)))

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

  (defvar *spu-store-plans* nil "((bytes . plan) ...)")

  (defun spu-store-plan (bytes)
    "SPU-FIND-STORE-PLAN's, looked for once"
    (cdr (or (assoc bytes *spu-store-plans*)
             (car (push (cons bytes (spu-kept (list :store bytes) (lambda () (spu-find-store-plan bytes)))) *spu-store-plans*)))))

  (defun spu-find-store-plan (bytes)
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
         (spu-let 'odd `(vmap 32 (lambda (x) (logand x ,(1- ,bytes))) (:reg ,,address)))
         (spu-do :branch-if-nonzero 'odd away))
       ,@hot
       (when (> ,bytes 1)
         (push (list back) *spu-code*)
         (push (let ((*spu-code* (list (list away)))) ,cold (spu-do :branch back) *spu-code*) *spu-cold*))))

  (defun spu-two-quads (address)
    "q and q2: the quadword of ADDRESS and the one its 15th next byte is in (the same for a multiple of 16); in: the
     bytes of q before ADDRESS; next: q2's address"
    (spu-window-address 'next address 15)
    (spu-do :load-at 'q address 0)
    (spu-do :load-at 'q2 'next 0)
    (spu-let 'in `(vmap 32 (lambda (x) (logand x 15)) (:reg ,address))))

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
      (let ((front (if (< bytes 4) 'front to)))
        (spu-unless-aligned (bytes address)
            (progn (spu-two-quads address)
                   (spu-let 'q (spu-shift-up 'q 'in))
                   ;; the bytes from q2 come down by 16 less IN; SPU-SHIFT-DOWN takes a count's negative
                   (spu-let 'rest `(vmap 32 (lambda (x) (wrap 32 (+ x ,(ldb (byte 32 0) -16)))) (:reg in)))
                   (spu-let 'q2 (spu-shift-down 'q2 'rest))
                   (spu-let front '(logior (:reg q) (:reg q2)))
                   (down front))
          (if (= bytes 16)
              (spu-do :load-at to address 0)
              (progn (spu-do :load-at 'q address 0)
                     (spu-let front `(rotl 128 (:reg q) (* 8 (bit-field ,(spu-word address) 0 4))))
                     (down front)))))))

  (defun spu-window-store (value bytes address)
    "the BYTES of the register VALUE at ADDRESS, a register that holds an address in the window"
    (let ((ones (spu-constant (ash (1- (ash 1 (* 8 bytes))) (- 128 (* 8 bytes))))))
      (flet ((merge (q bits mask) `(logior (logand (:reg ,mask) (:reg ,bits)) (logand (:reg ,q) (wrap 128 (lognot (:reg ,mask)))))))
        (spu-unless-aligned (bytes address)
            (let ((front value))
              (when (< bytes 4)
                (spu-let (setq front 'front) `(vmap 32 (lambda (x) (wrap 32 (ash x ,(- 32 (* 8 bytes))))) (:reg ,value))))
              (spu-two-quads address)
              (spu-let 'over '(vmap 32 (lambda (x) (wrap 32 (- 16 x))) (:reg in)))
              (spu-let 'less '(vmap 32 (lambda (x) (wrap 32 (- 0 x))) (:reg in)))
              (spu-let 'bits (spu-shift-up front 'over))
              (spu-let 'mask (spu-shift-up ones 'over))
              (spu-let 'q2 (merge 'q2 'bits 'mask))
              ;; first the second quadword: at a multiple of 16 it is the first one, unchanged
              (spu-do :store-at 'q2 'next 0)
              (spu-let 'bits (spu-shift-down front 'less))
              (spu-let 'mask (spu-shift-down ones 'less))
              (spu-let 'q (merge 'q 'bits 'mask))
              (spu-do :store-at 'q address 0))
          (if (= bytes 16)
              (spu-do :store-at value address 0)
              (let ((plan (spu-store-plan bytes)))
                (spu-do :load-at 'q address 0)
                (spu-emit-plan (sublis `(((:reg v) . (:reg ,value)) ((:reg a) . (:reg ,address))) plan :test #'equal) 'merged)
                (spu-do :store-at 'merged address 0)))))))

  ;;; ---- a straight piece of a program, its work done once ----------------------------------------------------------
  ;;;
  ;;; SPU-TIDY takes instructions with no label among them and gives them again with each value computed once and none
  ;;; that nobody reads. A value is an instruction and the values it reads; a register's name says which value it holds
  ;;; at a point. The names in KEPT hold theirs at the end, and at each way out in between: there the part out of line
  ;;; puts them in their registers first, so that the piece itself need not.

  (defvar *spu-facts* (make-hash-table :test 'eq) "an instruction's name -> (effect . destination field)")

  (defun spu-facts (name)
    "NAME's effect (SPU-INSN-EFFECT; nil: it only computes) and the field of the register it writes"
    (or (gethash name *spu-facts*)
        (setf (gethash name *spu-facts*)
              (let ((insn (find-insn 'isa.spu::spu name)))
                (cons (spu-insn-effect insn)
                      (second (car (find :reg (guest-writes insn (guest-assumptions insn)) :key (lambda (w) (and (consp (car w)) (caar w)))))))))))

  (defun spu-moves (moves)
    "append MOVES ((to . from) ...), all from the registers' old values"
    (spu-let-all (loop for (to . from) in moves unless (equal to from) collect (cons to (list :reg from)))))

  ;;; A few instructions that together only move bytes of two registers are one gather (SPU-GATHER-PLAN), which the odd
  ;;; pipe does while the even one computes: the halves of two registers of words packed into one, for one.

  (defvar *spu-tiles-by-op* (make-hash-table :test 'eq))

  (defun spu-tile (op)
    (or (gethash op *spu-tiles-by-op*)
        (setf (gethash op *spu-tiles-by-op*) (or (find op (spu-vec-tiles) :key (lambda (x) (getf x :op))) :none))))

  (defun spu-tree-value (tree values)
    "the value of TREE, (op (field . tree) ...), a number, or (:leaf n), the Nth of VALUES"
    (cond ((integerp tree) tree)
          ((eq (car tree) :leaf) (nth (second tree) values))
          (t (let ((tile (spu-tile (car tree))))
               (spu-tile-value tile (mapcar (lambda (p) (spu-tree-value (cdr (assoc p (cdr tree))) values)) (getf tile :params)))))))

  (defun spu-tree-plan (tree)
    "TREE as a plan over (:reg a) and (:reg b)"
    (cond ((integerp tree) `(:leaf ,tree))
          ((eq (car tree) :leaf) `(:leaf (:reg ,(nth (second tree) '(a b)))))
          (t (let ((tile (spu-tile (car tree))))
               `(:op ,(car tree) :v128 ,(getf tile :okinds) ,@(mapcar (lambda (p) (spu-tree-plan (cdr (assoc p (cdr tree))))) (getf tile :params)))))))

  (defun spu-random-register (trial k)
    (let ((v 0) (x (+ 1 (* 2 trial) (* 64 k))))
      (dotimes (i 16 v)
        (setq x (ldb (byte 32 0) (* (logxor (+ x i 77) (ash x -13)) 2654435761)) v (logior (ash v 8) (ldb (byte 8 17) x))))))

  (defvar *spu-gather-zero* nil "the number in a control for which a gather gives a byte of zeros, or :none")

  (defun spu-gather-value (a b control)
    (let ((plan (spu-gather-plan)))
      (spu-tile-value (spu-tile (second plan))
                      (mapcar (lambda (l) (ecase (second (second l)) (a a) (b b) (c control))) (nthcdr 4 plan)))))

  (defun spu-gather-zero ()
    (or *spu-gather-zero*
        (setq *spu-gather-zero*
              (or (loop for c from 32 below 256
                        when (= 0 (spu-gather-value (spu-random-register 1 0) (spu-random-register 2 1) (* c #x01010101010101010101010101010101))) return c)
                  :none))))

  (defun spu-find-gather (tree)
    "the 128 bits of a control with which one gather of (:leaf 0) and (:leaf 1) gives TREE's value, proved, or :no"
    (let* ((trials (loop for trial below 6 collect (list (spu-random-register trial 0) (spu-random-register trial 1))))
           (values (mapcar (lambda (vs) (spu-tree-value tree vs)) trials)) (control 0) (zero (spu-gather-zero)))
      (dotimes (p 16)
        (flet ((same-p (f) (every (lambda (vs v) (= (funcall f vs) (ldb (byte 8 (* 8 (- 15 p))) v))) trials values)))
          (let ((c (or (loop for i below 32 when (same-p (lambda (vs) (ldb (byte 8 (* 8 (- 15 (logand i 15)))) (nth (ash i -4) vs)))) return i)
                       (and (integerp zero) (same-p (constantly 0)) zero)
                       (return-from spu-find-gather :no))))
            (setq control (logior (ash control 8) c)))))
      (let ((gather (sublis `(((:reg c) . ,control)) (spu-gather-plan) :test #'equal)))
        (if (eq (car (spu-with-prover (host '(a b))
                       (prove-same (isel::host-plan-expr (spu-tree-plan tree) host) (isel::host-plan-expr gather host) :reg-width 128)))
                :proved)
            control
            :no))))

  (defvar *spu-gathers* (make-hash-table :test 'equal) "a tree -> SPU-FIND-GATHER's")

  (defun spu-tree-gather (tree)
    (let ((c (or (gethash tree *spu-gathers*)
                 (setf (gethash tree *spu-gathers*) (spu-kept (list :gather tree) (lambda () (spu-find-gather tree)))))))
      (and (integerp c) c)))

  (defun spu-regather (v items-of constant)
    "-> (a b control) when one gather of the values A and B gives the value V of ITEMS-OF, now made by two instructions or
     more; else nil. CONSTANT: the 128 bits of a value that is one, or nil"
    (let ((best nil) (best-size 1) (seen nil))
      (labels ((node (o)
                 ;; an operand: a number, a constant's bits, or a value
                 (cond ((not (and (consp o) (eq (car o) :value))) o)
                       ((funcall constant (second o)))
                       (t o)))
               (open-item (v)
                 (let ((x (aref items-of v)))
                   (and (not (keywordp (car x))) (null (assoc :tied (cdr x))) (null (spu-facts-effect (car x))) (not (eq (spu-tile (car x)) :none))
                        (cons (car x) (loop for (f . o) in (cdr x) collect (cons f (node o)))))))
               (leaves (tree) (let ((out nil))
                                (labels ((walk (x) (cond ((atom x) nil) ((eq (car x) :value) (pushnew (second x) out)) (t (dolist (e (cdr x)) (walk (cdr e)))))))
                                  (walk tree))
                                (nreverse out)))
               (size (tree) (if (or (atom tree) (eq (car tree) :value)) 0 (1+ (loop for e in (cdr tree) sum (size (cdr e))))))
               (try (tree)
                 (unless (or (member tree seen :test #'equal) (> (length seen) 24))
                   (push tree seen)
                   (let ((ls (leaves tree)) (n (size tree)))
                     (when (and (<= 1 (length ls) 2) (> n best-size))
                       (let ((c (spu-tree-gather (sublis (loop for l in ls for i from 0 collect (cons (list :value l) (list :leaf i))) tree :test #'equal))))
                         (when c (setq best (list (first ls) (or (second ls) (first ls)) c) best-size n))))
                     (when (< n 5)
                       (dolist (l ls) (let ((x (open-item l))) (when x (try (subst x (list :value l) tree :test #'equal))))))))))
        (let ((x (open-item v))) (when x (try x))))
      best))

  (defun spu-window-access-p (item)
    "may ITEM, a load, read what a store of the piece writes: any but a table's or a constant's"
    (notany (lambda (o) (and (consp (cdr o)) (or (eq (cadr o) :pool) (eq (cadr o) :table)))) (cdr item)))

  (defun spu-ordered (steps items-of names finals most)
    "STEPS of SPU-TIDY, in order, those of ITEMS-OF's values among them, in an order that waits less, with (:idle pipe)
     where one keeps a pair aligned. The first stands at a multiple of 8. As the SPU issues them: one after the other,
     two at once when the first of an aligned pair is of the even pipe and the second of the odd one ([CBEPH] 1.11,
     B.1.3.2). At each cycle the ready one of each pipe goes that has the longest way to the end behind it, a way out
     and what it reads before all others: until then the registers keep their old values. So one of FINALS, the values
     that a register ends with, waits for the ways out before it, which spares a copy. While MOST values are
     alive, only what ends as many as it makes goes, or else the first of the old order. NAMES says of a value whether
     it is a table's address"
    (let* ((n (length steps)) (step (coerce steps 'vector)) (maker (make-hash-table)) (after (make-array n :initial-element nil))
           (waits (make-array n :initial-element 0)) (from (make-array n :initial-element 0)) (height (make-array n :initial-element 0))
           (uses (make-hash-table)) (alive 0) (pipes (make-array n :initial-element :odd)) (cycles (make-array n :initial-element 1)) (store nil) (loads nil) (leave nil))
      (labels ((item (s) (if (eq (car s) :let) (aref items-of (second s)) (second s)))
               (tie (a b c) (push (cons b c) (aref after a)) (incf (aref waits b)))
               (reads (s) (remove-duplicates (loop for (nil . o) in (cdr (item s)) when (and (consp o) (eq (car o) :value)) collect (second o)))))
        (dotimes (i n)
          (let ((s (aref step i)))
            (unless (eq (car s) :hint)
              (setf (aref pipes i) (isa.spu:spu-insn-pipe (car (item s))) (aref cycles i) (floor (spu-latency (car (item s)))))
              (dolist (v (reads s)) (let ((m (gethash v maker))) (when m (tie m i (aref cycles m)))))
              (ecase (car s)
                (:let (when (spu-facts-effect (car (item s)))
                        (when (and store (notany (lambda (v) (funcall names v)) (reads s)) (spu-window-access-p (item s))) (tie store i 1))
                        (push i loads))
                      (when (and leave (member (second s) finals)) (tie leave i 0))
                      (setf (gethash (second s) maker) i))
                (:do (when store (tie store i 1))
                     (when leave (tie leave i 1))
                     (dolist (l loads) (tie l i 0))
                     (setq store i loads nil))
                (:leave (dolist (e (third s)) (let ((m (gethash (cdr e) maker))) (when m (tie m i 1))))
                        (when store (tie store i 0))
                        (when leave (tie leave i 1))
                        (setq leave i))))))
        (loop for i from (1- n) downto 0
              do (setf (aref height i) (reduce #'max (mapcar (lambda (e) (+ (max 1 (cdr e)) (aref height (car e)))) (aref after i))
                                               :initial-value (case (car (aref step i)) (:hint 100000) (:leave 10000) (t (aref cycles i))))))
        (dotimes (i n)
          (let ((s (aref step i)))
            (unless (eq (car s) :hint)
              (dolist (v (reads s)) (incf (gethash v uses 0)))
              (when (eq (car s) :leave) (dolist (e (third s)) (incf (gethash (cdr e) uses 0)))))))
        (dolist (v finals) (incf (gethash v uses 0)))
        (let ((ready (loop for i below n when (= (aref waits i) 0) collect i)) (now 0) (out nil) (count 0))
          (labels ((ends (i)
                   ;; how many values more are alive after I
                   (let ((s (aref step i)))
                     (if (eq (car s) :hint)
                         0
                         (- (if (and (eq (car s) :let) (not (member (second s) finals))) 1 0)
                            (loop for v in (reads s) count (and (gethash v maker) (eql (gethash v uses) 1) (not (member v finals))))))))
                 (best (pipe)
                   (let ((b nil))
                     (dolist (i ready b)
                       (when (and (eq (aref pipes i) pipe) (<= (aref from i) now)
                                  (or (< alive most) (<= (ends i) 0))
                                  ;; a hint reaches so far and no farther
                                  (or (not (eq (car (aref step i)) :hint)) (<= (- n count) 200))
                                  (or (null b) (> (aref height i) (aref height b)) (and (= (aref height i) (aref height b)) (< i b))))
                         (setq b i)))))
                 (put (i)
                   (incf alive (ends i))
                   (let ((s (aref step i)))
                     (unless (eq (car s) :hint)
                       (dolist (v (reads s)) (decf (gethash v uses)))
                       (when (eq (car s) :leave) (dolist (e (third s)) (decf (gethash (cdr e) uses))))))
                   (push (aref step i) out) (incf count)
                   (setq ready (remove i ready))
                   (loop for (j . c) in (aref after i)
                         do (setf (aref from j) (max (aref from j) (+ now c)))
                            (when (= (decf (aref waits j)) 0) (push j ready)))))
            (loop while ready
                  do (let ((e (best :even)) (o (best :odd)))
                       (when (and (not (or e o)) (>= alive most))
                         ;; nothing ends a value: on in the old order
                         (let ((i (reduce #'min ready)))
                           (setq now (max now (aref from i)))
                           (if (eq (aref pipes i) :even) (setq e i) (setq o i))))
                       (cond ((and e o)
                              ;; the pair needs an even place
                              (when (oddp count)
                                (let ((last (first out)))
                                  (if (eq (cond ((eq (car last) :idle) (second last)) ((eq (car last) :hint) :odd) (t (isa.spu:spu-insn-pipe (car (item last))))) :even)
                                      (push '(:idle :odd) out)
                                      (setq out (list* last '(:idle :even) (rest out)))))
                                (incf count))
                              (put e) (put o))
                             (e (put e))
                             (o (put o)))
                       (setq now (if (or e o) (1+ now)
                                     (max (1+ now) (reduce #'min (or (mapcar (lambda (i) (aref from i)) ready) (list 0))))))))
            (nreverse out))))))

  (defun spu-facts-effect (name) (car (spu-facts name)))

  (defvar *spu-lend* t)

  (defun spu-tidy (items kept &key hint read-only (most 40) (share t))
    "ITEMS, instructions in order, as fewer that leave the same in the registers for which KEPT holds, in memory and at
     each way out -> the items in order (SPU-ORDERED), with HINT, an item, among them; the parts out of line (*SPU-COLD*)
     get the moves of their way out. For the kept names READ-ONLY, that nothing but the instruction after ITEMS reads,
     no copy is made: the second value says which register has each, ((name . register) ...). The third is the
     number of temporaries. MOST: SPU-ORDERED's, nil to leave the instructions in
     their order. Without SHARE each use of a constant from the pool has a load of its own"
    (let ((n 0) (items-of (make-array (+ (* 5 (length items)) 256) :initial-element nil)) ; a value: (:in name), or its item
          (now (make-hash-table :test 'equal)) (firsts (make-hash-table :test 'equal)) (known (make-hash-table :test 'equal)) (tested nil)
          (steps nil) (late nil) (copy (second (spu-move-plan))))
      (labels ((new (x) (setf (aref items-of n) x) (prog1 n (incf n)))
               (first-of (name) (or (gethash name firsts) (setf (gethash name firsts) (new (list :in name)))))
               (held (name)
                 (cond ((not (spu-pooled-p name)) (or (gethash name now) (setf (gethash name now) (first-of name))))
                       ;; one load for all, at the begin, or one for each use, before it
                       ((and share (gethash name now)))
                       (t (let ((v (new (spu-pool-load name)))) (if share (push (list :let v) late) (push (list :let v) steps)) (setf (gethash name now) v)))))
               (constant-of (v)
                 (let* ((x (aref items-of v)) (name (if (eq (car x) :in) (second x) (spu-pooled x))))
                   (and (consp name) (eq (car name) :constant) (second name))))
               (changed ()
                 (let ((out nil))
                   (maphash (lambda (name v)
                              (when (and (funcall kept name) (not (equal (aref items-of v) (list :in name)))) (push (cons name v) out)))
                            now)
                   out))
               (operands (item dest)
                 (loop for (f . v) in (cdr item)
                       unless (eq f dest) collect (cons f (if (or (integerp v) (spu-label-p v)) v (list :value (held v)))))))
        ;; forwards: each item over values
        (dolist (item items)
          (destructuring-bind (effect . dest) (spu-facts (car item))
            (case (car effect)
              ((:store :store-at :store-abs) (push (list :do (cons (car item) (operands item nil))) steps))
              ((:branch-if-nonzero :branch-if-zero)
               (let ((x (cons (car item) (operands item nil))))
                 ;; the same test again does not leave
                 (unless (member x tested :test (lambda (a b) (and (eq (car a) (car b)) (equal (assoc (second effect) (cdr a)) (assoc (second effect) (cdr b))))))
                   (push x tested)
                   (push (list :leave x (changed)) steps))))
              ((:branch :jump) (error "SPU-TIDY: ~S ends a piece" item))
              (t (let* ((ops (operands item dest)) (key (cons (car item) ops)) (to (cdr (assoc dest (cdr item)))) (vals (mapcar #'cdr ops))
                        (v (cond ((and (eq (car item) copy) (= (length vals) 2) (equal (first vals) (second vals))) (second (first vals)))
                                 ((and (null effect) (gethash key known)))
                                 (t (let ((v (new key))) (unless effect (setf (gethash key known) v)) (push (list :let v) steps) v)))))
                   (setf (gethash to now) v))))))
        (loop for (name . nil) in (changed) do (first-of name))
        ;; what is one gather of two registers, the last first
        (let* ((plan (spu-gather-plan)) (dests (mapcar (lambda (l) (second (second l))) (nthcdr 4 plan))) (params (getf (spu-tile (second plan)) :params)))
          (let ((before nil))                ; ((step load ...) ...)
            (dolist (step steps)
              (when (eq (car step) :let)
                (let ((g (spu-regather (second step) items-of #'constant-of)))
                  (when g
                    (destructuring-bind (a b control) g
                      (setf (aref items-of (second step))
                            (cons (second plan)
                                  (loop for p in params for d in dests
                                        collect (cons p (list :value
                                                          (ecase d
                                                            (a a) (b b)
                                                            (c (let ((name (spu-constant control)))
                                                                 (if (or share (not (spu-pooled-p name)))
                                                                     (held name)
                                                                     (let ((v (new (spu-pool-load name)))) (push (list step (list :let v)) before) v)))))))))))))))
            (when before
              ;; (STEPS is last first: what goes before a step stands behind it)
              (setq steps (loop for step in steps append (cons step (rest (assoc step before :test #'eq))))))))
        (setq steps (append steps late))
        ;; what is read at all, then in the best order
        (let ((read (make-array n :initial-element nil)))
          (flet ((mark (x) (loop for (nil . o) in (cdr x) when (and (consp o) (eq (car o) :value)) do (setf (aref read (second o)) t))))
            (loop for (nil . v) in (changed) do (setf (aref read v) t))
            (dolist (step steps)
              (ecase (first step)
                (:let (when (aref read (second step)) (mark (aref items-of (second step)))))
                (:do (mark (second step)))
                (:leave (mark (second step)) (loop for (nil . v) in (third step) do (setf (aref read v) t))))))
          (setq steps (remove-if (lambda (s) (and (eq (first s) :let) (not (aref read (second s))))) steps)))
        (setq steps (append (and hint (list (list :hint hint))) (reverse steps)))
        (when most
          (setq steps (spu-ordered steps items-of
                                   (lambda (v) (let* ((x (aref items-of v)) (name (if (eq (car x) :in) (second x) (spu-pooled x)))) (and (consp name) (eq (car name) :place-of))))
                                   (mapcar #'cdr (changed)) most)))
        (setq steps (reverse steps))
        ;; backwards: what is read, and where last
        (let* ((end (length steps)) (last (make-array n :initial-element -1)) (final (changed)) (at end) (code nil)
               (lent nil) (reg (make-array n :initial-element nil)) (made (make-array n :initial-element -1)) (free nil) (temps 0))
          (labels ((need (v p) (setf (aref last v) (max p (aref last v))))
                   (need-operands (x p) (loop for (nil . o) in (cdr x) when (and (consp o) (eq (car o) :value)) do (need (second o) p))))
            (loop for (nil . v) in final do (need v end))
            (dolist (step steps)
              (decf at)
              (ecase (first step)
                (:let (let ((v (second step))) (when (>= (aref last v) 0) (setf (aref made v) at) (need-operands (aref items-of v) at))))
                ((:idle :hint) nil)
                (:do (need-operands (second step) at))
                (:leave (need-operands (second step) at)
                        ;; a register that has not changed yet here has its old value where the way out goes
                        (loop for (name . nil) in final do (need (or (cdr (assoc name (third step) :test #'equal)) (first-of name)) at)))))
            ;; a value that a kept register ends with is made in it, unless its old value is still read later
            (dotimes (v n) (when (eq (car (aref items-of v)) :in) (setf (aref reg v) (second (aref items-of v)))))
            (loop for (name . v) in final
                  do (let ((old (find-if (lambda (o) (equal (aref items-of o) (list :in name))) (loop for o below n collect o))))
                       (when (and (null (aref reg v)) (or (null old) (<= (aref last old) (aref made v)))) (setf (aref reg v) name))))
            ;; forwards again: registers by last use
            (setq at -1)
            (let ((held nil) (*spu-code* nil) (elsewhere nil) (holds (make-hash-table :test 'equal)))
              (labels ((check (v)
                         ;; the code as it is written, held to what it is written from
                         (let ((r (aref reg v)))
                           (unless (eql (gethash r holds (and (eq (car (aref items-of v)) :in) v)) v)
                             (error "SPU-TIDY: ~S should hold value ~D, ~S, and holds ~S" r v (aref items-of v) (gethash r holds)))))
                       (check-all (x) (loop for (nil . o) in (cdr x) when (and (consp o) (eq (car o) :value)) do (check (second o))))
                       (name (o) (if (and (consp o) (eq (car o) :value)) (aref reg (second o)) o))
                       (item (x) (cons (car x) (loop for (f . o) in (cdr x) collect (cons f (name o)))))
                       (let-go ()
                         (setq held (remove-if (lambda (v) (when (<= (aref last v) at)
                                                             (if (member (aref reg v) lent :test #'equal)
                                                                 (setq lent (remove (aref reg v) lent :test #'equal))
                                                                 (push (aref reg v) free))
                                                             t))
                                               held)))
                       (lend (v)
                         ;; a kept register whose old value nobody reads any more, and whose new one is made only after V's end
                         (loop for (name . f) in final
                               do (let ((old (gethash name firsts)))
                                    (when (and (equal (aref reg f) name) (< (aref last old) at) (>= (aref made f) (aref last v)) (/= f v)
                                               (not (member name lent :test #'equal)))
                                      (push name lent)
                                      (return name)))))
                       (moves (map) (loop for (name . v) in map unless (equal (aref reg v) name) collect (cons name (aref reg v)))))
                (dolist (step (reverse steps))
                  (incf at)
                  (ecase (first step)
                    (:let (let ((v (second step)))
                            (when (>= (aref last v) 0)
                              (check-all (aref items-of v))
                              (let-go)
                              (unless (aref reg v)
                                (setf (aref reg v) (or (pop free) (and *spu-lend* (lend v)) (prog1 (list :temp temps) (incf temps))))
                                (push v held))
                              (let* ((x (item (aref items-of v))) (tied (assoc :tied (cdr x))))
                                (when (and tied (not (equal (cdr tied) (aref reg v))))
                                  (spu-move (aref reg v) (cdr tied))
                                  (setf (cdr tied) (aref reg v)))
                                (setf (gethash (aref reg v) holds) v)
                                (push (list* (car x) (cons (cdr (spu-facts (car x))) (aref reg v)) (cdr x)) *spu-code*)))))
                    (:idle (push step *spu-code*))
                    (:hint (push (second step) *spu-code*))
                    (:do (check-all (second step)) (push (item (second step)) *spu-code*))
                    (:leave
                     (check-all (second step))
                     (loop for (name . nil) in final do (check (or (cdr (assoc name (third step) :test #'equal)) (first-of name))))
                     (let* ((x (item (second step))) (label (cdr (find-if #'spu-label-p (cdr x) :key #'cdr))) (map (moves (third step))))
                       (push x *spu-code*)
                       (when map
                         (let ((part (or (find label *spu-cold* :key (lambda (c) (car (car (last c)))) :test #'equal)
                                         (error "SPU-TIDY: no part out of line at ~S" label)))
                               (extra (let ((*spu-code* nil)) (spu-moves map) *spu-code*)))
                           (setf *spu-cold* (substitute (append (butlast part) extra (last part)) part *spu-cold* :test #'eq))))))))
                (loop for (nil . v) in final do (check v))
                (let ((moves (moves final)))
                  (flet ((read-only-p (m) (member (car m) read-only)))
                    (setq elsewhere (remove-if-not #'read-only-p moves))
                    (let ((moves (remove-if #'read-only-p moves)))
                      (spu-moves moves)
                      ;; a register that one of those moves has just written has it under its new name
                      (setq elsewhere (mapcar (lambda (e) (cons (car e) (or (car (rassoc (cdr e) moves :test #'equal)) (cdr e)))) elsewhere)))))
                (setq code (reverse *spu-code*)))
              (values code elsewhere temps)))))))

  (defun spu-hinted (items)
    "ITEMS, the instructions of a piece in order, with a hint for the branch to a label that ends it: before it by
     SPU-HINT-LEAD instructions, or first when the piece is shorter"
    (let* ((at (position-if (lambda (i) (and (cdr i) (member (car (car (spu-facts (car i)))) '(:branch :branch-if-nonzero :branch-if-zero)))) items :from-end t))
           (target (and at (cdr (find-if #'spu-label-p (cdr (nth at items)) :key #'cdr)))))
      (if (null target)
          items
          (let* ((label (spu-label)) (start (or (position-if #'cdr items) 0)) (from (max start (- at (spu-hint-lead)))))
            (append (subseq items 0 from) (list (list :hint label target)) (subseq items from at) (list (list label)) (nthcdr at items))))))

  (defun spu-program-end ()
    "the parts out of line after the program"
    (dolist (c (reverse *spu-cold*)) (setq *spu-code* (append c *spu-code*)))
    (setq *spu-cold* nil)
    *spu-code*))
