;;;; params.lisp - the Switch 2's constants for Horizon's shared area: the Switch's, its NPDM and NRR apart.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; src/os/horizon is shared by the Switch and the Switch 2; what differs
;;;; is a constant of the machine's params.lisp (XSPE_HORIZON_PARAMS), never
;;;; a run-time test (docs/design.md, "Zero cost"). The names are those of
;;;; src/os/horizon/params.lisp, the Switch's, which says where each value
;;;; comes from.
;;;;
;;;; What differs now, from [SCARLETNX] (docs/platforms/nx/ounce.md, and the
;;;; files named at each constant):
;;;;
;;;;   * the ACID's magic at 0x300, not 0x200 (a signature and a key of
;;;;     0x180 bytes each), and a Switch NPDM refused by name
;;;;   * an NRR's fields 0x180 bytes further on, for the same reason
;;;;   * the 128 GiB alias region, the 12 GiB heap region and the 9152 MiB
;;;;     application pool that GetInfo gives a Switch 2 program
;;;;
;;;; The 31.25 MHz counter is not a constant of this area: the A64 ISA reads
;;;; it, which loads first, so it is the build model's (XSPE_A64_CNTFRQ,
;;;; machine.cmake). The rest is the Switch's value until a later step gives
;;;; the Switch 2's, with its source: the GPU's syncpoints and events. A
;;;; value kept from the Switch is not a fact of the Switch 2.

(in-package :os.horizon)

