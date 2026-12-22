;;;; package.lisp - the OS.LV2 package: what LV2, the PS3's kernel, is to a program, whichever side of it is ours.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :os.lv2
  (:use :cl :core)
  (:import-from :lib #:define-guest-struct #:guest-offset)
  (:export #:defsvc-decl #:*svc-decls* #:svc-decl #:svc-decl-by-name #:svc-arg #:cell-fs-stat #:cell-fs-dirent))
