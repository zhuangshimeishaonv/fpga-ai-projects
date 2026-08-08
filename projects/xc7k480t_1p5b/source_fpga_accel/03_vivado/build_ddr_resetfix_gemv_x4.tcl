# Rebuild the current GEMV/x4 design in an isolated project with the MIG reset
# topology used by the vendor reference design. This script never opens or
# modifies E:/accelerator/project_1/project_1.xpr.

if {![info exists output_root]} {
  set output_root "E:/accelerator/project_1_vendor_reset"
}
if {![info exists project_name]} {
  set project_name "project_1_vendor_reset"
}
if {![info exists c0_fallback]} {
  set c0_fallback 0
}
set source_bd_tcl "E:/accelerator/project_1/design_1_gemv_x4.tcl"
set pcie_xdc "E:/accelerator/project_1/pcie_gt_locations.xdc"
set reset_cdc_xdc "C:/Users/minga/Desktop/vps/fpga_accel/03_vivado/mig_reset_cdc.xdc"
set gemv_repo "C:/Users/minga/Desktop/vps/fpga_accel/01_hls/int8_gemv_prj/solution1/impl/ip"
set report_dir "$output_root/reports"
if {![info exists final_bit]} {
  set final_bit "$output_root/output/design_1_wrapper_vendor_reset_gemv_x4.bit"
}

file mkdir $output_root
file mkdir $report_dir
file mkdir [file dirname $final_bit]

set_param board.repoPaths {C:/VivadoBoards}
create_project $project_name $output_root -part xc7k480tffg1156-2 -force
set_property BOARD_PART tiferking.cn:ypcb003381p1:part0:1.0 [current_project]
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
set_property ip_repo_paths [list $gemv_repo] [current_project]
update_ip_catalog -rebuild

source $source_bd_tcl
open_bd_design [get_files design_1.bd]

if {$c0_fallback} {
  set gemv_io_space [get_bd_addr_spaces int8_gemv_accel_0/Data_m_axi_gmem_io]
  set c0_mem_seg [get_bd_addr_segs mig_7series_0/c0_memmap/c0_memaddr]
  set excluded_c0 [get_bd_addr_segs -excluded \
    /int8_gemv_accel_0/Data_m_axi_gmem_io/SEG_mig_7series_0_c0_memaddr]
  if {[llength $excluded_c0] != 1} {
    error "Expected one excluded C0 segment in GEMV IO space, found [llength $excluded_c0]"
  }
  include_bd_addr_seg $excluded_c0
  assign_bd_address -offset 0x00000000 -range 0x80000000 \
    -target_address_space $gemv_io_space $c0_mem_seg -force

  set mapped_c0 [get_bd_addr_segs -quiet -of_objects $gemv_io_space \
    -filter {NAME =~ *c0_memaddr* && OFFSET == 0x00000000 && RANGE == 0x80000000}]
  if {[llength $mapped_c0] != 1} {
    error "GEMV IO C0 segment was not restored at 0x00000000/2GiB"
  }
  puts "GEMV_IO_C0_FALLBACK=ENABLED"
}

# The original project directly inverted ui_clk_sync_rst. The vendor design
# instead qualifies reset release with each MIG MMCM lock in its own UI clock
# domain, using one proc_sys_reset per controller.
foreach cell {util_vector_logic_0 util_vector_logic_1} {
  if {[llength [get_bd_cells -quiet $cell]]} {
    delete_bd_objs [get_bd_cells $cell]
  }
}

foreach cell {rst_mig_c0 rst_mig_c1} {
  if {![llength [get_bd_cells -quiet $cell]]} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 $cell
  }
}

# Match the vendor reference project exactly at the MIG reset boundary:
# XDMA axi_aresetn drives the shared MIG sys_rst input. The board preset
# declares MIG sys_rst active-low, so the polarities already agree.
set old_sys_rst_net [get_bd_nets -quiet -of_objects [get_bd_pins mig_7series_0/sys_rst]]
if {[llength $old_sys_rst_net]} {
  disconnect_bd_net $old_sys_rst_net [get_bd_pins mig_7series_0/sys_rst]
}
connect_bd_net [get_bd_pins xdma_0/axi_aresetn] [get_bd_pins mig_7series_0/sys_rst]

