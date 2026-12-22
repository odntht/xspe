/* mkxsx.c - Xbox Series X|S executables of our own: PE32+ images that import the console's DLLs.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The fixtures of the xsx machine's tests (tests/sys/xsx): nothing in them
 * comes from a console, a game or Microsoft. Each is an x86-64 PE32+ image
 * ([PECOFF]) with its ImageBase at 140000000h, above the 4 GiB the loader
 * maps, so the loader must rebase it with its base relocations:
 *
 *   rva     file    what
 *   0x0000  0x0000  the MS-DOS header (e_lfanew 40h), "PE\0\0", the COFF header, the PE32+
 *                   optional header, three section headers
 *   0x1000  0x1000  .text: the code, the entry at its start
 *   0x2000  0x2000  .idata: the import descriptors, the lookup tables, the IAT, the names
 *   0x3000  0x3000  .data: a 64-bit pointer to .text (a DIR64 relocation), scratch
 *   0x4000  0x4000  .reloc: one block of base relocations
 *
 * The code follows Microsoft's x64 convention ([MSX64ABI]): arguments in
 * RCX, RDX, R8, R9, 32 bytes of home space, RSP + 8 a multiple of 16 at a
 * call. Each check that fails returns its own code from the entry (the
 * program's exit code); every check passed returns 42.
 *
 *   xload.exe: XGameRuntimeInitialize() is S_OK; XMemAlloc(64, 0) is not NULL and its memory is zero;
 *              XMemFree of it; an unknown export of xgameruntime.dll returns 0; xaudio2_9.dll's
 *              ordinal 23 (a stub) returns 0; the .data pointer equals the rebased .text.
 *   xmem.exe:  XMemSetAllocationHooks(f, NULL) is E_INVALIDARG; XMemGetAllocationHooks(&a, &f) is
 *              S_OK; a(32, 0) (the default allocator, called through its pointer) is not NULL; the
 *              block freed with f and a(32, 0) again gives the same block (first fit); XMemGetAll-
 *              ocationHooks(NULL, &f) is E_POINTER.
 *   xvirt.exe: XMemGetPageSize's sizes; XMemVirtualAlloc reserves 30000h bytes of 64 KiB pages,
 *              64 KiB aligned, which XMemVirtualQuery says are reserved; two physical pages
 *              allocated and mapped there; the first one mapped again at the third granule
 *              (XMemMapPhysicalPagesScatter) shows the first's write; a mapped page is not freed;
 *              the working set counts the two pages; unmapped, the granule reads zero; the pages
 *              freed; a commit of the second granule (MEM_COMMIT, XMemFlags 3); the reservation
 *              released (MEM_FREE); XMemTransferMemory lowers the title's limit by 2 MiB;
 *              no tools memory; the default allocator's large and small blocks.
 *   xtask.exe: a Manual queue's callback runs when dispatched (and only then), a delayed one when
 *              its time comes; a bad port is E_INVALIDARG; a terminate with WAIT delivers what is
 *              queued canceled, a submit after it is E_ABORT; an Immediate queue runs it in the
 *              submit; the process's queue runs it after the submit; XAsyncRun's work and completion
 *              routine; a provider's Begin, E_PENDING, one schedule (a second is E_UNEXPECTED), its
 *              DoWork when its Manual queue is dispatched, its Cleanup; the offline user (added,
 *              its local id, its gamertag and a small buffer); the device type, the analytics
 *              version, the sandbox, the locale, the title id's E_POINTER.
 *   xlife.exe: InitializeApiImplEx is S_OK; the app state notifications' tokens (A9900001h up, shared by
 *              the two kinds, a null routine 87); XMemAllocatePhysical's errors, its id, the statistics,
 *              XMemMapVirtual's errors and its mapping (a write shows through a second mapping), the
 *              title's memory, a mapped allocation not freed, XMemUnmapVirtual, XMemFreePhysical.
 *   xuser.exe: the offline user; the gamer picture (70 bytes, the PNG signature, a small buffer asked
 *              again, no user E_INVALIDARG); the token and signature in 8-bit and 16-bit text (the
 *              sizes, the header, its two addresses set into the copy, the first characters); a
 *              resolve with no UI and a null url; a sign-out deferral and its reused slot; change
 *              events' tokens 1 and 2 and Unregister.
 *   xapi.exe:  QueryApiImpl: its errors, *out cleared, the areas' objects and their slots called with the
 *              arguments one place down (the stack ones too), IUnknown's slots, the gamertag's own
 *              interface of the user's API.
 *   xsave.exe: XGameSave's in-memory store: provider names (null user, empty, dots), the quota, containers
 *              (the sanitised name, enumeration, prefix on the raw name, GetContainerInfo's E_GS_CONTAINER_NOT_IN_SYNC),
 *              an update's writes and deletes, blob info, blob data (the layout, a small buffer, a missing blob, the
 *              async read), a container deleted, a second provider of one configuration, the table's slot 13, the
 *              folder (E_NOT_SUPPORTED).
 *   xmisc.exe: the offline areas of QueryApiImpl: the network's port, hint and security information, the store's
 *              context, game license, package id and status slots, the game UI's text entry, the persistent local
 *              storage, the HDR and shell, the speech stream.
 *   xbl.exe:   XSAPI's Xbl calls: the scid, the context, the profile, the gamertag, the presence, the achievements (an
 *              empty id, the unlocked list, the whole list, skip, an unknown one), a statistic's value, a multiplayer
 *              session's join, close and leave.
 *   ffx.exe:   the FidelityFX upscaler's context; a flat 2x2 image dispatched to 4x4 (every pixel flat, the frame hash
 *              of the flat image); the render size of quality mode 1 at 1920x1080 (1280x720); destroy, and destroy again;
 *              a configure with sharpness 1.0 and sharpening on makes the next dispatch RUNTIME_ERROR (3, refused).
 *
 *   xthread.exe: two CreateThread threads (their records, ids, TLS pointers and exit codes 77 and 5),
 *              the main thread's Sleep rounds until both have run; CloseHandle once, then again.
 *   xsync.exe:  an event (manual), a mutex handed to a worker, a semaphore of maximum 2, TlsAlloc, TlsFree,
 *              WaitForMultipleObjects (xsync_fn in the code below).
 *   xfile.exe: the title's files on G: (read only): CreateFileW, GetFileSizeEx, ReadFile, SetFilePointerEx, the
 *              error of a seek before the start, GetFileAttributesW (a folder, another case, a missing name),
 *              the refused write and delete, another drive, FindFirstFileW/FindNextFileW/FindClose, the CRT's
 *              fopen, fread, fclose, _wfopen_s, _open, _read, _close, _wstat64 and remove.
 *
 * usage: mkxsx DIR
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#ifdef _WIN32
#include <direct.h>
#define mkxsx_mkdir(p) _mkdir(p)
#else
#define mkxsx_mkdir(p) mkdir((p), 0755)
#endif

#define IMAGE_SIZE 0x5000
static uint8_t img[IMAGE_SIZE];
static uint32_t pc;                 /* the next code byte's rva */

static void w16(uint32_t at, uint16_t v) { img[at] = v; img[at + 1] = v >> 8; }
static void w32(uint32_t at, uint32_t v) { w16(at, v); w16(at + 2, v >> 16); }
static void w64(uint32_t at, uint64_t v) { w32(at, (uint32_t)v); w32(at + 4, (uint32_t)(v >> 32)); }
static void put(const char *bytes, int n) { memcpy(img + pc, bytes, n); pc += n; }
static void b1(uint8_t v) { img[pc++] = v; }
static void d32(uint32_t v) { w32(pc, v); pc += 4; }

/* call [rip + slot] */
static void call_slot(uint32_t slot) { b1(0xFF); b1(0x15); d32(slot - (pc + 4)); }
/* the failure block: mov eax, code; add rsp, 40; ret (10 bytes) */
static void fail(uint32_t code) { b1(0xB8); d32(code); put("\x48\x83\xC4\x28\xC3", 5); }
/* jcc over the failure block: return CODE unless the condition (the opcode JCC, short form) holds */
static void unless(uint8_t jcc, uint32_t code) { b1(jcc); b1(10); fail(code); }

#define JZ 0x74
#define JNZ 0x75

/* registers by number; the helpers below emit 64-bit forms */
enum { RAX, RCX, RDX, RBX, RSP, RBP, RSI, RDI, R8, R9 };
static void rex(int r, int b) { b1(0x48 | (r >= 8 ? 4 : 0) | (b >= 8 ? 1 : 0)); }
/* mov r, imm64 */
static void movi(int r, uint64_t v) { rex(0, r); b1(0xB8 + (r & 7)); w64(pc, v); pc += 8; }
/* lea r, [rip + rva] */
static void lea(int r, uint32_t rva) { rex(r, 0); b1(0x8D); b1(0x05 | (r & 7) << 3); d32(rva - (pc + 4)); }
/* mov r, [rip + rva] */
static void ld(int r, uint32_t rva) { rex(r, 0); b1(0x8B); b1(0x05 | (r & 7) << 3); d32(rva - (pc + 4)); }
/* mov [rip + rva], r */
static void st(uint32_t rva, int r) { rex(r, 0); b1(0x89); b1(0x05 | (r & 7) << 3); d32(rva - (pc + 4)); }
/* add r, imm32 */
static void addi(int r, uint32_t v) { rex(0, r); b1(0x81); b1(0xC0 | (r & 7)); d32(v); }
/* cmp rax, imm32 (sign-extended) */
static void cmpi(uint32_t v) { b1(0x48); b1(0x3D); d32(v); }
/* cmp rax, r */
static void cmpr(int r) { rex(r, 0); b1(0x39); b1(0xC0 | (r & 7) << 3); }
/* cmp rax, [rip + rva] */
static void cmpm(uint32_t rva) { b1(0x48); b1(0x3B); b1(0x05); d32(rva - (pc + 4)); }
/* mov rax, [rax + disp32] */
static void ldx(uint32_t disp) { b1(0x48); b1(0x8B); b1(0x80); d32(disp); }
/* mov eax, [rax + disp32] (zero-extended) */
static void ldx32(uint32_t disp) { b1(0x8B); b1(0x80); d32(disp); }
/* mov qword [rax], rcx */
static void stx(void) { put("\x48\x89\x08", 3); }
/* mov qword [rsp + 32], imm32: the 5th argument */
static void arg5(uint32_t v) { put("\x48\xC7\x44\x24\x20", 5); d32(v); }
/* movzx eax, al */
static void bool_eax(void) { put("\x0F\xB6\xC0", 3); }
/* return CODE unless eax equals V */
static void want32(uint32_t v, uint32_t code) { b1(0x3D); d32(v); unless(JZ, code); }
/* return CODE unless rax equals V (imm32, sign-extended) */
static void want(uint32_t v, uint32_t code) { cmpi(v); unless(JZ, code); }
/* call the import slot with up to four integer arguments */
static void call4(uint32_t slot, uint64_t a, uint64_t b, uint64_t c, uint64_t d)
{
    movi(RCX, a); movi(RDX, b); movi(R8, c); movi(R9, d); call_slot(slot);
}

/* the imports: (dll, name or NULL, ordinal) */
struct imp { const char *dll; const char *name; int ordinal; uint32_t slot; };

static void headers(void)
{
    memset(img, 0, sizeof img);
    img[0] = 'M'; img[1] = 'Z';
    w32(0x3C, 0x40);
    memcpy(img + 0x40, "PE\0\0", 4);
    uint32_t c = 0x44;
    w16(c, 0x8664); w16(c + 2, 4); w16(c + 16, 240); w16(c + 18, 0x0022);
    uint32_t o = c + 20;
    w16(o, 0x20B);
    w32(o + 16, 0x1000);                       /* AddressOfEntryPoint */
    w32(o + 20, 0x1000);
    w64(o + 24, 0x140000000ull);               /* ImageBase */
    w32(o + 32, 0x1000); w32(o + 36, 0x1000);  /* SectionAlignment, FileAlignment */
    w16(o + 40, 10); w16(o + 48, 10);
    w32(o + 56, IMAGE_SIZE); w32(o + 60, 0x1000);
    w16(o + 68, 3);                            /* the console subsystem */
    w16(o + 70, 0x0160);                       /* high-entropy VA, dynamic base, NX compatible */
    w64(o + 72, 0x100000); w64(o + 80, 0x1000); w64(o + 88, 0x100000); w64(o + 96, 0x1000);
    w32(o + 108, 16);
    uint32_t s = o + 240;
    static const char *names[4] = { ".text", ".idata", ".data", ".reloc" };
    static const uint32_t flags[4] = { 0x60000020, 0xC0000040, 0xC0000040, 0x42000040 };
    for (int i = 0; i < 4; i++) {
        uint32_t h = s + 40 * i;
        memcpy(img + h, names[i], strlen(names[i]));
        w32(h + 8, 0x1000); w32(h + 12, 0x1000 * (i + 1)); w32(h + 16, 0x1000); w32(h + 20, 0x1000 * (i + 1));
        w32(h + 36, flags[i]);
    }
}

/* the import directory at 0x2000 for IMPS (grouped by dll, in order); sets each slot's rva */
static void imports(struct imp *imps, int n)
{
    uint32_t o = 0x44 + 20;
    int ndll = 0;
    for (int i = 0; i < n; i++)
        if (i == 0 || strcmp(imps[i].dll, imps[i - 1].dll) != 0) ndll++;
    uint32_t desc = 0x2000, lookup = 0x2000 + 20 * (ndll + 1), iat = lookup + 8 * (n + ndll),
             str = iat + 8 * (n + ndll);
    w32(o + 112 + 8 * 1, desc); w32(o + 112 + 8 * 1 + 4, 20 * (ndll + 1));
    w32(o + 112 + 8 * 12, iat); w32(o + 112 + 8 * 12 + 4, 8 * (n + ndll));
    for (int i = 0; i < n; i++) {
        if (i == 0 || strcmp(imps[i].dll, imps[i - 1].dll) != 0) {
            if (i > 0) { lookup += 8; iat += 8; }  /* the previous dll's terminating entries */
            w32(desc, lookup); w32(desc + 12, str); w32(desc + 16, iat);
            desc += 20;
            strcpy((char *)img + str, imps[i].dll);
            str += (uint32_t)strlen(imps[i].dll) + 2 & ~1u;
        }
        uint64_t e;
        if (imps[i].name) {
            e = str;
            w16(str, 0);
            strcpy((char *)img + str + 2, imps[i].name);
            str += (uint32_t)strlen(imps[i].name) + 4 & ~1u;
        } else {
            e = (1ull << 63) | (uint64_t)imps[i].ordinal;
        }
        w64(lookup, e); w64(iat, e);
        imps[i].slot = iat;
        lookup += 8; iat += 8;
    }
}

/* the .data pointer to .text, and its DIR64 relocation */
static void relocs(void)
{
    uint32_t o = 0x44 + 20;
    w64(0x3000, 0x140001000ull);
    w32(0x4000, 0x3000); w32(0x4004, 12); w16(0x4008, (10 << 12) | 0); w16(0x400A, 0);
    w32(o + 112 + 8 * 5, 0x4000); w32(o + 112 + 8 * 5 + 4, 12);
}

/* the end: lea rax, [rip + .text]; cmp rax, [rip + 0x3000]; unless equal 99; eax 42 */
static void finish(void)
{
    b1(0x48); b1(0x8D); b1(0x05); d32(0x1000 - (pc + 4));
    b1(0x48); b1(0x3B); b1(0x05); d32(0x3000 - (pc + 4));
    unless(JZ, 99);
    b1(0xB8); d32(42);
    put("\x48\x83\xC4\x28\xC3", 5);
}

static int save(const char *dir, const char *name)
{
    char path[4096];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    FILE *f = fopen(path, "wb");
    if (!f || fwrite(img, 1, sizeof img, f) != sizeof img || fclose(f) != 0) {
        fprintf(stderr, "mkxsx: cannot write %s\n", path);
        return 1;
    }
    return 0;
}

static int xload(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XGameRuntimeInitialize", 0, 0 },
        { "xgameruntime.dll", "XMemAlloc", 0, 0 },
        { "xgameruntime.dll", "XMemFree", 0, 0 },
        { "xgameruntime.dll", "XNoSuchExportForTheTest", 0, 0 },
        { "xaudio2_9.dll", NULL, 23, 0 },   /* Xma2DecodePacket: a stub (the decoder is not described) */
    };
    headers();
    imports(imps, 5);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);                       /* sub rsp, 40 */
    call_slot(imps[0].slot);
    put("\x85\xC0", 2); unless(JZ, 1);                /* S_OK */
    b1(0xB9); d32(64); put("\x31\xD2", 2);            /* ecx 64, edx 0 */
    call_slot(imps[1].slot);
    put("\x48\x85\xC0", 3); unless(JNZ, 2);           /* not NULL */
    put("\x48\x89\x44\x24\x20", 5);                   /* mov [rsp + 32], rax */
    put("\x48\x83\x38\x00", 4); unless(JZ, 3);        /* its first qword is 0 */
    put("\x48\x83\x78\x38\x00", 5); unless(JZ, 4);    /* its last qword is 0 */
    put("\x48\x8B\x4C\x24\x20\x31\xD2", 7);           /* rcx the block, edx 0 */
    call_slot(imps[2].slot);
    b1(0xB8); d32(0x77);                              /* eax 77h: the unknown import must clear it */
    call_slot(imps[3].slot);
    put("\x48\x85\xC0", 3); unless(JZ, 5);
    b1(0xB8); d32(0x77);
    call_slot(imps[4].slot);                          /* the stub by ordinal: 0 */
    put("\x48\x85\xC0", 3); unless(JZ, 6);
    finish();
    return save(dir, "xload.exe");
}

static int xmem(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XMemSetAllocationHooks", 0, 0 },
        { "xgameruntime.dll", "XMemGetAllocationHooks", 0, 0 },
    };
    headers();
    imports(imps, 2);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* XMemSetAllocationHooks(&scratch, NULL): E_INVALIDARG */
    b1(0x48); b1(0x8D); b1(0x0D); d32(0x3100 - (pc + 4));  /* lea rcx, [rip + 0x3100] */
    put("\x31\xD2", 2);
    call_slot(imps[0].slot);
    b1(0x3D); d32(0x80070057); unless(JZ, 1);              /* cmp eax, E_INVALIDARG */
    /* XMemGetAllocationHooks(0x3100, 0x3108): S_OK */
    b1(0x48); b1(0x8D); b1(0x0D); d32(0x3100 - (pc + 4));
    b1(0x48); b1(0x8D); b1(0x15); d32(0x3108 - (pc + 4));  /* lea rdx, [rip + 0x3108] */
    call_slot(imps[1].slot);
    put("\x85\xC0", 2); unless(JZ, 2);
    /* a(32, 0) */
    b1(0xB9); d32(32); put("\x31\xD2", 2);
    call_slot(0x3100);
    put("\x48\x85\xC0", 3); unless(JNZ, 3);
    b1(0x48); b1(0x89); b1(0x05); d32(0x3110 - (pc + 4));  /* mov [rip + 0x3110], rax */
    /* f(block, 0) */
    put("\x48\x89\xC1\x31\xD2", 5);                        /* mov rcx, rax; edx 0 */
    call_slot(0x3108);
    /* a(32, 0) again: the same block */
    b1(0xB9); d32(32); put("\x31\xD2", 2);
    call_slot(0x3100);
    b1(0x48); b1(0x3B); b1(0x05); d32(0x3110 - (pc + 4));  /* cmp rax, [rip + 0x3110] */
    unless(JZ, 4);
    /* XMemGetAllocationHooks(NULL, 0x3108): E_POINTER */
    put("\x31\xC9", 2);
    b1(0x48); b1(0x8D); b1(0x15); d32(0x3108 - (pc + 4));
    call_slot(imps[1].slot);
    b1(0x3D); d32(0x80004003); unless(JZ, 5);
    finish();
    return save(dir, "xmem.exe");
}

static int xvirt(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XMemGetPageSize", 0, 0 },
        { "xgameruntime.dll", "XMemVirtualQuery", 0, 0 },
        { "xgameruntime.dll", "XMemAllocatePhysicalPages", 0, 0 },
        { "xgameruntime.dll", "XMemMapPhysicalPages", 0, 0 },
        { "xgameruntime.dll", "XMemMapPhysicalPagesScatter", 0, 0 },
        { "xgameruntime.dll", "XMemFreePhysicalPages", 0, 0 },
        { "xgameruntime.dll", "XMemGetWorkingSetStatistics", 0, 0 },
        { "xgameruntime.dll", "XMemUnmapPhysicalPages", 0, 0 },
        { "xgameruntime.dll", "XMemVirtualFree", 0, 0 },
        { "xgameruntime.dll", "XMemTransferMemory", 0, 0 },
        { "xgameruntime.dll", "XMemIsToolsMemAvailable", 0, 0 },
        { "xgameruntime.dll", "XMemAllocDefault", 0, 0 },
        { "xgameruntime.dll", "XMemFreeDefault", 0, 0 },
        { "xmem.dll", "XMemVirtualAlloc", 0, 0 },
    };
    enum { PAGESIZE, QUERY, ALLOCPP, MAPPP, SCATTER, FREEPP, WSSTATS, UNMAPPP, VFREE, TRANSFER, TOOLS,
           ALLOCDEF, FREEDEF, VALLOC };
    /* .data: P the reservation, N the page count, PAGES two page numbers, ADDRS one address, Q a
       query's XMEM_MEMORY_BASIC_INFORMATION, WS the working set statistics, B1 B2 two heap blocks */
    const uint32_t P = 0x3100, N = 0x3120, PAGES = 0x3130, ADDRS = 0x3140, Q = 0x3200, WS = 0x3300,
                   B1 = 0x3400, B2 = 0x3408;
    headers();
    imports(imps, 14);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* the page sizes of the XMem flags */
    call4(imps[PAGESIZE].slot, 0x20000000, 0, 0, 0); want(0x10000, 1);
    call4(imps[PAGESIZE].slot, 0x40000000, 0, 0, 0); want(0x400000, 2);
    /* P = XMemVirtualAlloc(NULL, 30000h, MEM_RESERVE | the 64 KiB pages, 0, PAGE_READWRITE) */
    arg5(4); call4(imps[VALLOC].slot, 0, 0x30000, 0x20402000, 0);
    put("\x48\x85\xC0", 3); unless(JNZ, 3);
    st(P, RAX);
    put("\xA9\xFF\xFF\x00\x00", 5); unless(JZ, 4);          /* test eax, FFFFh */
    /* XMemVirtualQuery(NULL, P, Q): reserved, 30000h bytes, from P */
    movi(RCX, 0); ld(RDX, P); lea(R8, Q); call_slot(imps[QUERY].slot); want(1, 5);
    lea(RAX, Q); ldx32(0x20); want(0x2000, 6);
    lea(RAX, Q); ldx(0x18); want(0x30000, 7);
    lea(RAX, Q); ldx(0x08); cmpm(P); unless(JZ, 8);
    /* two physical pages */
    movi(RAX, 2); st(N, RAX);
    movi(RCX, 0); lea(RDX, N); lea(R8, PAGES); call_slot(imps[ALLOCPP].slot); want(1, 9);
    ld(RAX, PAGES); put("\x48\x85\xC0", 3); unless(JNZ, 10);
    /* mapped at P: XMemMapPhysicalPages(P, 2, PAGES) is P */
    ld(RCX, P); movi(RDX, 2); lea(R8, PAGES); call_slot(imps[MAPPP].slot); cmpm(P); unless(JZ, 11);
    /* a write through P; the first page mapped again at P + 20000h (scatter); the write shows there */
    ld(RAX, P); movi(RCX, 0x1234); stx();
    ld(RAX, P); addi(RAX, 0x20000); st(ADDRS, RAX);
    lea(RCX, ADDRS); movi(RDX, 1); lea(R8, PAGES); call_slot(imps[SCATTER].slot); want(1, 12);
    ld(RAX, P); ldx(0x20000); want(0x1234, 13);
    /* a mapped page is not freed */
    movi(RCX, 2); lea(RDX, PAGES); call_slot(imps[FREEPP].slot); want(0, 14);
    /* the working set: two physical pages */
    movi(RCX, 0); lea(RDX, WS); call_slot(imps[WSSTATS].slot); want(1, 15);
    lea(RAX, WS); ldx32(0x24); want(2, 16);
    /* every mapping unmapped: P's bytes are its own again, zero (nothing copied) */
    ld(RCX, P); movi(RDX, 3); call_slot(imps[UNMAPPP].slot); want(1, 17);
    ld(RAX, P); ldx(0); want(0, 18);
    movi(RCX, 2); lea(RDX, PAGES); call_slot(imps[FREEPP].slot); want(1, 19);
    /* a commit of the second granule */
    ld(RCX, P); addi(RCX, 0x10000); movi(RDX, 0x10000); movi(R8, 0x1000); movi(R9, 0); arg5(4);
    call_slot(imps[VALLOC].slot);
    ld(RCX, P); addi(RCX, 0x10000); cmpr(RCX); unless(JZ, 20);
    movi(RCX, 0); ld(RDX, P); addi(RDX, 0x10000); lea(R8, Q); call_slot(imps[QUERY].slot);
    lea(RAX, Q); ldx32(0x20); want(0x1000, 21);
    lea(RAX, Q); ldx(0x30); want(3, 22);
    /* released: free */
    ld(RCX, P); movi(RDX, 0); movi(R8, 0x8000); call_slot(imps[VFREE].slot); bool_eax(); want(1, 23);
    movi(RCX, 0); ld(RDX, P); lea(R8, Q); call_slot(imps[QUERY].slot);
    lea(RAX, Q); ldx32(0x20); want(0x10000, 24);
    /* 1 byte transferred is 2 MiB less of the title's limit */
    call4(imps[TRANSFER].slot, 0, 1, 0, 0); want(1, 25);
    movi(RCX, 0); lea(RDX, WS); call_slot(imps[WSSTATS].slot);
    lea(RAX, WS); ldx(0); movi(RCX, 0x280000000ull + 0xE0000000ull - 0x200000); cmpr(RCX); unless(JZ, 26);
    call4(imps[TOOLS].slot, 0, 0, 0, 0); want(0, 27);
    /* the default allocator: a large block and a small one, zeroed, freed */
    call4(imps[ALLOCDEF].slot, 5000, 0, 0, 0); put("\x48\x85\xC0", 3); unless(JNZ, 28); st(B1, RAX);
    ldx(4992); want(0, 29);
    call4(imps[ALLOCDEF].slot, 16, 0, 0, 0); put("\x48\x85\xC0", 3); unless(JNZ, 30); st(B2, RAX);
    ld(RCX, B1); movi(RDX, 0); call_slot(imps[FREEDEF].slot);
    ld(RCX, B2); movi(RDX, 0); call_slot(imps[FREEDEF].slot);
    finish();
    return save(dir, "xvirt.exe");
}

/* xthread.exe: two threads (CreateThread, the record in RCX). Thread A stores its id, its TLS pointer
 * (gs:[58h]) and a flag in its record, then ExitThread(77); thread B does the same and returns 5. The
 * main thread sleeps a millisecond at a time (Sleep) until both flags are set, at most 1000 rounds.
 * Then: each handle is the thread's (GetExitCodeThread 77 and 5), the ids of the threads are the ones
 * CreateThread gave, distinct from the main thread's and from each other, the TLS pointers differ,
 * A did not run past ExitThread, and CloseHandle closes a handle once. */
#define XT_DATA 0x3200                    /* the records (0x40 bytes each), then the handles and the counters */
#define XT_REC(k) (XT_DATA + 0x40 * (k))
#define XT_HANDLE(k) (XT_DATA + 0x100 + 8 * (k))
#define XT_TID(k) (XT_DATA + 0x110 + 8 * (k))
#define XT_MAIN_ID (XT_DATA + 0x130)
#define XT_ROUNDS (XT_DATA + 0x120)
#define XT_CODE(k) (XT_DATA + 0x138 + 8 * (k))
#define XT_THREAD 0x1800                  /* the thread function's rva */

