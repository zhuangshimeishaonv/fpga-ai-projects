# Build the Qwen2G block design from the accepted XDMA x4 + dual-MIG source.
# The caller must define output_root and project_name. This script never opens
# or modifies E:/accelerator/project_1/project_1.xpr.

if {![info exists output_root] || ![info exists project_name]} {
  error "configure_qwen2g_c0_bd.tcl requires output_root and project_name"
}

set source_bd_tcl "E:/accelerator/project_1/design_1_gemv_x4.tcl"
set gemv_repo "C:/Users/minga/Desktop/vps/fpga_accel/01_hls/int8_gemv_prj/solution1/impl/ip"
if {![info exists qwen_repo]} {
  set qwen_repo "C:/Users/minga/Desktop/vps/fpga_accel/08_full_fpga/qwen2g_generate_prj/solution1/impl/ip"
}
if {![info exists qwen_vlnv]} {
  set qwen_vlnv "local.fpga:llm:qwen2g_generate:1.0"
}

file mkdir $output_root
set_param board.repoPaths {C:/VivadoBoards}
create_project $project_name $output_root -part xc7k480tffg1156-2 -force
set_property BOARD_PART tiferking.cn:ypcb003381p1:part0:1.0 [current_project]
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
set_property ip_repo_paths [list $gemv_repo $qwen_repo] [current_project]
update_ip_catalog -rebuild

source $source_bd_tcl
open_bd_design [get_files design_1.bd]

# Replace the accepted bring-up GEMV with the complete persistent Qwen engine.
if {[llength [get_bd_cells -quiet int8_gemv_accel_0]] != 1} {
  error "Expected exactly one int8_gemv_accel_0 in the source design"
}
delete_bd_objs [get_bd_cells int8_gemv_accel_0]
create_bd_cell -type ip -vlnv $qwen_vlnv qwen2g_generate_0

set_property -dict [list \
  CONFIG.NUM_CLKS {3} \
  CONFIG.NUM_SI {6} \
  CONFIG.NUM_MI {6} \
] [get_bd_cells smartconnect_0]

set qwen_master_pins {
  m_axi_gmem_w
  m_axi_gmem_scale
  m_axi_gmem_param
  m_axi_gmem_kv
  m_axi_gmem_tokens
}
for {set index 0} {$index < [llength $qwen_master_pins]} {incr index} {
  set si_index [expr {$index + 1}]
  set si_pin [format "smartconnect_0/S%02d_AXI" $si_index]
  set master_pin "qwen2g_generate_0/[lindex $qwen_master_pins $index]"
  connect_bd_intf_net [get_bd_intf_pins $master_pin] [get_bd_intf_pins $si_pin]
}
connect_bd_intf_net [get_bd_intf_pins smartconnect_0/M04_AXI] \
  [get_bd_intf_pins qwen2g_generate_0/s_axi_control]

# Match the vendor MIG reset boundary in each UI clock domain.
foreach cell {util_vector_logic_0 util_vector_logic_1} {
  if {[llength [get_bd_cells -quiet $cell]]} {
    delete_bd_objs [get_bd_cells $cell]
  }
}
foreach cell {rst_mig_c0 rst_mig_c1} {
  create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 $cell
}

set old_sys_rst_net [get_bd_nets -quiet -of_objects \
  [get_bd_pins mig_7series_0/sys_rst]]
if {[llength $old_sys_rst_net]} {
  disconnect_bd_net $old_sys_rst_net [get_bd_pins mig_7series_0/sys_rst]
}
connect_bd_net [get_bd_pins xdma_0/axi_aresetn] \
  [get_bd_pins mig_7series_0/sys_rst]

connect_bd_net [get_bd_pins mig_7series_0/c0_ui_clk] \
  [get_bd_pins rst_mig_c0/slowest_sync_clk] \
  [get_bd_pins qwen2g_generate_0/ap_clk]
connect_bd_net [get_bd_pins mig_7series_0/c0_ui_clk_sync_rst] \
  [get_bd_pins rst_mig_c0/ext_reset_in]
connect_bd_net [get_bd_pins mig_7series_0/c0_mmcm_locked] \
  [get_bd_pins rst_mig_c0/dcm_locked]
connect_bd_net [get_bd_pins rst_mig_c0/peripheral_aresetn] \
  [get_bd_pins mig_7series_0/c0_aresetn] \
  [get_bd_pins qwen2g_generate_0/ap_rst_n]

connect_bd_net [get_bd_pins mig_7series_0/c1_ui_clk] \
  [get_bd_pins rst_mig_c1/slowest_sync_clk]
connect_bd_net [get_bd_pins mig_7series_0/c1_ui_clk_sync_rst] \
  [get_bd_pins rst_mig_c1/ext_reset_in]
connect_bd_net [get_bd_pins mig_7series_0/c1_mmcm_locked] \
  [get_bd_pins rst_mig_c1/dcm_locked]
connect_bd_net [get_bd_pins rst_mig_c1/peripheral_aresetn] \
  [get_bd_pins mig_7series_0/c1_aresetn]

