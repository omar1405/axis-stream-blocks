// -----------------------------------------------------------------------------
// replay.vh: vector replay for the single-clock blocks. Include it inside a
// testbench module, after the localparams IN_W and OUT_W.
//
// The Python cycle model writes two files with one hex word per clock:
//   +stim=<file>   the inputs of the block (IN_W bits)
//   +exp=<file>    the outputs the model expects in that clock (OUT_W bits)
// The testbench applies the inputs while the clock is low, lets the
// combinational paths settle, compares the outputs, and then gives the rising
// edge. So every output is checked on every clock, not only the data order.
//
// The testbench that includes this file must drive:
//   wire [OUT_W-1:0] obs       the outputs of the block
//   wire [OUT_W-1:0] care      1 where obs must match exp_v (data is only
//                              compared while its valid bit is expected high)
//   wire             in_xfer   a beat was accepted on an input in this clock
//   wire             out_xfer  a beat was delivered on an output in this clock
// and use `stim` (reg [IN_W-1:0]) as the inputs and `exp_v` for `care`.
//
// Plusargs: +ncyc=<clocks>  +rate=<0..3>  +trace=<file>
//   rate bit 0: the input transfers must be on consecutive clocks
//   rate bit 1: the output transfers must be on consecutive clocks
// -----------------------------------------------------------------------------
    parameter MAXCYC = 131072;

    reg              clk;
    reg  [IN_W-1:0]  stim;
    reg  [OUT_W-1:0] exp_v;
    wire [OUT_W-1:0] obs;
    wire [OUT_W-1:0] care;
    wire             in_xfer;
    wire             out_xfer;

    reg [IN_W-1:0]   stim_mem [0:MAXCYC-1];
    reg [OUT_W-1:0]  exp_mem  [0:MAXCYC-1];
    reg [1023:0]     stim_file;
    reg [1023:0]     exp_file;
    reg [1023:0]     trace_file;

    integer ncyc;
    integer rate;
    integer cyc;
    integer errors;
    integer trace_fd;
    integer n_in;
    integer n_out;
    integer first_in;
    integer last_in;
    integer first_out;
    integer last_out;

    initial begin
        clk      = 1'b0;
        errors   = 0;
        rate     = 0;
        trace_fd = 0;
        n_in     = 0;
        n_out    = 0;
        first_in = -1;
        last_in  = -1;
        first_out = -1;
        last_out  = -1;
        if (!$value$plusargs("stim=%s", stim_file) || !$value$plusargs("exp=%s", exp_file)
                || !$value$plusargs("ncyc=%d", ncyc)) begin
            $display("FAIL missing +stim, +exp or +ncyc");
            $finish;
        end
        if (ncyc > MAXCYC) begin
            $display("FAIL ncyc %0d is larger than MAXCYC", ncyc);
            $finish;
        end
        if ($value$plusargs("rate=%d", rate)) begin end
        if ($value$plusargs("trace=%s", trace_file))
            trace_fd = $fopen(trace_file, "w");
        $readmemh(stim_file, stim_mem, 0, ncyc - 1);
        $readmemh(exp_file, exp_mem, 0, ncyc - 1);

        for (cyc = 0; cyc < ncyc; cyc = cyc + 1) begin
            stim  = stim_mem[cyc];
            exp_v = exp_mem[cyc];
            #4;
            // Clock 0 is before the first edge, so the registers are still unknown.
            if (cyc > 0 && (((obs ^ exp_v) & care) !== {OUT_W{1'b0}})) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("  mismatch at clock %0d: got %h expected %h (compared bits %h)",
                             cyc, obs, exp_v, care);
            end
            if (trace_fd != 0)
                $fdisplay(trace_fd, "%h %h", stim, obs);
            if (in_xfer === 1'b1) begin
                n_in = n_in + 1;
                if (first_in < 0) first_in = cyc;
                last_in = cyc;
            end
            if (out_xfer === 1'b1) begin
                n_out = n_out + 1;
                if (first_out < 0) first_out = cyc;
                last_out = cyc;
            end
            #1 clk = 1'b1;
            #5 clk = 1'b0;
        end

        if (rate[0] && (n_in == 0 || last_in - first_in + 1 != n_in)) begin
            errors = errors + 1;
            $display("  rate check: %0d input beats in clocks %0d to %0d, expected one per clock",
                     n_in, first_in, last_in);
        end
        if (rate[1] && (n_out == 0 || last_out - first_out + 1 != n_out)) begin
            errors = errors + 1;
            $display("  rate check: %0d output beats in clocks %0d to %0d, expected one per clock",
                     n_out, first_out, last_out);
        end
        if (trace_fd != 0)
            $fclose(trace_fd);
        if (errors == 0)
            $display("PASS clocks=%0d in=%0d out=%0d", ncyc, n_in, n_out);
        else
            $display("FAIL clocks=%0d in=%0d out=%0d errors=%0d", ncyc, n_in, n_out, errors);
        $finish;
    end
