connect -url tcp:localhost:3121
puts "JTAG_TARGET_LIST_BEGIN"
jtag targets
puts "JTAG_TARGET_LIST_END"
puts "TARGET_LIST_BEGIN"
targets
puts "TARGET_LIST_END"
disconnect
exit
