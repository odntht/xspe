# src/isa/spu — the SPU and its MFC

| File | Contents |
|---|---|
| `model/` | the SPU's models, one a build (below) |
| `state.lisp` | `spu` struct, its `defregs spu` (GPR, FPSCR, SRR0), `ls-read`/`ls-write`/`slot32`/`pref32`/`lane-mask`, `(defisa spu)`, `defcontrol spu`, `defexceptions spu`, `defspu` (instruction forms); `gpr` is a deprecated alias for code outside an instruction |
| `alu.lisp` | integer, logical, constants, shifts/rotates (lane and quadword), compares, selb/shufb, gather/fsm, insertion controls |
| `float.lisp` | single and double precision, conversions, FPSCR: core's IEEE primitives (docs/float.md) with the SPU's rules |
| `ls.lisp` | lqd/lqx/lqa/lqr, stqd/stqx/stqa/stqr |
| `ctl.lisp` | branches, hints, stop/stopd, halts, nop/lnop/sync/dsync, mfspr/mtspr |
| `mfc.lisp` | MFC command queue, DMA get/put/list, getllar/putllc/putlluc, tag groups |
| `chan.lisp` | rdch/wrch/rchcnt, channel counts and logic, PPU-side mailbox/signal helpers |
| `exec.lisp` | `spu-execute`, `spu-decode`, `spu-step`, `spu-start`, `spu-run` |
| `asm.lisp` | compile-time assembler `spu-assemble`, `spu-load-program` |
| `cost.lisp` | declarative Cell SPE & MFC DMA cost model (`cell-spu`, `*spu-cost*`, `defcostkinds :spu`): 6 cores at 3.2 GHz, even/odd dual-pipe timings, strict 256 KiB Local Store residency & streaming/tiling, 16 KiB MFC DMA chunk/list pricing, `spu-insn-cost`, `spu-dma-time-ns`, `spu-work-cost-ns` (test `spu_cost`) |
| `wait.lisp` | how work reaches an SPU: its commands with what each reads and writes, the event it gives or takes, and what a console took for it (docs/hostisa.md) |

## Coverage

All 199 SPU ISA 1.2 instructions (every opcode the SPU decoder knows) have a
`definsn`, 194 of them under the PS3's model (below). `tests/isa/spu/isa.lisp`
checks that each of the build's decodes to itself.

## Models

`XSPE_SPU_MODELS` (cmake/models.cmake), one model a build: `cbe`
(`model/cbe.lisp`), the Cell Broadband Engine's, the PS3's, by default, SPU
ISA 1.2 without its five optional instructions; `pxc8i` (`model/pxc8i.lisp`)
has them (`:edp`: dfceq, dfcmeq, dfcgt, dfcmgt, dftsv). Under `cbe` each of
those words is no instruction: the SPU halts invalid on it, as a console's does,
and LV2 sends the group's exception event, cause 0x4
(`src/sys/ps3/lv2/sputhr.lisp`). Their tests load `pxc8i` whatever the build's
list (`XSPE_SPU_PXC8I`, tests/CMakeLists.txt): spu_float, spu_model_pxc8i,
lower_spucmp, lower_spuops, rec_spuvecd.

## Conventions

* **Registers** are core's forms inside an instruction (`(reg gpr ra)`,
  `(set-reg gpr rt v)`, `(reg fpscr)`; docs/norm.md, topic 1).
* **Lanes** are big-endian (`src/core/vec.lisp`): word lane 0 is the
  preferred slot; the halfword preferred slot is halfword lane 1 (bytes 2-3).
  Semantics use `vmap`/`vlanes-be`/`lane-be`/`vsplat` and the `bits.lisp` forms.
  Results that go only to the preferred slot are `(pref32 x)` (0 elsewhere).
* **Shifts** are exact integer shifts cut to the lane width
  (`(wrap 32 (ash x n))`, `(ash x (- n))`): counts that reach the width give
  0 (or the sign fill), whatever a host does with oversized shifts.
* **Local store**: every address wraps modulo 256 KiB; quadword accesses mask
  with `0x3FFF0`, branch targets with `0x3FFFC`. Every write into it from
  the SPU's side (the stores' `set-mem`, `spu-ls-store`, which `ls-write`
  is, and the MFC's get, list get and getllar) ends with the space's write
  hook `(spu-mem-wrote cpu addr nbytes)` (`defmem spu`), once per write:
  nothing here, and the recompiler's table of LS code (`src/rec/lcode.lisp`)
  when the build has one (test `spu_lswrite`).
