// -----------------------------------------------------------------------------
// ram_tdp: true dual-port RAM (two independent read/write ports), inferred.
//
// Each port has its own clock, enable, write-enable lanes, address and data.
// A port does something only when its `en` is high: it writes the lanes selected
// by `we` and updates its read register according to RDW_MODE. The optional
// output register (OUT_REG = 1) is loaded when `regce` is high.
//
// Parameters
//   DATA_W     word width in bits, a multiple of BYTE_W
//   ADDR_W     address width; the memory has 2**ADDR_W words
//   BYTE_W     bits per write-enable lane (8 or 9 for block RAM byte enables;
//              set BYTE_W = DATA_W for a single write enable)
//   OUT_REG    0: read latency 1 clock.  1: read latency 2 clocks
//   RDW_MODE   what a port's own `dout` shows on a cycle in which it writes:
//                0  read-first: the word as it was before the write
//                1  write-first: the new data on the written lanes, the stored
//                   data on the other lanes
//                2  no-change: `dout` keeps its previous value
//   RAM_STYLE  value of the ram_style attribute on the array ("auto", "block")
//   INIT_FILE  optional $readmemh file with the initial contents ("" = none)
//
// When one port writes a word while the other port reads or writes the same
// word on the same clock edge (or within the same instant on unrelated clocks)
// the result depends on the device. Do not rely on it.
// -----------------------------------------------------------------------------
`default_nettype none

module ram_tdp #(
    parameter DATA_W    = 32,
    parameter ADDR_W    = 10,
    parameter BYTE_W    = 8,
    parameter OUT_REG   = 0,
    parameter RDW_MODE  = 0,
    /* verilator lint_off UNUSEDPARAM */  // used only in the ram_style attribute
    parameter RAM_STYLE = "auto",
    /* verilator lint_on UNUSEDPARAM */
    parameter INIT_FILE = ""
) (
    input  wire                     clk_a,
    input  wire                     en_a,
    input  wire [DATA_W/BYTE_W-1:0] we_a,
    input  wire                     regce_a,
    input  wire [ADDR_W-1:0]        addr_a,
    input  wire [DATA_W-1:0]        din_a,
    output wire [DATA_W-1:0]        dout_a,

    input  wire                     clk_b,
    input  wire                     en_b,
    input  wire [DATA_W/BYTE_W-1:0] we_b,
    input  wire                     regce_b,
    input  wire [ADDR_W-1:0]        addr_b,
    input  wire [DATA_W-1:0]        din_b,
    output wire [DATA_W-1:0]        dout_b
);

    localparam NB = DATA_W / BYTE_W;

    // Both ports write this array, each on its own clock.
    /* verilator lint_off MULTIDRIVEN */
    (* ram_style = RAM_STYLE *)
    reg [DATA_W-1:0] mem [0:(1 << ADDR_W) - 1];
    /* verilator lint_on MULTIDRIVEN */

    generate
        if (INIT_FILE != "") begin : g_init
            initial $readmemh(INIT_FILE, mem);
        end
    endgenerate

    reg [DATA_W-1:0] qa;
    reg [DATA_W-1:0] qb;

    genvar b;
    generate
        // Write ports: one always block per write-enable lane.
        for (b = 0; b < NB; b = b + 1) begin : g_wr
            always @(posedge clk_a) begin
                if (en_a && we_a[b])
                    mem[addr_a][b*BYTE_W +: BYTE_W] <= din_a[b*BYTE_W +: BYTE_W];
            end

            always @(posedge clk_b) begin
                if (en_b && we_b[b])
                    mem[addr_b][b*BYTE_W +: BYTE_W] <= din_b[b*BYTE_W +: BYTE_W];
            end
        end

        // Read registers.
        if (RDW_MODE == 0) begin : g_read_first
            always @(posedge clk_a) begin
                if (en_a)
                    qa <= mem[addr_a];
            end

            always @(posedge clk_b) begin
                if (en_b)
                    qb <= mem[addr_b];
            end
        end else if (RDW_MODE == 1) begin : g_write_first
            for (b = 0; b < NB; b = b + 1) begin : g_lane
                always @(posedge clk_a) begin
                    if (en_a)
                        qa[b*BYTE_W +: BYTE_W] <= we_a[b] ? din_a[b*BYTE_W +: BYTE_W]
                                                          : mem[addr_a][b*BYTE_W +: BYTE_W];
                end

                always @(posedge clk_b) begin
                    if (en_b)
                        qb[b*BYTE_W +: BYTE_W] <= we_b[b] ? din_b[b*BYTE_W +: BYTE_W]
                                                          : mem[addr_b][b*BYTE_W +: BYTE_W];
                end
            end
        end else begin : g_no_change
            always @(posedge clk_a) begin
                if (en_a && !(|we_a))
                    qa <= mem[addr_a];
            end

            always @(posedge clk_b) begin
                if (en_b && !(|we_b))
                    qb <= mem[addr_b];
            end
        end

        // Optional output registers.
        if (OUT_REG != 0) begin : g_outreg
            reg [DATA_W-1:0] qa2;
            reg [DATA_W-1:0] qb2;

            always @(posedge clk_a) begin
                if (regce_a)
                    qa2 <= qa;
            end

            always @(posedge clk_b) begin
                if (regce_b)
                    qb2 <= qb;
            end

            assign dout_a = qa2;
            assign dout_b = qb2;
        end else begin : g_no_outreg
            wire unused_regce = regce_a | regce_b;
            assign dout_a = qa;
            assign dout_b = qb;
        end
    endgenerate

endmodule

`default_nettype wire
