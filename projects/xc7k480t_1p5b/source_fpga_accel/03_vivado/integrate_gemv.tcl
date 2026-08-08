set project_file {E:/accelerator/project_1/project_1.xpr}
set bd_file {E:/accelerator/project_1/project_1.srcs/sources_1/bd/design_1/design_1.bd}
set ip_repo {C:/Users/minga/Desktop/vps/fpga_accel/01_hls/int8_gemv_prj/solution1/impl/ip}
set backup_tcl {E:/accelerator/project_1/design_1_before_gemv.tcl}
set result_tcl {E:/accelerator/project_1/design_1_with_gemv.tcl}

open_project $project_file
open_bd_design $bd_file

write_bd_tcl -force $backup_tcl

set existing_repos [get_property ip_repo_paths [current_project]]
if {[lsearch -exact $existing_repos $ip_repo] < 0} {
  lappend existing_repos $ip_repo
}
set_property ip_repo_paths $existing_repos [current_project]
update_ip_catalog -rebuild

if {[llength [get_bd_cells -quiet int8_gemv_accel_0]] == 0} {
  create_bd_cell -type ip \
    -vlnv local.fpga:llm:int8_gemv_accel:1.0 int8_gemv_accel_0
}

set_property -dict [list \
  CONFIG.NUM_SI {3} \
  CONFIG.NUM_MI {5} \
  CONFIG.NUM_CLKS {3} \
] [get_bd_cells smartconnect_0]

connect_bd_intf_net \
  [get_bd_intf_pins int8_gemv_accel_0/m_axi_gmem_w] \
  [get_bd_intf_pins smartconnect_0/S01_AXI]
connect_bd_intf_net \
  [get_bd_intf_pins int8_gemv_accel_0/m_axi_gmem_io] \
  [get_bd_intf_pins smartconnect_0/S02_AXI]
connect_bd_intf_net \
  [get_bd_intf_pins smartconnect_0/M04_AXI] \
  [get_bd_intf_pins int8_gemv_accel_0/s_axi_control]

connect_bd_net \
  [get_bd_pins mig_7series_0/c0_ui_clk] \
  [get_bd_pins int8_gemv_accel_0/ap_clk]
connect_bd_net \
  [get_bd_pins util_vector_logic_0/Res] \
  [get_bd_pins int8_gemv_accel_0/ap_rst_n]

assign_bd_address \
  -offset 0x0000000100200000 -range 0x00010000 \
  -target_address_space [get_bd_addr_spaces xdma_0/M_AXI] \
  [get_bd_addr_segs int8_gemv_accel_0/s_axi_control/Reg] -force

assign_bd_address \
  -offset 0x0000000000000000 -range 0x80000000 \
  -target_address_space \
    [get_bd_addr_spaces int8_gemv_accel_0/Data_m_axi_gmem_w] \
  [get_bd_addr_segs mig_7series_0/c0_memmap/c0_memaddr] -force

assign_bd_address \
  -offset 0x0000000080000000 -range 0x80000000 \
  -target_address_space \
    [get_bd_addr_spaces int8_gemv_accel_0/Data_m_axi_gmem_io] \
  [get_bd_addr_segs mig_7series_0/c1_memmap/c1_memaddr] -force

validate_bd_design
save_bd_design
write_bd_tcl -force $result_tcl

generate_target all [get_files $bd_file]
export_ip_user_files -of_objects [get_files $bd_file] \
  -no_script -sync -force -quiet
update_compile_order -fileset sources_1

puts "GEMV_INTEGRATION=SUCCESS"
puts "BACKUP_BD_TCL=$backup_tcl"
puts "RESULT_BD_TCL=$result_tcl"
puts "CONTROL_BASE=0x0000000100200000"
puts "WEIGHT_SPACE=0x00000000-0x7fffffff"
puts "IO_SPACE=0x80000000-0xffffffff"

close_bd_design [current_bd_design]
close_project
exit
