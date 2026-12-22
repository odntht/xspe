<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# Open work: machines and system HLE/LLE

Back to [docs/todo.md](../todo.md).

## PS5

The Unity game (CRYMELIGHT, /tank/ps5/PPSA37954-app) loads, runs 1500 frames and shows nothing (all black); it
prints "Error initializing UnityScriptLoader : System.NullReferenceException". Every function the game and its
plugins (Media/Plugins/*.prx) import has an HLE since the stub work of 2026-12-10 (two rounds: 320 imports of the
eboot and sce_module, 311 of the plugins); the run after it has not been made yet.

1. **The rest of every game-facing library.** User's decision of 2026-12-10, round 2 (supersedes the narrowing
   below): independent of the game, every function KytyPS5 implements gets real behaviour first, then every
   function AnyPS5 implements; the stubs are replaced as that work lands (five areas: kernel, net, media, svc,
   agc; lists in ~/.cache/hleport/lists on fbsd-srv). Testing after full libraries; a ctil pass for each
   batch. **Media is de-prioritized** (user, 2026-12-10): its agent stopped after ranks 0-1 and Voice
   (branch hle-media: Acm jobs, AvPlayer, Jpeg/Png, TextToSpeech 1/2, Videodec2, Vdecsw, Voice); the rest
   of the media list (Camera, VoiceChat, VorbisDec, VoiceQoS, GameLiveStreaming, Move, Opus, ScreenShot,
   FaceTracker, MoveTracker, Audiodec.native, DtsEnc, Videodec, Ac3Enc; then AnyPS5's rank 3) waits until
   the other areas are done. Earlier, narrowed the same day: only the
   functions the game references (its and its plugins' imports, ~/.cache/ps5-stubs/game.nids) get real behaviour;
   every other remaining function is a `defhle-todo` stub, and the real behaviour already written stays. The
   original scope, for whoever widens it again: Every function of the PS5's
   game-facing libraries (a list of 170: kernel, Agc, VideoOut, audio, pad, user and system services, save data,
   network, HTTP, PSN, dialogs, fonts, camera, VR, ...) gets an HLE: real behaviour for each function KytyPS5 or
   AnyPS5 implements (about 7,800), `defhle-todo` (logged, returns 0) for those with no known behaviour (AnyPS5
   only says NotImplemented, or the name is unknown: about 2,700). The NIDs are src/os/orbis/gen/nids.lisp.
   Tools (outside the repository, on fbsd-srv): ~/.cache/ps5-stubs/BATCH.md (the brief), gamelibs.txt (the
   list), gfclass.txt (each missing function's class), remain.py BUILD LIB... (what is left of a library in a
   build's kit.c), batches.txt (the order). Done 2026-12-10: every function of every library on the list has an HLE (real or
   defhle-todo; the stubs written once by a script into src/sys/ps5/hle/stubs.lisp).
   The HLE table holds up to 32768 functions (hle.lisp, +hle-max+).
   - Area svc (branch hle-svc), stopped 2026-12-10. Done: ranks 0 and 1 of the list (KytyPS5 functions):
     libSceFont (handles, metrics, strings, writing; no glyph images), libSceFontFt, libSceUsbd (all),
     libSceBluetoothHid, libSceMbus device service, sceConvertKeycodeGetImeKeyboardType, libSceKeyboard,
     libSceShare (rest), libSceSharePlay (all), sceGameUpdateAbortRequest, the login, sign-in, error and
     text input dialog functions, libScePlayGo, libSceSystemGesture, libSceHmd2 and libSceVrTracker2.
     Left of ranks 0/1: sceHmd2ReprojectionQueryBufferSizeAlign and ...QueryDisplayBufferSizeAlign (a struct
     returned in RAX:RDX, no typed form for it). Left, in order: rank 2 (AnyPS5 functions) by library: Font
     (86), VrTracker2 (75), Hmd (45), ShareUtility (18), ContentSearch (16), UsbStorage (13), Mouse (12),
     Keyboard (the port and device calls), the remaining dialogs, Zlib (5), others in
     ~/.cache/hleport/lists/svc.txt; then rank 3 for the libraries that have a file. Open questions: should
     a registered VR tracker device report tracking at the origin (KytyPS5) or not connected (chosen)?
     Should PlayGo read sce_sys/playgo-chunk.dat (today 0 chunks, Open NOT_STARTED)?
   - Kernel area (branch hle-kernel, stopped 2026-12-10 by the user). Done: ranks 0-2 (libSceUlt, strtoul/atoi,
     AddressSanitizer, sysmodule internals, libSceFios2, libc's _s functions with a guest-called constraint
     handler, localeconv, mbstowcs, _Sinh, __udivti3, _new_setup, fpclassify/significand/_Fltrounds); the
     ps5/hle k*.lisp functions moved off AnyPS5's "_nid_postfix" NIDs (nothing imports them) to their plain
     names (about 200 bodies; 208 fake aliases and kposix.lisp dropped), which also covers most of libkernel's
     rank 3. Left, in order: rank 2's libc C++ internals (numpunct, ctype, codecvt: skipped as no game-visible
     behaviour), libSceFios2's and libSceJobManager's remaining stubs; rank 3: libkernel (_recvmsg, __inet_pton,
     _getpeername), libkernel_sys (about 160: kit/CEX queries, eport, LWFS, kld*, *at file calls, aio_*,
     kmq_*), libkernel_web, libScePosixForWebKit (48), libSceLibcInternal (443), libc (1829); mark the
     compiler-expanded ones (strnlen, stpcpy, wcslen, wmemcpy, bzero, abs, fmin ...) `:install :inline`.
     Open: snet5.lisp (net area) still has 6 "_nid_postfix" NIDs (4 duplicate plain names already defined);
     the ps5 audio test's golden for the localeconv address and __fpclassifyd (now 32-bit) needs a rerun.
   - Area net (branch hle-net), stopped 2026-12-10. Done libSceNpCommon (npcom.lisp, npcomx.lisp; left as
     stubs: the callouts, sceNpJsonParse*/ServerErrorJson*, JsonNull::Clear) and libSceNpManager
     (npmgr.lisp; left: the 14 _sceNpManager*/_sceNpIpc* memory functions, no prototype known). Left, in
     order: NpTus, NpUtility, NpWebApi, NpScoreRanking, the smaller Np libraries and the Np dialogs; then
     rank 3: Http, NetCtl, libSceCesCs's double-byte forms (to refuse with a named reason), the rest of
     the net list (~/.cache/hleport/lists/net.txt). Open questions: guest-call is used for a game's own
     allocator, a non-memory stream's Read/Write, a StreamCtx's Notify, a RefObject's own deleting
     destructor and the toolkit state callback; is that acceptable, or should those wait for a general
     guest-callback mechanism? The callouts need an HLE-run guest thread: wanted?