static void xthread_fn(uint32_t get_id, uint32_t exit_thread)
{
    pc = XT_THREAD;
    put("\x48\x83\xEC\x28", 4);           /* sub rsp, 40 */
    put("\x48\x89\xCE", 3);               /* mov rsi, rcx: the record */
    call_slot(get_id);
    put("\x48\x89\x06", 3);               /* mov [rsi], rax */
    b1(0x65); put("\x48\x8B\x04\x25", 4); d32(0x58);   /* mov rax, gs:[58h] */
    put("\x48\x89\x46\x08", 4);           /* mov [rsi + 8], rax */
    put("\x48\xC7\x46\x10", 4); d32(1);   /* mov qword [rsi + 16], 1: the flag */
    put("\x48\x83\x7E\x18\x01", 5);       /* cmp qword [rsi + 24], 1: the mode */
    b1(0x75); uint32_t jne = pc; b1(0);   /* jne the return */
    b1(0xB9); d32(77);                    /* mov ecx, 77 */
    call_slot(exit_thread);
    put("\x48\xC7\x46\x20", 4); d32(99);  /* mov qword [rsi + 32], 99: never runs */
    img[jne] = (uint8_t)(pc - (jne + 1));
    b1(0xB8); d32(5);                     /* mov eax, 5 */
    put("\x48\x83\xC4\x28\xC3", 5);       /* add rsp, 40; ret */
}

static int xthread(const char *dir)
{
    struct imp imps[] = {
        { "kernel32.dll", "CreateThread", 0, 0 },
        { "kernel32.dll", "GetCurrentThreadId", 0, 0 },
        { "kernel32.dll", "Sleep", 0, 0 },
        { "kernel32.dll", "ExitThread", 0, 0 },
        { "kernel32.dll", "GetExitCodeThread", 0, 0 },
        { "kernel32.dll", "CloseHandle", 0, 0 },
    };
    headers();
    imports(imps, 6);
    relocs();
    w64(XT_REC(0) + 24, 1);               /* thread A exits with 77 */
    w64(XT_REC(1) + 24, 0);               /* thread B returns 5 */
    pc = 0x1000;
    put("\x48\x83\xEC\x48", 4);           /* sub rsp, 72 */
    for (int k = 0; k < 2; k++) {
        /* CreateThread(NULL, 0, thread, record, 0, &tid) */
        movi(RCX, 0); movi(RDX, 0);
        lea(R8, XT_THREAD);
        lea(R9, XT_REC(k));
        arg5(0);
        lea(RAX, XT_TID(k));
        put("\x48\x89\x44\x24\x28", 5);   /* mov [rsp + 40], rax: the 6th argument */
        call_slot(imps[0].slot);
        put("\x48\x85\xC0", 3); unless(JNZ, 1 + k);
        st(XT_HANDLE(k), RAX);
    }
    /* the rounds: until both flags are 1 */
    uint32_t top = pc;
    ld(RAX, XT_REC(0) + 16);
    b1(0x48); b1(0x03); b1(0x05); d32(XT_REC(1) + 16 - (pc + 4));   /* add rax, [rec B + 16] */
    cmpi(2);
    uint32_t je = pc + 1;
    b1(0x74); b1(0);                      /* je done */
    b1(0xB9); d32(1);                     /* mov ecx, 1 */
    call_slot(imps[2].slot);              /* Sleep(1) */
    ld(RAX, XT_ROUNDS); addi(RAX, 1); st(XT_ROUNDS, RAX);
    cmpi(1000); unless(JNZ, 4);
    b1(0xEB); b1((uint8_t)(top - (pc + 1)));   /* jmp top */
    img[je] = (uint8_t)(pc - (je + 1));
    /* the ids: CreateThread's and the threads' own */
    ld(RAX, XT_TID(0)); cmpm(XT_REC(0)); unless(JZ, 5);
    ld(RAX, XT_TID(1)); cmpm(XT_REC(1)); unless(JZ, 6);
    call_slot(imps[1].slot);
    st(XT_MAIN_ID, RAX);
    ld(RAX, XT_REC(0)); cmpm(XT_MAIN_ID); unless(JNZ, 7);
    ld(RAX, XT_REC(0)); cmpm(XT_REC(1)); unless(JNZ, 8);
    /* the TLS pointers: the main thread's (gs:[58h]) and each thread's, all different */
    b1(0x65); put("\x48\x8B\x04\x25", 4); d32(0x58);
    cmpm(XT_REC(0) + 8); unless(JNZ, 9);
    cmpm(XT_REC(1) + 8); unless(JNZ, 10);
    ld(RAX, XT_REC(0) + 8); cmpm(XT_REC(1) + 8); unless(JNZ, 11);
    /* thread A's exit code, then B's */
    ld(RCX, XT_HANDLE(0)); lea(RDX, XT_CODE(0));
    call_slot(imps[4].slot);
    put("\x85\xC0", 2); unless(JNZ, 12);
    ld(RAX, XT_CODE(0)); cmpi(77); unless(JZ, 13);
    ld(RCX, XT_HANDLE(1)); lea(RDX, XT_CODE(1));
    call_slot(imps[4].slot);
    put("\x85\xC0", 2); unless(JNZ, 14);
    ld(RAX, XT_CODE(1)); cmpi(5); unless(JZ, 15);
    /* A ran nothing after ExitThread */
    ld(RAX, XT_REC(0) + 32); cmpi(0); unless(JZ, 16);
    /* CloseHandle once: TRUE; again: FALSE */
    ld(RCX, XT_HANDLE(0)); call_slot(imps[5].slot);
    put("\x85\xC0", 2); unless(JNZ, 17);
    ld(RCX, XT_HANDLE(0)); call_slot(imps[5].slot);
    put("\x85\xC0", 2); unless(JZ, 18);
    put("\x48\x83\xC4\x20", 4);       /* add rsp, 32: the frame is 72, finish's add is 40 */
    finish();
    xthread_fn(imps[1].slot, imps[3].slot);
    return save(dir, "xthread.exe");
}

/* xsync.exe: kernel objects and TLS. The main thread: a manual event (not signaled: WaitForSingleObject with 0
 * is WAIT_TIMEOUT); a worker waits on it and returns 7; SetEvent; the worker's wait and exit (GetExitCodeThread).
 * A mutex owned by the main thread: a worker waits on it, the main thread's ReleaseMutex hands it over, the worker
 * releases it (its ReleaseMutex), the main thread's second ReleaseMutex fails (not the owner). A semaphore of
 * maximum 2: ReleaseSemaphore gives the previous count, 2 + 1 fails, two waits succeed and the third times out.
 * TLS: TlsAlloc, the main thread's value, a worker's fresh value (0), TlsFree. WaitForMultipleObjects with the
 * signaled event first (WAIT_OBJECT_0). The workers' records: 0 wait handle, 40 wait result, 48 release handle,
 * 56 TLS index, 64 the TLS value they read, 16 their flag. */
#define XS_DATA 0x3300
#define XS_REC(k) (XS_DATA + 0x80 * (k))
#define XS_H(n) (XS_DATA + 0x200 + 8 * (n))  /* 0 event, 1 mutex, 2 semaphore, 3 W1, 4 W2, 5 W3 */
#define XS_TLS (XS_DATA + 0x240)
#define XS_ARR (XS_DATA + 0x248)            /* two handles */
#define XS_PREV (XS_DATA + 0x258)
#define XS_CODE (XS_DATA + 0x260)
#define XS_THREAD 0x1800

static void xsync_fn(uint32_t wait_for, uint32_t release_mutex, uint32_t tls_get)
{
    pc = XS_THREAD;
    put("\x48\x83\xEC\x28", 4);            /* sub rsp, 40 */
    put("\x48\x89\xCE", 3);                /* mov rsi, rcx: the record */
    put("\x48\x8B\x4E\x20", 4);            /* mov rcx, [rsi + 32]: the wait handle */
    put("\xBA\xFF\xFF\xFF\xFF", 5);        /* mov edx, INFINITE */
    call_slot(wait_for);
    put("\x48\x89\x46\x28", 4);            /* mov [rsi + 40], rax: the wait's result */
    put("\x48\x83\x7E\x30\x00", 5);        /* cmp qword [rsi + 48], 0: a release handle? */
    b1(0x74); uint32_t je = pc; b1(0);     /* je past the release */
    put("\x48\x8B\x4E\x30", 4);            /* mov rcx, [rsi + 48] */
    call_slot(release_mutex);
    img[je] = (uint8_t)(pc - (je + 1));
    put("\x48\x8B\x4E\x38", 4);            /* mov rcx, [rsi + 56]: the TLS index */
    call_slot(tls_get);
    put("\x48\x89\x46\x40", 4);            /* mov [rsi + 64], rax: the value */
    put("\x48\xC7\x46\x10", 4); d32(1);    /* mov qword [rsi + 16], 1: the flag */
    b1(0xB8); d32(7);                      /* mov eax, 7: the exit code */
    put("\x48\x83\xC4\x28\xC3", 5);        /* add rsp, 40; ret */
}

static int xsync(const char *dir)
{
    struct imp imps[] = {
        { "kernel32.dll", "CreateThread", 0, 0 },
        { "kernel32.dll", "WaitForSingleObject", 0, 0 },
        { "kernel32.dll", "SetEvent", 0, 0 },
        { "kernel32.dll", "CreateEventW", 0, 0 },
        { "kernel32.dll", "CreateMutexW", 0, 0 },
        { "kernel32.dll", "ReleaseMutex", 0, 0 },
        { "kernel32.dll", "CreateSemaphoreExW", 0, 0 },
        { "kernel32.dll", "ReleaseSemaphore", 0, 0 },
        { "kernel32.dll", "WaitForMultipleObjects", 0, 0 },
        { "kernel32.dll", "TlsAlloc", 0, 0 },
        { "kernel32.dll", "TlsSetValue", 0, 0 },
        { "kernel32.dll", "TlsGetValue", 0, 0 },
        { "kernel32.dll", "TlsFree", 0, 0 },
        { "kernel32.dll", "GetExitCodeThread", 0, 0 },
        { "kernel32.dll", "Sleep", 0, 0 },
    };
    enum { CREATE_THREAD, WAIT1, SET_EVENT, CREATE_EVENT, CREATE_MUTEX, RELEASE_MUTEX, CREATE_SEM, RELEASE_SEM,
           WAIT_MULTI, TLS_ALLOC, TLS_SET, TLS_GET, TLS_FREE, GET_EXIT, SLEEP };
    headers();
    imports(imps, 15);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x48", 4);            /* sub rsp, 72 */
    /* 1: the event, manual, not signaled: WaitForSingleObject(event, 0) is WAIT_TIMEOUT (102h) */
    movi(RCX, 0); movi(RDX, 1); movi(R8, 0); movi(R9, 0);
    call_slot(imps[CREATE_EVENT].slot);
    st(XS_H(0), RAX);
    ld(RCX, XS_H(0)); movi(RDX, 0); call_slot(imps[WAIT1].slot);
    cmpi(0x102); unless(JZ, 1);
    /* 2: a worker waits on the event; its record 0 */
    ld(RAX, XS_H(0)); st(XS_REC(0) + 32, RAX);
    movi(RCX, 0); movi(RDX, 0); lea(R8, XS_THREAD); lea(R9, XS_REC(0)); arg5(0);
    put("\x48\xC7\x44\x24\x28", 5); d32(0);          /* the 6th argument: no thread id */
    call_slot(imps[CREATE_THREAD].slot);
    put("\x48\x85\xC0", 3); unless(JNZ, 2);
    st(XS_H(3), RAX);
    movi(RCX, 1); call_slot(imps[SLEEP].slot);     /* the worker waits */
    ld(RCX, XS_H(0)); call_slot(imps[SET_EVENT].slot);
    put("\x85\xC0", 2); unless(JNZ, 3);
    ld(RCX, XS_H(3)); movi(RDX, 0xFFFFFFFF); call_slot(imps[WAIT1].slot);
    put("\x85\xC0", 2); unless(JZ, 4);             /* WAIT_OBJECT_0 */
    ld(RAX, XS_REC(0) + 40); cmpi(0); unless(JZ, 5);
    ld(RCX, XS_H(3)); lea(RDX, XS_CODE); call_slot(imps[GET_EXIT].slot);
    put("\x85\xC0", 2); unless(JNZ, 6);
    ld(RAX, XS_CODE); cmpi(7); unless(JZ, 7);
    /* 3: a mutex owned by the main thread; a worker waits on it and releases it */
    movi(RCX, 0); movi(RDX, 1); movi(R8, 0); call_slot(imps[CREATE_MUTEX].slot);
    st(XS_H(1), RAX);
    ld(RAX, XS_H(1)); st(XS_REC(1) + 32, RAX); st(XS_REC(1) + 48, RAX);
    movi(RCX, 0); movi(RDX, 0); lea(R8, XS_THREAD); lea(R9, XS_REC(1)); arg5(0);
    put("\x48\xC7\x44\x24\x28", 5); d32(0);
    call_slot(imps[CREATE_THREAD].slot);
    put("\x48\x85\xC0", 3); unless(JNZ, 8);
    st(XS_H(4), RAX);
    movi(RCX, 1); call_slot(imps[SLEEP].slot);     /* the worker waits on the mutex */
    ld(RCX, XS_H(1)); call_slot(imps[RELEASE_MUTEX].slot);   /* handed to the worker */
    put("\x85\xC0", 2); unless(JNZ, 9);
    ld(RCX, XS_H(4)); movi(RDX, 0xFFFFFFFF); call_slot(imps[WAIT1].slot);
    put("\x85\xC0", 2); unless(JZ, 10);
    ld(RAX, XS_REC(1) + 40); cmpi(0); unless(JZ, 11);
    ld(RCX, XS_H(1)); call_slot(imps[RELEASE_MUTEX].slot);   /* not the owner now */
    put("\x85\xC0", 2); unless(JZ, 12);
    /* 4: a semaphore of maximum 2, count 0 */
    movi(RCX, 0); movi(RDX, 0); movi(R8, 2); movi(R9, 0); arg5(0);
    put("\x48\xC7\x44\x24\x28", 5); d32(0);
    call_slot(imps[CREATE_SEM].slot);
    put("\x48\x85\xC0", 3); unless(JNZ, 13);
    st(XS_H(2), RAX);
    ld(RCX, XS_H(2)); movi(RDX, 2); lea(R8, XS_PREV); call_slot(imps[RELEASE_SEM].slot);
    put("\x85\xC0", 2); unless(JNZ, 14);
    ld(RAX, XS_PREV); cmpi(0); unless(JZ, 15);     /* the previous count */
    ld(RCX, XS_H(2)); movi(RDX, 1); movi(R8, 0); call_slot(imps[RELEASE_SEM].slot);
    put("\x85\xC0", 2); unless(JZ, 16);            /* over the maximum: fails */
    ld(RCX, XS_H(2)); movi(RDX, 0); call_slot(imps[WAIT1].slot);
    put("\x85\xC0", 2); unless(JZ, 17);
    ld(RCX, XS_H(2)); movi(RDX, 0); call_slot(imps[WAIT1].slot);
    put("\x85\xC0", 2); unless(JZ, 18);
    ld(RCX, XS_H(2)); movi(RDX, 0); call_slot(imps[WAIT1].slot);
    cmpi(0x102); unless(JZ, 19);                   /* the count is 0: WAIT_TIMEOUT */
    /* 5: TLS: an index, the main thread's value, a worker's fresh value (0), the index freed */
    call_slot(imps[TLS_ALLOC].slot);
    st(XS_TLS, RAX);
    ld(RAX, XS_TLS); cmpi(64); b1(0x72); b1(10);   /* jb over the failure: the index is below 64 */
    fail(20);
    ld(RCX, XS_TLS); movi(RDX, 0x1234); call_slot(imps[TLS_SET].slot);
    put("\x85\xC0", 2); unless(JNZ, 21);
    ld(RCX, XS_TLS); call_slot(imps[TLS_GET].slot);
    cmpi(0x1234); unless(JZ, 22);
    ld(RAX, XS_TLS); st(XS_REC(2) + 56, RAX);
    ld(RAX, XS_H(0)); st(XS_REC(2) + 32, RAX);
    movi(RCX, 0); movi(RDX, 0); lea(R8, XS_THREAD); lea(R9, XS_REC(2)); arg5(0);
    put("\x48\xC7\x44\x24\x28", 5); d32(0);
    call_slot(imps[CREATE_THREAD].slot);
    put("\x48\x85\xC0", 3); unless(JNZ, 23);
    st(XS_H(5), RAX);
    ld(RCX, XS_H(5)); movi(RDX, 0xFFFFFFFF); call_slot(imps[WAIT1].slot);
    put("\x85\xC0", 2); unless(JZ, 24);
    ld(RAX, XS_REC(2) + 64); cmpi(0); unless(JZ, 25);   /* the worker's own value: 0 */
    ld(RCX, XS_TLS); call_slot(imps[TLS_FREE].slot);
    put("\x85\xC0", 2); unless(JNZ, 26);
    /* 6: WaitForMultipleObjects: the event (signaled, manual) first, the semaphore (count 0) second: index 0 */
    ld(RAX, XS_H(0)); st(XS_ARR, RAX);
    ld(RAX, XS_H(2)); st(XS_ARR + 8, RAX);
    movi(RCX, 2); lea(RDX, XS_ARR); movi(R8, 0); movi(R9, 0); call_slot(imps[WAIT_MULTI].slot);
    cmpi(0); unless(JZ, 27);
    put("\x48\x83\xC4\x20", 4);            /* add rsp, 32: the frame is 72, finish's add is 40 */
    finish();
    xsync_fn(imps[WAIT1].slot, imps[RELEASE_MUTEX].slot, imps[TLS_GET].slot);
    return save(dir, "xsync.exe");
}

static int xtask(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XTaskQueueCreate", 0, 0 },
        { "xgameruntime.dll", "XTaskQueueSubmitCallback", 0, 0 },
        { "xgameruntime.dll", "XTaskQueueSubmitDelayedCallback", 0, 0 },
        { "xgameruntime.dll", "XTaskQueueDispatch", 0, 0 },
        { "xgameruntime.dll", "XTaskQueueTerminate", 0, 0 },
        { "xgameruntime.dll", "XTaskQueueIsTerminated", 0, 0 },
        { "xgameruntime.dll", "XTaskQueueCloseHandle", 0, 0 },
        { "xgameruntime.dll", "XTaskQueueGetCurrentProcessTaskQueue", 0, 0 },
        { "xgameruntime.dll", "XAsyncRun", 0, 0 },
        { "xgameruntime.dll", "XAsyncGetStatus", 0, 0 },
        { "xgameruntime.dll", "XAsyncBegin", 0, 0 },
        { "xgameruntime.dll", "XAsyncSchedule", 0, 0 },
        { "xgameruntime.dll", "XUserAddAsync", 0, 0 },
        { "xgameruntime.dll", "XUserAddResult", 0, 0 },
        { "xgameruntime.dll", "XUserGetLocalId", 0, 0 },
        { "xgameruntime.dll", "XUserGetGamertag", 0, 0 },
        { "xgameruntime.dll", "XUserCloseHandle", 0, 0 },
        { "xgameruntime.dll", "XSystemGetDeviceType", 0, 0 },
        { "xgameruntime.dll", "XSystemGetAnalyticsInfo", 0, 0 },
        { "xgameruntime.dll", "XSystemGetXboxLiveSandboxId", 0, 0 },
        { "xgameruntime.dll", "XPackageGetUserLocale", 0, 0 },
        { "xgameruntime.dll", "XGameGetXboxTitleId", 0, 0 },
    };
    enum { CREATE, SUBMIT, DELAYED, DISPATCH, TERMINATE, ISTERM, CLOSE, PROCQ, RUN, STATUS, BEGIN, SCHEDULE,
           UADD, URESULT, ULOCALID, UGAMERTAG, UCLOSE, DEVTYPE, ANALYTICS, SANDBOX, LOCALE, TITLEID, NIMP };
    /* .data: Q a queue, C1 the callback's count and canceled flag, B1 B2 B3 XAsyncBlocks, PC the
       provider's count of each operation, WC the work function's and the completion routine's counts,
       U a user, BUF a buffer, USED its size */
    const uint32_t Q = 0x3100, C1 = 0x3200, B1 = 0x3300, PC = 0x3400, WC = 0x3500, B2 = 0x3600,
                   B3 = 0x3700, U = 0x3800, BUF = 0x3900, USED = 0x39F0;
    /* the guest functions the HLE calls */
    const uint32_t CBA = 0x1F00, WORK = 0x1F20, DONE = 0x1F40, PROVIDER = 0x1F60;
    headers();
    imports(imps, NIMP);
    relocs();
    pc = CBA;                                     /* (ctx, canceled): [ctx] + 1, [ctx + 8] canceled */
    put("\x48\xFF\x01\x48\x89\x51\x08\xC3", 8);
    pc = WORK;                                    /* (block): [block.context] + 1; S_OK */
    put("\x48\x8B\x41\x08\x48\xFF\x00\x31\xC0\xC3", 10);
    pc = DONE;                                    /* (block): [block.context + 8] + 1 */
    put("\x48\x8B\x41\x08\x48\xFF\x40\x08\xC3", 9);
    pc = PROVIDER;                                /* (op, data): [data.context + 8 op] + 1; S_OK */
    put("\x48\x8B\x42\x18\x48\xFF\x04\xC8\x31\xC0\xC3", 11);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* a Manual queue: a callback runs when dispatched */
    movi(RCX, 0); movi(RDX, 0); lea(R8, Q); call_slot(imps[CREATE].slot); want32(0, 1);
    ld(RCX, Q); movi(RDX, 0); lea(R8, C1); lea(R9, CBA); call_slot(imps[SUBMIT].slot); want32(0, 2);
    ld(RAX, C1); want(0, 3);
    ld(RCX, Q); movi(RDX, 0); movi(R8, 0); call_slot(imps[DISPATCH].slot); bool_eax(); want(1, 4);
    ld(RAX, C1); want(1, 5);
    ld(RCX, Q); movi(RDX, 0); movi(R8, 0); call_slot(imps[DISPATCH].slot); bool_eax(); want(0, 6);
    /* a delayed one: not due at once, due within 100 ms */
    lea(RAX, CBA); put("\x48\x89\x44\x24\x20", 5);   /* the 5th argument */
    ld(RCX, Q); movi(RDX, 0); movi(R8, 50); lea(R9, C1); call_slot(imps[DELAYED].slot);
    ld(RCX, Q); movi(RDX, 0); movi(R8, 0); call_slot(imps[DISPATCH].slot); bool_eax(); want(0, 7);
    ld(RCX, Q); movi(RDX, 0); movi(R8, 100); call_slot(imps[DISPATCH].slot); bool_eax(); want(1, 8);
    ld(RAX, C1); want(2, 9);
    ld(RCX, Q); movi(RDX, 2); lea(R8, C1); lea(R9, CBA); call_slot(imps[SUBMIT].slot); want32(0x80070057, 10);
    /* terminated with WAIT: the queued callback delivered canceled; no submit after */
    ld(RCX, Q); movi(RDX, 0); lea(R8, C1); lea(R9, CBA); call_slot(imps[SUBMIT].slot);
    ld(RCX, Q); movi(RDX, 1); movi(R8, 0); movi(R9, 0); call_slot(imps[TERMINATE].slot); want32(0, 11);
    ld(RAX, C1); want(3, 12);
    lea(RAX, C1); ldx(8); want(1, 13);
    ld(RCX, Q); movi(RDX, 0); lea(R8, C1); lea(R9, CBA); call_slot(imps[SUBMIT].slot); want32(0x80004004, 14);
    ld(RCX, Q); call_slot(imps[ISTERM].slot); bool_eax(); want(1, 15);
    ld(RCX, Q); call_slot(imps[CLOSE].slot);
    /* an Immediate queue runs it in the submit */
    movi(RCX, 3); movi(RDX, 3); lea(R8, Q); call_slot(imps[CREATE].slot);
    ld(RCX, Q); movi(RDX, 0); lea(R8, C1); lea(R9, CBA); call_slot(imps[SUBMIT].slot);
    ld(RAX, C1); want(4, 16);
    ld(RCX, Q); call_slot(imps[CLOSE].slot);
    /* the process's queue: thread-pool ports, run by the HLE */
    lea(RCX, Q); call_slot(imps[PROCQ].slot); bool_eax(); want(1, 17);
    ld(RCX, Q); movi(RDX, 0); lea(R8, C1); lea(R9, CBA); call_slot(imps[SUBMIT].slot);
    ld(RAX, C1); want(5, 18);
    ld(RCX, Q); call_slot(imps[CLOSE].slot);
    /* XAsyncRun on the process's queue: the work, then the completion routine */
    lea(RAX, WC); st(B1 + 8, RAX); lea(RAX, DONE); st(B1 + 16, RAX);
    lea(RCX, B1); lea(RDX, WORK); call_slot(imps[RUN].slot); want32(0, 19);
    lea(RCX, B1); movi(RDX, 1); call_slot(imps[STATUS].slot); want32(0, 20);
    ld(RAX, WC); want(1, 21);
    lea(RAX, WC); ldx(8); want(1, 22);
    /* a provider on a Manual queue: Begin, pending, scheduled once, DoWork when dispatched, Cleanup */
    movi(RCX, 0); movi(RDX, 0); lea(R8, Q); call_slot(imps[CREATE].slot);
    ld(RAX, Q); st(B2, RAX);
    lea(RAX, PROVIDER); put("\x48\x89\x44\x24\x20", 5);
    lea(RCX, B2); lea(RDX, PC); movi(R8, 0x99); movi(R9, 0); call_slot(imps[BEGIN].slot); want32(0, 23);
    ld(RAX, PC); want(1, 24);
    lea(RCX, B2); movi(RDX, 0); call_slot(imps[STATUS].slot); want32(0x8000000A, 25);
    lea(RCX, B2); movi(RDX, 0); call_slot(imps[SCHEDULE].slot); want32(0, 26);
    lea(RCX, B2); movi(RDX, 0); call_slot(imps[SCHEDULE].slot); want32(0x8000FFFF, 27);
    ld(RCX, Q); movi(RDX, 0); movi(R8, 0); call_slot(imps[DISPATCH].slot); bool_eax(); want(1, 28);
    lea(RAX, PC); ldx(8); want(1, 29);
    lea(RAX, PC); ldx(32); want(1, 30);
    lea(RCX, B2); movi(RDX, 0); call_slot(imps[STATUS].slot); want32(0, 31);
    ld(RCX, Q); call_slot(imps[CLOSE].slot);
    /* the offline user */
    movi(RCX, 0); lea(RDX, B3); call_slot(imps[UADD].slot); want32(0, 32);
    lea(RCX, B3); lea(RDX, U); call_slot(imps[URESULT].slot); want32(0, 33);
    ld(RAX, U); put("\x48\x85\xC0", 3); unless(JNZ, 34);
    ld(RCX, U); lea(RDX, U + 8); call_slot(imps[ULOCALID].slot); want32(0, 35);
    ld(RAX, U + 8); want(1, 36);
    lea(RAX, USED); put("\x48\x89\x44\x24\x20", 5);
    ld(RCX, U); movi(RDX, 0); movi(R8, 16); lea(R9, BUF); call_slot(imps[UGAMERTAG].slot); want32(0, 37);
    ld(RAX, USED); want(5, 38);
    lea(RAX, USED); put("\x48\x89\x44\x24\x20", 5);
    ld(RCX, U); movi(RDX, 0); movi(R8, 2); lea(R9, BUF); call_slot(imps[UGAMERTAG].slot); want32(0x8007007A, 39);
    ld(RCX, U); call_slot(imps[UCLOSE].slot);
    /* the system, the package, the title */
    call_slot(imps[DEVTYPE].slot); want32(7, 40);
    lea(RCX, BUF); call_slot(imps[ANALYTICS].slot); lea(RCX, BUF); cmpr(RCX); unless(JZ, 41);
    lea(RAX, BUF); ldx32(0); want(10, 42);
    movi(RCX, 16); lea(RDX, BUF); lea(R8, USED); call_slot(imps[SANDBOX].slot); want32(0, 43);
    ld(RAX, USED); want(7, 44);
    movi(RCX, 16); lea(RDX, BUF); call_slot(imps[LOCALE].slot); want32(0, 45);
    movi(RCX, 0); call_slot(imps[TITLEID].slot); want32(0x80004003, 46);
    finish();
    if (pc > CBA) {
        fprintf(stderr, "mkxsx: xtask.exe's code runs into its callbacks\n");
        return 1;
    }
    return save(dir, "xtask.exe");
}

