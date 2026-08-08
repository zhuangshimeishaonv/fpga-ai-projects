set_module_property NAME channel_model_engine
set_module_property VERSION 1.0
set_module_property GROUP "UAV Channel Simulator"
set_module_property DISPLAY_NAME "Microcoded Channel Model Engine"
set_module_property DESCRIPTION "Microcoded fixed-point model engine with RNG, CORDIC, math and SIMD operations"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_fileset synth QUARTUS_SYNTH add_rtl_files
set_fileset_property synth TOP_LEVEL channel_model_engine
add_fileset sim SIM_VERILOG add_rtl_files
set_fileset_property sim TOP_LEVEL channel_model_engine

proc add_rtl_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    add_fileset_file channel_model_engine.sv SYSTEM_VERILOG \
        PATH [file join $module_dir channel_model_engine.sv] TOP_LEVEL_FILE
}

add_parameter VECTOR_LANES INTEGER 4
set_parameter_property VECTOR_LANES DISPLAY_NAME "SIMD lanes"
set_parameter_property VECTOR_LANES DESCRIPTION "Number of parallel fixed-point vector lanes"
set_parameter_property VECTOR_LANES ALLOWED_RANGES 1:8
set_parameter_property VECTOR_LANES HDL_PARAMETER true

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
set_interface_property csr setupTime 0
set_interface_property csr timingUnits Cycles
set_interface_property csr writeWaitTime 0
add_interface_port csr avs_address address Input 6
add_interface_port csr avs_read read Input 1
add_interface_port csr avs_write write Input 1
add_interface_port csr avs_writedata writedata Input 32
add_interface_port csr avs_byteenable byteenable Input 4
add_interface_port csr avs_readdata readdata Output 32
add_interface_port csr avs_waitrequest waitrequest Output 1
