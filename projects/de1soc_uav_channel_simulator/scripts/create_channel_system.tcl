package require -exact qsys 25.1

set project_root [pwd]
set output_dir [file join $project_root hardware channel_system]
file mkdir $output_dir

create_system channel_system
set_project_property DEVICE_FAMILY "Cyclone V"
set_project_property DEVICE 5CSEMA5F31C6

add_instance hps altera_hps 25.1
set_instance_parameter_value hps eosc1_clk_mhz 25.0
set_instance_parameter_value hps desired_mpu_clk_mhz 800.0
set_instance_parameter_value hps EMAC1_Mode RGMII
set_instance_parameter_value hps EMAC1_PinMuxing {HPS I/O Set 0}
set_instance_parameter_value hps EMAC1_PTP false
set_instance_parameter_value hps desired_emac1_clk_mhz 250.0
set_instance_parameter_value hps USB1_Mode SDR
set_instance_parameter_value hps USB1_PinMuxing {HPS I/O Set 0}
set_instance_parameter_value hps desired_usb_mp_clk_mhz 200.0
# DE1-SoC labels these board pins HPS_I2C2, but they are driven by the
# Cyclone V HPS I2C1 controller (GENERALIO3/GENERALIO4).
set_instance_parameter_value hps I2C1_Mode I2C
set_instance_parameter_value hps I2C1_PinMuxing {HPS I/O Set 0}
# GPIO40 drives the DE1-SoC TS3A5018 selector (HPS_LTC_GPIO). Software
# drives it high to select the HPS I2C1 side.
set gpio_enable {}
for {set gpio_index 0} {$gpio_index < 100} {incr gpio_index} {
    if {$gpio_index == 40} {
        lappend gpio_enable Yes
    } else {
        lappend gpio_enable No
    }
}
set_instance_parameter_value hps GPIO_Enable $gpio_enable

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
set_instance_parameter_value hps S2FCLK_USER1CLK_Enable false
set_instance_parameter_value hps use_default_mpu_clk false

add_instance display channel_display 1.0
add_instance adc channel_adc_ad7928 2.0
set_instance_parameter_value adc CLOCK_HZ 200000000
set_instance_parameter_value adc FIFO_DEPTH 1024
add_instance accelerator channel_accelerator 1.0
set_instance_parameter_value accelerator LANES 40
set_instance_parameter_value accelerator PATHS 80
add_instance model channel_model_engine 1.0
set_instance_parameter_value model VECTOR_LANES 4
add_instance model_pipeline channel_model_pipeline 1.6
foreach {instance operation} {fp_mul MUL fp_add ADD fp_div DIV} {
    add_instance $instance altera_fp_functions 25.1
    set_instance_parameter_value $instance FUNCTION_FAMILY ARITH
    set_instance_parameter_value $instance ARITH_function $operation
    set_instance_parameter_value $instance fp_format single
    # Platform Designer rewrites frequency_target to the connected 100 MHz
    # clock during validation.  Pin the equivalent 200 MHz implementations by
    # explicit latency so the extra pipeline registers cannot be discarded.
    if {[string equal $operation "MUL"]} {
        set fp_latency 6
    } elseif {[string equal $operation "ADD"]} {
        set fp_latency 11
    } else {
        set fp_latency 19
    }
    set_instance_parameter_value $instance performance_goal latency
    set_instance_parameter_value $instance latency_target $fp_latency
    set_instance_parameter_value $instance faithful_rounding false
    set_instance_parameter_value $instance gen_enable false
}
add_instance channel_pll channel_clock_doubler 1.0

add_connection hps.h2f_user0_clock hps.h2f_lw_axi_clock
add_connection hps.h2f_user0_clock hps.f2h_sdram0_clock
add_connection hps.h2f_user0_clock display.clock
add_connection hps.h2f_user0_clock channel_pll.clock_in
add_connection channel_pll.clock_out adc.clock
add_connection channel_pll.clock_out accelerator.clock
add_connection hps.h2f_user0_clock model_pipeline.clock
add_connection hps.h2f_user0_clock fp_mul.clk
add_connection hps.h2f_user0_clock fp_add.clk
add_connection hps.h2f_user0_clock fp_div.clk
add_connection hps.h2f_user0_clock model.clock
add_connection hps.h2f_reset display.reset
add_connection hps.h2f_reset adc.reset
add_connection hps.h2f_reset accelerator.reset
add_connection hps.h2f_reset model.reset
add_connection hps.h2f_reset model_pipeline.reset
add_connection hps.h2f_reset fp_mul.areset
add_connection hps.h2f_reset fp_add.areset
add_connection hps.h2f_reset fp_div.areset

