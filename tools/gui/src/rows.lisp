;;;; rows.lisp - the menu's lists as a table: what a row says, what a press on it does, and whether this system can do it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; There are two tables: the items of a category, and the rows of the open list. Each is made new when something
;;;; changed (lists.lisp), and the picture, the keys, a press and --dump all read it. ROW adds one:
;;;;   (row TABLE (ACT ARG) SIGN TITLE VALUE ABOUT :state S :mark K :needs ABILITY, or several: the first that lacks says why)
;;;; TITLE, VALUE and ABOUT are lists of parts as LINE-OF takes them (look.lisp).
(in-package :gui.xmb)

(defconstant max-rows 8704 "the browser's names and what stands around them")
(defconstant rows-room #x20000 "the bytes for a table's words")
(defconstant row-normal 0)
(defconstant row-info 1)                ; words alone
(defconstant row-grey 2)                ; this system cannot: ABOUT says why
;;; how a row stands out, as in the C menu
(defconstant mark-none 0)
(defconstant mark-on 1)                 ; it is switched on or the one in use: a check behind its name
(defconstant mark-good 2)               ; its value is good news
(defconstant mark-needed 3)             ; its value is missing

;;; the lists and the questions, and what a press on a row does (lists.lisp, machine.lisp)
(define-numbers panel-none panel-folders panel-browser panel-games panel-look panel-machine panel-log panel-branch)
(define-numbers dialog-none dialog-quit dialog-folder dialog-disk)
(define-numbers act-none act-game act-folders act-machine act-to-machines act-jobs act-limits act-compiler act-scale
  act-picker act-fetch act-branch act-look act-quit act-folder act-folder-add act-theme act-ground act-category
  act-use act-up act-enter act-messages act-clear act-all act-mode act-make act-play act-driver act-flag act-path
  act-path-folder act-path-clear act-take act-make-stop act-make-again act-progress act-memory act-card
  act-disk act-disk-add act-boot act-mine act-mine-save act-mine-remove act-run-stop
  act-branches-again act-branch-take)

;;; the settings with a few values each (lists.lisp)
(declaim (type (simple-array s32 (8)) *set*))
(define-numbers set-jobs set-limits set-compiler set-scale set-picker set-theme set-ground)
(defparameter *set* (make-array 8 :element-type 's32 :initial-element 0)) ; their values, 0: the usual one
(defmacro setting-of (ui key) `(progn (label-at ,ui 3 ,key) (config-get ,ui (slot-address ,ui 3))))

(defstruct (table (:conc-name tb-))
  (n 0 :type u32) (at 0 :type u32) (used 0 :type u32)
  (act (make-array 8704 :element-type 'u8 :initial-element 0) :type (simple-array u8 (8704)))
  (arg (make-array 8704 :element-type 'u32 :initial-element 0) :type (simple-array u32 (8704)))
  (sign (make-array 8704 :element-type 'u8 :initial-element 0) :type (simple-array u8 (8704)))
  (state (make-array 8704 :element-type 'u8 :initial-element 0) :type (simple-array u8 (8704)))
  (mark (make-array 8704 :element-type 'u8 :initial-element 0) :type (simple-array u8 (8704)))
  (title (make-array 8704 :element-type 'u32 :initial-element 0) :type (simple-array u32 (8704)))
  (value (make-array 8704 :element-type 'u32 :initial-element 0) :type (simple-array u32 (8704)))
  (about (make-array 8704 :element-type 'u32 :initial-element 0) :type (simple-array u32 (8704))))

(defparameter *items* (make-table))
(defparameter *rows* (make-table))
(declaim (type table *items* *rows*) (type u32 *list-title* *list-status* *list-mark*))
(defparameter *list-title* 0)           ; the open list's name and its second words, in *ROWS*
(defparameter *list-status* 0)
(defparameter *list-mark* 0)            ; how the second words stand out

(defun table-open (tb)
  (declare (type table tb))
  (when (= 0 (tb-at tb)) (setf (tb-at tb) (stage-alloc rows-room)))
  (setf (tb-n tb) 0 (tb-used tb) 1)
  (when (/= 0 (tb-at tb)) (mem-write 8 (tb-at tb) 0))
  nil)

(defun table-text (tb)
  "the line kept in TB, with a zero behind it -> its address; one with no room is empty"
  (declare (type table tb))
  (let ((n *line-n*) (at (+ (tb-at tb) (tb-used tb))))
    (declare (type u32 n at))
    (when (or (= n 0) (> (+ (tb-used tb) n 1) rows-room)) (return-from table-text (tb-at tb)))
    (guest-move at *line* n)
    (mem-write 8 (+ at n) 0)
    (setf (tb-used tb) (+ (tb-used tb) n 1))
    at))

(defun table-row (tb act arg sign state mark title value about)
  (declare (type table tb) (type u32 act arg sign state mark title value about))
  (let ((i (tb-n tb)))
    (declare (type u32 i))
    (when (>= i max-rows) (return-from table-row nil))
    (setf (aref (tb-act tb) i) act (aref (tb-arg tb) i) arg (aref (tb-sign tb) i) sign (aref (tb-state tb) i) state
          (aref (tb-mark tb) i) mark
          (aref (tb-title tb) i) title (aref (tb-value tb) i) value (aref (tb-about tb) i) about (tb-n tb) (+ i 1)))
  nil)

(defmacro line-parts (&rest parts)
  "LINE-OF, and a part may be a form that adds to the line"
  `(progn (setq *line-n* 0)
          ,@(loop for p in parts
                  collect (cond ((stringp p) `(line-more ,p))
                                ((eq (car p) :text) `(add-text ,(second p)))
                                ((eq (car p) :number) `(add-number ,(second p)))
                                ((eq (car p) :code) `(add-code ,(second p)))
                                (t p)))))

(defmacro row (tb (act &optional (arg 0)) sign title &optional value about &key (state 'row-normal) (mark 'mark-none) needs)
  (flet ((kept (parts) (if parts `(progn (line-parts ,@parts) (table-text ,tb)) `(tb-at ,tb))))
    (if needs
        `(let ((lacks (cond ,@(loop for n in (if (listp needs) needs (list needs))
                                    collect `((= 0 (able ,n)) ,n))
                            (t 99))))
           (declare (type u32 lacks))
           (table-row ,tb ,act ,arg ,sign (if (= lacks 99) ,state row-grey) ,mark ,(kept title) ,(kept value)
                      (if (= lacks 99) ,(kept about) (progn (why-not lacks) (table-text ,tb)))))
        `(table-row ,tb ,act ,arg ,sign ,state ,mark ,(kept title) ,(kept value) ,(kept about)))))

(defmacro add-kept (k &optional (all '*texts*) (where '*text-at*))
  "to the line: the K-th of the words in ALL, the catalogue's by themselves"
  (let ((n (gensym)) (i (gensym)))
    `(let ((,n ,k))
       (declare (type u32 ,n))
       (loop for ,i from (aref ,where ,n) below (aref ,where (+ ,n 1)) do
         (when (< (+ *line-n* 1) slot-size)
           (mem-write 8 (+ *line* *line-n*) (aref ,all ,i))
           (setq *line-n* (+ *line-n* 1)))))))

