#!/usr/bin/env python3
"""
Extract FPGA synthesis results for 8x8 and 32x32 CA coprocessors
"""

import re
import json
import sys
from pathlib import Path
from dataclasses import dataclass, asdict
from typing import Optional, Dict, List

@dataclass
class FPGAResult:
    design: str
    device: str
    family: str
    luts: Optional[int] = None
    ffs: Optional[int] = None
    bram: Optional[int] = None
    bram_kb: Optional[int] = None
    carry: Optional[int] = None
    fmax_mhz: Optional[float] = None
    status: str = "unknown"

def parse_ice40_synth(log_file: Path) -> Dict:
    """Parse iCE40 synthesis log for resource usage"""
    if not log_file.exists():
        return {}
    
    content = log_file.read_text()
    result = {}
    
    # Count all flip-flop types
    ff_total = 0
    ff_patterns = [
        r'SB_DFF\s+(\d+)',
        r'SB_DFFE\s+(\d+)',
        r'SB_DFFER\s+(\d+)',
        r'SB_DFFES\s+(\d+)',
        r'SB_DFFR\s+(\d+)',
        r'SB_DFFS\s+(\d+)',
        r'SB_DFFSR\s+(\d+)',
        r'SB_DFFSS\s+(\d+)',
        r'SB_DFFN\s+(\d+)',
        r'SB_DFFNE\s+(\d+)',
    ]
    
    for pattern in ff_patterns:
        matches = re.findall(pattern, content)
        for m in matches:
            ff_total += int(m)
    
    if ff_total > 0:
        result['ffs'] = ff_total
    
    # LUT4s
    if m := re.search(r'SB_LUT4\s+(\d+)', content):
        result['luts'] = int(m.group(1))
    
    # BRAM blocks (4K each for iCE40)
    if m := re.search(r'SB_RAM40_4K\s+(\d+)', content):
        bram_count = int(m.group(1))
        result['bram'] = bram_count
        result['bram_kb'] = bram_count * 4  # Each block is 4 Kbit
    
    # Carry chains
    if m := re.search(r'SB_CARRY\s+(\d+)', content):
        result['carry'] = int(m.group(1))
    
    return result

def parse_ecp5_synth(log_file: Path) -> Dict:
    """Parse ECP5 synthesis log for resource usage"""
    if not log_file.exists():
        return {}
    
    content = log_file.read_text()
    result = {}
    
    # LUTs (TRELLIS_COMB or LUT4)
    if m := re.search(r'(?:TRELLIS_COMB|LUT4)\s+(\d+)', content):
        result['luts'] = int(m.group(1))
    
    # Flip-flops
    if m := re.search(r'TRELLIS_FF\s+(\d+)', content):
        result['ffs'] = int(m.group(1))
    
    # BRAM (DP16KD blocks, 16K each)
    if m := re.search(r'DP16KD\s+(\d+)', content):
        bram_count = int(m.group(1))
        result['bram'] = bram_count
        result['bram_kb'] = bram_count * 16  # Each block is 16 Kbit
    
    # Carry logic (CCU2C)
    if m := re.search(r'CCU2C\s+(\d+)', content):
        result['carry'] = int(m.group(1))
    
    return result

def parse_ice40_timing(rpt_file: Path) -> Optional[float]:
    """Parse iCE40 timing report for Fmax"""
    if not rpt_file.exists():
        return None
    
    content = rpt_file.read_text()
    
    # icetime format: "Total path delay: X.XX ns (Y.YY MHz)"
    if m := re.search(r'Max.*?frequency.*?for.*?:(.*?)([\d.]+)\s*MHz', content, re.IGNORECASE):
        return float(m.group(2))
    
    # Alternative format
    if m := re.search(r'([\d.]+)\s*MHz', content):
        return float(m.group(1))
    
    return None

