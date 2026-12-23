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
;;;;   - one that moves bytes between a register and the window, however many and wherever they go, is run on numbered
;;;;     bytes for each of the 16 places an address has in a quadword: where each byte lands is a row of a table, and
;;;;     the access a gather by that row (SPU-GUEST-BYTES);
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
  (defvar *spu-guest-tables* nil "the tables the program reads: (numbers bits)")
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
          (if (and (cdr y) (symbolp (car y)) (not (member (car y) '(setq setf incf decf)))
                   (member (symbol-package (car y)) (list (find-package :cl) (find-package :core)))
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

  (defun spu-inline-lets (x)
    "X, the forms of a body, with what each LET and LET* in it binds in place of its name"
    (cond ((atom x) x)
          ((and (member (car x) '(let let*)) (consp (second x)) (every #'consp (second x)))
           (let ((rest (list (second x) (cddr x))))
             ;; one after the other: a LET's values do not name what it binds
             (loop while (first rest)
                   do (destructuring-bind (v e) (first (first rest))
                        (setq rest (subst (spu-inline-lets e) v (list (rest (first rest)) (second rest))))))
             (let ((body (second rest))) (if (rest body) `(progn ,@(spu-inline-lets body)) (spu-inline-lets (first body))))))
          (t (cons (spu-inline-lets (car x)) (spu-inline-lets (cdr x))))))

  (defun spu-at-place (x a k)
    "X, a body in which A is an address, for the address (wrap 32 (:reg :at)) + K, :AT a multiple of 16"
    (flet ((low (y)
             ;; Y's distance from :AT, when it is A or A less its low bits
             (cond ((eq y a) k)
                   ((and (consp y) (eq (car y) 'logandc2) (eq (second y) a) (member (third y) '(7 15))) (logandc2 k (third y))))))
      (cond ((low x) `(+ (wrap 32 (:reg :at)) ,(low x)))
            ((atom x) x)
            ((and (eq (car x) 'wrap) (integerp (second x)) (<= (second x) 4) (eq (third x) a)) (ldb (byte (second x) 0) k))
            ((and (eq (car x) '+) (= (length x) 3) (low (second x)))
             `(+ (wrap 32 (:reg :at)) (+ ,(low (second x)) ,(spu-at-place (third x) a k))))
            (t (cons (spu-at-place (car x) a k) (spu-at-place (cdr x) a k))))))

  (defun spu-write-out (x)
    "X with each (loop for v from a below b do form ...) of constant bounds written out"
    (cond ((atom x) x)
          ((and (eq (car x) 'loop) (= (length (subseq x 0 (min 8 (length x)))) 8)
                (equal (mapcar #'symbol-name (list (second x) (fourth x) (sixth x) (eighth x))) '("FOR" "FROM" "BELOW" "DO"))
                (integerp (fifth x)) (integerp (seventh x)))
           `(progn ,@(loop for k from (fifth x) below (seventh x)
                           append (mapcar (lambda (f) (spu-fold (subst k (third x) (spu-write-out f)))) (nthcdr 8 x)))))
          (t (cons (spu-write-out (car x)) (spu-write-out (cdr x))))))

  (defun spu-window-offset (x)
    "the distance of the byte at the window's address X from (:reg :at), 0 to 31, or nil"
    (let* ((x (spu-fold x)) (y (and (consp x) (eq (car x) '+) (= (length x) 3) (third x)))
           (at '(wrap 32 (:reg :at))) (in (and (consp y) (eq (car y) 'wrap) (eql (second y) 12) (third y)))
           (n (cond ((equal in at) 0)
                    ((and (consp in) (eq (car in) '+) (= (length in) 3) (equal (second in) at)) (third in)))))
      (and (integerp n) (< -1 n 32) n)))

  (defun spu-numbered (x memory registers)
    "the value of X where the window's byte at the distance n has the value (MEMORY n) and a register (REGISTERS name)"
    (labels ((walk (x)
               (cond ((atom x) x)
                     ((and (eq (car x) 'mem-read) (eql (second x) 8))
                      (funcall memory (or (spu-window-offset (third x)) (return-from spu-numbered nil))))
                     ((eq (car x) :reg) (funcall registers (second x)))
                     (t (cons (walk (car x)) (walk (cdr x)))))))
      (let ((v (walk x))) (and v (eval v)))))

  (defun spu-byte-of (v p) "byte P of the 16 of V, the highest 0" (ldb (byte 8 (* 8 (- 15 p))) v))

  (defun spu-from-bytes (f) (let ((v 0)) (dotimes (p 16 v) (setq v (logior (ash v 8) (ldb (byte 8 0) (funcall f p)))))))

  (defun spu-guest-bytes (insn fields pc)
    "how INSN moves bytes between a register and the window: (:load register address row ...) or (:store register address
     row ...), a row for each place 0 to 15 of the address in its quadword. A load's row says of each byte of the
     register where it comes from: the byte n (0 to 31) from the quadword's first on, or nil, its own. A store's says of
     each of the 32 bytes from there which byte of the register goes there, or nil. Read from INSN's body run on numbered
     bytes, and once more on others; nil for an instruction that does anything else"
    (let ((form (spu-inline-lets-after (first (isel::insn-canon insn)))) (rows nil) (kind nil) (name nil))
      (unless form (return-from spu-guest-bytes nil))
      (destructuring-bind (a address body) form
        (dotimes (k 16)
          (let* ((code (spu-write-out (spu-fold (spu-at-place (sublis fields body) a k))))
                 (writes (isel::drop-place-reads (guest-writes insn (guest-assumptions insn) :canon (list code))))
                 (stores (and writes (every (lambda (w) (equal (car w) '(:effect mem-write))) writes)))
                 (last (isel::latest-writes writes)))
            (cond (stores
                   (let ((row (make-list 32 :initial-element nil)) (names (remove :at (spu-registers-in (cons 'progn (spu-guest-names writes))))))
                     (unless (and (= (length names) 1) (member name (list nil (first names)) :test #'equal) (member kind '(nil :store)))
                       (return-from spu-guest-bytes nil))
                     (setq kind :store name (first names))
                     ;; the first write of a place in the list is the last one made
                     (dolist (w (reverse writes))
                       (destructuring-bind (op n where v) (cdr w)
                         (declare (ignore op))
                         (let* ((to (spu-window-offset where)) (x (spu-guest-names v))
                                (b (spu-numbered x #'identity (lambda (r) (declare (ignore r)) (spu-from-bytes #'identity)))))
                           (unless (and (eql n 8) to b (< b 16)
                                        (eql (spu-numbered x #'identity (lambda (r) (declare (ignore r)) (spu-from-bytes (lambda (p) (- 251 (* 7 p))))))
                                             (- 251 (* 7 b))))
                             (return-from spu-guest-bytes nil))
                           (setf (nth to row) b))))
                     (push row rows)))
                  ((and (= (length last) 1) (eq (car (spu-place (car (first last)))) :reg))
                   (let* ((r (second (spu-place (car (first last))))) (x (spu-guest-names (cdr (first last))))
                          (v (and (= (spu-guest-bits r) 128)
                                  (spu-numbered x #'identity (lambda (n) (declare (ignore n)) (spu-from-bytes (lambda (p) (+ 128 p))))))))
                     (unless (and v (member name (list nil r) :test #'equal) (member kind '(nil :load))) (return-from spu-guest-bytes nil))
                     (setq kind :load name r)
                     (let ((row (loop for p below 16 for b = (spu-byte-of v p)
                                      collect (cond ((< b 32) b) ((= b (+ 128 p)) nil) (t (return-from spu-guest-bytes nil))))))
                       (unless (eql (spu-numbered x (lambda (n) (- 254 (* 5 n))) (lambda (n) (declare (ignore n)) (spu-from-bytes (lambda (p) (+ 3 (* 5 p))))))
                                    (spu-from-bytes (lambda (p) (let ((b (nth p row))) (if b (- 254 (* 5 b)) (+ 3 (* 5 p)))))))
                         (return-from spu-guest-bytes nil))
                       (push row rows))))
                  ((null writes)
                   ;; nothing moves at this place (LRV and SRV at a multiple of 16)
                   (push nil rows))
                  (t (return-from spu-guest-bytes nil)))))
        (and kind (list* kind name (spu-guest-fill address fields pc) (nreverse rows))))))

  (defun spu-inline-lets-after (form)
    "FORM, (let ((a address) ...) body ...), as (a address body), what else it binds and the LETs in its body gone; nil
     for another form"
    (when (and (consp form) (member (car form) '(let let*)) (consp (first (second form))) (or (eq (car form) 'let*) (null (rest (second form)))))
      (destructuring-bind (a address) (first (second form))
        (list a address (spu-inline-lets `(let* ,(rest (second form)) ,@(cddr form)))))))

  (defun spu-table (numbers bits)
    "the register with the address of the table of NUMBERS, each of BITS bits, which the program has once"
    (pushnew (list numbers bits) *spu-guest-tables* :test #'equal)
    (list :place-of (list :table (list numbers bits))))

  (defun spu-controls (rows)
    "the register that holds, for the address in guest-at, its row of ROWS, 16 lists of 16 numbers"
    (spu-let 'row '(vmap 32 (lambda (x) (logand (wrap 32 (ash x 4)) 240)) (:reg guest-at)))
    (spu-do :load 'control (spu-table (apply #'append rows) 8) 'row)
    'control)

  (defun spu-guest-run-bytes (kind name at rows)
    "append what SPU-GUEST-BYTES gave, at any address"
    (let ((far (some (lambda (row) (if (eq kind :load) (some (lambda (b) (and b (>= b 16))) row) (some #'identity (nthcdr 16 row)))) rows)))
      (spu-guest-address at)
      (spu-do :load-at 'q 'guest-at 0)
      (when far
        (spu-window-address 'next 'guest-at 16)
        (spu-do :load-at 'q2 'next 0))
      (flet ((own (row) (loop for p below 16 for b = (nth p row) collect (or b (+ 16 p)))))
        (cond ((and (eq kind :load) (not far)) (spu-gather name 'q name (spu-controls (mapcar #'own rows))))
              ((eq kind :load)
               ;; the bytes from memory in their places first, then the register's own
               (spu-gather 'bytes 'q 'q2 (spu-controls (mapcar (lambda (row) (loop for p below 16 collect (or (nth p row) 0))) rows)))
               (let ((kept (mapcar (lambda (row) (loop for p below 16 collect (if (nth p row) p (+ 16 p)))) rows)))
                 (spu-gather name 'bytes name
                             (if (every (lambda (k) (equal k (first kept))) kept)
                                 (spu-constant (spu-from-bytes (lambda (p) (nth p (first kept)))))
                                 (spu-controls kept)))))
              (t (when far
                   (spu-gather 'merged name 'q2 (spu-controls (mapcar (lambda (row) (own (nthcdr 16 row))) rows)))
                   (spu-do :store-at 'merged 'next 0))
                 (spu-gather 'merged name 'q (spu-controls (mapcar #'own rows)))
                 (spu-do :store-at 'merged 'guest-at 0))))))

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
    "how the guest's WORD at PC runs here: (:branch test target link), expressions, TEST nil for always; (:bytes ...),
     SPU-GUEST-BYTES's; SPU-GUEST-CELL's; (:window insn fields); (:let writes), SPU-LET-ALL's; nil: it
     is the caller's"
    (let ((key (list *spu-guest* word pc *spu-guest-cells*)))
      (multiple-value-bind (way found) (gethash key *spu-guest-ways*)
        (if found
            (values (car way) (cdr way))
            (let* ((way (spu-guest-find-way word pc)) (why (if way (spu-guest-refused way pc) "no way of its own here")))
              (setf (gethash key *spu-guest-ways*) (cons (and (null why) way) why))
              (values (and (null why) way) why))))))

  (defun spu-guest-refused (way pc)
    "why WAY, an instruction's at PC, cannot be written after all (a value that no SPU instruction covers), or nil: it is
     written once, to nowhere"
    (let ((*spu-code* nil) (*spu-cold* nil) (*spu-guest-tables* nil) (*spu-stop-pc* pc) (*spu-stop-back* 0))
      (spu-refused (if (eq (car way) :branch) (spu-guest-branch-reads way) (spu-guest-emit way pc)))))

  (defun spu-guest-step-p (w)
    "is W, one of SPU-GUEST-VECTOR-WRITES', a table's quadword or a value of the guest's registers and steps alone"
    (or (and (consp (cdr w)) (eq (second w) :table))
        (and (spu-guest-plain-p (cdr w))
             (every (lambda (n) (and (consp n) (or (eq (car n) :step) (spu-guest-file n)))) (spu-registers-in (cdr w))))))

  (defun spu-guest-find-way (word pc)
    (multiple-value-bind (insn fields) (spu-guest-decode word)
      (if (null insn)
          nil
          (or (let ((v (spu-guest-vector-writes word)))
                ;; (one that reads the window is an access: below)
                (and v (every #'spu-guest-step-p v) (list :let v)))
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
                             (let ((bytes (spu-guest-bytes insn fields pc))) (and bytes (cons :bytes bytes)))))))))))

  (defun spu-guest-steps (writes)
    "append WRITES (SPU-LET-ALL's), first the steps among them, in order: ((:step n) . expression), and ((:step n) :table
     name bits offset), the 16 aligned bytes at the byte OFFSET, a register's word, of the numbers of BITS bits in NAME's
     value, big-endian"
    (flet ((step-p (w) (and (consp (car w)) (eq (car (car w)) :step))))
      (dolist (w (remove-if-not #'step-p writes))
        (if (and (consp (cdr w)) (eq (second w) :table))
            (destructuring-bind (name bits offset) (cddr w)
              (spu-do :load (car w) (spu-table (coerce (symbol-value name) 'list) bits) offset))
            (spu-let (car w) (cdr w))))
      (spu-let-all (remove-if #'step-p writes))))

  (defun spu-guest-insn (word pc)
    "append the guest's WORD at PC, no branch"
    (spu-guest-emit (spu-guest-way word pc) pc))

  (defun spu-guest-emit (way pc)
    "append WAY, an instruction's at PC, no branch's"
    (progn
      (ecase (car way)
        (:let (spu-guest-steps (second way)))
        ;; (its part out of line comes back in the middle: SPU-GUEST-TIDY leaves it as it is)
        (:window (push '(:as-is) *spu-code*) (spu-guest-window (second way) (third way) pc) (push '(:tidy) *spu-code*))
        (:cell-load (unless (spu-guest-zero-p (second way)) (spu-fixed-load (second way) 4 (third way))))
        (:cell-store (spu-let 'guest-value (spu-words (second way))) (spu-fixed-store 'guest-value 4 (third way)))
        (:bytes (destructuring-bind (kind name at &rest rows) (cdr way) (spu-guest-run-bytes kind name at rows))))))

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

  (defun spu-guest-branch-reads (way)
    "append what the branch WAY reads and links, all before its slot may change it: taken, target"
    (destructuring-bind (test target link) (cdr way)
      (when test
        (spu-let 'taken (spu-words (if (and (eq (car test) '/=) (= (length test) 3))
                                       (isel::simp `(logxor ,(second test) ,(third test)))
                                       `(if ,test 1 0)))))
      (unless (spu-guest-target way)
        (spu-let 'target (spu-words (isel::simp `(logand ,target ,*spu-pc-mask*)))))
      (let ((name (second (car link))))
        (when (and link (not (spu-guest-zero-p name)))
          (spu-let name (spu-guest-wide name (cdr link)))))))

  (defun spu-guest-branch (way slot pc)
    "append the branch WAY at PC with its delay slot, the word SLOT -> does the code after it run too"
    (let ((test (second way)))
      (spu-guest-branch-reads way)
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

  (defun spu-guest-left-out (words leaders)
    "((address word reason) ...): the instructions in the blocks at LEADERS before which the program stops"
    (let ((out nil))
      (dolist (at leaders (sort out #'< :key #'first))
        (loop
          (let ((unit (spu-guest-unit words at)))
            (when (null unit)
              (let ((word (aref words (ash at -2))))
                (multiple-value-bind (way why) (spu-guest-way word at)
                  (pushnew (list at word (if way "its delay slot is the caller's" why)) out :key #'first)))
              (return))
            (setq at (spu-guest-next at (if (eq (car unit) :branch) 8 4)))
            (when (or (eq (car unit) :branch) (member at leaders)) (return)))))))

  (defun spu-guest-program (isa words entries &key (hints t) cells)
    "the SPU's program of ISA's code WORDS, a vector from the guest's address 0, where a run may start at each of
     ENTRIES -> its words from +SPU-PROGRAM+ on, the local store address to start at, the table's address, and
     what it leaves to the caller ((address word reason) ...); without HINTS no branch has one, for a comparison. CELLS: *SPU-GUEST-CELLS*"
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
          (dolist (table *spu-guest-tables*) (spu-do :load-rel (list :place-of (list :table table)) (list :pool table)))
          (setq *spu-code* (append in *spu-code*)))
        (push '(:align 16) *spu-code*)
        (loop for (r . v) in (spu-program-constants)
              do (push (list (list :pool r)) *spu-code*)
                 (push (cons :data (loop for k from 3 downto 0 collect (ldb (byte 32 (* 32 k)) v))) *spu-code*))
        ;; the guest's tables, and the address of each as a register finds it
        (dolist (table *spu-guest-tables*)
          (push (list (list :pool table)) *spu-code*)
          (push (list :data (list :table table) 0 0 0) *spu-code*))
        (loop for table in *spu-guest-tables*
              do (push '(:align 16) *spu-code*)
                 (push (list (list :table table)) *spu-code*)
                 (push (cons :data (spu-words-of (first table) (second table))) *spu-code*)
                 (push '(:align 16) *spu-code*))
        (part)
        ;; the table in front
        (setq *spu-code* (append (first parts) (second parts)
                                 (list (cons :data (loop for k to (ash +spu-window-mask+ -2) collect (list :at (* 4 k)))))))
        (values (spu-program-words +spu-program+)
                (cdr (assoc :start (spu-program-labels +spu-program+) :test #'equal))
                +spu-program+
                (spu-guest-left-out words leaders))))))
