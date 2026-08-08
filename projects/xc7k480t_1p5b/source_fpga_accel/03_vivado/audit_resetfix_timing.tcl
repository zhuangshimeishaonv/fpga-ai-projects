set project_file "E:/accelerator/project_1_resetfix/project_1_resetfix.xpr"
set reset_xdc "C:/Users/minga/Desktop/vps/fpga_accel/03_vivado/mig_reset_cdc.xdc"
set report_dir "E:/accelerator/project_1_resetfix/reports"
set run_bit "E:/accelerator/project_1_resetfix/project_1_resetfix.runs/impl_1/design_1_wrapper.bit"
set final_bit "E:/accelerator/project_1_resetfix/output/design_1_wrapper_ddr_resetfix_gemv_x4.bit"

open_project $project_file
open_run impl_1
read_xdc $reset_xdc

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
puts "AUDIT_MIG_ASYNC_PRE_PINS=[llength $mig_async_pre]"

report_exceptions -coverage -file "$report_dir/reset_cdc_exception_coverage.rpt"
report_timing_summary -delay_type min_max -max_paths 50 -report_unconstrained \
  -file "$report_dir/final_timing_with_reset_cdc.rpt"
report_clock_interaction -file "$report_dir/final_clock_interaction_with_reset_cdc.rpt"
set bus_skew_report [report_bus_skew -warn_on_violation -return_string]
set bus_skew_fd [open "$report_dir/final_bus_skew_with_reset_cdc.rpt" w]
puts $bus_skew_fd $bus_skew_report
close $bus_skew_fd
if {[string first "VIOLATED" $bus_skew_report] >= 0} {
  error "Bus skew report contains violations"
}

report_drc -file "$report_dir/final_drc_with_reset_cdc.rpt"
set drc_errors [get_drc_violations -quiet -filter {SEVERITY == Error}]
if {[llength $drc_errors]} {
  error "DRC contains [llength $drc_errors] error(s)"
}

set setup_paths [get_timing_paths -delay_type max -max_paths 1]
set hold_paths [get_timing_paths -delay_type min -max_paths 1]
if {![llength $setup_paths] || ![llength $hold_paths]} {
  error "Unable to obtain setup/hold timing paths"
}

set wns [get_property SLACK [lindex $setup_paths 0]]
set whs [get_property SLACK [lindex $hold_paths 0]]
set unconstrained [check_timing -override_defaults no_clock -return_string]
puts "AUDIT_WNS=$wns"
puts "AUDIT_WHS=$whs"
puts "AUDIT_NO_CLOCK_BEGIN"
puts $unconstrained
puts "AUDIT_NO_CLOCK_END"

if {$wns < 0.0 || $whs < 0.0} {
  error "Timing still fails after the narrow reset CDC exception"
}

if {![file exists $run_bit]} {
  error "Implementation bitstream is missing: $run_bit"
}
file mkdir [file dirname $final_bit]
file copy -force $run_bit $final_bit
puts "AUDIT_FINAL_BIT=$final_bit"

close_project
