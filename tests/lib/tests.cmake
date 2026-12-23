# SPDX-License-Identifier: GPL-3.0-or-later
# The media layer (src/lib/media.lisp, tools/ctil/resolute/media, through unix/media.c) against FFmpeg's own decoder
# and a known picture, the copies each path made counted, in a build with FFmpeg (XSPE_MEDIA_HOST=ffmpeg,
# cmake/ffmpeg.cmake).
if(TARGET FFmpeg::avcodec)
    add_executable(media_ffmpeg ${CMAKE_CURRENT_LIST_DIR}/media_ffmpeg.c
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix/media.c ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix/oss.c)
    target_compile_definitions(media_ffmpeg PRIVATE CTIL_PREFIX=${XSPE_PREFIX} CTIL_MEDIA_FFMPEG
        "CTIL_ENV_PREFIX=\"KIT_\"")
    target_include_directories(media_ffmpeg PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
    target_link_libraries(media_ffmpeg PRIVATE FFmpeg::avcodec FFmpeg::swscale)
    add_test(NAME media_ffmpeg COMMAND media_ffmpeg)
endif()
# the none back end (XSPE_MEDIA_HOST=none) in every build: each open unbuilt, linked without FFmpeg
add_executable(media_none ${CMAKE_CURRENT_LIST_DIR}/media_none.c
    ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix/media.c)
target_compile_definitions(media_none PRIVATE CTIL_PREFIX=${XSPE_PREFIX} "CTIL_ENV_PREFIX=\"KIT_\"")
target_include_directories(media_none PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
    ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
add_test(NAME media_none COMMAND media_none)
# Pure-Lisp media backend (XSPE_MEDIA_HOST=lisp, src/lib/media/{yuv,jpeg,mp3,backend}.lisp): YUV/NV12/Grey ->
# MEDIA-PIXEL-* across BT.601/709/2020 and full/limited range, real 16x8 JPEG decode, real 3-frame stereo MP3
# decode, interleaved multi-stream staging, and refusals; evaluated and lowered with zero FFmpeg.
set(lib_media_lisp ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/media_lisp.lisp)
xspe_eval_test(lib_media_lisp ${lib_media_lisp} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_media_lisp lib_media_lisp ${lib_media_lisp})
# Pure-Lisp VP8 and VP9 video decoders (src/lib/media/{vidsp,vp8,vp9,backend}.lisp): 0-LSB bit-exact Y/U/V
# hashes against reference decoders (VP8 40x24 3-frame, VP9 32x32 + NVDEC SNXV + show_existing_frame,
# VP9 66x66 10-frame conformance + superframe), configurable prob tables, last_invisible, and refusals.
set(lib_media_vp ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/media_vp.lisp)
xspe_eval_test(lib_media_vp ${lib_media_vp} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_media_vp lib_media_vp ${lib_media_vp})
# The loopback network (src/lib/loopnet.lisp): streams and datagrams on 127.0.0.1, the ring's limit, a close, a
# shutdown, a full backlog and each refusal, evaluated and lowered (both print the same).
set(lib_loopnet ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/loopnet.lisp)
xspe_eval_test(lib_loopnet ${lib_loopnet} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_loopnet lib_loopnet ${lib_loopnet})
# XTS-AES-128 (src/core/crypto/aes-modes.lisp), the tweak little- and big-endian, and a whole message's SHA-256 (sha256.lisp)
# against known answers, evaluated and lowered (both print the same)
set(lib_cipher ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/cipher.lisp)
xspe_eval_test(lib_cipher ${lib_cipher} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_cipher lib_cipher ${lib_cipher})
# Lowered native SIMD Adler-32 execution (core:adler-plan -> <build>/gen/adlerhwpl.lisp): runs the emitted
# host DEFINSN SIMD kernel on the host CPU and verifies bit-exactness against adler32-update-sw across
# RFC 1950 vectors, 0..512B, NMAX all-0xFF overflow stress, unaligned offsets, 2 MiB, and zlib round-trip.
include(${PROJECT_SOURCE_DIR}/cmake/adlerhw.cmake)
if(XSPE_ADLERHW_PLANS)
    set(lib_adlerhw_files ${XSPE_CORE} ${XSPE_LIB})
    set(_adler_at -1)
    set(_adler_idx 0)
    foreach(_f IN LISTS lib_adlerhw_files)
        if(_f MATCHES "/lib/adlerhw\\.lisp$")
            set(_adler_at ${_adler_idx})
            break()
        endif()
        math(EXPR _adler_idx "${_adler_idx} + 1")
    endforeach()
    if(_adler_at GREATER_EQUAL 0)
        list(INSERT lib_adlerhw_files ${_adler_at} ${XSPE_ADLERHW_PLANS})
    endif()
    xspe_lower_run(lower_lib_adlerhw lib_adlerhw NO_ECL ${lib_adlerhw_files} ${CMAKE_CURRENT_LIST_DIR}/adlerhw_run.lisp)
endif()
# Lowered native hardware AES-CTR execution (core:aes-counter-plan -> <build>/gen/aesctrpl.lisp): runs the emitted
# host DEFINSN kernel on the host CPU and verifies bit-exactness against software aes-ctr-sw across AES-128/192/256,
# unaligned/partial buffers, 32/64/128-bit counter wraparound, sequential IV continuity, and runtime feature fallback.
include(${PROJECT_SOURCE_DIR}/cmake/aesctr.cmake)
if(XSPE_AESCTR_PLANS)
    set(lib_aesctr_hw_files ${XSPE_CORE} ${XSPE_LIB})
    set(_aes_at -1)
    set(_aes_idx 0)
    foreach(_f IN LISTS lib_aesctr_hw_files)
        if(_f MATCHES "/core/crypto/aes-modes\\.lisp$")
            set(_aes_at ${_aes_idx})
            break()
        endif()
        math(EXPR _aes_idx "${_aes_idx} + 1")
    endforeach()
    if(_aes_at GREATER_EQUAL 0)
        set(lib_aesctr_hw_dyn_files ${lib_aesctr_hw_files})
        list(INSERT lib_aesctr_hw_files ${_aes_at} ${XSPE_AESCTR_PLANS})
        list(INSERT lib_aesctr_hw_dyn_files ${_aes_at} ${XSPE_AESCTR_PLANS_DYN})
    endif()
    xspe_lower_run(lower_lib_aesctr_hw lib_aesctr_hw NO_ECL ${lib_aesctr_hw_files} ${CMAKE_CURRENT_LIST_DIR}/aesctr_hw_run.lisp)
    xspe_lower_run(lower_lib_aesctr_dyn lib_aesctr_hw GOLDEN ${XSPE_GOLDEN_DIR}/lower_lib_aesctr_hw.out NO_ECL ${lib_aesctr_hw_dyn_files} ${CMAKE_CURRENT_LIST_DIR}/aesctr_hw_run.lisp)
endif()
# Lowered native stitched single-pass AES-GCM execution (core:aes-gcm-plan -> <build>/gen/aesgcmpl.lisp):
# runs the emitted host DEFINSN stitched kernels and verifies bit-exactness against NIST SP 800-38D vectors
# and software AES-GCM across 0..540B, unaligned offsets, 2 MiB + odd tail, AAD, non-96b IV, and tamper checks.
include(${PROJECT_SOURCE_DIR}/cmake/aesgcm.cmake)
include(${PROJECT_SOURCE_DIR}/cmake/crchw.cmake)
if(XSPE_AESGCM_PLANS)
    set(lib_aesgcm_files ${XSPE_CORE} ${XSPE_LIB})
    if(XSPE_CRCHW_PLANS)
        set(_crc_at -1)
        set(_crc_idx 0)
        foreach(_f IN LISTS lib_aesgcm_files)
            if(_f MATCHES "/core/crypto/crc-modes\\.lisp$")
                set(_crc_at ${_crc_idx})
                break()
            endif()
            math(EXPR _crc_idx "${_crc_idx} + 1")
        endforeach()
        if(_crc_at GREATER_EQUAL 0)
            list(INSERT lib_aesgcm_files ${_crc_at} ${XSPE_CRCHW_PLANS})
        endif()
    endif()
    set(_gcm_at -1)
    set(_gcm_idx 0)
    foreach(_f IN LISTS lib_aesgcm_files)
        if(_f MATCHES "/core/crypto/aes-gcm\\.lisp$")
            set(_gcm_at ${_gcm_idx})
            break()
        endif()
        math(EXPR _gcm_idx "${_gcm_idx} + 1")
    endforeach()
    if(_gcm_at GREATER_EQUAL 0)
        list(INSERT lib_aesgcm_files ${_gcm_at} ${XSPE_AESGCM_PLANS})
    endif()
    xspe_lower_run(lower_lib_aesgcm lib_aesgcm NO_ECL ${lib_aesgcm_files} ${CMAKE_CURRENT_LIST_DIR}/aesgcm_run.lisp)
endif()
# Lowered native hardware CRC-32 / CRC-32C / GHASH execution (core:crc-plan / core:ghash-plan ->
# <build>/gen/crchwpl.lisp): runs the emitted host DEFINSN kernels and verifies bit-exactness against
# software slicing-by-8 and 4-bit Shoup across known vectors, 0..255B, unaligned offsets, 2 MiB, and chaining.
include(${PROJECT_SOURCE_DIR}/cmake/crchw.cmake)
if(XSPE_CRCHW_PLANS)
    set(lib_crchw_files ${XSPE_CORE} ${XSPE_LIB})
    set(_crc_at -1)
    set(_crc_idx 0)
    foreach(_f IN LISTS lib_crchw_files)
        if(_f MATCHES "/core/crypto/crc-modes\\.lisp$")
            set(_crc_at ${_crc_idx})
            break()
        endif()
        math(EXPR _crc_idx "${_crc_idx} + 1")
    endforeach()
    if(_crc_at GREATER_EQUAL 0)
        list(INSERT lib_crchw_files ${_crc_at} ${XSPE_CRCHW_PLANS})
    endif()
    xspe_lower_run(lower_lib_crchw lib_crchw NO_ECL ${lib_crchw_files} ${CMAKE_CURRENT_LIST_DIR}/crchw_run.lisp)
endif()
# Lowered native SIMD LZ4 & Inflate decompression execution (core:decomp-plan -> <build>/gen/decomphwpl.lisp):
# runs the emitted host DEFINSN kernels via host-code-run-spans and verifies bit-exactness, strict zero-overrun
# canary safety, offsets 1..64, long literals/matches, corrupt refusals, and 1 MiB zlib round-trip.
include(${PROJECT_SOURCE_DIR}/cmake/decomphw.cmake)
if(XSPE_DECOMPHW_PLANS)
    set(lib_decomphw_files ${XSPE_CORE} ${XSPE_LIB})
    if(XSPE_ADLERHW_PLANS)
        set(_dhw_adler_at -1)
        set(_dhw_idx 0)
        foreach(_f IN LISTS lib_decomphw_files)
            if(_f MATCHES "/lib/adlerhw\\.lisp$")
                set(_dhw_adler_at ${_dhw_idx})
                break()
            endif()
            math(EXPR _dhw_idx "${_dhw_idx} + 1")
        endforeach()
        if(_dhw_adler_at GREATER_EQUAL 0)
            list(INSERT lib_decomphw_files ${_dhw_adler_at} ${XSPE_ADLERHW_PLANS})
        endif()
    endif()
    set(_dhw_at -1)
    set(_dhw_idx 0)
    foreach(_f IN LISTS lib_decomphw_files)
        if(_f MATCHES "/lib/decomphw\\.lisp$")
            set(_dhw_at ${_dhw_idx})
            break()
        endif()
        math(EXPR _dhw_idx "${_dhw_idx} + 1")
    endforeach()
    if(_dhw_at GREATER_EQUAL 0)
        list(INSERT lib_decomphw_files ${_dhw_at} ${XSPE_DECOMPHW_PLANS})
    endif()
    xspe_lower_run(lower_lib_decomphw lib_decomphw NO_ECL ${lib_decomphw_files} ${CMAKE_CURRENT_LIST_DIR}/decomphw_run.lisp)
endif()
# Lowered native hardware SHA-256 and SHA-1 execution (core:sha256-block-plan / sha1-block-plan ->
# <build>/gen/shahwpl.lisp): runs the emitted host DEFINSN kernels on the host CPU and verifies bit-exactness
# against NIST FIPS 180-4 vectors and software fallbacks across boundary lengths, unaligned offsets, and 2 MiB streaming.
include(${PROJECT_SOURCE_DIR}/cmake/shahw.cmake)
if(XSPE_SHAHW_PLANS)
    set(lib_shahw_files ${XSPE_CORE} ${XSPE_BUILD_MODEL_LISP} ${XSPE_LIB})
    set(_sha_at -1)
    set(_sha_idx 0)
    foreach(_f IN LISTS lib_shahw_files)
        if(_f MATCHES "/core/crypto/sha1\\.lisp$")
            set(_sha_at ${_sha_idx})
            break()
        endif()
        math(EXPR _sha_idx "${_sha_idx} + 1")
    endforeach()
    if(_sha_at GREATER_EQUAL 0)
        list(INSERT lib_shahw_files ${_sha_at} ${XSPE_SHAHW_PLANS})
    endif()
    xspe_lower_run(lower_lib_shahw lib_shahw NO_ECL ${lib_shahw_files} ${CMAKE_CURRENT_LIST_DIR}/shahw_run.lisp)
endif()
# The FidelityFX upscaler's CPU passes (src/lib/fxup.lisp, the Xbox HLE's generic dispatch) on hand-built images: a
# 1x1 and a flat 2x2 upscale with a jitter, RCAS of a flat image and at sharpness 0, FNV-1a; evaluated and lowered
# (both print the same)
set(lib_fxup ${XSPE_CORE} ${XSPE_LIB} ${PROJECT_SOURCE_DIR}/src/lib/fxup.lisp ${CMAKE_CURRENT_LIST_DIR}/fxup.lisp)
xspe_eval_test(lib_fxup ${lib_fxup} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_fxup lib_fxup ${lib_fxup})
# The Zstandard decoder (src/lib/zstd.lisp) on frames of zstd 1.5.7 and frames written by hand (each frame's size
# and SHA-256 held to its content's), XXH64 against xxh64sum's answers, and its refusals; evaluated and lowered
# (both print the same)
set(lib_zstd ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/zstd.lisp)
xspe_eval_test(lib_zstd ${lib_zstd} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_zstd lib_zstd ${lib_zstd})
# Children beside the program (src/lib/hosts.lisp, host-child-start and on): what two print at once, their ends, one that
# is stopped with what it started, and one that does not start. Lowered alone: the reference has no children. On Windows
# the shell is the one of a Git or an MSYS2 that is there
find_program(XSPE_TEST_SH sh PATHS "C:/Program Files/Git/usr/bin")
if(XSPE_TEST_SH)
    xspe_lower_run(lower_lib_child lib_child ${XSPE_CORE} ${XSPE_LIB}
        ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp
        ${CMAKE_CURRENT_LIST_DIR}/child.lisp NO_ECL ARGS ${XSPE_TEST_SH})
endif()
# A child whose path and words have letters outside ASCII: this program again, copied into a folder of such a name
xspe_lower_run(lower_lib_childwords lib_childwords ${XSPE_CORE} ${XSPE_LIB}
    ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/childwords.lisp NO_ECL)
# The keys-file reader every machine's keys files go through (src/lib/keyfile.lisp): a key found by its name in a
# made-up text, the names' and the values' forms it takes and refuses; evaluated and lowered (both print the same)
set(lib_keyfile ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/keyfile.lisp)
xspe_eval_test(lib_keyfile ${lib_keyfile} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_keyfile lib_keyfile ${lib_keyfile})
# The TrueType reader (src/lib/truetype.lisp) on a font the test makes: characters to glyphs, widths, and pictures whose
# coverage is told by hand; what it refuses, and a file cut short; evaluated and lowered (both print the same)
set(lib_truetype ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/truetype.lisp)
xspe_eval_test(lib_truetype ${lib_truetype} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_truetype lib_truetype ${lib_truetype})
# Decompression edge-case suite (inflate, adler32, zstd flat/wide, gdeflate): overlapping distances 1..7,
# non-overlapping 8..64, multi-block bit-buffer rewind, deep 14-bit Huffman slow path, canaries and refusals.
set(lib_decomp_edge ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/decomp_edge.lisp)
xspe_eval_test(lib_decomp_edge ${lib_decomp_edge} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_decomp_edge lib_decomp_edge ${lib_decomp_edge})
# EBCDIC code page 037 and Latin-1 (src/lib/ebcdic.lisp): the tables against each other and characters of the code
# page; evaluated and lowered (both print the same)
set(lib_ebcdic ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/ebcdic.lisp)
xspe_eval_test(lib_ebcdic ${lib_ebcdic} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_ebcdic lib_ebcdic ${lib_ebcdic})
# lib's DEFLATE compression (src/lib/deflate.lisp): inputs compressed and inflated back by lib's own inflate, from
# nothing to 64 KiB, literals, overlapping and far matches, and a room too small; evaluated and lowered
set(lib_deflate ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/deflate.lisp)
xspe_eval_test(lib_deflate ${lib_deflate} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_deflate lib_deflate ${lib_deflate})
# lib's GDeflate tile decoder (src/lib/gdeflate.lisp): tile streams built here by an encoder that follows the reader's
# lane order (one stored block, two tiles of stored blocks, a fixed block with a deferred match) and three refusals
# (a magic, a truncated header, a room too small); evaluated and lowered (both print the same)
set(lib_gdeflate ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/gdeflate.lisp)
xspe_eval_test(lib_gdeflate ${lib_gdeflate} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_gdeflate lib_gdeflate ${lib_gdeflate})
# Guest memory bulk helpers (src/lib/util.lisp): guest-zero across 0..4 MiB with unaligned offsets and canaries,
# guest-move across 8x8 unaligned pairs and forward/backward overlaps (shifts 1..64), le16/le32, SWAR cstr-len
# (lowered: also before a page with no memory), upcase8/bytes-equal-ci, path-name-start, and stage-alloc; evaluated and lowered (both print the same).
set(lib_guestmem ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/guestmem.lisp)
xspe_eval_test(lib_guestmem ${lib_guestmem} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_guestmem lib_guestmem ${lib_guestmem})
# the Mii (src/lib/mii/db.lisp): the database's first Mii in the 3DS's form, held field by field to 3dbrew's table
# and its CRC-16 to one computed bit by bit, a Mii already in the 3DS's colours kept as it is; evaluated and lowered
set(lib_mii ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MII} ${CMAKE_CURRENT_LIST_DIR}/mii/db.lisp)
xspe_eval_test(lib_mii ${lib_mii} ${CMAKE_CURRENT_LIST_DIR}/mii/run.lisp)
xspe_lower_run(lower_lib_mii lib_mii ${lib_mii})
# the MiiModel's six files (src/lib/mii/file.lisp) against the layout the SDK reads: the console's part list, each
# part's stream inflated, the textures' sizes and the shapes' attributes; lowered only (evaluated, minutes)
xspe_lower_run(lower_lib_miimodel lib_miimodel ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MII} ${CMAKE_CURRENT_LIST_DIR}/mii/model.lisp)
# the 3DS's Mii data archive (src/lib/mii/cfl.lisp) read back as the face library's layout says: its RomFS, the
# sections, items, meshes and textures; lowered only
xspe_lower_run(lower_lib_miicfl lib_miicfl ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MII} ${CMAKE_CURRENT_LIST_DIR}/mii/cfl.lisp)
# Host files written (src/lib/hosts.lisp's HOST-FILE-CREATE and HOST-FILE-WRITE): at offsets, past the end, read
# back, made again, and the refusals; evaluated (the reference store) and lowered (the unix resolute, a real file)
set(lib_hostfile ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/hostfile.lisp)
xspe_eval_test(lib_hostfile ${lib_hostfile} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_hostfile lib_hostfile ${lib_hostfile})
# the unix resolute's fs errors said: a root it cannot make (and its mounts), and a host errno no guest code has
xspe_lower_run(lower_lib_fsroot lib_fsroot NO_ECL ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/fsroot.lisp
    ARGS --fs-root /dev/null/xspe-root)
