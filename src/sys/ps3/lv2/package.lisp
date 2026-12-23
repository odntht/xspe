;;;; package.lisp - the SYS.PS3.LV2 package: the HLE firmware: LV2 syscalls and the sce libraries.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.ps3.lv2
  (:use :cl :core :isa.ppc :isa.rsx :sched)
  ;; from the file formats: SHA-1 (NIDs) and guest structs, exported again below
  (:import-from :lib #:sha1-bytes #:string-octets #:sha1-hex
                ;; the guest address arenas (alloc.lisp's are the PS3's)
                #:arena #:make-arena #:arena-base #:arena-count #:arena-used-bytes #:arena-max-granules #:arena-size
                #:arena-reset #:arena-alloc #:arena-free #:arena-owns #:arena-holds
                #:define-guest-struct #:guest-ref #:guest-set #:guest-offset #:guest-sizeof
                ;; the abstract HID state and audio sink
                #:host-hid-sample #:host-hid-axis #:defhid-pad #:hid-pad-buttons #:hid-pad-axis
                #:host-audio-block #:host-audio-period
                #:*ref-audio-blocks* #:*ref-audio-periods* #:*ref-audio-sum*)
  (:export
    #:defhle #:defhle-todo #:deflv2 #:deflv2-todo #:call-hle #:call-lv2 #:hle-call #:hle-call-index
    #:nid #:hle-module #:hle-index #:hle-trap-word #:hle-trap-index #:hle-write-insn
    ;; what the loader binds and boots with
    #:hle-resolve #:hle-find-module #:hle-install-thunks #:hle-bind-unknown
    #:hle-opd-address #:hle-thunk-address #:hle-reset #:hle-init-main-thread
    #:hle-state-before-load #:hle-state-after-load #:define-lv2-state
    #:arena-alloc #:*stack-arena* #:*hle-stop*
    ;; the run loop and the loader: audio periods, the game's PARAM.SFO
    #:audio-update #:audio-say-forgotten #:hle-set-game-sfo #:hle-set-game-dir
    #:*process-sdk-version* #:*process-authid* #:*process-ctrl-flags* #:user-arena-set-size
    ;; PRX modules (prx.lisp): the table the loader fills (src/sys/ps3/loader/prx.lisp)
    ;; the executable's segments that no SPU may read (sputhr.lisp)
    #:spu-bar-segment #:*spu-barred-count* #:prog-segment-add #:*prog-segments* #:elf-spu-read
    #:prx-load-image #:prx-arena-place #:prx-arena-end #:*prx-arena* #:*prx-seg* #:*prx-seg-size*
    #:*prx-seg-filesz* #:*prx-seg-type* #:*prx-seg-count* #:prx-seg-max #:*prx-toc*
    #:*prx-exports* #:*prx-exports-end* #:*prx-imports* #:*prx-imports-end* #:*prx-start* #:*prx-stop*
    #:*prx-prologue* #:*prx-epilogue* #:*prx-info*
    #:*prx-main-imports* #:*prx-main-imports-end* #:prx-lib-next #:prx-link-started-into #:prx-boot-liblv2 #:prx-mle-p
    #:prx-attr-management #:prx-nid-module-start #:prx-nid-module-stop #:prx-nid-module-exit
    #:prx-nid-module-prologue #:prx-nid-module-epilogue
    #:cell_ok #:cell_enomem #:cell_prx_error_unsupported_prx_type #:cell_prx_error_unsupported_elf_type
    #:cell_prx_error_unsupported_relocation_type
    ;; the disc (/dev_bdvd), defined over the boot image by the loader
    #:edat-open #:edat-read #:edat-not-npd #:*np-klic* #:*np-klic-count* #:*edat-scratch* #:host-fs-seek #:host-fs-read
    #:hle-alloc #:guest-copy
    #:disc-lookup #:disc-read #:disc-dirent #:*disc-lba* #:*disc-size* #:*disc-mtime* #:*disc-dir*
    #:disc-none #:disc-not-found
    ;; the scheduler
    #:watch-start #:watch-check #:sched-usec #:time-start #:time-flip-line #:*time-log* #:*line-log* #:*time-ppu* #:*time-spu* #:*time-plat* #:sched-run #:sched-current-cpu #:sched-stop-cpu #:ppu-say-gprs #:sched-stop-insn #:sched-stop-thread #:ppu-thread-id #:ppu-copy-state #:sched-report #:lv2-stall-report #:lv2-stall-pending #:*sched-until* #:*sched-profile* #:sched-profile-report #:hle-write-calls #:clock-now #:*sched-stop* #:*sched-insn* #:*sched-log* #:*sched-quantum* #:*clock-ipus* #:*thr-created*
    #:sched-stop-max-steps #:sched-stop-exception #:sched-stop-hle-todo #:sched-stop-hle-unknown
    #:sched-stop-syscall-todo #:sched-stop-syscall-unknown #:sched-stop-exit #:sched-stop-deadlock
    #:define-guest-struct #:guest-ref #:guest-set #:guest-offset #:guest-sizeof
    ;; the RSX's driver (gcmsys.lisp): what the scheduler calls
    #:*gcm-rsx* #:gcm-service #:gcm-vblank #:gcm-next-handler #:*gcm-handler-arg* #:*gcm-trace*))
