;;;; package.lisp - the DEV.AUDIO.TIASOUND package: the Atari TIA's two sound channels.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.audio.tiasound
  (:use :cl :core)
  (:export #:tiasound-reset #:tiasound-write #:tiasound-step #:tiasound-level))
