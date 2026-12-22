;;;; lv2nums.lisp - LV2's calls and the PRX functions' NIDs as a C header, from the PS3's own description
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The build of a kit for LV2 (cmake/lv2plat.cmake) runs it by tools/isagen/buildgen.cmake, with the files that
;;;; tools/lv2/lv2prog.cmake (xspe_lv2_nums) names: SHA-1, LV2's calls (src/os/lv2/svc.lisp), this file,
;;;; src/sys/ps3/lv2/nid.lisp and src/sys/ps3/gen/funcs.lisp, whose two forms this file defines. The header goes to
;;;; standard output (<build>/gen/lv2nums.h):
;;;;   LV2_NR_sys_tty_write    a call's number (r11 at the sc)
;;;;   LV2_ARGS_sys_tty_write  how many arguments it takes, which LV2_SC (lv2sc.h) checks
;;;;   LV2_NID_cellPadInit     a PRX function's NID, the word an import table names it by (nid.lisp, compute-nid)
;;;; so the resolute that calls LV2 (tools/ctil/resolute/lv2) and the description that answers it (src/sys/ps3/lv2)
;;;; have one table. A call that src/os/lv2/svc.lisp does not declare has no line: a use of it does not compile.

(defpackage :sys.ps3.lv2
  (:use :cl)
  (:import-from :lib #:sha1-bytes #:string-octets))

(in-package :sys.ps3.lv2)

(defvar *nid-seen* (make-hash-table :test #'equal) "the PRX functions that have their line")

(format t "/* lv2nums.h - LV2's calls and PRX NIDs, made by tools/lv2/lv2nums.lisp: do not edit. */~%")
(dolist (d os.lv2:*svc-decls*)
  (format t "#define LV2_NR_~A ~D~%#define LV2_ARGS_~A ~D~%" (third d) (first d) (third d) (length (getf (fourth d) :args))))

(defmacro defps3-module (module &rest names)
  "a line for each function of MODULE, once for a name that several modules export"
  (declare (ignore module))
  (dolist (n names)
    (unless (gethash n *nid-seen*)
      (setf (gethash n *nid-seen*) t)
      (format t "#define LV2_NID_~A 0x~8,'0Xu~%" n (compute-nid n))))
  nil)

(defmacro defps3-syscalls (&rest entries)
  "the names of LV2's calls by number, for a run's messages: the header has the declared ones alone"
  (declare (ignore entries))
  nil)
