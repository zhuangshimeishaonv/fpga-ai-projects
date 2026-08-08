@echo off
"C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\quartus_pgm.exe" -m JTAG -c 1 -o "p;C:\FPGA\de1soc_doom_desktop\de1soc_doom.sof@2"
exit /b %ERRORLEVEL%
