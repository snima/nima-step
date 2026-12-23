# NIMA-STEP 1

NIMA-STEP is a RISC-V-style coprocessor prototype for accelerating one- and
two-dimensional cellular automata. This release contains canonical 8x8 and
32x32 RTL variants, self-checking testbenches for both, synthesis tooling, the
instruction-set reference and the associated paper.

## Layout

- `rtl/`: canonical synthesizable Verilog implementations
- `tb/`: self-checking testbenches (`ca_coprocessor_tb.v` for 32x32,
  `ca_coprocessor_8x8_tb.v` for 8x8)
- `docs/ISA.md`: instruction encodings, operands, memory protocol, latency
- `sw/nima_step.h`: GNU assembler macros for the custom instructions
- `scripts/verify.sh`: simulation and Yosys latch checks
- `scripts/synth_all.sh`: reproducible Yosys/nextpnr flows
- `reports/`: concise archived result summaries
- `paper/`: publication PDF and LaTeX source

## Verification

Required tools: Icarus Verilog and Yosys.

```bash
./scripts/verify.sh
```

The script runs both testbenches (369 checks for 32x32, 428 for 8x8) and fails
if any check fails or if Yosys infers a latch. Results are compared against a
reference model written independently in each testbench. Coverage: all 256
elementary rules, Conway and random programmable 2D rules, population count
and pattern search on random states, 8-level undo, scratchpad slots,
`CA_LOAD`/`CA_STORE`, DMA load and store round trips, the DMA length bound,
randomized memory backpressure, bus stability during stores, and reset during
a stalled DMA request.

## FPGA Builds

The full multi-target flow additionally requires nextpnr and the target-family
packing tools:

```bash
./scripts/synth_all.sh
```

Generated files are written to `build/reports/` and are ignored by Git.

## Memory Interface

- **32x32:** a serialized 32-bit data bus. A 1024-bit grid value moves as 32
  beats of 32 bits. An on-chip serializer/deserializer assembles the beats, and
  a word is committed to the CAR or scratchpad only after all 32 beats arrive.
  The top level has 221 port bits instead of the 2,205 of the paper's design.
- **8x8:** a 64-bit data bus. A grid value moves in one transfer.

Requests are level signals held stable until `mem_ready`; see
[`docs/ISA.md`](docs/ISA.md#memory-interface) for the exact handshake.

## Differences from the paper

The paper (SCA/HPCAsia 2026 Workshops, DOI 10.1145/3784828.3785407) describes
the January 2026 RTL. This release fixes several problems found afterwards.
The instruction encodings in the paper's instruction table are unchanged.

| Topic | Paper | This release |
| --- | --- | --- |
| 32x32 memory bus | 1024 bits wide; P&R failed on pin count | 32-bit serialized bus, 221 port bits |
| `ca.find` | combinational, 2 cycles | sequential, k + 2 cycles for a match at bit k (34 / 994 when not found) |
| DMA store | read the scratchpad in the same cycle as the address | waits one cycle for the synchronous BRAM read |
| Memory handshake | address/data could change before `mem_ready` | held stable until `mem_ready` |
| DMA after `CA_STORE` (32x32) | n/a | fixed: the first DMA word started at beat 31 (found by the new tests) |
| FPGA numbers | 8x8: 4,741 LUTs at 81.87 MHz | 8x8: 5,662 LUT4, no P&R run yet; see [`reports/fpga_results.md`](reports/fpga_results.md) |

The 81.87 MHz and 5.24 × 10⁹ cell updates/s figures belong to the paper's RTL
and have not been re-measured for this release.
