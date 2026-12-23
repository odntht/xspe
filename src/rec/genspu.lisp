;;;; genspu.lisp - a guest's code as one program of the Cell's SPU: every instruction reachable from its entries.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest whose code and data are small enough lives in the local store whole (the RSP: 4 KiB of each), so its
;;;; blocks are made at once and never ask for one more. Each guest instruction is taken from its own DEFINSN:
;;;;
;;;;   - what it writes (GUEST-WRITES with the word's fields filled in) goes to SPU-LET-ALL (emitspu.lisp); a
;;;;     vector's values are SPU-GUEST-WRITES' (spuguest.lisp);
;;;;   - one that moves bytes between registers and the window, however many and wherever they go, is run on random
;;;;     bytes for each of the 16 places an address has in a quadword; what each byte that it writes is, among all that
;;;;     it could be, is a row of a table, and the access a gather by that row (SPU-GUEST-BYTES). Bytes that move
;;;;     between two registers are found the same way (SPU-GUEST-MOVED);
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
          ;; (N may be a field of the instruction that has no value yet)
          ((and (eq (car x) :reg) (or (integerp (second x)) (and (symbolp (second x)) (not (keywordp (second x)))))) (list :reg (list (spu-guest-gprs) (second x))))
          ((eq (car x) :rf) (list :reg (cdr x)))
          (t (cons (spu-guest-names (car x)) (spu-guest-names (cdr x))))))

  (defun spu-fold (x)
    "X with every operation on numbers alone done, of those of Lisp and core: a function of the machine is a call that
     the guest makes when it runs"
    (cond ((and (consp x) (eq (car x) 'quote) (integerp (second x))) (second x))
          ((or (atom x) (member (car x) '(quote :reg))) x)
          ((eq (car x) 'the) (spu-fold (third x)))
          ((eq (car x) 'declare) x)
          ((and (eq (car x) 'case) (integerp (spu-fold (second x))))
           (let* ((v (spu-fold (second x)))
                  (c (find-if (lambda (c) (if (listp (car c)) (member v (car c)) (or (member (car c) '(t otherwise)) (eql v (car c))))) (cddr x))))
             (spu-fold (if (rest (rest c)) `(progn ,@(rest c)) (second c)))))
          (t (let ((y (cons (if (consp (car x)) (spu-fold (car x)) (car x)) (mapcar #'spu-fold (cdr x)))))
               (cond ((and (eq (car y) 'if) (member (second y) '(t nil))) (if (second y) (third y) (fourth y)))
                     ((and (cdr y) (symbolp (car y)) (not (member (car y) '(setq setf incf decf)))
                           (member (symbol-package (car y)) (list (find-package :cl) (find-package :core)))
                           (every #'integerp (cdr y)))
                      (eval y))
                     (t y))))))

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

  (defun spu-assigned-p (v x)
    "does the code X assign the variable V"
    (and (consp x)
         (or (and (member (car x) '(setq incf decf)) (consp (cdr x)) (loop for y in (cdr x) by #'cddr thereis (eq y v)))
             (some (lambda (y) (spu-assigned-p v y)) (if (consp (car x)) x (cdr x))))))

  (defun spu-inline-lets (x)
    "X, the forms of a body, with what each LET and LET* in it binds in place of its name"
    (cond ((atom x) x)
          ((and (member (car x) '(let let*)) (consp (second x)) (every #'consp (second x)))
           (let ((rest (list (second x) (cddr x))))
             ;; one after the other: a LET's values do not name what it binds
             (let ((kept nil))
               (loop while (first rest)
                     do (destructuring-bind (v e) (first (first rest))
                          (if (spu-assigned-p v (second rest))
                              (progn (push (list v (spu-inline-lets e)) kept) (setq rest (list (rest (first rest)) (second rest))))
                              (setq rest (subst (spu-inline-lets e) v (list (rest (first rest)) (second rest)))))))
               (let ((body (spu-inline-lets (second rest))))
                 (cond (kept `(let* ,(reverse kept) ,@body)) ((rest body) `(progn ,@body)) (t (first body)))))))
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
            ((and (eq (car x) 'logand) (eq (second x) a) (integerp (third x)) (<= 0 (third x) 15)) (logand k (third x)))
            ;; the window's quadword that the address is in
            ((and (eq (car x) 'logand) (low (second x)) (eql (third x) (logandc2 +spu-window-mask+ 15)))
             `(wrap ,(integer-length +spu-window-mask+) (+ (wrap 32 (:reg :at)) ,(logandc2 (low (second x)) 15))))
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

  (defun spu-window-distance (x)
    "the distance of the byte at the window's address X from (:reg :at), a number or a form, or nil"
    (let* ((x (spu-fold x)) (y (and (consp x) (eq (car x) '+) (= (length x) 3) (third x)))
           (at '(wrap 32 (:reg :at))) (in (and (consp y) (eq (car y) 'wrap) (eql (second y) 12) (third y))))
      (cond ((equal in at) 0)
            ((and (consp in) (eq (car in) '+) (= (length in) 3) (equal (second in) at)) (third in)))))

  (defun spu-bytewise (w)
    "the writes that W, one of an instruction's, is with each access to the window of more than a byte as its bytes, the
     guest's order being the highest first. Such an access may stay in one aligned quadword, or stand where a test says
     that it ends before the window does; anywhere else it is left as it is, and nobody traces it"
    (labels ((plain (x)
               ;; the distance that the sum X is, not cut to the window
               (let ((x (spu-fold x)) (at '(wrap 32 (:reg :at)))) (cond ((equal x at) 0) ((and (consp x) (eq (car x) '+) (= (length x) 3) (equal (second x) at) (integerp (third x))) (third x)))))
             (distance (address free)
               ;; one that is not cut is as good where a test says that it is in the window
               (let ((d (spu-window-distance address))) (if (integerp d) d (and free (consp (spu-fold address)) (plain (third (spu-fold address)))))))
             (byte-at (address n free) `(+ ,(second (spu-fold address)) (wrap ,(integer-length +spu-window-mask+) (+ (wrap 32 (:reg :at)) ,(+ (distance address free) n)))))
             (inside-p (address bytes free)
               ;; FREE (distance . bytes): from that distance on so many bytes are known to be in the window
               (let ((d (distance address free)))
                 (and (integerp d) (or (<= (+ (mod d 16) bytes) 16) (and free (<= (car free) d) (<= (+ d bytes) (+ (car free) (cdr free))))))))
             (reads (x free)
               (cond ((atom x) x)
                     ((and (eq (car x) 'mem-read) (integerp (second x)) (> (second x) 8) (inside-p (third x) (floor (second x) 8) free))
                      `(logior ,@(loop for i below (floor (second x) 8) collect `(ash (mem-read 8 ,(byte-at (third x) i free)) ,(- (second x) 8 (* 8 i))))))
                     ;; (if (<= address n) wide bytes): the same value twice, says the prover
                     ((and (eq (car x) 'if) (= (length x) 4) (consp (second x)) (eq (car (second x)) '<=) (integerp (third (second x)))
                           (or (integerp (spu-window-distance `(+ 0 ,(second (second x))))) (plain (second (second x)))))
                      (let* ((d (let ((d (spu-window-distance `(+ 0 ,(second (second x)))))) (if (integerp d) d (plain (second (second x))))))
                             (a (reads (third x) (cons d (- (1+ +spu-window-mask+) (third (second x)))))) (b (reads (fourth x) free)) (named (spu-named b nil)))
                        (if (and named (null (remove :at (spu-registers-in (list 'progn a b)))) (spu-trace-proved-p a named nil)) a (list 'if (second x) a b))))
                     (t (cons (reads (car x) free) (reads (cdr x) free))))))
      (let ((v (reads (cdr w) nil)))
        (if (and (equal (car w) '(:effect mem-write)) (integerp (second v)) (> (second v) 8) (inside-p (third v) (floor (second v) 8) nil))
            (loop for i below (floor (second v) 8)
                  collect (list (car w) 'mem-write 8 (byte-at (third v) i nil) `(bit-field ,(fourth v) ,(- (second v) 8 (* 8 i)) 8)))
            (list (cons (car w) v))))))

  (defun spu-window-offset (x)
    "SPU-WINDOW-DISTANCE where it is a number from 0 to 31, or nil"
    (let ((n (spu-window-distance x))) (and (integerp n) (< -1 n 32) n)))

  (defvar *spu-memory* nil "the window's byte at a distance, for SPU-NUMBERED")

  (defun spu-memory-at (n) (if (< -1 n 32) (funcall *spu-memory* n) (throw 'spu-numbered nil)))

  (defun spu-numbered (x memory registers)
    "the value of X where the window's byte at the distance n has the value (MEMORY n) and a register (REGISTERS name);
     nil when it reads any other byte"
    (labels ((walk (x)
               (cond ((atom x) x)
                     ((and (eq (car x) 'mem-read) (eql (second x) 8))
                      (let ((n (or (spu-window-distance (third x)) (throw 'spu-numbered nil))))
                        (if (integerp n) (spu-memory-at n) `(spu-memory-at ,(walk n)))))
                     ((eq (car x) :reg) (funcall registers (second x)))
                     (t (cons (walk (car x)) (walk (cdr x)))))))
      (let ((*spu-memory* memory))
        (catch 'spu-numbered (eval (walk x))))))

  (defun spu-from-bytes (f) (let ((v 0)) (dotimes (p 16 v) (setq v (logior (ash v 8) (ldb (byte 8 0) (funcall f p)))))))

  (defconstant +spu-trials+ 8)

  (defun spu-noise (trial k)
    "a byte that looks random, the same for the same TRIAL and K"
    (let* ((x (ldb (byte 32 0) (* (+ (* 1000003 (1+ trial)) (* 7919 k)) 2654435761))) (x (ldb (byte 32 0) (* (logxor x (ash x -15)) 2246822519))))
      (ldb (byte 8 13) x)))

  (defun spu-register-bytes (name)
    "the bytes that a gather finds of the guest's register NAME: 16, or those of its word, which come first"
    (floor (spu-guest-bits name) 8))

  (defun spu-trial (x trial names)
    "the value of X where the window's bytes and the registers NAMES have TRIAL's random bytes"
    (spu-numbered x (lambda (n) (spu-noise trial n))
                  (lambda (r) (let ((v (spu-from-bytes (lambda (p) (spu-noise trial (+ 32 (* 16 (or (position r names :test #'equal) 99)) p))))) (w (spu-guest-bits r)))
                                (if (= w 128) v (ldb (byte w 0) (ash v -96)))))))

  (defun spu-signals (names)
    "every byte that could be written -> what it is, by its values in all trials: (:mem n) the window's byte n, from the
     address's quadword on; (:high n) and (:low n) the two bytes of a 16-bit lane that is that byte 7 bits up;
     (:reg name b) byte B of a register of NAMES; (:turned name b) the same of it turned left by one bit; :zero"
    (let ((out (make-hash-table :test 'equal)))
      (flet ((signal (what f) (let ((key (loop for trial below +spu-trials+ collect (funcall f trial))))
                                (unless (gethash key out) (setf (gethash key out) what)))))
        (signal :zero (lambda (trial) (declare (ignore trial)) 0))
        (dotimes (n 32)
          (signal (list :mem n) (lambda (trial) (spu-noise trial n)))
          (signal (list :high n) (lambda (trial) (ash (spu-noise trial n) -1)))
          (signal (list :low n) (lambda (trial) (ldb (byte 8 0) (ash (spu-noise trial n) 7)))))
        (loop for name in names for i from 0
              do (flet ((at (trial b) (spu-noise trial (+ 32 (* 16 i) (logand b 15)))))
                   (dotimes (b (spu-register-bytes name))
                     (signal (list :reg name b) (lambda (trial) (at trial b)))
                     (when (= (spu-guest-bits name) 128)
                       (signal (list :turned name b) (lambda (trial) (logior (ldb (byte 8 0) (ash (at trial b) 1)) (ash (at trial (1+ b)) -7)))))))))
      out))

  (defun spu-traced (x bytes names signals)
    "what each of the BYTES bytes of X's value is, the highest first (SPU-SIGNALS), or :other"
    (let ((values (loop for trial below +spu-trials+ collect (or (spu-trial x trial names) (return-from spu-traced nil)))))
      (loop for p from (1- bytes) downto 0
            collect (gethash (mapcar (lambda (v) (ldb (byte 8 (* 8 p)) v)) values) signals :other))))

  (defun spu-signal-value (what names)
    "the byte that WHAT, one of SPU-SIGNALS's, is, over the named bytes of SPU-NAMED"
    (labels ((mem (n) (list :slot (spu-named-byte n)))
             (reg (name b) (let ((bits (spu-guest-bits name))) `(bit-field ,(spu-named-register name names) ,(- bits 8 (* 8 (logand b 15))) 8))))
      (if (eq what :zero)
          0
          (destructuring-bind (kind a &optional b) what
            (ecase kind
              (:mem (mem a))
              (:high `(ash ,(mem a) -1))
              (:low `(wrap 8 (ash ,(mem a) 7)))
              (:reg (reg a b))
              (:turned `(logior (wrap 8 (ash ,(reg a b) 1)) (ash ,(reg a (1+ b)) -7))))))))

  (defun spu-named-byte (n) (intern (format nil "BYTE-~D" n) :rec))

  (defun spu-named-register (name names)
    (let ((i (position name names :test #'equal)) (bits (spu-guest-bits name)))
      (if (= bits 128) (list :reg (intern (format nil "R~D" i) :rec)) (list :slot (intern (format nil "W~D" i) :rec)))))

  (defun spu-named (x names)
    "X with a name of its own for each of the window's bytes and for each register it reads, or nil when it reads a byte
     whose place is not known"
    (catch 'spu-numbered
      (labels ((walk (x)
                 (cond ((atom x) x)
                       ;; a map over the numbers of a constant (LPV: the lane's own), lane by lane: a place may hang on them
                       ((and (eq (car x) 'vmap) (integerp (second x)) (integerp (fourth x)) (= (length x) 4)
                             (consp (third x)) (eq (car (third x)) 'lambda) (= (length (third x)) 3))
                        (destructuring-bind (w (l (v) body) c) (cdr x)
                          (declare (ignore l))
                          `(logior ,@(loop for i below (floor 128 w)
                                           collect `(ash (wrap ,w ,(walk (spu-fold (subst (ldb (byte w (* w i)) c) v body)))) ,(* w i))))))
                       ((and (eq (car x) 'mem-read) (eql (second x) 8))
                        (let ((n (spu-window-distance (third x))))
                          (unless (and (integerp n) (< -1 n 32)) (throw 'spu-numbered nil))
                          (list :slot (spu-named-byte n))))
                       ((eq (car x) :reg) (spu-named-register (second x) names))
                       (t (cons (walk (car x)) (walk (cdr x)))))))
        (walk x))))

  (defun spu-trace-proved-p (x value names)
    "is X, for every value of the bytes and registers it reads, VALUE, over SPU-NAMED's names? By the prover"
    (let ((named (spu-named x names)))
      (and named
           (eq :proved (car (prove-same named value :reg-width 128
                                        :slots (append (loop for n below 32 collect (cons (spu-named-byte n) 8))
                                                       (loop for n in names unless (= (spu-guest-bits n) 128) collect (cons (second (spu-named-register n names)) (spu-guest-bits n))))))))))

  (defun spu-row-value (row names)
    "the number that ROW's bytes make, the highest first"
    (let ((v 0)) (loop for what in row for p downfrom (1- (length row)) do (setq v `(logior ,v (ash ,(spu-signal-value what names) ,(* 8 p))))) v))

  (defun spu-traced-word (x names signals)
    "X, a value of 32 bits: (:word down signed (:mem n) ...), the 1, 2 or 4 bytes of the window that it is, which stand
     on top of a word that then goes DOWN bits down, with its sign where SIGNED; nil for any other"
    (let* ((row (spu-traced x 4 names signals)) (n (or (position-if-not (lambda (w) (and (consp w) (eq (car w) :mem))) (reverse row)) 4)))
      (when (member n '(1 2 4))
        (let ((rest (subseq row 0 (- 4 n))) (from (nthcdr (- 4 n) row)))
          (cond ((every (lambda (w) (eq w :zero)) rest) (list* :word (- 32 (* 8 n)) nil from))
                ((loop for trial below 32
                       always (let ((v (spu-trial x trial names))) (= v (ldb (byte 32 0) (sext (* 8 n) (ldb (byte (* 8 n) 0) v))))))
                 (list* :word (- 32 (* 8 n)) t from)))))))

  (defvar *spu-unproved* nil "what a trace found and the prover did not: (instruction fields place), (register value)")

  (defun spu-guest-bytes (insn fields pc)
    "how INSN moves bytes between registers and the window: (:load address (register row ...) ...) or (:store address row
     ...), a row for each place 0 to 15 of the address in its quadword. A load's row says what each of the register's 16
     bytes becomes, a store's what each of the window's 32 bytes from the quadword's first on does (SPU-SIGNALS), nil:
     what it was, or for a register of 32 bits SPU-TRACED-WORD's; (:nothing) when it writes nowhere, at any place (LRV,
     element 15). Found by running INSN's body on random bytes, then proved for all; nil for an instruction that does
     anything else, or (*SPU-UNPROVED*) whose row has no proof"
    (let ((form (spu-address-let (first (isel::insn-canon insn)))) (loads nil) (stores nil) (all nil) (names nil))
      (unless form (return-from spu-guest-bytes nil))
      (destructuring-bind (a address body) form
        (dotimes (k 16)
          (let* ((code (spu-write-out (spu-fold (spu-at-place (sublis fields body) a k))))
                 (writes (loop for w in (isel::drop-place-reads (guest-writes insn (guest-assumptions insn) :canon (list code)))
                               append (spu-bytewise (cons (spu-place (spu-fold (car w))) (spu-guest-names (spu-fold (cdr w))))))))
            (push writes all)
            (dolist (n (spu-registers-in (list* 'progn (mapcar #'cdr writes)))) (unless (eq n :at) (pushnew n names :test #'equal)))
            (dolist (w writes) (when (eq (car (car w)) :reg) (pushnew (second (car w)) names :test #'equal)))))
        (unless (every #'spu-guest-file names) (return-from spu-guest-bytes nil))
        (let ((signals (spu-signals names)) (k 15))
         (flet ((proved (x value)
                  ;; the trials found it; whether it is so for every value is the prover's to say
                  (unless (spu-trace-proved-p x value names)
                    (push (list (insn-name insn) fields k) *spu-unproved*)
                    (return-from spu-guest-bytes nil))))
          (dolist (writes all)
            (let ((row (make-list 32 :initial-element nil)))
              (dolist (w (reverse writes))
                (cond ((equal (car w) '(:effect mem-write))
                       (destructuring-bind (op n where v) (cdr w)
                         (declare (ignore op))
                         (let ((to (and (eql n 8) (spu-window-offset where))) (what (car (spu-traced v 1 names signals))))
                           (unless (and to what (not (eq what :other))) (return-from spu-guest-bytes nil))
                           (proved v (spu-signal-value what names))
                           (setf (nth to row) what))))
                      ((not (eq (car (car w)) :reg)) (return-from spu-guest-bytes nil))))
              (push row stores))
            (dolist (w (isel::latest-writes (remove :reg writes :key #'caar :test-not #'eq)))
              (let* ((name (second (car w))) (word (= (spu-guest-bits name) 32))
                     (row (cond (word (spu-traced-word (cdr w) names signals))
                                ((= (spu-guest-bits name) 128) (spu-traced (cdr w) 16 names signals)))))
                (when (or (null row) (member :other row)) (return-from spu-guest-bytes nil))
                (proved (cdr w) (if word
                                    (let ((v (spu-row-value (cdddr row) names)) (bits (* 8 (length (cdddr row)))))
                                      (if (third row) `(wrap 32 (sext ,bits ,v)) v))
                                    (spu-row-value row names)))
                (let ((e (or (assoc name loads :test #'equal) (car (push (cons name (make-list 16 :initial-element nil)) loads)))))
                  (setf (nth k (cdr e)) (if word row (loop for what in row for p from 0 collect (if (equal what (list :reg name p)) nil what)))))))
            (decf k))))
        (let ((at (spu-guest-fill address fields pc)) (loads (loop for (name . rows) in loads collect (cons name (mapcar (lambda (row) (or row (make-list 16 :initial-element nil))) rows)))))
          (cond ((every #'null all) (list :nothing))
                ((notany (lambda (row) (some #'identity row)) stores) (and loads (list* :load at loads)))
                ((null loads) (list* :store at stores)))))))

  (defun spu-address-let (form)
    "FORM, a body, as (a address body): A the first name in it that a LET binds to a value of a register, and what is
     done with it, the other LETs gone; nil when there is none. (A LET's bindings one after the other: none names another.)"
    (labels ((find-let (x)
               (cond ((atom x) nil)
                     ((and (member (car x) '(let let*)) (consp (second x)) (consp (first (second x)))
                           (spu-subform :reg (list 'progn (second (first (second x))))))
                      x)
                     (t (or (find-let (car x)) (find-let (cdr x)))))))
      (let ((let (find-let form)))
        (when let
          (destructuring-bind (a address) (first (second let))
            (list a address (spu-inline-lets (subst (if (or (rest (second let)) (rest (cddr let))) `(let* ,(rest (second let)) ,@(cddr let)) (third let))
                                                    let form :test #'eq))))))))

  (defun spu-table (numbers bits)
    "the register with the address of the table of NUMBERS, each of BITS bits, which the program has once"
    (pushnew (list numbers bits) *spu-guest-tables* :test #'equal)
    (list :place-of (list :table (list numbers bits))))

  (defun spu-controls (rows)
    "the register that holds, for the address in guest-at, its row of ROWS, 16 lists of 16 numbers"
    (spu-let 'row '(vmap 32 (lambda (x) (logand (wrap 32 (ash x 4)) 240)) (:reg guest-at)))
    (spu-do :load 'control (spu-table (apply #'append rows) 8) 'row)
    'control)

  (defun spu-control (f) (spu-constant (spu-from-bytes f)))

  (defun spu-by-place (controls)
    "the register with the one of CONTROLS, 16 lists of 16 numbers, for the address in guest-at: a constant when they
     are all one"
    (if (every (lambda (c) (equal c (first controls))) controls)
        (spu-control (lambda (p) (nth p (first controls))))
        (spu-controls controls)))

  (defvar *spu-turned* nil "T while an access is written whose rows are all one, once its quadword is turned to the address")

  (defun spu-guest-quads (at far)
    "guest-at: the address AT; q: its quadword, with *SPU-TURNED* turned so that the byte at AT is the first; with FAR
     next and q2: the one after it"
    (spu-guest-address at)
    (spu-do :load-at 'q 'guest-at 0)
    (when *spu-turned* (spu-let 'q `(rotl 128 (:reg q) (* 8 (bit-field ,(spu-word 'guest-at) 0 4)))))
    (when far
      (spu-window-address 'next 'guest-at 16)
      (spu-do :load-at 'q2 'next 0)))

  (defun spu-guest-run-word (at name rows)
    "append a load of the register NAME of 32 bits that SPU-GUEST-BYTES found"
    (destructuring-bind (down signed) (subseq (first rows) 1 3)
      (let* ((places (mapcar (lambda (row) (mapcar #'second (nthcdr 3 row))) rows)) (far (some (lambda (p) (some (lambda (n) (>= n 16)) p)) places)))
        (unless (every (lambda (row) (equal (subseq row 0 3) (subseq (first rows) 0 3))) rows) (spu-refuse "a word of one kind here and of another there: ~S" rows))
        (spu-guest-quads at far)
        (spu-gather (if (= down 0) name 'bytes) 'q (if far 'q2 'q)
                    (spu-by-place (mapcar (lambda (p) (append p (make-list (- 16 (length p)) :initial-element 0))) places)))
        (unless (= down 0) (spu-word-down name 'bytes down signed)))))

  (defun spu-word-down (to from down signed)
    "TO: each word of the register FROM, DOWN bits down, with its sign where SIGNED"
    (spu-let to (if signed
                    `(vmap 32 (lambda (x) (wrap 32 (ash (sext 32 x) ,(- down)))) (:reg ,from))
                    `(vmap 32 (lambda (x) (ash x ,(- down))) (:reg ,from)))))

  (defun spu-guest-run-load (at loads)
    "append a load that SPU-GUEST-BYTES found: LOADS ((register row ...) ...)"
    (if (and (null (rest loads)) (eq (car (find-if #'consp (rest (first loads)))) :word))
        (unless (spu-guest-zero-p (car (first loads))) (spu-guest-run-word at (car (first loads)) (rest (first loads))))
        (spu-guest-run-vectors at loads)))

  (defun spu-guest-run-vectors (at loads)
    "the same for registers of 128 bits"
    (flet ((kind (what) (if (consp what) (car what) what)))
      (let* ((all (loop for (nil . rows) in loads append rows)) (kinds (remove-duplicates (loop for row in all append (mapcar #'kind row))))
             (split (or (member :high kinds) (member :low kinds))) (far nil)
             ;; where each byte of the window goes first: to the place it has in its register, or, split in two, to the
             ;; upper byte of its lane
             (first (loop for k below 16
                          collect (let ((place (make-list 16 :initial-element nil)))
                                    (loop for (nil . rows) in loads
                                          do (loop for what in (nth k rows) for p from 0
                                                   when (consp what)
                                                     do (let ((to (if split (logandc2 p 1) p)))
                                                          (unless (and (member (nth to place) (list nil (second what)))
                                                                       (if split (eq (car what) (if (evenp p) :high :low)) (eq (car what) :mem)))
                                                            (spu-refuse "bytes of a load that no two gathers place: ~S" loads))
                                                          (when (>= (second what) 16) (setq far t))
                                                          (setf (nth to place) (second what)))))
                                    place))))
        (when (and (member :zero kinds) (member nil kinds)) (spu-refuse "a load with zeros and the register's own bytes: ~S" loads))
        (spu-guest-quads at far)
        (if (and (not far) (not split) (= (length loads) 1) (not (member :zero kinds)))
            ;; one gather of the quadword and the register itself
            (let ((name (car (first loads))))
              (spu-gather name 'q name (spu-by-place (mapcar (lambda (place) (loop for n in place for p from 0 collect (or n (+ 16 p)))) first))))
            (progn
              (spu-gather 'bytes 'q (if far 'q2 'q) (spu-by-place (mapcar (lambda (place) (mapcar (lambda (n) (or n 0)) place)) first)))
              (when split (spu-let 'bytes '(vmap 16 (lambda (x) (ash (logand x #xFF00) -1)) (:reg bytes))))
              (loop for (name . rows) in loads
                    do (if (every (lambda (row) (every #'consp row)) rows)
                           (spu-move name 'bytes)
                           (spu-gather name 'bytes (if (member :zero kinds) (spu-constant 0) name)
                                       (spu-by-place (mapcar (lambda (row) (loop for what in row for p from 0 collect (if (consp what) p (+ 16 p)))) rows))))))))))

  (defun spu-guest-payload (what to place)
    "TO: the bytes WHAT (SPU-SIGNALS), the Ith at (PLACE i) -> ((byte . place) ...)"
    (let ((places (loop for w in what for i from 0 collect (cons w (funcall place i)))) (from nil) (so-far nil))
      (flet ((source-of (w) (if (consp w) (list (first w) (second w)) w)))
        (dolist (w what) (pushnew (source-of w) from :test #'equal))
        (dolist (f (reverse from) places)
          (let ((source (cond ((eq f :zero) (spu-constant 0))
                              ((eq (car f) :reg) (second f))
                              (t (spu-turn 'turned (second f) 1) 'turned))))
            (spu-gather to (or so-far source) source
                        (spu-control (lambda (p) (let ((w (car (rassoc p places))))
                                                   (cond ((and w (equal (source-of w) f)) (+ 16 (if (consp w) (third w) 0)))
                                                         (so-far p) (t 0))))))
            (setq so-far to))))))

  (defun spu-guest-run-store (at rows)
    "append a store that SPU-GUEST-BYTES found: ROWS, one for each place"
    ;; the bytes it stores, each once, in one register first
    (let* ((what (remove nil (remove-duplicates (apply #'append rows) :test #'equal))) (from nil) (far (some (lambda (row) (some #'identity (nthcdr 16 row))) rows)))
      (when (> (length what) 16) (spu-refuse "a store of ~D different bytes" (length what)))
      (dolist (w what) (pushnew (if (consp w) (list (first w) (second w)) w) from :test #'equal))
      (let ((from (reverse from)) (payload nil) (places nil))
        (if (and (= (length from) 1) (consp (first from)) (eq (car (first from)) :reg))
            ;; bytes of one register as they are: it is that register
            (setq payload (second (first from)) places (mapcar (lambda (w) (cons w (third w))) what))
            (setq payload 'payload places (spu-guest-payload what 'payload #'identity)))
        (spu-guest-quads at far)
        (flet ((controls (from) (mapcar (lambda (row) (loop for w in (subseq row from (+ from 16)) for p from 0 collect (if w (cdr (assoc w places :test #'equal)) (+ 16 p)))) rows)))
          (when far
            (spu-gather 'merged payload 'q2 (spu-by-place (controls 16)))
            (spu-do :store-at 'merged 'next 0))
          (spu-gather 'merged payload 'q (spu-by-place (controls 0)))
          (spu-do :store-at 'merged 'guest-at 0)))))

  ;;; ---- an access whose address is a multiple of what it needs -------------------------------------------------
  ;;;
  ;;; At such an address it stays in one quadword, and its rows are one row, moved by the address: no table.

  (defun spu-row-moved (row k by)
    "ROW, a load's for the place K, with each byte of the window's K less, as for a quadword turned to the address (BY
     T), or a store's with each place K less; nil when one of them is not in this quadword"
    (if (eq by :load)
        (mapcar (lambda (w)
                  (cond ((not (and (consp w) (member (car w) '(:mem :high :low)))) w)
                        ((< -1 (- (second w) k) (- 16 k)) (list (car w) (- (second w) k)))
                        (t (return-from spu-row-moved nil))))
                row)
        (progn (when (or (some #'identity (subseq row 0 k)) (some #'identity (nthcdr 16 row))) (return-from spu-row-moved nil))
               (append (nthcdr k row) (make-list k :initial-element nil)))))

  (defun spu-simple-access (kind rows)
    "-> the least of 1, 2, 4, 8 and 16 that the address has to be a multiple of for ROWS, a list for each of the places 0
     to 15, to be one row moved, and that row; nil for none"
    (dolist (s '(1 2 4 8 16))
      (let* ((moved (loop for k below 16 by s for row in (loop for r in rows for k from 0 when (= (mod k s) 0) collect r) collect (spu-row-moved row k kind))))
        (when (and (notany #'null moved) (every (lambda (m) (equal m (first moved))) moved))
          (return (values s (first moved)))))))

  (defun spu-guest-simple (bytes)
    "BYTES, SPU-GUEST-BYTES's, for an address that is a multiple of the first value: the number, and a function that
     appends the access; nil when it has no such form"
    (destructuring-bind (kind at &rest rows) bytes
      (if (eq kind :load)
          (let ((s 1) (loads nil))
            (dolist (l rows)
              (multiple-value-bind (one row) (spu-simple-access :load (mapcar (lambda (row) (if (eq (car row) :word) (nthcdr 3 row) row)) (rest l)))
                (unless one (return-from spu-guest-simple nil))
                (setq s (max s one))
                (push (cons (first l) (let ((r (if (eq (car (second l)) :word) (append (subseq (second l) 0 3) row) row))) (make-list 16 :initial-element r))) loads)))
            ;; (one that needs more of the address than another is one row at the other's multiples too)
            (values s (lambda () (let ((*spu-turned* (< s 16))) (spu-guest-run-load at (nreverse loads))))))
          (multiple-value-bind (s row) (spu-simple-access :store rows)
            (when s
              (let ((n (or (position nil row) 16)))
                (cond ((= s 16) (values 16 (lambda () (spu-guest-run-store at (make-list 16 :initial-element row)))))
                      ((and (<= n s) (member n '(1 2 4 8)) (notany #'identity (nthcdr n row)))
                       (values s (lambda () (spu-guest-run-insert at (subseq row 0 n))))))))))))

  (defun spu-guest-run-insert (at what)
    "append a store of the 1, 2, 4 or 8 bytes WHAT (SPU-SIGNALS) at AT, a multiple of their number"
    (let* ((n (length what)) (first (if (= n 8) 0 (- 4 n)))
           (from (remove-duplicates (mapcar (lambda (w) (if (consp w) (list (first w) (second w)) w)) what) :test #'equal)))
      (spu-guest-address at)
      (spu-do :load-at 'q 'guest-at 0)
      (let ((value (if (and (= (length from) 1) (consp (first from)) (eq (car (first from)) :reg)
                            (loop for w in what for i from first always (eql (third w) i)))
                       (second (first from))
                       ;; to where the insertion takes them
                       (progn (spu-guest-payload what 'payload (lambda (i) (+ first i))) 'payload))))
        (spu-emit-plan (sublis `(((:reg v) . (:reg ,value)) ((:reg a) . (:reg guest-at))) (spu-store-plan n) :test #'equal) 'merged)
        (spu-do :store-at 'merged 'guest-at 0))))

  ;;; ---- bytes that move between registers ----------------------------------------------------------------------

  (defun spu-guest-moved (name x)
    "how X, the value of the guest's register NAME, is made of whole bytes of at most two registers (MFC2, MTC2): (a b
     control down signed): the bytes that CONTROL names of A and B (SPU-GATHER), then each word DOWN bits down, with its
     sign where SIGNED; nil when it is not. Found by its values on random bytes, then proved for all"
    (let* ((names (spu-registers-in x)) (bytes (spu-register-bytes name)))
      (when (and (<= 1 (length names) 2) (member bytes '(4 16)) (every (lambda (n) (member (spu-register-bytes n) '(4 16))) names))
        (let* ((row (spu-traced x bytes names (spu-signals names)))
               ;; a vector register that gets zeros too (from r0) takes them from a constant, its second source
               (zeros (and (= bytes 16) (null (rest names)) (member :zero row)))
               (n (if zeros bytes (or (position-if-not #'consp (reverse row)) bytes)))
               (control (mapcar (lambda (w) (cond ((and zeros (eq w :zero)) 16) ((and (consp w) (eq (first w) :reg)) (+ (third w) (* 16 (position (second w) names :test #'equal)))) (t -1)))
                                (nthcdr (- bytes n) row))))
          (when (and (member n '(1 2 4 16)) (notany #'minusp control))
            (let* ((down (* 8 (- bytes n)))
                   (signed (and (< n bytes)
                                (every (lambda (trial)
                                         (let ((v (spu-trial x trial names))) (= v (ldb (byte (* 8 bytes) 0) (sext (* 8 n) (ldb (byte (* 8 n) 0) v))))))
                                       (loop for trial below 32 collect trial)))))
              (when (and (or (= n bytes) signed (every (lambda (w) (eq w :zero)) (subseq row 0 (- bytes n))))
                         (let ((v (spu-row-value (nthcdr (- bytes n) row) names)))
                           (or (spu-trace-proved-p x (if signed `(wrap ,(* 8 bytes) (sext ,(* 8 n) ,v)) v) names)
                               (progn (push (list name x) *spu-unproved*) nil))))
                (list (first names) (or (second names) (and zeros (spu-constant 0)) (first names)) (append control (make-list (- 16 n) :initial-element 0)) down signed))))))))

  (defun spu-guest-run-moved (name moved)
    "append MOVED (SPU-GUEST-MOVED) into the register NAME"
    (destructuring-bind (a b control down signed) moved
      (spu-gather (if (= down 0) name 'bytes) a b (spu-control (lambda (p) (nth p control))))
      (unless (= down 0) (spu-word-down name 'bytes down signed))))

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

  (defvar *spu-guest-pc-readers* (make-hash-table :test 'eq) "a DEFINSN -> (t) or (nil), whether what it does depends on its address")

  (defun spu-guest-reads-pc-p (word)
    (let ((insn (word-insn *spu-guest* word)))
      (and insn
           (car (or (gethash insn *spu-guest-pc-readers*)
                    (setf (gethash insn *spu-guest-pc-readers*)
                          (list (labels ((has (x) (or (eq x 'isel::pc) (and (consp x) (or (has (car x)) (has (cdr x)))))))
                                  (and (has (guest-writes insn (guest-assumptions insn) :static-pc t)) t)))))))))

  (defvar *spu-guest-ways* (make-hash-table :test 'equal) "(isa word pc cells) -> SPU-GUEST-FIND-WAY's, PC nil where nothing depends on it")

  (defun spu-guest-way (word pc)
    "how the guest's WORD at PC runs here: (:branch test target link), expressions, TEST nil for always; (:bytes ...),
     SPU-GUEST-BYTES's; SPU-GUEST-CELL's; (:let writes), SPU-LET-ALL's; nil: it
     is the caller's"
    (let ((key (list *spu-guest* word (and (spu-guest-reads-pc-p word) pc) *spu-guest-cells*)))
      (multiple-value-bind (way found) (gethash key *spu-guest-ways*)
        (if found
            (values (car way) (cdr way))
            (let* ((way (spu-guest-find-way word pc)) (why (if way (spu-guest-refused way pc) "no way of its own here")))
              (setf (gethash key *spu-guest-ways*) (cons (and (null why) way) why))
              (values (and (null why) way) why))))))

  (defvar *spu-aligned* nil "the guest addresses of the accesses that the block now written may take as aligned: it has tested them")

  (defun spu-guest-refused (way pc)
    "why WAY, an instruction's at PC, cannot be written after all (a value that no SPU instruction covers), or nil: it is
     written once, to nowhere"
    (let ((*spu-code* nil) (*spu-cold* nil) (*spu-guest-tables* nil) (*spu-stop-pc* pc) (*spu-stop-back* 0))
      (spu-refused (if (eq (car way) :branch) (spu-guest-branch-reads way) (spu-guest-emit way pc)))))

  (defun spu-guest-step-p (w)
    "is W, one of SPU-GUEST-WRITES', a table's quadword or a value of the guest's registers and steps alone"
    (or (and (consp (cdr w)) (eq (second w) :table))
        (and (spu-guest-plain-p (cdr w))
             (every (lambda (n) (and (consp n) (or (eq (car n) :step) (spu-guest-file n)))) (spu-registers-in (cdr w))))))

  (defun spu-guest-find-way (word pc)
    (multiple-value-bind (insn fields) (spu-guest-decode word)
      (if (null insn)
          nil
          (or (let ((v (spu-guest-writes *spu-guest* word)))
                ;; (one that reads the window is an access: below)
                (and v (every #'spu-guest-step-p v) (list :let v)))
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
                      ((and (= (length writes) 1) (spu-guest-register-write-p (first writes))
                            (some (lambda (n) (> (spu-guest-bits n) 32)) (cons (second (car (first writes))) (spu-registers-in (cdr (first writes))))))
                       (let* ((name (second (car (first writes)))) (moved (spu-guest-moved name (cdr (first writes)))))
                         (cond ((spu-guest-zero-p name) (list :let nil))
                               (moved (list :moved name moved)))))
                      ((every #'spu-guest-register-write-p writes)
                       (list :let (loop for (place . x) in writes for name = (second place)
                                        unless (spu-guest-zero-p name) collect (cons name (spu-guest-wide name x)))))
                      (t (or (spu-guest-cell writes)
                             (let ((bytes (spu-guest-bytes insn fields pc))) (and bytes (if (eq (car bytes) :nothing) (list :let nil) (cons :bytes bytes))))))))))))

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
        (:cell-load (unless (spu-guest-zero-p (second way)) (spu-fixed-load (second way) 4 (third way))))
        (:cell-store (spu-let 'guest-value (spu-words (second way))) (spu-fixed-store 'guest-value 4 (third way)))
        (:bytes (multiple-value-bind (s run) (spu-guest-simple (cdr way))
                  (if (and s (or (= s 1) (member pc *spu-aligned*)))
                      (funcall run)
                      (destructuring-bind (kind at &rest rows) (cdr way)
                        (if (eq kind :load) (spu-guest-run-load at rows) (spu-guest-run-store at rows))))))
        (:moved (spu-guest-run-moved (second way) (third way))))))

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

  (defvar *spu-linked* nil "the guest's registers that the program's calls link")

  (defun spu-guest-branch-reads (way &optional label)
    "append what the branch WAY reads and links, all before its slot may change it: taken, or for one to a register's
     address pc and code, where it goes and the address of its code, with the hint that the branch at LABEL goes there"
    (destructuring-bind (test target &rest link) (cdr way)
      (declare (ignore link))
      (when test
        (spu-let 'taken (spu-words (if (and (eq (car test) '/=) (= (length test) 3))
                                       (isel::simp `(logxor ,(second test) ,(third test)))
                                       `(if ,test 1 0)))))
      (unless (spu-guest-target way)
        (spu-let 'pc (spu-words (isel::simp `(logand ,target ,*spu-pc-mask*))))
        ;; the address of its code, soon, so that the hint has its time
        (spu-let-word 'table +spu-program+)
        (spu-do :load 'entry 'table 'pc)
        (spu-let 'code `(rotl 128 (:reg entry) (* 8 (bit-field ,(spu-word 'pc) 0 4))))
        ;; a return goes most often to behind the last link: LINKED is the address of that code, at once
        (when label (spu-aim label (if (and *spu-linked* (every (lambda (r) (member r *spu-linked* :test #'equal)) (spu-registers-in target))) 'linked 'code)))
        ;; none: the program stops before the branch, of which nothing has happened yet
        (let ((none (spu-label)) (pc *spu-stop-pc*) (back *spu-stop-back*))
          (spu-do :branch-if-zero 'code none)
          (spu-out-of-line none (spu-stop-code pc +spu-stop-caller+ back))))
      (spu-guest-link way label)))

  (defun spu-guest-link (way hint)
    "append what the branch WAY links; with HINT also where the code behind it is, for the hint of a return"
    (let* ((link (fourth way)) (name (second (car link))))
      (when (and link (not (spu-guest-zero-p name)))
        (spu-let name (spu-guest-wide name (cdr link)))
        (let ((to (spu-fold (cdr link))))
          (when (and hint (integerp to)) (spu-move 'linked (list :place-of (list :at (logand to *spu-pc-mask*)))))))))

  (defparameter *spu-guest-grow* 32 "the instructions from which on a block ends where another begins")

  (defun spu-guest-written (way)
    "the guest's registers that WAY, no branch's, writes"
    (case (car way)
      (:let (mapcar #'car (second way)))
      ((:cell-load :moved) (list (second way)))
      (:bytes (and (eq (second way) :load) (mapcar #'car (cdddr way))))))

  (defun spu-guest-known (unit pc known)
    "KNOWN, ((register . number) ...), what links have written into registers, after UNIT at PC"
    (let ((link (and (eq (car unit) :branch) (fourth (second unit)))))
      (flet ((less (known way) (let ((names (spu-guest-written way))) (remove-if (lambda (k) (member (car k) names :test #'equal)) known))))
        (if (eq (car unit) :branch)
            (let* ((to (and link (spu-fold (cdr link)))) (name (second (car link))) (known (remove name known :key #'car :test #'equal)))
              (less (if (integerp to) (acons name to known) known) (spu-guest-way (third unit) (spu-guest-next pc 4))))
            (less known (spu-guest-way (second unit) pc))))))

  (defun spu-guest-known-target (way known)
    "the guest address to which the branch WAY goes when that is known, with KNOWN of SPU-GUEST-KNOWN; else nil"
    (or (spu-guest-target way)
        (let ((x (spu-fold (sublis (mapcar (lambda (k) (cons (list :reg (car k)) (cdr k))) known) (third way) :test #'equal))))
          (and (integerp x) (logand x *spu-pc-mask*)))))

  (defun spu-guest-branch (way slot pc)
    "append the branch WAY at PC with its delay slot, the word SLOT -> does the code after it run too"
    (let ((test (second way)) (label (spu-label)))
      (spu-guest-branch-reads way label)
      (spu-guest-insn slot (spu-guest-next pc 4))
      (cond ((not (spu-guest-target way))
             ;; to where the table says; the branch has a label, which the hint names (SPU-GUEST-BRANCH-READS)
             (push (list label) *spu-code*)
             (spu-do :jump 'code)
             nil)
            ;; (:from pc) says where the guest's branch stands, for SPU-GUEST-HINT
            (test (push (list (list :from pc)) *spu-code*) (spu-do :branch-if-nonzero 'taken (list :at (spu-guest-target way))) t)
            (t (push (list (list :from pc)) *spu-code*) (spu-do :branch (list :at (spu-guest-target way))) nil))))

  (defparameter *spu-temporaries-most* 36 "the temporaries that a block may have, so that the constants keep some registers")

  (defun spu-guest-tidy (code hints)
    "CODE, a block's items, last first, each straight piece of it through SPU-TIDY -> the same order; with HINTS, its
     last branch has one where SPU-GUEST-HINT says"
    (let ((out nil) (piece nil) (elsewhere nil) (hint (and hints (spu-guest-hint code))))
      (setq code (remove (spu-from-label code) code :test #'eq))
      (unless hints (setq code (remove-if (lambda (i) (and (symbolp (car i)) (not (keywordp (car i))) (eq (car (spu-facts-effect (car i))) :aim))) code)))
      (when hint
        ;; a label at the branch, and the hint in the last straight piece before it
        (setq code (list* (first code) (list (second hint)) (rest code))))
      (flet ((done (&optional last)
               (when (or piece (and last hint))
                 ;; (the label of the block, too, stands at a pair's begin)
                 (setq out (if (and out (null (cdr (first out)))) (list* (first out) '(:even 8) (rest out)) (cons '(:even 8) out)))
                 (multiple-value-bind (items where)
                     (spu-tidy (reverse piece) (lambda (name) (or (spu-guest-file name) (member name '(left given link pc reason taken code linked))))
                               *spu-temporaries-most* :hint (and last hint) :read-only '(taken code))
                   (setq elsewhere where)
                   (dolist (i items) (push i out))))
               (setq piece nil)))
        (dolist (i (reverse code) (progn (done) out))
          (cond ((and hint (eq (car i) (second hint))) (done t) (push i out))
                ((and (cdr i) (or (spu-goes-on-p i) (eq (car (car (spu-facts (car i)))) :jump)))
                 ;; the branch that ends the block reads `taken` or `code` where it is
                 (done)
                 (push (cons (car i) (loop for (f . o) in (cdr i) collect (cons f (or (cdr (assoc o elsewhere)) o)))) out))
                ((or (null (cdr i)) (member (car (car (spu-facts (car i)))) '(:branch :jump))) (done) (push i out))
                (t (push i piece)))))))

  (defun spu-from-label (code) (find-if (lambda (i) (and (null (cdr i)) (consp (car i)) (eq (car (car i)) :from))) code))

  (defun spu-guest-hint (code)
    "the hint, (:hint label target), of CODE, a block's items, last first, for the branch that ends it when it goes to
     another block always, or goes back: a loop's; else nil"
    (let* ((last (first code)) (to (cdr (find-if #'spu-label-p (cdr last) :key #'cdr)))
           (from (spu-from-label code)))
      (and (consp to) (eq (car to) :at)
           (or (eq (car (car (spu-facts (car last)))) :branch) (and from (<= (second to) (second (car from)))))
           (list :hint (spu-label) to))))

  (defun spu-goes-on-p (item)
    "is ITEM a branch to another block of the guest's"
    (some (lambda (o) (and (consp (cdr o)) (eq (cadr o) :at))) (cdr item)))

  (defun spu-guest-sum (x)
    "X, a value of 32 bits as SPU-WORDS makes it or before: (register . number), the register plus the number, or
     (nil . number), or nil for any other"
    (let ((x (isel::simp x)))
      (labels ((sum (x reg)
                 ;; REG: what the variable of a VMAP stands for
                 (cond ((integerp x) (cons nil x))
                       ((atom x) (and reg (cons reg 0)))
                       ((eq (car x) :reg) (cons (second x) 0))
                       ((and (eq (car x) 'wrap) (eql (second x) 32)) (sum (third x) reg))
                       ((and (eq (car x) '+) (= (length x) 3))
                        (let ((a (sum (second x) reg)) (b (sum (third x) reg)))
                          (and a b (not (and (car a) (car b))) (cons (or (car a) (car b)) (+ (cdr a) (cdr b))))))
                       ((and (eq (car x) 'vmap) (eql (second x) 32) (= (length x) 4)) (sum (third (third x)) (second (fourth x))))
                       ((and (eq (car x) 'vsplat) (eql (second x) 32)) (sum (third x) nil)))))
        (sum x nil))))

  (defun spu-guest-alignment (units)
    "UNITS, a block's: -> ((register number multiple) ...), what has to be a multiple of what at the block's begin, and
     the guest addresses of the accesses that then have their simple form"
    (let ((now (make-hash-table :test 'equal)) (needs nil) (pcs nil))
      (labels ((value (sum)
                 ;; (register . number) of the block's begin, (nil . number), or nil
                 (cond ((null sum) nil)
                       ((null (car sum)) sum)
                       (t (multiple-value-bind (v found) (gethash (car sum) now)
                            (if found (and v (cons (car v) (+ (cdr v) (cdr sum)))) sum)))))
               (unit (word pc)
                 (let ((way (spu-guest-way word pc)))
                   (case (car way)
                     (:let (let ((new (loop for (name . x) in (second way) collect (cons name (value (spu-guest-sum x))))))
                             (loop for (name . v) in new do (setf (gethash name now) v))))
                     (:cell-load (setf (gethash (second way) now) nil))
                     (:moved (setf (gethash (second way) now) nil))
                     (:bytes
                      (let ((s (spu-guest-simple (cdr way))) (v (value (spu-guest-sum (third way)))))
                        (when (and s (> s 1) v)
                          (cond ((car v) (push (list (car v) (mod (cdr v) 16) s) needs) (push pc pcs))
                                ;; a constant address: known here
                                ((= (mod (cdr v) s) 0) (push pc pcs))))
                        (when (eq (second way) :load) (loop for (name . nil) in (cdddr way) do (setf (gethash name now) nil)))))))))
        (loop for (pc kind x slot) in units
              do (if (eq kind :insn)
                     (unit x pc)
                     (let ((link (fourth x))) ; a :branch's, or a :through's
                       (when link (setf (gethash (second (car link)) now) nil))
                       (unit slot (spu-guest-next pc 4))))))
      ;; for each register and number the greatest multiple
      (let ((out nil))
        (loop for (name c s) in needs
              do (let ((e (find-if (lambda (e) (and (equal (first e) name) (= (mod (- (second e) c) (max s (third e))) 0))) out)))
                   (if e (setf (third e) (max s (third e))) (push (list name c s) out))))
        (values out pcs))))

  (defun spu-guest-test-alignment (needs label)
    "append the branch to LABEL, taken when one of NEEDS (SPU-GUEST-ALIGNMENT) does not hold"
    (let ((most (reduce #'max (mapcar #'third needs))) (so-far nil))
      (loop for (name c s) in needs
            do (let ((x (cond ((and (= (mod c s) 0) (= s most)) 'x0)
                              ((= (mod c s) 0) `(logand x0 ,(1- s)))
                              ((= s most) `(wrap 32 (+ x0 ,c)))
                              (t `(logand (wrap 32 (+ x0 ,c)) ,(1- s))))))
                 (if so-far
                     (progn (unless (eq x 'x0) (spu-let 'term `(vmap 32 (lambda (x0) ,x) (:reg ,name))))
                            (spu-let 'unaligned `(logior (:reg unaligned) (:reg ,(if (eq x 'x0) name 'term)))))
                     (spu-let 'unaligned (if (eq x 'x0) `(:reg ,name) `(vmap 32 (lambda (x0) ,x) (:reg ,name)))))
                 (setq so-far t)))
      (spu-let 'unaligned `(vmap 32 (lambda (x0) (logand x0 ,(1- most))) (:reg unaligned)))
      (spu-do :branch-if-nonzero 'unaligned label)))

  (defvar *spu-slow* nil "the guest addresses of the blocks that have a second version for any address, at (:slow pc)")

  (defun spu-guest-block (words pc leaders &key slow)
    "append the block at PC -> the guest address of what runs after it, or nil. When a test at its begin spares the
     tables of its accesses it is the version for aligned addresses, and PC is noted in *SPU-SLOW*; with SLOW the other"
    (let ((units nil) (at pc) (n 0) (caller nil) (on t) (known nil))
      ;; its instructions, up to a branch, one of the caller's, or the next block. While it is short it goes on: into the
      ;; next block, and to where a jump goes that always goes there, a return behind a call of this block among them
      (loop
        (let* ((unit (spu-guest-unit words at)) (branch (eq (car unit) :branch)) (short (< n *spu-guest-grow*)))
          (when (null unit) (setq caller t) (return))
          (let ((to (and branch short (null (second (second unit))) (spu-guest-known-target (second unit) known))))
            (when (and to (or (= to at) (= to (spu-guest-next at 4)) (assoc to units))) (setq to nil))
            (push (cons at (if to (cons :through (rest unit)) unit)) units)
            (setq known (spu-guest-known unit at known))
            (incf n (if branch 2 1))
            (setq at (or to (spu-guest-next at (if branch 8 4))))
            (when (or (and branch (not to)) (assoc at units) (and (not short) (member at leaders))) (return)))))
      (push (list (list (if slow :slow :at) pc)) *spu-code*)
      (setq *spu-aligned* nil)
      (unless slow
        (multiple-value-bind (needs pcs) (spu-guest-alignment (reverse units))
          (setq *spu-aligned* pcs)
          (when needs
            (spu-guest-test-alignment needs (list :slow pc))
            (push pc *spu-slow*))))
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
            (ecase kind
              (:insn (spu-guest-insn x upc) (incf done))
              ;; a jump to what stands next: its link and its slot
              (:through (spu-guest-link x t) (spu-guest-insn slot (spu-guest-next upc 4)) (incf done 2))
              (:branch (setq on (spu-guest-branch x slot upc)))))))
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

  (defun spu-guest-resident (blocks)
    "the constants and addresses that get a register, a table: those that most of BLOCKS, each block's items, name, as
     many as the guest's own registers and the temporaries leave room for. One in a block that goes back counts as 8"
    (let ((uses (make-hash-table :test 'equal)) (names (make-hash-table :test 'equal)) (resident (make-hash-table :test 'equal)))
      (dolist (block blocks)
        (let ((here nil) (weight (if (spu-guest-hint block) 8 1)))
          (dolist (item block)
            (when (and (cdr item) (not (member (car item) '(:align :even :idle :data :hint))))
              (loop for (nil . o) in (cdr item)
                    unless (or (integerp o) (spu-label-p o))
                      do (cond ((and (consp o) (member (car o) '(:constant :place-of))) (pushnew o here :test #'equal))
                               ((spu-guest-file o) (setf (gethash o names) t))))))
          (dolist (o here) (incf (gethash o uses 0) weight))))
      (let* ((room (- 128 (hash-table-count names) *spu-temporaries-most* 20)) (all (spu-table-list uses)))
        ;; the most used first, those used alike in the list's order
        (loop for n in (sort (remove-duplicates (mapcar #'cdr all)) #'>)
              do (loop for (o . m) in all when (and (= m n) (< (hash-table-count resident) room)) do (setf (gethash o resident) n))))
      resident))

  (defun spu-guest-program (isa words entries &key (hints t) cells)
    "the SPU's program of ISA's code WORDS, a vector from the guest's address 0, where a run may start at each of
     ENTRIES -> its words from +SPU-PROGRAM+ on, the local store address to start at, the table's address, and
     what it leaves to the caller ((address word reason) ...); without HINTS no branch has one, for a comparison. CELLS: *SPU-GUEST-CELLS*"
    (setq *spu-guest* isa *spu-guest-cells* cells *spu-guest-tables* nil *spu-code* nil *spu-cold* nil *spu-resident* :all *spu-slow* nil
          *spu-registers* (list (cons 'caller-stack 1) (cons 'link 0)))
    (let ((leaders (spu-guest-leaders words entries)) (control (find-control isa)) (parts nil))
      (let ((names nil))
        (dolist (pc leaders)
          (let ((at pc))
            (loop (let ((unit (spu-guest-unit words at)))
                    (when (null unit) (return))
                    (when (eq (car unit) :branch)
                      (let ((name (second (car (fourth (second unit)))))) (when (and name (not (spu-guest-zero-p name))) (pushnew name names :test #'equal)))
                      (return))
                    (setq at (spu-guest-next at 4))
                    (when (member at leaders) (return))))))
        (setq *spu-linked* names))
      (flet ((part () (setq *spu-code* (spu-with-pool *spu-code*)) (spu-number-registers) (push *spu-code* parts) (setq *spu-code* nil))
             (held () (setq *spu-code* (spu-with-pool *spu-code*)) (spu-number-registers) (loop for (name . nil) in *spu-registers* when (spu-guest-file name) collect name))
             (pc-place (key) (values (spu-slot (car (getf control key))))))
        (let ((raw nil))
          (dolist (pc leaders)
            (setq *spu-code* nil)
            (let ((next (spu-guest-block words pc leaders)))
              ;; the next block stands right after this one unless its address is lower
              (unless (or (null next) (eql next (second (member pc leaders)))) (spu-do :branch (list :at next))))
            (push *spu-code* raw))
          ;; the other versions, out of the way
          (dolist (pc (reverse *spu-slow*))
            (setq *spu-code* nil)
            (let ((next (spu-guest-block words pc leaders :slow t)))
              (when next (spu-do :branch (list :at next))))
            (push *spu-code* raw))
          (setq *spu-resident* (spu-guest-resident raw) *spu-code* nil)
          (dolist (code (reverse raw)) (setq *spu-code* (append (spu-guest-tidy code hints) *spu-code*))))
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
        (when *spu-linked* (spu-let-word 'linked 0))
        (spu-fixed-load 'pc 4 (pc-place :pc))
        (spu-do :branch :dispatch)
        (let ((in *spu-code*))
          (setq *spu-code* (list '(:start)))
          (loop for (name . nil) in (spu-table-list *spu-resident*) do (spu-do :load-rel name (list :pool name)))
          (setq *spu-code* (append in *spu-code*)))
        (setq *spu-code* (spu-with-pool *spu-code*))
        (spu-number-registers)
        ;; the pool: each constant and address that a load names; an address stands for the guest's table there
        (push '(:align 16) *spu-code*)
        (let ((names nil))
          (dolist (item (append *spu-code* (first parts)))
            (dolist (o (cdr item)) (when (and (consp o) (consp (cdr o)) (eq (cadr o) :pool)) (pushnew (third o) names :test #'equal))))
          (dolist (name names)
            (push (list (list :pool name)) *spu-code*)
            (push (cons :data (if (eq (car name) :constant)
                                  (loop for k from 3 downto 0 collect (ldb (byte 32 (* 32 k)) (second name)))
                                  (list (second name) 0 0 0)))
                  *spu-code*)))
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
