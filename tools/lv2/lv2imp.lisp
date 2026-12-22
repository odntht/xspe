;;;; lv2imp.lisp - the import table of the firmware modules' functions that the lv2 resolute calls, as assembly
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The build of a kit for LV2 runs it by tools/isagen/buildgen.cmake, with isagen's file reader, this file and
;;;; src/sys/ps3/gen/funcs.lisp, whose two forms this file defines. The setting callers names the C files, apart by
;;;; commas. What they call is what they declare, a line for each function:
;;;;   LV2_PRX(int32_t, cellPadInit, uint32_t max_connect);     (tools/ctil/resolute/lv2/lv2prx.h)
;;;; so there is no second list. The function's library comes from the PS3's own description, its NID from lv2nums.h
;;;; (lv2nums.lisp). A name that no library has, that two have, or that takes more than eight arguments stops the
;;;; build.
;;;;
;;;; The assembly goes to standard output (<build>/gen/lv2imp.S), in the sections lv2.ld collects. For each library
;;;; an entry of .lib.stub (the layout: prx-lib in src/sys/ps3/lv2/prx.lisp), its functions' NIDs, and a word for
;;;; each that the loader fills with the address of the function's descriptor (code and TOC, 32 bits each). For
;;;; each function a stub of its name, an ELFv2 function: it leaves the module's ELFv1 code a frame with 48 bytes of
;;;; links and the save area of eight arguments, gives it its own TOC, and takes the kit's back after the call.

(defpackage :sys.ps3.lv2
  (:use :cl)
  (:import-from :isagen #:need-setting #:file-lines #:split #:prefixp))

(in-package :sys.ps3.lv2)

(defvar *wanted* nil "the functions the callers declare, in their order")
(defvar *library* (make-hash-table :test #'equal) "a wanted function -> the library that has it")

(defun note-wanted (path line)
  "the function that LINE of PATH declares joins *WANTED*"
  (let* ((parts (split line ","))
         (name (string-trim " " (second parts))))
    ;; the type, the name and the arguments, the last with the line's end
    (when (> (- (length parts) 2) 8)
      (error "~A: ~A takes ~D arguments, and an import's stub passes the 8 of the registers alone"
             path name (- (length parts) 2)))
    (unless (member name *wanted* :test #'string=)
      (setq *wanted* (append *wanted* (list name))))))

(format t "/* lv2imp.S - the firmware modules' functions the kit calls, made by tools/lv2/lv2imp.lisp: do not edit. */~%")
(format t "#include \"lv2nums.h\"~%")
(dolist (path (split (need-setting "callers") ","))
  (dolist (line (file-lines path))
    (when (prefixp "LV2_PRX(" line)
      (note-wanted path line))))
(when (null *wanted*)
  (error "no LV2_PRX( line in ~A" (need-setting "callers")))

(defun emit-stub (name)
  (format t "~%	.text~%	.balign 16~%	.globl ~A~%	.type ~A,@function~%~A:~%" name name name)
  (dolist (i '("mflr 0" "std 0,16(1)" "stdu 1,-128(1)" "std 2,40(1)"))
    (format t "	~A~%" i))
  (format t "	addis 12,2,.Lslot_~A@toc@ha~%	lwz 12,.Lslot_~A@toc@l(12)~%" name name)
  (dolist (i '("lwz 0,0(12)" "lwz 2,4(12)" "mtctr 0" "bctrl"
               "ld 2,40(1)" "addi 1,1,128" "ld 0,16(1)" "mtlr 0" "blr"))
    (format t "	~A~%" i))
  (format t "	.size ~A,.-~A~%" name name))

(defun emit-library (library names)
  "LIBRARY's entry, NIDs and slots, and the stubs of NAMES"
  (format t "~%/* ---- ~A ---- */~%" library)
  (format t "	.section .rodata.sceFNID,\"a\",@progbits~%	.balign 4~%.Lnids_~A:~%" library)
  (dolist (n names)
    (format t "	.long LV2_NID_~A~%" n))
  (format t "	.section .data.sceFStub,\"aw\",@progbits~%	.balign 4~%.Lslots_~A:~%" library)
  (dolist (n names)
    (format t ".Lslot_~A:~%	.long 0~%" n))
  (format t "	.section .rodata,\"a\",@progbits~%.Lname_~A:~%	.asciz \"~A\"~%" library library)
  (format t "	.section .lib.stub,\"a\",@progbits~%	.balign 4~%")
  (format t "	.byte 0x2C, 0~%	.short 1, 9, ~D, 0, 0~%	.long 0~%" (length names))
  (format t "	.long .Lname_~A, .Lnids_~A, .Lslots_~A, 0, 0, 0, 0~%" library library library)
  (mapc #'emit-stub names))

(defmacro defps3-module (module &rest names)
  "MODULE's part of the table, when a wanted function is its"
  (let ((mine (remove-if-not (lambda (n) (member n names :test #'string=)) *wanted*)))
    (dolist (n mine)
      (when (gethash n *library*)
        (error "~A is both ~A's and ~A's" n (gethash n *library*) module))
      (setf (gethash n *library*) module))
    (when mine (emit-library module mine)))
  nil)

(defmacro defps3-syscalls (&rest entries)
  "the last form of funcs.lisp: every wanted function has its library by now"
  (declare (ignore entries))
  (dolist (n *wanted*)
    (unless (gethash n *library*)
      (error "no library of src/sys/ps3/gen/funcs.lisp has ~A" n)))
  nil)
