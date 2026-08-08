create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_clock_uncertainty

# KEY and SW are human-operated asynchronous controls. They are synchronized
# or sampled only for this synthesis smoke harness; they are not a production
# data interface.
set_false_path -from [get_ports {KEY[*]}]
set_false_path -from [get_ports {SW[*]}]
set_false_path -to [get_ports {LEDR[*]}]
