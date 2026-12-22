/* lv2.ld - the kit's program for LV2: what LV2's loader reads of an ELF, at the addresses it takes.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Eight program headers, in the order, with the flags and at the places of every program that [PSL1GHT]'s ppu/crt/lv2.ld
 * links: code from 0x10000; behind it, from a page of its own, what is written as the program starts; from 0x10000000
 * constants, then data; one that is empty; the thread-local image; the process and the module parameters (start.c), of
 * the types 0x60000001 and 0x60000002. Fewer are not a smaller program: a console with PS3HEN switched itself off
 * when one of five was started, and ran this one; tools/lv2/lv2pack.py says why it refuses fewer than six, and a loaded
 * segment of less than 0x400 bytes in the file.
 * The room between the first data and 0x10000000 is where LV2 puts the firmware's modules (src/sys/ps3/loader/elf.lisp,
 * elf-high-below).
 *
 * An imported module's entry is in .lib.stub, its NIDs in .rodata.sceFNID, the words LV2 fills with its functions'
 * descriptors in .data.sceFStub ([PSL1GHT]'s names). ld.lld alone makes it: it takes the TOC and an ELFv2 function's two
 * entries from the objects.
 */
ENTRY(lv2_start)

PHDRS
{
	text PT_LOAD FILEHDR PHDRS FLAGS(5);
	data PT_LOAD FLAGS(6);
	srodata PT_LOAD FLAGS(0x00400004);
	sdata PT_LOAD FLAGS(0x00600006);
	rsx PT_NULL FLAGS(0x06600006); /* a PT_LOAD when lv2pack.py is through with it: ld.lld drops one with nothing in it */
	tls PT_TLS FLAGS(4);
	param 0x60000001 FLAGS(0);
	prx 0x60000002 FLAGS(0);
}

SECTIONS
{
	. = 0x10000 + SIZEOF_HEADERS;
	/* .stext: the hot loops, side by side (ctilrt.h, CTIL_HOT_SECTION) */
	.text : { *(.stext .stext.*) *(.text .text.*) } :text
	.rodata.sceFNID : { KEEP(*(.rodata.sceFNID .rodata.sceFNID.*)) } :text
	.lib.ent : { __libentstart = .; KEEP(*(.lib.ent .lib.ent.*)) __libentend = .; } :text
	.lib.stub : ALIGN(4) { __libstubstart = .; KEEP(*(.lib.stub .lib.stub.*)) __libstubend = .; } :text
	.sys_proc_param : { KEEP(*(.sys_proc_param)) . = ALIGN(8); } :text :param
	.sys_proc_prx_param : { KEEP(*(.sys_proc_prx_param)) } :text :prx
	/* the room at the end of each loaded segment: 0x1000 bytes in the file is what the least of those programs has */
	.text.room : { BYTE(0) . += 0xFFF; } :text
	/* a recompiler's code (codelv2.c, which says how many bytes): nothing of it is in the file */
	.codecache (NOLOAD) : ALIGN(DEFINED(lv2_code_bytes) ? 0x10000 : 1) {
		lv2_codecache = .;
		. += DEFINED(lv2_code_bytes) ? lv2_code_bytes : 0;
		lv2_codecache_end = .;
	} :text

	. = ALIGN(0x10000);
	.data.sceFStub : { KEEP(*(.data.sceFStub .data.sceFStub.*)) } :data
	/* what runs before the kit's main (lv2.c): the generated C's arrays that a constructor fills */
	.init_array : {
		__init_array_start = .;
		KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*) .init_array))
		__init_array_end = .;
	} :data
	.data.rel.ro : { *(.data.rel.ro .data.rel.ro.*) } :data
	.got : { *(.got .toc) } :data
	.branch_lt : { *(.branch_lt) } :data
	.tdata : { *(.tdata .tdata.*) } :data :tls
	.tbss : { *(.tbss .tbss.*) } :data :tls
	/* (.tbss takes no room of its own: with this behind it the segment is as large in memory as in the file) */
	.data.room : { BYTE(0) . += 0xFFF; } :data

	. = 0x10000000;
	/* LV2 reads the entry's descriptor here, and a module those of what it calls */
	.rodata.lv2opd : { KEEP(*(.rodata.lv2opd)) } :srodata
	.rodata : { *(.rodata .rodata.*) } :srodata
	.rodata.room : { BYTE(0) . += 0xFFF; } :srodata

	. = ALIGN(0x10000);
	.data : { *(.data .data.*) } :sdata
	.data.end : { BYTE(0) . += 0xFFF; } :sdata
	.bss : { *(.bss .bss.* COMMON) } :sdata
	_end = .;

	/* every section has its place here (--orphan-handling=error): one that has not is a mistake, not a guess */
	.symtab 0 : { *(.symtab) }
	.shstrtab 0 : { *(.shstrtab) }
	.strtab 0 : { *(.strtab) }
	/DISCARD/ : { *(.eh_frame .eh_frame_hdr .comment .note.* .debug_* .llvm_addrsig) }
}
