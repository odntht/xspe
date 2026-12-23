# Guest to host translation

## Index

* [How the match works (plan)](#how-the-match-works-plan)
* [Prior work](#prior-work)
* [Status](#status)
  * [PowerPC → x86-64 (`ppcx86.lisp`)](#powerpc--x86-64-ppcx86lisp)
  * [Choosing a recompiler plan](#choosing-a-recompiler-plan)
  * [The search cache](#the-search-cache)
  * [Plan sets](#plan-sets)
  * [The generic front (`front.lisp`)](#the-generic-front-frontlisp)
  * [Lane maps on x86-64 (`x86vec.lisp`)](#lane-maps-on-x86-64-x86veclisp)
  * [MIPS → MIPS (`mips.lisp`, `pair.lisp`)](#mips--mips-mipslisp-pairlisp)

The kit's emulators are AOT. Guest code is translated once into host code
and cached. Nobody writes the translation rules by hand. Both sides are
described in the same Lisp vocabulary, and ctil derives the selection.
Guest and host are roles a build gives an ISA (docs/design.md): any ISA of
`src/isa` can play either, and a pair the translators cover has its own
front-end, named `<guest><host>`. The pairs (the PS3's, and RV64's identity pair):

| Guest | Host | Host description | Front-ends |
|---|---|---|---|
| PowerPC (`src/isa/ppc`, the PPU) | x86-64 | `src/isa/x86`, scraped from the Intel SDM, Vol. 2 | zero-file `XSPE_AUTO_PAIR_ppcx86` (`cmake/pairplans.cmake`), `src/isel/guest-ppc.lisp`, `src/rec/ppc.lisp` |
| SPU (`src/isa/spu`) | SPIR-V (compute) | `src/isa/spirv`, from the SPIR-V grammar plus semantics | `src/isel/spugrv.lisp` -> `grv` -> `grvspv.lisp` |
| RSX (`src/isa/rsx`: methods as effects on the same state) | Vulkan | `src/isa/vk`: commands are instructions, their arguments the operands; semantics are effects on the abstract graphics state (`src/core/gfx/gfx.lisp`) | (planned) |
| AArch32: A32, T32, T16 (`src/isa/arm/a32`, the PS Vita's Cortex-A9) | x86-64 | as for the PowerPC | zero-file `XSPE_AUTO_PAIR_a32x86` (`cmake/pairplans.cmake`), `src/isel/guest-a32.lisp`, `src/rec/a32.lisp` ([rec.md](rec.md), "AArch32") |
| RV64 (`src/isa/rv64`) | RV64 | the same description: the identity pair, showing one ISA in both roles ([isa.md](isa.md)) | `src/isel/rv64.lisp` (the host layer), `src/isel/pair.lisp` (generic solver) |
| MIPS: the R5900 (`src/isa/mips`, the PS2's EE) and the R3000A (the PS1's CPU) | the R5900 | the same description, another model: R5900 -> R5900 (identity) and R3000A -> R5900 (the PS1's code on the PS2's EE) | `src/isel/mips.lisp` (the host layer, any model), `src/isel/pair.lisp` (generic solver) |
| RSX vertex and fragment programs (`src/isa/rsx/vp.lisp`, `fp.lisp`) | SPIR-V (graphics) | `src/isa/spirv`, `src/isel/grvspv.lisp` | `src/isel/rsxgrv.lisp` -> `grv` -> `grvspv.lisp` ([shade.md](shade.md)) |
| `grv` graphs, so any of these programs | the RSX's vertex program | `src/isa/rsx/vp.lisp`: both slots' operations, one component a word yet | `src/isel/rsxfp.lisp` (the tiles) -> `src/isel/grvrsx.lisp` |
| PS Vita USSE programs (`src/isa/usse`) | SPIR-V (graphics) | `src/isa/spirv`, `src/isel/grvspv.lisp` | `src/isel/ussegrv.lisp` -> `grv` -> `grvspv.lisp` ([shade.md](shade.md), "The PS Vita's programs") |
| SM53 shaders (`src/isa/nvsass`, the Switch's Maxwell) | RDNA through ROCm (compute) | `src/isa/rdna`: the opcode tables from AMD's RDNA 2 guide, the ALU semantics read from its chapter 12 (checked on the device, `rdna_sem_gpu`), the encoder (checked against llvm-mc, `rdna_encode_llvm`) | no pair code: `src/isel/grvxl.lisp` (`define-grv-translator` / `define-rdna-translator`: host-neutral `gpuxl` -> `core:grv` front end) lowered by `src/isel/grvrdna.lisp` (`isel_sm53rdna`, `isel_sm53rx_exec`, `lower_sm53rdna`, `isel_sm53rdna_gpu`) |

The two CPU pairs are symmetrical. In both, the host ISA is modelled in full:
every host instruction has its encoding and its semantics as a `definsn` body
in the core vocabulary (`docs/lisp.md`). Neither host ISA is ever emulated.
Its description is helper code, there so that ctil can find, for each guest
operation, the cheapest sequence of host operations with the same meaning.

## How the match works (plan)

1. ctil macroexpands each guest instruction's semantics into a canonical
   expression tree over the core forms (`wrap`, `sext`, `ldb`, `vmap`, ...).
2. It does the same for each host instruction, with its operands as
   variables.
3. At build time it tiles the guest trees with host trees (tree pattern
   matching with costs), with algebraic rewrites as needed. The result is an
   emitter per guest instruction: C code that, at run time, writes the host
   instructions for one decoded guest instruction into the code cache.
   Each host form's price comes from the build's cost model
   ([cost.md](cost.md)): `x86-form-cost`, `spv-op-cost`, summed as
   `cost-units`.
4. A guest operation that no tiling covers falls back to a call to its
   lowered semantics function. That is always correct, only slower.

The cover tries at each node the tiles of its result kind and of its shape
(`tile-buckets`, an index made once for each tile set and unify hook) and every
rewrite of its head and length (`rewrites-of`, likewise indexed). Of each, a
pattern's shape (`unify-shape`, match.lisp) holds what any subject it unifies
with must have: the atoms and the form lengths that no view can read through.
UNIFY's own readings of a constant and the pair's unify hook can read through
some forms; each hook names them (`define-unify-hook-opens`: x86-64's and
A64's), and a hook that names none may read through every form, so its
patterns keep no shape. A candidate whose shape does not fit the node fails
UNIFY, so the cover leaves it out, and the plans are the same.

The matches of a node are one batch (`tile-matches`): each candidate's
match reads the node, the tile and the pair's hooks alone, never a cover or
what another candidate's match left, so its items can run in any order, on
any thread. The cover then covers each match's operands in the order of the
candidates, and a later one replaces the best only where it is better
(`cover-better-p`): of two equal covers the first in that order wins.

The batch runs on the engine `matchcore` (`src/core/matchcore.lisp`,
`batch-match` in tile.lisp), one kernel item per candidate
(`mtck-item`, an independent loop): the patterns are flat arrays in its pool,
each loaded once (a tile that many sets hold, once for all of them), and the
node's parts are put once for each batch. An item answers MATCH with its bindings, FAIL, or ASK where the
pattern has a form that UNIFY or the hook may read through; UNIFY decides an
ASK in Lisp. Each answer is UNIFY's by construction, and `isel_matchnative`
checks it against UNIFY, as C and as Lisp. A batch may hold several nodes,
each item naming its node, so that one dispatch can carry many. Where the
engine cannot hold the batch, the candidates whose shape fits are asked.
Which path a batch takes is the build CPU model's choice (`match-batch-p`,
prices measured as `src/core/cost/pool.lisp`'s, `*match-costs*`): the
dispatch waits for its items, and with one node a batch the Lisp path costs
less, so the cover takes it; a model with no prices takes it too.

For the match to work, guest and host must spell one meaning the same way.
That is why `src/core` is small and why its forms are canonical.

## Prior work

The method combines known techniques ([refs.md](refs.md)):

* Deriving instruction selectors from declarative descriptions of both
  machines is the approach of Dias and Ramsey [DR10]; encoders and decoders
  from declarative encodings go back to SLED [SLED97].
* Covering an expression tree with costed host tiles is bottom-up rewrite
  tiling [BURS88], solved by dynamic programming [AGT89] as in
  code-generator generators such as iburg [IBURG92] (`cover`, tile.lisp).
* `symexec` is symbolic execution [KING76] of the semantics bodies.
* `defrewrite` identities play the role of Denali's equality axioms
  [DENALI02]; checking each covering against the guest on random inputs
  (`verify-spu`, `verify-ppu`) is the test step of superoptimizers [MASS87]
  [BA06].

## Status

`src/isel` (package `ISEL`) is a generic matcher that names no ISA, and
one front-end per pair:

* `match.lisp`: canonical forms (`canon`, `simp`), immediates lifted out
  of lane maps, unification;
* `tile.lisp`: `cover`, the cheapest covering of an expression by tiles
  (memoised), with rewrites. A cover that met an expression whose own
  cover was under way (a cycle) left out the ways through it, so the memo
  table does not keep it: it is kept only until the cover from the top
  of its memo table ends (`*cover-scratch*`; a cover with another memo
  table, as a lane's body has, is a cover from the top of its own). An
  instruction's plan is then the same whatever
  the search did before it, which the search in workers needs (below). The
  tile set, the costs, what counts as a
  leaf come from the host's table (`define-isel-host`, bound by
  `with-isel-host`: tiles, search tiles, leaf kinds, cost, leaf cost, unify
  hook, bind target, operand view, memory map, write kind, emitter;
  `:x86` in x86.lisp, `insn-host` for a DEFINSN host, `:spv-int`,
  `spv-float-host` and `:spv-scalar` in spv.lisp), and a guest's accesses to memory are the
  host's by its map (`host-memory-model`);
* `symexec.lisp`: what an instruction writes, by symbolic execution;
* `guest.lisp`: the guest side every pair shares, from the instruction and
  its ISA's declarations: the register and flag fields, the assumed field
  values (and the variants), the writes under them, the guards; and for a
  vector instruction its one write of a map of lanes (`lane-write`,
  `lane-map`: the lane body, its variables, the operands they stand for);
* `host.lisp`: a host written with DEFINSN (MIPS, RV64): its instructions
  that write one register, or memory, as tiles (`insn-tiles`), the operand
  kinds and how a tile sees them (`insn-operand-value`), the cost while it
  has no cost model, one normal form by register width (`width-normal`),
  and word-addressed host memory (`word-mem`, `word-store`,
  `word-memory-tiles`, `word-host-alternatives`): when a host table's
  `:memory` declares `:word-bits` (and optional `:word-bytes` and `:order`,
  as `c60.lisp` does for the CDC 6600's 60-bit words), `host-memory-model`
  lowers guest byte, halfword and word accesses to word loads with shift
  and mask and read-modify-write word stores, proved against flat byte
  memory in `prove.lisp` (`isel_r3kc60`);
* `adreno.lisp`: the a6xx host layer (src/isa/adreno): a state group's
  registers solved together by SAT (`a6xx-solve-group`): each wanted place
  of the abstract graphics state a constraint over the registers' fields
  (`defa6xx`'s clauses, a place another register writes replaced by its
  expression), a satisfying assignment read from `prove-same`'s
  counterexample, the answer run back through the registers' semantics;
* `spv.lisp`: the SPIR-V host layer: a tile is one SPIR-V operation
  instance on a four-lane vector (uvec4, vec4, bvec4), its lane body from
  the operation's semantics (`spv-tile`); the integer set
  (`spv-int-tiles`) and the float set under a module's float environment
  (`spv-float-tiles`), the GPU cost model's price (`spv-tile-cost`) and
  how a tile sees an operand (`gpu-operand-value`, host-gpu.lisp), for every guest; the
  same operations on one lane (`spv-scalar-int-tiles`,
  `spv-scalar-float-tiles`), the storage-buffer window's word load and
  store from the memory semantics (`spv-window-tiles`, the guest's flat
  memory as one uint run-time array), and the SPIR-V view of a DEFINSN
  guest for the generic front (`:spv-scalar`: a register or a state slot
  a uint, a store an effect; SM53 is its first guest, test
  `isel_sm53spv`). Its float hosts (step 9e) add the float tiles on one
  lane, a float leaf (a register read as a float) and a float
  environment and policy: `:spv-float` (denormals preserved) and
  `:spv-float-flush` (flushed) under mle's policy (`:exact`: the
  guest's bits, its canonical NaN), `:spv-float-any` and
  `:spv-float-flush-any` under hle's (`:any-nan`: a NaN of any payload,
  core's `fapprox` as its value; step 9's Q4). A sum of singles in a
  directed rounding is Fast2Sum's step from the nearest-even sum
  (`fdir-sum32`, docs/float.md); FFMA in a directed rounding and MUFU
  under `:exact` have no plan;
* `gpuxl.lisp`: what the GPU hosts' generated translators share, once: a
  variant's plans as one graph of steps and the rows of a step table, the
  static tests and the values the fields decide, the guard's plan and its
  two functions, each instruction's emitter (the first variant whose field
  tests hold; every write's value before any is stored), the functions
  that walk a block's rows (liveness from the roots, then the live
  operations), and the reasons a translation is refused
  (`+gpuxl-why-...+`). A host's macro gives it a leaf's form, what each
  emitter binds, and the functions that store a write and write an
  operation (`*gpuxl-emitter*`; the header). SPIR-V's and RDNA's
  translators are made on it;
* `grvxl.lisp`: `define-grv-translator` (and backward-compatible
  `define-rdna-translator`), the unified host-neutral run-time translator
  front end from a guest ISA's description and `:grv-gpu-int` (over
  `core:grv`'s own node kinds in `grvop.lisp`) into a pure SSA `core:grv`
  RVSDG graph, lowered by any `grv` back end (`grvrdna.lisp` for RDNA 2,
  and next `grvdxil.lisp` / `grvspv.lisp`). Straight-line programs emit
  direct SSA in region 0; arbitrary multi-block CFGs, loops, conditional
  exits, and BRX switches (from `gpuxlf.lisp`) emit a single `theta` loop
  with a balanced binary `gamma` block dispatcher carrying only the
  written guest state, and routes `:rdna` (`define-rdna-translator` ->
  `grvrdna-compile`), `:dxil` (`define-dxil-translator` ->
  `grvdxil-compile-iface`), and `:spv` (`define-spv-translator` ->
  `grvspv-compile-spvxl`, including `:device-modes` filtering, software
  subnormal flush, binary64 ops, texture sampling/fetch/gather/query/grad/lod,
  storage-table constant banks, and `SPV_KHR_maximal_reconvergence`) through
  one shared front end. SM53's in the tests (`tests/isel/sm53rx.lisp`:
  `isel_sm53rx_exec`, `lower_sm53rdna`, `isel_sm53rdna_gpu`, `rdna_kit_gpu`;
  `tests/isel/sm53xl.lisp`: `lower_sm53spv`, `isel_sm53spv_val`,
  `isel_sm53spv_gpu`);
* `gpuxlf.lisp`: the control flow's walk, which every GPU host's
  translator shares (step 9's G5 and G6). Each instruction's control
  summary (`guest-flow` in `front.lisp`: its branch, its push and pop of
  the control stack that `defstack` declares, its end, each under a
  condition) becomes generated functions; at translation the walk follows
  them with the stack as a value, so that a pop is a plain edge; a BRX's
  register is followed back to the values that the fields write; the
  blocks are numbered, each with how it ends;
* `struct.lisp`: a control flow graph's structured form, for any guest and
  host: Ramsey's placement [RAMSEY22] of block and loop scopes on the
  dominator tree, with ScarletNX's change for the code that leaves a loop,
  as tokens that an emitter writes in order (`isel_struct`: named graphs,
  and random graphs walked through the graph and through the tokens;
  `lower_struct`);
* `spugrv.lisp` (SPU -> `grv` -> SPIR-V): `spu-grv-tilings` covers an
  SPU 32-bit lane map onto `grv` kinds (priced via `grvspv.lisp` when
  loaded), `spu-grv-emit-plan` lowers it to `grv` RVSDG nodes for
  `grvspv-compile`, and `prove-spu-grv` SAT-proves every covering;
  first. A pattern variable binds any subtree, which is covered in turn,
  and the memoised cover with the lowest cost wins; `rsxgrv.lisp` covers
  the RSX programs' lane maps into `grv`, `ussegrv.lisp` the PS Vita's
  USSE programs' with the float and integer `grv` tiles;
* `src/core/bodysteps.lisp` gives a pixel rule's body, written in whole numbers, as
  steps on 32 bits, before `grvop.lisp` covers it with `grv` kinds (`src/core/bodyplan.lisp`): where a
  sum is cut, which shift keeps a sign, which comparison is signed. Each
  step is a row of a table with the range its operands need, taken from
  `const-range`; every row is proved by SAT (`isel_grvbody`);
* `src/core/grvpixel.lisp` makes the graph of a pixel from the instructions that a machine's pixel is
  written in, the bodies that its executor runs (`define-pixel-nodes`): `src/core/bodycut.lisp` cuts each
  body at its memory reads, a value between two reads is a plan of the pass above, and a read is the
  host's, by the memory's name. A body that a graph could get wrong stops the build with its reason
  (`isel_grvpixel`). Where an instruction can read is declared as a rectangle (`src/core/pixelreach.lisp`) and
  proved on its body there, so that a host can ask whether a primitive could read what it draws;
* `src/core/pixelloops.lisp` makes the processor's code from the same bodies (`define-pixel-loops`): each instruction is
  a loop over a line of up to 64 pixels, written as steps on 32 bits, or on 16 where its values fit, that every C
  compiler makes vectors of. A program is
  loaded once, which works out all that is the same for its pixels, and then run line by line; one that a line would get
  wrong is refused when it is loaded (`isel_pixelloops`, `lower_isel_pixelloops`; rules drawn from the grammar:
  `isel_looprules`, `lower_isel_looprules`). A machine names its loops in `XSPE_MACHINE_LOOPS`, and the kit's build
  writes their code once, as a kit has no search in it;
* `src/core/grvwhole.lisp` gives a host without integers such a graph: each whole number held in a float
  that is it exactly, as long as `grv-p-bounds` shows that it stays within the limit (2^24 for a float of
  32 bits); what can lie past it is refused by name, never rounded (`isel_grvwhole`);
* a host operation undefined for some operands, a tile body
  `(if GUARD (undefined w) DEFINED)` (the SPIR-V shifts at a shift of the
  width or more), covers a guest form that DEFINED matches when GUARD under
  the binding is false for every value (`tile-defined-body`,
  `guard-false-p` in `tile.lisp`: `(>= x n)` with x provably below n, as
  `(logand b 31)` is below 32); otherwise it never matches;
* `ppcx86.lisp` (PowerPC -> x86-64): below;
* `x86vec.lisp` (the x86 host layer's lanes: a lane map covered lane by lane): below;
* `prove.lisp`: every covering proved by SAT (below);
* `region.lisp`: the questions a load and store fusion asks of two
  accesses (#329): disjoint, overlapping for every input, or unknown
  (`region-alias`, `region-disjoint-p`); the constant distance between two
  starts (`region-delta`, `region-adjacent-p`); one access inside another
  (`region-contains-p`); and "disjoint" as a test for the `:assume` of
  `prove-store-same` (`region-disjoint-test`, `region-given-test`). The
  light tests are the engine `regcore.lisp` ([ctil.md](ctil.md#engines)): the
  same affine base (the offsets decide, also when `poly.lisp` shows that
  two bases differ by a constant), two constant starts, the arcs of the
  starts from their ranges and known bits (`fuse-block-contracts`), and
  the known low bits of both starts. SAT gets only what they leave, and
  only when the caller asks (`:prove t`). `isel_region` checks each light
  answer by SAT, and `isel_regnative` checks each answer against every
  input that the facts allow, in spaces of 2^3 to 2^6 bytes, and the
  engine's C against its Lisp;
* `verify.lisp`: what every pair checks its plans with: `prove-writes`,
  each write of a plan proved against the guest's at the width its place
  declares (DEFREGS, DEFCONTROL), the plan seen through its host's operand
  view (`x86-operand-value`, `insn-operand-value`); and `verify-plans`, the
  guest instruction and the plans run on random state set through the
  declarations, the whole sampled state compared (`verify-ppu`,
  `verify-mips` and `verify-rv64` call it with what their pair holds);
* `egraph.lisp`: equality saturation over the core primitives and tiling
  over its classes; `ppcx86e.lisp` searches the PPU plans that way and
  compares them with the tree cover's (`isel_egraph`). Its classes, nodes,
  congruence and matching are `egcore.lisp`, a store in the static subset
  that ctil lowers into itself and runs as C ([ctil.md](ctil.md#engines);
  `isel_egnative` compares that C with the store's Lisp);
* `synth.lisp`: CEGIS over a pair's tiles, for what the covers leave to
  the interpreter; `ppcx86s.lisp` is the PPU's (`isel_synth`). Both are
  the meta work's search ([meta.md](meta.md), "The search"). The x86 layer
  gives the search tiles the recompiler cannot emit yet
  (`x86-search-tiles`: a form reading CF after a flags producer, its carry
  or overflow, a result in an implicit register); the plans the recompiler
  emits (`ppu-x86-search`'s tree cover) never use them;
* `mca.lisp` and `fuse.lisp`: a block's price as a DAG (`mca-dag-cost`:
  the ports, the front end and the latency) and the fusion cover
  (`fuse-cover`). Both can also price register pressure: given
  `(spill n1 n2 ...)`, the registers of each class that the block needs at
  once (a Sethi-Ullman count over the DAG, a lower bound for every order of
  the block: `mca-live`, and the cover's own count), and for
  each value past N registers a spill: two more uops and SPILL cycles. The
  price is never below the price with no registers, and one more register
  never makes it higher. The simulator is Common Lisp only; the cover is
  the engine `fusecore.lisp` ([ctil.md](ctil.md#engines); `isel_fusenative`
  compares its C with its Lisp, and checks what it must answer).
  `isel_mcaregs` checks that a block with spills costs more, and the
  cover's live count against a Common Lisp reference. An x86 form's class is
  what its first written operand is (`x86-mca-result-class`: a general,
  an XMM or an opmask register); the x86-64 plans are priced with
  `*x86-plan-registers*`, the rec's scratch registers (8 general, 16 XMM,
  7 opmask). A destructive vector form, which writes over a register it
  reads (PXOR, VPTERNLOGD), is priced with a MOVDQA of that register
  before it only where the plan reads the register again
  (`x86-vec-copy-p`), as the emitter copies an input it holds for a later
  reader (`rec-vdest`). Read once, the register is the form's destination
  already: a form's result, a guest register read into a temporary, a
  constant loaded for it. The price cannot see the block's vector aliases
  (a guest register the block names twice or more may be held in an XMM
  register, vec.lisp, and a form writing over it copies it first), two
  fields that name one register, or which reader of a held value comes
  last (that one takes its register with no copy);
* `search.lisp`: one search driver for every pair (`search-variants`): a
  pair's front gives an instruction's cases (the field values, the writes
  in the host's terms, the guards), and a strategy plans each write: the
  tree cover (`cover-strategy`, `normal-cover-strategy` for a front already
  in normal form), the e-graph (`egraph-strategy`) or CEGIS
  (`synth-strategy`). The PPU and SPU searches for x86-64 use `:best`
  (below). Their single strategies remain available for comparisons.
  The MIPS and RV64 pairs use the search driver too. A block's liveness is one of the
  search's inputs (xspe#329): a pair names the writes a block may find dead
  and the contract under which each is (`*write-contract*`: AArch32's
  flags, `a32-write-contract`). A case with such writes is first a variant
  without any of them, their contracts `(dead-fields SLOT MASK)` among its
  guards (`case-variants`), and a case one of whose such writes has no plan
  is a variant without that one, under its contract. The recompiler tests
  those guards when it translates
  (the flags a later instruction of the block writes before anything reads
  them, [rec.md](rec.md), "AArch32"); every write the variant keeps is
  checked and proved as any other, and the proofs leave the dropped one
  out (`contract-dropped-p`);
* `front.lisp`: the generic front of a DEFINSN guest on a host table, from
  its declarations alone ("The generic front", below); the PowerPC, the SPU,
  AArch32, the PS2 vector units and A64 on x86-64 are its zero-file auto-pair clients (`cmake/pairplans.cmake`);
* `pair.lisp`: what a pair is when it declares nothing: a DEFINSN guest on
  a host table (`insn-pair-tilings`, `verify-insn-pair`,
  `prove-insn-pair`: each instruction with one result covered with the
  host's tiles, only those that cannot trap for one that cannot, checked
  and proved), and a lane guest on a SPIR-V table (`lane-tilings`). RV64's
  pair is that plus its report; MIPS's adds its front (a 32-bit guest's
  registers as images, the load in flight); the SPU's and the RSX's give
  their lane maps;
* `split.lisp`: host-neutral split of a guest value wider than a host
  register into N host-width limbs (`wide-limb-spec`, `wide-split`,
  `wide-normal`, `wide-sext-p`, `wide-reassemble`, `wide-reg-view`,
  `wide-gpr-writes`, `wide-pair-tilings`,
  `prove-wide-pair`): derives carries, borrows, shifts across limb
  boundaries, comparisons, narrow products, bit fields, byte swaps and
  multi-limb loads from the core-vocabulary semantics, and proves each
  split by SAT (`isel_split`). `frontwide.lisp` and `guest-mips.lisp` use it
  for their 64-bit registers on 32-bit IA-32;
* `frontwide.lisp`: the same split in the generic front, for every guest
  whose general registers are wider than the host table's `:gpr-width`
  (`guest-wide-spec`): `guest-search` covers each limb of a register or a
  wide slot as a write of its own, the upper limbs a `(:gpr-then ...)`
  where they are the sign of limb 0, and `prove-guest-variant` and
  `verify-guest-variant` hold each limb to the guest's value. An auto pair
  (`autopair.lisp`) of a 64-bit guest on IA-32 needs no pair file for it
  (`isel_vr4300i486auto`, `isel_rv64i486auto`). An auto pair plans its
  guest's traps on what an instruction reads (`*trap-guests*`): an
  overflow or a trap instruction writes `(:trap)`, its conditions, and
  the recompiler leaves it to the interpreter where they hold; a test of
  the fields or the instruction's word alone stays a static guard;
* `frontflow.lisp`: a branch of a guest with a delay slot (DEFCONTROL
  `:delay 1`) as one goal of the generic front, `((:branch T 1 likely) .
  (b2i C))`: nnpc's `(if C T nnpc)`, the taken flag's `(if C 1 taken)`
  and a branch-likely's NULLIFY folded exactly (`guest-branch-fold`), T a
  static target the translator computes, C the condition a plan covers and
  SAT proves; an unconditional jump to a register's value (jr, jalr) is
  `((:jump-reg 1) . target)`, the target the plan's value. A guest without
  a delay slot keeps its next pc as a slot
  write, and on a split guest (`frontwide.lisp`) each limb of it is
  covered as a flag and a mask (`branchsel.lisp`);
* `frontmem.lisp`: a guest's address translation in the generic front. A
  build declares a function's ranges (`define-guest-address-map`: in
  `[low, high]` the call is an expression of the address, an aligned access
  with no effect: the VR4300's KSEG0 and KSEG1), and the front reads each
  call as that expression under a guard, a trap condition where the address
  is outside or unaligned: the recompiler leaves those to the interpreter.
  The declaration is the build's axiom; the plans are proved under it. A
  store of the guest's width on a narrower host is a store of each host
  word (`frontwide.lisp`), the words proved together against the guest's;
* `recplans.lisp`: the plans the recompiler takes, got right after the
  pairs and before the machine's own areas ("The search cache", below).

`src/isel/files.cmake` loads the front-ends of the build's pairs, then
`recplans.lisp` in a build with pairs onto the CPU host.

Neither contains hand-written translations. Immediates become splatted
constant operands, but only where a lane value modulo 2^32 is exact (a
modular context, an unsigned field, or `(sext 32 (wrap 32 imm))`). Operand
order and signedness come out of the unification. A test is read as an
explicit boolean lane for `OpSelect`. Vocabulary identities that change a
form's shape are `defrewrite` rules, such as `carry-out` as a wrapped sum
compared with an operand. A rule that holds only for operands of some
widths says so (`:widths`), and is applied only where they are known.

A covering is **proved** by SAT (`src/isel/prove.lisp`, the pair files
`*p.lisp`; [meta.md](meta.md), "Proofs"), and the tests print each pair's
count (`isel_prove`, `isel_prove_a32`, `isel_prove_rv64`): 29 of 29 SPU
coverings onto SPIR-V, 303 of the 304 PPU coverings onto x86-64, 101
of 101 AArch32 ones and their 14 conditions, 9 of 9 RV64 ones. A plan runs
natively when its proof succeeds, or when the proof ends unknown (the
solver's budget ran out) and every sample passes: unknown is not
refuted. vmsummbm is the one such plan of the PPU:
its proof is unknown and its samples pass 8 of 8 (`isel_ppu`). The sampling
below is the check of those plans, and a secondary check of the proved ones.
Every covering is also **verified** on samples. `tests/isel/tile.lisp` runs the SPU
instruction and the SPIR-V plan (through the SPIR-V semantics) on
pseudo-random registers and immediates, half of them with equal operands,
in ctil (golden output; ECL under `XSPE_ECL_ORACLE`). Today 24 of the 62 32-bit SPU lane maps are covered and
verified:

| SPU | SPIR-V |
|---|---|
| a, ai, sf, sfi | OpIAdd, OpISub (immediate splatted, operands swapped for sf) |
| and, or, xor, andi, ori, xori, iohl | OpBitwise* |
| andc, orc, nand, nor, eqv | OpNot + OpBitwise* |
| ceq, ceqi, cgt, cgti, clgt, clgti | OpIEqual / OpSGreaterThan / OpUGreaterThan + OpSelect |
| bg | OpUGreaterThanEqual + OpSelect |
| cg | OpIAdd + OpULessThan + OpSelect (carry-out rewrite) |

### PowerPC → x86-64 (`ppcx86.lisp`)

`symexec.lisp` runs a semantics body symbolically to find what an instruction
writes, as expressions over what it reads. Variables hold expressions,
`let`/`setq`/`psetq` update them, and register writes and other places are
recorded. A call that may have an effect (a host function such as a guest
memory write) counts as a write, so it is never dropped. A test is folded
when it is constant under the ISA's field assumptions (PPU: `rc` = `oe` = 0,
register fields nonzero and distinct). Otherwise both branches run, and
whatever they leave different becomes unknown, which is harmless for flags
the guest never reads.

A test on the fields alone is decided when the instruction is translated: a
branch with an effect that the other branch does not have is left out, and
the test becomes a static guard of the plan. Where both branches have an
effect of their own (a store beside a raise: A64's STR (SIMD&FP) by its
size), the branch whose own effects only raise is the one left out. A body
that reads the instruction word itself (A64's AdvSIMDExpandImm reads op,
cmode and abc:defgh by their places in the word) reads, in `insn-canon`,
each bit that the encoding names as its constant or as the bit of its field
(`canon-insn-word`, match.lisp): the decoder took the word only where its
fixed bits match, and it binds each field to its bits. A test on those bits
is then a test on the fields. A bit that the encoding does not decode (`.`)
stays a read of `insn`, which is known when the word is translated as the
fields are: where the body reads it, `guest-field-widths` names the word
(`insn`, the ISA's width), so a test on such a bit is a static choice and a
raise on it a static guard (A64's REV (32-bit) with bit 10 set; ORR and BIC
(vector, immediate) by cmode's free bits). The recompiler's emitters bind
`insn` to the word (gen.lisp), the samples draw its free bits
(`verify-plans`), and the prover reads it as one more field. A body
variable named as a field (A64's lane variable `e` beside MOVI's field
`e`) is named again where it is bound, so that a field
put in its scope stays the field. The binding list of core's lane maps,
`(vlanes w (i) expr)` and `(vlanes-le w n (i) expr)`, names the lane
variable, and symexec does not read it as a call (`isel_insnword`).

`ppcx86.lisp` uses that on both sides. A PPU instruction that writes exactly
one GPR, or guest memory and nothing else, gives the expression to cover. An
x86-64 form with one 64- or 32-bit GPR result (or a memory destination) and
GPR or immediate inputs, run on the selected CPU model and priced by it,
gives a tile. Every value is a register value, so results are `(wrap 64 ...)`
and narrower operands are `(wrap w v)`. A register input binds a subtree only
when that subtree is a 64-bit value, or when the tile uses the input only
modulo 2^64. An immediate binds a constant whose range provably fits it, or
any value when the tile uses it only modulo 2^w (its low w bits). A constant
in a register costs its `MOV r64, imm64`. A normalising simplifier (`simp`:
modular wraps, bit permutations read as the operand or its `bswap`, a byte
swap undone) and a few `defrewrite` identities (`~a + b + 1 = b - a`,
`~a + 1 = -a`) make equal values look equal. Weakly ordered stores (MOVNTI,
MOVDIRI) are never selected: the semantics do not model ordering.

**Memory.** The unix resolute maps guest memory flat at a base (`r9` in
recompiled code, [rec.md](rec.md)), and the host is little-endian, so a guest
access of n bits at `a` is the host's at `[base + (wrap 32 a)]`, byte-swapped:
`guest-memory-model` writes `(mem-read 32 a)` as `(bswap 32 (le-mem 32 (wrap
32 a)))` and `(mem-write ...)` as `(le-store ...)`. Each form whose r/m may be
memory also gives a memory tile: a load (the operand's value is `(le-mem w
addr)`) or a store (the tile's result is the effect `(le-store w addr v)`),
the address a register operand holding a 32-bit value. The SDM's MOVBE reads
as `(bswap 32 (le-mem 32 addr))`, so lwz is ADD r32 (the address) and MOVBE.

**Variants and writes.** An instruction is covered under its base assumptions
(`rc = oe = 0`, register fields nonzero and distinct) and under each with one
field changed (a flag set: `add.`, `bl`; a register field 0: `li`, loads with
`(RA|0) = 0`). Each is a *variant* `(cost guards writes assume)`, and the
first whose guards hold is used. `ppu-effects` gives everything a variant
writes, in program order: GPRs `(:gpr f)`, state slots `(:slot s width)`
(`cr xer lr ctr npc vrsave`, read as `(:slot s)` leaves), guest memory
`(:store)`; each is covered on its own. `guest-guards` (`guest.lisp`, every
pair's) changes each assumption in turn and keeps the field tests that change
the writes.

**The normalized places.** The PowerPC declares its registers
(`defregs ppu`, [norm.md](norm.md)), so CANON reads an FPR as `(:rf fpr
n)`, a register as `(:rf cr)` and a field as `(:flag xer ca)`. The pair
names them as before: `(:fpr n)`, `(:slot cr)`, the field's bits of its
slot; the writes of one register's fields are one write of it. A field
read after another field's write sees the register as it was, so CR0's SO
after a CA write is a bit test of XER (per-field liveness).

**Symbolic execution** merges the branches of an undecided test into `(if
test a b)` (a place one branch leaves keeps its old value), treats the
state struct's readers as pure (`*pure-fns*`), sees a read after a write
of the same place as the written value, and drops a branch with a host
call under a test on fields, which becomes a guard (mfspr TB).

**Static choices.** A guest's fields, and `PC` (the instruction's address),
are known when it is translated (`static-p`, tile.lisp). `static-split`
lifts every static test of an expression to its top, as a tree of choices,
simplifying each branch under the test's outcome (a field's bit compared
with something else counts: bc's BO bits pick one of its shapes);
`cover` makes such a choice a plan node `(:static test a b)` that the
emitter decides, and a branch with no cover (nil) a guard. The static
things need not be free of each other: a pair whose decode gives static
leaves from the fields (a lane pair's decoded operand types) gives the
assignments that can occur as rows (`with-static-rows`, LANE-TILINGS'
STATIC-OF); `static-split` then keeps the rows each path reaches and drops
a branch no row reaches, so no outcome is planned that no word has.

**The x86 host layer** (`x86.lisp`) makes the tiles: one per form (its
memory variant too), and flag pairs `(:cc producer consumer)`: a form that
only sets flags (CMP, TEST, BT) then SETcc (with MOVZX) or CMOVcc. The
pair's condition (SF /= OF of a subtraction, say) is read as the canonical
comparison of the producer's operands it equals ((< (sext 64 a) (sext 64
b))), found among a few candidates by testing on edge and random operands
(a derivation a prover can redo: the meta work proves coverings by SAT,
`src/isel/prove.lisp`). Every producer meets every consumer, so each
producer's pairs are found in worker processes at once (as the searches
below). The unify hook reads an operand's view ((sext 32
imm), (wrap 5 imm), (logand imm 31)) as any constant that fits it; the
alternatives (`vocabulary-alternatives`, tile.lisp: core identities true on
any host, every pair's) are other spellings (n-ary as pairs, `(bit-at x
k)` as `(b2i (= (bit-at x k) 1))`, `dpb` at a static place as mask, shift
and or, a choice on `and`/`or`/`not` as two choices, Book I's rotl32x
masked within the low word as a 32-bit rotate).

**Lanes folded.** A64's UMAXV, UMINV, SMAXV and SMINV fold the lanes of a
register by MAX or MIN from lane 0 up, a chain once their loop is
unrolled. `lane-fold-tree` (tile.lisp) spells such a fold as lane maps of
the register and itself shifted down, which a host's lane tiles take
(x86-64's PMAXUB ... PMINSD beside PALIGNR): a tree for up to 4 lanes or 64
bits of them (8 bytes in 3 maps), else a lane at a time in the chain's own
order, since the prover finds no proof of a tree of 8 halfwords or 16 bytes
against the chain within its budget. The prover blasts MAX and MIN with
their operands in one order (`bv-minmax`, prove.lisp), and a choice of the
greater or the lesser of what it compares, `(if (> a b) a b)`, or of two
w-bit values compared signed, as MAX or MIN too (`if-minmax-op`,
`if-minmax-signed`): a host's lane spelling then gives the guest's
literals, and the chain against its plan is proved at once
(isel_lanefold).

**Widths on a path.** Whether a subtree is a value of 64 bits or fewer is
what the cover knows of its width (`uwidth`, match.lisp, with `const-range`,
tile.lisp): a field's, a wrap's, a bit field's; one bit for a float's sign
or a float comparison; the value's own for a shift down by a count that is
never negative; the wider branch's for a choice; the largest value's for an
exact sum or difference with no negative value in its range. The cover reads
one expression at a time, so a difference that may be negative has no width
there, even where the choice around it rules its negative values out: stfs
shifts a double's fraction down by 897 less its exponent, which is between
1 and 24 on the path that reaches the shift. `range-assume` writes such a
difference `(wrap w ...)`, w its width on its path as the choices' tests
give it (`test-ranges`), and the alternatives take a choice so written: the
value is the same for every input, since the wrap changes nothing on its
path and the other branch does not read it (isel_ranges). A bit field is
also its shift and mask (a `defrewrite`), and the float exact cases'
spellings of a double's bits (`fexact-alternatives`: the sign is bit 63, a
zero has no other bit set) are alternatives of the integer vocabulary too.
lfs and stfs (D, X, update forms) are covered so.

**Field immediates.** A value of an instruction's fields alone is an
immediate the translator computes when it translates the word: A64's
DecodeBitMasks makes the masks of its bitfields (SBFM, BFM, UBFM) and of
its logical immediates from N, immr and imms. Where its forms give it a
range past 64 bits (the replication of an element,
`(* x (floor (ones 64) (ones esize)))`, is below 2^64; the product of its
operands' ranges is past 2^128), or none and one of them has no range rule
(`ones`, `integer-length`, a division ...), `const-range` computes it at
each value of the fields it reads, 13 bits of them at most
(`field-immediate-range`, tile.lisp: a division by 0 counts as 0, a value
past 512 bits stops it), so the mask is a 64-bit leaf of the plan. The prover takes a shift whose
count is such a value at the width of the count's values
(`field-immediate-count`, prove.lisp; with no division in it): a count of
16 bits, `(ash 1 len)`, shifts by at most 64. A rotate of 2^k bits by a
static count that may pass 2^k - 1 (UBFM's 32-bit form rotates by immr's
6 bits) is also the rotate by the count's low k bits, which a host's
rotate by an immediate reads (`vocabulary-alternatives`; isel_ranges).

`tests/isel/ppu.lisp` checks every variant against the PPU instruction on
random inputs drawn so that its guards hold: the whole state (GPRs, slots,
exceptions, the bytes stored). 216 of the 376 PPU instructions have
native variants (`isel_ppu`'s golden file prints the count and each plan):

| PPU | x86-64 |
|---|---|
| add, addi, addis, subf, neg, li, lis | ADD r64/imm32, SUB, NEG; a constant: MOV r64, imm64 |
| mulld, mulli, mullw | IMUL (mullw: MOVSXD both inputs, IMUL) |
| and, or, xor, ori, oris, xori, xoris, nand, nor, eqv, andc, orc, andi., andis. | the logic forms, NOT |
| extsb, extsh, extsw, cntlzd | MOVSX, MOVSXD, LZCNT |
| rlwinm, rldicl, rldicr, rldic, rldimi, rlwimi | ROL r/m32 or r/m64, imm8; MOV r64, imm64 (the mask); AND (OR) |
| cmp, cmpi, cmpl, cmpli | CMP + SETcc + MOVZX per CR bit, BT + SETB for SO, shifts, the field put in CR |
| any rc = 1 variant | the same for CR0 |
| b, bl, bc, bcl, bclr, bclrl, bcctr, bcctrl | npc (and lr, ctr) as slot writes: constants, DEC, TEST/BT + CMOVcc |
| crand, cror, crxor, crnand, crnor, creqv, crandc, crorc | BT + SETcc, the bit put in CR |
| mcrf | the field shifted and masked, put in CR |
| mfspr, mtspr (LR, CTR, XER, VRSAVE) | MOV from or to the state slot |
| loads, stores (D, X, update forms) | ADD r32 (the address), MOVZX / MOVBE / MOV, ADD r64 (the updated base) |
| adde, addme, addze, subfe, subfme, subfze | BT XER.CA into CF, ADC (NOT first for the subtracts); CA out: BT, ADC, SETB, MOVZX, put in XER |
| mulhd, mulhdu | IMUL or MUL r/m64, the operand in RAX, RDX out |
| lfd, stfd (D, X, update forms), stfiwx | the same, the FPR's bits through a GPR: MOVBE r64, m64 then MOV to the state (an FPR is a `(:rf fpr f)` leaf and target, its double's bits in the state struct) |
| fmr, fneg, fabs, fnabs | MOV; XOR / AND / OR with the sign bit |
| lfs, stfs (D, X, update forms) | MOVBE; the single's or the double's fields by SHR, AND, SAL and OR, LZCNT and SHLX (SHRX) for a denormal, CMOVcc among the cases |
| lhz, lha (D, X, update forms) | MOVZX r32, m16; BSWAP r32; SHR (and MOVSX r64, r/m16) |
| slw, srw | MOV r32 (zero extension), SHLX / SHRX r64 with the count register itself (counts 32..63 give 0) |
| addic, addc, subfic, subfc (XER.CA) | the sum, then CMP + SETB / SETBE for the carry, put in XER |
| sync, eieio, isync | nothing; where the build's guest threads run at once no plan but the host's own barriers for the accesses each orders (`src/core/order.lisp`, `define-rec-order` in `src/rec/emit*.lisp`) |
| dcbt, dcbtst, dcbf, dcbst, dst, dstst, dss | nothing |
| icbi | the address, then a call (`ppu-icbi`, `src/isa/ppc/branch.lisp`), and the block is left when the call says that a block holds the line's old code; nothing on a machine that watches the stores to its code itself |
| ld, lwz, lwa, lbz, std, stw, sth, stb and the byte-reversed ldbrx, lwbrx, lhbrx, stdbrx, stwbrx, sthbrx (D, X, update forms) | the loads and stores above, MOVBE or MOV by the byte order |
| lvsl, lvsr | the address's low four bits, MOVQ, VPBROADCASTB, PADDB with the constant |
| VMX integer: vaddubm, vadduhm, vadduwm, vsububm, vsubuhm, vsubuwm, vaddcuw, vsubcuw, the vmax and vmin of bytes, halfwords and words, the vcmpequ and vcmpgt of them, vmule and vmulo of bytes and halfwords, vmladduhm, vmsumubm, vmsummbm, vmsumuhm, vmsumshm | the SSE and AVX integer forms the search finds (PADD, PSUB, PMAX, PMIN, PCMPEQ, PCMPGT, PMUL, VPMADDWD) |
| VMX logic, shifts and permutes: vand, vandc, vor, vnor, vxor, vsel, vsl, vsr, vslh, vslw, vsrh, vsrw, vsrah, vsraw, vsldoi, vperm, vmrghb, vmrglb, vspltb, vsplth, vspltw, vspltisb, vspltish, vspltisw | PAND, PANDN, POR, PXOR, the shifts, PSHUFB and the broadcasts |
| VMX float: vaddfp, vsubfp, vmaddfp, vrefp, vcmpgtfp | the SSE float forms, between the PAND, PCMPEQD and PANDN masks `isel_ppu`'s golden file shows |

The plans are the auto pair's (`define-auto-pair "ppcx86"`, `ppcx86.lisp`):
every instruction searched with `:best` and the narrower scalar tiles,
sampled and proved, under the seeds the description gives (FPSCR[RN] at 0,
VSCR[NJ] at the machine's start value: `src/sys/ps3/start.lisp`, LV2's 1). They are searched once per build into
`<build>/gen/ppcx86pl.lisp` (`cmake/pairplans.cmake`), which the kit's
lowering and the tests that run the build's recompiled code (rec_diff,
rec_bench, gamerun_rec_disc) load instead of searching again
(`*ppcx86-auto*`): the kit's lowering went from about 87 s to 31-48 s,
rec_diff and rec_bench from minutes to 20-30 s.

The searches of the generic front (`guest-search`: the SPU, the PPU, AArch32, A64)
and of the MIPS recompiler's emitters
(`mips-rec-rows`, which a kit's lowering runs) give the instructions to
worker processes (`worker-map`, `src/core/worker.lisp`; `ctil --workers`,
[ctil.md](ctil.md)). The build's own searches use `XSPE_CTIL_WORKERS`
workers (by default one for each physical core, at most one for each 2 GiB
of memory). With 1 worker the search
runs in ctil alone, as before; the plans are the same byte for byte with
any count (isel_workers). The proofs of a pair's plans and their checks on
samples (`prove-guest-tilings`, `print-guest-tilings` with samples) give
the instructions to the workers too, each instruction's lines kept in its
place; an instruction's samples come from a seed of its name
(`guest-sample-seed`), so they are the same whatever was checked before it
and with any count.

### Choosing a recompiler plan

For a PPU or SPU case, `:best` compares the tree cover with the e-graph
and CEGIS. The search binds all three to the same emitter tiles. The
standalone synthesis report can use additional tiles, including implicit
registers that the emitter cannot allocate. The recompiler never takes
those tiles from the report.

The search memoises each write under its assumptions for one instruction
and tile set. It retains a cover for writes a challenger cannot plan.
`case-variant` prices the whole variant including shared subplans. A
replacement must have the same guards, assumptions and write targets,
and a strictly lower price. The original wins a tie. Every new or cheaper
candidate needs a proof against the guest instruction under the case
guards. A refutation or an unsupported proof leaves the next candidate
eligible. The search cache holds only the selected table.

Saturation uses the usual e-graph round and node limits on scalar and
store writes (`:i64` and `:effect`, matching `eg-tile`). The combined
search considers expressions of up to 64 nodes and stops counting there.
CEGIS enumerates scalar integer expressions within its 14-node limit,
with at most eight starting values and two counterexample rounds. It
starts enumeration even for a covered write. It uses a local random seed
and does not run the separate stochastic or immediate-hole engines a
second time. These bounds limit build work. The generated code does no
search.

### The search cache

PAIR-SEARCH, the door of the SPU's and the PPU's whole searches and of the
MIPS recompiler's (MIPS-REC-KEPT, which a kit's lowering asks for at every
build), keeps the plans it found in the build's search cache, under the
digest of ctil's sources and of everything ctil read before the search
([ctil.md](ctil.md#the-input-digest)): an evaluation that read the same
takes them from there, and a change to any input is another digest, searched
whole. An entry is the plans printed with every symbol's package and
`*print-circle*` labels; plans that do not read back the same are refused,
the pair named. `XSPE_SEARCH_CACHE` says where, as `CPM_SOURCE_CACHE` does
for CPM's sources:

* empty (the default): `<build>/search-cache`, so each tree
  keeps its own;
* an absolute path: a folder that trees share (an entry serves the trees
  whose ctil has the same sources, on any machine:
  [ctil.md](ctil.md#the-input-digest));
* `OFF`: nothing kept, every search runs. Any other value stops the
  configure, named.

An entry ends with a comment line for each build of ctil that found it
(KEPT-SEARCH, `src/core/bits.lisp`): the digest of the binary, the system
and the processor, not the machine's name. Entries travel between machines, where the
same sources are another binary. Of the entries that another build wrote,
one in `*SEARCH-DOUBT*` (20), by its name, is searched again, once by each
build. The same plans, and this build signs it too; others, and the run
ends with the file and both builds named. The line also has the seconds of
the search: one of more than `*SEARCH-DOUBT-MOST*` (120) is not done again,
and ctil says so. An auto pair's entry of another
build is held to its instructions' entries, each of which is under that
rule. Where STOKE may run and no setting pins its chains, the prices of its
loop are in the name, for the count follows from them.

An auto pair (AUTO-PAIR-PLANS) keeps each instruction's plans apart too
(KEYED-PLANS, `src/core/bits.lisp`), under ctil's `%FORM-DIGEST`: the
digest of everything ctil read, but of the guest's files only the forms
that define no other instruction ([ctil.md](ctil.md#the-input-digest)).
An edit of one `DEFINSN` form searches that instruction again and takes the
others from the cache; an edit of a helper, of the state (`DEFREGS`), of a
solver or cost file or of a setting changes every digest. A form that
defines an instruction is left out of another's digest only when it defines
nothing but the instruction and its function (`REGISTER-INSN`'s
`%FORM-TAG`). The build's plan steps (`cmake/pairplans.cmake`) read the
folder from `<build>/ctil.rsp` too (`isel_keyplans` tests it).

The folder keeps the prover's costly answers too, each under its question
([meta.md](meta.md), "The answers kept on disk"): an edit of a description
or of a search file changes every digest above, and asks the solver almost
the same questions again.

Nothing is removed from the folder: delete it to empty it. The build's
`kit.c` and the tests take the folder from the configure, as ctil's setting
`search-cache` in a response file (`<build>/ctil.rsp`; none when it is `OFF`):
ctil reads no environment variable. Tests that load the same descriptions share one search a run:
a fixture searches in `XSPE_CTIL_WORKERS` workers first, and their own
searches read it (`isel_searchcache` tests the cache).
`xspe_search_fixture` (`tests/CMakeLists.txt`) makes each fixture from the
files its tests read up to the search, and stops the configure when one of
the tests does not read them first (its search would be another entry):
`rec_search` (the rec tests in the build's selection), `rec_search_pinned`
(rec_enc and rec_place: the pinned selection),
`rec_search_pinned_mode` (rec_regmapmix, rec_regmapvec, rec_lcodemach: the
pinned selection in the build's mode, on every host), `rec_spuenc_search`,
`rec_spuvec_search`, `rec_spuchan_search`, `rec_spuvecf_search` and
`rec_spuvecd_search` (the single and the double precision instructions
alone), and `isel_a32_search` (`isel_a32` and `isel_prove_a32`, the
instructions `tests/isel/a32names.lisp` lists); `isel_a64x86` keeps its own.
With no cache, each of those tests searches in the workers itself. A test
that reads an entry checks the same plans a fresh search gives: a change to
the search or to anything it reads misses, and the search runs.

A kit gets the plans its recompiler takes right after isel:
`recplans.lisp`, the last file of isel in a build with pairs onto the CPU
host, calls the function of each pair of `*rec-plans*` the build loads
(plans made ahead, as the PPU's in `gen/`, which `cmake/kit.cmake` loads just
before it, or a PAIR-SEARCH) and keeps the plans in the pair's variable,
where `define-rec-guest`'s `:plans` takes them; an auto pair
(`define-auto-pair`, as the SPU's) needs no row there: recplans.lisp asks each
for its plans, which it keeps in its own variable. What ctil read before that
search ends with isel, before the machine's own areas, so an edit to the
machine's system (`src/sys`, `src/core/sched`: an HLE file) finds the plans in the
cache. The rec tests load it before the recompiler too: `rec_search` stops
there, and `rec_recplans` checks that each pair's variable holds its plans
and that the recompiler's call gives that same list (an auto pair's, asked by
its guest and host: `auto-pair-plans-for`).

The plans become run-time emitters in the PPU recompiler, `src/rec`
([rec.md](rec.md)).

### Plan sets

A plan set holds the plans that another machine's searches found for one
machine's kit: a file of `(plans . refusals)` for each search
(`src/core/bits.lisp`, `PLAN-SET-FILE`). `XSPE_PLAN_SET` says which one
a build takes (`cmake/planset.cmake`):

* `auto` (the default): the published set of the machine, the mode and the
  processor, of the nearest commit that HEAD holds. A build for its own
  processor takes that processor's set, whose plans are those of a search
  here, else that of the highest x86-64 level the processor has. With no net,
  the build takes the set that an earlier build here fetched. With none, it
  searches. The configure step waits 5 seconds at most for the list of the
  sets, and 10 for a set;
* `OFF`: none, each plan is searched here. A build that has to be the same
  with no net says so (`tools/dist`, xspe-ci's searches), and so does a
  race of two kits;
* a folder: that set.

In short: a build of `main` takes the last published set, proves each plan of
it again, and searches only an instruction that the set does not name or whose
plan does not hold here. The set may be some commits old. Only a tree that
itself changes a file that a search reads searches more (below).

The configure step says which set a build took, how many commits it is
behind, and whether a file that decides a plan's price changed since; or why
it took none.

No plan of a set is used on its word. `AUTO-PAIR-PLANS` proves and samples
each as it does a search's own, with this build's instructions, tiles and
prover. It searches what does not hold here and what the set does not name,
and says how many of each. An instruction that the set says has no plan has
none here: it runs in the interpreter, which is right whoever says so. The solver's own answers are in no set: a false "no
counterexample" would make each proof empty.

A set's plan holds, but it may not be the cheapest: only a search finds what
a new tile or a new price makes cheaper. So `auto` looks at the tree's own
work, which is what differs from the nearest commit of a remote's main:

* in a file that decides a plan's price (`xspe_plan_set_judges`: each file that
  a search reads, except the guests' instructions), the tree takes no set;
* in a guest's instructions, the tree takes the set's plans and not its
  refusals. The old plan of an instruction that changed does not hold, and
  the build searches it. What the set has no plan for, the build searches
  too.

An edit has this effect at the next build, with no new configure step
(`cmake/plansetuse.cmake`). Undo the edit, and the build has the set again.

A build with a set keeps a proved plan in the search cache under a name of
its own, with the set's words for that instruction in it: the same plan in
the next set is not proved again. What
it searches has a search's name, and every build shares it. The kit says the
set's name (`run: machine ..., plans of the set ...`), and the tests always
search. Two builds have the same plans when they took the same set.

`XSPE_PLAN_SET_OUT` is a folder where the kit's searches write their set.
[xspe-ci](https://github.com/DraChimeraVee/xspe-ci) makes the published ones.

### The generic front (`front.lisp`)

What `ppcx86.lisp` did by hand for the PowerPC, `front.lisp` does for any
guest from `defregs`, `defcontrol`, `defexceptions` and `defmem`
([norm.md](norm.md)): `guest-search isa host` gives each instruction's
variants `(cost guards writes assume)` as before.

| A guest declares | The front makes of it |
|---|---|
| `defregs`: the `:role :gpr` file | `(:reg f)` leaves and `(:gpr f)` targets, at the file's width: 64 bits is a general register (`:i64`), 128 an XMM one (`:v128`) |
| `defregs`: a single register | a slot: `(:slot s)` leaf, `(:slot s width)` target, the width the place's in the state (`:storage` when wider than the register; `defcontrol`'s for npc): a write is the whole place, so it is proved on all of it; its fields are bits of it, their writes one write |
| `defregs`: another file | `(:rf F n)` leaves and targets |
| `defregs`: `:scratch t` | writes dropped |
| `defregs`: `:role :flags` | a slot whose writes a block's liveness may drop (below) |
| `defregs`: `:zero`, and the numbers a body compares a register field with | a variant per special number (PowerPC's `(RA\|0)`, A64's 31), guards `(= rd 31)`, `(/= rd 31)` |
| `defcontrol` | `PC` static, `npc` a slot; the step's `npc = pc + insn-bytes` first, so a branch chooses |
| `defmem` | the flat memory, or a declared space (below) |

A pair passes only what it leaves out (the PowerPC on A64 and on IA-32 its
slots without FPSCR, its FPRs under the name their recompilers know,
`:fpr-compat`, `guest-ppc.lisp`). The auto pairs leave nothing out: the
PowerPC on x86-64 has FPSCR as a slot, its FPRs as `(:rf fpr n)` and its
vector registers as `(:rf vr n)`. State the pair names no leaf for makes
the instruction not native, wherever it is read: a lane map's `let`
bindings too.

**Seeds.** A pair may name fields of slots it leaves out, or of slots it
holds that other instructions read whole (the SPU's FPSCR, the PPU's VSCR),
that a machine declares a value of (`guest-search :seeds`; a guest's
`guest-seeds`, from its description, `seeds.lisp`: the PPU's FPSCR[RN], 0 at
reset and in the games seen, and VSCR[NJ], 1 as LV2 starts a thread,
`src/sys/ps3/start.lisp`). An instruction whose writes
read such a slot only through the field is searched with the field folded
to its value (`guest-seeded-effects`: the mode its float operations take
becomes `:rne`), and its variant carries the guard `(seed fpscr 0 2 0)`
after its field tests. The emitter tests the field when the instruction runs
and the interpreter takes it where the field differs (docs/rec.md). The
proof runs on the folded effects; the samples start from the reset state,
whose field must hold the seed (`verify-guest-variant` stops with both
values when it does not). This is Liz's reading (a) of the seeds: a test
per instruction, no block specialized and no cache key changed.

**A declared space.** A guest's `(wmem-read n a)` (the wide space) and
`(smem-read n a BITS)` (a space of 2^BITS bytes in the state) become the
host's `(x86-smem n (wrap BITS a) SPACE)` and `(x86-sstore ...)`
(`host-memory-model`, the table's `:space-read`, `:space-write`), SPACE
`:wide` or BITS; each x86 form with a memory operand gives a third tile
for it, `(:smem form)`, whose last operand is the space. The prover keeps
each space's bytes apart from the others' and from the flat memory's. The
guest's access to a space of 2^BITS bytes wraps at its end byte by byte;
the host's is `[base + addr]` and does not, so a covering is proved only
where the guest's access stays inside (the SPU's quadwords, at addresses
masked to 16 bytes). The wide space's address is taken to its bits by a
mask (ADD, AND, the access). A 64-bit wide space (the C bitcode's native
memory) has no mask, and its address wraps at 64 bits as an x86-64
effective address does, so each scalar memory form gives a fourth tile,
`(:smem form :disp)`: `[membase + addr + disp32]`, the body
`(x86-smem n (wrap 64 (+ addr (sext 32 disp))) :wide)`. A base plus an
offset is then one form, with no ADD into a temporary first.

**128-bit values.** An x86 form with XMM operands is a tile of kind
`:v128`, priced by the cost model like any other; a value crosses between
the classes only through forms the SDM has (MOVD, MOVQ, PEXTRD, EXTRACTPS,
PINSRD). SIMP writes a lane map's lambda in one spelling (parameters in
order of use, the body wrapped to the lane), so the guest's and the form's
unify; a static value is a 128-bit leaf (a splatted immediate).

**Flags.** A `:role :flags` register (A64's NZCV) is written like any slot,
in a plan of its own. `guest-insn-flag-info` says which of them an
instruction reads, writes and overwrites whole; `block-live-flags` walks a
block backwards; `variant-for-live-flags` drops the writes of the dead
ones: no host form, no cost. One form's carry or overflow as a value is the
tile `(:cfout1 form)`, `(:ofout1 form)` (the form, SETB or SETO, MOVZX).

**Flags as registers** (flagview.lisp). A host with no flags (the CDC 6600, MIPS, RISC-V,
the Alpha) holds each guest flag in a register of its own. For a guest
named in `*flag-registers*`, the front reads its `:role :flags` register
(one register: the 6502's P) so: each field of one bit that an instruction
writes alone is a slot of one bit, `(:slot c)` (`guest-flag-fields`: the
6502's C Z I D V N); a write of the register whole (PLP) is one write for
each flag, and a read of it whole (PHP) is the flags at their positions;
a field that is no flag (B, U) is no state of the view. A flag in
`*static-flags*` (the 6502's D) is a static choice of the block: it reads
as the value given there, and the plan is that variant's, under the guard
`(= (:slot d) 0)`. Such a guest's GPRs are read at their `defregs`
`:width` when every instruction writes them at most that wide
(`guest-gpr-held-width`: the 6502's A, X and Y hold 8 bits in a place of
16), and a DEFINSN host takes a slot as a register operand
(`insn-leaf-p`). `verify-plans` reads and writes a flag's slot as its bit.

**Each write a result.** `guest-write-plans` (writeplan.lisp) covers each
write of each instruction alone and proves it by SAT: a register, a store,
a flag. A write the front cannot take is refused alone, with its reason
(`*guest-effects-each*`), and stores of one width to one address (a
read-modify-write's two) are the last one. It is a pair's measure, write by
write; a recompiler takes an instruction only when every write of it has a
plan (`guest-plans`). `isel_m65c60auto` runs it for the 6502 on the 6600,
with no pair file: the pair gives only the flags view and its packing of
guest bytes (`c60-host :memory`, one byte in each 60-bit word).

**A subplan computed once.** The tree cover plans each write as a tree, so
a value two forms read (the sum under each bit of a compare, a mask under
each blend) is in a variant's plans twice. A variant's cost counts it once
(`writes-shared-cost`), its listing names it once, `%n`, in any write that
reads it (`writes-ssa`), and the recompiler computes it once ([rec.md](rec.md)).
Only a value held in a register is shared (operands of kind `:i64` and
`:v128`, leaves too: a guest register or a constant loaded once), and only
where its first occurrence is computed on every path to the later one: not
from inside a static choice's branch to outside it (`walk-shared`, the one
rule the three share). The cover still chooses tile by tile on tree costs:
it does not look for the tiling that shares most. What it leaves apart is
joined after it where that is one operation in two forms: a 32-bit and a
64-bit SUB cost the same, and the result took one while its flags took the
other. Where two operations of a variant have the same operands, one form is
written for both if the whole is cheaper so and each write that changes is
proved the same (`writes-one-form`, `isel_oneform`). Two that compute with
floats in other ways are not asked about: the prover holds each as a free
function. A load's or a store's
address keeps all its 64 bits there: the model of the memory reads the low 32
alone, the code the whole register.

`isel_spux86` and `isel_a64x86` print the plans, check each on samples,
prove each write and refute mutants. `isel_spux86`'s last lines count the
SPU's instructions covered and name the ones that are not (`not native:`).

### Lane maps on x86-64 (`x86vec.lisp`)

A guest register held whole in an xmm register (the SPU's, its 128 bits as
they are) makes a guest lane map of any width the same map of the xmm
register's lanes. The `:v128` tiles carry their lane bodies (`:lanes`), and
the cover finds a lane map through them: one table, the forms' whole-register
bodies for a whole-register match, their lane bodies for a `vmap`.

**The lane bodies.** An xmm form is a lane map at width W when every W-bit
lane of its result is the same function of its operands' same lane. That
function is read off the form's SDM semantics, not written: `x86-dag-run`
runs the body on symbols as a shared DAG (a form the SDM writes byte by byte,
PCMPEQB, would make SYMEXEC's trees 3^16 nodes), and `lane-field` (tile.lisp) reads
lane k's bits out of it through dpb chains, vmaps, the logic operations,
choices and the low bits of arithmetic. PADDD (a vmap), PCMPGTD and PMULLD
(written lane by lane) and PMADDWD (two halfword products per lane) are lane
maps; PSHUFD, PSRLDQ and PMOVSXWD (a lane reading another) are not.

**The cover** (`vec-lane-cover-body` in tile.lisp, shared by both
`x86-vec-lane-cover` and `a64-vec-lane-cover`): each operand of the vmap is covered whole, the
lane body with the tiles' lane bodies of its width and the core identities of
`lane-alternatives` (tile.lisp: host-neutral; `x86-lane-alternatives` adds x86's
comparison masks, `a64-lane-alternatives` adds NEON spellings, and the float lanes' NaN rules are read from the exact lane tiles,
fexact.lisp's `fp-lane-*`), and the lane plan is the `:v128` plan doing it on
whole registers: the same forms, a lane known at translation a splatted
constant, an immediate itself. The identities, true on any host: a lane holds
its value modulo 2^W; a shift past the lane is 0 (a logical one) or the sign
(an arithmetic one, the count clamped); an unsigned comparison is the signed
one of the operands with their sign bits flipped; >= and <= are the other
comparison with the outcomes swapped; a 0/1 lane is the all-ones lane shifted
down; a complement is an exclusive or with all ones; a bit field is a shift
and a mask; a narrow sign extension is two shifts, the top half's one; a
rotate is two shifts; a commutative operation's operands either way round; a
maximum or a minimum is the operand its comparison takes, an absolute value
the greater of the lane and its negation, an absolute difference the maximum
less the minimum, each branch spelled both as the lane and as the lane cut to
its width (a form the SDM writes as a map reads the one, VPMAXSD, a form it
writes lane by lane the other, VPMAXUB); a halved sum, which carries a bit out
of the lane before it is halved, is the and plus half the exclusive or, and a
halved difference half the exclusive or less the and of the first's
complement and the second: neither carries.

**A byte gather** (`perm-cover` in permute.lisp, for every host; x86's
`:lane-cover` calls it): a 128-bit value each of whose bytes is a byte of
one other value or 0, by a map known at translation (`perm-goal`; a
128-bit byte swap: the SPU's big-endian quadword through the local
store), is that value through a tile that gathers bytes by a control.
No form is named: a gather form is a tile whose body, read byte by byte
on symbols (`lane-field`), gives result byte k from byte k of a control
operand and bytes of a data operand at places the control gives (x86's
PSHUFB and VPERMB, A64's TBL). Its lane map comes from that symbolic
evaluation: the bits of the control byte that result byte k reads are
its constant bit fields (PSHUFB: bits 0 to 3 and 7), and each value of
those bits, put in and simplified, gives a data byte, 0 or neither
(`perm-lane-tables`). The control is then found byte by byte, the lowest
byte value that gives each wanted byte (`perm-control`), and priced as a
constant; the cheapest form wins by the cost model. A map that depends
on a count known at translation (a rotate or shift of the quadword by
whole bytes, the count a field) is one map per value of the count, and
the control the choice among their controls: rotqbyi and shlqbyi are one
PSHUFB. A count in a register gets a control computed from it, an iota
vector plus or less the count splatted, checked for each value of the
count against the form's lane tables. A byte of the operand from its
width up (`uwidth`) is 0, so a shift right by whole bytes is a gather
too: rotqmbyi is one PSHUFB, its control zeroing the bytes shifted in.
A gather of two values (`perm-goal2`: each byte one of either's or 0;
the R5900's PEXTLB, PPACB, PINTH) is the OR of each value's own gather,
the other's bytes 0 (`perm-split-cover`): two PSHUFB and a POR. A byte
read as an OR of bytes of which all but one are 0 or past their value's
width is that one (`perm-byte`). The lane tables are made in each
process at the first use: a few dozen substitutions into one small
expression for each lane, where #1736 ran the whole form 256 times for
each lane and kept the result in the tiles file.

**An affine map over GF(2)** (`gf2-cover` in gf2.lisp, for every host;
x86's `:lane-cover` calls it with its other covers' best cost as a bound): a
128-bit value of one operand whose bits are XORs of the operand's bits and
of a constant (a bit reversal of each byte, a byte shift, the parity of a
byte, the AES affine map) is a spec (`gf2-spec`), and a form some of whose
operands are constants, its result affine in them for any value of its
data operand, has affine holes (`gf2-hole-forms`). No form is named: the
forms are the tiles whose body, run on pseudo-random operands, is affine in
the constants and in the data. The cover tries those whose holes move and
mix bits (`gf2-moving-forms`: x86's GF2P8AFFINEQB, its matrix and imm8),
not a fixed map plus a constant (an unpack with a constant), a bitwise
form (an AND with a constant) or a gather by a control (VPERMILPD: the
permute cover's), for a spec that moves bits of an operand as wide as a
vector (a GPR's or a flag's maps are the scalar cover's), and a form only
when the spec moves no bit past where the form can move it (`gf2-reach`).
The fits of a map are kept for the process. An
expression is run on samples only when its operations have a value on
every sample and can be affine (`gf2-walk`: no carry, compare or division
by the operand). Each sample of the operand gives one equation over GF(2) for each result
bit, in the bits of the holes, and Gaussian elimination solves them
(`gf2-fit-holes`, `gf2-solve`): no search. A solution that misses a fresh
sample adds it, as CEGIS adds a counterexample. The holes become constant
leaves, the plan is priced by the cost model and proved as every covering
is. A64's RBIT (vector) on x86-64 with GFNI is one VGF2P8AFFINEQB
(`isel_gf2`), in place of the two nibble lookups. Only forms that mix
bits are tried, so a build CPU without GFNI (the tests' x86-64-v4) has no
such form and no plan changes.
lqa and stqa are (:smem
MOVDQA) and PSHUFB, proved; a
non-temporal store (VMOVNTDQ as MOVNTDQ) is never selected.

**A byte move** (`perm-move-forms`, the same file): a tile of one or two
:v128 data operands and at most one immediate of at most 8 bits moves
bytes when, for a value of the immediate, each result byte is a byte of
a data operand or 0. x86's PSHUFD, PSHUFLW, PALIGNR, PSRLDQ, SHUFPS,
PUNPCKLBW, PMOVZXBW and the blends are such tiles, and so are A64's ZIP1,
UZP1, TRN1, EXT and REV64. No form is named here either. The maps come
from the body: result byte k is read on symbols. A shift by a count that
a few bits of the immediate give (PSHUFD's dword k is its operand
shifted down by 32 times two bits) is first split into the choice among
the shifts by each value of those bits (`perm-split-counts`). Then each
value of the bits that byte k reads is put in. A body that reads the
immediate in another way (PALIGNR's shift by 8 times it) is read again
for each value of the immediate. A form that moves no bytes with the
immediate 0 is taken for none (MPSADBW). A goal is looked up with each
binding of the form's data operands to the goal's operands or to 0
(`perm-move-candidates`), and the immediate is the lowest that gives
it. The cover takes the cheapest by the cost model, a move or a gather
(a gather on a tie). PSHUFD with an immediate needs no constant, as
PSHUFB does. A two-value goal takes one move of both when that is
cheaper than two gathers and an OR (PUNPCKLBW, SHUFPS). The forms and
their maps are made once before the workers of a pair search start
(`perm-warm`, front.lisp), as the tiles are.

**Lanes from their index, registers read by index.** A value built lane by
lane from the lane's index (`vlanes-be`, `vlanes-le`) is, as CANON reads it,
a map over the vector of lane indices, when its body, canonical, is in the
core vocabulary: an ISA's macro that spells core forms (the SPU's
`lane-mask`) is put in, one that reads state no leaf names (the R5900's
`(vf r l)`) keeps the form whole. A map of a constant index vector whose
body reads only fields is a constant of the block's pool: fsmbi's mask. In
a lane map, a lane of a register at the lane's own index is a lane of it; a
lane at another index the lanes compute is a read of the whole register,
which PSHUFB's lane body (read off its SDM body like the others: byte k is 0
or the data's byte at the
control's low bits) covers; a scalar every lane reads alike is splatted by a
broadcast form found by its bytes (VPBROADCASTB ...), and so is a lane read
at an index no lane computes (fsm's preferred slot); a choice between two
lanes is each masked by the test's lane; a bit field compared with a
constant is the masked lane compared; a bit tested at an index the index
vectors give is the lane masked by a constant vector, the scalar it tests
cut to the lane where the index stays below the lane's width (fsmh) and read
byte by byte by index where it does not (fsmb's bits 8-15); a narrower lane
read inside the lane's own at one offset in every lane is that bit field of
it (sumb's four bytes of a word). The insertion controls (cbd ... cdx),
shufb, fsm, fsmh, fsmb and sumb are covered and proved this way. gb, gbh and
gbb gather each lane's low bit as orx gathers its words, a term per lane. The tree cover repeats a value a
plan uses twice (the splat, a mask): sharing them is open.

**A byte function as two nibble lookups** (`x86-vec-nibble-cover`, and
bytefn.lisp for any host). A unary map of byte lanes that no lane tile
covers (A64's CNT, RBIT and the byte CLZ and CLS, the SPU's cntb, on a build
CPU with no VPOPCNTB or GF2P8AFFINEQB) is split, from its 256 values, as one
lane operation of two 16-byte tables read at the byte's low and high nibble
(`nibble-split`: a sum for the population count and the bit reversal, an
unsigned minimum for the leading zeros; the tables are the only candidates
for each operation, and the split is checked on every byte). A function the
same at x and at its complement for each negative x (CLS) is split over the
bytes of top bit 0, after the byte's sign is xor'ed in. The lookup is the
tile that reads a byte of its first operand at each byte's low nibble
(PSHUFB, found by running the tiles' semantics), each nibble put low by the
cover (an AND; a 16-bit shift and an AND for the high one), the two joined
by the operation's lane tile. It is tried only where the other lane covers
find nothing. A sign-bit count of any width is the leading-zero count of the
value with its sign spread xor'ed in, less 1 (`cls-alternatives`, a lane and
a scalar alternative on x86: VPLZCNTD, LZCNT).

**The domain crossing.** A float-domain form (ANDPS, XORPS, EXTRACTPS: the SSE
forms the SDM names for packed or scalar single or double values) between
integer forms costs a bypass cycle (`*x86-domain-bypass-cycles*`), which the
cost models do not list: `x86-cost` adds it where the value is not a float's,
so PAND is taken over ANDPS and PEXTRD over EXTRACTPS.

**The SPU's lane maps** (`tests/isel/spux86l.lisp`): a, ah, ai, ahi, sf, sfh,
sfi, sfhi, cg, bg, the multiplies but mpys, xsbh, xshw, avgb, the logic forms
and their immediates, iohl, selb, the shifts and rotates by an immediate and
the compares (unsigned ones through the sign flip), with the constants (il,
ilh, ilhu, ila), each proved by SAT against what symexec finds the
instruction writes. The identities are proved there and a wrong variant of
several refuted, and five tile mutants (an SDM body changed) must be refuted.
Not covered: the per-lane shifts by a register (shl, rot, rotm, rotma and
their halfword forms: VPSLLVD, VPSRLVD and VPSRAVD are among the SDM's unread
forms), addx, sfx, cgx, bgx, mpys, clz, cntb, xswd, absdb, and the float lanes.

**Float lanes** (`x86-float-tiles`). A float form's SDM body reads MXCSR
(its rounding, DAZ and FTZ) and sets its flags. The kit never changes MXCSR
(docs/float.md), so a recompiled form runs under its reset value: round to
nearest even, no DAZ or FTZ, the exceptions masked. `x86-reset-mxcsr-form`
reads a form's `x86-fp` and `x86-fp-fma` as the core primitive in `:rne`
(the FMA forms' negations as `fneg`), and the sums, differences, products
and fused multiply-adds of xmm operands become `:v128` tiles with their lane
bodies, marked `:finite`: where its IEEE result is no NaN such a form is
that primitive, but where it is one (a NaN operand, an infinity less itself,
zero times an infinity, 0/0, the root of a negative) x86's NaN rule and its
indefinite NaN may give another. The lane cover binds a `:finite` tile only
to binary64 operands `double-facts` shows finite (`vec-finite-bind`: a pair
of infinities is an invalid operation the bind of one operand cannot see),
never to a whole register or a single lane (no facts of a single yet).

**Scalar floats** (`x86-scalar-float-tiles`). A scalar float form (ADDSD,
VFMADD213SS, CVTSD2SS, CVTSI2SD) computes its result's low lane from its
sources' low lanes: its tile is of kind `:f64` or `:f32`, a float in an
xmm register's low lane, from operands of those kinds (`:i64` for an
integer source), the same reset form as the lanes' (conversions as `fcvt`
and `int-to-f`), `:finite` where x86 makes another NaN. An EVEX form with
embedded rounding (src/isa/x86/README.md, "EVEX") rounds in the mode it
names: `vaddsd.xmm.xmm.xmm.rz-sae` is `(fadd :f64 :rtz src1 src2)`, the
directed roundings a guest's FPSCR or FPCR asks for in one instruction.
Its forms need AVX-512F, so they are tiles only where the build CPU has it
(`x86-form-host-p`; `cmake/hostcpu.c` reads it with the OS's AVX-512
state): `isel_x86scalar` lists the tiles under every feature, then under
a CPU without AVX-512F, which has none of an EVEX form and the rest the
same. `isel_ppu_floats` is the PPU floats' yardstick: for each PPU float
instruction of an hle build (the kit's), whether the pair takes it (under its
seed, "Seeds" above) and, with FPSCR[RN] folded to 0, either its variant (its
forms and its proof) or the parts of the FPR's value the cover has nothing for
(a conversion to an integer, a compare, an estimate); its last line counts the
scalar float instructions with native code.

A guest float register that is a 64-bit leaf (a PPU FPR, which the state
holds between instructions) reaches those tiles through general registers:
`x86-scalar-gpr-tiles` makes each one an `:i64` tile `(:xmm form)`, the same
body over its operands' bits, priced with a VMOVQ (VMOVD for a single) of each
float operand into an XMM register and one of the result back, which the
emitter writes (src/rec/gen.lisp, `xmm-node`). A value's tests and choices
stay integer ones on its bits.

**x86's NaN rule, exact.** Such a tile of a double sum, difference, product or
quotient has its form's whole value as its body (`x86-exact-fp-body`): the
first NaN operand quieted, the indefinite NaN #xFFF8000000000000 where the
operation is invalid (the invalid cases written as tests of the operands'
bits), else the primitive; it is `:exact`, not `:finite`. A guest whose NaN
rule differs only in its default NaN (the PowerPC's #x7FF8000000000000) is
covered through the x86 host's alternatives (`:alternatives`,
`x86-nan-rule-alternatives`): its value is x86's X, and its own NaN where X is
the indefinite NaN and neither operand is, which is the one case the two
differ. Under the PPU's seed (FPSCR[RN] = 0) fadd, fsub, fmul and fdiv are so
native and proved; the prover reads that a float result is a NaN only from a
NaN operand or an invalid case (IEEE 754, 7.2), without which the proof had
no way to know a sum of finite values is no NaN.

The same rule takes a root (`x86-exact-sqrt-body`: SQRTSD's NaN quieted, the
indefinite NaN for a negative operand that is no zero) and a fused
multiply-add of its three operands as they are (`x86-exact-fma-body`; a form
that negates an operand first stays `:finite`). x86 takes a fused
multiply-add's NaN from its factors before its addend and the PowerPC from
frA, frB, frC: where frA is no NaN and frB is one, the guest's value is frB
quieted, read off frB's bits (`x86-nan-rule-value`), so fmadd, fmsub (its
addend negated by an XOR first), fnmadd and fnmsub are covered by one FMA
form, compares and CMOVs.

**The PPU's singles.** A single-precision instruction rounds the exact
result once, to single (fpu.lisp: the operation toward zero with its last
bit set where it is inexact, a rounding to odd, then that to single
[BOLDO08]). x86 computes it the same way (`x86-single-rule-alternatives`):
the EVEX form toward zero, the two directed forms for the inexact test (they
differ and are not both zeros, as the prover spells the flag), the form in
the single's mode for an exact zero's sign, then CVTSD2SS and CVTSS2SD with
their exact bodies (`x86-exact-cvt-body`: a NaN quieted, its payload cut to
the 23 bits a single holds, which is the PowerPC's single NaN) and the NaN
rule above with a NaN test of each operand's bits (a signaling NaN whose
payload lies under a single's bits is cut to x86's indefinite NaN). frsp is
the two conversions alone (`x86-round-single-alternatives`). The prover reads
a conversion between the formats as a function of its operand's bits
(`blast-fcvt`) and takes one fact of the directed roundings
(`float-directed-facts`): a result toward zero is an infinity only where the
exact result is one, and then every mode gives it. Without it a model makes
the sum toward zero an infinity and inexact, its odd bit a NaN, and the
conversion's two sides differ. A build CPU without AVX-512F's embedded
rounding takes the directed results from its tiles to nearest
(`host-directed-inst`, fpflags.lisp; `fexact-directed-from-nearest`,
fexact.lisp): the result to nearest, stepped one unit where the residuals
of a fused multiply-add (Fast2Sum's error for a sum) say the exact result
lies past it, and an overflow's directed value where it is infinite. fadds,
fsubs, fmuls, fdivs and fsqrts are so native on x86-64-v3. A fused
multiply-add has no residual from one more operation, so there the fused
singles take the fused result to nearest and its exact error in 17 more
operations (`fp-fused-odd`, docs/float.md). Each value is read many times,
so the cover plans each step once as a temporary (`cover-shared`,
search.lisp; `dag-cover-steps`, src/core/dag.lisp), and only where no other
cover gives a plan.

On A64 the same rules give fadds, fsubs, fmuls, fdivs and the fused singles
(fsqrts has no plan there). Its operations choose among NaN operands
in an order of their own, a signalling one first, which is not the
PowerPC's, so `host-exact-fp-table` keeps such a tile as `:nan-order :own`
(`host-own-nan-entry`: a body of two choices, the NaN operands' and an
invalid operation's constant, then the operation), and `fp-nan-rule-value`
tests each operand but the last for a NaN itself and leaves the host's value
where the last alone may be one. The doubles take this path too: the host
needs no list of its own.
The lanes read A64's exact tiles the same way (`host-exact-lane-entry`), a
minimum's and a maximum's too: VMX's floats test the operands before the
last for a NaN, and the SPU's doubles leave an invalid operation to the
host, whose default NaN is theirs.

The lanes take the same rule (`x86-exact-lane-body`): a lane-map float
form's `:v128` tile has each lane's exact value as its body, which the
prover and verify read (whole registers still refuse a `:finite` tile), and
each `:finite` lane tile has an exact one beside it, so the SPU's lane plans
under its finiteness facts stay as they were while a guest whose lanes may
hold NaNs is covered through the exact ones. VMX's floats under VSCR[NJ] = 1
(a seed, "Seeds" above) are so native: the lane alternatives write the
flushes (`fdaz`, `fftz`) as tests of the exponent's bits and VMX's NaN rule,
its multiply-add's included, as x86's value fixed where the two differ.
CMPPS and VCMPPS, whose predicate is their immediate, have tiles written from
fp.lisp's predicate table (`x86-cmp-float-tiles`); a guest's mask of `flt`
is that table's body with the predicate whose truth is `flt`'s, which the
tile's unify binds (vcmpgtfp). `fle` and `feq` wait for the prover to relate
the comparisons.

A 32-bit lane map computed through binary64 (the SPU's singles: `spu-wide`,
the operation, `spu-narrow`) is covered in 64-bit lanes
(`x86-vec-widened-cover`): each operand's two halves zero-extended by a
gather, the body covered at 64 bits on each, and the low words of both
packed by two gathers and an OR. The float exact cases (docs/float.md) are
among the lane spellings, so a product of widened singles in `:rtz` is the
`:rne` product, a sum in `:rtz` TwoSum's step, and the narrowing's zero
tests and comparisons the integer ones of the patterns
(`fexact-spell-test`). A reader of single precision of a quotient of two
24-bit values toward zero is the reader of the quotient to nearest even
(`fexact-single-read`, docs/float.md), offered for a lane of any width and
in a choice's test: frest's narrowing reads its quotient so, and its plan is
one DIVPD with no step toward zero (113 tiles for 157).

The prover has no IEEE circuits: a float operation is a function of its
operands' bits (one fresh value per application, equal operands giving equal
results, swapped ones too for a sum or a product). What IEEE 754 says of a
NaN in a comparison is a test of the operand's bits, on both sides: two
values are unordered (`funord`) when one is a NaN, and a value equals itself
(`feq` of one operand twice) unless it is one; so the rewrites of `funord`
(tile.lisp) are proved as every axiom is (`isel_egraph`). A host form's result is
free where its IEEE result is a NaN (`bv-fnan-result`: a NaN operand or an
invalid operation), so a plan that may feed such operands where the guest's
does not is refuted; an infinity is a value like another (PowerPC's
arithmetic gives and takes them), and a result `double-facts` shows finite
is constrained so. After a proof, a second question asks whether any input
makes a host float form's result a NaN, and the proof row says the answer:
`host float results no NaN` is the lemma for the SPU, whose values reach the
host forms finite (a widened single's exponent 255 is 1151, not 2047),
proved by the SAT for all 2^32 values of each lane. The
guest is spelled by the exact cases first, and the row names those it used
(`by the exact cases: exact product`): the proof holds modulo them, and
`isel_fexact` checks each on samples in every mode. A pair's plans keep the
names too (`trust-note`, src/core/refusal.lisp): `guest-plans` gives
`warning: proved given CASE; CASE` among its refusals, a warning since the
plan is whole, the coverage report counts the instructions that stand on
one, and a kit's load says the same on stderr for each pair its recompiler
takes. A reader of single
precision is blasted as `fexact-single-read` spells it, the quotient with
its LET's variables put in so that it stands where the reader does; the
variable that names such a quotient is blasted only when something reads it
as it is, so a quotient every reader reads the other way is no part of the
question and its row names no step toward zero.

`isel_spux86f` (an hle build: no FPSCR flags) covers and proves fm, fa, fs,
fma, fms, fnms, fceq, fcgt, fcmeq, fcmgt, csflt, cuflt, cflts, cfltu, frest and frsqest, refutes each
estimate's and each word conversion's plan as the other's, and runs each plan on edge operands (exponent 255, results past the
single range, underflow, exponent-0 operands, truncation) with each form's
function of the x86 model (its SDM semantics, MXCSR at its reset value),
against the SPU interpreter; MULPS, ADDPS and SUBPS on the singles as they
are are shown to differ there. The prover meets a guest's lane with its LETs
(a narrowing's double, VMAP's lane variable) where the cover read one tree, and
a sign is cleared or flipped in several spellings (`fabs`, `(wrap 63 d)`, a
mask; `fneg`, an exclusive or). Every fact reads a form through one reader
(`with-fexact-form`): a LET's variable is the form it names, under that form's
own bindings, and a sign is one form however spelled. A fact the names or a
spelling hid would spell the guest otherwise than its plan and refute a plan
that is right (`isel_fexact`, part 5).

A counterexample is run before it refutes (`refute`). A float operation is a
free function in the question the solver gets, so a model may give one a
value IEEE 754 does not. Both sides are blasted again with the model's inputs
as constants: the graph folds them, each float operation is the core's
primitive (the guest's as its description writes it, no exact case), and each
side comes out a constant. The sides differ there: a refutation, its row with
both values. They agree: the counterexample was the model's. In an hle build
the question is then put to 32 sampled inputs, and one where the sides differ
refutes as well; an lle build runs no sample (the maintainer's rule: sampling
for HLE, and on LLE those cases are `unknown`). With no refutation the answer
is `unknown` with the reason ("the counterexample is the model's: both sides
give V") and which of the two applied, the float applications that had no
pair on the other side counted, never a proof. A host float form fed a value that is not
finite is run twice, with the primitive's value and with another: its result
there is any value, so a difference with either refutes. A question with no
float form has an exact model and is not run. `isel_fexact`, part 6.

### MIPS → MIPS (`mips.lisp`, `pair.lisp`)

The host layer makes tiles from any MIPS model's semantics, so the R5900
is a host of the R3000A without rules: a 32-bit guest register lives in a
64-bit host register as its image (sign-extended, which is what the
R5900's 32-bit instructions write), and the guest expression is rewritten
over images (comparisons, sign extensions and bitwise operations of
images are images). Data exceptions (address errors, overflow) are trap
conditions the plan carries and verification checks; the R3000A's load
delay is left to the guest's step: a load's plan is its value
(`mips.lisp`, `tests/isel/mips.lisp`). `isel_mips` verifies 39 R5900 and 16 R3000A
coverings (every instruction with one GPR result or a store that the
models have), 50 samples each. No MIPS cost model, register map or
recompiler yet.

Next:

* the FPU and VMX: native float with exact flags (exact flags only when read,
  as an FPSCR state edge), xmm operands in the tiles and the emitter;
* mulhw and mulhwu (the high words) and the divisions in the recompiler;
  adde ... subfze and mulhd, mulhdu are native (the emitter's carry pairs
  and MUL's and IMUL's RDX);
* sharing a compare's flags among its SETcc (today one CMP per CR bit).
