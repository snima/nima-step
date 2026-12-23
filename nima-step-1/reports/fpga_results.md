# FPGA results

## Current RTL (this release)

Yosys `synth_ecp5` on the RTL in `rtl/`, run on 2026-12-23. These are
synthesis numbers only. Place and route was **not** run for this release, so
there is no Fmax for the current RTL.

| Configuration | LUT4 | FF | DP16KD | Top-level port bits |
| --- | ---: | ---: | ---: | ---: |
| 8x8 | 5,662 | 1,148 | 2 | 285 |
| 32x32 | 64,914 | 15,653 | 29 | 221 |

Port bits include `clk`, `rst_n`, the CPU interface (including the unused
12-bit `imm`) and the memory interface. In a real system the coprocessor sits
next to the core on chip, so these are not FPGA package pins; the column only
shows that the 32x32 interface is no longer 2,205 bits wide. The ECP5-85K has
84K LUTs, so the 32x32 variant uses about 77% of the LUTs.

To reproduce:

```bash
yosys -p "read_verilog rtl/ca_coprocessor_8x8.v; synth_ecp5 -top ca_coprocessor_8x8; stat"
yosys -p "read_verilog rtl/ca_coprocessor_32x32.v; synth_ecp5 -top ca_coprocessor; stat"
```

`scripts/synth_all.sh` runs the full multi-target flow, including nextpnr,
and writes to `build/reports/`.

## Results reported in the paper (January 2026 RTL)

| Configuration | LUTs | FFs | BRAM | Fmax | Result |
| --- | ---: | ---: | ---: | ---: | --- |
| 8x8 ECP5-85K | 4,741 | 1,045 | 2 DP16KD | 81.87 MHz | Routed; missed 150 MHz target |
| 32x32 ECP5-85K | 76,740 | 13,525 | 29 DP16KD | N/A | P&R failed: 2,205 I/O signals vs. 365 pins |

The differences come from the fixes listed in `CHANGELOG.md`: the 8x8 grows
because pattern search became a sequential FSM with a wider state register and
because of the DMA handshake fixes; the 32x32 shrinks in LUTs because the
1024-bit replicated pattern-search logic was removed, and grows in FFs because
of the serializer buffers. The 81.87 MHz figure applies to the paper's RTL,
not to this release.

Raw logs, netlists, bitstreams and place-and-route files are generated and are
not kept in version control.
