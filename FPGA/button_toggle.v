// Synchronize and debounce an active-low pushbutton, then toggle once
// on each debounced press. toggle_state resets to 0 (direct D to the DAC).
module button_toggle #(
    parameter integer DEBOUNCE_CYCLES = 500000
)(
    input  wire clk,
    input  wire rst,
    input  wire button_n,
    output reg  toggle_state
);
    localparam integer COUNT_W = (DEBOUNCE_CYCLES < 2) ? 1 : $clog2(DEBOUNCE_CYCLES);
    reg button_meta, button_sync;
    reg candidate_n, stable_n;
    reg [COUNT_W-1:0] count;

    always @(posedge clk) begin
        if (rst) begin
            button_meta <= 1'b1;
            button_sync <= 1'b1;
            candidate_n <= 1'b1;
            stable_n    <= 1'b1;
            count       <= {COUNT_W{1'b0}};
            toggle_state <= 1'b0;
        end else begin
            button_meta <= button_n;
            button_sync <= button_meta;

            if (button_sync != candidate_n) begin
                candidate_n <= button_sync;
                count <= {COUNT_W{1'b0}};
            end else if (count < DEBOUNCE_CYCLES - 1) begin
                count <= count + 1'b1;
            end else if (stable_n != candidate_n) begin
                stable_n <= candidate_n;
                if (!candidate_n) toggle_state <= ~toggle_state;
            end
        end
    end
endmodule
