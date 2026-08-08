package require ::quartus::project
package require ::quartus::sta

project_open gpu_bridge_gate
create_timing_netlist
read_sdc
update_timing_netlist

set gpu_clock "gpu_system_i|hps|fpga_interfaces|clocks_resets|h2f_user0_clk"
report_timing -setup -npaths 20 -detail full_path \
    -from_clock $gpu_clock -to_clock $gpu_clock \
    -file output_files/gpu_user0_setup_paths.rpt
report_timing -setup -npaths 50 -detail full_path \
    -to_clock $gpu_clock \
    -file output_files/gpu_user0_all_setup_paths.rpt

if {[llength [get_clocks {vga_pixel_clk}]]} {
    report_timing -setup -npaths 20 -detail full_path \
        -to_clock vga_pixel_clk \
        -file output_files/vga_output_setup_paths.rpt
    report_timing -hold -npaths 20 -detail full_path \
        -to_clock vga_pixel_clk \
        -file output_files/vga_output_hold_paths.rpt
}

delete_timing_netlist
project_close
