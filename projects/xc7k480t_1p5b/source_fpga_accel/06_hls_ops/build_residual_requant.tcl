set script_dir [file normalize [file dirname [info script]]]
cd $script_dir

set top residual_requant_accel
open_project -reset ${top}_prj
set_top $top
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
csynth_design
file mkdir [file join $script_dir output]
export_design -format ip_catalog \
  -output [file join $script_dir output ${top}.zip] \
  -vendor {local.fpga} -library {llm} -version {1.0} \
  -display_name {Residual_Requantize}

puts "RESIDUAL_REQUANT_IP=[file join $script_dir output ${top}.zip]"
puts "NEXT_STEP=Inspect solution1/syn/report/residual_requant_accel_csynth.rpt, then refresh the Vivado IP catalog."
close_project
exit
