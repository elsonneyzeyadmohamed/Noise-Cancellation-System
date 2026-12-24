// speech_rom.v - 24576 x 8-bit M9K Block RAM ROM (16384 + 8192 = 24 of 30 M9K blocks on EP4CE6)
// Holds 3.02 seconds of speech at 8,138 Hz (played at 16,276 Hz with linear interpolation).
module speech_rom (
    input  wire               clk,
    input  wire [14:0]        addr,
    output wire signed [7:0]  dout
);
    (* ramstyle = "M9K" *) reg signed [7:0] mem_lo [0:16383];
    (* ramstyle = "M9K" *) reg signed [7:0] mem_hi [0:8191];

    reg signed [7:0] dout_lo, dout_hi;
    reg              sel_hi_r;

    initial begin
        $readmemh("speech_rom_lo.hex", mem_lo);
        $readmemh("speech_rom_hi.hex", mem_hi);
    end

    always @(posedge clk) begin
        dout_lo  <= mem_lo[addr[13:0]];
        dout_hi  <= mem_hi[addr[12:0]];
        sel_hi_r <= addr[14];
    end

    assign dout = sel_hi_r ? dout_hi : dout_lo;
endmodule