(defun add-word (k) (declare (type u32 k)) (add-kept k) nil)

;;; where each is among the words: machines.cmake
(defmacro group-text (g f) `(add-word (+ (* 2 ,g) ,f)))
(defmacro machine-text (m f) `(add-word (+ (* 2 group-count) (* 4 ,m) ,f)))
(defmacro mode-text (k f) `(add-word (+ (* 2 group-count) (* 4 machine-total) (* 3 ,k) ,f)))
(defmacro driver-text (d) `(add-word (+ (* 2 group-count) (* 4 machine-total) 9 ,d)))
(defmacro driver-name (d) `(add-word (+ (* 2 group-count) (* 4 machine-total) 9 driver-total ,d)))
(defun driver-is (d at)
  "1 when the text at AT is the name of the driver D"
  (declare (type u32 d at))
  (setq *line-n* 0)
  (driver-name d)
  (mem-write 8 (+ *line* *line-n*) 0)
  (same-text at *line*))

(defun row-text-is (tb i s n)
  "1 when the title of row I is the N bytes at S"
  (declare (type table tb) (type u32 i s n))
  (let ((at (aref (tb-title tb) i)))
    (declare (type u32 at))
    (if (/= n (cstr-len at slot-size))
        0
        (dotimes (k n 1) (when (/= (mem-read 8 (+ at k)) (mem-read 8 (+ s k))) (return 0))))))
