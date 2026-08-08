open_hw_manager
connect_hw_server -url 192.168.1.143:3121 -allow_non_jtag
puts "HW_TARGETS_BEGIN"
foreach target [get_hw_targets -quiet] {
  puts "TARGET=$target STATE=[get_property -quiet IS_OPENED $target]"
  if {[catch {open_hw_target $target} message]} {
    puts "OPEN_ERROR=$message"
    continue
  }
  foreach device [get_hw_devices -quiet] {
    puts "DEVICE=$device PART=[get_property -quiet PART $device] PROGRAMMED=[get_property -quiet PROGRAMMED $device]"
    foreach core [get_hw_cores -quiet -of_objects $device] {
      puts "CORE=$core TYPE=[get_property -quiet TYPE $core]"
    }
  }
  close_hw_target $target
}
puts "HW_TARGETS_END"
disconnect_hw_server
close_hw_manager
exit
