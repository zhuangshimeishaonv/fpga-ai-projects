# Recover the Qwen Q14.10 implementation from its saved post-place checkpoint.
# This script creates files only. It never programs or resets hardware.
set checkpoint "E:/a/q24/q24.runs/impl_1/design_1_wrapper_physopt.dcp"
set output_root "E:/a/q24/recovery_more_global"
set report_dir "$output_root/reports"
set routed_dcp "$output_root/design_1_wrapper_routed.dcp"
set final_bit "$output_root/design_1_wrapper_qwen2g_q14_10_score22_c0.bit"
set published_bit \
  "E:/a/q24/output/design_1_wrapper_qwen2g_q14_10_score22_c0.bit"

if {![file exists $checkpoint]} {
  error "Missing physical optimization checkpoint: $checkpoint"
}
file mkdir $report_dir
file mkdir [file dirname $published_bit]

open_checkpoint $checkpoint
puts "RECOVERY_CHECKPOINT=$checkpoint"
puts "RECOVERY_ROUTE_DIRECTIVE=MoreGlobalIterations"

route_design -directive MoreGlobalIterations -tns_cleanup
report_route_status -file "$report_dir/post_route_status.rpt"
report_timing_summary -delay_type min_max -max_paths 50 \
  -report_unconstrained -file "$report_dir/pre_physopt_timing_summary.rpt"

phys_opt_design -directive Explore
write_checkpoint -force $routed_dcp

report_route_status -file "$report_dir/final_route_status.rpt"
report_timing_summary -delay_type min_max -max_paths 50 \
  -report_unconstrained -file "$report_dir/final_timing_summary.rpt"
report_timing -delay_type max -max_paths 50 -slack_lesser_than 0.0 \
  -sort_by slack -file "$report_dir/final_setup_violations.rpt"
report_timing -delay_type min -max_paths 50 -slack_lesser_than 0.0 \
  -sort_by slack -file "$report_dir/final_hold_violations.rpt"
report_utilization -hierarchical -file "$report_dir/final_utilization.rpt"
report_clock_interaction -file "$report_dir/final_clock_interaction.rpt"
report_bus_skew -file "$report_dir/final_bus_skew.rpt"
report_drc -ruledecks {default} -file "$report_dir/final_drc.rpt"

set setup_paths [get_timing_paths -delay_type max -max_paths 1]
set hold_paths [get_timing_paths -delay_type min -max_paths 1]
if {![llength $setup_paths] || ![llength $hold_paths]} {
  error "Unable to obtain setup/hold timing paths"
}
set wns [get_property SLACK [lindex $setup_paths 0]]
set whs [get_property SLACK [lindex $hold_paths 0]]
set drc_errors [get_drc_violations -quiet -filter {SEVERITY == Error}]
puts "FINAL_WNS=$wns"
puts "FINAL_WHS=$whs"
puts "FINAL_DRC_ERRORS=[llength $drc_errors]"

if {$wns < 0.0 || $whs < 0.0} {
  error "Timing failed; recovery bitstream will not be written"
}
if {[llength $drc_errors]} {
  error "DRC failed; recovery bitstream will not be written"
}

write_bitstream -force $final_bit
file copy -force $final_bit $published_bit
puts "RECOVERY_DCP=$routed_dcp"
puts "FINAL_BIT=$published_bit"
puts "NEXT_STEP=User manually programs FINAL_BIT; this script never touches hardware."
close_design
exit
