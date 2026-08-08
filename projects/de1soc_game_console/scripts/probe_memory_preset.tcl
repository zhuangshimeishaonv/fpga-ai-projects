package require -exact qsys 25.1

create_system preset_probe
set_project_property DEVICE_FAMILY "Cyclone V"
set_project_property DEVICE 5CSEMA5F31C6
add_instance hps altera_hps 25.1

set_instance_parameter_value hps MEM_TYPE DDR3
set_instance_parameter_value hps MEM_VENDOR Micron
set_instance_parameter_value hps MEM_FORMAT DISCRETE
set_instance_parameter_value hps MEM_DQ_WIDTH 32
set_instance_parameter_value hps MEM_DQ_PER_DQS 8
set_instance_parameter_value hps MEM_ROW_ADDR_WIDTH 15
set_instance_parameter_value hps MEM_COL_ADDR_WIDTH 10
set_instance_parameter_value hps MEM_BANKADDR_WIDTH 3

foreach parameter {
    MEM_VENDOR MEM_DEVICE MEM_FORMAT MEM_DQ_WIDTH MEM_DQ_PER_DQS
    MEM_ROW_ADDR_WIDTH MEM_COL_ADDR_WIDTH MEM_BANKADDR_WIDTH
    MEM_IF_DQ_WIDTH MEM_IF_DQS_WIDTH MEM_IF_ROW_ADDR_WIDTH
    MEM_IF_COL_ADDR_WIDTH MEM_IF_BANKADDR_WIDTH
} {
    puts "$parameter=[get_instance_parameter_value hps $parameter]"
}

save_system [file join [pwd] hardware hps_ddr preset_probe.qsys]
