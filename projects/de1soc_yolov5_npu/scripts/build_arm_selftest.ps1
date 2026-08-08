$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$linuxRoot = (wsl wslpath -a ($root -replace '\\','/')).Trim()
wsl bash -lc "set -e; cd '$linuxRoot/software/selftest'; mkdir -p build; arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfloat-abi=soft -O2 -g3 -ffreestanding -fno-builtin -fno-stack-protector -Wall -Wextra -Werror -nostdlib -nostartfiles -Wl,--build-id=none -Wl,-Map,build/npu-selftest.map -T linker.ld startup.S main.c -lgcc -o build/npu-selftest.elf; arm-none-eabi-objcopy -O binary build/npu-selftest.elf build/npu-selftest.bin; arm-none-eabi-size build/npu-selftest.elf"
if ($LASTEXITCODE -ne 0) { throw "ARM self-test build failed: $LASTEXITCODE" }
Get-FileHash -Algorithm SHA256 -LiteralPath `
    (Join-Path $root 'software\selftest\build\npu-selftest.elf'), `
    (Join-Path $root 'software\selftest\build\npu-selftest.bin')