/* xlife.exe: the SDK library's start and end, the app state notifications, XMem's physical allocations by id */
static int xlife(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "InitializeApiImplEx", 0, 0 },
        { "xgameruntime.dll", "UninitializeApiImpl", 0, 0 },
        { "xgameruntime.dll", "RegisterAppStateChangeNotification", 0, 0 },
        { "xgameruntime.dll", "RegisterAppConstrainedChangeNotification", 0, 0 },
        { "xgameruntime.dll", "XThreadAssertNotTimeSensitive", 0, 0 },
        { "xgameruntime.dll", "XMemAllocatePhysical", 0, 0 },
        { "xgameruntime.dll", "XMemFreePhysical", 0, 0 },
        { "xgameruntime.dll", "XMemMapVirtual", 0, 0 },
        { "xgameruntime.dll", "XMemUnmapVirtual", 0, 0 },
        { "xgameruntime.dll", "XMemGetPhysicalMemoryStats", 0, 0 },
        { "xgameruntime.dll", "XMemGetTitleMemoryInfo", 0, 0 },
    };
    enum { INIT, UNINIT, REGSTATE, REGCONSTR, ASSERTTS, ALLOC, FREE, MAP, UNMAP, STATS, INFO };
    /* .data: ID the allocation, VA its mapping, R1 R2 two registrations, S the statistics, T the title's memory */
    const uint32_t ID = 0x3100, VA = 0x3108, R1 = 0x3110, R2 = 0x3118, S = 0x3200, T = 0x3300;
    const uint32_t INVALID = 0x80070057, POINTER = 0x80004003;
    headers();
    imports(imps, 11);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* InitializeApiImplEx(build, revision, flags) is S_OK; the title's XMem calls follow it */
    call4(imps[INIT].slot, 0x2900, 1, 0, 0); want(0, 1);
    /* a registration is a token from A9900001h up, shared by the two kinds; a null routine is 87 */
    movi(RCX, 1); movi(RDX, 0); lea(R8, R1); call_slot(imps[REGSTATE].slot); want32(0, 2);
    ld(RAX, R1); movi(RCX, 0xA9900001u); cmpr(RCX); unless(JZ, 3);
    movi(RCX, 1); movi(RDX, 0); lea(R8, R2); call_slot(imps[REGCONSTR].slot); want32(0, 4);
    ld(RAX, R2); movi(RCX, 0xA9900002u); cmpr(RCX); unless(JZ, 5);
    movi(RCX, 0); movi(RDX, 0); lea(R8, R2); call_slot(imps[REGSTATE].slot); want32(87, 6);
    movi(RCX, 1); movi(RDX, 0); movi(R8, 0); call_slot(imps[REGSTATE].slot); want32(87, 7);
    call4(imps[ASSERTTS].slot, 0, 0, 0, 0);
    /* XMemAllocatePhysical: a size of 0, a null out pointer: E_INVALIDARG; 20000h bytes of 64 KiB pages: an id */
    movi(RCX, 0); movi(RDX, 0x10000); movi(R8, 1); lea(R9, ID); call_slot(imps[ALLOC].slot); want32(INVALID, 8);
    movi(RCX, 0x20000); movi(RDX, 0x10000); movi(R8, 1); movi(R9, 0); call_slot(imps[ALLOC].slot); want32(INVALID, 9);
    movi(RCX, 0x20000); movi(RDX, 0x10000); movi(R8, 1); lea(R9, ID); call_slot(imps[ALLOC].slot); want32(0, 10);
    ld(RAX, ID); put("\x48\x85\xC0", 3); unless(JNZ, 11);
    /* the statistics: 20000h bytes, one allocation, nothing mapped */
    lea(RCX, S); call_slot(imps[STATS].slot); want32(0, 12);
    lea(RAX, S); ldx(0); want(0x20000, 13);
    lea(RAX, S); ldx(8); want(1, 14);
    lea(RAX, S); ldx(16); want(0, 15);
    movi(RCX, 0); call_slot(imps[STATS].slot); want32(POINTER, 16);
    /* XMemMapVirtual(id, offset, size, write-combined, &VA): an id of 0, a size that is no multiple of 64 KiB, a
       range past the allocation: E_INVALIDARG; the whole run mapped */
    movi(RCX, 0); movi(RDX, 0); movi(R8, 0x20000); movi(R9, 0);
    lea(RAX, VA); put("\x48\x89\x44\x24\x20", 5); call_slot(imps[MAP].slot); want32(INVALID, 17);
    ld(RCX, ID); movi(RDX, 0); movi(R8, 0x30000); movi(R9, 0);
    lea(RAX, VA); put("\x48\x89\x44\x24\x20", 5); call_slot(imps[MAP].slot); want32(INVALID, 18);
    ld(RCX, ID); movi(RDX, 0); movi(R8, 0x20000); movi(R9, 0);
    lea(RAX, VA); put("\x48\x89\x44\x24\x20", 5); call_slot(imps[MAP].slot); want32(0, 19);
    ld(RAX, VA); put("\x48\x85\xC0", 3); unless(JNZ, 20);
    /* a write through the mapping, read back from a second mapping of the second page */
    ld(RAX, VA); addi(RAX, 0x10000); movi(RCX, 0x1234); stx();
    ld(RCX, ID); movi(RDX, 0x10000); movi(R8, 0x10000); movi(R9, 0);
    lea(RAX, R1); put("\x48\x89\x44\x24\x20", 5); call_slot(imps[MAP].slot); want32(0, 21);
    ld(RAX, R1); ldx(0); want(0x1234, 22);
    ld(RCX, R1); call_slot(imps[UNMAP].slot); want32(0, 23);
    /* the statistics: 20000h mapped bytes in one mapping; the title's memory is 13.5 GiB less the allocation */
    lea(RCX, S); call_slot(imps[STATS].slot); want32(0, 24);
    lea(RAX, S); ldx(16); want(0x20000, 25);
    lea(RAX, S); ldx(24); want(1, 26);
    lea(RCX, T); call_slot(imps[INFO].slot); want32(0, 27);
    lea(RAX, T); ldx(0); movi(RCX, 0x360000000ull); cmpr(RCX); unless(JZ, 28);
    lea(RAX, T); ldx(8); want(0x20000, 29);
    lea(RAX, T); ldx(24); movi(RCX, 0x360000000ull - 0x20000); cmpr(RCX); unless(JZ, 30);
    /* an allocation still mapped is not freed; an address that is no mapping is not unmapped; then both are done */
    ld(RCX, ID); call_slot(imps[FREE].slot); want32(INVALID, 31);
    ld(RCX, VA); addi(RCX, 0x10); call_slot(imps[UNMAP].slot); want32(INVALID, 32);
    ld(RCX, VA); call_slot(imps[UNMAP].slot); want32(0, 33);
    ld(RCX, VA); call_slot(imps[UNMAP].slot); want32(INVALID, 34);
    ld(RCX, ID); call_slot(imps[FREE].slot); want32(0, 35);
    ld(RCX, ID); call_slot(imps[FREE].slot); want32(INVALID, 36);
    movi(RCX, 0); call_slot(imps[FREE].slot); want32(INVALID, 37);
    lea(RCX, S); call_slot(imps[STATS].slot);
    lea(RAX, S); ldx(0); want(0, 38);
    call_slot(imps[UNINIT].slot);
    finish();
    return save(dir, "xlife.exe");
}

/* xuser.exe: XUser's gamer picture, token and signature (both encodings), resolves, sign-out deferral, change events */
static void zero_slot(uint8_t disp) { put("\x48\xC7\x44\x24", 4); b1(disp); d32(0); }
static void arg_addr(uint8_t disp, uint32_t rva) { lea(RAX, rva); put("\x48\x89\x44\x24", 4); b1(disp); }

static int xuser(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XUserAddAsync", 0, 0 },
        { "xgameruntime.dll", "XUserAddResult", 0, 0 },
        { "xgameruntime.dll", "XUserGetGamerPictureAsync", 0, 0 },
        { "xgameruntime.dll", "XUserGetGamerPictureResultSize", 0, 0 },
        { "xgameruntime.dll", "XUserGetGamerPictureResult", 0, 0 },
        { "xgameruntime.dll", "XUserGetTokenAndSignatureAsync", 0, 0 },
        { "xgameruntime.dll", "XUserGetTokenAndSignatureResultSize", 0, 0 },
        { "xgameruntime.dll", "XUserGetTokenAndSignatureResult", 0, 0 },
        { "xgameruntime.dll", "XUserGetTokenAndSignatureUtf16Async", 0, 0 },
        { "xgameruntime.dll", "XUserGetTokenAndSignatureUtf16ResultSize", 0, 0 },
        { "xgameruntime.dll", "XUserGetTokenAndSignatureUtf16Result", 0, 0 },
        { "xgameruntime.dll", "XUserResolveIssueWithUiAsync", 0, 0 },
        { "xgameruntime.dll", "XUserResolveIssueWithUiResult", 0, 0 },
        { "xgameruntime.dll", "XUserGetSignOutDeferral", 0, 0 },
        { "xgameruntime.dll", "XUserCloseSignOutDeferralHandle", 0, 0 },
        { "xgameruntime.dll", "XUserRegisterForChangeEvent", 0, 0 },
        { "xgameruntime.dll", "XUserUnregisterForChangeEvent", 0, 0 },
    };
    enum { ADD, ADDRES, PICA, PICSZ, PICRES, TOKA, TOKSZ, TOKRES, TOK16A, TOK16SZ, TOK16RES, RESA, RESRES,
           DEFGET, DEFCLOSE, EVREG, EVUNREG };
    /* .data: USER the user's handle, SZ and USED sizes, DEF a deferral, TOK a token, BLK the async blocks (40h
       bytes each, B0..B6), BUF a result buffer of 100h bytes */
    const uint32_t USER = 0x3100, SZ = 0x3108, USED = 0x3110, DEF = 0x3118, TOK = 0x3120, BLK = 0x3200, BUF = 0x3600;
    const uint32_t INVALID = 0x80070057, SMALL = 0x8007007A;
    const uint32_t B0 = BLK, B1 = BLK + 0x40, B2 = BLK + 0x80, B3 = BLK + 0xC0, B4 = BLK + 0x100, B5 = BLK + 0x140,
                   B6 = BLK + 0x180;
    headers();
    imports(imps, 17);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* the user */
    movi(RCX, 0); lea(RDX, B0); call_slot(imps[ADD].slot); want32(0, 1);
    lea(RCX, B0); lea(RDX, USER); call_slot(imps[ADDRES].slot); want32(0, 2);
    ld(RAX, USER); put("\x48\x85\xC0", 3); unless(JNZ, 3);
    /* the gamer picture: 70 bytes, whatever the size; a small buffer is asked again; no user is E_INVALIDARG */
    ld(RCX, USER); movi(RDX, 1); lea(R8, B1); call_slot(imps[PICA].slot); want32(0, 4);
    lea(RCX, B1); lea(RDX, SZ); call_slot(imps[PICSZ].slot); want32(0, 5);
    ld(RAX, SZ); want(70, 6);
    lea(RCX, B1); movi(RDX, 10); lea(R8, BUF); lea(R9, USED); call_slot(imps[PICRES].slot); want32(SMALL, 7);
    lea(RCX, B1); movi(RDX, 256); lea(R8, BUF); lea(R9, USED); call_slot(imps[PICRES].slot); want32(0, 8);
    ld(RAX, USED); want(70, 9);
    lea(RAX, BUF); ldx(0); movi(RCX, 0x0A1A0A0D474E5089ull); cmpr(RCX); unless(JZ, 10);   /* the PNG signature */
    movi(RCX, 0); movi(RDX, 1); lea(R8, B2); call_slot(imps[PICA].slot); want32(INVALID, 11);
    /* the token and signature, 8-bit: header 32 + token 43 + signature 21 bytes */
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, USER); movi(RDX, 0); movi(R8, 0); movi(R9, 0);
    zero_slot(0x20); zero_slot(0x28); zero_slot(0x30); zero_slot(0x38); arg_addr(0x40, B3);
    call_slot(imps[TOKA].slot);
    put("\x48\x83\xC4\x30", 4); want32(0, 12);
    lea(RCX, B3); lea(RDX, SZ); call_slot(imps[TOKSZ].slot); want32(0, 13);
    ld(RAX, SZ); want(96, 14);
    put("\x48\x83\xEC\x30", 4);
    lea(RCX, B3); movi(RDX, 256); lea(R8, BUF); lea(R9, TOK); arg_addr(0x20, USED);
    call_slot(imps[TOKRES].slot);
    put("\x48\x83\xC4\x30", 4); want32(0, 15);
    ld(RAX, USED); want(96, 16);
    lea(RAX, BUF); ldx(0); want(43, 17);
    lea(RAX, BUF); ldx(8); want(21, 18);
    lea(RAX, BUF); ldx(16); lea(RCX, BUF); addi(RCX, 32); cmpr(RCX); unless(JZ, 19);
    lea(RAX, BUF); ldx(24); lea(RCX, BUF); addi(RCX, 75); cmpr(RCX); unless(JZ, 20);
    ld(RAX, TOK); lea(RCX, BUF); cmpr(RCX); unless(JZ, 21);
    lea(RAX, BUF); ldx(32); movi(RCX, 0x7820302E334C4258ull); cmpr(RCX); unless(JZ, 22);   /* "XBL3.0 x" */
    lea(RAX, BUF); ldx(41); movi(RCX, 0x3030303039303030ull); cmpr(RCX); unless(JZ, 23);   /* "00090000" */
    /* the same in UTF-16: header 32 + 2 * 43 + 2 * 21 bytes */
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, USER); movi(RDX, 0); movi(R8, 0); movi(R9, 0);
    zero_slot(0x20); zero_slot(0x28); zero_slot(0x30); zero_slot(0x38); arg_addr(0x40, B4);
    call_slot(imps[TOK16A].slot);
    put("\x48\x83\xC4\x30", 4); want32(0, 24);
    lea(RCX, B4); lea(RDX, SZ); call_slot(imps[TOK16SZ].slot); want32(0, 25);
    ld(RAX, SZ); want(160, 26);
    put("\x48\x83\xEC\x30", 4);
    lea(RCX, B4); movi(RDX, 256); lea(R8, BUF); lea(R9, TOK); arg_addr(0x20, USED);
    call_slot(imps[TOK16RES].slot);
    put("\x48\x83\xC4\x30", 4); want32(0, 27);
    lea(RAX, BUF); ldx(32); movi(RCX, 0x0033004C00420058ull); cmpr(RCX); unless(JZ, 28);  /* "XBL3" as 16-bit units */
    lea(RAX, BUF); ldx(24); lea(RCX, BUF); addi(RCX, 118); cmpr(RCX); unless(JZ, 29);
    /* a resolve with UI: no UI, S_OK; a null url is E_INVALIDARG */
    ld(RCX, USER); lea(RDX, BUF); lea(R8, B5); call_slot(imps[RESA].slot); want32(0, 30);
    lea(RCX, B5); call_slot(imps[RESRES].slot); want32(0, 31);
    ld(RCX, USER); movi(RDX, 0); lea(R8, B6); call_slot(imps[RESA].slot); want32(INVALID, 32);
    /* the sign-out deferral: a handle; closed, its slot is the next one given */
    lea(RCX, DEF); call_slot(imps[DEFGET].slot); want32(0, 33);
    ld(RAX, DEF); put("\x48\x85\xC0", 3); unless(JNZ, 34);
    st(SZ, RAX);
    ld(RCX, DEF); call_slot(imps[DEFCLOSE].slot);
    lea(RCX, DEF); call_slot(imps[DEFGET].slot); want32(0, 35);
    ld(RAX, DEF); cmpm(SZ); unless(JZ, 36);
    /* the change events: tokens 1, 2; a null callback is E_INVALIDARG; Unregister is true for a given token */
    movi(RCX, 0); movi(RDX, 0); movi(R8, 1); lea(R9, TOK); call_slot(imps[EVREG].slot); want32(0, 37);
    ld(RAX, TOK); want(1, 38);
    movi(RCX, 0); movi(RDX, 0); movi(R8, 1); lea(R9, TOK); call_slot(imps[EVREG].slot); want32(0, 39);
    ld(RAX, TOK); want(2, 40);
    movi(RCX, 0); movi(RDX, 0); movi(R8, 0); lea(R9, TOK); call_slot(imps[EVREG].slot); want32(INVALID, 41);
    movi(RCX, 2); movi(RDX, 0); call_slot(imps[EVUNREG].slot); bool_eax(); want(1, 42);
    movi(RCX, 5); movi(RDX, 0); call_slot(imps[EVUNREG].slot); bool_eax(); want(0, 43);
    movi(RCX, 0); movi(RDX, 0); call_slot(imps[EVUNREG].slot); bool_eax(); want(0, 44);
    finish();
    return save(dir, "xuser.exe");
}

/* xapi.exe: QueryApiImpl's areas as COM objects: the ids, the errors, a slot called with its arguments one place
   down (the stack ones too), another interface of the same API */
static void wguid(uint32_t at, uint32_t d1, uint16_t d2, uint16_t d3, const char *d4)
{ w32(at, d1); w16(at + 4, d2); w16(at + 6, d3); memcpy(img + at + 8, d4, 8); }
/* call the slot K of the object whose address is in RCX */
static void call_vt(uint32_t k) { put("\x48\x8B\x01", 3); b1(0xFF); b1(0x90); d32(8 * k); }
static void query(uint32_t api, uint32_t iid, uint32_t out, const struct imp *q)
{ lea(RCX, api); lea(RDX, iid); lea(R8, out); call_slot(q->slot); }

static int xapi(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "QueryApiImpl", 0, 0 },
    };
    const uint32_t O = 0x3100, SZ = 0x3180, BUF = 0x3200, G = 0x3800;
    const uint32_t G_UNK = G, G_GAME = G + 16, G_SYS = G + 32, G_FEAT = G + 48, G_USER = G + 64, G_GT = G + 80,
                   G_EVT = G + 96, G_API = G + 112, G_IUNK = G + 128, G_PKG = G + 144, G_PKGO = G + 160;
    const uint32_t NOINT = 0x80004002, POINTER = 0x80004003, INVALID = 0x80070057, SMALL = 0x8007007A;
    headers();
    imports(imps, 1);
    relocs();
    wguid(G_UNK, 0x11111111, 0x2222, 0x3333, "\x44\x44\x55\x55\x55\x55\x55\x55");
    wguid(G_GAME, 0x973A344E, 0x24BF, 0x4D0F, "\x84\x57\x56\xC5\x34\x89\x2B\x29");
    wguid(G_SYS, 0xE349BD1A, 0xFC20, 0x4E40, "\xB9\x9C\x41\x78\xCC\x6B\x40\x9F");
    wguid(G_FEAT, 0x8836FE87, 0xEDB9, 0x4FE3, "\x8D\xAD\x05\xF0\xD2\xCD\x5B\x40");
    wguid(G_USER, 0x01ACD177, 0x91F9, 0x4763, "\xA3\x8E\xCC\xBB\x55\xCE\x32\xE0");
    wguid(G_GT, 0xCEF4FAC0, 0x7676, 0x4A94, "\xA1\x19\x4C\x43\xF9\xEB\x5B\x74");
    wguid(G_EVT, 0xBBFBDCC7, 0xBFE7, 0x409B, "\xA5\xCA\xED\xF0\x54\x96\x0B\x4D");
    wguid(G_API, 0x073B7DCB, 0x1FCF, 0x4030, "\x94\xBE\xE3\xC9\xEB\x62\x34\x28");
    wguid(G_PKG, 0xAF406016, 0xE850, 0x4AA8, "\xA8\x8D\x2F\x3D\xCB\x9D\xAC\x7E");
    wguid(G_PKGO, 0x0B9D556E, 0xAB70, 0x43F4, "\xBA\xA0\x99\x99\xAC\x4C\xB0\x40");
    wguid(G_IUNK, 0x00000000, 0x0000, 0x0000, "\xC0\x00\x00\x00\x00\x00\x00\x46");
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* the errors: a null id, a null riid, a null out, an id nobody has, an riid the area does not take */
    movi(RCX, 0); lea(RDX, G_GAME); lea(R8, O); call_slot(imps[0].slot); want32(POINTER, 1);
    lea(RCX, G_GAME); movi(RDX, 0); lea(R8, O); call_slot(imps[0].slot); want32(POINTER, 2);
    lea(RCX, G_GAME); lea(RDX, G_GAME); movi(R8, 0); call_slot(imps[0].slot); want32(POINTER, 3);
    lea(RAX, O); movi(RCX, 7); stx(); query(G_UNK, G_UNK, O, &imps[0]); want32(NOINT, 4);
    ld(RAX, O); want(0, 5);                                     /* *out cleared first */
    query(G_GAME, G_SYS, O, &imps[0]); want32(NOINT, 6);
    /* XGame: slot 3 is XGameGetXboxTitleId(this, &id) */
    query(G_GAME, G_GAME, O + 8, &imps[0]); want32(0, 7);
    ld(RCX, O + 8); lea(RDX, SZ); call_vt(3); want32(0, 8);
    ld(RAX, SZ); want32(0x58535045, 9);
    query(G_GAME, G_IUNK, O + 16, &imps[0]); want32(0, 10);      /* IUnknown: the same object */
    ld(RAX, O + 16); cmpm(O + 8); unless(JZ, 11);
    /* XSystem: the console id is 39 bytes, a small buffer is E_NOT_SUFFICIENT_BUFFER; the first slots are IUnknown's */
    query(G_SYS, G_SYS, O + 24, &imps[0]); want32(0, 12);
    ld(RCX, O + 24); movi(RDX, 39); lea(R8, BUF); lea(R9, SZ); call_vt(3); want32(0, 13);
    ld(RAX, SZ); want(39, 14);
    lea(RAX, BUF); ldx(0); movi(RCX, 0x4E4F432E45505358ull); cmpr(RCX); unless(JZ, 15);   /* "XSPE.CON" */
    lea(RAX, BUF); ldx(32); movi(RCX, 0x0000303030303030ull); cmpr(RCX); unless(JZ, 16);  /* "000000\0\0" */
    ld(RCX, O + 24); movi(RDX, 10); lea(R8, BUF); lea(R9, SZ); call_vt(3); want32(SMALL, 17);
    ld(RCX, O + 24); call_vt(1); want(1, 18);                      /* AddRef */
    /* XFeature: every feature up to 21 */
    query(G_FEAT, G_FEAT, O + 32, &imps[0]); want32(0, 19);
    ld(RCX, O + 32); movi(RDX, 21); lea(R8, BUF); call_vt(3); want32(0, 20);
    lea(RAX, BUF); ldx32(0); put("\x0F\xB6\xC0", 3); want(1, 21);
    ld(RCX, O + 32); movi(RDX, 22); lea(R8, BUF); call_vt(3); want32(0, 22);
    lea(RAX, BUF); ldx32(0); put("\x0F\xB6\xC0", 3); want(0, 23);
    /* XGameEvent: a null user is E_INVALIDARG */
    query(G_EVT, G_EVT, O + 40, &imps[0]); want32(0, 24);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, O + 40); movi(RDX, 0); movi(R8, 0); movi(R9, 0); zero_slot(0x20); zero_slot(0x28);
    call_vt(3);
    put("\x48\x83\xC4\x30", 4); want32(INVALID, 25);
    /* ApiImpl: slot 4 is XAsyncGetResultSize(this, async, size): a null size is E_POINTER, a null block E_INVALIDARG */
    query(G_API, G_API, O + 48, &imps[0]); want32(0, 26);
    ld(RCX, O + 48); movi(RDX, 0); movi(R8, 0); call_vt(4); want32(POINTER, 27);
    ld(RCX, O + 48); movi(RDX, 0); lea(R8, SZ); call_vt(4); want32(INVALID, 28);
    /* XUser: AddAsync (slot 7), AddResult (slot 8), then CheckPrivilege (slot 20) with two stack arguments */
    query(G_USER, G_USER, O + 56, &imps[0]); want32(0, 29);
    ld(RCX, O + 56); movi(RDX, 0); lea(R8, BUF + 0x100); call_vt(7); want32(0, 30);
    ld(RCX, O + 56); lea(RDX, BUF + 0x100); lea(R8, O + 64); call_vt(8); want32(0, 31);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, O + 56); ld(RDX, O + 64); movi(R8, 0); movi(R9, 1);
    lea(RAX, BUF + 0x80); put("\x48\x89\x44\x24\x20", 5);                 /* has-privilege */
    lea(RAX, BUF + 0x88); put("\x48\x89\x44\x24\x28", 5);                 /* reason */
    call_vt(20);
    put("\x48\x83\xC4\x30", 4); want32(0, 32);
    lea(RAX, BUF + 0x80); ldx32(0); put("\x0F\xB6\xC0", 3); want(1, 33);
    /* the gamertag's own interface: another object of the same API, its slot 3 takes the component */
    ld(RCX, O + 56); lea(RDX, G_GT); lea(R8, O + 72); call_vt(0); want32(0, 34);
    ld(RAX, O + 72); cmpm(O + 56); unless(JNZ, 35);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, O + 72); ld(RDX, O + 64); movi(R8, 0); movi(R9, 16); lea(RAX, BUF + 0x10); put("\x48\x89\x44\x24\x20", 5);
    lea(RAX, SZ); put("\x48\x89\x44\x24\x28", 5);
    call_vt(3);
    put("\x48\x83\xC4\x30", 4); want32(0, 36);
    lea(RAX, BUF + 0x10); ldx32(0); want32(0x65707378, 37);                       /* "xspe" */
    /* XPackage: the one package; the older interface of the same API is another object */
    query(G_PKG, G_PKG, O + 80, &imps[0]); want32(0, 38);
    ld(RCX, O + 80); lea(RDX, BUF + 0x20); call_vt(3); want32(0, 39);
    lea(RAX, BUF + 0x20); ldx32(0); put("\x0F\xB6\xC0", 3); want(1, 40);
    ld(RCX, O + 80); movi(RDX, 43); lea(R8, BUF + 0x40); call_vt(4); want32(0, 41);
    lea(RAX, BUF + 0x40); ldx32(0); want32(0x65707358, 42);                /* "Xspe" */
    ld(RCX, O + 80); movi(RDX, 10); lea(R8, BUF + 0x40); call_vt(4); want32(SMALL, 43);
    ld(RCX, O + 80); movi(RDX, 9); lea(R8, BUF + 0x60); call_vt(12); want32(0x80070006, 44);   /* no monitor */
    lea(RAX, G + 0xC0); movi(RCX, 0x6B70); stx();                               /* "pk" */
    ld(RCX, O + 80); lea(RDX, G + 0xC0); lea(R8, O + 88); call_vt(23); want32(0, 45);
    ld(RAX, O + 88); movi(RCX, 0x5041434B00000001ull); cmpr(RCX); unless(JZ, 46);
    ld(RCX, O + 80); ld(RDX, O + 88); lea(R8, SZ); call_vt(27); want32(0, 47);
    ld(RAX, SZ); want(15, 48);
    query(G_PKG, G_PKGO, O + 96, &imps[0]); want32(0, 49);
    ld(RAX, O + 96); cmpm(O + 80); unless(JNZ, 50);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, O + 96); movi(RDX, 0); movi(R8, 0); movi(R9, 0); zero_slot(0x20);
    call_vt(39);
    put("\x48\x83\xC4\x30", 4); want32(INVALID, 51);
    finish();
    return save(dir, "xapi.exe");
}

/* xsave.exe: XGameSave's in-memory store through the flat exports and one call of the table */
static void sstr(uint32_t at, const char *t) { memcpy(img + at, t, strlen(t) + 1); }
static void cstore(uint32_t dst_rva, uint32_t src_rva) { lea(RAX, src_rva); st(dst_rva, RAX); }

