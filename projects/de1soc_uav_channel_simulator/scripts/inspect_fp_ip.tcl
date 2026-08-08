package require -exact qsys 25.1
create_system fp_ip_probe
set_project_property DEVICE_FAMILY "Cyclone V"
set_project_property DEVICE 5CSEMA5F31C6
add_instance fp_add altera_fp_functions 25.1
set_instance_parameter_value fp_add FUNCTION_FAMILY ARITH
set_instance_parameter_value fp_add ARITH_function ADD
set_instance_parameter_value fp_add fp_format single
set_instance_parameter_value fp_add frequency_target 200
set_instance_parameter_value fp_add performance_goal frequency
set_instance_parameter_value fp_add faithful_rounding false
set_instance_parameter_value fp_add gen_enable true
puts "PARAMETERS=[get_instance_parameters fp_add]"
foreach parameter [get_instance_parameters fp_add] {
    puts "PARAM $parameter=[get_instance_parameter_value fp_add $parameter]"
}
puts "INTERFACES=[get_instance_interfaces fp_add]"
foreach interface [get_instance_interfaces fp_add] {
    puts "IF $interface PORTS=[get_instance_interface_ports fp_add $interface] CLOCK=[get_instance_interface_parameter_value fp_add $interface associatedClock] RESET=[get_instance_interface_parameter_value fp_add $interface associatedReset]"
}
validate_system
