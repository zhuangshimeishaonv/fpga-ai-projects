package require -exact qsys 25.1

set project_root [pwd]
set qsys_file [file join $project_root hardware hps_ddr hps_ddr.qsys]

load_system $qsys_file
set_instance_parameter_value hps desired_mpu_clk_mhz 800.0
set_instance_parameter_value hps use_default_mpu_clk false

puts "desired_mpu_clk_mhz=[get_instance_parameter_value hps desired_mpu_clk_mhz]"
puts "use_default_mpu_clk=[get_instance_parameter_value hps use_default_mpu_clk]"
puts "main_pll_m=[get_instance_parameter_value hps main_pll_m]"
puts "main_pll_n=[get_instance_parameter_value hps main_pll_n]"

save_system $qsys_file
