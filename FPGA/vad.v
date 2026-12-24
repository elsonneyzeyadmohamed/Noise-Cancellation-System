//==============================================================================
// Module  : vad          (plain Verilog-2001)  -- MULTICYCLE / LOW-DSP VERSION
// Project : Adaptive Noise & Crosstalk Canceller (IEEE CASS - FPGA)
// Spec    : "ANC Crosstalk Canceller System Description v2", sections 8, 9, 14
//
// Arithmetic is IDENTICAL to the validated single-cycle VAD (same EMA, same
// floors, same integer-exact thresholds, same hangover / warm-up). Only the
// schedule changed. Area-optimised version of the multicycle VAD:
//
//   * ONE shared multiplier (vad_mult), used 5 times in sequence
//     (d^2, x^2, e1^2, then P_d*P_x_bg and P_x*P_d_bg).
//   * ONE shared EMA unit (was 6 parallel): 3 fast steps fed straight from the
//     multiplier output (no v_d/v_x/v_e registers), then 3 slow floor steps.
//   * ONE shared compare engine (was 3 gt_p + 2 gt_c in parallel): each threshold
//     compare is evaluated bit-serially as the sign of  b*num - a*den  with a
//     single adder (Horner shift-add over the constant bits). No multiplier.
//
// Timing contract (CHANGED vs the combinational version)
//   * pulse `en` for ONE cycle with d_q / x_q / e1_curr valid (they are latched
//     internally, as are cfg_* and force_* ports) ; `en` while busy is ignored.
//   * wait for `done` (1-cycle pulse). In that cycle `speech_detected`,
//     `talking`, `talking_q` and all p_* telemetry hold the result of THIS sample
//     and stay stable until the next `done`.
//   * latency (measured, full-scale worst case): MULT_MODE=0 -> 201 cycles
//     (data dependent), MULT_MODE=1 -> 100 cycles.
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
  input  wire                      rst_n,      // ASYNCHRONOUS, active low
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
  localparam CW_C  = 2*PWR_W + CONST_W;          // widest scaled product (cross product x const)
  localparam CI_W  = (CONST_W > 1) ? $clog2(CONST_W) : 1;   // constant-bit index width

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

  reg [PWR_W-1:0]         p_d_n_r, p_x_n_r, p_e1_n_r;          // fast powers, next
  reg [PWR_W-1:0]         bgd_n_r, bgx_n_r, fl_n_r;            // slow floors, next
  reg [2*PWR_W-1:0]       lhs_r, rhs_r;                        // cross products

  // results of the 5 threshold compares (filled by the shared compare engine)
  reg                     c_a_r, c_px_r, c_e1_r, c_hi_r, c_lo_r;

  wire [PWR_W-1:0] floor_min_eff = (cfg_floor_min < FLOOR_MIN_ABS) ? FLOOR_MIN_ABS
                                                                    : cfg_floor_min;

  //============================================================================
  // Sequencer
  //============================================================================
  localparam [3:0] S_IDLE = 4'd0,
                   S_LD   = 4'd1,  S_WD  = 4'd2,     // d^2   -> fast EMA d
                   S_LX   = 4'd3,  S_WX  = 4'd4,     // x^2   -> fast EMA x
                   S_LE   = 4'd5,  S_WE  = 4'd6,     // e1^2  -> fast EMA e1
                   S_BD   = 4'd7,                    // slow EMA d  (floor/clamp)
                   S_BX   = 4'd8,                    // slow EMA x
                   S_BE   = 4'd9,                    // slow EMA e1
                   S_LL   = 4'd10, S_WL  = 4'd11,    // lhs = P_d * P_x_bg
                   S_LR   = 4'd12, S_WR  = 4'd13,    // rhs = P_x * P_d_bg
                   S_CMP  = 4'd14,                   // 5 threshold compares, shift-add
                   S_DEC  = 4'd15;                   // decision + commit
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
    .clk(clk), .rst_n(rst_n), .soft_rst(soft_rst), .start(mstart),
    .a(ma), .b(mb), .p(mp), .done(mdone));

  //============================================================================
  // ONE shared EMA unit (replaces the 6 parallel ones)
  //   p + ((v - p) >>> sh)   (floor shift, no rounding)  -- same arithmetic
  //   fast steps (S_WD/WX/WE): v = squared sample straight from the multiplier
  //   slow steps (S_BD/BX/BE): v = updated fast power [A2]; floors update ONLY
  //   if talking_prev = 0 and are clamped to FLOOR_MIN, else hold.
  //============================================================================
  reg [PWR_W-1:0] e_p, e_v;
  reg             e_slow;
  always @* begin
    e_p    = p_d_q;
    e_v    = mp[PWR_W-1:0];
    e_slow = 1'b0;
    case (st)
      S_WD: e_p = p_d_q;
      S_WX: e_p = p_x_q;
      S_WE: e_p = p_e1_q;
      S_BD: begin e_p = p_d_bg_q;     e_v = p_d_n_r;  e_slow = 1'b1; end
      S_BX: begin e_p = p_x_bg_q;     e_v = p_x_n_r;  e_slow = 1'b1; end
      S_BE: begin e_p = p_e1_floor_q; e_v = p_e1_n_r; e_slow = 1'b1; end
      default: ;
    endcase
  end

  wire signed [PWR_W:0] e_diff = $signed({1'b0, e_v}) - $signed({1'b0, e_p});
  wire signed [PWR_W:0] e_step = e_slow ? (e_diff >>> SLOW_SHIFT) : (e_diff >>> FAST_SHIFT);
  wire [PWR_W-1:0]      e_o    = e_p + e_step[PWR_W-1:0];
  wire [PWR_W-1:0]      e_res  = !e_slow     ? e_o :
                                 talking_q_r ? e_p :                       // hold
                                 (e_o < fmin_r) ? fmin_r : e_o;            // clamp

  //============================================================================
  // ONE shared threshold-compare engine (replaces 3 gt_p + 2 gt_c, all parallel)
  //   a > (num/den)*b  <=>  b*num - a*den < 0   (integer-exact)
  //   Horner shift-add over the CONST_W constant bits, MSB first, ONE adder:
  //     phase 0: acc = 2*acc + (num[i] ? b : 0)
  //     phase 1: acc = acc   - (den[i] ? a : 0)
  //   after bit 0 the sign of acc is the answer.
  //   k: 0 cond_a (P_e1,floor x E1_A)  1 px_high (P_x,P_x_bg x PX)
  //      2 e1_hi (P_e1,floor x E1_B)   3 ratio_hi (lhs,rhs)   4 ratio_lo (lhs,rhs)
  //============================================================================
  reg [2:0]        cmp_k;
  reg [CI_W-1:0]   cmp_i;
  reg              cmp_ph;
  reg signed [CW_C:0] acc;

  reg [2*PWR_W-1:0] cA, cB;
  reg [CONST_W-1:0] cNUM, cDEN;
  always @* begin
    case (cmp_k)
      3'd0:    begin cA = {{PWR_W{1'b0}}, p_e1_n_r}; cB = {{PWR_W{1'b0}}, fl_n_r};
                     cNUM = E1_A_NUM;     cDEN = E1_A_DEN;     end
      3'd1:    begin cA = {{PWR_W{1'b0}}, p_x_n_r};  cB = {{PWR_W{1'b0}}, bgx_n_r};
                     cNUM = PX_NUM;       cDEN = PX_DEN;       end
      3'd2:    begin cA = {{PWR_W{1'b0}}, p_e1_n_r}; cB = {{PWR_W{1'b0}}, fl_n_r};
                     cNUM = E1_B_NUM;     cDEN = E1_B_DEN;     end
      3'd3:    begin cA = lhs_r; cB = rhs_r;
                     cNUM = RATIO_HI_NUM; cDEN = RATIO_HI_DEN; end
      default: begin cA = lhs_r; cB = rhs_r;
                     cNUM = RATIO_LO_NUM; cDEN = RATIO_LO_DEN; end
    endcase
  end

  wire signed [CW_C:0] c_a_ext = $signed({{(CW_C+1-2*PWR_W){1'b0}}, cA});
  wire signed [CW_C:0] c_b_ext = $signed({{(CW_C+1-2*PWR_W){1'b0}}, cB});
  wire signed [CW_C:0] c_term  = cmp_ph ? (cDEN[cmp_i] ? c_a_ext : {(CW_C+1){1'b0}})
                                        : (cNUM[cmp_i] ? c_b_ext : {(CW_C+1){1'b0}});
  wire signed [CW_C:0] c_next  = cmp_ph ? (acc - c_term)
                                        : ((acc <<< 1) + c_term);
  wire                 c_gt    = c_next[CW_C];          // sign set  <=>  a*den > b*num

  //============================================================================
  // Decision + hangover [A1] (uses the stored compare results)
  //============================================================================
  reg              warm_done, ratio_ok;
  reg              sd_c, talking_vad, talking_c;
  reg [HANG_W-1:0] hang_n;
  always @* begin
    warm_done = (cnt_q >= WARMUP);                       // i (1-based) > WARMUP
    ratio_ok  = c_px_r ? c_hi_r : (c_lo_r | c_e1_r);
    sd_c      = warm_done & c_a_r & ratio_ok;

    if (sd_c)                           hang_n = hang_rl_r;
    else if (hang_q != {HANG_W{1'b0}})  hang_n = hang_q - 1'b1;
    else                                hang_n = {HANG_W{1'b0}};

    talking_vad = (hang_n != {HANG_W{1'b0}});
    talking_c   = force_en_r ? force_val_r : talking_vad;  // override replaces talking only
  end

  //============================================================================
  // Sequential logic
  //============================================================================
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin                                  // asynchronous reset
      done         <= 1'b0;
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
      done <= 1'b0;
      if (soft_rst) begin                              // synchronous flush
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
          S_WD: if (mdone) begin p_d_n_r  <= e_res; st <= S_LX; end
          S_LX: st <= S_WX;
          S_WX: if (mdone) begin p_x_n_r  <= e_res; st <= S_LE; end
          S_LE: st <= S_WE;
          S_WE: if (mdone) begin p_e1_n_r <= e_res; st <= S_BD; end
          S_BD: begin bgd_n_r <= e_res; st <= S_BX; end
          S_BX: begin bgx_n_r <= e_res; st <= S_BE; end
          S_BE: begin fl_n_r  <= e_res; st <= S_LL; end
          S_LL: st <= S_WL;
          S_WL: if (mdone) begin lhs_r <= mp; st <= S_LR; end
          S_LR: st <= S_WR;
          S_WR: if (mdone) begin
            rhs_r  <= mp;
            cmp_k  <= 3'd0;  cmp_i <= CONST_W-1;  cmp_ph <= 1'b0;
            acc    <= {(CW_C+1){1'b0}};
            st     <= S_CMP;
          end
          S_CMP: begin
            acc    <= c_next;
            cmp_ph <= ~cmp_ph;
            if (cmp_ph) begin
              if (cmp_i == 0) begin                    // this compare is finished
                case (cmp_k)
                  3'd0: c_a_r  <= c_gt;
                  3'd1: c_px_r <= c_gt;
                  3'd2: c_e1_r <= c_gt;
                  3'd3: c_hi_r <= c_gt;
                  default: c_lo_r <= c_gt;
                endcase
                acc   <= {(CW_C+1){1'b0}};
                cmp_i <= CONST_W-1;
                if (cmp_k == 3'd4) st <= S_DEC;
                else               cmp_k <= cmp_k + 1'b1;
              end else
                cmp_i <= cmp_i - 1'b1;
            end
          end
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
  end

  assign speech_detected = speech_q;
  assign talking         = talking_q_r;
  assign talking_q       = talking_q_r;
  assign p_d             = p_d_q;
  assign p_x             = p_x_q;
  assign p_e1            = p_e1_q;
  assign p_e1_floor      = p_e1_floor_q;

endmodule

