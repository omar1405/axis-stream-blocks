// Self-checking testbench for ram_sdp (both ports on one clock).
//
// Random writes with random write-enable lanes and random reads, compared on
// every clock with a reference memory written here from the rules in the
// header of ram_sdp.v. Addresses are drawn from a few words at a time, so a
// read and a write of the same word on the same clock happen often. With
// RDW_MODE = 2 the testbench avoids half of those collisions and expects x on
// the other half.
//
// Plusargs: +ops=<n>  +seed=<n>
// Prints "PASS in=<writes> out=<reads> collisions=<n>" or "FAIL ...".
`timescale 1ns/1ps

module tb_ram_sdp;
    parameter DATA_W   = 16;
    parameter ADDR_W   = 5;
    parameter BYTE_W   = 8;
    parameter OUT_REG  = 0;
    parameter RDW_MODE = 0;

    localparam NB    = DATA_W / BYTE_W;
    localparam DEPTH = 1 << ADDR_W;

    reg               clk;
    reg  [NB-1:0]     we;
    reg  [ADDR_W-1:0] waddr;
    reg  [DATA_W-1:0] wdata;
    reg               re;
    reg               regce;
    reg  [ADDR_W-1:0] raddr;
    wire [DATA_W-1:0] rdata;

    ram_sdp #(
        .DATA_W(DATA_W), .ADDR_W(ADDR_W), .BYTE_W(BYTE_W), .OUT_REG(OUT_REG), .RDW_MODE(RDW_MODE)
    ) dut (
        .wr_clk(clk), .we(we), .waddr(waddr), .wdata(wdata),
        .rd_clk(clk), .re(re), .regce(regce), .raddr(raddr), .rdata(rdata)
    );

    // ---- reference -------------------------------------------------------------
    reg [DATA_W-1:0] ref_mem [0:DEPTH-1];
    reg [DATA_W-1:0] ref_q, ref_q2, word;
    reg              ref_qv, ref_q2v;     // the register has been loaded
    reg              ref_qx, ref_q2x;     // the register holds an undefined word
    integer          b;

    always @(posedge clk) begin
        if (regce) begin
            ref_q2  = ref_q;
            ref_q2v = ref_qv;
            ref_q2x = ref_qx;
        end
        if (re) begin
            word = ref_mem[raddr];
            if (RDW_MODE == 1 && waddr == raddr)
                for (b = 0; b < NB; b = b + 1)
                    if (we[b]) word[b*BYTE_W +: BYTE_W] = wdata[b*BYTE_W +: BYTE_W];
            ref_q  = word;
            ref_qv = 1'b1;
            ref_qx = (RDW_MODE == 2) && (|we) && (waddr == raddr);
        end
        word = ref_mem[waddr];
        for (b = 0; b < NB; b = b + 1)
            if (we[b]) word[b*BYTE_W +: BYTE_W] = wdata[b*BYTE_W +: BYTE_W];
        if (|we) ref_mem[waddr] = word;
    end

    wire [DATA_W-1:0] exp_data  = (OUT_REG != 0) ? ref_q2  : ref_q;
    wire              exp_valid = (OUT_REG != 0) ? ref_q2v : ref_qv;
    wire              exp_x     = (OUT_REG != 0) ? ref_q2x : ref_qx;

    // ---- stimulus and checks ------------------------------------------------------
    integer ops, seed, n, errors, n_wr, n_rd, n_col, base, k;
    reg [31:0] r;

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
        errors = 0; n_wr = 0; n_rd = 0; n_col = 0; base = 0;
        we = {NB{1'b0}}; re = 1'b0; regce = 1'b0; waddr = 0; raddr = 0; wdata = 0;
        ref_qv = 1'b0; ref_q2v = 1'b0; ref_qx = 1'b0; ref_q2x = 1'b0;

        // give every word a value
        for (n = 0; n < DEPTH; n = n + 1) begin
            @(negedge clk);
            we = {NB{1'b1}}; waddr = n[ADDR_W-1:0]; wdata = rand_word(0);
        end

        for (n = 0; n < ops; n = n + 1) begin
            @(negedge clk);
            // check the result of the last clock
            if (exp_valid) begin
                if (exp_x ? (rdata !== {DATA_W{1'bx}}) : (rdata !== exp_data)) begin
                    errors = errors + 1;
                    if (errors <= 10)
                        $display("  op %0d: rdata %h, expected %h%0s", n, rdata, exp_data,
                                 exp_x ? " (x expected)" : "");
                end
            end
            // new inputs: addresses come from a window of four words that moves
            r = $random(seed);
            if (r[7:0] < 8) base = $random(seed);
            k = base + r[9:8];
            waddr = k[ADDR_W-1:0];
            k = base + r[11:10];
            raddr = k[ADDR_W-1:0];
            we    = (r[15:12] < 9) ? $random(seed) : {NB{1'b0}};
            re    = (r[19:16] < 11);
            regce = (r[23:20] < 11);
            wdata = rand_word(0);
            if (RDW_MODE == 2 && (|we) && re && waddr == raddr && r[24])
                raddr = raddr + 1'b1;
            if ((|we) && re && waddr == raddr) n_col = n_col + 1;
            if (|we) n_wr = n_wr + 1;
            if (re) n_rd = n_rd + 1;
        end

        if (n_col * 50 < ops) begin
            errors = errors + 1;
            $display("  only %0d read/write collisions in %0d operations", n_col, ops);
        end
        if (errors == 0) $display("PASS in=%0d out=%0d collisions=%0d", n_wr, n_rd, n_col);
        else             $display("FAIL %0d errors", errors);
        $finish;
    end
endmodule
