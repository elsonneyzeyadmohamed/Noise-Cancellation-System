module z_delay_line #(
    parameter W = 16,
    parameter N = 19
)(
    input  wire                clk,
    input  wire                rst_n,
    input  wire                clear,
    input  wire                shift_en,
    input  wire [W-1:0]        din,
    output wire [N*W-1:0]      dout
);

    reg [W-1:0] stage [0:N-1];
    integer i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < N; i = i + 1) stage[i] <= {W{1'b0}};
        end else if (clear) begin
            for (i = 0; i < N; i = i + 1) stage[i] <= {W{1'b0}};
        end else if (shift_en) begin
            stage[0] <= din;
            for (i = 1; i < N; i = i + 1) stage[i] <= stage[i-1];
        end
    end

    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : g_out
            assign dout[g*W +: W] = stage[g];
        end
    endgenerate

endmodule
