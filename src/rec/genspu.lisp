;;;; genspu.lisp - a guest's code as one program of the Cell's SPU: every instruction reachable from its entries.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest whose code and data are small enough lives in the local store whole (the RSP: 4 KiB of each), so its
;;;; blocks are made at once and never ask for one more. Each guest instruction is taken from its own DEFINSN:
;;;;
;;;;   - what it writes (GUEST-WRITES with the word's fields filled in) goes to SPU-LET-ALL (emitspu.lisp); a
;;;;     vector's values are SPU-GUEST-VECTOR-WRITES' (spuguest.lisp);
;;;;   - a load or store of a register's bytes is a window's (WINDOW-LOAD-INFO, WINDOW-STORE-INFO,
;;;;     isel/guest-mips.lisp);
;;;;   - one whose loop runs to a 16-byte boundary is taken for an address that is a multiple of 16, where the loop is
;;;;     constant, and only when what it then does is proved to move one whole register;
;;;;   - a branch is what it writes into the control's :nnpc; it and its delay slot are one unit;
;;;;   - anything else is the caller's: the program stops before it.
;;;;
;;;; The local store: the guest's memory at 0, its state from +SPU-STATE+, each slot at its own offset, the line of
;;;; the caller at +SPU-LINE+, the program from +SPU-PROGRAM+: a table of the code's address for each guest word (0:
;;;; none), then the code.
;;;;
;;;; A run: the caller writes the state, its pc among it, and at +SPU-LINE+ the word `left`, the instructions that may
;;;; run; it jumps to the address SPU-GUEST-PROGRAM gives, with the address to return to in r0. The program returns
;;;; with the state written back, its pc the first instruction that has not run, and in the line's second and third
;;;; word why it stopped (+SPU-STOP-LEFT+ ...) and how many instructions ran, exactly. All registers but r1 change.
;;;;
;;;; Every register of the guest that its code names stays in one of the SPU's for the whole run, under the name
;;;; GUEST-WRITES gives it: (gpr 3), (rspvr 7), (rspvco).

(in-package :rec)

