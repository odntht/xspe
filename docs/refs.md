# References

## Index

* [Specifications and manuals](#specifications-and-manuals)
  * [Guest: PowerPC and Cell](#guest-powerpc-and-cell)
  * [Host: x86-64, SPIR-V, Vulkan](#host-x86-64-spir-v-vulkan)
  * [Web platform (WebAssembly, WebGPU, WGSL, WASI)](#web-platform-webassembly-webgpu-wgsl-wasi)
  * [Host: DXIL (src/isa/dxil)](#host-dxil-srcisadxil)
  * [Host: Metal (src/isa/mtl)](#host-metal-srcisamtl)
  * [Host: Metal IR (src/isa/air)](#host-metal-ir-srcisaair)
  * [Host: Direct3D 8 (src/hostisa/d3d8)](#host-direct3d-8-srchostisad3d8)
  * [Host: Direct3D 12 (src/isa/dx12)](#host-direct3d-12-srcisadx12)
  * [Host: DirectX Bytecode (src/isa/dxbc)](#host-directx-bytecode-srcisadxbc)
  * [Host: Windows WDDM / D3DKMT (tools/ctil/resolute/d3dkmt, tools/ctil/resolute/d3dkmt_nv, src/hostisa/d3dkmt)](#host-windows-wddm--d3dkmt-toolsctilresoluted3dkmt-toolsctilresoluted3dkmt_nv-srchostisad3dkmt)
  * [Host: NVIDIA RM / Linux /dev/nvidia* (src/hostisa/nvrm, tools/ctil/resolute/nvrm)](#host-nvidia-rm--linux-devnvidia-srchostisanvrm-toolsctilresolutenvrm)
  * [GPU: AMD GCN (src/isa/gcn)](#gpu-amd-gcn-srcisagcn)
  * [GPU: Qualcomm Adreno (src/isa/adreno)](#gpu-qualcomm-adreno-srcisaadreno)
  * [GPU: Intel i915 (src/isa/i915)](#gpu-intel-i915-srcisai915)
  * [GPU: Arm Mali (src/isa/mali)](#gpu-arm-mali-srcisamali)
  * [GPU: Apple AGX (src/isa/agx)](#gpu-apple-agx-srcisaagx)
  * [C++ object models (src/core/abi.lisp's :object-model, src/core/rtti.lisp)](#c-object-models-srccoreabilisps-object-model-srccorerttilisp)
  * [RISC-V (src/isa/rv64, the skeleton of docs/isa.md)](#risc-v-srcisarv64-the-skeleton-of-docsisamd)
  * [MIPS (src/isa/mips: the PS1's R3000A, the PS2's R5900, the N64's VR4300 and RSP, the PSP's Allegrex, and Cavium Octeon)](#mips-srcisamips-the-ps1s-r3000a-the-ps2s-r5900-the-n64s-vr4300-and-rsp-the-psps-allegrex-and-cavium-octeon)
  * [AArch64 and the Switch's GPUs (src/isa/a64, src/isa/sm53, src/isa/sm86)](#aarch64-and-the-switchs-gpus-srcisaa64-srcisasm53-srcisasm86)
  * [PlayStation Vita (src/sys/vita)](#playstation-vita-srcsysvita)
  * [The PS Vita's GPU shaders (src/isa/usse, src/isel/ussegrv.lisp)](#the-ps-vitas-gpu-shaders-srcisausse-srciselussegrvlisp)
  * [Color Computer and MC-10 (src/isa/mc6847, src/sys/coco, src/sys/mc10)](#color-computer-and-mc-10-srcisamc6847-srcsyscoco-srcsysmc10)
  * [TMS9918A (src/isa/tms9918a, src/dev/video/tms9918)](#tms9918a-srcisatms9918a-srcdevvideotms9918)
  * [Atari 2600 (src/sys/a2600)](#atari-2600-srcsysa2600)
  * [Atari Jaguar (src/sys/jaguar)](#atari-jaguar-srcsysjaguar)
  * [AArch32 (src/isa/a32: the Switch's Cortex-A57, the PS Vita's Cortex-A9, the DS's ARM7TDMI and ARM946E-S, the 3DS's ARM11 MPCore)](#aarch32-srcisaa32-the-switchs-cortex-a57-the-ps-vitas-cortex-a9-the-dss-arm7tdmi-and-arm946e-s-the-3dss-arm11-mpcore)
  * [Nintendo DS (src/sys/nds)](#nintendo-ds-srcsysnds)
  * [Nintendo Game Boy Advance (src/sys/gba)](#nintendo-game-boy-advance-srcsysgba)
  * [PlayStation 5 (src/sys/ps5, src/isa/rdna)](#playstation-5-srcsysps5-srcisardna)
  * [GPU: Samsung Xclipse (src/isa/rdna models xclipse*, sgpu.lisp)](#gpu-samsung-xclipse-srcisardna-models-xclipse-sgpulisp)
  * [GPU: the 3dfx Voodoo (src/isa/voodoo)](#gpu-the-3dfx-voodoo-srcisavoodoo)
  * [Nintendo 64 (src/sys/n64, src/isa/mips models vr4300 and rsp, src/isa/rdp)](#nintendo-64-srcsysn64-srcisamips-models-vr4300-and-rsp-srcisardp)
  * [Motorola 680x0 (src/isa/m68k: the 68000 to the 68060, the CPU32, the SCC68070)](#motorola-680x0-srcisam68k-the-68000-to-the-68060-the-cpu32-the-scc68070)
  * [The 6502 family (src/isa/m6502)](#the-6502-family-srcisam6502)
  * [Hitachi/Renesas SuperH (src/isa/sh: the SH-1, SH-2, SH-3, SH-4)](#hitachirenesas-superh-srcisash-the-sh-1-sh-2-sh-3-sh-4)
  * [Sega Dreamcast (src/sys/dreamcast)](#sega-dreamcast-srcsysdreamcast)
  * [The Nintendo DS's display (src/isa/ndsgx, src/isa/nds2d, src/sys/nds/gpu*.lisp)](#the-nintendo-dss-display-srcisandsgx-srcisands2d-srcsysndsgpulisp)
  * [Hitachi/Renesas H8/300 family (src/isa/h8300: H8/300, H8/300H, H8S, H8SX)](#hitachirenesas-h8300-family-srcisah8300-h8300-h8300h-h8s-h8sx)
  * [National Semiconductor NS32000 family (src/isa/ns32k: NS32032, NS32532)](#national-semiconductor-ns32000-family-srcisans32k-ns32032-ns32532)
  * [AMD Am29000 family (src/isa/amd29k: Am29000, Am29050)](#amd-am29000-family-srcisaamd29k-am29000-am29050)
  * [DEC PDP-11 (src/isa/pdp11: the LSI-11, 11/34, 11/45, 11/70, J-11)](#dec-pdp-11-srcisapdp11-the-lsi-11-1134-1145-1170-j-11)
  * [IBM System/360 to z/Architecture (src/isa/s390)](#ibm-system360-to-zarchitecture-srcisas390)
  * [DEC Alpha AXP (src/isa/alpha: the 21064 to the 21264)](#dec-alpha-axp-srcisaalpha-the-21064-to-the-21264)
  * [Intel Itanium, IA-64 (src/isa/ia64: Itanium to the 9500)](#intel-itanium-ia-64-srcisaia64-itanium-to-the-9500)
  * [DEC VAX (src/isa/vax: the VAX-11/780, MicroVAX II, VAX 8600, NVAX)](#dec-vax-srcisavax-the-vax-11780-microvax-ii-vax-8600-nvax)
  * [The Java Virtual Machine (src/isa/jvm, src/lib/jclass.lisp)](#the-java-virtual-machine-srcisajvm-srclibjclasslisp)
  * [Flash (src/isa/avm1, src/isa/avm2, src/lib/swf.lisp, src/lib/abc.lisp)](#flash-srcisaavm1-srcisaavm2-srclibswflisp-srclibabclisp)
  * [The R700 family's shader ISA (src/isa/r700)](#the-r700-familys-shader-isa-srcisar700)
  * [The GameCube DSP (src/isa/gcdsp)](#the-gamecube-dsp-srcisagcdsp)
  * [The GBSM83 (src/isa/gbsm83: the Game Boy's CPU)](#the-gbsm83-srcisagbsm83-the-game-boys-cpu)
  * [Control Data: the 160, the 6000 and Cyber series (src/isa/cdc12, src/isa/cdc60, src/isa/cdc48, src/isa/cdc16)](#control-data-the-160-the-6000-and-cyber-series-srcisacdc12-srcisacdc60-srcisacdc48-srcisacdc16)
  * [USB host controllers (src/dev/usb/ehci, src/dev/usb/xhci)](#usb-host-controllers-srcdevusbehci-srcdevusbxhci)
  * [PCI functions (src/dev/bus/pci)](#pci-functions-srcdevbuspci)
  * [virtio (src/dev/bus/virtio)](#virtio-srcdevbusvirtio)
  * [Storage controllers (src/dev/storage/ata)](#storage-controllers-srcdevstorageata)
  * [File formats and algorithms](#file-formats-and-algorithms)
  * [The Q35 PC (src/sys/q35, the i386 system level, src/dev/irq/i8259 and the other PC devices)](#the-q35-pc-srcsysq35-the-i386-system-level-srcdevirqi8259-and-the-other-pc-devices)
  * [The Dell Dimension XPS H266 (src/sys/xpsh266, the pentium2 model)](#the-dell-dimension-xps-h266-srcsysxpsh266-the-pentium2-model)
  * [ACPI tables and AML (src/lib/acpi, tools/acpi)](#acpi-tables-and-aml-srclibacpi-toolsacpi)
  * [Microsoft Xbox (src/sys/xbox, src/lib/xdvdfs.lisp)](#microsoft-xbox-srcsysxbox-srclibxdvdfslisp)
  * [Xbox 360 (src/sys/x360, src/isa/ppc/model/xenon.lisp)](#xbox-360-srcsysx360-srcisappcmodelxenonlisp)
  * [Microsoft Xbox Series X|S (src/os/xbox, src/sys/xsx, tools/xgdkgen)](#microsoft-xbox-series-xs-srcosxbox-srcsysxsx-toolsxgdkgen)
  * [Sega Mega Drive / Genesis (src/sys/md)](#sega-mega-drive--genesis-srcsysmd)
  * [The SN76489 PSG and Sega's (src/dev/audio/sn76489)](#the-sn76489-psg-and-segas-srcdevaudiosn76489)
  * [The flattened devicetree (src/lib/fdt, tools/fdt)](#the-flattened-devicetree-srclibfdt-toolsfdt)
  * [Vintage PC sound (src/core/audio/audfm.lisp, src/dev/bus/isa, src/dev/audio/opl, src/dev/audio/sb16, src/dev/audio/gus)](#vintage-pc-sound-srccoreaudioaudfmlisp-srcdevbusisa-srcdevaudioopl-srcdevaudiosb16-srcdevaudiogus)
  * [SUBLEQ (src/isa/subleq, src/sys/subleq, src/isel/sq.lisp)](#subleq-srcisasubleq-srcsyssubleq-srciselsqlisp)
  * [Uxn and Varvara (src/isa/uxn, src/sys/varvara, src/isel/uxn.lisp)](#uxn-and-varvara-srcisauxn-srcsysvarvara-srciseluxnlisp)
  * [Malbolge (src/isa/malbolge)](#malbolge-srcisamalbolge)
  * [brainfuck (src/isa/bf)](#brainfuck-srcisabf)
  * [Google TPU v1 (src/isa/tpu)](#google-tpu-v1-srcisatpu)
  * [Intel iAPX 432 (src/isa/i432)](#intel-iapx-432-srcisai432)
  * [UNIVAC 1100 (src/isa/u1100)](#univac-1100-srcisau1100)
  * [UNIVAC 1219 (src/isa/u1219)](#univac-1219-srcisau1219)
  * [UNIVAC I (src/isa/univac1)](#univac-i-srcisaunivac1)
  * [HP Saturn (src/isa/saturn, tools/isagen/saturn.lisp)](#hp-saturn-srcisasaturn-toolsisagensaturnlisp)
  * [Hewlett-Packard PA-RISC (src/isa/hppa, tools/isagen/hppa.lisp)](#hewlett-packard-pa-risc-srcisahppa-toolsisagenhppalisp)
  * [Renesas RX (src/isa/rx, tools/isagen/rx.lisp)](#renesas-rx-srcisarx-toolsisagenrxlisp)
  * [Qualcomm Hexagon (src/isa/hexagon, tools/isagen/hexagon.lisp)](#qualcomm-hexagon-srcisahexagon-toolsisagenhexagonlisp)
  * [Cadence Tensilica Xtensa (src/isa/xtensa)](#cadence-tensilica-xtensa-srcisaxtensa)
  * [Atmel/Microchip AVR (src/isa/avr, tools/isagen/avr.lisp)](#atmelmicrochip-avr-srcisaavr-toolsisagenavrlisp)
  * [Altera/Intel Nios II (src/isa/nios2, tools/isagen/nios2.lisp)](#alteraintel-nios-ii-srcisanios2-toolsisagennios2lisp)
  * [OpenRISC 1000 (src/isa/or1k, tools/isagen/or1k.lisp)](#openrisc-1000-srcisaor1k-toolsisagenor1klisp)
  * [Matsushita/Panasonic MN10300 / AM33 (src/isa/mn10300, tools/isagen/mn10300.lisp)](#matsushitapanasonic-mn10300--am33-srcisamn10300-toolsisagenmn10300lisp)
  * [Xilinx/AMD MicroBlaze (src/isa/microblaze, tools/isagen/microblaze.lisp)](#xilinxamd-microblaze-srcisamicroblaze-toolsisagenmicroblazelisp)
  * [Infineon TriCore (src/isa/tricore, tools/isagen/tricore.lisp)](#infineon-tricore-srcisatricore-toolsisagentricorelisp)
  * [Axis CRIS (src/isa/cris, tools/isagen/cris.lisp)](#axis-cris-srcisacris-toolsisagencrislisp)
  * [Zilog eZ80 (src/isa/ez80, tools/isagen/ez80.lisp)](#zilog-ez80-srcisaez80-toolsisagenez80lisp)
  * [Analog Devices Blackfin (src/isa/bfin, tools/isagen/bfin.lisp)](#analog-devices-blackfin-srcisabfin-toolsisagenbfinlisp)
  * [Toshiba MeP (src/isa/mep)](#toshiba-mep-srcisamep)
  * [Mitsubishi/Renesas M32R (src/isa/m32r, tools/isagen/m32r.lisp)](#mitsubishirenesas-m32r-srcisam32r-toolsisagenm32rlisp)
  * [C-SKY (src/isa/csky, tools/isagen/csky.lisp)](#c-sky-srcisacsky-toolsisagencskylisp)
  * [Fujitsu FR-V VLIW (src/isa/frv, tools/isagen/frv.lisp)](#fujitsu-fr-v-vliw-srcisafrv-toolsisagenfrvlisp)
  * [Transmeta Crusoe VLIW (src/isa/crusoe)](#transmeta-crusoe-vliw-srcisacrusoe)
  * [AMD Zen RISC86 microcode (src/isa/risc86)](#amd-zen-risc86-microcode-srcisarisc86)
  * [National Semiconductor CompactRISC CRX (src/isa/crx)](#national-semiconductor-compactrisc-crx-srcisacrx)
  * [STMicroelectronics STM8 (src/isa/stm8)](#stmicroelectronics-stm8-srcisastm8)
  * [Microchip PIC 14-bit (src/isa/pic)](#microchip-pic-14-bit-srcisapic)
  * [Broadcom VideoCore IV (src/isa/videocore)](#broadcom-videocore-iv-srcisavideocore)
  * [Vivante GCxxx Shader ISA (src/isa/vivante)](#vivante-gcxxx-shader-isa-srcisavivante)
  * [Intel IXP Network Processor (src/isa/ixp)](#intel-ixp-network-processor-srcisaixp)
  * [Erlang BEAM VM (src/isa/beam, src/isel/beam.lisp)](#erlang-beam-vm-srcisabeam-srciselbeamlisp)
  * [PowerVR Rogue USC (src/isa/rogue)](#powervr-rogue-usc-srcisarogue)
  * [.NET CIL (src/isa/cil, src/isel/cil.lisp)](#net-cil-srcisacil-srciselcillisp)
  * [Adapteva Epiphany (src/isa/epiphany, tools/isagen/epiphany.lisp)](#adapteva-epiphany-srcisaepiphany-toolsisagenepiphanylisp)
  * [TI TMS320C6000 (src/isa/c6x, tools/isagen/c6x.lisp)](#ti-tms320c6000-srcisac6x-toolsisagenc6xlisp)
  * [SPARC (src/isa/sparc, tools/isagen/sparc.lisp)](#sparc-srcisasparc-toolsisagensparclisp)
  * [Loongson LoongArch (src/isa/loongarch, tools/isagen/loongarch.lisp)](#loongson-loongarch-srcisaloongarch-toolsisagenloongarchlisp)
  * [Tilera TILE-Gx / TILEPro (src/isa/tile, tools/isagen/tile.lisp)](#tilera-tile-gx--tilepro-srcisatile-toolsisagentilelisp)
  * [TI MSP430 / MSP430X (src/isa/msp430, tools/isagen/msp430.lisp)](#ti-msp430--msp430x-srcisamsp430-toolsisagenmsp430lisp)
  * [Synopsys ARC (src/isa/arc, tools/isagen/arc.lisp)](#synopsys-arc-srcisaarc-toolsisagenarclisp)
  * [LatticeMico32 (src/isa/lm32, tools/isagen/lm32.lisp)](#latticemico32-srcisalm32-toolsisagenlm32lisp)
  * [Andes NDS32 (src/isa/nds32, tools/isagen/nds32.lisp)](#andes-nds32-srcisands32-toolsisagennds32lisp)
  * [NEC V810 / VUE (src/isa/v810, tools/isagen/v810.lisp)](#nec-v810--vue-srcisav810-toolsisagenv810lisp)
  * [NEC PC-FX (src/sys/pcfx)](#nec-pc-fx-srcsyspcfx)
  * [Apple iOS (src/sys/ios)](#apple-ios-srcsysios)
  * [Sunplus S+core (src/isa/score, tools/isagen/score.lisp)](#sunplus-score-srcisascore-toolsisagenscorelisp)
  * [Apollo Guidance Computer (src/isa/agc)](#apollo-guidance-computer-srcisaagc)
  * [CLIPPER (src/isa/clipper)](#clipper-srcisaclipper)
  * [Parallax Propeller (src/isa/prop1)](#parallax-propeller-srcisaprop1)
  * [Fairchild F8 (src/isa/f8)](#fairchild-f8-srcisaf8)
  * [Host: window systems (docs/window.md)](#host-window-systems-docswindowmd)
  * [Media: codecs and video engines (src/lib/mediafmt, docs/media.md)](#media-codecs-and-video-engines-srclibmediafmt-docsmediamd)
* [Papers (methods)](#papers-methods)
* [Projects read as facts references](#projects-read-as-facts-references)
* [Measurements](#measurements)
* [Android (docs/android.md)](#android-docsandroidmd)
  * [Android arm64 HLE (src/os/android, src/sys/android/arm64)](#android-arm64-hle-srcosandroid-srcsysandroidarm64)
* [The archives of the GUI (tools/dist)](#the-archives-of-the-gui-toolsdist)
* [The cross-bar GUI (tools/gui/xmb.c)](#the-cross-bar-gui-toolsguixmbc)

xspe cites its sources. **Rule:** every fact, algorithm or table taken
from somewhere else is cited here, and the code or document that uses it
points at the entry by its key, e.g. `[BURS88]`. That includes
specifications, papers, other projects read as a facts reference, and
measurements. A cited version must be exact: an edition, an order number, a
tag or a commit. Something known only from memory, with no source yet, is
marked *(unverified)* where it is used, and is not listed here until a source
is found. Generated files name their input and its version or hash in their
header, as well as being listed here.

Keys are stable: never renumber or reuse one. Add new entries in the section
they belong to.

## Specifications and manuals

### Guest: PowerPC and Cell

- **[PPCISA]** IBM. *PowerPC Architecture Book, Version 2.02*, Books I–III
  (User Instruction Set, Virtual Environment, Operating Environment), January
  28, 2005. The PPU's instruction semantics (src/isa/ppc). Book I
  (`PPC_Vers202_Book1_public.pdf`, PDF SHA-256
  `d7802da975d0787feb5fecebec8116cf0b9413716c838037d8397cb623055246`, as
  mirrored at https://kib.kiev.ua/x86docs/POWER/ISA/) chapter 4 is the FPU
  of src/isa/ppc/fpu.lisp and ldst.lisp (sections and pages cited there):
  the FPSCR (4.2.2), single precision (4.3.5.1), rounding (4.3.6), the
  exceptions (4.4), the instructions (4.6), the estimates and fsel (5.2.1.1,
  5.2.2), the conversion models (appendix A).
- **[PPCISA-B3]** the Book III part of [PPCISA] (`PPC_Vers202_Book3_public.pdf`,
  PDF SHA-256 `c46741bebeb966ce1e3452df62f9a19f1501e1f4e5206ee3a254937ebff0c3b5`,
  the same mirror, 135 pages, PowerISA 2.02 Book III, Operating Environment
  Architecture): the operating environment of src/isa/ppc/oea64.lisp and
  slb.lisp, by section: the LPAR registers (1.7, Figures 2 to 5), the MSR
  (2.2.3, Figure 8), the SPR table (3.3.13, Figures 17 and 18), mtmsrd, mfmsr,
  rfid and hrfid, sc (3.3, 5.5.13), the SLB and its instructions (4.4, 4.11.3.1,
  Figures 21 to 34), the page table and its PTE (4.5, Figures 22 to 24), the
  reference and change bits (4.9), storage protection (4.10, Figures 30 and 31),
  real addressing mode (4.2.6, 4.2.7), the interrupts (5.4, 5.5, Figures 35 and
  36) and the timers (6.2 to 6.4). The RMLS value table (1.7.1) is not in this
  text: slb.lisp refuses it. The program interrupt's SRR1 bits (5.5.9) and the
  DSISR bits (5.5.3) are read from the page layout (pdftotext -layout).
- **[CBEREG]** IBM, Sony, Toshiba. *Cell Broadband Engine Registers*,
  Version 1.51, September 18, 2007 (`CellBE_Registers_v1.51_18SEP2007.pdf`, PDF
  SHA-256 `d40cd73f20389384f7dd865a392612c7ba96b7f47d748f4c985201629ede216d`,
  from the user's local copy in PS3-OpenCLIT). The Cell's MMIO memory map
  (1.3, Table 1-3: BE_MMIO_Base and each unit's offsets), the PPE privilege
  area (Table 2-1: L2, CIU, NCU, BIU registers) and each unit's registers. Its
  SPR facts (HID0 to HID6, TSCR, TTR, CTRL) are read where oea64.lisp cites it.
- **[CBEARCH]** IBM, Sony, Toshiba. *Cell Broadband Engine Architecture*,
  Version 1.02, October 11, 2007 (`CBEA_v1.02_11Oct2007_pub.pdf`, PDF SHA-256
  `01650b0822955b83e214ec4702941fc4ab9f869162cbc73f3560665bfb1e543e`, the
  user's local copy). The Cell's interrupt vectors beyond Book III and the
  PPE's implementation notes. The SPU's channels and the MFC's commands with
  their pages (src/isa/spu/chan.lisp, mfc.lisp) are read from another copy of
  the same version, PDF SHA-256
  `7665c0081a0440a2a94a218c6e46c63537823b15979f542ccbc0f7ab2ede26db`
  (http://cell.scei.co.jp/pdf/CBE_Architecture_v102.pdf, as the Internet
  Archive has it of 2016-03-11).
- **[CBEHB]** IBM, Sony, Toshiba. *Cell Broadband Engine Programming
  Handbook*, Version 1.12, April 3, 2009
  (`CellBE_Handbook_v1.12_3Apr09_pub.pdf`, PDF SHA-256
  `d6d00133ad23da42595738f96f58bfdbc869147ded5a00fed85cbc34f06cd5bc`, the
  user's local copy). The PPE's threads, the units' behaviour.
- **[CELLBOOT]** mas and xorloser, *CellBE Secure Boot Process*, 2011
  (`CellBEBootprocess.pdf`, PDF SHA-256
  `e928f9bdd7807fdad2ab5c70c3354ab91a57718ca1c06f0c22fb69d8b583ba6d`, the
  user's local copy). The PS3's boot chain: lv0ldr in an isolated SPU
  decrypts LV0 to XDR and starts the PPU at 0x100; metldr and lv1ldr then
  load LV1 (src/sys/ps3/hw/boot.lisp).
- **[PSDEVSC]** PS3 Developer wiki, *SC Communication*, revision 75711
  (5 June 2025), https://www.psdevwiki.com/ps3/index.php?title=SC_Communication&oldid=75711,
  GNU FDL 1.2. Read from the user's saved copy (`wiki.tar.gz`, SHA-256
  `955b2aea36f0e0ebb365c3e5da3bdf3fd2fc2f192b7da7376f6cbcd13dcf56dd`, kept
  local). Syscon's mailbox at 0x240_0008_0000 (its offsets and counters), the
  packet header, the service numbers (src/sys/ps3/hw/sc.lisp). Facts only: no
  text or code is copied.
- **[PSDEVFL]** PS3 Developer wiki, *Flash* (revision 67159) and its subpages
  *Flash Format* (49903), *0FACE0FF DEADBEEF* (25115), *Flashregion Table*
  (25126), *ROS* (54247), *0FACE0FF DEADFACE* (78659), *asecure loader*
  (78671), *Encrypted Individual Data - eEID* (78133), and *CoreOS* (44909),
  https://www.psdevwiki.com/ps3/, GNU FDL 1.2.
  Read from the user's saved copy (`wiki.tar.gz`, SHA-256
  `6fc8c3f494e78892e7ce9c8a5cf4cf30ea90556e6c8b3304404902799cb7859d`, kept
  local). The NOR flash's place (Southbridge offset 0x1F00_0000), its CFI dump
  of a JTP-001 console, the NOR layout and the headers of a built image
  (src/sys/ps3/hw/flash.lisp). Facts only: no text or code is copied.
- **[PSDEVHV]** PS3 Developer wiki, *Hypervisor Reverse Engineering*,
  revision 78653, https://www.psdevwiki.com/ps3/, GNU FDL 1.2. Read from the
  same saved copy as [PSDEVFL]. The loaders' addresses in LV1 3.15, metldr's
  address in the two signal notification registers and the loader's in
  SPU_In_Mbox, EID0 at LS 0x3E400 and the revoke list at 0x3F000
  (src/sys/ps3/hw/isolate.lisp). Facts only: no text or code is copied.
- **[PSDEVSC2]** PS3 Developer wiki, *Syscon Firmware* (revision 77743) and
  *Syscon Hardware* (77775), https://www.psdevwiki.com/ps3/, GNU FDL 1.2.
  Read from the same saved copy as [PSDEVFL]. The platform IDs each syscon
  firmware adds, and which boards ship with which syscon
  (src/sys/ps3/hw/sc.lisp). Facts only: no text or code is copied.
- **[PEM64]** IBM. *PowerPC Microprocessor Family: The Programming
  Environments Manual for 64-bit Microprocessors*, Version 3.0, July 15, 2005
  (`pem_64bit_v3.0.2005jul15.pdf`, PDF SHA-256
  `814421029b47410a4d2762c7f39f0a1325640c111110b85f148cb255b297c1dd`, the
  user's local copy). slbia's page (src/isa/ppc/oea64.lisp), where the
  [PPCISA-B3] text has no page for it.
- **[RFC9669]** IETF, *BPF Instruction Set Architecture (ISA), v1.0*,
  RFC 9669, October 2024, sections 3–5. IETF Trust terms.
  https://www.rfc-editor.org/rfc/rfc9669.html
- **[PCAP105]** The Tcpdump Group, *libpcap* 1.10.5,
  commit `bbcbc9174df3298a854daee2b3e666a4b6e5383a`, BSD-3-Clause.
  [pcap/bpf.h](https://github.com/the-tcpdump-group/libpcap/blob/bbcbc9174df3298a854daee2b3e666a4b6e5383a/pcap/bpf.h)
  and [bpf_filter.c](https://github.com/the-tcpdump-group/libpcap/blob/bbcbc9174df3298a854daee2b3e666a4b6e5383a/bpf_filter.c).
  Classic BPF field values, instruction combinations and packet semantics.
- **[BINUTILS]** (MIPS, below) also gives `opcodes/ppc-opc.c`, the PowerPC
  opcode table (GPL-3.0-or-later): the Gekko's paired singles,
  src/isa/ppc/gen/ps.lisp (tools/isagen/ppc.lisp, which compiles the table as it is
  and walks `powerpc_opcodes` and `powerpc_operands`: the entries of
  `PPC_OPCODE_PPCPS`, extended mnemonics left out).
- **[PPC32PEM]** Motorola, IBM. *PowerPC Microprocessor Family: The
  Programming Environments for 32-Bit Microprocessors*, MPCFPE32B/AD Rev. 1,
  1/97 (`MPCFPE32B.pdf` from https://kib.kiev.ua/x86docs/POWER/ISA/, 689
  pages, PDF SHA-256
  `58354914652da87b930b71e2f65e5dd51bd0b08b09fa0d9f1291804e0761497a`). The
  operating environment of a 32-bit PowerPC (src/isa/ppc/oea.lisp): the MSR
  (2.3.1), the time base and the decrementer (2.3.12, 2.3.13), the
  exceptions (6.1, and 6.4.7 program, 6.4.8 FP unavailable, 6.4.9
  decrementer, 6.4.10 system call), block address translation (7.4).
- **[AVPEM]** Freescale Semiconductor. *AltiVec Technology Programming
  Environments Manual* (ALTIVECPEM), Rev. 3, 04/2006 (`ALTIVECPEM.pdf` from
  https://www.nxp.com/docs/en/reference-manual/ALTIVECPEM.pdf, PDF SHA-256
  `c16686d07e509cf059d9d11d7c3c807dea259497fc74d8fced41846f865406cd`). The
  VMX instructions (src/isa/ppc/vmx.lisp); its floating point (3.2: NJ,
  NaNs, the exceptions' results) and each float instruction's page.
- **[CBEPH]** IBM, Sony, Toshiba. *Cell Broadband Engine Programming Handbook*.
  The PPU's Cell-specific behaviour (src/isa/ppc/model/cell.lisp), the SPU
  channels and MFC (src/isa/spu). *Version not pinned.*
- **[SPUISA]** IBM, Sony, Toshiba. *Synergistic Processor Unit Instruction Set
  Architecture*, Version 1.2, January 27, 2007 (`SPU_ISA_v12.pdf`, PDF
  SHA-256 `36b38bc02b0317c1bb1c8500999138cb1ebba2248e4b38a96bca33d896e8e395`,
  as mirrored at http://www.ece.stonybrook.edu/~midor/ESE545/). The SPU's
  instructions (src/isa/spu); section 9 (p. 195-201: the extended-range
  single precision, double precision, the FPSCR) is src/isa/spu/float.lisp.
- **[PPC64ELF]** *64-bit PowerPC ELF Application Binary Interface Supplement*,
  version 1.9. 2004. Function descriptors (OPDs), the TOC, calling convention
  (src/sys/ps3/lv2/abi.lisp).
- **[PPC64ELFV2]** OpenPOWER Foundation. *64-Bit ELF V2 ABI Specification,
  Power Architecture* *(unverified: read from memory; the call's facts used
  here, R12 the entry and the TOC slot at 24(R1), are as Clang 23.1.6
  compiles an indirect call with -mabi=elfv2)*. src/core/abi.lisp's
  ppc64-elfv2.

### Host: x86-64, SPIR-V, Vulkan

- **[SDM]** Intel Corporation. *Intel 64 and IA-32 Architectures Software
  Developer's Manual, Volume 2: Instruction Set Reference*, order number
  325383-093US. PDF SHA-256
  `d137a7887787bbb06c1a8b8bafd51958d8d2e16b4dff987a03226c845cca1516`. Every
  x86-64 form in src/isa/x86/gen (tools/sdmgen; cpmfile `intel-sdm-vol2`),
  and every IA-32 form in src/isa/i386/gen (`sdmgen --mode 32`: the rows
  whose "Compat/Leg Mode" column is Valid). The IA-32 models' features
  (src/isa/i386/model.lisp) quote the instruction pages: BSWAP, CMPXCHG,
  XADD, INVD, INVLPG, WBINVD ("introduced in the Intel486 processor
  family"), CPUID, CMPXCHG8B (CPUID.01H:EDX.CX8), RDTSC (.TSC), RDMSR and
  WRMSR (.MSR), CMOVcc and FCMOVcc (.CMOV), FCOMI/FUCOMI, RDPMC ("introduced
  in the Pentium Pro processor and the Pentium processor with MMX
  technology"), SYSENTER/SYSEXIT (.SEP), FXSAVE/FXRSTOR (.FXSR), and NOP's
  multi-byte form ("CPUID.01H:EAX[Bytes 11:8] = 0110B or 1111B"). The
  x87 forms (src/isa/x86/x87stack.lisp, x87forms.lisp, x87.lisp) are
  the FPU pages' Operation sections and results tables, among them FBLD
  and FBSTP (Table 3-21, the packed BCD indefinite); the MMX forms
  (src/isa/i386/mmx.lisp) the MMX pages and the SSE pages whose rows name
  mm registers; MOV's A0H-A3H rows (moffs8/16/32, its note 3, the
  address-size offset) the MOV page. Vol. 1 (253665) and Vol. 3A (325384)
  are not pinned: the sections the code cites from them (Vol. 1, 8.5.4 and
  8.5.5, the x87's overflow and underflow responses; 9.5.1 and 9.5.2, the
  MMX registers on the x87's and the transitions; Chapter 8's "Approximation
  of Pi" and "Transcendental Instruction Accuracy", which FSIN's and the
  other transcendentals' pages name; Vol. 3A, Table 6-1, the exception
  vectors, whose #MF 16 and #XM 19 the pinned pages name) are marked
  unverified there, and the x87 and MMX facts are checked against the
  host's x87 (tests/isa/i386/x87diff.c).
- **[CLANGAMM]** LLVM Project. Clang 19.1.7 (llvmorg-19.1.7,
  cd708029e0b2), `clang/lib/Headers/ammintrin.h`, as installed at
  /usr/lib/clang/19/include/ammintrin.h on FreeBSD (SHA-256
  `4d5751058e2630a390ce53cbc8d360d794ca71acbf49eb85f177313c884dc2a6`). The doc comments of
  `_mm_extracti_si64`, `_mm_extract_si64`, `_mm_inserti_si64` and
  `_mm_insert_si64`: AMD's SSE4a EXTRQ and INSERTQ (the length at [5:0], 0
  meaning 64; the index; the register forms' [13:8], [69:64] and [77:72]),
  src/isa/x86/sse4a.lisp. And `cpuid.h`'s `bit_SSE4a` (leaf 80000001H
  ECX bit 6; SHA-256
  `3fb4d5ca702529fc11a81defd0d13f8d245e7fec483a728edc243c19a2451275`),
  src/sys/ps5/cpu.lisp. Facts only. Their encodings are [BINUTILS]'s
  `opcodes/i386-opc.tbl` (2.44). AMD's own manual (*AMD64 Architecture
  Programmer's Manual, Volume 4*, publication 26568) was not reachable; the
  upper quadword, which the header calls undefined, is marked unverified.
- **[AGNER]** Agner Fog. *Instruction tables: Lists of instruction
  latencies, throughputs and micro-operation breakdowns for Intel, AMD, and
  VIA CPUs*, last updated 2025-09-20,
  https://www.agner.org/optimize/instruction_tables.pdf, PDF SHA-256
  `6b9b58d1177884f9dcb5b88fbb4ac43135565a4295e76101464d1a5d286fe25a`
  (cpmfile `agner-instruction-tables`). The IA-32 cost models
  src/isa/i386/cost/p5.lisp ("Intel Pentium and Pentium MMX", pages
  178-180: clocks and U/V pairability, MMX's on page 180) and p6.lisp
  ("Intel Pentium II and Pentium III", pages 182-185: uops per port,
  latency, reciprocal throughput, the integer MMX instructions on page
  185); pentm.lisp ("Intel Pentium M, Core Solo and Core Duo", pages
  189-196), netburst.lisp ("Intel Pentium 4", pages 382-389), prescott.lisp
  ("Intel Pentium 4 w. EM64T (Prescott)", pages 392-400) and merom.lisp
  ("Intel Core 2 (Merom, 65nm)", pages 199-207). The x86-64 cost models
  src/isa/x86/cost/core2.lisp (Merom, pages 199-209) and nocona.lisp
  (Prescott, pages 392-402), written by hand from the same tables. The
  latencies of LDMXCSR and STMXCSR in tools/costgen's own rows (Zen 3
  page 124, Zen 4 page 140, Skylake page 309, Skylake-X page 328, Ice
  Lake page 380) and their rows in core2.lisp (Merom, page 209) and
  nocona.lisp (Prescott, page 402).
- **[AGNERMA]** Agner Fog. *The microarchitecture of Intel, AMD and VIA
  CPUs: An optimization guide for assembly programmers and compiler makers*,
  last updated 2026-05-23, https://www.agner.org/optimize/microarchitecture.pdf,
  PDF SHA-256
  `75bcd395680df4742a3e7200a61525400bc98ca4927cad50cd17dadc7273df5e`
  (cpmfile `agner-microarchitecture`). The machines of the IA-32 cost
  models' simulated blocks: the P5's U and V pipes and their pairing (4.1,
  4.5) in src/isa/i386/cost/p5.lisp, the P6's register alias table, reorder
  buffer and reservation station (6.4, 6.6) in p6.lisp.
- **[UOPSINFO]** Andreas Abel and Jan Reineke. uops.info: the measured
  latency, throughput and port usage of x86 instructions,
  https://uops.info/instructions.xml, Last-Modified 2026-03-29, SHA-256
  `e5e702caaf04c4fc1f75192a9bbe4d8554b3e174f7933a14d124cc33ca677ab3`
  (142716664 bytes, read 2026-12-13). Read for numbers only; the file states
  no licence. The uops, the reciprocal throughput (TP_unrolled) and the
  ports of LDMXCSR (M32) and STMXCSR (M32) on SKL, SKX, ADL-P, ZEN+, ZEN2,
  ZEN3 and ZEN4: tools/costgen's own rows (own_classes[]).
- **[I486PRM]** Intel Corporation. *Intel486 Microprocessor Family
  Programmer's Reference Manual*, 1992, as scanned by bitsavers
  (`components/intel/80486/1992_Intel_486_Programmers_Reference_Manual.pdf`),
  PDF SHA-256
  `d86207aaebd9b10464f2058efc61559e6141d3b072db100e89bfe17c8187e143`
  (cpmfile `intel-i486-prm`). The IA-32 cost model
  src/isa/i386/cost/i486.lisp: Table 10.1 "Intel486 Microprocessor Integer
  Clock Count Summary" (appendix E) and the clocks of the chapter 26
  instruction pages.
- **[HOTSPOT]** OpenJDK, tag `jdk-17-ga`,
  `src/hotspot/cpu/x86/stubGenerator_x86_32.cpp` lines 3870-3876: the JVM's
  strict double multiply and divide on the x87 scale an operand by 2^-15360
  and the result by 2^+15360 (`_fpu_subnormal_bias1`, `_fpu_subnormal_bias2`),
  so that a subnormal result is rounded once. The evidence for the x87
  sequences of an IEEE double product and quotient (docs/handoffs/i386.md).
- **[FIGUEROA95]** S. A. Figueroa. "When is double rounding innocuous?",
  *ACM SIGNUM Newsletter* 30(3), 1995, doi:10.1145/221332.221334: a single's
  + - * / and square root computed at 53 bits and rounded again to 24 give
  the single's result; the evidence that a single-precision operation on the
  x87 at 53-bit precision needs no fix-up (as ~/optn64's docs/cpu.md says).
- **[DEX039]** Android Open Source Project, DEX version 039,
  [Dalvik bytecode](https://source.android.com/docs/core/runtime/dalvik-bytecode)
  and [Instruction formats](https://source.android.com/docs/core/runtime/instruction-formats),
  editions of 2026-10-09. Apache-2.0. Instruction facts only.
- **[DEXFMT]** Android Open Source Project,
  [Dalvik executable format](https://source.android.com/docs/core/runtime/dex-format),
  edition of 2026-12-14. Apache-2.0. Type, field and method descriptors and the
  access flags; facts only (tools/dexpar, src/os/android/java,
  src/os/android/defjava.lisp).
- **[DEXLIB2]** Google Inc. and dexlib2 contributors. *smali* v2.5.2,
  [Opcode.java](https://github.com/JesusFreke/smali/blob/cbd41d36ccde221ccc4ec2aa0c15ca2fa4491a62/dexlib2/src/main/java/org/jf/dexlib2/Opcode.java),
  BSD-3-Clause. Opcode numbers, names, reference kinds and formats.
- **[SPIRV]** The Khronos Group. *SPIR-V* machine-readable grammars, from
  KhronosGroup/SPIRV-Headers commit `496543121ce6419f23d6fa5d7194ba66c36212d2`
  (core grammar, and `extinst.glsl.std.450.grammar.json` version 100
  revision 2). src/isa/spirv/gen (tools/isagen/spirv.lisp; cpmfile `spirv-headers`).
- **[SPVSEM]** The Khronos Group. *SPIR-V Specification*, unified version 1.6,
  revision 8, https://registry.khronos.org/SPIR-V/specs/unified1/SPIRV.html
  (CC-BY-4.0). Core instruction semantics, execution model, control flow, group
  and image operations, pipes, device-side enqueue and memory semantics for
  src/isa/spirv/{math,env,module,group,image,device}.lisp and
  tests/isa/spirv/ref.lisp.
- **[SPVEXT]** The Khronos Group. *SPIRV-Registry*,
  https://github.com/KhronosGroup/SPIRV-Registry, commit
  `e33684300eca3d028c6d5aeaff78f9ed75434eb3`. Extension instruction
  specifications (`KHR`, `EXT`, `NV`, `AMD`/`AMDX`, `ARM`, `INTEL`, `ALTERA`,
  `QCOM`, `VALVE`), including ray query and hit objects, cooperative matrices
  and vectors, subgroup block I/O, arbitrary-precision float and fixed-point
  arithmetic, ternary bitwise functions, mixed-precision dot products and
  `SPV_INTEL_device_side_avc_motion_estimation` for
  src/isa/spirv/{math,env,module,group,image,device,coop,ray,vendor,avc}.lisp
  and tests/isa/spirv/ref.lisp.
- **[VKXML]** The Khronos Group. Vulkan API registry `registry/vk.xml`, from
  KhronosGroup/Vulkan-Headers tag `v1.4.367`. src/isa/vk/gen (tools/isagen/vk.lisp;
  cpmfile `vulkan-headers`).
- **[VKPROF]** The Khronos Group / LunarG. *Vulkan-Profiles*, profile
  `profiles/LunarG/VP_LUNARG_minimum_requirements.json`, tag
  `vulkan-sdk-1.4.363.0`. The spec's required limits and features in
  src/isa/vk/gen/limits.lisp (tools/isagen/vklimits.cmake; cpmfile
  `vulkan-profiles`).
- **[VKPROF-BASE]** The Khronos Group / Google. *Vulkan-Profiles*, tag
  `vulkan-sdk-1.4.363.0` (the tag of [VKPROF]), `profiles/VP_KHR_roadmap_2022.json`
  (VP_KHR_roadmap_2022, Vulkan 1.3.204), `profiles/VP_ANDROID_15_minimums.json`
  (Vulkan 1.3.273) and `profiles/VP_ANDROID_baseline_2022.json` (Vulkan
  1.1.106), Apache-2.0, copied unchanged into src/isa/vk/profiles (SHA-256
  there): the GPU baselines vk-1.3-desktop and vk-1.3-mobile
  (docs/build-models.md, cmake/vkdevice.cmake MODE=profile).
- **[X86PSABI]** H.J. Lu, M. Matz, J. Hubicka, A. Jaeger, M. Mitchell (eds.).
  *System V Application Binary Interface, AMD64 Architecture Processor
  Supplement (With LP64 and ILP32 Programming Models)*, revision history to
  1.0, https://gitlab.com/x86-psABIs/x86-64-ABI, commit
  `e1ce098331da5dbd66e1ffc74162380bcc213236` (master, read 2026-12-09):
  `x86-64-ABI/low-level-sys-info.tex`, chapter "Low Level System
  Information", section "Machine Interface", table "Micro-Architecture
  Levels" (the baseline, x86-64-v2, -v3, -v4 and their CPUID features,
  cumulative). The levels of XSPE_CPU_MODEL (cmake/buildmodel.cmake,
  docs/build-models.md). The editors' names are *(unverified)*: the commit's
  `abi.tex` was read for the title only.
  Also, for src/isa/x86/frame.lisp: the DWARF register numbers of x86-64
  (0 RAX, 1 RDX, 2 RCX, 3 RBX, 4 RSI, 5 RDI, 6 RBP, 7 RSP, 8-15 R8-R15, 16
  the return address) and the red zone (128 bytes below RSP that a function
  may use without moving it, which no signal or interrupt handler
  changes). *These two from memory (unverified at that commit); the
  register numbers agree with llvm-dwarfdump 19.1.7's names for
  tests/isa/x86/frame.s.*
  Also chapter "Low Level System Information", "Function Calling Sequence"
  (the registers' uses: the integer arguments RDI RSI RDX RCX R8 R9, the
  float ones XMM0-7, the results RAX RDX and XMM0 XMM1, RBX RBP R12-R15 kept
  by a callee, RSP 16-aligned at a call): src/core/abi.lisp's
  `sysv-x86-64`, which the PS4/PS5 HLE and the x86-64 host's register map
  read. *From memory, as the numbers above.*
- **[I386PSABI]** H.J. Lu, M. Matz, J. Hubicka, A. Jaeger, M. Mitchell (eds.).
  *System V Application Binary Interface, Intel386 Architecture Processor
  Supplement*, version 1.1, https://gitlab.com/x86-psABIs/i386-ABI, chapter
  2, "Function Calling Sequence": the arguments on the stack, the results in
  EAX (and EDX), EBX EBP ESI EDI kept by a callee, the stack 16-aligned at a
  call; src/core/abi.lisp's `sysv-i386`, the IA-32 host's convention
  (src/rec/regmap.lisp). *From memory (unverified at a commit).*
- **[OPENGPUDOC]** NVIDIA. *open-gpu-doc*, the documentation NVIDIA
  publishes of its GPUs, https://github.com/NVIDIA/open-gpu-doc, commit
  `9fdf5c4062007929d9f4e6cbad9c9771fe61b880` (2026-06-10). MIT licence
  (`LICENSE.md`; each class header carries its own copyright line and the
  same notice). The class headers of the Switch's GPU (GM20B), as NVIDIA's
  sw_header.pl writes them: `classes/3d/clb197.h` (MAXWELL_B),
  `classes/compute/clb1c0.h` (MAXWELL_COMPUTE_B),
  `classes/inline-to-memory/cla140.h` (KEPLER_INLINE_TO_MEMORY_B),
  `classes/twod/cl902d.h` (FERMI_TWOD_A) and `classes/dma-copy/clb0b5.h`
  (MAXWELL_DMA_COPY_A): each method's offset, its array strides, its
  fields and their named values, in src/dev/gpu/nvgpu/gen/methods.lisp;
  `classes/3d/clb197tex.h` (the texture header's
  TEXHEAD_BL_COMPONENTS_SIZES) and `clb197.h`'s SET_COLOR_TARGET_FORMAT
  and SET_ZT_FORMAT values: the formats, in
  src/dev/gpu/nvgpu/gen/formats.lisp (tools/isagen/mx.lisp; cpmfile `open-gpu-doc`,
  fetched only with XSPE_REGEN). `classes/3d/cla097sph.h`: the shader
  program header's type 1 (SPHV3T1_) and type 2 (SPHV3T2_) fields, and
  `classes/3d/clc797sph.h` (file SHA-256
  `06133cfa73ea27ab72129a804b054f2bad9b9706a1e679a43e8fd46c870e090b`,
  "Copyright (c) 2003-2021 NVIDIA CORPORATION & AFFILIATES", MIT) those of
  version 4 (SPHV4T1_, SPHV4T2_: SM73 and later, the Switch 2's SM86), in
  src/dev/gpu/nvgpu/gen/sph.lisp (tools/isagen/mx.lisp `--sph`); and
  `Shader-Program-Header/Shader-Program-Header.html`, the header's
  structure (Tables 8 on: the IMAP and OMAP parts in order) and its
  fields' meaning, for src/dev/gpu/nvgpu/sph.lisp.
  The class headers of the Switch 2's GPU (the GA10F, an Ampere; the
  model ga10f, src/dev/gpu/nvgpu/model/ga10f.lisp): `classes/3d/clc797.h`
  (AMPERE_B), `classes/compute/clc7c0.h` (AMPERE_COMPUTE_B),
  `classes/inline-to-memory/cla140.h`, `classes/twod/cl902d.h` and
  `classes/dma-copy/clc7b5.h` (AMPERE_DMA_COPY_B), in
  src/dev/gpu/nvgpu/gen/ga10f.lisp (tools/isagen/mx.lisp `--model ga10f`);
  `classes/compute/clc7c0qmd.h`: the launch descriptor version 3.0
  (NVC7C0_QMDV03_00_), in src/dev/gpu/nvgpu/gen/qmd3.lisp (tools/isagen/mx.lisp
  `--qmd --model ga10f`); `classes/host/clc76f.h` (AMPERE_CHANNEL_GPFIFO_B):
  the GPFIFO class number 0xC76F that the model names. For shared host
  NVRM QMD v3.00 builders (`src/hostisa/nvrm/qmd3.lisp`):
  `classes/compute/clc7c0qmd.h` (`NVC7C0_QMDV03_00_`, Ampere `0xC7C0`),
  `classes/compute/clc9c0.h` (`ADA_COMPUTE_A`, `0xC9C0`), and
  `classes/compute/clc9c0qmd.h` (`NVC9C0_QMDV03_00_`, Ada `0xC9C0`). For
  Turing (`src/hostisa/nvrm/qmd2.lisp`): `classes/compute/clc5c0qmd.h`
  (SHA-256
  `542956ce8e7570d8f671cbae8e4dfdb885aaee240e4644818d47cec1cbc7f149`,
  `NVC5C0_QMDV02_03_`, the launch descriptor version 2.3 of
  TURING_COMPUTE_A `0xC5C0`: the field bit ranges of the DEFNVRM-QMD :v2
  layout), `classes/compute/clc5c0.h` (SHA-256
  `c716205f0786d1bfdec9f37a8a39bf735363dc2f1f17d3a16809aa87e7c51f2e`:
  SEND_SIGNALING_PCAS_B `0x02BC` with INVALIDATE and SCHEDULE, no
  PCAS2_B) and `classes/compute/clc3c0qmd.h` (SHA-256
  `761286640c931b8cea41e414dc8be5170bc60c50294b2b7b46ec1ed6c3db482b`,
  version 2.2, which has the same bits for each field xspe writes). For
  Pascal (`src/hostisa/nvrm/qmd1.lisp`):
  `classes/compute/clc0c0qmd.h` (SHA-256
  `babcdf57e09043bc5769ad7e8068c97f163a3b9087b169e749ca218d129502e2`,
  `NVC0C0_QMDV02_01_`, the launch descriptor version 2.1 of
  PASCAL_COMPUTE_A `0xC0C0`: the field bit ranges of the DEFNVRM-QMD :v21
  layout; a GTX 1050 refuses the same file's version 1.7) and `classes/compute/clc1c0qmd.h` (SHA-256
  `e271812ed966abe84056512d32973633ceaa876e6acdfa7bb8080c4b058073e7`,
  the same v2.01 fields for PASCAL_COMPUTE_B `0xC1C0`);
  `classes/compute/clc0c0.h` (SHA-256
  `82d0f76e863236379d5cfb9ae8fafc37cb73b0059fdebb4afb3b18d40b88b319`,
  `PASCAL_COMPUTE_A`) and `clc1c0.h` (SHA-256
  `0d234edd90843da39448178e0613508a9832ac50bb70c16138d9d171e65fa3f2`,
  `PASCAL_COMPUTE_B`): SEND_PCAS_A `0x02B4`, SEND_SIGNALING_PCAS_B
  `0x02BC` (no PCAS2), SET_SPA_VERSION `0x0310` and
  SET_PROGRAM_REGION_A/B `0x1608`/`0x160C`; `classes/host/clc06f.h`
  (SHA-256
  `cea2a527393a1f0bfbca2078ae6ce3d6bf4aa9e6477593df1f1c94432fa7c45f`,
  PASCAL_CHANNEL_GPFIFO_A `0xC06F` and its 8-byte GPFIFO entry). For the
  host's 3D class (`src/hostisa/nvrm/cls3d.lisp`): `classes/3d/clc097.h`
  (SHA-256
  `c707a28a3f0485482d65d4702358eb6d4ad0067992018b12541f8a08f85ca429`,
  PASCAL_A `0xC097`), `clc197.h` (SHA-256
  `27fc08f102f7369f3c6c11cd0b598575594213a9fea0a6cd49777a4a30c96b0a`,
  PASCAL_B `0xC197`), `clc597.h` (SHA-256
  `4b47ff263696df6377c693088353a5bff366a8e11d5c8cac1825c2333d8ce39d`,
  TURING_A `0xC597`) and `clc997.h` (SHA-256
  `28a7aa21e99c65818b23ba0b61840bd235c0da39944aa43d1bf6bcd6ddd8c9aa`,
  ADA_A `0xC997`): the class numbers, and that each method of the clear
  has the offset, fields and values of `clb197.h` and `clc797.h`.
- **[NVGPU]** NVIDIA. *nvgpu*, the Tegra GPU driver of Linux for Tegra, as
  OE4T keeps it, https://github.com/OE4T/linux-nvgpu, commit
  `7fbefcbf4b39643ab414454e6e4154865b333757` (tag `l4t/l4t-r32.7.6`,
  2023-11-10). MIT licence ("Copyright (c) 2014-2018, NVIDIA CORPORATION",
  in the file). `drivers/gpu/nvgpu/include/nvgpu/hw/gm20b/hw_gmmu_gm20b.h`:
  the GM20B GMMU's PDE (the big and small table's aperture, address and
  volatile bits) and PTE (valid, privilege, read_only, the system address,
  vol, aperture, kind, comptagline, read_disable, write_disable) fields
  and their values, in src/dev/gpu/nvgpu/gen/gmmu.lisp (tools/isagen/mx.lisp
  `--gmmu`; cpmfile `nvgpu`, fetched only with XSPE_REGEN).
  `hw/gm20b/hw_flush_gm20b.h` (SHA-256
  24981ce8478339ba180da7367bf31288fbe1934af281b6e66958f76b784bfdca,
  "Copyright (c) 2014-2017") and `hw/gm20b/hw_fb_gm20b.h`
  (c5cb880de6a9a8edf57d60dca53bc5ed3aff7761cbf535ad5094f27bb13c8a28,
  "Copyright (c) 2014-2018"): the flush registers (7_0000h FB_FLUSH, 7_0004h,
  7_000Ch, 7_0010h; PENDING bit 0, OUTSTANDING bit 1) and MMU_VPR_INFO
  (10_0CD0h, FETCH bit 2), MMU_WPR_INFO (10_0CD4h) and MMU_CTRL (10_0C80h),
  read as facts for src/dev/soc/tegra/gm20b.lisp. For PTOP (gm20b.lisp, its
  values built, not read from a GM20B): `hw/gm20b/hw_top_gm20b.h`
  (364a1870b3e4d5d518f6c267701d1cc73182978211180b436ccd7d90b98337f8: the
  topology registers 2_2430h-2_245Ch, DEVICE_INFO's 64 words and fields),
  `hw/gm20b/hw_mc_gm20b.h`
  (f479cfae84c6b450a8e9fcca95c87dd4ccadad1a6afae6dbbdced405ae609b99:
  MC_ENABLE's PGRAPH 12 and CE2 21), `hw/gm20b/hw_fifo_gm20b.h`
  (de89017598ced7536dbccde80f284c8ad808f2df1df436e905f7822f11ec5e9b: one
  ENG_RUNLIST, one PBDMA_MAP at 2390h), `hw/gk20a/hw_mc_gk20a.h`
  (188c5cdab2a8298b0f7baf612c69494882ffebee89d3a44bb51eaa228863b7b5: the
  GK20A's MC_INTR_0 PGRAPH pending, bit 12), `gk20a/fifo_gk20a.c`
  (3fb228927b7f1a83b46e94ce552725bfcb3a4b515dac9ed766a2d9e51383bd9b,
  "Copyright (c) 2011-2023": gk20a_fifo_init_engine_info, how the table
  is walked, the PBDMA found for a runlist, fault id 1Bh for a copy
  engine on GR's runlist without a DATA word).
- **[GLSL450]** The Khronos Group. *GLSL.std.450*, the extended instruction
  set specification, version 1.00, revision 2 (its grammar is [SPIRV]'s
  `extinst.glsl.std.450.grammar.json`). The semantics of the GLSL.std.450
  instructions in src/isa/spirv/ext450.lisp, the packing functions of
  src/core/shade.lisp (packUnorm4x8 and friends).
- **[GLSL450R17]** The Khronos Group. *GLSL.std.450*, version 1.00,
  revision 17, https://registry.khronos.org/SPIR-V/specs/unified1/GLSL.std.450.html
  (last updated 2026-07-15). The special values of Exp2, Log2, Sin and Cos
  (Log2: "log(Inf) = Inf. log(1.0) = +0. log(±0) = -Inf", NaN for x < 0;
  Exp2(-Inf) = +0; Sin and Cos of ±Inf NaN), and its introduction: "by
  default these special values may be ignored". The guards of those
  instructions in src/isa/spirv/ext450.lisp, the log2-one rule of
  src/isel/spv.lisp.
- **[VKSPEC]** The Khronos Group. *Vulkan 1.4 specification*, Vulkan-Docs tag
  `v1.4.367` (the release of [VKXML]): "Precision and Operation of SPIR-V
  Instructions" (operation precisions in src/isa/spirv/flt.lisp, ext450.lisp)
  and the shader interface rules (src/isa/spirv/shade.lisp). The software
  rasterizer's rules (src/present/swraster.lisp, swshade.lisp): "Drawing
  Commands" (Primitive Topologies), "Fixed-Function Vertex Post-Processing"
  (Primitive Clipping, Coordinate Transformations, Controlling the Viewport),
  "Rasterization" (Multisampling, Polygons, Basic Polygon Rasterization, the
  top-left rule, Polygon Mode; Provoking Vertex; Basic Point Rasterization;
  Bresenham Line Segment Rasterization, Wide Lines and Line Stipple, the
  rasterization mode of VK_EXT_line_rasterization, core since 1.4),
  "Fragment Operations" (Scissor Test, Depth Test, Stencil Test), "The
  Framebuffer" (Blending, Logical Operations, Color Write Mask), "Image
  Operations" (Scale Factor Operation, Level-of-Detail Operation, Wrapping
  Operation, Texel Filtering) and
  "Fundamentals" (Conversion from Floating-Point to Normalized Fixed-Point:
  the tolerance of 1 in tests/present/swgpu.cmake);
  "Synchronization and Cache Control" (what an access needs of the ones before it: src/core/gfx/gpusync.lisp,
  tests/core/gpusync.lisp).
- **[KHDF13]** The Khronos Group. *Khronos Data Format Specification*, version
  1.3.1, 2020 (https://registry.khronos.org/DataFormat/specs/1.3/dataformat.1.3.html):
  "Shared Exponent" (`E5B9G9R9`), "S3TC Compressed Texture Image Formats"
  (BC1, BC2, BC3), "RGTC Compressed Texture Image Formats" (BC4, BC5), "BPTC
  Compressed Texture Image Formats" (BC6H, BC7) and "ASTC Compressed Texture
  Image Formats" (LDR profile, every 2D footprint 4x4 to 12x12, BISE, partition
  selection, colour endpoint modes, weight infill and sRGB decode mode):
  src/lib/texfmt/bc.lisp, src/lib/texfmt/astc.lisp, src/core/texfmt.lisp,
  src/present/texdec.lisp.
- **[ASTC]** Arm Limited. *Adaptive Scalable Texture Compression (ASTC)
  Specification* (KHR_texture_compression_astc_ldr, revision 25, 2016;
  https://registry.khronos.org/OpenGL/extensions/KHR/KHR_texture_compression_astc_ldr.txt):
  the 14 2D footprints (4x4 to 12x12), void-extent validation, LDR profile
  error colour (opaque magenta `#xFFFF00FF`) and HDR partition error handling
  in src/lib/texfmt/astc.lisp.
- **[FLOATCTL]** The Khronos Group. *SPV_KHR_float_controls*, SPIR-V
  extension, revision 4 (the revision the GT 1030's driver reports, [GT1030]).
  The SignedZeroInfNanPreserve execution mode translated RSX programs declare.
- **[SPVFMA]** The Khronos Group. *SPV_KHR_fma*, SPIR-V extension, and
  *VK_KHR_shader_fma*, Vulkan extension (Vulkan-Headers `v1.4.367`):
  OpFmaKHR (capability FMAKHR), "fused multiply add, (Operand 1 * Operand
  2) + Operand 3", which the Vulkan extension says gives correctly rounded
  results, where GLSL.std.450 Fma "is not guaranteed to be a fused
  operation". A device takes it where VkPhysicalDeviceShaderFmaFeaturesKHR's
  shaderFmaFloat32 is true. OpFmaKHR in src/isa/spirv/flt.lisp, the fused
  hosts of src/isel/spv.lisp.
- **[SRGB]** IEC 61966-2-1:1999, *Multimedia systems and equipment – Colour
  measurement and management – Default RGB colour space – sRGB*. The sRGB
  transfer functions of src/core/shade.lisp and the PKG/UPG and texture sRGB
  conversions in src/isel/rsxspvt.lisp.
- **[IEEE754]** IEEE. *IEEE Standard for Floating-Point Arithmetic*, IEEE Std
  754-2019. doi:10.1109/IEEESTD.2019.8766229. The IEEE primitives every float
  semantics is written with (src/core/float.lisp, docs/float.md): the
  operations (5.3-5.7), rounding (4.3), NaNs (6.2), exceptions and tininess
  (7), minimum/maximum (9.6).
- **[BoldoMuller11]** S. Boldo, J.-M. Muller. *Exact and Approximated Error
  of the FMA*, IEEE Transactions on Computers 60(2), 2011, 157-164.
  doi:10.1109/TC.2010.139. ErrFma (Algorithm 4) and its Theorem 2: the exact
  error of a fused multiply-add under bounds on the exponents, which the
  directed-rounding lowering of `ffma` checks (docs/float.md, ctilrt.h); and
  the error whose sign rounds a fused single once (src/core/fmode.lisp).
- **[IEEE754R08]** IEEE. *IEEE Standard for Floating-Point Arithmetic*, IEEE
  Std 754-2008. doi:10.1109/IEEESTD.2008.4610935. minNum and maxNum (5.3.1),
  the primitives `fminnum`/`fmaxnum` (src/core/float.lisp).
- **[PCIIDS]** The PCI ID Repository. *pci.ids*, version 2025.11.04 (the
  hwdata file `/usr/share/hwdata/pci.ids`, SHA-256
  `1781542349b203fcfd86c0c148a14dd88394d7c058ef17619ef952ba20289915`).
  NVIDIA's deviceIDs of the Pascal, Turing, Ampere and Ada chips in
  src/isa/vk/gpus.lisp (a GPU's name there starts with its chip, GP108, GA104M,
  AD102GL...), the RDNA2 APUs' (VanGogh, Sephiroth, Rembrandt, Raphael,
  Mendocino), the GCN5 chips' (Vega 10, 12 and 20, Raven Ridge, Picasso/Raven 2,
  Renoir, Lucienne, Cezanne, Barcelo), and the name each device row carries.
- **[LNXAMDGPU]** Linux v6.18, `drivers/gpu/drm/amd/amdgpu/amdgpu_drv.c`
  (SHA-256 `7ee2fe3b3c08045ae0e0c2603fed1043adfd77a9ed4471b7287270edca9e5364`):
  the PCI table that gives each AMD deviceID its chip, CHIP_SIENNA_CICHLID
  (NAVI21), CHIP_NAVY_FLOUNDER (NAVI22), CHIP_DIMGREY_CAVEFISH (NAVI23),
  CHIP_BEIGE_GOBY (NAVI24), CHIP_YELLOW_CARP (REMBRANDT): src/isa/vk/gpus.lisp's
  RDNA2 rows. Where pci.ids names 0x73e2 otherwise, this table wins.
- **[LNXAMDGPU-UAPI]** Linux 7.1 (`linux-api-headers 1:7.1-1`, MIT),
  `/usr/include/drm/amdgpu_drm.h` (SHA-256
  `182c9b617c40b5c86a8cb7fb6f053929b6d547cafc6376e15cc08c68162aa1bd`) and
  `/usr/include/drm/drm.h` (SHA-256
  `f9eadbfa0f9e1aeacc27f5c931ca3bd7b46974dbad817cd02fe601ccb5cdf08d`): the DRM
  and amdgpu ioctl numbers, argument struct layouts, memory domains, VM flags,
  CS chunks and syncobj waits of `src/isa/rdna/kmd.lisp`, checked against both
  headers by `rdna_kmd_layout`.
- **[MESADEV]** Mesa 26.2.6 (tag `mesa-26.2.6`): `src/amd/common/amd_family.h`
  (SHA-256 `96a987f4c6f38e3c413070884b0ba0617233eaff7216e9ec8da51dac7bef287a`),
  the AMD chips by graphics level, GFX9 (VEGA10 to RENOIR) and RDNA 1 to 4,
  and their former names;
  `src/amd/vulkan/radv_physical_device.c` (SHA-256
  `1488bd83891e16f987f4346f91d9b483cce73669e4c57c5b4a349210084f2ff9`), RADV's
  device name `"%s (RADV %s%s)"` with the chip's family name;
  `src/nouveau/vulkan/nvk_physical_device.c` (SHA-256
  `14f438da36d8804fdfa67d17a5b7e9e5cf2e06a5535b893bd2f2d4a720f8ee48`), NVK's
  `"%s (NVK %s)"` with the chipset's. The chips, families and drivers of
  src/isa/vk/gpus.lisp.
- **[MESAPCI]** Mesa 26.2.6 (tag `mesa-26.2.6`): `include/pci_ids/iris_pci_ids.h`, Intel's GPUs by deviceID with
  their codename and name (`CHIPSET(0x1616, bdw_gt2, "BDW GT2", "Intel(R) HD Graphics 5500")`,
  `CHIPSET(0x5921, kbl_gt2, "KBL GT2F", "Intel(R) HD Graphics 620")`,
  `CHIPSET(0xa780, rpl, "RPL-S", "Intel(R) Graphics")`), and `src/intel/dev/intel_device_info.c`, each
  codename's graphics version (`.ver` 8 for BDW, 9 for KBL, 12 for RPL): src/isa/vk/gpus.lisp's Intel rows. The same two files
  of 26.3.1 give src/isa/i915's models their devices ([MESAINTEL]).
- **[MESAFD]** Mesa 26.2.6 (tag `mesa-26.2.6`): `src/freedreno/common/freedreno_devices.py`, the Adreno GPUs by
  chip id and generation (the 610 as GPUId 610, CHIP.A6XX; the 830 as chip id 0x44050001 from KGSL, CHIP.A8XX), and
  `src/freedreno/vulkan/tu_device.cc`, Turnip's deviceID (the chip id) and its device name
  `"Turnip Adreno (TM) %s"`: src/isa/vk/gpus.lisp's Qualcomm rows.
- **[LIBDRMIDS]** libdrm 2.4.134, `data/amdgpu.ids` (file version 1.0.0,
  SHA-256 `ffd2a8f1bfa755f4d90f537b4969fc4676f116e5af051ce2f18ef93a96d8beb6`):
  the names RADV gives AMD's devices; 1435 revision AE is "AMD Custom GPU 0932",
  163F "AMD Custom GPU 0405", the Steam Deck's (src/isa/vk/gpus.lisp's names).

### Web platform (WebAssembly, WebGPU, WGSL, WASI)

- **[WASM2]** W3C, *WebAssembly Core Specification 2.0*, Candidate
  Recommendation Draft, 11 December 2026, W3C Software and Document
  Licence. The binary format, validation, execution and numerics of a
  core module, with fixed-width SIMD and bulk memory (src/isa/wasm).
  https://www.w3.org/TR/2026/CRD-wasm-core-2-20261211/
- **[WASM3]** W3C, *WebAssembly Core Specification 3.0*, SpecTec
  sections 4.2–4.3, 5.1–5.3 and 6.3, W3C Software and Document Licence.
  https://github.com/WebAssembly/spec/tree/c92c47aa986f7e88a1bf355a17aaeeaa401f23ca/specification/wasm-3.0
- **[WASMTH]** WebAssembly Community Group, *Threads proposal*, binary
  instruction table and atomic operations. The repository licence
  lists no separate terms for proposals. Only encoding facts are used.
  https://github.com/WebAssembly/threads/blob/cc535ada1aa21cfaa3cabf3ac73b89acef78a0a0/proposals/threads/Overview.md
- **[WASMSIMD]** WebAssembly Community Group, *Fixed-width SIMD
  proposal*, commit `a78b98a6899c9e91a13095e560767af6e99d98fd`
  (2021-11-16),
  https://github.com/WebAssembly/simd/tree/a78b98a6899c9e91a13095e560767af6e99d98fd:
  the `v128` type, the lane operations and the shuffles
  (src/isa/wasm/simd.lisp). The document's text is the W3C Software and
  Document Notice and Licence (interpreter/ and test/ are Apache-2.0,
  papers/ CC-BY-4.0).
- **[WASMRELAX]** WebAssembly Community Group, *Relaxed SIMD proposal*,
  commit `c3f9359af2cd607cc46b0a3274f90ea52543a2f2` (2024-07-18),
  https://github.com/WebAssembly/relaxed-simd/tree/c3f9359af2cd607cc46b0a3274f90ea52543a2f2:
  the relaxed operations and the choices that the specification leaves
  to the implementation (src/isa/wasm/simd.lisp makes them
  deterministic). The document's text is the W3C Software and Document
  Notice and Licence (interpreter/ and test/ are Apache-2.0, papers/
  CC-BY-4.0).
- **[WASMTAIL]** WebAssembly Community Group, *Tail call proposal*,
  commit `a6003d06aefef41e20a3e36fe2e500062555c895` (2025-03-03),
  https://github.com/WebAssembly/tail-call/tree/a6003d06aefef41e20a3e36fe2e500062555c895:
  `return_call` and `return_call_indirect`, for block chaining with no
  JavaScript trampoline. The document's text is the W3C Software and
  Document Notice and Licence (interpreter/ and test/ are Apache-2.0,
  papers/ CC-BY-4.0).
- **[WASMBULK]** WebAssembly Community Group, *Bulk memory operations
  proposal*, commit `dcaa1b6791401c29b67e8cd7929ec80949f1f849`
  (2021-03-31),
  https://github.com/WebAssembly/bulk-memory-operations/tree/dcaa1b6791401c29b67e8cd7929ec80949f1f849:
  `memory.copy`, `memory.fill`, `memory.init`, `data.drop` and the table
  and element forms. The document's text is the W3C Software and Document
  Notice and Licence (interpreter/ and test/ are Apache-2.0, papers/
  CC-BY-4.0).
- **[WASMMULTI]** WebAssembly Community Group, *Multiple memories
  proposal*, commit `cf8b5aa27257311b8eac80ae83f4ba22ee308064`
  (2024-09-04),
  https://github.com/WebAssembly/multi-memory/tree/cf8b5aa27257311b8eac80ae83f4ba22ee308064:
  several memories in one module and the memory index of each access.
  The document's text is the W3C Software and Document Notice and
  Licence (interpreter/ and test/ are Apache-2.0, papers/ CC-BY-4.0).
- **[WASMMEM64]** WebAssembly Community Group, *Memory64 proposal*,
  commit `9003cd5e24e53b84cd9027ea3dd7ae57159a6db1` (2025-01-15),
  https://github.com/WebAssembly/memory64/tree/9003cd5e24e53b84cd9027ea3dd7ae57159a6db1:
  64-bit memory sizes and addresses. The document's text is the W3C
  Software and Document Notice and Licence (interpreter/ and test/ are
  Apache-2.0, papers/ CC-BY-4.0).
- **[WEBGPU]** W3C, *WebGPU*, Candidate Recommendation
  Draft, 16 November 2026,
  https://www.w3.org/TR/2026/CRD-webgpu-20261116/, W3C Software and
  Document Licence. The API that the web target follows: command
  encoding, render and compute passes, bind groups, render bundles,
  buffer mapping, limits and features.
- **[WGSL]** W3C, *WebGPU Shading Language*, Candidate Recommendation
  Draft, 28 November 2026,
  https://www.w3.org/TR/2026/CRD-WGSL-20261128/, W3C Software and
  Document Licence. The shader language that the web target emits: the
  types (6), the uniformity analysis (15.2), the floating point
  evaluation (15.7), `@invariant` (12.10), the subgroups (15.5) and the
  extension enables (4.1).
- **[HTML]** WHATWG, *HTML Standard*, https://html.spec.whatwg.org/,
  commit `f63f8faa86838bae5fc2cc168a12023c89733354` (2026-12-14),
  CC-BY-4.0 (its notice). The cross-origin opener policy
  (`#cross-origin-opener-policies`), the cross-origin embedder policy
  (`#coep`) and `SharedArrayBuffer` (`#sharedarraybuffer`).
- **[WEBGPUHEADERS]** webgpu-native, *webgpu.h*,
  https://github.com/webgpu-native/webgpu-headers, BSD-3-Clause
  (`LICENSE`), commit
  `a1dc77409bb2b8bd80540cbf4b8db219e123e909` (2026-09-29, the tip of
  `main`: the repository has no tag). The C ABI for a WebGPU resolute:
  structures, enums, callbacks and function pointers. Its layout is
  checked for wasm32 (ILP32) and native (LP64).
- **[WASI]** WebAssembly Community Group, *WASI 0.3*, tag `v0.3.3`,
  commit `b21c0a17b777e13af68e2a34dd4e3b4ec4523b3e` (2026-12-08),
  https://github.com/WebAssembly/WASI/tree/v0.3.3, W3C Community
  Contributor License Agreement (`LICENSE.md`). The capability-based host
  interface for a WASM machine: no ambient authority, and each
  capability granted at instantiation. The security model is at
  https://wasi.dev/security (read 2026-12-14).

### Host: DXIL (src/isa/dxil)

- **[DXILSPEC]** Microsoft. *DirectX Intermediate Language (DXIL)
  Specification* (`docs/DXIL.rst`) and *DXIL Constants / OpCode Tables*
  (`include/dxc/DXIL/DxilConstants.h`, `utils/hct/hctdb.py`) from Microsoft
  DirectXShaderCompiler (`dxcompiler.dll` `1.9.0.5180`, commit `e35541826`,
  shipped in Vulkan SDK `1.4.341.1`), together with Windows SDK `10.0.26100.0`
  `dxil.dll` (`IDxcValidator`): DXIL SM 6.0+ compute shader module layout,
  `dx.op.*` opcodes (`0..255`), resource metadata, `SFI0`/`PSV0`/`DXIL` DXBC
  container parts, and IEEE float ULP rules (`src/isa/dxil/`).
- **[LLVM37BC]** LLVM Project. *LLVM 3.7 Bitcode File Format*
  (`docs/BitCodeFormat.rst`, `include/llvm/Bitcode/LLVMBitCodes.h`,
  `include/llvm/IR/InstrTypes.h`, DXIL's pinned LLVM 3.7 IR encoding):
  bitstream block IDs, VBR6/zigzag integers, unabbreviated record codes,
  binary/cast/cmp2/vselect/extractval/call encodings, and type/constant/metadata
  block structure (`src/isa/dxil/gen/ops.lisp`, `src/isa/dxil/emit.lisp`).

### Host: Metal (src/isa/mtl)

- **[MTLSDK]** Apple Inc. *Metal.framework and QuartzCore.framework SDK
  Headers*, macOS SDK `27.2` (build `26B118`),
  `System/Library/Frameworks/Metal.framework/Headers/` and
  `QuartzCore.framework/Headers/`: enums, bitmasks, value structs,
  descriptor classes, and protocol selectors extracted by
  `tools/mtlgen/mtlgen.c` into
  `src/isa/mtl/gen/{enums,types,structs,cmds}.lisp`, probed at configure
  time by `cmake/mtldevice.m` (`cmake/mtllimits.cmake`), and implemented by
  `tools/ctil/resolute/metal/` (`MTLDevice.h`, `MTLLibrary.h`,
  `MTLResource.h`, `MTLCommandBuffer.h`, `MTLResidencySet.h`,
  `MTLBinaryArchive.h`, `MTLCaptureManager.h`, `MTL4CommandQueue.h`,
  `MTL4CommandAllocator.h`, `MTL4CommandBuffer.h`, `MTL4CommandEncoder.h`,
  `MTL4Compiler.h`, `MTL4ComputePipeline.h`, `MTL4LibraryFunctionDescriptor.h`,
  `MTL4ArgumentTable.h`, `MTL4ComputeCommandEncoder.h`,
  `MTL4RenderCommandEncoder.h`, `MTL4RenderPass.h`,
  `MTL4CommitFeedback.h`, `QuartzCore/CAMetalLayer.h`).
- **[MTLFST]** Apple Inc. *Metal Feature Set Tables*, 23 October 2026
  (`Metal-Feature-Set-Tables.pdf` from
  https://developer.apple.com/metal/Metal-Feature-Set-Tables.pdf, PDF
  SHA-256
  `9480a8c27a94e9b5b3d164fe6b96f1739fef8730da8c4b6003d1e7fa826e5fce`):
  `Apple7` through `Apple11` Metal 4 limits, features, and pixel format
  capabilities (`tools/mtlgen/limits.cmake`, `src/isa/mtl/gen/limits.lisp`,
  `src/isa/mtl/gen/formats.lisp`, `src/isa/mtl/model/apple*.lisp`).
  Footnote 1: `Apple7` is the Metal 4 baseline. Pages 11-15: no
  `Depth24Unorm_Stencil8` on Apple GPUs.
- **[MTLVAL]** Apple Inc. `MetalValidation(1)` manual page, Darwin (dated
  `05/03/20`, shipped with macOS `27.2.1` build `26B131` and macOS SDK
  `27.2` build `26B118`, `man MetalValidation`). API validation
  (`MTL_DEBUG_LAYER*`: `ERROR_MODE`, `WARNING_MODE`,
  `VALIDATE_LOAD_ACTIONS`, `VALIDATE_STORE_ACTIONS`,
  `VALIDATE_UNRETAINED_RESOURCES` bitfield `0x1`/`0x2`/`0x4`) and GPU shader
  validation (`MTL_SHADER_VALIDATION*`), their failure modes, and the
  requirement to set every variable before `MTLDevice` creation
  (`tools/ctil/resolute/metal/metal.m`, `tests/isa/mtl/resolute.cmake`).
- **[MTLTBDR]** Apple Inc. *Tailor Your Apps for Apple GPUs and Tile-Based
  Deferred Rendering*
  (https://developer.apple.com/documentation/metal/tailor_your_apps_for_apple_gpus_and_tile_based_deferred_rendering)
  and *Understanding the Metal 4 Core API*
  (https://developer.apple.com/documentation/metal/understanding_the_metal_4_core_api),
  read 2026-12-04 (online developer documentation, API surfaces
  cross-checked against `[MTLSDK]` and `[MTLFST]`): `MTLStorageModePrivate`
  lossless compression, `MTLStorageModeMemoryless` transient depth/MSAA
  attachments, `MTLStorageModeShared` unified memory, and Metal 4 command
  allocators, argument tables, and residency sets
  (`tools/ctil/resolute/metal/{metal.m,present.m}`).
- **[MTLPROF]** Apple Inc. *Monitoring Your Metal App's Graphics
  Performance*
  (https://developer.apple.com/documentation/metal/monitoring_your_metal_app_s_graphics_performance)
  and Xcode Metal Debugger (`MTLCaptureManager`, macOS SDK `27.2`, read
  2026-12-04): `MTL_CAPTURE_ENABLED`, `MTLCaptureDescriptor`, and
  `MTLCaptureDestinationGPUTraceDocument` for programmatic `.gputrace`
  capture via `--mtl-capture` (`tools/ctil/resolute/metal/present.m`,
  `tests/isa/mtl/resolute.cmake`).

### Host: Metal IR (src/isa/air)

- **[AIRSPEC]** Apple Inc. *Metal Shading Language Specification*,
  Version 4.0 (2025/2026,
  https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)
  and Apple Metal Toolchain `27.2.47.0` (`Apple metal version 32023.922
  (metalfe-32023.922.4)`, target `air64_v29-apple-macosx27.2.0`, AIR `2.9`,
  `MTLB` metallib container `1.2.9`, inspected with `metal-readobj` and
  `metal-objdump -ml --disassemble` (both Apple LLVM `32023.922.4`) from
  that Metal Toolchain, and `llvm-dis` from Homebrew LLVM `23.1.6`):
  address spaces (`0`
  thread, `1` device, `2` constant, `3` threadgroup), `air.*` intrinsics
  (math, bitops, texture `sample`/`read`/`gather`, quad/SIMD derivatives
  `air.dfdx`/`air.dfdy`, `air.wg.barrier`/`air.simdgroup.barrier`), stage
  metadata (`!air.vertex`, `!air.fragment`, `!air.kernel`,
  `!air.position` with `air.invariant`, `!air.render_target` for
  `[[color(n)]]` programmable blending, `!air.compile_options`
  `air.compile.fast_math_disable`, `air.compile.denorms_disable`,
  `air.compile.framebuffer_fetch_enable`), and the `MTLB` section tags
  (`NAME`, `TYPE`, `HASH`, `MDSZ`, `OFFT`, `VERS`, `ENDT`) with SHA-256
  over the `0x0B17C0DE`-wrapped bitcode module. Measured on Apple M5
  (`applegpu_g17g`, macOS `27.2.1`) under `-fno-fast-math
  -ffp-contract=off` (`air.compile.fast_math_disable`, FMF `0`): `f32`
  preserves NaNs, infinities, signed zeros, and non-contracted
  `a * b + c`, while `f32` subnormals flush to zero even when
  `air.compile.denorms_disable` is omitted and `f16` subnormals are
  preserved (`src/isa/air/`).
- **[LLVMBC]** LLVM Project. *LLVM Bitcode File Format*
  (https://llvm.org/docs/BitCodeFormat.html, cross-checked against
  Homebrew LLVM `23.1.6` `llvm-bcanalyzer` and Apple `metalfe-32023.922.4`
  AIR `2.9` output): bitstream primitives (fixed-width, VBR, 32-bit
  alignment, `BLOCKINFO`, `DEFINE_ABBREV`), bitcode wrapper header
  (`0x0B17C0DE`, 20 bytes), block IDs (`IDENTIFICATION=13`, `MODULE=8`,
  `PARAMATTR=9`, `PARAMATTR_GROUP=10`, `CONSTANTS=11`, `FUNCTION=12`,
  `VALUE_SYMTAB=14`, `METADATA=15`, `METADATA_ATTACHMENT=16`, `TYPE=17`,
  `METADATA_KIND=22`, `STRTAB=23`, `SYMTAB=25`), record codes, fast-math
  flags, and `icmp`/`fcmp` predicates (`src/isa/air/{schema,emit}.lisp`).

### Host: Direct3D 8 (src/hostisa/d3d8)

- **[MINGW-D3D8]** mingw-w64, mingw-w64-headers 14.0.0 (Arch Linux package
  `mingw-w64-headers` 14.0.0-1), `d3d8.h`, `d3d8types.h`, `d3d8caps.h`,
  https://www.mingw-w64.org/, a public-domain and Wine-derived (LGPL-2.1-or-later)
  header set. The values of D3DFORMAT, D3DRENDERSTATETYPE, D3DBLEND,
  D3DBLENDOP, D3DCULL, D3DCMPFUNC, D3DSHADEMODE, D3DTEXTUREOP, D3DTA_*,
  D3DTEXTURESTAGESTATETYPE, D3DPRIMITIVETYPE and the FVF bits; the device's
  caps fields that tests/hostisa/d3d8clip.c prints.
- **[D3D8-SDK]** Microsoft, DirectX 8.1 SDK documentation (Direct3D 8
  programmer's guide and reference). *(From memory, unverified: a new device's
  render and texture stage state defaults, the meaning of the texture ops
  and arguments, D3DCULL_CW and CCW as the winding culled.)* The viewport's
  clip and the fill rule are measured on the D600 instead
  (tests/hostisa/d3d8clip.c, 2026-12-14).

### Host: Direct3D 12 (src/isa/dx12)

- **[DXHEADERS]** Microsoft Corporation. *DirectX-Headers*,
  https://github.com/microsoft/DirectX-Headers, tag `v1.621.0`, commit
  `4f308ef5a88aa602c512e5a1bf47801db851d79c`, MIT licence (`LICENSE`;
  pinned in `cpmfile.json` as `directx-headers`, fetched with
  `-DXSPE_REGEN=ON`). `include/directx/{d3d12,d3dcommon,dxgiformat,dxgicommon}.idl`,
  `include/directx/d3d12.h`, and `include/wsl/stubs/basetsd.h` (`WCHAR` as
  `wchar_t`: 2 bytes on Windows, 4 bytes on LP64 POSIX hosts): D3D12/DXGI
  constants, enums, bitmasks,
  types, structs, unions, COM interface commands, and DXGI formats
  extracted by `tools/isagen/dx12.lisp` into
  `src/isa/dx12/gen/{enums,types,structs,cmds,formats,limits}.lisp`, and
  checked against the C compiler in `tests/isa/dx12/layout.lisp`.
- **[D3D12SPEC]** Microsoft Corporation. *Direct3D 12 Functional
  Specification* and *Direct3D 11.3 Functional Specification*,
  https://microsoft.github.io/DirectX-Specs/d3d/ (read 2026-12-07;
  constants cross-checked against `[DXHEADERS]`): feature level
  `D3D_FEATURE_LEVEL_12_0`, `12_1`, and `12_2` capabilities and resource
  binding tiers (`src/isa/dx12/model/fl12_{0,1,2}.lisp`,
  `src/isa/dx12/gen/limits.lisp`, `src/isa/dx12/format.lisp`).

- **[D3D11FS]** Microsoft Corporation. *Direct3D 11.3 Functional
  Specification*, version 1.17 (6/20/2025),
  https://microsoft.github.io/DirectX-Specs/d3d/archive/D3D11_3_FunctionalSpec.htm
  (read 2026-12-09), section 3.2.3.6 "FLOAT -> UNORM": a NaN is 0, the
  value clamped to [0, 1] (+INF 1, -INF 0), times 2^n - 1, plus 0.5, the
  fraction dropped; 0.6 ULP of tolerance. For the clear colour of
  src/isa/dx12/stream.lisp (DX12-UNORM).

### Host: DirectX Bytecode (src/isa/dxbc)

- **[DXBCSPEC]** Microsoft Corporation. *Shader Model 5.0 / 5.1 Assembly* and
  *Direct3D Tokenized Program Format* (`d3d11TokenizedProgramFormat.hpp` /
  `d3d12TokenizedProgramFormat.hpp` in `[D3D12SPEC]`, cross-checked directly
  against Windows SDK `10.0.26100.0` `fxc.exe` 10.1 and `d3dcompiler_47.dll`
  `D3DDisassemble`): SM 5.0/5.1 opcodes, operand tokens, swizzles/masks,
  extended opcode/operand modifiers, DXBC container chunks (`RDEF`, `ISGN`,
  `OSGN`, `SHDR`/`SHEX`, `STAT`), and DXBC container MD5-variant digest
  (`src/isa/dxbc/`).

### Host: Windows WDDM / D3DKMT (tools/ctil/resolute/d3dkmt, tools/ctil/resolute/d3dkmt_nv, src/hostisa/d3dkmt)

- **[NVDRIVER-WIN]** nvdriver. *nvdriver-windows*,
  https://github.com/nvdriver/nvdriver-windows, commit
  `177706e14b54c97f4031c9c4fc9e92f5b670ed4f`, MIT licence (`Cargo.toml`).
  Clean-room Windows WDDM DDI constants, `D3DKMT*` user-mode thunk
  layouts, `KMTQAITYPE_*` / `DXGK_QUERYADAPTERINFOTYPE` queries,
  `NvlEscapeHeader` (`0x30` B), `UMDRIVERPRIVATE` offsets (`0xCDF8` B),
  `\\.\NvAdminDevice` `DeviceIoControl` headers (`0x08DE0004`, `0x08DE0008`),
  all 39 KMD/Common/RM escape opcodes (`0x0100xxxx`, `0x0200xxxx`,
  `0x0500xxxx`), and RM parameter blocks (`src/common/abi/src/wddm.rs`,
  `src/common/abi/src/lib.rs`, `tools/live_wire_probe/src/main.rs`):
  `src/hostisa/d3dkmt/` and `tools/ctil/resolute/{d3dkmt,d3dkmt_nv}/`.

### Host: NVIDIA RM / Linux /dev/nvidia* (src/hostisa/nvrm, tools/ctil/resolute/nvrm)

- **[NVRM-ABI]** NVIDIA. *open-gpu-kernel-modules*,
  https://github.com/NVIDIA/open-gpu-kernel-modules, tag `620.85.02`,
  commit `f6913565e860631c94879f463d0f3e0a7e7da9e2`, dual MIT/GPL-2.0
  (`SPDX-License-Identifier: MIT` on every header cited below; no
  GPL-2.0-only code ported). Linux `/dev/nvidiactl` and `/dev/nvidia*`
  ioctl escape numbers, `_IOWR('F', nr, T)` wire structs, RM object
  classes, control command IDs, and `ctrl2080mc.h` architecture IDs
  used in `src/hostisa/nvrm/` and `tools/ctil/resolute/nvrm/`:
  - `kernel-open/common/inc/nv-ioctl-numbers.h` (SHA-256
    `ac3392867047e528019e573a3ab905096c4158f783cf3d2a2a93f8394b8d883f`)
  - `kernel-open/common/inc/nv-ioctl.h` (SHA-256
    `c2aa6dad513c8dd1ae9bd412b649ccf1928c45dccf32adbbce8a3bed28420f48`)
  - `src/nvidia/arch/nvalloc/unix/include/nv_escape.h` (SHA-256
    `51da358aac86eba22c9ca9db137cd2b41e36f433b9848f99dbc1ce744f5115e7`)
  - `src/nvidia/arch/nvalloc/unix/include/nv-unix-nvos-params-wrappers.h`
    (SHA-256
    `d3ff263781baae28ade28d5fd7a9f69d2019e8f4ca7bfb5675fa280be77792e5`)
  - `src/common/sdk/nvidia/inc/nvos.h` (SHA-256
    `17b397b1c8b40b6c47756ab8b529ba3bc8510f8a3e667bfd641a8ea11ea3e7d2`)
  - `src/common/sdk/nvidia/inc/ctrl/ctrl2080/ctrl2080mc.h` (SHA-256
    `553938b8287c2d1303f1bd5c89d08647c4d3f68c9e1b6a9fbd53407e97bd6ffb`)
  - `src/common/sdk/nvidia/inc/ctrl/ctrl0000/ctrl0000gpu.h` (SHA-256
    `af306168bc3f575c02b499e66a7631d8881d2cee897c680e15ea54cddf2ad6db`)
  - `src/common/sdk/nvidia/inc/class/cl0080.h` (SHA-256
    `8829ae3793aaad80dc8e9b560882d4e900565de7ce7832c0ea0ceffe7fe12b08`)
  - `src/common/sdk/nvidia/inc/class/cl2080.h` (SHA-256
    `6f0c32970e6ba7e56dec28c44594b41570237bf74b1ea33ab5e8bcd139805351`)
  - `src/common/sdk/nvidia/inc/alloc/alloc_channel.h` (SHA-256
    `2c8469aab65859d44de580d43d1d01128cdf1752c1276c89002171cc7299576f`)
  - `src/common/sdk/nvidia/inc/class/cl0070.h` (SHA-256
    `6617fb96ec110b5d3cad0ecff9f1aac20fa824eb3134b3fefe5615e35c1ea01f`)
  - `src/common/sdk/nvidia/inc/class/cl50a0.h` (SHA-256
    `61e1b8009b320d686c537ee2d7abf73d60ac88ce15f2f48cc34620402205d93b`)
  - `src/common/sdk/nvidia/inc/class/cl9067.h` (SHA-256
    `d2266b0ba4b84897c4c3d1b0f5047c72a9d5247c61c5bf0bfcbb7812e0b53654`)
  - `src/common/sdk/nvidia/inc/class/cl90f1.h` (SHA-256
    `c1bd28c0a38f74b3e92c6a0b52b2e76bd6782ca6b112593dc69eda88913600b9`)
  - `src/common/sdk/nvidia/inc/class/cla06c.h` (SHA-256
    `30846382b0e34e930ce16d4ea9f31245b561509171a7df1bf1c0560a7b101053`)
  - `src/common/sdk/nvidia/inc/class/clc361.h` (SHA-256
    `65c33030f555713c63d3e8aba43f09738c46823bab141a9a07145ca22dc9f06b`)
  - `src/common/sdk/nvidia/inc/class/clc461.h` (SHA-256
    `b0bc3bad11a680f3a61b3cd98a3f84f46ffb164ff308351951dd807f1a5db047`)
  - `src/common/sdk/nvidia/inc/class/clc561.h` (SHA-256
    `a755fbb2c34063ca9a3bb707d5bf2481e92e28a0d3bdc7430937f5ee3dba8d43`)
  - `src/common/sdk/nvidia/inc/class/clc661.h` (SHA-256
    `6e9ff50400d4175448ed7348524eb2634f8536680b594989b9b08757df590393`)
  - `src/common/sdk/nvidia/inc/class/clc56f.h` (SHA-256
    `8b7a6d6d5d5e3538f2f3e3b975d00c4aa94bd2480008c49aefcfc2566e3f658e`)
  - `src/common/sdk/nvidia/inc/class/clc46f.h` (SHA-256
    `f969ba1f00b41ef941579a5afdeab3c91d8241832cee71adb167a3ff1dabb58e`:
    TURING_CHANNEL_GPFIFO_A `0xC46F`, its methods and USERD at the
    offsets of `clc56f.h`)
  - `src/common/sdk/nvidia/inc/class/clc5c0.h` (SHA-256
    `7796e011aee08a186d18ca57433e1d3cde47d954b53efd77c203134521abcd82`:
    TURING_COMPUTE_A `0xC5C0`)
  - `src/common/sdk/nvidia/inc/class/clc06f.h`:
    PASCAL_CHANNEL_GPFIFO_A `0xC06F`
  - `src/common/sdk/nvidia/inc/class/clc0c0.h` and `clc1c0.h`:
    PASCAL_COMPUTE_A `0xC0C0` and PASCAL_COMPUTE_B `0xC1C0`
  - `src/common/sdk/nvidia/inc/ctrl/ctrl2080/ctrl2080fb.h` (SHA-256
    `e931c88093790f59aead181c853602e6701ddc70fc0758797aba944d046b5fee`:
    NV2080_CTRL_CMD_FB_GET_INFO_V2 `0x20801303`, its 128 {index, data}
    pairs, and NV2080_CTRL_FB_INFO_INDEX_RAM_SIZE 7, the framebuffer in
    KiB; `nv_ioctl_card_info.fb_size` is the BAR1 aperture)
- **[NVDRIVER]** QuixiAI / Eric Hartford. *nvdriver*, an open NVIDIA driver
  for Linux, https://github.com/nvdriver/nvdriver, commit
  `f7064f2245171317793a0bd6876c3f36d12ba0cf` (2026-12-20), MIT licence.
  Read for facts only, not ported: `src/nvidia/src/rmapi/channel.rs`
  (the Pascal classes PASCAL_CHANNEL_GPFIFO_A `0xC06F`,
  PASCAL_COMPUTE_A `0xC0C0` and PASCAL_COMPUTE_B `0xC1C0`; the pre-Volta
  BAR1 USERD, mapped from the channel handle), `src/nvidia/src/fifo.rs`
  (USERD_GP_PUT `0x8C`), `src/nvidia/src/rmapi/providers/class_db.rs`
  (GP100 -> compute `0xC0C0`, GP102/GP104/GP106 -> `0xC1C0`) and
  `src/nvidia/src/rmapi/node.rs` (map of a Pascal channel handle).
- **[MESATU]** The Mesa project. *Mesa 26.3.1*, the same release tarball as
  [MESAFD] (cpmfile `mesa`), MIT. Read for facts of NVIDIA Turing, not
  ported: `src/nouveau/compiler/nak/qmd.rs` (SHA-256
  `04acb1da545ab571e9394898969aa182262b14d7ee76591e37fa1e98cc947eaa`:
  Volta and Turing launch with QMD version 2.2, the shared-memory
  SM_CONFIG code KiB/4 + 1, `gv100_smem_size_to_hw`),
  `src/nouveau/winsys/nouveau_device.c` (SHA-256
  `b68213216269a072f53a8efb80aa1a61dd876270eb57585f71bc55980bc7bdf5`:
  Turing's shared-memory carveouts of 32 and 64 KiB),
  `src/nouveau/vulkan/nvk_cmd_dispatch.c` (SHA-256
  `2cae02506ab6d757dc94c44c51f08b9aa213ade9ab4746caf6ef3eac06a614a4`:
  SEND_SIGNALING_PCAS_B before Ampere) and
  `src/nouveau/compiler/nak/sm70_encode.rs` (SHA-256
  `cd45b5d3690316da9b991a5e5919c68833ab54ea04575c9f14cab41ea6784cd0`:
  `set_mem_order`, the memory-order field [80:77], scope [78:77] and
  order [80:79] before SM80, one 4-bit code from SM80). Also for the 3D
  class of Pascal to Ada (`src/hostisa/nvrm/cls3d.lisp`):
  `src/nouveau/vulkan/nvk_cmd_clear.c` and `nvk_cmd_draw.c` (the state of a
  clear, a linear target's 128-byte alignment) and
  `src/nouveau/headers/nv_push.h` (the 3D class on subchannel 0). The SET_SPA_VERSION
  of Turing, `0x0705`, which NVK does not send, is *from memory
  (unverified)*; the RTX 2080 ran with it.
  - `src/common/sdk/nvidia/inc/class/clc7c0.h` (SHA-256
    `4cc2a76fd66d9124b962adaa68ceadcf8928a2589f0e195dd1d73db260234d0c`)
  - `src/common/sdk/nvidia/inc/class/clc9c0.h` (SHA-256
    `abdfdcfdd2dd5e0a9c823cde3894beceebba79322dc0bbc0a82c15da81e1804a`)
  - `src/common/sdk/nvidia/inc/ctrl/ctrla06c.h` (SHA-256
    `b26e1dca4bc015e009b2ae2722d133009045680da2fd5f17d5f280207f25117a`)
  - `src/common/sdk/nvidia/inc/ctrl/ctrla06f/ctrla06fgpfifo.h` (SHA-256
    `8a174473111c3f6af2a231e2412aa94c2f9ed190e45b86026518d3ffb6671a12`)
  - `src/common/sdk/nvidia/inc/ctrl/ctrlc36f.h` (SHA-256
    `43c9b91089a609e76f68965d516bae20bcf7d41a2c7a9e7b744e9baa2462141`)
- **[DEKO3D]** fincs. *deko3d*, the homebrew GPU library of the Switch,
  https://github.com/devkitPro/deko3d, commit
  `373bfd43d8b2d805fa2eb7d406dbb823032df958` (2026-10-17), zlib licence.
  Read for facts only, not ported: `source/maxwell/compute_qmd.h` (the
  Maxwell QMD v1.07 struct, the same field bits as Pascal's) and
  `source/maxwell/gpu_compute.cpp` (a constant buffer size aligned to 256
  bytes in its 17-bit QMD field, and `program_offset` a 32-bit byte
  address).

### GPU: AMD GCN (src/isa/gcn)

- **[AMDCI]** Advanced Micro Devices. *AMD Sea Islands Series Instruction
  Set Architecture*, Reference Guide, Revision 1.3, December 2013 (AMD
  document 70653), https://docs.amd.com/api/khub/documents/YO8RUh~LIQ5Cx3M_Kq9qkg/content,
  PDF SHA-512 `25901878594d84854d9456393410b81360771beb221b5b95b4373f940968bbc09e9374ca9edc5df17c4c1d8cd870efc7f1d247241ed4bf99435454c9eb128955`
  (pinned in cpmfile.json). Chapter 13, "Microcode Formats": the formats
  and opcodes of src/isa/gcn/gen (tools/gcngen), errata G-1 to G-6 in
  src/isa/gcn/README.md.
- **[X8664ABI]** *System V Application Binary Interface, AMD64 Architecture
  Processor Supplement* (the psABI): argument registers (3.2.3), the
  relocation types src/os/orbis/link.lisp applies. *Version not pinned.*
- **[DREPPER-TLS]** U. Drepper. *ELF Handling For Thread-Local Storage*,
  version 0.20, 2013: TLS variant II (src/os/orbis/cpu.lisp).
- **[LSB-EH]** The Linux Foundation. *Linux Standard Base Core
  Specification 3.0*, 10.6 "Exception Frames" (`.eh_frame_hdr`: version,
  `eh_frame_ptr_enc`, the encoded `eh_frame_ptr`; the DWARF pointer
  encodings, 10.5.1): the unwind information libkernel reports
  (src/os/orbis/hle/posix.lisp). *Version as named.* Also 10.6.1 (the CIE
  and FDE of `.eh_frame`, their augmentation strings "zR", "zPLR" and
  data), 10.6.2 (`.eh_frame_hdr`'s sorted table): src/lib/cfi.lisp.
- **[DWARF5]** DWARF Debugging Information Format Committee. *DWARF
  Debugging Information Format Version 5*, 2017-02-13: 6.4.1 (the rule
  table: the CFA as a register and an offset, the rules of the registers),
  6.4.2 (the call frame instructions DW_CFA_*). src/lib/cfi.lisp. *The
  section numbers from memory (unverified); every opcode number and
  operand checked against [LIBUNWIND]'s dwarf2.h, and the rows read from
  tests/isa/x86/frame.s against llvm-dwarfdump 19.1.7 --eh-frame.*
- **[LIBUNWIND]** The LLVM project. *libunwind*, LLVM 19.1.7 as FreeBSD
  15.1-RELEASE ships it (`/usr/src/contrib/llvm-project/libunwind/src/
  dwarf2.h`), Apache-2.0 WITH LLVM-exception: the numbers of DW_CFA_* (with
  the GNU extensions args_size 0x2E and negative_offset_extended 0x2F) and
  DW_EH_PE_*. Facts only.
- **[LIBCXXRT]** PathScale, FreeBSD. *libcxxrt*, as FreeBSD 15.1-RELEASE
  ships it (`/usr/src/contrib/libcxxrt/dwarf_eh.h`, BSD-2-Clause):
  `parse_lsda` and `dwarf_eh_find_callsite`, the layout of an LSDA
  (`.gcc_except_table`): @LPStart's encoding and value (the function's
  start when omitted), the type table's encoding and ULEB128 offset, the
  call-site encoding and table length, each record's start, length and
  landing pad relative to the function and @LPStart (0: none) and its
  action. The Itanium C++ ABI defines the personality routine and landing
  pads but not this layout, which is the compilers'. src/lib/cfi.lisp.
  Also `/usr/src/contrib/libcxxrt/typeinfo.h` (SHA-256
  `d34e2fed589228efc4f80929a916d999fac6bc137ef98636defc010cb8407e79`): the type_info classes' members in
  order (`__type_name`; `__si_class_type_info::__base_type`; `__vmi_class_type_info::__flags`, `__base_count`,
  `__base_info[]`; `__base_class_type_info::__offset_flags` a `long`, `__offset_shift` 8), which give the
  offsets of src/core/abi.lisp's :object-model :typeinfo for 4- and 8-byte pointers.

### GPU: Qualcomm Adreno (src/isa/adreno)

- **[MESAFD]** The Mesa project. *Mesa 26.3.1*, the release tarball
  https://archive.mesa3d.org/mesa-26.3.1.tar.xz, SHA-512
  `9d56fe98a0b3199f671363c1e3c195eaf5a7465cff6b4fddf6663ca2272537f950b666c466468f5e94318d660f6ef503c4e523feda42c0d1ef89b31392a26272`
  (pinned in cpmfile.json as `mesa`, fetched only with XSPE_REGEN). Its
  freedreno driver's descriptions, MIT ("Copyright 2013" with Rob Clark and
  Ilia Mirkin as authors, `src/freedreno/registers/freedreno_copyright.xml`;
  "Copyright (C) 2020 Google, Inc." on each `src/freedreno/isa/*.xml`):
  `src/freedreno/registers/adreno/a6xx.xml` and what it imports (the
  register database: the A6XX domain with the a7xx and a8xx registers, the
  PM4 packets' opcodes and payloads in `adreno_pm4.xml`, the enums), read by
  tools/isagen/adreno.lisp into src/isa/adreno/gen/regs.lisp; `src/freedreno/isa/ir3.xml`
  and what it imports (isaspec's description of ir3), into
  src/isa/adreno/gen/ir3.lisp. Read for facts, MIT: `registers/gen_header.py`
  (its builtin field types, which the generator accepts), `common/freedreno_pm4.h`
  (the PKT4 and PKT7 headers, src/isa/adreno/pm4.lisp),
  `common/freedreno_devices.py` (the a610's and the a830's properties,
  src/isa/adreno/model/), `compiler/isaspec/isa.py` and
  `isaspec_decode_impl.c` (the checks the generator repeats; a word two leaves
  match is refused), `ir3/ir3_shader.c` (isaspec's gpu id is the generation
  times 100), `rnn/rnndec.c` and `rnn/rnn.c` (how cffdump names an offset and
  prints a value: src/isa/adreno/defregs.lisp's ADRENO-FORMAT-REG),
  `decode/cffdec.c` (its "*" for rows of zeros), `include/drm-uapi/msm_drm.h`
  and `drm.h` (the msm DRM's interface, MIT: src/isa/adreno/kmd.lisp),
  `vulkan/tu_knl_drm_msm.cc` and `tu_knl_kgsl.cc` (the order turnip takes
  the kernel's steps in, and their flags), `fdl/fd6_format_table.c` and
  `fdl/fd6_view.cc` (which a6xx format and swap each Gallium format uses,
  the linear exceptions, the view swizzles: src/isa/adreno/format.lisp and
  its judge), `util/format/u_format.yaml` (where each Gallium format's
  channels lie), `vulkan/tu_image.cc` (the 32-bit depth with stencil kept
  as two planes), and for ir3's ALU semantics (src/isa/adreno/alu.lisp):
  `ir3/ir3_compiler_nir.c` (emit_alu and create_cov: the instruction each NIR
  operation becomes), `ir3/ir3.c` and `ir3.h` (which sources take which
  modifier, the half-width opcodes), `ir3/ir3_shader.c` (what a modifier
  does; which instructions flush denormals), `ir3/instr-a3xx.h` (which take
  (sat), the rounding enum), `ir3/ir3_cf.c` (the 24-bit multiplies' widths),
  `ir3/ir3_nir_imul.py`, `ir3/ir3_compiler.c` (the booleans' type),
  `vulkan/tu_device.cc` (the float controls turnip declares),
  `compiler/nir/nir_opcodes.py` (each operation's definition; its
  imadsh_mix16 is erratum M-6). The tests also link its libnir
  (`nir_eval_const_opcode`, NIR's constant folding, the judge of those
  semantics: tests/isa/nirfold.c, shared with [MESABI]'s) and run its
  `src/freedreno/tests/reference/*.log` (cffdump's decodes of streams
  recorded on an a630, an a640 and an a840) and its ir3-disasm and cffdump
  built from the tarball (Meson, `-Dtools=freedreno`).
- **[QCKGSL]** Qualcomm. *KGSL*, the Adreno kernel driver of Android, as
  CodeLinaro publishes it, https://git.codelinaro.org/clo/la/platform/vendor/qcom/opensource/graphics-kernel,
  branch `gfx-kernel.lnx.16.0.r15-rel`, commit
  `7f4e7b2763c099d927ae41f8209fa054a7f6891c` (2026-08-09), GPL-2.0-only:
  read for facts only, nothing taken, to check what [MESAFD] gives.
  `adreno_pm4types.h`: the PKT4 and PKT7 header layouts and parity
  (`cp_type4_packet`, `cp_type7_packet`, `pkt_is_type4`, `pkt_is_type7`,
  checked against src/isa/adreno/pm4.lisp); `a6xx_reg.h`, `gen8_reg.h`:
  register offsets (A6XX_CP_RB_BASE 0x800, A6XX_CP_RB_CNTL 0x802,
  A6XX_RBBM_STATUS 0x210, checked in tests/isa/adreno/tables.lisp; every
  name both have, `a6xx_reg.h`, `gen7_reg.h` and `gen8_reg.h` against
  chips 6, 7 and 8: 322 of 327, 255 of 265 and 435 of 435 agree, the debug
  controller's DBGC_* differ, erratum M-5 in src/isa/adreno/README.md);
  `adreno-gpulist.h`: the a610's GMEM (SZ_128K + SZ_4K) and its highest bank
  bit (14, where [MESAFD]'s table says 13). Its uapi header
  `include/uapi/linux/msm_kgsl.h` (GPL-2.0 WITH Linux-syscall-note) is the
  interface src/isa/adreno/kmd.lisp calls; the structs it uses are the
  same as in the copy [MESAFD] keeps (`src/freedreno/vulkan/msm_kgsl.h`),
  against which tests/isa/adreno/kmdlayout.lisp checks every size, offset
  and ioctl number.

### GPU: Intel i915 (src/isa/i915)

- **[KBLPRM7]** Intel Corporation. *Intel® Open Source HD Graphics and Intel
  Iris™ Plus Graphics Programmer's Reference Manual For the 2016-2017 Intel
  Core™ Processors, Celeron™ Processors, and Pentium™ Processors based on the
  "Kaby Lake" Platform, Volume 7: 3D-Media-GPGPU*, January 2017, Revision 1.0,
  Doc Ref # IHD-OS-KBL-Vol 7-1.17,
  <https://www.x.org/docs/intel/KBL/intel-gfx-prm-osrc-kbl-vol07-3d_media_gpgpu.pdf>
  (SHA-256 `22aa547d0b634af217917d71642791f522ace6a9567aed74451c040fb99a7bee`).
  Gen 9's EU float semantics, which Coffee Lake's (the kit's UHD 630) are:
  cr0.0's control bits (pages 773-774: rounding, F/HF denormal modes, IEEE
  min/max, float to integer rounding), the condition modifiers (page 811,
  .u unordered), "Floating-Point NaN" and the IEEE mode's rules (pages
  834-843: propagated quiet NaNs, quietized sNaNs, min/max, rounding
  instructions, conversions' saturation), and MATH's functions and
  precisions. Read by src/isa/i915/eusem.lisp's float forms, euexec.lisp's
  float lanes and src/isel/grvi915.lisp's float kernels. The data port's bounds
  checks (pages 173-174): an access past a surface's end, or past the general
  state's, is dropped, a read gives 0, a dword at a time (src/isa/i915/euexec.lisp,
  gpgpu.lisp's raw buffers).

- **[KBLPRM2A]** Intel Corporation. *Intel® Open Source HD Graphics and
  Intel Iris™ Plus Graphics Programmer's Reference Manual For the 2016-2017
  Intel Core™ Processors, Celeron™ Processors, and Pentium™ Processors based
  on the "Kaby Lake" Platform, Volume 2a: Command Reference: Instructions
  (Command Opcodes)*, January 2017, Revision 1.0, Doc Ref #
  IHD-OS-KBL-Vol 2a-1.17,
  <https://www.x.org/docs/intel/KBL/intel-gfx-prm-osrc-kbl-vol02a-commandreference-instructions.pdf>
  (SHA-256 `0f2bd4d5fdcdb502606bda01d91247a4101a076c8f1ffeb620fc42beb3f141a4`).
  The JPEG decoder's commands, read for src/isa/i915/mfx.lisp and
  tools/ctil/resolute/media/medmfx.c: MFD_JPEG_BSD_OBJECT (pages 703-705, the
  layout genxml has), MFX_JPEG_HUFF_TABLE_STATE (pages 812-813: its table
  ends at dword 52, though its header's DWord Length says 033Dh, which
  genxml copied), MFX_JPEG_PIC_STATE (pages 814-820: the decoder's fields,
  Input Format YUV's values, the frame's size in blocks interleaved or not),
  MFX_QM_STATE (pages 870-871: the matrix in raster order) and
  MFX_SURFACE_STATE (pages 876-880: IMC1 and IMC3 only for JPEG, the planes'
  rows, the format as the picture state's, the height whole MCUs).

- **[KBLPRM2D]** Intel Corporation. The same manual's *Volume 2d: Command
  Reference: Structures*, January 2017, Revision 1.0, Doc Ref #
  IHD-OS-KBL-Vol 2d-1.17,
  <https://www.x.org/docs/intel/KBL/intel-gfx-prm-osrc-kbl-vol02d-commandreference-structures.pdf>
  (SHA-256 `3aca1f3230584dc598799871ba901f5b40fcbd01f19edd41dd167a9e6768a805`).
  RENDER_SURFACE_STATE of a raw buffer (pages 476-479): its bytes less one in
  Width, Height and Depth, a multiple of 4, the pitch 1 byte
  (src/isa/i915/gpgpu.lisp's I915-RAW-SURFACE, bcheck.lisp).

- **[KBLPRM4]** Intel Corporation. The same manual's *Volume 4: Configurations*,
  January 2017, Revision 1.0, Doc Ref # IHD-OS-KBL-Vol 4-1.17,
  <https://www.x.org/docs/intel/KBL/intel-gfx-prm-osrc-kbl-vol04-configurations.pdf>
  (SHA-256 `aa1d9bc58ad40bf5ef914de8edcfbda825bfdd279944b719f4c406fda897a481`).
  Page 6, the product table: a GT2 has 3 subslices of 8 EUs and 23 or 24 EUs in all
  (src/isa/i915/model/kbl.lisp).

- **[KBLPRM8]** Intel Corporation. The same manual's *Volume 8: Media VDBOX*,
  January 2017, Revision 1.0, Doc Ref # IHD-OS-KBL-Vol 8-1.17,
  <https://www.x.org/docs/intel/KBL/intel-gfx-prm-osrc-kbl-vol08-media_vdbox.pdf>
  (SHA-256 `496875e6018eac626df30f658ed6ee3bacb5e29550ea47875cea0e407bbd62ee`).
  JPEG on MFX: VLD only (page 9), where a scan's data starts and how long it is
  ("JPEG Bitstream Formats", pages 13-14), the command sequence (page 22), the
  chroma types' table of sampling factors and the block counts of partial
  MCUs (pages 103-104: src/isa/i915/mfx.lisp's `*mfx-jpeg-mcus*`), no row
  store (page 123).

- **[MESAINTEL]** The Mesa project. *Mesa 26.3.1*, the same release tarball
  as [MESAFD] (SHA-512 `9d56fe98a0b3199f671363c1e3c195eaf5a7465cff6b4fddf6663ca2272537f950b666c466468f5e94318d660f6ef503c4e523feda42c0d1ef89b31392a26272`,
  pinned in cpmfile.json as `mesa`, fetched only with XSPE_REGEN). Its
  Intel driver's descriptions, MIT (Mesa's `docs/license.rst`; "Copyright ©
  2025 Intel Corporation" and SPDX MIT on the EU files). Read by
  tools/isagen/i915.lisp into src/isa/i915/gen/:
  `src/intel/genxml/gen90.xml` (SHA-256 `16dc43becdaea6705477f2b2b2d7c24eefce42024f02f98a0adc190f923044bf`),
  `gen110.xml` (`7b3e2e3fb6ff2493c88e2b5ee1b1e518351552b185ee9ec73a4091851024a2b2`),
  `gen120.xml` (`0d84e0d558da1914e868e4f39474046cee2d11662838e2f0be9dd71a47644673`),
  `gen125.xml` (`02f5d65eaa69f5974767cffc8a6cdbda8296f61315cfac7489efb7d772c79f59`)
  and what they import, `gen80.xml` (`3f49a917b6369e8859743dc78ac8f47a29704c2fe6b5a13f118bedd06b037f5c`),
  `gen75.xml` (`fd62bc5678d97d77fb054bcb35041d707f0aa0193b96456028109ed7920cf27f`),
  `gen70.xml` (`fd58ca141b55246826628c3d8d4a0d142b2db51d1ad7033c21c4b282916883ae`),
  `gen60.xml` (`4127ddbb1f8058d5c6f53970b43ceb98717692307b0340bda4d599e1bd02cb14`),
  `gen50.xml` (`f7b1c545de67614c4618c0c57dd0e6719c143791cecc28bf5664149daca11792`),
  `gen45.xml` (`e7e975c492d8f3361067fbcfecc4622dce32ea9f6a080df0f85537d2ee4846a3`),
  `gen40.xml` (`e88bd89eece2329a62ed7084688c0c666189b9619654c776d51654d73d06490c`),
  each a generation of its own too, and `xe2.xml`
  (`c5de8470028ea9ff9c2aed14e1478968a34d99dba70729d9b140b9426e84949d`),
  `xe3.xml` (`2df89e27f6faea50d1100b059cf8d0203eb9a6b42a4a06e2914062052a7e4282`),
  `xe3p.xml` (`707cba63f310648047bd669f41111a9c38b9554477f7f5bad34e32c52c4f3b84`)
  with the ray-tracing files `gen125_rt.xml`
  (`448070796f6800b8e519cbfb005b69a5ecaa3aca6f85edfbac7bf7b86cae643a`),
  `xe2_rt.xml` (`a01f8bb6781eda4148f1eb80c59083cbd479390e79068614724a0b077d8f0960`),
  `xe3_rt.xml` (`3b9caa4e61a95775f055c997ee505cc5cb15a4e8ea74840ab16b20fcba02a586`),
  `xe3p_rt.xml` (`db4dcfe07815ada9c72383c930c954076484e769204b378efa9b5eda5884a618`):
  every generation `genxml/meson.build` lists, gen 4 to Xe3P;
  the command streamer's commands, the MMIO registers, the enums and
  structs (gen/structs.lisp, gen/cmds.lisp, gen/mmio.lisp);
  `src/intel/compiler/gen/pre_xe.json` (`e74631fcd6764dde4e00a85784181066a0889da661280d431b6f200cc8b33e7e`)
  and `xe.json` (`ef42a05098abc24c08645c53b809f4766b64a10a819f280f4c1fd21379631d9b`),
  the EU instruction encodings, and `gen_opcodes.py`
  (`b3038ac290cbcbe442a2764781153e2fb65a22346cce4747778578b8297f7df5`),
  the EU opcodes (gen/eu.lisp); for gens 4 to 8, the elk compiler's
  `src/intel/compiler/elk/elk_inst.h`
  (`e7faba57779229e2cfe4fe797214ab0df69adf59a29f1fc63151fd59a79fb2f2`: each
  field's bits per generation, the F, F8, FF, FC, FJ and ELK_IA*_ADDR_IMM
  macro calls) and `elk_eu.c`
  (`5cfbe4364196e5acb3a18178a6d06d746d30b39cbf96575c404b562080b921f4`:
  `opcode_descs`, each opcode's number and generations), with
  `src/intel/compiler/intel_gfx_ver_enum.h`
  (`6e1537076afdf9775dc23d0121357d749d431b762134b3d80a6d05411b96b0fe`:
  the generations' bits, GFX_LT, GFX_GE, GFX_LE). Read for facts, MIT:
  `genxml/intel_genxml.py` (`871ae67b17be04cb02097d4c383c599a1780239872356fb0d44a6711ec9206d5`:
  how an import merges, what `exclude` drops), `genxml/gen_pack_header.py`
  (`d5779e280803d57be23be2aa9f3fd1905ef0f15f25acdb814da839561fb77d28`) and
  `genxml/util.py` (`350d37840693ec827b78b54ff647d4349e0b9e4bcf6e07c8e7f871e32a4755ca`:
  the field types, `dont_use`, the C names; the tests i915_pack_* run it as
  the judge of the tables), `decoder/intel_decoder.c`
  (`f4c2b882996605997cf01fa769858490acf09797e9e7cc2a51018ffa34f8f455`: a
  command's opcode is the defaults of its header's fields from bit 16, a
  command with no `engine` runs on all), `compiler/gen/gen_inst_info.py`
  (`1c1fb43800214fbc3f176ed06624e1f0d97d3b847084dd91ee8aa728404c8df9`: an
  encoding's import, its ranges), `compiler/gen/gen_compact.cpp`
  (`80576b8c1cd696ca162c14602875f46c392eeccd206cdc6932863f4ae06c86e6`: the
  encoding each graphics version takes, the first range the most
  significant), `dev/intel_device_info.c`
  (`c956caa42c2d04d226bc6b4a5c5229d80a6b8041fb9e228c9f179dbcbf7c349e`: CFL
  GT2's and TGL GT2's properties; every model's .ver and .verx10; the PAT
  index of a write-combined buffer, `.writecombining`, of TGL, MTL, LNL, PTL
  and NVL-P: src/isa/i915/model/),
  `include/pci_ids/iris_pci_ids.h`
  (`669679146f55bd9143d7334bd310f21cf222967d7a76082825dfe48cfd13db2d`:
  `CHIPSET(0x3e98, cfl_gt2, "CFL GT2", "Intel(R) UHD Graphics 630")`,
  `CHIPSET(0x9a49, tgl_gt2, "TGL GT2", "Intel(R) Iris(R) Xe Graphics")`,
  and the models' ids from gen 8 on: 0x1616 bdw_gt2, 0x8a52 icl_gt2, 0x7d40
  mtl_u, 0x64a0 lnl, 0xb080 ptl, 0xd750 nvl_p, the last FORCE_PROBE) and
  `include/pci_ids/crocus_pci_ids.h`
  (`403b0aba8533e423b6ec2beb6c65a593db1ea4f31f16b4dcd1f543a8df0e95ff`: the
  models' ids of gens 4 to 7.5, 0x29a2 i965, 0x2e22 g4x, 0x0042 ilk, 0x0126
  snb_gt2, 0x0162 ivb_gt2, 0x0412 hsw_gt2),
  `include/drm-uapi/i915_drm.h`
  (`318982ea3189b54886d3f67de0c07742cd39297c3c1d0497f0a40f446b5f4aa4`) and
  `drm.h` (`1617ef3ed0c0ceb7c1d37f828d529306478313c4363c0d6d597e11503e025f07`)
  and `xe_drm.h` (`21478fad4b2465c2c6f208336adde8efdaa104763c41c7bcf1cd426e72c2e7b8`):
  the i915 and xe drivers' interfaces, src/isa/i915/kmd.lisp, against which
  tests/isa/i915/kmdlayout.lisp checks every size, offset, request number
  and constant (I915_CONTEXT_PARAM_BANNABLE 5, _RECOVERABLE 8). Read for
  facts, MIT, for the GPU host of gen 9 (src/isa/i915/euenc.lisp,
  gpgpu.lisp): `compiler/gen/gen_encoding_pre_xe.cpp`
  (`62252b5d630905a75cb884c486e67609010eac35717855c248b0cd141207dd46`: the
  path of each sub-field, the register files 0 ARF 1 GRF 3 IMM, gen 9's type
  numbers, an immediate source 0 with source 1 the ARF of its type, a send's
  SFID, descriptor and EOT), `compiler/gen/tests/basic.txt`
  (`568a7a7dc4254318943367d9f653eeb404d7d135c12a6f7ec3b8038619128fbf`) and
  `send.txt` (`b71aa6e7c75a8dfd855b9bef4c24501cd63d7b83f73b5c5c08fb896f7b592318`:
  the words of nine `skl` lines, the judge of the test i915_euenc),
  `executor/executor_genx.c`
  (`33136465603193296424835e44798edd3abb64a15060d95123740a88804076ef`: gen
  9's order of a compute dispatch, PIPELINE_SELECT's mask 3, MEDIA_VFE_STATE's
  threads (max_cs_threads times the subslices, less 1), 2 URB entries, the
  CURBE of one GRF a thread, 64-aligned, the walker's masks),
  `executor/executor_macros.c`
  (`9bd13573693188933d1a62d7da43d0d1b26a148158259681e24ffdc93b3e0381`: gen
  9's end of a thread, a send to the thread spawner of r0's copy, descriptor
  0x02000010 with EOT; the untyped surface write of one channel to binding
  table index 253, descriptor 0x2026efd split; the lane numbers as the vector
  immediate 0x76543210) and `isl/isl.c`
  (`d089101243bb16974a441222e84a56acdffdf2faf29363eb0ab6384148e1197a`: gen
  9's MOCS, external 1 << 1, internal 2 << 1). For the typed messages and
  surfaces (gpgpu.lisp, euexec.lisp, src/isel/grvi915.lisp):
  `compiler/brw/brw_eu.h`
  (`8b0cc9b0509dc80890afe96ab66c8a58e1b022d2d04c24692500bd465bdc0375`:
  brw_dp_typed_surface_rw_desc, the message control of the channel mask in
  bits 0 to 3 and the slot group (1 + exec group / 8 mod 2) in bits 4 and 5,
  SIMD16 not taken), `compiler/brw/brw_lower_logical_sends.cpp`
  (`fbad209669c05419bae8ccb1f309212d798defa7d7c13e7210d12718595ef191`: the
  payload, an optional header then the coordinates then the data),
  `compiler/gen/gen_enums.h`
  (`7295117ddb9ab1303fdedbc5e12ec585feeda2c0809786f613bf672d52b8b1d8`:
  GEN_DATAPORT_DC_PORT1_TYPED_SURFACE_READ 0x05 and _WRITE 0x0d), `isl/isl.h`
  (`311a20d7e5d55961dcb085eb229bced2034000b4b28ce0da68857e4f19ef80e8`:
  ISL_FORMAT_R32_UINT 215) and `isl/isl_surface_state.c`
  (`5410da4c4a36311029afcd19670e8aa585f0c7a374930bed4e0b65a9b206d149`: a
  linear 2D RENDER_SURFACE_STATE's fields, widths and pitches less 1).
- **[LINUX37]** Linux 3.7 (tag `v3.7`, commit
  `29594404d7fe73cd80eaa4ee8c43dcc53970c60e`, GPL-2.0-only: facts only, no
  code is ported), the kernel of Red Ribbon rc7. Toshiba Spider's interrupt
  controller registers (`arch/powerpc/platforms/cell/spider-pic.c`, "from
  Spider spec, table 7.4-4") and Toshiba SCC's per-block clock and reset
  control (`celleb_scc.h`, `celleb_scc_uhc.c`), read for the PS3's
  Southbridge (src/sys/ps3/hw/sbpic.lisp). Its `drivers/ata/pata_scc.c` (the
  Toshiba SCC PATA controller's control and bus master registers, their
  interrupt bits and the DMA's start and direction) gives the offsets of the
  PS3's ATA bridges (src/sys/ps3/hw/patac.lisp); facts only, no code is copied.
- **[LINUXIOC]** Linux 6.12, `include/uapi/asm-generic/ioctl.h` (tag `v6.12`,
  SHA-256 `5764a3378f017c826ab55382386c5e477c8c8d34ff026cc9e02cff10f2a23bdb`),
  GPL-2.0 WITH Linux-syscall-note, read for facts only: `_IOC_NRBITS` 8,
  `_IOC_TYPEBITS` 8, `_IOC_SIZEBITS` 14, `_IOC_DIRBITS` 2, `_IOC_WRITE` 1,
  `_IOC_READ` 2 (src/core/kmd.lisp's KMD-IOC, :linux).
- **[FBSDIOC]** FreeBSD 15.1-RELEASE-p6, `/usr/include/sys/ioccom.h` (SHA-256
  `bbbbcdbc6ba54e69598e9a330f879dd2258aef5161d9ca88c95a520c336d6de5`),
  BSD-3-Clause: `IOCPARM_SHIFT` 13, `IOC_VOID` 0x20000000, `IOC_OUT`
  0x40000000, `IOC_IN` 0x80000000, the size at bit 16, the group at bit 8
  (src/core/kmd.lisp's KMD-IOC, :freebsd).

### GPU: Arm Mali (src/isa/mali)

- **[MESAPAN]** The Mesa project. *Mesa 26.3.1*, the same release tarball
  as [MESAFD] (SHA-512 `9d56fe98a0b3199f671363c1e3c195eaf5a7465cff6b4fddf6663ca2272537f950b666c466468f5e94318d660f6ef503c4e523feda42c0d1ef89b31392a26272`,
  pinned in cpmfile.json as `mesa`, fetched only with XSPE_REGEN). Its
  panfrost driver, MIT. Read by tools/isagen/mali.lisp into src/isa/mali/gen/genxml.lisp:
  `src/panfrost/genxml/common.xml` (SHA-256 `29221141800397f9ec23d23fa6bfddb6cc01a579708d4d19523753d06b4fe346`),
  `v4.xml` (`979e903a30ab91bc5c8b6e71aab4a60135f322da38a6b87b8d99caec250d36cc`),
  `v5.xml` (`edc103151570a3478f1d7d71db2b51fc82ad3de73a3b80645e5e6b35a2e4137f`),
  `v6.xml` (`e01551c61538c40d8a99ef0277ad4db467962bb77348b668b420a5a47f006de2`),
  `v7.xml` (`0d86661a755b749fd49ac3645e10ea8222a3618bb2b25167be8bb91ef5507f36`),
  `v9.xml` (`fb964b682cd3037032b0cabce32d96372aeac98335ec49258881c36cefb44b4e`),
  `v10.xml` (`1d0942a907b166c65247b7aec8f5ce8451607aa9ff12420a3464e1379af83308`),
  `v11.xml` (`89653478424abb5709e90ca663be3264096f2e58b6b40d3b95bfe4222282b830`),
  `v12.xml` (`0ba56ed678d4db5cd6120248bf782187a132ebc053fc6e1ad315da49c878c05e`),
  `v13.xml` (`498b40bdf99742d8944c4cdb20d6b192f6633fdca32a412cc032a6c366e89b6a`),
  `v14.xml` (`ea9aa8470fcd6a652b06a6179f5486064b9ae0a4a2eb6b7f05bcab0e380371bd`):
  the descriptors, the job headers (job manager) and the command stream
  instructions (CSF), the enums. Into src/isa/mali/gen/valhall.lisp:
  `src/panfrost/compiler/kraid/isa-v9-v14.xml`
  (`1e730019522fa164fc4466bf9748aa2d0dab969f88ba457b734677d8eaed967f`),
  Arm's description of the Valhall ISA v9 to v14 (Copyright Arm Ltd., MIT,
  its header's mali-isa 9.0.12). The shader reference also uses
  `compiler/kraid/ops.rs` (OpICmpMulti) and `compiler/pan_nir_lower_tex.c`
  (cube coordinate selection and packing). Read for facts: `genxml/gen_pack.py` and
  `lib/pan_pack_helpers.h` (how a field packs: modifiers, padded, the 8
  fraction bits of ulod/slod; src/isa/mali/defxml.lisp),
  `include/drm-uapi/panthor_drm.h`, `panfrost_drm.h` and `drm.h` (the DRM
  drivers' interface, src/isa/mali/kmd.lisp; checked by
  tests/isa/mali/kmdlayout.lisp), `lib/kmod/pan_kmod.c`, `panthor_kmod.c` and
  `panfrost_kmod.c` (how PanVK picks the driver and the order of its steps:
  src/isa/mali/drm.lisp),
  `model/pan_model.c` (the G615's, G57's and G52's product ids, tile
  buffer sizes and rates: src/isa/mali/model/). Into
  src/isa/mali/gen/formats.lisp: `src/panfrost/lib/pan_format.c`
  (`06bc2237fa6373f57d26a3ab529fca19e2aadb93d147fcd9539c0f5ae3d8fa76`;
  pan_pipe_format and pan_blendable_formats, the macros FMT, FMTC, FMT_YUV,
  BFMT*), `lib/pan_format.h`
  (`1e19b77503bf49b0bf8fc1937d342f4c43a3e023c391a13bd30ad09415790478`;
  MALI_PACK_FMT, PAN_V6_SWIZZLE, the RGB_COMPONENT_ORDER aliases, PAN_BIND_*)
  and `src/util/format/u_format.yaml`
  (`1d8589638f13c2cb02f07e023ec9b03009053c96a460e2762fb6db5d60a83bad`;
  each Gallium format's layout, channels and swizzles); `lib/meson.build`
  (`8a2cdaa472f35022e08623d693bccea273f6305367d21f019906c3c9abf407b5`)
  compiles pan_format.c for v5 to v14 (pan_format.h: v4 takes v5's
  tables). The test tables (tests/isa/mali/formats-mesa.lisp) are Mesa's own
  pan_format.c compiled per architecture by
  tests/isa/mali/oracle/formats-oracle.sh. The tests run
  `compiler/bifrost/valhall/test/assembler-cases.txt`
  (`b7b6943fcc96175e9fde553a5fc340b6abd383cb678e7fe8a76013f8ae02a9d3`), the
  words of Mesa's Valhall assembler and disassembler with their text
  (tests/isa/mali/mesa.lisp).
- **[BIFNOTES]** Panfrost, [Bifrost ISA notes](https://gitlab.freedesktop.org/panfrost/mali-isa-docs/-/blob/c8a581a2c1fe4bc9512a56845a80b95067172213/Bifrost.adoc),
  commit `c8a581a2c1fe4bc9512a56845a80b95067172213`. No licence stated.
  Facts only for src/isa/mali/math.lisp. Reciprocal and logarithm
  range reduction, and the slope and scale of ATAN_ASSIST.
- **[MESABI]** The Mesa project. *Mesa 26.3.1*, the same release tarball as
  [MESAPAN] (SHA-512 `9d56fe98a0b3199f671363c1e3c195eaf5a7465cff6b4fddf6663ca2272537f950b666c466468f5e94318d660f6ef503c4e523feda42c0d1ef89b31392a26272`,
  cpmfile.json's `mesa`, fetched only with XSPE_REGEN), its Bifrost compiler
  under `src/panfrost/compiler/bifrost/`, MIT. Read by tools/isagen/mali.lisp into
  src/isa/mali/gen/bifrost.lisp: `bifrost/ISA.xml` (Copyright 2020 Collabora
  Ltd.; SHA-256 `86b191823bd163c38a10052f0577300fae5a3b761e538a01264002ce44b0a4a9`),
  the Bifrost ISA (v6, v7: the Mali-G52) as Mesa describes it. Read for
  facts: `valhall/ISA.xml` (instruction descriptions), `bifrost/bi_schedule.c`
  (paired atomics), `bifrost_compile.c` (math sequences and shader messages),
  `bifrost_isa.py` (`33ce7ea8a8398b13f13ccab4c4325a4c5768725db4eba1661d07ed23ed282fac`:
  parse_cond, parse_derived, parse_modifiers, parse_copy, expand_states:
  the generator's normalization), `gen_disasm.py`
  (`0423fc0ca9afa2c0fdd65ce757f3a2ac0539836102487c7ea45cc87d3d449053`: the
  decode order, the reserved deriveds, the lookup tables and the text:
  src/isa/mali/defbi.lisp), `bi_packer.c.py`
  (`9d6b294b589e730ba2d7dc329130784a0198ad43967e8c7060674694fac68f5f`: the
  encoder: swaps, "ordering", :alias), `bifrost.h`
  (`0d35e698e8d60b1d83dc3df55a5066ca6456b3ea0ad9cc0d45207a8c835e5d3c`: the
  clause header, the register block, bi_clause_formats, the FMTC tags),
  `bifrost/bi_pack.c` (`f0581fed0d2b94f2a671f7ba76da141168f78baf07b118ad728c1501f8249676`:
  the tuple's 78 bits, bi_pack_format, bi_pack_constants, bi_pack_clause),
  `bifrost/disassemble.c` (`e6fdd8828a325adc4afe69d261fe4f01f0f7e351edb408afb38e4f5240c2bbf4`,
  Copyright 2019 Connor Abbott, Lyude Paul, Ryan Houdek: dump_clause, the
  M-bit tables) and `bi_layout.c`
  (`74047ddcf35b981d961a91cd3790a2bfaae0e2931883e69eeddb201cc599cb29`:
  bi_ec0_packed): src/isa/mali/bifrost.lisp. The tests take the words of
  `test/test-packing.cpp` (`aa19d1cb9783d2bb234085ce69634915b4dba21403f8f333abdbe6f6a29db0fe`)
  and `test/test-pack-formats.cpp` (`ffa19ab190056b4cf2df647dc5872b716177a98a67d2c2f4fe83a3c695501045`),
  and the text of Mesa's own disassembler (gen_disasm.py's output with
  disassemble.c, built by tests/isa/mali/oracle/bifrost-oracle.sh) for 3912
  words: tests/isa/mali/bifrost-mesa.lisp. Read for facts for the ALU
  semantics of Valhall and Bifrost (src/isa/mali/alu.lisp, the map
  tests/isa/mali/alumap.lisp): `bifrost_compile.c`
  (`59beb9e34d64fb3cc32d2ce72d9dfe49d1d414154dfaab492f666dd513191ca0`:
  bi_emit_alu, which NIR operation becomes which instruction and modifier;
  bi_f32_to_f16_to; bi_nir_round; v11's FLUSH before FROUND),
  `bi_opt_mod_props.c` (`90f93bbaedfdd43865d5d9720945a082f79647969481746777bef9911ac460a1`:
  FABSNEG and FCLAMP as FADD x, -0), `valhall/va_lower_isel.c`
  (`0db07c5b14f73b28ea91b57f59678ae0df66ffafc14a3bf5a3e98a6cbc6552c8`: the
  _OR compares, a MUX as a CSEL), `valhall/va_pack.c`
  (`c79978676694cf76ce0fdde8ec7a8e7fb00a745326b4260683900790d341f5be`: the
  widens, swizzles, lanes, clamp and round as Valhall packs them),
  `valhall/ISA.xml` (`6920bfb755b4a926a25a97d4e3e3de15850cae1451681da2babb194e9fbdd2df`:
  Mesa's Valhall names, IMUL.i32 and RSHIFT_OR's signed bit; no sem on
  FMIN), `compiler.h` (`7dd56b4e20c99f5fb8dd27966b7658d7cea8676c41abf3ec2602dd169bacd960`:
  bi_round_mode), `bi_builder.h.py`
  (`3ff101979100556c596c2a153fe0dc620a15ed8a3b93033e9efe5fd3ae9fb46e`: the
  rtz conversions, the default rounding), `bifrost_nir_algebraic.py`
  (`3ffbd5bc8f165ddfdf7121dcc58954d5d6b236d8f11a358f148a2a729b15f037`),
  `../pan_compiler.c` (`0233849237f67c5d599bdd1e6c86be72e399f8047cc12c338faf678e79b74e76`:
  ftz_fp16 and ftz_fp32, no "flush FP16, preserve FP32" on Valhall) and
  `src/panfrost/vulkan/panvk_vX_shader.c`
  (`20dfe15fec0997fd5561ab0954380546ea8d12b91374c17f2b618e5ccfabc0de`:
  shader_ftz_mode, the three modes PanVK programs), with
  `src/compiler/nir/nir_opcodes.py`
  (`3befc2994c6ba737a1f5652aca06013f3025792bfadeb144b39bb70b4c5de8a8`: the
  *_pan compares, bcsel_pan). The tests link its libnir
  (`nir_eval_const_opcode`, NIR's constant folding, the judge:
  tests/isa/nirfold.c with tests/isa/mali/nirops.txt).
- **[MALISX2]** ARMSX2 and bmdhacks. *malisx2*, a Vulkan-less driver of
  kbase (Arm's Mali kernel driver) for both its frontends, MIT ("Copyright
  2026 ARMSX2 and bmdhacks"), https://github.com/bmdhacks/malisx2, commit
  `655def5e5d92532b21de378b4d556b52a8136cd9` (2026-12-06, on its `main`):
  `src/kbase/uapi.h`, `uapi_jm.h` (the ioctl structs and numbers),
  `context.c`, `csf.c`, `jm.c`, `mem.c`, `device.c`, `props.c`, `kcpu.c`
  (the steps and their order, the version handshake): src/isa/mali's
  models' kbase product ids, and kmd.lisp.

### GPU: Apple AGX (src/isa/agx)

- **[MESAAGX]** The GravityLinux fork of Mesa, https://github.com/GravityLinux/mesa, commit
  `cf710c562cc0b142c7dd2a2a32039ee4521172f4` (2026-12-10, "gravity/vulkan: keep VK_KHR_pipeline_library
  enabled on Apple9"). MIT (Mesa's `docs/license.rst`; "Copyright 2025 Valve Corporation" on AGX2.xml,
  "Copyright 2021-2025 Alyssa Rosenzweig" and "Copyright 2023-2025 Valve Corporation" on cmdbuf.xml). A test
  dependency only: never fetched by the build, its source not committed (XSPE_AGX_MESA_SRC,
  XSPE_AGX_MESA_BUILD, src/isa/agx/README.md). Read by tools/isagen/agx.lisp into src/isa/agx/gen/:
  `src/asahi/isa/AGX2.xml` (SHA-256 `4d90bdd84a7941f1c9be3013eb9bff4e12091028f0c29ef3333aea0456a0209b`, the
  shader ISA's encodings, with the rules of `src/asahi/isa/isa.py`) and `src/asahi/genxml/cmdbuf.xml`
  (`6bc10b31f5519584e28af65be046d35cae09dfa1fc94222bd11897f2cb1ad21a`, the command structures, with the
  modifiers of `gen_pack.py` and `agx_pack_header.h`). Read for facts by src/isa/agx/kmd.lisp:
  `include/drm-uapi/asahi_drm.h` (`bdd9ad08bc805c5081794bfc0c0d1606813ec86e23b4d2b00e6e3aa4fc85b591`, the
  uAPI; the test agx_kmd_layout checks it with the C compiler). For the device's behaviour (dev.lisp,
  cdm.lisp): `src/asahi/lib/decode.c` (the CDM stream's blocks and the USC words a launch reads),
  `src/asahi/vulkan/hk_cmd_dispatch.c` (the global size is in threads), `src/asahi/lib/agx_device.c` (the
  shader base and the device's name) and `src/asahi/drm-shim/asahi_noop.c` (the parameters of G13G A0).
  `src/drm-shim/` (MIT) is linked by the test-only library tools/agxshim, not copied.
- **[APPLEGPU]** Dougall Johnson, *applegpu*, https://github.com/dougallj/applegpu, commit
  `28dd80468d4a6c94fa4dac34ed488196f5fedc5f`. BSD-3-Clause. Read for the instructions' semantics where
  AGX2.xml gives only the encodings (`applegpu.py`'s `exec` pseudocode): the nesting counter r0l and the
  execution mask of if, else, while and pop_exec; jmp_exec_any and jmp_exec_none; the device load and store
  address (base + (offset << shift) * the item's size) and the formats; iadd, imadd, the bitfield
  instructions and the shifts. Facts only, no code.

### C++ object models (src/core/abi.lisp's :object-model, src/core/rtti.lisp)

- **[ITANIUMCXX]** CodeSourcery, Compaq, EDG, HP, IBM, Intel, Red Hat, SGI and others. *Itanium C++ ABI*,
  https://itanium-cxx-abi.github.io/cxx-abi/abi.html (read 2026-12-10; the page carries no revision line, its
  newest revision-history entry is [160602]; the source is the GitHub repository itanium-cxx-abi/cxx-abi). 2.3.2
  (a pointer to member function {ptr, adj}: a virtual one's ptr is 1 plus its vtable offset), 2.5.1 and 2.5.2 (the
  address point; offset to top and the typeinfo pointer before it, the virtual function pointers from it), 2.9.4
  (RTTI layout: `__class_type_info`, `__si_class_type_info`'s `__base_type`, `__vmi_class_type_info`'s `__flags`
  0x1 non-diamond repeat and 0x2 diamond shaped, `__base_count`, `__base_info[]` of {`__base_type`,
  `__offset_flags`}: the offset above `__offset_shift` 8, 0x1 virtual, 0x2 public). The special names `_ZTV`,
  `_ZTI`, `_ZTS` (5.1) *(unverified: from memory, not in the part read)*.
- **[CPPABI32]** Arm. *C++ ABI for the Arm Architecture* (IHI 0041 *(unverified: the number from memory)*),
  `cppabi32/cppabi32.rst` of https://github.com/ARM-software/abi-aa, release 2026Q3 (3 November 2026). 4.2.1: adj
  holds twice the this adjustment, plus 1 for a virtual function (as Thumb code addresses use every bit of ptr);
  the other deltas (key function, 4-byte guard variables, `__aeabi_atexit`, `__cxa_vec_ctor` returning void *)
  change no layout read here.
- **[CPPABI64]** Arm. *C++ Application Binary Interface Standard for the Arm 64-bit Architecture*,
  `cppabi64/cppabi64.rst` of the same repository, release 2026Q3 (3 November 2026). 4.2.1: the same adj encoding
  of a pointer to member function; RTTI and vtables as the generic C++ ABI (3.1).
- **[CLANG19]** LLVM Project. Clang 19.1.7, as FreeBSD 15.1-RELEASE ships it (`/usr/src/contrib/llvm-project`,
  Apache-2.0 WITH LLVM-exception), read for facts only: `clang/lib/CodeGen/ItaniumCXXABI.cpp` (SHA-256
  `e29cf07304ce57f09176ecd700073a867b5de2054e21604d1c38d2a5fe6ae619`: which targets take the Arm member pointer,
  GenericARM, GenericAArch64, GenericMIPS among them), `clang/lib/CodeGen/CGVTables.cpp`
  (`b8a53f63e8e2b5ffca18a6abea8a75fdfbff1f8890acac2f93c760f2d7a7c6e2`: `addRelativeComponent`, a relative
  vtable's 32-bit entries as offsets from the address point, the type_info through an `.rtti_proxy`).
- **[MSVCRTTI]** The Microsoft C++ RTTI layout, as clang emits it to be compatible with cl.exe: [CLANG19]'s
  `clang/lib/CodeGen/MicrosoftCXXABI.cpp` (SHA-256 `8a1c605078d4522f5c54582f129aa07bb5055e766d66621d7ac6be2476b712a6`:
  "MS RTTI Overview"; `getCompleteObjectLocatorType` {signature = 1 when image-relative (64-bit), offset to
  top, vfptr offset, TypeDescriptor, ClassHierarchyDescriptor, pSelf (64-bit only)}, each reference a 32-bit
  image-relative offset on 64-bit targets; `getClassHierarchyDescriptorType` {0, flags 1 branching, 2 virtual
  branching, 4 ambiguous, count, BaseClassArray}; `getBaseClassDescriptorType` {TypeDescriptor, contained
  bases, mdisp, pdisp, vdisp, attributes (16 virtual, 64 has a hierarchy descriptor), ClassHierarchyDescriptor};
  the array in depth-first pre-order with the class itself first; the vftable's entry before slot 0 the locator
  (`VTableAliasIsRequred`); `getTypeDescriptorType` {vftable pointer, spare pointer, name}),
  `clang/lib/AST/MicrosoftMangle.cpp` (`b49b483f41c5ca934f41e10a7f1996d3318f83a61d6fd9be821af9f8a7102c9d`:
  `mangleCXXRTTIName`, '.' then the type's mangling: `.?AV`/`.?AU`) and `clang/lib/AST/RecordLayoutBuilder.cpp`
  (`c0817d8966d2af1d9ba50d628136e47f1d89ebdbb47436d207f4264e8f4c2e16`: "vfptrs are always injected at offset 0").

### RISC-V (src/isa/rv64, the skeleton of docs/isa.md)

- **[RVUNPRIV]** RISC-V International. *The RISC-V Instruction Set Manual,
  Volume I: Unprivileged Architecture*, version 20240411
  (`unpriv-isa-asciidoc.pdf` of riscv/riscv-isa-manual release `20240411`,
  PDF SHA-256
  `82f88088f1a159062f0dee6b8fc1f43afb9c889d6eea69083c21f1e79f55d83d`),
  CC-BY-4.0. Chapters 1.4-1.5 (byte order), 2 (RV32I), 4 (RV64I), 5 (RV128I),
  7 (M), 8 (A), 9 (Zicsr), 11 (F), and 12 (D): the semantics in
  src/isa/rv64/{rv64i,rv64m,rv64a,rv64f,rv64d,rv64zicsr,rv128}.lisp and
  state.lisp, quoted there.
- **[RVPSABI]** RISC-V International. *RISC-V ELF psABI Specification*,
  `riscv-cc.adoc` of https://github.com/riscv-non-isa/riscv-elf-psabi-doc,
  *(unverified: from memory, no release pinned)*: the integer and the
  hardware floating-point calling conventions and the DWARF register numbers,
  the RV64 host's ABI (src/core/abi.lisp's `lp64d`) and its register map
  (src/rec/regmap.lisp, derived).
- **[RVOPC]** riscv/riscv-opcodes, https://github.com/riscv/riscv-opcodes,
  commit `0d854ad60bdd23ddbd13986563005a7187313e78`, BSD-3-Clause:
  `arg_lut.csv` and `extensions/{rv_i,rv32_i,rv64_i,rv_m,rv64_m,rv_a,rv64_a,
  rv_f,rv64_f,rv_d,rv64_d,rv_zicsr,rv_zifencei}`. Encodings in
  src/isa/rv64/gen/{opcodes,rv32,rv128}.lisp (tools/isagen/rv64.lisp;
  cpmfile `riscv-opcodes`). RV128I and RV128M additions in
  src/isa/rv64/gen/rv128.lisp come from [QEMU]'s `target/riscv/insn32.decode`.

### MIPS (src/isa/mips: the PS1's R3000A, the PS2's R5900, the N64's VR4300 and RSP, the PSP's Allegrex, and Cavium Octeon)

- **[BINUTILS]** GNU binutils 2.44, `opcodes/mips-opc.c` (the MIPS opcode
  table of the GNU assembler and disassembler), GPL-3.0-or-later;
  `binutils-2.44.tar.xz` from https://ftp.gnu.org/gnu/binutils/, SHA-512 in
  cpmfile.json (`binutils`). Every encoding in src/isa/mips/gen/opcodes.lisp
  (tools/isagen/mips.lisp), with each instruction's membership of MIPS I, MIPS III,
  the R5900 (`INSN_5900`) and the Allegrex (`INSN_ALLEGREX`), plus Cavium Octeon's
  `IOCT`/`IOCTP`/`IOCT2` and MIPS64r2 integer encodings in `src/isa/mips/octeonenc.lisp`.
  The extended BPF generator reads `include/opcode/bpf.h` and
  `opcodes/bpf-opc.c` from the same release for the V1 to V4 encodings.
- **[PSPBINUTILS]** pspdev. *binutils-gdb*, branch `allegrex-v2.44`, https://github.com/pspdev/binutils-gdb
  at commit `a8b53fe2b5825fa86337623c743d21a19aeb0daf`, GPL-3.0-or-later: `opcodes/mips-opc.c`, binutils
  2.44's table with the Allegrex's VFPU entries, and `include/opcode/vfpu.h`, the VFPU fields' widths and
  positions, pinned in `cpmfile.json` as `binutils-allegrex-opc` and `binutils-allegrex-vfpu`. The input of
  tools/isagen/mips.lisp (the other models' encodings are byte for byte [BINUTILS]'s).
- **[MIPS32R2]** MIPS Technologies. *MIPS32 Architecture For Programmers, Volume II: The MIPS32
  Instruction Set*, document MD00086, revision 2.50, July 2005 (a copy at
  https://faculty.kfupm.edu.sa/coe/mudawar/coe233/tools/MIPS32Vol2.InstructionSet.pdf). The operations of
  the MIPS32 Release 2 instructions the Allegrex has under the same name (CLO, CLZ, SEB, SEH, WSBH, EXT,
  INS, ROTR, MADD, MSUB, LL, SC, C.cond.fmt), read for facts into src/isa/mips/allegrex.lisp.
- **[PPSSPP]** PPSSPP, https://github.com/hrydgard/ppsspp at commit
  `cac5340fd5f1d83e157105653aeb2af7469fb6d6`, GPL-2.0-or-later, read for facts: `Core/MIPS/Interpreter.cpp`
  (the Allegrex's own instructions; the results a manual leaves undefined, measured on the console with
  the hardware tests it names: DIVU by zero, INS with msb below lsb, the FPU's conversions, its NaN,
  FCR0, CTC1's bits, the FPE's trap), `Core/MIPS/MIPS.h` (FCR31, the thread's 00000E00h), and
  `Common/Math/math_util.h` (the saturated conversion), `Core/MIPS/InterpreterVFPU.cpp` and
  `Core/MIPS/MIPSVFPUUtils.cpp` (the VFPU: its prefixes and each instruction's quirks, the measured
  arithmetic, VDOT's sum, the random generator, the functions' interpolator), `headless/Compare.cpp` (how
  pspautotests' output is compared with its `.expected`: line by line, the blank lines at the end not
  counted; tests/sys/psp/auto.cmake). Nothing translated. The
  functions' coefficients (`src/isa/mips/gen/vfputab.lisp`, tools/isagen/vfpu.lisp) are MIPSVFPUUtils.cpp's arrays
  at that commit, pinned in `cpmfile.json` as `ppsspp-vfpu-utils`: PPSSPP fitted them to fp64's
  hardware-derived tables (https://github.com/hrydgard/ppsspp/issues/16946), and they reproduce them bit
  for bit.
- **[PSPSDK]** pspsdk, https://github.com/pspdev/pspsdk at commit
  `2e06f7c156a23129ed5748d6c5f790c27370b6c5`, BSD-3-Clause, read for facts: `src/user/pspkerror.h`, the
  kernel's error codes (`src/sys/psp/gen/sce.lisp`, generated by tools/isagen/psp.lisp; pinned in `cpmfile.json` as
  `pspsdk`, fetched with `-DXSPE_REGEN=ON`), and its headers' structures the HLE writes
  (`src/user/pspthreadman.h`: the kernel objects' status records).
- **[PSPAUTOTESTS]** pspautotests, https://github.com/hrydgard/pspautotests at commit
  `e614d1e058b931a2a728923e71456ddf37449516`, no licence stated, read for facts: the outputs a PSP printed
  for its test programs, `tests/cpu/vfpu/exact.expected` (the VFPU functions on 368 inputs) and
  `vrnd.expected` (the random generator from six seeds), the expected values of the tests `mips_vfpufn` and
  `mips_vfpurnd`. The two files stay outside the tree: pinned in `cpmfile.json` (`pspautotests-vfpu-exact`,
  `pspautotests-vfpu-vrnd`), fetched with `-DXSPE_PSPAUTOTESTS=ON` and read by `tests/isa/mips/pspauto.c`.
  The PSP machine's tests `psp_auto_*` run the suite's programs (`tests/cpu/...`, built with pspsdk) in a
  PSP build and compare what they print with the console's `.expected` files, as the suite's own runner
  does; the whole suite at that commit is pinned as `pspautotests` and fetched with
  `-DXSPE_PSPAUTOTESTS_SUITE=ON`, outside the tree. Its `common/common.c` is where the emulator device the
  programs ask (`src/sys/psp/hle/kernel.lisp`) is read from.
- **[MIPSIV]** C. Price. *MIPS IV Instruction Set*, revision 3.2, MIPS
  Technologies, September 1995. The instruction descriptions (operation
  pseudo-code) of MIPS I-IV for 32- and 64-bit processors: the semantics in
  src/isa/mips/mips1.lisp, quoted there; the delay slots and the 32-bit
  results sign-extended in 64-bit registers (state.lisp).
- **[R3000]** Integrated Device Technology. *IDT R30xx Family Software
  Reference Manual*, revision 1.0, 1994. The R3000A's load delay slot and
  coprocessor 0 (src/isa/mips/model/r3000a.lisp, exec.lisp); the shifts by
  an immediate with their rs field 00000 (appendix A, SLL), kept so on the
  R3000A where the R5900 leaves it free (mips1.lisp).
- **[SYSVMIPS]** The Santa Cruz Operation. *System V Application Binary
  Interface, MIPS RISC Processor Supplement*, 3rd edition, February 1996,
  chapter 3, "Low-Level System Information", "Function Calling Sequence":
  the o32 convention src/core/abi.lisp declares as `mips-o32` (the PS1's
  and the N64's programs): $29 the stack pointer, 8-aligned at a call, no
  red zone; $30 a frame pointer a function may use; $31 the link; $4-$7 the
  first integer arguments, $2-$3 the results; $16-$23 and $30 kept by a
  callee; $1 the assembler's, $26-$27 the kernel's, $28 the global pointer.
  *From memory (the edition and chapter unverified against a copy).*
- **[PSXSPX]** M. Korth (nocash) and contributors. *Nocash PSX
  Specifications* (psx-spx), the community-maintained edition,
  https://github.com/psx-spx/psx-spx.github.io, commit
  `6d7d1bc106a7e0b616b0330fe58401ab1ba57f0f` (2026-10-08), chapters
  "CPU Specifications" (`docs/cpuspecifications.md`) and "Geometry
  Transformation Engine (GTE)" (`docs/geometrytransformationenginegte.md`).
  The PS1's R3000A as measured on the hardware: values MIPS leaves
  undefined (division by zero, bltzal/bgezal linking), the load delay and
  lwl/lwr's merge with a load in flight (src/isa/mips/mips1.lisp,
  exec.lisp); coprocessor 0, the exception entry, the interrupt quirk of
  GTE commands (cop0r3k.lisp); the GTE's registers, every command's
  formulas, its saturation, FLAG and the UNR division table (gte.lisp);
  the PS-X EXE header. The PS1 machine
  (src/sys/ps1, src/isa/psxgpu) relies on the chapters "Memory Map",
  "I/O Map", "Interrupts", "DMA Channels", "Timers", "Graphics Processing
  Unit (GPU)" (commands, rendering attributes, masking, wrapping, GPUSTAT,
  GP1, timings, dithering), "Sound Processing Unit (SPU)" (ADPCM, pitch,
  the Gaussian table, envelopes, voice flags, noise: the voices of
  src/dev/audio/spu, which the PS2's SPU2 shares; transfers, IRQ),
  "CDROM Drive" (ports, commands, responses, delays, stat, GetID, sector
  delivery) and "CDROM Format", "Serial Interfaces (SIO)", "Controllers and
  Memory Cards" (the pad's sequence), "Kernel (BIOS)" (the function tables,
  memory map, events, threads, exceptions), "CDROM File Formats" (SYSTEM.CNF,
  PS-X EXE), each cited where used (`docs/<chapter>.md` of the same commit).
- **[PS1TESTS]** J. Czekański. *ps1-tests*,
  https://github.com/JaCzekanski/ps1-tests, commit
  `f727802fead11f1daa7549285548392ef87749cb` (2023-03-05), MIT. Test
  programs for the PS1, each with the log that a console printed
  (`<area>/<program>/psx.log`). Read for facts only: what a program
  executes (`main.cpp`) and which result the console gave. The description
  that relies on a result names the program and its test, and the tests of
  xspe use programs of their own.
- **[EECORE]** Sony Computer Entertainment Inc. *EE Core Instruction Set
  Manual* (PlayStation 2 developer documentation). The R5900's own
  instructions (MULT with rd, MADD, pipeline 1, SA, LQ/SQ, MMI, COP0, the
  FPU, the COP2 moves) in src/isa/mips/ee.lisp, cop0.lisp, mmi.lisp,
  fpu.lisp, vu0.lisp. *Version not pinned: no copy was at hand while the
  files were written; the operations quoted were checked against
  [PCSX2].*
- **[EEUM]** Sony Computer Entertainment Inc. *EE Core User's Manual*
  (PlayStation 2 developer documentation). The 128-bit GPRs, HI/LO and
  pipeline 1 (ch. 3), exception processing and COP0 (ch. 4, 5), the FPU's
  non-IEEE arithmetic and flags (ch. 8). *Version not pinned, as
  [EECORE].*
- **[VUUM]** Sony Computer Entertainment Inc. *VU User's Manual*
  (PlayStation 2 developer documentation). VU0's macro mode, its
  registers, flags (MAC, Status, Clipping) and arithmetic
  (src/isa/mips/vu0.lisp, eefloat.lisp); the EFU's functions as series
  (src/isa/vu/micro.lisp, not yet its description) *(unverified: from
  memory, no copy at hand)*.
  *Version not pinned, as [EECORE].*
- **[PCSX2]** PCSX2, https://github.com/PCSX2/pcsx2, commit
  `2d5faa627ff54f3fb2a69a43286181bee071a1c3` (tag v2.2.0),
  GPL-3.0-or-later; the files `pcsx2/R5900OpcodeTables.cpp` (SHA-256
  `b2ca3198b76b5bb152dfab9e46e049c0eaef9b9d94584c122af98726e6c05af0`),
  `R5900OpcodeImpl.cpp`, `MMI.cpp`, `FPU.cpp`, `R5900.cpp`, `COP2.cpp`,
  `VU0.cpp`, `VUops.cpp` (the VUs' pipes and stalls: _vuTestPipes,
  _vuTestFMACStalls, _vuTestFDIVStalls, _vuAddFMACStalls, the _vuRegs
  tables), `VU1microInterp.cpp` (_vu1Exec: the order of a pair's stalls),
  `VUflags.cpp`, `DebugTools/DisR5900asm.cpp`,
  `x86/iFPUd.cpp` (FPU_ADD_SUB: the FPU adder's single guard bit),
  `x86/microVU_Misc.inl` (ADD_SS_Single_Guard_Bit: the VUs' adder),
  `x86/microVU_Lower.inl` (mVU_SQRT; the EFU's series and their order:
  mVU_EATAN_, mVU_EATAN*, mVU_ESIN, mVU_EEXP, mVU_E*, SHA-256
  `41887b2993bad4bbbd231def8dd98f0fe500e3898fb9021364c98f0004f68cab`),
  `x86/microVU_Misc.h` (mVUglob's EFU coefficients T1-T8, S2-S5, E1-E6,
  PI4, positional; SHA-256
  `cad42b797d584b3aa3fcb8a314caf52343803287902f7dc7508090151724f7a9`),
  `Pcsx2Config.cpp` (the rounding
  modes: FPUDivFPCR nearest, the VUs' their own)
  (read, not copied, except the decode tables); `pcsx2/SIO/Memcard/
  MemoryCardProtocol.cpp` and `pcsx2/SIO/Sio2.cpp` (the memory card's
  answers, src/sys/ps2/mcard.lisp). An EE implementation
  written apart from binutils: its decode tables are the independent
  reference of the R5900's encodings (tests/isa/mips/pcsx2.lisp,
  `mips_eeenc`), and its interpreter settles what the manuals leave open
  (division by zero, SA's unit, the odd words of PHMADH/PHMSBH, VRNEXT's
  LFSR, CTC2's writable bits, CPCOND[2], the operand of SQRT.S), each
  cited where used. For the PS2 machine (src/sys/ps2, src/isa/gs,
  src/isa/vu) also, of the same commit and read the same way: the GS's
  local memory tables `pcsx2/GS/GSTables.cpp` and `GSLocalMemory.h`
  (the layouts of src/isa/gs/lmem.lisp were checked against them),
  `GS/GSRegs.h`, `GS/GSState.cpp` (the vertex queue, PACKED registers),
  `Gif*.cpp`, `Vif_Codes.cpp`, `Vif_Unpack.cpp` (UNPACK's V2/V3 writes,
  filling, MODE 3), `Vif_Transfer.cpp`, `Vif.cpp`, `Vif1_Dma.cpp` (the
  stall at a code with the interrupt bit, STAT's INT and VIS, ERR.MII,
  FBRST's STC, a stall on a channel's last quadword), `VUops.cpp` (the
  micro decode tables), `Dmac.h`, `Hw.h`, `Counters.cpp`, `FW.cpp` and
  `FW.h` (the IOP's i.LINK link controller: its node ID, PHY access,
  interrupt registers). For the SPU2 (src/dev/audio/spu2), of the same
  commit and read the same way: `pcsx2/SPU2/spu2sys.cpp` (a core's
  reset, the writes of ATTR, ADMAS, ENDX and the port at 1ACh, STATX's
  bit 7 on ATTR's transfer mode, SetIrqCall and IRQINFO), `Dma.cpp` (a
  DMA's STATX bits, AutoDMA's blocks in MEMIN), `spu2.cpp` (STATX at a
  DMA's end: interruptDMA4/7), `defs.h` (the port's write: TSA steps
  and wraps in 20 bits), `regs.h`. Where src/dev/audio/spu2 does not follow
  it (a DMA here moves its data at once and meets IRQA at any of its
  halfwords; the pace of AutoDMA's halves), the file says so. For its
  voices and mix: `regs.h` (the voices' registers and addresses, PMON,
  NON, VMIXL, VMIXR, MMIX, KON, KOFF, ENDX, the volumes at 760h),
  `spu2sys.cpp` (MMIX's bits and its values after the reset, ENDX's
  halves cleared by a write, a voice's start), `Mixer.cpp` (the order
  of a sample: both cores' voices, core 0's mix times AVOL into core
  1's; the gates; a voice's reads meeting IRQA; NextA). The voice
  itself is src/dev/audio/spu's, from [PSXSPX]; where the SPU2 here differs
  from [PCSX2] (a block read whole, the noise generator, a voice
  started at once, LSAX against the loop start flag) the file says so.
  For the USB host controller (src/dev/usb/ohci, src/sys/ps2/usb.lisp), of
  the same commit and read the same way: `pcsx2/USB/USB.cpp` (an OHCI
  at 1F801600h with two ports; an access narrower than a word
  dropped), `pcsx2/USB/qemu-usb/usb-ohci.cpp` and `USBinternal.h`
  (QEMU's OHCI: the root hub's reset values). Where src/dev/usb/ohci reads
  [OHCI] another way (MIE after a reset, the error count of a retired
  TD, a TD retired at its third error), the file says so. For the IPU
  (src/sys/ps2/ipu.lisp), of the same commit: `pcsx2/IPU/IPU.cpp` and
  `IPU.h` (the registers' reads and writes, IPU_CTRL's writable bits
  and what a reset keeps, BCLR, the bit position and the buffer of two
  quadwords), `IPU_Fifo.cpp` (the input FIFO: when it asks the channel
  for data), `IPUdma.cpp` (the toIPU channel, a chain taken up again),
  `IPU_MultiISA.cpp` (FDEC, VDEC and what it reads back, SETIQ, SETVQ,
  BDEC's macroblock and blocks, the inverse DCT, IDEC's slice, CSC, PACK
  and its nearest colour), `yuv2rgb.cpp` (the integer steps of the
  conversion to RGB), `IPUdither.cpp` (the dither) and `mpeg2_vlc.h`
  (its code tables, against which the file's rows, written from ISO/IEC
  13818-2 Annex B, were checked). Where the file differs (IPU_TOP read
  as [PS2TEK] has it, IDEC's quantiser step as [PLAY] takes it) it says
  so. For the ATA channel (src/dev/storage/ata), of the same commit:
  `pcsx2/DEV9/DEV9.h` (SHA-256
  `358312265c8b52e0d0a4cd2bbb278d61e6a798fa4a9692b5cd93d40f42422409`):
  the PS2 hard disk's task file on the SPEED chip, at its register base +
  40h, a register every 2 bytes, Alternate Status and Device Control at +
  5Ch, and the SPEED's own DMA registers (the reason src/dev/storage/ata gives
  another DMA engine the device's data phase).
- **[GSUM]** Sony Computer Entertainment Inc. *GS User's Manual*
  (PlayStation 2 developer documentation): the GS's registers, local
  memory, drawing and transfers. *Version not pinned (not on the
  server); every fact taken from it was checked against [PCSX2] or
  [PS2TEK].*
- **[PCSX2SF]** PCSX2 pull request 12001, "Soft-Float",
  https://github.com/PCSX2/pcsx2/pull/12001, head
  `0392a64e992ac3fa5445dbe484933616cb204674` (open), GPL-3.0-or-later:
  `pcsx2/PS2Float.cpp` (SHA-256
  `2fa504d2ec7fbad7c3c7a40ea0e106f67e19321d46c2b6c54328327be53f5511`),
  its MulMantissa (the EE's multiplier: a radix-4 Booth recoding summed
  by a carry-save tree) ported to src/isa/mips/fpu.lisp
  (FPU-MUL-SIGNIFICANDS), its Div and Sqrt (a radix-2 SRT divider) read.
  Its review thread compares it with a 90000-series console
  (https://github.com/PCSX2/pcsx2/pull/12001#issuecomment-5074203305,
  2026-07-24): 65,536 multiply-add vectors matched once the
  accumulator's overflow latch was fed in, DIV.S, SQRT.S and RSQRT.S set
  no O or U, and RSQRT.S with ft negative or -0 sets I.
- **[PCSX2VID]** PCSX2, https://github.com/PCSX2/pcsx2, commit
  `ac2e6bbfa47b5184f96c1874c064377924ebd809` (2026-12-05),
  GPL-3.0-or-later, read for facts: `pcsx2/R5900OpcodeImpl.cpp` (the
  modes of the EE kernel's SetGsCrt: 0 and 2 NTSC, 1 and 3 PAL, the
  DVD, VESA and DTV modes), `pcsx2/Counters.h` and `Counters.cpp` (a PAL
  frame of 625 lines at 25 a second, the blank of 22.5 NTSC and 24.5 PAL
  lines), `pcsx2/ps2/BiosTools.cpp` (ROMVER's fields and region letters).
  Used in src/sys/ps2/run.lisp (the video mode's timing) and iop.lisp
  (rom0:ROMVER).
- **[PS2TEK]** psi-rockin, *ps2tek*, https://github.com/psi-rockin/ps2tek,
  commit `1c9166066c3ab9ad089a4d12088acaa9476df4b6` (`index.html`):
  the PS2's memory maps (EE, IOP), registers, DMAC, GIF, VIF, SIF, and
  "IOP Timers" (the IOP's six root counters: src/sys/ps2/iopcnt.lisp),
  "SIO2 Registers" and "IOP DMA" (src/sys/ps2/sio2.lisp, iopcpu.lisp),
  "SPU2 AutoDMA" (ADMAS's bits, MEMIN's eight buffers and a block's
  layout: src/dev/audio/spu2), the SPU2's place in "Memory Map", "IOP
  DMA" (channels 4 and 7) and "IOP Interrupts" (line 9:
  src/sys/ps2/spu2io.lisp), "Image Processing Unit
  (IPU)" (its registers and commands, IPU_CMD read with no command,
  IPU_TOP's busy bit: src/sys/ps2/ipu.lisp). Its "Sound Processing
  Unit (SPU2)" section holds nothing else at this commit.
  For the USB host controller (src/sys/ps2/usb.lisp): "IOP Interrupts"
  (line 22) and "IOP DMA" (DPCR2's bits 24-27, channel 'U', "USB DMA,
  controlled through USB registers"). It does not give the controller's
  address.
- **[OHCI]** Compaq, Microsoft, National Semiconductor. *OpenHCI: Open
  Host Controller Interface Specification for USB*, Release 1.0a,
  09/14/99 (`hcir1_0a.pdf`, PDF SHA-256
  `588a27e934e3fd17ade596321d482ffb2269db17576293cd646065abd59f2a98`).
  The USB host controller of src/dev/usb/ohci: the endpoint and transfer
  descriptors, the completion codes and the HCCA (chapter 4), the
  states (5.1.2), the frame interval's toggle (5.4), frames, lists, the
  done queue and interrupts (chapter 6), the operational registers and
  the root hub (chapter 7); the sections are cited in the file and in
  its tests (tests/dev/usb/ohci).

### AArch64 and the Switch's GPUs (src/isa/a64, src/isa/sm53, src/isa/sm86)

- **[SCARLETNX]** ScarletNX, https://github.com/scarletnx/ScarletNX, commit
  `6954af4202ee3073a3ea4f6effdac90cdfbe9f09` (2026-11-29),
  GPL-3.0-or-later. (The dumps read in place, src/os/horizon/loader, at
  commit `705f4ace1fa0397e080775b8e66c6284a1ef38ed`: `src/nx/runtime/driver/container.c`
  (a ticket's title key, its signature's type and the body after it, a
  personalized one refused; the program chosen from the NCAs' headers, the
  lowest title not an update's and the biggest of it; an update told by its
  title's 800h or its AES-CTR-EX section), and
  `src/common/utilities/setup.c` and `common.c` (prod.keys and title.keys
  in the data folder, then ~/.switch: snx_keys_found, snx_user_data_dir).) (Texture format and BCn/ASTC decode facts also checked at
  commit `c2057750a376efca3f983cdadb2c5ad6b060ab1f`: `src/nx/gpu/vk/format.c`,
  `src/nx/gpu/texture/texconv.glsl`, `tests/support/astc.c`,
  `docs/layers/gpu/bcn.md`, `docs/layers/gpu/astc.md`. At the same commit:
  `vk_zt_format` in `src/nx/gpu/vk/format.c` and `stencil_alone` and
  `flush_aspect` in `src/nx/gpu/vk/surface.c`, the depth targets' formats:
  D24_UNORM_S8_UINT where the device attaches it, else D32_SFLOAT_S8_UINT,
  S8 too, whose texels keep their one byte and copy through the stencil
  aspect: src/isa/vk/format.lisp's VK-DEPTH-PLAN; `query_get`,
  `report_queue`, `report_run` and `counter_report` in
  `src/nx/gpu/maxwell/engines.c` with `maxwell_3d_regs.h`, the report
  semaphore, ported to src/dev/gpu/nvgpu/report.lisp;
  `src/nx/hle/services/network/ssl.swipc`,
  `src/nx/hle/services/network/ssl.c`, and `src/nx/hle/result_codes.inc`,
  ported to `src/os/horizon/service/ssl.lisp`, with `tests/os/horizon/sslsvc.lisp`;
  `src/nx/hle/services/vi.c`, `src/nx/runtime/present.c`,
  `src/nx/gpu/vk/renderer.c`, `src/nx/gpu/vk/surface.c`,
  `src/nx/gpu/vk/present_quad.frag`, and `src/nx/gpu/texture/texconv.glsl`,
  queued buffer presentation ported to `src/os/horizon/service/vi.lisp`,
  `src/os/horizon/service/nvmem.lisp`, and `src/sys/nx/gpudraw.lisp`; and
  `src/nx/gpu/vk/quad_indices.h` (`snx_quad_triangles`, `snx_quad_indices`)
  and `src/nx/gpu/vk/polygon_edges.h` (`snx_polygon_edges`), quad/quad-strip
  triangle expansion and closed line-loop index rewriting ported to
  `src/present/pdraw.lisp`; and `src/nx/gpu/shader/sail/sm53_io.sail` and
  `src/nx/gpu/shader/sail/sm53_io_spirv.h`, vertex (`0x2fc`) and instance
  (`0x2f8`) identifier attribute mapping ported to `src/dev/gpu/nvgpu/sph.lisp`
  and `src/isa/spirv/shade.lisp`.) (Unread write-granule
  bump skipping checked at PR #3183 commit
  `7555bd74e83f2f271b5df1bd6207262af969d08d`: `src/nx/gpu/vk/addr_gens.c`
  and `src/nx/gpu/vk/addr_gens.h`, ported to `src/present/texcache.lisp`
  and `src/present/progs.lisp`.) (Pipeline records and
  standalone replay checked at PR #2995 commit
  `513f12b2568731df91fc87ebf547132967f44a94`:
  `src/nx/gpu/vk/pipeline_record.h`, `src/nx/gpu/vk/pipeline_record.c`,
  `src/nx/gpu/vk/pipeline_record_format.inc`,
  `src/nx/gpu/vk/pipeline_replay.c`, `tests/vk_pipeline_replay.c`, and
  `tests/vulkan_pipeline_records.inc`, ported to
  `tools/ctil/resolute/vulkan/pipeline_record*.{h,inc}`,
  `pipeline_replay.c`, `tests/present/vk_replay.c`, and
  `tests/present/pipeline_records.c`.) (Render-target corner read
  in place (`src/sys/nx/gpudraw.lisp`, `gpuvk-prog.lisp`, `src/isel/spvxl.lisp`, and
  `src/present/progs.lisp`) ported from PR #3061 at commit
  `f43eb8d0d9cd08ffb7e274ae989588ec2ea97b9a` (2026-12-08), Copyright 2026
  the ScarletNX contributors, GPL-3.0-or-later: `src/nx/gpu/vk/texture.c`,
  `render.c`, `shader/shader.h`, `spirv_translate.c`, `emit_texture.c`.)
  (Kept draw resolves, pass/index continuations, and vertex-program
  texture part keeping checked at PR #3173 commit
  `bc680d1f6e3b156bd78f8f2b020b4df5ced2db86` (2026-12-08), Copyright 2026
  the ScarletNX contributors, GPL-3.0-or-later: `src/nx/gpu/vk/render.c`,
  ported to `src/present/vkstate.lisp`, `frame.lisp`, `pdraw.lisp`,
  `progs.lisp`, and `src/sys/nx/gpudraw.lisp` and `gpuvk-prog.lisp`.)
  The Sail and the decode files that `tools/sailscaf`
  reads (docs/a64-from-sail.md): `src/common/cpu/aarch64/sail/a64.sail`
  (an extract of [SAILARM]), `nx.sail` (its EL0 fixups) and `a64.roots`;
  `src/nx/gpu/shader/sail/*.sail` with `sm53.roots` and `sm86.roots`;
  `src/nx/gpu/shader/structure.c` (Ramsey's placement [RAMSEY22] with its
  one change, and its tokens: ported to src/isel/struct.lisp) and
  `emit_flow.c` (`shader_structure_step`, the tokens written as SPIR-V
  constructs, and `shader_dynamic_pop`, the unrolled search of a stack of
  each invocation: ported to src/isel/spvxlf.lisp), and
  `src/common/utilities/spirv_opt.c` at PR #3174 commit
  `da7232f5a0aec17c7623b2a7a1b33a7c0b4c542b` (`spv_opt_values`: intra-block
  `Private`/`Function` whole store-to-load forwarding with 32-bit known-bits
  folding, `OpBitFieldInsert`, and integer `UMin`/`SMin`/`UMax`/`SMax`:
  ported to src/isa/spirv/opt.lisp);
  the NVN objects' calls of src/sys/nx/nvn (texture.lisp, sampler.lisp, pool.lisp,
  progqueue.lisp): `src/nx/gpu/nvn/nvn_object.c`, `nvn_queue.c` (the queue builder and the queue),
  `nvn_tex.c` (the storage kinds, the ZCull and sparse tile answers), `nvn_tic.c` and
  `nvn_tic_format.inc` (the texture header and the sampler entry, ported from deko3d's `tic_generate.cpp`,
  `tsc_generate.cpp` and `format_traits.inc`, Copyright (C) 2018-2020 fincs, zlib);
  `src/nx/gpu/shader/sm53.decode` (its encodings are [EDEN]'s) and
  `sm86.decode` (its encodings are [NAK]'s); `src/nx/hle/svc/hos.svc`, which
  tools/isagen/svcgen.lisp reads (cmake/horizon.cmake: src/os/horizon/gen/svc.lisp as
  committed is what it writes from commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd`, as is src/sys/vita/gen/nid.lisp
  from that commit's `src/vita/hle/*.hook`, by tools/isagen/vnidgen.lisp), and `tools/svcgen/svcgen.c`, which
  xspe's tools/isagen/svcgen.lisp ports: both carry Eden's `tools/svc_generator.py`
  (its declarations and register allocation, GPL-3.0-or-later and
  GPL-2.0-or-later). `tools/sailscaf/parse.c` and
  `sailgen.h` are ScarletNX's `tools/sailgen` front end, copied unchanged.
  Horizon's IPC and services (src/os/horizon/ipc, src/os/horizon/service):
  `src/nx/hle/kernel/ipc.c` and
  `ipc.h` (HIPC and CMIF parsed and answered, domains, sessions, the
  control requests, and unmapped-page pointer checks in `ipc.c`, `sync.c`,
  `svc.c` and `mem.c` from commit `f9f7619a597e4a58ed75a8a8b08fb30dc1a0bf20`,
  2026-11-12), `src/nx/hle/services/sm.c` and `set.c` (ported from
  Eden's `sm.cpp` and `settings_server.cpp`, `system_settings_server.cpp`,
  `settings_types.h`, `system_version.cpp`: copyright 2026 Eden Emulator
  Project, 2018 and 2021 yuzu Emulator Project, GPL-2.0-or-later),
  `result_codes.inc` (the results' names), and `tools/swipc/swipc.c`, whose
  layout of each command xspe's DEFIPC-COMMAND ports
  (src/os/horizon/ipc/iface.lisp). The Switch's IPC declarations
  (src/os/horizon/ipc/ifaces.lisp, src/os/horizon/service) were first
  taken from this commit's `types.swipc`, `sm.swipc` and `set.swipc`, then
  from fs.swipc, time.swipc and pl.swipc, which xspe kept until 2026-12-10.
  These three are the .swipc files that ScarletNX removed when it answered
  their services natively, each from the last commit that has it: `src/nx/hle/filesystem/fs.swipc` at
  `3e55ae453d8ce31449e508785bdd5f0dd98e35e5` (removed by 3781d4c4),
  `src/nx/hle/services/time.swipc` at
  `8faabf0862601fbf283ea64115ba27eee4539bb1` (removed by d0e7cedb) and
  `src/nx/hle/services/pl.swipc` at
  `d0e7cedbc0c659a9640d8d25a5ad7ea43cc91dc4` (removed by 9d371eb8); its
  `types.swipc` is the same at those commits and at this one. Horizon's
  time service (src/os/horizon/service/time.lisp): `src/nx/hle/services/time.c`
  at `8faabf0862601fbf283ea64115ba27eee4539bb1`, the last commit that has it
  (the clocks, the shared memory, the snapshots, the calendar; ported from
  Eden's `src/core/hle/service/psc/time/` and `glue/time/manager.cpp`,
  copyright 2026 Eden Emulator Project, 2023 yuzu Emulator Project,
  GPL-2.0-or-later), and `tests/time_service.c`, whose values its test checks.
  At this commit, `src/nx/hle/services/acc.swipc`, `vi.swipc`, `am.swipc` and `hid.swipc`,
  from which
  the declarations in src/os/horizon/service were first taken;
  `src/nx/hle/services/acc.c` and `src/common/utilities/users.c` (the first
  user, the network service account; ported from Eden's
  `src/core/hle/service/acc/acc.cpp`, copyright 2026 Eden Emulator Project,
  2018 yuzu Emulator Project, GPL-2.0-or-later) and `tests/acc_service.c`
  (src/os/horizon/service/acc.lisp);
  `src/nx/hle/services/am.c` (the proxy, the common state, the
  controllers, the launch parameter and the storages; ported from Eden's
  `src/core/hle/service/am/`, copyright 2026 Eden Emulator Project, 2018,
  2021 and 2024 yuzu Emulator Project, GPL-2.0-or-later) and
  `tests/am_service.c` (src/os/horizon/service/am.lisp);
  `src/nx/hle/services/hid.c` and `hid_layout.h` (the shared memory, its
  rings, the npads' headers and states; ported from Eden's `src/hid_core/`,
  copyright 2025 and 2026 Eden Emulator Project, 2018, 2021 and 2023 yuzu
  Emulator Project, GPL-2.0-or-later), whose `#define` lines the test
  horizon_hid_layout_scarletnx reads (src/os/horizon/service/hid.lisp,
  hidlay.lisp);
  `src/nx/hle/services/vi.c` and `vi.h` (the display service, its layers,
  the binder driver and each layer's buffer queue; ported from Eden's
  `src/core/hle/service/vi/` and `src/core/hle/service/nvnflinger/`,
  copyright 2026 Eden Emulator Project, 2021 and 2024 yuzu Emulator
  Project, GPL-2.0-or-later, and 2010 The Android Open Source Project,
  with the NvGraphicBuffer's planes as libnx lays them out, ISC) and
  `src/nx/hle/result_codes.inc`'s vi results
  (src/os/horizon/service/vi.lisp);
  `src/nx/hle/services/misc.c`'s lm part (OpenLogger, the log packet's
  fields; ported from Eden's `src/core/hle/service/lm/lm.cpp`, copyright
  2026 Eden Emulator Project, yuzu Emulator Project, GPL-2.0-or-later)
  (src/os/horizon/service/lm.lisp).
  At commit `370c8620c268312a4236352a08c70dee89b90097`, the last before
  ScarletNX answered the audio device and hwopus natively,
  `src/nx/hle/services/audio.c` (audren:u's work buffer size by revision,
  the audio device, hwopus's work buffer sizes; ported from Eden's
  `src/core/hle/service/audio/` and `src/audio_core/renderer/system.cpp`,
  copyright 2025-2026 Eden Emulator Project, 2018-2024 yuzu Emulator
  Project, GPL-2.0-or-later, and Ryujinx's Opus sizes, MIT),
  `result_codes.inc`'s audio results, and the renderer: `audio.c`'s
  IAudioRenderer and open_renderer, `audren.c`'s audren_update and the
  audio clock's frame of 5 ms, and `audren_dsp.c`'s audren_state_new
  counts and audren_state_update (the sections' checks and the output's
  layout; ported from Eden's `src/audio_core/renderer/system_manager.cpp`,
  `renderer/system.cpp` and `renderer/behavior/info_updater.cpp`,
  copyright 2025-2026 Eden Emulator Project, 2019-2022 yuzu Emulator
  Project, GPL-2.0-or-later) (src/os/horizon/service/audio.lisp); and
  of the DSP, `audren_dsp.c`'s update_voice, take_wave, voice_prepare,
  voice_channel, end_wave, decode_pcm, decode_adpcm, make_lut and
  bessel_i0 (the resampler's tables), resample, the voice biquads,
  play_voice and send_ramp, update_splitters, the mix and sink updates,
  sort_mixes and tsort, mix_to_splitter, sink_frame (the device sink's
  downmix and the circular buffer sink), audren_frame, and of the
  effects, the effect update (update_stateful), mix_effects, aux_ring,
  effect_aux, capture_write, effect_capture, effect_mix, q14,
  effect_biquad, recip_estimate, effect_limiter, q14mul, q14mul64,
  old_channel_order, fx_buffers, delay_gains, delay_init,
  effect_delay, fq, qf, q_int, q_div, the reverb's lines (line_init,
  line_write, line_tick, line_tap) and tables, pow10_clamped,
  cos_degrees, clamp_time, reverb_params, reverb_init, effect_reverb,
  the I3DL2 reverb's lines (i3_set_delay, i3_init, i3_tick, i3_tap) and
  tables, min5000, sin_degrees, i3dl2_params, i3dl2_init,
  effect_i3dl2, db_gain, compressor_params and effect_compressor
  (ported from
  Eden's `src/audio_core/renderer/voice/voice_info.cpp`,
  `renderer/command/data_source/decode.cpp`,
  `renderer/command/resample/resample.cpp`,
  `renderer/command/effect/biquad_filter.cpp`, `aux_.cpp`, `capture.cpp`,
  `light_limiter.cpp`, `delay.cpp`, `reverb.cpp`, `i3dl2_reverb.cpp`,
  `compressor.cpp`, `renderer/effect/`,
  `renderer/command/mix/`, `renderer/command/sink/`,
  `renderer/mix/mix_context.cpp`, `renderer/splitter/` and
  `renderer/sink/`, copyright 2025-2026 Eden Emulator Project, 2019-2022
  yuzu Emulator Project, GPL-2.0-or-later)
  (src/os/horizon/service/audrdsp.lisp).
  The NVN HLE layer (src/sys/nx/nvn): at commit
  `c2057750a376efca3f983cdadb2c5ad6b060ab1f`, `docs/layers/gpu/nvn.md`,
  `docs/history/nvn-investigation.md`, `src/nx/gpu/nvn/nvn.h` (MIT,
  Copyright 2020 h1k421), `nvn_obj.h` (after nxnative, MIT, Copyright 2026
  seedds), `nvn_tic_format.inc`, `nvn_object.c`, `nvn_queue.c`, `nvn_cmd.c`,
  `nvn_draw.c`, `nvn_copy.c`, `nvn_replay.c` (the counter reports, the texture
  draws and the copied commands, src/sys/nx/nvn/cmdwork.lisp) and
  `nvn_loader.c` (NVN enum values, object
  footprints, handle bit layouts, format-to-Maxwell mappings and API
  semantics), and `src/nx/gpu/draw_state.h` (the sizes of the driver's
  constant banks 0 and 2, src/sys/nx/nvn/bank.lisp),
  `src/nx/runtime/clock.h` (the GPU's ticks in ns, src/sys/nx/nvn/devext.lisp),
  `src/nx/gpu/maxwell/draw_state.c` (the registers of the multisample
  extras that `mx_draw_multisample` reads, src/sys/nx/nvn/state.lisp),
  and `src/nx/gpu/nvn/nvn_dlss.c` and `nvn_dlss_sizes.h` (the DLSS objects'
  fields and render sizes, src/sys/nx/nvn/dlss.lisp).
  The NVN window and present (src/sys/nx/nvn/window.lisp): at
  commit `6954af4202ee3073a3ea4f6effdac90cdfbe9f09`, `nvn_queue.c`'s window
  part (the builder's defaults and clamps, the textures in turn, the active
  count, the crop, which textures a present frees and when, the acquire
  results) and `nvn_obj.h`'s `NvnWindowBuilder` (0x2c bytes) and
  `NvnWindow` (0x148 bytes), and `nvn.hook`'s window family.
  Horizon's
  file system service (src/os/horizon/fs, src/os/horizon/service/fsp.lisp):
  at commit `3e55ae453d8ce31449e508785bdd5f0dd98e35e5`, the last before its
  fsp-srv went (3781d4c4: ScarletNX answers `nn::fs` natively since), `fs.c`
  (the RomFS image from a `romfs/` folder, ported from Eden's
  `src/core/file_sys/fsmitm_romfsbuild.cpp`, copyright 2018 and 2019 yuzu
  Emulator Project, GPL-2.0-or-later; the save folders; the IStorage,
  IFileSystem, IFile and IDirectory handlers and their checks) and
  `src/common/filesystem/tree.c` (the paths, create, remove and rename).
  Horizon's nn hooks (src/os/horizon/nn): at this commit, `src/nx/nn/hooks.hook`
  (the declarations, the struct layouts and their versions, from which
  the `defhook` forms of src/os/horizon/nn were first taken, 2026-12-10)
  and `tools/hookgen/hookgen.c` (the split of a declaration by its structs'
  layouts, which xspe's tools/hookgen ported until then); `docs/platforms/nx/hooks.md`, and
  `src/nx/nn/hook.c` and `version.c` (the install, the middleware label's
  version, the choice of a variant), `os_sync.c` (the SDK's locks, events,
  semaphores and message queues on the guest's words), `alloc.c` and the C
  library's hooks (`libc.c`, `libc_std.c`), which the bodies describe.
  The Switch's GPU as its host sees it (src/isa/sm53): at this commit,
  `src/nx/gpu/pushbuffer.h` (the GPFIFO entries, the command headers, the
  puller's methods; its field widths from NVIDIA's `cla16f.h`) and
  `src/nx/gpu/gpu.c` (the decoder, the puller, the waits, the jobs; ported
  from Eden's `src/video_core/dma_pusher.cpp` and `engines/puller.cpp`,
  copyright 2025 and 2026 Eden Emulator Project, 2018, 2019, 2021 and 2022
  yuzu Emulator Project, GPL-2.0-or-later), the GPU's address space of
  `src/nx/hle/services/nvdrv.c` (its runs, as Eden's
  `src/video_core/memory_manager.h` lays it out), and `tests/gpu_park.c`,
  whose cases and values the test maxwell_puller repeats.
  The engines (src/isa/sm53) and the macro unit (src/isa/nvmme, model mme): at this
  commit, `src/nx/gpu/maxwell/engines.c`, `maxwell3d.c`, `mme.c`,
  `compute.c`, `fermi2d.c`, `dma.c` and their `*_regs.h`, the
  inline-to-memory upload of `src/nx/gpu/gpu.c` and
  `tests/support/dma_ref.c` (ported from Eden's
  `src/video_core/engines/` and `macro/macro_interpreter.cpp`, copyright
  2025 and 2026 Eden Emulator Project, 2018 yuzu Emulator Project,
  GPL-2.0-or-later). The test maxwell_engines compares with the output of
  a program that runs these files and `tests/gpu_park.c`'s harness on the
  same pushbuffers.
  The Switch 2's services (src/os/horizon/service/gsv.lisp, am.lisp,
  src/os/horizon/nn/pl.lisp, audio.lisp): at this commit,
  `src/nx/hle/services/gsv.swipc` and `native_video.swipc`, from which
  the declarations in src/os/horizon/service were first taken; `src/nx/hle/services/gsv.c`,
  `native_video.c` and `native_video_core.c` (the native memories and
  images, CalculateNativeImageSize, the video memory pools,
  MapNativeImage/UnmapNativeImage/QueryNativeImage, the sessions,
  the camera context; its image layout is the one of [EDEN] PR #4588,
  copyright 2026 Eden Emulator Project, GPL-2.0-or-later); the TV size of
  `am.c`; `src/nx/nn/pl.hook` and `pl.c`, `src/nx/nn/audio.hook` and
  `audio.c` (the built-in fonts, the audio inputs), from which the
  `defhook` forms were first taken.
  At this commit, `src/nx/hle/services/nvdrv.swipc`, from which the
  declarations in src/os/horizon/service were first taken;
  `src/nx/hle/services/nvdrv.c`, `nvdrv.h`, `nvdrv_ioctl.h`,
  `nvdrv_nvmap.h`, `nvdrv_as_gpu.h`, `nvdrv_ctrl.h`, `nvdrv_ctrl_gpu.h` and
  `nvdrv_gpu.h` (the devices, the syncpoints and their event slots, the
  GM20B's characteristics; ported from Eden's
  `src/core/hle/service/nvdrv/devices/` and `core/syncpoint_manager.h`,
  copyright 2026 Eden Emulator Project, 2018, 2021 and 2022 yuzu Emulator
  Project, 2021 and 2022 Skyline Team and Contributors,
  GPL-2.0-or-later) and `tests/nvdrv_service.c`, whose cases and values the
  test horizon_nvdrv repeats (src/os/horizon/service/nvmem.lisp,
  nvdrv.lisp). Its nvdrv for the Switch 2, at this commit
  (src/os/horizon/service/nvdrv.lisp and nvmem.lisp with the GPU model
  ga10f, src/dev/gpu/nvgpu/model/ga10f.lisp): `src/nx/hle/services/nvdrv.c`
  (`gpu_characteristics_s2`, the answer of 0xD0 bytes to the request
  0xC0E04705 in the second output only, its classes, versions and limits;
  the TPC mask 0x3F; the twelve SMs of NUM_VSMS; GET_ENGINE_INFO;
  NVHOST_GPU_OPEN and GET_USER_SYNCPOINT; `ioctl_tsg`, the TSG device and
  its binds; `va_lo` and the allocator's own addresses past `AS_SIZE`) and
  `tests/nvdrv_service.c` (`test_ioctl3`, the TSG cases,
  `test_gmmu_own_addresses`), whose cases and values the test
  horizon_nvdrv_ounce repeats. The Switch 2 ("Ounce" in ScarletNX, src/sys/ounce), at
  this commit: `docs/platforms/nx/ounce.md` and `src/nx/loader/ounce.h`
  (an ACID's signature and key of 0x180 bytes each, its magic at 0x300),
  `src/nx/hle/services/ldr.c` and `src/nx/nn/ro.c` (an NRR's fields
  0x180 bytes further on), read for facts (src/sys/ounce/params.lisp,
  src/os/horizon/params.lisp). The system parameters of both machines,
  read for facts at this commit: `src/nx/memory/mem.c` (LAYOUT39, the
  39-bit layout of the Switch's regions after Eden's
  `k_address_space_info.cpp`; mem_layout_large_heap and
  mem_layout_ounce_alias, the Switch 2's 12 GiB heap region and 128 GiB
  alias region), `src/nx/hle/svc/svc_mem.c` (svc_get_info and its order of
  checks; pool_of and OUNCE_POOL, the 3285 MiB and 9152 MiB application
  pools), `src/nx/runtime/main.c` (npdm_layout; the NPDM's system resource
  size at 0x14), `src/nx/runtime/clock.c` (clock_rate: the Switch 2's
  31.25 MHz system tick) and `docs/platforms/nx/ounce.md`,
  `docs/platforms/nx/memory-accounting.md` (src/os/horizon/params.lisp,
  src/sys/ounce/params.lisp and machine.cmake,
  src/os/horizon/kernel/info.lisp, the tests horizon_getinfo,
  ounce_getinfo and ounce_counter). The SM86 semantics without control
  flow (src/isa/nvsass: sm86-int.lisp, sm86-pred.lisp, sm86-io.lisp, sm86-exec.lisp), at this
  commit: `src/nx/gpu/shader/sail/sm86.sail`, `gpu.sail` and `lut3.sail`
  (each operation: IADD3's carries, FLO of zero, LEA, ISETP's .EX, PLOP3,
  PRMT, the refusals of their notes); `src/nx/gpu/shader/sm86.h`
  (`sm86_uniform_guard`: the guard of a uniform ALU form, ULDC and
  ULDC.IDX is a uniform predicate); `sm86_translate.c` (`program_sr`: the
  system registers by SM53's numbers); `sm86.decode` (ULDC.IDX, opcode
  0xabb, which [NAK] does not emit for SM86); and
  `docs/platforms/nx/ounce.md` (a graphics program starts with a 128-byte
  header of version 4, word 0 `0x020c0481` for a vertex program and
  `0x000c5482` for a fragment program: tests/isa/sm53/sph.lisp; and
  "Surfaces", with `src/nx/gpu/texture/blocklinear.h`'s `g_gob_native`,
  ported from Eden's `native_tiling`, GPL-2.0-or-later: the T239's GOB
  swaps bits 5 and 6 of a byte's offset in a GOB, in
  src/dev/gpu/nvgpu/gob.lisp and tests/isa/sm53/blref.c).
  src/isa/a64/gen/enc.lisp (412 encodings), src/isa/sm53/gen/enc.lisp (252
  forms) and src/isa/nvsass/gen/sm86-enc.lisp (355 sailscaf forms plus `bra`,
  `dsetp-rr`, and `exit` aligned with [DOCUMENTSASS] `sidl-sm86.lisp`, 358
  forms total) as committed are what sailscaf writes from this commit, byte
  for byte for the sailscaf subset. The input is not pinned
  (`XSPE_SCARLETNX_DIR`): a later commit is cited here when a regeneration
  changes a file. Its PS Vita driver at commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (2026-11-29), read for facts
  and behaviour, not translated (src/sys/vita): `docs/platforms/vita/README.md`,
  `src/vita/loader/image.c` (the SELF, the SCE ELF, the relocation formats,
  the import stubs and variable references), `src/vita/runtime/process.c`,
  `process.h` and `main.c` (the memory map, the module_start chain, the
  shipped modules' places), `src/vita/hle/*.c` (what each system function
  answers), and `src/vita/hle/*.hook`, which the build reads
  (cmake/vita.cmake, tools/isagen/vnidgen.lisp, written for xspe): the NIDs, names and
  signatures of the system's functions. Copyright the ScarletNX
  contributors, GPL-3.0-or-later. Its Nintendo 3DS driver at the same
  commit `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (src/sys/ctr):
  `docs/platforms/3ds/README.md` and `ipc.md`; `src/3ds/loader/cia.c`,
  `ncch.c`, `romfs.c`, `smdh.c` (the containers, read for facts) and
  `blz.c` (BLZ, whose algorithm src/sys/ctr/loader/blz.lisp ports; its
  reference is Citra and Azahar's LZSS helpers, Copyright 2014-2026 Citra
  Emulator Project / Azahar Emulator Project, GPL-3.0-or-later);
  `src/3ds/runtime/internal.h` and `process.c` (the memory map, the
  configuration and shared pages); `src/3ds/kernel/kernel.c` and
  `thread.c` (the SVCs, the objects, the scheduler and waits, read for
  behaviour, which follows Azahar's kernel); `src/3ds/ipc/ipc.c` and
  `src/3ds/services/*.c` (srv, apt, fs, file, hid, gsp, cfg, system, ac,
  irrst, dsp, csnd, font, soc, am, frd, mic, ir, cam, swkbd, mii_selector,
  ldr and cro (the CRO format's work, ported line for line), uds (the host's
  address 02:53 and the console's IPv4 address, the refusals before Initialize and
  of a bad block, command 23h's scan channels, DecryptBeaconData's NotFound)):
  what each command answers, the applets' answers and the Mii's fields; ported from
  Azahar's services, GPL-2.0-or-later); `src/3ds/audio/dsp.c`, `source.c`,
  `mixers.c`, `mix.c`, `csnd.c` and `internal.h` (the DSP's firmware
  pipeline in high level, its shared memory and the CSND hardware, which
  src/sys/ctr/audio ports; ported from Azahar's audio_core,
  GPL-2.0-or-later); and `tools/swipc/ctr.inc`, whose check and
  layout of a CTR command src/sys/ctr/ipc/iface.lisp's `defctr-command`
  ports. The 3DS's IPC declarations (src/sys/ctr/ipc/ifaces.lisp,
  src/sys/ctr/service) were first taken from the CTR `.swipc` files
  `src/3ds/services/apt.swipc`, `file.swipc`, `fs.swipc`, `hid.swipc`,
  `irrst.swipc`, `ptm.swipc` and `srv.swipc`, which xspe kept, copied
  unchanged, until 2026-12-10.
  The A64 encodings regenerated for the FP, Advanced SIMD, crypto and
  CRC32 roots (branch a64-simd) were made from commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (2026-11-29): with the
  roots before that change it gives src/isa/a64/gen byte for byte as
  the commit above did.
  The C++ library's mutexes and condition variable
  (src/os/horizon/nn/condvar.lisp) as the cond_var family of commit
  `0f247545850ba123ba0e30045d08fa2c74bbc99e` (2026-12-14) keeps them:
  `src/nx/nn/sync.c` and `src/nx/nn/hooks.hook` (each object by its guest
  address, its bytes unread and unwritten, a std::mutex's constructor the
  compiler's, inlined; pthread_cond_* on a mutex of the family's waits as
  the condition variable's own, on any other runs the function's own
  code).
- **[SCARLETNX-DRAWS]** ScarletNX, https://github.com/scarletnx/ScarletNX, commit
  `e1ceb819bd2b48d11322bafc7852584c6c0a5c84` (2026-12-20), Copyright 2026 the
  ScarletNX contributors, GPL-3.0-or-later: `docs/dev/draw-path-rewrite.md`
  ("Measurements"), `docs/dev/gpu-draw-path.md` ("The problem", "Tried and
  dropped") and `docs/dev/draw-templates.md` ("The problem", the runs of the
  continuation draws, "Tried and dropped"), read 2026-12-23: the counts, the
  times and the dropped tries of docs/draw-facts.md, said again in our words.
  Its commits named there are in the same repository.
- **[SCARLETNX-ANDROID]** ScarletNX, https://github.com/scarletnx/ScarletNX, commit
  `0f247545850ba123ba0e30045d08fa2c74bbc99e` (2026-12-14), GPL-3.0-or-later:
  `src/android/framework`, the Java side of its Android app driver (its `android.*`,
  `org.*`, `snx.*`), translated whole by tools/dexpar/jsrc.java into src/os/android/java.
- **[SAILARM]** sail-arm, https://github.com/rems-project/sail-arm, commit
  `5416ef6b43e9527c38dc71fb752259c1d01a47e1`, the Armv9.4-A model
  (`arm-v9.4-a/src/instrs64.sail`, `v8_base.sail`): Arm's ASL translated to
  Sail, copyright Arm Limited and its authors, BSD-3-Clause-Clear.
  [SCARLETNX]'s `a64.sail` is the part of it that its subsets reach, copied
  as it is. The A64 decode clauses (the encodings of src/isa/a64/gen) and
  the pseudocode the semantics in src/isa/a64 are written from. The A64
  FP and Advanced SIMD rules of src/isa/a64/fp.lisp are `v8_base.sail`'s
  FPUnpack, FPProcessNaN(s), FPRoundBase (tininess before rounding, the
  FZ flush with IDC and UFC, round to odd), FPMulAdd, FPMulX, FPRecpX,
  FPRoundInt, FPToFixed, FixedToFP, FPConvert, FPRecipEstimate,
  FPRSqrtEstimate, FPRecipStepFused, FPRSqrtStepFused,
  UnsignedRecipEstimate, UnsignedRSqrtEstimate, AdvSIMDExpandImm and
  Reduce, read at this commit. For the
  a57 model (src/isa/a64/el.lisp, mmu.lisp, sys.lisp, sreg.lisp):
  `v8_base.sail`'s AArch64.TakeException, ExceptionClass,
  AArch64.ExceptionReturn and IllegalExceptionReturn, the
  TakePhysical*/Virtual* interrupt functions and
  PendingUnmasked*Interrupts, CheckForSMCUndefOrTrap, AArch64.CheckForWFxTrap,
  AArch64.S1Translate, S1Walk, S1DisabledOutput, S1DirectBasePermissions,
  AArch64.EncodePAR, CheckSPAlignment, AArch64.UnalignedAccessFaults and
  the timer's IsTimerConditionMet; the system registers' access rules
  from their accessor functions; `reset.sail`'s TakeReset (a cold reset
  sets OSLSR_EL1.OSLK and RMR_EL3.AA64, a warm one keeps them: the warm
  reset, el.lisp) and `stubs.sail`'s ClearExclusiveByAddress and
  SendEvent (empty: the system's, src/sys/nx/ccplex).
  For PAuth with keys (src/isa/a64/pauth.lisp): `v8_base.sail`'s
  ComputePAC, ComputePACQARMA (the round constants, Alpha, PACSub,
  PACInvSub, PACMult, RotCell, PACCellShuffle, PACCellInvShuffle,
  TweakShuffle, TweakInvShuffle, TweakCellRot, TweakCellInvRot), AddPAC,
  Auth, AddPACIA .. AddPACGA and AuthIA .. AuthDB (the keys Hi:Lo, Hi as
  key0, and SCTLR_EL1's EnIA .. EnDB), and the PAuth hints' decode clauses,
  read at this commit (2026-12-06).
- **[QARMA]** Roberto Avanzi, "The QARMA Block Cipher Family", IACR
  Transactions on Symmetric Cryptology 2017(1), pp. 4-44
  (https://eprint.iacr.org/2016/444). The test vector of QARMA-64 with the
  S-box sigma2 and 5 rounds, as `check_box[0]` of the reference code
  https://github.com/Phantom1003/QARMA64, commit
  `d8c700380cae53af30617b0798daf655093570c1` (MIT), `code/QARMA64.c`
  (`sbox_use = 2`, `qarma64_enc(P, T, w0, k0, 5)`): P fb623599da6e8127, T
  477d469dec0b8762, w0 84be85ce9804e94b, k0 ec2802d4e0a488e9, C
  c003b93999b33765. The same vector, with Arm's key0 the w0 (APxxKeyHi)
  and key1 the k0 (APxxKeyLo), is the one of QEMU's bug 1859713
  (https://bugs.launchpad.net/qemu/+bug/1859713, fixed by QEMU commit
  `de0b1bae6461f67243282555475f88b2384a1eb9`): QEMU's pauth_computepac
  with key.hi w0 and key.lo k0. The paper itself was not read (eprint
  refused the fetch): the vector is the reference code's
  *(unverified against the paper)*. tests/isa/a64/pacsem.lisp checks
  ComputePAC against it.
- **[QEMU-SYS]** qemu-system-aarch64 11.1.2 (FreeBSD package), `-M
  virt,secure=on,virtualization=on -cpu cortex-a57`: the a57 model's
  cross-check (tests/isa/a64/qsys); from the [QEMU-M68K] tree,
  `target/arm/cpu-max.c`'s `aarch64_aa32_a57_init` (from `cpu64.c`'s
  `aarch64_a57_initfn`) and `cortex-regs.c` give the ID and IMPDEF register values
  of src/isa/a64/model/a57.lisp (QEMU's MIDR is r1p0, #x411FD070; the
  Switch's r1p1, #x411FD071, *(unverified)*; QEMU's L1 data cache
  CCSIDR has 4 ways, [A57TRM]'s 2 *(unverified)*).
- **[EDEN]** Eden, https://git.eden-emu.dev/eden-emu/eden, commit
  `33bd5c78d6f4d97e7c7d6167096e798b82da2c54`,
  `src/shader_recompiler/frontend/maxwell/maxwell.inc` (copyright 2021
  yuzu Emulator Project, GPL-2.0-or-later). The Maxwell (SM53) opcode
  patterns of [SCARLETNX]'s `sm53.decode`, and through it of
  src/isa/sm53/gen/enc.lisp. Checked: each of the 257 patterns of
  `sm53.decode` whose name maps to one of `maxwell.inc`'s (`_R` `_reg`,
  `_C` `_cbuf`, `_I` `_imm`) has the same bits at this commit; the other
  nine are SHF and LEA under other names.
  At commit `bdfc5a1207d8a3e3fcb4eb18c0b79e85a52ea6c6` (2026-12-14), read
  2026-12-14 (copyright 2023 yuzu Emulator Project, GPL-2.0-or-later,
  and 2026 Eden Emulator Project, GPL-3.0-or-later):
  `src/core/file_sys/fssystem/fssystem_sparse_storage.h` and `.cpp` (a
  sparse section an IndirectStorage of two storages, 0 the data, 1 zeros),
  `fssystem_nca_file_system_driver.cpp` (OpenStorageImpl: the sparse layer
  under AES-CTR, its counter the section's start plus the place in it, no
  hash layer over a sparse section; CreateSparseStorage: no table when it
  has no entry, the data from the physical offset, the table at its
  offset from there, decrypted with the counter of its place and the
  sparse generation shifted left 16 in place of the counter's generation)
  and `fssystem_nca_header.h` (NcaSparseInfo): the sparse sections of
  src/os/horizon/loader/nca.lisp and dump.lisp, checked against a game's
  sparse NCA (its table decrypts to a tree ending at its section's size,
  its held parts' plain bytes, a RomFS's files, read at their place's
  counter, and its first IVFC level does not hash to its header's).
  Read again at commit `bdfc5a1207d8a3e3fcb4eb18c0b79e85a52ea6c6`
  (2026-12-14): `src/core/hle/service/am/lifecycle_manager.cpp` and
  `lifecycle_manager.h` (copyright 2026 Eden Emulator Project, 2024 yuzu
  Emulator Project): an application's messages at its launch,
  FocusStateChanged alone, and OperationModeChanged and
  PerformanceModeChanged only after the mode changes
  (src/os/horizon/service/am.lisp); and `src/core/hle/kernel/kernel.cpp`
  (ApplicationMemoryBlockSlabHeapSize, 20000, as [AMS]).
- **[DOCUMENTSASS]** 0xD0GF00D. *DocumentSASS*,
  https://github.com/0xD0GF00D/DocumentSASS, commit
  `dc8fd9da8771b7681d37a5994e6b11e0179b0588`, MIT licence (`LICENSE`).
  Extraction harness for NVIDIA `nvdisasm` internal SIDL instruction
  descriptions (`sm_*_instructions.txt`) and scheduling latency/pipeline
  tables (`sm_*_latencies.txt`). Read for facts only (extracted outputs are
  not committed; processed into Lisp tables): the Pascal SM60/SM61 tables
  (`src/isa/nvsass/gen/sidl-sm60.lisp`, `sidl-sm61.lisp`), extracted from
  nvdisasm 12.9 (CUDA 12.9, `/opt/cuda`) in the legacy 88-bit field-table
  format, SM89 opcode verification,
  Ada `QMMA` (`0x27A`) bitfield layout, and scheduling control-code bits
  105-125 (`src/isa/nvsass/gen/sm89-enc.lisp`, `sm89-state.lisp`), plus the SASS
  scheduling cost models and pairwise `TABLE_TRUE`/`TABLE_OUTPUT`/
  `TABLE_ANTI` matrices (GPR, UGPR, PRED, UPRED) and pipeline occupancies
  for SM89 (`src/isa/nvsass/cost/sm89.lisp`), SM86/87/88
  (`src/isa/nvsass/cost/sm86.lisp`), and SM75, SM80, SM90/90a, SM100/100a/100f,
  SM103/103a/103f, SM110/110a/110f, and SM120/120a/120f/121/121a/121f
  (`src/isa/nvsass/cost/sm*.lisp`).
- **[NAK]** Mesa's NAK, the NVIDIA compiler of Mesa,
  `src/nouveau/compiler/nak/sm70_encode.rs` (the encoder of SM70 to SM89)
  and `sph.rs`, copyright 2022-2023 Collabora, Ltd., MIT; read in the
  scarletnx/mesa fork at commit `ddccd84425715d8b60525627bcd526800b863235`
  (the file last changed in `3c253c7f2363f07bff5167cc6a51148333fc55f3`).
  The SM86 opcodes and operand fields of [SCARLETNX]'s `sm86.decode`, and
  through it of src/isa/nvsass/gen/sm86-enc.lisp. The opcodes NAK does not emit
  (FSEL, R2P, I2FP, DEPBAR and four surface forms) are ScarletNX's own,
  from programs it captured, as `sm86.decode`'s header says. Read again
  for step s2j at the same commit, facts only, nothing ported (file
  SHA-256s: `sm70_encode.rs`
  `b2c329bf674050d102c0028e2691b0f0cc74ea365ba43da0d443d6f2bf524924`,
  `sph.rs`
  `24b6c754ec0593c8d1a081b03066371a76b18a674c535766176ee9547b11d440`,
  `ir.rs`
  `745e675fc3eeef15909e71e19ff52d87fc1f5179cdcf871ce0bfca7d105f8ffa`,
  `sm70.rs`
  `be828e01acaaa1d858be76032fffe87da92ee9225453041d55d601806c63c435`,
  `hw_tests.rs`
  `ed83a9a799303c48c10673fd197306b01c5eb70952d4709ea3bb1808bd94b54b`):
  the places of the fields that the Sail does not read
  (tools/sailscaf/sm86.names: IMAD's and IPA's unwritten predicate at 81,
  IMNMX's .X, its predicates at 77 and 87 and its p and q, MOV's lane mask
  at 72), the words an assembler writes where no field gives one
  (`set_pred_dst` PT, `set_pred_src` !PT for a carry in, LOP3's !PT,
  `quad_lanes` 0xF), bit 91 (`encode_ualu_base`, "All uniform ALU requires
  bit 91 set"; `encode_alu_ureg`; `set_src_cb`'s bindless bit, the field
  cbuf-cx), the uniform register's 6 bits before SM100 (`set_ureg`), LDC's
  memory types (`set_mem_type`), IPA's modes (OpIpa: no multiply mode on
  SM70 and later), FLO's fold of zero (a divergence: src/isa/nvsass/sm86-int.lisp),
  and the header's size (SPHV4_SHADER_HEADER_SIZE, 32 words; version 4
  where sm >= 73). Checked by the test sm86_enc_nak (XSPE_REGEN,
  XSPE_MESA_DIR: a checkout of the fork at this commit).
  For SM53, read at the tag `mesa-26.2.6`: `ir.rs` (OpIAdd2, OpIAdd2X), `sm50.rs` (their encoders), `builder.rs`
  (`iadd64`) and `hw_tests.rs` (`test_op_iadd2x`, `test_iadd64`): IADD's negation with .X is the NOT of the operand,
  with no 1 of its own (src/isa/nvsass/sm53-int.lisp, INT-ADD). [MESAGM107]'s tree at that tag agrees:
  `nv50_ir_build_util.cpp`, `split64BitOpPostRA`.
- **[MESAMME]** Mesa's macro unit of the Turing and later 3D engines,
  `src/nouveau/mme/`, MIT (copyright 2022 Collabora, Ltd.); read in the
  scarletnx/mesa fork at commit `ddccd84425715d8b60525627bcd526800b863235`.
  Files and SHA-256: `mme_tu104.h`
  `01d0cb6a6598708648ed2ea7f24b82cfd47493990d4600e22e92c27b1a8d4932`,
  `mme_tu104.c`
  `f8b5b97a04ba39e8b581a6fb839a992788686628cca4781097e595d32658c835`,
  `mme_tu104_sim.c`
  `f7f2a3231537c6235b40e723729eebffd1d4a32f6687203812b513b452275d89`,
  `mme_tu104_sim.h`
  `d6dba193ab80cb779150c096ecbc0dd138342e997ea0a165cf189bf162529d1b`,
  `mme_sim.h`
  `edf2aa36f56eaee6033948905fd2e1b6c0a18eec5f9193843596e881c4849182`,
  `mme_bitpack_helpers.h`
  `5216a94c74ad369d327fb52ae1b94a59f97ffb628071e92d64154648018bdf38` and
  `tests/mme_tu104_sim_hw_test.cpp`
  `e45ab88a2c39bba8bcc1bf194ed6deceafbe3aac5a1f51f2bb5c8d4a2bfa33e6`.
  The encoding (mme_tu104_encode's fields, the words' order, the
  enumerations, MME_TU104_DRAM_COUNT) is generated by tools/isagen/mme2.lisp into
  src/isa/nvmme/gen/mme2-enc.lisp. The rules of src/isa/nvmme/mme2-insn.lisp and of
  src/dev/gpu/nvgpu/macro-mme2.lisp (load_params, load_pred, eval_alu,
  eval_out, mme_tu104_sim_core, mme_tu104_state_sim's data RAM, DMA
  methods and barrier) are facts only, written again. The hardware test's
  inputs are those of mme2_sem's cases. Checked by mme2_sim (simref.c
  runs mme2_sem's words on mme_tu104_sim_core) and mme2_regen (XSPE_REGEN,
  XSPE_MESA_DIR).
- **[NVKMME]** NVK, `src/nouveau/vulkan/nvk_cmd_draw.c`, MIT (copyright
  2022 Collabora Ltd. and Red Hat Inc.); same fork and commit as [MESAMME], file SHA-256
  `2b82e8920618cb29328f0d850b151c17324afc802c31c740cca4ceae70186a58`.
  Facts only: nvk_push_draw_state_init gives LOAD_MME_START_ADDRESS_RAM
  and LOAD_MME_INSTRUCTION_RAM_POINTER the same position in words (a
  macro's start is a word of the code RAM, src/isa/nvmme/mme2-exec.lisp), and
  sets SET_MME_DATA_FIFO_CONFIG to 4 KiB before Blackwell (the barrier's
  limit of 1024 words, macro-mme2.lisp).
- **[MESAGM107]** Mesa's codegen for Maxwell,
  `src/gallium/drivers/nouveau/codegen/nv50_ir_emit_gm107.cpp`, MIT (the
  notice of `nv50_ir_emit_gm107.cpp`, copyright 2014 Red Hat Inc.); read at
  Mesa commit `aef7195d4f0eb45087c1d3c2baa596595efe6d96` (2026-12-05), file
  SHA-256 `9f4a4781afe60ee273892d1a4e294ff37f20f4cefbdcda0956db40865a464c88`.
  Facts only, nothing ported: the places of the SM53 fields that
  ScarletNX's Sail does not read (tools/sailscaf/sm53.names): emitBRA,
  emitCAL, emitPCNT, emitPBK, emitSSY, emitPRET (a target at 20, 24 or 32
  bits; the constant buffer form's bit 5), emitCond5 (the condition code's
  test at 0), emitInsn (the guard at 16-19, none for SSY, PBK, PCNT, PRET,
  CAL and JCAL), and emitBRA's move of a target off a scheduling word;
  emitALD, emitAST, emitIPA (its modes' numbers, the IDX bit 38 when Ra is
  not RZ), emitOUT, emitPIXLD and emitS2R with emitSYS (the system
  registers' numbers), for src/isa/sm53/io.lisp; emitSHF (the condition
  code at 47, X at 49, HI at 48) and emitICMP (the test at 49, 3 bits;
  signed at 48), for int.lisp. Checked by the test sm53_witness
  (XSPE_REGEN, XSPE_MESA_DIR). At the same commit,
  `nv50_ir_lowering_nvc0.cpp`, MIT (copyright 2011 Christoph Bumiller),
  file SHA-256
  `78208c342ee274d33725a73b49a8e4a5bc9094ee5734f2318577e653784ae41b`:
  the lowering of a 64-bit SHR sets NV50_IR_SUBOP_SHIFT_HIGH only on the
  shift of the high half (line 276), the form of SHF .HI that int.lisp
  describes (Maty's answer 5 to PR 9b).
- **[ENVYGM107]** envytools' GM107 disassembler, `envydis/gm107.c`, MIT
  (copyright 2014 Red Hat Inc.); commit
  `f102b82381f3f11cee113d16374c87091db039d9` (2023-10-26), file SHA-256
  `97195e120336becb52f4aeabce28fb8ee0ead4c3f30efed10879e309eae3d3e6`. Facts
  only: the same fields as a second reading of the word (btarg_bf at 20, 24
  bits; U32_20; S24_20; T(f0f8_0), the condition code's test at 0 and the
  names of its 32 values; which flow instructions print a predicate; the
  "ld", "st", "ipa", "out", "pixld" and "mov" lines of the attribute and
  system value instructions, sys_sr's names, tabefe8_0's PIXLD values;
  SHF's ON(47, cc) and T(5cf8_0) at 48, 2 bits: none, hi, x, xhi; ICMP's
  T(5b60_0) at 49 and T(5c30_0) at 48).
  Checked by sm53_witness (XSPE_ENVYTOOLS_DIR).
- **[MESANVC0]** Mesa's nvc0 driver,
  `src/gallium/drivers/nouveau/nvc0/nvc0_program.c`, MIT (copyright 2010
  Christoph Bumiller); read at Mesa commit
  `aef7195d4f0eb45087c1d3c2baa596595efe6d96` (2026-12-05), file SHA-256
  `f5b42889c591b69032cc0048f32459760b867e6426b6b10c7dd69f8746775a76`. Facts
  only: where nvc0_vtgp_gen_header and nvc0_fp_gen_header put the
  shader program header's map bits for an attribute word (type 1: input
  word a at hdr[5 + a / 32], output word a at hdr[13 + (a - 0x10) / 32];
  type 2: two bits for a generic, colour or texture word), and the words
  of maxwell_sph's headers (hdr[0], hdr[5], hdr[18], hdr[19]).

- **[LZ4BLOCK]** Y. Collet. *LZ4 Block Format Description*,
  `doc/lz4_Block_format.md` of https://github.com/lz4/lz4, tag `v1.10.0`
  (commit `ebb370ca83af193212df4dcbadcc5d87bc0de2f0`), BSD-2-Clause. The
  block format src/os/horizon/loader/lz4.lisp decodes and
  tests/os/horizon/nxpack.c writes (sequences, the end rules).
- **[AAELF64]** Arm. *ELF for the Arm 64-bit Architecture (AArch64)*,
  `aaelf64/aaelf64.rst` of https://github.com/ARM-software/abi-aa, commit
  `47ff1c95a125e34ada367b497684e5b3fd4670a9`. The dynamic relocations
  (5.7.12) src/os/horizon/loader/relocate.lisp applies.
- **[AADWARF64]** Arm. *DWARF for the Arm 64-bit Architecture (AArch64)*,
  `aadwarf64/aadwarf64.rst` of https://github.com/ARM-software/abi-aa
  (2024Q3), "DWARF register names": X0-X30 are 0-30 and SP is 31, the
  number src/lib/cfi.lisp reads an AArch64 CFA by (src/core/abi.lisp's
  `a64` names). *Section unverified.*
- **[ALLIPC]** `all_ipc.json`, the user's own table of Horizon's IPC
  interfaces (the Switch's and the Switch 2's): 548 entries (513
  interfaces, some given twice), 8147 commands, each with its id, its name,
  the firmware versions that have it (since, until) and whether only the
  Switch or only the Switch 2 has it; no layouts. The file
  `~/mb/all_ipc.json` on the maintainer's machine, 827414 bytes, SHA-256
  `7c2db1de5e91b8cf58edee5584122f4a53069444d04f5bfda6c2e06e77ce893d`,
  dated 2026-09-03. The declarations in src/os/horizon/service/stubs were
  first taken from it (2026-12-10): the interfaces and commands that the
  .swipc files did not have, their names, their service names, and the
  versions in each declaration's `:firmware`. It is not tracked: the
  declarations are the source and are edited by hand.
- **[SWGHIDRA]** Switch-Ghidra-Guides by borntohonk,
  https://github.com/borntohonk/Switch-Ghidra-Guides, commit
  `5732ea48463db991eee2db49a70b9006254c934e` (2026-11-14), MIT License,
  Copyright (c) 2026 borntohonk. Its `ipc_json_dumps`: the IPC servers of
  the system modules of the Switch's firmware 23.0.1 and 22.5.0
  (`ns1/23.0.1`, `ns1/22.5.0`, programs and applets), of the Switch 2's
  23.0.1 (`ns2/23.0.1`) and of two SDKs (`sdk_22.2.0.json`,
  `sdk_22.2.8.json`): each command's raw bytes in and out, pid, buffer
  attributes and fixed sizes, handles and objects. The layouts of the
  declarations in src/os/horizon/service/stubs were first taken from it
  (2026-12-10): the Switch's newest firmware first, the Switch 2's first for
  a Switch 2-only command (`:layout` names the dump; `:note` gives where the
  two firmwares differ). Not tracked either.
- **[SWITCHBREW]** Switchbrew, https://switchbrew.org/wiki, the pages
  "NSO", "NRO", "NPDM" and "SVC" as of 2026-12-02, "IPC Marshalling"
  and "Error codes" as of 2026-12-03, "Rtld" as of 2026-12-06, and "NRR"
  (the header and the certification's layout) and "RO services" (the
  commands of ldr:ro and ro:1, the NRR kind that each takes) as of
  2026-12-07, and for src/dev/net/bt and src/sys/nx/soc (raw wiki text, read
  2026-12-08): "Bus services" (SHA-256 4d86a57d68a50bff849635341c522a66d0dcb413939fb8a2e5c694177b182814:
  UART port 1 is UART-D for Bluetooth, the IPortSession commands, the
  pads BtRst PH4, ApWakeBt PH3, BtWakeAp PH5), "Bluetooth Driver
  services" (SHA-256 face45ed06457380ea72cac19a51ea7b400a1e73493ec034262ac3f2d25d3533:
  a console's hcitool output, HCI and LMP version 8, subversion 2409h,
  manufacturer 15, the features of pages 0-2; the BCM4356A3 patch names;
  the vendor commands used at run time), "Hardware" (SHA-256
  e74db92428b409efc67dac284e10f9e574a4c82bbf7399098a3c46fed715a6cc: the
  BCM4356XKUBG) and "BTM services" (SHA-256
  044b003dd72a72b9debbab0605f49c762469957a428a8ce74ed8a351ac11dc82)
  (a wiki: no revision is pinned, the
  facts are checked against [SCARLETNX]'s loader.c, hos.svc, ipc.c and
  result_codes.inc). The executable formats of src/os/horizon/loader, the
  SVC numbers, the message format and the results of src/os/horizon/ipc.
  For tools/emummc, read 2026-12-04: "Flash Filesystem" (revision 15580:
  the user area's GPT partitions of the 32 GB eMMC, their offsets, sizes,
  type GUIDs and BIS keys, the backup header at 747BFFE00h; BOOT0's BCTs,
  package1 and keyblobs, BOOT1's safe mode package1; AES-XTS with
  4000h-byte sectors and the big-endian tweak; BCPKG2's BootConfig then
  package2, from 0100000000000819 and 010000000000081A, or 081B and 081C
  with exFAT), "NCA" (revision 15590: the header's XTS and its fields, the
  section headers) and "Package1" (revision 15594: Erista's header, its
  build date at 10h; Mariko's at 170h). The facts were checked against a
  firmware's NCAs (every header decrypts to NCA3, its RomFS files read).
  "Cryptosystem" *(unverified: not read here)*: the BIS keys from the
  device key (kek = AES-D(AES-D(device key, aes_kek_generation_source),
  bis_kek_source), key = AES-D(AES-D(kek, aes_key_generation_source),
  bis_key_source_02), ECB, BIS key 3 the same as 2) as tools/emummc derives
  them; the chain was checked instead against a console's keys file
  (its device_key, keyblob_key_00 and bis_key_00/02 follow from it).
  For tools/emummc's PRODINFO, read 2026-12-08 (raw wiki text):
  "Calibration" (CalibrationBinary: the header's fields, every body
  field's offset and size, the 9.0.0+ fields, the values of
  ProductModel, LcdVendorId, BatteryVersion and
  ConsoleSixAxisSensorModuleType; the CRC-16 at a block's end and its
  table; CalibrationFile a FAT12), "Flash Filesystem" (PRODINFO and
  PRODINFOF with BIS key 0), "SPL services" and "Secure Monitor"
  (GenerateSpecificAesKey's arguments). Checked against [AMS]: the block
  sizes Atmosphère checks are the distance from a field to the next one.
  "Settings services", read 2026-12-08: set:cal 21 GetEticketDeviceKey
  (the extended 240h-byte key, else the 220h one; from calibration
  version 9 a key generation after it), 15 GetEticketDeviceCertificate
  (Rsa2048DeviceCertificate, 240h), the device id read at C6h of a device
  certificate.
  Read 2026-12-14 for src/os/horizon/loader: "NCA" (the section header's
  SparseInfo at 148h: the table's offset and size, its BucketTreeHeader
  "BKTR", the version and the entry count, the physical offset, the
  2-byte generation).
- **[T210TRM]** NVIDIA. *Tegra X1 Mobile Processor Technical Reference
  Manual*, DP-07225-001_v1.3p (version 1.3p), PDF, SHA-256
  d92d9f41be6318234be21d2abc02e0539abc0224dbb7eabd4f8e3d74667aac78.
  Not in the tree and never committed (its licence); a copy given by the
  maintainer. Cited by section. The Switch's T210 as src/sys/nx/soc and
  src/dev/soc/tegra model it: CAR (chapter 5), the DFLL (CL-DVFS), the display
  controller and host1x; the SPI controller (chapter 37: 37.1-37.2 its
  modes, packing, byte and bit order, PIO transfers and interrupts, 37.3
  its registers and reset values; src/dev/soc/tegra/spi.lisp), SPI1-4's
  windows (2.1, Table 1, "SPI 2B-1" to "SPI 2B-4") and interrupts 59, 82,
  83, 93 (3.2, Tables 8 and 9). The UART (chapter 36: 36.1 its FIFOs,
  the RTS/CTS flow control and the modem lines, 36.2.21 and 36.3 its
  registers, reset values, IIR codes and priorities (Table 232), the
  RX and TX triggers, the RX timeout and EORD; src/dev/soc/tegra/uart.lisp),
  UART-A to E's windows (2.1) and the interrupts of A to D, 36, 37, 46,
  90 (3.2); E has none listed. The FIFO is "36 deep" in 36.1's feature
  list and 32 deep by RX_FIFO_TRIG's range: the model takes 32
  *(unverified which is right)*. The APB DMA (21.2.5 its global
  registers, 21.2.6 a channel's: CSR, STA, DMA_BYTE_STA, CSRE, AHB_PTR,
  AHB_SEQ, APB_PTR, APB_SEQ, WCOUNT, WORD_TRANSFER, their reset values and
  the REQ_SEL numbers, UART-D 19; src/dev/soc/tegra/apbdma.lisp).
- **[NXDMESG]** fluxcoil wiki. *software:dmesg:aarch64_nintendo_switch*, a
  Nintendo Switch's Linux boot log,
  https://fluxcoil.net/wiki/software/dmesg/aarch64_nintendo_switch (read
  2026-12-07; the page has no version). Its line `nouveau 57000000.gpu:
  NVIDIA GM20B (12b000a1)`: the GM20B's NV_PMC_BOOT_0 (src/dev/soc/tegra/gm20b.lisp).
  The same value in a Jetson Nano's log,
  https://linux-hardware.org/?log=dmesg&probe=1ccd6eee0e (read 2026-12-07).

- **[PTXISA]** NVIDIA. *Parallel Thread Execution ISA*, version 9.5,
  https://docs.nvidia.com/cuda/parallel-thread-execution/index.html (the
  page has no date; read 2026-12-05). Section 9.7.3, the single-precision
  instructions: the error bounds and special-value tables of `rcp`,
  `rsqrt`, `sqrt`, `sin`, `cos`, `lg2` and `ex2` `.approx.f32` (9.7.3.13
  to 9.7.3.21), and `.sat` and `.ftz`. The bounds of SM53's MUFU
  (src/isa/sm53/fpu.lisp, core's FAPPROX), for the instruction NVIDIA's
  compiler makes of each, and the reason mle's float policy refuses MUFU
  (src/isel/spv.lisp): no bound of [VKSPEC] is as tight.

### PlayStation Vita (src/sys/vita)

- **[VITADEVWIKI]** The PS Vita developer wiki, https://wiki.henkaku.xyz/vita,
  the pages "SELF File Format", "SCE ELF", "System File Object (SFO) (PSF)"
  and "ScePower" as of 2026-12-02 (a wiki: no revision is pinned; the
  formats are checked against [SCARLETNX]'s image.c and the games' files).
  The SELF header's offsets and segment infos, the module info, the import
  and export tables, the relocation entry formats, param.sfo.
- **[VITAHEADERS]** vitasdk, vita-headers, https://github.com/vitasdk/vita-headers,
  MIT. `include/psp2/kernel/*.h`, `io/*.h`, `ctrl.h`, `display.h`, `rtc.h`:
  the structures, flags and error codes of the system's functions; `db/360/*.yml`
  (firmware 3.60): the names of the NIDs that [SCARLETNX]'s .hook files do
  not have (sceKernelGetStdin, sceKernelGetStdout, sceKernelGetStderr,
  sceKernelGetModuleInfoByAddr, _sceUlobjMgrRegisterLibultProtocolRevision,
  sceDisplayGetVcount), looked up as of 2026-12-02. [SCARLETNX]'s NIDs are
  vita-headers'. `include/psp2/gxm.h` at commit
  `c00157c2abd6dfa05c126e7f2f4efb29e8431ba6` (2026-12-02): SceGxm's error
  codes and enumerations (texture, colour, depth and attribute formats and
  their swizzles, the texture types, filters and address modes, depth and
  stencil functions and operations, cull, polygon, region clip and primitive
  modes, blend factors and functions, the parameter categories, types and
  semantics) and its structures' layouts (src/isa/gxm, src/sys/vita/hle/gxm.lisp).
  At commit `c00157c2abd6dfa05c126e7f2f4efb29e8431ba6`
  (2026-11-11): `db/360/*.yml`, the 717 names of src/sys/vita/nidmore.lisp;
  `include/psp2/fiber.h`, `touch.h`, `motion.h`, `ctrl.h`, `common_dialog.h`,
  `message_dialog.h`, `ime_dialog.h`, `savedata_dialog.h`, `apputil.h`,
  `registrymgr.h`, `sysmodule.h`, `audioout.h`, `audioin.h`, `ngs.h`,
  `net/*.h`, `np/*.h`, `kernel/modulemgr.h`, `io/dirent.h` and
  `psp2common/kernel/*.h`: the structures, constants and error codes of the
  functions in src/sys/vita/hle.
- **[VITATOOLCHAIN]** vitasdk, vita-toolchain, https://github.com/vitasdk/vita-toolchain,
  `src/sce-elf.h` (MIT): the layouts of `sce_module_info_raw`, the import
  and export entries (`sce_module_imports_raw`, `_short_raw`,
  `sce_module_exports_raw`) and the relocation entries.
- **[AAPCS32]** Arm. *Procedure Call Standard for the Arm Architecture*,
  `aapcs32/aapcs32.rst` of https://github.com/ARM-software/abi-aa (2024Q3):
  6.1.2 (the base standard's parameter passing), 6.5 (the VFP variant's
  co-processor registers, back-filling), the results' places, as
  tools/isagen/vnidgen.lisp lays the HLE's arguments out.
- **[AAPCS64]** Arm. *Procedure Call Standard for the Arm 64-bit
  Architecture*, `aapcs64/aapcs64.rst` of https://github.com/ARM-software/abi-aa
  (2024Q3): 6.4 (the integer arguments in X0-X7, the result in X0), 6.1.1
  (IP0 and IP1, X16 and X17, which a veneer may change), as the nn hooks read
  and give the SDK's arguments (src/os/horizon/nn).
- **[AAELF32]** Arm. *ELF for the Arm Architecture*, `aaelf32/aaelf32.rst` of
  the same repository (2024Q3), 5.6: the relocation codes
  src/sys/vita/loader/reloc.lisp applies (ABS32, REL32, PREL31, the
  branches, MOVW and MOVT in A32 and Thumb, TARGET1, TARGET2, V4BX).
- **[ARMARM]** Arm. *Arm Architecture Reference Manual for A-profile
  architecture*, DDI 0487 K.a: TPIDRURO (CP15 c13, c0, 3), the user
  read-only thread ID register the Vita's kernel points at a thread's TLS.
- **[FFMPEG]** FFmpeg 9.0.2 (the release cpmfile.json pins, its hash
  there), LGPL-2.1-or-later, `libavcodec/atrac9tab.h`: ATRAC9's sample
  rates by index (`at9_tab_samplerates`), samples a frame
  (`at9_tab_sri_frame_log2`) and channel layouts (`at9_block_layout`),
  which src/sys/vita/hle/audiodec.lisp reads from a configuration word;
  `libavcodec/atrac9dec.c`: the extradata it takes (12 bytes, the
  configuration at 4) and the block size.
- **[C99]** ISO/IEC 9899:1999, *Programming languages - C*, 7.19.6.1 (the
  fprintf conversions f F e E g G a A, their flags, width and precision),
  which src/sys/vita/hle/clib.lisp's formatted output follows; checked
  against the host's libc on 13 formats (tests/sys/vita/sys.s).

### The PS Vita's GPU shaders (src/isa/usse, src/isel/ussegrv.lisp)

- [SCARLETNX-BANS] ScarletNX at commit `9ef32632dafe236dc06939e93b9ac1e3a4e366fd`,
  `src/common/gpu/vk/extension_bans.txt` (its driver ban table), with
  `extension_bans.c` and `.h` (how a line is read and matched),
  `cmake/vk_extension_bans.cmake`, `tests/vk_extension_bans.c` and
  `docs/dev/development.md` "Driver bans". ScarletNX is GPL-3.0-or-later
  (its LICENSE: the GNU GPL version 3), as xspe is. Used as facts, not
  code: xspe's table (tools/ctil/resolute/vulkan/bans.h) holds the lines
  whose key the presenter or the translated programs use, each with its
  ScarletNX line number, ScarletNX's own source for it (Dolphin, ANGLE,
  yuzu, Eden, ScarletNX issues, Amberlith runs) and what breaks; the
  numbering of each driver's versions (NVIDIA A<<22|B<<14|C<<6|D, Intel's
  Windows driver its last two numbers N3<<14|N4, MoltenVK
  A*10000+B*100+C, the rest VK_MAKE_VERSION) and the driver names of each
  VkDriverId are ScarletNX's. The matching code is xspe's own. Taken:
  lines 85, 86 (OpConvertSToF, OpConvertUToF off on Turnip: xspe has no
  other way yet, said), 87-90 (Fma, OpImageSampleExplicitLod), 163, 164
  (VK_EXT_custom_border_color), 190-192 (extendedDynamicState,
  VK_DYNAMIC_STATE_CULL_MODE on Mali), 195-197 (primitiveRestartEnable),
  198-200 (VkViewport.minDepth), 201 (VK_FORMAT_D32_SFLOAT), 202, 203
  (vkCmdClearAttachments), 208 (VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT), 216
  (vkCmdCopyImageToBuffer), 217 (VK_MEMORY_PROPERTY_HOST_CACHED_BIT on
  Mali), all "warn" but 85 and 86. Not taken: the lines about what xspe
  does not use (timeline semaphores, geometry shaders, transform
  feedback, clip and cull distances, scaled vertex formats, compute,
  topology as dynamic state, 32 vertex bindings, the rasterizer discard
  state), the "prefer" lines (no plan takes a driver's preference yet),
  and line 132 (vkCreateGraphicsPipelines off on NVIDIA on unix: pipelines
  made from several threads at once; xspe makes them on one thread).
- [SCARLETNX] at commit `9ef32632dafe236dc06939e93b9ac1e3a4e366fd`
  (2026-11-29), its `src/vita/gpu/`: `usse.decode` (the encodings, which
  are Vita3K's patterns: written as src/isa/usse's DEFUSSE strings),
  `sail/usse*.sail` (what each instruction computes, the operand decode of
  each: written by hand as the OPS- functions and bodies), `usse.c` (the
  operand model: banks, doubled registers, the internal registers, the
  swizzle tables, loads, stores, packing, repeats, predicates, the walk of
  a program's blocks, the GXP interface), `usse_constants.inc` (the
  FPCONSTANT tables), `gxp.h` (the GXP layout), `sail/usse_mem_spirv.h`
  (the gather's register layout and weights). GPL-3.0-or-later; ScarletNX
  ported them from [VITA3K] (GPL-2.0-or-later). The viewport transform of
  the vertex outputs (`usse.c` vertex_outputs, `render.c` its push
  constants): with the viewport on, Vulkan's viewport from GXM's x and y
  offsets and scales, and z' = zscale z + zoffset w in the program; off,
  x' = 2 x / width - 1 over the target, y' alike, and z' = w: xspe does
  the same. No other source gives these; *(unverified)*: the user took
  ScarletNX as the source for them (2026-12-03). ScarletNX makes the
  depth transform in the program only (`render.c`: the viewport's depth
  range 0..1, z in UssePush); xspe's second form puts it in the viewport's
  depth range with clip z in [-w, w], VkPipelineViewportDepthClipControl-
  CreateInfoEXT's negativeOneToOne ([VKXML]: VK_EXT_depth_clip_control),
  with VK_EXT_depth_range_unrestricted for a range past [0, 1]. No driver
  bug with either form is known from a source; [SCARLETNX-BANS]'s lines
  198-200 (VkViewport.minDepth above maxDepth, said on three drivers)
  touch form 1, which sets minDepth above maxDepth where GXM's z scale is
  negative. A fragment program with GXP flag 7
  (FRAGCOLOR_USED, `usse.c` 1295-1314: `reads_color`) starts with its
  pixel's colour in O0-O3 in the output type (varyings byte 10), read as a
  SubpassData input attachment (InputAttachmentIndex 0) at (0, 0);
  `render.c` (color_layout, its draw: 2119-2183) reads colour target 0 in
  place with VK_KHR_dynamic_rendering_local_read: the target in GENERAL with
  INPUT_ATTACHMENT usage, the input attachment written with the draw's
  set, and a by-region barrier (colour attachment writes to input
  attachment reads) before such a draw. xspe's presenter does the same,
  the target in GENERAL only in a pass whose draws read it
  (src/present/frame.lisp present-pass), the input attachment in set 0
  with the textures by the planner's plan (src/isa/vk/sampler.lisp
  VK-EMIT-DESCRIPTORS: pushed, or a set written and bound), the barrier
  host_vkp_read_barrier (tools/ctil/resolute/vulkan/present.c); the
  Khronos validation layer (Vulkan SDK on fbsd-srv, 2026-12-03) finds no
  error in vita_gxm's three scenes on the GT 1030 and on lavapipe.
- [VITA3K] at commit `f68b6ee` (2026), read for facts: the patterns of
  `vita3k/shader/src/usse_translator_entry.cpp` for SOP3, I8MAD, VLDST,
  SMP, PHAS, NOP, BR, SMLSI, SMBO, KILL, LIMM, DEPTHF and SPEC (tests/isa/usse
  checks the fixed bits of ours against them); `translator/alu.cpp` sop3
  (its operands, selectors, complements and operations); `translator/data.cpp`
  vldst (the store: op 2, src2 the data, the address and REG_INDEX_BASE);
  `translator/texture.cpp` smp (sb_mode 2 ".info", dim 3 a cube). Vita3K
  has no semantics for I8MAD, I8MAD2, a call or a return: xspe refuses them.
- No document of the SGX's USSE from Imagination is used: none is public.
  What no source gives is marked *(unverified)* in the files.
- **[SGXGAPS]** *Open gaps, not sources*: the SGX543MP4+'s timings, which
  src/isa/usse/cost.lisp uses as a GPU host's cost model (XSPE_GPU=sgx).
  Neither [SCARLETNX] nor [VITA3K] models them, and no Imagination
  document of the SGX is public. Every row is *(unverified)*, from the
  vendor's public statements as remembered: four cores, each with four
  USSE2 pipelines of two F32 lanes a clock and two texture units; the
  Vita's GPU clock of 111 MHz (homebrew sets it from 41 to 222 MHz); the
  costs of a draw command, a state change, a vertex and an upload. To
  close: measure on a Vita (a homebrew program that times draws and
  programs of known lengths).

### Color Computer and MC-10 (src/isa/mc6847, src/sys/coco, src/sys/mc10)

- **[MC6847]** Motorola. *MC6847 MOS Video Display Generator (VDG)*, 1984, as
  scanned at
  https://archive.org/details/Motorola_MC6847_MOS_Video_Display_Generator_1984_Motorola.
  xspe takes the display modes from it: how many dots and scan lines an element
  has, its colours, and what the pins A/G, GM2 to GM0 and CSS choose.
- **[MC6883]** Motorola. *SN74LS783 / MC6883 Synchronous Address Multiplexer*,
  advance information, as scanned at
  https://archive.org/details/Motorola_MC6883_Synchronous_Address_Multiplexer_Advance_Sheet_19xx_Motorola.
  "VDG Address Counter" (page 8, 4-637 of the data book) and figure 5 (page 9)
  say where a line of the CoCo's picture begins in memory: a counter that F6 to
  F0 load in the vertical blanking, whose row bits go on after 12, 3, 2 or 1
  lines by the bits V2 to V0; the programming guide (4-644) when a new F6 to F0
  counts: "during the TV vertical synchronization pulse".

### TMS9918A (src/isa/tms9918a, src/dev/video/tms9918)

- **[TMS9918A-DM]** Texas Instruments. *TMS9918A/TMS9928A/TMS9929A Video Display
  Processors Data Manual*, November 1982, as scanned at
  https://www.cs.columbia.edu/~sedwards/papers/TMS9918.pdf. Page 2-11: the
  status register, two sprites that meet (2.3.2) and the fifth one, which is
  told while "the frame flag is equal to a 0" (2.3.3). Page 2-16: "Whenever a
  pixel in a Sprite Plane is transparent, the color of the next plane can be
  seen through that plane".
- **[TMS9918A-SY]** Sean Young. *Texas Instruments TMS9918A VDP*, version 0.4.2,
  September 2002, https://www.smspower.org/uploads/Development/tms9918a.txt,
  from tests on the chip. What two and three mode bits together show (3.5 to
  3.7), which the manual does not have. Its mode 2 is the bit M3 of the manual,
  in register 0, and its mode 3 the bit M2.

### Atari 2600 (src/sys/a2600)

- **[VCSFACTS]** dbhq. *Atari 2600 fact sheets*: bus.md, cartridge.md,
  region.md, riot.md, suite.md and tia.md of the 6502 repository,
  https://github.com/dbhq-uk/6502, commit
  `59a2d86a7ccc47826793d1158200e83492d42064` (2026-10-15), MIT licence. Each fact
  in them carries its own tag, to the entries below (SPG, Towers, 2K6SPECS,
  MCS6532, the suite) or marks itself an inference or a guess. xspe reads the
  sheets for the resolutions of the ambiguities and the worked examples: the
  decode of the console's three address lines and every mirror, the order
  inside a cycle (all three colour clocks before the access), the WSYNC
  halt's rules, RSYNC's restart three clocks after its write, the residue's
  power-on value, the timer's readings and its re-arm, the region's clocks
  and line counts, the picture window's choice, the input ports' worked
  example. Our description is written from the sheets and the primary
  sources, not translated from any emulator's code.
- **[SPG]** Steve Wright, Atari. *Stella Programmer's Guide*, 3 December 1979,
  reconstructed by Charles Sinnett (1993) and put into HTML by B. Watson
  (2001), http://www.alienbill.com/2600/101/docs/stella.html (the copy at
  https://www.atariage.com/2600/programming/2600_101/docs/stella.html, read
  2026-12-05). The television protocol (a frame of 262 lines, 228 colour
  clocks a line, 76 CPU cycles, the VSYNC, VBLANK and overscan lines), the
  register tables, WSYNC and RSYNC, the PIA chapter (the timer's four
  intervals and its underflow, the RAM, the switches, the controllers) and
  the TIA 1A hardware description (the clock divider, the write's cycle, the
  input ports and their latches).
- **[TIAHWNOTES]** Andrew Towers. *Atari 2600 TIA Hardware Notes*, version
  1.0, 6 March 2003, written from the TIA-1A schematics (Copyright (C) Andrew
  Towers 2003), https://www.atarihq.com/danb/files/TIA_HW_Notes.txt. The
  horizontal counter (57 counts of four colour clocks, the line's events),
  the object position counters and their strobes, HMOVE's extra blank.
- **[MISSINGNO]** Andrew O'Neil (ajoneil). *missingno*, the Atari
  2600 system of the MissingNo emulator,
  https://github.com/ajoneil/missingno, commit
  `1c54ae97480f0d5fde17da7e0960dbc868fdaf5f` (2026-10-13), MIT licence.
  The TIA model the suite's ROMs are fitted to: each object's ÷4 two-phase
  ring with its one-wrap START-pending latch, the NUSIZ copy decodes, the
  player's pattern scan, the missile and ball width gates, HMOVE's
  more-motion latch with its ripple comparator, and the timing of the
  writes' commits. The suite's own ROMs measure each of those behaviours;
  xspe reads this implementation for how the measures fit together, and it
  writes the behaviour from the sheets ([VCSFACTS]) and the hardware notes
  ([TIAHWNOTES]) that the reference also cites. The sound channels
  (src/dev/audio/tiasound) are described after its `tia/audio.rs`: the 5-bit
  noise register, the 4-bit pulse register and the decodes between them.
- **[2K6SPECS]** Martin Korth (nocash). *Atari 2600 Specifications*,
  https://problemkaputt.de/2k6specs.htm (read 2026-12-05). The memory
  mirrors, the cartridge slot, the joystick ports, the paddles' pot and
  capacitor with their measured 380 scanlines, the vertical timing, the
  console switches; the sound ("AUDC Pattern Shapes": the sixteen waveforms,
  which dev_tiasound compares, their repeats, the 18 and 13 clocks of the
  divider by 31; the clock at DOTCLK/114).
- **[STELLA-TIA]** The Stella Team. *Stella*,
  https://github.com/stella-emu/stella, commit
  `33161dbaa9c4fcb6002a0ff95adcf7461c783fa7` (2026-12-22), GPL-2.0,
  `src/emucore/tia/AudioChannel.cxx`. Facts only, nothing copied: its
  channel has the two registers of [MISSINGNO] and gives the same waveforms.
- **[MCS6532]** Commodore Semiconductor Group (MOS Technology). *6532
  (Memory, I/O, Timer Array)* data sheet, dated 2/81,
  http://www.6502.org/documents/datasheets/mos/mos_6532_riot.pdf; and MOS
  Technology, *MCS6532* preliminary data sheet, February 1977,
  http://www.6502.org/documents/datasheets/mos/mos_6532_riot_preliminary_feb_1977.pdf
  (Figure 5: the count's fall, its underflow cycle and the readings of 52 at
  divide by 8). The RIOT's pins, its register decode by address bit, its
  ports and their direction registers, the timer, the flag register and the
  PA7 edge.
- **[FSM]** Atari Inc. *Atari Video Computer System Field Service Manual,
  Model 2600/2600A Domestic (M/N)*, FD100133 Rev. 02, 1983,
  http://www.atariguide.com/pdfs/Atari_2600_VCS_Domestic_Field_Service_Manual.pdf.
  The console switches on port B, the joystick ports' wiring, the paddle
  lines' 68 nF capacitors, and the RIOT's IRQ pin left unconnected.
- **[HORTON]** Kevin Horton. *Cart Information*, version 6.00, 18 April 1997,
  https://atariage.com/2600/programming/bankswitch_sizes.txt. The cartridge
  sizes: 2 KiB and 4 KiB boards by their image's size, the window at $1000
  and a 2 KiB board's A11 left unconnected.

### Atari Jaguar (src/sys/jaguar)

- **[JAG-SRM]** Atari Corporation. *Jaguar Software Reference Manual*, Version 2.4
  (`jag_v8.pdf`, 26 February 1995): 24-bit MC68000 memory map (2 MiB DRAM
  `$000000`–`$1FFFFF`, 6 MiB Cartridge ROM `$800000`–`$DFFFFF`, 128 KiB Boot ROM
  `$E00000`–`$E1FFFF` mirrored at `$000000` when `MEMCON1.ROMHI=0`, Tom
  `$F00000`–`$F0FFFF`, Jerry `$F10000`–`$F1FFFF`), Tom registers (`MEMCON1/2`,
  word-swapped `OLP` `$F00020`, `VMODE` CRY16/RGB16 R5-B5-G6/VARMOD, `BG`,
  `BORD1/2`, `HC`/`VC`, `VI`, `PIT0/1`, `INT1`/`INT2` user vector `$40` on IPL 2,
  256-entry CLUT `$F00400`), Object Processor 64-bit phrase descriptors (Bitmap
  Type 0/1, GPU Type 2, Branch Type 3, Stop Type 4, hardware `DATA`/`HEIGHT`
  updates), Blitter (`A1`/`A2`/`B_CMD`/`B_COUNT`/`B_PATD` `$F02200`), GPU SRAM
  (`$F03000`) and `G_CTRL` (`$F02114`), and Jerry (`JPIT1/2`, `J_INT`,
  `JOYSTICK`/`JOYBUTS`, DSP SRAM `$F1B000`, `D_CTRL` `$F1A114`) (`src/sys/jaguar`).
- **[VJJAG]** Virtual Jaguar (`src/{tom,jerry,blitter,objectp,dac}.cpp`, GPL-3.0):
  cross-check for Tom `OLP` 68000 word swap, CRY16 chromaticity/luminance
  conversion, `INT1` write-to-clear latch bits 12..8, and `JOYBUTS` NTSC bit 4
  (`src/sys/jaguar/tom.lisp`, `src/sys/jaguar/jerry.lisp`).

### AArch32 (src/isa/a32: the Switch's Cortex-A57, the PS Vita's Cortex-A9, the DS's ARM7TDMI and ARM946E-S, the 3DS's ARM11 MPCore)

- **[INSTRS32]** sail-arm's AArch32 instructions,
  `arm-v9.4-a/src/instrs32.sail` at [SAILARM]'s commit
  `5416ef6b43e9527c38dc71fb752259c1d01a47e1` (copyright Arm Limited and its
  authors, BSD-3-Clause-Clear). The decode clauses `tools/sailscaf --arm32`
  makes src/isa/a32/gen/enc.lisp from (1020 encodings: the roots of
  `tools/sailscaf/a32.roots`), and the decode and execute functions the
  semantics are written from, which gen/stubs.lisp quotes.
- **[ARMARM7]** Arm Limited. *ARM Architecture Reference Manual, ARMv7-A
  and ARMv7-R edition*, ARM DDI 0406C.d, 2018.
  https://developer.arm.com/documentation/ddi0406/cd/. The ARMv7-A the a9
  model is (src/isa/a32/model/a9.lisp): PL0's CP15 registers (B4.1), the
  VFPv3 and Advanced SIMD pseudocode where ARMv8 changed it (FPRecipStep,
  FPRSqrtStep not fused: A2.7.6; the FPSCR's Len and Stride: A2.7.4), the
  exclusive monitors (A3.4).
- **[ARMARM-A]** Arm Limited. *Arm Architecture Reference Manual for
  A-profile architecture*, ARM DDI 0487 (the AArch32 chapters, G and
  J1; [INSTRS32] is its Armv9.4-A pseudocode in Sail).
  https://developer.arm.com/documentation/ddi0487/. The a57 model's ARMv8.0
  AArch32 (src/isa/a32/model/a57.lisp).
- **[A9TRM]** Arm Limited. *Cortex-A9 Technical Reference Manual*, revision
  r4p1, ARM DDI 0388I, 2012.
  https://developer.arm.com/documentation/ddi0388/i/. The Cortex-A9's
  implementation choices: no generic timer, no hardware divide, the CP15
  registers PL0 reaches.
- **[A9FPU]** Arm Limited. *Cortex-A9 Floating-Point Unit Technical
  Reference Manual*, revision r4p1, ARM DDI 0408I, 2012.
  https://developer.arm.com/documentation/ddi0408/i/. VFPv3-D32 with the
  half-precision conversions; no trapped FP exceptions (the FPSCR's enables
  RAZ/WI); the short vectors not supported.
- **[A9NEON]** Arm Limited. *Cortex-A9 NEON Media Processing Engine
  Technical Reference Manual*, revision r4p1, ARM DDI 0409I, 2012.
  https://developer.arm.com/documentation/ddi0409/i/. The Advanced SIMD
  the a9 model has, with its half-precision conversions.
- **[A57TRM]** Arm Limited. *Cortex-A57 MPCore Processor Technical Reference
  Manual*, revision r1p3, ARM DDI 0488H, 2016.
  https://developer.arm.com/documentation/ddi0488/h/. The a57 model: the
  optional features it has (CRC32, the Cryptographic Extension), no trapped
  FP exceptions.
- **[ARMARM5]** ARM Limited. *ARM Architecture Reference Manual*, ARM DDI
  0100I, July 2005 (the ARMv5 and ARMv6 edition) *(unverified: the
  edition from memory)*. ARMv4T and ARMv5TE as the arm7tdmi and arm946e
  models are (src/isa/a32/model): the instruction set version of each
  instruction (A4.1, A7.1), Thumb's BL and BLX (immediate) as two 16-bit
  instructions (A7.1.17), the processor modes and banked registers (A2.2,
  A2.3), the exceptions and their vectors (A2.6), the rotated unaligned
  LDR (A2.8, A4.1.23), the load of the pc without interworking on ARMv4T,
  SWP and SWPB.
- **[ARM7TDMITRM]** ARM Limited. *ARM7TDMI Technical Reference Manual*,
  revision r4p1, ARM DDI 0210C, 2004 *(unverified: the edition from
  memory)*. The arm7tdmi model: ARMv4T, no coprocessor.
- **[ARM946TRM]** ARM Limited. *ARM946E-S Technical Reference Manual*,
  revision r1p1, ARM DDI 0201D *(unverified: the edition from memory)*.
  The arm946e model and its CP15: the control register (c1), the
  protection unit's eight regions (c6), the cache and TCM region registers
  (c9), wait for interrupt (c7, c0, 4).
- **[ARM11MPTRM]** ARM Limited. *ARM11 MPCore Processor Technical Reference
  Manual*, revision r2p0, ARM DDI 0360F, 2008 *(unverified: the edition from
  memory)*. The arm11 model: ARMv6K, the VFP11's VFPv2 with 16 D
  registers, its CP15 (control, the thread ID registers, the c7 barrier and
  cache operations).

### Nintendo DS (src/sys/nds)

- **[SCARLETNX-NDS]** ScarletNX, https://github.com/scarletnx/ScarletNX, commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (2026-11-29),
  GPL-3.0-or-later: its DS machine, `src/nds`, which src/sys/nds ports.
  The board (`board/board.c`, `memory.c`, `io.c`, `lcd.c`, `timers.c`,
  `dma.c`, `card.c`: the memory map, the VRAM banks' table, the registers,
  the display's timing, the direct boot's state), the card image's loader
  (`cartridge/rom.c`: the header, the module parameters, the backwards LZ,
  the chip ID), the CPU's run loop with the BIOS's interrupt entry and its
  waiting calls (`cpu/cpu.c`), the HLE BIOS (`bios/bios.c`), and the HLE
  ARM7 (`hle/pxi.c`, `hle/sound.c`), which ports melonDS's high-level
  ARM7 (the melonHLE branch at `b42e2f4`, `HLE_Retail/IPC.cpp` and
  `Sound_Nitro.cpp`, GPL-3.0-or-later, Copyright 2016-2022 melonDS team);
  the KEY1 decryption of the secure area (`cartridge/key1.c`) ports
  melonDS's `NDSCart.cpp` at `497aa6c`. The hardware facts it gives (the
  register layouts, the timing, the BIOS calls) follow GBATEK
  (https://problemkaputt.de/gbatek.htm), which xspe has not read: each is
  marked *(unverified)* where it is used.
- **[MELONDS]** melonDS, https://github.com/melonDS-emu/melonDS, commit
  `497aa6cdd26f45f8064b78916b00a773eab4ded7` (2026-11-04),
  GPL-3.0-or-later, Copyright 2016-2026 melonDS team. For an ARM7 that
  runs its program: `src/NDS.cpp`'s IPC registers (`ipc.lisp` ports them,
  its notice kept) and its ARM7 register map (`ARM7IORead`,
  `ARM7IOWrite`: `io7.lisp` and `bus7.lisp` take the facts); `src/DMA.cpp`
  (the ARM7's channels: their counts, start modes and repeat: `dma7.lisp`
  takes the facts); its sleep mode (`src/NDS.cpp`'s `EnterSleepMode`, the
  wake in `SetIRQ`, the sleeping frames of `RunFrame` and `CheckKeyIRQ`:
  `arm7cpu.lisp` and `io7.lisp` port them); `src/NDSCart/CartCommon.cpp` and `src/NDSCart.cpp` (a
  card's commands from its reset, the secure area encrypted again:
  `card.lisp` and `key1.lisp`); `src/SPI.cpp`
  (the SPI bus, the power chip, the firmware's flash, the touch screen:
  `spi.lisp`) and the DS's part of `src/RTC.cpp` (`rtc.lisp`), ported with
  their notice kept; `src/Wifi.cpp` (the Wi-Fi's registers, RAM ports,
  power, counters and frames sent: `wifi.lisp` ports them, its notice
  kept), read at commit 10a173b5536fc75cd93f8a3868349dad963542ef.
- **[NDSSAVE]** The DS card's save chips (`src/sys/nds/save.lisp`). The
  chips of each size: GBATEK, "DS Cartridge Backup"
  (https://problemkaputt.de/gbatek-ds-cartridge-backup.htm). Their pages,
  block protect bits and write enable latch: STMicroelectronics datasheets
  DS1639 Rev 14 (M95040, 16-byte page), DS8799 Rev 10 (M95640-A125, 32),
  DS4192 Rev 24 (M95512, 128), DS14726 Rev 2 (M95M01-DRE, 256), and
  M45PE20 Rev 5, February 2007 (256).

### Nintendo Game Boy Advance (src/sys/gba)

- **[SCARLETNX-AGB]** ScarletNX, https://github.com/scarletnx/ScarletNX, commit
  `705f4ace1fa0397e080775b8e66c6284a1ef38ed` (2026-12-01): its GBA machine,
  `src/agb`, and `docs/platforms/agb/README.md`. Its GPL-3.0-or-later files
  (Copyright 2026 the ScarletNX contributors) are ported: the CPU's run loop
  with the BIOS's interrupt entry and its waiting calls, the frames they keep
  on the stacks and the BIOS's addresses (`cpu/cpu.c`). Its files that carry
  the mGBA contributors' copyright are MPL-2.0 (`board/board.c`, `memory.c`,
  `cartridge/cartridge.c`, `bios/bios.c`, `bios_time.c`, `ppu/ppu.c`,
  `apu/apu.c`, `runtime/main.c`), a licence the kit does not take code
  under: they are read for facts only (the boot's state and its place in the
  frame, the cartridge's header checks and its mirror of a 1 MiB image, the
  open bus, the registers that read back and those that read 0 or the open
  bus, the BIOS's last fetched opcode), which come from mGBA's test suite run
  on the console, as the files say.
- **[NBA]** NanoBoyAdvance, https://codeberg.org/nba-emu/NanoBoyAdvance,
  commit `2da64afb5863be0c4a6eabb170d0ffeb45792308` (2026-10-30),
  BSD-2-Clause, Copyright 2026 Mireille Meyer, Gloria Goertz: a GBA emulator
  whose bus, timing and PPU are measured against the console. Read for the
  line's timing (`Sources/HW/PPU/PPU.cc`: a line of 1232 cycles, the
  horizontal blank from cycle 1007, the vertical blank lines 160-226,
  DISPSTAT's VCOUNT match at each write, `Registers.cc`) and the bus's wait
  states (`Sources/Bus/Bus.cc`: each region's cycles, the cartridge's first
  and sequential accesses, a sequence broken at a 128 KiB boundary). Its
  sound (`Sources/HW/APU`) is ported: the FIFOs and the mixer in
  src/sys/gba/apu.lisp, the PSG's four channels (`PSG/*.cc`) in src/dev/audio/psg,
  which the Game Boy's APU makes too.
- **[MGBA2964]** mGBA, https://github.com/mgba-emu/mgba/issues/2964 (2023,
  read 2026-12-22): `bx pc` at a Thumb address that is no word's, with
  `mov r0, pc` after it in A32, run on a GBA: the word below the target runs,
  and R15 keeps bit 1 (it read 08001716h). Facts only.
- **[GBATESTS]** J. Smolka, gba-tests, https://github.com/jsmolka/gba-tests,
  commit `a7113b67e63f83a9b321696ddd7042ccfad6c881`, MIT: test programs of
  the ARM and Thumb instruction sets, the memory map, the BIOS and the save
  memory, which tests/sys/gba runs from a local checkout
  (`XSPE_GBA_TESTS_DIR`); each keeps the number of its first failed test in
  a register (R12, R7 for the Thumb one), 0 when every test passed.
- **[MGBASUITE]** J. Pfau, mGBA Test Suite, https://github.com/mgba-emu/suite,
  commit `e6942030d25ffe3ba76c72b73a86da073ec857cc` (2026-07-08), MIT: a test
  ROM whose expected values a console gave. tests/sys/gba runs its timing
  tests (`src/timing.c`) from a local ROM (`XSPE_GBA_SUITE`; the one used:
  SHA-256 `8cf68cd31c5468a70aca8a1c5b63dc372fe755c40b446cf6aa6d0fc6e3a1f035`).

### PlayStation 5 (src/sys/ps5, src/isa/rdna)

- **[RDNA2ISA]** Advanced Micro Devices. *"RDNA 2" Instruction Set
  Architecture Reference Guide*, 30 November 2020 (AMD document 70648,
  `rdna2-shader-instruction-set-architecture.pdf` from
  https://gpuopen.com/download/rdna2-shader-instruction-set-architecture.pdf,
  291 pages, PDF SHA-256
  `22aec03f2706dba2e148ffde1f3a25d5cdd42c71a96f95240aeb48d995d44795`;
  cpmfile `amd-rdna2-isa`). Chapter 2.1 (wave32 and wave64), chapter 3
  (the wave's state: Table 2, the PC 3.2, EXEC 3.3, STATUS 3.4, SCC 3.8,
  VCC 3.9) for src/isa/rdna/state.lisp; chapter 13 (every microcode
  format's field table, 13.1-13.9, and the operand codes of Tables 63 and
  75) for the names and sections of the families (the fields and opcodes
  themselves are [AMDMRISA]'s); chapter 12's ALU sections, read by
  tools/gcngen `--family gfx10 --sem` (gfx10.c) into
  src/isa/rdna/gen/sem-rdna2.lisp; Table 69's S_ATC_PROBE and
  S_ATC_PROBE_BUFFER, which [AMDMRISA] leaves out of RDNA 2
  (src/isa/rdna/add/atc.lisp); chapters 6.2, 6.3, 8.2.2, 12.1-12.17 for
  the literal, DPP, SDWA and NSA dwords (formats.lisp, DEFRDNATAIL). Errata
  R-1 to R-4 in src/isa/rdna/README.md. Its licence lets it be read, not
  copied: it is not in the tree.

- **[RDNA1ISA]** Advanced Micro Devices. *"RDNA 1.0" Instruction Set
  Architecture Reference Guide*, 25 September 2020 (AMD document 70652,
  `rdna-shader-instruction-set-architecture.pdf`, from AMD's documentation
  portal: https://docs.amd.com/api/khub/documents/mU0vhV4IgdmIWSgRqlt70g/content;
  297 pages, PDF SHA-256
  `8a4ed11ece8e74cc01ad05457dc687dbbdff75a44cf27c80ca73c3f98808d4f5`;
  cpmfile `amd-rdna1-isa`). RDNA 1's guide, no longer read by a generator
  (gfx1013's table, src/isa/rdna/gen/rdna1.lisp, is [AMDMRISA]'s): what
  src/isa/rdna/README.md compares the specification with. Its
  field tables and VOP3 offsets have RDNA 2's errata R-1 to R-3 too. Its
  licence lets it be read, not copied: it is not in the tree.

- **[VEGAISA]** Advanced Micro Devices. *"Vega" Instruction Set
  Architecture Reference Guide*, 27 January 2020 (AMD document 70656,
  `vega-shader-instruction-set-architecture.pdf`, from AMD's
  documentation portal:
  https://docs.amd.com/api/khub/documents/7wRUzLpZ~JcaXrupC32ZVA/content;
  288 pages, PDF SHA-256
  `8d3eee735defd9264321fe4ad51137d9b0eb38db99502adfb8b783325ae5937c`;
  cpmfile `amd-vega-isa`). Base GFX9 ISA (`gfx900`/`gfx902`/`gfx909`/
  `gfx90c`, wave64): chapter 13's 24 microcode formats and opcodes,
  chapter 12.7.1, 12.8.1, 12.9.1 and 12.11.1's VOP3 offsets, and chapter
  12's ALU pseudo-code, read by tools/gcngen `--family gfx9`
  (`gfx9.c`, `gfx10.c`) into `src/isa/rdna/gen/fmt-gfx9.lisp`,
  `gfx9.lisp` and `sem-gfx9.lisp` for `model/gfx90c.lisp`. Errata V-1
  and V-2 in `src/isa/rdna/README.md`. Its licence lets it be read, not
  copied: it is not in the tree.

- **[AMDMRISA]** Advanced Micro Devices. *Machine-Readable GPU ISA
  Specification*, `AMD_GPU_MR_ISA_XML_2026_08_06.zip` from
  https://gpuopen.com/download/AMD_GPU_MR_ISA_XML_2026_08_06.zip (cpmfile
  `amd-mr-isa`; MIT licence, named in each file's `<License>`): one XML
  for each architecture, of which `amdgpu_isa_rdna1.xml` (SHA-256
  `f60248605e8c4cb9ae29130ce3114142467d953a3f1c57a1b0ca6d8de014e722`) and
  `amdgpu_isa_rdna2.xml` (SHA-256
  `d671ecbc36543674ab59e9b2feffd56718fd2137e7ad913c314f2e2508b9f4f7`),
  both release 2026-02-20, schema 1.1.1, are read by tools/gcngen
  `--family gfx10 --xml` (xml10.c): every encoding's field bitmap and
  identifier bits into src/isa/rdna/gen/fmt-rdna1.lisp and fmt-rdna2.lisp
  (with the VOP3 offsets, from each instruction's two opcodes), every
  instruction's opcode into gen/rdna1.lisp and gen/rdna2.lisp. It carries
  no pseudo-code. Where it and the guides differ is in
  src/isa/rdna/README.md, "The specification against the guides".
  `amdgpu_isa_rdna3.xml` of the same zip (SHA-256
  `6eee5f8737172adf08c0e7d5994ea916e9555b9c23ccb9ec80d9ee38678733b4`,
  release 2026-02-20, schema 1.1.1): RDNA 3's (gfx11) families and
  opcodes, by the same tool, into gen/fmt-rdna3.lisp and gen/rdna3.lisp
  (its instruction names, not their `<AliasedInstructionNames>`); the
  96-bit VOP3/VOP3P DPP encodings and VOPDXY_INST_LITERAL behind
  formats.lisp's gfx11 tails.

- **[LLVMMC-AMDGPU]** LLVM 19.1.7, `llvm-mc --triple=amdgcn -mcpu=gfx1030`
  with `-show-encoding` and `--disassemble` (the FreeBSD package
  `llvm19-19.1.7_4`, `/usr/local/bin/llvm-mc`): the words of
  tests/isa/rdna/decode.lisp and lower.lisp (the same bytes with
  `-mcpu=gfx1013`); the independent check of every instruction of the
  gfx1030 and gfx1013 models (`-mcpu=gfx1030`, `-mcpu=gfx1013`: the tests
  rdna_llvm_gfx1030, rdna_llvm_gfx1013); gfx1013's BVH instructions, which
  `-mcpu=gfx1010` refuses (src/isa/rdna/add/bvh.lisp);
  errata R-2 (VINTRP's VOP3 opcodes from 200h) and R-3 (DS's GDS and OP
  one bit higher than Table 94 says).
  LLVM 23.1.2 (the FreeBSD package `llvm23-23.1.2`, `llvm-mc23`) with
  `-mcpu=gfx1100`: the words of tests/isa/rdna/decode11.lisp and the
  check of every instruction of the gfx1100 model (rdna_llvm_gfx1100).

- **[LLVMMC-EXPLORE]** LLVM 19.1.7, `llvm-mc -show-encoding` with
  `-triple=aarch64` and `-triple=powerpc64` (the FreeBSD package
  `llvm19-19.1.7_4`, `/usr/local/bin/llvm-mc`): the words of the programs
  tests/run/explore/nx.s and ps3.s (kit_explore), and the x86-64 encodings
  of the explorer's output checked with `-triple=x86_64 --disassemble`
  (src/isa/x86/dis.lisp).

- **[LLVMAMDGPU]** LLVM 23, *User Guide for AMDGPU Backend*
  (`llvm/docs/AMDGPUUsage.rst`, https://llvm.org/docs/AMDGPUUsage.html),
  "ELF Code Object" and "Code Object V3 and above": the header's OS ABI,
  ABI version and `EF_AMDGPU_MACH` values, the `NT_AMDGPU_METADATA` note
  and its MessagePack map's keys, the kernel descriptor's layout and the
  bits of COMPUTE_PGM_RSRC1, COMPUTE_PGM_RSRC2 and the code properties,
  for src/isa/rdna/elf.lisp. The values LLVM 23.1.6's assembler writes
  for the same kernel (the descriptor, the note, the machine of each
  gfx103x) were compared with ours once by hand; llvm-readelf reads our
  file in the test rdna_elf_llvm.

- **[XBSXHC]** Microsoft, *Xbox Series X SoC: A Next-Generation Gaming
  Console*, Hot Chips 32, August 2020 *(unverified: from memory, not
  read for this work)*: the Xbox Series X GPU is AMD RDNA 2 with
  hardware ray tracing; the Series S has the same architecture. For
  src/isa/rdna/model/xbsx.lisp. *Not pinned.*

- **[ROADPS5]** Mark Cerny, *The Road to PS5*, Sony Interactive
  Entertainment, a presentation of 18 March 2020, and Sony's
  announcement of the same day ("Unveiling New Details of PlayStation 5:
  Hardware Technical Specs", PlayStation Blog). The PS5's hardware in
  src/sys/ps5/README.md: the Zen 2 cores and their clock, the GPU's
  compute units and clock, the memory, the SSD and its decompressor, the
  Tempest audio unit. *Not pinned (a video and a blog post).*

### GPU: Samsung Xclipse (src/isa/rdna models xclipse*, sgpu.lisp)

- **[SGPU-S22]** LineageOS, `android_kernel_samsung_s5e9925`, branch
  `lineage-24.0`, commit `aa11d13a8f4c71ef3180e2fef819a9b5c09d8fed`
  (Linux 5.10.260, Samsung's Exynos 2200 kernel; GPL-2.0, read for facts
  only, nothing translated): `drivers/gpu/drm/samsung/sgpu` (the driver
  name "amdgpu", the platform driver "sgpu", CHIP_VANGOGH_LITE, device id
  0x73A0, AMDGPU_FAMILY_VGH for MGFX0, chip_rev = GRBM_CHIP_REVISION and
  its fields, external_rev 0x80, the M0 gpu_info table, the IP blocks
  nv_common, gmc_v10, ih, gfx_v10_0, KMS 3.40, the CWSR trap handler
  cwsr_trap_m0_hex, disassembled with llvm-mc 23.1.2 to find its ISA and
  not copied), `include/uapi/drm/amdgpu_drm.h` (the struct sizes),
  `arch/arm64/boot/dts/exynos/s5e9925.dts` (max_freq 1306000, min_freq
  303000 kHz). For src/isa/rdna/model/xclipse920.lisp and sgpu.lisp.

- **[SGPU-S24]** dx4m, `android-kernel-samsung-e1s`, branch `main`,
  commit `798a51bd0242c79f10d233746b2e0f3961832273` (Linux 6.1.162,
  "from Samsung OSRC", the Galaxy S24's Exynos 2400 kernel; GPL-2.0,
  facts only): `drivers/gpu/drm/samsung/gpu/sgpu` (AMDGPU_FAMILY_MGFX
  147, the chip_rev of the s5e9935, s5e9945, s5e8845, s5e8865, s5e9965,
  the M1, M1_MID and M2 gpu_info tables, KMS 3.42, gfx_v10_0's HW IP 10.0,
  the gc_10_4_0 _m1/_m2 register headers), `include/uapi/drm/sgpu_drm.h`
  (the shorter drm_amdgpu_info_device, drm_amdgpu_info_hw_ip and
  drm_amdgpu_gem_va; UNCACHED bit 11; Samsung's ioctls 0x16, 0x5d-0x5f,
  queries 0x100-0x103, chunks 0xA and 0x10), the `*sgpu*.dtsi`
  devicetrees (the s5e9945 freq_table up to 1095000 kHz),
  `drivers/gpu/drm/drm_ioctl.c` lines 851-892 (the ioctl number alone
  selects the handler; the caller's size is copied in and zero-filled or
  cut to the kernel's). For model/xclipse940.lisp and sgpu.lisp.

- **[RADVXCLIPSE]** JimVulkan, `radv-xclipse` (a Mesa RADV fork for
  Xclipse), commit `cc87fdf71267dd0acc3b470920a6566a1a46f0be`, MIT:
  `src/amd/common/ac_gpu_info.c`: "GFX10_3 command processor and
  registers, GFX11 shader core", desc_gfx_level GFX11, the chip table
  (codenames VANGOGHLITE, TITAN, MAGELLAN CARL, ARIEL, GALILEO, JUNO,
  TRITON; which use the TITAN register map; ray tracing), the chip_rev of
  the s5e8855 and s5e9955 (no kernel source read). For the Xclipse models,
  model/xclipse950.lisp alone. *Not pinned (a public fork).* Not used:
  decompiled vendor drivers (no decompiled vendor code).

- **[EXY2500]** Samsung Semiconductor, *Exynos 2500* product page,
  https://semiconductor.samsung.com/processor/mobile-processor/exynos-2500/
  (read 2026-12-09): the Xclipse 950 is RDNA 3-based, "a two-shader
  engine structure", "upgraded from 6WGP/4RB to 8WGP/8RB", ray tracing
  28% faster. For model/xclipse950.lisp (:se, :wgps, :rbs) and the 940's
  6 WGPs and 4 RBs. *(unverified: a product page, not a technical
  reference.)* *Not pinned.*

- **[NBC-EXY2500-GB]** Notebookcheck, *Exynos 2500 Geekbench listing
  highlights intriguing CPU configuration and lackluster GPU
  performance*, 17 October 2024,
  https://www.notebookcheck.net/Exynos-2500-Geekbench-listing-highlights-intriguing-CPU-configuration-and-lackluster-GPU-performance.902644.0.html
  (read 2026-12-09): the s5e9955's pre-launch Geekbench OpenCL listing
  (https://browser.geekbench.com/v6/compute/2950815), "a max clock of
  1.3 GHz and 8 WGPs (16 CUs)". For model/xclipse950.lisp (:cus).
  *(unverified)* *Not pinned.*

- **[GB-XC950]** Primate Labs, Geekbench 6 Browser, OpenCL results of
  the Samsung Xclipse 950 (s5e9955) on Galaxy Z Flip7s (SM-F766B), for
  example https://browser.geekbench.com/v6/compute/4517531 (uploaded 26
  July 2025): "Compute Units 8" (OpenCL counts WGPs) and "Maximum
  Frequency 999 MHz", the same in the other retail reports. The pages
  refuse automated fetches: the figures are from search excerpts of
  2026-12-09, not the pages read. For model/xclipse950.lisp (:max-mhz).
  *(unverified)* *Not pinned.*

### GPU: the 3dfx Voodoo (src/isa/voodoo)

- **[SST1]** 3dfx Interactive. *SST-1 (a.k.a. Voodoo Graphics) High
  Performance Graphics Engine for 3D Game Acceleration*, Revision 1.61,
  December 1, 1999 (`voodoo_graphics.pdf` from
  http://www.o3one.org/hwdocs/video/voodoo_graphics.pdf, 91 pages, PDF
  SHA-256 `518d7706c6d3abae26ca06d8eee4dee024308c2df68a7d47235c091763bf4daf`;
  cpmfile `3dfx-sst1-spec`). Section 2 (the performance figures: cost.lisp),
  3 (the architecture), 4 (the address space), 5 (every register: the
  generated src/isa/voodoo/gen/sst1.lisp, tools/isagen/voodoo.lisp; the fields of
  fields.lisp by section), 5.15-5.30 (the pixel pipeline: combine.lisp,
  raster.lisp), 8 (texture memory: the levels' sizes and the download
  address), 9 (the triangle's equations, subpixel correction).
- **[V2SPEC]** 3dfx Interactive. *Voodoo2 Graphics High Performance Graphics
  Engine for 3D Game Acceleration*, Revision 1.16, December 1, 1999
  (`voodoo2.pdf` from http://www.o3one.org/hwdocs/video/voodoo2.pdf, 132
  pages, PDF SHA-256
  `21a9a74e3095ff3b23bc7d93ef73a4ee5f999196a922518d1f8e52489de604f8`;
  cpmfile `3dfx-voodoo2-spec`). The same sections for the Voodoo2
  (src/isa/voodoo/gen/voodoo2.lisp, model/voodoo2.lisp): its second TMU,
  the clamp bit (5.17), fogMode bits 6-7 (5.18), triangle setup (5.69-5.85),
  the 6-bit tile count (5.53), the performance figures of section 2.

- **[VDGAPS]** *Open gaps, not sources*: figures src/isa/voodoo uses
  with no source yet. The cost of one register write (cost.lisp `:state`:
  1 graphics clock, one FIFO entry) is neither in [SST1] nor in [V2SPEC]
  and was not measured (no card on the build server). To close: measure
  on a card, or find a 3dfx figure. The presenter on the Voodoo
  (src/present/vdraster.lisp) adds three: the CPU cost models give cycles
  with no clock, so a 1000 MHz CPU is assumed to convert the CPU's
  triangle setup to graphics clocks (`:clock-mhz` in a CPU model would
  replace it); rows of 1024 pixels (fbiInit1 tiles, `vd-display-layout`)
  and a triangleCMD of value 0 whatever the triangle's winding are only
  checked on the reference Voodoo. To close: a run on a card.

### Nintendo 64 (src/sys/n64, src/isa/mips models vr4300 and rsp, src/isa/rdp)

- **[AETHER64]** Aether64, an N64 emulator in C23, local checkout
  `~/aether64` on the build machine, commit
  `ace421b1979b73f6b2516aca4c6796e4bbddd6b0` (2026-12-03). The checkout
  has no licence file; its author gave the maintainer permission to use
  its code in full (2026-12-03), so its behaviour model is translated
  into the Lisp, not only read for facts: the VR4300 interpreter, COP0,
  TLB, COP1 and caches (src/cpu), the RSP's scalar and vector units
  (src/rsp: rsp_core.c, rsp_vu.c), the RDP's command decoder, rasteriser,
  TMEM and pixel pipeline (src/rdp: rdp.c, rdp_raster.c, rdp_tmem.c, and
  rdp_render.c's tail; src/isa/rdp, whose tests take the expectations of
  its tests/test_rdp.c, some of them console measurements with the
  snapper64 test ROMs that Aether64 reports), the
  memory map and the RCP's interfaces, the PIF and the boot (src/memory,
  src/interfaces, src/core). Its recompilers, its Vulkan RDP, its
  frontend and its texture packs are not used. Each file that translates
  it names the source file.
- **[PARALLELRDP]** Hans-Kristian Arntzen (Themaister), *parallel-rdp-standalone*,
  https://github.com/Themaister/parallel-rdp-standalone commit
  `388d70f5835b352d841d9d9e5a08c5de01470f41`, MIT licence ("Copyright (c)
  2020 Themaister"). `parallel-rdp/shaders/perspective.h`: how the RDP
  divides S and T by W, the 64 points and slopes of its table, what
  overflows. Read for facts: the table here is computed (each point is
  2^20 / (64 + i) rounded, but entry 6 is one lower; each slope is the next
  point less this one), and the source's overflow rules and its later clamp
  to 16 bits are one clamp (`over-w`, src/isa/rdp/pixel.lisp), equal on all
  W and 1.1 million pairs of a coordinate and W. `noise.h` is a formula of
  the author's choice, not the chip's generator, and is not used.
- **[N64BREW]** N64brew wiki, https://n64brew.dev/wiki/ (the pages
  "Memory map", "Reality Signal Processor", "Reality Display Processor",
  "Reality Display Processor/Pipeline" (read 2026-12-04: it names the
  copy pipeline's random alpha threshold and the perspective divide, not
  how the chip makes them), "Peripheral Interface", "Serial Interface", "PIF-NUS", "Joybus
  Protocol", "Video Interface", "Audio Interface", "MIPS Interface",
  "RDRAM", "VR4300"). *Not pinned (a wiki; read 2026-12).*
- **[RSPRUIN]** rsp-ruination, "N64 RSP Torture test": an RSP emulated
  on the N64's CPU, compared with the real RSP (its README). No upstream
  URL recorded in the copy; local copy
  `/tank/n64/tests/sources/rsp-ruination` on the build machine, commit
  `511b8385f922591b976122beeb95a210590d707e`. No licence file: read for
  facts only. Its rsp_rom.h lists the RSP's reciprocal and inverse
  square root ROMs, which its model checks against the hardware; tests/isa/mips/rsp.lisp
  checks the tables built from their formula against it (all 512
  entries of each agree; its inverse square root index is
  `index | ((lshift & 1) << 8)`, [AETHER64]'s `(index & 0x1FE) | (shift &
  1)`, the same entries in another order).
- **[N64SYSTEMTEST]** n64-systemtest (lemmy-64, MIT licence), the fork
  https://github.com/hacktarux/nemu64-test, commit
  `f9246a8b27659fd9d920f94ccce9b7fa216564c5` (2026-11-16); local copy
  `/tank/n64/tests/sources/nemu64-test` on the build machine. Its ROM
  (`/tank/n64/tests/n64-systemtest.z64`, local only) runs its tests on
  the console and prints each failure; its sources give the behaviour
  each test expects, measured on hardware: the COP0 and COP2 decoding
  (src/tests/exception_instructions/reserved.rs, cop_unusable), the
  partial-word stores (rdram), the narrow stores to the RCP's memories
  and registers (pif_memory, sp_memory, cart_memory/write.rs,
  mi/repeat.rs), the caches (cop0). Read for facts; no code taken.
- **[VR4300UM]** NEC, *VR4300, VR4305, VR4310 64-Bit Microprocessor
  User's Manual*, document U10504EJ7V0UM00 (7th edition). The pipeline,
  COP0, the TLB, exceptions, the FPU and its unimplemented operations,
  the caches. *(unverified: the edition is from memory.)*
- **[F3DEX2]** Mr-Wiseguy (and contributors), *f3dex2*, a disassembly of
  Nintendo's F3DEX2 graphics microcode family that rebuilds each version
  byte for byte, https://github.com/Mr-Wiseguy/f3dex2 commit
  `bd31393fd02b89e024b043c8c50c9a5a10143fb6` (2026-05-24), licence CC0
  1.0. `f3dex2.s` (the code and the DMEM data layout: lightBufferMain at
  0x220, ltBufOfs, movewordTable, the overlay table, task_init, the yield)
  is transcribed instruction by instruction into src/sys/n64/gfx;
  `ucodes_database.mk` gives each version's options (the `CFG_` and `BUG_`
  flags, task.lisp `gfx-ucode-options`); `gbi_internal.h` the vertex
  layout. No microcode text or data is in git: the HLE reads the game's
  data from DMEM as rspboot loads it.

### Motorola 680x0 (src/isa/m68k: the 68000 to the 68060, the CPU32, the SCC68070)

- **[BINUTILS]** (above) also gives `opcodes/m68k-opc.c` (with
  `include/opcode/m68k.h`), the 680x0 opcode table: every encoding in
  src/isa/m68k/gen/opcodes.lisp (tools/isagen/m68k.lisp) and each one's processors
  (binutils' `m68000` ... `m68060`, `cpu32`, `m68881`, `m68851`). Its
  operand strings give the effective address categories of each operand.
- **[M68000PM]** Motorola. *M68000 Family Programmer's Reference Manual*,
  M68000PM/AD REV. 1 (1992). The instructions (chapter 4, the supervisor
  ones in 6, the FPU's in 5, the MMU's in 6), the condition codes (3),
  the addressing modes (2), exception processing and the frames (B).
  *(unverified: read from memory, not from a copy at hand; each fact
  so marked in the files.)*
- **[MC68000UM]** Motorola. *M68000 8-/16-/32-Bit Microprocessors User's
  Manual*, M68000UM/AD REV. 9 (1993): the 68000's, 68008's and 68010's
  exception processing and frames. *(unverified, as above.)*
- **[MC68020UM]** Motorola. *MC68020 32-Bit Microprocessor User's Manual*,
  MC68020UM/AD REV. 2 (1992): the full extension word, the frames
  (formats 0, 1, 2, 9, A, B), the coprocessor interface. *(unverified.)*
- **[MC68030UM]** Motorola. *MC68030 Enhanced 32-Bit Microprocessor
  User's Manual*, MC68030UM/AD REV. 2 (1990): the PMMU, the frames.
  *(unverified.)*
- **[MC68040UM]** Motorola. *M68040 User's Manual*, M68040UM/AD REV. 1
  (1992): the 68040, 68LC040 and 68EC040; the MMU, the access error frame
  (format 7), the FPU subset and its unimplemented instructions.
  *(unverified.)*
- **[MC68060UM]** Motorola. *M68060 User's Manual*, M68060UM/AD REV. 1
  (1994): the 68060, 68LC060, 68EC060; the unimplemented integer
  instructions (vector 61), the access error frame (format 4, FSLW).
  *(unverified.)*
- **[CPU32RM]** Motorola. *CPU32 Central Processor Unit Reference Manual*,
  CPU32RM/AD REV. 1 (1990): the CPU32's instructions (TBL, LPSTOP, BGND),
  frames (format C). *(unverified.)*
- **[MC68881UM]** Motorola. *MC68881/MC68882 Floating-Point Coprocessor
  User's Manual*, MC68881UM/AD REV. 2 (1989). *(unverified.)*
- **[MC68851UM]** Motorola. *MC68851 Paged Memory Management Unit User's
  Manual*, MC68851UM/AD REV. 1 (1988). *(unverified.)*
- **[SCC68070UM]** Philips. *SCC68070 User Manual*, part 1 (1991): the
  SCC68070, a 68000-compatible core. Not at hand: its frames are taken as
  the 68000's, *(unverified)*.
- **[MUSASHI]** Karl Stenerud. *Musashi*, version 3.32, a 680x0 emulator in
  C, MIT license, https://github.com/kstenerud/Musashi, commit
  `313ebf1bd9f4d0d93341eb5ce21fd8a119e9dbdd` with xpos's
  `tools/emu/musashi.patch` (the checkout in ~/xpos/work/obj/emu/musashi).
  Read as a reference and a cross-check; src/isa/m68k/bcd.lisp ports its
  decimal adjust (ABCD, SBCD, NBCD) for digits that are not decimal, with
  its copyright and license lines. Its byte order for PACK and UNPK with
  -(An) differs from the description's (bcd.lisp).
- **[FPSP040]** Motorola. *M68040 Software Package* (FPSP), Copyright
  1990-1994 Motorola Inc., files dated 1991 (`round.sa 3.4 7/29/91`,
  `x_ovfl.sa 3.5 7/1/91`), as distributed in Linux 7.3.0-rc5
  `arch/m68k/fpsp040` (the checkout in
  /archive/menix/src/alpha-ports/os/src/kernel). Motorola's own emulation of
  what the 68040's FPU leaves out: the rounding to single and double
  precision with their exponent ranges (`round.S` denorm, `sgl_thresh`
  $3F81, `dbl_thresh` $3C01; `util.S` ovf_res), the unimplemented
  instructions and data types, the frames of FSAVE.
- **[IFPSP060]** Motorola. *M68060 Software Package* (FPSP, ISP), Copyright
  1993-1996 Motorola Inc., in the same Linux tree, `arch/m68k/ifpsp060`
  (`fpsp.sa`, `isp.sa`, `fplsp.doc`): the 68060's unimplemented
  floating-point and integer instructions and their exception frames.
- **[LINUX-M68K-TRAPS]** Linux 7.3.0-rc5, `arch/m68k/include/asm/traps.h`
  and `arch/m68k/kernel/traps.c` (the tree of [FPSP040]): the 68040's
  SSW bits (ATC_040 $400, RW_040 $100, TM_040 7) and the 68060's FSLW
  bits (MMU060_PF $200, _SP $100, _WP $80, _IO $8000, RW 24-23) that the
  kernel's access error handlers read. src/isa/m68k/mmu.lisp's faults.
- **[LINUX-M68K-SIGNAL]** Linux 7.3.0-rc5, `arch/m68k/kernel/signal.c`
  (the tree of [FPSP040]): the FSAVE frames Linux accepts, by FPU: 68881
  version $1F, idle $18 and busy $B4 bytes; 68882 idle $38 and busy $D4;
  68040 version $41, $00 $28 $60; 68060 the frame type in byte 2 ($00
  null, $60 idle, $E0 exception); bit 27 of a 6888x frame's last long
  (set: no exception pending). src/isa/m68k/fpu.lisp's frames.
- **[MPFR]** The GNU MPFR library, version 4.2.2 (`/usr/local`, FreeBSD
  package), https://www.mpfr.org: correctly rounded arbitrary precision.
  tests/core/extdiff.c takes the 680x0 extended format's reference values
  from it; tests/core/x144diff.c those of :ext144, and
  tests/isa/i386/x87trans.c those of the x87's transcendental instructions
  (MPFR 4.2.2 on Gentoo Linux as well).
- **[QEMU-M68K]** QEMU, version 11.1.90, commit
  `6883fb508cb7a93e2e7b44c0582bfd9fc2196d4d` (~/QEMU): `target/m68k`
  (cpu.c sets `floatx80_pseudo_denormal_valid` and
  `floatx80_default_inf_int_bit_is_zero` for the 680x0) and
  `fpu/softfloat-parts.c.inc` (canonicalize: exponent 0 with the integer
  bit 1 is a normal number of the 680x0's extended format). A cross-check
  of the format's rules, not the source of the description.

### The 6502 family (src/isa/m6502)

- **[MCS6500]** MOS Technology, Inc. *MCS6500 Microcomputer Family
  Programming Manual*, publication 6500-50A, January 1976. The registers,
  the flags, every documented instruction and mode (appendix A, B), the
  decimal mode, the interrupts and BRK, the stack, JMP ($xxFF).
- **[64DOC]** J. West, M. Mäkelä. *Documentation for the NMOS 65xx/85xx
  Instruction Set* ("64doc"), the text of 1994-06-03 *(unverified: the
  date is from memory)*. Each instruction's cycles and bus addresses on
  the NMOS core, the dummy reads and writes, the branch timing, the
  interrupt poll and the NMI hijack.
- **[NMOS-NMS]** groepaz. *No More Secrets: NMOS 6510 Unintended Opcodes*,
  version 0.99, 2024-12-24 *(unverified: the version is from memory)*.
  The undocumented opcodes, their flags, the unstable ones (ANE, LXA,
  SHA, SHX, SHY, TAS) and their "magic" constant, the JAMs.
- **[DECIMAL]** B. Clark. *Decimal Mode*, 6502.org tutorial,
  http://www.6502.org/tutorials/decimal_mode.html, revision of 2004
  *(unverified: the revision is from memory)*. The decimal ADC and SBC
  of each core as sequences (appendix A: seq. 1, 2 for N, V on the 6502,
  3 for its SBC, 4 for the 65C02's), N, V and Z per core.
- **[MOS6510]** MOS Technology. *6510 Microprocessor with I/O* data sheet
  *(unverified: the revision is from memory)*. The on-chip port P0-P5 at
  $0000 (direction) and $0001 (data).
- **[MOS6507]** MOS Technology. *MCS6500 Microprocessors* data sheet (the
  6502-6507 family) *(unverified: the revision is from memory)*. The
  6507's 13 address lines and its missing IRQ and NMI pins.
- **[MOS8502]** Commodore Semiconductor Group. *8502 Microprocessor with
  I/O* data sheet *(unverified: the revision is from memory)*. The
  7-bit port of the C128's CPU.
- **[NESDEV]** NESdev wiki, https://www.nesdev.org/wiki/ (the pages
  "CPU", "CPU unofficial opcodes", "CPU interrupts"). *Not pinned (a wiki;
  read 2026-12).* The 2A03 and 2A07: the NMOS core without decimal mode. The
  machine (src/sys/nes) reads "CPU memory map", "Cycle reference chart", "Open
  bus behavior", "DMA", "INES", "NES 2.0", "NROM", "Mirroring", "PPU
  registers", "PPU scrolling", "PPU frame timing", "PPU rendering", "PPU
  sprite evaluation", "PPU OAM", "PPU power up state", "NMI", "APU", "APU
  Frame Counter", "Standard controller", "Controller reading" and "NTSC video"
  (the 2C02's measured signal levels, from which present.lisp works out the
  colours); each file names the pages it used.
- **[ACCURACYCOIN]** C. Siebert (100thCoin). *AccuracyCoin*,
  https://github.com/100thCoin/AccuracyCoin at commit
  `a4807f1cd4d0ef47e86a599b9acc04e5d09ab1b7` (2026-12-03), MIT: 147 tests of
  the NES on one NROM cartridge, checked on an NTSC console (RP2A03G,
  RP2C02G), each writing its verdict to RAM. Read for timings NESdev does not
  pin (the frame counter's IRQ flag and its clear, OUT0's put cycle, $4015
  read inside the 2A03, the first sprite evaluated as sprite 0); Amberlith's
  `tools/autotests.py accuracycoin` runs it. Never committed.
- **[W65C02S]** The Western Design Center, Inc. *W65C02S 8-bit
  Microprocessor* data sheet *(unverified: the revision is from memory)*.
  The 65C02's instructions and modes (table 5-2), its cycles and bus
  (table 5-7), WAI and STP, the decimal mode's extra cycle.
- **[R65C02]** Rockwell International. *R65C00/21 and R65C29
  Microprocessors* data sheet *(unverified: the revision is from
  memory)*. RMB, SMB, BBR, BBS.
- **[W65C816S]** The Western Design Center, Inc. *W65C816S 8/16-bit
  Microprocessor* data sheet *(unverified: the revision is from memory)*.
- **[HUC6280]** Hudson Soft. *HuC6280 CMOS 8-bit Microprocessor Hardware
  Manual* *(unverified: the edition is from memory)*.
- **[SST65X02]** T. Harte et al. *SingleStepTests/65x02*,
  https://github.com/SingleStepTests/65x02, commit
  `2f6980a2d95757486c7bee24355c360e40e2a224`, MIT licence. 10000 random
  single instructions per opcode for the sets 6502, nes6502, wdc65c02,
  rockwell65c02 and synertek65c02: the state and memory before and after
  and every bus cycle. Fetched through cpmfile.json (`sst-65x02`); the
  tests m6502_sst_* sample it (tests/isa/m6502/sst.c). Facts the data
  gives and no data sheet does (the 65C02's bus addresses of its dummy
  cycles, the ANE and LXA constant $EE) cite it.
- **[SST65816]** T. Harte et al. *SingleStepTests/65816*,
  https://github.com/SingleStepTests/65816, commit
  `307c63f5673c8c6b861c52f71ddb89212a227480`, MIT licence. The same for
  the 65C816, emulation and native mode (`sst-65816`).

### Hitachi/Renesas SuperH (src/isa/sh: the SH-1, SH-2, SH-3, SH-4)

- **[BINUTILS]** (above) also gives `opcodes/sh-opc.h`, the SuperH opcode
  table (GPL-3.0-or-later): every encoding in src/isa/sh/gen/opcodes.lisp
  (tools/isagen/sh.lisp, which includes the table as it is) and the architecture
  sets that have it (binutils' `arch_sh1` ... `arch_sh4`, joined by
  `SH_MERGE_ARCH_SET_VALID`). The decoding authority of the description.
- **[SH1SH2PM]** Hitachi. *SH-1/SH-2 Programming Manual* (the SH7000 and
  SH7600 series), ADE-602-063 (1st edition, 1996), also published as
  Renesas *SH-1/SH-2/SH-DSP Software Manual* REJ09B0171. The instructions
  and their operation (chapter 6), the instruction codes, SR, exception
  processing (vector table, stack frame of SR and PC), the DIV1 examples.
  *(unverified: not at hand; the document numbers and chapters are from
  memory, each fact so marked in the files.)*
- **[SH3SM]** Hitachi. *SH-3/SH-3E/SH3-DSP Programming Manual*,
  ADE-602-096 (1998), Renesas REJ09B0317. The banked registers, SSR/SPC,
  EXPEVT/INTEVT/TRA, the VBR offsets. *(unverified.)*
- **[SH4SM]** Renesas. *SH-4 Software Manual*, REJ09B0318-0600 (Rev. 6.00,
  2006). The SH-4's instructions (chapter 9), the FPU and FPSCR (6), the
  MMU, UTLB and store queues (3), the exception codes and SPC rules (5),
  the operand cache and its RAM mode (4). *(unverified.)*
- **[MAME]** (below, the same commit `9827254c29b32cbb3bfc7b34e7f362354d3ee318`,
  2026-11-18) also gives `src/devices/cpu/sh`: `sh.cpp` (the common
  interpreter, BSD-3-Clause, David Haywood), `sh2.cpp`, `sh7604.cpp`,
  `sh7032.cpp` (BSD-3-Clause, Juergen Buchmueller, R. Belmont, Angelo
  Salese), `sh4.cpp`, `sh4comn.cpp`, `sh3comn.cpp` (BSD-3-Clause, R.
  Belmont) and `sh4fpu.cpp` (MIT, Stefanos Kornilios Mitsis Poiitidis, R.
  Belmont). Its behaviour is described again in Lisp where the manuals
  are not at hand: MAC.W and MAC.L saturation, DIV1, the address masks of
  the SH7604 and SH7032, the RTE and LDC.L SR order, the SH-4's exception
  codes, the CCN register addresses of the SH-3 and SH-4, the store queue
  flush (PREFM). src/isa/sh/fpu.lisp translates `sh4fpu.cpp`'s FIPR, FTRV,
  FSCA and FSRRA bit for bit (its tables included) under its MIT license,
  with its copyright lines. Its cycle comments are the cost model's.

### Sega Dreamcast (src/sys/dreamcast)

- **[KOS-PVR]** KallistiOS, https://github.com/KallistiOS/KallistiOS, commit
  `06c34108e124cef903dc05419463dbcc386196e9` (2026-12-20), BSD-style
  licence: `kernel/arch/dreamcast/include/dc/pvr/pvr_regs.h`, the PowerVR2's
  registers by offset from 5F8000h (0CCh the VBlank interrupt's lines, 0D8h
  the lines and clocks of a frame, 10Ch the sync status), and
  `include/dc/asic.h`, the system bus's interrupt bits. Facts only.
- **[MAME-PVR2]** MAME (the commit of [MAME]), BSD-3-Clause,
  `src/mame/sega/powervr2.cpp`: the same offsets by the maker's names
  (SPG_VBLANK_INT 0CCh, SPG_LOAD 0D8h), and the PVR DMA's registers from
  5F7C00h: SB_PDSTAP (video memory) at 00h, SB_PDSTAR (main memory) at 04h;
  `dc.h` there: the interrupt bits of SB_ISTNRM (IST_DMA_PVR, bit 11). Facts
  only.

### The Nintendo DS's display (src/isa/ndsgx, src/isa/nds2d, src/sys/nds/gpu*.lisp)

- **[SCARLETNX-NDSGPU]** ScarletNX at commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd`, GPL-3.0-or-later (as xspe):
  `src/nds/gpu/gpu3d.c` and `gpu3d_state.h` (the geometry engine, a port of
  melonDS's GPU3D.cpp, GPL-3.0-or-later, Copyright 2016-2026 melonDS team:
  the matrix arithmetic, lighting, clipping, the viewport transform, the
  tests, the command FIFO and its parameter counts, the registers, the
  swap), `src/nds/gpu/vk/render3d.c` and its shaders (`poly.frag`,
  `clear.frag`, `post.frag`, `texture.glsl`: the rendering engine's rules
  and the seven texture formats), `compose.comp` (the 2D engines, the
  capture, the master brightness) and `docs/platforms/nds/README.md` "The
  display on the GPU". Mostly unverified against a console: cited as
  ScarletNX's, not as the console's. src/isa/ndsgx/poly.lisp, mat.lisp and
  cmd.lisp port gpu3d.c's arithmetic into the description.
- **[GBATEK]** M. Korth (nocash), *GBATEK - GBA/NDS Technical Info*,
  https://problemkaputt.de/gbatek.htm, "DS Video", "DS 3D Video" and their
  sections (the registers' bits, the BG modes, OBJ attributes, the colour
  effects, the windows, the capture, the master brightness, the rendering
  rules). Not read for this description: the facts taken from it are from
  memory and marked *(unverified)* where they are used.

### Hitachi/Renesas H8/300 family (src/isa/h8300: H8/300, H8/300H, H8S, H8SX)

- **[BINUTILS]** (above) also gives `include/opcode/h8300.h` and
  `opcodes/h8300-dis.c`, the H8/300 family opcode table (GPL-3.0-or-later):
  every encoding in src/isa/h8300/gen/opcodes.lisp (tools/isagen/h8300.lisp)
  across `AV_H8`, `AV_H8H`, `AV_H8S` and `AV_H8SX`.
- **[H8300PM]** Hitachi / Renesas. *H8/300 Series Programming Manual*,
  *H8/300H Series Programming Manual*, *H8S/2600, H8S/2000 Series Software
  Manual*, and *H8SX Family Software Manual*. Instruction semantics, CCR/EXR
  flags, stack frames, MAC accumulator and addressing modes. *(unverified.)*

### National Semiconductor NS32000 family (src/isa/ns32k: NS32032, NS32532)

- **[BINUTILS]** (above) also gives `include/opcode/ns32k.h` and
  `opcodes/ns32k-dis.c`, the NS32000 opcode table and operand decoder
  (GPL-3.0-or-later): every encoding in src/isa/ns32k/gen/opcodes.lisp
  (tools/isagen/ns32k.lisp), the NS32032 (`list_P032`) and NS32532
  (`list_P532`) processor register maps, and the variable-length displacement
  and addressing mode formats.
- **[NS32KPRM]** National Semiconductor. *Series 32000 Instruction Set
  Reference Manual* and *NS32532 / NS32381 Programmer's Reference Manuals*.
  Instruction semantics, PSR/FSR flags, stack frames, module calls and
  IEEE 754 floating-point extensions. *(unverified.)*

### AMD Am29000 family (src/isa/amd29k: Am29000, Am29050)

- **[BINUTILS215]** GNU binutils 2.15, `include/opcode/a29k.h`
  (GPL-2.0-or-later, pinned in `cpmfile.json` as `binutils-a29k-opc`): every
  encoding in src/isa/amd29k/gen/opcodes.lisp (tools/isagen/amd29k.lisp)
  across Am29000 and Am29050.
- **[AM29KUM]** Advanced Micro Devices. *Am29000 32-Bit Streamlined
  Instruction Processor User's Manual* and *Am29050 Microprocessor User's
  Manual*. Register stack cache (`gr1`), indirect pointers, delayed branches,
  ALU status (`BP`/`FC`), and IEEE 754 FPU accumulators. *(unverified.)*

### DEC PDP-11 (src/isa/pdp11: the LSI-11, 11/34, 11/45, 11/70, J-11)

- **[BINUTILS]** (above) also gives `opcodes/pdp11-opc.c` and
  `include/opcode/pdp11.h`, the PDP-11 opcode table (GPL-3.0-or-later):
  every encoding in src/isa/pdp11/gen/opcodes.lisp (tools/isagen/pdp11.lisp, which
  links the table as it is) and the extension sets (basic, leis, eis, fis,
  fpp, csm, mfpt, mproc, mxps, spl, ucode). `gas/config/tc-pdp11.c` gives
  the extension sets of each CPU (kd11f, kd11e, kb11, j11). The decoding
  authority of the description.
- **[PDP11AH]** Digital Equipment Corporation. *PDP-11 Architecture
  Handbook*, EB-23657-18, 1983 (the scan at bitsavers,
  `pdf/dec/pdp11/handbooks/EB-23657-18_PDP-11_Architecture_Handbook_1983.pdf`,
  read outside the repository). The addressing modes, the instructions
  and their condition codes (Table 5-1, CSM), the floating point (chapter
  6: FPS, FEC, the instructions, the accuracy), Appendix B (the family
  differences table: JMP R, HALT, the PSW address, the FP options, the
  bus errors), Appendix C (the FIS). Facts the files still mark
  *(unverified)* were written from memory before the scan was read.
- **[PDP11PH]** Digital Equipment Corporation. *PDP-11 Processor
  Handbook*, 1979 (the 11/04/34/44/60/70 edition; bitsavers
  `PDP-11_Handbook1979.pdf`). The "Floating Point Processors" chapter:
  which FP11 each processor takes (FP11-A the 11/34A's, FP11-C the
  11/70's), the guard bits and error bounds, LDEXP and LDFPS per option.
- **[LSI11PH]** Digital Equipment Corporation. *LSI-11 Processor
  Handbook* (Microcomputer Processor Handbook), copyright 1975, the
  1975-76 edition (bitsavers
  `pdf/dec/pdp11/handbooks/LSI-11_Processor_Handbook_1975-76.pdf`, read
  outside the repository). Appendix B, B.1 "LSI-11 Instruction
  Execution Time": the SRC and DST times by mode, the Basic Times, the
  KEV11's EIS and FIS times.
- **[PDP1145H]** Digital Equipment Corporation. *PDP-11/45 Processor
  Handbook*, copyright 1973 (bitsavers
  `pdf/dec/pdp11/handbooks/PDP-1145_Handbook_1973.pdf`). Appendix B,
  B.1 "Instruction Execution Time" (pages 217-223: SRC, DST and EF
  times for bipolar, MOS and core memory), B.3 the FPP's.
- **[KDJ11AUG]** Digital Equipment Corporation. *KDJ11-A CPU Module
  User's Guide*, EK-KDJ1A-UG-002, 2nd edition, June 1986 (bitsavers
  `pdf/dec/pdp11/1173/EK-KDJ1A-UG-002_KDJ11-A_CPU_Module_Users_Guide_2ed_Jun86.pdf`).
  Appendix A "Instruction Timing", Tables A-1 to A-6 (the base set, in
  ns and microcode cycles of 267 ns) and A-13 (the FPJ11's).
- **[FP11]** Digital Equipment Corporation. *FP11-B Floating Point
  Processor Maintenance Manual* and the FPP chapter of [PDP11PH]. The F and
  D formats, FPS, FEC. *(unverified; the FPP is not described yet.)*
- **[SIMH]** Open SIMH, https://github.com/open-simh/simh, MIT, commit
  `87eb7d5e96f9ce0ee6ac183e20160e5c486b0712` (2026-09-22), `PDP11/`:
  `pdp11_defs.h` (the model sets IS_SDSD, HAS_JREG4, HAS_ODD, HAS_HALT4,
  HAS_MXPY, HAS_STKLF/STKLR, HAS_MMTR, HAS_2REG, HAS_SPL, HAS_MFPT; the
  trap numbers and priorities), `pdp11_cpumod.h` (the PSW, PAR, PDR, MMR0
  and MMR3 masks of each model), `pdp11_cpu.c` (the trap tables trap_vec,
  trap_clear, trap_load_mmr2; relocR/relocW and the access control
  tables; MUL, DIV, ASH, ASHC; put_PSW; CSM, TSTSET, WRTLCK; the step
  loop's order) and `pdp11_fp.c` (FPS bits, FEC codes). Read for facts and
  their tables; the Lisp is written again from them. The ROM headers of
  the clone were deleted and nothing of it is in the repository.

### IBM System/360 to z/Architecture (src/isa/s390)

- **[BINUTILS]** (above) gives `opcodes/s390-opc.txt`, `opcodes/s390-opc.c`
  and `include/opcode/s390.h` (GNU binutils 2.44, GPL-3.0-or-later): every
  canonical 2-, 4- and 6-byte instruction encoding, operand field bit
  position, minimum CPU level and ESA/zArch mode in
  `src/isa/s390/gen/opcodes.lisp` (`tools/isagen/s390.lisp`).
- **[ZPOP]** IBM. *z/Architecture Principles of Operation*, SA22-7832.
  Instruction formats (RR, RX, RS, SI, SS, RRE, RRF, RI, RIL, RXY, RSY,
  SIY, SIL, RIE, RRS, RIS, RXE), condition codes, 24/31/64-bit addressing
  modes, IEEE 754 binary floating-point and packed BCD conversions.
- **[S370POP]** IBM. *IBM System/370 Principles of Operation*,
  GA22-7000-10, eleventh edition, September 1987 (the scan from
  bitsavers, `pdf/ibm/370/princOps/GA22-7000-10_370_Principles_of_Operation_Sep87.pdf`,
  SHA-256 `8d3e8d98c7ec3e3d15ba7421dfc254b4bfc06db25c2aacb04ad677528c903d20`,
  kept outside git). The S/370 model and the s390 machine (`src/sys/s390`):
  the BC- and EC-mode PSW, the assigned storage locations, the
  interruptions, dynamic address translation, storage keys, prefixing,
  the TOD clock, the clock comparator, the CPU timer and the interval
  timer, the control registers, the channel I/O instructions (SIO, SIOF,
  TIO, HIO, HDV, TCH, CLRIO, STIDC), the CAW, the CSW and format-0 CCWs,
  the decimal and hexadecimal floating-point instructions. Cited by
  chapter and page (for example `[S370POP] 4-6`).
- **[HYPERION]** SDL Hercules 4.x (Hyperion), the System/370, ESA/390
  and z/Architecture emulator, `github.com/SDL-Hercules-390/hyperion`,
  commit `e4b3c8b8a65cbbcaa81f41601ddfae5f99903c27`, Q Public Licence 1.0.
  Read for facts only; no code is copied. The facts the S/370 manual
  does not give: the CKD and CCKD image formats (`ckd.h`, `cckd.h`,
  `cckddasd.c`), the device characteristics, sense and Sense ID bytes of
  the 2314, 3330, 3340, 3350, 3375, 3380 and 3390 (`dasdtab.c`,
  `ckddasd.c`), the 3215 console (`con1052c.c`, `console.c`), and the
  cross-check of the S/370 instructions. Its 3705 (`comm3705.c`,
  `comm3705.h`, MHP's 3705 running NCP, release 0.04 with J. Winkelmann's
  UNITSZ and ACKSPEED) gives what `src/dev/net/c3705` answers VTAM: the
  device keywords and their defaults, the PIUs it answers and sends, the
  Read's buffer offset X'1C', the attention pace, and the Telnet and
  TN3270 negotiation of its client.
- **[TK4]** OS/VS2 MVS 3.8j Tur(n)key 4- System, version 1.00 update 08
  (Jürgen Winkelmann, from Volker Bandke's TK3), as packed in the
  container `goldimage/tk4:v0.4.12` (layer
  `sha256:12e0a1f76758e21301e58b5d87a82bda1020de44a2e9cf3f377fe2de089b980d`),
  kept outside git. Its Hercules configuration (`conf/tk4-.cnf`: the
  3033, 16 MiB, the devices and their addresses) and its IPL script
  (`scripts/ipl.rc`: IPL from 148, the reply to IEA101A) say what the
  machine must have to boot it.
- **[CP037]** The Unicode Consortium. *cp037_IBMUSCanada to Unicode*,
  `MAPPINGS/VENDORS/MICSFT/EBCDIC/CP037.TXT`, as Python 3.14.10's
  `encodings/cp037.py` (generated from it with `gencodec.py`) gives it.
  The EBCDIC code page 037 to Latin-1 tables of `src/lib/ebcdic.lisp`,
  generated from that codec. IBM-1047 differs from it in six bytes, as the
  IBM1047 converter of glibc's `iconv` gives it.
- **[C3705POO]** IBM. *IBM 3704 and 3705 Communications Controllers
  Principles of Operation*, GC30-3004-6, seventh edition, October 1979
  (the scan from bitsavers,
  `pdf/ibm/3704_3705/GC30-3004-6_3704_3705_Communications_Controller_Principles_of_Operation_197910.pdf`,
  SHA-256 `46bfcd3c3b805982e6353600a79d29975614961b6a57606fa1be0e9e067678b7`,
  kept outside git). Chapter 10, the Type 2 and Type 3 channel adapters
  an NCP uses: the six channel commands and their codes (Write X'01',
  Write Break X'09', Write IPL X'05', Read X'02', Sense X'04', No-Op
  X'03'), command reject for the others, the one sense byte and when it
  is reset, the initial, ending and asynchronous status (attention).
  `src/dev/net/c3705`.
- **[SNARS]** IBM. *Systems Network Architecture Reference Summary*,
  GA27-3136-5, sixth edition, November 1983 (the scan from bitsavers,
  `pdf/ibm/sna/GA27-3136-5_Systems_Network_Architecture_Reference_Summary_198311.pdf`,
  SHA-256 `9556feb6ba46da8f2643a755f120a2f5fd3a4763692fdec6da367f2b73c988b6`,
  kept outside git). The FID1 transmission header (chapter 2), the
  request/response header (chapter 3), and the RUs of chapter 4: ACTPU and
  its response with the contents ID, ACTLU, CONTACT, CONTACTED, INOP,
  REQCONT, REQDISCONT, ANA and SIG. Cited by page (for example
  `[SNARS] 4-171`). `src/dev/net/c3705`.
- **[RFC854]** J. Postel, J. Reynolds. *Telnet Protocol Specification*.
  RFC 854, May 1983 (`https://www.rfc-editor.org/rfc/rfc854.txt`, SHA-256
  `f9cb6d4a7d7a67e5a1ac5ae3c2962b1183fb26119632a1617f3c8379820dfb10`). The
  commands and their codes (SE 240, IP 244, SB 250, WILL 251, WONT 252,
  DO 253, DONT 254, IAC 255), each of WILL, WONT, DO and DONT with its
  option code, and IAC IAC as the data byte 255. `src/dev/net/c3705/tn.lisp`.
- **[RFC1576]** J. Penner. *TN3270 Current Practices*. RFC 1576, January
  1994 (`https://www.rfc-editor.org/rfc/rfc1576.txt`, SHA-256
  `1b6b0662db9cd1a41263a120f82ee06b3c1ebc1a8960d8c4ec22cfe6ec5a39d3`). The
  TN3270 negotiation: the options BINARY 0, TERMINAL-TYPE 24 and EOR 25,
  their order, the "IBM-" terminal types, IAC EOR after each 3270 record.
  `src/dev/net/c3705/tn.lisp`.

### DEC Alpha AXP (src/isa/alpha: the 21064 to the 21264)

None of the manuals below was at hand when src/isa/alpha was written. The
order numbers, editions and section numbers are from memory, and each fact
taken from them is marked *(unverified)* in the files, except where
[BINUTILS]'s table or its testsuite gives it.

- **[BINUTILS]** (above) also gives `opcodes/alpha-opc.c` (with
  `include/opcode/alpha.h`), the Alpha opcode table (GPL-3.0-or-later):
  every encoding in src/isa/alpha/gen/opcodes.lisp (tools/isagen/alpha.lisp, which
  compiles the table as it is), the operand fields, and each entry's
  extension tag (`AXP_OPCODE_BASE`, `BWX`, `CIX`, `MAX`; the chip-specific
  PALcode entries `EV4`, `EV5`, `EV6` are left out). The decoding authority
  of the description. Its comments name its own sources: the Alpha
  Architecture Handbook EC-QD2KB-TE version 2 and version 3, the 21064
  HRM EC-Q9ZUA-TE (June 1994) and the 21164 HRM EC-QAEQB-TE (April 1995).
  Its testsuite, `gas/testsuite/gas/alpha/fp.s` and `fp.d` (the same
  release), gives the bytes of one value in the T, D, G, S and F formats,
  written by hand by its authors: an independent check of the memory
  formats (tests/isa/alpha).
- **[QEMU-M68K]** (above, the same QEMU tree) also gives `target/alpha`:
  cpu.c's comments quote [AAH] version 4 on NaN propagation (4.7.10.4:
  prefer the NaN in Fb, then Fa) and tininess (4.7.5: after rounding), and
  set the default NaN "sign bit clear, msb frac bit set". A cross-check
  of those rules and the source of the canonical NaN's sign, not of the
  description.
- **[AAH]** Digital Equipment Corporation (Compaq). *Alpha Architecture
  Handbook*, Version 4, order number EC-QD2KC-TE, October 1998. The
  instruction formats (chapter 3), the instructions and their operation
  (4), the floating-point formats, qualifiers, FPCR and arithmetic traps
  (4.7), the memory model, LDx_L/STx_C and the lock flag (5), the PALcode
  instructions (6), the AMASK bits and IMPLVER values (4.11, appendix D),
  the opcode summary (appendix C). *(unverified: not at hand.)*
- **[AARM]** R. L. Sites, R. T. Witek (eds.). *Alpha Architecture
  Reference Manual*, third edition, Digital Press, 1998, ISBN
  1-55558-202-8. The same architecture with the OpenVMS and Tru64 UNIX
  PALcode interfaces, which the description does not hard-wire (the
  machine's PAL hook). *(unverified: not at hand.)*
- **[EV4HRM]** Digital. *DECchip 21064 and DECchip 21064A Alpha AXP
  Microprocessors Hardware Reference Manual*, EC-Q9ZUA-TE, June 1994: the
  21064's (EV4) and 21064A's (EV45) instruction latencies and issue
  rules. *(unverified: not at hand.)*
- **[EV5HRM]** Digital. *Alpha 21164 Microprocessor Hardware Reference
  Manual*, EC-QAEQB-TE, 1995 (and later editions for the 21164A, EV56,
  and the 21164PC, PCA56): the 21164's latencies (its chapter 2, "Instruction
  latencies"), the cycle counter. *(unverified: not at hand.)*
- **[EV6HRM]** Compaq. *Alpha 21264 Microprocessor Hardware Reference
  Manual*, EC-RJRZA-TE, July 1999: the 21264's (EV6, and EV67/EV68 in
  the later 21264A/B documents) latencies, the cycle counter's format.
  *(unverified: not at hand.)*

### Intel Itanium, IA-64 (src/isa/ia64: Itanium to the 9500)

The manuals were at hand (downloaded through the Internet Archive on
2026-12-08, Intel's own links refusing); the facts taken from them carry
their volume and section in the files.

- **[ITANIUM]** Intel. *Intel Itanium Architecture Software Developer's
  Manual*, Revision 2.3, May 2010. Volume 1, *Application Architecture*,
  document 245317 (sha256 `8a6b8dafa6c2d1b52cdee89c7f89dd8f2d42b67f9c31bbbaac897f56f6e5492d`);
  Volume 2, *System Architecture*, document 245318 (sha256
  `cee89a7875e7cdeb90bd752d3b83a1c7ead8bf203a97fe0b5ea0a59e64e3da70`);
  Volume 3, *Intel Itanium Instruction Set Reference*, document 323207
  (sha256 `67cdd91b3d3781fc432fc1c2c1b31053d1f611ddc5064209431fc32029ffe6f2`).
  The registers, the register stack and the RSE (Vol. 1, 4.1; Vol. 2,
  6), rotation, speculation and the ALAT, the floating-point formats and
  computation models (Vol. 1, 5, Tables 5-2 and 5-6), the bundle formats
  and templates and the immediate formation (Vol. 3, 4, Tables 4-2 and
  4-74), each instruction's Operation pseudo-code (Vol. 3, 2.2) and the
  frcpa and frsqrta tables. FP_REG_EXP_HALF is not defined in the text:
  0xFFFE, the exponent of 0.5, is *(unverified)*.
  Reads of a stacked register past the frame (src/isa/ia64/defia64.lisp,
  GR): "Reading a stacked register outside the current frame will return
  an undefined result. Writing a stacked register outside the current
  frame will cause an Illegal Operation fault." (Vol. 1, 4.1.1); "Reading
  a register outside of the defined general register stack frame
  boundaries ... will return an undefined result. All processors will not
  raise an interruption in this situation." (Vol. 1, 3.5); "Read of a
  register outside the current frame. An undefined value is returned (no
  fault)." (Vol. 3, Table 2-5); "out-of-frame reads are required to
  propagate NaT bits" (Vol. 2, 6.1). Unaligned accesses (mem.lisp): with
  PSR.ac 0 they "may or may not result in an Unaligned Data Reference
  fault based on the implementation", but always do across a 4K boundary,
  and semaphores, ld16 and st16 always do (Vol. 2, 4.5).
- **[ITANIUM9300]** Intel. *Intel Itanium Processor 9300 Series
  Reference Manual for Software Development and Optimization*, document
  323602-001, March 2010 (sha256
  `343196f24e68a6ca8b1731d573330981569d518d5a6709fe2aea558a48d11731`):
  the CPUID families of the Itanium, Itanium 2, 9000/9100 and 9300 (2.1.1)
  and that the 9300 adds no instructions. The 9500's family and features
  are *(unverified)*. Which unaligned accesses the 9300 does in hardware
  (4.16, the events MISALIGNED_LOADS_RETIRED and
  MISALIGNED_STORES_RETIRED): with PSR.ac 0, a load that does not cross
  "the 0-7 or 8-15 byte boundary" and a store that does not cross "the
  0-15 byte boundary of a WB page". The other models' are *(unverified)*
  (src/isa/ia64/model/*.lisp).
- **[BINUTILS]** (above) also gives `opcodes/ia64-opc-a.c`, `-i.c`,
  `-m.c`, `-b.c`, `-f.c`, `-x.c` (with `opcodes/ia64-opc.h`) and
  `bfd/cpu-ia64-opc.c` (GPL-3.0-or-later): every encoding in
  src/isa/ia64/gen/opcodes.lisp (tools/isagen/ia64.lisp compiles the tables as
  they are), the operand fields and kinds, the pseudo-op flags. The
  decoding authority of the description. LLVM's IA-64 target in the
  user's tree has no encodings of its own (its were derived from gas):
  not a source.
- **[IA64-REF]** The reference emulators of tests/isa/ia64/qemu, built in
  the user's ~/ia64-ports: qemu-ia64 (bsd-user) 11.1.50 with an IA-64
  target, at commit 11c56efc64 (2026-11-07), and nephrite-ia64 0.2.0
  (v0.2.0-178-geeeedd95ee, based on QEMU 11.1.50); the toolchain GNU
  binutils 2.41 (ia64-linux-gnu-as, -ld, -objcopy, -objdump). Run as
  programs only, compared with, never read for the description.
- **[IA64-SYSCALLS]** The system call numbers of tests/isa/ia64/qemu
  (wrap.s, qemu.cmake): FreeBSD's sys/kern/syscalls.master (FreeBSD
  16.0-CURRENT, the user's ~/ia64-ports/fbsd at commit c4c88389c660,
  2026-11-07): exit 1, write 4; Linux's
  arch/ia64/kernel/syscalls/syscall.tbl as the qemu tree of [IA64-REF]
  carries it (linux-user/ia64/syscall.tbl), numbered from 1024: exit 1025,
  write 1027. Where each reads its arguments: FreeBSD from the current
  frame's r32 up, Linux from the frame's outputs (r32 + CFM.sol), as the
  qemu tree's bsd-user/ia64 and target/ia64/user.c say *(unverified against
  the kernels' own trap code)*. Facts only, no code taken.

### DEC VAX (src/isa/vax: the VAX-11/780, MicroVAX II, VAX 8600, NVAX)

- **[BINUTILS]** (above) also gives `include/elf/common.h`: the note type
  NT_GNU_BUILD_ID (3, owner "GNU"), which ctil's self-digest clears
  (tools/btil/src/digest.c).
- **[BINUTILS]** (above) also gives `include/opcode/vax.h`, the VAX
  opcode table `votstrs[]` (GPL-3.0-or-later): every opcode in
  src/isa/vax/gen/opcodes.lisp (tools/isagen/vax.lisp, which includes the table as
  it is), its mnemonics and its operand string (the access type and data
  type of each operand). The decoding authority of the description, with
  the generator's errata (one line the manual contradicts: CVTGF's destination).
- **[VAXARM]** Digital Equipment Corporation. *VAX Architecture Reference
  Manual*, second edition, edited by Richard A. Brunner, Digital Press,
  1991, ISBN 1-55558-033-2 (the first edition, 1987, edited by Timothy E.
  Leonard). The data types and the F, D, G and H floating formats, the
  operand specifiers and their UNPREDICTABLE cases, every instruction's
  operation and condition codes, the PSL, exceptions and interrupts and
  the SCB, memory management (P0, P1 and S0 page tables, 512-byte pages),
  the processor registers, and the subsets (the MicroVAX subset and its
  emulated instructions). *(unverified: read from memory, not from a copy
  at hand; the editor of the second edition, the chapters and every fact
  so marked in the files are from memory.)*
- **[VAXHB]** Digital Equipment Corporation. *VAX Architecture Handbook*,
  1981 (the VAX-11/780 era's description of the same architecture: the
  instruction set without the subsets). *(unverified, as above.)*
- **[EMER84]** Joel S. Emer and Douglas W. Clark. "A Characterization of
  Processor Performance in the VAX-11/780". *Proceedings of the 11th
  International Symposium on Computer Architecture (ISCA)*, 1984,
  pp. 301-310. doi:10.1145/800015.808199. A paper (no licence of its own
  applies: its numbers are used, not its text): the 780's cycles per
  instruction group, the base of `src/isa/vax/cost.lisp`'s estimates.
  *(unverified: from memory; no copy was at hand.)*

### The Java Virtual Machine (src/isa/jvm, src/lib/jclass.lisp)

The specifications are Oracle's, under the Limited License Grant of
their front matter: the kit takes facts (opcodes, operands, stack
effects, rules) and short quotes, never their text as a whole.

- **[JVMS21]** Tim Lindholm, Frank Yellin, Gilad Bracha, Alex Buckley,
  Daniel Smith. *The Java Virtual Machine Specification, Java SE 21
  Edition*, 2023-08-23, HTML edition at
  https://docs.oracle.com/javase/specs/jvms/se21/html/ (read 2026-12-04:
  `jvms-2.html` SHA-256
  `2daf4465b92e173300cf363d21be3a8caeada3c36f2832a5e5e13643e6ef0640`,
  `jvms-4.html`
  `9128a4c5a68286f1e4a52c584faf73652c6d47de3aeca5196567198795676fa9`,
  `jvms-6.html`
  `959f0eff5725d9eef0a23f38cb90112c9a90e8a3873a45a2364cb64531a54818`,
  `jvms-7.html`
  `decf8e04016302b04a019fb3d8118a1ccefaa2d5fcc797e3c747d1c03a87d674`).
  The description of src/isa/jvm: the frames, the value kinds and their
  slots (2.4 to 2.6), the floating-point rules (2.8), the class file
  (4.1 to 4.7: src/lib/jclass.lisp), the static constraints (4.9.1), each
  instruction (6.5) and the opcode table (chapter 7; src/isa/jvm/optab.lisp
  was compared with `jvms-7.html` line by line).
- **[JVMS9]** Lindholm, Yellin, Bracha, Buckley. *The Java Virtual
  Machine Specification, Java SE 9 Edition*, 2017-08-07,
  https://docs.oracle.com/javase/specs/jvms/se9/html/
  (`jvms-6.html` SHA-256
  `fc1629d0de33e05f95c955f7434b626c3764f2a1be38b18540bd2d45d8999bcd`).
  The first edition whose bastore and ireturn narrow a boolean
  (src/isa/jvm/model/se9.lisp).
- **[JVMS8]** The same four. *... Java SE 8 Edition*, 2015-02-13,
  https://docs.oracle.com/javase/specs/jvms/se8/html/ (`jvms-6.html`
  SHA-256 `e184c85e612ffcabbeea7e81119a16e49702d7607c42f4c07b01a2a1faf2cbc6`).
  ACC_SUPER always set (4.1), the value sets of FP-strict and other
  methods (2.8.2), the editions before 9 (no boolean narrowing).
- **[JVMS7]** The same four. *... Java SE 7 Edition*, 2013-02-28,
  https://docs.oracle.com/javase/specs/jvms/se7/html/ (`jvms-6.html`
  SHA-256 `0e6247e7460d7652d992a34a8a9c4e7856ef7e921cb21a2026fbb9f32059bda4`).
  invokedynamic's first edition (src/isa/jvm/model/se7.lisp).
- **[JVMS1]** Tim Lindholm, Frank Yellin. *The Java Virtual Machine
  Specification*, first edition, Addison-Wesley, 1996 (JDK 1.0.2). *(unverified:
  not read; the model jdk102 takes its class file versions 45.0 to 45.3
  from [JVMS21] 4.1, and its instructions as [JVMS21]'s less invokedynamic.)*
- **[JLS21]** James Gosling, Bill Joy, Guy Steele, Gilad Bracha, Alex
  Buckley, Daniel Smith, Gavin Bierman. *The Java Language Specification,
  Java SE 21 Edition*, 2023-08-23,
  https://docs.oracle.com/javase/specs/jls/se21/html/ (`jls-15.html`
  SHA-256 `575d903286081248bbd765fc736802c8480fe63e00b4a6b6de141402b4fcaae1`).
  The numeric rules the instructions refer to: integer division and
  remainder (15.17.2, 15.17.3: % of floats is not IEEE's remainder), the
  shifts (15.19), the narrowing conversions (5.1.3).

### Flash (src/isa/avm1, src/isa/avm2, src/lib/swf.lisp, src/lib/abc.lisp)

- **[SWF19]** Adobe Systems Incorporated. *SWF File Format Specification Version 19*,
  2012. SWF container header (`FWS`, `CWS`, `ZWS`), `RECT` bit-packing, tag headers,
  and AVM1 ActionRecord opcodes (`src/lib/swf.lisp`, `src/isa/avm1`).
- **[AVM2]** Adobe Systems Incorporated. *ActionScript Virtual Machine 2 (AVM2) Overview*,
  May 2007. ABC v46.16 binary format (`src/lib/abc.lisp`) and AVM2 instruction set
  (`src/isa/avm2`).

### The R700 family's shader ISA (src/isa/r700)

- **[R700ISA]** AMD. *R700-Family Instruction Set Architecture*, Reference Guide, Revision 1.0a
  (the PDF's dates: February 2011), 392 pages: `R700-Family_Instruction_Set_Architecture.pdf` (PDF
  SHA-256 `692d505d01a833fc418139b434766d28e3bfc0b84f9b038337402b8c13922c8e`), as X.Org keeps it at
  https://xorg.freedesktop.org/docs/AMD/old/ (AMD's own TechDocs link answers with no file), pinned in
  `cpmfile.json` as `amd-r700-isa`. Chapter 10 ("Microcode Formats") is what `tools/isagen/r700.lisp` reads into
  `src/isa/r700/gen/enc.lisp`; chapter 4's table of instructions (4.4) settles the erratum R-1.
- **[MESAR600]** Mesa 26.3.1, `src/gallium/drivers/r600/r600_isa.c` (MIT; Vadim Girlin), pinned in
  `cpmfile.json` as `mesa-r600-isa` (the file at the tag `mesa-26.3.1` on gitlab.freedesktop.org): the
  r600 driver's ALU, CF and fetch opcode tables by GPU generation, which `tests/isa/r700/mesa.cmake`
  compares with [R700ISA]'s values (src/isa/r700/README.md, "Checked against Mesa").

### The GameCube DSP (src/isa/gcdsp)

- **[GCDSPUM]** Duddie (and the Dolphin contributors its version history names). *GameCube DSP User's
  Manual*, version 0.1.8, 2025-07-27: its LaTeX source,
  `docs/DSP/GameCube_DSP_Users_Manual/GameCube_DSP_Users_Manual.tex` in Dolphin's repository at commit
  `288da38dc33fb977279289926d20177292f35b1c` (SHA-256
  `151fdd42fb5f824fb2704cfd18f8de56079e49521546ed669ad4e0ef2a9d33e7`), pinned in `cpmfile.json` as
  `gcdsp-manual`. GFDL-1.2-or-later, not a licence xspe's code may take: `tools/isagen/gcdsp.lisp` reads only its
  facts (each opcode's bit pattern, syntax and flags table) into `src/isa/gcdsp/gen/opcodes.lisp`; the
  semantics of src/isa/gcdsp are written from its chapters 1 (the memory map), 2 (the registers, the
  accumulators' 16- and 40-bit modes, the stacks, sr, the product), 3 (exceptions) and 4 (the opcodes,
  the conditions, the flags, the extended opcodes), cited by section.

### The GBSM83 (src/isa/gbsm83: the Game Boy's CPU)

- **[GBOPCODES]** gbdev. *gb-opcodes*, `Opcodes.json`, https://github.com/gbdev/gb-opcodes at commit
  `376f61c86fdac2048f7ce5fe838ae756b306017e` (2024-12-13), pinned in `cpmfile.json` as `gb-opcodes`.
  CC0-1.0, not a licence xspe's code may take: `tools/isagen/gbsm83.lisp` reads only its facts (each opcode's mnemonic,
  operands, bytes, cycles and flags) into `src/isa/gbsm83/gen/opcodes.lisp`.
- **[MOONEYE]** J. Javanainen. *mooneye-test-suite*, https://github.com/Gekkio/mooneye-test-suite at commit
  `31510e12eea6286d36eea060a6adde755e1067aa`, MIT, read for facts: test ROMs passed by every Game Boy
  model, `acceptance/ei_sequence.s` (an EI right after an EI) and `acceptance/interrupts/ie_push.s` (the
  request chosen between the two pushes of a dispatch), the cases of `tests/isa/gbsm83/sem.lisp`.
- **[PANDOCS]** gbdev. *Pan Docs*, https://github.com/gbdev/pandocs at commit
  `190746a8e7cf1aeb0cb5c341d07f8feaec07e09c` (2026-12-03), CC0-1.0, read for facts: "CPU Registers and
  Flags", "CPU Instruction Set" (each instruction's operation; DAA; the illegal opcodes lock the CPU),
  "Interrupts" (IME, EI's delay, the service's five M-cycles, the order of the requests), "halt" (the
  HALT bug), "Using the STOP instruction". Written again in src/isa/gbsm83. The machine (src/sys/gb) reads
  "Rendering overview", "LCD Control", "LCD Status Registers", "Viewport position (Scrolling)", "VRAM Tile
  Data", "VRAM Tile Maps", "Object Attribute Memory (OAM)", "Palettes", "OAM DMA Transfer", "Timer and
  Divider Registers", "Timer obscure behaviour", "Joypad Input", "Serial Data Transfer (Link Cable)", "Audio
  Overview", "Audio Registers", "Audio Details", "The Cartridge Header", "MBC1", "MBC2", "MBC3", "MBC5",
  "Memory Map", "Reducing Power Consumption" (STOP) and "Power-Up Sequence" (the registers at $0100 without a
  boot ROM); each file names the sections it used.
- **[MOONEYE]** J. Javanainen. *Mooneye Test Suite*, https://github.com/Gekkio/mooneye-test-suite at commit
  `31510e12eea6286d36eea060a6adde755e1067aa` (2026-07-14), MIT: test programs that report through the serial
  port, each with the consoles it was checked on. Read for timings Pan Docs does not give: the OAM DMA's
  start, length and restart (`acceptance/oam_dma_start.s`, `oam_dma_timing.s`, `oam_dma_restart.s`), and that
  a monochrome console reads the bus the transfer does not use (`acceptance/call_timing.s`). Its programs are
  run from [GBTESTROMS], never committed.
- **[GBTESTROMS]** c-sp. *game-boy-test-roms* v7.0, https://github.com/c-sp/game-boy-test-roms/releases
  (`game-boy-test-roms-v7.0.zip`, SHA-256 `b9a9d7a1075aa35a3d07c07c34974048672d8520dca9e07a50178f5860c3832c`):
  compiled test programs, each under its author's licence; the Game Boy machine was run on Mooneye's
  acceptance tests, Blargg's `cpu_instrs`, `instr_timing` and `mem_timing`, and Matt Currie's `dmg-acid2`
  (MIT; its reference picture compared pixel by pixel). Not committed: a local input (docs/tests.md).
- **[SSTGBSM83]** SingleStepTests. *sm83*, https://github.com/SingleStepTests/sm83 at commit
  `f9c30210245dd691661db39f5ace022c465ecc2f` (2024-05-10), MIT, pinned in `cpmfile.json` as `sst-gbsm83` (fetched
  with `XSPE_GBSM83_SST=ON`): 1000 cases of each of the GBSM83's 500 instructions, the state before and after
  and each M-cycle's bus access, which `tests/isa/gbsm83/sstdiff.lisp` compares with the description.

### Control Data: the 160, the 6000 and Cyber series (src/isa/cdc12, src/isa/cdc60, src/isa/cdc48, src/isa/cdc16)

The manuals are the bitsavers scans, read outside the repository
(`pdf/cdc/` at the mirror bitsavers.trailing-edge.com; local copies in
`~/.cache/cdc`, never in git). Some scans have no text layer: their pages
were read as images.

- **[CDC160PM]** Control Data Corporation. *CDC 160 Computer Programming
  Manual*, publication 023a, 1960 (`pdf/cdc/160/`). The 160's instruction
  repertoire and times (storage cycles of 6.4 us), the relative modes, the
  stops, the 01 shifts and MUT.
- **[CDC160ARM]** Control Data Corporation. *CDC 160-A Computer Reference
  Manual*, publication 60014500, revision G, 1965-03. The one's complement
  subtractive adder and its -0 cases (2-1), the address modes and their
  examples (2-5 to 2-8), the banks (relative, direct, indirect, buffer)
  and the bank controls (3-22), P advancing past 7777 (1-3), the
  instructions and their examples (3-12 to 3-24), the times (appendix A).
- **[C170HR]** Control Data Corporation. *CYBER 170 Computer Systems
  Hardware Reference Manual*, publication 60420000, revision J, 1978-01.
  The central processor (section 4, 4-6 to 4-27: every instruction; 4-18
  and 4-19 the normalize, unpack and pack examples; section 5, 5-9 to
  5-12, the floating point format and its special operands; table 5-7,
  the error responses). The peripheral processor instructions (pp. 4-65
  to 4-74: SHN, the
  relative jumps, CRD/CRM/CWD/CWM, the channel instructions and bit 5 of d
  as no-hang, EXN/MXN/MAN), the index adder (table 4-9) and the PP times
  in minor cycles of 100 ns (table 4-11).
- **[C1604RM]** Control Data Corporation. *1604-C Computer Reference
  Manual*, publication 60016700, revision F, 1967-11. The 48-bit line of
  src/isa/cdc48: the instruction word (f 6, b 3, m 15, two to a word) and
  address modification with indirect words (2-2, 2-3), the order of
  instructions and their average times (2-7 to 2-10), every instruction
  (2-11 to 2-41), the internal select and sense codes (3-13, 3-14). Its
  floating point pages are not read yet: FAD, FSB, FMU and FDV are
  refused; the MUF/DVF scaling and the AJP -0 cases are marked
  *(unverified)* in sem.lisp.
- **[C1700RM]** Control Data Corporation. *1700 Computer System Reference
  Manual*, publication 60153100, revision F, 1971-04-22 (bitsavers, `pdf/cdc/1700/`,
  `60153100F_1700_Computer_System_Reference_Manual_Apr71.pdf`).
  The 16-bit line of src/isa/cdc16: the instruction formats and the
  address modes with table 3-2 and its examples (3-3 to 3-8), every
  instruction (3-9 to 3-19), negative zero (3-20), the interrupt system
  and table 4-1 (4-1 to 4-8), program protect, the A/Q channel's Reply
  and Reject (section 5), the times (appendix A). The Reject for an
  address nobody answers, DVI's remainder sign when it is not 0, and
  SNO/SNF leaving the indicators are marked *(unverified)* in the source.
- **[CY18HR]** Control Data Corporation. *Cyber 18 MOS Processor Macro
  Level Hardware Reference Manual*, publication 96768300, revision B,
  1977-09; and *Cyber 18 Processor with MOS Memory Macro Level Hardware
  Reference Manual*, the same publication, revision D, 1981-07 (bitsavers,
  `pdf/cdc/1700/cyber_18/`). src/isa/cdc16's model cy18: the enhanced
  storage reference addressing (table 4-8) and instructions (table 4-9),
  the field reference, enhanced skip, decrement and repeat and transfer
  instructions (4-17 to 4-19, tables 4-10, 4-11), the miscellaneous
  instructions (table 4-12, figures 4-1 and 4-2), times from appendix C
  where its text layer is legible. Revision D is read for LRG and SRG
  only. The 65K mode, the paging and the micro memory are not described.
- **[C3600RM]** Control Data Corporation. *3600 Computer System Reference
  Manual*, publication 60021300, revision K, 1966-10 (bitsavers scan,
  no text layer). Architectural model (`src/isa/cdc48/model/cdc3600.lisp`,
  `src/sys/cdc3600`): 48-bit one's-complement 1604-compatible central processor
  expanded to up to 262,144 words in eight 32,768-word core modules (18-bit
  physical addressing), Operand Bank (`OB`) and Instruction Bank (`IB`)
  registers, hardware storage-protection bounds checking, and 18-bit buffered
  data channels; CDC 3600-only extended byte/field opcodes outside the 1604
  instruction table remain *(unverified)* until the scan is transcribed.
- **[C3300RM]** Control Data Corporation. *3300 Computer System Reference
  Manual*, publication 60157000, revision K, 1970-03. Architectural model
  (`src/isa/cdc48/model/cdc3300.lisp`, `src/isa/cdc48/sem24.lisp`,
  `src/sys/cdc3300`): 24-bit one's-complement lower-3000-series central
  processor (one 24-bit `f/b/m` instruction per word, `A`/`Q`, `B1`–`B3`,
  6-bit character `LCH`/`SCH`), up to 262,144 words (128 x 2,048-word physical
  frames, 18-bit addressing), 16-entry Page Index File (`PIF`) relocation and
  write-protection (3311 Multiprogramming Module), and 18-bit buffered data
  channels; exact lower-3000 opcode sub-codes and BDP/floating-point units
  remain *(unverified)* until the full manual scan is transcribed.
- **[C3200RM]** Control Data Corporation. *3200 Computer System Reference
  Manual*, publication 60043800, revision H, 1966-12. Appendix B
  ("Rounding", table B-2, pages B-11 and B-12) read for the 1604's
  floating point rounding in `src/isa/cdc48/sem.lisp` (the 3200's 36-bit
  coefficient rounds on the bit below it; the 1604's manual does not say, so
  the rule is *unverified* there); shared lower-3000 24-bit `f/b/m` word
  format and one's-complement arithmetic referenced by `cdc3300`.
- **[C180VS]** Control Data Corporation. *CYBER 170/180 Virtual State
  Hardware Reference*, volume 2, publication 60458890, revision G,
  1988-08. Architectural model (`src/isa/cy180`, `src/sys/cy180`): 16 ×
  64-bit `X` data registers, 16 × 48-bit `A` address registers, 48-bit
  Process Virtual Address (PVA: 4-bit ring, 12-bit segment, 32-bit byte
  offset), mixed 16-bit and 32-bit big-endian instruction encodings,
  ring-bracket segment descriptors with 4 KiB page tables, IEEE/Cyber-180
  64-bit floating-point core ops, and exchange/trap mechanisms; exact
  opcode numbering and full NOS/VE hardware exchange-package layout
  remain *(unverified)* until the scan is transcribed.
- **[C205HR]** Control Data Corporation. *CYBER 200 Model 205 Computer
  System Hardware Reference Manual*, publication 60256020, revision C,
  1983-11. Architectural model (`src/isa/cy200`, `src/sys/cy205`): 256 ×
  64-bit register file (`R0` hardwired zero), 48-bit bit-addressed 64-bit
  word memory with 4 KiB page tables, 32-bit scalar and 64-bit
  descriptor-driven memory-to-memory vector instructions with
  control-vector bit-masking, gather/scatter/compress in strict
  sequential element store order, and station processor channel I/O;
  exact opcode assignments, 512 KiB large-page associative registers, and
  VSOS deadstart protocol remain *(unverified)* until the scan is
  transcribed.
- **[C7600RM]** Control Data Corporation. *7600 Computer System Reference
  Manual*, publication 60258200, revision C, 1971-02
  (`pdf/cdc/cyber/cyber_70/7600/`). Not read yet: the 7600 model's
  differences are marked *(unverified)*.
- **[C170-800HR]** Control Data Corporation. *CYBER 170/180 Computer
  Systems, CYBER 170 State Hardware Reference*, publication 60469290,
  revision H, 1987-08. No text layer; not read yet: the 865's 800-series
  behaviour is DtCyber's, marked *(unverified)*.
- **[C6000HR]** Control Data Corporation. *6000 Series Computer Systems
  Hardware Reference Manual*, publication 60100000, revision AL, 1978-08
  (and revision D, 1967-02). No text layer; the 6000 PP facts the files
  take from it are marked *(unverified)* until its pages are read.
- **[DTCYBER]** Kevin Jordan et al. *DtCyber*, the CDC 6000/Cyber
  emulator, `https://github.com/kej715/DtCyber`, commit
  `fe0ae6df52ed54152dbb674bcf6ffed369acf2ea` (2026-12-06), GPL-3.0. A
  cross-check only (facts, no code): pp.c's one's complement adders and
  IndexLocation agree with [CDC160ARM] 2-1 and [C170HR] table 4-9; cpu.c
  gave the instruction lengths, the exchange package's layout, the error
  exit's word and the cases the manual leaves open; float.c and shift.c,
  linked into a harness outside the repository, gave the same results as
  src/isa/cdc60/float.lisp on 7200 operand pairs (src/isa/cdc60/README.md).

### USB host controllers (src/dev/usb/ehci, src/dev/usb/xhci)

The OpenHCI controller (src/dev/usb/ohci) is [OHCI], under the PS2 above.

- **[EHCI]** Intel Corporation. *Enhanced Host Controller Interface
  Specification for Universal Serial Bus*, Revision 1.0, March 12, 2002.
  The USB 2.0 host controller of src/dev/usb/ehci: the capability and
  operational registers and the ports (chapter 2), the iTD, qTD and QH
  (chapter 3), the frame index, the periodic and asynchronous schedules,
  the queue heads' overlay and the interrupts (chapter 4); the sections
  are cited in the file and in its tests (tests/dev/usb/ehci). *Version not
  pinned (not on the server: Intel's site refuses an automated
  download); every register and descriptor bit taken from it was checked
  against [FBSDUSB], and the values the specification leaves to the
  implementation are [QEMU]'s.*
- **[XHCI]** Intel Corporation. *eXtensible Host Controller Interface for
  Universal Serial Bus (xHCI)*, Revision 1.2, May 2019. The host
  controller of src/dev/usb/xhci: the command, event and transfer rings, the
  commands, the interrupters and the root hub (chapter 4), the
  registers (chapter 5), the TRBs and the event ring segment table
  (chapter 6), the Supported Protocol capability (7.2); the sections are
  cited in the file and in its tests (tests/dev/usb/xhci). *Version not
  pinned (not on the server, as [EHCI]); every register, TRB and
  completion code bit taken from it was checked against [FBSDUSB], and
  the values the specification leaves to the implementation are
  [QEMU]'s.*
- **[FBSDUSB]** FreeBSD 15.1-RELEASE-p6, `/usr/src/sys/dev/usb/controller`,
  BSD-2-Clause: `ehcireg.h` (SHA-256
  `b5e0ee3cdde82b0357f0a58169ac295ac1b95ac4aa38f3ceead54df625c3a6ac`) and
  `ehci.h` (`20ac0547847878ad0c2819ec8d575b737fd2ee7bc6cdd2a00478272a3996d417`):
  the EHCI registers' offsets and bits, the link pointers' types, the
  iTD's, qTD's and QH's fields; `xhcireg.h`
  (`3975398c4daa705e6713d94bf27285821e8360f8b8d024bb8bc3a4f64c11596d`) and
  `xhci.h` (`da0cf72e76e914d33be091df552b997e38059dfb12c324fe059b2213859225eb`):
  the xHCI registers' offsets and bits, the TRB types, the completion
  codes, the slot context's fields, the event ring segment table's
  entry. Read for facts, nothing copied.
- **[QEMU]** QEMU, https://gitlab.com/qemu-project/qemu, commit
  `75cad51ead69055b4b192587856afffb5df63f9b` (2026-11-16),
  GPL-2.0-or-later, read for facts: `hw/usb/hcd-ehci.c` (the capability
  registers' values: CAPLENGTH 20h, no companion, IST 8; a port's reset
  value; an iTD's XactErr on an IN only; NakCnt reloaded from RL; a
  qTD halted at the first error of a port with no device, which
  src/dev/usb/ehci reads [EHCI] another way and says so), `hw/usb/hcd-xhci.c`
  (the register space's layout: CAPLENGTH 40h, RTSOFF 1000h, DBOFF
  2000h; HCSPARAMS2 and HCCPARAMS1; the Supported Protocol
  capabilities' words, the USB 3 ports first; a port's PORTSC with no
  device, PR and WPR doing nothing there; CSS and CRS; the event ring
  full; Address Device for a port with no device: USB Transaction Error,
  before any context is written); `hw/ide/core.c` (SHA-256
  `d247ef250d0cd08bfac38d6b66ad3163d546b7eb3fa80ccf6c62de00f4d5e199`:
  an ATA disk's Status at rest READY_STAT | SEEK_STAT, 50h; a register
  of a channel with no device reads 0) and `hw/ide/atapi.c`
  (`5d968e8c62877d8f0263a53bdcd8557e4ce1cd799a3f7bb95b1e1b3e0720d62e`:
  the packet commands a unit attention lets through; a medium change
  reported as UNIT ATTENTION 28h), for src/dev/storage/ata; `hw/pci/msi.c`
  (`ffb228f697a54f7534d57c872a5f6013e5a50779a912df20f377805565dee57f`: a
  vector's data with its low MME bits the vector; an MME past MMC clamped;
  a masked vector's message pending, the pending bits read only, those of
  unmasked vectors sent when MSI is enabled) and `hw/pci/msix.c`
  (`81859a764122f149a02a06d96e310010f0256db3e1cef17ad5e9925302334712`: a
  vector masked by the function or its entry, the entries masked at
  reset, a pending bit sent when unmasked and left set when its event
  ends), for src/dev/bus/pci; `hw/nvme/ctrl.c`
  (`47c1eb1ad322551b3a2282358c89879eec55911977b33c365f56050f1aad9a27`:
  CAP's MQES, CQR, TO and MPSMAX; a start that fails setting CSTS.CFS, its
  checks; CC 0 after a Controller Reset; SHST cleared with SHN; Identify's
  RAB, ACL, AERL, CCTEMP and power state descriptor; the composite
  temperature 323 K; the doorbell errors' events only with a request
  outstanding; the events kept while their type is masked, 64 at most; the
  admin queue's vector not coalesced) and `include/hw/pci/pci_regs.h`
  (`e2b24e08881d657ee166c5e754f0258d0355273b2ae5daeb3c7064dab17e96b5`:
  PCI_PM_CAP_VER_1_2, 3, the power management capability's version), for src/dev/storage/nvme.

### PCI functions (src/dev/bus/pci)

- **[PCIE]** PCI-SIG. *PCI Express Base Specification*, revision 3.0 and later (*unverified*: from memory, the
  document not read; the edition to pin when it is). A link's lanes carry 2.5 and 5 GT/s with 8b/10b encoding
  (PCIe 1 and 2), 8, 16, 32 GT/s with 128b/130b (PCIe 3, 4, 5). cmake/gpuslots.cmake: the bandwidth of a GPU's
  narrowest link to the CPU's memory (docs/multigpu.md, "The links"), from Linux's sysfs `current_link_speed` and
  `current_link_width`.

- **[NVME14]** NVM Express, Inc. *NVM Express Base Specification*,
  revision 1.4, 10 June 2019 (ratified), SHA-256
  `71bb15e4749c1dd6ae582a17ffe964b3318221cbaaa17a1ddc8261a88f101e91`
  (https://nvmexpress.org/wp-content/uploads/NVM-Express-1_4-2019.06.10-Ratified.pdf).
  Its section 2 gives the PCI configuration space of an NVMe function,
  which src/dev/bus/pci takes for any function: the MSI capability's 64-bit
  layout with per-vector masking (2.3), the MSI-X capability (2.4), D3hot
  blocking interrupts (2.2.3); and the interrupt behaviours, MSI on a
  status bit's rise (7.5.1), MSI-X's masking and pending bits (7.5.2).
  src/dev/storage/nvme: the PCI Express configuration space of a controller (2),
  the controller registers (3.1), the queues, the command and completion
  formats, PRP lists and the status codes (4.1-4.6), the Admin command set
  (5: Abort, Asynchronous Event Request, Create and Delete I/O queues, Get
  and Set Features with the features 01h-0Bh, Get Log Page with the Error,
  SMART / Health and Firmware Slot logs, Identify), the NVM command set (6:
  namespaces, Flush, Read, Write, Write Zeroes), the resets, queue setup,
  interrupts, initialization and shutdown (7.3-7.6), NQNs (7.9); the
  sections are cited in the files and in their tests (tests/dev/storage/nvme).
- **[PCIREGS]** Linux's `include/uapi/linux/pci_regs.h` as QEMU carries it,
  `include/standard-headers/linux/pci_regs.h` at [QEMU]'s commit (SHA-256
  `51d2a1344da2a56e913e9d69b3b5d90eaaf4fb0bf96e672a5674ea819182c69b`),
  GPL-2.0 WITH Linux-syscall-note: the MSI and MSI-X capabilities' register
  offsets and bits, and the MSI-X table entry's layout (16 bytes: the
  message address, its upper half, the data, the vector control), which
  the PCI specifications (not public) define, for src/dev/bus/pci. Read for
  facts, nothing copied.
- **[FBSDPCI]** FreeBSD 16.0-CURRENT (main-n290673-9d48e88e0236),
  `/usr/include/dev/pci/pcireg.h` (SHA-256
  `726a86cbda3d280135977337c7b19ecbaefc7b5da61d27b774b99cf756d2bc24`),
  BSD-2-Clause: the same capabilities' bits and a table entry's Mask bit,
  against which src/dev/bus/pci's were checked. Read for facts, nothing copied.

### virtio (src/dev/bus/virtio)

The OASIS documents are kept outside git in `~/sh0inx/data/manuals/virtio/`.
src/dev/bus/virtio cites their sections; its revision numbers are 9 (0.9.5)
and 10 to 13 (1.0 to 1.3). Read for facts, nothing copied.

- **[VIRTIO095]** Rusty Russell. *Virtio PCI Card Specification v0.9.5
  DRAFT*, 2012 May 7, 62 pages, SHA-256
  `e16cc7bd228d44407133fded970feed8142f03c99e1902019e84f293ded65498`
  (https://ozlabs.org/~rusty/virtio-spec/virtio-0.9.5.pdf). The legacy
  interface: the PCI IDs (2.1), the I/O BAR header (2.2.2), the ring
  layout, the feature bits of appendix B, virtio-mmio version 1 (appendix
  X).
- **[VIRTIO10]** OASIS. *Virtual I/O Device (VIRTIO) Version 1.0*,
  Committee Specification 04, 03 March 2016, SHA-256
  `264b25a0363fe4fe47461fc4279efeb03d1c480bb132a735e20718802c7097d4`
  (https://docs.oasis-open.org/virtio/virtio/v1.0/cs04/virtio-v1.0-cs04.html).
  The device types and features of revision 10.
- **[VIRTIO11]** OASIS. *Virtual I/O Device (VIRTIO) Version 1.1*,
  Committee Specification 01, 11 April 2019, SHA-256
  `214594f42450eb92316c5c9063d77658a103d53abe1a0b3292a5ca8905a1b935`
  (https://docs.oasis-open.org/virtio/virtio/v1.1/cs01/virtio-v1.1-cs01.html).
  The packed ring and the features 33 to 38, CCW revision 2.
- **[VIRTIO12]** OASIS. *Virtual I/O Device (VIRTIO) Version 1.2*,
  Committee Specification 01, 01 July 2022, SHA-256
  `b58d555d1d5ddaed8589bc147ab5e064ebe4f3d0eb9573d4fcc69cfa45421c40`
  (https://docs.oasis-open.org/virtio/virtio/v1.2/cs01/virtio-v1.2-cs01.html).
  Shared memory regions, RING_RESET and NOTIF_CONFIG_DATA, the common
  configuration to 3Ch.
- **[VIRTIO13]** OASIS. *Virtual I/O Device (VIRTIO) Version 1.3*,
  Committee Specification Draft 01, 06 October 2023, SHA-256
  `3423e9507f2c363fc8e7bbdd013afc0436ed2954b79aa34db55cbf9afa07d45d`
  (https://docs.oasis-open.org/virtio/virtio/v1.3/csd01/virtio-v1.3-csd01.html;
  the same bytes as https://docs.oasis-open.org/virtio/virtio/v1.3/virtio-v1.3.html).
  The primary source: status (2.1), features (2.2), the configuration
  space (2.5), the split and packed rings (2.6-2.8), notifications (2.9),
  the PCI (4.1), MMIO (4.2) and CCW (4.3) transports, the device types (5),
  the reserved feature bits (6).
- **[LNXVIRTIO]** Linux's uapi headers as Arch Linux's linux-api-headers
  1:7.1-1 installs them in `/usr/include/linux/`: `virtio_ids.h` (SHA-256
  `e9957fd3ce022c978b4d06e6e222e74d9cb4697d17cda4001608b635c9516c0f`),
  `virtio_config.h`
  (`f105ac7d1ef044091ed5f2bd2d6b53c9b9f8717cc5a454c76e36ec1ded723cab`),
  `virtio_pci.h`
  (`fbe121a1bdfedfe6bc511d293cdbff1de37db5acf62cd35048e81309de6dd512`),
  `virtio_mmio.h`
  (`562812983bfea61bf5e1b29d8368f6bec5c398aec2a1a79489266ff73905fd91`),
  `virtio_ring.h`
  (`37a41ddca1c8832ce55c097ded42984f58489381b3273753ac42d5bbad43dc2c`),
  BSD-3-Clause. The device IDs, the register offsets, `vring_need_event`;
  checked against [VIRTIO13], nothing copied.

### Storage controllers (src/dev/storage/ata)

- **[ATA6]** T13. *Information Technology - AT Attachment with Packet
  Interface - 6 (ATA/ATAPI-6)*, working draft T13/1410D revision 3a, 14
  December 2001 (the standard is ANSI INCITS 361-2002), SHA-256
  `a39075eee5434a28fdf69be200696e8abcb451aefe98fa8a33ee08170b588a5c`,
  as course reading lists keep it
  (https://pdos.csail.mit.edu/6.828/2018/readings/hardware/ATA-d1410r3a.pdf).
  src/dev/storage/ata: the registers and how both devices take a write (7.1-7.15,
  tables 14-18), interrupts (6.3), the 48-bit feature set (6.20), the
  commands (clause 8), IDENTIFY DEVICE and IDENTIFY PACKET DEVICE (8.15,
  8.16), PACKET (8.23), the protocols and resets (9.1-9.12), a single
  device's answers for the absent one (9.16); the sections are cited in
  the files and in their tests (tests/dev/storage/ata).
- **[ATA3]** X3T13. *Information Technology - AT Attachment-3 Interface
  (ATA-3)*, working draft X3T13/2008D revision 7b, 27 January 1997 (the
  standard is ANSI X3.298-1997), SHA-256
  `fc9d1c42b0b3ef916c790bafed05e96d9eba3b221c0e0d3e914e6f948ddd0237`
  (https://www.scs.stanford.edu/22wi-cs212/pintos/specs/ata-3-std.pdf).
  src/dev/storage/ata: RECALIBRATE (7.20), which later standards make
  obsolete and a BIOS of 1998 sends.
- **[ATA5]** T13. *Information Technology - AT Attachment with Packet
  Interface - 5 (ATA/ATAPI-5)*, working draft T13/1321D revision 3, 29
  February 2000 (the standard is ANSI NCITS 340-2000), SHA-256
  `c6f6b158d1ddf30211c481a24fa271732d472421781ac8497275a0f051da876e`
  (https://stuff.mit.edu/afs/sipb/contrib/doc/specs/protocol/ata/d1321r3.pdf).
  [ATA6] 6.2 makes CHS translation obsolete and points here for it.
  src/dev/storage/ata: CHS translation (6.2), IDENTIFY DEVICE's words 1,
  3, 6 and 53-58 (6.2.1, C.2.1), the addressing errors (6.2.2),
  INITIALIZE DEVICE PARAMETERS (8.16).
- **[BMIDE]** B. Hosler, Intel Corporation. *Programming Interface for Bus
  Master IDE Controller*, revision 1.0, 16 May 1994, SHA-256
  `64b75a969ee24e5f9ad1727c99f0ba9f48a2e5d97ec38ca54422147e41b772c0`
  (https://pdos.csail.mit.edu/6.828/2005/readings/hardware/IDE-BusMaster.pdf):
  the interface SFF-8038i took up (the SFF committee's own copy is not
  public): the PRD table, the command, status and table registers, the
  status bits after a transfer, the errors (src/dev/storage/ata/bmdma.lisp).
- **[MMC5]** T10. *SCSI Multi-Media Commands - 5 (MMC-5)*, working draft
  T10/1675-D revision 4, 24 October 2006, SHA-256
  `cbf10837b80b3264ab4269a882157b28ba0a10ca1bfd6871bab20ba05563531c`
  (https://www.13thmonkey.org/documentation/SCSI/mmc5r04.pdf): a drive's
  resets and unit attentions (4.1.5, 4.1.6), the commands a DVD-ROM
  drive answers (clause 6: INQUIRY's data for ATAPI, READ (10) and (12),
  READ CAPACITY, READ TOC/PMA/ATIP's formats fabricated for a DVD, START
  STOP UNIT, PREVENT ALLOW MEDIUM REMOVAL, GET CONFIGURATION with the
  feature descriptors of 5.3, GET EVENT STATUS NOTIFICATION's media
  class, READ DISC INFORMATION), the LBA to MSF translation
  (table 641), the sense codes (annex F) (src/dev/storage/ata/atapi.lisp).
- **[FBSDATA]** FreeBSD 16.0-CURRENT (main-n290673-9d48e88e0236),
  `/usr/include/sys/ata.h` (SHA-256
  `550dc5a6d83806a7d0546618b5b86da1cfcf836539ba748b771c4c5679b05c39`),
  BSD-2-Clause: struct ata_params, IDENTIFY DEVICE's and IDENTIFY PACKET
  DEVICE's words and bits, against which src/dev/storage/ata's were checked.
  Read for facts, nothing copied.
- **[FBSDCAM]** The same FreeBSD, `/usr/include/cam/scsi/scsi_all.h`
  (SHA-256 `e63ff6e26b62a0eead6c936f2d10895070cbaa4d136ab7dd8ffdb92bbd50e10f`),
  BSD-2-Clause: struct scsi_inquiry_data (the version values, RMB) and
  struct scsi_sense_data_fixed (the fixed sense format 70h, the sense
  keys), which stand for SPC-3 (not on the server) in
  src/dev/storage/ata/atapi.lisp. Read for facts, nothing copied.
- **[SPC3]** T10. *SCSI Primary Commands - 3 (SPC-3)*, working draft
  T10/1416-D revision 23, 4 May 2005, SHA-256
  `cf959ee5b5f80a857134e067a1bab36d03da8dba2d23d0ae429c972cca8adf5c`
  (https://www.13thmonkey.org/documentation/SCSI/spc3r23.pdf): MODE
  SELECT (6) and (10), their PF and SP bits, the parameter list length and
  its errors (6.7, 6.8, table 96), which [MMC5] 6.12 defers to
  (src/dev/storage/ata/atapi.lisp).
- **[AHCI131]** Intel Corporation. *Serial ATA Advanced Host Controller
  Interface (AHCI)*, revision 1.3.1, SHA-256
  `3bbd4b7fc7dbef60948f3e56575d860ffc02a4d3571a20cd757aa2b22fa8e56a`
  (https://www.intel.com/content/dam/www/public/us/en/documents/technical-specifications/serial-ata-ahci-spec-rev1-3-1.pdf).
  src/dev/storage/ahci: the HBA's and the ports' registers (3.1, 3.3), the
  received FIS structure, command list, command table and PRDT (4.2),
  the port's state machine (5.3), errors and their recovery (6.1, 6.2),
  the resets (10.4), interrupts (10.7); the sections are cited in the
  files and in their tests (tests/dev/storage/ahci).
- **[FBSDAHCI]** FreeBSD 15.1-RELEASE-p6, `/usr/src/sys/dev/ahci/ahci.c`
  (SHA-256 `e2fa349c22cde3d015a095d38e7ed5ce3455e26d6b9830e48094e9116efa8a8f`)
  and `ahci.h` (`e55cb5afaadca5537eaa9f4d99284c2176fb3ad9ed85f0ba3a9aeab0a5f481d1`),
  BSD-2-Clause: the bytes of the H2D Register FIS it builds
  (ahci_setup_fis) and of the D2H Register FIS it reads, which the
  Serial ATA specification (not public) defines, for src/dev/storage/ahci. Read
  for facts, nothing copied.
- **[QEMU-PC]** QEMU, https://gitlab.com/qemu-project/qemu, commit
  `c883f556042f9b8d6714829836161a371e6398ea` (2026-11-19),
  GPL-2.0-or-later, read for facts; and its FreeBSD package 11.1.2
  (`qemu-system-x86_64 -machine q35`), run as the reference for the Q35
  machine's devices. `hw/ide/ich.c` (SHA-256
  `073c70223df2e5b4757fe789fda3adb7f0e96b5d8fc389125ed1175b6616ba52`:
  ich9-ahci's IDs 8086h:2922h, revision 02h, Cache Line Size 08h, INTA#,
  MSI at 80h with one vector, the SATA capability and BAR4), `hw/ide/ahci.c`
  (`1cee32157e2f18d338bad80fe9145693a171d6bfaa68ff21433f809b3848561a`:
  CAP's 6 ports and 32 slots, IS set again while a port's cause stays,
  the PIO Setup FIS's bytes) and `hw/ide/ahci-internal.h`
  (`888e9b0c5784cb067bc816647346f63523b9dd004756d028aabdab0e45da0677`: the
  ABAR's 4 KiB, the signatures EB140101h and 00000101h), for src/dev/storage/ahci.
  For src/dev/video/vga: `hw/display/vga.c`
  (`0cbbd0dff5e17e981f80491f7421472ac49ca1494e436a05c2cdfe0366fed085`: the
  VGA registers' write masks, the window's chain-4, odd/even and planar
  accesses with the write and read modes, the chain-4 alias, the DISPI
  registers' fix-up and the legacy registers an enabled mode sets, the
  text and graphics drawing, the dumb retrace, the reset),
  `hw/display/vga-helpers.h`
  (`f3ba51e4e46380143242cea62c850b12c7c7f6bf27e3e1f098eba4ccc1b3948f`: the
  glyph and line drawing), `hw/display/vga_int.h`
  (`ea9b7946065dc371a804e425e9345757979c2237ce4b67d0b69131ab6b944505`: the
  6-to-8-bit DAC widening), `hw/display/vga-pci.c`
  (`0ed16f751dbfac6f2c5e7cf984e37151abb3fc568f171a5b189b6f54c870376e`: the
  IDs 1234h:1111h, class 0300h, BAR0 prefetchable, BAR2's 4 KiB with the
  ports at 400h, the DISPI registers at 500h and the extension at 600h,
  vgabios-stdvga.bin as the ROM) and `include/hw/display/bochs-vbe.h`
  (`a72518caebd6dfcdb45ee45e97fed47a4909f48a688613188d59d5f9a4820731`: the
  DISPI indexes, IDs B0C0h-B0C5h, the ENABLE bits, the maxima 16000 x
  12000 x 32). The subsystem 1AF4h:1100h, revision 00h and the BARs' sizes
  as QEMU 11.1.2's `info pci` shows them on q35.
  For src/dev/input/ps2: `hw/input/pckbd.c`
  (`422c143acf84e6221eac018a1ebf5b2bf602d947b542afca7d99bb6ad3a31c7a`: the i8042's
  status and command-byte bits, its commands, the output port, the
  extended state's sources of the output buffer and their order; the
  dos input back end's status bits 0 and 5, tools/dosload's IRQ 1 stub,
  *unverified*: QEMU's reading, not IBM's or Intel's document) and
  `hw/input/ps2.c`
  (`41f9d064181e3b292c79f88eba16445b18813421c3c17813769b8bb81d7975b2`: the keyboard's
  and mouse's commands and replies, the command replies put before key
  data, the 16-byte queues, the IntelliMouse rate sequences, the packet
  format and clamping, `translate_table` and its use on each byte sent
  (F0h setting the next byte's bit 7), the modifiers kept and the
  sequences of Pause and Print Screen by them, in set 2 and set 1). The order of the commands Linux sends, from a QEMU 11.1.2 run
  with `-trace pckbd_*,ps2_*` booting the wattOS R13 live CD.
- **[KEYCODEMAPDB]** keycodemapdb, https://gitlab.com/keycodemap/keycodemapdb,
  commit `f5772a62ec52591ff6870b7e8ef32482371f22c6` (2023-02-28), the
  copy QEMU 11.1.2 carries in `subprojects/keycodemapdb`; GPL-2.0-or-later
  or BSD-3-Clause, read for facts. `data/keymaps.csv` (SHA-256
  `26a8da612aafebc67b69d7c47a35a86a912f5576d15f6e1447928d49b4de6117`): each
  key's USB HID usage and its AT set 1 and set 2 codes (the first row of
  each usage), src/dev/input/ps2's tables, the same table QEMU makes its own
  from; its Sun and ADB columns for the keyboards of those machines.
- **[HID-UT]** USB Implementers Forum, *HID Usage Tables for Universal
  Serial Bus (USB)*, version 1.7 (dated 01/27/2026 on usb.org's document
  library, which now serves 1.7 for the 1.5 page too), `hut1_7.pdf`, SHA-256
  `65e85bd8cb146a7ee5c905bf5ab0a12a6d6925d1c866bad609a772fbdfeb8df5`.
  Section 3 (usage page 01h Generic Desktop, 07h Keyboard/Keypad, 09h
  Button); section 4.1 (Joystick 04h, Gamepad 05h; X 30h, Y 31h, Z 32h, Rx
  33h, Ry 34h, Rz 35h); section 4.2 (X increases from left to right, Y from
  far to near: a stick's y down positive); chapter 10 (page 07h: Keyboard a
  and A 04h, Return 28h, DELETE (Backspace) 2Ah, the arrows 4Fh to 52h,
  LeftControl E0h), and the boot report's modifier byte: src/lib's
  host-key-event and the abstract HID state (src/lib/hid.lisp, hidkeys.lisp),
  the key commands' names. SDL 3.4.16's `SDL_scancode.h` (SHA-256
  `d5e3bb25b523b61ed354189919f2bcb058f0f2fa08e0529ce8e21480937c8ca5`) gives
  the same numbers: its scancodes are page 07h's usages.
- **[WHATWGENC]** WHATWG, *Encoding Standard*, Living Standard, last updated 2026 (index-windows-1252:
  the bytes 80-9F of Windows-1252 as Unicode). Facts (a table of 32 values) in
  src/os/orbis/hle/ces.lisp.
- **[W3CPAD]** W3C, *Gamepad*, W3C Working Draft 19 November 2026,
  https://www.w3.org/TR/2026/WD-gamepad-20261119/, "Remapping" (the Standard
  Gamepad): buttons 0-3 the right cluster's bottom, right, left and top, 4-7
  the front buttons (top left, top right, bottom left, bottom right), 8-9 the
  centre cluster's left and right, 10-11 the sticks' presses, 12-15 the left
  cluster's top, bottom, left and right, 16 the centre button; axes 0-3 the
  sticks' x and y, negative left and up. The abstract controls'
  arrangement (src/lib/hid.lisp *HID-CONTROLS*); their places in
  centimetres are not from it *(unverified)*.
- **[FBSDNVME]** The same FreeBSD, `/usr/include/dev/nvme/nvme.h`
  (SHA-256 `06f6ad1fdf9fa1e9b51fdab4e5b0fbc9d32212cc1e52730e75945867438528a3`),
  BSD-2-Clause: the controller registers' and the status field's bits, and
  the offsets of the Identify controller and namespace structures, the
  error log entry, the SMART / Health and firmware pages that src/dev/storage/nvme
  writes, printed with `offsetof` on that system and found equal to
  [NVME14]'s. Read for facts, nothing copied.

### File formats and algorithms

- **[ECMA119]** Ecma International. *ECMA-119, Volume and File Structure of
  CDROM for Information Interchange* (= ISO 9660). Disc images, directory
  records, multi-extent files (src/lib/iso.lisp). *Edition not pinned.*
- **[JOLIET]** Microsoft Corporation. *Joliet Specification: CD-ROM
  Recording Spec ISO 9660:1988 Extensions for Unicode*, version 1, 1995
  *(unverified: from memory)*: a supplementary volume descriptor whose
  escape sequence is "%/@", "%/C" or "%/E" holds a directory tree with
  UCS-2 big-endian names (src/lib/iso.lisp); a PS3 disc image read here
  has one, with names its primary tree cannot hold.
- **[ECMA130]** Ecma International. *ECMA-130, Data interchange on read-only
  120 mm optical data disks (CD-ROM)*, 2nd edition, June 1996. The 2352-byte
  raw sector (sync, header, the Mode 2 subheader before 2048 bytes of user
  data) of a PS1 disc's data track (src/sys/ps1/disc.lisp).
- **[ELF]** *System V Application Binary Interface*, ELF generic ABI (gABI).
  Headers, program headers, TLS (src/lib/elf.lisp). The program headers and
  the note format, where ctil's self-digest clears the GNU build-id
  (tools/btil/src/digest.c). *Edition not pinned.* src/rec/elfexe.lisp, the
  executable of cbcaot --exec: the header's and the program headers' fields,
  PT_PHDR before any loadable segment, the loadable segments in the order of
  their addresses, and each one's address and file offset equal modulo its
  alignment. That Linux gives AT_PHDR from the loadable segment that holds
  the program headers in the file is from memory of fs/binfmt_elf.c
  *(unverified)*; the executables ran on Linux 7.3.5 (2026-12-14).
- **[RFC1950]** P. Deutsch, J-L. Gailly. *ZLIB Compressed Data Format
  Specification version 3.3*. RFC 1950, 1996.
- **[RFC1951]** P. Deutsch. *DEFLATE Compressed Data Format Specification
  version 1.3*. RFC 1951, 1996. Compressed SELF segments (src/lib/inflate.lisp).
- **[RFC8259]** T. Bray, Ed. *The JavaScript Object Notation (JSON) Data
  Interchange Format*. RFC 8259, December 2017: the grammar libSceJson2's
  parser reads (src/os/orbis/hle/json.lisp).
- **[RFC8878]** Y. Collet, M. Kucherawy. *Zstandard Compression and the
  'application/zstd' Media Type*. RFC 8878, February 2021: the frame, the
  blocks, the literals (Huffman, 4.2), the sequences and FSE (4.1), the
  predefined distributions and the codes' baselines (3.1.1.3.2), the repeated
  offsets (3.1.1.5); src/lib/zstd.lisp. Its decoder's output is held to the
  zstd CLI's (zstd 1.5.7, the Zstandard Authors, BSD-3-Clause or GPL-2.0)
  inputs in tests/lib/zstd.lisp.
- **[LZMA-SPEC]** Igor Pavlov. *LZMA Specification* (7-Zip LZMA SDK, public
  domain): range decoder, 11-bit adaptive probability model, 12-state
  context machine, literal/match/rep and distance slot/direct/align trees
  (src/lib/lzma.lisp). Verified against `xz --format=lzma` in
  tests/lib/chdcodec.lisp.
- **[RFC9639]** M. van Beurden, A. Weaver. *Free Lossless Audio Codec
  (FLAC)*. RFC 9639, December 2024: frame header sync and CRC-8, UTF-8
  coded frame/sample numbers, CONSTANT/VERBATIM/FIXED/LPC subframes, Rice
  and Rice2 residuals, stereo decorrelation and frame CRC-16
  (src/lib/flac.lisp). Verified against `flac` in tests/lib/chdcodec.lisp.
- **[MAME-CHD]** The MAME project (`src/lib/util/{chd,chdcodec,huffman,cdrom}.{h,cpp}`,
  BSD-3-Clause): CHD v3/v4/v5 headers, compressed v5 Huffman+RLE hunk maps
  with CRC-16-CCITT, codecs (`zlib`, `zstd`, `lzma`, `huff`, `flac`,
  `cdzl`, `cdzs`, `cdlz`, `cdfl`), `CHT2`/`CHTR`/`CHCD` CD track metadata
  and 4-frame track alignment (src/lib/chd.lisp).
- **[PSDEVWIKI-PKG]** PS3 Developer Wiki, *PKG files* (`https://www.psdevwiki.com/ps3/PKG_files`):
  192-byte big-endian PKG header (`0x7F504B47`), retail (`0x8000`,
  AES-128-CTR with `gpkg_key`) vs debug/PS3HEN (`0x0000`, 64-byte SHA-1
  counter stream cipher), metadata TLV records, 32-byte item records, and
  PS3HEN custom `dev_hdd0/` / `dev_rewrite/` install paths
  (src/sys/ps3/loader/pkg.lisp).
- **[ZSTDSEEK]** The Zstandard Authors. *Zstandard Seekable Format*,
  `contrib/seekable_format/zstd_seekable_compression_format.md` of
  https://github.com/facebook/zstd (BSD-3-Clause or GPL-2.0): frames, then
  the seek table in a skippable frame (magic 184D2A5Eh): each frame's
  compressed and decompressed size and, with the descriptor's bit 7, its
  XXH64's low 32 bits; the frames' count, the descriptor and the magic
  8F92EAB1h *(unverified: as ScarletNX's z3ds.c and Azahar's
  file_derived.h use it, not read itself)*. The stream of Azahar's z3ds
  (src/sys/ctr/loader/z3ds.lisp).
- **[XXHASH]** Y. Collet. *xxHash*, https://github.com/Cyan4973/xxHash,
  BSD-2-Clause: XXH64 (its primes, rounds, merge and avalanche, as
  `doc/xxhash_spec.md` gives them; written from memory *(unverified)*, held
  to the answers of xxh64sum 0.8.3 on 0, 3 and 100 bytes and to the
  checksums of zstd's frames); the frame checksum of [RFC8878] 3.1.1 is its
  low 32 bits with seed 0.
- **[RFC6716]** J-M. Valin, K. Vos, T. Terriberry. *Definition of the Opus
  Audio Codec*. RFC 6716, September 2012, https://www.rfc-editor.org/rfc/rfc6716.txt
  (cpmfile.json `rfc6716`, its SHA-512). The decoder (sections 3, 4 and 6,
  Appendix B; src/lib/opus). Its Appendix A, the reference source (SHA-1
  86a927223e73d2476646a1b933fcd3fffb6ecc8c of the archive, A.1), is
  normative; it is a code component under the Simplified BSD License. The
  tests build only its `src/opus_compare.c`, at test time, from the pinned
  text.
- **[RFC8251]** J-M. Valin, K. Vos. *Updates to the Opus Audio Codec*. RFC
  8251, October 2017. Sections 3 to 10 change the Appendix A code of
  [RFC6716]; section 11 gives new test vectors and their SHA-1s
  (tests/lib/opus/sha1.cmake).
- **[RFC7845]** T. Terriberry, R. Lee, R. Giles. *Ogg Encapsulation for the
  Opus Audio Codec*. RFC 7845, April 2016. Section 5.1.1, the channel mapping
  of a multistream decoder.
- **[OPUSVEC]** The Opus test vectors of [RFC8251] section 11,
  https://www.ietf.org/proceedings/98/slides/materials-98-codec-opus-newvectors-00.tar.gz
  (cpmfile.json `opus-testvectors`, its SHA-512). Public test data, kept in
  the package cache, never in git (cmake/opus.cmake).
- **[APPNOTE]** PKWARE. *.ZIP File Format Specification* (APPNOTE.TXT),
  version 6.3.10, 2022-11-01,
  https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT. A zip's
  records (4.3.7 the local header, 4.3.12 the central directory's, 4.3.16
  its end), the flags (4.4.4), the methods (4.4.5), the CRC-32 (4.4.7) and
  zip64's markers (4.4.8, 4.4.16, 4.4.22): a Vita VPK installed
  (src/sys/vita/loader/vpk.lisp), lib's CRC32 (src/lib/inflate.lisp).
- **[FIPS197]** NIST. *Advanced Encryption Standard (AES)*. FIPS PUB 197.
  The S-box and its inverse, the GF(2^8) products of MixColumns and
  InvMixColumns and the transformations, one definition all the users below
  share (src/core/crypto/aes.lisp). SELF and disc sector decryption (src/core/crypto/aes-modes.lisp). The A64 AESE, AESD,
  AESMC, AESIMC (src/isa/a64/crypto.lisp) and their A32 forms
  (src/isa/a32/crypto.lisp); the transformations x86's
  AES-NI pages name (src/isa/x86/aes.lisp, checked against the host CPU
  by x86_hostdiff); tests/isa/a64/vsem.lisp
  checks AESE and AESMC on Appendix B's first round (the input, the first
  round key, the state after ShiftRows and after MixColumns) *(unverified:
  the bytes written from memory; the result agrees with them, and
  a64_qemu_vec agrees with qemu-aarch64 on other states)*.
- **[FIPS180]** NIST. *Secure Hash Standard (SHS)*. FIPS PUB 180-4, 2015.
  The A64 SHA1C, SHA1P, SHA1M, SHA1H, SHA1SU0, SHA1SU1, SHA256H, SHA256H2,
  SHA256SU0, SHA256SU1 (src/isa/a64/crypto.lisp) follow its round
  functions through [SAILARM]'s SHA1hash and SHA256hash.
  SHA-1 for NIDs (src/core/crypto/sha1.lisp); SHA-256 at run time, section 6.2 with
  the constants of 4.2.2 and 5.3.3 worked out from their definitions
  (src/core/crypto/sha256.lisp), for Tegra's SE (src/dev/soc/tegra/se.lisp); the
  examples "abc" and the two-block message are tests/dev/soc/tegra's expected
  digests (also what OpenSSL 3 and FreeBSD's sha256(1) give).
  SHA-512 (section 6.4, the constants of 4.2.3 and 5.3.5) for the kit
  builder's `file(SHA512)` (tools/gui/cmk.c), which checks the stand-in fonts
  `cmake/cpmfile.cmake` fetches against cpmfile.json's hashes.
- **[SIMG]** The Android Open Source Project. libsparse's
  `sparse_format.h` (Apache-2.0), the Android sparse image format,
  https://raw.githubusercontent.com/aosp-mirror/platform_system_core/main/libsparse/sparse_format.h
  read on 2026-12-04 at `refs/heads/main` (no commit could be pinned: the
  log is refused to automated reads): the 28-byte little-endian header
  (magic ED26FF3Ah, version 1.0, header and chunk header sizes, block size,
  blocks, chunks, checksum) and the 12-byte chunk header (RAW CAC1h, FILL
  CAC2h with 4 bytes of pattern, DONT_CARE CAC3h, CRC32 CAC4h; the chunk's
  blocks and its bytes with the header). The images of src/dev/storage/blk's
  medium (an SD card's, an ATA disk's); the images the tests and the runs read were made by
  img2simg of FreeBSD's android-tools 37.0.0.
- **[HACTOOL]** SciresM. hactool 1.4.0, https://github.com/SciresM/hactool,
  ISC, commit `1d64a83450e025622f3468c28fc4164dad2c5ef6`, as [SCARLETNX]
  vendors it (src/nx/runtime/driver/hactool at ScarletNX commit
  `6ad95d2d07d7ad1adef79a80e3a12c5e800f3a5c`), read 2026-12-04 for facts:
  nca.c (an AES-CTR section's counter: the section header's 8 bytes at 140h
  reversed, then the big-endian offset over 16), nca.h and ivfc.h (the IVFC
  header at 8 of a section header, its six levels, the RomFS at the last's
  offset; the RomFS header and its directory and file entries). Used by
  tools/emummc (nca.c); none of its code is in xspe. src/os/horizon/loader
  reads a dump by the same facts, read 2026-12-07 at ScarletNX commit
  `705f4ace1fa0397e080775b8e66c6284a1ef38ed`: nca.c and nca.h (the header's
  fields: the content type, the two key generation fields and the master
  key generation one less than the larger, the key area's index and its
  third key for AES-CTR, the rights ID; an NCA2's section headers each
  sector 0; a plain header a decrypted NCA's; the section header's
  PFS0 superblock and IVFC levels, and its sparse and compression tables),
  pki.c (header_key, key_area_key_* and titlekek_* made from the master
  keys and their sources), xci.c and xci.h (the header's magic at 100h,
  after a card key area of 1000h bytes or not, the root HFS0's offset at
  130h, its partitions), pfs0.h and hfs0.h (the tables); tests/os/horizon's
  mknsp.c writes its synthetic dumps by them, and ScarletNX's extraction
  (`scarletnx -x`, hactool) reads those dumps back, the update's too.
- **[FATGEN]** Microsoft. *FAT: General Overview of On-Disk Format*
  (fatgen103), version 1.03, 2000-12-06 *(unverified: from memory)*: the
  FAT32 boot sector and BPB, the FSInfo sector, the 28-bit FAT entries,
  the directory entries and long names. tools/emummc's volumes (fat32.c)
  are checked by FreeBSD 15's fsck_msdosfs and by mtools 4.0.48, which
  read them as FAT32 without complaint.
- **[UEFI]** UEFI Forum. *Unified Extensible Firmware Interface
  Specification*, chapter 5, "GUID Partition Table (GPT) Disk Layout"
  *(unverified: from memory, version not checked)*: the protective MBR,
  the 92-byte header at LBA 1 and its backup at the last LBA, 128 entries
  of 128 bytes, the CRC-32s; a GUID's first three fields little-endian.
  tools/emummc (emummc.c).
- **[SP800-38A]** M. Dworkin. *Recommendation for Block Cipher Modes of
  Operation: Methods and Techniques*. NIST Special Publication 800-38A,
  December 2001. The CBC-AES128 (F.2.1, F.2.2) and CTR-AES128 (F.5.1)
  vectors of tests/dev/soc/tegra, for Tegra's SE datapath
  (src/dev/soc/tegra/se.lisp); checked against OpenSSL 3's aes-128-cbc and
  aes-128-ctr.
- **[SP800-38D]** M. Dworkin. *Recommendation for Block Cipher Modes of
  Operation: Galois/Counter Mode (GCM) and GMAC*. NIST Special Publication
  800-38D, November 2007, https://doi.org/10.6028/NIST.SP.800-38D
  *(not read for this work: the algorithm written from memory)*. GHASH's
  multiplication (algorithm 1), J0 from an IV that is not 96 bits, the
  tag over additional data alone: tools/emummc's aes128_gmac (crypt.c),
  checked by tests/emummc against pyca/cryptography 50.0.1's AES-GCM
  with a 16-byte IV.
- **[IEEE1619]** IEEE. *IEEE Standard for Cryptographic Protection of Data
  on Block-Oriented Storage Devices*, IEEE Std 1619-2007. XTS-AES: the tweak
  (the data unit's number encrypted with the second key), multiplied by x in
  GF(2^128) for each block (src/core/crypto/aes-modes.lisp, AES-XTS); its test vector 2 in
  tests/lib/cipher.lisp *(unverified: the bytes written from memory;
  OpenSSL 3.5.9's EVP_aes_128_xts gives the same)*. The Switch writes the
  tweak's number big-endian ([SWITCHBREW] "NCA"); that test's vector of it
  (key 00..1Fh, sectors 5 and 6 of 200h bytes) is OpenSSL 3.5.9's with the
  IV the sector big-endian, whose SHA-256 is the pyca/cryptography answer of
  tools_emummc's test.
- **[LIBHAC]** LibHac, https://github.com/Thealexbarney/LibHac, MIT, as
  [SCARLETNX] ports it in `src/nx/runtime/driver/hactool/storage.c` and
  `nca.c` (BucketTree, IndirectStorage, AesCtrCounterExtendedStorage, from
  Ryubing's copy), read for facts 2026-12-07 at ScarletNX commit
  `705f4ace1fa0397e080775b8e66c6284a1ef38ed`: a bucket tree's nodes of 4000h
  bytes (the L1 node's header with the tree's end, the second-level nodes,
  the entry sets, each a header of index, count and end), an update's
  relocation entries (14h bytes: virtual offset, physical offset, storage 0
  the base's or 1 the update's) and counter entries (10h bytes: offset, at 8
  whether it is encrypted, at Ch its generation, which takes the counter's
  bytes 4 to 7), past the counter table's end the section's own counter, the
  tables AES-CTR from the section header at 100h and 120h. Written as Lisp
  from these facts in src/os/horizon/loader/dump.lisp.
- **[MORTON66]** G. M. Morton. *A computer oriented geodetic data base and a
  new technique in file sequencing*. Technical report, IBM Ltd., Ottawa, 1966.
  Z-order (Morton) layout of swizzled RSX textures and surfaces.
- **[AZAHARFONT]** Azahar, https://github.com/azahar-emu/azahar, commit
  `7f1303a8344724598015a3e48a4bc5aef77090fc`:
  `externals/open_source_archives/include/shared_font.app.romfs.h`, the 3DS
  shared font system archive's open stand-in that B3n30's
  citra_system_archives builds (Weiyi Wang's RomFS builder,
  GPL-2.0-or-later): a RomFS of `cbf_std.bcfnt.lz`, made from Montserrat
  (SIL Open Font License 1.1) and GNU Unifont 10.0.05 (GPL-2.0-or-later with
  the font embedding exception). Pinned in cpmfile.json
  (`azahar-shared-font`, SHA-512) and fetched by cmake/ctr.cmake into the
  package cache, never into git; tools/isagen/ctrfont.lisp writes its bytes for APT's
  GetSharedFont (src/sys/ctr/service/font.lisp), as ScarletNX's
  cmake/ctr_system_archives.cmake serves it ([SCARLETNX]).
- **[NOTOFONTS]** The Noto Project Authors. *Noto Sans*,
  https://github.com/notofonts/notofonts.github.io, commit
  `1849072fd17c2f59a818adde39331cddbbf77bec`
  (`fonts/NotoSans/hinted/ttf/NotoSans-Regular.ttf`), and *Noto Sans CJK*,
  https://github.com/notofonts/noto-cjk, commit
  `f8d157532fbfaeda587e826d4cd5b21a49186f7c` (the region subsets
  `Sans/SubsetOTF/JP/NotoSansJP-Regular.otf`, `SC/NotoSansSC-Regular.otf`
  and `KR/NotoSansKR-Regular.otf`), all under the SIL Open Font License 1.1.
  The open stand-ins of the PS3's firmware fonts
  (src/sys/ps3/lv2/flash.lisp): Noto Sans for the Latin files, Noto Sans JP,
  SC and KR for the Japanese, Chinese and Korean ones, one regular face for
  every family and weight of a script. Pinned in cpmfile.json (`noto-sans`,
  `noto-sans-jp`, `noto-sans-sc`, `noto-sans-kr`, SHA-512) and fetched by
  cmake/ps3.cmake into the package cache, never into git. Which firmware
  file is of which script is [RPCS3]'s (`Modules/cellFont.cpp`,
  `cellFontOpenFontset`; `rpcs3/Emu/RSX/Overlays/overlay_fonts.cpp`).
- **[NXFONTS]** The stand-ins of the Switch's shared fonts, as [SCARLETNX]
  compiles them in (`cmake/shared_fonts.cmake`, `cpmfile.json`): *Noto Sans
  JP, SC, TC and KR Subsets*, `dist/fonts/NotoSans{JP,SC,TC,KR}-Subset.ttf`
  of ScarletNX at commit `777f377013806bc4cdbbc0306eca6e7e9c835df2`, made by
  its `tools/subset_fonts.py` from Google Fonts at commit
  `e7db6ca603fd4862010383ff17ffd6cc4ffac1c0`, each subset to its script's
  standard character set (JIS X 0208, GB 2312, Big5, KS X 1001) and ASCII
  (The Noto Project Authors, SIL Open Font License 1.1); and yuzu's
  controller button glyphs, FontNintendoExtended,
  `src/core/file_sys/system_archive/data/font_nintendo_extended.cpp` of
  Eden's mirror (https://github.com/eden-emulator/mirror) at commit
  `2b87305d319f0bd04da36fb96314934f37b12637` (copyright 2019 yuzu Emulator
  Project, GPL-2.0-or-later). Each is pinned in cpmfile.json (`noto-sans-*-subset`,
  `yuzu-oss-extension`, SHA-512) and cmake/plfont.cmake reads them from
  `XSPE_PL_FONT_DIR`, ScarletNX's package cache, or the package cache fetched at
  configure time, never from git; tools/plfont (ScarletNX's `src/nx/nn/pl_font.c`
  at 6954af42, ported) gives each cmap U+E000 to U+E1FF and writes their bytes
  for the binary: pl:u's shared fonts (src/os/horizon/service/pl.lisp).
- **[TRUETYPE]** Microsoft. *OpenType Specification 1.9.1*, "glyf - Glyf data
  table" (https://learn.microsoft.com/en-us/typography/opentype/spec/glyf,
  updated 2024-05-31), read 2026-12-22: a simple glyph's flags and packed
  coordinates, a composite's parts, their flags, the order of the 2 by 2
  matrix, and an offset that is not scaled unless its flag says so. The fields
  of the other tables that `src/lib/truetype.lisp` reads (cmap 4 and 12, head,
  hhea, hmtx, loca, maxp) are checked by what they give: the glyph, the width
  and the picture of 525 characters in five fonts, against FreeType's.
- **[3DBREW]** 3DBrew, the Nintendo 3DS wiki, https://www.3dbrew.org/, as
  [SCARLETNX]'s 3DS sources cite it (not read directly for xspe; but
  "Certificates" read 2026-12-08, raw wiki text, for tools/emummc's
  eTicket certificate: the signature type, signature and padding, issuer
  40h, key type (1 RSA-2048), name 40h, expiry, the RSA-2048 public key:
  modulus 100h, exponent, 34h of padding): "CIA", "Title metadata", "Certificates", "NCSD", "NCCH",
  "NCCH/Extended Header", "ExeFS", "RomFS", "SMDH", "3DSX Format",
  "Memory layout", "Configuration Memory", "SVC", "IPC", "HID Shared
  Memory", "Filesystem services". The layouts of src/sys/ctr's loader and
  of its kernel's pages and IPC words *(unverified against the console)*.
- **[SCARLETNX]** ScarletNX, https://github.com/scarletnx/ScarletNX, commit
  `c2057750a376efca3f983cdadb2c5ad6b060ab1f` (2026-12-06), GPL-3.0-or-later: the 3DS's loader,
  `src/3ds/loader/decrypt.c` (the aes_keys.txt names and the first value kept, the key scrambler, the
  CIA's CBC layer and its title key, the NCCH's AES-CTR layer: its sections, keys and counters; seed
  crypto and a system title's fixed key refused), `tar.c` (a bundle, with the POSIX ustar header it reads
  as Azahar's TarArchive does), `dlc.c`, `mapped.c` and `ncsd.c` (an update laid over the game, a
  cartridge's update partition, the DLC's contents), `services/am.c` and `fs.c` (am:app's answers for a
  DLC, SelfNCCH's update RomFS, the NCCH archive), `services/hid.c` (the sensors' sections and their
  entries at rest), `services/swkbd.c` (the keyboard's cut text) and `kernel/kernel.c` (GetSystemInfo,
  GetProcessInfo, the resource limit's calls, Break 3 and 4, OutputDebugString), ported as Lisp in
  src/sys/ctr (loader/crypt.lisp, tar.lisp, dlc.lisp, cia.lisp, ncch.lisp; service/am.lisp, fs.lisp,
  hid.lisp, applets.lisp; kernel/svc.lisp). Its hid.c is checked against [AZAHAR]'s hid.cpp and hid.h at
  commit `6c025867e35223037590c4b366142f2748e436a5` (2026-12-08; hid.cpp last changed at `c3f3d1f`):
  MAX_CIRCLEPAD_POS 0x9A, CIRCLE_PAD_AVERAGING 3, the touch entry's place kept with valid 0 after a
  release, accelerometer_coef 512, gyroscope_coef 14.375, the raw entries, the calibration's stand-in
  {0, 6700, -6700} on each axis.
- **[CMAKE]** Kitware. *CMake 3.31 Documentation*, as installed with
  CMake 3.31.12 (FreeBSD packages cmake-core-3.31.12 and cmake-doc-3.31.12,
  /usr/local/share/doc/cmake/html): cmake-language(7) (the arguments,
  variable references, lists, the scopes of functions, macros and
  directories), cmake-commands(7) (`if`'s operators and their order,
  `foreach`, `list`, `string`, `file`, `math`, `execute_process`,
  `cmake_parse_arguments`, `configure_file`,
  `cmake_host_system_information`), cmake-policies(7) (CMP0054 quoted
  arguments in `if`, CMP0126 the cache beside the normal variables) and
  cmake(1)'s `-E` commands, and string()'s "Regex Specification". This is
  the source of the kit builder's reader of the CMake language
  (tools/gui/cmk.c) and of its regular expressions (tools/gui/rx.c).
  cmake 3.31.12 itself was the check:
  - For ps3 hle and nx lle, the reader and cmake give the same Lisp files in
    the same order, and the same `<build>/gen` files.
  - Of the alternatives in a regular expression, CMake takes the first that
    matches, not the longest, as cmake/mtldevice.cmake's
    `(\([^)]*\)|[^ ]+)` shows.
- **[CMAKE45]** Kitware. CMake 4.5.1, its modules as installed on Linux
  (/usr/share/cmake/Modules), read 2026-12-11: `Compiler/GNU.cmake` sets the
  depfile flags of a GNU compiler, `-MD -MT <DEP_TARGET> -MF <DEP_FILE>`,
  and `-std=c99` and `-std=gnu99` for `C_STANDARD 99` without and with the
  extensions; `CMakeCCompilerId.c.in` identifies the compiler by its
  predefined macros (`__GNUC__` for GNU, `__clang__` ...) and writes
  `INFO:compiler[ID]` into the file it compiles. The cc command line that
  the kit's build gives (tools/xcc/README.md, "The cc command line").
- **[GCC16]** Free Software Foundation. GCC 16.2.1 (20261122), the gcc(1)
  of the CachyOS packages, run on 2026-12-11 for what it does, not read:
  `-MD` writes the dependencies to `-o`'s file with `.d` for its extension
  (the input's name, without its directory, when there is no `-o`); `-MF`
  names the file; each `-MT` is a target, as given, joined by a space;
  `-MMD` leaves out the system headers; `-c`, `-S` or `-E` with `-o` and
  two files is a fatal error. tools/xcc/src/main.lisp ("The cc command line") does
  the same. Run again on 2026-12-13 for tools/xcc/src/cpu.lisp ("The CPU of the
  link"): the macros that `-dM -E` gives for `-march=x86-64`, `x86-64-v2`
  to `v4` and `k8-sse3`, and with `-m32` for `i386`, `i486`, `pentium`,
  `pentium-mmx`, `pentiumpro`, `pentium2`, `pentium3` and `k8-sse3` (the
  table of tests/xcc/march.cmake); the default `-march` (`x86-64`); a CPU
  with no long mode refused with `-m64` and taken with `-m32`, as the
  `x86-64` levels are; `-mtune` refuses the levels; `-Q --help=target`
  writes `-march=` and `-mtune=` with tabs before the value; `-pthread`
  defines `_REENTRANT`; a core's macros are `__NAME` and `__NAME__`;
  `-m32` gives the sizes and alignments of tests/xcc/layout.c that
  `i386-sysv` has; `-Woverflow` warns of a signed constant past the
  unsigned type of the width only (2147483648 to `int` is silent, and
  200 to `signed char` is `-Wconversion`'s).
- **[GCC15-CPUINFO]** Free Software Foundation. GCC 15.2.0,
  `gcc/common/config/i386/cpuinfo.h` (tag `releases/gcc-15.2.0`,
  GPL-3.0-or-later WITH GCC-exception-3.1), read on 2026-12-13 for facts
  only: the cores of `get_amd_cpu` (family 17h models 0 to 1Fh `znver1`,
  20h to 2Fh `znver2` with CLWB, 30h and above `znver2`; family 19h models
  0 to 0Fh `znver3`, 10h to 1Fh and 60h to AFh `znver4`, another `znver4`
  with AVX512F or `znver3` with VAES; family 1Ah models 0 to 77h `znver5`)
  and of `get_intel_cpu` for family 6 (4Eh, 5Eh, 8Eh, 9Eh, A5h, A6h
  `skylake`; 55h `skylake-avx512`; 97h, 9Ah, AAh, ACh, B7h, BAh, BEh, BFh
  `alderlake`; 8Fh, CFh `sapphirerapids`). tools/xcc/src/cpu.lisp's table of
  `-march=native`. Family 1Ah model 44h gave `znver5` from gcc 16.2.1's
  `-march=native` on a Ryzen 9 9950X3D ([GCC16]).
- **[FBSD-AR5]** The FreeBSD Project. ar(5), FreeBSD 15.0-RELEASE
  (https://man.freebsd.org/cgi/man.cgi?query=ar&sektion=5), read on
  2026-12-13: the magic `!<arch>\n`, the head of 60 bytes of a member and
  its fields, the even place of each head, GNU's (SVR4's) names ending with
  `/`, the long names in `//` as `/N`, BSD's `#1/N`, and the symbol tables
  `/` and `__.SYMDEF`. tools/xcc/src/ar.lisp. GNU ar 2.47 made the archives of
  tests/xcc/cclink.cmake.
- **[LINUX-UAPI71]** The Linux kernel's user-space headers 7.1
  (`linux-api-headers` 7.1-1 of the CachyOS packages, `LINUX_VERSION_CODE`
  459008), read 2026-12-11, GPL-2.0 WITH Linux-syscall-note, facts only:
  `asm/unistd_64.h` (x86-64: `read` 0, `write` 1, `close` 3, `lseek` 8,
  `mmap` 9, `munmap` 11, `getpid` 39, `clock_gettime` 228, `exit_group`
  231, `openat` 257, `unlinkat` 263, `renameat` 264),
  `asm-generic/fcntl.h` (`O_CREAT` 0100, `O_TRUNC` 01000, `O_APPEND` 02000,
  octal), `linux/time.h` (`CLOCK_REALTIME` 0, `CLOCK_MONOTONIC` 1),
  `asm-generic/errno-base.h` and `errno.h` (ENOENT 2, EBADF 9, ENOMEM 12,
  EACCES 13, EFAULT 14, EEXIST 17, EINVAL 22, ENOSYS 38). The answer of the
  C bitcode's `sys K` on Linux and x86-64 (tools/xcc/README.md, "The
  executable (L1)").
  - In MATCHALL and REPLACE, `^` matches again at the start of each search.
  - tools/gui/tests/regex.txt is cmake's output for 965 such cases.
  - tools/gui/tests/options/{nx,ps3,n64}.lh are `cmake -LH`'s cache entries
    (names, types, docs; values left out, they are the host's) for those
    machines, made by tools/gui/tests/options/golden.sh; `xmb --options`
    gives the same.

  One difference comes from cmake. On FreeBSD it gives 0 for
  `TOTAL_PHYSICAL_MEMORY`, so CMakeLists.txt sets the ctil workers to 1
  there. The reader gives hw.physmem.
- **[CLHS]** The Common Lisp syntax and operators, as the kit builder's
  Lisp reader and graph used them (tools/gui/sexp.c, and tools/gui/lgraph.c
  until it was removed with the old window on 2026-12-13),
  from memory of the ANSI standard (X3.226-1994) and the Common Lisp
  HyperSpec *(unverified against their text: neither was read)*. Checked
  against ECL 26.5.5 (FreeBSD package ecl-26.5.5) instead:
  - the 25 names lgraph.c draws as special operators (`block` to
    `unwind-protect`) are each `special-operator-p`;
  - the standard macros it draws as forms (`and`, `when`, `loop`, `setf`,
    `destructuring-bind`, ... `declaim`) each have a `macro-function`.
    `declare` is neither (a declaration, drawn as a form by choice) and
    `proclaim` is a function.
  The reader's syntax (lists, vectors `#(`, strings, characters `#\`,
  numbers, keywords, `'`, `` ` ``, `,`, `,@`, `#'`, `;` and `#| |#`
  comments) was checked only on the tree's own files: it reads each of the
  1691 src/**/*.lisp files to its end, nothing left over (2026-12-07).
- **[XMISCFIXED]** X.Org. font-misc-misc 1.1.3 (FreeBSD package
  font-misc-misc-1.1.3), the misc-fixed fonts `6x13-ISO8859-1.pcf.gz`,
  `7x13B-ISO8859-1.pcf.gz` and `5x8-ISO8859-1.pcf.gz`. They are public
  domain ("Public domain font. Share and enjoy."). The old window's
  letters were 6x13 and 7x13B. Now only 5x8 is used (tools/gui/font.h,
  made by tools/gui/fontgen.c): it stands in for the VGA BIOS's 8x8 font
  in xmb's 8x8 letters away from DOS (`bfont.c`: `xmbtools`, `xmbflat`).
- **[BOARDS]** The outline of the Nintendo Switch's mainboard (HAC-001),
  from memory *(unverified)*: no photograph, teardown or version was read.
  It is drawn as an L, with a notch in one edge and screw holes near the
  corners, as the maintainer asked. Check it against a teardown before
  relying on it. The kit builder's board drawing (tools/gui/board.c) used
  only this outline. The parts inside came from the tree. board.c was
  removed with the old window on 2026-12-13, so nothing uses it now.
- **[DOSVGA]** The PC's VGA BIOS, mouse driver and keyboard BIOS calls, and
  DJGPP's library for them. All of it is from memory *(unverified)*: no
  source or version was read. Check it against Ralf Brown's Interrupt
  List and DJGPP 2.05's libc reference before relying on it. The kit
  builder's DOS back end (tools/gui/dosfe.c, xmb's; tools/gui/vga.c before
  2026-12-13) uses these facts:
  - int 10h AH=0Fh gives the current mode in AL. AX=0013h sets mode 13h:
    320x200 in 256 colours, one byte a dot, linear at A0000h.
  - int 10h AX=1130h BH=03h gives ES:BP, the ROM's 8x8 font for the
    characters 0 to 127, 8 bytes each. BH=06h gives the 8x16 font.
  - The DAC's ports: write the first index to 3C8h, then red, green and
    blue to 3C9h, 6 bits each.
  - int 33h: AX=0 resets the driver and gives AX=FFFFh when there is one.
    AX=1 shows the cursor, AX=2 hides it. AX=3 gives the buttons in BX
    (bit 0 the left, bit 1 the right) and the place in CX and DX; in mode
    13h CX counts 0 to 639.
  - int 16h: AH=11h sets ZF when no key waits. AH=10h reads one: AH the
    scan code, AL the character, 0 or E0h for the cursor keys. Scan codes:
    48h up, 50h down, 4Bh left, 4Dh right, 47h Home, 4Fh End, 49h Page Up,
    51h Page Down, 0Fh Shift+Tab (AL 0). Characters: 0Dh Enter, 1Bh Esc,
    08h Backspace, 09h Tab.
  - DJGPP: `__dpmi_int()` with `__dpmi_regs` (`<dpmi.h>`), `dosmemget()`
    and `dosmemput()` (`<sys/movedata.h>`), `outportb()` (`<pc.h>`),
    `uclock()` and `UCLOCKS_PER_SEC` (`<time.h>`), `__dpmi_yield()`, and
    `spawnvp(P_WAIT, ...)` (`<process.h>`), which runs a program to its
    end and gives its exit code. DOS has no `fork()`.

### The Q35 PC (src/sys/q35, the i386 system level, src/dev/irq/i8259 and the other PC devices)

- **[SDM3]** Intel Corporation. *Intel 64 and IA-32 Architectures Software
  Developer's Manual, Volume 3: System Programming Guide*, order number
  325384-093US *unverified* (read from memory of that edition; no PDF is
  pinned yet, so no SHA-256). src/isa/i386/sys.lisp, paging.lisp and
  sysforms.lisp: real-address and protected mode (9.1, Table 9-1's reset
  state), segment descriptors and their loads (3.4-3.5, 5.5-5.8), interrupt
  and exception delivery through the IVT and IDT with the stack switch and
  double fault (6.x and 7.x), 32-bit and PAE paging with PSE, A/D bits and
  #PF (4.3-4.4, 4.7), the control and debug registers (2.5, 20.2), the MSRs
  (Vol. 4, *unverified* numbers IA32_TIME_STAMP_COUNTER 10h, IA32_APIC_BASE
  1Bh, IA32_SYSENTER_CS/ESP/EIP 174h-176h, IA32_PAT 277h), and SMM (34.3-34.5,
  Table 34-1's IA-32 state save map, Table 34-4's entry state). IA-32e mode
  (src/isa/i386/long.lisp, x86/sysforms.lisp, the 4-level part of
  paging.lisp): IA32_EFER's SCE, LME, LMA, NXE (2.2.1), its activation
  (10.8.5), 4-level paging and XD (5.5, 5.6.2), canonical addresses (Vol. 1,
  3.3.7.1), the 64-bit IDT gates, IST and stack frame (7.14), the 16-byte LDT
  and TSS descriptors (8.2.3), the MSRs (*unverified* numbers IA32_EFER
  C0000080h, IA32_STAR-IA32_FMASK C0000081h-C0000084h, IA32_FS_BASE,
  IA32_GS_BASE, IA32_KERNEL_GS_BASE C0000100h-C0000102h); SYSCALL, SYSRET,
  SWAPGS, IRET are [SDM]'s pages. Call gates and their stack switch with
  the parameters copied (6.8.4-6.8.6), the 16-bit TSS (9.6, Figure 9-11),
  virtual-8086 mode without VME (Vol. 3B, 22.1-22.3: its entry by IRET and
  by a task switch, IOPL-sensitive instructions, the exit through a DPL 0
  handler with Figure 22-5's frame) and the I/O permission bit map (Vol. 1,
  19.5.2); tests/sys/q35/pm86.asm's steps are checked against QEMU 11.1.2
  -machine q35. All section numbers *unverified*.
- **[QEMU-SMM]** QEMU 11.1.2 (the FreeBSD package, `qemu-system-x86_64
  -machine q35`), its 32-bit SMM state save map as SeaBIOS rel-1.17.0 relies
  on it: the segment registers' hidden parts at 7F84h/7F90h/7F9Ch (ES, CS,
  SS) and 7F2Ch/7F38h/7F44h (DS, FS, GS) as attributes, limit, base; LDTR at
  7F78h-7F80h, GDTR at 7F70h-7F74h, TR at 7F5Ch-7F64h, IDTR at 7F54h-7F58h,
  CR4 at 7F14h. *unverified*: taken from what SeaBIOS's call32_smm needs and
  the P6 layout as remembered, checked only by SeaBIOS running; no QEMU code
  is copied.
- **[SEABIOS]** SeaBIOS rel-1.17.0 (`bios-256k.bin` of QEMU 11.1.2's FreeBSD
  package, `/usr/local/share/qemu`), LGPL-3.0, run as the firmware: its
  debugcon output (port 402h) is the reference for POST. Facts it needs and
  src/sys/q35 gives: APM ports B2h/B3h raise an SMI when SMI_EN's APMC_EN and
  GBL_SMI_EN are set; LPC 00:1F.0 is multi-function (header type 80h); the
  SMBus BAR4 is 32 bytes of I/O or more; SMM_REV 00020000h is the IA-32 map
  *unverified*.
- **[QEMU-Q35]** QEMU 11.1.2, `docs/specs/fw_cfg.rst` and the q35 machine
  run as the reference (`info mtree -f`, `info pci`, `info qtree`): the memory
  map, ECAM at B0000000h, PAM and SMRAMC at MCH 90h-9Dh, the LPC's PMBASE
  (40h), ACPI_CNTL (44h), PIRQ routing (60h-6Bh), RCBA (F0h), the PM block at
  600h. *unverified* where `info` does not show a value.
- **[QEMU-CPU]** QEMU 11.1.2 (the FreeBSD package), `qemu-system-x86_64 -machine
  q35 -m 128` under TCG with its default CPU model, qemu64: CPUID read by a
  boot sector at leaves 0, 1, 7, Dh, 80000000h-80000008h and 8000000Ah,
  written to the debug console (2026-12-08). Leaf 0: EAX Dh,
  "AuthenticAMD"; leaf 1: EAX 00060FB1h, EBX 800h, ECX 80002001h, EDX
  078BFBFDh; 80000000h: EAX 8000000Ah; 80000001h: EAX 00060FB1h, ECX 5, EDX
  2193FBFDh; 80000002h-80000004h "QEMU Virtual CPU version 2.5+"; 80000005h
  01FF01FFh 01FF01FFh 40020140h 40020140h; 80000006h 0 42004200h 02008140h
  00808140h; 80000008h EAX 3028h; leaves 7, Dh, 80000007h 0. The qemu64 model
  of src/isa/i386/model/qemu64.lisp and sys.lisp's I386-CPUID (less the
  features named there).
- **[QEMU-PFLASH]** QEMU 11.1.91 sources (the tree of the Nephrite fork, read, not
  copied): `hw/block/pflash_cfi01.c`, the Intel command set as QEMU models it
  (read array FFh/00h, read status 70h, clear status 50h, program 10h/40h,
  block erase 20h/28h with D0h confirm, lock 60h, ID 90h, CFI query 98h; the
  status bits 7, 5, 4; the erase done at the command), and
  `hw/i386/pc_sysfw.c`, the PC's flash: 4 KiB sectors, 8 bits wide, pflash0
  (OVMF's code) ending at 4 GiB with pflash1 (the variable store) below it,
  the last 128 KiB of pflash0 below 1 MiB. src/dev/storage/pflash, src/sys/q35/mem.lisp.
  *unverified* against 11.1.2's sources.
- **[QEMU-FWCFG]** QEMU 11.1.2 `docs/specs/fw_cfg.rst`: the selector and data
  ports 510h/511h, the DMA address at 514h (big endian), the signature
  "QEMU", the ID bits, the file directory (big-endian count, 64-byte
  entries), the DMA control bits. src/dev/misc/fwcfg.
- **[ICH9]** Intel Corporation. *Intel I/O Controller Hub 9 (ICH9) Family
  Datasheet*, 316972-004 *unverified*: the LPC's configuration registers,
  the ACPI PM block (PM1_STS/EN/CNT, PM_TMR, GPE0, SMI_EN 30h, SMI_STS 34h),
  the 8259 ELCR at 4D0h/4D1h, port 61h, the RTC's upper bank, port 92h, CF9h.
  src/dev/timer/acpipm, src/sys/q35/chipset.lisp and legacy.lisp.
- **[Q35]** Intel Corporation. *Intel 3 Series Express Chipset Family
  Datasheet*, 316966-002 *unverified*: the MCH's PCIEXBAR (60h), PAM0-PAM6
  (90h-96h), SMRAMC (9Dh: G_SMRAME, D_OPEN, D_LCK). src/sys/q35/chipset.lisp,
  mem.lisp.
- **[8259A]** Intel Corporation. *8259A Programmable Interrupt Controller*,
  231468-003 *unverified*: ICW1-ICW4, OCW1-OCW3, priorities, special mask,
  poll, auto EOI. src/dev/irq/i8259.
- **[8254]** Intel Corporation. *8254 Programmable Interval Timer*,
  231164-005 *unverified*: the modes 0-5, the control word, latches,
  read-back, GATE. src/dev/timer/i8254.
- **[MC146818]** Motorola. *MC146818A Real-Time Clock Plus RAM* *unverified*
  revision: registers A-D, the divider, SET, DM, 24/12, the periodic and
  update-ended interrupts. src/dev/timer/rtc.
- **[PC16550D]** National Semiconductor (Texas Instruments). *PC16550D
  Universal Asynchronous Receiver/Transmitter with FIFOs*, SNLS378C
  *unverified*: the registers, the divisor latch, IIR's priorities, loopback.
  src/dev/io/uart.
- **[IOAPIC]** Intel Corporation. *82093AA I/O Advanced Programmable Interrupt
  Controller (IOAPIC)*, 290566-001 *unverified*: IOREGSEL/IOWIN, the
  redirection table, remote IRR. src/dev/irq/ioapic.
- **[HPET]** Intel Corporation. *IA-PC HPET (High Precision Event Timers)
  Specification*, revision 1.0a *unverified*: the capabilities, the
  configuration (legacy replacement), the timers' comparators. src/dev/timer/hpet.
- **[CIVIL]** Howard Hinnant, *chrono-Compatible Low-Level Date Algorithms*
  (https://howardhinnant.github.io/date_algorithms.html), days_from_civil and
  civil_from_days *unverified* page revision: the RTC's calendar (src/dev/timer/rtc).

### The Dell Dimension XPS H266 (src/sys/xpsh266, the pentium2 model)

- **[P2SPEC]** Intel Corporation. *Pentium II Processor Specification
  Update*, order number 243337-049. PDF SHA-256
  `fcbf4cc6ea2ac8bf9f19637fe8567e98e39cc60611145e2316ae9b165efe7a22` (the
  user's copy). "Identification Information": the 266/66 parts SL2HC and
  SL2QB are the C1 stepping, signature 0634h (SL265, C0, is 0633h).
  src/isa/x86/ia32/model/pentium2.lisp's signature.
- **[440FX]** Intel Corporation. *82440FX PCIset Datasheet: 82441FX PCI
  and Memory Controller (PMC) and 82442FX Data Bus Accelerator (DBX)*,
  order number 290549-001, May 1996. PDF SHA-256
  `971a78051507725db9156bdd06772bdd955137eb113c04ca61d52ba45f9c6378` (the
  user's copy). The PMC's configuration registers (3.2, Table 1), PAM
  (Table 3), SMRAM (Table 4), the DRAM address translation (Table 6), the
  sizing algorithm (4.3.4, Table 8), TRC (3.2.26). src/sys/xpsh266/mem.lisp
  and pmc.lisp.
- **[PIIX3]** Intel Corporation. *82371FB (PIIX) and 82371SB (PIIX3) PCI
  ISA IDE Xcelerator*, order number 290550-002, April 1997. PDF SHA-256
  `263d63d0759294e71973981ac8eaff39e8f51866e0c363fbf2fc4fec54f0c3f9` (the
  user's copy). The functions' configuration registers (Tables 2-4, 2.2-2.4),
  XBCS and the BIOS decode (2.2.9, 3.1.3), PIRQRC, the I/O map (Table 5),
  Reset Control at CF9h (2.5.4.3), the IDE decode (3.5.1). src/sys/xpsh266
  piix3.lisp, legacy.lisp, ide.lisp.
- **[PIIX3UPD]** Intel Corporation. *PIIX/PIIX3 Specification Update*, order
  number 297658-004, March 1998. PDF SHA-256
  `afa7c2701256ecef504c4bbf96fd8495b805ccf1a682f7a5de801ac741cf968a` (the
  user's copy). Documentation change 1: the revision IDs of the PIIX3's
  functions (B-0: 01h, 00h, 01h). src/sys/xpsh266/piix3.lisp.
- **[PC87307]** National Semiconductor. *PC87307/PC97307 Plug and Play
  Compatible and PC97 Compliant SuperI/O*, preliminary, March 1998
  (datasheetarchive.com, DSAH00374729.pdf). PDF SHA-256
  `f5fb1dad0760e3e7aaba59aa4e670209b75263ca08223ad350afb66e4e211492`. The
  straps (Table 2-2), the configuration registers and their resets (Tables
  2-11 to 2-20), the SID (2.4.1), the RTC's banks (4.0, Tables 4-3, 4-6 to
  4-10). src/sys/xpsh266/sio.lisp.
- **[XPSHJMP]** Dell Computer Corporation. *Dimension XPS Hxxx* jumper
  sheet, board 34399 (PDF of 2020-05-09, SHA-256
  `c32dbd42669e5893bfba2825402e9cea77c04e275873cce25420a5d122ecde89`, the
  user's copy). The board's I/O, the DRAM configuration table, the CPU
  speed jumpers. src/sys/xpsh266 params.lisp and mem.lisp.

### ACPI tables and AML (src/lib/acpi, tools/acpi)

- **[ACPI66]** Advanced Configuration and Power Interface (ACPI)
  Specification, Release 6.6, UEFI Forum, Inc., May 13, 2025
  (`ACPI_Spec_6.6.pdf`, SHA-256
  `8c7542dd4de974ae47bba71bb0336637fe1e3838daad7692370ab4cf218efd35`;
  read through pdftotext, kept out of git). The primary source of
  src/lib/acpi. Chapter 5.2: the Generic Address Structure 5.2.3.2
  (Tables 5.1, 5.2), the RSDP 5.2.5 (Table 5.3), the header 5.2.6 (Table
  5.4), RSDT 5.2.7, XSDT 5.2.8, FADT 5.2.9 (Table 5.9), FACS 5.2.10
  (Table 5.13), DSDT and SSDT 5.2.11, MADT 5.2.12 (Tables 5.19, 5.21)
  with its structures 5.2.12.2-5.2.12.30 (the Multiprocessor Wakeup's
  24 bytes, Table 5.45; the GICC's 82, Table 5.36; LoongArch's CORE,
  LIO, HT, EIO, MSI, BIO and LPC PICs, Tables 5.47-5.54; RISC-V's RINTC,
  IMSIC, APLIC and PLIC, Tables 5.55-5.61), SRAT 5.2.16 (Table 5.65)
  with 5.2.16.1-5.2.16.8 (Generic Port, Table 5.77; RINTC Affinity,
  Table 5.79), SLIT 5.2.17 (Table 5.81), BGRT 5.2.23 (Table 5.120);
  5.3 (the namespace); 6.4 (resource descriptors: 6.4.2.1-6.4.2.7,
  6.4.3.1-6.4.3.8.2.2); 19 (ASL: 19.1 the ASL 2.0 operators, 19.2 the
  grammar, 19.6 the operators and macros) and 20 (the AML grammar:
  NameString 20.2.2, PkgLength 20.2.4, the byte values 20.3). The
  layouts were also checked against [ACPICA]'s templates and
  disassembly. Where ACPICA 20250807 differs: its template's
  Multiprocessor Wakeup is 16 bytes (no reset vector) and its LPC PIC 14
  bytes (a 1-byte cascade vector; 6.6 gives 2 bytes, 15): both are
  printed and made as raw entries.
- **[ACPI63]** Advanced Configuration and Power Interface (ACPI)
  Specification, Version 6.3, UEFI Forum, January 2019
  (`ACPI_6_3_final_Jan30.pdf`, SHA-256
  `a2adf24e11598cbff46f260742874c6c02695d156fbb96ae546721f3b80c6fb3`).
  For what older tables have: the GICC of 80 bytes (5.2.12.14, before
  the TRBE interrupt), no Multiprocessor Wakeup structure.
- **[HPET10A]** IA-PC HPET (High Precision Event Timers) Specification,
  Revision 1.0a, Intel, October 2004: the HPET table (its 56 bytes) *(the
  section, 3.2.4, unverified)*.
- **[PCIFW30]** PCI Firmware Specification, Revision 3.0, PCI-SIG, June
  2005: the MCFG table and its allocation structures (4.1.2)
  *(unverified)*.
- **[WAET10]** Windows ACPI Emulated Devices Table, Version 1.0,
  Microsoft, 2009 *(version and date unverified)*: the WAET, one 32-bit
  flags field.
- **[SPCR]** Microsoft Serial Port Console Redirection Table
  (https://learn.microsoft.com/windows-hardware/drivers/serports/serial-port-console-redirection-table),
  the layout of table revision 2 (80 bytes) *(the document's version
  unverified)*; the layout checked against [ACPICA]'s template.
- **[DBG2]** Microsoft Debug Port Table 2
  (https://learn.microsoft.com/windows-hardware/drivers/bringup/acpi-debug-port-table)
  *(the document's version unverified)*: the table and its Debug Device
  Information structure; checked against [ACPICA]'s template.
- **[QEMU-LOADER]** QEMU 11.1.2's interface between QEMU and the firmware
  for ACPI tables: the fw_cfg files `etc/acpi/tables`, `etc/acpi/rsdp`
  and `etc/table-loader`, and the 128-byte commands of the
  "linker/loader" script (ALLOCATE 1, ADD_POINTER 2, ADD_CHECKSUM 3,
  WRITE_POINTER 4, their fields; zones HIGH 1 and FSEG 2). Read in the
  comment of `hw/acpi/bios-linker-loader.c` (SHA-256
  `a9bbfc75dbdb533229d08023c37c137fd2478bb85e88981def33aff3fc948469`) and
  `FW_CFG_MAX_FILE_PATH` 56 in `include/standard-headers/linux/qemu_fw_cfg.h`
  (`dfa388bc97a9d04b3debfbd491674092a09c67eb35d21a93f4bae36e2fbf7e66`),
  at [QEMU-PC]'s commit `c883f556042f9b8d6714829836161a371e6398ea`
  (version 11.1.91); that 11.1.2 has the same interface is
  *unverified*. Facts only, no code copied. The tables of
  `qemu-system-x86_64 -machine q35` (FreeBSD package qemu 11.1.2_1, run
  with `-display none`) were read from a RAM image as a cross-check; they
  are not in git.
- **[ACPICA]** ACPICA's `iasl` 20250807 (ASL+ Optimizing
  Compiler/Disassembler) and `acpidump`, as FreeBSD's base system has
  them (`/usr/sbin`). Run as references only (tests/lib/acpi), no code
  read or copied. **[ACPICA-DUMP]** acpidump's text format (a line
  `SIG @ 0xADDRESS`, then lines `OFFSET: HH HH ...  text`), as ACPICA's
  acpidump writes it: read by src/lib/acpi/input.lisp permissively
  *(the format as recalled; unverified against a dump of ACPICA's own
  acpidump: FreeBSD's acpidump writes another format)*.

### Microsoft Xbox (src/sys/xbox, src/lib/xdvdfs.lisp)

- **[XBOXDEVWIKI]** XboxDevWiki, https://xboxdevwiki.net, read 2026-12-06 (a wiki: no revision is pinned;
  the pages' last changes: "XDVDFS" 2022-03-06, "Xbe" 2026-03-25, "Memory" 2025-08-12, "Kernel"
  2018-10-21, "Boot Process" 2024-12-06). "XDVDFS": the 2048-byte sectors, the volume descriptor at
  sector 32 with its two magics, the root's sector and size (src/lib/xdvdfs.lisp). "Xbe": the image
  header's fields, the XOR keys of the entry point and of the kernel thunk table's address (retail,
  debug), the library version table, the TLS table (src/sys/xbox/xbe.lisp). "Memory": the retail
  memory map: 64 MiB of RAM, the NV2A's registers at FD000000h, the APU's at FE800000h, the flash at
  FF000000h (src/sys/xbox/params.lisp); its I/O port map: the ACPI block ("LPC PM") at 8000h-80FFh,
  the SMBus at C000h, the PCI configuration ports CF8h-CFFh (src/sys/xbox/ports.lisp). "Boot Process": the kernel's page directory maps RAM at
  80000000h as well as at 0 (the contiguous memory's addresses).
- **[XDVDFS]** xdvdfs, https://github.com/antangelo/xdvdfs, MIT, commit
  `6b05af7fba79d567ef8c9698c8702b8d782248b8`: xdvdfs-core/src/layout (dirent_node.rs, disk_data.rs,
  attributes.rs, name.rs) and read/dirent_table.rs: a directory entry's layout (the left and right
  subtree offsets in 4-byte units, sector, size, attributes, name length, name), the padding of FFH or
  0, the names compared in upper case (a shorter before a longer), the search down the tree and the
  preorder walk (src/lib/xdvdfs.lisp, written again in Lisp).
- **[NXDK]** nxdk, https://github.com/XboxDev/nxdk, commit `848bc0e9b4cfbc07905b95acd63d7a08f82f89dc`:
  lib/xboxkrnl/xboxkrnl.exe.def (CC0-1.0): the kernel's exports by ordinal, their names, calling
  conventions and argument bytes, and which are data (the generated src/sys/xbox/kernel/gen/exports.lisp,
  tools/isagen/xkgen.lisp); lib/xboxkrnl/xboxkrnl.h (CC0-1.0): the kernel's structures (KTHREAD, ETHREAD,
  DISPATCHER_HEADER, the object types, OBJECT_ATTRIBUTES, IO_STATUS_BLOCK, KDPC, KTIMER, RTL_CRITICAL_SECTION,
  TIME_FIELDS, ANSI_STRING, MM_STATISTICS, XBOX_HARDWARE_INFO, XBOX_KRNL_VERSION), the kernel calls'
  prototypes (src/sys/xbox/kernel), the settings' indices (XC_*) and the AV packs, and the NTSTATUS values
  of ntstatus.h; lib/hal/video.h and video.c (MIT): the video encoder's option VIDEO_ENC_GET_SETTINGS (6)
  and its result's fields (the AV pack in bits 0-7, the standard in bits 8-15, VIDEO_REGION_PAL 300h)
  (src/sys/xbox/kernel/misc.lisp); xboxkrnl.h's KINTERRUPT (its fields' order and sizes) and
  lib/pbkit/pbkit.c (MIT): the GPU's interrupt level GPU_IRQ 3, its routine's prototype (stdcall, the
  KINTERRUPT and the context, a BOOLEAN) (src/sys/xbox/bus.lisp, src/sys/xbox/kernel/obj.lisp).
- **[XEMU-XBOX]** xemu, https://github.com/xemu-project/xemu, commit
  `04ff7fb4a750496e311498550bfb8ce5f54b7534`, hw/xbox/nv2a/nv2a.c (LGPL-2.0-or-later; used as facts
  only, no code taken): the NV2A's MMIO blocks and their offsets in its 16 MiB (PMC, PBUS, PFIFO, PRMA,
  PVIDEO, PTIMER, PCOUNTER, PVPE, PTV, PRMVIO, PFB, PSTRAPS, PGRAPH, PCRTC, PRMCIO, PRAMDAC, PRMDIO,
  PRAMIN, USER), which src/sys/xbox/bus.lisp names when it counts the accesses.
- **[HINNANT-DATE]** Howard Hinnant, "chrono-Compatible Low-Level Date Algorithms",
  http://howardhinnant.github.io/date_algorithms.html, read 2026-12-06 (the page puts the algorithms in
  the public domain): days_from_civil and civil_from_days, the 400-year era from 0000-03-01
  (src/sys/xbox/kernel/misc.lisp's RtlTimeFieldsToTime and RtlTimeToTimeFields, written again in Lisp).
- **[RFC2822]** P. Resnick (ed.), "Internet Message Format", RFC 2822, April 2001: the date-time
  (3.3: day-name, day, month name, year, time, zone as +hhmm / -hhmm) and the obsolete forms (4.3: a
  2-digit year, zone names, military letters) (src/os/orbis/hle/rtc2.lisp, tests/sys/ps5/rtc2.lisp).
- **[RFC3339]** G. Klyne, C. Newman, "Date and Time on the Internet: Timestamps", RFC 3339, July 2002:
  the date-time grammar (5.6), its examples (5.8), the leap second as second 60 (5.7)
  (src/os/orbis/hle/rtc.lisp, rtc2.lisp, tests/sys/ps5/rtc.lisp).
- **[RFC3986]** T. Berners-Lee, R. Fielding, L. Masinter, "Uniform Resource Identifier (URI): Generic
  Syntax", RFC 3986, January 2005: the components (3), unreserved characters (2.3), remove_dot_segments
  (5.2.4) and its examples (5.4) (src/os/orbis/hle/http.lisp, http1.lisp's merge and sweep,
  tests/sys/ps5/uri.lisp).
- **[RFC4291]** R. Hinden, S. Deering, "IP Version 6 Addressing Architecture", RFC 4291, February 2006:
  the text forms of an address (2.2) (src/os/orbis/hle/net.lisp's inet_pton).
- **[RFC6265]** A. Barth, "HTTP State Management Mechanism", RFC 6265, April 2011: the Set-Cookie
  attributes (5.2), the cookie date algorithm (5.1.1), domain matching (5.1.3), the Cookie header's order
  (5.4) (src/os/orbis/hle/http1.lisp, tests/sys/ps5/http.lisp).
- **[VIGNA-XORSHIFT]** S. Vigna, "An experimental exploration of Marsaglia's xorshift generators,
  scrambled", ACM Transactions on Mathematical Software 42(4), article 30, 2016,
  doi:10.1145/2845077: xorshift64* (shifts 12, 25, 27; multiplier #x2545F4914F6CDD1D)
  (src/os/orbis/hle/rtc.lisp's libSceRandom; the STOKE chains' PRNG, src/isel/stokecore.lisp).
- **[RFC2104]** H. Krawczyk, M. Bellare, R. Canetti, "HMAC: Keyed-Hashing for Message Authentication",
  RFC 2104, February 1997: the inner and outer pads 36h and 5Ch over a 64-byte block (XcHMAC,
  src/sys/xbox/kernel/misc.lisp; lib's hmac-sha1).
- **[CAUSTIK-XBE]** Caustik, ".XBE File Format 1.1", http://www.caustik.com/cxbx/download/xbe.htm, read
  2026-12-06: the section header (flags, virtual address and size, raw address and size, name, the
  reference counts, the digest) and the library version's flags (src/sys/xbox/xbe.lisp).
- **[XBOXDEVWIKI-EEPROM]** XboxDevWiki, "EEPROM", https://xboxdevwiki.net/EEPROM, revision 6877
  (2020-08-20): the 256-byte EEPROM's layout, the video standard at 58h with its values (NTSC-M
  00400100h, NTSC-J 00400200h, PAL-I 00800300h, PAL-M 00400400h) (src/sys/xbox/kernel/misc.lisp).
- **[XBOXDEVWIKI-HDD]** XboxDevWiki, "Hard Drive", https://xboxdevwiki.net/Hard_Drive, revision 7037
  (2022-03-22), read 2026-12-07: the retail disk's fixed layout, the config area at byte 0, 80000h bytes,
  the device object \Device\Harddisk0\Partition0, before the cache partitions 3, 4 and 5 and the
  partitions 2 and 1 (src/sys/xbox/kernel/io.lisp: Partition0 as the config area).

### Xbox 360 (src/sys/x360, src/isa/ppc/model/xenon.lisp)

- **[FREE60]** Free60 Project Wiki, *Xenon*, *Memory Map*, and *XEX* documentation
  (https://free60.org/System-Software/Formats/XEX/, https://free60.org/Hardware/Xenon/):
  tri-core 64-bit big-endian IBM Xenon CPU at 3.2 GHz (2 SMT hardware threads per core, 6 threads
  total, 49.875 MHz timebase, 128-byte cache line), 512 MiB unified GDDR3 physical memory map
  (`00000000h`–`1FFFFFFFh`, uncached/cached aliases at `A0000000h`/`C0000000h`, title space at
  `82000000h`), and XEX2 header/optional-header layout (`"XEX2"`, `XEX_HEADER_FILE_FORMAT_INFO`
  `000003FFh`, `XEX_HEADER_ENTRY_POINT` `00010100h`, `XEX_HEADER_IMAGE_BASE_ADDRESS` `00010201h`,
  `XEX_HEADER_IMPORT_LIBRARIES` `000103FFh`, `XEX_HEADER_DEFAULT_STACK_SIZE` `00020200h`)
  (`src/isa/ppc/model/xenon.lisp`, `src/sys/x360/mem.lisp`, `src/sys/x360/loader.lisp`).
- **[XENIA]** Ben Vanik et al., *Xenia* (BSD-3-Clause, https://github.com/xenia-project/xenia,
  read for public ordinal/ABI facts only): `xboxkrnl.exe` and `xam.xex` ordinal numbers
  (`DbgPrint` 3, `ExCreateThread` 12, `ExTerminateThread` 13, `KeQueryPerformanceFrequency` 114,
  `KeQuerySystemTime` 115, `KeTls*` 154–157, `MmAllocatePhysicalMemory*` 177–178,
  `MmFreePhysicalMemory` 185, `MmGetPhysicalAddress` 190, `MmQueryAllocationSize` 196,
  `MmQueryStatistics` 197, `NtAllocateVirtualMemory` 204, `NtFreeVirtualMemory` 220,
  `RtlInitAnsiString` 299, `RtlInitUnicodeString` 300, `XboxKrnlVersion` 342,
  `XboxHardwareInfo` 344, `XexGetProcedureAddress` 407, `VdQueryVideoMode` 452,
  `VdSetDisplayMode` 456, `VdSwap` 461; `XamInputGetState` 401, `XamLoaderTerminateTitle` 651)
  and XEX2 import library descriptor encoding (`src/sys/x360/krnl.lisp`, `src/sys/x360/loader.lisp`).

### Microsoft Xbox Series X|S (src/os/xbox, src/sys/xsx, tools/xgdkgen)

- **[MSAPISET]** Microsoft. *Windows API sets* and *API set loader operation*, Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/apiindex/windows-apisets, read 2026-12-10; a web
  page: no revision is pinned). An import of an API-set contract (api-ms-win-*, ext-ms-win-*) resolves
  to its host DLL; the loader compares the name without its last version number
  (src/os/win32/nt/dlls.lisp). *(unverified: from memory, not read again for this entry.)*
- **[MSDOCS-PROC]** Microsoft. *Processes and Threads* reference (ExitProcess, GetCommandLineW,
  GetCurrentProcess, GetCurrentThread, GetCurrentProcessId, GetCurrentThreadId), Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/, read 2026-12-10; a web
  page: no revision is pinned). The pseudo handles (HANDLE)-1 and (HANDLE)-2
  (src/os/win32/dll/kernel32.lisp). *(unverified: from memory, not read again for this entry.)*
- **[MSD3D12FL]** Microsoft. *Hardware feature levels (Direct3D 12)*, Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/direct3d12/hardware-feature-levels, page updated
  2025-04-15, read 2026-12-18). Per feature level 11_0 to 12_1: logic operations, typed UAV loads,
  ROVs, conservative rasterization, the binding and tiled tiers (higher tiers optional); 12_2 is not
  on the page (src/os/win32/d3d/d3ddev.lisp, d3-feature-options).
- **[MSD3D12OPT]** Microsoft. *D3D12_FEATURE_DATA_D3D12_OPTIONS*,
  *D3D12_FEATURE_DATA_GPU_VIRTUAL_ADDRESS_SUPPORT* and *D3D12_RESOURCE_HEAP_TIER*, Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/api/d3d12/, pages updated 2024-02-22, read
  2026-12-18). OutputMergerLogicOp TRUE for feature level 11.1 and 12; MinPrecisionSupport zero for
  full 32-bit precision only; no minimum for the GPU address bits; the heap tiers 1 and 2
  (src/os/win32/d3d/d3ddev.lisp, src/isa/dx12/model).
- **[MSD3D11ON12]** Microsoft. *D3D11On12CreateDevice function (d3d11on12.h)*, Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/api/d3d11on12/nf-d3d11on12-d3d11on12createdevice,
  page updated 2024-02-22, read 2026-12-18). The parameters' rules (the D3D12 device not null, the 3D
  queue type, one node bit, the out pointers optional), the feature level chosen (the first at most
  the D3D12 device's; the device's own for a null list; a failure when none is) and
  DXGI_ERROR_SDK_COMPONENT_MISSING for the debug flag (src/os/win32/d3d/d3d11.lisp).
- **[MSX64ABI]** Microsoft. *x64 calling convention* and *x64 ABI conventions*, Microsoft Learn
  (https://learn.microsoft.com/en-us/cpp/build/x64-calling-convention, read 2026-12-10; a web page:
  no revision is pinned). The arguments' four register slots RCX, RDX, R8, R9 or XMM0-XMM3 (one slot
  for each position, whichever its class), the 32-byte home (shadow) space the caller allocates
  above the return address, the 5th and later arguments above it, the result in RAX or XMM0, a struct
  of 1, 2, 4 or 8 bytes by value and a larger one by the address of a copy, a larger result through
  a hidden first argument (src/core/hook.lisp's :win64). *(unverified: from memory, not read again
  for this entry.)*
- **[PECOFF]** Microsoft. *PE Format* (the Microsoft Portable Executable and Common Object File
  Format specification), Microsoft Learn (https://learn.microsoft.com/en-us/windows/win32/debug/pe-format),
  revision 11 of the former PDF numbering, read as the web page *(unverified: from memory, the
  revision not checked)*. The MS-DOS stub's e_lfanew at 3Ch, the "PE\0\0" signature, the COFF file
  header, the PE32+ optional header (magic 20Bh) and its 16 data directories, the section table, the
  import directory and its lookup tables (bit 63 an ordinal), the delay-load directory, the base
  relocation blocks (IMAGE_REL_BASED_DIR64 10, HIGHLOW 3, ABSOLUTE 0), the TLS directory, the
  exception directory (.pdata: RUNTIME_FUNCTION records of 12 bytes) (src/sys/xsx/pe.lisp).
- **[BLACKWALL]** Blackwall (blackwall-core), a native x64 title runner for Gen9 (GDK) titles, commit
  `776d652` (2026-12-09), GPL-3.0-or-later; its base comes from Freminet/ScarlettX under a specific
  permission (its docs/PROVENANCE.md). Read for FACTS AND DOCUMENTED SIGNATURES only: no code is
  copied or translated. The console's DLLs and their exports (the shims' CMake targets and OUTPUT_NAME,
  the `.def` files of src/shims, the `BLACKWALL_*_API` declarations of include/blackwall/*/*_abi.h,
  the kernel32 and ucrtbase names of src/runtime/hle_api.cpp), read by tools/xgdkgen into
  src/os/xbox/gen/exports.lisp (imported one time from this commit, and again from [BLACKWALL2]: Blackwall is
  not pinned, so no build step or test reads its tree; a person runs the import again by hand); the API-set names and their host DLLs (src/loader/api_set.cpp); the
  HRESULT values and the XGameRuntime, XTaskQueue, XAsync and XMem structures, constants and
  results (xgameruntime_abi.h); the memory model (docs/XMEM_MAPPING.md: 4 KiB, 64 KiB, 2 MiB and
  4 MiB pages, 64 KiB physical frames, aliasing) (src/os/xbox/hle).
- **[BLACKWALL2]** Blackwall (blackwall-core), the same project as [BLACKWALL], commit `04b83c3` (2026-12-17),
  GPL-3.0-or-later (`LICENSE`), 224 commits after `776d652`. Read for FACTS AND DOCUMENTED SIGNATURES only: no
  code is copied or translated. The console DLLs and their exports, by the same files as [BLACKWALL], read by
  tools/xgdkgen into src/os/xbox/gen/exports.lisp (imported a second time, by hand): 678 exports in 25 DLLs. What
  changed since `776d652`: Bink2Scarlett.dll 6 more (the audio track calls), GameInput.dll 5 more (HID
  haptics and the mouse state), d3d12_xs.dll 6 more, kernel32.dll 13 more and kernelbase.dll and vcruntime140.dll
  (one each) among the Windows functions its runner overrides. The d3d12_xs.dll and the other shims' exports
  include a few of Blackwall's own (`Blackwall*`, `D3D12XboxPresentVulkanFrame`, `D3D12XboxGetBarrierStats`, ...):
  the table lists what a shim exports, not what the console exports, and no title imports those. `av_trace_probe`
  is a probe DLL of Blackwall's own tests (a dependency of `test_av_trace_ring`), no console DLL: left out.
  Blackwall's `docs/PROVENANCE.md` changed on 2026-12-16 (commits `1505b61`, `c00e6cb`, `67375c3`): at `776d652` it
  named the base (`0be0dcd`, from Freminet/ScarlettX under a permission the repository does not hold); at
  `04b83c3` it says the tree was written for Blackwall and names no third-party source. The history still holds
  `0be0dcd`. The facts of [BLACKWALL] were read at `776d652`; its text applies to them (src/os/xbox/hle).
  Ported code (not only facts): `src/lib/fxup.lisp` ports the CPU passes of `src/shims/ffx_upscaler_shim.cpp` (Lanczos2,
  SpatialUpscaleCpu, ApplyRcas, Fnv1aBytes) at this commit, under GPL-3.0-or-later, with the provenance in its header.
  The maintainer's decision on that basis is open question (a) of the PR.
- **[BLACKWALL-XG]** Blackwall (blackwall-core), the same project as [BLACKWALL2], commit `04b83c3` (2026-12-17),
  GPL-3.0-or-later (`LICENSE`). Read for FACTS only, no code copied or translated: `src/shims/xg_xs_shim.cpp` (the
  computers' vtable order and the copy calls), `src/gpu/xg_layout.cpp` (the swizzle block patterns per mode and element
  size, the record's field offsets, the layout of a plane and a mip, the buffer's alignment) and
  `include/blackwall/gpu/xg_xs_abi.h` (the XG_SWIZZLE_MODE numbers, the descriptor and record structs with their static
  asserts). The mip tail's packing (`TailMipOffset`, the tail's region sizes) and the R_X, Z_X and D patterns are
  Blackwall's own model and are NOT used *(unverified: no console source for them)*. Used by src/os/xbox/hle/xgtile.lisp
  and xgxs.lisp. The standard modes' patterns it carries agree with the bit tables of src/isa/rdna/tile.lisp (which
  cite [MESAADDR]), compared by hand for 1, 2, 4, 8 and 16 bytes an element on 2026-12-17; [MESAADDR] itself was not
  reread for this.
- **[GDEFLATE]** Microsoft and NVIDIA. *GDeflate*, the `GDeflate/` folder of microsoft/DirectStorage at commit
  `1a68f632f0c88cb69d393b02343d0f5bddc932a7` (2026-11-30, shallow clone, read 2026-12-18; no revision of the
  repository is otherwise pinned). Read verbatim: `GDeflate/GDeflate/README.md`, `TileStream.h` (the 8-byte tile
  header: `id`, `magic` = `id ^ 0xff`, `numTiles` u16, then a bit field `tileSizeIdx : 2` (its comment says it must be
  1; the constructor sets 1, the decoder does not read it), `lastTileSize : 18`, `reserved1 : 12`), `config.h`
  (`kGDeflateId` 4, `kDefaultTileSize` 64 KiB), `GDeflateDecompress.cpp` (the table: 32-bit entries after the
  header; entry 0 is the last tile's compressed length, entry k >= 1 the start of tile k; tile k's length is
  entry k+1 minus entry k) and `GDeflateCompress.cpp` (the writer of the same layout). Licence: the files in
  `GDeflate/GDeflate` carry `SPDX-License-Identifier: Apache-2.0` with copyright NVIDIA CORPORATION & AFFILIATES
  (2020-2022) and Microsoft Corporation; the repository root LICENSE is MIT (Microsoft Corporation). Blackwall's
  reading of the table (every entry an end offset, `tileSizeIdx` 0 for 64 KiB) disagrees with this source and is not
  followed ([BLACKWALL2]).
- **[LIBDEFLATE-GDEFLATE]** NVIDIA, with Eric Biggers. *libdeflate, the GDeflate decoder*, NVIDIA/libdeflate at commit
  `8ba9502fb30d2bf728592d121f0d402e40c8cb05` (the submodule `GDeflate/3rdparty/libdeflate` of [GDEFLATE]; shallow
  clone, read 2026-12-18). Read verbatim: `lib/gdeflate_decompress_template.h` (the lanes, `ENSURE_BITS`, `ADVANCE`,
  `POP_BITS`, `STORE_COPY`, `DO_COPY`, the stored block, `block_done`), `lib/gdeflate_decompress.c`, `lib/deflate_constants.h`
  (NUM_STREAMS 32, LOW_WATERMARK_BITS 32, BITS_PER_PACKET 32) and `lib/deflate_compress.c` (the writer's GDeflate
  bitstream, `deflate_write_uncompressed_block`: a 16-bit LEN with no NLEN and no alignment). Licence: Apache-2.0 in
  the template's header (copyright 2016 Eric Biggers; 2020-2022 NVIDIA CORPORATION & AFFILIATES). `gdeflate_decompress.c`
  always passes `decompress_impl` a non-null count, so the template's `out_next != out_end` check is not run: a tile
  may write fewer bytes than its room (this decoder requires the exact tile size).
  *(unverified: the bit order of the writer's packets was not run; the stored block's header is not byte aligned in
  the code, while the README says it is)*
- **[BLACKWALL-MEM]** Blackwall (blackwall-core), the same project as [BLACKWALL2], commit `04b83c3` (2026-12-17),
  GPL-3.0-or-later (`LICENSE`). Read for FACTS only, no code copied or translated: `src/runtime/hle_api.cpp` (the
  override table of kernel32's VirtualAlloc, VirtualProtect and VirtualFree; no VirtualQuery override; HleVirtualAlloc
  and HleVirtualFree's release with a size as a placeholder split; HleCxxThrowException's record: code E06D7363, flags
  81h, the words 19930520h, the thrown object, the ThrowInfo and the image base of the throw site; HleRtlPcToFileHeader),
  `src/runtime/console_alloc.cpp` and `include/blackwall/runtime/console_alloc.h` (the console type bits 10000000h,
  00400000h and 20000000h stripped before the host call), `src/loader/pe_mapper.cpp` (the exception directory is a
  whole number of 12-byte RUNTIME_FUNCTION records, registered with its image base), `src/loader/guest_modules.cpp`
  (EnsureModuleUnwindRegistered; GuestVirtualFree's shape), and `src/runtime/thread_dump.cpp` (RtlLookupFunctionEntry,
  RtlVirtualUnwind, a leaf frame with no entry through [RSP]). Blackwall delegates the unwind to the host: its decode of
  UNWIND_INFO is [MSX64UNW]'s, not Blackwall's. Used by src/os/xbox/hle/xmem.lisp (kernel32 virtual calls) and xseh.lisp.
- **[MSX64UNW]** Microsoft. *x64 exception handling*, Microsoft Learn
  (https://learn.microsoft.com/en-us/cpp/build/exception-handling-x64, read 2026-12-18; a web page: no revision is
  pinned). The RUNTIME_FUNCTION and UNWIND_INFO structures, the UNWIND_CODE operations and their slot counts, the flags
  UNW_FLAG_EHANDLER 1, UNW_FLAG_UHANDLER 2, UNW_FLAG_CHAININFO 4, the unwind procedure's cases (leaf, prolog, epilog,
  body), the language handler's prototype and DISPATCHER_CONTEXT (src/os/xbox/hle/xseh.lisp). The epilog simulation is
  not in our code: an epilog is refused (xseh.lisp).
- **[MSXCTX]** Microsoft. *CONTEXT (x86 64-bit)*, Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-context, read 2026-12-18; a web page). The field
  order and widths of the x64 CONTEXT (P1Home to P6Home, ContextFlags, MxCsr, the segments, EFlags, Dr0 to Dr7, the
  integer registers, Rip, the XMM and vector areas). The page gives no offsets: the offsets used in xseh.lisp
  (Rax at 78h, Rip at F8h, the size 4D0h) are the sums of those widths *(derived by hand)*.
- **[MSXREC]** Microsoft. *EXCEPTION_RECORD (winnt.h)*, Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-exception_record, read 2026-12-18; a web page).
  The fields (ExceptionCode, ExceptionFlags, ExceptionRecord, ExceptionAddress, NumberParameters, ExceptionInformation[15])
  and the EXCEPTION_RECORD64 form with the 8-byte ExceptionRecord and ExceptionAddress. The flag values are not on the
  page: EXCEPTION_NONCONTINUABLE 1 and EXCEPTION_UNWINDING 2 *(unverified: from memory)*.
- **[MSTIMEAPI]** Microsoft. *timeGetTime function (timeapi.h)*, Microsoft Learn
  (https://learn.microsoft.com/en-us/windows/win32/api/timeapi/nf-timeapi-timegettime, read 2026-12-10; a
  web page: no revision is pinned). Its requirements name Winmm.dll: the host DLL src/sys/xsx/pe.lisp
  gives the API set api-ms-win-mm-time-l1-1-0 *(an inference: the page does not name the set)*.
- **[WIN32MEM]** Microsoft. *VirtualAlloc function (memoryapi.h)*, *VirtualFree*, *VirtualQuery* and
  *MEMORY_BASIC_INFORMATION*, Microsoft Learn (https://learn.microsoft.com/en-us/windows/win32/api/memoryapi/,
  a web page: no revision is pinned). MEM_COMMIT 1000h, MEM_RESERVE 2000h, MEM_DECOMMIT 4000h,
  MEM_RELEASE 8000h, MEM_FREE 10000h, MEM_PRIVATE 20000h, PAGE_NOACCESS 1, PAGE_READWRITE 4; a
  reservation's address rounded down to the 64 KiB allocation granularity; the x64 structure's
  48 bytes (src/os/xbox/hle/xmem.lisp). *(unverified: from memory, not read again for this entry.)*

### Sega Mega Drive / Genesis (src/sys/md)

- **[GENSOFT]** Sega of America. *Genesis Software Manual* (1992). System
  clocks, 68000 memory map, ROM header, VDP registers and interrupts,
  I/O ports and controller protocol, YM2612 registers and timer periods.
  *(unverified: read from memory, not from a copy at hand.)*
- **[MDVDP]** Charles MacDonald. *Sega Genesis VDP documentation*,
  gen-vdp.txt (revision 1.5f, 2003). VDP mode 5 registers, control/data
  port command words, DMA (68000 transfer, fill, copy) and bandwidth,
  HV counter tables, H/V interrupt counter behaviour, patterns, name
  tables, scroll modes, window, sprite limits and masking, priority and
  shadow/highlight. *(unverified: read from memory.)*
- **[PLUTIEDEV]** Sik (Plutiedev). *Mega Drive Documentation*,
  https://plutiedev.com/. ROM header fields, memory map, VDP port
  decoding and DMA notes, 3-button controller TH protocol. *(Not pinned;
  read from memory.)*
- **[SPRITESMIND]** SpritesMind forums / Sega Genesis hardware notes,
  https://gendev.spritesmind.net/. VDP timing, HV counter, sprite
  masking and shadow/highlight clarifications. *(Not pinned; read from
  memory.)*
- **[NEMESIS-YM2612]** Nemesis. *YM2612 Hardware Notes* (SpritesMind
  forums, "YM2612 Hardware Notes" thread). Phase generator (`>> 1`,
  5-bit keycode, DT1 4x32 table, MUL, Channel 3 special mode), 12-bit
  envelope generator counter, rate-shift divider, 64x8 attenuation
  increment table, KSR, exponential attack curve, SSG-EG, LFO AM/PM,
  operator register slot order and feedback/modulation scaling.
  *(Not pinned; read from memory.)*
- **[Z80UM]** Zilog. *Z80 CPU User Manual*, UM0080. Registers, flags,
  unprefixed, CB, DD/FD, DD CB/FD CB and ED instructions, T-state
  counts, NMI and interrupt modes 0, 1 and 2 (`src/isa/z80`).
  *(unverified: read from memory.)*

### The SN76489 PSG and Sega's (src/dev/audio/sn76489)

- **[PSGNOTES]** Maxim. *SN76489 notes*, SMS Power!,
  https://www.smspower.org/Development/SN76489 (read 2026-12-22). The
  registers, the counters and "The Linear Feedback Shift Register": a write
  of the noise register leaves only its top bit set, one shift for two
  underflows of the counter, the bit shifted off the end is the output;
  white noise taps "bits 0 and 3 ($0009), fed back into bit 15" on the SMS (1
  and 2), the Genesis and the Game Gear, whose PSG is a part of the VDP, and
  "bits 0 and 1 ($0003), fed back into bit 14" on the SG-1000, OMV, SC-3000H,
  BBC Micro and ColecoVision; periodic noise repeats after 16 or 15 bits.
- **[MAME-PSG]** MAME (the commit of [MAME]), BSD-3-Clause,
  `src/devices/sound/sn76496.cpp`: the same facts as its devices' constants
  (SN76489 feedback 0x4000, taps 0x01 and 0x02; SEGAPSG 0x8000, 0x01 and
  0x08), and that the TMS9919 is the SN76489. Facts only.

### The flattened devicetree (src/lib/fdt, tools/fdt)

- **[DTSPEC]** devicetree.org. *Devicetree Specification*, Release v0.4,
  `devicetree-specification-v0.4.pdf` of
  https://github.com/devicetree-org/devicetree-specification/releases/tag/v0.4
  (SHA-256 c141dd78af0971fffed19433f84af5beab6aa058cfff2e33076805cef9f92e02),
  Apache-2.0. Chapter 2 (the model: node names and unit addresses 2.2.1,
  paths 2.2.3, properties 2.2.4, phandle 2.3.3, #address-cells and
  #size-cells 2.3.5, ranges 2.3.8, the interrupt tree 2.4), chapter 5 (the
  blob: versioning 5.1, the header 5.2, the memory reservation block 5.3,
  the structure block and its tokens 5.4, the strings block 5.5, alignment
  5.6) and chapter 6 (the source: /include/ 6.1, labels 6.2, nodes,
  properties, the operators in cells 6.3, the layout and /memreserve/ 6.4);
  src/lib/fdt.
- **[DTC171-FORMAT]** D. Gibson, S. Yoder, A. Staaf. *Device Tree Source
  Format (version 1)*, `Documentation/dts-format.txt` of dtc v1.7.1,
  https://git.kernel.org/pub/scm/utils/dtc/dtc.git (tag v1.7.1;
  SHA-256 of the file
  15afcd53128e74fe47447bf2822b226b974438b8fa78c8adca4a521e6f9a695b),
  GPL-2.0-or-later: /bits/ 8, 16, 32 and 64, references outside cells as
  paths, labels among a value's parts; facts only, no code
  (src/lib/fdt/dts.lisp).
- **[DTC171-MANUAL]** *Device Tree Compiler Manual*, `Documentation/manual.txt`
  of dtc v1.7.1 (the same repository and tag; SHA-256
  d5a0439f04618844282558c58f783fff32ebe63dc9f22c8315e4fb6cb41db980),
  GPL-2.0-or-later: dtc's options (-I, -O, -o, -V, -p, -S, -a, -R, -b, -H,
  -@, -L, -i, -q) and what each does to the blob, the header's fields by
  version; facts only (tools/fdt).
- **[DTC171]** *dtc*, *fdtdump*, *fdtget* and *fdtput* of dtc 1.7.1
  (FreeBSD package dtc-1.7.1_1, `/usr/local/bin`), GPL-2.0-or-later: run as
  references, never read or translated. What they did on inputs made for
  each case is the source of: dtc's blob layout (the reservations at 0x28,
  the strings block after the structure block, a name that ends a string
  already there sharing its offset, -p/-S/-a padding, -V 16 with
  size_dt_struct 0), the order of phandles given (the tree's order of the
  references, the least free value from 1), a deleted property or node
  defined again taking its first place, the guess of a value's type for
  -O dts and for fdtdump, the printers' layouts, fdtget's and fdtput's
  formats and the places libfdt gives a new property (first) and node
  (first child), dtc's overlay fragments, __fixups__ and __local_fixups__.
  The tests compare with them where they are installed (tests/lib/fdt).
- **[I3DL2]** Interactive Audio Special Interest Group (IASIG). *Interactive
  3D Audio Rendering Guidelines, Level 2.0* (I3DL2), 1999-09-20. The
  listener reverb's properties (Room, RoomHF, RoomRolloffFactor, DecayTime,
  DecayHFRatio, Reflections, ReflectionsDelay, Reverb, ReverbDelay,
  Diffusion, Density, HFReference) and their units, as the Xbox's
  DirectSound (DSI3DL2LISTENER) and OpenAL's EFX take them:
  src/core/audio/audio.lisp, AUD-I3DL2 (the defaults are its "generic" preset).
  *(unverified: read from memory; no network renders them yet.)*
- **[SDL3AUDIO]** Simple DirectMedia Layer 3.4.16, `include/SDL3/SDL_audio.h`
  as installed on the build host (SHA-256
  `244fa8da51ac74d9c01414de18e35ce4371c2e15250c8e450ffe4d67d62d16f3`),
  zlib. SDL_OpenAudioDeviceStream converts a stream's format and rate to the
  device's; SDL_PutAudioStreamData copies the data; SDL_PutAudioStreamDataNoCopy
  (since 3.4.0) keeps a pointer to it until its callback says the stream no
  longer needs it; SDL_CreateAudioStream converts with no device
  (tools/ctil/resolute/sdl3/sdl3.c, the audio state's ring and the OS mixer;
  docs/audio.md).
- **[SDL3PAD]** Simple DirectMedia Layer 3.4.16, as installed on the build
  host, zlib: `include/SDL3/SDL_gamepad.h` (SHA-256
  `55350e07e9569d70a25643e578edb53bce60867aebb2a3550b00250033f60a8b`: the
  gamepad's buttons by place, SOUTH EAST WEST NORTH, its axes -32768..32767
  and triggers 0..32767), `SDL_events.h` (SHA-256
  `f7533694c727782eb41728e406745f5c7cf1daab7edbadbeb0b27ea7bddb844c`: an event's timestamp, in nanoseconds of
  SDL_GetTicksNS),
  `SDL_joystick.h` (SHA-256
  `de936f3314f39bb02aaf3afc758aa3af7cf5cd2152c2265369d7dc5abca1f1bb`:
  SDL_AttachVirtualJoystick and SDL_SetJoystickVirtualButton, the latency
  test's pad), `SDL_keyboard.h` (SHA-256
  `b7664fb34abcf86f669edf4fd5fdef2d58fa025f49d91b4743888f192c519d8d`:
  SDL_GetKeyboardState's array, by scancode, valid for the program's whole
  life and updated by the event pump: read in place), `SDL_timer.h` (SHA-256
  `60a809df30e0c549a91b986f517ff94515ab80a529db95d97655a2c417f0f927`:
  SDL_GetTicksNS, the clock of the events' stamps). The sdl3 input back end
  (tools/ctil/resolute/sdl3/hidsdl.c), tests/lib/hidlat.c; docs/hid.md.
- **[FBSD-SOUND]** FreeBSD 15.1-RELEASE-p6 (userland; the kernel 15.1-RELEASE-p5,
  `uname -r`), the manual pages sound(4) and pcm(4), one file
  (`/usr/share/man/man4/sound.4.gz`, `.Dd` February 15, 2025, SHA-256
  `597422a1aa72ebfba376dbf207dbd3a691f994476b458e206c5e08d553f5d4f4`),
  BSD-2-Clause. The vchans mix every stream at `dev.pcm.N.play.vchanrate`
  and `vchanformat` (here 48000 Hz s16le on all four units), a stream at
  another rate or format going through the feeder's converters first;
  `dev.pcm.N.bitperfect` skips the feeders and takes the vchans' format and
  rate as the target (off on all four units); `hw.snd.latency` and
  `latency_profile` size the buffers of a program that asks for no
  fragments. tools/ctil/resolute/unix/oss.c, docs/audio.md ("Hosts"). Read
  only: the kit changes no setting.
- **[FBSD-SOUNDCARD-H]** The same FreeBSD, `/usr/include/sys/soundcard.h`
  (SHA-256 `28b43cc344fef9cc4d39de451dcb108aa9219b8326f46b39d8a027190645ed00`),
  BSD-2-Clause: SNDCTL_DSP_SETFRAGMENT (the count in the high 16 bits, the
  log2 of the size in the low 16), SETFMT, CHANNELS, SPEED, GETOSPACE
  (audio_buf_info), GETCAPS and PCM_CAP_MMAP, SETTRIGGER and
  PCM_ENABLE_OUTPUT, GETOPTR (count_info: bytes, blocks, ptr), GETODELAY,
  GETERROR (audio_errinfo's play_underruns). oss.c.
- **[FBSD-SNDSTAT]** The same FreeBSD, `/usr/include/sys/sndstat.h`
  (SHA-256 `e395e029b6d36917bea92ea842d04dac1948bf4b406875832e55ba96fba53e70`),
  BSD-2-Clause: SNDSTIOC_GET_DEVS gives a packed nvlist of each unit and each
  of its channels (pid, parent channel, feeder chain, the soft and hardware
  buffers' sizes and fill). tests/audio/oss.c reads it for the latency of
  the device's own buffer and the feeder chain.
- **[FBSD-SRC]** The same FreeBSD's sources, `/usr/src/sys`, BSD-2-Clause,
  read for behaviour only (SHA-256 of each file):
  `dev/sound/pcm/dsp.c` (`3afddbd840a363ea89a3804f888d020e16be73b6eb69494874d71bcc6eb20276`): dsp_mmap_single maps the
  channel's soft buffer (the vchan's own when vchans are on: CHN_F_MMAP_INVALID
  is never set, so a vchan maps); SETFRAGMENT ranges the size to 2^4..2^16;
  GETOPTR's bytes and blocks are the soft buffer's total, GETODELAY its
  ready bytes. `dev/sound/pcm/channel.c` (`4ba2101a3e6ba6496e884bd292d664d68e6a3247437b00f6827d0a8ed2fcab1f`) and
  `dev/sound/pcm/feeder_mixer.c` (`69e560b364ec8a1e96450e28e2839dbc1e0e71564749b240b83ee8b94b01328a`): a mapped channel's
  buffer is taken as full at each feed (sndbuf_acquire of all that is
  free), so the bytes and blocks run a ring ahead of what was played, the
  device never stops, and the driver counts no underrun.
  `dev/sound/pcm/buffer.c` (`39ade99d0741b619fdcdfca4af043de133cab5fd52611f17941a2edde86f2edc`). `dev/sound/pcm/feeder_chain.c`
  (`68b78cc33666a840cdf606e9fc132e881ab5d209b217d3a38fa06ac7e538b271`): a vchan's chain is feeder_root then feeder_volume,
  and feeder_volume.c (`937947a5e3f0b7049ce522426cd16073f0be36b0254c85eca3c08ea877a31a19`) passes the samples through
  unchanged at the flat volume (0 dB, what hw.snd.vpc_autoreset sets at
  each open). `fs/devfs/devfs_vnops.c` (`73f7d1c7aacc63c3a16290ac77a430512fcbf6acec567fb27209ec8307a46f09`): devfs_mmap_f
  refuses PROT_READ on a descriptor opened write-only (EACCES), so the
  buffer is mapped PROT_WRITE only.
- **[ALSA-PCM]** alsa-lib 1.2.16.1 (FreeBSD's alsa-lib-1.2.16.1 package),
  LGPL-2.1-or-later: the PCM interface's reference (alsa-project.org,
  "alsa-lib: PCM Interface", the Doxygen of that release) and its header
  `/usr/local/include/alsa/pcm.h` as installed (SHA-256
  `a4f891349c788514b908c070d8d6c4185e1c83b04bb789862bffdc76111d20d9`):
  snd_pcm_open, the hw parameters (access SND_PCM_ACCESS_MMAP_INTERLEAVED,
  format, channels, rate_near, period_size_near, buffer_size_near), the sw
  parameters (start_threshold: the device starts when that many frames are
  in its buffer; avail_min: a wait wakes with that many free), the direct
  access snd_pcm_mmap_begin (the areas and the offset to write, at most the
  frames asked) and snd_pcm_mmap_commit, snd_pcm_avail_update, snd_pcm_wait,
  snd_pcm_delay, snd_pcm_recover (an xrun is -EPIPE, a suspend -ESTRPIPE),
  snd_pcm_type (SND_PCM_TYPE_HW), snd_pcm_poll_descriptors.
  tools/ctil/resolute/unix/alsa.c.
- **[ALSA-PLUGINS]** alsa-plugins 1.2.12 (FreeBSD's alsa-plugins-1.2.12_2),
  LGPL-2.1-or-later: the `oss` PCM (`libasound_module_pcm_oss.so`, an ioplug
  that writes the OSS device), its configuration
  `/usr/local/share/alsa/alsa.conf.d/50-oss.conf` (`pcm.oss` with the
  argument DEVICE, default `/dev/dsp`), and FreeBSD's
  `/usr/local/etc/asound.conf`, whose `default` PCM is `plug:oss`. The
  tests' ALSA device on this host (`oss:/dev/dsp2`).
- **[LINUX-ASOUND-H]** Linux's `include/uapi/sound/asound.h`:
  SNDRV_PCM_MMAP_OFFSET_DATA is 0x00000000 (the status and control pages at
  0x80000000 and 0x81000000), the offset of a PCM's DMA buffer in its
  descriptor's map, which alsa-lib's hw plugin maps. alsa.c maps a hw PCM's
  buffer over the ring from it. *(unverified: from memory; no Linux kernel
  headers on the FreeBSD host, and alsa.c checks the map aliases before it
  uses it.)*
- **[PA-API]** PulseAudio 17.0 (FreeBSD's pulseaudio-17.0_5), libpulse
  LGPL-2.1-or-later: the client API's reference (freedesktop.org,
  "PulseAudio 17.0 Doxygen": "Asynchronous API", "Threaded main loop",
  "Audio streams", "Buffer attributes") and the headers as installed,
  `/usr/local/include/pulse/stream.h` (SHA-256
  `3422eda7e0b3b3948c0cbec43f12be877ed992baa4c523a535d4c303a447a1a8`),
  `pulse/def.h` (`57241aeafcce72061367ba0b04fd96a254b64591ff191a5fa6cea11544b27481`),
  `pulse/thread-mainloop.h` (`a02e3e2fa5a4ea9f2d3cb64e4eb647225811a31d6ae5ae4605926a55a2e24acc`):
  pa_stream_begin_write gives a buffer of the server's memory pool to
  write in place, which pa_stream_write then takes with no copy;
  PA_STREAM_ADJUST_LATENCY makes tlength the whole latency, the server
  sizing the sink's buffer to it; minreq, prebuf (the default: tlength);
  pa_stream_writable_size, pa_stream_get_latency, the underflow callback;
  PA_CONTEXT_NOAUTOSPAWN. tools/ctil/resolute/unix/pulse.c.
- **[PW-STREAM]** PipeWire 1.6.9 (FreeBSD's pipewire-1.6.9), MIT: the
  documentation's "Streams" page and the API of pw_stream and
  pw_thread_loop (docs.pipewire.org, that release), and the headers as
  installed, `/usr/local/include/pipewire-0.3/pipewire/stream.h` (SHA-256
  `1ad58710f7487680195f5682f7482070306a8fdbe4621b8f63a4d80493eeb280`),
  `pipewire/thread-loop.h` (`4d0a0be3c4a861ae0573e125bdd9029d69744aaa585d0642bc4738cfde6ea5a0`),
  `spa-0.2/spa/param/audio/raw.h` (`e6973905e13df878567683ddaf37acc8bbef06355d6e9bde3eeb7abb5be8147e`):
  PW_STREAM_FLAG_AUTOCONNECT, MAP_BUFFERS (the buffers' memory mapped for
  the client), RT_PROCESS (process on the real-time data thread, which must
  not block) and INACTIVE (pw_stream_set_active starts it; pipewire.c
  does not use it: [PW-SRC]); SPA_PARAM_Buffers (buffers, blocks, size,
  stride); pw_stream_dequeue_buffer and pw_stream_queue_buffer;
  pw_buffer.requested, the frames the graph asks for this cycle (0.3.49 and
  later); PW_KEY_NODE_LATENCY as "frames/rate", the quantum the node asks
  for; PW_KEY_TARGET_OBJECT; pw_stream_get_time_n (pw_time's delay in ticks
  of its rate, buffered, queued). tools/ctil/resolute/unix/pipewire.c. The
  tests' server: pipewire 1.6.9 and wireplumber 0.5.17 (its `policy`
  profile), a support.null-audio-sink, run as a user with the runtime
  directory under ~/.cache.
- **[PW-SRC]** PipeWire 1.6.9, MIT, `src/pipewire/stream.c` of the tag
  1.6.9 (gitlab.freedesktop.org/pipewire/pipewire; SHA-256
  `3699792e732ec7a212045c532289db9b677241500cb5d4653cce20e569b43b55`):
  `queue_push` and `queue_pop` (lines 367 and 389) are a single-producer
  single-consumer queue on `struct spa_ringbuffer` (no lock);
  `pw_stream_dequeue_buffer` (line 2544) and `pw_stream_queue_buffer` (line
  2585) use them. `stream.h` (the [PW-STREAM] copy, lines 141-144): "It is
  also possible to dequeue, process and queue a buffer from a helper thread
  after receiving the process event." Measured with pipewire 1.6.9 on
  FreeBSD: a stream connected INACTIVE gets no buffers (`add_buffer` is not
  called) until it is set active. tools/ctil/resolute/unix/pipewire.c.
- **[SDL3-SRC]** Simple DirectMedia Layer 3.4.16, zlib, the tag
  release-3.4.16 (github.com/libsdl-org/SDL): `src/audio/SDL_audio.c`
  (SHA-256 `f53b727691e3eec7f74c05098fd7f8e74ac0324384fda23741dbe76f9da080b4`),
  `src/audio/SDL_audiocvt.c`
  (`4bfcf6cdab1af144dee9733770b1116a1859ba5d62294bbc4669278c468de9a4`),
  `include/SDL3/SDL_audio.h` (the [SDL3AUDIO] file, the same SHA-256).
  `SDL_PlaybackAudioThreadIterate` takes the device's buffer from
  `device->GetDeviceBuf` (line 1200) and, on its simple path, fills it with
  `SDL_GetAudioStreamDataAdjustGain(stream, device_buffer, ...)` (line
  1218); else it mixes the streams in f32 and converts into it. The public
  API gives no pointer to that buffer. docs/audio.md, "Hosts" (SDL 3).
- **[OSS4-PG]** 4Front Technologies, *Open Sound System Programmer's Guide*,
  OSS version 4.x (the online manual at opensound.com, "Audio programming"
  and the ioctl pages). SNDCTL_DSP_SETFRAGMENT is asked right after the
  open, before the format and the rate; the mmap method maps the buffer,
  starts it with SETTRIGGER and follows it with GETOPTR; GETOPTR's bytes are
  the bytes played. *(unverified: read from memory, not from a copy on this
  machine; FreeBSD's own behaviour, from [FBSD-SRC], is what oss.c follows
  where the two differ.)*
- **[ASIO-SDK]** Steinberg Media Technologies GmbH, *ASIO SDK 2.3.4*,
  `ASIO-SDK_2.3.4_2025-10-15.zip` (the download that
  <https://www.steinberg.net/asiosdk> redirects to,
  <https://download.steinberg.net/sdk_downloads/ASIO-SDK_2.3.4_2025-10-15.zip>,
  fetched 2026-12-09; SHA-256
  `d5ebf0c20dd2c5f43771fd0c1418f4b361bf52434ee670097cfa6b3a335e2eca`).
  Licence: `LICENSE.txt` (SHA-256
  `61e56814f24b32216884b2db0b4dcc317111a5ab354d54d19dd9fc13d71b1c7a`) and
  `common/LICENSE.txt` say the SDK "is licensed under the terms of the
  Steinberg ASIO License, or alternatively under the terms of the General
  Public License (GPL) Version 3"; `changes.txt`: "Changes in ASIO 2.3.4 -
  new DUAL licensing: Proprietary and GPVv3"; `README.md` (SHA-256
  `50ca264d2f71c877732689a9613a104d9ce75147f9cf4313e4802d0e36922d5f`),
  "Dual Licensing", and the trademark rule: the ASIO name and logo are
  optional under GPLv3 and, if used, follow Steinberg's usage guidelines.
  Read for the interface's facts, written as our own C in
  tools/ctil/resolute/win32/asio.h and asioput.h (no SDK file in the tree):
  `common/iasiodrv.h` (SHA-256
  `86ad4788452c74823653cf57d4bd557c48bb6542d7e6eb7fff80102c705a066d`):
  IASIO's methods after IUnknown's, in vtable order (init, getDriverName,
  getDriverVersion, getErrorMessage, start, stop, getChannels,
  getLatencies, getBufferSize, canSampleRate, getSampleRate,
  setSampleRate, getClockSources, setClockSource, getSamplePosition,
  getChannelInfo, createBuffers, disposeBuffers, controlPanel, future,
  outputReady), declared without STDMETHODCALLTYPE (so thiscall on 32-bit
  MSVC); `common/asio.h` (SHA-256
  `93d2f80d49b4ac9c963514e7c1307ab5111d8104246192233745beb058534ea1`):
  ASIOSampleType's codes, ASIOError's, ASIOChannelInfo, ASIOBufferInfo,
  ASIOTime, ASIOCallbacks and its order, the asioMessage selectors, the
  structures' 4-byte packing under MSVC, the double-buffer scheme (the host
  fills buffer B, index 1, before ASIOStart; bufferSwitch(index) asks for
  the half index to be filled while the other sounds), outputReady (ASE_OK
  only where it lowers the latency; asked once before start), getLatencies'
  output latency (from the switch to the next half sounding).
  `driver/asiosample/` with `common/combase.cpp`, `dllentry.cpp` and
  `register.cpp`: Steinberg's sample driver, built out of the tree with
  wine's wineg++ to check asio.c against a driver that is not ours
  (docs/audio.md, "ASIO"). docs/audio.md, "Hosts".
- **[ASIO-PR]** Steinberg Media Technologies GmbH, press release "New ASIO
  Open-Source License Paves Way for OBS Partnership", October 15, 2025,
  <https://ocl-steinberg-live.steinberg.net/_storage/asset/808575/storage/master/Press%20Release%20-%202025-10-15%20-%20OBS%20Partnership-%20EN.pdf>
  (read 2026-12-09): Steinberg "moved the licensing framework for its ASIO
  ... technology ... from a sole proprietary license option to a dual
  licensing model", "Steinberg's decision to provide GPLv3 licensing for its
  ASIO technology", the occasion OBS Studio's sponsorship.
- **[WINE]** Wine 11.18 (wine-devel-11.18_1,1, FreeBSD's package), its
  `winegcc`/`wineg++` (clang 19.1.7 underneath) and its Windows headers and
  import libraries: the ASIO host's tests build and run their Windows
  binaries with it (tests/audio/tests.cmake).
- **[WINESRC]** The Wine project. *Wine* source tree, Valve Software's fork
  (https://github.com/ValveSoftware/wine), commit 957ac7cfa4f533fe995b3cccdddf9646b25f16f0
  (2026-11-19), LGPL-2.1-or-later: its `dlls/<dll>/<dll>.spec` files, read for facts only (export
  names, ordinals, calling conventions, argument kinds, forwards, API sets), and winebuild's spec
  format (`tools/winebuild/winebuild.man.in`); no code is taken (tools/winspec, src/sys/win32).
- **[WINE1123]** The Wine project. *Wine* source tree, tag wine-11.23
  (https://gitlab.winehq.org/wine/wine.git), commit 6a4bd25bb98dd0a840bef4a5ee8e8f4e07f3a987,
  LGPL-2.1-or-later: the system calls' arguments where they differ from [WINESRC]'s, for the DLLs a
  run loads from a Wine 11.23 install (`--dll-dir`); behaviour read, no code taken (src/os/win32).
- **[SB16HW]** Creative Technology Ltd. *Sound Blaster Series Hardware
  Programming Guide*, document no. 4105-00, 1996 (the SB16's DSP commands
  41h set output rate, B6h 16-bit and C6h 8-bit auto-initialised output, the
  mixer's IRQ and DMA select registers 80h and 81h, the interrupt status
  register 82h, the acknowledge ports 2xEh and 2xFh), and Intel's *8237A
  High Performance Programmable DMA Controller* data sheet (the 64 KiB page
  boundary, the auto-initialise mode). docs/audio.md, "The Sound Blaster 16":
  the host interface for a later resolute; nothing in the tree drives the
  card yet. *(unverified: read from memory.)*

### Vintage PC sound (src/core/audio/audfm.lisp, src/dev/bus/isa, src/dev/audio/opl, src/dev/audio/sb16, src/dev/audio/gus)

- **[NUKED-OPL3]** Nuke.YKT, *Nuked OPL3* 1.8, https://github.com/nukeykt/Nuked-OPL3
  commit `765ec962e473aeb767e4cba74ffdc8f588ffbfe8` (2026-08-24), LGPL-2.1+.
  Facts only, no code copied: the YMF262's operator rules as its die shows
  them (the envelope generator's rates, shifts and 36-bit counter, the phase
  generator, the eight waveforms, the feedback, the 2-op and 4-op
  connections, rhythm mode's phases and noise LFSR, the LFOs' steps, the
  order of the operators and the right side's sample delay). Its two ROM
  tables equal round(-log2(sin((2i+1)pi/1024)) x 256) and
  round(2^((255-i)/256) x 1024) for every i (checked: lower_audfm prints
  their sums and hashes). Every script of tests/core/audfm.lisp gives the
  hash that this commit's `OPL3_Generate4Ch` with `OPL3_WriteReg` between
  samples gives (run outside the tree, 2026-12-09).
- **[NUKED-OPL2]** Nuke.YKT, *Nuked OPL2 Lite* 0.9 beta, as 86Box carries it
  (`src/sound/snd_opl2_nuked.c` at 86Box commit
  `3434f88d393f158cfb7026b5d301efdf0fdc3427`), GPL-2.0+: the YM3812 as its
  die shows it. Facts only.
- **[YMF262]** Yamaha. *YMF262 (OPL3) Application Manual* *unverified*
  edition: the register map (the second bank at 100h-1FFh, NEW at 105h, the
  4-op connections at 104h, the outputs A-D in C0h's bits 7:4), the timers
  (80 and 320 microseconds) and the status register. *(unverified: read from
  memory.)*
- **[YM3812]** Yamaha. *YM3812 (OPL II) Application Manual* *unverified*
  edition: the registers 01h-F5h, WSE (01h bit 5), the CSM bit (08h bit 7),
  the status bits 7:5. *(unverified: read from memory.)*
- **[ADLIBPG]** Jeffrey S. Lee, *Programming the AdLib/Sound Blaster FM
  Music Chips*, version 2.0 (24 Feb 1992), a public text file (read at
  https://bochs.sourceforge.io/techspec/adlib_sb.txt, 2026-12-09): the
  detection (04h 60h, then 80h as a separate write; status AND E0h 00h;
  02h FFh, 04h 21h; 80 us or more; status AND E0h C0h; both timers reset
  again), the waits (3.3 us after the address, 23 us after the data, by the
  AdLib manual; or 6 reads of the status after the address and 35 after
  the data). Used by tools/ctil/resolute/dos/oplhost.c.
- **[86BOX]** 86Box, https://github.com/86Box/86Box commit
  `3434f88d393f158cfb7026b5d301efdf0fdc3427` (2026-11-29), GPL-2.0+: the
  behaviour reference for the cards (src/dma.c, src/sound/snd_sb.c,
  snd_sb_dsp.c, snd_gus.c, snd_mpu401.c, snd_opl3_nuked.c: the OPL's timers
  and status, an OPL2's status reading 06h in its low bits; src/game/gameport.c:
  the buttons read as released while a one-shot runs, an axis with no
  stick behind it low at once, the time 24 us + 11 us per 1000 of its
  scaled value). Facts only, and runs of DOS programs in it.
- **[IBMGCA]** IBM. *IBM Game Control Adapter* (Personal Computer Hardware
  Reference Library, options and adapters), part 6361493, scan
  https://www.minuszerodegrees.net/oa/OA%20-%20IBM%20Game%20Control%20Adapter.pdf
  (SHA-256 `5038fe745f6514832cac4611c0d42042ffc3e4b6749b0c7286bc1275f8f82e19`):
  "Programming Considerations" and "Interface": one port, 201h; an OUT
  fires all four one-shots; an IN gives the buttons in bits 7-4 (1 open, 0
  pressed, not debounced) and the one-shots in bits 3-0; each pot 0 to 100
  kOhm, Time = 24.2 us + 0.011 (r) us; joystick A's X, Y in bits 0, 1 and
  buttons in bits 4, 5, B's in bits 2, 3 and 6, 7. The dos input back end's
  gameport (tools/ctil/resolute/dos/hiddos.c) and HID-GAMEPORT-AXIS's model
  (src/lib/hid.lisp).
- **[8237A]** Intel Corporation. *8237A High Performance Programmable DMA
  Controller* data sheet *unverified* revision: the registers, the byte
  pointer flip-flop, the modes, auto-initialisation, the terminal count.
  [PCAT-TR] IBM *Personal Computer AT Technical Reference* (1984)
  *unverified*: the second controller for words at C0h-DFh, the page
  registers at 81h-8Fh, the 64 KiB and 128 KiB pages. src/dev/bus/isa/dma.lisp.
  *(unverified: read from memory; 86Box's src/dma.c agrees.)*
- **[SB16HW]** Creative Technology Ltd. *Sound Blaster Series Hardware
  Programming Guide* (1996) *unverified* edition: the DSP's ports, its reset
  and AAh, the commands of DSP versions 1.xx-4.xx (14h, 1Ch, 40h, 41h, 48h,
  Bxh/Cxh and their mode byte, D0h-DAh, E1h), the IRQ acknowledge at 2xEh
  (8-bit) and 2xFh (16-bit), the CT1345 and CT1745 mixers' registers (30h-47h,
  80h-82h), the MPU-401 UART (3Fh, FEh). src/dev/audio/sb16. *(unverified: read
  from memory; where 86Box differs, the file says which it follows: 86Box's
  2xEh read acknowledges both IRQs, src/dev/audio/sb16 follows Creative.)* The
  ADPCM tables, the reference byte of 75h/77h/17h and the copyright string
  of E3h are [86BOX]'s (snd_sb_dsp.c, from DOSBox); the 4-bit ADPCM test's
  hash is a replay of 86Box's decode, not of a card.
- **[GUS-SDK]** Advanced Gravis, FORTE Technologies and Ingenuity Software,
  *UltraSound Software Development Kit*, revision 2.22 (the user's copy,
  ~/GUSDK222, never in the tree): ULTRAWRD.DOC (its sections 2.6.2, the
  voice registers; 2.22, the volume ramps: the increment of bits 5:0 added
  to the 12-bit volume every 1, 8, 64 or 512 updates at 1 / (1.6 us x the
  voices), the 8Fh bits active low), INCS/GF1HWARE.H (the register numbers
  and bits; 0Dh bit 2 the rollover), SOURCE/VOL1.C (`_gf1_volumes`, the
  linear 0-511 to log 0-4095 table: log = exponent x 256 + mantissa with
  the linear value (256 + mantissa) x 2^exponent / 2^15, so the gain law of
  src/core/audio/audwt.lisp), SOURCE/VOLRATE.C (`vol_rates`: an update's
  microseconds by the voice count), SOURCE/VOL0RAMP.C (the start <= end
  rule, the SDK's 64-4032 limits against the hardware's overshoot). The
  pan law (0Ch) is not in it: *unverified*. What a program sees otherwise
  is [86BOX]'s snd_gus.c (the rate table 617400 / N). The DOS host
  (tools/ctil/resolute/dos/gushost.c) takes from it: INIT.C
  (UltraSetInterface, the latch order), VARS.C (`_gf1_irq`, `_gf1_dma`: the
  latch values), RESET.C (UltraReset), DMADRAM.C and DMA.C (the DRAM DMA:
  42h the address / 16, 41h), ROCK.C (`convert_to_16bit`), GF1HWARE.H
  (ADDR_HIGH, ADDR_LOW, the ports).

### SUBLEQ (src/isa/subleq, src/sys/subleq, src/isel/sq.lisp)

- **[ESO-SUBLEQ]** Esolang wiki, *Subleq*, revision 183200 of 2026-06-07
  (https://esolangs.org/w/index.php?oldid=183200). The instruction "A B C",
  the I/O at address -1 and the halt on a negative jump of its tutorial, the
  "Hello, world!" program as assembly and as numbers (test subleq_asm,
  subleq_prog), and the two ways to make bitwise operators (the sign of a fixed
  width cell, or modulo 2). The wiki's content is CC0 1.0 (its page
  *Esolang:Copyrights*, read 2026-12-08), so its programs are committed.
- **[ESO-SUBLEQPY]** Esolang wiki, *Subleq/subleq.py*, revision 74513 of
  2020-06-26 (https://esolangs.org/w/index.php?oldid=74513), public domain.
  Its run loop: B = -1 writes chr(Mem[A]) and counts as the result 0 (the
  branch is taken); "?+1" is the next instruction. The model eso32.
- **[MK2011]** O. Mazonka, A. Kolodin. *A Simple Multi-Processor Computer
  Based on Subleq*. arXiv:1106.2593 [cs.AR], v1, 2011-06-14,
  doi:10.48550/arXiv.1106.2593 (the DOI resolves to the arXiv page, checked
  2026-12-08). Section 2: the instruction, the assembly notation (labels,
  ?, reduced instructions, ";", ".", literals and strings, expressions),
  "Jump to a negative address halts the program", the I/O at (-1) on bytes;
  section 4, the compiler from a C-like language into Subleq: the stack
  below the code with sp kept negative (4.1), a dereference by a copy of
  the address into an instruction's operand ("*k -= a": "t; k Z; Z t; Z /
  a t:0", 4.2), calls by a return address written on the stack and jumped
  to (4.1, 4.3), multiplication by doubling, "A*B = (2A)*(B/2) + A*(B%2)",
  and division by doubling the divisor (4.5), the branch on a result <= 0
  as false (4.6). The models sq8 to sq64, and the method of the host role
  (src/isel/sq.lisp). Not committed: the
  paper is fetched to ~/.cache/subleq for reading only.
- **[MZSQ]** O. Mazonka, *SUBLEQ* (mazonka.com/subleq/, "Last update Oct
  2009"), as archived by the Wayback Machine on 2023-09-14
  (https://web.archive.org/web/20230914063923/http://mazonka.com/subleq/).
  "Jump address is taken before instruction execution"; "?; ? ? ?; ?" is
  "1 1 3 4 5 6 7 7 9"; Clive Gifford's self-interpreter and how to run it
  ("sqrun si hw3"). Its programs, archived: hw3.sq and siout.sq of
  2023-09-14, hw3 of 2023-06-04, si of 2023-06-07; fetched to
  ~/.cache/subleq by tests/sys/subleq/fetch.sh, not committed (no licence
  is given).
- **[SQRUN]** O. Mazonka, sqrun.cpp, "10 Nov 2006, 19 Jan 2009" (Wayback
  2023-06-05, https://web.archive.org/web/20230605054935/http://mazonka.com/subleq/sqrun.cpp,
  SHA-256 8f18a8ae...46a74a6). The reference emulator: int cells, a program
  is its files' numbers loaded one after another from address 0, I/O at -1
  without a branch, A = B = -1 echoes a byte. Read for facts only.
- **[SQASM]** O. Mazonka, sqasm.cpp, "10 Nov 2006; 22 Jan 2009; 11 Sept
  2009" (Wayback 2023-06-04,
  https://web.archive.org/web/20230604121838/http://mazonka.com/subleq/sqasm.cpp,
  SHA-256 48f798eb...60c7b0). The assembler whose syntax asm.lisp reads.
  Read for facts only.
- **[OISC-WP]** Wikipedia, *One-instruction set computer*, revision
  1389639762 of 2026-12-04. "Subtract and branch if negative" (SUBNEG,
  SBN): Mem[b] = Mem[b] - Mem[a]; if Mem[b] < 0 goto c; after Gilreath and
  Laplante, *Computer Architecture: A Minimalist Perspective* (2003)
  *(unverified: the book is not at hand)*. The model sn32.

### Uxn and Varvara (src/isa/uxn, src/sys/varvara, src/isel/uxn.lisp)

- **[UXNTAL7]** D. Lu Linvega and others, *uxntal(7), Uxntal Reference
  Guide*, version 1.0 of 12 Aug 2026, the file doc/man/uxntal.7 of uxn11 at
  commit a708dc55300909bbb742dff292179c4de174fc01
  (https://git.sr.ht/~rabbits/uxn11), MIT licence. The machine, the opcode
  layout, the modes and each instruction's stack effect (src/isa/uxn/sem.lisp,
  test uxn_sem).
- **[UXN11]** D. Lu Linvega, A. Alderwick, A. Richards, E. Åsheim, S. S.
  Haflínudóttir, *uxn11*, src/uxn11.c at commit
  a708dc55300909bbb742dff292179c4de174fc01 of 2026-11-17, MIT licence. Read
  for facts: the order of an instruction's reads and writes, the wraps, the
  devices' ports (src/sys/varvara). Its etc/tests/*.tal (opctest.tal and the
  device tests) are fetched to ~/.cache/uxn by tests/isa/uxn/fetch.sh, not
  committed (test uxn_opctest).
- **[UXNASM]** D. Lu Linvega, A. Alderwick, *uxnasm.c* ("Uxnasm - Uxntal
  Assembler, 15 Jan 2025"), archive/uxnasm.c of https://git.sr.ht/~rabbits/uxn
  at commit e2ba3392804262c14bab8172f994be23ce2f96aa, MIT licence. The
  syntax of src/isa/uxn/asm.lisp: the runes, the scopes, the lambdas, the
  distances of the relative references.
- **[VARVARA]** *Varvara*, https://wiki.xxiivv.com/site/varvara.html, read on
  2026-12-15 (its changelog's newest entry "79K"). The devices and their
  ports (src/sys/varvara).

### Malbolge (src/isa/malbolge)

- **[MBSPEC]** B. Olmstead, *Malbolge*, the specification ('98), malbolge.txt
  as kept at https://esoteric.sange.fi/orphaned/malbolge/malbolge.txt
  (Last-Modified 1998-04-26, SHA-256 d6705979...d9d95a04, read 2026-12-12).
  Public domain ("Malbolge is officially public domain"). "Environment":
  words of ten trits, 59049 words, A C D at 0, the loader and the fill;
  "Commands": the decode table, the encryption table, the crazy op on trits
  and on di-trits, the end on a value that is not graphic, 59048 as EOF. The
  tables are in table.lisp; the di-trit table is in tests/isa/malbolge.
- **[MBREF]** B. Olmstead, malbolge.c, the reference interpreter ('98), as
  kept by Try It Online, https://github.com/TryItOnline/malbolge commit
  `b08698709872be370c050a825f4f3c0b224e0be8` (SHA-256 of the file
  fe29a717...5737b07a6). Public domain ("I hereby place it in the public
  domain"). Its exec: the order of an operation, the encryption at the new C,
  the increment modulo 59049, `<` writes and `/` reads, putc of A, 59048 at
  EOF; its main: isspace, the check of graphic characters only, the fill
  op(mem[i-1], mem[i-2]). Read for facts; no code taken.
- **[ESO-MB]** Esolang wiki, *Malbolge*, revision 202815 of 2026-11-09
  (https://esolangs.org/w/index.php?oldid=202815), CC0 1.0. The table of the
  codes 4 5 23 39 40 62 68 81, "! becomes 5", the characters allowed at
  addresses 0 and 1, the encryption after a jump ("assigning 100 enciphers
  address 100"), the byte 168 for 59048, the reversed directions of the prose,
  the cat program and its normalized form (committed in the test).
- **[ESO-MU]** Esolang wiki, *Malbolge Unshackled*, revision 140867 of
  2024-09-26 (https://esolangs.org/w/index.php?oldid=140867), CC0 1.0. Values
  whose first trit repeats, the width, the remainders ("...1102 mod 94 = 6"),
  the fill that repeats every 6 cells, the rotation width rules, the I/O
  values ...22 and ...21, "Turing complete".
- **[UNSHK]** Ø. Johansen, Unshackled.hs, an interpreter of Malbolge
  Unshackled (2007, "Made to compile with recent ghc" 2013-10-25),
  http://oerjan.nvg.org/esoteric/Unshackled.hs (SHA-256
  d765aa16...4488db2f, read 2026-12-12). Public domain. modClass (the class
  mod 282), restArray (the six fill values), the memory's order (...222 + 1
  is 0), the rotation, the random growth policy of the rotation width, the
  I/O and the errors. Read for facts; no code taken.
- **[ESO-HW]** Esolang wiki, *Hello world program in esoteric languages
  (H-M)*, revision 205248 of 2026-11-28
  (https://esolangs.org/w/index.php?oldid=205248), CC0 1.0. The Malbolge
  "Hello, world." program (committed in the tests).
- **[HSBASE]** GHC's base library, Data.Char, base-4.20.0.0
  (https://hackage.haskell.org/package/base-4.20.0.0/docs/Data-Char.html):
  isSpace "Returns True for any Unicode space character, and the control
  characters \t, \n, \r, \f, \v". The whitespace of the model unshack.
- **[UCD16]** Unicode 16.0.0, UnicodeData.txt
  (https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt): the
  characters of the category Zs (U+0020, U+00A0, U+1680, U+2000 to U+200A,
  U+202F, U+205F, U+3000).

### brainfuck (src/isa/bf)

- **[BF2]** U. Müller, brainfuck-2, Aminet dev/lang/brainfuck-2.lha
  (https://aminet.net/dev/lang/brainfuck-2.lha, SHA-256
  7faaf379...6f90277b, its files dated 1993-06-09; read 2026-12-12), and
  its Aminet readme https://aminet.net/dev/lang/brainfuck-2.readme
  (SHA-256 0bcc37b6...7ea3136b). The archive gives no licence: read for
  facts only, nothing committed. Its README (SHA-256 ba7ac84a...9d443cc4):
  the eight commands and their C equivalents, "All other characters are
  ignored. The 30000 array elements and p are being initialized to zero",
  the compiler does not check the brackets. Its bfi.c (SHA-256
  7fea41cb...2a64172e7c), the interpreter: char a[5000], the
  range check p<0 || p>100, a[p]=getchar(), the program read while the
  char from getc is above 0, "UNBALANCED BRACKETS" when a bracket without
  its match is reached. The model bfi93.

- **[ESO-BF]** Esolang wiki, *Brainfuck*, revision 205620 of 2026-12-01
  (https://esolangs.org/w/index.php?oldid=205620), CC0 1.0. The commands,
  "All characters other than ><+-.,[] should be considered comments", the
  tape of cells set to zero, "Implementation issues" (Müller's compiler:
  30000 cells of 8 bits, the cell kept at EOF; his interpreter: C's EOF,
  usually -1; 8 or 32-bit cells with 30000 cells; wrapping hides the sign;
  EOF 0, -1 or no change), "Conventions" (wrap; no negative addresses), and
  the programs Hello World, cell size and the cats (committed in the tests).
  The models of src/isa/bf.

### Google TPU v1 (src/isa/tpu)

- **[TPU-V1]** N. P. Jouppi et al. "In-Datacenter Performance Analysis of a Tensor Processing Unit",
  arXiv:1704.04760v1, 16 April 2017, `https://arxiv.org/pdf/1704.04760v1` (SHA-256
  `19793e4ae1486630ac45a12facabc0e80609dd679db8ca7a3a040f8bf0d8e0be`). Section 2: the blocks, their
  sizes, the five key instructions, the size of MatrixMultiply's fields. Read for facts.
- **[TPU-CACM]** N. P. Jouppi, C. Young, N. Patil, D. Patterson. "A Domain-Specific Architecture for Deep
  Neural Networks", Communications of the ACM 61(9), September 2018 (SHA-256
  `19ab5cbb1a654ac36ce8188c0acb6797b0ac61a740c7b2b8321c624b566c4e77`). The same machine; it gives no
  encoding either.

### Intel iAPX 432 (src/isa/i432)

- **[I432-GDP]** Intel Corporation. *iAPX 432 General Data Processor Architecture Reference Manual*, order
  number 171860-004, Release 3.2, 1981 to 1984, bitsavers.org
  `components/intel/iAPX_432/171860-004_iAPX_432_General_Data_Processor_Architecture_Reference_Manual_Feb84.pdf`,
  fetched 2026-12-12 from its mirror bitsavers.trailing-edge.com (SHA-256
  `c4cd12cbfe23e158fd4fbbb0ae3b17a97cc1854adc36d8b7e45f8acc75ee4847`). A scan with an OCR layer. Intel's
  document, read for facts: the instruction interface (7), the data types and bit fields (8), the
  operators (10), the encodings (11).

### UNIVAC 1100 (src/isa/u1100)

The files are bitsavers.org's, fetched 2026-12-12 from its mirror bitsavers.trailing-edge.com at the
same paths. Each is a scan with an OCR layer. Sperry Rand's documents, read for facts.

- **[U1108-R1]** Sperry Rand, UNIVAC Division. *UNIVAC 1108 Multi-Processor System Processor and Storage
  Programmers Reference*, UP-4053 Rev. 1, 317 pages, `pdf/univac/1100/1108/UP-4053r1_1108prog.pdf`
  (SHA-256 `98ffc3d8bbaa98e37b1ea656aaa24a3e83de2e33d0704104b7ba9368beea06bb`). The primary source:
  the word and the adder (section 4), the instruction word and the j field (5, Figs. 5-1 and 5-2), the
  control registers (Table 3-6), the PSR (Fig. 9-1), the shifts (6-54 to 6-60), the table and the times
  (Appendix E).
- **[U1108-66]** Sperry Rand, UNIVAC Division. *UNIVAC 1108 Processor and Storage* (preliminary),
  UP-4053, 1966, 280 pages, `pdf/univac/1100/1108/UP-4053_1108_Processor_and_Storage_Reference_Manual_1966.pdf`
  (SHA-256 `b12395e44d20c0a3cd06ffddf5ecbc743228b216a49e4180e058833a0bc07adc`). Section 7's worked
  examples, the values of `tests/isa/u1100/sem.lisp`. Its PSR layout and its names of D0 and D1 differ
  from Rev. 1: not used for them.
- **[U1107]** Remington Rand UNIVAC. *Technical Bulletin, UNIVAC 1107 Central Computer*, UT-2463,
  November 1961, 85 pages, `pdf/univac/1107/UT-2463_CPU_Nov61.pdf` (SHA-256
  `2414d9caab7d5181faf7b92c2c88d8cf73b621ced69bb17af8a1d849a68b403f`). The film memory, the 1107's
  codes (Appendix A), the worked examples of PDF p36, p52 and p53.
- **[WP-2200]** Wikipedia, "Unisys 2200 Series system architecture", revision oldid 1332615047. Basic
  Mode and Extended Mode of the 2200, a secondary source *(unverified against Unisys 3850 7802)*.

### UNIVAC 1219 (src/isa/u1219)

The two files are bitsavers.org's (`pdf/univac/military/1219/`). Each is a scan with an OCR layer. Sperry
Rand's documents, read for facts.

- **[PX3943]** Sperry Rand, UNIVAC Division. *UNIVAC 1219 Programming Study Guide*, PX 3943-0-1, February
  1967, 326 pages, `PX3943-0-1_UNIVAC_1219_PROGRAMMING_STUDY_GUIDE_Feb1967.pdf` (SHA-256
  `44e28f91f1be2a2b0dce93628102932eeb80fcb6dc67f64c1c17360a5a621925`). The primary source: the words
  and the addresses (1.2-4b, 1.2-4c, Table 1.2-1), the codes and the times (Table 1.2-2), each
  instruction (Tables 1.2-3 to 1.2-15) with the worked examples of `tests/isa/u1219/sem.lisp`, the
  designators (1.2-4d), the control memory and the interrupt entrances (Tables 1.5-1 and 1.5-2), the I/O
  section and the buffer control words (1.5e, Figure 1.5-3), the interrupts, their priorities, the
  channel modes and the intercomputer link (1.6b to 1.6e, Figure 1.6-4), the console's switches (Table
  1.3-4).
- **[PX5010]** Sperry Rand, UNIVAC Division. *UNIVAC 1219B Military Computer, Technical Description*,
  PX 5010, 77 pages, `PX5010_1219B_TechDescr.pdf` (SHA-256
  `d9f6a842805a052a43332557a4af149032d8b1cdd44fb577b8186825cc4201bf`). The subtractive adder
  ("Arithmetic"), the entry of each code (DIVA's overflow, ADDALK's time), the I/O word sequence, the
  "Programming considerations" (STRICR 0 stores 10; ADDA +0 to +0 gives +1), the interrupts and their
  entrances ("Interrupts and Assigned Interrupt Addresses"), the I/O signals (Table 1), the priorities and
  the I/O sequence ("Input/Output Priority"), the resume of a channel group (50 20, 50 57).
- **[U1219-SE]** The Science Elf, *UNIVAC-1219*, https://github.com/TheScienceElf/UNIVAC-1219, commit
  `93cd39864b9d7acad80885f150df9186cbdc9950`, MIT, Copyright (c) 2026 The Science Elf. An emulator and an
  assembler of the museum's machine, in Rust. Read for facts: the teletype (`io.rs`: the function words
  9, 11, 25 and 105, the characters printed; `tape.rs`: the 6-bit frames of the paper tape reader), the
  real-time clock (`emulator.rs`), the encodings (`instruction.rs`), the times
  (`microseconds()`). The oracle of `src/isa/u1219/README.md` ("Checked against the oracle") is its fork
  https://github.com/nathanfarlow/univac-1219-emu at commit `c6c9220c2532fccc4738340a905ce61226bffd61`
  (MIT, the same copyright line), its `emulator` binary. Its `data/MEMORY.0` is the memory of the
  museum's machine: a firmware image, not in git, not read by a test.

### UNIVAC I (src/isa/univac1)

The four files are bitsavers.org's (`pdf/univac/univac1/`), fetched 2026-12-12 from its mirror
bitsavers.trailing-edge.com at the same paths. Each is a scan with an OCR layer. Remington Rand's
documents, read for facts.

- **[U1-M54]** Remington Rand, Electronic Computer Department, Training Section. *Manual of Operation for
  UNIVAC System* ("The Central Computer of the UNIVAC System"), 1954, 125 pages, no document number,
  `UNIVAC1_Operating_Manual_1954.pdf` (SHA-256
  `0cdd7e10fa467fb690a61eeea616dec89e78635398aaf422201746c5ffa5744c`). The registers and memory (PDF p9,
  p56), the cycle (p11), the instructions (p60 to 63, p70, p73), the overflow (p63), the character code
  (Chart C, p122), the adds with letters and the swap (p13, p14).
- **[U1-M59]** Sperry Rand. *Basic Programming, UNIVAC I Data Automation System*, U1592 Rev. 1A,
  1958-1959, `UNIVAC1_Programming_1959.pdf` (SHA-256
  `2b4c3c18112a5a0820cf886e417cb605408b635fdc6bdaf658638c7d738c3efc`). The rules of printed p106 to 120
  (V, W, Y, Z, the shifts, S, the overflow, R), the multiply and divide (p30, p31, p110 to 113), T (p39 to
  40), and the worked examples of `tests/isa/univac1/sem.lisp`.
- **[U1-M53]** Remington Rand, Eckert-Mauchly Division. *Programming for the UNIVAC Fac-tronic System*,
  January 1953, `UNIVAC_Programming_Jan53.pdf` (SHA-256
  `43c5d264ca939465bfa316cd7ea949f1fa6459863df741f800c09bd877bc2606`). The adder's rules (PDF p55 to 63),
  the C-10 list of times (PDF p244 to 251).
- **[U1-CARD]** Eckert-Mauchly Computer Corp. *UNIVAC System* code card, 1951, `UnivacI_RefCard.pdf`
  (SHA-256 `87a6858433286efffcbf4c7bcdb96460d62ad656d06d7125af924fed4542d97f`). The older character code
  of 1951 (README.md, "Open choices").

### HP Saturn (src/isa/saturn, tools/isagen/saturn.lisp)

- **[SASM]** Hewlett-Packard. *SASM.DOC*, the manual of the Saturn assembler (SASM), "Version 3.0.6",
  as kept by hpcalc.org in the HP Tools archive,
  https://www.hpcalc.org/contents/4263/Hptools/doc/SASM.DOC (SHA-256
  `74b134e9565666d01227663d824d2c4f891399c6ba31f4760ce1a6333b9c3125`), pinned in `cpmfile.json` as
  `saturn-sasm`. HP's documentation, read for facts: `tools/isagen/saturn.lisp` reads chapter 9's
  "Alphabetic Mnemonic List" (each code, mnemonic and modifier, "**" for the HP 28 and HP 48 only) and
  chapter 6's "*" marks into `src/isa/saturn/gen/opcodes.lisp`. The semantics cite chapter 2 (the
  registers, the fields, HST, the hex-only instructions, the nibble order, the interrupt at #0000F),
  chapter 6 (each group of instructions), chapter 7.3 (the worked examples of `tests/isa/saturn`) and
  chapter 1 (the listing of `example.a`, its codes and its run).
- **[SATG]** E. Mastracci. *Guide to the Saturn Processor*, Rev 1.0b, saturn.txt, as kept at
  https://www.cp.eng.chula.ac.th/~prabhas/teaching/embed/embed2012/hp48/saturn.txt (SHA-256
  `18e2ebc4ef058db9cbda1c057ddb1e6a8167a7c81dd60cfa74b9071690f190b5`, read 2026-12-12). "All Rights
  Reserved": read for facts only. Its table of the CPUs of each calculator (the HP 48SX 1LT8 "Clarke",
  the HP 48G 1LT8 "Yorke", the HP 28S 1LT8 "Lewis", the HP 28C and later HP 71B 1LK7).
- **[MAME-SAT]** MAME, `src/devices/cpu/saturn/` (`saturn.cpp`, `satops.ipp`), BSD-3-Clause, at
  commit `b1181f86023746b912dfc93ed65122a4cac89f49`, read for facts: the return stack of 8 levels
  that drops its oldest entry on a ninth push and gives 0 on a ninth pop. No code taken. Its
  `saturnds.cpp` table is not a source here: it differs from [SASM] in places.

### Hewlett-Packard PA-RISC (src/isa/hppa, tools/isagen/hppa.lisp)

- **[QEMU-HPPA]** QEMU, https://gitlab.com/qemu-project/qemu, commit
  `08c9bbb825148dec9669f5184ecf18823bb6d631` (pinned in `cpmfile.json`),
  `target/hppa/insns.decode` (LGPL-2.1-or-later). `tools/isagen/hppa.lisp`
  parses the decodetree specification (field slices, formats, overlap groups,
  and all 286 32-bit instruction patterns) to write
  `src/isa/hppa/gen/opcodes.lisp`. `target/hppa/translate.c` and
  `target/hppa/cpu.h` were read as facts for the decodetree argument
  expanders (`expand_16`, `expand_12a`, `expand_11a`, `assemble_6`,
  `ma_to_m`, `cmpbid_c`, `pa20_d`), PSW bit positions, FPSR layout, and
  single-precision half-register indexing.
- **[PA11]** Hewlett-Packard. *PA-RISC 1.1 Architecture and Instruction Set
  Reference Manual*, Third Edition (1994) *(unverified: not at hand)*.
  Models `hppa32` (32-bit GRs, IAQ delay slots and nullification, IEEE 754
  FPU).
- **[PA20]** Gerry Kane, Hewlett-Packard. *PA-RISC 2.0 Architecture*
  (Prentice Hall, 1996) *(unverified: not at hand)*. Models `hppa64`
  (64-bit wide addressing `PSW.W`, 64-bit conditions `d=1`, MAX-2 halfword
  multimedia, `fmpyfadd`, `bve`, `ldd`/`std`, `stdby`).

### Renesas RX (src/isa/rx, tools/isagen/rx.lisp)

- **[QEMU-RX]** QEMU, https://gitlab.com/qemu-project/qemu, commit
  `08c9bbb825148dec9669f5184ecf18823bb6d631` (pinned in `cpmfile.json`),
  `target/rx/insns.decode` (LGPL-2.1-or-later). `tools/isagen/rx.lisp`
  parses the variable-width decodetree specification (1- to 4-byte opcode
  prefixes left-aligned in a 32-bit fetch word, field slices, formats,
  overlap groups, and all 202 patterns) to write `src/isa/rx/gen/opcodes.lisp`.
  `target/rx/translate.c` and `target/rx/cpu.h` were read as facts for the
  `li` and `bdsp_s` expanders, `mi` memory-size encoding, `MOV_mm` field
  ordering, PSW/FPSW bit layouts, and DSP/string semantics.
- **[RXV1]** Renesas Electronics. *RX Family RXv1 Architecture User's Manual:
  Software*, R01US0032EJ *(unverified: not at hand)*. Models `rxv1`.
- **[RXV2]** Renesas Electronics. *RX Family RXv2 Architecture User's Manual:
  Software*, R01US0071EJ *(unverified: not at hand)*. Models `rxv2` (`EXTB`
  control register CR13, dual accumulator state).
- **[RXV3]** Renesas Electronics. *RX Family RXv3 Architecture User's Manual:
  Software*, R01US0317EJ *(unverified: not at hand)*. Models `rxv3`
  (double-precision FPU state).

### Qualcomm Hexagon (src/isa/hexagon, tools/isagen/hexagon.lisp)

- **[QEMUHEX]** QEMU, https://gitlab.com/qemu-project/qemu, commit
  `08c9bbb825148dec9669f5184ecf18823bb6d631`, `target/hexagon` (read from
  a fork whose `target/hexagon` is byte-identical). Qualcomm's tables in
  it are GPL-2.0-or-later: `imported/encode_pp.def`,
  `imported/encode_subinsn.def`, `imported/*.idef` (the syntax and C
  semantics of each instruction), `imported/macros.def`, `attribs_def.h.inc`
  and `tag_rev_info.c.inc` (the version that brings and removes each
  instruction). tools/isagen/hexagon.lisp reads them as text and writes
  src/isa/hexagon/gen (the encodings, syntax, attributes, versions and the
  semantics as C trees, which csem.lisp lowers). Read as facts, written
  again in Lisp: `decode.c` (parse bits, the duplex classes, the
  extender's value, endloop, slot assignment, the .new producer's
  register), `translate.c` and `genptr.c` (the commit order, the first
  branch wins, the shuffle and the compare-jump split), `macros.h`
  (fcircadd, fbrev, the frame key), `arch.c` (conv_round), `cpu.c` and
  `reg_fields_def.h.inc` (USR's fields, the immutable masks). Where QEMU
  differs from Qualcomm's `macros.def` (fREAD_GP when extended) the file
  says so. For system mode (src/isa/hexagon/sys.lisp): `cpu.c`,
  `cpu_helper.c`, `hexswi.c` (event delivery, the guest entries, the
  semihosting calls of trap0(#0)), `hex_interrupts.c`, `hex_mmu.c`,
  `op_helper.c`, `gen_tcg_sys.h`, `sys_macros.h`, `hex_regs.h` and
  `hw/hexagon/hexagon_tlb.c`, `hexagon_globalreg.c`; for floating point
  (fp.lisp): `op_helper.c`, `arch.c`, `cpu.c` (the default NaN, tininess);
  for the aDSP and cDSP machines (src/sys/adsp, src/sys/cdsp):
  `hw/hexagon/qcs6490_cdsp.c`, `machine_cfg_qcs6490_cdsp.h.inc` and
  `semihosting/arm-compat-semi.c` (the call numbers); for their devices
  (src/sys/adsp/dev.lisp): `hw/intc/hex-l2vic.c` (the L2VIC and the fast
  L2VIC), `hw/timer/qct-qtimer.c` (the QTimer), `hw/hexagon/hex-subsys.c`
  (three timer frames on the L2VIC's inputs 2-4, VID group n on CPU
  interrupt n + 2), `hw/hexagon/qcom_dsp.c` and `hexagon_globalreg.c`
  (VID, VID1, TIMERLO, TIMERHI through the devices); for HVX (hvx.lisp):
  `mmvec/macros.h`, `mmvec/mmvec.h`, `mmvec/decode_ext_mmvec.c` (the
  .new producer, the order, the slots), `genptr.c` (vector loads and
  stores), `translate.c`/`translate.h` and `hex_common.py` (the future
  and .tmp copies, the readers' choice, the coprocessor check),
  `op_helper.c` (the vector stores' commit, and the floating-point
  library helpers sfrecipa ... dfmpyhh for fp.lisp, with `arch.c`'s
  recip/invsqrt common parts and tables and `fma_emu.c`'s
  internal_mpyhh); for HVX's floating point (hvxfp.lisp):
  `mmvec/hvx_ieee_fp.c`, `mmvec/hvx_ieee_fp.h`, `cpu.c` (hvx_fp_status's
  default NaN); `gen_tcg_hvx.h`, and every
  board's `hvx_vec_log_length`; for HVX's qfloat (qfloat.lisp):
  `mmvec/hvx_qfloat.c` (the legacy path of V68-V73: legacy_parse_qf*,
  legacy_qf_add/mpy, legacy_rnd_sat_qf, legacy_round_n, legacy_conv_*;
  `qfloat_is_extended` from V79), `mmvec/mmvec_qfloat.h`, the softfloat
  parts it runs, `fpu/softfloat-parts.c.inc`,
  `fpu/softfloat-parts-addsub.c.inc` and `fpu/softfloat-specialize.c.inc`
  (pick_nan and default_nan's `g_assert_not_reached` with a zero
  float_status: QEMU aborts on a NaN operand, inf - inf, inf * 0, and
  legacy_round_n's asserts; qfloat.lisp refuses those), and
  `mmvec/hvx_ieee_fp.c` (qf_max_sf ... qf_min_hf); for the extended
  qfloat of V79 and later (qfloat.lisp, hvx.lisp): `mmvec/mmvec.h`
  (MMVector.ext, a byte per word with 4 bits used; set_extended_bits,
  get_extended_bits; V_EXTENDED_BYTEVAL 0x0a), `hex_common.py`
  (gen_clear_ext, gen_clear_ext_pair: every written vector's bits set to
  0x0a before the instruction, under a :condexec instruction's
  predicate), `translate.c` (the future copies and the commit copy
  sizeof(MMVector), the bits too), `gen_tcg_hvx.h` (vassign, vcombine
  copy the vector's bytes only), `mmvec/macros.h` (fPARSEQF_EXT,
  fQFADD, fQFMPY, fCONVERT_*, GET_VEXT, SET_VEXT, fGETQFEXT_BIT,
  fSETQFEXT_BIT, fQF_VILOG2, fCONVERT_F8_TO_QF16), `mmvec/hvx_qfloat.c`
  (qfloat_unpack_ext_parts, parse_extqf16/32, qfloat_round_ext_parts,
  qfloat_pack_ext, qfloat_ext_overflow/underflow, negate_lreq,
  handle_infinity_nan_add/mpy, conv_*_extqf*, conv_qf32_to_bf,
  qfloat_apply_inexact, qf_vilog2, is_daz_mode), `mmvec/mmvec_qfloat.h`
  (the extqf* patterns, E_MIN_EXTQF*, CVI_QFRND_MODE to nearest even),
  `reg_fields_def.h.inc` (USR_FPDAZ 17, USR_FPSAT 24), and for FP8
  (hvxfp.lisp) `mmvec/hvx_ieee_fp.c`/`.h` (E4M3FNUZ, bias 8, the NaN
  0x80: f8_to_f16, f16_to_f8, f8_bias7_to_f16, f16_to_f8_bias7,
  fp_*_f8, fp_*_hf_f8). The extended format, its bits' meaning and FP8
  are QEMU's rules: Qualcomm's HVX PRM was not read *(the hardware's
  unverified)*. `target/hexagon` and `fpu` of the tree read (~/qemu at
  c883f55604) are byte-identical to the commit above; for the gathers and
  scatters (vtcm.lisp): `mmvec/macros.h` (fGATHER_INIT, fSCATTER_INIT,
  fVLOG_VTCM_*, fVALIGN, fVLASTBYTE, SCATTER_OP_WRITE_TO_MEM,
  fSTORERELEASE), `mmvec/system_ext_mmvec.c`, `op_helper.c`
  (HELPER(commit_hvx_stores): the scatter after the vector stores;
  HELPER(gather_store)), `genptr.c` (gen_vreg_store: the gather store's
  address not aligned), `translate.c` (the scatter release's barrier),
  `mmvec/decode_ext_mmvec.c` (the gather as a .new producer); the VTCM of
  `-M qcs6490-cdsp`: `machine_cfg_qcs6490_cdsp.h.inc` (vtcm_base 0x9c0,
  mapped at `<< 16`, vtcm_size_kb 0x800) and `hw/hexagon/hex-subsys.c`
  (mapped as RAM); for the interrupts' target thread (sys.lisp,
  src/sys/adsp/main.lisp): `hex_interrupts.c` (is_lowest_prio: with
  SCHEDCFG.EN, the qualified thread whose STID.PRIO is numerically the
  largest takes it) and `reg_fields_def.h.inc` (STID_PRIO bits 23:16,
  SCHEDCFG_EN bit 8): QEMU's rule, the PRM's *unverified*. The ordering of gathers and scatters and the
  scatter release follow QEMU: Qualcomm's HVX Programmer's Reference
  Manual was not read *(the hardware's rules unverified)*.
- **[QEMUHEX-RUN]** qemu-system-hexagon 11.1.91 (11.2.0-rc1), built
  here from [QEMUHEX]'s commit `08c9bbb825148dec9669f5184ecf18823bb6d631`
  (a copy of the user's tree, whose six later bhyve commits do not link
  qemu-system-hexagon, with those commits taken out; out of tree in
  ~/.cache/qemu-hexagon, `configure
  --target-list=hexagon-softmmu --disable-docs --disable-werror`, FreeBSD
  15, the system cc), `-M V66G_1024`, run by tests/isa/hexagon/qemuref.py
  (--qemu names the binary) with `-d cpu,nochain` and one
  instruction per block: the final registers of the programs in
  tests/isa/hexagon/qprog (qemuref.lisp). The machine is a V66. The sys*
  programs start from QEMU's reset (Monitor, SSR.EX): sysprv.s raises
  0x1B for `r15 = sgp0` in User mode (SSR 0x3001B), sysswi.s takes
  interrupt 1 at EVB + 0x44 (SSR cause 0xC1, IPENDAD 0x20000). The same
  build's `-M qcs6490-cdsp` runs src/sys/adsp's hello.s with semihosting
  (tests/sys/cdsp: the same output and exit status), and
  tests/sys/cdsp/hvxgen.py's program: tests/sys/cdsp/hvx.out, 406 lines,
  every HVX instruction of v68 the description runs and 24 load and store
  cases, the same in the cDSP machine; tests/sys/cdsp/qf.out (qfgen.py's
  qfloat program, the pairs QEMU aborts on in qfabort.lisp), qfx.out
  (qfxgen.py's program of V79's extended qfloat, its bits and FP8, run
  `-M qcs6490-cdsp -cpu v79`: 809 cases, no pair aborts), sg.out
  (sggen.py's gathers and scatters) and prio.out (three threads at
  priorities 1, 3, 2 take swi 2, 4, 8: threads 2, 3, 1). Before it, the
  FreeBSD package qemu-system-hexagon 11.1.2 was used (the same registers
  for the other seven programs); it differs from the source in two points
  seen in its log: a privileged instruction (`r15 = sgp0`) in User mode runs, with
  no exception 0x1B (the source's translate.c raises it); an interrupt
  taken after `swi` (interrupt 1) is logged as an exception 0x1E at pc 0
  with cause 0xFFFFFFFF, and the thread goes to EVB + 8 (the source:
  event 0x11, pc EVB + 0x44, cause 0xC1). Both are **QEMU
  idiosyncrasies** of that package (not of the 11.2.0-rc1 build, nor
  the hardware's): we follow the source. The package also has no
  semihosting and no machine but V66G_1024 and virt.
- **[LLVMMC-HEX]** LLVM 23.1.2 (FreeBSD package llvm23): `llvm-mc23
  -triple=hexagon -mcpu=hexagonv73 -mattr=+audio --disassemble` for the
  text of every encoding (tests/isa/hexagon/encref.py, encref.lisp), and
  `llvm-mc23`/`ld.lld23 -m hexagonelf` to build the qprog programs.
- **[DTS-QCS6490]** Linux's device trees as FreeBSD 15.1-RELEASE-p6
  carries them (`/usr/src/sys/contrib/device-tree`, "synced regularly
  with mainline Linux"; the Linux release is not recorded there):
  `src/arm64/qcom/qcs6490-rb3gen2.dts` (`adsp_mem` at 0x86100000, size
  0x2800000; `cdsp_mem` at 0x88900000) and `src/arm64/qcom/sc7280.dtsi`
  (`remoteproc_adsp` "qcom,sc7280-adsp-pas" at 0x03700000, its SMP2P and
  IPCC (LPASS) interrupts; `adsp_mem` at 0x86700000 there).
  src/sys/adsp/README.md.
- **[HEXV67PRM]** Qualcomm. *Hexagon V67 Programmer's Reference Manual*,
  80-N2040-45 Rev. B. The packet rules, the control registers. *(unverified:
  not read for this work, the document number from memory; the facts so
  cited are from [QEMUHEX] and are marked unverified in the files.)*
- **[HEXV73PRM]** Qualcomm. *Qualcomm Hexagon V73 Programmer's Reference
  Manual*, 80-N2040-53 Rev. AB, January 29, 2024 (PDF, 3825809 bytes,
  SHA-256 `44ebafd1119f725bd3c6ffb87499232520df9a0a6e3e3dc6ea329b15daed11a8`;
  not in git). Read as facts: 2.2 (the control registers, their numbers,
  USR's fields and which are read-only, GP's bits 5-0, PC and UTIMER
  read-only), 3.3 (packet semantics, two writes of one register an
  exception, packets word-aligned), 5.1-5.6 (little-endian, dual stores
  slot 1 first, a slot 1 store before a slot 0 load), 7.3 (FRAMELIMIT and
  exception 0x27, FRAMEKEY), 4.3.4 (floating point: FPRND, the sticky
  flags and trap enables, the trap after the commit), 11.10.4 (sfmax/sfmin
  choose the number, conversions saturate with invalid), 8.7 (dual
  jumps), 8.10 (Table 8-15, the cause codes), 10.3-10.10 (duplex classes, parse and loop bits, extenders,
  new-value distances). Where it contradicts [QEMUHEX]: USR bits 19-17
  are read-only (QEMU writes bit 17, its FPDAZ); allocframe checks
  FRAMELIMIT in User and Guest mode (QEMU's linux-user does not); a
  constant-extended GP-relative access ignores GP (Qualcomm's macros.def
  agrees; QEMU reads GP); a slot 1 store and a slot 0 load are ordered
  store first (the description did the load first); a floating-point
  trap comes after the packet commits, whenever a sticky flag and its
  enable are set (QEMU traps before the commit, only for a flag newly
  set: a **QEMU idiosyncrasy**, deviating from the PRM; we follow the
  PRM). The manual covers
  the user level only: not system mode (SSR, the TLB, interrupts) nor
  HVX's vector length.
- **[LNXFASTRPC-UAPI]** Linux kernel, `include/uapi/misc/fastrpc.h` and
  `drivers/misc/fastrpc.c` (GPL-2.0 WITH Linux-syscall-note). Mainline
  FastRPC ioctl numbers (magic `'R'`), argument structs, map flags, and
  process attribute flags (`src/isa/hexagon/kmd.lisp`, verified against
  `<misc/fastrpc.h>` by `tests/isa/hexagon/kmdlayout.lisp`).
- **[QCOM-ADSPRPC]** Qualcomm Android / CAF Linux kernel,
  `drivers/char/adsprpc_shared.h` and `drivers/char/adsprpc.c`
  (GPL-2.0-only). Downstream Android FastRPC ioctl numbers, LP64 structs
  (`fastrpc_ioctl_invoke*`, `fastrpc_ioctl_init*`, `fastrpc_ioctl_mmap`,
  `fastrpc_ioctl_control`), and `FASTRPC_SCALARS` bitfield layout
  (`src/isa/hexagon/kmd.lisp`).

### Cadence Tensilica Xtensa (src/isa/xtensa)

- **[XTISA]** Tensilica, Inc. *Xtensa Instruction Set Architecture (ISA)
  Reference Manual, For All Xtensa Processor Cores*, Issue Date 4/2010,
  RC-2010.1 Release, PD-09-0801-10-01 (PDF, 20444349 bytes, SHA-256
  `52c28fa26c5287825953c12bb69e4cd7683f46f2f0efa0994d1a78e6318dbd46`,
  from https://0x04.net/~mwk/doc/xtensa.pdf; not in git). Read as facts:
  3.3 and 3.5 (the core's registers, msbFirst, the 16-bit instructions),
  3.6 (the SAR shifts), 4.3 (the options: Loop 4.3.2 and its loop-back
  4.3.2.4, MAC16 4.3.7, Miscellaneous Operations 4.3.8, Boolean 4.3.10,
  Conditional Store 4.3.13), 4.4 (Exception, Interrupt and High-Priority
  Interrupt Options, PS, CWOE, CRING, the causes), 4.7.1 (Windowed
  Register Option, WindowCheck 4.7.1.3), 5.3 (the special registers and
  their numbers), chapter 6 (each instruction's operation) and chapter 7
  (the formats, 7.1 the byte order of the units, and the opcode tables
  7-192 to 7-232). Cadence's newer *Xtensa ISA Summary* (RI-2021.8) was
  fetched but its text could not be extracted; it was not used.
- **[QEMUXT]** QEMU, https://gitlab.com/qemu-project/qemu, tag v10.0.0,
  commit `7c949c53e936aa3a658d84ab53bae5cadaa5d59c`, `target/xtensa`.
  `translate.c`, `op_helper.c`, `win_helper.c`, `exc_helper.c` and `cpu.h`
  are BSD-3-Clause (Max Filippov, Open Source and Linux Lab); the
  `core-*/core-isa.h` and `core-*/xtensa-modules.c.inc` files are MIT
  (Copyright (c) 2003-2020 Tensilica Inc.). Read as facts, written again in
  Lisp: the special register numbers and the PS fields (cpu.h), WSR.PS's
  mask (translate_wsr_ps), the window overflow and underflow delivery
  (window_check, test_underflow_retw), the general exception
  (exception_cause), the interrupt levels (handle_interrupt), the illegal
  cases of ENTRY and RETW, the privileged instructions, the instruction
  length (length_table), and the configurations de233_fpu, test_kc705_be and
  lx106 (core-isa.h: src/isa/xtensa/model). No code is ported.
  The encodings are generated (tools/isagen/xtensa.lisp to
  src/isa/xtensa/gen/opcodes.lisp) from the tree that cpmfile.json pins
  (`qemu`, commit `08c9bbb825148dec9669f5184ecf18823bb6d631`), whose
  xtensa-modules.c.inc have the SHA-256
  `70717c4060f356ad038def74241c4de76cbd57758edd19616ad449222a04d0a7`
  (core-de233_fpu),
  `953cda24820aaaf6bc9e9154f6c36b8d1d3190ad5c83abaa3ea30a113d5d11bd`
  (core-test_kc705_be) and
  `93d7e5c031fbf31effe0f2da20a5fddae5c41c3c527722996de26fb279e124d5`
  (core-lx106). The same commit's `translate.c` gives, as facts, what the
  forms do that [XTISA] does not have (SALT, S32NB, EXPSTATE, ERACCESS,
  PREFCTL, DIWBUI.P, the encodings that are illegal: XTENSA_OP_ILL and
  test_exceptions_sr).
- **[QEMUXT-RUN]** qemu-xtensa and qemu-xtensaeb 10.0.13 (Debian 13
  packages), linux-user, `-cpu de233_fpu`, `-cpu lx106` and `-cpu
  test_kc705_be`, `-one-insn-per-tb -d cpu`: the final registers of
  tests/isa/xtensa/prog.lisp's program (the golden xtensa_prog*.out and
  lower_xtensa*.out are the same). The ELF was made by a script in
  ~/.cache (not in git); the run is not a ctest yet.
- **[LLVMMC-XT]** LLVM 22.1.8 (Debian 13 package llvm-22), `llvm-mc-22
  --triple=xtensa -show-encoding` and `--filetype=obj` with
  `llvm-objcopy-22 -O binary`, the de233 options as llvm-mc names them:
  tests/isa/xtensa/encref.py writes encref.lisp (189 forms and a program of
  143 bytes). llvm-mc-22 has no big-endian Xtensa and no SSA8B, L32AI or
  S32RI.
- **[LLVMTD-XT]** LLVM, main at `a9b3c3f36e3a7aa55863319fc716f9665aa13fd1`,
  `llvm/lib/Target/Xtensa/*.td` (Apache-2.0 WITH LLVM-exception), as
  `llvm-tblgen --dump-json` gives it: the 276 of its instructions that the
  table of de233 has have the same fixed bits and the same free ones
  (compared once, 2026-12-22; not a ctest).
- **[BINUTILS-XT]** GNU binutils, `bfd/xtensa-modules.c`
  (GPL-2.0-or-later), the opcode tables of the generic Xtensa
  configuration. *Not read for this work*: the same tables are in
  [QEMUXT]'s xtensa-modules.c.inc (MIT).

### Atmel/Microchip AVR (src/isa/avr, tools/isagen/avr.lisp)

- **[AVRISAM]** Microchip Technology Inc. *AVR Instruction Set Manual*,
  DS40002198A (formerly Atmel doc0856), 2020. Architected state (32 GPRs,
  X/Y/Z pointer pairs, SREG I/T/H/S/V/N/Z/C, SP, RAMPD/RAMPX/RAMPY/RAMPZ,
  EIND), 16-bit and 32-bit instruction encodings, flag formulas (including
  chained zero on SBC/SBCI/CPC), skip lengths, AVRrc 16-bit LDS/STS, XMEGA
  atomic RMW (XCH/LAS/LAC/LAT) and DES round operation (`src/isa/avr`).
- **[BINUTILS]** (above) gives `include/opcode/avr.h`, `opcodes/avr-dis.c`
  and `gas/config/tc-avr.c` (GPL-3.0-or-later): `tools/isagen/avr.lisp`
  generates `src/isa/avr/gen/opcodes.lisp` from `include/opcode/avr.h`.
- **[FIPS46]** National Institute of Standards and Technology (NIST). *Data
  Encryption Standard (DES)*, Federal Information Processing Standards
  Publication 46-3 (FIPS PUB 46-3), October 25, 1999. Standard IP, IP^-1, E,
  P, S1-S8, PC-1, PC-2 tables, key-rotation schedule and reference test
  vector used by AVR XMEGA's `DES` instruction (`src/isa/avr/des.lisp`,
  `tests/isa/avr/sem.lisp`).

### Altera/Intel Nios II (src/isa/nios2, tools/isagen/nios2.lisp)

- **[NIOS2PRG]** Altera / Intel Corporation. *Nios II Processor Reference
  Guide*, NII5V1, 2016. Architected state (32 x 32-bit GPRs with `r0`
  hardwired to 0, 32 control registers `status`/`estatus`/`bstatus`/`ienable`/
  `ipending`/`cpuid`/`exception`, PC-relative and 26-bit jumps, `mulx*`/`div`),
  Revision 1 32-bit fixed-width ISA, and Revision 2 extensions (reordered
  32-bit formats, `andci`/`andchi`, bit-manipulation `extract`/`insert`/
  `merge`, LL/SC `ldex`/`stex`, `ldwm`/`stwm`, `eni`/`wrpie`, and 16-bit
  Code Density Extension CDX `*.n` and `push.n`/`pop.n`) (`src/isa/nios2`).
- **[BINUTILS-NIOS2]** GNU binutils 2.43.1 (`binutils-2_43_1` on
  `sourceware.org/git/binutils-gdb.git`, GPL-3.0-or-later, pinned by SHA-512
  in `cpmfile.json` — the final release carrying Nios II before removal in
  2.44): `opcodes/nios2-opc.c`, `include/opcode/nios2.h`,
  `include/opcode/nios2r1.h` and `include/opcode/nios2r2.h`.
  `tools/isagen/nios2.lisp` generates `src/isa/nios2/gen/opcodes.lisp`
  (87 R1 + 139 R2 encodings, zero overlaps) directly from these files.

### OpenRISC 1000 (src/isa/or1k, tools/isagen/or1k.lisp)

- **[OR1KARCH]** OpenRISC Community. *OpenRISC 1000 Architecture Manual*,
  Architecture Version 1.4, Revision 0, April 2020. Architected state
  (32 GPRs with r0 hardwired 0, r9 link register, Supervision Register SR,
  FPCSR, 64-bit MAC accumulator, SPR groups, LL/SC `l.lwa`/`l.swa`, delay
  slot and no-delay-slot execution), ORBIS32, ORFPX32 and ORFPX64A32
  instruction semantics (`src/isa/or1k`).
- **[BINUTILS]** (above) gives `opcodes/or1k-desc.c`, `opcodes/or1k-opc.c`,
  `cpu/or1kcommon.cpu`, `cpu/or1korbis.cpu` and `cpu/or1korfpx.cpu`
  (GPL-3.0-or-later): `tools/isagen/or1k.lisp` generates
  `src/isa/or1k/gen/opcodes.lisp` from `opcodes/or1k-desc.c` and
  `opcodes/or1k-opc.c`, correcting `ifmt_l_swa`'s `F_SIMM16` erratum to
  `F_SIMM16_SPLIT`.

### Matsushita/Panasonic MN10300 / AM33 (src/isa/mn10300, tools/isagen/mn10300.lisp)

- **[MN10300ARCH]** Matsushita Electric Industrial / Panasonic Corporation.
  *MN10300 / AM33 (MN103E) / AM33-2 LSI User's Manual — Instruction Set*.
  32-bit little-endian variable-length (1–7 byte) RISC/DSP architecture:
  unified `r0..r7` (`e0..e7`) / `a0..a3` / `d0..d3` register bank, `sp`/`usp`/`ssp`/`msp`,
  `epsw`/`psw` (`Z/N/C/V` and AM33 `ZX/NX/CX/VX`), `mdr`/`mdrq`, `mcrh`/`mcrl`/`mcvf`,
  zero-overhead loop registers `lir`/`lar` (`setlb`/`l*`), `movm`/`call`/`ret`/`retf`,
  AM33 `0xF7` dual-issue parallel DSP instructions, and AM33-2 IEEE 754 single/double
  FPU (`fs0..fs31`, `fd0..fd30`, `fpcr`) (`src/isa/mn10300`).
- **[BINUTILS]** (above) gives `include/opcode/mn10300.h`, `opcodes/m10300-opc.c`
  and `opcodes/m10300-dis.c` (GPL-3.0-or-later): `tools/isagen/mn10300.lisp`
  generates `src/isa/mn10300/gen/opcodes.lisp` (834 canonical encodings across
  `am33_2`, `am33` and `mn10300`).

### Xilinx/AMD MicroBlaze (src/isa/microblaze, tools/isagen/microblaze.lisp)

- **[MBREF]** AMD / Xilinx. *MicroBlaze Processor Reference Guide*, UG984
  (v2024.1), May 2024. Architected state (32 GPRs with `r0` hardwired zero,
  MSR with `C`/`CC` mirror, EAR/ESR/FSR/BTR/EDR SPRs, 16-bit `IMM` prefix
  latch, `lwx`/`swx` reservation, FSL channels, optional delay-slot branches),
  32-bit instruction encodings, non-commutative `rB op rA` operand order,
  barrel-shift/bitfield, multiply/divide, and single-precision IEEE 754 FPU
  semantics (`src/isa/microblaze`).
- **[QEMU]** (above) gives `target/microblaze/insns.decode`
  (LGPL-2.1-or-later): `tools/isagen/microblaze.lisp` generates
  `src/isa/microblaze/gen/opcodes.lisp` from it.

### Infineon TriCore (src/isa/tricore, tools/isagen/tricore.lisp)

- **[TC16ARCH]** Infineon Technologies AG. *TriCore TC1.6P & TC1.6E 32-bit
  Unified Processor Core — Core Architecture (Vol. 1) and Instruction Set
  (Vol. 2)*, V1.0D15, 2013. Architected state (`D[0..15]`, `A[0..15]`, `E[0..14]`
  64-bit pairs, `PSW` `C`/`V`/`SV`/`AV`/`SAV` flags, `PCXI`/`FCX`/`LCX` CSA
  upper-context save/restore, `CSFR` space), mixed 16-bit and 32-bit little-endian
  encoding (bit 0 selects 16-bit vs 32-bit), split-immediate addressing modes
  (`ABS`, `BO`, `BOL`), saturating ALU, bitfield operations, `SWAP.W`/`CMPSWAP.W`
  atomics, and TC1.3.1+ IEEE 754 single-precision FPU (`src/isa/tricore`).
- **[QEMU-TRICORE]** QEMU (`qemu` pinned at `08c9bbb825148dec9669f5184ecf18823bb6d631`,
  `cpmfile.json`, GPL-2.0-or-later): `target/tricore/tricore-opcodes.h` and
  `target/tricore/csfr.h.inc`. `tools/isagen/tricore.lisp` generates
  `src/isa/tricore/gen/opcodes.lisp` (827 encodings: 113 16-bit + 714 32-bit)
  and `src/isa/tricore/gen/csfr.lisp` (114 CSFRs) directly from these headers.

### Axis CRIS (src/isa/cris, tools/isagen/cris.lisp)

- **[CRISV32PRM]** Axis Communications AB. *CRISv32 Programmer's Reference*
  (Rev. 1.0, 2005; ETRAX FS) and *CRISv10 Programmer's Reference* (ETRAX 100 LX).
  Architected state (16 GPRs with PC in r15 on v10 and ACR in r15 on v32, 16
  special registers p0..p15, 16 support registers s0..s15, CCS/CCR flags
  X/N/Z/V/C/I/U/P/R/S/M/Q and 3-level CCS stack), 16-bit base opcodes with
  inline 16/32-bit immediates, 1-instruction delay slots, v10 BDAP/BIAP/DIP
  prefixes, ascending/descending MOVEM, MULS/MULU/MCP/MSTEP/DSTEP and SWAP*
  (`src/isa/cris`).
- **[BINUTILS]** (above) gives `include/opcode/cris.h`, `opcodes/cris-opc.c`
  and `cpu/cris.cpu` (GPL-3.0-or-later): `tools/isagen/cris.lisp` generates
  `src/isa/cris/gen/opcodes.lisp` from `include/opcode/cris.h` and
  `opcodes/cris-opc.c`.

### Zilog eZ80 (src/isa/ez80, tools/isagen/ez80.lisp)

- **[EZ80UM]** Zilog, Inc. *eZ80 CPU User Manual*, UM007715-0617, June 2017.
  Architected state (24-bit `BC`/`DE`/`HL`/`IX`/`IY`/`SPL`/`PC`, 16-bit `SPS`
  and `I`, `MBASE`, `ADL`/`MADL` mode bits), `.SIS`/`.LIS`/`.SIL`/`.LIL`
  suffix prefixes (`40h`/`49h`/`52h`/`5Bh`), mixed-mode `CALL`/`RET`/`RST`,
  and eZ80 extensions (`LEA`, `PEA`, `MLT`, `TST`, `TSTIO`, `IN0`/`OUT0`,
  `LD rr,(HL)`/`(IX+d)`/`(IY+d)`, `STMIX`/`RSMIX`, `SLP`, `INIM`/`OTIM`,
  `INI2`/`OUTI2`, `INIRX`/`OTIRX`) (`src/isa/ez80`).
- **[BINUTILS]** (above) gives `opcodes/z80-dis.c` (GPL-3.0-or-later):
  `tools/isagen/ez80.lisp` generates `src/isa/ez80/gen/opcodes.lisp` from
  `opc_main[]`, `cb1_str[]`/`cb2_str[]`, `opc_ed[]`, and `opc_ind[]`.

### Analog Devices Blackfin (src/isa/bfin, tools/isagen/bfin.lisp)

- **[BFINPRM]** Analog Devices, Inc. *Blackfin Processor Programming
  Reference*, Revision 2.2, 2013. Architected register file (`R0..R7`,
  `P0..P5`, `SP`, `FP`, `I/M/B/L0..3`, 40-bit `A0`/`A1`, `ASTAT`,
  `LC/LT/LB0..1`, `RETS/I/X/N/E`, `CYCLES/2`), 16/32/64-bit multi-issue
  packets, circular and FFT bit-reversed DAG addressing, zero-overhead
  hardware loops, fractional/integer MAC modes, `DIVS`/`DIVQ`, video pixel
  byte operations and Viterbi/bit-field shifts (`src/isa/bfin`).
- **[BINUTILS]** (above) gives `include/opcode/bfin.h` and
  `opcodes/bfin-dis.c` (GPL-3.0-or-later): `tools/isagen/bfin.lisp`
  generates `src/isa/bfin/gen/opcodes.lisp` from those tables.

### Toshiba MeP (src/isa/mep)

- **[BINUTILS-MEP]** GNU binutils 2.47 (tag `binutils-2_47`), `cpu/mep-core.cpu` (GPL-3.0-or-later; contributed by Red
  Hat), SHA-256 `5beb94e267d3b438ebf127a85b08d4122d4c4756cc843cdab2865d2fccfbed1c`: the fixed bits of all 126
  instructions of `src/isa/mep`, and what `dret` and `dbreak` do to DBG. Facts only, nothing ported.

### Mitsubishi/Renesas M32R (src/isa/m32r, tools/isagen/m32r.lisp)

- **[M32R2MAN]** Renesas Technology Corp. *M32R Family Software Manual*
  (REJ09B0060-0100Z, Rev. 1.00, 2003; M32R / M32RX / M32R2). Architected
  state (16 GPRs with SPI/SPU stack banking on r15 via PSW.SM, control
  registers PSW/CBR/SPI/SPU/EVB/BPC/BBPSW/BBPC, 56-bit signed accumulators
  a0/a1, lock flag), 16-bit and 32-bit big-endian instruction encodings,
  parallel 16+16 packet execution, 56-bit DSP MAC/rounding, saturating ALU,
  MSB-0 byte bit operations and trap/RTE state transitions (`src/isa/m32r`).
- **[BINUTILS]** (above) gives `opcodes/m32r-opc.h`, `opcodes/m32r-opc.c`,
  `opcodes/m32r-desc.c` and `cpu/m32r.cpu` (GPL-3.0-or-later):
  `tools/isagen/m32r.lisp` generates `src/isa/m32r/gen/opcodes.lisp` from
  `opcodes/m32r-{opc.h,opc.c,desc.c}`.

### C-SKY (src/isa/csky, tools/isagen/csky.lisp)

- **[CSKY-ABI]** C-SKY Microsystems / T-Head. *C-SKY Architecture User Guide
  (ABIv1 and ABIv2)* and *C-SKY V2 CPU Instruction Set Manual*. Architectural
  state (ABIv1 16 GPRs with `r0`=SP, `r15`=LR; ABIv2 32 GPRs with `r14`=SP,
  `r15`=LR; PSR C-bit, VBR/EPSR/EPC exception delivery, FPUv2 16-register and
  FPUv3 32-register IEEE 754 floating point) (`src/isa/csky`).
- **[BINUTILS]** (above) gives `include/opcode/csky.h`, `opcodes/csky-opc.h`,
  `opcodes/csky-dis.c` and `gas/config/tc-csky.c` (GPL-3.0-or-later):
  `tools/isagen/csky.lisp` generates `src/isa/csky/gen/opcodes.lisp` directly
  from `include/opcode/csky.h` and `opcodes/csky-opc.h` for `ck610`, `ck801`,
  `ck802`, `ck803`, `ck807`, `ck810` and `ck860`.

### Fujitsu FR-V VLIW (src/isa/frv, tools/isagen/frv.lisp)

- **[FRVARCH]** Fujitsu Limited. *FR-V Family Instruction Manual*,
  Version 1.5, 2004. Architected state (`gr0..gr63` with `gr0` hardwired 0,
  `fr0..fr63`, `cpr0..cpr63`, 40-bit `acc0..acc7` with guard bytes, `CCR`
  `icc0..3`/`fcc0..3`, `CCCR` `cr0..7`, `LR`, `LCR`, `IACC0H/L`, `PSR`,
  `TBR`, `FSR0`, `MSR0/1`), VLIW packet packing bit `P`, predicated
  conditional execution, IEEE 754 single/dual-single/double FPU and packed
  media SIMD (`src/isa/frv`).
- **[BINUTILS]** (above) gives `opcodes/frv-desc.c` and `opcodes/frv-opc.c`
  (GPL-3.0-or-later): `tools/isagen/frv.lisp` generates
  `src/isa/frv/gen/opcodes.lisp` from those CGEN tables.

### Transmeta Crusoe VLIW (src/isa/crusoe)

- **[BF-INSIDE]** Domas, Christopher. *brainfuck-inside*
  (`https://github.com/xoreaxeaxeax/brainfuck-inside`, MIT License,
  Copyright (c) 2026 Christopher Domas). Reverse-engineered Transmeta Crusoe
  (TM5400/TM5800/TM5900) native VLIW ISA tables (`isa/README.md`,
  `data/isa-opcodes.json`, `data/isa-bundles.json`, `data/native-isa.json`,
  `tools/cms-emu`), covering 64/128-bit molecules (`types 0..3`, commit bit 31),
  32 hardware-verified TM5900 operations, CMS 4.x image-inferred operations
  (`UNVERIFIED`), 64 working+shadow GPRs, 4x64 Special Registers, and 6-space
  selectors (`src/isa/crusoe`).
- **[US6011908A]** Transmeta Corporation. *Speculative execution with gated store
  buffer* (`https://patents.google.com/patent/US6011908A`). Store-buffer gating
  on bundle commit (`#b` selector bit 4) (`src/isa/crusoe/mem.lisp`).
- **[US6031992A]** Transmeta Corporation. *Microprocessor with shadow register
  file* (`https://patents.google.com/patent/US6031992A`). Working and shadow
  register file commit and fault rollback (`src/isa/crusoe/state.lisp`).

### AMD Zen RISC86 microcode (src/isa/risc86)

- **[ZENTOOL]** Ormandy, Tavis / Google Security Research. *EntrySign: zentool
  — AMD Zen Microcode Manipulation Utility*
  (`https://github.com/google/security-research/tree/master/pocs/cpus/entrysign/zentool`,
  commit `fef74252eb17c19f61db91600d5901d57872b126`, Apache-2.0 License,
  Copyright 2025 Google LLC). Reverse-engineered AMD Zen 1–4 RISC86 internal
  microcode ISA (`ucode.h`, `risc86.h`, `risc86.c`, `parse.c`, `disas.c`,
  `docs/intro.md`, `docs/reference.md`, `docs/status.md`, `test/regop.sh`,
  `test/stop.sh`, `test/expected_output.txt`): 64-bit little-endian micro-ops
  in 4-op OpQuads + 32-bit `seqword_t`, 32 micro-registers (`reg0..reg15`
  environment substitutions, `reg16..reg31` `rax..r15`), 28 RegOps, segmented
  `LdStOp` (`ls`/`ms`/`ps`/`vs`), `BrOp` (`jmp`), `SpecOp` (`nop`), and
  RFLAGS/EFLAGS `.ss` synchronisation (`src/isa/risc86`, `tests/isa/risc86`).
- **[AOHPM]** Shriver, Bruce & Smith, Bennett. *The Anatomy of a
  High-Performance Microprocessor: A Systems Perspective* (IEEE Computer Society
  Press, 1998, ISBN 0-8186-8400-3). AMD K6/RISC86 microarchitecture reference:
  OpQuad organisation, OpType/OpClass Table 3.4 (p. 199), RUX/RUY register units,
  and environment register substitutions (Ch. 2 Fig. 2.10, Ch. 3)
  (`src/isa/risc86/state.lisp`, `src/isa/risc86/ldst.lisp`).
- **[BOCHUM-UCODE]** Koppe, Philipp, Kollenda, Benjamin, Fyrbiak, Marc,
  Kison, Christian, Gawlik, Robert, Paar, Christof & Holz, Thorsten. *Reverse
  Engineering x86 Processor Microcode* (26th USENIX Security Symposium, 2017).
  Pre-Zen AMD K8/K10 RISC86 microcode patch format, OpQuad sequencing and
  match-register architecture (`src/isa/risc86/state.lisp`).
- **[US6336178B1]** Advanced Micro Devices, Inc. *Microprocessor having
  selectable segment registers in load/store micro-operations*
  (`https://patents.google.com/patent/US6336178B1`). 4-bit segment register
  encoding basis cited in `[ZENTOOL]` `risc86.c` (`src/isa/risc86/state.lisp`,
  `src/isa/risc86/dis.lisp`).

### National Semiconductor CompactRISC CRX (src/isa/crx)

- **[BINUTILS]** (above) gives `include/opcode/crx.h`, `opcodes/crx-opc.c`
  and `opcodes/crx-dis.c` (GPL-3.0-or-later): 16/32/48-bit little-endian
  halfword encodings (`cst4` map, `abs16`/`abs32`, `dispe9`/`disps17`/`disps32`,
  `cmpbr`, `reglist`, `cbit`/`sbit`/`tbit`), 16 GPRs (`r0..r15`), 16 user
  registers (`u0..u15`), `hi:lo` MAC accumulators, and `psr` flags
  (`src/isa/crx`).

### STMicroelectronics STM8 (src/isa/stm8)

- **[PM0044]** STMicroelectronics. *STM8 CPU Programming Manual* (PM0044,
  DocID13590). Architected registers (`A`, `X`, `Y`, `SP`, `CC` bits
  `V/I1/H/I0/N/Z/C`, 24-bit `PC`), variable-length big-endian instruction set
  across base and `72h`/`90h`/`91h`/`92h` prefix pages, 16-bit index/stack
  ALU (`ADDW`/`SUBW`/`CPW`/`MUL`/`DIV`/`RLWA`/`RRWA`), bit operations, and
  24-bit extended `LDF`/`JPF`/`CALLF`/`RETF` (`src/isa/stm8`).
- **[STM8-BINUTILS]** Rehnman, Ake / Friedrich, Sophie. *STM8-binutils-GDB*
  (`https://github.com/spseol/STM8-binutils-GDB`, GPL-3.0-or-later):
  `opcodes/stm8-opc.c` opcode and addressing-mode encodings (`src/isa/stm8/exec.lisp`).

### Microchip PIC 14-bit (src/isa/pic)

- **[PICMID]** Microchip Technology Inc. *PICmicro Mid-Range MCU Family Reference Manual*
  (DS33023A, 1997). 14-bit Mid-Range instruction encodings and semantics, 4-bank file
  register space (`INDF`/`FSR`, `PCL`/`PCLATH`, `STATUS`, `INTCON`, `0x70..0x7F` common
  RAM), inverted borrow on `SUBWF`/`SUBLW`, and 8/16-level hardware stack (`src/isa/pic`).
- **[PICENH]** Microchip Technology Inc. *PIC16(L)F1826/27 Data Sheet*
  (DS41391 / Enhanced Mid-Range Architecture, DS41390). Enhanced 14-bit instructions
  (`LSLF`, `LSRF`, `ASRF`, `ADDWFC`, `SUBWFB`, `BRA`, `BRW`, `CALLW`, `MOVLB`, `MOVLP`,
  `RESET`) (`src/isa/pic`).

### Broadcom VideoCore IV (src/isa/videocore)

- **[VC4MAN]** Herman Hermitage et al. *VideoCore IV Programmers Manual*
  (`https://github.com/hermanhermitage/videocoreiv/wiki/VideoCore-IV-Programmers-Manual`,
  backed by Broadcom BCM21553/BCM2835 VPU ISA documentation): 16/32/48-bit
  variable-length little-endian scalar instruction encodings, 32 scalar registers
  (`r0..r15`, `gp=r24`, `sp=r25`, `lr=r26`, `tp=r29`, `sr=r30`, `pc=r31`), `p0..p31`,
  inverted-borrow condition codes, 57-op scalar ALU, `addcmpb<cc>`, and IEEE 754
  scalar FPU (`src/isa/videocore`).

### Vivante GCxxx Shader ISA (src/isa/vivante)

- **[ETNAVIV]** Laan, Wladimir J. van der / ilbers `etna_viv`
  (`https://github.com/ilbers/etna_viv`, MIT): `rnndb/isa.xml` and `doc/isa.md`
  defining the 128-bit (`4 x 32-bit`) Vivante GCxxx unified shader encoding, split
  7-bit opcode (`word0[5:0] | word2[16]<<6`), 3-bit data type, swizzle/neg/abs/amode/rgroup
  fields, condition codes, and upstream Mesa Etnaviv ISA semantics (`src/isa/vivante`).

### Intel IXP Network Processor (src/isa/ixp)

- **[IXP2400-PRM]** Intel Corporation. *Intel IXP2400 and IXP2800 Network Processors
  Programmer's Reference Manual*: Microengine v2 8-context architecture, dual-bank GPRs
  (128/bank, context-relative vs absolute), SRAM/DRAM transfer registers, Next-Neighbor
  ring, 640-word Local Memory, 16-entry CAM, hardware CRC, `alu_shf`, `immed`, `ld_field`,
  branches, and `ctx_arb` (`src/isa/ixp`; raw 40-bit encoding proprietary, refused as
  `:no-public-encoding`).
- **[IXP2800-HRM]** Intel Corporation. *Intel IXP2800 Network Processor Hardware
  Reference Manual*: 16 Microengine v2 units (`ixp2800`) vs 8 Microengine v2 units
  (`ixp2400`), Scratchpad/SRAM/DRAM memory controllers.
- **[IXP-CODING]** Johnson, Erik J. and Aaron R. Kunze. *IXP2400/2800 Programming: The
  Complete Microengine Coding Guide*. Intel Press: Microengine assembly mnemonics and
  programming model (`alu`, `alu_shf`, `immed`, `immed_w0`/`_w1`, `ld_field`, `br`,
  `br_bset`/`br_bclr`, `ctx_arb`).

### Erlang BEAM VM (src/isa/beam, src/isel/beam.lisp)

- **[ERLANG-OTP]** Ericsson AB. *Erlang/OTP* (`https://github.com/erlang/otp`, commit
  `ea8a153`, Apache-2.0): `lib/compiler/src/genop.tab` (`BEAM_FORMAT_NUMBER=0`, 193 generic
  BEAM opcodes), 256 `X` registers, `Y` stack frames (`allocate`/`deallocate`/`trim`), ERTS
  64-bit tagged term representation, arithmetic/bitwise ops, IEEE 754 `f*` ops, type/value
  guard branches, cons/tuple heap ops (`src/isa/beam`, host tiles in `src/isel/beam.lisp`).

### PowerVR Rogue USC (src/isa/rogue)

- **[MESA-PCO]** Mesa 3D / Imagination Technologies Ltd. *PowerVR Rogue Compiler (PCO)*
  (`https://gitlab.freedesktop.org/mesa/mesa`, `src/imagination/pco/`, MIT):
  `pco_isa.py`, `pco_ops.py`, `pco_const_imms.c`, and `pco_binary.c` defining Rogue USC
  register banks (`F_REGBANK`), special constants, instruction-group phases (`main`,
  `bitwise`, `control`, `backend`), condition predicates, and atomic/bitwise semantics
  (`src/isa/rogue`).

### .NET CIL (src/isa/cil, src/isel/cil.lisp)

- **[ECMA-335]** ECMA International. *Standard ECMA-335: Common Language Infrastructure
  (CLI)*, 6th Edition, June 2012 (Partition I Architecture and Partition III CIL
  Instruction Set): little-endian 1-byte and `0xFE`-prefixed 2-byte bytecode opcodes,
  evaluation stack transitions, arithmetic/overflow semantics, branches (`ShortInlineBrTarget`,
  `InlineBrTarget`, `switch`), indirect memory, arrays, objects/fields, and frame calls;
  crosschecked against .NET `System.Reflection.Emit.OpCodes` metadata (`src/isa/cil`,
  host stack tiles in `src/isel/cil.lisp`).

### Adapteva Epiphany (src/isa/epiphany, tools/isagen/epiphany.lisp)

- **[EPIPHANYARCH]** Adapteva, Inc. *Epiphany Architecture Reference*,
  Rev. 14.03.11, 2014. Architected state (64 unified 32-bit GPR/FPU
  registers `r0..r63`, four MMR special-register banks `core`/`dma`/`mem`/`mesh`,
  dual integer `AZ/AN/AC/AV/AVS` and FPU/IALU2 `BZ/BN/BV/BIS/BVS/BUS` flags in
  `STATUS`, `CONFIG.TRM` and `CONFIG.ARITHMODE`), mixed 16/32-bit instructions,
  post-modify and atomic `testset` loads/stores, `bitr`/`fext`/`fdep`/`lfsr`,
  conditional moves/branches, IEEE 754 single-precision FPU and IALU2 int32 mode
  (`src/isa/epiphany`).
- **[BINUTILS]** (above) gives `opcodes/epiphany-desc.c`, `opcodes/epiphany-opc.c`
  and `cpu/epiphany.cpu` (GPL-3.0-or-later): `tools/isagen/epiphany.lisp`
  generates `src/isa/epiphany/gen/opcodes.lisp` (200 canonical encodings).

### TI TMS320C6000 (src/isa/c6x, tools/isagen/c6x.lisp)

- **[TIC6X-CPU]** Texas Instruments. *TMS320C64x/C64x+ DSP CPU and Instruction
  Set Reference Guide* (SPRU732J, July 2010). Dual A/B register files, cross-path
  (`x`), side (`s`), predication (`creg`/`z`), 40-bit and 64-bit register pairs,
  12 `.D` addressing modes, saturating arithmetic, C64x/C64x+ packed SIMD and
  control registers (`src/isa/c6x`).
- **[TIC6X-C67]** Texas Instruments. *TMS320C67x/C67x+ DSP CPU and Instruction
  Set Reference Guide* (SPRU733A, November 2006) and *TMS320C674x DSP CPU and
  Instruction Set Reference Guide* (SPRUFE8B, July 2010). Single- and
  double-precision IEEE 754 floating-point instructions (`src/isa/c6x/fpu.lisp`).
- **[BINUTILS]** (above) gives `include/opcode/tic6x.h`,
  `include/opcode/tic6x-insn-formats.h`, `include/opcode/tic6x-opcode-table.h`
  and `include/opcode/tic6x-control-registers.h` (GPL-3.0-or-later):
  `tools/isagen/c6x.lisp` generates `src/isa/c6x/gen/opcodes.lisp` directly from
  these headers for `c62x`, `c64x`, `c64xp`, `c67x` and `c674x`.

### SPARC (src/isa/sparc, tools/isagen/sparc.lisp)

- **[SPARC8]** SPARC International, Inc. *The SPARC Architecture Manual*,
  Version 8, 1992. 32-bit big-endian RISC architecture: circular register
  windows (`CWP`, `PSR`, `WIM`, `TBR`, `SAVE`, `RESTORE`, `RETT`), `ICC`
  condition codes, delay-slot and annulled branches, `Y`-register multiply/divide
  and `MULScc`, tagged arithmetic, alternate-space (ASI) loads/stores,
  `LDSTUB`/`SWAP`, and IEEE 754 FPU (`src/isa/sparc`, model `sparcv8`).
- **[SPARC9]** Weaver, D. L., and Germond, T. (eds.), SPARC International, Inc.
  *The SPARC Architecture Manual*, Version 9, 1994. 64-bit extensions: `XCC`
  condition codes (`CCR`), `BPcc`/`BPr`/`FBPfcc` predicted branches, `MOVcc`,
  `MOVr`, `FMOVcc`, `FMOVr`, `POPC`, 64-bit shifts and `MULX`/`UDIVX`/`SDIVX`,
  `CANSAVE`/`CANRESTORE`/`CLEANWIN`/`OTHERWIN`/`WSTATE`, `RETURN`/`DONE`/`RETRY`,
  `RDPR`/`WRPR`, little-endian ASIs (`0x88`/`0x89`), `CASA`/`CASXA`, and
  32-double FPU with `fcc0..fcc3` (`src/isa/sparc`, model `sparcv9`).
- **[BINUTILS]** (above) gives `include/opcode/sparc.h` and `opcodes/sparc-opc.c`
  (GPL-3.0-or-later): `tools/isagen/sparc.lisp` parses both files to verify and
  generate `src/isa/sparc/gen/opcodes.lisp`.

### Loongson LoongArch (src/isa/loongarch, tools/isagen/loongarch.lisp)

- **[LAREF]** Loongson Technology Corporation Limited. *LoongArch Reference
  Manual, Volume 1: Basic Architecture*, Version 1.10, 2023. Architected state
  (32 GPRs with `r0` hardwired zero, 32 64-bit FPRs, 8 `fcc` condition flags,
  `FCSR0..3`, CSR and IOCSR spaces, `LLBCTL` reservation state, stable counter),
  LA32 and LA64 integer arithmetic, shifts/rotates, bit-string/reverse/bytepick,
  CRC32/CRC32C, bounds-checked memory, LL/SC, LAM/LAM_BH/LAMCAS atomics, and
  IEEE 754 single/double floating-point semantics (`src/isa/loongarch`).
- **[QEMU]** (above) gives `target/loongarch/insns.decode` and
  `target/loongarch/tcg/insn_trans/*.c.inc` (GPL-2.0-or-later):
  `tools/isagen/loongarch.lisp` generates `src/isa/loongarch/gen/opcodes.lisp`
  (1,723 encodings: 357 scalar + 1,366 LSX/LASX vector) from them.

### Tilera TILE-Gx / TILEPro (src/isa/tile, tools/isagen/tile.lisp)

- **[TILEISA]** Tilera Corporation. *TILE-Gx Instruction Set Architecture*
  (UG101, 2012) and *TILEPro Instruction Set Architecture* (UG101, 2010).
  Architected state (64 registers `r0..r63` with `r55` link register and
  `r63` hardwired zero, SPRs including `CMPEXCH_VALUE`), 64-bit little-endian
  VLIW bundles (`X0||X1` and `Y0||Y1||Y2`) with parallel pre-bundle reads and
  end-of-bundle commits, scalar/bitfield/CRC-32/complex ALU, `v1`/`v2`/`v4`
  SIMD, atomic RMW (`cmpexch*`, `exch*`, `fetchadd*`, `tns`), and hardware
  FP assist (`fsingle_*`, `fdouble_*`) (`src/isa/tile`).
- **[BINUTILS]** (above) gives `include/opcode/tilegx.h`,
  `opcodes/tilegx-opc.c`, `include/opcode/tilepro.h`, and
  `opcodes/tilepro-opc.c` (GPL-3.0-or-later): `tools/isagen/tile.lisp`
  generates `src/isa/tile/gen/tilegx.lisp` and `src/isa/tile/gen/tilepro.lisp`.

### TI MSP430 / MSP430X (src/isa/msp430, tools/isagen/msp430.lisp)

- **[MSP430UG]** Texas Instruments. *MSP430x5xx and MSP430x6xx Family User's
  Guide* (SLAU208Q, 2018) and *MSP430x2xx Family User's Guide* (SLAU144J,
  2013). Architected state (16 16-bit/20-bit registers `R0=PC`, `R1=SP`,
  `R2=SR/CG1`, `R3=CG2`, `R4..R15`), all 7 source and 2 destination addressing
  modes with constant generators, Format I/II/III instructions including packed
  BCD `DADD`, MSP430X extension-word repeats and `.A` 20-bit width, `MOVA`,
  `ADDA`, `SUBA`, `CMPA`, `CALLA`, `PUSHM`, `POPM`, `RRCM`/`RRAM`/`RLAM`/`RRUM`,
  and 20-bit `RETI` (`src/isa/msp430`).
- **[BINUTILS]** (above) gives `include/opcode/msp430-decode.h` and
  `opcodes/msp430-decode.opc` (GPL-3.0-or-later): `tools/isagen/msp430.lisp`
  generates `src/isa/msp430/gen/opcodes.lisp` from them.

### Synopsys ARC (src/isa/arc, tools/isagen/arc.lisp)

- **[ARCISA]** Synopsys, Inc. *ARCv2 ISA Programmer's Reference Manual*
  (5115-013, 2015) and *ARCompact Instruction Set Architecture Programmer's
  Reference*. Mixed 16-bit and 32-bit middle-endian instruction stream with
  32-bit `LIMM` extensions, 64 register indices (`r0..r31`, `ACCL`/`ACCH`
  `r58`/`r59`, `LP_COUNT` `r60`, `LIMM` `r62`, `PCL` `r63`), `STATUS32`
  flags (`Z`/`N`/`C`/`V`, `DE`, `L`, `DZ`, `IE`, `H`), conditional execution,
  delay slots, zero-overhead `LP` hardware loops, `AUX` registers (`LR`/`SR`),
  address writeback/scaling modes (`.a`/`.ab`/`.as`), `LLOCK`/`SCOND`/`EX`
  atomics, and saturating/MAC/divide arithmetic (`src/isa/arc`).
- **[BINUTILS]** (above) gives `opcodes/arc-tbl.h`, `opcodes/arc-opc.c`,
  `opcodes/arc-fxi.h` and `opcodes/arc-dis.c` (GPL-3.0-or-later):
  `tools/isagen/arc.lisp` generates `src/isa/arc/gen/opcodes.lisp` (1,678
  canonical scalar encodings across `arc700`, `arcem` and `archs`) from them.

### LatticeMico32 (src/isa/lm32, tools/isagen/lm32.lisp)

- **[LM32PRM]** Lattice Semiconductor Corporation. *LatticeMico32 Processor
  Reference Manual*, PM1004, Version 3.9, 2012. Architected state (32 32-bit
  GPRs with `r0` hardwired zero, `r26=gp`, `r27=fp`, `r28=sp`, `r29=ra`,
  `r30=ea`, `r31=ba`; 32 CSRs including `IE`/`IM`/`IP`/`CC`/`CFG`/`EBA`/`DEBA`),
  big-endian 32-bit encoding with zero branch delay slots, `ERET`/`BRET`
  interrupt-enable restoration, optional hardware multiplier, divider, barrel
  shifter, sign-extension and user instructions (`src/isa/lm32`).
- **[BINUTILS]** (above) gives `opcodes/lm32-desc.c` and `opcodes/lm32-opc.c`
  (GPL-3.0-or-later): `tools/isagen/lm32.lisp` generates
  `src/isa/lm32/gen/opcodes.lisp` (all 62 hardware encodings) from them.

### Andes NDS32 (src/isa/nds32, tools/isagen/nds32.lisp)

- **[ANDESTARV3]** Andes Technology Corporation. *AndeStar V3 Instruction Set
  Architecture (ISA) Specification*, Revision 1.6 (UM065), 2016. Architected
  state (32 general-purpose registers `$r0..$r31` with `$fp=$r28`, `$gp=$r29`,
  `$lp=$r30`, `$sp=$r31`, `d0`/`d1` 64-bit accumulators in USR space, PSW with
  `GIE`/`BE`/`OV`, SR/USR spaces, 32 single/double FPRs and `FPCSR`/`FPCFG`),
  mixed 16/32-bit big-endian instruction stream (bit 31 = 1 selects 16-bit),
  bi-endian data memory (`setend.l`/`setend.b`), base V3/V3M ALU, shift-ALU,
  Perf/Perf2 (`max`/`min`/`ave`/`abs`/`clip*`/`clz`/`clo`/`bset`/`bclr`/
  `btgl`/`btst`/`bse`/`bsp`/`pbsad*`), String (`ffb`/`ffbi`/`ffmism`/
  `flmism`/`ffzmism`), Saturating (`kadd*`/`ksub*`/`kdm*`/`khm*`/`kslraw*`),
  `lmw`/`smw`/`push25`/`pop25`, `llw`/`scw`, and IEEE 754 SP/DP FPU
  (`src/isa/nds32`).
- **[BINUTILS]** (above) gives `include/opcode/nds32.h`, `opcodes/nds32-asm.h`,
  `opcodes/nds32-asm.c`, `opcodes/nds32-opc.h` and `opcodes/nds32-dis.c`
  (GPL-3.0-or-later): `tools/isagen/nds32.lisp` generates
  `src/isa/nds32/gen/opcodes.lisp` (676 canonical encodings) from them.

### NEC V810 / VUE (src/isa/v810, tools/isagen/v810.lisp)

- **[V810UM]** NEC Corporation. *V810 32-Bit Microprocessor Architecture User's
  Manual*, Document No. U10082EJ (1995). Architected state (32 32-bit GPRs with
  `r0` hardwired zero, `r3=sp`, `r30=mul/div hi/rem`, `r31=lp`; 32 system
  registers `EIPC`, `EIPSW`, `FEPC`, `FEPSW`, `ECR`, `PSW`, `PIR`, `TKCW`,
  `CHCW`, `ADTRE`), mixed 16/32-bit little-endian instruction formats I–VII,
  12 bit-string operations (`SCH0BSU`..`NOTBSU`), `LD.*`/`ST.*`/`IN.*`/`OUT.*`,
  atomic `CAXI`, IEEE 754 single-precision FPU (`ADDF.S`, `SUBF.S`, `MULF.S`,
  `DIVF.S`, `CMPF.S`, `CVT.WS`, `CVT.SW`, `TRNC.SW`), and VUE extensions
  (`XB`, `XH`, `REV`, `MPYHW`) (`src/isa/v810`).
- **[MAME-V810]** MAME (`mame0274`, `cpmfile.json`, BSD-3-Clause):
  `src/devices/cpu/v810/v810dasm.cpp` and `src/devices/cpu/v810/v810.cpp`.
  `tools/isagen/v810.lisp` generates `src/isa/v810/gen/opcodes.lisp` (91
  encodings: 87 standard V810 + 4 VUE) directly from these files.

### NEC PC-FX (src/sys/pcfx)

- **[V810UM]** (above) Section 3.3 and Section 7.2: V810 reset state (`PSW.ID=1`,
  `ECR=FFF0h`, reset vector `FFFFFFF0h`), separate memory and I/O bus cycles
  (`M/IO#` low for `IN.*`/`OUT.*`), maskable external interrupt levels 0–15
  (`FFFFFE00h`–`FFFFFEF0h`, `PSW.I3..I0` mask, `EIPC`/`EIPSW`/`ECR` update),
  and `HALT` wake-on-interrupt (`src/isa/v810/bus.lisp`, `src/isa/v810/exec.lisp`).
- **[PCFX-TECH]** Alex Marshall (trap15) and David Shadoff. *PC-FX Hardware
  Reference / Tech Docs* (https://trap15.dev/ and `pcfxwiki`): 21.47727 MHz V810
  memory map (2 MiB Work RAM at `00000000h`, 32 KiB Internal Backup RAM at
  `E0000000h` write-gated by port `0C80h`, 1 MiB BIOS ROM at `FFF00000h`),
  I/O port map (FX-PAD `0000h`/`0040h`/`0080h`/`00C0h`, HuC6261 VCE
  `0300h`/`0304h`, dual HuC6270 VDCs `0400h`/`0404h` and `0500h`/`0504h`,
  HuC6272 KING `0600h`/`0604h`, HuC6271 RAINBOW `0700h`/`0704h`, HuC6230
  SoundBox `0800h`, ICU `0E00h`/`0E40h`/`0E80h`, Timer `0F00h`/`0F80h`/`0FC0h`),
  HuC6261 registers `00h`–`0Fh` (YUV844 512-entry palette, 7up palette offsets,
  layer priorities) and 7-source ICU priority mapping (`src/sys/pcfx`).
- **[HUC6270]** Hudson Soft / Charles MacDonald. *HuC6270 Video Display
  Controller Hardware Manual / PC Engine Video Hardware Reference*: register
  index `00h`–`13h` (`MAWR`, `MARR`, `VWR`/`VRR`, `CR`, `RCR`, `BXR`, `BYR`,
  `MWR`, `DCR`, `SOUR`, `DESR`, `LENR`, `DVSSR`), 8x8 4bpp planar BG tiles,
  64-entry SATB sprites, VRAM-to-VRAM and VRAM-to-SATB DMA (`src/sys/pcfx/vdc.lisp`).
- **[MEDNAFEN-PCFX]** Mednafen (`src/pcfx/{pcfx,huc6261,huc6270,king,interrupt,timer}.cpp`,
  GPL-2.0): HuC6261 YUV844-to-RGB888 conversion matrix, 15-cycle Timer prescaler
  (21.47727 MHz / 15 = 1.4318 MHz), and KING 512 KiB KRAM auto-increment addressing
  (`src/sys/pcfx/vdc.lisp`, `src/sys/pcfx/mem.lisp`).

### Apple iOS (src/sys/ios)

- **[MACHO-SPEC]** Apple Inc. *OS X ABI Mach-O File Format Reference* and
  `xnu` (`EXTERNAL_HEADERS/mach-o/loader.h`, `EXTERNAL_HEADERS/mach-o/fixup-chains.h`,
  tag `xnu-10002.1.13`, APSL-2.0): `mach_header_64` (`MH_MAGIC_64 = 0xFEEDFACF`,
  `CPU_TYPE_ARM64 = 0x0100000C`), `LC_SEGMENT_64` (`0x19`), `LC_SYMTAB` (`0x02`),
  `LC_UNIXTHREAD` (`0x05`, `ARM_THREAD_STATE64 = 6`), `LC_MAIN` (`0x80000028`),
  `LC_ENCRYPTION_INFO` (`0x21`) / `LC_ENCRYPTION_INFO_64` (`0x2C`), and
  `LC_DYLD_CHAINED_FIXUPS` (`0x80000034`: `dyld_chained_fixups_header`,
  `dyld_chained_starts_in_image`, `dyld_chained_starts_in_segment`,
  `DYLD_CHAINED_PTR_64` / `DYLD_CHAINED_PTR_64_OFFSET` / `DYLD_CHAINED_PTR_ARM64E*`
  rebase and bind chains) (`src/sys/ios/loader.lisp`).
- **[XNU-ARM64]** Apple Inc. `xnu` (`osfmk/arm64/sleh.c`, `osfmk/kern/syscall_sw.c`,
  tag `xnu-10002.1.13`, APSL-2.0) and `libpthread` (`private/tsd_private.h`, APSL-2.0):
  ARM64 `svc #0x80` trap dispatch (`int32_t x16` positive BSD / negative Mach),
  `PSTATE.C` carry-flag errno convention, ARM64 fast time traps
  `MACH_ARM_TRAP_ABSTIME` (`-3`) / `MACH_ARM_TRAP_CONTTIME` (`-4`), Mach traps
  `mach_reply_port` (`-26`), `thread_self_trap` (`-27`), `task_self_trap` (`-28`),
  `host_self_trap` (`-29`), `mach_timebase_info_trap` (`-89`, 24 MHz = 125/3 ns),
  Darwin TLS via `TPIDRRO_EL0` TSD slots, and `x18` platform register reservation
  (`src/sys/ios/darwin.lisp`, `src/sys/ios/sched.lisp`, `src/sys/ios/loop.lisp`).
- **[XNU-SYSCALLS]** Apple Inc. `xnu` (`bsd/kern/syscalls.master`, tag `xnu-10002.1.13`,
  APSL-2.0): Darwin BSD syscall numbers `exit` (1), `read` (3), `write` (4),
  `getpid` (20), `munmap` (73), `gettimeofday` (116), `mmap` (197),
  `bsdthread_register` (366), and `thread_selfid` (372) (`src/sys/ios/darwin.lisp`).

### Sunplus S+core (src/isa/score, tools/isagen/score.lisp)

- **[SCOREARCH]** Sunplus Technology Co., Ltd. *S+core7 Architecture Manual*
  and *S+core3 Architecture Manual*. Architected state (32 GPRs `r0..r31` with
  `r0` SP, `r2` BP, `r3` LR; 32 control registers `cr0..cr31` including `PSR`,
  `COND` (`C`/`V`/`Z`/`N`/`T`), `EPC`, `DEPC`, TLB registers; 32 special
  registers `sr0..sr31` including `CNT`, `LCR`, `SCR`; 64-bit Custom Engine
  accumulator `ceh`:`cel`; 3 coprocessor banks), P-bit variable-length framing
  (16/32-bit and 16+16 PCE parallel pairs on Score7; 16/32/48-bit on Score3),
  integer/saturating/bit-reverse/MAC DSP arithmetic, unaligned streaming
  (`lcb`/`lcw`/`lce`, `scb`/`scw`/`sce`), LL/SC (`alw`/`asw`) and TLB ops
  (`src/isa/score`).
- **[BINUTILS]** (above) gives `opcodes/score7-dis.c` and `opcodes/score-dis.c`
  (GPL-3.0-or-later): `tools/isagen/score.lisp` generates
  `src/isa/score/gen/opcodes.lisp` (512 canonical encodings: 424 on `score7`,
  387 on `score3`).

### Apollo Guidance Computer (src/isa/agc)

- **[M9]** H. Blair-Smith, *AGC4 Memo #9, Block II Instructions*, MIT
  Instrumentation Laboratory, 30 September 1965, revised 1 June 1967,
  https://www.ibiblio.org/apollo/Documents/agc4_memo9_rev_june1967.pdf
  (SHA-256 4b68174e1161396cc2c3719d6345131ffd3f4c93c2b4f2c70593a602f56247bf,
  read 2026-12-12; a scan with an OCR text layer; no licence stated). The
  word and the registers (p.3 to p.6, figures 1 to 3: the banks, the
  superbank, the editing registers), each instruction (p.3 to p.14), the
  implied-address codes (p.15 to p.21), RUPT and RESUME (p.21), GOJ (p.25),
  the pulses (p.31, p.32) and the table of order codes (p.34). The table and
  semantics of src/isa/agc/sem.lisp.
- **[M9PS]** H. Blair-Smith, *AgcPulsesAndSequences.txt*, the etext of
  [M9] pp.30-50, 2 October 2004,
  https://www.ibiblio.org/apollo/Documents/AgcPulsesAndSequences.txt
  (SHA-256 4d5194408fa3f64fc3e70338a482307b3e830b46a617ba80d8efc0c72098dc8b;
  no licence stated). The TC0, AUG0 and DIM0 sequences, MONEX, PONEX, RL's
  bits; its RSTRT "000400" is a typo for 004000 (the scan).
- **[E2052]** B. Savage and A. Drake, *AGC4 Basic Training Manual*, vol. I,
  E-2052, MIT Instrumentation Laboratory, January 1967,
  https://www.ibiblio.org/apollo/NARA-SW/E-2052.pdf (SHA-256
  a86365b67f0223b28bf038bdb29449f59f50a4b898ff4dfd67a0e93f838e8402). The
  16-bit overflow and its correction (1-17 to 1-19, 140000 + 140000), INDEX
  (1-26, 1-27, 1-30), DV (1-37), MSU (1-39), AUG (1-40). Its MP example
  (1-43) is wrong, and its TC 3/TC 4 (1-30) and channel 0/1 (1-34) are
  swapped: not used.
- **[AGCIS32]** *Apollo Guidance Computer Information Series, Issue 32:
  Block II Machine Instructions*, FR-2-132, Raytheon and MIT, 29 October
  1965, https://www.ibiblio.org/apollo/Documents/agcis_32_blk2_instructions.pdf
  (SHA-256 3564a1d89c49dcc0aaff56edd55980873a5d0c12dd66dbe9af408df30d9a5227).
  1 MCT (32-4), TS's overflow (32-75), DV by zero (32-112), two forms of
  one dividend (32-115), RXOR (32-257). Its table 32-2 swaps BZF and BZMF:
  [M9] is used.
- **[R393]** A. Hopkins, R. Alonso, H. Blair-Smith, *Logical Description
  for the Apollo Guidance Computer (AGC 4)*, R-393,
  https://www.ibiblio.org/apollo/klabs/history/history_docs/r-393.pdf
  (SHA-256 97cfca728aa5c6b2f548ff790450d0ae1d7d2c9e0866e6fdaf345cd47a0e6f61;
  date *(unverified)*). Block I, chapter 3: read for the choice on Block I
  only.
- **[VAGC-ALM]** Virtual AGC, *assembly_language_manual.html*, last
  modified 2026-07-10, https://www.ibiblio.org/apollo/assembly_language_manual.html
  (SHA-256 255043a27b6c4ad2fb6e711386a0c3f6acc5e39c9d7e43949b7b5b728ea828fa),
  CC0. The DV table (from the Block II self-check), CCS of +1 with an
  overflow, EDRUPT, the RUPT vectors 4000 + 4n.
- **[VAGC]** Virtual AGC, github.com/virtualagc/virtualagc commit
  `64b069088ee842b1852b6530ef4ce2d6e7e21cd4` (2026-12-10),
  yaAGC/agc_engine.c, GPL-2.0-or-later. Read for facts only: GOJAM clears
  the extracode switch, INHINT and the interrupt state. No code taken.

### CLIPPER (src/isa/clipper)

All from http://bitsavers.trailing-edge.com/components/fairchild/clipper/,
read 2026-12-12; no licence stated.

- **[DS100]** *CLIPPER C100 32-Bit Compute Engine, Data Sheet, Advance
  Information*, Intergraph Advanced Processor Division, December 1987,
  CLIPPER_C100_Data_Sheet_Dec87.pdf (SHA-256
  7eec516317a5646de76614773d628e7bf5c6648f94488c1903d47716c5409768). The
  registers, PSW and SSW (pp.10 to 12), the parcels (figure 12), the
  address modes (table 2), the instruction table (table 5, pp.28 to 31),
  the conditions (table 6), the traps and INTRAP (pp.32 to 37), the FP
  rules (pp.35, 36). The table of src/isa/clipper/sem.lisp.
- **[IS85]** *CLIPPER 32-Bit Microprocessor Module, Instruction Set,
  Advance Information*, Fairchild, October 1985,
  Clipper_Instruction_Set_Oct85.pdf (SHA-256
  a6d76d064d518541a09ec9894e23aeee0fdb6bba11f6823921a61d20376ed0bc; a scan
  with no text layer, read through OCR). One page for each instruction
  (chapter 2), appendix B (the formats), the worked examples of the tests.
- **[DS300]** *CLIPPER C300 32-Bit Compute Engine, Advance Information*,
  Intergraph, no date, CLIPPER_C300_32-Bit_Compute_Engine.pdf (SHA-256
  b6834cee78bf03d311792525ea0cb2f358f7e6af8040f3d9d6b3987d1ee28aab). The
  C300's table 5 (the same codes as the C100's), BIG, the alignment trap,
  the SSW's ID.
- **[CACM89]** W. Hollingsworth, H. Sachs, A. J. Smith, "The CLIPPER
  Processor: Instruction Set Architecture and Implementation", CACM 32(2),
  February 1989, pp.200 ff. (SHA-256
  9decdcb71fef2d5863b13b702aafab5172cbe19cae4d972495cf42dc11df277f). The
  C300's big-endian mode (p.202).
- **[MICRO91]** H. Sachs, H. McGhan, L. Hanson, N. Brookwood, "Design and
  Implementation Trade-offs in the Clipper C400 Architecture", IEEE Micro,
  June 1991 (SHA-256
  98520a0a86b7e689b2dc049dd61f90fbc674383d28dae7587eb4731fe0670a60). The
  C400: 16 FP registers, LOADD2, the delayed compare-and-branch, no
  encodings.
- **[C400S]** "The C400 Superscalar Superpipelined RISC Design", IEEE
  CH2961-1/91 p.247 (SHA-256
  505c7fcce35c60866f8b269eb125a122fffac1ed068f140068748e7783f9ea75). The
  C400, no encodings.
- **[MAME-CLIPPER]** MAME, github.com/mamedev/mame commit
  `55479d2b9976f4116860f10cd951eeeda89597f9` (2026-12-12),
  src/devices/cpu/clipper/{clipper.cpp, clipper.h, clipperd.cpp},
  BSD-3-Clause (Patrick Mackinlay). Read for facts where the manuals
  disagree: the operands of PUSHW, POPW and RET, SAVEUR's order, the
  accumulated FP flags. No code taken.

### Parallax Propeller (src/isa/prop1)

- **[P1MAN]** Parallax Inc., *Propeller Manual*, version 1.2 (2011,
  1.2.0-11.06.14-CWR), P8X32A-Web-PropellerManual-v1.2.pdf, through the
  Internet Archive (snapshot 20230520154838; parallax.com no longer serves
  it), SHA-256
  273327044e4f34897e38324c15ba3783800e05b5486289811ddfb136404242f8.
  Copyright Parallax, duplication for education only: a reference only
  (the maintainer's choice). No generator reads it, and no copy is kept,
  in git or in a cache. The facts: the Master Table (pp.254, 255), which
  src/isa/prop1/enc.lisp's rows agree with; the conditions (table 3-3), the cog's RAM and
  special registers (table 1-3), the hub (pp.21 to 30), each
  instruction's page (chapter 3).
- **[P1DS]** Parallax Inc., *Propeller P8X32A Datasheet*, rev. 1.4
  (14 June 2011), through the Internet Archive (snapshot
  20230520161004), SHA-256
  c160519a8012990485803a4af8f2be8dde8c155725478f152f7e658121638550.
  Facts only: the pipeline (4.x), the table of 6.4 (REV, the future
  opcodes 000100 to 000111).
- **[FLEXSPIN]** Total Spectrum Software, spin2cpp/flexspin v7.8.1,
  commit `2abc71f923b8a1d367ba3298b0b805292311e08e`,
  frontends/lexer.c (`instr_p1`), MIT. The base words: an independent
  check of the generated patterns (tests/isa/prop1/sem.lisp). No code
  taken.
- **[P2SHEET]** Parallax, *Parallax Propeller 2 Instructions v35 - Rev
  B/C Silicon* (a Google sheet, CSV export of 2026-12-12, SHA-256
  53fca2432530b327b5dab6a9758972d89079bc68bae860fc339a7f4ad7e4223f) and
  [P2DOC] *Parallax Propeller 2 Documentation 2021-05-18 v35* (text
  export, SHA-256
  5236f5c4bf7d524abc3e382cbe52b84d64c207ef7e40baa395aae7cc5e4bd8cd). No
  licence stated. Read for the refusal of the Propeller 2 only.

### Fairchild F8 (src/isa/f8)

- **[F3850DS]** Fairchild, *F3850 Central Processing Unit*, data sheet, March
  1982 (4027-028-A-23-022), as kept by bitsavers,
  http://bitsavers.trailing-edge.com/components/fairchild/f8/Fairchild_-_F3850_Central_Processing_Unit_datasheet_-_1982.pdf
  (SHA-256 1b427f614c03738210c954fa871edb30dbe6abb4c69aec85ce14229c7f96e458,
  read 2026-12-12; a scan with no text layer). Figures 2 to 4 (the ISAR, the
  scratchpad names), figure 7 and table 1 (the status bits), "Power on
  Detect", table 3 (every opcode: its cycles S and L, its status bits, the
  interrupt column, the function). The table of src/isa/f8/ops.lisp.
- **[F8GP77]** Fairchild, *F8 Guide to Programming*, 1977, as kept by
  bitsavers,
  http://bitsavers.trailing-edge.com/components/fairchild/f8/F8_Guide_To_Programming_1977.pdf
  (SHA-256 b56a5cbd9a2671ba2140cdb0e34acdbe000afa28e8a98ca7882b370e0285e141,
  read 2026-12-12; an OCR text layer). Chapter 2 (the 3851 and 3852, DC1),
  chapter 6 (each instruction, its worked examples, table 6-2 of the
  scratchpad operands, the branch tables 6-3 to 6-5), appendix D.

### Host: window systems (docs/window.md)

- **[XPROTO]** X Window System Protocol, X Consortium Standard, X Version 11,
  Release 7.7, Version 1.0 (R. W. Scheifler), `x11protocol.txt` from
  https://www.x.org/releases/X11R7.7/doc/xproto/ (SHA-256
  `043224b4528ece6ad6e66fd9b52a9fdaf64d532783b3423103d082a5a8201278`, read
  2026-12-09): the connection setup (the byte-order byte, the authorization
  name and data, the setup reply's fields, formats, screens, depths and
  visuals), the resource ids from base and mask, the requests' encodings
  (CreateWindow, ChangeWindowAttributes, DestroyWindow, MapWindow,
  ConfigureWindow, InternAtom, ChangeProperty, GetProperty, SendEvent,
  GrabPointer, UngrabPointer, SetInputFocus, GetInputFocus, CreatePixmap,
  FreePixmap, CreateGC, FreeGC, CopyArea, GetImage, CreateCursor,
  QueryExtension), the 32-byte events, errors and replies with their 16-bit
  sequence numbers, GenericEvent's length, the predefined atoms (ATOM 4,
  STRING 31, WINDOW 33, WM_NAME 39) and the events' fields (KeyPress,
  ButtonPress, MotionNotify, FocusIn/FocusOut and their NotifyGrab/NotifyUngrab
  modes, ConfigureNotify, PropertyNotify, ClientMessage, Map/UnmapNotify):
  xraw.c and winxraw.c. Also as libxcb 1.17.0 generates it, `include/xcb/xproto.h`
  (SHA-256 `6f45223c52dc24621e7b307b26d39e4d7c884dc08900be619361e076fcac40ec`).
  The authority file's record layout (family, address, number, name, data,
  each a 2-byte big-endian count) is libXau's, as xauth(1) writes it
  *(unverified against a document: read from the file the tests' xauth writes)*.
  Requests on one connection are processed in order, which is why a
  GetInputFocus reply after a CopyArea says the server has done the copy
  (winx11.c's segments).
- **[XCB]** libxcb 1.17.0, `include/xcb/xcb.h`
  (SHA-256 `70218365dcfd8b2e9202b145e9bafbaba042872eae046888680bf58c38cf30e6`)
  and `include/xcb/xcbext.h`
  (SHA-256 `b101d53f1bed75e659e7469f0b7a3eb213bf1cf228f821580c7020b8e70be647`),
  MIT licence: `xcb_poll_for_event` returns a queued event or NULL without
  reading the socket's blocking path; `xcb_poll_for_reply` takes a reply by
  sequence without waiting; requests return cookies, sent with no wait.
  Compared with Xlib 1.8.14 (libX11), whose XNextEvent copies into the
  caller's XEvent.
- **[ICCCM]** Inter-Client Communication Conventions Manual, version 2.0,
  X Consortium Standard: 4.2.8.1, WM_DELETE_WINDOW in WM_PROTOCOLS, the
  ClientMessage a window manager sends to ask a window to close.
- **[EWMH]** Extended Window Manager Hints, version 1.5 (freedesktop.org):
  _NET_SUPPORTING_WM_CHECK (a compliant window manager is running),
  _NET_WM_STATE with _NET_WM_STATE_FULLSCREEN and _NET_WM_STATE_HIDDEN, the
  _NET_WM_STATE client message to the root (action 0 remove, 1 add; source
  1 a normal application), _NET_WM_NAME in UTF8_STRING.
- **[PRESENT]** The Present Extension, Version 1.4, xorgproto 2025.1
  `presentproto.txt` (SHA-256
  `fe0f731420b5458efc4339dbea782046f1ace6ea4bece8a6e4dde363c0bddf65`) and
  `presentproto.h` / `presenttokens.h` (SHA-256 of presentproto.h
  `2a96502bcd195831be9f625275f3c83c3f02ea318721b2f3e9a49fc87e22fd5e`):
  PresentPixmap's 72-byte encoding (target-msc, divisor, remainder, options:
  Async), the target-msc rule (greater than the current: at it; else the next
  field), PresentSelectInput with an event id, CompleteNotify (kind, mode, UST,
  MSC) and IdleNotify (the pixmap) as GenericEvents; libxcb 1.17.0's
  `xcb/present.h` (SHA-256
  `67c7909705a210cd04966ca751599e1e6645b92bc614e5e8b6ecd5a69b4caab6`) and
  `xcb_register_for_special_xge` for x11_xcb. The tests' Xvfb has Present 1.2.
- **[DRI3PROTO]** The DRI3 Extension, Version 1.4, xorgproto 2025.1
  `dri3proto.txt` (SHA-256
  `be877b06ceb8a9255260920718767da07037e3a2705e08d6f29d1e2245190893`) and
  `dri3proto.h` (SHA-256
  `9c30e8b62204677c4eb1c2babeb776fede9a6b35966f5750ef9d6f55f92ce66b`):
  PixmapFromBuffers (opcode 7, DRI3 1.2: up to four planes' stride and
  offset, depth, bpp, the DRM modifier, the fds passed with the request),
  PixmapFromBuffer (opcode 2, 1.0), ImportSyncobj (1.4, not used yet).
- **[XI2PROTO]** The X Input Extension 2.x, `specs/XI2proto.txt` of
  xorgproto tag xorgproto-2025.1 (SHA-256
  `8b5b82041cddfcf31c5e15823ef5a8c4f80c71e41b5dd35e7d47476a5ae92f4b`), and
  `XI2proto.h` / `XI2.h` of xorgproto 2025.1 (SHA-256 of XI2proto.h
  `b419ceee6265f5e1b31ae4f09ad611c27dfc350be7daee0b16d9eb3fc69b62a5`):
  XIQueryVersion (47), XISelectEvents (46) with XIAllMasterDevices, the raw
  events (RawKeyPress 13 to RawMotion 17: detail, flags with XIKeyRepeat, the
  valuator mask and FP3232 values), "RawEvents are sent exclusively to all
  root windows" and regardless of the grab state. That an XI2 request before
  XIQueryVersion is refused (BadRequest) is the X server's behaviour
  *(unverified: not stated in the text)*; xraw always sends the version first.
- **[XFIXES]** The XFIXES Extension, Version 6.1, xorgproto 2025.1
  `fixesproto.txt` (SHA-256
  `3920d061a22f96b4a5733e4167a13104982964fe0ce3eee5cda0024a1254f1c4`): the
  version negotiated before any request ("behavior of the server is
  undefined otherwise"), HideCursor (29) and ShowCursor (30) of version 4.
- **[BIGREQ]** Big Requests Extension, X Version 11, Release 7.7, Version 2.0,
  `bigreq.txt` from https://www.x.org/releases/X11R7.7/doc/bigreqsproto/
  (SHA-256 `7d138ce4774e8b9a182370e1ff78241b9ef93a323ebf79e2d3da6ebde43b7885`):
  BigReqEnable, the maximum request length in its reply.
- **[XLIB-XCB]** libX11 1.8.14 `X11/Xlib-xcb.h` (SHA-256
  `8682b048aa73c7448845b90b92de2cda848c09348a9c9342b5fe7ea15d37152b`):
  XGetXCBConnection, XSetEventQueueOwner(XCBOwnsEventQueue).
- **[XKB-EVDEV]** xkeyboard-config 2.48, `keycodes/evdev` (SHA-256
  `5f48b3c4c5f6d7db41699bc1e7c714743508ee22fe2948640d3660b2c438d4f9`): the X
  keycodes of the evdev rules are the evdev codes + 8 (<ESC> 9, <LWIN> 133,
  <FK13> 191).
- **[EVDEV-CODES]** evdev-proto 5.8 (FreeBSD's copy of Linux's uapi),
  `linux/input-event-codes.h` (SHA-256
  `0fd497dfd9c6d2c20546dc6a9b1a1ac8ffa67d161a43b7f7c48504c83a5b7d46`): the
  KEY_* codes of hid/hidx11.c's table (each taken to its usage by [HID-UT]'s
  page 07h, the pairs as [KEYCODEMAPDB] lists them).
- **[XTEST]** libxcb 1.17.0 `xcb/xtest.h` (SHA-256
  `9864ef03fc9f77e5bcf737aefc98b446af1f1c27c540aedd8ef68cc49b9bfe3d`):
  FakeInput, the tests' keys and buttons (tests/window/input.c).
- **[VK-DMABUF]** Vulkan-Headers 1.4.360 `vulkan/vulkan_core.h` (SHA-256
  `eb573394fb407be7111731dc431f000206113c9cf649266edd73d1794f79623d`) and the
  Vulkan 1.4 specification's VK_KHR_external_memory_fd,
  VK_EXT_external_memory_dma_buf, VK_EXT_image_drm_format_modifier (the
  modifier list, VK_IMAGE_ASPECT_MEMORY_PLANE_0_BIT_EXT's layout,
  vkGetImageDrmFormatModifierPropertiesEXT), VK_KHR_external_semaphore_fd
  (SYNC_FD) and VK_QUEUE_FAMILY_FOREIGN_EXT: vulkan/vkdmabuf.c.
- **[MIT-SHM]** The MIT Shared Memory extension, X Version 11, Release 7.7,
  Version 1.0 of the document (protocol 1.2), `shm.txt` from
  https://www.x.org/releases/X11R7.7/doc/xextproto/ (SHA-256
  `b5d72ce0a69482c26071f8a0cd732e83ee71670779adfdf48668987d1361130e`):
  ShmAttach, ShmDetach, ShmCreatePixmap (a pixmap needs a writable attach: the
  server answers BadAccess on a read-only one, seen on Xvfb). Also as
  `include/xcb/shm.h` of libxcb 1.17.0 has it (SHA-256
  `a95ebf5a7d7c84951678b5fe7f48e4b8e9343901190a375a19bd3db69599da7a`):
  ShmAttach of a System V segment, ShmCreatePixmap (a pixmap whose pixels are
  the segment's, read by the server in place).
- **[RENDER]** The X Rendering Extension, version 0.11, `include/xcb/render.h`
  of libxcb 1.17.0 (SHA-256
  `e5f76a9183896af58921da80be3dbe6ac33ff549009f41e125fdadf57f418126`):
  SetPictureTransform (a 3x3 16.16 matrix from the destination's
  coordinates to the source's), SetPictureFilter "nearest", Composite with
  PictOpSrc.
- **[RANDR]** The X Resize, Rotate and Reflect Extension, version 1.6,
  `include/xcb/randr.h` of libxcb 1.17.0 (SHA-256
  `910646163feeb1695d6f2e0b5bc49fe9fe9d80f815064c2fb10059a56b6b6bfc`):
  GetScreenResourcesCurrent's modes (refresh = dot clock / (htotal x
  vtotal)), RRScreenChangeNotify.
- **[VK-WSI]** Vulkan 1.4 specification, chapter "Window System Integration
  (WSI)": VkSurfaceKHR, vkGetPhysicalDeviceSurfaceSupportKHR, the present
  modes FIFO / MAILBOX / IMMEDIATE; VK_KHR_xcb_surface spec version 6
  (`vulkan/vulkan_xcb.h` of Vulkan-Headers 1.4.360, SHA-256
  `3d49f5eb52090e72e1cf7cde545088225ac524a2ff1d1f35737e7d944474c1b7`).
- **[SDL3]** Simple DirectMedia Layer 3.4.16, zlib licence, as installed:
  `SDL3/SDL_video.h` (SHA-256
  `e4a25b506dfb5b0657edc264b7130cfea3bad0abc0265e280e046f9ec4dcaeaf`),
  `SDL3/SDL_events.h` (SHA-256
  `f7533694c727782eb41728e406745f5c7cf1daab7edbadbeb0b27ea7bddb844c`),
  `SDL3/SDL_render.h` (SHA-256
  `110376ab20590a303ea8430d2311d0a4f9dc18f8b59f0c5e520c4dcd624901bb`):
  SDL_AddEventWatch (called as an event is queued, on the pumping thread),
  SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED and the other window events with
  their SDL_GetTicksNS timestamps, SDL_LockTexture of a streaming texture,
  the offscreen video driver (SDL_VIDEODRIVER=offscreen).
- **[XVFB]** Xvfb from xorg-vfbserver 21.1.26 (X.Org server 21.1.26), the
  tests' X server: `-auth`, `-nolisten tcp`, `-screen 0 WxHxD`; no window
  manager, so _NET_SUPPORTING_WM_CHECK is absent.
- **[VBE3]** VESA. *VESA BIOS EXTENSION (VBE) Core Functions Standard*,
  Version 3.0, 16 September 1998: function 4F00h (the controller's
  information, VbeVersion, the mode list), 4F01h (ModeAttributes bit 0
  supported, bit 4 graphics, bit 7 a linear framebuffer; MemoryModel 6
  direct colour; BitsPerPixel; PhysBasePtr, VBE 2.0+; LinBytesPerScanLine,
  VBE 3.0), 4F02h with bit 14 (the linear framebuffer) and bit 15 (memory
  not cleared), 4F05h (the banked window, VBE 1.2), 4F07h (the display
  start, with bit 7 at the vertical retrace). The DOS loader's X_VBE and
  tools/ctil/resolute/dos/dosscr.c.
- **[BOCHSVBE]** The LGPL VGABios ("Bochs VGABios (PCI)", (C) 2002-2026 the
  LGPL VGABios developers Team, https://www.nongnu.org/vgabios), as 86Box's
  `roms/video/bochs/VGABIOS-lgpl-latest.bin` (SHA-256
  `157ee2e631c429114e48a8051c029ee79f1dc5adae59dd18178a6c6673c7cf37`),
  with 86Box commit `3434f88d393f158cfb7026b5d301efdf0fdc3427`'s
  `src/video/vid_bochs_vbe.c` (the `bochs_svga` card): VBE 2.0 with linear
  framebuffer modes of 15, 16, 24 and 32 bpp. The dos_vbe tests' card.
- **[W32-MSG]** Microsoft Learn, "About Messages and Message Queues" (Win32,
  retrieved 2026-12-09): a window's messages go to the queue of the thread
  that made it; GetMessage waits for one, PeekMessage does not, and a
  thread's queue is made at its first call of a USER function;
  PostThreadMessage posts to a thread's queue with no window. Checked
  against wine 11.18's `include/wine/windows/winuser.h` (SHA-256
  `d7aff226e63646dc83f1437241805a53836929b80658b2315ee5b40fc65424fd`).
- **[W32-SIZEMOVE]** Microsoft Learn, "WM_ENTERSIZEMOVE message" and
  "WM_SYSCOMMAND message" (Win32, retrieved 2026-12-09): DefWindowProc's
  SC_MOVE and SC_SIZE run a modal loop of their own until the move or the
  size ends (WM_EXITSIZEMOVE); the thread's own loop gets no message
  meanwhile.
- **[W32-DIB]** Microsoft Learn, "CreateDIBSection function (wingdi.h)" and
  "GdiFlush function" (Win32, retrieved 2026-12-09): a DIB section's bits
  are the program's to write; a negative biHeight is a top-down bitmap; a
  32-bit BI_RGB pixel is B G R and an unused byte; rows are DWORD-aligned;
  GdiFlush before the program touches bits the GDI may still draw into.
  wine 11.18's `include/wine/windows/wingdi.h` (SHA-256
  `7b2ef011171769457253034c9e209fa37445b3e19b5decb91e15ee564ddaa59c`).
- **[W32-DWM]** Microsoft Learn, "DwmFlush function (dwmapi.h)" (Win32,
  retrieved 2026-12-09): returns after the compositor's next present. wine
  11.18's `include/wine/windows/dwmapi.h` (SHA-256
  `784f50c098765f74fe0bf871ccd8edeb9bee84c0de67d1b6d0a7ade605010fa3`).
- **[W32-SPI]** Microsoft Learn, "SystemParametersInfoW function" (Win32,
  retrieved 2026-12-09): SPI_GETWORKAREA, the primary display's area less
  the task bar.
- **[W32-9X]** Windows 98 Second Edition 4.10.2222 (98lite) on a Dell
  Latitude D600 (Pentium M), measured 2026-12-14 with tests/win32/impchk.c,
  tests/win32/w9xtest.c and probes of the same calls: its KERNEL32.DLL and
  MSVCRT.DLL export none of AcquireSRWLockExclusive, ReleaseSRWLockExclusive,
  SleepConditionVariableCS, SleepConditionVariableSRW, WakeConditionVariable,
  WakeAllConditionVariable, InitOnceExecuteOnce, AddVectoredExceptionHandler,
  GetFileSizeEx and `_putenv_s`; CreateFileW returns NULL with error 120
  (ERROR_CALL_NOT_IMPLEMENTED) and msvcrt's `_wfopen` fails; USER32.DLL's
  RegisterClassExW and CreateWindowExW return 0 with error 120, and its
  MonitorFromWindow and GetMonitorInfoA (MONITORINFO and MONITORINFOEXA,
  the device `\\.\Display1`) answer; ReadFile and
  WriteFile of a file with an OVERLAPPED fail with error 87
  (ERROR_INVALID_PARAMETER); MultiByteToWideChar with CP_UTF8 and
  MB_ERR_INVALID_CHARS fails with error 1004 (ERROR_INVALID_FLAGS), and with
  no flag drops a byte that is not UTF-8 and says nothing; WideCharToMultiByte
  to CP_ACP sets its used-default flag for a character the code page has not;
  SetUnhandledExceptionFilter's filter sees an access violation of a thread
  that CreateThread made, and EXCEPTION_CONTINUE_EXECUTION continues it;
  SSE2 runs; a reserve of 1536 MiB is taken; QueryPerformanceFrequency is
  1193180 Hz. CreateThread with no place for the thread's id (lpThreadId
  NULL) fails with error 87 (ERROR_INVALID_PARAMETER) at every stack size
  from 0 to 32 MiB, and with one succeeds at each (`w9xtest`'s `thread`).
  A process's space (VirtualQuery, and a reserve of each 256 MiB region at
  its own address): the application space 00400000h to 7FFFFFFFh; regions
  1 to 6, 9 and A free whole; 7 used from 78000000h (msvcrt.dll); 8 and B
  used in part; C to F refused (error 487, ERROR_INVALID_ADDRESS). A
  reservation at 90000000h stays after the process that made it has ended,
  and another process's VirtualFree releases it.
- **[W32-KEYMSG]** Microsoft Learn, "Keyboard Input Overview" (Win32,
  updated 2026-07-08, retrieved 2026-12-14), "Keystroke Message Flags":
  lParam's low word the repeat count; the high word's low byte the scan
  code, KF_EXTENDED (bit 24) the E0h prefix, KF_ALTDOWN (29), KF_REPEAT
  (30, the previous state: 1 for an automatic repeat and every key up),
  KF_UP (31). "The Num Lock key has a separate scan code from the Pause key
  (which uses the same scan code without the extended-key flag)"; the scan
  code table gives both as 0045h "as seen in legacy keyboard messages",
  Num Lock also as E045h.
- **[W32-JOY]** Microsoft Learn, "joyGetPosEx function (joystickapi.h)" and
  "JOYINFOEX structure" (Win32, updated 2024-02-22, retrieved 2026-12-14):
  JOY_RETURNALL every JOY_RETURN flag but JOY_RETURNRAWDATA; dwPOV 0 to
  35900, hundredths of a degree, JOY_POVCENTERED (-1) no angle;
  JOYERR_UNPLUGGED when the joystick is not connected. The page names
  Windows 2000 as the oldest client; Windows 98 SE's WINMM.DLL exports
  joyGetPosEx and joyGetDevCapsA (tests/win32/impchk.c, 2026-12-14).
- **[W32-RAW]** Microsoft Learn, "Raw Input", "RAWINPUTDEVICE structure",
  "RAWKEYBOARD structure", "RAWMOUSE structure" and "WM_INPUT message"
  (Win32, retrieved 2026-12-09): RegisterRawInputDevices (usage page 01h,
  usage 06h keyboard, 02h mouse; RIDEV_INPUTSINK: input when not in the
  foreground; RIDEV_NOLEGACY: no legacy messages), GetRawInputData,
  MakeCode a set-1 scan code with RI_KEY_E0 / RI_KEY_E1 / RI_KEY_BREAK,
  usButtonFlags; DefWindowProc must see WM_INPUT to free its data.
- **[VK-WIN32]** VK_KHR_win32_surface spec version 6, `vulkan/vulkan_win32.h`
  of Vulkan-Headers 1.4.360 (SHA-256
  `72f0b6de71287d3b04d12235e4f2fef8f343126f85be4963c516d31d5bb4c099`):
  vkCreateWin32SurfaceKHR with the HINSTANCE and HWND. The present modes and
  the acquire's timeout (0: VK_NOT_READY when no image is free) are
  [VK-WSI]'s, Vulkan 1.4.360.

- **[WAYLAND]** The Wayland protocol, wayland 1.26.0: `protocol/wayland.xml`
  as installed (`/usr/share/wayland/wayland.xml`, SHA-256
  `cc860987e54f8d85c940e97fa1270c69b6e4ad31fbcf5a7f00107ce1157f5e07`,
  read 2026-12-09), and the book's "Wire Format" chapter of the same
  release (MIT) *(unverified: from memory, not read for this; the
  test's own server in tests/window/wayland.c shares the reading, so it
  does not prove it)*: a message's header (the object id, then the size in
  bytes in the high 16 bits and the opcode in the low 16), the argument
  encodings (32-bit words in the host's order, a string's length with its
  0 then its bytes padded to 32 bits, an array likewise, fixed 24.8), fds
  out of band as SCM_RIGHTS, object 1 the wl_display, the client's ids
  from 2; the interfaces wl_display, wl_registry, wl_callback,
  wl_compositor, wl_shm (format xrgb8888 = 1), wl_shm_pool, wl_buffer,
  wl_surface (damage_buffer from version 4), wl_output (mode's flag
  current = 1). The opcodes are positions in the XML, checked by
  `window_wayland_proto`. The environment (WAYLAND_SOCKET, then
  WAYLAND_DISPLAY in XDG_RUNTIME_DIR, "wayland-0" by default) is
  libwayland-client's `wl_display_connect` of the same release
  *(unverified: from memory of its behaviour, not read for this)*.
  Used by tools/ctil/resolute/window/wlraw.c and winwlraw.c.
- **[XDGSHELL]** xdg-shell, stable, wayland-protocols 1.50:
  `stable/xdg-shell/xdg-shell.xml` (SHA-256
  `8cd3980d0783e1f55d12901ac51533204af71487cc4dc69ee00bb7096647d9de`, MIT,
  read 2026-12-09): xdg_wm_base (get_xdg_surface, ping and pong),
  xdg_surface (get_toplevel, configure and ack_configure; no buffer before
  the first configure is acknowledged), xdg_toplevel (set_title,
  set_app_id, set_fullscreen, unset_fullscreen, configure with its states
  array: fullscreen 2, activated 4; a size of 0 the client's; close).
- **[PRESTIME]** presentation-time, stable, wayland-protocols 1.50:
  `stable/presentation-time/presentation-time.xml` (SHA-256
  `0a9e4ee351aada90af9d165a540b86ad9d85f740ce87cf8c26490dd1ae701b5f`, MIT,
  read 2026-12-09): wp_presentation (clock_id, feedback),
  wp_presentation_feedback (sync_output, presented: tv_sec_hi, tv_sec_lo,
  tv_nsec, refresh, seq_hi, seq_lo, flags; discarded; the object gone
  after presented or discarded).
- **[VIEWPORTER]** viewporter, stable, wayland-protocols 1.50:
  `stable/viewporter/viewporter.xml` (SHA-256
  `dcb12279a03746301fe490aaed4b38a403485a925abfce2ccfceb644e104fe71`, MIT,
  read 2026-12-09): wp_viewporter.get_viewport, wp_viewport
  set_destination (-1, -1 unsets it).
- **[LINUXDMABUF]** linux-dmabuf, stable, version 5 in the file,
  wayland-protocols 1.50: `stable/linux-dmabuf/linux-dmabuf-v1.xml`
  (SHA-256 `d4feffb8c0a3dbdecfff141f4d65d88d91ff2b022cb343c988b73e3c358d9a76`,
  MIT, read 2026-12-09): zwp_linux_dmabuf_v1 (create_params,
  get_default_feedback from version 4), zwp_linux_buffer_params_v1 (add:
  fd, plane, offset, stride, modifier_hi, modifier_lo; create, answered by
  created or failed with no protocol error; create_immed),
  zwp_linux_dmabuf_feedback_v1 (format_table: an fd and its size, entries
  of 16 bytes: format u32, 4 bytes of padding, modifier u64; main_device and
  tranche_target_device: a dev_t in an array; tranche_formats: an array of
  u16 indices into the table; tranche_flags, scanout = 1; tranche_done;
  done).
- **[TEARING]** tearing-control, staging, wayland-protocols 1.50:
  `staging/tearing-control/tearing-control-v1.xml` (SHA-256
  `846895b4a90ba1ddd75673cefc596480beef318f1694ec7dbca0fec54bb27043`, MIT,
  read 2026-12-09): wp_tearing_control_manager_v1.get_tearing_control,
  wp_tearing_control_v1.set_presentation_hint (vsync 0, async 1), a hint
  that is double-buffered state of the surface.
- **[WLFIFO]** fifo, staging, wayland-protocols 1.50:
  `staging/fifo/fifo-v1.xml` (SHA-256
  `0b6c31dfe6bca19b712745c9de7a4a398558cfa1087b1938e96fd3b10ffc1069`, MIT,
  read 2026-12-09): wp_fifo_manager_v1.get_fifo, wp_fifo_v1 (set_barrier,
  wait_barrier: a commit with wait_barrier is not applied before the
  barrier that the commit before it set is cleared, at the next refresh).
- **[COMMITTIMING]** commit-timing, staging, wayland-protocols 1.50:
  `staging/commit-timing/commit-timing-v1.xml` (SHA-256
  `ff3fcf31d13d44bad756a50fda663a43008bacbbd2bf8cba3a1bf5ffe7f54172`, MIT,
  read 2026-12-09): wp_commit_timing_manager_v1.get_timer,
  wp_commit_timer_v1.set_timestamp (tv_sec_hi, tv_sec_lo, tv_nsec, in the
  clock of wp_presentation: the commit not applied before that time).
- **[WLSYNCOBJ]** linux-drm-syncobj, staging, wayland-protocols 1.50:
  `staging/linux-drm-syncobj/linux-drm-syncobj-v1.xml` (SHA-256
  `5ede41a56eced6aa635caa7ab2996066bff9fd211620dbf9f73aafab740bec71`, MIT,
  read 2026-12-09): wp_linux_drm_syncobj_manager_v1 (get_surface,
  import_timeline: an fd of a DRM timeline syncobj),
  wp_linux_drm_syncobj_surface_v1 (set_acquire_point, set_release_point:
  timeline, point_hi, point_lo; a wl_shm buffer on such a surface with
  points is a protocol error), wp_linux_drm_syncobj_timeline_v1.destroy.
- **[DRMLEASE]** drm-lease, staging, wayland-protocols 1.50:
  `staging/drm-lease/drm-lease-v1.xml` (SHA-256
  `18f325e92285473eca0567ea1038abb16849b8638b36e458ff551f3ca68ef80c`, MIT,
  read 2026-12-09): the opcodes of wp_drm_lease_device_v1 and its
  connectors and requests, declared in wlraw.c; and what wayland_lease
  (winlease.c) follows: the drm_fd event first (a non-master fd), then
  each connector (name, description, connector_id, done) and the
  device's done; create_lease_request, request_connector, submit (which
  destroys the request); lease_fd, or finished when the lease is refused
  or ends; destroying the lease gives the connector back.
- **[UDMABUF]** Linux 7.1 (`linux-api-headers 1:7.1-1`),
  `include/uapi/linux/udmabuf.h` (SHA-256
  `de136b289f9062c478853912b3ad409ef5e4bd4c62b6cda79a55e8bec5dcf602`,
  GPL-2.0 WITH Linux-syscall-note, read 2026-12-09): UDMABUF_CREATE on
  /dev/udmabuf, struct udmabuf_create (memfd, flags with
  UDMABUF_FLAGS_CLOEXEC, offset, size), which gives a dma-buf fd of the
  memfd's pages. The memfd must be sealed against shrinking (F_SEAL_SHRINK)
  and offset and size must be page-aligned *(unverified: from memory of
  drivers/dma-buf/udmabuf.c, not read for this)*.
- **[DMABUFUAPI]** Linux 7.1 (`linux-api-headers 1:7.1-1`),
  `include/uapi/linux/dma-buf.h` (SHA-256
  `01b82c25b8b8b5d287422010374e6f84082795af8d0a53d760aabda938681dd3`,
  GPL-2.0 WITH Linux-syscall-note, read 2026-12-09): DMA_BUF_IOCTL_SYNC
  (struct dma_buf_sync: DMA_BUF_SYNC_START or END with READ, WRITE or RW),
  DMA_BUF_IOCTL_IMPORT_SYNC_FILE (struct dma_buf_import_sync_file: flags,
  fd: the fence added to the buffer's reservation, which implicit sync
  waits for).
- **[DRMSYNCOBJ]** Linux 7.1 (`linux-api-headers 1:7.1-1`),
  `include/uapi/drm/drm.h` (SHA-256
  `f9eadbfa0f9e1aeacc27f5c931ca3bd7b46974dbad817cd02fe601ccb5cdf08d`, MIT,
  read 2026-12-09): DRM_CAP_SYNCOBJ_TIMELINE, DRM_IOCTL_SYNCOBJ_CREATE
  (DRM_SYNCOBJ_CREATE_SIGNALED), _DESTROY, _HANDLE_TO_FD
  (DRM_SYNCOBJ_HANDLE_TO_FD_FLAGS_EXPORT_SYNC_FILE), _FD_TO_HANDLE
  (DRM_SYNCOBJ_FD_TO_HANDLE_FLAGS_IMPORT_SYNC_FILE), _TRANSFER (a binary
  syncobj's fence onto a timeline's point), _QUERY (a timeline's last
  signalled point), _TIMELINE_SIGNAL, _EVENTFD (struct drm_syncobj_eventfd:
  handle, flags 0 to wait for the point to be signalled, point, an
  existing eventfd).
- **[DRMFOURCC]** Linux 7.1 (`linux-api-headers 1:7.1-1`),
  `include/uapi/drm/drm_fourcc.h` (SHA-256
  `0ef14e85492d033f1f603b084c4700ac10edee4142a1590e2ef5325d999e7d52`, MIT,
  read 2026-12-09): DRM_FORMAT_XRGB8888 = fourcc 'X' 'R' '2' '4'
  (0x34325258), x:R:G:B 8:8:8:8 little endian, so B G R X in memory;
  DRM_FORMAT_BGRX8888 = fourcc 'B' 'X' '2' '4' (0x34325842), B:G:R:x
  8:8:8:8 little endian, so X R G B in memory; DRM_FORMAT_MOD_LINEAR = 0.
- **[LNXFCNTL]** Linux 7.1 (`linux-api-headers 1:7.1-1`),
  `include/uapi/linux/fcntl.h` (SHA-256
  `97a6f7544099b95d90b217acd59ec32301ef9f950d12532deed07eea50ab2356`,
  GPL-2.0 WITH Linux-syscall-note, read 2026-12-09): F_ADD_SEALS =
  F_LINUX_SPECIFIC_BASE + 9 (the base 1024 in
  `include/uapi/asm-generic/fcntl.h`), F_SEAL_SHRINK = 2; and
  `include/uapi/linux/memfd.h`: MFD_CLOEXEC 1, MFD_ALLOW_SEALING 2.

### Media: codecs and video engines (src/lib/mediafmt, docs/media.md)

The syntax tables of src/lib/mediafmt are transcribed from these by clause; each description's fields are held
to FFmpeg's reading of the same streams (tests/media/fmt.c), which is how a transcription error would show.

- **[H264]** ITU-T. *H.264: Advanced video coding for generic audiovisual
  services*, H.264 (06/2026), the edition in force on itu.int when checked
  (2026-12-09; H.264 (08/2024) superseded) = ISO/IEC 14496-10. Cited by
  clause: 7.3.1 (NAL unit), 7.4.1 (emulation prevention), 7.3.2.1.1 and
  7.3.2.1.1.1 (SPS, scaling lists), 7.3.2.2 (PPS), 7.3.2.11 (RBSP trailing
  bits), 7.4.2.1.1 and Table 6-1 (inferred values, cropping, SubWidthC and
  SubHeightC), 9.1 and 9.1.1 (Exp-Golomb), Annex B.1.1 and B.2 (byte
  stream), Annex E.1.1, E.1.2, E.2.1 (VUI, HRD), Table 7-1 (NAL unit types):
  src/lib/mediafmt/h264.lisp. *(The clause text transcribed from memory of
  the syntax tables, unchanged in these clauses since the 2005 editions; not
  re-read against the 06/2026 text.)* The ISO/IEC 14496-10 edition is
  *unverified* (iso.org refuses automated reads). The i915 MFX back end
  (tools/ctil/resolute/media/medmfx.c) cites 7.3.3, 7.3.3.1, 7.3.3.2, 7.3.3.3
  (the slice header, the list modification, the weight table, the marking),
  7.4.2.1.1 and 7.4.2.2 with Table 7-2 (the scaling list fall-back rules A and
  B), Tables 7-3 and 7-4 (the default lists), 8.5.6 (the zig-zag scans), 8.2.1
  (picture order counts), 8.2.4 (reference lists), 8.2.5 (reference marking)
  and C.4.5.3 (output order) *(from memory, not re-read)*; media_mfx holds
  what follows from them to libavcodec's decode.
- **[H273]** ITU-T. *H.273: Coding-independent code points for video signal
  type identification*, H.273 (07/2024), in force (checked on itu.int
  2026-12-09): the chroma sample locations, ranges and matrices the media
  state names (tools/ctil/resolute/media/media.h).
- **[T81]** ITU-T. *T.81: Information technology - Digital compression and
  coding of continuous-tone still images - Requirements and guidelines*,
  T.81 (09/92) = ISO/IEC 10918-1, with Corrigendum 1 (01/04) (checked on
  itu.int 2026-12-09). Annex B: B.1.1.1-B.1.1.5 (markers, segments, fill
  bytes, stuffing), Table B.1 (the marker codes), B.2.2 (frame header),
  B.2.3 (scan header), B.2.4.1 (DQT), B.2.4.2 (DHT), B.2.4.4 (DRI), A.3.6
  and Figure A.6 (the zig-zag order); F.1.2, F.1.4 (the entropy-coded data,
  not described yet): src/lib/mediafmt/jpeg.lisp. A.3.3 (the IDCT, a formula
  with no integer steps: decoders may round apart, media_mfx_jpeg). *(Clause
  text from memory, not re-read.)*
- **[JFIF]** Eric Hamilton, C-Cube Microsystems. *JPEG File Interchange
  Format*, version 1.02, 1 September 1992 (later ITU-T T.871): the APP0
  segment's fields. *(unverified: from memory)*
- **[MPA1]** ISO/IEC 11172-3:1993, *Coding of moving pictures and associated
  audio for digital storage media at up to about 1,5 Mbit/s - Part 3:
  Audio*: 2.4.1.3 (header), 2.4.1.4 (error check), 2.4.1.7 (layer III side
  information), 2.4.2.3 (the header's semantics and tables), 2.4.3.1 (the
  frame's length in slots): src/lib/mediafmt/mpa.lisp. *(Edition and clause
  text unverified: iso.org refuses automated reads; from memory.)*
- **[MPA2]** ISO/IEC 13818-3, *Generic coding of moving pictures and
  associated audio information - Part 3: Audio* (the lower sampling
  frequencies, one granule a layer III frame). *(Edition unverified.)*
- **[AAC2]** ISO/IEC 13818-7, *Generic coding of moving pictures and
  associated audio information - Part 7: Advanced Audio Coding (AAC)*, 6.2
  (ADTS: adts_fixed_header, adts_variable_header). *(Edition unverified.)*
- **[AAC4]** ISO/IEC 14496-3, *Coding of audio-visual objects - Part 3:
  Audio*, 1.6.2.1 (AudioSpecificConfig), 1.6.3.4 (Table 1.18,
  samplingFrequencyIndex), 1.A.2.2 (ADTS), 4.4.1 (GASpecificConfig):
  src/lib/mediafmt/aac.lisp. *(Edition unverified.)*
- [FFMPEG] (above, the Vita's) for the ATRAC formats, which have no public
  specification: `libavcodec/atrac3.c` (atrac3_decode_init's WAVE
  extradata, decode_channel_sound_unit's id 28h), `atrac3plusdec.c` and
  `atrac3plus.h` (the channel unit types), `atrac9dec.c` (the configuration
  word) and `atrac9tab.h` (its rates, frame sizes, block layouts): facts
  only, src/lib/mediafmt/atrac.lisp; `mpegaudiodecheader.c` for MPEG 2.5.
  FFmpeg 9.0.2's decoders are also the benchmark's baseline ([MEDIABENCH]).
- **[XMA2SHIM]** Blackwall, the maintainer's experimental Xbox Series X|S
  title runner (GPL-3.0-or-later), commit 1a05e0f (the last commit to
  src/shims/xma2_decoder.cpp): the files src/shims/xma2_decoder.cpp,
  xma2_decoder.h and xma2_tables.h, read for facts only (the packet header,
  the frame length and bit order, the tile header, the scale factors, the
  coefficient and vector code tables, the inverse transform and its
  constants, the overlap, the 16-bit rounding). xma2_avx2.* is not used: the
  decoder is scalar. No public XMA2 document was consulted, so the family
  name (WMA Pro), the packet layout and the code tables are the shim's
  claims, *unverified* against hardware, a real stream or a reference
  decoder. Used by src/lib/mediafmt/xma2.lisp: its structure follows the
  shim's functions step by step (the names are in its header), and its
  tables are the shim's values as data. Whether that port with citation
  is acceptable under the facts-only rule is the maintainer's decision
  (the shim is GPL-3.0-or-later, which is compatible with this tree).
- **[INTELPRM]** Intel Corporation. *Intel Open Source HD Graphics, Intel
  Iris Graphics, and Intel Iris Pro Graphics Programmer's Reference
  Manual* for Kaby Lake (and Coffee Lake, the same gen 9.5 media),
  "Volume 2a: Command Reference: Instructions" and "Volume 8: Media VDBOX"
  (IHD-OS-KBL-Vol 2a, IHD-OS-KBL-Vol 8): the MFX, MFD, HCP and VDENC
  commands' semantics, for the i915 MFX back end (docs/media.md, "The i915
  MFX back end"). *(Titles and document numbers unverified: from memory;
  not read for the back end's H.264, whose facts are [MESAINTEL]'s and
  [IVAAPI]'s and held by media_mfx; its JPEG read the Kaby Lake volumes 2a and
  8, [KBLPRM2A] and [KBLPRM8].)* The commands' layouts are [MESAINTEL]'s genxml
  (src/isa/i915/gen/cmds.lisp), but for the two JPEG commands
  src/isa/i915/mfx.lisp takes from [KBLPRM2A].
- **[MESAANV]** The Mesa project, *Mesa 26.3.1* ([MESAINTEL]'s tarball): its
  Vulkan driver's H.264 decode for gen 12, read for the same commands on gen
  9 (src/isa/i915/mfx.lisp, tools/ctil/resolute/media/medmfx.c):
  `src/intel/vulkan/genX_cmd_video.c` (SHA-256
  `ca184b58afe3f8138b99a896deaf3b01f01f6c288ccc7529c7a4fe1db1cca314`;
  `anv_h264_decode_video`: the output after the loop filter, the direct-mode
  POC list at twice the slot and 32/33 for the current picture, the BSD
  object's error concealment), `src/intel/vulkan/anv_video.c` (`c0199713d4ceacd01ec96b2f7c7c0ae905f865429209eafdf1f97a651da399f8`;
  `get_h264_video_mem_size`: the row stores, 64, 256, 128 and 128 bytes a
  macroblock column) and `src/intel/vulkan/anv_image.c`
  (`1a30fefd1000e881361c6f63d2897a5e5140c7544e1b6ecb1668bfdf2bacf698`: the
  direct-mode buffer, 128 bytes a macroblock). MIT.
- **[IVAAPI]** Intel Corporation. *intel-vaapi-driver* (the i965 VA-API
  driver), `src/gen8_mfd.c`, `src/gen9_mfd.c` and `src/i965_decoder_utils.c`:
  the long-format fields of the AVC commands (the reference list entry
  `get_ref_idx_state_1`, the weight table's layout, the first macroblock's
  bit with the emulation prevention bytes, `avc_get_first_mb_bit_offset_with_epb`).
  MIT. *(For H.264: version and file contents unverified, from memory, not
  read; each fact used is held by media_mfx's bit-exact decode.)* For JPEG,
  read at commit `fd727a4e9cb8b2878a1e93d4dddc8dd1c1a4e0ea` (2024-10-29),
  `src/gen8_mfd.c` (SHA-256
  `aa389ba5c96c5aa0c019e2d2252fae9df2fd38e6d3bec560727ffd129c8782a3`):
  `gen8_mfd_jpeg_decode_init` (the pre-deblocking output, no row stores),
  `gen8_mfd_jpeg_huff_table_state` (53 dwords, Huffman table id 1 for Cb and
  Cr), `gen8_mfd_jpeg_qm_state` (the matrix from zig-zag to raster order, the
  JPEG kinds for the decoder); gen 9 decodes JPEG with gen 8's code
  (`src/gen9_mfd.c`), and `JPEG_WA` (a workaround decode before each picture)
  is not defined for it.
- **[LIBDRM]** The DRI project. *libdrm 2.4.134* as FreeBSD's package
  installs it (`/usr/local/include/libdrm/i915_drm.h`, SHA-256
  `1eae436196e69c1653004519ec1bc20060959526cf1826f1b60647dc5134cbeb`):
  `I915_PARAM_HAS_BSD` 10 (src/isa/i915/kmd.lisp). MIT.
- **[NVOGD]** NVIDIA. *open-gpu-doc* (github.com/NVIDIA/open-gpu-doc) and
  *open-gpu-kernel-modules*: the video engines' class headers (NVDEC's
  picture parameters), for the planned nvdec back end. *(Version
  unverified; not read yet.)*
- **[V4L2SL]** The Linux kernel. *Memory-to-Memory Stateless Video Decoder
  Interface* (Documentation/userspace-api/media/v4l/dev-stateless-decoder.rst)
  and the H.264 stateless controls (ext-ctrls-codec-stateless.rst): the
  planned v4l2 back end. *(Kernel version unverified; not read yet.)*
- **[VENUS]** The Linux kernel, drivers/media/platform/qcom/venus: Qualcomm's
  video firmware interface (HFI) as Linux drives it. *(Version unverified;
  not read yet.)*

## Papers (methods)

- **[KUHN55]** H. W. Kuhn. The Hungarian method for the assignment problem.
  *Naval Research Logistics Quarterly* 2(1-2):83-97, March 1955.
  doi:10.1002/nav.3800020109 (checked at Crossref). The assignment of a
  guest pad's controls to the abstract ones at build time (src/lib/hid.lisp
  HID-ASSIGN), and of the keys to the single controls (hidkeys.lisp).
- **[MUNKRES57]** J. Munkres. Algorithms for the Assignment and
  Transportation Problems. *Journal of the Society for Industrial and
  Applied Mathematics* 5(1):32-38, March 1957. doi:10.1137/0105003 (checked
  at Crossref). The same method for a rectangular matrix, with potentials:
  HID-ASSIGN.
- **[SMITH-DSP]** S. W. Smith. *The Scientist and Engineer's Guide to Digital
  Signal Processing*, 2nd ed., California Technical Publishing, 1999,
  chapter 16, "Windowed-Sinc Filters" (the sinc kernel, the Blackman window
  0.42 - 0.5 cos(2 pi i / M) + 0.08 cos(4 pi i / M), a kernel normalised to
  unity gain at DC): src/core/audio/audio.lisp, the SINC rule's table, the window
  centred on the interpolated point. *(unverified: read from memory.)*
- **[RBJ-EQ]** R. Bristow-Johnson. *Cookbook formulae for audio EQ biquad
  filter coefficients*, as the W3C's Audio EQ Cookbook note (2021) gives it:
  the biquad's direct form I, y = (b0 x + b1 x1 + b2 x2 - a1 y1 - a2 y2), a0
  normalised to 1: src/core/audio/audio.lisp, AUD-BIQUAD-STEP (in Q14).
  *(unverified: read from memory.)*

- **[CLINGER90]** W. D. Clinger. How to read floating point numbers
  accurately. *Proc. ACM SIGPLAN '90 Conference on Programming Language
  Design and Implementation*, pp. 92-101, 1990 (cited from memory, not read
  again). The approximation corrected by exact comparisons with big integers:
  tools/xcc/libc/strtod.c.
- **[SYMMERGE]** P.-S. Kim, A. Kutzner. Stable Minimum Storage Merging by
  Symmetric Comparisons. *Algorithms - ESA 2004*, LNCS 3221, Springer,
  pp. 714-723 (cited from memory, not read again). The merge of two sorted
  runs in place by rotations: tools/xcc/libc/stdlib.c's `qsort` (Go's
  `sort.Stable` merges the same way).
- **[RAMSEY22]** N. Ramsey. Beyond Relooper: recursive translation of
  unstructured control flow to structured control flow (functional pearl).
  *Proc. ACM Program. Lang.* 6(ICFP), 2022, pp. 1–22. doi:10.1145/3547621
  (Crossref's record). The placement of block and loop scopes on the
  dominator tree of a reducible graph: src/isel/struct.lisp, through
  [SCARLETNX]'s `structure.c`, which cites the same paper.
- **[CHK01]** K. D. Cooper, T. J. Harvey, K. Kennedy. A Simple, Fast
  Dominance Algorithm. Rice University; cited as *Software: Practice and
  Experience* 4:1–10, 2001 (the volume and pages as others cite them, not
  read from the journal). The dominators by iteration over reverse
  postorder: src/isel/struct.lisp `scfg-dominators`.
- **[BURS88]** E. Pelegrí-Llopart, S. L. Graham. Optimal code generation for
  expression trees: an application BURS theory. *Proc. 15th ACM
  SIGPLAN-SIGACT Symposium on Principles of Programming Languages (POPL '88)*,
  pp. 294–308, 1988. doi:10.1145/73560.73586. Bottom-up rewrite tiling with
  costs: src/isel/tile.lisp.
- **[AGT89]** A. V. Aho, M. Ganapathi, S. W. K. Tjiang. Code generation using
  tree matching and dynamic programming. *ACM Transactions on Programming
  Languages and Systems* 11(4):491–516, 1989. doi:10.1145/69558.75700.
  Dynamic-programming covering (src/isel/tile.lisp `cover`).
- **[IBURG92]** C. W. Fraser, D. R. Hanson, T. A. Proebsting. Engineering a
  simple, efficient code-generator generator. *ACM Letters on Programming
  Languages and Systems* 1(3):213–226, 1992. doi:10.1145/151640.151642.
  Generating selectors from a tile grammar with costs.
- **[DR10]** J. Dias, N. Ramsey. Automatically generating instruction
  selectors using declarative machine descriptions. *Proc. 37th ACM
  SIGPLAN-SIGACT Symposium on Principles of Programming Languages (POPL '10)*,
  pp. 403–416, 2010. doi:10.1145/1706299.1706346. The closest prior work to
  xspe's approach: selectors derived from semantics of both machines
  (src/isel, docs/isel.md).
- **[SLED97]** N. Ramsey, M. F. Fernández. Specifying representations of
  machine instructions. *ACM Transactions on Programming Languages and
  Systems* 19(3):492–524, 1997. doi:10.1145/256167.256225. Encoders and
  decoders from declarative encodings (src/core/isa.lisp, src/isa/x86/enc.lisp).
- **[LAMPORT75]** L. Lamport. Multiple byte processing with full-word
  instructions. *Communications of the ACM* 18(8):471–475, 1975.
  doi:10.1145/360933.360994. LANES-AT-ONCE (src/core/vec.lisp).
- **[KING76]** J. C. King. Symbolic execution and program testing.
  *Communications of the ACM* 19(7):385–394, 1976.
  doi:10.1145/360248.360252. src/isel/symexec.lisp.
- **[MASS87]** H. Massalin. Superoptimizer: a look at the smallest program.
  *Proc. 2nd International Conference on Architectural Support for
  Programming Languages and Operating Systems (ASPLOS II)*, pp. 122–126,
  1987. doi:10.1145/36206.36194. Checking candidate code on random inputs
  (`verify-spu`, `verify-ppu`).
- **[DENALI02]** R. Joshi, G. Nelson, K. Randall. Denali: a goal-directed
  superoptimizer. *Proc. ACM SIGPLAN 2002 Conference on Programming Language
  Design and Implementation (PLDI '02)*, pp. 304–314, 2002.
  doi:10.1145/512529.512566 (also *ACM SIGPLAN Notices* 37(5),
  doi:10.1145/543552.512566). Equality axioms (rewrites) that let a matcher
  see equal values: `defrewrite`.
- **[BA06]** S. Bansal, A. Aiken. Automatic generation of peephole
  superoptimizers. *Proc. 12th International Conference on Architectural
  Support for Programming Languages and Operating Systems (ASPLOS XII)*,
  pp. 394–403, 2006. doi:10.1145/1168857.1168906. Equivalence-checked
  rewrite rules, guest-to-host translation by learned rules.
- **[HD13]** H. S. Warren, Jr. *Hacker's Delight*, 2nd edition.
  Addison-Wesley, 2013. ISBN 978-0-321-84268-8. Section 2-13, "Overflow
  Detection": the signed overflow of a sum or a difference from the signs of
  the operands and the result (the rewrites `add-overflow-signs` and
  `add-overflow-sub` of src/isel/tile.lisp).
- **[FNV]** G. Fowler, L. C. Noll, K.-P. Vo, D. Eastlake. The FNV
  Non-Cryptographic Hash Algorithm. IETF Internet-Draft
  draft-eastlake-fnv *(revision unverified)*. FNV-1a 64 (offset basis
  0xCBF29CE484222325, prime 0x100000001B3), applied to 64-bit words: the
  Vita's `--state-hash` (src/sys/vita/main.lisp); the flat e-graph's
  hash-cons table (src/isel/fegcore.lisp).
- **[QEMU05]** F. Bellard. QEMU, a fast and portable dynamic translator.
  *Proc. USENIX Annual Technical Conference, FREENIX Track*, 2005. Block-based
  dynamic binary translation with a code cache (src/rec).
- **[RVSDG20]** N. Reissmann, J. C. Meyer, H. Bahmann, M. Själander. RVSDG:
  an intermediate representation for optimizing compilers. *ACM Transactions
  on Embedded Computing Systems* 19(6):1–28, 2020. doi:10.1145/3391902. The
  generated recompiler's region graph (docs/meta.md); the RSX fragment
  programs' γ and θ regions in grv (src/isel/rsxgrv.lisp, docs/shade.md).
- **[STOKE13]** E. Schkufza, R. Sharma, A. Aiken. Stochastic
  superoptimization. *Proc. 18th International Conference on Architectural
  Support for Programming Languages and Operating Systems (ASPLOS '13)*,
  pp. 305–316, 2013. doi:10.1145/2451116.2451150. MCMC over host programs
  (docs/meta.md); the chains of src/isel/stokecore.lisp.
- **[METROPOLIS53]** N. Metropolis, A. W. Rosenbluth, M. N. Rosenbluth,
  A. H. Teller, E. Teller. Equation of state calculations by fast computing
  machines. *The Journal of Chemical Physics* 21(6):1087–1092, 1953.
  doi:10.1063/1.1699114. The acceptance test of a proposal: always when the
  cost does not go up, else with probability exp(-beta * the difference)
  (src/isel/stokecore.lisp).
- **[HASTINGS70]** W. K. Hastings. Monte Carlo sampling methods using Markov
  chains and their applications. *Biometrika* 57(1):97–109, 1970.
  doi:10.1093/biomet/57.1.97. The Metropolis-Hastings walk of the STOKE chains
  (src/isel/stokecore.lisp).
- **[MURMUR3]** A. Appleby. MurmurHash3, in SMHasher,
  https://github.com/aappleby/smhasher, 2011: fmix64's multiplier
  #xff51afd7ed558ccd, in the hash of a STOKE hit (src/isel/stokecore.lisp).
  *(From memory; the commit is not pinned.)*
- **[RULER21]** C. Nandi, M. Willsey, A. Zhu, Y. R. Wang, B. Saiki, A. Anderson,
  A. Schulz, D. Grossman, Z. Tatlock. Rewrite rule inference using equality
  saturation. *Proceedings of the ACM on Programming Languages* 5 (OOPSLA),
  article 119, 2021. doi:10.1145/3485496. Terms enumerated by cost and
  evaluated on fixed points; a dearer term whose values a cheaper term has
  is a candidate rule (src/isel/holecore.lisp, rules.lisp). *(From memory,
  unverified.)*
- **[EGG21]** M. Willsey, C. Nandi, Y. R. Wang, O. Flatt, Z. Tatlock,
  P. Panchekha. egg: fast and extensible equality saturation. *Proceedings
  of the ACM on Programming Languages* 5(POPL):1–29, 2021.
  doi:10.1145/3434304. E-graphs and saturation (docs/meta.md); the flat
  e-graph's rebuild and extraction (src/isel/fegcore.lisp).
- **[TATE09]** R. Tate, M. Stepp, Z. Tatlock, S. Lerner. Equality
  saturation: a new approach to optimization. *Proc. 36th ACM
  SIGPLAN-SIGACT Symposium on Principles of Programming Languages (POPL '09)*,
  pp. 264–276, 2009. doi:10.1145/1480881.1480915. Equality saturation
  (docs/meta.md).
- **[SKETCH06]** A. Solar-Lezama, L. Tancau, R. Bodik, S. Seshia,
  V. Saraswat. Combinatorial sketching for finite programs. *Proc. 12th
  International Conference on Architectural Support for Programming Languages
  and Operating Systems (ASPLOS XII)*, pp. 404–415, 2006.
  doi:10.1145/1168857.1168907. CEGIS: holes solved against counterexamples
  (docs/meta.md).
- **[GJTV11]** S. Gulwani, S. Jha, A. Tiwari, R. Venkatesan. Synthesis of
  loop-free programs. *Proc. 32nd ACM SIGPLAN Conference on Programming
  Language Design and Implementation (PLDI '11)*, pp. 62–73, 2011.
  doi:10.1145/1993498.1993506. Synthesis from a library of components (the
  host catalogue) (docs/meta.md).
- **[SOUPER17]** R. Sasnauskas, Y. Chen, P. Collingbourne, J. Ketema,
  G. Lup, J. Taneja, J. Regehr. Souper: a synthesizing superoptimizer.
  arXiv:1711.04422v2, 2017. doi:10.48550/arXiv.1711.04422 (DataCite; no
  Crossref record). Solver-proved, costed, cached integer rules
  (docs/meta.md).
- **[GRASP99]** J. P. Marques-Silva, K. A. Sakallah. GRASP: a search
  algorithm for propositional satisfiability. *IEEE Transactions on
  Computers* 48(5):506–521, 1999. doi:10.1109/12.769433. Conflict-driven
  clause learning (src/isel/satcore.lisp).
- **[CHAFF01]** M. W. Moskewicz, C. F. Madigan, Y. Zhao, L. Zhang, S. Malik.
  Chaff: engineering an efficient SAT solver. *Proc. 38th Design Automation
  Conference (DAC '01)*, pp. 530–535, 2001. doi:10.1145/378239.379017. Two
  watched literals, VSIDS (src/isel/satcore.lisp).
- **[MISHCHENKO05]** A. Mishchenko, S. Chatterjee, R. Jiang, R. K. Brayton.
  FRAIGs: a unifying representation for logic synthesis and verification.
  ERL Technical Report, EECS Dept., UC Berkeley, March 2005. Bottom-up
  functional reduction of AIGs by simulation and incremental SAT sweeping
  (src/core/satfraig.lisp, src/isel/satcore.lisp).
- **[BOLDO08]** S. Boldo, G. Melquiond. Emulation of FMA and correctly
  rounded sums: proved algorithms using rounding to odd. *IEEE Transactions
  on Computers* 57(4):462–471, 2008. doi:10.1109/TC.2007.70819. Rounding to
  odd at two or more extra bits makes a second rounding exact: the PowerPC
  single-precision instructions on double operands (src/isa/ppc/fpu.lisp
  `fp-round-op`) and vrsqrtefp (vmx.lisp).
- **[MONTGOMERY85]** P. L. Montgomery. "Modular multiplication without
  trial division", *Mathematics of Computation* 44(170), 1985, pp.
  519-521, https://doi.org/10.1090/S0025-5718-1985-0777282-X (DOI checked
  2026-12-08; the paper not read: the method written from memory).
  tools/emummc/rsa.c's multiplication modulo an odd number, word by word;
  checked by tests/emummc against Python's pow on 2048-bit numbers.
- **[RABIN80]** M. O. Rabin. "Probabilistic algorithm for testing
  primality", *Journal of Number Theory* 12(1), 1980, pp. 128-138,
  https://doi.org/10.1016/0022-314X(80)90084-0 (DOI checked 2026-12-08;
  not read: the test written from memory). tools/emummc/rsa.c's primes
  (24 rounds with the first primes as bases); the primes of the key
  tools/emummc makes were checked apart (Python, n factored from e and d).
- **[BLINN95]** J. Blinn. "Three Wrongs Make a Right", *IEEE Computer
  Graphics and Applications* 15(6), November 1995, pp. 90-93,
  https://doi.org/10.1109/38.469523. The exact 8-bit product x y / 255
  rounded to nearest as integer steps: i = x y + 128, (i + (i >> 8)) >> 8.
  The ideal N64-style products of tests/isa/voodoo/combine.lisp, in a form
  the prover (src/isel/prove.lisp) bit-blasts.
- **[TSEITIN70]** G. S. Tseitin. On the complexity of derivation in
  propositional calculus. *Studies in Constructive Mathematics and
  Mathematical Logic, Part 2*, pp. 115–125, 1970.
  doi:10.1007/978-1-4899-5327-8_25. The clauses of an AND gate
  (src/isel/satcore.lisp).
- **[MINISAT03]** N. Eén, N. Sörensson. An extensible SAT-solver.
  *Theory and Applications of Satisfiability Testing (SAT 2003)*, LNCS 2919,
  pp. 502–518, 2004. doi:10.1007/978-3-540-24605-3_37 (DOI from memory, not
  checked). The variable activities on a binary heap, their bump and their
  rescale (src/isel/satcore.lisp).
- **[PIPATSRISAWAT07]** K. Pipatsrisawat, A. Darwiche. A lightweight
  component caching scheme for satisfiability solvers. *Theory and
  Applications of Satisfiability Testing (SAT 2007)*, LNCS 4501, pp. 294–299,
  2007. doi:10.1007/978-3-540-72788-0_28 (DOI from memory, not checked).
  Phase saving: a decision gives a variable its last value
  (src/isel/satcore.lisp).
- **[LUBY93]** M. Luby, A. Sinclair, D. Zuckerman. Optimal speedup of Las
  Vegas algorithms. *Information Processing Letters* 47(4):173–180, 1993.
  doi:10.1016/0020-0190(93)90029-9 (DOI from memory, not checked). The
  restart intervals, 100 conflicts times the Luby sequence
  (src/isel/satcore.lisp).
- **[GLUCOSE09]** G. Audemard, L. Simon. Predicting learnt clauses quality in
  modern SAT solvers. *IJCAI 2009*, pp. 399–404, 2009 (from memory, not
  checked). The LBD of a learnt clause, the number of its decision levels; the
  learnt clauses of LBD 2 or less kept, the others deleted from the highest LBD
  (src/isel/satcore.lisp, SATK-REDUCE).
- **[SETHI70]** R. Sethi, J. D. Ullman. The generation of optimal code for
  arithmetic expressions. *Journal of the ACM* 17(4):715–728, 1970.
  doi:10.1145/321607.321620 (DOI from memory, not checked). The registers a
  tree needs, its operands in the order of what they need
  (src/isel/fusecore.lisp, src/isel/mca.lisp).
- **[CONG94]** J. Cong, Y. Ding. FlowMap: an optimal technology mapping
  algorithm for delay optimization in lookup-table based FPGA designs. *IEEE
  Transactions on Computer-Aided Design of Integrated Circuits and Systems*
  13(1):1–12, 1994. doi:10.1109/43.273754 (DOI from memory, not checked).
  K-feasible cuts: the cones of K inputs that one K-input LUT computes
  (src/isel/fusecore.lisp).
- **[HORSPOOL80]** R. N. Horspool. Practical fast searching in strings.
  *Software: Practice and Experience* 10(6):501–506, 1980.
  doi:10.1002/spe.4380100608 *(unverified: from memory, not checked)*. The
  shift by the text's character under the window's end: src/core/sigmatch.lisp
  `sigmatch-shifts`, by the word the tree's root reads, over masked words and a
  set of patterns.
- **[ERH94]** Ana M. Erosa and Laurie J. Hendren. "Taming Control Flow: A
  Structured Approach to Eliminating Goto Statements", Proceedings of the
  1994 International Conference on Computer Languages (ICCL '94), IEEE
  (pages and DOI *(unverified)*); read at
  http://citeseerx.ist.psu.edu/viewdoc/download?doi=10.1.1.42.1485&rep=rep1&type=pdf,
  the link [SHADPS4]'s `src/shader_recompiler/frontend/structured_control_flow.cpp`
  (lines 282-284, after yuzu's) gives for its structurizer. Goto elimination
  by moving a goto outward/inward until it is a sibling of its label, then
  replacing it by a conditional or a loop. src/isel/amdgrv.lisp
  ("structured control flow": the forms a compiler emits, without the
  movements).
- **[SPLITMIX]** G. L. Steele Jr., D. Lea, C. H. Flood. Fast splittable
  pseudorandom number generators. *Proc. 2014 ACM International Conference
  on Object Oriented Programming Systems Languages & Applications (OOPSLA
  '14)*, pp. 453-472, 2014. doi:10.1145/2660193.2660195. The SplitMix64
  sequence (the increment 0x9E3779B97F4A7C15 and the two multipliers of its
  mixing function); pages *(unverified)*, the constants checked against
  the sequence's published first words from seed 0 (0xE220A8397B1DCDAF,
  0x6E789E6AA1B965F4, 0x06C45D188009454F; tests/sys/ps3/lv2/libs.lisp). The
  bytes of `sys_get_random_number` (src/sys/ps3/lv2/prx4user.lisp).
- **[MINI]** mini, "Mini Is Not IOS", the open replacement firmware of the
  Wii's Starlet, by Team Twiizers (`github.com/fail0verflow/mini`, commit
  `fc1234b22df95948d463203823d9ccda9833065a`, 2022-12-19), GPL-2.0-only:
  facts only, no code ported. The byte order and the memory map (`mini.ld`,
  `starlet.mk`, `memory.c`), the interrupts' bits (`irq.h`), the
  registers' places (`hollywood.h`), the flash controller (`nand.c`), the
  form of a program for Starlet (`elfloader/stub.c`), Starlet's order of the
  mailbox's flags (`ipc.c`: Y1 1, X2 2, X1 4, Y2 8, the enables 10h and 20h)
  and the words that it leaves Broadway to start with (`powerpc.c`,
  `EXI_BOOT_BASE`). src/sys/wii.
- **[WIIBREW]** WiiBrew, the Wii homebrew community's wiki
  (`wiibrew.org/wiki/Hardware`, read 2026-12-23): facts only, no text
  taken. The table of the Hollywood's interrupts ("Hardware/Hollywood
  IRQs": the drive interface is 18, Starlet's IPC 31). "Hardware/IPC": who
  sets and who clears each of the mailbox's flags, and their interrupts.
  "Hardware/External Interface": the 40h bytes at 0D806840h, which Broadway
  reads at FFF00100h when it comes out of its reset. The flash's regions, its
  superblock and its nodes ("Hardware/NAND"), the controller's buffers
  ("Hardware/NAND Interface"). A console's settings file (its page,
  "setting.txt") and the menu's versions with their areas ("System Menu").
  src/sys/wii.
- **[WIIQT]** wiiqt, open tools for the Wii's flash (`github.com/martravi/
  wiiqt`, commit `5b6386e94ba368c8107ac11e6ac2a7afee664ba1`, 2022-11-08),
  whose tree names no licence for the whole: facts only, no code ported. The
  flash's error correction as a parity for each address line
  (`WiiQt/nandspare.cpp` CalcEcc), against which tests/sys/wii/hw_nand_rw.lisp
  checks src/sys/wii/flash.lisp.
  The places of the ECC and of the authentication code in a page's spare
  bytes, what that code is made from, the superblock's nodes and its number
  (`WiiQt/nandbin.cpp` WriteCluster, WriteMetaData; `nandspare.cpp`
  fs_hmac_data, fs_hmac_meta), and where a dump has the console's keys
  (`keysbin.cpp`): src/sys/wii/lle/sffs.lisp, nand.lisp, and the reader of
  tests/sys/wii/flash_image.lisp.
- **[ZIMMERMANN99]** P. Zimmermann. Karatsuba square root. INRIA Research
  Report RR-3805, 1999 *(report number from memory, unverified)*. The
  square root and remainder of a number of four digits from those of its
  upper two: the remainder and the next digit divided by twice the root,
  the quotient's square taken away, at most one correction when that goes
  below zero. src/isel/grvexp.lisp's `fsqrt` (a root of 16 bits, then 9
  more by one division).
- **[ISO14977]** ISO/IEC 14977:1996, *Information technology — Syntactic
  metalanguage — Extended BNF*. The syntax of the grammars of
  tools/xcc/ebnf (read.lisp): `=`, `;`, `|`, `[ ]`, `{ }`, `( )`, `(* *)`
  and `? ?` *(unverified: from memory, not checked against the text)*.
- **[LLK70]** D. J. Rosenkrantz and R. E. Stearns. Properties of
  deterministic top-down grammars. *Information and Control* 17(3):226-256,
  October 1970. LL(k), and the strong LL(k) test by FIRST-k and FOLLOW-k
  sets of tools/xcc/ebnf (first.lisp) *(unverified: from memory, not
  checked against the paper)*.

## Projects read as facts references

- **[RUFFLE]** Ruffle (`ruffle-rs/ruffle`), https://github.com/ruffle-rs/ruffle,
  https://ruffle.rs, MIT or Apache-2.0 (`LICENSE.md`), commit
  `1fa47f6ea63ffefccdcb27787c9c343deb6d37b0` (2026-12-14, the release
  `v0.8.0` is `cd4cb8f45f144d5a9209f496ee09b60ad136b5b3`): read as a facts
  reference for AVM2 `TypeName` (`0x1D`) multiname parsing and SWF/AVM1/AVM2
  runtime behaviour, and for the browser presentation, the audio sync and
  the frame pacing of a WASM emulator (WebGPU through wgpu). The browser
  emulator that xspe aims to beat in speed, with less authority granted.
  Its demo is https://ruffle.rs/demo/, and its web package is
  https://ruffle.rs/downloads#website-package.

These are read for facts only (encodings, numbers, observed behaviour); their
code is never translated or copied. Cite the file and the commit.

- **[XEMU]** xemu, the original Xbox emulator, https://github.com/xemu-project/xemu, commit
  `04ff7fb4a750496e311498550bfb8ce5f54b7534` (2026-12-04). `hw/xbox/nv2a/`: `nv2a_regs.h`,
  `nv2a.c`, `pmc.c`, `pbus.c`, `pfb.c`, `pcrtc.c`, `pramdac.c`, `ptimer.c`, `user.c`, `pfifo.c`,
  `pgraph/pgraph.c`, `pgraph/swizzle.c` (LGPL-2.0-or-later); `pgraph/vsh_regs.h`,
  `pgraph/psh_regs.h`, `pgraph/glsl/vsh-prog.c`, `pgraph/glsl/psh.c` (GPL-2.0 or GPL-3.0).
  Read for facts only, for src/isa/nv2a: the MMIO blocks and their registers, the DMA pusher's
  header forms and errors, RAMHT's hash and entries, the DMA objects in RAMIN, the Kelvin
  methods' effects, the transform program's field layout, the register combiners' input
  mappings, output mappings and final combiner. `hw/xbox/acpi_xbox.c` (GPL-2.0-or-later, facts
  only): the ACPI block's GPIO registers at C0h of its I/O base (26 of them), for src/sys/xbox.
- **[NV2AVSH]** nv2a_vsh_cpu, https://github.com/xemu-project/nv2a_vsh_cpu, commit
  `1115255708c10c4841b65dcd2223262e7a316598` (2025-03-03), public domain (the Unlicense):
  `src/nv2a_vsh_cpu.c` (each MAC and ILU operation as the hardware computes it: products that
  do not overflow to infinity, -0 < 0 in SLT/SGE, RCP/RCC/RSQ special cases, the LOG exponent
  and mantissa, LIT's clamp of the power), `src/nv2a_vsh_disassembler.c` (the fields of a slot,
  which input each operation reads, a paired ILU's temporary write to R1), `src/nv2a_vsh_emulator.c`
  (both operations read their inputs before either writes; R12 reads the output position).
- **[DOLPHINDSP]** Dolphin, https://github.com/dolphin-emu/dolphin, GPL-2.0-or-later, commit
  `ab643b93f698f8d5b26b491db6e408d83edf33b1` (2026-12-05): `Source/Core/Core/DSP/Interpreter/`
  (DSPInterpreter.cpp, DSPIntArithmetic.cpp, DSPIntMultiplier.cpp, DSPIntLoadStore.cpp,
  DSPIntBranch.cpp, DSPIntMisc.cpp, DSPIntExtOps.cpp, DSPIntCCUtil.h, DSPIntUtil.h), DSPCore.h,
  DSPCore.cpp, DSPMemoryMap.cpp, DSPStacks.cpp. The facts the DSP manual [GCDSPUM] does not give,
  written again in src/isa/gcdsp: an address register's wrapping by its wrapping register, the flags
  of a 40-bit and of a 16-bit result and of each opcode, the product's write and rounding, which
  multiplies read SU, the order of an extended opcode's writes and the second load of 'LD and 'LDAX
  in one 1024-word area, the loop hardware's counter test, the memory map's mirrors, which requests
  IE masks and what taking one clears, the reset.
- **[DOLPHIN]** Dolphin, the GameCube and Wii emulator,
  https://github.com/dolphin-emu/dolphin, GPL-2.0-or-later, commit
  `257a6d0eac1d915216dbc974e9390af3050af2b9` (2026-11-07). The 750
  family's PowerPC as the GameCube's Gekko runs it (src/isa/ppc,
  model/gekko.lisp): Source/Core/Core/PowerPC/Interpreter/Interpreter_Integer.cpp
  (divwx, divwux: the results Book I leaves undefined; cmp, cmpl: the L
  field ignored), Interpreter_Tables.cpp (the Gekko's instructions: no
  fsqrt), Interpreter_LoadStore.cpp (dcbz's 32-byte line), and
  Source/Core/Core/HW/SystemTimers.h and SystemTimers.cpp (TIMER_RATIO, the
  core clock: the time base at 486 MHz / 12); its operating environment
  (src/isa/ppc/oea.lisp): PowerPC.cpp (CheckExceptions, CheckExternalExceptions:
  SRR0, SRR1's mask #x87C0FFFF, MSR's #x04EF36, the vectors; the retail
  Gekko's PVR), Interpreter/ExceptionUtils.h (the program exception's
  causes), Interpreter_Branch.cpp (rfi, sc), Interpreter_SystemRegisters.cpp
  (mfspr and mtspr: privilege, the UPMC mirrors, HID1, HID2, PVR, DEC,
  DMAL), Gekko.h (the SPR numbers, the BAT, DMAU and DMAL fields) and
  MMU.cpp (UpdateBATs: a BAT's match and translation); its paired singles
  (src/isa/ppc/ps.lisp): Interpreter_Paired.cpp and
  Interpreter_LoadStorePaired.cpp (each operation's halves, the quantized
  loads and stores, HID2's LSQE and LCE, dcbz_l), Interpreter_FPUtils.h
  (Force25Bit, ConvertToSingleFTZ), Interpreter_FloatingPoint.cpp and
  Interpreter_LoadStore.cpp (the single forms and lfs filling both halves),
  Interpreter_Tables.cpp (the decode tables ppu_ps checks the encodings
  against) and Source/Core/Common/FloatUtils.cpp (the Gekko's fres and
  frsqrte tables, fres_expected and frsqrte_expected, and their
  interpolation, measured on the console). Facts only; the tables are
  numbers, written again in Lisp. The GameCube's hardware (src/sys/gc):
  Source/Core/Core/HW/ProcessorInterface.cpp and .h, VideoInterface.cpp
  and .h, EXI/EXI_Channel.cpp and .h, EXI/EXI.cpp, EXI/EXI_DeviceIPL.cpp
  and .h, Sram.cpp and .h, SI/SI.cpp and .h, SI/SI_Device.cpp and .h,
  SI/SI_DeviceGCController.cpp and .h, InputCommon/GCPadStatus.h, DSP.cpp
  and .h, DSPHLE/DSPHLE.cpp, DSPHLE/UCodes/INIT.cpp,
  DSPHLE/UCodes/UCodes.cpp, AudioInterface.cpp,
  DVD/DVDInterface.cpp, Memmap.cpp, Boot/Boot.cpp, Boot/Boot_BS2Emu.cpp,
  Boot/DolReader.cpp, VideoCommon/CommandProcessor.h and
  VideoCommon/TextureDecoder_Common.cpp (the XFB's Y'CbCr to RGB): each
  register's place and fields, what a write and a read do, the timings
  derived from the registers, the IPL's state after a boot.
  The Wii's network time (src/sys/wii/ios_net.lisp):
  Source/Core/Core/IOS/Network/KD/NetKDTime.cpp (the calls' numbers, what each
  takes and gives).
  The Wii's titles (src/sys/wii/title.lisp): Source/Core/Core/IOS/ES/Formats.h
  and Formats.cpp (the metadata, its content records and the ticket), ES.cpp
  (the title key's first block and a content's). The system's folders, their
  owners and who may read them, and the two lists of titles and of shared
  contents (src/sys/wii/lle/sffs.lisp): IOS/ES/ES.cpp, NandUtils.cpp and
  Formats.cpp.

- **[VITA3K]** Vita3K, https://github.com/Vita3K/Vita3K, GPL-2.0-or-later,
  commit `f68b6ee` for the shader facts (src/isa/usse, above):
  read for facts only, through [SCARLETNX], whose image.c follows its
  `vita3k/modules` relocation and import stub handling (the stub that the
  loader fills with MOVW, MOVT and BX R12) and whose GXM and USSE parts are
  ported from it. Nothing of it is in src/sys/vita. The PS Vita GPU's facts
  (src/isa/gxm: the swizzled and tiled layouts, the levels' and cube faces'
  places, SceGxmTexture's control words, the GXP header and parameters) come
  through [SCARLETNX]'s src/vita/gpu at commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (2026-11-29: gxm.h, gxp.h,
  texture.h, render.c, swizzle.glsl), which cites Vita3K at commit f68b6ee
  (*unverified* here: Vita3K itself was not read); its src/vita/hle/gxm.c
  for SceGxm's answers (src/sys/vita/hle/gxm.lisp, written again in Lisp).
- **[AZAHAR]** Azahar, https://github.com/azahar-emu/azahar, GPL-2.0-or-later,
  commit `a4b335e`: the 3DS's GPU (video_core/pica: pica_core.cpp,
  shader_setup.cpp, shader_unit.cpp, packed_attribute.h, pica_types.h,
  regs_*.h; video_core/shader/shader_interpreter.cpp), read through
  [SCARLETNX]'s port at commit `9ef32632dafe236dc06939e93b9ac1e3a4e366fd`
  (src/3ds/gpu: pica.c, pica.h, shader.c, draw.c, raster.c, texture.c,
  lighting.c, transfer.c), which names that commit (*unverified* here:
  Azahar itself was not read). src/isa/pica and src/sys/ctr/gpu*.lisp take
  their facts from it and write them again in Lisp. Its kernel read
  directly, at commit `104e0d17c225ae13f24b0362ec8b7b0b22f1250b`
  (2026-12-05): src/core/hle/kernel/svc.cpp (GetHandleInfo, GetThreadInfo,
  GetProcessId, GetProcessIdOfThread, Invalidate, Store and
  FlushProcessDataCache: what each answers and the handle kind each takes;
  GPL-3.0-or-later) and errors.h (ResultInvalidHandle 0xD8E007F7,
  ResultInvalidEnumValue 0xD8E007ED; GPL-2.0-or-later), for
  src/sys/ctr/kernel/svc.lisp and tests/sys/ctr/svcinfo.s; and soc:U,
  src/core/hle/service/soc/soc_u.cpp and soc_u.h (each command's words,
  the error_map of the console's errno numbers, its results, flags, options,
  sockaddr, pollfd, hostent and addrinfo; GPL-3.0-or-later), for
  src/sys/ctr/service/soc.lisp and tests/sys/ctr/socket.s; am:app,
  src/core/hle/service/am/am.cpp and am_app.cpp (the add-on content
  commands' answers for a title with no TMD, their results; GPL-3.0-or-later),
  for src/sys/ctr/service/am.lisp and tests/sys/ctr/amtest.s; frd,
  src/core/hle/service/frd/frd.cpp, frd.h and frd_u.cpp (each command's
  layout and the account's answers; GPL-2.0-or-later),
  for src/sys/ctr/service/frd.lisp and tests/sys/ctr/frdtest.s; mic:u,
  src/core/hle/service/mic/mic_u.cpp and mic_u.h (the commands, their
  replies and the settings kept; GPL-2.0-or-later), for
  src/sys/ctr/service/mic.lisp and tests/sys/ctr/mictest.s; ir:USER,
  src/core/hle/service/ir/ir_user.cpp and ir_user.h (the shared block's
  header, the events, the answers with nothing connected; GPL-2.0-or-later),
  for src/sys/ctr/service/ir.lisp and tests/sys/ctr/irtest.s; cam:u,
  src/core/hle/service/cam/cam.cpp and cam.h (the commands, the presets,
  the frame rates' latencies, the transfer arithmetic, the blank camera's
  frame, the stereo calibration's values; GPL-2.0-or-later), for
  src/sys/ctr/service/cam.lisp and tests/sys/ctr/camtest.s; ldr:ro,
  src/core/hle/service/ldr_ro/ldr_ro.cpp (each command's words: LoadCRO's
  eleven, the CRR's address last; GPL-2.0-or-later), for
  src/sys/ctr/service/ldr.lisp and tests/sys/ctr/crotest.s; nwm::UDS,
  src/core/hle/service/nwm/nwm_uds.cpp (each command's words and checks,
  the scan's 300 ms, the connection's 5 s and its Timeout, the binds' limits;
  GPL-3.0-or-later), nwm_uds.h and uds_beacon.h (NodeInfo, NetworkInfo,
  ConnectionStatus, the beacon reply's header; GPL-2.0-or-later) and
  src/core/hle/result.h (the descriptions, summaries, levels and module 68
  that make its results; GPL-2.0-or-later), for src/sys/ctr/service/uds.lisp
  and tests/sys/ctr/udstest.s; APT's close,
  src/core/hle/service/apt/apt.cpp and applet_manager.cpp
  (PrepareToCloseApplication's checks and target, CloseApplication's end of
  the emulation with no Home Menu loaded; GPL-3.0-or-later) and
  apt/errors.h (InvalidAppletSlot 4, ParameterPresent 2; GPL-2.0-or-later),
  for src/sys/ctr/service/apt.lisp and tests/sys/ctr/aptprep.s and
  aptclose.s.
- **[NIHSTRO]** nihstro, Tony Wasserka, https://github.com/neobrain/nihstro,
  BSD-3-Clause: include/nihstro/shader_bytecode.h, the PICA200 shader's
  opcodes, instruction formats and operand descriptors, as [SCARLETNX]'s
  src/3ds/gpu/pica.decode copies them at commit
  `9ef32632dafe236dc06939e93b9ac1e3a4e366fd` (nihstro's own commit is not
  named there: *unverified*). src/isa/pica/sem.lisp, ops.lisp.
- **[3DBREW]** 3dbrew, https://www.3dbrew.org, the pages "GPU/Internal
  Registers", "GPU/External Registers" and "GPU/Shader Instruction Set".
  Not read for this work: a fact cited with this key was written from
  memory and is marked *(unverified)* where it is used (src/isa/pica,
  src/sys/ctr/gpu*.lisp).
- **[LIBN3DS]** libn3ds, derrek and profi200, https://github.com/profi200/libn3ds,
  commit `a3975be4d544a0a60406b9570e504092b43f1ea2` (2026-07-30),
  GPL-3.0-or-later: a library for programs that own the whole 3DS, its
  register maps written from tests on consoles and from Arm's manuals.
  include/arm11/drivers/performance_monitor.h (the ARM11's performance
  monitor, which it takes from [ARM11MPTRM]), for src/isa/arm/a32/cp15.lisp.
- **[FASTBOOT3DS]** fastboot3DS, derrek and profi200,
  https://github.com/derrekr/fastboot3DS, commit
  `53a7d4c8ab4d56c6d5a49cee1de6f2f88cca1b4e` (2022-05-26),
  GPL-3.0-or-later: a boot manager that runs on the bare console.
  source/arm11/hardware/exception.s (an interrupt handler that enters with
  SRS to System mode's stack and leaves with RFE in System mode), for
  src/isa/arm/a32/priv.lisp.
- **[LIBCTRU]** libctru, devkitPro, https://github.com/devkitPro/libctru,
  Zlib license: the 3DS's GSP calls a program on the console makes
  (gspInit, GX_ProcessCommandList, GX_DisplayTransfer, gspWaitForP3D,
  GSPGPU_FlushDataCache, linearAlloc) and its GPU command list's finish
  (GPUCMD_Split: a write of the IRQ request register 0x010, the list
  padded to 16 bytes). Not read for this work: written from memory and
  *(unverified)*. src/isa/pica/list.lisp, host.lisp.
- **[PICAGAPS]** *Open gaps, not sources*: the PICA200's costs
  (src/isa/pica/cost.lisp): 268 MHz, one pixel a clock, four vertex
  units, one shader instruction a clock, one command word a clock, a
  setup of 4 clocks. No specification gives them and none was measured
  (no console on the build server); all are from memory and
  *(unverified)*. To close: measure on a console with a GPU timer.

- **[AMS]** SciresM and contributors. Atmosphère, a customized firmware
  for the Nintendo Switch, https://github.com/Atmosphere-NX/Atmosphere,
  GPL-2.0, master at commit `927c5fcb42f8c7f5b78f5b4812eb7b203809af10`
  (2026-12-02), read 2026-12-04. Read for facts only:
  libraries/libexosphere/source/fuse/fuse_api.cpp and fuse_registers.hpp
  (RESERVED_ODM4's fields: hardware state, type and DRAM id, and the SoC
  type from the type), tsec/tsec_api.cpp and tsec_registers.hpp (the
  order RunTsecFirmware drives the TSEC in, KFUSE_STATE's DONE and
  CRCPASS, MAILBOX1 B0B0B0B0h for success), kfuse/kfuse_registers.hpp,
  include/exosphere/pkg1/pkg1_se_key_slots.hpp (the keygen's key slots 12
  and 13), and fusee/program/source (the order of fusee's boot, its eMMC
  and SD reads, its framebuffer at C040_0000h). Used by src/dev/soc/tegra
  (tsec.lisp) and src/sys/nx/soc; nothing of its code is in xspe. For
  the CCPLEX, the same commit read 2026-12-05: exosphere/loader_stub
  (loader_stub.ld: the stub at 4003_0000h; start.s: the warm reset
  request, RMR_EL3 = 3 then WFI), exosphere/program/source/secmon_setup.cpp
  (the boot log's OHAYO on the log UART; the expected SE sticky bits and
  their check, ErrorInfo_InvalidSecurityEngineStickyBits), and
  libraries/libexosphere: se/se_registers.hpp (the SE's register offsets
  and SE_SECURITY's bits), se_rng.cpp (RNG into the SRK), se_management.cpp
  and se_suspend.cpp (which security registers are written and checked),
  uart/uart_api.cpp and uart_registers.hpp (the LSR bits the log waits
  on), include/exosphere/pkg1/pkg1_error_types.hpp (the error codes).
  Used by src/dev/soc/tegra (se.lisp), src/sys/nx/soc (the UARTs) and
  src/sys/nx/ccplex. For the UART and Bluetooth, the same commit read
  2026-12-08: libraries/libexosphere/source/uart/uart_registers.hpp (MIE
  at 28h, VENDOR_STATUS at 2Ch, its TX_IDLE bit 0 and RX_IDLE bit 1),
  libraries/libstratosphere/source/gpio/driver/board/nintendo/nx/impl:
  gpio_internal_pad_map_combination.inc (BtRst Port_H_4, ApWakeBt H_3,
  BtWakeAp H_5) and gpio_initial_config_icosa.inc (BtRst an output, low).
  Used by src/dev/soc/tegra/uart.lisp and src/sys/nx/soc. For
  tools/emummc, the same commit read 2026-12-04:
  fusee/program/source/fusee_emummc.cpp (a partition emuMMC: BOOT0's 4 MiB
  at the sector, the user area 8 MiB after it to the card's end; the GPT
  read at 200h of the user area; the partition BCPKG2-1-Normal-Main by its
  name), fusee_setup_horizon.cpp (emummc/emummc.ini's [emummc] keys
  enabled, sector, path, id, nintendo_path; package1 read at 100000h of
  BOOT0, its version byte at 1Fh and build date at 10h; the BootConfig then
  package2 in BCPKG2; Erista's warmboot firmware from fusee's own package),
  libraries/libexosphere/include/exosphere/pkg2.hpp (StorageLayout: 16 KiB
  of BootConfig, then package2), and
  libraries/libstratosphere/source/ncm: ncm_make_path.cpp (a content's
  path: flat, /<id>.nca, or under /<XXXXXXXX>, the first byte of the
  SHA-256 of the 16-byte content id, for FAT with 16 KiB clusters),
  ncm_content_storage_impl.cpp (the folder /registered; the walk that
  counts the contents goes as deep as the path's folders) and
  ncm_content_manager_impl.cpp (the built-in system storage flat, the SD
  card's and the user's hashed; the system content meta database rebuilt
  from the registered contents when its save, 8000000000000120h, is
  missing or empty). For src/dev/irq/gic, the same commit:
  libraries/libexosphere/source/gic/gic_api.cpp (the GICv2 distributor's
  and CPU interface's register layouts, the values Exosphère's
  InitializeCommon and InitializeCoreUnique write: every SPI and SGI/PPI
  group 1, priorities 80h, GICD_CTLR 1, GICC_CTLR 1D9h, PMR 80h, BPR 7)
  and include/exosphere/gic.hpp (224 interrupt ids);
  include/exosphere/secmon/secmon_memory_layout.hpp (the device windows
  Exosphère maps: the GIC's distributor at 5004_1000h and CPU interface at
  5004_2000h, the flow controller at 6000_7000h, the exception vectors at
  6000_F000h, SysCtr0 at 700F_0000h).
  For the eMMC, the SMMU and the keys, the same commit read 2026-12-05:
  libraries/libmesosphere/source/board/nintendo/nx/kern_k_device_page_table.cpp
  (the SMMU's tables: 34-bit device and physical addresses, an entry's
  bits 31 readable, 30 writable, 29 non-secure, 28 a table; 4 MiB pages
  in the directory by bits 31:22, 4 KiB pages in a table by bits 21:12;
  SMMU_PTB_ASID and SMMU_PTB_DATA; a client's ASID register's bit 31 and
  its ASID by byte per 4 GiB for the HS clients), libraries/libvapours
  include/vapours/tegra/tegra_mc.hpp (the SMMU registers' offsets and each
  client's ASID register: SDMMC1A-4A A94h-AA0h, SE ABCh),
  libraries/libstratosphere/source/spl/impl/spl_api_impl.cpp (spl's
  device address space for the SE, its work buffer from 8000_0000h),
  exosphere/program/source/smc/secmon_smc_aes.cpp (ComputeAes takes
  linked lists in that space; GenerateAesKek and GenerateSpecificAesKey
  use the device key slot for generation 0 on Erista),
  fusee/program/source/fusee_key_derivation.cpp (DeriveKeysErista: the
  keyblob key from the TSEC key and the SBK in slot 14, the device key
  from it; its sources are the keys file's keyblob_key_source_00 and
  per_console_key_source), libraries/libstratosphere/source/diag
  diag_assertion_impl.cpp (an abort stores to a magic address, x27, with
  the Result in x0) and ams/ams_environment.os.horizon.cpp (a crashed
  process waits for bpc:ams), stratosphere/ams_mitm bpc_ams_module.cpp
  (ams_mitm's named port bpc:ams), and libvapours results/fs_results.hpp
  (FS results: FatFileSystemCorrupted 4681-4699, TargetNotFound 1002).
  libraries/libvapours/source/sdmmc/impl/sdmmc_mmc_device_accessor.cpp
  (the order Horizon's FS brings an eMMC up in: CMD0, CMD1 until ready in
  sector mode, CMD2, CMD3, CMD9 with SPEC_VERS 4 or more, CMD7, CMD16,
  SWITCH for the bus width, EXT_CSD, HS200 tuning or HS).
  The tag 1.12.2 (commit `4e3f37038d9e82dde7054897213ab32b2ecf651f`, the
  release that the lle boot runs), read 2026-12-05:
  libraries/libstratosphere/source/i2c/driver/board/nintendo/nx/impl/i2c_bus_accessor.cpp
  (the packet-mode driver of Horizon's system modules: the interrupt
  mask for a send and a receive, a receive that waits for the interrupt
  and then takes FIFO_STATUS's words, a time-out that becomes BusBusy
  after its retries, the FIFOs' flush polled until its bits are 0) with
  impl/i2c_i2c_session_impl.cpp, libvapours include/vapours/tegra/tegra_i2c.hpp
  (FIFO_CONTROL's trigger fields 4:2 and 7:5; INTERRUPT_MASK and
  INTERRUPT_STATUS's bits 0-7 and 11) and results/i2c_results.hpp (the
  module 101; BusBusy 2, so 2101-0002, 465h);
  stratosphere/boot/source: boot_main.cpp (the order of boot's work),
  boot_check_clock.cpp (PLLU_BASE C0h and UTMIP_PLL_CFG0 480h of CAR
  checked against the USB clocks, a reboot to the payload when they
  differ) and boot_power_utils.cpp (that reboot: IRAM cleared through
  the secure monitor, fusee copied to 4001_0000h, the reboot asked);
  boot_display.cpp (the splash's framebuffer, 768 x 1280, in a device
  address space attached to DeviceName_Dc; FinalizeDisplay waits for 5
  increments of the sync point at 5000_30A4h) with
  boot_display_config.inc (DC_CMD_CONT_SYNCPT_VSYNC: sync point 9
  enabled); libmesosphere kern_k_device_page_table.cpp (DeviceName_Dc
  is the client MC_SMMU_DC_ASID) and libvapours tegra_mc.hpp
  (MC_SMMU_DC_ASID 240h).
  For ldr:ro (src/os/horizon/service/ldr.lisp), master at commit
  `7945d7ab50311bb97c9d491bd83e429378d5f60b`, read 2026-12-07:
  stratosphere/ro/source/impl/ro_service_impl.cpp (each command's checks
  and results in their order: InvalidAddress, InvalidSize, TooManyNrr and
  TooManyNro, InvalidProcess and InvalidSession, NotRegistered and
  NotLoaded; 0x40 NRRs and 0x40 NROs a process; ValidateNro's header
  checks, then the hash among the registered NRRs' (NotAuthorized), then
  the module id (AlreadyLoaded); the BSS size's result InvalidNro before
  23.0.0; the text, the read-only data, and the data with the BSS as the
  three ranges of SetNroPerms) and ro_nrr_utils.cpp (ValidateNrr: the
  magic (InvalidNrr), the size (InvalidSize), the key generation and the
  signatures (NotAuthorized), the program id's pattern under the
  certification's mask (NotAuthorized), the program id (InvalidNrr), the
  kind from 7.0.0 (InvalidNrrKind); the NRR mapped into the process as
  code memory, OutOfAddressSpace when no map is made).
  For tools/emummc's PRODINFO, the commit 927c5fcb read 2026-12-08:
  stratosphere/ams_mitm/source/amsmitm_prodinfo_utils.hpp and .cpp (the
  calibration binary's 8000h bytes, its 40h-byte header: "CAL0", version,
  body size, model, update count, the CRC-16 at 1Eh, the body's SHA-256 at
  20h; the CRC-16's table and 55AAh; the blocks it checks and their
  offsets and sizes, the SSL certificate's hash over its size, its blank
  serial number XAW00000000000 and blank calibration, the device id at C6h
  of a device certificate) and fs_mitm/fsmitm_calibration_binary_storage.cpp,
  libraries/libstratosphere/source/cal: cal_crc_utils.cpp (the same
  CRC-16, a block's CRC in its last two bytes), cal_fs_utils.cpp and
  cal_battery_api.cpp (the battery lot 20h at 2CE0h, the version 10h at
  4310h), source/settings/settings_serial_number.cpp, include/stratosphere/settings
  factory/*.hpp and system/settings_region.hpp, settings_product_model.hpp
  (the serial number's 18h bytes, the certificates' sizes, ConfigurationId1's
  1Eh, the region codes 0-5, the product model 1 Nx), libvapours
  results/settings_results.hpp and cal_results.hpp;
  exosphere/program/source/smc/secmon_smc_aes.cpp
  (GenerateSpecificAesKeyImpl: below the fuses' patch version Odnx02A2 the
  key is the calibration's secure data, AES-CTR with the device key slot
  over zeros from SecureDataCounters' calibration counter, the second half
  XORed with SecureDataTweaks' calibration tweak; from it, AES-D with the
  device master key of CalibrationKeySource, then of the key source) and
  libraries/libexosphere/source/fuse/fuse_api.cpp, fuse_registers.hpp and
  include/exosphere/fuse.hpp (GetPatchVersion: FUSE_SOC_SPEEDO_1_CALIB,
  138h of the fuses, with the SoC type at bit 12; Odnx02A2 Erista 7Fh).
  The patched path was checked against a console's keys file: it gives
  the file's bis_key_00, the secure data does not.
  For the eTicket device key, the same commit read 2026-12-08:
  libraries/libstratosphere/include/stratosphere/spl/impl/spl_es_interface.hpp,
  spl_crypto_interface.hpp and spl_general_interface.hpp (spl:es commands
  2 GenerateAesKek, 3 LoadAesKey, 11 IsDevelopment, 17 LoadEsDeviceKey),
  source/spl/impl/spl_api_impl.cpp (LoadEsDeviceKey's mode
  DecryptAndStoreEsDeviceKey) and exosphere/program/source/smc:
  secmon_smc_aes.cpp (GenerateAesKekImpl: the static source, KeyTypeSources
  XOR SealKeyMasks, under the master or device master key of the
  generation, then the kek source, sealed with the per-boot key;
  ValidateDeviceUniqueDataSize, 130h to 240h; DecryptDeviceUniqueDataImpl:
  the import of d at 0 and n at 100h) and secmon_smc_device_unique_data.cpp
  and .hpp (the IV, AES-CTR, 8 padding bytes and the big-endian device id,
  the GMAC of the plain bytes; the device id's low 56 bits against the
  fuses), with libexosphere fuse_api.cpp GetDeviceId and CompressLotCode.
  The data key, D(D(D(master_key_00, KeyType Default XOR the
  ImportEsDeviceKey mask), eticket_rsa_kekek_source),
  eticket_rsa_kek_source), was checked equal to a console's keys file's
  eticket_rsa_kek, and that file's eticket_rsa_keypair is d, n, e (210h).
  Read again at commit `3e8915011e1de89f595462d929c1cc3294470896`
  (2026-11-13), for facts only:
  libraries/libmesosphere/include/mesosphere/kern_kernel.hpp
  (ApplicationMemoryBlockSlabHeapSize, the application's 20000 memory
  blocks) and source/kern_k_system_resource.cpp (a process with a secure
  system resource takes its memory blocks from that resource's pages):
  src/os/horizon/kernel/vmem.lisp's VM-LIMIT.
  Read 2026-12-22 at `3e89150` (2026-11-13), for facts only:
  libraries/libvapours/include/vapours/tegra/tegra_pmc.hpp (the PMC's
  scratch registers and SEC_DISABLE, 2 to 8: the offsets),
  libraries/libexosphere/source/pmc/pmc_api.cpp (which bits lock which
  SECURE_SCRATCH; the random words written and read back at the secure
  monitor's start), source/se/se_aes.cpp and se_rsa.cpp (a slot's rights
  written as ~flags), include/exosphere/se/se_common.hpp (AllLockKek) and
  exosphere/program/source/boot/secmon_boot_setup.cpp (KEYUSE cleared on
  the slots that it goes on using): src/dev/soc/tegra/se.lisp and
  src/sys/nx/soc. Also tegra_mc.hpp (the memory controller's
  carve-outs and their REG_CTRLs, SECURITY_BOM_HI):
  src/dev/soc/tegra/mc.lisp.

- **[HEKATE]** CTCaer and contributors. hekate, the Nintendo Switch
  bootloader, and its BDK, https://github.com/CTCaer/hekate, GPL-2.0-only,
  commit `8e1392df4569ac501a115867056b13c361429e9e` (2026-11-11). Read for
  facts only: the T210's memory map (bdk/soc/t210.h), and the registers and
  the order in which its drivers write and wait on them: I2C (bdk/soc/i2c.c),
  GPIO (bdk/soc/gpio.c), MC and EMC (bdk/mem/mc.c, sdram.c), SDMMC and the SD
  card (bdk/storage/sdmmc_driver.c, sdmmc_t210.h, sd.c, sd_def.h), the eMMC
  (bdk/storage/mmc_def.h: the MMC commands, R1's SWITCH_ERROR, the
  EXT_CSD's byte offsets, SWITCH's access modes and PARTITION_CONFIG's
  access field; emmc.c), the
  display controller and DSI with the panel ids (bdk/display/di.c, di.h),
  the SE (bdk/sec/se.c, se_t210.h), the TSEC (bdk/sec/tsec.c, tsec_t210.h),
  the board's I2C parts and their addresses (bdk/power, bdk/thermal), the
  payload's load address (bdk/memory_map.h). Used by src/dev/bus/i2c,
  src/dev/io/gpio, src/dev/soc/tegra and src/sys/nx/soc; nothing of its code is
  in xspe. Read again 2026-12-05 (the same commit): bdk/soc/t210.h's host1x
  (HOST1X_BASE 5000_0000h, HOST1X_CH0_SYNC_BASE 2100h, the sync points
  from F80h in it, SYNCPT_9 at 24h of them) and bdk/display/di.h
  (DC_CMD_GENERAL_INCR_SYNCPT 00h: index 7:0, condition 15:8, the
  condition COND_REG_WR_SAFE 3; DC_CMD_CONT_SYNCPT_VSYNC 28h: index
  7:0, ENABLE 8). Used by
  src/dev/soc/tegra (host1x.lisp) and src/sys/nx/soc.
  Read 2026-12-22 at v6.5.5: bdk/soc/pmc_t210.h (the PMC's scratch
  registers and SEC_DISABLE: the offsets) and bdk/mem/mc_t210.h (the
  carve-outs' registers). Used by src/sys/nx/soc and src/dev/soc/tegra.

- **[GICV2]** Arm Limited. *ARM Generic Interrupt Controller Architecture
  Specification, GIC architecture version 1.0 and 2.0*, ARM IHI 0048B.b,
  2013. https://developer.arm.com/documentation/ihi0048/b/ *(unverified:
  not read here; the rules src/dev/irq/gic states are from memory where
  [FREEBSDGIC] and [AMS] do not confirm them)*. The distributor, the CPU
  interface, the Security Extensions' banking and views, IAR's special
  ids, the binary points, EOImode.
- **[GIC400TRM]** Arm Limited. *CoreLink GIC-400 Generic Interrupt
  Controller Technical Reference Manual*, revision r0p1, ARM DDI 0471B,
  2012. https://developer.arm.com/documentation/ddi0471/b/ *(unverified:
  not read here)*. GICD_IIDR 0200143Bh, GICC_IIDR 0202143Bh, 5 priority
  bits, LSPI 31, the PPIs level-sensitive.
- **[FREEBSDITIMER]** The FreeBSD Project. freebsd-src, branch releng/15.0 at
  commit 2b7df8c16dc7 (BSD-2-Clause), read on GitHub 2026-12-11.
  sys/kern/kern_time.c's kern_setitimer: an ITIMER_PROF or ITIMER_VIRTUAL
  value or interval shorter than one tick becomes one tick.
  sys/kern/kern_clock.c's hardclock_itimer: ITIMER_PROF falls by tick x cnt
  in one call, which sets one pending SIGPROF (ast_prof), not cnt of them.
  sys/sys/signal.h: SA_RESTART under `__XSI_VISIBLE || __POSIX_VISIBLE >=
  200809`, SIGPROF under `__XSI_VISIBLE` alone (lines 115-120). Used by
  tools/btil/src/prof.c (a sample weighs its CPU time; _XOPEN_SOURCE 700).
- **[FREEBSDGIC]** The FreeBSD Project. FreeBSD 15.1-RELEASE-p6,
  sys/arm/arm/gic_common.h and gic.c (BSD-2-Clause), as installed in
  /usr/src of the build machine. The GICv2 register offsets (GICD_* and
  GICC_*), the ICFGR trigger bit (1: edge), GICD_TYPER's ITLinesNumber and
  SecurityExtn (bit 10). Used by src/dev/irq/gic.
- **[FREEBSDDT]** The Linux kernel's device trees as FreeBSD 15.1-RELEASE-p6
  carries them, sys/contrib/device-tree/src/arm64/nvidia/tegra210.dtsi
  (GPL-2.0), as installed in /usr/src of the build machine. Read for
  facts only: the T210's shared interrupt numbers (SDMMC1-4 SPI 14, 15,
  19, 31; the DC 73; the GPIO banks 32-35, 55, 87, 89, 125; I2C1-6 38,
  84, 92, 120, 53, 63; the DFLL at 7011_0000h; UART-A to D 36, 37, 46,
  90, read 2026-12-08; the APB DMA at 6002_0000h, 1400h bytes, its
  channels' interrupts SPI 104 to 135). Used by src/sys/nx/soc.

- **[LINUXHOST1X]** The Linux kernel, tag v6.12 (GPL-2.0), read
  2026-12-06 for facts only: drivers/gpu/host1x/hw/hw_host1x05_uclass.h
  (INCR_SYNCPT: INDX 7:0, COND 15:8) and drivers/gpu/host1x/hw/channel_hw.c
  (the condition 4 used "to ensure engine is idle"). No other condition
  of INCR_SYNCPT has a name in this tree, nor in drivers/gpu/drm/tegra
  dc.h or dc.c. Used by src/sys/nx/soc.

- **[LINUXFUSE]** The Linux kernel, tag v6.12 (GPL-2.0), read 2026-12-07
  for facts only: drivers/soc/tegra/fuse/tegra-apbmisc.c (SHA-256
  a9426887868b5667e32cb857e513f702f26cf1cbf5088febb422deeb47ff7de7):
  HIDREV's chip (15:8), major (7:4) and minor (19:16) revisions, a minor
  revision of 1 named A01, 2 A02, 0 unknown. With [NXDMESG]'s line "Tegra
  Revision: A02 SKU: 131": the model's HIDREV, src/sys/nx/soc.

- **[LINUXRTC]** The Linux kernel, tag v6.12 (GPL-2.0), read 2026-12-06
  for facts only: drivers/rtc/rtc-max77686.c (the MAX77620's RTC at I2C
  address 68h, UPDATE0's UDR bit 0 and RBUDR bit 4, the 16000 us that
  the driver waits after an update request on the MAX77620) and
  include/linux/mfd/max77686-private.h (the RTC registers 00h-0Dh of
  the MAX77686, 05h reserved there). Used by src/dev/bus/i2c (parts.lisp).
  The MAX77620 datasheet (Maxim, now Analog Devices) is not read: its
  pages refuse automated clients.

- **[LINUXPPC]** The Linux kernel, tag v6.12 (GPL-2.0),
  arch/powerpc/include/asm/reg.h
  (https://raw.githubusercontent.com/torvalds/linux/v6.12/arch/powerpc/include/asm/reg.h,
  SHA-256 af16e1eeb6f9247bf1e7f36661c7f8401407b5a9e3daee052bb462f580edb546), read
  2026-12-19 for facts only: the Cell's implementation SPR numbers (HID0
  0x3F0, HID1 0x3F1, HID4 0x3F4, HID5 0x3F6, HID6 0x3F9, TSC_CELL 0x399,
  CTRLF 0x088, CTRLT 0x098), where the Cell documents are not at hand.
  Used by src/isa/ppc/oea64.lisp.
- **[LINUXSPI]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/spi/spi-tegra114.c
  (https://raw.githubusercontent.com/torvalds/linux/v6.12/drivers/spi/spi-tegra114.c,
  SHA-256 b552afa81249d5c9028c102220b008a3c6c956a9a10618fe8bd9b7a91eab6d26), read
  2026-12-08 for facts only: DMA_CTL's IE_TX (28) and IE_RX (29), which
  the T210 TRM's register table leaves out; RX_FIFO_FULL_COUNT and
  TX_FIFO_EMPTY_COUNT as the words held and the room left
  (tegra_spi_read_rx_fifo_to_client_rxbuf,
  tegra_spi_fill_tx_fifo_from_client_txbuf); INTR_MASK's bits cleared to
  enable the interrupts (tegra_spi_setup); RDY written back to clear it.
  Used by src/dev/soc/tegra/spi.lisp.

- **[LINUXSERTEGRA]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/tty/serial/serial-tegra.c (SHA-256
  6125dc3a3a68b7586cbe88fad4f5d2ac1c99cb0d971f64e3087ffe0efbbe23a7),
  read 2026-12-08 for facts only: TEGRA_UART_FIFO_SIZE 32, the ISR's
  decoding of IIR (the RX timeout and EORD with the RX data), the IER
  bits it sets for DMA and PIO receive, RX_FIFO_CFG. Used by
  src/dev/soc/tegra/uart.lisp.

- **[LINUXAPBDMA]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/dma/tegra20-apb-dma.c (SHA-256
  49e5becd7b7c068b0abd3edb2b99975fe8b7c82c0ea36226e93de06d2ff6f693),
  read 2026-12-08 for facts only: WCOUNT as the length in bytes less 4
  (tegra_dma_prep_wcount), the count WORD_TRANSFER gives
  (get_current_xferred_count), IRQ_MASK_SET at 20h, ISE_EOC written back
  to clear it. Used by src/dev/soc/tegra/apbdma.lisp.

- **[LINUXXHCITEGRA]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/usb/host/xhci-tegra.c (SHA-256
  e88bf58fe4d69e83b0f55a35c3366b9bbac23fc1c75ff19bafcf23e06e0446c4),
  read 2026-12-09 for facts only: the CSB window of the host's PCI
  config (ARU_C11_CSBRANGE 41Ch, the page at 800h), the Falcon's
  registers (FALCON_CPUCTL 100h: STARTCPU, HALTED, STOPPED), the L2IMEM
  load (MP_ILOAD_ATTR, BASE_LO/HI, L2IMEMOP_TRIG, its RESULT's VLD) and
  the wait for USBSTS's CNR after the start
  (tegra_xusb_load_firmware_rom). Used by src/dev/soc/tegra/xusb.lisp.

- **[LINUXXUSBPHY]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/phy/tegra/xusb-tegra210.c (SHA-256
  3baceab155bada7c821eb75f4eb50e851d4f88271f320224fd95817099cc991b),
  read 2026-12-09 for facts only: the order of a UPHY PLL's bring-up
  (tegra210_pex_uphy_enable: enable and wait for LOCKDET_STATUS,
  CAL_EN and wait for CAL_DONE, RCAL_EN and wait for RCAL_DONE). Used by
  src/dev/soc/tegra/xusb.lisp.

- **[LINUXXUDC]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/usb/gadget/udc/tegra-xudc.c (SHA-256
  4d16eff07beae6f3399d57f459355079162f9d824f0b5c532e399a2e21166143),
  read 2026-12-09 for facts only: the device controller's EP_HALT (50h),
  EP_PAUSE (54h), EP_RELOAD (58h), EP_STCHG (5Ch) and the waits on them
  (ep_reload, ep_pause, ep_halt). Used by src/dev/soc/tegra/xusb.lisp.

- **[L4TBM92]** The Switch's L4T kernel, CTCaer/switch-l4t-kernel-4.9
  (branch linux-dev at 2d0059fd3167a8df756de2aa0489d4aa70a9fc15, GPL-2.0),
  drivers/misc/bm92txx.c (SHA-256
  8530a8f5ad640eb4690f219b23c326ec521231f7ce46e16ad039f1540e8fe146),
  read 2026-12-09 for facts only: the BM92T's ALERT_STATUS bits
  (ALERT_CMD_DONE, bit 2), STATUS1's LASTCMD field (6:4, 0 complete), the
  command codes (SYS_RESET_CMD 0D0Dh) and the read that clears the alerts
  (bm92t_system_reset_auto). Used by src/dev/bus/i2c/parts.lisp.

- **[L4TDTS]** The Switch's L4T device trees, CTCaer/switch-l4t-platform-t210-nx
  (branch linux-dev at cf785c4c176499b301170d79fe57b77f365b73cd, GPL-2.0),
  kernel-dts/nx-platforms/tegra210-odin-pmic.dtsi, read 2026-12-09 for
  facts only: the BM92T's I2C address (18h) and its interrupt pad,
  TEGRA_GPIO(K, 4). Used by src/sys/nx/soc/soc.lisp.

- **[LINUXBTBCM]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/bluetooth/btbcm.c (SHA-256
  1f0dd857d78e68277576f066689c208f72e0ae4dee8e6d3eb89d2b7ecebb755a) and
  btbcm.h (SHA-256
  43ab94feac41161ff6adca55002b5494117da72b968a41c972144d92b51d574e), read
  2026-12-08 for facts only: the vendor commands Write BD_ADDR (FC01h),
  the PCM settings (FC1Ch, FC1Dh), Download Minidriver (FC2Eh), the patch
  download as Write RAM (FC4Ch) records then Launch RAM (FC4Eh), the
  return lengths btbcm checks, and the subversion table (2230Fh is the
  BCM4356A2; the Switch's 2409h is not in it). Used by src/dev/net/bt.

- **[LINUXSDIO]** The Linux kernel, tag v6.12 (these files are GPL-2.0-or-later),
  include/linux/mmc/sdio.h (SHA-256
  c2657f975c3f38c5c1071c63c7638913cc227296794010d3745d15e1fe414cbe),
  drivers/mmc/core/sdio.c (SHA-256
  8d987907e9ec106d3b3eab4b99bd8f368448acd0af62244b486d25205044b5f7) and
  sdio_ops.c (SHA-256
  23e6cd52c802263e69e95eacc4054a9afcd751da746ef6fa53f8312f93a7aa29), read
  2026-12-23 for facts only: the commands of an SD card with IO functions
  (CMD5, CMD52, CMD53), their arguments and responses, and the numbers of
  function 0's registers. Used by src/dev/storage/sdcard/sdio.lisp.

- **[LINUXSSB]** The Linux kernel, tag v6.12, read 2026-12-23 for facts only,
  no code taken: drivers/ssb/sdio.c (SHA-256
  95a69140000a340d1d3e423b88b7fca83c83cd11e17b7423197f2b3b0ec85095) and
  scan.c (SHA-256
  0d56d396aad9fd2b4543e4d435e05841f04973ac106aa00285d743fb7334f5be), both
  "GNU/GPL"; include/linux/ssb/ssb_regs.h (GPL-2.0, SHA-256
  0dae88c2296d4fcbf7e0b4664b5f3ab00b11a7f3b4011ce0635408868f634e44),
  ssb_driver_chipcommon.h (GPL-2.0-only, SHA-256
  63daccd1ad68b321a229c7b61d3c16eae985c6de9c8a843d663bdcc2e0006eeb);
  include/linux/mmc/sdio_ids.h (GPL-2.0, SHA-256
  26a7853e7eee97104bda55f1d64fb3e381aa6632d20e7097252713c005c1c358). How an
  SD card's IO function reaches the chip's backplane, the words that say who
  a core is, the tuples of the card's description, its maker's and card's
  numbers. Used by src/dev/net/wlan.

- **[LINUXB43]** The Linux kernel, tag v6.12, read 2026-12-23 for facts only,
  no code taken: drivers/net/wireless/broadcom/b43/main.c (GPL-2.0-or-later,
  SHA-256 8038c05badeb8aa4288d7ffb250114aa0154cdb64c98b62c58da824cd96ca199)
  and b43.h (GPL-2.0, SHA-256
  538e144403fbaa90de37bdcec6a135aa99c7ec9dc54bde6f7fa0dd33eaaaa0ba). The
  numbers of the wireless core's registers, how its memory is addressed, and
  the check that a driver makes of them. Used by src/dev/net/wlan.

- **[WIILOGS]** Two Wii consoles' own Linux boot logs, read 2026-12-23
  through a page reader: `pastebin.com/2ZkQHycB` (the four cores with their
  numbers, revisions and vendor; the card's tuples by length) and a thread of
  the b43 list, `yhbt.net/lore/all/CAHsu+b9XNO5roFZNETAgs8_5OLymCaKNcTU1XUsc2
  fXBu+4kpg@mail.gmail.com` (the chip's number, revision and package). The
  PHY's and the radio's revisions are in neither: they are from logs of PCI
  cards with the same chip, such as `ubuntuforums.org/showthread.php?t=910727`.
  Used by src/dev/net/wlan.

- **[LINUXHCIBCM]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/bluetooth/hci_bcm.c (SHA-256
  dade33a665826c1002d7604b1683978a87886f364fbe220ea13418b6ab404183), read
  2026-12-08 for facts only: Update UART Baud Rate (FC18h: two zero
  bytes, then the rate, 32 bits), the sleep mode (FC27h) and FC45h. Used
  by src/dev/net/bt (bcm.lisp).

- **[LINUXHCIH]** The Linux kernel, tag v6.12 (GPL-2.0),
  include/net/bluetooth/hci.h (SHA-256
  a81264acec08d0beafef1f3675a990af4f8f2455d586a45fb5e2e2b619160115), read
  2026-12-08 for facts only: the opcodes' and events' numbers, as a
  cross-check of [BTCORE54]. Used by src/dev/net/bt.

- **[WSBTVENDOR]** Wireshark, tag v4.4.2 (GPL-2.0-or-later),
  epan/dissectors/packet-bthci_vendor.c (SHA-256
  f6e778ab76f6d2a4c973e927743dec57f6cf835611e21553688af898331cb746),
  read 2026-12-09 for facts only: the Broadcom vendor opcodes it names
  (BROADCOM_OPCODE_VALS); FD98h is not among them. Used by src/dev/net/bt
  (bcm.lisp).

- **[BTCORE54]** Bluetooth SIG. *Bluetooth Core Specification*, version
  5.4 (2023-01-31), PDF, SHA-256
  e1d3387a37f5ed580126642e7ca9c138f515a71bd94991928168ad888430a360, read
  2026-12-08. Vol 4 Part A (UART transport: 2 the packet indicators, 3
  RS232 and the null-modem RTS/CTS, 4 error recovery by HCI_Reset); Part
  E 4.5 (an unknown command answered with 01h), 6.27 (the
  Supported_Commands bits), 7.1-7.8 (the commands, their parameters,
  return values and defaults: page timeout 2000h, connection accept
  timeout 1F40h, the scan activities, the default event mask
  00001FFFFFFFFFFFh), 7.7 (the events: Inquiry Complete, Command
  Complete, Command Status, Hardware Error). Used by src/dev/net/bt (hci.lisp).

- **[LINUXLSM6DSX]** The Linux kernel, tag v6.12 (GPL-2.0),
  drivers/iio/imu/st_lsm6dsx/st_lsm6dsx_core.c (SHA-256
  1aed297a428ac90bea9e241d56eff90b7f9dbe702bdb37e47773db50266554f7), read
  2026-12-08 for facts only: the LSM6DS3H's entry, WHO_AM_I 69h, CTRL1_XL
  (10h) ODR 7:4 and FS 3:2 (00 0.061, 10 0.122, 11 0.244, 01 0.488
  mg/LSB), CTRL2_G (11h), CTRL3_C (12h) SW_RESET 0, BDU 6, BOOT 7: the
  same fields as [LSM6DS3]'s. Used by src/dev/bus/spi (parts.lisp).

- **[LSM6DS3H]** STMicroelectronics. *LSM6DS3H: iNEMO inertial module:
  always-on 3D accelerometer and 3D gyroscope*, datasheet, DocID028370
  Rev 4, February 2016. st.com's copy is gone (its page answers 404); the
  copy read, 2026-12-08, is https://datasheet.chipsmall.com/LSM6DS3HTR/662115.pdf
  (SHA-256 497d1ebab373ed89bc079027ccf59495231da1cf3713bc8198a54a7f1c29f76b),
  its first 26 of 104 pages: 4.1 Table 3 (LA_So 0.061, 0.122, 0.244,
  0.488 mg/LSB at +-2, 4, 8, 16 g; G_So 4.375 to 70 mdps/LSB) and 4.3
  Table 5 (16 LSB/°C, 0 LSB at 25 °C). Its register map (section 8) was
  not read: [LSM6DS3]'s is used. Used by src/dev/bus/spi (parts.lisp).

- **[LSM6DS3]** STMicroelectronics. *LSM6DS3: iNEMO inertial module:
  always-on 3D accelerometer and 3D gyroscope*, datasheet, DocID026899
  Rev 10, August 2017, https://docs.arduino.cc/resources/datasheets/LSM6DS3-datasheet.pdf
  (SHA-256 fe0f148006f671402b93f3625ed6574cdbd7ce720b4c1e2239ee0e371ed1919d),
  read 2026-12-08: 6.2 (the SPI protocol: RW in bit 0 of the command,
  the address, IF_INC), 8 Table 16 (the register map, which registers are
  r/w, the reset values: WHO_AM_I 69h, CTRL3_C 04h, CTRL9_XL and
  CTRL10_C 38h) and 9 (CTRL1_XL, CTRL2_G, CTRL3_C, CTRL9_XL, CTRL10_C,
  STATUS_REG, the outputs, FIFO_STATUS1-4). The LSM6DS3, not the
  LSM6DS3H of the Switch: the H's own map is *unverified* beyond
  [LINUXLSM6DSX]. Used by src/dev/bus/spi.

- **[COREBOOT210]** coreboot, tag 4.11,
  src/soc/nvidia/tegra210/include/soc/clk_rst.h and clst_clk.h
  (GPL-2.0), https://github.com/coreboot/coreboot/tree/4.11, read
  2026-12-06 for facts only: CAR's PLLX_HW_CTRL_CFG at 548h, with no
  bits named. Used by src/sys/nx/README.md (the pcv stop).

- **[LINUXDFLL]** The Linux kernel, tag v6.12,
  drivers/clk/tegra/clk-dfll.c (GPL-2.0),
  https://github.com/torvalds/linux/blob/v6.12/drivers/clk/tegra/clk-dfll.c,
  read 2026-12-05. Read for facts only: the DFLL's registers (DFLL_CTRL
  00h and its modes, DFLL_FREQ_REQ 14h and its fields, DFLL_MONITOR_CTRL
  28h with the source FREQ 6, DFLL_MONITOR_DATA 2Ch with VAL 15:0 and
  NEW 16), the DVCO's rate as MULT x (the reference / 2)
  (DVCO_RATE_TO_MULT) and the monitor's unit, 4 cycles of the reference
  (REF_CLK_CYC_PER_DVCO_SAMPLE, dfll_calc_monitored_rate), the
  reference's 51 MHz (REF_CLOCK_RATE) and the sample period, DFLL_CONFIG
  04h's DIV = reference / (sample rate x 32) (dfll_set_default_params).
  It does not say how MONITOR_DATA's NEW clears, nor how long the
  closed loop takes to lock. Used by src/dev/soc/tegra (dfll.lisp).

- **[GCCINT11]** Free Software Foundation. *GNU Compiler Collection (GCC)
  Internals*, for GCC 11.1.0, section 18.15 "Condition Code Status" with
  18.15.1 "Representation of condition codes using (cc0)" and 18.15.2
  "Representation of condition codes using registers",
  https://gcc.gnu.org/onlinedocs/gcc-11.1.0/gccint/Condition-Code.html.
  The last release whose manual documents cc0: the implicit condition code
  ("all instructions can have an implicit clobber of the condition codes";
  "In the past the definition and use were always adjacent") and its
  replacement, condition codes in registers of a `MODE_CC` mode chosen per
  comparison by `SELECT_CC_MODE`. docs/norm.md, topic 2 (flags as
  registers).
- **[GCCCC0]** Segher Boessenkool. "Remove CC0", GCC commit
  `bd1cd0d0e0fecc6ac8632c266591767392480746` (2021-05-04; read on the
  gcc-mirror/gcc GitHub mirror,
  https://github.com/gcc-mirror/gcc/commit/bd1cd0d0e0fecc6ac8632c266591767392480746),
  in GCC 12's development: "This removes CC0 and all directly related
  infrastructure"; `CC_STATUS`, `NOTICE_UPDATE_CC` and friends deleted and
  poisoned. docs/norm.md, topic 2.

- **[SHADPS4]** The shadPS4 project, https://github.com/shadps4-emu/shadPS4,
  commit `8317cf44e0ac0a8f2bcde36f369ede568a1bc5a1` (2026-11-29),
  GPL-2.0-or-later. A reference for facts and behaviour only, as [RPCS3] is
  for the PS3: no code is translated from it. Used for: the SELF header
  and segment table, the PS4 ELF extensions (program header and dynamic
  tags, `src/core/loader/elf.h`), module loading, NID strings and the
  library/module ids of imported symbols (`src/core/module.cpp`), the
  relocations the linker applies (`src/core/linker.cpp`); the libraries'
  NIDs, arguments and results (`src/core/libraries/`); the Liverpool's
  PM4 packets and registers (`src/video_core/amdgpu/`). Each use names
  its file (src/os/orbis, src/sys/ps4).
- **[ANYPS5]** AnyPS5, https://github.com/boykopovar/AnyPS5, commit
  `4c882c3a942a3dabbae1870bf67145efe9734c2b` (2026-12-08), GPL-2.0-only:
  a relinker of PS5 executables and implementations of the PS5's system
  libraries, read for facts only, no code taken (src/sys/ps5, src/isa/rdna): the SELF container's two
  magics, its header and segment records (`tools/unwrap_self.py`), the
  Sony ELF program header and dynamic tags
  (`core/relinker/elfpatcher/include/elfpatcher/general/ElfConstants.hpp`),
  the PS5's libraries and their NIDs (`core/libs/prx`), and its view of
  the GPU's ISA as gfx1013 (`tools/gfx1013_isa_forms.txt`,
  `tools/isa_profiles.py`).
  Read at commit `4c882c3a942a3dabbae1870bf67145efe9734c2b` (2026-12-08)
  for src/os/orbis/hle (json.lisp): sce::Json's classes, their sizes,
  offsets and value types, getters' defaults, the parser's and
  serializer's rules and error codes (`core/libs/prx/libSceJson2`).
  At the same commit for services.lisp and dialog.lisp: the user's settings
  (`libSceUserService`), add-on and temporary data (`libSceAppContent`),
  the system service's calls (`libSceSystemService`), the message and web
  browser dialogs' statuses and results (`libSceMsgDialog.native`,
  `libSceWebBrowserDialog`), each its `Export.cpp`.
  At the same commit for json.lisp, dialog.lisp, share.lisp and
  content.lisp: sce::Json's Pair, object iterator, InitParameter2 and
  Initializer (`libSceJson2`); the error, sign-in, VR setup and player
  invitation dialogs, the web dialog's cookies and predetermined content
  and the message dialog's progress bar (`libSceErrorDialog`,
  `libSceSigninDialog`, `libSceVrSetupDialog`,
  `libScePlayerInvitationDialog`, `libSceWebBrowserDialog`,
  `libSceMsgDialog.native`, `libSceCommonDialog/CommonDialog.hpp`);
  sharing (`libSceShare`); the media library's search, export and delete
  (`libSceContentSearch`, `libSceContentExport`, `libSceContentDelete`,
  `SceTypes.hpp`).
  At commit `4c882c3a942a3dabbae1870bf67145efe9734c2b` (2026-12-08):
  libSceAgc's sceAgcInit and its two context-state places
  (`core/libs/prx/libSceAgc/DcbState/src/Init.cpp`,
  `Command/src/RegisterDefaults.cpp`, `tests/Commands.cpp`), the compute
  queue's wait until safe for rendering (`Acb/src/Control.cpp`),
  libSceAgcDriver's AGR submission (`libSceAgcDriver/Submit/src/Dcb.cpp`)
  and its resource registry's result (`Resource/src/Registration.cpp`)
  (src/sys/ps5/hle/agc.lisp, agcacb.lisp, agcdcb.lisp).
  At the same commit: libSceAgc's packet sizes (`Acb/src`, `Cb/src`, `DcbDraw/src`,
  `DcbFlow/src`, `DcbState/src`), the patches' fields (`Patch/src`: the branch's
  then/else slots and cache policy, WRITE_DATA's destinations, RELEASE_MEM's
  GCR_CNTL and event type, the wait's mask), predication over a range and
  the packet info (`Predication/src/Predication.cpp`,
  `Misc/src/PacketInfo.cpp`) (src/sys/ps5/hle/agcpatch.lisp).
  At the same commit: the writers KytyPS5 lacks (`DcbFlow/src`, `DcbState/src`,
  `DcbDraw/src`, `Acb/src`, `Cb/src`, `Command/src/Memory.cpp`, `Command/src/Memset.cpp`:
  ATOMIC_MEM, ATOMIC_GDS, COND_WRITE, CLEAR_STATE's command, the older context
  state op, the marker spans, INDEX_ATTRIBUTES_INDIRECT, the memset's arguments)
  (src/sys/ps5/hle/agccmd.lisp, src/isa/pm4/gfx10.lisp).
  At the same commit: the interpolant values and their four forms
  (`Shader/src/ShaderUtils.cpp`, `Shader/src/InterpolantMapping.cpp`), the GS's
  oversubscription (`Shader/src/GsOversubscription.cpp`), LinkShaders' checks
  (`Shader/src/LinkShaders.cpp`), the semaphore memory, static buffers, the
  default context state and register-default pairs (`Misc/src/Semaphore.cpp`,
  `Misc/src`, `Command/src/RegisterDefaults.cpp`), the workload packets
  (`DcbState/src/Workload.cpp`) and the workload stream registry
  (`libSceAgcDriver/Resource/src/Registration.cpp`) (src/sys/ps5/hle/agcmisc.lisp).
  At the same commit: libSceAgcDriver's submissions, user-data and marker packets, the data NOP,
  the rendering wait's packet, the packet sizes (`Submit/src`, `Execution/include/VideoOutput.hpp`),
  the registry's and the debugger's answers (`Resource/src`, `State/src`, `Unimplemented.cpp`,
  `Export.cpp`), the rings (`State/src/Configuration.cpp`) and the event type (`Eq/src/Query.cpp`)
  (src/sys/ps5/hle/agcdrv.lisp).
  At the same commit: libSceSdma's engines, ring, packet sizes, queue mode, fences and error codes
  (`libSceSdma/Export.cpp`, `include/Api.hpp`) (src/sys/ps5/hle/sdma.lisp).
  At the same commit: libSceVideoOut's events, colour settings, content and mode records, cursors and
  error codes (`libSceVideoOut/src/Output.cpp`, `src/Event.cpp`, `src/Buffer.cpp`, `src/VideoOutDriver.cpp`,
  `InventoryExports.cpp`, `include/VideoOutDriver.hpp`) (src/sys/ps5/hle/vout2.lisp).
  At commit `4c882c3a942a3dabbae1870bf67145efe9734c2b` (the checkout read for these): the audio
  libraries' checks and codes (src/sys/ps5/hle/aout2.lisp, src/os/orbis/hle/audio.lisp):
  `core/libs/prx/libSceAudioOut/src/AudioOut.cpp` (sceAudioOut2Initialize's ALREADY_INITIALIZED,
  sceAudioOutGetPortState's null state, sceAudioOutSetMixLevelPadSpk), and
  `core/libs/prx/libSceAudioIn/Export.cpp` (the open's checks, a port without a device).
  The Orbis HLE of the PS4's and the PS5's
  `core/libs/prx/libSceAudioIn/Export.cpp` (the open's checks, a port without a device;
  sceAudioInAsyncOpen's 128 samples at 48 kHz). The libraries Unity's plugins import:
  `core/libs/prx/libSceAcm/Export.cpp` and `core/libs/SceTypes.hpp` (the ACM's error codes,
  context checks, ReverbInput's layout and its ring's update, the reverb's descriptor size)
  (src/sys/ps5/hle/acm.lisp); `core/libs/prx/libSceGameUpdate/Export.cpp` (the request ids and
  their limit, TOO_MANY_REQUESTS) (src/sys/ps5/hle/gameupd.lisp);
  `core/libs/prx/libSceVideodec2/include/Api.hpp` (the functions' names, by NID)
  (src/os/orbis/hle/vdec2.lisp).
  For the library batches (src/sys/ps5/hle/aout2.lisp, src/os/orbis/hle/audio.lisp,
  ajm.lisp): `core/libs/prx/libSceAudioOut/src` (AudioOut.cpp: the Ex and Sys ports' modes, rates
  and checks, the monitor infos' sizes, the last output time, Outputs; AudioOut2System.cpp,
  AudioOut2Low.cpp, AudioOut2Context.cpp, AudioOut2User.cpp: the low-latency context's limits and
  memory, attributes' checks, speaker info, 3D latency, debug state, supported attributes;
  AudioOut2Mastering.cpp: the mastering's codes and state layouts; AudioOut2SpeakerArray.cpp: the
  speaker array's object, VBAP parameters, ambisonics orders and FuMa channel order and weights);
  `core/libs/prx/libSceAudioIn/Export.cpp` (the HQ, Ex and device opens' checks, gain, mic level
  and mute devices); `core/libs/prx/libSceAjm.native` (`src/Ajm.cpp`: the jobs' sidebands, the
  resample ratio's check, the MP3 header's tables and Xing/LAME fields, the console batch's chunk
  layout and refusals; `src/DriverQueries.cpp`: the queries' flag checks; `Export.cpp` and
  `include/Api.hpp`: the Wwise Vorbis header packet's parameter, layout and codes).
  For libSceNgs2 (src/os/orbis/hle/ngs2.lisp): `core/libs/prx/libSceNgs2.native`
  (`include/Ngs2Types.hpp`: the structures' layouts, error codes, rack ids, waveform types, events,
  state flags, parameter ids; `src/System.cpp`, `src/Rack.cpp`: the options' defaults and checks, the
  infos' layouts, the query ids; `src/Voice.cpp`, `src/Render.cpp`: the events' state changes, the
  blocks' CONTINUE flag, the render's checks; `src/Atrac9.cpp`: the waveform blocks, the frame
  infos, the VAG and RIFF parsers' fields and checks; `Export.cpp`: the module enumerations' guest
  layouts, the streams' option, size, query ids and command checks; `PendingExports.cpp`: the FFT
  work's header, size and twiddle table).
  For libSceAudio3d (src/os/orbis/hle/audio3d.lisp, its speaker arrays in
  src/sys/ps5/hle/aout2.lisp): `core/libs/prx/libSceAudio3d/Export.cpp` (the error codes, the open
  parameters' defaults, layout and checks, the one port and its queue, the beds', objects' and
  attributes' checks, the port's attributes and status, the report handlers' codes, the errors'
  texts, the AudioOut ports through the library).
  For libSceAudioPropagation (src/os/orbis/hle/aprop.lisp):
  `core/libs/prx/libSceAudioPropagation` (`AudioPropagation.hpp`: the error codes, the structures'
  ids, sizes and layouts; `Export.cpp`: the options' checks and the CPU memory's size, the objects'
  and attributes' checks, a source's default info and attributes, the attributes' reset values,
  the paths' and renders' checks, the report handlers' codes).
  For libSceAmpr's AMM buffers, OnCompletion commands and C library exports
  (src/sys/ps5/hle/ampr2.lisp): `core/libs/prx/libSceAmpr/Export.cpp` (the checks, errors, submit
  priorities, usage statistics' values), `core/libs/prx/libkernel/Apr/include/AprCommandBuffer.hpp`
  (the AMM commands' fields and sizes, the range and protection checks) and
  `core/libs/prx/libc/include/SonyCrt.hpp` (fpclassify's values, sinh's (x, y) form, mbstowcs'
  widening, the safe functions' errors).
  At commit `4c882c3a942a3dabbae1870bf67145efe9734c2b` (2026-12-08), the idea and the look of
  its progress map, looked at and not read as code: a treemap of tiles,
  each split into small cells, green done and grey to do, a heading
  "Title: P% (done/total)" a panel, a hover title a tile, badges, and a
  history page of one point a day (its README, `progress.svg`,
  `history.html`). tools/progress (docs/progress.md) has the idea, not its
  code.
  `tools/isa_profiles.py`). The Orbis HLE of the PS4's and the PS5's
  shared libraries (src/os/orbis/hle): libSceNet's error codes, socket
  options, epoll, pool and resolver checks (`core/libs/prx/libSceNet/Export.cpp`);
  libSceFiber's codes and checks, least context, option block magic, info
  block, flags and context fill (`core/libs/prx/libSceFiber/Export.cpp`);
  libSceRudp's codes, checks and their order, options and their first values,
  status reports and least pool (`core/libs/prx/libSceRudp/Export.cpp`);
  libSceRtc's RFC 3339 checks, errors and formatted form, and its date-time
  checks, epochs (Unix, Win32), clocks, DOS time limits, tick sums, RFC 2822
  form and sceRtcParseDateTime's forms and zone names
  (`core/libs/prx/libSceRtc/Export.cpp`); libSceHttp's, libSceHttp2's and
  libSceSsl's error codes and structures, sceHttpUriParse's and
  sceHttpUriEscape's checks (`core/libs/prx/libSceHttp`, `libSceHttp2`,
  `libSceSsl`); libSceRemoteplay's states and errors
  (`core/libs/prx/libSceRemoteplay/Export.cpp`); libSceRandom's limit;
  libkernel's SceKernelModuleInfoEx, sceKernelGetModuleInfoFromAddr's
  flags, __elf_phdr_match_addr and the internal segment information
  (`core/libs/prx/libkernel/Module`).
  At the same commit for the table of the Orbis libraries' functions
  (src/os/orbis/gen/nids.lisp, tools/isagen/onidgen.lisp): the names each library under
  `core/libs/prx/<library>` declares in its `include` headers, and the NIDs of
  its functions known by NID only (`*Unknown_<nid>_nid_no_patch`,
  `*Inventory_<nid>_nid_no_patch`); names and library names only.
  For the Unity plugins' imports: sceNetInetNtop's, sceNetResolverStartAton's,
  sceNetSocketAbort's and sceNetGetSockInfo's checks and SceNetSockInfo's layout
  (`core/libs/prx/libSceNet/Export.cpp`); sceNetCtlGetNatInfo's and sceNetCtlInit's checks
  (`core/libs/prx/libSceNetCtl/Export.cpp`); libSceNpManager's request ids, callback limits and
  codes (`core/libs/prx/libSceNpManager/Export.cpp`); libSceNpWebApi2's push-event checks
  (`core/libs/prx/libSceNpWebApi2/Export.cpp`); libSceNpCommerce's DialogOpen2 checks, its result and
  the PS Store icon calls (`core/libs/prx/libSceNpCommerce/Export.cpp`,
  `core/libs/prx/libSceCommonDialog/CommonDialog.hpp`); libSceNpSessionSignaling's contexts, ids and
  codes (`core/libs/prx/libSceNpSessionSignaling/Export.cpp`, `include/Api.hpp`); libSceNpUtility's
  bandwidth test (`core/libs/prx/libSceNpUtility/Export.cpp`); libSceNpEntitlementAccess's service
  calls (`core/libs/prx/libSceNpEntitlementAccess/Export.cpp`); libSceNpTrophy2's reward icon, trophy
  list and unlock callbacks (`core/libs/prx/libSceNpTrophy2/src/Context.cpp`, `GameInfo.cpp`).
  At commit `4c882c3a942a3dabbae1870bf67145efe9734c2b` for libkernel's PS5 second names (src/sys/ps5/hle
  kalias.lisp, kproc.lisp, ksig.lisp, kpthr.lisp, ksync.lisp, ksys.lisp, kmisc.lisp, kps5.lisp; src/os/orbis/hle
  pthrex.lisp, ksce.lisp): the functions exported again with a `_nid_postfix` and their NIDs
  (`core/libs/prx/libkernel`); the process ids, limits, signals, sigsetjmp and ucontext offsets, kernel and
  named semaphores, kernel timers, barriers and spin locks, sysconf and sysctl values, system version
  strings (`Process`, `Signal`, `Pthread`, `Time`, `System/src/SystemConfiguration.cpp`, `SysExports.cpp`);
  the temperatures, sandbox word, OpenPSID, title workaround, coredump calls and their codes
  (`System/src/ThermalSensors.cpp`, `Sandbox.cpp`, `Process.cpp`, `Coredump.cpp`, `Error.cpp`); the
  direct memory, resident and mapper calls (`DirectMemory/Export.cpp`, `SysExports.Mapper.cpp`).
  At the same commit for libSceNet's other exports, libSceNetCtl and libSceNetCtlAp (src/sys/ps5/hle
  snet5.lisp, src/os/orbis/hle netctl.lisp): the interfaces' names, flags and SceNetInterfaceInfo
  layout, the DNS, sync object, thread, resolver record and memory pool stats layouts, the daemons' and dump
  calls' checks and codes, the IPv4 text forms (parse_ipv4_parts), the DHCP option search (#DnB6WJ91HGg,
  `InventoryExports.cpp`), sceNetIoctl's command checks (`core/libs/prx/libSceNet/Export.cpp`,
  `include/Net.hpp`); NetCtl's callback tables, states, results and codes, NetCtlAp's states, sizes and codes
  (`core/libs/prx/libSceNetCtl/Export.cpp`, `core/libs/prx/libSceNetCtlAp/Export.cpp`).
  At the same commit for libSceHttp (src/os/orbis/hle/http1.lisp): the codes, the objects' option defaults
  and checks, the epoll calls, the cookie jar's limits, Domain rule, default path and SceHttpCookieStats
  layout, the URI build, copy, merge, sweep and unescape checks and sizes, the status line and header field
  parsers' checks and answers, the second NIDs of sceHttpInit and sceHttpTerm and AnyPS5's own
  Aps5HttpClient calls (`core/libs/prx/libSceHttp/Export.cpp`, `src/Options.cpp`, `src/Cookies.cpp`,
  `src/Uri.cpp`, `src/Parse.cpp`, `src/Client.cpp`, `src/HttpErrors.hpp`, `include/Http.hpp`).
  At the same commit for libSceHttp2 (src/os/orbis/hle/http2.lisp): the settings' defaults, the cookie box
  calls and codes, the memory pool stats layout, the WebSocket checks and codes
  (`core/libs/prx/libSceHttp2/Export.cpp`, `Cookies.cpp`, `Transport.hpp`, `include/Http2.hpp`).
  At the same commit for libSceSsl (src/os/orbis/hle/ssl.lisp): the connection, verify option, version,
  ALPN, CA list and certificate checks and codes, the NanoSSL key stubs
  (`core/libs/prx/libSceSsl/Export.cpp`, `SslTypes.hpp`).
- **[CXX17]** ISO/IEC 14882:2017, *Programming languages - C++*, 21.6.2
  [new.delete] (the replaceable operators new and delete: the sized,
  nothrow and std::align_val_t forms and their arguments), which
  src/os/orbis/hle/libc.lisp's operators follow; their names mangled as
  the Itanium C++ ABI has them, as the game's imports name them.
- **[MESAREGS]** Mesa 26.3.1 (cpmfile `mesa`, the release tarball),
  `src/amd/registers/gfx103.json` (SHA-256
  `781f3d4aa1e4d00c15fc67db21732521a4619a66480a704fbdbee9f97b0cdfff`), MIT:
  the gfx10.3 (RDNA 2) registers by address and name. Names the registers
  of libSceAgc's register-default tables (src/sys/ps5/hle/agcregs.lisp,
  tools/isagen/agcdefs.lisp): context registers at #x28000, SH at #xB000,
  UCONFIG at #x30000, four bytes each.
- **[MESARSRC]** Mesa 26.3.1 (cpmfile `mesa`, the release tarball),
  `src/amd/registers/gfx10-rsrc.json` (SHA-256
  `ab6deb6cea2daf6ef546b8ae5eff105d5939c9d8cd76a710f9f8064e6a2cf820`), MIT:
  gfx10's resource descriptors by word and field: the V#'s FORMAT (word 3
  [18:12]), the T#'s BASE_ADDRESS, FORMAT, WIDTH, HEIGHT, DST_SEL,
  SW_MODE and TYPE, the S#'s words, and the GFX10_FORMAT enumeration
  (src/isa/rdna/desc.lisp, src/isel/guest-rdna.lisp, src/isel/rdnavk.lisp).
- **[MESAARGS]** Mesa 26.3.1 (cpmfile `mesa`, the release tarball),
  `src/amd/common/nir/ac_nir_lower_intrinsics_to_args.c` (SHA-256
  `9a2bdbbe0b6515d6ed503fd88bf2a2c8640bc25d02cb0136caaddcd3e90ad5fe`), MIT:
  the merged wave info SGPR of a merged (NGG) stage: load_num_subgroups
  reads [31:28] (line 127), the second stage's thread count [15:8] (line
  36). src/isel/guest-rdna.lisp's NGG start.
- **[MESAADDR]** Mesa 26.3.1 (cpmfile `mesa`, the release tarball), AMD's
  addrlib, MIT: `src/amd/addrlib/src/gfx10/gfx10SwizzlePattern.h` (SHA-256
  `9eebab3b83d184ff13ee856c3b6e0d02426d56f70f56bf7f3255c81fbf0c7012`):
  GFX10_SW_64K_S_PATINFO's rows for one pipe and the NIBBLE01, NIBBLE2 and
  NIBBLE3 entries they name, the byte-offset bits of an element in a block of
  the standard swizzles SW_256B_S, SW_4KB_S, SW_64KB_S; and
  `src/amd/addrlib/src/gfx10/gfx10addrlib.cpp` (SHA-256
  `56e014dc21d1369e946a4b3ae954a2ab0aab7918e9dc247d75190c5bfecc0925`),
  ComputeSurfaceInfoMicroTiled: a level-0 surface's pitch is its width
  rounded up to the block's (src/isa/rdna/tile.lisp, STD-TILE-OFFSET).
  The same bits as [KYTYPS5]'s `tile.cpp` (Gen5Standard4KBOffsetInBlock,
  Standard64KBTables), compared term by term.
- **[MESARADV]** Mesa 26.3.1 (cpmfile `mesa`, the release tarball), MIT:
  `src/amd/vulkan/radv_cmd_buffer.c` (SHA-256
  `9b16b6a34da5de1d37515d2d18f52b1d503f5024b91b6e28d3a6af14d789065c`),
  the compute dispatch's parameters (line 15289): RADV sets
  COMPUTE_DISPATCH_INITIATOR.CS_W32_EN for a wave32 program, gfx10 and
  later, and writes the initiator into DISPATCH_DIRECT's last dword;
  `src/amd/vulkan/radv_shader_args.c` (SHA-256
  `edc1841ebd68d9be172d5f69b4a62cf46370860a19c760d51765f07f6fce7f4a`), a
  compute program's initial VGPRs (line 683): the local invocation ids x,
  y, z in three VGPRs unless they are packed; `src/amd/common/ac_gpu_info.c`
  (SHA-256 `26b7e8e8c314d9e87aac7b7a4949a385f37a804c242c9f83ed24fe1ca9fbcb32`),
  line 350: packed only on gfx11 and later (and MI200 compute-only parts).
  src/isel/rdnavk.lisp's compute dispatches, src/isa/pm4/packet.lisp.
- **[MESAPKT3]** Mesa 27.0.0-devel, commit
  `ddccd84425715d8b60525627bcd526800b863235` (2026-11-20), MIT:
  `src/amd/common/sid.h` (SHA-256
  `f94279e574ce92cbcfff628a6f20e004870dd21f7dcecf3b1d291fd5f454c427`),
  PKT3_COPY_DATA's selectors (COPY_DATA_SRC_SEL, _DST_SEL, the register,
  memory, GDS, perf, immediate and timestamp values, COUNT_SEL [16]);
  `src/amd/registers/pkt3.json` (SHA-256
  `af35bfe7b665dbe5794416602c2ad03bfb9417f080b0d99e7aa094b2519f365d`),
  INDIRECT_BUFFER's IB_CONTROL (IB_SIZE [19:0], CHAIN [20], VALID [23]) and
  DMA_DATA's first word and selectors; `src/amd/vulkan/radv_cmd_buffer.c`
  (SHA-256 `0d31e7754f7837a1d232da70eb98a88b274b4d0cbd005f38bf06ef9f641158c3`),
  radv_emit_indirect_buffer (line 12452): SET_BASE of base index 1 with the
  compute shader type for a dispatch, the graphics one for a draw, written
  before each indirect packet. src/isa/pm4/packet.lisp, run.lisp.
- **[ULTRALIB]** ultralib, the decompiled libultra, https://github.com/decompals/ultralib, commit
  `e24c836796df4bf520ff8b11a5c9d2cea3a66cbd` (2026-04-19), read for facts only, no code taken: the instructions
  of libultra's leaf functions (`src/os/getcount.s`, `src/os/getsr.s`: one MFC0 and the return) whose
  patterns src/sys/n64/libultra.lisp declares (:via :match).
- **[OPTN64-SIGS]** [OPTN64] at commit `75bdb30bcc6bd377f81816f1a7f2708c3d9c8b50` (2026-11-29),
  `core/hle/oshle.s`, `hle_sigs`: the words of IDO's `bzero` and `bcopy` in two instruction schedules each, as
  the games of its corpus have them (Paper Mario and Mario Party 3; Ocarina of Time and Super Smash Bros.).
  src/sys/n64/libultra.lisp writes them as the instructions they decode to; the test n64_libultra checks the
  assembler gives exactly those words.
- **[ANYPS5-SIGS]** AnyPS5, https://github.com/boykopovar/AnyPS5, commit
  `4c882c3a942a3dabbae1870bf67145efe9734c2b` (2026-12-08), GPL-2.0-only, read for facts only, no code taken:
  the C++ prototypes of the PS4's and PS5's library functions (`core/libs/prx/*/include/*.hpp`, the
  declarations marked `APS5_VABI`, their typedefs in `core/libs/SceTypes.hpp`), from which a script mapped each
  function's arguments and result to the formal hook types of src/core/hook.lisp in the `defhle` forms of
  src/os/orbis/hle and src/sys/ps5/hle (first; [KYTYPS5]'s `KYTY_SYSV_ABI` definitions and their `LIB_FUNC`
  NIDs, `src/libs`, `src/kernel`, at its commit below, for the functions AnyPS5 does not declare). A prototype
  with a type the script could not map (long double, __int128, a struct by value, an unresolved typedef) was
  not used: that function keeps :u64 arguments.
- **[KYTYPS5]** KytyPS5, https://github.com/KytyPS5/KytyPS5, commit
  `d3e325159e5ce6cdb580c6f6b360430489fd0cda` (2026-12-04), GPL-2.0-only:
  libSceLibcInternal's NIDs as `src/libs/libC.cpp` and libcInternal export them (which C function each
  is), _Execute_once's flag values and call, init_env's parameters, catchReturnFromMain's log-and-return
  (src/os/orbis/hle/libci.lisp);
  a PS5 emulator, read for facts only, no code taken (src/os/orbis,
  src/sys/ps5, src/isa/rdna): libSceAgc's register-default tables
  (`src/libs/agcRegisterDefaults.inc`, SHA-256
  `6b5c2103964ca1e65073c9e1ed687dacb6655404d096e9b919a194d57e0c06ba`, read
  as data by tools/isagen/agcdefs.lisp; every value *unverified*), its
  structures, packets and results (`src/libs/agc.cpp`); the PS5's format of the dynamic section,
  the standard tags of the tables relative to the base and the
  `_1` module and library tags (`src/loader/elf.h`,
  `src/loader/runtimeLinker.cpp`, ParseProgramDynamicInfo, GetDynLibs);
  libSceVideoOut's version 2 buffer attribute and registration, their
  arguments, checks and error codes, and the render-target tile mode of
  every scan-out buffer (`src/graphics/presentation/videoOut.cpp`,
  `src/libs/errno.h`); the scan-out pixel formats
  (`src/graphics/host_gpu/renderer/image/imageInfo.h`,
  VIDEO_OUT_FORMAT_POLICIES); the render-target tiling inside a 64 KiB
  block and the block's size in elements
  (`src/graphics/guest_gpu/tile.cpp`, Gen5RenderTargetOffsetInBlock,
  LOG2_BLOCK_THIN_64KB; `gpu_defs.h`, kRenderTarget = #x1B); the NIDs of
  the libraries' functions (`src/libs/*.cpp`, LIB_FUNC).
  For src/os/orbis/hle (json.lisp): sce::Json's Value layout and value
  types (`src/libs/libJson2.cpp`).
  For src/os/orbis/hle (fiber.lisp) and src/sys/ps5/hle (fiber5.lisp):
  libSceFiber's codes, SceFiberInfo and the NIDs of its functions, among
  them six libkernel ones (`src/libs/libKernel.cpp`, namespace Fiber).
  For src/os/orbis/hle (services.lisp, savedata.lisp, dialog.lisp) and
  src/sys/ps5/hle (videoout.lisp): the user's accessibility settings, age
  level and game presets (`src/libs/libUserService.cpp`); add-on and
  temporary data (`src/libs/libAppContent.cpp`); the system service's
  notice, player dialog and HDR luminance (`src/libs/libSystemService.cpp`);
  the keyboard's resource ids and info (`src/libs/ime.cpp`); the text input
  dialog (`src/libs/imeDialog.cpp`, `imeDialog.h`); the message dialog's
  parameter (`src/libs/dialog.cpp`); trigger effects, vibration mode and
  remote play (`src/libs/controller.cpp`, `libPad.cpp`); save data memory's
  structures, limits and checks (`src/libs/libSaveData.cpp`); the output
  status, output modes and buffer attribute change
  (`src/graphics/presentation/videoOut.cpp`); save data's Mount3,
  transferring mounts, deletion, parameters, mount information,
  transactions, backups and events (`src/libs/libSaveData.cpp`); sharing's
  checks (`src/libs/libShare.cpp`); the media library's init parameters
  (`src/libs/libs.cpp`).
  Also libSceAgc's DCB and ACB packet writers, their sizes and patches, the
  fused shader halves and the shader registers they touch (`src/libs/agc.cpp`,
  `src/graphics/guest_gpu/pm4.h`), libScePsml's MFSR structures, sizes and
  error codes (`src/libs/libPsml.cpp`, `src/graphics/guest_gpu/pssr.h`)
  (src/sys/ps5/hle/agc.lisp, agcdcb.lisp, agcacb.lisp, agcpatch.lisp, agccmd.lisp, psml.lisp), the
  older fused-shader entry (`AgcFuseShaderHalves`, NID nApJjpKNBl4) and the workload stream
  ids (`src/libs/agc.cpp`) (src/sys/ps5/hle/agc.lisp, agcmisc.lisp), libSceAgcDriver's empty-submit
  code and multi-submissions (`src/libs/agc.cpp`) (src/sys/ps5/hle/agcdrv.lisp), and the
  command processor's COND_EXEC, branch, REWIND, MEM_SEMAPHORE, GET_LOD_STATS report, multi-draws,
  DRAW_INDEX_MULTI_INST and context-state push/pop (`command_processor/pm4Handlers.cpp`,
  `pm4Dispatch.cpp`, `graphicsRun.cpp`) (src/isa/pm4/gfx10.lisp, packet.lisp, run.lisp), its SET_BASE by shader type, the compute queue's
  DISPATCH_INDIRECT, the indirect draws' registers and COPY_DATA's reference
  clock (`src/graphics/guest_gpu/command_processor/pm4Handlers.cpp`)
  (src/isa/pm4/packet.lisp).
  The audio libraries (src/sys/ps5/hle/aout2.lisp, src/os/orbis/hle/audio.lisp, ajm.lisp,
  avplay.lisp): libSceAudioOut2's structures, error codes, defaults, port handles and queue model
  (`src/libs/libAudio2.cpp`); audio out's port state and routes, audio in's checks and silent state
  (`src/libs/audio.cpp`, `src/libs/audio_internal.h`, `src/libs/errno.h`); libSceAjm's batch,
  job and sideband layouts, flags and codes (`src/libs/ajm.cpp`, `src/libs/ajm/*.h`);
  libSceAvPlayer's structures, events, codes and per-call checks (`src/libs/avPlayer.cpp`).
  The libraries Unity's plugins import (src/sys/ps5/hle/ampr.lisp, acm.lisp, gameupd.lisp,
  src/os/orbis/hle/audiodec.lisp, vdec2.lisp): libSceAmpr's gather/scatter state, map brackets,
  counters, record sizes and limits (`src/libs/libAmpr.cpp`); ampr2.lisp's AMM checks, the PRT
  allocation's types, GiveDirectMemory's checks, the OnCompletion forms (`src/libs/libAmpr.cpp`) and the
  AMM range (`src/kernel/memory.h`); libSceAudiodec's structures, sizes,
  frames and codes (`src/libs/libAudio.cpp`, LibAudiodec); libSceVideodec2's structures, checks,
  memory sizes and codes (`src/libs/libVideoDec2.cpp`, `src/libs/videoDec2Decoder.cpp`);
  libSceAcm's contexts and batches (`src/libs/acm.cpp`, `src/libs/acm.h`); libSceGameUpdate's
  structures and codes (`src/libs/libGameUpdate.cpp`).
  For the library batches (src/sys/ps5/hle/aout2.lisp, src/os/orbis/hle/audio.lisp, ajm.lisp):
  the loudness of silence and the speaker array's memory size (`src/libs/libAudio2.cpp`,
  `src/libs/audioSpeakerArray.cpp`); the HQ open (`src/libs/audio.cpp`); libSceAjm's job sizes,
  encode, resample and statistics jobs, the ATRAC9 config and MP3 frame infos' layouts
  (`src/libs/ajm.cpp`, `src/libs/audio.h`).
  For libSceNgs2 (src/os/orbis/hle/ngs2.lisp): the waveform blocks' passes, the pan work and
  parameter, the default speaker angles and PanInit's checks, the geometry structures' layouts and
  defaults, the listener's axes (`src/libs/ngs2.cpp`).
  For libSceAudio3d: ObjectSetAttribute as SetAttributes of one, the attribute's layout
  (`src/libs/audio3d.cpp`).
  For libSceAudioPropagation: rays none, a count of 0 (`src/libs/libAudio.cpp`).
  the libraries' functions (`src/libs/*.cpp`, LIB_FUNC). The Orbis HLE
  (src/os/orbis/hle): libkernel's time-zone conversions
  (`src/kernel/pthread.cpp`) and sceKernelStopUnloadModule's arguments
  (`src/libs/libKernel.cpp`); libSceHttp2's handles, options and request
  answers, its async send, read and wait (`src/libs/libHttp2.cpp`); libSceNetCtl's codes, union and
  errors, libSceNpManager's states and errors (`src/libs/network.cpp`);
  libSceNpWebApi2's errors and calls (`src/libs/libNpWebApi2.cpp`);
  libSceRandom, libSceRemoteplay and sceNetHtons (`src/libs/libNet.cpp`).
  At the same commit for the table of the Orbis libraries' functions
  (src/os/orbis/gen/nids.lisp, tools/isagen/onidgen.lisp): the libraries (`LIB_NAME`) and
  NIDs (`LIB_FUNC`) of `src/libs/*.cpp` that AnyPS5's headers do not give;
  names and NIDs only.
  For the Unity plugins' imports: sceNetNtohs, sceNetCtlGetNatInfo's layout, libSceNpManager's
  requests, callbacks and premium check (`src/libs/libNet.cpp`, `src/libs/network.cpp`);
  libSceNpWebApi2's push-event ids (`src/libs/libNpWebApi2.cpp`); libSceNpAuth's requests, parameters
  and codes (`src/libs/libNpAuth.cpp`); libSceNpCommerce's dialog and codes
  (`src/libs/libNpCommerce.cpp`); libSceNpGameIntent's structures and codes
  (`src/libs/libNpGameIntent.cpp`); libSceNpEntitlementAccess's structures, checks and codes
  (`src/libs/libNpEntitlementAccess.cpp`); libSceNpTrophy2's structures, codes, the trophy package's
  container and files, the progress points (`src/libs/libTrophy.cpp`, `src/common/trophies.cpp`,
  `src/common/trophies.h`) and libSceNpUniversalDataSystem's calls and its trophy events
  (`src/libs/libTrophy.cpp`) (src/os/orbis/hle/np.lisp, npmisc.lisp, npent.lisp, trophy2.lisp,
  npuds.lisp); the APR path calls with a prefix or a result per path and sceKernelAprGetFileStat
  (`src/libs/libAmpr.cpp`) (src/sys/ps5/hle/kapr.lisp); scePthreadGetname and scePthreadRename
  (`src/kernel/pthread.cpp`), sceKernelQueryMemoryProtection (`src/kernel/memory.cpp`),
  sceKernelCheckReachability (`src/kernel/fileSystem.cpp`) (thread.lisp, posix.lisp).
  The four functions libScePosix shares with libkernel (`src/libs/libKernel.cpp`, the functions
  registered in both): libkernel's forms serve both (a NID is one function).
  For libkernel's sce calls (src/os/orbis/hle/ksce.lisp, src/sys/ps5/hle/kps5.lisp): the asynchronous
  I/O requests, results, states, ids and errors and the timer, read, write and file events
  (`src/libs/libKernel.cpp`); the batch map and memory pool entries, the pool's checks, PRT apertures,
  available direct memory and page table statistics (`src/kernel/memory.cpp`, `src/kernel/memory.h`).
- **[RPCS3]** The RPCS3 project, https://github.com/RPCS3/rpcs3, commit
  `4421bdee3e4584e51d389183eb236b8090a1bcdf` (2026-11-29), GPL-2.0-only.
  Used for: the PS3 key tables (src/sys/ps3/loader/keys.lisp), the disc
  region table and its crypto (`rpcs3/Loader/ISO.cpp`), the Cell `fres` /
  `frsqrte` estimate tables, RSX method and format numbers, LV2 syscall
  numbers and error codes. The HLE's checks, error codes and structure
  layouts (paths below `rpcs3/Emu/Cell/`):
  * the SPU's interrupts, list stall-and-notify and decrementer
    (src/isa/spu/exec.lisp, mfc.lisp, chan.lisp): `SPUThread.cpp`
    (`check_mfc_interrupts`: SRR0, the enable cleared, the entry at 0;
    `do_list_transfer`: the stall after an element with the flag that is
    not the last, the queue entry that keeps the rest; `do_mfc`: what
    waits behind it; `MFC_WrListStallAck`; `read_dec`, `get_events` and
    `SPU_WrDec`, `SPU_WrEventAck`: the underflow as the event, kept over a
    write, the count stopped by an acknowledge out of the mask;
    `SPU_RdMachStat`);
  * LV2's mmapper (src/sys/ps3/lv2/mmapper.lisp): syscalls 329-337
    (`lv2/sys_mmapper.cpp`), where areas are searched
    (`rpcs3/Emu/Memory/vm.cpp`, `_find_map`), the IPC key rules
    (`lv2/sys_sync.h`, `lv2_obj::create`), sysPrxForUser's wrappers
    (`Modules/sys_mmapper_.cpp`);
  * LV2's page faults (src/sys/ps3/lv2/pgfault.lisp): syscalls 327, 57 and
    58 (`lv2/sys_mmapper.cpp`, `lv2/sys_mmapper.h`, `lv2/sys_ppu_thread.cpp`,
    `lv2/sys_ppu_thread.h`'s `sys_ppu_thread_icontext_t`), the event's words
    and when the thread goes on (`Utilities/Thread.cpp`,
    `handle_access_violation`);
  * cellFs's fsync and free space (src/sys/ps3/lv2/fs.lisp):
    `lv2/sys_fs.cpp` (`sys_fs_fsync`, `sys_fs_disk_free`, fcntl
    0xC0000002, the mount points' block sizes), `Modules/cellFs.cpp`;
  * cellGame's game data creation (src/sys/ps3/lv2/game.lisp):
    `Modules/cellGame.cpp` (`cellGameCreateGameData`,
    `cellGameContentPermit`), `Modules/cellGame.h`; the boot check of a
    game installed on the HDD (`cellGameBootCheck`: the type, the
    directory's name, the PARAM.SFO of the directory);
  * cellKb and cellMouse with nothing connected
    (src/sys/ps3/lv2/kbmouse.lisp): `Modules/cellKb.cpp`, `cellKb.h`,
    `Modules/cellMouse.cpp`, `cellMouse.h`, `Emu/Io/Keyboard.h`;
  * cellRtc (src/sys/ps3/lv2/rtc.lisp): `Modules/cellRtc.cpp`, `cellRtc.h`
    (the tick and its Unix epoch, `CellRtcDateTime`, the checks);
  * libnet and cellNetCtl with no network (src/sys/ps3/lv2/net.lisp):
    `Modules/sys_net_.cpp`, `sys_net_.h`, `Modules/cellNetCtl.cpp`,
    `cellNetCtl.h`; libnet's BSD calls on the loopback: `Modules/sys_net_.cpp`
    (each call's name), `lv2/sys_net.h` (the errno numbers, the families,
    kinds, options, flags and poll bits, `sys_net_sockaddr_in`, `pollfd`,
    `fd_set`, `timeval`), `lv2/sys_net.cpp` (the checks of socket, bind,
    listen and connect, and that lv2's calls give the error negated),
    `lv2/sys_net/lv2_socket.h` (descriptors from 24), at RPCS3's master of
    2026-12-06;
  * sceNp and sceNpCommerce2 offline (src/sys/ps3/lv2/np.lisp):
    `Modules/sceNp.cpp`, `sceNp.h`, `Modules/sceNpCommerce2.cpp`,
    `sceNpCommerce2.h`;
  * sceNpTrophy's game info and unlock state (src/sys/ps3/lv2/trophy.lisp):
    `Modules/sceNpTrophy.cpp`, `sceNpTrophy.h`;
  * `cellGcmSetTileInfo` (src/sys/ps3/lv2/gcmsys.lisp): `Modules/cellGcmSys.cpp`;
  * the GCM user command and `cellGcmSetFlipImmediate`'s id check
    (src/isa/rsx/nv406e.lisp, src/sys/ps3/lv2/gcmsys.lisp):
    `rpcs3/Emu/RSX/rsx_methods.cpp` (`user_command`), `Modules/cellGcmSys.cpp`;
  * PS3 discs read by their Joliet tree (src/lib/iso.lisp):
    `rpcs3/Loader/ISO.cpp` (`iso_parse_file_system`).
  * cellSpurs (src/sys/ps3/lv2/spurs.lisp): `Modules/cellSpurs.h`,
    `Modules/cellSpurs.cpp`, `Modules/cellSpursSpu.cpp` (the instance and
    taskset layouts and checks, a task's info, its local store at start:
    the kernel context at 0x100, the taskset policy module's at 0x2700, its
    registers, the taskset system calls), `SPUThread.cpp` (an SPU thread's
    send_event and throw_event through its mailboxes, the event's source
    and data).
  * SPURS LF queues (src/sys/ps3/lv2/spurs.lisp): `Modules/cellSync.h`,
    `Modules/cellSync.cpp` (the CellSyncLFQueue layout, its checks and its
    initial state per direction; the version 1 push of the other
    directions: `_cellSyncLFQueueGetPushPointer`, `CompletePushPointer`),
    `Modules/cellSpurs.cpp` (an LF queue's errors as SPURS task errors,
    `SyncErrorToSpursError`). RPCS3 has nothing of SPURS queues
    (`cellSpursQueue*`): their layout and protocol (the counters and their
    open state, the waiter lists, which waiter the PPU signals) were
    measured by running a game task's own push code on queue states. RPCS3 leaves the ANY2ANY push and pop
    unimplemented; the ANY2ANY protocol the HLE follows (pointers, the
    waiter word and slots, which waiter a push signals) was measured
    instead, by running a game task's own libsync code (getting and
    completing a pop pointer) in an SPU interpreter on queue states, and
    checking 1627 pops and 472 waits against a model of the push.
  * `sys_spu_initialize` (src/sys/ps3/lv2/spu.lisp): `lv2/sys_spu.cpp`
    (at most 5 raw SPUs);
  * cooperative SPU groups (src/sys/ps3/lv2/sputhr.lisp), types, sizes,
    priority, victim mask and system event checks in `lv2/sys_spu.h`
    and `lv2/sys_spu.cpp`;
  * SPURS job chains (src/sys/ps3/lv2/spursjob.lisp): `Modules/cellSpurs.h`,
    `Modules/cellSpurs.cpp` (the job chain, its attribute and guard
    layouts, the command words, the checks and codes; RPCS3 has no job
    manager). What a job sees (its descriptor's header and DMA lists, its
    binary's entry at 0x10, its context's fields) was read from a game's
    job binaries and descriptors.
  * SPURS workloads (src/sys/ps3/lv2/spurswkl.lisp): `Modules/cellSpurs.h`
    (the CellSpurs, CellSpursWorkloadAttribute, CellSpursInfo and
    CellSpursWorkloadInfo layouts, the kernel's context at LS 0x100),
    `Modules/cellSpurs.cpp` (what the instance's initialization writes, the
    checks and codes of the attribute, of adding, shutting down and
    removing a workload, of the ready count, the idle SPU request, the
    priorities and the workload flag, a workload's unique id),
    `Modules/cellSpursSpu.cpp` (the kernel's selection of a workload and
    its weights, the poll, a policy module's registers at entry, the
    system service's work on a workload that shuts down). RPCS3 has no
    body for `cellSpursGetWorkloadInfo` and
    `cellSpursSetExceptionEventHandler`: the first fills the structure's
    fields from the workload's values of the same names, the second keeps
    the handler where the CellSpurs layout's comment puts it; their checks
    are those of the neighbouring functions *(unverified)*. That a joined
    taskset or job chain gives its workload id back is *(unverified)*.
  * SPURS event flags (src/sys/ps3/lv2/spurs.lisp): `Modules/cellSpurs.h`,
    `Modules/cellSpurs.cpp` (the CellSpursEventFlag layout, its checks, the
    attach's queue and SPU port, a PPU waiter's mask, slot and pending
    receive, the events the SPU side leaves for it).
  * the primary thread's stack bounds (src/sys/ps3/loader/elf.lisp):
    `lv2/sys_process.h` (`SYS_PROCESS_PARAM_STACK_SIZE_MIN` and `_MAX`).
  * cellVideoOut's refresh-rate codes (src/sys/ps3/lv2/vidout.lisp):
    `Modules/cellVideoOut.h` (`CELL_VIDEO_OUT_REFRESH_RATE_59_94HZ` 1,
    `_50HZ` 2, `_60HZ` 4, `_30HZ` 8).
  * where an SPU may take a lock line reservation, syscall 14
    (src/sys/ps3/lv2/proc.lisp): `lv2/sys_process.cpp`
    (`process_is_spu_lock_line_reservation_address`: the answer by 256 MiB
    region), `lv2/sys_memory.h` (the access right flags).
  * cellSync's mutex (src/sys/ps3/lv2/csync.lisp): `Modules/cellSync.h`
    (the two counters of CellSyncMutex), `Modules/cellSync.cpp` (the
    checks and codes, the lock by ticket).
  * `sys_get_random_number`'s size limit (src/sys/ps3/lv2/prx4user.lisp):
    `Modules/sysPrxForUser.cpp`, `sysPrxForUser.h`
    (`RANDOM_NUMBER_MAX_SIZE`).
  * `cellGcmInitSystemMode` (src/sys/ps3/lv2/gcmsys.lisp):
    `Modules/cellGcmSys.cpp` (the mode kept, the IO space of 256 or 512
    MiB it names), `rpcs3/Emu/RSX/gcm_enums.h`
    (`CELL_GCM_SYSTEM_MODE_IOMAP_512MB`).
  * the system's background music (src/sys/ps3/lv2/sysutil.lisp):
    `Modules/cellSysutil.cpp`, `cellSysutil.h` (CellSysutilBgmPlaybackStatus,
    the state codes, the states at the start).
  * cellAudio's notify event queues (src/sys/ps3/lv2/audio.lisp):
    `Modules/cellAudio.cpp`, `cellAudio.h` (the checks and codes, the
    event flags and what each does to the events, the event's source and
    data, the keys and depths of the queues the server makes),
    `lv2/sys_sync.h` (the ids' step and count).
  * sceNp's manager callback (src/sys/ps3/lv2/np.lisp): `Modules/sceNp.cpp`
    (the checks), `rpcs3/Emu/NP/np_requests.cpp` (called for a ticket).
  * sceNp's basic handler, score board and upgrade licence
    (src/sys/ps3/lv2/np.lisp): `Modules/sceNp.cpp` (the checks of
    `sceNpBasicRegisterHandler`, `sceNpBasicUnregisterHandler`,
    `sceNpScoreInit`, `sceNpScoreTerm`, `sceNpScoreDestroyTitleCtx`,
    `npDrmVerifyUpgradeLicense`), `Modules/sceNp.h` (the codes),
    `rpcs3/Emu/NP/np_handler.cpp` (`terminate_NP`: the handlers dropped).
  * memory containers, syscalls 324 and 325 (src/sys/ps3/lv2/mmapper.lisp):
    `lv2/sys_memory.cpp` (`sys_memory_container_create`, `_destroy`: the
    size rounded down to 1 MiB, the checks and codes), `lv2/sys_memory.h`
    (16 containers at most).
  * syscall 988 (src/sys/ps3/lv2/lv2.lisp): `lv2/lv2.cpp` (the number,
    `sys_dbg_..._ppu_exception_handler`, answered `CELL_OK` with nothing
    done).
  At the same commit for the table of the PS3's functions
  (src/sys/ps3/gen/funcs.lisp, tools/isagen/p3fngen.lisp): the PRX modules' names
  (`DECLARE(ppu_module_manager::...)`) and the functions each registers
  (`REG_FUNC`, `REG_FNID`) in `rpcs3/Emu/Cell/Modules/*.cpp`, and the named
  entries of LV2's system call table (`g_ppu_syscall_table`,
  `rpcs3/Emu/Cell/lv2/lv2.cpp`); names and numbers only.

  The RSX programs (src/isa/rsx/vp.lisp, fp.lisp,
  src/isel/rsxspvt.lisp): the vertex program's word layout and opcodes
  (`rpcs3/Emu/RSX/Program/RSXVertexProgram.h`), its semantics, writeback and
  control flow (`VertexProgramDecompiler.cpp`,
  `GLSLInterpreter/VertexInterpreter.glsl`); the fragment program's word
  layout, opcodes, inputs and halfword swap (`RSXFragmentProgram.h`,
  `Assembler/FPOpcodes.h`, `Assembler/FPToCFG.cpp`), its semantics,
  precision clamps and hardware-test notes (`FragmentProgramDecompiler.cpp`),
  the R/H register aliasing (`Assembler/Passes/FP/RegisterDependencyPass.cpp`);
  the vertex outputs' meaning, output mask bits and user clip planes
  (`VK/VKVertexProgram.cpp`, `Program/GLSLCommon.cpp`, `rsx_decode.h`,
  `gcm_enums.h`). The area a clear covers, the scissor region
  (`rpcs3/Emu/RSX/VK/VKGSRender.cpp`, `VKGSRender::clear`), for
  NV4097_CLEAR_SURFACE in src/isa/rsx/nv4097.lisp. Where a texture's
  levels lie: a DXT texture without the LN bit is packed, its pitch
  register ignored, faces aligned to 128 bytes; with LN every level has
  the register's pitch (`rpcs3/Emu/RSX/Common/TextureUtils.cpp`,
  `get_subresources_layout_impl`), for src/isa/rsx/texture.lisp. Immediate
  vertex data (src/isa/rsx/nv4097.lisp): where each SET_VERTEX_DATA*_M
  method puts its components (16-bit ones low half first, bytes low byte
  first, DATA3F_M four words an attribute), and that completing attribute
  0 in a batch makes a vertex of the current values
  (`rpcs3/Emu/RSX/NV47/HW/nv4097.h`, `set_vertex_data_impl`;
  `NV47/HW/common.cpp`, `push_vertex_data`), and that such a draw reads no
  array (`Core/RSXDrawCommands.cpp`, for src/isel/rsxvkvx.lisp); the bytes
  each array takes in an INLINE_ARRAY vertex (`Utils/rsx_utils.cpp`,
  `get_vertex_type_size_on_host`).
- **[PLAY]** Play!, https://github.com/jpd002/Play-, commit
  `1f27232772e484bfb79364b751b84f41f4c87481` (2026-10-24), BSD-2-Clause.
  An emulator whose PS2 kernel and IOP modules are HLE, read for that HLE's
  behaviour (src/sys/ps2): `Source/ee/PS2OS.cpp` (the syscalls, the
  interrupt dispatch, the custom syscall table at #x10000), `SIF.cpp`,
  `Source/SifDefs.h` (the SIF command protocol), `Source/iop/Iop_Cdvdfsv.cpp`,
  `Iop_FileIoHandler1000.cpp`, `Iop_Loadcore.cpp` (the RPC servers);
  `Iop_Timrman.cpp`, `Iop_Modload.cpp`, `Iop_Cdvdman.cpp`, `Iop_Sysclib.cpp`,
  `IopBios.cpp` (the IOP kernel's libraries, where [PS2SDK]'s reading is in
  doubt);
  `Source/ee/IPU.cpp` (IDEC's steps and its quantiser step taken as a
  code: src/sys/ps2/ipu.lisp).
- **[PS2SDK]** ps2sdk, https://github.com/ps2dev/ps2sdk, commit
  `ed66925bd24ad521c3e5b2ccf94e968867a4e5a6` (AFL-2.0 / BSD): headers
  and sources read for facts: `ee/kernel/include/syscallnr.h` (syscall
  numbers), `sifcmd.h`, `sifdma.h`, `ee/kernel/src/sifcmd.c` (the EE's
  side of the command protocol), `iop/system/msifrpc/src/msifrpc.c` (the
  multi-threaded RPC's packets), `common/include/sifcmd-common.h`. For
  the IOP's kernel (src/sys/ps2/iop*.lisp), the reimplementations of the
  firmware's modules, read for their numbers, error codes and behaviour:
  `iop/kernel/include/irx.h`, `kerr.h`; `iop/system/loadcore/src/loadcore.c`;
  `iop/system/threadman/src/thbase.c`, `thsemap.c`, `thevent.c`,
  `thmsgbx.c`, `thcommon.c`, `thfpool.c`; `iop/system/intrman/src/intrman.c` (its
  exception handler: a line masked while its handler runs);
  `iop/system/sysmem/src/sysmem.c`; `iop/system/modload/src/modload.c`;
  `iop/system/dmacman/src/dmacman.c`; `iop/system/timrman/src/timrman.c`
  and `include/timrman.h` (the counters' table and clock rates);
  `iop/system/vblank/src/vblank.c`; `iop/cdvd/cdvdman/src/cdvdman.c`;
  `iop/sio/sio2man/src/sio2man.c` and `iop/sio/mx4sio_bd/src/sio2regs.h`
  (the SIO2's registers and sio2man's steps),
  `iop/memorycard/mcman/src/mcsio2.c` and `iop/input/padman/src/sio2Cmds.c`
  (how the card's and the pads' transfers are laid out); the
  headers of each library's exports under `iop/system/*/include`,
  `iop/security/secrman/include/secrman.h` and
  `iop/cdvd/cdvdman/include/cdvdman.h`. For the SPU2 (src/dev/audio/spu2,
  src/sys/ps2/spu2io.lisp), how libsd drives it:
  `iop/sound/libsd/include/spu2regs.h` and
  `common/include/libsd-common.h` (the registers' addresses, ATTR's
  transfer modes, STATX.10), `iop/sound/libsd/src/voice.c` (the manual
  transfer through the port, a DMA's BCR and CHCR), `freesd.c` (the
  reset's wait on STATX, the transfer handler's waits on STATX.7 and
  ATTR, Spu2Interrupt's IRQINFO and ATTR.6) and `block.c` (AutoDMA's
  start by ADMAS). For the USB host controller
  (src/sys/ps2/usb.lisp, tests/sys/ps2/usb.lisp), how usbd drives it:
  `iop/usb/usbd/src/usbdpriv.h` (the registers' base BF801600h),
  `hcd.c` (the controller's reset, DPCR2's bit 27, the write to
  BF801680h, the registers written at the start, the interrupt's
  handling with MIE disabled and enabled again), `hub_resets.c` (the
  two ports' resets and their change flags), `usbd_main.c` (the handler
  of the USB line).
- **[PS2SDK2]** ps2sdk, https://github.com/ps2dev/ps2sdk, commit
  `50896537637a35f7df44585803bbbc5026e65b23` (2026-12-03), AFL-2.0 /
  BSD, read for facts: `ee/kernel/include/osd_config.h` (the OSD
  configuration word: screen type, video output, language),
  `ee/graph/include/graph.h`, `ee/graph/src/graph_mode.c` and
  `ee/libgs/include/libgs.h` (the GS's video modes and their numbers;
  576p only in a BIOS of 2.20 and up), `ee/kernel/src/rom0_info.c`,
  `iop/iLink/iLinkman/src/iLink.c` and `iop/security/secrman/src/secrman.c`
  (how rom0:ROMVER is read: 16 bytes, of which 4, byte 5 or 14 are
  used), `iop/deckard/xparam/src/database_0220_20050620.c.c` (a ROMVER
  of version 2.20 dated 2005-06-20). Used in src/sys/ps2/iop.lisp
  (rom0:ROMVER).
- **[PS2AUTOTESTS]** ps2autotests,
  https://github.com/unknownbrackets/ps2autotests, commit
  `97469ffbed8631277b94e28d01dabd702aa97ef3` (2019-11-16), ISC. Test
  programs for the PS2 and the output a console printed for each (their
  `.expected` files), read for what the console gives (src/isa/mips/ee.lisp's
  SA; fpu.lisp's control registers, divider and multiply-add, eefloat.lisp's
  adder, each line cited where used, its cpu/ee_fpu outputs read as
  Amberlith's port carries them: https://github.com/scarletnx/amberlith, commit
  `9b92b3d9e6a59fac954a3d1198ba6efe454c805a`, `ps2/autotests/expected/cpu`).
- **[PS3AUTO]** RPCS3's PS3 autotests, https://github.com/RPCS3/ps3autotests,
  commit `b5cff063354cbfaa8027621f39561e4a2a1543dc` (2022-01-16). Expected
  outputs from real hardware (tests/sys/ps3/auto).
- **[PS3FS]** The PS3 system software's `libfs.sprx` (`dev_flash/sys/external`, system
  software 4.93, SHA-256 `5db0ad1219496d2bc14554159395812af5dc1c3c70cdea5c62916021689dcca1`),
  decrypted with RPCS3's `--decrypt` ([RPCS3]) and its machine code read for facts only,
  no code taken (src/sys/ps3/lv2/fs.lisp): `cellFsReadWithOffset` and
  `cellFsWriteWithOffset` call `sys_fs_fcntl` with `0x8000000A` and `0x8000000B` and a
  structure of `0x38` bytes, for a descriptor of 3 to 255 alone, and what each way out
  returns and writes to the count.
- **[PSL1GHT]** PSL1GHT, the PS3's homebrew SDK, https://github.com/ps3dev/PSL1GHT,
  commit `48476fcde9e1baee0ac67382e7e172b5976f8934` (2026-12-07): `ppu/include/sys/spu.h`,
  read for facts only: where an SPU thread's MFC finds the other threads of its group
  (`SPU_THREAD_BASE` `0xF0000000`, `SPU_THREAD_OFFSET` `0x100000`, by the number given at the
  thread's initialize), the local store at 0 and the problem state at `0x40000`, with signal
  notification registers 1 and 2 at `0x1400C` and `0x1C00C` in it
  (src/sys/ps3/lv2/sputhr.lisp);
  `ppu/include/ppu-lv2.h`, the registers a syscall does not keep, `ppu/include/sys/process.h`,
  the process parameters' version words and priority, and `ppu/crt/lv2.ld`, the names of the
  sections of a module's imports (tools/ctil/resolute/lv2); `tools/fself`, `tools/sfo_pkg`
  and `tools/ps3py`, the fields of a debug SELF and of a debug package (tools/lv2/lv2pack.py);
  `ppu/include/rsx/gcm_sys.h`, `ppu/librsx/buffer_impl.h`, `ppu/include/sysutil/video.h` and
  `sysutil.h`, the structures of the command buffer and the video output, how a command
  buffer is handed to the RSX, the XMB's event numbers (tools/ctil/resolute/window/winlv2.c,
  lv2rsx.c). MIT.
- **[PS3GCMSYS]** The PS3 system software's `libgcm_sys.sprx` (`dev_flash/sys/external`,
  system software 4.93, SHA-256 `4c05433837296eea947414d26634c5a4ad25d3c27420fc88d77370dd7684c5c7`),
  decrypted with RPCS3's `--decrypt` ([RPCS3]) and its machine code read for facts
  only, no code taken (src/sys/ps3/lv2/gcmsys.lisp, src/isa/rsx/nv406e.lisp): its
  interrupt thread takes the RSX's events one `sys_event_queue_receive` at a time and
  calls, for each event, the handlers its bits name, heads 0 and 1 apart and the head
  as the argument (the vblank handler for bits 0 and 1, the queue handler of
  `cellGcmSetQueueHandler` for bits 5 and 6); `cellGcmSetPrepareFlip` queues the buffer in a ring of 8
  flip indices (the one after the last given, full when that is the last taken),
  writes the queue method `0xE940 + 4 x head` of head 1 with the buffer and no flip,
  and returns the index; `cellGcmSetFlip` writes the queue method, the display's wait
  below, then label 1's release (-1, by the channel's method `0x6C`) and the flip method
  `0xE920 + 4 x head`, and
  `cellGcmSetWaitFlip` is the channel's wait for label 1 to be 0; `_cellGcmSetFlipCommand`
  writes the queue method, 0 to the word at `0x30` of the device area (`sys_rsx_device_map`,
  context DMA `0x56616661`), the wait for it to be 1 (the display writes that 1; what a
  console shows without this wait: src/isa/rsx/README.md, "When a flip is shown"),
  then label 1's release and head 1's flip method; `cellGcmSetFlipImmediate` takes a
  flip index, looks it up from the last taken to the last given, takes the queue up to
  it and flips that buffer (`sys_rsx_context_attribute` package `0x102`, head 1, bit 31
  and the buffer), and an index not queued is `CELL_GCM_ERROR_FAILURE`;
  `cellGcmGetDisplayBufferByFlipIndex` is the same lookup, nothing taken, -1 when the
  index is not queued. What it asks of LV2, for a kit that has the RSX without it
  (tools/ctil/resolute/window/lv2rsx.c): at the start `sys_rsx_device_map` (device 8), then
  `sys_rsx_memory_allocate` (size, `0x80000`, `0x300000`, 15, 8; the size by the program's SDK
  version, `0xEA00000` for 1.9 and `0xF900000` from 2.2 on), then `sys_rsx_context_allocate`
  (mode `0x200` up to SDK 2.4), whose driver must say version `0x211`; both heads' flip
  status set to done (package `0x10A`: and-mask, or-mask). The flip mode of the vertical
  blank is `sys_rsx_attribute` 2 (head 1, 0), then package `0x101` (head 1, 2); a display
  buffer is package `0x104` (id, width above height, pitch above offset). A flip is over when
  bit 31 of its head's flags is set (driver information `0x10C0 + 0x40 x head`), and
  `cellGcmSetFlipImmediate2` is label `head` set to -1, then package `0x102` (head, bit 31,
  the driver's channel from bit 8, the buffer).
- **[PS3NETCTL]** The PS3 system software's `libnetctl.sprx` (`dev_flash/sys/external`,
  system software 4.93, SHA-256 `d5102f0b2700602fddb9ea3c519c2a8de30a8d66e92ae3a2a71e8e202f4ace18`)
  and `vsh.self` (`dev_flash/vsh/module`, the same, SHA-256
  `1a25157ad4cfd9e480f427e9bfa27b60bd784e1f2c08c387061fd9edc1b5dfa1`), decrypted with
  RPCS3's `--decrypt` ([RPCS3]) and their machine code read for facts only, no code
  taken (src/sys/ps3/lv2/net.lisp): the checks of `cellNetCtlDelHandler` and of the
  network start dialog's three calls and their order; the dialog's sysutil events
  (`0x801` once it is there, `0x802` once it ended, `0x803` once it is unloaded), its
  one state (a load over one there answers `0x8002B106`), and its result: `0x80130190`
  when the user cancels it, `0x80130191` when the game aborts it, else what the
  connection's check gave, `0x80130181` with `/setting/net/enable` 0 (`0x80130182` for a
  program whose SDK version is `0x1FFFFF` or lower).
- **[PS3NP]** The PS3 system software's `libsysutil_np.sprx` (`dev_flash/sys/external`,
  system software 4.93, SHA-256 `6e7a7b6dad453e1bbf26d98a39ac6ae14fd39894bdadf54fc75fecc6e519f3f3`)
  and the `vsh.self` of [PS3NETCTL], which answers it, read the same way
  (src/sys/ps3/lv2/np.lisp): signed out, the system finds no user for the manager's
  questions about the account (`0x8002AA06`) and answers `0x8002AA0C`; the library
  returns it with the output untouched, and zeroes the region and language, the content
  rating's flag and age, the account's age and the chat restriction on every error.
- **[PS3OSK]** The PS3 system software's `libsysutil.sprx` (`dev_flash/sys/external`,
  system software 4.93, SHA-256 `98525857ef6d7392a11a5bc1cd7c2689b7eab084b6a8b477763e3a6813138109`)
  and the `vsh.self` of [PS3NETCTL], which answers it, read the same way
  (src/sys/ps3/lv2/osk.lisp): the checks of `cellOskDialog`'s calls and their order
  (`cellOskDialogSetInitialKeyLayout` refused until both panels are allowed, and again after
  an unload), the keyboard's one state (a load over one there, and an unload or an abort of
  none, answer `0x8002B106`), its sysutil events (`0x502` once it is there, `0x503` once the
  user is done, `0x504` once it is gone), the text an unload copies (as many characters as
  the game has room for, then a 0), and its width and height by type and by the TV's lines.
- **[PS3SYSUTIL]** The PS3 system software's `libsysutil.sprx` of [PS3OSK], read the same way
  (src/sys/ps3/lv2/sysutil.lisp): `cellSysutilCheckCallback` takes the system's events one at a
  time, under a mutex it lets go before it calls anybody, until there is none, and calls every
  registered callback for each, slot 0 first. The event and the return address are on the
  calling thread's stack: two threads in it at once each deliver the events they took, neither
  is refused or waits for the other's callbacks, and a callback can call it again.
- **[UCAS-CFRONT]** ucas's cfront, https://github.com/scarletnx/ucas, commit
  `6371648fe1c6258e526a9ee7076be9fa1e2f7b3d` (GPL-3.0-or-later): its C preprocessor and
  lexer (`src/cf_pp.c`), its parser and type checker (`src/cf_parse.c`), their
  tables (`src/cfront.h`) and the buffers and interned names of `src/util.c`,
  ported to tools/xcc (`tools/xcc/src/`).
- **[C11]** ISO/IEC 9899:2011, *Programming languages - C*, as its last public working draft N1570
  (2011-04-12), https://www.open-std.org/jtc1/sc22/wg14/www/docs/n1570.pdf: 7.12 (sin, cos), 7.22.1.4
  (strtol), 7.27 (gmtime, localtime, mktime, difftime, strftime's conversions in the "C" locale),
  7.21.5.2 (fflush) for src/os/orbis/hle/libci.lisp, from memory of the text *(unverified)*.
- **[POSIX]** IEEE Std 1003.1-2024 (The Open Group Base Specifications Issue 8),
  https://pubs.opengroup.org/onlinepubs/9799919799/: setenv's errors (EINVAL for an empty name or one
  with '=') for src/os/orbis/hle/libci.lisp, from memory of the text *(unverified)*. The `c17` utility
  (utilities/c17.html, read on 2026-12-13): `-l` takes `c`, `l`, `m`, `pthread`, `rt`, `xnet` and `y`, each a
  set of the interfaces of POSIX; tools/xcc/src/main.lisp takes `c`, `m`, `pthread`, `rt` and `xnet` as its library.
  tools/xcc/libc/proc.c and pthread.c, the sys calls 14 to 31 of src/isa/cbc/sys.lisp and their answer in
  tools/ctil/resolute/unix/unix.c take the meaning of each function of the name. Read on 2026-12-14:
  pthread_create (functions/pthread_create.html: on failure it returns the error number; EAGAIN, "the system
  lacked the necessary resources to create another thread"), pthread_cond_wait (functions/pthread_cond_wait.html:
  called with the mutex locked by the calling thread), fseeko (functions/fseeko.html: "equivalent to the fseek()
  function except that the offset argument is of type off_t"; EOVERFLOW). From memory of the text
  *(unverified)*: fork, execv, execvp (a file name with no '/' searched in PATH), umask, chmod, waitpid (WNOHANG), pipe, dup, dup2, kill, getppid, poll, alarm, sigaction, sigemptyset
  and the other set functions, sigsetjmp, siglongjmp, stat, opendir, readdir, closedir, futimens (a NULL times
  argument sets both to now), sysconf, strdup, strndup, pthread_atfork (prepare in the reverse order, parent and
  child in the order of the calls), _exit. The layouts of `struct sigaction`, `sigset_t`, the pthread types,
  the `SA_` flags, `SIGPROF` (27) and `_SC_NPROCESSORS_ONLN` (84) in tools/xcc/src/ppdata.lisp are x86-64 glibc's,
  measured with the system cc on 2026-12-14 (glibc of CachyOS, Linux 7.3.5). Linux's `prctl`
  (`PR_SET_PDEATHSIG`, 1) is not POSIX: from memory *(unverified)*.
- **[C23]** ISO/IEC 9899:2024, *Programming languages - C*, as its last public
  working draft N3220 (2024-02-22), https://www.open-std.org/jtc1/sc22/wg14/www/docs/n3220.pdf.
  6.3.1.3 (conversions of integers), 6.5.5 to 6.5.12 (the operators): what each
  instruction of the C bitcode does (src/isa/cbc), from memory of the text *(unverified)*.
- **[UCAS]** ucas, commit `526ad07c908c275242f399a13f96fa54166b101c`
  (2026-12-01): the x86-64, GT 1030, RTX 3060 Ti (ga104), Steam Deck
  (vangogh) and RTX 4090 cost tables, and the generic CPU and GPU models
  derived from them (src/isa/x86/cost, src/isa/spirv/cost, src/core/cost;
  tools/costgen): `src/x86data.c`, the prelude in `src/parse.c`,
  `src/model.c`, and `tests/{gt1030,ga104,vangogh,rtx4090}/results`. The
  tables' own sources are listed in ucas. Techniques reimplemented from it (docs/meta.md): the and-inverter
  graph and CDCL solver of `src/sat.c` (src/isel/satcore.lisp), bit-blasting
  expressions into it from `src/nodesat.c` (src/isel/prove.lisp), CEGIS with
  holes from `src/cf_synth.c`, MCMC from `src/stoch.c` (src/isel/stokecore.lisp), saturation and
  extraction from `src/egraph.c` (src/isel/fegcore.lisp), fusion covering from `src/fuse.c`, float
  circuits from `src/fpsat.c`, block costs from `src/x86mca.c`, the term bank, the snippet DB and the
  constant holes of `src/find.c` (src/isel/holecore.lisp).
- **[PSDEVWIKI]** PS3 Developer Wiki, https://www.psdevwiki.com/ps3/. Community
  documentation of PS3 formats and system software. *Pages and dates not
  pinned yet; cite the page and its revision when used.*
- **[ENVYTOOLS]** envytools / nouveau documentation of NVIDIA hardware
  (https://github.com/envytools/envytools), for the NV40-family 3D class the
  RSX derives from. *Commit not pinned yet.*
  For the NV2A (src/isa/nv2a): commit `f102b82381f3f11cee113d16374c87091db039d9`
  (2023-10-26), MIT licence: `rnndb/graph/nv20_3d.xml` and `nv_3ddefs.xml` (the Kelvin
  class's method names and addresses).
  For the RSX's MMIO (src/sys/ps3/hw/rsx.lisp, rsxregs.lisp), the same commit:
  `rnndb/nv_mmio.xml` (the units' offsets), `rnndb/bus/pmc.xml` and
  `docs/hw/bus/pmc.rst` (PMC.ID, the endian switch "pmc-endian"),
  `docs/hw/gpu.rst` (the RSX is chipset 0x4D), and the NV40 registers' names.

- **[NOUVEAU]** nouveau, the NVIDIA driver of Linux, at tag v6.12,
  `drivers/gpu/drm/nouveau/nvkm/subdev/clk/`: `gk20a.h` (SHA-256
  34a061868fdc8921f66f056263f8fbdfaee655fecb587b4507014d04dd1e8494),
  `gk20a.c` (81b4396c452a89f1d786b2faf2f5fe34743ad4dd71d9d6283607b1c07c4b6109),
  `gm20b.c` (e347f08bd04cf4fa21cc1fa106efccc4d1b01643bbfdd48b678b8225bed58fec),
  MIT licence ("Copyright (c) 2014-2016, NVIDIA CORPORATION"). Read as
  facts, nothing ported: the GM20B's GPC PLL registers (13_7000h
  GPCPLL_CFG and its LOCK bit 17, 13_7014h GPCPLL_DVFS1 and DFS_CAL_DONE
  bit 31, 13_701Ch NDIV_SLOWDOWN, 13_28A0h GPC_BCAST_NDIV_SLOWDOWN_DEBUG
  and DYNRAMP_DONE_SYNCED bit 24) and what the driver waits for
  (src/dev/soc/tegra/gm20b.lisp). Also, same tag: `nvkm/subdev/top/gk104.c`
  (834dcf42fee7cb42442d5a60315f4bf8ab401add3ea2e0845af5b34566843b99, "Copyright
  2016 Red Hat Inc.", MIT): gk104_top_parse, the format of PTOP's
  DEVICE_INFO words (NOT_VALID, DATA, ENUM, ENGINE_TYPE; the chain bit 31;
  the ENUM's engine 29:26, runlist 24:21, intr 19:15, reset 13:9 and their
  valid bits 5-2; the type 30:2, GR 0, CE0-CE2 1-3);
  `nvkm/engine/device/base.c`
  (ac7eb1bbffb41b43b336cc59eaca86b7317632a0b353805b4359af78b70ef7ab, MIT):
  nv12b_chipset, the GM20B's engines (GR, and CE mask 4: CE2 only);
  `nvkm/subdev/mc/gf100.c`
  (12d9ff2c6f66691fff27c17eb4f9c41b0ad8ed1d30ca7409c8d62d2e88f851f6,
  "Copyright 2012 Red Hat Inc.", MIT): GR's interrupt bit 12 on the GF100.

- **[NOUVEAU-VMM]** nouveau, the NVIDIA driver of Linux, at tag v6.12,
  `drivers/gpu/drm/nouveau/nvkm/subdev/mmu/`: `vmmgf100.c`
  (gf100_vmm_valid, gf100_vmm_pgt_pte, gf100_vmm_pgd_pde, gf100_vmm_aper),
  `vmmgk104.c` (gk104_vmm_lpt_invalid), `vmmgm200.c` and `vmmgm20b.c` (the
  desc tables of each big page size), `vmm.c`, `vmm.h`. MIT licence
  ("Copyright 2017 Red Hat Inc.", each .c file). Read as facts, nothing
  ported: the PTE and PDE words it writes, which agree with [NVGPU]'s
  fields; the index bits of each level (a directory of 2^13 entries with
  128 KiB big pages, 2^14 with 64 KiB; 2^15 or 2^14 small and 2^10 big
  entries under it); the MMU reads the big page's entry before the small
  ones. src/dev/gpu/nvgpu/mmu.lisp and tests/isa/sm53/gmmu.lisp.

- **[XPS1EMU]** xps1emu, the PS1 emulator of the xpos project (its emulation
  core derived from psxe, https://github.com/allkern/psxe, by L. Alarcón,
  MIT), `src/bin/xps1emu/cpu.c` and `gte.c` at xpos commit
  `89713b2de6f94e28d82ccd916d6e63490983a03c` (2026-11-18). Not copied: the
  differential tests mips_gtediff and mips_cpudiff build them on the host
  from `XSPE_XPS1EMU_DIR` and compare the R3000A and GTE descriptions with
  them on random cases (tests/isa/mips/gtediff.c, cpudiff.c). Where it
  differs from [PSXSPX] (tests/isa/mips/cpudiff.c lists it), the
  description follows [PSXSPX]. Its GPU (`gpu.c`, `gpu_raster.c`,
  `gpu_defer.c`) is likewise built by tests/isa/psxgpu/rastdiff.c
  (psxgpu_rastdiff); its HLE BIOS (`hle.c`, after psx-spx and psxhlebios)
  and its machine (bus, timers, CD-ROM, video timing) were read for
  behaviour by src/sys/ps1 (no code taken; MIT, see its `LICENSE.psxe`),
  and the whole emulator built on the host gives the reference frames the
  PS1 machine's were compared with (src/sys/ps1/README.md, "State").
- **[OPENBIOS]** pcsx-redux, *nugget* (its openbios, a PS1 BIOS written
  from the original's behaviour), https://github.com/pcsx-redux/nugget,
  commit `525db01ba673c1e5825b433dfee4933c1923ab7e` (2026-12-04), MIT.
  Read for behaviour only, the second reference after [PSXSPX] for the
  HLE BIOS (src/sys/ps1/bios): `openbios/handlers/irq.c` (initTimer, which
  reads the flags' bit 0 the other way from [PSXSPX] "B(02h) init_timer";
  the description follows [PSXSPX]).
- **[OPENBIOSFONT]** [OPENBIOS]'s Kanji font, at the same commit:
  `openbios/charset/font1.raw` and `font2.raw`, the BIOS ROM's charsets 2
  and 3 (16x15 pixels, 1Eh bytes a glyph, [PSXSPX] "BIOS Character Sets"):
  the Shinonome 14-dot font for JIS X 0208 (k14goth by Yasuyuki Furukawa,
  public domain, maintained by /efont/, the Electronic Font Open
  Laboratory, whose shinonome 0.9.11 LICENSE gives every font in it as
  public domain, free to modify, convert, embed and redistribute) in that
  format, converted by Wei Mingzhi (`openbios/charset/README.md`). Pinned
  in cpmfile.json (`openbios-font1`, `openbios-font2`, SHA-512) and fetched
  by cmake/ps1.cmake into the package cache, never into git. The HLE BIOS
  puts them in the ROM at BFC66000h and BFC69D68h, where OpenBIOS links
  them (`psx-bios.ld`), and its B(51h) Krom2RawAdd and B(53h) Krom2Offset
  take OpenBIOS's layout for this font (`charset/sjis.c`, newBiosTable)
  (src/sys/ps1/bios/kanji.lisp).
- **[BEETLEPSX]** Mednafen's PlayStation core as libretro carries it,
  *beetle-psx-libretro*, https://github.com/libretro/beetle-psx-libretro,
  commit `03f47c07e409c0c3ab4b8127fc0f26ba4ac74df6` (2026-12-05),
  GPL-2.0-or-later. Read for behaviour only: the GPU's drawing time,
  `DrawTimeAvail` (`mednafen/psx/gpu.c`: two units a CPU cycle, GPUSTAT.26
  low while it is spent, GP0(02h) 46 + (width / 8 + 9) a row, GP0(80h)
  2 a pixel, GP1(00h) and GP1(01h) ending it; `gpu_polygon.c`: a
  triangle's setup 64 + 18, 28 + 18 for a quad's second, 150 * 3 Gouraud
  and textured, 96 * 3 Gouraud, 60 * 3 textured, a row 2 a pixel shaded or
  textured, 1.5 blended or mask-tested, else 1; `gpu_sprite.c`: 16, a row
  its width and half again blended; `gpu_line.c`: 16, 2 a step). Its texture
  and CLUT cache charges are not modelled. src/isa/psxgpu (GPU-WORK) and
  src/sys/ps1/dma.lisp take these numbers, which [PSXSPX] does not give.
- **[OPTN64]** optn64, the author's N64 emulator (an i386 core in AT&T
  assembly with a DOS port), commit `75bdb30` (2026-11-29). Its 3dfx
  driver, `core/dos/voodoo.s`, `core/dos/voodoo.inc`, `core/dos/vd_kernel.s`
  and docs/platforms.md ("The 3dfx kernel"), is what a working driver for
  real cards does; read for facts only, nothing copied. The register
  offsets of voodoo.inc check the generated tables (tests/isa/voodoo,
  voodoo_regs); the PCI scan (vendor 121A, devices 0001 and 0002, BAR0 of
  16 MiB, initEnable at config 0x40), the reset and video set-up order,
  the 640x480 timings, the PLL writes through dacData and the 150 pages of
  fbiInit2 are src/isa/voodoo/host.lisp's and display.lisp's; its combiner search on four
  pseudo-random input sets (the guest combine matched by trial, fallbacks
  counted) is what src/isel/vd.lisp does with a proof instead. Its RDP
  mapping (docs/platforms.md "The 3dfx kernel", core/hle/raster.s,
  vd_kernel.s) is what src/present/vdgfx.lisp + src/sys/n64/rdppair.lisp follow, re-derived
  from src/isa/rdp: the primitive and environment colours in color0 and
  color1, the shade-free part of the combiner baked into the texture, a
  texture of one wrap period or the clamp range at a power of two up to
  256 texels with aspect up to 8:1, the 16-bit texel format chosen by
  content, a cache of uploaded textures, the blender as alphaMode's
  factors, the fog unit with the shade alpha, decal depth as a bias,
  depth fills when the colour image is the Z image, and the colour image
  read back before a TMEM load.
  Its loader `dos/o64.asm` (O64.COM, nasm Intel syntax) is taken, at the
  user's word (the author's own project), and translated to AT&T syntax as
  tools/dosload/dosload.S: the CPU and FPU checks, XMS, the demand paging
  and region table, rm_call, the clock, ring 3 with a TSS, the report.
  The file and console calls, X_MAPFILE of any file, mkdir and the exit
  port are this tree's (tools/dosload/README.md). The disk making of
  `dos/mkdisks.sh` and the 86Box driving of `dos/run86.py` are redone in
  tools/dosload/dos86.py; its `dos/86box.patch` (port 0xE9 to a file, the
  exit port 0xEA, the manager's screenshot/key/regs) is what the DOS tests
  need in 86Box.
- **[MAME]** MAME, https://github.com/mamedev/mame, BSD-3-Clause, commit
  `9827254c` (2026-11-18), `src/devices/video/voodoo.cpp` and
  `voodoo_render.cpp`. Read for facts only where [SST1] is silent or
  terse, nothing copied: the dither matrices and the 8-to-5/6-bit dither
  formulas, which it calls hardware-verified (raster.lisp, `vd-dither`);
  the start-and-step arithmetic of the iterated parameters from vertex A's
  pixel (`dx = x - (ax >> 4)`) and the subpixel adjustment (9.4); the
  W-float formula (`compute_wfloat`); the order of the combine's steps
  (sub, factor XOR #xFF then + 1, add, clamp, invert) and of the alpha
  blend's factors (each + 1, AONE 256). Its N64 software list
  `hash/n64.xml`, same commit: the games it notes as "Requires [16KB
  EEPROM]" and Mario Party 3's board parts (U2 BK16D), for the 16 Kbit
  EEPROM boards (src/sys/n64/cart.lisp, `find-save-type`).
- **[86BOX]** 86Box, https://github.com/86Box/86Box, GPL-2.0-or-later,
  commit `3434f88` (2026-11-29), `src/video/vid_voodoo*.c`. Read for facts
  only, to confirm [MAME]'s where they agree (the fog table's index and
  blend); nothing copied. The same tree, built with [OPTN64]'s
  `dos/86box.patch`, runs the DOS tests (tools/dosload/dos86.py): machine
  `alfredo` (Intel Classic/PCI, i486DX2-66), its `voodoo_2` card, and its
  SoftFloat x87 (`fpu_softfloat = 1`; the default x87 rounded a 64-bit
  FILD to 53 bits in tests/lower/x87.lisp case 4).
- **[PCI21]** PCI Special Interest Group. *PCI Local Bus Specification*,
  Revision 2.1, 1 June 1995. Section 3.7.4, the two configuration
  mechanisms (#1: the address dword at 0CF8h, the data at 0CFCh; #2: the
  key and function at 0CF8h, the bus at 0CFAh, the space at C000h-CFFFh)
  and how software finds which one a board has:
  tools/ctil/resolute/dos/vdpci.c. 86Box's `src/pci.c` [86BOX] implements
  the same ports.
- **[MSUN]** FreeBSD 15.1's libm (msun), `/usr/src/lib/msun/src/s_fmaf.c`
  (David Schultz, BSD-2-Clause): its method for a correctly rounded fmaf
  from double arithmetic (the half-way case decided by a sum toward zero),
  written again in tools/ctil/resolute/dos/dosrt.c for the i486. The
  host's 32-bit libm.a is not linked there: it uses SSE.
- **[FREEDOS]** FreeDOS 1.4, the "LiteUSB" image `FD14-LiteUSB.zip`
  (`FD14LITE.img`: kernel 2043, FreeCOM 0.86, HimemX 3.38), the DOS of the
  DOS tests; tools/dosload/dos86.py makes its boot disk from the zip,
  outside the tree. The loader's INT 21h and XMS calls are [OPTN64]'s,
  plus INT 21h 39h (mkdir) for the guest file system and X_DOS's (3Ah,
  40h with CX 0, 41h, 4Eh, 4Fh, 56h, 60h, 68h: their registers and the
  DTA's layout from memory *(unverified)*, checked by tests/dos/hello.lisp
  in 86Box).
- **[LLVMMC-A64]** LLVM 19.1.7, `llvm-mc --triple=aarch64
  -mattr=+neon,+crypto,+crc -show-encoding` (the FreeBSD package
  `llvm19-19.1.7_4`, `/usr/local/bin/llvm-mc`): the words of
  tests/isa/a64/vsem.lisp and vprog.lisp, and the assembler of
  tests/isa/a64/qemu's simd.s and vec.s.
- **[QEMU-A64]** QEMU 11.1.2, `qemu-aarch64 -cpu cortex-a57` (the FreeBSD
  package `qemu-11.1.2_1`, `/usr/local/bin/qemu-aarch64`): the independent
  check of tests/isa/a64/qemu (a64_qemu, a64_qemu_simd, a64_qemu_vec).
  Its Arm FP is QEMU's softfloat with Arm's NaN, flush and rounding rules
  (target/arm), apart from the Sail.
- **[CRCCAT]** G. Cook. *Catalogue of parametrised CRC algorithms*,
  https://reveng.sourceforge.io/crc-catalogue/: the check values of
  "123456789", CBF43926h for CRC-32/ISO-HDLC and E3069283h for
  CRC-32/ISCSI (CRC-32C), which tests/isa/a64/vsem.lisp expects of CRC32B
  and CRC32CB from all ones, inverted at the end *(unverified: from
  memory; the implementation gives them)*.
- **[LLVMMC]** LLVM 23.1.2, `llvm-mc --triple=riscv64 -show-encoding` (the
  FreeBSD package `llvm23`): the RV64 words that tests/isa/rv64/enc.lisp
  expects, an assembler written apart from riscv-opcodes. Likewise
  `--triple=mipsel -mcpu=mips1` and `--triple=mips64el -mcpu=r5900` for the
  MIPS words of tests/isa/mips/enc.lisp, enc1.lisp, gte.lisp and eeenc.lisp,
  apart from binutils (the R5900's MIPS III; movn/movz with `-mcpu=mips4`,
  which LLVM's r5900 does not enable). LLVM's r5900 has MIPS III but not the
  EE's own instructions: those are checked against [PCSX2]'s decode tables;
  its mips1 has no rfe, cfc2, ctc2, bc2f, bc2t: those are checked against
  [PSXSPX]'s encoding table. And LLVM 19.1.7, `llvm-mc -triple=i386 -x86-asm-syntax=intel
  -show-encoding` and `llvm-mc -disassemble -triple=i386` (the FreeBSD
  package `llvm19`): the IA-32 bytes of tests/isa/i386/enc.lisp, step.lisp
  and lower.lisp, apart from the SDM's tables that sdmgen reads.
  `--triple=mips -mcpu=mips3` gives the N64 RSP's scalar words of
  tests/isa/mips/rsp.lisp (the RSP's own vector words come from
  [AETHER64]'s tests/test_rsp.c).
  `--triple=mips64 -mcpu=mips3` (llvm-mc23) gives the VR4300's words of
  tests/isa/mips/vrenc.lisp (MIPS III big-endian, its FPU, COP0 and the
  TLB instructions).

- **[SDL3MTL]** Simple DirectMedia Layer 3,
  https://github.com/libsdl-org/SDL, tag `release-3.4.22` (commit
  `4efb4a0d95e8187a77f2574d197e6843e483c5bf`, 2026-12-01), Zlib
  (`LICENSE.txt`). Cocoa and UIKit Metal window integration
  (`src/video/cocoa/SDL_cocoametalview.m`, `SDL_WINDOW_METAL`,
  `SDL_Metal_CreateView`, `SDL_Metal_GetLayer`, `SDL_Metal_DestroyView`
  before `SDL_DestroyWindow`, `CAMetalLayer`) used by
  `tools/ctil/resolute/sdl3/sdl3.c` and `tools/ctil/resolute/metal/present.m`.

- **[GPGX]** Eke-Eke. *Genesis Plus GX*,
  https://github.com/ekeeke/Genesis-Plus-GX, custom non-commercial
  licence (facts reference only, never translated). Read for hardware
  facts: odd-address VRAM word byte-swap behaviour and 68000 word access
  to the Z80 window (src/sys/md/vdp.lisp, mem.lisp). *(unverified: read
  from memory.)*

- **[V86]** copy/v86, https://github.com/copy/v86, BSD-2-Clause, commit
  `3d290f2fcdde31e41a70374fc87fc6ba19bc6849` (2026-11-27, tag `latest`):
  a PC emulator in the browser. Its x86-to-WASM code generation, shared
  linear memory and `WebAssembly.Table` dispatch are the reference for
  the web target's WASM CPU host.
- **[DAWN]** Google Dawn, https://github.com/google/dawn, BSD-3-Clause,
  commit `07f44132da9556445ac8b70e7163366f90934f1f` (2026-12-14, the
  release `v20261211.183201` is
  `dbdf36e39da2587394fba324559ee99303de585a`): the WebGPU
  implementation of Chromium, with Tint (`src/tint`) and emdawnwebgpu
  (`src/emdawnwebgpu`). Facts: WebGPU validation and limits, the WGSL
  front end, and the browser's shader path.
- **[WGPU]** gfx-rs/wgpu, https://github.com/gfx-rs/wgpu, MIT or
  Apache-2.0 (`LICENSE.MIT`, `LICENSE.APACHE`), commit
  `5770190218ca352123caf4a97db26b304b5a30da` (2026-12-14, the release
  `v31.0.1` is `c1581b33f57e9fa48a2fa9dcaa2f7d367abd4951`): the WebGPU
  implementation in Rust, with Naga in `naga/`. Facts: WGSL parsing and
  validation, and WebGPU behaviour on native APIs.
- **[WGPUNATIVE]** gfx-rs/wgpu-native,
  https://github.com/gfx-rs/wgpu-native, Apache-2.0, commit
  `418b61e84a87cfb3230f11f89ec7230b43dd6f8d` (2026-12-04, the release
  `v29.0.1.1` is `6aed50955d934ac36049ba8d002034841633ae02`): the C API
  of wgpu, one implementation of the webgpu.h ABI.
- **[NAGA]** Naga, https://github.com/gfx-rs/naga, MIT or Apache-2.0
  (`LICENSE-MIT`, `LICENSE-APACHE`), commit
  `92e41b43e437146b5d946eb238de963be1168016` (2023-10-25, release
  `v0.14.0`): the WGSL front end and validator. The repository is
  archived, and the current Naga is `naga/` of [WGPU].
- **[WABT]** WebAssembly/wabt, https://github.com/WebAssembly/wabt,
  Apache-2.0, commit `d3752ad25fc31abde55a8a2615954179e3a65481`
  (2026-12-10, the release `1.0.42` is
  `ff0ef7e0009402740c805a9744c09b05be063e48`): `wat2wasm`, `wasm2wat`
  and `wasm-validate`, an independent grammar and validator for the
  emitted modules.
- **[BINARYEN]** WebAssembly/binaryen,
  https://github.com/WebAssembly/binaryen, Apache-2.0, commit
  `e986a1bcd493584fb10e5bfdb45bfa5f2a081d12` (2026-12-14, the release
  `version_134.a` is `96cb28d3fa8d8a3cb2165579b1543f8f19eeea5f`): the
  WASM optimizer and code generator, for the shape and size of the
  emitted module.
- **[WASMTOOLS]** Bytecode Alliance, wasm-tools,
  https://github.com/bytecodealliance/wasm-tools, Apache-2.0 with the
  LLVM exception and MIT (`LICENSE-APACHE`,
  `LICENSE-Apache-2.0_WITH_LLVM-exception`, `LICENSE-MIT`), commit
  `8b32a4bb8a3061becda89c7c1514ce490a730c80` (2026-12-14, the release
  `v1.264.0` is `9929c14cfcaf56a0024eb43f7e41495bcda14cbc`):
  `wasm-validate`, `wasm-print` and the test-program generators.
- **[WASMTIME]** Bytecode Alliance, Wasmtime,
  https://github.com/bytecodealliance/wasmtime, Apache-2.0 with the LLVM
  exception (`LICENSE`), commit
  `cf2ecf3997d25438ec46f99ab49e55e13deefa83` (2026-12-14, the release
  `v48.0.11` is `4a166e807614dfd4fd21a7deff9b53983e1b7651`): the native
  WASM execution oracle, and its WASI implementation.
- **[EMSCRIPTEN]** Emscripten,
  https://github.com/emscripten-core/emscripten, MIT and NCSA
  (`LICENSE`), commit `8019f5e95806dee5bb1addd0e252db9555a993c2`
  (2026-12-14, the release `7.0.5` is
  `8a4769663e53a3b44b1da03809cb079b45e032a4`): the wasm32 C99
  toolchain, `emdawnwebgpu`, and the Web Worker, `SharedArrayBuffer`,
  OPFS and IndexedDB glue.
- **[GCWEBGPU]** alishobeiri/gamecube-webgpu,
  https://github.com/alishobeiri/gamecube-webgpu, GPL-2.0-or-later (the
  SPDX headers and README, facts only, never translated), commit
  `833644c0581bdfa31dde738074c3b977d511468f` (2026-12-10): a GameCube
  emulator in the browser, PowerPC to WASM and a WebGPU renderer.
- **[N64RECOMP]** N64Recomp, https://github.com/N64Recomp/N64Recomp,
  MIT, commit `598ce2080004a5672d604dceadbda436045307b7` (2026-11-03):
  a static recompiler for N64 code. Its one release (`mod-tool-release`,
  `989a86b36912403cd323de884bf834f2605ea770`, 2025-02-27) is the mod
  tool, not the recompiler.
- **[RT64]** RT64, https://github.com/rt64/rt64, MIT, commit
  `d9817c68ffd7328cd0af383af124971489366e18` (2026-10-24): the N64
  renderer on modern GPU APIs, the rendering patterns the web target
  adapts to WebGPU.
- **[SDLWEB]** Simple DirectMedia Layer 3,
  https://github.com/libsdl-org/SDL, tag `release-3.4.22` (commit
  `4efb4a0d95e8187a77f2574d197e6843e483c5bf`, 2026-12-01), Zlib
  (`LICENSE.txt`). The Emscripten port: the browser main loop
  (`src/main/emscripten`), video (`src/video/emscripten`), audio
  (`src/audio/emscripten`), gamepad (`src/joystick/emscripten`),
  filesystem (`src/filesystem/emscripten`) and the camera, locale,
  misc, power and sensor ports. The Metal facts are [SDL3MTL].
- **[CRYPTONOTES-15]** Anthropic crypto-notes,
  https://github.com/anthropics/crypto-notes, `notes/000015-processor-model`,
  commit `a9d52cd52f439085d5bcb306a8c318cd258878e9` (2026-12-22), MIT / CC0
  (`LICENSE`, facts only). Known faults in external ISA models and
  emulators checked as evaluator cases (`tests/isa/x86/errata.lisp`,
  `tests/isa/arm/a64/errata.lisp`): `sail-x86` patch 4 (`vpshufb` under an
  AVX-512 opmask takes one mask bit per byte, `lean/sail/patch.py`),
  `sail-x86` patch 11 (VEX memory forms `0F 51`–`5F`, `vpermilps`,
  `vpermilpd`, `vcvtpd2dq`, `vmovddup`, `vcvtdq2pd` read only their
  operand's width, `lean/sail/patch.py`), `sail-arm` Lean patches A
  (`asl_Int` signedness for negative values and products) and Q (exact
  integer truncating division for `udiv`/`sdiv` rather than floating-point
  reals), and QEMU 10.0 SVE2 at 256 bits (`ld1 {v1.d}[1], [x1]` preserving
  upper lanes `[255:128]` where Neoverse V1 zeroes them,
  `results/emulators.txt`).

## Measurements

- **[APPLEM5]** Capabilities and Metal 4 object creation probed on an Apple
  M5 MacBook Air (`applegpu_g17g`, `Apple10`, macOS `27.2.1` build
  `26B131`, macOS SDK `27.2` build `26B118`, 2026-12-04):
  `hasUnifiedMemory=true`, `argumentBuffersSupport=Tier2`,
  `MTLGPUFamilyApple1` through `Apple10` and `Metal4` supported (`Mac2`
  deprecated in macOS 27.0 in favour of `Apple7`,
  `isDepth24Stencil8PixelFormatSupported=false`), and `MTLResidencySet`,
  `MTL4CommandQueue`, `MTL4CommandAllocator`, `MTL4CommandBuffer`, and
  `MTL4ArgumentTable` creation verified under `MTL_DEBUG_LAYER=1` and
  `MTL_SHADER_VALIDATION=1` (`tools/ctil/resolute/metal/`).
- **[GT1030]** Costs and limits measured on, or reported by, the author's
  NVIDIA GT 1030: the gp108 cost model ([UCAS]) and the device limits and
  format support from `vulkaninfo --json` at build time
  (`XSPE_VK_LIMITS=device`). Its driver 580 (FreeBSD) refuses a
  `vkAllocateMemory` of 256 MB from each memory type but type 7 (the
  device-local one, which gives 512 MB): `VK_ERROR_OUT_OF_DEVICE_MEMORY`,
  where 240 MB is given, although its heaps are
  2048 MB device-local, 18345 MB system and 246 MB device-local
  host-visible, and `maxMemoryAllocationSize` says 4292870144: a probe of
  each type in steps of 16 MB, 2026-12-03 (the split upload buffer of
  `tools/ctil/resolute/vulkan/present.c`).
- **[RTX4090]** Costs measured on an NVIDIA GeForce RTX 4090 (AD102, sm_89;
  driver 621.01, Windows 11, SM clock 2775 MHz) by ucas's GT 1030 corpus,
  2026-12-01: the ad102 cost model ([UCAS], `tests/rtx4090`).
- **[GA104]** Costs measured on an NVIDIA GeForce RTX 3060 Ti (GA104, sm_86;
  driver 620.70.06) by ucas's GT 1030 corpus, 2026-11-16: the ga104 cost
  model ([UCAS], `tests/ga104`).
- **[VANGOGH]** Costs measured on the Steam Deck's AMD Custom GPU 0932
  (VanGogh, gfx10.3 / RDNA2; RADV, Mesa 26.x) by ucas's GT 1030 corpus,
  2026-11-16, the mean of two runs: the vangogh cost model ([UCAS],
  `tests/vangogh`).
- **[NAVI22]** Vulkan command prices measured on an AMD Radeon RX 6700 XT
  (NAVI22, vendorID 0x1002, deviceID 0x73df; RADV, Mesa 26.2.6; Gentoo
  Linux 6.18.60, Ryzen 5 7500F) by `tools/vkcost`, 2026-12-05, five runs:
  the navi22 cost model's Vulkan rows (`tools/vkcost/results/amd/rdna2/navi22/73df-c5/radv/v1`,
  its `report.md`).
- **[X87HOST]** The x87's transcendental instructions (FSIN, FCOS, FSINCOS,
  FPTAN, FPATAN, F2XM1, FYL2X, FYL2XP1) measured against MPFR [MPFR] on an
  Intel Core i3-7020U (Gentoo Linux), 2026-12-07, 300 random operands per
  instruction, rounding control and precision control: the precision
  control changes no result; 90% to 98% of the results are the correctly
  rounded value of the operand reduced by the nearest multiple of pi/2 of
  the 66-bit Pi C90FDAA22168C234CH * 2^-66 (two operands of a dump
  matched it within 0.23 and 0.19 ulp where the true pi is 1785 and 5984
  ulps away), the rest one unit in the last place from it; the 3624 cases
  of i386_x87diff made on it (seed 7) all agree with the description, the
  transcendental results within one unit. On the core: every computed
  result sets PE, also an exact one (log2 8 = 3, F2XM1 of 1); a special
  result (a zero, an infinity, FYL2X's log2 1) does not;
  F2XM1 of a finite |x| > 1 gives x with PE, of -infinity -1 and of
  +infinity +infinity, both without PE; FYL2XP1 of x <= -1 gives x with
  PE, of -infinity the indefinite with IE, of any other x out of its range
  y log2(1 + x); FSIN, FCOS and FPATAN of an operand under about 2^-64
  give the operand (or 1) with PE in every rounding control, not its
  neighbour toward zero. The same on an AMD Ryzen 5 7500F (Gentoo Linux,
  the same day): the same 66-bit Pi, 96.6% to 99.3% of the results its
  correctly rounded value; the same results out of the ranges and the
  same PE; from the Intel core's it differs by one unit in the last place
  at times, and in C1.
- **[HWTEST-RPCS3-19251]** RPCS3 pull request #19251, "rsx: Implement flat
  shading semantics", https://github.com/RPCS3/rpcs3/pull/19251, merged
  2026-08-21 as `b97f4bd8da001396e62b5990b6563c929ec4aaa5`, with the
  `HWTEST` label (RPCS3 is GPL-2.0-only, facts only, no code ported). A
  hardware test on a real PS3 shows flat-shaded triangles ABC, CAB and BCA
  give the whole triangle the colour of the last submitted vertex. Used by
  `rsx-reset-clip` (`src/isa/rsx/nv4097.lisp`) and checked in
  `tests/isa/rsx/viewportz.lisp`.
- **[PS3HEN]** PS3HEN, https://github.com/PS3Xploit/PS3HEN, commit
  `a8c849edf7d81617931d28151fe2ef4cb959ea0f` (2026-12-13, GPL-3.0): `payload/modulespatch.c`, read for facts only:
  when it takes its patches out of LV2 as a SELF is decrypted (`post_lv1_call_99_wrapper`: the word at 0x48 of the
  SELF's header is 0x200 or more, or 0x130), and that it reads 0x400 bytes of each segment (`modules_patching`)
  (tools/lv2/lv2pack.py).
- **[PS3CON]** Measured on a PS3 console, system software 4.92 with
  PS3HEN, 2026-12-04, by homebrew built with PSL1GHT (ps3dev's nightly of
  2026-11-16), each launched from the home menu. The main thread's stack
  (`sys_ppu_thread_get_stack_information` in `main`) for the
  `primary_stacksize` of `sys_process_param` (version 0x330000, SDK
  0x192001): 0x2000, 0x4000, 0x8000, 0x20000 and 0x100000 give as much;
  0x18800 gives 0x19000; 0x70, 0x800, 0xFFF, 0x100001, 0x101000, 0x400000
  and 0x400800 give 0x10000. 0x70 gives 0x10000 with versions 0x1 and
  0x9000 and SDK 0x330000 too. At 0x1000 the program does not reach its
  first write, also one that uses no stdio, where 0xFFF runs on 64 KiB:
  0x1000 is taken as 4 KiB, too small for its start *(inferred)*.
  Amberlith's clocks family (scarletnx/amberlith, commit `27ca678`), whole:
  `videoGetState` says the mode is 59.94 Hz; `gcmGetVBlankCount` comes
  59.9398 times a second by `mftb` (-4.8 parts in a million from
  60000/1001), and `mftb` counts 79800385 a second against it; over 120
  vblanks `sys_time_get_current_time` and the C library's clocks agree
  with `mftb` within 0.9 parts in a million; `nanosleep` of 1, 5 and 20 ms
  (`sys_timer_usleep`) ends 9 to 16 us late by `mftb`, never early.
- **[LINUXERRNO]** The Linux kernel's user-space headers, linux-api-headers
  7.1 (Arch Linux package `1:7.1-1`), `asm-generic/errno-base.h` and
  `asm-generic/errno.h`, GPL-2.0 WITH Linux-syscall-note: the error numbers
  of the network state (`src/lib/net.lisp`) and of loopnet, which are
  Linux's, as ScarletNX's `abi/errno.inc` [SCARLETNX] has them.
- **[LINUXSOCK]** Measured on Linux 7.3.7 (x86-64), 2026-12-07, with C
  programs of ours. The initial values of `getsockopt` on a new socket:
  SO_RCVLOWAT and SO_SNDLOWAT 1, IP_TTL 64, IP_MULTICAST_TTL 1,
  IP_MULTICAST_LOOP 1, IPV6_UNICAST_HOPS 64, IPV6_MULTICAST_HOPS 1,
  IPV6_MULTICAST_LOOP 1, IPV6_V6ONLY 0, IPV6_MULTICAST_IF 0, TCP_KEEPINTVL
  75, TCP_KEEPCNT 9, TCP_MAXSEG 536 (before a connect); TCP_KEEPIDLE is the
  sysctl `net.ipv4.tcp_keepalive_time`, 120 on that host, and the kernel's
  own default is 7200 *(unverified)*. Over TCP on 127.0.0.1 (`poll` with
  no wait): a new or bound stream is OUT and HUP, a listening one with
  nothing to accept has no bit, new datagrams are OUT; a connected
  end with nothing to read is OUT; after the other end's
  `shutdown(SHUT_WR)` it is IN, OUT and RDHUP (no HUP); after its own
  `shutdown(SHUT_WR)` too it is IN, OUT, RDHUP and HUP; after the other
  end's `close` it is IN, OUT and RDHUP. `src/lib/net.lisp` (`net-events`)
  gives these bits on the loop backend.
- **[MEDIABENCH]** tests/media/bench.c on fbsd-srv (FreeBSD 15, Intel
  Core i5-9400, 6 cores; the host shared, load average 21), 2026-12-09:
  FFmpeg 9.0.2 (libavcodec 63.1.102) as cmake/ffmpeg.cmake builds it, one
  thread a decoder, on tests/media/data's streams; 3 s a measure. A packet:
  H.264 176x144 103.6 µs (send_packet median 92.5 µs, p99 281.4 µs), JPEG
  320x240 162.7 µs, MP3 frame 28.1 µs, AAC frame 7.5 µs; libswscale to RGBA
  6.2 ns a pixel; avcodec_open2 AAC 254 µs; memcpy 82 ns a thousand bytes.
  The stage shares and the derived headers' times: docs/media.md, "The
  baseline"; the costs in src/hostisa/media/ffmpeg.lisp.

## Android (docs/android.md)

- [NDK-R30] Android NDK r30 (LTS), Pkg.Revision 30.0.16248370,
  `https://dl.google.com/android/repository/android-ndk-r30-linux.zip`, 738633529 bytes, SHA-1
  `5107f898313790e449e87eee2183d9a20602dee9` (as published on developer.android.com/ndk/downloads), SHA-256
  `753611f410d002cfcd3f3dc2ef49aad532089d3180b436c060a90bf0fcb64df2`. clang 21.0.0, API levels 21 to 37. Its
  sysroot's uapi headers are Linux 6.19.0's (LINUX_VERSION_CODE 398080); sound/asound.h is SNDRV_PCM_VERSION 2.0.18.
  Used for API 21 and later; unpacked to ~/.cache/android/ndk-r30, given as XSPE_ANDROID_NDK.
- [NDK-R23C] Android NDK r23c, Pkg.Revision 23.2.8568313,
  `https://dl.google.com/android/repository/android-ndk-r23c-linux.zip`, SHA-1
  `e5053c126a47e84726d9f7173a04686a71f9a67a` (as in dl.google.com/android/repository/repository2-3.xml), SHA-256
  `6ce94604b77d28113ecd588d425363624a5228d9662450c48d2e4053f8039242`. API levels 16 to 31. Used for API 16 to 20.
- [NDK-R14B] Android NDK r14b, Pkg.Revision 14.1.3816874,
  `https://dl.google.com/android/repository/android-ndk-r14b-linux-x86_64.zip`, SHA-1
  `becd161da6ed9a823e25be5c02955d9cbca1dbeb` (as in the NDK wiki's Unsupported-Downloads page,
  github.com/android/ndk/wiki/Unsupported-Downloads), SHA-256
  `0ecc2017802924cf81fffc0f51d342e3e69de6343da892ac9fa1cd79bc106024`. Platforms android-9 to 24, clang 3.8. Used
  for API 9 to 15.
- [NDK-R10E] Android NDK r10e (RELEASE.TXT "r10e-rc4 (64-bit)"),
  `https://dl.google.com/android/repository/android-ndk-r10e-linux-x86_64.zip`, 1110915721 bytes, SHA-1
  `f692681b007071103277f6edc6f91cb5c5494a32` *(unverified: no published value found on the official pages)*,
  SHA-256 `ee5f405f3b57c4f5c3b3b8b5d495ae12b660e03d2112e4ed5c728d349f1e520c`. Platforms android-3, 4, 5, 8, 9,
  12 to 19, 21; clang 3.6. Used for API 1 to 8 (1 and 2 with android-3's static libc).
- [ANDROID-SDK] Android SDK pieces in ~/.cache/android/sdk, hashes as in
  dl.google.com/android/repository/repository2-3.xml: cmdline-tools 24.0 (`commandlinetools-linux-17093898_latest.zip`,
  SHA-1 `004febf4fc1c08a429c3a8bb9811ce5b48c69652`, SHA-256
  `c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3`); build-tools 37.0.0
  (`build-tools_r37_linux.zip`, SHA-1 `70954e99f4c3d9d46ee70fa32624672fe7cd6ebe`, SHA-256
  `01af179347cbcd9c208b7f8171f7b21f6dd1d2f85bcd15e88caa51d5d7b86060`; aapt2 2.20-15087165, apksigner 0.9 run as
  `java -jar lib/apksigner.jar`); platform android-30 (`platform-30_r03.zip`, SHA-1
  `e7c6280901dcfa511af098d67dd88c4dfcbc6ea2`, SHA-256
  `f3f5b75744dbf6ee6ed3e8174a71e513bfee502d0bc3463ea97e517bff68d84e`). JDK: openjdk 26.0.2 (/usr/local/bin/java).
- [NDK-CHANGES] The NDK's changelogs, github.com/android/ndk/wiki (Changelog-r10 to Changelog-r26), read 2026-12:
  r11 (Froyo and older to be dropped), r15 (Gingerbread dropped, lowest level 14), r16 (armeabi deprecated), r17
  (ARMv5 and MIPS removed), r18 (API 14 and 15 removed, lowest 16), r23 (16 to 18 to be dropped), r24 (lowest 19),
  r25 (19 and 20 to be dropped), r26 (lowest 21). Saved in ~/.cache/android/wiki.
- [BIONIC-PIE] bionic's dynamic linker and PIE: Android 4.1 (API 16) takes PIE executables, Android 5.0 (API 21)
  refuses dynamic executables that are not PIE (android.googlesource.com/platform/bionic,
  android-changes-for-ndk-developers.md, "PIE"). A static executable is not loaded by the linker.
- [NDK-AAUDIO] AAudio, r30's `aaudio/AAudio.h`: every function `__INTRODUCED_IN(26)`.
  [AAUDIO] developer.android.com/ndk/guides/audio/aaudio/aaudio (read 2026-12): EXCLUSIVE + LOW_LATENCY, the MMAP
  path from Android 8.1 (API 27) where the HAL has it, the buffer of two bursts.
- [NDK-SLES] OpenSL ES for Android, developer.android.com/ndk/guides/audio/opensl (read 2026-12): the Android simple
  buffer queue, Enqueue keeping the caller's address, the fast track's conditions; r30's SLES/OpenSLES.h marks
  slCreateEngine deprecated in API 30. libOpenSLES first in r10e's android-9.
- [NDK-SC] r30's `android/surface_control.h`: ASurfaceControl_createFromWindow, ASurfaceTransaction_create, _apply,
  _setBuffer, _setOnComplete, _setDesiredPresentTime, _setVisibility, ASurfaceTransactionStats_getPreviousReleaseFenceFd
  `__INTRODUCED_IN(29)`; ASurfaceTransaction_setFrameRate 30; _setOnCommit 31.
- [NDK-AHB] r30's `android/hardware_buffer.h`: AHardwareBuffer_allocate, _describe, _release,
  _sendHandleToUnixSocket `__INTRODUCED_IN(26)`; the usage flags COMPOSER_OVERLAY, CPU_WRITE_OFTEN.
- [AOSP-AHB-SOCKET] AOSP frameworks/native libs/nativewindow/AHardwareBuffer.cpp (branch main, read 2026-12):
  sendHandleToUnixSocket writes the native handle's ints as data and its fds as one SCM_RIGHTS message.
- [NDK-CHOREO] r30's `android/choreographer.h`: AChoreographer_getInstance and postFrameCallback 24 (a `long` frame
  time), postFrameCallback64 29.
- [NDK-NW] r30's `android/native_window.h`: ANativeWindow_lock, _unlockAndPost, _setBuffersGeometry (android-9's
  libandroid in r10e); ANativeWindow_setBuffersTransform 26.
- [NDK-NA] r30's `android/native_activity.h`: ANativeActivity_onCreate and its callbacks (android-9).
- [AOSP-APPDIRS] AOSP frameworks/base core/java/android (branch main, read 2026-12): app/NativeActivity.java gives the
  activity getFilesDir() and getExternalFilesDir(null); app/ContextImpl.java and os/Environment.java put an app's
  `files` and `cache` side by side, internal and external; app/ActivityThread.java sets TMPDIR to getCacheDir() from
  android13-release on (not in android12-release). The storage model: developer.android.com/training/data-storage/
  app-specific, as #1802 quotes it.
- [NDK-INPUT] r30's `android/input.h`: AInputQueue_getEvent, _hasEvents, _preDispatchEvent, _finishEvent,
  AKeyEvent_getKeyCode (android-9); AMotionEvent_getAxisValue (android-13); event times in CLOCK_MONOTONIC
  nanoseconds. [NDK-KEYCODES] r30's `android/keycodes.h`.
- [ANDROID-VIEW] platform-30's `data/api-versions.xml`: View.requestUnbufferedDispatch(int) since 30,
  requestUnbufferedDispatch(MotionEvent) since 21.
- [LINUX-ASOUND] Linux `include/uapi/sound/asound.h` as r30's sysroot has it (6.19.0, PCM protocol 2.0.18): the PCM
  ioctls and the status/control mmap offsets. tnauapi.h is its pre-time64 subset for the NDKs before r16.
- [LINUX-INPUT] Linux `include/uapi/linux/input.h` and `input-event-codes.h` as r30's sysroot has them; FreeBSD's
  `dev/evdev/input.h` (FreeBSD 15). [LINUX-GAMEPAD] the kernel's Documentation/input/gamepad.rst (6.19): BTN_SOUTH
  etc. by place. [HID-UT] USB HID Usage Tables 1.5, page 07h.
- [LINUX-KMS] Linux `include/uapi/drm/drm.h` and `drm_mode.h` as r30's sysroot has them: the atomic ioctl,
  DRM_MODE_ATOMIC_NONBLOCK, DRM_MODE_PAGE_FLIP_EVENT, the dumb buffers, PRIME; IN_FENCE_FD and OUT_FENCE_PTR from
  Linux 4.10.
- [QCKGSL-IMPORT] [QCKGSL] msm_kgsl.h as Mesa 26.3.1 keeps it (src/freedreno/vulkan/msm_kgsl.h):
  IOCTL_KGSL_GPUOBJ_IMPORT (09h, 48h), IOCTL_KGSL_GPUOBJ_INFO (09h, 47h), IOCTL_KGSL_TIMESTAMP_EVENT (09h, 33h,
  _IOWR), KGSL_USER_MEM_TYPE_DMABUF 3, KGSL_TIMESTAMP_EVENT_FENCE 2; turnip's tu_knl_kgsl.cc takes the same steps.

### Android arm64 HLE (src/os/android, src/sys/android/arm64)

- **[BIONIC-TLS]** Android Open Source Project, `platform/bionic`
  (`libc/platform/bionic/tls_defines.h`, Apache-2.0, https://android.googlesource.com/platform/bionic):
  AArch64 `TPIDR_EL0` TLS slot layout (`TLS_SLOT_SELF` 0, `TLS_SLOT_THREAD_ID` 1,
  `TLS_SLOT_ERRNO` 2, `TLS_SLOT_BIONIC_TLS` 3, `TLS_SLOT_DTV` 4, `TLS_SLOT_STACK_GUARD` 5,
  `TLS_SLOT_DLERROR` 6, `TLS_SLOT_OPENGL_API` 7, `TLS_SLOT_OPENGL` 8, `TLS_SLOT_SANITIZER` 9,
  `TLS_SLOT_ART_THREAD_SELF` 10) (`src/os/android/mem.lisp`).
- **[LINUX-A64-ABI]** Linux kernel `include/uapi/asm-generic/unistd.h` (GPL-2.0 WITH
  Linux-syscall-note, as in `[NDK-R30]` sysroot Linux 6.19.0): AArch64 `SVC #0` calling
  convention (`X8` syscall number, `X0`–`X5` arguments, `X0` return) and generic syscall
  numbers (`openat` 56, `close` 57, `read` 63, `write` 64, `writev` 66, `exit` 93,
  `exit_group` 94, `set_tid_address` 96, `futex` 98, `nanosleep` 101, `clock_gettime` 113,
  `sched_yield` 124, `uname` 160, `getpid` 172, `getppid` 173, `getuid`–`getegid` 174–177,
  `gettid` 178, `brk` 214, `munmap` 215, `mmap` 222, `mprotect` 226, `getrandom` 278)
  (`src/os/android/svc.lisp`, `src/sys/android/arm64/abi.lisp`).
- **[AAELF64]** (above) and **[AAPCS64]** (above): AArch64 ELF64 `ET_EXEC` / `ET_DYN` dynamic
  relocation types (`R_AARCH64_ABS64` 257, `R_AARCH64_GLOB_DAT` 1025, `R_AARCH64_JUMP_SLOT`
  1026, `R_AARCH64_RELATIVE` 1027) and LP64 procedure call standard (`src/os/android/loader.lisp`,
  `src/os/android/svc.lisp`, `src/sys/android/arm64/abi.lisp`).

## The archives of the GUI (tools/dist)

- [SDL3-MAIN] SDL 3.4.22 (`release-3.4.22`, zlib licence), `include/SDL3/SDL_main.h`: on iOS and tvOS
  SDL_MAIN_NEEDED (SDL's own main starts the application delegate and the run loop, then calls the program's);
  on Android SDL_MAIN_NEEDED and SDL_MAIN_EXPORTED (`main` becomes `SDL_main`, which SDLActivity calls from Java).
  `tools/dist/sdlmain.c`.
- [SDL3-ANDROID] SDL 3.4.22, `android-project/`: the Java of `org.libsdl.app` (SDLActivity and its helpers, only
  `android.*` and `java.*` imports), `SDLActivity.getLibraries()` "SDL3" then "main" and `getMainFunction()`
  "SDL_main"; the template's minSdkVersion 21 and its manifest (glEsVersion 0x00020000, the touchscreen not
  required). `tools/dist/dist.sh`, the APK.

## The cross-bar GUI (tools/gui/xmb.c)

- [RETROARCH] RetroArch, https://github.com/libretro/RetroArch, tag `v1.22.2` (commit
  `69a4f0ea1e8aaf442ae4858f2e7f2b31a1776576`), GPL-3.0-or-later (`COPYING`). Ported into `tools/gui/xmb.c`, with
  the copyright lines of the files: from `menu/drivers/xmb.c`, the values of `xmb_layout_ps3` and
  `xmb_layout_psp`, `xmb_item_y`, `xmb_get_scale_factor`, `gradient_electric_blue` (the theme
  `XMB_THEME_ELECTRIC_BLUE`, the default), `XMB_RIBBON_ROWS` and `XMB_RIBBON_COLS` with the strip of
  `xmb_init_ribbon`, `XMB_DELAY` (166.67 ms), `XMB_EASING_XY` (out-quad) and `XMB_EASING_ALPHA`
  (out-circ), the passive zoom 0.5 and alpha 0.75, the dark layer at 0.75 (`xmb_draw_dark_layer`), and the move
  of a list that opens (`xmb_list_open_old` and `_new`: icon_size * 2); from `gfx/gfx_animation.c`,
  `easing_out_quad` and `easing_out_circ`; from `gfx/gfx_display.h` and `gfx/drivers/gl2.c`, the text shadow
  (`GFX_SHADOW_ALPHA` 1, the colour times 0.3), and the order of the quad's corners (`gl2_vertexes`); from
  `gfx/drivers/gl2.c`, `gfx_display_gl2_draw_pipeline`, the blend of the simple ribbon (`GL_DST_COLOR`,
  `GL_ONE`) and its time (0.01 a picture); from `gfx/drivers/gl_shaders/legacy_pipeline_xmb_ribbon_simple.glsl.vert.h`
  and `pipeline_xmb_ribbon_simple.glsl.frag.h`, the height of the strip (`iqhash`, `noise`) and its colour
  0.05. No asset of RetroArch or of libretro/retroarch-assets is used:
  the icons are drawn in code, and the font is the system's.
