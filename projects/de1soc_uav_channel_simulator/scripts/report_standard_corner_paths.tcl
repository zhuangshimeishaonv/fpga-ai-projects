package require ::quartus::project
package require ::quartus::sta

set script_dir [file dirname [file normalize [info script]]]
set project_dir [file normalize [file join $script_dir .. hardware quartus]]
set report_file [file normalize [file join $script_dir .. verification \
    timing standard_corner_worst_200_paths.rpt]]
set accelerator_file [file normalize [file join $script_dir .. verification \
    timing standard_corner_accelerator_200_paths.rpt]]
set model_file [file normalize [file join $script_dir .. verification \
    timing standard_corner_model_200_paths.rpt]]
set hps_latch_file [file normalize [file join $script_dir .. verification \
    timing standard_corner_hps_latch_200_paths.rpt]]

cd $project_dir
project_open channel_simulator -revision channel_simulator
create_timing_netlist
read_sdc
update_timing_netlist

report_timing -setup -npaths 200 -detail full_path -file $report_file
set accelerator_clock [get_clocks {*channel_pll*}]
set model_clock [get_clocks {*h2f_user0_clk}]
report_timing -setup -from_clock $accelerator_clock \
    -to_clock $accelerator_clock -npaths 200 -detail full_path \
    -file $accelerator_file
report_timing -setup -from_clock $model_clock -to_clock $model_clock \
    -npaths 200 -detail full_path -file $model_file
report_timing -setup -to_clock $model_clock -npaths 200 -detail full_path \
    -file $hps_latch_file

delete_timing_netlist
project_close
puts "Wrote $report_file"
puts "Wrote $hps_latch_file"
