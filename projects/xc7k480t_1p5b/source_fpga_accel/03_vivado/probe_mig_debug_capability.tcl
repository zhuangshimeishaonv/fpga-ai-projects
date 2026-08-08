# Inspect the dual-controller MIG in an isolated project. This script is
# read-only with respect to the accepted and development projects and never
# synthesizes, programs hardware, or reboots the host.
set output_root "E:/accelerator/mig_debug_probe"
set project_name "mig_debug_probe"
set source_bd_tcl "E:/accelerator/project_1/design_1_gemv_x4.tcl"
set gemv_repo "C:/Users/minga/Desktop/vps/fpga_accel/01_hls/int8_gemv_prj/solution1/impl/ip"
set report_file "$output_root/mig_debug_capability.txt"

file mkdir $output_root
set_param board.repoPaths {C:/VivadoBoards}
create_project $project_name $output_root -part xc7k480tffg1156-2 -force
set_property BOARD_PART tiferking.cn:ypcb003381p1:part0:1.0 [current_project]
set_property ip_repo_paths [list $gemv_repo] [current_project]
update_ip_catalog -rebuild

source $source_bd_tcl
open_bd_design [get_files design_1.bd]
set mig [get_bd_cells mig_7series_0]
if {[llength $mig] != 1} {
  error "Expected exactly one mig_7series_0 cell"
}

set channel [open $report_file w]
puts $channel "MIG_VLNV=[get_property VLNV $mig]"
puts $channel "MIG_BOARD_PARAM=[get_property CONFIG.BOARD_MIG_PARAM $mig]"
puts $channel "MIG_PROPERTIES_BEGIN"
foreach property [lsort [list_property $mig]] {
  if {[string match "CONFIG.*" $property]} {
    puts $channel "$property=[get_property $property $mig]"
  }
}
puts $channel "MIG_PROPERTIES_END"
puts $channel "MIG_PINS_BEGIN"
foreach pin [lsort [get_bd_pins -of_objects $mig]] {
  puts $channel "[get_property NAME $pin] DIR=[get_property DIR $pin] TYPE=[get_property TYPE $pin]"
}
puts $channel "MIG_PINS_END"
puts $channel "MIG_INTERFACES_BEGIN"
foreach pin [lsort [get_bd_intf_pins -of_objects $mig]] {
  puts $channel "[get_property NAME $pin] MODE=[get_property MODE $pin] VLNV=[get_property VLNV $pin]"
}
puts $channel "MIG_INTERFACES_END"
close $channel

puts "MIG_DEBUG_CAPABILITY_REPORT=$report_file"
puts "NEXT_STEP=Use the reported 2022.2 properties and ports to create an isolated C1 calibration ILA build."
close_project
