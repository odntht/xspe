;;;; satcore.lisp - the prover's and-inverter graph and CDCL solver, in the static subset.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; prove.lisp bit-blasts expressions into one and-inverter graph (AIG): two-input AND gates with
;;;; edges that can be negated, structurally hashed, constants folded. Then it asks whether a
;;;; literal can be true. The answer comes from CDCL on the Tseitin clauses of the literal's cone
;;;; [TSEITIN70]: first-UIP clause learning [GRASP99], two watched literals and VSIDS [CHAFF01] on a
;;;; binary heap [MINISAT03], phase saving [PIPATSRISAWAT07] and Luby restarts [LUBY93], under a
;;;; budget of conflicts. The steps are those of ucas 7677671a src/sat.c [UCAS], without its
;;;; certificates, in the same order, so that one question gets the same model each time.
;;;;
;;;; A literal is 2 * node + negated. Node 0 is the constant false: literal 0 is false and literal 1
;;;; is true. There is one graph. AIG-RESET starts the next one.
;;;;
;;;; This file is an engine (docs/ctil.md, "Engines"). ctil lowers the entries (AIG-...) to C and
;;;; runs that C in their place; ECL runs this Lisp. Entries take and give integers only, so
;;;; prove.lisp gives AIG-SAT's keywords and AIG-STATS's list.
;;;;
;;;; A watch list is a list of cells with a last cell, in place of ucas's array: a cell that moves
;;;; goes to the end of its new list, and the cells that stay keep their order, as the array does.
;;;; Clause C has cells 2C + 2 and 2C + 3, side by side, each with the literal that the other one
;;;; watches: when that is true, so is the clause, and it is not read. Its first two literals may
;;;; then be in the other order than after a read; each read puts them in order before use.
;;;;
;;;; When the learnt clauses come near the capacities of clauses or of literals, SATK-REDUCE deletes
;;;; about half of those that can go, the clauses of highest LBD [GLUCOSE09] first, and compacts the
;;;; arena (the reduction of the clause database [MINISAT03]). The clauses of the cone, the binary
;;;; ones, those of LBD 2 or less and the reasons of the trail stay; the binary ones and those of LBD
;;;; 2 or less can go only when they alone fill half of the room. A learnt clause follows from the
;;;; others, so a deletion never changes an answer; a question that never comes near the capacities
;;;; never reduces, and gets the same model as before. AIG-LIMIT makes the capacities of the learnt
;;;; clauses smaller, so that a test can make the solver reduce on a small question.
;;;;
;;;; When the graph cannot go on, AIG-FAILED gives the cause and AIG-SOLVE answers +SAT-FAILED+.
;;;; The causes are a literal of no node of the graph (+SAT-BAD-LITERAL+) and a capacity that is
;;;; full (+SAT-FULL-...+). A full capacity never gives :UNSAT. AIG-RESET clears the cause.

(in-package :isel)

;;; ---- capacities ---------------------------------------------------------------------------