connect_bd_net [get_bd_pins mig_7series_0/c0_ui_clk] \
  [get_bd_pins rst_mig_c0/slowest_sync_clk]
connect_bd_net [get_bd_pins mig_7series_0/c0_ui_clk_sync_rst] \
  [get_bd_pins rst_mig_c0/ext_reset_in]
connect_bd_net [get_bd_pins mig_7series_0/c0_mmcm_locked] \
  [get_bd_pins rst_mig_c0/dcm_locked]
connect_bd_net [get_bd_pins rst_mig_c0/peripheral_aresetn] \
  [get_bd_pins mig_7series_0/c0_aresetn] \
  [get_bd_pins int8_gemv_accel_0/ap_rst_n]

connect_bd_net [get_bd_pins mig_7series_0/c1_ui_clk] \
  [get_bd_pins rst_mig_c1/slowest_sync_clk]
connect_bd_net [get_bd_pins mig_7series_0/c1_ui_clk_sync_rst] \
  [get_bd_pins rst_mig_c1/ext_reset_in]
connect_bd_net [get_bd_pins mig_7series_0/c1_mmcm_locked] \
  [get_bd_pins rst_mig_c1/dcm_locked]
connect_bd_net [get_bd_pins rst_mig_c1/peripheral_aresetn] \
  [get_bd_pins mig_7series_0/c1_aresetn]

# Make both MIG startup state machines observable through XDMA even when the
# C1 AXI memory interface itself is stalled. GPIO bits are:
#   0/1 init_calib_complete, 2/3 mmcm_locked,
#   4/5 ui_clk_sync_rst, 6/7 AXI aresetn (C0/C1 respectively).
set_property CONFIG.NUM_MI {6} [get_bd_cells smartconnect_0]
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

connect_bd_net [get_bd_pins mig_7series_0/c0_init_calib_complete] \
  [get_bd_pins mig_status_concat/In0]
connect_bd_net [get_bd_pins mig_7series_0/c1_init_calib_complete] \
  [get_bd_pins mig_status_concat/In1]
connect_bd_net [get_bd_pins mig_7series_0/c0_mmcm_locked] \
  [get_bd_pins mig_status_concat/In2]
connect_bd_net [get_bd_pins mig_7series_0/c1_mmcm_locked] \
  [get_bd_pins mig_status_concat/In3]
connect_bd_net [get_bd_pins mig_7series_0/c0_ui_clk_sync_rst] \
  [get_bd_pins mig_status_concat/In4]
connect_bd_net [get_bd_pins mig_7series_0/c1_ui_clk_sync_rst] \
  [get_bd_pins mig_status_concat/In5]
connect_bd_net [get_bd_pins rst_mig_c0/peripheral_aresetn] \
  [get_bd_pins mig_status_concat/In6]
connect_bd_net [get_bd_pins rst_mig_c1/peripheral_aresetn] \
  [get_bd_pins mig_status_concat/In7]

assign_bd_address -offset 0x000100300000 -range 0x00010000 \
  -target_address_space [get_bd_addr_spaces xdma_0/M_AXI] \
  [get_bd_addr_segs mig_status_gpio/S_AXI/Reg] -force

# The accelerator masters never access the diagnostic GPIO. Explicitly
# exclude it from both HLS address spaces to keep BD validation deterministic.
foreach space_name {
  int8_gemv_accel_0/Data_m_axi_gmem_w
  int8_gemv_accel_0/Data_m_axi_gmem_io
} {
  exclude_bd_addr_seg \
    -target_address_space [get_bd_addr_spaces $space_name] \
    [get_bd_addr_segs mig_status_gpio/S_AXI/Reg]
}

proc assert_same_bd_net {pin_a pin_b} {
  set net_a [get_bd_nets -quiet -of_objects [get_bd_pins $pin_a]]
  set net_b [get_bd_nets -quiet -of_objects [get_bd_pins $pin_b]]
  if {$net_a eq "" || $net_b eq "" || $net_a ne $net_b} {
    error "Vendor topology mismatch: $pin_a ($net_a) and $pin_b ($net_b)"
  }
}

