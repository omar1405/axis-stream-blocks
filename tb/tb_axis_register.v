// Vector-replay testbench for axis_register (see replay.vh).
//   stim  = {m_tready, s_tvalid, s_tlast, s_tdata, rst}
//   obs   = {s_tready, m_tvalid, m_tlast, m_tdata}
`timescale 1ns/1ps

module tb_axis_register;
    parameter DATA_W = 8;
    parameter MODE   = 2;

    localparam IN_W  = DATA_W + 4;
    localparam OUT_W = DATA_W + 3;

`include "replay.vh"

    wire              rst      = stim[0];
    wire [DATA_W-1:0] s_tdata  = stim[1 +: DATA_W];
    wire              s_tlast  = stim[DATA_W+1];
    wire              s_tvalid = stim[DATA_W+2];
    wire              m_tready = stim[DATA_W+3];

    wire [DATA_W-1:0] m_tdata;
    wire              m_tlast;
    wire              m_tvalid;
    wire              s_tready;

    axis_register #(.DATA_W(DATA_W), .MODE(MODE)) dut (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tlast(s_tlast), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .m_tdata(m_tdata), .m_tlast(m_tlast), .m_tvalid(m_tvalid), .m_tready(m_tready)
    );

    assign obs  = {s_tready, m_tvalid, m_tlast, m_tdata};
    // tdata and tlast are compared only while tvalid is expected high
    assign care = {2'b11, {(DATA_W+1){exp_v[DATA_W+1]}}};

    assign in_xfer  = s_tvalid && s_tready && !rst;
    assign out_xfer = m_tvalid && m_tready;
endmodule
