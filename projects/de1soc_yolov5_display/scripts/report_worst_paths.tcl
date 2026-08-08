package require ::quartus::project
package require ::quartus::sta

set project_dir "E:/FPGA_Projects/de1soc_yolov5_display/hardware/quartus"
set report_dir "$project_dir/output_files/timing_census"
file mkdir $report_dir
cd $project_dir
project_open yolov5_display -revision yolov5_display

create_timing_netlist
read_sdc
update_timing_netlist

set fabric_clock [get_clocks {*h2f_user0_clk}]
if {[get_collection_size $fabric_clock] != 1} {
    error "Expected exactly one h2f_user0_clk, found [get_collection_size $fabric_clock]"
}

report_timing \
    -from_clock $fabric_clock \
    -to_clock $fabric_clock \
    -setup \
    -npaths 5000 \
    -nworst 1 \
    -detail summary \
    -file "$report_dir/setup_all.rpt" \
    -panel_name "YOLOv5 display all setup paths"

report_timing \
    -from_clock $fabric_clock \
    -to_clock $fabric_clock \
    -setup \
    -npaths 250 \
    -nworst 1 \
    -detail full_path \
    -show_routing \
    -file "$report_dir/setup_routed_250.rpt" \
    -panel_name "YOLOv5 display routed setup paths"

delete_timing_netlist
project_close
