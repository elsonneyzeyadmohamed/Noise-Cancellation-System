`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_i2s_rx_typical.v -- i2s_rx alone, TYPICAL case (spec default IN_SHIFT = 8)
//
//   We hand the mic model a full 24-bit word per channel. The model sends it
//   SERIALLY on 'sd' exactly like an INMP441 (MSB first, 1 BCLK after the WS edge,
//   24 data bits + 8 zero bits per 32-bit slot). Watch the output:
//
//       24-bit word on sd  --[ i2s_rx ]-->  d_q / x_q = word24 >>> 8  (top 16 bits)
//
//   4 frames, no saturation (IN_SHIFT = 8), negative values included to show that
//   the conversion TRUNCATES (floors), it does not round.
//
// Run (Icarus):  iverilog -g2005 -o rxt.vvp tb_i2s_rx_typical.v i2s_clkgen.v i2s_rx.v reset_sync.v
//                vvp rxt.vvp        (waves: tb_i2s_rx_typical.vcd)
// -----------------------------------------------------------------------------

// serial mic: sends 'word' (24 bit) in its own slot, high-Z otherwise
module mic24_serial #(parameter CH = 0)(    // 0 = left (WS low), 1 = right
    input  wire        bclk,
    input  wire        ws,
    input  wire [23:0] word,
    output wire        sd
);
    reg [23:0] w = 24'd0;
    reg        ws_prev = 1'b0, active = 1'b0;
    integer    idx = 0;
    reg        sd_r = 1'bz;
    assign sd = sd_r;
    always @(posedge bclk) if (ws !== ws_prev) begin      // WS edge seen
        ws_prev <= ws;
        if (ws == CH) begin active <= 1'b1; idx <= 0; w <= word; end
        else               active <= 1'b0;
    end
    always @(negedge bclk) begin                           // drive on falling edge
        if (active) begin
            if (idx < 24) begin sd_r <= w[23-idx]; idx <= idx + 1; end
            else           sd_r <= 1'b0;                   // 8 padding bits
        end else sd_r <= 1'bz;
    end
endmodule

module tb_i2s_rx_typical;
    parameter  integer IN_SHIFT = 10;       // spec default: d_q = top 16 bits of the word
    localparam integer SF = 2;             // start-up frames discarded by the RX
    localparam integer N  = 4;             // 4 frames

    reg clk = 1'b0;
    always #10.1725 clk = ~clk;            // 49.152 MHz
    reg rst_n = 1'b0;
    initial #200 rst_n = 1'b1;
    wire rst;
    reset_sync u_rst (.clk(clk), .rst_in(~rst_n), .rst_out(rst));

    wire       bclk, ws, rise_en, fall_en;
    wire [4:0] bit_cnt;
    tri0       sd;
    wire signed [15:0] d_q, x_q;
    wire       sample_valid;

    i2s_clkgen #(.CLK_DIV(48)) u_clkgen (
        .clk(clk), .rst(rst), .bclk(bclk), .ws(ws),
        .bclk_rise_en(rise_en), .bclk_fall_en(fall_en), .bit_cnt(bit_cnt));

    i2s_rx #(.IN_SHIFT(IN_SHIFT), .STARTUP_FRAMES(SF)) dut (
        .clk(clk), .rst(rst), .bclk_rise_en(rise_en), .bit_cnt(bit_cnt), .ws(ws),
        .sd_in(sd), .d_q(d_q), .x_q(x_q), .sample_valid(sample_valid));

    // ---------------- the 24-bit words the mics send ----------------
    reg [23:0] dw [0:N-1];                 // left  mic (-> d)
    reg [23:0] xw [0:N-1];                 // right mic (-> x)
    reg [23:0] d_word, x_word;
    integer j;
    initial begin
        dw[0] = 24'h012345;  xw[0] = 24'h0054D2;   // small positive
        dw[1] = 24'hFEDCBB;  xw[1] = 24'hFFEE90;   // negative  (floor, not round)
        dw[2] = 24'h00A3F0;  xw[2] = 24'h00123C;   // very small positive
        dw[3] = 24'hFF5C18;  xw[3] = 24'hFFA1B5;   // negative
        j = N - 3;                                  // so the first valid output is entry 0
        d_word = dw[0]; x_word = xw[0];
    end
    // pair j: d set when WS rises, x set when WS falls (half a frame before each
    // mic latches it -> no race)
    always @(posedge ws) begin j = (j + 1) % N; d_word = dw[j]; end
    always @(negedge ws) x_word = xw[j];

    mic24_serial #(.CH(0)) mic_l (.bclk(bclk), .ws(ws), .word(d_word), .sd(sd));
    mic24_serial #(.CH(1)) mic_r (.bclk(bclk), .ws(ws), .word(x_word), .sd(sd));

    // ---------------- reference: 24-bit >>> IN_SHIFT, truncate to 16 ----------------
    function signed [15:0] conv(input [23:0] w);
        reg signed [23:0] s;
        begin s = w; s = s >>> IN_SHIFT; conv = s[15:0]; end
    endfunction

    // ---------------- checks ----------------
    integer errors = 0, n_rx = 0, clk_cnt = 0, last_clk = 0, idx, ws_rises = 0, ws_first = -1;
    reg signed [15:0] d_prev = 0, x_prev = 0;
    reg armed = 1'b0;
    reg [23:0] wl, wr;

    always @(posedge clk) clk_cnt = clk_cnt + 1;
    always @(posedge ws)  ws_rises = ws_rises + 1;

    always @(posedge clk) begin           // outputs must only change with sample_valid
        if (armed && (d_q !== d_prev || x_q !== x_prev) && !sample_valid) begin
            errors = errors + 1; $display("ERROR: d_q/x_q changed without sample_valid");
        end
        if (!rst) armed = 1'b1;
        d_prev = d_q; x_prev = x_q;
    end

    always @(posedge sample_valid) begin
        idx = (j - 1 + N) % N;
        wl = dw[idx]; wr = xw[idx];
        if (ws_first < 0) ws_first = ws_rises;
        if (n_rx > 0 && clk_cnt - last_clk != 3072) begin
            errors = errors + 1; $display("ERROR: spacing %0d clocks", clk_cnt - last_clk);
        end
        last_clk = clk_cnt;
        if (d_q !== conv(wl) || x_q !== conv(wr)) errors = errors + 1;
        n_rx = n_rx + 1;
        $display("%0d |  L word=%h  R word=%h  |  d_q=%h (%6d)  x_q=%h (%6d)  | exp d=%h x=%h  %s",
                 n_rx, wl, wr, d_q, d_q, x_q, x_q, conv(wl), conv(wr),
                 (d_q === conv(wl) && x_q === conv(wr)) ? "ok" : "BAD");
    end

    initial begin
        $dumpfile("tb_i2s_rx_typical.vcd");
        $dumpvars(0, tb_i2s_rx_typical);
        $display("n |  24-bit words sent serially on sd   |  RX output = word >>> %0d (top 16 bits)", IN_SHIFT);
        wait (n_rx == N);
        @(posedge clk);
        $display("first sample_valid after %0d WS rising edges (start-up frames = %0d)", ws_first, SF);
        if (errors == 0 && ws_first > SF) $display("PASS"); else $display("FAIL: %0d errors", errors);
        $finish;
    end
    initial begin #6_000_000; $display("FAIL: timeout"); $finish; end
endmodule
