;;;; isa.lisp - instruction set descriptions: encodings, semantics, decoders.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (defisa ppu :width 32 :endian :big :state ppu-state)
;;;; (definsn ppu addi "001110 rt:5 ra:5 si:16"
;;;;   (:asm "addi" rt ra (simm si))
;;;;   (:doc "Add Immediate")
;;;;   (setf (gpr rt) (wrap 64 (+ (if (= ra 0) 0 (gpr ra)) (sext 16 si)))))
;;;;
;;;; An encoding string lists the instruction word MSB first: runs of 0/1 are
;;;; fixed bits, . or - a bit that is not decoded, name:width a field. The
;;;; widths must add up to the ISA's width.
;;;;
;;;; Options: (:asm ...), (:doc "..."), and (:feature f...): the instruction
;;;; exists only when the ISA's model (model.lisp) has every feature listed.
;;;; (:operands (name role class width access ...) ...) and (:props key value
;;;; ...) keep what a tool reads of an instruction beyond its fields: its
;;;; operands' roles and register classes, and facts of its encoding
;;;; (INSN-OPERANDS, INSN-PROPS); a fixed-width ISA needs neither.
;;;; (:order PAIRS-BEFORE PAIRS-AFTER): the instruction's access keeps an order
;;;; of its own for the other threads (order.lisp). Its function has a barrier
;;;; of those pairs before and after the body, in a build whose guest threads
;;;; run at once; the body as a tool reads it is the access alone.
;;;; (:atomic :op OP :width N [:align B] [:order ORD] [:fields ...] [:rcsc T]
;;;; [:when FEAT] [:cost C] [:ref "..."]): the instruction's architectural
;;;; single-copy atomicity or RMW guarantee (atomic.lisp), read by host
;;;; selection without altering the instruction's body.
;;;;
;;;; A variable-length ISA (x86's prefixes, ModRM and immediates) describes
;;;; its instructions over a normalised word: (defisa x :width 8 :word 64
;;;; :encoder x-units ...) has bytes of 8 bits in memory and encoding strings
;;;; of 64 bits, each field of the word one fact of the instruction (an
;;;; opcode byte, a prefix, a register, an immediate), not a place in its
;;;; bytes. ISA-ENCODE gives the word; ISA-ENCODE-UNITS gives the units in
;;;; memory, by the ISA's :encoder (a function of the instruction and its
;;;; word), else the word's units in the ISA's order (a fixed-width ISA's
;;;; one word). An ISA whose instructions are built by machinery of its own
;;;; (x86's forms, src/isa/x86/defx86.lisp) names it as (defisa ... :definer
;;;; FN): its DEFINSN is (FN name encoding options body), the options the
;;;; leading keyword lists as written.
;;;;
;;;; The body is the instruction's semantics in the static runtime subset (see
;;;; docs/lisp.md). It is the body of a function (ISA/NAME cpu insn) in which
;;;; CPU is the machine state (of the ISA's :state type), INSN the instruction
;;;; word, and every field is bound to its value as (unsigned-byte width).
;;;;
;;;; The ISA in scope (docs/norm.md): every body runs inside (with-isa (isa)
;;;; ...), a MACROLET of %ISA, so that the core forms whose expansion
;;;; depends on the ISA (registers, raise, branch-to, memory order, model
;;;; forms) find it through their &environment (ISA-IN-SCOPE). Code outside
;;;; a DEFINSN that uses them wraps itself in WITH-ISA; a tool reading a
;;;; body outside an expansion (isel) binds *ISA-CONTEXT*.
;;;;
;;;; Operand specifier fields: (defspecifiers STATE (f :reg R :mode M) ...)
;;;; declares that field F of STATE's instructions is an operand
;;;; specifier of M+R bits, its low R bits a register number and its high
;;;; M bits an addressing mode, mode 0 being that register itself (the
;;;; PDP-11's ss and dd; M is 0 for a register field any of whose values
;;;; may name a register unlike the others, the PDP-11's r and R7). A body
;;;; uses F as a register where the mode is 0; instruction selection takes
;;;; F as a register field under the assumption that the mode is 0, and
;;;; tries each register it may name (src/isel/guest.lisp).
;;;;
;;;; A specifier whose mode and register are two fields (the 680x0's em and
;;;; er) is declared by its mode field: (m :mode-of f :modes (k ...))
;;;; says that field M is the addressing mode of register field F, and
;;;; that in each mode K the body uses F as a register (the 680x0's Dn and
;;;; An). Instruction selection plans F as a register field under each
;;;; mode K, and guards the plan with (= m k).
;;;;
;;;; (define-executor ppu-execute ppu :illegal ppu-illegal) defines
;;;; (ppu-execute cpu insn), which decodes insn and runs its semantics; and
;;;; (define-decoder ppu-decode ppu) defines (ppu-decode insn) -> the insn's
;;;; index in definition order, or -1. Both are generated decision trees.
;;;;
;;;; A command of a device is a register write, an address and a value: its
;;;; word is the address above the value, and each field of the value a field
;;;; of the encoding. (define-executor vc-write vc :parts ((addr 8) (value 64)))
;;;; takes the two as they come, (vc-write cpu addr value).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defstruct (isa-info (:conc-name isa-))
    name (width 32) (endian :big) state doc (insns nil)
    (insns-by-name (make-hash-table :test 'eq))
    (insns-by-index (make-hash-table :test 'eql))
    (insn-count 0)
    sizer        ; a function (isa form &rest operands) -> encoded length in bytes
    fixed-bytes  ; encoded bytes per instruction, nil when unspecified
    word      ; the bits of the normalised word the encodings are over, nil: WIDTH (one unit is one instruction)
    encoder   ; a function (insn word) -> the units in memory, nil: the word's (ISA-ENCODE-UNITS)
    definer)  ; a function (name encoding options body) -> DEFINSN's expansion for the ISA, nil: DEFINSN's own

  (defstruct (insn-info (:conc-name insn-))
    name isa encoding (mask 0) (match 0) fields asm doc index fn
    excludes  ; ((mask . value) ...): the words whose bits under a MASK are that VALUE are not this encoding's
    body      ; the semantics forms, unexpanded (for instruction selection)
    operands  ; (:operands ...): the operands' roles, classes, widths and access, as the ISA writes them
    props)    ; (:props ...): a plist of the ISA's facts of the instruction

  (defun isa-word-bits (info)
    "the bits of ISA INFO's encodings: its normalised word's, else its width's"
    (or (isa-word info) (isa-width info)))

  (defvar *isas* (make-hash-table :test 'eq))

  (defun find-isa (name)
    (or (gethash name *isas*) (error "unknown ISA ~S" name)))

  (defun declared-insn-bytes (isa)
    (let ((info (gethash isa *isas*)))
      (and info (isa-fixed-bytes info))))

  (defun isa-insn-list (isa)
    "The ISA's instructions in definition order."
    (reverse (isa-insns (find-isa isa))))

  (defun find-insn (isa name)
    (or (gethash name (isa-insns-by-name (find-isa isa)))
        (error "unknown instruction ~S in ISA ~S" name isa)))

  (defun parse-encoding (string width)
    "-> mask, match, fields ((name lsb-position width) ...) in MSB-first order, and the excluded values
     ((mask . value) ...): a field written name:w!bits (immh:4!0000) is any value but BITS (w binary
     digits), as a decode clause that leaves that value to another encoding (A64's shifts by immediate,
     whose immh 0000 is the modified immediates')"
    (let ((pos width) (mask 0) (match 0) (fields nil) (excludes nil) (i 0) (n (length string)))
      (loop
        (loop while (and (< i n) (member (char string i) '(#\Space #\Tab #\|))) do (incf i))
        (when (>= i n) (return))
        (let ((start i))
          (loop while (and (< i n) (not (member (char string i) '(#\Space #\Tab #\|)))) do (incf i))
          (let* ((tok (subseq string start i))
                 (colon (position #\: tok)))
            (if colon
                (let* ((bang (position #\! tok :start colon))
                       (w (parse-integer tok :start (1+ colon) :end bang))
                       (fname (intern (string-upcase (subseq tok 0 colon)))))
                  (when (find fname fields :key #'first)
                    (error "field ~A appears twice in ~S" fname string))
                  (decf pos w)
                  (push (list fname pos w) fields)
                  (when bang
                    (let ((bits (subseq tok (1+ bang))))
                      (unless (and (= (length bits) w) (every (lambda (c) (member c '(#\0 #\1))) bits))
                        (error "field ~A of ~S excludes ~S: not ~D binary digits" fname string bits w))
                      (push (cons (ash (1- (ash 1 w)) pos) (ash (parse-integer bits :radix 2) pos)) excludes))))
                (loop for c across tok do
                  (decf pos)
                  (case c
                    (#\0 (setq mask (logior mask (ash 1 pos))))
                    (#\1 (setq mask (logior mask (ash 1 pos))
                               match (logior match (ash 1 pos))))
                    ((#\. #\-) nil)
                    (t (error "bad character ~S in encoding ~S" c string))))))))
      (unless (= pos 0)
        (error "encoding ~S has ~D bits, the ISA ~D" string (- width pos) width))
      (values mask match (nreverse fields) (nreverse excludes))))

  (defun fields-encoding (bits fields)
    "the encoding string of BITS bits that holds FIELDS ((name lsb width) ...), as a register's layout gives
     them, and decodes no other bit"
    (let ((pos bits) (out nil))
      (dolist (f (sort (copy-list fields) #'> :key #'second))
        (destructuring-bind (name lsb width) f
          (let ((gap (- pos lsb width)))
            (when (< gap 0) (error "field ~S of ~S lies over another, or past bit ~D" f fields (1- bits)))
            (when (> gap 0) (push (make-string gap :initial-element #\-) out))
            (push (format nil "~(~A~):~D" name width) out)
            (setq pos lsb))))
      (when (> pos 0) (push (make-string pos :initial-element #\-) out))
      (format nil "~{~A~^ ~}" (nreverse out))))

  (defun insn-excluded-p (insn word)
    "is WORD one of the values INSN's encoding leaves to another (PARSE-ENCODING's excluded values)?"
    (some (lambda (x) (= (logand word (car x)) (cdr x))) (insn-excludes insn)))

  (defun insn-word-p (insn word)
    "is WORD an encoding of INSN: its fixed bits match, and it is none of the values the encoding excludes?"
    (and (= (logand word (insn-mask insn)) (insn-match insn)) (not (insn-excluded-p insn word))))

  (defun insn-field-byte (isa name field)
    "(byte WIDTH LSB) of FIELD in the word of ISA's instruction NAME: what reads the field of a register that holds
     the word's value"
    (let ((f (find field (insn-fields (find-insn isa name)) :key #'first :test #'string=)))
      (unless f (error "~S of ~S has no field ~S" name isa field))
      `(byte ,(third f) ,(second f))))

  (defun insn-fn-name (isa name)
    (intern (concatenate 'string (symbol-name isa) "/" (symbol-name name))))

  (defun insn-in-part-p (insn part parts)
    "true when INSN belongs to shard PART of PARTS (deterministic 64-bit FNV-1a of its downcased name)"
    (or (= parts 1)
        (= (mod (rtti-name-hash (string-downcase (symbol-name (insn-name insn)))) parts) part)))

  (defun insn-part-names (isa part parts names)
    "the names of ISA's instructions of PART of PARTS (INSN-IN-PART-P; of NAMES alone when given), in ISA's order"
    (loop for i in (sort (copy-list (isa-insn-list isa)) #'< :key #'insn-index)
          when (and (insn-in-part-p i part parts) (or (null names) (member (insn-name i) names)))
            collect (insn-name i)))

  (defun insn-form-tag (isa name)
    "the tag of the top-level form that defines ISA's instruction NAME (ctil's %FORM-TAG): what ctil read,
     less the other instructions' forms, names a search of NAME alone (KEYED-PLANS)"
    (let ((*package* (find-package :keyword))) (format nil "~S ~S" isa name)))

  (defun register-insn (isa name encoding asm doc &optional body operands props)
    ;; the form being loaded is NAME's, and its function is NAME's own: a change to the form changes
    ;; NAME's digest alone (ctil's %FORM-DIGEST, docs/ctil.md)
    #+ctil (%form-tag (insn-form-tag isa name) (insn-fn-name isa name))
    (let ((info (find-isa isa)))
      (multiple-value-bind (mask match fields excludes) (parse-encoding encoding (isa-word-bits info))
        (let ((old (gethash name (isa-insns-by-name info)))
              (new (make-insn-info :name name :isa isa :encoding encoding :mask mask
                                   :match match :fields fields :excludes excludes :asm asm :doc doc :body body
                                   :operands operands :props props
                                   :fn (insn-fn-name isa name))))
          (if old
              (progn (setf (insn-index new) (insn-index old))
                     (setf (isa-insns info) (substitute new old (isa-insns info))))
              (progn (setf (insn-index new) (isa-insn-count info))
                     (incf (isa-insn-count info))
                     (push new (isa-insns info))))
          (setf (gethash name (isa-insns-by-name info)) new
                (gethash (insn-index new) (isa-insns-by-index info)) new)
          new))))

  (defun lowest-run (mask)
    "-> lowest position and width of the highest contiguous run of 1 bits"
    (let* ((hi (1- (integer-length mask))) (lo hi))
      (loop while (and (> lo 0) (logbitp (1- lo) mask)) do (decf lo))
      (values lo (1+ (- hi lo)))))

  (defvar *decode-flat* t
    "nil keeps DECODE-TREE's tree where it would take one dispatch (a test's reference)")

  (defun decode-flat (insns pos width leaf default)
    "One CASE over the WIDTH bits from POS, which hold every encoding bit of INSNS: each value goes to the
     instruction the tree picks for it, the most specific that matches (the first defined among equals)"
    (let* ((size (ash 1 width)) (best (make-array size :initial-element nil))
           (best-bits (make-array size :initial-element -1)) (clauses nil))  ; ((insn key...) ...)
      (dolist (i insns)                                 ; each value I's encoding takes: its free bits' subsets
        (let* ((m (ldb (byte width pos) (insn-mask i))) (bits (logcount m))
               (match (logand (ldb (byte width pos) (insn-match i)) m)) (free (logandc2 (1- size) m)) (s 0))
          (loop
            (let ((k (logior match s)))
              ;; a value the encoding leaves to another (its excluded values, in the window too) is not I's
              (when (and (> bits (aref best-bits k)) (not (insn-excluded-p i (ash k pos))))
                (setf (aref best k) i (aref best-bits k) bits)))
            (setq s (logand (- s free) free))
            (when (= s 0) (return)))))
      (let ((by-insn (make-hash-table :test 'eq)))
        (dotimes (k size)
          (let ((i (aref best k)))
            (when i
              (let ((c (gethash i by-insn)))
                (if c (push k (cdr c))
                    (let ((entry (list i k)))
                      (setf (gethash i by-insn) entry)
                      (push entry clauses))))))))
      `(case (ldb (byte ,width ,pos) insn)
         ,@(mapcar (lambda (c) `(,(reverse (cdr c)) ,(funcall leaf (car c))))
                   (sort clauses #'< :key (lambda (c) (car (last c)))))
         (otherwise ,default))))

  (defun insn-decoded-bits (insn)
    "the bits of the word INSN's decode reads: its fixed bits and those of its excluded values"
    (reduce #'logior (insn-excludes insn) :key #'car :initial-value (insn-mask insn)))

  (defun insn-excludes-test (insn)
    "the forms that hold of INSN (the word) where it is none of the values INSN's encoding excludes"
    (mapcar (lambda (x) `(/= (logand insn ,(car x)) ,(cdr x))) (insn-excludes insn)))

  (defun ctz-int (x)
    "-> the position of X's lowest 1 bit (X > 0)"
    (1- (integer-length (logand x (- x)))))

  (defun decode-tree (insns known leaf default)
    "A decision form over INSN choosing among INSNS (all consistent with the
     bits in KNOWN decided so far); LEAF maps an insn-info to its form. When
     every encoding bit lies in one run of at most 12 bits, a single dispatch
     over all of it (one jump table, DECODE-FLAT) instead of a tree"
    (cond
      ((null insns) default)
      ((and *decode-flat* (= known 0) (cdr insns)
            (let ((all (reduce #'logior (mapcar #'insn-decoded-bits insns))))
              (and (/= all 0) (<= (logcount all) 12)
                   (= all (ash (1- (ash 1 (logcount all))) (ctz-int all))))))
       (let ((all (reduce #'logior (mapcar #'insn-decoded-bits insns))))
         (decode-flat insns (ctz-int all) (logcount all) leaf default)))
      ((null (cdr insns))
       (let* ((i (car insns)) (rest (logandc2 (insn-mask i) known))
              (tests (append (and (/= rest 0) `((= (logand insn ,rest) ,(logand (insn-match i) rest))))
                             (insn-excludes-test i))))
         (if (null tests)
             (funcall leaf i)
             `(if ,(if (cdr tests) `(and ,@tests) (car tests)) ,(funcall leaf i) ,default))))
      (t
       (let ((common (logandc2 (reduce #'logand (mapcar #'insn-mask insns)) known)))
         (if (/= common 0)
             (multiple-value-bind (lo w) (lowest-run common)
               ;; dispatch on (at most) the top 12 bits of the highest run
               (let* ((width (min w 12)) (pos (- (+ lo w) width)) (groups nil)
                      (by-key (make-hash-table :test 'eql)))
                 (dolist (i insns)
                   (let* ((key (ldb (byte width pos) (insn-match i)))
                          (g (gethash key by-key)))
                     (if g (push i (cdr g))
                         (let ((entry (list key i)))
                           (setf (gethash key by-key) entry)
                           (push entry groups)))))
                 (let ((known2 (logior known (ash (1- (ash 1 width)) pos))))
                   `(case (ldb (byte ,width ,pos) insn)
                      ,@(mapcar (lambda (g)
                                  `(,(car g) ,(decode-tree (reverse (cdr g)) known2 leaf default)))
                                (sort groups #'< :key #'car))
                      (otherwise ,default)))))
             ;; no bit decided by all: most specific encoding first
             (let ((sorted (stable-sort (copy-list insns) #'>
                                        :key (lambda (i) (logcount (logandc2 (insn-mask i) known))))))
               `(cond ,@(mapcar (lambda (i)
                                  (let ((m (logandc2 (insn-mask i) known)))
                                    `(,(if (insn-excludes i)
                                           `(and (= (logand insn ,m) ,(logand (insn-match i) m)) ,@(insn-excludes-test i))
                                           `(= (logand insn ,m) ,(logand (insn-match i) m)))
                                      ,(funcall leaf i))))
                                sorted)
                      (t ,default))))))))

  (defun isa-encode (isa name &rest fields)
    "Encode instruction NAME of ISA with field values given as a plist
     (:rt 3 :ra 1 ...); values are truncated to their field widths."
    (let* ((i (find-insn isa name)) (word (insn-match i)))
      (loop for (fname pos width) in (insn-fields i)
            for key = (intern (symbol-name fname) :keyword)
            for v = (getf fields key 0)
            do (setq word (dpb v (byte width pos) word)))
      word))

  (defun isa-word-units (info word)
    "WORD (ISA INFO's) as its units, in memory order"
    (let* ((u (isa-width info)) (n (ceiling (isa-word-bits info) u))
           (units (loop for k below n collect (ldb (byte u (* k u)) word))))
      (if (eq (isa-endian info) :little) units (reverse units))))

  (defun isa-field-parts (isa name field)
    "where FIELD of instruction NAME of ISA is in its word as 32-bit words, the most significant first: ((word lsb-in-word
     bits lsb-in-field) ...), one for each word that it reaches into"
    (let* ((f (or (find (string field) (insn-fields (find-insn isa name)) :key (lambda (f) (string (first f))) :test #'string=)
                  (error "~A of ~S has no field ~A" name isa field)))
           (n (ceiling (isa-word-bits (find-isa isa)) 32)) (pos (second f)) (end (+ pos (third f))))
      (loop for i below n
            for base = (* 32 (- n i 1))
            for lo = (max pos base) for hi = (min end (+ base 32))
            when (< lo hi) collect (list i (- lo base) (- hi lo) (- lo pos)))))

  (defun isa-encode-units (isa name &rest fields)
    "instruction NAME of ISA with FIELDS (ISA-ENCODE's plist) as the units it takes in memory, a list: the ISA's
     :encoder's of its normalised word, else the word's units in the ISA's order"
    (let* ((info (find-isa isa)) (word (apply #'isa-encode isa name fields)))
      (if (isa-encoder info)
          (funcall (isa-encoder info) (find-insn isa name) word)
          (isa-word-units info word))))

  (defvar *isa-context* nil
    "the ISA in scope where no WITH-ISA is: what %ISA expands to outside one
     (a tool reading bodies binds it)")

  (defun isa-in-scope (env &optional form)
    "the ISA in scope in the macro environment ENV (WITH-ISA, DEFINSN), or
     *ISA-CONTEXT*; an error naming FORM when there is none"
    (let ((x (macroexpand-1 '(%isa) env)))
      (or (and (consp x) (eq (car x) 'quote) (second x))
          (error "~S needs an ISA in scope: use it in a DEFINSN body or WITH-ISA"
                 (or form 'this-form)))))

  (defvar *specifiers* (make-hash-table :test 'eq)
    "a state type -> its operand specifier fields ((name :reg r :mode m) ...)")

  (defun find-specifier (isa field)
    "-> the register bits and the mode bits of FIELD, an operand specifier
     field of ISA (DEFSPECIFIERS), or nil"
    (let ((s (find (symbol-name field) (gethash (isa-key isa) *specifiers*)
                   :key (lambda (x) (symbol-name (car x))) :test #'string=)))
      (and s (getf (cdr s) :reg) (values (getf (cdr s) :reg) (getf (cdr s) :mode)))))

  (defun find-mode-field (isa field)
    "-> the name of the register field whose addressing mode FIELD is, and
     the modes in which it is a register, when FIELD is a mode field of
     ISA (DEFSPECIFIERS' :mode-of); else nil"
    (let ((s (find (symbol-name field) (gethash (isa-key isa) *specifiers*)
                   :key (lambda (x) (symbol-name (car x))) :test #'string=)))
      (and s (getf (cdr s) :mode-of) (values (getf (cdr s) :mode-of) (getf (cdr s) :modes)))))

  (defun isa-key (isa)
    "the symbol the ISA's declarations are kept under: its state type when
     ISA is a DEFISA (the MIPS models share theirs), else ISA itself"
    (let ((i (gethash isa *isas*)))
      (or (and i (isa-state i)) isa)))

  (defun static-value (form env)
    "FORM's value at transpile time: an integer, a keyword, or a form that
     expands (in ENV: the model in scope) to a constant"
    (let ((x (macroexpand form env)))
      (cond ((or (integerp x) (keywordp x) (null x) (eq x t)) x)
            ((and (consp x) (eq (car x) 'quote)) (second x))
            ((constantp x) (eval x))
            (t (error "~S is not a transpile-time constant" form)))))

  (defun isa-fields-of (isa name word)
    "Field values of WORD as a plist, for a disassembler"
    (let ((i (find-insn isa name)))
      (loop for (fname pos width) in (insn-fields i)
            append (list (intern (symbol-name fname) :keyword)
                         (ldb (byte width pos) word)))))

  (defun isa-listing (isa word)
    "WORD as text, for people and not for another tool: in hex, the name of
     the instruction of ISA that matches it (of those that do, the one with
     the most fixed bits) and its nonzero fields; ? where none matches"
    (let ((i (find-if (lambda (i) (insn-word-p i word))
                      (sort (copy-list (isa-insn-list isa)) #'> :key (lambda (i) (logcount (insn-mask i))))))
          (digits (ceiling (isa-word-bits (find-isa isa)) 4)))
      (if (null i)
          (format nil "~v,'0X ?" digits word)
          (format nil "~v,'0X ~(~A~)~{ ~(~A~)=~D~}" digits word (insn-name i)
                  (loop for (f pos w) in (insn-fields i)
                        for v = (ldb (byte w pos) word)
                        unless (= v 0) append (list f v)))))))

(defmacro %isa ()
  "the ISA in scope (a quoted symbol): WITH-ISA binds it locally"
  `',*isa-context*)

(defmacro %insn ()
  "the DEFINSN whose body is expanded (a quoted symbol; nil outside one): DEFINSN binds it, UNSOURCED names it"
  nil)

(defmacro with-isa ((isa) &body body)
  "BODY with ISA (a DEFISA name, or a state type) in scope for the core
   forms that depend on it"
  `(macrolet ((%isa () '',isa)) ,@body))

;; an instruction made at run time, in the 32-bit words of its encoding, the most significant first: a word's fields
;; come from the ISA's own encoding when this is built, for every ISA alike
(defmacro isa-word-put (words isa name field v)
  "V into FIELD, 0 until now, of the instruction (NAME of ISA) in the u32 array WORDS"
  (let ((x (gensym "V")))
    `(let ((,x ,v))
       (declare (type u32 ,x))
       ,@(loop for (i to bits from) in (isa-field-parts isa name field)
               collect `(setf (aref ,words ,i) (logior (aref ,words ,i) (wrap 32 (ash (ldb (byte ,bits ,from) ,x) ,to)))))
       nil)))
(defmacro isa-word-set (words isa name field v)
  "V into FIELD of that instruction, whatever is there"
  `(progn ,@(loop for (i to bits) in (isa-field-parts isa name field)
                  collect `(setf (aref ,words ,i) (logand (aref ,words ,i) ,(logxor #xFFFFFFFF (ash (1- (ash 1 bits)) to)))))
          (isa-word-put ,words ,isa ,name ,field ,v)))

(defmacro defspecifiers (state &rest specs)
  "declare STATE's operand specifier fields (the header): (f :reg r :mode m)
   or (m :mode-of f :modes (k ...)) ..."
  (dolist (x specs)
    (unless (or (and (integerp (getf (cdr x) :reg)) (integerp (getf (cdr x) :mode)))
                (and (symbolp (getf (cdr x) :mode-of)) (getf (cdr x) :mode-of)
                     (consp (getf (cdr x) :modes)) (every #'integerp (getf (cdr x) :modes))))
      (error "DEFSPECIFIERS ~S: ~S needs :reg and :mode bits, or :mode-of a field and :modes" state x)))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setf (gethash ',state *specifiers*) ',specs)
     ',state))

(defmacro defisa (name &key (width 32) (endian :big) state doc word encoder definer insn-bytes sizer)
  "ISA NAME: WIDTH the bits of a unit in memory (an instruction word, or a byte), WORD the bits of its encodings'
   normalised word when they are not one unit's, ENCODER the function (insn word) -> units of such an ISA (the
   header), DEFINER the function (name encoding options body) -> the expansion of the ISA's DEFINSN, when the ISA
   defines its instructions through machinery of its own. INSN-BYTES gives a fixed encoded length in bytes or :variable.
   For variable lengths SIZER names a function of the ISA, form and size-relevant operands."
  (when (and insn-bytes sizer) (error "DEFISA ~S: specify either :insn-bytes or :sizer" name))
  (unless (or (member insn-bytes '(nil :variable)) (and (integerp insn-bytes) (plusp insn-bytes)))
    (error "DEFISA ~S: :insn-bytes must be a positive integer or :variable" name))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setf (gethash ',name *isas*)
           (make-isa-info :name ',name :width ,width :endian ,endian :state ',state :doc ,doc
                          :fixed-bytes ,insn-bytes :sizer ',sizer :word ,word :encoder ',encoder :definer ',definer))
     ',name))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun insn-semantics (isa name fields body)
    "BODY, that of ISA's instruction NAME, with its FIELDS bound to their bits of INSN, the ISA and NAME in scope"
    `(let ,(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) fields)
       (declare ,@(mapcar (lambda (f) `(type (unsigned-byte ,(third f)) ,(first f))) fields)
                (ignorable ,@(mapcar #'first fields)))
       (macrolet ((%insn () '',name)) (with-isa (,isa) ,@body)))))

(defmacro definsn (isa name encoding &rest options-and-body)
  ;; an ISA with a :definer: its DEFINSN is the definer's expansion of the options (the leading keyword lists)
  ;; and the body
  (let ((definer (let ((info (gethash isa *isas*))) (and info (isa-definer info)))))
    (when definer
      (let ((n (or (position-if-not (lambda (x) (and (consp x) (keywordp (car x)))) options-and-body)
                   (length options-and-body))))
        (return-from definsn
          (funcall definer name encoding (subseq options-and-body 0 n) (nthcdr n options-and-body))))))
  (let ((asm nil) (doc nil) (features nil) (operands nil) (props nil) (order nil) (atomic nil) (body options-and-body))
    (loop while (and (consp (car body)) (keywordp (caar body)))
          do (let ((opt (pop body)))
               (ecase (car opt)
                 (:asm (setq asm (cdr opt)))
                 (:doc (setq doc (cadr opt)))
                 (:operands (setq operands (cdr opt)))
                 (:props (setq props (cdr opt)))
                 (:order (setq order (cdr opt)))
                 (:atomic (setq atomic (cdr opt)))
                 ;; the instruction exists only when the ISA's model has these (model.lisp)
                 (:feature (setq features (append features (cdr opt)))))))
    (when (and features (not (model-has-all (isa-model isa) features)))
      (return-from definsn `',name))
    (let* ((info (find-isa isa))
           (fields (nth-value 2 (parse-encoding encoding (isa-word-bits info))))
           (fn (insn-fn-name isa name))
           (full-props (append (when order (list :order order))
                               (when atomic (list :atomic atomic))
                               props)))
      `(progn
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (register-insn ',isa ',name ,encoding ',asm ,doc ',body ',operands ',full-props))
         (defun ,fn (cpu insn)
           (declare (type ,(isa-state info) cpu)
                    (type (unsigned-byte ,(isa-word-bits info)) insn)
                    (ignorable cpu insn))
           ,(insn-semantics isa name fields
                            (if (and order (member :threads-host (build-features)))
                                `((order-accesses ,@(first order)) ,@body (order-accesses ,@(second order)))
                                body)))
         ',fn))))

(defmacro defsemantics (isa name (&rest params) &body body)
  "a part of ISA's semantics that several of its instructions share: the function (NAME cpu arg ...), PARAMS each
   (arg type). The interpreter calls it; a tool reads a body's call as BODY on the arguments, through NAME's
   :EXPANSION, the macro NAME-FORM (isel's *CANON-EXPAND-CALLS*), so that a body hides nothing it writes"
  (let ((doc (and (stringp (car body)) (cdr body) (pop body)))
        (form (intern (concatenate 'string (symbol-name name) "-FORM") (symbol-package name))))
    `(progn
       (defmacro ,form (&rest args) (list* 'let (mapcar #'list ',(mapcar #'first params) args) ',body))
       (defun ,name (cpu ,@(mapcar #'first params))
         ,@(and doc (list doc))
         (declare (type ,(isa-state (find-isa isa)) cpu)
                  ,@(mapcar (lambda (p) `(type ,(second p) ,(first p))) params))
         (with-isa (,isa) ,@body))
       (setf (get ',name :expansion) ',form)
       ',name)))

;; DEFSEMANTICS' counterpart for a function that takes no machine: the function itself is as DEFUN makes it
(defmacro defun-in-place (name (&rest params) doc declaration &body body)
  "the function NAME of PARAMS, and its body for a tool to read where it is called: NAME's :IN-PLACE, the macro NAME-FORM
   of all its arguments (isel's *CANON-EXPAND-CALLS*). DEFSEMANTICS' :EXPANSION leaves the first one, the machine, out"
  (let ((form (intern (concatenate 'string (symbol-name name) "-FORM") (symbol-package name))))
    `(progn
       (defmacro ,form (&rest args) (list* 'let (mapcar #'list ',params args) ',body))
       (defun ,name ,params ,doc ,declaration ,@body)
       (setf (get ',name :in-place) ',form)
       ',name)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun word-part (parts width pos who)
    "the one of PARTS ((variable width) ..., a word's pieces from its top bits down) that holds the WIDTH bits from
     POS, and their place in it"
    (let ((at (reduce #'+ parts :key #'second)))
      (dolist (p parts (error "~A: bits ~D to ~D of the word lie in no one of its parts ~A"
                                who (+ pos width -1) pos parts))
        (decf at (second p))
        (when (<= at pos (+ pos width) (+ at (second p))) (return (values p (- pos at)))))))

  (defun on-word-parts (form parts who)
    "FORM with each (ldb (byte W P) insn) read from the one of PARTS that holds those bits; INSN whole is an error"
    (cond ((eq form 'insn) (error "~A: INSN is read whole, but the word comes in the parts ~A" who parts))
          ((atom form) form)
          ((and (eq (car form) 'ldb) (eq (third form) 'insn))
           (destructuring-bind (w p) (cdr (second form))
             (multiple-value-bind (part at) (word-part parts w p who)
               (if (= w (second part)) (first part) `(ldb (byte ,w ,at) ,(first part))))))
          (t (cons (on-word-parts (car form) parts who) (on-word-parts (cdr form) parts who)))))

  (defun parts-decode (isa parts leaf default)
    "DECODE-TREE of ISA on a word in PARTS: LEAF gives an instruction's form, which reads the word as ON-WORD-PARTS does;
     DEFAULT is the form of no instruction"
    (let* ((insns (isa-insn-list isa))
           (bits (reduce #'logior (mapcar #'insn-decoded-bits insns))) (low (ctz-int bits)))
      (multiple-value-bind (part at) (word-part parts (- (integer-length bits) low) low (format nil "~S's decode" isa))
        (let ((down (- at low)))                ; the decode reads PART alone: the encodings, moved down to it
          (labels ((moved (i)
                     (let ((c (copy-insn-info i)))
                       (setf (insn-mask c) (ash (insn-mask i) down) (insn-match c) (ash (insn-match i) down)
                             (insn-excludes c) (mapcar (lambda (x) (cons (ash (car x) down) (ash (cdr x) down)))
                                                       (insn-excludes i)))
                       c))
                   (put (x)                     ; the tree's INSN is PART, a leaf's the word
                     (cond ((eq x 'insn) (first part))
                           ((atom x) x)
                           ;; the instruction as it is declared, not the copy that was moved
                           ((eq (car x) '%leaf) (funcall leaf (nth (second x) insns)))
                           (t (cons (put (car x)) (put (cdr x)))))))
            (let ((copies (mapcar #'moved insns)))
              (put (decode-tree copies 0 (lambda (i) `(%leaf ,(position i copies))) default))))))))

  (defun parts-executor-body (isa parts illegal)
    "DEFINE-EXECUTOR's decision tree of ISA on a word in PARTS, each instruction's semantics in its leaf"
    (parts-decode isa parts
                  (lambda (i) (on-word-parts (insn-semantics isa (insn-name i) (insn-fields i) (insn-body i)) parts (format nil "~S ~S" isa (insn-name i))))
                  (and illegal `(,illegal cpu ,@(mapcar #'first parts))))))

(defmacro define-executor (name isa &key illegal parts)
  "(NAME cpu insn): decode INSN and run its semantics. ILLEGAL names a
   function (cpu insn) called for an undefined encoding.
   With PARTS ((part width) ...), from the top bits down, the word comes in pieces (a register write's address
   and value) and is never put together: (NAME cpu part ...), each semantics in line on the pieces, ILLEGAL a
   function of them too. One piece holds all that the decode reads, and each field lies in one."
  (let* ((info (find-isa isa)) (bits (isa-word-bits info))
         ;; variables of no name a body could bind: its own ADDR or VALUE stays its own
         (parts (mapcar (lambda (p) (list (make-symbol (string (first p))) (second p))) parts)))
    (when (and parts (/= bits (reduce #'+ parts :key #'second)))
      (error "DEFINE-EXECUTOR ~S: the parts ~A are ~D bits, ~S's word ~D"
             name parts (reduce #'+ parts :key #'second) isa bits))
    `(defun ,name (cpu ,@(if parts (mapcar #'first parts) '(insn)))
       (declare (type ,(isa-state info) cpu)
                ,@(loop for (p w) in (or parts `((insn ,bits))) collect `(type (unsigned-byte ,w) ,p)))
       ,(if parts
            (parts-executor-body isa parts illegal)
            (decode-tree (isa-insn-list isa) 0
                         (lambda (i) `(,(insn-fn i) cpu insn))
                         (if illegal `(,illegal cpu insn) nil))))))

(defmacro define-index-executor (name isa &key illegal)
  "(NAME cpu index insn): run INSN's semantics as the instruction INDEX (DEFINE-DECODER's index, which a
   decode cache keeps), with no decode. ILLEGAL names a function (cpu insn) called for -1."
  (let ((info (find-isa isa)))
    `(defun ,name (cpu index insn)
       (declare (type ,(isa-state info) cpu) (type (signed-byte 32) index)
                (type (unsigned-byte ,(isa-word-bits info)) insn))
       (case index
         ,@(mapcar (lambda (i) `(,(insn-index i) (,(insn-fn i) cpu insn))) (isa-insn-list isa))
         (t ,(if illegal `(,illegal cpu insn) nil))))))

(defmacro define-decoder (name isa)
  "(NAME insn) -> the index of INSN's instruction (definition order), or -1"
  (let ((info (find-isa isa)))
    `(defun ,name (insn)
       (declare (type (unsigned-byte ,(isa-word-bits info)) insn))
       ,(decode-tree (isa-insn-list isa) 0 (lambda (i) (insn-index i)) -1))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun asm-operand-names (insn)
    "the names of the fields INSN's assembler form takes as operands"
    (let ((out nil))
      (labels ((walk (x) (cond ((and x (symbolp x)) (push (symbol-name x) out))
                               ((consp x) (mapc #'walk x)))))
        (walk (cdr (insn-asm insn))))
      out))

  (defun resolve-field-alias (x aliases fields)
    "the field symbol in FIELDS that X names directly or through LET aliases,
     or nil; a LET name bound to anything but a field hides the field of
     that name"
    (let* ((a (assoc x aliases))
           (y (if a (cdr a) x)))
      (and (symbolp y) (member y fields) y)))

  (defun parse-split-register-form (x aliases fields)
    "if X is (logior (ash hi shift) lo) or (logior lo (ash hi shift)) over FIELDS
     with non-negative integer SHIFT, return (list hi shift lo); else nil"
    (when (and (consp x) (eq (car x) 'logior) (= (length x) 3))
      (flet ((ash-hi (a b)
               (when (and (consp a) (eq (car a) 'ash) (= (length a) 3)
                          (integerp (third a)) (>= (third a) 0))
                 (let ((hi (resolve-field-alias (second a) aliases fields))
                       (lo (resolve-field-alias b aliases fields)))
                   (when (and hi lo) (list hi (third a) lo))))))
        (or (ash-hi (second x) (third x))
            (ash-hi (third x) (second x))))))

  (defun resolve-split-register (x aliases fields)
    "if X names a split register (hi shift lo) directly or via a LET alias in ALIASES,
     return (list hi shift lo); else nil"
    (let ((a (and (symbolp x) (assoc x aliases))))
      (cond ((and a (consp (cdr a)) (eq (cadr a) :split)) (cddr a))
            (a nil)
            (t (parse-split-register-form x aliases fields)))))

  (defun walk-with-field-aliases (body fields fn)
    "walk BODY tracking trivial LET/LET* aliases and split-register bindings of FIELDS,
     calling (FN form aliases) at every non-quoted cons form"
    (labels ((walk (x aliases)
               (when (and (consp x) (not (eq (car x) 'quote)))
                 (cond ((and (member (car x) '(let let*)) (listp (second x)))
                        (let ((next aliases))
                          (dolist (b (second x))
                            (when (consp b)
                              (let ((init (second b)) (env (if (eq (car x) 'let*) next aliases)))
                                (walk init env)
                                (let ((f (resolve-field-alias init env fields))
                                      (sp (resolve-split-register init env fields)))
                                  (cond (f (push (cons (first b) f) next))
                                        (sp (push (cons (first b) (cons :split sp)) next))
                                        (t (push (cons (first b) nil) next)))))))
                          (dolist (form (cddr x)) (walk form next))))
                       ((eq (car x) 'cond)
                        (funcall fn x aliases)
                        (dolist (clause (cdr x))
                          (when (consp clause)
                            (dolist (form clause) (walk form aliases)))))
                       ((member (car x) '(case ecase))
                        (funcall fn x aliases)
                        (walk (second x) aliases)
                        (dolist (clause (cddr x))
                          (when (consp clause)
                            (dolist (form (cdr clause)) (walk form aliases)))))
                       (t
                        (funcall fn x aliases)
                        (when (null (cdr (last x)))
                          (dolist (sub (cdr x)) (walk sub aliases))))))))
      (dolist (form body) (walk form nil))))

  (defun expr-undefined-p (v)
    "does V contain an architectural (undefined ...) form (docs/norm.md, topic 6)?"
    (and (consp v)
         (or (and (symbolp (car v)) (string= (symbol-name (car v)) "UNDEFINED"))
             (some #'expr-undefined-p (cdr v)))))

  (defun expr-never-equal-p (a b field-widths)
    "do static field expressions A and B differ for every value of the fields
     in FIELD-WIDTHS they read (tried exhaustively up to 12 total bits)?"
    (let ((names (mapcar #'car field-widths)))
      (labels ((only-fields-p (x)
                 (cond ((integerp x) t)
                       ((symbolp x) (and (member x names) t))
                       ((and (consp x) (symbolp (car x)) (not (keywordp (car x)))
                             (not (eq (car x) 'quote)) (null (cdr (last x))))
                        (every #'only-fields-p (cdr x)))
                       (t nil))))
        (when (and (only-fields-p a) (only-fields-p b))
          (let* ((fs (remove-if-not (lambda (f)
                                      (or (mentions-form-p a (car f))
                                          (mentions-form-p b (car f))))
                                    field-widths))
                 (bits (reduce #'+ fs :key #'cdr)))
            (and (<= bits 12)
                 (let ((fn (eval `(function (lambda ,(mapcar #'car fs)
                                              (declare (ignorable ,@(mapcar #'car fs)))
                                              (/= ,a ,b))))))
                   (dotimes (n (ash 1 bits) t)
                     (let ((vals nil) (k n))
                       (dolist (f fs)
                         (push (ldb (byte (cdr f) 0) k) vals)
                         (setq k (ash k (- (cdr f)))))
                       (unless (apply fn (reverse vals)) (return nil)))))))))))

  (defun expr-preserves-leaf-p (expr leaf)
    "may EXPR evaluate to LEAF itself or preserve bits of LEAF (via IF, DPB, WRAP, or SEXT)?"
    (cond ((equal expr leaf) t)
          ((atom expr) nil)
          ((eq (car expr) 'if)
           (or (expr-preserves-leaf-p (third expr) leaf)
               (expr-preserves-leaf-p (fourth expr) leaf)))
          ((eq (car expr) 'dpb)
           (expr-preserves-leaf-p (fourth expr) leaf))
          ((member (car expr) '(wrap sext))
           (expr-preserves-leaf-p (third expr) leaf))
          (t nil)))

  (defun rf-targets-alias-p (effects field-widths)
    "may two (:rf file idx) writes in EFFECTS target the same slot with a stale read-modify-write
     or conditional self-preserving branch (IF/DPB preserving the pre-instruction target leaf)?"
    (let ((by-file nil))
      (dolist (e effects)
        (let ((tgt (car e)))
          (when (and (consp tgt) (eq (car tgt) :rf) (= (length tgt) 3))
            (let ((entry (assoc (second tgt) by-file)))
              (if entry
                  (push e (cdr entry))
                  (push (list (second tgt) e) by-file))))))
      (loop for entry in by-file
            for writes = (cdr entry)
            thereis (loop for (a . rest) on writes
                          thereis (some (lambda (b)
                                          (and (not (expr-never-equal-p (third (car a)) (third (car b)) field-widths))
                                               (or (expr-preserves-leaf-p (cdr a) (car a))
                                                   (expr-preserves-leaf-p (cdr b) (car b)))))
                                        rest)))))

  (defun tested-insn-fields (fields body)
    "fields in FIELDS read in a test of BODY (IF/WHEN/UNLESS/CASE/ECASE/COND)"
    (let ((out nil))
      (labels ((note (x)
                 (cond ((symbolp x) (when (member x fields) (pushnew x out)))
                       ((and (consp x) (not (eq (car x) 'quote))) (mapc #'note x))))
               (walk (x)
                 (when (and (consp x) (not (eq (car x) 'quote)))
                   (cond ((member (car x) '(if when unless case ecase)) (note (second x)))
                         ((eq (car x) 'cond) (dolist (c (cdr x)) (when (consp c) (note (car c))))))
                   (when (null (cdr (last x))) (mapc #'walk x)))))
        (walk body))
      (remove-if-not (lambda (f) (member f out)) fields)))

  (defun guest-combined-assumptions (base changes most &optional named)
    "BASE with every set of 2 to MOST of CHANGES ((field . value) ...) at once, no two on one field, and with
     NAMED (lists of field names) only a set whose fields one of them holds all of: the sets in the order of
     CHANGES, the smaller first"
    (let ((out nil))
      (labels ((pick (from n chosen)
                 (if (= n 0)
                     (when (or (null named)
                               (some (lambda (set) (every (lambda (c) (member (car c) set)) chosen)) named))
                       (push (append (reverse chosen)
                                     (remove-if (lambda (a) (assoc (car a) chosen)) base))
                             out))
                     (loop for tail on from
                           unless (assoc (car (car tail)) chosen)
                             do (pick (cdr tail) (- n 1) (cons (car tail) chosen))))))
        (loop for n from 2 to most do (pick changes n nil)))
      (nreverse out)))

  (defun sort-plans-by-insn (isa plans)
    "PLANS ((name ...) ...) sorted by ISA's instruction definition index"
    (sort (copy-list plans) #'< :key (lambda (e) (insn-index (find-insn isa (first e))))))

  (defun sort-multi-plans-by-insn (guests entries)
    "ENTRIES ((name isa ...) ...) grouped in GUESTS order and sorted by INSN-INDEX within each ISA"
    (loop for g in guests
          when (gethash g *isas*)
            append (sort (loop for e in entries when (eq (second e) g) collect e)
                         #'< :key (lambda (e) (insn-index (find-insn g (first e)))))))

  (defun lane-write (body &optional writes)
    "the value of BODY's one form when it writes a register: (setf (:reg f) V),
     or (W V) for W one of WRITES; nil otherwise"
    (let ((form (and (= (length body) 1) (car body))))
      (cond ((and (consp form) (eq (car form) 'setf) (consp (second form)) (eq (car (second form)) :reg)
                  (= (length form) 3))
             (third form))
            ((and (consp form) (symbolp (car form)) (member (symbol-name (car form)) writes :test #'string=)
                  (= (length form) 2))
             (second form))
            (t nil))))

  (defun float-literals (x)
    "X with its float constants (FCONST) as their bits"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((eq (car x) 'fconst) (macroexpand-1 x))
          (t (mapcar #'float-literals x)))))
