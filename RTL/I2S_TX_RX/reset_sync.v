// reset_sync.v
// Async-assert / sync-release reset bridge. Active-high in and out.
// Use one per clock domain (this project has a single domain).
module reset_sync (
    input  wire clk,
    input  wire rst_in,     // async, active high
    output wire rst_out     // released synchronously to clk
);
    reg [1:0] sr = 2'b11;
    always @(posedge clk or posedge rst_in) begin
        if (rst_in) sr <= 2'b11;
        else        sr <= {sr[0], 1'b0};
    end
    assign rst_out = sr[1];
endmodule
