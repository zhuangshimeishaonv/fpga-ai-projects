package require -exact qsys 25.1
create_system model_pipeline_probe
set_project_property DEVICE_FAMILY "Cyclone V"
set_project_property DEVICE 5CSEMA5F31C6
add_instance model_pipeline channel_model_pipeline 1.6
puts "INTERFACES=[get_instance_interfaces model_pipeline]"
foreach interface [get_instance_interfaces model_pipeline] {
    if {[catch {get_instance_interface_parameter_value model_pipeline $interface associatedReset} value]} {
        set value "<none>"
    }
    puts "IF $interface RESET=$value"
}
validate_system
