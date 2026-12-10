// dac_mux.v  (v2: frame-aligned DAC update)
// Selects what is sent to the DAC and holds it in a register that changes ONLY
// on 'sample_valid' (the frame tick from i2s_rx). Result:
//   * L and R words of a frame always carry the same sample
//   * latency is fixed: the DAC plays the set of frame n-1 during frame n
//     (one frame = 62.5 us), independent of when the core finishes
//
// How: the four sources are held for one frame in registers
//   e1_r / e2_r : captured on core_valid (core must pulse out_valid BEFORE the
//                 next sample_valid, ~3072 clocks after the previous one)
//   d_r  / x_r  : captured on sample_valid (delays d and x by one frame so
//                 they stay time-aligned with e1 / e2)
// At the next sample_valid the selected one is copied into dac_sample.
//   core_en = 0 : ANC bypassed, (delayed) d goes to the DAC - does not need
//                 core_valid, so it works even if the core is gated off
//   core_en = 1 : dac_mux_sel 00 e1, 01 d, 10 x, 11 e2
// core_en / dac_mux_sel take effect at the next sample_valid (sample boundary).
module dac_mux (
    input  wire               clk,
    input  wire               rst,
    input  wire               core_en,
    input  wire [1:0]         dac_mux_sel,
    input  wire               sample_valid,   // frame tick from i2s_rx
    input  wire               core_valid,     // out_valid from the core
    input  wire signed [15:0] e1,
    input  wire signed [15:0] e2,
    input  wire signed [15:0] d,
    input  wire signed [15:0] x,
    output reg  signed [15:0] dac_sample
);
    reg signed [15:0] e1_r, e2_r, d_r, x_r;
    reg signed [15:0] sel;

    always @* begin
        if (!core_en) sel = d_r;
        else case (dac_mux_sel)
            2'b00:   sel = e1_r;
            2'b01:   sel = d_r;
            2'b10:   sel = x_r;
            default: sel = e2_r;
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            e1_r <= 16'sd0; e2_r <= 16'sd0;
            d_r  <= 16'sd0; x_r  <= 16'sd0;
            dac_sample <= 16'sd0;
        end else begin
            if (core_valid) begin
                e1_r <= e1;
                e2_r <= e2;
            end
            if (sample_valid) begin
                dac_sample <= sel;      // set of the previous frame
                d_r <= d;               // new frame's d / x (already updated)
                x_r <= x;
            end
        end
    end
endmodule
