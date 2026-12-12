// -----------------------------------------------------------------------------
// axis_async_fifo: dual-clock AXI4-Stream FIFO, first-word-fall-through.
//
// The write side runs on s_clk and the read side on m_clk. The clocks can have
// any frequency and phase relation. Each side keeps a binary pointer one bit
// wider than the address and a Gray-coded copy of it in a register. Only the
// Gray copies cross to the other domain, through sync_2ff, so the other side
// always sees a pointer value that was really held. A pointer that arrives
// late makes the write side see the FIFO fuller than it is and the read side
// see it emptier than it is, so nothing is overwritten or read twice.
// (C. E. Cummings, "Simulation and Synthesis Techniques for Asynchronous FIFO
// Design", SNUG 2002.)
//
// The full and empty flags are registers, computed from the next pointer value.
// The data is kept in ram_sdp, and its read register is the output register of
// the FIFO (fifo_fwft_ctrl), as in axis_fifo.
//
// Parameters
//   DATA_W        width of tdata in bits
//   DEPTH         number of items in the memory, a power of two, 4 or more
//   RAM_STYLE     "auto", "block" or "distributed" (ram_style attribute)
//   OUT_REG       1 adds the RAM output register (one more m_clk of latency)
//   SYNC_STAGES   flip-flops per synchroniser, 2 or more
//
// Counts
//   s_count  items the write side believes are in the memory (0 to DEPTH). It
//            is never lower than the true number.
//   m_count  items the read side can see in the memory (0 to DEPTH), not
//            counting the item or two in the output registers. It is never
//            higher than the true number.
//
// Reset
//   s_rst is synchronous to s_clk and m_rst to m_clk. A reset empties the FIFO
//   only when both sides are reset together: the two resets must overlap for at
//   least SYNC_STAGES + 2 clocks of the slower clock. They can start and end in
//   any order. Items accepted after s_rst goes low are kept. Between the start
//   of the first reset and the end of m_rst the output is not meaningful.
//
// Timing constraints
//   The only paths between the clocks are wr_gray_r -> u_sync_wr and
//   rd_gray_r -> u_sync_rd, plus the memory itself. See the README for example
//   set_max_delay -datapath_only lines.
// -----------------------------------------------------------------------------
`default_nettype none

module axis_async_fifo #(
    parameter DATA_W      = 8,
    parameter DEPTH       = 16,
    parameter RAM_STYLE   = "auto",
    parameter OUT_REG     = 0,
    parameter SYNC_STAGES = 2
) (
    // write side
    input  wire                   s_clk,
    input  wire                   s_rst,
    input  wire [DATA_W-1:0]      s_tdata,
    input  wire                   s_tlast,
    input  wire                   s_tvalid,
    output wire                   s_tready,
    output wire [$clog2(DEPTH):0] s_count,

    // read side
    input  wire                   m_clk,
    input  wire                   m_rst,
    output wire [DATA_W-1:0]      m_tdata,
    output wire                   m_tlast,
    output wire                   m_tvalid,
    input  wire                   m_tready,
    output wire [$clog2(DEPTH):0] m_count
);

    localparam ADDR_W = $clog2(DEPTH);
    localparam PW     = ADDR_W + 1;            // pointer width

    localparam [PW-1:0] P_ZERO = {PW{1'b0}};

    // ---- write side (s_clk) -------------------------------------------------
    reg  [PW-1:0] wr_bin_r;
    reg  [PW-1:0] wr_gray_r;
    reg           ready_r;
    reg  [PW-1:0] s_count_r;

    wire [PW-1:0] rd_gray_s;                   // read pointer, seen from s_clk
    wire [PW-1:0] rd_bin_s;

    wire          wr_en        = s_tvalid && ready_r;
    wire [PW-1:0] wr_bin_next  = wr_bin_r + {{ADDR_W{1'b0}}, wr_en};
    wire [PW-1:0] wr_gray_next = wr_bin_next ^ (wr_bin_next >> 1);
    // Full: the pointers are DEPTH apart, which in Gray code means the top two
    // bits differ and the rest are equal.
    wire          full_next    = (wr_gray_next == {~rd_gray_s[PW-1:PW-2], rd_gray_s[PW-3:0]});

    always @(posedge s_clk) begin
        if (s_rst) begin
            wr_bin_r  <= P_ZERO;
            wr_gray_r <= P_ZERO;
            ready_r   <= 1'b0;
            s_count_r <= P_ZERO;
        end else begin
            wr_bin_r  <= wr_bin_next;
            wr_gray_r <= wr_gray_next;
            ready_r   <= !full_next;
            s_count_r <= wr_bin_next - rd_bin_s;
        end
    end

    assign s_tready = ready_r;
    assign s_count  = s_count_r;

    // ---- read side (m_clk) --------------------------------------------------
    reg  [PW-1:0] rd_bin_r;
    reg  [PW-1:0] rd_gray_r;
    reg           empty_r;
    reg  [PW-1:0] m_count_r;

    wire [PW-1:0] wr_gray_m;                   // write pointer, seen from m_clk
    wire [PW-1:0] wr_bin_m;

    wire          ram_re;
    wire          ram_regce;
    wire [PW-1:0] rd_bin_next  = rd_bin_r + {{ADDR_W{1'b0}}, ram_re};
    wire [PW-1:0] rd_gray_next = rd_bin_next ^ (rd_bin_next >> 1);
    wire          empty_next   = (rd_gray_next == wr_gray_m);

    always @(posedge m_clk) begin
        if (m_rst) begin
            rd_bin_r  <= P_ZERO;
            rd_gray_r <= P_ZERO;
            empty_r   <= 1'b1;
            m_count_r <= P_ZERO;
        end else begin
            rd_bin_r  <= rd_bin_next;
            rd_gray_r <= rd_gray_next;
            empty_r   <= empty_next;
            m_count_r <= wr_bin_m - rd_bin_next;
        end
    end

    assign m_count = m_count_r;

    // ---- clock-domain crossings ----------------------------------------------
    sync_2ff #(.W(PW), .STAGES(SYNC_STAGES), .INIT(0)) u_sync_rd (
        .clk (s_clk),
        .d   (rd_gray_r),
        .q   (rd_gray_s)
    );

    sync_2ff #(.W(PW), .STAGES(SYNC_STAGES), .INIT(0)) u_sync_wr (
        .clk (m_clk),
        .d   (wr_gray_r),
        .q   (wr_gray_m)
    );

    gray2bin #(.W(PW)) u_g2b_rd (.gray(rd_gray_s), .bin(rd_bin_s));
    gray2bin #(.W(PW)) u_g2b_wr (.gray(wr_gray_m), .bin(wr_bin_m));

    // ---- memory and output registers --------------------------------------------
    // A word is read only after its write pointer has crossed to m_clk, which is
    // at least SYNC_STAGES clocks after the write, so the memory never sees a
    // read and a write of the same word at the same time (RDW_MODE 2).
    ram_sdp #(
        .DATA_W    (DATA_W + 1),
        .ADDR_W    (ADDR_W),
        .BYTE_W    (DATA_W + 1),
        .OUT_REG   (OUT_REG),
        .RDW_MODE  (2),
        .RAM_STYLE (RAM_STYLE)
    ) u_ram (
        .wr_clk (s_clk),
        .we     (wr_en),
        .waddr  (wr_bin_r[ADDR_W-1:0]),
        .wdata  ({s_tlast, s_tdata}),
        .rd_clk (m_clk),
        .re     (ram_re),
        .regce  (ram_regce),
        .raddr  (rd_bin_r[ADDR_W-1:0]),
        .rdata  ({m_tlast, m_tdata})
    );

    fifo_fwft_ctrl #(
        .OUT_REG (OUT_REG)
    ) u_fwft (
        .clk       (m_clk),
        .rst       (m_rst),
        .ram_empty (empty_r),
        .ram_re    (ram_re),
        .ram_regce (ram_regce),
        .m_tvalid  (m_tvalid),
        .m_tready  (m_tready)
    );

endmodule

`default_nettype wire
