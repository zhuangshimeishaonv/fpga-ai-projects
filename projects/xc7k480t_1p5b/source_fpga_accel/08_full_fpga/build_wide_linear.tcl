set script_dir [file dirname [file normalize [info script]]]
cd $script_dir

open_project -reset wide_linear_prj
set_top wide_linear_4x16
add_files src/wide_linear.cpp -cflags "-I./src -std=c++14"
add_files -tb tb/wide_linear_tb.cpp -cflags "-I./src -std=c++14"
open_solution -reset solution1
set_part xc7k480tffg1156-2
create_clock -period 7.5 -name default

csim_design -clean
csynth_design

file mkdir output
export_design -format ip_catalog -rtl verilog \
  -vendor local.fpga -library llm -version 2.0 \
  -display_name "Qwen Wide Linear 4x16" \
  -description "512-bit 64-MAC INT8 linear tile engine" \
  -output [file join $script_dir output wide_linear_4x16.zip]

puts "WIDE_LINEAR_IP=[file join $script_dir output wide_linear_4x16.zip]"
close_project