static int xsave(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XUserAddAsync", 0, 0 },
        { "xgameruntime.dll", "XUserAddResult", 0, 0 },
        { "xgameruntime.dll", "XGameSaveInitializeProvider", 0, 0 },
        { "xgameruntime.dll", "XGameSaveGetRemainingQuota", 0, 0 },
        { "xgameruntime.dll", "XGameSaveCreateContainer", 0, 0 },
        { "xgameruntime.dll", "XGameSaveEnumerateContainerInfo", 0, 0 },
        { "xgameruntime.dll", "XGameSaveEnumerateContainerInfoByName", 0, 0 },
        { "xgameruntime.dll", "XGameSaveGetContainerInfo", 0, 0 },
        { "xgameruntime.dll", "XGameSaveCreateUpdate", 0, 0 },
        { "xgameruntime.dll", "XGameSaveSubmitBlobWrite", 0, 0 },
        { "xgameruntime.dll", "XGameSaveSubmitBlobDelete", 0, 0 },
        { "xgameruntime.dll", "XGameSaveSubmitUpdate", 0, 0 },
        { "xgameruntime.dll", "XGameSaveCloseUpdate", 0, 0 },
        { "xgameruntime.dll", "XGameSaveEnumerateBlobInfo", 0, 0 },
        { "xgameruntime.dll", "XGameSaveReadBlobData", 0, 0 },
        { "xgameruntime.dll", "XGameSaveReadBlobDataAsync", 0, 0 },
        { "xgameruntime.dll", "XGameSaveReadBlobDataResult", 0, 0 },
        { "xgameruntime.dll", "XGameSaveDeleteContainer", 0, 0 },
        { "xgameruntime.dll", "XGameSaveFilesGetFolderWithUiAsync", 0, 0 },
        { "xgameruntime.dll", "XGameSaveFilesGetFolderWithUiResult", 0, 0 },
        { "xgameruntime.dll", "QueryApiImpl", 0, 0 },
    };
    enum { ADD, ADDRES, INIT, QUOTA, CREATE, ENUMC, ENUMCN, GETC, CREUPD, BWRITE, BDEL, SUBMIT, CLOSEUPD, ENUMB,
           READ, READA, READR, DELETE, FOLDA, FOLDR, QAPI };
    const uint32_t USER = 0x3100, P = 0x3108, P2 = 0x3110, C = 0x3118, C2 = 0x3120, U = 0x3128, CNT = 0x3130,
                   SZ = 0x3138, NC = 0x3140, OBJ = 0x3148, NAMES = 0x3300, BLK = 0x3A00, BUF = 0x3600;
    const uint32_t CBA = 0x1F00;
    const uint32_t S_CFG = 0x3400, S_EMPTY = 0x3420, S_DOTS = 0x3430, S_SLOT1 = 0x3440, S_SLOT2 = 0x3450,
                   S_PRE = 0x3460, S_PRE2 = 0x3470, S_SAN = 0x3480, S_NOPE = 0x3490, S_DISP = 0x34A0,
                   S_A = 0x34B0, S_B = 0x34C0, S_ZZ = 0x34D0, S_DATA = 0x34E0, G_SAVE = 0x3500;
    const uint32_t INVALID = 0x80070057, NOTSYNC = 0x80830002, SMALL = 0x80830007, NOBLOB = 0x80830008,
                   NOTSUP = 0x80070032;
    headers();
    imports(imps, 21);
    relocs();
    pc = CBA;                                     /* (info, ctx): [ctx] + 1; true */
    put("\x48\xFF\x02\xB0\x01\xC3", 6);
    sstr(S_CFG, "cfg one"); sstr(S_EMPTY, ""); sstr(S_DOTS, ".."); sstr(S_SLOT1, "slot 1"); sstr(S_SLOT2, "slot2");
    sstr(S_PRE, "slot"); sstr(S_PRE2, "slot "); sstr(S_SAN, "slot_1"); sstr(S_NOPE, "nope"); sstr(S_DISP, "disp");
    sstr(S_A, "a"); sstr(S_B, "b"); sstr(S_ZZ, "zz"); sstr(S_DATA, "ABCDEFGH");
    wguid(G_SAVE, 0x704C3F58, 0xE629, 0x4CC2, "\xB1\x97\x30\x51\x1B\x99\x6F\xE2");
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    const uint32_t B0 = BLK, B1 = BLK + 0x40, B2 = BLK + 0x80;
    /* the user, then the provider: a null user, an empty or dots-only configuration id are E_INVALIDARG */
    movi(RCX, 0); lea(RDX, B0); call_slot(imps[ADD].slot); want32(0, 1);
    lea(RCX, B0); lea(RDX, USER); call_slot(imps[ADDRES].slot); want32(0, 2);
    movi(RCX, 0); lea(RDX, S_CFG); movi(R8, 0); lea(R9, P); call_slot(imps[INIT].slot); want32(INVALID, 3);
    ld(RCX, USER); lea(RDX, S_EMPTY); movi(R8, 0); lea(R9, P); call_slot(imps[INIT].slot); want32(INVALID, 4);
    ld(RCX, USER); lea(RDX, S_DOTS); movi(R8, 0); lea(R9, P); call_slot(imps[INIT].slot); want32(INVALID, 5);
    ld(RCX, USER); lea(RDX, S_CFG); movi(R8, 0); lea(R9, P); call_slot(imps[INIT].slot); want32(0, 6);
    ld(RCX, P); lea(RDX, SZ); call_slot(imps[QUOTA].slot); want32(0, 7);
    ld(RAX, SZ); want32(0x10000000, 8);
    /* two containers, "slot 1" kept as "slot_1" */
    ld(RCX, P); lea(RDX, S_SLOT1); lea(R8, C); call_slot(imps[CREATE].slot); want32(0, 9);
    ld(RCX, P); lea(RDX, S_SLOT2); lea(R8, C2); call_slot(imps[CREATE].slot); want32(0, 10);
    ld(RCX, P); lea(RDX, S_SLOT1); lea(R8, OBJ); call_slot(imps[CREATE].slot); want32(0, 11);   /* again: S_OK */
    movi(RAX, 0); st(CNT, RAX);
    ld(RCX, P); lea(RDX, CNT); lea(R8, CBA); call_slot(imps[ENUMC].slot); want32(0, 12);
    ld(RAX, CNT); want(2, 13);
    movi(RAX, 0); st(CNT, RAX);
    ld(RCX, P); lea(RDX, S_PRE); lea(R8, CNT); lea(R9, CBA); call_slot(imps[ENUMCN].slot); want32(0, 14);
    ld(RAX, CNT); want(2, 15);
    movi(RAX, 0); st(CNT, RAX);
    ld(RCX, P); lea(RDX, S_PRE2); lea(R8, CNT); lea(R9, CBA); call_slot(imps[ENUMCN].slot); want32(0, 16);   /* raw "slot " */
    ld(RAX, CNT); want(0, 17);
    movi(RAX, 0); st(CNT, RAX);
    ld(RCX, P); lea(RDX, S_SAN); lea(R8, CNT); lea(R9, CBA); call_slot(imps[GETC].slot); want32(0, 18);
    ld(RAX, CNT); want(1, 19);
    ld(RCX, P); lea(RDX, S_NOPE); lea(R8, CNT); lea(R9, CBA); call_slot(imps[GETC].slot); want32(NOTSYNC, 20);
    /* an update: two writes, submitted; the quota falls by 11 bytes */
    ld(RCX, C); lea(RDX, S_DISP); lea(R8, U); call_slot(imps[CREUPD].slot); want32(0, 21);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, U); lea(RDX, S_A); lea(R8, S_DATA); movi(R9, 8); call_slot(imps[BWRITE].slot);
    put("\x48\x83\xC4\x30", 4); want32(0, 22);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, U); lea(RDX, S_B); lea(R8, S_DATA); movi(R9, 3); call_slot(imps[BWRITE].slot);
    put("\x48\x83\xC4\x30", 4); want32(0, 23);
    ld(RCX, U); call_slot(imps[SUBMIT].slot); want32(0, 24);
    ld(RCX, U); call_slot(imps[CLOSEUPD].slot);
    ld(RCX, P); lea(RDX, SZ); call_slot(imps[QUOTA].slot); want32(0, 25);
    ld(RAX, SZ); want32(0x10000000 - 11, 26);
    movi(RAX, 0); st(CNT, RAX);
    ld(RCX, C); lea(RDX, CNT); lea(R8, CBA); call_slot(imps[ENUMB].slot); want32(0, 27);
    ld(RAX, CNT); want(2, 28);
    /* read "a": a record of 24 bytes, then "a\0" and the 8 bytes: 34 bytes */
    cstore(NAMES, S_A);
    movi(RAX, 1); st(NC, RAX);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, C); lea(RDX, NAMES); lea(R8, NC); movi(R9, 256); lea(RAX, BUF); put("\x48\x89\x44\x24\x20", 5);
    call_slot(imps[READ].slot);
    put("\x48\x83\xC4\x30", 4); want32(0, 29);
    lea(RAX, BUF); ldx32(8); want(8, 30);                                    /* the size */
    lea(RAX, BUF); ldx(16); ldx(0); movi(RCX, 0x4847464544434241ull); cmpr(RCX); unless(JZ, 31);   /* its data */
    lea(RAX, BUF); ldx(0); put("\x0F\xB6\x00", 3); want(0x61, 32);           /* its name "a" */
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, C); lea(RDX, NAMES); lea(R8, NC); movi(R9, 20); lea(RAX, BUF); put("\x48\x89\x44\x24\x20", 5);
    call_slot(imps[READ].slot);
    put("\x48\x83\xC4\x30", 4); want32(SMALL, 33);
    cstore(NAMES, S_ZZ);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, C); lea(RDX, NAMES); lea(R8, NC); movi(R9, 256); lea(RAX, BUF); put("\x48\x89\x44\x24\x20", 5);
    call_slot(imps[READ].slot);
    put("\x48\x83\xC4\x30", 4); want32(NOBLOB, 34);
    /* the same read, async: the result is the same data, its pointers into our buffer */
    cstore(NAMES, S_A);
    ld(RCX, C); lea(RDX, NAMES); movi(R8, 1); lea(R9, B1); call_slot(imps[READA].slot); want32(0, 35);
    movi(RAX, 0); st(NC, RAX);
    lea(RCX, B1); movi(RDX, 256); lea(R8, BUF + 0x100); lea(R9, NC); call_slot(imps[READR].slot); want32(0, 36);
    ld(RAX, NC); want(1, 37);
    lea(RAX, BUF + 0x100); ldx(16); ldx(0); movi(RCX, 0x4847464544434241ull); cmpr(RCX); unless(JZ, 38);
    /* a delete in an update, a container deleted, a second provider of the same configuration */
    ld(RCX, C); lea(RDX, S_DISP); lea(R8, U); call_slot(imps[CREUPD].slot); want32(0, 39);
    ld(RCX, U); lea(RDX, S_A); call_slot(imps[BDEL].slot); want32(0, 40);
    ld(RCX, U); call_slot(imps[SUBMIT].slot); want32(0, 41);
    movi(RAX, 0); st(CNT, RAX);
    ld(RCX, C); lea(RDX, CNT); lea(R8, CBA); call_slot(imps[ENUMB].slot); want32(0, 42);
    ld(RAX, CNT); want(1, 43);
    ld(RCX, P); lea(RDX, S_SAN); call_slot(imps[DELETE].slot); want32(0, 44);
    ld(RCX, USER); lea(RDX, S_CFG); movi(R8, 0); lea(R9, P2); call_slot(imps[INIT].slot); want32(0, 45);
    movi(RAX, 0); st(CNT, RAX);
    ld(RCX, P2); lea(RDX, CNT); lea(R8, CBA); call_slot(imps[ENUMC].slot); want32(0, 46);
    ld(RAX, CNT); want(1, 47);
    /* the table's GetContainerInfo (slot 13) is S_OK with no call for a name that is not there */
    lea(RCX, G_SAVE); lea(RDX, G_SAVE); lea(R8, OBJ); call_slot(imps[QAPI].slot); want32(0, 48);
    movi(RAX, 0); st(CNT, RAX);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, OBJ); ld(RDX, P2); lea(R8, S_NOPE); lea(R9, CNT); lea(RAX, CBA); put("\x48\x89\x44\x24\x20", 5);
    put("\x48\x8B\x01", 3); b1(0xFF); b1(0x90); d32(8 * 13);
    put("\x48\x83\xC4\x30", 4); want32(0, 49);
    ld(RAX, CNT); want(0, 50);
    /* the folder: no folder to name */
    ld(RCX, USER); lea(RDX, S_CFG); lea(R8, B2); call_slot(imps[FOLDA].slot); want32(0, 51);
    lea(RCX, B2); movi(RDX, 0); movi(R8, 0); call_slot(imps[FOLDR].slot); want32(NOTSUP, 52);
    finish();
    return save(dir, "xsave.exe");
}

/* xmisc.exe: the offline areas of QueryApiImpl: XNetworking, XStore, XGameUI, XPersistentLocalStorage, XDisplay, XSpeech */
static int xmisc(const char *dir)
{
    struct imp imps[] = { { "xgameruntime.dll", "QueryApiImpl", 0, 0 } };
    const uint32_t O = 0x3100, SZ = 0x3180, BUF = 0x3200, G = 0x3800, BLK = 0x3A00, STR = 0x3900;
    const uint32_t G_NET = G, G_STORE = G + 16, G_UI = G + 32, G_PLS = G + 48, G_HDR = G + 64, G_SHELL = G + 80,
                   G_SPEECH = G + 96;
    const uint32_t SMALL = 0x8007007A;
    headers();
    imports(imps, 1);
    relocs();
    wguid(G_NET, 0x37E56907, 0x2F10, 0x41E8, "\xB7\x2F\x36\xED\xB1\x85\x33\x1A");
    wguid(G_STORE, 0x0DD112AC, 0x7C24, 0x448C, "\xB9\x2B\x39\x60\xFB\x5B\xD3\x0C");
    wguid(G_UI, 0xDFCD4649, 0x4FF8, 0x4043, "\xBA\x07\x35\xD6\x07\xDF\x98\xB0");
    wguid(G_PLS, 0xF4FAF4D4, 0x2D04, 0x4FCE, "\xB3\xE0\x47\x4A\x71\x3A\x3E\x84");
    wguid(G_HDR, 0x03F0FE74, 0xFDD9, 0x4E5C, "\xB6\x30\xF9\x33\x9C\x47\xAC\xC5");
    wguid(G_SHELL, 0x1B339674, 0x328D, 0x4283, "\xA2\x00\x31\x71\xF1\x8D\x36\x39");
    wguid(G_SPEECH, 0x3E241977, 0x6237, 0x41E9, "\x85\x59\x10\x2C\x2D\x99\x83\xF1");
    memcpy(img + STR, "Player1", 8);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* XNetworking: the port (slot 5), the hint (15), the security information (10, 11, 12) */
    query(G_NET, G_NET, O, &imps[0]); want32(0, 1);
    ld(RCX, O); movi(RDX, 0); lea(R8, SZ); call_vt(5); want32(0, 2);
    ld(RAX, SZ); put("\x0F\xB7\xC0", 3); want(3074, 3);
    ld(RCX, O); lea(RDX, BUF); call_vt(15); want32(0, 4);
    lea(RAX, BUF); ldx32(0); put("\x0F\xB6\xC0", 3); want(2, 5);
    lea(RAX, BUF); ldx32(12); put("\x0F\xB6\xC0", 3); want(1, 6);
    ld(RCX, O); movi(RDX, 0); lea(R8, BLK); call_vt(10); want32(0, 7);
    ld(RCX, O); lea(RDX, BLK); lea(R8, SZ); call_vt(11); want32(0, 8);
    ld(RAX, SZ); want(16, 9);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, O); lea(RDX, BLK); movi(R8, 64); lea(R9, BUF + 0x20); lea(RAX, SZ); put("\x48\x89\x44\x24\x20", 5);
    call_vt(12);
    put("\x48\x83\xC4\x30", 4); want32(0, 10);
    ld(RCX, O); movi(RDX, 0); movi(R8, 0); call_vt(23); want32(0x80070057, 11);    /* an empty setting name is E_INVALIDARG */
    /* XStore: a context handle, the game license (async, 104 bytes), the package id, an empty async and a status slot */
    query(G_STORE, G_STORE, O + 8, &imps[0]); want32(0, 12);
    ld(RCX, O + 8); movi(RDX, 0); lea(R8, O + 16); call_vt(3); want32(0, 13);
    ld(RAX, O + 16); want32(0x57000001, 14);
    ld(RCX, O + 8); ld(RDX, O + 16); lea(R8, BLK + 0x40); call_vt(28); want32(0, 15);
    ld(RCX, O + 8); lea(RDX, BLK + 0x40); lea(R8, BUF + 0x80); call_vt(29); want32(0, 16);
    lea(RAX, BUF + 0x80); ldx32(0); want32(0x31303030, 17);                            /* "0001" */
    lea(RAX, BUF + 0x80); ldx32(16); put("\xC1\xE8\x10\x0F\xB6\xC0", 6); want(1, 18);  /* isActive, the byte at 18 */
    lea(RAX, BUF + 0x80); ldx32(100); want32(0x7FFFFFFF, 19);
    ld(RCX, O + 8); lea(RDX, STR); movi(R8, 10); lea(R9, BUF + 0x20); call_vt(65); want32(SMALL, 20);
    ld(RCX, O + 8); ld(RDX, O + 16); lea(R8, BLK + 0x80); call_vt(17); want32(0, 21);
    ld(RCX, O + 8); lea(RDX, BLK + 0x80); call_vt(40); want32(0, 22);                  /* an unnamed slot: the async status */
    ld(RCX, O + 8); ld(RDX, O + 16); call_vt(22); bool_eax(); want(1, 23);
    /* XGameUI: the text entry's result is its default text */
    query(G_UI, G_UI, O + 24, &imps[0]); want32(0, 24);
    put("\x48\x83\xEC\x40", 4);
    ld(RCX, O + 24); lea(RDX, BLK + 0xC0); movi(R8, 0); movi(R9, 0);
    lea(RAX, STR); put("\x48\x89\x44\x24\x20", 5); zero_slot(0x28); zero_slot(0x30);
    call_vt(17);
    put("\x48\x83\xC4\x40", 4); want32(0, 25);
    ld(RCX, O + 24); lea(RDX, BLK + 0xC0); lea(R8, SZ); call_vt(18); want32(0, 26);
    ld(RAX, SZ); want(8, 27);
    put("\x48\x83\xEC\x30", 4);
    ld(RCX, O + 24); lea(RDX, BLK + 0xC0); movi(R8, 64); lea(R9, BUF + 0x20); lea(RAX, SZ); put("\x48\x89\x44\x24\x20", 5);
    call_vt(19);
    put("\x48\x83\xC4\x30", 4); want32(0, 28);
    lea(RAX, BUF + 0x20); ldx32(0); want32(0x79616C50, 29);                            /* "Play" */
    /* XPersistentLocalStorage: the path's size, the space */
    query(G_PLS, G_PLS, O + 32, &imps[0]); want32(0, 30);
    ld(RCX, O + 32); lea(RDX, SZ); call_vt(3); want32(0, 31);
    ld(RAX, SZ); want(7, 32);
    ld(RCX, O + 32); lea(RDX, BUF + 0x40); call_vt(5); want32(0, 33);
    lea(RAX, BUF + 0x40); ldx32(0); want32(0x80000000, 34);
    /* XDisplay: HDR says SDR; the shell's deferral handle is the next of the shared counter */
    query(G_HDR, G_HDR, O + 40, &imps[0]); want32(0, 35);
    lea(RAX, BUF + 0x60); movi(RCX, 7); stx();
    ld(RCX, O + 40); lea(RDX, BUF + 0x60); movi(R8, 0); call_vt(3); want32(0, 36);
    lea(RAX, BUF + 0x60); ldx32(0); want(0, 37);
    query(G_SHELL, G_SHELL, O + 48, &imps[0]); want32(0, 38);
    ld(RCX, O + 48); lea(RDX, SZ); call_vt(4); want32(0, 39);
    ld(RAX, SZ); want32(0x57000002, 40);
    /* XSpeechSynthesizer: a handle, a stream of 44 bytes */
    query(G_SPEECH, G_SPEECH, O + 56, &imps[0]); want32(0, 41);
    ld(RCX, O + 56); lea(RDX, SZ); call_vt(9); want32(0, 42);
    ld(RAX, SZ); want32(0x57000003, 43);
    ld(RCX, O + 56); ld(RDX, SZ); lea(R8, SZ + 8); call_vt(15); want32(0, 44);
    lea(RAX, SZ + 8); ldx32(0); want(44, 45);
    finish();
    return save(dir, "xmisc.exe");
}

/* xbl.exe: XSAPI's Xbl calls, offline */
static void imm_slot(uint8_t disp, uint32_t v) { put("\x48\xC7\x44\x24", 4); b1(disp); d32(v); }

enum { X_INIT, X_ISINIT, X_SCID, X_CTXNEW, X_PROF, X_PROFR, X_TAG, X_TAGR, X_PSET, X_PGET, X_PGETR, X_AUPD, X_ALIST,
       X_ALISTR, X_AGETS, X_ACLOSE, X_A1, X_A1R, X_STAT, X_STATR, X_MCREATE, X_MJOIN, X_MSTATE, X_MCLOSED, X_MLEAVE };

/* the achievement list (unlocked only, skip) in the async block BLK, its result's count into CNT */
static void emit_list(const struct imp *im, uint32_t ctx, int unl, int skip, uint32_t blk, uint32_t res, uint32_t arr,
                      uint32_t cnt)
{
    ld(RCX, ctx); movi(RDX, 0); movi(R8, 0); movi(R9, 0);
    put("\x48\x83\xEC\x50", 4); imm_slot(0x20, unl); imm_slot(0x28, 0); imm_slot(0x30, skip); imm_slot(0x38, 0);
    lea(RAX, blk); put("\x48\x89\x44\x24\x40", 5);
    call_slot(im[X_ALIST].slot); put("\x48\x83\xC4\x50", 4);
}

