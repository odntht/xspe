# src/lib - file formats, codecs and the pieces any machine may use

Package `LIB` (uses `CL` and `CORE`). Runtime code over guest memory (the
static subset of [docs/lisp.md](../../docs/lisp.md)), except SHA-1, which
runs at compile time. A machine's loader (the PS3's: `src/sys/ps3/loader`)
uses it and adds what is its own.

| File | Contents |
|---|---|
| `surface.lisp` | package `LIB.SURFACE`: the standard tile offsets (modes 1, 5, 9: `std-tile-offset`), the DXGI element bytes, the swizzle block and the padded size of a 2D surface; the one copy that `isa.rdna`, `isa.dx12` and `src/os/xbox/hle` (`xgtile.lisp`) call |
| `amdsrc.lisp` | package `LIB.AMDSRC`: a source operand's code in GCN's and RDNA's shaders: the constants by what reads them (`amd-src-const`), which sources are 64 bits wide, and the codes that are refused, by name; the one copy that `src/isa/rdna/rdnaexec.lisp` and `src/isel/amdgrv.lisp` read |
| `util.lisp` | `FMT-E-` status codes, `say` (the log, `*fmt-verbose*`), the staging area (a bump allocator in guest memory), guest byte helpers (`guest-move`, `le32`, `bytes=`, `cstr-len`, ...) |
| `sched.lisp` | `define-event-slots`: a machine's event slots (each device's next event at a cycle of its clock), `sched-in`, `sched-cancel`, the earliest in `*next-event*`, and the events due run in deadline order, a late one finding in `*now*` the cycle it was due or the one reached, as the machine says; `run-until-frame-end`, `run-frames` and `run-slice`, a machine's single-frame, multi-frame and step-slice run loops |
| `picture.lisp` | `define-picture-hash` (a picture's FNV-1a hash from its size and pixels: what `--frame-hash` prints) `define-picture-show` (the picture through the presenter) and `picture-frame-end` (at a frame's end: shown one in N, its hash said every N) |
| `picrows.lisp` | `define-picture-rows`: a picture as its machine's beam saw it. Before each line it keeps the line's registers, its program and, in pages, what the line sees of a memory; the processor makes the picture from that, and `present:define-pixel-picture` a graphics chip |
| `gstruct.lisp` | `define-guest-struct`, `guest-ref`, `guest-set`, `guest-offset`, `guest-sizeof`: layouts in guest memory, by name, expanded to plain accesses |
| `hosts.lisp` | the `defhost`s of host files read into guest memory, the command line, text output; in-memory references (`ref-host-file-put`); `arg-file-load`, a file a command-line argument names, its size held to limits and read whole |
| `audout.lisp` | the audio state's output ([docs/audio.md](../../docs/audio.md)): the host's ring written in place in the host's sample format (s16le, s16be, s8, u8), its periods committed and given back (`host-audio-info`, `-open`, `-commit`, `-played`), a host that is a card waited for (`-wait`); `audio-put`, one 48 kHz f32 stream over it |
| `media.lisp` | the media layer's `defhost`s: encoded audio packets to 16-bit PCM, pictures to ARGB, RGBA, RGB or grey pixels with their colour components and model (FFmpeg in the unix resolute's `media.c`); a stand-in decoder for the tests |
| `inflate.lisp` | zlib (RFC 1950) and DEFLATE (RFC 1951), guest to guest, Adler-32 checked |
| `deflate.lisp` | DEFLATE and zlib compression, guest to guest: one block of the fixed Huffman codes over an LZ77 hash chain in the 32 KiB window |
| `zstd.lisp` | Zstandard frames ([RFC8878]) and ZBIC frames (`zbic-frame`, `zstd-frame-wide`, `zbic-frame-wide`) unpacked, guest to guest (flat or wide), their XXH64 checked |
| `lzma.lisp` | LZMA1 decompression ([LZMA-SPEC]), guest to guest: raw headerless streams (`lzma-decode`, for CHD `lzma`/`cdlz`) and standalone `.lzma` (`lzma-decode-alone`) |
| `flac.lisp` | FLAC frame decoder ([RFC9639]), guest to guest: CONSTANT/VERBATIM/FIXED/LPC subframes, Rice/Rice2 residuals, stereo decorrelation, CRC-8/16 (for CHD `cdfl`/`flac`) |
| `chd.lisp` | MAME CHD v3/v4/v5 reader ([MAME-CHD]): uncompressed and Huffman+RLE v5 maps (CRC-16-CCITT checked), `zlib`/`zstd`/`lzma`/`huff`/`flac` and CD `cdzl`/`cdzs`/`cdlz`/`cdfl` codecs with ECMA-130 Mode 1 ECC regeneration, `CHT2`/`CHTR`/`CHCD` track tables, 4-slot hunk cache |
| `cckd.lisp` | Hercules CKD disk images ([HYPERION], facts only): the raw form (CKD_P370) and the compressed one (CKD_C370: its L1 and L2 tables, each track as it is or one zlib stream, the null tracks of formats 0, 1 and 2 built), checked against their headers and read a track at a time; shadow files, the 64-bit forms, multi-file images and bzip2 tracks refused by name. `src/dev/storage/blk` opens one as a medium of a track a block |
| `keyfile.lisp` | a keys file of `name = hex` lines (the Switch's prod.keys and title.keys, the 3DS's aes_keys.txt, the Wii's): staged whole, a key found by its name, the first line of a name taken and a later one with another value said |
| `png.lisp` | PNG: the chunks (CRCs checked), every colour type and depth, the five filters, Adam7, tRNS; decoded to 8-bit RGBA or ARGB |
| `truetype.lisp` | TrueType fonts: a character's glyph (cmap 4 and 12), its width, and its picture at any size with exact coverage, in integers; no hinting, no CFF outlines |
| `elf.lisp` | ELF64 headers, program headers, `elf-check` (for a machine), PT_LOAD segments, the static symbol table and its names (`elf-symtab`) |
| `rttisym.lisp` | `define-rtti-symbols`: a program's modules (their loaded ranges, code, where their vtables are looked for by shape) and their vtable symbols (named as the ABI's object model says), each range checked (refused by name when it leaves its module's image or overlaps another), and the RTTI reader (`src/core/rtti.lisp`) fed from them |
| `cfi.lisp` | DWARF call frame information of a loaded module: `.eh_frame_hdr`'s table, `.eh_frame`'s CIEs and FDEs, each function's CFA rows and saved registers, its LSDA's call sites and landing pads (`XSPE_CFI`, not in every build) |
| `jclass.lisp` | Java class files ([JVMS21] chapter 4): the version, the constant pool, fields, methods and their `Code` attributes, indexed in guest memory; the `StackMapTable` located, not read or trusted (no verifier) |
| `iso.lisp` | ISO 9660: the volume, directories, multi-extent files, lookup by path, the Joliet tree for a machine that asks for it; `iso-read`, which a machine with encrypted discs defines again |
| `psf.lisp` | PARAM.SFO (PSF): little-endian key/value metadata reader (`psf-check`, `psf-find`, `psf-entry`, `psf-copy-string`, `psf-int`) and writer (`psf-build`) shared by the PS3 (its loader, cellGame, cellSaveData) and the window title of the PS3, PS4, PS5 and PSP (`src/run/machine.lisp`) |
| `ebcdic.lisp` | EBCDIC code pages 037 and 1047 to Latin-1 and back (`ebcdic-latin1`, `latin1-ebcdic`, `ebcdic1047-latin1`, `latin1-ebcdic1047`) for the IBM machines' consoles, printers and cards |
| `net.lisp` | the network state: the sockets of a machine on a backend that knows no machine (`loop`: loopnet; `off`: no socket), a constant count for each machine (`XSPE_MACHINE_NET_SOCKETS`, 32 when the machine names none), the call's address (IPv4 and IPv6, with a sub-port under the port: the Vita's P2P virtual port, 0 elsewhere), the options and their kinds, the poll set, Linux's numbers; each machine's socket layer lays its own descriptors, sockaddrs and errors over it |
| `fxup.lisp` | the FidelityFX upscaler's CPU passes on RGBA8 images in guest memory: the 4x4 Lanczos upscale with the jitter, RCAS sharpening in place, the FNV-1a frame hash (the facts of [BLACKWALL2]; `src/os/xbox/hle/xffx.lisp` runs them; `tests/lib/fxup.lisp`) |
| `loopnet.lisp` | a console's network with none, the state's `loop` backend: as many sockets as the state that reach the console itself alone (127.0.0.0/8), streams (a connect made at once into the listener's backlog) and datagrams, in rings of 64 KiB in the staging area, each taken at its socket's first open; Linux's error numbers, a machine's service laying its own call and numbers over it |

The cryptographic algorithms in package `LIB` (`sha1.lisp`, `aes-modes.lisp`, `mac.lisp`, `sha256.lisp`) live in
`src/core/crypto` (its [README](../core/crypto/README.md)) and are loaded by `src/lib/files.cmake` in the same order
after `media.lisp`. The Opus decoder is an area of its own, `src/lib/opus` (package `LIB.OPUS`, its [README](opus/README.md)), loaded
only by the machines that decode Opus; so is the Mii, `src/lib/mii` (package `LIB.MII`, its [README](mii/README.md)),
loaded by the machines with Miis. ACPI tables and AML are one too, `src/lib/acpi` (package `LIB.ACPI`, its
[README](acpi/README.md)), loaded by the machines with ACPI and by tools/acpi.

The flattened devicetree is another, `src/lib/fdt` (package `LIB.FDT`, its [README](fdt/README.md)): blobs and
sources read and written as dtc 1.7.1 does, and a machine's tree built from Lisp; loaded by the machines that boot
a kernel with a devicetree and by `tools/fdt`.

Tests: `lib_cipher` and `lower_lib_cipher` (XTS and SHA-256 against known answers, `tests/lib/cipher.lisp`),
`tests/sys/ps3/loader/*.lisp` (through the PS3 loader; `loader_rtti`: the static symbol table and
`define-rtti-symbols`), `hle_nid`
(SHA-1), `hle_pngdec` and `lower_png` (PNG), `jvm_clsread` (Java class files), `lib_loopnet` and
`lower_lib_loopnet` (the loopback network, `tests/lib/loopnet.lisp`), `lib_net`, `lower_lib_net` and `lib_net_off`
(the network state, `tests/lib/net.lisp`, `tests/lib/netoff.lisp`).

## XMA2 (`mediafmt/xma2.lisp`)

Package `LIB`. The XMA2 decoder of the Xbox 360 and Xbox One audio streams: packets of 2 KiB, frames of 512
samples, decoded to 48000 Hz. Entry point: `(xma2-decode ea len channels out max-floats)`. It reads `LEN` bytes
(whole packets) at `EA`, and writes interleaved little-endian f32 at `OUT` (room for `MAX-FLOATS` floats) in
[-1, 1): the 16-bit sample over 32768. The result is the sample frames written, or 0 for a stream refused. Each
refusal is counted in `*xma-refusals*` by reason (1 arguments, 2 packet header, 3 no first frame, 4 a frame
malformed, 5 no room, 6 a stop at an unreadable frame, 7 a NaN sample).

Licence and provenance: the port follows the shim's functions step by step (Blackwall, `xma2_decoder.cpp`,
[XMA2SHIM]); the file header names each correspondence. Blackwall is GPL-3.0-or-later. Whether a port with
citation is acceptable under the facts-only rule is the maintainer's decision, and the file must not merge into a
release until it is made.

