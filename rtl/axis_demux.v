// -----------------------------------------------------------------------------
// axis_demux: one AXI4-Stream input, K outputs, selected by `sel`.
//
// `sel` is looked at only between packets. Once the first beat of a packet has
// been taken, the demultiplexer keeps sending to that output until the beat
// with tlast has been taken, so a packet always arrives whole on one output.
//
// Every output has its own axis_register, so each output is registered and a
// stalled output does not hold up a packet that goes to another output.
//
// Parameters
//   DATA_W     width of tdata in bits
//   PORTS      number of outputs K, 2 or more
//   REG_MODE   output registers: 1 forward registered, 2 skid buffer
//              (see axis_register)
//
// Port packing: output i uses m_tvalid[i], m_tready[i], m_tlast[i] and
// m_tdata[i*DATA_W +: DATA_W]. With a `sel` value of PORTS or more the input
// waits (s_tready low). Latency 1 clock, one beat per clock.
// -----------------------------------------------------------------------------
`default_nettype none

module axis_demux #(
    parameter DATA_W   = 8,
    parameter PORTS    = 4,
    parameter REG_MODE = 1
) (
    input  wire                     clk,
    input  wire                     rst,

    input  wire [$clog2(PORTS)-1:0] sel,

    input  wire [DATA_W-1:0]        s_tdata,
    input  wire                     s_tlast,
    input  wire                     s_tvalid,
    output wire                     s_tready,

    output wire [PORTS*DATA_W-1:0]  m_tdata,
    output wire [PORTS-1:0]         m_tlast,
    output wire [PORTS-1:0]         m_tvalid,
    input  wire [PORTS-1:0]         m_tready
);

    localparam SW = $clog2(PORTS);

    reg          in_pkt_r;    // between the first and the last beat of a packet
    reg [SW-1:0] cur_sel_r;   // output that owns the packet

    wire [SW-1:0]    eff_sel = in_pkt_r ? cur_sel_r : sel;
    wire [PORTS-1:0] reg_ready;

    // Ready of the selected output register.
    reg     sel_ready;
    integer i;

    always @* begin
        sel_ready = 1'b0;
        for (i = 0; i < PORTS; i = i + 1)
            if (eff_sel == i[SW-1:0])
                sel_ready = reg_ready[i];
    end

    wire xfer = s_tvalid && sel_ready;

    always @(posedge clk) begin
        if (rst) begin
            in_pkt_r <= 1'b0;
        end else if (xfer) begin
            in_pkt_r <= !s_tlast;
        end
    end

    always @(posedge clk) begin
        if (xfer)
            cur_sel_r <= eff_sel;
    end

    assign s_tready = sel_ready;

    genvar g;
    generate
        for (g = 0; g < PORTS; g = g + 1) begin : g_out
            axis_register #(
                .DATA_W (DATA_W),
                .MODE   (REG_MODE)
            ) u_reg (
                .clk      (clk),
                .rst      (rst),
                .s_tdata  (s_tdata),
                .s_tlast  (s_tlast),
                .s_tvalid (s_tvalid && (eff_sel == g[SW-1:0])),
                .s_tready (reg_ready[g]),
                .m_tdata  (m_tdata[g*DATA_W +: DATA_W]),
                .m_tlast  (m_tlast[g]),
                .m_tvalid (m_tvalid[g]),
                .m_tready (m_tready[g])
            );
        end
    endgenerate

endmodule

`default_nettype wire
