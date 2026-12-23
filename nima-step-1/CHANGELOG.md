# Changelog

## v1.0.4-verification

- Documentation: `docs/ISA.md` (encodings, operands, memory handshake,
  measured latencies), `sw/nima_step.h` (assembler macros matching the RTL;
  the legacy `ca_instructions.h` macros do not), a paper-vs-release section in
  the README, and current Yosys numbers in `reports/fpga_results.md`.
- Lint: both RTL files are clean under `verilator -Wall` (except file/module
  name and unused documentation parameters). FSM state constants widened to
  4 bits, explicit zero-extension in adders and shifts, unused
  `pattern_index`, `get_upper` and `DMA_STORE` removed. No behaviour change.
- CI: GitHub Actions runs `scripts/verify.sh` (simulation, latch check, lint).
- Fixed (32x32): a DMA transfer started right after `CA_STORE` began at beat
  31 instead of beat 0, because `CA_STORE` left the beat counter at 31 and
  the DMA entry path did not reset it. The first scratchpad word of the
  transfer was corrupted. `mem_beat` is now cleared when a DMA starts and when
  `CA_STORE` completes.
- New 8x8 testbench (`tb/ca_coprocessor_8x8_tb.v`, 428 checks). The 8x8
  variant had no simulation coverage before.
- 32x32 testbench extended from 46 to 369 checks: all 256 elementary rules,
  Conway and random programmable 2D rules, popcount and pattern search on
  random states (including the last position), 8-level undo, zero-step
  `CA_STEP`, a full 32-beat `CA_LOAD`/`CA_STORE`, DMA load round trip and the
  DMA length bound. Results are compared against a reference model written
  independently in the testbench.
- Memory models in both testbenches no longer treat the cycle in which
  `mem_ready` is high as a new request (the DUT drops the request on the
  following edge).
- `scripts/verify.sh` runs both testbenches and now fails if any check fails;
  before, it reported success as long as the simulation finished.

## v1.0.3-mem-serialized

- Resolved Review Issue #3 (physical realizability): the 32x32 coprocessor no
  longer exposes a 1024-bit memory bus. The top-level `mem_wdata`/`mem_rdata`
  ports are now 32 bits, dropping the external I/O count from ~2,205 signals to
  well within the ECP5 package pin budget.
- Added an on-chip serializer/deserializer: a 1024-bit value is transferred as
  32 beats of 32 bits. `mem_assemble` rebuilds an incoming word from the read
  beats; `ser_buf` stages an outgoing word that is shifted out one beat at a
  time. `mem_beat` counts the beats.
- Added FSM states `MEM_LOAD`, `MEM_LOAD_DONE`, `MEM_STORE`, `DMA_LOAD_DONE`,
  and `DMA_STORE` to perform the Data Assembly phase. The FSM only commits a
  fully assembled 1024-bit word to `CAR` or the scratchpad after all 32 beats
  complete, so execution never starts from a partially assembled grid.
- `CA_LOAD`/`CA_STORE` and the DMA load/store paths all use the serialized
  handshake; control signals (enable, ready, rule config) are unchanged.
- Updated the testbench to a behavioral 32-bit memory model with randomized
  backpressure and a concurrent stability monitor; DMA contents are verified by
  read-back rather than by inspecting a wide `mem_wdata`.

## v1.0.2-pattern-search-seq

- Refactored `CA_FIND` pattern search from a combinational
  `always @(*)` loop into a sequential FSM state (`PATTERN_SEARCH_RUN`).
- The new datapath uses a single 32-bit comparator, one latched
  `search_pattern`, one `search_shift` shift register, and one
  `search_index` position counter instead of a 1024-bit replicated
  `shifted_car` and an integer loop.
- Widened the FSM `state` register from 3 to 4 bits in both the 32x32
  and 8x8 variants because all eight original 3-bit encodings were
  already occupied.
- `CA_FIND` is now multi-cycle: it returns `ready` after up to 993
  (32x32) or 33 (8x8) shift steps. The testbench's `wait_ready` already
  tolerates the longer latency.

## v1.0.1-dma-fixed

- Fixed DMA stores from the synchronous scratchpad by adding an explicit
  `DMA_WAIT_READ` state between BRAM address issue and data consumption.
- Held `mem_we`, `mem_addr`, and `mem_wdata` stable until `mem_ready`, including
  randomized memory backpressure.
- Cleared `dma_req_pending` and `dma_sp_valid` during reset and in `IDLE` so a
  new command always starts from a sanitized DMA state.
- Added reset-during-backpressure and sequential DMA ordering regressions.
- Removed the inferred combinational latch in pattern-search temporary logic by
  assigning `shifted_car` on every path.
- Organized the project as a clean, reproducible release without generated
  netlists, waveforms, binaries, or raw tool logs.
