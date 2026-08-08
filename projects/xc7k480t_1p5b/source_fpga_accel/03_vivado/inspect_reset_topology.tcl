set project_path {E:/accelerator/project_1_resetfix/project_1_resetfix.xpr}
open_project $project_path
open_bd_design [get_files */design_1.bd]

foreach cell_name {mig_7series_0 mig_7series_1 xdma_0 proc_sys_reset_0 proc_sys_reset_1 util_vector_logic_0} {
  set cell [get_bd_cells -quiet $cell_name]
  if {[llength $cell] == 0} {
    puts "CELL $cell_name MISSING"
    continue
  }
  puts "=== CELL $cell_name ==="
  foreach prop {VLNV CONFIG.SYS_RST CONFIG.RESET_TYPE CONFIG.C_AUX_RESET_HIGH CONFIG.C_EXT_RESET_HIGH CONFIG.C_NUM_PERP_RST CONFIG.C_NUM_PERP_ARESETN} {
    set value [get_property -quiet $prop $cell]
    if {$value ne ""} { puts "$prop=$value" }
  }
  foreach pin [get_bd_pins -quiet -of_objects $cell -filter {NAME =~ *rst* || NAME =~ *reset* || NAME =~ *locked* || NAME =~ *ui_clk* || NAME =~ *aresetn*}] {
    set nets [get_bd_nets -quiet -of_objects $pin]
    puts "PIN [get_property NAME $pin] DIR=[get_property DIR $pin] NET=$nets"
  }
}

validate_bd_design
close_project
exit
