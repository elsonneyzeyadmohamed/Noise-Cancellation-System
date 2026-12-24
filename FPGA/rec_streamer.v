// rec_streamer.v - Dual-channel UART streamer with block sync headers
// Sends "REC2" start marker, then blocks of BLOCK_LEN samples, each prefixed
// by a 4-byte sync header (0x55, 0xAA, 0x5A, 0xA5) so dropped UART bytes
// cannot corrupt sample/channel alignment.
module rec_streamer #(
    parameter integer NUM_SAMPLES = 162760,     // 10 s at 16.276 kHz
    parameter integer BLOCK_LEN   = 64
)(
    input  wire               clk,
    input  wire               rst,
    input  wire               sample_valid,     // pulse when BOTH d and e1 are valid
    input  wire signed [15:0] d,
    input  wire signed [15:0] e1,
    input  wire               tx_busy,
    output reg                tx_start,
    output reg  [7:0]         tx_data,
    output wire               recording
);
    localparam [3:0] IDLE   = 4'd0,
                     MARK   = 4'd1,
                     WAIT   = 4'd2,
                     SYNC_0 = 4'd3,
                     SYNC_1 = 4'd4,
                     SYNC_2 = 4'd5,
                     SYNC_3 = 4'd6,
                     D_LO   = 4'd7,
                     D_HI   = 4'd8,
                     E1_LO  = 4'd9,
                     E1_HI  = 4'd10,
                     DONE   = 4'd11;

    reg [3:0]  st;
    reg [1:0]  mi;
    reg [15:0] smp_d, smp_e1;
    reg [31:0] cnt;
    reg [7:0]  blk_cnt;

    // 1-deep holding buffer so samples arriving during a sync header are never missed
    reg        pend_valid;
    reg [15:0] pend_d, pend_e1;

    wire can_send = !tx_busy && !tx_start;
    assign recording = (st >= WAIT) && (st <= E1_HI);

    always @(posedge clk) begin
        tx_start <= 1'b0;
        if (rst) begin
            st         <= IDLE;
            mi         <= 2'd0;
            smp_d      <= 16'd0;
            smp_e1     <= 16'd0;
            cnt        <= 32'd0;
            blk_cnt    <= 8'd0;
            pend_valid <= 1'b0;
            pend_d     <= 16'd0;
            pend_e1    <= 16'd0;
            tx_data    <= 8'd0;
        end else begin
            if (sample_valid) begin
                pend_valid <= 1'b1;
                pend_d     <= d;
                pend_e1    <= e1;
            end

            case (st)
                IDLE: if (sample_valid) st <= MARK;

                MARK: if (can_send) begin
                    case (mi)
                        2'd0:    tx_data <= "R";
                        2'd1:    tx_data <= "E";
                        2'd2:    tx_data <= "C";
                        default: tx_data <= "2";
                    endcase
                    tx_start <= 1'b1;
                    mi       <= mi + 1'b1;
                    if (mi == 2'd3) begin
                        pend_valid <= 1'b0;     // start fresh on next sample
                        blk_cnt    <= 8'd0;
                        st         <= SYNC_0;
                    end
                end

                SYNC_0: if (can_send) begin
                    tx_data  <= 8'h55;
                    tx_start <= 1'b1;
                    st       <= SYNC_1;
                end

                SYNC_1: if (can_send) begin
                    tx_data  <= 8'hAA;
                    tx_start <= 1'b1;
                    st       <= SYNC_2;
                end

                SYNC_2: if (can_send) begin
                    tx_data  <= 8'h5A;
                    tx_start <= 1'b1;
                    st       <= SYNC_3;
                end

                SYNC_3: if (can_send) begin
                    tx_data  <= 8'hA5;
                    tx_start <= 1'b1;
                    st       <= WAIT;
                end

                WAIT: if (pend_valid) begin
                    smp_d      <= pend_d;
                    smp_e1     <= pend_e1;
                    pend_valid <= 1'b0;
                    st         <= D_LO;
                end

                D_LO: if (can_send) begin
                    tx_data  <= smp_d[7:0];
                    tx_start <= 1'b1;
                    st       <= D_HI;
                end

                D_HI: if (can_send) begin
                    tx_data  <= smp_d[15:8];
                    tx_start <= 1'b1;
                    st       <= E1_LO;
                end

                E1_LO: if (can_send) begin
                    tx_data  <= smp_e1[7:0];
                    tx_start <= 1'b1;
                    st       <= E1_HI;
                end

                E1_HI: if (can_send) begin
                    tx_data  <= smp_e1[15:8];
                    tx_start <= 1'b1;
                    cnt      <= cnt + 1'b1;
                    if (cnt == NUM_SAMPLES - 1) begin
                        st <= DONE;
                    end else if (blk_cnt == BLOCK_LEN - 1) begin
                        blk_cnt <= 8'd0;
                        st      <= SYNC_0;
                    end else begin
                        blk_cnt <= blk_cnt + 1'b1;
                        st      <= WAIT;
                    end
                end

                default: ;
            endcase
        end
    end
endmodule
