// nlms_upd_ram.v - Pipelined NLMS updater with M9K weight RAM shared with fir_mac_ram
module nlms_upd_ram #(
    parameter K_MAX    = 64,                    // power of 2
    parameter U_W      = 16,                    // Q3.13 samples
    parameter WQ_W     = 24,                    // Q2.22 weights
    parameter FS       = 13,
    parameter FW       = 22,
    parameter EPS_INT  = 32'd4194304,
    parameter NORM_W   = 30 + $clog2(K_MAX) + (((K_MAX & (K_MAX - 1)) == 0) ? 1 : 0),
    parameter KLEN_W   = $clog2(K_MAX + 1),
    parameter ADDR_W   = $clog2(K_MAX)
)(
    input  wire                        clk,
    input  wire                        rst_n,

    input  wire                        start,
    input  wire                        freeze,
    input  wire                        leak_en,
    input  wire [KLEN_W-1:0]           k_len,
    input  wire [3:0]                  mu_shift,
    input  wire signed [U_W-1:0]       e_in,
    input  wire signed [U_W-1:0]       u0,

    // Shared delay-line RAM read port (used when NLMS is active)
    output wire [ADDR_W-1:0]           u_addr,
    input  wire signed [U_W-1:0]       u_rdata,

    // Shared weight RAM read port for fir_mac_ram (active when NLMS is S_IDLE)
    input  wire [ADDR_W-1:0]           fir_w_addr,
    output wire signed [WQ_W-1:0]      fir_w_rdata,

    output wire                        busy,
    output reg                         done,
    output reg                         w_sat
);
    localparam PF   = 2 * FS;
    localparam BASE = 2 * FS - FW;

    localparam signed [33:0] W_MAX =  (1 <<< (WQ_W - 1)) - 1;
    localparam signed [33:0] W_MIN = -(1 <<< (WQ_W - 1));

    localparam [3:0] S_IDLE   = 4'd0,
                     S_NORM_RD= 4'd1,
                     S_NORM_1 = 4'd2,
                     S_NORM_2 = 4'd3,
                     S_NORM_3 = 4'd4,
                     S_CALC_1 = 4'd5,
                     S_CALC_2 = 4'd6,
                     S_CALC_3 = 4'd7,
                     S_UPD_RD = 4'd8,
                     S_UPD_1  = 4'd9,
                     S_UPD_2  = 4'd10,
                     S_UPD_3  = 4'd11,
                     S_UPD_4  = 4'd12;

    (* ramstyle = "M9K" *) reg signed [WQ_W-1:0] w_mem [0:K_MAX-1];
    integer i;
    initial begin
        for (i = 0; i < K_MAX; i = i + 1) w_mem[i] = {WQ_W{1'b0}};
    end

    reg  [3:0]               state;
    reg  [KLEN_W-1:0]        k_eff;
    reg  [KLEN_W-1:0]        idx;
    reg  signed [U_W-1:0]    e_r, u0_r;
    reg  [3:0]               mu_r;
    reg                      leak_r;
    reg  [NORM_W-1:0]        norm_acc;
    reg  [4:0]               tot_sh_r;
    reg                      sat_acc;

    reg  signed [U_W-1:0]    u_sel_r;
    reg  signed [2*U_W-1:0]  prod_r;
    reg  [NORM_W-1:0]        n_m1_r;
    reg  [6:0]               bl_r;
    reg  signed [WQ_W-1:0]   w_cur_r;
    reg  signed [WQ_W-1:0]   leak_val_r;
    reg  signed [32:0]       dw_r;
    reg  signed [WQ_W-1:0]   ram_q;

    assign busy = (state != S_IDLE);
    assign u_addr = idx[ADDR_W-1:0];

    wire [KLEN_W-1:0] k_clamped = (k_len == {KLEN_W{1'b0}}) ? {{(KLEN_W-1){1'b0}}, 1'b1} :
                                  (k_len >  K_MAX)          ? K_MAX[KLEN_W-1:0]           :
                                                              k_len;

    wire norm_phase = (state == S_NORM_2);
    wire signed [U_W-1:0]   b_sel = norm_phase ? u_sel_r : e_r;
    wire signed [2*U_W-1:0] prod  = u_sel_r * b_sel;

    function [6:0] bit_length;
        input [NORM_W-1:0] v;
        integer k;
        begin
            bit_length = 7'd0;
            for (k = 0; k < NORM_W; k = k + 1)
                if (v[k]) bit_length = k + 1;
        end
    endfunction

    wire signed [8:0] tot_s = BASE + $signed({5'b0, mu_r}) + $signed({2'b0, bl_r}) - PF;
    wire [4:0]        tot_c = (tot_s < 0)  ? 5'd0  :
                              (tot_s > 31) ? 5'd31 : tot_s[4:0];

    wire signed [32:0] p_ext = {{(33-2*U_W){prod_r[2*U_W-1]}}, prod_r};
    wire signed [32:0] rc    = (tot_sh_r == 5'd0) ? 33'sd0
                                                  : (33'sd1 <<< (tot_sh_r - 5'd1));
    wire signed [32:0] pr    = p_ext + rc;
    wire signed [32:0] dw    = pr >>> tot_sh_r;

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

    // Single-port M9K weight RAM shared with FIR when IDLE
    wire [ADDR_W-1:0] w_ram_addr = (state == S_IDLE) ? fir_w_addr : idx[ADDR_W-1:0];
    wire              w_ram_we   = (state == S_UPD_4);

    always @(posedge clk) begin
        if (w_ram_we) w_mem[w_ram_addr] <= w_new;
        ram_q <= w_mem[w_ram_addr];
    end
    assign fir_w_rdata = ram_q;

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
        end else begin
            done  <= 1'b0;
            w_sat <= 1'b0;

            case (state)
                S_IDLE: if (start) begin
                    if (freeze) begin
                        done <= 1'b1;
                    end else begin
                        k_eff    <= k_clamped;
                        idx      <= {KLEN_W{1'b0}};
                        e_r      <= e_in;
                        u0_r     <= u0;
                        mu_r     <= mu_shift;
                        leak_r   <= leak_en;
                        norm_acc <= EPS_INT;
                        sat_acc  <= 1'b0;
                        state    <= S_NORM_RD;
                    end
                end

                S_NORM_RD: state <= S_NORM_1;

                S_NORM_1: begin
                    u_sel_r <= (idx == {KLEN_W{1'b0}}) ? u0_r : u_rdata;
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
                        state <= S_NORM_RD;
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
                    state    <= S_UPD_RD;
                end

                S_UPD_RD: state <= S_UPD_1;

                S_UPD_1: begin
                    u_sel_r <= (idx == {KLEN_W{1'b0}}) ? u0_r : u_rdata;
                    w_cur_r <= ram_q;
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
                    sat_acc <= sat_acc | w_clip;
                    if (idx == k_eff - 1'b1) begin
                        done  <= 1'b1;
                        w_sat <= sat_acc | w_clip;
                        state <= S_IDLE;
                    end else begin
                        idx   <= idx + 1'b1;
                        state <= S_UPD_RD;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
