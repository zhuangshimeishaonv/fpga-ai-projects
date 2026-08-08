open_project {E:/accelerator/project_1/project_1.xpr}
open_bd_design {E:/accelerator/project_1/project_1.srcs/sources_1/bd/design_1/design_1.bd}
set cell [get_bd_cells xdma_0]

puts "PCIE_BOARD_VALUES=[list_property_value CONFIG.PCIE_BOARD_INTERFACE $cell]"
set_property CONFIG.PCIE_BOARD_INTERFACE {Custom} $cell
puts "WIDTH_VALUES=[list_property_value CONFIG.pl_link_cap_max_link_width $cell]"
puts "AXI_FREQ_VALUES=[list_property_value CONFIG.axisten_freq $cell]"
set_property -dict [list \
  CONFIG.pl_link_cap_max_link_width {X4} \
  CONFIG.pf0_device_id {7024} \
] $cell

puts "X4_WIDTH=[get_property CONFIG.pl_link_cap_max_link_width $cell]"
puts "X4_AXI_FREQ=[get_property CONFIG.axisten_freq $cell]"
puts "X4_CORE_FREQ=[get_property CONFIG.coreclk_freq $cell]"
puts "X4_DEVICE_ID=[get_property CONFIG.pf0_device_id $cell]"
puts "X4_BOARD_IF=[get_property CONFIG.PCIE_BOARD_INTERFACE $cell]"
validate_bd_design
puts "X4_PROBE_VALID=1"
close_project
exit
