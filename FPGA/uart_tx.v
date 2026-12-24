// uart_tx.v  -  8N1 UART transmitter, LSB first.
// CLKS_PER_BIT = f_clk / baud.  50 MHz / 54 = 925.9 kbaud (0.47 % from 921600).
// Handshake: pulse `start` for one clock while busy == 0; `data` is captured
// on that clock.  busy goes high the next clock and falls after the stop bit.
module uart_tx #(
    parameter integer CLKS_PER_BIT = 54
)(
    input  wire       clk,
    input  wire       rst,          // sync, active high
    input  wire [7:0] data,
    input  wire       start,
    output reg        busy,
    output reg        txd
);
    reg [15:0] cnt;
    reg [3:0]  bitn;                // 0 = start bit ... 9 = stop bit
    reg [9:0]  sh;                  // {stop, d7..d0, start}

    always @(posedge clk) begin
        if (rst) begin
            txd  <= 1'b1;
            busy <= 1'b0;
            cnt  <= 16'd0;
            bitn <= 4'd0;
            sh   <= 10'h3FF;
        end else if (!busy) begin
            txd <= 1'b1;
            if (start) begin
                sh   <= {1'b1, data, 1'b0};
                txd  <= 1'b0;       // start bit begins now
                busy <= 1'b1;
                cnt  <= 16'd0;
                bitn <= 4'd0;
            end
        end else begin
            if (cnt == CLKS_PER_BIT - 1) begin
                cnt <= 16'd0;
                if (bitn == 4'd9) begin
                    busy <= 1'b0;   // stop bit finished
                    txd  <= 1'b1;
                end else begin
                    sh   <= {1'b1, sh[9:1]};
                    txd  <= sh[1];
                    bitn <= bitn + 1'b1;
                end
            end else begin
                cnt <= cnt + 1'b1;
            end
        end
    end
endmodule
