set project_file {E:/accelerator/project_1/project_1.xpr}
set report_dir {E:/accelerator/project_1/gemv_x4_reports}
set final_bit {E:/accelerator/project_1/project_1.runs/impl_1/design_1_wrapper_gemv_x4.bit}
file mkdir $report_dir

open_project $project_file
set bd_file [get_files -quiet */design_1.bd]
open_bd_design $bd_file
validate_bd_design
save_bd_design
generate_target all $bd_file
export_ip_user_files -of_objects $bd_file -no_script -sync -force -quiet
update_compile_order -fileset sources_1

reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
set synth_status [get_property STATUS [get_runs synth_1]]
puts "GEMV_X4_SYNTH_STATUS=$synth_status"
if {![string match {*Complete*} $synth_status]} {
  error "GEMV x4 synthesis did not complete: $synth_status"
}

reset_run impl_1
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
set impl_status [get_property STATUS [get_runs impl_1]]
puts "GEMV_X4_IMPL_STATUS=$impl_status"
if {![string match {*Complete*} $impl_status]} {
  error "GEMV x4 implementation did not complete: $impl_status"
}

open_run impl_1
set setup_path [get_timing_paths -quiet -delay_type max -max_paths 1]
set hold_path [get_timing_paths -quiet -delay_type min -max_paths 1]
set wns [get_property SLACK $setup_path]
set whs [get_property SLACK $hold_path]
puts "GEMV_X4_WNS=$wns"
puts "GEMV_X4_WHS=$whs"

report_timing_summary -delay_type min_max -report_unconstrained \
  -max_paths 20 -file $report_dir/final_timing_summary.rpt
report_route_status -file $report_dir/final_route_status.rpt
report_utilization -hierarchical -file $report_dir/final_utilization.rpt
report_drc -file $report_dir/final_drc.rpt
report_bus_skew -warn_on_violation -file $report_dir/final_bus_skew.rpt

set generated_bit {E:/accelerator/project_1/project_1.runs/impl_1/design_1_wrapper.bit}
if {[file exists $generated_bit]} {
  file copy -force $generated_bit $final_bit
  puts "GEMV_X4_BITSTREAM=$final_bit"
}

if {$wns < 0.0 || $whs < 0.0} {
  error "GEMV x4 implementation fails timing: WNS=$wns WHS=$whs"
}

puts "GEMV_X4_BUILD=SUCCESS"
close_design
close_project
exit
