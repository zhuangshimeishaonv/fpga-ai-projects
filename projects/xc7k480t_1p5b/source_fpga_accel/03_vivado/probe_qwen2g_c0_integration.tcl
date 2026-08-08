# Validate the complete Qwen2G BD without synthesis, programming, or reboot.
set output_root "E:/accelerator/project_1_qwen2g_probe"
set project_name "project_1_qwen2g_probe"
source "C:/Users/minga/Desktop/vps/fpga_accel/03_vivado/configure_qwen2g_c0_bd.tcl"

set summary_file "$output_root/integration_summary.txt"
set handle [open $summary_file w]
puts $handle "QWEN2G_BD_VALID=1"
puts $handle "PART=[get_property PART [current_project]]"
puts $handle "BOARD_PART=[get_property BOARD_PART [current_project]]"
puts $handle "SMARTCONNECT_NUM_SI=[get_property CONFIG.NUM_SI [get_bd_cells smartconnect_0]]"
puts $handle "SMARTCONNECT_NUM_MI=[get_property CONFIG.NUM_MI [get_bd_cells smartconnect_0]]"
puts $handle "SMARTCONNECT_NUM_CLKS=[get_property CONFIG.NUM_CLKS [get_bd_cells smartconnect_0]]"
puts $handle "QWEN_CLOCK_NET=[get_bd_nets -of_objects [get_bd_pins qwen2g_generate_0/ap_clk]]"
puts $handle "QWEN_RESET_NET=[get_bd_nets -of_objects [get_bd_pins qwen2g_generate_0/ap_rst_n]]"
foreach suffix {
  Data_m_axi_gmem_w
  Data_m_axi_gmem_scale
  Data_m_axi_gmem_param
  Data_m_axi_gmem_kv
  Data_m_axi_gmem_tokens
} {
  set space [get_bd_addr_spaces qwen2g_generate_0/$suffix]
  puts $handle "ADDRESS_SPACE=$space"
  foreach seg [get_bd_addr_segs -of_objects $space] {
    puts $handle "  SEGMENT=$seg OFFSET=[get_property OFFSET $seg] RANGE=[get_property RANGE $seg]"
  }
}
close $handle
puts "QWEN2G_INTEGRATION_SUMMARY=$summary_file"
close_project
exit
