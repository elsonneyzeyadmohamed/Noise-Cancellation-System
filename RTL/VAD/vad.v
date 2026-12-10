//==============================================================================
// Module  : vad          (plain Verilog-2001)  -- MULTICYCLE / LOW-DSP VERSION
// Project : Adaptive Noise & Crosstalk Canceller (IEEE CASS - FPGA)
// Spec    : "ANC Crosstalk Canceller System Description v2", sections 8, 9, 14
//
// Arithmetic is IDENTICAL to the validated single-cycle VAD (same EMA, same
// floors, same integer-exact thresholds, same hangover / warm-up). Only the
// schedule changed:
//
//   Original : 3 squarers (16x16) + 2 cross products (32x32->64) + 5 constant
//              multipliers, all combinational in the `en` cycle.
//   Now      : ONE shared multiplier (vad_mult), used 5 times in sequence
//              (d^2, x^2, e1^2, then P_d*P_x_bg and P_x*P_d_bg). All threshold
//              constants (x2, x2.5, x2.25, x1.375, x4) are shift-and-add, so no
//              multiplier is inferred for them.
//
// Timing contract (CHANGED vs the combinational version)
//   * pulse `en` for ONE cycle with d_q / x_q / e1_curr valid (they are latched
//     internally, as are cfg_* and force_* ports) ; `en` while busy is ignored.
//   * wait for `done` (1-cycle pulse). In that cycle `speech_detected`,
//     `talking`, `talking_q` and all p_* telemetry hold the result of THIS sample
//     and stay stable until the next `done`.
//   * latency (measured, full-scale worst case): MULT_MODE=0 -> 119 cycles (data
//     dependent, small signals finish sooner), MULT_MODE=1 -> 18 cycles.
//     Budget: 3125 cycles/sample @ 50 MHz / 16 kHz.
//   * talking_q == talking (registered). Both kept so the port list is unchanged.
//     While busy they still show the PREVIOUS sample (= talking_prev), which is
//     exactly what gates the slow floors, as in the spec.
//
// Verified against the MATLAB bit-true model (Fixed_point.m) by the original
// design:  [A1] decision uses UPDATED (this-sample) P_* and *_bg values.
//          [A2] slow trackers use the UPDATED fast power P (not v) as input.
//==============================================================================

