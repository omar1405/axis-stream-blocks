#!/usr/bin/env python3
"""Regression: Python models against the RTL in Icarus Verilog.

    python scripts/run_tests.py                 # everything
    python scripts/run_tests.py --quick         # short subset (under a minute)
    python scripts/run_tests.py axis_fifo ram   # only the blocks whose name contains a word
    python scripts/run_tests.py --list          # print the test names

For the single-clock blocks the cycle model in model/ produces, for every clock,
the inputs and the outputs it expects; the testbench replays the inputs and
compares every output on every clock. The model's output stream is also
compared with a plain stream-level reference (scripts/testcases.py), so the
cycle model and the RTL cannot be wrong in the same way without it showing.
The dual-clock FIFO uses a transaction-level testbench (order, loss,
duplication, resets).

Needs iverilog and vvp on PATH. Exits non-zero when any test fails.
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import os
import pathlib
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "scripts"))

import testcases  # noqa: E402

BUILD = ROOT / "build" / "sim"
_MAKERS = {}


def makers(block, quick):
    key = (block, quick)
    if key not in _MAKERS:
        _MAKERS[key] = list(testcases.BLOCKS[block](quick))
    return _MAKERS[key]


def build_case(job):
    """Worker: run the model for one test, write its vector files.

    Returns (block, name, case or None, error text)."""
    block, index, quick = job
    make = makers(block, quick)[index]
    try:
        case = make()
    except AssertionError as e:
        return block, make.name, None, f"model check failed: {e}"
    case.block = block
    args = []
    for suffix, lines in case.files.items():
        path = BUILD / f"{case.name}.{suffix}.hex"
        path.write_text("\n".join(lines) + "\n")
        args.append(f"+{suffix}={path.relative_to(ROOT).as_posix()}")
    case.files = {}
    case.args = args + [f"+{k}={v}" for k, v in case.plusargs.items()]
    return block, case.name, case, ""


def compile_tb(key):
    tb, params = key
    tag = tb + "".join(f"_{k}{v}" for k, v in params)
    vvp = BUILD / f"{tag}.vvp"
    cmd = ["iverilog", "-g2005", "-Wall", "-Wno-timescale", "-I", "tb", "-y", "rtl", "-o", str(vvp)]
    cmd += [f"-P{tb}.{k}={v}" for k, v in params]
    cmd += [f"tb/{tb}.v"]
    r = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    msg = (r.stdout + r.stderr).strip()
    return key, vvp, r.returncode == 0 and "warning" not in msg.lower(), msg


def run_case(case, vvp):
    """Run vvp, check the PASS line and the beat counts against the model."""
    r = subprocess.run(["vvp", "-n", str(vvp)] + case.args, cwd=ROOT, capture_output=True, text=True)
    out = r.stdout + r.stderr
    lines = [l for l in out.splitlines() if l.startswith(("PASS", "FAIL"))]
    ok = len(lines) == 1 and lines[0].startswith("PASS")
    if ok and case.expect:
        got = dict(kv.split("=") for kv in lines[0].split()[1:])
        for k, v in case.expect.items():
            if int(got.get(k, -1)) != v:
                ok = False
                out += f"\n  {k}: testbench counted {got.get(k)}, model expects {v}"
    return ok, out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("blocks", nargs="*", help="only run blocks whose name contains one of these words")
    ap.add_argument("--quick", action="store_true", help="short subset")
    ap.add_argument("--list", action="store_true", help="list the tests and exit")
    ap.add_argument("-j", type=int, default=os.cpu_count() or 2, help="parallel jobs")
    a = ap.parse_args()
    BUILD.mkdir(parents=True, exist_ok=True)
    t0 = time.time()

    jobs = []
    for block in testcases.BLOCKS:
        if a.blocks and not any(w in block for w in a.blocks):
            continue
        for i, make in enumerate(makers(block, a.quick)):
            if a.list:
                print(f"{block:22s} {make.name}")
            jobs.append((block, i, a.quick))
    if a.list:
        print(f"{len(jobs)} tests")
        return 0

    # 1. Models: build the vectors (this also runs the model-level checks).
    cases, failed = [], []
    with cf.ProcessPoolExecutor(max_workers=a.j) as ex:
        for block, name, case, err in ex.map(build_case, jobs, chunksize=4):
            if case is None:
                failed.append((block, name, err))
            else:
                cases.append(case)

    # 2. Compile every (testbench, parameters) pair once.
    keys = sorted({(c.tb, tuple(sorted(c.params.items()))) for c in cases})
    vvps = {}
    with cf.ThreadPoolExecutor(max_workers=a.j) as ex:
        for key, vvp, ok, msg in ex.map(compile_tb, keys):
            vvps[key] = vvp if ok else None
            if not ok:
                print(f"[FAIL] compile {key[0]} {dict(key[1])}\n{msg}")

    # 3. Simulate.
    def job(case):
        vvp = vvps[(case.tb, tuple(sorted(case.params.items())))]
        if vvp is None:
            return case, False, "did not compile"
        ok, out = run_case(case, vvp)
        return case, ok, out

    per_block = {b: [0, 0, 0, 0] for b in testcases.BLOCKS if any(j[0] == b for j in jobs)}
    with cf.ThreadPoolExecutor(max_workers=a.j) as ex:
        for case, ok, out in ex.map(job, cases):
            tot = per_block[case.block]
            tot[0] += 1
            tot[1] += ok
            tot[2] += case.clocks
            tot[3] += case.beats
            if not ok:
                failed.append((case.block, case.name, out[-1500:]))
    for block, name, why in failed:
        print(f"[FAIL] {block}: {name}\n{why}")
        if why.startswith("model check"):
            per_block[block][0] += 1

    print(f"{'block':22s} {'tests':>6s} {'passed':>7s} {'clocks':>10s} {'items':>9s}")
    for block, (n, p, clocks, beats) in per_block.items():
        print(f"{block:22s} {n:6d} {p:7d} {clocks:10d} {beats:9d}")
    n = sum(v[0] for v in per_block.values())
    p = sum(v[1] for v in per_block.values())
    print(f"{p}/{n} tests passed, {len(keys)} testbench builds, "
          f"{sum(v[2] for v in per_block.values())} clocks, "
          f"{sum(v[3] for v in per_block.values())} items checked, {time.time() - t0:.0f} s")
    return 0 if not failed and n > 0 else 1


if __name__ == "__main__":
    sys.exit(main())
