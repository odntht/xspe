;;;; main.lisp - the options of a machine of the GUI's tests (tests/gui/panels.lisp): two that only a build with the switch
;;;; extra has, and one that each has
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defmacro gba-options (&rest more)
  `(define-machine-options "IMAGE: a cartridge's image"
     (:flag "--saves" *opt-saves* "the cartridge's save memory in a file")
     ,@more))

(build-case
  (:extra (gba-options (:flag "--extra" *opt-extra* "a part that some builds have")
                       (:path "--extra-file" *opt-extra-file* "FILE" "what that part reads")))
  (t (gba-options)))
