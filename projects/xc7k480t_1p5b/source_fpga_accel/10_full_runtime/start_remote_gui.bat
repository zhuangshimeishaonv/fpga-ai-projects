@echo off
setlocal
chcp 65001 >nul
set PYTHONUTF8=1
set "PYTHON=E:\accelerator\qwen2g\.venv\Scripts\pythonw.exe"
set "SCRIPT=C:\Users\minga\Desktop\vps\fpga_accel\10_full_runtime\remote_gui.py"

if not exist "%PYTHON%" (
  echo Python environment not found: %PYTHON%
  pause
  exit /b 1
)

start "FPGA Qwen Remote" "%PYTHON%" "%SCRIPT%"
