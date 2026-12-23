;;;; system.lisp - what the system has that a menu's row may need, and why a row is out of reach without it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every menu has every row on every system, in one order (README.md). A row that needs what the system lacks is grey: it
;;;; can be reached and read, its second words say why, and a press on it changes nothing. So a row names what it needs
;;;; (rows.lisp, :NEEDS), and which systems have it stands here alone.
(in-package :gui.xmb)

(defmacro define-texts (&rest texts)
  "all TEXTS in one array of bytes, and where each one is"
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
    `(progn (declaim (type (simple-array u8 (,(max 1 n))) *texts*) (type (simple-array u16 (,(length at))) *text-at*))
            (defparameter *texts* (make-array ,(max 1 n) :element-type 'u8 :initial-contents ',(or (reverse bytes) '(0))))
            (defparameter *text-at* (make-array ,(length at) :element-type 'u16 :initial-contents ',(reverse at))))))

(defmacro define-bytes (name &rest values)
  `(progn (declaim (type (simple-array u8 (,(max 1 (length values)))) ,name))
          (defparameter ,name (make-array ,(max 1 (length values)) :element-type 'u8
                                          :initial-contents ',(or values '(0))))))

(defparameter *system* 0)               ; which of the systems below this is
(declaim (type u32 *system*))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *systems* '("unix" "windows" "android" "lv2" "dos"))
  (defparameter *abilities* nil))

(defmacro define-abilities (&rest list)
  "each (NAME (SYSTEM...) WHY-NOT): NAME a constant; ABLE and WHY-NOT ask for it"
  (setq *abilities* list)
  `(progn
     ,@(loop for (name) in list for i from 0 collect `(defconstant ,name ,i))
     (defun able (what)
       "1 when this system has WHAT"
       (declare (type u32 what))
       (cond ,@(loop for (name systems) in list
                     collect `((= what ,name)
                               (if (logbitp *system* ,(loop for s in systems
                                                            sum (ash 1 (position s *systems* :test #'string=))))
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
  (can-make ()
    "This menu does not make emulators yet: the C menu does, and has the messages of it.")
  (can-fetch ()
    "This menu cannot fetch xspe's sources yet: on a computer the C menu does.")
  (can-ask ()
    "This menu has its own list of folders on every system, and no other one."))

(defmacro system-number (name) (or (position name *systems* :test #'string=) (error "~s is none of ~s" name *systems*)))