assert_same_bd_net xdma_0/axi_aresetn mig_7series_0/sys_rst
assert_same_bd_net mig_7series_0/c0_ui_clk rst_mig_c0/slowest_sync_clk
assert_same_bd_net mig_7series_0/c0_ui_clk_sync_rst rst_mig_c0/ext_reset_in
assert_same_bd_net mig_7series_0/c0_mmcm_locked rst_mig_c0/dcm_locked
assert_same_bd_net rst_mig_c0/peripheral_aresetn mig_7series_0/c0_aresetn
assert_same_bd_net mig_7series_0/c1_ui_clk rst_mig_c1/slowest_sync_clk
assert_same_bd_net mig_7series_0/c1_ui_clk_sync_rst rst_mig_c1/ext_reset_in
assert_same_bd_net mig_7series_0/c1_mmcm_locked rst_mig_c1/dcm_locked
assert_same_bd_net rst_mig_c1/peripheral_aresetn mig_7series_0/c1_aresetn

validate_bd_design
save_bd_design

generate_target all [get_files design_1.bd]
set wrapper [make_wrapper -files [get_files design_1.bd] -top]
add_files -norecurse $wrapper
set_property top design_1_wrapper [current_fileset]
add_files -fileset constrs_1 -norecurse $pcie_xdc
set_property PROCESSING_ORDER LATE [get_files $pcie_xdc]
add_files -fileset constrs_1 -norecurse $reset_cdc_xdc
set_property PROCESSING_ORDER LATE [get_files $reset_cdc_xdc]
update_compile_order -fileset sources_1

set_property STRATEGY Flow_PerfOptimized_high [get_runs synth_1]
set_property STRATEGY Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]

launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
  error "Synthesis failed: [get_property STATUS [get_runs synth_1]]"
}

launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
  error "Implementation failed: [get_property STATUS [get_runs impl_1]]"
}

open_run impl_1
set xdma_userclk [get_clocks -quiet userclk2]
set mig_async_pre [get_pins -hierarchical -quiet -filter {
  REF_PIN_NAME == PRE && NAME =~ *mig_7series_0*
}]
if {[llength $xdma_userclk] != 1} {
  error "Expected exactly one XDMA userclk2 clock, found [llength $xdma_userclk]"
}
if {![llength $mig_async_pre]} {
  error "No MIG asynchronous PRE pins found for reset CDC exception"
}
puts "MIG_ASYNC_PRE_PINS=[llength $mig_async_pre]"
report_timing_summary -delay_type min_max -max_paths 20 -report_unconstrained \
  -file "$report_dir/final_timing_summary.rpt"
report_utilization -hierarchical -file "$report_dir/final_utilization.rpt"
report_drc -file "$report_dir/final_drc.rpt"
report_clock_interaction -file "$report_dir/final_clock_interaction.rpt"

set setup_paths [get_timing_paths -delay_type max -max_paths 1]
set hold_paths [get_timing_paths -delay_type min -max_paths 1]
if {![llength $setup_paths] || ![llength $hold_paths]} {
  error "Unable to obtain setup/hold timing paths"
}
set wns [get_property SLACK [lindex $setup_paths 0]]
set whs [get_property SLACK [lindex $hold_paths 0]]
puts "FINAL_WNS=$wns"
puts "FINAL_WHS=$whs"
if {$wns < 0.0 || $whs < 0.0} {
  error "Timing failed; final bitstream will not be published"
}

set run_bit "$output_root/${project_name}.runs/impl_1/design_1_wrapper.bit"
if {![file exists $run_bit]} {
  error "Expected implementation bitstream not found: $run_bit"
}
file copy -force $run_bit $final_bit
puts "FINAL_BIT=$final_bit"
puts "MIG_STATUS_GPIO=0x100300000 bits 0/1=calib 2/3=mmcm 4/5=ui_rst 6/7=aresetn"
puts "NEXT_STEP=User programs this bitstream manually, re-enumerates PCIe, then reads 0x100300000 before DDR verification."
close_project
