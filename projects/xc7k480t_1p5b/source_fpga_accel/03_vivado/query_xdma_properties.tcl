open_project {E:/accelerator/project_1/project_1.xpr}
open_bd_design {E:/accelerator/project_1/project_1.srcs/sources_1/bd/design_1/design_1.bd}
set cell [get_bd_cells xdma_0]
puts "=== XDMA CONFIG PROPERTIES ==="
foreach prop [lsort [list_property $cell]] {
  if {[string match "CONFIG.*" $prop]} {
    puts "$prop=[get_property $prop $cell]"
  }
}
close_project
exit
