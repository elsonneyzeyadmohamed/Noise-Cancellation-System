`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_i2s_tx_typical.v -- i2s_tx alone, TYPICAL case (spec default SHIFT = 8)
//
//   sample_in (16 bit, held) --[ i2s_tx ]--> din (serial) --> DAC model
//
//   TX builds   word32 = { sample <<< 8 , 8'h00 }   = { sample , 16'h0000 }
//   and sends it MSB first, one bit per BCLK, in BOTH slots (L and R).
//   The same 4 samples the RX typical test produced are used here:
//       0x0123 (+291)   0xFEDC (-292)   0x00A3 (+163)   0xFF5C (-164)
//   No saturation (SHIFT = 8 can never saturate a 16-bit sample).
//
// Run (Icarus): iverilog -g2005 -o txt.vvp tb_i2s_tx_typical.v i2s_clkgen.v i2s_tx.v i2s_models.v
//               vvp txt.vvp        (waves: tb_i2s_tx_typical.vcd)
// -----------------------------------------------------------------------------
module tb_i2s_tx_typical;
    parameter  integer SHIFT = 8;          // spec default: 16-bit sample -> top of the 24-bit word
    localparam integer N     = 4;          // 4 frames

    reg clk = 1'b0;
    always #10.1725 clk = ~clk;            // 49.152 MHz
    reg rst = 1'b1;
    initial #200 rst = 1'b0;

    wire       bclk, ws, rise_en, fall_en;
    wire [4:0] bit_cnt;
    reg  signed [15:0] sample_in = 16'sd0;
    wire       din;

    i2s_clkgen #(.CLK_DIV(48)) u_clkgen (
        .clk(clk), .rst(rst), .bclk(bclk), .ws(ws),
        .bclk_rise_en(rise_en), .bclk_fall_en(fall_en), .bit_cnt(bit_cnt));

    i2s_tx #(.IN_SHIFT(SHIFT)) dut (
        .clk(clk), .rst(rst), .bclk_fall_en(fall_en), .bit_cnt(bit_cnt),
        .sample_in(sample_in), .sdat_o(din));

    // DAC side: captures the 32 bits of each slot from 'din' (BCLK rising edges)
    wire [31:0] dac_l, dac_r;
    wire        dac_l_stb, dac_r_stb;
    pcm5102_model dac (.bck(bclk), .lrck(ws), .din(din),
                       .left_word(dac_l), .right_word(dac_r),
                       .left_stb(dac_l_stb), .right_stb(dac_r_stb));

    // ---------------- stimulus: one new sample per frame ----------------
    reg signed [15:0] tbl [0:N-1];
    initial begin
        tbl[0] = 16'sh0123;  tbl[1] = 16'shFEDC;
        tbl[2] = 16'sh00A3;  tbl[3] = 16'shFF5C;
    end

    function [31:0] tx_exp(input signed [15:0] s);
        integer v; reg signed [23:0] o;
        begin
            v = s * (1 << SHIFT);
            if      (v >  8388607) o = 24'sh7FFFFF;
            else if (v < -8388608) o = 24'sh800000;
            else                   o = v[23:0];
            tx_exp = {o, 8'h00};
        end
    endfunction

    // the sample changes at the frame tick (where i2s_rx would pulse sample_valid),
    // i.e. before the left slot starts -> both L and R slots carry it
    integer n_tick = 0;
    reg [31:0]        exp_cur  = 32'd0;
    reg signed [15:0] samp_cur = 16'sd0;
    wire frame_tick = !rst && rise_en && (bit_cnt == 5'd0) && !ws;
    always @(posedge clk) if (frame_tick && n_tick < N) begin
        sample_in <= tbl[n_tick];
        samp_cur  <= tbl[n_tick];
        exp_cur   <= tx_exp(tbl[n_tick]);
        n_tick    <= n_tick + 1;
    end

    // ---------------- checks ----------------
    integer errors = 0, n_chk = 0;
    reg [31:0] l_word, l_exp;
    reg signed [15:0] l_samp;
    reg l_valid = 1'b0;

    always @(posedge dac_l_stb) if (n_tick >= 1) begin     // mid-frame: exp_cur stable
        l_word = dac_l; l_exp = exp_cur; l_samp = samp_cur; l_valid = 1'b1;
        if (dac_l !== l_exp) errors = errors + 1;
    end
    always @(posedge dac_r_stb) if (l_valid) begin
        n_chk = n_chk + 1;
        if (dac_r !== l_exp || dac_r !== l_word) errors = errors + 1;
        $display("%0d | sample_in=%h (%5d) | L=%h R=%h exp=%h | 24 data bits: %b + 8 zero bits | %s",
                 n_chk, l_samp, l_samp, l_word, dac_r, l_exp, l_word[31:8],
                 (l_word === l_exp && dac_r === l_word) ? "ok  R=L" : "BAD");
    end

    initial begin
        $dumpfile("tb_i2s_tx_typical.vcd");
        $dumpvars(0, tb_i2s_tx_typical);
        $display("n | input sample             | words the DAC receives on din (32 bits, MSB first)");
        wait (n_tick == N);
        repeat (3200) @(posedge clk);
        if (errors == 0 && n_chk >= N) $display("PASS"); else $display("FAIL: %0d errors", errors);
        $finish;
    end
    initial begin #4_000_000; $display("FAIL: timeout"); $finish; end
endmodule
