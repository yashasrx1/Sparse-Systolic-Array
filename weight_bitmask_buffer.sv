`timescale 1ns / 1ps

module weight_bitmask_buffer #(
    parameter int DEPTH = 2000
) (
    input  logic clk,
    input  logic rst_n,
    input  logic [11:0] addr,
    
    output logic eot_out,
    output logic [9:0] act_addr_out,
    output logic [3:0] bitmask_out,
    output logic signed [7:0] weight_out [0:3]
);

    // 48-Bit Word: [47] EOT | [46:36] Act Addr | [35:32] Bitmask | [31:0] Weights
    logic [47:0] mem [0:DEPTH-1];
    
    // --- THIS IS THE FIX: Load the hex file via absolute path ---
    initial begin
        $readmemh("C:/Vivado_MNIST/weights_fc1.hex", mem);
    end
    // ------------------------------------------------------------

    logic [47:0] read_data;

    assign read_data = mem[addr];

    assign eot_out       = read_data[47];
    assign act_addr_out  = read_data[45:36];
    assign bitmask_out   = read_data[35:32];
    
    assign weight_out[0] = $signed(read_data[31:24]);
    assign weight_out[1] = $signed(read_data[23:16]);
    assign weight_out[2] = $signed(read_data[15:8]);
    assign weight_out[3] = $signed(read_data[7:0]);

endmodule