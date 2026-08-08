param(
    [string]$Remote = 'quartus-143',
    [string]$DeployDir = 'C:\Users\viva\de1soc_yolov5_display',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [string]$ModelPath = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$sof = Join-Path $root 'hardware\quartus\output_files\yolov5_display.sof'
$runtime = Join-Path $root 'software\runtime\build\runtime.bin'
$model = if ($ModelPath) {
    (Resolve-Path -LiteralPath $ModelPath).Path
} else {
    Join-Path $root 'models\compiled\yolov5n_int8.bin'
}
$ddrInit = Join-Path $root 'software\ddr_init\build\ddr_init.bin'
$haltCfg = Join-Path $root 'scripts\jtag_halt_hps.cfg'
$ddrCfg = Join-Path $root 'scripts\jtag_run_ddr_init.cfg'
$runCfg = Join-Path $root 'scripts\jtag_run_yolov5.cfg'
foreach ($file in @($sof, $runtime, $model, $ddrInit, $haltCfg, $ddrCfg,$runCfg)) {
    if (-not (Test-Path -LiteralPath $file)) {
        throw "Missing deployment artifact: $file"
    }
}

$remoteDir = $DeployDir.Replace('\', '/')
$mkdirCommand = "New-Item -ItemType Directory -Force -Path '$DeployDir' | Out-Null"
$mkdirEncoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($mkdirCommand))
ssh $Remote "powershell -NoProfile -EncodedCommand $mkdirEncoded"
if ($LASTEXITCODE -ne 0) { throw 'Remote directory creation failed' }
scp $sof "${Remote}:$remoteDir/yolov5_display.sof"
scp $runtime "${Remote}:$remoteDir/runtime.bin"
scp $model "${Remote}:$remoteDir/yolov5n_int8.bin"
scp $ddrInit "${Remote}:$remoteDir/ddr_init.bin"
scp $haltCfg "${Remote}:$remoteDir/jtag_halt_hps.cfg"
scp $ddrCfg "${Remote}:$remoteDir/jtag_run_ddr_init.cfg"
scp $runCfg "${Remote}:$remoteDir/jtag_run_yolov5.cfg"
if ($LASTEXITCODE -ne 0) { throw 'Artifact upload failed' }

$command = @"
`$ErrorActionPreference='Stop'
`$q='$QuartusRoot'
`$d='$DeployDir'
& "`$q\bin64\openocd.exe" -f "`$d\jtag_halt_hps.cfg"
if (`$LASTEXITCODE -ne 0) { throw 'HPS halt failed' }
& "`$q\bin64\quartus_pgm.exe" -c 1 -m JTAG -o "p;`$d\yolov5_display.sof@2"
if (`$LASTEXITCODE -ne 0) { throw 'SOF programming failed' }
# FPGA reconfiguration can leave a stale Cortex-A9 debug instruction
# transaction. Ask BootROM to return CPU0 to a clean halted context before
# OpenOCD accesses DDR and the FPGA bridges.
& "`$q\bin64\quartus_hps.exe" -c 1 --boot=2 -o I
if (`$LASTEXITCODE -ne 0) { throw 'BootROM warm-reset/halt failed' }
& "`$q\bin64\openocd.exe" -f "`$d\jtag_run_ddr_init.cfg"
if (`$LASTEXITCODE -ne 0) { throw 'JTAG-only DDR initialization failed' }
& "`$q\bin64\openocd.exe" -f "`$d\jtag_run_yolov5.cfg"
if (`$LASTEXITCODE -ne 0) { throw 'YOLOv5 runtime failed' }
"@
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
ssh $Remote "powershell -NoProfile -EncodedCommand $encoded"
if ($LASTEXITCODE -ne 0) { throw "Remote deployment failed: $LASTEXITCODE" }
New-Item -ItemType Directory -Force -Path (Join-Path $root 'artifacts') | Out-Null
$frame = Join-Path $root 'artifacts\final_frame.rgb565'
scp "${Remote}:$remoteDir/final_frame.rgb565" $frame
if ($LASTEXITCODE -ne 0) { throw 'Framebuffer evidence download failed' }
$python = 'C:\Users\minga\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe'
$pythonPackages = Join-Path $root 'tools\python-win'
$converter = Join-Path $root 'tools\rgb565_to_png.py'
$framePng = Join-Path $root 'artifacts\final_frame.png'
$env:PYTHONPATH = $pythonPackages
& $python $converter $frame $framePng
if ($LASTEXITCODE -ne 0) { throw 'Framebuffer PNG conversion failed' }
'REMOTE_YOLOV5_DEPLOYMENT_PASS'
Get-FileHash -LiteralPath $sof,$ddrInit,$runtime,$model,$frame,$framePng -Algorithm SHA256
