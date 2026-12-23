;;;; package.lisp - the ISA.I915 package: Intel's GPUs (gen 4 to Xe3P): commands, MMIO registers, the EU's encodings, the i915 and xe drivers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.i915
  (:use :cl :core)
  (:export
    ;; the model (model/<name>.lisp) and its generation's facts (devinfo.lisp)
    #:i915-model #:i915-gen #:i915-encoding #:defi915-model #:*i915-gen-facts* #:i915-gen-facts
    ;; genxml: enums, structs, commands, registers (genxml.lisp, gen/structs.lisp, gen/cmds.lisp, gen/mmio.lisp)
    #:defi915-enum #:defi915-struct #:defi915-cmd #:defi915-reg
    #:*i915-enums* #:*i915-structs* #:*i915-cmds* #:*i915-regs*
    #:i915-enum-spec #:i915-struct-spec #:i915-cmd-spec #:i915-reg-spec #:i915-forms-on #:i915-spec-fields
    #:i915-field-spec #:i915-enum-value-of #:i915-pack-dword #:i915-cmd-opcode #:i915-cmd-of #:i915-cmd-engines
    #:i915-reg #:i915-dword #:i915-cmd-header #:i915-cmd-length #:i915-field #:i915-enum-value
    ;; the EU's encodings and opcodes (defeu.lisp, gen/eu.lisp)
    #:defi915-encoding #:defi915-op #:*i915-encodings* #:*i915-ops*
    #:i915-eu-field-spec #:i915-op-spec #:i915-op-hw #:i915-op-of-hw #:i915-eu-put #:i915-eu-get
    #:i915-eu-word #:i915-eu-opcode #:i915-eu #:i915-eu-decode
    ;; the kernel's devices (kmd.lisp)
    #:*i915-ioctls* #:*i915-kmd-constants* #:i915-ioctl-number #:i915-ioctl #:i915-kmd-const
    ;; the freebsd-drm host (drm.lisp)
    #:i915-drm #:make-i915-drm #:i915-drm-open #:i915-drm-check-chip #:i915-drm-context #:i915-drm-alloc
    #:i915-drm-alloc-wb #:i915-drm-alloc-rw #:i915-drm-sync-cache
    #:i915-drm-exec #:i915-drm-wait #:i915-drm-close #:drm-map #:drm-gpu #:drm-handle #:drm-nbos #:drm-fd #:drm-ctx #:drm-chip
    #:drm-subslices #:drm-eus #:drm-llc
    #:i915-drm-import-user #:i915-drm-alloc-shared #:i915-drm-export #:i915-drm-import #:i915-drm-exec-fenced
    #:i915-drm-read-map #:host-dev-watch #:host-dev-unwatch #:i915-drm-exec-file #:i915-drm-fence-ready #:i915-drm-fence-wait #:i915-drm-fence-merge
    #:i915-drm-uses-none #:i915-drm-uses #:+drm-unused+ #:+drm-read+ #:+drm-written+))
