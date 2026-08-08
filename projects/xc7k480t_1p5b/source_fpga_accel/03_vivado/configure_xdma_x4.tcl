set project_file {E:/accelerator/project_1/project_1.xpr}
set bd_file {E:/accelerator/project_1/project_1.srcs/sources_1/bd/design_1/design_1.bd}
set backup_tcl {E:/accelerator/project_1/design_1_before_x4_stability_fix.tcl}
set export_tcl {E:/accelerator/project_1/design_1_gemv_x4.tcl}

open_project $project_file
open_bd_design $bd_file
write_bd_tcl -force $backup_tcl

set xdma [get_bd_cells xdma_0]
set_property CONFIG.PCIE_BOARD_INTERFACE {Custom} $xdma
set_property -dict [list \
  CONFIG.pl_link_cap_max_link_width {X4} \
  CONFIG.pf0_device_id {7024} \
] $xdma

validate_bd_design
save_bd_design
write_bd_tcl -force $export_tcl

generate_target all [get_files $bd_file]
update_compile_order -fileset sources_1

puts "XDMA_LINK_WIDTH=[get_property CONFIG.pl_link_cap_max_link_width $xdma]"
puts "XDMA_AXI_FREQ=[get_property CONFIG.axisten_freq $xdma]"
puts "XDMA_CORE_FREQ=[get_property CONFIG.coreclk_freq $xdma]"
puts "XDMA_DEVICE_ID=[get_property CONFIG.pf0_device_id $xdma]"
puts "XDMA_BOARD_INTERFACE=[get_property CONFIG.PCIE_BOARD_INTERFACE $xdma]"
puts "X4_CONFIG_DONE=1"

close_project
exit
