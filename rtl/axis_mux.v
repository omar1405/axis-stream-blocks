// -----------------------------------------------------------------------------
// axis_mux: K AXI4-Stream inputs, one output, selected by `sel`.
//
// `sel` is looked at only between packets. Once the first beat of a packet has
// been taken, the multiplexer stays on that input until the beat with tlast has
// been taken, so a packet is never cut or mixed with another one. Inputs that
// are not selected see s_tready low.
//
// The output goes through an axis_register, so tdata, tlast and tvalid are
// registered.
//
// Parameters
//   DATA_W     width of tdata in bits
//   PORTS      number of inputs K, 2 or more
//   REG_MODE   output register: 1 forward registered, 2 skid buffer
//              (see axis_register)
//
// Port packing: input i uses s_tvalid[i], s_tready[i], s_tlast[i] and
// s_tdata[i*DATA_W +: DATA_W]. A `sel` value of PORTS or more selects nothing.
// Latency 1 clock, one beat per clock.
// -----------------------------------------------------------------------------
`default_nettype none

module axis_mux #(
    parameter DATA_W   = 8,
    parameter PORTS    = 4,
    parameter REG_MODE = 1
) (
    input  wire                     clk,
    input  wire                     rst,

    input  wire [$clog2(PORTS)-1:0] sel,

    input  wire [PORTS*DATA_W-1:0]  s_tdata,
    input  wire [PORTS-1:0]         s_tlast,
    input  wire [PORTS-1:0]         s_tvalid,
    output wire [PORTS-1:0]         s_tready,

    output wire [DATA_W-1:0]        m_tdata,
    output wire                     m_tlast,
    output wire                     m_tvalid,
    input  wire                     m_tready
);

    localparam SW = $clog2(PORTS);

    reg          in_pkt_r;    // between the first and the last beat of a packet
    reg [SW-1:0] cur_sel_r;   // input that owns the packet

    wire [SW-1:0] eff_sel = in_pkt_r ? cur_sel_r : sel;

    // Selected input, as a one-hot vector and as a multiplexed stream.
    reg [PORTS-1:0]  onehot;
    reg [DATA_W-1:0] mux_data;
    reg              mux_last;
    reg              mux_valid;
    integer          i;

    always @* begin
        onehot    = {PORTS{1'b0}};
        mux_data  = {DATA_W{1'b0}};
        mux_last  = 1'b0;
        mux_valid = 1'b0;
        for (i = 0; i < PORTS; i = i + 1) begin
            if (eff_sel == i[SW-1:0]) begin
                onehot[i] = 1'b1;
                mux_data  = s_tdata[i*DATA_W +: DATA_W];
                mux_last  = s_tlast[i];
                mux_valid = s_tvalid[i];
            end
        end
    end

    wire reg_ready;
    wire xfer = mux_valid && reg_ready;

    always @(posedge clk) begin
        if (rst) begin
            in_pkt_r <= 1'b0;
        end else if (xfer) begin
            in_pkt_r <= !mux_last;
        end
    end

    always @(posedge clk) begin
        if (xfer)
            cur_sel_r <= eff_sel;
    end

    assign s_tready = reg_ready ? onehot : {PORTS{1'b0}};

    axis_register #(
        .DATA_W (DATA_W),
        .MODE   (REG_MODE)
    ) u_reg (
        .clk      (clk),
        .rst      (rst),
        .s_tdata  (mux_data),
        .s_tlast  (mux_last),
        .s_tvalid (mux_valid),
        .s_tready (reg_ready),
        .m_tdata  (m_tdata),
        .m_tlast  (m_tlast),
        .m_tvalid (m_tvalid),
        .m_tready (m_tready)
    );

endmodule

`default_nettype wire
