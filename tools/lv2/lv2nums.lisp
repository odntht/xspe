;;;; lv2nums.lisp - LV2's syscall numbers and the PRX functions' NIDs as a C header, from the PS3's own description
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The build of a kit for LV2 (cmake/lv2plat.cmake) runs it by tools/isagen/buildgen.cmake, with the files of
;;;; LV2_NUMS_IN there: isagen's file reader, SHA-1, this file, src/sys/ps3/lv2/nid.lisp and
;;;; src/sys/ps3/gen/funcs.lisp, whose two forms this file defines. The setting kernel names the files of
;;;; src/sys/ps3/lv2, apart by commas. The header goes to standard output (<build>/gen/lv2nums.h):
;;;;   LV2_NR_sys_tty_write    a syscall's number (r11 at the sc)
;;;;   LV2_NID_cellPadInit     a PRX function's NID, the word an import table names it by (nid.lisp, compute-nid)
;;;; so the resolute that calls LV2 (tools/ctil/resolute/lv2) and the description that answers it (src/sys/ps3/lv2)
;;;; have one table. The description's names (its lines "(deflv2 NUMBER "NAME"") come first; funcs.lisp has the
;;;; calls the description does not answer. A name that funcs.lisp gives to two numbers has no line, only a comment
;;;; that says so: a use of it does not compile.

(defpackage :sys.ps3.lv2
  (:use :cl)
  (:import-from :isagen #:need-setting #:file-lines #:split #:prefixp)
  (:import-from :lib #:sha1-bytes #:string-octets))

(in-package :sys.ps3.lv2)

(defvar *nr* (make-hash-table :test #'equal) "a syscall's name -> its number")
(defvar *nid-seen* (make-hash-table :test #'equal) "the PRX functions that have their line")

(defun emit-nr (name number)
  (setf (gethash name *nr*) number)
  (format t "#define LV2_NR_~A ~D~%" name number))

(defun kernel-line (line)
  "the syscall that LINE of the description defines -> its number and name, or NIL"
  (when (prefixp "(deflv2 " line)
    (let ((q (split line "\"")))
      ;; (deflv2 403 "sys_tty_write" (...: before the first quote the number, before the second the name
      (list (parse-integer (string-trim " " (subseq (first q) 8))) (second q)))))

(format t "/* lv2nums.h - LV2's syscall numbers and PRX NIDs, made by tools/lv2/lv2nums.lisp: do not edit. */~%")
(dolist (path (split (need-setting "kernel") ","))
  (dolist (line (file-lines path))
    (let ((d (kernel-line line)))
      (when d
        (let ((old (gethash (second d) *nr*)))
          (when (and old (/= old (first d)))
            (error "~A: LV2 syscall ~A has the numbers ~D and ~D" path (second d) old (first d))))
        (emit-nr (second d) (first d))))))
(when (= (hash-table-count *nr*) 0)
  (error "no (deflv2 NUMBER \"NAME\" line in ~A" (need-setting "kernel")))

(defmacro defps3-module (module &rest names)
  "a line for each function of MODULE, once for a name that several modules export"
  (declare (ignore module))
  (dolist (n names)
    (unless (gethash n *nid-seen*)
      (setf (gethash n *nid-seen*) t)
      (format t "#define LV2_NID_~A 0x~8,'0Xu~%" n (compute-nid n))))
  nil)

(defmacro defps3-syscalls (&rest entries)
  "a line for each (NUMBER NAME) whose name the description has not and no other entry gives to another number"
  (dolist (e entries)
    (unless (gethash (second e) *nr*)
      (let ((all (remove-if-not (lambda (o) (string= (second o) (second e))) entries)))
        (if (= (length all) 1)
            (emit-nr (second e) (first e))
            (progn (setf (gethash (second e) *nr*) -1)
                   (format t "/* ~A: ~{~D~^, ~}, no one number */~%" (second e) (mapcar #'first all)))))))
  nil)
