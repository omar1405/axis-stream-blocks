"""Models of rtl/axis_width_converter.v.

AxisWidthConverter   register-level cycle model
reference            stream-level reference: regroup the bytes of every packet
buffer_bytes         the buffer size CAP used by the RTL
"""
from math import gcd


def buffer_bytes(s_bytes, m_bytes):
    return s_bytes + m_bytes + min(s_bytes, m_bytes) - gcd(s_bytes, m_bytes)


class AxisWidthConverter:
    def __init__(self, s_bytes=4, m_bytes=8, byte_w=8):
        self.n, self.m, self.bw = s_bytes, m_bytes, byte_w
        self.cap = buffer_bytes(s_bytes, m_bytes)
        self.buf = [0] * self.cap
        self.m_data = 0
        self.m_keep = 0
        self.m_last = 0
        self.reset()

    def reset(self):
        self.flag = [0] * self.cap
        self.cnt = 0
        self.ready = 0
        self.m_valid = 0

    def outputs(self, inp):
        return {"s_tready": self.ready, "m_tvalid": self.m_valid, "m_tdata": self.m_data,
                "m_tkeep": self.m_keep, "m_tlast": self.m_last}

    def tick(self, inp):
        n, m, cap, bw = self.n, self.m, self.cap, self.bw
        mask = (1 << bw) - 1
        head = self.flag[:m]
        head_last = int(any(head))
        n_pop = head.index(1) + 1 if head_last else m
        can_pop = head_last or self.cnt >= m
        do_pop = int(can_pop and (not self.m_valid or inp["m_tready"]))
        accept = int(inp["s_tvalid"] and self.ready)
        n_push = bin(inp["s_tkeep"] & ((1 << n) - 1)).count("1") if accept else 0
        shift = n_pop if do_pop else 0
        base = self.cnt - shift
        cnt_next = base + n_push

        buf_next = [0] * cap
        flag_next = [0] * cap
        for i in range(cap):
            if i + shift < cap:
                buf_next[i] = self.buf[i + shift]
                flag_next[i] = self.flag[i + shift]
            if base <= i < cnt_next:
                buf_next[i] = (inp["s_tdata"] >> ((i - base) * bw)) & mask
                flag_next[i] = int(inp["s_tlast"] and i + 1 == cnt_next)

        # data registers (no reset)
        if do_pop:
            self.m_data = sum(b << (i * bw) for i, b in enumerate(self.buf[:m]))
            self.m_keep = (1 << n_pop) - 1
            self.m_last = head_last
        self.buf = buf_next

        if inp["rst"]:
            self.reset()
            return
        self.flag = flag_next
        self.cnt = cnt_next
        self.ready = int(cnt_next <= cap - n)
        if do_pop:
            self.m_valid = 1
        elif inp["m_tready"]:
            self.m_valid = 0


def to_beats(packet, n_bytes, byte_w, rng=None, ragged=False):
    """Split a packet (list of byte values) into input beats of up to n_bytes.

    Normally every beat but the last is full. With ragged=True the number of
    bytes per beat is random. Unused byte lanes carry random data."""
    beats, pos = [], 0
    while pos < len(packet):
        k = rng.randint(1, n_bytes) if ragged else n_bytes
        chunk = packet[pos:pos + k]
        pos += len(chunk)
        data = 0
        for i in range(n_bytes):
            byte = chunk[i] if i < len(chunk) else (rng.getrandbits(byte_w) if rng else 0)
            data |= byte << (i * byte_w)
        beats.append({"tdata": data, "tkeep": (1 << len(chunk)) - 1, "tlast": int(pos >= len(packet))})
    return beats


def reference(packets, m_bytes, byte_w):
    """Output beats (tdata with the unused lanes at 0, tkeep, tlast) for a list of
    packets, each a list of byte values."""
    out = []
    for packet in packets:
        for pos in range(0, len(packet), m_bytes):
            chunk = packet[pos:pos + m_bytes]
            data = sum(b << (i * byte_w) for i, b in enumerate(chunk))
            out.append((data, (1 << len(chunk)) - 1, int(pos + m_bytes >= len(packet))))
    return out


def masked(beats, m_bytes, byte_w):
    """Model or RTL output beats with the lanes outside tkeep cleared."""
    out = []
    for b in beats:
        mask = 0
        for i in range(m_bytes):
            if (b["tkeep"] >> i) & 1:
                mask |= ((1 << byte_w) - 1) << (i * byte_w)
        out.append((b["tdata"] & mask, b["tkeep"], b["tlast"]))
    return out
