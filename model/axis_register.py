"""Cycle model of rtl/axis_register.v (register slice, three modes)."""


class AxisRegister:
    def __init__(self, data_w=8, mode=2):
        self.data_w, self.mode = data_w, mode
        self.reset()

    def reset(self):
        self.valid = 0
        self.data = 0
        self.last = 0
        self.skid_valid = 0
        self.skid_data = 0
        self.skid_last = 0
        self.ready = 0

    def outputs(self, inp):
        if self.mode == 0:
            return {"s_tready": inp["m_tready"], "m_tvalid": inp["s_tvalid"],
                    "m_tdata": inp["s_tdata"], "m_tlast": inp["s_tlast"]}
        if self.mode == 1:
            s_tready = int(not self.valid or inp["m_tready"])
        else:
            s_tready = self.ready
        return {"s_tready": s_tready, "m_tvalid": self.valid, "m_tdata": self.data, "m_tlast": self.last}

    def tick(self, inp):
        if self.mode == 0:
            return
        if self.mode == 1:
            s_tready = not self.valid or inp["m_tready"]
            if s_tready:
                self.data, self.last = inp["s_tdata"], inp["s_tlast"]
            if inp["rst"]:
                self.valid = 0
            elif s_tready:
                self.valid = inp["s_tvalid"]
            return
        accept = inp["s_tvalid"] and self.ready
        advance = not self.valid or inp["m_tready"]
        ready, skid_valid = self.ready, self.skid_valid
        # data registers (no reset)
        if advance:
            self.data = self.skid_data if skid_valid else inp["s_tdata"]
            self.last = self.skid_last if skid_valid else inp["s_tlast"]
        if ready:
            self.skid_data, self.skid_last = inp["s_tdata"], inp["s_tlast"]
        # control registers
        if inp["rst"]:
            self.valid = self.skid_valid = self.ready = 0
        elif advance:
            self.valid = int(skid_valid or accept)
            self.skid_valid = 0
            self.ready = 1
        else:
            self.skid_valid = int(skid_valid or accept)
            self.ready = int(not (skid_valid or accept))


def reference(beats):
    """What the block does to a stream: nothing."""
    return list(beats)