xspe_lower_run(lower_lib_fslong lib_fslong NO_ECL ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/fslong.lisp
    ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/fslong)
# The XDVDFS reader (src/lib/xdvdfs.lisp) on an XISO the test makes: lookups by name and path, the refusals, the
# preorder walk, the reads, an image that is not one.
xspe_eval_test(lib_xdvdfs ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/xdvdfs.lisp)
# the Opus decoder's own (src/lib/opus)
include(${CMAKE_CURRENT_LIST_DIR}/opus/tests.cmake)
# The network state (src/lib/net.lisp) on its loop backend: the refusals of an open, streams on 127.0.0.1 and ::1,
# datagrams with their sender, the options and their kinds, the timeval checks, the poll set, the address classes,
# every id taken; evaluated and lowered (both print the same). On `off': each open is ENETDOWN.
set(lib_net ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/net.lisp)
xspe_eval_test(lib_net ${lib_net} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_net lib_net ${lib_net})
xspe_eval_test(lib_net_off ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/netoff.lisp ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
# The host backend's glue (src/lib/nethost.lisp) in a build with net-host (netbld.lisp, right after core), on the
# reference bodies of its HOST-NET- functions (the loopback stack): the addresses in and out, IPv4 and IPv6, the
# tick and what it wakes, lan's reach, what is said once, the reset of each host socket at a state's load
# The unified Lisp host sockets layer (src/hostisa/netbody.lisp) on the host's 127.0.0.1 and ::1 alone, in a
# build with the host's network: datagrams, a stream, a refused connect, the poll, the errors, and the host's interface
if(XSPE_NET_HOST_ON)
    include(${PROJECT_SOURCE_DIR}/cmake/hostos.cmake)
    set(lib_nh_lisp ${XSPE_CORE} ${XSPE_LIB} ${PROJECT_SOURCE_DIR}/src/hostisa/body.lisp)
    if(WIN32)
        set(_nh_mode wsapoll)
        set(_nh_res win32)
    else()
        set(_nh_mode sockets)
        set(_nh_res unix)
    endif()
    set(_nh_hostos ${CMAKE_CURRENT_BINARY_DIR}/nethost_${_nh_mode}_hostos.lisp)
    xspe_write_hostos(${_nh_hostos} "${_nh_mode}")
    set(_nh_c ${CMAKE_CURRENT_BINARY_DIR}/nethost_${_nh_mode}.c)
    add_custom_command(OUTPUT ${_nh_c}
        COMMAND $<TARGET_FILE:ctil> --emit ${_nh_c} -R ${_nh_res} --prefix ${XSPE_PREFIX}
            ${lib_nh_lisp} ${_nh_hostos} ${PROJECT_SOURCE_DIR}/src/hostisa/netbody.lisp
            ${CMAKE_CURRENT_LIST_DIR}/nethost_entry.lisp
        DEPENDS ctil ${lib_nh_lisp} ${_nh_hostos} ${PROJECT_SOURCE_DIR}/src/hostisa/netbody.lisp
            ${CMAKE_CURRENT_LIST_DIR}/nethost_entry.lisp
        COMMENT "ctil: lowering Lisp host sockets (${_nh_mode}) for lib_net_host"
        VERBATIM)
    add_executable(lib_net_host ${CMAKE_CURRENT_LIST_DIR}/nethost.c ${_nh_c})
    if(WIN32)
        target_link_libraries(lib_net_host PRIVATE ws2_32 iphlpapi)
    endif()
    target_compile_definitions(lib_net_host PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
    target_include_directories(lib_net_host PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32)
    add_test(NAME lib_net_host COMMAND lib_net_host)
    set_tests_properties(lib_net_host PROPERTIES TIMEOUT 60)
    # the same checks on netbody.lisp's io_uring_raw poll when this host can run it
    if(NOT WIN32)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND (NOT DEFINED XSPE_HOST_AVAIL_XSPE_NET_HOST_io_uring_raw
                OR XSPE_HOST_AVAIL_XSPE_NET_HOST_io_uring_raw))
            set(_nh_u_hostos ${CMAKE_CURRENT_BINARY_DIR}/nethost_uring_hostos.lisp)
            xspe_write_hostos(${_nh_u_hostos} "io_uring_raw")
            set(_nh_u_c ${CMAKE_CURRENT_BINARY_DIR}/nethost_uring.c)
            add_custom_command(OUTPUT ${_nh_u_c}
                COMMAND $<TARGET_FILE:ctil> --emit ${_nh_u_c} -R unix --prefix ${XSPE_PREFIX}
                    ${lib_nh_lisp} ${_nh_u_hostos} ${PROJECT_SOURCE_DIR}/src/hostisa/netbody.lisp
                    ${CMAKE_CURRENT_LIST_DIR}/nethost_entry.lisp
                DEPENDS ctil ${lib_nh_lisp} ${_nh_u_hostos} ${PROJECT_SOURCE_DIR}/src/hostisa/netbody.lisp
                    ${CMAKE_CURRENT_LIST_DIR}/nethost_entry.lisp
                COMMENT "ctil: lowering Lisp host sockets (io_uring_raw) for lib_net_host_io_uring_raw"
                VERBATIM)
            add_executable(lib_net_host_io_uring_raw ${CMAKE_CURRENT_LIST_DIR}/nethost.c ${_nh_u_c})
            target_compile_definitions(lib_net_host_io_uring_raw PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
            target_include_directories(lib_net_host_io_uring_raw PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
                ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
            add_test(NAME lib_net_host_io_uring_raw COMMAND lib_net_host_io_uring_raw)
            set_tests_properties(lib_net_host_io_uring_raw PROPERTIES TIMEOUT 60)
        endif()
    endif()
endif()
# The file host's reads (tools/ctil/resolute/unix/filerd.h) in each form that this host can run: pread, mmap, and
# io_uring by its raw system calls (XSPE_FILE_HOST's rows, each available or not as configure found it)
if(NOT WIN32 AND XSPE_PLATFORM STREQUAL "unix")
    foreach(fh pread mmap io_uring_raw)
        if(NOT fh MATCHES "^io_uring" OR (CMAKE_SYSTEM_NAME STREQUAL "Linux" AND (NOT DEFINED
                XSPE_HOST_AVAIL_XSPE_FILE_HOST_${fh} OR XSPE_HOST_AVAIL_XSPE_FILE_HOST_${fh})))
            string(TOUPPER ${fh} fh_u)
            add_executable(lib_filerd_${fh} ${CMAKE_CURRENT_LIST_DIR}/filerd.c)
            target_compile_definitions(lib_filerd_${fh} PRIVATE CTIL_FILE_${fh_u})
            target_include_directories(lib_filerd_${fh} PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
            # a folder each: they write files of the same names, and run at the same time
            file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/filerd_${fh})
            add_test(NAME lib_filerd_${fh} COMMAND lib_filerd_${fh} ${CMAKE_CURRENT_BINARY_DIR}/filerd_${fh})
            set_tests_properties(lib_filerd_${fh} PROPERTIES TIMEOUT 30)
        endif()
    endforeach()
endif()
# Zero-copy COW mapping under CTIL_FILE_MMAP (unix/filerd.h on Unix, win32/filerd.h on Windows)
if(WIN32 OR XSPE_PLATFORM STREQUAL "unix")
    add_executable(lib_filerd_cow ${CMAKE_CURRENT_LIST_DIR}/filerd_cow.c)
    target_compile_definitions(lib_filerd_cow PRIVATE CTIL_FILE_MMAP)
    if(WIN32)
        target_include_directories(lib_filerd_cow PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32)
    else()
        target_include_directories(lib_filerd_cow PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
    endif()
    add_test(NAME lib_filerd_cow COMMAND lib_filerd_cow ${CMAKE_CURRENT_BINARY_DIR})
    set_tests_properties(lib_filerd_cow PROPERTIES TIMEOUT 30)
    # Lazy fault-handler page-transform & OS-evictable pages (tools/ctil/resolute/common/filerd_xform.h)
    add_executable(lib_filerd_xform ${CMAKE_CURRENT_LIST_DIR}/filerd_xform.c)
    target_include_directories(lib_filerd_xform PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    add_test(NAME lib_filerd_xform COMMAND lib_filerd_xform ${CMAKE_CURRENT_BINARY_DIR})
    set_tests_properties(lib_filerd_xform PROPERTIES TIMEOUT 30)
    # OS dirty-page tracking: Win32 GetWriteWatch + portable Unix fallback (tools/ctil/resolute/common/writewatch.h)
    add_executable(lib_writewatch ${CMAKE_CURRENT_LIST_DIR}/writewatch.c)
    target_include_directories(lib_writewatch PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    add_test(NAME lib_writewatch COMMAND lib_writewatch)
    set_tests_properties(lib_writewatch PROPERTIES TIMEOUT 30)
endif()
xspe_eval_test(lib_net_ref ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/netbld.lisp ${XSPE_LIB}
    ${CMAKE_CURRENT_LIST_DIR}/netref.lisp ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
# the flattened devicetree's own (src/lib/fdt, tools/fdt)
include(${CMAKE_CURRENT_LIST_DIR}/fdt/tests.cmake)
# ACPI tables and AML (src/lib/acpi), and the tools of tools/acpi
include(${CMAKE_CURRENT_LIST_DIR}/acpi/tests.cmake)
# The audio state's ring (src/lib/audout.lisp) in each sample format the host may choose (s16le, s16be, s8, u8),
# each sample checked against its rule; a host that paces the machine (a card) waited for, nothing dropped
xspe_eval_test(lib_audout ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/audout.lisp)
# the same in a build whose host keeps the ring itself (audio-store: each frame by HOST-AUDIO-STORE into the period
# HOST-AUDIO-BEGIN took), in a build with no wait (audio-free, XSPE_AUDIO_PACE=free), and in a build with no device
# host (audio-none, XSPE_AUDIO_HOST=none, which still opens --audio-out's file): the build model first
foreach(b store free none)
    xspe_eval_test(lib_audout_${b} ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/aud${b}.lisp ${XSPE_LIB}
        ${CMAKE_CURRENT_LIST_DIR}/audout.lisp)
endforeach()
# what a test of a guest pad's solve loads after the machine (tests/lib/hidprove.lisp: the prover, then
# HID-CHECK-PAD); lib's tests come before every machine's. The prover comes with all of isel's core, never from a
# list of its own: PROVE-SAME calls the matcher's SIMP, and what else it calls is isel's to say
set(XSPE_HID_PROVE ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/hidprove.lisp)
# a handheld's one player holds any of the host's pads, and a machine of several players does not mix them (hidone.c)
foreach(one 0 1)
    add_executable(hid_players_${one} ${CMAKE_CURRENT_LIST_DIR}/hidone.c)
    target_compile_definitions(hid_players_${one} PRIVATE CTIL_INPUT_EXTERN)
    if(one)
        target_compile_definitions(hid_players_${one} PRIVATE CTIL_HID_ONE_PLAYER)
    endif()
    target_include_directories(hid_players_${one} PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    add_test(NAME hid_players_${one} COMMAND hid_players_${one})
endforeach()
# the sdl3 input back end's latency (hidlat.c, docs/hid.md "Latency"): a virtual gamepad of SDL's own, its button
# changed 2000 times, each seen by the guest's first read after it; the times printed (label bench)
if(XSPE_SDL3_INCLUDE AND XSPE_SDL3_LIBRARY)
    set(hid_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
    add_executable(hid_latency_sdl3 ${CMAKE_CURRENT_LIST_DIR}/hidlat.c ${hid_rt}/sdl3/hidsdl.c ${hid_rt}/sdl3/sdl3.c)
    target_compile_definitions(hid_latency_sdl3 PRIVATE CTIL_INPUT_SDL3 CTIL_INPUT_EXTERN CTIL_SDL3_NO_VULKAN)
    target_include_directories(hid_latency_sdl3 PRIVATE ${hid_rt}/common ${hid_rt}/sdl3 ${XSPE_SDL3_INCLUDE})
    target_link_libraries(hid_latency_sdl3 PRIVATE ${XSPE_SDL3_LIBRARY})
    # a static SDL 3 (one built from source, as where none is installed) needs the C library's math
    find_library(XSPE_LIBM m)
    if(XSPE_LIBM)
        target_link_libraries(hid_latency_sdl3 PRIVATE ${XSPE_LIBM})
    endif()
    add_test(NAME hid_latency_sdl3 COMMAND hid_latency_sdl3 2000)
    set_tests_properties(hid_latency_sdl3 PROPERTIES LABELS bench ENVIRONMENT "SDL_VIDEODRIVER=dummy"
        PASS_REGULAR_EXPRESSION "queued: 0 changes")
    if(WIN32)
        add_executable(hid_win32_sdl3_winraw ${CMAKE_CURRENT_LIST_DIR}/hidlat.c
            ${hid_rt}/sdl3/hidsdl.c ${hid_rt}/win32/hidraw.c)
        target_compile_definitions(hid_win32_sdl3_winraw PRIVATE CTIL_INPUT_SDL3 CTIL_WINRAW_KB CTIL_INPUT_EXTERN)
        target_include_directories(hid_win32_sdl3_winraw PRIVATE ${hid_rt}/common ${hid_rt}/sdl3 ${hid_rt}/win32 ${XSPE_SDL3_INCLUDE})
        target_link_libraries(hid_win32_sdl3_winraw PRIVATE ${XSPE_SDL3_LIBRARY} user32)
        add_test(NAME hid_win32_sdl3_winraw COMMAND hid_win32_sdl3_winraw 200)
        set_tests_properties(hid_win32_sdl3_winraw PROPERTIES
            ENVIRONMENT "SDL_JOYSTICK_HIDAPI=0;SDL_JOYSTICK_RAWINPUT=0;SDL_JOYSTICK_WGI=0;SDL_JOYSTICK_DIRECTINPUT=0;SDL_JOYSTICK_XINPUT=0"
            PASS_REGULAR_EXPRESSION "queued: 0 changes")
    endif()
endif()
# the abstract HID state (src/lib/hid.lisp): the solver's assignment against brute force, pads solved, their
# transforms proved by SAT (hidprove.lisp), the reference's sample through them
xspe_eval_test(lib_hid ${XSPE_CORE} ${XSPE_LIB} ${XSPE_HID_PROVE}
    ${CMAKE_CURRENT_LIST_DIR}/hid.lisp)
# a PC gameport's axis from its time (src/lib/hid.lisp HID-GAMEPORT-AXIS), and the same cases through the dos back
# end's C (hid.h ctil_hid_gameport_axis): one golden for both
xspe_eval_test(lib_hidgame ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/hidgame.lisp)
add_executable(lib_hidgame_c ${CMAKE_CURRENT_LIST_DIR}/hidgame.c)
target_include_directories(lib_hidgame_c PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
add_test(NAME lib_hidgame_c COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:lib_hidgame_c> -DMODE= -DINPUT=
    -DEXPECTED=${XSPE_GOLDEN_DIR}/lib_hidgame.out -DGOT=lib_hidgame_c -P ${xspe_tests}/golden.cmake)
# the dos input back end's lazy PIT-tick keyboard stamping (tools/ctil/resolute/dos/hiddos.c)
add_executable(lib_hiddos_c ${CMAKE_CURRENT_LIST_DIR}/hiddos.c)
target_include_directories(lib_hiddos_c PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
    ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/hid ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/dos)
add_test(NAME lib_hiddos_c COMMAND lib_hiddos_c)
# the Windows rawinput back ends (tools/ctil/resolute/win32/hidraw.c, hidxinput.c):
# rawinput alone, direct-linked rawinput_xinput, and dynamic-DLL rawinput_xinput_dll
if(WIN32)
    set(hid_win32_inc ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/hid ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32)

    add_executable(hid_win32_rawinput ${CMAKE_CURRENT_LIST_DIR}/hidwin32.c)
    target_include_directories(hid_win32_rawinput PRIVATE ${hid_win32_inc})
    target_compile_definitions(hid_win32_rawinput PRIVATE TEST_RAW_ONLY CTIL_INPUT_RAWINPUT)
    target_compile_options(hid_win32_rawinput PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    target_link_libraries(hid_win32_rawinput PRIVATE user32)
    add_test(NAME hid_win32_rawinput COMMAND hid_win32_rawinput)

    if(XSPE_XINPUT_LIB)
        add_executable(hid_win32_xinput ${CMAKE_CURRENT_LIST_DIR}/hidwin32.c
            ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32/hidraw.c
            ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32/hidxinput.c)
        target_include_directories(hid_win32_xinput PRIVATE ${hid_win32_inc})
        target_compile_definitions(hid_win32_xinput PRIVATE TEST_LINK_XINPUT CTIL_PREFIX=t_ CTIL_INPUT_EXTERN CTIL_INPUT_RAWINPUT
            CTIL_XINPUT)
        target_compile_options(hid_win32_xinput PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
        target_link_libraries(hid_win32_xinput PRIVATE user32 ${XSPE_XINPUT_LIB})
        add_test(NAME hid_win32_xinput COMMAND hid_win32_xinput)
    endif()

    add_executable(hid_win32_xinput_dll ${CMAKE_CURRENT_LIST_DIR}/hidwin32.c)
    target_include_directories(hid_win32_xinput_dll PRIVATE ${hid_win32_inc})
    target_compile_definitions(hid_win32_xinput_dll PRIVATE CTIL_INPUT_RAWINPUT CTIL_XINPUT CTIL_XINPUT_DLL)
    target_compile_options(hid_win32_xinput_dll PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    target_link_libraries(hid_win32_xinput_dll PRIVATE user32)
    add_test(NAME hid_win32_xinput_dll COMMAND hid_win32_xinput_dll)
endif()
# the dos back end's set-1 table (tools/ctil/resolute/dos/hidset1.h, committed) made again from src/dev/input/ps2's
# (tools/isagen/set1.lisp) and required to be the same
list(JOIN XSPE_CORE "|" hid_core)
list(JOIN XSPE_LIB "|" hid_lib)
add_test(NAME lib_hidset1 COMMAND ${CMAKE_COMMAND}
    "-DCMD=${CMAKE_COMMAND};-DCTIL=$<TARGET_FILE:ctil>;-DCTIL_OPTS=@${xspe_ctil_optdir}/lib_hidset1.rsp;-DINPUT=${hid_core}|${hid_lib}|${PROJECT_SOURCE_DIR}/src/dev/dev/package.lisp|${PROJECT_SOURCE_DIR}/src/dev/dev/dev.lisp|${PROJECT_SOURCE_DIR}/src/dev/input/ps2/package.lisp|${PROJECT_SOURCE_DIR}/src/dev/input/ps2/ps2.lisp|${PROJECT_SOURCE_DIR}/tools/isagen/set1.lisp;-DOUT=@OUT@;-P;${PROJECT_SOURCE_DIR}/tools/isagen/buildgen.cmake"
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/hidset1/hidset1.h -DREF=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/dos/hidset1.h
    -P ${xspe_tests}/regenfile.cmake)
# the keyboard-as-pad table the back ends read (tools/ctil/resolute/hid/hidkeypad.h, committed) solved again
# (tools/isagen/keypad.lisp) and required to be the same: the baked table is the solver's
add_test(NAME lib_hidkeypad COMMAND ${CMAKE_COMMAND}
    "-DCMD=${CMAKE_COMMAND};-DCTIL=$<TARGET_FILE:ctil>;-DCTIL_OPTS=@${xspe_ctil_optdir}/lib_hidkeypad.rsp;-DINPUT=${hid_core}|${hid_lib}|${PROJECT_SOURCE_DIR}/tools/isagen/keypad.lisp;-DOUT=@OUT@;-P;${PROJECT_SOURCE_DIR}/tools/isagen/buildgen.cmake"
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/hidkeypad/hidkeypad.h -DREF=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/hid/hidkeypad.h
    -P ${xspe_tests}/regenfile.cmake)
# the keyboard as a pad solved from the keys' places (src/lib/hidkeys.lisp), against the table the back ends had by hand before
xspe_eval_test(lib_hidkeys ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/hidkeys.lisp)
# the synth host (src/lib/synth.lisp, synchip.lisp) on each chip a build may be for (XSPE_AUDIO_HOST): the
# build model's switches from a small file before LIB
foreach(chip opl2 opl3 spkr)
    xspe_eval_test(lib_synth_${chip} ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/aud${chip}.lisp ${XSPE_LIB}
        ${CMAKE_CURRENT_LIST_DIR}/synth.lisp)
endforeach()
# the chip's pitch and level tables proved against its law by SAT (tests/lib/synprove.lisp, src/isel/prove.lisp)
foreach(chip opl2 opl3 spkr)
    xspe_eval_test(lib_synprove_${chip} ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/aud${chip}.lisp ${XSPE_LIB}
        ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/synprove.lisp)
endforeach()
# run-until-frame-end (src/lib/sched.lisp): frame completion, insn/frame limits, and preserving fault/exit stop codes;
# define-event-slots: what a handler that runs late finds in *NOW*, the cycle it was due or the one reached
xspe_eval_test(lib_sched ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/sched.lisp)
# arch-neutral periodic runtime profiling counters (src/lib/prof.lisp)
xspe_eval_test(lib_prof ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/prof.lisp)
# Optimized texfmt, surface (standard-tile + 64B x 8 GOB), and picture paths: bit-exact parity, evaluated and lowered
set(lib_texfmt_opt ${XSPE_CORE} ${XSPE_CORE_CODEC} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/texfmt_opt.lisp)
xspe_eval_test(lib_texfmt_opt ${lib_texfmt_opt} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_texfmt_opt lib_texfmt_opt ${lib_texfmt_opt})
# LZMA1 (xz), FLAC (flac), ECMA-130 CD ECC and CHD CRC-16: evaluated and lowered to C
set(lib_chdcodec ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/chdcodec.lisp)
xspe_eval_test(lib_chdcodec ${lib_chdcodec} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_lib_chdcodec lib_chdcodec ${lib_chdcodec})
# MAME CHD v3/v4/v5 reader (src/lib/chd.lisp) and ISO 9660 over CHD (src/lib/iso.lisp)
xspe_eval_test(lib_chd ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/chd.lisp)
