set_module_property NAME channel_clock_doubler
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "100-to-200 MHz channel PLL"
set_module_property DESCRIPTION "Cyclone V PLL for the performance channel domain"
set_module_property GROUP "DE1-SoC UAV channel simulator"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_fileset synth QUARTUS_SYNTH add_files
set_fileset_property synth TOP_LEVEL channel_clock_doubler
proc add_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    add_fileset_file channel_clock_doubler.sv SYSTEM_VERILOG \
        PATH [file join $module_dir channel_clock_doubler.sv] TOP_LEVEL_FILE
}

add_interface clock_in clock end
set_interface_property clock_in clockRate 100000000
add_interface_port clock_in inclk clk Input 1

add_interface clock_out clock start
set_interface_property clock_out associatedDirectClock clock_in
set_interface_property clock_out clockRate 200000000
add_interface_port clock_out outclk clk Output 1

add_interface locked conduit end
add_interface_port locked locked export Output 1