2. **Rerun the game** once 1 is done, and find what the loader waits for (the NullReferenceException).
3. **Simplifications made by the stub work** (each conservative; revisit when a game needs more):
   - Audio is paced but mute everywhere (AudioOut, AudioOut2 `ao2-host-grain`, AudioIn gives silence); Ajm,
     Audiodec and Acm decode or compute nothing (silence of the right size; AAC too, which KytyPS5 decodes).
     The ATRAC9 configuration bits and sample-rate table are from memory, *unverified*.
   - AudioOut/AudioOut2: the loudness of silence is -70 (KytyPS5; AnyPS5 0); the speakers are a stereo TV at
     +-30 degrees; VBAP gains are 1 on the first two speakers (AnyPS5); the ambisonics coefficients are my own
     SN3D real spherical harmonics (axes, FuMa order and weights from AnyPS5), *unverified*; mastering keeps
     state only (meters 0, parameters not applied); the speaker array's memory size is KytyPS5's (larger
     than AnyPS5's); the low-latency context's GetAttributes leaves the values as they are.
   - AudioIn: no device; mute, mic level and Vmic only check; a handle's status info is not written.
   - Ajm: the driver queries (InstanceAvailable/GetSize/Extend/Switch, GetFailedInstance, TelemetryGetLog,
     BatchGetLog) check their arguments and answer 0, writing nothing; the Wwise Vorbis setup packet only
     checks (0 bytes); Mp3ParseFrame reads the Xing/Info and LAME tags at the standard offset only (no
     VBRI); encode jobs zero the output and report everything consumed (as KytyPS5); console batches run at
     their start; the ATRAC9 channel table is from memory, *unverified*.
   - Ngs2: renders write silence; a sampler voice only moves through its blocks (rate x pitch) so it ends or
     starves on time; effects (filters, envelopes, reverb, compressor, mastering, user FX) are taken and
     not applied; system/rack commands are checked only; streams have handles but play nothing; the job
     scheduler's host jobs keep nothing (the render runs them); a WithAllocator buffer is the kernel's (the
     guest allocator is not called); custom racks have no modules. My own models: stereo panning (equal
     power between neighbouring speakers; distance and LFE level not applied; matrix speaker-major,
     *unverified*), GeomApply (inverse-distance roll-off, no cone/radius/rolloff model, front L/R only,
     Doppler pitch), the complex FFT (AnyPS5 copies the work) and the FFT's internal order taken as the
     natural one, *unverified*; ParseWaveformFile reads the file's first MiB; GetWaveformFrameInfo answers
     VAG with its 16-byte frames, *unverified*.
   - Audio3d: one port (id 0) as AnyPS5; nothing is mixed (objects' attributes and beds are checked, not
     applied); a push paces its grains on the guest clock like an AudioOut port; AudioOut ports through the
     library have their grains dropped at the next push; report handlers are kept, never called; objects
     beyond 512 are refused; PortCreate (a PS4 open) is refused as AnyPS5 does on a PS5.
   - libSceAudioSystem (the system audio server's library): all 38 functions defhle-todo, neither source has one.
   - AudioPropagation: no sound propagates (no rays, paths stay invalid until the game sets them, a render
     writes silence); attributes are checked and a source's first four kept, nothing applied; a failed
     check AnyPS5 throws on answers INVALID_ARGUMENT, *unverified*; GPU memory (options flag 0) refused;
     locks are depths (one guest thread at a time); report handlers kept, never called.
   - AvPlayer's movie ends at once (stream sizes 1920x1080 30 fps, stereo 48 kHz chosen, *unverified*);
     Videodec2 gives no picture.
   - Network and PSN: offline, signed out. No DNS (names give RESOLVER_ENOHOST), Http2 sends give TIMEOUT,
     NetCtl link down, NpWebApi2 NOT_SIGNED_IN, entitlements: the full game and no add-ons, the commerce
     dialog cancelled, UDS events dropped but `_UnlockTrophy`. No IPv6 socket (EAFNOSUPPORT). Epoll ADD of a
     held entry gives EEXIST (AnyPS5: EADDRINUSE).
   - Trophies unlock for the run only (not saved); the .ucp package is read without decryption.
   - libSceJson2 always allocates from the libc heap; the game's MemAllocator / Initializer allocator is
     recorded but never called (the HLE cannot call guest code yet). referArray/referObject on another type
     log instead of throwing.
   - Content export never calls the guest's data callback (nothing exported); content search finds nothing.
   - Save data: only user 1; a transferring mount is not read-only; mtime is the guest clock; no icon kept;
     deleting a missing directory gives NOT_FOUND (KytyPS5: 0).
   - Dialogs finish at once (message: button 1; text input, sign-in, VR setup, player invitation: cancelled;
     web browser: closed). AnyPS5 answers the player invitation with OK.
   - VideoOut reports a 1080p SDR 59.94 Hz output and refuses the headset modes (KytyPS5: 4K); no OutputMode
     event is queued.
   - Ampr: only the counters' set operation; WaitOnCounter never waits; the FromCounterPair layout is
     *unverified*; more than 64 command buffers with gather state reuse slot 0.
   - Ampr AMM: the 512 GiB AMM range is a 256 MiB window of the kernel's memory (no multimap range); a map
     is a range record, the memory always there; unmap forgets the range, the bytes stay; remap copies;
     multimap is no alias; the record sizes are AnyPS5's (KytyPS5's map #x20 / direct #x30 differ,
     *unverified*), the opcodes ours; a submission runs at once. Its libc exports: ctime_s is UTC, before
     1970 refused; wcstombs_s only below #x80 (else EILSEQ); localeconv's BSD layout *unverified*;
     Fltrounds always 1; the constraint handler kept, never called; __udivti3 by 0 gives 0.
   - LibcInternal (the game's 18 NIDs left): local time is UTC (no zone on an offline console); setenv's pairs
     are kept but no getenv of ours reads them; fflush returns 0 (nothing buffered); sin/cos are the host's
     (not the console's last bit); catchReturnFromMain only logs (KytyPS5 does the same). The iostream
     category (V23qt24VPVs) stays a stub: it returns a C++ std::error_category, whose vtable would need guest code.
   - libSceAgcDriver's RegisterResource/RegisterOwner refuse (0x8A6C9018) as a retail console does;
     AcbWaitUntilSafeForRendering is a NOP; GDS and register-space DMA are refused by the command processor;
     the presenter ignores instance counts and a non-indexed draw's first vertex. SET_BASE keeps one base for
     draws and dispatches (two bases by shader type, *unverified*, not modelled).
   - libSceAgc and libSceAgcDriver answer SCE_KERNEL_ERROR_EINVAL where AnyPS5 raises a guest exception (null
     pointers, counts past a table, an invalid instance, an unrepresentable oversubscription target).
   - sceAgcCbMemsetExclusive is approximate: a WRITE_DATA then doubling DMA_DATA copies (AnyPS5's exact
     packets not followed).
   - sceAgcDcbDrawIndexMultiInstanced takes KytyPS5's argument order (AnyPS5's differs), *unverified*.
   - The command processor refuses ATOMIC_MEM, ATOMIC_GDS, INDEX_ATTRIBUTES_INDIRECT (#x91) and every
     predication but clear (counted in lvp-refused), rather than guess their effects.
   - The fused-shader functions answer INVALID_SHADER_HALVES when a half lacks one of the registers they patch,
     *unverified* (KytyPS5 does not check).
   - The workload packets (Dcb/Acb SetWorkloads*) are NOPs the command processor passes over; no workload
     tracking. sceAgcDriverWaitUntilSafeForRendering's NOP is passed over too (no wait for the flip).
   - The submit-many functions with no buffers answer AGC_DRIVER_ERROR_EMPTY_SUBMIT (KytyPS5; AnyPS5: 0);
     sceAgcDriverRegisterDefaultOwner answers RESOURCE_REGISTRATION_UNAVAILABLE (KytyPS5; AnyPS5: 0).
   - The tessellation-factor ring and HS off-chip parameters are kept and read back only; nothing uses them.
   - libSceSdma runs an engine's work at the kick, on the CPU; at most 64 operations wait per engine (past that
     the oldest run early, and a cancelled queue keeps them). A 32-bit fill pattern with mode 0 or an unaligned
     range, and a window past the packet's fields, answer INVALID_ARGUMENT (*unverified*: AnyPS5 stops there).
     The tiled copies have no known behaviour.
   - libSceVideoOut's PS5 additions (vout2.lisp): pre-vblank, set-mode and VRR events use AnyPS5's idents 2, 8, 16
     (*unverified* beside the Orbis flip/vblank idents 6, 7) and only set-mode ever fires; SubmitEopFlip flips at
     once; SubmitChangeBufferAttribute (PS4 form) checks only; cursors, global alpha and colour conversion are
     accepted and do nothing; InitializeOutputOptions zeroes (KytyPS5; AnyPS5 sets a first word).
   - libScePsml answers NOT_TRINITY_MODE (a base PS5): the upscaler never runs.
   - Kernel: chmod/utimes keep no mode or times; sceKernelMlock does nothing; StopUnloadModule does not run the
     module's stop function; QueryMemoryProtection reads module info, not page protection; time zones: UTC.
   - SystemServiceLoadExec stops the run instead of starting the other program.
   - UserService: user 1 only (AnyPS5 numbers users from #x10000000); a second Initialize is accepted
     (AnyPS5: ALREADY_INITIALIZED; KytyPS5: OK); no user group exists and none can be made (the
     /system_data user-group files are absent: ENOENT); event callbacks are kept but never called (no
     login or logout after the start); the sandbox word of the secure home is AnyPS5's "gkbHtXc3Wq";
     the keyboard type follows the fixed system language (English (US): 20).
   - SystemService: one application (app id 1, category 0, a game, user 1); another title's app id is -1
     and it is not launched (AnyPS5 stops at NotImplemented); KillApp of the running one ends the run,
     of another gives LNC INVALID_ARGUMENT (AnyPS5 throws); LncUtilLaunchApp checks its title then does
     nothing (0); LaunchWebBrowser gives EOPNOTSUPP (no browser); free space 1 GiB of 64 GiB
     (*unverified*, AnyPS5 answers the host's); codecs activated at once; no application message ever
     comes (ReceiveMsg waits for ever); USB storage through the system service sees no device and its
     IsExist with a null output gives INVALID_ARGUMENT (AnyPS5 throws). The application-message wait
     kind is 20 (thread-block).
   - libkernel signals: a signal sent (kill, raise) is dropped and said once; sigsuspend, sigwait and pause wait
     for ever; interval timers are kept but never fire.
   - libkernel Aio: a submission runs at once as pread/pwrite, so a wait or cancel finds it done.
   - libkernel events: timer, HRTimer, read, write, file and AMPR events are registered but never triggered.
   - Memory pools: the reserved range is always backed, commit/decommit do nothing, block statistics 0;
     BatchMap's protect operations do nothing, a flexible map (op 3) is EINVAL (*unverified*).
   - No tool memory and no JIT shared memory (ENOMEM / EAGAIN); no stream writes.
   - The kernel's GPU command writers (sceKernelWrite*Command, CallIndirectBuffer*) write nothing: libSceAgc
     makes the packets.
   - Coredump: one handler kept, never called; the SDK 6.50 user-file flag check is not made.
   - Fixed readings: CPU and SoC temperature 45 C (sensor 64: -49), page tables 2048 each, current CPU = the
     thread's index mod 7.
   - One process of uid 0: set*id to another id EPERM, wait ECHILD, exec ENOEXEC; setrlimit of a limit other
     than stack, core, nproc and nofile EPERM.
   - sysarch: only AMD64 GET_FSBASE and SET_FSBASE.
   - libSceNet: one interface, lo0 (eth0 has no address, not listed); DNS servers only those the program sets,
     never asked; the Ethernet address NetCtl's 02:00:00:00:00:01 (AnyPS5: 02:50:53:35:00:01).
   - libSceNet: the daemons (DHCP, PPPoE, IPv6 address configuration, duplicate IP) are not started; network
     emulation EOPNOTSUPP; a packet dump EOPNOTSUPP after its checks (*unverified*); ShowIfconfig/ShowNetstat
     only log at --log 1.
   - libSceNet sync objects keep signal bits only (their mutex and condition are not made).
   - libSceNet, where AnyPS5 stops: resolver abort flags past the two preservation bits, flags on
     StartAton6/StartNtoa6/StartNtoaMultipleRecords, InetNtopWithScopeId scopes other than lo0's, all EINVAL;
     sceNetIoctl on a descriptor that is not a socket ENOTTY (*unverified* each).
   - NetCtl: callbacks are called once, with DISCONNECTED, at the next check; GetResult of an event past 3 is
     answered as DISCONNECTED's, GetEtherLinkMode/GetWifiType write 0, a second NetCtlAp Init gives 0
     (*unverified* each).
   - libSceHttp: no request reaches a server (send, read, status, headers: NETWORK); 256 templates,
     connections and requests, 16 epolls; a wait ends only by its time, an abort or the epoll's end, and an
     ended epoll's re-made wait is told apart only by the thread's last wait (*unverified*).
   - libSceHttp cookie jar: 32 cookies a context, the oldest going first; the export format is ours
     ("XSPECK"), so a blob from another build or the console's is refused (*unverified*); the guest clock
     (from 1970 at boot) decides expiry.
   - libSceHttp: GetMemoryPoolStats with NULL INVALID_VALUE, Aps5HttpClient_* (AnyPS5's own calls) answered as
     a client that never opens (*unverified* each).
   - libSceHttp2: 8 cookie boxes (32 cookies each) with libSceHttp's jar rules but no total size; request
     headers are not kept, so RemoveRequestHeader is NOT_FOUND; a setting on a context INVALID_ID where AnyPS5
     stops; async results come at once (Kyty's model), the user event raised by id (*unverified* each).
   - libSceSsl: no handshake; connect/read/write SOCKET_CLOSED on a socket, the network's EBADF otherwise;
     certificates are not parsed or kept (CA list NOT_FOUND, a named certificate INVALID_CERT, FreeCaList of a
     non-empty list INVALID_CERT); 32 connections (*unverified* each).
   - Pad: one DualSense on Bluetooth, handle 1 for any open (port type, user and a second open not
     checked; AnyPS5 gives ALREADY_OPENED and numbers special/remote/VR handles); no special, remote or
     VR controller is ever open; motion sensor position, Bluetooth address and motion timer unit answer
     DEVICE_NOT_CONNECTED as AnyPS5; vibration, light bar, volume and trigger effects have no host
     effect; the update, active-time, device-id, port-type info, OpenExt2 and ReadStateExt calls check
     their arguments then return 0 (AnyPS5 stops at NotImplemented). NIDs of AnyPS5's "_nid_postfix"
     export names (scePadInit/Open/Close/Read/GetInfo) answer as the plain functions.
   - SaveData (rest): no backup is kept (Check/RestoreBackupData give NOT_FOUND; GetProgress 0.0 until a
     Backup, then 1.0); GetAllSize counts the files' bytes in KiB, not blocks; GetRequiredBlocksForCdlg 0;
     Convert follows KytyPS5 (blocks raised, then renamed; AnyPS5 only checks and queues the event);
     SaveIconByPath keeps no icon; the debugging calls do nothing; .native's first memory interface is
     slot 0 with its parameters kept (*unverified*: AnyPS5 sets it up with option 0); "DeliverEvents" is
     AnyPS5's own export name, a todo.
   - AppContent: no add-on content or entitlement (by label: NOT_FOUND or DRM_NO_ENTITLEMENT; store country
     GET_STORE_COUNTRY); labels must have zero padding (the game's SDK taken as past AnyPS5's thresholds,
     *unverified*); download data's block size 32 KiB (*unverified*, AnyPS5 answers the host's), its free
     space the Download1/2Expand quota (/download0: 0), its format clears nothing.
   - Ime: nobody types: after the open event (and the USB keyboard's, 256) no event comes; the text changes
     only by SetText; no USB keyboard connects. FilterText keeps digits/,.-/LF (type 4), ASCII (1, 3,
     #x102) or characters below #x17F (the others), *unverified*: AnyPS5's code-page tables and mask
     check are not modelled. libSceCommonDialog: only Initialize/IsUsed; its CommonDialogUtil::Client
     methods are todos.
   - libSceRtc: local time is UTC (sceRtcSetConf keeps no time zone, the LocalTime calls use offset 0); a clock
     set with sceRtcSetCurrent*Tick runs on with the guest clock, and sceRtcGetCurrentTick (kernel.lisp) does not
     read the one set; the SDK 3.00 range checks (sceRtcSetTime_t, sceRtcGetDayOfWeek, the RFC 3339 forms) are
     always made. sceRtcParseDateTime's military zone letters follow AnyPS5 (A..M: 0..12 hours east), not
     RFC 2822's; its RFC 3339 path is sceRtcParseRFC3339's (a leap second is the next minute's 0).
   - libSceRudp: offline, no peer ever comes (Initiate CONN_REFUSED, reads and writes NOT_ACCEPTABLE, a blocking
     accept waits for its context's or the library's end); at most 64 contexts, 32 sockets, 16 polls (MEMORY past
     them, *unverified*); PollCancel and PollDestroy do not wait for the woken waiters to leave; GetLocalInfo
     writes zeros for an address buffer under 16 bytes.
   - libSceFiber: a fiber's entry returns to address 0 (AnyPS5 stops with an error); only the callee-saved
     registers, RSP, RIP and MXCSR are switched (not the x87 control word); flags other than #x1, #x10 and #x100
     give INVALID (AnyPS5 stops); SceFiber's layout is this HLE's own; the old NIDs hVYD7Ou2pCQ / a0LLrZWac0M are
     taken as sceFiberInitialize / sceFiberRun (KytyPS5's mapping, *unverified*).
   - libSceFont: no font file is read and nothing is drawn (KytyPS5 reads TrueType with stb_truetype; ours,
     `src/lib/truetype.lisp`, is not joined to it yet): the metrics are KytyPS5's for a font it cannot read (a cell of the pixel height
     clamped to 8..128, half as wide, ascent 3/4), kerning 0; glyph images are refused (0 by 0, the surface not
     written) and outlines are empty, each said once. A text parser (guest code) is not called: the text is
     read as UTF-8. Errors are AnyPS5's codes where KytyPS5 answers -1. At most 255 objects, 8192 characters
     in strings, 64 orders a writing line (ALLOCATION_FAILED / FUNCTIONAL_LIMIT past them, *unverified*); a
     SceFontWriting's state is used again when it is initialized again (KytyPS5 makes a new one).
   - libSceUsbd: no USB device is attached (an empty list); a call on a device or handle answers INVALID_ARG when
     null and NO_DEVICE otherwise (AnyPS5 stops, *unverified*); events never come: a timed wait sleeps for its
     time on the guest clock and answers 0 (WaitForEvent 1), one without a timeout blocks for ever; the event
     lock has one holder and never blocks.
   - libSceBluetoothHid: no device ever connects; a registered callback is never called and a thread
     parameter of the game's own is taken (AnyPS5 stops at it). libSceMbus (the device service): no device of
     any class, no event (KytyPS5 and AnyPS5 agree). sceConvertKeycodeGetImeKeyboardType: type 0 for every
     user (KytyPS5; AnyPS5 asks the user service).
   - libSceShare upload callbacks are kept (at most 8) and never called. libSceSharePlay: no session; the calls
     of a session answer NOT_INITIALIZED even after Initialize (AnyPS5's answers).
   - libSceFontFt: the library and renderer selections are KytyPS5's {value, kind} blocks for every value
     (AnyPS5 gives null for a value not 0); the glyph selection (AnyPS5 only) is a block of kind 2,
     *unverified*; every format is supported on a valid library; an alias of a font id keeps the id, not the
     font's name (AnyPS5 asks sceFontControl for it).
   - sceGameUpdateAbortRequest checks the request and answers 0: a check ends before it returns.
   - libSceLoginDialog picks at once the user logged in (or the dialog's initial focus) and finishes at its
     first update (KytyPS5). The text input dialog's panel size and position are KytyPS5's numbers; the
     panel's fields are kept from sceImeDialogInit (the dialog is still canceled at once).
   - libSceKeyboard: a port opens (handle 1, KytyPS5) but no keyboard is connected: states all 0, no records.
     DebugGetDeviceId, GetDeviceInfo, the port and device calls and SetProcessFocus/Privilege stay stubs
     (AnyPS5 does not implement them either).
   - libScePlayGo: sce_sys/playgo-chunk.dat is not read, so the game has 0 chunks and Open answers
     NOT_STARTED (KytyPS5 without its file); a reader of the chunk table would set *pgo-chunks*.
   - libSceSystemGesture: no gesture is ever recognized (KytyPS5): recognizers are taken and zeroed, events
     are 0 of them; a touch area is taken and not kept.
   - libSceHmd2 / libSceVrTracker2: no PS VR2 (KytyPS5 with VR off): NOT_DETECTED, VR mode refused with
     NO_DEVICE, gaze DISABLE; a tracker result is not connected (KytyPS5 reports a registered device
     tracking at the origin). A see-through reprojection buffer and a timing outside 2000..7000 are refused
     (KytyPS5 stops). The Query*SizeAlign calls return a 16-byte struct in RAX:RDX, which the typed form
     cannot express yet: they stay stubs.
   - libSceRazorCpu (razor.lisp): no capture is ever running, so markers, tags, signals and bookmarks only
     answer 0; the marker callbacks a game sets are kept nowhere; a non-null callback in
     sceRazorCpuInitializeInternal's context (#x48) is said once and not called (AnyPS5 stops there).
   - libScePsml: the MFSR dispatches (both versions, and MFSR 2's) write a NOP of the space with R 0 and a
     zero body, not KytyPS5's R_PSSR request; the textures' descriptor checks (2D colour formats, the
     output's size and R11G11B10 format) are not made, as no T# decoder is at hand. KytyPS5 binds
     scePsmlMfsrRequestCapture, IsCaptureInProgress and SelectConfig to ValidateContext: kept (*unverified*
     by the names). scePsmlMfsr2ReleaseContext and GetDispatchPackets refuse a handle that is not a
     context (INVALID_CONTEXT; KytyPS5 does not check). On the base PS5 every Init fails, so none of this
     runs.
   - libSceGnmDriver (PS4, src/sys/ps4/hle/gnm.lisp): sceGnmMapComputeQueueWithPriority checks its arguments
     and then answers #x80D170FF (no queue), as AnyPS5's NeoMode library does (its plain library maps one);
     sceGnmMapComputeQueue and DingDong stay TODO, so no compute ring runs. The indirect draws take the NeoMode
     library's initiator (flags & #xE0000000) whatever the console's mode.
   - libSceGnmDriver's rank-3 answers are AnyPS5's: #x8EEE00FF (AnyPS5's own failure code, *unverified*) for
     the resource registry, SDMA and SQ counters; DRAW_INDIRECT_COUNT_MULTI and DRAW_INDEX_INDIRECT_COUNT_MULTI
     (#x9C, #x9D) are written but the command processor (src/isa/pm4) does not run them yet;
     sceGnmUpdateHsShader's packet ends at 29 dwords (AnyPS5 writes 30 into a copy of 29).
   - libSceAgc sceAgcCbNop: AnyPS5's form (the one-dword NOP for 1, a zero body) over KytyPS5's (a header
     alone); sceAgcFuseShaderHalves (nApJjpKNBl4) stays KytyPS5's older fuse, not AnyPS5's _0200 form.
   - libSceAcm (round 2): FFT, IFFT, Panner, the job notification and priority and the Audio3d chain jobs write
     AnyPS5's command words and descriptors into the batch, and nothing runs them; sceAcm_ConvReverb_SharedIr moves
     the batch 1024 bytes on and checks nothing (KytyPS5's size; AnyPS5 has no body), *unverified*;
     sceAcmBatchJobNotification takes AnyPS5's three arguments (KytyPS5 one).
   - libSceAvPlayer (round 2): sceAvPlayerInit gives null when an allocator is missing (as InitEx refuses); StartEx's
     start time changes nothing (the movie has ended); SetTrickSpeed takes only 100 (KytyPS5 refuses every other
     speed too); CurrentTime is 0; GetStreamInfo gives InfoEx's two streams. libSceAudiodec ClearContext keeps no
     state to reset.
   - JpegDec/JpegEnc/PngDec/PngEnc (imgcod.lisp): the work memory sizes are KytyPS5's contexts (8 or 16 bytes; the
     console's are larger, *unverified*); a JPEG is decoded by the media host (none in a build without one:
     DECODE_ERROR); a PNG is written with deflate.lisp's fixed codes and filter 0 unless one filter is forced, so its
     bytes are not the console's; a JPEG encode is refused with DATA_OVERFLOW (no JPEG encoder in the kit).
   - libSceTextToSpeech2: KytyPS5's 0 for Initialize, Open, Cancel, GetSpeechStatus (status 0 written, *unverified*);
     Close and Terminate 0 with them (*unverified*; AnyPS5 EOPNOTSUPP); Speak and GetSystemStatus EOPNOTSUPP
     (AnyPS5), nothing spoken. libSceTextToSpeech: AnyPS5's answers of a console with no speech server (INVALID_ID /
     NOT_INITIALIZED); GetStatusImpl stays a todo (AnyPS5 has no body past its checks).
   - libSceVdecsw (vdecsw.lisp): no decoding; an access unit gives an input result of 0 frames, TrySyncDecodeOutput
     DECODE_PENDING, SyncDecodeOutput the same (AnyPS5 waits: here the wait would never end); at most 16 input
     results wait (INPUT_QUEUE_FULL past, said once); a decoder's CPU memory is 256 bytes of this file's layout
     (KytyPS5's is its own State's size); where AnyPS5 throws on a bad pointer ARGUMENT_POINTER is answered.
   - libSceVoice (voice.lisp): no microphone or headset; ReadFromOPort gives 0 bytes, WriteToIPort drops; the VAD
     tuning values are not kept; ResetPort resets no device; SetBitRate/UpdatePort answer ARGUMENT_INVALID where
     AnyPS5 stops on a non-voice port, an unknown bitrate or a changed type, GetResourceInfo for an unknown
     application type (*unverified*); EnableChat/DisableChat stay todo (no chat behaviour in either source).
   - libSceUlt (ult.lisp): AnyPS5's answers (work-area sizes, the 128-byte mutex option block with its attribute
     at 16) where KytyPS5 differs, but a negative initial semaphore count is RANGE (KytyPS5); every option-block
     initializer writes the header and build version (AnyPS5 only for the mutex's and runtime's), *unverified*;
     an ulthread is a scheduler thread on its own default stack (the context given is not used) and a runtime has
     no worker threads; at most 1024 objects (AGAIN past them); a queue's data live in its pool's work area (the
     kernel heap when none is given); a condition wait with a recursively held mutex, or any wait inside a
     guest-call, is refused; info records list waiting pthreads only, an ulthread owner by its address (type 2).
   - libSceFios2 (fios2.lisp): an op runs to its end when it is given (suspending holds none back, IsIdle is always 1, cancelling finds it done); an op's callback is not called; a directory is listed as it is read, not when opened; a FIOS create mode is not kept; archives (PSARC), overlays, I/O filters, the RAM cache's lookups, sceFiosResolve, debug dumps, printf and time stamps are stubs.
   - libc _Fltrounds (math.lisp): always 1 (round to nearest); the guest's x87 rounding control is not read.
   - libSceDbgAddressSanitizer (asan.lisp): no shadow memory (KytyPS5 maps it at #x10000000000, above the kit's
     4 GiB guest memory); __asan_init says so once. libSceSysmodule's Internal calls: every module is loaded
     (the HLE's) and unloads with success; LoadModuleByNameInternal finds no system module (ENOENT);
     IsCalledFromSysModule is 1 only in the game's own copies of sysmodule modules (whole image, not only code);
     GetModuleHandleInternal, MapLibcForLibkernel, PreloadModuleForLibkernel stay todos (no handle of an HLE
     module). libSceJobManager stays todos: its jobs are guest code (callbacks), and games ship the module.
   - libc's _s functions (libcs.lisp): the default runtime-constraint handler is 0 (AnyPS5 returns its default's
     address); a guest handler gets the message from one 64-byte buffer of the HLE's. _Sinh from |x| 18.738 on
     is y * e^|x| / 2 in doubles (an infinity past |x| 709 where the console scales, *unverified*); __udivti3 by
     zero says so and returns 0 (the console faults). ctime_s's local time is UTC. libSceAmpr's libc exports are
     libc's functions (one NID, one function). _new_setup keeps the game's primary and sized operators; its
     aligned ones are not used (said). sceLibcInternalBacktraceForGame says the heap's name, no backtrace.
   - libSceJson2 (net round 2): the four global handlers (null access, type mismatch, special float, element
     access failure) are kept and never called; Value::toString follows AnyPS5 ("array"/"object", appended;
     KytyPS5 replaces the text and serializes); an Array iterator is KytyPS5's pointer into the items; a
     String::substr past the end gives an empty String (the library throws); InitParameterRtti's allocator is
     the library's own object, the game's AllocParamRtti never called.
   - libSceNpManager (net round 2): every request operation completes at once SIGNED_OUT (KytyPS5's
     model: async requests return 0 and keep it for Poll/WaitAsync); request ids stay #x20000001+slot;
     sceNpSetNpTitleId keeps the id and secret, nothing reads them yet; sceNpCheckNpAvailability writes 4
     zero bytes (KytyPS5; AnyPS5 one) and answers SIGNED_OUT (AnyPS5 USER_NOT_FOUND).
   - libSceNpPartner001 (EA Access) answers 0 on misuse as KytyPS5 (AnyPS5 stops the program); no
     subscription. libSceGameLiveStreaming's Initialize/Terminate/GetCurrentStatus2/feedback count are
     KytyPS5's (no heap-size or state checks; AnyPS5 wants a heap of #x4000).
   - libSceNpEntitlementAccess eDXKe9FndlE (no name known) writes 2, KytyPS5's own guess, *unverified*.
   - libSceNpTrophy2 GetGroupInfoArray lists the groups in slot order (the base group first, then the
     set's order), KytyPS5 by id: the same when the set lists them ascending.
   - libSceCesCs: Shift_JIS's double-byte characters are refused (UNASSIGNED_CODE, said once): no JIS X
     0208 table is described yet; Windows-1252's five unassigned bytes are UNASSIGNED_CODE (WHATWG).
   - libSceNpCommon (net round 2): the heaps map no memory (their blocks come from the C library's heap, the
     size kept), _sceNpMalloc works before sceNpArchInit (AnyPS5 gives NULL); NpTitleId::Parse keeps the
     id's own two digits (AnyPS5 writes "_00"); a named Semaphore or EventFlag is never found (ENOENT);
     what the library throws on (use before Init, a secret not 128 bytes) is said once and left; the class
     vtables are this HLE's own (thunks); a game's allocator, a non-memory stream's Read/Write, a
     StreamCtx's Notify and a RefObject's own deleting destructor are guest-called; sceNpCreateThread keeps
     no priority, stack size or affinity; Time's Add* past the RTC range is said once and left; the
     callouts (they need an HLE thread), sceNpJsonParse*/ServerErrorJson* (callbacks of more than six
     arguments) and JsonNull::Clear stay stubs.
   - libSceNpManager, the rest (net round 2, [ANYPS5]'s model): the Int getters SIGNED_OUT; the internal
     and IdMapper requests are 64 live at most (AnyPS5 has no bound for IdMapper); in-game message
     contexts 16 and handles 64 here, a Prepare's callback not kept (never called in AnyPS5 either);
     ASM connections and requests not kept; game presence callbacks (8) never called; User::IsLoggedIn
     true for user.lisp's user though its account id is 0 (*unverified*: AnyPS5 asks only for the call);
     NpTicket::GetTicketData with no data gives 0 (AnyPS5 throws); the _sceNpManager*/_sceNpIpc* memory
     functions stay stubs (no prototype known: AnyPS5 has none).
4. **GDS** (ds_* with the GDS bit) is not modelled; one dispatch writes it. Proposal: a small buffer per queue,
   as Mesa does.
5. **Failing tests not caused by this work:** ps4_draw ("fmt 110592", its pixels match), x86_enc and
   x86_semall fail on main too ([#961](https://github.com/scarletnx/xspe/issues/961)). os.orbis has no kernel tests.

## Horizon IPC: hand declarations against the dumps

The stub import of 2026-12-10 ([ALLIPC], [SWGHIDRA] in docs/refs.md) compared xspe's hand-written commands with the
Switch-Ghidra-Guides dumps; 8 of the original 26 entries are now resolved: `nn::ngc::detail::IService` (`Check`,
`Mask`, `Check2`, `Mask2`) already declare `0x18` (`ProfanityFilterOption` = `(bytes #x14 4)` in
`src/os/horizon/ipc/ifaces.lisp`, tested in `tests/os/horizon/bringup_w6.lisp`),
`nn::audio::detail::IAudioInManager [5] OpenAudioInProtocolSpecified` uses AutoSelect buffers `[0x21, 0x22]` (the
dump's `[0x5, 0x6]` is an AutoSelect decomposition artifact per Switchbrew),
`nn::am::service::IApplicationFunctions` `[320]` / `[321]` now return zeroed `0x2` / `0x1` raw outputs (tested in
`tests/os/horizon/amsvc.lisp`), and `nn::fssrv::sf::IFileSystemProxy [800] GetAndClearErrorInfo` now zeroes both
inline `0x80` (`<21.0.0`) and the `[21.0.0+]` type-`0x1A` C pointer buffer when supplied (tested in
`tests/os/horizon/bringup_w6.lisp`). The remaining 18 entries differ: 17 have smaller declared `in` sizes than the
23.0.1 dump (accepted by `cmif.lisp`'s `ipc-counts` via `(>= *rq-raw-size* raw)` for both older-FW and 23.0.1 callers,
with the extra 23.0.1 fields not yet parsed) and 1 (`IPrepoService [90100]`) has a layout divergence because
Nintendo repurposed cmd `90100` from `[1.0-5.1] GetStorageUsage` (`out 0x10`, `buffers []`) to `[6.0+]
ReadAllReportFiles` (`out 0x8`, `buffers [0x6]`) while `30300` serves `[6.0+] GetStorageUsage`. Check each against
the SDK's or the sysmodule's code before changing it.

* nn::account::IAccountServiceForAdministrator [52] TrySelectUserWithoutInteraction (ns1/23.0.1): in 0x1, the dump 0x8
* nn::account::IAccountServiceForAdministrator [140] ListQualifiedUsers (ns1/23.0.1): in 0x0, the dump 0x8
* nn::account::IAccountServiceForAdministrator [401] GetPinCodeLength (ns1/23.0.1): in 0x0, the dump 0x10
* nn::account::IAccountServiceForApplication [52] TrySelectUserWithoutInteraction (ns1/23.0.1): in 0x1, the dump 0x8
* nn::account::IAccountServiceForSystemService [52] TrySelectUserWithoutInteraction (ns1/23.0.1): in 0x1, the dump 0x8
* nn::account::IAccountServiceForSystemService [110] StoreSaveDataThumbnail (ns1/23.0.1): in 0x10, the dump 0x18
* nn::account::IAccountServiceForSystemService [140] ListQualifiedUsers (ns1/23.0.1): in 0x0, the dump 0x8
* nn::account::IAccountServiceForSystemService [401] GetPinCodeLength (ns1/23.0.1): in 0x0, the dump 0x10
* nn::am::service::ILibraryAppletAccessor [90] Unknown90 (ns1/23.0.1): in 0x0, the dump 0x20
* nn::fssrv::sf::IFileSystemProxy [632] TestExternalKey (ns1/23.0.1): in 0x0, the dump 0x20
* nn::nfp::detail::IUser [25] StartDetectionWithFilter (ns1/23.0.1): in 0x8, the dump 0xC
* nn::prepo::detail::ipc::IPrepoService [10106] SaveReport (ns1/23.0.1): in 0x8, the dump 0x10
* nn::prepo::detail::ipc::IPrepoService [10107] SaveReportWithUser (ns1/23.0.1): in 0x18, the dump 0x20
* nn::prepo::detail::ipc::IPrepoService [20102] SaveSystemReport (ns1/23.0.1): in 0x8, the dump 0x10
* nn::prepo::detail::ipc::IPrepoService [20103] SaveSystemReportWithUser (ns1/23.0.1): in 0x18, the dump 0x20
* nn::prepo::detail::ipc::IPrepoService [90100] GetStorageUsageOld (ns1/23.0.1): out 0x10, the dump 0x8; buffers [], the dump [0x6]
* nn::socket::sf::IClient [32] RegisterResourceStatisticsName (ns1/23.0.1): in 0x8, the dump 0x10
* nn::streamplay::IUserShimScopedObject [9] GetWorkBufferSizes (ns2/23.0.1): in 0x2, the dump 0x8

## Switch lle

Where the nx lle boot (Hekate -> Atmosphère -> Horizon's sysmodules on the
modelled T210) stopped, branch `nxlle`, 2026-12-09.

### Harness

- Build the kit only through the gate (RAM is short):
  `~/.cache/xspe-kitgate.sh ninja -C build-nxlle kit.nx.a57.lle`.
  The build directory's `XSPE_A32_MODELS` is now `a9sys;arm7tdmi`
  (src/sys/nx/machine.cmake replaces an old `arm7tdmi` cache entry).
- Run: `T=7200 SD=$HOME/.cache/nxmle/sd-cal3.simg ~/.cache/nxlle-runs/run.sh NAME 20000 2`
  (copies the kit first, `--no-gpu`, log in `~/.cache/nxlle-runs/NAME.log`; a
  full run is about 70 minutes, usb's init about 10-25 minutes in).
- Service map: `python3 ~/.cache/nxlle-runs/svcmap2.py NAME.log > NAME.map`,
  then `diff fd98.map NAME.map` (fd98 is the reference before this work).
  Delete the logs once read (they reach 200+ MB); keep the maps.
- Useful greps: `nx soc: XUSB`, `i2c: 18h`, `nx soc: APE`, `APE mailbox`,
  `nx adsp`, `asid 000E` (usb), `svc 26` (Break, its buffer follows).
- Scoped tests: `ctest -R 'a32_(a9|v4t|v5|v6|two|vfp|sync|prog)$|nx_soc'`
  in build-nxlle (pass).

### usb (first blocker)

- Done: XUSB padctl/IPFS/PCI config/xHCI/device windows from the TRM
  (tools/isagen/t210gen.lisp -> src/dev/soc/tegra/gen/xusb.lisp, src/dev/soc/tegra/xusb.lisp):
  the device's PCI ID read, the UPHY PLL polls and EP_RELOAD now pass. usb's
  host side (7009_0000h) is never touched in these runs; the host Falcon's
  start is HLE (USBSTS.CNR) and its mailbox is not answered.
- Then usb probed the BM92T36 PD controller (I2C1 18h), got no acknowledge
  and aborted (run xu3: map identical to fd98's, usb GETs fatal:u).
- WIP on main (commit "WIP dev/bus/i2c: the BM92T36"). **Pending issue: with it the boot is worse than fd98** (usb stops after usb:pd/usb:pd:c and its dependants never start, see below); it is kept because power delivery must be modelled anyway, so resume from here: the part answers, but usb now
  registers only usb:pd and usb:pd:c and loops reading the alert pad (gpio
  session cmd 9, PK4) every 10 ms; hid, psc, fatal and the rest never
  start (ad4.map, ad5.map: worse than fd98). With PK4 low (ad3) it read
  ALERT_STATUS in a loop instead. The last change (a SYS_RESET reports a
  pull, ALERT bit 3, PK4 low while ALERT_STATUS is non-zero) was built but
  its run was stopped before usb's PD init: run it first.
- Next: find what usb's PD init waits for, from the I2C traffic only (no
  disassembly): which ALERT bits / STATUS1 bits after SYS_RESET (candidates:
  PLUGPULL, VSAFE (STATUS1 bit 10), SPDSNK) using [L4TBM92]'s state machine
  (bm92txx.c, around its alert handler) as the facts. If it cannot be
  settled, revert the PK4 drive or the part to get back to fd98's map and
  look at usb's fatal (result 265h) instead.

### audio (second blocker: ADSP)

- Done but never exercised (commit "WIP nx lle: the APE ... and the ADSP"):
  a9sys CP15/VFP, src/sys/nx/soc/ape.lisp (AMISC mailboxes, AMC EVP+ARAM,
  AGIC -> CCPLEX SPI 102/103), src/sys/nx/adsp (reset from CAR, bus, A9
  private GIC/timers, PL310, SMMU client AB8h). No run since usb changed
  reached audio's ADSP boot (ape1.audio.txt / fd98.audio.txt show the
  sequence: EVP writes at 702E_F700h, reset vector 8050_0000h, SHRD_MBOX[0]
  write, then a 5 s wait -> fatal 2153-1542).
- Next, once audio gets there: check `nx adsp: out of reset`, its
  exceptions (`nx adsp: exception`), `APE mailbox ... by the ADSP`. Expect
  missing Thumb-2 privileged forms (CPS, SRS/RFE, SUBS pc, lr) and the A9's
  MMU (only said once: short-descriptor walk needed if the firmware maps
  non-identity). Firmware may be run, never disassembled.
- Then the expected next blocker: acc:u1 for am.

## Q35

[src/sys/q35/README.md](../../src/sys/q35/README.md). SeaBIOS posts, OVMF (QEMU 11.1.2's edk2-x86_64-code.fd)
boots to the UEFI shell, q35_long64 and q35_pm86 pass.

1. **wattOS stops at Linux's `timer_irq_works`** (about 35G instructions, 50 minutes): a #GP with error 0182h,
   because IDT gates 2Ch, 30h-32h, 34h and 36h-3Fh are zero on the IDT's physical page (08901000h) while all the
   others are set. Likely an emulation bug in a 64-bit string op or bitop, or a write to the wrong page. Next:
   watch writes to physical 08901300h.
2. **Visopsys 0.92** stops at "Error -24 reading 1 sectors at 17, disk cd0": its READ(12) PIO packet puts the
   byte count limit in the FIS's LBA-mid expansion byte, so the limit is 0 and the ATAPI device aborts it, as
   QEMU's validate_bcl does (QEMU 11.1.2 itself does not boot this ISO). Proposal: keep the device as it is.
3. **Not done:** compatibility-mode SYSCALL, 1G pages, LA57, VME/PVI, IA-32e mode's 16-byte call gates (refused);
   SMM keeps the IA-32 state map; the OVMF vars flash is not written back to its file and pflash has no E8
   command; LOOP/INS/OUTS in 64-bit mode ignore address-size and segment-override prefixes; RAM top 128 GiB.
4. **Unverified:** the 16-bit TSS switch keeps the upper halves of EFLAGS and the general registers; the [SDM3]
   sections used for call gates, VM86 and the I/O bit map.

## MAME oracle coverage

Tracking classic arcade, home-computer and console hardware parity using MAME hardware behaviour as the oracle (see also [Classic MAME CPUs](isa.md#classic-mame-cpus)). Every machine added under `src/sys/` is active (zero skeletons), with unit, lowered and executable kit tests.

Completed waves (71 active machines, 49 `src/dev/` packages):

- [x] **Wave 1** (4 shared `src/dev/` chips + 4 boards): `dev/video/tms9918`, `dev/audio/ay8910`, `dev/audio/sn76489`, `dev/io/i8255`; `sys/msx1`, `sys/coleco`, `sys/zxspec`, `sys/midway8080`.
- [x] **Wave 2** (4 shared `src/dev/` chips + 5 boards): `dev/video/mc6845`, `dev/audio/ym2151`, `dev/audio/msm6295`, `dev/io/m6522`; `sys/sg1000`, `sys/cpc`, `sys/apple2`, `sys/bbcmicro`, `sys/cps1`.
- [x] **Wave 3** (`src/isa/m6809` + 2 shared `src/dev/` chips + 4 boards): `isa/m6809`, `dev/io/m6821`, `dev/audio/pokey`; `sys/williams`, `sys/vectrex`, `sys/atari800`, `sys/coco`.

Remaining high-leverage shared `src/dev/` peripheral chips:

- [ ] `dev/audio/ym2610` / OPN family (`ym2203`, `ym2608`, `ym2610`: 4-op FM + SSG via `dev/audio/ay8910` + ADPCM-A/B for `neogeo`, PC-88/98, Taito F2/B/Z)
- [ ] `dev/audio/sid` (MOS 6581/8580 3-voice resonant-filter synthesizer, promotable with `sys/c64`)
- [ ] `dev/audio/namcowsg` (3-channel 4-bit wavetable PSG for early Z80 arcade boards)
- [ ] `dev/k052109` / `dev/k051960` (Konami tilemap & sprite ASIC pair for 6809/68000 arcade boards)
- [ ] `dev/saa1099` (Philips 6-channel stereo PSG for SAM Coupe and classic sound cards)
- [ ] `dev/z80ctc` / `dev/z80pio` / `dev/z80sio` (Z80 daisy-chain counter/timer & I/O family)
- [ ] `dev/mc68901` (MFP timer/IRQ/USART, promotable from `sys/st` for X68000)

Remaining iconic board families:

- [ ] `sms` (Master System / Game Gear: Z80 + Mode 4 VDP extension + `dev/audio/sn76489`)
- [ ] `snes` (16-bit `w65c816` console: PPU Mode 0–7 + DMA/HDMA + `isa/spc700` audio subsystem)
- [ ] `cps2` (68000 + Z80 QSound + CPS-2 object/scroll PPU extension on `sys/cps1`)
- [ ] `segas16` (System 16 / Super Scaler: 68000 + Z80 + `dev/audio/ym2151` + `dev/io/i8255` + Sega PCM)
- [ ] `namco_z80` / `galaxian` (classic Z80 28x36 scrolling tilemap + sprite + `dev/audio/namcowsg` arcade family)
- [ ] `konami_gx` / `konami_6809` (6809 / 68000 Konami arcade family using `isa/m6809` + `dev/audio/ym2151` + `dev/k052109`)
- [ ] `taitof2` (68000 + Z80 + TC0100SCN/TC0200OBJ + `dev/audio/ym2610` arcade board)
- [ ] `atari_vec` (6502 DVG/AVG vector arcade family reusing `dev/audio/pokey`)
- [ ] `x68000` (Sharp X68000: 68000 + `dev/audio/ym2151` + `dev/audio/msm6295` + `dev/mc68901` + 512x512 multi-layer video)
- [ ] `pc98` (NEC PC-9801/9821: x86 + `dev/io/i8255` + uPD7220 GDC + `dev/ym2608`)
- [ ] `naomi` / `stv` (SH-4 / SH-2 arcade boards sharing core silicon with `sys/dreamcast` and `sys/saturn`)
- [ ] `seattle` (Midway MIPS + 3dfx Voodoo `sst1`/`voodoo2` arcade hardware)

## Open GitHub issues

- [#50](https://github.com/scarletnx/xspe/issues/50) — lv2: cellJpgDec (through FFmpeg's mjpeg), and gethostbyname/inet_pton for sys_net (`src/lib`)
- [#60](https://github.com/scarletnx/xspe/issues/60) — lv2: sys_net's socket calls are unknown NIDs that answer 0
- [#105](https://github.com/scarletnx/xspe/issues/105) — ps2: the debug console drops the character that follows a full 255-character line (`src/sys/ps2/io.lisp`)
- [#156](https://github.com/scarletnx/xspe/issues/156) — os/horizon: the long file names of a game in a save, mapped for an 8.3 host (`src/os/horizon/fs/files.lisp`)
- [#196](https://github.com/scarletnx/xspe/issues/196) — ps3: a disc game's boot to its first menu (game-e956814f)
- [#201](https://github.com/scarletnx/xspe/issues/201) — ps3: a game's audio breaks in the kit's own output (clicks and gaps)
- [#208](https://github.com/scarletnx/xspe/issues/208) — ps3: a disc game's boot to its first menu (game-d4b22901) (`src/isa/spu`)
- [#299](https://github.com/scarletnx/xspe/issues/299) — vu: a VU1 path wants a MAC other than 4 cycles back (a racing game's depth quad)
- [#387](https://github.com/scarletnx/xspe/issues/387) — ps2: five ps2autotests programs print what the console did not (cop0 performance, fpu branchdelay, muldiv, sqrt, vu0 transfer)
- [#389](https://github.com/scarletnx/xspe/issues/389) — ps3: Amberlith's libc and socket families fail five cases in the kit (snprintf's INF and nan, sin and cos at 24 and 25 ulp, loopback sockets)
- [#447](https://github.com/scarletnx/xspe/issues/447) — sys/gbc: what the Color still lacks (power-on values, vblank_stat_intr-C, cgb_sound, the boot ROM's palettes)
- [#448](https://github.com/scarletnx/xspe/issues/448) — sys/nes: AccuracyCoin's PPU corners and blargg's remaining NES cases
- [#449](https://github.com/scarletnx/xspe/issues/449) — sys/gb: mooneye's PPU timings, oam_bug and dmg_sound's wave RAM
- [#450](https://github.com/scarletnx/xspe/issues/450) — sys/ps1: a game aborts (SIGABRT) when its window is closed, and KIT_PAD_LIVE's close does nothing in --headless
- [#451](https://github.com/scarletnx/xspe/issues/451) — ps1: two R3000A timings only a console can give (the write queue's drain, whether loads block)
- [#452](https://github.com/scarletnx/xspe/issues/452) — ps1 cdrom: three games stop at --cd-read-speed 4 and above (`docs/run.md`)
- [#454](https://github.com/scarletnx/xspe/issues/454) — sys/gc: the next GameCube pieces (the DSP, discs, ppcx86 for Gekko), then Wii and Wii U
- [#455](https://github.com/scarletnx/xspe/issues/455) — sys/psp: the cpu cases pspautotests still fails (kernel mode, the data cache, the VFPU's prefix replay, the MTVC to BVT latency)
- [#456](https://github.com/scarletnx/xspe/issues/456) — sys/nds: Amberlith's memory card case needs a FAT image behind DLDI
- [#459](https://github.com/scarletnx/xspe/issues/459) — ps2: FILEIO's 2200 protocol for mc0:/mc1: paths
- [#563](https://github.com/scarletnx/xspe/issues/563) — sys/flash, isa/avm1, isa/avm2: Flash Player support (SWF, AVM1, AVM2) and remaining gaps (`src/lib/swf.lisp`, `src/lib/abc.lisp`, `src/lib/inflate.lisp`)
- [#564](https://github.com/scarletnx/xspe/issues/564) — ps3: --control's shot never writes (no presenter is open) while the PS3's presenter shows frames (`src/run/machine.lisp`, `src/sys/ps3/present.lisp`)
- [#580](https://github.com/scarletnx/xspe/issues/580) — gx: #503's MEM1 page check costs 16 host instructions per guest instruction; the local cuts
- [#653](https://github.com/scarletnx/xspe/issues/653) — n64: the RDP on its own unit, kept for games whose CPU writes big RDP lists
- [#742](https://github.com/scarletnx/xspe/issues/742) — sys/ps2: SIF-DELIVER reads past a 16-word packet slot (trap at iop.lisp:114 on a game's boot)
- [#799](https://github.com/scarletnx/xspe/issues/799) — xspe: what stops our games
- [#843](https://github.com/scarletnx/xspe/issues/843) — ps4: 11 of Amberlith's reference cases fail on the x86 guest
- [#950](https://github.com/scarletnx/xspe/issues/950) — mii: the Mii's picture (a user's bust), for a menu that shows users (`src/lib/mii`, `src/os/horizon/service/accpic.lisp`)
- [#982](https://github.com/scarletnx/xspe/issues/982) — ps3 hle: cellSysmoduleIsLoaded says loaded after an unload (`src/sys/ps3/lv2/sysutil.lisp`, `src/sys/vita/hle/kernel.lisp`)
- [#988](https://github.com/scarletnx/xspe/issues/988) — ps3: lle, step 1: the PUP's lv2_kernel.self on an LV1 the host answers (`src/sys/ps3/machine.cmake`, `docs/run.md`, `docs/design.md`)
- [#1051](https://github.com/scarletnx/xspe/issues/1051) — PS3: PSL1GHT's rsxtest stalls in its flip wait and its cube is not drawn
