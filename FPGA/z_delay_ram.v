// z_delay_ram.v - M9K-backed circular delay line (N must be a power of 2)
// Tap k (1..N) is read by presenting rd_k = k; rd_data is valid 1 clock later.
module z_delay_ram #(
    parameter integer W      = 16,
    parameter integer N      = 64,
    parameter integer ADDR_W = $clog2(N)
)(
    input  wire                clk,
    input  wire                rst_n,
    input  wire                shift_en,
    input  wire [W-1:0]        din,
    input  wire [ADDR_W-1:0]   rd_k,      // 1..N-1 (tap index)
    output reg  [W-1:0]        rd_data
);
    (* ramstyle = "M9K" *) reg [W-1:0] mem [0:N-1];
    integer i;
    initial begin
        for (i = 0; i < N; i = i + 1) mem[i] = {W{1'b0}};
    end

    reg [ADDR_W-1:0] wr_ptr;
    wire [ADDR_W-1:0] rd_addr = wr_ptr - rd_k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) wr_ptr <= {ADDR_W{1'b0}};
        else if (shift_en) wr_ptr <= wr_ptr + 1'b1;
    end

    always @(posedge clk) begin
        if (shift_en) mem[wr_ptr] <= din;
        rd_data <= mem[rd_addr];
    end
endmodule