static int xbl(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XblInitialize", 0, 0 },
        { "xgameruntime.dll", "XblIsInitialized", 0, 0 },
        { "xgameruntime.dll", "XblGetScid", 0, 0 },
        { "xgameruntime.dll", "XblContextCreateHandle", 0, 0 },
        { "xgameruntime.dll", "XblProfileGetUserProfileAsync", 0, 0 },
        { "xgameruntime.dll", "XblProfileGetUserProfileResult", 0, 0 },
        { "xgameruntime.dll", "XblProfileGetGamertagAsync", 0, 0 },
        { "xgameruntime.dll", "XblProfileGetGamertagResult", 0, 0 },
        { "xgameruntime.dll", "XblPresenceSetPresenceAsync", 0, 0 },
        { "xgameruntime.dll", "XblPresenceGetPresenceAsync", 0, 0 },
        { "xgameruntime.dll", "XblPresenceGetPresenceResult", 0, 0 },
        { "xgameruntime.dll", "XblAchievementsUpdateAchievementAsync", 0, 0 },
        { "xgameruntime.dll", "XblAchievementsGetAchievementsForTitleIdAsync", 0, 0 },
        { "xgameruntime.dll", "XblAchievementsGetAchievementsForTitleIdResult", 0, 0 },
        { "xgameruntime.dll", "XblAchievementsResultGetAchievements", 0, 0 },
        { "xgameruntime.dll", "XblAchievementsResultCloseHandle", 0, 0 },
        { "xgameruntime.dll", "XblAchievementsGetAchievementAsync", 0, 0 },
        { "xgameruntime.dll", "XblAchievementsGetAchievementResult", 0, 0 },
        { "xgameruntime.dll", "XblUserStatisticsGetSingleUserStatisticAsync", 0, 0 },
        { "xgameruntime.dll", "XblUserStatisticsGetSingleUserStatisticResult", 0, 0 },
        { "xgameruntime.dll", "XblMultiplayerCreateSessionHandle", 0, 0 },
        { "xgameruntime.dll", "XblMultiplayerSessionJoin", 0, 0 },
        { "xgameruntime.dll", "XblMultiplayerSessionGetState", 0, 0 },
        { "xgameruntime.dll", "XblMultiplayerSessionSetClosed", 0, 0 },
        { "xgameruntime.dll", "XblMultiplayerSessionLeave", 0, 0 },
    };
    const uint32_t CTX = 0x3100, SZ = 0x3108, USED = 0x3110, RES = 0x3118, ARR = 0x3120, CNT = 0x3128, SH = 0x3130,
                   BLK = 0x3A00, BUF = 0x3400, STR = 0x3900;
    const uint32_t S_A1 = STR, S_A2 = STR + 8, S_EMPTY = STR + 16, S_HI = STR + 24, S_ZZ = STR + 32, S_ABC = STR + 40;
    const uint32_t INVALID = 0x80070057, SMALL = 0x8007007A;
    headers();
    imports(imps, 25);
    relocs();
    sstr(S_A1, "A1"); sstr(S_A2, "A2"); sstr(S_EMPTY, ""); sstr(S_HI, "hi"); sstr(S_ZZ, "zz"); sstr(S_ABC, "abc");
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* the configuration: the default scid (36 characters), a small buffer */
    movi(RCX, 0); call_slot(imps[X_INIT].slot); want32(0, 1);
    lea(RCX, SZ); call_slot(imps[X_ISINIT].slot); want32(0, 2);
    lea(RAX, SZ); ldx32(0); put("\x0F\xB6\xC0", 3); want(1, 3);
    movi(RCX, 64); lea(RDX, BUF); lea(R8, USED); call_slot(imps[X_SCID].slot); want32(0, 4);
    ld(RAX, USED); want(37, 5);
    lea(RAX, BUF); ldx32(0); want32(0x30303030, 6);
    movi(RCX, 10); lea(RDX, BUF); lea(R8, USED); call_slot(imps[X_SCID].slot); want32(SMALL, 7);
    movi(RCX, 0); lea(RDX, CTX); call_slot(imps[X_CTXNEW].slot); want32(INVALID, 8);
    lea(RCX, SZ); lea(RDX, CTX); call_slot(imps[X_CTXNEW].slot); want32(0, 9);
    /* the profile: our xuid, the gamerscore */
    ld(RCX, CTX); movi(RDX, 0); lea(R8, BLK); call_slot(imps[X_PROF].slot); want32(0, 10);
    lea(RCX, BLK); lea(RDX, BUF + 0x100); call_slot(imps[X_PROFR].slot); want32(0, 11);
    lea(RAX, BUF + 0x100); ldx(0); movi(RCX, 0x0009000000000001ull); cmpr(RCX); unless(JZ, 12);
    lea(RAX, BUF + 0x100); ldx32(200); want(1000, 13);
    ld(RCX, CTX); movi(RDX, 0); lea(R8, BLK + 0x40); call_slot(imps[X_TAG].slot); want32(0, 14);
    lea(RCX, BLK + 0x40); movi(RDX, 3); lea(R8, BUF + 0x200); lea(R9, USED); call_slot(imps[X_TAGR].slot); want32(SMALL, 15);
    lea(RCX, BLK + 0x40); movi(RDX, 16); lea(R8, BUF + 0x200); lea(R9, USED); call_slot(imps[X_TAGR].slot); want32(0, 16);
    lea(RAX, BUF + 0x200); ldx32(0); want32(0x65707378, 17);
    /* presence: active with a text */
    ld(RCX, CTX); movi(RDX, 1); lea(R8, S_HI); lea(R9, BLK + 0x80); call_slot(imps[X_PSET].slot); want32(0, 18);
    ld(RCX, CTX); movi(RDX, 0); lea(R8, BLK + 0xC0); call_slot(imps[X_PGET].slot); want32(0, 19);
    lea(RCX, BLK + 0xC0); lea(RDX, BUF + 0x300); call_slot(imps[X_PGETR].slot); want32(0, 20);
    lea(RAX, BUF + 0x300); ldx32(8); want(1, 21);
    lea(RAX, BUF + 0x300); ldx32(12); put("\x0F\xB7\xC0", 3); want(0x6968, 22);          /* "hi" */
    /* achievements: an empty id, A1 at 50, A2 at 100 */
    ld(RCX, CTX); movi(RDX, 0); lea(R8, S_EMPTY); movi(R9, 10); put("\x48\x83\xEC\x30", 4);
    lea(RAX, BLK + 0x100); put("\x48\x89\x44\x24\x20", 5);
    call_slot(imps[X_AUPD].slot); put("\x48\x83\xC4\x30", 4); want32(INVALID, 23);
    ld(RCX, CTX); movi(RDX, 0); lea(R8, S_A1); movi(R9, 50); put("\x48\x83\xEC\x30", 4);
    lea(RAX, BLK + 0x140); put("\x48\x89\x44\x24\x20", 5);
    call_slot(imps[X_AUPD].slot); put("\x48\x83\xC4\x30", 4); want32(0, 24);
    ld(RCX, CTX); movi(RDX, 0); lea(R8, S_A2); movi(R9, 100); put("\x48\x83\xEC\x30", 4);
    lea(RAX, BLK + 0x180); put("\x48\x89\x44\x24\x20", 5);
    call_slot(imps[X_AUPD].slot); put("\x48\x83\xC4\x30", 4); want32(0, 25);
    /* the unlocked list: one, the achieved A2 (state 1, percent 100) */
    emit_list(imps, CTX, 1, 0, BLK + 0x1C0, RES, ARR, CNT); want32(0, 26);
    lea(RCX, BLK + 0x1C0); lea(RDX, RES); call_slot(imps[X_ALISTR].slot); want32(0, 27);
    ld(RCX, RES); lea(RDX, ARR); lea(R8, CNT); call_slot(imps[X_AGETS].slot); want32(0, 28);
    ld(RAX, CNT); want(1, 29);
    ld(RAX, ARR); ldx32(196); want(100, 30);
    ld(RAX, ARR); ldx32(192); want(1, 31);
    ld(RCX, RES); call_slot(imps[X_ACLOSE].slot);
    /* the whole list: two; skipping one: one */
    emit_list(imps, CTX, 0, 0, BLK + 0x200, RES, ARR, CNT); want32(0, 32);
    lea(RCX, BLK + 0x200); lea(RDX, RES); call_slot(imps[X_ALISTR].slot); want32(0, 33);
    ld(RCX, RES); lea(RDX, ARR); lea(R8, CNT); call_slot(imps[X_AGETS].slot); want32(0, 34);
    ld(RAX, CNT); want(2, 35);
    ld(RCX, RES); call_slot(imps[X_ACLOSE].slot);
    emit_list(imps, CTX, 0, 1, BLK + 0x240, RES, ARR, CNT); want32(0, 36);
    lea(RCX, BLK + 0x240); lea(RDX, RES); call_slot(imps[X_ALISTR].slot); want32(0, 37);
    ld(RCX, RES); lea(RDX, ARR); lea(R8, CNT); call_slot(imps[X_AGETS].slot); want32(0, 38);
    ld(RAX, CNT); want(1, 39);
    ld(RCX, RES); call_slot(imps[X_ACLOSE].slot);
    /* an achievement that is not stored: not started, 0 percent */
    ld(RCX, CTX); movi(RDX, 0); lea(R8, S_ZZ); lea(R9, BLK + 0x280); call_slot(imps[X_A1].slot); want32(0, 40);
    lea(RCX, BLK + 0x280); lea(RDX, BUF + 0x400); call_slot(imps[X_A1R].slot); want32(0, 41);
    lea(RAX, BUF + 0x400); ldx32(192); want(2, 42);
    lea(RAX, BUF + 0x400); ldx32(196); want(0, 43);
    lea(RAX, BUF + 0x400); ldx32(64); want32(0x69686341, 44);                          /* "Achi" */
    /* a statistic: the decimal of the name's FNV-1a modulo 1000000 ("433931" for "abc") */
    ld(RCX, CTX); movi(RDX, 0); lea(R8, S_ABC); lea(R9, BLK + 0x2C0); call_slot(imps[X_STAT].slot); want32(0, 45);
    lea(RCX, BLK + 0x2C0); lea(RDX, BUF + 0x500); call_slot(imps[X_STATR].slot); want32(0, 46);
    lea(RAX, BUF + 0x500); ldx32(64); want32(0x39333334, 47);
    lea(RAX, BUF + 0x500); ldx32(0); want32(0x00636261, 48);                           /* "abc" */
    /* a multiplayer session: joined, closed, left */
    movi(RCX, 0); lea(RDX, S_A1); lea(R8, S_A2); lea(R9, S_HI); put("\x48\x83\xEC\x30", 4);
    lea(RAX, SH); put("\x48\x89\x44\x24\x20", 5);
    call_slot(imps[X_MCREATE].slot); put("\x48\x83\xC4\x30", 4); want32(0, 49);
    ld(RCX, SH); movi(RDX, 0); movi(R8, 0); movi(R9, 0); call_slot(imps[X_MJOIN].slot); want32(0, 50);
    ld(RCX, SH); lea(RDX, BUF + 0x600); call_slot(imps[X_MSTATE].slot); want32(0, 51);
    lea(RAX, BUF + 0x600); ldx32(0); want(2, 52);                                      /* visibility 2 */
    lea(RAX, BUF + 0x600); ldx32(8); want(1, 53);                                      /* member count 1 */
    lea(RAX, BUF + 0x600); ldx32(12); put("\x0F\xB7\xC0", 3); want(0x0100, 54);       /* joined, not closed */
    ld(RCX, SH); movi(RDX, 1); call_slot(imps[X_MCLOSED].slot); want32(0, 55);
    ld(RCX, SH); lea(RDX, BUF + 0x600); call_slot(imps[X_MSTATE].slot); want32(0, 56);
    lea(RAX, BUF + 0x600); ldx32(12); put("\x0F\xB7\xC0", 3); want(0x0101, 57);
    ld(RCX, SH); call_slot(imps[X_MLEAVE].slot); want32(0, 58);
    ld(RCX, SH); lea(RDX, BUF + 0x600); call_slot(imps[X_MSTATE].slot); want32(0, 59);
    lea(RAX, BUF + 0x600); ldx32(8); want(0, 60);
    finish();
    return save(dir, "xbl.exe");
}

/* xwinrt.exe: XWinRT's strings, registry, factory, instance and typed interface id */
enum { W_COUNT, W_CREATE, W_RAW, W_CMP, W_GETF, W_TIID, W_REG, W_UNREG, W_DEL };

static int xwinrt(const char *dir)
{
    struct imp imps[] = {
        { "xgameruntime.dll", "XWinRTGetActivationFactoryCount", 0, 0 },
        { "xgameruntime.dll", "XWinRTCreateString", 0, 0 },
        { "xgameruntime.dll", "XWinRTGetStringRawBuffer", 0, 0 },
        { "xgameruntime.dll", "XWinRTCompareStringOrdinal", 0, 0 },
        { "xgameruntime.dll", "XWinRTGetActivationFactory", 0, 0 },
        { "xgameruntime.dll", "XWinRTTypedInterfaceIid", 0, 0 },
        { "xgameruntime.dll", "XWinRTRegisterActivationFactory", 0, 0 },
        { "xgameruntime.dll", "XWinRTUnregisterActivationFactory", 0, 0 },
        { "xgameruntime.dll", "XWinRTDeleteString", 0, 0 },
    };
    const uint32_t S1 = 0x3100, S2 = 0x3110, LEN = 0x3120, RES = 0x3128, FAC = 0x3130, INST = 0x3138, KIND = 0x3140,
                   REG = 0x3150, IIDF = 0x3200, GP = 0x3300, NOPE = 0x3340, MINE = 0x3360, BUF = 0x3400;
    const uint32_t NOCLASS = 0x80040111, NOTFOUND = 0x80070490;
    headers();
    imports(imps, 9);
    relocs();
    sstr(GP, "Windows.Gaming.Input.Gamepad"); sstr(NOPE, "No.Such.Class"); sstr(MINE, "Mine.Thing");
    sstr(S1, "abc"); sstr(S2, "ABD");
    wguid(IIDF, 0x00000035, 0, 0, "\xC0\0\0\0\0\0\0\x46");
    /* the registration record: id @0, routine @8, context @16, kind @24, items @28 */
    w32(REG + 24, 3); w32(REG + 28, 5);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    cstore(REG, MINE);
    call_slot(imps[W_COUNT].slot); want32(20, 1);
    lea(RCX, REG); call_slot(imps[W_REG].slot); want32(0, 2);
    call_slot(imps[W_COUNT].slot); want32(21, 3);
    lea(RCX, MINE); call_slot(imps[W_UNREG].slot); want32(0, 4);
    lea(RCX, MINE); call_slot(imps[W_UNREG].slot); want32(NOTFOUND, 5);
    call_slot(imps[W_COUNT].slot); want32(20, 6);
    /* strings: "abc" has length 3, compares less than "abd", equal ignoring nothing to itself */
    lea(RCX, S1); movi(RDX, 3); lea(R8, RES); call_slot(imps[W_CREATE].slot); want32(0, 7);
    ld(RCX, RES); lea(RDX, LEN); call_slot(imps[W_RAW].slot);
    ld(RAX, LEN); want(3, 8);
    ld(RCX, RES); ld(RDX, RES); movi(R8, 0); lea(R9, KIND); call_slot(imps[W_CMP].slot); want32(0, 9);
    ld(RAX, KIND); put("\x0F\xB6\xC0", 3); want(0, 10);
    /* the factory of Gamepad: an instance whose class kind is 1 (input device) and 5 slots in the vtable */
    lea(RCX, GP); lea(RDX, IIDF); lea(R8, FAC); call_slot(imps[W_GETF].slot); want32(0, 11);
    lea(RCX, NOPE); lea(RDX, IIDF); lea(R8, BUF); call_slot(imps[W_GETF].slot); want32(NOCLASS, 12);
    ld(RCX, FAC); lea(RDX, INST); call_vt(6); want32(0, 13);
    ld(RCX, INST); lea(RDX, KIND); call_vt(6); want32(0, 14);
    ld(RAX, KIND); put("\x0F\xB6\xC0", 3); want(1, 15);
    ld(RCX, INST); lea(RDX, KIND); call_vt(8); want32(0, 16);
    ld(RAX, KIND); put("\x0F\xB6\xC0", 3); want(1, 17);                                  /* offline */
    /* the typed interface id: the first word of the derivation for this class id */
    lea(RCX, GP); lea(RDX, BUF); call_slot(imps[W_TIID].slot); want32(0, 18);
    lea(RAX, BUF); ldx32(0); want32(0x2bf2ba40, 19);
    finish();
    return save(dir, "xwinrt.exe");
}

/* apu.exe: AcpHal's APU heap */
static int apu(const char *dir)
{
    struct imp imps[] = {
        { "AcpHal.dll", "ApuCreateHeap", 0, 0 },
        { "AcpHal.dll", "ApuAlloc", 0, 0 },
        { "AcpHal.dll", "ApuFree", 0, 0 },
        { "AcpHal.dll", "ApuHeapGetState", 0, 0 },
        { "AcpHal.dll", "ApuMapApuAddress", 0, 0 },
        { "AcpHal.dll", "ApuMapVirtualAddress", 0, 0 },
        { "AcpHal.dll", "ApuIsVirtualAddressValid", 0, 0 },
    };
    enum { A_CREATE, A_ALLOC, A_FREE, A_STATE, A_MAPA, A_MAPV, A_VALID };
    const uint32_t VA = 0x3100, PA = 0x3108, VB = 0x3110, PB = 0x3118, ST = 0x3200;
    const uint32_t INVALID = 0x80070057, NOMEM = 0x8007000E;
    headers();
    imports(imps, 7);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    movi(RCX, 0x1000); movi(RDX, 0); call_slot(imps[A_CREATE].slot); want32(0, 1);
    movi(RCX, 0); movi(RDX, 0); movi(R8, 100); movi(R9, 0); put("\x48\x83\xEC\x30", 4);
    put("\x48\xC7\x44\x24\x20\x00\x00\x00\x00", 9); call_slot(imps[A_ALLOC].slot); put("\x48\x83\xC4\x30", 4); want32(INVALID, 2);
    lea(RCX, VA); lea(RDX, PA); movi(R8, 100); movi(R9, 0); put("\x48\x83\xEC\x30", 4);
    put("\x48\xC7\x44\x24\x20\x00\x00\x00\x00", 9); call_slot(imps[A_ALLOC].slot); put("\x48\x83\xC4\x30", 4); want32(0, 3);
    ld(RAX, PA); want32(0x10000000, 4);
    lea(RCX, VB); lea(RDX, PB); movi(R8, 100); movi(R9, 256); put("\x48\x83\xEC\x30", 4);
    put("\x48\xC7\x44\x24\x20\x00\x00\x00\x00", 9); call_slot(imps[A_ALLOC].slot); put("\x48\x83\xC4\x30", 4); want32(0, 5);
    ld(RAX, PB); want32(0x10000100, 6);                                    /* the first aligned address after block one */
    lea(RCX, VA); movi(RCX, 0); lea(RCX, ST); movi(RDX, 0); call_slot(imps[A_STATE].slot); want32(0, 7);
    lea(RAX, ST); ldx32(16); want(2, 8);                                    /* two blocks */
    lea(RAX, ST); ldx32(4); want(200, 9);
    movi(RCX, 0x10000100); call_slot(imps[A_MAPA].slot); ld(RCX, VB); cmpr(RCX); unless(JZ, 10);
    ld(RCX, VB); call_slot(imps[A_MAPV].slot); want32(0x10000100, 11);
    ld(RCX, VB); movi(RDX, 100); call_slot(imps[A_VALID].slot); want32(1, 12);
    ld(RCX, VB); movi(RDX, 101); call_slot(imps[A_VALID].slot); want32(0, 13);
    ld(RCX, VA); call_slot(imps[A_FREE].slot); want32(0, 14);
    ld(RCX, VA); call_slot(imps[A_FREE].slot); want32(INVALID, 15);
    lea(RCX, VA); lea(RDX, PA); movi(R8, 0x2000); movi(R9, 0); put("\x48\x83\xEC\x30", 4);
    put("\x48\xC7\x44\x24\x20\x00\x00\x00\x00", 9); call_slot(imps[A_ALLOC].slot); put("\x48\x83\xC4\x30", 4); want32(NOMEM, 16);
    finish();
    return save(dir, "apu.exe");
}

/* shim.exe: the refusals and one XCurl answer of the shim DLLs */
static int shim(const char *dir)
{
    struct imp imps[] = {
        { "xaudio2_9.dll", NULL, 1, 0 },
        { "xg_xs.dll", "XGGetTexture1DLayout", 0, 0 },
        { "XCurl.dll", "curl_easy_init", 0, 0 },
        { "XCurl.dll", "curl_easy_perform", 0, 0 },
        { "Bink2Scarlett.dll", "BinkGetError", 0, 0 },
    };
    const uint32_t H = 0x3100, PP = 0x3110;
    headers();
    imports(imps, 5);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    lea(RCX, PP); movi(RDX, 0); movi(R8, 0); call_slot(imps[0].slot); want32(0x80004001, 1);
    movi(RCX, 0); movi(RDX, 0); call_slot(imps[1].slot); want32(0x80004001, 2);
    call_slot(imps[2].slot); st(H, RAX);
    ld(RCX, H); call_slot(imps[3].slot); want32(3, 3);                    /* no URL: CURLE_URL_MALFORMAT */
    call_slot(imps[4].slot); put("\x48\x85\xC0", 3); unless(JNZ, 4);      /* BinkGetError is never NULL */
    finish();
    return save(dir, "shim.exe");
}

/* ---- the session's HLE bodies: d3d12_xs, xg_xs, ws2_32 and winhttp, advapi32 and rpcrt4, dstorage, xapu's Opus ---- */

static void sub48(void) { put("\x48\x83\xEC\x30", 4); }     /* the stack arguments of a call with more than four */
static void add48(void) { put("\x48\x83\xC4\x30", 4); }
/* mov [rsp + disp], <the address of RVA> */
static void stack_lea(uint8_t disp, uint32_t rva) { lea(RAX, rva); put("\x48\x89\x44\x24", 4); b1(disp); }
/* the bytes of S from OFF as a little-endian integer of N bytes (N <= 8) */
static uint64_t packat(const char *s, int off, int n)
{
    uint64_t v = 0;
    for (int i = n - 1; i >= 0; i--) v = (v << 8) | (uint8_t)s[off + i];
    return v;
}
/* a UTF-16 string, NUL-terminated, at AT */
static void wstr(uint32_t at, const char *t)
{
    for (; *t; t++, at += 2) w16(at, (uint8_t)*t);
    w16(at, 0);
}
/* RegQueryValueExW(the key at KEY, NAME, NULL, KIND (0: NULL), DATA, SIZE) */
static void reg_query(uint32_t slot, uint32_t key, uint32_t name, uint32_t kind, uint32_t data, uint32_t size)
{
    sub48();
    stack_lea(32, data); stack_lea(40, size);
    ld(RCX, key); lea(RDX, name); movi(R8, 0);
    if (kind) lea(R9, kind); else movi(R9, 0);
    call_slot(slot);
    add48();
}
/* d3d12.exe: d3d12_xs.dll's configuration rule, device objects and their IIDs, the process debug flags, the frame
 * statistics and PresentX with a token (its suspension and its codes), a refused export and the debug interface */
static int xd3d12(const char *dir)
{
    struct imp imps[] = {
        { "d3d12_xs.dll", "D3D12ConfigureVirtualMemoryX", 0, 0 },
        { "d3d12_xs.dll", "D3D12XsCreateDevice", 0, 0 },
        { "d3d12_xs.dll", "D3D12XboxSetProcessDebugFlags", 0, 0 },
        { "d3d12_xs.dll", "D3D12XboxGetProcessDebugFlags", 0, 0 },
        { "d3d12_xs.dll", "D3D12XboxGetFrameStatisticsX", 0, 0 },
        { "d3d12_xs.dll", "D3D12XboxPresentX", 0, 0 },
        { "d3d12_xs.dll", "D3D12XboxSuspendX", 0, 0 },
        { "d3d12_xs.dll", "D3D12XboxAcquireShadow", 0, 0 },
        { "d3d12_xs.dll", "D3D12XsGetDebugInterface", 0, 0 },
    };
    enum { D3_VM, D3_CREATE, D3_SETDBG, D3_GETDBG, D3_STATS, D3_PRESENT, D3_SUSPEND, D3_SHADOW, D3_DBGIF };
    const uint32_t VM1 = 0x3100, VM2 = 0x3120, VM3 = 0x3140, G_DEV = 0x3200, G_UNK = 0x3220, G_BAD = 0x3240,
                   PP = 0x3300, PP2 = 0x3308, DEV = 0x3380, PLANE = 0x3400, STATS = 0x3500, DBG = 0x3600;
    const uint32_t E_INV = 0x80070057, E_NOIF = 0x80004002, E_NOT = 0x80004001;
    headers();
    imports(imps, 9);
    relocs();
    wguid(G_DEV, 0x189819f1, 0x1db6, 0x4b57, "\xbe\x54\x18\x21\x33\x9b\x85\xf7");   /* ID3D12Device */
    wguid(G_UNK, 0, 0, 0, "\xC0\0\0\0\0\0\0\x46");                                     /* IUnknown */
    wguid(G_BAD, 0x7b7166ec, 0x21c7, 0x44ae, "\xb2\x1a\xc9\xae\x32\x1a\xe3\x69");      /* not a device */
    /* the virtual memory record: flags @0, units of 4 MB @4, Result0 @16, Result1 @24 */
    w32(VM1, 1); w32(VM1 + 4, 33); w64(VM1 + 16, 0x1234); w64(VM1 + 24, 0x5678);
    w32(VM2, 0); w32(VM2 + 4, 34); w64(VM2 + 16, 0x1234);
    w32(VM3, 2); w32(VM3 + 4, 1);
    /* the plane: W @0, H @4, Token @8 */
    w32(PLANE, 1280); w32(PLANE + 4, 720); w64(PLANE + 8, 7);
    w64(PP2, 0xDEADBEEF); w64(DBG, 0xAB);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* D3D12ConfigureVirtualMemoryX: units up to 33 and flag bit 0 are E_OK; more units, another flag, or null are E_INVALIDARG */
    lea(RCX, VM1); call_slot(imps[D3_VM].slot); want32(0x10000000, 1);
    lea(RAX, VM1 + 16); ldx(0); want(0, 2);
    lea(RAX, VM1 + 24); ldx(0); want(0, 3);
    lea(RCX, VM2); call_slot(imps[D3_VM].slot); want32(E_INV, 4);
    lea(RAX, VM2 + 16); ldx(0); want(0x1234, 5);                       /* nothing written */
    lea(RCX, VM3); call_slot(imps[D3_VM].slot); want32(E_INV, 6);
    movi(RCX, 0); call_slot(imps[D3_VM].slot); want32(E_INV, 7);
    /* XsCreateDevice: ID3D12Device and IUnknown make a device; another IID is E_NOINTERFACE, *pp 0; a null riid E_INVALIDARG */
    movi(RCX, 0); movi(RDX, 0xC000); lea(R8, G_DEV); lea(R9, PP); call_slot(imps[D3_CREATE].slot); want32(0, 8);
    ld(RAX, PP); put("\x48\x85\xC0", 3); unless(JNZ, 9);
    ld(RAX, PP); st(DEV, RAX);
    movi(RCX, 0); movi(RDX, 0xC000); lea(R8, G_UNK); lea(R9, PP); call_slot(imps[D3_CREATE].slot); want32(0, 10);
    movi(RCX, 0); movi(RDX, 0xC000); lea(R8, G_BAD); lea(R9, PP2); call_slot(imps[D3_CREATE].slot); want32(E_NOIF, 11);
    lea(RAX, PP2); ldx(0); want(0, 12);
    movi(RCX, 0); movi(RDX, 0xC000); movi(R8, 0); lea(R9, PP); call_slot(imps[D3_CREATE].slot); want32(E_INV, 13);
    /* the process debug flags: zero at first, the value set is the value got */
    call_slot(imps[D3_GETDBG].slot); want32(0, 14);
    movi(RCX, 0x5A); call_slot(imps[D3_SETDBG].slot);
    call_slot(imps[D3_GETDBG].slot); want32(0x5A, 15);
    /* PresentX: the token of the plane is kept; a null plane is -1; the frame statistics count the flip */
    ld(RCX, DEV); lea(RDX, PLANE); call_slot(imps[D3_PRESENT].slot); want32(0, 16);
    ld(RCX, DEV); movi(RDX, 0); call_slot(imps[D3_PRESENT].slot); want32(0xFFFFFFFF, 17);
    ld(RCX, DEV); lea(RDX, STATS); call_slot(imps[D3_STATS].slot); want32(0, 18);
    lea(RAX, STATS); ldx(0); want(1, 19);                              /* PresentedFrameCount */
    lea(RAX, STATS); ldx(8); want(7, 20);                              /* LastPresentedToken */
    lea(RAX, STATS); ldx32(24); want(60, 21);                          /* the interval's rate, 60 Hz at first */
    /* SuspendX: the present is E_SUSPENDED (-4) and is not counted */
    ld(RCX, DEV); movi(RDX, 0); call_slot(imps[D3_SUSPEND].slot); want32(0, 22);
    ld(RCX, DEV); lea(RDX, PLANE); call_slot(imps[D3_PRESENT].slot); want32(0xFFFFFFFC, 23);
    ld(RCX, DEV); lea(RDX, STATS); call_slot(imps[D3_STATS].slot); want32(0, 24);
    lea(RAX, STATS); ldx(0); want(1, 25);
    lea(RAX, STATS); ldx32(28); want(1, 26);                           /* the suspended flag */
    movi(RCX, 0x1234); lea(RDX, PLANE); call_slot(imps[D3_PRESENT].slot); want32(0xFFFFFFFE, 27);   /* no device */
    /* refusals: E_NOTIMPL for a refused export, E_NOINTERFACE for the debug interface, which is written null */
    movi(RCX, 0); movi(RDX, 0); movi(R8, 0); call_slot(imps[D3_SHADOW].slot); want32(E_NOT, 28);
    lea(RCX, G_DEV); lea(RDX, DBG); call_slot(imps[D3_DBGIF].slot); want32(E_NOIF, 29);
    lea(RAX, DBG); ldx(0); want(0, 30);
    finish();
    return save(dir, "d3d12.exe");
}

/* xgxs.exe: xg_xs.dll's 2D layouts (the standard modes 1, 5 and 9), the buffer layout, and a refused mip chain */
static int xgxs(const char *dir)
{
    struct imp imps[] = {
        { "xg_xs.dll", "XGGetTexture2DLayout", 0, 0 },
        { "xg_xs.dll", "XGGetBufferLayout", 0, 0 },
        { "xgameruntime.dll", "XMemAlloc", 0, 0 },
    };
    enum { G_T2D, G_BUF, G_ALLOC };
    const uint32_t D1 = 0x3100, D2 = 0x3140, D3 = 0x3180, D4 = 0x31C0, DB = 0x3240;
    const uint32_t L1 = 0x3200, L2 = 0x3208, L3 = 0x3210, L4 = 0x3218, LB = 0x3220;
    const uint32_t LAYOUT = 6976;                       /* XG_RESOURCE_LAYOUT */
    headers();
    imports(imps, 3);
    relocs();
    /* XG_TEXTURE2D_DESC: Width @0, Height @4, MipLevels @8, ArraySize @12, Format @16, SampleDesc.Count @20, SwizzleMode @44 */
    w32(D1, 100); w32(D1 + 4, 50); w32(D1 + 8, 1); w32(D1 + 12, 1); w32(D1 + 16, 61); w32(D1 + 20, 1); w32(D1 + 44, 1);
    w32(D2, 33); w32(D2 + 4, 17); w32(D2 + 8, 1); w32(D2 + 12, 1); w32(D2 + 16, 28); w32(D2 + 20, 1); w32(D2 + 44, 5);
    w32(D3, 100); w32(D3 + 4, 100); w32(D3 + 8, 1); w32(D3 + 12, 1); w32(D3 + 16, 71); w32(D3 + 20, 1); w32(D3 + 44, 9);
    w32(D4, 100); w32(D4 + 4, 50); w32(D4 + 8, 2); w32(D4 + 12, 1); w32(D4 + 16, 61); w32(D4 + 20, 1); w32(D4 + 44, 1);
    /* XG_BUFFER_DESC: Width @0 */
    w64(DB, 1000);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* each layout record is 6976 bytes, from the title's heap (XMemAlloc) */
    movi(RCX, LAYOUT); movi(RDX, 0); call_slot(imps[G_ALLOC].slot); put("\x48\x85\xC0", 3); unless(JNZ, 1); st(L1, RAX);
    movi(RCX, LAYOUT); movi(RDX, 0); call_slot(imps[G_ALLOC].slot); put("\x48\x85\xC0", 3); unless(JNZ, 2); st(L2, RAX);
    movi(RCX, LAYOUT); movi(RDX, 0); call_slot(imps[G_ALLOC].slot); put("\x48\x85\xC0", 3); unless(JNZ, 3); st(L3, RAX);
    movi(RCX, LAYOUT); movi(RDX, 0); call_slot(imps[G_ALLOC].slot); put("\x48\x85\xC0", 3); unless(JNZ, 4); st(L4, RAX);
    movi(RCX, LAYOUT); movi(RDX, 0); call_slot(imps[G_ALLOC].slot); put("\x48\x85\xC0", 3); unless(JNZ, 5); st(LB, RAX);
    /* 100 by 50 R8_UNORM, mode 1 (256 bytes): size 7168, pitch 112 (the padded width), padded height 64 */
    lea(RCX, D1); ld(RDX, L1); call_slot(imps[G_T2D].slot); want32(0, 6);
    ld(RAX, L1); ldx(0); want(7168, 7);
    ld(RAX, L1); ldx32(0x6C); want(112, 8);                            /* mip 0's pitch, its padded width times 1 */
    ld(RAX, L1); ldx32(0x78); want(64, 9);                             /* mip 0's padded height */
    /* 33 by 17 R8G8B8A8_UNORM, mode 5 (4 KB): size 8192, pitch 256, padded height 32 */
    lea(RCX, D2); ld(RDX, L2); call_slot(imps[G_T2D].slot); want32(0, 10);
    ld(RAX, L2); ldx(0); want(8192, 11);
    ld(RAX, L2); ldx32(0x6C); want(256, 12);
    ld(RAX, L2); ldx32(0x78); want(32, 13);
    /* 100 by 100 BC1_UNORM, mode 9 (64 KB): size 65536, pitch 1024 */
    lea(RCX, D3); ld(RDX, L3); call_slot(imps[G_T2D].slot); want32(0, 14);
    ld(RAX, L3); ldx(0); want(65536, 15);
    ld(RAX, L3); ldx32(0x6C); want(1024, 16);
    /* two mips: E_NOTIMPL (the mip tail is not described), the layout not written */
    lea(RCX, D4); ld(RDX, L4); call_slot(imps[G_T2D].slot); want32(0x80004001, 17);
    /* a linear buffer of 1000 bytes: size 1000, alignment 64 KiB */
    lea(RCX, DB); ld(RDX, LB); call_slot(imps[G_BUF].slot); want32(0, 18);
    ld(RAX, LB); ldx(0); want(1000, 19);
    ld(RAX, LB); ldx(8); want(65536, 20);
    finish();
    return save(dir, "xgxs.exe");
}

