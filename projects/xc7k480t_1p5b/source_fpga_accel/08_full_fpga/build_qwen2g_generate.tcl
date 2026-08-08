set root [file normalize [file dirname [info script]]]
cd $root

open_project -reset qwen2g_generate_prj
set_top qwen2g_generate
add_files src/qwen2g_decode.cpp \
  -cflags "-I./src -I../06_hls_ops/src -std=c++14"
open_solution -reset solution1
set_part xc7k480tffg1156-2
create_clock -period 7.5 -name default
config_interface -m_axi_addr64

csynth_design
file mkdir output
export_design -format ip_catalog -rtl verilog \
  -vendor local.fpga -library llm -version 1.0 \
  -display_name "Qwen2G Persistent Generator" \
  -description "Persistent Qwen2.5 1.5B INT8 prompt and generation engine" \
  -output [file join $root output qwen2g_generate.zip]

puts "QWEN2G_GENERATE_IP=[file join $root output qwen2g_generate.zip]"
close_project
exit
