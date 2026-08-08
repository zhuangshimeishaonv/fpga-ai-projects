# Derive every custom and hard-IP PLL output before defining board I/O
# constraints.  In particular, channel_pll multiplies h2f_user0_clk from
# 100 MHz to the 200 MHz convolution clock.  Without this command TimeQuest
# sees the source clock but does not analyze the accelerator register domain.
derive_pll_clocks
derive_clock_uncertainty

# DE1-SoC VGA timing constraints.
#
# The PL receives h2f_user0_clk at 100 MHz. channel_vga_scanout divides it by
# four and drives VGA_CLK at 25 MHz.  RGB, BLANK_N, HS and VS are captured by
# the on-board ADV7123 on VGA_CLK's rising edge.
#
# ADV7123 Rev. D, Table 6 specifies the conservative 50 MHz-grade digital
# input requirements: 8.0 ns data/control setup and 1.0 ns hold.  The design
# runs at only 25 MHz but uses those worst grade values for sign-off.
# https://www.analog.com/media/en/technical-documentation/data-sheets/adv7123.pdf

set vga_parent_clock [get_clocks {*h2f_user0_clk}]
set vga_parent_target [get_clock_info -targets $vga_parent_clock]
create_generated_clock -name vga_pixel_clk \
    -source $vga_parent_target -divide_by 4 [get_ports {VGA_CLK}]

# The divider bit is also recognized by TimeQuest as a clock source because it
# drives the forwarded clock port.  Constrain its physical duplicate nodes
# explicitly; the broad `*1*` suffix avoids Tcl treating `[1]` as a glob class.
create_generated_clock -name vga_phase_clock \
    -source $vga_parent_target -divide_by 4 \
    [get_registers {*channel_vga_scanout:scanout|pixel_phase*1*}]

set vga_dac_outputs [get_ports {
    VGA_R[*] VGA_G[*] VGA_B[*] VGA_HS VGA_VS VGA_BLANK_N
}]
set_output_delay -clock vga_pixel_clk -max 8.000 $vga_dac_outputs
set_output_delay -clock vga_pixel_clk -min -1.000 $vga_dac_outputs

# All DAC output registers load only when pixel_phase==3.  The prior rising
# edge is phase 1, so their next active capture edge is two 100 MHz cycles
# later.  The paired hold constraint preserves the original hold edge.
set_multicycle_path -setup -end 2 -to $vga_dac_outputs
set_multicycle_path -hold  -end 1 -to $vga_dac_outputs

# Board push-buttons are asynchronous to the 100 MHz fabric clock. Each
# signal first enters a dedicated two-register synchronizer in the input
# controller, so constrain the CDC boundary.
set_false_path -from [get_ports {KEY[*]}]

# AD7928 DOUT changes after SCLK falling edges and is sampled 50 ns later.
# Constrain the package-input-to-sample-register budget to 40 ns.
set_max_delay 40.000 -from [get_ports {ADC_DOUT}] \
    -to [get_registers {*channel_adc_ad7928:adc|rx_frame*}]
set_min_delay 0.000 -from [get_ports {ADC_DOUT}] \
    -to [get_registers {*channel_adc_ad7928:adc|rx_frame*}]

# These serial outputs are launched by 100 MHz fabric registers. The engine
# holds DIN for 50 ns before each AD7928 falling-edge capture.
set_max_delay 8.000 -to [get_ports {ADC_CS_N ADC_DIN ADC_SCLK}]
set_min_delay 0.000 -to [get_ports {ADC_CS_N ADC_DIN ADC_SCLK}]
# These pins only update on the registered serial half-tick and remain stable
# for five 200 MHz fabric cycles before the external ADC samples them.  A
# two-cycle exception is therefore conservative and removes a false single-
# cycle requirement on the DIN I/O register.
set_multicycle_path -setup -end 2 -to [get_ports {ADC_CS_N ADC_DIN ADC_SCLK}]
set_multicycle_path -hold  -end 1 -to [get_ports {ADC_CS_N ADC_DIN ADC_SCLK}]

# EMAC1 and USB1 are dedicated hard-HPS I/O, not fabric timing paths. Their
# electrical timing is implemented inside the Cyclone V HPS hard block and
# is outside TimeQuest's FPGA-fabric model.
create_clock -name hps_emac1_rx_clk -period 8.000 \
    [get_ports {HPS_ENET_RX_CLK}]
create_clock -name hps_usb1_ulpi_clk -period 16.667 \
    [get_ports {HPS_USB_CLKOUT}]
set_false_path -from [get_ports {
    HPS_ENET_RX_CLK HPS_ENET_RX_DATA[*] HPS_ENET_RX_DV HPS_ENET_MDIO
    HPS_USB_CLKOUT HPS_USB_DATA[*] HPS_USB_DIR HPS_USB_NXT
}]
set_false_path -to [get_ports {
    HPS_ENET_GTX_CLK HPS_ENET_TX_DATA[*] HPS_ENET_TX_EN
    HPS_ENET_MDC HPS_ENET_MDIO HPS_USB_DATA[*] HPS_USB_STP
}]

# I2C1 also uses dedicated open-drain hard-HPS I/O. SCL is generated and
# sampled by the HPS DesignWare controller, while SDA is bidirectional; neither
# signal has a synchronous FPGA-fabric timing contract. This mirrors Intel's
# generated HPS I/O border constraints for the dedicated I2C pins.
create_clock -name hps_i2c1_scl -period 10000.000 \
    [get_ports {HPS_I2C2_SCLK}]
set_false_path -from [get_ports {HPS_I2C2_SCLK HPS_I2C2_SDAT}]
set_false_path -to   [get_ports {HPS_I2C2_SCLK HPS_I2C2_SDAT}]

# GPIO40 is another dedicated hard-HPS pin. It is a static board-level
# analog-switch selector and has no FPGA-fabric timing path.
set_false_path -from [get_ports {HPS_LTC_GPIO}]
set_false_path -to   [get_ports {HPS_LTC_GPIO}]
