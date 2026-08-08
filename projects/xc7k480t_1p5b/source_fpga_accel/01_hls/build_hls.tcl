set script_dir [file normalize [file dirname [info script]]]
cd $script_dir

open_project -reset int8_gemv_prj
set_top int8_gemv_accel
add_files [file join $script_dir src int8_gemv.cpp] \
  -cflags "-I[file join $script_dir src] -std=c++14"
add_files -tb [file join $script_dir tb int8_gemv_tb.cpp] \
  -cflags "-I[file join $script_dir src] -std=c++14"

open_solution -reset solution1 -flow_target vivado
set_part {xc7k480tffg1156-2}
create_clock -period 7.5 -name default
config_interface -m_axi_addr64

csim_design -clean
csynth_design
export_design -format ip_catalog \
  -output [file join $script_dir output int8_gemv_accel.zip] \
  -vendor {local.fpga} -library {llm} -version {1.0} \
  -display_name {INT8 GEMV Accelerator}

close_project
exit
