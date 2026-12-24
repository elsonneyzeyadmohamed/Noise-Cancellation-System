// dc_block.v - 1st-order IIR DC-blocking high-pass filter
// y[n] = x[n] - x[n-1] + (1 - 2^-9) * y[n-1]  (fc ~ 5 Hz @ 16.276 kHz)
// Removes INMP441 microphone DC offset before VAD and adaptive filters.
module dc_block #(
    parameter integer W = 16
)(
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 in_valid,
    input  wire signed [W-1:0]  x_in,
    output reg  signed [W-1:0]  y_out,
    output reg                  out_valid
);
    reg signed [W-1:0] x_prev;
    reg signed [25:0]  acc; // Q(W+10) = y * 512
    reg                init_done;

    wire signed [W:0]  diff     = {x_in[W-1], x_in} - {x_prev[W-1], x_prev};
    wire signed [25:0] diff_sh  = {{(26-(W+1)-9){diff[W]}}, diff, 9'd0};
    wire signed [25:0] acc_next = acc - (acc >>> 9) + diff_sh;
    wire signed [25:0] y_full   = acc_next >>> 9;

    localparam signed [25:0] Y_MAX =  26'sd32767;
    localparam signed [25:0] Y_MIN = -26'sd32768;

    wire signed [W-1:0] y_sat = (y_full > Y_MAX) ? 16'sh7FFF :
                                (y_full < Y_MIN) ? 16'sh8000 :
                                                   y_full[W-1:0];

    always @(posedge clk) begin
        out_valid <= 1'b0;
        if (rst) begin
            x_prev    <= {W{1'b0}};
            acc       <= 26'sd0;
            y_out     <= {W{1'b0}};
            init_done <= 1'b0;
        end else if (in_valid) begin
            x_prev    <= x_in;
            if (!init_done) begin
                init_done <= 1'b1;
                acc       <= 26'sd0;
                y_out     <= {W{1'b0}};
            end else begin
                acc   <= acc_next;
                y_out <= y_sat;
            end
            out_valid <= 1'b1;
        end
    end
endmodule
