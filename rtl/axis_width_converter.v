// -----------------------------------------------------------------------------
// axis_width_converter: AXI4-Stream data width converter, S_BYTES to M_BYTES for
// any pair of widths (the ratio does not have to be an integer).
//
// The valid bytes of the input stream are repacked into output words. Inside a
// packet every output word is full; the last word of a packet carries the
// bytes that are left, with tkeep marking them from byte 0 up and tlast set.
// The next packet starts in a new output word.
//
// Input rules: s_tkeep marks the valid bytes of a beat as a contiguous run that
// starts at bit 0 (2'b01, 4'b0111, ...) and has at least one bit set. For one
// beat per clock, beats inside a packet should be full; only the last beat is
// normally partial.
//
// How it works: a byte buffer holds up to CAP bytes together with one flag per
// byte that marks the last byte of a packet. On every clock the block can
// append the bytes of one input beat and remove the bytes of one output beat
// (M_BYTES bytes, or fewer when a flagged byte comes first). The output beat
// goes through a register, so every output is registered, and s_tready is a
// register too. CAP = S_BYTES + M_BYTES + min(S_BYTES, M_BYTES) - gcd(S_BYTES,
// M_BYTES) is the smallest buffer that never stalls the wider side.
//
// Parameters
//   S_BYTES   bytes per input word, 1 or more
//   M_BYTES   bytes per output word, 1 or more
//   BYTE_W    bits per byte (per tkeep bit), normally 8
//
// Latency: 2 clocks from the input beat that completes an output word to
// m_tvalid. Throughput: one beat per clock on the wider side.
// -----------------------------------------------------------------------------
`default_nettype none

module axis_width_converter #(
    parameter S_BYTES = 4,
    parameter M_BYTES = 8,
    parameter BYTE_W  = 8
) (
    input  wire                      clk,
    input  wire                      rst,

    input  wire [S_BYTES*BYTE_W-1:0] s_tdata,
    input  wire [S_BYTES-1:0]        s_tkeep,
    input  wire                      s_tlast,
    input  wire                      s_tvalid,
    output wire                      s_tready,

    output wire [M_BYTES*BYTE_W-1:0] m_tdata,
    output wire [M_BYTES-1:0]        m_tkeep,
    output wire                      m_tlast,
    output wire                      m_tvalid,
    input  wire                      m_tready
);

    function integer gcd;
        input integer a;
        input integer b;
        integer i;
        begin
            gcd = 1;
            for (i = 1; i <= a && i <= b; i = i + 1)
                if (a % i == 0 && b % i == 0)
                    gcd = i;
        end
    endfunction

    localparam integer MIN_B = (S_BYTES < M_BYTES) ? S_BYTES : M_BYTES;
    localparam integer CAP   = S_BYTES + M_BYTES + MIN_B - gcd(S_BYTES, M_BYTES);
    localparam integer CW    = $clog2(CAP + 1);      // width of a byte count
    localparam integer IW    = $clog2(CAP);          // CAP is 2 or more

    reg [CAP*BYTE_W-1:0]     buf_r;    // byte 0 is the oldest
    reg [CAP-1:0]            flag_r;   // last byte of a packet; 0 beyond cnt_r
    reg [CW-1:0]             cnt_r;    // bytes held
    reg                      ready_r;

    reg [M_BYTES*BYTE_W-1:0] m_data_r;
    reg [M_BYTES-1:0]        m_keep_r;
    reg                      m_last_r;
    reg                      m_valid_r;

    // ---- output beat taken from the head of the buffer ---------------------------
    // n_pop: bytes in the beat. It ends at the first flagged byte among the first
    // M_BYTES bytes, or is a full word when there is none.
    wire [M_BYTES-1:0] head_flag = flag_r[M_BYTES-1:0];
    wire               head_last = |head_flag;

    reg  [CW-1:0]      n_pop;
    reg  [M_BYTES-1:0] pop_keep;
    integer            j;

    always @* begin
        n_pop    = M_BYTES[CW-1:0];
        pop_keep = {M_BYTES{1'b1}};
        for (j = M_BYTES - 1; j >= 0; j = j - 1) begin
            if (head_flag[j]) begin
                n_pop    = j[CW-1:0] + {{(CW-1){1'b0}}, 1'b1};
                pop_keep = {M_BYTES{1'b1}} >> (M_BYTES - 1 - j);
            end
        end
    end

    wire can_pop = head_last || (cnt_r >= M_BYTES[CW-1:0]);
    wire do_pop  = can_pop && (!m_valid_r || m_tready);

    // ---- input beat appended at the tail ------------------------------------------
    wire accept = s_tvalid && ready_r;

    reg [CW-1:0] n_push;
    integer      k;

    always @* begin
        n_push = {CW{1'b0}};
        for (k = 0; k < S_BYTES; k = k + 1)
            if (accept && s_tkeep[k])
                n_push = n_push + {{(CW-1){1'b0}}, 1'b1};
    end

    wire [CW-1:0] shift    = do_pop ? n_pop : {CW{1'b0}};
    wire [CW-1:0] base     = cnt_r - shift;        // bytes left after the pop
    wire [CW-1:0] cnt_next = base + n_push;

    // ---- next buffer contents ---------------------------------------------------------
    // Byte i of the next buffer is byte i + shift of the old one, or, in the
    // window [base, cnt_next), byte i - base of the input word.
    reg [CAP*BYTE_W-1:0] buf_next;
    reg [CAP-1:0]        flag_next;
    integer              i;
    reg [CW-1:0]         idx;   // i as a CW-bit number
    reg [CW:0]           src;   // i + shift
    reg [CW-1:0]         off;   // i - base

    always @* begin
        buf_next  = {(CAP*BYTE_W){1'b0}};
        flag_next = {CAP{1'b0}};
        idx       = {CW{1'b0}};
        src       = {(CW+1){1'b0}};
        off       = {CW{1'b0}};
        for (i = 0; i < CAP; i = i + 1) begin
            idx = i[CW-1:0];
            src = {1'b0, idx} + {1'b0, shift};
            off = idx - base;
            if (src < CAP[CW:0]) begin
                buf_next[i*BYTE_W +: BYTE_W] = buf_r[src*BYTE_W +: BYTE_W];
                flag_next[i]                 = flag_r[src[IW-1:0]];
            end
            if (idx >= base && idx < cnt_next) begin
                buf_next[i*BYTE_W +: BYTE_W] = s_tdata[off*BYTE_W +: BYTE_W];
                flag_next[i]                 = s_tlast && (idx + {{(CW-1){1'b0}}, 1'b1} == cnt_next);
            end
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            flag_r    <= {CAP{1'b0}};
            cnt_r     <= {CW{1'b0}};
            ready_r   <= 1'b0;
            m_valid_r <= 1'b0;
        end else begin
            flag_r  <= flag_next;
            cnt_r   <= cnt_next;
            // room for one more full input word after this clock
            ready_r <= (cnt_next <= CAP[CW-1:0] - S_BYTES[CW-1:0]);
            if (do_pop)
                m_valid_r <= 1'b1;
            else if (m_tready)
                m_valid_r <= 1'b0;
        end
    end

    always @(posedge clk) begin
        buf_r <= buf_next;
        if (do_pop) begin
            m_data_r <= buf_r[M_BYTES*BYTE_W-1:0];
            m_keep_r <= pop_keep;
            m_last_r <= head_last;
        end
    end

    assign s_tready = ready_r;
    assign m_tdata  = m_data_r;
    assign m_tkeep  = m_keep_r;
    assign m_tlast  = m_last_r;
    assign m_tvalid = m_valid_r;

endmodule

`default_nettype wire