/* xnet.exe: ws2_32.dll's connect to loopback and to another address (both -1), a lookup that fails, and winhttp.dll with no session */
static int xnet(const char *dir)
{
    struct imp imps[] = {
        { "ws2_32.dll", "connect", 0, 0 },
        { "ws2_32.dll", "getaddrinfo", 0, 0 },
        { "ws2_32.dll", "gethostbyname", 0, 0 },
        { "winhttp.dll", "WinHttpOpen", 0, 0 },
        { "winhttp.dll", "WinHttpConnect", 0, 0 },
    };
    enum { NX_CONNECT, NX_GAI, NX_GHBN, NX_OPEN, NX_WCONN };
    const uint32_t SA = 0x3100, SA2 = 0x3120, NAME = 0x3140, RES = 0x3200;
    const uint32_t WSA_HOST_NOT_FOUND = 11001;
    headers();
    imports(imps, 5);
    relocs();
    /* sockaddr_in: family @0 (AF_INET 2), port @2 (network order), address @4 */
    w16(SA, 2); w16(SA + 2, 0x5000); img[SA + 4] = 127; img[SA + 5] = 0; img[SA + 6] = 0; img[SA + 7] = 1;
    w16(SA2, 2); w16(SA2 + 2, 0x5000); img[SA2 + 4] = 10; img[SA2 + 5] = 0; img[SA2 + 6] = 0; img[SA2 + 7] = 5;
    sstr(NAME, "example.invalid");
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* connect to 127.0.0.1 (nothing listens) and to 10.0.0.5 (off the machine): both -1 */
    movi(RCX, 0x10); lea(RDX, SA); movi(R8, 16); call_slot(imps[NX_CONNECT].slot); want32(0xFFFFFFFF, 1);
    movi(RCX, 0x10); lea(RDX, SA2); movi(R8, 16); call_slot(imps[NX_CONNECT].slot); want32(0xFFFFFFFF, 2);
    /* a name is never resolved: WSAHOST_NOT_FOUND, and gethostbyname's NULL */
    lea(RCX, NAME); movi(RDX, 0); movi(R8, 0); lea(R9, RES); call_slot(imps[NX_GAI].slot); want32(WSA_HOST_NOT_FOUND, 3);
    lea(RCX, NAME); call_slot(imps[NX_GHBN].slot); want(0, 4);
    /* WinHTTP: no session (WinHttpOpen is NULL), so no connection (WinHttpConnect is NULL) */
    sub48(); movi(RCX, 0); movi(RDX, 0); movi(R8, 0); movi(R9, 0); arg5(0); call_slot(imps[NX_OPEN].slot); add48();
    want(0, 5);
    movi(RCX, 0); lea(RDX, NAME); movi(R8, 80); movi(R9, 0); call_slot(imps[NX_WCONN].slot); want(0, 6);
    finish();
    return save(dir, "xnet.exe");
}

/* xreg.exe: advapi32.dll's OEM key (its case folded, a value's DWORD, the errors) and rpcrt4.dll's UUIDs (random, the text round trip) */
static int xreg(const char *dir)
{
    struct imp imps[] = {
        { "advapi32.dll", "RegOpenKeyW", 0, 0 },
        { "advapi32.dll", "RegQueryValueExW", 0, 0 },
        { "advapi32.dll", "RegCloseKey", 0, 0 },
        { "rpcrt4.dll", "UuidCreate", 0, 0 },
        { "rpcrt4.dll", "UuidFromStringA", 0, 0 },
        { "rpcrt4.dll", "UuidToStringA", 0, 0 },
        { "rpcrt4.dll", "RpcStringFreeA", 0, 0 },
    };
    enum { RG_OPEN, RG_QUERY, RG_CLOSE, RG_CREATE, RG_FROM, RG_TO, RG_FREE };
    const uint32_t KEYPATH = 0x3100, SOFTKEY = 0x3200, VNAME = 0x3240, VOTHER = 0x3280;
    const uint32_t OUTKEY = 0x3300, TMPK = 0x3308, KIND = 0x3310, DATA = 0x3318, SIZE = 0x3320, DATA2 = 0x3330,
                   SIZE2 = 0x3340;
    const uint32_t U1 = 0x3400, U2 = 0x3420, U3 = 0x3440, TXT = 0x3460, BAD = 0x3500, STRP = 0x3600;
    const char *uuid_text = "12345678-1234-4234-8234-123456789abc";
    headers();
    imports(imps, 7);
    relocs();
    wstr(KEYPATH, "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\OEM");
    wstr(SOFTKEY, "Software");
    wstr(VNAME, "ConsoleMode");
    wstr(VOTHER, "Other");
    w32(SIZE, 4);                       /* the room of DATA */
    w32(SIZE2, 2);                      /* a room of two bytes: ERROR_MORE_DATA */
    sstr(TXT, uuid_text);
    sstr(BAD, "not-a-uuid");
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* RegOpenKeyW: the local machine root (sign-extended) and the OEM key (case folded) open; another key is ERROR_FILE_NOT_FOUND */
    movi(RCX, 0xFFFFFFFF80000002ull); lea(RDX, KEYPATH); lea(R8, OUTKEY); call_slot(imps[RG_OPEN].slot); want32(0, 1);
    ld(RAX, OUTKEY); put("\x48\x85\xC0", 3); unless(JNZ, 2);
    movi(RCX, 0xFFFFFFFF80000002ull); lea(RDX, SOFTKEY); lea(R8, TMPK); call_slot(imps[RG_OPEN].slot); want32(2, 3);
    /* ConsoleMode: a DWORD 0x64 of 4 bytes (REG_DWORD, size 4); a value of another name is ERROR_FILE_NOT_FOUND */
    reg_query(imps[RG_QUERY].slot, OUTKEY, VNAME, KIND, DATA, SIZE); want32(0, 4);
    lea(RAX, DATA); ldx32(0); want(0x64, 5);
    lea(RAX, KIND); ldx32(0); want(4, 6);
    lea(RAX, SIZE); ldx32(0); want(4, 7);
    /* a room of two bytes: ERROR_MORE_DATA (234), the size set to 4 */
    reg_query(imps[RG_QUERY].slot, OUTKEY, VNAME, 0, DATA2, SIZE2); want32(234, 8);
    lea(RAX, SIZE2); ldx32(0); want(4, 9);
    reg_query(imps[RG_QUERY].slot, OUTKEY, VOTHER, 0, DATA, SIZE); want32(2, 10);
    /* RegCloseKey: the OEM key closes; a handle that is no key is ERROR_INVALID_HANDLE */
    ld(RCX, OUTKEY); call_slot(imps[RG_CLOSE].slot); want32(0, 11);
    movi(RCX, 0x1234); call_slot(imps[RG_CLOSE].slot); want32(6, 12);
    /* UuidCreate twice: two version 4 identifiers that differ */
    lea(RCX, U1); call_slot(imps[RG_CREATE].slot); want32(0, 13);
    lea(RCX, U2); call_slot(imps[RG_CREATE].slot); want32(0, 14);
    ld(RAX, U1); cmpm(U2); unless(JNZ, 15);
    /* UuidFromStringA reads the text; UuidToStringA gives it back in lower case; a bad text is RPC_S_INVALID_STRING_UUID */
    lea(RCX, TXT); lea(RDX, U3); call_slot(imps[RG_FROM].slot); want32(0, 16);
    lea(RCX, BAD); lea(RDX, U3); call_slot(imps[RG_FROM].slot); want32(1705, 17);
    lea(RCX, U3); lea(RDX, STRP); call_slot(imps[RG_TO].slot); want32(0, 18);
    ld(RAX, STRP); ldx(0);  movi(RCX, packat(uuid_text, 0, 8));  cmpr(RCX); unless(JZ, 19);
    ld(RAX, STRP); ldx(8);  movi(RCX, packat(uuid_text, 8, 8));  cmpr(RCX); unless(JZ, 20);
    ld(RAX, STRP); ldx(16); movi(RCX, packat(uuid_text, 16, 8)); cmpr(RCX); unless(JZ, 21);
    ld(RAX, STRP); ldx(24); movi(RCX, packat(uuid_text, 24, 8)); cmpr(RCX); unless(JZ, 22);
    ld(RAX, STRP); ldx32(32); want32((uint32_t)packat(uuid_text, 32, 4), 23);
    /* RpcStringFree: the string is freed and its pointer is NULL */
    lea(RCX, STRP); call_slot(imps[RG_FREE].slot); want32(0, 24);
    ld(RAX, STRP); want(0, 25);
    finish();
    return save(dir, "xreg.exe");
}

/* xdstor.exe: dstorage.dll's zlib request (a memory source, option bit 0) through a queue: "hello" decoded, a truncated
 * stream and a bad Adler-32 (E_FAIL, the destination untouched), a destination too small (BUFFER_TOO_SMALL); the status
 * array's HRESULT of each, and the queue's error record (three failures, the first one E_FAIL) */
static int xdstor(const char *dir)
{
    struct imp imps[] = {
        { "dstorage.dll", "DStorageGetFactory", 0, 0 },
        { "dstorage.dll", "DStorageCreateQueue", 0, 0 },
        { "dstorage.dll", "DStorageCreateStatusArray", 0, 0 },
        { "dstorage.dll", "DStorageEnqueueRequest", 0, 0 },
        { "dstorage.dll", "DStorageEnqueueStatus", 0, 0 },
        { "dstorage.dll", "DStorageSubmit", 0, 0 },
        { "dstorage.dll", "DStorageIsStatusComplete", 0, 0 },
        { "dstorage.dll", "DStorageGetStatusHResult", 0, 0 },
        { "dstorage.dll", "DStorageRetrieveErrorRecord", 0, 0 },
    };
    enum { DS_FAC, DS_QUEUE, DS_SA, DS_ENQ_REQ, DS_ENQ_ST, DS_SUBMIT, DS_ISCOMP, DS_HR, DS_RECORD };
    /* zlib.compress(b"hello") (RFC 1950: 78 9c, the deflate block, Adler-32 062c0215) */
    static const uint8_t zl[13] = { 0x78, 0x9c, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x06, 0x2c, 0x02, 0x15 };
    const uint32_t ZL = 0x3100, ZLBAD = 0x3120, DST = 0x3140, DSTF = 0x3160, DSTS = 0x3180, EMPTY = 0x31A0,
                   QDESC = 0x31C0, REQ = 0x3200, FAC = 0x3400, QUEUE = 0x3408, SA = 0x3410, RECORD = 0x3420;
    const uint32_t E_FAIL = 0x80004005, TOO_SMALL = 0x8007007A, UNTOUCHED = 0x55555555;
    headers();
    imports(imps, 9);
    relocs();
    memcpy(img + ZL, zl, sizeof zl);
    memcpy(img + ZLBAD, zl, sizeof zl);
    img[ZLBAD + 12] = 0x14;                             /* the last byte of the Adler-32 */
    memset(img + DSTF, 0x55, 5);
    memset(img + DSTS, 0x55, 4);
    /* DSTORAGE_QUEUE_DESC: SourceType @0, Capacity u16 @8, Priority @10, Name @16 (a pointer: set by code) */
    w64(QDESC, 0); w16(QDESC + 8, 0x80); img[QDESC + 10] = 0;
    /* DSTORAGE_REQUEST: Options @0, Destination @8, DestinationSize @24, Source @32, SourceSize @48, Name @64 */
    /* request k at REQ + 0x50 k: options 400001h (zlib, memory source) */
    for (int k = 0; k < 4; k++) w64(REQ + 0x50 * k, 0x400001ull);
    w32(REQ + 24, 5); w32(REQ + 48, 13);                /* 0: hello */
    w32(REQ + 0x50 + 24, 5); w32(REQ + 0x50 + 48, 9);   /* 1: truncated */
    w32(REQ + 0xA0 + 24, 5); w32(REQ + 0xA0 + 48, 13);  /* 2: bad Adler-32 */
    w32(REQ + 0xF0 + 24, 4); w32(REQ + 0xF0 + 48, 13);  /* 3: four bytes of room */
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* the factory, a queue of capacity 128 (its name the empty string), a status array of eight entries */
    lea(RCX, FAC); call_slot(imps[DS_FAC].slot); want32(0, 1);
    cstore(QDESC + 16, EMPTY);
    ld(RCX, FAC); lea(RDX, QDESC); lea(R8, QUEUE); call_slot(imps[DS_QUEUE].slot); want32(0, 2);
    ld(RCX, FAC); movi(RDX, 8); movi(R8, 0); lea(R9, SA); call_slot(imps[DS_SA].slot); want32(0, 3);
    /* the four requests, each followed by its status entry and a submit */
    cstore(REQ + 8, DST); cstore(REQ + 32, ZL); cstore(REQ + 64, EMPTY);
    cstore(REQ + 0x50 + 8, DSTF); cstore(REQ + 0x50 + 32, ZL); cstore(REQ + 0x50 + 64, EMPTY);
    cstore(REQ + 0xA0 + 8, DSTF); cstore(REQ + 0xA0 + 32, ZLBAD); cstore(REQ + 0xA0 + 64, EMPTY);
    cstore(REQ + 0xF0 + 8, DSTS); cstore(REQ + 0xF0 + 32, ZL); cstore(REQ + 0xF0 + 64, EMPTY);
    for (int k = 0; k < 4; k++) {
        uint32_t req = REQ + 0x50 * k;
        uint32_t base = 10 * (k + 1);
        ld(RCX, QUEUE); lea(RDX, req); call_slot(imps[DS_ENQ_REQ].slot); want32(0, base + 0);
        ld(RCX, QUEUE); ld(RDX, SA); movi(R8, k); call_slot(imps[DS_ENQ_ST].slot); want32(0, base + 1);
        ld(RCX, QUEUE); call_slot(imps[DS_SUBMIT].slot); want32(0, base + 2);
        ld(RCX, SA); movi(RDX, k); call_slot(imps[DS_ISCOMP].slot); want32(1, base + 3);
        ld(RCX, SA); movi(RDX, k); call_slot(imps[DS_HR].slot);
        want32(k == 0 ? 0 : (k == 3 ? TOO_SMALL : E_FAIL), base + 4);
    }
    /* hello in the destination; the failed requests left theirs as they were */
    lea(RAX, DST); ldx32(0); want32(0x6C6C6568, 50);                   /* "hell" */
    lea(RAX, DST); ldx32(4); bool_eax(); want(0x6F, 51);               /* "o" */
    lea(RAX, DSTF); ldx32(0); want32(UNTOUCHED, 52);
    lea(RAX, DSTS); ldx32(0); want32(UNTOUCHED, 53);
    /* the queue's error record: the three failures since the start, the first one E_FAIL */
    ld(RCX, QUEUE); lea(RDX, RECORD); call_slot(imps[DS_RECORD].slot); want32(0, 54);
    lea(RAX, RECORD); ldx32(0); want(3, 55);
    lea(RAX, RECORD); ldx32(4); want32(E_FAIL, 56);
    finish();
    return save(dir, "xdstor.exe");
}

/* opus.exe: xapu.dll's XApuDecodeOpusPacket, the argument checks and a packet of no bytes (INVALID_PACKET), which
 * never reach the decoder. A decode is in opus_decode.exe */
static int opus(const char *dir)
{
    struct imp imps[] = {
        { "xapu.dll", "XApuDecodeOpusPacket", 0, 0 },
    };
    const uint32_t PKT = 0x3100, PCM = 0x3200;
    headers();
    imports(imps, 1);
    relocs();
    img[PKT] = 0x80;                                    /* TOC: config 16 (CELT, NB, 2.5 ms), mono, code 0 */
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* a null packet with a size: E_INVALIDARG */
    sub48(); movi(RCX, 0); movi(RDX, 1); lea(R8, PCM); movi(R9, 120); arg5(0);
    call_slot(imps[0].slot); add48(); want32(0x80070057, 1);
    /* a packet of no bytes: INVALID_PACKET */
    sub48(); lea(RCX, PKT); movi(RDX, 0); lea(R8, PCM); movi(R9, 120); arg5(0);
    call_slot(imps[0].slot); add48(); want32(0x8A100001, 2);
    finish();
    return save(dir, "opus.exe");
}

/* opus_decode.exe: one CELT 2.5 ms packet of its TOC byte (RFC 6716 3.1: config 16, mono, code 0, a zero-byte frame,
 * which the decoder conceals): S_OK, the info record of one frame of 120 samples; a room for 60 samples is BUFFER_TOO_SMALL */
static int opus_decode(const char *dir)
{
    struct imp imps[] = {
        { "xapu.dll", "XApuDecodeOpusPacket", 0, 0 },
    };
    const uint32_t PKT = 0x3100, PCM = 0x3200, INFO = 0x3400;
    headers();
    imports(imps, 1);
    relocs();
    img[PKT] = 0x80;                                    /* TOC: config 16 (CELT, NB, 2.5 ms), mono, code 0 */
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* the packet: S_OK (status 0); the info record of one frame of 120 samples */
    sub48(); lea(RCX, PKT); movi(RDX, 1); lea(R8, PCM); movi(R9, 120); stack_lea(32, INFO);
    call_slot(imps[0].slot); add48(); want32(0, 1);
    lea(RAX, INFO); ldx32(0); want(16, 2);                              /* Config */
    lea(RAX, INFO); ldx32(4); want(1, 3);                               /* Frames */
    lea(RAX, INFO); ldx32(8); want(120, 4);                             /* SamplesPerFrame */
    lea(RAX, INFO); ldx32(12); want(120, 5);                            /* Samples (per channel) */
    lea(RAX, INFO); ldx32(16); want(1, 6);                              /* Channels */
    lea(RAX, INFO); ldx32(24); want(0, 7);                              /* Stereo */
    lea(RAX, INFO); ldx32(28); want(0, 8);                              /* Vbr */
    lea(RAX, INFO); ldx32(32); want(1, 9);                              /* DecodedFrames */
    lea(RAX, INFO); ldx32(40); want(0, 10);                             /* Status */
    lea(RAX, INFO); ldx32(44); want(120, 11);                           /* FrameSamples[0] */
    lea(RAX, INFO); ldx32(236); want(0, 12);                            /* FrameSizes[0]: a zero-byte frame */
    /* a room for 60 samples under a packet of 120: BUFFER_TOO_SMALL, before the decoder runs */
    sub48(); lea(RCX, PKT); movi(RDX, 1); lea(R8, PCM); movi(R9, 60); arg5(0);
    call_slot(imps[0].slot); add48(); want32(0x8007007A, 13);
    finish();
    return save(dir, "opus_decode.exe");
}

/* ---- xfile.exe: the title's files (src/os/xbox/hle/xfile.lisp, xcrt.lisp) ----------------------------
 * The files are made in the folder DIR, which the title sees as G:: hello.txt (16 bytes, "0123456789ABCDEF")
 * and Sub\Data.BIN (300 bytes, byte i is 7i+3). chk(JCC) skips the failure block when JCC holds, so each
 * check names the flag that holds when it passes. A failed check returns its own number (not 42); every
 * check passed returns 42. The frame is 88 bytes: the fifth to seventh arguments are at rsp+20H.. */
static int ck_next = 1;
static void ret_code(uint32_t code) { b1(0xB8); d32(code); put("\x48\x83\xC4\x58\xC3", 5); }
static void chk(uint8_t jcc)
{
    if (ck_next == 42) ck_next++;
    b1(jcc); b1(10); ret_code((uint32_t)ck_next);
    ck_next++;
}
static void st_imm(uint8_t disp, uint32_t v) { put("\x48\xC7\x44\x24", 4); b1(disp); d32(v); }
static void ld32(uint32_t rva) { b1(0x8B); b1(0x05); d32(rva - (pc + 4)); }
static void st32(uint32_t rva) { b1(0x89); b1(0x05); d32(rva - (pc + 4)); }   /* mov [rip+rva], eax */
static void cmp_eax(uint32_t v) { b1(0x3D); d32(v); }
static void cmp_rax_m1(void) { put("\x48\x83\xF8\xFF", 4); }                  /* cmp rax, -1 */
static void test_rax(void) { put("\x48\x85\xC0", 3); }
static void test_eax(void) { put("\x85\xC0", 2); }
static void gs_err(void) { put("\x65\x8B\x04\x25\x68\x00\x00\x00", 8); }     /* mov eax, gs:[68h] (LastErrorValue) */
static void cmp_rax_mem(uint32_t rva) { b1(0x48); b1(0x3B); b1(0x05); d32(rva - (pc + 4)); }
static void st_rax(uint32_t rva) { b1(0x48); b1(0x89); b1(0x05); d32(rva - (pc + 4)); }
static void eq_rax(uint64_t v) { movi(RCX, v); put("\x48\x39\xC8", 3); chk(JZ); }   /* cmp rax, rcx: fail unless equal */

