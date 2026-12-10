// i2s_clkgen.v
// I2S master clock generator, single clock domain (clock-enable style).
//
//   BCLK period = CLK_DIV system clocks, 32-bit slots => 64 BCLK per frame
//   fs = f_clk / (CLK_DIV * 64)
//     49.152 MHz, CLK_DIV=48 -> 16000.00 Hz (exact)
//     50.000 MHz, CLK_DIV=48 -> 16276.04 Hz (+1.7 %, no PLL needed)
//
// bclk / ws are registers that drive the pins directly (glitch free).
// WS changes on the same clock edge as the BCLK falling edge (I2S standard).
//
// Strobes are asserted in the cycle BEFORE the edge they announce, i.e. a
// register that updates on bclk_fall_en changes on the very clock edge at
// which the bclk register falls.
//
// bit_cnt = number of BCLK falling edges since the last WS toggle (0..31):
//   - cleared on the falling edge where WS toggles
//   - rising edge with bit_cnt==0  ("p1") samples the LAST bit of the
//     previous slot -> the previous word is complete after it
//   - falling edge with bit_cnt==0 ("F1") is where the MSB must be driven
module i2s_clkgen #(
    parameter integer CLK_DIV = 48          // must be even, >= 4
)(
    input  wire       clk,
    input  wire       rst,                  // sync, active high
    output reg        bclk,
    output reg        ws,                   // 0 = left, 1 = right
    output wire       bclk_rise_en,
    output wire       bclk_fall_en,
    output reg  [4:0] bit_cnt
);
    localparam integer HALF = CLK_DIV / 2;
    localparam integer DW   = $clog2(CLK_DIV);

    reg [DW-1:0] div_cnt;

    assign bclk_rise_en = (div_cnt == HALF - 1);
    assign bclk_fall_en = (div_cnt == CLK_DIV - 1);

    always @(posedge clk) begin
        if (rst) begin
            div_cnt <= {DW{1'b0}};
            bclk    <= 1'b0;
            ws      <= 1'b0;
            bit_cnt <= 5'd0;
        end else begin
            div_cnt <= bclk_fall_en ? {DW{1'b0}} : div_cnt + 1'b1;
            if (bclk_rise_en) bclk <= 1'b1;
            if (bclk_fall_en) begin
                bclk    <= 1'b0;
                bit_cnt <= bit_cnt + 1'b1;          // wraps 31 -> 0
                if (bit_cnt == 5'd31) ws <= ~ws;
            end
        end
    end
endmodule
