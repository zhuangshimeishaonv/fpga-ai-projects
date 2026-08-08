package require -exact qsys 25.1

if {$argc != 1} {
    error "usage: qsys-script --script=verify_hps_ddr_geometry.tcl <qsys-file>"
}

load_system [lindex $argv 0]

array set expected {
    MEM_DQ_WIDTH 32
    MEM_DQ_PER_DQS 8
    MEM_ROW_ADDR_WIDTH 15
    MEM_COL_ADDR_WIDTH 10
    MEM_BANKADDR_WIDTH 3
    MEM_IF_DQ_WIDTH 32
    MEM_IF_DQS_WIDTH 4
    MEM_IF_ROW_ADDR_WIDTH 15
    MEM_IF_COL_ADDR_WIDTH 10
    MEM_IF_BANKADDR_WIDTH 3
    desired_mpu_clk_mhz 800.0
    use_default_mpu_clk 0
    main_pll_m 63
    main_pll_n 0
}

set failed 0
foreach parameter [lsort [array names expected]] {
    set actual [get_instance_parameter_value hps $parameter]
    puts "$parameter=$actual (expected $expected($parameter))"
    if {$actual != $expected($parameter)} {
        set failed 1
    }
}

if {$failed} {
    error "HPS DDR/clock verification FAILED"
}

puts "HPS DDR/clock verification PASSED"
