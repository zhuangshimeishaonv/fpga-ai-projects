# The NPU and lightweight bridge are clocked by the HPS-generated 100 MHz
# h2f_user0_clk. The generated HPS constraints define that clock.

# Dedicated hard-HPS peripheral I/O has no FPGA-fabric timing contract.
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

create_clock -name hps_i2c1_scl -period 10000.000 \
    [get_ports {HPS_I2C2_SCLK}]
set_false_path -from [get_ports {HPS_I2C2_SCLK HPS_I2C2_SDAT}]
set_false_path -to   [get_ports {HPS_I2C2_SCLK HPS_I2C2_SDAT}]
set_false_path -from [get_ports {HPS_LTC_GPIO}]
set_false_path -to   [get_ports {HPS_LTC_GPIO}]

# Unused board-side test pins are intentionally static in this standalone
# project; KEY and ADC_DOUT do not feed any sequential logic.
