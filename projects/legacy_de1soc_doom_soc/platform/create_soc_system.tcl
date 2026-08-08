package require -exact qsys 25.1

if {[lsearch -exact [get_instances] hps_0] < 0 ||
    [lsearch -exact [get_instances] clk_0] < 0} {
    error "The seed system must contain the Rev.H hps_0 and clk_0 instances"
}

# Rebuild the interconnect and exports from a board-matched HPS seed.  The HPS
# pin mux, clocks and DDR3 timing parameters remain those of the official
# Terasic Rev.H GHRD; only FPGA-side bridges and peripherals are replaced.
foreach connection [get_connections] {
    remove_connection $connection
}
foreach interface [get_interfaces] {
    remove_interface $interface
}

foreach instance {
    button_pio
    dipsw_pio
    intr_capturer_0
    jtag_uart
    led_pio
    master_non_sec
    master_secure
    onchip_memory2_0
} {
    if {[lsearch -exact [get_instances] $instance] >= 0} {
        remove_instance $instance
    }
}

set_project_property DEVICE_FAMILY {Cyclone V}
set_project_property DEVICE {5CSEMA5F31C6}
set_project_property HIDE_FROM_IP_CATALOG false

# The full HPS-to-FPGA and FPGA-to-HPS AXI bridges are unnecessary.  Linux
# controls the GPU through the 32-bit lightweight bridge, while the GPU reaches
# HPS DDR through the dedicated 128-bit F2SDRAM port.
set_instance_parameter_value hps_0 {F2S_Width} {0}
set_instance_parameter_value hps_0 {S2F_Width} {0}
set_instance_parameter_value hps_0 {LWH2F_Enable} {true}
set_instance_parameter_value hps_0 {F2SINTERRUPT_Enable} {true}
set_instance_parameter_value hps_0 {F2SDRAM_Width} {128}
set_instance_parameter_value hps_0 {F2SDRAM_Type} {{Avalon-MM Bidirectional}}

set_instance_parameter_value sysid_qsys {id} {1146111793}

add_instance doomgpu_0 doomgpu_component 1.0
set_instance_parameter_value doomgpu_0 {BUILD_ID} {0x44504731}

# Quartus 25.1 requires exported subsystem clocks and their synchronized reset
# to cross explicit bridges.  The top-level PLL drives the bridge input.
add_instance pixel_clk_bridge altera_clock_bridge 25.1
set_instance_parameter_value pixel_clk_bridge {EXPLICIT_CLOCK_RATE} {25000000}
set_instance_parameter_value pixel_clk_bridge {NUM_CLOCK_OUTPUTS} {1}
add_instance pixel_reset_bridge altera_reset_bridge 25.1
set_instance_parameter_value pixel_reset_bridge {ACTIVE_LOW_RESET} {0}
set_instance_parameter_value pixel_reset_bridge {SYNCHRONOUS_EDGES} {deassert}
set_instance_parameter_value pixel_reset_bridge {NUM_RESET_OUTPUTS} {1}
set_instance_parameter_value pixel_reset_bridge {USE_RESET_REQUEST} {0}

# Board-facing exports keep the established Rev.H signal naming so the top
# level can reuse the reviewed Terasic HPS pin mapping verbatim.
set_interface_property clk EXPORT_OF clk_0.clk_in
set_interface_property reset EXPORT_OF clk_0.clk_in_reset
set_interface_property memory EXPORT_OF hps_0.memory
set_interface_property hps_0_hps_io EXPORT_OF hps_0.hps_io
set_interface_property hps_0_f2h_cold_reset_req \
    EXPORT_OF hps_0.f2h_cold_reset_req
set_interface_property hps_0_f2h_debug_reset_req \
    EXPORT_OF hps_0.f2h_debug_reset_req
set_interface_property hps_0_f2h_stm_hw_events \
    EXPORT_OF hps_0.f2h_stm_hw_events
set_interface_property hps_0_f2h_warm_reset_req \
    EXPORT_OF hps_0.f2h_warm_reset_req
set_interface_property hps_0_h2f_reset EXPORT_OF hps_0.h2f_reset
set_interface_property pixel_clk EXPORT_OF pixel_clk_bridge.in_clk
set_interface_property vga EXPORT_OF doomgpu_0.vga

add_connection clk_0.clk hps_0.h2f_lw_axi_clock
add_connection clk_0.clk hps_0.f2h_sdram0_clock
add_connection clk_0.clk sysid_qsys.clk
add_connection clk_0.clk doomgpu_0.gpu_clk
add_connection pixel_clk_bridge.out_clk doomgpu_0.pixel_clk
add_connection pixel_clk_bridge.out_clk pixel_reset_bridge.clk

add_connection hps_0.h2f_reset sysid_qsys.reset
add_connection hps_0.h2f_reset doomgpu_0.gpu_reset
add_connection hps_0.h2f_reset pixel_reset_bridge.in_reset
add_connection pixel_reset_bridge.out_reset doomgpu_0.pixel_reset

add_connection hps_0.h2f_lw_axi_master sysid_qsys.control_slave
set_connection_parameter_value \
    hps_0.h2f_lw_axi_master/sysid_qsys.control_slave \
    arbitrationPriority {1}
set_connection_parameter_value \
    hps_0.h2f_lw_axi_master/sysid_qsys.control_slave \
    baseAddress {0x00010000}
set_connection_parameter_value \
    hps_0.h2f_lw_axi_master/sysid_qsys.control_slave \
    defaultConnection {0}

add_connection hps_0.h2f_lw_axi_master doomgpu_0.csr
set_connection_parameter_value \
    hps_0.h2f_lw_axi_master/doomgpu_0.csr \
    arbitrationPriority {1}
set_connection_parameter_value \
    hps_0.h2f_lw_axi_master/doomgpu_0.csr \
    baseAddress {0x00030000}
set_connection_parameter_value \
    hps_0.h2f_lw_axi_master/doomgpu_0.csr \
    defaultConnection {0}

add_connection doomgpu_0.ddr_master hps_0.f2h_sdram0_data
set_connection_parameter_value \
    doomgpu_0.ddr_master/hps_0.f2h_sdram0_data \
    arbitrationPriority {1}
set_connection_parameter_value \
    doomgpu_0.ddr_master/hps_0.f2h_sdram0_data \
    baseAddress {0x00000000}
set_connection_parameter_value \
    doomgpu_0.ddr_master/hps_0.f2h_sdram0_data \
    defaultConnection {0}

add_connection hps_0.f2h_irq0 doomgpu_0.irq
set_connection_parameter_value hps_0.f2h_irq0/doomgpu_0.irq irqNumber {0}

set_interconnect_requirement {$system} qsys_mm.clockCrossingAdapter HANDSHAKE
set_interconnect_requirement {$system} qsys_mm.maxAdditionalLatency 1
set_interconnect_requirement {$system} qsys_mm.enableEccProtection false

validate_system
save_system {soc_system.qsys}

puts "DOOMGPU_QSYS_CREATE_PASS system=soc_system csr=0x00030000 irq=0 ddr=f2h_sdram0"
