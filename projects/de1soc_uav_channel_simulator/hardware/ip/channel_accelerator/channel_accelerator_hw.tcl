set_module_property NAME channel_accelerator
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "DE1-SoC UAV channel accelerator"
set_module_property DESCRIPTION "40-lane 80-path 100 MS/s complex channel convolution engine"
set_module_property GROUP "DE1-SoC UAV channel simulator"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_parameter LANES INTEGER 40
set_parameter_property LANES HDL_PARAMETER true
add_parameter PATHS INTEGER 80
set_parameter_property PATHS HDL_PARAMETER true

add_fileset synth QUARTUS_SYNTH add_rtl_files
set_fileset_property synth TOP_LEVEL channel_accelerator
add_fileset sim SIM_VERILOG add_rtl_files
set_fileset_property sim TOP_LEVEL channel_accelerator

proc add_rtl_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    add_fileset_file channel_accelerator.sv SYSTEM_VERILOG \
        PATH [file join $module_dir channel_accelerator.sv] TOP_LEVEL_FILE
    add_fileset_file channel_parallel_convolver.sv SYSTEM_VERILOG \
        PATH [file join $module_dir .. .. rtl channel_parallel_convolver.sv]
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
set_interface_property csr readLatency 3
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

add_interface dma_master avalon start
set_interface_property dma_master associatedClock clock
set_interface_property dma_master associatedReset reset
set_interface_property dma_master addressUnits SYMBOLS
set_interface_property dma_master bitsPerSymbol 8
set_interface_property dma_master burstcountUnits WORDS
set_interface_property dma_master maximumPendingReadTransactions 8
set_interface_property dma_master maximumPendingWriteTransactions 0
add_interface_port dma_master dma_address address Output 32
add_interface_port dma_master dma_read read Output 1
add_interface_port dma_master dma_write write Output 1
add_interface_port dma_master dma_writedata writedata Output 128
add_interface_port dma_master dma_byteenable byteenable Output 16
add_interface_port dma_master dma_burstcount burstcount Output 8
add_interface_port dma_master dma_waitrequest waitrequest Input 1
add_interface_port dma_master dma_readdata readdata Input 128
add_interface_port dma_master dma_readdatavalid readdatavalid Input 1

add_interface adc_sink avalon_streaming end
set_interface_property adc_sink associatedClock clock
set_interface_property adc_sink associatedReset reset
set_interface_property adc_sink dataBitsPerSymbol 16
set_interface_property adc_sink symbolsPerBeat 1
set_interface_property adc_sink readyLatency 0
add_interface_port adc_sink adc_data data Input 16
add_interface_port adc_sink adc_valid valid Input 1
add_interface_port adc_sink adc_ready ready Output 1
