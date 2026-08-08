# Report MIG bus-skew constraints from the accepted routed Qwen checkpoint.
set checkpoint "E:/accelerator/project_1_qwen2g_c0_j2/project_1_qwen2g_c0_j2.runs/impl_1/design_1_wrapper_postroute_physopt.dcp"
set report_file "E:/accelerator/project_1_qwen2g_c0_j2/reports/final_bus_skew.rpt"

if {![file exists $checkpoint]} {
  error "Post-route checkpoint not found: $checkpoint"
}

open_checkpoint $checkpoint
report_bus_skew -file $report_file
puts "BUS_SKEW_REPORT=$report_file"
close_design
exit
