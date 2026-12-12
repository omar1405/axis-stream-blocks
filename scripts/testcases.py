"""Test definitions for scripts/run_tests.py.

Every block has a generator that yields zero-argument functions; calling one
runs the Python model, checks the model's own behaviour against a stream-level
reference, and returns a Case (vector files and plusargs for the testbench).
"""
from __future__ import annotations

from model import stream as st
from model.axis_register import AxisRegister
from model.axis_fifo import AxisFifo
from model import axis_fifo as fifo_model


class Case:
    def __init__(self, name, tb, params, files=None, plusargs=None, expect=None, clocks=0, beats=0):
        self.name, self.tb, self.params = name, tb, params
        self.files = files or {}
        self.plusargs = plusargs or {}
        self.expect = expect or {}
        self.clocks, self.beats = clocks, beats
        self.block = ""


def named(name, fn):
    fn.name = name
    return fn


# Stall profiles: (name, tvalid pattern of the source, tready pattern of the sink)
PROFILES = {
    "nostall":   (("const", 1), ("const", 1)),
    "even":      (("bern", 0.5), ("bern", 0.5)),
    "slow_sink": (("bern", 0.9), ("bern", 0.25)),
    "slow_src":  (("bern", 0.25), ("bern", 0.9)),
    "bursts":    (("burst", 40, 25), ("burst", 30, 35)),
}


def replay_case(name, tb, params, trace, stim_fields, exp_fields, rate=0, widths=None,
                n_src=1, n_snk=1):
    """Turn a model trace into the stim/exp files of a replay testbench."""
    stim = [stim_fields.hex(inp) for inp, _ in trace]
    exp = [exp_fields.hex(out) for _, out in trace]
    # the testbench counts clocks with a transfer on any input / any output
    n_in = sum(1 for inp, out in trace if inp["s_tvalid"] & out["s_tready"] and not inp["rst"])
    n_out = sum(1 for inp, out in trace if out["m_tvalid"] & inp["m_tready"])
    beats = sum(len(st.transfer_cycles(trace, "m", j)) for j in range(n_snk))
    plus = {"ncyc": len(trace)}
    if rate:
        plus["rate"] = rate
    return Case(name, tb, params, files={"stim": stim, "exp": exp}, plusargs=plus,
                expect={"in": n_in, "out": n_out}, clocks=len(trace), beats=beats)


def strip(beats, names=("tdata", "tlast")):
    return [tuple(b[n] for n in names) for b in beats]


# ----------------------------------------------------------------------------------
# axis_register
# ----------------------------------------------------------------------------------
def gen_axis_register(quick):
    widths_list = [8] if quick else [1, 8, 37, 64]
    for mode in (0, 1, 2):
        for data_w in widths_list:
            for prof, (sp, kp) in PROFILES.items():
                for seed in ((1,) if quick else (1, 2)):
                    if quick and prof in ("slow_src",):
                        continue
                    name = f"axis_register_m{mode}_w{data_w}_{prof}_s{seed}"

                    def make(mode=mode, data_w=data_w, prof=prof, sp=sp, kp=kp, seed=seed, name=name):
                        rng = st.make_rng(f"{name}")
                        beats = st.flatten(st.random_packets(rng, 60, 9, data_w))
                        widths = {"tdata": data_w, "tlast": 1}
                        resets = [300, 301] if prof == "even" and seed == 2 else []
                        trace = st.simulate(AxisRegister(data_w, mode), widths,
                                            [st.Source(beats, st.pattern(rng, sp))],
                                            [st.pattern(rng, kp)], resets=resets)
                        st.check_master_rules(trace, widths)
                        got = strip(st.out_beats(trace, widths))
                        sent = strip(st.in_beats(trace, widths))
                        if not resets:
                            assert got == strip(beats), "output stream differs from the input stream"
                            assert sent == strip(beats)
                            # latency: first tvalid offered (mode 0) or accepted, to m_tvalid
                            if mode == 0:
                                first_in = next(c for c, (i, _) in enumerate(trace) if i["s_tvalid"])
                            else:
                                first_in = st.transfer_cycles(trace, "s")[0]
                            first_valid = next(c for c, (_, o) in enumerate(trace) if o["m_tvalid"])
                            assert first_valid - first_in == (0 if mode == 0 else 1), "latency"
                        rate = 0
                        if prof == "nostall":
                            assert st.is_continuous(st.transfer_cycles(trace, "s"))
                            assert st.is_continuous(st.transfer_cycles(trace, "m"))
                            rate = 3
                        stim = st.Fields(("rst", 1), ("s_tdata", data_w), ("s_tlast", 1),
                                         ("s_tvalid", 1), ("m_tready", 1))
                        exp = st.Fields(("m_tdata", data_w), ("m_tlast", 1), ("m_tvalid", 1),
                                        ("s_tready", 1))
                        return replay_case(name, "tb_axis_register", {"DATA_W": data_w, "MODE": mode},
                                           trace, stim, exp, rate)
                    yield named(name, make)


