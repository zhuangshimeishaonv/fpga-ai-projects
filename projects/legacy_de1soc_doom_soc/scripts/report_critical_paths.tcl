package require ::quartus::project
package require ::quartus::sta

set build_dir [lindex $argv 0]
set report_file [lindex $argv 1]
cd $build_dir
project_open de1soc_doom -revision de1soc_doom
create_timing_netlist
read_sdc
update_timing_netlist
report_timing -setup -from_clock board_clk_50 -to_clock board_clk_50 \
    -npaths 20 -detail full_path -file $report_file
delete_timing_netlist
project_close
