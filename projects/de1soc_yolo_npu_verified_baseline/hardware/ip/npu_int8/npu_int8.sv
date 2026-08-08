`timescale 1ns/1ps
module npu_int8 (
    input  logic        clk,
    input  logic        reset_n,
    input  logic [5:0]  avs_address,
    input  logic        avs_read,
    output logic [31:0] avs_readdata,
    input  logic        avs_write,
    input  logic [31:0] avs_writedata,
    input  logic [3:0]  avs_byteenable,
    output logic        avs_waitrequest
);
    localparam logic [31:0] NPU_ID      = 32'h4e50_5531; // "NPU1"
    localparam logic [31:0] NPU_CAPS    = 32'h0008_0040; // 8 lanes, 64 elements
    localparam logic [1:0]  OP_DOT      = 2'd1;
    localparam logic [1:0]  OP_DOT_RELU = 2'd2;

    logic signed [7:0] activation [0:63];
    logic signed [7:0] weight     [0:63];
    logic signed [31:0] bias;
    logic signed [31:0] accumulator;
    logic signed [31:0] result_raw;
    logic signed [31:0] result_output;
    logic [6:0] length;
    logic [6:0] element_index;
    logic [1:0] active_opcode;
    logic [2:0] pipeline_phase;
    logic [31:0] cycle_count;
    logic [31:0] job_count;
    logic busy;
    logic done;
    logic error;

    logic signed [7:0]  operand_a [0:7];
    logic signed [7:0]  operand_w [0:7];
    logic signed [15:0] product   [0:7];
    logic signed [16:0] pair_sum  [0:3];
    logic signed [17:0] half_sum  [0:1];
    logic signed [18:0] block_sum;
    logic signed [32:0] completed_sum;
    integer lane;
    integer byte_index;

    always_comb begin
        block_sum = $signed(half_sum[0]) + $signed(half_sum[1]);
        completed_sum = $signed(accumulator) + $signed(block_sum);
    end

    always_comb begin
        avs_waitrequest = 1'b0;
        avs_readdata = 32'h0000_0000;
        if (avs_read) begin
            case (avs_address)
                6'd0: avs_readdata = NPU_ID;
                6'd1: avs_readdata = NPU_CAPS;
                6'd2: avs_readdata = {22'd0, active_opcode, 8'd0};
                6'd3: avs_readdata = {29'd0, error, done, busy};
                6'd4: avs_readdata = {25'd0, length};
                6'd5: avs_readdata = bias;
                6'd6: avs_readdata = result_raw;
                6'd7: avs_readdata = result_output;
                6'd8: avs_readdata = cycle_count;
                6'd9: avs_readdata = job_count;
                default: begin
                    if ((avs_address >= 6'd16) && (avs_address <= 6'd31)) begin
                        avs_readdata = {
                            activation[((avs_address - 16) * 4) + 3],
                            activation[((avs_address - 16) * 4) + 2],
                            activation[((avs_address - 16) * 4) + 1],
                            activation[((avs_address - 16) * 4) + 0]
                        };
                    end else if ((avs_address >= 6'd32) && (avs_address <= 6'd47)) begin
                        avs_readdata = {
                            weight[((avs_address - 32) * 4) + 3],
                            weight[((avs_address - 32) * 4) + 2],
                            weight[((avs_address - 32) * 4) + 1],
                            weight[((avs_address - 32) * 4) + 0]
                        };
                    end
                end
            endcase
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            bias          <= '0;
            accumulator   <= '0;
            result_raw    <= '0;
            result_output <= '0;
            length        <= 7'd64;
            element_index <= '0;
            active_opcode <= '0;
            pipeline_phase <= '0;
            cycle_count   <= '0;
            job_count     <= '0;
            busy          <= 1'b0;
            done          <= 1'b0;
            error         <= 1'b0;
            for (byte_index = 0; byte_index < 64; byte_index = byte_index + 1) begin
                activation[byte_index] <= '0;
                weight[byte_index]     <= '0;
            end
            for (byte_index = 0; byte_index < 8; byte_index = byte_index + 1) begin
                operand_a[byte_index] <= '0;
                operand_w[byte_index] <= '0;
                product[byte_index]   <= '0;
            end
            for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
                pair_sum[byte_index] <= '0;
            for (byte_index = 0; byte_index < 2; byte_index = byte_index + 1)
                half_sum[byte_index] <= '0;
        end else begin
            if (busy) begin
                cycle_count <= cycle_count + 1'b1;
                case (pipeline_phase)
                    3'd0: begin
                        for (lane = 0; lane < 8; lane = lane + 1) begin
                            if ((element_index + lane) < length) begin
                                operand_a[lane] <= activation[element_index + lane];
                                operand_w[lane] <= weight[element_index + lane];
                            end else begin
                                operand_a[lane] <= '0;
                                operand_w[lane] <= '0;
                            end
                        end
                        pipeline_phase <= 3'd1;
                    end
                    3'd1: begin
                        for (lane = 0; lane < 8; lane = lane + 1)
                            product[lane] <= $signed(operand_a[lane]) * $signed(operand_w[lane]);
                        pipeline_phase <= 3'd2;
                    end
                    3'd2: begin
                        pair_sum[0] <= $signed(product[0]) + $signed(product[1]);
                        pair_sum[1] <= $signed(product[2]) + $signed(product[3]);
                        pair_sum[2] <= $signed(product[4]) + $signed(product[5]);
                        pair_sum[3] <= $signed(product[6]) + $signed(product[7]);
                        pipeline_phase <= 3'd3;
                    end
                    3'd3: begin
                        half_sum[0] <= $signed(pair_sum[0]) + $signed(pair_sum[1]);
                        half_sum[1] <= $signed(pair_sum[2]) + $signed(pair_sum[3]);
                        pipeline_phase <= 3'd4;
                    end
                    default: begin
                        if ((element_index + 8) >= length) begin
                            result_raw <= completed_sum[31:0];
                            if (active_opcode == OP_DOT_RELU && completed_sum < 0)
                                result_output <= 32'sd0;
                            else
                                result_output <= completed_sum[31:0];
                            busy      <= 1'b0;
                            done      <= 1'b1;
                            job_count <= job_count + 1'b1;
                        end else begin
                            accumulator <= completed_sum[31:0];
                            element_index <= element_index + 7'd8;
                            pipeline_phase <= 3'd0;
                        end
                    end
                endcase
            end

            if (avs_write && !busy) begin
                if ((avs_address >= 6'd16) && (avs_address <= 6'd31)) begin
                    for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
                        if (avs_byteenable[byte_index])
                            activation[((avs_address - 16) * 4) + byte_index]
                                <= avs_writedata[(byte_index * 8) +: 8];
                end else if ((avs_address >= 6'd32) && (avs_address <= 6'd47)) begin
                    for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
                        if (avs_byteenable[byte_index])
                            weight[((avs_address - 32) * 4) + byte_index]
                                <= avs_writedata[(byte_index * 8) +: 8];
                end else begin
                    case (avs_address)
                        6'd2: begin
                            if (avs_writedata[1]) begin
                                done  <= 1'b0;
                                error <= 1'b0;
                            end
                            if (avs_writedata[0]) begin
                                done <= 1'b0;
                                if ((length == 0) || (length > 64)
                                        || ((avs_writedata[9:8] != OP_DOT)
                                        &&  (avs_writedata[9:8] != OP_DOT_RELU))) begin
                                    error <= 1'b1;
                                end else begin
                                    active_opcode <= avs_writedata[9:8];
                                    accumulator   <= bias;
                                    element_index <= 7'd0;
                                    pipeline_phase <= 3'd0;
                                    cycle_count   <= 32'd0;
                                    error         <= 1'b0;
                                    busy          <= 1'b1;
                                end
                            end
                        end
                        6'd4: if (avs_byteenable[0]) length <= avs_writedata[6:0];
                        6'd5: begin
                            for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
                                if (avs_byteenable[byte_index])
                                    bias[(byte_index * 8) +: 8]
                                        <= avs_writedata[(byte_index * 8) +: 8];
                        end
                        default: begin end
                    endcase
                end
            end
        end
    end
endmodule
