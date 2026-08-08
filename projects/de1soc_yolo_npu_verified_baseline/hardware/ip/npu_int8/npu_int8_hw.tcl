set_module_property NAME npu_int8
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "DE1-SoC INT8 NPU"
set_module_property DESCRIPTION "Command-driven 8-lane INT8 dot-product and ReLU accelerator"
set_module_property GROUP "DE1-SoC NPU"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_fileset synth QUARTUS_SYNTH add_files
set_fileset_property synth TOP_LEVEL npu_int8
add_fileset sim SIM_VERILOG add_files
set_fileset_property sim TOP_LEVEL npu_int8

proc add_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    add_fileset_file npu_int8.sv SYSTEM_VERILOG \
        PATH [file join $module_dir npu_int8.sv] TOP_LEVEL_FILE
}

add_interface clock clock end
add_interface_port clock clk clk Input 1

add_interface reset reset end
set_interface_property reset associatedClock clock
set_interface_property reset synchronousEdges DEASSERT
add_interface_port reset reset_n reset_n Input 1

add_interface csr avalon end
set_interface_property csr associatedClock clock
set_interface_property csr associatedReset reset
set_interface_property csr addressUnits WORDS
set_interface_property csr bitsPerSymbol 8
set_interface_property csr maximumPendingReadTransactions 0
set_interface_property csr readLatency 0
set_interface_property csr readWaitTime 0
set_interface_property csr timingUnits Cycles
add_interface_port csr avs_address address Input 6
add_interface_port csr avs_read read Input 1
add_interface_port csr avs_readdata readdata Output 32
add_interface_port csr avs_write write Input 1
add_interface_port csr avs_writedata writedata Input 32
add_interface_port csr avs_byteenable byteenable Input 4
add_interface_port csr avs_waitrequest waitrequest Output 1
