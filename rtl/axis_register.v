// -----------------------------------------------------------------------------
// axis_register: AXI4-Stream register slice.
//
// Breaks timing paths between two stream blocks without losing throughput.
//
// Parameters
//   DATA_W   width of tdata in bits
//   MODE     0  pass-through: wires only
//            1  forward registered: tdata, tlast and tvalid are registered;
//               s_tready is combinational (m_tready or an empty register)
//            2  fully registered (skid buffer): every output is a register,
//               including s_tready. A second data register (the skid) catches
//               the beat that is already on its way when m_tready goes low.
//
// All modes move one beat per clock when both sides are ready. Latency from
// s to m is 0 clocks in mode 0 and 1 clock in modes 1 and 2.
// -----------------------------------------------------------------------------
`default_nettype none

module axis_register #(
    parameter DATA_W = 8,
    parameter MODE   = 2
) (
    input  wire              clk,
    input  wire              rst,

    input  wire [DATA_W-1:0] s_tdata,
    input  wire              s_tlast,
    input  wire              s_tvalid,
    output wire              s_tready,

    output wire [DATA_W-1:0] m_tdata,
    output wire              m_tlast,
    output wire              m_tvalid,
    input  wire              m_tready
);

    generate
        if (MODE == 0) begin : g_wire
            wire unused = clk | rst;

            assign m_tdata  = s_tdata;
            assign m_tlast  = s_tlast;
            assign m_tvalid = s_tvalid;
            assign s_tready = m_tready;
        end else if (MODE == 1) begin : g_forward
            reg [DATA_W-1:0] data_r;
            reg              last_r;
            reg              valid_r;

            assign s_tready = !valid_r || m_tready;

            always @(posedge clk) begin
                if (rst)
                    valid_r <= 1'b0;
                else if (s_tready)
                    valid_r <= s_tvalid;
            end

            always @(posedge clk) begin
                if (s_tready) begin
                    data_r <= s_tdata;
                    last_r <= s_tlast;
                end
            end

            assign m_tdata  = data_r;
            assign m_tlast  = last_r;
            assign m_tvalid = valid_r;
        end else begin : g_skid
            reg [DATA_W-1:0] data_r;
            reg              last_r;
            reg              valid_r;
            reg [DATA_W-1:0] skid_data_r;
            reg              skid_last_r;
            reg              skid_valid_r;
            reg              ready_r;

            wire accept  = s_tvalid && ready_r;
            wire advance = !valid_r || m_tready;    // output register can load

            always @(posedge clk) begin
                if (rst) begin
                    valid_r      <= 1'b0;
                    skid_valid_r <= 1'b0;
                    ready_r      <= 1'b0;
                end else begin
                    if (advance) begin
                        valid_r      <= skid_valid_r || accept;
                        skid_valid_r <= 1'b0;
                        ready_r      <= 1'b1;
                    end else begin
                        // Output is stalled: a beat accepted now goes to the skid.
                        skid_valid_r <= skid_valid_r || accept;
                        ready_r      <= !(skid_valid_r || accept);
                    end
                end
            end

            always @(posedge clk) begin
                if (ready_r) begin
                    skid_data_r <= s_tdata;
                    skid_last_r <= s_tlast;
                end
                if (advance) begin
                    data_r <= skid_valid_r ? skid_data_r : s_tdata;
                    last_r <= skid_valid_r ? skid_last_r : s_tlast;
                end
            end

            assign m_tdata  = data_r;
            assign m_tlast  = last_r;
            assign m_tvalid = valid_r;
            assign s_tready = ready_r;
        end
    endgenerate

endmodule

`default_nettype wire
