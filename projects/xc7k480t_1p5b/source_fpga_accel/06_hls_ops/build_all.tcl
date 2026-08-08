set script_dir [file normalize [file dirname [info script]]]
cd $script_dir

file mkdir [file join $script_dir output]

set operators {
  {rmsnorm_accel RMSNorm}
  {rope_accel RoPE}
  {softmax_accel Stable_Softmax}
  {swiglu_accel SwiGLU}
  {elementwise_mul_accel Elementwise_Multiply}
  {residual_requant_accel Residual_Requantize}
  {causal_attention_accel Causal_Attention_KV_Cache}
}

foreach operator $operators {
  lassign $operator top display_name
  puts "=== Building $top ==="
  open_project -reset ${top}_prj
  set_top $top
  add_files [file join $script_dir src transformer_ops.cpp] \
    -cflags "-I[file join $script_dir src] -std=c++14"
  open_solution -reset solution1 -flow_target vivado
  set_part {xc7k480tffg1156-2}
  create_clock -period 7.5 -name default
  config_interface -m_axi_addr64
  config_interface -m_axi_alignment_byte_size 16
  config_interface -m_axi_max_widen_bitwidth 128

  csynth_design
  export_design -format ip_catalog \
    -output [file join $script_dir output ${top}.zip] \
    -vendor {local.fpga} -library {llm} -version {1.0} \
    -display_name $display_name
  close_project
}

puts "=== All Transformer operators synthesized and exported ==="
exit
