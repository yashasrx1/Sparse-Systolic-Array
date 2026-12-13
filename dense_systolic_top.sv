`timescale 1ns / 1ps
import network_weights_pkg::*;

// -------------------------------------------------------------------------
// 1. Unconditional Dense Processing Element (Zero-Padded to Force DSP48E1)
// -------------------------------------------------------------------------
(* use_dsp = "yes" *) module dense_pe #(
    parameter int ACT_WIDTH    = 8,
    parameter int WEIGHT_WIDTH = 8,
    parameter int ACC_WIDTH    = 32
)(
    input  logic clk,
    input  logic rst_n,
    input  logic clear_acc,
    input  logic pe_enable,
    input  logic signed [ACT_WIDTH-1:0]    act_in,
    input  logic                           act_valid_in,
    input  logic signed [WEIGHT_WIDTH-1:0] weight_in,
    output logic signed [ACT_WIDTH-1:0]    act_out,
    output logic                           act_valid_out,
    output logic signed [ACC_WIDTH-1:0]    acc_out
);
    // 18-bit zero padding forces 1 DSP48E1 per PE (16 DSPs across 4x4 grid)
    (* keep = "true" *) logic signed [17:0] act_padded;
    (* keep = "true" *) logic signed [17:0] weight_padded;
    (* use_dsp = "yes" *) logic signed [35:0] prod_padded;
    logic signed [15:0] exact_prod;

    assign act_padded    = {act_in, 10'd0};
    assign weight_padded = {weight_in, 10'd0};
    assign prod_padded   = act_padded * weight_padded;
    assign exact_prod    = prod_padded[35:20];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            act_out       <= '0;
            act_valid_out <= 1'b0;
            acc_out       <= '0;
        end else begin
            if (clear_acc) begin
                act_out       <= '0;
                act_valid_out <= 1'b0;
                acc_out       <= '0;
            end else if (pe_enable) begin
                act_out       <= act_in;
                act_valid_out <= act_valid_in;
                if (act_valid_in) begin
                    acc_out <= acc_out + {{16{exact_prod[15]}}, exact_prod};
                end
            end
        end
    end
endmodule

// -------------------------------------------------------------------------
// 2. Dense Systolic Array Top Module (32 DSP48E1 + 4 RAMB36E1)
// -------------------------------------------------------------------------
module dense_systolic_top (
    input  logic clk,
    input  logic rst_n,
    input  logic start_pulse,
    output logic m_axis_results_tvalid,
    output logic [3:0] predicted_digit,
    output logic accel_done
);

    typedef enum logic [3:0] {
        INIT_UNPACK,
        IDLE,
        CLEAR_TILE,
        STREAM_TILE,
        DRAIN_TILE,
        SAVE_FC1_TILE,
        RUN_FC2,
        FC2_SETTLE,
        DONE
    } state_t;

    state_t state;

    // Control signals
    logic        clear_acc;
    logic        pe_enable;
    logic        act_valid_stream;
    logic        act_valid_stream_d1;
    logic        fc2_enable;
    logic [1:0]  tile_idx;
    logic [9:0]  pixel_addr;
    logic [3:0]  drain_cnt;
    logic [3:0]  fc2_neuron_idx;

    // Unpacker signals (runs once after reset so dense weights match sparse 1:1)
    logic [11:0] unpack_addr;
    logic        unpack_phase;
    logic [1:0]  unpack_tile;

    logic        eot_wire;
    logic [9:0]  act_addr_wire;
    logic [3:0]  bitmask_out;
    logic signed [7:0] weights_out [0:3];

    weight_bitmask_buffer #(.DEPTH(2000)) weight_buf (
        .clk          (clk),
        .rst_n        (rst_n),
        .addr         ((state == INIT_UNPACK) ? unpack_addr : 12'd0),
        .eot_out      (eot_wire),
        .act_addr_out (act_addr_wire),
        .bitmask_out  (bitmask_out),
        .weight_out   (weights_out)
    );

    // 4 Independent Single-Port Block RAMs (1 per row, 4 tiles x 1024 depth)
    logic [11:0] bram_waddr;
    logic [11:0] bram_raddr;
    logic [3:0]  bram_we;
    logic signed [7:0] dense_weights_out [0:3];

    assign bram_waddr = {unpack_tile, act_addr_wire};
    assign bram_raddr = {tile_idx, pixel_addr};

    generate
        for (genvar k = 0; k < 4; k++) begin : gen_weight_bram
            (* ram_style = "block" *) logic signed [7:0] row_weight_bram [0:4095];

            initial begin
                for (int idx = 0; idx < 4096; idx++) begin
                    row_weight_bram[idx] = 8'sd0;
                end
            end

            assign bram_we[k] = (state == INIT_UNPACK) && unpack_phase &&
                                bitmask_out[k] && (act_addr_wire < 10'd784);

            always_ff @(posedge clk) begin
                if (bram_we[k]) begin
                    row_weight_bram[bram_waddr] <= weights_out[k];
                end
                dense_weights_out[k] <= row_weight_bram[bram_raddr];
            end
        end
    endgenerate

    // Input activation LUTRAM (reads all 784 pixels sequentially in dense mode)
    logic signed [7:0] raw_act_data;
    logic signed [7:0] raw_act_data_d1;

    lutram_stream_queue #(.DATA_WIDTH(8), .DEPTH(784)) act_queue (
        .clk        (clk),
        .write_en   (1'b0),
        .write_addr (10'd0),
        .write_data (8'sd0),
        .read_addr  (pixel_addr),
        .read_data  (raw_act_data)
    );

    // 1-cycle pipeline delay on activation & valid to match 1-cycle BRAM read latency
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            raw_act_data_d1     <= 8'sd0;
            act_valid_stream_d1 <= 1'b0;
        end else begin
            raw_act_data_d1     <= raw_act_data;
            act_valid_stream_d1 <= act_valid_stream;
        end
    end

    // Skew buffers for activations and weights only (bitmask skew removed)
    logic signed [7:0] skewed_act    [0:3];
    logic signed [7:0] skewed_weight [0:3];
    logic              skewed_valid  [0:3];

    generate
        for (genvar i = 0; i < 4; i++) begin : gen_skew
            srl_skew_buffer #(.DATA_WIDTH(8), .SKEW_DEPTH(i)) act_skew_inst (
                .clk       (clk),
                .rst_n     (rst_n),
                .data_in   (raw_act_data_d1),
                .valid_in  (act_valid_stream_d1),
                .data_out  (skewed_act[i]),
                .valid_out (skewed_valid[i])
            );
            srl_skew_buffer #(.DATA_WIDTH(8), .SKEW_DEPTH(i)) weight_skew_inst (
                .clk       (clk),
                .rst_n     (rst_n),
                .data_in   (dense_weights_out[i]),
                .valid_in  (act_valid_stream_d1),
                .data_out  (skewed_weight[i]),
                .valid_out ()
            );
        end
    endgenerate

    // 4x4 Dense Systolic Array Grid (16x DSP48E1)
    logic signed [7:0]  pe_act_wire   [0:3][0:4];
    logic               pe_valid_wire [0:3][0:4];
    (* dont_touch = "true" *) logic signed [31:0] pe_acc_wire [0:3][0:3];

    generate
        for (genvar j = 0; j < 4; j++) begin : gen_input_conn
            assign pe_act_wire[j][0]   = skewed_act[j];
            assign pe_valid_wire[j][0] = skewed_valid[j];
        end
    endgenerate

    generate
        for (genvar r = 0; r < 4; r++) begin : gen_row
            for (genvar c = 0; c < 4; c++) begin : gen_col
                dense_pe #(.ACT_WIDTH(8), .WEIGHT_WIDTH(8), .ACC_WIDTH(32)) pe_inst (
                    .clk           (clk),
                    .rst_n         (rst_n),
                    .clear_acc     (clear_acc),
                    .pe_enable     (pe_enable),
                    .act_in        (pe_act_wire[r][c]),
                    .act_valid_in  (pe_valid_wire[r][c]),
                    .weight_in     (skewed_weight[r]),
                    .act_out       (pe_act_wire[r][c+1]),
                    .act_valid_out (pe_valid_wire[r][c+1]),
                    .acc_out       (pe_acc_wire[r][c])
                );
            end
        end
    endgenerate

    // FC1 Hidden Layer Buffer (16 neurons, identical quantization to sparse top)
    logic [7:0] fc1_act_ram [0:15];

    // Main Dense Control FSM & Weight Unpacker
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state                 <= INIT_UNPACK;
            unpack_addr           <= 12'd0;
            unpack_phase          <= 1'b0;
            unpack_tile           <= 2'd0;
            clear_acc             <= 1'b1;
            pe_enable             <= 1'b0;
            act_valid_stream      <= 1'b0;
            fc2_enable            <= 1'b0;
            tile_idx              <= 2'd0;
            pixel_addr            <= 10'd0;
            drain_cnt             <= 4'd0;
            fc2_neuron_idx        <= 4'd0;
            m_axis_results_tvalid <= 1'b0;
            accel_done            <= 1'b0;
            for (int n = 0; n < 16; n++) fc1_act_ram[n] <= 8'd0;
        end else begin
            case (state)
                // Step 1: Unpack compressed buffer into dense BRAMs (2 cycles/entry)
                INIT_UNPACK: begin
                    if (!unpack_phase) begin
                        unpack_phase <= 1'b1;
                    end else begin
                        unpack_phase <= 1'b0;
                        if (eot_wire) begin
                            if (unpack_tile == 2'd3) begin
                                state <= IDLE;
                            end else begin
                                unpack_tile <= unpack_tile + 2'd1;
                                unpack_addr <= unpack_addr + 12'd1;
                            end
                        end else if (unpack_addr == 12'd1999) begin
                            state <= IDLE;
                        end else begin
                            unpack_addr <= unpack_addr + 12'd1;
                        end
                    end
                end

                // Step 2: Wait for start_pulse
                IDLE: begin
                    clear_acc             <= 1'b1;
                    pe_enable             <= 1'b0;
                    act_valid_stream      <= 1'b0;
                    fc2_enable            <= 1'b0;
                    m_axis_results_tvalid <= 1'b0;
                    accel_done            <= 1'b0;
                    tile_idx              <= 2'd0;
                    pixel_addr            <= 10'd0;
                    if (start_pulse) begin
                        state <= CLEAR_TILE;
                    end
                end

                // Step 3: Reset PE accumulators before each 4-neuron tile
                CLEAR_TILE: begin
                    clear_acc        <= 1'b1;
                    pe_enable        <= 1'b0;
                    act_valid_stream <= 1'b0;
                    pixel_addr       <= 10'd0;
                    drain_cnt        <= 4'd0;
                    state            <= STREAM_TILE;
                end

                // Step 4: Stream ALL 784 pixels unconditionally (no zero skipping)
                STREAM_TILE: begin
                    clear_acc        <= 1'b0;
                    pe_enable        <= 1'b1;
                    act_valid_stream <= 1'b1;
                    if (pixel_addr == 10'd783) begin
                        state <= DRAIN_TILE;
                    end else begin
                        pixel_addr <= pixel_addr + 10'd1;
                    end
                end

                // Step 5: Flush BRAM pipeline stage + skewed systolic pipeline stages
                DRAIN_TILE: begin
                    clear_acc        <= 1'b0;
                    pe_enable        <= 1'b1;
                    act_valid_stream <= 1'b0;
                    if (drain_cnt == 4'd8) begin
                        state <= SAVE_FC1_TILE;
                    end else begin
                        drain_cnt <= drain_cnt + 4'd1;
                    end
                end

                // Step 6: Apply bias, ReLU, >>> 7 shift, and clamp to 127
                SAVE_FC1_TILE: begin
                    pe_enable <= 1'b0;
                    for (int k = 0; k < 4; k++) begin
                        automatic logic signed [31:0] raw_sum, relu_val, shifted_val;
                        raw_sum     = pe_acc_wire[k][0] + bias_fc1[{tile_idx, k[1:0]}];
                        relu_val    = (raw_sum < 32'sd0) ? 32'sd0 : raw_sum;
                        shifted_val = relu_val >>> 7;
                        fc1_act_ram[{tile_idx, k[1:0]}] <= (shifted_val > 32'sd127) ? 8'd127 : shifted_val[7:0];
                    end

                    if (tile_idx == 2'd3) begin
                        fc2_neuron_idx <= 4'd0;
                        state          <= RUN_FC2;
                    end else begin
                        tile_idx <= tile_idx + 2'd1;
                        state    <= CLEAR_TILE;
                    end
                end

                // Step 7: Evaluate all 10 FC2 output neurons
                RUN_FC2: begin
                    fc2_enable <= 1'b1;
                    if (fc2_neuron_idx == 4'd9) begin
                        state <= FC2_SETTLE;
                    end else begin
                        fc2_neuron_idx <= fc2_neuron_idx + 4'd1;
                    end
                end

                // Step 8: Allow final logit (digit 9) to register in argmax_classifier
                FC2_SETTLE: begin
                    fc2_enable <= 1'b0;
                    state      <= DONE;
                end

                // Step 9: Latch completion and valid output
                DONE: begin
                    m_axis_results_tvalid <= 1'b1;
                    accel_done            <= 1'b1;
                end
            endcase
        end
    end

    // ---------------------------------------------------------------------
    // FC2 Fully-Connected Logit Calculation (Zero-Padded to Force 16x DSP48E1)
    // 16 DSPs (4x4 PEs) + 16 DSPs (FC2) = 32 DSPs total, matching sparse 1:1
    // ---------------------------------------------------------------------
    (* keep = "true" *) logic signed [17:0] fc2_act_padded  [0:15];
    (* keep = "true" *) logic signed [17:0] fc2_wt_padded   [0:15];
    (* use_dsp = "yes" *) logic signed [35:0] fc2_prod_padded [0:15];

    generate
        for (genvar m = 0; m < 16; m++) begin : gen_fc2_dsp
            assign fc2_act_padded[m]  = {$signed(fc1_act_ram[m]), 10'd0};
            assign fc2_wt_padded[m]   = {$signed(weights_fc2[{fc2_neuron_idx, m[3:0]}]), 10'd0};
            assign fc2_prod_padded[m] = fc2_act_padded[m] * fc2_wt_padded[m];
        end
    endgenerate

    logic signed [31:0] fc2_logit_calc;

    always_comb begin
        fc2_logit_calc = bias_fc2[fc2_neuron_idx];
        for (int m = 0; m < 16; m++) begin
            automatic logic signed [15:0] fc2_exact_prod;
            fc2_exact_prod = fc2_prod_padded[m][35:20];
            fc2_logit_calc = fc2_logit_calc + {{16{fc2_exact_prod[15]}}, fc2_exact_prod};
        end
    end

    argmax_classifier argmax_inst (
        .clk             (clk),
        .rst_n           (rst_n),
        .start_eval      (fc2_enable),
        .logit_in        (fc2_logit_calc),
        .logit_idx       (fc2_neuron_idx),
        .predicted_digit (predicted_digit)
    );

endmodule