`timescale 1ns / 1ps

module softmax_accelerator #(
    parameter N = 4,
    parameter DATA_W = 16
)(
    input  wire                     clk,
    input  wire                     rst_n,
    input  wire                     start,
    input  wire [N*DATA_W-1:0]      data_in_flat,
    output reg  [N*DATA_W-1:0]      data_out_flat,
    output reg                      done,
    output reg                      busy
);

    localparam S_IDLE  = 3'd0;
    localparam S_MAX   = 3'd1;
    localparam S_EXP   = 3'd2;
    localparam S_SUM   = 3'd3;
    localparam S_NORM  = 3'd4;
    localparam S_DONE  = 3'd5;

    reg [2:0] state, next_state;
    reg [$clog2(N):0] counter;

    reg signed [DATA_W-1:0] data_in [0:N-1];
    reg signed [DATA_W-1:0] max_val;
    reg [DATA_W-1:0]        exp_buf [0:N-1];
    reg [31:0]              sum_exp;

    function [15:0] exp_approx;
        input signed [16:0] x;
        reg [6:0] lut_idx;   // 7 bits so idx==64 (diff -8192) is not truncated to 0
        begin
            if (x >= 0) begin
                exp_approx = 16'hFFFF;
            end else if (x < -17'sd8192) begin
                exp_approx = 16'h0001;
            end else begin
                lut_idx = (-x[15:0]) >> 7;
                if (lut_idx > 63) lut_idx = 63;
                case (lut_idx)
                    6'd0:  exp_approx = 16'hFFFF;
                    6'd1:  exp_approx = 16'hF0A0;
                    6'd2:  exp_approx = 16'hE2C0;
                    6'd3:  exp_approx = 16'hD580;
                    6'd4:  exp_approx = 16'hC8E0;
                    6'd5:  exp_approx = 16'hBCC0;
                    6'd6:  exp_approx = 16'hB140;
                    6'd7:  exp_approx = 16'hA640;
                    6'd8:  exp_approx = 16'h9BC0;
                    6'd9:  exp_approx = 16'h91A0;
                    6'd10: exp_approx = 16'h8800;
                    6'd11: exp_approx = 16'h7EC0;
                    6'd12: exp_approx = 16'h75E0;
                    6'd13: exp_approx = 16'h6D60;
                    6'd14: exp_approx = 16'h6540;
                    6'd15: exp_approx = 16'h5D80;
                    6'd16: exp_approx = 16'h5620;
                    6'd17: exp_approx = 16'h4F20;
                    6'd18: exp_approx = 16'h4880;
                    6'd19: exp_approx = 16'h4220;
                    6'd20: exp_approx = 16'h3C20;
                    6'd21: exp_approx = 16'h3680;
                    6'd22: exp_approx = 16'h3120;
                    6'd23: exp_approx = 16'h2C00;
                    6'd24: exp_approx = 16'h2720;
                    6'd25: exp_approx = 16'h2280;
                    6'd26: exp_approx = 16'h1E20;
                    6'd27: exp_approx = 16'h1A00;
                    6'd28: exp_approx = 16'h1620;
                    6'd29: exp_approx = 16'h1280;
                    6'd30: exp_approx = 16'h0F20;
                    6'd31: exp_approx = 16'h0C00;
                    default: exp_approx = 16'h0400;
                endcase
            end
        end
    endfunction

    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state   <= S_IDLE;
            done    <= 1'b0;
            busy    <= 1'b0;
            counter <= 0;
            sum_exp <= 0;
            max_val <= 0;
            for (i = 0; i < N; i = i + 1) begin
                exp_buf[i] <= 0;
                data_out_flat[i*DATA_W +: DATA_W] <= 0;
            end
        end else begin
            state <= next_state;
            case (state)
                S_IDLE: begin
                    done <= 1'b0;
                    if (start) begin
                        busy    <= 1'b1;
                        counter <= 0;
                        sum_exp <= 0;
                        for (i = 0; i < N; i = i + 1)
                            data_in[i] <= data_in_flat[i*DATA_W +: DATA_W];
                    end
                end
                S_MAX: begin
                    if (counter == 0)
                        max_val <= data_in[0];
                    else if (data_in[counter] > max_val)
                        max_val <= data_in[counter];
                    if (counter == N-1)
                        counter <= 0;
                    else
                        counter <= counter + 1;
                end
                S_EXP: begin
                    exp_buf[counter] <= exp_approx({data_in[counter][DATA_W-1], data_in[counter]} - {max_val[DATA_W-1], max_val});
                    if (counter == N-1)
                        counter <= 0;
                    else
                        counter <= counter + 1;
                end
                S_SUM: begin
                    sum_exp <= sum_exp + exp_buf[counter];
                    if (counter == N-1)
                        counter <= 0;
                    else
                        counter <= counter + 1;
                end
                S_NORM: begin
                    if (sum_exp != 0)
                        data_out_flat[counter*DATA_W +: DATA_W] <= (exp_buf[counter] * 32'd65536) / sum_exp;
                    else
                        data_out_flat[counter*DATA_W +: DATA_W] <= 0;
                    if (counter == N-1)
                        counter <= 0;
                    else
                        counter <= counter + 1;
                end
                S_DONE: begin
                    done <= 1'b1;
                    busy <= 1'b0;
                end
            endcase
        end
    end

    always @(*) begin
        next_state = state;
        case (state)
            S_IDLE: if (start)              next_state = S_MAX;
            S_MAX:  if (counter == N-1)     next_state = S_EXP;
            S_EXP:  if (counter == N-1)     next_state = S_SUM;
            S_SUM:  if (counter == N-1)     next_state = S_NORM;
            S_NORM: if (counter == N-1)     next_state = S_DONE;
            S_DONE: if (!start)             next_state = S_IDLE;
            default:                        next_state = S_IDLE;
        endcase
    end

endmodule
