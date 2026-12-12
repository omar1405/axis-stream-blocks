"""Models of rtl/axis_fifo.v.

AxisFifo         register-level cycle model (sync_fifo_ctrl + ram_sdp + fifo_fwft_ctrl)
port_reference   the same behaviour written from the port-level rules only, used
                 to cross-check the cycle model in tests/
"""


class AxisFifo:
    def __init__(self, data_w=8, depth=16, out_reg=0, packet_mode=0, af_thresh=None, ae_thresh=1):
        self.data_w, self.depth, self.out_reg = data_w, depth, out_reg
        self.pkt = int(bool(packet_mode))
        self.af = depth - 1 if af_thresh is None else af_thresh
        self.ae = ae_thresh
        self.mem = [(0, 0)] * depth
        self.q = (0, 0)        # RAM read register: (tdata, tlast)
        self.q2 = (0, 0)       # RAM output register
        self.reset()

    @property
    def latency(self):
        return 2 + self.out_reg

    def reset(self):
        self.wr_ptr = self.commit_ptr = self.rd_ptr = 0
        self.ram_empty = 1
        self.count = self.ccount = 0
        self.full = 0
        self.ready = 0
        self.drop_rest = self.oversize = self.dropped = 0
        self.af_flag = int(self.af == 0)
        self.ae_flag = 1
        self.v1 = self.v2 = 0

    def outputs(self, inp):
        data, last = self.q2 if self.out_reg else self.q
        return {"s_tready": self.ready, "m_tvalid": self.v2 if self.out_reg else self.v1,
                "m_tdata": data, "m_tlast": last, "count": self.count,
                "almost_full": self.af_flag, "almost_empty": self.ae_flag,
                "pkt_dropped": self.dropped}

    def tick(self, inp):
        depth = self.depth
        m_tvalid = self.v2 if self.out_reg else self.v1
        out = int(m_tvalid and inp["m_tready"])
        # fifo_fwft_ctrl
        if self.out_reg:
            regce = int(self.v1 and (not self.v2 or inp["m_tready"]))
            re = int(not self.ram_empty and (not self.v1 or regce))
        else:
            regce = 0
            re = int(not self.ram_empty and (not self.v1 or inp["m_tready"]))
        # sync_fifo_ctrl events
        accept = int(inp["s_tvalid"] and self.ready)
        is_last = int(accept and inp["s_tlast"])
        drop_now = int(self.pkt and is_last and inp.get("s_drop", 0) and not self.drop_rest)
        store = int(accept and not drop_now and not self.drop_rest)
        commit = int(store and inp["s_tlast"]) if self.pkt else store
        rollback = int(drop_now or self.oversize)
        visible_ptr = self.commit_ptr if self.pkt else self.wr_ptr
        wr_inc = (self.wr_ptr + 1) % depth
        rd_inc = (self.rd_ptr + 1) % depth

        # memory (no reset)
        if regce:
            self.q2 = self.q
        if re:
            self.q = self.mem[self.rd_ptr]
        if store:
            self.mem[self.wr_ptr] = (inp["s_tdata"], inp["s_tlast"])

        if inp["rst"]:
            self.reset()
            return

        count, ccount = self.count, self.ccount
        # almost flags follow the next count
        if rollback:
            nxt = ccount - out
        else:
            nxt = count + store - out
        self.af_flag = int(nxt >= self.af)
        self.ae_flag = int(nxt <= self.ae)
        self.count = nxt
        self.ccount = count + 1 - out if commit else ccount - out
        full = self.full
        if rollback:
            self.full, self.ready = 0, 1
        elif store and not out:
            self.full = int(count == depth - 1)
            self.ready = int(count != depth - 1)
        elif out and not store:
            self.full, self.ready = 0, 1
        else:
            self.ready = int(not full)
        oversize = self.oversize
        self.oversize = int(self.pkt and full and ccount == 0 and not oversize and not self.drop_rest)
        if oversize:
            self.drop_rest = 1
        elif is_last:
            self.drop_rest = 0
        self.dropped = rollback

        # pointers
        if rollback:
            self.wr_ptr = self.commit_ptr
        elif store:
            self.wr_ptr = wr_inc
        if commit:
            self.commit_ptr = wr_inc
        if re:
            self.rd_ptr = rd_inc
        if commit:
            self.ram_empty = 0
        elif re:
            self.ram_empty = int(rd_inc == visible_ptr)

        # valid bits of the output registers
        if self.out_reg:
            v1 = self.v1
            if re:
                self.v1 = 1
            elif regce:
                self.v1 = 0
            if regce:
                self.v2 = 1
            elif inp["m_tready"]:
                self.v2 = 0
        else:
            if re:
                self.v1 = 1
            elif inp["m_tready"]:
                self.v1 = 0


