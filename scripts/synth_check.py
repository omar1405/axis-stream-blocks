#!/usr/bin/env python3
"""Open-source synthesis check with Yosys (synth_xilinx, UltraScale+).

    python scripts/synth_check.py            # RAM inference checks
    python scripts/synth_check.py --ppa      # elaborate every line of ppa/configs.txt
    python scripts/synth_check.py --all      # both

The RAM checks confirm that the memories map to block RAM (RAMB18E2/RAMB36E2)
when they are deep and to LUT RAM (RAM32M and friends) when they are shallow.
The numbers are a sanity check only; the README table comes from the FPGA tools.
Needs yosys on PATH. Exits non-zero when an expectation fails.
"""
import argparse
import concurrent.futures as cf
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
BUILD = ROOT / "build" / "synth"

# (name, top, parameters, expectation): "bram", "lutram" or "none" (no check)
RAM_CHECKS = [
    ("ram_sdp_32x1024", "ram_sdp", {"DATA_W": 32, "ADDR_W": 10}, "bram"),
    ("ram_sdp_32x1024_outreg", "ram_sdp", {"DATA_W": 32, "ADDR_W": 10, "OUT_REG": 1}, "bram"),
    ("ram_sdp_36x1024_be9", "ram_sdp", {"DATA_W": 36, "ADDR_W": 10, "BYTE_W": 9}, "bram"),
    ("ram_sdp_32x1024_newdata", "ram_sdp", {"DATA_W": 32, "ADDR_W": 10, "RDW_MODE": 1}, "bram"),
    ("ram_sdp_32x16", "ram_sdp", {"DATA_W": 32, "ADDR_W": 4}, "lutram"),
    ("ram_sdp_8x32_we1", "ram_sdp", {"DATA_W": 8, "ADDR_W": 5, "BYTE_W": 8}, "lutram"),
    ("ram_sdp_32x16_block", "ram_sdp", {"DATA_W": 32, "ADDR_W": 4, "RAM_STYLE": '"block"'}, "bram"),
    ("ram_sdp_16x256_dist", "ram_sdp", {"DATA_W": 16, "ADDR_W": 8, "BYTE_W": 16,
                                        "RAM_STYLE": '"distributed"'}, "lutram"),
    ("ram_tdp_36x1024_rf", "ram_tdp", {"DATA_W": 36, "ADDR_W": 10, "BYTE_W": 9, "RDW_MODE": 0}, "bram"),
    ("ram_tdp_36x1024_wf", "ram_tdp", {"DATA_W": 36, "ADDR_W": 10, "BYTE_W": 9, "RDW_MODE": 1}, "bram"),
    ("ram_tdp_36x1024_nc_outreg", "ram_tdp", {"DATA_W": 36, "ADDR_W": 10, "BYTE_W": 9, "RDW_MODE": 2,
                                              "OUT_REG": 1}, "bram"),
    ("ram_tdp_32x16", "ram_tdp", {"DATA_W": 32, "ADDR_W": 4}, "bram"),
    ("axis_fifo_8x16", "axis_fifo", {"DATA_W": 8, "DEPTH": 16}, "lutram"),
    ("axis_fifo_64x512", "axis_fifo", {"DATA_W": 64, "DEPTH": 512, "OUT_REG": 1}, "bram"),
    ("axis_fifo_64x4096", "axis_fifo", {"DATA_W": 64, "DEPTH": 4096, "OUT_REG": 1}, "bram"),
    ("axis_async_fifo_8x16", "axis_async_fifo", {"DATA_W": 8, "DEPTH": 16}, "lutram"),
    ("axis_async_fifo_32x512", "axis_async_fifo", {"DATA_W": 32, "DEPTH": 512, "OUT_REG": 1}, "bram"),
]


def rtl_files():
    files = []
    for line in (ROOT / "ppa" / "files.txt").read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            files.append(line)
    return files


def ppa_configs():
    out = []
    for line in (ROOT / "ppa" / "configs.txt").read_text().splitlines():
        parts = line.split()
        if not parts or parts[0].startswith("#"):
            continue
        params = {}
        if len(parts) > 3 and parts[3] != "-":
            for kv in parts[3].split(","):
                k, v = kv.split("=")
                params[k] = v
        out.append((parts[0], parts[1], params, "none"))
    return out


def synth(job):
    name, top, params, expect = job
    BUILD.mkdir(parents=True, exist_ok=True)
    stat = BUILD / f"{name}.stat"
    chp = " ".join(f"-set {k} {v}" for k, v in params.items())
    script = f"read_verilog {' '.join(rtl_files())}; "
    if chp:
        script += f"chparam {chp} {top}; "
    script += f"synth_xilinx -family xcup -top {top}; tee -o {stat.as_posix()} stat"
    r = subprocess.run(["yosys", "-q", "-p", script], cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        return name, False, "yosys failed: " + (r.stderr or r.stdout)[-400:]
    cells = {}
    for m in re.finditer(r"^\s+(\d+)\s+([A-Z][A-Z0-9_]+)\s*$", stat.read_text(), re.M):
        cells[m.group(2)] = int(m.group(1))
    bram = sum(v for k, v in cells.items() if k.startswith("RAMB"))
    lutram = sum(v for k, v in cells.items() if re.match(r"RAM\d+(M|X|E)", k))
    dsp = sum(v for k, v in cells.items() if k.startswith("DSP"))
    ff = sum(v for k, v in cells.items() if k.startswith("FD"))
    lut = sum(v for k, v in cells.items() if re.match(r"LUT\d", k))
    ok = {"bram": bram > 0 and lutram == 0, "lutram": lutram > 0 and bram == 0, "none": True}[expect]
    info = f"LUT {lut:5d}  FF {ff:5d}  LUTRAM {lutram:4d}  RAMB {bram:2d}  DSP {dsp}"
    return name, ok, info + ("" if expect == "none" else f"  (expect {expect})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ppa", action="store_true", help="elaborate the PPA configurations")
    ap.add_argument("--all", action="store_true", help="RAM checks and PPA configurations")
    ap.add_argument("-j", type=int, default=4, help="parallel Yosys runs")
    a = ap.parse_args()
    jobs = []
    if not a.ppa or a.all:
        jobs += RAM_CHECKS
    if a.ppa or a.all:
        jobs += ppa_configs()
    bad = 0
    with cf.ThreadPoolExecutor(max_workers=a.j) as ex:
        for name, ok, info in ex.map(synth, jobs):
            print(f"[{'PASS' if ok else 'FAIL'}] {name:28s} {info}")
            bad += not ok
    print(f"{len(jobs) - bad}/{len(jobs)} synthesis checks passed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
