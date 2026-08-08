# DE1-SoC VGA timing constraints.
#
# The GPU/VGA receives h2f_user1_clk at 100 MHz while the NPU remains on the
# 80 MHz user0 domain. voxel_vga_scanout divides user1 by four and drives
# VGA_CLK at 25 MHz. RGB, BLANK_N, HS and VS are captured by the on-board
# ADV7123 on VGA_CLK's rising edge.
#
# ADV7123 Rev. D, Table 6 specifies the conservative 50 MHz-grade digital
# input requirements: 8.0 ns data/control setup and 1.0 ns hold.  The design
# runs at only 25 MHz but uses those worst grade values for sign-off.
# https://www.analog.com/media/en/technical-documentation/data-sheets/adv7123.pdf

set vga_parent_clock [get_clocks {*h2f_user1_clk}]
set vga_parent_target [get_clock_info -targets $vga_parent_clock]
create_generated_clock -name vga_pixel_clk \
    -source $vga_parent_target -divide_by 4 [get_ports {VGA_CLK}]

# The divider bit is also recognized by TimeQuest as a clock source because it
# drives the forwarded clock port.  Constrain its physical duplicate nodes
# explicitly; the broad `*1*` suffix avoids Tcl treating `[1]` as a glob class.
create_generated_clock -name vga_phase_clock \
    -source $vga_parent_target -divide_by 4 \
    [get_registers {*voxel_vga_scanout:vga_scanout|pixel_phase*1*}]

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
