// Transaction-level testbench for axis_async_fifo.
//
// The two clocks are independent: their half periods (in ps) and the phase of
// m_clk come from plusargs. A source on s_clk sends items whose value is a
// function of (epoch, index); a sink on m_clk expects the same function of its
// own index. So an item that is lost, repeated or out of order fails at once.
//
// Plusargs
//   +items=<n>      items to send in the last epoch
//   +shalf=<ps>     half period of s_clk          +mhalf=<ps>  half period of m_clk
//   +mphase=<ps>    delay of the first m_clk edge
//   +sstall=<0..255>  chance (in 1/256) that the source idles in a clock
//   +mstall=<0..255>  chance (in 1/256) that the sink is not ready in a clock
//   +seed=<n>
//   +resets=<n>     reset sequences applied before the last epoch
//   +rmode=<0|1>    0: s_rst is asserted first, 1: m_rst is asserted first
//
// Prints "PASS in=<n> out=<n> full=<n> empty=<n>" or "FAIL ...".
`timescale 1ps/1ps

module tb_axis_async_fifo;
    parameter DATA_W      = 8;
    parameter DEPTH       = 16;
    parameter OUT_REG     = 0;
    parameter SYNC_STAGES = 2;

    localparam CW = $clog2(DEPTH) + 1;

    reg               s_clk;
    reg               m_clk;
    reg               s_rst;
    reg               m_rst;
    reg  [DATA_W-1:0] s_tdata;
    reg               s_tlast;
    reg               s_tvalid;
    wire              s_tready;
    wire [CW-1:0]     s_count;
    wire [DATA_W-1:0] m_tdata;
    wire              m_tlast;
    wire              m_tvalid;
    reg               m_tready;
    wire [CW-1:0]     m_count;

    axis_async_fifo #(
        .DATA_W(DATA_W), .DEPTH(DEPTH), .OUT_REG(OUT_REG), .SYNC_STAGES(SYNC_STAGES)
    ) dut (
        .s_clk(s_clk), .s_rst(s_rst), .s_tdata(s_tdata), .s_tlast(s_tlast),
        .s_tvalid(s_tvalid), .s_tready(s_tready), .s_count(s_count),
        .m_clk(m_clk), .m_rst(m_rst), .m_tdata(m_tdata), .m_tlast(m_tlast),
        .m_tvalid(m_tvalid), .m_tready(m_tready), .m_count(m_count)
    );

    integer items, shalf, mhalf, mphase, sstall, mstall, seed, resets, rmode;
    integer s_seed, m_seed;
    integer epoch;          // current reset epoch
    integer s_idx;          // items offered so far in this epoch
    integer m_idx;          // items received so far in this epoch
    integer n_in, n_out;    // transfers in the last epoch
    integer errors;
    integer n_full, n_empty;
    integer in_flight;      // accepted minus delivered, counted by the testbench
    integer max_flight;
    reg     flush;          // a reset sequence is in progress: outputs are ignored
    reg     last_epoch;
    reg     done_src;

    // Item value: a hash of (epoch, index), so every epoch has its own stream.
    function [32:0] item;
        input integer ep;
        input integer idx;
        reg [31:0] h;
        begin
            h = idx * 32'h9E3779B1 + ep * 32'h85EBCA6B + 32'h27D4EB2F;
            h = h ^ (h >> 15);
            h = h * 32'h2C1B3C6D;
            h = h ^ (h >> 12);
            item = {h[7] ^ h[19], h};
        end
    endfunction

    wire [32:0] s_item = item(epoch, s_idx);
    wire [32:0] m_item = item(epoch, m_idx);
    // the 32-bit hash repeated (alternately inverted) for tdata up to 256 bits
    wire [255:0] s_word = {4{~s_item[31:0], s_item[31:0]}};
    wire [255:0] m_word = {4{~m_item[31:0], m_item[31:0]}};

    task fail;
        input [8*60-1:0] what;
        begin
            errors = errors + 1;
            if (errors <= 10)
                $display("  %0s at %0t (epoch %0d, in %0d, out %0d)", what, $time, epoch, s_idx, m_idx);
        end
    endtask

    // ---- clocks ----------------------------------------------------------------
    initial begin
        s_clk = 1'b0;
        #1;                       // the plusargs are read at time 0
        forever #(shalf) s_clk = ~s_clk;
    end

    initial begin
        m_clk = 1'b0;
        #1;
        #(mphase);
        forever #(mhalf) m_clk = ~m_clk;
    end

    // ---- source (s_clk) ----------------------------------------------------------
    // Inputs change on the falling edge, so the design samples stable values.
    reg s_xfer;          // the item on the bus was taken at the last rising edge

    always @(negedge s_clk) begin
        if (s_rst) begin
            s_tvalid <= 1'b0;
        end else if (!s_tvalid || s_xfer) begin
            if (!done_src && (($random(s_seed) & 255) >= sstall)) begin
                s_tvalid <= 1'b1;
                s_tdata  <= s_word[DATA_W-1:0];
                s_tlast  <= s_item[32];
            end else begin
                s_tvalid <= 1'b0;
            end
        end
    end

    always @(posedge s_clk) begin
        s_xfer = s_tvalid && s_tready && !s_rst;
        if (s_xfer) begin
            s_idx     = s_idx + 1;
            in_flight = in_flight + 1;
            if (!flush && in_flight > max_flight) max_flight = in_flight;
            if (last_epoch) begin
                n_in = n_in + 1;
                if (n_in == items) done_src = 1'b1;
            end
        end
        if (!s_rst && s_tvalid && !s_tready) n_full = n_full + 1;
        if (!s_rst && !flush && s_count > DEPTH) fail("s_count above DEPTH");
    end

    // ---- sink (m_clk) --------------------------------------------------------------
    reg               prev_valid, prev_ready, prev_last;
    reg  [DATA_W-1:0] prev_data;
    reg               prev_rst;

    always @(posedge m_clk) prev_rst <= m_rst;

    always @(negedge m_clk)
        m_tready <= (($random(m_seed) & 255) >= mstall);

    always @(posedge m_clk) begin
        if (m_rst) begin
            if (m_tvalid === 1'b1 && prev_rst) fail("m_tvalid high during m_rst");
            prev_valid <= 1'b0;
        end else if (!flush) begin
            if (m_tvalid === 1'bx) fail("m_tvalid is x");
            // AXI4-Stream: once valid, the beat is held until it is taken
            if (prev_valid && !prev_ready) begin
                if (m_tvalid !== 1'b1) fail("m_tvalid dropped before the transfer");
                else if (m_tdata !== prev_data || m_tlast !== prev_last) fail("beat changed while waiting");
            end
            if (m_tvalid === 1'b1 && m_tready) begin
                if (m_tdata !== m_word[DATA_W-1:0] || m_tlast !== m_item[32]) fail("wrong item");
                m_idx     = m_idx + 1;
                in_flight = in_flight - 1;
                if (last_epoch) n_out = n_out + 1;
            end
            if (m_tvalid !== 1'b1 && m_tready) n_empty = n_empty + 1;
            if (m_count > DEPTH) fail("m_count above DEPTH");
            prev_valid <= (m_tvalid === 1'b1);
            prev_ready <= m_tready;
            prev_data  <= m_tdata;
            prev_last  <= m_tlast;
        end else begin
            prev_valid <= 1'b0;
        end
    end

    // ---- reset sequences and end of test ----------------------------------------------
    integer slow, r, target;

    task reset_both;
        // Both resets, overlapping for SYNC_STAGES + 2 clocks of the slower clock.
        input integer first_m;
        begin
            flush = 1'b1;
            if (first_m) begin
                @(negedge m_clk) m_rst = 1'b1;
                #(3 * shalf + 7);
                @(negedge s_clk) s_rst = 1'b1;
            end else begin
                @(negedge s_clk) s_rst = 1'b1;
                #(3 * mhalf + 7);
                @(negedge m_clk) m_rst = 1'b1;
            end
            #(2 * slow * (SYNC_STAGES + 2) + 3);
            // new epoch: both sides restart their index
            epoch     = epoch + 1;
            if (r == resets - 1) last_epoch = 1'b1;
            s_idx     = 0;
            m_idx     = 0;
            in_flight = 0;
            if (first_m) begin
                @(negedge m_clk) m_rst = 1'b0;
                @(posedge m_clk);
                #1 flush = 1'b0;
                #(5 * shalf);
                @(negedge s_clk) s_rst = 1'b0;
            end else begin
                @(negedge s_clk) s_rst = 1'b0;
                #(5 * mhalf);
                @(negedge m_clk) m_rst = 1'b0;
                @(posedge m_clk);
                #1 flush = 1'b0;
            end
        end
    endtask

    initial begin
        items = 1000; shalf = 5000; mhalf = 5000; mphase = 0; sstall = 0; mstall = 0;
        seed = 1; resets = 0; rmode = 0;
        if ($value$plusargs("items=%d", items)) begin end
        if ($value$plusargs("shalf=%d", shalf)) begin end
        if ($value$plusargs("mhalf=%d", mhalf)) begin end
        if ($value$plusargs("mphase=%d", mphase)) begin end
        if ($value$plusargs("sstall=%d", sstall)) begin end
        if ($value$plusargs("mstall=%d", mstall)) begin end
        if ($value$plusargs("seed=%d", seed)) begin end
        if ($value$plusargs("resets=%d", resets)) begin end
        if ($value$plusargs("rmode=%d", rmode)) begin end
        s_seed = seed * 2 + 11;
        m_seed = seed * 3 + 5;
        slow   = (shalf > mhalf) ? shalf : mhalf;
        epoch = 0; s_idx = 0; m_idx = 0; n_in = 0; n_out = 0; errors = 0;
        n_full = 0; n_empty = 0; in_flight = 0; max_flight = 0;
        flush = 1'b1; last_epoch = (resets == 0); done_src = 1'b0;
        s_rst = 1'b1; m_rst = 1'b1; s_tvalid = 1'b0; s_tdata = {DATA_W{1'b0}}; s_tlast = 1'b0;
        m_tready = 1'b0; prev_valid = 1'b0; prev_ready = 1'b0; prev_rst = 1'b1;
        s_xfer = 1'b0;

        // power-up reset
        #(2 * slow * (SYNC_STAGES + 4));
        @(negedge s_clk) s_rst = 1'b0;
        @(negedge m_clk) m_rst = 1'b0;
        @(posedge m_clk);
        #1 flush = 1'b0;

        // epochs that end in a reset, at a different fill level each time
        for (r = 0; r < resets; r = r + 1) begin
            target = 40 + 37 * r;
            wait (s_idx >= target);
            reset_both((rmode + r) % 2);
        end

        wait (n_out == items || errors > 0);
        #(40 * slow);
        if (n_out != items) fail("items missing at the end");
        if (m_tvalid === 1'b1) fail("an extra item is waiting at the end");
        if (in_flight != 0) fail("accepted and delivered counts differ");
        if (max_flight > DEPTH + 1 + OUT_REG) fail("more items in flight than the FIFO can hold");
        if (errors == 0)
            $display("PASS in=%0d out=%0d full=%0d empty=%0d", n_in, n_out, n_full, n_empty);
        else
            $display("FAIL %0d errors, in=%0d out=%0d", errors, n_in, n_out);
        $finish;
    end

    // watchdog
    integer last_seen;
    initial begin
        last_seen = -1;
        forever begin
            #(2000 * slow);
            if (m_idx + epoch * 1000000 == last_seen) begin
                $display("FAIL timeout: no transfer for 1000 slow clocks (in %0d, out %0d)", n_in, n_out);
                $finish;
            end
            last_seen = m_idx + epoch * 1000000;
        end
    end
endmodule
