set project_file {E:/accelerator/project_1/project_1.xpr}
set bd_name design_1
set export_file {E:/accelerator/project_1/design_1_full_llm.tcl}

set op_repo_root {C:/Users/minga/Desktop/vps/fpga_accel/06_hls_ops}
set op_repos [list \
  "$op_repo_root/rmsnorm_accel_prj/solution1/impl/ip" \
  "$op_repo_root/rope_accel_prj/solution1/impl/ip" \
  "$op_repo_root/softmax_accel_prj/solution1/impl/ip" \
  "$op_repo_root/swiglu_accel_prj/solution1/impl/ip" \
  "$op_repo_root/elementwise_mul_accel_prj/solution1/impl/ip" \
  "$op_repo_root/residual_requant_accel_prj/solution1/impl/ip"]

open_project $project_file
set repos [get_property ip_repo_paths [current_project]]
foreach repo $op_repos {
  if {[lsearch -exact $repos $repo] < 0} {
    lappend repos $repo
  }
}
set_property ip_repo_paths $repos [current_project]
update_ip_catalog -rebuild

open_bd_design [get_files ${bd_name}.bd]
set smc [get_bd_cells smartconnect_0]
if {$smc eq ""} {
  error "smartconnect_0 was not found"
}

# XDMA + two GEMV masters + eleven fixed-point operator masters.
set_property -dict [list CONFIG.NUM_SI {14} CONFIG.NUM_MI {11}] $smc

set operators [list \
  [list rmsnorm_accel_0          local.fpga:llm:rmsnorm_accel:1.0          0x000100210000] \
  [list rope_accel_0             local.fpga:llm:rope_accel:1.0             0x000100220000] \
  [list softmax_accel_0          local.fpga:llm:softmax_accel:1.0          0x000100230000] \
  [list swiglu_accel_0           local.fpga:llm:swiglu_accel:1.0           0x000100240000] \
  [list elementwise_mul_accel_0  local.fpga:llm:elementwise_mul_accel:1.0  0x000100250000] \
  [list residual_requant_accel_0 local.fpga:llm:residual_requant_accel:1.0 0x000100260000]]

foreach spec $operators {
  lassign $spec cell_name vlnv control_base
  if {[llength [get_bd_cells -quiet $cell_name]] == 0} {
    create_bd_cell -type ip -vlnv $vlnv $cell_name
  }
}

set master_connections [list \
  [list rmsnorm_accel_0/m_axi_gmem_io          S03_AXI] \
  [list rmsnorm_accel_0/m_axi_gmem_param       S04_AXI] \
  [list rope_accel_0/m_axi_gmem_io             S05_AXI] \
  [list rope_accel_0/m_axi_gmem_param          S06_AXI] \
  [list softmax_accel_0/m_axi_gmem_io          S07_AXI] \
  [list swiglu_accel_0/m_axi_gmem_io           S08_AXI] \
  [list swiglu_accel_0/m_axi_gmem_rhs          S09_AXI] \
  [list elementwise_mul_accel_0/m_axi_gmem_io  S10_AXI] \
  [list elementwise_mul_accel_0/m_axi_gmem_rhs S11_AXI] \
  [list residual_requant_accel_0/m_axi_gmem_io S12_AXI] \
  [list residual_requant_accel_0/m_axi_gmem_rhs S13_AXI]]

foreach connection $master_connections {
  lassign $connection source sink
  connect_bd_intf_net [get_bd_intf_pins $source] [get_bd_intf_pins smartconnect_0/$sink]
}

set control_connections [list \
  [list rmsnorm_accel_0          M05_AXI] \
  [list rope_accel_0             M06_AXI] \
  [list softmax_accel_0          M07_AXI] \
  [list swiglu_accel_0           M08_AXI] \
  [list elementwise_mul_accel_0  M09_AXI] \
  [list residual_requant_accel_0 M10_AXI]]

foreach connection $control_connections {
  lassign $connection cell_name master_pin
  connect_bd_intf_net [get_bd_intf_pins smartconnect_0/$master_pin] \
                      [get_bd_intf_pins $cell_name/s_axi_control]
}

foreach spec $operators {
  lassign $spec cell_name vlnv control_base
  connect_bd_net [get_bd_pins mig_7series_0/c0_ui_clk] [get_bd_pins $cell_name/ap_clk]
  connect_bd_net [get_bd_pins util_vector_logic_0/Res] [get_bd_pins $cell_name/ap_rst_n]
}

set ddr0_seg [get_bd_addr_segs mig_7series_0/c0_memmap/c0_memaddr]
set ddr1_seg [get_bd_addr_segs mig_7series_0/c1_memmap/c1_memaddr]
foreach connection $master_connections {
  lassign $connection source sink
  set cell_name [lindex [split $source /] 0]
  set intf_name [lindex [split $source /] 1]
  set address_space [get_bd_addr_spaces $cell_name/Data_${intf_name}]
  if {$address_space eq ""} {
    error "Address space not found for $source"
  }
  assign_bd_address -offset 0x00000000 -range 0x80000000 \
    -target_address_space $address_space $ddr0_seg -force
  assign_bd_address -offset 0x80000000 -range 0x80000000 \
    -target_address_space $address_space $ddr1_seg -force
}

set xdma_space [get_bd_addr_spaces xdma_0/M_AXI]
foreach spec $operators {
  lassign $spec cell_name vlnv control_base
  assign_bd_address -offset $control_base -range 0x00010000 \
    -target_address_space $xdma_space \
    [get_bd_addr_segs $cell_name/s_axi_control/Reg] -force
}

validate_bd_design
save_bd_design
generate_target all [get_files ${bd_name}.bd]
export_ip_user_files -of_objects [get_files ${bd_name}.bd] \
  -no_script -sync -force -quiet
update_compile_order -fileset sources_1
write_bd_tcl -force $export_file

puts "FULL_LLM_BD=SUCCESS"
puts "FULL_LLM_BD_EXPORT=$export_file"
close_project
exit
