load_package advanced_device
package require ::quartus::io

set part 5CSEMA5F31C6
set pin V16
set io_standard "3.3-V LVTTL"

::quartus::io::load_device_database $part
puts [format "DOOMGPU_IO_OPTIONS part=%s pin=%s standard={%s}" \
    $part $pin $io_standard]
puts [format "DRIVE_STRENGTHS {%s}" \
    [::quartus::io::get_drive_strength $pin $io_standard]]
puts [format "SLEW_RATES {%s}" \
    [::quartus::io::get_slew_rates $io_standard]]
::quartus::io::unload_device_database
