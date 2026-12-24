// dac_mux.v  (v3: two sources only - direct speech or enhanced output)
// Selects what is sent to the DAC and holds it in a register that changes ONLY
// on 'sample_valid' (the frame tick from i2s_rx). Result:
//   * L and R words of a frame always carry the same sample
//   * latency is fixed: the DAC plays the set of frame n-1 during frame n
//     (one frame = 62.5 us), independent of when the core finishes
//
//   core_en = 1 : enhanced output  e1  (ANC active)
//   core_en = 0 : direct speech    d   (ANC bypassed; needs no core_valid, so
//                                       it works even if the core is gated off)
//
// How: both sources are held for one frame in registers
//   e1_r : captured on core_valid (core must pulse out_valid BEFORE the next
//          sample_valid, ~3072 clocks after the previous one)
//   d_r  : captured on sample_valid (delays d by one frame so it stays
//          time-aligned with e1)
// At the next sample_valid the selected one is copied into dac_sample.
// core_en takes effect at the next sample_valid (sample boundary).
module dac_mux (
    input  wire               clk,
    input  wire               rst,
    input  wire               core_en,        // 1 = e1 (enhanced), 0 = d (direct)
    input  wire               sample_valid,   // frame tick from i2s_rx
    input  wire               core_valid,     // out_valid from the core
    input  wire signed [15:0] e1,
    input  wire signed [15:0] d,
    output reg  signed [15:0] dac_sample
);
    reg signed [15:0] e1_r, d_r;
    wire signed [15:0] sel = core_en ? e1_r : d_r;

    always @(posedge clk) begin
        if (rst) begin
            e1_r       <= 16'sd0;
            d_r        <= 16'sd0;
            dac_sample <= 16'sd0;
        end else begin
            if (core_valid) e1_r <= e1;
            if (sample_valid) begin
                dac_sample <= sel;      // set of the previous frame
                d_r        <= d;        // new frame's d (already updated)
            end
        end
    end
endmodule