* **Single precision**: exponent 255 is ordinary (no inf/NaN), denormal
  operands are 0, results below 2^-126 are +0, every result is truncated,
  zero results are +0, overflow saturates to `sign|0x7FFFFFFF`.
  fma/fms/fnms round once (fused). Compares use the same extended range.
  Written as a double-precision primitive rounded toward zero, then
  truncated to 24 bits (`spu-wide`, `spu-narrow`).
* **Double precision**: IEEE 754, rounding mode per lane from the FPSCR
  (lane 0 bits 20:21, lane 1 bits 22:23; 0 RN, 1 RZ, 2 RP, 3 RM), denormal
  operands read as signed zero, denormal results are produced, any NaN
  result is the default NaN `0x7FF8000000000000`.
* **FPSCR**: the single-precision OVF UNF DIFF and DBZ, the double-precision
  OVF UNF INX INV NAN DENORM, per slice, sticky until fscrwr. An hle build
  sets none of them, single or double precision (`fpscr-or`): a program that
  reads them with fscrrd sees what fscrwr last wrote there (0 from reset).
* **Execution**: `spu-step` sets `npc = pc + 4` (`step-begin`), runs the
  instruction, then `pc = npc` (`step-end`); a branch is core's `branch-to`
  (`defcontrol spu`: 18-bit, word aligned), relative targets `pc-rel`.
  Status flags: `+spu-running+` 1, `+spu-stopped+` 2, `+spu-halted+` 4,
  `+spu-waiting+` 8, `+spu-invalid+` 0x40; an invalid instruction is
  `(raise :illegal)`, which `defexceptions spu` makes halted and invalid.
  `stop`/`stopd` clear running, set stopped and store the 14-bit code in
  `stop-code` (stopd: 0x3FFF); `npc` points after the stop.
* **Channels**: a read from (write to) a channel whose count is 0 stalls:
  status `+spu-waiting+`, `wait-ch` = channel, `npc = pc`. `spu-run`
  resumes it when the channel's count is nonzero, and the rdch/wrch runs
  again. The PPU side uses `spu-write-in-mbox`, `spu-read-out-mbox`,
  `spu-write-signal`.
* **Interrupts**: `ie` is the enable. A taken indirect branch (bi, bisl,
  bisled, biz, binz, bihz, bihnz) and iret set it from their E bit
  (instruction bit 13) and clear it from their D bit (12); with both, D
  wins (undefined in the ISA). Between two instructions, with `ie` 1 and
  an event pending that the mask lets through (`spu-events`), the SPU
  saves the next instruction's address in SRR0, clears `ie` and goes on
  at LS 0 (`spu-take-interrupt`, in `spu-run`; the recompiler takes it
  between two blocks). An SPU blocked on a channel takes it too
  (`spu-resume`): SRR0 is the blocked instruction. SPU_RdMachStat reads
  `ie` in bit 0.
* **Decrementer**: SPU_RdDec reads the value written less the ticks of
  `spu-timebase` since. Alone, that time base is the SPU's count of
  instructions run; a system defines it again from its clock. When the
  count passes 0, and every 2^32 ticks after, SPU_EVENT_TM (0x20) becomes
  pending; it is looked for when the events are read with TM in the mask,
  when the decrementer is written and when TM is acknowledged.
  Acknowledging TM with TM out of the mask stops the count until it is
  written again. A new SPU's count is 0 at tick 0, so its first underflow
  is one tick later.
* **MFC**: writing MFC_Cmd enqueues and drains at once (synchronous DMA, in
  order). Main memory only through `mem-read`/`mem-write`, EA = EAL.
  A bad size/alignment sets `mfc-error` (0x100 | cmd) and halts the SPU.
  A list stops after an element with the stall-and-notify flag that is not
  its last: its tag group's bit is set in MFC_RdListStallStat, SPU_EVENT_SN
  becomes pending, and the rest stays queued, the group busy, until
  MFC_WrListStallAck names the group. Behind it wait the later commands of
  its group, and an MFC barrier command with all that follows it.
* **Assembler**: `(spu-assemble '(lbl (il 3 10) (brnz 3 lbl) (stop 0)))`.
  Operand order is each definsn's `:asm`; `lqd rt off ra` takes a byte
  offset, `cflts rt ra scale` the scale, branch operands labels.

## TODO

* frest/frsqest/fi: the hardware's table estimates (now the exact result,
  with fi passing it through).
* fi's own flags (it passes its operand through).
* MFC: asynchronous completion and real queue occupancy, sndsig to other SPUs,
  the PPU proxy command queue, barrier/fence ordering once asynchronous,
  lock-line reservation loss events from other writers.
