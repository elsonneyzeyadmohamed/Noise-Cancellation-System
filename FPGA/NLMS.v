module nlms_upd #(
    parameter K_MAX    = 20,
    parameter U_W      = 16,                    // Q3.13 samples
    parameter WQ_W     = 24,                    // Q2.22 weights
    parameter FS       = 13,                    // sample fractional bits
    parameter FW       = 22,                    // weight fractional bits
    parameter EPS_INT  = 32'd4194304,           // 2^22 (FIR-1); use 2^24 for FIR-2
    // widest norm value: K_MAX*2^30 + EPS  (spec: 35 b for K=20, 34 b for K=10)
    parameter NORM_W   = 30 + $clog2(K_MAX) + (((K_MAX & (K_MAX - 1)) == 0) ? 1 : 0),
    parameter KLEN_W   = $clog2(K_MAX + 1),
    parameter CW_IDX_W = 6
)(
    input  wire                        clk,
    input  wire                        rst_n,
    input  wire                        clear,        // synchronous soft_rst: w = 0

    // ------------------------------------------------ update command
    input  wire                        start,
    input  wire                        freeze,       // 1: skip the update, still pulses done
    input  wire                        leak_en,      // 1: w -= (w >>> 10)  (W2 only, off for 0-LSB match)
    input  wire [KLEN_W-1:0]           k_len,        // same signal as fir_mac
    input  wire [3:0]                  mu_shift,     // mu = 2^-mu_shift
    input  wire signed [U_W-1:0]       e_in,         // e1 (NLMS-1) or e2 (NLMS-2)
    input  wire signed [U_W-1:0]       u0,           // regressor tap 0
    input  wire [(K_MAX-1)*U_W-1:0]    u_rest,       // regressor taps 1..K_MAX-1

    input  wire                        zero_req,     // pulse at S_IDLE after k_len changes
    // ------------------------------------------------ weights -> fir_mac
    output wire [K_MAX*WQ_W-1:0]       w_q,

    output wire                        busy,
    output reg                         done,         // 1-clock pulse
    output reg                         w_sat,        // pulses with done if any tap clamped

    // ------------------------------------------------ host coefficient window
    input  wire                        cw_we,
    input  wire [CW_IDX_W-1:0]         cw_idx,
    input  wire [WQ_W-1:0]             cw_wdata,
    output wire [WQ_W-1:0]             cw_rdata
);

    // ---------------------------------------------------------- constants
    localparam PF   = 2 * FS;            // 26 : fractional bits of e*u and u*u
    localparam BASE = 2 * FS - FW;       // 4  : (2*13 - 22)

    localparam signed [33:0] W_MAX =  (1 <<< (WQ_W - 1)) - 1;   //  2^23 - 1
    localparam signed [33:0] W_MIN = -(1 <<< (WQ_W - 1));       // -2^23

    localparam [3:0] S_IDLE   = 4'd0,
                     S_NORM_1 = 4'd1,   // mux u_sel -> u_sel_r
                     S_NORM_2 = 4'd2,   // u_sel_r * u_sel_r -> prod_r
                     S_NORM_3 = 4'd3,   // norm_acc += prod_r
                     S_CALC_1 = 4'd4,   // norm_acc - 1 -> n_m1_r
                     S_CALC_2 = 4'd5,   // bit_length(n_m1_r) -> bl_r
                     S_CALC_3 = 4'd6,   // tot_c -> tot_sh_r
                     S_UPD_1  = 4'd7,   // mux u_sel, w_arr[idx] -> u_sel_r, w_cur_r
                     S_UPD_2  = 4'd8,   // u_sel_r * e_r -> prod_r, leak_val_r
                     S_UPD_3  = 4'd9,   // (prod_r + rc) >>> tot_sh_r -> dw_r
                     S_UPD_4  = 4'd10;  // w_cur_r + dw_r - leak_val_r -> w_arr[idx]

    // ---------------------------------------------------------- state
    reg  signed [WQ_W-1:0]   w_arr [0:K_MAX-1];
    reg  [3:0]               state;
    reg  [KLEN_W-1:0]        k_eff;
    reg  [KLEN_W-1:0]        idx;
    reg  signed [U_W-1:0]    e_r, u0_r;
    reg  [3:0]               mu_r;
    reg                      leak_r;
    reg  [NORM_W-1:0]        norm_acc;
    reg  [4:0]               tot_sh_r;
    reg                      sat_acc;

    // pipeline registers
    reg  signed [U_W-1:0]    u_sel_r;
    reg  signed [2*U_W-1:0]  prod_r;
    reg  [NORM_W-1:0]        n_m1_r;
    reg  [6:0]               bl_r;
    reg  signed [WQ_W-1:0]   w_cur_r;
    reg  signed [WQ_W-1:0]   leak_val_r;
    reg  signed [32:0]       dw_r;

    assign busy = (state != S_IDLE);

    // flatten the weight array for fir_mac
    genvar g;
    generate
        for (g = 0; g < K_MAX; g = g + 1) begin : g_wbus
            assign w_q[g*WQ_W +: WQ_W] = w_arr[g];
        end
    endgenerate

    // host read window: out-of-range index reads 0 (spec 11.1)
    assign cw_rdata = (cw_idx < K_MAX) ? w_arr[cw_idx] : {WQ_W{1'b0}};

    // clamp k_len to 1..K_MAX (identical rule to fir_mac)
    wire [KLEN_W-1:0] k_clamped = (k_len == {KLEN_W{1'b0}}) ? {{(KLEN_W-1){1'b0}}, 1'b1} :
                                  (k_len >  K_MAX)          ? K_MAX[KLEN_W-1:0]           :
                                                              k_len;

    // ---------------------------------------------------------- shared multiplier
    wire norm_phase = (state == S_NORM_2);

    wire signed [U_W-1:0]     u_sel = (idx == {KLEN_W{1'b0}}) ? u0_r
                                                              : u_rest[(idx - 1'b1)*U_W +: U_W];
    wire signed [U_W-1:0]     b_sel = norm_phase ? u_sel_r : e_r;
    wire signed [2*U_W-1:0]   prod  = u_sel_r * b_sel;     // Q6.26 : u*u (>=0) or e*u

    // ---------------------------------------------------------- normaliser
    // ceil(log2(n)) == bit_length(n-1) for n >= 2
    function [6:0] bit_length;
        input [NORM_W-1:0] v;
        integer i;
        begin
            bit_length = 7'd0;
            for (i = 0; i < NORM_W; i = i + 1)
                if (v[i]) bit_length = i + 1;
        end
    endfunction

    // tot_sh = BASE + mu + (bl - PF)   (signed, then clamped to 0..31)
    wire signed [8:0] tot_s = BASE + $signed({5'b0, mu_r}) + $signed({2'b0, bl_r}) - PF;
    wire [4:0]        tot_c = (tot_s < 0)  ? 5'd0  :
                              (tot_s > 31) ? 5'd31 : tot_s[4:0];

    // ---------------------------------------------------------- weight update
    wire signed [32:0] p_ext = {{(33-2*U_W){prod_r[2*U_W-1]}}, prod_r};
    wire signed [32:0] rc    = (tot_sh_r == 5'd0) ? 33'sd0
                                                  : (33'sd1 <<< (tot_sh_r - 5'd1));
    wire signed [32:0] pr    = p_ext + rc;
    wire signed [32:0] dw    = pr >>> tot_sh_r;            // round half up

    wire signed [WQ_W-1:0] leak_raw = w_cur_r >>> 10;
    wire signed [WQ_W-1:0] leak     = leak_r ? leak_raw : $signed({WQ_W{1'b0}});

    wire signed [33:0] w_ext  = {{(34-WQ_W){w_cur_r[WQ_W-1]}}, w_cur_r};
    wire signed [33:0] dw_ext = {dw_r[32], dw_r};
    wire signed [33:0] lk_ext = {{(34-WQ_W){leak_val_r[WQ_W-1]}}, leak_val_r};
    wire signed [33:0] w_sum  = w_ext + dw_ext - lk_ext;

    wire w_clip = (w_sum > W_MAX) | (w_sum < W_MIN);
    wire signed [WQ_W-1:0] w_new = (w_sum > W_MAX) ? W_MAX[WQ_W-1:0] :
                                   (w_sum < W_MIN) ? W_MIN[WQ_W-1:0] :
                                                     w_sum[WQ_W-1:0];

    // ---------------------------------------------------------- control
    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            k_eff      <= {{(KLEN_W-1){1'b0}}, 1'b1};
            idx        <= {KLEN_W{1'b0}};
            e_r        <= {U_W{1'b0}};
            u0_r       <= {U_W{1'b0}};
            mu_r       <= 4'd0;
            leak_r     <= 1'b0;
            norm_acc   <= {NORM_W{1'b0}};
            tot_sh_r   <= 5'd0;
            sat_acc    <= 1'b0;
            u_sel_r    <= {U_W{1'b0}};
            prod_r     <= {(2*U_W){1'b0}};
            n_m1_r     <= {NORM_W{1'b0}};
            bl_r       <= 7'd0;
            w_cur_r    <= {WQ_W{1'b0}};
            leak_val_r <= {WQ_W{1'b0}};
            dw_r       <= 33'sd0;
            done       <= 1'b0;
            w_sat      <= 1'b0;
            for (i = 0; i < K_MAX; i = i + 1) w_arr[i] <= {WQ_W{1'b0}};
        end else begin
            done  <= 1'b0;
            w_sat <= 1'b0;

            if (clear) begin
                state <= S_IDLE;
                for (i = 0; i < K_MAX; i = i + 1) w_arr[i] <= {WQ_W{1'b0}};
            end else begin
                case (state)
                    S_IDLE: begin
                        if (start) begin
                            if (freeze) begin
                                done <= 1'b1;                 // weights untouched
                            end else begin
                                k_eff    <= k_clamped;
                                idx      <= {KLEN_W{1'b0}};
                                e_r      <= e_in;
                                u0_r     <= u0;
                                mu_r     <= mu_shift;
                                leak_r   <= leak_en;
                                norm_acc <= EPS_INT;          // eps first, squares added next
                                sat_acc  <= 1'b0;
                                state    <= S_NORM_1;
                            end
                        end else if (zero_req) begin
                            for (i = 0; i < K_MAX; i = i + 1)
                                if (i >= k_clamped) w_arr[i] <= {WQ_W{1'b0}};
                        end else if (cw_we && (cw_idx < K_MAX)) begin
                            w_arr[cw_idx] <= cw_wdata;
                        end
                    end

                    S_NORM_1: begin
                        u_sel_r <= u_sel;
                        state   <= S_NORM_2;
                    end

                    S_NORM_2: begin
                        prod_r <= prod;
                        state  <= S_NORM_3;
                    end

                    S_NORM_3: begin
                        norm_acc <= norm_acc + {{(NORM_W-2*U_W){1'b0}}, prod_r};
                        if (idx == k_eff - 1'b1) state <= S_CALC_1;
                        else begin
                            idx   <= idx + 1'b1;
                            state <= S_NORM_1;
                        end
                    end

                    S_CALC_1: begin
                        n_m1_r <= norm_acc - 1'b1;
                        state  <= S_CALC_2;
                    end

                    S_CALC_2: begin
                        bl_r  <= bit_length(n_m1_r);
                        state <= S_CALC_3;
                    end

                    S_CALC_3: begin
                        tot_sh_r <= tot_c;
                        idx      <= {KLEN_W{1'b0}};
                        state    <= S_UPD_1;
                    end

                    S_UPD_1: begin
                        u_sel_r <= u_sel;
                        w_cur_r <= w_arr[idx];
                        state   <= S_UPD_2;
                    end

                    S_UPD_2: begin
                        prod_r     <= prod;
                        leak_val_r <= leak;
                        state      <= S_UPD_3;
                    end

                    S_UPD_3: begin
                        dw_r  <= dw;
                        state <= S_UPD_4;
                    end

                    S_UPD_4: begin
                        w_arr[idx] <= w_new;
                        sat_acc    <= sat_acc | w_clip;
                        if (idx == k_eff - 1'b1) begin
                            done   <= 1'b1;
                            w_sat  <= sat_acc | w_clip;
                            state  <= S_IDLE;
                        end else begin
                            idx   <= idx + 1'b1;
                            state <= S_UPD_1;
                        end
                    end

                    default: state <= S_IDLE;
                endcase
            end
        end
    end

endmodule