;; Measured on the PPU plans' proofs (prove-ppu-x86, 478 questions): at most 77147 nodes, 352407
;; clauses and 14973921 literals of clauses (the learnt clauses of one question at the budget of
;; 200000 conflicts, which keeps them all). The SPU's single-precision FA, FS, FMA, FMS and FNMS
;; (isel_spux86, isel_spux86f: the TwoSum and exact-product cases on 4 lanes, the FPSCR's flags) need
;; more than 262144 nodes and more than 1048576 clauses, and fit 1048576 and 4194304. A full
;; capacity makes the question :UNKNOWN, and prove.lisp says so on stderr.
(defconstant +sat-nodes+ 1048576 "nodes of the graph, node 0 included: the solver's variables")
(defconstant +sat-vars1+ (+ +sat-nodes+ 1) "a learnt clause, and the levels")
(defconstant +sat-lits+ (* 2 +sat-nodes+) "literals: the heads of the watch lists")
(defconstant +sat-table+ (* 2 +sat-nodes+) "slots of the node table at most: a power of two")
(defconstant +sat-clauses+ 4194304 "the clauses of one AIG-SOLVE: the cone's and the learnt")
(defconstant +sat-arena+ 33554432 "the literals of those clauses")
(defconstant +sat-cells+ (* 4 (+ +sat-clauses+ core::+par-workers-max+ 1))
  "the words of the watch cells: two cells a clause, and cells 0 and 1 of each instance (+SAT-INSTS+)")
(defconstant +sat-lbds+ 64 "the LBD classes of SATK-REDUCE: an LBD of 63 or more is in class 63")

;;; ---- codes ----------------------------------------------------------------------------------

;; what AIG-SOLVE answers
(defconstant +sat-unsat+ 0)
(defconstant +sat-sat+ 1 "the model is kept for AIG-VALUE")
(defconstant +sat-unknown+ 2 "the budget of conflicts is spent")
(defconstant +sat-failed+ 3 "AIG-FAILED gives the cause")

;; why the graph cannot go on (AIG-FAILED)
(defconstant +sat-bad-literal+ 1 "a literal of no node of the graph")
(defconstant +sat-full-nodes+ 2 "+SAT-NODES+")
(defconstant +sat-full-clauses+ 3 "+SAT-CLAUSES+")
(defconstant +sat-full-arena+ 4 "+SAT-ARENA+")
(defconstant +sat-bad-model+ 5 "the model does not make the goal true: an error of this file")
(defconstant +sat-full-lane+ 6 "a lane's room (AIG-LANES-CARVE): the question is instance 0's to answer")
(defconstant +sat-no-lane+ 7 "no such lane, or the graph has more nodes than at the carve")

(defconstant +sat-free+ 2 "the value of a variable that has none")

;;; ---- the instances ------------------------------------------------------------------------

;; One graph, and solvers on it: instance 0, the one AIG-SOLVE and AIG-VALUE use, and lanes
;; (instances 1 to AIG-LANES-CARVE's count, at most +PAR-WORKERS-MAX+: one for each thread of
;; ctil's pool), so that a batch of questions on one graph runs on more threads, one solver each.
;; The store keeps the capacities above, and no other: AIG-LANES-CARVE cuts the lanes' rooms out of
;; it, from the graph that they solve on and the count of lanes. Instance 0's arrays start at 0
;; (SATX: each instance's base of each kind of array); a lane's per-node arrays start past
;; instance 0's model, at the graph's nodes. Between two solves an instance keeps only its model,
;; so a lane's room is instance 0's dead room, and instance 0's next solve takes it back.
;;
;; A lane solves with instance 0's capacities (its learnt clauses reduced at the same points), so
;; its answer, model and counts are instance 0's, by construction. When its own room is too small
;; for that, the solve ends with +SAT-FULL-LANE+: the question is to be asked of instance 0. Only
;; that depends on the room, never an answer. A lane's model holds while the graph has the nodes
;; of the carve; instance 0's full capacity fails the graph, as it always did, a lane's only the
;; lane's solve (AIG-FAILED-ON).
(defconstant +sat-insts+ (+ core::+par-workers-max+ 1) "instance 0 and a lane for each thread of the pool")
(defconstant +sati-lbds+ (* +sat-insts+ +sat-lbds+) "LBDN of each instance")
(deftype sat-inst () `(integer 0 ,(- +sat-insts+ 1)))

;;; ---- the store ----------------------------------------------------------------------------

(defstore satg *satg*
  (failed) (started)                    ; STARTED: 1 after the first AIG-RESET
  ;; the graph
  (n) (hcap) (hstamp)
  (f0 +sat-nodes+) (f1 +sat-nodes+)     ; a node's operands; an input's are 0 and 0
  (table +sat-table+) (table-at +sat-table+)      ; node + 1, when TABLE-AT is HSTAMP
  (lim-cl) (lim-ar)                     ; AIG-LIMIT's room for learnt clauses; 0: the store's
  ;; each instance's (SATX): a counter in element INST, an array in its region
  (sfail +sat-insts+)                   ; a lane's cause of failure in its last solve
  ;; each instance's bases: of the per-node arrays (VAL ... STACK), of TLIM, LEARNT and LSTAMP, of
  ;; WHEAD and WTAIL, of the clauses, of AR, of the watch cells, of LBDN; a lane's room of nodes,
  ;; clauses and literals of clauses (0 for instance 0: the store's), the graph's nodes at the carve
  (bn +sat-insts+) (bv +sat-insts+) (bl +sat-insts+) (bc +sat-insts+) (ba +sat-insts+)
  (bw +sat-insts+) (bb +sat-insts+) (rn +sat-insts+) (rc +sat-insts+) (ra +sat-insts+)
  (carved) (carve-n)                    ; the lanes of the carve, and the graph's nodes then
  ;; the last model: a value per node, for the first NVAL nodes
  (model +sat-insts+) (nval +sat-insts+) (val +sat-nodes+ (unsigned-byte 8))
  (conflicts +sat-insts+ (unsigned-byte 64)) (decisions +sat-insts+ (unsigned-byte 64))
  ;; the solver of one solve, for its NV variables
  (nv +sat-insts+) (unsat +sat-insts+)
  (as +sat-nodes+ (unsigned-byte 8))   ; 0, 1 or +SAT-FREE+
  (lev +sat-nodes+) (rsn +sat-nodes+) ; level; reason clause + 1, or 0
  (phase +sat-nodes+ (unsigned-byte 8))
  (act +sat-nodes+ double-float) (inc +sat-insts+ double-float)
  (heap +sat-nodes+) (hpos +sat-nodes+) (nheap +sat-insts+)   ; HPOS: place in HEAP + 1, or 0
  (trail +sat-nodes+) (ntrail +sat-insts+) (qhead +sat-insts+)
  (tlim +sat-vars1+) (nlev +sat-insts+)
  (seen +sat-nodes+ (unsigned-byte 8)) (in +sat-nodes+ (unsigned-byte 8)) (stack +sat-nodes+)
  (learnt +sat-vars1+) (bt +sat-insts+) ; a clause to add; the level ANALYZE goes back to
  ;; clauses: their literals in AR from CST, CLEN of them
  (ncl +sat-insts+) (nar +sat-insts+)
  (cst +sat-clauses+) (clen +sat-clauses+) (ar +sat-arena+)
  ;; the clause database's reduction: the cone's clauses (NORIG) and literals (NORAR), the learnt
  ;; after them; the capacities of this solve (CAP-CL, CAP-AR) and the use that starts a reduction
  ;; (RED-CL, RED-AR); a learnt clause's LBD; a clause's place after a reduction + 1, or a mark
  (norig +sat-insts+) (norar +sat-insts+) (cap-cl +sat-insts+) (cap-ar +sat-insts+)
  (red-cl +sat-insts+) (red-ar +sat-insts+) (reductions +sat-insts+)
  (lbd +sat-clauses+) (cmap +sat-clauses+) (lbdn +sati-lbds+)
  (lstamp +sat-vars1+)                  ; 1: a level SATK-LBD has met in the clause
  ;; the watch lists: per literal, the clauses that watch its negation
  (whead +sat-lits+) (wtail +sat-lits+)
  (wcell +sat-cells+)                   ; two words a cell: its link (0 ends a list), the other watch
  ;; AIG-CONE-HASH's walk (prove.lisp's memo), kept until the next: a node's number in it, 0 when not met;
  ;; the nodes in the walk's order, from 1; how many; the goal's sign
  (kid +sat-nodes+) (kord +sat-nodes+) (ksize) (ksign))

(defmacro satg (slot &optional (index nil index-p))
  "the store's counter SLOT, or element INDEX of its array SLOT: the graph's"
  (let ((reader (intern (format nil "SATG-~A" slot) :isel)))
    (if index-p `(aref (,reader *satg*) ,index) `(,reader *satg*))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *sat-inst-bases*
    '((val . bn) (as . bn) (lev . bn) (rsn . bn) (phase . bn) (act . bn) (heap . bn) (hpos . bn)
      (trail . bn) (seen . bn) (in . bn) (stack . bn) (tlim . bv) (learnt . bv) (lstamp . bv)
      (whead . bl) (wtail . bl) (cst . bc) (clen . bc) (lbd . bc) (cmap . bc) (ar . ba)
      (wcell . bw) (lbdn . bb))
    "the base of each array of an instance"))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun %satx-form (inst slot index index-p hoisted)
    "SATX's form; HOISTED ((base . variable) ...): the bases of INST that a WITH-SAT-BASES holds in variables"
    (let ((reader (intern (format nil "SATG-~A" slot) :isel)))
      (if index-p
          (let ((base (or (cdr (assoc slot *sat-inst-bases* :test #'string=))
                          (error "SATX: ~S is not an array of an instance" slot))))
            `(aref (,reader *satg*) (+ ,(or (cdr (assoc base hoisted)) `(satg ,base ,inst)) ,index)))
          `(aref (,reader *satg*) ,inst))))

  (defparameter *sat-inline-bases*
    '((satk-lval bn) (satk-assign bn) (satk-act-less bn) (satk-append bl bw) (satk-eval bn) (satk-watch bl bw))
    "the bases that the inline helpers read")

  (defun %sat-bases-of (form)
    "the bases that FORM's SATX forms and inline helpers read"
    (let ((out nil))
      (labels ((walk (f)
                 (when (consp f)
                   (cond ((and (eq (car f) 'satx) (consp (cdr f)) (consp (cddr f)) (consp (cdddr f)))
                          (pushnew (cdr (assoc (third f) *sat-inst-bases* :test #'string=)) out))
                         ((assoc (car f) *sat-inline-bases*)
                          (dolist (b (cdr (assoc (car f) *sat-inline-bases*))) (pushnew b out))))
                   (loop for x on f while (consp x) do (walk (car x))))))
        (walk form))
      (remove nil (reverse out)))))

(defmacro satx (inst slot &optional (index nil index-p))
  "the counter SLOT of instance INST, or element INDEX of its array SLOT (from INST's base)"
  (%satx-form inst slot index index-p nil))

(defmacro with-sat-bases ((si) &body body)
  "BODY with the bases of instance SI that it reads in variables, read once: the arrays' stores do
   not make the C read them again (a hot function's loops)"
  (let* ((bases (%sat-bases-of body))
         (vars (mapcar (lambda (b) (cons b (intern (format nil "%B-~A" b) :isel))) bases)))
    `(let ,(mapcar (lambda (bv) `(,(cdr bv) (satg ,(car bv) ,si))) vars)
       (declare (type u32 ,@(mapcar #'cdr vars)))
       (macrolet ((satx (inst slot &optional (index nil index-p))
                    (%satx-form inst slot index index-p (if (eq inst ',si) ',vars nil))))
         ,@body))))

(defun satk-fail (why)
  "the graph cannot go on, because of WHY; the first cause is kept"
  (declare (type u32 why))
  (when (= (satg failed) 0) (setf (satg failed) why))
  0)

(defun satk-sfail (si why)
  "the solve of instance SI cannot go on, because of WHY: instance 0's fails the graph, a lane's itself"
  (declare (type sat-inst si) (type u32 why))
  (if (= si 0)
      (satk-fail why)
      (progn (when (= (satx si sfail) 0) (setf (satx si sfail) why)) 0)))

(defun satk-bad (si)
  "0, or why the solve of instance SI cannot go on"
  (declare (type sat-inst si))
  (if (= si 0) (satg failed) (satx si sfail)))

(defun satk-room-nodes (si) (declare (type sat-inst si)) (if (= si 0) +sat-nodes+ (satg rn si)))
(defun satk-room-clauses (si) (declare (type sat-inst si)) (if (= si 0) +sat-clauses+ (satg rc si)))
(defun satk-room-arena (si) (declare (type sat-inst si)) (if (= si 0) +sat-arena+ (satg ra si)))

(defun satk-lit-ok (l)
  "1 when L is a literal of a node of the graph, else 0 (the graph then fails)"
  (declare (type u32 l))
  (if (and (= (satg started) 1) (< (ash l -1) (satg n)))
      1
      (satk-fail +sat-bad-literal+)))

;;; ---- the graph ----------------------------------------------------------------------------

(defun satk-new-stamp ()
  "a stamp no slot of the node table has: every slot is then empty"
  (when (= (satg hstamp) #xFFFFFFFF)
    (dotimes (i +sat-table+) (setf (satg table-at i) 0))
    (setf (satg hstamp) 0))
  (setf (satg hstamp) (+ (satg hstamp) 1))
  0)

(defun satk-reset ()
  (setf (satg started) 1 (satg failed) 0 (satg n) 1 (satg hcap) 4096 (satg f0 0) 0 (satg f1 0) 0)
  ;; every instance's model was of the graph before
  (dotimes (u +sat-insts+) (setf (satx u model) 0 (satx u nval) 0))
  (satk-new-stamp))

(defun satk-node-new (a b)
  "the node of operands A and B, a new one; 0 when the graph is full"
  (declare (type u32 a b))
  (let ((n (satg n)))
    (declare (type u32 n))
    (if (>= n +sat-nodes+)
        (satk-fail +sat-full-nodes+)
        (progn
          (setf (satg f0 n) a (satg f1 n) b (satg n) (+ n 1))
          n))))

(defun satk-slot (a b)
  (declare (type u32 a b))
  (logand (+ (logand (* a #x9e3779b1) #xFFFFFFFF) (logand (* b #x85ebca6b) #xFFFFFFFF)) (- (satg hcap) 1)))

(defun satk-put (nd)
  "node ND into the first empty slot from its own"
  (declare (type u32 nd))
  (let ((k (satk-slot (satg f0 nd) (satg f1 nd))))
    (declare (type u32 k))
    (loop while (= (satg table-at k) (satg hstamp)) do (setq k (logand (+ k 1) (- (satg hcap) 1))))
    (setf (satg table k) (+ nd 1) (satg table-at k) (satg hstamp))
    k))

(defun satk-rehash ()
  "the node table at twice its slots"
  (setf (satg hcap) (* 2 (satg hcap)))
  (satk-new-stamp)
  (loop for i from 1 below (satg n)
        do (when (or (/= (satg f0 i) 0) (/= (satg f1 i) 0)) (satk-put i)))
  0)

(defun satk-and (a b)
  (declare (type u32 a b))
  (block gate
    (when (> a b) (let ((x a)) (declare (type u32 x)) (setq a b b x)))
    (when (or (= a 0) (= a (logxor b 1))) (return-from gate 0))
    (when (or (= a 1) (= a b)) (return-from gate b))
    (when (and (>= (* 2 (satg n)) (satg hcap)) (< (satg hcap) +sat-table+)) (satk-rehash))
    (let ((k (satk-slot a b)))
      (declare (type u32 k))
      (loop while (= (satg table-at k) (satg hstamp))
            do (let ((nd (- (satg table k) 1)))
                 (declare (type u32 nd))
                 (when (and (= (satg f0 nd) a) (= (satg f1 nd) b)) (return-from gate (* 2 nd)))
                 (setq k (logand (+ k 1) (- (satg hcap) 1)))))
      (let ((nd (satk-node-new a b)))
        (declare (type u32 nd))
        (when (/= nd 0)
          (setf (satg table k) (+ nd 1) (satg table-at k) (satg hstamp)))
        (* 2 nd)))))

(defun satk-or (a b)
  (declare (type u32 a b))
  (logxor 1 (satk-and (logxor a 1) (logxor b 1))))

(defun satk-xor (a b)
  (declare (type u32 a b))
  (cond ((= a 0) b)
        ((= b 0) a)
        ((= a 1) (logxor b 1))
        ((= b 1) (logxor a 1))
        ((= a b) 0)
        ((= a (logxor b 1)) 1)
        (t (let ((x (satk-and a (logxor b 1))))
             (declare (type u32 x))
             (satk-or x (satk-and (logxor a 1) b))))))

(defun satk-mux (s x y)
  (declare (type u32 s x y))
  (cond ((or (= s 1) (= x y)) x)
        ((= s 0) y)
        (t (let ((p (satk-and s x)))
             (declare (type u32 p))
             (satk-or p (satk-and (logxor s 1) y))))))

(defmacro satk-eval (si l)
  "L's value in the model (inline: WITH-SAT-BASES)"
  (let ((lv (gensym "L")))
    `(let ((,lv ,l))
       (declare (type u32 ,lv))
       (logxor (satx ,si val (ash ,lv -1)) (logand ,lv 1)))))

(defun satk-model-to (si end)
  "the model over nodes NVAL to END - 1: an input's value from the solver (0 past it), a gate's
   from its operands (a node's operands come before it)"
  (declare (type sat-inst si) (type u32 end))
  (with-sat-bases (si)
    (loop for i from (satx si nval) below end
          do (setf (satx si val i)
                   (cond ((= i 0) 0)
                         ((and (= (satg f0 i) 0) (= (satg f1 i) 0))
                          (if (and (< i (satx si nv)) (= (satx si as i) 1)) 1 0))
                         (t (logand (satk-eval si (satg f0 i)) (satk-eval si (satg f1 i)))))))
    (setf (satx si nval) end)
    0))

;;; ---- the solver ---------------------------------------------------------------------------

(defmacro satk-lval (si l)
  "0 or 1, L's value; +SAT-FREE+ when its variable has none (inline: WITH-SAT-BASES)"
  (let ((lv (gensym "L")) (a (gensym "A")))
    `(let* ((,lv ,l) (,a (satx ,si as (ash ,lv -1))))
       (declare (type u32 ,lv ,a))
       (if (= ,a +sat-free+) ,a (logxor ,a (logand ,lv 1))))))

(defmacro satk-append (si l cell)
  "CELL at the end of literal L's watch list (inline: WITH-SAT-BASES)"
  (let ((lv (gensym "L")) (c (gensym "CELL")))
    `(let ((,lv ,l) (,c ,cell))
       (declare (type u32 ,lv ,c))
       (setf (satx ,si wcell (* 2 ,c)) 0)
       (if (= (satx ,si wtail ,lv) 0)
           (setf (satx ,si whead ,lv) ,c)
           (setf (satx ,si wcell (* 2 (satx ,si wtail ,lv))) ,c))
       (setf (satx ,si wtail ,lv) ,c)
       0)))

(defmacro satk-watch (si c x y)
  "clause C on the watch lists of its literals X and Y (inline: WITH-SAT-BASES)"
  (let ((xv (gensym "X")) (yv (gensym "Y")) (cell (gensym "CELL")))
    `(let ((,xv ,x) (,yv ,y) (,cell (+ (* 2 ,c) 2)))
       (declare (type u32 ,xv ,yv ,cell))
       (setf (satx ,si wcell (+ (* 2 ,cell) 1)) ,yv (satx ,si wcell (+ (* 2 ,cell) 3)) ,xv)
       (satk-append ,si (logxor ,xv 1) ,cell)
       (satk-append ,si (logxor ,yv 1) (+ ,cell 1)))))

(defmacro satk-act-less (si u v)
  "T when variable U has less activity than V (inline: WITH-SAT-BASES)"
  `(< (satx ,si act ,u) (satx ,si act ,v)))

(defun satk-hup (si i)
  (declare (type sat-inst si) (type u32 i))
  (with-sat-bases (si)
    (let ((v (satx si heap i)))
      (declare (type u32 v))
      (loop while (and (> i 0) (satk-act-less si (satx si heap (ash (- i 1) -1)) v))
            do (let ((up (ash (- i 1) -1)))
                 (declare (type u32 up))
                 (setf (satx si heap i) (satx si heap up) (satx si hpos (satx si heap i)) (+ i 1))
                 (setq i up)))
      (setf (satx si heap i) v (satx si hpos v) (+ i 1))
      0)))

(defun satk-hdown (si i)
  (declare (type sat-inst si) (type u32 i))
  (with-sat-bases (si)
    (let ((v (satx si heap i)) (more t))
      (declare (type u32 v))
      (loop while more
            do (let ((c (+ (* 2 i) 1)))
                 (declare (type u32 c))
                 (if (>= c (satx si nheap))
                     (setq more nil)
                     (progn
                       (when (and (< (+ c 1) (satx si nheap))
                                  (satk-act-less si (satx si heap c) (satx si heap (+ c 1))))
                         (setq c (+ c 1)))
                       (if (not (satk-act-less si v (satx si heap c)))
                           (setq more nil)
                           (progn
                             (setf (satx si heap i) (satx si heap c) (satx si hpos (satx si heap i)) (+ i 1))
                             (setq i c)))))))
      (setf (satx si heap i) v (satx si hpos v) (+ i 1))
      0)))

(defun satk-hpush (si v)
  (declare (type sat-inst si) (type u32 v))
  (with-sat-bases (si)
    (when (= (satx si hpos v) 0)
      (setf (satx si heap (satx si nheap)) v (satx si nheap) (+ (satx si nheap) 1) (satx si hpos v) (satx si nheap))
      (satk-hup si (- (satx si nheap) 1)))
    0))

(defun satk-hpop (si)
  (declare (type sat-inst si))
  (with-sat-bases (si)
    (let ((v (satx si heap 0)))
      (declare (type u32 v))
      (setf (satx si hpos v) 0 (satx si nheap) (- (satx si nheap) 1))
      (when (> (satx si nheap) 0)
        (setf (satx si heap 0) (satx si heap (satx si nheap)) (satx si hpos (satx si heap 0)) 1)
        (satk-hdown si 0))
      v)))

(defun satk-bump (si v)
  (declare (type sat-inst si) (type u32 v))
  (with-sat-bases (si)
    (setf (satx si act v) (+ (satx si act v) (satx si inc)))
    (when (> (satx si act v) 1d100)
      (dotimes (i (satx si nv)) (setf (satx si act i) (* (satx si act i) 1d-100)))
      (setf (satx si inc) (* (satx si inc) 1d-100)))
    (when (/= (satx si hpos v) 0) (satk-hup si (- (satx si hpos v) 1)))
    0))

(defmacro satk-assign (si l reason)
  "literal L true at the level of now, because of clause REASON - 1 (0: a decision or a unit)
   (inline: WITH-SAT-BASES)"
  (let ((lv (gensym "L")) (r (gensym "R")) (v (gensym "V")))
    `(let* ((,lv ,l) (,r ,reason) (,v (ash ,lv -1)))
       (declare (type u32 ,lv ,r ,v))
       (setf (satx ,si as ,v) (logxor 1 (logand ,lv 1)) (satx ,si lev ,v) (satx ,si nlev) (satx ,si rsn ,v) ,r
             (satx ,si trail (satx ,si ntrail)) ,lv (satx ,si ntrail) (+ (satx ,si ntrail) 1))
       0)))

(defun satk-clause (si n)
  "the clause of the first N literals of LEARNT; one of one literal is assigned, not kept"
  (declare (type sat-inst si) (type u32 n))
  (with-sat-bases (si)
    (when (= (satx si unsat) 0)
      (if (= n 1)
          (let ((x (satk-lval si (satx si learnt 0))))
            (declare (type u32 x))
            (cond ((= x 0) (setf (satx si unsat) 1))
                  ((= x +sat-free+) (satk-assign si (satx si learnt 0) 0))))
          (cond ((>= (satx si ncl) (satx si cap-cl)) (satk-sfail si +sat-full-clauses+))
                ((> (+ (satx si nar) n) (satx si cap-ar)) (satk-sfail si +sat-full-arena+))
                ;; a lane's own room, past which instance 0 would still go on
                ((and (/= si 0) (or (>= (satx si ncl) (satg rc si)) (> (+ (satx si nar) n) (satg ra si))))
                 (satk-sfail si +sat-full-lane+))
                (t (let ((c (satx si ncl)) (at (satx si nar)))
                     (declare (type u32 c at))
                     (setf (satx si cst c) at (satx si clen c) n)
                     (dotimes (k n) (setf (satx si ar (+ at k)) (satx si learnt k)))
                     (setf (satx si nar) (+ at n) (satx si ncl) (+ c 1))
                     (satk-watch si c (satx si learnt 0) (satx si learnt 1)))))))
    0))

(defun satk-clause-of (si a b c n)
  "the clause of literals A, B and C, the first N of them"
  (declare (type sat-inst si) (type u32 a b c n))
  (with-sat-bases (si)
    (setf (satx si learnt 0) a (satx si learnt 1) b (satx si learnt 2) c)
    (satk-clause si n)))

(defun satk-propagate (si)
  "the literals the clauses imply, from QHEAD on: -> a clause they make false + 1, or 0"
  (declare (type sat-inst si))
  (with-sat-bases (si)
    (block propagate
      (loop while (< (satx si qhead) (satx si ntrail))
            do (let* ((p (satx si trail (satx si qhead))) (fl (logxor p 1)) (prev 0) (cell (satx si whead p)))
                 (declare (type u32 p fl prev cell))
                 (setf (satx si qhead) (+ (satx si qhead) 1))
                 (loop while (/= cell 0)
                       do (let* ((next (satx si wcell (* 2 cell))) (other (satx si wcell (+ (* 2 cell) 1))) (moved nil))
                            (declare (type u32 next other))
                            (if (= (satk-lval si other) 1)
                                (setq prev cell)
                                (let* ((c (- (ash cell -1) 1)) (at (satx si cst c)) (len (satx si clen c)) (k 2))
                                  (declare (type u32 c at len k))
                                  (setf (satx si ar at) other (satx si ar (+ at 1)) fl)
                                  (loop while (and (< k len) (not moved))
                                        do (if (/= (satk-lval si (satx si ar (+ at k))) 0)
                                               (progn
                                                 ;; the clause watches literal K now: the cell leaves P's
                                                 ;; list for the end of that literal's
                                                 (setf (satx si ar (+ at 1)) (satx si ar (+ at k)) (satx si ar (+ at k)) fl)
                                                 (if (= prev 0)
                                                     (setf (satx si whead p) next)
                                                     (setf (satx si wcell (* 2 prev)) next))
                                                 (when (= (satx si wtail p) cell) (setf (satx si wtail p) prev))
                                                 (setf (satx si wcell (+ (* 2 (logxor cell 1)) 1)) (satx si ar (+ at 1)))
                                                 (satk-append si (logxor (satx si ar (+ at 1)) 1) cell)
                                                 (setq moved t))
                                               (setq k (+ k 1))))
                                  (unless moved
                                    (setq prev cell)
                                    (if (= (satk-lval si other) 0)
                                        (return-from propagate (+ c 1))
                                        (satk-assign si other (+ c 1))))))
                            (setq cell next)))))
      0)))

(defun satk-backtrack (si lev)
  "undo the levels above LEV"
  (declare (type sat-inst si) (type u32 lev))
  (with-sat-bases (si)
    (when (> (satx si nlev) lev)
      (loop while (> (satx si ntrail) (satx si tlim lev))
            do (let* ((l (satx si trail (- (satx si ntrail) 1))) (v (ash l -1)))
                 (declare (type u32 l v))
                 (setf (satx si ntrail) (- (satx si ntrail) 1)
                       (satx si phase v) (satx si as v) (satx si as v) +sat-free+)
                 (satk-hpush si v)))
      (setf (satx si qhead) (satx si ntrail) (satx si nlev) lev))
    0))

(defun satk-analyze (si confl)
  "first-UIP learning from clause CONFL: the learnt clause in LEARNT, its asserting literal first
   and a literal of the level to go back to (BT) second -> its length"
  (declare (type sat-inst si) (type u32 confl))
  (with-sat-bases (si)
    (let ((path 0) (n 1) (idx (- (satx si ntrail) 1)) (p 0) (first t) (c confl) (more t))
      (declare (type u32 path n p c) (type (signed-byte 64) idx))
      (loop while more
            do (let ((at (satx si cst c)) (len (satx si clen c)))
                 (declare (type u32 at len))
                 (loop for k from (if first 0 1) below len
                       do (let* ((l (satx si ar (+ at k))) (v (ash l -1)))
                            (declare (type u32 l v))
                            (unless (or (= (satx si seen v) 1) (= (satx si lev v) 0))
                              (setf (satx si seen v) 1)
                              (satk-bump si v)
                              (if (>= (satx si lev v) (satx si nlev))
                                  (setq path (+ path 1))
                                  (setf (satx si learnt n) l n (+ n 1))))))
                 (loop while (= (satx si seen (ash (satx si trail idx) -1)) 0) do (setq idx (- idx 1)))
                 (setq p (satx si trail idx) idx (- idx 1) first nil path (- path 1))
                 (let ((r (satx si rsn (ash p -1))))
                   (declare (type u32 r))
                   (setf (satx si seen (ash p -1)) 0)
                   (if (= path 0)
                       (setq more nil)
                       (when (/= r 0)
                         ;; P first in its reason, which the next turn reads from its second literal on
                         (setq c (- r 1))
                         (let ((rat (satx si cst c)))
                           (declare (type u32 rat))
                           (when (/= (satx si ar rat) p)
                             (block find
                               (loop for k from 1 below (satx si clen c)
                                     do (when (= (satx si ar (+ rat k)) p)
                                          (setf (satx si ar (+ rat k)) (satx si ar rat) (satx si ar rat) p)
                                          (return-from find 0)))))))))))
      (setf (satx si learnt 0) (logxor p 1) (satx si bt) 0)
      (loop for k from 1 below n
            do (let ((v (ash (satx si learnt k) -1)))
                 (declare (type u32 v))
                 (setf (satx si seen v) 0)
                 (when (> (satx si lev v) (satx si bt))
                   (let ((x (satx si learnt 1)))
                     (declare (type u32 x))
                     (setf (satx si bt) (satx si lev v) (satx si learnt 1) (satx si learnt k) (satx si learnt k) x)))))
      n)))

(defun satk-lbd (si n)
  "the LBD of the first N literals of LEARNT: the number of their levels [GLUCOSE09]. Each level
   is marked once in LSTAMP and the marks are taken off again, so that LSTAMP is all 0 between two
   calls, whichever instance used that memory before"
  (declare (type sat-inst si) (type u32 n))
  (with-sat-bases (si)
    (let ((g 0))
      (declare (type u32 g))
      (dotimes (k n)
        (let ((lv (satx si lev (ash (satx si learnt k) -1))))
          (declare (type u32 lv))
          (when (= (satx si lstamp lv) 0)
            (setf (satx si lstamp lv) 1 g (+ g 1)))))
      (dotimes (k n)
        (setf (satx si lstamp (satx si lev (ash (satx si learnt k) -1))) 0))
      g)))

(defun satk-red-limits (si)
  "the use of clauses and literals that starts the next reduction: 15/16 of the room the cone leaves
   for learnt clauses, or half way from the use of now to the capacity when that is less"
  (declare (type sat-inst si))
  (with-sat-bases (si)
    (let ((cl (- (satx si cap-cl) (ash (- (satx si cap-cl) (satx si norig)) -4)))
          (ar (- (satx si cap-ar) (ash (- (satx si cap-ar) (satx si norar)) -4))))
      (declare (type u32 cl ar))
      (setf (satx si red-cl) (min cl (+ (satx si ncl) (ash (- (satx si cap-cl) (satx si ncl)) -1)))
            (satx si red-ar) (min ar (+ (satx si nar) (ash (- (satx si cap-ar) (satx si nar)) -1))))
      0)))

(defun satk-reduce (si)
  "delete about half of the learnt clauses that can go (not the reasons of the trail; not the
   binary ones and those of LBD 2 or less, unless they fill half of the room), the highest LBDs
   first and, in the class of the cut, the oldest first; then compact the arena, move the reasons
   of the trail to the clauses' new places and make the watch lists again"
  (declare (type sat-inst si))
  (with-sat-bases (si)
    (let ((lo (satx si norig)) (hi (satx si ncl)) (cand 0) (left 0) (b 0) (w 0) (wat (satx si norar))
          (kcl 0) (kar 0) (keep 1))
      (declare (type u32 lo hi cand left w wat kcl kar keep) (type (signed-byte 64) b))
      ;; the binary clauses and those of LBD 2 or less stay, unless they alone fill half of the room
      (loop for c from lo below hi
            do (when (or (<= (satx si clen c) 2) (<= (satx si lbd c) 2))
                 (setq kcl (+ kcl 1) kar (+ kar (satx si clen c)))))
      (when (or (> kcl (ash (- (satx si cap-cl) lo) -1)) (> kar (ash (- (satx si cap-ar) wat) -1)))
        (setq keep 0))
      ;; CMAP: 0 a clause that can go, 1 one that stays, 2 one that goes (LBD 0: permanent incremental clause)
      (loop for c from lo below hi
            do (setf (satx si cmap c)
                     (if (or (= (satx si lbd c) 0)
                             (and (= keep 1) (or (<= (satx si clen c) 2) (<= (satx si lbd c) 2))))
                         1 0)))
      (dotimes (i (satx si ntrail))
        (let ((r (satx si rsn (ash (satx si trail i) -1))))
          (declare (type u32 r))
          (when (> r lo) (setf (satx si cmap (- r 1)) 1))))
      (dotimes (i +sat-lbds+) (setf (satx si lbdn i) 0))
      (loop for c from lo below hi
            do (when (= (satx si cmap c) 0)
                 (let ((g (min (satx si lbd c) (- +sat-lbds+ 1))))
                   (declare (type u32 g))
                   (setf (satx si lbdn g) (+ (satx si lbdn g) 1)))
                 (setq cand (+ cand 1))))
      ;; the cut: the classes above B go; LEFT clauses of class B go too
      (setq left (ash cand -1) b (- +sat-lbds+ 1))
      (loop while (and (> left 0) (>= b 0) (<= (satx si lbdn b) left))
            do (setq left (- left (satx si lbdn b)) b (- b 1)))
      (loop for c from lo below hi
            do (when (= (satx si cmap c) 0)
                 (let ((g (min (satx si lbd c) (- +sat-lbds+ 1))))
                   (declare (type u32 g))
                   (cond ((> g b) (setf (satx si cmap c) 2))
                         ((and (= g b) (> left 0)) (setf (satx si cmap c) 2) (setq left (- left 1)))))))
      ;; the clauses that stay, in their order, to the front: a clause never moves up
      (setq w lo)
      (loop for c from lo below hi
            do (when (/= (satx si cmap c) 2)
                 (let ((at (satx si cst c)) (len (satx si clen c)))
                   (declare (type u32 at len))
                   (dotimes (k len) (setf (satx si ar (+ wat k)) (satx si ar (+ at k))))
                   (setf (satx si cst w) wat (satx si clen w) len (satx si lbd w) (satx si lbd c) (satx si cmap c) (+ w 1))
                   (setq wat (+ wat len) w (+ w 1)))))
      (setf (satx si ncl) w (satx si nar) wat (satx si reductions) (+ (satx si reductions) 1))
      (dotimes (i (satx si ntrail))
        (let* ((v (ash (satx si trail i) -1)) (r (satx si rsn v)))
          (declare (type u32 v r))
          (when (> r lo) (setf (satx si rsn v) (satx si cmap (- r 1))))))
      ;; the watch lists again: each clause watches its first two literals, as before
      (dotimes (l (* 2 (satx si nv))) (setf (satx si whead l) 0 (satx si wtail l) 0))
      (dotimes (c w)
        (satk-watch si c (satx si ar (satx si cst c)) (satx si ar (+ (satx si cst c) 1))))
      (satk-red-limits si))))

(defun satk-solve (si budget)
  "CDCL on the clauses -> +SAT-SAT+, +SAT-UNSAT+, +SAT-UNKNOWN+ (BUDGET conflicts, 0: no limit)
   or +SAT-FAILED+"
  (declare (type sat-inst si) (type u64 budget))
  (with-sat-bases (si)
    (let ((confl 0) (dec 0) (restarts 0) (limit (* 100 (satk-luby 0))) (since 0) (r +sat-unknown+) (more t))
      (declare (type u64 confl dec) (type u32 restarts limit since r))
      (when (= (satx si unsat) 1) (setq r +sat-unsat+ more nil))
      (loop while more
            do (let ((c (satk-propagate si)))
                 (declare (type u32 c))
                 (cond ((/= c 0)
                        (setq confl (+ confl 1) since (+ since 1))
                        (if (= (satx si nlev) 0)
                            (setq r +sat-unsat+ more nil)
                            (let ((n (satk-analyze si (- c 1))))
                              (declare (type u32 n))
                              (satk-backtrack si (satx si bt))
                              (if (= n 1)
                                  (satk-assign si (satx si learnt 0) 0)
                                  (let ((g (satk-lbd si n)))
                                    (declare (type u32 g))
                                    (when (or (> (+ (satx si ncl) 1) (satx si red-cl)) (> (+ (satx si nar) n) (satx si red-ar)))
                                      (satk-reduce si))
                                    (satk-clause si n)
                                    (when (= (satk-bad si) 0) (setf (satx si lbd (- (satx si ncl) 1)) g))
                                    (satk-assign si (satx si learnt 0) (satx si ncl))))
                              (setf (satx si inc) (* (satx si inc) 1.05d0))
                              (cond ((/= (satk-bad si) 0) (setq r +sat-failed+ more nil))
                                    ((and (> budget 0) (>= confl budget)) (setq more nil))))))
                       ((>= since limit)
                        (setq since 0 restarts (+ restarts 1) limit (* 100 (satk-luby restarts)))
                        (satk-backtrack si 0))
                       (t
                        (let ((v 0) (found nil))
                          (declare (type u32 v))
                          (loop while (and (not found) (> (satx si nheap) 0))
                                do (setq v (satk-hpop si))
                                   (when (= (satx si as v) +sat-free+) (setq found t)))
                          (if (not found)
                              (setq r +sat-sat+ more nil)
                              (progn
                                (setq dec (+ dec 1))
                                (setf (satx si tlim (satx si nlev)) (satx si ntrail) (satx si nlev) (+ (satx si nlev) 1))
                                (satk-assign si (logior (* 2 v) (if (= (satx si phase v) 1) 0 1)) 0))))))))
      (setf (satx si conflicts) confl (satx si decisions) dec)
      r)))

(defun satk-cone (si goal)
  "the Tseitin clauses of GOAL's cone, its variables on the heap, then GOAL as a unit clause"
  (declare (type sat-inst si) (type u32 goal))
  (with-sat-bases (si)
    (let ((top 0))
      (declare (type u32 top))
      (satk-clause-of si 1 0 0 1)            ; variable 0 is false
      (setf (satx si stack 0) (ash goal -1) (satx si in (ash goal -1)) 1 top 1)
      (loop while (> top 0)
            do (setq top (- top 1))
               (let* ((v (satx si stack top)) (a (satg f0 v)) (b (satg f1 v)))
                 (declare (type u32 v a b))
                 (when (/= v 0)
                   (satk-hpush si v)
                   (unless (and (= a 0) (= b 0))
                     (let ((o (* 2 v)))
                       (declare (type u32 o))
                       (satk-clause-of si (logxor o 1) a 0 2)
                       (satk-clause-of si (logxor o 1) b 0 2)
                       (satk-clause-of si o (logxor a 1) (logxor b 1) 3))
                     (when (= (satx si in (ash a -1)) 0)
                       (setf (satx si in (ash a -1)) 1 (satx si stack top) (ash a -1) top (+ top 1)))
                     (when (= (satx si in (ash b -1)) 0)
                       (setf (satx si in (ash b -1)) 1 (satx si stack top) (ash b -1) top (+ top 1)))))))
      (satk-clause-of si goal 0 0 1))))

(defun satk-start (si nv)
  "an empty solver for variables 0 to NV - 1"
  (declare (type sat-inst si) (type u32 nv))
  (with-sat-bases (si)
    (setf (satx si nv) nv (satx si unsat) 0 (satx si inc) 1d0 (satx si nheap) 0 (satx si ntrail) 0 (satx si qhead) 0
          (satx si nlev) 0 (satx si ncl) 0 (satx si nar) 0 (satx si reductions) 0
          (satx si cap-cl) +sat-clauses+ (satx si cap-ar) +sat-arena+)
    (dotimes (i nv)
      (setf (satx si as i) +sat-free+ (satx si lev i) 0 (satx si rsn i) 0 (satx si phase i) 0 (satx si act i) 0d0
            (satx si hpos i) 0 (satx si seen i) 0 (satx si in i) 0
            (satx si whead (* 2 i)) 0 (satx si wtail (* 2 i)) 0
            (satx si whead (+ (* 2 i) 1)) 0 (satx si wtail (+ (* 2 i) 1)) 0))
    0))


;;; ---- the entries: what prove.lisp calls ---------------------------------------------------

(defmacro sat-entry (name c-name lambda-list &body body)
  "an entry of the graph, for prove.lisp: ctil lowers it into itself, as satc_C-NAME (core's
   DEFINE-ENGINE-ENTRY), and runs that C in its place"
  `(define-engine-entry satcore ,name ,c-name ,lambda-list ,@body))

(sat-entry aig-reset "reset" ()
  "start an empty graph"
  (satk-reset)
  1)

(sat-entry aig-input "input" ()
  "-> the literal of a new input"
  (when (= (satg started) 0) (satk-reset))
  (* 2 (satk-node-new 0 0)))

(sat-entry aig-and "and" (a b)
  (declare (type u32 a b))
  (if (and (= (satk-lit-ok a) 1) (= (satk-lit-ok b) 1)) (satk-and a b) 0))

(sat-entry aig-or "or" (a b)
  (declare (type u32 a b))
  (if (and (= (satk-lit-ok a) 1) (= (satk-lit-ok b) 1)) (satk-or a b) 0))

(sat-entry aig-xor "xor" (a b)
  (declare (type u32 a b))
  (if (and (= (satk-lit-ok a) 1) (= (satk-lit-ok b) 1)) (satk-xor a b) 0))

(defun satk-knum (lit)
  "LIT in AIG-CONE-HASH's numbers, + 2 (the constants 2 and 3); a node met for the first time is numbered"
  (declare (type u32 lit))
  (let ((v (ash lit -1)))
    (declare (type u32 v))
    (if (= v 0)
        (+ 2 (logand lit 1))
        (progn
          (when (= (satg kid v) 0)
            (setf (satg ksize) (+ (satg ksize) 1) (satg kid v) (satg ksize) (satg kord (satg ksize)) v))
          (+ 2 (* 2 (satg kid v)) (logand lit 1))))))

(sat-entry aig-cone-hash "conehash" (goal)
  "GOAL's question with no node numbers of the graph: its cone walked from GOAL, each node numbered as the
   walk first meets it (GOAL's 1; a node's operands, the first then the second as the graph keeps them, met
   when the node is taken, in the order of the numbers) -> the 32-bit FNV-1a of AIG-CONE-WORD's numbers but
   the last two; AIG-CONE-SIZE then gives the cone's nodes. 0 for a constant, and no walk. It reads the graph
   alone"
  (declare (type u32 goal))
  (if (or (< goal 2) (= (satk-lit-ok goal) 0))
      0
      (let ((h 2166136261) (k 1))
        (declare (type u64 h) (type u32 k))
        ;; the numbers of the walk before back to 0
        (dotimes (i (satg ksize)) (setf (satg kid (satg kord (+ i 1))) 0))
        (setf (satg ksize) 1 (satg kid (ash goal -1)) 1 (satg kord 1) (ash goal -1) (satg ksign) (logand goal 1))
        (loop while (<= k (satg ksize))
              do (let* ((v (satg kord k)) (a (satg f0 v)) (b (satg f1 v)))
                   (declare (type u32 v a b))
                   (if (and (= a 0) (= b 0))
                       (setq h (satk-fnv (satk-fnv h 0) 0))
                       (let ((x (satk-knum a)))
                         (declare (type u32 x))
                         (setq h (satk-fnv (satk-fnv h x) (satk-knum b)))))
                   (setq k (+ k 1))))
        (satk-fnv h (logand goal 1)))))

(sat-entry aig-cone-size "conesize" () "the nodes of the cone of the last AIG-CONE-HASH" (satg ksize))

(sat-entry aig-cone-word "coneword" (i)
  "number I of the question AIG-CONE-HASH walked last, of the N = 2 * AIG-CONE-SIZE + 3 that say all the
   solver's answer depends on but the budget: the operands of each node in the walk's order, their literals
   (2 * number + negated) + 2, or 0 0 for an input; the goal's sign; AIG-LIMIT's two. The graph must be the
   one that was walked"
  (declare (type u32 i))
  (let ((n (* 2 (satg ksize))))
    (declare (type u32 n))
    (cond ((< i n)
           (let* ((v (satg kord (+ (ash i -1) 1))) (a (satg f0 v)) (b (satg f1 v)))
             (declare (type u32 v a b))
             (cond ((and (= a 0) (= b 0)) 0)
                   ((= (logand i 1) 0) (satk-knum a))
                   (t (satk-knum b)))))
          ((= i n) (satg ksign))
          ((= i (+ n 1)) (satg lim-cl))
          ((= i (+ n 2)) (satg lim-ar))
          (t 0))))

(sat-entry aig-mux "mux" (s a b)
  "-> A when S, else B"
  (declare (type u32 s a b))
  (if (and (= (satk-lit-ok s) 1) (= (satk-lit-ok a) 1) (= (satk-lit-ok b) 1)) (satk-mux s a b) 0))

(defun satk-solve-goal (si goal budget)
  "can GOAL be true, on the solver of instance SI? -> +SAT-SAT+ (the model is kept), +SAT-UNSAT+,
   +SAT-UNKNOWN+ (BUDGET conflicts spent; 0: no limit) or +SAT-FAILED+. It writes only the
   region of SI, and reads the graph"
  (declare (type sat-inst si) (type u32 goal) (type u64 budget))
  (setf (satx si conflicts) 0 (satx si decisions) 0)
  (when (/= si 0) (setf (satx si sfail) 0 (satx si model) 0 (satx si reductions) 0))
  (cond ((/= (satg failed) 0) +sat-failed+)
        ((and (= si 0) (= (satk-lit-ok goal) 0)) +sat-failed+)
        ((and (/= si 0) (or (= (satg started) 0) (>= (ash goal -1) (satg n))))
         (satk-sfail si +sat-bad-literal+)
         +sat-failed+)
        ((and (/= si 0) (or (> si (satg carved)) (> (satg n) (satg carve-n))))
         (satk-sfail si +sat-no-lane+)
         +sat-failed+)
        ((= goal 0) +sat-unsat+)
        ((> (satg n) (satk-room-nodes si)) (satk-sfail si +sat-full-lane+) +sat-failed+)
        (t (satk-start si (satg n))
           (satk-cone si goal)
           ;; the capacities of the learnt clauses: the instance's, or AIG-LIMIT's past the cone
           (setf (satx si norig) (satx si ncl) (satx si norar) (satx si nar))
           (when (/= (satg lim-cl) 0)
             (setf (satx si cap-cl) (min +sat-clauses+ (+ (satx si ncl) (satg lim-cl)))))
           (when (/= (satg lim-ar) 0)
             (setf (satx si cap-ar) (min +sat-arena+ (+ (satx si nar) (satg lim-ar)))))
           (satk-red-limits si)
           (if (/= (satk-bad si) 0)
               +sat-failed+
               (let ((r (satk-solve si budget)))
                 (declare (type u32 r))
                 (when (= r +sat-sat+)
                   ;; the inputs from the solver, the gates evaluated; then checked against the goal
                   (setf (satx si nval) 0 (satx si model) 1)
                   (satk-model-to si (satx si nv))
                   (when (/= (satk-eval si goal) 1)
                     (satk-sfail si +sat-bad-model+)
                     (setq r +sat-failed+)))
                 r)))))

(defun satk-value (si l)
  "0 or 1: L in the last model of instance SI (nodes made after it: their value from their operands, an
   input's 0); a lane's model is 0 once the graph has more nodes than at the carve"
  (declare (type sat-inst si) (type u32 l))
  (cond ((= (satk-lit-ok l) 0) 0)
        ((= (satx si model) 0) 0)
        ((and (/= si 0) (> (satg n) (satg carve-n))) 0)
        (t (when (>= (ash l -1) (satx si nval))
             (setf (satx si nv) 0)
             (satk-model-to si (satg n)))
           (satk-eval si l))))

(defun satk-inst-ok (inst)
  "1 when INST is instance 0 or a lane of the carve, else 0"
  (declare (type u32 inst))
  (if (<= inst (satg carved)) 1 0))

(defun satk-carve (count)
  "COUNT lanes, at most +SAT-INSTS+ - 1 and as many as have room for the graph's nodes past
   instance 0's model: the store's room shared among them -> their count"
  (declare (type u32 count))
  (let* ((n (satg n))
         (k (min count (- +sat-insts+ 1) (floor (- +sat-nodes+ n) (+ n 1)))))
    (declare (type u32 n k))
    (setf (satg carved) 0 (satg carve-n) n)
    (when (> k 0)
      (let ((rn (- (floor (- +sat-nodes+ n) k) 1))
            (rc (floor (- (+ (* 2 +sat-clauses+) 1) k) (* 2 k)))
            (ra (floor +sat-arena+ k)))
        (declare (type u32 rn rc ra))
        (loop for j from 1 to k
              do (let ((i (- j 1)))
                   (declare (type u32 i))
                   (setf (satg bn j) (+ n (* i rn)) (satg bv j) (+ n 1 (* i (+ rn 1)))
                         (satg bl j) (* 2 (+ n (* i rn))) (satg bc j) (* i rc) (satg ba j) (* i ra)
                         (satg bw j) (* i 4 (+ rc 1)) (satg bb j) (* j +sat-lbds+)
                         (satg rn j) rn (satg rc j) rc (satg ra j) ra
                         (satx j model) 0 (satx j nval) 0 (satx j sfail) 0)))
        (setf (satg carved) k)))
    k))

(define-sat-fraig)
(sat-entry aig-fraig "fraig" (goal budget) "fraig GOAL's cone -> equivalent literal" (declare (type u32 goal) (type u64 budget)) (if (< (satg n) +fraig-cone+) (satk-fraig goal budget) goal))
(sat-entry aig-fraig-merges "fraig_merges" () "merges in the last AIG-FRAIG" (satfg fmerges))
(sat-entry aig-fraig-sat-calls "fraig_sat_calls" () "SAT queries in the last AIG-FRAIG" (satfg fsat-calls))
(sat-entry aig-fraig-conflicts "fraig_conflicts" () "conflicts in the last AIG-FRAIG" (satfg fconfl))
(sat-entry aig-solve-fraig "solve_fraig" (goal budget) "solve GOAL with fraiging on hard proofs" (declare (type u32 goal) (type u64 budget)) (satk-solve-fraig-goal goal budget))

(sat-entry aig-solve "solve" (goal budget)
  "can GOAL be true? -> +SAT-SAT+ (the model is kept), +SAT-UNSAT+, +SAT-UNKNOWN+ (BUDGET conflicts
   spent; 0: no limit) or +SAT-FAILED+"
  (declare (type u32 goal) (type u64 budget))
  (satk-solve-goal 0 goal budget))

(sat-entry aig-value "value" (l)
  "-> 0 or 1: L in the last model (nodes made after it: their value from their operands, an input's 0)"
  (declare (type u32 l))
  (satk-value 0 l))

(sat-entry aig-failed "failed" ()
  "0, or why the graph cannot go on until the next AIG-RESET (+SAT-BAD-LITERAL+, +SAT-FULL-...+)"
  (satg failed))

(sat-entry aig-limit "limit" (clauses literals)
  "the capacities of the learnt clauses and of their literals, past those of the cone, for the next
   AIG-SOLVEs; at most the store's, and 0: the store's. A test makes them small, so that the solver
   reduces its learnt clauses"
  (declare (type u32 clauses literals))
  (setf (satg lim-cl) clauses (satg lim-ar) literals)
  1)

(sat-entry aig-reductions "reductions" () "of the learnt clauses, in the last AIG-SOLVE" (satx 0 reductions))
(sat-entry aig-nodes "nodes" () "the nodes of the graph, node 0 included" (satg n))
(sat-entry aig-conflicts "conflicts" () "of the last AIG-SOLVE" (satx 0 conflicts))
(sat-entry aig-decisions "decisions" () "of the last AIG-SOLVE" (satx 0 decisions))

;; the instances: INST 0 is the one above, 1 to AIG-LANES the lanes (a smaller solver each)
(sat-entry aig-lanes-carve "lanes_carve" (count)
  "COUNT lanes on the graph of now, the store's room shared among them -> how many: fewer when
   the graph leaves no room for more, at most one for each thread of the pool. The lanes of a
   carve before are gone"
  (declare (type u32 count))
  (satk-carve count))

(sat-entry aig-lanes "lanes" () "the lanes of the last carve" (satg carved))

(sat-entry aig-solve-on "solve_on" (inst goal budget)
  "AIG-SOLVE on instance INST: the same answer, model and counts, or +SAT-FAILED+ with
   +SAT-FULL-LANE+ (AIG-FAILED-ON) when a lane's room is too small: then ask instance 0"
  (declare (type u32 inst goal) (type u64 budget))
  (if (= (satk-inst-ok inst) 0) +sat-failed+ (satk-solve-goal inst goal budget)))

(sat-entry aig-value-on "value_on" (inst l)
  "AIG-VALUE in the last model of instance INST"
  (declare (type u32 inst l))
  (if (= (satk-inst-ok inst) 0) 0 (satk-value inst l)))

(sat-entry aig-failed-on "failed_on" (inst)
  "0, or why the last solve of instance INST failed (+SAT-NO-LANE+: no such lane); instance 0's is AIG-FAILED"
  (declare (type u32 inst))
  (if (= (satk-inst-ok inst) 0) +sat-no-lane+ (satk-bad inst)))

(sat-entry aig-reductions-on "reductions_on" (inst)
  (declare (type u32 inst))
  (if (= (satk-inst-ok inst) 0) 0 (satx inst reductions)))

(sat-entry aig-conflicts-on "conflicts_on" (inst)
  (declare (type u32 inst))
  (if (= (satk-inst-ok inst) 0) 0 (satx inst conflicts)))

(sat-entry aig-decisions-on "decisions_on" (inst)
  (declare (type u32 inst))
  (if (= (satk-inst-ok inst) 0) 0 (satx inst decisions)))

;; the evaluator runs ctil's C of the entries above from here on, when ctil was built from this file
#+ctil (%engine 'satcore)
