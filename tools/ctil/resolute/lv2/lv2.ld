/* lv2.ld - the kit's program for LV2: what LV2's loader reads of an ELF, at the addresses it takes.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Code and constants from 0x10000, data from 0x10000000: the room between them is where LV2 puts the firmware's
 * modules (src/sys/ps3/loader/elf.lisp, elf-high-below). The segments of types 0x60000001 and 0x60000002 are the
 * process and the module parameters (start.c). An imported module's entry is in .lib.stub, its NIDs in
 * .rodata.sceFNID, the words LV2 fills with its functions' descriptors in .data.sceFStub ([PSL1GHT]'s names,
 * ppu/crt/lv2.ld). ld.lld alone makes it: it takes the TOC and an ELFv2 function's two entries from the objects.
 */
ENTRY(lv2_start)

PHDRS
{
	text PT_LOAD FILEHDR PHDRS FLAGS(5);
	data PT_LOAD FLAGS(6);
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
	.sys_proc_param : { KEEP(*(.sys_proc_param)) } :text :param
	.sys_proc_prx_param : { KEEP(*(.sys_proc_prx_param)) } :text :prx
	.rodata : { *(.rodata .rodata.*) } :text

	. = 0x10000000;
	.data.sceFStub : { KEEP(*(.data.sceFStub .data.sceFStub.*)) } :data
	.data.lv2opd : { KEEP(*(.data.lv2opd)) } :data
	/* what runs before the kit's main (lv2.c): the generated C's arrays that a constructor fills */
	.init_array : {
		__init_array_start = .;
		KEEP(*(SORT_BY_INIT_PRIORITY(.init_array.*) .init_array))
		__init_array_end = .;
	} :data
	.data.rel.ro : { *(.data.rel.ro .data.rel.ro.*) } :data
	.got : { *(.got .toc) } :data
	.branch_lt : { *(.branch_lt) } :data
	.data : { *(.data .data.*) } :data
	.tdata : { *(.tdata .tdata.*) } :data :tls
	.tbss : { *(.tbss .tbss.*) } :data :tls
	.bss : { *(.bss .bss.* COMMON) } :data
	_end = .;

	/* every section has its place here (--orphan-handling=error): one that has not is a mistake, not a guess */
	.symtab 0 : { *(.symtab) }
	.shstrtab 0 : { *(.shstrtab) }
	.strtab 0 : { *(.strtab) }
	/DISCARD/ : { *(.eh_frame .eh_frame_hdr .comment .note.* .debug_* .llvm_addrsig) }
}
