;;;; system.lisp - what the system has that a menu's row may need, and why a row is out of reach without it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every menu has every row on every system, in one order (README.md). A row that needs what the system lacks is grey: it
;;;; can be reached and read, its second words say why, and a press on it changes nothing. So a row names what it needs
;;;; (rows.lisp, :NEEDS), and which systems have it stands here alone.
(in-package :gui.xmb)

(defmacro define-numbers (&rest names) `(progn ,@(loop for n in names for i from 0 collect `(defconstant ,n ,i))))

(defmacro define-texts ((all where) &rest texts)
  "all TEXTS in ALL, one array of bytes, and in WHERE where each one is"
  (let ((bytes nil) (at nil) (n 0))
    (dolist (s texts)
      (push n at)
      (loop for c across s for code = (char-code c) do
        (dolist (b (cond ((< code #x80) (list code))
                         ((< code #x800) (list (logior #xC0 (ash code -6)) (logior #x80 (logand code 63))))
                         (t (list (logior #xE0 (ash code -12)) (logior #x80 (logand (ash code -6) 63))
                                  (logior #x80 (logand code 63))))))
          (push b bytes) (incf n))))
    (push n at)
    `(progn (declaim (type (simple-array u8 (,(max 1 n))) ,all) (type (simple-array u32 (,(length at))) ,where))
            (defparameter ,all (make-array ,(max 1 n) :element-type 'u8 :initial-contents ',(or (reverse bytes) '(0))))
            (defparameter ,where (make-array ,(length at) :element-type 'u32 :initial-contents ',(reverse at))))))

(defmacro define-array (type name &rest values)
  `(progn (declaim (type (simple-array ,type (,(max 1 (length values)))) ,name))
          (defparameter ,name (make-array ,(max 1 (length values)) :element-type ',type
                                          :initial-contents ',(or values '(0))))))

(defconstant option-file 0) (defconstant option-folder 1) (defconstant option-either 2) (defconstant option-flag 3)
(defconstant option-memory 4) (defconstant option-device 5) (defconstant option-disks 6)

(defmacro define-options (&rest machines)
  "the machines' own options as arrays, out of what optiongen.lisp wrote: those of the machine M are from (aref *option-from* M)
   to the next machine's; the K-th has four texts from 4 K, its kind, the modes that need it and that have it as bits, and
   its numbers from (aref *option-first* K)"
  (let ((texts nil) (from nil) (kinds nil) (needs nil) (modes nil) (numbers nil) (firsts nil) (k 0) (n 0))
    (dolist (m machines)
      (push n from)
      (dolist (o (rest m))
        (destructuring-bind (name what kind need in switch more &rest own) o
          (push k firsts)
          (dolist (x own) (push x numbers) (incf k))
          (push name texts) (push what texts) (push switch texts) (push more texts) (push need needs) (push in modes)
          (push (or (position kind '(file folder either flag memory device disks)) (error "~s: the kind ~s" name kind)) kinds)
          (incf n))))
    (push n from)
    (push k firsts)
    `(progn (defconstant option-total ,n)
            (define-texts (*option-texts* *option-at*) ,@(reverse texts))
            (define-array u16 *option-from* ,@(reverse from)) (define-array u8 *option-kind* ,@(reverse kinds))
            (define-array u32 *option-numbers* ,@(reverse numbers)) (define-array u16 *option-first* ,@(reverse firsts))
            (define-array u8 *option-needs* ,@(reverse needs)) (define-array u8 *option-modes* ,@(reverse modes)))))

(declaim (type u32 *builder-here* *builder-file*))
(defparameter *builder-file* 0)         ; 1: the builder is here, with the sources or without
(defparameter *builder-here* 0)         ; 1: xspe's sources and its builder are here (making.lisp)
(defparameter *system* 0)               ; which of the systems below this is
(declaim (type u32 *system*))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *systems* '("unix" "windows" "android" "lv2" "dos"))
  (defparameter *abilities* nil))

(defmacro define-abilities (&rest list)
  "each (NAME (SYSTEM...) WHY-NOT &optional TEST): NAME a constant; ABLE and WHY-NOT ask for it. With TEST, a system of the
   list has it only where that is true"
  (setq *abilities* list)
  `(progn
     ,@(loop for (name) in list for i from 0 collect `(defconstant ,name ,i))
     (defun able (what)
       "1 when this system has WHAT"
       (declare (type u32 what))
       (cond ,@(loop for (name systems nil test) in list
                     collect `((= what ,name)
                               (if (and (logbitp *system* ,(loop for s in systems
                                                                 sum (ash 1 (position s *systems* :test #'string=))))
                                        ,(or test t))
                                   1 0)))
             (t 0)))
     (defun why-not (what)
       "the sentence for a row without WHAT, as the line"
       (declare (type u32 what))
       (cond ,@(loop for (name nil why) in list collect `((= what ,name) (line-of ,why))))
       nil)))

(define-abilities
  (can-build ("unix" "windows")
    "Needs a compiler, which this system has not: its emulators come ready made.")
  (can-make ("unix" "windows")
    "Needs xspe's sources and its builder, xmbtools: src=FOLDER and builder=FILE in xspe.conf say where they are."
    (= 1 *builder-here*))
  (can-fetch ("unix" "windows")
    "Needs xspe's builder, xmbtools, beside the menu: builder=FILE in xspe.conf says where it is."
    (= 1 *builder-file*))
  (can-ask ()
    "This menu has its own list of folders on every system, and no other one."))

(defmacro system-number (name) (or (position name *systems* :test #'string=) (error "~s is none of ~s" name *systems*)))
