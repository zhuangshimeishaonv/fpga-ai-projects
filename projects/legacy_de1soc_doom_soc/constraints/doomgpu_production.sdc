# Board and PLL clocks. Quartus derives the PLL output clock after elaboration.
create_clock -name board_clk_50 -period 20.000 [get_ports {CLOCK_50}]
derive_pll_clocks
derive_clock_uncertainty

# Forwarded source-synchronous clock at the VGA connector.
create_generated_clock -name vga_pixel_clk \
    -source [get_ports {CLOCK_50}] -divide_by 2 [get_ports {VGA_CLK}]

# External VGA is source synchronous to the forwarded VGA clock. The ADV7123
# interface is board-local; reserve a conservative 4 ns setup/hold envelope.
set_output_delay -clock [get_clocks {vga_pixel_clk}] -max 4.000 \
    [get_ports {VGA_R[*] VGA_G[*] VGA_B[*] VGA_HS VGA_VS VGA_BLANK_N VGA_SYNC_N}]
set_output_delay -clock [get_clocks {vga_pixel_clk}] -min -1.000 \
    [get_ports {VGA_R[*] VGA_G[*] VGA_B[*] VGA_HS VGA_VS VGA_BLANK_N VGA_SYNC_N}]

# These clocks terminate inside the hard HPS I/O block, outside the FPGA
# fabric timing graph. Declaring them documents the board interfaces; all HPS
# peripheral port paths are then cut at that hard-block boundary. HPS DDR has
# its own generated SDC and is deliberately excluded from this exception.
create_clock -name hps_enet_rx_clk -period 8.000 [get_ports {HPS_ENET_RX_CLK}]
create_clock -name hps_usb_ulpi_clk -period 16.667 [get_ports {HPS_USB_CLKOUT}]
create_clock -name hps_i2c1_clk -period 2500.000 [get_ports {HPS_I2C1_SCLK}]
create_clock -name hps_i2c2_clk -period 2500.000 [get_ports {HPS_I2C2_SCLK}]

set hps_peripheral_ports [remove_from_collection \
    [get_ports {HPS_*}] [get_ports {HPS_DDR3_*}]]
set_false_path -from $hps_peripheral_ports
set_false_path -to $hps_peripheral_ports