# ----------------------------------------------------------------------------------
# axis_fifo
# ----------------------------------------------------------------------------------
def fifo_fields(data_w, depth):
    cnt_w = (depth - 1).bit_length() + 1
    stim = st.Fields(("rst", 1), ("s_tdata", data_w), ("s_tlast", 1), ("s_tvalid", 1),
                     ("s_drop", 1), ("m_tready", 1))
    exp = st.Fields(("m_tdata", data_w), ("m_tlast", 1), ("m_tvalid", 1), ("s_tready", 1),
                    ("count", cnt_w), ("almost_full", 1), ("almost_empty", 1), ("pkt_dropped", 1))
    return stim, exp


def fifo_packets(rng, data_w, depth, packet_mode, n_beats, single=False):
    """Random packets. In packet mode some end with s_drop and some are longer
    than the FIFO; s_drop is also set on beats where it must be ignored."""
    packets, total = [], 0
    while total < n_beats:
        if single:
            n = 1
        elif packet_mode and rng.random() < 0.08:
            n = depth + rng.randint(1, depth)           # cannot be stored
        else:
            n = rng.randint(1, max(1, min(depth, 24)))
        drop = int(packet_mode and not single and rng.random() < 0.2)
        beats = []
        for i in range(n):
            last = int(i == n - 1)
            beats.append({"tdata": rng.getrandbits(data_w), "tlast": last,
                          "drop": drop if last else int(rng.random() < 0.3)})
        packets.append((beats, drop))
        total += n
    return packets


def check_fifo_trace(trace, packets, m, with_reset):
    """Model-level checks of a FIFO run (independent of the RTL)."""
    widths_in = {"tdata": m.data_w, "tlast": 1, "drop": 1}
    widths_out = {"tdata": m.data_w, "tlast": 1}
    st.check_master_rules(trace, widths_out)
    for inp, out in trace:
        assert 0 <= out["count"] <= m.depth
        assert out["almost_full"] == int(out["count"] >= m.af)
        assert out["almost_empty"] == int(out["count"] <= m.ae)
    if with_reset:
        return
    sent = st.in_beats(trace, widths_in)
    assert strip(sent) == strip([b for beats, _ in packets for b in beats]), "not every beat was accepted"
    want = fifo_model.reference(packets, m.pkt, m.depth)
    assert strip(st.out_beats(trace, widths_out)) == strip(want), "output stream differs from the reference"
    if m.pkt:
        n_drop = sum(1 for beats, d in packets if d or len(beats) > m.depth)
        assert sum(out["pkt_dropped"] for _, out in trace) == n_drop, "pkt_dropped pulse count"
    else:
        held = 0
        for inp, out in trace:
            assert out["count"] == held, "count is not accepted minus delivered"
            assert out["s_tready"] == int(held < m.depth) or inp["rst"] or held == 0
            held += int(inp["s_tvalid"] and out["s_tready"] and not inp["rst"])
            held -= int(out["m_tvalid"] and inp["m_tready"])
    first_in = st.transfer_cycles(trace, "s")
    if first_in and not m.pkt:
        first_valid = next(c for c, (_, o) in enumerate(trace) if o["m_tvalid"])
        assert first_valid - first_in[0] == m.latency, "latency"


