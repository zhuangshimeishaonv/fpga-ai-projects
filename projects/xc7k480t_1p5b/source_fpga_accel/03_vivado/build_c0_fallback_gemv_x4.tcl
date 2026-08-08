# Build the timing-clean GEMV design with the IO master additionally mapped to
# DDR channel 0. The script creates an isolated project and never programs FPGA.
set output_root "E:/accelerator/project_1_c0_fallback"
set project_name "project_1_c0_fallback"
set c0_fallback 1
set final_bit "$output_root/output/design_1_wrapper_c0_fallback_gemv_x4.bit"

source "C:/Users/minga/Desktop/vps/fpga_accel/03_vivado/build_ddr_resetfix_gemv_x4.tcl"
