`timescale 1ns / 1ps

module srl_skew_buffer #(
    parameter int DATA_WIDTH = 8,
    parameter int SKEW_DEPTH = 0
) (
    input  logic clk,
    input  logic rst_n,
    
    input  logic [DATA_WIDTH-1:0] data_in,
    input  logic                  valid_in,
    
    output logic [DATA_WIDTH-1:0] data_out,
    output logic                  valid_out
);

    generate
        if (SKEW_DEPTH == 0) begin : gen_passthrough
            assign data_out  = data_in;
            assign valid_out = valid_in;
        end else begin : gen_shift_reg
            logic [DATA_WIDTH-1:0] shift_reg [0:SKEW_DEPTH-1];
            logic                  valid_pipeline [0:SKEW_DEPTH-1];

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    for (int i = 0; i < SKEW_DEPTH; i++) begin
                        shift_reg[i]      <= '0;
                        valid_pipeline[i] <= 1'b0;
                    end
                end else begin
                    shift_reg[0]      <= data_in;
                    valid_pipeline[0] <= valid_in;
                    for (int i = 1; i < SKEW_DEPTH; i++) begin
                        shift_reg[i]      <= shift_reg[i-1];
                        valid_pipeline[i] <= valid_pipeline[i-1];
                    end
                end
            end
            assign data_out  = shift_reg[SKEW_DEPTH-1];
            assign valid_out = valid_pipeline[SKEW_DEPTH-1];
        end
    endgenerate
endmodule