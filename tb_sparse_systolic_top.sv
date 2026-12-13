`timescale 1ns / 1ps

module tb_fpga_top_wrapper;

    // 125 MHz PYNQ-Z2 onboard clock (8 ns period)
    localparam time BOARD_CLK_PERIOD = 8;

    // Exact ports of fpga_top_wrapper
    logic       clk;
    logic       rst_n;
    logic       start_pulse;
    logic       m_axis_results_tvalid;
    logic [3:0] predicted_digit;
    logic       accel_done;
    logic       kill_blue_light;

    // Cycle & timing measurement variables
    int unsigned board_cycles;
    bit          measuring;
    realtime     t_start;
    realtime     t_end;
    realtime     latency_ns;
    real         latency_us;
    real         throughput_fps;
    int unsigned core_cycles_25mhz;

    // Instantiate fpga_top_wrapper
    fpga_top_wrapper dut (
        .clk                   (clk),
        .rst_n                 (rst_n),
        .start_pulse           (start_pulse),
        .m_axis_results_tvalid (m_axis_results_tvalid),
        .predicted_digit       (predicted_digit),
        .accel_done            (accel_done),
        .kill_blue_light       (kill_blue_light)
    );

    // 125 MHz Board Clock Generator
    initial begin
        clk = 1'b0;
        forever #(BOARD_CLK_PERIOD / 2) clk = ~clk;
    end

    // Active Inference Cycle Counter (measures strictly from start_pulse to accel_done)
    always_ff @(posedge clk) begin
        if (rst_n) begin
            board_cycles <= 0;
            measuring    <= 1'b0;
        end else begin
            if (start_pulse && !measuring) begin
                board_cycles <= 1;
                measuring    <= 1'b1;
            end else if (measuring) begin
                if (accel_done) begin
                    measuring <= 1'b0;
                end else begin
                    board_cycles <= board_cycles + 1;
                end
            end
        end
    end

    // Main Stimulus & Metrics Reporting Sequence
    initial begin
        // 1. Assert active-high board button reset (wrapper inverts to ~rst_n)
        rst_n       = 1'b1;
        start_pulse = 1'b0;
        #200;

        // 2. Release reset and wait 175 us so dense INIT_UNPACK finishes
        rst_n = 1'b0;
        #175000;

        // 3. Assert start_pulse for 40 ns (1 full 25 MHz core cycle)
        @(posedge clk);
        t_start     = $realtime;
        start_pulse <= 1'b1;
        #40;
        @(posedge clk);
        start_pulse <= 1'b0;

        // 4. Wait for inference completion with safety timeout (500 us)
        fork
            begin
                wait (accel_done === 1'b1 && m_axis_results_tvalid === 1'b1);
                t_end = $realtime;
            end
            begin
                #500000;
                $fatal(1, "[%0t ns] ERROR: Timed out waiting for accel_done!", $time);
            end
        join_any
        disable fork;

        // 5. Compute latency, core cycles, and throughput
        latency_ns        = t_end - t_start;
        latency_us        = latency_ns / 1000.0;
        core_cycles_25mhz = int'(latency_ns / 40.0);
        throughput_fps    = (latency_ns > 0.0) ? (1_000_000_000.0 / latency_ns) : 0.0;

        #200;

        // 6. Print Final Performance Report
        $display("==========================================================");
        $display(" ACCELERATOR INFERENCE PERFORMANCE REPORT");
        $display("----------------------------------------------------------");
        $display(" Predicted Digit          : %0d", predicted_digit);
        $display(" Valid / Done Flags       : tvalid=%0b | done=%0b", m_axis_results_tvalid, accel_done);
        $display(" Core Clock Cycles (25MHz): %0d cycles", core_cycles_25mhz);
        $display(" Board Cycles (125MHz)    : %0d cycles", board_cycles);
        $display(" Inference Latency        : %0.2f ns (%0.3f us)", latency_ns, latency_us);
        $display(" Throughput               : %0.1f inferences/sec (FPS)", throughput_fps);
        $display(" Total Simulation Time    : %0.2f ns", $realtime);
        $display("==========================================================");

        $finish;
    end

endmodule