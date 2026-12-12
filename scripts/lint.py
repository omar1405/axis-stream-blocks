#!/usr/bin/env python3
"""Lint every block with Verilator (-Wall) over a set of parameter corners.

    python scripts/lint.py

Each block is linted with its default parameters, with corner values (minimum
sizes, non-power-of-two sizes, every mode), and with each configuration listed in
ppa/configs.txt. Exits non-zero on any warning or error.
"""
import os
import pathlib
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
RTL = sorted(str(p.relative_to(ROOT).as_posix()) for p in (ROOT / "rtl").glob("*.v"))

CASES = {
    "bin2gray": [{}, {"W": 1}, {"W": 11}],
    "gray2bin": [{}, {"W": 1}, {"W": 11}],
    "sync_2ff": [{}, {"W": 5, "STAGES": 3, "INIT": 1}],
    "ram_sdp": [{}, {"DATA_W": 1, "ADDR_W": 1, "BYTE_W": 1}, {"DATA_W": 36, "BYTE_W": 9, "OUT_REG": 1},
                {"DATA_W": 16, "ADDR_W": 4, "BYTE_W": 16, "RDW_MODE": 1},
                {"DATA_W": 64, "ADDR_W": 6, "RDW_MODE": 2, "OUT_REG": 1}],
    "ram_tdp": [{}, {"DATA_W": 1, "ADDR_W": 1, "BYTE_W": 1}, {"DATA_W": 36, "BYTE_W": 9, "OUT_REG": 1},
                {"DATA_W": 16, "ADDR_W": 4, "BYTE_W": 16, "RDW_MODE": 1},
                {"DATA_W": 64, "ADDR_W": 6, "RDW_MODE": 2, "OUT_REG": 1}],
    "fifo_fwft_ctrl": [{}, {"OUT_REG": 1}],
    "sync_fifo_ctrl": [{}, {"ADDR_W": 1}, {"ADDR_W": 9, "PACKET_MODE": 1},
                       {"ADDR_W": 2, "ALMOST_FULL_THRESH": 0, "ALMOST_EMPTY_THRESH": 4}],
    "axis_register": [{}, {"DATA_W": 1, "MODE": 0}, {"DATA_W": 64, "MODE": 1}, {"DATA_W": 512, "MODE": 2}],
    "axis_fifo": [{}, {"DATA_W": 1, "DEPTH": 2}, {"DATA_W": 64, "DEPTH": 512, "OUT_REG": 1},
                  {"DATA_W": 5, "DEPTH": 4, "PACKET_MODE": 1, "ALMOST_FULL_THRESH": 0,
                   "ALMOST_EMPTY_THRESH": 4},
                  {"DATA_W": 16, "DEPTH": 1024, "PACKET_MODE": 1, "OUT_REG": 1,
                   "ALMOST_FULL_THRESH": 1024, "ALMOST_EMPTY_THRESH": 0}],
    "axis_async_fifo": [{}, {"DATA_W": 1, "DEPTH": 4}, {"DATA_W": 32, "DEPTH": 512, "OUT_REG": 1},
                        {"DATA_W": 64, "DEPTH": 4096, "OUT_REG": 1, "SYNC_STAGES": 3}],
    "axis_width_converter": [{}, {"S_BYTES": 1, "M_BYTES": 1}, {"S_BYTES": 8, "M_BYTES": 3},
                             {"S_BYTES": 3, "M_BYTES": 8}, {"S_BYTES": 1, "M_BYTES": 8},
                             {"S_BYTES": 8, "M_BYTES": 1}, {"S_BYTES": 5, "M_BYTES": 7, "BYTE_W": 9},
                             {"S_BYTES": 6, "M_BYTES": 4, "BYTE_W": 1}],
    "axis_mux": [{}, {"DATA_W": 1, "PORTS": 2, "REG_MODE": 2}, {"DATA_W": 32, "PORTS": 7}, {"DATA_W": 64, "PORTS": 8, "REG_MODE": 2}],
    "axis_demux": [{}, {"DATA_W": 1, "PORTS": 2, "REG_MODE": 2}, {"DATA_W": 32, "PORTS": 7}, {"DATA_W": 64, "PORTS": 8, "REG_MODE": 2}],
    "axis_arbiter": [{}, {"DATA_W": 1, "PORTS": 2, "REG_MODE": 2}, {"DATA_W": 32, "PORTS": 7}, {"DATA_W": 64, "PORTS": 8, "REG_MODE": 2}],
}


def ppa_cases():
    for line in (ROOT / "ppa" / "configs.txt").read_text().splitlines():
        parts = line.split()
        if not parts or parts[0].startswith("#"):
            continue
        params = {}
        if len(parts) > 3 and parts[3] != "-":
            params = dict(kv.split("=") for kv in parts[3].split(","))
        yield parts[1], params


def find_verilator():
    """(executable, environment). On Windows the `verilator` launcher is a Perl
    script, so call the binary directly and tell it where its files are."""
    env = dict(os.environ)
    exe = shutil.which("verilator")
    if os.name == "nt":
        exe = shutil.which("verilator_bin") or exe
        if exe and "VERILATOR_ROOT" not in env:
            env["VERILATOR_ROOT"] = str(pathlib.Path(exe).resolve().parents[1] / "share" / "verilator")
    if not exe:
        sys.exit("verilator not found on PATH")
    return exe, env


def main():
    exe, env = find_verilator()
    cases = [(top, p) for top, plist in CASES.items() for p in plist]
    if (ROOT / "ppa" / "configs.txt").exists():
        cases += list(ppa_cases())
    bad = 0
    for top, params in cases:
        cmd = [exe, "--lint-only", "-Wall", "--top-module", top]
        cmd += [f"-G{k}={v}" for k, v in params.items()] + RTL
        r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True)
        msg = "\n".join(l for l in (r.stdout + r.stderr).splitlines() if not l.startswith("- "))
        if r.returncode != 0 or msg.strip():
            bad += 1
            print(f"[FAIL] {top} {params}\n{msg}")
    print(f"lint: {len(cases) - bad}/{len(cases)} parameter sets clean ({len(CASES)} modules)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
