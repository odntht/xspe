;;;; grvpixel.lisp - a pixel's instructions as grv nodes: each body cut at its memory reads, its values proved plans, its reads the host's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's pixel is a program of instructions (src/isa/psxgpu/pixel.lisp is the example): a word is a stage's number
;;;; and a register of the machine, the state a DEFREGS, a memory a file of it by its name. From the same bodies that
;;;; DEFINE-EXECUTOR runs, this makes the graph:
;;;;
;;;;   (define-pixel-nodes NAME ISA :read READ)   the function (NAME word nodes): what the instruction WORD writes, each
;;;;                                              register's node in NODES in the place of its old one
;;;;   (pixel-register NAME file [number])        a register's place in NODES
;;;;   *PIXEL-STORE-N*                            how many stores the program made since (PIXEL-BEGIN), in their order, and of
;;;;                                              each *PIXEL-STORE-PLACE*, -VALUE* and -WHEN*, a node (WHEN 0 or 1), and
;;;;                                              *PIXEL-STORE-STORAGE*, the number of its memory
;;;;   (pixel-storage NAME file)                  that number for a memory, by any of its names
;;;;
;;;;   (NAME-kind word)                           which instruction WORD is, a number, or -1
;;;;
;;;; *PIXEL-WHY* is 0 after a program, or why it is no graph.
;;;;
;;;; A word's fields are constants of the graph, so that each word is a program of its own. Where many words of one
;;;; instruction come by (a primitive's colour, its texture's page), the host gives the word as nodes instead, 32 bits each
;;;; from the lowest: *PIXEL-WORD-N* how many, *PIXEL-WORD-NODES* what they are. Then the fields are read from those, WORD
;;;; only chooses the instruction, and programs of the same NAME-KINDs are one graph.
;;;;
;;;; READ is the host's: (READ memory place) is the form of the node of the word of MEMORY at the node PLACE, MEMORY the
;;;; name that the body uses. A buffer, a texture, a constant bank or the target itself: the same body serves each.
;;;; PIXEL-BUFFER-WORD is the reading of a buffer.
;;;;
;;;; A kit has no search in it: the function is written out for it once a build (cmake/pixelnodes.lisp), its reads calls of
;;;; PIXEL-WORD, which the host defines again.
;;;;
;;;; Which instruction a word is, DECODE-TREE says, as for the executor: of two that take it, the more exact one. All of a
;;;; body is known when this is expanded: BODY-CUT's steps, each value's plan by BODY-PLAN on the ranges of
;;;; its operands, a register's and a memory's from its width (DEFREGS), a step's from the step itself. So a register says
;;;; its width as the machine has it: 5 bits for a channel of 5 bits, whatever holds it. A write that can be wider than
;;;; that stops the build, as does a place that can leave its memory, and a body that is refused.
;;;;
;;;; A store is not made here, since a host writes its target in its own way. But a later instruction of the same pixel
;;;; that reads that storage, by whatever name, must see it (the GS's depth and colour may be one word): the read is then
;;;; the value stored where the places are equal and the store is made.
;;;;
;;;; Another pixel's store is another matter, since a graphics chip runs them at once. A memory that is stored to is read by
;;;; the same name only at the store's own place; at any other it has another name, a view, and is what it was before the
;;;; program began (the PS1 draws into TARGET and reads its texels from VRAM). So all the places of a program under a name
;;;; that it stores by have to be one node, equal places being that; else the program is no graph (*PIXEL-WHY* 3).

(in-package :core)

(defconstant +pixel-stores+ 8 "the stores of one pixel's program at most")
(declaim (type (simple-array u32 (8)) *pixel-store-storage* *pixel-store-place* *pixel-store-value* *pixel-store-when*)
         (type (simple-array u32 (16)) *pixel-own-place* *pixel-own-use*) (type u32 *pixel-store-n* *pixel-why*))
(defvar *pixel-store-storage* (make-array 8 :element-type 'u32 :initial-element 0))
(defvar *pixel-store-place* (make-array 8 :element-type 'u32 :initial-element 0))
(defvar *pixel-store-value* (make-array 8 :element-type 'u32 :initial-element 0))
(defvar *pixel-store-when* (make-array 8 :element-type 'u32 :initial-element 0))
(defvar *pixel-own-place* (make-array 16 :element-type 'u32 :initial-element 0) "the place of each memory name that is stored by, its node + 1")
(defvar *pixel-own-use* (make-array 16 :element-type 'u32 :initial-element 0) "bit 0 the program stores by that name, bit 1 it has two places")
(defparameter *pixel-store-n* 0)
(defparameter *pixel-why* 0 "0, or why a program is no graph: 1 a word of no instruction, 2 too many stores, 3 a memory that it stores
 to has a second place under the same name, 4 no host reads its memories, 5 it reads
 a register that has no value, *PIXEL-UNSET*")
(defconstant +pixel-unset+ #xFFFFFFFF "what NODES has for a register without a value, where the caller wants that seen")
(declaim (type u32 *pixel-unset*))
(defparameter *pixel-unset* 0 "the number (PIXEL-REGISTER) of the register that was read without a value")

(defun pixel-given (node number)
  "NODE, the register NUMBER's; a register without a value is said by *PIXEL-WHY* 5"
  (declare (type u32 node number))
  (if (/= node +pixel-unset+)
      node
      (progn (when (= *pixel-why* 0) (setq *pixel-why* 5 *pixel-unset* number))
             (grv "const" :imm 0))))

(defun pixel-begin ()
  "a new pixel's program: no stores yet"
  (setq *pixel-store-n* 0 *pixel-why* 0)
  (dotimes (i 16) (setf (aref *pixel-own-place* i) 0 (aref *pixel-own-use* i) 0))
  nil)

(defun pixel-own (name place use)
  "the program stores to (USE 1) or reads (0) the memory NAME (a number), which some instruction stores to, at the node PLACE"
  (declare (type u32 name place use))
  (let ((p (aref *pixel-own-place* name)))
    (declare (type u32 p))
    (cond ((= p 0) (setf (aref *pixel-own-place* name) (+ place 1)))
          ((/= p (+ place 1)) (setf (aref *pixel-own-use* name) (logior (aref *pixel-own-use* name) 2))))
    (setf (aref *pixel-own-use* name) (logior (aref *pixel-own-use* name) use))
    ;; a program that stores to none of it may read wherever it likes
    (when (and (= (aref *pixel-own-use* name) 3) (= *pixel-why* 0)) (setq *pixel-why* 3)))
  nil)

(defun pixel-store (storage place value when)
  (declare (type u32 storage place value when))
  (if (>= *pixel-store-n* +pixel-stores+)
      (setq *pixel-why* 2)
      (let ((i *pixel-store-n*))
        (declare (type u32 i))
        (setf (aref *pixel-store-storage* i) storage (aref *pixel-store-place* i) place
              (aref *pixel-store-value* i) value (aref *pixel-store-when* i) when)
        (setq *pixel-store-n* (+ i 1))))
  nil)

(defun pixel-seen (storage place word)
  "WORD, read from STORAGE at PLACE, or what this pixel stored there before"
  (declare (type u32 storage place word))
  (dotimes (i *pixel-store-n*)
    (when (= (aref *pixel-store-storage* i) storage)
      (setq word (grv "select" (grv "band" (grv "eq" place (aref *pixel-store-place* i))
                                    (grv "ne" (aref *pixel-store-when* i) (grv "const" :imm 0)))
                      (aref *pixel-store-value* i) word))))
  word)

(declaim (notinline pixel-word))
(defun pixel-word (memory width place)
  "the node of the word of WIDTH bits at the node PLACE of the memory number MEMORY (its place among the storages of
   *PIXEL-PROGRAMS*): the host's, defined again by the presenter that has the memories"
  (declare (type u32 memory width place) (ignore memory width place))
  (host-write-string "pixel-word: no host of a pixel's memories is loaded") (host-newline)
  (setq *pixel-why* 4)
  0)

(defun pixel-const (x) (declare (type u32 x)) (grv-node (grv-kind "const") +grv-u32+ x 0 0 0 0))

(declaim (type (simple-array u32 (4)) *pixel-word-nodes*) (type (integer 0 4) *pixel-word-n*))
(defvar *pixel-word-nodes* (make-array 4 :element-type 'u32 :initial-element 0) "the nodes of the instruction's word, the lowest 32 bits first")
(defparameter *pixel-word-n* 0 "how many of them there are, or 0: the word's fields are constants")

(defun pixel-field (value at width)
  "the node of a field of the instruction's word, WIDTH bits from bit AT on, whose value in the word itself is VALUE"
  (declare (type u32 value) (type (integer 0 127) at) (type (integer 1 32) width))
  (if (= *pixel-word-n* 0)
      (pixel-const value)
      (let* ((k (ash at -5)) (s (logand at 31)) (low (grv "shr" (aref *pixel-word-nodes* k) (pixel-const s)))
             (all (if (> (+ s width) 32) (grv "or" low (grv "shl" (aref *pixel-word-nodes* (+ k 1)) (pixel-const (- 32 s)))) low)))
        (declare (type u32 k s low all))
        (if (= width 32) all (grv "and" all (pixel-const (- (ash 1 width) 1)))))))

(defun pixel-buffer-word (binding width place)
  "the node of the word of WIDTH bits (8, 16, 32) number PLACE of the buffer BINDING: a load is a dword, the lowest first"
  (declare (type u32 binding width place))
  (let* ((k (case width (8 2) (16 1) (t 0)))                                 ; 2^K words a dword
         (state (grv-node (grv-kind "state0") +grv-state+ binding 0 0 0 0))
         (at (grv "shl" (grv "shr" place (pixel-const k)) (pixel-const 2)))
         (dword (grv-node (grv-kind "load") +grv-u32+ binding state at 0 2)))
    (declare (type u32 k state at dword))
    (if (= k 0)
        dword
        (grv "and" (grv "shr" dword (grv "shl" (grv "and" place (pixel-const (- (ash 1 k) 1))) (pixel-const (- 5 k))))
             (pixel-const (- (ash 1 width) 1))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-pixel-nodes pixel-register pixel-registers pixel-storage *pixel-store-storage* pixel-begin pixel-const pixel-word pixel-field *pixel-word-nodes* *pixel-word-n* pixel-given +pixel-unset+ *pixel-unset* pixel-buffer-word *pixel-store-n*
            *pixel-store-place* *pixel-store-value* *pixel-store-when* *pixel-why*))

  (defvar *pixel-programs* nil "((name isa ((file . number) ...) (storage ...)) ...): DEFINE-PIXEL-NODES's")

  (defun pixel-stored-names (cuts)
    "the memory names that the instructions of CUTS store by"
    (let ((names (remove-duplicates (loop for c in cuts append (loop for s in (second c) when (eq (car s) :store) collect (second s))))))
      (when (> (length names) 16) (error "~D memories are stored to, 16 are taken: ~S" (length names) names))
      names))

  (defun pixel-insn-form (cut isa registers storages read)
    "the form that puts in NODES what the instruction of CUT writes, its fields those of the word INSN; nil when it is
     refused (*BODY-CUT-WHY*)"
    (setq *body-cut-why* nil)
    (catch 'body-cut (pixel-insn-form-1 cut isa registers storages read)))

  (defvar *pixel-stored* nil "PIXEL-STORED-NAMES of the program being made")

  (defun pixel-insn-form-1 (cut isa registers storages read)
    "PIXEL-INSN-FORM's, thrown out of by BODY-CUT-REFUSE"
    (destructuring-bind (insn steps operands) cut
      (let* ((key (isa-state (find-isa isa)))
             (named (multiple-value-list (pixel-word-fields steps))) (steps (second named)) (fields (append (insn-fields insn) (first named)))
             (ranges (append (loop for ((file) . v) in operands collect (list v 0 (1- (ash 1 (pixel-width key file)))))
                             (loop for (f nil w) in fields collect (list f 0 (1- (ash 1 w))))))
             (binds (append (loop for (r . v) in operands collect (let ((n (position r registers :test #'equal))) (list v `(pixel-given (aref nodes ,n) ,n))))
                            (loop for (f at w) in fields collect (list f `(pixel-field (ldb (byte ,w ,at) insn) ,at ,w)))))
             (writes nil))
        (labels ((in-p (v x) (if (consp x) (some (lambda (y) (in-p v y)) x) (eq v x)))
                 (node (v) (if (integerp v) `(pixel-const ,(ldb (byte 32 0) v)) v))
                 (range (v) (if (integerp v) (list v v) (cdr (assoc v ranges))))
                 (add (v form lo hi) (setq binds (append binds (list (list v form)))) (push (list v lo hi) ranges)))
          (labels ((inside (memory place)
                   (destructuring-bind (lo hi) (range place)
                     (let ((n (rf-count (regs-file key memory))))
                       (unless (and (<= 0 lo) (< hi n))
                         (body-cut-refuse "a place that can leave its memory: from, to, the memory's words" lo hi memory n)))))
                 ;; what is read later has the range of its width: a write has to keep to it
                 (fits (file v)
                   (destructuring-bind (lo hi) (range v)
                     (unless (and (<= 0 lo) (< hi (ash 1 (pixel-width key file))))
                       (body-cut-refuse "a write wider than its register: from, to, the register's bits" lo hi file (pixel-width key file)))))
                 (storage (memory) (position (body-storage key memory) storages :test #'same-name-p))
                 (whole (x)
                   "the form X with the forms of the steps that it names"
                   (cond ((consp x) (cons (car x) (mapcar #'whole (cdr x))))
                         (t (let ((s (find-if (lambda (s) (and (eq (car s) :value) (eq (second s) x))) steps))) (if (and x s) (whole (third s)) x)))))
                 (value (v x)
                   "V is the form X, by its plan"
                   (let* ((used (remove-if-not (lambda (r) (in-p (first r) x)) ranges)) (plan (body-plan x used)))
                     (unless plan (body-cut-refuse "no plan for a value, and the form that has none" x *body-why*))
                     (multiple-value-bind (form inner) (funcall *body-nodes* plan (mapcar (lambda (r) (cons (first r) (first r))) used))
                       (multiple-value-bind (lo hi) (pixel-bounds x used)
                         (setq binds (append binds inner))
                         (add v form lo hi))))))
            (dolist (s steps)
              (ecase (car s)
                (:value (value (second s) (third s)))
                (:read (destructuring-bind (v memory place when) (cdr s)
                         (let ((name (position memory *pixel-stored* :test #'same-name-p)))
                           (when name (push `(pixel-own ,name ,(node place) 0) writes)))
                         ;; read only under a test, and outside of the memory else: at 0 where the test does not hold
                         (when (and when (destructuring-bind (lo hi) (range place) (not (and (<= 0 lo) (< hi (rf-count (regs-file key memory)))))))
                           (let ((at (intern (format nil "~A-HELD" v) :core)))
                             ;; both said by the registers, so that a test of one of them says it of the place
                             (value at `(if ,(whole when) ,(whole place) 0))
                             (setq place at)))
                         (inside memory place)
                         (add v `(pixel-seen ,(storage memory) ,(node place) (,read ,memory ,(node place))) 0 (1- (ash 1 (pixel-width key memory))))))
                (:write (fits (car (second s)) (third s)) (push s writes))
                (:store (destructuring-bind (memory place v when) (cdr s)
                          (inside memory place) (fits memory v)
                          (push `(pixel-own ,(position memory *pixel-stored* :test #'same-name-p) ,(node place) 1) writes)
                          (push `(pixel-store ,(storage memory) ,(node place) ,(node v) ,(node (or when 1))) writes)))))
            `(let* ,binds
               (declare (type u32 ,@(mapcar #'first binds)) (ignorable ,@(mapcar #'first binds)))
               ,@(loop for w in (reverse writes)
                       collect (if (eq (car w) :write) `(setf (aref nodes ,(position (second w) registers :test #'equal)) ,(node (third w))) w))
               nil)))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun pixel-reach-wrong (isa key cut)
    "nil when the reads of the instruction of CUT stay in the rectangles that DEFINE-PIXEL-REACH says, or what is wrong"
    (destructuring-bind (insn steps operands) cut
      (let* ((named (multiple-value-list (pixel-word-fields steps))) (steps (second named)) (fields (append (insn-fields insn) (first named)))
             (widths (append (loop for ((file) . v) in operands collect (cons v (pixel-width key file))) (loop for (f nil w) in fields collect (cons f w)))))
        (labels ((whole (x)
                   (cond ((consp x) (cons (car x) (mapcar #'whole (cdr x))))
                         (t (let ((s (find-if (lambda (s) (and (eq (car s) :value) (eq (second s) x))) steps))) (if (and x s) (whole (third s)) x))))))
          (dolist (s steps)
            (when (eq (car s) :read)
              (destructuring-bind (v memory place when) (cdr s)
                (declare (ignore v when))
                (let ((r (pixel-reach-of isa memory)))
                  (when r
                    (destructuring-bind (columns rows &rest insns) (cddr r)
                      (let ((own (or (assoc (insn-name insn) insns :test #'same-name-p)
                                     (return-from pixel-reach-wrong (format nil "~A reads ~A, and its reach is not declared" (insn-name insn) memory)))))
                        (destructuring-bind (x y w h) (rest own)
                          (let* ((at (whole place)) (k (1- (integer-length columns)))
                                 (inside `(b2i (and (< (logand (- (logand ,at ,(- columns 1)) ,x) ,(- columns 1)) ,w)
                                                    (< (logand (- (ash ,at ,(- k)) ,y) ,(- rows 1)) ,h)))))
                            (unless (eq (car (funcall *body-prover* inside 1 widths nil 32)) :proved)
                              (return-from pixel-reach-wrong
                                (format nil "~A can read ~A outside of the reach declared for it: ~A" (insn-name insn) memory (rest own)))))))))))))
        nil)))))

(defmacro define-pixel-nodes (name isa &key read)
  (let* ((cuts (pixel-cuts isa)) (key (isa-state (find-isa isa))) (*pixel-stored* (pixel-stored-names cuts))
         (registers (remove-duplicates (loop for (nil steps operands) in cuts
                                             append (mapcar #'car operands)
                                             append (loop for s in steps when (eq (car s) :write) collect (second s)))
                                       :test #'equal :from-end t))
         (storages (remove-duplicates (loop for (nil steps) in cuts
                                            append (loop for s in steps
                                                         when (eq (car s) :read) collect (body-storage key (third s))
                                                         when (eq (car s) :store) collect (body-storage key (second s))))))
         (both (find-if (lambda (r) (member (car r) storages)) registers)))
    (dolist (c cuts) (let ((wrong (pixel-reach-wrong isa key c))) (when wrong (error "~S: ~A" isa wrong))))
    ;; a memory read or written at a constant number is a register to BODY-CUT: a computed place would not see it
    (when both (error "~S: the file ~S is used both as registers (~S) and at computed places" isa (car both) both))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *pixel-programs* (cons '(,name ,isa ,registers ,storages) (remove ',name *pixel-programs* :key #'first))))
       (defun ,name (insn nodes)
         ,(format nil "what the instruction INSN of ~(~A~) writes, as nodes in NODES (PIXEL-REGISTER)" isa)
         (declare (type (unsigned-byte ,(isa-word-bits (find-isa isa))) insn) (type (simple-array u32 (,(length registers))) nodes))
         ,(decode-tree (isa-insn-list isa) 0
                       (lambda (i) (or (pixel-insn-form (find i cuts :key #'first) isa registers storages read)
                                       (error "~S's ~S has no nodes: ~S" isa (insn-name i) *body-cut-why*)))
                       '(setq *pixel-why* 1))
         nil)
       (defun ,(intern (format nil "~A-KIND" name) (symbol-package name)) (insn)
         ,(format nil "which instruction of ~(~A~) INSN is, a number, or -1" isa)
         (declare (type (unsigned-byte ,(isa-word-bits (find-isa isa))) insn))
         ,(decode-tree (isa-insn-list isa) 0 #'insn-index -1)))))

(defmacro pixel-registers (name) "how many registers NAME's NODES holds" (length (third (assoc name *pixel-programs*))))
(defmacro pixel-register (name file &optional number)
  (or (position (cons file number) (third (assoc name *pixel-programs*))
                :test (lambda (a b) (and (same-name-p (car a) (car b)) (eql (cdr a) (cdr b)))))
      (error "~S has no register ~S ~@[~S ~]that an instruction reads or writes" name file number)))
(defmacro pixel-storage (name file)
  (destructuring-bind (isa registers storages) (cdr (assoc name *pixel-programs*))
    (declare (ignore registers))
    (or (position (body-storage (isa-state (find-isa isa)) file) storages)
        (error "~S has no memory ~S that an instruction reads or writes" name file))))
