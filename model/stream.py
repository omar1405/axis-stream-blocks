"""Shared pieces of the cycle models: bit-field packing, stream drivers that follow
the AXI4-Stream rules, the simulation loop and checks on a recorded trace.

A cycle model is a class with three methods:

    reset()            put the control state in its reset value
    outputs(inp)       dict of all output ports for the current state and the
                       inputs of this clock (combinational paths included)
    tick(inp)          rising clock edge with those inputs (inp["rst"] included)

Ports that are K streams wide are packed the same way as in the RTL: bit i of
`s_tvalid` belongs to stream i, and stream i owns bits [i*W +: W] of `s_tdata`.
"""
import random


class Fields:
    """Ordered bit fields, least significant first: Fields(("rst", 1), ("data", 8))."""

    def __init__(self, *fields):
        self.fields = list(fields)
        self.width = sum(w for _, w in self.fields)
        self.digits = (self.width + 3) // 4
        self.layout, shift = [], 0
        for name, width in self.fields:
            self.layout.append((name, shift, (1 << width) - 1))
            shift += width

    def pack(self, values):
        word = 0
        for name, shift, mask in self.layout:
            word |= (values[name] & mask) << shift
        return word

    def unpack(self, word):
        return {name: (word >> shift) & mask for name, shift, mask in self.layout}

    def hex(self, values):
        return f"{self.pack(values):0{self.digits}x}"


def pattern(rng, kind):
    """Endless generator of 0/1 used for tvalid gaps and tready stalls.

    ("const", v)            always v
    ("bern", p)             1 with probability p on every clock
    ("burst", on, off)      runs of 1 and 0 with the given mean lengths
    ("seq", values, v)      the listed values, then v for ever
    """
    if kind[0] == "const":
        while True:
            yield kind[1]
    elif kind[0] == "bern":
        while True:
            yield 1 if rng.random() < kind[1] else 0
    elif kind[0] == "burst":
        state = 1
        while True:
            mean = kind[1] if state else kind[2]
            for _ in range(1 + int(rng.expovariate(1.0 / mean))):
                yield state
            state ^= 1
    elif kind[0] == "seq":
        for v in kind[1]:
            yield v
        while True:
            yield kind[2]
    else:
        raise ValueError(kind)


class Source:
    """AXI4-Stream master: once a beat is offered it stays until it is taken."""

    def __init__(self, beats, pat):
        self.queue = list(beats)
        self.pos = 0
        self.pat = pat
        self.cur = None

    def drive(self, rst):
        if rst:
            return None                 # tvalid is low during reset
        if self.cur is None and self.pos < len(self.queue) and next(self.pat):
            self.cur = self.queue[self.pos]
            self.pos += 1
        return self.cur

    def taken(self):
        self.cur = None

    @property
    def idle(self):
        return self.cur is None and self.pos >= len(self.queue)


def simulate(model, widths, sources, sinks, extra=None, resets=(), tail=24, max_cycles=200000,
             reset_len=2):
    """Run a cycle model against stream sources and sinks.

    widths    {"tdata": 8, "tlast": 1, ...}: payload fields of one input stream
    sources   list of Source, one per input stream
    sinks     list of 0/1 generators, one per output stream (m_tready)
    extra     optional callable(cycle, rst, inp) that adds more inputs to `inp`
    resets    cycles on which rst is high (the first `reset_len` always are)

    Returns the trace: a list of (inputs, outputs) dicts, one per clock.
    """
    resets = set(resets) | set(range(reset_len))
    last_reset = max(resets)
    layout = [("s_" + name, name, width, (1 << width) - 1) for name, width in widths.items()]
    blank = {"rst": 0, "s_tvalid": 0, "m_tready": 0}
    blank.update({key: 0 for key, _, _, _ in layout})
    trace, quiet, cycle = [], 0, 0
    model.reset()
    while cycle < max_cycles:
        rst = 1 if cycle in resets else 0
        inp = dict(blank)
        inp["rst"] = rst
        for i, src in enumerate(sources):
            beat = src.drive(rst)
            if beat is not None:
                inp["s_tvalid"] |= 1 << i
                for key, name, width, mask in layout:
                    inp[key] |= (beat[name] & mask) << (i * width)
        ready = 0
        for j, snk in enumerate(sinks):
            ready |= next(snk) << j
        inp["m_tready"] = ready
        if extra is not None:
            extra(cycle, rst, inp)
        out = model.outputs(inp)
        taken = inp["s_tvalid"] & out["s_tready"]
        if taken:
            for i, src in enumerate(sources):
                if (taken >> i) & 1:
                    src.taken()
        model.tick(inp)
        trace.append((inp, out))
        cycle += 1
        if out["m_tvalid"] or cycle <= last_reset + 1:
            quiet = 0
        elif all(s.idle for s in sources):
            quiet += 1
        else:
            quiet = 0
        if quiet >= tail:
            break
    else:
        raise RuntimeError("simulation did not finish: the streams never drained")
    return trace


