;;;; optiongen.lisp - every machine's own options as one catalogue for the menu, out of the machines' descriptions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The build runs it by tools/isagen/buildgen.cmake with isagen's file reader (machines.cmake, xspe_gui_options). The setting
;;;; list names a file of lines:
;;;;   mode M SWITCH     a build in the mode M has SWITCH on, whatever the machine
;;;;   machine NAME      what follows is this machine's
;;;;   own M SWITCH      its builds in the mode M have SWITCH on
;;;;   file PATH         a Lisp file of it, its main.lisp first
;;;; The one source is the DEFINE-MACHINE-OPTIONS form in main.lisp (src/run/machine.lisp). It is read as data by the rules of
;;;; the C menu's reader (tools/gui/mopts.c), and nothing in it is evaluated: a form that is not as they say stops the build.
;;;; Where that reader takes one build's branch of a BUILD-CASE, this keeps the options of every branch, each with the modes
;;;; whose builds have it, or the switch that a build needs for it: so the menu can say why an option is not to be had.
;;;;
;;;; What it writes is DEFINE-OPTIONS (machine.lisp): a list for each machine, and in it for each option
;;;;   (NAME WHAT KIND NEEDS MODES SWITCH MORE NUMBER...)
;;;; KIND file, folder, either, flag, memory, device or disks; NEEDS and MODES a bit for each mode (hle 0, mle 1, lle 2): those
;;;; that cannot do without it, or are the only ones to take it, and those whose build has it; SWITCH "" or the switch's name.
;;;; A :device is a row for each card, its name -device#CARD as the C menu keeps it, WHAT the card's words and MORE the option's
;;;; own ("" elsewhere). The NUMBERs are a memory's least and most MiB (0: no most), and with a board's table its SIMMs
;;;; a bank, their bits, its banks, and a line of the table for each size: the MiB, and each bank's depth in M words; the
;;;; disks' are how many there are and 1 where one can be written in place.
(defpackage :gui.optiongen (:use :cl) (:import-from :isagen #:need-setting #:file-string #:file-lines #:split #:die))
(in-package :gui.optiongen)

;;; ---- forms as data: (:str TEXT), (:key NAME), (:sym NAME), (:num N), (:list FORM...), (:quote PREFIX FORM) ----------

(defvar *text* "") (defvar *at* 0) (defvar *file* "")
(defun peek () (if (< *at* (length *text*)) (char *text* *at*) nil))
(defun bad (why) (die "~A: ~A, near ~S" *file* why (subseq *text* (max 0 (- *at* 40)) (min (length *text*) (+ *at* 20)))))
(defun blank-p (c) (or (char= c #\Space) (char= c #\Newline) (char= c #\Tab) (char= c #\Return)))

(defun skip ()
  (loop
    (let ((c (peek)))
      (cond ((null c) (return))
            ((blank-p c) (incf *at*))
            ((char= c #\;) (loop while (and (peek) (char/= (peek) #\Newline)) do (incf *at*)))
            (t (return))))))

(defun read-text ()
  (incf *at*)
  (let ((out nil))
    (loop
      (let ((c (peek)))
        (cond ((null c) (bad "a text with no end"))
              ((char= c #\") (incf *at*) (return))
              (t (when (char= c #\\) (incf *at*) (setq c (peek)))
                 (push c out) (incf *at*)))))
    (list :str (coerce (nreverse out) 'string))))

(defun number-in (s)
  "the whole number that S is, or nil"
  (cond ((and (> (length s) 2) (string-equal (subseq s 0 2) "#x"))
         (and (every (lambda (c) (digit-char-p c 16)) (subseq s 2)) (parse-integer s :start 2 :radix 16)))
        ((and (> (length s) 0) (every #'digit-char-p s)) (parse-integer s))
        (t nil)))

(defun read-form ()
  (skip)
  (let ((c (peek)))
    (cond
      ((null c) nil)
      ((char= c #\")(read-text))
      ((char= c #\()
       (incf *at*)
       (let ((out nil))
         (loop
           (skip)
           (cond ((null (peek)) (bad "a list with no end"))
                 ((char= (peek) #\)) (incf *at*) (return))
                 (t (push (read-form) out))))
         (cons :list (nreverse out))))
      ((char= c #\)) (bad "one ) too many"))
      ((or (char= c #\') (char= c #\`)) (incf *at*) (list :quote (string c) (read-form)))
      ((char= c #\,)
       (incf *at*)
       (let ((splice (and (peek) (char= (peek) #\@)))) (when splice (incf *at*)) (list :quote (if splice ",@" ",") (read-form))))
      ((and (char= c #\#) (< (+ *at* 1) (length *text*)) (find (char *text* (+ *at* 1)) "'+-."))
       (incf *at* 2) (list :quote (subseq *text* (- *at* 2) *at*) (read-form)))
      ((and (char= c #\#) (< (+ *at* 1) (length *text*)) (char= (char *text* (+ *at* 1)) #\\))
       (incf *at* 3)
       (loop while (and (peek) (not (blank-p (peek))) (not (find (peek) "()\";"))) do (incf *at*))
       (list :sym "#\\"))
      (t (let ((from *at*))
           (loop while (and (peek) (not (blank-p (peek))) (not (find (peek) "()\";'`,"))) do (incf *at*))
           (when (= from *at*) (bad "a letter that begins nothing"))
           (let ((s (string-downcase (subseq *text* from *at*))))
             (cond ((char= (char s 0) #\:) (list :key (subseq s 1)))
                   ((number-in s) (list :num (number-in s)))
                   (t (list :sym s)))))))))

(defun top-forms (path)
  "the texts of the forms of the file at PATH: each begins at the first column"
  (let ((out nil) (now nil))
    (dolist (l (file-lines path))
      (when (and (> (length l) 0) (char= (char l 0) #\())
        (when now (push (nreverse now) out))
        (setq now nil))
      (push l now))
    (when now (push (nreverse now) out))
    (nreverse out)))

(defun join (lines)
  (let ((out nil)) (dolist (l lines) (push l out) (push (string #\Newline) out)) (apply #'concatenate 'string (nreverse out))))
(defun form-of (lines path) (setq *text* (join lines) *at* 0 *file* path) (read-form))

(defun list-p (f) (eq (first f) :list))
(defun items (f) (rest f))
(defun text (f) (and f (eq (first f) :str) (second f)))
(defun num (f) (if (and f (eq (first f) :num)) (second f) 0))
(defun key-p (f name) (and f (eq (first f) :key) (string= (second f) name)))
(defun base-name (s) "a symbol's name with no package" (let ((p (position #\: s :from-end t))) (if p (subseq s (+ p 1)) s)))
(defun head-p (f name)
  (and (list-p f) (items f) (eq (first (first (items f))) :sym) (string= (base-name (second (first (items f)))) name)))

;;; ---- the options -----------------------------------------------------------------------------------

(defvar *machine* "") (defvar *files* nil) (defvar *rows* nil "the options, last first") (defvar *macros* nil)
(defvar *asks* nil "what the branches around a form ask of a build: (ONE-OF NAME...) and (NONE-OF NAME...)")

(defun constant-list (f)
  "F's items when it is a list, or those of the quoted list that the constant F names in one of the machine's files"
  (if (list-p f)
      (items f)
      (let ((name (base-name (second f))))
        (dolist (path *files* (die "~A: ~A is no list and no constant of the machine" *file* name))
          (when (search name (string-downcase (file-string path)))
            (dolist (lines (top-forms path))
              (let ((all (string-downcase (join lines))))
                (when (and (search name all) (or (search "(defparameter " all) (search "(defconstant " all) (search "(defvar " all)))
                  (let ((found (constant-in (form-of lines path) name)))
                    (when found (return-from constant-list (items found))))))))))))

(defun constant-in (f name)
  (cond ((not (list-p f)) nil)
        ((head-p f "eval-when") (some (lambda (x) (constant-in x name)) (nthcdr 2 (items f))))
        ((and (or (head-p f "defparameter") (head-p f "defconstant") (head-p f "defvar"))
              (eq (first (second (items f))) :sym) (string= (base-name (second (second (items f)))) name))
         (let ((v (third (items f)))) (and v (eq (first v) :quote) (string= (second v) "'") (list-p (third v)) (third v))))
        (t nil)))

(defun value-of (keys name) (loop for (k v) on keys by #'cddr when (key-p k name) return v))

(defun add-option (o)
  "the option O of a define-machine-options; the kinds that no menu shows are left out"
  (unless (and (list-p o) (items o) (eq (first (first (items o))) :key))
    (die "~A: an option that is not a (:kind ...) list" *file*))
  (let* ((it (items o)) (k (second (first it))) (name (text (second it))) (kind :other) (meta "") (what nil) (keys nil)
         (shape nil))
    (cond
      ((member k '("env" "group" "refuse" "acpi" "path-range") :test #'string=) (return-from add-option nil))
      ((or (string= k "path") (string= k "shorthand"))
       (setq kind :path meta (or (text (fourth it)) "") what (text (fifth it)) keys (nthcdr 5 it))
       (let ((through (value-of keys "through")) (mib (value-of keys "mib")) (banks (value-of keys "banks")))
         (cond (through (setq kind :other shape (list :disks (text through) (if (value-of keys "rw") 1 0))))
               (mib (setq kind :other
                          shape (list :memory (num (first (items mib))) (num (second (items mib)))
                                      (if banks
                                          (let ((b (items banks)))
                                            (list (num (value-of b "simms")) (num (value-of b "bits"))
                                                  (mapcar (lambda (r) (mapcar #'num (items r)))
                                                          (constant-list (value-of b "table")))))
                                          nil)))))))
      ((string= k "device")
       (setq meta (or (text (third it)) "") what (text (fourth it))
             shape (cons :device (loop for d in (and (fifth it) (items (fifth it)))
                                       when (and (list-p d) (text (first (items d))))
                                         collect (list (text (first (items d))) (or (text (third (items d))) ""))))))
      ((string= k "flag") (setq kind :flag what (text (fourth it))))
      ((string= k "setting")
       (setq meta (or (text (fourth it)) "") what (text (fifth it)) keys (nthcdr 5 it))
       (when (or (search "FILE" meta) (search "DIR" meta)) (setq kind :path)))
      ((member k '("number" "word" "paths") :test #'string=)
       (setq meta (or (text (fourth it)) "") what (text (fifth it))))
      ((string= k "video-aspect") (setq name "--video-aspect" what (text (third it))))
      (t (return-from add-option nil)))
    (unless name (die "~A: an option (:~A ...) with no name" *file* k))
    (let ((needs (value-of keys "needs")))
      (push (list *machine* name kind meta (or what "")
                  (loop for m in (and needs (items needs)) when (or (key-p m "mle") (key-p m "lle")) collect (second m))
                  (reverse *asks*) shape)
            *rows*)))
  nil)

(defun asked (key)
  "the switches that a BUILD-CASE's clause KEY names, T for the one that is always taken"
  (cond ((eq (first key) :key) (list (second key)))
        ((list-p key) (loop for k in (items key) when (eq (first k) :key) collect (second k)))
        ((and (eq (first key) :sym) (string= (second key) "t")) t)
        (t nil)))

(defun walk (f rest-name args)
  (cond
    ((and (eq (first f) :quote) (string= (second f) "`")) (walk (third f) rest-name args))
    ((or (not (list-p f)) (null (items f))) nil)
    ((head-p f "define-machine-options")
     (dolist (o (nthcdr 2 (items f)))
       (cond ((and (eq (first o) :quote) (string= (second o) ",@") rest-name (equal (third o) (list :sym rest-name)))
              (mapc #'add-option args))
             ((eq (first o) :quote) (die "~A: an option made by a form that is not the macro's &rest" *file*))
             (t (add-option o)))))
    ((head-p f "progn") (dolist (x (rest (items f))) (walk x rest-name args)))
    ((head-p f "build-case")
     (let ((before nil))
       (dolist (c (rest (items f)))
         (let* ((names (asked (first (items c)))) (*asks* *asks*))
           (when before (push (cons :none before) *asks*))
           (unless (eq names t) (push (cons :one names) *asks*))
           (dolist (x (rest (items c))) (walk x rest-name args))
           (when (eq names t) (return))
           (setq before (append before names))))))
    ((head-p f "defmacro")
     (let* ((it (items f)) (ll (third it)) (name (second (second it))))
       (when (list-p ll)
         (let ((l (items ll)))
           (cond ((null l) (push (list name nil (car (last it))) *macros*))
                 ((and (= (length l) 2) (equal (first l) '(:sym "&rest")))
                  (push (list name (second (second l)) (car (last it))) *macros*)))))))
    ((eq (first (first (items f))) :sym)
     (let ((m (find (second (first (items f))) *macros* :key #'first :test #'string=)))
       (when m (walk (third m) (or (second m) "") (rest (items f))))))
    (t nil)))

(defun read-machine (name files)
  (setq *machine* name *files* files *macros* nil)
  (let ((names (list "define-machine-options")))
    (dolist (lines (top-forms (first files)))
      ;; (the forms that have the options in them, and those that call a macro which has)
      (let ((all (string-downcase (join lines))))
        (when (some (lambda (n) (search n all)) names)
          (let ((f (form-of lines (first files))))
            (when (head-p f "defmacro") (push (concatenate 'string "(" (second (second (items f)))) names))
            (walk f nil nil)))))))

;;; ---- the catalogue --------------------------------------------------------------------------------

(defvar *modes* '("hle" "mle" "lle"))
(defvar *switches* nil "(MODE SWITCH) for every machine") (defvar *own* nil "the same, of this machine")

(defun on-p (switch mode)
  (or (find-if (lambda (s) (and (string= (first s) mode) (string= (second s) switch))) *switches*)
      (find-if (lambda (s) (and (string= (first s) mode) (string= (second s) switch))) *own*)))

(defun branch-in (asks mode)
  "whether a build in MODE takes the branches ASKS: T, NIL, or the switch that it would need besides"
  (let ((needs nil))
    (dolist (a asks (or needs t))
      (let ((on (some (lambda (s) (on-p s mode)) (rest a))))
        (if (eq (first a) :none)
            (when on (return nil))
            (unless on
              ;; (a mode's own switch cannot be had in another mode)
              (let ((s (find-if-not (lambda (s) (some (lambda (m) (on-p s m)) *modes*)) (rest a))))
                (if s (setq needs s) (return nil)))))))))

(defun bits (modes) (loop for m in *modes* for b in '(1 2 4) when (member m modes :test #'string=) sum b))

(defun rows-of (r)
  "the option R as the menu's rows, but for its modes: (NAME WHAT KIND NEEDS MORE NUMBER...), none for a kind that no menu shows"
  (destructuring-bind (name kind meta what needs asks shape) r
    (declare (ignore asks))
    (let ((n (bits needs)))
      (cond ((eq kind :flag) (list (list name what 'flag n "")))
            ((eq kind :path)
             (list (list name what (if (search "DIR" meta) (if (search "FILE" meta) 'either 'folder) 'file) n "")))
            ((null shape) nil)
            ((eq (first shape) :disks)
             (let* ((to (second shape)) (from (char-code (char name (- (length name) 1)))))
               (list (list name what 'disks n "" (max 1 (min 26 (+ 1 (- (char-code (char to (- (length to) 1))) from))))
                           (third shape)))))
            ((eq (first shape) :memory)
             (destructuring-bind (low high banks) (rest shape)
               (list (append (list name what 'memory n "" low high)
                             (when banks
                               (destructuring-bind (simms bits table) banks
                                 (let ((k (- (length (first table)) 1)))
                                   (unless (every (lambda (r) (= (length r) (+ k 1))) table)
                                     (die "~A: a line of the board's table with other banks than the first" *machine*))
                                   (append (list simms bits k) (apply #'append table)))))))))
            (t (loop for (card words) in (rest shape)
                     collect (list (concatenate 'string name "#" card)
                                   (if (string= words "") card words) 'device n what)))))))

(defun menu-rows ()
  "*ROWS* as the menu has them, each name once"
  (let ((out nil))
    (dolist (r *rows* (nreverse out))
      (dolist (o (rows-of (rest r)))
        (let ((old (find (first o) out :key #'first :test #'string=)) (modes nil) (switch ""))
          (dolist (m *modes*)
            (let ((in (branch-in (seventh r) m)))
              (cond ((eq in t) (push m modes)) (in (setq switch in)))))
          (if old
              (setf (fifth old) (logior (fifth old) (bits modes)))
              (push (append (subseq o 0 4) (list (bits modes) switch) (nthcdr 4 o)) out)))))))

(defun main ()
  (let ((machines nil) (now nil))
    (dolist (l (file-lines (need-setting "list")))
      (let* ((p (split l " ")) (what (first p)))
        (cond ((string= what "mode") (push (rest p) *switches*))
              ((string= what "machine") (setq now (list (second p) nil nil)) (push now machines))
              ((string= what "own") (push (rest p) (second now)))
              ((string= what "file") (setf (third now) (append (third now) (list (subseq l 5)))))
              (t (die "~A: a line ~S" (need-setting "list") l)))))
    (format t ";;;; made by tools/gui/src/optiongen.lisp from the machines' descriptions~%(in-package :gui.xmb)~%(define-options")
    (dolist (m (nreverse machines))
      (setq *rows* nil *own* (second m))
      (when (third m) (read-machine (first m) (third m)))
      (setq *rows* (nreverse *rows*))
      (format t "~% (~S" (first m))
      (dolist (r (menu-rows))
        ;; (one with no switch where a mode has it anyway)
        (format t "~%  (~S ~S ~(~A~) ~D ~D ~S ~S~{ ~D~})" (first r) (second r) (third r) (fourth r) (fifth r)
                (if (= 0 (fifth r)) (sixth r) "") (seventh r) (nthcdr 7 r)))
      (format t ")"))
    (format t ")~%")))
(main)
