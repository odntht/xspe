;;;; package.lisp - the OS.HORIZON package: what the Switch's machines share of Horizon.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Horizon, the Switch's operating system (src/os/horizon/README.md): the
;;;; loader of its executables (NSO, NRO, NPDM, MOD0, LZ4, the dynamic
;;;; relocations) and, in an HLE area to come, its kernel, SVCs, IPC and
;;;; services. A machine's differences are its params.lisp
;;;; (XSPE_HORIZON_PARAMS), loaded after this file.

(defpackage :os.horizon
  (:use :cl :core :lib :isa.a64)
  (:export
    ;; the machine's parameters (params.lisp)
    #:+cores+
    #:+aspace-bits+ #:+code-base+ #:+code-end+ #:+stack-size-default+ #:+max-modules+ #:+tls-base+ #:+shm-base+ #:+hook-base+ #:+alloc-lo+ #:+alloc-hi+
    #:+aslr-region-base+ #:+aslr-region-end+ #:+alias-region-base+ #:+alias-region-size+ #:+heap-region-base+
    #:+heap-region-size+ #:+stack-region-base+ #:+stack-region-size+ #:+heap-size-max+ #:+application-pool+
    #:+acid-magic+ #:+acid-magic-other+ #:*acid-other* #:+nrr-header-size+ #:+nrr-size-at+ #:+nrr-pattern-check+
    #:+npad-max+ #:+npad-hotplug+ #:*hotplug* #:+am-events+ #:+npad-entries+ #:+nv-fds+ #:+nv-ctrl-slots+ #:+nv-fd-events+ #:+ev-requests+ #:+ev-am+
    #:+ev-hid+ #:+ev-nv-ctrl+ #:+ev-nv-fd+ #:+vi-events+ #:+ev-vi+ #:+ev-devices+ #:+event-max+
    #:+audio-in-microphone+ #:+am-graphics-supervisor+ #:*am-gsv-other*
    #:+nvn-pool-cpu-gva+ #:+nvn-gva-base-default+ #:+nvn-push-constants+
    #:+nvn-api-major+ #:+nvn-api-minor+
    #:+nvn-glslc-max-major+ #:+nvn-glslc-min-major+ #:+nvn-glslc-max-minor+ #:+nvn-glslc-min-minor+
    ;; the wide space (loader/lz4.lisp)
    #:wr8 #:wr16 #:wr32 #:wr64 #:ww8 #:ww16 #:ww32 #:ww64 #:lz4-decode
    ;; the module table (loader/nso.lisp, nro.lisp, mod0.lisp)
    #:*mod-count* #:*mod-base* #:*mod-size* #:*mod-text* #:*mod-text-size* #:*mod-ro* #:*mod-ro-size*
    #:*mod-data* #:*mod-data-size* #:*mod-bss* #:*mod-mod0* #:*mod-dynamic* #:*mod-bss-start* #:*mod-bss-end*
    #:*mod-eh-start* #:*mod-eh-end* #:*mod-symtab* #:*mod-strtab* #:*mod-strsz* #:*mod-nsyms* #:*mod-name*
    #:*mod-namelen* #:+sym-size+ #:*mod-kind* #:+mod-nso+ #:+mod-nro+ #:*mod-next* #:module-reset #:module-place
    #:module-clear
    #:nso-load #:nro-load #:mod0-read
    ;; NPDM (loader/npdm.lisp)
    #:npdm-read #:npdm-default #:*npdm-is64* #:*npdm-aspace* #:*npdm-prio* #:*npdm-core* #:*npdm-stack*
    #:*npdm-title* #:*npdm-name* #:*npdm-sysres* #:*npdm-core-mask* #:*npdm-prio-mask*
    #:aspace-end #:aspace-say #:aspace-code-end #:aspace-aslr-base #:aspace-aslr-size
    #:aspace-alias-base #:aspace-alias-size #:aspace-heap-base #:aspace-heap-size
    #:aspace-stack-base #:aspace-stack-size #:aspace-kern-base #:aspace-kern-size
    ;; relocations (loader/relocate.lisp)
    #:relocate-all #:relocate-module #:symbol-find #:symbol-find-in #:symbol-find-after #:*rel-relative* #:*rel-abs* #:*rel-glob* #:*rel-jump* #:*rel-relr*
    #:*rel-unresolved* #:*rel-unknown* #:+r-relative+ #:+r-abs64+ #:+r-glob-dat+ #:+r-jump-slot+
    ;; the trace of the imports and the module of an address (relocate.lisp)
    #:import-trace #:say-module-at #:say-wide-name #:say-symbol-at #:say-words-around
    ;; dumps: the keys (loader/keys.lisp), an NSP's or XCI's program and its RomFS (loader/pfs.lisp, nca.lisp,
    ;; dump.lisp); *NCA-KEY* and *TIK-KEY* hold keys, which a save state leaves out
    #:host-nx-keys-path #:*ref-nx-keys-paths* #:*nca-key* #:*tik-key* #:dump-options #:dump-romfs-read
    #:*program-dump* #:*dump-romfs* #:*dump-romfs-size*
    #:*nro-romfs-off* #:*nro-romfs-size* #:*nro-path* #:*nro-path-len* #:nro-path-max
    #:*nro-sd-path* #:*nro-sd-path-len* #:nro-derive-sd-path
    ;; programs (loader/program.lisp)
    #:path-sep-p #:game-dir-len
    #:*nacp-bytes* #:*nacp-size* #:+nacp-max+ #:nacp-reset #:nacp-stage-set #:nacp-present-p
    #:nacp-u8 #:nacp-u32 #:nacp-u64
    #:program-load-nro #:program-load-exefs #:program-load-dump #:program-load-image #:program-game-dir
    #:program-set-mod #:program-add-mod #:program-add-mods-dir
    #:*mod-dir* #:*mod-dir-len* #:*mod-dirs* #:*mod-dir-offs* #:*mod-dir-lens* #:*mod-dir-count* #:+max-mod-dirs+
    #:ips-apply #:pchtxt-apply #:pchtxt-build-id #:mod-apply-patches
    #:*mod-build-id-0* #:*mod-build-id-1* #:*mod-build-id-2* #:*mod-build-id-3*
    #:*game-dir-len* #:*program-kind* #:+program-nro+ #:+program-exefs+ #:+program-dump+ #:*program-entry*
    ;; the SVC table (svcdef.lisp, <build>/gen/svc.lisp, svc.lisp)
    #:defsvc-types #:defsvc-decl #:*svc-types* #:*svc-decls* #:svc-decl #:svc-decl-by-name #:svc-arg
    #:svc-say-name #:svc-known-p #:svc-stub-p #:+svc-count+ #:*horizon-trace*
    #:*nvn-found* #:*nvn-zero* #:*nvn-said* #:nvn-lookups-say
    ;; a binary's launch on the kernel and its run, in a build with the kernel (kernel/boot.lisp)
    #:horizon-boot #:horizon-run #:horizon-clock #:horizon-threads #:horizon-summary #:*horizon-ran*))
