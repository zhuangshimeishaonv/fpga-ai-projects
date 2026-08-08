package require ::quartus::project
package require ::quartus::sta

project_open gpu_bridge_gate
create_timing_netlist
read_sdc
update_timing_netlist

set gpu_clock "gpu_system_i|hps|fpga_interfaces|clocks_resets|h2f_user0_clk"
foreach_in_collection op [get_available_operating_conditions] {
    set_operating_conditions $op
    update_timing_netlist
    set model [string tolower [get_operating_conditions_info $op -model]]
    set voltage [get_operating_conditions_info $op -voltage]
    set temperature [get_operating_conditions_info $op -temperature]
    set corner "${model}_${voltage}mv_${temperature}c"

    report_timing -setup -npaths 200 -detail full_path \
        -to_clock $gpu_clock \
        -file "output_files/gpu_${corner}_setup_200.rpt"
    report_timing -hold -npaths 200 -detail full_path \
        -to_clock $gpu_clock \
        -file "output_files/gpu_${corner}_hold_200.rpt"

    if {[llength [get_clocks {vga_pixel_clk}]]} {
        report_timing -setup -npaths 20 -detail full_path \
            -to_clock vga_pixel_clk \
            -file "output_files/vga_${corner}_setup_20.rpt"
        report_timing -hold -npaths 20 -detail full_path \
            -to_clock vga_pixel_clk \
            -file "output_files/vga_${corner}_hold_20.rpt"
    }
}

delete_timing_netlist
project_close
