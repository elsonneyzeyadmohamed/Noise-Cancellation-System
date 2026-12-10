//==============================================================================
// Testbench : tb_vad        (QuestaSim / Icarus -g2012)
// DUTs      : vad (MULT_MODE=0 serial) and vad (MULT_MODE=1 shared parallel)
//
// PHASE 1  Self-contained equivalence check (always runs, no files needed). An
//          independent behavioral model of spec sec. 8/9 (wide integer math, the
//          same maths as the original single-cycle VAD) lives inside this file.
//          After every sample both DUTs must match it BIT-EXACTLY:
//          speech_detected, talking, talking_q and the 4 power registers.
//          Stimulus: speech/noise scenario, random block-scaled signals (hits every
//          decision branch), full-scale extremes, random hangover / floor_min /
//          force override, mid-run soft_rst. Also checks latency vs the budget.
// PHASE 2  MATLAB golden vectors (only with +DIR=<path/>), with the done handshake.
//
// Plusargs:  +DIR=<path/> (trailing slash)  +N=<samples>  +PWR  +KEEPGOING
//
// Run:  vlib work
//       vlog -sv ../rtl/vad_mult.v ../rtl/vad.v tb_vad.sv
//       vsim -c work.tb_vad +DIR=./golden_vectors_sc8/ +PWR -do "run -all; quit -f"
//==============================================================================
`timescale 1ns/1ps
 
module tb_vad;
  localparam int DATA_W = 16, PWR_W = 32, HANG_W = 9;
  localparam int N_MAX = 160000, GAP_CYC = 3, MAX_PRINT = 10;
  localparam int TIMEOUT_CYC = 3000;     // hard limit; real budget is 3125 cycles/sample
 
  logic clk = 1'b0;
  always #5 clk = ~clk;
 
  logic rst_n = 1'b0, soft_rst = 1'b0, en = 1'b0;
  logic signed [DATA_W-1:0] d_q = '0, x_q = '0, e1_curr = '0;
  logic [HANG_W-1:0] cfg_hang_reload = 9'd256;
  logic [PWR_W-1:0]  cfg_floor_min   = 32'd4096;
  logic force_vad_en = 1'b0, force_vad_val = 1'b0;
 
  // golden / captured results of the current sample (declared before first use)
  logic r_sd, r_tk, r_tq, c_sd, c_tk, c_tq;
  logic [PWR_W-1:0] r_pd, r_px, r_pe1, r_pef;
  logic s_c_sd, s_c_tk, s_c_tq, p_c_sd, p_c_tk, p_c_tq;
  logic [PWR_W-1:0] s_c_pd, s_c_px, s_c_pe1, s_c_pef, p_c_pd, p_c_px, p_c_pe1, p_c_pef;
  logic prev_tk = 1'b0;
 
  //--------------------------------------------------------------------------
  // Behavioral golden model (spec sec. 8 / 9), one call per sample
  //--------------------------------------------------------------------------
  longint m_pd, m_px, m_pe, m_bd, m_bx, m_fe;
  int     m_hang, m_i;
  logic   m_tk;
 
  task automatic model_reset;
    begin
      m_pd = 16384; m_px = 16384; m_pe = 16384;
      m_bd = 16384; m_bx = 16384; m_fe = 65536;
      m_hang = 0; m_i = 0; m_tk = 1'b0;
    end
  endtask
 
  // uses the cfg_* / force_* signals currently driven
  task automatic model_step(input integer d, input integer x, input integer e);
    longint fm; logic [127:0] lhs, rhs; logic a_c, hi, c_hi, c_lo, e_hi, warm, sd, talk_prev;
    begin
      talk_prev = m_tk;
      fm = (cfg_floor_min == 0) ? 1 : cfg_floor_min;
      m_pd = m_pd + (((d*d) - m_pd) >>> 6);
      m_px = m_px + (((x*x) - m_px) >>> 6);
      m_pe = m_pe + (((e*e) - m_pe) >>> 6);
      if (!talk_prev) begin
        m_bd = m_bd + ((m_pd - m_bd) >>> 8);  if (m_bd < fm) m_bd = fm;
        m_bx = m_bx + ((m_px - m_bx) >>> 8);  if (m_bx < fm) m_bx = fm;
        m_fe = m_fe + ((m_pe - m_fe) >>> 8);  if (m_fe < fm) m_fe = fm;
      end
      if (m_i < 257) m_i = m_i + 1;
      warm = (m_i > 256);                          // i is 1-based and counts this sample
      lhs = $unsigned(m_pd) * $unsigned(m_bx);
      rhs = $unsigned(m_px) * $unsigned(m_bd);
      a_c  = (2 * m_pe) > (5 * m_fe);              // P_e1 > 2.5 * floor
      hi   = m_px > (2 * m_bx);                    // P_x  > 2 * P_x_bg
      c_hi = (4 * lhs) > (9 * rhs);                // lhs > 2.25 * rhs
      c_lo = (8 * lhs) > (11 * rhs);               // lhs > 1.375 * rhs
      e_hi = m_pe > (4 * m_fe);                    // P_e1 > 4 * floor
      sd   = warm && a_c && (hi ? c_hi : (c_lo || e_hi));
      if (sd) m_hang = cfg_hang_reload; else if (m_hang > 0) m_hang = m_hang - 1;
      m_tk = force_vad_en ? force_vad_val : (m_hang > 0);
      r_sd = sd; r_tk = m_tk; r_tq = m_tk;
      r_pd = m_pd; r_px = m_px; r_pe1 = m_pe; r_pef = m_fe;
    end
  endtask
 
  // DUT 0: bit-serial
  logic s_busy, s_done, s_sd, s_tk, s_tq;
  logic [PWR_W-1:0] s_pd, s_px, s_pe1, s_pef;
  vad #(.MULT_MODE(0)) u_ser (.clk, .rst_n, .soft_rst, .en, .d_q, .x_q, .e1_curr,
    .cfg_hang_reload, .cfg_floor_min, .force_vad_en, .force_vad_val,
    .busy(s_busy), .done(s_done), .speech_detected(s_sd), .talking(s_tk), .talking_q(s_tq),
    .p_d(s_pd), .p_x(s_px), .p_e1(s_pe1), .p_e1_floor(s_pef));
 
  // DUT 1: one shared parallel multiplier
  logic p_busy, p_done, p_sd, p_tk, p_tq;
  logic [PWR_W-1:0] p_pd, p_px, p_pe1, p_pef;
  vad #(.MULT_MODE(1)) u_par (.clk, .rst_n, .soft_rst, .en, .d_q, .x_q, .e1_curr,
    .cfg_hang_reload, .cfg_floor_min, .force_vad_en, .force_vad_val,
    .busy(p_busy), .done(p_done), .speech_detected(p_sd), .talking(p_tk), .talking_q(p_tq),
    .p_d(p_pd), .p_x(p_px), .p_e1(p_pe1), .p_e1_floor(p_pef));
 
  //--------------------------------------------------------------------------
  int errors = 0, printed = 0, nsamp = 0;
  int max_lat_s = 0, max_lat_p = 0;
  int cnt_sd = 0, cnt_tk = 0, cnt_tk_edges = 0, cnt_force = 0;
  bit keep_going = 0, check_pwr = 0;
  integer seed = 32'h1234_5678;
 
  task automatic chk(input string what, input int idx,
                     input logic [63:0] e, input logic [63:0] g);
    if (e !== g) begin
      errors++;
      if (printed < MAX_PRINT) begin
        $display("[%0t] MISMATCH sample %0d %-14s expected=0x%0h got=0x%0h", $time, idx, what, e, g);
        printed++;
      end
    end
  endtask
 
  function automatic integer rnd(input integer lo, input integer hi);
    integer r;
    begin
      r = $random(seed);
      rnd = lo + ((r & 32'h7FFF_FFFF) % (hi - lo + 1));
    end
  endfunction
 
  // one sample: drive, wait for both DUTs, capture
  task automatic run_sample(input logic signed [15:0] d, input logic signed [15:0] x,
                            input logic signed [15:0] e);
    int cyc; bit gs, gp, to;
    begin
      @(negedge clk);
      d_q = d; x_q = x; e1_curr = e; en = 1'b1;
      model_step(d, x, e);                        // golden result for this sample
      @(negedge clk);
      en = 1'b0; #1;
      cyc = 1; gs = 0; gp = 0; to = 0;
      while (!(gs && gp) && !to) begin
        if (s_done && !gs) begin
          gs = 1; if (cyc > max_lat_s) max_lat_s = cyc;
          s_c_sd = s_sd; s_c_tk = s_tk; s_c_tq = s_tq;
          s_c_pd = s_pd; s_c_px = s_px; s_c_pe1 = s_pe1; s_c_pef = s_pef;
          chk("ser busy@done", nsamp, 0, s_busy);
        end
        if (p_done && !gp) begin
          gp = 1; if (cyc > max_lat_p) max_lat_p = cyc;
          p_c_sd = p_sd; p_c_tk = p_tk; p_c_tq = p_tq;
          p_c_pd = p_pd; p_c_px = p_px; p_c_pe1 = p_pe1; p_c_pef = p_pef;
          chk("par busy@done", nsamp, 0, p_busy);
        end
        if (!(gs && gp)) begin
          @(negedge clk); #1; cyc++;
          if (cyc > TIMEOUT_CYC) begin
            errors++; to = 1;
            $display("[%0t] TIMEOUT waiting for done (sample %0d)", $time, nsamp);
          end
        end
      end
      nsamp++;
      repeat (GAP_CYC) @(negedge clk);
    end
  endtask
 
  task automatic compare_equiv;
    begin
      chk("ser sd",  nsamp, r_sd, s_c_sd);  chk("par sd",  nsamp, r_sd, p_c_sd);
      chk("ser talk",nsamp, r_tk, s_c_tk);  chk("par talk",nsamp, r_tk, p_c_tk);
      chk("ser tq",  nsamp, r_tq, s_c_tq);  chk("par tq",  nsamp, r_tq, p_c_tq);
      chk("ser Pd",  nsamp, r_pd, s_c_pd);  chk("par Pd",  nsamp, r_pd, p_c_pd);
      chk("ser Px",  nsamp, r_px, s_c_px);  chk("par Px",  nsamp, r_px, p_c_px);
      chk("ser Pe1", nsamp, r_pe1, s_c_pe1);chk("par Pe1", nsamp, r_pe1, p_c_pe1);
      chk("ser Pe1f",nsamp, r_pef, s_c_pef);chk("par Pe1f",nsamp, r_pef, p_c_pef);
      if (r_sd) cnt_sd++;
      if (r_tk) cnt_tk++;
      if (r_tk !== prev_tk) cnt_tk_edges++;
      prev_tk = r_tk;
    end
  endtask
 
  task automatic sample_eq(input integer d, input integer x, input integer e);
    begin
      run_sample(d[15:0], x[15:0], e[15:0]);
      compare_equiv();
    end
  endtask
 
  task automatic do_soft_rst;
    begin
      @(negedge clk); soft_rst = 1'b1;
      @(negedge clk); soft_rst = 1'b0; #1;
      model_reset();
      chk("rst Pd",  nsamp, 16384, s_pd);   chk("rst Pd p",  nsamp, 16384, p_pd);
      chk("rst Pef", nsamp, 65536, s_pef);  chk("rst Pef p", nsamp, 65536, p_pef);
      chk("rst tk",  nsamp, 0, s_tq);       chk("rst busy",  nsamp, 0, s_busy);
      prev_tk = 1'b0;
    end
  endtask
 
  // ---- stimulus generators ----
  task automatic scenario(input int ns);
    integer n, m, nz, sp, d, x, e;
    real ph;
    begin
      for (n = 0; n < ns; n++) begin
        m  = n % 3000;
        nz = rnd(-700, 700);
        if ((m >= 700 && m < 1500) || (m >= 2000 && m < 2300)) begin
          ph = 6.2831853 * n / 72.7;
          sp = $rtoi(2500.0*$sin(ph) + 1200.0*$sin(2.0*ph) + 400.0*$sin(3.0*ph));
        end else sp = 0;
        x = nz + sp/16;  d = (nz*3)/4 + sp;  e = nz/10 + sp;
        sample_eq(d, x, e);
      end
    end
  endtask
 
  task automatic random_blocks(input int nblocks);
    integer b, n, sd_, sx_, se_, r;
    integer fm_tab [0:5];
    begin
      fm_tab[0] = 0; fm_tab[1] = 1; fm_tab[2] = 4096; fm_tab[3] = 65536;
      fm_tab[4] = 1<<20; fm_tab[5] = 1<<24;
      for (b = 0; b < nblocks; b++) begin
        @(negedge clk);
        cfg_hang_reload = (rnd(0,3) == 0) ? rnd(1, 8) : rnd(1, 256);
        cfg_floor_min   = fm_tab[rnd(0,5)];
        force_vad_en    = (rnd(0,7) == 0);
        force_vad_val   = rnd(0,1);
        if (force_vad_en) cnt_force++;
        if (rnd(0,24) == 0) do_soft_rst();
        sd_ = rnd(1, 14); sx_ = rnd(1, 14); se_ = rnd(1, 14);
        for (n = 0; n < 40; n++)
          sample_eq(rnd(-(1<<sd_), (1<<sd_)-1), rnd(-(1<<sx_), (1<<sx_)-1),
                    rnd(-(1<<se_), (1<<se_)-1));
      end
      @(negedge clk);
      cfg_hang_reload = 9'd256; cfg_floor_min = 32'd4096; force_vad_en = 1'b0; force_vad_val = 1'b0;
    end
  endtask
 
  task automatic extremes(input int ns);
    integer n, k, v [0:6], i;
    begin
      v[0] = -32768; v[1] = 32767; v[2] = 0; v[3] = 1; v[4] = -1; v[5] = 16384; v[6] = -16384;
      for (n = 0; n < ns; n++) begin
        sample_eq((rnd(0,3)==0) ? rnd(-32768,32767) : v[rnd(0,6)],
                  (rnd(0,3)==0) ? rnd(-32768,32767) : v[rnd(0,6)],
                  (rnd(0,3)==0) ? rnd(-32768,32767) : v[rnd(0,6)]);
      end
    end
  endtask
 
  // ---- phase 2 : MATLAB vectors ----
  logic signed [DATA_W-1:0] d_mem [0:N_MAX-1], x_mem [0:N_MAX-1], e1c_mem [0:N_MAX-1];
  logic                     vad_mem [0:N_MAX-1];
  logic [PWR_W-1:0] pd_mem [0:N_MAX-1], px_mem [0:N_MAX-1], pe1_mem [0:N_MAX-1], pef_mem [0:N_MAX-1];
 
  task automatic run_vectors(input string dir, input int n_req);
    int k, n_run, k_done, tk1; bit stop;
    begin
      n_run = (n_req > N_MAX) ? N_MAX : n_req;
      $display("tb_vad: PHASE 2  MATLAB vectors from '%s' (N = %0d)", dir, n_run);
      $readmemh({dir, "d_in.hex"},          d_mem);
      $readmemh({dir, "x_in.hex"},          x_mem);
      $readmemh({dir, "e1curr_golden.hex"}, e1c_mem);
      $readmemh({dir, "vad_golden.hex"},    vad_mem);
      if (check_pwr) begin
        $readmemh({dir, "pd_golden.hex"},        pd_mem);
        $readmemh({dir, "px_golden.hex"},        px_mem);
        $readmemh({dir, "pe1_golden.hex"},       pe1_mem);
        $readmemh({dir, "pe1_floor_golden.hex"}, pef_mem);
      end
      do_soft_rst();
      @(negedge clk);
      cfg_hang_reload = 9'd256; cfg_floor_min = 32'd4096; force_vad_en = 0; force_vad_val = 0;
      tk1 = 0; k_done = 0; stop = 0;
      for (k = 0; k < n_run && !stop; k++) begin
        run_sample(d_mem[k], x_mem[k], e1c_mem[k]);
        compare_equiv();
        chk("G model talk", k, vad_mem[k], r_tk);
        chk("G ser talk", k, vad_mem[k], s_c_tk);
        chk("G par talk", k, vad_mem[k], p_c_tk);
        chk("G ser tq",   k, vad_mem[k], s_c_tq);
        if (vad_mem[k]) tk1++;
        if (check_pwr) begin
          chk("G Pd",  k, pd_mem[k],  s_c_pd);
          chk("G Px",  k, px_mem[k],  s_c_px);
          chk("G Pe1", k, pe1_mem[k], s_c_pe1);
          chk("G Pe1f",k, pef_mem[k], s_c_pef);
        end
        k_done = k + 1;
        if (errors != 0 && !keep_going) stop = 1;
      end
      $display("tb_vad: PHASE 2 samples run = %0d, golden talking=1 = %0d", k_done, tk1);
    end
  endtask
 
  //--------------------------------------------------------------------------
  string dir; int n_vec; bit have_dir; int errors_p1;
  initial begin
    dir = "./"; n_vec = N_MAX; have_dir = 0;
    if ($value$plusargs("DIR=%s", dir)) have_dir = 1;
    void'($value$plusargs("N=%d", n_vec));
    if ($test$plusargs("PWR"))       check_pwr  = 1;
    if ($test$plusargs("KEEPGOING")) keep_going = 1;
 
    model_reset();
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    repeat (2) @(negedge clk);
 
    // reset values
    chk("init Pd",  0, 32'd16384, s_pd);  chk("init Pef", 0, 32'd65536, s_pef);
    chk("init Pd p",0, 32'd16384, p_pd);  chk("init Pef p",0, 32'd65536, p_pef);
    chk("init tk",  0, 0, s_tk);          chk("init busy",0, 0, s_busy);
 
    $display("tb_vad: PHASE 1  equivalence vs behavioral golden model");
    scenario(6000);                       // speech / noise scenario (2 periods)
    do_soft_rst();
    random_blocks(150);                   // 6000 samples, all branches, random cfg/force/reset
    extremes(3000);
    errors_p1 = errors;
    $display("tb_vad: PHASE 1 samples = %0d  (model speech_detected=1: %0d, talking=1: %0d, talking edges: %0d, force blocks: %0d)",
             nsamp, cnt_sd, cnt_tk, cnt_tk_edges, cnt_force);
    $display("tb_vad: latency (cycles from en, max): serial = %0d, parallel = %0d  (budget 3125)",
             max_lat_s, max_lat_p);
    if (cnt_sd == 0 || cnt_tk_edges < 4) begin
      errors++; $display("tb_vad: stimulus too weak (no speech detected / no talking edges)");
    end
 
    if (have_dir && (errors == 0 || keep_going)) run_vectors(dir, n_vec);
 
    $display("--------------------------------------------------------------");
    if (errors == 0) $display("tb_vad: *** PASS *** (0 mismatches)%s", have_dir ? "" : "  [no +DIR: MATLAB vector phase skipped]");
    else             $display("tb_vad: *** FAIL *** (%0d mismatches)", errors);
    $display("--------------------------------------------------------------");
    $finish;
  end
 
  initial begin
    #(64'd10 * 64'd60_000_000);           // 600 ms sim, far above the longest run
    $display("tb_vad: *** WATCHDOG TIMEOUT ***");
    $finish;
  end
endmodule