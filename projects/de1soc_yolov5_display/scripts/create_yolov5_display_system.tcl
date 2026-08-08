# Generate the fresh HPS + GPU + YOLOv5 DMA-engine Platform Designer system.
package require -exact qsys 25.1

set project_root [pwd]
set output_dir [file join $project_root hardware system]
file mkdir $output_dir

create_system yolov5_display_system
set_project_property DEVICE_FAMILY "Cyclone V"
set_project_property DEVICE 5CSEMA5F31C6

add_instance hps altera_hps 25.1
set_instance_parameter_value hps eosc1_clk_mhz 25.0
set_instance_parameter_value hps desired_mpu_clk_mhz 800.0

# DE1-SoC routes the KSZ9021 PHY to the HPS EMAC1 dedicated RGMII pins.
# These settings are part of the hardware handoff: software clock/reset writes
# alone cannot configure the HPS IOCSR scan chain for the physical pins.
set_instance_parameter_value hps EMAC1_Mode RGMII
set_instance_parameter_value hps EMAC1_PinMuxing {HPS I/O Set 0}
set_instance_parameter_value hps EMAC1_PTP false
set_instance_parameter_value hps desired_emac1_clk_mhz 250.0

# DE1-SoC USB topology is HPS USB1 -> USB3300 ULPI PHY -> USB2512B
# two-port hub.  These values are copied from the matching Terasic Rev.H
# GHRD; USB0 is not routed to the board connectors.
set_instance_parameter_value hps USB1_Mode SDR
set_instance_parameter_value hps USB1_PinMuxing {HPS I/O Set 0}
set_instance_parameter_value hps desired_usb_mp_clk_mhz 200.0

set_instance_parameter_value hps MEM_TYPE DDR3
set_instance_parameter_value hps MEM_VENDOR Other
set_instance_parameter_value hps MEM_FORMAT DISCRETE
set_instance_parameter_value hps MEM_CLK_FREQ 400.0
set_instance_parameter_value hps REF_CLK_FREQ 25.0
set_instance_parameter_value hps MEM_DQ_WIDTH 32
set_instance_parameter_value hps MEM_DQ_PER_DQS 8
set_instance_parameter_value hps MEM_ROW_ADDR_WIDTH 15
set_instance_parameter_value hps MEM_COL_ADDR_WIDTH 10
set_instance_parameter_value hps MEM_BANKADDR_WIDTH 3
set_instance_parameter_value hps MEM_NUMBER_OF_RANKS_PER_DEVICE 1
set_instance_parameter_value hps DEVICE_DEPTH 1
set_instance_parameter_value hps MEM_TCL 6
set_instance_parameter_value hps MEM_WTCL 5
set_instance_parameter_value hps MEM_TRCD_NS 13.5
set_instance_parameter_value hps MEM_TRP_NS 13.5
set_instance_parameter_value hps MEM_TRAS_NS 36.0
set_instance_parameter_value hps MEM_TRFC_NS 260.0
set_instance_parameter_value hps MEM_TREFI_US 7.8
set_instance_parameter_value hps MEM_TFAW_NS 50.0
set_instance_parameter_value hps MEM_TRRD_NS 10.0
set_instance_parameter_value hps MEM_TWR_NS 15.0
set_instance_parameter_value hps MEM_TRTP_NS 10.0
set_instance_parameter_value hps MEM_TWTR 6
set_instance_parameter_value hps MEM_DRV_STR {RZQ/7}
set_instance_parameter_value hps MEM_RTT_NOM {RZQ/4}
set_instance_parameter_value hps MEM_RTT_WR {RZQ/4}

set_instance_parameter_value hps F2SDRAM_Type {{Avalon-MM Bidirectional}}
set_instance_parameter_value hps F2SDRAM_Width 128
set_instance_parameter_value hps LWH2F_Enable true
set_instance_parameter_value hps S2F_Width 0
set_instance_parameter_value hps F2S_Width 0
set_instance_parameter_value hps MPU_EVENTS_Enable false
set_instance_parameter_value hps S2FCLK_USER0CLK_Enable true
set_instance_parameter_value hps desired_cfg_clk_mhz 80.0
# Keep the NPU/DDR fabric at 80 MHz for timing closure, but restore the
# GPU/VGA's proven 100 MHz clock domain so its divide-by-four pixel scheduler
# generates standard 25 MHz 640x480 timing.
set_instance_parameter_value hps S2FCLK_USER1CLK_Enable true
set_instance_parameter_value hps S2FCLK_USER1CLK_FREQ 100.0
set_instance_parameter_value hps use_default_mpu_clk false

add_instance gpu voxel_gpu_shell 5.0
set_instance_parameter_value gpu RASTER_WIDTH 320
set_instance_parameter_value gpu RASTER_HEIGHT 240
add_instance npu yolov5_dma_engine 1.0

add_connection hps.h2f_user0_clock hps.h2f_lw_axi_clock
add_connection hps.h2f_user0_clock hps.f2h_sdram0_clock
add_connection hps.h2f_user1_clock gpu.clock
add_connection hps.h2f_user0_clock npu.clock
add_connection hps.h2f_reset gpu.reset
add_connection hps.h2f_reset npu.reset

add_connection hps.h2f_lw_axi_master gpu.csr
set_connection_parameter_value hps.h2f_lw_axi_master/gpu.csr \
    arbitrationPriority {1}
set_connection_parameter_value hps.h2f_lw_axi_master/gpu.csr \
    baseAddress {0x00000000}
set_connection_parameter_value hps.h2f_lw_axi_master/gpu.csr \
    defaultConnection {0}

add_connection hps.h2f_lw_axi_master npu.csr
set_connection_parameter_value hps.h2f_lw_axi_master/npu.csr \
    arbitrationPriority {1}
set_connection_parameter_value hps.h2f_lw_axi_master/npu.csr \
    baseAddress {0x00040000}
set_connection_parameter_value hps.h2f_lw_axi_master/npu.csr \
    defaultConnection {0}

add_connection gpu.ddr_master hps.f2h_sdram0_data
set_connection_parameter_value gpu.ddr_master/hps.f2h_sdram0_data \
    arbitrationPriority {2}
set_connection_parameter_value gpu.ddr_master/hps.f2h_sdram0_data \
    baseAddress {0x00000000}
set_connection_parameter_value gpu.ddr_master/hps.f2h_sdram0_data \
    defaultConnection {0}

add_connection npu.ddr_master hps.f2h_sdram0_data
set_connection_parameter_value npu.ddr_master/hps.f2h_sdram0_data \
    arbitrationPriority {1}
set_connection_parameter_value npu.ddr_master/hps.f2h_sdram0_data \
    baseAddress {0x00000000}
set_connection_parameter_value npu.ddr_master/hps.f2h_sdram0_data \
    defaultConnection {0}

set_interface_property memory EXPORT_OF hps.memory
set_interface_property hps_io EXPORT_OF hps.hps_io
set_interface_property vga EXPORT_OF gpu.vga
set_interface_property input EXPORT_OF gpu.input

set_interconnect_requirement {$system} qsys_mm.clockCrossingAdapter HANDSHAKE
set_interconnect_requirement {$system} qsys_mm.maxAdditionalLatency 1
set_interconnect_requirement {$system} qsys_mm.enableEccProtection false

validate_system
save_system [file join $output_dir yolov5_display_system.qsys]
puts "Generated fresh GPU + YOLOv5 display system in $output_dir"
