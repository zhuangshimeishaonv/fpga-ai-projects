# Synthesize an isolated XDMA x4 + C0 DDR + banked4 Qwen2G design.
# This script creates project files and reports only. It never implements,
# programs, or resets hardware.
set output_root "E:/a/q24_banked4"
set project_name "q24_banked4"
set report_dir "$output_root/reports"
set checkpoint "$output_root/output/design_1_wrapper_banked4_synth.dcp"
set pcie_xdc "E:/accelerator/project_1/pcie_gt_locations.xdc"
set reset_cdc_xdc "C:/Users/minga/Desktop/vps/fpga_accel/03_vivado/mig_reset_cdc.xdc"
set qwen_repo "C:/Users/minga/Desktop/vps/fpga_accel/08_full_fpga/qwen2g_generate_q14_10_score22_banked4_prj/solution1/impl/ip"
set qwen_vlnv "local.fpga:llm:qwen2g_generate:1.3"
set build_jobs 4

file mkdir $report_dir
file mkdir [file dirname $checkpoint]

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
launch_runs synth_1 -jobs $build_jobs
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
  error "Synthesis failed: [get_property STATUS [get_runs synth_1]]"
}

open_run synth_1
write_checkpoint -force $checkpoint
report_utilization -hierarchical \
  -file "$report_dir/post_synth_utilization.rpt"
report_timing_summary -delay_type min_max -max_paths 50 \
  -report_unconstrained -file "$report_dir/post_synth_timing_summary.rpt"
report_high_fanout_nets -timing -load_types -max_nets 100 \
  -file "$report_dir/post_synth_high_fanout.rpt"
report_methodology -file "$report_dir/post_synth_methodology.rpt"

set setup_paths [get_timing_paths -delay_type max -max_paths 1]
if {[llength $setup_paths]} {
  puts "POST_SYNTH_WNS=[get_property SLACK [lindex $setup_paths 0]]"
}
puts "BANKED4_SYNTH_DCP=$checkpoint"
puts "BANKED4_SYNTH_UTILIZATION=$report_dir/post_synth_utilization.rpt"
puts "NEXT_STEP=Review utilization and high-fanout reports, then run placement and routing with four jobs."
close_project
exit
