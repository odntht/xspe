;;;; padshost.lisp - the stop signal of an LV2 kit as its Lisp has it (src/hostisa/platform/lv2body.lisp), for pads.c.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(define-entry pads-stop "stop_in_lisp" () *host-stop-signal*)