def in_beats(trace, widths, port=0, prefix="s_"):
    """Beats accepted on input stream `port` (valid and ready, outside reset)."""
    out = []
    for inp, o in trace:
        if not inp["rst"] and (inp["s_tvalid"] >> port) & (o["s_tready"] >> port) & 1:
            out.append({n: (inp[prefix + n] >> (port * w)) & ((1 << w) - 1) for n, w in widths.items()})
    return out


def out_beats(trace, widths, port=0):
    """Beats delivered on output stream `port`."""
    out = []
    for inp, o in trace:
        if (o["m_tvalid"] >> port) & (inp["m_tready"] >> port) & 1:
            out.append({n: (o["m_" + n] >> (port * w)) & ((1 << w) - 1) for n, w in widths.items()})
    return out


def check_master_rules(trace, widths, ports=1):
    """AXI4-Stream rule on the m side: while tvalid is high and tready is low the
    beat must stay as it is on the next clock (unless a reset comes in between)."""
    for c in range(len(trace) - 1):
        inp, out = trace[c]
        if inp["rst"] or trace[c + 1][0]["rst"]:
            continue
        nxt = trace[c + 1][1]
        for j in range(ports):
            if (out["m_tvalid"] >> j) & 1 and not (inp["m_tready"] >> j) & 1:
                assert (nxt["m_tvalid"] >> j) & 1, f"cycle {c}: m_tvalid[{j}] dropped without a transfer"
                for name, width in widths.items():
                    a = (out["m_" + name] >> (j * width)) & ((1 << width) - 1)
                    b = (nxt["m_" + name] >> (j * width)) & ((1 << width) - 1)
                    assert a == b, f"cycle {c}: m_{name}[{j}] changed while stalled"


def transfer_cycles(trace, side, port=0):
    """Cycle numbers with a transfer on the "s" or "m" side of stream `port`."""
    cyc = []
    for c, (inp, out) in enumerate(trace):
        if side == "s":
            hit = not inp["rst"] and (inp["s_tvalid"] >> port) & (out["s_tready"] >> port) & 1
        else:
            hit = (out["m_tvalid"] >> port) & (inp["m_tready"] >> port) & 1
        if hit:
            cyc.append(c)
    return cyc


def is_continuous(cycles):
    """True when the transfers happen on consecutive clocks (one per clock)."""
    return bool(cycles) and cycles[-1] - cycles[0] + 1 == len(cycles)


def random_packets(rng, n_packets, max_len, data_w, min_len=1):
    """List of packets; a packet is a list of beats {"tdata", "tlast"}."""
    packets = []
    for _ in range(n_packets):
        n = rng.randint(min_len, max_len)
        packets.append([{"tdata": rng.getrandbits(data_w), "tlast": int(i == n - 1)} for i in range(n)])
    return packets


def flatten(packets):
    return [beat for packet in packets for beat in packet]


def make_rng(seed):
    return random.Random(seed)
