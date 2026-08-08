set repo {C:/Users/minga/Desktop/vps/fpga_accel/01_hls/int8_gemv_prj/solution1/impl/ip}
set tmp {C:/Users/minga/Desktop/vps/fpga_accel/.inspect_hls_ip}
create_project inspect_hls_ip $tmp -part xc7k480tffg1156-2 -force
set_property ip_repo_paths [list $repo] [current_project]
update_ip_catalog -rebuild
create_bd_design inspect_bd
set ip [create_bd_cell -type ip -vlnv local.fpga:llm:int8_gemv_accel:1.0 gemv]

puts "=== INTERFACES ==="
foreach p [get_bd_intf_pins -of_objects $ip] {
  puts "PIN=[get_property NAME $p] MODE=[get_property MODE $p] VLNV=[get_property VLNV $p]"
}
puts "=== PINS ==="
foreach p [get_bd_pins -of_objects $ip] {
  puts "PIN=[get_property NAME $p] DIR=[get_property DIR $p] TYPE=[get_property TYPE $p]"
}
puts "=== ADDRESS SPACES ==="
foreach space [get_bd_addr_spaces] {
  puts "SPACE=[get_property NAME $space] PATH=[get_property PATH $space]"
}
puts "=== ADDRESS SEGMENTS ==="
foreach seg [get_bd_addr_segs] {
  puts "SEG=[get_property NAME $seg] PATH=[get_property PATH $seg] RANGE=[get_property RANGE $seg]"
}
close_project
exit
