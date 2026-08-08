# Usage:
#   E:/vivado/Vivado/2022.2/bin/vivado.bat -mode batch \
#     -source probe_c0_fallback_mapping.tcl -nojournal
# Expected output: GEMV_IO_C0_MAPPING=PASS and a validated probe BD.

set probe_root "E:/accelerator/c0_fallback_mapping_probe"
set source_bd_tcl "E:/accelerator/project_1/design_1_gemv_x4.tcl"
set gemv_repo "C:/Users/minga/Desktop/vps/fpga_accel/01_hls/int8_gemv_prj/solution1/impl/ip"

set_param board.repoPaths {C:/VivadoBoards}
create_project c0_fallback_mapping_probe $probe_root \
  -part xc7k480tffg1156-2 -force
set_property BOARD_PART tiferking.cn:ypcb003381p1:part0:1.0 [current_project]
set_property ip_repo_paths [list $gemv_repo] [current_project]
update_ip_catalog -rebuild
source $source_bd_tcl
open_bd_design [get_files design_1.bd]

set io_space [get_bd_addr_spaces int8_gemv_accel_0/Data_m_axi_gmem_io]
set c0_seg [get_bd_addr_segs mig_7series_0/c0_memmap/c0_memaddr]
set excluded_c0 [get_bd_addr_segs -excluded \
  /int8_gemv_accel_0/Data_m_axi_gmem_io/SEG_mig_7series_0_c0_memaddr]
if {[llength $excluded_c0] != 1} {
  error "Expected one excluded C0 segment in GEMV IO space, found [llength $excluded_c0]"
}
include_bd_addr_seg $excluded_c0
assign_bd_address -offset 0x00000000 -range 0x80000000 \
  -target_address_space $io_space $c0_seg -force
validate_bd_design

set found 0
foreach seg [get_bd_addr_segs -of_objects $io_space] {
  set offset [get_property OFFSET $seg]
  set range [get_property RANGE $seg]
  puts "GEMV_IO_SEG=[get_property NAME $seg] OFFSET=$offset RANGE=$range"
  if {$offset == 0 && $range == 0x80000000 &&
      [string match *c0_memaddr* [get_property NAME $seg]]} {
    set found 1
  }
}
if {!$found} {
  error "GEMV IO C0 mapping was not present after assignment"
}

puts "GEMV_IO_C0_MAPPING=PASS"
puts "NEXT_STEP=Run build_c0_fallback_gemv_x4.tcl; user programs the resulting bit manually."
close_project
exit
