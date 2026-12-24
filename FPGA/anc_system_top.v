// anc_system_top.v
// Final FPGA top: 2x INMP441 (I2S) -> DC Blocker -> ANC core -> PCM5102A (I2S) + UART streamer.
module anc_system_top #(
    parameter integer CLK_DIV             = 48,     // 50 MHz / 48 -> 16.276 kHz
    parameter integer IO_SHIFT            = 8,
    parameter integer STARTUP_FRAMES      = 2048,   // frames discarded while mics wake up
    parameter integer VAD_MULT_MODE       = 1,      // 1: one DSP multiplier, 0: bit-serial
    parameter integer BTN_DEBOUNCE_CYCLES = 500000, // 10 ms at 50 MHz
    parameter integer DIGITAL_TEST        = 0       // 0: live I2S mics, 1: internal digital noise+tone test
)(
    input  wire clk,
    input  wire rst_n,          // async, active low (push button)
    input  wire btn_sel_n,      // active-low pushbutton: toggle DAC source

    // I2S pins (bclk / ws shared by the mics and the DAC)
    output wire i2s_bclk,
    output wire i2s_ws,
    input  wire mic_sd,         // L mic (L/R=GND) -> d, R mic (L/R=VDD) -> x
    output wire dac_din,
    output wire uart_txd,

    // status LEDs (active-low on Cyclone IV dev boards)
    output wire led_talking,    // on while VAD detects speech
    output wire led_e1,         // on while enhanced E1 is selected for DAC
    output wire led_clip        // sticky: e1 or e2 saturated (cleared only by reset)
);
    wire               rst;                     // synchronised, active high
    wire               rst_n_core = ~rst;       // synchronised, active low
    wire signed [15:0] d_raw, x_raw;
    wire               sample_valid;
    wire signed [15:0] d_hp, x_hp;
    wire               hp_valid_d, hp_valid_x;
    wire signed [15:0] e1_out, e2_out;
    wire               out_valid, core_busy;
    wire               talking, clip_e1, clip_e2;
    wire               dac_core_en;

    button_toggle #(.DEBOUNCE_CYCLES(BTN_DEBOUNCE_CYCLES)) u_btn_sel (
        .clk(clk), .rst(rst), .button_n(btn_sel_n), .toggle_state(dac_core_en)
    );

    i2s_audio_top #(
        .CLK_DIV       (CLK_DIV),
        .RX_SHIFT      (IO_SHIFT),
        .TX_SHIFT      (IO_SHIFT),
        .STARTUP_FRAMES(STARTUP_FRAMES)
    ) u_audio (
        .clk(clk), .rst_n(rst_n),
        .i2s_bclk(i2s_bclk), .i2s_ws(i2s_ws), .mic_sd(mic_sd), .dac_din(dac_din),
        .core_en(dac_core_en),                  // 1 = E1, 0 = direct D
        .rst(rst), .d(d_raw), .x(x_raw), .sample_valid(sample_valid),
        .core_valid(out_valid), .e1(e1_out)
    );

    // Remove INMP441 DC offset before VAD and adaptive filters
    dc_block #(.W(16)) u_dc_d (
        .clk(clk), .rst(rst), .in_valid(sample_valid),
        .x_in(d_raw), .y_out(d_hp), .out_valid(hp_valid_d)
    );

    dc_block #(.W(16)) u_dc_x (
        .clk(clk), .rst(rst), .in_valid(sample_valid),
        .x_in(x_raw), .y_out(x_hp), .out_valid(hp_valid_x)
    );

    // Optional internal digital test generator (LFSR noise + delayed acoustic path + 3.52 s speech ROM)
    reg [15:0] lfsr;
    reg signed [15:0] x_d1, x_d2, x_d3, x_d4, x_d5;
    reg [17:0] test_cnt;
    reg signed [7:0] rom_prev;
    wire signed [7:0] rom_dout;

    // Speech active during t = 4.0..7.02 s (samples 65104 .. 114255, 24576 ROM samples @ 8138 Hz)
    wire speech_on = (test_cnt >= 18'd65104) && (test_cnt < 18'd114256);
    wire [15:0] speech_step = test_cnt - 18'd65104;
    wire [14:0] rom_addr    = speech_on ? speech_step[15:1] : 15'd0;

    speech_rom u_speech_rom (
        .clk(clk),
        .addr(rom_addr),
        .dout(rom_dout)
    );

    // Linearly interpolate 8138 Hz ROM to 16276 Hz
    wire signed [8:0] rom_interp = speech_step[0] ?
        ({rom_prev[7], rom_prev} + {rom_dout[7], rom_dout}) : {rom_dout, 1'b0};
    wire signed [15:0] speech_s = speech_on ? ($signed({{7{rom_interp[8]}}, rom_interp}) <<< 4) : 16'sd0;
    wire signed [15:0] x_dig = $signed({{4{lfsr[15]}}, lfsr[15:4]});
    wire signed [15:0] d_dig = (x_d3 >>> 1) + (x_d5 >>> 2) + speech_s;

    always @(posedge clk) begin
        if (rst) begin
            lfsr     <= 16'hACE1;
            x_d1     <= 16'sd0; x_d2 <= 16'sd0; x_d3 <= 16'sd0; x_d4 <= 16'sd0; x_d5 <= 16'sd0;
            test_cnt <= 18'd0;
            rom_prev <= 8'sd0;
        end else if (sample_valid) begin
            lfsr     <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            x_d1     <= x_dig;
            x_d2     <= x_d1;
            x_d3     <= x_d2;
            x_d4     <= x_d3;
            x_d5     <= x_d4;
            if (!speech_step[0]) rom_prev <= rom_dout;
            test_cnt <= (test_cnt == 18'd162759) ? 18'd0 : (test_cnt + 1'b1);
        end
    end

    wire signed [15:0] d_core = (DIGITAL_TEST != 0) ? d_dig : d_hp;
    wire signed [15:0] x_core = (DIGITAL_TEST != 0) ? x_dig : x_hp;

    anc_top #(.VAD_MULT_MODE(VAD_MULT_MODE)) u_core (
        .clk(clk), .rst_n(rst_n_core), .soft_rst(1'b0),
        .sample_valid(hp_valid_d), .d_in(d_core), .x_in(x_core),
        .e1_out(e1_out), .e2_out(e2_out), .out_valid(out_valid), .busy(core_busy),
        .talking(talking), .speech_detected(),
        .pwr_d(), .pwr_x(), .pwr_e1(), .pwr_floor(),
        .e1_curr(), .clip_clr(1'b0), .clip_e1(clip_e1), .clip_e2(clip_e2),
        .w1_sat(), .w2_sat(),
        .cw_we(1'b0), .cw_bank(1'b0), .cw_idx(6'd0), .cw_wdata(24'd0), .cw_rdata()
    );

    wire       tx_start, tx_busy;
    wire [7:0] tx_data;
    wire       recording;

    rec_streamer #(
        .NUM_SAMPLES(162760),       // 10 s at 16.276 kHz
        .BLOCK_LEN  (64)
    ) u_rec (
        .clk(clk),
        .rst(rst),
        .sample_valid(out_valid),   // latch aligned (d_core, e1_out) together
        .d(d_core),
        .e1(e1_out),
        .tx_busy(tx_busy),
        .tx_start(tx_start),
        .tx_data(tx_data),
        .recording(recording)
    );

    uart_tx #(
        .CLKS_PER_BIT(50)           // 50 MHz / 50 = 1,000,000 baud (0.00% error)
    ) u_uart (
        .clk(clk),
        .rst(rst),
        .data(tx_data),
        .start(tx_start),
        .busy(tx_busy),
        .txd(uart_txd)
    );

    assign led_talking = ~talking;
    assign led_clip    = ~(clip_e1 | clip_e2);
    assign led_e1      = ~dac_core_en;
endmodule