def port_reference(stimulus, depth, out_reg=0, packet_mode=0, af_thresh=None, ae_thresh=1):
    """Port-level reference: outputs of the FIFO for a list of input dicts.

    Written from the rules in the README, not from the RTL structure:
      * s_tready is high when fewer than DEPTH items are held (and not in the
        clock after reset).
      * an item becomes visible on m_* L = 2 + OUT_REG clocks after it was
        accepted (in packet mode: after the last beat of its packet was
        accepted), or one clock after the item before it left, whichever is
        later.
      * packet mode: a packet that ends with s_drop is removed; a packet that
        fills the FIFO on its own is removed two clocks later and the rest of
        it is swallowed.
    Only valid for a stimulus whose reset is at the start.
    """
    af = depth - 1 if af_thresh is None else af_thresh
    lat = 2 + out_reg
    items = []            # [tdata, tlast, visible_from] in order; visible_from None = not released
    open_start = 0        # index in items of the first beat of the unfinished packet
    swallowing = False
    oversize_at = None    # clock on which the oversize removal happens
    dropped_pulse = set()
    after_reset = True
    last_out = -1
    result = []
    for c, inp in enumerate(stimulus):
        if inp["rst"]:
            items, open_start, swallowing, oversize_at, after_reset = [], 0, False, None, True
            result.append({"s_tready": 0, "m_tvalid": 0, "m_tdata": 0, "m_tlast": 0, "count": 0,
                           "almost_full": int(0 >= af), "almost_empty": int(0 <= ae_thresh),
                           "pkt_dropped": 0})
            continue
        count = len(items)
        s_tready = int(count < depth and not after_reset)
        after_reset = False
        head = items[0] if items else None
        m_tvalid = int(head is not None and head[2] is not None and head[2] <= c and c > last_out)
        result.append({"s_tready": s_tready, "m_tvalid": m_tvalid,
                       "m_tdata": head[0] if m_tvalid else 0, "m_tlast": head[1] if m_tvalid else 0,
                       "count": count, "almost_full": int(count >= af),
                       "almost_empty": int(count <= ae_thresh),
                       "pkt_dropped": int(c in dropped_pulse)})
        # what happens on this clock edge
        if oversize_at == c:
            del items[open_start:]
            swallowing = True
            oversize_at = None
            dropped_pulse.add(c + 1)
        if m_tvalid and inp["m_tready"]:
            items.pop(0)
            open_start -= 1
            last_out = c
        if inp["s_tvalid"] and s_tready:
            if swallowing:
                if inp["s_tlast"]:
                    swallowing = False
            elif packet_mode and inp["s_tlast"] and inp.get("s_drop", 0):
                del items[open_start:]
                dropped_pulse.add(c + 1)
            else:
                items.append([inp["s_tdata"], inp["s_tlast"], None])
                if not packet_mode:
                    items[-1][2] = c + lat
                    open_start = len(items)
                elif inp["s_tlast"]:
                    for it in items[open_start:]:
                        it[2] = c + lat
                    open_start = len(items)
        if (packet_mode and len(items) == depth and open_start == 0 and oversize_at is None
                and not swallowing and count == depth):
            # full of one unfinished packet since the previous clock
            oversize_at = c + 1
    return result


def reference(packets, packet_mode=0, depth=None):
    """Stream-level reference: the beats that must come out, in order.

    `packets` is a list of (beats, dropped) pairs. Without packet mode nothing
    is ever removed."""
    out = []
    for beats, dropped in packets:
        if packet_mode and (dropped or len(beats) > depth):
            continue
        out.extend(beats)
    return out
