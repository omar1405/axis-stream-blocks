// Vector-replay testbench for axis_arbiter (see replay.vh).
//   stim  = {m_tready, s_tvalid, s_tlast, s_tdata, rst}
//   obs   = {s_tready, m_tvalid, m_tid, m_tlast, m_tdata}
`timescale 1ns/1ps

module tb_axis_arbiter;
    parameter DATA_W   = 8;
    parameter PORTS    = 4;
    parameter REG_MODE = 1;

    localparam IW    = $clog2(PORTS);
    localparam DW    = PORTS * DATA_W;
    localparam IN_W  = DW + 2 * PORTS + 2;
    localparam OUT_W = DATA_W + 2 + IW + PORTS;

`include "replay.vh"

    wire             rst      = stim[0];
    wire [DW-1:0]    s_tdata  = stim[1 +: DW];
    wire [PORTS-1:0] s_tlast  = stim[1 + DW +: PORTS];
    wire [PORTS-1:0] s_tvalid = stim[1 + DW + PORTS +: PORTS];
    wire             m_tready = stim[IN_W-1];

    wire [DATA_W-1:0] m_tdata;
    wire              m_tlast;
    wire [IW-1:0]     m_tid;
    wire              m_tvalid;
    wire [PORTS-1:0]  s_tready;

    axis_arbiter #(.DATA_W(DATA_W), .PORTS(PORTS), .REG_MODE(REG_MODE)) dut (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tlast(s_tlast), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .m_tdata(m_tdata), .m_tlast(m_tlast), .m_tid(m_tid), .m_tvalid(m_tvalid),
        .m_tready(m_tready)
    );

    wire exp_valid = exp_v[DATA_W + 1 + IW];

    assign obs  = {s_tready, m_tvalid, m_tid, m_tlast, m_tdata};
    assign care = {{(PORTS+1){1'b1}}, {(DATA_W+1+IW){exp_valid}}};

    assign in_xfer  = |(s_tvalid & s_tready) && !rst;
    assign out_xfer = m_tvalid && m_tready;
endmodule