def gen_axis_fifo(quick):
    # (DATA_W, DEPTH, OUT_REG, PACKET_MODE, ALMOST_FULL_THRESH, ALMOST_EMPTY_THRESH)
    configs = [
        (8, 16, 0, 0, 15, 1), (8, 16, 1, 0, 12, 3), (8, 16, 0, 1, 15, 1), (8, 16, 1, 1, 8, 8),
        (1, 2, 0, 0, 1, 0), (1, 2, 1, 0, 2, 2), (5, 4, 0, 1, 0, 4), (5, 4, 1, 1, 3, 0),
        (64, 64, 0, 0, 60, 4), (64, 64, 1, 1, 33, 31), (33, 512, 1, 0, 500, 12),
        (16, 1024, 0, 1, 1024, 0),
    ]
    if quick:
        configs = configs[:4] + configs[6:7]
    for data_w, depth, out_reg, pkt, af, ae in configs:
        params = {"DATA_W": data_w, "DEPTH": depth, "OUT_REG": out_reg, "PACKET_MODE": pkt,
                  "ALMOST_FULL_THRESH": af, "ALMOST_EMPTY_THRESH": ae}
        base = f"axis_fifo_w{data_w}_d{depth}_o{out_reg}_p{pkt}_af{af}_ae{ae}"
        stim_f, exp_f = fifo_fields(data_w, depth)
        widths = {"tdata": data_w, "tlast": 1, "drop": 1}

        def model(data_w=data_w, depth=depth, out_reg=out_reg, pkt=pkt, af=af, ae=ae):
            return AxisFifo(data_w, depth, out_reg, pkt, af, ae)

        def run(name, packets, sp, kp, rate=0, resets=(), need_full=False, need_empty=False,
                model=model, stim_f=stim_f, exp_f=exp_f, widths=widths, params=params):
            rng = st.make_rng(name + "/stall")
            m = model()
            beats = [b for p, _ in packets for b in p]
            trace = st.simulate(m, widths, [st.Source(beats, st.pattern(rng, sp))],
                                [st.pattern(rng, kp)], resets=resets, tail=32)
            check_fifo_trace(trace, packets, m, bool(resets))
            counts = [o["count"] for _, o in trace]
            if need_full:
                assert max(counts) == m.depth, "the run never filled the FIFO"
            if need_empty:
                started = st.transfer_cycles(trace, "m")[0]
                assert 0 in counts[started:-40], "the run never drained the FIFO"
            if rate & 1:
                assert st.is_continuous(st.transfer_cycles(trace, "s"))
            if rate & 2:
                assert st.is_continuous(st.transfer_cycles(trace, "m"))
            return replay_case(name, "tb_axis_fifo", params, trace, stim_f, exp_f, rate)

        n_beats = 300 if quick else max(700, min(5 * depth, 4000))
        for prof, (sp, kp) in PROFILES.items():
            seeds = (1,) if quick else (1, 2, 3)
            for seed in seeds:
                if prof == "nostall" and seed > 1:
                    continue
                name = f"{base}_{prof}_s{seed}"

                def make(name=name, prof=prof, sp=sp, kp=kp, seed=seed, run=run, n_beats=n_beats,
                         data_w=data_w, depth=depth, pkt=pkt):
                    rng = st.make_rng(name)
                    single = prof == "nostall"
                    packets = fifo_packets(rng, data_w, depth, pkt, n_beats, single=single)
                    if prof == "nostall" and not pkt:
                        packets = fifo_packets(rng, data_w, depth, 0, n_beats)
                    resets = []
                    if prof == "even" and seed == 3:
                        resets = [200, 201, 202, 517]
                    return run(name, packets, sp, kp, rate=3 if prof == "nostall" and depth >= 4 else 0,
                               resets=resets, need_full=(prof == "slow_sink" and depth <= 64))
                yield named(name, make)

        # Directed: fill to full, read and write together at full, drain to empty,
        # write into the empty FIFO while the sink is ready.
        name = f"{base}_fill_drain"

        def make(name=name, run=run, data_w=data_w, depth=depth, pkt=pkt):
            rng = st.make_rng(name)
            n = 4 * depth + 40
            if pkt:
                packets = [([{"tdata": rng.getrandbits(data_w), "tlast": 1, "drop": 0}], 0) for _ in range(n)]
            else:
                packets = fifo_packets(rng, data_w, depth, 0, n)
                n = sum(len(p) for p, _ in packets)
            sink = [0] * (depth + 12) + [1] * (depth + 9) + [0] * (depth + 5) + [1] * (3 * depth + 30)
            source = [1] * (3 * depth + 20) + [0] * (2 * depth + 10)
            return run(name, packets, ("seq", source, 1), ("seq", sink, 1),
                       need_full=True, need_empty=True)
        yield named(name, make)

        if pkt:
            # Packet mode at full rate: input continuous while packets wait for tlast.
            name = f"{base}_pkt_nostall_long"

            def make(name=name, run=run, data_w=data_w, depth=depth):
                rng = st.make_rng(name)
                packets = []
                for _ in range(40):
                    n = rng.randint(1, max(1, depth // 4))
                    packets.append(([{"tdata": rng.getrandbits(data_w), "tlast": int(i == n - 1), "drop": 0}
                                     for i in range(n)], 0))
                return run(name, packets, ("const", 1), ("const", 1), rate=1)
            yield named(name, make)


BLOCKS = {
    "axis_register": gen_axis_register,
    "axis_fifo": gen_axis_fifo,
}


# ----------------------------------------------------------------------------------
# axis_width_converter
# ----------------------------------------------------------------------------------
from model import axis_width_converter as wc_model  # noqa: E402


def gen_axis_width_converter(quick):
    pairs = [(n, m, 8) for n in range(1, 9) for m in range(1, 9)]
    pairs += [(5, 3, 1), (3, 7, 1), (4, 6, 4), (8, 8, 9), (16, 5, 8), (3, 16, 8)]
    if quick:
        pairs = [(8, 3, 8), (4, 8, 8), (3, 2, 8), (5, 7, 8), (1, 1, 8), (6, 6, 8), (5, 3, 1)]
    profiles = ["nostall", "even", "slow_sink", "slow_src", "ragged"]
    for n, m, bw in pairs:
        params = {"S_BYTES": n, "M_BYTES": m, "BYTE_W": bw}
        stim_f = st.Fields(("rst", 1), ("s_tdata", n * bw), ("s_tkeep", n), ("s_tlast", 1),
                           ("s_tvalid", 1), ("m_tready", 1))
        exp_f = st.Fields(("m_tdata", m * bw), ("m_tkeep", m), ("m_tlast", 1), ("m_tvalid", 1),
                          ("s_tready", 1))
        widths_in = {"tdata": n * bw, "tkeep": n, "tlast": 1}
        widths_out = {"tdata": m * bw, "tkeep": m, "tlast": 1}
        for prof in profiles:
            if quick and prof == "slow_src":
                continue
            name = f"axis_width_converter_{n}to{m}_b{bw}_{prof}"

            def make(name=name, prof=prof, n=n, m=m, bw=bw, params=params, stim_f=stim_f,
                     exp_f=exp_f, widths_in=widths_in, widths_out=widths_out):
                rng = st.make_rng(name)
                # packet lengths in bytes: short ones, multiples of either width and
                # lengths that are multiples of neither
                packets = []
                for _ in range(30 if prof == "nostall" else 45):
                    length = rng.choice([1, n, m, n * m, rng.randint(1, 3 * max(n, m) + 5),
                                         rng.randint(1, 3 * max(n, m) + 5)])
                    packets.append([rng.getrandbits(bw) for _ in range(length)])
                beats = []
                for p in packets:
                    beats += wc_model.to_beats(p, n, bw, rng, ragged=(prof == "ragged"))
                sp, kp = PROFILES["even" if prof == "ragged" else prof]
                resets = [150, 151] if prof == "slow_sink" else []
                model = wc_model.AxisWidthConverter(n, m, bw)
                trace = st.simulate(model, widths_in, [st.Source(beats, st.pattern(rng, sp))],
                                    [st.pattern(rng, kp)], resets=resets)
                st.check_master_rules(trace, {"tkeep": m, "tlast": 1})
                got = wc_model.masked(st.out_beats(trace, widths_out), m, bw)
                if not resets:
                    assert got == wc_model.reference(packets, m, bw), "output differs from the reference"
                rate = 0
                if prof == "nostall":
                    # one beat per clock on the wider side (both when the widths are equal)
                    rate = (1 if n <= m else 0) | (2 if n >= m else 0)
                    if rate & 1:
                        assert st.is_continuous(st.transfer_cycles(trace, "s")), "input stalled"
                    if rate & 2:
                        assert st.is_continuous(st.transfer_cycles(trace, "m")), "output has gaps"
                return replay_case(name, "tb_axis_width_converter", params, trace, stim_f, exp_f, rate)
            yield named(name, make)


BLOCKS["axis_width_converter"] = gen_axis_width_converter


# ----------------------------------------------------------------------------------
# axis_mux, axis_demux, axis_arbiter
# ----------------------------------------------------------------------------------
from model import axis_switch as sw_model  # noqa: E402

SWITCH_CONFIGS = [(8, 4, 1), (8, 4, 2), (8, 2, 1), (5, 3, 2), (1, 5, 1), (32, 8, 2), (16, 7, 1)]


def merged_input(trace, data_w, ports):
    """Accepted input beats in clock order as (port, tdata, tlast). At most one
    input port transfers per clock in a mux or an arbiter."""
    out = []
    for inp, o in trace:
        hit = inp["s_tvalid"] & o["s_tready"] if not inp["rst"] else 0
        assert hit & (hit - 1) == 0, "two inputs transferred on the same clock"
        if hit:
            p = hit.bit_length() - 1
            out.append((p, (inp["s_tdata"] >> (p * data_w)) & ((1 << data_w) - 1), (inp["s_tlast"] >> p) & 1))
    return out


def check_whole_packets(beats):
    """(port, tdata, tlast) beats: the port may change only after a tlast beat."""
    owner = None
    for port, _, last in beats:
        assert owner is None or owner == port, "a packet was interleaved with another one"
        owner = None if last else port


def sel_driver(rng, ports, mode, sources=None):
    """Callable for st.simulate that drives `sel`.
    "random": a new value (also values >= PORTS) with probability 0.2 per clock.
    "active": always an input that still has data, changed at random."""
    sel_w = max(1, (ports - 1).bit_length())
    state = {"sel": 0}

    def drive(cycle, rst, inp):
        if mode == "random":
            if rng.random() < 0.2:
                state["sel"] = rng.randrange(1 << sel_w)
        else:
            live = [i for i, s in enumerate(sources) if not s.idle]
            if live and (state["sel"] not in live or rng.random() < 0.3):
                state["sel"] = rng.choice(live)
        inp["sel"] = state["sel"]
    return drive


def gen_axis_mux(quick):
    for data_w, ports, reg_mode in (SWITCH_CONFIGS[:3] if quick else SWITCH_CONFIGS):
        params = {"DATA_W": data_w, "PORTS": ports, "REG_MODE": reg_mode}
        sel_w = max(1, (ports - 1).bit_length())
        stim_f = st.Fields(("rst", 1), ("s_tdata", ports * data_w), ("s_tlast", ports),
                           ("s_tvalid", ports), ("sel", sel_w), ("m_tready", 1))
        exp_f = st.Fields(("m_tdata", data_w), ("m_tlast", 1), ("m_tvalid", 1), ("s_tready", ports))
        widths = {"tdata": data_w, "tlast": 1}
        for prof in ("nostall", "even", "slow_sink", "slow_src", "bursts"):
            for seed in ((1,) if quick or prof == "nostall" else (1, 2)):
                name = f"axis_mux_w{data_w}_k{ports}_r{reg_mode}_{prof}_s{seed}"

                def make(name=name, prof=prof, seed=seed, data_w=data_w, ports=ports,
                         reg_mode=reg_mode, params=params, stim_f=stim_f, exp_f=exp_f, widths=widths):
                    rng = st.make_rng(name)
                    sp, kp = PROFILES[prof]
                    per_port = [st.flatten(st.random_packets(rng, 25, 7, data_w)) for _ in range(ports)]
                    sources = [st.Source(b, st.pattern(rng, sp)) for b in per_port]
                    resets = [220, 221] if prof == "even" and seed == 2 else []
                    drive = sel_driver(rng, ports, "active" if prof in ("nostall", "bursts") or resets
                                       else "random", sources)
                    final = sel_driver(rng, ports, "active", sources)

                    def extra(cycle, rst, inp):
                        # random select for a while, then make sure every input is drained
                        (drive if cycle < 1500 else final)(cycle, rst, inp)
                    trace = st.simulate(sw_model.AxisMux(data_w, ports, reg_mode), widths, sources,
                                        [st.pattern(rng, kp)], extra=extra, resets=resets)
                    st.check_master_rules(trace, widths)
                    merged = merged_input(trace, data_w, ports)
                    if not resets:      # a reset may cut a packet short
                        check_whole_packets(merged)
                    got = strip(st.out_beats(trace, widths))
                    if not resets:
                        assert got == [(d, l) for _, d, l in merged], "output is not the selected input"
                        for p in range(ports):
                            assert [(d, l) for q, d, l in merged if q == p] == strip(per_port[p])
                    rate = 0
                    if prof == "nostall":
                        assert st.is_continuous(st.transfer_cycles(trace, "m")), "output has gaps"
                        rate = 2
                    return replay_case(name, "tb_axis_mux", params, trace, stim_f, exp_f, rate,
                                       n_src=ports)
                yield named(name, make)


def gen_axis_demux(quick):
    for data_w, ports, reg_mode in (SWITCH_CONFIGS[:3] if quick else SWITCH_CONFIGS):
        params = {"DATA_W": data_w, "PORTS": ports, "REG_MODE": reg_mode}
        sel_w = max(1, (ports - 1).bit_length())
        stim_f = st.Fields(("rst", 1), ("s_tdata", data_w), ("s_tlast", 1), ("s_tvalid", 1),
                           ("sel", sel_w), ("m_tready", ports))
        exp_f = st.Fields(("m_tdata", ports * data_w), ("m_tlast", ports), ("m_tvalid", ports),
                          ("s_tready", 1))
        widths = {"tdata": data_w, "tlast": 1}
        for prof in ("nostall", "even", "slow_sink", "slow_src", "bursts"):
            for seed in ((1,) if quick or prof == "nostall" else (1, 2)):
                name = f"axis_demux_w{data_w}_k{ports}_r{reg_mode}_{prof}_s{seed}"

                def make(name=name, prof=prof, seed=seed, data_w=data_w, ports=ports,
                         reg_mode=reg_mode, params=params, stim_f=stim_f, exp_f=exp_f, widths=widths,
                         sel_w=sel_w):
                    rng = st.make_rng(name)
                    sp, kp = PROFILES[prof]
                    beats = st.flatten(st.random_packets(rng, 70, 7, data_w))
                    source = st.Source(beats, st.pattern(rng, sp))
                    resets = [220, 221] if prof == "even" and seed == 2 else []
                    in_range = prof in ("nostall", "bursts")
                    state = {"sel": 0}

                    def extra(cycle, rst, inp):
                        if rng.random() < 0.25:
                            state["sel"] = rng.randrange(ports if in_range or cycle > 1500 else 1 << sel_w)
                        inp["sel"] = state["sel"]
                    trace = st.simulate(sw_model.AxisDemux(data_w, ports, reg_mode), widths, [source],
                                        [st.pattern(rng, kp) for _ in range(ports)], extra=extra,
                                        resets=resets)
                    st.check_master_rules(trace, widths, ports)
                    if not resets:
                        # route every packet by the value of sel when its first beat was accepted
                        want = [[] for _ in range(ports)]
                        dest = None
                        for inp, o in trace:
                            if inp["s_tvalid"] and o["s_tready"] and not inp["rst"]:
                                if dest is None:
                                    dest = inp["sel"]
                                want[dest].append((inp["s_tdata"], inp["s_tlast"]))
                                if inp["s_tlast"]:
                                    dest = None
                        assert sum(len(w) for w in want) == len(beats), "not every beat was accepted"
                        for p in range(ports):
                            assert strip(st.out_beats(trace, widths, p)) == want[p], f"output {p} differs"
                    rate = 0
                    if prof == "nostall":
                        assert st.is_continuous(st.transfer_cycles(trace, "s")), "input stalled"
                        rate = 1
                    return replay_case(name, "tb_axis_demux", params, trace, stim_f, exp_f, rate,
                                       n_snk=ports)
                yield named(name, make)


def gen_axis_arbiter(quick):
    for data_w, ports, reg_mode in (SWITCH_CONFIGS[:3] if quick else SWITCH_CONFIGS):
        params = {"DATA_W": data_w, "PORTS": ports, "REG_MODE": reg_mode}
        id_w = max(1, (ports - 1).bit_length())
        stim_f = st.Fields(("rst", 1), ("s_tdata", ports * data_w), ("s_tlast", ports),
                           ("s_tvalid", ports), ("m_tready", 1))
        exp_f = st.Fields(("m_tdata", data_w), ("m_tlast", 1), ("m_tid", id_w), ("m_tvalid", 1),
                          ("s_tready", ports))
        widths = {"tdata": data_w, "tlast": 1}
        widths_out = {"tdata": data_w, "tlast": 1, "tid": id_w}
        profiles = ["nostall", "nostall_single", "even", "slow_sink", "slow_src", "bursts", "one_active"]
        for prof in profiles:
            for seed in ((1,) if quick or prof.startswith(("nostall", "one")) else (1, 2)):
                name = f"axis_arbiter_w{data_w}_k{ports}_r{reg_mode}_{prof}_s{seed}"

                def make(name=name, prof=prof, seed=seed, data_w=data_w, ports=ports,
                         reg_mode=reg_mode, params=params, stim_f=stim_f, exp_f=exp_f, widths=widths,
                         widths_out=widths_out):
                    rng = st.make_rng(name)
                    saturated = prof in ("nostall", "nostall_single")
                    sp, kp = PROFILES["nostall" if saturated or prof == "one_active" else prof]
                    max_len = 1 if prof == "nostall_single" else 7
                    per_port = [st.flatten(st.random_packets(rng, 25, max_len, data_w)) for _ in range(ports)]
                    if prof == "one_active":
                        # only one input sends: it must not lose a clock between packets
                        only = rng.randrange(ports)
                        per_port = [b if p == only else [] for p, b in enumerate(per_port)]
                    sources = [st.Source(b, st.pattern(rng, sp)) for b in per_port]
                    resets = [220, 221] if prof == "even" and seed == 2 else []
                    trace = st.simulate(sw_model.AxisArbiter(data_w, ports, reg_mode), widths, sources,
                                        [st.pattern(rng, kp)], resets=resets)
                    st.check_master_rules(trace, widths_out)
                    merged = merged_input(trace, data_w, ports)
                    if not resets:      # a reset may cut a packet short
                        check_whole_packets(merged)
                    got = st.out_beats(trace, widths_out)
                    if not resets:
                        assert [(b["tid"], b["tdata"], b["tlast"]) for b in got] == merged, \
                            "output is not the granted input"
                        for p in range(ports):
                            assert [(d, l) for q, d, l in merged if q == p] == strip(per_port[p])
                    rate = 0
                    if saturated or prof == "one_active":
                        assert st.is_continuous(st.transfer_cycles(trace, "m")), "output has gaps"
                        rate = 2
                    if saturated:
                        # every input always has a packet waiting: the grant must rotate 0, 1, 2, ...
                        order = [p for p, _, last in merged if last]
                        assert order == [i % ports for i in range(len(order))], "grant order is not round robin"
                    return replay_case(name, "tb_axis_arbiter", params, trace, stim_f, exp_f, rate,
                                       n_src=ports)
                yield named(name, make)


BLOCKS["axis_mux"] = gen_axis_mux
BLOCKS["axis_demux"] = gen_axis_demux
BLOCKS["axis_arbiter"] = gen_axis_arbiter


# ----------------------------------------------------------------------------------
# axis_async_fifo: transaction-level testbench (tb/tb_axis_async_fifo.v)
# ----------------------------------------------------------------------------------
# (half period of s_clk, half period of m_clk, phase of m_clk), all in ps
CLOCKS = [
    ("same", 5000, 5000, 0), ("same_half", 5000, 5000, 2500), ("same_edge", 5000, 5000, 1),
    ("r3_7", 3000, 7000, 1234), ("r7_3", 7000, 3000, 511), ("r1_10", 2000, 20000, 3),
    ("r10_1", 20000, 2000, 777), ("drift", 5003, 4999, 0),
]
ASYNC_STALLS = [("free", 0, 0), ("even", 80, 80), ("slow_sink", 0, 200), ("slow_src", 200, 0)]


def gen_axis_async_fifo(quick):
    # (DATA_W, DEPTH, OUT_REG)
    configs = [(8, 16, 0), (8, 16, 1), (32, 4, 0), (5, 64, 1), (64, 512, 1)]
    clocks, stalls = CLOCKS, ASYNC_STALLS
    if quick:
        configs, clocks, stalls = configs[:2], [CLOCKS[1], CLOCKS[3], CLOCKS[4], CLOCKS[6]], ASYNC_STALLS[1:3]
    items = 600 if quick else 3000
    for data_w, depth, out_reg in configs:
        params = {"DATA_W": data_w, "DEPTH": depth, "OUT_REG": out_reg}
        base = f"axis_async_fifo_w{data_w}_d{depth}_o{out_reg}"
        for cname, shalf, mhalf, mphase in clocks:
            for sname, sstall, mstall in stalls:
                runs = [(0, 0)]
                if sname == "even":
                    runs += [(3, 0), (4, 1)]           # reset sequences, either side first
                for resets, rmode in runs:
                    name = f"{base}_{cname}_{sname}" + (f"_rst{resets}m{rmode}" if resets else "")
                    seed = st.make_rng(name).randrange(1, 1 << 20)
                    plus = {"items": items, "shalf": shalf, "mhalf": mhalf, "mphase": mphase,
                            "sstall": sstall, "mstall": mstall, "seed": seed,
                            "resets": resets, "rmode": rmode}

                    def make(name=name, params=params, plus=plus, items=items):
                        return Case(name, "tb_axis_async_fifo", params, plusargs=plus,
                                    expect={"in": items, "out": items}, beats=items)
                    yield named(name, make)


BLOCKS["axis_async_fifo"] = gen_axis_async_fifo


# ----------------------------------------------------------------------------------
# ram_sdp, ram_tdp: self-checking testbenches with a reference memory
# ----------------------------------------------------------------------------------
def gen_ram(kind):
    def gen(quick):
        # (DATA_W, ADDR_W, BYTE_W)
        configs = [(16, 5, 8), (36, 4, 9), (7, 3, 7), (64, 6, 8), (32, 10, 8), (1, 1, 1), (72, 2, 9)]
        if quick:
            configs = configs[:2]
        ops = 3000 if quick else 20000
        for data_w, addr_w, byte_w in configs:
            for out_reg in (0, 1):
                for rdw in (0, 1, 2):
                    params = {"DATA_W": data_w, "ADDR_W": addr_w, "BYTE_W": byte_w,
                              "OUT_REG": out_reg, "RDW_MODE": rdw}
                    for seed in ((1,) if quick else (1, 2)):
                        name = f"{kind}_w{data_w}_a{addr_w}_b{byte_w}_o{out_reg}_m{rdw}_s{seed}"

                        def make(name=name, params=params, seed=seed, ops=ops):
                            return Case(name, f"tb_{kind}", params, plusargs={"ops": ops, "seed": seed},
                                        clocks=ops, beats=ops)
                        yield named(name, make)
    return gen


BLOCKS["ram_sdp"] = gen_ram("ram_sdp")
BLOCKS["ram_tdp"] = gen_ram("ram_tdp")
