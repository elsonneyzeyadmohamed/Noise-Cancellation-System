// i2s_audio_top.v
// Audio I/O wrapper: reset sync + I2S clock generator + RX (2x INMP441)
// + DAC source mux + TX (PCM5102A). The ANC core connects to the core_* side.
//
//   mic_sd --> i2s_rx --> d, x, sample_valid --> (core) --> e1, e2, core_valid
//                                   |                            |
//                                   +--------> dac_mux <---------+
//                                                 |
//                                              i2s_tx --> dac_din
module i2s_audio_top #(
    parameter integer CLK_DIV        = 48,    // 49.152 MHz -> fs = 16 kHz
    parameter integer RX_SHIFT       = 10,
    parameter integer TX_SHIFT       = 8,
    parameter integer STARTUP_FRAMES = 2048
)(
    input  wire               clk,
    input  wire               rst_n,          // async, active low

    // I2S pins (bclk / ws are shared by the mics and the DAC)
    output wire               i2s_bclk,
    output wire               i2s_ws,
    input  wire               mic_sd,
    output wire               dac_din,

    // control
    input  wire               core_en,
    input  wire [1:0]         dac_mux_sel,    // 00 e1, 01 d, 10 x, 11 e2

    // to the core
    output wire               rst,            // synchronized, active high
    output wire signed [15:0] d,
    output wire signed [15:0] x,
    output wire               sample_valid,

    // from the core
    input  wire               core_valid,
    input  wire signed [15:0] e1,
    input  wire signed [15:0] e2
);
    wire               rise_en, fall_en;
    wire [4:0]         bit_cnt;
    wire signed [15:0] dac_sample;

    reset_sync u_rst (
        .clk(clk), .rst_in(~rst_n), .rst_out(rst));

    i2s_clkgen #(.CLK_DIV(CLK_DIV)) u_clkgen (
        .clk(clk), .rst(rst), .bclk(i2s_bclk), .ws(i2s_ws),
        .bclk_rise_en(rise_en), .bclk_fall_en(fall_en), .bit_cnt(bit_cnt));

    i2s_rx #(.IN_SHIFT(RX_SHIFT), .STARTUP_FRAMES(STARTUP_FRAMES)) u_rx (
        .clk(clk), .rst(rst), .bclk_rise_en(rise_en), .bit_cnt(bit_cnt),
        .ws(i2s_ws), .sd_in(mic_sd),
        .d_q(d), .x_q(x), .sample_valid(sample_valid));

    dac_mux u_mux (
        .clk(clk), .rst(rst), .core_en(core_en), .dac_mux_sel(dac_mux_sel),
        .sample_valid(sample_valid), .core_valid(core_valid),
        .e1(e1), .e2(e2), .d(d), .x(x), .dac_sample(dac_sample));

    i2s_tx #(.IN_SHIFT(TX_SHIFT)) u_tx (
        .clk(clk), .rst(rst), .bclk_fall_en(fall_en), .bit_cnt(bit_cnt),
        .sample_in(dac_sample), .sdat_o(dac_din));
endmodule
