`timescale 1ns / 1ps

module fpga_top_wrapper (
    input  logic clk,                   // 125 MHz physical clock
    input  logic rst_n,                 // Physical BTN0 (0 when untouched, 1 when pressed)
    input  logic start_pulse,           // Physical BTN1 (0 when untouched, 1 when pressed)
    output logic m_axis_results_tvalid, 
    output logic [3:0] predicted_digit, 
    output logic accel_done             
);

    // ------------------------------------------------------------------------
    // FIX: Invert the physical button to match your Active-Low design
    // PYNQ BTN0 is 0 when untouched -> internal_rst_n becomes 1 (System runs normally)
    // PYNQ BTN0 is 1 when pressed   -> internal_rst_n becomes 0 (System resets)
    // ------------------------------------------------------------------------
    logic internal_rst_n;
    assign internal_rst_n = ~rst_n; 

    // ------------------------------------------------------------------------
    // RTL Clock Divider: 125 MHz -> 25 MHz (Divide-by-5)
    // ------------------------------------------------------------------------
    logic [2:0] clk_cnt = 3'd0;
    logic       clk_25mhz_reg = 1'b0;
    logic       clk_25mhz;

    // Use the inverted reset here!
    always_ff @(posedge clk or negedge internal_rst_n) begin
        if (!internal_rst_n) begin
            clk_cnt       <= 3'd0;
            clk_25mhz_reg <= 1'b0;
        end else begin
            if (clk_cnt == 3'd4) begin
                clk_cnt       <= 3'd0;
                clk_25mhz_reg <= 1'b1;
            end else begin
                clk_cnt <= clk_cnt + 1'b1;
                if (clk_cnt == 3'd1) begin
                    clk_25mhz_reg <= 1'b0;
                end
            end
        end
    end

    // Route the generated clock onto the dedicated FPGA global clock tree
    BUFG bufg_inst (
        .I (clk_25mhz_reg),
        .O (clk_25mhz)
    );

    // ------------------------------------------------------------------------
    // Instantiate your Sparse Systolic Array Core
    // ------------------------------------------------------------------------
    sparse_systolic_top_opt dut (
        .clk                   (clk_25mhz),            
        .rst_n                 (internal_rst_n),       // Feed the inverted reset here!
        .start_pulse           (start_pulse),
        .m_axis_results_tvalid (m_axis_results_tvalid),
        .predicted_digit       (predicted_digit),
        .accel_done            (accel_done)
    );

endmodule