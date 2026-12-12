// Vector-replay testbench for axis_fifo (see replay.vh).
//   stim  = {m_tready, s_drop, s_tvalid, s_tlast, s_tdata, rst}
//   obs   = {pkt_dropped, almost_empty, almost_full, count, s_tready, m_tvalid, m_tlast, m_tdata}
`timescale 1ns/1ps

module tb_axis_fifo;
    parameter DATA_W              = 8;
    parameter DEPTH               = 16;
    parameter OUT_REG             = 0;
    parameter PACKET_MODE         = 0;
    parameter ALMOST_FULL_THRESH  = DEPTH - 1;
    parameter ALMOST_EMPTY_THRESH = 1;

    localparam CNT_W = $clog2(DEPTH) + 1;
    localparam IN_W  = DATA_W + 5;
    localparam OUT_W = DATA_W + 3 + CNT_W + 3;

`include "replay.vh"

    wire              rst      = stim[0];
    wire [DATA_W-1:0] s_tdata  = stim[1 +: DATA_W];
    wire              s_tlast  = stim[DATA_W+1];
    wire              s_tvalid = stim[DATA_W+2];
    wire              s_drop   = stim[DATA_W+3];
    wire              m_tready = stim[DATA_W+4];

    wire [DATA_W-1:0] m_tdata;
    wire              m_tlast;
    wire              m_tvalid;
    wire              s_tready;
    wire [CNT_W-1:0]  count;
    wire              almost_full;
    wire              almost_empty;
    wire              pkt_dropped;

    axis_fifo #(
        .DATA_W(DATA_W), .DEPTH(DEPTH), .OUT_REG(OUT_REG), .PACKET_MODE(PACKET_MODE),
        .ALMOST_FULL_THRESH(ALMOST_FULL_THRESH), .ALMOST_EMPTY_THRESH(ALMOST_EMPTY_THRESH)
    ) dut (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tlast(s_tlast), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .s_drop(s_drop),
        .m_tdata(m_tdata), .m_tlast(m_tlast), .m_tvalid(m_tvalid), .m_tready(m_tready),
        .count(count), .almost_full(almost_full), .almost_empty(almost_empty),
        .pkt_dropped(pkt_dropped)
    );

    assign obs  = {pkt_dropped, almost_empty, almost_full, count, s_tready, m_tvalid, m_tlast, m_tdata};
    assign care = {{(CNT_W+5){1'b1}}, {(DATA_W+1){exp_v[DATA_W+1]}}};

    assign in_xfer  = s_tvalid && s_tready && !rst;
    assign out_xfer = m_tvalid && m_tready;
endmodule
