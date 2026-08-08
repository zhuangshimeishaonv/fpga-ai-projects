param(
    [string]$QuartusRoot = 'E:\intelFPGA_lite\25.1\quartus',
    [switch]$Recreate
)
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$qsysScript = Join-Path $QuartusRoot 'sopc_builder\bin\qsys-script.exe'
$qsysGenerate = Join-Path $QuartusRoot 'sopc_builder\bin\qsys-generate.exe'
$searchRoot = $projectRoot.Replace('\', '/')
$search = "$searchRoot/hardware/ip/**/*,`$"
$qsys = Join-Path $projectRoot 'hardware\channel_system\channel_system.qsys'
$logDir = Join-Path $projectRoot 'logs'
$qsysStdout = Join-Path $logDir 'qsys_generate.stdout.log'
$qsysStderr = Join-Path $logDir 'qsys_generate.stderr.log'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

Push-Location $projectRoot
try {
    if ($Recreate) {
        $scriptStdout = Join-Path $logDir 'qsys_script.stdout.log'
        $scriptStderr = Join-Path $logDir 'qsys_script.stderr.log'
        $recreate = Start-Process -FilePath $qsysScript -ArgumentList @(
            "--search-path=$search",
            "--script=$projectRoot\scripts\create_channel_system.tcl"
        ) -RedirectStandardOutput $scriptStdout `
          -RedirectStandardError $scriptStderr -NoNewWindow -Wait -PassThru
        Get-Content -LiteralPath $scriptStdout
        Get-Content -LiteralPath $scriptStderr
        if ($recreate.ExitCode -ne 0) {
            throw "qsys-script failed: $($recreate.ExitCode)"
        }
    } elseif (-not (Test-Path -LiteralPath $qsys)) {
        throw "Missing checked-in Qsys file. Run again with -Recreate."
    }
    # qsys-generate writes ordinary Info messages to stderr. Start it as a
    # native process with separate streams so ErrorAction=Stop does not turn
    # those informational lines into a PowerShell NativeCommandError.
    $generation = Start-Process -FilePath $qsysGenerate -ArgumentList @(
        $qsys,
        '--synthesis=VERILOG',
        "--search-path=$search",
        "--output-directory=$projectRoot\hardware\channel_system\generated"
    ) -RedirectStandardOutput $qsysStdout `
      -RedirectStandardError $qsysStderr -NoNewWindow -Wait -PassThru
    Get-Content -LiteralPath $qsysStdout
    Get-Content -LiteralPath $qsysStderr
    if ($generation.ExitCode -ne 0) {
        throw "qsys-generate failed: $($generation.ExitCode)"
    }
    & (Join-Path $PSScriptRoot 'check_generated_reset_topology.ps1')
} finally {
    Pop-Location
}
