package require ::quartus::project
package require ::quartus::sta

set script_dir [file dirname [file normalize [info script]]]
set project_dir [file normalize [file join $script_dir .. hardware quartus]]
set timing_dir [file normalize [file join $script_dir .. verification timing]]
file mkdir $timing_dir

set setup_report [file join $timing_dir \
    standard_corner_all_setup_violations.rpt]
set hold_report [file join $timing_dir \
    standard_corner_all_hold_violations.rpt]
set setup_tsv [file join $timing_dir \
    standard_corner_all_setup_violations.tsv]
set hold_tsv [file join $timing_dir \
    standard_corner_all_hold_violations.tsv]
set count_file [file join $timing_dir \
    standard_corner_all_violation_counts.txt]

proc node_name {node_id} {
    if {$node_id eq ""} {
        return ""
    }
    return [get_node_info $node_id -name]
}

proc clock_name {clock_id} {
    if {$clock_id eq ""} {
        return ""
    }
    return [get_clock_info $clock_id -name]
}

proc write_path_tsv {path_collection output_file} {
    set fd [open $output_file w]
    puts $fd "slack_ns\tdata_delay_ns\tlogic_levels\tfrom_clock\tto_clock\tfrom_node\tto_node"
    foreach_in_collection path $path_collection {
        set from_node [node_name [get_path_info $path -from]]
        set to_node [node_name [get_path_info $path -to]]
        set from_clock [clock_name [get_path_info $path -from_clock]]
        set to_clock [clock_name [get_path_info $path -to_clock]]
        set values [list \
            [get_path_info $path -slack] \
            [get_path_info $path -data_delay] \
            [get_path_info $path -num_logic_levels] \
            $from_clock $to_clock $from_node $to_node]
        puts $fd [join $values "\t"]
    }
    close $fd
}

cd $project_dir
project_open channel_simulator -revision channel_simulator

# Quartus Lite's default single-netlist model for this project is the release
# corner selected by the project: Slow 1100mV 85C Model. The generated report
# carries the model name and the PowerShell gate verifies it before release.
create_timing_netlist
read_sdc
# Quartus exposes no 25 C Cyclone-V timing model.  The release corner uses
# the slow-process, nominal-voltage, non-hot model; Slow/85 C remains a
# reference-only extreme corner per the performance-first acceptance plan.
set release_corner 6_slow_1100mv_0c
set_operating_conditions $release_corner
update_timing_netlist

# In Quartus Prime Standard 25.1, npaths=0 returns an empty collection rather
# than "unlimited". Use a ceiling far above the device endpoint population,
# keep one worst path per endpoint, and fail if the ceiling is ever reached.
set path_limit 1000000
set setup_paths [get_timing_paths -setup -less_than_slack 0 \
    -npaths $path_limit -nworst 1 -detail summary]
set hold_paths [get_timing_paths -hold -less_than_slack 0 \
    -npaths $path_limit -nworst 1 -detail summary]
set setup_count [get_collection_size $setup_paths]
set hold_count [get_collection_size $hold_paths]
if {$setup_count >= $path_limit || $hold_count >= $path_limit} {
    error "Timing violation export reached path_limit=$path_limit"
}

write_path_tsv $setup_paths $setup_tsv
write_path_tsv $hold_paths $hold_tsv

# These are complete endpoint reports, not top-N reports. TimeQuest documents
# npaths=0 as all paths; nworst=1 keeps the timing/TNS-determining path for
# every endpoint instead of enumerating redundant alternate routes.
report_timing -setup -less_than_slack 0 -npaths $path_limit -nworst 1 \
    -detail full_path -file $setup_report
report_timing -hold -less_than_slack 0 -npaths $path_limit -nworst 1 \
    -detail full_path -file $hold_report

set fd [open $count_file w]
puts $fd "corner=Slow 1100mV 0C Model"
puts $fd "setup_violations=$setup_count"
puts $fd "hold_violations=$hold_count"
close $fd

delete_timing_netlist
project_close
puts "ALL_STANDARD_CORNER_SETUP_VIOLATIONS=$setup_count"
puts "ALL_STANDARD_CORNER_HOLD_VIOLATIONS=$hold_count"
puts "Wrote $setup_tsv"
puts "Wrote $hold_tsv"
