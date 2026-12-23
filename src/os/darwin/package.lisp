;;;; package.lisp - the OS.DARWIN package: ISA-parametric Darwin/XNU OS & libSystem HLE layer
;;;; (39-bit wide memory, TSD/TLS page, display scan-out, BSD/Mach/libSystem HLE, Mach-O 64-bit loader).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :os.darwin
  (:use :cl :core :lib :dev.video.fbpicture)
  (:export
    ;; wide address space, shared run state & overridable clock hooks (mem.lisp)
    #:+page-size+ #:+aspace-bits+ #:+aspace-mask+ #:+screen-w+ #:+screen-h+
    #:+default-image-base+ #:+stub-base+ #:+exit-thunk+ #:+tls-base+ #:+fb-base+
    #:+heap-base+ #:+heap-limit+ #:+mmap-base+ #:+mmap-limit+ #:+stack-top+
    #:+console-mem+ #:+stage-base+
    #:*frames* #:*ios-stop* #:*frame-done* #:*exit-code*
    #:ios-r8 #:ios-r16 #:ios-r32 #:ios-r64 #:ios-w8 #:ios-w16 #:ios-w32 #:ios-w64
    #:ios-peek32 #:darwin-clock-usec #:darwin-abstime #:darwin-timebase-numer #:darwin-timebase-denom
    ;; display scan-out & picture hash (present.lisp)
    #:ios-size #:screen #:screen-pixel #:screen-latch #:ios-frame-hash #:ios-show #:ios-frame #:*hash-every*
    ;; Darwin/XNU constants, state, TLS page, allocators, console & ISA-parametric HLE (darwin.lisp)
    #:+mach-reply-port+ #:+mach-thread-self+ #:+mach-task-self+ #:+mach-host-self+
    #:+ebadf+ #:+enomem+ #:+einval+ #:+enosys+
    #:+sys-exit+ #:+sys-read+ #:+sys-write+ #:+sys-getpid+ #:+sys-munmap+
    #:+sys-gettimeofday+ #:+sys-mmap+ #:+sys-bsdthread-reg+ #:+sys-thread-selfid+
    #:+trap-mach-abstime+ #:+trap-mach-conttime+ #:+trap-mach-reply-port+
    #:+trap-mach-thread-self+ #:+trap-mach-task-self+ #:+trap-mach-host-self+
    #:+trap-mach-timebase+
    #:+stub-unresolved+ #:+stub-puts+ #:+stub-write+ #:+stub-malloc+ #:+stub-calloc+
    #:+stub-free+ #:+stub-memcpy+ #:+stub-memset+ #:+stub-exit+ #:+stub-mach-abstime+
    #:+stub-getpid+ #:+stub-pthread-self+ #:+stub-count+
    #:*ios-pid* #:*bsd-calls* #:*mach-calls* #:*libsys-calls* #:*unhandled-syscalls*
    #:*bsdthread-registered* #:*bsdthread-start* #:*bsdthread-wq* #:*bsdthread-tsd-off*
    #:*heap-ptr* #:*mmap-ptr* #:*mmap-count* #:*free-count*
    #:*console-buf* #:*console-len* #:*bsd-last-err*
    #:darwin-reset #:darwin-tls-page-init #:ios-stub-addr #:ios-install-stubs
    #:console-push-byte #:ios-flush-console #:darwin-write-guest
    #:ios-heap-alloc #:ios-mmap-alloc #:ios-munmap
    #:darwin-bsd-call #:darwin-mach-call #:darwin-libsystem-call
    #:stage-streq #:lookup-libsystem-sym
    ;; Mach-O 64-bit & LC_DYLD_CHAINED_FIXUPS loader (loader.lisp)
    #:+mh-magic-64+ #:+mh-cigam-64+ #:+mh-magic-32+ #:+mh-cigam-32+
    #:+fat-magic+ #:+fat-cigam+ #:+fat-magic-64+ #:+fat-cigam-64+
    #:+cpu-type-arm64+ #:+arm-thread-state64+
    #:+lc-symtab+ #:+lc-unixthread+ #:+lc-segment-64+ #:+lc-encryption-info+
    #:+lc-encryption-info-64+ #:+lc-main+ #:+lc-dyld-chained-fixups+
    #:+dyld-chained-import+ #:+dyld-chained-import-addend+ #:+dyld-chained-import-addend64+
    #:+dyld-chained-ptr-arm64e+ #:+dyld-chained-ptr-64+ #:+dyld-chained-ptr-64-offset+
    #:+dyld-chained-ptr-arm64e-u+ #:+dyld-chained-ptr-arm64e-u24+ #:+dyld-chained-ptr-start-none+
    #:*darwin-cpu-type* #:*darwin-thread-state-flavor* #:*darwin-thread-state-min-cnt*
    #:*darwin-thread-sp-off* #:*darwin-thread-pc-off*
    #:*ios-entry* #:*ios-sp* #:*ios-text-base* #:*ios-image-kind*
    #:*ios-segments* #:*ios-nsyms* #:*ios-rebases* #:*ios-binds*
    #:loader-reset #:ios-load-bytes #:ios-load-file))