;; Ounce applications may use guest cores 0 through 5 ([SCARLETNX] src/nx/hle/kernel/kernel.h, NCORES)
(defconstant +cores+ 6)
(defconstant +aspace-bits+ (build-value :guest-space-bits 39))   ; 38 at the least (cmake/guestspace.cmake)
(defconstant +aspace-top+ (ash 1 +aspace-bits+))
(defconstant +code-base+ #x08000000)
(defconstant +stack-size-default+ #x100000)
(defconstant +max-modules+ 13)            ; rtld, main, subsdk0-9, sdk
(defconstant +tls-base+ #x06000000)       ; the threads' TLS blocks, 0x200 bytes a slot (the kernel's)
(defconstant +shm-base+ (- +aspace-top+ #x10000000))    ; the backing blocks of shared memory (the kernel's)
(defconstant +hook-base+ (- +aspace-top+ #x20000000))   ; the nn hooks' resume word and trampolines, 64 KiB
(defconstant +alloc-lo+ (- +aspace-top+ #x800000000))   ; the window of the nn hooks' allocator (malloc's blocks)
(defconstant +alloc-hi+ +hook-base+)
(defconstant +code-end+ (min #x2000000000 +alloc-lo+))  ; the end of the code region of a 39-bit space

;;; The regions of a 64-bit program's 39-bit space and its memory, as
;;; GetInfo gives them (src/os/horizon/kernel/info.lisp). The Switch's
;;; layout (src/os/horizon/params.lisp) with two regions larger, as
;;; [SCARLETNX] gives a Switch 2 program (docs/platforms/nx/ounce.md;
;;; src/nx/memory/mem.c, mem_layout_large_heap and mem_layout_ounce_alias;
;;; src/nx/runtime/main.c, npdm_layout), "the sizes GetInfo answers a native
;;; program on the console":
;;;
;;;   * the alias region 128 GiB, not 64 (GetInfo 3; GetInfo 28, the alias
;;;     region's extra size, is 0). The heap and stack regions move up past
;;;     it
;;;   * the heap region 12 GiB, not 8 (GetInfo 5). The stack region moves
;;;     up past it
;;;   * the application pool 9152 MiB (GetInfo 6; svc_mem.c, OUNCE_POOL)
;;;
;;; Every region ends below +alloc-lo+. A 32-bit host's {4:28} map
;;; (docs/design.md) drops more of these regions than of the Switch's.

(defconstant +aslr-region-base+ +code-base+)
(defconstant +aslr-region-end+ +aspace-top+)
(defconstant +alias-region-base+ #x100000000)
(defconstant +alias-region-size+ (ash 128 30))
(defconstant +heap-region-base+ (+ +alias-region-base+ +alias-region-size+))   ; #x2100000000
(defconstant +heap-region-size+ (ash 12 30))
(defconstant +stack-region-base+ (+ +heap-region-base+ +heap-region-size+))    ; #x2400000000
(defconstant +stack-region-size+ (ash 2 30))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (when (> (+ +stack-region-base+ +stack-region-size+) +alloc-lo+)
    (error "a guest space of ~D bits (:guest-space-bits): the program's regions end at ~X, past ~X, where the kit's own begin"
           +aspace-bits+ (+ +stack-region-base+ +stack-region-size+) +alloc-lo+)))
(defconstant +heap-size-max+ (ash 12 30)) ; SetHeapSize asks for less: [SCARLETNX] svc_mem.c, large()
(defconstant +application-pool+ (* 9152 (ash 1 20)))

;;; The NPDM's ACID tells the Switch 2's programs from the Switch's. A
;;; Switch 2 ACID starts with a signature and a key of 0x180 bytes each, so
;;; its magic "ACID" is at 0x300 of the ACID; a Switch ACID's is at 0x200
;;; ([SCARLETNX] src/nx/loader/ounce.h, snx_npdm_ounce, and
;;; docs/platforms/nx/ounce.md; [SWITCHBREW] "NPDM"). This build reads the
;;; ACID's magic at +ACID-MAGIC+ and refuses a Switch NPDM, its magic at
;;; +ACID-MAGIC-OTHER+, by *ACID-OTHER*'s name (loader/npdm.lisp).

(defconstant +acid-magic+ #x300)
(defconstant +acid-magic-other+ #x200)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *acid-other* "a Switch program's (its ACID's magic at 0x200): XSPE_MACHINE=nx runs it"
    "what the refusal of the other machine's NPDM says"))

;;; An NRR (the list of the hashes of the NROs that nn::ro may load) of the
;;; Switch 2 has its fields 0x180 bytes further on than the Switch's, past
;;; its longer keys and signatures: a header of 0x4D0 bytes, the size of
;;; the NRR at 0x4B8 and its kind at 0x4BC ([SCARLETNX]
;;; src/nx/hle/services/ldr.c, ro_register_nrr, and src/nx/nn/ro.c). ldr:ro
;;; reads it (src/os/horizon/service/ldr.lisp). No source gives the layout
;;; of its certification, so ldr:ro does not check its program id mask and
;;; pattern (+NRR-PATTERN-CHECK+ 0), as ScarletNX does not.

(defconstant +nrr-header-size+ #x4D0)       ; 0x350 + 0x180
(defconstant +nrr-size-at+ #x4B8)          ; 0x338 + 0x180: the NRR's size, then its kind at +4
(defconstant +nrr-pattern-check+ 0)       ; the certification's layout not known: its mask and pattern not checked

;;; Hotplug. The build fixes the layout of the machine, and also the list of
;;; the devices that can attach and detach while a program runs, each with
;;; its bound: nothing else hotplugs (the maintainer's rule). The Switch's
;;; list, *HOTPLUG*, as (device bound):
;;;
;;;   * npad: the controllers on the Npads. A Pro Controller or a Joy-Con
;;;     connects to one of No1 to No8, and a Joy-Con attaches to the
;;;     console (Handheld) or detaches from it. Other never has one.
;;;   * USB comes later.
;;;
;;; The kit does not hotplug yet: the list fixes the bounds that the
;;; devices size their tables with.

(defconstant +npad-max+ 8)                          ; No1 to No8
(defconstant +npad-hotplug+ (+ +npad-max+ 1))       ; and Handheld
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *hotplug* `((npad ,+npad-hotplug+))))

;;; The kernel's events (src/os/horizon/kernel/event.lisp). The build fixes
;;; the table from the devices: each device has its events at fixed slots
;;; from the boot on, and no event comes into existence on first use (the
;;; maintainer's answer to question 3 of PR #221). After them come the
;;; events that a request makes for one handle or one service object (an
;;; event that nobody signals, an am lock accessor's): each has a handle
;;; or an object that keeps it, so the kernel's 512 handles and IPC's 128
;;; service objects bound them, and the table is never full.

(defconstant +am-events+ 4)               ; am: the message, sleep lock, applet launchable and resolution events
(defconstant +npad-entries+ (+ +npad-hotplug+ 1))   ; hid: a style set update event for each Npad entry, and Other
(defconstant +nv-fds+ 256)                ; nvdrv's fds (0 is never one)
(defconstant +nv-ctrl-slots+ 64)          ; the event slots of an nvhost-ctrl fd
(defconstant +nv-fd-events+ 4)            ; the events of another fd: ids 1 to 3 (0 is not one)
(defconstant +vi-events+ (+ 3 8))         ; vi: the vsync, mode change and hotplug events, a buffer queue's for each layer
(defconstant +ev-requests+ (+ 512 128))   ; the kernel's handles (handle-max), IPC's service objects (obj-max)

(defconstant +ev-am+ 0)
(defconstant +ev-hid+ (+ +ev-am+ +am-events+))
(defconstant +ev-nv-ctrl+ (+ +ev-hid+ +npad-entries+))
(defconstant +ev-nv-fd+ (+ +ev-nv-ctrl+ (* +nv-fds+ +nv-ctrl-slots+)))
(defconstant +ev-vi+ (+ +ev-nv-fd+ (* +nv-fds+ +nv-fd-events+)))
(defconstant +ev-devices+ (+ +ev-vi+ +vi-events+))
(defconstant +event-max+ (+ +ev-devices+ +ev-requests+))

;;; The audio ins that nn::audio's ListAudioIns names, in the hle mode
;;; (src/os/horizon/nn/audio.lisp): the Switch 2's microphone, built in
;;; ([SCARLETNX] src/nx/nn/audio.c, nnaudio_list_ins); the Switch has none.

(defconstant +audio-in-microphone+ 1)

;;; am's ISelfController GetGraphicsSupervisor (2000) gives a session of the
;;; graphics supervisor (src/os/horizon/service/gsv.lisp; [SCARLETNX]
;;; src/nx/hle/services/am.swipc, am.c); the Switch refuses it by name
;;; (src/os/horizon/params.lisp), and *AM-GSV-OTHER* is not said here.

(defconstant +am-graphics-supervisor+ 1)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *am-gsv-other* "" "not said: this machine answers GetGraphicsSupervisor"))

;; Ounce maps storage-backed NVN memory pools at their CPU storage address and places allocator
;; GVAs (virtual/fallback pools) past the 39-bit guest address space ([SCARLETNX] ounce.md, nvn_object.c; UNVERIFIED).
(defconstant +nvn-pool-cpu-gva+ 1)
(defconstant +nvn-gva-base-default+ #x8000000000)
;; Ounce emits GA10F root-table push constants (methods #x141/#x142; [SCARLETNX] nvn_cmd.c; UNVERIFIED).
(defconstant +nvn-push-constants+ 1)
;; Ounce reports NVN2 231.16 and GLSLC 201.5..201.11 ([SCARLETNX] docs/platforms/nx/ounce.md; UNVERIFIED).
(defconstant +nvn-api-major+ 231)
(defconstant +nvn-api-minor+ 16)
(defconstant +nvn-glslc-max-major+ 201)
(defconstant +nvn-glslc-min-major+ 201)
(defconstant +nvn-glslc-max-minor+ 11)
(defconstant +nvn-glslc-min-minor+ 5)
