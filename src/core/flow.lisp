;;;; flow.lisp - control flow: pc, the next pc, delay slots, links, in one model for every ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/norm.md, topic 4. Every ISA has the instruction executing (pc) and
;;;; the next one (npc); an ISA with a branch delay slot also the one after
;;;; (nnpc). A step sets the fall-through, runs the instruction, and with no
;;;; exception pending moves the chain forward. The ISA declares where they
;;;; live and its parameters once,
;;;;
;;;;   (defcontrol mips :pc (mips-pc cpu) :npc (mips-npc cpu) :nnpc (mips-nnpc cpu)
;;;;     :taken (mips-jmp cpu) :delay 1 :addr-width 32 :insn-bytes 4 :rel-base :next
;;;;     :load-delay (:reg (mips-ldr cpu) :value (mips-ldv cpu) :when (model-has :load-delay)))
;;;;
;;;; and the bodies say
;;;;
;;;;   (insn-pc)                the instruction's address
;;;;   (branch-to target)       the next instruction (delay 0) or the one after the
;;;;                            delay slot (delay 1) is at TARGET, wrapped to the
;;;;                            address width (aligned down with :align)
;;;;   (pc-rel offset)          a relative target: pc (:rel-base :pc), the delay
;;;;                            slot's address as pc + insn-bytes (:next), or
;;;;                            the next instruction's address npc (:npc) plus
;;;;                            OFFSET
;;;;   (link-address)           the return address, past the delay slot: from
;;;;                            pc, or from npc with :rel-base :npc
;;;;
;;;; :next and :npc differ only for a branch in another branch's delay slot,
;;;; whose next instruction is the first branch's target: a CPU that forms
;;;; its targets and links from the next instruction's address (the VR4300,
;;;; src/isa/mips) declares :npc. :rel-base may be a model form that
;;;; expands to the keyword (STATIC-VALUE), for an ISA whose models differ.
;;;;   (nullify)                a branch-likely not taken: its delay slot is skipped
;;;;   (branch-now target)      in an ISA with a delay slot, a branch that has
;;;;                            none (SuperH's BT and BF): the next instruction
;;;;                            is at TARGET; in an ISA without one, branch-to
;;;;   (set-reg-load f n v)     a load into a register, through the load delay slot
;;;;                            where one is in effect
;;;;   (end-block)              ends a translation block (nothing at run time)
;;;;   (step-begin) (step-end)  the step's fall-through and its move forward
;;;;
;;;; A control stack: an ISA that keeps the targets of later branches on a
;;;; stack of tokens, each of a kind (SM53's reconvergence stack: SSY pushes
;;;; a SYNC token that SYNC pops), declares it once,
;;;;
;;;;   (defstack sm53 :kind (sm53-crs-kind cpu) :target (sm53-crs-target cpu)
;;;;     :depth (sm53-crs-depth cpu) :size +crs-depth+ :overflow :crs :underflow :crs)
;;;;
;;;; (KIND and TARGET arrays of SIZE, DEPTH the tokens held), and the bodies say
;;;;
;;;;   (push-token kind target) a token of KIND (a constant) whose target is
;;;;                            TARGET; past SIZE tokens, (raise OVERFLOW)
;;;;   (pop-token kind)         to the nearest token of KIND: it and the tokens
;;;;                            above it are dropped, and (branch-to its target);
;;;;                            with none, (raise UNDERFLOW)
;;;;
;;;; A translator reads the two forms as they are (src/isel/symexec.lisp
;;;; records them as effects), so it can follow the stack at translation
;;;; time: a pop whose token is known is a plain branch.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *controls* (make-hash-table :test 'eq) "state type -> its control plist")

  (defun find-control (key &optional (errorp t))
    (or (gethash (isa-key key) *controls*)
        (and errorp (error "no control flow is declared for ~S (DEFCONTROL)" key))))

  (defun env-control (env form)
    (find-control (isa-in-scope env form)))

  (defun control-place (c key form)
    (or (getf c key) (error "~S: the ISA declares no ~S (DEFCONTROL)" form key))))

(defmacro defcontrol (state &rest props &key pc npc nnpc taken (delay 0) delay-state load-delay
                                             (addr-width 64) storage align (insn-bytes 4) insn-align (rel-base :pc) carried)
  "declare the ISA's control flow (see the header): the places of PC, NPC and
   NNPC (with a delay slot), TAKEN (1 when a branch was taken), DELAY (0 or 1),
   DELAY-STATE (the places and model conditions for a slot),
   LOAD-DELAY (:reg place :value place [:copy place] :when test), ADDR-WIDTH, STORAGE (the
   places' width in the state when wider than ADDR-WIDTH), ALIGN,
   INSN-BYTES, INSN-ALIGN, REL-BASE (:pc, :next or :npc, or a model form giving one), CARRIED (the places a step leaves
   for the next instruction: in a delay slot, a load in flight, a hazard; all 0 at a clean boundary, where a
   recompiled block may start)"
  (declare (ignore props))
  (unless (member delay '(0 1)) (error "DEFCONTROL ~S: :delay is 0 or 1" state))
  (when (and (= delay 1) (null nnpc)) (error "DEFCONTROL ~S: a delay slot needs :nnpc" state))
  (let ((insn-align (or insn-align (if (integerp insn-bytes) insn-bytes 1))))
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setf (gethash ',state *controls*)
             '(:pc ,pc :npc ,npc :nnpc ,nnpc :taken ,taken :delay ,delay :delay-state ,delay-state :load-delay ,load-delay
               :addr-width ,addr-width :storage ,storage :align ,align :insn-bytes ,insn-bytes :insn-align ,insn-align
               :rel-base ,rel-base :carried ,carried))
       ',state)))

(defmacro insn-pc (&environment env)
  (control-place (env-control env '(insn-pc)) :pc '(insn-pc)))

(defmacro branch-to (target &environment env)
  (let* ((c (env-control env `(branch-to ,target)))
         (aw (getf c :addr-width))
         (to (if (getf c :align)
                 `(wrap ,aw (logandc2 ,target ,(1- (getf c :align))))
                 `(wrap ,aw ,target))))
    (if (= (getf c :delay) 0)
        `(progn (setf ,(getf c :npc) ,to) nil)
        `(progn (setf ,(getf c :nnpc) ,to
                      ,@(when (getf c :taken) (list (getf c :taken) 1)))
                nil))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun control-rel-base (c env)
    "the :rel-base of control plist C in ENV: a keyword, or a model form giving one"
    (let ((b (getf c :rel-base)))
      (if (consp b) (static-value b env) b))))

(defmacro pc-rel (offset &environment env)
  (let ((c (env-control env `(pc-rel ,offset))))
    (ecase (control-rel-base c env)
      (:pc `(+ ,(getf c :pc) ,offset))
      (:next `(+ ,(getf c :pc) ,(getf c :insn-bytes) ,offset))
      (:npc `(+ ,(control-place c :npc '(pc-rel)) ,offset)))))

(defmacro link-address (&environment env)
  (let ((c (env-control env '(link-address))))
    (cond ((eq (getf c :insn-bytes) :variable)
           (getf c :npc))      ; variable length: the step set npc to the next instruction
          ((eq (control-rel-base c env) :npc)
           `(+ ,(getf c :npc) ,(* (getf c :insn-bytes) (getf c :delay))))
          (t `(+ ,(getf c :pc) ,(* (getf c :insn-bytes) (1+ (getf c :delay))))))))

(defmacro nullify (&environment env)
  (let ((c (env-control env '(nullify))))
    (unless (= (getf c :delay) 1) (error "(nullify) in an ISA without delay slots"))
    `(progn (setf ,(getf c :npc) ,(getf c :nnpc)
                  ,(getf c :nnpc) (wrap ,(getf c :addr-width) (+ ,(getf c :nnpc) ,(getf c :insn-bytes))))
            nil)))

(defmacro branch-now (target &environment env)
  (let* ((c (env-control env `(branch-now ,target)))
         (aw (getf c :addr-width))
         (to (if (getf c :align)
                 `(wrap ,aw (logandc2 ,target ,(1- (getf c :align))))
                 `(wrap ,aw ,target))))
    (if (= (getf c :delay) 0)
        `(progn (setf ,(getf c :npc) ,to) nil)
        (let ((g (gensym "TO")))
          `(let ((,g ,to))
             (setf ,(getf c :npc) ,g
                   ,(getf c :nnpc) (wrap ,aw (+ ,g ,(getf c :insn-bytes))))
             nil)))))

(defmacro set-reg-load (file n v &environment env)
  (let* ((c (env-control env `(set-reg-load ,file)))
         (ld (getf c :load-delay)))
    (if (and ld (static-value (getf ld :when t) env))
        ;; a load into register 0 still makes its access (SET-REG, regs.lisp)
        (let* ((g (if (atom n) n (gensym "N")))
               (x (if (atom v) v (gensym "V")))
               (binds (append (unless (atom n) `((,g ,n))) (unless (atom v) `((,x ,v))))))
          `(,@(if binds `(let ,binds) '(progn))
             (unless (= ,g 0) (setf ,(getf ld :reg) ,g ,(getf ld :value) ,x))
             nil))
        `(set-reg ,file ,n ,v))))

(defmacro end-block () nil)

(defmacro step-begin (&optional length &environment env)
  "the fall-through before an instruction; LENGTH, its decoded length, for an ISA of variable-length
   instructions (:insn-bytes :variable)"
  (let* ((c (env-control env '(step-begin))) (aw (getf c :addr-width))
         (b (if (eq (getf c :insn-bytes) :variable)
                (or length (error "(step-begin) of a variable-length ISA needs the length"))
                (getf c :insn-bytes))))
    (if (= (getf c :delay) 0)
        `(progn (setf ,(getf c :npc) (wrap ,aw (+ ,(getf c :pc) ,b))) nil)
        `(progn (setf ,(getf c :nnpc) (wrap ,aw (+ ,(getf c :npc) ,b))
                      ,@(when (getf c :taken) (list (getf c :taken) 0)))
                nil))))

(defmacro step-end (&environment env)
  (let ((c (env-control env '(step-end))))
    (if (= (getf c :delay) 0)
        `(progn (setf ,(getf c :pc) ,(getf c :npc)) nil)
        `(progn (setf ,(getf c :pc) ,(getf c :npc) ,(getf c :npc) ,(getf c :nnpc)) nil))))

;;; ---- a control stack --------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *stacks* (make-hash-table :test 'eq) "state type -> its control stack's plist")

  (defun find-stack (key &optional (errorp t))
    (or (gethash (isa-key key) *stacks*)
        (and errorp (error "no control stack is declared for ~S (DEFSTACK)" key)))))

(defmacro defstack (state &key kind target depth size overflow underflow)
  "declare the ISA's control stack (see the header): the places of the
   tokens' KIND and TARGET arrays and of the DEPTH, the SIZE, and the
   exceptions of a push past it (OVERFLOW) and of a pop with no token of
   its kind (UNDERFLOW)"
  (unless (and kind target depth size overflow underflow)
    (error "DEFSTACK ~S: :kind :target :depth :size :overflow and :underflow are all needed" state))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setf (gethash ',state *stacks*)
           '(:kind ,kind :target ,target :depth ,depth :size ,size :overflow ,overflow :underflow ,underflow))
     ',state))

(defmacro push-token (kind target &environment env)
  (let* ((s (find-stack (isa-in-scope env `(push-token ,kind))))
         (aw (getf (env-control env `(push-token ,kind)) :addr-width))
         (d (gensym "D")))
    `(let ((,d ,(getf s :depth)))
       (if (>= ,d ,(getf s :size))
           (raise ,(getf s :overflow))
           (progn (setf (aref ,(getf s :kind) ,d) ,kind
                        (aref ,(getf s :target) ,d) (wrap ,aw ,target)
                        ,(getf s :depth) (+ ,d 1))
                  nil)))))

(defmacro pop-token (kind &environment env)
  (let* ((s (find-stack (isa-in-scope env `(pop-token ,kind))))
         (at (gensym "AT")) (found (gensym "FOUND")) (i (gensym "I")))
    `(let ((,at 0) (,found 0))
       (dotimes (,i ,(getf s :size))
         (when (and (< ,i ,(getf s :depth)) (= (aref ,(getf s :kind) ,i) ,kind))
           (setf ,at ,i ,found 1)))
       (if (= ,found 1)
           (progn (setf ,(getf s :depth) ,at)
                  (branch-to (aref ,(getf s :target) ,at)))
           (raise ,(getf s :underflow))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *state-fields* (make-hash-table :test 'eq) "an ISA -> its STATE-FIELDS")

  (defun state-fields (isa)
    "((accessor slot . bits) ...): the integer fields of ISA's state struct that no DEFREGS file and no
     DEFCONTROL place (PC, NPC) names, each a slot (in :isel) of its type's bits"
    (multiple-value-bind (hit there) (gethash isa *state-fields*)
      (if there
          hit
          (setf (gethash isa *state-fields*)
                (let* ((info (find-isa isa)) (st (and info (isa-state info)))
                       (ctrl (find-control isa nil))
                       (pkg (or (find-package :isel) *package*))
                       (taken (append (mapcar #'rf-slot (find-regs isa nil))
                                      (and ctrl (loop for k in '(:pc :npc)
                                                      for f = (getf ctrl k)
                                                      when (consp f) collect (car f))))))
                  (and st
                       (loop for (name type) in (struct-slot-specs st)
                             for bits = (int-type-bits type)
                             for acc = (find-symbol (concatenate 'string (symbol-name st) "-" (symbol-name name))
                                                    (symbol-package st))
                             when (and bits acc (not (member acc taken)))
                               collect (list* acc (intern (symbol-name name) pkg) bits))))))))

  (defun guest-pc-width (isa)
    "width in bits of ISA's guest PC from DEFCONTROL (:addr-width), or nil when undeclared"
    (let ((ctrl (find-control isa nil)))
      (and ctrl (getf ctrl :pc) (integerp (getf ctrl :addr-width)) (getf ctrl :addr-width))))

  (defun guest-static-field-widths (insn &key (include-pc t))
    "((field . width) ...) for INSN's fields, prepending (pc . addr-width) when INCLUDE-PC
     is true and INSN's ISA declares DEFCONTROL :pc and :addr-width"
    (let ((fields (mapcar (lambda (f) (cons (first f) (third f))) (insn-fields insn)))
          (pw (and include-pc (guest-pc-width (insn-isa insn))))
          (pc (intern "PC" (or (find-package :isel) *package*))))
      (if (and pw (not (assoc pc fields :test #'same-name-p)))
          (cons (cons pc pw) fields)
          fields))))

;; ---- load-delay control helpers ---------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun load-delay-spec (isa)
    "when ISA declares an active :load-delay (DEFCONTROL), that plist, else nil"
    (let* ((ctrl (find-control isa nil))
           (ld (and ctrl (getf ctrl :load-delay))))
      (when (and ld (let ((*isa-context* isa))
                      (static-value (getf ld :when t) nil)))
        ld)))

  (defun load-delay-places (isa)
    "state accessor symbols named in ISA's active :load-delay plist"
    (let ((ld (load-delay-spec isa)))
      (when ld
        (loop for k in '(:reg :value :copy-reg :copy)
              for place = (getf ld k)
              when (and (consp place) (symbolp (car place)))
                collect (car place)))))

  (defun load-delay-fold-writes (isa w)
    "fold ISA's active :load-delay (:reg + :value) writes in W into (:gpr-delayed dest);
     returns (values new-writes extra-guard)"
    (let ((ld (load-delay-spec isa)))
      (if (null ld)
          (values w nil)
          (let* ((reg (getf ld :reg))
                 (val (getf ld :value))
                 (rp (list :place reg))
                 (vp (list :place val))
                 (rw (assoc rp w :test #'equal))
                 (vw (assoc vp w :test #'equal)))
            (if (not (and rw vw))
                (values w nil)
                (let ((rv (cdr rw)) (vv (cdr vw))
                      (dest nil) (expr nil) (guard nil) (drop nil))
                  (cond ((and (equal rv reg) (equal vv val))
                         (setq drop t))
                        ((and (consp rv) (eq (car rv) 'if) (= (length rv) 4)
                              (consp vv) (eq (car vv) 'if) (= (length vv) 4)
                              (equal (second rv) (second vv))
                              (consp (second rv)) (member (car (second rv)) '(= /=)) (= (length (second rv)) 3)
                              (or (eql (second (second rv)) 0) (eql (third (second rv)) 0)))
                         (let* ((test (second rv))
                                (g (if (eql (second test) 0) (third test) (second test))))
                           (cond ((and (eq (car test) '=) (equal (third rv) reg) (equal (third vv) val)
                                       (equal (fourth rv) g) (not (tree-mentions-p (fourth vv) (list reg val))))
                                  (setq dest (fourth rv) expr (fourth vv) guard `(/= ,g 0)))
                                 ((and (eq (car test) '/=) (equal (fourth rv) reg) (equal (fourth vv) val)
                                       (equal (third rv) g) (not (tree-mentions-p (third vv) (list reg val))))
                                  (setq dest (third rv) expr (third vv) guard `(/= ,g 0))))))
                        ((and (not (tree-mentions-p rv (list reg val)))
                              (not (tree-mentions-p vv (list reg val))))
                         (setq dest rv expr vv)))
                  (cond (drop
                         (values (remove-if (lambda (p) (or (eq p rw) (eq p vw))) w) nil))
                        (dest
                         (let ((placed nil) (out nil))
                           (dolist (p w (values (nreverse out) guard))
                             (cond ((or (eq p rw) (eq p vw))
                                    (unless placed
                                      (push (cons (list :gpr-delayed dest) expr) out)
                                      (setq placed t)))
                                   (t (push p out))))))
                        (t (values w nil)))))))))

  (defun load-delay-copy-slots (isa)
    "((slot . bits) ...) for ISA's active :load-delay :copy-reg and :copy state fields"
    (let ((ld (load-delay-spec isa)))
      (when ld
        (loop for k in '(:copy-reg :copy)
              for place = (getf ld k)
              for sf = (and (consp place) (find (car place) (state-fields isa) :key #'first))
              when sf collect (cons (second sf) (cddr sf))))))

  (defun guest-default-npc (isa)
    "the default next-PC expression (wrap addr-width (+ pc-place insn-bytes)), or nil"
    (let ((ctrl (find-control isa nil)))
      (when (and ctrl (getf ctrl :pc) (getf ctrl :npc))
        `(wrap ,(getf ctrl :addr-width) (+ ,(getf ctrl :pc) ,(getf ctrl :insn-bytes))))))

  (defun state-width (isa name)
    "the width of ISA's register NAME (any package): its DEFREGS file's, for
     ISA's model, or DEFCONTROL's address width for PC and NPC"
    (let ((f (regs-file isa name nil)) (c (find-control isa nil))
          (sf (find (symbol-name name) (state-fields isa) :key (lambda (x) (symbol-name (second x))) :test #'string=)))
      (cond (f (let ((*isa-context* isa)) (static-value (rf-width f) nil)))
            ((and c (member (symbol-name name) '("PC" "NPC") :test #'string=)) (getf c :addr-width))
            (sf (cddr sf))
            (t (error "~S declares no register ~S: no DEFREGS file, not PC or NPC of its DEFCONTROL, and no ~
                       integer field of its state"
                      isa name))))))
