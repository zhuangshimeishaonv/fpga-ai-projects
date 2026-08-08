set root [file normalize [file dirname [info script]]]
set project_name batch_linear_prj
set top_name batch_linear_4x16x8
cd $root

open_project -reset $project_name
set_top $top_name
add_files src/batch_linear.cpp -cflags "-I./src -std=c++14"
add_files -tb tb/batch_linear_tb.cpp -cflags "-I./src -std=c++14"
open_solution -reset solution1
set_part xc7k480tffg1156-2
create_clock -period 7.5 -name default
config_interface -m_axi_addr64

csim_design -clean
csynth_design
file mkdir [file join $root output]
export_design -format ip_catalog -rtl verilog \
    -output [file join $root output batch_linear_4x16x8.zip] \
    -vendor local.fpga -library llm -version 1.0 \
    -description "512-MAC prefill and 64-MAC decode INT8 linear engine"

close_project
exit
