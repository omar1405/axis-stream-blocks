#!/usr/bin/env python3
"""docs/img/skid.png: the skid buffer (axis_register, MODE 2) under back-pressure.

    python scripts/make_figures.py

The waveform is the output of the cycle model in model/axis_register.py, which
the regression compares with the RTL on every clock.
"""
import pathlib
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from model import stream as st  # noqa: E402
from model.axis_register import AxisRegister  # noqa: E402

INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"
BLUE, ORANGE, GREEN, PURPLE = "#257de0", "#f47230", "#00b894", "#8e5cd9"


def main():
    beats = [{"tdata": 0xA0 + i, "tlast": 0} for i in range(40)]
    ready = [1] * 7 + [0] * 3 + [1] * 5 + [0, 0, 1, 0, 1, 1, 1, 0, 0, 0, 0] + [1] * 40
    valid = [1] * 12 + [0, 0] + [1] * 60
    trace = st.simulate(AxisRegister(8, 2), {"tdata": 8, "tlast": 1},
                        [st.Source(beats, st.pattern(None, ("seq", valid, 1)))],
                        [st.pattern(None, ("seq", ready, 1))], tail=4)
    rows = trace[2:30]
    n = len(rows)
    lanes = [("s_tvalid", [i["s_tvalid"] for i, o in rows], BLUE),
             ("s_tready", [o["s_tready"] for i, o in rows], BLUE),
             ("m_tvalid", [o["m_tvalid"] for i, o in rows], ORANGE),
             ("m_tready", [i["m_tready"] for i, o in rows], ORANGE)]
    fig, ax = plt.subplots(figsize=(11, 4.2))
    y0 = {"s_tvalid": 7.0, "s_tready": 5.6, "m_tvalid": 2.6, "m_tready": 1.2}
    for name, vals, col in lanes:
        xs, ys = [], []
        for c, v in enumerate(vals):
            xs += [c, c + 1]
            ys += [y0[name] + 0.8 * v] * 2
        ax.plot(xs, ys, color=col, lw=1.8)
        ax.text(-0.5, y0[name] + 0.4, name, ha="right", va="center", fontsize=9, color=INK,
                family="monospace")
    ax.text(-0.5, 4.6, "taken from s", ha="right", va="center", fontsize=9, color=INK2)
    ax.text(-0.5, 0.2, "delivered on m", ha="right", va="center", fontsize=9, color=INK2)
    for c, (i, o) in enumerate(rows):
        if i["s_tvalid"] and o["s_tready"]:
            ax.text(c + 0.5, 4.6, f"{i['s_tdata']:02x}", ha="center", va="center", fontsize=7.5, color=INK)
        if o["m_tvalid"] and i["m_tready"]:
            ax.text(c + 0.5, 0.2, f"{o['m_tdata']:02x}", ha="center", va="center", fontsize=7.5, color=INK)
        if not i["m_tready"]:
            ax.axvspan(c, c + 1, color=PURPLE, alpha=0.07, lw=0)
    ax.set_xlim(0, n)
    ax.set_ylim(-0.4, 8.2)
    ax.set_yticks([])
    ax.set_xticks(range(0, n + 1, 2))
    ax.set_xlabel("clock", color=INK2)
    ax.set_title("Skid buffer: s_tready is a register, it falls one clock after m_tready, "
                 "and no beat is lost (shaded: sink not ready)", loc="left", fontsize=10, color=INK)
    for s in ("top", "right", "left"):
        ax.spines[s].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    ax.tick_params(colors=INK2, labelsize=8)
    fig.tight_layout()
    out = ROOT / "docs" / "img"
    out.mkdir(parents=True, exist_ok=True)
    fig.savefig(out / "skid.png", dpi=150)
    print("wrote docs/img/skid.png")


if __name__ == "__main__":
    main()
