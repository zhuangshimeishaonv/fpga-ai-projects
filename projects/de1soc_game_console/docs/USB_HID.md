# DE1-SoC bare-metal USB keyboard and mouse

## Hardware route

The two Type-A connectors are not FPGA-fabric pins and are not two HPS
controllers.  The board route is:

```
HPS USB1 DWC2 host -> dedicated ULPI pins -> USB3300 PHY
                   -> USB2512B high-speed 2-port hub
                   -> two Type-A connectors
```

`scripts/create_gpu_system.tcl` therefore enables `USB1_Mode=SDR` and
`USB1_PinMuxing=HPS I/O Set 0`, matching the Terasic DE1-SoC GHRD. USB0
remains unused. The generated IOCSR/pinmux handoff must be rebuilt together
with Stage0 whenever this setting changes.

## Software route

`software/common/usb_hid.c` is a freestanding, polling USB host implementation
for the Cyclone V HPS DesignWare USB2 controller at `0xFFB40000`. It supports:

- the board's high-speed USB2512B hub;
- both downstream ports;
- full-/low-speed split transactions through the hub;
- device/configuration/interface/endpoint enumeration;
- HID Boot Protocol keyboard interfaces;
- HID Boot Protocol mouse interfaces;
- non-blocking interrupt-IN polling;
- independent DATA0/DATA1 tracking and recovery for every interrupt endpoint;
- keyboard modifiers, mouse buttons, relative X/Y and wheel;
- fixed non-cacheable DMA memory in `0x03F00000..0x03FFFFFF`.

The menu, Doom and VoxelCraft link the same driver. Board pushbuttons remain
available as a recovery input if USB enumeration fails.

## Physical-board validation

The implementation was validated on the DE1-SoC with both Type-A ports
occupied:

- hub `0424:2512` (USB2512B);
- child devices `046d:c53f` and `1a2c:8fff`;
- two parsed boot-keyboard interfaces and one boot-mouse interface;
- runtime status `USB_HID_READY`, with no enumeration or transfer errors.

Full-/low-speed children behind the high-speed hub are transferred one maximum
packet per start-split/complete-split pair. Configuration descriptors longer
than one endpoint-zero packet are assembled across multiple split
transactions.

## Controls

| Context | Keyboard | Mouse |
|---|---|---|
| Console | arrows or A/D browse, Enter play, Escape system/back | wheel or horizontal motion browse, left click play, right click back |
| Doom | W/S move, A/D or arrows turn, Ctrl/left click fire, Space/right click use, Enter/Escape menus; hold Escape about 1.2 seconds to return to the console | relative X turns |
| Snake / Brick Blaster / Star Racer | arrows or A/D control; hold Escape about 1.2 seconds to return to the console | game-dependent |
| VoxelCraft | W/A/S/D move/strafe, arrows turn, Space jump, Shift sprint; hold Escape to return to the console | X/Y look, left break, right place, wheel hotbar |

All five games also retain a USB-independent recovery gesture: hold all four
DE1-SoC pushbuttons together to return to the console.

## Runtime diagnostics

The driver publishes a non-cacheable diagnostic block at `0x03FE8000`.
Run `scripts/jtag_probe_usb_hid.cfg` to observe VID/PID values, enumerated
keyboard/mouse counts, live key/mouse state, report count and transfer errors.
Status `4` means ready.

For endpoint-level faults, run `scripts/jtag_dump_hid_raw.cfg`. It reports the
packet count, active poll count, last transfer result, expected data toggle and
recovery count for each keyboard/mouse interrupt endpoint. A composite wireless
receiver can reset one logical endpoint's toggle without disturbing another;
the driver now treats `HC_DATATGL` separately and resynchronizes only the
affected endpoint. This prevents an active mouse endpoint from masking a
keyboard endpoint that has stopped delivering reports.

The implementation intentionally targets standards-compliant boot HID
interfaces. Vendor-only report-protocol receivers without a boot keyboard or
boot mouse interface are reported but are not interpreted.