# Expose both MIG startup state machines to the host through XDMA.
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 mig_status_gpio
set_property -dict [list CONFIG.C_GPIO_WIDTH {8} CONFIG.C_ALL_INPUTS {1}] \
  [get_bd_cells mig_status_gpio]
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 mig_status_concat
set_property CONFIG.NUM_PORTS {8} [get_bd_cells mig_status_concat]

connect_bd_intf_net [get_bd_intf_pins smartconnect_0/M05_AXI] \
  [get_bd_intf_pins mig_status_gpio/S_AXI]
connect_bd_net [get_bd_pins mig_7series_0/c0_ui_clk] \
  [get_bd_pins mig_status_gpio/s_axi_aclk]
connect_bd_net [get_bd_pins rst_mig_c0/peripheral_aresetn] \
  [get_bd_pins mig_status_gpio/s_axi_aresetn]
connect_bd_net [get_bd_pins mig_status_concat/dout] \
  [get_bd_pins mig_status_gpio/gpio_io_i]

set status_sources {
  mig_7series_0/c0_init_calib_complete
  mig_7series_0/c1_init_calib_complete
  mig_7series_0/c0_mmcm_locked
  mig_7series_0/c1_mmcm_locked
  mig_7series_0/c0_ui_clk_sync_rst
  mig_7series_0/c1_ui_clk_sync_rst
  rst_mig_c0/peripheral_aresetn
  rst_mig_c1/peripheral_aresetn
}
for {set index 0} {$index < [llength $status_sources]} {incr index} {
  connect_bd_net [get_bd_pins [lindex $status_sources $index]] \
    [get_bd_pins mig_status_concat/In$index]
}

# Host-visible control/status windows retain the accepted bring-up addresses.
assign_bd_address -offset 0x000100200000 -range 0x00010000 \
  -target_address_space [get_bd_addr_spaces xdma_0/M_AXI] \
  [get_bd_addr_segs qwen2g_generate_0/s_axi_control/Reg] -force
assign_bd_address -offset 0x000100300000 -range 0x00010000 \
  -target_address_space [get_bd_addr_spaces xdma_0/M_AXI] \
  [get_bd_addr_segs mig_status_gpio/S_AXI/Reg] -force

# Every Qwen master sees only C0. C1 remains host-visible for diagnosis but is
# deliberately absent from accelerator address spaces until it calibrates.
set c0_mem_seg [get_bd_addr_segs mig_7series_0/c0_memmap/c0_memaddr]
set excluded_targets [list \
  [get_bd_addr_segs mig_7series_0/c1_memmap/c1_memaddr] \
  [get_bd_addr_segs mig_7series_0/c0_s_axi_ctrl_memmap/c0_s_axi_ctrl_memaddr] \
  [get_bd_addr_segs mig_7series_0/c1_s_axi_ctrl_memmap/c1_s_axi_ctrl_memaddr] \
  [get_bd_addr_segs qwen2g_generate_0/s_axi_control/Reg] \
  [get_bd_addr_segs mig_status_gpio/S_AXI/Reg]]
set qwen_spaces {
  Data_m_axi_gmem_w
  Data_m_axi_gmem_scale
  Data_m_axi_gmem_param
  Data_m_axi_gmem_kv
  Data_m_axi_gmem_tokens
}
foreach space_suffix $qwen_spaces {
  set space [get_bd_addr_spaces qwen2g_generate_0/$space_suffix]
  assign_bd_address -offset 0x00000000 -range 0x80000000 \
    -target_address_space $space $c0_mem_seg -force
  foreach target $excluded_targets {
    exclude_bd_addr_seg -target_address_space $space $target
  }
}

proc assert_same_bd_net {pin_a pin_b} {
  set net_a [get_bd_nets -quiet -of_objects [get_bd_pins $pin_a]]
  set net_b [get_bd_nets -quiet -of_objects [get_bd_pins $pin_b]]
  if {$net_a eq "" || $net_b eq "" || $net_a ne $net_b} {
    error "Net mismatch: $pin_a ($net_a) and $pin_b ($net_b)"
  }
}
assert_same_bd_net xdma_0/axi_aresetn mig_7series_0/sys_rst
assert_same_bd_net mig_7series_0/c0_ui_clk qwen2g_generate_0/ap_clk
assert_same_bd_net rst_mig_c0/peripheral_aresetn qwen2g_generate_0/ap_rst_n
assert_same_bd_net rst_mig_c0/peripheral_aresetn mig_7series_0/c0_aresetn
assert_same_bd_net rst_mig_c1/peripheral_aresetn mig_7series_0/c1_aresetn

validate_bd_design
save_bd_design
puts "QWEN2G_BD_CONFIGURED=1"
puts "QWEN2G_DDR_WINDOW=0x00000000:0x7FFFFFFF"
puts "QWEN2G_CONTROL=0x100200000"
puts "MIG_STATUS_GPIO=0x100300000"
