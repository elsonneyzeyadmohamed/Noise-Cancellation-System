module anc_top #(
    parameter K1_MAX         = 128,
    parameter K2_MAX         = 16,
    parameter EPS1_INT       = 32'd4194304,       // 2^22
    parameter EPS2_INT       = 32'd16777216,      // 2^24
    parameter W              = 16,                // Q3.13 audio
    parameter WQ_W           = 24,                // Q2.22 weights
    parameter PWR_W          = 32,                // Q6.26 powers
    parameter VAD_MULT_MODE  = 0,                 // 1: one parallel multiplier, 0: bit-serial (no DSP)
    parameter K1_W           = $clog2(K1_MAX + 1),
    parameter K2_W           = $clog2(K2_MAX + 1),
    parameter K1_AW          = $clog2(K1_MAX),
    parameter K2_AW          = $clog2(K2_MAX),

    // ---------------------------------------------------------- fixed configuration
    // (formerly input ports; now elaboration-time constants)
    parameter                 CORE_EN           = 1'b1,         // 0: out = d_in, no filtering/learning
    parameter                 FREEZE_W1         = 1'b0,
    parameter                 FREEZE_W2         = 1'b0,
    parameter                 LEAKY_W2_EN       = 1'b0,
    parameter                 ZERO_UNUSED_TAPS  = 1'b0,
    parameter [K1_W-1:0]      K1_LEN            = K1_MAX,
    parameter [K2_W-1:0]      K2_LEN            = K2_MAX,
    parameter [3:0]           MU1_SHIFT         = 4'd6,         // mu=1/64 (fast & stable)
    parameter [3:0]           MU2_SHIFT         = 4'd8,         // spec default 8
    parameter [7:0]           VAD_HANGOVER_CFG  = 8'd255,       // reload = cfg + 1 -> 256
    parameter [PWR_W-1:0]     FLOOR_MIN         = 32'd4096,     // spec default 4096
    parameter                 FORCE_VAD_EN      = 1'b0,         // VAD enabled: freeze W1 during speech
    parameter                 FORCE_VAD_VAL     = 1'b0
)(
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 soft_rst,          // sync flush: weights, delay lines, VAD

    // ---------------------------------------------------------- audio in
    input  wire                 sample_valid,      // 1-clock strobe, d_in/x_in valid
    input  wire signed [W-1:0]  d_in,              // primary mic   (Q3.13)
    input  wire signed [W-1:0]  x_in,              // reference mic (Q3.13)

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

    // =========================================================== datapath wires (M9K RAM-backed)
    wire [K1_AW-1:0]         fir1_w_addr, fir1_u_addr, nlms1_u_addr;
    wire signed [WQ_W-1:0]   w1_rdata;
    wire signed [W-1:0]      u1_rdata;
    wire [K1_AW-1:0]         buf_x_rdk = fir1_busy ? fir1_u_addr : nlms1_u_addr;

    wire [K2_AW-1:0]         fir2_w_addr, fir2_u_addr, nlms2_u_addr;
    wire signed [WQ_W-1:0]   w2_rdata;
    wire signed [W-1:0]      u2_rdata;
    wire [K2_AW-1:0]         buf_e1_rdk = fir2_busy ? fir2_u_addr : nlms2_u_addr;

    reg  signed [W-1:0]      e1_prev;         // e1[n-1] = u2_0
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)        e1_prev <= {W{1'b0}};
        else if (soft_rst) e1_prev <= {W{1'b0}};
        else if (shift_en) e1_prev <= fir1_e;
    end

    wire signed [W-1:0] y1, fir1_e, y2, e2_fir2;
    wire signed [W-1:0] e2;                   // MUX output
    wire fir1_valid, fir1_busy, fir1_clip_y, fir1_clip_e;
    wire fir2_valid, fir2_busy, fir2_clip_y, fir2_clip_e;
    wire nlms1_busy, nlms1_done, nlms2_busy, nlms2_done;
    wire vad_busy, vad_done, vad_talking, vad_talking_q;

    assign e1_curr = fir1_e;                  // meaningful while the VAD runs

    // ---------------------------------------------------------- VAD
    vad #(.DATA_W(W), .PWR_W(PWR_W), .MULT_MODE(VAD_MULT_MODE)) u_vad (
        .clk(clk), .rst_n(rst_n), .soft_rst(soft_rst),
        .en(vad_en),
        .d_q(d_r), .x_q(x_r), .e1_curr(fir1_e),
        .cfg_hang_reload({1'b0, VAD_HANGOVER_CFG} + 9'd1),
        .cfg_floor_min(FLOOR_MIN),
        .force_vad_en(FORCE_VAD_EN), .force_vad_val(FORCE_VAD_VAL),
        .busy(vad_busy), .done(vad_done),
        .speech_detected(speech_detected),
        .talking(vad_talking), .talking_q(vad_talking_q),
        .p_d(pwr_d), .p_x(pwr_x), .p_e1(pwr_e1), .p_e1_floor(pwr_floor)
    );
    assign talking = vad_talking;

    // ---------------------------------------------------------- MUX (figure, sel = talking)
    mux2 #(.W(W)) u_mux_e2 (
        .sel (talking_r),
        .in0 (x_r),
        .in1 (e2_fir2),
        .y   (e2)
    );

    // ---------------------------------------------------------- FIR-1 / NLMS-1 (M9K RAM)
    fir_mac_ram #(.K_MAX(K1_MAX)) u_fir1 (
        .clk(clk), .rst_n(rst_n),
        .start(fir1_start), .tap0_only(fir1_tap0),
        .k_len(k1_r),
        .d_in(d_r),
        .u0(e2),
        .w_addr(fir1_w_addr), .w_rdata(w1_rdata),
        .u_addr(fir1_u_addr), .u_rdata(u1_rdata),
        .y_out(y1), .e_out(fir1_e),
        .valid(fir1_valid), .busy(fir1_busy),
        .clip_y(fir1_clip_y), .clip_e(fir1_clip_e)
    );

    nlms_upd_ram #(.K_MAX(K1_MAX), .EPS_INT(EPS1_INT)) u_nlms1 (
        .clk(clk), .rst_n(rst_n),
        .start(nlms1_start), .freeze(1'b0), .leak_en(1'b0),
        .k_len(k1_r), .mu_shift(mu1_r),
        .e_in(fir1_e),
        .u0(e2),
        .u_addr(nlms1_u_addr), .u_rdata(u1_rdata),
        .fir_w_addr(fir1_w_addr), .fir_w_rdata(w1_rdata),
        .busy(nlms1_busy), .done(nlms1_done), .w_sat(w1_sat)
    );

    // ---------------------------------------------------------- FIR-2 / NLMS-2 (M9K RAM)
    fir_mac_ram #(.K_MAX(K2_MAX)) u_fir2 (
        .clk(clk), .rst_n(rst_n),
        .start(fir2_start), .tap0_only(1'b0),
        .k_len(k2_r),
        .d_in(x_r),
        .u0(e1_prev),
        .w_addr(fir2_w_addr), .w_rdata(w2_rdata),
        .u_addr(fir2_u_addr), .u_rdata(u2_rdata),
        .y_out(y2), .e_out(e2_fir2),
        .valid(fir2_valid), .busy(fir2_busy),
        .clip_y(fir2_clip_y), .clip_e(fir2_clip_e)
    );

    nlms_upd_ram #(.K_MAX(K2_MAX), .EPS_INT(EPS2_INT)) u_nlms2 (
        .clk(clk), .rst_n(rst_n),
        .start(nlms2_start), .freeze(1'b0), .leak_en(leak_r),
        .k_len(k2_r), .mu_shift(mu2_r),
        .e_in(e2_fir2),
        .u0(e1_prev),
        .u_addr(nlms2_u_addr), .u_rdata(u2_rdata),
        .fir_w_addr(fir2_w_addr), .fir_w_rdata(w2_rdata),
        .busy(nlms2_busy), .done(nlms2_done), .w_sat(w2_sat)
    );

    assign cw_rdata = {WQ_W{1'b0}};

    // ---------------------------------------------------------- z^-1 M9K circular buffers
    z_delay_ram #(.W(W), .N(K1_MAX)) u_buf_x (
        .clk(clk), .rst_n(rst_n),
        .shift_en(shift_en), .din(e2),
        .rd_k(buf_x_rdk), .rd_data(u1_rdata)
    );

    z_delay_ram #(.W(W), .N(K2_MAX)) u_buf_e1 (
        .clk(clk), .rst_n(rst_n),
        .shift_en(shift_en), .din(e1_prev),
        .rd_k(buf_e1_rdk), .rd_data(u2_rdata)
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
                        k1_r      <= K1_LEN;
                        k2_r      <= K2_LEN;
                        mu1_r     <= MU1_SHIFT;
                        mu2_r     <= MU2_SHIFT;
                        f1_r      <= FREEZE_W1;
                        f2_r      <= FREEZE_W2;
                        leak_r    <= LEAKY_W2_EN;
                        zero_r    <= ZERO_UNUSED_TAPS;
                        talking_r <= 1'b0;
                        state     <= !CORE_EN          ? S_BYP :
                                     ZERO_UNUSED_TAPS  ? S_ZERO : S_PRE_GO;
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
