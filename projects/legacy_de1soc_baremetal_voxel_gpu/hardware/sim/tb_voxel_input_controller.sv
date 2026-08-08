`timescale 1ns/1ps
module tb_voxel_input_controller;
    logic clk = 0, reset_n = 0;
    logic [3:0] buttons_n = 4'hf;
    logic [31:0] input_state;
    logic [7:0] last_scan_code;
    logic [15:0] event_count, error_count;
    always #5 clk = ~clk;

    voxel_input_controller #(.DEBOUNCE_BITS(3)) dut (.*);

    task set_key(input integer index, input logic pressed);
        begin
            buttons_n[index] = !pressed;
            repeat (12) @(posedge clk);
            if (input_state[index] != pressed)
                $fatal(1, "KEY%0d state mismatch", index);
        end
    endtask

    initial begin
        #50; reset_n = 1; #100;
        set_key(0, 1);
        set_key(1, 1);
        if (!input_state[4]) $fatal(1, "fire chord");
        set_key(0, 0);
        set_key(1, 0);
        set_key(2, 1);
        set_key(3, 1);
        if (!input_state[5]) $fatal(1, "use chord");
        set_key(2, 0);
        set_key(3, 0);
        if (last_scan_code != 8'h83) $fatal(1, "last event");
        if (event_count != 8 || error_count != 0) $fatal(1, "counters");
        if (input_state[31:6] != 0) $fatal(1, "reserved input bits");
        $display("VOXEL_INPUT_CONTROLLER_SIM_PASS events=%0d buttons=4 chords=2",
                 event_count);
        $finish;
    end
endmodule