static int xfile(const char *dir)
{
    char path[4096];
    FILE *f;
    struct imp imps[] = {
        { "kernel32.dll", "CreateFileW", 0, 0 }, { "kernel32.dll", "GetFileSizeEx", 0, 0 },
        { "kernel32.dll", "ReadFile", 0, 0 }, { "kernel32.dll", "SetFilePointerEx", 0, 0 },
        { "kernel32.dll", "GetFileAttributesW", 0, 0 }, { "kernel32.dll", "DeleteFileW", 0, 0 },
        { "kernel32.dll", "FindFirstFileW", 0, 0 }, { "kernel32.dll", "FindNextFileW", 0, 0 },
        { "kernel32.dll", "FindClose", 0, 0 },
        { "ucrtbase.dll", "fopen", 0, 0 }, { "ucrtbase.dll", "fread", 0, 0 }, { "ucrtbase.dll", "fclose", 0, 0 },
        { "ucrtbase.dll", "_wfopen_s", 0, 0 }, { "ucrtbase.dll", "_open", 0, 0 }, { "ucrtbase.dll", "_read", 0, 0 },
        { "ucrtbase.dll", "_close", 0, 0 }, { "ucrtbase.dll", "_wstat64", 0, 0 }, { "ucrtbase.dll", "remove", 0, 0 },
    };
    enum { F_CREATE, F_GSIZE, F_READ, F_SEEK, F_GATTR, F_DEL, F_FFIRST, F_FNEXT, F_FCLOSE, F_FOPEN, F_FREAD,
           F_FCLOSEC, F_WFOPENS, F_OPEN, F_RD, F_CLOSEC, F_WSTAT, F_REMOVE };
    const uint32_t S_HELLO = 0x3100, S_SUB = 0x3140, S_DATA = 0x3180, S_CI = 0x31C0, S_NEW = 0x3200,
                   S_D = 0x3240, S_NOPE = 0x3280, S_WRB = 0x32C0, S_STARW = 0x3300;
    const uint32_t S_AHELLO = 0x3380, S_ARB = 0x33C0;
    const uint32_t BUF = 0x3600, OUTF = 0x3500, H1 = 0x3508, HF = 0x3510, FD = 0x3518, SIZE = 0x3520,
                   NREAD = 0x3528, STAT = 0x3540, FIND = 0x3800;

    snprintf(path, sizeof path, "%s/hello.txt", dir);
    if (!(f = fopen(path, "wb")) || fwrite("0123456789ABCDEF", 1, 16, f) != 16 || fclose(f) != 0) return 1;
    snprintf(path, sizeof path, "%s/Sub", dir);
    mkxsx_mkdir(path);
    snprintf(path, sizeof path, "%s/Sub/Data.BIN", dir);
    {
        uint8_t data[300];
        for (int i = 0; i < 300; i++) data[i] = (uint8_t)(7 * i + 3);
        if (!(f = fopen(path, "wb")) || fwrite(data, 1, 300, f) != 300 || fclose(f) != 0) return 1;
    }
    headers();
    imports(imps, 18);
    relocs();
    wstr(S_HELLO, "G:\\hello.txt"); wstr(S_SUB, "G:\\Sub"); wstr(S_DATA, "G:\\Sub\\Data.BIN");
    wstr(S_CI, "G:\\Sub\\data.bin"); wstr(S_NEW, "G:\\new.txt"); wstr(S_D, "D:\\hello.txt");
    wstr(S_NOPE, "G:\\nope.txt"); wstr(S_WRB, "rb"); wstr(S_STARW, "G:\\Sub\\*");
    snprintf((char *)img + S_AHELLO, 32, "G:\\hello.txt");
    snprintf((char *)img + S_ARB, 8, "rb");
    pc = 0x1000;
    put("\x48\x83\xEC\x58", 4);                                    /* sub rsp, 88 */
    /* 1: CreateFileW(G:\hello.txt, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, NORMAL, NULL) is a handle */
    lea(RCX, S_HELLO); movi(RDX, 0x80000000); movi(R8, 1); movi(R9, 0);
    st_imm(0x20, 3); st_imm(0x28, 0x80); st_imm(0x30, 0);
    call_slot(imps[F_CREATE].slot); cmp_rax_m1(); chk(JNZ);
    st_rax(H1);
    /* 2: GetFileSizeEx(h1, &size) is TRUE and 16 */
    ld(RCX, H1); lea(RDX, SIZE); call_slot(imps[F_GSIZE].slot); test_eax(); chk(JNZ);
    ld(RAX, SIZE); eq_rax(16);
    /* 3: ReadFile(h1, buf, 8, &n, NULL): 8 bytes, "01234567" */
    ld(RCX, H1); lea(RDX, BUF); movi(R8, 8); lea(R9, NREAD); st_imm(0x20, 0);
    call_slot(imps[F_READ].slot); test_eax(); chk(JNZ);
    ld32(NREAD); cmp_eax(8); chk(JZ);
    movi(RAX, 0x3736353433323130ull); cmp_rax_mem(BUF); chk(JZ);
    /* 4: the rest, 100 asked: 8 bytes, "89ABCDEF" */
    ld(RCX, H1); lea(RDX, BUF); movi(R8, 100); lea(R9, NREAD); st_imm(0x20, 0);
    call_slot(imps[F_READ].slot); test_eax(); chk(JNZ);
    ld32(NREAD); cmp_eax(8); chk(JZ);
    movi(RAX, 0x4645444342413938ull); cmp_rax_mem(BUF); chk(JZ);
    /* 5: at the end the read succeeds with 0 bytes */
    ld(RCX, H1); lea(RDX, BUF); movi(R8, 100); lea(R9, NREAD); st_imm(0x20, 0);
    call_slot(imps[F_READ].slot); test_eax(); chk(JNZ);
    ld32(NREAD); cmp_eax(0); chk(JZ);
    /* 6: SetFilePointerEx(h1, -4, NULL, FILE_END), then 4 bytes "CDEF" */
    ld(RCX, H1); movi(RDX, 0xFFFFFFFFFFFFFFFCull); movi(R8, 0); movi(R9, 2);
    call_slot(imps[F_SEEK].slot); test_eax(); chk(JNZ);
    ld(RCX, H1); lea(RDX, BUF); movi(R8, 4); lea(R9, NREAD); st_imm(0x20, 0);
    call_slot(imps[F_READ].slot); test_eax(); chk(JNZ);
    ld32(BUF); cmp_eax(0x46454443); chk(JZ);
    /* 7: a seek before the start is FALSE with ERROR_NEGATIVE_SEEK (131) */
    ld(RCX, H1); movi(RDX, 0xFFFFFFFFFFFFFFFFull); movi(R8, 0); movi(R9, 0);
    call_slot(imps[F_SEEK].slot); test_eax(); chk(JZ);
    gs_err(); cmp_eax(131); chk(JZ);
    /* 8: GetFileAttributesW: a folder is 11H, the file by another case is 1, a missing name is -1 with 2 */
    lea(RCX, S_SUB); call_slot(imps[F_GATTR].slot); cmp_eax(0x11); chk(JZ);
    lea(RCX, S_CI); call_slot(imps[F_GATTR].slot); cmp_eax(1); chk(JZ);
    lea(RCX, S_NOPE); call_slot(imps[F_GATTR].slot); cmp_eax(0xFFFFFFFF); chk(JZ);
    gs_err(); cmp_eax(2); chk(JZ);
    /* 9: CreateFileW(G:\new.txt, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS) is INVALID_HANDLE_VALUE, error 5 */
    lea(RCX, S_NEW); movi(RDX, 0x40000000); movi(R8, 0); movi(R9, 0);
    st_imm(0x20, 2); st_imm(0x28, 0); st_imm(0x30, 0);
    call_slot(imps[F_CREATE].slot); cmp_rax_m1(); chk(JZ);
    gs_err(); cmp_eax(5); chk(JZ);
    /* 10: DeleteFileW(G:\hello.txt) is FALSE with error 5 (read only) */
    lea(RCX, S_HELLO); call_slot(imps[F_DEL].slot); test_eax(); chk(JZ);
    gs_err(); cmp_eax(5); chk(JZ);
    /* 11: another drive is INVALID_HANDLE_VALUE with ERROR_PATH_NOT_FOUND (3) */
    lea(RCX, S_D); movi(RDX, 0x80000000); movi(R8, 0); movi(R9, 0);
    st_imm(0x20, 3); st_imm(0x28, 0x80); st_imm(0x30, 0);
    call_slot(imps[F_CREATE].slot); cmp_rax_m1(); chk(JZ);
    gs_err(); cmp_eax(3); chk(JZ);
    /* 12: FindFirstFileW(G:\Sub\*): ".", then "..", then "Data.BIN" of 300 bytes; then no more (18); FindClose */
    lea(RCX, S_STARW); lea(RDX, FIND); call_slot(imps[F_FFIRST].slot); cmp_rax_m1(); chk(JNZ);
    st_rax(HF);
    ld32(FIND + 44); cmp_eax(0x2E); chk(JZ);
    ld(RCX, HF); lea(RDX, FIND); call_slot(imps[F_FNEXT].slot); test_eax(); chk(JNZ);
    ld32(FIND + 44); cmp_eax(0x002E002E); chk(JZ);
    ld(RCX, HF); lea(RDX, FIND); call_slot(imps[F_FNEXT].slot); test_eax(); chk(JNZ);
    ld32(FIND + 44); cmp_eax(0x00610044); chk(JZ);
    ld32(FIND + 32); cmp_eax(300); chk(JZ);
    ld(RCX, HF); lea(RDX, FIND); call_slot(imps[F_FNEXT].slot); test_eax(); chk(JZ);
    gs_err(); cmp_eax(18); chk(JZ);
    ld(RCX, HF); call_slot(imps[F_FCLOSE].slot); test_eax(); chk(JNZ);
    /* 13: the CRT: fopen(G:\hello.txt, "rb"), fread 4 "0123", fclose */
    lea(RCX, S_AHELLO); lea(RDX, S_ARB); call_slot(imps[F_FOPEN].slot); test_rax(); chk(JNZ);
    st_rax(OUTF);
    lea(RCX, BUF); movi(RDX, 1); movi(R8, 4); ld(R9, OUTF); call_slot(imps[F_FREAD].slot);
    eq_rax(4);
    ld32(BUF); cmp_eax(0x33323130); chk(JZ);
    ld(RCX, OUTF); call_slot(imps[F_FCLOSEC].slot); test_eax(); chk(JZ);
    /* 14: _wfopen_s(&f, G:\Sub\Data.BIN, L"rb") is 0; fread 300; fclose */
    lea(RCX, OUTF); lea(RDX, S_DATA); lea(R8, S_WRB); call_slot(imps[F_WFOPENS].slot); test_eax(); chk(JZ);
    ld(RAX, OUTF); test_rax(); chk(JNZ);
    lea(RCX, BUF); movi(RDX, 1); movi(R8, 300); ld(R9, OUTF); call_slot(imps[F_FREAD].slot);
    eq_rax(300);
    ld(RCX, OUTF); call_slot(imps[F_FCLOSEC].slot); test_eax(); chk(JZ);
    /* 15: _open(G:\hello.txt, O_RDONLY) is a descriptor; _read 16 bytes; _close is 0 */
    lea(RCX, S_AHELLO); movi(RDX, 0); call_slot(imps[F_OPEN].slot);
    cmp_eax(0xFFFFFFFF); chk(JNZ);
    st32(FD);
    b1(0x8B); b1(0x0D); d32(FD - (pc + 4));                          /* mov ecx, [FD] */
    lea(RDX, BUF); movi(R8, 16); call_slot(imps[F_RD].slot);
    cmp_eax(16); chk(JZ);
    ld32(FD); b1(0x89); b1(0xC1);                                    /* mov ecx, eax */
    call_slot(imps[F_CLOSEC].slot); test_eax(); chk(JZ);
    /* 16: _wstat64(G:\Sub\Data.BIN) is 0: st_size 300 at 24, st_mode S_IFREG|0444 at 6 (ino 0 at 4) */
    lea(RCX, S_DATA); lea(RDX, STAT); call_slot(imps[F_WSTAT].slot); test_eax(); chk(JZ);
    ld(RAX, STAT + 24); eq_rax(300);
    ld32(STAT + 4); cmp_eax(0x81240000); chk(JZ);
    /* 17: remove(G:\hello.txt) is -1 (read only) */
    lea(RCX, S_AHELLO); call_slot(imps[F_REMOVE].slot); cmp_eax(0xFFFFFFFF); chk(JZ);
    ret_code(42);
    return save(dir, "xfile.exe");
}

/* ---- dstor.exe: a DStorage file request (src/os/xbox/hle/xdstor.lisp, xfile.lisp) ---------------------
 * The factory and a queue of capacity 80H (DSTORAGE_QUEUE_DESC: source type 0 at 0, capacity at 8); the file
 * G:\hello.txt opened (its size 16); a request reads 8 bytes at offset 4 into a buffer; submitted, the buffer
 * holds "456789AB"; the file closed (a second close is E_HANDLE); a missing name is E_DSTORAGE_FILE_NOT_FOUND. */
static int dstor(const char *dir)
{
    struct imp imps[] = {
        { "dstorage.dll", "DStorageGetFactory", 0, 0 }, { "dstorage.dll", "DStorageCreateQueue", 0, 0 },
        { "dstorage.dll", "DStorageOpenFile", 0, 0 }, { "dstorage.dll", "DStorageGetFileSize", 0, 0 },
        { "dstorage.dll", "DStorageEnqueueRequest", 0, 0 }, { "dstorage.dll", "DStorageSubmit", 0, 0 },
        { "dstorage.dll", "DStorageCloseFile", 0, 0 },
    };
    enum { D_GETFAC, D_CREATEQ, D_OPENF, D_GSIZE, D_ENQ, D_SUBMIT, D_CLOSEF };
    const uint32_t DESC = 0x3880, REQ = 0x3800, FAC = 0x3900, QUE = 0x3908, FH = 0x3910, SZ = 0x3918,
                   BUF = 0x3400, AHELLO = 0x3380, ANOPE = 0x33C0;
    FILE *f;
    char path[4096];
    snprintf(path, sizeof path, "%s/hello.txt", dir);
    if (!(f = fopen(path, "wb")) || fwrite("0123456789ABCDEF", 1, 16, f) != 16 || fclose(f) != 0) return 1;
    headers();
    imports(imps, 7);
    relocs();
    ck_next = 1;
    memset(img + DESC, 0, 24);
    img[DESC + 8] = 0x80;                                          /* capacity 80H */
    memset(img + REQ, 0, 72);
    img[REQ + 24] = 8;                                             /* destination size 8 */
    img[REQ + 40] = 4;                                             /* source offset 4 */
    img[REQ + 48] = 8;                                             /* source size 8 */
    wstr(AHELLO, "G:\\hello.txt");
    wstr(ANOPE, "G:\\nope");
    pc = 0x1000;
    put("\x48\x83\xEC\x58", 4);                                    /* sub rsp, 88 */
    /* 1: DStorageGetFactory(&factory) is S_OK and the factory is not 0 */
    lea(RCX, FAC); call_slot(imps[D_GETFAC].slot); test_eax(); chk(JZ);
    ld(RAX, FAC); test_rax(); chk(JNZ);
    /* 2: DStorageCreateQueue(factory, &desc, &queue) is S_OK */
    ld(RCX, FAC); lea(RDX, DESC); lea(R8, QUE); call_slot(imps[D_CREATEQ].slot); test_eax(); chk(JZ);
    /* 3: DStorageOpenFile(factory, "G:\hello.txt", &file) is S_OK; its size is 16 */
    ld(RCX, FAC); lea(RDX, AHELLO); lea(R8, FH); call_slot(imps[D_OPENF].slot); test_eax(); chk(JZ);
    ld(RCX, FH); lea(RDX, SZ); call_slot(imps[D_GSIZE].slot); test_eax(); chk(JZ);
    ld(RAX, SZ); eq_rax(16);
    /* 4: a request from the file at offset 4 into BUF (8 bytes), enqueued and submitted */
    lea(RAX, BUF); st_rax(REQ + 8);
    ld(RAX, FH); st_rax(REQ + 32);
    ld(RCX, QUE); lea(RDX, REQ); call_slot(imps[D_ENQ].slot); test_eax(); chk(JZ);
    ld(RCX, QUE); call_slot(imps[D_SUBMIT].slot); test_eax(); chk(JZ);
    movi(RAX, 0x4241393837363534ull); cmp_rax_mem(BUF); chk(JZ);
    /* 5: the file closed is S_OK; closed again, E_HANDLE (80070006h) */
    ld(RCX, FH); call_slot(imps[D_CLOSEF].slot); test_eax(); chk(JZ);
    ld(RCX, FH); call_slot(imps[D_CLOSEF].slot); cmp_eax(0x80070006); chk(JZ);
    /* 6: a missing name is E_DSTORAGE_FILE_NOT_FOUND (80070002h) */
    ld(RCX, FAC); lea(RDX, ANOPE); lea(R8, FH); call_slot(imps[D_OPENF].slot); cmp_eax(0x80070002); chk(JZ);
    ret_code(42);
    return save(dir, "dstor.exe");
}

/* ffx.exe: the FidelityFX upscaler's generic dispatch (src/lib/fxup.lisp) and its context. A context is made
 * with a 4x4 maximum, a flat 2x2 image (100, 100, 100, 255 in each pixel) is upscaled to 4x4 with no jitter and no
 * sharpening, and every output pixel is the same flat pixel, so the frame hash is the FNV-1a of that flat image
 * (computed from the bytes, not from the port). The render size of quality mode 1 at 1920x1080 is 1280x720. The
 * context is destroyed, and a second destroy is E_PARAMETER. */
static int ffx(const char *dir)
{
    struct imp imps[] = {
        { "amd_fidelityfx_upscaler_xbox.dll", "ffxUpscalerCreateContext", 0, 0 },
        { "amd_fidelityfx_upscaler_xbox.dll", "ffxUpscalerDestroyContext", 0, 0 },
        { "amd_fidelityfx_upscaler_xbox.dll", "ffxUpscalerDispatch", 0, 0 },
        { "amd_fidelityfx_upscaler_xbox.dll", "ffxFsr2GetRenderResolutionFromQualityMode", 0, 0 },
        { "amd_fidelityfx_upscaler_xbox.dll", "ffxUpscalerConfigure", 0, 0 },
    };
    enum { F_CREATE, F_DESTROY, F_DISPATCH, F_RENDER, F_CONFIGURE };
    const uint32_t CFG = 0x3340;
    const uint32_t CDESC = 0x3100, CTX = 0x3140, SRC = 0x3150, OUT = 0x3190, DDESC = 0x3200, HASH = 0x3250,
                   OW = 0x3260, OH = 0x3264;
    const uint64_t FLAT_HASH = 0xC6893F658711B9A5ull;
    headers();
    imports(imps, 5);
    relocs();
    /* the create desc: type 10000h, flags, the maxima at 20 (render 4x4) and 28 (upscale 8x8) */
    w64(CDESC, 0x00010000ull);
    w32(CDESC + 20, 4); w32(CDESC + 24, 4); w32(CDESC + 28, 8); w32(CDESC + 32, 8);
    for (int i = 0; i < 4; i++) w32(SRC + 4 * i, 0xFF646464u);   /* bytes 64 64 64 FF: (100, 100, 100, 255) */
    /* the dispatch desc: type 10001h, the render 2x2 and the upscale 4x4; the colour, output and hash pointers are
     * written by the program (lea), so no base relocation is needed */
    w64(DDESC, 0x00010001ull);
    w32(DDESC + 32, 2); w32(DDESC + 36, 2); w32(DDESC + 40, 4); w32(DDESC + 44, 4);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    lea(RCX, CTX); lea(RDX, CDESC); call_slot(imps[F_CREATE].slot); want32(0, 11);
    lea(RAX, SRC); st(DDESC + 16, RAX);
    lea(RAX, OUT); st(DDESC + 24, RAX);
    lea(RAX, HASH); st(DDESC + 64, RAX);
    lea(RCX, CTX); lea(RDX, DDESC); call_slot(imps[F_DISPATCH].slot); want32(0, 12);
    for (uint32_t k = 0; k < 16; k++) { lea(RAX, OUT); ldx32(4 * k); want32(0xFF646464u, 13); }
    ld(RAX, HASH); movi(RCX, FLAT_HASH); cmpr(RCX); unless(JZ, 14);
    movi(RCX, 1920); movi(RDX, 1080); movi(R8, 1); lea(R9, OW);
    lea(RAX, OH); put("\x48\x89\x44\x24\x20", 5);                     /* the fifth argument: &OH at [rsp + 20h] */
    call_slot(imps[F_RENDER].slot); want32(0, 15);
    lea(RAX, OW); ldx32(0); want32(1280, 16);
    lea(RAX, OH); ldx32(0); want32(720, 17);
    /* the configure desc: type 10006h, the sharpness 1.0 (3F800000h) and sharpening on: a dispatch is refused (3) */
    w64(CFG, 0x00010006ull); w32(CFG + 16, 0x3F800000u); w32(CFG + 20, 1);
    lea(RCX, CTX); lea(RDX, CFG); call_slot(imps[F_CONFIGURE].slot); want32(0, 20);
    lea(RCX, CTX); lea(RDX, DDESC); call_slot(imps[F_DISPATCH].slot); want32(3, 21);
    lea(RCX, CTX); call_slot(imps[F_DESTROY].slot); want32(0, 18);
    lea(RCX, CTX); call_slot(imps[F_DESTROY].slot); want32(6, 19);
    finish();
    return save(dir, "ffx.exe");
}

/* dsgd.exe: a GDeflate tile stream (one stored block of 100 bytes, built by the lane schedule of
 * src/lib/gdeflate.lisp's test, tests/lib/gdeflate.lisp) through DStorage's request path: the factory, a queue, one
 * request with the source in memory and the GDeflate option (bit 24), a submit, and the destination's first and last
 * words. The words are the pattern's (byte i = (7i + 3) mod 256). */
static const uint8_t dsgd_stream[] = {
    0x04, 0xFB, 0x01, 0x00, 0x91, 0x01, 0x00, 0x00, 0x04, 0x01, 0x00, 0x00,
    0x21, 0x03, 0x18, 0x18, 0x0A, 0xEA, 0xCA, 0xAA, 0x11, 0xF1, 0xD1, 0xB1,
    0x18, 0xF8, 0xD8, 0xB8, 0x1F, 0xFF, 0xDF, 0x00, 0x26, 0x06, 0xE6, 0x00,
    0x2D, 0x0D, 0xED, 0x00, 0x34, 0x14, 0xF4, 0x00, 0x3B, 0x1B, 0xFB, 0x00,
    0x42, 0x22, 0x02, 0x00, 0x49, 0x29, 0x09, 0x00, 0x50, 0x30, 0x10, 0x00,
    0x57, 0x37, 0x17, 0x00, 0x5E, 0x3E, 0x1E, 0x00, 0x65, 0x45, 0x25, 0x00,
    0x6C, 0x4C, 0x2C, 0x00, 0x73, 0x53, 0x33, 0x00, 0x7A, 0x5A, 0x3A, 0x00,
    0x81, 0x61, 0x41, 0x00, 0x88, 0x68, 0x48, 0x00, 0x8F, 0x6F, 0x4F, 0x00,
    0x96, 0x76, 0x56, 0x00, 0x9D, 0x7D, 0x5D, 0x00, 0xA4, 0x84, 0x64, 0x00,
    0xAB, 0x8B, 0x6B, 0x00, 0xB2, 0x92, 0x72, 0x00, 0xB9, 0x99, 0x79, 0x00,
    0xC0, 0xA0, 0x80, 0x00, 0xC7, 0xA7, 0x87, 0x00, 0xCE, 0xAE, 0x8E, 0x00,
    0xD5, 0xB5, 0x95, 0x00, 0xDC, 0xBC, 0x9C, 0x00, 0x1F, 0x1E, 0x05, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
};

static int dsgd(const char *dir)
{
    struct imp imps[] = {
        { "dstorage.dll", "DStorageGetFactory", 0, 0 },
        { "dstorage.dll", "DStorageCreateQueue", 0, 0 },
        { "dstorage.dll", "DStorageEnqueueRequest", 0, 0 },
        { "dstorage.dll", "DStorageSubmit", 0, 0 },
    };
    const uint32_t FAC = 0x3400, QUE = 0x3408, DESC = 0x3420, REQ = 0x3440, SRC = 0x3500, DST = 0x3700;
    headers();
    imports(imps, 4);
    relocs();
    memcpy(img + SRC, dsgd_stream, sizeof dsgd_stream);
    w16(DESC + 8, 0x80);                    /* the queue's capacity: 80h to 2000h */
    w64(REQ + 0, (1ull << 22) | (1ull << 24)); /* options: a source in memory, GDeflate (bit 24) */
    w32(REQ + 24, 100);                     /* the destination's size */
    w32(REQ + 48, (uint32_t)sizeof dsgd_stream);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    lea(RCX, FAC); call_slot(imps[0].slot); want32(0, 1);
    ld(RCX, FAC); lea(RDX, DESC); lea(R8, QUE); call_slot(imps[1].slot); want32(0, 2);
    lea(RAX, DST); st(REQ + 8, RAX);
    lea(RAX, SRC); st(REQ + 32, RAX);
    ld(RCX, QUE); lea(RDX, REQ); call_slot(imps[2].slot); want32(0, 3);
    ld(RCX, QUE); call_slot(imps[3].slot); want32(0, 4);
    ld(RAX, DST); want32(0x18110A03, 5);
    ld(RAX, DST + 96); want32(0xB8B1AAA3, 6);
    finish();
    return save(dir, "dsgd.exe");
}

/* xkvirt.exe: kernel32's VirtualAlloc, VirtualQuery, VirtualProtect and VirtualFree over the XMem granules:
 * a reservation with its first granule committed (a 64 KiB aligned address, the region's size, state
 * and protection); VirtualProtect of a part of a granule is FALSE; of the whole granule, TRUE with the old
 * protection; the protection the query shows afterwards; a release with a size is TRUE and leaves the
 * granule committed (the placeholder split); a release of the reservation is TRUE and its granule free. */
static int kvirt(const char *dir)
{
    struct imp imps[] = {
        { "kernel32.dll", "VirtualAlloc", 0, 0 },
        { "kernel32.dll", "VirtualQuery", 0, 0 },
        { "kernel32.dll", "VirtualProtect", 0, 0 },
        { "kernel32.dll", "VirtualFree", 0, 0 },
    };
    enum { VALLOC, VQUERY, VPROTECT, VFREE };
    /* .data: P the reservation's address, MBI a MEMORY_BASIC_INFORMATION (48 bytes), OLD a protection */
    const uint32_t P = 0x3100, MBI = 0x3200, OLD = 0x3300;
    headers();
    imports(imps, 4);
    relocs();
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* P = VirtualAlloc(NULL, 30000h, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE) */
    call4(imps[VALLOC].slot, 0, 0x30000, 0x3000, 4);
    put("\x48\x85\xC0", 3); unless(JNZ, 1);
    st(P, RAX);
    put("\xA9\xFF\xFF\x00\x00", 5); unless(JZ, 2);                     /* test eax, FFFFh */
    /* VirtualQuery(P, MBI, 48): 48 bytes; the region 30000h, committed, PAGE_READWRITE */
    ld(RCX, P); lea(RDX, MBI); movi(R8, 48); call_slot(imps[VQUERY].slot); want(48, 3);
    lea(RAX, MBI); ldx32(0x20); want(0x1000, 4);
    lea(RAX, MBI); ldx(0x18); want(0x30000, 5);
    lea(RAX, MBI); ldx32(0x24); want(4, 6);
    /* VirtualProtect(P + 1000h, 1000h, PAGE_READONLY): a part of a granule is not done: FALSE */
    ld(RAX, P); addi(RAX, 0x1000); put("\x48\x89\xC1", 3);             /* mov rcx, rax */
    movi(RDX, 0x1000); movi(R8, 2); lea(R9, OLD); call_slot(imps[VPROTECT].slot); want(0, 7);
    /* VirtualProtect(P, 10000h, PAGE_READONLY, &OLD): TRUE, OLD is PAGE_READWRITE */
    ld(RCX, P); movi(RDX, 0x10000); movi(R8, 2); lea(R9, OLD); call_slot(imps[VPROTECT].slot); want(1, 8);
    lea(RAX, OLD); ldx32(0); want(4, 9);
    ld(RCX, P); lea(RDX, MBI); movi(R8, 48); call_slot(imps[VQUERY].slot);
    lea(RAX, MBI); ldx32(0x24); want(2, 10);
    /* VirtualFree(P, 10000h, MEM_RELEASE): the placeholder split is TRUE; the granule stays committed */
    ld(RCX, P); movi(RDX, 0x10000); movi(R8, 0x8000); call_slot(imps[VFREE].slot); want(1, 11);
    ld(RCX, P); lea(RDX, MBI); movi(R8, 48); call_slot(imps[VQUERY].slot);
    lea(RAX, MBI); ldx32(0x20); want(0x1000, 12);
    /* VirtualFree(P, 0, MEM_RELEASE): TRUE; the reservation's granules are free */
    ld(RCX, P); movi(RDX, 0); movi(R8, 0x8000); call_slot(imps[VFREE].slot); want(1, 13);
    ld(RCX, P); lea(RDX, MBI); movi(R8, 48); call_slot(imps[VQUERY].slot);
    lea(RAX, MBI); ldx32(0x20); want(0x10000, 14);
    finish();
    return save(dir, "xkvirt.exe");
}

/* xseh.exe: the exception directory (0x3800, four RUNTIME_FUNCTIONs) and their UNWIND_INFOs (0x3900 to 0x395F),
 * written from Microsoft's x64 layout ([MSX64UNW]). The functions:
 *   LEAF    (1400h): mov eax, 7; ret. No entry: a leaf.
 *   FRAME   (1420h): push rbx; sub rsp, 28h; nop; nop; add rsp, 28h; pop rbx; ret. Its codes: UWOP_ALLOC_SMALL
 *           (28h) at CodeOffset 5, UWOP_PUSH_NONVOL rbx at 1; the prolog is 5 bytes.
 *   A       (1480h): push rbx; sub rsp, 20h; RaiseException(E0000001h, 0, 0, NULL); C_A: mov eax, 51h; the
 *           epilog. Its UNWIND_INFO sets UNW_FLAG_EHANDLER (09h) and names H_RESUME (14C0h).
 *   B       (1500h): the same raise, its handler H_SEARCH (1 = ExceptionContinueSearch).
 *   OUTER   (1540h): push rbx; sub rsp, 20h; call B; C_OUTER: mov eax, 52h; the epilog. Its handler H_OUTER
 *           resumes at C_OUTER (0 = ExceptionContinueExecution).
 * The image's own checks, run from the entry (0x1000):
 *   RtlLookupFunctionEntry(FRAME+6) is the first table entry and writes the image base; of LEAF it is 0.
 *   RtlVirtualUnwind over FRAME+6 with the stack at X (the saved RBX at X+28h, the return address at X+30h,
 *   the CONTEXT's RSP at X) gives RSP X+38h, RIP 1300h, RBX 5555h and the establisher X.
 *   RaiseException from A returns 51h (the handler resumed it); from OUTER it returns 52h (B's handler searched,
 *   OUTER's resumed it).
 * The run-time addresses (the stack, the CONTEXT's pointers, the return address) are stored by the code with
 * lea, so the image needs no relocation beyond the .data pointer's. */
static void resume_handler(uint32_t target)
{
    lea(RAX, target);
    put("\x49\x89\x80\xF8\x00\x00\x00", 7);          /* mov [r8 + 0F8h], rax: the CONTEXT's Rip */
    put("\x31\xC0\xC3", 3);                          /* xor eax, eax; ret (ExceptionContinueExecution) */
}

