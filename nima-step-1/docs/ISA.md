# NIMA-STEP instruction set

All instructions use the RISC-V R-type format with the `custom-0` major
opcode (`0x0B`):

```
 31      25 24  20 19  15 14  12 11   7 6      0
+----------+------+------+------+------+--------+
|  funct7  | rs2  | rs1  |funct3|  rd  | 0x0B   |
+----------+------+------+------+------+--------+
```

The core decodes the instruction and drives `enable`, `funct3`, `funct7`,
`rs1_data` and `rs2_data` into the coprocessor, then stalls until `ready`.
`rd_data` is valid in the cycle `ready` is high. The `imm` port is unused.

Both variants share one encoding. They differ only in the CAR width
(64 bits for 8x8, 1024 bits for 32x32) and therefore in the number of 32-bit
chunks (2 or 32) and in the search range of `ca.find`.

## Instructions

| Mnemonic | funct3 | funct7 | Operands | Effect | `rd` |
| --- | :---: | :---: | --- | --- | --- |
| `ca.load` | 000 | 0x00 | rs1 = byte address | CAR ← mem[rs1] | 0 |
| `ca.dma.ld` | 000 | 0x01 | rs1 = address, rs2 = count (≤ 256) | scratchpad[0..count-1] ← mem | 0, or `0xFFFFFFFF` if count > 256 |
| `ca.store` | 001 | 0x00 | rs1 = byte address | mem[rs1] ← CAR | 0 |
| `ca.dma.st` | 001 | 0x01 | rs1 = address, rs2 = count (≤ 256) | mem ← scratchpad[0..count-1] | 0, or `0xFFFFFFFF` if count > 256 |
| `ca.get` | 010 | 0x00 | rs2 = chunk index | rd ← CAR chunk[rs2] | chunk |
| `ca.sp.load` | 010 | 0x04 | rs1[7:0] = slot | CAR ← scratchpad[slot] | unchanged |
| `ca.set` | 011 | 0x00 | rs1 = data, rs2 = chunk index | CAR chunk[rs2] ← rs1 | unchanged |
| `ca.init` | 011 | 0x02 | rs1 = data | CAR ← {0, rs1}; history cleared | unchanged |
| `ca.sp.store` | 011 | 0x04 | rs1[7:0] = slot | scratchpad[slot] ← CAR | unchanged |
| `ca.step` | 100 | 0x00 | rs1[7:0] = Wolfram rule, rs2[15:0] = steps | apply the 1D rule `steps` times | unchanged |
| `ca.rule.2d` | 100 | 0x08 | rs1[8:0] = birth mask, rs1[17:9] = survival mask | set the 2D totalistic rule | rs1[17:0] |
| `ca.find` | 101 | 0x00 | rs1 = 32-bit pattern | first bit position `k` with CAR[k+31:k] = rs1 | `k`, or `0xFFFFFFFF` |
| `ca.count` | 110 | 0x00 | none | population count of CAR | count |
| `ca.life` | 111 | 0x00 | rs2[15:0] = generations | apply the 2D rule `generations` times | unchanged |
| `ca.undo` | 111 | 0x01 | none | CAR ← previous history entry (no-op if empty) | unchanged |

Chunk `i` is CAR[32i+31:32i]. The 8x8 variant uses rs2[0], the 32x32
variant rs2[4:0].

### Funct7 bits

| Bit | Meaning | Used by |
| :---: | --- | --- |
| 0 | DMA variant / undo | `ca.dma.ld`, `ca.dma.st`, `ca.undo` |
| 1 | init (clear CAR and history) | `ca.init` |
| 2 | scratchpad ↔ CAR transfer | `ca.sp.load`, `ca.sp.store` |
| 3 | set 2D rule | `ca.rule.2d` |

### Grid layout and boundaries

- 1D: the CAR is a ring. Cell `i` sees `{CAR[i-1], CAR[i], CAR[i+1]}`
  (indices mod 64 or 1024) and becomes `rule[{left, center, right}]`.
- 2D: cell (x, y) is bit `y*W + x` with W = 8 or 32. The grid is a torus.
  A cell is born if `birth[n]` and survives if `survival[n]`, where `n` is
  the number of live neighbours (Moore neighbourhood). Reset loads Conway's
  B3/S23: `birth = 0x008`, `survival = 0x00C`, i.e. `rs1 = 0x1808`.
- `ca.find` searches positions 0..32 (8x8) or 0..992 (32x32), lowest first.

### History

`ca.step` and `ca.life` with a non-zero count push the current CAR into an
8-entry circular history before evolving. `ca.undo` pops one entry.
`ca.init` empties the history. A count of zero changes nothing.

## Memory interface

| Variant | Data bus | Words per `ca.load`/`ca.store` | Address step per DMA word |
| --- | --- | --- | --- |
| 8x8 | 64 bits | 1 transfer | 8 bytes |
| 32x32 | 32 bits, serialized | 32 beats | 128 bytes (4 bytes per beat) |

`mem_re`/`mem_we` are level requests. The coprocessor holds address, data and
the request stable until it sees `mem_ready` high, and drops or advances the
request on the following clock edge. A memory slave must therefore not treat
the cycle in which it drives `mem_ready` as the start of a new request.

## Latency

Cycles from the clock edge that samples `enable` to `ready`, measured in
simulation of the 8x8 variant (no memory wait states; the 32x32 FSM is the same):

| Instruction | Cycles |
| --- | --- |
| `ca.get`, `ca.set`, `ca.init`, `ca.count`, `ca.rule.2d`, `ca.undo`, `ca.sp.store` | 1 |
| `ca.sp.load` | 3 |
| `ca.step`, `ca.life` with count n > 0 | n + 1 |
| `ca.find`, match at position k | k + 2 |
| `ca.find`, no match | 34 (8x8), 994 (32x32) |
| `ca.load`, `ca.store` | 8x8: one memory transaction; 32x32: 32 beats |
| `ca.dma.ld`, `ca.dma.st` | count × (one transaction or 32 beats) plus scratchpad latency |

Assembler macros for these encodings are in [`sw/nima_step.h`](../sw/nima_step.h).
