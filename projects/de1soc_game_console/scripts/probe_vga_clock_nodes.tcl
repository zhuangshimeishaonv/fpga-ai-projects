package require ::quartus::project
package require ::quartus::sta

project_open gpu_bridge_gate
create_timing_netlist
read_sdc
update_timing_netlist

foreach pattern [list {*h2f_user0_clk*} {*pixel_phase*} {*VGA_CLK*}] {
    puts "PROBE pattern=$pattern"
    foreach_in_collection node [get_pins $pattern] {
        puts "PIN [get_node_info -name $node]"
    }
    foreach_in_collection node [get_registers $pattern] {
        puts "REG [get_node_info -name $node]"
    }
    foreach_in_collection node [get_ports $pattern] {
        puts "PORT [get_node_info -name $node]"
    }
}

delete_timing_netlist
project_close
