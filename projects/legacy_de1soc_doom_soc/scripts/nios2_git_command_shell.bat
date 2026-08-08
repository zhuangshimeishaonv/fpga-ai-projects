@echo off
setlocal

rem Windows-only no-install replacement for Quartus 25.1's WSL launcher.
rem The caller must provide the existing tool locations below.  This wrapper
rem does not install, download, or modify either Quartus or Git for Windows.
if not defined DOOMGPU_NIOS2EDS_ROOT (
    echo DOOMGPU_NIOS2EDS_ROOT is not defined. 1>&2
    exit /b 2
)
if not defined DOOMGPU_QUARTUS_ROOT (
    echo DOOMGPU_QUARTUS_ROOT is not defined. 1>&2
    exit /b 2
)
if not defined DOOMGPU_GIT_USR_BIN (
    echo DOOMGPU_GIT_USR_BIN is not defined. 1>&2
    exit /b 2
)

set "SOPC_KIT_NIOS2=%DOOMGPU_NIOS2EDS_ROOT%"
set "QUARTUS_ROOTDIR=%DOOMGPU_QUARTUS_ROOT%"
set "QUARTUS_ROOTDIR_OVERRIDE=%DOOMGPU_QUARTUS_ROOT%"
set "PATH=%DOOMGPU_GIT_USR_BIN%;%DOOMGPU_NIOS2EDS_ROOT%\bin\gnu\H-x86_64-mingw32\bin;%DOOMGPU_NIOS2EDS_ROOT%\bin;%PATH%"

rem Quartus 25.1 emits WSL-style /mnt/c/... paths before it calls this
rem launcher.  Git/MSYS uses /c/... (or native C:/...) instead, so normalize
rem only the disposable generated makefiles in the current build directory.
if /I "%~1"=="make" (
    for /R %%F in (Makefile *.mk) do (
        if exist "%%F" "%DOOMGPU_GIT_USR_BIN%\sed.exe" -i -E "s#/mnt/([A-Za-z])/#\1:/#g" "%%F"
    )
)

%*
exit /b %ERRORLEVEL%
