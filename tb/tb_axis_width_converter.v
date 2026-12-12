// Vector-replay testbench for axis_width_converter (see replay.vh).
//   stim  = {m_tready, s_tvalid, s_tlast, s_tkeep, s_tdata, rst}
//   obs   = {s_tready, m_tvalid, m_tlast, m_tkeep, m_tdata}
// A byte lane of m_tdata is compared only when its tkeep bit is expected high.
`timescale 1ns/1ps

module tb_axis_width_converter;
    parameter S_BYTES = 4;
    parameter M_BYTES = 8;
    parameter BYTE_W  = 8;

    localparam SW    = S_BYTES * BYTE_W;
    localparam MW    = M_BYTES * BYTE_W;
    localparam IN_W  = SW + S_BYTES + 4;
    localparam OUT_W = MW + M_BYTES + 3;

`include "replay.vh"

    wire               rst      = stim[0];
    wire [SW-1:0]      s_tdata  = stim[1 +: SW];
    wire [S_BYTES-1:0] s_tkeep  = stim[1 + SW +: S_BYTES];
    wire               s_tlast  = stim[1 + SW + S_BYTES];
    wire               s_tvalid = stim[2 + SW + S_BYTES];
    wire               m_tready = stim[3 + SW + S_BYTES];

    wire [MW-1:0]      m_tdata;
    wire [M_BYTES-1:0] m_tkeep;
    wire               m_tlast;
    wire               m_tvalid;
    wire               s_tready;

    axis_width_converter #(.S_BYTES(S_BYTES), .M_BYTES(M_BYTES), .BYTE_W(BYTE_W)) dut (
        .clk(clk), .rst(rst),
        .s_tdata(s_tdata), .s_tkeep(s_tkeep), .s_tlast(s_tlast), .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .m_tdata(m_tdata), .m_tkeep(m_tkeep), .m_tlast(m_tlast), .m_tvalid(m_tvalid),
        .m_tready(m_tready)
    );

    assign obs = {s_tready, m_tvalid, m_tlast, m_tkeep, m_tdata};

    wire               exp_valid = exp_v[MW + M_BYTES + 1];
    wire [M_BYTES-1:0] exp_keep  = exp_v[MW +: M_BYTES];

    genvar b;
    generate
        for (b = 0; b < M_BYTES; b = b + 1) begin : g_care
            assign care[b*BYTE_W +: BYTE_W] = {BYTE_W{exp_valid && exp_keep[b]}};
        end
    endgenerate
    assign care[MW +: M_BYTES + 1] = {(M_BYTES+1){exp_valid}};
    assign care[OUT_W-1 -: 2]      = 2'b11;

    assign in_xfer  = s_tvalid && s_tready && !rst;
    assign out_xfer = m_tvalid && m_tready;
endmodule
