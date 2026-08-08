# Compare the vendor XDMA/MIG reset topology with the current accelerator BD.
# Usage:
#   vivado -mode batch -source compare_vendor_ddr_topology.tcl \
#     -log compare_vendor_ddr_topology.log -nojournal

set vendor_project {E:/BaiduNetdiskDownload/LC480T/YPCB-00338-1P1/XDMA_480T_n_clear/XDMA_480T_n/XDMA_480T_n.xpr}
set current_project_path {E:/accelerator/project_1_resetfix/project_1_resetfix.xpr}

proc dump_topology {label project_path} {
  puts "===== $label ====="
  open_project $project_path
  set bd_file [lindex [get_files -quiet *.bd] 0]
  if {$bd_file eq ""} {
    error "No block design found in $project_path"
  }
  open_bd_design $bd_file

  foreach cell [get_bd_cells -quiet -hierarchical] {
    set vlnv [get_property VLNV $cell]
    if {[string match "*xdma*" $vlnv] ||
        [string match "*mig_7series*" $vlnv] ||
        [string match "*proc_sys_reset*" $vlnv]} {
      puts "CELL [get_property NAME $cell] VLNV=$vlnv"
      foreach prop {CONFIG.SYS_RST CONFIG.RESET_TYPE CONFIG.C_AUX_RESET_HIGH CONFIG.C_EXT_RESET_HIGH} {
        set value [get_property -quiet $prop $cell]
        if {$value ne ""} {
          puts "  $prop=$value"
        }
      }
      foreach pin [get_bd_pins -quiet -of_objects $cell] {
        set name [get_property NAME $pin]
        if {[regexp -nocase {(rst|reset|locked|ui_clk|aresetn|sys_clk)} $name]} {
          set net [get_bd_nets -quiet -of_objects $pin]
          set peers {}
          if {$net ne ""} {
            foreach peer [get_bd_pins -quiet -of_objects $net] {
              if {$peer ne $pin} { lappend peers [get_property NAME $peer] }
            }
            foreach peer [get_bd_ports -quiet -of_objects $net] {
              lappend peers [get_property NAME $peer]
            }
          }
          puts "  PIN $name DIR=[get_property DIR $pin] NET=$net PEERS=[lsort $peers]"
        }
      }
    }
  }
  # Old vendor output products are locked in Vivado 2022.2. Topology queries
  # are still valid, but validation would abort before the second project.
  catch {validate_bd_design} validation_message
  if {$validation_message ne ""} {
    puts "VALIDATION=$validation_message"
  }
  close_project
}

dump_topology VENDOR $vendor_project
dump_topology CURRENT $current_project_path
exit
