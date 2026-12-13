// Self-checking testbench for ram_tdp (both ports on one clock).
//
// Both ports do random reads and writes with random write-enable lanes. A
// reference written from the rules in the header of ram_tdp.v gives the
// expected dout of each port on every clock. The two ports never touch the
// same word on a clock in which one of them writes, because that result
// depends on the device.
//
// Plusargs: +ops=<n>  +seed=<n>
// Prints "PASS in=<writes> out=<reads>" or "FAIL ...".
`timescale 1ns/1ps

module tb_ram_tdp;
    parameter DATA_W   = 16;
    parameter ADDR_W   = 5;
    parameter BYTE_W   = 8;
    parameter OUT_REG  = 0;
    parameter RDW_MODE = 0;

    localparam NB    = DATA_W / BYTE_W;
    localparam DEPTH = 1 << ADDR_W;

    reg               clk;
    reg  [1:0]        en;
    reg  [1:0]        regce;
    reg  [NB-1:0]     we    [0:1];
    reg  [ADDR_W-1:0] addr  [0:1];
    reg  [DATA_W-1:0] din   [0:1];
    wire [DATA_W-1:0] dout  [0:1];

    ram_tdp #(
        .DATA_W(DATA_W), .ADDR_W(ADDR_W), .BYTE_W(BYTE_W), .OUT_REG(OUT_REG), .RDW_MODE(RDW_MODE)
    ) dut (
        .clk_a(clk), .en_a(en[0]), .we_a(we[0]), .regce_a(regce[0]), .addr_a(addr[0]),
        .din_a(din[0]), .dout_a(dout[0]),
        .clk_b(clk), .en_b(en[1]), .we_b(we[1]), .regce_b(regce[1]), .addr_b(addr[1]),
        .din_b(din[1]), .dout_b(dout[1])
    );

    // ---- reference -------------------------------------------------------------
    reg [DATA_W-1:0] ref_mem [0:DEPTH-1];
    reg [DATA_W-1:0] ref_q  [0:1];
    reg [DATA_W-1:0] ref_q2 [0:1];
    reg [1:0]        ref_qv, ref_q2v;
    reg [DATA_W-1:0] word, old;
    integer          b, p;

    always @(posedge clk) begin
        // read registers first (they see the memory before this clock's writes)
        for (p = 0; p < 2; p = p + 1) begin
            if (regce[p]) begin
                ref_q2[p]  = ref_q[p];
                ref_q2v[p] = ref_qv[p];
            end
            if (en[p]) begin
                old  = ref_mem[addr[p]];
                word = old;
                for (b = 0; b < NB; b = b + 1)
                    if (we[p][b]) word[b*BYTE_W +: BYTE_W] = din[p][b*BYTE_W +: BYTE_W];
                if (RDW_MODE == 0) begin
                    ref_q[p] = old;  ref_qv[p] = 1'b1;
                end else if (RDW_MODE == 1) begin
                    ref_q[p] = word; ref_qv[p] = 1'b1;
                end else if (!(|we[p])) begin
                    ref_q[p] = old;  ref_qv[p] = 1'b1;
                end
            end
        end
        for (p = 0; p < 2; p = p + 1) begin
            if (en[p] && (|we[p])) begin
                word = ref_mem[addr[p]];
                for (b = 0; b < NB; b = b + 1)
                    if (we[p][b]) word[b*BYTE_W +: BYTE_W] = din[p][b*BYTE_W +: BYTE_W];
                ref_mem[addr[p]] = word;
            end
        end
    end

    // ---- stimulus and checks ------------------------------------------------------
    integer ops, seed, n, errors, n_wr, n_rd, base, k;
    reg [31:0] r;
    reg [DATA_W-1:0] exp_d;
    reg              exp_v;

    function [DATA_W-1:0] rand_word;
        input integer dummy;
        integer j;
        reg [DATA_W+31:0] bits;     // room for the last 32-bit draw
        begin
            for (j = 0; j < DATA_W; j = j + 32)
                bits[j +: 32] = $random(seed);
            rand_word = bits[DATA_W-1:0];
        end
    endfunction

    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        ops = 20000; seed = 1;
        if ($value$plusargs("ops=%d", ops)) begin end
        if ($value$plusargs("seed=%d", seed)) begin end
        errors = 0; n_wr = 0; n_rd = 0; base = 0;
        en = 2'b00; regce = 2'b00; ref_qv = 2'b00; ref_q2v = 2'b00;
        we[0] = {NB{1'b0}}; we[1] = {NB{1'b0}}; addr[0] = 0; addr[1] = 0; din[0] = 0; din[1] = 0;

        // give every word a value, half through each port
        for (n = 0; n < DEPTH; n = n + 1) begin
            @(negedge clk);
            en = 2'b00; we[0] = {NB{1'b0}}; we[1] = {NB{1'b0}};
            en[n % 2] = 1'b1; we[n % 2] = {NB{1'b1}};
            addr[n % 2] = n[ADDR_W-1:0]; din[n % 2] = rand_word(0);
        end
        @(negedge clk);
        en = 2'b00; we[0] = {NB{1'b0}}; we[1] = {NB{1'b0}};
        ref_qv = 2'b00; ref_q2v = 2'b00;      // the fill is not checked

        for (n = 0; n < ops; n = n + 1) begin
            @(negedge clk);
            for (p = 0; p < 2; p = p + 1) begin
                exp_d = (OUT_REG != 0) ? ref_q2[p]  : ref_q[p];
                exp_v = (OUT_REG != 0) ? ref_q2v[p] : ref_qv[p];
                if (exp_v && dout[p] !== exp_d) begin
                    errors = errors + 1;
                    if (errors <= 10)
                        $display("  op %0d port %0d: dout %h, expected %h", n, p, dout[p], exp_d);
                end
            end
            r = $random(seed);
            if (r[7:0] < 8) base = $random(seed);
            for (p = 0; p < 2; p = p + 1) begin
                k = base + r[8 + 2*p +: 2];
                addr[p]  = k[ADDR_W-1:0];
                en[p]    = (r[12 + 4*p +: 4] < 12);
                regce[p] = (r[20 + 4*p +: 4] < 11);
                we[p]    = ($random(seed) & 3) ? {NB{1'b0}} : $random(seed);
                if (($random(seed) & 7) == 0) we[p] = {NB{1'b1}};
                din[p]   = rand_word(0);
            end
            // no write on one port to a word the other port uses
            if (en[0] && en[1] && addr[0] == addr[1] && ((|we[0]) || (|we[1])))
                addr[1] = addr[1] + 1'b1;
            for (p = 0; p < 2; p = p + 1) begin
                if (en[p] && (|we[p])) n_wr = n_wr + 1;
                if (en[p] && (RDW_MODE != 2 || !(|we[p]))) n_rd = n_rd + 1;
            end
        end

        if (errors == 0) $display("PASS in=%0d out=%0d", n_wr, n_rd);
        else             $display("FAIL %0d errors", errors);
        $finish;
    end
endmodule
