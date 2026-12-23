#!/usr/bin/env bash
set -u -o pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
REPORT_DIR="${BUILD_DIR}/reports"

mkdir -p "${REPORT_DIR}"

# name:top:source
DESIGNS=(
    "ca_coprocessor_8x8:ca_coprocessor_8x8:${ROOT_DIR}/rtl/ca_coprocessor_8x8.v"
    "ca_coprocessor_32x32:ca_coprocessor:${ROOT_DIR}/rtl/ca_coprocessor_32x32.v"
)

# FPGA targets: family:device:package
TARGETS=(
    "ice40:hx1k:tq144"
    "ice40:hx8k:ct256"
    "ice40:up5k:sg48"
    "ecp5:25k:CABGA381"
    "ecp5:45k:CABGA554"
    "ecp5:85k:CABGA756"
)

# Verify design files exist.
for design_spec in "${DESIGNS[@]}"; do
    IFS=':' read -r design top source <<< "${design_spec}"
    if [ ! -f "${source}" ]; then
        echo "ERROR: ${source} not found"
        exit 1
    fi
done

# Synthesize each design
for design_spec in "${DESIGNS[@]}"; do
    IFS=':' read -r design top source <<< "${design_spec}"
    echo ""
    echo "=========================================="
    echo "Processing: ${design}.v"
    echo "=========================================="
    
    for target in "${TARGETS[@]}"; do
        IFS=':' read -r family device package <<< "$target"
        
        OUTPUT_NAME="${design}_${device}"
        echo ""
        echo "--- Synthesizing ${design} for ${family} ${device} ---"
        
        if [ "$family" == "ice40" ]; then
            # ICE40 synthesis
            yosys -p "
                read_verilog ${source};
                hierarchy -top ${top};
                synth_ice40 -top ${top} -json ${REPORT_DIR}/${OUTPUT_NAME}.json;
                stat
            " 2>&1 | tee "${REPORT_DIR}/${OUTPUT_NAME}_synth.log"
            
            # Check if synthesis succeeded
            if [ ! -f "${REPORT_DIR}/${OUTPUT_NAME}.json" ]; then
                echo "Synthesis failed for ${OUTPUT_NAME}"
                continue
            fi
            
            echo "Synthesis succeeded for ${OUTPUT_NAME}"
            
            # Place and route
            nextpnr-ice40 \
                --${device} \
                --package ${package} \
                --json "${REPORT_DIR}/${OUTPUT_NAME}.json" \
                --asc "${REPORT_DIR}/${OUTPUT_NAME}.asc" \
                --freq 100 \
                2>&1 | tee "${REPORT_DIR}/${OUTPUT_NAME}_pnr.log"
            
            PNR_STATUS=$?
            
            if [ $PNR_STATUS -eq 0 ] && [ -f "${REPORT_DIR}/${OUTPUT_NAME}.asc" ]; then
                echo "P&R succeeded for ${OUTPUT_NAME}"
                
                # Timing analysis
                icetime -d "${device}" -mtr "${REPORT_DIR}/${OUTPUT_NAME}_timing.rpt" "${REPORT_DIR}/${OUTPUT_NAME}.asc" 2>&1 | tee -a "${REPORT_DIR}/${OUTPUT_NAME}_pnr.log"
                
                # Generate bitstream
                icepack "${REPORT_DIR}/${OUTPUT_NAME}.asc" "${REPORT_DIR}/${OUTPUT_NAME}.bin"
            else
                echo "P&R failed for ${OUTPUT_NAME}"
            fi
            
        elif [ "$family" == "ecp5" ]; then
            # ECP5 synthesis
            yosys -p "
                read_verilog ${source};
                hierarchy -top ${top};
                synth_ecp5 -top ${top} -json ${REPORT_DIR}/${OUTPUT_NAME}.json;
                stat
            " 2>&1 | tee "${REPORT_DIR}/${OUTPUT_NAME}_synth.log"
            
            # Check if synthesis succeeded
            if [ ! -f "${REPORT_DIR}/${OUTPUT_NAME}.json" ]; then
                echo "Synthesis failed for ${OUTPUT_NAME}"
                continue
            fi
            
            echo "Synthesis succeeded for ${OUTPUT_NAME}"
            
            # Place and route
            nextpnr-ecp5 \
                --${device} \
                --package ${package} \
                --json "${REPORT_DIR}/${OUTPUT_NAME}.json" \
                --textcfg "${REPORT_DIR}/${OUTPUT_NAME}.config" \
                --freq 150 \
                2>&1 | tee "${REPORT_DIR}/${OUTPUT_NAME}_pnr.log"
            
            PNR_STATUS=$?
            
            if [ $PNR_STATUS -eq 0 ] && [ -f "${REPORT_DIR}/${OUTPUT_NAME}.config" ]; then
                echo "P&R succeeded for ${OUTPUT_NAME}"
                
                # Generate bitstream
                ecppack "${REPORT_DIR}/${OUTPUT_NAME}.config" "${REPORT_DIR}/${OUTPUT_NAME}.bit" 2>&1
            else
                echo "P&R failed for ${OUTPUT_NAME}"
            fi
        fi
    done
done

echo ""
echo "=========================================="
echo "Synthesis Complete - Extracting Results"
echo "=========================================="

# Run results extraction script if it exists
python3 "${ROOT_DIR}/scripts/extract_results.py" "${REPORT_DIR}"

echo ""
echo "Done. Generated artifacts are in ${REPORT_DIR}"
echo "=========================================="

# Generate summary
echo ""
echo "Summary of generated files:"
echo "Summary: ${REPORT_DIR}/fpga_results.md"
