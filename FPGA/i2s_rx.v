// i2s_rx.v
// I2S receiver for 2x INMP441 sharing one SD line (L mic -> d, R mic -> x).
// Runs entirely in the system clock domain using the clkgen strobes.
//
// Each 32-bit slot = 24 data bits (MSB first, 1 BCLK after the WS edge) + 8
// padding bits. The slot word is complete right after the rising edge with
// bit_cnt == 0 (the "p1" edge of the NEXT slot), so that is where it is
// latched. ws at that moment is the NEW slot, hence ws=1 => left word done.
//
// Sample conversion (matches the MATLAB model):
//     sample16 = raw24 >>> IN_SHIFT      (raw24 = slot[31:8])
//   IN_SHIFT = 8  -> raw24[23:8]  (spec default, mic full scale = +/-4.0)
//   IN_SHIFT = 10 -> mic full scale = +/-1.0 convention
//   IN_SHIFT < 8  -> digital gain, saturates
//
// d_q / x_q update TOGETHER, one frame apart, on the cycle sample_valid
// pulses, and stay stable for a full frame (the core may read them any time).
//
// Start-up: the first slots after reset are not aligned with the mic, and the
// INMP441 needs tens of ms to wake up. The first STARTUP_FRAMES aligned
// frames are discarded (outputs stay 0, no sample_valid).
module i2s_rx #(
    parameter integer IN_SHIFT       = 10,
    parameter integer STARTUP_FRAMES = 2048     // 2048 frames = 128 ms @16 kHz
)(
    input  wire               clk,
    input  wire               rst,
    input  wire               bclk_rise_en,
    input  wire [4:0]         bit_cnt,
    input  wire               ws,
    input  wire               sd_in,            // async pin
    output reg  signed [15:0] d_q,
    output reg  signed [15:0] x_q,
    output reg                sample_valid
);
    // ---- input synchronizer (pin -> clk) ---------------------------------
    reg sd_m, sd_s;
    always @(posedge clk) begin
        sd_m <= sd_in;
        sd_s <= sd_m;
    end

    // ---- 24 -> 16 bit conversion -----------------------------------------
    function signed [15:0] slice16;
        input [31:0] w;
        reg signed [23:0] raw;
        reg signed [23:0] sh;
        begin
            raw = w[31:8];
            sh  = raw >>> IN_SHIFT;
            if      (sh >  24'sd32767)  slice16 = 16'sh7FFF;
            else if (sh < -24'sd32768)  slice16 = 16'sh8000;
            else                        slice16 = sh[15:0];
        end
    endfunction

    // ---- shift register and word capture ---------------------------------
    reg  [31:0]        sr;
    reg  signed [15:0] d_hold;
    reg                seen_ws1;    // first WS 0->1 seen (mic is now in sync)
    reg                aligned;     // first right word after that completed
    reg                left_ok;     // a valid left word is waiting for its right
    reg  [15:0]        frame_cnt;

    wire [31:0] sr_next = {sr[30:0], sd_s};

    always @(posedge clk) begin
        sample_valid <= 1'b0;
        if (rst) begin
            sr        <= 32'd0;
            d_hold    <= 16'sd0;
            d_q       <= 16'sd0;
            x_q       <= 16'sd0;
            seen_ws1  <= 1'b0;
            aligned   <= 1'b0;
            left_ok   <= 1'b0;
            frame_cnt <= 16'd0;
        end else if (bclk_rise_en) begin
            sr <= sr_next;
            if (bit_cnt == 5'd0) begin
                if (ws) begin
                    // LEFT word (previous slot, WS=0) just completed
                    seen_ws1 <= 1'b1;
                    if (aligned) begin
                        d_hold  <= slice16(sr_next);
                        left_ok <= 1'b1;
                    end
                end else if (seen_ws1) begin
                    // RIGHT word (previous slot, WS=1) just completed
                    aligned <= 1'b1;
                    if (left_ok) begin
                        left_ok <= 1'b0;
                        if (frame_cnt >= STARTUP_FRAMES) begin
                            d_q          <= d_hold;
                            x_q          <= slice16(sr_next);
                            sample_valid <= 1'b1;
                        end else begin
                            frame_cnt <= frame_cnt + 1'b1;
                        end
                    end
                end
            end
        end
    end
endmodule
