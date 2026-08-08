package require ::quartus::project
package require ::quartus::sta

set project_dir "E:/FPGA_Projects/de1soc_game_console/hardware/gpu_quartus"
set report_dir "$project_dir/output_files/vgx4_timing_census"
file mkdir $report_dir
cd $project_dir
project_open gpu_bridge_gate -revision gpu_bridge_gate

create_timing_netlist
read_sdc
update_timing_netlist

set gpu_clock [get_clocks {*h2f_user0_clk}]
if {[get_collection_size $gpu_clock] != 1} {
    error "Expected exactly one h2f_user0_clk, found [get_collection_size $gpu_clock]"
}

# Complete GPU-domain census.  The summary panel intentionally requests a
# large population so timing closure is driven by path families and slack
# distribution, never by iterating one critical path at a time.
report_timing \
    -from_clock $gpu_clock \
    -to_clock $gpu_clock \
    -setup \
    -npaths 5000 \
    -nworst 1 \
    -detail summary \
    -file "$report_dir/setup_all.rpt" \
    -panel_name "VGX4 all setup path families"

# Preserve routed detail for a broad representative population from the same
# implementation so logic depth, fanout, and placement can be classified.
report_timing \
    -from_clock $gpu_clock \
    -to_clock $gpu_clock \
    -setup \
    -npaths 250 \
    -nworst 1 \
    -detail full_path \
    -show_routing \
    -file "$report_dir/setup_routed_250.rpt" \
    -panel_name "VGX4 routed setup population"

report_timing \
    -from_clock $gpu_clock \
    -to_clock $gpu_clock \
    -hold \
    -npaths 2000 \
    -nworst 1 \
    -detail summary \
    -file "$report_dir/hold_all.rpt" \
    -panel_name "VGX4 all hold path families"

report_timing \
    -from_clock $gpu_clock \
    -to_clock $gpu_clock \
    -recovery \
    -npaths 1000 \
    -nworst 1 \
    -detail summary \
    -file "$report_dir/recovery_all.rpt" \
    -panel_name "VGX4 all recovery path families"

report_timing \
    -from_clock $gpu_clock \
    -to_clock $gpu_clock \
    -removal \
    -npaths 1000 \
    -nworst 1 \
    -detail summary \
    -file "$report_dir/removal_all.rpt" \
    -panel_name "VGX4 all removal path families"

delete_timing_netlist
project_close
