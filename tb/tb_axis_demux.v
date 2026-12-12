// Vector-replay testbench for axis_demux (see replay.vh).
//   stim  = {m_tready, sel, s_tvalid, s_tlast, s_tdata, rst}
//   obs   = {s_tready, m_tvalid, m_tlast, m_tdata}
`timescale 1ns/1ps

module tb_axis_demux;
    parameter DATA_W   = 8;
    parameter PORTS    = 4;
    parameter REG_MODE = 1;

    localparam SW    = $clog2(PORTS);
    localparam DW    = PORTS * DATA_W;
    localparam IN_W  = DATA_W + 3 + SW + PORTS;
    localparam OUT_W = DW + 2 * PORTS + 1;

`include "replay.vh"

    wire              rst      = stim[0];
    wire [DATA_W-1:0] s_tdata  = stim[1 +: DATA_W];
    wire              s_tlast  = stim[DATA_W+1];
    wire              s_tvalid = stim[DATA_W+2];
    wire [SW-1:0]     sel      = stim[DATA_W+3 +: SW];
    wire [PORTS-1:0]  m_tready = stim[DATA_W+3+SW +: PORTS];

    wire [DW-1:0]    m_tdata;
    wire [PORTS-1:0] m_tlast;
    wire [PORTS-1:0] m_tvalid;
    wire             s_tready;

    axis_demux #(.DATA_W(DATA_W), .PORTS(PORTS), .REG_MODE(REG_MODE)) dut (
        .clk(clk), .rst(rst), .sel(sel),
        .s_tdata(s_tdata), .s_tlast(s_tlast), .s_tvalid(s_tvalid), .s_tready(s_tready),
        .m_tdata(m_tdata), .m_tlast(m_tlast), .m_tvalid(m_tvalid), .m_tready(m_tready)
    );

    assign obs = {s_tready, m_tvalid, m_tlast, m_tdata};

    wire [PORTS-1:0] exp_valid = exp_v[DW + PORTS +: PORTS];

    genvar g;
    generate
        for (g = 0; g < PORTS; g = g + 1) begin : g_care
            assign care[g*DATA_W +: DATA_W] = {DATA_W{exp_valid[g]}};
            assign care[DW + g]             = exp_valid[g];
        end
    endgenerate
    assign care[OUT_W-1 -: PORTS + 1] = {(PORTS+1){1'b1}};

    assign in_xfer  = s_tvalid && s_tready && !rst;
    assign out_xfer = |(m_tvalid & m_tready);
endmodule
