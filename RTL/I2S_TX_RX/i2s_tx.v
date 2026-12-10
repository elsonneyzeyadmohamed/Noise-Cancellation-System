// i2s_tx.v
// I2S transmitter for the PCM5102A (slave). Same sample goes to L and R.
// Single clock domain, driven by the clkgen strobes.
//
//   word32 = { sat24( sample <<< IN_SHIFT ), 8'h00 }
//   IN_SHIFT = 8 -> { sample, 16'h0000 }  (mirrors i2s_rx so DAC level = mic level)
//
// MSB is loaded on the falling edge with bit_cnt==0 (F1: one BCLK after the WS
// edge), then shifted on every following falling edge; the LSB therefore
// appears on the falling edge where WS toggles, as I2S requires.
// sdat_o is a register -> it drives the pin directly and changes together
// with the BCLK falling edge (hold at the DAC's rising-edge sampling is safe).
module i2s_tx #(
    parameter integer IN_SHIFT = 8
)(
    input  wire               clk,
    input  wire               rst,
    input  wire               bclk_fall_en,
    input  wire [4:0]         bit_cnt,
    input  wire signed [15:0] sample_in,    // held sample, Q3.13
    output wire               sdat_o
);
    wire signed [39:0] wide = $signed({{24{sample_in[15]}}, sample_in}) <<< IN_SHIFT;
    reg  signed [23:0] out24;
    always @* begin
        if      (wide >  40'sd8388607)  out24 = 24'sh7FFFFF;
        else if (wide < -40'sd8388608)  out24 = 24'sh800000;
        else                            out24 = wide[23:0];
    end
    wire [31:0] word32 = {out24, 8'h00};

    reg [31:0] sr;
    assign sdat_o = sr[31];

    always @(posedge clk) begin
        if (rst) begin
            sr <= 32'd0;
        end else if (bclk_fall_en) begin
            if (bit_cnt == 5'd0) sr <= word32;
            else                 sr <= {sr[30:0], 1'b0};
        end
    end
endmodule
