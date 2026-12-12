"""Cycle models of rtl/axis_mux.v, rtl/axis_demux.v and rtl/axis_arbiter.v.

All three are built around the axis_register model, like the RTL."""
from model.axis_register import AxisRegister


def _field(word, index, width):
    return (word >> (index * width)) & ((1 << width) - 1)


class AxisMux:
    def __init__(self, data_w=8, ports=4, reg_mode=1):
        self.data_w, self.ports = data_w, ports
        self.reg = AxisRegister(data_w, reg_mode)
        self.cur_sel = 0
        self.reset()

    def reset(self):
        self.in_pkt = 0
        self.reg.reset()

    def _select(self, inp):
        sel = self.cur_sel if self.in_pkt else inp["sel"]
        if sel < self.ports:
            return sel, {"rst": inp["rst"], "s_tvalid": (inp["s_tvalid"] >> sel) & 1,
                         "s_tdata": _field(inp["s_tdata"], sel, self.data_w),
                         "s_tlast": (inp["s_tlast"] >> sel) & 1, "m_tready": inp["m_tready"]}
        return sel, {"rst": inp["rst"], "s_tvalid": 0, "s_tdata": 0, "s_tlast": 0,
                     "m_tready": inp["m_tready"]}

    def outputs(self, inp):
        sel, reg_in = self._select(inp)
        out = self.reg.outputs(reg_in)
        ready = (1 << sel) if out["s_tready"] and sel < self.ports else 0
        return {"s_tready": ready, "m_tvalid": out["m_tvalid"], "m_tdata": out["m_tdata"],
                "m_tlast": out["m_tlast"]}

    def tick(self, inp):
        sel, reg_in = self._select(inp)
        xfer = reg_in["s_tvalid"] and self.reg.outputs(reg_in)["s_tready"]
        self.reg.tick(reg_in)
        if xfer:
            self.cur_sel = sel
        if inp["rst"]:
            self.in_pkt = 0
        elif xfer:
            self.in_pkt = int(not reg_in["s_tlast"])


class AxisDemux:
    def __init__(self, data_w=8, ports=4, reg_mode=1):
        self.data_w, self.ports = data_w, ports
        self.regs = [AxisRegister(data_w, reg_mode) for _ in range(ports)]
        self.cur_sel = 0
        self.reset()

    def reset(self):
        self.in_pkt = 0
        for r in self.regs:
            r.reset()

    def _reg_inputs(self, inp):
        sel = self.cur_sel if self.in_pkt else inp["sel"]
        ins = []
        for g in range(self.ports):
            ins.append({"rst": inp["rst"], "s_tvalid": int(inp["s_tvalid"] and sel == g),
                        "s_tdata": inp["s_tdata"], "s_tlast": inp["s_tlast"],
                        "m_tready": (inp["m_tready"] >> g) & 1})
        return sel, ins

    def outputs(self, inp):
        sel, ins = self._reg_inputs(inp)
        outs = [r.outputs(i) for r, i in zip(self.regs, ins)]
        res = {"s_tready": outs[sel]["s_tready"] if sel < self.ports else 0,
               "m_tvalid": 0, "m_tdata": 0, "m_tlast": 0}
        for g, o in enumerate(outs):
            res["m_tvalid"] |= o["m_tvalid"] << g
            res["m_tlast"] |= o["m_tlast"] << g
            res["m_tdata"] |= o["m_tdata"] << (g * self.data_w)
        return res

    def tick(self, inp):
        sel, ins = self._reg_inputs(inp)
        ready = self.regs[sel].outputs(ins[sel])["s_tready"] if sel < self.ports else 0
        xfer = inp["s_tvalid"] and ready
        for r, i in zip(self.regs, ins):
            r.tick(i)
        if xfer:
            self.cur_sel = sel
        if inp["rst"]:
            self.in_pkt = 0
        elif xfer:
            self.in_pkt = int(not inp["s_tlast"])


class AxisArbiter:
    def __init__(self, data_w=8, ports=4, reg_mode=1):
        self.data_w, self.ports = data_w, ports
        self.id_w = max(1, (ports - 1).bit_length())
        self.reg = AxisRegister(data_w + self.id_w, reg_mode)
        self.reset()

    def reset(self):
        self.grant = 0
        self.in_pkt = 0
        self.reg.reset()

    def _select(self, inp):
        g = self.grant
        return {"rst": inp["rst"], "s_tvalid": (inp["s_tvalid"] >> g) & 1,
                "s_tdata": (g << self.data_w) | _field(inp["s_tdata"], g, self.data_w),
                "s_tlast": (inp["s_tlast"] >> g) & 1, "m_tready": inp["m_tready"]}

    def outputs(self, inp):
        out = self.reg.outputs(self._select(inp))
        return {"s_tready": (1 << self.grant) if out["s_tready"] else 0,
                "m_tvalid": out["m_tvalid"], "m_tlast": out["m_tlast"],
                "m_tdata": out["m_tdata"] & ((1 << self.data_w) - 1),
                "m_tid": out["m_tdata"] >> self.data_w}

    def tick(self, inp):
        reg_in = self._select(inp)
        xfer = reg_in["s_tvalid"] and self.reg.outputs(reg_in)["s_tready"]
        others = inp["s_tvalid"] & ~(1 << self.grant)
        pick = self.grant
        for step in range(1, self.ports):              # round robin from grant + 1
            cand = (self.grant + step) % self.ports
            if (others >> cand) & 1:
                pick = cand
                break
        rearb = (xfer and reg_in["s_tlast"]) or (not self.in_pkt and not reg_in["s_tvalid"])
        self.reg.tick(reg_in)
        if inp["rst"]:
            self.grant = 0
            self.in_pkt = 0
            return
        if rearb:
            self.grant = pick
        if xfer:
            self.in_pkt = int(not reg_in["s_tlast"])