static int xseh(const char *dir)
{
    struct imp imps[] = {
        { "kernel32.dll", "RtlLookupFunctionEntry", 0, 0 },
        { "kernel32.dll", "RtlVirtualUnwind", 0, 0 },
        { "kernel32.dll", "RaiseException", 0, 0 },
    };
    enum { LOOKUP, UNWIND, RAISE };
    /* .data: BASEOUT the image base out, HD and EST the unwind's out pointers, CTX a CONTEXT, X the stack */
    const uint32_t BASEOUT = 0x3100, HD = 0x3110, EST = 0x3118, CTX = 0x3A00, X = 0x3B00;
    const uint32_t LEAF = 0x1400, FRAME = 0x1420, A = 0x1480, HRES = 0x14C0, B = 0x1500, OUTER = 0x1540,
                   HSEARCH = 0x15A0, HOUT = 0x15B0, RETL = 0x1300, TABLE = 0x3800;
    uint32_t frame_end, a_end, b_end, outer_end, c_a, c_outer;
    headers();
    imports(imps, 3);
    relocs();
    w64(X + 0x28, 0x5555);                            /* the saved RBX of FRAME's push */
    /* main */
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    lea(RCX, FRAME + 6); lea(RDX, BASEOUT); movi(R8, 0); call_slot(imps[LOOKUP].slot);
    lea(RCX, TABLE); cmpr(RCX); unless(JZ, 1);
    lea(RAX, BASEOUT); ldx(0); lea(RCX, 0); cmpr(RCX); unless(JZ, 2);
    lea(RCX, LEAF); movi(RDX, 0); movi(R8, 0); call_slot(imps[LOOKUP].slot); want(0, 3);
    /* the stack: the return address at X+30h, the CONTEXT's RSP, RIP and RBX */
    lea(RAX, RETL); st(X + 0x30, RAX);
    lea(RAX, X); st(CTX + 0x98, RAX);
    lea(RAX, FRAME + 6); st(CTX + 0xF8, RAX);
    movi(RAX, 0xBEEF); st(CTX + 0x90, RAX);
    /* RtlVirtualUnwind(0, base, FRAME+6, TABLE, &CTX, &HD, &EST, NULL): four stack arguments */
    put("\x48\x83\xEC\x40", 4);                        /* sub rsp, 40h */
    put("\x48\xC7\x44\x24\x38\x00\x00\x00\x00", 9);    /* mov qword [rsp+38h], 0: ContextPointers */
    lea(RAX, EST); put("\x48\x89\x44\x24\x30", 5);     /* mov [rsp+30h], rax */
    lea(RAX, HD); put("\x48\x89\x44\x24\x28", 5);      /* mov [rsp+28h], rax */
    lea(RAX, CTX); put("\x48\x89\x44\x24\x20", 5);     /* mov [rsp+20h], rax */
    movi(RCX, 0); movi(RDX, 0); lea(R8, FRAME + 6); lea(R9, TABLE);
    call_slot(imps[UNWIND].slot);
    put("\x48\x83\xC4\x40", 4);                        /* add rsp, 40h */
    want(0, 4);
    lea(RAX, CTX); ldx(0x98); lea(RCX, X + 0x38); cmpr(RCX); unless(JZ, 5);
    lea(RAX, CTX); ldx(0xF8); lea(RCX, RETL); cmpr(RCX); unless(JZ, 6);
    lea(RAX, CTX); ldx(0x90); movi(RCX, 0x5555); cmpr(RCX); unless(JZ, 7);
    lea(RAX, EST); ldx(0); lea(RCX, X); cmpr(RCX); unless(JZ, 8);
    /* RaiseException from A: the handler resumes at C_A (51h); from OUTER through B: B searches, OUTER resumes (52h) */
    b1(0xE8); d32(A - (pc + 4)); want(0x51, 9);
    b1(0xE8); d32(OUTER - (pc + 4)); want(0x52, 10);
    put("\xB8\x2A\x00\x00\x00", 5);                    /* mov eax, 42 */
    put("\x48\x83\xC4\x28\xC3", 5);
    if (pc > RETL) {
        fprintf(stderr, "mkxsx: xseh's entry overruns 1300h\n");
        return 1;
    }
    pc = RETL;
    put("\x90\xC3", 2);
    /* LEAF */
    pc = LEAF;
    put("\xB8\x07\x00\x00\x00\xC3", 6);
    /* FRAME */
    pc = FRAME;
    put("\x53", 1); put("\x48\x83\xEC\x28", 4); put("\x90\x90", 2); put("\x48\x83\xC4\x28\x5B\xC3", 6);
    frame_end = pc;
    /* A */
    pc = A;
    put("\x53", 1); put("\x48\x83\xEC\x20", 4);
    b1(0xB9); d32(0xE0000001); put("\x31\xD2", 2); put("\x45\x31\xC0", 3); put("\x45\x31\xC9", 3);
    call_slot(imps[RAISE].slot);
    c_a = pc;
    b1(0xB8); d32(0x51); put("\x48\x83\xC4\x20\x5B\xC3", 6);
    a_end = pc;
    /* H_RESUME */
    pc = HRES;
    resume_handler(c_a);
    /* B */
    pc = B;
    put("\x53", 1); put("\x48\x83\xEC\x20", 4);
    b1(0xB9); d32(0xE0000001); put("\x31\xD2", 2); put("\x45\x31\xC0", 3); put("\x45\x31\xC9", 3);
    call_slot(imps[RAISE].slot);
    put("\x48\x83\xC4\x20\x5B\xC3", 6);   /* the epilog: the RIP after the call is not a ret */
    b_end = pc;
    /* OUTER */
    pc = OUTER;
    put("\x53", 1); put("\x48\x83\xEC\x20", 4);
    b1(0xE8); d32(B - (pc + 4));
    c_outer = pc;
    b1(0xB8); d32(0x52); put("\x48\x83\xC4\x20\x5B\xC3", 6);
    outer_end = pc;
    /* H_SEARCH: ExceptionContinueSearch */
    pc = HSEARCH;
    put("\xB8\x01\x00\x00\x00\xC3", 6);
    /* H_OUTER */
    pc = HOUT;
    resume_handler(c_outer);
    if (pc > 0x1600) {
        fprintf(stderr, "mkxsx: xseh's code overruns its area\n");
        return 1;
    }
    /* the UNWIND_INFOs: version 1 with UNW_FLAG_EHANDLER (09h) for A, B and OUTER: two codes, the handler and
     * its data (0), the prolog 5 bytes; FRAME's has no handler (flags 0) */
    memcpy(img + 0x3900, "\x01\x05\x02\x00\x05\x42\x01\x30", 8);
    memcpy(img + 0x3910, "\x09\x05\x02\x00\x05\x32\x01\x30", 8); w32(0x3918, HRES); w32(0x391C, 0);
    memcpy(img + 0x3930, "\x09\x05\x02\x00\x05\x32\x01\x30", 8); w32(0x3938, HSEARCH); w32(0x393C, 0);
    memcpy(img + 0x3950, "\x09\x05\x02\x00\x05\x32\x01\x30", 8); w32(0x3958, HOUT); w32(0x395C, 0);
    /* the table, sorted by BeginAddress */
    w32(TABLE + 0, FRAME); w32(TABLE + 4, frame_end); w32(TABLE + 8, 0x3900);
    w32(TABLE + 12, A); w32(TABLE + 16, a_end); w32(TABLE + 20, 0x3910);
    w32(TABLE + 24, B); w32(TABLE + 28, b_end); w32(TABLE + 32, 0x3930);
    w32(TABLE + 36, OUTER); w32(TABLE + 40, outer_end); w32(TABLE + 44, 0x3950);
    /* the exception directory: the table, 4 x 12 bytes */
    w32(0x44 + 20 + 112 + 8 * 3, TABLE); w32(0x44 + 20 + 112 + 8 * 3 + 4, 48);
    return save(dir, "xseh.exe");
}

/* the bridge's command queue, command list and fence objects (xd3d12.lisp), d3dq.exe: CreateFence (device 36) with
 * GetCompletedValue and Signal; CreateCommandQueue (device 8), ExecuteCommandLists, QueueSignal and QueueWait on that
 * fence; CreateCommandList (device 12, seven arguments) with Close and Reset; the refusals: a second queue, a list with an
 * initial state, SetEventOnCompletion (a second list is not in this fixture) */
static int d3dq(const char *dir)
{
    struct imp imps[] = { { "d3d12_xs.dll", "D3D12XsCreateDevice", 0, 0 } };
    enum { D_CREATE };
    const uint32_t G_DEV = 0x3700, G_FENCE = 0x3740, G_QUEUE = 0x3760, G_LIST = 0x3780, DESC = 0x37A0,
                   PDEV = 0x37C0, PFENCE = 0x37C8, PQUEUE = 0x37D0, PLIST = 0x37D8, PLIST2 = 0x37E0, PQUEUE2 = 0x37E8,
                   DEV = 0x3800, FENCE = 0x3808, QUEUE = 0x3810, LIST = 0x3818;
    const uint32_t E_NOT = 0x80004001;
    headers();
    imports(imps, 1);
    relocs();
    wguid(G_DEV, 0x189819f1, 0x1db6, 0x4b57, "\xbe\x54\x18\x21\x33\x9b\x85\xf7");   /* ID3D12Device */
    wguid(G_FENCE, 0x0a753dcf, 0xc4d8, 0x4b91, "\xad\xf6\xbe\x5a\x60\xd9\x5a\x76");  /* ID3D12Fence (*unverified*) */
    wguid(G_QUEUE, 0x0ec870a6, 0x5d7e, 0x4c22, "\x8c\xfc\x5b\xaa\xe0\x76\x16\xed");  /* ID3D12CommandQueue (*unverified*) */
    wguid(G_LIST, 0x5b160d0f, 0xac1b, 0x4185, "\x8b\xa8\xb3\xae\x42\xa5\xa4\x55");   /* ID3D12GraphicsCommandList (*unverified*) */
    /* the queue descriptor: Type 0 (DIRECT) @0, Priority 0 @4, Flags 0 @8, NodeMask 1 @12 */
    w32(DESC + 12, 1);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* D3D12XsCreateDevice: the device the methods below are called on */
    movi(RCX, 0); movi(RDX, 0xC000); lea(R8, G_DEV); lea(R9, PDEV); call_slot(imps[D_CREATE].slot); want32(0, 1);
    ld(RAX, PDEV); st(DEV, RAX);
    /* CreateFence(device, 5, 0, riid, &fence): the value reads back as 5, then Signal(9) reads 9 */
    sub48();
    stack_lea(0x20, PFENCE);                        /* the fifth argument, pp */
    ld(RCX, DEV); movi(RDX, 5); movi(R8, 0); lea(R9, G_FENCE);
    call_vt(36); want32(0, 2);
    add48();
    ld(RAX, PFENCE); st(FENCE, RAX);
    ld(RCX, FENCE); call_vt(8); want(5, 3);
    ld(RCX, FENCE); movi(RDX, 9); call_vt(10); want32(0, 4);
    ld(RCX, FENCE); call_vt(8); want(9, 5);
    /* CreateCommandQueue(device, &desc, riid, &queue): S_OK; the queue signals the fence to 11 and a lower wait changes
     * nothing (the fence stays 11), a higher wait raises it to 20 */
    ld(RCX, DEV); lea(RDX, DESC); lea(R8, G_QUEUE); lea(R9, PQUEUE); call_vt(8); want32(0, 6);
    ld(RAX, PQUEUE); st(QUEUE, RAX);
    ld(RCX, QUEUE); movi(RDX, 2); movi(R8, 0); call_vt(10);                       /* ExecuteCommandLists(2, NULL) */
    ld(RCX, QUEUE); ld(RDX, FENCE); movi(R8, 11); call_vt(14); want32(0, 7);      /* Signal(fence, 11) */
    ld(RCX, FENCE); call_vt(8); want(11, 8);
    ld(RCX, QUEUE); ld(RDX, FENCE); movi(R8, 4); call_vt(15); want32(0, 9);       /* Wait(fence, 4) */
    ld(RCX, FENCE); call_vt(8); want(11, 10);
    ld(RCX, QUEUE); ld(RDX, FENCE); movi(R8, 20); call_vt(15); want32(0, 11);    /* Wait(fence, 20) */
    ld(RCX, FENCE); call_vt(8); want(20, 12);
    /* a second queue is refused: E_NOTIMPL */
    ld(RCX, DEV); lea(RDX, DESC); lea(R8, G_QUEUE); lea(R9, PQUEUE2); call_vt(8); want32(E_NOT, 13);
    /* CreateCommandList(device, 0, DIRECT, NULL, NULL, riid, &list): S_OK; Close and Reset are S_OK */
    sub48();
    st_imm(0x20, 0);                                /* pInitialState */
    stack_lea(0x28, G_LIST);                        /* riid */
    stack_lea(0x30, PLIST);                         /* ppCommandList */
    ld(RCX, DEV); movi(RDX, 0); movi(R8, 0); movi(R9, 0); call_vt(12); want32(0, 14);
    add48();
    ld(RAX, PLIST); st(LIST, RAX);
    ld(RCX, LIST); call_vt(9); want32(0, 15);                                     /* Close */
    ld(RCX, LIST); movi(RDX, 0); movi(R8, 0); call_vt(10); want32(0, 16);         /* Reset(NULL, NULL) */
    /* a list with an initial state is refused: E_NOTIMPL */
    sub48();
    st_imm(0x20, 1);
    stack_lea(0x28, G_LIST);
    stack_lea(0x30, PLIST2);
    ld(RCX, DEV); movi(RDX, 0); movi(R8, 0); movi(R9, 0); call_vt(12); want32(E_NOT, 17);
    add48();
    /* SetEventOnCompletion is refused: E_NOTIMPL (no event is signalled in this slice) */
    ld(RCX, FENCE); movi(RDX, 1); movi(R8, 0); call_vt(9); want32(E_NOT, 18);
    finish();
    return save(dir, "d3dq.exe");
}

/* the bridge's resources, heaps, views and copies (xd3d12r.lisp), d3dr.exe: CreateDescriptorHeap (device 14) with the
 * CPU and GPU start handles (9, 10) and a Type 4 refusal; CreateCommittedResource (device 27) of a buffer, a texture
 * refused without the swizzle mode, and a clear value refused; CreateShaderResourceView (18) with a null destination
 * refused; CopyDescriptors (23) of a range of one against two refused, and of one against one served. The heap starts
 * are the reference addresses (0x11000 and 0x20010000 for the first heap); the values are the model's, not hardware's
 * *(unverified)*. */
static void sub96(void) { put("\x48\x83\xEC\x60", 4); }   /* sub rsp, 0x60: eight arguments, the frame 16-aligned */
static void add96(void) { put("\x48\x83\xC4\x60", 4); }

static int d3dr(const char *dir)
{
    struct imp imps[] = { { "d3d12_xs.dll", "D3D12XsCreateDevice", 0, 0 } };
    enum { D_CREATE };
    const uint32_t G_DEV = 0x3B00, G_HEAP = 0x3A40, G_RES = 0x3A60, DHDESC = 0x3A20, HPROP = 0x3A00,
                   RDESC = 0x3940, RDESC2 = 0x3980, PDEV = 0x3900, DEV = 0x3908, HEAP = 0x3910, PHEAP = 0x3918,
                   RES = 0x3920, PRES = 0x3928, PRES2 = 0x3930, DST = 0x3A80, DSTSZ = 0x3A90, SRC = 0x3AA0,
                   SRCSZ = 0x3AB0, SRCSZ2 = 0x3AC0;
    const uint32_t E_NOT = 0x80004001, E_INV = 0x80070057;
    const uint32_t HVA = 0x11000, HGPU = 0x20010000;
    headers();
    imports(imps, 1);
    relocs();
    wguid(G_DEV, 0x189819f1, 0x1db6, 0x4b57, "\xbe\x54\x18\x21\x33\x9b\x85\xf7");   /* ID3D12Device */
    wguid(G_HEAP, 0x8efb471d, 0x616c, 0x4f49, "\x90\xf7\x12\x7b\xb7\x63\xfa\x51");   /* ID3D12DescriptorHeap (*unverified*) */
    wguid(G_RES, 0x696442be, 0xa72e, 0x4059, "\xbc\x79\x5b\x5c\x98\x04\x0f\xad");    /* ID3D12Resource (*unverified*) */
    /* the heap description: Type 0 (CBV_SRV_UAV) @0, NumDescriptors 4 @4, Flags 0 @8, NodeMask 0 @12 */
    w32(DHDESC, 0); w32(DHDESC + 4, 4); w32(DHDESC + 8, 0); w32(DHDESC + 12, 0);
    /* the heap properties: Type 1 (DEFAULT) @0 */
    w32(HPROP, 1);
    /* a buffer: Dimension 1 @0, Width 65536 @16, Height 1 @24, DepthOrArraySize 1 @28, MipLevels 1 @30, Format 0 @32,
     * SampleDesc.Count 1 @36, Flags 0 @48 */
    w32(RDESC, 1); w64(RDESC + 16, 65536); w32(RDESC + 24, 1); w32(RDESC + 28, 0x00010001); w32(RDESC + 32, 0);
    w32(RDESC + 36, 1); w32(RDESC + 48, 0);
    /* a 2D texture: Dimension 3, 256 by 256, Format 28 (R8G8B8A8_UNORM) */
    w32(RDESC2, 3); w64(RDESC2 + 16, 256); w32(RDESC2 + 24, 256); w32(RDESC2 + 28, 0x00010001); w32(RDESC2 + 32, 28);
    w32(RDESC2 + 36, 1); w32(RDESC2 + 48, 0);
    /* the copy: a destination range of one, a source range of two (refused), then a source range of one */
    w64(DST, HVA); w64(SRC, HVA + 0x20); w32(DSTSZ, 1); w32(SRCSZ, 2); w32(SRCSZ2, 1);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* D3D12XsCreateDevice: the device the methods below are called on */
    movi(RCX, 0); movi(RDX, 0xC000); lea(R8, G_DEV); lea(R9, PDEV); call_slot(imps[D_CREATE].slot); want32(0, 1);
    ld(RAX, PDEV); st(DEV, RAX);
    /* CreateDescriptorHeap(device, &desc, riid, &heap): S_OK; the start handles are the reference addresses */
    ld(RCX, DEV); lea(RDX, DHDESC); lea(R8, G_HEAP); lea(R9, PHEAP); call_vt(14); want32(0, 2);
    ld(RAX, PHEAP); st(HEAP, RAX);
    ld(RCX, HEAP); call_vt(9); want(HVA, 3);                                      /* CPU start */
    ld(RCX, HEAP); call_vt(10); want(HGPU, 4);                                    /* GPU start */
    /* a heap of Type 4 is refused: E_INVALIDARG */
    movi(RAX, 4); st(DHDESC, RAX);
    ld(RCX, DEV); lea(RDX, DHDESC); lea(R8, G_HEAP); lea(R9, PHEAP); call_vt(14); want32(E_INV, 5);
    /* CreateCommittedResource(device, &heap, 0, &buffer, state 0, NULL, riid, &res): S_OK */
    sub96();
    st_imm(0x20, 0); st_imm(0x28, 0); stack_lea(0x30, G_RES); stack_lea(0x38, PRES);
    ld(RCX, DEV); lea(RDX, HPROP); movi(R8, 0); lea(R9, RDESC); call_vt(27); want32(0, 6);
    add96();
    ld(RAX, PRES); st(RES, RAX);
    /* a texture is refused without the swizzle mode: E_NOTIMPL, and the output is null */
    sub96();
    st_imm(0x20, 0); st_imm(0x28, 0); stack_lea(0x30, G_RES); stack_lea(0x38, PRES2);
    ld(RCX, DEV); lea(RDX, HPROP); movi(R8, 0); lea(R9, RDESC2); call_vt(27); want32(E_NOT, 7);
    add96();
    ld(RAX, PRES2); want(0, 8);
    /* a buffer with an optimized clear value is refused: E_NOTIMPL */
    sub96();
    st_imm(0x20, 0); st_imm(0x28, 1); stack_lea(0x30, G_RES); stack_lea(0x38, PRES2);
    ld(RCX, DEV); lea(RDX, HPROP); movi(R8, 0); lea(R9, RDESC); call_vt(27); want32(E_NOT, 9);
    add96();
    /* CreateShaderResourceView(device, res, NULL, dest): S_OK; a null destination is E_INVALIDARG */
    ld(RCX, DEV); ld(RDX, RES); movi(R8, 0); movi(R9, HVA); call_vt(18); want(0, 10);
    ld(RCX, DEV); ld(RDX, RES); movi(R8, 0); movi(R9, 0); call_vt(18); want32(E_INV, 11);
    /* CopyDescriptors(device, 1, dst, dstSizes, 1, src, srcSizes, 0): a size of one against two is refused: E_NOTIMPL */
    sub96();
    st_imm(0x20, 1); stack_lea(0x28, SRC); stack_lea(0x30, SRCSZ); st_imm(0x38, 0);
    ld(RCX, DEV); movi(RDX, 1); lea(R8, DST); lea(R9, DSTSZ); call_vt(23); want32(E_NOT, 12);
    add96();
    /* the same copy with a source size of one is served */
    sub96();
    st_imm(0x20, 1); stack_lea(0x28, SRC); stack_lea(0x30, SRCSZ2); st_imm(0x38, 0);
    ld(RCX, DEV); movi(RDX, 1); lea(R8, DST); lea(R9, DSTSZ); call_vt(23); want(0, 13);
    add96();
    finish();
    return save(dir, "d3dr.exe");
}

/* the bridge's render target clears and the flip (src/os/xbox/hle/xd3gfx.lisp), d3dc.exe: SetTextureSwizzleMode (the
 * mode 1 kept, 2 refused), CreateCommittedResource of a 256 by 256 texture of format 28 and of a buffer, the RTVs of both
 * (device 20), CreateCommandList (device 12), ClearRenderTargetView (list 48) of the texture, over a rectangle too, of a
 * handle that is no view, and of the buffer's view (its format refused); DrawInstanced (12, refused), Close (9), and the
 * flip of the texture's clear. With --no-gpu the clears are counted and nothing is drawn. The values are the model's,
 * not hardware's *(unverified)*. */
static int d3dc(const char *dir)
{
    struct imp imps[] = { { "d3d12_xs.dll", "D3D12XsCreateDevice", 0, 0 },
                          { "d3d12_xs.dll", "D3D12XboxPresentX", 0, 0 },
                          { "d3d12_xs.dll", "D3D12XboxSetTextureSwizzleMode", 0, 0 } };
    enum { D_CREATE, D_PRESENT, D_SWIZ };
    const uint32_t G_DEV = 0x3B00, G_LIST = 0x3B20, G_RES = 0x3B40, PDEV = 0x3B60, DEV = 0x3B68, PRES = 0x3B70,
                   RES = 0x3B78, PLIST = 0x3B80, LIST = 0x3B88, PRES2 = 0x3B90, RES2 = 0x3B98, HPROP = 0x3BA0,
                   RDESC = 0x3BB0, RDESC2 = 0x3BE0, RGBA = 0x3C20, RECT = 0x3C30, PLANE = 0x3C40;
    const uint32_t HVA = 0x11000, HVA2 = 0x11100, HBAD = 0x12000;
    headers();
    imports(imps, 3);
    relocs();
    wguid(G_DEV, 0x189819f1, 0x1db6, 0x4b57, "\xbe\x54\x18\x21\x33\x9b\x85\xf7");   /* ID3D12Device */
    wguid(G_LIST, 0x5b160d0f, 0xac1b, 0x4185, "\x8b\xa8\xb3\xae\x42\xa5\xa4\x55");   /* ID3D12GraphicsCommandList (*unverified*) */
    wguid(G_RES, 0x696442be, 0xa72e, 0x4059, "\xbc\x79\x5b\x5c\x98\x04\x0f\xad");    /* ID3D12Resource (*unverified*) */
    /* the heap properties: Type 1 (DEFAULT) @0 */
    w32(HPROP, 1);
    /* a buffer: Dimension 1 @0, Width 65536 @16, Height 1 @24, DepthOrArraySize 1 @28, MipLevels 1 @30, Format 0 @32,
     * SampleDesc.Count 1 @36, Flags 0 @48 */
    w32(RDESC, 1); w64(RDESC + 16, 65536); w32(RDESC + 24, 1); w32(RDESC + 28, 0x00010001); w32(RDESC + 32, 0);
    w32(RDESC + 36, 1); w32(RDESC + 48, 0);
    /* a 2D texture: Dimension 3, 256 by 256, Format 28 (R8G8B8A8_UNORM) */
    w32(RDESC2, 3); w64(RDESC2 + 16, 256); w32(RDESC2 + 24, 256); w32(RDESC2 + 28, 0x00010001); w32(RDESC2 + 32, 28);
    w32(RDESC2 + 36, 1); w32(RDESC2 + 48, 0);
    /* the colour (1, 0, 0.5, 1), and a rectangle from (0, 0) to (128, 64) */
    w32(RGBA, 0x3F800000); w32(RGBA + 4, 0); w32(RGBA + 8, 0x3F000000); w32(RGBA + 12, 0x3F800000);
    w32(RECT, 0); w32(RECT + 4, 0); w32(RECT + 8, 128); w32(RECT + 12, 64);
    /* the flip's plane: its token at 8 (the layout is not read: *unverified*) */
    w64(PLANE + 8, 7);
    pc = 0x1000;
    put("\x48\x83\xEC\x28", 4);
    /* D3D12XsCreateDevice: the device the methods below are called on */
    movi(RCX, 0); movi(RDX, 0xC000); lea(R8, G_DEV); lea(R9, PDEV); call_slot(imps[D_CREATE].slot); want32(0, 1);
    ld(RAX, PDEV); st(DEV, RAX);
    /* SetTextureSwizzleMode(resource, 1): S_OK; the mode 2 is refused: -1 */
    movi(RCX, 0x1234); movi(RDX, 1); call_slot(imps[D_SWIZ].slot); want32(0, 2);
    movi(RCX, 0x1234); movi(RDX, 2); call_slot(imps[D_SWIZ].slot); want32(0xFFFFFFFF, 3);
    /* CreateCommittedResource(device, &heap, 0, &texture, state 0, NULL, riid, &res): S_OK */
    sub96();
    st_imm(0x20, 0); st_imm(0x28, 0); stack_lea(0x30, G_RES); stack_lea(0x38, PRES);
    ld(RCX, DEV); lea(RDX, HPROP); movi(R8, 0); lea(R9, RDESC2); call_vt(27); want32(0, 4);
    add96();
    ld(RAX, PRES); st(RES, RAX);
    /* the same for the buffer */
    sub96();
    st_imm(0x20, 0); st_imm(0x28, 0); stack_lea(0x30, G_RES); stack_lea(0x38, PRES2);
    ld(RCX, DEV); lea(RDX, HPROP); movi(R8, 0); lea(R9, RDESC); call_vt(27); want32(0, 5);
    add96();
    ld(RAX, PRES2); st(RES2, RAX);
    /* CreateRenderTargetView(device, res, NULL, dest): S_OK, the texture's at HVA and the buffer's at HVA2 */
    ld(RCX, DEV); ld(RDX, RES); movi(R8, 0); movi(R9, HVA); call_vt(20); want(0, 6);
    ld(RCX, DEV); ld(RDX, RES2); movi(R8, 0); movi(R9, HVA2); call_vt(20); want(0, 7);
    /* CreateCommandList(device, 0, DIRECT, NULL, NULL, riid, &list): S_OK */
    sub48();
    st_imm(0x20, 0);                                /* pInitialState */
    stack_lea(0x28, G_LIST);                        /* riid */
    stack_lea(0x30, PLIST);                         /* ppCommandList */
    ld(RCX, DEV); movi(RDX, 0); movi(R8, 0); movi(R9, 0); call_vt(12); want32(0, 8);
    add48();
    ld(RAX, PLIST); st(LIST, RAX);
    /* ClearRenderTargetView(list, HVA, &colour, 0, NULL): the whole texture; then (list, HVA, &colour, 1, &rect) */
    sub48();
    st_imm(0x20, 0);
    ld(RCX, LIST); movi(RDX, HVA); lea(R8, RGBA); movi(R9, 0); call_vt(48);
    add48();
    sub48();
    stack_lea(0x20, RECT);
    ld(RCX, LIST); movi(RDX, HVA); lea(R8, RGBA); movi(R9, 1); call_vt(48);
    add48();
    /* a handle that is no view, and the buffer's view (a format that is not 28): refused, void */
    sub48();
    st_imm(0x20, 0);
    ld(RCX, LIST); movi(RDX, HBAD); lea(R8, RGBA); movi(R9, 0); call_vt(48);
    add48();
    sub48();
    st_imm(0x20, 0);
    ld(RCX, LIST); movi(RDX, HVA2); lea(R8, RGBA); movi(R9, 0); call_vt(48);
    add48();
    /* DrawInstanced(list, 3, 1, 0, 0): refused, void */
    sub48();
    st_imm(0x20, 0);
    ld(RCX, LIST); movi(RDX, 3); movi(R8, 1); movi(R9, 0); call_vt(12);
    add48();
    /* Close(list): S_OK */
    ld(RCX, LIST); call_vt(9); want32(0, 9);
    /* D3D12XboxPresentX(device, &plane): S_OK, and the texture's clear is shown */
    ld(RCX, DEV); lea(RDX, PLANE); call_slot(imps[D_PRESENT].slot); want32(0, 10);
    finish();
    return save(dir, "d3dc.exe");
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: mkxsx DIR\n");
        return 2;
    }
    return xload(argv[1]) | xmem(argv[1]) | xvirt(argv[1]) | xthread(argv[1]) | xsync(argv[1]) | xtask(argv[1]) | xlife(argv[1]) | xuser(argv[1]) | xapi(argv[1]) | xsave(argv[1]) | xmisc(argv[1]) | xbl(argv[1]) | xwinrt(argv[1]) | apu(argv[1]) | shim(argv[1]) | xd3d12(argv[1]) | xgxs(argv[1]) | xnet(argv[1]) | xreg(argv[1]) | xdstor(argv[1]) | opus(argv[1]) | opus_decode(argv[1]) | xfile(argv[1]) | dstor(argv[1]) | ffx(argv[1]) | dsgd(argv[1]) | kvirt(argv[1]) | xseh(argv[1]) | d3dq(argv[1]) | d3dr(argv[1]) | d3dc(argv[1]);
}