def parse_ecp5_timing(pnr_file: Path) -> Optional[float]:
    """Parse ECP5 P&R log for Fmax"""
    if not pnr_file.exists():
        return None
    
    content = pnr_file.read_text()
    
    # nextpnr-ecp5 format: "Max frequency for clock 'clk': X.XX MHz"
    if m := re.search(r'Max.*?frequency.*?:(.*?)([\d.]+)\s*MHz', content, re.IGNORECASE):
        return float(m.group(2))
    
    return None

def check_pnr_status(pnr_file: Path) -> str:
    """Check if P&R succeeded"""
    if not pnr_file.exists():
        return "no_pnr"
    
    content = pnr_file.read_text()
    
    if re.search(r'ERROR|FAILED|unroutable', content, re.IGNORECASE):
        return "failed"
    
    if re.search(r'routing complete|finished', content, re.IGNORECASE):
        return "success"
    
    return "unknown"

def process_results(reports_dir: Path) -> List[FPGAResult]:
    """Process all synthesis results"""
    results = []
    
    designs = ["ca_coprocessor_8x8", "ca_coprocessor_32x32"]
    targets = {
        'ice40': ['hx1k', 'hx8k', 'up5k'],
        'ecp5': ['25k', '45k', '85k']
    }
    
    for design in designs:
        for family, devices in targets.items():
            for device in devices:
                result = FPGAResult(
                    design=design,
                    device=device.upper(),
                    family=family.upper()
                )
                
                output_name = f"{design}_{device}"
                
                # Parse synthesis log
                synth_log = reports_dir / f"{output_name}_synth.log"
                
                if family == 'ice40':
                    synth_data = parse_ice40_synth(synth_log)
                    timing = parse_ice40_timing(reports_dir / f"{output_name}_timing.rpt")
                else:  # ecp5
                    synth_data = parse_ecp5_synth(synth_log)
                    timing = parse_ecp5_timing(reports_dir / f"{output_name}_pnr.log")
                
                # Update result
                result.luts = synth_data.get('luts')
                result.ffs = synth_data.get('ffs')
                result.bram = synth_data.get('bram')
                result.bram_kb = synth_data.get('bram_kb')
                result.carry = synth_data.get('carry')
                result.fmax_mhz = timing
                
                # Check status
                result.status = check_pnr_status(reports_dir / f"{output_name}_pnr.log")
                
                # Only include if we got some data
                if result.luts is not None:
                    results.append(result)
    
    return results

def print_summary(results: List[FPGAResult]):
    """Print human-readable summary"""
    print("\n" + "="*80)
    print("FPGA SYNTHESIS RESULTS SUMMARY")
    print("="*80)
    
    for design in ["ca_coprocessor_8x8", "ca_coprocessor_32x32"]:
        print(f"\n### {design} ###\n")
        design_results = [r for r in results if r.design == design]
        
        if not design_results:
            print("  No results found")
            continue
        
        print(f"{'Device':<15} {'LUTs':<8} {'FFs':<8} {'BRAM':<8} {'Fmax':>10}  {'Status':<10}")
        print("-" * 70)
        
        for r in design_results:
            luts = f"{r.luts:,}" if r.luts else "N/A"
            ffs = f"{r.ffs:,}" if r.ffs else "N/A"
            bram = f"{r.bram} ({r.bram_kb}K)" if r.bram else "N/A"
            fmax = f"{r.fmax_mhz:.1f} MHz" if r.fmax_mhz else "N/A"
            status = "✅" if r.status == "success" else ("❌" if r.status == "failed" else "⚠️")
            
            device_name = f"{r.family}-{r.device}"
            print(f"{device_name:<15} {luts:<8} {ffs:<8} {bram:<8} {fmax:>10}  {status:<10}")

