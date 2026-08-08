package require -exact qsys 16.1

set_module_property NAME doomgpu_component
set_module_property VERSION 1.0
set_module_property INTERNAL false
set_module_property OPAQUE_ADDRESS_MAP false
set_module_property GROUP "DoomGPU"
set_module_property AUTHOR "Codex"
set_module_property DISPLAY_NAME "DE1-SoC DoomGPU"
set_module_property DESCRIPTION \
    "Cortex-A9 controlled Doom renderer with bounded HPS-DDR DMA and VGA scanout"
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true
set_module_property EDITABLE true
set_module_property ELABORATION_CALLBACK elaborate

add_parameter BUILD_ID STD_LOGIC_VECTOR 32'h44504731
set_parameter_property BUILD_ID DISPLAY_NAME "Hardware build ID"
set_parameter_property BUILD_ID WIDTH 32
set_parameter_property BUILD_ID HDL_PARAMETER true

add_fileset synthesis_fileset QUARTUS_SYNTH synth_callback
set_fileset_property synthesis_fileset TOP_LEVEL doomgpu_platform_component
add_fileset simulation_fileset SIM_VERILOG synth_callback
set_fileset_property simulation_fileset TOP_LEVEL doomgpu_platform_component

proc add_design_files {fileset_name} {
    set sources {
        doomgpu_pkg.sv
        doomgpu_fifo.sv
        doomgpu_cmd_assembler.sv
        doomgpu_csr.sv
        doomgpu_dma_bounds.sv
        doomgpu_byte_avalon_bridge.sv
        doomgpu_raster_core.sv
        doomgpu_doom_ops.sv
        doomgpu_async_fifo.sv
        doomgpu_framebuffer_cache.sv
        doomgpu_vga_timing.sv
        doomgpu_vga_scanout.sv
        doomgpu_platform_component.sv
    }
    foreach source $sources {
        add_fileset_file $source SYSTEM_VERILOG PATH ../../../rtl/$source
    }
}

proc synth_callback {entity_name} {
    add_design_files $entity_name
}

proc elaborate {} {
    # Static interfaces are declared below.  Keeping this callback explicit
    # makes parameter elaboration deterministic in Quartus 25.1.
}

add_interface gpu_clk clock end
set_interface_property gpu_clk clockRate 50000000
set_interface_property gpu_clk ENABLED true
add_interface_port gpu_clk gpu_clk clk Input 1

add_interface gpu_reset reset end
set_interface_property gpu_reset associatedClock gpu_clk
set_interface_property gpu_reset synchronousEdges DEASSERT
set_interface_property gpu_reset ENABLED true
add_interface_port gpu_reset gpu_reset_n reset_n Input 1

add_interface pixel_clk clock end
set_interface_property pixel_clk clockRate 25000000
set_interface_property pixel_clk ENABLED true
add_interface_port pixel_clk pixel_clk clk Input 1

add_interface pixel_reset reset end
set_interface_property pixel_reset associatedClock pixel_clk
set_interface_property pixel_reset synchronousEdges DEASSERT
set_interface_property pixel_reset ENABLED true
add_interface_port pixel_reset pixel_reset_n reset_n Input 1

add_interface csr avalon end
set_interface_property csr addressUnits WORDS
set_interface_property csr associatedClock gpu_clk
set_interface_property csr associatedReset gpu_reset
set_interface_property csr bitsPerSymbol 8
set_interface_property csr burstOnBurstBoundariesOnly false
set_interface_property csr explicitAddressSpan 4096
set_interface_property csr holdTime 0
set_interface_property csr linewrapBursts false
set_interface_property csr maximumPendingReadTransactions 1
set_interface_property csr maximumPendingWriteTransactions 0
set_interface_property csr readLatency 0
set_interface_property csr readWaitTime 0
set_interface_property csr setupTime 0
set_interface_property csr timingUnits Cycles
set_interface_property csr writeWaitTime 0
set_interface_property csr ENABLED true
add_interface_port csr avs_csr_address address Input 10
add_interface_port csr avs_csr_read read Input 1
add_interface_port csr avs_csr_write write Input 1
add_interface_port csr avs_csr_byteenable byteenable Input 4
add_interface_port csr avs_csr_writedata writedata Input 32
add_interface_port csr avs_csr_readdata readdata Output 32
add_interface_port csr avs_csr_readdatavalid readdatavalid Output 1
add_interface_port csr avs_csr_waitrequest waitrequest Output 1

add_interface ddr_master avalon start
set_interface_property ddr_master addressUnits SYMBOLS
set_interface_property ddr_master associatedClock gpu_clk
set_interface_property ddr_master associatedReset gpu_reset
set_interface_property ddr_master bitsPerSymbol 8
set_interface_property ddr_master burstOnBurstBoundariesOnly false
set_interface_property ddr_master burstcountUnits WORDS
set_interface_property ddr_master doStreamReads false
set_interface_property ddr_master doStreamWrites false
set_interface_property ddr_master linewrapBursts false
set_interface_property ddr_master maximumPendingReadTransactions 1
set_interface_property ddr_master maximumPendingWriteTransactions 0
set_interface_property ddr_master ENABLED true
add_interface_port ddr_master avm_ddr_address address Output 32
add_interface_port ddr_master avm_ddr_read read Output 1
add_interface_port ddr_master avm_ddr_write write Output 1
add_interface_port ddr_master avm_ddr_burstcount burstcount Output 8
add_interface_port ddr_master avm_ddr_byteenable byteenable Output 16
add_interface_port ddr_master avm_ddr_writedata writedata Output 128
add_interface_port ddr_master avm_ddr_waitrequest waitrequest Input 1
add_interface_port ddr_master avm_ddr_readdata readdata Input 128
add_interface_port ddr_master avm_ddr_readdatavalid readdatavalid Input 1

add_interface irq interrupt sender
set_interface_property irq associatedAddressablePoint csr
set_interface_property irq associatedClock gpu_clk
set_interface_property irq associatedReset gpu_reset
set_interface_property irq ENABLED true
add_interface_port irq irq irq Output 1

add_interface vga conduit end
set_interface_property vga ENABLED true
add_interface_port vga vga_r red Output 8
add_interface_port vga vga_g green Output 8
add_interface_port vga vga_b blue Output 8
add_interface_port vga vga_hsync hsync Output 1
add_interface_port vga vga_vsync vsync Output 1
add_interface_port vga vga_blank_n blank_n Output 1
add_interface_port vga vga_sync_n sync_n Output 1
