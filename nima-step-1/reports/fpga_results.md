# Historical FPGA Baseline

These are the archived pre-refactoring results cited by the paper. Run
`scripts/synth_all.sh` to generate results for the current RTL under
`build/reports/`.

| Configuration | LUTs | FFs | BRAM | Tool-reported Fmax | Result |
| --- | ---: | ---: | ---: | ---: | --- |
| 8x8 ECP5-85K | 4,741 | 1,045 | 2 DP16KD | 81.87 MHz | Routed; missed 150 MHz target |
| 32x32 ECP5-85K | 76,740 | 13,525 | 29 DP16KD | N/A | P&R failed: 2,205 I/O signals vs. 365 pins |

The 32x32 result is synthesis-only and must not be described as a completed
FPGA implementation. Raw logs, netlists, bitstreams, and place-and-route files
are generated artifacts and are intentionally excluded from version control.
