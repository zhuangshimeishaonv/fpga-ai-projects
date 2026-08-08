set project_file {E:/accelerator/project_1/project_1.xpr}
set bd_file {E:/accelerator/project_1/project_1.srcs/sources_1/bd/design_1/design_1.bd}

open_project $project_file
open_bd_design $bd_file

set weight_space [get_bd_addr_spaces int8_gemv_accel_0/Data_m_axi_gmem_w]
set io_space [get_bd_addr_spaces int8_gemv_accel_0/Data_m_axi_gmem_io]

foreach seg [list \
  [get_bd_addr_segs int8_gemv_accel_0/s_axi_control/Reg] \
  [get_bd_addr_segs mig_7series_0/c0_s_axi_ctrl_memmap/c0_s_axi_ctrl_memaddr] \
  [get_bd_addr_segs mig_7series_0/c1_memmap/c1_memaddr] \
  [get_bd_addr_segs mig_7series_0/c1_s_axi_ctrl_memmap/c1_s_axi_ctrl_memaddr]] {
  exclude_bd_addr_seg -target_address_space $weight_space $seg
}

foreach seg [list \
  [get_bd_addr_segs int8_gemv_accel_0/s_axi_control/Reg] \
  [get_bd_addr_segs mig_7series_0/c0_memmap/c0_memaddr] \
  [get_bd_addr_segs mig_7series_0/c0_s_axi_ctrl_memmap/c0_s_axi_ctrl_memaddr] \
  [get_bd_addr_segs mig_7series_0/c1_s_axi_ctrl_memmap/c1_s_axi_ctrl_memaddr]] {
  exclude_bd_addr_seg -target_address_space $io_space $seg
}

validate_bd_design
save_bd_design
write_bd_tcl -force {E:/accelerator/project_1/design_1_with_gemv.tcl}
generate_target all [get_files $bd_file]
update_compile_order -fileset sources_1

puts "GEMV_ADDRESS_EXCLUSIONS=SUCCESS"
close_bd_design [current_bd_design]
close_project
exit
