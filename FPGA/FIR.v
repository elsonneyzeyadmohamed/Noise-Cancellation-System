module fir_mac #(
    parameter K_MAX  = 20,                    // physical taps (>= 2)
    parameter U_W    = 16,                    // Q3.13 sample width
    parameter WQ_W   = 24,                    // Q2.22 weight accumulator width
    parameter WT_W   = 18,                    // Q2.16 tap width
    parameter PROD_W = WT_W + U_W,            // 34  (Q5.29)
    parameter GUARD  = $clog2(K_MAX),         // 5 for K=20, 4 for K=10
    parameter ACC_W  = PROD_W + GUARD,        // 39 for K=20, 38 for K=10
    parameter KLEN_W = $clog2(K_MAX + 1)      // width of k_len
)(
    input  wire                        clk,
    input  wire                        rst_n,

    input  wire                        start,       // full pass: S = sum(k>=1), then tap 0
    input  wire                        tap0_only,   // re-use stored S, new u0 only
    input  wire [KLEN_W-1:0]           k_len,       // active taps (clamped to 1..K_MAX)

    input  wire signed [U_W-1:0]       d_in,        // signal the estimate is subtracted from
    input  wire signed [U_W-1:0]       u0,          // tap 0 regressor
    input  wire [(K_MAX-1)*U_W-1:0]    u_rest,      // taps 1..K_MAX-1, tap k at [(k-1)*U_W +: U_W]
    input  wire [K_MAX*WQ_W-1:0]       w_q,         // Q2.22 weights, tap k at [k*WQ_W +: WQ_W]

    output reg  signed [U_W-1:0]       y_out,       // FIR output (Q3.13)
    output reg  signed [U_W-1:0]       e_out,       // d_in - y (Q3.13)
    output reg                         valid,       // 1-clock pulse, y_out/e_out/clip_* are valid
    output wire                        busy,
    output reg                         clip_y,      // y saturated (pulse with valid)
    output reg                         clip_e       // e saturated (pulse with valid)
);

    // ------------------------------------------------------------------ FSM
    localparam [2:0] S_IDLE   = 3'd0,
                     S_ACC_1  = 3'd1,   // mux w_q, u_rest -> w_tap_r, u_sel_r
                     S_ACC_2  = 3'd2,   // multiply -> prod_r
                     S_ACC_3  = 3'd3,   // accumulate -> acc
                     S_TAP0_1 = 3'd4,   // mux tap 0 -> w_tap_r, u_sel_r
                     S_TAP0_2 = 3'd5,   // multiply -> prod_r
                     S_TAP0_3 = 3'd6,   // add acc + prod_r -> sum_r
                     S_TAP0_4 = 3'd7;   // round, saturate, subtract -> y_out, e_out

    reg [2:0]                   state;
    reg [KLEN_W-1:0]            k_eff;      // latched, clamped tap count
    reg [KLEN_W-1:0]            k_cnt;      // current tap index in S_ACC
    reg signed [ACC_W-1:0]      acc;        // shared partial sum S
    reg signed [U_W-1:0]        d_r;
    reg signed [U_W-1:0]        u0_r;

    // pipeline registers
    reg signed [WT_W-1:0]       w_tap_r;
    reg signed [U_W-1:0]        u_sel_r;
    reg signed [PROD_W-1:0]     prod_r;
    reg signed [ACC_W-1:0]      sum_r;

    assign busy = (state != S_IDLE);

    // clamp k_len to 1..K_MAX (spec: "AXI clamping rule")
    wire [KLEN_W-1:0] k_clamped = (k_len == {KLEN_W{1'b0}}) ? {{(KLEN_W-1){1'b0}}, 1'b1} :
                                  (k_len >  K_MAX)          ? K_MAX[KLEN_W-1:0]           :
                                                              k_len;

    // ------------------------------------------- operand selection (1 MAC)
    wire tap0_phase = (state == S_TAP0_1);

    wire signed [WQ_W-1:0] wq_sel = tap0_phase ? w_q[0 +: WQ_W]
                                               : w_q[k_cnt*WQ_W +: WQ_W];
    wire signed [U_W-1:0]  u_sel  = tap0_phase ? u0_r
                                               : u_rest[(k_cnt-1)*U_W +: U_W];

    // ------------- w_q (Q2.22) -> w_tap (Q2.16): round half up, saturate
    localparam signed [WQ_W:0] WT_MAX =  (1 <<< (WT_W-1)) - 1;     //  2^17 - 1
    localparam signed [WQ_W:0] WT_MIN = -(1 <<< (WT_W-1));         // -2^17

    wire signed [WQ_W:0] wq_rnd   = {wq_sel[WQ_W-1], wq_sel} + 25'sd32;  // + 2^5
    wire signed [WQ_W:0] wq_shift = wq_rnd >>> 6;                        // floor
    wire signed [WT_W-1:0] w_tap  = (wq_shift > WT_MAX) ? WT_MAX[WT_W-1:0] :
                                    (wq_shift < WT_MIN) ? WT_MIN[WT_W-1:0] :
                                                          wq_shift[WT_W-1:0];

    // ------------------------------------------- multiply (18b x 16b -> 34b)
    wire signed [PROD_W-1:0] prod = w_tap_r * u_sel_r;

    // ------------------------------------------- accumulate (exact, 39/38 b)
    wire signed [ACC_W-1:0] sum = acc + prod_r;

    // ------ final rounding: (sum_r + 2^15) >>> 16, then saturate to 16 b
    localparam signed [ACC_W-1:0] Y_MAX =  (1 <<< (U_W-1)) - 1;    //  32767
    localparam signed [ACC_W-1:0] Y_MIN = -(1 <<< (U_W-1));        // -32768

    wire signed [ACC_W-1:0] sum_rnd = sum_r + (1 <<< 15);
    wire signed [ACC_W-1:0] y_full  = sum_rnd >>> 16;               // Q10.13 (23 b) for K=20
    wire                    y_clip  = (y_full > Y_MAX) | (y_full < Y_MIN);
    wire signed [U_W-1:0]   y_sat   = (y_full > Y_MAX) ? Y_MAX[U_W-1:0] :
                                      (y_full < Y_MIN) ? Y_MIN[U_W-1:0] :
                                                         y_full[U_W-1:0];

    // ------ error: 17-bit difference, saturate back to 16 b
    localparam signed [U_W:0] E_MAX =  (1 <<< (U_W-1)) - 1;
    localparam signed [U_W:0] E_MIN = -(1 <<< (U_W-1));

    wire signed [U_W:0]   diff   = {d_r[U_W-1], d_r} - {y_sat[U_W-1], y_sat};
    wire                  e_clip = (diff > E_MAX) | (diff < E_MIN);
    wire signed [U_W-1:0] e_sat  = (diff > E_MAX) ? E_MAX[U_W-1:0] :
                                   (diff < E_MIN) ? E_MIN[U_W-1:0] :
                                                    diff[U_W-1:0];

    // ------------------------------------------------------------ control
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state   <= S_IDLE;
            k_eff   <= {{(KLEN_W-1){1'b0}}, 1'b1};
            k_cnt   <= {{(KLEN_W-1){1'b0}}, 1'b1};
            acc     <= {ACC_W{1'b0}};
            d_r     <= {U_W{1'b0}};
            u0_r    <= {U_W{1'b0}};
            w_tap_r <= {WT_W{1'b0}};
            u_sel_r <= {U_W{1'b0}};
            prod_r  <= {PROD_W{1'b0}};
            sum_r   <= {ACC_W{1'b0}};
            y_out   <= {U_W{1'b0}};
            e_out   <= {U_W{1'b0}};
            valid   <= 1'b0;
            clip_y  <= 1'b0;
            clip_e  <= 1'b0;
        end else begin
            valid  <= 1'b0;
            clip_y <= 1'b0;
            clip_e <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (start) begin
                        k_eff <= k_clamped;           // latched on the sample boundary
                        d_r   <= d_in;
                        u0_r  <= u0;
                        acc   <= {ACC_W{1'b0}};
                        k_cnt <= {{(KLEN_W-1){1'b0}}, 1'b1};
                        state <= (k_clamped > 1) ? S_ACC_1 : S_TAP0_1;
                    end else if (tap0_only) begin
                        d_r   <= d_in;
                        u0_r  <= u0;                  // acc (= S) and k_eff are kept
                        state <= S_TAP0_1;
                    end
                end

                S_ACC_1: begin
                    w_tap_r <= w_tap;
                    u_sel_r <= u_sel;
                    state   <= S_ACC_2;
                end

                S_ACC_2: begin
                    prod_r <= prod;
                    state  <= S_ACC_3;
                end

                S_ACC_3: begin
                    acc <= sum;                       // acc += w_tap[k]*u[k]
                    if (k_cnt == k_eff - 1'b1)
                        state <= S_TAP0_1;
                    else begin
                        k_cnt <= k_cnt + 1'b1;
                        state <= S_ACC_1;
                    end
                end

                S_TAP0_1: begin
                    w_tap_r <= w_tap;
                    u_sel_r <= u_sel;
                    state   <= S_TAP0_2;
                end

                S_TAP0_2: begin
                    prod_r <= prod;
                    state  <= S_TAP0_3;
                end

                S_TAP0_3: begin
                    sum_r <= sum;                     // S + w_tap[0]*u0
                    state <= S_TAP0_4;
                end

                S_TAP0_4: begin
                    y_out  <= y_sat;
                    e_out  <= e_sat;
                    clip_y <= y_clip;
                    clip_e <= e_clip;
                    valid  <= 1'b1;
                    state  <= S_IDLE;                 // acc untouched -> S is reusable
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule