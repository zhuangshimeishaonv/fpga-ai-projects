set root [file normalize [file dirname [info script]]]
cd $root

set project_name qwen2g_generate_q14_10_score22_banked4_prj
set output_zip [file join $root output qwen2g_generate_q14_10_score22_banked4.zip]

open_project -reset $project_name
set_top qwen2g_generate
add_files src/qwen2g_decode.cpp \
  -cflags "-I./src -I../06_hls_ops/src -std=c++14"
open_solution -reset solution1
set_part xc7k480tffg1156-2
create_clock -period 7.5 -name default
config_interface -m_axi_addr64

csynth_design
file mkdir [file dirname $output_zip]
export_design -format ip_catalog -rtl verilog \
  -vendor local.fpga -library llm -version 1.3 \
  -display_name "Qwen2G Q14.10 Score22 Banked4 Generator" \
  -description "Qwen2.5 INT8 engine with 4-token banked linear lanes, 256 parallel MACs, 24-bit Q10 activations, 22-bit Q8 attention scores, and 512-bit KV words" \
  -output $output_zip

puts "QWEN2G_Q14_10_SCORE22_BANKED4_IP=$output_zip"
close_project
exit
