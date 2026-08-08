set root [file normalize [file dirname [info script]]]
cd $root

open_project -reset qwen2g_generate_csim_prj
set_top qwen2g_generate
set cflags "-DQWEN2G_CONTROLLER_TEST -I./src -I../06_hls_ops/src -std=c++14"
add_files src/qwen2g_decode.cpp -cflags $cflags
add_files -tb tb/qwen2g_generate_tb.cpp -cflags $cflags
open_solution -reset solution1
set_part xc7k480tffg1156-2
create_clock -period 7.5 -name default
config_interface -m_axi_addr64

csim_design -clean
close_project
exit
