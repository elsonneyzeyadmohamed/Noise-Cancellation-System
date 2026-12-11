module mux2 #(
    parameter W = 16
)(
    input  wire             sel,
    input  wire [W-1:0]     in0,
    input  wire [W-1:0]     in1,
    output wire [W-1:0]     y
);
    assign y = sel ? in1 : in0;
endmodule