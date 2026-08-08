set_module_property NAME voxel_gpu_shell
set_module_property VERSION 5.0
set_module_property DISPLAY_NAME "Voxel GPU shell"
set_module_property DESCRIPTION "Four-lane bare-metal GPU with hardware geometry transform, perspective texture and fixed-function shader"
set_module_property GROUP "DE1-SoC bare-metal GPU"
set_module_property AUTHOR "Project-local"
set_module_property INTERNAL false
set_module_property EDITABLE false

add_parameter RASTER_WIDTH INTEGER 320
set_parameter_property RASTER_WIDTH DISPLAY_NAME "Tile raster width"
set_parameter_property RASTER_WIDTH ALLOWED_RANGES {160 320}
set_parameter_property RASTER_WIDTH HDL_PARAMETER true

add_parameter RASTER_HEIGHT INTEGER 240
set_parameter_property RASTER_HEIGHT DISPLAY_NAME "Tile raster height"
set_parameter_property RASTER_HEIGHT ALLOWED_RANGES {96 120 240}
set_parameter_property RASTER_HEIGHT HDL_PARAMETER true

add_fileset synth QUARTUS_SYNTH add_rtl_files
set_fileset_property synth TOP_LEVEL voxel_gpu_shell

add_fileset sim SIM_VERILOG add_rtl_files
set_fileset_property sim TOP_LEVEL voxel_gpu_shell

proc add_rtl_files {entity_name} {
    set module_dir [get_module_property MODULE_DIRECTORY]
    set rtl_file [file join $module_dir .. .. rtl voxel_gpu_shell.sv]
    set command_file [file join $module_dir .. .. rtl voxel_command_processor.sv]
    set geometry_file [file join $module_dir .. .. rtl voxel_geometry_frontend.sv]
    set raster_file [file join $module_dir .. .. rtl voxel_raster_core.sv]
    set shader_file [file join $module_dir .. .. rtl voxel_pixel_shader.sv]
    set texture_rom_file [file join $module_dir .. .. rtl voxel_texture_rom.sv]
    set texture_hex_file [file join $module_dir .. .. rtl voxel_texture_atlas.hex]
    set vga_file [file join $module_dir .. .. rtl voxel_vga_scanout.sv]
    set input_file [file join $module_dir .. .. rtl voxel_input_controller.sv]
    set flusher_file [file join $module_dir .. .. rtl voxel_tile_flusher.sv]
    set arbiter_file [file join $module_dir .. .. rtl voxel_ddr_arbiter.sv]
    add_fileset_file voxel_gpu_shell.sv SYSTEM_VERILOG PATH $rtl_file TOP_LEVEL_FILE
    add_fileset_file voxel_command_processor.sv SYSTEM_VERILOG PATH $command_file
    add_fileset_file voxel_geometry_frontend.sv SYSTEM_VERILOG PATH $geometry_file
    add_fileset_file voxel_raster_core.sv SYSTEM_VERILOG PATH $raster_file
    add_fileset_file voxel_pixel_shader.sv SYSTEM_VERILOG PATH $shader_file
    add_fileset_file voxel_texture_rom.sv SYSTEM_VERILOG PATH $texture_rom_file
    add_fileset_file voxel_texture_atlas.hex OTHER PATH $texture_hex_file
    add_fileset_file voxel_vga_scanout.sv SYSTEM_VERILOG PATH $vga_file
    add_fileset_file voxel_input_controller.sv SYSTEM_VERILOG PATH $input_file
    add_fileset_file voxel_tile_flusher.sv SYSTEM_VERILOG PATH $flusher_file
    add_fileset_file voxel_ddr_arbiter.sv SYSTEM_VERILOG PATH $arbiter_file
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
set_interface_property csr burstOnBurstBoundariesOnly false
set_interface_property csr explicitAddressSpan 0
set_interface_property csr holdTime 0
set_interface_property csr linewrapBursts false
set_interface_property csr maximumPendingReadTransactions 0
set_interface_property csr readLatency 0
set_interface_property csr readWaitTime 0
set_interface_property csr setupTime 0
set_interface_property csr timingUnits Cycles
set_interface_property csr writeWaitTime 0
add_interface_port csr csr_address address Input 8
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
set_interface_property ddr_master doStreamReads false
set_interface_property ddr_master doStreamWrites false
set_interface_property ddr_master linewrapBursts false
# Platform Designer throttles additional reads with waitrequest. Four
# outstanding transactions comfortably cover the 36.9 MB/s VGA stream.
set_interface_property ddr_master maximumPendingReadTransactions 4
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
