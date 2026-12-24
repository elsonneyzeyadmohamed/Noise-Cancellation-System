// fir_mac_ram.v - Pipelined 1-MAC FIR using external M9K weight & delay-line RAMs
module fir_mac_ram #(
    parameter K_MAX  = 64,                    // power of 2
    parameter U_W    = 16,                    // Q3.13 sample width
    parameter WQ_W   = 24,                    // Q2.22 weight accumulator width
    parameter WT_W   = 18,                    // Q2.16 tap width
    parameter PROD_W = WT_W + U_W,            // 34 (Q5.29)
    parameter GUARD  = $clog2(K_MAX),         // 6 for K=64
    parameter ACC_W  = PROD_W + GUARD,        // 40 for K=64
    parameter KLEN_W = $clog2(K_MAX + 1),
    parameter ADDR_W = $clog2(K_MAX)
)(
    input  wire                        clk,
    input  wire                        rst_n,

    input  wire                        start,       // full pass: S = sum(k>=1), then tap 0
    input  wire                        tap0_only,   // re-use stored S, new u0 only
    input  wire [KLEN_W-1:0]           k_len,       // active taps (1..K_MAX)

    input  wire signed [U_W-1:0]       d_in,
    input  wire signed [U_W-1:0]       u0,

    // M9K RAM read interfaces (1-cycle synchronous read latency)
    output wire [ADDR_W-1:0]           w_addr,
    input  wire signed [WQ_W-1:0]      w_rdata,
    output wire [ADDR_W-1:0]           u_addr,
    input  wire signed [U_W-1:0]       u_rdata,

    output reg  signed [U_W-1:0]       y_out,
    output reg  signed [U_W-1:0]       e_out,
    output reg                         valid,
    output wire                        busy,
    output reg                         clip_y,
    output reg                         clip_e
);
    localparam [3:0] S_IDLE   = 4'd0,
                     S_ACC_RD = 4'd1,   // drive RAM addresses for k_cnt
                     S_ACC_1  = 4'd2,   // latch w_rdata->w_tap_r, u_rdata->u_sel_r
                     S_ACC_2  = 4'd3,   // multiply -> prod_r
                     S_ACC_3  = 4'd4,   // accumulate -> acc
                     S_TAP0_RD= 4'd5,   // drive RAM address 0
                     S_TAP0_1 = 4'd6,   // latch w_rdata->w_tap_r, u0_r->u_sel_r
                     S_TAP0_2 = 4'd7,   // multiply -> prod_r
                     S_TAP0_3 = 4'd8,   // sum_r <= acc + prod_r
                     S_TAP0_4 = 4'd9;   // round, saturate, subtract -> out

    reg [3:0]                   state;
    reg [KLEN_W-1:0]            k_eff;
    reg [KLEN_W-1:0]            k_cnt;
    reg signed [ACC_W-1:0]      acc;
    reg signed [U_W-1:0]        d_r, u0_r;

    reg signed [WT_W-1:0]       w_tap_r;
    reg signed [U_W-1:0]        u_sel_r;
    reg signed [PROD_W-1:0]     prod_r;
    reg signed [ACC_W-1:0]      sum_r;

    assign busy = (state != S_IDLE);

    wire [KLEN_W-1:0] k_clamped = (k_len == {KLEN_W{1'b0}}) ? {{(KLEN_W-1){1'b0}}, 1'b1} :
                                  (k_len >  K_MAX)          ? K_MAX[KLEN_W-1:0]           :
                                                              k_len;

    wire tap0_phase = (state == S_TAP0_RD) || (state == S_TAP0_1);
    assign w_addr = tap0_phase ? {ADDR_W{1'b0}} : k_cnt[ADDR_W-1:0];
    assign u_addr = k_cnt[ADDR_W-1:0];

    // w_rdata (Q2.22) -> w_tap (Q2.16): round half up, saturate
    localparam signed [WQ_W:0] WT_MAX =  (1 <<< (WT_W-1)) - 1;
    localparam signed [WQ_W:0] WT_MIN = -(1 <<< (WT_W-1));

    wire signed [WQ_W:0] wq_rnd   = {w_rdata[WQ_W-1], w_rdata} + 25'sd32;
    wire signed [WQ_W:0] wq_shift = wq_rnd >>> 6;
    wire signed [WT_W-1:0] w_tap  = (wq_shift > WT_MAX) ? WT_MAX[WT_W-1:0] :
                                    (wq_shift < WT_MIN) ? WT_MIN[WT_W-1:0] :
                                                          wq_shift[WT_W-1:0];

    wire signed [PROD_W-1:0] prod = w_tap_r * u_sel_r;
    wire signed [ACC_W-1:0]  sum  = acc + prod_r;

    localparam signed [ACC_W-1:0] Y_MAX =  (1 <<< (U_W-1)) - 1;
    localparam signed [ACC_W-1:0] Y_MIN = -(1 <<< (U_W-1));

    wire signed [ACC_W-1:0] sum_rnd = sum_r + (1 <<< 15);
    wire signed [ACC_W-1:0] y_full  = sum_rnd >>> 16;
    wire                    y_clip  = (y_full > Y_MAX) | (y_full < Y_MIN);
    wire signed [U_W-1:0]   y_sat   = (y_full > Y_MAX) ? Y_MAX[U_W-1:0] :
                                      (y_full < Y_MIN) ? Y_MIN[U_W-1:0] :
                                                         y_full[U_W-1:0];

    localparam signed [U_W:0] E_MAX =  (1 <<< (U_W-1)) - 1;
    localparam signed [U_W:0] E_MIN = -(1 <<< (U_W-1));

    wire signed [U_W:0]   diff   = {d_r[U_W-1], d_r} - {y_sat[U_W-1], y_sat};
    wire                  e_clip = (diff > E_MAX) | (diff < E_MIN);
    wire signed [U_W-1:0] e_sat  = (diff > E_MAX) ? E_MAX[U_W-1:0] :
                                   (diff < E_MIN) ? E_MIN[U_W-1:0] :
                                                    diff[U_W-1:0];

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
                        k_eff <= k_clamped;
                        d_r   <= d_in;
                        u0_r  <= u0;
                        acc   <= {ACC_W{1'b0}};
                        k_cnt <= {{(KLEN_W-1){1'b0}}, 1'b1};
                        state <= (k_clamped > 1) ? S_ACC_RD : S_TAP0_RD;
                    end else if (tap0_only) begin
                        d_r   <= d_in;
                        u0_r  <= u0;
                        state <= S_TAP0_RD;
                    end
                end

                S_ACC_RD: state <= S_ACC_1;

                S_ACC_1: begin
                    w_tap_r <= w_tap;
                    u_sel_r <= u_rdata;
                    state   <= S_ACC_2;
                end

                S_ACC_2: begin
                    prod_r <= prod;
                    state  <= S_ACC_3;
                end

                S_ACC_3: begin
                    acc <= sum;
                    if (k_cnt == k_eff - 1'b1)
                        state <= S_TAP0_RD;
                    else begin
                        k_cnt <= k_cnt + 1'b1;
                        state <= S_ACC_RD;
                    end
                end

                S_TAP0_RD: state <= S_TAP0_1;

                S_TAP0_1: begin
                    w_tap_r <= w_tap;
                    u_sel_r <= u0_r;
                    state   <= S_TAP0_2;
                end

                S_TAP0_2: begin
                    prod_r <= prod;
                    state  <= S_TAP0_3;
                end

                S_TAP0_3: begin
                    sum_r <= sum;
                    state <= S_TAP0_4;
                end

                S_TAP0_4: begin
                    y_out  <= y_sat;
                    e_out  <= e_sat;
                    clip_y <= y_clip;
                    clip_e <= e_clip;
                    valid  <= 1'b1;
                    state  <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
