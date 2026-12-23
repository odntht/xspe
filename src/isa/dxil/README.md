# src/isa/dxil: DXIL (DirectX Intermediate Language) shader ISA

Package `ISA.DXIL`. Models Microsoft's DirectX Intermediate Language (`[DXILSPEC]`,
Shader Model 6.0+) and its LLVM 3.7 IR / bitcode primitives (`[LLVM37BC]`),
following `src/isa/spirv/` and `src/isa/cuda/`.

## Files

| File | Role |
|---|---|
| `package.lisp` | `ISA.DXIL` package and exports |
| `gen/ops.lisp` | LLVM 3.7 bitcode constants and DXIL `dx.op.*` opcode tables (`[DXILSPEC]`, `[LLVM37BC]`) |
| `sem.lisp` | `defdxil`, value model, float environment (`*dxil-fenv*`), `dxil-sem-lambda`, `dxil-eval` |
| `int.lisp` | Integer arithmetic, bitwise, LLVM shifts, `ubfe`/`ibfe`/`bfi`, `bfrev`/`countbits`/`firstbit*`, `icmp.*`, `select`, casts |
| `flt.lisp` | IEEE 754 float arithmetic, `fmad`/`fma`, math (`sqrt`/`rsqrt`/`exp`/`log`/`sin`/`cos`), roundings, `fcmp.*` (including `false`/`true`), quad derivatives (`derivx`/`derivy`), conversions |
| `mem.lisp` | Buffer loads/stores (`bufferload`, `bufferstore`), constant buffers (`cbufferloadlegacy`), stage I/O (`loadinput`, `storeoutput`), resource handles (`createhandle`), textures (`sample*`, `textureload`, `texturegather*`, `getdimensions`), `discard`, system values (`threadid`, `groupid`, `threadidingroup`, `flatthreadid`), atomics (`atomic.*`), barriers (`barrier`) |
| `cost.lisp` | `dxil-op-class`, `dxil-op-cost`, `dxil-op-cost-units` on `*cost-gpu*` |
| `emit.lisp` | Static-Lisp LLVM 3.7 bitcode + DXBC container emitter (`dxil-module`, `dxil-emit-*`, `dxil-finish`) |

## Translators and SAT proofs

- `src/isel/dxil.lisp`: DXIL host layer (`:dxil-scalar`, `:dxil-gpu`, `dxil-scalar-float-host`, `dxil-gpu-float-host`, `dxil-emit-plan`)
- `src/isel/grvop.lisp`: DXIL and SPIR-V as guests of grv: each operation covered by grv's kinds, proved by SAT; `src/isel/grvspv.lisp` lowers the graph to SPIR-V, `src/isel/grvdxil.lisp` to DXIL

## `grvdxil.lisp` lowering notes

- Mirrors `src/isel/grvspv.lisp` on top of `src/isel/dxil.lisp` and `src/isa/dxil/emit.lisp`: build-time `:dxil-grv` proves each grv node kind's DXIL plan and two-node fusions (`cmake/grvdxil.lisp` -> `DEFINE-GRVDXIL-PLANS`); run-time `GRVDXIL-COMPILE` runs `GRV-EXPAND-GRAPH` (`+GRVDXIL-EXPAND-SLOT+`), `GRV-DEAD`, `GRV-P-OUTS`, and `GRV-P-FUSE`, pre-creates UAV/CBV handles and alloca slots in entry block 0, and walks each region in node order with single-pass basic-block backpatching.
- Values: `u32` is DXIL `i32`, `bool` is `i1`; `f32` is stored/passed in `*GD-ID*` as an `i32` of its bits (bitcast to/from `float` around DXIL float forms, with quiet-NaN canonicalization `#x7FC00000` in exact float builds).
- Control-flow merges (`gamma`/`theta`) use entry-block `i32` allocas rather than `Phi` instructions so single-pass emission produces valid LLVM 3.7 bitcode without Phi fixups.
- SM 6.0 quad/wave ops: `quad-swap` and `quad-bcast` are restricted to pixel and compute stages (refused with reason `2` elsewhere); `lane-id` (`waveGetLaneIndex`) is allowed everywhere. Relying on `waveGetLaneIndex % 4` for pixel-shader quad-lane ordering (used by `FSWZADD` lowering) works on current drivers, though quad-lane ordering is only formally guaranteed for compute shaders in the DXIL spec.

## Tests (`tests/isa/dxil`, `tests/isel`)

- `dxil_sem`: opcode tables, semantics, scalar/vector evaluation, cost model
- `dxil_emit` / `dxil_emit_val`: static-Lisp bitcode + DXBC container emission, validated with `dxil.dll` / `dxc.exe`
- `isel_spvdxil` / `isel_spvdxil_val`: SPIR-V -> grv plans, each proved by SAT, and the graph's DXBC/DXIL container (`src/isel/grvdxil.lisp`), validated
- `isel_dxilspv` / `isel_dxilspv_val`: DXIL -> grv plans, each proved by SAT, and the graph's SPIR-V module, validated