add_connection model_pipeline.fp_mul_a fp_mul.a
add_connection model_pipeline.fp_mul_b fp_mul.b
add_connection fp_mul.q model_pipeline.fp_mul_q
add_connection model_pipeline.fp_add_a fp_add.a
add_connection model_pipeline.fp_add_b fp_add.b
add_connection fp_add.q model_pipeline.fp_add_q
add_connection model_pipeline.fp_div_a fp_div.a
add_connection model_pipeline.fp_div_b fp_div.b
add_connection fp_div.q model_pipeline.fp_div_q

add_connection hps.h2f_lw_axi_master display.csr
set_connection_parameter_value hps.h2f_lw_axi_master/display.csr arbitrationPriority {1}
set_connection_parameter_value hps.h2f_lw_axi_master/display.csr baseAddress {0x00000000}
set_connection_parameter_value hps.h2f_lw_axi_master/display.csr defaultConnection {0}

add_connection hps.h2f_lw_axi_master adc.csr
set_connection_parameter_value hps.h2f_lw_axi_master/adc.csr arbitrationPriority {1}
set_connection_parameter_value hps.h2f_lw_axi_master/adc.csr baseAddress {0x00001000}
set_connection_parameter_value hps.h2f_lw_axi_master/adc.csr defaultConnection {0}

add_connection hps.h2f_lw_axi_master accelerator.csr
set_connection_parameter_value hps.h2f_lw_axi_master/accelerator.csr arbitrationPriority {1}
set_connection_parameter_value hps.h2f_lw_axi_master/accelerator.csr baseAddress {0x00002000}
set_connection_parameter_value hps.h2f_lw_axi_master/accelerator.csr defaultConnection {0}

add_connection hps.h2f_lw_axi_master model.csr
set_connection_parameter_value hps.h2f_lw_axi_master/model.csr arbitrationPriority {1}
set_connection_parameter_value hps.h2f_lw_axi_master/model.csr baseAddress {0x00003000}
set_connection_parameter_value hps.h2f_lw_axi_master/model.csr defaultConnection {0}

add_connection hps.h2f_lw_axi_master model_pipeline.csr
set_connection_parameter_value hps.h2f_lw_axi_master/model_pipeline.csr arbitrationPriority {1}
set_connection_parameter_value hps.h2f_lw_axi_master/model_pipeline.csr baseAddress {0x00004000}
set_connection_parameter_value hps.h2f_lw_axi_master/model_pipeline.csr defaultConnection {0}

add_connection adc.sample accelerator.adc_sink

add_connection display.ddr_master hps.f2h_sdram0_data
set_connection_parameter_value display.ddr_master/hps.f2h_sdram0_data arbitrationPriority {1}
set_connection_parameter_value display.ddr_master/hps.f2h_sdram0_data baseAddress {0x00000000}
set_connection_parameter_value display.ddr_master/hps.f2h_sdram0_data defaultConnection {0}

add_connection accelerator.dma_master hps.f2h_sdram0_data
set_connection_parameter_value accelerator.dma_master/hps.f2h_sdram0_data arbitrationPriority {4}
set_connection_parameter_value accelerator.dma_master/hps.f2h_sdram0_data baseAddress {0x00000000}
set_connection_parameter_value accelerator.dma_master/hps.f2h_sdram0_data defaultConnection {0}

add_connection model_pipeline.dma_master hps.f2h_sdram0_data
set_connection_parameter_value model_pipeline.dma_master/hps.f2h_sdram0_data arbitrationPriority {3}
set_connection_parameter_value model_pipeline.dma_master/hps.f2h_sdram0_data baseAddress {0x00000000}
set_connection_parameter_value model_pipeline.dma_master/hps.f2h_sdram0_data defaultConnection {0}

set_interface_property memory EXPORT_OF hps.memory
set_interface_property hps_io EXPORT_OF hps.hps_io
set_interface_property vga EXPORT_OF display.vga
set_interface_property input EXPORT_OF display.input
set_interface_property adc EXPORT_OF adc.adc

set_interconnect_requirement {$system} qsys_mm.clockCrossingAdapter HANDSHAKE
set_interconnect_requirement {$system} qsys_mm.maxAdditionalLatency 1
set_interconnect_requirement {$system} qsys_mm.enableEccProtection false

validate_system
save_system [file join $output_dir channel_system.qsys]
puts "Generated HPS + channel accelerator + dual ADC + 2D display in $output_dir"
