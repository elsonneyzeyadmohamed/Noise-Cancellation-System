// ============================================================================
// z_delay_line : chain of N z^-1 registers (W bits each)
//
//   On every 'shift_en' pulse:   stage[0] <= din ;  stage[i] <= stage[i-1]
//   After the pulse, stage[0] holds the sample that was applied at 'din'.
//   Seen from the NEXT sample's point of view:
//        stage[0] = din[n-1],  stage[1] = din[n-2],  ...  stage[N-1] = din[n-N]
//
//   dout is a flat bus, stage i at dout[i*W +: W].
//   N = 1 is a single z^-1 element.
//
//   Used twice in the system (figure, section 4):
//     buf_x  : N = K1_MAX-1 = 19, din = e2   -> e2[n-1] ... e2[n-19]
//     buf_e1 : N = K2_MAX   = 10, din = e1   -> e1[n-1] ... e1[n-10]
//
//   'clear' is the synchronous soft_rst flush (all stages = 0).
//   The chain shifts ONLY on shift_en: the top pulses it once per sample, in
//   every mode (spec 14.B "Delay lines always shift").
// ============================================================================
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