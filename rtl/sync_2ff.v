// -----------------------------------------------------------------------------
// sync_2ff: flip-flop synchroniser for a signal that comes from another clock
// domain.
//
// Each bit goes through STAGES flip-flops clocked by `clk`. The flip-flops
// carry the ASYNC_REG attribute, which tells Vivado to place them next to each
// other and to keep them out of shift-register primitives. The flip-flops have
// no reset; they power up to INIT.
//
// A multi-bit input is only safe when at most one bit changes at a time (a
// Gray-coded counter) or when the receiver uses it only after a handshake.
// The source must be a register in the sending domain, not logic.
//
// Parameters
//   W        width in bits
//   STAGES   number of flip-flops per bit, 2 or more
//   INIT     power-up value of every flip-flop, 0 or 1
// -----------------------------------------------------------------------------
`default_nettype none

module sync_2ff #(
    parameter W      = 1,
    parameter STAGES = 2,
    parameter INIT   = 0
) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);

    localparam INIT_BIT = (INIT != 0) ? 1'b1 : 1'b0;

    (* ASYNC_REG = "TRUE" *)
    reg [W*STAGES-1:0] sr;

    initial sr = {(W*STAGES){INIT_BIT}};

    always @(posedge clk)
        sr <= {sr[W*(STAGES-1)-1:0], d};

    assign q = sr[W*STAGES-1 -: W];

endmodule

`default_nettype wire
