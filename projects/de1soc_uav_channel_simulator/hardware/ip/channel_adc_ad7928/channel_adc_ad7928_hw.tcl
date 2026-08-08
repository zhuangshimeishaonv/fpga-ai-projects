set_module_property NAME channel_adc_ad7928
set_module_property VERSION 2.0
set_module_property DISPLAY_NAME "DE1-SoC AD7928 dual-channel ADC"
set_module_property DESCRIPTION "Alternating tagged ADC0/ADC1 acquisition with Avalon FIFO and stream"
set_module_property GROUP "DE1-SoC UAV channel simulator"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_parameter CLOCK_HZ INTEGER 100000000
set_parameter_property CLOCK_HZ HDL_PARAMETER true
add_parameter FIFO_DEPTH INTEGER 1024
set_parameter_property FIFO_DEPTH ALLOWED_RANGES {256 512 1024}
set_parameter_property FIFO_DEPTH HDL_PARAMETER true

add_fileset synth QUARTUS_SYNTH add_files
set_fileset_property synth TOP_LEVEL channel_adc_ad7928
add_fileset sim SIM_VERILOG add_files
set_fileset_property sim TOP_LEVEL channel_adc_ad7928

proc add_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    add_fileset_file channel_adc_ad7928.sv SYSTEM_VERILOG \
        PATH [file join $module_dir channel_adc_ad7928.sv] TOP_LEVEL_FILE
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
set_interface_property csr readLatency 2
set_interface_property csr readWaitTime 0
set_interface_property csr setupTime 0
set_interface_property csr timingUnits Cycles
set_interface_property csr writeWaitTime 0
add_interface_port csr avs_address address Input 4
add_interface_port csr avs_read read Input 1
add_interface_port csr avs_write write Input 1
add_interface_port csr avs_writedata writedata Input 32
add_interface_port csr avs_byteenable byteenable Input 4
add_interface_port csr avs_readdata readdata Output 32
add_interface_port csr avs_waitrequest waitrequest Output 1

add_interface adc conduit end
add_interface_port adc adc_cs_n cs_n Output 1
add_interface_port adc adc_din din Output 1
add_interface_port adc adc_dout dout Input 1
add_interface_port adc adc_sclk sclk Output 1

add_interface sample avalon_streaming start
set_interface_property sample associatedClock clock
set_interface_property sample associatedReset reset
set_interface_property sample dataBitsPerSymbol 16
set_interface_property sample symbolsPerBeat 1
set_interface_property sample readyLatency 0
add_interface_port sample sample_data data Output 16
add_interface_port sample sample_valid valid Output 1
add_interface_port sample sample_ready ready Input 1
