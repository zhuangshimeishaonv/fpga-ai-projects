@echo off
setlocal
set "QUARTUS_PGM=C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\quartus_pgm.exe"
set "SOF=C:\FPGA\remote_quartus\incoming\de1soc_doom.sof"

if not exist "%QUARTUS_PGM%" exit /b 2
if not exist "%SOF%" exit /b 3

rem JTAG chain: device 1 is SOCVHPS; device 2 is the Cyclone V FPGA fabric.
"%QUARTUS_PGM%" -m JTAG -c 1 -o "p;%SOF%@2"
exit /b %ERRORLEVEL%
