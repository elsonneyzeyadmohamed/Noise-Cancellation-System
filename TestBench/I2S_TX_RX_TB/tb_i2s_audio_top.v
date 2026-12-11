`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_i2s_audio_top.v -- 2 RX and 3 TX test cases, back to back, on i2s_audio_top
//
//   RX (d, x = mic word >>> 10), two consecutive frames:
//     1: L = 0x012345, R = 0x0054D2  ->  d = 0x0048, x = 0x0015
//     2: L = 0xFEDCBB, R = 0xFFEE90  ->  d = 0xFFB7, x = 0xFFFB   (negative)
//   TX (core returns e1 right after each RX result), core_en = 1 (enhanced):
//     1: e1 = 0x0123  ->  DAC L = R = 0x01230000
//     2: e1 = 0xFEDC  ->  DAC L = R = 0xFEDC0000                  (negative)
//   TX bypass, core_en = 0 (direct speech):
//     3: d  = 0xFFB7  ->  DAC L = R = 0xFFB70000   (d of case 2, core ignored)
// -----------------------------------------------------------------------------

// serial mic: sends 'word' (24 bit) in its own slot, high-Z otherwise
module mic24_serial #(parameter CH = 0)(    // 0 = left (WS low), 1 = right
    input  wire        bclk,
    input  wire        ws,
    input  wire [23:0] word,
    output wire        sd
);
    reg [23:0] w = 24'd0;
    reg        ws_prev = 1'b0, active = 1'b0;
    integer    idx = 0;
    reg        sd_r = 1'bz;
    assign sd = sd_r;
    always @(posedge bclk) if (ws !== ws_prev) begin      // WS edge seen
        ws_prev <= ws;
        if (ws == CH) begin active <= 1'b1; idx <= 0; w <= word; end
        else               active <= 1'b0;
    end
    always @(negedge bclk) begin                           // drive on falling edge
        if (active) begin
            if (idx < 24) begin sd_r <= w[23-idx]; idx <= idx + 1; end
            else           sd_r <= 1'b0;                   // 8 padding bits
        end else sd_r <= 1'bz;
    end
endmodule

module tb_i2s_audio_top;
    reg clk = 1'b0;
    always #10.1725 clk = ~clk;            // 49.152 MHz
    reg rst_n = 1'b0;
    initial #200 rst_n = 1'b1;

    wire               bclk, ws, din, rst, sample_valid;
    wire signed [15:0] d, x;
    tri0               sd;
    reg                core_valid = 1'b0;
    reg                core_en    = 1'b1;
    reg  signed [15:0] e1 = 16'sd0;

    i2s_audio_top #(.STARTUP_FRAMES(2)) dut (
        .clk(clk), .rst_n(rst_n),
        .i2s_bclk(bclk), .i2s_ws(ws), .mic_sd(sd), .dac_din(din),
        .core_en(core_en),                            // 1: DAC plays e1, 0: plays d
        .rst(rst), .d(d), .x(x), .sample_valid(sample_valid),
        .core_valid(core_valid), .e1(e1));

    reg [23:0] mic_l_word = 24'h012345;           // case 1
    reg [23:0] mic_r_word = 24'h0054D2;
    mic24_serial #(.CH(0)) mic_l (.bclk(bclk), .ws(ws), .word(mic_l_word), .sd(sd));
    mic24_serial #(.CH(1)) mic_r (.bclk(bclk), .ws(ws), .word(mic_r_word), .sd(sd));

    // switch to case 2 once the mics have latched the case 1 words
    // (4th frame = first one reported when STARTUP_FRAMES = 2)
    initial begin
        repeat (4) @(posedge ws);
        mic_l_word = 24'hFEDCBB;
        @(negedge ws);
        mic_r_word = 24'hFFEE90;
    end

    // ---------------- DAC model: rebuild the 32-bit slot words ----------------
    reg [31:0] dac_sr = 32'd0, dac_l = 32'd0, dac_r = 32'd0;
    reg        dac_ws_prev = 1'b0;
    event      left_done, right_done;
    always @(posedge bclk) begin
        dac_sr = {dac_sr[30:0], din};
        if (ws !== dac_ws_prev) begin       // last bit of the previous slot
            dac_ws_prev = ws;
            if (ws) begin dac_l = dac_sr; -> left_done;  end
            else    begin dac_r = dac_sr; -> right_done; end
        end
    end

    // ---------------- tests ----------------
    integer errors = 0;

    // RX check, then act as the core and return one result
    task rx_case(input integer n, input [15:0] exp_d, input [15:0] exp_x,
                 input [15:0] core_out);
        begin
            @(posedge sample_valid);
            @(negedge clk);
            if (d === exp_d && x === exp_x)
                $display("RX%0d PASS: d=%h x=%h", n, d, x);
            else begin
                errors = errors + 1;
                $display("RX%0d FAIL: d=%h (exp %h)  x=%h (exp %h)", n, d, exp_d, x, exp_x);
            end
            e1 = core_out;
            core_valid = 1'b1;
            @(negedge clk);
            core_valid = 1'b0;
        end
    endtask

    task tx_case(input integer n, input [31:0] exp_word);
        begin
            @(left_done);
            @(right_done);
            if (dac_l === exp_word && dac_r === exp_word)
                $display("TX%0d PASS: L=%h R=%h", n, dac_l, dac_r);
            else begin
                errors = errors + 1;
                $display("TX%0d FAIL: L=%h R=%h (exp %h)", n, dac_l, dac_r, exp_word);
            end
        end
    endtask

    // RX and TX overlap (TX is one frame behind), so they run in parallel
    initial begin
        fork
            begin
                rx_case(1, 16'h0048, 16'h0015, 16'h0123);
                rx_case(2, 16'hFFB7, 16'hFFFB, 16'hFEDC);
            end
            begin
                repeat (2) @(posedge sample_valid);   // dac_mux hands over result 1
                tx_case(1, 32'h01230000);
                tx_case(2, 32'hFEDC0000);
                // bypass: the core is ignored, the DAC plays d of the previous frame
                core_en = 1'b0;
                e1 = 16'h7777;                        // must NOT reach the DAC
                repeat (2) @(posedge sample_valid);   // change applies at a frame boundary
                tx_case(3, 32'hFFB70000);
            end
        join

        if (errors == 0) $display("PASS");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin #2_000_000; $display("FAIL: timeout"); $finish; end
endmodule