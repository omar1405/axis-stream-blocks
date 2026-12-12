// -----------------------------------------------------------------------------
// axis_arbiter: K AXI4-Stream inputs merged into one output by a round-robin
// arbiter that holds the grant until tlast.
//
// One input owns the output at a time. The grant moves only between packets:
//   * when the last beat of a packet is taken and another input is waiting, the
//     grant goes to the next waiting input after the current one (round robin),
//   * when the granted input is idle between packets and another input is
//     waiting, the grant goes to that input,
//   * otherwise the grant stays where it is (parked), so a single active input
//     never loses a clock between its packets.
// The grant is a register. `m_tid` tells which input a beat came from.
//
// Parameters
//   DATA_W     width of tdata in bits
//   PORTS      number of inputs K, 2 or more
//   REG_MODE   output register: 1 forward registered, 2 skid buffer
//              (see axis_register)
//
// Port packing: input i uses s_tvalid[i], s_tready[i], s_tlast[i] and
// s_tdata[i*DATA_W +: DATA_W]. Latency 1 clock on the granted input (2 clocks
// when the grant has to move first), one beat per clock.
// -----------------------------------------------------------------------------
`default_nettype none

module axis_arbiter #(
    parameter DATA_W   = 8,
    parameter PORTS    = 4,
    parameter REG_MODE = 1
) (
    input  wire                     clk,
    input  wire                     rst,

    input  wire [PORTS*DATA_W-1:0]  s_tdata,
    input  wire [PORTS-1:0]         s_tlast,
    input  wire [PORTS-1:0]         s_tvalid,
    output wire [PORTS-1:0]         s_tready,

    output wire [DATA_W-1:0]        m_tdata,
    output wire                     m_tlast,
    output wire [$clog2(PORTS)-1:0] m_tid,
    output wire                     m_tvalid,
    input  wire                     m_tready
);

    localparam IW = $clog2(PORTS);

    reg [IW-1:0] grant_r;    // input that owns the output
    reg          in_pkt_r;   // between the first and the last beat of a packet

    // Granted input, as a one-hot vector and as a multiplexed stream.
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
            if (grant_r == i[IW-1:0]) begin
                onehot[i] = 1'b1;
                mux_data  = s_tdata[i*DATA_W +: DATA_W];
                mux_last  = s_tlast[i];
                mux_valid = s_tvalid[i];
            end
        end
    end

    // Round robin: the first waiting input after the granted one, wrapping.
    wire [PORTS-1:0] others = s_tvalid & ~onehot;
    reg  [IW-1:0]    pick;
    integer          j;

    always @* begin
        pick = grant_r;
        for (j = PORTS - 1; j >= 0; j = j - 1)       // lowest waiting input
            if (others[j])
                pick = j[IW-1:0];
        for (j = PORTS - 1; j >= 0; j = j - 1)       // lowest waiting input above the grant
            if (others[j] && (j[IW-1:0] > grant_r))
                pick = j[IW-1:0];
    end

    wire reg_ready;
    wire xfer   = mux_valid && reg_ready;
    wire rearb  = (xfer && mux_last) || (!in_pkt_r && !mux_valid);

    always @(posedge clk) begin
        if (rst) begin
            grant_r  <= {IW{1'b0}};
            in_pkt_r <= 1'b0;
        end else begin
            if (rearb)
                grant_r <= pick;
            if (xfer)
                in_pkt_r <= !mux_last;
        end
    end

    assign s_tready = reg_ready ? onehot : {PORTS{1'b0}};

    axis_register #(
        .DATA_W (DATA_W + IW),
        .MODE   (REG_MODE)
    ) u_reg (
        .clk      (clk),
        .rst      (rst),
        .s_tdata  ({grant_r, mux_data}),
        .s_tlast  (mux_last),
        .s_tvalid (mux_valid),
        .s_tready (reg_ready),
        .m_tdata  ({m_tid, m_tdata}),
        .m_tlast  (m_tlast),
        .m_tvalid (m_tvalid),
        .m_tready (m_tready)
    );

endmodule

`default_nettype wire
