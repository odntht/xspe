;;;; regs.lisp - register files: one declaration, the accessors every semantics body uses.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/norm.md, topic 1. An ISA declares its register files once,
;;;;
;;;;   (defregs rv64 (gpr :count 32 :width 64 :zero 0 :role :gpr :slot rv64-x))
;;;;
;;;; under its state type, and its bodies read and write them with
;;;;
;;;;   (reg gpr n) (reg lr)                 a register's value
;;;;   (reg0 gpr ra)                        PowerPC's (RA|0): 0 for register 0
;;;;   (set-reg gpr n v) (set-reg lr v)     a write (V already of the file's width)
;;;;   (set-reg-ext gpr n 32 v :sign)       a 32-bit result into the file's width:
;;;;                                        :zero, :sign or :keep (the high bits)
;;;;
;;;; which expand, for the ISA in scope (isa.lisp, WITH-ISA), into the
;;;; state's accessors: (reg gpr n) is (aref (rv64-x cpu) n), and set-reg of
;;;; a file with a hard-wired zero register (:zero) drops a write to it (the
;;;; value is still computed: a load into it still makes its access). The
;;;; table (FIND-REGS) is what isel, the verifier and a recompiler's register
;;;; map read. A file's width may be a model form ((model-value :xlen)),
;;;; resolved for the model in scope.
;;;;
;;;; A file may be a view of others' bits, with no storage of its own:
;;;;
;;;;   (mm :count 8 :width 64 :alias (st 0))      MMn is bits 63-0 of the x87's Rn
;;;;   (ymm :count 16 :width 256 :join (xmm ymmh)) YMMn is XMMn below YMMHn
;;;;
;;;; (reg mm n) reads st's bits, (set-reg mm n v) writes them and keeps the
;;;; rest of Rn; (set-reg ymm n v) writes both parts. A view is one place
;;;; with what it names: isel reads it as those bits (CANON), so a write
;;;; through one name and a read through another are one value. FIND-REGS
;;;; gives the files with storage, REGS-VIEWS the views, REGS-FILE either.
;;;;
;;;; A file may lie in the guest's flat memory, for a chip whose rules name its memory as they name its registers:
;;;;
;;;;   (rdram :count 4194304 :width 16 :memory 0 :order :be)   (reg rdram n) is the halfword at 0 + 2 n
;;;;
;;;; BASE is a number or a form (of CPU); a register is 8, 16, 32 or 64 bits and its order is said. What follows from the
;;;; registers being memory:
;;;;
;;;;   - A number of :COUNT or more is no register of the file. Nothing looks at run time: REG reads and SET-REG writes what
;;;;     lies behind the file. The body keeps its numbers inside; a graph made of it is refused where that cannot be shown
;;;;     (grvpixel.lisp).
;;;;   - Another access to that memory changes the register, and SET-REG changes what the others read. A body that keeps a
;;;;     value over such a write keeps the old one.
;;;;   - Two files at one place are two names of one register, which a reader of bodies would not know. With numbers as BASE
;;;;     that is an error here; with a form nobody can tell, and the declaration has to keep them apart. A second name of
;;;;     one memory is a view (:ALIAS).
;;;;
;;;; A register whose values stay below what its width allows says so with :BELOW (a place in a frame of 49152 pixels has 16
;;;; bits). Nothing looks at run time here either: the chip or the caller guarantees it, REGS-LIMIT gives it to a reader of
;;;; ranges, and a test of the machine has to have seen it hold.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defstruct (regfile (:conc-name rf-))
    name           ; the file's name (a symbol; compared by name)
    count          ; the number of registers, or nil for one register
    width          ; bits: an integer or a model form
    storage        ; the slot's element width when wider than WIDTH, or nil
    zero           ; the hard-wired zero register (writes dropped), or nil
    zero-reads     ; the register that reads as 0 whatever its slot holds, or nil
    slot           ; the state accessor of the file (a function of the state)
    role           ; :gpr, :flags, :end, :vector or nil. :end: a one-bit register
                   ; whose 1 says that the program has ended (SM53's DONE,
                   ; set by EXIT): a translator stops where it is set.
                   ; :vector: a narrow register of the vector unit (flags of its
                   ; lanes), which a host may keep in a vector register
    scratch        ; t: holds nothing between instructions (written and read
                   ; within one), so a write of it is no instruction's result
    names          ; optional list of individual register symbols (e.g. rax ... r15)
    fields         ; ((name lsb width count stride) ...), topic 2
    codes          ; the names of those of its fields that are condition codes, t:
                   ; the whole register is (:codes)
    whole          ; t: flags whose every writer writes all of them, so a write is dead when the next one comes
                   ; before a read (a recompiler may leave it out: weaken.lisp, REGISTER-CONTRACTS)
    uniform        ; t: one file for a group of states that run together (a
                   ; warp's uniform registers): each state reads the same
                   ; values, and a write is the group's
    memory         ; a number or a form: the file lies in flat memory from there, not in a slot
    order          ; :le or :be, the bytes of a register there
    below          ; its values are below this, or nil: all that the width allows
    alias          ; (base lsb): a view, register n is bits lsb .. lsb + width - 1 of
                   ; BASE's register n; no storage of its own
    join           ; (part ...): a view, register n is the parts' registers n, the
                   ; first in the low bits; no storage of its own
    doc)

  (defvar *regs* (make-hash-table :test 'eq) "state type -> its register files, in order")
  (defvar *reg-views* (make-hash-table :test 'eq) "state type -> its views (:alias, :join), in order")

  (defun rf-view-p (f)
    "is file F a view of other files' bits (:alias, :join), with no storage of its own?"
    (and (or (rf-alias f) (rf-join f)) t))

  (defun same-name-p (a b)
    (and (symbolp a) (symbolp b) (string= (symbol-name a) (symbol-name b))))

  (defun find-regs (key &optional (errorp t))
    "the register files of KEY (a state type, or an ISA: its state's)"
    ;; a DEFREGS of no file (SUBLEQ: the memory is the whole state) is a declaration too
    (multiple-value-bind (files there) (gethash (isa-key key) *regs*)
      (if there
          files
          (and errorp (error "no register files are declared for ~S (DEFREGS)" key)))))

  (defun regs-views (key)
    "the views (:alias, :join) of KEY's registers, in order"
    (gethash (isa-key key) *reg-views*))

  (defun regs-file (key name &optional (errorp t))
    "the file NAME (any package) of KEY's registers: one with storage, or a view"
    (or (find name (find-regs key errorp) :key #'rf-name :test #'same-name-p)
        (find name (regs-views key) :key #'rf-name :test #'same-name-p)
        (and errorp (error "~S has no register file ~S" key name))))

  (defun rf-storage-bits (key f)
    "-> ((storage-file lsb width at) ...): the bits of storage register n that register n of file F
     (of KEY) is, its bit AT (from 0) being the storage's bit LSB; a file with storage is all its own"
    (cond ((rf-alias f)
           (destructuring-bind (base lsb) (rf-alias f)
             (let ((w (rf-width f)))
               (loop for (sf slsb sw sat) in (rf-storage-bits key (regs-file key base))
                     ;; the base's bits AT .. AT + SW - 1 that fall in LSB .. LSB + W - 1
                     for lo = (max sat lsb) for hi = (min (+ sat sw) (+ lsb w))
                     when (< lo hi)
                       collect (list sf (+ slsb (- lo sat)) (- hi lo) (- lo lsb))))))
          ((rf-join f)
           (let ((at 0))
             (loop for p in (rf-join f)
                   for pf = (regs-file key p)
                   append (prog1 (loop for (sf slsb sw sat) in (rf-storage-bits key pf)
                                       collect (list sf slsb sw (+ at sat)))
                            (incf at (rf-width pf))))))
          (t (list (list f 0 (rf-width f) 0)))))

  (defun regs-codes-p (key)
    "does a register of KEY hold condition codes (DEFREGS :codes)?"
    (and (some #'rf-codes (find-regs key nil)) t))

  (defun regs-files (key)
    "the names of KEY's register files, in order"
    (mapcar #'rf-name (find-regs key)))

  (defun regs-names (key)
    "every register symbol declared for KEY (DEFREGS): the files' and views' own names, any :names of
     individual registers, and any declared :fields names; nil when KEY declares none"
    (when key
      (let ((files (find-regs key nil))
            (views (regs-views key)))
        (append (mapcar #'rf-name files)
                (mapcar #'rf-name views)
                (loop for f in files append (rf-names f))
                (loop for f in files append (mapcar #'first (rf-fields f)))))))

  ;; ---- units and slots -------------------------------------------------------------------------
  ;;
  ;; A unit is one storage register: register n of a file with storage, its bits the slot's element
  ;; (the file's :storage, else its width). REGS-UNITS gives them in DEFREGS order, a file's registers
  ;; from 0 up. A slot is where a register of any file or view lives: (unit lsb width), the unit's
  ;; bits lsb .. lsb + width - 1; a register is the list of its slots, from its low bits up
  ;; (RF-STORAGE-BITS: a :join view has one slot per part, an :alias view one in its base's unit).

  (defun rf-unit-bits (key f)
    "the bits of a unit of file F (of KEY, with storage): its :storage, else its width for KEY's model"
    (or (rf-storage f) (let ((*isa-context* key)) (static-value (rf-width f) nil))))

  (defun regs-units (key)
    "-> a vector of KEY's units, one per storage register, each (:file name :n n :bits w); N is nil for a file
     of one register"
    (coerce (loop for f in (find-regs key)
                  for bits = (rf-unit-bits key f)
                  append (if (rf-count f)
                             (loop for n below (rf-count f) collect (list :file (rf-name f) :n n :bits bits))
                             (list (list :file (rf-name f) :n nil :bits bits))))
            'vector))

  (defun regs-unit (key file n)
    "the index in REGS-UNITS of KEY of register N (nil: the one) of FILE, a file with storage"
    (let ((at 0))
      (dolist (f (find-regs key) (error "~S has no register file ~S with storage" key file))
        (when (same-name-p (rf-name f) file)
          (unless (if (rf-count f) (and (integerp n) (< -1 n (rf-count f))) (null n))
            (error "~S's file ~S has no register ~S (its count: ~S)" key file n (rf-count f)))
          (return (+ at (or n 0))))
        (incf at (or (rf-count f) 1)))))

  (defun regs-slots (key file &optional n)
    "-> ((unit lsb width) ...): the slots of register N (nil: the one) of KEY's FILE, a file or a view, from its
     low bits up"
    (let ((f (regs-file key file)))
      (loop for (sf slsb sw) in (rf-storage-bits key f)
            collect (list (regs-unit key (rf-name sf) (and (rf-count sf) n)) slsb sw))))

  ;; ---- families and lanes ----------------------------------------------------------------------
  ;;
  ;; The views are the alias facts: x86's ymm is xmm below ymmh, zmm is xmm, ymmh and zmmh; A64's q, d,
  ;; s, h and b are the low bits of vreg; MMX's mm is the low 64 bits of the x87's st. A file's family is
  ;; the files and views that share a unit with it, closed over the views (xmm's: xmm ymmh zmmh ymm zmm).
  ;; A lane of W bits of a register of R bits (W divides R) is its bits i*W .. (i+1)*W - 1, lane i: a
  ;; place for a W-bit value, the slots those bits are. REGS-LANES gives each place of a family with every
  ;; register and lane that names it: a 128-bit value in ymmh5 is lane 1 of ymm5 and of zmm5, one in bits
  ;; 127-0 of zmmh5 lane 2 of zmm5; a 256-bit value in xmm5 and ymmh5 is ymm5 and lane 0 of zmm5. Nothing
  ;; here reads a model's reach (REGS-REACHED) or a form's price (isel's lanes.lisp): a caller adds them.

  (defun rf-static-bits (key f)
    "the width of file or view F of KEY for KEY's model"
    (let ((*isa-context* key)) (static-value (rf-width f) nil)))

  (defun rf-unit-files (key f)
    "the names of the files with storage whose units hold the bits of file or view F of KEY"
    (remove-duplicates (mapcar (lambda (s) (rf-name (first s))) (rf-storage-bits key f))
                       :test #'same-name-p :from-end t))

  (defun regs-family (key file)
    "-> the names of KEY's files and views that share a unit with FILE (a file or a view), FILE among them,
     closed over the views: the files with storage in DEFREGS order, then the views in theirs"
    (let ((held (rf-unit-files key (regs-file key file)))
          (views (regs-views key)))
      (loop for grown = nil
            do (dolist (v views)
                 (let ((us (rf-unit-files key v)))
                   (when (intersection us held :test #'same-name-p)
                     (dolist (u us)
                       (unless (member u held :test #'same-name-p)
                         (setq held (append held (list u)) grown t))))))
            while grown)
      (append (loop for f in (find-regs key)
                    when (member (rf-name f) held :test #'same-name-p) collect (rf-name f))
              (loop for v in views
                    when (intersection (rf-unit-files key v) held :test #'same-name-p) collect (rf-name v)))))

  (defun regs-lanes (key file width)
    "-> ((((unit lsb width) ...) (name n lane) ...) ...): each place of WIDTH bits in the units of FILE's family
     (REGS-FAMILY, of KEY) that is a lane of one of its registers. Lane i of register n of a file or view NAME
     whose width WIDTH divides is its bits i*WIDTH up: the place is the slots (REGS-SLOTS) they are, from the
     low bits up. Each place lists every (name n lane) that names it, the narrowest register first (then in
     REGS-FAMILY order); the places are in the order of their first slot's unit, then its LSB. N is nil for a
     file of one register"
    (let* ((order (regs-family key file))
           (places nil))
      (dolist (name order)
        (let* ((f (regs-file key name))
               (bits (rf-static-bits key f)))
          (when (and (integerp bits) (>= bits width) (zerop (mod bits width)))
            (dolist (n (if (rf-count f) (loop for i below (rf-count f) collect i) (list nil)))
              (let ((slots (regs-slots key name n)))
                (dotimes (lane (floor bits width))
                  (let* ((lo (* lane width)) (hi (+ lo width)) (at 0)
                         (where (loop for (u slsb sw) in slots
                                      for a = (max lo at) for b = (min hi (+ at sw))
                                      when (< a b) collect (list u (+ slsb (- a at)) (- b a))
                                      do (incf at sw)))
                         (p (assoc where places :test #'equal))
                         (e (list name n lane bits)))
                    (if p (push e (cdr p)) (push (list where e) places)))))))))
      (flet ((rank (e) (+ (* (fourth e) 1024) (position (first e) order :test #'same-name-p))))
        (mapcar (lambda (p)
                  (cons (first p) (mapcar #'butlast (sort (copy-list (rest p)) #'< :key #'rank))))
                (sort places (lambda (a b)
                               (let ((sa (first (first a))) (sb (first (first b))))
                                 (or (< (first sa) (first sb))
                                     (and (= (first sa) (first sb)) (< (second sa) (second sb)))))))))))

  ;; ---- reach -----------------------------------------------------------------------------------
  ;;
  ;; Which registers of a file an instruction can name is a fact of its encoding: the width of the
  ;; register field. DEFREACH declares, per encoding of the ISA, the bits its field for FILE has and
  ;; the features (of the ISA's model) that encoding needs:
  ;;
  ;;   (defreach x86 (xmm :rex 4) (xmm :vex 4) (xmm :evex 5 :features (:avx512f :avx512vl)))
  ;;
  ;; A field of B bits names registers 0 .. 2^B - 1 of the file, those it has.

  (defvar *reg-reach* (make-hash-table :test 'eq) "state type -> ((file encoding bits features) ...)")

  (defun regs-reach (key file)
    "-> ((encoding bits features) ...): the encodings DEFREACH declares for KEY's FILE, in order"
    (loop for (f enc bits features) in (gethash (isa-key key) *reg-reach*)
          when (same-name-p f file) collect (list enc bits features)))

  (defun regs-reached (key file &key (model nil model-p) every)
    "the numbers of FILE's registers (of KEY) an encoding names: those some encoding names, or with EVERY those
     each names; only the encodings whose features MODEL (a model's name) has, when MODEL is given (nil: none
     has any). Nil when DEFREACH declares no encoding of FILE"
    (let* ((f (regs-file key file))
           (encs (remove-if-not (lambda (e) (or (null (third e)) (not model-p)
                                                (and model (model-has-all model (third e)))))
                                (regs-reach key file)))
           (n (and encs (reduce (if every #'min #'max) (mapcar (lambda (e) (ash 1 (second e))) encs)))))
      (and n (loop for i below (min n (or (rf-count f) 1)) collect i)))))

(defmacro defreach (state &rest entries)
  "declare the register fields of STATE's encodings: each (file encoding bits &key features), the field for
   FILE of ENCODING has BITS bits, and ENCODING needs FEATURES of the ISA's model"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setf (gethash ',state *reg-reach*)
           ',(mapcar (lambda (e) (destructuring-bind (file enc bits &key features) e (list file enc bits features)))
                     entries))
     ',state))

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun parse-reg-field (spec)
    "(name lsb &optional (width 1) &key count stride) -> (name lsb width count stride)"
    (destructuring-bind (name lsb &optional (width 1) &key count stride) spec
      (list name lsb width count (or stride width))))

  (defun make-regs-file (state spec)
    (destructuring-bind (name &key count width storage zero zero-reads slot role scratch names fields
                              (codes nil codes-given) uniform alias join (memory nil memory-p) order below whole doc)
        spec
      (unless width (error "register file ~S of ~S has no :width" name state))
      (when (and (eq role :flags) (not codes-given))
        (error "register file ~S of ~S is :role :flags with no :codes (its condition codes; t: all of it, (): none)"
               name state))
      (dolist (c (if (eq codes t) nil codes))
        (unless (find c fields :key #'first :test #'same-name-p)
          (error "register file ~S of ~S: :codes names ~S, none of its :fields ~S" name state c
                 (mapcar #'first fields))))
      (when (or memory-p order)
        (unless (and memory-p (member order '(:le :be)) (member width '(8 16 32 64)) count)
          (error "register file ~S of ~S: :memory ~S needs :order :le or :be (~S), :width 8, 16, 32 or 64 (~S) and a :count (~S)"
                 name state memory order width count))
        (when (or storage zero zero-reads slot uniform)
          (error "register file ~S of ~S lies in memory: no :storage, :zero, :zero-reads, :slot or :uniform" name state)))
      (when (and below (not (and (integerp below) (integerp width) (<= 1 below (ash 1 width)))))
        (error "register file ~S of ~S: :below ~S is no number of 1 to 2^~S" name state below width))
      (when (or alias join)
        (loop for (key v) on (cdr spec) by #'cddr
              unless (member key '(:count :width :alias :join :doc))
                do (error "register file ~S of ~S is a view (~S): it has no storage, so no ~S ~S"
                          name state (if alias :alias :join) key v))
        (when (and alias join)
          (error "register file ~S of ~S: :alias ~S and :join ~S, a view is one or the other" name state alias join))
        (unless (or (null alias) (and (consp alias) (= (length alias) 2) (symbolp (first alias))
                                      (integerp (second alias)) (>= (second alias) 0)))
          (error "register file ~S of ~S: :alias ~S is not (base-file lsb)" name state alias))
        (unless (or (null join) (and (consp join) (cdr join) (every #'symbolp join)))
          (error "register file ~S of ~S: :join ~S is not two files or more" name state join)))
      (make-regfile :name name :count count :width width :storage storage :zero zero
                    :zero-reads zero-reads :role role :scratch scratch :names names :uniform uniform :whole whole :doc doc
                    :alias alias :join join :memory (and memory-p memory) :order order :below below
                    :slot (unless (or alias join)
                            (or slot (intern (concatenate 'string (symbol-name state) "-" (symbol-name name))
                                             (symbol-package state))))
                    :fields (mapcar #'parse-reg-field fields) :codes codes)))

  (defun check-regs-view (state f files)
    "view F of STATE against FILES, the files declared before it: what it names exists, has its count,
     and holds its bits"
    (flet ((base (name)
             (or (find name files :key #'rf-name :test #'same-name-p)
                 (error "the view ~S of ~S names ~S, no register file declared before it (before it: ~A)"
                        (rf-name f) state name (if files (format nil "~S" (mapcar #'rf-name files)) "none")))))
      (let ((parts (if (rf-alias f) (list (base (first (rf-alias f)))) (mapcar #'base (rf-join f)))))
        (dolist (p parts)
          (unless (eql (rf-count p) (rf-count f))
            (error "the view ~S of ~S has ~S registers, ~S has ~S: a view's register n is its file's register n"
                   (rf-name f) state (rf-count f) (rf-name p) (rf-count p))))
        (let ((w (rf-width f)) (ws (mapcar #'rf-width parts)))
          (when (and (integerp w) (every #'integerp ws))
            (if (rf-alias f)
                (unless (<= (+ (second (rf-alias f)) w) (first ws))
                  (error "the view ~S of ~S is ~D bits at bit ~D of ~S, which has ~D"
                         (rf-name f) state w (second (rf-alias f)) (rf-name (first parts)) (first ws)))
                (unless (= w (reduce #'+ ws))
                  (error "the view ~S of ~S is ~D bits wide, its parts ~S are ~S: ~D"
                         (rf-name f) state w (rf-join f) ws (reduce #'+ ws)))))))))

  (defun regs-in-one-place (files)
    "two of FILES that lie in memory at numbers and overlap, or nil"
    (loop for (f . more) on (remove-if-not (lambda (f) (integerp (rf-memory f))) files)
          do (dolist (g more)
               (flet ((end (x) (+ (rf-memory x) (* (rf-count x) (floor (rf-width x) 8)))))
                 (when (and (< (rf-memory f) (end g)) (< (rf-memory g) (end f))) (return-from regs-in-one-place (list f g)))))))

  (defun regs-limit (key file)
    "the values of FILE's registers (of KEY) are below this: :BELOW, or what the width allows"
    (let ((f (regs-file key file))) (or (rf-below f) (ash 1 (rf-width f)))))

  (defun install-regs (state specs)
    "STATE's files of SPECS: those with storage into *REGS*, the views (checked) into *REG-VIEWS*"
    (let ((all nil))
      (dolist (spec specs)
        (let ((f (make-regs-file state spec)))
          (when (rf-view-p f) (check-regs-view state f (reverse all)))
          (push f all)))
      (setq all (nreverse all))
      (let ((two (regs-in-one-place all)))
        (when two (error "~S and ~S of ~S lie at one place in memory; the second should be a view (:alias)" (rf-name (first two)) (rf-name (second two)) state)))
      (setf (gethash state *regs*) (remove-if #'rf-view-p all)
            (gethash state *reg-views*) (remove-if-not #'rf-view-p all))
      state))

  (defun env-file (env file form)
    "the register file FILE of the ISA in scope"
    (regs-file (isa-in-scope env form) file))

  (defun rf-static-width (f env)
    (static-value (rf-width f) env)))

(defmacro defregs (state &rest files)
  "declare the register files of the state type STATE (docs/norm.md, topic 1):
   each (name &key count width storage zero zero-reads slot role scratch names fields uniform memory order below whole doc), or a view
   of others' bits (name &key count width alias join doc), or (:when CONDITION FILE...) for the files a
   model has (CONDITION read when the description loads, with the model in scope)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (install-regs ',state
       (append ,@(mapcar (lambda (f)
                           (if (and (consp f) (eq (car f) :when))
                               `(when ,(second f)
                                  (list ,@(mapcar (lambda (x) `',x) (cddr f))))
                               `(list ',f)))
                         files)))
     ',state))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun view-reg (file n)
    "the read of register N of FILE (nil: its one register)"
    (if n `(reg ,file ,n) `(reg ,file)))

  (defun view-read (f n env)
    "register N (nil: the one) of view F, a form over the files it names"
    (if (rf-alias f)
        (destructuring-bind (base lsb) (rf-alias f)
          (let ((w (rf-static-width f env)))
            (if (= lsb 0) `(wrap ,w ,(view-reg base n)) `(bit-field ,(view-reg base n) ,lsb ,w))))
        (let ((at 0) (acc nil))
          (dolist (p (rf-join f) acc)
            (let ((pw (rf-static-width (env-file env p `(reg ,(rf-name f))) env)))
              (setq acc (if acc `(dpb ,(view-reg p n) (byte ,pw ,at) ,acc) (view-reg p n)))
              (incf at pw))))))

  (defun view-write (f n v env)
    "the write of V to register N (nil: the one) of view F: an alias's base keeps its other bits, a
     join's parts take theirs"
    (let* ((g (if (atom n) n (gensym "N"))) (x (if (atom v) v (gensym "V")))
           (binds (append (unless (atom n) `((,g ,n))) (unless (atom v) `((,x ,v)))))
           (set (lambda (file val) (if g `(set-reg ,file ,g ,val) `(set-reg ,file ,val))))
           (w (if (rf-alias f)
                  (destructuring-bind (base lsb) (rf-alias f)
                    (funcall set base `(dpb ,x (byte ,(rf-static-width f env) ,lsb) ,(view-reg base g))))
                  (let ((at 0))
                    `(progn ,@(loop for p in (rf-join f)
                                    for pw = (rf-static-width (env-file env p `(set-reg ,(rf-name f))) env)
                                    collect (funcall set p (if (= at 0) `(wrap ,pw ,x) `(bit-field ,x ,at ,pw)))
                                    do (incf at pw))
                            nil)))))
      (if binds `(let ,binds ,w) w))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rf-address (f n)
    "the address of register N of F, a file in memory"
    (let* ((bytes (floor (rf-width f) 8)) (at (if (= bytes 1) n `(* ,bytes ,n))))
      (if (eql (rf-memory f) 0) at `(+ ,(rf-memory f) ,at)))))

;; (reg file n) / (reg file): a register's value
(defmacro reg (file &optional (n nil n-p) &environment env)
  (let ((f (env-file env file `(reg ,file))))
    (cond ((and (rf-view-p f) (eq (and (rf-count f) t) n-p)) (view-read f (and n-p n) env))
          ((not (rf-count f))
           (when n-p (error "~S is one register: (reg ~S) takes no number" file file))
           `(,(rf-slot f) cpu))
          ((not n-p) (error "(reg ~S) needs a register number" file))
          ((rf-memory f) `(mem-read ,(rf-width f) ,(rf-address f n) ,(rf-order f)))
          ((rf-zero-reads f)
           (if (atom n)
               `(if (= ,n ,(rf-zero-reads f)) 0 (aref (,(rf-slot f) cpu) ,n))
               (let ((g (gensym "N")))
                 `(let ((,g ,n)) (if (= ,g ,(rf-zero-reads f)) 0 (aref (,(rf-slot f) cpu) ,g))))))
          (t `(aref (,(rf-slot f) cpu) ,n)))))

;; (reg0 file n): (RA|0), 0 when n is 0, else register n
(defmacro reg0 (file n)
  (let ((g (gensym "N")))
    `(let ((,g ,n)) (if (= ,g 0) 0 (reg ,file ,g)))))

;; (set-reg file n v) / (set-reg file v): write a value of the file's width;
;; a write to a :zero register is dropped; its value is computed all the
;; same, before the test, so what computing it does (a load's access of
;; memory or of a device) happens for the zero register too
(defmacro set-reg (file n-or-v &optional (v nil v-p) &environment env)
  (let ((f (env-file env file `(set-reg ,file))))
    (cond ((and (rf-view-p f) (eq (and (rf-count f) t) v-p))
           (if v-p (view-write f n-or-v v env) (view-write f nil n-or-v env)))
          ((not (rf-count f))
           (when v-p (error "~S is one register: (set-reg ~S v)" file file))
           `(progn (setf (,(rf-slot f) cpu) ,n-or-v) nil))
          ((not v-p) (error "(set-reg ~S n v) needs a register number and a value" file))
          ((rf-memory f) `(progn (mem-write ,(rf-width f) ,(rf-address f n-or-v) ,v ,(rf-order f)) nil))
          ((rf-zero f)
           (let* ((g (if (atom n-or-v) n-or-v (gensym "N")))
                  (x (if (atom v) v (gensym "V")))
                  (binds (append (unless (atom n-or-v) `((,g ,n-or-v))) (unless (atom v) `((,x ,v)))))
                  (w `(unless (= ,g ,(rf-zero f)) (setf (aref (,(rf-slot f) cpu) ,g) ,x))))
             (if binds `(let ,binds ,w) w)))
          (t `(progn (setf (aref (,(rf-slot f) cpu) ,n-or-v) ,v) nil)))))

;; (set-registers (place value) ...): every value is made before the first write, as a chip's step has it. PLACE is (file) or
;; FILE, (file n), or (file i count): the registers 0 to COUNT - 1, the variable I the number in VALUE. The writes are done in
;; the order they stand in, so where two of them are to one register, by one name or by two, the last one stays
(defmacro set-registers (&rest writes &environment env)
  (let* ((all (loop for (place value) in writes
                    append (if (and (consp place) (cddr place))
                               (loop for k below (third place) collect (list (list (first place) k) (subst k (second place) value)))
                               (list (list (if (consp place) place (list place)) value)))))
         (names (mapcar (lambda (w) (declare (ignore w)) (gensym "V")) all)))
    `(let* ,(mapcar (lambda (name w) (list name (second w))) names all)
       (declare ,@(mapcar (lambda (name w)
                            (let ((f (env-file env (caar w) `(set-registers ,(first w)))))
                              `(type (unsigned-byte ,(or (rf-storage f) (rf-static-width f env))) ,name)))
                          names all))
       ,@(mapcar (lambda (name w) `(set-reg ,@(first w) ,name)) names all)
       nil)))

;; (set-reg-ext file n w v how) / (set-reg-ext file w v how): a W-bit result
;; into the file's width WF; HOW :zero zero-extends, :sign sign-extends, :keep
;; keeps the register's bits above W. When W = WF all three are (wrap w v).
(defmacro set-reg-ext (file &rest args &environment env)
  (let* ((f (env-file env file `(set-reg-ext ,file)))
         (one (not (rf-count f))))
    (destructuring-bind (n w v how) (if one (cons nil args) args)
      (let* ((wf (rf-static-width f env))
             (val (cond ((>= w wf) `(wrap ,wf ,v))
                        (t (ecase how
                             (:zero `(wrap ,w ,v))
                             (:sign `(wrap ,wf (sext ,w ,v)))
                             (:keep `(dpb ,v (byte ,w 0) ,(if one `(reg ,file) `(reg ,file ,n)))))))))
        (if one `(set-reg ,file ,val) `(set-reg ,file ,n ,val))))))

;;; ---- topic 2: flags as registers ------------------------------------------------
;;;
;;; A flags register is an ordinary register whose fields are declared at
;;; their architectural positions (LSB-0):
;;;
;;;   (rflags :width 64 :role :flags :codes (cf pf af zf sf of) :fields ((cf 0) (pf 2) (af 4) (zf 6) (sf 7) (of 11)))
;;;   (cr :width 32 :fields ((crf 28 4 :count 8 :stride -4) (lt 31) (gt 30) (eq 29) (so 28)))
;;;
;;; A field is (name lsb &optional (width 1) &key count stride); one with a
;;; :count is an array of fields, element i at lsb + i * stride. A reader
;;; names the register and the field, a writer writes fields of the old
;;; value: there is no implicit condition code, a field not written keeps
;;; its value, and an undefined one is written (undefined w) (GCC's cc0
;;; lesson, docs/norm.md topic 2).
;;;
;;;   (reg-field rflags zf)            (reg-field cr crf 3)
;;;   (set-reg-field rflags cf v)      (set-reg-field cr (crf 0) v)
;;;   (set-reg-fields rflags cf c zf z sf s)   one write, every value read before it

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rf-field (f name)
    "the field NAME (any package) of register file F: (name lsb width count stride)"
    (or (find name (rf-fields f) :key #'first :test #'same-name-p)
        (error "register ~S has no field ~S" (rf-name f) name)))

  (defun field-pos (field i)
    "the position of FIELD (element I of an arrayed one): a number or a form"
    (destructuring-bind (name lsb width count stride) field
      (declare (ignore width))
      (cond ((null count)
             (when i (error "field ~S is not an array: no index ~S" name i))
             lsb)
            ((null i) (error "field ~S is an array of ~D: give an index" name count))
            ((integerp i)
             (unless (< -1 i count) (error "field ~S has no element ~D" name i))
             (+ lsb (* i stride)))
            (t `(+ ,lsb (* ,i ,stride))))))

  (defun field-spec (f spec)
    "SPEC (a field name, or (name i)) -> width, position"
    (multiple-value-bind (name i) (if (consp spec) (values (first spec) (second spec)) (values spec nil))
      (let ((field (rf-field f name)))
        (values (third field) (field-pos field i)))))

  (defun single-file (env file form)
    (let ((f (env-file env file form)))
      (when (rf-count f)
        (error "~S: fields are fields of one register, not of the file ~S" form file))
      f)))

(defmacro reg-field (file field &optional i &environment env)
  (let ((f (single-file env file `(reg-field ,file ,field))))
    (multiple-value-bind (w pos) (field-spec f (if i (list field i) field))
      `(bit-field (reg ,file) ,pos ,w))))

(defmacro set-reg-fields (file &rest field-values &environment env)
  (let ((f (single-file env file `(set-reg-fields ,file)))
        (old (gensym "OLD"))
        (vars nil) (writes nil))
    (loop for (spec v) on field-values by #'cddr
          do (multiple-value-bind (w pos) (field-spec f spec)
               (let ((g (gensym "V")))
                 (push (list g v) vars)
                 (push (list g w pos) writes))))
    ;; every value is computed before the register is written (psetq)
    `(let* (,@(reverse vars) (,old (reg ,file)))
       (set-reg ,file ,(reduce (lambda (acc wr) `(dpb ,(first wr) (byte ,(second wr) ,(third wr)) ,acc))
                               (reverse writes) :initial-value old)))))

(defmacro set-reg-field (file field v)
  `(set-reg-fields ,file ,field ,v))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun field-position (isa place)
    "-> width and position (a number, or an expression on fields for an
     element of an arrayed field) of PLACE, (:flag F f [i]) of ISA's
     registers; nil when it is none"
    (let* ((file (and (consp place) (eq (car place) :flag) (regs-file isa (second place) nil)))
           (spec (and file (rf-field file (third place)))))
      (when spec
        (destructuring-bind (name lsb width count stride) spec
          (declare (ignore name))
          (let ((i (fourth place)))
            (values width
                    (cond ((null count) lsb)
                          ((integerp i) (+ lsb (* i stride)))
                          ((= stride -1) `(- ,lsb ,i))
                          ((< stride 0) `(- ,lsb (* ,(- stride) ,i)))
                          ((= stride 1) `(+ ,lsb ,i))
                          (t `(+ ,lsb (* ,stride ,i))))))))))

  (defun merge-field-writes (isa w)
    "W (latest first) with each register's field writes folded into one write
     of the register, (:place (:rf F)), at the place of its last write"
    (let ((regs nil))
      (dolist (p w)
        (let ((place (and (consp (car p)) (eq (car (car p)) :place) (second (car p)))))
          (when (field-position isa place) (pushnew (second place) regs :test #'equal))))
      (dolist (f regs w)
        (let* ((mine (lambda (p) (and (consp (car p)) (eq (car (car p)) :place) (consp (second (car p)))
                                      (member (car (second (car p))) '(:rf :flag))
                                      (equal (second (second (car p))) f))))
               (value (list :rf f)))
          (dolist (p (reverse (remove-if-not mine w)))
            (if (eq (car (second (car p))) :rf)
                (setq value (cdr p))
                (multiple-value-bind (width pos) (field-position isa (second (car p)))
                  (setq value `(dpb ,(cdr p) (byte ,width ,pos) ,value)))))
          (let ((at (position-if mine w)))
            (setq w (append (remove-if mine (subseq w 0 at))
                            (list (cons (list :place (list :rf f)) value))
                            (remove-if mine (subseq w at)))))))))

  (defun guest-scratch-registers (isa)
    "the names of ISA's registers DEFREGS declares :scratch: written and
     read within one instruction, so their writes are no result"
    (mapcar #'rf-name (remove-if-not #'rf-scratch (find-regs isa))))

  (defun join-views (isa)
    "-> ((view low high low-width) ...): ISA's :join views of two files (their names),
     the low file's width; a view whose parts' widths for ISA's model are not its own is none"
    (let ((*isa-context* isa))
      (loop for v in (regs-views isa)
            for parts = (rf-join v)
            for (lw hw) = (and parts (= (length parts) 2)
                               (mapcar (lambda (p) (static-value (rf-width (regs-file isa p)) nil))
                                       parts))
            when (and (integerp lw) (integerp hw) (eql (+ lw hw) (static-value (rf-width v) nil)))
              collect (list (rf-name v) (first parts) (second parts) lw))))

  (defun join-part (isa file n)
    "the leaf of register N of ISA's file FILE: (:reg n) for the :gpr file"
    (let ((f (regs-file isa file)))
      (if (eq (rf-role f) :gpr) (list :reg n) (list :rf (rf-name f) n))))

  (defun join-part-p (x isa file n)
    "is X register N of ISA's file FILE?"
    (let ((p (join-part isa file n)))
      (and (consp x) (eq (car x) (car p)) (= (length x) (length p)) (equal (car (last x)) n)
           (or (eq (car x) :reg) (same-name-p (second x) (second p))))))

  (defun join-view-fold (e isa)
    "E with each (logior (ash HIGH w) LOW), the parts of a register of one of ISA's :join views, as (:rf VIEW n)"
    (let ((views (join-views isa)))
      (labels ((reg-n (x) (and (consp x) (case (car x)
                                           (:reg (and (= (length x) 2) (list (second x))))
                                           (:rf (and (= (length x) 3) (list (third x)))))))
               (one (h l)
                 (and (consp h) (eq (car h) 'ash) (= (length h) 3)
                      (let ((n (reg-n l)))
                        (and n (loop for (v lo hi lw) in views
                                     thereis (and (eql (third h) lw) (join-part-p l isa lo (car n))
                                                  (join-part-p (second h) isa hi (car n))
                                                  (list :rf v (car n))))))))
               (walk (e)
                 (cond ((atom e) e)
                       ((and (eq (car e) 'logior) (= (length e) 3)
                             (or (one (second e) (third e)) (one (third e) (second e)))))
                       (t (cons (walk (car e)) (walk (cdr e)))))))
        (if views (walk e) e))))

  (defun join-view-unfold (e isa)
    "E with each (:rf VIEW n) of one of ISA's :join views as its parts, (logior (ash HIGH w) LOW)"
    (let ((views (join-views isa)))
      (labels ((walk (e)
                 (cond ((atom e) e)
                       ((and (eq (car e) :rf) (= (length e) 3) (symbolp (second e))
                             (find (second e) views :key #'first :test #'same-name-p))
                        (destructuring-bind (v lo hi lw) (find (second e) views :key #'first :test #'same-name-p)
                          (declare (ignore v))
                          `(logior (ash ,(join-part isa hi (third e)) ,lw) ,(join-part isa lo (third e)))))
                       (t (cons (walk (car e)) (walk (cdr e)))))))
        (if views (walk e) e))))

  (defun join-view-write (isa low-file high-file n low high)
    "-> the target (:rf VIEW n) and the whole value X when register N of LOW-FILE gets LOW and of HIGH-FILE
     HIGH, the parts of one of ISA's :join views given (wrap w X) and (wrap w' (ash X (- w))); else nil"
    (let ((x (and (consp low) (eq (car low) 'wrap) (= (length low) 3) (third low))))
      (loop for (v lo hi lw) in (join-views isa)
            when (and x (same-name-p lo low-file) (same-name-p hi high-file) (eql (second low) lw)
                      (consp high) (eq (car high) 'wrap) (equal (third high) `(ash ,x ,(- lw))))
              return (values (list :rf v n) x))))

  (defun mentions-slot-p (x slot)
    "does X read the state slot SLOT, (:slot SLOT ...)?"
    (cond ((atom x) nil)
          ((and (eq (car x) :slot) (symbolp (second x)) (same-name-p (second x) slot)) t)
          ((eq (car x) 'quote) nil)
          (t (some (lambda (y) (mentions-slot-p y slot)) x))))

  (defun seed-fold (x seeds)
    "X with each read of a seed's field, (bit-field (:slot SLOT) POS WIDTH), or
     (bit-at (:slot SLOT) POS) of a field of one bit, its value"
    (cond ((atom x) x)
          ((and (member (car x) '(bit-field bit-at)) (consp (second x)) (eq (car (second x)) :slot))
           (let ((sd (find-if (lambda (sd) (and (same-name-p (first sd) (second (second x)))
                                                (eql (second sd) (third x))
                                                (eql (third sd) (if (eq (car x) 'bit-at) 1 (fourth x)))))
                              seeds)))
             (if sd (fourth sd) x)))
          (t (cons (seed-fold (car x) seeds) (mapcar (lambda (y) (seed-fold y seeds)) (cdr x))))))

  (defun seed-guard-p (g)
    (and (consp g) (eq (car g) 'seed)))

  (defun seeds-read-p (effects seeds)
    "do EFFECTS read a field of one of SEEDS, (bit-field (:slot SLOT) POS WIDTH)?"
    (labels ((walk (x)
               (cond ((atom x) nil)
                     ((eq (car x) 'quote) nil)
                     ((and (member (car x) '(bit-field bit-at)) (consp (second x)) (eq (car (second x)) :slot)
                           (some (lambda (sd) (and (same-name-p (first sd) (second (second x)))
                                                   (eql (second sd) (third x))
                                                   (eql (third sd) (if (eq (car x) 'bit-at) 1 (fourth x)))))
                                 seeds))
                      t)
                     (t (or (walk (car x)) (some #'walk (cdr x)))))))
      (walk (mapcar #'cdr effects))))

  (defun state-leaves (x)
    "the reads of state in X ((:reg r), (:rf F n), (:slot s), (:fpr n), (:flag ...)), each once"
    (let ((out nil))
      (labels ((walk (y)
                 (cond ((atom y) nil)
                       ((eq (car y) 'quote) nil)
                       ((member (car y) '(:reg :rf :slot :fpr :flag)) (pushnew y out :test #'equal))
                       (t (mapc #'walk (if (symbolp (car y)) (cdr y) y))))))
        (walk x))
      out))

  (defun division-by-state-p (x)
    "does X divide (TRUNCATE, REM, FLOOR, MOD) by a value that reads the state?"
    (and (consp x) (not (eq (car x) 'quote))
         (or (and (member (car x) '(truncate rem floor mod)) (= (length x) 3) (state-leaves (third x)) t)
             (some #'division-by-state-p (if (symbolp (car x)) (cdr x) x)))))

  (defun register-count-shift (expr)
    "the first shift (ASH, ROTL, ROTR) in EXPR whose count reads a register or a slot, else nil"
    (labels ((state-p (y)
               (and (consp y)
                    (or (member (car y) '(:reg :rf :slot :gpr))
                        (and (not (eq (car y) 'quote)) (some #'state-p (if (listp (cdr y)) (cdr y) nil))))))
             (walk (y)
               (when (and (consp y) (not (eq (car y) 'quote)) (listp (cdr y)))
                 (let ((count (case (car y) (ash (third y)) ((rotl rotr) (fourth y)))))
                   (if (and count (state-p count))
                       y
                       (some #'walk (cdr y)))))))
      (walk expr))))
