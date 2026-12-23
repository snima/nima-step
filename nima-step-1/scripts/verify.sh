#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build/verify"

mkdir -p "${BUILD_DIR}"

iverilog -g2012 -Wall -s ca_coprocessor_tb \
    -o "${BUILD_DIR}/ca_coprocessor_tb" \
    "${ROOT_DIR}/rtl/ca_coprocessor_32x32.v" \
    "${ROOT_DIR}/tb/ca_coprocessor_tb.v"
vvp "${BUILD_DIR}/ca_coprocessor_tb" | tee "${BUILD_DIR}/tb_32x32.log"

iverilog -g2012 -Wall -s ca_coprocessor_8x8_tb \
    -o "${BUILD_DIR}/ca_coprocessor_8x8_tb" \
    "${ROOT_DIR}/rtl/ca_coprocessor_8x8.v" \
    "${ROOT_DIR}/tb/ca_coprocessor_8x8_tb.v"
vvp "${BUILD_DIR}/ca_coprocessor_8x8_tb" | tee "${BUILD_DIR}/tb_8x8.log"

for log in "${BUILD_DIR}/tb_32x32.log" "${BUILD_DIR}/tb_8x8.log"; do
    if ! grep -q "ALL TESTS PASSED" "${log}"; then
        echo "ERROR: simulation failures in ${log}"
        exit 1
    fi
done

yosys -Q -p "read_verilog ${ROOT_DIR}/rtl/ca_coprocessor_32x32.v; prep -top ca_coprocessor; check" \
    > "${BUILD_DIR}/yosys_32x32_check.log"
yosys -Q -p "read_verilog ${ROOT_DIR}/rtl/ca_coprocessor_8x8.v; prep -top ca_coprocessor_8x8; check" \
    > "${BUILD_DIR}/yosys_8x8_check.log"

if grep -q "Latch inferred" "${BUILD_DIR}/yosys_32x32_check.log" "${BUILD_DIR}/yosys_8x8_check.log"; then
    echo "ERROR: Yosys inferred a latch"
    exit 1
fi

if command -v verilator >/dev/null 2>&1; then
    for f in "${ROOT_DIR}/rtl/ca_coprocessor_32x32.v" "${ROOT_DIR}/rtl/ca_coprocessor_8x8.v"; do
        verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDPARAM "${f}"
    done
    echo "Verilator lint: clean."
else
    echo "Verilator not found: lint skipped."
fi

echo "Verification passed: simulation and zero inferred latches."
