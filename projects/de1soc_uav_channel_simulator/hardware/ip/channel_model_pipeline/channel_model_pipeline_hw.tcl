set_module_property NAME channel_model_pipeline
set_module_property VERSION 1.6
set_module_property GROUP "UAV Channel Simulator"
set_module_property DISPLAY_NAME "DDR Channel Model Pipeline"
set_module_property DESCRIPTION "IEEE-754 binary32 LSP filter and altitude interpolation accelerator"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_fileset synth QUARTUS_SYNTH add_rtl_files
set_fileset_property synth TOP_LEVEL channel_model_pipeline
add_fileset sim SIM_VERILOG add_rtl_files
set_fileset_property sim TOP_LEVEL channel_model_pipeline

proc add_rtl_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    add_fileset_file channel_model_pipeline.sv SYSTEM_VERILOG \
        PATH [file join $module_dir channel_model_pipeline.sv] TOP_LEVEL_FILE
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
set_interface_property csr readLatency 0
add_interface_port csr avs_address address Input 7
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
set_interface_property dma_master maximumPendingReadTransactions 1
set_interface_property dma_master maximumPendingWriteTransactions 0
add_interface_port dma_master dma_address address Output 32
add_interface_port dma_master dma_read read Output 1
add_interface_port dma_master dma_write write Output 1
add_interface_port dma_master dma_writedata writedata Output 32
add_interface_port dma_master dma_byteenable byteenable Output 4
add_interface_port dma_master dma_waitrequest waitrequest Input 1
add_interface_port dma_master dma_readdata readdata Input 32
add_interface_port dma_master dma_readdatavalid readdatavalid Input 1

add_interface fp_mul_a conduit start
set_interface_property fp_mul_a associatedClock clock
set_interface_property fp_mul_a associatedReset reset
add_interface_port fp_mul_a fp_mul_a a Output 32
add_interface fp_mul_b conduit start
set_interface_property fp_mul_b associatedClock clock
set_interface_property fp_mul_b associatedReset reset
add_interface_port fp_mul_b fp_mul_b b Output 32
add_interface fp_mul_q conduit end
set_interface_property fp_mul_q associatedClock clock
set_interface_property fp_mul_q associatedReset ""
add_interface_port fp_mul_q fp_mul_q q Input 32

add_interface fp_add_a conduit start
set_interface_property fp_add_a associatedClock clock
set_interface_property fp_add_a associatedReset reset
add_interface_port fp_add_a fp_add_a a Output 32
add_interface fp_add_b conduit start
set_interface_property fp_add_b associatedClock clock
set_interface_property fp_add_b associatedReset reset
add_interface_port fp_add_b fp_add_b b Output 32
add_interface fp_add_q conduit end
set_interface_property fp_add_q associatedClock clock
set_interface_property fp_add_q associatedReset ""
add_interface_port fp_add_q fp_add_q q Input 32

add_interface fp_div_a conduit start
set_interface_property fp_div_a associatedClock clock
set_interface_property fp_div_a associatedReset reset
add_interface_port fp_div_a fp_div_a a Output 32
add_interface fp_div_b conduit start
set_interface_property fp_div_b associatedClock clock
set_interface_property fp_div_b associatedReset reset
add_interface_port fp_div_b fp_div_b b Output 32
add_interface fp_div_q conduit end
set_interface_property fp_div_q associatedClock clock
set_interface_property fp_div_q associatedReset ""
add_interface_port fp_div_q fp_div_q q Input 32
