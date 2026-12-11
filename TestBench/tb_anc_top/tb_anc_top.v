`timescale 1ns/1ps
// ============================================================================
// tb_anc_top : file-driven testbench for the complete canceller (anc_top)
//
//  INPUT FILES  (plain text, one value per line, hex, 16-bit two's complement
//                Q3.13 -> e.g. 0x2000 = +1.0, 0xE000 = -1.0 ; no header)
//     D_FILE   d.hex          primary mic   d_q
//     X_FILE   x.hex          reference mic x_q
//
//  OPTIONAL EXPECTED FILES (same format; checked only if the file exists)
//     E1_EXP   e1_exp.hex     MATLAB e1_q  (16 b)
//     E2_EXP   e2_exp.hex     MATLAB e2_q  (16 b)
//     TK_EXP   talking_exp.hex  0 / 1 per line
//     W1_EXP   w1_exp.hex     final w1_q, 20 lines, 24-bit two's complement hex (6 digits)
//     W2_EXP   w2_exp.hex     final w2_q, 10 lines
//
//  OUTPUT FILES (always written)
//     e1_rtl.hex  e2_rtl.hex  talking_rtl.hex  w1_rtl.hex  w2_rtl.hex
//
//  Number of samples:  +N=<count> on the vvp command line, else N_DEFAULT.
//  Settings are parameters below (override with -P / -g or edit them).
//
//  Run (Icarus):
//     iverilog -g2005 -o sim tb_anc_top.v anc_top.v fir_mac.v nlms_upd.v \
//              z_delay_line.v mux2.v vad.v vad_mult.v
//     vvp sim +N=160000
// ============================================================================
module tb_anc_top;

    parameter integer MAXN          = 262144;
    parameter integer N_DEFAULT     = 160000;
    parameter         D_FILE        = "d_in.hex";
    parameter         X_FILE        = "x_in.hex";
    parameter         E1_EXP        = "e1_golden.hex";
    parameter         E2_EXP        = "e2_golden.hex";
    parameter         TK_EXP        = "vad_golden.hex";
    parameter         W1_EXP        = "w1_exp.hex";
    parameter         W2_EXP        = "w2_exp.hex";

    // ---- design configuration (spec defaults)
    parameter integer K1            = 20;
    parameter integer K2            = 10;
    parameter integer MU1_SHIFT     = 7;
    parameter integer MU2_SHIFT     = 8;
    parameter integer HANG_CFG      = 255;       // reload = 256
    parameter integer FLOOR_MIN     = 4096;      // 2^12
    parameter integer LEAKY_W2      = 0;         // 0 for 0-LSB match with the MATLAB model
    parameter integer ZERO_UNUSED   = 0;
    parameter integer VAD_MULT_MODE = 1;
    parameter integer GAP           = 4;         // idle clocks between samples
    parameter integer PRINT_FIRST   = 5;         // how many mismatches to print

    // ---- DUT
    reg clk = 1'b0, rst_n = 1'b0;
    always #10 clk = ~clk;                       // 50 MHz

    reg                 sample_valid = 1'b0;
    reg  signed [15:0]  d_in = 16'sd0, x_in = 16'sd0;
    reg                 cw_bank = 1'b0;
    reg  [5:0]          cw_idx  = 6'd0;
    wire [23:0]         cw_rdata;
    wire signed [15:0]  e1_out, e2_out;
    wire                out_valid, busy, talking, speech_detected;
    wire                clip_e1, clip_e2, w1_sat, w2_sat;
    wire signed [15:0]  e1_curr;
    wire [31:0]         pwr_d, pwr_x, pwr_e1, pwr_floor;

    anc_top #(.VAD_MULT_MODE(VAD_MULT_MODE)) dut (
        .clk(clk), .rst_n(rst_n), .soft_rst(1'b0),
        .sample_valid(sample_valid), .d_in(d_in), .x_in(x_in),
        .core_en(1'b1), .freeze_w1(1'b0), .freeze_w2(1'b0),
        .leaky_w2_en(LEAKY_W2[0]), .zero_unused_taps(ZERO_UNUSED[0]),
        .k1_len(K1[4:0]), .k2_len(K2[3:0]),
        .mu1_shift(MU1_SHIFT[3:0]), .mu2_shift(MU2_SHIFT[3:0]),
        .vad_hangover_cfg(HANG_CFG[7:0]), .floor_min(FLOOR_MIN[31:0]),
        .force_vad_en(1'b0), .force_vad_val(1'b0),
        .e1_out(e1_out), .e2_out(e2_out), .out_valid(out_valid), .busy(busy),
        .talking(talking), .speech_detected(speech_detected),
        .pwr_d(pwr_d), .pwr_x(pwr_x), .pwr_e1(pwr_e1), .pwr_floor(pwr_floor),
        .e1_curr(e1_curr), .clip_clr(1'b0), .clip_e1(clip_e1), .clip_e2(clip_e2),
        .w1_sat(w1_sat), .w2_sat(w2_sat),
        .cw_we(1'b0), .cw_bank(cw_bank), .cw_idx(cw_idx), .cw_wdata(24'd0),
        .cw_rdata(cw_rdata)
    );

    // ---- memories
    reg [15:0] dm  [0:MAXN-1];
    reg [15:0] xm  [0:MAXN-1];
    reg [15:0] e1x [0:MAXN-1];
    reg [15:0] e2x [0:MAXN-1];
    reg [7:0]  tkx [0:MAXN-1];
    reg [23:0] w1x [0:63];
    reg [23:0] w2x [0:63];

    integer n_samples, n, k, cyc, maxcyc;
    integer bad_e1, bad_e2, bad_tk, bad_w1, bad_w2, shown;
    integer talk_cnt, clip_cnt;
    integer f_e1, f_e2, f_tk, f_w1, f_w2;
    reg have_e1, have_e2, have_tk, have_w1, have_w2;
    reg tk_at_done;

    initial begin
        for (n = 0; n < MAXN; n = n + 1) begin
            dm[n] = 16'hxxxx; xm[n] = 16'hxxxx; e1x[n] = 16'hxxxx; e2x[n] = 16'hxxxx; tkx[n] = 8'hxx;
        end
        for (n = 0; n < 64; n = n + 1) begin w1x[n] = 24'hxxxxxx; w2x[n] = 24'hxxxxxx; end

        $readmemh(D_FILE, dm);
        $readmemh(X_FILE, xm);
        $readmemh(E1_EXP, e1x);
        $readmemh(E2_EXP, e2x);
        $readmemh(TK_EXP, tkx);
        $readmemh(W1_EXP, w1x);
        $readmemh(W2_EXP, w2x);

        have_e1 = (e1x[0] !== 16'hxxxx);
        have_e2 = (e2x[0] !== 16'hxxxx);
        have_tk = (tkx[0] !== 8'hxx);
        have_w1 = (w1x[0] !== 24'hxxxxxx);
        have_w2 = (w2x[0] !== 24'hxxxxxx);

        n_samples = N_DEFAULT;
        if (!$value$plusargs("N=%d", n_samples)) n_samples = N_DEFAULT;
        if (n_samples > MAXN) n_samples = MAXN;
        if (dm[n_samples-1] === 16'hxxxx || xm[n_samples-1] === 16'hxxxx) begin
            $display("ERROR: d/x files shorter than N=%0d samples (or not found). Set +N=<lines in file>.", n_samples);
            $finish;
        end

        f_e1 = $fopen("e1_rtl.hex", "w");      f_e2 = $fopen("e2_rtl.hex", "w");
        f_tk = $fopen("talking_rtl.hex", "w"); f_w1 = $fopen("w1_rtl.hex", "w");
        f_w2 = $fopen("w2_rtl.hex", "w");

        bad_e1 = 0; bad_e2 = 0; bad_tk = 0; bad_w1 = 0; bad_w2 = 0; shown = 0;
        talk_cnt = 0; clip_cnt = 0; maxcyc = 0;

        $display("tb_anc_top: N=%0d  K1=%0d K2=%0d  mu=%0d/%0d  VAD_MULT_MODE=%0d  expected files: e1=%0d e2=%0d talking=%0d w1=%0d w2=%0d",
                 n_samples, K1, K2, MU1_SHIFT, MU2_SHIFT, VAD_MULT_MODE, have_e1, have_e2, have_tk, have_w1, have_w2);

        repeat (4) @(negedge clk);
        rst_n = 1'b1;
        repeat (4) @(negedge clk);

        for (n = 0; n < n_samples; n = n + 1) begin
            d_in = dm[n]; x_in = xm[n];
            sample_valid = 1'b1; @(negedge clk); sample_valid = 1'b0;
            cyc = 1;
            while (!out_valid && cyc < 20000) begin @(negedge clk); cyc = cyc + 1; end
            if (cyc >= 20000) begin
                $display("ERROR: no out_valid for sample %0d (timeout)", n);
                $finish;
            end
            if (cyc > maxcyc) maxcyc = cyc;
            tk_at_done = talking;

            $fdisplay(f_e1, "%04h", e1_out);
            $fdisplay(f_e2, "%04h", e2_out);
            $fdisplay(f_tk, "%0d",  tk_at_done);
            if (tk_at_done) talk_cnt = talk_cnt + 1;
            if (clip_e1 | clip_e2) clip_cnt = clip_cnt + 1;

            if (have_e1 && (e1_out !== e1x[n])) begin
                bad_e1 = bad_e1 + 1;
                if (shown < PRINT_FIRST) begin shown = shown + 1;
                    $display("  MISMATCH e1 @ sample %0d: rtl=%0d (%04h)  expected=%0d (%04h)  talking=%0d",
                             n, e1_out, e1_out, $signed(e1x[n]), e1x[n], tk_at_done); end
            end
            if (have_e2 && (e2_out !== e2x[n])) begin
                bad_e2 = bad_e2 + 1;
                if (shown < PRINT_FIRST) begin shown = shown + 1;
                    $display("  MISMATCH e2 @ sample %0d: rtl=%0d  expected=%0d  talking=%0d",
                             n, e2_out, $signed(e2x[n]), tk_at_done); end
            end
            if (have_tk && (tk_at_done !== tkx[n][0])) begin
                bad_tk = bad_tk + 1;
                if (shown < PRINT_FIRST) begin shown = shown + 1;
                    $display("  MISMATCH talking @ sample %0d: rtl=%0d expected=%0d", n, tk_at_done, tkx[n][0]); end
            end

            repeat (GAP) @(negedge clk);
        end

        // ---- final weights through the coefficient window
        cw_bank = 1'b0;
        for (k = 0; k < K1; k = k + 1) begin
            cw_idx = k; #1;
            $fdisplay(f_w1, "%06h", cw_rdata);
            if (have_w1 && (cw_rdata !== w1x[k])) bad_w1 = bad_w1 + 1;
        end
        cw_bank = 1'b1;
        for (k = 0; k < K2; k = k + 1) begin
            cw_idx = k; #1;
            $fdisplay(f_w2, "%06h", cw_rdata);
            if (have_w2 && (cw_rdata !== w2x[k])) bad_w2 = bad_w2 + 1;
        end

        $fclose(f_e1); $fclose(f_e2); $fclose(f_tk); $fclose(f_w1); $fclose(f_w2);

        $display("------------------------------------------------------------");
        $display("samples run            : %0d   (max %0d clocks per sample, budget 3125)", n_samples, maxcyc);
        $display("talking=1 samples      : %0d (%0d%%)", talk_cnt, (100*talk_cnt)/n_samples);
        $display("samples with clip flag : %0d", clip_cnt);
        if (have_e1) $display("e1 mismatches         : %0d / %0d", bad_e1, n_samples); else $display("e1 mismatches         : (no %0s)", E1_EXP);
        if (have_e2) $display("e2 mismatches         : %0d / %0d", bad_e2, n_samples); else $display("e2 mismatches         : (no %0s)", E2_EXP);
        if (have_tk) $display("talking mismatches    : %0d / %0d", bad_tk, n_samples); else $display("talking mismatches    : (no %0s)", TK_EXP);
        if (have_w1) $display("w1_q mismatches       : %0d / %0d", bad_w1, K1);        else $display("w1_q mismatches       : (no %0s)", W1_EXP);
        if (have_w2) $display("w2_q mismatches       : %0d / %0d", bad_w2, K2);        else $display("w2_q mismatches       : (no %0s)", W2_EXP);
        if ((bad_e1 + bad_e2 + bad_tk + bad_w1 + bad_w2) == 0 && (have_e1 || have_e2 || have_tk || have_w1 || have_w2))
            $display("RESULT: PASS (0-LSB match on every file provided)");
        else if (!(have_e1 || have_e2 || have_tk || have_w1 || have_w2))
            $display("RESULT: RAN OK - no expected files given, outputs written to *_rtl.hex");
        else
            $display("RESULT: FAIL");
        $finish;
    end

endmodule
