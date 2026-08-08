set_module_property NAME channel_display
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "DE1-SoC channel dashboard"
set_module_property DESCRIPTION "640x480 DDR RGB565 scanout with line and rectangle accelerator"
set_module_property GROUP "DE1-SoC UAV channel simulator"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_fileset synth QUARTUS_SYNTH add_rtl_files
set_fileset_property synth TOP_LEVEL channel_display
add_fileset sim SIM_VERILOG add_rtl_files
set_fileset_property sim TOP_LEVEL channel_display

proc add_rtl_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    add_fileset_file channel_display.sv SYSTEM_VERILOG \
        PATH [file join $module_dir channel_display.sv] TOP_LEVEL_FILE
    add_fileset_file channel_vga_scanout.sv SYSTEM_VERILOG \
        PATH [file join $module_dir .. .. rtl channel_vga_scanout.sv]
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
set_interface_property csr setupTime 0
set_interface_property csr timingUnits Cycles
set_interface_property csr writeWaitTime 0
add_interface_port csr csr_address address Input 5
add_interface_port csr csr_read read Input 1
add_interface_port csr csr_write write Input 1
add_interface_port csr csr_writedata writedata Input 32
add_interface_port csr csr_byteenable byteenable Input 4
add_interface_port csr csr_readdata readdata Output 32
add_interface_port csr csr_waitrequest waitrequest Output 1

add_interface ddr_master avalon start
set_interface_property ddr_master associatedClock clock
set_interface_property ddr_master associatedReset reset
set_interface_property ddr_master addressUnits SYMBOLS
set_interface_property ddr_master bitsPerSymbol 8
set_interface_property ddr_master burstcountUnits WORDS
set_interface_property ddr_master maximumPendingReadTransactions 8
set_interface_property ddr_master maximumPendingWriteTransactions 0
add_interface_port ddr_master ddr_address address Output 32
add_interface_port ddr_master ddr_read read Output 1
add_interface_port ddr_master ddr_write write Output 1
add_interface_port ddr_master ddr_writedata writedata Output 128
add_interface_port ddr_master ddr_byteenable byteenable Output 16
add_interface_port ddr_master ddr_burstcount burstcount Output 8
add_interface_port ddr_master ddr_waitrequest waitrequest Input 1
add_interface_port ddr_master ddr_readdata readdata Input 128
add_interface_port ddr_master ddr_readdatavalid readdatavalid Input 1

add_interface vga conduit end
add_interface_port vga vga_red red Output 8
add_interface_port vga vga_green green Output 8
add_interface_port vga vga_blue blue Output 8
add_interface_port vga vga_hsync hsync Output 1
add_interface_port vga vga_vsync vsync Output 1
add_interface_port vga vga_blank_n blank_n Output 1
add_interface_port vga vga_sync_n sync_n Output 1
add_interface_port vga vga_clock clock Output 1

add_interface input conduit end
add_interface_port input buttons_n buttons_n Input 4
