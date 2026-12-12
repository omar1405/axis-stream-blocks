// -----------------------------------------------------------------------------
// gray2bin: Gray code to binary. Combinational.
//
// Bit i of the binary value is the XOR of Gray bits W-1 down to i, so the depth
// is a W-input XOR. Register the result before using it in arithmetic.
//
// Parameters
//   W   width in bits, 1 or more
// -----------------------------------------------------------------------------
`default_nettype none

module gray2bin #(
    parameter W = 4
) (
    input  wire [W-1:0] gray,
    output wire [W-1:0] bin
);

    genvar i;
    generate
        for (i = 0; i < W; i = i + 1) begin : g_bit
            assign bin[i] = ^gray[W-1:i];
        end
    endgenerate

endmodule

`default_nettype wire
