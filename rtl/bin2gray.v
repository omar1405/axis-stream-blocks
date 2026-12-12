// -----------------------------------------------------------------------------
// bin2gray: binary to Gray code. Combinational.
//
// Consecutive binary values give Gray codes that differ in exactly one bit, also
// across the wrap from 2**W - 1 to 0, so a Gray-coded counter can be sampled in
// another clock domain without ever being seen at a value it did not hold.
//
// Parameters
//   W   width in bits, 1 or more
// -----------------------------------------------------------------------------
`default_nettype none

module bin2gray #(
    parameter W = 4
) (
    input  wire [W-1:0] bin,
    output wire [W-1:0] gray
);

    assign gray = bin ^ (bin >> 1);

endmodule

`default_nettype wire
