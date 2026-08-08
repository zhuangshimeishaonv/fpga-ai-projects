# Build an isolated XDMA x4 + C0 DDR + Q14.10/score22 Qwen2G bitstream.
# This script only creates files. It never programs or resets hardware.
set output_root "E:/a/q24"
set project_name "q24"
set report_dir "$output_root/reports"
set final_bit "$output_root/output/design_1_wrapper_qwen2g_q14_10_score22_c0.bit"
set pcie_xdc "E:/accelerator/project_1/pcie_gt_locations.xdc"
set reset_cdc_xdc "C:/Users/minga/Desktop/vps/fpga_accel/03_vivado/mig_reset_cdc.xdc"
set qwen_repo "C:/Users/minga/Desktop/vps/fpga_accel/08_full_fpga/qwen2g_generate_q14_10_score22_prj/solution1/impl/ip"
set qwen_vlnv "local.fpga:llm:qwen2g_generate:1.1"
set build_jobs 4

file mkdir $report_dir
file mkdir [file dirname $final_bit]

source "C:/Users/minga/Desktop/vps/fpga_accel/03_vivado/configure_qwen2g_c0_bd.tcl"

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

launch_runs synth_1 -jobs $build_jobs
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
  error "Synthesis failed: [get_property STATUS [get_runs synth_1]]"
}
open_run synth_1
report_utilization -hierarchical \
  -file "$report_dir/post_synth_utilization.rpt"
close_design

launch_runs impl_1 -to_step write_bitstream -jobs $build_jobs
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
  error "Implementation failed: [get_property STATUS [get_runs impl_1]]"
}

open_run impl_1
report_timing_summary -delay_type min_max -max_paths 50 \
  -report_unconstrained -file "$report_dir/final_timing_summary.rpt"
report_utilization -hierarchical \
  -file "$report_dir/final_utilization.rpt"
report_drc -file "$report_dir/final_drc.rpt"
report_clock_interaction \
  -file "$report_dir/final_clock_interaction.rpt"
report_bus_skew -file "$report_dir/final_bus_skew.rpt"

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
puts "NEXT_STEP=User manually programs FINAL_BIT, reboots without power loss, reloads the model, and runs the fixed-point dialogue probes."
close_project
exit
