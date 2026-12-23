;;;; params.lisp - the Switch's constants for Horizon's shared area: its address space, where code goes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A 64-bit program's address space has 39 bits (NPDM's address space
;;;; type 3, which every 64-bit application has); the core's wide space is
;;;; that big (src/isa/a64/state.lisp, DEFMEM :space 39). Code goes at
;;;; 0x08000000, the start of the code region of a 39-bit space, each module
;;;; after the last on a page boundary, as the loader places them
;;;; (Switchbrew "NSO", "Address space"; ScarletNX's loader.h, SNX_CODE_BASE,
;;;; and loader.c, load_modules). A program without an NPDM gets its
;;;; defaults: a 1 MiB main thread stack, priority 44, core 0, a 39-bit
;;;; space (ScarletNX's default_npdm, after Eden's program_metadata.cpp,
;;;; GetDefault). The kernel keeps the bytes of a shared memory that is not
;;;; mapped in the last 256 MiB of the space (src/os/horizon/kernel/
;;;; shmem.lisp), which no region of a 39-bit space's program reaches: its
;;;; stack and its heap are below 0x7800000000 (Switchbrew "Address
;;;; space") *(unverified)*. Below that, the nn hooks (src/os/horizon/nn)
;;;; keep their trampolines in the 64 KiB at 0x7FE0000000, and the blocks of
;;;; their allocator from 0x7800000000 to there, which no program region
;;;; reaches either.
;;;;
;;;; A build for a host that cannot give 512 GiB has a smaller space
;;;; (:guest-space-bits of the build model, cmake/guestspace.cmake): 37 bits
;;;; at the least. The regions stay where they are, the windows above lie as
;;;; far below the space's end as in one of 39 bits, and the program is told
;;;; that end (the ASLR region's size, QueryMemory), as [SCARLETNX]'s
;;;; src/nx/memory/mem.c does with the largest space that its host gives. An
;;;; A64 block takes an address to 39 bits (DEFMEM :space 39): one past the
;;;; smaller space, which no answer of the kernel gives, is not caught and
;;;; can be the kit's own memory (issue #4297).

(in-package :os.horizon)

(defconstant +cores+ 4)
(defconstant +aspace-bits+ (build-value :guest-space-bits 39))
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
;;; GetInfo gives them (src/os/horizon/kernel/info.lisp): the layout of a
;;; program without ASLR, as Eden's KPageTableBase::InitializeForProcess
;;; lays it out from the sizes of k_address_space_info.cpp, by [SCARLETNX]
;;; src/nx/memory/mem.c (LAYOUT39, layout_for): from the code region's
;;; start, the 64 GiB alias region at 4 GiB, the 8 GiB heap region after
;;; it, then the 2 GiB stack region. The ASLR region, the space a program
;;; may map in, runs from the code region's start to the end of the 39-bit
;;; space, as ScarletNX's does on a host that gives it 512 GiB. The
;;; application pool, what GetInfo 6 answers, is the 4 GiB console's: 3285
;;; MiB ([SCARLETNX] src/nx/hle/svc/svc_mem.c, pool_of, and
;;; docs/platforms/nx/memory-accounting.md: Mesosphère's KSystemControl
;;; sizes, read there, not here). Every region ends below +alloc-lo+.

(defconstant +aslr-region-base+ +code-base+)
(defconstant +aslr-region-end+ +aspace-top+)
(defconstant +alias-region-base+ #x100000000)
(defconstant +alias-region-size+ (ash 64 30))
(defconstant +heap-region-base+ (+ +alias-region-base+ +alias-region-size+))   ; #x1100000000
(defconstant +heap-region-size+ (ash 8 30))
(defconstant +stack-region-base+ (+ +heap-region-base+ +heap-region-size+))    ; #x1300000000
(defconstant +stack-region-size+ (ash 2 30))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (when (> (+ +stack-region-base+ +stack-region-size+) +alloc-lo+)
    (error "a guest space of ~D bits (:guest-space-bits): the program's regions end at ~X, past ~X, where the kit's own begin"
           +aspace-bits+ (+ +stack-region-base+ +stack-region-size+) +alloc-lo+)))
(defconstant +heap-size-max+ (ash 8 30))  ; SetHeapSize asks for less: [SCARLETNX] svc_mem.c, svc_set_heap_size
(defconstant +application-pool+ (* 3285 (ash 1 20)))

;;; The NPDM's ACID tells the Switch's programs from the Switch 2's. A
;;; Switch ACID starts with a signature and a key of 0x100 bytes each, so
;;; its magic "ACID" is at 0x200 of the ACID. A Switch 2 ACID has a
;;; signature and a key of 0x180 bytes each, so its magic is at 0x300
;;; ([SCARLETNX] src/nx/loader/ounce.h, snx_npdm_ounce, and
;;; docs/platforms/nx/ounce.md; [SWITCHBREW] "NPDM"). This build reads the
;;; ACID's magic at +ACID-MAGIC+ and refuses an NPDM with the magic at
;;; +ACID-MAGIC-OTHER+, the other machine's, by *ACID-OTHER*'s name
;;; (loader/npdm.lisp).

(defconstant +acid-magic+ #x200)
(defconstant +acid-magic-other+ #x300)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *acid-other* "a Switch 2 program's (its ACID's magic at 0x300): XSPE_MACHINE=ounce runs it"
    "what the refusal of the other machine's NPDM says"))

;;; An NRR (the list of the hashes of the NROs that nn::ro may load) has a
;;; header of 0x350 bytes, with the program id at 0x330, the size of the
;;; NRR at 0x338, its kind at 0x33C, the offset and the count of its hashes
;;; at 0x340 and 0x344 ([SCARLETNX] src/nx/hle/services/ldr.c,
;;; ro_register_nrr, and src/nx/nn/ro.c, RO_NRR_SIZE; [SWITCHBREW] "NRR").
;;; Its certification at 0x10 starts with the program id mask and pattern
;;; that ldr:ro checks (src/os/horizon/service/ldr.lisp): +NRR-PATTERN-CHECK+
;;; is 1 where the layout of the certification is known.

(defconstant +nrr-header-size+ #x350)
(defconstant +nrr-size-at+ #x338)          ; the NRR's size, then its kind at +4
(defconstant +nrr-pattern-check+ 1)       ; the certification's mask at 0x10 and pattern at 0x18 checked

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
;;; (src/os/horizon/nn/audio.lisp): none, as a Switch has no microphone of
;;; its own; the Switch 2 has one built in ([SCARLETNX] src/nx/nn/audio.c,
;;; nnaudio_list_ins).

(defconstant +audio-in-microphone+ 0)

;;; am's ISelfController GetGraphicsSupervisor (2000), which gives the
;;; graphics supervisor (src/os/horizon/service/gsv.lisp): the Switch 2's.
;;; No source shows a Switch firmware with command 2000; ScarletNX answers it
;;; on each machine with no gate (src/nx/hle/services/am.swipc, am.c), a
;;; convenience of that runtime, not a fact of the console. So the Switch
;;; refuses it by name, as a command that its console does not have
;;; (UnknownMethodId, 10-221), and *AM-GSV-OTHER* says why.

(defconstant +am-graphics-supervisor+ 0)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *am-gsv-other* "the Switch has no such command (the Switch 2's): XSPE_MACHINE=ounce answers it"
    "what the refusal of GetGraphicsSupervisor on this machine says"))

;; Switch 1 allocates NVN pool GPU addresses monotonically from +nvn-gva-base-default+
;; and has Maxwell gm20b (no GA10F root-table push constants).
(defconstant +nvn-pool-cpu-gva+ 0)
(defconstant +nvn-gva-base-default+ #x10000000)
(defconstant +nvn-push-constants+ 0)
(defconstant +nvn-api-major+ 55)
(defconstant +nvn-api-minor+ 17)
(defconstant +nvn-glslc-max-major+ 1)
(defconstant +nvn-glslc-min-major+ 1)
(defconstant +nvn-glslc-max-minor+ 16)
(defconstant +nvn-glslc-min-minor+ 5)