Tables and trigonometry: the code tables are literal data (`*xma-scale-*`, `*xma-coef0-*`, `*xma-vec*-*`). The
rotations, the sine windows and the gains 10^(e/20) are IEEE bit patterns generated from core's `fsin`, `fcos`,
`fexp2` and `flog2` (`src/core/shade.lisp`) under ctil, so no host libm runs at load time and every OS gets the
same bits. The tables are flat 1-D arrays; the 2-D tables are flattened with index arithmetic.

Not a file of `XSPE_MEDIAFMT`: the Xbox HLE build includes it (`src/os/xbox/hle/files.cmake`), and the mediafmt
generators do not load it.

Exact: the packet header, the frame length, the bit order and the packet skip, the tile header, the scale factor
decoding, the coefficient codes, the mid-side step, and the 16-bit rounding (half away from zero, clamped). Each
prefix code is a canonical code in the 32-bit space, checked to decode to its own symbols.

Not verified: nothing is checked against hardware, a real stream or a public document. The inverse transform's
constants are the shim's. No textbook IMDCT form fits them (a phase offset, a sign, a reversed input and a free gain
were all tried), so either the shim's transform is a different kernel or the port has a fault that the tests do not
show. The test checks the port against its own closed form (`tests/lib/mediafmt/xma2.lisp`), not against a
decoder's output. Before a game depends on this, a stream decoded by a reference must settle the transform. No
existing FFT or MDCT in `src/lib/opus` or `src/core/audio` was reused for it yet.

Differences from the shim, by design: a frame that fails to decode refuses the whole call (the shim writes that
frame as silence); a channel count other than 1 or 2, and a length that is not whole packets, are refused (the shim
clamps the count and reads any length); a stream that ends in a frame that cannot be read stops there and is counted
(reason 6), as the shim stops.

Not covered: loop points (the shim has none), the output rate other than 48000 Hz, the packet skip across a
stream of many packets that the tests do not build, and the coefficient path against a reference (the tests build
only silent packets, and random packets for traps). The test is wired in `tests/lib/tests.cmake` as a lowered run;
its golden is the kit's output only.
