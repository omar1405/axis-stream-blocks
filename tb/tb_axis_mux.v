// Vector-replay testbench for axis_mux (see replay.vh).
//   stim  = {m_tready, sel, s_tvalid, s_tlast, s_tdata, rst}
//   obs   = {s_tready, m_tvalid, m_tlast, m_tdata}
`timescale 1ns/1ps

module tb_axis_mux;
    parameter DATA_W   = 8;
    parameter PORTS    = 4;
    parameter REG_MODE = 1;

    localparam SW    = $clog2(PORTS);
    localparam DW    = PORTS * DATA_W;
    localparam IN_W  = DW + 2 * PORTS + SW + 2;
    localparam OUT_W = DATA_W + 2 + PORTS;

`include "replay.vh"

    wire             rst      = stim[0];
    wire [DW-1:0]    s_tdata  = stim[1 +: DW];
    wire [PORTS-1:0] s_tlast  = stim[1 + DW +: PORTS];
    wire [PORTS-1:0] s_tvalid = stim[1 + DW + PORTS +: PORTS];
    wire [SW-1:0]    sel      = stim[1 + DW + 2*PORTS +: SW];
    wire             m_tready = stim[IN_W-1];

    wire [DATA_W-1:0] m_tdata;
    wire              m_tlast;
    wire              m_tvalid;
    wire [PORTS-1:0]  s_tready;

    axis_mux #(.DATA_W(DATA_W), .PORTS(PORTS), .REG_MODE(REG_MODE)) dut (
        .clk(clk), .rst(rst), .sel(sel),
        .s_tdata(s_tdata), .s_tlast(s_tlast), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .m_tdata(m_tdata), .m_tlast(m_tlast), .m_tvalid(m_tvalid), .m_tready(m_tready)
    );

    assign obs  = {s_tready, m_tvalid, m_tlast, m_tdata};
    assign care = {{(PORTS+1){1'b1}}, {(DATA_W+1){exp_v[DATA_W+1]}}};

    assign in_xfer  = |(s_tvalid & s_tready) && !rst;
    assign out_xfer = m_tvalid && m_tready;
endmodule
