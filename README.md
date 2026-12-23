# NIMA-STEP: A RISC-V Coprocessor for Cellular Automata

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL%203.0-blue.svg)](LICENSE)

NIMA-STEP is a RISC-V coprocessor prototype that accelerates one- and
two-dimensional cellular automata through hardware-software co-design.

## Architecture overview

![NIMA-STEP data path](legacy/2025-initial/docs/ca_coprocessor.svg)

The diagram shows the 8x8 variant (64-bit CA register). The 32x32 variant in
`nima-step-1/` uses a 1024-bit CA register and transfers it over a serialized
32-bit external memory bus.

## Repository layout

| Path | Contents |
|---|---|
| [`nima-step-1/`](nima-step-1/) | Current release: canonical 8x8 and 32x32 RTL, self-checking testbenches for both, instruction-set reference, synthesis scripts, FPGA result summaries, and the paper |
| [`legacy/2025-initial/`](legacy/2025-initial/) | The first public version (November 2025), kept for reference |

## Quick start

Requires Icarus Verilog and Yosys.

```bash
cd nima-step-1
./scripts/verify.sh
```

The regression runs 369 checks on the 32x32 variant and 428 on the 8x8
variant against an independent reference model (all 256 1D rules, 2D rules,
population count, pattern search, undo, scratchpad, memory and DMA operations,
randomized memory backpressure, reset during a stalled DMA request) and
asserts that synthesis infers no latches. The instruction set is documented in
[`nima-step-1/docs/ISA.md`](nima-step-1/docs/ISA.md). See [`nima-step-1/README.md`](nima-step-1/README.md) and
[`nima-step-1/CHANGELOG.md`](nima-step-1/CHANGELOG.md) for details.

## Changes since the first public version

- DMA: synchronous BRAM read latency handled correctly, IDLE state sanitized,
  inferred latches removed.
- `CA_FIND` pattern search rewritten as a sequential FSM instead of a large
  combinational loop.
- The 32x32 memory interface serialized to a 32-bit external bus.
- 32x32: a DMA transfer right after `CA_STORE` corrupted its first word; fixed.
- Verification moved from the original cocotb suite to self-checking Verilog
  testbenches for both variants with randomized backpressure.
- [How this release differs from the paper](nima-step-1/README.md#differences-from-the-paper).

## Paper

N. Sahraneshinsamani and S. Barrachina Mir. SCA/HPCAsia 2026 Workshops,
Osaka, Japan, January 2026. DOI:
[10.1145/3784828.3785407](https://doi.org/10.1145/3784828.3785407).
PDF and LaTeX source are in [`nima-step-1/paper/`](nima-step-1/paper/).

## License

GPL-3.0. See [LICENSE](LICENSE).
