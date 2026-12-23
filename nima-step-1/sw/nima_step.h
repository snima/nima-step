/*
 * NIMA-STEP custom instructions (RISC-V custom-0, opcode 0x0B).
 * Encodings match rtl/ca_coprocessor_32x32.v and rtl/ca_coprocessor_8x8.v.
 * See docs/ISA.md for operand meaning and latency.
 *
 * Use from GNU assembler (.S files) or inline asm, e.g.
 *     ca_set  a0, a1        # CAR chunk[a1] <- a0
 *     ca_step a2, a3        # rule a2, a3 steps
 *     ca_count a0
 */
#ifndef NIMA_STEP_H
#define NIMA_STEP_H

#ifdef __ASSEMBLER__

/* ---- CAR access ---- */
.macro ca_get rd, chunk          /* rd <- CAR chunk[chunk] */
    .insn r 0x0B, 2, 0x00, \rd, x0, \chunk
.endm
.macro ca_set data, chunk        /* CAR chunk[chunk] <- data */
    .insn r 0x0B, 3, 0x00, x0, \data, \chunk
.endm
.macro ca_init data              /* CAR <- {0, data}; clear history */
    .insn r 0x0B, 3, 0x02, x0, \data, x0
.endm

/* ---- Evolution ---- */
.macro ca_step rule, steps       /* 1D: Wolfram rule[7:0], steps[15:0] */
    .insn r 0x0B, 4, 0x00, x0, \rule, \steps
.endm
.macro ca_rule2d rd, mask        /* mask[8:0] = birth, mask[17:9] = survival */
    .insn r 0x0B, 4, 0x08, \rd, \mask, x0
.endm
.macro ca_life gens              /* 2D: generations[15:0] */
    .insn r 0x0B, 7, 0x00, x0, x0, \gens
.endm
.macro ca_undo
    .insn r 0x0B, 7, 0x01, x0, x0, x0
.endm

/* ---- Analysis ---- */
.macro ca_find rd, pattern       /* rd <- lowest bit position, or 0xFFFFFFFF */
    .insn r 0x0B, 5, 0x00, \rd, \pattern, x0
.endm
.macro ca_count rd
    .insn r 0x0B, 6, 0x00, \rd, x0, x0
.endm

/* ---- Memory, DMA, scratchpad ---- */
.macro ca_load addr
    .insn r 0x0B, 0, 0x00, x0, \addr, x0
.endm
.macro ca_store addr
    .insn r 0x0B, 1, 0x00, x0, \addr, x0
.endm
.macro ca_dma_ld rd, addr, count /* rd <- 0, or 0xFFFFFFFF if count > 256 */
    .insn r 0x0B, 0, 0x01, \rd, \addr, \count
.endm
.macro ca_dma_st rd, addr, count
    .insn r 0x0B, 1, 0x01, \rd, \addr, \count
.endm
.macro ca_sp_load slot           /* CAR <- scratchpad[slot[7:0]] */
    .insn r 0x0B, 2, 0x04, x0, \slot, x0
.endm
.macro ca_sp_store slot          /* scratchpad[slot[7:0]] <- CAR */
    .insn r 0x0B, 3, 0x04, x0, \slot, x0
.endm

#endif /* __ASSEMBLER__ */

/* Conway's Life (B3/S23) for ca_rule2d */
#define NIMA_STEP_RULE_CONWAY   0x1808u
/* HighLife (B36/S23) */
#define NIMA_STEP_RULE_HIGHLIFE 0x1848u

#endif /* NIMA_STEP_H */
