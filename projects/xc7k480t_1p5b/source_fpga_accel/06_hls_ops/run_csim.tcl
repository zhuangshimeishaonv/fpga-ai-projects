set script_dir [file normalize [file dirname [info script]]]
cd $script_dir

open_project -reset transformer_ops_csim_prj
set_top rmsnorm_accel
add_files [file join $script_dir src transformer_ops.cpp] \
  -cflags "-I[file join $script_dir src] -std=c++14"
add_files -tb [file join $script_dir tb transformer_ops_tb.cpp] \
  -cflags "-I[file join $script_dir src] -std=c++14"

open_solution -reset solution1 -flow_target vivado
set_part {xc7k480tffg1156-2}
create_clock -period 7.5 -name default
config_interface -m_axi_addr64
config_interface -m_axi_alignment_byte_size 16
config_interface -m_axi_max_widen_bitwidth 128

csim_design -clean

close_project
exit
