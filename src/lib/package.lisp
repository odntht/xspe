;;;; package.lisp - the LIB package: file formats, codecs and the pieces any machine may use.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :lib
  (:use :cl :core)
  (:export
    ;; status codes, the log, staging, guest bytes (util.lisp)
    #:fmt-ok #:fmt-e-io #:fmt-e-format #:fmt-e-nokey #:fmt-e-decrypt #:fmt-e-inflate #:fmt-e-space
    #:fmt-e-unsupported #:fmt-e-notfound #:fmt-error-known-p #:say-fmt-error #:*fmt-verbose* #:say #:say-on
    #:stage-base #:stage-size #:*stage-top* #:stage-reset #:stage-alloc #:stage-alloc-page
    #:path-name-start #:path-ends-ci #:path-has-suffix #:cstr-len #:guest-zero #:guest-move #:le16
    #:le32 #:bytes= #:put-literal #:upcase8 #:define-slot-cards #:bytes-ci=
    #:bytes-equal-ci #:put-table
    #:own-memory
    ;; EBCDIC code pages 037 and 1047 (ebcdic.lisp)
    #:ebcdic-latin1 #:latin1-ebcdic #:ebcdic1047-latin1 #:latin1-ebcdic1047
    ;; guest address arenas (arena.lisp)
    #:arena #:make-arena #:arena-p #:arena-base #:arena-shift #:arena-count #:arena-used-bytes #:arena-len #:arena-used
    #:arena-max-granules #:arena-size #:arena-reset #:arena-alloc #:arena-take #:arena-free #:arena-owns #:arena-holds
    #:arena-start
    ;; DWARF call frame information and LSDAs (cfi.lisp, XSPE_CFI: loaded where a reader of frames is)
    #:cfi-hdr-open #:cfi-hdr-fde #:cfi-fde #:cfi-rows #:cfi-row-at #:cfi-lsda-open #:cfi-call-site #:cfi-uleb #:cfi-sleb
    #:cfi-ptr #:*cfi-fde-count* #:*cfi-eh-frame* #:*cfi-fn* #:*cfi-lo* #:*cfi-hi* #:*cfi-lsda* #:*cfi-pers* #:*cfi-sp*
    #:*cfi-nrows* #:*cfi-row-pc* #:*cfi-row-reg* #:*cfi-row-off* #:*cfi-row-expr* #:*cfi-saved* #:*cfi-save-off*
    #:*cfi-max-off* #:*cfi-odd* #:*cfi-caf* #:*cfi-daf* #:*cfi-ra* #:*cfi-signal* #:*cfi-next*
    #:*lsda-cs* #:*lsda-cs-end* #:*lsda-start* #:*lsda-end* #:*lsda-pad* #:*lsda-action* #:*lsda-lp*
    ;; a machine's event slots (sched.lisp), its picture's hash and show (picture.lisp)
    #:define-event-slots #:run-until-frame-end #:run-frames #:run-slice #:rgb565-to-rgb888 #:define-picture-hash #:define-picture-show #:picture-frame-end
    #:*picture-hash-due* #:*picture-hash-made*
    #:picture-hash-rgba8-span #:picture-blit-rgba8 #:picture-blit-rgb565-rgba8 #:picture-blit-rgba5551-rgba8
    ;; arch-neutral periodic runtime profiling counters (prof.lisp)
    #:+prof-max-sites+ #:+prof-max-skip-reasons+ #:+prof-max-wait-callers+ #:+prof-max-phases+
    #:+prof-default-interval+ #:+prof-default-slow-ns+
    #:*prof-enabled* #:*prof-inited* #:*prof-frames* #:*prof-win-frames* #:*prof-frame-ns-n*
    #:*prof-frame-ns-sum* #:*prof-frame-ns-min* #:*prof-frame-ns-max*
    #:*prof-slow-frames* #:*prof-slow-thresh-ns* #:*prof-last-present-ns*
    #:*prof-finishes* #:*prof-finish-ns* #:*prof-finish-site-n* #:*prof-finish-site-ns*
    #:*prof-dispatches* #:*prof-dispatch-batches* #:*prof-dispatch-wait-ns* #:*prof-dispatch-skipped*
    #:*prof-uploads* #:*prof-upload-bytes*
    #:*prof-waits* #:*prof-wait-ns* #:*prof-wait-caller-n* #:*prof-wait-caller-ns*
    #:*prof-phase-n* #:*prof-phase-ns* #:*prof-phase-max-ns*
    #:prof-reset-window #:prof-reset #:prof-enable #:prof-init
    #:prof-record-finish #:prof-record-dispatch #:prof-record-dispatch-skip
    #:prof-record-upload #:prof-record-wait #:prof-record-phase
    #:with-prof-phase #:with-prof-phase-void
    #:prof-write-ms #:prof-report #:prof-present
    ;; structs in guest memory (gstruct.lisp)
    #:define-guest-struct #:guest-sizeof #:guest-offset #:guest-ref #:guest-set
    ;; host files, the console, the command line (hosts.lisp)
    #:host-file-enoent #:host-file-ebadf #:host-file-eio #:host-file-emfile
    #:*ref-host-files* #:*ref-host-handles* #:*ref-host-args* #:ref-octets #:ref-host-file-put
    #:ref-host-file-slurp #:ref-host-string #:ref-host-file
    #:media-mp3 #:media-atrac3 #:media-atrac3plus #:host-media-unbuilt #:host-media-unknown #:host-media-full
    #:host-media-invalid #:host-media-open #:host-media-open-config #:host-media-close #:host-media-put #:host-media-decode
    #:host-media-flush
    #:host-media-channels #:host-media-sample #:media-jpeg #:media-atrac9 #:media-aac #:media-h264 #:media-pixel-argb #:media-pixel-rgba
    #:host-media-input #:host-media-width #:host-media-height #:host-media-image
    #:media-pixel-rgb #:media-pixel-grey #:media-pixel-bgra #:media-pixel-rgb565
    #:host-media-components #:host-media-color #:media-close-all #:media-color-other
    #:media-color-grey #:media-color-ycbcr #:media-color-rgb
    ;; pure-Lisp media codecs and YUV->RGB conversion (src/lib/media/)
    #:+ml-none+ #:+ml-yuv420p+ #:+ml-yuv422p+ #:+ml-yuv444p+ #:+ml-yuv440p+ #:+ml-yuv411p+
    #:+ml-gray8+ #:+ml-nv12+ #:+ml-rgb24+ #:+ml-rgba+ #:+ml-s16+ #:+ml-s16p+
    #:+media-range-unknown+ #:+media-range-limited+ #:+media-range-full+
    #:+media-matrix-unknown+ #:+media-matrix-bt601+ #:+media-matrix-bt709+
    #:+media-matrix-bt2020+ #:+media-matrix-rgb+
    #:media-yuv-planes-to-guest #:media-yuv-convert-guest
    #:*jpeg-plane-y* #:*jpeg-plane-u* #:*jpeg-plane-v*
    #:*jpeg-w* #:*jpeg-h* #:*jpeg-ncomp* #:*jpeg-out-ypitch* #:*jpeg-out-cpitch*
    #:*jpeg-out-layout* #:*jpeg-out-color* #:jpeg-decode-frame
    #:*mp3-pcm* #:*mp3-out-ch* #:*mp3-out-rate* #:*mp3-out-samples* #:mp3-reset #:mp3-decode-frame
    #:*ml-aud-pcm* #:*ml-aud-ch* #:*ml-aud-rate* #:*ml-aud-samples*
    #:aac-reset #:aac-open-config #:aac-decode-frame
    #:atrac3-reset #:atrac3-open-config #:atrac3-decode-frame
    #:atrac3p-reset #:atrac3p-open-config #:atrac3p-decode-frame
    #:atrac9-reset #:atrac9-open-config #:atrac9-decode-frame
    #:vp8-reset #:vp8-decode-frame #:vp8-set-probs #:vp8-export-probs
    #:vp8-last-invisible-p #:vp8-set-nvdec-mode
    #:vp9-reset #:vp9-decode-frame #:vp9-set-probs #:vp9-export-probs
    #:vp9-set-nvdec-probs #:vp9-clear-nvdec-probs #:vp9-set-last-invisible
    #:vp9-last-invisible-p #:vp9-get-ref-slot #:vp9-set-nvdec-mode
    #:media-lisp-open #:media-lisp-open-config #:media-lisp-close #:media-lisp-put #:media-lisp-input
    #:media-lisp-decode #:media-lisp-flush #:media-lisp-channels #:media-lisp-sample
    #:media-lisp-width #:media-lisp-height #:media-lisp-components #:media-lisp-color #:media-lisp-image
    #:host-file-open #:host-asset-path #:host-file-size #:host-file-read #:host-file-close #:host-file-create #:host-file-write #:host-file-mkdir #:host-file-open-rw #:host-file-remove #:host-file-time #:host-file-replace #:host-write-bytes #:host-cpuid-ok #:host-cpuid #:host-xgetbv0 #:host-auxv-ok #:host-auxv-hwcap #:host-a64-features-from-hwcap #:host-a64-features #:host-cputopo-probe #:host-cputopo-count #:host-cputopo-field #:host-code-commit-kern #:host-code-epoch-kern #:host-code-run-mem #:host-code-run-spans #:host-crypto-features-ok-p #:host-arg #:host-program #:host-self-dir #:host-user-dir #:user-home #:user-settings #:host-file-exec-p #:host-exec-run #:child-slots #:host-child-start #:host-child-read #:host-child-end #:host-child-stop #:host-file-chmod-exec #:host-strtod #:arg-file-load #:arg-path
    ;; pads and the audio sink (hosts.lisp)
    #:host-pad-state #:pad-map #:audio-put #:host-pad-axes #:host-pointer #:host-key-event #:host-file-dirent #:host-file-dirent-size #:host-audio-block #:host-audio-period
    #:*ref-audio-blocks* #:*ref-audio-periods* #:*ref-audio-sum*
    ;; the abstract HID state (hid.lisp)
    #:hid-slots #:hid-axes #:hid-lx #:hid-ly #:hid-rx #:hid-ry #:hid-lt #:hid-rt
    #:host-hid-sample #:host-hid-devices #:host-hid-axis #:host-hid-key #:host-hid-stamp
    #:hid-gameport-axis #:hid-gameport-lo #:hid-gameport-hi
    #:*ref-hid-buttons* #:*ref-hid-connected* #:*ref-hid-axis* #:*ref-hid-keys* #:*ref-hid-samples*
    #:ref-hid-reset #:ref-hid-set
    #:*hid-controls* #:hid-control #:hid-cost #:hid-solve #:hid-assign
    #:defhid-pad #:hid-pad-map #:hid-pad-buttons #:hid-pad-axis #:hid-pad-buttons-spec #:hid-pad-buttons-expr
    ;; input paths (hidpath.lisp)
    #:host-kbd-byte #:host-kbd-feed #:*ref-kbd-bytes* #:*hid-sources* #:hid-host-delivers #:hid-input-host
    #:hid-script-layer-p #:hid-ops-price #:hid-ops-add #:hid-path-choose #:hid-path-report #:*hid-path-decisions*
    #:hid-path-forced #:hid-build-prop #:*hid-set1* #:hid-set1-inverse #:*hid-set1-replies* #:hid-set1-step #:hid-pad-kbd-table
    #:hid-pad-kbd-refusal #:hid-keypad-bits #:hid-pad-kbd-byte #:hid-pad-guest-bit
    ;; the audio state's output: the host's ring, AUDIO-PUT's stream (audout.lisp)
    #:host-audio-info #:host-audio-open #:host-audio-commit #:host-audio-played #:host-audio-wait #:aout-start #:aout-pos #:aout-synth-chip #:aout-synth-notes #:syn-release #:*ref-synth-chip* #:*ref-synth-log* #:host-synth-open #:host-synth-write #:host-synth-pending #:aout-dropped #:aout-rate #:aout-interp #:aout-rule #:aout-frame
    #:*ref-aout-rate* #:*ref-aout-interp* #:*ref-aout-native* #:*ref-aout-frames* #:*ref-aout-commits*
    #:*ref-aout-hash* #:*ref-aout-opened* #:*ref-aout-keep* #:*ref-aout-kept*
    #:*ref-aout-format* #:*ref-aout-card* #:*ref-aout-played* #:*ref-aout-waits*
    ;; AES (core/crypto/aes-modes.lisp)
    #:*aes-iv* #:aes-set-key #:aes-set-key-table #:aes-set-iv #:aes-set-iv-table #:aes-set-iv-zero
    #:aes-set-iv-sector #:aes-ecb-encrypt #:aes-ecb-decrypt #:aes-cbc-encrypt #:aes-cbc-decrypt
    #:aes-cbc-decrypt-sw #:aes-ctr #:aes-ctr-sw
    #:*aes-ctr-hw-kind* #:*aes-ctr-hw-tiers* #:*aes-ctr-hw-static* #:*aes-ctr-hw-req*
    #:*aes-ctr-hw-width* #:*aes-ctr-hw-pad* #:*aes-ctr-hw-bpv* #:*aes-ctr-hw-active*
    #:*aes-ctr-hw-tier-req* #:*aes-ctr-hw-tier-bpv* #:*aes-ctr-hw-checked* #:*aes-ctr-hw-ok*
    #:aes-ctr-hw-select #:aes-xts #:aes-xts-bits #:aes-xts-sw
    ;; CRC-32, CRC-32C, and GHASH (core/crypto/crc-modes.lisp)
    #:crc32-update #:crc32-update-sw #:crc32-sw
    #:crc32c #:crc32c-update #:crc32c-update-sw #:crc32c-sw #:crc32c-kernel
    #:ghash-set-key #:ghash-reset #:ghash-update #:ghash-update-sw #:ghash-finish #:ghash #:ghash-sw
    #:crc-hw-probe-caps #:crc-hw-dynamic-ok-p
    #:*crc-hw-static* #:*crc-hw-kind* #:*crc-hw-caps-probed* #:*crc-hw-caps*
    #:*crc32-hw-req* #:*crc32-hw-width* #:*crc32-hw-pad* #:*crc32-hw-len*
    #:*crc32c-hw-req* #:*crc32c-hw-width* #:*crc32c-hw-pad* #:*crc32c-hw-len*
    #:*ghash-hw-req* #:*ghash-hw-width* #:*ghash-hw-pad* #:*ghash-hw-len*
    #:*crc32-fold-rk* #:*crc32c-fold-rk* #:*ghash-hw-rk* #:*ghash-state*
    ;; SIMD Adler-32 (adlerhw.lisp)
    #:adler32-update #:adler32-update-sw #:adler-hw-probe-caps #:adler-hw-dynamic-ok-p
    #:*adler-hw-static* #:*adler-hw-kind* #:*adler-hw-caps-probed* #:*adler-hw-caps*
    #:*adler32-hw-req* #:*adler32-hw-width* #:*adler32-hw-pad* #:*adler32-hw-len* #:*adler32-hw-rk*
    ;; SIMD Decompression (decomphw.lisp)
    #:decomp-hw-probe-caps #:decomp-hw-dynamic-ok-p #:decomp-lz4-hw-run #:decomp-inf-hw-commit
    #:decomp-xxh64-hw-run #:decomp-zst-huf4x-hw-commit #:decomp-zst-seq-hw-commit
    #:*decomp-hw-static* #:*decomp-hw-kind* #:*decomp-hw-caps-probed* #:*decomp-hw-caps*
    #:*decomp-lz4-hw-req* #:*decomp-lz4-hw-pad* #:*decomp-lz4-hw-len*
    #:*decomp-inf-hw-req* #:*decomp-inf-hw-pad* #:*decomp-inf-hw-len*
    #:*decomp-xxh64-hw-req* #:*decomp-xxh64-hw-pad* #:*decomp-xxh64-hw-len*
    #:*decomp-zst-huf4x-hw-req* #:*decomp-zst-huf4x-hw-pad* #:*decomp-zst-huf4x-hw-len*
    #:*decomp-zst-seq-hw-req* #:*decomp-zst-seq-hw-pad* #:*decomp-zst-seq-hw-len*
    #:*decomp-lz4-tbl* #:*decomp-inf-tbl* #:*decomp-xxh64-tbl* #:*decomp-zst-hf-tbl* #:*decomp-zst-seq-tbl*
    #:*decomp-hw-state*
    ;; Stitched AES-GCM (core/crypto/aes-gcm.lisp)
    #:aes-gcm-encrypt #:aes-gcm-decrypt #:aes-gcm-encrypt-sw #:aes-gcm-decrypt-sw
    #:gcm-hw-probe-caps #:gcm-hw-dynamic-ok-p
    #:*gcm-hw-static* #:*gcm-hw-kind* #:*gcm-hw-req* #:*gcm-hw-width* #:*gcm-hw-pad* #:*gcm-hw-bpv*
    #:*gcm-hw-caps-probed* #:*gcm-hw-caps*
    #:*gcm128-enc-hw-len* #:*gcm128-dec-hw-len* #:*gcm256-enc-hw-len* #:*gcm256-dec-hw-len*
    ;; zlib and DEFLATE (inflate.lisp), Zstd (zstd.lisp), LZMA (lzma.lisp), FLAC (flac.lisp), CHD (chd.lisp)
    #:inflate #:adler32 #:crc32 #:zlib-inflate #:zlib-deflate #:deflate-fixed
    #:zstd-frame #:zbic-frame #:zstd-frame-wide #:zbic-frame-wide #:*zstd-used* #:xxh64 #:zstd-e-format #:zstd-e-space #:zstd-e-dict #:zstd-e-check
    #:lzma-decode #:lzma-decode-alone
    #:flac-decode #:*flac-consumed*
    #:+chd-codec-none+ #:+chd-codec-zlib+ #:+chd-codec-zstd+ #:+chd-codec-lzma+ #:+chd-codec-flac+
    #:+chd-codec-huff+ #:+chd-codec-cdzl+ #:+chd-codec-cdzs+ #:+chd-codec-cdlz+ #:+chd-codec-cdfl+
    #:+chd-cd-sector+ #:+chd-cd-subcode+ #:+chd-cd-frame+ #:+chd-cd-track-pad+
    #:+chd-tr-mode2-raw+ #:+chd-tr-mode1-raw+ #:+chd-tr-audio+ #:+chd-tr-mode1+ #:+chd-tr-mode2-form1+ #:+chd-tr-mode2-form2+
    #:*chd-handle* #:*chd-open* #:*chd-version* #:*chd-is-cd* #:*chd-hunks* #:*chd-hunkbytes* #:*chd-unitbytes*
    #:*chd-logicalbytes* #:*chd-tracks* #:*chd-total-frames*
    #:chd-crc16 #:chd-ecc-generate #:chd-probe-handle #:chd-open-handle #:chd-read-bytes #:chd-read-cd-frame
    #:chd-track-count #:chd-track-type #:chd-track-frames #:chd-track-pregap #:chd-track-chd-frame
    #:chd-track-lba-start #:chd-track-lba-index0 #:chd-track-pg-in-file
    ;; Hercules CKD images (cckd.lisp)
    #:+cckd-images+ #:+cckd-raw+ #:+cckd-comp+ #:+cckd-first+ #:cckd-open #:cckd-read-track #:cckd-null-track
    #:cckd-heads #:cckd-cyls #:cckd-trksize #:cckd-devtype #:cckd-kind #:cckd-tracks
    #:keyfile-stage #:keyfile-find #:keyfile-find-name #:keyfile-hex #:*keyfile-len* #:*keyfile-size* #:*keyfile-state*
    ;; PNG (png.lisp)
    #:png-parse #:png-raw-size #:png-decode #:png-crc #:*png-width* #:*png-height* #:*png-depth*
    #:*png-ctype* #:*png-interlace* #:*png-idat-size* #:*png-chunks-head* #:*png-chunks* #:*png-text*
    #:*png-unknown*
    ;; TrueType fonts (truetype.lisp)
    #:ttf #:make-ttf #:ttf-named #:ttf-open #:ttf-glyph #:ttf-advance #:ttf-pixels #:ttf-draw #:ttf-upem #:ttf-ascent #:ttf-descent
    #:ttf-gap #:*ttf-w* #:*ttf-h* #:*ttf-left* #:*ttf-top*
    ;; SHA-1, at compile time and run time (core/crypto/sha1.lisp)
    #:sha1-bytes #:string-octets #:sha1-hex
    #:*sha-hw-caps* #:sha-hw-init-caps #:sha-hw-caps-match-p
    #:*sha1-hw-kind* #:*sha1-hw-req* #:*sha1-hw-len* #:*sha1-hw-pad*
    #:sha1-init #:sha1-block #:sha1-block-sw #:sha1-blocks #:sha1-blocks-sw #:sha1-message #:sha1-message-sw
    ;; SHA-1 at run time, HMAC-SHA1, AES-CMAC (core/crypto/mac.lisp)
    #:sha1-start #:sha1-byte #:sha1-guest #:sha1-finish #:sha1-finish-guest #:sha1-set-state #:sha1-save-state
    #:*hmac-pad* #:hmac-sha1-start-pad #:hmac-sha1-start #:hmac-sha1-guest #:hmac-sha1-finish #:hmac-sha1 #:aes-cmac
    ;; SHA-256, at run time (core/crypto/sha256.lisp)
    #:*sha256-hw-kind* #:*sha256-hw-req* #:*sha256-hw-len* #:*sha256-hw-pad*
    #:sha256-init #:sha256-block #:sha256-block-sw #:sha256-blocks #:sha256-blocks-sw #:sha256-message #:sha256-message-sw
    ;; ELF64 (elf.lisp)
    #:elf-magic #:pt-load #:pt-tls #:et-exec #:em-ppc64 #:elf64-shdr-size #:elf64-ehdr #:elf64-phdr
    #:*elf-low* #:*elf-high* #:elf-check #:elf-phdr #:elf-load-segments
    #:elf64-sym-size #:sht-symtab #:sht-strtab #:shn-loreserve #:elf64-shdr #:elf64-sym #:*elf-symbols*
    #:*elf-symbol-count* #:*elf-names* #:*elf-names-size* #:elf-symtab
    ;; a program's vtable symbols checked and the RTTI reader fed (rttisym.lisp)
    #:define-rtti-symbols
    ;; WebAssembly modules (wasmmod.lisp)
    #:wasm-mod-parse #:wmod-u8 #:wmod-le #:wmod-leb #:wmod-bytes= #:*wmod-p* #:*wmod-end* #:*wmod-bad* #:wmod-magic
    #:wmod-no-max
    #:wmod-ix-version #:wmod-ix-ntypes #:wmod-ix-types #:wmod-ix-nimports #:wmod-ix-imports #:wmod-ix-nfuncs
    #:wmod-ix-funcs #:wmod-ix-ntables #:wmod-ix-tables #:wmod-ix-nmems #:wmod-ix-mems #:wmod-ix-nglobals
    #:wmod-ix-globals #:wmod-ix-nexports #:wmod-ix-exports #:wmod-ix-start #:wmod-ix-nelems #:wmod-ix-elems
    #:wmod-ix-ncode #:wmod-ix-code #:wmod-ix-ndata #:wmod-ix-data #:wmod-ix-ifuncs #:wmod-ix-itables
    #:wmod-ix-imems #:wmod-ix-iglobals #:wmod-ix-size #:wmod-type-size #:wmod-import-size #:wmod-i-module
    #:wmod-i-module-len #:wmod-i-name #:wmod-i-name-len #:wmod-i-kind #:wmod-i-d0 #:wmod-i-d1 #:wmod-i-d2
    #:wmod-table-size #:wmod-mem-size #:wmod-global-size #:wmod-export-size #:wmod-code-size
    #:wmod-func #:wmod-table #:wmod-mem #:wmod-global
    ;; Java class files (jclass.lisp)
    #:jclass-magic #:jclass-parse #:*jclass-end* #:jclass-cp-offset #:jclass-utf8= #:ju8 #:ju16 #:ju32
    #:jclass-ix-minor #:jclass-ix-major #:jclass-ix-cpcount #:jclass-ix-access #:jclass-ix-this #:jclass-ix-super
    #:jclass-ix-ninterfaces #:jclass-ix-interfaces #:jclass-ix-nfields #:jclass-ix-fields #:jclass-ix-nmethods
    #:jclass-ix-methods #:jclass-ix-cp #:jclass-ix-size #:jclass-field-size #:jclass-f-access #:jclass-f-name
    #:jclass-f-desc #:jclass-f-const #:jclass-method-size #:jclass-m-access #:jclass-m-name #:jclass-m-desc
    #:jclass-m-hascode #:jclass-m-maxstack #:jclass-m-maxlocals #:jclass-m-codelen #:jclass-m-code #:jclass-m-nxtab
    #:jclass-m-xtab #:jclass-m-smt #:jclass-m-smtlen
    ;; ISO 9660 (iso.lisp) and PARAM.SFO / PSF (psf.lisp)
    #:psf-magic #:psf-fmt-utf8-special #:psf-fmt-utf8 #:psf-fmt-int
    #:psf-check #:psf-count #:psf-entry-at #:psf-key #:psf-format #:psf-value #:psf-length #:psf-int
    #:psf-find #:psf-find-bounded #:psf-entry #:psf-entry-bounded #:psf-copy-string #:psf-say #:psf-build
    ;; the network state (net.lisp)
    #:+net-sockets+ #:+net-fail+ #:+net-mode-off+ #:+net-mode-loop+ #:+net-mode-lan+ #:+net-mode-host+ #:+net-off+ #:+net-loop+ #:+net-inet+
    #:+net-inet6+ #:+net-stream+ #:+net-dgram+ #:+net-raw+ #:+net-sol-socket+ #:+net-sol-ip+ #:+net-sol-tcp+
    #:+net-sol-ipv6+ #:+net-msg-peek+ #:+net-pollin+ #:+net-pollpri+ #:+net-pollout+ #:+net-pollerr+
    #:+net-pollhup+ #:+net-pollnval+ #:+net-opt-unknown+ #:+net-opt-int+ #:+net-opt-linger+ #:+net-opt-addr4+
    #:+net-opt-mreq+ #:+net-opt-mreq6+ #:+net-opt-rcvtimeo+ #:+net-opt-sndtimeo+ #:+net-opt-type+
    #:+net-opt-protocol+ #:+net-opt-domain+ #:+net-opt-acceptconn+ #:+net-opt-error+ #:+net-opt-noop+
    #:+net-poll-most+ #:*net-mode* #:*net-error* #:*net-changes* #:*net-opt-value* #:*net-opt-usec*
    #:*net-bind-a4* #:*net-family* #:*net-port* #:*net-sub* #:*net-a4* #:*net-a6-hi* #:*net-a6-lo* #:*net-flow* #:*net-scope*
    #:*net-poll-id* #:*net-poll-want* #:*net-poll-got* #:*net-poll-count*
    #:net-changed #:net-socket-p #:net-domain #:net-type #:net-proto #:net-nonblock #:net-set-nonblock
    #:net-rcvtimeo #:net-sndtimeo #:net-addr-none #:net-addr-v4 #:net-addr-v6 #:net-v4-mapped-p #:net-v4
    #:net-addr-any-p #:net-addr-loopback-p #:net-addr-multicast-p #:net-addr-broadcast-p #:net-addr-lan-p
    #:net-reset #:net-open #:net-close #:net-bind #:net-connect #:net-listen #:net-accept #:net-send #:net-recv
    #:net-shutdown #:net-name #:net-peer-name #:net-pending #:net-events #:net-opt-kind #:net-timeval
    #:net-setopt #:net-set-linger #:net-linger-secs #:net-set-timeo #:net-getopt #:net-poll-clear
    #:net-poll-add #:net-poll #:*net-raw-lost* #:net-raw-p
    ;; SWF containers (swf.lisp)
    #:swf-parse #:swf-tag-at #:*swf-end*
    #:swf-ix-ver #:swf-ix-comp #:swf-ix-flen #:swf-ix-body #:swf-ix-blen
    #:swf-ix-xmin #:swf-ix-xmax #:swf-ix-ymin #:swf-ix-ymax #:swf-ix-fps #:swf-ix-frames
    #:swf-ix-attrs #:swf-ix-bg #:swf-ix-has-bg #:swf-ix-avm1-ea #:swf-ix-avm1-len #:swf-ix-avm1-cnt
    #:swf-ix-abc-ea #:swf-ix-abc-len #:swf-ix-abc-flags #:swf-ix-abc-cnt
    #:swf-ix-sym-ea #:swf-ix-sym-len #:swf-ix-shows #:swf-ix-ntags #:swf-ix-tags #:swf-ix-size
    #:swf-tag-size #:swf-t-type #:swf-t-ea #:swf-t-len
    #:swf-tag-end #:swf-tag-show-frame #:swf-tag-set-bg #:swf-tag-do-action #:swf-tag-do-init-action
    #:swf-tag-file-attrs #:swf-tag-do-abc-old #:swf-tag-symbol-class #:swf-tag-do-abc
    ;; ABC bytecode files (abc.lisp)
    #:abc-parse #:abc-u30-at #:abc-s24 #:*abc-end* #:*abc-pos* #:*abc-err*
    #:abc-ix-minor #:abc-ix-major #:abc-ix-nint #:abc-ix-ints #:abc-ix-nuint #:abc-ix-uints
    #:abc-ix-ndbl #:abc-ix-dbls #:abc-ix-nstr #:abc-ix-strs #:abc-ix-nns #:abc-ix-nss
    #:abc-ix-nnsset #:abc-ix-nssets #:abc-ix-nmn #:abc-ix-mns #:abc-ix-nmethod #:abc-ix-methods
    #:abc-ix-nclass #:abc-ix-insts #:abc-ix-classes #:abc-ix-nscript #:abc-ix-scripts
    #:abc-ix-nbody #:abc-ix-bodies #:abc-ix-size
    #:abc-str-size #:abc-s-ea #:abc-s-len #:abc-ns-size #:abc-ns-kind #:abc-ns-name
    #:abc-mn-size #:abc-mn-kind #:abc-mn-d1 #:abc-mn-d2
    #:abc-mn-qname #:abc-mn-qnamea #:abc-mn-rtqname #:abc-mn-rtqnamea #:abc-mn-rtqnamel
    #:abc-mn-rtqnamela #:abc-mn-multiname #:abc-mn-multinamea #:abc-mn-multinamel
    #:abc-mn-multinamela #:abc-mn-typename
    #:abc-m-size #:abc-m-nparams #:abc-m-ret #:abc-m-name #:abc-m-flags #:abc-m-body #:abc-m-params
    #:abc-inst-size #:abc-i-name #:abc-i-super #:abc-i-flags #:abc-i-init #:abc-i-ntraits #:abc-i-traits
    #:abc-cls-size #:abc-c-init #:abc-c-ntraits #:abc-c-traits
    #:abc-scr-size #:abc-sc-init #:abc-sc-ntraits #:abc-sc-traits
    #:abc-body-size #:abc-b-method #:abc-b-maxstack #:abc-b-locals #:abc-b-initscope #:abc-b-maxscope
    #:abc-b-codelen #:abc-b-code #:abc-b-nexcs #:abc-b-excs
    ;; the loopback network (loopnet.lisp), the state's loop backend
    #:+loopnet-sockets+ #:+loopnet-stream+ #:+loopnet-dgram+ #:+loopnet-fail+ #:+loopnet-loopback+
    #:*loopnet-error* #:*loopnet-addr* #:*loopnet-port* #:*loopnet-changes* #:loopnet-reset #:loopnet-socket-p
    #:loopnet-type #:loopnet-open #:loopnet-bind #:loopnet-name #:loopnet-peer-name #:loopnet-listen
    #:loopnet-connect #:loopnet-accept #:loopnet-send #:loopnet-recv #:loopnet-shutdown #:loopnet-close
    #:loopnet-poll #:loopnet-pending
    ;; the host backend (nethost.lisp)
    #:+net-host+ #:*net-host-calls* #:net-host-p #:net-tick #:net-loaded
    #:net-iface #:*net-iface* #:+net-iface-size+
    ;; the names (netdns.lisp)
    #:+eai-again+ #:+eai-fail+ #:+eai-nodata+ #:+eai-noname+ #:+eai-service+
    #:+ai-passive+ #:+ai-canonname+ #:+ai-numerichost+ #:+net-names+ #:+net-name-max+
    #:*net-name* #:*net-name-len* #:*net-addrs* #:*net-naddr* #:net-resolve #:net-rname #:net-name-ipv4 #:define-net-bytes
    ;; ISO 9660 (iso.lisp)
    #:iso-sector #:*iso-raw-size* #:*iso-raw-skip* #:*iso-chd* #:*iso-chd-stride* #:*iso-handle* #:*iso-sectors* #:*iso-buf* #:*iso-root-lba* #:*iso-root-size*
    #:*iso-joliet-wanted* #:*iso-joliet*
    #:*iso-file-lba* #:*iso-file-size* #:*iso-file-mtime* #:*iso-file-dir* #:*iso-rec-size* #:*iso-rec-mtime*
    #:iso-read-raw #:iso-read #:iso-next-record #:iso-extents-size #:iso-find-in-dir #:iso-dirent #:iso-lookup
    #:iso-lookup-literal #:iso-attach #:iso-attach-chd #:iso-read-volume #:iso-volume-name-length
    ;; XDVDFS, the Xbox's discs (xdvdfs.lisp)
    #:xdvd-sector #:xdvd-attr-dir #:*xdvd-handle* #:*xdvd-root-lba* #:*xdvd-root-size* #:*xdvd-file-lba*
    #:*xdvd-file-size* #:*xdvd-file-attr* #:*xdvd-name* #:*xdvd-name-len* #:xdvd-attach #:xdvd-find
    #:xdvd-lookup #:xdvd-entry #:xdvd-read
    ;; the abstract window state (window.lisp)
    #:win-ring #:win-flags #:win-size #:win-pixels #:win-scale #:win-dpi #:win-refresh #:win-mode #:win-present
    #:win-resizes #:win-head #:win-host #:win-open #:win-focus #:win-minimised #:win-close #:win-offscreen
    #:win-cursor-hidden #:win-cursor-captured #:win-windowed #:win-fullscreen #:win-borderless #:win-fifo
    #:win-mailbox #:win-immediate #:win-ev-resize #:win-ev-close #:win-ev-focus #:win-ev-minimise #:win-ev-mode
    #:win-ev-scale #:win-ev-refresh #:win-want-mode #:win-want-present #:win-want-cursor #:win-want-fit
    #:win-stamp-close #:win-stamp-resize #:win-stamp-focus #:win-host-none #:win-host-sdl #:win-host-x11
    #:win-host-win #:win-host-android #:win-host-wayland #:win-host-lv2
    #:host-win-open #:host-win-close #:win-open-fullscreen #:win-open-scanout
    #:host-win-scanout-get #:host-win-scanout-info #:host-win-scanout-show #:host-win-scanout-release
    #:win-scanout-stride #:win-scanout-offset
    #:win-scanout-modifier #:win-scanout-size #:win-mod-linear #:win-mod-qcom-compressed
    #:host-win-pump #:host-win-now #:host-win-inject #:host-win-get #:host-win-stamp #:host-win-ring-kind #:host-win-ring-arg
    #:host-win-ring-ns #:host-win-want #:host-win-title
    #:*ref-wins* #:*ref-win-clock* #:*ref-win-titles* #:ref-win-reset #:win-get-windows
    #:*win-seen* #:*win-lost* #:*win-close-ns* #:*win-resize-ns* #:window-events
    ;; the text an on-screen keyboard answers in the player's place (swkbd.lisp)
    #:*ref-swkbd-text* #:host-swkbd-text #:utf16-put #:utf8-units #:utf16-cut
    ;; shared raw-presented mobile touch controller overlay (touch.lisp)
    #:touch-control-count #:touch-menu-bit #:make-touch-pad
    #:tp-mode #:tp-visible #:tp-buttons #:tp-prev #:tp-pressed #:tp-active
    #:touch-rect-x #:touch-rect-y #:touch-rect-w #:touch-rect-h #:touch-glyph-row
    #:touch-set-mode #:touch-button-bit #:touch-button-key #:touch-hit #:touch-update #:touch-pad-bits
    #:*kit-touch* #:kit-touch-set-mode #:kit-touch-mode #:kit-touch-visible-p #:kit-touch-active
    #:kit-touch-active-mask #:kit-touch-axis
    #:kit-touch-step #:kit-touch-poll #:kit-touch-pad-bits #:kit-pad-state
    #:touch-draw-rgba #:touch-draw-rgba-sized #:touch-overlay-put
    ;; a save file opened, read, and written whole (savefile.lisp)
    #:save-code-p #:save-file-open #:save-file-read #:file-write-whole #:save-file-tail #:save-file-waits
    #:save-file-tried #:save-file-flush #:save-files-last #:*save-file-last* #:save-file-close #:save-file-mkdir
    #:save-file-size #:define-cartridge-save #:save-file-rest #:save-file-max))
