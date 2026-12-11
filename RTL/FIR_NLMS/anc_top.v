// ============================================================================
// anc_top : Adaptive Noise & Crosstalk Canceller - complete datapath
//
//   VAD  ->  talking
//   FIR-1 + NLMS-1 (K1 = 20)   noise canceller      e1 = d - W1 * [e2, e2 hist]
//   FIR-2 + NLMS-2 (K2 = 10)   crosstalk canceller  e2 = x - W2 * [e1 hist]
//   z^-1 chains buf_x (19) and buf_e1 (10), MUX selecting e2 (x or x - y2)
//
//   Per-sample schedule (spec section 9), started by 'sample_valid':
//     1. PRE-PASS  : FIR-1 full pass, tap 0 = x            -> e1_curr
//     2. VAD       : en strobe with (d, x, e1_curr); wait for vad.done; talking
//     3a talking=1 : FIR-2 -> e2 ; FIR-1 tap-0 re-pass with e2 -> e1 ;
//                    NLMS-2 learns (e2, u2)                    [W1 frozen]
//     3b talking=0 : e2 = x, e1 = e1_curr ; NLMS-1 learns (e1, u1) [W2 bypassed]
//     4. FINISH    : e1_out valid, buf_x <- e2, buf_e1 <- e1 (both always shift)
//
//   Weight updates take effect from the NEXT sample.
//
//   Cycle cost (K1=20, K2=10), measured:   VAD_MULT_MODE=1 (parallel mult) ~ 90
//   clocks, VAD_MULT_MODE=0 (bit-serial, no DSP) up to ~ 190, against 3125 per
//   sample at 50 MHz / 16 kHz.
//
//   Notes
//     * sample_valid must not arrive while 'busy' is high.
//     * soft_rst: pulse it between samples (busy = 0).  It flushes weights,
//       delay lines AND the VAD state (powers, floors, hangover, warm-up).
//     * k1_len / k2_len / mu / freeze / leak are latched at sample start;
//       VAD configuration inputs are latched by the VAD at its 'en'.
//     * k_len ports are $clog2(K_MAX+1) bits wide (5 / 4); an AXI 6-bit field
//       must be clamped and truncated by the caller.
//     * floor_min must be driven with the intended FLOOR_MIN (spec default
//       32'h0000_1000 = 2^12).  A value of 0 is clamped to 1 by the VAD, which
//       makes the VAD blind (spec 14.D "FLOOR_MIN encoding").
//     * core_en = 0 bypasses everything (out = d); the VAD is not evaluated on
//       bypassed samples, so its state is frozen during bypass.
// ============================================================================
module anc_top #(
    parameter K1_MAX         = 20,
    parameter K2_MAX         = 10,
    parameter EPS1_INT       = 32'd4194304,       // 2^22
    parameter EPS2_INT       = 32'd16777216,      // 2^24
    parameter W              = 16,                // Q3.13 audio
    parameter WQ_W           = 24,                // Q2.22 weights
    parameter PWR_W          = 32,                // Q6.26 powers
    parameter VAD_MULT_MODE  = 1,                 // 1: one parallel multiplier, 0: bit-serial (no DSP)
    parameter K1_W           = $clog2(K1_MAX + 1),
    parameter K2_W           = $clog2(K2_MAX + 1)
)(
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 soft_rst,          // sync flush: weights, delay lines, VAD

    // ---------------------------------------------------------- audio in
    input  wire                 sample_valid,      // 1-clock strobe, d_in/x_in valid
    input  wire signed [W-1:0]  d_in,              // primary mic   (Q3.13)
    input  wire signed [W-1:0]  x_in,              // reference mic (Q3.13)

    // ---------------------------------------------------------- configuration
    input  wire                 core_en,           // 0: out = d_in, no filtering/learning
    input  wire                 freeze_w1,
    input  wire                 freeze_w2,
    input  wire                 leaky_w2_en,
    input  wire                 zero_unused_taps,
    input  wire [K1_W-1:0]      k1_len,
    input  wire [K2_W-1:0]      k2_len,
    input  wire [3:0]           mu1_shift,         // spec default 7
    input  wire [3:0]           mu2_shift,         // spec default 8
    input  wire [7:0]           vad_hangover_cfg,  // reload = cfg + 1 (spec default 255 -> 256)
    input  wire [PWR_W-1:0]     floor_min,         // FLOOR_MIN (spec default 4096)
    input  wire                 force_vad_en,
    input  wire                 force_vad_val,

    // ---------------------------------------------------------- outputs
    output reg  signed [W-1:0]  e1_out,            // enhanced speech
    output reg  signed [W-1:0]  e2_out,            // cleaned reference (probe)
    output reg                  out_valid,         // 1-clock pulse with e1_out
    output wire                 busy,

    // ---------------------------------------------------------- status / telemetry
    output wire                 talking,           // VAD state (previous sample while busy)
    output wire                 speech_detected,
    output wire [PWR_W-1:0]     pwr_d,             // P_d   (Q6.26)
    output wire [PWR_W-1:0]     pwr_x,             // P_x
    output wire [PWR_W-1:0]     pwr_e1,            // P_e1
    output wire [PWR_W-1:0]     pwr_floor,         // P_e1_floor
    output wire signed [W-1:0]  e1_curr,           // pre-pass error (debug)
    input  wire                 clip_clr,          // clear sticky clip flags
    output reg                  clip_e1,           // sticky
    output reg                  clip_e2,           // sticky
    output wire                 w1_sat,            // pulse: a W1 tap clamped
    output wire                 w2_sat,            // pulse: a W2 tap clamped

    // ---------------------------------------------------------- coefficient window
    input  wire                 cw_we,             // accepted only while idle
    input  wire                 cw_bank,           // 0 = W1, 1 = W2
    input  wire [5:0]           cw_idx,
    input  wire [WQ_W-1:0]      cw_wdata,
    output wire [WQ_W-1:0]      cw_rdata
);

    // =========================================================== FSM
    localparam [3:0] S_IDLE     = 4'd0,
                     S_ZERO     = 4'd1,
                     S_PRE_GO   = 4'd2,
                     S_PRE_WAIT = 4'd3,
                     S_VAD_GO   = 4'd4,
                     S_VAD_WAIT = 4'd5,
                     S_N1_GO    = 4'd6,
                     S_N1_WAIT  = 4'd7,
                     S_F2_GO    = 4'd8,
                     S_F2_WAIT  = 4'd9,
                     S_T0_GO    = 4'd10,
                     S_T0_WAIT  = 4'd11,
                     S_N2_GO    = 4'd12,
                     S_N2_WAIT  = 4'd13,
                     S_FIN      = 4'd14,
                     S_BYP      = 4'd15;

    reg [3:0]            state;

    // per-sample latched values
    reg signed [W-1:0]   d_r, x_r;
    reg [K1_W-1:0]       k1_r;
    reg [K2_W-1:0]       k2_r;
    reg [3:0]            mu1_r, mu2_r;
    reg                  f1_r, f2_r, leak_r, zero_r;
    reg                  talking_r;          // 0 until the VAD answers, then this sample's decision
    reg                  clip1_r, clip2_r;

    assign busy = (state != S_IDLE);

    // strobes (combinational from state, blocks sample them at the clock edge)
    wire fir1_start  = (state == S_PRE_GO);
    wire fir1_tap0   = (state == S_T0_GO);
    wire fir2_start  = (state == S_F2_GO);
    wire nlms1_start = (state == S_N1_GO);
    wire nlms2_start = (state == S_N2_GO);
    wire vad_en      = (state == S_VAD_GO);
    wire zero_req    = (state == S_ZERO);
    wire shift_en    = (state == S_FIN);      // both z^-1 chains shift once per sample

    // =========================================================== datapath wires
    wire [K1_MAX*WQ_W-1:0]   w1_q;
    wire [K2_MAX*WQ_W-1:0]   w2_q;

    wire [(K1_MAX-1)*W-1:0]  buf_x_bus;       // e2[n-1] ... e2[n-19]  = u1_rest
    wire [K2_MAX*W-1:0]      buf_e1_bus;      // e1[n-1] ... e1[n-10]
    wire signed [W-1:0]      u2_0    = buf_e1_bus[W-1:0];            // e1[n-1]
    wire [(K2_MAX-1)*W-1:0]  u2_rest = buf_e1_bus[K2_MAX*W-1:W];     // e1[n-2 .. n-10]

    wire signed [W-1:0] y1, fir1_e, y2, e2_fir2;
    wire signed [W-1:0] e2;                   // MUX output
    // fir1_e is the FIR-1 error register: it holds e1_curr after the pre-pass
    // and the final e1 after the tap-0 pass (or it IS e1 when talking = 0).
    wire fir1_valid, fir1_busy, fir1_clip_y, fir1_clip_e;
    wire fir2_valid, fir2_busy, fir2_clip_y, fir2_clip_e;
    wire nlms1_busy, nlms1_done, nlms2_busy, nlms2_done;
    wire vad_busy, vad_done, vad_talking, vad_talking_q;
    wire [WQ_W-1:0] rd1, rd2;

    assign e1_curr = fir1_e;                  // meaningful while the VAD runs

    // ---------------------------------------------------------- VAD
    vad #(.DATA_W(W), .PWR_W(PWR_W), .MULT_MODE(VAD_MULT_MODE)) u_vad (
        .clk(clk), .rst_n(rst_n), .soft_rst(soft_rst),
        .en(vad_en),
        .d_q(d_r), .x_q(x_r), .e1_curr(fir1_e),
        .cfg_hang_reload({1'b0, vad_hangover_cfg} + 9'd1),
        .cfg_floor_min(floor_min),
        .force_vad_en(force_vad_en), .force_vad_val(force_vad_val),
        .busy(vad_busy), .done(vad_done),
        .speech_detected(speech_detected),
        .talking(vad_talking), .talking_q(vad_talking_q),
        .p_d(pwr_d), .p_x(pwr_x), .p_e1(pwr_e1), .p_e1_floor(pwr_floor)
    );
    assign talking = vad_talking;

    // ---------------------------------------------------------- MUX (figure, sel = talking)
    //   0 : e2 = x
    //   1 : e2 = x - y2   (FIR-2 error output, d_in = x)
    mux2 #(.W(W)) u_mux_e2 (
        .sel (talking_r),
        .in0 (x_r),
        .in1 (e2_fir2),
        .y   (e2)
    );

    // ---------------------------------------------------------- FIR-1 / NLMS-1
    fir_mac #(.K_MAX(K1_MAX)) u_fir1 (
        .clk(clk), .rst_n(rst_n),
        .start(fir1_start), .tap0_only(fir1_tap0),
        .k_len(k1_r),
        .d_in(d_r),
        .u0(e2),                              // pre-pass: e2 = x (talking_r = 0); tap-0 pass: e2
        .u_rest(buf_x_bus),
        .w_q(w1_q),
        .y_out(y1), .e_out(fir1_e),
        .valid(fir1_valid), .busy(fir1_busy),
        .clip_y(fir1_clip_y), .clip_e(fir1_clip_e)
    );

    nlms_upd #(.K_MAX(K1_MAX), .EPS_INT(EPS1_INT)) u_nlms1 (
        .clk(clk), .rst_n(rst_n), .clear(soft_rst),
        .start(nlms1_start), .freeze(1'b0), .leak_en(1'b0),
        .k_len(k1_r), .mu_shift(mu1_r),
        .e_in(fir1_e),                        // e1
        .u0(e2),                              // = x (talking = 0 whenever NLMS-1 runs)
        .u_rest(buf_x_bus),
        .zero_req(zero_req & zero_r),
        .w_q(w1_q),
        .busy(nlms1_busy), .done(nlms1_done), .w_sat(w1_sat),
        .cw_we(cw_we & ~cw_bank & (state == S_IDLE)),
        .cw_idx(cw_idx), .cw_wdata(cw_wdata), .cw_rdata(rd1)
    );

    // ---------------------------------------------------------- FIR-2 / NLMS-2
    fir_mac #(.K_MAX(K2_MAX)) u_fir2 (
        .clk(clk), .rst_n(rst_n),
        .start(fir2_start), .tap0_only(1'b0),
        .k_len(k2_r),
        .d_in(x_r),                           // FIR-2 subtracts its estimate from x
        .u0(u2_0), .u_rest(u2_rest),          // e1[n-1] ... e1[n-10]  (no tap on current e1)
        .w_q(w2_q),
        .y_out(y2), .e_out(e2_fir2),
        .valid(fir2_valid), .busy(fir2_busy),
        .clip_y(fir2_clip_y), .clip_e(fir2_clip_e)
    );

    nlms_upd #(.K_MAX(K2_MAX), .EPS_INT(EPS2_INT)) u_nlms2 (
        .clk(clk), .rst_n(rst_n), .clear(soft_rst),
        .start(nlms2_start), .freeze(1'b0), .leak_en(leak_r),
        .k_len(k2_r), .mu_shift(mu2_r),
        .e_in(e2_fir2),                       // e2
        .u0(u2_0), .u_rest(u2_rest),
        .zero_req(zero_req & zero_r),
        .w_q(w2_q),
        .busy(nlms2_busy), .done(nlms2_done), .w_sat(w2_sat),
        .cw_we(cw_we & cw_bank & (state == S_IDLE)),
        .cw_idx(cw_idx), .cw_wdata(cw_wdata), .cw_rdata(rd2)
    );

    assign cw_rdata = cw_bank ? rd2 : rd1;

    // ---------------------------------------------------------- z^-1 chains
    z_delay_line #(.W(W), .N(K1_MAX-1)) u_buf_x (      // e2 history
        .clk(clk), .rst_n(rst_n), .clear(soft_rst),
        .shift_en(shift_en), .din(e2), .dout(buf_x_bus)
    );

    z_delay_line #(.W(W), .N(K2_MAX)) u_buf_e1 (       // e1 history
        .clk(clk), .rst_n(rst_n), .clear(soft_rst),
        .shift_en(shift_en), .din(fir1_e), .dout(buf_e1_bus)
    );

    // =========================================================== control FSM
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= S_IDLE;
            d_r       <= {W{1'b0}};
            x_r       <= {W{1'b0}};
            k1_r      <= {{(K1_W-1){1'b0}}, 1'b1};
            k2_r      <= {{(K2_W-1){1'b0}}, 1'b1};
            mu1_r     <= 4'd0;
            mu2_r     <= 4'd0;
            f1_r      <= 1'b0;
            f2_r      <= 1'b0;
            leak_r    <= 1'b0;
            zero_r    <= 1'b0;
            talking_r <= 1'b0;
            clip1_r   <= 1'b0;
            clip2_r   <= 1'b0;
            e1_out    <= {W{1'b0}};
            e2_out    <= {W{1'b0}};
            out_valid <= 1'b0;
            clip_e1   <= 1'b0;
            clip_e2   <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            if (clip_clr) begin clip_e1 <= 1'b0; clip_e2 <= 1'b0; end

            if (soft_rst) begin
                state <= S_IDLE;
            end else begin
                case (state)
                    S_IDLE: if (sample_valid) begin
                        d_r       <= d_in;
                        x_r       <= x_in;
                        k1_r      <= k1_len;
                        k2_r      <= k2_len;
                        mu1_r     <= mu1_shift;
                        mu2_r     <= mu2_shift;
                        f1_r      <= freeze_w1;
                        f2_r      <= freeze_w2;
                        leak_r    <= leaky_w2_en;
                        zero_r    <= zero_unused_taps;
                        talking_r <= 1'b0;
                        state     <= !core_en          ? S_BYP :
                                     zero_unused_taps  ? S_ZERO : S_PRE_GO;
                    end

                    S_BYP: begin                              // core_en = 0: d goes straight out
                        e1_out    <= d_r;
                        out_valid <= 1'b1;
                        state     <= S_IDLE;
                    end

                    S_ZERO:     state <= S_PRE_GO;            // taps >= k_len cleared this cycle

                    S_PRE_GO:   state <= S_PRE_WAIT;

                    S_PRE_WAIT: if (fir1_valid) begin
                        clip1_r <= fir1_clip_e | fir1_clip_y;
                        state   <= S_VAD_GO;
                    end

                    S_VAD_GO:   state <= S_VAD_WAIT;          // vad_en = 1 in this state

                    S_VAD_WAIT: if (vad_done) begin           // vad_talking = THIS sample's decision
                        talking_r <= vad_talking;
                        state     <= vad_talking ? S_F2_GO :
                                     f1_r        ? S_FIN   : S_N1_GO;
                    end

                    // ---- talking = 0 : W1 learns, W2 bypassed
                    S_N1_GO:    state <= S_N1_WAIT;
                    S_N1_WAIT:  if (nlms1_done) state <= S_FIN;

                    // ---- talking = 1 : FIR-2, FIR-1 tap-0 re-pass, W2 learns
                    S_F2_GO:    state <= S_F2_WAIT;
                    S_F2_WAIT:  if (fir2_valid) begin
                        clip2_r <= fir2_clip_e | fir2_clip_y;
                        state   <= S_T0_GO;
                    end
                    S_T0_GO:    state <= S_T0_WAIT;
                    S_T0_WAIT:  if (fir1_valid) begin
                        clip1_r <= fir1_clip_e | fir1_clip_y;
                        state   <= f2_r ? S_FIN : S_N2_GO;
                    end
                    S_N2_GO:    state <= S_N2_WAIT;
                    S_N2_WAIT:  if (nlms2_done) state <= S_FIN;

                    S_FIN: begin                              // delay lines shift on this edge
                        e1_out    <= fir1_e;
                        e2_out    <= e2;
                        out_valid <= 1'b1;
                        if (clip1_r)              clip_e1 <= 1'b1;
                        if (talking_r && clip2_r) clip_e2 <= 1'b1;
                        state     <= S_IDLE;
                    end

                    default: state <= S_IDLE;
                endcase
            end
        end
    end

endmodule