module vad #(
  //--------------------------------------------------------------------------
  // Word lengths
  //--------------------------------------------------------------------------
  parameter DATA_W     = 16,   // Audio sample width, Q3.13 signed
  parameter PWR_W      = 32,   // Power width, Q6.26 unsigned (>= 2*DATA_W)
  parameter HANG_W     = 9,    // Hangover counter width (holds up to 256)

  //--------------------------------------------------------------------------
  // Smoothing / timing
  //--------------------------------------------------------------------------
  parameter FAST_SHIFT = 6,    // fast EMA  alpha = 2^-6
  parameter SLOW_SHIFT = 8,    // slow EMA  alpha = 2^-8
  parameter WARMUP     = 256,  // speech_detected forced 0 while i <= WARMUP

  //--------------------------------------------------------------------------
  // Reset values / limits (spec sec. 14 D/E, 11.1)
  //--------------------------------------------------------------------------
  parameter [PWR_W-1:0] P_INIT          = 32'd16384, // 2^14
  parameter [PWR_W-1:0] P_E1_FLOOR_INIT = 32'd65536, // 2^16
  parameter [PWR_W-1:0] FLOOR_MIN_ABS   = 32'd1,     // cfg_floor_min is clamped up to this

  //--------------------------------------------------------------------------
  // Thresholds as NUM/DEN integer ratios (a > NUM/DEN * b), 1 .. 2^CONST_W-1
  //--------------------------------------------------------------------------
  parameter PX_NUM       = 2,    // P_x  > 2     * P_x_bg
  parameter PX_DEN       = 1,
  parameter E1_A_NUM     = 5,    // P_e1 > 2.5   * floor
  parameter E1_A_DEN     = 2,
  parameter RATIO_HI_NUM = 9,    // lhs  > 2.25  * rhs
  parameter RATIO_HI_DEN = 4,
  parameter RATIO_LO_NUM = 11,   // lhs  > 1.375 * rhs
  parameter RATIO_LO_DEN = 8,
  parameter E1_B_NUM     = 4,    // P_e1 > 4     * floor
  parameter E1_B_DEN     = 1,
  parameter CONST_W      = 8,    // bits reserved for every NUM / DEN constant

  //--------------------------------------------------------------------------
  // Multiplier architecture
  //--------------------------------------------------------------------------
  parameter MULT_MODE  = 1     // 0: bit-serial shift-add (no DSP)  1: one shared parallel mult
)(
  input  wire                      clk,
  input  wire                      rst_n,      // synchronous, active low
  input  wire                      soft_rst,   // synchronous flush (AXI CTRL_REG[1])

  input  wire                      en,         // start strobe: inputs valid this cycle

  input  wire signed [DATA_W-1:0]  d_q,        // primary mic          (Q3.13)
  input  wire signed [DATA_W-1:0]  x_q,        // reference mic        (Q3.13)
  input  wire signed [DATA_W-1:0]  e1_curr,    // FIR-1 pre-pass error (Q3.13)

  input  wire [HANG_W-1:0]         cfg_hang_reload, // (= vad_hangover_cfg + 1, >= 1)
  input  wire [PWR_W-1:0]          cfg_floor_min,   // FLOOR_MIN (clamped to >= FLOOR_MIN_ABS)
  input  wire                      force_vad_en,    // manual override of talking
  input  wire                      force_vad_val,

  output wire                      busy,            // sample in progress
  output reg                       done,            // 1-cycle pulse: results valid
  output wire                      speech_detected, // valid with/after done
  output wire                      talking,         // valid with/after done
  output wire                      talking_q,       // same value (talking_prev for next sample)

  output wire [PWR_W-1:0]          p_d,
  output wire [PWR_W-1:0]          p_x,
  output wire [PWR_W-1:0]          p_e1,
  output wire [PWR_W-1:0]          p_e1_floor
);

  localparam CNT_W = $clog2(WARMUP + 1);          // warm-up counter width (9 for 256)
  localparam CW_P  = PWR_W + CONST_W;            // compare width, PWR_W-bit operands
  localparam CW_C  = 2*PWR_W + CONST_W;          // compare width, cross products

  //============================================================================
  // Elaboration-time parameter checks (an unknown module = clear build error)
  //============================================================================
  generate
    if (PWR_W < 2*DATA_W) begin : g_chk_pwr_w
      ERROR_vad_PWR_W_must_be_at_least_2xDATA_W bad_param_instance();
    end
    if (HANG_W < 1) begin : g_chk_hang_w
      ERROR_vad_HANG_W_must_be_at_least_1 bad_param_instance();
    end
    if (MULT_MODE != 0 && MULT_MODE != 1) begin : g_chk_mult_mode
      ERROR_vad_MULT_MODE_must_be_0_or_1 bad_param_instance();
    end
    if (PX_NUM < 1 || PX_DEN < 1 || E1_A_NUM < 1 || E1_A_DEN < 1 ||
        RATIO_HI_NUM < 1 || RATIO_HI_DEN < 1 || RATIO_LO_NUM < 1 ||
        RATIO_LO_DEN < 1 || E1_B_NUM < 1 || E1_B_DEN < 1) begin : g_chk_const_pos
      ERROR_vad_threshold_NUM_and_DEN_must_be_at_least_1 bad_param_instance();
    end
    if (PX_NUM >= (1<<CONST_W) || PX_DEN >= (1<<CONST_W) ||
        E1_A_NUM >= (1<<CONST_W) || E1_A_DEN >= (1<<CONST_W) ||
        RATIO_HI_NUM >= (1<<CONST_W) || RATIO_HI_DEN >= (1<<CONST_W) ||
        RATIO_LO_NUM >= (1<<CONST_W) || RATIO_LO_DEN >= (1<<CONST_W) ||
        E1_B_NUM >= (1<<CONST_W) || E1_B_DEN >= (1<<CONST_W)) begin : g_chk_const_w
      ERROR_vad_threshold_constant_does_not_fit_CONST_W bad_param_instance();
    end
    if (FAST_SHIFT >= PWR_W || SLOW_SHIFT >= PWR_W) begin : g_chk_shift
      ERROR_vad_EMA_shift_must_be_smaller_than_PWR_W bad_param_instance();
    end
  endgenerate

  //============================================================================
  // Helper functions (same arithmetic as the validated combinational VAD)
  //============================================================================

  // Exponential moving average:  p + ((v - p) >>> sh)  (floor shift, no rounding)
  function [PWR_W-1:0] ema;
    input [PWR_W-1:0] p;
    input [PWR_W-1:0] v;
    input integer     sh;
    reg signed [PWR_W:0] diff;
    reg signed [PWR_W:0] step;
    begin
      diff = $signed({1'b0, v}) - $signed({1'b0, p});
      step = diff >>> sh;
      ema  = p + step[PWR_W-1:0];
    end
  endfunction

  // Constant multiply by shift-and-add (k is an elaboration-time constant, so
  // only the set bits of k generate adders; never infers a DSP block).
  function [CW_P-1:0] cmul_p;
    input [PWR_W-1:0] a;
    input integer     k;
    integer           i;
    reg   [CW_P-1:0]  aw;
    begin
      aw     = a;
      cmul_p = {CW_P{1'b0}};
      for (i = 0; i < CONST_W; i = i + 1)
        if (k[i]) cmul_p = cmul_p + (aw << i);
    end
  endfunction

  function [CW_C-1:0] cmul_c;
    input [2*PWR_W-1:0] a;
    input integer       k;
    integer             i;
    reg   [CW_C-1:0]    aw;
    begin
      aw     = a;
      cmul_c = {CW_C{1'b0}};
      for (i = 0; i < CONST_W; i = i + 1)
        if (k[i]) cmul_c = cmul_c + (aw << i);
    end
  endfunction

  // a > (num/den)*b  <=>  a*den > b*num   (integer-exact)
  function gt_p;
    input [PWR_W-1:0]   a;
    input [PWR_W-1:0]   b;
    input integer       num;
    input integer       den;
    begin
      gt_p = (cmul_p(a, den) > cmul_p(b, num));
    end
  endfunction

  function gt_c;
    input [2*PWR_W-1:0] a;
    input [2*PWR_W-1:0] b;
    input integer       num;
    input integer       den;
    begin
      gt_c = (cmul_c(a, den) > cmul_c(b, num));
    end
  endfunction

  //============================================================================
  // State registers (architectural state, identical to the original)
  //============================================================================
  reg [PWR_W-1:0]  p_d_q, p_x_q, p_e1_q;               // fast powers
  reg [PWR_W-1:0]  p_d_bg_q, p_x_bg_q, p_e1_floor_q;   // slow backgrounds
  reg [HANG_W-1:0] hang_q;                             // hangover counter
  reg [CNT_W-1:0]  cnt_q;                              // samples seen (sat. at WARMUP)
  reg              talking_q_r;                        // talking (= talking_prev when idle)
  reg              speech_q;                           // last speech_detected

  //============================================================================
  // Per-sample working registers (inputs latched at `en`)
  //============================================================================
  reg signed [DATA_W-1:0] d_r, x_r, e_r;
  reg [HANG_W-1:0]        hang_rl_r;
  reg [PWR_W-1:0]         fmin_r;
  reg                     force_en_r, force_val_r;

  reg [PWR_W-1:0]         v_d_r, v_x_r, v_e_r;                 // squares
  reg [PWR_W-1:0]         p_d_n_r, p_x_n_r, p_e1_n_r;          // fast powers, next
  reg [PWR_W-1:0]         bgd_n_r, bgx_n_r, fl_n_r;            // slow floors, next
  reg [2*PWR_W-1:0]       lhs_r, rhs_r;                        // cross products

  wire [PWR_W-1:0] floor_min_eff = (cfg_floor_min < FLOOR_MIN_ABS) ? FLOOR_MIN_ABS
                                                                    : cfg_floor_min;

  //============================================================================
  // Sequencer
  //============================================================================
  localparam [3:0] S_IDLE = 4'd0,
                   S_LD   = 4'd1,  S_WD  = 4'd2,     // d^2
                   S_LX   = 4'd3,  S_WX  = 4'd4,     // x^2
                   S_LE   = 4'd5,  S_WE  = 4'd6,     // e1^2
                   S_UPD  = 4'd7,                    // EMAs + floors (adders only)
                   S_LL   = 4'd8,  S_WL  = 4'd9,     // lhs = P_d * P_x_bg
                   S_LR   = 4'd10, S_WR  = 4'd11,    // rhs = P_x * P_d_bg
                   S_DEC  = 4'd12;                   // decision + commit
  reg [3:0] st;
  assign busy = (st != S_IDLE);

  // magnitudes for the squares (|-2^15| = 2^15 fits unsigned DATA_W bits)
  wire [DATA_W-1:0] abs_d = d_r[DATA_W-1] ? (~d_r + 1'b1) : d_r;
  wire [DATA_W-1:0] abs_x = x_r[DATA_W-1] ? (~x_r + 1'b1) : x_r;
  wire [DATA_W-1:0] abs_e = e_r[DATA_W-1] ? (~e_r + 1'b1) : e_r;

  // shared multiplier operands (smaller operand on mb for the serial mode)
  reg  [PWR_W-1:0] ma, mb;
  always @* begin
    ma = {PWR_W{1'b0}};
    mb = {PWR_W{1'b0}};
    case (st)
      S_LD: begin ma = {{(PWR_W-DATA_W){1'b0}}, abs_d}; mb = ma; end
      S_LX: begin ma = {{(PWR_W-DATA_W){1'b0}}, abs_x}; mb = ma; end
      S_LE: begin ma = {{(PWR_W-DATA_W){1'b0}}, abs_e}; mb = ma; end
      S_LL: begin ma = p_d_n_r; mb = bgx_n_r; end
      S_LR: begin ma = p_x_n_r; mb = bgd_n_r; end
      default: ;
    endcase
  end
  wire mstart = (st == S_LD) || (st == S_LX) || (st == S_LE) ||
                (st == S_LL) || (st == S_LR);
  wire [2*PWR_W-1:0] mp;
  wire               mdone;

  vad_mult #(.A_W(PWR_W), .B_W(PWR_W), .MODE(MULT_MODE)) u_mult (
    .clk(clk), .rst(!rst_n || soft_rst), .start(mstart),
    .a(ma), .b(mb), .p(mp), .done(mdone));

  //============================================================================
  // Stage 1/2 combinational: fast EMAs and slow floors (from the squares)
  //   - floors update ONLY if talking_prev = 0, clamped to FLOOR_MIN,
  //     and use the UPDATED fast power as input [A2]
  //============================================================================
  reg [PWR_W-1:0] p_d_c, p_x_c, p_e1_c, bgd_c, bgx_c, fl_c;
  always @* begin
    p_d_c  = ema(p_d_q,  v_d_r, FAST_SHIFT);
    p_x_c  = ema(p_x_q,  v_x_r, FAST_SHIFT);
    p_e1_c = ema(p_e1_q, v_e_r, FAST_SHIFT);

    bgd_c = p_d_bg_q;
    bgx_c = p_x_bg_q;
    fl_c  = p_e1_floor_q;
    if (!talking_q_r) begin
      bgd_c = ema(p_d_bg_q,     p_d_c,  SLOW_SHIFT);
      bgx_c = ema(p_x_bg_q,     p_x_c,  SLOW_SHIFT);
      fl_c  = ema(p_e1_floor_q, p_e1_c, SLOW_SHIFT);
      if (bgd_c < fmin_r) bgd_c = fmin_r;
      if (bgx_c < fmin_r) bgx_c = fmin_r;
      if (fl_c  < fmin_r) fl_c  = fmin_r;
    end
  end

  //============================================================================
  // Stage 3 combinational: decision + hangover [A1] (uses the *_n_r / lhs/rhs regs)
  //============================================================================
  reg              warm_done, cond_a, px_high, ratio_hi, ratio_lo, e1_hi, ratio_ok;
  reg              sd_c, talking_vad, talking_c;
  reg [HANG_W-1:0] hang_n;
  always @* begin
    warm_done = (cnt_q >= WARMUP);                       // i (1-based) > WARMUP

    cond_a   = gt_p(p_e1_n_r, fl_n_r, E1_A_NUM, E1_A_DEN);   // P_e1 > 2.5*floor
    px_high  = gt_p(p_x_n_r,  bgx_n_r, PX_NUM,  PX_DEN);     // P_x  > 2*P_x_bg
    ratio_hi = gt_c(lhs_r, rhs_r, RATIO_HI_NUM, RATIO_HI_DEN); // > 2.25
    ratio_lo = gt_c(lhs_r, rhs_r, RATIO_LO_NUM, RATIO_LO_DEN); // > 1.375
    e1_hi    = gt_p(p_e1_n_r, fl_n_r, E1_B_NUM, E1_B_DEN);     // > 4x
    ratio_ok = px_high ? ratio_hi : (ratio_lo | e1_hi);

    sd_c = warm_done & cond_a & ratio_ok;

    if (sd_c)                           hang_n = hang_rl_r;
    else if (hang_q != {HANG_W{1'b0}})  hang_n = hang_q - 1'b1;
    else                                hang_n = {HANG_W{1'b0}};

    talking_vad = (hang_n != {HANG_W{1'b0}});
    talking_c   = force_en_r ? force_val_r : talking_vad;  // override replaces talking only
  end

  //============================================================================
  // Sequential logic
  //============================================================================
  always @(posedge clk) begin
    done <= 1'b0;
    if (!rst_n || soft_rst) begin
      p_d_q        <= P_INIT;
      p_x_q        <= P_INIT;
      p_e1_q       <= P_INIT;
      p_d_bg_q     <= P_INIT;
      p_x_bg_q     <= P_INIT;
      p_e1_floor_q <= P_E1_FLOOR_INIT;
      hang_q       <= {HANG_W{1'b0}};
      cnt_q        <= {CNT_W{1'b0}};
      talking_q_r  <= 1'b0;
      speech_q     <= 1'b0;
      st           <= S_IDLE;
    end else begin
      case (st)
        S_IDLE: if (en) begin
          d_r <= d_q;  x_r <= x_q;  e_r <= e1_curr;
          hang_rl_r   <= cfg_hang_reload;
          fmin_r      <= floor_min_eff;
          force_en_r  <= force_vad_en;
          force_val_r <= force_vad_val;
          st          <= S_LD;
        end
        S_LD: st <= S_WD;
        S_WD: if (mdone) begin v_d_r <= mp[PWR_W-1:0]; st <= S_LX; end
        S_LX: st <= S_WX;
        S_WX: if (mdone) begin v_x_r <= mp[PWR_W-1:0]; st <= S_LE; end
        S_LE: st <= S_WE;
        S_WE: if (mdone) begin v_e_r <= mp[PWR_W-1:0]; st <= S_UPD; end
        S_UPD: begin
          p_d_n_r  <= p_d_c;   p_x_n_r <= p_x_c;   p_e1_n_r <= p_e1_c;
          bgd_n_r  <= bgd_c;   bgx_n_r <= bgx_c;   fl_n_r   <= fl_c;
          st <= S_LL;
        end
        S_LL: st <= S_WL;
        S_WL: if (mdone) begin lhs_r <= mp; st <= S_LR; end
        S_LR: st <= S_WR;
        S_WR: if (mdone) begin rhs_r <= mp; st <= S_DEC; end
        S_DEC: begin
          p_d_q        <= p_d_n_r;
          p_x_q        <= p_x_n_r;
          p_e1_q       <= p_e1_n_r;
          p_d_bg_q     <= bgd_n_r;
          p_x_bg_q     <= bgx_n_r;
          p_e1_floor_q <= fl_n_r;
          hang_q       <= hang_n;
          talking_q_r  <= talking_c;
          speech_q     <= sd_c;
          if (cnt_q < WARMUP) cnt_q <= cnt_q + 1'b1;     // saturating
          done <= 1'b1;
          st   <= S_IDLE;
        end
        default: st <= S_IDLE;
      endcase
    end
  end

  assign speech_detected = speech_q;
  assign talking         = talking_q_r;
  assign talking_q       = talking_q_r;
  assign p_d             = p_d_q;
  assign p_x             = p_x_q;
  assign p_e1            = p_e1_q;
  assign p_e1_floor      = p_e1_floor_q;

endmodule