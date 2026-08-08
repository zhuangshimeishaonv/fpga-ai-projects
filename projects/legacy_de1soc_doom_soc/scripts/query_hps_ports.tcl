# Read-only Platform Designer inventory helper.
# Invoke with qsys-script --package-version=<version> --system-file=<qsys> \
#   --script=scripts/query_hps_ports.tcl

set hps_instance hps_0
set parameter_names {
    F2H_SDRAM0_CLOCK_FREQ
    F2H_SDRAM1_CLOCK_FREQ
    F2SDRAM_Type
    F2SDRAM_Width
    F2SDRAM_CMD_PORT_USED
    F2SDRAM_RD_PORT_USED
    F2SDRAM_WR_PORT_USED
    F2SDRAM_RST_PORT_USED
}

puts "DOOMGPU_HPS_PARAMETER_BEGIN"
puts [format "PARAMETER_COMMANDS {%s}" [lsort [info commands *parameter*]]]
foreach parameter_name $parameter_names {
    set parameter_value [get_instance_parameter_value $hps_instance $parameter_name]
    puts [format "PARAMETER name=%s value={%s}" \
        $parameter_name $parameter_value]
    foreach property_name {
        TYPE DISPLAY_NAME DESCRIPTION ALLOWED_RANGES VISIBLE ENABLED DERIVED
        SYSTEM_INFO_TYPE
    } {
        if {![catch {
            get_instance_parameter_property \
                $hps_instance $parameter_name $property_name
        } property_value]} {
            puts [format "PARAMETER_PROPERTY name=%s property=%s value={%s}" \
                $parameter_name $property_name $property_value]
        }
    }
}
puts "DOOMGPU_HPS_PARAMETER_END"

puts "DOOMGPU_HPS_INTERFACE_BEGIN"
foreach interface_name [lsort [get_instance_interfaces $hps_instance]] {
    puts [format "INTERFACE name=%s" $interface_name]
}
puts "DOOMGPU_HPS_INTERFACE_END"
