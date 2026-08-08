connect -url tcp:192.168.1.143:3121
puts "JTAG_TARGET_LIST_BEGIN"
jtag targets
puts "JTAG_TARGET_LIST_END"
puts "TARGET_LIST_BEGIN"
targets
puts "TARGET_LIST_END"
disconnect
exit
