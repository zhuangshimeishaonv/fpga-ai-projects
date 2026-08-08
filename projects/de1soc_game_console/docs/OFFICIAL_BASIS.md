# Official design basis

## Target

- Board: Terasic DE1-SoC, Rev.H-compatible
- FPGA/HPS: Cyclone V SoC `5CSEMA5F31C6`
- FPGA tools: Quartus Prime Lite 25.1
- Runtime: Cortex-A9 bare metal; no Linux and no U-Boot
- Initial load/debug: JTAG only

## Board facts

Terasic documents 1 GiB of HPS DDR3 as two 256M x 16 devices on a 32-bit bus,
with a 400 MHz target clock. Visual inspection of sheet 15 of the Terasic
schematic identifies both devices as `IS43TR16256A-15HBL`.

Terasic's board-revision page states that the Rev.G to Rev.H hardware change is
the JTAG chain. The HPS DDR3 circuit and its parameters are therefore unchanged
for the Rev.H-compatible design.

## DDR3 geometry and timing

The memory geometry is derived from the ISSI 256M x 16 device organization:

- two x16 devices in parallel: 32 data bits
- four DQS byte lanes
- 15 row bits
- 10 column bits
- three bank bits
- one chip-select/rank
- total capacity: 1 GiB

At the board's 400 MHz memory clock (`tCK = 2.5 ns`), the -15H device supports
CL6/CWL5. The conservative controller inputs used by the generator are:

- `tRCD = 13.5 ns`
- `tRP = 13.5 ns`
- `tRAS = 36 ns`
- `tRFC = 260 ns`
- `tREFI = 7.8 us`
- `tFAW = 50 ns` for a 2 KiB page
- `tRRD = 10 ns`
- `tWR = 15 ns`
- `tRTP = 10 ns`

## Primary sources

- Intel Cyclone V HPS Technical Reference Manual:
  https://docs.altera.com/r/docs/683126/current
- Intel AN 796, Cyclone V/Arria V SoC design guidelines:
  https://www.intel.com/content/www/us/en/docs/programmable/683360.html
- Terasic DE1-SoC resources and Rev.H CD metadata:
  https://www.terasic.com.tw/cgi-bin/page/archive.pl?CategoryNo=205&Language=English&No=836&PartNo=4
- Terasic board revision notes:
  https://www.terasic.com.tw/cgi-bin/page/archive.pl?Language=English&No=886
- ISSI IS43TR16256A data sheet:
  https://www.issi.com/WW/pdf/43-46TR16256A-85120AL.pdf
- Quartus 25.1 installed DE1-SoC baseline package:
  `E:\intelFPGA_lite\25.1\quartus\common\devplatforms\DE1_SoC_Board`

## Non-sources

No file under the previous Doom/Linux/HPS build directories is an input to
this design. In particular, no old `.qsys`, handoff directory, SPL/SFP,
preloader binary, U-Boot binary, DTB, kernel, RBF, or TF-card image may be
copied into this project.

