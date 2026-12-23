# NIMA-STEP 1

NIMA-STEP is a RISC-V-style coprocessor prototype for accelerating one- and
two-dimensional cellular automata. This release contains canonical 8x8 and
32x32 RTL variants, a self-checking Verilog testbench, synthesis tooling, and
the associated paper.

## Layout

- `rtl/`: canonical synthesizable Verilog implementations
- `tb/`: self-checking 32x32 regression testbench
- `scripts/verify.sh`: simulation and Yosys latch checks
- `scripts/synth_all.sh`: reproducible Yosys/nextpnr flows
- `reports/`: concise archived result summaries
- `paper/`: publication PDF and LaTeX source

## Verification

Required tools: Icarus Verilog and Yosys.

```bash
./scripts/verify.sh
```

The regression covers register access, CA evolution, population count, pattern
search, scratchpad operations, memory operations, DMA ordering, randomized
memory backpressure, and reset during a stalled DMA request.

## FPGA Builds

The full multi-target flow additionally requires nextpnr and the target-family
packing tools:

```bash
./scripts/synth_all.sh
```

Generated files are written to `build/reports/` and are ignored by Git.

## Memory Interface

Both variants present a **serialized 32-bit memory data bus** to the outside
world. A 1024-bit (32x32) or 64-bit (8x8) grid value is transferred as 32 or 2
beats of 32 bits respectively. The on-chip serializer/deserializer assembles the
narrow external bus into the internal CA registers, so the top-level I/O count
is dominated by the 32-bit data/address bus and the control signals, which fit
comfortably within the ECP5 package pin budget.

A `CA_LOAD`/`CA_STORE` or DMA transfer therefore takes `32 * N_words` external
cycles rather than a single wide cycle; the regression testbench models this
with a behavioral 32-bit memory and randomized backpressure.
