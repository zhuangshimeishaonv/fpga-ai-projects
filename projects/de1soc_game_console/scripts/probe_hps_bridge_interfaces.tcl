package require -exact qsys 25.1

create_system hps_bridge_probe
set_project_property DEVICE_FAMILY "Cyclone V"
set_project_property DEVICE 5CSEMA5F31C6
add_instance hps altera_hps 25.1

puts "=== HPS interfaces before bridge enable ==="
foreach iface [lsort [get_instance_interfaces hps]] {
    puts $iface
}

set_instance_parameter_value hps LWH2F_Enable true
set_instance_parameter_value hps S2F_Width 0
set_instance_parameter_value hps F2S_Width 0
set_instance_parameter_value hps F2SDRAM_Type {{Avalon-MM Bidirectional}}
set_instance_parameter_value hps F2SDRAM_Width 128
set_instance_parameter_value hps S2FCLK_USER0CLK_Enable true

puts "=== HPS interfaces after bridge enable ==="
foreach iface [lsort [get_instance_interfaces hps]] {
    set class_name [get_instance_interface_property hps $iface CLASS_NAME]
    set enabled [get_instance_interface_property hps $iface ENABLED]
    puts [format "%-28s class=%-20s enabled=%s" \
        $iface $class_name $enabled]
}