def generate_latex_table(results: List[FPGAResult], output_file: Path):
    """Generate LaTeX table for paper"""
    
    with open(output_file, 'w') as f:
        # Table 1: 8x8 results
        f.write("% Table 1: 8x8 Coprocessor Results\n")
        f.write("\\begin{table}[htbp]\n")
        f.write("\\centering\n")
        f.write("\\caption{FPGA Implementation Results for 8×8 CA Coprocessor}\n")
        f.write("\\label{tab:fpga_8x8}\n")
        f.write("\\begin{tabular}{lrrrr}\n")
        f.write("\\hline\n")
        f.write("\\textbf{Device} & \\textbf{LUTs} & \\textbf{FFs} & \\textbf{BRAM (KB)} & \\textbf{$f_{max}$ (MHz)} \\\\\n")
        f.write("\\hline\n")
        
        results_8x8 = [r for r in results if r.design == "ca_coprocessor_8x8" and r.luts is not None]
        for r in sorted(results_8x8, key=lambda x: (x.family, x.device)):
            device = f"{r.family}-{r.device}"
            luts = f"{r.luts:,}" if r.luts else "---"
            ffs = f"{r.ffs:,}" if r.ffs else "---"
            bram_kb = f"{r.bram_kb}" if r.bram_kb else "---"
            fmax = f"{r.fmax_mhz:.1f}" if r.fmax_mhz else "---"
            
            f.write(f"{device:<12} & {luts:>6} & {ffs:>6} & {bram_kb:>4} & {fmax:>6} \\\\\n")
        
        f.write("\\hline\n")
        f.write("\\end{tabular}\n")
        f.write("\\end{table}\n\n")
        
        # Table 2: 32x32 results
        f.write("% Table 2: 32x32 Coprocessor Results\n")
        f.write("\\begin{table}[htbp]\n")
        f.write("\\centering\n")
        f.write("\\caption{FPGA Implementation Results for 32×32 CA Coprocessor}\n")
        f.write("\\label{tab:fpga_32x32}\n")
        f.write("\\begin{tabular}{lrrrr}\n")
        f.write("\\hline\n")
        f.write("\\textbf{Device} & \\textbf{LUTs} & \\textbf{FFs} & \\textbf{BRAM (KB)} & \\textbf{$f_{max}$ (MHz)} \\\\\n")
        f.write("\\hline\n")
        
        results_32x32 = [r for r in results if r.design == "ca_coprocessor_32x32" and r.luts is not None]
        for r in sorted(results_32x32, key=lambda x: (x.family, x.device)):
            device = f"{r.family}-{r.device}"
            luts = f"{r.luts:,}" if r.luts else "---"
            ffs = f"{r.ffs:,}" if r.ffs else "---"
            bram_kb = f"{r.bram_kb}" if r.bram_kb else "---"
            fmax = f"{r.fmax_mhz:.1f}" if r.fmax_mhz else "---"
            
            f.write(f"{device:<12} & {luts:>6} & {ffs:>6} & {bram_kb:>4} & {fmax:>6} \\\\\n")
        
        f.write("\\hline\n")
        f.write("\\end{tabular}\n")
        f.write("\\end{table}\n\n")
        
        # Combined comparison table
        f.write("% Table 3: Scalability Comparison\n")
        f.write("\\begin{table}[htbp]\n")
        f.write("\\centering\n")
        f.write("\\caption{Resource Scaling: 8×8 vs 32×32 CA Coprocessor}\n")
        f.write("\\label{tab:fpga_scaling}\n")
        f.write("\\begin{tabular}{lrrrr}\n")
        f.write("\\hline\n")
        f.write("\\textbf{Device} & \\textbf{8×8 LUTs} & \\textbf{32×32 LUTs} & \\textbf{Scaling} & \\textbf{32×32 $f_{max}$} \\\\\n")
        f.write("\\hline\n")
        
        # Match devices between 8x8 and 32x32
        devices_8x8 = {f"{r.family}-{r.device}": r for r in results_8x8}
        devices_32x32 = {f"{r.family}-{r.device}": r for r in results_32x32}
        
        for device_name in sorted(devices_8x8.keys()):
            if device_name in devices_32x32:
                r8 = devices_8x8[device_name]
                r32 = devices_32x32[device_name]
                
                luts_8 = r8.luts if r8.luts else 0
                luts_32 = r32.luts if r32.luts else 0
                scaling = f"{luts_32/luts_8:.1f}×" if luts_8 > 0 and luts_32 > 0 else "---"
                fmax_32 = f"{r32.fmax_mhz:.1f}" if r32.fmax_mhz else "---"
                
                f.write(f"{device_name:<12} & {luts_8:>6,} & {luts_32:>6,} & {scaling:>8} & {fmax_32:>6} \\\\\n")
        
        f.write("\\hline\n")
        f.write("\\end{tabular}\n")
        f.write("\\end{table}\n")

