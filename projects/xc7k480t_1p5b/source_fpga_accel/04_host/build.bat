@echo off
setlocal
if not defined VSCMD_VER (
  if not exist "%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" exit /b 1
  for /f "usebackq tokens=*" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do call "%%i\VC\Auxiliary\Build\vcvars64.bat" >nul
  if not defined VSCMD_VER exit /b 1
)
if not exist bin mkdir bin
cl.exe /nologo /std:c17 /O2 /W4 /WX /TC /Febin\gemv_host.exe gemv_host.c /link setupapi.lib
exit /b %errorlevel%
