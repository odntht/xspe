#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# mkfirm.py OUT [ARM9.bin ARM11.bin]: a FIRM of a program for each CPU, as the open programs' FIRMs are laid out (fastboot3DS
# 1.2, GodMode9 2.2.3, open_agb_firm: read 2026-12-22): the ARM9's section at 08000000h by the NDMA (copy method 0), the
# ARM11's at 1FF80000h by the XDMA (1), each with its SHA-256; both start at their first word. Without the two files, the two
# small programs below.
import hashlib, os, struct, sys

os.makedirs(os.path.dirname(sys.argv[1]) or ".", exist_ok=True)

# ARM9 code loaded at 0x08000000:
#   0x00: ldr r0, [pc, #0x10] -> 0x1FF80100 (AXI WRAM sentinel0)
#   0x04: ldr r1, [pc, #0x10] -> 0x39534433 ('3DS9')
#   0x08: str r1, [r0]
#   0x0C: ldr r2, [pc, #0x0C] -> 0x10008000 (PXI9)
#   0x10: mov r3, #0x8000
#   0x14: str r3, [r2, #4]
#   0x18: str r1, [r2, #8]
#   0x1C: b .
#   0x20: .word 0x1FF80100
#   0x24: .word 0x39534433
#   0x28: .word 0x10008000
arm9_words = [
    0xE59F0018, 0xE59F1018, 0xE5801000,
    0xE59F2014, 0xE3A03902, 0xE5823004,
    0xE5821008, 0xEAFFFFFE,
    0x1FF80100, 0x39534433, 0x10008000,
]

# ARM11 code loaded at 0x1FF80000:
#   0x00: ldr r0, [pc, #0x08] -> 0x1FF80104 (AXI WRAM sentinel1)
#   0x04: ldr r1, [pc, #0x08] -> 0x33454C4C ('LLE3')
#   0x08: str r1, [r0]
#   0x0C: b .
#   0x10: .word 0x1FF80104
#   0x14: .word 0x33454C4C
arm11_words = [
    0xE59F0008, 0xE59F1008, 0xE5801000, 0xEAFFFFFE,
    0x1FF80104, 0x33454C4C,
]


if len(sys.argv) > 2:
    arm9_bin, arm11_bin = (open(p, "rb").read() for p in sys.argv[2:4])
else:
    arm9_bin = struct.pack("<%dI" % len(arm9_words), *arm9_words)
    arm11_bin = struct.pack("<%dI" % len(arm11_words), *arm11_words)

firm = bytearray(0x200)
struct.pack_into("<4s4xII", firm, 0x00, b"FIRM", 0x1FF80000, 0x08000000)
for k, (at, code, method) in enumerate(((0x08000000, arm9_bin, 0), (0x1FF80000, arm11_bin, 1))):
    code += bytes(-len(code) % 0x200)
    struct.pack_into("<IIII32s", firm, 0x40 + 0x30 * k, len(firm), at, len(code), method, hashlib.sha256(code).digest())
    firm += code

with open(sys.argv[1], "wb") as f:
    f.write(firm)