def generate_markdown_table(results: List[FPGAResult], output_file: Path):
    """Generate Markdown table"""
    
    with open(output_file, 'w') as f:
        f.write("# FPGA Synthesis Results\n\n")
        
        # 8x8 table
        f.write("## 8×8 CA Coprocessor\n\n")
        f.write("| Device | LUTs | FFs | BRAM (KB) | Fmax (MHz) | Status |\n")
        f.write("|--------|------|-----|-----------|------------|--------|\n")
        
        results_8x8 = [r for r in results if r.design == "ca_coprocessor_8x8" and r.luts is not None]
        for r in sorted(results_8x8, key=lambda x: (x.family, x.device)):
            device = f"{r.family}-{r.device}"
            luts = f"{r.luts:,}" if r.luts else "N/A"
            ffs = f"{r.ffs:,}" if r.ffs else "N/A"
            bram = f"{r.bram_kb}" if r.bram_kb else "N/A"
            fmax = f"{r.fmax_mhz:.1f}" if r.fmax_mhz else "N/A"
            status = "✅" if r.status == "success" else "⚠️"
            
            f.write(f"| {device} | {luts} | {ffs} | {bram} | {fmax} | {status} |\n")
        
        # 32x32 table
        f.write("\n## 32×32 CA Coprocessor\n\n")
        f.write("| Device | LUTs | FFs | BRAM (KB) | Fmax (MHz) | Status |\n")
        f.write("|--------|------|-----|-----------|------------|--------|\n")
        
        results_32x32 = [r for r in results if r.design == "ca_coprocessor_32x32" and r.luts is not None]
        for r in sorted(results_32x32, key=lambda x: (x.family, x.device)):
            device = f"{r.family}-{r.device}"
            luts = f"{r.luts:,}" if r.luts else "N/A"
            ffs = f"{r.ffs:,}" if r.ffs else "N/A"
            bram = f"{r.bram_kb}" if r.bram_kb else "N/A"
            fmax = f"{r.fmax_mhz:.1f}" if r.fmax_mhz else "N/A"
            status = "✅" if r.status == "success" else "⚠️"
            
            f.write(f"| {device} | {luts} | {ffs} | {bram} | {fmax} | {status} |\n")

def main():
    reports_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("build/reports")
    
    if not reports_dir.exists():
        print("❌ ERROR: reports/ directory not found")
        print("   Run synth_all.sh first!")
        return
    
    # Process results
    results = process_results(reports_dir)
    
    if not results:
        print("❌ No results found in reports/ directory")
        return
    
    # Print summary
    print_summary(results)
    
    # Generate tables
    latex_file = reports_dir / "fpga_results.tex"
    markdown_file = reports_dir / "fpga_results.md"
    json_file = reports_dir / "fpga_results.json"
    
    generate_latex_table(results, latex_file)
    generate_markdown_table(results, markdown_file)
    
    # Save JSON for further processing
    with open(json_file, 'w') as f:
        json.dump([asdict(r) for r in results], f, indent=2)
    
    print(f"\n📄 Generated output files:")
    print(f"   - {latex_file} (LaTeX tables for paper)")
    print(f"   - {markdown_file} (Markdown tables)")
    print(f"   - {json_file} (JSON data)")
    print("\n✅ All done!\n")

if __name__ == "__main__":
    main()
