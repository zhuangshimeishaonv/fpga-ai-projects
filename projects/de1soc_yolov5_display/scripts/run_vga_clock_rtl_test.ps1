$ErrorActionPreference = 'Stop'

$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$rtl = '/mnt/e/FPGA_Projects/de1soc_yolov5_display/hardware/rtl/voxel_vga_scanout.sv'
$tb = '/mnt/e/FPGA_Projects/de1soc_yolov5_display/sim/tb_vga_pixel_clock.sv'
$build = '/tmp/de1soc-yolov5-vga-clock'

# Reproduce the deployed failure: 80 MHz divided by four is 20 MHz.
& wsl bash -lc "mkdir -p $build && iverilog -g2012 -s tb_vga_pixel_clock -Ptb_vga_pixel_clock.FABRIC_PERIOD_PS=12500 -o $build/vga80.vvp $rtl $tb && vvp $build/vga80.vvp"
if ($LASTEXITCODE -eq 0) {
    throw '80 MHz regression unexpectedly produced a valid 25 MHz VGA clock'
}
'VGA_80MHZ_UNSUPPORTED_MODE_REPRODUCED'

# Verify the corrected GPU domain: 100 MHz divided by four is 25 MHz.
& wsl bash -lc "iverilog -g2012 -s tb_vga_pixel_clock -Ptb_vga_pixel_clock.FABRIC_PERIOD_PS=10000 -o $build/vga100.vvp $rtl $tb && vvp $build/vga100.vvp"
if ($LASTEXITCODE -ne 0) { throw '100 MHz VGA clock regression failed' }
'VGA_100MHZ_640X480_CLOCK_PASS'
