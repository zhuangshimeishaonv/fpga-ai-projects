# Implement the synthesized banked4 Qwen2G design and publish a bitstream only
# after route, timing, bus-skew, and DRC reports are available. This script
# never programs the FPGA or resets either computer.
set project_file "E:/a/q24_banked4/q24_banked4.xpr"
set output_root "E:/a/q24_banked4"
set report_dir "$output_root/reports_impl"
set final_bit "$output_root/output/design_1_wrapper_qwen2g_q14_10_score22_banked4_c0.bit"
set run_bit "$output_root/q24_banked4.runs/impl_1/design_1_wrapper.bit"
set build_jobs 4

if {![file exists $project_file]} {
  error "Missing synthesized project: $project_file"
}
file mkdir $report_dir
file mkdir [file dirname $final_bit]

open_project $project_file
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
  error "synth_1 is not complete: [get_property STATUS [get_runs synth_1]]"
}

set_property STRATEGY Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
set_property STEPS.PLACE_DESIGN.ARGS.DIRECTIVE AltSpreadLogic_high [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]
set_property STEPS.ROUTE_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE Explore [get_runs impl_1]

puts "BANKED4_IMPL_JOBS=$build_jobs"
puts "BANKED4_PLACE_DIRECTIVE=AltSpreadLogic_high"
puts "BANKED4_ROUTE_DIRECTIVE=AggressiveExplore"
launch_runs impl_1 -to_step write_bitstream -jobs $build_jobs
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
  error "Implementation failed: [get_property STATUS [get_runs impl_1]]"
}

open_run impl_1
report_route_status -file "$report_dir/final_route_status.rpt"
report_timing_summary -delay_type min_max -max_paths 100 \
  -report_unconstrained -file "$report_dir/final_timing_summary.rpt"
report_timing -delay_type max -max_paths 100 -slack_lesser_than 0.0 \
  -sort_by slack -file "$report_dir/final_setup_violations.rpt"
report_timing -delay_type min -max_paths 100 -slack_lesser_than 0.0 \
  -sort_by slack -file "$report_dir/final_hold_violations.rpt"
report_utilization -hierarchical -file "$report_dir/final_utilization.rpt"
report_design_analysis -congestion -file "$report_dir/final_congestion.rpt"
report_high_fanout_nets -timing -load_types -max_nets 100 \
  -file "$report_dir/final_high_fanout.rpt"
report_clock_interaction -file "$report_dir/final_clock_interaction.rpt"
report_bus_skew -file "$report_dir/final_bus_skew.rpt"
report_drc -ruledecks {default} -file "$report_dir/final_drc.rpt"

set setup_paths [get_timing_paths -delay_type max -max_paths 1]
set hold_paths [get_timing_paths -delay_type min -max_paths 1]
if {![llength $setup_paths] || ![llength $hold_paths]} {
  error "Unable to obtain final setup/hold paths"
}
set wns [get_property SLACK [lindex $setup_paths 0]]
set whs [get_property SLACK [lindex $hold_paths 0]]
set drc_errors [get_drc_violations -quiet -filter {SEVERITY == Error}]
puts "FINAL_WNS=$wns"
puts "FINAL_WHS=$whs"
puts "FINAL_DRC_ERRORS=[llength $drc_errors]"

if {$wns < 0.0 || $whs < 0.0} {
  error "Timing failed; candidate run bitstream will not be published"
}
if {[llength $drc_errors]} {
  error "DRC failed; candidate run bitstream will not be published"
}
if {![file exists $run_bit]} {
  error "Expected implementation bitstream not found: $run_bit"
}

file copy -force $run_bit $final_bit
puts "FINAL_BIT=$final_bit"
puts "NEXT_STEP=User manually programs FINAL_BIT and performs the no-power-loss restart; this script never touches hardware."
close_project
exit