(defconstant +spu-state+ #x2000)
(defconstant +spu-line+ #x2F80)
(defconstant +spu-program+ #x3000)

(defconstant +spu-stop-left+ 1)     ; fewer instructions are left than the next block has
(defconstant +spu-stop-caller+ 2)   ; the next instruction is one for the caller
(defconstant +spu-stop-no-code+ 3)  ; no code for the next instruction's address

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *spu-guest* nil "the guest's ISA")
  (defvar *spu-stop-pc* 0 "the guest address before which an instruction that cannot run here stops")
  (defvar *spu-stop-back* 0 "the instructions of the block from there on, which `left` has already paid for")
  (defparameter *spu-pc-mask* (- +spu-window-mask+ 3) "the bits of a guest address of an instruction")

  ;;; ---- the guest's registers ---------------------------------------------------------------------------------

  (defun spu-guest-gprs () (core::rf-name (find :gpr (core::find-regs *spu-guest*) :key #'core::rf-role)))

  (defun spu-guest-file (name)
    "the file of the guest's register NAME, nil for a name that is not the guest's"
    (and (consp name) (symbolp (first name)) (not (keywordp (first name))) (core::regs-file *spu-guest* (first name) nil)))

  (defun spu-guest-bits (name)
    "the bits of the guest's register NAME"
    (let ((w (core::rf-width (spu-guest-file name))))
      (if (integerp w) w (let ((core::*isa-context* *spu-guest*)) (core::static-value w nil)))))

  (defun spu-guest-zero-p (name)
    (and (rest name) (eql (second name) (core::rf-zero (spu-guest-file name)))))

  (defun spu-state-layout (type)
    "((slot offset element-bytes) ...) of the struct TYPE, a guest's state, up to its first slot that is no integer or
     array of integers: each slot at its natural alignment, as C lays it out"
    (let ((at 0) (out nil))
      (dolist (s (core::struct-slot-specs type) (nreverse out))
        (destructuring-bind (name ty) s
          (let* ((array (and (consp ty) (eq (car ty) 'simple-array))) (bits (core::int-type-bits (if array (second ty) ty))))
            (unless bits (return (nreverse out)))
            (let ((bytes (find (ceiling bits 8) '(1 2 4 8 16) :test #'<=)))
              (setq at (* bytes (ceiling at bytes)))
              (push (list name at bytes) out)
              (incf at (* bytes (if array (reduce #'* (third ty)) 1)))))))))

  (defun spu-slot (accessor)
    "-> the local store address of the slot of the guest's state that ACCESSOR reads, and the bytes of an element"
    (let* ((type (isa-state (find-isa *spu-guest*))) (n (length (symbol-name type)))
           (name (subseq (symbol-name accessor) (1+ n)))
           (slot (or (find name (spu-state-layout type) :key (lambda (x) (symbol-name (first x))) :test #'string=)
                     (error "~S: ~S has no slot ~A" accessor type name))))
      (values (+ +spu-state+ (second slot)) (third slot))))

  (defun spu-guest-place (name)
    "-> the local store address of the guest's register NAME and its bytes; where the slot is wider than the register
     it is the slot's last bytes, the state's machine being big-endian"
    (let ((bytes (max 1 (ceiling (spu-guest-bits name) 8))))
      (multiple-value-bind (at wide) (spu-slot (core::rf-slot (spu-guest-file name)))
        (values (+ at (* wide (or (second name) 0)) (- wide bytes)) bytes))))

  ;;; ---- one instruction ---------------------------------------------------------------------------------------

  (defun spu-guest-decode (word)
    "-> the DEFINSN of the guest's WORD, nil for none, and its fields ((field . value) ...)"
    (let ((insn (word-insn *spu-guest* word)))
      (values insn (and insn (loop for (f pos w) in (insn-fields insn) collect (cons f (ldb (byte w pos) word)))))))

  (defun spu-guest-names (x)
    "X with each register of the guest under its name: (:reg n) the GPR n, (:rf file n), (:rf file)"
    (cond ((atom x) x)
          ((and (eq (car x) :reg) (integerp (second x))) (list :reg (list (spu-guest-gprs) (second x))))
          ((eq (car x) :rf) (list :reg (cdr x)))
          (t (cons (spu-guest-names (car x)) (spu-guest-names (cdr x))))))

  (defun spu-fold (x)
    "X with every operation on numbers alone done, of those of Lisp and core: a function of the machine is a call that
     the guest makes when it runs"
    (if (or (atom x) (member (car x) '(quote :reg)))
        x
        (let ((y (cons (if (consp (car x)) (spu-fold (car x)) (car x)) (mapcar #'spu-fold (cdr x)))))
          (if (and (cdr y) (symbolp (car y)) (member (symbol-package (car y)) (list (find-package :cl) (find-package :core)))
                   (every #'integerp (cdr y)))
              (eval y)
              y))))

  (defun spu-guest-fill (x fields pc)
    "X, over the fields of an instruction, for the values FIELDS at the guest address PC"
    (isel::simp (spu-fold (spu-guest-names (sublis (acons 'isel::pc pc fields) (isel::zero-fold x fields *spu-guest*))))))

  (defun spu-place (place)
    "PLACE, a register's as (:reg name) however it is written"
    (let ((p (spu-guest-names place)))
      (if (and (consp p) (eq (car p) :place) (consp (second p)) (eq (car (second p)) :reg)) (second p) p)))

  (defun spu-guest-insn-writes (insn fields pc)
    "what INSN writes ((place . expression) ...)"
    (mapcar (lambda (w) (cons (spu-place (sublis fields (car w))) (spu-guest-fill (cdr w) fields pc)))
            (isel::latest-writes (isel::drop-place-reads (guest-writes insn (guest-assumptions insn) :static-pc t)))))

  (defun spu-guest-plain-p (x)
    "is X made of registers and constants alone"
    (cond ((atom x) (not (eq x :unknown)))
          ((eq (car x) :reg) t)
          ((member (car x) '(:place :effect :unsupported mem-read mem-write raise)) nil)
          (t (every #'spu-guest-plain-p (if (consp (car x)) x (cdr x))))))

  (defun spu-guest-register-write-p (w)
    (and (consp (car w)) (eq (car (car w)) :reg) (spu-guest-plain-p (cdr w))))

  (defun spu-words (x)
    "X, a value of 32 bits or fewer over registers as wide, as 128 bits: the same in each word, of each register's word"
    (let* ((names (spu-registers-in x)) (vars (subseq '(x0 x1 x2 x3) 0 (length names))))
      (if names
          `(vmap 32 (lambda ,vars ,(sublis (mapcar (lambda (n v) (cons (list :reg n) v)) names vars) x :test #'equal))
                 ,@(mapcar (lambda (n) (list :reg n)) names))
          `(vsplat 32 ,x))))

  (defun spu-guest-wide (name x)
    "X, the value of the guest's register NAME, as SPU-LET takes it"
    (if (<= (spu-guest-bits name) 32) (spu-words x) x))

  (defun spu-stop-code (pc reason back)
    "leave: the guest's next instruction is at PC, for REASON; BACK instructions of the block have not run"
    (when (> back 0) (spu-let 'left `(vmap 32 (lambda (x) (wrap 32 (+ x ,back))) (:reg left))))
    (spu-let-word 'pc pc)
    (spu-let-word 'reason reason)
    (spu-do :branch :stop))

  (defmacro spu-out-of-line (label &body body)
    "BODY's instructions after the program, at LABEL"
    `(push (let ((*spu-code* (list (list ,label)))) ,@body *spu-code*) *spu-cold*))

  (defun spu-guest-address (va)
    "guest-at: the address VA, 32 bits over the guest's registers, in the window"
    (spu-let 'guest-at (spu-words (isel::simp `(logand ,va ,+spu-window-mask+)))))

  (defun spu-guest-window (insn fields pc)
    "append INSN, which loads a register from the window or stores one there"
    (let ((ld (isel::window-load-info insn)) (st (isel::window-store-info insn)))
      (flet ((filled (x) (spu-guest-fill x fields pc)))
        (if ld
            (let ((to (list (spu-guest-gprs) (cdr (assoc (getf ld :dest) fields)))))
              (unless (spu-guest-zero-p to)
                (spu-guest-address (filled (getf ld :va)))
                (spu-window-load to (floor (getf ld :n) 8) (and (spu-subform 'sext (getf ld :value)) t) 'guest-at)))
            (progn
              (spu-guest-address (filled (getf st :va)))
              (spu-let 'guest-value (spu-words (isel::simp `(wrap 32 ,(filled (getf st :value))))))
              (spu-window-store 'guest-value (floor (getf st :n) 8) 'guest-at))))))

  (defun spu-at-boundary (x a)
    "X, a body in which A is an address, where A is a multiple of 16"
    (cond ((atom x) x)
          ((and (eq (car x) 'wrap) (integerp (second x)) (<= (second x) 4) (eq (third x) a)) 0)
          ((and (eq (car x) 'logandc2) (eq (second x) a) (member (third x) '(7 15))) a)
          (t (cons (spu-at-boundary (car x) a) (spu-at-boundary (cdr x) a)))))

  (defun spu-write-out (x)
    "X with each (loop for v from a below b do form ...) of constant bounds written out"
    (cond ((atom x) x)
          ((and (eq (car x) 'loop) (= (length (subseq x 0 (min 8 (length x)))) 8)
                (equal (mapcar #'symbol-name (list (second x) (fourth x) (sixth x) (eighth x))) '("FOR" "FROM" "BELOW" "DO"))
                (integerp (fifth x)) (integerp (seventh x)))
           `(progn ,@(loop for k from (fifth x) below (seventh x)
                           append (mapcar (lambda (f) (spu-fold (subst k (third x) (spu-write-out f)))) (nthcdr 8 x)))))
          (t (cons (spu-write-out (car x)) (spu-write-out (cdr x))))))

  (defun spu-guest-quad (insn fields pc)
    "-> (:load register address) or (:store register address) when INSN, at an address that is a multiple of 16, moves
     one whole register of 16 bytes, and that is proved; else nil"
    (let* ((canon (isel::insn-canon insn)) (form (first canon)))
      (when (and (null (rest canon)) (consp form) (eq (car form) 'let) (= (length (second form)) 1))
        (destructuring-bind (a address) (first (second form))
          (let* ((body (spu-write-out (spu-fold (spu-at-boundary (sublis fields (cddr form)) a))))
                 (writes (isel::drop-place-reads
                          (guest-writes insn (guest-assumptions insn) :canon `((let ((,a (wrap 32 (:reg :at)))) ,@body)))))
                 (at (spu-guest-fill address fields pc)))
            (labels ((offset (x)
                       ;; the byte's distance from the address
                       (let ((b (isel::window-byte x)))
                         (and b (eql (second b) 12) (equal (third b) '(wrap 32 (:reg :at))) (fourth b))))
                     (bytes (x)
                       ;; the window's bytes as those of the quadword q
                       (cond ((atom x) x)
                             ((and (eq (car x) 'mem-read) (eql (second x) 8))
                              (let ((k (offset (third x))))
                                (unless (and k (< k 16)) (return-from spu-guest-quad nil))
                                `(lane-le 8 (:reg q) ,(- 15 k))))
                             (t (cons (bytes (car x)) (bytes (cdr x))))))
                     (same-p (x y)
                       (eq (car (spu-with-prover (host '(q)) (declare (ignorable host)) (prove-same x y :reg-width 128))) :proved)))
              (cond ((and (= (length (isel::latest-writes writes)) 1) (eq (car (spu-place (car (first writes)))) :reg))
                     (when (same-p (spu-guest-names (bytes (cdr (first writes)))) '(:reg q))
                       (list :load (second (spu-place (car (first writes)))) at)))
                    ((and (= (length writes) 16) (every (lambda (w) (equal (car w) '(:effect mem-write))) writes))
                     (let ((sum nil))
                       (dolist (w writes)
                         (destructuring-bind (op n where v) (cdr w)
                           (declare (ignore op))
                           (let ((k (offset where)))
                             (unless (and (eql n 8) k (< k 16)) (return-from spu-guest-quad nil))
                             (push `(ash ,(spu-guest-names v) ,(* 8 (- 15 k))) sum))))
                       (let ((names (spu-registers-in sum)))
                         (when (and (= (length names) 1) (same-p `(logior ,@sum) (list :reg (first names))))
                           (list :store (first names) at))))))))))))

  (defun spu-guest-run-quad (quad)
    "append QUAD (SPU-GUEST-QUAD); at an address that is no multiple of 16 the program stops before it"
    (destructuring-bind (kind name at) quad
      (let ((away (spu-label)) (pc *spu-stop-pc*) (back *spu-stop-back*))
        (spu-guest-address at)
        (spu-let 'odd '(vmap 32 (lambda (x) (logand x 15)) (:reg guest-at)))
        (spu-do :branch-if-nonzero 'odd away)
        (spu-out-of-line away (spu-stop-code pc +spu-stop-caller+ back))
        (spu-do (if (eq kind :load) :load-at :store-at) name 'guest-at 0))))

  (defvar *spu-guest-cells* nil
    "((function address (number ...)) ...): what a function of the machine that the guest's instructions call is where
     the program runs: (FUNCTION n) reads, and (FUNCTION n value) writes, the word at the local store's ADDRESS + 4 n,
     for the NUMBERs alone; any other call is the caller's")

  (defun spu-guest-cell (writes)
    "-> (:cell-load register address) or (:cell-store expression address) when WRITES, an instruction's, are one call
     of a function of *SPU-GUEST-CELLS* for one of its numbers; else nil"
    (loop for (f address numbers) in *spu-guest-cells*
          do (let* ((call (cdr (assoc (list :effect f) writes :test #'equal))) (n (and (consp call) (second call)))
                    (rest (remove (list :effect f) writes :key #'car :test #'equal)))
               (when (and (consp call) (eq (car call) f) (member n numbers))
                 (let ((at (+ address (* 4 n))))
                   (return (cond ((and (null rest) (= (length call) 3) (spu-guest-plain-p (third call))) (list :cell-store (third call) at))
                                 ((and (= (length call) 2) (= (length rest) 1) (eq (car (car (first rest))) :reg) (equal (cdr (first rest)) call))
                                  (list :cell-load (second (car (first rest))) at)))))))))

  (defvar *spu-guest-ways* (make-hash-table :test 'equal) "(isa word pc) -> SPU-GUEST-FIND-WAY's")

  (defun spu-guest-way (word pc)
    "how the guest's WORD at PC runs here: (:branch test target link), expressions, TEST nil for always; (:quad kind
     register address), SPU-GUEST-QUAD's; SPU-GUEST-CELL's; (:window insn fields); (:let writes), SPU-LET-ALL's; nil: it
     is the caller's"
    (let ((key (list *spu-guest* word pc *spu-guest-cells*)))
      (multiple-value-bind (way found) (gethash key *spu-guest-ways*)
        (if found way (setf (gethash key *spu-guest-ways*) (spu-guest-find-way word pc))))))

  (defun spu-guest-find-way (word pc)
    (multiple-value-bind (insn fields) (spu-guest-decode word)
      (if (null insn)
          nil
          (or (let ((v (spu-guest-vector-writes word))) (and v (list :let v)))
              (and (or (isel::window-load-info insn) (isel::window-store-info insn)) (list :window insn fields))
              (let* ((writes (spu-guest-insn-writes insn fields pc))
                     (control (find-control *spu-guest*))
                     (next (assoc (list :place (getf control :nnpc)) writes :test #'equal))
                     (rest (remove-if (lambda (w) (or (eq w next) (and next (equal (car w) (list :place (getf control :taken)))))) writes)))
                (cond (next
                       (let ((x (cdr next)))
                         (when (and (<= (length rest) 1) (every #'spu-guest-register-write-p rest))
                           (cond ((and (consp x) (eq (car x) 'if) (equal (fourth x) (getf control :nnpc)) (spu-guest-plain-p (second x)))
                                  (list :branch (second x) (third x) (first rest)))
                                 ((spu-guest-plain-p x) (list :branch nil x (first rest)))))))
                      ((every #'spu-guest-register-write-p writes)
                       (list :let (loop for (place . x) in writes for name = (second place)
                                        unless (spu-guest-zero-p name) collect (cons name (spu-guest-wide name x)))))
                      (t (or (spu-guest-cell writes)
                             (let ((quad (spu-guest-quad insn fields pc))) (and quad (cons :quad quad)))))))))))

  (defvar *spu-guest-tables* nil "the tables the program reads: (name bits)")

  (defun spu-guest-steps (writes)
    "append WRITES (SPU-LET-ALL's), first the steps among them, in order: ((:step n) . expression), and ((:step n) :table
     name bits offset), the 16 aligned bytes at the byte OFFSET, a register's word, of the numbers of BITS bits in NAME's
     value, big-endian"
    (flet ((step-p (w) (and (consp (car w)) (eq (car (car w)) :step))))
      (dolist (w (remove-if-not #'step-p writes))
        (if (and (consp (cdr w)) (eq (second w) :table))
            (destructuring-bind (name bits offset) (cddr w)
              (pushnew (list name bits) *spu-guest-tables* :test #'equal)
              (spu-do :load (car w) (list :place-of (list :table name)) offset))
            (spu-let (car w) (cdr w))))
      (spu-let-all (remove-if #'step-p writes))))

  (defun spu-guest-insn (word pc)
    "append the guest's WORD at PC, no branch"
    (let ((way (spu-guest-way word pc)))
      (ecase (car way)
        (:let (spu-guest-steps (second way)))
        ;; (its part out of line comes back in the middle: SPU-GUEST-TIDY leaves it as it is)
        (:window (push '(:as-is) *spu-code*) (spu-guest-window (second way) (third way) pc) (push '(:tidy) *spu-code*))
        (:cell-load (unless (spu-guest-zero-p (second way)) (spu-fixed-load (second way) 4 (third way))))
        (:cell-store (spu-let 'guest-value (spu-words (second way))) (spu-fixed-store 'guest-value 4 (third way)))
        (:quad (spu-guest-run-quad (cdr way))))))

  ;;; ---- a program ---------------------------------------------------------------------------------------------

  (defun spu-guest-next (pc bytes) (logand (+ pc bytes) *spu-pc-mask*))

  (defun spu-guest-unit (words pc)
    "the unit at PC: (:branch way slot-word) with its delay slot, (:insn word), or nil: the caller's"
    (let* ((word (aref words (ash pc -2))) (way (spu-guest-way word pc)))
      (cond ((null way) nil)
            ((eq (car way) :branch)
             (let* ((slot-pc (spu-guest-next pc 4)) (slot (aref words (ash slot-pc -2))) (slot-way (spu-guest-way slot slot-pc)))
               (and slot-way (not (eq (car slot-way) :branch)) (list :branch way slot))))
            (t (list :insn word)))))

  (defun spu-guest-target (way)
    "the guest address the branch WAY goes to, nil when a register says"
    (let ((x (third way))) (and (integerp x) (logand x *spu-pc-mask*))))

  (defun spu-guest-leaders (words entries)
    "the guest addresses at which a block starts: ENTRIES, what a branch goes to, what follows a branch, and where
     the caller comes back after an instruction of its own"
    (let ((leaders nil) (seen nil) (todo (copy-list entries)))
      (loop while todo
            do (let ((pc (pop todo)))
                 (unless (member pc leaders)
                   (push pc leaders)
                   (loop
                     (when (member pc seen) (return))
                     (push pc seen)
                     (let ((unit (spu-guest-unit words pc)))
                       (cond ((null unit)
                              ;; where the caller comes back to: behind it, and for a branch whose slot is the caller's
                              ;; what it goes to and what follows the slot
                              (let ((way (spu-guest-way (aref words (ash pc -2)) pc)))
                                (when (eq (car way) :branch)
                                  (let ((target (spu-guest-target way))) (when target (push target todo)))
                                  (push (spu-guest-next pc 8) todo)))
                              (push (spu-guest-next pc 4) todo)
                              (return))
                             ((eq (car unit) :branch)
                              (let ((target (spu-guest-target (second unit)))) (when target (push target todo)))
                              (push (spu-guest-next pc 8) todo)
                              (return))
                             (t (setq pc (spu-guest-next pc 4)))))))))
      (sort leaders #'<)))

  (defun spu-guest-branch (way slot pc)
    "append the branch WAY at PC with its delay slot, the word SLOT -> does the code after it run too"
    (destructuring-bind (test target link) (cdr way)
      ;; what the branch reads, before its slot may change it
      (when test
        (spu-let 'taken (spu-words (if (and (eq (car test) '/=) (= (length test) 3))
                                       (isel::simp `(logxor ,(second test) ,(third test)))
                                       `(if ,test 1 0)))))
      (unless (spu-guest-target way)
        (spu-let 'target (spu-words (isel::simp `(logand ,target ,*spu-pc-mask*)))))
      (let ((name (second (car link))))
        (when (and link (not (spu-guest-zero-p name)))
          (spu-let name (spu-guest-wide name (cdr link)))))
      (spu-guest-insn slot (spu-guest-next pc 4))
      (cond ((not (spu-guest-target way)) (spu-move 'pc 'target) (spu-do :branch :dispatch) nil)
            (test (spu-do :branch-if-nonzero 'taken (list :at (spu-guest-target way))) t)
            (t (spu-do :branch (list :at (spu-guest-target way))) nil))))

  (defun spu-guest-tidy (code)
    "CODE, a block's items, last first, each straight piece of it through SPU-TIDY -> the same order"
    (let ((out nil) (piece nil) (as-is nil))
      (flet ((done ()
               (dolist (i (spu-tidy (nreverse piece) (lambda (name) (or (spu-guest-file name) (member name '(left given link pc reason taken target)))))) (push i out))
               (setq piece nil)))
        (dolist (i (reverse code) (progn (done) out))
          (cond ((equal i '(:as-is)) (done) (setq as-is t))
                ((equal i '(:tidy)) (setq as-is nil))
                ((or as-is (null (cdr i)) (member (car (car (spu-facts (car i)))) '(:branch :jump)) (spu-goes-on-p i)) (done) (push i out))
                (t (push i piece)))))))

  (defun spu-guest-hinted (items)
    "ITEMS, a block's in order, with a hint when it ends in a branch to another block that is always taken, or taken
     where it goes back: a loop's"
    (let* ((last (car (last (remove-if-not #'cdr items)))) (to (cdr (find-if #'spu-label-p (cdr last) :key #'cdr)))
           (from (find-if (lambda (i) (and (null (cdr i)) (eq (car (car i)) :at))) items)))
      (if (and (consp to) (eq (car to) :at)
               (or (eq (car (car (spu-facts (car last)))) :branch) (<= (second to) (second (car from)))))
          (spu-hinted items)
          items)))

  (defun spu-goes-on-p (item)
    "is ITEM a branch to another block of the guest's"
    (some (lambda (o) (and (consp (cdr o)) (eq (cadr o) :at))) (cdr item)))

  (defun spu-guest-block (words pc leaders)
    "append the block at PC -> the guest address of what runs after it, or nil"
    (let ((units nil) (at pc) (n 0) (caller nil) (on t))
      ;; its instructions, up to a branch, one of the caller's, or the next block
      (loop
        (let ((unit (spu-guest-unit words at)))
          (when (null unit) (setq caller t) (return))
          (push (cons at unit) units)
          (let ((size (if (eq (car unit) :branch) 2 1)))
            (incf n size)
            (setq at (spu-guest-next at (* 4 size)))
            (when (or (= size 2) (member at leaders)) (return)))))
      (push (list (list :at pc)) *spu-code*)
      (when (> n 0)
        (let ((short (spu-label)))
          (spu-let 'left `(vmap 32 (lambda (x) (wrap 32 (+ x ,(ldb (byte 32 0) (- n))))) (:reg left)))
          (spu-let 'odd '(vmap 32 (lambda (x) (ash x -31)) (:reg left)))
          (spu-do :branch-if-nonzero 'odd short)
          (spu-out-of-line short (spu-stop-code pc +spu-stop-left+ n))))
      (let ((done 0))
        (dolist (u (reverse units))
          (destructuring-bind (upc kind x &optional slot) u
            (setq *spu-stop-pc* upc *spu-stop-back* (- n done))
            (if (eq kind :insn)
                (progn (spu-guest-insn x upc) (incf done))
                (setq on (spu-guest-branch x slot upc))))))
      (cond (caller (spu-stop-code at +spu-stop-caller+ 0) nil)
            (on at))))

  (defun spu-words-of (numbers bits)
    "NUMBERS, each of BITS bits, one after the other from the highest bit down, as words"
    (let ((per (floor 32 bits)) (word 0) (n 0) (out nil))
      (loop for v across (coerce numbers 'vector)
            do (setq word (logior (ash word bits) (ldb (byte bits 0) v)) n (1+ n))
               (when (= n per) (push word out) (setq word 0 n 0)))
      (when (> n 0) (push (ash word (* bits (- per n))) out))
      (nreverse out)))

  (defun spu-guest-program (isa words entries &key (hints t) cells)
    "the SPU's program of ISA's code WORDS, a vector from the guest's address 0, where a run may start at each of
     ENTRIES -> its words from +SPU-PROGRAM+ on, the local store address to start at, the table's address; without
     HINTS no branch has one, for a comparison. CELLS: *SPU-GUEST-CELLS*"
    (setq *spu-guest* isa *spu-guest-cells* cells *spu-guest-tables* nil *spu-code* nil *spu-cold* nil *spu-registers* (list (cons 'caller-stack 1) (cons 'link 0)))
    (let ((leaders (spu-guest-leaders words entries)) (control (find-control isa)) (parts nil))
      (flet ((part () (spu-number-registers) (push *spu-code* parts) (setq *spu-code* nil))
             (held () (spu-number-registers) (loop for (name . nil) in *spu-registers* when (spu-guest-file name) collect name))
             (pc-place (key) (values (spu-slot (car (getf control key))))))
        (let ((all nil))
          (dolist (pc leaders)
            (setq *spu-code* nil)
            (let ((next (spu-guest-block words pc leaders)))
              ;; the next block stands right after this one unless its address is lower
              (unless (or (null next) (eql next (second (member pc leaders)))) (spu-do :branch (list :at next))))
            (setq all (append (let ((code (spu-guest-tidy *spu-code*))) (if hints (reverse (spu-guest-hinted (reverse code))) code)) all)))
          (setq *spu-code* all))
        (spu-program-end)
        ;; the way out: `pc` and `reason` say where and why
        (push '(:stop) *spu-code*)
        (dolist (name (held))
          (multiple-value-bind (at bytes) (spu-guest-place name)
            (if (= bytes 16) (spu-do :store-abs name (ash at -2)) (spu-fixed-store name bytes at))))
        ;; as a step leaves them: the two after the pc are the instruction after it
        (loop for key in '(:pc :npc :nnpc) for k in '(0 4 4)
              do (spu-let 'word (if (= k 0) '(:reg pc) `(vmap 32 (lambda (x) (logand (wrap 32 (+ x ,k)) ,*spu-pc-mask*)) (:reg pc))))
                 (spu-fixed-store 'word 4 (pc-place key)))
        (spu-fixed-store 'reason 4 (+ +spu-line+ 4))
        (spu-let 'word '(vmap 32 (lambda (a b) (wrap 32 (- a b))) (:reg given) (:reg left)))
        (spu-fixed-store 'word 4 (+ +spu-line+ 8))
        (spu-do :jump 'link)
        ;; to the code of the guest's address `pc`
        (push '(:dispatch) *spu-code*)
        (spu-let-word 'table +spu-program+)
        (spu-do :load 'q 'table 'pc)
        (spu-let 'code `(rotl 128 (:reg q) (* 8 (bit-field ,(spu-word 'pc) 0 4))))
        (spu-do :branch-if-zero 'code :no-code)
        (spu-do :jump 'code)
        (push '(:no-code) *spu-code*)
        (spu-let-word 'reason +spu-stop-no-code+)
        (spu-do :branch :stop)
        (part)
        ;; the way in, last, when every register is known; its constants before what uses them
        (dolist (name (held))
          (multiple-value-bind (at bytes) (spu-guest-place name)
            (if (= bytes 16) (spu-do :load-abs name (ash at -2)) (spu-fixed-load name bytes at))))
        (spu-fixed-load 'left 4 +spu-line+)
        (spu-move 'given 'left)
        (spu-fixed-load 'pc 4 (pc-place :pc))
        (spu-do :branch :dispatch)
        (spu-number-registers)
        (let ((in *spu-code*))
          (setq *spu-code* (list '(:start)))
          (dolist (c (spu-program-constants)) (spu-do :load-rel (spu-constant (cdr c)) (list :pool (car c))))
          (dolist (table *spu-guest-tables*) (spu-do :load-rel (list :place-of (list :table (first table))) (list :pool (first table))))
          (setq *spu-code* (append in *spu-code*)))
        (push '(:align 16) *spu-code*)
        (loop for (r . v) in (spu-program-constants)
              do (push (list (list :pool r)) *spu-code*)
                 (push (cons :data (loop for k from 3 downto 0 collect (ldb (byte 32 (* 32 k)) v))) *spu-code*))
        ;; the guest's tables, and the address of each as a register finds it
        (loop for (name bits) in *spu-guest-tables*
              do (push (list (list :pool name)) *spu-code*)
                 (push (list :data (list :table name) 0 0 0) *spu-code*))
        (loop for (name bits) in *spu-guest-tables*
              do (push '(:align 16) *spu-code*)
                 (push (list (list :table name)) *spu-code*)
                 (push (cons :data (spu-words-of (symbol-value name) bits)) *spu-code*)
                 (push '(:align 16) *spu-code*))
        (part)
        ;; the table in front
        (setq *spu-code* (append (first parts) (second parts)
                                 (list (cons :data (loop for k to (ash +spu-window-mask+ -2) collect (list :at (* 4 k)))))))
        (values (spu-program-words +spu-program+)
                (cdr (assoc :start (spu-program-labels +spu-program+) :test #'equal))
                +spu-program+)))))
