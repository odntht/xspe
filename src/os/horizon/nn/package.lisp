;;;; package.lisp - the OS.HORIZON.NN package: the SDK's functions that the kit describes, its nn hooks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A hook takes a function that a program's module exports (nn::os's
;;;; locks, the C library's, the allocators') at its entry, and does what
;;;; the function does, on the guest's own data, with the kernel's waits
;;;; (src/os/horizon/nn/README.md). Each function is a DEFHOOK form, its
;;;; prototype and its body together.

(defpackage :os.horizon.nn
  (:use :cl :core :lib :lib.opus :isa.a64 :os.horizon :sched :os.horizon.kernel :os.horizon.fs)
  (:import-from :os.horizon.service
    #:audren-revision #:audren-work-size #:audren-open #:audren-close #:audren-update
    #:audren-started #:audren-stopped #:*ar-made* #:*ar-open* #:*ar-state* #:*ar-manual*
    #:*ar-rate* #:*ar-samples* #:*ar-mix-buffers* #:*ar-limit* #:*ar-drop* #:*ar-ev*
    #:rc-audio-invalid-revision #:rc-audio-operation-failed #:rc-audio-invalid-update-info
    #:rc-audio-not-supported #:rc-audio-invalid-handle
    #:hwopus-max-decoders #:hwopus-open #:hwopus-free #:hwopus-decode-slot
    #:hwopus-slot-channels #:hwopus-packet-samples-slot
    #:opus-work-size #:*opus-size* #:*hwopus-consumed* #:*hwopus-samples*)
  (:export
    ;; the forms (hook.lisp)
    #:defhook-family #:defhook-struct #:defhook #:field #:struct-size
    ;; a body's helpers (hook.lisp)
    #:hook-tag #:hook-block #:hook-block-resume #:hook-resumed #:hook-woke #:hook-retry #:hook-original
    #:hook-attach-event #:hook-attach-handle #:hook-destroy-event
    ;; the install, dynamic resolution and counts (dispatch.lisp)
    #:hook-install #:hook-trap #:hook-restore #:hook-trampoline-p #:hook-trampoline-attach
    #:hook-call-guest #:hook-resolve-stub #:hook-lookup-trace #:+hook-entries+ #:*hook-sites* #:*hook-site-addr*
    #:*hook-site-entry* #:*hook-site-orig-word* #:*hook-site-invalid* #:*hook-site-tramp-pc*
    #:*hook-calls* #:*hook-missed* #:*hook-undescribed* #:*hook-aliases*
    #:*hook-no-original* #:*hook-full* #:hook-say-name
    ;; the judge (verify.lisp)
    #:*hook-verify* #:hook-verify-say
    ;; weak lock-free hook dispatch (hook.lisp, dispatch.lisp)
    #:+hook-weak-kind-count+ #:+hook-weak-cs-init+ #:+hook-weak-cs-enter+ #:+hook-weak-cs-try-enter+
    #:+hook-weak-cs-leave+ #:+hook-weak-cs-mine+ #:+hook-weak-sdk-lock+ #:+hook-weak-sdk-try-lock+
    #:+hook-weak-sdk-unlock+ #:+hook-weak-steady-now+ #:+hook-weak-core-number+
    #:*hook-boot-sites* #:*hook-boot-dirty* #:hook-weak-count #:hook-weak-kinds))
