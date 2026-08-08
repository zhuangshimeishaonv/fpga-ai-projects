package require ::quartus::project
package require ::quartus::sta

set script_dir [file dirname [file normalize [info script]]]
set project_dir [file normalize [file join $script_dir .. hardware quartus]]
cd $project_dir
project_open channel_simulator -revision channel_simulator
create_timing_netlist
foreach condition [get_available_operating_conditions] {
    puts "OPERATING_CONDITION=$condition"
}
delete_timing_netlist
project_close
