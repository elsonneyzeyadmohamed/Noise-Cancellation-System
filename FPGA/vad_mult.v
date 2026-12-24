//==============================================================================
// vad_mult.v : shared unsigned multiplier for the VAD, multicycle, exact.
//   p = a * b            (A_W x B_W -> A_W+B_W bits, NO truncation => bit-exact)
//
//   MODE = 0 : bit-serial shift-and-add. Uses NO DSP/multiplier blocks, only one
//              (A_W+B_W)-bit adder. Latency = bit-length of b (min 1) + 1 cycles.
//              Early exit when the remaining multiplier bits are zero, so small
//              operands finish fast. Put the SMALLER operand on `b`.
//   MODE = 1 : one registered parallel multiplier (maps to DSP blocks), 2 cycles.
//              Still ONE shared multiplier instead of one per product.
//
// Handshake: pulse `start` for one cycle with a/b valid (they are latched).
//            `done` is a 1-cycle pulse; `p` is valid in that cycle and holds
//            until the next start. `start` while busy is ignored.
//==============================================================================
`timescale 1ns/1ps
module vad_mult #(
    parameter A_W  = 32,
    parameter B_W  = 32,
    parameter MODE = 0
)(
    input  wire             clk,
    input  wire             rst_n,      // ASYNCHRONOUS reset, active LOW
    input  wire             soft_rst,   // synchronous flush, active HIGH
    input  wire             start,
    input  wire [A_W-1:0]   a,
    input  wire [B_W-1:0]   b,
    output wire [A_W+B_W-1:0] p,
    output reg              done
);
    generate
    if (MODE == 0) begin : g_serial
        reg [A_W+B_W-1:0] mcand, acc;
        reg [B_W-1:0]     mplier;
        reg               run;
        assign p = acc;
        always @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                done <= 1'b0;
                run <= 1'b0; acc <= {(A_W+B_W){1'b0}};
                mcand <= {(A_W+B_W){1'b0}}; mplier <= {B_W{1'b0}};
            end else begin
            done <= 1'b0;
            if (soft_rst) begin
                run <= 1'b0; acc <= {(A_W+B_W){1'b0}};
                mcand <= {(A_W+B_W){1'b0}}; mplier <= {B_W{1'b0}};
            end else if (!run) begin
                if (start) begin
                    mcand  <= {{B_W{1'b0}}, a};
                    mplier <= b;
                    acc    <= {(A_W+B_W){1'b0}};
                    run    <= 1'b1;
                end
            end else begin
                if (mplier[0]) acc <= acc + mcand;
                mcand  <= mcand << 1;
                mplier <= mplier >> 1;
                if ((mplier >> 1) == {B_W{1'b0}}) begin
                    run  <= 1'b0;
                    done <= 1'b1;
                end
            end
            end
        end
    end else begin : g_parallel
        reg [A_W-1:0]     a_r;
        reg [B_W-1:0]     b_r;
        reg [A_W+B_W-1:0] p_r;
        reg               s1;
        assign p = p_r;
        always @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                done <= 1'b0;
                s1 <= 1'b0; p_r <= {(A_W+B_W){1'b0}};
                a_r <= {A_W{1'b0}}; b_r <= {B_W{1'b0}};
            end else begin
                done <= 1'b0;
                if (soft_rst) begin
                    s1 <= 1'b0; p_r <= {(A_W+B_W){1'b0}};
                    a_r <= {A_W{1'b0}}; b_r <= {B_W{1'b0}};
                end else begin
                    s1 <= start && !s1;
                    if (start && !s1) begin a_r <= a; b_r <= b; end
                    if (s1) begin p_r <= a_r * b_r; done <= 1'b1; end
                end
            end
        end
    end
    endgenerate
endmodule
 