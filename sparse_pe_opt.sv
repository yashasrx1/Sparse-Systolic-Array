`timescale 1ns / 1ps

   (* dont_touch = "true", use_dsp = "yes" *)module sparse_pe_opt #(
    parameter int ACT_WIDTH    = 8,
    parameter int WEIGHT_WIDTH = 8,
    parameter int ACC_WIDTH    = 32
) (
    input  logic clk,
    input  logic rst_n,
    
    input  logic clear_acc,
    input  logic pe_enable,
    
    input  logic signed [ACT_WIDTH-1:0]    act_in,
    input  logic                            act_valid_in,
    input  logic signed [WEIGHT_WIDTH-1:0] weight_in,
    input  logic                            bitmask_bit,
    
    output logic signed [ACT_WIDTH-1:0]    act_out,
    output logic                            act_valid_out,
    output logic signed [ACC_WIDTH-1:0]    acc_out
);

    logic compute_valid;
    assign compute_valid = pe_enable & act_valid_in & bitmask_bit & (act_in != 8'sd0);

    // =========================================================================
    // THE VIVADO HEURISTIC OVERRIDE ("The 16-Bit Cheat Code")
    // Sign-extending to 16x16 forces Vivado's size threshold, guaranteeing 
    // the synthesizer maps this directly to the physical DSP48E1 macro.
    // =========================================================================
    logic signed [15:0] act_pad;
    logic signed [15:0] wgt_pad;
    (* use_dsp = "yes" *) logic signed [31:0] mult_wire;
    
    assign act_pad   = 16'($signed(act_in));
    assign wgt_pad   = 16'($signed(weight_in));
    assign mult_wire = act_pad * wgt_pad;

    logic signed [15:0] mult_reg;
    logic mult_valid_reg;
    logic clear_acc_q;

    // =========================================================================
    // DSP48 'MREG' Pipeline Stage (Strictly Synchronous)
    // =========================================================================
    always_ff @(posedge clk) begin
        clear_acc_q    <= clear_acc;
        mult_valid_reg <= compute_valid;
        
        if (compute_valid) begin
            mult_reg <= mult_wire[15:0]; // Slice the padded math back down to 16-bits
        end
    end

    // =========================================================================
    // DSP48 'PREG' / Accumulator Stage
    // =========================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_out <= '0;
        end else if (clear_acc_q) begin
            acc_out <= mult_valid_reg ? 32'(signed'(mult_reg)) : '0;
        end else if (mult_valid_reg) begin
            acc_out <= acc_out + 32'(signed'(mult_reg));
        end
    end

    // =========================================================================
    // Systolic Forwarding
    // =========================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            act_out       <= '0;
            act_valid_out <= 1'b0;
        end else if (pe_enable) begin
            act_out       <= act_in;
            act_valid_out <= act_valid_in;
        end else begin
            act_valid_out <= 1'b0;
        end
    end

endmodule