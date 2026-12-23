;;;; devreg.lisp - a device's registers, each declared once: its storage, reset, decode, and a table for who asks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For registers that a processor reaches at an address. A register that arrives as a word of a command stream
;;;; (GX, the RSX) is an instruction and stays one.
;;;;
;;;;   (defdevice NAME
;;;;     :size BYTES              ; the window, a power of two: an address is taken modulo it
;;;;     :width 32                ; what the bus gives in one access, and each register's width
;;;;     :lanes t                 ; a write has a mask of the bits written (nil: it is always the whole word)
;;;;     :state (STRUCT VAR)      ; the registers are slots of STRUCT, VAR the instance in the bodies; without it: globals
;;;;     :include DEVICE          ; a derived device (it needs :state): DEVICE's registers and its own
;;;;     :rest FORM               ; what an offset with no register, and a :wo register, read (0)
;;;;     :rest-moves t)           ; and that moves with time (:moves, below)
;;;;
;;;;   (defdevreg DEVICE NAME OFFSET     ; or (OFFSET :count N :stride BYTES): NAME takes an index, I in the bodies
;;;;     :reset V
;;;;     :keep MASK               ; the bits that a write stores, the others read 0; without it: all, or what :fields says
;;;;     :access :rw              ; or :ro (a write stores nothing, the device does), :wo
;;;;     :slot t                  ; it keeps a value though nothing above says so (a :ro register with a :read of its own)
;;;;     :fields ((NAME LOW [WIDTH [KIND ...]]) ...)
;;;;     :read FORM               ; the value read, in place of the stored one
;;;;     :read-acts t             ; a read changes something (a semaphore, a FIFO). Without it a read is taken to change nothing
;;;;     :moves t                 ; what is read moves with time alone, with no access and no event between (a clock, the bytes
;;;;                              ; left of a sound). Without it the value stands still until one of the two
;;;;     :write (FORM ...)        ; what a write does, after the value is stored
;;;;     :replaces t)             ; the register of this name that the included device has
;;;;
;;;;   (define-device-access DEVICE)     ; after the last register: storage, NAME-REGISTERS-RESET, NAME-READ, NAME-WRITE
;;;;
;;;; A field's KIND says what is no plain storage:
;;;;
;;;;   none              stored by a write
;;;;   :ro               stored, by the device alone
;;;;   :w1c              stored; a 1 written clears the bit
;;;;   :clear-by BIT     stored; field bit K is cleared by a 1 at BIT + K
;;;;   :clear-set BIT [BOTH]   stored; field bit K is cleared by a 1 at BIT + 2K and set by a 1 at BIT + 2K + 1. When both are 1
;;;;                     it is set; with BOTH :keep it stays as it was
;;;;   :is FORM          FORM's number, computed at each read; nothing is stored
;;;;   :act (FORM ...)   a 1 written runs the forms; nothing is stored, and the bit reads as another field's or 0
;;;;
;;;; In a body, V is the word written, the bits outside the mask from the register before; OLD is the register before;
;;;; WRITTEN is the word with the bits outside the mask 0. What a 1 does (:w1c, :clear-by, :clear-set, :act) goes by WRITTEN: a
;;;; byte written beside a bit that is 1 does not write it. The order is fixed: the store, the :act fields from bit 0 up,
;;;; then :write.
;;;;
;;;;   (devreg DEVICE NAME [INDEX])          the register as a place
;;;;   (devfield DEVICE NAME FIELD [INDEX])  a stored field of it, read
;;;;   (set-devfield DEVICE NAME FIELD VALUE [INDEX])
;;;;
;;;; so that no other code names an offset or a bit's number. A derived device that gives a register a name that its
;;;; included device has must say :REPLACES, and one that says it must find such a register: a slip is an error.
;;;;
;;;; (DEVICE-REGISTERS 'NAME) is the table at compile time, for a test (tests/core/devsweep.lisp), a trace, or a recompiler,
;;;; which stores into a register itself where DEVREG-PLAIN-STORE says that a write does nothing else. DEVREG-READ-CHANGES-P
;;;; says whether a read does something, DEVREG-MOVES-P whether the value moves with time: where neither is so, a loop that only
;;;; waits for a register may wait for the next event, and a copy of it made before stays right until then.
;;;;
;;;;   (define-quiet-reads NAME (DEVICE BASE BYTES) ...)     where each device's window is, repeated over BYTES from BASE:
;;;;                                    (NAME address) -> 1 where a read changes nothing and what it gives stands still
;;;;
;;;; Not built: a register narrower or wider than the bus's word.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(defdevice defdevreg define-device-access define-quiet-reads devreg devfield set-devfield device-registers devreg-plain-store devreg-read-changes-p devreg-moves-p devreg-place))

  (defvar *devices* nil "((NAME . plist) ...): DEFDEVICE's options, :REGS the registers in offset order")

  (defun device-entry (name)
    (or (assoc name *devices* :test #'same-name-p)
        (error "no device ~A is declared (DEFDEVICE); there are ~{~A~^, ~}" name (mapcar #'car *devices*))))

  (defun device-registers (name)
    "the registers of the device NAME in the order of their offsets, a plist each"
    (getf (cdr (device-entry name)) :regs))

  (defun device-register (device name)
    (or (find name (device-registers device) :key (lambda (r) (getf r :name)) :test #'same-name-p)
        (error "the device ~A has no register ~A; it has ~{~A~^, ~}" device name
               (mapcar (lambda (r) (getf r :name)) (device-registers device)))))

  (defun device-declare (name options)
    (destructuring-bind (&key size (width 32) lanes state include (rest 0) rest-moves) options
      (unless (and (integerp size) (= (logcount size) 1)) (error "defdevice ~A: :size ~X is no power of two" name size))
      (unless (= width 32) (error "defdevice ~A: :width ~S, and only 32 is built" name width))
      (unless (or (null state) (and (= (length state) 2) (every #'symbolp state)))
        (error "defdevice ~A: :state ~S is not (STRUCT VAR)" name state))
      (when include
        (let ((base (cdr (device-entry include))))
          (unless (and state (getf base :state))
            (error "defdevice ~A :include ~A: both need :state, as one struct holds both devices' registers" name include))
          (unless (same-name-p (second state) (second (getf base :state)))
            (error "defdevice ~A: its bodies call the instance ~A, and ~A's call it ~A" name (second state) include
                   (second (getf base :state))))))
      (setq *devices*
            (cons (list name :package (package-name *package*) :size size :lanes lanes :state state :include include :rest rest :rest-moves rest-moves
                        :regs (when include (copy-list (device-registers include))))
                  (remove name *devices* :key #'car :test #'same-name-p)))
      name))

  ;; ---- a field: (NAME LOW WIDTH KIND ARGUMENT BOTH) -----------------------------------------------------------------

  (defun field-mask (f) (ash (- (ash 1 (third f)) 1) (second f)))

  (defun field-written (f)
    "the bits of a written word that the field F reads"
    (ecase (fourth f)
      ((nil :w1c :act) (field-mask f))
      ((:ro :is) 0)
      (:clear-by (ash (- (ash 1 (third f)) 1) (fifth f)))
      (:clear-set (ash (- (ash 1 (* 2 (third f))) 1) (fifth f)))))

  (defun fields-mask (r &rest kinds)
    (reduce #'logior (mapcar #'field-mask (remove-if-not (lambda (f) (member (fourth f) kinds)) (getf r :fields)))))

  (defun parse-field (where f)
    (destructuring-bind (name low &optional (width 1) kind argument (both :set)) f
      (unless (and (integerp low) (integerp width) (< 0 width) (<= 0 low) (<= (+ low width) 32))
        (error "~A: the field ~A is at bits ~A, width ~A, of a word of 32" where name low width))
      (unless (member kind '(nil :ro :w1c :clear-by :clear-set :is :act))
        (error "~A: the field ~A has the kind ~S; there are :ro, :w1c, :clear-by, :clear-set, :is and :act" where name kind))
      (when (and (member kind '(:clear-by :clear-set))
                 (not (and (integerp argument) (<= 0 argument) (<= (+ argument (if (eq kind :clear-set) (* 2 width) width)) 32))))
        (error "~A: the field ~A is changed by the bits from ~S of a word of 32" where name argument))
      (unless (or (eq both :set) (and (eq both :keep) (eq kind :clear-set)))
        (error "~A: the field ~A, both bits written: ~S is not :set or :keep of a :clear-set" where name both))
      (when (and (eq kind :act) (/= width 1)) (error "~A: the action ~A has ~D bits; an action is one" where name width))
      (list name low width kind argument both)))

  (defun check-fields (where fields)
    "two fields may share a bit when one of them is for the read and the other for the write"
    (flet ((clash (what mask)
             (loop for (f . more) on fields
                   do (dolist (g more)
                        (unless (= 0 (logand (funcall mask f) (funcall mask g)))
                          (error "~A: the fields ~A and ~A both ~A the bits ~X" where (first f) (first g) what
                                 (logand (funcall mask f) (funcall mask g))))))))
      (clash "read as" (lambda (f) (if (eq (fourth f) :act) 0 (field-mask f))))
      (clash "take" #'field-written)
      (loop for (f . more) on fields
            do (when (find (first f) more :key #'first :test #'same-name-p)
                 (error "~A: two fields are called ~A" where (first f))))))

  ;; ---- a register ---------------------------------------------------------------------------------------------------

  (defun reg-offsets (r) (loop for i below (getf r :count) collect (+ (getf r :offset) (* i (getf r :stride)))))

  (defun reg-stored (r)
    "the bits that a write stores as they are written"
    (cond ((eq (getf r :access) :ro) 0)
          ((getf r :keep))
          ((getf r :fields) (fields-mask r nil))
          (t #xFFFFFFFF)))

  (defun reg-slot-p (r)
    "does the register keep something: a write's bits, or the device's?"
    (or (/= 0 (reg-stored r))
        (/= 0 (fields-mask r :ro :w1c :clear-by :clear-set))
        (getf r :slot)
        (and (eq (getf r :access) :ro) (null (getf r :read)) (null (getf r :fields)))))

  (defun device-add-register (device name offset options)
    (destructuring-bind (&key (reset 0) keep (access :rw) slot fields (read nil read-p) read-acts moves write replaces) options
      (let* ((d (device-entry device)) (where (format nil "defdevreg ~A ~A" device name))
             (at (if (consp offset) offset (list offset))) (regs (getf (cdr d) :regs)))
        (destructuring-bind (base &key (count 1) (stride 4)) at
          (unless (and (integerp base) (<= 0 base) (= 0 (mod base 4)) (integerp count) (< 0 count) (integerp stride)
                       (< 0 stride) (= 0 (mod stride 4)) (< (+ base (* stride (- count 1))) (getf (cdr d) :size)))
            (error "~A: ~:[~S~;~X~] is no multiple of 4 in a window of ~X bytes" where (integerp offset) offset (getf (cdr d) :size)))
          (unless (member access '(:rw :ro :wo)) (error "~A: :access ~S is not :rw, :ro or :wo" where access))
          (when (and keep fields) (error "~A: :keep and :fields both say what a write stores" where))
          (when (and keep (eq access :ro)) (error "~A: :keep ~X, and a write to a :ro register stores nothing" where keep))
          (when (and read-acts (not read-p)) (error "~A: :read-acts, and no :read says what a read does" where))
          (when (and moves (or (eq access :wo) (not (or read-p (find :is fields :key #'fourth)))))
            (error "~A: :moves, and nothing computes what a read gives" where))
          (when (and read-p (eq access :wo)) (error "~A: a :wo register reads the device's :rest, and here is :read" where))
          (let* ((fs (mapcar (lambda (f) (parse-field where f)) fields))
                 (r (list :name name :owner (first d) :offset base :count count :indexed (consp offset) :stride stride
                          :reset reset :keep keep :access access :fields fs :read (when read-p (list read)) :read-acts read-acts :moves moves :write write
                          :slot slot
                          :given (list offset options)))
                 (old (find name regs :key (lambda (x) (getf x :name)) :test #'same-name-p)))
            (check-fields where fs)
            (cond ((and old (same-name-p (getf old :owner) (first d)) (not (equal (getf old :given) (getf r :given))))
                   (error "~A: the register is declared twice, and not alike" where))
                  ((and old (not replaces) (not (same-name-p (getf old :owner) (first d))))
                   (error "~A: the included device ~A has a register of this name; to change it say :replaces t" where
                          (getf old :owner)))
                  ((and replaces (null old))
                   (error "~A: :replaces, and the included device ~A has no register of this name" where
                          (or (getf (cdr d) :include) "(none)"))))
            ;; one that replaces another keeps its value in the slot there is
            (when (and old replaces (not (same-name-p (getf old :owner) (first d))) (reg-slot-p old))
              (unless (= (getf old :count) count) (error "~A: ~D registers replace ~D" where count (getf old :count)))
              (setq r (list* :slot-of (or (getf old :slot-of) (getf old :owner)) r)))
            (unless (or (reg-slot-p r) (eql reset 0))
              (error "~A: :reset ~X, and the register keeps nothing" where reset))
            (setq regs (remove old regs))
            (dolist (x regs)
              (let ((both (intersection (reg-offsets x) (reg-offsets r))))
                (when both (error "~A: the register ~A is at offset ~X too" where (getf x :name) (first both)))))
            (setf (getf (cdr d) :regs)
                  (sort (cons r regs) #'< :key (lambda (x) (getf x :offset)))))))
      name))

  ;; ---- what is made of it -------------------------------------------------------------------------------------------

  (defun device-symbol (device fmt &rest names)
    "a symbol of the package that declares DEVICE (its name may be another's: PI is Common Lisp's)"
    (intern (apply #'format nil fmt names) (getf (cdr (device-entry device)) :package)))

  (defun reg-variable (device r) (device-symbol device "*~A-~A*" (first (device-entry device)) (getf r :name)))

  (defun devreg-place (device name &optional index)
    "the form that is the register NAME of DEVICE, a place"
    (let* ((d (device-entry device)) (r (device-register device name)) (state (getf (cdr d) :state)))
      (unless (reg-slot-p r) (error "~A's register ~A keeps nothing: it is no place" device name))
      (when (and index (not (getf r :indexed))) (error "~A's register ~A is one, and an index is given: ~S" device name index))
      (when (and (getf r :indexed) (null index)) (error "~A's register ~A is one of ~D: which?" device name (getf r :count)))
      (let ((slot (if state
                      (let ((owner (device-entry (or (getf r :slot-of) (getf r :owner)))))
                        (list (device-symbol (first owner) "~A-~A" (first (getf (cdr owner) :state)) (getf r :name))
                              (second state)))
                      (reg-variable device r))))
        (if index `(aref ,slot ,index) slot))))

  (defun stored-field (device name field)
    (let ((f (find field (getf (device-register device name) :fields) :key #'first :test #'same-name-p)))
      (unless f (error "~A's register ~A has no field ~A" device name field))
      (when (member (fourth f) '(:is :act)) (error "~A's ~A ~A is not stored" device name field))
      f))

  (defun reg-read-form (device r index)
    (let ((slot (when (reg-slot-p r) (devreg-place device (getf r :name) index))) (rest (getf (cdr (device-entry device)) :rest)))
      (cond ((eq (getf r :access) :wo) rest)
            ((getf r :read) (first (getf r :read)))
            (t (let ((made (loop for (nil low width kind form) in (getf r :fields)
                                 when (eq kind :is)
                                   collect `(ash (logand ,form ,(- (ash 1 width) 1)) ,low))))
                 (cond ((null made) (or slot 0))
                       ((and (null slot) (null (cdr made))) (first made))
                       (t `(logior ,@(when slot (list slot)) ,@made))))))))

  (defun reg-store-form (r)
    "the register's value after a write of V over OLD, WRITTEN the bits that are really written"
    (let* ((stored (reg-stored r)) (kept (logandc2 (fields-mask r nil :ro :w1c :clear-by :clear-set) stored)) (new nil) (clear nil) (set nil))
      (setq new (cond ((= stored #xFFFFFFFF) 'v)
                      ((= stored 0) (if (= kept 0) 0 'old))
                      ((= kept 0) `(logand v ,stored))
                      (t `(logior (logand old ,kept) (logand v ,stored)))))
      (let ((w1c (fields-mask r :w1c))) (unless (= w1c 0) (push `(logand written ,w1c) clear)))
      (flet ((bit-at (word from to) `(ash (logand ,word ,(ash 1 from)) ,(- to from))))
        (loop for (nil low width kind bit both) in (getf r :fields)
              do (case kind
                   (:clear-by (push `(ash (logand written ,(ash (- (ash 1 width) 1) bit)) ,(- low bit)) clear))
                   (:clear-set
                    ;; both bits of a pair 1, and the field stays: each only where the other is 0
                    (let* ((pairs (loop for k below width sum (ash 1 (+ bit (* 2 k)))))
                           (c (if (eq both :keep) `(logand written (lognot (ash (logand written ,(ash pairs 1)) -1))) 'written))
                           (s (if (eq both :keep) `(logand written (lognot (ash (logand written ,pairs) 1))) 'written)))
                      (dotimes (k width)
                        (push (bit-at c (+ bit (* 2 k)) (+ low k)) clear)
                        (push (bit-at s (+ bit (* 2 k) 1) (+ low k)) set)))))))
      (when clear (setq new `(logand ,new (lognot (logior ,@(reverse clear))))))
      (when set (setq new `(logior ,new ,@(reverse set))))
      new))

  (defun reg-write-forms (device r index)
    "what a write of the word WORD, of its bits MASK for a device with lanes, does"
    (let* ((lanes (getf (cdr (device-entry device)) :lanes))
           (slot (when (reg-slot-p r) (devreg-place device (getf r :name) index)))
           (acts (loop for (nil low nil kind forms) in (sort (copy-list (getf r :fields)) #'< :key #'second)
                       when (eq kind :act) collect `(when (logbitp ,low written) ,@forms)))
           (new (when (and slot (not (eq (getf r :access) :ro))) (reg-store-form r)))
           (body (append (when new `((setf ,slot (wrap 32 ,new)))) acts (getf r :write))))
      (when body
        (let ((v (device-symbol device "V")) (old (device-symbol device "OLD")) (written (device-symbol device "WRITTEN")))
          `((let* ((,old ,(or slot 0))
                   (,written ,(if lanes '(logand word mask) 'word))
                   (,v ,(if lanes `(logior (logand ,old (lognot mask)) ,written) written)))
              (declare (type u32 ,old ,v ,written) (ignorable ,old ,v ,written))
              ,@(subst written 'written (subst v 'v (subst old 'old body)))))))))

  (defun reg-clause (device r forms)
    "the CASE clause of the register R, FORMS a function of its index's form; nil when there is nothing to do"
    (let* ((keys (mapcar (lambda (o) (ash o -2)) (reg-offsets r))) (i (device-symbol device "I"))
           (step (ash (getf r :stride) -2)) (body (funcall forms (when (getf r :indexed) i))))
      (when body
        (if (getf r :indexed)
            `(,keys (let ((,i (floor (- at ,(first keys)) ,step)))
                      (declare (type u32 ,i) (ignorable ,i))
                      ,@body))
            `(,keys ,@body)))))

  (defun device-storage-forms (device)
    (let* ((d (device-entry device)) (state (getf (cdr d) :state)) (include (getf (cdr d) :include))
           (own (remove-if-not (lambda (r) (and (reg-slot-p r) (null (getf r :slot-of)) (same-name-p (getf r :owner) (first d))))
                               (device-registers device))))
      (flet ((value (r) (if (getf r :indexed)
                            `(make-array ,(getf r :count) :element-type '(unsigned-byte 32) :initial-element ,(getf r :reset))
                            (getf r :reset)))
             (type-of-reg (r) (if (getf r :indexed) `(simple-array u32 (,(getf r :count))) 'u32)))
        (if state
            (let ((struct (first state)))
              `((defstruct (,struct (:conc-name ,(device-symbol device "~A-" struct))
                                    ,@(when include `((:include ,(first (getf (cdr (device-entry include)) :state))))))
                  ,@(mapcar (lambda (r) `(,(getf r :name) ,(value r) :type ,(type-of-reg r))) own))))
            (loop for r in own
                  append `((declaim (type ,(type-of-reg r) ,(reg-variable device r)))
                           (defparameter ,(reg-variable device r) ,(value r))))))))

  (defun device-reset-forms (device)
    (loop for r in (remove-if-not #'reg-slot-p (device-registers device))
          collect (if (getf r :indexed)
                      `(dotimes (k ,(getf r :count)) (setf ,(devreg-place device (getf r :name) 'k) ,(getf r :reset)))
                      `(setf ,(devreg-place device (getf r :name)) ,(getf r :reset)))))

  (defun devreg-read-changes-p (device offset)
    "does a read at OFFSET change anything (:read-acts)?"
    (let ((r (find-if (lambda (x) (member offset (reg-offsets x))) (device-registers device))))
      (and r (getf r :read-acts) t)))

  (defun devreg-moves-p (device offset)
    "does what a read at OFFSET gives move with time alone (:moves, :rest-moves)?"
    (let ((r (find-if (lambda (x) (member offset (reg-offsets x))) (device-registers device))))
      (and (if (and r (not (eq (getf r :access) :wo))) (getf r :moves) (getf (cdr (device-entry device)) :rest-moves)) t)))

  (defun devreg-plain-store (device offset)
    "what a write of a whole word at OFFSET does when it does no more than keep bits: the place and the bits, (PLACE MASK);
     nil when it does more, or keeps nothing"
    (let ((r (find-if (lambda (x) (member offset (reg-offsets x))) (device-registers device))))
      (when (and r (reg-slot-p r) (not (eq (getf r :access) :ro)) (null (getf r :write))
                 (every (lambda (f) (member (fourth f) '(nil :is))) (getf r :fields)))
        (list (devreg-place device (getf r :name)
                            (when (getf r :indexed) (floor (- offset (getf r :offset)) (getf r :stride))))
              (reg-stored r))))))

(defmacro defdevice (name &rest options)
  `(eval-when (:compile-toplevel :load-toplevel :execute) (device-declare ',name ',options)))

(defmacro defdevreg (device name offset &rest options)
  `(eval-when (:compile-toplevel :load-toplevel :execute) (device-add-register ',device ',name ',offset ',options)))

(defmacro devreg (device name &optional index) (devreg-place device name index))

(defmacro devfield (device name field &optional index)
  (let ((f (stored-field device name field)))
    `(ldb (byte ,(third f) ,(second f)) ,(devreg-place device name index))))

(defmacro set-devfield (device name field value &optional index)
  ;; the index once: the register is read and written
  (let* ((f (stored-field device name field)) (mask (field-mask f)) (once (when (consp index) (gensym "INDEX")))
         (place (devreg-place device name (or once index)))
         (set (list 'setf place (cond ((eql value 0) `(logand ,place ,(logxor mask #xFFFFFFFF)))
                                      ((and (integerp value) (= (ash value (second f)) mask)) `(logior ,place ,mask))
                                      (t `(logior (logand ,place ,(logxor mask #xFFFFFFFF)) (logand (ash ,value ,(second f)) ,mask)))))))
    (if once `(let ((,once ,index)) (declare (type u32 ,once)) ,set) set)))

(defmacro define-device-access (device)
  (let* ((d (device-entry device)) (name (first d)) (state (getf (cdr d) :state)) (lanes (getf (cdr d) :lanes))
         (args (when state (list (second state)))) (words (- (ash (getf (cdr d) :size) -2) 1)))
    (flet ((dispatch (forms rest)
             (let ((clauses (loop for r in (device-registers device)
                                  for c = (reg-clause device r (lambda (i) (funcall forms r i)))
                                  when c collect c)))
               `(let ((at (logand (ash off -2) ,words)))
                  (declare (type u32 at))
                  (case at ,@clauses (t ,rest)))))
           (typed (more) `(declare ,@(when state `((type ,(first state) ,(second state)))) (type u32 off ,@more))))
      `(progn
         ,@(device-storage-forms device)
         (defun ,(device-symbol device "~A-REGISTERS-RESET" name) ,args
           ,(format nil "the registers of ~(~A~) as a reset leaves them" name)
           ,@(when state `((declare (type ,(first state) ,(second state)))))
           ,@(device-reset-forms device)
           nil)
         (defun ,(device-symbol device "~A-READ" name) (,@args off)
           ,(format nil "the word that ~(~A~) gives at OFF" name)
           ,(typed nil)
           ,(dispatch (lambda (r i) (list (reg-read-form device r i))) (getf (cdr d) :rest)))
         (defun ,(device-symbol device "~A-WRITE" name) (,@args off word ,@(when lanes '(mask)))
           ,(format nil "WORD~:[~;, its bits MASK,~] written to ~(~A~) at OFF" lanes name)
           ,(typed (if lanes '(word mask) '(word)))
           ,(dispatch (lambda (r i) (reg-write-forms device r i)) nil)
           nil)))))

(defmacro define-quiet-reads (name &rest windows)
  `(defun ,name (address)
     "1 where a read of a declared device changes nothing and its value moves only by an access or an event"
     (declare (type u32 address))
     (cond ,@(loop for (device base bytes) in windows
                   for size = (getf (cdr (device-entry device)) :size)
                   do (when (> size 256) (error "define-quiet-reads: ~A's window is ~X bytes, and at most 100 are built" device size))
                   collect `((< (wrap 32 (- address ,base)) ,bytes)
                             (logand 1 (ash ,(loop for w below (ash size -2)
                                                   unless (or (devreg-read-changes-p device (* 4 w)) (devreg-moves-p device (* 4 w)))
                                                     sum (ash 1 w))
                                            (- (ash (logand address ,(- size 1)) -2))))))
           (t 0))))
